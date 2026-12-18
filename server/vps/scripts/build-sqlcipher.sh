#!/bin/sh
# Isolated, reproducible Linux build of the reference SQLCipher dependency.
set -eu
if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    echo "usage: sh scripts/build-sqlcipher.sh ABSOLUTE_INSTALL_PREFIX [SOURCE_TARBALL]" >&2
    exit 2
fi
case "$1" in /*) prefix=$1;; *) echo "Install prefix must be an absolute path." >&2; exit 2;; esac
temp=$(mktemp -d)
tarball=$temp/sqlcipher.tar.gz
hash=e4a527e38e67090c1d2dc41df28270d16c15f7ca5210a3e7ec4c4b8fda36e28f
if [ "$#" -eq 2 ]; then
    cp "$2" "$tarball"
else
    curl --fail --location --silent --show-error --proto =https --max-time 120 \
        https://archive.ubuntu.com/ubuntu/pool/universe/s/sqlcipher/sqlcipher_4.5.6.orig.tar.gz -o "$tarball"
fi
printf '%s  %s\n' "$hash" "$tarball" | sha256sum -c -
mkdir "$temp/src" "$temp/build"
tar -xf "$tarball" -C "$temp/src" --strip-components=1
(
    cd "$temp/build"
    CFLAGS="-O2 -DSQLITE_HAS_CODEC -DSQLITE_TEMP_STORE=2" LDFLAGS="-lcrypto" \
        "$temp/src/configure" --prefix="$prefix" --enable-tempstore=yes --enable-fts5 --disable-tcl --enable-shared --disable-static
    make -j "${JOBS:-4}" install
)
probe=$(LD_LIBRARY_PATH="$prefix/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" "$prefix/bin/sqlcipher" "$temp/probe.db" <<'SQL'
PRAGMA key='temporary-local-self-test';
PRAGMA temp_store=MEMORY;
CREATE VIRTUAL TABLE f USING fts5(text);
INSERT INTO f VALUES ('cipher-fts-probe');
SELECT text FROM f WHERE f MATCH 'probe';
SQL
)
printf '%s\n' "$probe" | grep -qx 'cipher-fts-probe'
if LC_ALL=C grep -aq 'cipher-fts-probe\|SQLite format 3' "$temp/probe.db"; then
    echo 'SQLCipher probe yielded unexpected plaintext.' >&2
    exit 1
fi
printf 'SQLCipher+FTS5 ready at %s\n' "$prefix"
