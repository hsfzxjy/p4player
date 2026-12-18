"""Run P4Player contract checks against isolated real VPS subprocesses."""
from __future__ import annotations

import argparse
import base64
import json
import re
import tempfile
import time
from pathlib import Path

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

from contract import Contract
from harness import Node, PKI
from legacy import legacy_import
from library import uid
from scenarios import (
    applied, bootstrap, device_lifecycle, encrypted_isolation, federated, hostile_envelopes,
    op, replica_search, search, unicode_search,
)
from wire import digest, preimage, raw_digest

SCENARIOS = {
    "search": unicode_search,
    "device-lifecycle": device_lifecycle,
    "encrypted-isolation": encrypted_isolation,
    "admission-and-auth": hostile_envelopes,
    "federation-and-absorption": federated,
    "replica-search": replica_search,
    "legacy-import": legacy_import,
}


def check_fixtures() -> None:
    fixture_path = Path(__file__).resolve().parents[3] / "docs/api/signing-vectors-v1.json"
    data = json.loads(fixture_path.read_bytes())
    key = Ed25519PublicKey.from_public_bytes(base64.urlsafe_b64decode(data["public_key"] + "="))
    for vector in data["vectors"]:
        msg = preimage(vector["label"], vector["object"])
        sig = base64.urlsafe_b64decode(vector["signature"] + "==")
        assert msg.hex() == vector["preimage_hex"] and raw_digest(msg) == vector["sha256"]
        key.verify(sig, msg)
        wrong = {"scope": {**vector["object"]["scope"], "library_id": "unrelated"}, **{
            k: v for k, v in vector["object"].items() if k != "scope"
        }}
        try:
            key.verify(sig, preimage(vector["label"], wrong))
        except InvalidSignature:
            pass
        else:
            raise AssertionError("a signature was accepted for a different library")
    manifest = next(v["object"]["value"] for v in data["vectors"] if v["label"] == "owner-manifest")
    assert digest("manifest", manifest) == data["manifest_digest"]
    count = Contract().check_shape_examples()
    print(f"PASS OpenAPI examples ({count} request/response fixtures)", flush=True)
    print(f"PASS harness signing fixtures ({len(data['vectors'])} vectors and scope-negative checks)", flush=True)


def check_gate() -> None:
    """Exercise the test transport helper, not a service acceptance case."""
    import http.client
    import http.server
    import ssl
    import threading
    from concurrent.futures import ThreadPoolExecutor
    from transport_gate import FaultGate

    request = b'{"fixture":"opaque-bytes"}'
    probe = {}

    class Backend(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            probe["host"] = self.headers["Host"]
            probe["payload"] = self.rfile.read(int(self.headers["Content-Length"]))
            self.send_response_only(200)
            self.send_header("X-Fixture-Signature", "unchanged")
            self.send_header("Content-Length", str(len(request)))
            self.end_headers()
            self.wfile.write(request)

    with tempfile.TemporaryDirectory(prefix="p4player-vps-gate-") as tmp:
        base = Path(tmp)
        pki = PKI(base)
        cert, key = pki.leaf(base)
        client_tls = ssl.create_default_context(cafile=str(pki.ca))
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Backend)
        server_tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        server_tls.load_cert_chain(cert, key)
        server.socket = server_tls.wrap_socket(server.socket, server_side=True)
        worker = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.04}, daemon=True)
        worker.start()
        gate = FaultGate(server.server_port, client_tls, cert, key)
        gate.hold_next_success("/fixture")
        def send():
            connection = http.client.HTTPSConnection("127.0.0.1", gate.port, context=client_tls, timeout=3)
            try:
                connection.request("POST", "/fixture", request, {"Content-Type": "application/json"})
                result = connection.getresponse()
                return result.headers["X-Fixture-Signature"], result.read()
            finally:
                connection.close()
        try:
            with ThreadPoolExecutor(max_workers=1) as pool:
                waiting = pool.submit(send)
                try:
                    assert gate.reached.wait(2) and not waiting.done()
                    assert probe == {"host": f"127.0.0.1:{gate.port}", "payload": request}
                finally:
                    gate.release.set()
                assert waiting.result(timeout=3) == ("unchanged", request)
        finally:
            gate.close()
            server.shutdown()
            server.server_close()
            worker.join(timeout=2)
    print("PASS test TLS gate (byte-preserving delayed response)", flush=True)


def benchmark(make_node, size: int, reps: int) -> None:
    node = make_node("benchmark")
    lib = bootstrap(node, "benchmark")
    started = time.perf_counter()
    for begin in range(0, size, 100):
        operations = [
            op("video.upsert", uid(f"bench-video-{n}"), f"bench-upsert-{n}",
               title=f"benchmark collection \u732b entry{n}")
            for n in range(begin, min(size, begin + 100))
        ]
        applied(lib, node, operations)
    elapsed = time.perf_counter() - started
    started = time.perf_counter()
    node.restart(abrupt=False)
    lib.renew(node)
    restart_and_auth = time.perf_counter() - started
    started = time.perf_counter()
    first = search(lib, node, "\u732b", limit=5)
    cold = time.perf_counter() - started
    assert len(first["hits"]) == min(5, size)
    warm_milliseconds = []
    later_milliseconds = []
    for _ in range(reps):
        started = time.perf_counter()
        warm = search(lib, node, "\u732b", limit=5)
        warm_milliseconds.append(1000 * (time.perf_counter() - started))
        if warm["next_cursor"]:
            started = time.perf_counter()
            page = search(lib, node, "\u732b", limit=5, cursor=warm["next_cursor"])
            later_milliseconds.append(1000 * (time.perf_counter() - started))
            assert not ({v["video_id"] for v in warm["hits"]} & {v["video_id"] for v in page["hits"]})
    def percentile(values, p):
        return round(sorted(values)[min(len(values) - 1, int(len(values) * p))], 2) if values else None
    print(json.dumps({
        "records": size, "ingest_ops_per_second": round(size / elapsed, 2),
        "restart_and_auth_ms": round(1000 * restart_and_auth, 2),
        "first_search_after_process_restart_ms": round(1000 * cold, 2),
        "warm_first_p50_ms": percentile(warm_milliseconds, 0.5), "warm_first_p95_ms": percentile(warm_milliseconds, 0.95),
        "later_page_p50_ms": percentile(later_milliseconds, 0.5), "later_page_p95_ms": percentile(later_milliseconds, 0.95),
        "repeat": reps, "profile": "live VPS HTTP+TLS; OS caches not cleared",
        "unencrypted_baseline": "not measured by this black-box runner",
    }, indent=2))


def safe_error(exc: Exception) -> str:
    message = re.sub(r"p4[as]1\.[A-Za-z0-9_.-]+", "[redacted bearer]", str(exc))
    return re.sub(r"""(['"](?:invitation|token|access_token|owner_proof|device_proof)['"]\s*:\s*)['"][^'"]+['"]""",
                  r"\1'[redacted]'", message)


def main() -> int:
    if not __debug__:
        raise RuntimeError("Conformance checks cannot run with Python assertions disabled")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, help="Compiled p4player-vps binary for this host")
    parser.add_argument("--scenario", choices=list(SCENARIOS), action="append",
                        help="Run a subset only. Omit to run every black-box scenario.")
    parser.add_argument("--keep", action="store_true", help="Retain generated synthetic test state and subprocess logs")
    parser.add_argument("--check-fixtures", action="store_true", help="Check the test client's signing against golden vectors only")
    parser.add_argument("--benchmark-size", type=int, default=0,
                        help="Run only the synthetic benchmark with this many records")
    parser.add_argument("--benchmark-repeat", type=int, default=20)
    args = parser.parse_args()
    if args.benchmark_size < 0 or args.benchmark_repeat < 1:
        parser.error("benchmark size cannot be negative and repeat must be positive")
    if args.check_fixtures:
        check_fixtures()
        check_gate()
        return 0
    if not args.binary or not args.binary.is_file():
        parser.error("--binary must name a compiled VPS executable for this host")
    if args.benchmark_size and args.scenario:
        parser.error("select either conformance scenarios or a benchmark, not both")
    if args.keep:
        base = Path(tempfile.mkdtemp(prefix="p4player-vps-conformance-"))
        temporary = None
    else:
        temporary = tempfile.TemporaryDirectory(prefix="p4player-vps-conformance-")
        base = Path(temporary.name)
    pki = PKI(base)
    contract = None if args.benchmark_size else Contract()
    all_nodes: list[Node] = []
    failures: list[str] = []
    def make_node(name: str, **options) -> Node:
        node = Node(args.binary.resolve(), base, name, pki, contract, **options)
        all_nodes.append(node)
        return node
    try:
        check_fixtures()
        if args.benchmark_size:
            benchmark(make_node, args.benchmark_size, args.benchmark_repeat)
        else:
            for name in args.scenario or SCENARIOS:
                started = time.perf_counter()
                try:
                    SCENARIOS[name](make_node)
                except Exception as exc:
                    failures.append(name)
                    print(f"FAIL {name} ({type(exc).__name__}): {safe_error(exc)}", flush=True)
                else:
                    print(f"PASS {name} ({time.perf_counter() - started:.2f}s)", flush=True)
                finally:
                    for node in all_nodes:
                        node.close()
            print("Failed: " + ", ".join(failures) if failures else "Selected black-box checks passed.", flush=True)
    finally:
        for node in all_nodes:
            node.close()
        if temporary is not None:
            temporary.cleanup()
        else:
            print(f"Retained test-only state and logs: {base}", flush=True)
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
