//go:build linux && cgo

package storage

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
)

type Store struct {
	path         string
	root         [32]byte
	slots        chan struct{}
	controlSlots chan struct{}
}

func New(path string, key []byte) (*Store, error) {
	if len(key) != 32 {
		return nil, errors.New("wrapping key must be exactly 32 bytes")
	}
	if err := os.MkdirAll(path, 0700); err != nil {
		return nil, err
	}
	s := &Store{path: path, slots: make(chan struct{}, 8), controlSlots: make(chan struct{}, 1)}
	copy(s.root[:], key)
	return s, nil
}
func (s *Store) pathFor(tenant string) string {
	if tenant == "" {
		return filepath.Join(s.path, "control.db")
	}
	d := sha256.Sum256([]byte(tenant))
	return filepath.Join(s.path, hex.EncodeToString(d[:])+".db")
}
func (s *Store) key(tenant string, create bool) ([]byte, error) {
	if tenant == "" {
		m := hmac.New(sha256.New, s.root[:])
		m.Write([]byte("p4player.vps.control.v1"))
		return m.Sum(nil), nil
	}
	path := s.pathFor(tenant) + ".key"
	block, err := aes.NewCipher(s.root[:])
	if err != nil {
		return nil, err
	}
	g, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	aad := []byte("p4player.vps.tenant-key.v1\x00" + tenant)
	decode := func(w []byte) ([]byte, error) {
		if len(w) != 1+g.NonceSize()+32+g.Overhead() || w[0] != 1 {
			return nil, errors.New("invalid wrapped tenant key")
		}
		return g.Open(nil, w[1:1+g.NonceSize()], w[1+g.NonceSize():], aad)
	}
	w, err := os.ReadFile(path)
	if err == nil {
		return decode(w)
	}
	if !errors.Is(err, os.ErrNotExist) || !create {
		return nil, err
	}
	// Losing a wrapper must never turn old encrypted state into a new database.
	if _, e := os.Stat(s.pathFor(tenant)); !errors.Is(e, os.ErrNotExist) {
		return nil, errors.New("tenant key missing for existing database")
	}
	raw := make([]byte, 32)
	nonce := make([]byte, g.NonceSize())
	if _, err = rand.Read(raw); err != nil {
		return nil, err
	}
	defer clear(raw)
	if _, err = rand.Read(nonce); err != nil {
		return nil, err
	}
	w = append([]byte{1}, nonce...)
	w = g.Seal(w, nonce, raw, aad)
	f, err := os.CreateTemp(s.path, ".wrapped-*")
	if err != nil {
		return nil, err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	if _, err = f.Write(w); err != nil {
		return nil, err
	}
	if err = f.Sync(); err != nil {
		return nil, err
	}
	if err = f.Close(); err != nil {
		return nil, err
	}
	if err = os.Link(f.Name(), path); err != nil && !errors.Is(err, os.ErrExist) {
		return nil, err
	}
	dir, err := os.Open(s.path)
	if err != nil {
		return nil, err
	}
	err = dir.Sync()
	_ = dir.Close()
	if err != nil {
		return nil, err
	}
	w, err = os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	return decode(w)
}
func (s *Store) With(ctx context.Context, tenant string, create, write bool, fn func(*Conn) error) error {
	slots := s.slots
	if tenant == "" {
		slots = s.controlSlots
	}
	select {
	case slots <- struct{}{}:
		defer func() { <-slots }()
	case <-ctx.Done():
		return ctx.Err()
	}
	path := s.pathFor(tenant)
	if !create {
		if _, err := os.Stat(path); err != nil {
			return err
		}
	}
	key, err := s.key(tenant, create)
	if err != nil {
		return fmt.Errorf("storage key: %w", err)
	}
	defer clear(key)
	c, err := open(path, key)
	if err != nil {
		return err
	}
	defer c.close()
	if create {
		if err = c.schema(tenant != ""); err != nil {
			return err
		}
	}
	return c.transact(ctx, write, fn)
}
func (c *Conn) Read(name string, dest any) (bool, error) {
	rows, err := c.Query("SELECT payload FROM state WHERE name=?", name)
	if err != nil || len(rows) == 0 {
		return false, err
	}
	data, ok := rows[0][0].([]byte)
	if !ok {
		return false, errors.New("invalid stored payload")
	}
	return true, json.Unmarshal(data, dest)
}
func (c *Conn) Write(name string, v any) error {
	data, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return c.Exec("INSERT INTO state(name,payload) VALUES(?,?) ON CONFLICT(name) DO UPDATE SET payload=excluded.payload", name, data)
}

func (s *Store) Preflight(ctx context.Context) error {
	return s.With(ctx, "", true, false, func(c *Conn) error {
		rows, err := c.Query("SELECT sqlite_compileoption_used('ENABLE_FTS5')")
		if err != nil || len(rows) != 1 || rows[0][0] != int64(1) {
			return errors.New("SQLCipher with ENABLE_FTS5 is required; see server/vps/README.md")
		}
		return nil
	})
}
