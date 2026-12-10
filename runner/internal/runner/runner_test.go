package runner

import (
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"
)

type recordedCall struct {
	cwd   string
	input string
	name  string
	args  []string
}

type mockExec struct {
	calls   []recordedCall
	handler func(call recordedCall) (string, error)
}

func (m *mockExec) Run(cwd string, _ time.Duration, input string, name string, args ...string) (string, error) {
	c := recordedCall{cwd: cwd, input: input, name: name, args: append([]string(nil), args...)}
	m.calls = append(m.calls, c)
	if m.handler != nil {
		return m.handler(c)
	}
	return "", nil
}

func strPtr(s string) *string    { return &s }
func intPtr(i int) *int          { return &i }
func floatPtr(f float64) *float64 { return &f }

func writeTestFile(t *testing.T, dir, rel, content string) {
	t.Helper()
	p := filepath.Join(dir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestPlanNodeInfersLockfileAndScripts(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, src, "package.json", `{"scripts":{"start":"node server.js","build":"node build.js"}}`)
	writeTestFile(t, src, "package-lock.json", `{}`)

	settings, err := Plan(src, Options{})
	if err != nil {
		t.Fatalf("unexpected Plan error: %v", err)
	}
	if settings.Runtime != "node" {
		t.Fatalf("expected runtime node, got %q", settings.Runtime)
	}
	if settings.Install == nil || *settings.Install != "npm ci" {
		t.Fatalf("expected install npm ci, got %v", settings.Install)
	}
	if settings.Build == nil || *settings.Build != "npm run build" {
		t.Fatalf("expected build npm run build, got %v", settings.Build)
	}
	if settings.Start == nil || *settings.Start != "npm start" {
		t.Fatalf("expected start npm start, got %v", settings.Start)
	}

	// Missing lockfile should fail unless install is explicit
	srcNoLock := t.TempDir()
	writeTestFile(t, srcNoLock, "package.json", `{"scripts":{"start":"node server.js"}}`)
	if _, err := Plan(srcNoLock, Options{}); err == nil || !strings.Contains(err.Error(), "lockfile") {
		t.Fatalf("expected lockfile error, got %v", err)
	}
}

func TestPlanPythonConfigAndCLIOverrides(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, src, "requirements.txt", "")
	writeTestFile(t, src, "deployee.toml", "start = \"python app.py\"\nhealth_path = \"/ready\"\n")

	settings, err := Plan(src, Options{
		Start:   strPtr("python -m server"),
		Port:    intPtr(9000),
		Version: strPtr("3.12"),
	})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if settings.Reason != "requirements.txt" || settings.Port != 9000 || settings.HealthPath != "/ready" {
		t.Fatalf("unexpected settings: %+v", settings)
	}
	df, err := Dockerfile(settings)
	if err != nil {
		t.Fatalf("Dockerfile error: %v", err)
	}
	if !strings.Contains(df, "FROM python:3.12-slim-bookworm") {
		t.Fatalf("expected python 3.12 base image, got:\n%s", df)
	}
	if !strings.Contains(df, `CMD ["/bin/sh","-c","python -m server"]`) && !strings.Contains(df, `CMD ["/bin/sh", "-c", "python -m server"]`) {
		t.Fatalf("expected CMD in dockerfile, got:\n%s", df)
	}
	if !strings.Contains(df, "USER 1000:1000") {
		t.Fatalf("expected non-root USER in dockerfile, got:\n%s", df)
	}
}

func TestPlanDockerfilePriorityAndOverride(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, src, "Dockerfile", "FROM scratch\n")
	writeTestFile(t, src, "Containerfile", "FROM scratch\n")
	writeTestFile(t, src, "package.json", `{"scripts":{"start":"node server.js"}}`)
	writeTestFile(t, src, "package-lock.json", `{}`)

	s1, err := Plan(src, Options{})
	if err != nil {
		t.Fatal(err)
	}
	if s1.Runtime != "docker" || s1.Reason != "Dockerfile" {
		t.Fatalf("expected (docker, Dockerfile), got (%s, %s)", s1.Runtime, s1.Reason)
	}

	s2, err := Plan(src, Options{Runtime: strPtr("node")})
	if err != nil {
		t.Fatal(err)
	}
	if s2.Runtime != "node" || s2.Start == nil || *s2.Start != "npm start" {
		t.Fatalf("expected (node, npm start), got %+v", s2)
	}

	srcContainerfile := t.TempDir()
	writeTestFile(t, srcContainerfile, "Containerfile", "FROM scratch\n")
	s3, err := Plan(srcContainerfile, Options{})
	if err != nil {
		t.Fatal(err)
	}
	if s3.Runtime != "docker" || s3.Reason != "Containerfile" {
		t.Fatalf("expected (docker, Containerfile), got (%s, %s)", s3.Runtime, s3.Reason)
	}
}

func TestPlanAmbiguousAndValidationBoundaries(t *testing.T) {
	ambig := t.TempDir()
	writeTestFile(t, ambig, "package.json", `{}`)
	writeTestFile(t, ambig, "requirements.txt", "")
	if _, err := Plan(ambig, Options{}); err == nil || !strings.Contains(err.Error(), "node, python") {
		t.Fatalf("expected ambiguous runtime error, got %v", err)
	}

	bad := t.TempDir()
	writeTestFile(t, bad, "Dockerfile", "FROM scratch\n")

	cases := []struct {
		toml string
		opts Options
		want string
	}{
		{"health_path = \"/bad path\"\n", Options{}, "Health path"},
		{"health_path = \"no-slash\"\n", Options{}, "Health path"},
		{"typo = true\n", Options{}, "Unknown configuration"},
		{"port = 80\n", Options{}, "Container port"},
		{"port = 70000\n", Options{}, "Container port"},
		{"cpu_cores = 0.05\n", Options{}, "CPU limit"},
		{"memory_mib = 8\n", Options{}, "Memory limit"},
		{"", Options{Runtime: strPtr("image"), Image: strPtr("--privileged")}, "valid container image"},
		{"", Options{Runtime: strPtr("image"), Image: strPtr("nginx:alpine"), Install: strPtr("apt update")}, "cannot define install"},
		{"", Options{Start: strPtr("echo hi")}, "Docker startup"},
	}
	for _, tc := range cases {
		if tc.toml != "" {
			writeTestFile(t, bad, "deployee.toml", tc.toml)
		} else {
			_ = os.Remove(filepath.Join(bad, "deployee.toml"))
		}
		_, err := Plan(bad, tc.opts)
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Fatalf("case (%q, %+v): expected error containing %q, got %v", tc.toml, tc.opts, tc.want, err)
		}
	}
}

func TestSnapshotReadsCommittedDirectoryOnlyAndRejectsTraversal(t *testing.T) {
	repo := t.TempDir()
	exec := OSExecutor{}
	if _, err := exec.Run(repo, 15*time.Second, "", "git", "init", "-q"); err != nil {
		t.Skipf("git not available: %v", err)
	}
	writeTestFile(t, repo, "api/app.py", "committed content")
	writeTestFile(t, repo, "other.txt", "outside")
	if _, err := exec.Run(repo, 15*time.Second, "", "git", "add", "--all"); err != nil {
		t.Fatal(err)
	}
	if _, err := exec.Run(repo, 15*time.Second, "", "git", "-c", "user.email=test@example.test", "-c", "user.name=Test", "commit", "-qm", "saved"); err != nil {
		t.Fatal(err)
	}
	// Dirty & untracked changes must NOT appear in snapshot
	writeTestFile(t, repo, "api/app.py", "dirty change")
	writeTestFile(t, repo, "api/.env", "untracked secret")

	rev, source, cleanup, err := Snapshot(exec, repo, "HEAD", "api")
	if err != nil {
		t.Fatalf("Snapshot error: %v", err)
	}
	defer cleanup()

	if !regexp.MustCompile(`^[0-9a-f]{40,64}$`).MatchString(rev) {
		t.Fatalf("unexpected revision: %q", rev)
	}
	entries, err := os.ReadDir(source)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 || entries[0].Name() != "app.py" {
		t.Fatalf("expected only app.py in snapshot, got %v", entries)
	}
	raw, _ := os.ReadFile(filepath.Join(source, "app.py"))
	if string(raw) != "committed content" {
		t.Fatalf("expected committed content, got %q", string(raw))
	}

	for _, unsafeDir := range []string{"../outside", "/etc", `a\b`, "C:drive"} {
		if _, _, _, err := Snapshot(exec, repo, "HEAD", unsafeDir); err == nil {
			t.Fatalf("expected error for unsafe directory %q", unsafeDir)
		}
	}
}

func startHealthTestServer(t *testing.T) (int, *httptest.Server) {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/ready" {
			w.WriteHeader(http.StatusOK)
			return
		}
		http.Redirect(w, r, "/ready", http.StatusFound)
	}))
	t.Cleanup(srv.Close)
	_, portStr, _ := net.SplitHostPort(strings.TrimPrefix(srv.URL, "http://"))
	port, _ := strconv.Atoi(portStr)
	return port, srv
}

func TestDeployPromotesAfterHealthAndRollsBack(t *testing.T) {
	dir := t.TempDir()
	writeTestFile(t, dir, "Containerfile", "FROM scratch\n")
	port, _ := startHealthTestServer(t)

	old := &Release{Revision: "old", Container: "old", HealthPath: "/ready", HostPort: port}
	stateFile := filepath.Join(dir, "releases.json")
	if err := Promote(stateFile, old, nil); err != nil {
		t.Fatal(err)
	}

	exec := &mockExec{
		handler: func(c recordedCall) (string, error) {
			if c.name == "docker" && len(c.args) >= 2 {
				switch c.args[0] {
				case "info":
					return "4 1073741824 true true true", nil
				case "build":
					return "", nil
				case "run":
					return "new-container\n", nil
				case "port":
					return fmt.Sprintf("127.0.0.1:%d\n", port), nil
				case "update":
					return "", nil
				}
			}
			return "", nil
		},
	}

	settings := Settings{
		Runtime:    "docker",
		Port:       8080,
		HealthPath: "/ready",
		CPUCores:   0.5,
		MemoryMiB:  128,
	}
	release, err := Deploy(exec, stateFile, dir, strings.Repeat("b", 40), settings, Options{HealthTimeout: 2})
	if err != nil {
		t.Fatalf("Deploy error: %v", err)
	}

	st, err := ReadState(stateFile)
	if err != nil {
		t.Fatal(err)
	}
	if st.Active == nil || st.Active.Container != release.Container {
		t.Fatalf("expected active release %s, got %+v", release.Container, st.Active)
	}
	if st.Previous == nil || st.Previous.Container != "old" {
		t.Fatalf("expected previous release old, got %+v", st.Previous)
	}

	// Verify cgroup & security flags in docker run call
	var runCall recordedCall
	for _, c := range exec.calls {
		if len(c.args) > 0 && c.args[0] == "run" {
			runCall = c
			break
		}
	}
	for _, want := range []string{"--cap-drop", "ALL", "--security-opt", "no-new-privileges", "--memory", "128m", "--memory-swap", "128m", "--cpus", "0.5", "--pids-limit", "128", "127.0.0.1::8080"} {
		if !slices.Contains(runCall.args, want) {
			t.Fatalf("expected %q in docker run args: %v", want, runCall.args)
		}
	}

	// Rollback
	rolled, err := Rollback(stateFile, 2)
	if err != nil {
		t.Fatalf("Rollback error: %v", err)
	}
	if rolled.Container != "old" {
		t.Fatalf("expected rollback to old, got %+v", rolled)
	}
	stAfter, _ := ReadState(stateFile)
	if stAfter.Active == nil || stAfter.Active.Container != "old" {
		t.Fatalf("expected active old after rollback, got %+v", stAfter.Active)
	}
}

func TestDeployHealthRedirectFailsAndCleansUp(t *testing.T) {
	dir := t.TempDir()
	writeTestFile(t, dir, "Containerfile", "FROM scratch\n")
	port, _ := startHealthTestServer(t)

	old := &Release{Revision: "old", Container: "old", HealthPath: "/ready", HostPort: port}
	stateFile := filepath.Join(dir, "releases.json")
	_ = Promote(stateFile, old, nil)

	exec := &mockExec{
		handler: func(c recordedCall) (string, error) {
			switch c.args[0] {
			case "info":
				return "4 1073741824 true true true", nil
			case "run":
				return "cand-id\n", nil
			case "port":
				return fmt.Sprintf("127.0.0.1:%d\n", port), nil
			case "inspect":
				return `{"Status":"running","OOMKilled":false,"ExitCode":0}`, nil
			default:
				return "", nil
			}
		},
	}

	_, err := Deploy(exec, stateFile, dir, strings.Repeat("b", 40), Settings{
		Runtime:    "docker",
		Port:       8080,
		HealthPath: "/redirect",
		CPUCores:   0.5,
		MemoryMiB:  128,
	}, Options{HealthTimeout: 1})
	if err == nil || !strings.Contains(err.Error(), "Health check failed") {
		t.Fatalf("expected Health check failed error, got %v", err)
	}

	st, _ := ReadState(stateFile)
	if st.Active == nil || st.Active.Container != "old" {
		t.Fatalf("expected active release preserved as old, got %+v", st.Active)
	}

	var sawRmContainer, sawRmImage bool
	for _, c := range exec.calls {
		if len(c.args) >= 2 && c.args[0] == "rm" && c.args[1] == "-f" {
			sawRmContainer = true
		}
		if len(c.args) >= 2 && c.args[0] == "image" && c.args[1] == "rm" {
			sawRmImage = true
		}
	}
	if !sawRmContainer || !sawRmImage {
		t.Fatalf("expected cleanup of container (%v) and image (%v)", sawRmContainer, sawRmImage)
	}
}

func TestDeployEarlyExitAndOOMReportedAndImagePinning(t *testing.T) {
	dir := t.TempDir()
	writeTestFile(t, dir, "Containerfile", "FROM scratch\n")
	port, _ := startHealthTestServer(t)

	old := &Release{Revision: "old", Container: "old", HealthPath: "/ready", HostPort: port}
	stateFile := filepath.Join(dir, "releases.json")
	_ = Promote(stateFile, old, nil)

	// Early exit code 7
	execExit := &mockExec{
		handler: func(c recordedCall) (string, error) {
			switch c.args[0] {
			case "info":
				return "4 1073741824 true true true", nil
			case "port":
				return "", newRunnerError("docker port failed")
			case "inspect":
				return `{"Status":"exited","ExitCode":7}`, nil
			default:
				return "", nil
			}
		},
	}
	_, err := Deploy(execExit, stateFile, dir, strings.Repeat("b", 40), Settings{
		Runtime: "docker", Port: 8080, HealthPath: "/ready", CPUCores: 0.5, MemoryMiB: 128,
	}, Options{HealthTimeout: 1})
	if err == nil || !strings.Contains(err.Error(), "exited during startup with code 7") {
		t.Fatalf("expected exit code 7 error, got %v", err)
	}

	// OOMKilled
	execOOM := &mockExec{
		handler: func(c recordedCall) (string, error) {
			switch c.args[0] {
			case "info":
				return "4 1073741824 true true true", nil
			case "port":
				return "", newRunnerError("docker port failed")
			case "inspect":
				return `{"OOMKilled":true,"Status":"exited","ExitCode":137}`, nil
			default:
				return "", nil
			}
		},
	}
	_, err = Deploy(execOOM, stateFile, dir, strings.Repeat("b", 40), Settings{
		Runtime: "docker", Port: 8080, HealthPath: "/ready", CPUCores: 0.5, MemoryMiB: 128,
	}, Options{HealthTimeout: 1})
	if err == nil || !strings.Contains(err.Error(), "exceeded its memory limit") {
		t.Fatalf("expected OOM error, got %v", err)
	}

	// Image runtime digest pinning
	execImg := &mockExec{
		handler: func(c recordedCall) (string, error) {
			switch c.args[0] {
			case "info":
				return "4 1073741824 true true true", nil
			case "image":
				return `["nginx@sha256:abcdef0123456789"] sha256:1111`, nil
			case "port":
				return fmt.Sprintf("127.0.0.1:%d\n", port), nil
			default:
				return "", nil
			}
		},
	}
	rel, err := Deploy(execImg, stateFile, dir, strings.Repeat("a", 40), Settings{
		Runtime:    "image",
		Image:      strPtr("nginxinc/nginx-unprivileged:alpine"),
		Port:       8080,
		HealthPath: "/ready",
		CPUCores:   0.5,
		MemoryMiB:  96,
	}, Options{HealthTimeout: 2})
	if err != nil {
		t.Fatalf("image deploy error: %v", err)
	}
	if rel.ImageDigest != "sha256:abcdef0123456789" {
		t.Fatalf("expected pinned image_digest, got %q", rel.ImageDigest)
	}
	for _, c := range execImg.calls {
		if c.args[0] == "run" && slices.Contains(c.args, "--user") {
			t.Fatalf("prebuilt image run should not force --user 1000:1000: %v", c.args)
		}
	}
}

func TestLockedStateAndCapacityLimits(t *testing.T) {
	dir := t.TempDir()
	_, unlock, err := LockedState(dir)
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := LockedState(dir); err == nil || !strings.Contains(err.Error(), "Another operation") {
		t.Fatalf("expected lock conflict, got %v", err)
	}
	unlock()

	if _, unlock2, err := LockedState(dir); err != nil {
		t.Fatalf("expected lock to be released: %v", err)
	} else {
		unlock2()
	}

	// HostResources validation
	badHost := &mockExec{
		handler: func(recordedCall) (string, error) {
			return "4 1073741824 false true true", nil
		},
	}
	if _, err := HostResources(badHost); err == nil || !strings.Contains(err.Error(), "CPU quotas and memory limits") {
		t.Fatalf("expected cgroup requirement error, got %v", err)
	}

	// Overcommit check before build
	capExec := &mockExec{
		handler: func(c recordedCall) (string, error) {
			if c.args[0] == "info" {
				return fmt.Sprintf("2 %d true true true", 128*MiB), nil
			}
			t.Fatalf("unexpected docker call %v after capacity failure", c.args)
			return "", nil
		},
	}
	stateFile := filepath.Join(dir, "releases.json")
	if _, err := Deploy(capExec, stateFile, dir, strings.Repeat("c", 40), Settings{
		Runtime: "docker", Port: 8080, HealthPath: "/", CPUCores: 3, MemoryMiB: 128,
	}, Options{}); err == nil || !strings.Contains(err.Error(), "2 CPU cores") {
		t.Fatalf("expected CPU overcommit error, got %v", err)
	}
	if _, err := Deploy(capExec, stateFile, dir, strings.Repeat("c", 40), Settings{
		Runtime: "docker", Port: 8080, HealthPath: "/", CPUCores: 2, MemoryMiB: 256,
	}, Options{}); err == nil || !strings.Contains(err.Error(), "128 MiB") {
		t.Fatalf("expected RAM overcommit error, got %v", err)
	}
}

func TestTOMLParserEdgeCases(t *testing.T) {
	parsed, err := ParseFlatTOML(`
# Comment
runtime = "node"
port = 8080 # inline comment
cpu_cores = 0.5
start = 'npm run "prod"'
`)
	if err != nil {
		t.Fatalf("unexpected TOML error: %v", err)
	}
	if parsed["runtime"] != "node" || parsed["port"] != int64(8080) || parsed["cpu_cores"] != 0.5 || parsed["start"] != `npm run "prod"` {
		t.Fatalf("unexpected TOML result: %+v", parsed)
	}
	if _, err := ParseFlatTOML("[section]\na = 1\n"); err == nil {
		t.Fatalf("expected error on table header")
	}
	if _, err := ParseFlatTOML("a = 1\na = 2\n"); err == nil {
		t.Fatalf("expected error on duplicate key")
	}
}
