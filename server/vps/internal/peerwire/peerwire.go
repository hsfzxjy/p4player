// Package peerwire implements the deliberately small, fixed RFC 9421 profile
// documented by P4Player. Authorization and nonce persistence belong to the
// caller; a valid transport signature does not confer federation membership.
package peerwire

import (
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

const validity = 60 * time.Second
const futureSkew = 5 * time.Second

const (
	signatureInputField = "Signature-Input"
	signatureField      = "Signature"
	digestField         = "Content-Digest"
)

type component struct{ spec, value string }

func SignRequest(req *http.Request, body []byte, key ed25519.PrivateKey, keyID string, now time.Time) error {
	if req == nil || req.URL == nil {
		return errors.New("request URL missing")
	}
	if req.Header == nil {
		req.Header = make(http.Header)
	}
	if req.Header.Get("Content-Type") == "" {
		req.Header.Set("Content-Type", "application/json")
	}
	req.Header.Set(digestField, digest(body))
	c, e := requestComponents(req, req.URL.String())
	if e != nil {
		return e
	}
	return sign(req.Header, c, key, keyID, now)
}

func VerifyRequest(req *http.Request, targetURI string, body []byte, key ed25519.PublicKey, keyID string, now time.Time) (string, time.Time, error) {
	if req == nil {
		return "", time.Time{}, errors.New("request missing")
	}
	if e := checkBody(req.Header, body); e != nil {
		return "", time.Time{}, e
	}
	c, e := requestComponents(req, targetURI)
	if e != nil {
		return "", time.Time{}, e
	}
	return verify(req.Header, c, key, keyID, now)
}

func SignResponse(headers http.Header, status int, req *http.Request, targetURI string, body []byte, key ed25519.PrivateKey, keyID string, now time.Time) error {
	if headers == nil || req == nil {
		return errors.New("response headers or bound request missing")
	}
	if headers.Get("Content-Type") == "" {
		headers.Set("Content-Type", "application/json")
	}
	if e := checkChunkLength(headers, len(body)); e != nil {
		return e
	}
	headers.Set(digestField, digest(body))
	c, e := responseComponents(headers, status, req, targetURI)
	if e != nil {
		return e
	}
	return sign(headers, c, key, keyID, now)
}

func VerifyResponse(res *http.Response, req *http.Request, targetURI string, body []byte, key ed25519.PublicKey, keyID string, now time.Time) (string, time.Time, error) {
	if req == nil || res == nil {
		return "", time.Time{}, errors.New("response or bound request missing")
	}
	if e := checkBody(res.Header, body); e != nil {
		return "", time.Time{}, e
	}
	if e := checkChunkLength(res.Header, len(body)); e != nil {
		return "", time.Time{}, e
	}
	c, e := responseComponents(res.Header, res.StatusCode, req, targetURI)
	if e != nil {
		return "", time.Time{}, e
	}
	return verify(res.Header, c, key, keyID, now)
}

func digest(body []byte) string {
	v := sha256.Sum256(body)
	return "sha-256=:" + base64.StdEncoding.EncodeToString(v[:]) + ":"
}

func header(h http.Header, name string) (string, error) {
	// Single-valued fields only in the fixed peer profile. Do not accept a
	// second field line or list member then accidentally validate its prefix.
	v := h.Values(name)
	if len(v) != 1 {
		return "", fmt.Errorf("expected exactly one %s field", name)
	}
	x := strings.Trim(v[0], " \t")
	if x == "" {
		return "", fmt.Errorf("empty %s field", name)
	}
	for _, r := range x {
		if r < 32 || r >= 127 {
			return "", fmt.Errorf("invalid %s field", name)
		}
	}
	return x, nil
}

func checkBody(h http.Header, body []byte) error {
	got, e := header(h, digestField)
	if e != nil {
		return e
	}
	if subtle.ConstantTimeCompare([]byte(got), []byte(digest(body))) != 1 {
		return errors.New("body digest mismatch")
	}
	return nil
}

func media(h http.Header) (string, error) {
	x, e := header(h, "Content-Type")
	if e != nil {
		return "", e
	}
	switch x {
	case "application/json", "application/json; charset=utf-8", "application/octet-stream", "application/problem+json":
		return x, nil
	default:
		return "", errors.New("unsupported signed content type")
	}
}
func checkChunkLength(h http.Header, size int) error {
	if h.Get("Content-Type") != "application/octet-stream" {
		return nil
	}
	v, e := header(h, "P4P-Chunk-Length")
	if e != nil {
		return e
	}
	if v != strconv.Itoa(size) || size < 1 || size > 1048576 {
		return errors.New("chunk length does not match body or limit")
	}
	return nil
}

func checkedTarget(raw string) bool {
	u, e := url.Parse(raw)
	return e == nil && u.Scheme == "https" && u.Host != "" && u.Path != "" && u.User == nil && u.Fragment == "" && u.Opaque == ""
}
func requestComponents(req *http.Request, target string) ([]component, error) {
	if req.Method != "POST" || !checkedTarget(target) {
		return nil, errors.New("invalid peer method or target URI")
	}
	m, e := media(req.Header)
	if e != nil {
		return nil, e
	}
	d, e := header(req.Header, digestField)
	if e != nil {
		return nil, e
	}
	return []component{{"\"@method\"", req.Method}, {"\"@target-uri\"", target}, {"\"content-type\"", m}, {"\"content-digest\"", d}}, nil
}
func responseComponents(h http.Header, status int, req *http.Request, target string) ([]component, error) {
	if status < 100 || status > 599 {
		return nil, errors.New("invalid response status")
	}
	m, e := media(h)
	if e != nil {
		return nil, e
	}
	d, e := header(h, digestField)
	if e != nil {
		return nil, e
	}
	r, e := requestComponents(req, target)
	if e != nil {
		return nil, e
	}
	out := []component{{"\"@status\"", strconv.Itoa(status)}, {"\"content-type\"", m}, {"\"content-digest\"", d}}
	for _, i := range []int{0, 1, 3} {
		x := r[i]
		x.spec += ";req"
		out = append(out, x)
	}
	if m == "application/octet-stream" {
		for _, name := range []string{"p4p-chunk-offset", "p4p-chunk-length"} {
			v, e := header(h, name)
			if e != nil {
				return nil, e
			}
			n, e := strconv.ParseUint(v, 10, 64)
			if e != nil || strconv.FormatUint(n, 10) != v {
				return nil, errors.New("invalid chunk bound")
			}
			out = append(out, component{"\"" + name + "\"", v})
		}
	}
	return out, nil
}
func inner(c []component) string {
	l := make([]string, len(c))
	for i, x := range c {
		l[i] = x.spec
	}
	return "(" + strings.Join(l, " ") + ")"
}
func signatureBase(c []component, params string) []byte {
	s := make([]string, 0, len(c)+1)
	for _, x := range c {
		s = append(s, x.spec+": "+x.value)
	}
	s = append(s, "\"@signature-params\": "+params)
	return []byte(strings.Join(s, "\n"))
}
func visible(s string) bool {
	if len(s) < 1 || len(s) > 128 {
		return false
	}
	for _, c := range s {
		if c < 33 || c > 126 || c == '"' || c == '\\' || c == ';' || c == ',' {
			return false
		}
	}
	return true
}
func sign(h http.Header, c []component, key ed25519.PrivateKey, keyID string, now time.Time) error {
	if len(key) != ed25519.PrivateKeySize || !visible(keyID) || now.Unix() < 0 {
		return errors.New("invalid signing key, identity or clock")
	}
	p := make([]byte, 32)
	if _, e := rand.Read(p); e != nil {
		return e
	}
	nonce := base64.RawURLEncoding.EncodeToString(p)
	params := fmt.Sprintf("%s;created=%d;expires=%d;keyid=\"%s\";nonce=\"%s\";alg=\"ed25519\"", inner(c), now.Unix(), now.Add(validity).Unix(), keyID, nonce)
	b := ed25519.Sign(key, signatureBase(c, params))
	h.Set(signatureInputField, "p4p="+params)
	h.Set(signatureField, "p4p=:"+base64.StdEncoding.EncodeToString(b)+":")
	return nil
}

type signatureParams struct {
	keyID, nonce     string
	created, expires int64
}

func parseParams(full, expectedInner string) (signatureParams, error) {
	out := signatureParams{}
	if !strings.HasPrefix(full, "p4p="+expectedInner+";") {
		return out, errors.New("unexpected signature component profile")
	}
	rest := strings.TrimPrefix(full, "p4p="+expectedInner+";")
	seen := map[string]bool{}
	for _, p := range strings.Split(rest, ";") {
		k, v, ok := strings.Cut(p, "=")
		if !ok || seen[k] {
			return out, errors.New("malformed or duplicate signature parameter")
		}
		seen[k] = true
		switch k {
		case "created", "expires":
			n, e := strconv.ParseInt(v, 10, 64)
			if e != nil || n < 0 || n > 999999999999999 || strconv.FormatInt(n, 10) != v {
				return out, errors.New("invalid signature timestamp")
			}
			if k == "created" {
				out.created = n
			} else {
				out.expires = n
			}
		case "nonce", "keyid", "alg":
			if len(v) < 2 || v[0] != '"' || v[len(v)-1] != '"' || !visible(v[1:len(v)-1]) {
				return out, errors.New("invalid signature text parameter")
			}
			v = v[1 : len(v)-1]
			switch k {
			case "nonce":
				out.nonce = v
			case "keyid":
				out.keyID = v
			case "alg":
				if v != "ed25519" {
					return out, errors.New("unexpected signature algorithm")
				}
			}
		default:
			return out, errors.New("unsupported signature parameter")
		}
	}
	if out.nonce == "" || out.keyID == "" || !seen["created"] || !seen["expires"] || out.expires <= out.created || out.expires-out.created > int64(validity/time.Second) {
		return out, errors.New("incomplete signature parameters")
	}
	return out, nil
}
func verify(h http.Header, c []component, key ed25519.PublicKey, keyID string, now time.Time) (string, time.Time, error) {
	if len(key) != ed25519.PublicKeySize || !visible(keyID) {
		return "", time.Time{}, errors.New("invalid verification key")
	}
	input, e := header(h, signatureInputField)
	if e != nil {
		return "", time.Time{}, e
	}
	p, e := parseParams(input, inner(c))
	if e != nil {
		return "", time.Time{}, e
	}
	if p.keyID != keyID || p.created > now.Add(futureSkew).Unix() || p.expires <= now.Unix() {
		return "", time.Time{}, errors.New("wrong signing identity or expired transport proof")
	}
	s, e := header(h, signatureField)
	if e != nil {
		return "", time.Time{}, e
	}
	if !strings.HasPrefix(s, "p4p=:") || !strings.HasSuffix(s, ":") {
		return "", time.Time{}, errors.New("invalid Signature field")
	}
	x := strings.TrimSuffix(strings.TrimPrefix(s, "p4p=:"), ":")
	raw, e := base64.StdEncoding.Strict().DecodeString(x)
	if e != nil || len(raw) != ed25519.SignatureSize || base64.StdEncoding.EncodeToString(raw) != x || !ed25519.Verify(key, signatureBase(c, strings.TrimPrefix(input, "p4p=")), raw) {
		return "", time.Time{}, errors.New("invalid peer signature")
	}
	return p.nonce, time.Unix(p.expires, 0).UTC(), nil
}
