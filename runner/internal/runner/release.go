package runner

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

var loopbackPortRe = regexp.MustCompile(`^127\.0\.0\.1:([0-9]+)$`)

// LockedState acquires an exclusive directory lock at <dir>/deploy.lock and returns releases.json path and unlock func.
func LockedState(dir string) (stateFile string, unlock func(), err error) {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", nil, err
	}
	lockDir := filepath.Join(dir, "deploy.lock")
	if err := os.Mkdir(lockDir, 0o755); err != nil {
		if os.IsExist(err) {
			return "", nil, newRunnerError("Another operation holds %s.", lockDir)
		}
		return "", nil, err
	}
	return filepath.Join(dir, "releases.json"), func() {
		_ = os.Remove(lockDir)
	}, nil
}

// ReadState reads releases.json, returning an empty ReleasesState if the file does not exist.
func ReadState(file string) (ReleasesState, error) {
	data, err := os.ReadFile(file)
	if err != nil {
		if os.IsNotExist(err) {
			return ReleasesState{}, nil
		}
		return ReleasesState{}, err
	}
	var state ReleasesState
	if err := json.Unmarshal(data, &state); err != nil {
		return ReleasesState{}, err
	}
	return state, nil
}

// Promote atomically writes active and previous releases to releases.json.
func Promote(file string, active, previous *Release) error {
	dir := filepath.Dir(file)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	payload, err := json.MarshalIndent(ReleasesState{Active: active, Previous: previous}, "", "  ")
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, "releases-*.tmp")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	defer func() {
		_ = os.Remove(tmpName)
	}()

	if _, err := tmp.Write(payload); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Sync(); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmpName, file)
}

// Healthy polls http://127.0.0.1:<host_port><health_path> until a 2xx response or timeout.
// Redirects (3xx) are NOT followed and do not count as healthy.
func Healthy(release Release, seconds int) error {
	if seconds <= 0 {
		seconds = 1
	}
	client := &http.Client{
		Timeout: 1 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	url := fmt.Sprintf("http://127.0.0.1:%d%s", release.HostPort, release.HealthPath)
	deadline := time.Now().Add(time.Duration(seconds) * time.Second)
	for time.Now().Before(deadline) {
		resp, err := client.Get(url)
		if err == nil {
			_ = resp.Body.Close()
			if resp.StatusCode >= 200 && resp.StatusCode < 300 {
				return nil
			}
		}
		time.Sleep(200 * time.Millisecond)
	}
	return newRunnerError("Health check failed for %s at %s.", release.Container, release.HealthPath)
}

// StartupError inspects a failed container's exit/OOM state and returns a specific RunnerError if available.
func StartupError(exec Executor, name string, fallback error) error {
	if exec == nil {
		exec = OSExecutor{}
	}
	raw, err := exec.Run("", 60*time.Second, "", "docker", "inspect", "--format", "{{json .State}}", name)
	if err != nil {
		return fallback
	}
	var state struct {
		OOMKilled bool   `json:"OOMKilled"`
		Status    string `json:"Status"`
		ExitCode  int    `json:"ExitCode"`
	}
	if err := json.Unmarshal([]byte(raw), &state); err != nil {
		return fallback
	}
	if state.OOMKilled {
		return newRunnerError("Container %s exceeded its memory limit during startup.", name)
	}
	if state.Status == "exited" || state.Status == "dead" {
		return newRunnerError("Container %s exited during startup with code %d.", name, state.ExitCode)
	}
	return fallback
}

func randomHex12() string {
	var b [6]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

// Deploy builds or pulls, launches with cgroup limits, health-checks, and atomically promotes a release.
func Deploy(exec Executor, stateFile, source, revision string, settings Settings, opts Options) (Release, error) {
	if exec == nil {
		exec = OSExecutor{}
	}
	capacity, err := HostResources(exec)
	if err != nil {
		return Release{}, err
	}
	if err := CheckHostLimits(settings, capacity); err != nil {
		return Release{}, err
	}
	currentState, err := ReadState(stateFile)
	if err != nil {
		return Release{}, err
	}
	old := currentState.Active

	revPrefix := revision
	if len(revPrefix) > 10 {
		revPrefix = revPrefix[:10]
	}
	name := fmt.Sprintf("deployee-%s-%s", revPrefix, randomHex12())
	port := strconv.Itoa(settings.Port)

	var runImage string
	var imageDigest string

	if settings.Runtime == "image" {
		if settings.Image == nil {
			return Release{}, newRunnerError("Provide a valid container image reference.")
		}
		imageRef := *settings.Image
		if _, err := exec.Run("", 600*time.Second, "", "docker", "pull", "--platform", "linux/arm64", imageRef); err != nil {
			return Release{}, err
		}
		inspectOut, err := exec.Run("", 60*time.Second, "", "docker", "image", "inspect", "--format", "{{json .RepoDigests}} {{.Id}}", imageRef)
		if err != nil {
			return Release{}, err
		}
		inspectOut = strings.TrimSpace(inspectOut)
		idx := strings.LastIndexByte(inspectOut, ' ')
		if idx <= 0 {
			return Release{}, newRunnerError("Docker reported invalid image inspect output.")
		}
		digestsJSON := inspectOut[:idx]
		imageID := inspectOut[idx+1:]
		var repoDigests []string
		if err := json.Unmarshal([]byte(digestsJSON), &repoDigests); err != nil {
			return Release{}, err
		}
		pinnedRef := imageID
		if len(repoDigests) > 0 && repoDigests[0] != "" {
			pinnedRef = repoDigests[0]
		}
		if at := strings.IndexByte(pinnedRef, '@'); at >= 0 {
			imageDigest = pinnedRef[at+1:]
		} else {
			imageDigest = imageID
		}
		runImage = pinnedRef
	} else {
		var definition, recipeInput string
		if settings.Runtime == "docker" {
			recipeName := ContainerRecipe(source)
			if recipeName == "" {
				return Release{}, newRunnerError("Docker runtime requires a Dockerfile or Containerfile.")
			}
			definition = filepath.Join(source, recipeName)
		} else {
			definition = "-"
			recipeInput, err = Dockerfile(settings)
			if err != nil {
				return Release{}, err
			}
		}
		if _, err := exec.Run("", 900*time.Second, recipeInput,
			"docker", "build",
			"--label", "io.deployee.managed=true",
			"--label", "org.opencontainers.image.revision="+revision,
			"-t", name, "-f", definition, source,
		); err != nil {
			return Release{}, err
		}
		runImage = name
	}

	memory := fmt.Sprintf("%dm", settings.MemoryMiB)
	runArgs := []string{
		"run", "-d", "--name", name,
		"--label", "io.deployee.managed=true",
		"--cap-drop", "ALL",
		"--security-opt", "no-new-privileges",
		"--memory", memory,
	}
	if capacity.SwapLimit {
		runArgs = append(runArgs, "--memory-swap", memory)
	}
	runArgs = append(runArgs,
		"--cpus", strconv.FormatFloat(settings.CPUCores, 'g', -1, 64),
		"--pids-limit", "128",
		"--log-opt", "max-size=10m",
		"--log-opt", "max-file=3",
		"-p", "127.0.0.1::"+port,
	)
	if opts.EnvFile != "" {
		runArgs = append(runArgs, "--env-file", opts.EnvFile)
	}
	runArgs = append(runArgs, "-e", "PORT="+port)
	if settings.Runtime != "image" {
		runArgs = append(runArgs, "--user", "1000:1000")
	}
	runArgs = append(runArgs, runImage)
	if settings.Runtime == "image" && settings.Start != nil && *settings.Start != "" {
		runArgs = append(runArgs, "/bin/sh", "-c", *settings.Start)
	}

	cleanupCandidate := func() {
		if _, rmErr := exec.Run("", 60*time.Second, "", "docker", "rm", "-f", name); rmErr != nil {
			fmt.Fprintf(os.Stderr, "Cleanup of %s failed: %v\n", name, rmErr)
			return
		}
		if settings.Runtime != "image" {
			if _, imgErr := exec.Run("", 60*time.Second, "", "docker", "image", "rm", name); imgErr != nil {
				fmt.Fprintf(os.Stderr, "Cleanup of image %s failed: %v\n", name, imgErr)
			}
		}
	}

	if _, err := exec.Run("", 180*time.Second, "", "docker", runArgs...); err != nil {
		cleanupCandidate()
		return Release{}, err
	}

	address, err := exec.Run("", 60*time.Second, "", "docker", "port", name, port+"/tcp")
	if err != nil {
		finalErr := StartupError(exec, name, err)
		cleanupCandidate()
		return Release{}, finalErr
	}
	match := loopbackPortRe.FindStringSubmatch(strings.TrimSpace(address))
	if match == nil {
		finalErr := StartupError(exec, name, newRunnerError("Docker did not report an IPv4 loopback endpoint."))
		cleanupCandidate()
		return Release{}, finalErr
	}
	hostPort, _ := strconv.Atoi(match[1])

	release := Release{
		Revision:   revision,
		Container:  name,
		HostPort:   hostPort,
		HealthPath: settings.HealthPath,
		CPUCores:   settings.CPUCores,
		MemoryMiB:  settings.MemoryMiB,
	}
	if imageDigest != "" && settings.Image != nil {
		release.Image = *settings.Image
		release.ImageDigest = imageDigest
	}

	healthTimeout := opts.HealthTimeout
	if healthTimeout <= 0 {
		healthTimeout = 30
	}
	if err := Healthy(release, healthTimeout); err != nil {
		finalErr := StartupError(exec, name, err)
		cleanupCandidate()
		return Release{}, finalErr
	}

	if _, err := exec.Run("", 60*time.Second, "", "docker", "update", "--restart", "unless-stopped", name); err != nil {
		cleanupCandidate()
		return Release{}, err
	}

	if err := Promote(stateFile, &release, old); err != nil {
		cleanupCandidate()
		return Release{}, err
	}
	return release, nil
}

// Rollback health-checks the previous release and atomically promotes it back to active.
func Rollback(stateFile string, seconds int) (Release, error) {
	releases, err := ReadState(stateFile)
	if err != nil {
		return Release{}, err
	}
	if releases.Previous == nil {
		return Release{}, newRunnerError("There is no previous release.")
	}
	if err := Healthy(*releases.Previous, seconds); err != nil {
		return Release{}, err
	}
	if err := Promote(stateFile, releases.Previous, releases.Active); err != nil {
		return Release{}, err
	}
	return *releases.Previous, nil
}
