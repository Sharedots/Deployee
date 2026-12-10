package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestCLIStatusAndImagePlan(t *testing.T) {
	state := t.TempDir()
	if code := run([]string{"--state", state, "status"}); code != 0 {
		t.Fatalf("expected exit 0 for status, got %d", code)
	}
	if code := run([]string{"--state", state, "plan", "--runtime", "image", "--image", "nginx:alpine", "--port", "8080"}); code != 0 {
		t.Fatalf("expected exit 0 for image plan, got %d", code)
	}
	if code := run([]string{"--state", state, "plan"}); code != 1 {
		t.Fatalf("expected exit 1 when missing repo, got %d", code)
	}
	if code := run([]string{"--state", state, "rollback", "--health-timeout", "999"}); code != 2 {
		t.Fatalf("expected exit 2 for out-of-range health-timeout, got %d", code)
	}
	_ = os.RemoveAll(filepath.Join(state, "deploy.lock"))
}
