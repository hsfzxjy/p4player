//go:build linux && cgo

package vps

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"regexp"
	"strings"
	"time"

	"github.com/hsfzxjy/p4player/server/vps/internal/federation"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
	"github.com/hsfzxjy/p4player/server/vps/internal/peerwire"
	"github.com/hsfzxjy/p4player/server/vps/internal/storage"
)

var peerOps = map[string]string{
	"/federation/v1/status": "peerStatus", "/federation/v1/forward": "forwardOperation",
	"/federation/v1/commits/offer": "offerCommits", "/federation/v1/commits/pull": "pullPeerCommits",
	"/federation/v1/snapshot/manifest": "peerSnapshotManifest", "/federation/v1/snapshot/chunk": "peerSnapshotChunk",
	"/federation/v1/transition/prepare": "prepareTransition", "/federation/v1/transition/staged": "reportStagedTransition",
	"/federation/v1/transition/decision": "applyTransitionDecision", "/federation/v1/transition/status": "readTransitionStatus",
	"/federation/v1/transition/release": "releaseTransition",
}

const peerDate = "2006-01-02T15:04:05Z"

func randomString(bytes int) (string, error) {
	raw := make([]byte, bytes)
	if _, e := rand.Read(raw); e != nil {
		return "", e
	}
	return identity.Encode64(raw), nil
}
func publicMember(m federation.Member) (ed25519.PublicKey, error) {
	r, e := identity.Decode64(m.Key, 32)
	return ed25519.PublicKey(r), e
}
func (s *Server) originAllowed(origin string) bool {
	u, e := url.Parse(origin)
	if e != nil || u.Scheme != "https" || u.Host == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || (u.Path != "" && u.Path != "/") {
		return false
	}
	if s.allowedOrigins[strings.TrimSuffix(origin, "/")] {
		return true
	}
	ip, err := netip.ParseAddr(u.Hostname())
	if err != nil {
		return s.allowPrivate && u.Hostname() == "localhost"
	}
	return s.allowPrivate && ip.Unmap().IsLoopback()
}
func (s *Server) peerClient() *http.Client {
	dialer := &net.Dialer{Timeout: 2 * time.Second}
	tr := &http.Transport{MaxIdleConns: 0, DisableKeepAlives: true, TLSHandshakeTimeout: 2 * time.Second, ResponseHeaderTimeout: 4 * time.Second,
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			host, port, e := net.SplitHostPort(addr)
			if e != nil {
				return nil, e
			}
			addrs, e := net.DefaultResolver.LookupNetIP(ctx, "ip", host)
			if e != nil {
				return nil, e
			}
			for _, addr := range addrs {
				ip := addr.Unmap()
				if !ip.IsValid() || ip.IsUnspecified() || ip.IsMulticast() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() {
					return nil, errors.New("peer address denied")
				}
				if (ip.IsPrivate() || ip.IsLoopback()) && !s.allowPrivate {
					return nil, errors.New("private peer denied")
				}
			}
			for _, ip := range addrs {
				c, e := dialer.DialContext(ctx, network, net.JoinHostPort(ip.String(), port))
				if e == nil {
					return c, nil
				}
			}
			return nil, federation.NotWriter
		},
	}
	return &http.Client{Transport: tr, Timeout: 6 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
}

type forwardBinding struct{ device, digest string }
type forwardKey struct{}

func (s *Server) exchangePeer(ctx context.Context, m federation.Member, path string, parent federation.Federation, job *federation.JobContext, body any) ([]byte, error) {
	if !s.originAllowed(m.URL) {
		return nil, federation.Forbidden
	}
	op := peerOps[path]
	if op == "" {
		return nil, bad()
	}
	node, key, e := identity.NodeIdentity(s.key, parent.Manifest.TenantID)
	if e != nil {
		return nil, e
	}
	p, e := federation.DigestManifest(parent.Manifest)
	if e != nil {
		return nil, e
	}
	scope := O{"tenant_id": parent.Manifest.TenantID, "library_id": parent.Manifest.LibraryID, "manifest_id": p}
	id, e := randomString(18)
	if e != nil {
		return nil, e
	}
	now := time.Now().UTC()
	del := O{"delegation_id": id, "tenant_id": scope["tenant_id"], "library_id": scope["library_id"], "manifest_id": p, "issuer_node_id": node, "sender_node_id": node, "receiver_node_id": m.NodeID, "operation_id": op, "expires_at": now.Add(45 * time.Second).Format(peerDate), "scope": op}
	if f, ok := ctx.Value(forwardKey{}).(forwardBinding); ok && op == "forwardOperation" {
		del["device_id"] = f.device
		del["original_request_digest"] = f.digest
	}
	sig, e := identity.Sign("peer-delegation", key, scope, O{"role": "node", "node_id": node}, del)
	if e != nil {
		return nil, e
	}
	del["signature"] = sig
	env := O{"request_id": id, "protocol": parent.Manifest.Protocol, "federation": parent, "sender_node_id": node, "receiver_node_id": m.NodeID, "delegation": del, "body": body}
	if job != nil {
		env["job"] = job
	}
	raw, e := json.Marshal(env)
	if e != nil {
		return nil, e
	}
	target := strings.TrimSuffix(m.URL, "/") + path
	req, e := http.NewRequestWithContext(ctx, http.MethodPost, target, bytes.NewReader(raw))
	if e != nil {
		return nil, e
	}
	req.Header.Set("Content-Type", "application/json")
	if e = peerwire.SignRequest(req, raw, key, node, now); e != nil {
		return nil, e
	}
	res, e := s.peerClient().Do(req)
	if e != nil {
		return nil, federation.NotWriter
	}
	defer res.Body.Close()
	bytes, e := io.ReadAll(io.LimitReader(res.Body, 2<<20+1))
	if e != nil || len(bytes) > 2<<20 {
		return nil, federation.Invalid
	}
	pk, e := publicMember(m)
	if e != nil {
		return nil, e
	}
	if _, _, e = peerwire.VerifyResponse(res, req, target, bytes, pk, m.NodeID, time.Now()); e != nil {
		return nil, federation.NotWriter
	}
	if res.StatusCode != 200 {
		d, e := identity.DecodeObject(bytes)
		if e != nil {
			return nil, federation.NotWriter
		}
		if c := str(d["code"]); c != "" {
			return nil, failure{res.StatusCode, c}
		}
		return nil, federation.NotWriter
	}
	if path == "/federation/v1/snapshot/chunk" {
		b, e := wire(body)
		if e != nil {
			return nil, e
		}
		if res.Header.Get("P4P-Chunk-Offset") != toNumber(b["offset"]) || res.Header.Get("P4P-Chunk-Length") != toNumber(b["length"]) {
			return nil, federation.Untrusted
		}
	}
	return bytes, nil
}
func (s *Server) callPeer(ctx context.Context, m federation.Member, path string, parent federation.Federation, job *federation.JobContext, body, out any) error {
	data, e := s.exchangePeer(ctx, m, path, parent, job, body)
	if e != nil {
		return e
	}
	if _, e = identity.DecodeObject(data); e != nil {
		return federation.Invalid
	}
	return json.Unmarshal(data, out)
}

type runnerTransport struct{ s *Server }

func (t runnerTransport) Call(ctx context.Context, m federation.Member, path string, p federation.Federation, j federation.JobContext, body, out any) error {
	return t.s.callPeer(ctx, m, path, p, &j, body, out)
}
func nodeInJob(parent federation.Manifest, j *federation.JobContext, id string) (federation.Member, bool) {
	if m, ok := parent.Member(id); ok {
		return m, true
	}
	if j != nil {
		return j.Plan.Successor.Manifest.Member(id)
	}
	return federation.Member{}, false
}
func (s *Server) acceptNonce(ctx context.Context, tenant, sender, nonce string, expiry time.Time) error {
	return s.store.With(ctx, tenant, false, true, func(c *storage.Conn) error {
		if e := c.Exec("CREATE TABLE IF NOT EXISTS peer_nonce(sender TEXT, nonce TEXT, expires INTEGER NOT NULL, PRIMARY KEY(sender,nonce))"); e != nil {
			return e
		}
		if e := c.Exec("DELETE FROM peer_nonce WHERE expires < ?", time.Now().Unix()); e != nil {
			return e
		}
		prev, e := c.Query("SELECT 1 FROM peer_nonce WHERE sender=? AND nonce=?", sender, nonce)
		if e != nil {
			return e
		}
		if len(prev) != 0 {
			return failure{401, "replayed_signature"}
		}
		return c.Exec("INSERT INTO peer_nonce(sender,nonce,expires) VALUES(?,?,?)", sender, nonce, expiry.Unix())
	})
}

type snapshotBytes struct {
	Data   []byte
	Offset int
}

func (s *Server) peerHTTP(w http.ResponseWriter, r *http.Request, ctx context.Context, req string, env O, raw []byte) {
	op := peerOps[r.URL.Path]
	if op == "" {
		problem(w, req, failure{404, "not_found"})
		return
	}
	var parent federation.Federation
	if decode(env["federation"], &parent) != nil || env["receiver_node_id"] != s.nodeFor(parent.Manifest.TenantID) {
		problem(w, req, bad())
		return
	}
	digest, e := identity.ValidateManifest(obj(obj(env["federation"])["manifest"]))
	if e != nil {
		problem(w, req, bad())
		return
	}
	f, e := s.localState(ctx, parent.Manifest.TenantID)
	if e != nil || f.Active.Manifest.LibraryID != parent.Manifest.LibraryID {
		problem(w, req, federation.NotMember)
		return
	}
	var job *federation.JobContext
	if j := obj(env["job"]); j != nil {
		var jj federation.JobContext
		if decode(j, &jj) != nil {
			problem(w, req, bad())
			return
		}
		job = &jj
	}
	transition := strings.HasPrefix(r.URL.Path, federation.TransitionPrefix)
	snapshot := strings.Contains(r.URL.Path, "/snapshot/")
	if transition && job == nil {
		problem(w, req, bad())
		return
	}
	if !transition && !snapshot && r.URL.Path != "/federation/v1/commits/pull" && job != nil {
		problem(w, req, bad())
		return
	}
	if job == nil {
		if x := f.CheckRead(digest); x != nil {
			problem(w, req, x)
			return
		}
		a, _ := identity.Canonical(env["federation"])
		b, _ := identity.Canonical(f.Active)
		if !bytes.Equal(a, b) {
			problem(w, req, federation.Untrusted)
			return
		}
	} else if e = s.checkPeerPlan(ctx, f, parent, *job); e != nil {
		problem(w, req, e)
		return
	}
	sender := str(env["sender_node_id"])
	m, ok := nodeInJob(parent.Manifest, job, sender)
	if !ok || sender == f.NodeID {
		problem(w, req, federation.NotMember)
		return
	}
	pk, e := publicMember(m)
	if e != nil {
		problem(w, req, federation.Untrusted)
		return
	}
	target := s.origin + r.URL.Path
	nonce, expiration, e := peerwire.VerifyRequest(r, target, raw, pk, sender, time.Now())
	if e != nil {
		problem(w, req, failure{401, "invalid_peer_signature"})
		return
	}
	d := obj(env["delegation"])
	now := time.Now()
	ttl, e := time.Parse(peerDate, str(d["expires_at"]))
	sc := O{"tenant_id": parent.Manifest.TenantID, "library_id": parent.Manifest.LibraryID, "manifest_id": digest}
	if e != nil || !ttl.After(now) || ttl.After(now.Add(time.Minute)) || d["tenant_id"] != sc["tenant_id"] || d["library_id"] != sc["library_id"] || d["manifest_id"] != digest || d["issuer_node_id"] != sender || d["sender_node_id"] != sender || d["receiver_node_id"] != f.NodeID || d["operation_id"] != op || d["scope"] != op || str(d["delegation_id"]) == "" ||
		!identity.Verify("peer-delegation", pk, str(d["signature"]), sc, O{"role": "node", "node_id": sender}, identity.Without(d, "signature")) {
		problem(w, req, failure{403, "invalid_delegation"})
		return
	}
	if e = s.acceptNonce(ctx, parent.Manifest.TenantID, sender, nonce, expiration); e != nil {
		problem(w, req, e)
		return
	}
	b := obj(env["body"])
	var out any
	switch {
	case transition:
		if !transitionAllowed(r.URL.Path, *job, sender, f.NodeID) {
			e = federation.Forbidden
			break
		}
		if r.URL.Path == federation.TransitionPrefix+"prepare" && f.NodeID == job.Plan.DestinationNodeID && sender != f.NodeID {
			defer func() {
				if e == nil {
					s.scheduleDestination(parent.Manifest.TenantID, job.JobID)
				}
			}()
		}
		out, e = s.engine(parent.Manifest.TenantID).HandleTransition(ctx, r.URL.Path, parent, *job, sender, json.RawMessage(mustJSON(b)))
		if e == nil && r.URL.Path == federation.TransitionPrefix+"release" {
			e = s.publishIdentity(ctx, parent.Manifest.TenantID)
		}
	case snapshot:
		out, e = s.snapshotPeer(ctx, r.URL.Path, f, job, sender, b)
	case r.URL.Path == "/federation/v1/status":
		out = O{"manifest_id": f.ActiveID, "epoch": f.Active.Manifest.Epoch, "writer_node_id": f.Active.Manifest.WriterNodeID, "mode": f.Mode, "tip": f.Tip, "protocol": f.Active.Manifest.Protocol, "features": []string{"commits_offer", "snapshot_jsonl_v1"}}
		if f.Covered != nil {
			out.(O)["covered_checkpoint"] = f.Covered
		}
	case r.URL.Path == "/federation/v1/forward":
		out, e = s.forwardPeer(ctx, f, b, d)
	default:
		if job != nil {
			out, e = s.replicaJobPull(ctx, f, sender, b, job)
		} else {
			out, e = s.replicaPeer(ctx, r.URL.Path, f, sender, b)
		}
	}
	if e != nil {
		wbuf := newPeerError(req, e)
		s.signedPeerResponse(w, r, target, parent.Manifest.TenantID, wbuf.status, "application/problem+json", mustJSON(wbuf.body), nil)
		return
	}
	if bytes, ok := out.(snapshotBytes); ok {
		s.signedPeerResponse(w, r, target, parent.Manifest.TenantID, 200, "application/octet-stream", bytes.Data, &bytes)
		return
	}
	s.signedPeerResponse(w, r, target, parent.Manifest.TenantID, 200, "application/json", mustJSON(out), nil)
}
func mustJSON(o any) []byte { b, _ := json.Marshal(o); return b }

type peerError struct {
	status int
	body   O
}

func newPeerError(req string, e error) peerError {
	status := 503
	code := "authority_unavailable"
	var f failure
	var x federation.Fault
	if errors.As(e, &f) {
		status, code = f.status, f.code
	}
	if errors.As(e, &x) {
		code = string(x)
		switch x {
		case federation.Locked:
			status = 423
		case federation.Forbidden, federation.NotMember:
			status = 403
		case federation.Invalid:
			status = 400
		case federation.Stale, federation.Untrusted, federation.Conflict:
			status = 409
		}
	}
	return peerError{status, O{"type": "about:blank", "title": strings.ReplaceAll(code, "_", " "), "status": status, "code": code, "request_id": req}}
}
func (s *Server) signedPeerResponse(w http.ResponseWriter, r *http.Request, target, tenant string, status int, typ string, data []byte, b *snapshotBytes) {
	w.Header().Set("Content-Type", typ)
	w.Header().Set("Cache-Control", "no-store")
	if b != nil {
		w.Header().Set("P4P-Chunk-Offset", itoa(b.Offset))
		w.Header().Set("P4P-Chunk-Length", itoa(len(b.Data)))
	}
	node, key, e := identity.NodeIdentity(s.key, tenant)
	if e != nil {
		problem(w, "unidentified", e)
		return
	}
	if err := peerwire.SignResponse(w.Header(), status, r, target, data, key, node, time.Now()); err != nil {
		problem(w, "unidentified", err)
		return
	}
	w.WriteHeader(status)
	_, _ = w.Write(data)
}
func itoa(n int) string { return json.Number(strings.TrimSpace(string(mustJSON(n)))).String() }

var digestPattern = regexp.MustCompile("^sha256:[0-9a-f]{64}$")

func (s *Server) forward(ctx context.Context, p identity.Principal, op string, env O, f federation.State) (any, error) {
	m, ok := f.Active.Manifest.Member(f.Active.Manifest.WriterNodeID)
	if !ok || m.NodeID == f.NodeID {
		return nil, federation.NotWriter
	}
	d, e := identity.Digest("client-request", O{"operation_id": op, "envelope": env})
	if e != nil {
		return nil, bad()
	}
	ctx = context.WithValue(ctx, forwardKey{}, forwardBinding{p.DeviceID, d})
	var out O
	if e = s.callPeer(ctx, m, "/federation/v1/forward", f.Active, nil, O{"mode": "execute", "original_request_id": env["request_id"], "operation": op, "body": env["body"]}, &out); e != nil {
		return nil, e
	}
	if out["operation"] != op || out["result"] == nil {
		return nil, federation.Untrusted
	}
	return out["result"], nil
}
func (s *Server) forwardPeer(ctx context.Context, f federation.State, b, d O) (any, error) {
	if e := f.CheckWrite(f.ActiveID, f.NodeID); e != nil {
		return nil, e
	}
	if (b["mode"] != "execute" && b["mode"] != "authorize_read") || !digestPattern.MatchString(str(d["original_request_digest"])) || str(b["original_request_id"]) == "" {
		return nil, bad()
	}
	op := str(b["operation"])
	allowed := false
	for _, candidate := range []string{"search", "videos_get", "sync_push", "sync_pull", "sync_snapshot"} {
		if op == candidate {
			allowed = true
		}
	}
	if !allowed {
		return nil, bad()
	}
	t, e := s.identity.ExportTenant(ctx, f.Active.Manifest.TenantID, f.Active.Manifest.LibraryID)
	if e != nil {
		return nil, e
	}
	dev := str(d["device_id"])
	x, ok := t.Devices[dev]
	if !ok || x.Revoked {
		return nil, federation.Forbidden
	}
	p := identity.Principal{TenantID: t.ID, LibraryID: t.LibraryID, DeviceID: dev, ManifestID: f.ActiveID, Scopes: x.Scope}
	if !p.Allows(op) {
		return nil, federation.Forbidden
	}
	if b["mode"] == "authorize_read" {
		if op == "sync_push" || b["device_id"] != dev || b["request_digest"] != d["original_request_digest"] {
			return nil, federation.Forbidden
		}
		cp, err := readCheckpoint(b["checkpoint"])
		if err != nil {
			return nil, err
		}
		var result O
		err = (fedStore{s, t.ID}).View(ctx, func(ctx context.Context, x *federation.State) error {
			if err := x.CheckWrite(f.ActiveID, f.NodeID); err != nil {
				return err
			}
			if x.Tip != cp {
				return federation.Stale
			}
			c := ctx.Value(txKey{}).(tenantTx).conn
			if revoked, err := replicaRevoked(c, dev); err != nil {
				return err
			} else if revoked {
				return federation.Forbidden
			}
			result = O{"manifest_id": x.ActiveID, "device_id": dev, "operation": op, "request_id": b["original_request_id"], "request_digest": b["request_digest"], "reader_node_id": d["sender_node_id"], "checkpoint": checkpoint(cp), "expires_at": time.Now().UTC().Add(15 * time.Second).Format(peerDate)}
			sig, err := s.recordSigning(ctx, x.NodeID, "read-attestation", scope(*x), result)
			if err != nil {
				return err
			}
			result["proof"] = O{"node_id": x.NodeID, "signature": sig}
			return nil
		})
		if err != nil {
			return nil, err
		}
		return O{"operation": "read_attestation", "result": result}, nil
	}
	env := O{"body": b["body"]}
	fed, e := wire(f.Active)
	if e != nil {
		return nil, e
	}
	env["federation"] = fed
	data, e := s.client(ctx, p, op, env)
	if e != nil {
		return nil, e
	}
	return O{"operation": op, "result": data}, nil
}
