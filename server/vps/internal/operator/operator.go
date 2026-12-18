// Package operator provides a node-local passkey console. Its browser cookies
// and keys have no meaning to the tenant or federation protocols.
package operator

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"embed"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/go-webauthn/webauthn/protocol"
	"github.com/go-webauthn/webauthn/webauthn"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
)

//go:embed page.html app.js
var ui embed.FS

const cookieName = "__Host-p4p_operator"
const flowLifetime = 2 * time.Minute
const sessionLifetime = 15 * time.Minute

type Store interface {
	UpdateOperator(context.Context, func(*State) error) error
}
type LocalService struct {
	TenantID  string `json:"tenant_id"`
	LibraryID string `json:"library_id"`
	Suspended bool   `json:"suspended"`
	MaxItems  int    `json:"max_items"`
}
type Actions struct {
	List            func(context.Context) ([]LocalService, error)
	SetSuspended    func(context.Context, string, string, bool) error
	SetQuota        func(context.Context, string, string, int) error
	IssueInvitation func(context.Context, string, string, string, string, time.Time) error
}
type State struct {
	Handle            []byte
	Credentials       []webauthn.Credential
	BootstrapHash     string
	BootstrapExpires  time.Time
	BootstrapRecovery bool
	Flows             map[string]Flow
	Sessions          map[string]Session
}
type Flow struct {
	Ceremony      webauthn.SessionData
	Expires       time.Time
	Enrollment    bool
	BootstrapHash string
}
type Session struct {
	CSRFHash string
	Expires  time.Time
}

type Console struct {
	origin, host string
	store        Store
	actions      Actions
	auth         *webauthn.WebAuthn
}

func New(origin string, store Store, actions Actions) (*Console, error) {
	if store == nil {
		return nil, errors.New("operator store is required")
	}
	u, e := url.Parse(origin)
	if e != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.ForceQuery || u.Fragment != "" || u.Path != "" || u.Opaque != "" || origin != "https://"+u.Host || strings.ToLower(u.Hostname()) != u.Hostname() {
		return nil, errors.New("operator origin must be an exact canonical HTTPS origin")
	}
	rp := u.Hostname()
	if ip := net.ParseIP(rp); ip != nil && !ip.IsLoopback() {
		return nil, errors.New("operator RP requires a DNS hostname")
	}
	opts := webauthn.TimeoutConfig{Enforce: true, Timeout: flowLifetime, TimeoutUVD: flowLifetime}
	a, e := webauthn.New(&webauthn.Config{RPID: rp, RPDisplayName: "P4Player node operator", RPOrigins: []string{origin}, AttestationPreference: protocol.PreferNoAttestation,
		AuthenticatorSelection: protocol.AuthenticatorSelection{UserVerification: protocol.VerificationRequired},
		Timeouts:               webauthn.TimeoutsConfig{Login: opts, Registration: opts}})
	if e != nil {
		return nil, e
	}
	return &Console{origin: origin, host: u.Host, store: store, actions: actions, auth: a}, nil
}
func random(n int) ([]byte, error) { b := make([]byte, n); _, e := rand.Read(b); return b, e }
func secret() (string, error)      { b, e := random(32); return base64.RawURLEncoding.EncodeToString(b), e }
func hash(s string) string {
	d := sha256.Sum256([]byte(s))
	return base64.RawURLEncoding.EncodeToString(d[:])
}
func equal(a, b string) bool {
	return a != "" && b != "" && subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1
}
func token(s string) bool {
	b, e := base64.RawURLEncoding.Strict().DecodeString(s)
	return e == nil && len(b) == 32 && base64.RawURLEncoding.EncodeToString(b) == s
}
func (s *State) prune(now time.Time) {
	if s.Flows == nil {
		s.Flows = map[string]Flow{}
	}
	if s.Sessions == nil {
		s.Sessions = map[string]Session{}
	}
	for k, v := range s.Flows {
		if !now.Before(v.Expires) {
			delete(s.Flows, k)
		}
	}
	for k, v := range s.Sessions {
		if !now.Before(v.Expires) {
			delete(s.Sessions, k)
		}
	}
}

type operatorUser struct{ state *State }

func (u operatorUser) WebAuthnID() []byte                         { return u.state.Handle }
func (u operatorUser) WebAuthnName() string                       { return "node-operator" }
func (u operatorUser) WebAuthnDisplayName() string                { return "Node operator" }
func (u operatorUser) WebAuthnCredentials() []webauthn.Credential { return u.state.Credentials }
func (u operatorUser) WebAuthnIcon() string                       { return "" }

// Bootstrap creates a short-lived, one-use token. Call only from local CLI,
// never route it to the network. Recovery replaces the existing credential
// and sessions only after a successful new WebAuthn attestation.
func (c *Console) Bootstrap(ctx context.Context, recovery bool) (string, error) {
	value, e := secret()
	if e != nil {
		return "", e
	}
	e = c.store.UpdateOperator(ctx, func(s *State) error {
		if recovery != (len(s.Credentials) > 0) {
			return errors.New("wrong bootstrap mode for current operator state")
		}
		if len(s.Handle) == 0 {
			b, e := random(32)
			if e != nil {
				return e
			}
			s.Handle = b
		}
		s.BootstrapHash = hash(value)
		s.BootstrapExpires = time.Now().UTC().Add(10 * time.Minute)
		s.BootstrapRecovery = recovery
		s.Flows = map[string]Flow{}
		return nil
	})
	if e != nil {
		return "", e
	}
	return value, nil
}

func secureHeaders(w http.ResponseWriter) {
	h := w.Header()
	h.Set("Cache-Control", "no-store")
	h.Set("Content-Security-Policy", "default-src 'none'; script-src 'self'; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'")
	h.Set("Referrer-Policy", "no-referrer")
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("X-Frame-Options", "DENY")
	h.Set("Permissions-Policy", "publickey-credentials-create=(self), publickey-credentials-get=(self)")
}
func reject(w http.ResponseWriter, status int) {
	answer(w, status, map[string]string{"error": http.StatusText(status)})
}
func answer(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}
func (c *Console) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	secureHeaders(w)
	if r.TLS == nil || r.Host != c.host || r.URL.RawQuery != "" || r.URL.EscapedPath() != r.URL.Path {
		reject(w, 403)
		return
	}
	if r.Method == "GET" && (r.URL.Path == "/admin" || r.URL.Path == "/admin/" || r.URL.Path == "/admin/app.js") {
		name, typ := "page.html", "text/html; charset=utf-8"
		if r.URL.Path == "/admin/app.js" {
			name, typ = "app.js", "text/javascript; charset=utf-8"
		}
		b, e := ui.ReadFile(name)
		if e != nil {
			reject(w, 500)
			return
		}
		w.Header().Set("Content-Type", typ)
		_, _ = w.Write(b)
		return
	}
	if r.Method != "POST" {
		reject(w, 405)
		return
	}
	media, _, e := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if len(r.Header.Values("Origin")) != 1 || r.Header.Get("Origin") != c.origin || e != nil || media != "application/json" || r.Header.Get("Authorization") != "" {
		reject(w, 403)
		return
	}
	body, e := io.ReadAll(http.MaxBytesReader(w, r.Body, 96<<10))
	if e != nil {
		reject(w, 400)
		return
	}
	if _, e = identity.DecodeObject(body); e != nil {
		reject(w, 400)
		return
	}
	switch r.URL.Path {
	case "/admin/register/begin":
		c.begin(w, r, body, true)
	case "/admin/register/finish":
		c.finish(w, r, body, true)
	case "/admin/login/begin":
		c.begin(w, r, body, false)
	case "/admin/login/finish":
		c.finish(w, r, body, false)
	case "/admin/session":
		c.session(w, r)
	case "/admin/logout", "/admin/services", "/admin/suspension", "/admin/quota", "/admin/invitation":
		c.action(w, r, body)
	default:
		reject(w, 404)
	}
}

func strict(raw []byte, to any) error {
	d := json.NewDecoder(bytes.NewReader(raw))
	d.DisallowUnknownFields()
	if err := d.Decode(to); err != nil {
		return err
	}
	var extra any
	if err := d.Decode(&extra); err != io.EOF {
		return errors.New("trailing JSON")
	}
	return nil
}

var errDenied = errors.New("operator authorization denied")

func (c *Console) begin(w http.ResponseWriter, r *http.Request, raw []byte, register bool) {
	var request struct {
		Token string `json:"token,omitempty"`
	}
	if strict(raw, &request) != nil || (!register && request.Token != "") || (register && !token(request.Token)) {
		reject(w, 400)
		return
	}
	flowID, e := secret()
	if e != nil {
		reject(w, 500)
		return
	}
	var options any
	now := time.Now().UTC()
	e = c.store.UpdateOperator(r.Context(), func(s *State) error {
		s.prune(now)
		if len(s.Flows) >= 64 {
			return errDenied
		}
		var ceremony *webauthn.SessionData
		if register {
			if !equal(s.BootstrapHash, hash(request.Token)) || !now.Before(s.BootstrapExpires) || s.BootstrapRecovery != (len(s.Credentials) > 0) {
				return errDenied
			}
			options, ceremony, e = c.auth.BeginRegistration(operatorUser{s})
		} else {
			if len(s.Credentials) == 0 {
				return errDenied
			}
			options, ceremony, e = c.auth.BeginLogin(operatorUser{s}, webauthn.WithUserVerification(protocol.VerificationRequired))
		}
		if e != nil {
			return e
		}
		flow := Flow{Ceremony: *ceremony, Expires: now.Add(flowLifetime), Enrollment: register}
		if register {
			flow.BootstrapHash = s.BootstrapHash
		}
		s.Flows[hash(flowID)] = flow
		return nil
	})
	if e != nil {
		if errors.Is(e, errDenied) {
			reject(w, 401)
		} else {
			reject(w, 503)
		}
		return
	}
	answer(w, 200, map[string]any{"flow_id": flowID, "options": options})
}

func (c *Console) finish(w http.ResponseWriter, r *http.Request, raw []byte, register bool) {
	var data struct {
		FlowID     string          `json:"flow_id"`
		Credential json.RawMessage `json:"credential"`
	}
	if strict(raw, &data) != nil || !token(data.FlowID) || len(data.Credential) == 0 || data.Credential[0] != '{' {
		reject(w, 400)
		return
	}
	value, e := secret()
	if e != nil {
		reject(w, 500)
		return
	}
	csrf, e := secret()
	if e != nil {
		reject(w, 500)
		return
	}
	now := time.Now().UTC()
	expires := now.Add(sessionLifetime)
	authorized := false
	e = c.store.UpdateOperator(r.Context(), func(s *State) error {
		s.prune(now)
		k := hash(data.FlowID)
		flow, ok := s.Flows[k]
		if !ok || flow.Enrollment != register {
			return errDenied
		}
		delete(s.Flows, k) // A submitted challenge is one-use even if proof fails.
		if !c.sameOriginCeremony(data.Credential) {
			return nil
		}
		proof := r.Clone(r.Context())
		proof.Body = io.NopCloser(bytes.NewReader(data.Credential))
		if register {
			if !equal(flow.BootstrapHash, s.BootstrapHash) || !now.Before(s.BootstrapExpires) || s.BootstrapRecovery != (len(s.Credentials) > 0) {
				return nil
			}
			registration, err := c.auth.FinishRegistration(operatorUser{s}, flow.Ceremony, proof)
			if err != nil || !registration.Flags.UserVerified {
				return nil
			}
			s.Credentials = []webauthn.Credential{*registration}
			s.BootstrapHash = ""
			s.Flows = map[string]Flow{}
			s.Sessions = map[string]Session{}
		} else {
			credential, err := c.auth.FinishLogin(operatorUser{s}, flow.Ceremony, proof)
			if err != nil || !credential.Flags.UserVerified || credential.Authenticator.CloneWarning {
				return nil
			}
			found := false
			for i, v := range s.Credentials {
				if bytes.Equal(v.ID, credential.ID) {
					s.Credentials[i] = *credential
					found = true
					break
				}
			}
			if !found {
				return nil
			}
		}
		if len(s.Sessions) >= 64 {
			return nil
		}
		s.Sessions[hash(value)] = Session{CSRFHash: hash(csrf), Expires: expires}
		authorized = true
		return nil
	})
	if e != nil && !errors.Is(e, errDenied) {
		reject(w, 503)
		return
	}
	if !authorized {
		reject(w, 401)
		return
	}
	http.SetCookie(w, newCookie(value, expires))
	answer(w, 200, map[string]string{"csrf": csrf})
}

// Older compatible WebAuthn libraries verify the ceremony origin but do not
// expose crossOrigin/topOrigin. Restrict this operator profile to same-origin
// top-level ceremonies even when a signed client response asserts otherwise.
func (c *Console) sameOriginCeremony(raw []byte) bool {
	var envelope struct {
		Response struct {
			ClientDataJSON string `json:"clientDataJSON"`
		} `json:"response"`
	}
	if json.Unmarshal(raw, &envelope) != nil {
		return false
	}
	data, e := base64.RawURLEncoding.Strict().DecodeString(envelope.Response.ClientDataJSON)
	if e != nil {
		return false
	}
	object, e := identity.DecodeObject(data)
	if e != nil {
		return false
	}
	if object["origin"] != c.origin {
		return false
	}
	if value, ok := object["crossOrigin"]; ok {
		allowed, ok := value.(bool)
		if !ok || allowed {
			return false
		}
	}
	if top, ok := object["topOrigin"]; ok && top != c.origin {
		return false
	}
	return true
}

func newCookie(v string, expires time.Time) *http.Cookie {
	return &http.Cookie{Name: cookieName, Value: v, Path: "/", HttpOnly: true, Secure: true, SameSite: http.SameSiteStrictMode, Expires: expires}
}
func key(r *http.Request) string {
	var cookie *http.Cookie
	for _, v := range r.Cookies() {
		if v.Name == cookieName {
			if cookie != nil {
				return ""
			}
			cookie = v
		}
	}
	if cookie == nil || !token(cookie.Value) {
		return ""
	}
	return hash(cookie.Value)
}

func (c *Console) authorize(r *http.Request, checkCSRF bool, fn func(*State, string, Session) error) error {
	k := key(r)
	if k == "" {
		return errDenied
	}
	return c.store.UpdateOperator(r.Context(), func(s *State) error {
		s.prune(time.Now().UTC())
		active, ok := s.Sessions[k]
		if !ok || checkCSRF && (len(r.Header.Values("X-P4P-CSRF")) != 1 || !equal(active.CSRFHash, hash(r.Header.Get("X-P4P-CSRF")))) {
			return errDenied
		}
		if fn != nil {
			return fn(s, k, active)
		}
		return nil
	})
}
func authError(w http.ResponseWriter, e error) {
	if errors.Is(e, errDenied) {
		reject(w, 401)
	} else {
		reject(w, 503)
	}
}
func (c *Console) session(w http.ResponseWriter, r *http.Request) {
	csrf, e := secret()
	if e != nil {
		reject(w, 500)
		return
	}
	e = c.authorize(r, false, func(s *State, k string, v Session) error { v.CSRFHash = hash(csrf); s.Sessions[k] = v; return nil })
	if e != nil {
		authError(w, e)
		return
	}
	answer(w, 200, map[string]string{"csrf": csrf})
}
func (c *Console) action(w http.ResponseWriter, r *http.Request, raw []byte) {
	if e := c.authorize(r, true, func(s *State, k string, _ Session) error {
		if r.URL.Path == "/admin/logout" {
			delete(s.Sessions, k)
		}
		return nil
	}); e != nil {
		authError(w, e)
		return
	}
	ctx := r.Context()
	switch r.URL.Path {
	case "/admin/logout":
		expired := newCookie("", time.Unix(1, 0))
		expired.MaxAge = -1
		http.SetCookie(w, expired)
		answer(w, 200, map[string]bool{"ok": true})
	case "/admin/services":
		if c.actions.List == nil {
			reject(w, 503)
			return
		}
		all, e := c.actions.List(ctx)
		if e != nil {
			reject(w, 503)
			return
		}
		if all == nil {
			all = []LocalService{}
		}
		answer(w, 200, map[string]any{"services": all})
	case "/admin/suspension":
		var a struct {
			Tenant    string `json:"tenant_id"`
			Library   string `json:"library_id"`
			Suspended *bool  `json:"suspended"`
		}
		if strict(raw, &a) != nil || a.Tenant == "" || a.Library == "" || a.Suspended == nil {
			reject(w, 400)
			return
		}
		if c.actions.SetSuspended == nil || c.actions.SetSuspended(ctx, a.Tenant, a.Library, *a.Suspended) != nil {
			reject(w, 503)
			return
		}
		answer(w, 200, map[string]bool{"ok": true})
	case "/admin/quota":
		var a struct {
			Tenant   string `json:"tenant_id"`
			Library  string `json:"library_id"`
			MaxItems int    `json:"max_items"`
		}
		if strict(raw, &a) != nil || a.Tenant == "" || a.Library == "" || a.MaxItems < 1 || a.MaxItems > 100000 {
			reject(w, 400)
			return
		}
		if c.actions.SetQuota == nil || c.actions.SetQuota(ctx, a.Tenant, a.Library, a.MaxItems) != nil {
			reject(w, 503)
			return
		}
		answer(w, 200, map[string]bool{"ok": true})
	case "/admin/invitation":
		var a struct {
			Purpose string `json:"purpose"`
			Tenant  string `json:"tenant_id,omitempty"`
		}
		if strict(raw, &a) != nil || (a.Purpose != "new_tenant" && a.Purpose != "existing_tenant") {
			reject(w, 400)
			return
		}
		id, e := secret()
		if e != nil {
			reject(w, 500)
			return
		}
		value, e := secret()
		if e != nil {
			reject(w, 500)
			return
		}
		expires := time.Now().UTC().Add(15 * time.Minute)
		if c.actions.IssueInvitation == nil || c.actions.IssueInvitation(ctx, id, value, a.Purpose, a.Tenant, expires) != nil {
			reject(w, 503)
			return
		}
		answer(w, 200, map[string]string{"invitation": value, "invitation_id": id, "expires_at": expires.Format(time.RFC3339)})
	default:
		reject(w, 404)
	}
}

var _ http.Handler = (*Console)(nil)
var _ webauthn.User = operatorUser{}
