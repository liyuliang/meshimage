package config

import (
	"errors"
	"testing"
)

func TestCryptoAndCredentialStore(t *testing.T) {
	mgr := NewManager("super-secret-master-key-32bytes!", nil)
	if v := mgr.GetInt("node.max_disk_usage_pct", 0); v != 85 {
		t.Fatalf("expected default max_disk_usage_pct=85, got %d", v)
	}
	mgr.SetConfig("node.max_disk_usage_pct", "90", "int", "custom threshold")
	if v := mgr.GetInt("node.max_disk_usage_pct", 0); v != 90 {
		t.Fatalf("expected updated max_disk_usage_pct=90, got %d", v)
	}

	cred, err := mgr.SaveCredential("oss-hz", "ALIYUN_OSS", "oss-cn-hangzhou.aliyuncs.com", "cn-hangzhou", "mesh-photos", "AKID123", "SECRET_XYZ_999")
	if err != nil {
		t.Fatalf("SaveCredential failed: %v", err)
	}
	if cred.SecretEnc == "SECRET_XYZ_999" || cred.SecretEnc == "" {
		t.Fatalf("expected encrypted secret, got %q", cred.SecretEnc)
	}

	plain, err := mgr.GetDecryptedSecret(cred.ID)
	if err != nil || plain != "SECRET_XYZ_999" {
		t.Fatalf("GetDecryptedSecret failed: plain=%q err=%v", plain, err)
	}

	if _, err := DecryptSecret("wrong-master-key", cred.SecretEnc); !errors.Is(err, ErrInvalidCiphertext) {
		t.Fatalf("expected ErrInvalidCiphertext with wrong key, got %v", err)
	}
}
