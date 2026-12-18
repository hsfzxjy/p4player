"""Compare keyed and unkeyed storage using the same FTS5-capable SQLCipher library."""
from __future__ import annotations

import argparse
import ctypes
import json
import os
import tempfile
import time
from pathlib import Path

CALLBACK = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_int,
                            ctypes.POINTER(ctypes.c_char_p), ctypes.POINTER(ctypes.c_char_p))
DB = ctypes.c_void_p
CP = ctypes.c_char_p


class SQLite:
    def __init__(self, library: Path):
        self.lib = ctypes.CDLL(str(library.resolve()))
        self.lib.sqlite3_open.argtypes = [CP, ctypes.POINTER(DB)]
        self.lib.sqlite3_close.argtypes = [DB]
        self.lib.sqlite3_exec.argtypes = [DB, CP, CALLBACK, ctypes.c_void_p, ctypes.POINTER(CP)]
        self.lib.sqlite3_free.argtypes = [ctypes.c_void_p]

    def open(self, path: Path, key: bytes | None) -> DB:
        conn = DB()
        code = self.lib.sqlite3_open(os.fsencode(path), ctypes.byref(conn))
        if code != 0:
            if conn:
                self.close(conn)
            raise RuntimeError(f"sqlite3_open failed: {code}")
        if key:
            self.exec(conn, f"""PRAGMA key="x'{key.hex()}'";""")
        self.exec(conn, "PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA temp_store=MEMORY;")
        return conn

    def close(self, conn: DB) -> None:
        if self.lib.sqlite3_close(conn) != 0:
            raise RuntimeError("sqlite3_close failed")

    def exec(self, conn: DB, sql: str) -> list[str]:
        results = []
        @CALLBACK
        def visit(_, count, values, __):
            results.extend(values[j].decode("utf-8") for j in range(count) if values[j])
            return 0
        err = CP()
        code = self.lib.sqlite3_exec(conn, sql.encode(), visit, None, ctypes.byref(err))
        if code != 0:
            try:
                # No runtime input is accepted into SQL: rows and a disposable key are synthesized.
                raise RuntimeError(f"sqlite3_exec {code}: {err.value.decode() if err.value else ''}")
            finally:
                if err:
                    self.lib.sqlite3_free(err)
        return results


def run_profile(db: SQLite, path: Path, size: int, repetitions: int, key: bytes | None) -> dict:
    with_setup = db.open(path, key)
    try:
        db.exec(with_setup, """CREATE TABLE fragment(id INTEGER PRIMARY KEY, video TEXT, field TEXT, original TEXT);
        CREATE VIRTUAL TABLE words USING fts5(norm);
        CREATE TABLE han(term TEXT,fragment INTEGER,PRIMARY KEY(term,fragment));""")
        started = time.perf_counter()
        for start in range(1, size + 1, 100):
            sql = ["BEGIN IMMEDIATE;"]
            for row in range(start, min(start + 100, size + 1)):
                text = f"benchmark storage fixture \u732b {row}"
                sql.extend([
                    f"INSERT INTO fragment VALUES({row},'v{row:08d}','title','{text}');",
                    f"INSERT INTO words(rowid,norm) VALUES({row},'{text}');",
                    f"INSERT INTO han VALUES('\u732b',{row});",
                ])
            sql.append("COMMIT;")
            db.exec(with_setup, "\n".join(sql))
        seconds = time.perf_counter() - started
        assert db.exec(with_setup, "SELECT count(*) FROM words WHERE words MATCH 'benchmark';") == [str(size)]
    finally:
        db.close(with_setup)
    assert path.read_bytes().startswith(b"SQLite format 3") == (key is None)
    started = time.perf_counter()
    conn = db.open(path, key)
    first_sql = "SELECT f.video FROM han h JOIN fragment f ON f.id=h.fragment WHERE term='\u732b' AND h.fragment>0 ORDER BY h.fragment LIMIT 50;"
    next_sql = first_sql.replace("h.fragment>0", "h.fragment>50")
    try:
        first = db.exec(conn, first_sql)
        reopen_ms = (time.perf_counter() - started) * 1000
        assert len(first) == min(size, 50)
        assert len(db.exec(conn, next_sql)) == max(0, min(size - 50, 50))
        def warm(sql):
            durations = []
            for _ in range(repetitions):
                t = time.perf_counter()
                db.exec(conn, sql)
                durations.append((time.perf_counter() - t) * 1000)
            durations.sort()
            return {"p50_ms": round(durations[len(durations)//2], 3),
                    "p95_ms": round(durations[min(len(durations)-1, int(len(durations)*0.95))], 3)}
        return {"ingest_records_per_s": round(size / seconds, 1), "reopen_and_first_ms": round(reopen_ms, 3),
                "warm_first": warm(first_sql), "warm_next": warm(next_sql)}
    finally:
        db.close(conn)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--library", type=Path, required=True, help="absolute path to FTS5-enabled libsqlcipher.so")
    parser.add_argument("--records", type=int, default=10000)
    parser.add_argument("--repeat", type=int, default=100)
    args = parser.parse_args()
    if args.records < 100 or args.repeat < 1:
        parser.error("use at least 100 records and one repeat")
    db = SQLite(args.library)
    with tempfile.TemporaryDirectory(prefix="p4player-storage-benchmark-") as work:
        root = Path(work)
        profiles = {
            "unencrypted_fixture": run_profile(db, root / "unencrypted.db", args.records, args.repeat, None),
            "encrypted_fixture": run_profile(db, root / "encrypted.db", args.records, args.repeat, os.urandom(32)),
        }
    print(json.dumps({"profiles": profiles, "records": args.records, "repeat": args.repeat,
                      "scope": "same library, equivalent synthetic index; OS caches not cleared; excludes HTTP and application ranking"}, indent=2))


if __name__ == "__main__":
    main()
