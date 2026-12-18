"""Prepare a disposable real VPS for the native Flutter integration test."""
from __future__ import annotations

import argparse
import base64
import json
import os
import signal
import tempfile
from pathlib import Path
from threading import Event

from contract import Contract
from harness import Node, PKI
from library import Device, Library, uid
from scenarios import applied, op
from wire import digest, public_key, sign

PLATFORMS = ("windows", "android")
VIDEO = uid("flutter-vps/seed")
PAGE = "https://watch.example.invalid/native-vps-fixture"
TITLE = "P4Player fixture 海燈"
CONTEXT = "Shared fixture text 湖"


def define_file(path: Path, values: dict):
    fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as output:
        json.dump(values, output, ensure_ascii=False)


def provision(node: Node, invitations: dict[str, str], defines_dir: Path, ca: Path | None) -> list[Path]:
    """Seed only a new synthetic tenant; never read or modify an existing library."""
    lib = Library("flutter-vps")
    lib.enter(node, invitations["seed"])
    lib.call(node, "/v1/capabilities", {})
    assert lib.charter and lib.current
    delegation = {"charter_digest": digest("charter-id", lib.charter), "key_version": "1", "key": public_key(lib.owner_key)}
    delegation["signature"] = sign(lib.genesis_key, "owner-delegation", lib.scope, {"role": "genesis"}, delegation)
    applied(lib, node, [
        op("video.upsert", VIDEO, "flutter-vps/seed", title=TITLE, page_url=PAGE),
        op("favorite.add", VIDEO, "flutter-vps/favorite", generation="flutter-native-seed"),
        op("context.add", VIDEO, "flutter-vps/context", passage_id="fixture", text=CONTEXT, origin="user"),
        op("playback_source.set", VIDEO, "flutter-vps/playback", source={
            "source_id": "fixture-page", "revision_id": "fixture-page-v1", "parents": [],
            "kind": "web_page", "url": PAGE,
        }),
    ])
    filenames = []
    try:
        for platform in PLATFORMS:
            secret = lib.issue_pairing_secret(node, Device(f"flutter-vps/{platform}"), lifetime_seconds=14 * 60)
            path = defines_dir / (platform + ".json")
            define_file(path, {
                "P4PLAYER_VPS_ORIGIN": node.origin,
                "P4PLAYER_VPS_CA_B64": base64.b64encode(ca.read_bytes()).decode("ascii") if ca else "",
                "P4PLAYER_VPS_PAIRING_B64": base64.b64encode(json.dumps({
                    "version": 1, "origin": node.origin, "invitation": secret,
                    "charter": lib.charter, "owner_delegations": [delegation], "federation": lib.current,
                }, separators=(",", ":")).encode()).decode("ascii"),
                "P4PLAYER_VPS_OPERATOR_INVITE": invitations[platform],
                "P4PLAYER_VPS_PLATFORM": platform,
            })
            filenames.append(path)
    except BaseException:
        for path in filenames:
            path.unlink(missing_ok=True)
        raise
    return filenames



def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", required=True, type=Path, help="Native p4player-vps executable")
    parser.add_argument("--defines-dir", required=True, type=Path, help="New private folder for one-use Dart defines")
    args = parser.parse_args()
    if not args.binary.is_file():
        parser.error("--binary does not name a file")
    args.defines_dir.mkdir(mode=0o700)
    stopped = Event()
    for sig in (signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, lambda _signal, _frame: stopped.set())
    filenames = []
    with tempfile.TemporaryDirectory(prefix="p4player-native-vps-") as tmp:
        base = Path(tmp)
        try:
            node = Node(args.binary.resolve(), base, "native-vps", PKI(base), Contract())
            invitations = {name: node.invite("new_tenant") for name in ("seed", *PLATFORMS)}
            node.start()
            filenames = provision(node, invitations, args.defines_dir, node.ca)
            print(f"Native VPS test fixture ready on loopback:{node.port}", flush=True)
            print("Dart defines are short-lived private test credentials. Do not commit them.", flush=True)
            while not stopped.wait(1.0):
                if not node.running():
                    raise RuntimeError("fixture VPS terminated")
        finally:
            for path in filenames:
                path.unlink(missing_ok=True)
            if "node" in locals():
                node.close()


if __name__ == "__main__":
    main()
