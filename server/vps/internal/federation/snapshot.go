package federation

import (
	"bytes"
	"context"
	"encoding/json"
	"io"

	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
)

const (
	SnapshotFormat   = "p4player-peer-snapshot-jsonl-v1"
	ChunkBytes       = 1048576
	MaxSnapshotBytes = 64 * ChunkBytes
)

type ChunkDescriptor struct {
	Digest string `json:"digest"`
	Length int    `json:"byte_length"`
}
type SnapshotDescriptor struct {
	ID               string            `json:"snapshot_id"`
	SourceNodeID     string            `json:"source_node_id"`
	SourceManifestID string            `json:"source_manifest_id"`
	Checkpoint       Checkpoint        `json:"checkpoint"`
	Format           string            `json:"format"`
	Chunks           []ChunkDescriptor `json:"chunks"`
	Proof            NodeSignature     `json:"proof"`
}
type Snapshot struct {
	Descriptor SnapshotDescriptor
	chunks     [][]byte
}

type SnapshotSigner func(ctx context.Context, id, label string, scope, value map[string]any) (string, error)

func snapshotID(d SnapshotDescriptor) (string, error) {
	o, err := unsigned(d, "proof")
	if err != nil {
		return "", err
	}
	delete(o, "snapshot_id")
	return identity.Digest("snapshot-id", o)
}

func BuildSnapshot(ctx context.Context, source Federation, checkpoint Checkpoint, nodeID string, records []json.RawMessage, sign SnapshotSigner) (*Snapshot, error) {
	m := source.Manifest
	if _, ok := m.Member(nodeID); !ok || sign == nil || !validCheckpoint(checkpoint) {
		return nil, Untrusted
	}
	digest, err := DigestManifest(m)
	if err != nil {
		return nil, err
	}
	d := SnapshotDescriptor{SourceNodeID: nodeID, SourceManifestID: digest, Checkpoint: checkpoint, Format: SnapshotFormat}
	var stream bytes.Buffer
	for i, line := range records {
		if err = ctx.Err(); err != nil {
			return nil, err
		}
		row, err := identity.DecodeObject(line)
		if err != nil || checkSnapshotRow(d, i, row) != nil {
			return nil, Invalid
		}
		b, err := identity.Canonical(row)
		if err != nil {
			return nil, Invalid
		}
		if len(b) >= MaxSnapshotBytes-stream.Len() {
			return nil, Invalid
		}
		stream.Write(b)
		stream.WriteByte('\n')
	}
	if len(records) == 0 {
		return nil, Invalid
	}
	var chunks [][]byte
	for b := stream.Bytes(); len(b) > 0; {
		n := len(b)
		if n > ChunkBytes {
			n = ChunkBytes
		}
		d.Chunks = append(d.Chunks, ChunkDescriptor{Digest: identity.HashRaw(b[:n]), Length: n})
		chunks = append(chunks, b[:n:n])
		b = b[n:]
	}
	d.ID, err = snapshotID(d)
	if err != nil {
		return nil, err
	}
	v, err := unsigned(d, "proof")
	if err != nil {
		return nil, err
	}
	d.Proof = NodeSignature{NodeID: nodeID}
	d.Proof.Signature, err = sign(ctx, nodeID, "snapshot-manifest", scopeManifest(m, digest), v)
	if err != nil {
		return nil, err
	}
	if err = VerifyDescriptor(m, d); err != nil {
		return nil, err
	}
	return &Snapshot{Descriptor: d, chunks: chunks}, nil
}

func VerifyDescriptor(manifest Manifest, d SnapshotDescriptor) error {
	member, ok := manifest.Member(d.SourceNodeID)
	if !ok || d.SourceNodeID != d.Proof.NodeID || d.Format != SnapshotFormat || !validCheckpoint(d.Checkpoint) ||
		len(d.Chunks) < 1 || len(d.Chunks) > MaxSnapshotBytes/ChunkBytes {
		return Untrusted
	}
	total := 0
	for i, c := range d.Chunks {
		if c.Length <= 0 || c.Length > ChunkBytes || !digestPattern.MatchString(c.Digest) || i < len(d.Chunks)-1 && c.Length != ChunkBytes {
			return Untrusted
		}
		total += c.Length
	}
	if total > MaxSnapshotBytes {
		return Untrusted
	}
	m, err := DigestManifest(manifest)
	if err != nil || m != d.SourceManifestID {
		return Untrusted
	}
	h, err := snapshotID(d)
	if err != nil || h != d.ID {
		return Untrusted
	}
	o, err := unsigned(d, "proof")
	if err != nil {
		return err
	}
	key, err := identity.Decode64(member.Key, 32)
	if err != nil || !identity.Verify("snapshot-manifest", key, d.Proof.Signature, scopeManifest(manifest, m), nodeSigner(member.NodeID), o) {
		return Untrusted
	}
	return nil
}

func (s *Snapshot) Range(snapshotID, digest string, offset, length int) ([]byte, error) {
	if s == nil || s.Descriptor.ID != snapshotID || offset < 0 || length <= 0 || offset >= ChunkBytes || length > ChunkBytes {
		return nil, Invalid
	}
	for i, c := range s.Descriptor.Chunks {
		if c.Digest == digest {
			if length > c.Length || offset > c.Length-length {
				return nil, Invalid
			}
			return append([]byte(nil), s.chunks[i][offset:offset+length]...), nil
		}
	}
	return nil, Stale
}

func (s *Snapshot) Chunks() [][]byte {
	result := make([][]byte, len(s.chunks))
	for i, c := range s.chunks {
		result[i] = append([]byte(nil), c...)
	}
	return result
}

func verifySnapshotReader(d SnapshotDescriptor, in io.Reader) ([]json.RawMessage, error) {
	b, err := io.ReadAll(io.LimitReader(in, MaxSnapshotBytes+1))
	if err != nil {
		return nil, err
	}
	if len(b) == 0 || len(b) > MaxSnapshotBytes || b[len(b)-1] != '\n' {
		return nil, Untrusted
	}
	rows := bytes.Split(b[:len(b)-1], []byte{'\n'})
	var result []json.RawMessage
	for i, line := range rows {
		v, err := identity.DecodeObject(line)
		if err != nil || checkSnapshotRow(d, i, v) != nil {
			return nil, Untrusted
		}
		expected, err := identity.Canonical(v)
		if err != nil || !bytes.Equal(line, expected) {
			return nil, Untrusted
		}
		result = append(result, line)
	}
	return result, nil
}

func VerifySnapshot(manifest Manifest, d SnapshotDescriptor, chunks [][]byte) ([]json.RawMessage, error) {
	if err := VerifyDescriptor(manifest, d); err != nil {
		return nil, err
	}
	if len(chunks) != len(d.Chunks) {
		return nil, Untrusted
	}
	readers := make([]io.Reader, len(chunks))
	for i, data := range chunks {
		c := d.Chunks[i]
		if len(data) != c.Length || identity.HashRaw(data) != c.Digest {
			return nil, Untrusted
		}
		readers[i] = bytes.NewReader(data)
	}
	return verifySnapshotReader(d, io.MultiReader(readers...))
}

var recordFields = map[string][]string{
	"header":             {"manifest_id", "checkpoint", "oldest_supported_seq"},
	"video":              {"video"},
	"alias":              {"alias", "target"},
	"favorite_tombstone": {"video_id", "generation"},
	"fragment_tombstone": {"video_id", "fragment_kind", "fragment_id", "revision_ids"},
	"operation_receipt":  {"device_id", "operation_digest", "receipt"},
	"journal_entry":      {"entry"},
	"device_grant":       {"device_id", "public_key", "scopes", "revoked"},
	"owner_delegation":   {"delegation"},
	"retirement_fence":   {"node_id", "epoch", "successor_manifest_id"},
	"lineage":            {"charter", "federation"},
}

func checkSnapshotRow(d SnapshotDescriptor, i int, row map[string]any) error {
	kind, ok := row["kind"].(string)
	req, known := recordFields[kind]
	if !ok || !known || (i == 0) != (kind == "header") {
		return Invalid
	}
	for _, k := range req {
		if row[k] == nil {
			return Invalid
		}
	}
	if i == 0 {
		if row["manifest_id"] != d.SourceManifestID {
			return Untrusted
		}
		want, err := rawObject(d.Checkpoint)
		if err != nil {
			return Invalid
		}
		ck, ok := row["checkpoint"].(map[string]any)
		if !ok || ck["commit_seq"] != want["commit_seq"] || ck["digest"] != want["digest"] || len(ck) != 2 {
			return Untrusted
		}
		old, ok := row["oldest_supported_seq"].(string)
		s, valid := sequence(old)
		tip, _ := sequence(d.Checkpoint.CommitSeq)
		if !ok || !valid || s > tip {
			return Untrusted
		}
	}
	return nil
}
