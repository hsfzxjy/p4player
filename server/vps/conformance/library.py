from __future__ import annotations

import base64
import copy
import hashlib
import uuid
from dataclasses import dataclass, field

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

from harness import Node
from wire import b64url, digest, expires, manifest_scope, public_key, raw_digest, scoped_node_key, sign, tenant_id, verify_node_record

PROTOCOL = {"major": 1, "minor": 0}


def uid(label: str) -> str:
    return str(uuid.uuid5(uuid.NAMESPACE_URL, "https://test.example.invalid/" + label))


@dataclass
class Device:
    name: str
    key: Ed25519PrivateKey = field(default_factory=Ed25519PrivateKey.generate)
    bearer: str | None = None

    @property
    def device_id(self) -> str:
        return uid(self.name)


class Library:
    def __init__(self, name: str):
        self.name = name
        self.genesis_key = Ed25519PrivateKey.generate()
        self.owner_key = Ed25519PrivateKey.generate()
        self.scope = {"tenant_id": tenant_id(self.genesis_key), "library_id": uid(name + "/catalog")}
        self.owner = {"role": "owner", "key_version": "1"}
        self.current: dict | None = None
        self.charter: dict | None = None
        self.nodes: dict[str, dict] = {}
        self.first = Device(name + "/first")

    def owner_signature(self, label: str, scope: dict, payload: dict) -> dict:
        return {"key_version": "1", "signature": sign(self.owner_key, label, scope, self.owner, payload)}

    def enrollment_claim(
        self, node: Node, invitation: str, purpose: str, *, device: Device | None = None,
    ) -> dict:
        challenge = node.post("/v1/enrollment/challenge", {
            **self.scope, "invitation": invitation, "purpose": purpose,
            "claim_id": uid(self.name + "/claim/" + str(uuid.uuid4())),
        })
        assert challenge.get("destination_origin") == node.origin
        assert challenge["tenant_id"] == self.scope["tenant_id"] and challenge["library_id"] == self.scope["library_id"]
        if node.node_key is not None:
            node_id, node_key = scoped_node_key(node.node_key.read_bytes(), self.scope["tenant_id"])
            assert challenge["destination_node_id"] == node_id and challenge["destination_node_key"] == public_key(node_key)
        else:
            # The selected endpoint is authenticated by HTTPS. Check that its
            # advertised key matches the ID that the new owner will sign.
            advertised = challenge["destination_node_key"]
            key = base64.urlsafe_b64decode(advertised + "=")
            assert len(key) == 32 and b64url(key) == advertised
            node_id = "p4n1_" + b64url(hashlib.sha256(key).digest())
            assert challenge["destination_node_id"] == node_id
        member = {"node_id": node_id, "url": node.origin, "key": challenge["destination_node_key"]}
        self.nodes[node.origin] = member
        extras = {}
        if purpose == "new_tenant":
            self.charter = {**self.scope, "genesis_key": public_key(self.genesis_key), "registrar": member}
            self.charter["signature"] = sign(self.genesis_key, "charter", self.scope, {"role": "genesis"}, self.charter)
            manifest = {**self.scope, "protocol": PROTOCOL, "epoch": "1", "previous": None,
                        "writer_node_id": member["node_id"], "members": [member]}
            extras["genesis_manifest"] = {
                "manifest": manifest, "owner_signature": self.owner_signature("owner-manifest", manifest_scope(manifest), manifest),
            }
        assert self.charter is not None
        charter_digest = digest("charter-id", self.charter)
        chain = {"charter_digest": charter_digest, "key_version": "1", "key": public_key(self.owner_key)}
        chain["signature"] = sign(self.genesis_key, "owner-delegation", self.scope, {"role": "genesis"}, chain)
        unsigned = {**self.scope, **extras, "challenge": challenge, "charter": self.charter,
                    "charter_digest": charter_digest, "owner_key_version": "1", "owner_delegations": [chain]}
        if device:
            unsigned.update({"device_id": device.device_id, "device_key": public_key(device.key)})
        proof = {}
        if purpose != "pair_device":
            proof["owner_proof"] = self.owner_signature("enrollment-owner", self.scope, unsigned)["signature"]
        if device:
            proof["device_proof"] = sign(
                device.key, "enrollment-device", self.scope, {"role": "device", "device_id": device.device_id}, unsigned,
            )
        return {**unsigned, **proof}

    def enter(
        self, node: Node, invitation: str, purpose: str = "new_tenant", device: Device | None = None,
    ) -> tuple[dict, dict]:
        if purpose == "new_tenant":
            device = self.first
        request = self.enrollment_claim(node, invitation, purpose, device=device)
        result = node.post("/v1/enrollment/claim", request)
        if purpose == "existing_tenant":
            assert result["status"] == "admitted_pending_membership", result
            assert result["tenant_id"] == self.scope["tenant_id"]
            assert result["library_id"] == self.scope["library_id"]
            assert "device" not in result and "federation" not in result, result
            self.nodes[node.origin] = result["member"]
        else:
            assert result["status"] == "active", result
            if purpose == "new_tenant":
                self.current = result["federation"]
            assert result["device"]["device_id"] == device.device_id
            device.bearer = result["device"]["access_token"]
        return result, request

    def call(self, node: Node, route: str, body: dict, device: Device | None = None, **kwargs) -> dict:
        assert self.current
        token = kwargs.pop("bearer", (device or self.first).bearer)
        return node.established(route, self.current, body, bearer=token, **kwargs)

    def issue_pairing_secret(self, node: Node, device: Device, *, lifetime_seconds: int = 60) -> str:
        import os
        raw = os.urandom(32)
        command = {"command_id": uid(device.name + "/pair-command"), "invitation_id": uid(device.name + "/invite"),
                   "invitation_secret_digest": raw_digest(raw), "expires_at": expires(lifetime_seconds)}
        signed = self.authorize("device-pairing-invite", command)
        response = self.call(node, "/v1/devices/pairing-invite", signed, bearer=None)
        assert response["invitation_id"] == command["invitation_id"]
        assert not any(k in response for k in ("invitation", "secret", "access_token"))
        return b64url(raw)

    def pair(self, node: Node, name: str) -> Device:
        device = Device(self.name + "/" + name)
        secret = self.issue_pairing_secret(node, device)
        self.enter(node, secret, "pair_device", device)
        return device

    def authorize(self, label: str, body: dict) -> dict:
        assert self.current
        return {**body, "owner_signature": self.owner_signature(label, manifest_scope(self.current["manifest"]), body)}

    def renew(self, node: Node, device: Device | None = None) -> tuple[str, dict]:
        device = device or self.first
        challenge = self.call(node, "/v1/devices/challenge", {"device_id": device.device_id}, bearer=None)
        assert self.current
        proof = sign(device.key, "device-token", manifest_scope(self.current["manifest"]),
                     {"role": "device", "device_id": device.device_id}, challenge)
        body = {"challenge": challenge, "device_proof": proof}
        result = self.call(node, "/v1/devices/token", body, bearer=None)
        assert result["device_id"] == device.device_id
        device.bearer = result["access_token"]
        return device.bearer, body

    def discover(self, node: Node) -> dict:
        assert self.current
        known = digest("manifest", self.current["manifest"])
        return node.post("/v1/federation/discover", {**self.scope, "known_manifest_id": known})["federation"]

    def plan(self, job: str, coordinator: Node, writer: Node, members: list[Node], source: list[Node], kind: str) -> dict:
        assert self.current
        old = self.current["manifest"]
        members_ = sorted((self.nodes[n.origin] for n in members), key=lambda n: n["node_id"])
        roster = {m["node_id"] for m in old["members"]} | {m["node_id"] for m in members_}
        successor = {**self.scope, "protocol": PROTOCOL, "epoch": str(int(old["epoch"]) + 1),
                     "previous": digest("manifest", old), "writer_node_id": self.nodes[writer.origin]["node_id"],
                     "members": members_}
        proposal = {"job_id": uid(self.name + "/job/" + job), "kind": kind, "parent_manifest_id": successor["previous"],
                    "coordinator_node_id": self.nodes[coordinator.origin]["node_id"],
                    "destination_node_id": self.nodes[writer.origin]["node_id"],
                    "participant_ids": sorted(roster), "source_ids": sorted(self.nodes[n.origin]["node_id"] for n in source),
                    "successor": {"manifest": successor, "owner_signature": self.owner_signature("owner-manifest", manifest_scope(successor), successor)}}
        return self.authorize("transition-plan", proposal)

    def start_job(self, node: Node, plan: dict) -> dict:
        return self.call(node, "/v1/federation/jobs/start", {"plan": plan})

    def wait_job(self, node: Node, plan: dict, deadline_seconds: float = 12,
                 *, require_safe_retirement: bool = False) -> dict:
        import time
        deadline = time.monotonic() + deadline_seconds
        last = None
        while time.monotonic() < deadline:
            response = self.call(node, "/v1/federation/jobs/status", {"job_id": plan["job_id"]})
            last = {"phase": response["phase"], "blockers": response["blockers"]}
            if last["phase"] == "aborted" or (
                last["phase"] == "complete" and (not require_safe_retirement or response["safe_to_stop_source"])
            ):
                return response
            time.sleep(0.08)
        raise AssertionError(f"job {plan['kind']} on {node.path.name} did not finish before deadline; last status {last!r}")

    def use_successor(self, node: Node, plan: dict) -> None:
        new = self.discover(node)
        assert new["manifest"] == plan["successor"]["manifest"]
        assert new["owner_signature"] == plan["successor"]["owner_signature"]
        proof = new["activation_proof"]
        assert proof["kind"] == "successor" and proof["plan"] == plan and proof["decision"]["decision"] == "commit"
        decision = proof["decision"]
        plan_digest = digest("plan-id", plan)
        assert decision["plan_digest"] == plan_digest
        assert decision["proof"]["node_id"] == plan["coordinator_node_id"]
        scope = {**self.scope, "plan_digest": plan_digest}
        members = {m["node_id"]: m for m in self.nodes.values()}
        assert sorted(r["proof"]["node_id"] for r in decision["freeze_receipts"]) == plan["participant_ids"]
        for freeze in decision["freeze_receipts"]:
            verify_node_record(members, "freeze", scope, freeze)
        staged = decision["staging_receipt"]
        assert staged["proof"]["node_id"] == plan["destination_node_id"]
        verify_node_record(members, "stage", scope, staged)
        verify_node_record(members, "decision", scope, decision)
        if plan["kind"] == "absorb":
            certificate = new["release_certificate"]
            assert sorted(a["proof"]["node_id"] for a in certificate["decision_acks"]) == plan["participant_ids"]
            for ack in certificate["decision_acks"]:
                assert ack["decision"] == "commit"
                verify_node_record(members, "decision-ack", scope, ack)
            verify_node_record(members, "release", scope, certificate)
        self.current = copy.deepcopy(new)
        self.renew(node)
