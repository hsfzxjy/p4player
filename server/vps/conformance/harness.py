from __future__ import annotations

import http.client
import ipaddress
import json
import os
import socket
import ssl
import subprocess
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import urlsplit

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

from contract import Contract
from transport_gate import FaultGate
from wire import canonical


class ApiFailure(Exception):
    def __init__(self, route: str, status: int, code: str | None):
        super().__init__(f"{route}: HTTP {status}; problem code {code!r}")
        self.status = status
        self.code = code


class Node:
    def __init__(self, binary: Path, base: Path, name: str, pki: PKI, contract: Contract | None = None, *, fault_gate: bool = False, dns_origin: bool = False):
        self.binary = binary
        self.contract = contract
        self.path = base / name
        self.path.mkdir()
        self.data = self.path / "data"
        self.data.mkdir()
        self.log = self.path / "server.log"
        self.node_key = self.path / "node-key"
        self.wrapping_key = self.path / "wrapping-key"
        for target in (self.node_key, self.wrapping_key):
            with os.fdopen(os.open(target, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb") as file:
                file.write(os.urandom(32))
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            self.listen_port = listener.getsockname()[1]
        self.cert, self.key = pki.leaf(self.path)
        self.ca = pki.ca
        self.context = ssl.create_default_context(cafile=str(self.ca))
        self.gate = FaultGate(self.listen_port, self.context, self.cert, self.key) if fault_gate else None
        self.port = self.gate.port if self.gate else self.listen_port
        self.origin = f"https://{'localhost' if dns_origin else '127.0.0.1'}:{self.port}"
        self.process: subprocess.Popen | None = None
        self.request_number = 0

    def command(self, method: str) -> list[str]:
        return [
            str(self.binary), method, "--data-dir", str(self.data),
            "--origin", self.origin, "--wrapping-key", str(self.wrapping_key),
            "--node-key", str(self.node_key),
        ]

    def invite(self, purpose: str, tenant: str | None = None) -> str:
        if self.running():
            raise RuntimeError("Stop the node before provisioning a local invitation")
        command = self.command("invite") + ["--purpose", purpose]
        if tenant:
            command += ["--tenant-id", tenant]
        process = subprocess.run(command, capture_output=True, timeout=20, check=False)
        if process.returncode:
            raise RuntimeError(f"invite exited {process.returncode}; CLI refused {purpose}")
        response = json.loads(process.stdout)
        assert isinstance(response["invitation"], str) and response["invitation"]
        return response["invitation"]

    def running(self) -> bool:
        return self.process is not None and self.process.poll() is None

    def start(self, extra: tuple[str, ...] = ()) -> None:
        if self.running():
            raise RuntimeError("Node already running")
        command = self.command("serve") + [
            "--listen", f"127.0.0.1:{self.listen_port}",
            "--tls-cert", str(self.cert), "--tls-key", str(self.key),
            "--allow-private-peers", *extra,
        ]
        env = os.environ.copy()
        env.update({"SSL_CERT_FILE": str(self.ca), "NO_PROXY": "127.0.0.1,localhost"})
        with self.log.open("ab") as log:
            self.process = subprocess.Popen(command, stdout=log, stderr=log, env=env)
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline:
            if not self.running():
                raise RuntimeError(f"{self.path.name} exited before TLS startup (see {self.log})")
            try:
                with socket.create_connection(("127.0.0.1", self.listen_port), timeout=0.5) as tcp:
                    with self.context.wrap_socket(tcp, server_hostname="127.0.0.1"):
                        return
            except OSError:
                time.sleep(0.07)
        raise RuntimeError(f"{self.path.name} did not start TLS before deadline (see {self.log})")

    def stop(self, abrupt: bool = False) -> None:
        if self.running():
            assert self.process is not None
            if abrupt:
                self.process.kill()
            else:
                self.process.terminate()
            try:
                self.process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait(timeout=5)

    def close(self) -> None:
        self.stop()
        if self.gate is not None:
            self.gate.close()
            self.gate = None

    def restart(self, *, abrupt: bool = False) -> None:
        self.stop(abrupt=abrupt)
        self.start()

    def post(
        self, route: str, body: dict, *, bearer: str | None = None,
        extra_headers: dict | None = None, request_bytes: bytes | None = None,
        okay: tuple[int, ...] = (200,), timeout: float = 8, verify_response=None,
    ) -> dict:
        request = canonical(body) if request_bytes is None else request_bytes
        headers = {"Content-Type": "application/json"}
        if bearer:
            headers["Authorization"] = "Bearer " + bearer
        if extra_headers:
            headers.update(extra_headers)
        connection = http.client.HTTPSConnection(urlsplit(self.origin).hostname, self.port, timeout=timeout, context=self.context)
        try:
            connection.request("POST", route, body=request, headers=headers)
            raw = connection.getresponse()
            media = raw.headers.get_content_type()
            payload = raw.read(4 * 1024 * 1024 + 1)
            assert len(payload) <= 4 * 1024 * 1024, (route, "oversized response")
            try:
                response = json.loads(payload)
            except (UnicodeError, json.JSONDecodeError):
                raise ApiFailure(route, raw.status, None) from None
            if verify_response is not None and raw.status < 400:
                verify_response(raw.status, raw.headers, payload)
            if self.contract:
                assert "no-store" in {v.strip() for v in (raw.headers.get("Cache-Control") or "").lower().split(",")}, (
                    route, "private response without no-store",
                )
                self.contract.validate(route, raw.status, media, response)
                if raw.status < 400 and request_bytes is None:
                    self.contract.validate(route, None, "application/json", body)
            if raw.status not in okay:
                raise ApiFailure(f"{self.path.name}:{route}", raw.status, response.get("code"))
            assert media == ("application/json" if raw.status < 400 else "application/problem+json"), (route, media)
            if raw.status >= 400:
                assert response.get("status") == raw.status and response.get("code"), (route, raw.status)
            return response
        finally:
            connection.close()

    def admin_status(self, route: str, tenant_bearer: str) -> int:
        # Operator endpoints have a separate, intentionally non-tenant wire surface.
        con = http.client.HTTPSConnection("127.0.0.1", self.port, context=self.context, timeout=5)
        try:
            con.request("POST", route, body=b"{}", headers={
                "Content-Type": "application/json", "Origin": self.origin,
                "Authorization": "Bearer " + tenant_bearer,
            })
            response = con.getresponse()
            response.read(65536)
            return response.status
        finally:
            con.close()

    def established(self, route: str, federation: dict, body: dict, bearer: str | None = None, **kwargs) -> dict:
        self.request_number += 1
        return self.post(route, {
            "request_id": f"{self.path.name}-req-{self.request_number}",
            "protocol": {"major": 1, "minor": 0}, "federation": federation, "body": body,
        }, bearer=bearer, **kwargs)


class PKI:
    """Short-lived CA confined to process-local test trust, never installed globally."""

    def __init__(self, base: Path):
        self.ca = base / "test-ca.pem"
        self.key = ec.generate_private_key(ec.SECP256R1())
        self.name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "P4Player isolated test CA")])
        builder = self.builder(self.name, self.name, self.key.public_key())
        ca = builder.add_extension(x509.BasicConstraints(ca=True, path_length=0), True).sign(self.key, hashes.SHA256())
        self.ca.write_bytes(ca.public_bytes(serialization.Encoding.PEM))

    @staticmethod
    def builder(subject: x509.Name, issuer: x509.Name, public_key):
        now = datetime.now(timezone.utc)
        return (
            x509.CertificateBuilder().subject_name(subject).issuer_name(issuer)
            .public_key(public_key).serial_number(x509.random_serial_number())
            .not_valid_before(now - timedelta(hours=1)).not_valid_after(now + timedelta(days=1))
        )

    def leaf(self, path: Path) -> tuple[Path, Path]:
        key = ec.generate_private_key(ec.SECP256R1())
        subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, path.name)])
        builder = self.builder(subject, self.name, key.public_key())
        cert = (
            builder.add_extension(x509.BasicConstraints(ca=False, path_length=None), True)
            .add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address("127.0.0.1")), x509.DNSName("localhost")]), False)
            .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), False)
            .sign(self.key, hashes.SHA256())
        )
        cert_file, key_file = path / "tls.pem", path / "tls-key.pem"
        cert_file.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
        with os.fdopen(os.open(key_file, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb") as file:
            file.write(key.private_bytes(
                serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption(),
            ))
        return cert_file, key_file
