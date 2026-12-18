"""Offline legacy deposit conformance through the operator CLI and HTTPS API."""
from __future__ import annotations

import json
import os
import subprocess
import time

from harness import ApiFailure
from library import Library, uid
from scenarios import applied, ids, lookup, op, push, ready_job, reject, search
from wire import canonical, expires, manifest_scope, raw_digest


def run_cli(node, method, lib, approval, bundle=None, *, succeeds=True):
    assert not node.running()
    args = node.command(method) + [
        "--tenant-id", lib.scope["tenant_id"], "--library-id", lib.scope["library_id"], "--approval", str(approval),
    ]
    if bundle is not None:
        args.extend(("--bundle", str(bundle)))
    result = subprocess.run(args, capture_output=True, timeout=20, check=False)
    if succeeds:
        assert result.returncode == 0, f"{method} failed: {result.stderr.decode(errors='replace')}"
    else:
        assert result.returncode != 0 and not result.stdout.strip(), f"{method} accepted an invalid request"
    return result.stdout


def write_private(file, raw):
    with os.fdopen(os.open(file, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb") as output:
        output.write(raw)
    return file


def signed_file(node, lib, label, name, authorization):
    signed = lib.owner_signature(label, manifest_scope(lib.current["manifest"]), authorization)
    return write_private(node.path / name, canonical({"authorization": authorization, **signed}))


def checkpoint(lib, node):
    return search(lib, node, "common")["coverage"]["checkpoint"]


def legacy_import(make_node):
    source, dest = make_node("legacy-source"), make_node("legacy-destination")
    legacy, live = Library("isolated-legacy"), Library("live-legacy")
    legacy.genesis_key, legacy.owner_key = live.genesis_key, live.owner_key
    legacy.scope["tenant_id"] = live.scope["tenant_id"]
    assert legacy.scope["library_id"] != live.scope["library_id"]
    for lib, node in ((legacy, source), (live, dest)):
        invitation = node.invite("new_tenant")
        node.start()
        lib.enter(node, invitation)

    replica = make_node("legacy-replica")
    invite = replica.invite("existing_tenant", live.scope["tenant_id"])
    replica.start()
    live.enter(replica, invite, "existing_tenant")
    ready_job(live, dest, dest, live.plan("legacy-join-replica", dest, dest, [dest, replica], [], "membership"))
    shared, legacy_shared, lone, second = map(uid, ("legacy-shared", "legacy-source-duplicate", "legacy-unique", "legacy-second-live"))
    media = {"source_id": "direct", "revision_id": "direct-rev", "parents": [], "kind": "direct_media",
             "url": "https://cdn.example.test/stable.mp4"}
    original = op("video.upsert", shared, "legacy-live-create", title="common live")
    applied(live, dest, [
        original,
        op("playback_source.set", shared, "legacy-live-locator", source=media),
        op("context.add", shared, "legacy-live-context", passage_id="live", origin="user", text="live context"),
        op("video.upsert", second, "legacy-live-second", title="common live second"),
    ])
    source_operation = op("video.upsert", lone, "legacy-unique-create", title="燈 legacy unique")
    applied(legacy, source, [
        op("video.upsert", legacy_shared, "legacy-source-create", title="common legacy"),
        op("context.add", legacy_shared, "legacy-source-context", passage_id="legacy", origin="user", text="imported context"),
        op("playback_source.set", legacy_shared, "legacy-source-locator", source=media),
        source_operation,
    ])
    old_source, old_dest = checkpoint(legacy, source), checkpoint(live, dest)
    old_writers = [lib.current["manifest"]["writer_node_id"] for lib in (legacy, live)]
    assert old_writers[0] != old_writers[1]
    old_cursor = search(live, dest, "common", limit=1)["next_cursor"]
    assert old_cursor
    old_sync_cursor = live.call(dest, "/v1/sync/pull", {"limit": 1})["next_cursor"]
    assert old_sync_cursor
    source.stop()
    dest.stop()
    export_auth = {"checkpoint": old_source, "expires_at": expires(300)}
    export_approval = signed_file(source, legacy, "legacy-export", "export.approval", export_auth)
    bad_export = signed_file(source, legacy, "legacy-export", "stale-export.approval", {
        **export_auth, "checkpoint": old_dest,
    })
    run_cli(source, "legacy-export", legacy, bad_export, succeeds=False)
    raw = run_cli(source, "legacy-export", legacy, export_approval)
    bundle = json.loads(raw)
    assert bundle["version"] == 1 and bundle["tenant_id"] == legacy.scope["tenant_id"]
    assert bundle["source_library_id"] == legacy.scope["library_id"]
    assert bundle["source_manifest_id"] == manifest_scope(legacy.current["manifest"])["manifest_id"]
    assert bundle["source_checkpoint"] == old_source and bundle["records"]
    bundle_path = write_private(dest.path / "legacy.bundle", raw)
    tampered_path = write_private(dest.path / "altered.bundle", raw.rstrip() + b"  ")
    command = {"import_id": uid("legacy-import-command"), "previous_checkpoint": old_dest,
               "bundle_digest": raw_digest(raw), "expires_at": expires(300)}
    approval = signed_file(dest, live, "legacy-import", "import.approval", command)
    wrong_scope = signed_file(dest, legacy, "legacy-import", "wrong-scope.approval", command)
    run_cli(dest, "legacy-import", live, wrong_scope, bundle_path, succeeds=False)
    run_cli(dest, "legacy-import", live, approval, tampered_path, succeeds=False)
    foreign = canonical({**bundle, "tenant_id": Library("other-legacy-tenant").scope["tenant_id"]})
    foreign_path = write_private(dest.path / "foreign.bundle", foreign)
    foreign_approval = signed_file(dest, live, "legacy-import", "foreign.approval", {
        **command, "bundle_digest": raw_digest(foreign),
    })
    run_cli(dest, "legacy-import", live, foreign_approval, foreign_path, succeeds=False)
    expired_approval = signed_file(dest, live, "legacy-import", "expired.approval", {
        **command, "expires_at": expires(-60),
    })
    run_cli(dest, "legacy-import", live, expired_approval, bundle_path, succeeds=False)
    imported = json.loads(run_cli(dest, "legacy-import", live, approval, bundle_path))
    assert imported["import_id"] == command["import_id"] and imported["replayed"] is False, imported
    assert int(imported["checkpoint"]["commit_seq"]) > int(old_dest["commit_seq"]), imported

    source.start()
    dest.start()
    legacy.renew(source)
    live.renew(dest)
    assert checkpoint(legacy, source) == old_source
    assert checkpoint(live, dest) == imported["checkpoint"]
    assert live.discover(dest)["manifest"]["writer_node_id"] == old_writers[1]
    assert ids(search(live, dest, "燈")) == {lone}
    assert ids(search(legacy, source, "second")) == set()
    record = lookup(live, dest, legacy_shared)[0]["video"]
    assert record["video_id"] == shared, record
    assert {"live context", "imported context"} <= {item["text"] for item in record["contexts"]}, record
    reject(lambda: search(live, dest, "common", limit=1, cursor=old_cursor), {409}, "cursor_stale")
    reject(lambda: live.call(dest, "/v1/sync/pull", {"cursor": old_sync_cursor}), {409}, "cursor_reset_required")
    fresh = live.call(dest, "/v1/sync/snapshot", {"limit": 10})
    assert fresh["base_checkpoint"] == imported["checkpoint"]
    assert {video["video_id"] for video in fresh["videos"]} == {shared, lone, second}
    reject(lambda: live.renew(dest, legacy.first), {400, 401, 403, 404})
    assert push(live, dest, [original])["receipts"][0]["status"] == "duplicate"
    assert push(live, dest, [source_operation])["receipts"][0]["status"] != "duplicate"
    applied(live, dest, [op("context.add", second, "legacy-after-import", passage_id="after", origin="user", text="new local mutation")])
    assert int(checkpoint(live, dest)["commit_seq"]) > int(imported["checkpoint"]["commit_seq"])
    dest.stop()
    replay = json.loads(run_cli(dest, "legacy-import", live, approval, bundle_path))
    assert replay == {**imported, "replayed": True}, replay
    dest.start()
    live.renew(dest)
    assert ids(search(live, dest, "燈")) == {lone}
    # The same replica was admitted before the import. It must cross the
    # snapshot boundary without silently treating the imported sequence as an
    # ordinary delta, and then operate independently when the writer stops.
    applied(live, dest, [
        op("context.add", lone, "legacy-replica-trigger", passage_id="replica", origin="user", text="catch-up trigger"),
    ])
    current = search(live, dest, "燈")
    grant = current["replica_search_grant"]["token"]
    deadline = time.monotonic() + 10
    while True:
        try:
            view = search(live, replica, "燈", bearer=grant)
            if view["coverage"]["kind"] == "replica" and view["coverage"]["checkpoint"] == current["coverage"]["checkpoint"]:
                assert ids(view) == {lone}
                break
        except ApiFailure as failure:
            if failure.status not in (401, 403, 409, 423, 503):
                raise
        if time.monotonic() >= deadline:
            raise AssertionError("replica did not certify the imported state")
        time.sleep(0.15)
    dest.stop(abrupt=True)
    view = search(live, replica, "燈", bearer=grant)
    assert view["coverage"]["kind"] == "replica" and ids(view) == {lone}
