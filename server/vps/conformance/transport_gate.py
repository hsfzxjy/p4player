"""Loopback-only TLS gate for deterministic transition response delays in tests."""
from __future__ import annotations

import http.client
import http.server
import json
import ssl
import threading
from pathlib import Path


class FaultGate:
    def __init__(self, upstream_port: int, client_tls: ssl.SSLContext, certificate: Path, key: Path):
        self._lock = threading.Lock()
        self._armed_route: str | None = None
        self.reached = threading.Event()
        self.release = threading.Event()
        self.topology_succeeded = False
        self.request_count = 0
        self.route_events: list[tuple[str, int, str | None]] = []
        gate = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *_):
                pass

            def do_POST(self):
                self.close_connection = True
                size = int(self.headers.get("Content-Length", "0"))
                if size < 0 or size > 4 * 1024 * 1024:
                    self.send_error(413)
                    return
                body = self.rfile.read(size)
                upstream = http.client.HTTPSConnection(
                    "127.0.0.1", upstream_port, context=client_tls, timeout=8,
                )
                headers = {k: v for k, v in self.headers.items() if k.lower() != "connection"}
                with gate._lock:
                    gate.request_count += 1
                try:
                    upstream.request("POST", self.path, body=body, headers=headers)
                    upstream_response = upstream.getresponse()
                    data = upstream_response.read(4 * 1024 * 1024 + 1)
                    if len(data) > 4 * 1024 * 1024:
                        self.send_error(502)
                        return
                    armed = False
                    issue = None
                    if upstream_response.status >= 400:
                        try:
                            issue = json.loads(data).get("code")
                        except (AttributeError, ValueError):
                            pass
                    with gate._lock:
                        gate.route_events.append((self.path, upstream_response.status, issue))
                        if gate._armed_route == self.path and upstream_response.status == 200:
                            gate._armed_route = None
                            gate.topology_succeeded = True
                            armed = True
                            gate.reached.set()
                    if armed and not gate.release.wait(timeout=4):
                        self.send_error(504)
                        return
                    self.send_response_only(upstream_response.status)
                    for name, value in upstream_response.headers.items():
                        if name.lower() not in ("transfer-encoding", "content-length", "connection"):
                            self.send_header(name, value)
                    self.send_header("Content-Length", str(len(data)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(data)
                except OSError:
                    self.close_connection = True
                finally:
                    upstream.close()

        self.http = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.http.daemon_threads = True
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(certificate, key)
        self.http.socket = tls.wrap_socket(self.http.socket, server_side=True)
        self.thread = threading.Thread(target=self.http.serve_forever, kwargs={"poll_interval": 0.04}, daemon=True)
        self.thread.start()

    @property
    def port(self) -> int:
        return self.http.server_port

    def hold_next_success(self, route: str) -> None:
        with self._lock:
            assert self._armed_route is None
            self._armed_route = route
            self.topology_succeeded = False
            self.reached.clear()
            self.release.clear()

    def diagnostics(self) -> list[tuple[str, int, str | None]]:
        with self._lock:
            return self.route_events[-20:]

    def close(self) -> None:
        self.release.set()
        self.http.shutdown()
        self.http.server_close()
        self.thread.join(timeout=2)
