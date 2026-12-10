package mobileapi

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"deployee.local/runner/internal/runner"
)

var (
	RevRe    = regexp.MustCompile(`^[a-f0-9]{40}$|^[a-f0-9]{64}$`)
	EnvKeyRe = regexp.MustCompile(`^[A-Za-z_][A-Za-z_0-9]*$`)
)

var allowedFields = []string{
	"revision", "directory", "runtime", "version", "install", "build", "start",
	"health-path", "port", "cpu-cores", "memory-mib", "image",
}

const maxLogLines = 100

type projectMeta struct {
	RepoName  string            `json:"repo_name"`
	Branch    string            `json:"branch,omitempty"`
	Revisions map[string]string `json:"revisions"`
}

type ContainerStats struct {
	CPUPercent  string `json:"cpu_percent"`
	MemoryUsage string `json:"memory_usage"`
}

// MobileRunner manages a single project's repository, preview planning, deployments, and logs.
type MobileRunner struct {
	Repo        string
	State       string
	EnvFile     string
	ProjectName string
	RunnerBin   string
	Exec        runner.Executor

	mu          sync.Mutex
	job         *string
	lines       []string
	revisionMap map[string]string
}

func NewMobileRunner(repo, state, envFile, projectName string) *MobileRunner {
	if projectName == "" {
		projectName = filepath.Base(repo)
	}
	mr := &MobileRunner{
		Repo:        repo,
		State:       state,
		EnvFile:     envFile,
		ProjectName: projectName,
		Exec:        runner.OSExecutor{},
		revisionMap: make(map[string]string),
	}
	mr.loadMeta()
	return mr
}

func (mr *MobileRunner) metaPath() string {
	return filepath.Join(mr.State, "project.json")
}

func (mr *MobileRunner) loadMeta() {
	raw, err := os.ReadFile(mr.metaPath())
	if err != nil {
		return
	}
	var meta projectMeta
	if err := json.Unmarshal(raw, &meta); err != nil {
		return
	}
	if meta.RepoName != "" {
		mr.ProjectName = meta.RepoName
	}
	if meta.Revisions != nil {
		mr.revisionMap = meta.Revisions
	}
}

func (mr *MobileRunner) saveMeta(repoName, branch, githubRev, localRev string) error {
	if err := os.MkdirAll(mr.State, 0o700); err != nil {
		return err
	}
	mr.mu.Lock()
	if repoName != "" {
		mr.ProjectName = repoName
	}
	if githubRev != "" && localRev != "" {
		mr.revisionMap[githubRev] = localRev
	}
	payload := projectMeta{
		RepoName:  mr.ProjectName,
		Branch:    branch,
		Revisions: make(map[string]string, len(mr.revisionMap)),
	}
	for k, v := range mr.revisionMap {
		payload.Revisions[k] = v
	}
	mr.mu.Unlock()

	data, err := json.MarshalIndent(payload, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(mr.metaPath(), data, 0o600)
}

func (mr *MobileRunner) resolveRevision(rev string) string {
	if rev == "" {
		return ""
	}
	mr.mu.Lock()
	defer mr.mu.Unlock()
	if mapped, ok := mr.revisionMap[rev]; ok {
		return mapped
	}
	return rev
}

func (mr *MobileRunner) appendLine(line string) {
	mr.mu.Lock()
	defer mr.mu.Unlock()
	mr.lines = append(mr.lines, RedactSecrets(line))
	if len(mr.lines) > maxLogLines {
		mr.lines = mr.lines[len(mr.lines)-maxLogLines:]
	}
}

// Args builds validated CLI arguments for deployee-runner.
func (mr *MobileRunner) Args(action string, data map[string]any) ([]string, error) {
	args := []string{"--state", mr.State, action}
	if action != "rollback" {
		rt, _ := data["runtime"].(string)
		_, repoErr := os.Stat(mr.Repo)
		if !(rt == "image" && os.IsNotExist(repoErr)) {
			args = append(args, mr.Repo)
		}
		for _, field := range allowedFields {
			rawVal, exists := data[field]
			if !exists || rawVal == nil {
				continue
			}
			val, ok := rawVal.(string)
			if !ok || len(val) > 4096 || strings.ContainsRune(val, '\x00') {
				return nil, fmt.Errorf("Invalid %s.", field)
			}
			if field == "revision" && val != "" {
				val = mr.resolveRevision(val)
			}
			if val != "" {
				args = append(args, fmt.Sprintf("--%s=%s", field, val))
			}
		}
	}
	return args, nil
}

func (mr *MobileRunner) optionsFromData(data map[string]any) (runner.Options, string, string, error) {
	var opts runner.Options
	revision := "HEAD"
	directory := "."

	for _, field := range allowedFields {
		rawVal, exists := data[field]
		if !exists || rawVal == nil {
			continue
		}
		val, ok := rawVal.(string)
		if !ok || len(val) > 4096 || strings.ContainsRune(val, '\x00') {
			return opts, "", "", fmt.Errorf("Invalid %s.", field)
		}
		if val == "" {
			continue
		}
		switch field {
		case "revision":
			revision = mr.resolveRevision(val)
		case "directory":
			directory = val
		case "runtime":
			v := val
			opts.Runtime = &v
		case "version":
			v := val
			opts.Version = &v
		case "install":
			v := val
			opts.Install = &v
		case "build":
			v := val
			opts.Build = &v
		case "start":
			v := val
			opts.Start = &v
		case "health-path":
			v := val
			opts.HealthPath = &v
		case "image":
			v := val
			opts.Image = &v
		case "port":
			p, err := strconv.Atoi(val)
			if err != nil {
				return opts, "", "", fmt.Errorf("Invalid port.")
			}
			opts.Port = &p
		case "cpu-cores":
			c, err := strconv.ParseFloat(val, 64)
			if err != nil {
				return opts, "", "", fmt.Errorf("Invalid cpu-cores.")
			}
			opts.CPUCores = &c
		case "memory-mib":
			m, err := strconv.Atoi(val)
			if err != nil {
				return opts, "", "", fmt.Errorf("Invalid memory-mib.")
			}
			opts.MemoryMiB = &m
		}
	}
	return opts, revision, directory, nil
}

// Preview plans a deployment and resolves the exact commit SHA.
func (mr *MobileRunner) Preview(data map[string]any) (runner.PlanOutput, error) {
	requestedRev, _ := data["revision"].(string)
	if mr.RunnerBin != "" {
		args, err := mr.Args("plan", data)
		if err != nil {
			return runner.PlanOutput{}, err
		}
		ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
		defer cancel()
		cmd := exec.CommandContext(ctx, mr.RunnerBin, args...)
		var stdout, stderr bytes.Buffer
		cmd.Stdout = &stdout
		cmd.Stderr = &stderr
		if err := cmd.Run(); err != nil {
			msg := strings.TrimSpace(stderr.String())
			if len(msg) > 3000 {
				msg = msg[len(msg)-3000:]
			}
			if msg == "" {
				msg = "Could not plan this deployment."
			}
			return runner.PlanOutput{}, fmt.Errorf("%s", msg)
		}
		var out runner.PlanOutput
		if err := json.Unmarshal(stdout.Bytes(), &out); err != nil {
			return runner.PlanOutput{}, err
		}
		mr.mu.Lock()
		_, mapped := mr.revisionMap[requestedRev]
		mr.mu.Unlock()
		if requestedRev != "" && RevRe.MatchString(requestedRev) && mapped {
			out.Revision = requestedRev
		}
		return out, nil
	}

	opts, revision, directory, err := mr.optionsFromData(data)
	if err != nil {
		return runner.PlanOutput{}, err
	}
	var out runner.PlanOutput
	_, repoErr := os.Stat(mr.Repo)
	if opts.Runtime != nil && *opts.Runtime == "image" && os.IsNotExist(repoErr) {
		emptyDir, err := os.MkdirTemp("", "deployee-img-")
		if err != nil {
			return runner.PlanOutput{}, err
		}
		defer os.RemoveAll(emptyDir)
		settings, err := runner.Plan(emptyDir, opts)
		if err != nil {
			return runner.PlanOutput{}, err
		}
		out = runner.PlanOutput{Revision: strings.Repeat("0", 40), Settings: settings}
	} else {
		if os.IsNotExist(repoErr) {
			return runner.PlanOutput{}, fmt.Errorf("Select a repository directory.")
		}
		resolvedRev, sourceDir, cleanup, err := runner.Snapshot(mr.Exec, mr.Repo, revision, directory)
		if err != nil {
			return runner.PlanOutput{}, err
		}
		defer cleanup()
		settings, err := runner.Plan(sourceDir, opts)
		if err != nil {
			return runner.PlanOutput{}, err
		}
		out = runner.PlanOutput{Revision: resolvedRev, Settings: settings}
	}
	mr.mu.Lock()
	_, mapped := mr.revisionMap[requestedRev]
	mr.mu.Unlock()
	if requestedRev != "" && RevRe.MatchString(requestedRev) && mapped {
		out.Revision = requestedRev
	}
	return out, nil
}

// Status returns the current release state, job status, redacted logs, and best-effort container stats.
func (mr *MobileRunner) Status() (map[string]any, error) {
	releases, err := runner.ReadState(filepath.Join(mr.State, "releases.json"))
	if err != nil {
		return nil, err
	}
	var stats *ContainerStats
	if releases.Active != nil && releases.Active.Container != "" {
		out, err := mr.Exec.Run("", 3*time.Second, "",
			"docker", "stats", "--no-stream", "--format", "{{.CPUPerc}}|{{.MemUsage}}", releases.Active.Container,
		)
		if err == nil {
			if idx := strings.IndexByte(out, '|'); idx >= 0 {
				stats = &ContainerStats{
					CPUPercent:  strings.TrimSpace(out[:idx]),
					MemoryUsage: strings.TrimSpace(out[idx+1:]),
				}
			}
		}
	}

	mr.mu.Lock()
	joined := strings.Join(mr.lines, "")
	if len(joined) > 24000 {
		joined = joined[len(joined)-24000:]
	}
	var jobVal any
	if mr.job != nil {
		jobVal = *mr.job
	}
	project := mr.ProjectName
	mr.mu.Unlock()

	payload := map[string]any{
		"project":  project,
		"active":   releases.Active,
		"previous": releases.Previous,
		"job":      jobVal,
		"output":   RedactSecrets(joined),
	}
	if stats != nil {
		payload["container_stats"] = stats
	}
	return payload, nil
}

// Logs fetches the last 100 lines of active container logs with secrets redacted.
func (mr *MobileRunner) Logs() (string, error) {
	releases, err := runner.ReadState(filepath.Join(mr.State, "releases.json"))
	if err != nil {
		return "", err
	}
	if releases.Active == nil {
		return "", nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "docker", "logs", "--tail", "100", "--", releases.Active.Container)
	out, err := cmd.CombinedOutput()
	if err != nil && len(out) == 0 {
		return "", err
	}
	s := string(out)
	if len(s) > 24000 {
		s = s[len(s)-24000:]
	}
	return RedactSecrets(s), nil
}

// StopActive removes the active container and clears active release while preserving previous.
func (mr *MobileRunner) StopActive() (map[string]any, error) {
	stateFile, unlock, err := runner.LockedState(mr.State)
	if err != nil {
		return nil, err
	}
	defer unlock()
	releases, err := runner.ReadState(stateFile)
	if err != nil {
		return nil, err
	}
	if releases.Active != nil {
		_, _ = mr.Exec.Run("", 60*time.Second, "", "docker", "rm", "-f", releases.Active.Container)
		if err := runner.Promote(stateFile, nil, releases.Previous); err != nil {
			return nil, err
		}
	}
	return map[string]any{"stopped": true}, nil
}

// Start validates deployment/rollback inputs and runs the operation asynchronously.
func (mr *MobileRunner) Start(action string, data map[string]any) error {
	if action == "deploy" {
		rev, _ := data["revision"].(string)
		if !RevRe.MatchString(rev) {
			return fmt.Errorf("Preview the deployment before starting it.")
		}
	}
	args, err := mr.Args(action, data)
	if err != nil {
		return err
	}
	envMap := make(map[string]string)
	if rawEnv, exists := data["env"]; exists && rawEnv != nil {
		m, ok := rawEnv.(map[string]any)
		if !ok || len(m) > 100 {
			return fmt.Errorf("Provide at most 100 environment variables.")
		}
		for k, v := range m {
			valStr, isStr := v.(string)
			if !EnvKeyRe.MatchString(k) || k == "PORT" || !isStr || strings.ContainsAny(valStr, "\n\r\x00") {
				return fmt.Errorf("Use valid environment names and one-line values. PORT is assigned by the runner.")
			}
			envMap[k] = valStr
		}
	}

	mr.mu.Lock()
	if mr.job != nil && *mr.job == "running" {
		mr.mu.Unlock()
		return fmt.Errorf("A deployment operation is already running.")
	}
	running := "running"
	mr.job = &running
	mr.lines = nil
	mr.mu.Unlock()

	go mr.runJob(action, args, data, envMap)
	return nil
}

func (mr *MobileRunner) resolveRunnerBin() string {
	if mr.RunnerBin != "" {
		return mr.RunnerBin
	}
	exe, err := os.Executable()
	if err == nil {
		dir := filepath.Dir(exe)
		for _, name := range []string{"deployee-runner-bin", "deployee-runner-bin.exe", "deployee-runner", "deployee-runner.exe"} {
			candidate := filepath.Join(dir, name)
			if info, statErr := os.Stat(candidate); statErr == nil && !info.IsDir() {
				return candidate
			}
		}
	}
	return ""
}

func (mr *MobileRunner) runJob(action string, args []string, data map[string]any, envMap map[string]string) {
	success := false
	defer func() {
		status := "failed"
		if success {
			status = "succeeded"
		}
		mr.mu.Lock()
		mr.job = &status
		mr.mu.Unlock()
	}()

	tmpDir, err := os.MkdirTemp("", "deployee-env-")
	if err != nil {
		mr.appendLine(fmt.Sprintf("Runner could not start the operation: %v.\n", err))
		return
	}
	defer os.RemoveAll(tmpDir)

	envFile := mr.EnvFile
	if len(envMap) > 0 {
		runtimeEnv := filepath.Join(tmpDir, "runtime.env")
		var base string
		if mr.EnvFile != "" {
			if raw, readErr := os.ReadFile(mr.EnvFile); readErr == nil {
				base = string(raw)
			}
		}
		var b strings.Builder
		if trimmed := strings.TrimRight(base, "\n"); trimmed != "" {
			b.WriteString(trimmed)
			b.WriteByte('\n')
		}
		for k, v := range envMap {
			b.WriteString(k)
			b.WriteByte('=')
			b.WriteString(v)
			b.WriteByte('\n')
		}
		if err := os.WriteFile(runtimeEnv, []byte(b.String()), 0o600); err != nil {
			mr.appendLine(fmt.Sprintf("Runner could not start the operation: %v.\n", err))
			return
		}
		envFile = runtimeEnv
	}

	runnerBin := mr.resolveRunnerBin()
	if runnerBin != "" {
		if envFile != "" && action == "deploy" {
			args = append(args, "--env-file", envFile)
		}
		cmd := exec.Command(runnerBin, args...)
		pr, pw, pipeErr := os.Pipe()
		if pipeErr != nil {
			mr.appendLine(fmt.Sprintf("Runner could not start the operation: %v.\n", pipeErr))
			return
		}
		cmd.Stdout = pw
		cmd.Stderr = pw
		if err := cmd.Start(); err != nil {
			_ = pr.Close()
			_ = pw.Close()
			mr.appendLine(fmt.Sprintf("Runner could not start the operation: %v.\n", err))
			return
		}
		_ = pw.Close()
		scanner := bufio.NewScanner(pr)
		scanner.Buffer(make([]byte, 4096), 64*1024)
		for scanner.Scan() {
			mr.appendLine(scanner.Text() + "\n")
		}
		_ = pr.Close()
		if err := cmd.Wait(); err == nil {
			success = true
		}
		return
	}

	// In-process fallback when sibling deployee-runner binary is not present (e.g. unit tests)
	stateFile, unlock, lockErr := runner.LockedState(mr.State)
	if lockErr != nil {
		mr.appendLine(fmt.Sprintf("DePloyee: %v\n", lockErr))
		return
	}
	defer unlock()

	if action == "rollback" {
		rel, rbErr := runner.Rollback(stateFile, 30)
		if rbErr != nil {
			mr.appendLine(fmt.Sprintf("DePloyee: %v\n", rbErr))
			return
		}
		out, _ := json.MarshalIndent(rel, "", "  ")
		mr.appendLine(string(out) + "\n")
		success = true
		return
	}

	opts, revision, directory, optErr := mr.optionsFromData(data)
	if optErr != nil {
		mr.appendLine(fmt.Sprintf("DePloyee: %v\n", optErr))
		return
	}
	opts.EnvFile = envFile
	opts.HealthTimeout = 30

	var rel runner.Release
	_, repoErr := os.Stat(mr.Repo)
	if opts.Runtime != nil && *opts.Runtime == "image" && os.IsNotExist(repoErr) {
		emptyDir, tmpErr := os.MkdirTemp("", "deployee-img-")
		if tmpErr != nil {
			mr.appendLine(fmt.Sprintf("DePloyee: %v\n", tmpErr))
			return
		}
		defer os.RemoveAll(emptyDir)
		settings, planErr := runner.Plan(emptyDir, opts)
		if planErr != nil {
			mr.appendLine(fmt.Sprintf("DePloyee: %v\n", planErr))
			return
		}
		rel, err = runner.Deploy(mr.Exec, stateFile, emptyDir, strings.Repeat("0", 40), settings, opts)
	} else {
		resolvedRev, sourceDir, cleanup, snapErr := runner.Snapshot(mr.Exec, mr.Repo, revision, directory)
		if snapErr != nil {
			mr.appendLine(fmt.Sprintf("DePloyee: %v\n", snapErr))
			return
		}
		defer cleanup()
		settings, planErr := runner.Plan(sourceDir, opts)
		if planErr != nil {
			mr.appendLine(fmt.Sprintf("DePloyee: %v\n", planErr))
			return
		}
		rel, err = runner.Deploy(mr.Exec, stateFile, sourceDir, resolvedRev, settings, opts)
	}
	if err != nil {
		mr.appendLine(fmt.Sprintf("DePloyee: %v\n", err))
		return
	}
	out, _ := json.MarshalIndent(rel, "", "  ")
	mr.appendLine(string(out) + "\n")
	success = true
}

// ImportZip safely extracts a zip archive into the project's git repository and commits it.
func (mr *MobileRunner) ImportZip(rawBytes []byte, githubRevision, repoName, branch string) (map[string]any, error) {
	if !RevRe.MatchString(githubRevision) {
		return nil, fmt.Errorf("Provide a valid 40- or 64-character commit revision.")
	}
	if len(rawBytes) == 0 || len(rawBytes) > MaxImportZipBytes {
		return nil, fmt.Errorf("Archive size is outside allowed limits.")
	}

	tmpDir, err := os.MkdirTemp("", "deployee-import-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(tmpDir)

	extracted := filepath.Join(tmpDir, "source")
	if err := os.MkdirAll(extracted, 0o755); err != nil {
		return nil, err
	}
	if err := SafeExtractZip(rawBytes, extracted); err != nil {
		return nil, err
	}

	if err := os.MkdirAll(filepath.Dir(mr.Repo), 0o755); err != nil {
		return nil, err
	}
	gitDir := filepath.Join(mr.Repo, ".git")
	if info, err := os.Stat(gitDir); err != nil || !info.IsDir() {
		_ = os.RemoveAll(mr.Repo)
		if err := os.MkdirAll(mr.Repo, 0o755); err != nil {
			return nil, err
		}
		if _, err := mr.Exec.Run(mr.Repo, 60*time.Second, "", "git", "init", "-q"); err != nil {
			return nil, err
		}
	} else {
		entries, err := os.ReadDir(mr.Repo)
		if err != nil {
			return nil, err
		}
		for _, entry := range entries {
			if entry.Name() == ".git" {
				continue
			}
			_ = os.RemoveAll(filepath.Join(mr.Repo, entry.Name()))
		}
	}

	if err := copyDirContents(extracted, mr.Repo); err != nil {
		return nil, err
	}
	if _, err := mr.Exec.Run(mr.Repo, 60*time.Second, "", "git", "add", "-A"); err != nil {
		return nil, err
	}
	if _, err := mr.Exec.Run(mr.Repo, 60*time.Second, "",
		"git", "-c", "user.name=DePloyee", "-c", "user.email=deployee@local",
		"commit", "--allow-empty", "-qm", "Import "+githubRevision,
	); err != nil {
		return nil, err
	}
	localCommitOut, err := mr.Exec.Run(mr.Repo, 60*time.Second, "", "git", "rev-parse", "HEAD")
	if err != nil {
		return nil, err
	}
	localCommit := strings.TrimSpace(localCommitOut)

	targetName := repoName
	if targetName == "" {
		targetName = mr.ProjectName
	}
	if err := mr.saveMeta(targetName, branch, githubRevision, localCommit); err != nil {
		return nil, err
	}
	return map[string]any{
		"project":      mr.ProjectName,
		"revision":     githubRevision,
		"local_commit": localCommit,
	}, nil
}

func copyDirContents(srcDir, dstDir string) error {
	return filepath.WalkDir(srcDir, func(p string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(srcDir, p)
		if err != nil || rel == "." {
			return err
		}
		target := filepath.Join(dstDir, rel)
		if d.IsDir() {
			return os.MkdirAll(target, 0o755)
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		in, err := os.Open(p)
		if err != nil {
			return err
		}
		defer in.Close()
		out, err := os.OpenFile(target, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, info.Mode())
		if err != nil {
			return err
		}
		_, copyErr := io.Copy(out, in)
		closeErr := out.Close()
		if copyErr != nil {
			return copyErr
		}
		return closeErr
	})
}
