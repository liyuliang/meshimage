package album

import (
	"errors"
	"testing"
	"time"
)

func TestAlbumService_BackupGroupShareAndRestorePermissions(t *testing.T) {
	svc := NewService()

	alice, err := svc.CreateUser("alice", 0)
	if err != nil {
		t.Fatalf("CreateUser alice: %v", err)
	}
	bob, err := svc.CreateUser("bob", 0)
	if err != nil {
		t.Fatalf("CreateUser bob: %v", err)
	}

	grp, err := svc.CreateGroup(alice.ID, "Family Album")
	if err != nil {
		t.Fatalf("CreateGroup: %v", err)
	}
	// Bob joins as VIEWER without archive restore permission.
	if err := svc.AddGroupMember(grp.ID, bob.ID, RoleViewer, false); err != nil {
		t.Fatalf("AddGroupMember: %v", err)
	}

	now := time.Now().UTC()
	liveAsset, err := svc.CommitAsset(CommitRequest{
		OwnerID:           alice.ID,
		MediaType:         MediaLivePhoto,
		MimeType:          "image/heic",
		OriginalFilename:  "IMG_001.HEIC",
		PrimaryObjectHash: "hash-live-heic",
		PairedVideoHash:   "hash-live-mov",
		SizeBytes:         5 * 1024 * 1024,
		CapturedAt:        &now,
	})
	if err != nil {
		t.Fatalf("CommitAsset live photo: %v", err)
	}
	if liveAsset.PairedVideoPath == "" {
		t.Fatalf("expected paired_video_path for live photo")
	}

	_, err = svc.CommitAsset(CommitRequest{
		OwnerID:           alice.ID,
		MediaType:         MediaPhoto,
		MimeType:          "image/png",
		OriginalFilename:  "Screenshot.png",
		IsScreenshot:      true,
		PrimaryObjectHash: "hash-screenshot",
		SizeBytes:         500 * 1024,
	})
	if err != nil {
		t.Fatalf("CommitAsset screenshot: %v", err)
	}

	// BatchCheck detects existing hashes.
	existing := svc.BatchCheck([]string{"hash-live-heic", "hash-missing"})
	if len(existing) != 1 || existing[0] != "hash-live-heic" {
		t.Fatalf("unexpected BatchCheck result: %v", existing)
	}

	// Sync excluding screenshots returns only the live photo.
	synced, err := svc.SyncChanges(alice.ID, 0, 0, true)
	if err != nil || len(synced) != 1 || synced[0].ID != liveAsset.ID {
		t.Fatalf("expected 1 non-screenshot asset, got %+v err=%v", synced, err)
	}

	// Zero-copy share to group.
	cnt, err := svc.ShareAssetsToGroup(alice.ID, grp.ID, []int64{liveAsset.ID})
	if err != nil || cnt != 1 {
		t.Fatalf("ShareAssetsToGroup failed: cnt=%d err=%v", cnt, err)
	}

	// Archive after 181 days.
	archived := svc.RunArchiveSweep(now.Add(181 * 24 * time.Hour))
	if len(archived) != 2 {
		t.Fatalf("expected 2 archived assets after 181 days, got %d", len(archived))
	}

	// Bob cannot trigger restore without can_restore=true.
	if _, err := svc.RequestRestore(bob.ID, liveAsset.ID); !errors.Is(err, ErrPermissionDenied) {
		t.Fatalf("expected ErrPermissionDenied for Bob, got %v", err)
	}

	// Grant Bob can_restore=true -> restore succeeds.
	_ = svc.AddGroupMember(grp.ID, bob.ID, RoleMember, true)
	restored, err := svc.RequestRestore(bob.ID, liveAsset.ID)
	if err != nil || restored.RestoreStatus != "RESTORING" {
		t.Fatalf("expected RESTORING status, got %+v err=%v", restored, err)
	}
}

func TestAlbumService_SimilarClusteringAndSafeBatchDelete(t *testing.T) {
	svc := NewService()
	u, _ := svc.CreateUser("charlie", 0)

	t0 := time.Now().UTC()
	t1 := t0.Add(3 * time.Second)

	a1, _ := svc.CommitAsset(CommitRequest{
		OwnerID: u.ID, MediaType: MediaPhoto, PrimaryObjectHash: "h1",
		SizeBytes: 1000, PHash: 0b1111000011110000, CapturedAt: &t0,
	})
	a2, _ := svc.CommitAsset(CommitRequest{
		OwnerID: u.ID, MediaType: MediaPhoto, PrimaryObjectHash: "h2",
		SizeBytes: 4000, PHash: 0b1111000011110011, CapturedAt: &t1, // Hamming distance 2, within 10s
	})

	groups := svc.FindSimilarGroups(u.ID)
	if len(groups) != 1 || groups[0].RecommendedKeepID != a2.ID {
		t.Fatalf("expected 1 similar group recommending larger a2, got %+v", groups)
	}

	// Archive a1, leave a2 in STANDARD -> delete both at day 190:
	// a2 (STANDARD) -> immediate purge; a1 (ARCHIVE < 60 days) -> delayed purge.
	_ = svc.RunArchiveSweep(t0.Add(181 * 24 * time.Hour))
	// Reset a2 back to STANDARD to verify mixed batch-delete behavior.
	svc.mu.Lock()
	svc.assets[a2.ID].StorageTier = "STANDARD"
	svc.mu.Unlock()

	imm, del := svc.BatchDelete(u.ID, []int64{a1.ID, a2.ID}, t0.Add(190*24*time.Hour))
	if len(imm) != 1 || imm[0] != a2.ID || len(del) != 1 || del[0] != a1.ID {
		t.Fatalf("unexpected batch delete split: imm=%v del=%v", imm, del)
	}
}

func TestAlbumService_ArchiveSweep60Vs180DaysAndUserQuota(t *testing.T) {
	svc := NewService()
	u, _ := svc.CreateUser("dave", 1000)

	cam, err := svc.CommitAsset(CommitRequest{
		OwnerID: u.ID, MediaType: MediaPhoto, PrimaryObjectHash: "cam-1", SizeBytes: 600,
	})
	if err != nil {
		t.Fatalf("commit camera photo: %v", err)
	}
	shot, err := svc.CommitAsset(CommitRequest{
		OwnerID: u.ID, MediaType: MediaPhoto, IsScreenshot: true, PrimaryObjectHash: "shot-1", SizeBytes: 300,
	})
	if err != nil {
		t.Fatalf("commit screenshot: %v", err)
	}
	// Exceeding user quota (900 + 200 > 1000) must return ErrQuotaExceeded.
	if _, err := svc.CommitAsset(CommitRequest{
		OwnerID: u.ID, MediaType: MediaPhoto, PrimaryObjectHash: "over-quota", SizeBytes: 200,
	}); !errors.Is(err, ErrQuotaExceeded) {
		t.Fatalf("expected ErrQuotaExceeded, got %v", err)
	}

	// At day 61: screenshot is archived, camera photo remains STANDARD.
	day61 := cam.UploadedAt.Add(61 * 24 * time.Hour)
	swept61 := svc.RunArchiveSweep(day61)
	if len(swept61) != 1 || swept61[0] != shot.ID || cam.StorageTier != "STANDARD" {
		t.Fatalf("expected only screenshot archived at day 61, got swept=%v camTier=%s", swept61, cam.StorageTier)
	}

	// At day 181: camera photo transitions to ARCHIVE.
	day181 := cam.UploadedAt.Add(181 * 24 * time.Hour)
	swept181 := svc.RunArchiveSweep(day181)
	if len(swept181) != 1 || swept181[0] != cam.ID || cam.StorageTier != "ARCHIVE" {
		t.Fatalf("expected camera photo archived at day 181, got swept=%v camTier=%s", swept181, cam.StorageTier)
	}
}

func TestAlbumService_CommitIdempotentAcrossDevicesAndDeletedRecommit(t *testing.T) {
	svc := NewService()
	alice, _ := svc.CreateUser("alice-dedup", 1000)
	bob, _ := svc.CreateUser("bob-dedup", 1000)

	// Upload from Android device
	first, err := svc.CommitAsset(CommitRequest{
		OwnerID:           alice.ID,
		DeviceID:          "android-1",
		MediaType:         MediaPhoto,
		OriginalFilename:  "IMG_2026.JPG",
		PrimaryObjectHash: "sha-same-photo",
		SizeBytes:         600,
	})
	if err != nil {
		t.Fatalf("first commit failed: %v", err)
	}

	// Same user uploads identical hash from iPhone even when free quota < SizeBytes (600 + 600 > 1000)
	dup, err := svc.CommitAsset(CommitRequest{
		OwnerID:           alice.ID,
		DeviceID:          "iphone-1",
		MediaType:         MediaPhoto,
		OriginalFilename:  "IMG_2026.JPG",
		PrimaryObjectHash: "sha-same-photo",
		SizeBytes:         600,
		Width:             4032,
		Height:            3024,
		Location:          "北京市",
	})
	if err != nil {
		t.Fatalf("idempotent commit across devices failed: %v", err)
	}
	if dup.ID != first.ID {
		t.Fatalf("expected existing asset ID=%d, got %d", first.ID, dup.ID)
	}
	freshAlice, _ := svc.GetUser(alice.ID)
	if freshAlice.UsedBytes != 600 {
		t.Fatalf("expected quota charged once (600), got %d", freshAlice.UsedBytes)
	}
	if dup.Width != 4032 || dup.Location != "北京市" {
		t.Fatalf("expected metadata backfill on idempotent commit, got width=%d loc=%q", dup.Width, dup.Location)
	}

	// Another user (bob) committing same object hash gets a separate asset under bob
	bobAsset, err := svc.CommitAsset(CommitRequest{
		OwnerID:           bob.ID,
		DeviceID:          "android-2",
		MediaType:         MediaPhoto,
		OriginalFilename:  "IMG_2026.JPG",
		PrimaryObjectHash: "sha-same-photo",
		SizeBytes:         600,
	})
	if err != nil || bobAsset.ID == first.ID || bobAsset.OwnerID != bob.ID {
		t.Fatalf("expected separate asset for different owner, got %+v err=%v", bobAsset, err)
	}

	// Re-committing an existing photo with paired_video_hash promotes it to live_photo
	promoted, err := svc.CommitAsset(CommitRequest{
		OwnerID:           bob.ID,
		DeviceID:          "android-2",
		MediaType:         MediaLivePhoto,
		OriginalFilename:  "IMG_2026.JPG",
		PrimaryObjectHash: "sha-same-photo",
		PairedVideoHash:   "sha-same-motion-mp4",
		SizeBytes:         600,
	})
	if err != nil || promoted.ID != bobAsset.ID {
		t.Fatalf("expected existing bob asset on backfill, got %+v err=%v", promoted, err)
	}
	if promoted.MediaType != MediaLivePhoto || promoted.PairedVideoHash != "sha-same-motion-mp4" || promoted.PairedVideoPath == "" {
		t.Fatalf("expected live_photo backfill promotion, got type=%s paired=%q path=%q", promoted.MediaType, promoted.PairedVideoHash, promoted.PairedVideoPath)
	}

	// After deleting alice's asset, re-uploading recreates a fresh active asset
	svc.BatchDelete(alice.ID, []int64{first.ID}, time.Now().UTC())
	recreated, err := svc.CommitAsset(CommitRequest{
		OwnerID:           alice.ID,
		DeviceID:          "web-1",
		MediaType:         MediaPhoto,
		OriginalFilename:  "IMG_2026.JPG",
		PrimaryObjectHash: "sha-same-photo",
		SizeBytes:         600,
	})
        if err != nil || recreated.ID == first.ID {
                t.Fatalf("expected fresh asset after delete, got %+v err=%v", recreated, err)
        }
}

func TestAlbumService_BatchCheckForUserIsolation(t *testing.T) {
	svc := NewService()
	alice, err := svc.CreateUser("alice-ns", 0)
	if err != nil {
		t.Fatalf("CreateUser alice: %v", err)
	}
	bob, err := svc.CreateUser("bob-ns", 0)
	if err != nil {
		t.Fatalf("CreateUser bob: %v", err)
	}
	if _, err := svc.CommitAsset(CommitRequest{
		OwnerID:           alice.ID,
		MediaType:         MediaPhoto,
		OriginalFilename:  "a.jpg",
		PrimaryObjectHash: "shared-hash-1",
		SizeBytes:         10,
	}); err != nil {
		t.Fatalf("CommitAsset: %v", err)
	}
	if got := svc.BatchCheckForUser(alice.ID, []string{"shared-hash-1"}); len(got) != 1 {
		t.Fatalf("expected alice namespace hit, got %v", got)
	}
	if got := svc.BatchCheckForUser(bob.ID, []string{"shared-hash-1"}); len(got) != 0 {
		t.Fatalf("expected bob namespace miss, got %v", got)
	}
	if err := svc.SetPrivatePin(alice.ID, "", "2468"); err != nil {
		t.Fatalf("SetPrivatePin: %v", err)
	}
	if _, err := svc.SetAssetsPrivate(alice.ID, []int64{1}, true); err != nil {
		t.Fatalf("SetAssetsPrivate: %v", err)
	}
	if got := svc.BatchCheckForUser(alice.ID, []string{"shared-hash-1"}); len(got) != 0 {
		t.Fatalf("expected private hash hidden from batch-check, got %v", got)
	}
}
