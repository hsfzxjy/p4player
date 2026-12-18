//go:build linux && cgo

package vps

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/hsfzxjy/p4player/server/vps/internal/federation"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
	"github.com/hsfzxjy/p4player/server/vps/internal/operator"
	"github.com/hsfzxjy/p4player/server/vps/internal/storage"
)

type O = map[string]any
type Options struct {
	Origin                 string
	NodeKey                ed25519.PrivateKey
	AllowPrivatePeers      bool
	DisableReplication     bool
	DisableOperatorConsole bool
	AllowedPeerOrigins     []string
}
type Server struct {
	store                            *storage.Store
	identity                         *identity.Handler
	operator                         *operator.Console
	node, origin                     string
	key                              ed25519.PrivateKey
	allowPrivate, disableReplication bool
	slots                            chan struct{}
	jobSlots                         chan struct{}
	jobs                             sync.Map
	replication                      replicaQueue
	allowedOrigins                   map[string]bool
	limiter                          limiter
}
type failure struct {
	status int
	code   string
}

func (f failure) Error() string { return f.code }
func bad() error                { return failure{400, "invalid_request"} }
func New(store *storage.Store, opt Options) (*Server, error) {
	u, err := url.Parse(opt.Origin)
	if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil ||
		u.Path != "" || u.ForceQuery || u.RawQuery != "" || u.Fragment != "" || u.Opaque != "" ||
		opt.Origin != "https://"+u.Host || strings.ToLower(u.Hostname()) != u.Hostname() ||
		len(opt.NodeKey) != ed25519.PrivateKeySize {
		return nil, errors.New("require a bare HTTPS origin and a valid node key")
	}
	pub := opt.NodeKey.Public().(ed25519.PublicKey)
	sum := sha256.Sum256(pub)
	s := &Server{store: store, node: "p4n1_" + base64.RawURLEncoding.EncodeToString(sum[:]), origin: opt.Origin, key: opt.NodeKey, allowPrivate: opt.AllowPrivatePeers, disableReplication: opt.DisableReplication, slots: make(chan struct{}, 32), jobSlots: make(chan struct{}, 8), allowedOrigins: map[string]bool{}}
	for _, origin := range opt.AllowedPeerOrigins {
		if origin != "" {
			s.allowedOrigins[strings.TrimSuffix(origin, "/")] = true
		}
	}
	s.identity = &identity.Handler{Store: s, NodeID: s.node, Origin: s.origin, Key: s.key, Provision: s.provision, Authority: s.authority, OnRevocation: s.revoke, DeviceRevoked: s.deviceRevoked, OnDeviceGrant: s.grantDevice}
	if !opt.DisableOperatorConsole {
		c, err := operator.New(opt.Origin, s, operator.Actions{List: s.listServices, SetSuspended: s.setSuspended, SetQuota: s.setQuota, IssueInvitation: s.identity.IssueInvitation})
		if err != nil {
			return nil, err
		}
		s.operator = c
	}
	return s, nil
}
func (s *Server) NodeID() string { return s.node }
func (id *Server) UpdateIdentity(ctx context.Context, name string, fn func(*identity.State) error) error {
	return id.store.With(ctx, "", true, true, func(c *storage.Conn) error {
		v := identity.State{}
		if _, err := c.Read(name, &v); err != nil {
			return err
		}
		if err := fn(&v); err != nil {
			return err
		}
		return c.Write(name, &v)
	})
}
func (s *Server) Invitation(ctx context.Context, purpose, tenant string) (O, error) {
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return nil, err
	}
	iid := make([]byte, 18)
	if _, err := rand.Read(iid); err != nil {
		return nil, err
	}
	secret := identity.Encode64(raw)
	id := identity.Encode64(iid)
	expiry := time.Now().UTC().Add(10 * time.Minute).Truncate(time.Second)
	if err := s.identity.IssueInvitation(ctx, id, secret, purpose, tenant, expiry); err != nil {
		return nil, err
	}
	out := O{"invitation_id": id, "invitation": secret, "origin": s.origin, "expires_at": expiry}
	if tenant != "" {
		if member := s.identity.MemberFor(tenant); member != nil {
			out["node_id"] = member["node_id"]
			out["node_key"] = member["key"]
		}
	}
	return out, nil
}
func write(w http.ResponseWriter, status int, body any) {
	typ := "application/json"
	if status >= 400 {
		typ = "application/problem+json"
	}
	w.Header().Set("Content-Type", typ)
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}
func problem(w http.ResponseWriter, req string, err error) {
	status, code := 503, "authority_unavailable"
	var f failure
	var ff federation.Fault
	switch {
	case errors.As(err, &f):
		status, code = f.status, f.code
	case errors.As(err, &ff):
		code = string(ff)
		switch ff {
		case federation.Locked:
			status = 423
		case federation.Stale, federation.Conflict, federation.Untrusted:
			status = 409
		case federation.Forbidden, federation.NotMember:
			status = 403
		case federation.Invalid:
			status = 400
		}
	default:
		// Logs carry neither raw errors (which may carry payload data) nor queries.
		slog.Debug("request failed", "request_id", req)
	}
	if status == 429 {
		w.Header().Set("Retry-After", "1")
	}
	write(w, status, O{"type": "about:blank", "title": strings.ReplaceAll(code, "_", " "), "status": status, "code": code, "request_id": req})
}
func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if !s.limiter.allow("ip:"+remoteIP(r.RemoteAddr), time.Now(), 240, 5) {
		problem(w, "unidentified", failure{429, "rate_limited"})
		return
	}
	if r.URL.Path == "/admin" || strings.HasPrefix(r.URL.Path, "/admin/") {
		if s.operator == nil {
			http.NotFound(w, r)
			return
		}
		s.operator.ServeHTTP(w, r)
		return
	}
	req := "unidentified"
	if r.URL.RawQuery != "" || r.URL.RawPath != "" {
		problem(w, req, bad())
		return
	}
	if r.Method != "POST" {
		w.Header().Set("Allow", "POST")
		problem(w, req, failure{405, "method_not_allowed"})
		return
	}
	if r.Header.Get("Content-Encoding") != "" || !strings.EqualFold(strings.TrimSpace(strings.Split(r.Header.Get("Content-Type"), ";")[0]), "application/json") {
		problem(w, req, failure{415, "unsupported_media_type"})
		return
	}
	select {
	case s.slots <- struct{}{}:
		defer func() { <-s.slots }()
	default:
		problem(w, req, failure{429, "busy"})
		return
	}
	limit := int64(2 << 20)
	if r.URL.Path == "/v1/sync/push" {
		limit = 512 << 10
	}
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, limit))
	if err != nil {
		problem(w, req, failure{413, "request_too_large"})
		return
	}
	env, err := identity.DecodeObject(raw)
	if err != nil {
		problem(w, req, bad())
		return
	}
	if id := str(env["request_id"]); len(id) > 0 && len(id) <= 128 {
		req = id
	}
	ctx, cancel := context.WithTimeout(r.Context(), 8*time.Second)
	defer cancel()
	switch r.URL.Path {
	case "/v1/federation/discover":
		if !digestPattern.MatchString(str(env["known_manifest_id"])) || str(env["tenant_id"]) == "" || str(env["library_id"]) == "" {
			problem(w, req, bad())
			return
		}
		f, e := s.localState(ctx, str(env["tenant_id"]))
		if e == nil && f.ActiveID != "" && f.Mode != federation.Pending && f.Active.Manifest.LibraryID == str(env["library_id"]) {
			write(w, 200, O{"federation": f.Active})
			return
		}
		code, b := s.identity.Handle(ctx, r.URL.Path, env, "")
		write(w, code, b)
		return
	case "/v1/enrollment/challenge", "/v1/enrollment/claim":
		code, b := s.identity.Handle(ctx, r.URL.Path, env, "")
		if code == 200 && r.URL.Path == "/v1/enrollment/claim" && str(obj(env["challenge"])["purpose"]) == "pair_device" {
			s.scheduleReplication(str(env["tenant_id"]))
		}
		write(w, code, b)
		return
	}
	if req == "unidentified" || obj(env["body"]) == nil || !majorOne(obj(env["protocol"])) {
		problem(w, req, bad())
		return
	}
	switch r.URL.Path {
	case "/v1/devices/challenge", "/v1/devices/token", "/v1/devices/pairing-invite", "/v1/devices/revoke":
		code, b := s.identity.Handle(ctx, r.URL.Path, env, "")
		if code == 200 && r.URL.Path == "/v1/devices/revoke" {
			s.scheduleReplication(str(obj(obj(env["federation"])["manifest"])["tenant_id"]))
		}
		write(w, code, b)
		return
	}
	if strings.HasPrefix(r.URL.Path, "/federation/v1/") {
		s.peerHTTP(w, r, ctx, req, env, raw)
		return
	}
	op, ok := clientOps[r.URL.Path]
	if !ok {
		problem(w, req, failure{404, "not_found"})
		return
	}
	header := r.Header.Get("Authorization")
	token, ok := strings.CutPrefix(header, "Bearer ")
	if !ok || token == "" {
		problem(w, req, failure{401, "invalid_credential"})
		return
	}
	p, err := s.identity.Auth(ctx, env, token)
	if err != nil {
		problem(w, req, failure{401, "invalid_credential"})
		return
	}
	if !s.limiter.allow("tenant:"+p.TenantID, time.Now(), 150, 4) || !s.limiter.allow("device:"+p.TenantID+"\x00"+p.DeviceID, time.Now(), 120, 3) {
		problem(w, req, failure{429, "rate_limited"})
		return
	}
	if !p.Allows(op) && !strings.HasPrefix(op, "jobs_") {
		problem(w, req, failure{403, "forbidden"})
		return
	}
	if p.ReplicaSearch && op != "search" {
		problem(w, req, failure{403, "forbidden"})
		return
	}
	b, err := s.client(ctx, p, op, env)
	if err != nil {
		problem(w, req, err)
		return
	}
	write(w, 200, b)
}

var clientOps = map[string]string{"/v1/capabilities": "capabilities", "/v1/search": "search", "/v1/videos/get": "videos_get", "/v1/sync/push": "sync_push", "/v1/sync/pull": "sync_pull", "/v1/sync/snapshot": "sync_snapshot", "/v1/federation/jobs/start": "jobs_start", "/v1/federation/jobs/status": "jobs_status", "/v1/federation/jobs/control": "jobs_control"}

func obj(v any) O      { return identity.Obj(v) }
func str(v any) string { return identity.Str(v) }
func arr(v any) []any  { return identity.Arr(v) }
func wire(v any) (O, error) {
	b, e := json.Marshal(v)
	if e != nil {
		return nil, e
	}
	return identity.DecodeObject(b)
}
func decode(v any, target any) error {
	b, e := json.Marshal(v)
	if e != nil {
		return e
	}
	return json.Unmarshal(b, target)
}
func majorOne(v O) bool { b, _ := json.Marshal(v["major"]); return string(b) == "1" }

func (s *Server) nodeFor(tenant string) string {
	id, _, _ := identity.NodeIdentity(s.key, tenant)
	return id
}
func (s *Server) keyPublicFor(tenant string) string {
	_, key, e := identity.NodeIdentity(s.key, tenant)
	if e != nil {
		return ""
	}
	return identity.Encode64(key.Public().(ed25519.PublicKey))
}
