package main

import "testing"

func TestMobileAPICLIValidation(t *testing.T) {
	if code := run([]string{"--state", t.TempDir()}); code != 2 {
		t.Fatalf("expected exit 2 when neither repo nor --projects-dir given, got %d", code)
	}
	if code := run([]string{"--projects-dir", t.TempDir(), "--state", t.TempDir(), "--env-file", "does-not-exist.env"}); code != 2 {
		t.Fatalf("expected exit 2 for missing env-file, got %d", code)
	}
	if code := run([]string{"--projects-dir", t.TempDir(), "--state", t.TempDir(), "--phone-tls", "missing.crt"}); code != 2 {
		t.Fatalf("expected exit 2 for incomplete --phone-tls args, got %d", code)
	}
}
