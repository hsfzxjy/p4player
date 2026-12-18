//go:build linux && cgo

package vps

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"fmt"
	"sort"
	"strings"
	"testing"

	"github.com/hsfzxjy/p4player/server/vps/internal/catalog"
	"github.com/hsfzxjy/p4player/server/vps/internal/federation"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
	"github.com/hsfzxjy/p4player/server/vps/internal/storage"
)

func fixtureCheckpoint(n int, c string) federation.Checkpoint {
	return federation.Checkpoint{CommitSeq: fmt.Sprint(n), Digest: "sha256:" + strings.Repeat(c, 64)}
}

func TestReplicaQueueCoalescesCertifiedWriterTargetsAndBoundsWork(t *testing.T) {
	var q replicaQueue
	job := replicaTask{tenant: "tenant", manifest: "manifest", writer: "node-b", checkpoint: fixtureCheckpoint(4, "a")}
	key, status, start := q.enqueue(job)
	if !start || status != "accepted" {
		t.Fatalf("initial enqueue: %q, %v", status, start)
	}
	if item, ok := q.take(key); !ok || item != job {
		t.Fatal("missing initial item")
	}
	newest := job
	newest.checkpoint = fixtureCheckpoint(8, "b")
	if k, st, start := q.enqueue(newest); k != key || st != "coalesced" || start {
		t.Fatalf("coalesce: %q, %q, %v", k, st, start)
	}
	if _, st, start := q.enqueue(job); st != "coalesced" || start {
		t.Fatalf("older offer: %q, %v", st, start)
	}
	if item, ok := q.take(key); !ok || item != newest {
		t.Fatalf("stale offer overwrote latest item: %+v", item)
	}
	if _, ok := q.take(key); ok {
		t.Fatal("empty queue did not go idle")
	}
	for n := 0; n < replicaWorkLimit; n++ {
		job.tenant = fmt.Sprint(n)
		if _, st, start := q.enqueue(job); st != "accepted" || !start {
			t.Fatalf("slot %d: %q %v", n, st, start)
		}
	}
	job.tenant = "over-limit"
	if _, st, start := q.enqueue(job); st != "declined" || start {
		t.Fatalf("budget overrun: %q %v", st, start)
	}
}

func TestReplicaPullPageCannotClaimACompleteFutureOrUnprovenTarget(t *testing.T) {
	start := fixtureCheckpoint(1, "a")
	second := fixtureCheckpoint(2, "b")
	target := fixtureCheckpoint(3, "c")
	newer := fixtureCheckpoint(4, "d")
	page := federation.CommitRange{
		Tip: newer, LastCheckpoint: second, HasMore: true,
		Entries: []federation.CommitEntry{{PreviousCheckpoint: start, Checkpoint: second}},
	}
	if !validReplicaPullPage(start, target, page) {
		t.Fatal("valid partial page denied")
	}
	page.HasMore = false
	if validReplicaPullPage(start, target, page) {
		t.Fatal("partial page represented as a finished catch-up")
	}
	page.HasMore = true
	broken := fixtureCheckpoint(1, "e")
	page.Entries[0].PreviousCheckpoint = broken
	if validReplicaPullPage(start, target, page) {
		t.Fatal("wrong checkpoint accepted")
	}
	page.Entries[0].PreviousCheckpoint = start
	page.Entries = append(page.Entries, federation.CommitEntry{PreviousCheckpoint: second, Checkpoint: target})
	page.LastCheckpoint = target
	page.HasMore = false
	if !validReplicaPullPage(start, target, page) {
		t.Fatal("valid final page denied")
	}
	page.Tip = fixtureCheckpoint(3, "e")
	if validReplicaPullPage(start, target, page) {
		t.Fatal("writer tip forked at offered sequence")
	}
}

func TestReplicaSQLCipherCommitsInstallIndexAndKnownRevocation(t *testing.T) {
	ctx := context.Background()
	wrap := make([]byte, 32)
	if _, err := rand.Read(wrap); err != nil {
		t.Fatal(err)
	}
	newNode := func(origin string) (*Server, federation.Member) {
		t.Helper()
		pub, key, err := ed25519.GenerateKey(nil)
		if err != nil {
			t.Fatal(err)
		}
		db, err := storage.New(t.TempDir(), wrap)
		if err != nil {
			t.Fatal(err)
		}
		server, err := New(db, Options{Origin: origin, NodeKey: key, DisableReplication: true})
		if err != nil {
			t.Fatal(err)
		}
		return server, federation.Member{NodeID: server.NodeID(), URL: origin, Key: base64.RawURLEncoding.EncodeToString(pub)}
	}
	writer, _ := newNode("https://writer.example.test")
	replica, _ := newNode("https://reader.example.test")
	pub, _, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	tenant := identity.TenantID(pub)
	wm := federation.Member{NodeID: writer.nodeFor(tenant), URL: writer.origin, Key: writer.keyPublicFor(tenant)}
	rm := federation.Member{NodeID: replica.nodeFor(tenant), URL: replica.origin, Key: replica.keyPublicFor(tenant)}
	members := []federation.Member{wm, rm}
	sort.Slice(members, func(i, j int) bool { return members[i].NodeID < members[j].NodeID })
	m := federation.Manifest{Protocol: federation.Protocol{Major: 1}, TenantID: tenant, LibraryID: "replica-test", Epoch: "1", WriterNodeID: wm.NodeID, Members: members}
	manifestID, err := federation.DigestManifest(m)
	if err != nil {
		t.Fatal(err)
	}
	genesis := fixtureCheckpoint(0, "a")
	seed := func(server *Server, mode string) {
		t.Helper()
		err := server.store.With(ctx, tenant, true, true, func(c *storage.Conn) error {
			f := federation.State{Active: federation.Federation{OwnerManifest: federation.OwnerManifest{Manifest: m}}, ActiveID: manifestID, NodeID: server.nodeFor(tenant), Mode: mode, Tip: genesis, Covered: &genesis}
			var cat catalog.State
			if err := cat.Init(); err != nil {
				return err
			}
			cat.CertifiedDigest = genesis.Digest
			if err := c.Write(catRow, &cat); err != nil {
				return err
			}
			return c.Write(fedRow, &f)
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	seed(writer, federation.Active)
	seed(replica, federation.Replica)
	const vid = "9bf751cc-032c-448d-9558-7d3099724abe"
	err = (fedStore{writer, tenant}).Update(ctx, func(ctx context.Context, f *federation.State) error {
		c := ctx.Value(txKey{}).(tenantTx).conn
		var cat catalog.State
		if _, err := c.Read(catRow, &cat); err != nil {
			return err
		}
		_, err := writer.applyPush(ctx, c, f, &cat, "device-a", O{"operations": []any{O{"kind": "video.upsert", "op_id": "initial", "video_id": vid, "payload": O{"title": "森林中的猫"}}}})
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	pull := func(after federation.Checkpoint) (federation.CommitRange, replicaTask) {
		t.Helper()
		f, err := writer.localState(ctx, tenant)
		if err != nil {
			t.Fatal(err)
		}
		v, err := writer.replicaPeer(ctx, replicaPullPath, f, rm.NodeID, O{"after": checkpoint(after), "through": checkpoint(f.Tip)})
		if err != nil {
			t.Fatal(err)
		}
		page := v.(federation.CommitRange)
		if !validReplicaPullPage(after, f.Tip, page) {
			t.Fatalf("bad writer page %+v", page)
		}
		return page, replicaTask{tenant: tenant, manifest: manifestID, writer: wm.NodeID, checkpoint: f.Tip}
	}
	page, job := pull(genesis)
	tampered := append([]federation.CommitEntry(nil), page.Entries...)
	tampered[0].Proof.Signature = strings.Repeat("A", 86)
	if err := replica.applyReplicaPage(ctx, job, genesis, tampered); err == nil {
		t.Fatal("tampered replica commit installed")
	}
	if f, err := replica.localState(ctx, tenant); err != nil || f.Tip != genesis {
		t.Fatalf("replica advanced after rollback: %+v %v", f, err)
	}
	if err := replica.applyReplicaPage(ctx, job, genesis, page.Entries); err != nil {
		t.Fatal(err)
	}
	first := page.LastCheckpoint
	if err = (fedStore{replica, tenant}).View(ctx, func(ctx context.Context, f *federation.State) error {
		c := ctx.Value(txKey{}).(tenantTx).conn
		var cat catalog.State
		if _, err := c.Read(catRow, &cat); err != nil {
			return err
		}
		hit, err := cat.Search(ctx, sqlIndex{c}, "猫", "", "", 1)
		if err != nil {
			return err
		}
		if len(hit.Hits) != 1 || hit.Hits[0].VideoID != vid || f.Covered == nil || *f.Covered != first {
			return fmt.Errorf("replica search not installed atomically: %+v", hit)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if _, err = writer.revoke(ctx, tenant, m.LibraryID, "device-a", "revoke-a"); err != nil {
		t.Fatal(err)
	}
	page, job = pull(first)
	if err := replica.applyReplicaPage(ctx, job, first, page.Entries); err != nil {
		t.Fatal(err)
	}
	if err = (fedStore{replica, tenant}).View(ctx, func(ctx context.Context, f *federation.State) error {
		known, err := replicaRevoked(ctx.Value(txKey{}).(tenantTx).conn, "device-a")
		if err != nil {
			return err
		}
		if !known || f.Covered == nil || *f.Covered != page.LastCheckpoint {
			return fmt.Errorf("known revocation was not published with coverage")
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
}
