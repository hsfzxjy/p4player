package identity

import (
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"sort"
	"strconv"
	"strings"
	"unicode/utf16"
	"unicode/utf8"
)

type Object = map[string]any

func DecodeObject(raw []byte) (Object, error) {
	if !utf8.Valid(raw) || !validEscapes(raw) {
		return nil, errors.New("invalid Unicode")
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	d.UseNumber()
	x, err := decode(d, 0)
	if err != nil {
		return nil, err
	}
	if _, err = d.Token(); err != io.EOF {
		return nil, errors.New("invalid JSON trailing data")
	}
	o, ok := x.(map[string]any)
	if !ok {
		return nil, errors.New("expected object")
	}
	return o, nil
}

func validEscapes(b []byte) bool {
	quoted := false
	for i := 0; i < len(b); i++ {
		switch b[i] {
		case '"':
			quoted = !quoted
		case '\\':
			if !quoted || i+1 >= len(b) {
				return false
			}
			i++
			if b[i] != 'u' {
				continue
			}
			if i+4 >= len(b) {
				return false
			}
			a, e := strconv.ParseUint(string(b[i+1:i+5]), 16, 16)
			if e != nil {
				return false
			}
			i += 4
			if a >= 0xdc00 && a <= 0xdfff {
				return false
			}
			if a >= 0xd800 && a <= 0xdbff {
				if i+6 >= len(b) || b[i+1] != '\\' || b[i+2] != 'u' {
					return false
				}
				z, e := strconv.ParseUint(string(b[i+3:i+7]), 16, 16)
				if e != nil || z < 0xdc00 || z > 0xdfff {
					return false
				}
				i += 6
			}
		}
	}
	return !quoted
}
func decode(d *json.Decoder, depth int) (any, error) {
	if depth > 64 {
		return nil, errors.New("JSON nesting limit")
	}
	t, e := d.Token()
	if e != nil {
		return nil, e
	}
	switch t {
	case json.Delim('{'):
		m := Object{}
		for d.More() {
			k, e := d.Token()
			if e != nil {
				return nil, e
			}
			key, ok := k.(string)
			if !ok {
				return nil, errors.New("invalid key")
			}
			if _, dup := m[key]; dup {
				return nil, errors.New("duplicate key")
			}
			v, e := decode(d, depth+1)
			if e != nil {
				return nil, e
			}
			m[key] = v
		}
		end, e := d.Token()
		if e != nil || end != json.Delim('}') {
			return nil, errors.New("invalid object")
		}
		return m, nil
	case json.Delim('['):
		a := []any{}
		for d.More() {
			v, e := decode(d, depth+1)
			if e != nil {
				return nil, e
			}
			a = append(a, v)
		}
		end, e := d.Token()
		if e != nil || end != json.Delim(']') {
			return nil, errors.New("invalid array")
		}
		return a, nil
	case json.Delim('}'), json.Delim(']'):
		return nil, errors.New("unexpected closing delimiter")
	default:
		return t, nil
	}
}

func Canonical(v any) ([]byte, error) {
	var b bytes.Buffer
	if err := encode(&b, v); err != nil {
		return nil, err
	}
	return b.Bytes(), nil
}
func lessUTF16(a, b string) bool {
	x, y := utf16.Encode([]rune(a)), utf16.Encode([]rune(b))
	for i := 0; i < len(x) && i < len(y); i++ {
		if x[i] != y[i] {
			return x[i] < y[i]
		}
	}
	return len(x) < len(y)
}
func quote(b *bytes.Buffer, s string) error {
	if !utf8.ValidString(s) {
		return errors.New("invalid UTF8 string")
	}
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"', '\\':
			b.WriteByte('\\')
			b.WriteRune(r)
		case '\b':
			b.WriteString("\\b")
		case '\t':
			b.WriteString("\\t")
		case '\n':
			b.WriteString("\\n")
		case '\f':
			b.WriteString("\\f")
		case '\r':
			b.WriteString("\\r")
		default:
			if r < 32 {
				fmt.Fprintf(b, "\\u%04x", r)
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return nil
}
func numeral(b *bytes.Buffer, f float64) error {
	if math.IsInf(f, 0) || math.IsNaN(f) {
		return errors.New("not a finite number")
	}
	if f == 0 {
		b.WriteByte('0')
		return nil
	}
	a := math.Abs(f)
	var s string
	if a >= 1e-6 && a < 1e21 {
		s = strconv.FormatFloat(f, 'f', -1, 64)
	} else {
		s = strconv.FormatFloat(f, 'e', -1, 64)
		s = strings.Replace(s, "e-0", "e-", 1)
		s = strings.Replace(s, "e+0", "e+", 1)
	}
	b.WriteString(s)
	return nil
}
func encode(b *bytes.Buffer, v any) error {
	switch x := v.(type) {
	case nil:
		b.WriteString("null")
	case string:
		return quote(b, x)
	case bool:
		b.WriteString(strconv.FormatBool(x))
	case json.Number:
		f, e := x.Float64()
		if e != nil {
			return e
		}
		return numeral(b, f)
	case float64:
		return numeral(b, x)
	case int:
		return numeral(b, float64(x))
	case int64:
		return numeral(b, float64(x))
	case uint64:
		return numeral(b, float64(x))
	case map[string]any:
		keys := make([]string, 0, len(x))
		for k := range x {
			keys = append(keys, k)
		}
		sort.Slice(keys, func(i, j int) bool { return lessUTF16(keys[i], keys[j]) })
		b.WriteByte('{')
		for i, k := range keys {
			if i != 0 {
				b.WriteByte(',')
			}
			if e := quote(b, k); e != nil {
				return e
			}
			b.WriteByte(':')
			if e := encode(b, x[k]); e != nil {
				return e
			}
		}
		b.WriteByte('}')
	case []any:
		b.WriteByte('[')
		for i, z := range x {
			if i != 0 {
				b.WriteByte(',')
			}
			if e := encode(b, z); e != nil {
				return e
			}
		}
		b.WriteByte(']')
	default:
		raw, e := json.Marshal(v)
		if e != nil {
			return e
		}
		d := json.NewDecoder(bytes.NewReader(raw))
		d.UseNumber()
		z, e := decode(d, 0)
		if e != nil {
			return e
		}
		return encode(b, z)
	}
	return nil
}
func Preimage(label string, o Object) ([]byte, error) {
	b, e := Canonical(o)
	if e != nil {
		return nil, e
	}
	return append([]byte("p4player."+label+".v1\x00"), b...), nil
}
func HashRaw(in []byte) string { h := sha256.Sum256(in); return "sha256:" + hex.EncodeToString(h[:]) }
func Digest(label string, o Object) (string, error) {
	p, e := Preimage(label, o)
	if e != nil {
		return "", e
	}
	return HashRaw(p), nil
}
func TenantID(pub ed25519.PublicKey) string {
	d := sha256.Sum256(append([]byte("p4player.tenant-id.v1\x00"), pub...))
	return "p4t1_" + base64.RawURLEncoding.EncodeToString(d[:])
}
func Encode64(raw []byte) string { return base64.RawURLEncoding.EncodeToString(raw) }
func Decode64(s string, size int) ([]byte, error) {
	r, e := base64.RawURLEncoding.Strict().DecodeString(s)
	if e != nil || size >= 0 && len(r) != size || Encode64(r) != s {
		return nil, errors.New("invalid base64url")
	}
	return r, nil
}
func Sign(label string, key ed25519.PrivateKey, scope, signer, value Object) (string, error) {
	if len(key) != ed25519.PrivateKeySize {
		return "", errors.New("invalid signing key")
	}
	p, e := Preimage(label, Object{"scope": scope, "signer": signer, "value": value})
	if e != nil {
		return "", e
	}
	return Encode64(ed25519.Sign(key, p)), nil
}
func Verify(label string, key ed25519.PublicKey, sig string, scope, signer, value Object) bool {
	raw, e := Decode64(sig, ed25519.SignatureSize)
	if e != nil || len(key) != ed25519.PublicKeySize {
		return false
	}
	p, e := Preimage(label, Object{"scope": scope, "signer": signer, "value": value})
	return e == nil && ed25519.Verify(key, p, raw)
}
func Without(o Object, omit ...string) Object {
	out := Object{}
	for k, v := range o {
		keep := true
		for _, s := range omit {
			if k == s {
				keep = false
				break
			}
		}
		if keep {
			out[k] = v
		}
	}
	return out
}
func Obj(x any) Object { o, _ := x.(map[string]any); return o }
func Str(x any) string { s, _ := x.(string); return s }
func Arr(x any) []any  { a, _ := x.([]any); return a }
func Counter(n string) (uint64, error) {
	if n == "" || len(n) > 1 && n[0] == '0' {
		return 0, errors.New("noncanonical counter")
	}
	for _, c := range n {
		if c < '0' || c > '9' {
			return 0, errors.New("noncanonical counter")
		}
	}
	return strconv.ParseUint(n, 10, 64)
}
