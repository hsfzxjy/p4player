package catalog

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/url"
	"reflect"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf16"
	"unicode/utf8"
)

var uuidPattern = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

func validID(id string) bool {
	if id == "" || utf8.RuneCountInString(id) > 128 {
		return false
	}
	for _, r := range id {
		if unicode.IsControl(r) {
			return false
		}
	}
	return true
}
func validText(s string, maxRunes, maxBytes int) bool {
	return strings.TrimSpace(s) != "" && utf8.RuneCountInString(s) <= maxRunes && len(s) <= maxBytes
}
func validOrigin(s string) bool { return s == "user" || s == "extracted" }
func validParents(ids []string) bool {
	if ids == nil || len(ids) > 32 {
		return false
	}
	seen := map[string]bool{}
	for _, id := range ids {
		if !validID(id) || seen[id] {
			return false
		}
		seen[id] = true
	}
	return true
}
func validCounter(s string) bool {
	if len(s) == 0 || (len(s) > 1 && s[0] == '0') {
		return false
	}
	v, err := strconv.ParseUint(s, 10, 64)
	return err == nil && strconv.FormatUint(v, 10) == s
}

func normalizeURL(raw string) (string, bool) {
	if len(raw) > 2048 {
		return "", false
	}
	uri, err := url.Parse(raw)
	if err != nil || uri.User != nil || uri.Hostname() == "" || uri.Opaque != "" {
		return "", false
	}
	scheme := strings.ToLower(uri.Scheme)
	if scheme != "http" && scheme != "https" {
		return "", false
	}
	for _, r := range raw {
		if unicode.IsControl(r) {
			return "", false
		}
	}
	q, err := url.ParseQuery(uri.RawQuery)
	if err != nil {
		return "", false
	}
	for k := range q {
		if isSecretURLKey(k) {
			return "", false
		}
	}
	// OAuth-style fragments should not be persisted either. Ordinary anchors
	// are preserved alongside query/path semantics.
	if strings.Contains(uri.Fragment, "=") {
		f, err := url.ParseQuery(strings.TrimPrefix(uri.Fragment, "?"))
		if err != nil {
			return "", false
		}
		for k := range f {
			if isSecretURLKey(k) {
				return "", false
			}
		}
	}

	uri.Scheme = scheme
	host := strings.ToLower(uri.Hostname())
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	port := uri.Port()
	if port != "" && !(scheme == "https" && port == "443") && !(scheme == "http" && port == "80") {
		host += ":" + port
	}
	uri.Host = host
	return uri.String(), true
}

func isSecretURLKey(key string) bool {
	key = strings.ToLower(key)
	compact := strings.NewReplacer("-", "", "_", "", ".", "").Replace(key)
	switch compact {
	case "token", "accesstoken", "refreshtoken", "idtoken", "auth", "authkey", "authorization", "signature", "sig", "jwt", "expires", "expire", "keypairid", "policy", "hdnea", "hdnts", "credential", "password", "apikey", "session", "sessionid", "xtoken", "secret", "accesskey":
		return true
	}
	return strings.HasPrefix(key, "x-amz-") || strings.HasPrefix(key, "x-goog-") || strings.HasPrefix(key, "x-ms-") || strings.HasSuffix(compact, "signature")
}

func digestBytes(p []byte) string { v := sha256.Sum256(p); return "sha256:" + hex.EncodeToString(v[:]) }

func decodeOne(raw []byte, out any) error {
	if err := exactJSON(raw, reflect.TypeOf(out)); err != nil {
		return err
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	d.DisallowUnknownFields()
	if err := d.Decode(out); err != nil {
		return err
	}
	if _, err := d.Token(); err != io.EOF {
		return fmt.Errorf("unexpected trailing JSON")
	}
	return nil
}

// The operation wire schema uses only objects, arrays, strings, booleans,
// null, and integer resolution dimensions; reject duplicate names before
// binding fields and use the same canonical preimage for idempotent retries.
func operationDigest(raw []byte) (string, error) {
	if !utf8.Valid(raw) || !validEscapedUnicode(raw) {
		return "", fmt.Errorf("invalid UTF-8")
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	d.UseNumber()
	value, err := parseValue(d, 0)
	if err != nil {
		return "", err
	}
	if _, err = d.Token(); err != io.EOF {
		return "", fmt.Errorf("unexpected trailing JSON")
	}
	canonical, err := appendCanonical([]byte("p4player.operation.v1\x00"), value)
	if err != nil {
		return "", err
	}
	return digestBytes(canonical), nil
}

func parseValue(d *json.Decoder, depth int) (any, error) {
	if depth > 32 {
		return nil, fmt.Errorf("JSON nested too deeply")
	}
	t, err := d.Token()
	if err != nil {
		return nil, err
	}
	switch t {
	case json.Delim('{'):
		out := map[string]any{}
		for d.More() {
			key, err := d.Token()
			if err != nil {
				return nil, err
			}
			k, ok := key.(string)
			if !ok {
				return nil, fmt.Errorf("invalid key")
			}
			if _, ok := out[k]; ok {
				return nil, fmt.Errorf("duplicate key")
			}
			value, err := parseValue(d, depth+1)
			if err != nil {
				return nil, err
			}
			out[k] = value
		}
		end, err := d.Token()
		if err != nil || end != json.Delim('}') {
			return nil, fmt.Errorf("invalid object")
		}
		return out, nil
	case json.Delim('['):
		out := []any{}
		for d.More() {
			value, err := parseValue(d, depth+1)
			if err != nil {
				return nil, err
			}
			out = append(out, value)
		}
		end, err := d.Token()
		if err != nil || end != json.Delim(']') {
			return nil, fmt.Errorf("invalid array")
		}
		return out, nil
	default:
		return t, nil
	}
}

// Inspect escaped surrogate pairs before encoding/json can replace them.
func validEscapedUnicode(raw []byte) bool {
	inString := false
	for i := 0; i < len(raw); i++ {
		if raw[i] == '"' {
			inString = !inString
			continue
		}
		if !inString || raw[i] != 92 {
			continue
		}
		i++
		if i >= len(raw) {
			return false
		}
		if raw[i] != 'u' {
			continue
		}
		if i+4 >= len(raw) {
			return false
		}
		r, err := strconv.ParseUint(string(raw[i+1:i+5]), 16, 16)
		if err != nil {
			return false
		}
		i += 4
		if r >= 0xdc00 && r <= 0xdfff {
			return false
		}
		if r >= 0xd800 && r <= 0xdbff {
			if i+6 >= len(raw) || raw[i+1] != 92 || raw[i+2] != 'u' {
				return false
			}
			next, err := strconv.ParseUint(string(raw[i+3:i+7]), 16, 16)
			if err != nil || next < 0xdc00 || next > 0xdfff {
				return false
			}
			i += 6
		}
	}
	return !inString
}

func exactJSON(raw []byte, t reflect.Type) error {
	for t.Kind() == reflect.Pointer {
		t = t.Elem()
	}
	if bytes.Equal(bytes.TrimSpace(raw), []byte("null")) {
		return fmt.Errorf("null is not allowed")
	}
	if t == reflect.TypeOf(json.RawMessage{}) {
		return nil
	}
	switch t.Kind() {
	case reflect.Struct:
		var fields map[string]json.RawMessage
		if err := json.Unmarshal(raw, &fields); err != nil {
			return err
		}
		keys := map[string]reflect.Type{}
		for i := 0; i < t.NumField(); i++ {
			f := t.Field(i)
			key, _, _ := strings.Cut(f.Tag.Get("json"), ",")
			if key == "" {
				key = f.Name
			}
			if key != "-" {
				keys[key] = f.Type
			}
		}
		for k, v := range fields {
			want, ok := keys[k]
			if !ok {
				return fmt.Errorf("unknown JSON field")
			}
			if err := exactJSON(v, want); err != nil {
				return err
			}
		}
	case reflect.Slice:
		var children []json.RawMessage
		if err := json.Unmarshal(raw, &children); err != nil {
			return err
		}
		for _, v := range children {
			if err := exactJSON(v, t.Elem()); err != nil {
				return err
			}
		}
	}
	return nil
}

func utf16Less(a, b string) bool {
	x, y := utf16.Encode([]rune(a)), utf16.Encode([]rune(b))
	for i := 0; i < len(x) && i < len(y); i++ {
		if x[i] != y[i] {
			return x[i] < y[i]
		}
	}
	return len(x) < len(y)
}
func appendCanonical(dst []byte, v any) ([]byte, error) {
	switch x := v.(type) {
	case map[string]any:
		keys := sortedKeys(x)
		sort.Slice(keys, func(i, j int) bool { return utf16Less(keys[i], keys[j]) })
		dst = append(dst, '{')
		for i, k := range keys {
			if i > 0 {
				dst = append(dst, ',')
			}
			dst = appendString(dst, k)
			dst = append(dst, ':')
			var err error
			dst, err = appendCanonical(dst, x[k])
			if err != nil {
				return nil, err
			}
		}
		return append(dst, '}'), nil
	case []any:
		dst = append(dst, '[')
		for i, v := range x {
			if i > 0 {
				dst = append(dst, ',')
			}
			var err error
			dst, err = appendCanonical(dst, v)
			if err != nil {
				return nil, err
			}
		}
		return append(dst, ']'), nil
	case string:
		return appendString(dst, x), nil
	case bool:
		return strconv.AppendBool(dst, x), nil
	case nil:
		return append(dst, "null"...), nil
	case json.Number:
		f, err := x.Float64()
		if err != nil {
			return nil, err
		}
		if f == 0 {
			return append(dst, '0'), nil
		}
		encoded, err := json.Marshal(f)
		return append(dst, encoded...), err
	}
	return nil, fmt.Errorf("unsupported JSON token")
}
func appendString(dst []byte, s string) []byte {
	dst = append(dst, '"')
	for _, r := range s {
		switch r {
		case '"', '\\':
			dst = append(dst, '\\', byte(r))
		case '\b':
			dst = append(dst, "\\b"...)
		case '\f':
			dst = append(dst, "\\f"...)
		case '\t':
			dst = append(dst, "\\t"...)
		case '\r':
			dst = append(dst, "\\r"...)
		case '\n':
			dst = append(dst, "\\n"...)
		default:
			if r < 32 {
				const h = "0123456789abcdef"
				dst = append(dst, '\\', 'u', '0', '0', h[r>>4], h[r&15])
			} else {
				dst = utf8.AppendRune(dst, r)
			}
		}
	}
	return append(dst, '"')
}
