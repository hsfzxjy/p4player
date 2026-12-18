"""Seed a new synthetic Flutter test library on an explicitly authorized, running VPS."""
from __future__ import annotations

import argparse
import json
import ssl
from pathlib import Path
from urllib.parse import urlsplit

from contract import Contract
from harness import Node
from native_fixture import provision


class ExistingNode(Node):
    """Reuse HTTPS contract checks without accessing server files or private keys."""

    def __init__(self, origin: str, ca: Path | None):
        parsed = urlsplit(origin)
        if (
            parsed.scheme != "https" or not parsed.hostname or parsed.username is not None
            or parsed.password is not None or parsed.path or parsed.query or parsed.fragment
            or origin != f"https://{parsed.netloc}"
        ):
            raise ValueError("Use a bare HTTPS origin without credentials, paths, or query strings")
        self.origin = origin
        self.port = parsed.port or 443
        self.context = ssl.create_default_context(cafile=str(ca) if ca else None)
        self.contract = Contract()
        self.node_key = None
        self.path = Path("external-test-vps")
        self.request_number = 0


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--origin", required=True, help="Explicitly authorized HTTPS VPS origin")
    parser.add_argument("--ca", type=Path, help="Optional certificate authority PEM confined to the test clients")
    parser.add_argument("--invitations", type=Path, help="Private JSON with seed, windows, android invites; default: stdin")
    parser.add_argument("--defines-dir", required=True, type=Path, help="New private directory for one-use Dart defines")
    args = parser.parse_args()
    with args.invitations.open(encoding="utf-8-sig") if args.invitations else open(0, encoding="utf-8-sig", closefd=False) as private:
        raw = private.read(65537)
    try:
        invites = json.loads(raw)
        if (
            len(raw) > 65536 or not isinstance(invites, dict) or set(invites) != {"seed", "windows", "android"}
            or any(not isinstance(value, str) or not 32 <= len(value) <= 2048 for value in invites.values())
            or len(set(invites.values())) != 3
        ):
            raise ValueError()
    except (ValueError, UnicodeError):
        parser.error("Expected three distinct, nonempty operator invitations (seed, windows, android)")
    node = ExistingNode(args.origin, args.ca)
    args.defines_dir.mkdir(mode=0o700)
    provision(node, invites, args.defines_dir, args.ca)
    print("Synthetic library seeded; one-use Windows and Android defines created in the requested private directory.")


if __name__ == "__main__":
    main()
