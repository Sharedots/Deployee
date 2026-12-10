package mobileapi

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"

	"deployee.local/runner/internal/runner"
	"deployee.local/runner/internal/tunnel"
)

type stubExec struct {
	handler func(cwd, name string, args ...string) (string, error)
}

func (s stubExec) Run(cwd string, _ time.Duration, _ string, name string, args ...string) (string, error) {
	if s.handler != nil {
		return s.handler(cwd, name, args...)
	}
	return "", nil
}

func setupGitRepo(t *testing.T) string {
	t.Helper()
	repo := filepath.Join(t.TempDir(), "mobile-backend")
	if err := os.MkdirAll(repo, 0o755); err != nil {
		t.Fatal(err)
	}
	exec := runner.OSExecutor{}
	if _, err := exec.Run(repo, 15*time.Second, "", "git", "init", "-q"); err != nil {
		t.Skipf("git not available: %v", err)
	}
	_ = os.WriteFile(filepath.Join(repo, "package.json"), []byte(`{"scripts":{"start":"node server.js"}}`), 0o644)
	_ = os.WriteFile(filepath.Join(repo, "package-lock.json"), []byte(`{}`), 0o644)
	_ = os.WriteFile(filepath.Join(repo, "server.js"), []byte(`console.log('ok')`), 0o644)
	if _, err := exec.Run(repo, 15*time.Second, "", "git", "add", "--all"); err != nil {
		t.Fatal(err)
	}
	if _, err := exec.Run(repo, 15*time.Second, "", "git", "-c", "user.email=test@example.test", "-c", "user.name=Test", "commit", "-qm", "first"); err != nil {
		t.Fatal(err)
	}
	return repo
}

func apiDo(t *testing.T, url, method, token string, body any) *http.Response {
	t.Helper()
	var buf bytes.Buffer
	if body != nil {
		if err := json.NewEncoder(&buf).Encode(body); err != nil {
			t.Fatal(err)
		}
	}
	var bodyReader *bytes.Reader
	if body != nil {
		bodyReader = bytes.NewReader(buf.Bytes())
	} else {
		bodyReader = bytes.NewReader(nil)
	}
	req, err := http.NewRequest(method, url, bodyReader)
	if err != nil {
		t.Fatal(err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	return resp
}

func TestPairingAndAuth(t *testing.T) {
	repo := setupGitRepo(t)
	state := t.TempDir()
	token, err := PairingCode(state)
	if err != nil {
		t.Fatal(err)
	}
	token2, err := PairingCode(state)
	if err != nil || token2 != token {
		t.Fatalf("expected persisted pairing code, got %q vs %q (%v)", token2, token, err)
	}

	srv := httptest.NewServer(NewAPIHandler(NewMobileRunner(repo, state, "", ""), token, nil))
	defer srv.Close()

	unauth := apiDo(t, srv.URL+"/v1/status", http.MethodGet, "", nil)
	_ = unauth.Body.Close()
	if unauth.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", unauth.StatusCode)
	}

	auth := apiDo(t, srv.URL+"/v1/status", http.MethodGet, token, nil)
	defer auth.Body.Close()
	if auth.StatusCode != http.StatusOK {
		t.Fatalf("expected 200, got %d", auth.StatusCode)
	}
	if auth.Header.Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("missing X-Content-Type-Options: nosniff")
	}
	var payload map[string]any
	_ = json.NewDecoder(auth.Body).Decode(&payload)
	if payload["project"] != "mobile-backend" {
		t.Fatalf("expected project mobile-backend, got %v", payload["project"])
	}
}

func TestPreviewAndDeployValidation(t *testing.T) {
	repo := setupGitRepo(t)
	state := t.TempDir()
	token, _ := PairingCode(state)
	mr := NewMobileRunner(repo, state, "", "")
	srv := httptest.NewServer(NewAPIHandler(mr, token, nil))
	defer srv.Close()

	resp := apiDo(t, srv.URL+"/v1/plan", http.MethodPost, token, map[string]any{
		"start":      "node server.js",
		"port":       "8090",
		"cpu-cores":  "0.5",
		"memory-mib": "96",
	})
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on /v1/plan, got %d", resp.StatusCode)
	}
	var planned map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&planned)
	if planned["runtime"] != "node" || planned["install"] != "npm ci" || planned["port"] != float64(8090) {
		t.Fatalf("unexpected plan: %+v", planned)
	}
	rev, _ := planned["revision"].(string)
	if !regexp.MustCompile(`^[a-f0-9]{40}$`).MatchString(rev) {
		t.Fatalf("expected 40-char sha, got %q", rev)
	}

	// Reject moving refs
	for _, badRef := range []string{"HEAD", "main", "v1.0.0", "abc123", ""} {
		badResp := apiDo(t, srv.URL+"/v1/deploy", http.MethodPost, token, map[string]any{"revision": badRef})
		_ = badResp.Body.Close()
		if badResp.StatusCode != http.StatusBadRequest {
			t.Fatalf("expected 400 for bad ref %q, got %d", badRef, badResp.StatusCode)
		}
	}

	// Reject PORT in env
	badEnv := apiDo(t, srv.URL+"/v1/deploy", http.MethodPost, token, map[string]any{
		"revision": rev,
		"env":      map[string]any{"PORT": "9999"},
	})
	_ = badEnv.Body.Close()
	if badEnv.StatusCode != http.StatusBadRequest {
		t.Fatalf("expected 400 for PORT env, got %d", badEnv.StatusCode)
	}

	// Reject newline in env value
	badNewline := apiDo(t, srv.URL+"/v1/deploy", http.MethodPost, token, map[string]any{
		"revision": rev,
		"env":      map[string]any{"FOO": "bar\nbaz"},
	})
	_ = badNewline.Body.Close()
	if badNewline.StatusCode != http.StatusBadRequest {
		t.Fatalf("expected 400 for newline env, got %d", badNewline.StatusCode)
	}
}

func TestResourcesAndPrebuiltImagePlan(t *testing.T) {
	repo := setupGitRepo(t)
	state := t.TempDir()
	token, _ := PairingCode(state)
	mr := NewMobileRunner(repo, state, "", "")
	mr.Exec = stubExec{
		handler: func(cwd, name string, args ...string) (string, error) {
			if name == "docker" && len(args) > 0 && args[0] == "info" {
				return fmt.Sprintf("8 %d true true true", 4096*runner.MiB), nil
			}
			return runner.OSExecutor{}.Run(cwd, 15*time.Second, "", name, args...)
		},
	}
	srv := httptest.NewServer(NewAPIHandler(mr, token, nil))
	defer srv.Close()

	resResp := apiDo(t, srv.URL+"/v1/resources", http.MethodGet, token, nil)
	defer resResp.Body.Close()
	if resResp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on /v1/resources, got %d", resResp.StatusCode)
	}
	var capMap map[string]any
	_ = json.NewDecoder(resResp.Body).Decode(&capMap)
	if capMap["cpu_cores"] != float64(8) || capMap["memory_mib"] != float64(4096) || capMap["swap_limit"] != true {
		t.Fatalf("unexpected resources: %+v", capMap)
	}

	// Prebuilt template image plan
	imgResp := apiDo(t, srv.URL+"/v1/plan", http.MethodPost, token, map[string]any{
		"runtime": "image",
		"image":   "nginxinc/nginx-unprivileged:alpine",
		"port":    "8080",
	})
	defer imgResp.Body.Close()
	if imgResp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on image plan, got %d", imgResp.StatusCode)
	}

	// Reject flag-like image ref
	badImg := apiDo(t, srv.URL+"/v1/plan", http.MethodPost, token, map[string]any{
		"runtime": "image",
		"image":   "--privileged",
		"port":    "8080",
	})
	_ = badImg.Body.Close()
	if badImg.StatusCode != http.StatusBadRequest {
		t.Fatalf("expected 400 on bad image ref, got %d", badImg.StatusCode)
	}
}

func makeZipBytes(t *testing.T, files map[string]string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for name, content := range files {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write([]byte(content)); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestImportZipProjectScopedPlanAndTraversalRejection(t *testing.T) {
	root := t.TempDir()
	state := filepath.Join(root, "state")
	projects := filepath.Join(root, "projects")
	token, _ := PairingCode(state)
	pm := NewProjectManager(projects, state, "", 18080)
	srv := httptest.NewServer(NewAPIHandler(nil, token, pm))
	defer srv.Close()

	zipData := makeZipBytes(t, map[string]string{
		"owner-repo-abc1234/Dockerfile": "FROM busybox:1.37-musl\nCMD [\"sleep\",\"60\"]\n",
	})
	rev := strings.Repeat("a", 40)
	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/v1/import", bytes.NewReader(zipData))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/zip")
	req.Header.Set("X-Deployee-Project", "demo-app")
	req.Header.Set("X-Deployee-Revision", rev)
	req.Header.Set("X-Deployee-Repo", "owner/repo")
	req.Header.Set("X-Deployee-Branch", "main")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on import, got %d", resp.StatusCode)
	}

	planResp := apiDo(t, srv.URL+"/v1/plan", http.MethodPost, token, map[string]any{
		"project":  "demo-app",
		"revision": rev,
	})
	defer planResp.Body.Close()
	if planResp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on project plan, got %d", planResp.StatusCode)
	}
	var planned map[string]any
	_ = json.NewDecoder(planResp.Body).Decode(&planned)
	if planned["runtime"] != "docker" || planned["revision"] != rev {
		t.Fatalf("unexpected project plan: %+v", planned)
	}

	// Reject path traversal
	badZip := makeZipBytes(t, map[string]string{"../evil.txt": "nope"})
	badReq, _ := http.NewRequest(http.MethodPost, srv.URL+"/v1/import", bytes.NewReader(badZip))
	badReq.Header.Set("Authorization", "Bearer "+token)
	badReq.Header.Set("Content-Type", "application/zip")
	badReq.Header.Set("X-Deployee-Project", "demo-app")
	badReq.Header.Set("X-Deployee-Revision", rev)
	badResp, err := http.DefaultClient.Do(badReq)
	if err != nil {
		t.Fatal(err)
	}
	_ = badResp.Body.Close()
	if badResp.StatusCode != http.StatusBadRequest {
		t.Fatalf("expected 400 for zip traversal, got %d", badResp.StatusCode)
	}

	// Reject symlinks in zip
	var symBuf bytes.Buffer
	zw := zip.NewWriter(&symBuf)
	hdr := &zip.FileHeader{Name: "link"}
	hdr.SetMode(os.ModeSymlink | 0o777)
	w, _ := zw.CreateHeader(hdr)
	_, _ = w.Write([]byte("/etc/passwd"))
	_ = zw.Close()
	if err := SafeExtractZip(symBuf.Bytes(), t.TempDir()); err == nil || !strings.Contains(err.Error(), "Symlinks") {
		t.Fatalf("expected symlink rejection, got %v", err)
	}
}

func TestWorkloadProxyIsolatesManagementAndForwardsActive(t *testing.T) {
	root := t.TempDir()
	pm := NewProjectManager(filepath.Join(root, "projects"), filepath.Join(root, "state"), "", 18080)
	wsrv := httptest.NewServer(NewWorkloadHandler(pm))
	defer wsrv.Close()

	// Without active release, returns 503 and never exposes /v1/status
	resp, err := http.Get(wsrv.URL + "/v1/status")
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("expected 503 when no active release, got %d", resp.StatusCode)
	}

	// With active release pointing to a backend server, proxies cleanly
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("hello:" + r.URL.Path))
	}))
	defer backend.Close()
	_, portStr, _ := net.SplitHostPort(strings.TrimPrefix(backend.URL, "http://"))
	port, _ := strconv.Atoi(portStr)

	_, mr, _ := pm.Get("default")
	if err := runner.Promote(filepath.Join(mr.State, "releases.json"), &runner.Release{
		Revision: "rev1", Container: "c1", HostPort: port, HealthPath: "/",
	}, nil); err != nil {
		t.Fatal(err)
	}

	proxied, err := http.Get(wsrv.URL + "/api/ping")
	if err != nil {
		t.Fatal(err)
	}
	defer proxied.Body.Close()
	if proxied.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 from workload proxy, got %d", proxied.StatusCode)
	}
	var bodyBuf bytes.Buffer
	_, _ = bodyBuf.ReadFrom(proxied.Body)
	if bodyBuf.String() != "hello:/api/ping" {
		t.Fatalf("unexpected proxied body %q", bodyBuf.String())
	}
}

func TestRedactSecretsAndStopActive(t *testing.T) {
	raw := "Authorization: Bearer abcdef1234567890\nghp_1234567890abcdef1234567890abcdef\ngithub_pat_11ABCDEF0123456789_xyz\n"
	redacted := RedactSecrets(raw)
	for _, secret := range []string{"abcdef1234567890", "ghp_1234567890abcdef1234567890abcdef", "github_pat_11ABCDEF0123456789_xyz"} {
		if strings.Contains(redacted, secret) {
			t.Fatalf("secret %q leaked in %q", secret, redacted)
		}
	}
	if !strings.Contains(redacted, "[REDACTED]") {
		t.Fatalf("expected [REDACTED] marker in %q", redacted)
	}

	state := t.TempDir()
	mr := NewMobileRunner(t.TempDir(), state, "", "")
	mr.appendLine("error with Bearer my_secret_token_987654321\n")
	mr.Exec = stubExec{
		handler: func(_, name string, args ...string) (string, error) {
			if name == "docker" && len(args) > 0 && args[0] == "stats" {
				return "1.25%|24MiB / 128MiB", nil
			}
			return "", nil
		},
	}
	prev := &runner.Release{Revision: "prev", Container: "c-prev", HostPort: 9001, HealthPath: "/"}
	curr := &runner.Release{Revision: "curr", Container: "c-curr", HostPort: 9002, HealthPath: "/"}
	_ = runner.Promote(filepath.Join(state, "releases.json"), curr, prev)

	st, err := mr.Status()
	if err != nil {
		t.Fatal(err)
	}
	out, _ := st["output"].(string)
	if strings.Contains(out, "my_secret_token_987654321") || !strings.Contains(out, "[REDACTED]") {
		t.Fatalf("status output leaked secret: %q", out)
	}
	if st["container_stats"] == nil {
		t.Fatalf("expected container_stats in status")
	}

	if _, err := mr.StopActive(); err != nil {
		t.Fatal(err)
	}
	after, _ := runner.ReadState(filepath.Join(state, "releases.json"))
	if after.Active != nil || after.Previous == nil || after.Previous.Container != "c-prev" {
		t.Fatalf("expected active cleared and previous preserved, got %+v", after)
	}
}

func TestAsyncDeployAndRollbackViaHTTP(t *testing.T) {
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	defer backend.Close()
	_, portStr, _ := net.SplitHostPort(strings.TrimPrefix(backend.URL, "http://"))
	port, _ := strconv.Atoi(portStr)

	repo := setupGitRepo(t)
	state := t.TempDir()
	token, _ := PairingCode(state)
	mr := NewMobileRunner(repo, state, "", "")
	mr.Exec = stubExec{
		handler: func(cwd, name string, args ...string) (string, error) {
			if name == "docker" && len(args) > 0 {
				switch args[0] {
				case "info":
					return fmt.Sprintf("4 %d true true true", 1024*runner.MiB), nil
				case "run":
					return "cid-123\n", nil
				case "port":
					return fmt.Sprintf("127.0.0.1:%d\n", port), nil
				case "stats":
					return "0.5%|16MiB / 128MiB", nil
				default:
					return "", nil
				}
			}
			return runner.OSExecutor{}.Run(cwd, 15*time.Second, "", name, args...)
		},
	}

	srv := httptest.NewServer(NewAPIHandler(mr, token, nil))
	defer srv.Close()

	planResp := apiDo(t, srv.URL+"/v1/plan", http.MethodPost, token, map[string]any{
		"start": "node server.js",
	})
	var planned map[string]any
	_ = json.NewDecoder(planResp.Body).Decode(&planned)
	_ = planResp.Body.Close()
	rev, _ := planned["revision"].(string)

	depResp := apiDo(t, srv.URL+"/v1/deploy", http.MethodPost, token, map[string]any{
		"revision": rev,
		"start":    "node server.js",
		"env":      map[string]any{"NODE_ENV": "production"},
	})
	_ = depResp.Body.Close()
	if depResp.StatusCode != http.StatusAccepted {
		t.Fatalf("expected 202 Accepted, got %d", depResp.StatusCode)
	}

	var statusPayload map[string]any
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		stResp := apiDo(t, srv.URL+"/v1/status", http.MethodGet, token, nil)
		_ = json.NewDecoder(stResp.Body).Decode(&statusPayload)
		_ = stResp.Body.Close()
		if statusPayload["job"] == "succeeded" || statusPayload["job"] == "failed" {
			break
		}
		time.Sleep(25 * time.Millisecond)
	}
	if statusPayload["job"] != "succeeded" {
		t.Fatalf("expected job succeeded, got %v (output=%v)", statusPayload["job"], statusPayload["output"])
	}
	if statusPayload["active"] == nil {
		t.Fatalf("expected active release after deploy")
	}
}

func TestTLSServerHandshakeAndBootstrap(t *testing.T) {
	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "DePloyee Phone Runner"},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(24 * time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &priv.PublicKey, priv)
	if err != nil {
		t.Fatal(err)
	}
	keyDER, err := x509.MarshalECPrivateKey(priv)
	if err != nil {
		t.Fatal(err)
	}

	dir := t.TempDir()
	certFile := filepath.Join(dir, "phone-cert.pem")
	keyFile := filepath.Join(dir, "phone-key.pem")
	_ = os.WriteFile(certFile, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0o600)
	_ = os.WriteFile(keyFile, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER}), 0o600)

	tlsCfg, err := LoadTLSConfig(certFile, keyFile)
	if err != nil {
		t.Fatalf("LoadTLSConfig error: %v", err)
	}
	sum := sha256.Sum256(der)
	fp := hex.EncodeToString(sum[:])

	token, _ := PairingCode(dir)
	if err := WriteBootstrap(dir, token, fp); err != nil {
		t.Fatalf("WriteBootstrap error: %v", err)
	}
	bootRaw, _ := os.ReadFile(filepath.Join(dir, "bootstrap.json"))
	if !strings.Contains(string(bootRaw), fp) || !strings.Contains(string(bootRaw), token) {
		t.Fatalf("bootstrap.json missing token or fingerprint: %s", string(bootRaw))
	}

	mr := NewMobileRunner(t.TempDir(), dir, "", "tls-proj")
	srv := MakeServer(0, mr, token, tlsCfg, nil)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go func() { _ = srv.ServeTLS(ln, "", "") }()
	defer srv.Close()

	client := &http.Client{
		Transport: &http.Transport{
			TLSClientConfig: &tls.Config{
				InsecureSkipVerify: true,
				VerifyPeerCertificate: func(rawCerts [][]byte, _ [][]*x509.Certificate) error {
					gotSum := sha256.Sum256(rawCerts[0])
					if hex.EncodeToString(gotSum[:]) != fp {
						return fmt.Errorf("fingerprint mismatch")
					}
					return nil
				},
			},
		},
	}
	req, _ := http.NewRequest(http.MethodGet, "https://"+ln.Addr().String()+"/v1/status", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := client.Do(req)
	if err != nil {
		t.Fatalf("TLS request failed: %v", err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 over TLS, got %d", resp.StatusCode)
	}
}

func TestTunnelEndpointsSecurityAndLifecycle(t *testing.T) {
	// Also verify TUNNEL_TOKEN redaction
	scrubbed := RedactSecrets("TUNNEL_TOKEN=eyJhIjoiMTIzNDU2Nzg5MCJ9 --token eyJhIjoiMTIzNDU2Nzg5MCJ9")
	if strings.Contains(scrubbed, "eyJhIjoiMTIzNDU2Nzg5MCJ9") {
		t.Fatalf("tunnel token leaked after RedactSecrets: %q", scrubbed)
	}

	root := t.TempDir()
	state := filepath.Join(root, "state")
	projects := filepath.Join(root, "projects")
	token, _ := PairingCode(state)
	pm := NewProjectManager(projects, state, "", 18080)

	tm := tunnel.NewManager("/usr/local/bin/cloudflared")
	tm.VerifyURL = func(_ context.Context, _ string) bool { return true }
	var capturedArgs []string
	tm.Starter = func(ctx context.Context, _ string, args []string, _ []string) (tunnel.Process, error) {
		capturedArgs = append([]string(nil), args...)
		pr, pw := io.Pipe()
		go func() {
			_, _ = pw.Write([]byte("INF https://live-workload-9999.trycloudflare.com\n"))
			<-ctx.Done()
			_ = pw.Close()
		}()
		return &fakeTunnelProc{stderr: pr, ctx: ctx}, nil
	}

	srv := httptest.NewServer(NewAPIHandlerWithTunnel(nil, token, pm, tm))
	defer srv.Close()

	// Starting tunnel before any active workload must fail (400)
	noWorkResp := apiDo(t, srv.URL+"/v1/tunnel/start", http.MethodPost, token, map[string]any{"mode": "quick"})
	_ = noWorkResp.Body.Close()
	if noWorkResp.StatusCode != http.StatusBadRequest {
		t.Fatalf("expected 400 when no active workload, got %d", noWorkResp.StatusCode)
	}

	// Promote an active release and start tunnel -> must target workload port 18080 only
	_, mr, _ := pm.Get("default")
	_ = runner.Promote(filepath.Join(mr.State, "releases.json"), &runner.Release{
		Revision: "rev1", Container: "c1", HostPort: 41234, HealthPath: "/",
	}, nil)

	startResp := apiDo(t, srv.URL+"/v1/tunnel/start", http.MethodPost, token, map[string]any{"mode": "quick"})
	defer startResp.Body.Close()
	if startResp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on /v1/tunnel/start, got %d", startResp.StatusCode)
	}
	var st tunnel.Status
	_ = json.NewDecoder(startResp.Body).Decode(&st)
	if !st.Enabled || st.URL != "https://live-workload-9999.trycloudflare.com" || !st.Verified {
		t.Fatalf("unexpected tunnel status: %+v", st)
	}
	if !strings.Contains(strings.Join(capturedArgs, " "), "127.0.0.1:18080") {
		t.Fatalf("expected tunnel to target workload port 18080, got args %v", capturedArgs)
	}

	// Stopping active workload must also tear down the tunnel
	stopResp := apiDo(t, srv.URL+"/v1/stop", http.MethodPost, token, map[string]any{})
	_ = stopResp.Body.Close()
	if tm.Status().Enabled || tm.Status().State != "stopped" {
		t.Fatalf("expected /v1/stop to tear down active tunnel, got %+v", tm.Status())
	}
}

type fakeTunnelProc struct {
	stderr io.ReadCloser
	ctx    context.Context
}

func (f *fakeTunnelProc) Stderr() io.ReadCloser { return f.stderr }
func (f *fakeTunnelProc) Wait() error {
	<-f.ctx.Done()
	return f.ctx.Err()
}
func (f *fakeTunnelProc) Kill() error { return nil }

func TestZipImportRejectsPathTraversal(t *testing.T) {
	t.Parallel()
	dest := t.TempDir()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	w, err := zw.Create("../../etc/evil")
	if err != nil {
		t.Fatal(err)
	}
	_, _ = w.Write([]byte("pwn"))
	_ = zw.Close()

	if err := SafeExtractZip(buf.Bytes(), dest); err == nil {
		t.Fatal("expected zip-slip path traversal to fail")
	}
	if _, statErr := os.Stat(filepath.Join(filepath.Dir(dest), "evil")); !os.IsNotExist(statErr) {
		t.Fatal("traversal wrote outside destination")
	}
}

func TestConcurrentMobileAPIStatusAndLogs(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	state := filepath.Join(root, "state")
	projects := filepath.Join(root, "projects")
	token, _ := PairingCode(state)
	pm := NewProjectManager(projects, state, "", 18080)
	tm := tunnel.NewManager("/usr/local/bin/cloudflared")
	srv := httptest.NewServer(NewAPIHandlerWithTunnel(nil, token, pm, tm))
	defer srv.Close()

	errCh := make(chan error, 16)
	for i := 0; i < 8; i++ {
		go func() {
			r := apiDo(t, srv.URL+"/v1/status", http.MethodGet, token, nil)
			defer r.Body.Close()
			if r.StatusCode != http.StatusOK {
				errCh <- fmt.Errorf("status code %d", r.StatusCode)
				return
			}
			errCh <- nil
		}()
		go func() {
			r := apiDo(t, srv.URL+"/v1/tunnel/status", http.MethodGet, token, nil)
			defer r.Body.Close()
			if r.StatusCode != http.StatusOK {
				errCh <- fmt.Errorf("tunnel status code %d", r.StatusCode)
				return
			}
			scrubbed := RedactSecrets("TUNNEL_TOKEN=secret-should-redact-1234567890")
			if strings.Contains(scrubbed, "secret-should-redact") {
				errCh <- fmt.Errorf("token leaked after RedactSecrets: %q", scrubbed)
				return
			}
			errCh <- nil
		}()
	}
	for i := 0; i < 16; i++ {
		if err := <-errCh; err != nil {
			t.Fatal(err)
		}
	}
}
