"""Minimal RFC 9421 fixture client, only for authenticated conformance calls."""
from __future__ import annotations

import base64
import hashlib
import os
import time
import uuid

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

from harness import Node
from library import Library, PROTOCOL
from wire import b64url, canonical, expires, manifest_scope, scoped_node_key, sign


def signed_status(library: Library, source: Node, destination: Node) -> tuple[dict, bytes, dict]:
    assert library.current
    source_id = library.nodes[source.origin]["node_id"]
    destination_id = library.nodes[destination.origin]["node_id"]
    assert library.current["manifest"]["writer_node_id"] == source_id
    scope = manifest_scope(library.current["manifest"])
    node_id, private_key = scoped_node_key(source.node_key.read_bytes(), scope["tenant_id"])
    assert source_id == node_id
    delegation = {
        **scope,
        "delegation_id": str(uuid.uuid4()), "issuer_node_id": source_id,
        "sender_node_id": source_id, "receiver_node_id": destination_id,
        "operation_id": "peerStatus", "expires_at": expires(20), "scope": "peerStatus",
    }
    delegation["signature"] = sign(
        private_key, "peer-delegation", scope, {"role": "node", "node_id": source_id}, delegation,
    )
    request = {
        "request_id": "peer-status-" + str(uuid.uuid4()), "protocol": PROTOCOL,
        "federation": library.current, "sender_node_id": source_id,
        "receiver_node_id": destination_id, "delegation": delegation, "body": {},
    }
    raw = canonical(request)
    content_digest = "sha-256=:" + base64.b64encode(hashlib.sha256(raw).digest()).decode() + ":"
    created = int(time.time())
    nonce = b64url(os.urandom(16))
    params = (
        f'("@method" "@target-uri" "content-type" "content-digest");created={created};expires={created+30};'
        f'keyid="{source_id}";nonce="{nonce}";alg="ed25519"'
    )
    signature_base = (
        '"@method": POST\n'
        f'"@target-uri": {destination.origin}/federation/v1/status\n'
        '"content-type": application/json\n'
        f'"content-digest": {content_digest}\n'
        f'"@signature-params": {params}'
    ).encode()
    signature = base64.b64encode(private_key.sign(signature_base)).decode()
    return request, raw, {
        "Content-Digest": content_digest, "Signature-Input": "p4p=" + params, "Signature": f"p4p=:{signature}:",
    }


def expect_status_signature(library: Library, server: Node, sent_headers: dict):
    member = library.nodes[server.origin]
    pub = Ed25519PublicKey.from_public_bytes(base64.urlsafe_b64decode(member["key"] + "="))
    def verify(status: int, headers, data: bytes) -> None:
        params = headers["Signature-Input"].removeprefix("p4p=")
        expected = {
            '"@status"': str(status), '"content-type"': "application/json",
            '"content-digest"': "sha-256=:" + base64.b64encode(hashlib.sha256(data).digest()).decode() + ":",
            '"@method";req': "POST", '"@target-uri";req': server.origin + "/federation/v1/status",
            '"content-digest";req': sent_headers["Content-Digest"],
        }
        assert headers["Content-Digest"] == expected['"content-digest"']
        assert params.startswith("(" + " ".join(expected) + ");")
        assert f'keyid="{member["node_id"]}"' in params
        assert headers["Signature"].startswith("p4p=:") and headers["Signature"].endswith(":")
        raw_sig = base64.b64decode(headers["Signature"][5:-1], validate=True)
        sig_base = "\n".join([f"{k}: {v}" for k, v in expected.items()] + ['"@signature-params": ' + params])
        pub.verify(raw_sig, sig_base.encode())
    return verify
