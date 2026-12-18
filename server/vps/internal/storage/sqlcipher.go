//go:build linux && cgo

package storage

/*
#cgo pkg-config: sqlcipher
#include <stdlib.h>
#include <sqlite3.h>

#ifndef SQLITE_HAS_CODEC
int sqlite3_key(sqlite3*, const void*, int);
#endif
static int bind_text(sqlite3_stmt *s,int i,const char *p,int n) {
 return sqlite3_bind_text(s,i,p,n,SQLITE_TRANSIENT);
}
static int bind_blob(sqlite3_stmt *s,int i,const void *p,int n) {
 if (n == 0) return sqlite3_bind_zeroblob(s,i,0);
 return sqlite3_bind_blob(s,i,p,n,SQLITE_TRANSIENT);
}
*/
import "C"

import (
	"context"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"
	"unsafe"
)

type Conn struct{ db *C.sqlite3 }
type Row []any

func open(path string, key []byte) (*Conn, error) {
	z := C.CString(path)
	defer C.free(unsafe.Pointer(z))
	var db *C.sqlite3
	flags := C.int(C.SQLITE_OPEN_READWRITE | C.SQLITE_OPEN_CREATE | C.SQLITE_OPEN_FULLMUTEX)
	if C.sqlite3_open_v2(z, &db, flags, nil) != C.SQLITE_OK {
		if db != nil {
			C.sqlite3_close(db)
		}
		return nil, errors.New("open encrypted database")
	}
	c := &Conn{db}
	C.sqlite3_busy_timeout(db, 1000)
	fail := func(err error) (*Conn, error) { c.close(); return nil, err }
	// A raw key instructs SQLCipher to use the given 32 bytes, not a passphrase KDF.
	raw := []byte("x'" + hex.EncodeToString(key) + "'")
	if C.sqlite3_key(db, unsafe.Pointer(&raw[0]), C.int(len(raw))) != C.SQLITE_OK {
		clear(raw)
		return fail(errors.New("SQLCipher key unavailable"))
	}
	clear(raw)
	rows, err := c.Query("PRAGMA cipher_version")
	if err != nil || len(rows) != 1 || rows[0][0] == "" {
		return fail(errors.New("SQLCipher is required"))
	}
	if _, err = c.Query("SELECT count(*) FROM sqlite_master"); err != nil {
		return fail(errors.New("encrypted database authentication failed"))
	}
	wal, err := c.Query("PRAGMA journal_mode=WAL")
	if err != nil || len(wal) != 1 || wal[0][0] != "wal" {
		return fail(errors.New("encrypted WAL is required on local storage"))
	}
	for _, q := range []string{"PRAGMA temp_store=MEMORY", "PRAGMA foreign_keys=ON", "PRAGMA synchronous=FULL", "PRAGMA trusted_schema=OFF"} {
		if err = c.Exec(q); err != nil {
			return fail(err)
		}
	}
	return c, nil
}
func (c *Conn) close()               { C.sqlite3_close(c.db) }
func (c *Conn) error(rc C.int) error { return fmt.Errorf("SQLCipher error %d", int(rc)) }

func (c *Conn) Query(query string, args ...any) ([]Row, error) {
	z := C.CString(query)
	defer C.free(unsafe.Pointer(z))
	var st *C.sqlite3_stmt
	if rc := C.sqlite3_prepare_v2(c.db, z, -1, &st, nil); rc != C.SQLITE_OK {
		return nil, c.error(rc)
	}
	if st == nil {
		return nil, errors.New("empty SQL statement")
	}
	defer C.sqlite3_finalize(st)
	if int(C.sqlite3_bind_parameter_count(st)) != len(args) {
		return nil, errors.New("incorrect SQL argument count")
	}
	for i, arg := range args {
		idx := C.int(i + 1)
		var rc C.int
		switch v := arg.(type) {
		case string:
			p := C.CString(v)
			rc = C.bind_text(st, idx, p, C.int(len(v)))
			C.free(unsafe.Pointer(p))
		case []byte:
			p := C.CBytes(v)
			rc = C.bind_blob(st, idx, p, C.int(len(v)))
			C.free(p)
		case int64:
			rc = C.sqlite3_bind_int64(st, idx, C.sqlite3_int64(v))
		case int:
			rc = C.sqlite3_bind_int64(st, idx, C.sqlite3_int64(v))
		case nil:
			rc = C.sqlite3_bind_null(st, idx)
		default:
			return nil, fmt.Errorf("unsupported SQLite argument type %T", arg)
		}
		if rc != C.SQLITE_OK {
			return nil, c.error(rc)
		}
	}
	var rows []Row
	for {
		switch rc := C.sqlite3_step(st); rc {
		case C.SQLITE_DONE:
			return rows, nil
		case C.SQLITE_ROW:
			n := int(C.sqlite3_column_count(st))
			row := make(Row, n)
			for i := 0; i < n; i++ {
				col := C.int(i)
				l := C.sqlite3_column_bytes(st, col)
				switch C.sqlite3_column_type(st, col) {
				case C.SQLITE_INTEGER:
					row[i] = int64(C.sqlite3_column_int64(st, col))
				case C.SQLITE_TEXT:
					row[i] = C.GoStringN((*C.char)(unsafe.Pointer(C.sqlite3_column_text(st, col))), l)
				case C.SQLITE_BLOB:
					row[i] = C.GoBytes(C.sqlite3_column_blob(st, col), l)
				}
			}
			rows = append(rows, row)
		default:
			return nil, c.error(rc)
		}
	}
}
func (c *Conn) Exec(query string, args ...any) error { _, err := c.Query(query, args...); return err }
func (c *Conn) transact(ctx context.Context, write bool, fn func(*Conn) error) (err error) {
	if err = ctx.Err(); err != nil {
		return
	}
	begin := "BEGIN"
	if write {
		begin += " IMMEDIATE"
	}
	if err = c.Exec(begin); err != nil {
		return
	}
	defer func() { _ = c.Exec("ROLLBACK") }()
	if !write {
		if err = c.Exec("PRAGMA query_only=ON"); err != nil {
			return
		}
		defer func() { _ = c.Exec("PRAGMA query_only=OFF") }()
	}
	if err = fn(c); err != nil {
		return
	}
	if err = ctx.Err(); err != nil {
		return
	}
	return c.Exec("COMMIT")
}
func (c *Conn) schema(tenant bool) error {
	if err := c.Exec("CREATE TABLE IF NOT EXISTS state (name TEXT PRIMARY KEY, payload BLOB NOT NULL)"); err != nil {
		return err
	}
	if !tenant {
		return nil
	}
	for _, q := range []string{
		"CREATE TABLE IF NOT EXISTS fragment (id INTEGER PRIMARY KEY, video TEXT NOT NULL, field TEXT NOT NULL, key TEXT NOT NULL, original TEXT NOT NULL)",
		"CREATE INDEX IF NOT EXISTS fragment_video ON fragment(video)",
		"CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5(norm, tokenize='unicode61 remove_diacritics 0')",
		"CREATE TABLE IF NOT EXISTS han (term TEXT NOT NULL, fragment INTEGER NOT NULL REFERENCES fragment(id) ON DELETE CASCADE, PRIMARY KEY(term,fragment)) WITHOUT ROWID",
	} {
		if err := c.Exec(q); err != nil {
			return err
		}
	}
	return nil
}
func QuoteFTS(term string) string { return "\"" + strings.ReplaceAll(term, "\"", "\"\"") + "\"" }
