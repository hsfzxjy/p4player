from __future__ import annotations

import base64
import hashlib
import hmac
import json
from datetime import datetime, timedelta, timezone
from typing import Any

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey


def canonical(value: Any) -> bytes:
    """JCS for the fixture subset: ASCII object keys, no floats or huge ints."""
    def check(item: Any) -> None:
        if isinstance(item, dict):
            for key, nested in item.items():
                assert isinstance(key, str) and key.isascii(), key
                check(nested)
        elif isinstance(item, list):
            for nested in item:
                check(nested)
        elif isinstance(item, int):
            assert abs(item) < 2**53
        elif not isinstance(item, (str, type(None))):
            raise ValueError(f"fixture JSON value outside JCS subset: {type(item).__name__}")
    check(value)
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()


def b64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def public_key(key: Ed25519PrivateKey) -> str:
    return b64url(key.public_key().public_bytes_raw())


def tenant_id(key: Ed25519PrivateKey) -> str:
    pk = key.public_key().public_bytes_raw()
    return "p4t1_" + b64url(hashlib.sha256(b"p4player.tenant-id.v1\x00" + pk).digest())


def preimage(label: str, value: Any) -> bytes:
    return f"p4player.{label}.v1".encode("ascii") + b"\x00" + canonical(value)


def raw_digest(raw: bytes) -> str:
    return "sha256:" + hashlib.sha256(raw).hexdigest()


def digest(label: str, value: Any) -> str:
    return raw_digest(preimage(label, value))


def sign(
    key: Ed25519PrivateKey,
    label: str,
    scope: dict,
    signer: dict,
    value: dict,
) -> str:
    return b64url(key.sign(preimage(label, {"scope": scope, "signer": signer, "value": value})))


def manifest_scope(manifest: dict) -> dict:
    return {
        "tenant_id": manifest["tenant_id"],
        "library_id": manifest["library_id"],
        "manifest_id": digest("manifest", manifest),
    }


def expires(seconds: int = 60) -> str:
    return (datetime.now(timezone.utc) + timedelta(seconds=seconds)).strftime("%Y-%m-%dT%H:%M:%SZ")


def verify_node_record(members: dict, label: str, scope: dict, record: dict) -> None:
    proof = record["proof"]
    signer = {"role": "node", "node_id": proof["node_id"]}
    key = base64.urlsafe_b64decode(members[proof["node_id"]]["key"] + "=")
    signature = base64.urlsafe_b64decode(proof["signature"] + "==")
    assert b64url(signature) == proof["signature"]
    value = {k: v for k, v in record.items() if k != "proof"}
    message = preimage(label, {"scope": scope, "signer": signer, "value": value})
    Ed25519PublicKey.from_public_bytes(key).verify(signature, message)


def scoped_node_key(device_seed: bytes, tenant: str) -> tuple[str, Ed25519PrivateKey]:
    assert len(device_seed) == 32 and tenant.startswith("p4t1_")
    raw = base64.urlsafe_b64decode(tenant.removeprefix("p4t1_") + "=")
    assert len(raw) == 32
    prk = hmac.new(b"p4player.node-key.hkdf-sha256.v1\x00", device_seed, hashlib.sha256).digest()
    seed = hmac.new(prk, b"p4player.tenant-node-ed25519.v1\x00" + raw + b"\x01", hashlib.sha256).digest()
    private = Ed25519PrivateKey.from_private_bytes(seed)
    fingerprint = b64url(hashlib.sha256(private.public_key().public_bytes_raw()).digest())
    return "p4n1_" + fingerprint, private
