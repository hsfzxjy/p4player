package identity

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"time"
)

type Store interface {
	UpdateIdentity(context.Context, string, func(*State) error) error
}

const stateKey = "identity"

type State struct {
	Invitations map[string]Invitation
	Challenges  map[string]Challenge
	Tenants     map[string]*Tenant
	Claims      map[string]Claim
	Commands    map[string]Command
}
type Invitation struct {
	ID, Purpose, Tenant, Library, Digest, ExistingDevice, UsedBy string
	Expires                                                      string
}
type Challenge struct {
	Fields           Object
	InvitationDigest string
	Used             bool
}
type Claim struct{ Digest, Tenant, Library, Device, Purpose string }
type Command struct {
	Digest string
	Result Object
}
type Device struct {
	Key     string
	Scope   []string
	Revoked bool
}
type Tenant struct {
	ID, LibraryID, CharterDigest, KeyVersion, OwnerKey string
	Charter                                            Object
	Federation                                         Object
	Pending                                            bool
	Devices                                            map[string]Device
}
type Principal struct {
	TenantID, LibraryID, DeviceID, ManifestID string
	Scopes                                    []string
	ReplicaSearch                             bool
	ForwardOnly                               bool
	MinCheckpoint                             Object
	CollectionID                              string
}
type Handler struct {
	Store          Store
	NodeID, Origin string
	Key            ed25519.PrivateKey
	Provision      func(ctx context.Context, tenant, library string, federation Object, pending bool) error
	Authority      func(ctx context.Context, tenant, library string, federation Object) error
	OnRevocation   func(ctx context.Context, tenant, library, device, commandID string) (string, error)
	DeviceRevoked  func(context.Context, string, string) (bool, error)
	OnDeviceGrant  func(context.Context, string, string, string, string, Device) error
	Now            func() time.Time
}
type requestError struct {
	status       int
	code, detail string
}

func (e *requestError) Error() string            { return e.code }
func fail(status int, code, detail string) error { return &requestError{status, code, detail} }
func bad(detail string) error                    { return fail(400, "invalid_request", detail) }
func unauth() error {
	return fail(401, "invalid_credential", "Invalid or expired authentication proof.")
}
func unavailable() error {
	return fail(503, "authority_unavailable", "The required authority is unavailable.")
}
func conflict() error { return fail(409, "operation_conflict", "Conflicting state or operation.") }
func (s *State) init() {
	if s.Invitations == nil {
		s.Invitations = map[string]Invitation{}
	}
	if s.Challenges == nil {
		s.Challenges = map[string]Challenge{}
	}
	if s.Tenants == nil {
		s.Tenants = map[string]*Tenant{}
	}
	if s.Claims == nil {
		s.Claims = map[string]Claim{}
	}
	if s.Commands == nil {
		s.Commands = map[string]Command{}
	}
}
func (h *Handler) now() time.Time {
	if h.Now != nil {
		return h.Now().UTC()
	}
	return time.Now().UTC()
}
func utc(t time.Time) string                { return t.UTC().Format("2006-01-02T15:04:05Z") }
func parseTime(s string) (time.Time, error) { return time.Parse("2006-01-02T15:04:05Z", s) }
func current(exp string, now time.Time) bool {
	t, e := parseTime(exp)
	return e == nil && now.Before(t)
}
func randomID() (string, error) { b := make([]byte, 32); _, e := rand.Read(b); return Encode64(b), e }
func identifier(s string) bool {
	return s != "" && len(s) <= 128 && strings.TrimSpace(s) == s && !strings.ContainsRune(s, 0)
}
func public(s string) (ed25519.PublicKey, error) {
	b, e := Decode64(s, ed25519.PublicKeySize)
	return ed25519.PublicKey(b), e
}
func scope(tenant, library string) Object { return Object{"tenant_id": tenant, "library_id": library} }
func manifestScope(tenant, library, id string) Object {
	return Object{"tenant_id": tenant, "library_id": library, "manifest_id": id}
}
func fields(o Object, mandatory []string, optional ...string) bool {
	if o == nil {
		return false
	}
	allowed := map[string]bool{}
	for _, k := range mandatory {
		allowed[k] = true
		if _, ok := o[k]; !ok {
			return false
		}
	}
	for _, k := range optional {
		allowed[k] = true
	}
	for k := range o {
		if !allowed[k] {
			return false
		}
	}
	return true
}
func normalizeOrigin(v string) bool {
	u, e := url.Parse(v)
	return e == nil && u.Scheme == "https" && u.Host != "" && u.User == nil && u.RawQuery == "" && u.Fragment == "" && (u.Path == "" || u.Path == "/")
}

// MemberFor exposes the TLS-origin-bound public identity for this tenant.
// The deployment root key is never advertised as an enrolled node key.
func (h *Handler) MemberFor(tenant string) Object {
	id, key, err := NodeIdentity(h.Key, tenant)
	if err != nil {
		return nil
	}
	return Object{"node_id": id, "url": h.Origin, "key": Encode64(key.Public().(ed25519.PublicKey))}
}
func (h *Handler) localNodeID(tenant string) string {
	member := h.MemberFor(tenant)
	return Str(member["node_id"])
}
func (h *Handler) persist(ctx context.Context, fn func(*State) error) error {
	if h.Store == nil || len(h.Key) != ed25519.PrivateKeySize {
		return unavailable()
	}
	return h.Store.UpdateIdentity(ctx, stateKey, func(s *State) error { s.init(); return fn(s) })
}

// IssueInvitation is intended only for the authenticated operator setup path.
// The caller creates and displays the secret once; only its SHA-256 digest is stored.
func (h *Handler) IssueInvitation(ctx context.Context, id, secret, purpose, tenant string, expires time.Time) error {
	raw, e := Decode64(secret, 32)
	if e != nil || !identifier(id) || (purpose != "new_tenant" && purpose != "existing_tenant") || !expires.After(h.now()) || expires.After(h.now().Add(24*time.Hour)) {
		return bad("Invalid invitation.")
	}
	return h.persist(ctx, func(s *State) error {
		digest := HashRaw(raw)
		if _, ok := s.Invitations[digest]; ok {
			return conflict()
		}
		s.Invitations[digest] = Invitation{ID: id, Purpose: purpose, Tenant: tenant, Digest: digest, Expires: utc(expires)}
		return nil
	})
}

func (h *Handler) Handle(ctx context.Context, path string, env Object, bearer string) (int, any) {
	req := Str(env["request_id"])
	if req == "" {
		req = path
	}
	var result Object
	now := h.now()
	err := h.persist(ctx, func(s *State) error {
		var e error
		switch path {
		case "/v1/enrollment/challenge":
			result, e = h.enrollmentChallenge(s, env, now)
		case "/v1/enrollment/claim":
			result, e = h.enrollmentClaim(ctx, s, env, now)
		case "/v1/federation/discover":
			result, e = h.discover(s, env)
		case "/v1/devices/challenge", "/v1/devices/token", "/v1/devices/pairing-invite", "/v1/devices/revoke":
			t, m, d, e := accepted(s, env)
			if e != nil {
				return e
			}
			if Str(m["writer_node_id"]) != h.localNodeID(t.ID) || h.Authority == nil || h.Authority(ctx, t.ID, t.LibraryID, Obj(env["federation"])) != nil {
				return unavailable()
			}
			body := Obj(env["body"])
			if body == nil {
				return bad("Request body required.")
			}
			switch path {
			case "/v1/devices/challenge":
				result, e = h.deviceChallenge(s, t, d, body, now)
			case "/v1/devices/token":
				result, e = h.deviceToken(ctx, s, t, d, body, now)
			case "/v1/devices/pairing-invite", "/v1/devices/revoke":
				result, e = h.ownerCommand(ctx, s, t, d, path, body, now)
			}
			return e
		default:
			return fail(404, "not_found", "Unknown identity operation.")
		}
		return e
	})
	if err == nil {
		return 200, result
	}
	var detail *requestError
	if !errors.As(err, &detail) {
		detail = &requestError{status: 503, code: "authority_unavailable", detail: "Identity store unavailable."}
	}
	return detail.status, Object{"type": "about:blank", "title": strings.ReplaceAll(detail.code, "_", " "), "status": detail.status, "code": detail.code, "request_id": req, "detail": detail.detail}
}
func accepted(s *State, env Object) (*Tenant, Object, string, error) {
	federation := Obj(env["federation"])
	m := Obj(federation["manifest"])
	tenant := Str(m["tenant_id"])
	library := Str(m["library_id"])
	t := s.Tenants[tenant]
	if t == nil || t.Pending || t.LibraryID != library {
		return nil, nil, "", fail(403, "not_a_member", "Unknown or inactive library.")
	}
	d, e := ValidateManifest(m)
	if e != nil {
		return nil, nil, "", bad("Invalid manifest.")
	}
	stored := Obj(t.Federation["manifest"])
	accepted, e := Digest("manifest", stored)
	if e != nil || accepted != d {
		return nil, nil, "", fail(409, "manifest_stale", "Manifest is not currently accepted.")
	}
	if supplied, err := Canonical(federation); err != nil {
		return nil, nil, "", bad("Bad federation proof.")
	} else if pinned, err := Canonical(t.Federation); err != nil || string(supplied) != string(pinned) {
		return nil, nil, "", fail(409, "manifest_untrusted", "Unrecognized activation evidence.")
	}
	return t, m, d, nil
}
func (h *Handler) discover(s *State, body Object) (Object, error) {
	if !fields(body, []string{"tenant_id", "library_id", "known_manifest_id"}) {
		return nil, bad("Invalid discovery request.")
	}
	t := s.Tenants[Str(body["tenant_id"])]
	if t == nil || t.Pending || t.LibraryID != Str(body["library_id"]) {
		return nil, fail(404, "not_found", "No discoverable topology.")
	}
	return Object{"federation": t.Federation}, nil
}

func ValidateManifest(m Object) (string, error) {
	if !fields(m, []string{"protocol", "tenant_id", "library_id", "epoch", "previous", "writer_node_id", "members"}, "discovery_url") {
		return "", errors.New("manifest fields")
	}
	t := Str(m["tenant_id"])
	keypart := strings.TrimPrefix(t, "p4t1_")
	if keypart == t {
		return "", errors.New("tenant identifier")
	}
	if _, e := Decode64(keypart, 32); e != nil {
		return "", e
	}
	if !identifier(Str(m["library_id"])) {
		return "", errors.New("library identifier")
	}
	if epoch, e := Counter(Str(m["epoch"])); e != nil || epoch < 1 {
		return "", errors.New("epoch")
	}
	if m["previous"] != nil && !validDigest(Str(m["previous"])) {
		return "", errors.New("previous digest")
	}
	p := Obj(m["protocol"])
	if !fields(p, []string{"major", "minor"}) || fmt.Sprint(p["major"]) != "1" {
		return "", errors.New("protocol")
	}
	if _, e := Counter(fmt.Sprint(p["minor"])); e != nil || len(fmt.Sprint(p["minor"])) > 5 {
		return "", errors.New("protocol minor")
	}
	if x, ok := m["discovery_url"]; ok && !normalizeOrigin(Str(x)) {
		return "", errors.New("discovery origin")
	}
	a := Arr(m["members"])
	if len(a) < 1 || len(a) > 5 {
		return "", errors.New("member count")
	}
	var previous string
	found := false
	signingKeys := map[string]bool{}
	for _, v := range a {
		n := Obj(v)
		if !fields(n, []string{"node_id", "url", "key"}) {
			return "", errors.New("member fields")
		}
		id := Str(n["node_id"])
		k := Str(n["key"])
		if !identifier(id) || id <= previous || !normalizeOrigin(Str(n["url"])) || signingKeys[k] {
			return "", errors.New("member order, duplicate key or invalid endpoint")
		}
		pub, err := public(k)
		if err != nil || id != NodeFingerprint(pub) {
			return "", errors.New("node fingerprint does not match key")
		}
		previous = id
		signingKeys[k] = true
		if id == Str(m["writer_node_id"]) {
			found = true
		}
	}
	if !found {
		return "", errors.New("writer not enrolled")
	}
	return Digest("manifest", m)
}
func validDigest(s string) bool {
	if len(s) != 71 || !strings.HasPrefix(s, "sha256:") {
		return false
	}
	for _, c := range s[7:] {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}
func Writer(m Object) Object {
	for _, v := range Arr(m["members"]) {
		n := Obj(v)
		if n["node_id"] == m["writer_node_id"] {
			return n
		}
	}
	return nil
}
