#!/bin/sh
# Assemble the minimal scratch filesystem from a trusted Linux service build.
# The binary must use /opt/sqlcipher/lib as its runtime SQLCipher search path.
# When assembling without root, set UID/GID 65532 on /data in the image archive.
set -eu
if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
    echo "usage: sh scripts/package-rootfs.sh EXECUTABLE ABSOLUTE_ROOTFS [ABSOLUTE_SQLCIPHER_LIBDIR]" >&2
    exit 2
fi
binary=$1
root=$2
cipher_libdir=${3:-/opt/sqlcipher/lib}
case "$root" in
    /*) ;;
    *) echo "Rootfs path must be absolute." >&2; exit 2 ;;
esac
case "$cipher_libdir" in
    /*) ;;
    *) echo "SQLCipher library directory must be absolute." >&2; exit 2 ;;
esac
if [ -e "$root" ] || [ -L "$root" ] || [ ! -x "$binary" ] || [ ! -d "$cipher_libdir" ]; then
    echo "Need a trusted executable, existing SQLCipher library directory, and new rootfs path." >&2
    exit 2
fi
dependencies=$(LC_ALL=C LD_LIBRARY_PATH="$cipher_libdir" ldd "$binary")
if printf '%s\n' "$dependencies" | grep -q 'not found'; then
    printf '%s\n' "$dependencies" >&2
    exit 1
fi
libs=$(printf '%s\n' "$dependencies" \
    | awk '$2 == "=>" && substr($3,1,1) == "/" {print $3} substr($1,1,1) == "/" {print $1}' \
    | sort -u)
case "$libs" in
    *"$cipher_libdir"/libsqlcipher.so.*) ;;
    *) echo "No link to the supplied SQLCipher runtime library." >&2; exit 1 ;;
esac
install -D -m 0755 "$binary" "$root/usr/local/bin/p4player-vps"
install -D -m 0644 /etc/ssl/certs/ca-certificates.crt "$root/etc/ssl/certs/ca-certificates.crt"
install -d -m 0700 "$root/data"
if [ "$(id -u)" -eq 0 ]; then chown 65532:65532 "$root/data"; fi
install -d -m 0755 "$root/run/secrets"

# Preserve the ELF interpreter and system library paths. Normalize only the
# reference SQLCipher location, so a local dependency prefix also works.
printf '%s\n' "$libs" | while IFS= read -r lib; do
    case "$lib" in
        "$cipher_libdir"/*) install -D -m 0755 "$lib" "$root/opt/sqlcipher/lib/${lib##*/}" ;;
        /*) cp -L --parents "$lib" "$root/" ;;
        *) exit 1 ;;
    esac
done
