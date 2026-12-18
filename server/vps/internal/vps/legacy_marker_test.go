//go:build linux && cgo

package vps

import (
	"encoding/json"
	"errors"
	"strings"
	"testing"

	"github.com/hsfzxjy/p4player/server/vps/internal/federation"
)

func legacyMarkerFixture(t *testing.T) (federation.CommitEntry, O) {
	t.Helper()
	digest := "sha256:" + strings.Repeat("a", 64)
	body := O{
		"kind":               "legacy.import",
		"commit_seq":         "8",
		"import_id":          "2d7bb579-2ca3-4c90-a0e5-fcc962e74c3b",
		"source_library_id":  "68fdc333-50e3-4f3e-b235-5811f096f340",
		"source_manifest_id": digest,
		"source_checkpoint":  O{"commit_seq": "41", "digest": digest},
		"bundle_digest":      digest,
	}
	return federation.CommitEntry{Checkpoint: federation.Checkpoint{CommitSeq: "8", Digest: digest},
		Receipt: json.RawMessage("null"), Changes: []json.RawMessage{mustJSON(body)}}, body
}

func TestLegacyMarkerGatesPullAndIncrementalApply(t *testing.T) {
	marker, _ := legacyMarkerFixture(t)
	plain := federation.CommitEntry{Changes: []json.RawMessage{json.RawMessage(`{"kind":"device.revoke"}`)}}
	if err := checkLegacyImportRange([]federation.CommitEntry{plain}, false); err != nil {
		t.Fatal(err)
	}
	if err := checkLegacyImportRange([]federation.CommitEntry{plain, marker}, false); !errors.Is(err, federation.ErrSnapshotRequired) {
		t.Fatalf("ordinary catch-up did not require a snapshot: %v", err)
	}
	if err := checkLegacyImportRange([]federation.CommitEntry{plain, marker}, true); err != nil {
		t.Fatalf("transition prefix proof lost a valid marker: %v", err)
	}
	if _, err := applyReplicaDeviceChanges(nil, marker, nil); !errors.Is(err, federation.ErrSnapshotRequired) {
		t.Fatalf("incremental apply did not reject an import marker: %v", err)
	}
}

func TestLegacyMarkerRejectsAmbiguousOrForgedShape(t *testing.T) {
	for _, tc := range []struct {
		name   string
		change func(*federation.CommitEntry, O)
	}{
		{"different sequence", func(_ *federation.CommitEntry, body O) { body["commit_seq"] = "9" }},
		{"invalid import identifier", func(_ *federation.CommitEntry, body O) { body["import_id"] = "not-uuid" }},
		{"missing source manifest", func(_ *federation.CommitEntry, body O) { delete(body, "source_manifest_id") }},
		{"invalid source checkpoint", func(_ *federation.CommitEntry, body O) {
			body["source_checkpoint"] = O{"commit_seq": "0041", "digest": body["bundle_digest"]}
		}},
		{"unexpected additional data", func(_ *federation.CommitEntry, body O) { body["secret"] = "not an allowed field" }},
		{"device receipt", func(entry *federation.CommitEntry, _ O) { entry.Receipt = json.RawMessage(`{"op_id":"unrelated"}`) }},
		{"device id", func(entry *federation.CommitEntry, _ O) { id := "unrelated"; entry.DeviceID = &id }},
		{"mixed commit", func(entry *federation.CommitEntry, _ O) {
			entry.Changes = append(entry.Changes, json.RawMessage(`{"kind":"device.revoke"}`))
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			entry, body := legacyMarkerFixture(t)
			tc.change(&entry, body)
			entry.Changes[0] = mustJSON(body)
			if err := checkLegacyImportRange([]federation.CommitEntry{entry}, true); !errors.Is(err, federation.Untrusted) {
				t.Fatalf("malformed import treated as certified boundary: %v", err)
			}
		})
	}
}
