from __future__ import annotations

import copy
from concurrent.futures import ThreadPoolExecutor
from http.client import RemoteDisconnected
import sqlite3
import time
from pathlib import Path

from harness import ApiFailure, Node
from library import Device, Library, uid
from peer import expect_status_signature, signed_status
from wire import canonical, expires, manifest_scope, sign

SENTINEL = "P4PLAYER-CONFORMANCE-STORAGE-9BCE40B6DD"


def op(kind: str, video: str, tag: str, **payload) -> dict:
    return {"kind": kind, "op_id": uid("op/" + tag), "video_id": video, "payload": payload}


def push(lib: Library, node: Node, operations: list[dict], device: Device | None = None) -> dict:
    response = lib.call(node, "/v1/sync/push", {"operations": operations}, device)
    assert [r["op_id"] for r in response["receipts"]] == [o["op_id"] for o in operations], response
    return response


def applied(lib: Library, node: Node, operations: list[dict], device: Device | None = None) -> dict:
    result = push(lib, node, operations, device)
    statuses = [r["status"] for r in result["receipts"]]
    assert statuses == ["applied"] * len(operations), statuses
    return result


def lookup(lib: Library, node: Node, *videos: str, device: Device | None = None) -> list[dict]:
    return lib.call(node, "/v1/videos/get", {"video_ids": list(videos)}, device)["results"]


def search(lib: Library, node: Node, query: str, *, limit: int = 50, cursor=None, device: Device | None = None, **kwargs) -> dict:
    return lib.call(node, "/v1/search", {"query": query, "limit": limit, "cursor": cursor}, device, **kwargs)


def ids(response: dict) -> set[str]:
    return {v["video_id"] for v in response["hits"]}


def reject(action, statuses: set[int], code: str | None = None) -> ApiFailure:
    try:
        action()
    except ApiFailure as failure:
        assert failure.status in statuses, str(failure)
        assert code is None or failure.code == code, str(failure)
        return failure
    raise AssertionError(f"denied operation unexpectedly succeeded; expected HTTP {statuses}, code {code}")


def bootstrap(node: Node, name: str) -> Library:
    lib = Library(name)
    invite = node.invite("new_tenant")
    node.start()
    lib.enter(node, invite)
    lib.call(node, "/v1/capabilities", {})
    return lib


def unicode_search(make_node) -> None:
    node = make_node("unicode")
    lib = bootstrap(node, "unicode")
    video1, video2, video3, alias, missed = map(uid, ("unicode-one", "unicode-two", "unicode-three", "unicode-alias", "unicode-missed"))
    operations = [
        op("video.upsert", video1, "one", title="word1 \U00020bb7"),
        op("context.add", video1, "ctx-word2", passage_id="ctx", text="word2 blue harbor", origin="user"),
        op("video.upsert", video2, "two", title="word3"),
        op("context.add", video2, "ctx-han", passage_id="han", text="Japanese \U00020bb7 野", origin="user"),
        op("video.upsert", video3, "three", title="word1 word2 word3"),
        op("title.set", video3, "three-alt", revision={"revision_id": "old-alt", "parents": [], "text": "\U00020bb7野", "origin": "extracted"}),
        op("video.upsert", alias, "alias", title="\U00020bb7野 duplicate"),
        op("video.merge", alias, "merge", target_id=video1),
        op("video.upsert", missed, "missed", title="word1"),
    ]
    applied(lib, node, operations)
    first = search(lib, node, "\U00020bb7", limit=1)
    assert first["coverage"]["kind"] == "complete"
    assert len(first["hits"]) == 1 and first["next_cursor"], first
    seen = ids(first)
    cursor = first["next_cursor"]
    for _ in range(3):
        if not cursor:
            break
        page = search(lib, node, "\U00020bb7", limit=1, cursor=cursor)
        assert not seen & ids(page), page
        seen.update(ids(page))
        cursor = page["next_cursor"]
    assert not cursor and seen == {video1, video2, video3}, seen
    assert ids(search(lib, node, "\U00020bb7野")) == {video1, video3}
    assert ids(search(lib, node, "word1 AND word2 OR word3")) == {video1, video2, video3}
    assert ids(search(lib, node, "\U00020bb7 AND word2")) == {video1, video3}
    reject(lambda: search(lib, node, "word1 AND OR word3"), {400})
    ctx = next(x for x in lookup(lib, node, video2)[0]["video"]["contexts"] if x["passage_id"] == "han")
    applied(lib, node, [op("context.remove", video2, "remove-han", passage_id="han", observed_heads=[ctx["revision_id"]])])
    assert ids(search(lib, node, "\U00020bb7")) == {video1, video3}
    reject(lambda: search(lib, node, "\U00020bb7", limit=1, cursor=first["next_cursor"]), {409}, "cursor_stale")
    video = lookup(lib, node, alias)[0]["video"]
    assert video["video_id"] == video1
    assert not {"thumbnail", "thumbnail_url", "media_bytes", "browser_cookies"} & set(video)
    snapshot = lib.call(node, "/v1/sync/snapshot", {"limit": 1})
    assert len(snapshot["videos"]) == 1 and snapshot["has_more"] and snapshot["next_cursor"], snapshot
    pull = lib.call(node, "/v1/sync/pull", {"limit": 1})
    assert len(pull["changes"]) == 1 and pull["has_more"] and pull["next_cursor"], pull


def device_lifecycle(make_node) -> None:
    node = make_node("devices")
    lib = bootstrap(node, "devices")
    second = lib.pair(node, "second")
    second_token, renewal = lib.renew(node, second)
    reject(lambda: lib.call(node, "/v1/devices/token", renewal, bearer=None), {400, 401, 409})
    video = uid("two-device-video")
    source_url = "https://watch.example.test/video/one"
    add = op("favorite.add", video, "device-favorite", generation="generation-a")
    applied(lib, node, [
        op("video.upsert", video, "device-video", title=SENTINEL, page_url=source_url),
        add,
        op("playback_source.set", video, "device-playback", source={
            "source_id": "watch", "revision_id": "watch-rev", "parents": [], "kind": "web_page", "url": source_url,
        }),
        op("context.add", video, "device-context-base", passage_id="joint", text="base draft", origin="user"),
    ])
    source_bad = op("playback_source.set", video, "device-playback-secret", source={
        "source_id": "stream", "revision_id": "stream-rev", "parents": [], "kind": "direct_media",
        "url": "https://stream.example.test/manifest.m3u8?token=SYNTHETIC-SECRET",
    })
    receipt = push(lib, node, [source_bad])["receipts"][0]
    assert receipt["status"] == "rejected", receipt
    assert source_url in {v["url"] for v in lookup(lib, node, video, device=second)[0]["video"]["playback_sources"]}
    initial = lookup(lib, node, video)[0]["video"]
    base = next(x["revision_id"] for x in initial["contexts"] if x["passage_id"] == "joint")
    for device, key in ((lib.first, "first"), (second, "second")):
        applied(lib, node, [
            op("context.add", video, "independent-" + key, passage_id=key, text=key + " independent", origin="user"),
            op("context.revise", video, "revision-" + key, revision={
                "passage_id": "joint", "revision_id": key + "-head", "parents": [base], "origin": "user", "text": key + " concurrent",
            }),
            op("title.set", video, "title-" + key, revision={
                "revision_id": key + "-title", "parents": [], "origin": "user", "text": key + " chosen title", "selected": True,
            }),
        ], device)
    record = lookup(lib, node, video)[0]["video"]
    assert {"first independent", "second independent", "first concurrent", "second concurrent"} <= {
        revision["text"] for revision in record["contexts"]
    }, record
    assert {"first chosen title", "second chosen title"} <= {revision["text"] for revision in record["title_revisions"]}
    applied(lib, node, [op("favorite.remove", video, "device-remove", generation="generation-a")], second)
    reattempt = push(lib, node, [add])
    assert reattempt["receipts"][0]["status"] == "duplicate", reattempt
    assert "favorite_generation" not in lookup(lib, node, video)[0]["video"], "stale mutation resurrected favorite"
    revoke = lib.authorize("device-revoke", {
        "device_id": second.device_id, "command_id": uid("revoke-two"), "expires_at": expires(),
    })
    reject(lambda: lib.call(node, "/v1/devices/revoke", {
        **revoke, "owner_signature": {**revoke["owner_signature"], "signature": "A" * 86},
    }, bearer=second_token), {401, 403})
    revoked = lib.call(node, "/v1/devices/revoke", revoke, bearer=None)
    assert lib.call(node, "/v1/devices/revoke", revoke, bearer=None) == revoked
    altered = lib.authorize("device-revoke", {
        "device_id": lib.first.device_id, "command_id": revoke["command_id"], "expires_at": revoke["expires_at"],
    })
    reject(lambda: lib.call(node, "/v1/devices/revoke", altered, bearer=None), {409})
    reject(lambda: search(lib, node, "chosen", bearer=second_token), {401, 403})
    reject(lambda: lib.renew(node, second), {400, 401, 403})
    node.restart(abrupt=True)
    lib.renew(node)
    reject(lambda: search(lib, node, "chosen", bearer=second_token), {401, 403})
    assert len(lookup(lib, node, video)[0]["video"]["contexts"]) >= 4


def encrypted_isolation(make_node) -> None:
    node = make_node("encrypted", dns_origin=True)
    x, y = Library("encrypted-x"), Library("encrypted-y")
    invx, invy = node.invite("new_tenant"), node.invite("new_tenant")
    node.start()
    x.enter(node, invx)
    y.enter(node, invy)
    assert x.nodes[node.origin]["node_id"] != y.nodes[node.origin]["node_id"]
    assert x.nodes[node.origin]["key"] != y.nodes[node.origin]["key"]
    xv, yv = uid("encrypted-x"), uid("encrypted-y")
    applied(x, node, [op("video.upsert", xv, "encrypted-x", title=f"{SENTINEL} tenancyx")])
    applied(y, node, [op("video.upsert", yv, "encrypted-y", title="tenanty other record")])
    assert ids(search(x, node, "tenancyx")) == {xv}
    assert not ids(search(y, node, "tenancyx"))
    reject(lambda: search(y, node, "tenanty", bearer=x.first.bearer), {401, 403})
    assert x.first.device_id != y.first.device_id
    challenge = y.call(node, "/v1/devices/challenge", {"device_id": y.first.device_id}, bearer=None)
    wrong_proof = sign(x.first.key, "device-token", manifest_scope(y.current["manifest"]),
                       {"role": "device", "device_id": y.first.device_id}, challenge)
    reject(lambda: y.call(node, "/v1/devices/token", {"challenge": challenge, "device_proof": wrong_proof},
                          bearer=None), {400, 401, 403})
    assert node.admin_status("/admin/services", x.first.bearer) in (401, 403), "tenant bearer accessed operator service data"

    candidates = [p for p in node.data.rglob("*") if p.is_file()]
    dbfiles = [p for p in candidates if p.suffix in (".db", ".sqlite", ".sqlite3")]
    assert len(dbfiles) >= 3, "two tenant databases and a control-plane DB not found"
    for path in candidates:
        contents = path.read_bytes()
        assert SENTINEL.encode() not in contents, path.name
        assert not contents.startswith(b"SQLite format 3\0"), path.name
    for db in dbfiles:
        try:
            with sqlite3.connect(db.as_uri() + "?mode=ro", uri=True) as dbh:
                dbh.execute("SELECT name FROM sqlite_master").fetchall()
        except sqlite3.DatabaseError as exc:
            assert "encrypted" in str(exc) or "not a database" in str(exc), str(exc)
        else:
            raise AssertionError(f"stock SQLite read protected data from {db.name}")
    node.restart(abrupt=True)
    x.renew(node)
    y.renew(node)
    assert ids(search(x, node, "tenancyx")) == {xv}
    assert ids(search(y, node, "tenanty")) == {yv}
    node.stop()
    original = node.wrapping_key.read_bytes()
    node.wrapping_key.write_bytes(bytes(byte ^ 0x55 for byte in original))
    try:
        try:
            node.start()
        except RuntimeError:
            assert not node.running(), "wrong key left a live service"
        else:
            reject(lambda: search(x, node, "tenancyx"), {401, 403, 503})
    finally:
        node.stop()
        node.wrapping_key.write_bytes(original)
    node.start()
    x.renew(node)
    assert ids(search(x, node, "tenancyx")) == {xv}, "wrong-key attempt discarded encrypted state"


def hostile_envelopes(make_node) -> None:
    a, b = make_node("host-a"), make_node("host-b")
    x = bootstrap(a, "authenticated")
    entry = b.invite("existing_tenant", x.scope["tenant_id"])
    a.stop()
    b.start()
    claim = x.enrollment_claim(b, entry, "existing_tenant")
    wrong = copy.deepcopy(claim)
    wrong["owner_proof"] = ("B" if wrong["owner_proof"][0] != "B" else "A") + wrong["owner_proof"][1:]
    reject(lambda: b.post("/v1/enrollment/claim", wrong), {400, 401, 403})
    pending = b.post("/v1/enrollment/claim", claim)
    assert pending["status"] == "admitted_pending_membership" and pending["tenant_id"] == x.scope["tenant_id"]
    assert b.post("/v1/enrollment/claim", claim) == pending
    assert x.current is not None
    reject(lambda: search(x, b, "never"), {401, 403, 409, 503})
    a.start()
    x.renew(a)
    forged = copy.deepcopy(x.current)
    forged["manifest"]["epoch"] = str(int(forged["manifest"]["epoch"]) + 99)
    reject(lambda: a.established("/v1/search", forged, {"query": "never"}, bearer=x.first.bearer), {401, 403, 409})
    assert ids(search(x, a, "never")) == set()
    duplicate = {"request_id": "duplicate", "protocol": {"major": 1, "minor": 0},
                 "federation": x.current, "body": {"query": "never"}}
    duplicate_bytes = b'{"request_id":"first-value",' + canonical(duplicate)[1:]
    reject(lambda: a.post("/v1/search", duplicate, bearer=x.first.bearer, request_bytes=duplicate_bytes), {400})


def ready_job(lib: Library, coordinator: Node, destination: Node, plan: dict) -> dict:
    result = lib.start_job(coordinator, plan)
    assert result["job_id"] == plan["job_id"]
    try:
        result = lib.wait_job(coordinator, plan)
    except ApiFailure as failure:
        if failure.status not in (401, 403, 409, 423, 503):
            raise
        lib.use_successor(destination, plan)
        result = lib.call(destination, "/v1/federation/jobs/status", {"job_id": plan["job_id"]})
    assert result["phase"] == "complete", result
    lib.use_successor(destination, plan)
    return result


def federated(make_node) -> None:
    a, b, c = make_node("fed-a"), make_node("fed-b"), make_node("fed-c", fault_gate=True)
    x = bootstrap(a, "federated-x")
    invites = {node: node.invite("existing_tenant", x.scope["tenant_id"]) for node in (b, c)}
    a.stop()
    b.start()
    c.start()
    for node, invite in invites.items():
        x.enter(node, invite, "existing_tenant")
    a.start()
    x.renew(a)
    v = uid("federation-video")
    create = op("video.upsert", v, "federation-create", title="federation coherent \U00020bb7")
    receipt = applied(x, a, [create])["receipts"][0]
    join = x.plan("join", a, a, [a, b], [], "membership")
    ready_job(x, a, a, join)
    assert ids(search(x, b, "\U00020bb7")) == {v}, "admitted node could not serve joint search"
    packet, raw, headers = signed_status(x, a, b)
    received = b.post(
        "/federation/v1/status", packet, request_bytes=raw, extra_headers=headers,
        verify_response=expect_status_signature(x, b, headers),
    )
    assert received["epoch"] == x.current["manifest"]["epoch"]
    reject(lambda: b.post("/federation/v1/status", packet, request_bytes=raw, extra_headers=headers), {401, 403, 409})
    repeat = push(x, b, [create])["receipts"][0]
    assert repeat["status"] == "duplicate" and repeat["commit_seq"] == receipt["commit_seq"], repeat

    a.stop(abrupt=True)
    proposed_while_offline = op("context.add", v, "federation-no-promotion", passage_id="blocked", text="cannot be committed", origin="user")
    reject(lambda: push(x, b, [proposed_while_offline]), {423, 503})
    a.start()
    x.renew(a)
    handoff = x.plan("handoff", a, b, [a, b], [], "handoff")
    ready_job(x, a, b, handoff)
    a.stop(abrupt=True)
    # Keep A deterministically behind across the same-writer membership change.
    # A's certified prefix must still be provable during the subsequent absorption.
    b.stop()
    b.start(("--disable-background-replication",))
    x.renew(b)
    pending = op("context.add", v, "federation-no-peer-wait", passage_id="survives", text="latest at writer", origin="user")
    final_receipt = applied(x, b, [pending])["receipts"][0]
    assert ids(search(x, b, "latest")) == {v}
    a.start()
    more = x.plan("third-member", b, b, [a, b, c], [], "membership")
    ready_job(x, b, b, more)
    assert ids(search(x, c, "latest")) == {v}
    packet, raw, headers = signed_status(x, b, a)
    a_lag = a.post(
        "/federation/v1/status", packet, request_bytes=raw, extra_headers=headers,
        verify_response=expect_status_signature(x, a, headers),
    )
    assert int(a_lag["tip"]["commit_seq"]) < int(final_receipt["commit_seq"]), "test did not create a lagging source"
    old = copy.deepcopy(x.current)
    old_token = x.first.bearer

    absorb = x.plan("absorb-a", b, b, [b, c], [a], "absorb")
    assert c.gate
    c.gate.hold_next_success("/federation/v1/transition/decision")
    with ThreadPoolExecutor(max_workers=1) as pool:
        pending_start = pool.submit(x.start_job, b, absorb)
        # C durably applied the decision, but B has not received C's acknowledgment.
        blocked = op("context.add", v, "federation-hold-release", passage_id="not-yet", text="still locked", origin="user")
        try:
            if not c.gate.reached.wait(timeout=12):
                try:
                    detail = x.call(b, "/v1/federation/jobs/status", {"job_id": absorb["job_id"]}, timeout=1)
                    status_hint = (detail["phase"], detail["blockers"], detail["safe_to_stop_source"])
                except (ApiFailure, TimeoutError, ConnectionResetError) as issue:
                    status_hint = str(issue)
                raise AssertionError(f"decision-ACK gate not reached; status={status_hint!r}; C calls={c.gate.diagnostics()!r}")
            assert c.gate.topology_succeeded
            reject(lambda: x.call(b, "/v1/sync/push", {"operations": [blocked]}, timeout=1.2), {401, 403, 409, 423, 503})
            try:
                status = x.call(b, "/v1/federation/jobs/status", {"job_id": absorb["job_id"]}, timeout=1.2)
            except ApiFailure as failure:
                assert failure.status in (401, 403, 409, 423, 503), str(failure)
            else:
                assert status["phase"] != "complete" and not status["safe_to_stop_source"], status
            b.stop(abrupt=True)
            assert not b.running(), "coordinator did not stop before the withheld durable ACK was released"
        finally:
            c.gate.release.set()
        try:
            started = pending_start.result(timeout=9)
        except (RemoteDisconnected, ConnectionResetError):
            # A caller may lose the initial response when its coordinator is killed.
            pass
        else:
            assert started["job_id"] == absorb["job_id"]
    b.start()
    try:
        result = x.wait_job(b, absorb, require_safe_retirement=True)
    except ApiFailure as failure:
        if failure.status not in (401, 403, 409, 423, 503):
            raise
        x.use_successor(b, absorb)
        result = x.wait_job(b, absorb, require_safe_retirement=True)
    assert result["phase"] == "complete" and result["safe_to_stop_source"], result
    x.use_successor(b, absorb)
    reject(lambda: a.established("/v1/sync/push", old, {"operations": [proposed_while_offline]}, bearer=old_token),
           {401, 403, 409, 423, 503})
    a.stop(abrupt=True)
    b.restart(abrupt=True)
    x.renew(b)
    assert ids(search(x, c, "latest")) == {v}
    duplicate = push(x, b, [pending])["receipts"][0]
    assert duplicate["status"] == "duplicate" and duplicate["commit_seq"] == final_receipt["commit_seq"], duplicate


def replica_search(make_node) -> None:
    a, b = make_node("replica-a", fault_gate=True), make_node("writer-b")
    lib = bootstrap(b, "read-only-replica")
    inv = a.invite("existing_tenant", lib.scope["tenant_id"])
    a.start()
    lib.enter(a, inv, "existing_tenant")
    ready_job(lib, b, b, lib.plan("replica-member", b, b, [a, b], [], "membership"))
    v = uid("replica-text")
    applied(lib, b, [op("video.upsert", v, "replica-text", title="replica \U00020bb7")])
    response = search(lib, b, "\U00020bb7")
    grant = response.get("replica_search_grant")
    assert grant is not None, "writer did not issue a replica-search grant"
    deadline = time.monotonic() + 6
    while True:
        try:
            view = search(lib, a, "\U00020bb7", bearer=grant["token"])
            if view["coverage"]["kind"] == "replica" and ids(view) == {v}:
                break
        except ApiFailure as failure:
            if failure.status not in (401, 403, 409, 503):
                raise
        if time.monotonic() >= deadline:
            raise AssertionError("automatic catch-up did not give replica a matching certified checkpoint")
        time.sleep(0.15)
    b.stop(abrupt=True)
    view = search(lib, a, "\U00020bb7", bearer=grant["token"])
    assert view["coverage"]["kind"] == "replica" and ids(view) == {v}
    assert "replica_search_grant" not in view, "replica must not renew its own grant"
    reject(lambda: lib.call(a, "/v1/videos/get", {"video_ids": [v]}, bearer=grant["token"]), {401, 403, 503})
    reject(lambda: lib.call(a, "/v1/sync/pull", {}, bearer=grant["token"]), {401, 403, 503})
    reject(lambda: lib.call(a, "/v1/sync/push", {"operations": [
        op("context.add", v, "replica-cannot-write", passage_id="bad", text="forbidden", origin="user"),
    ]}, bearer=grant["token"]), {401, 403, 423, 503})
    reject(lambda: search(lib, a, "\U00020bb7", bearer=lib.first.bearer), {401, 403, 503})

    b.start(("--disable-background-replication",))
    lib.renew(b)
    assert a.gate
    traffic = a.gate.request_count
    v2 = uid("disabled-replication")
    applied(lib, b, [op("video.upsert", v2, "disabled-replication", title="later \U00020bb7")])
    current = search(lib, b, "later")
    assert ids(current) == {v2}
    later_grant = current["replica_search_grant"]["token"]
    time.sleep(0.65)
    assert a.gate.request_count == traffic, "writer sent a peer offer despite background replication being disabled"
    assert ids(search(lib, a, "later")) == {v2}, "normal server read could not route on demand"
    b.stop(abrupt=True)
    reject(lambda: search(lib, a, "later", bearer=later_grant), {401, 403, 409, 423, 503})
