package mobileapi

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"

	"deployee.local/runner/internal/runner"
)

var ProjectRe = regexp.MustCompile(`^[a-z0-9][a-z0-9._-]{0,63}$`)

// ProjectManager manages isolated per-project MobileRunner instances.
type ProjectManager struct {
	ProjectsDir  string
	StateDir     string
	EnvFile      string
	WorkloadPort int
	RunnerBin    string
	Exec         runner.Executor

	mu            sync.Mutex
	runners       map[string]*MobileRunner
	activeProject string
}

func NewProjectManager(projectsDir, stateDir, envFile string, workloadPort int) *ProjectManager {
	pm := &ProjectManager{
		ProjectsDir:   projectsDir,
		StateDir:      stateDir,
		EnvFile:       envFile,
		WorkloadPort:  workloadPort,
		runners:       make(map[string]*MobileRunner),
		activeProject: "default",
	}
	pm.loadActiveProject()
	return pm
}

func (pm *ProjectManager) activeFile() string {
	return filepath.Join(pm.StateDir, "active-project")
}

func (pm *ProjectManager) loadActiveProject() {
	raw, err := os.ReadFile(pm.activeFile())
	if err != nil {
		return
	}
	val := strings.TrimSpace(string(raw))
	if ProjectRe.MatchString(val) {
		pm.activeProject = val
	}
}

func (pm *ProjectManager) SetActiveProject(projectID string) error {
	pm.mu.Lock()
	pm.activeProject = projectID
	pm.mu.Unlock()
	if err := os.MkdirAll(pm.StateDir, 0o700); err != nil {
		return err
	}
	return os.WriteFile(pm.activeFile(), []byte(projectID), 0o600)
}

func (pm *ProjectManager) Get(projectID string) (string, *MobileRunner, error) {
	pm.mu.Lock()
	defer pm.mu.Unlock()

	pid := projectID
	if pid == "" {
		pid = pm.activeProject
	}
	if pid == "" {
		pid = "default"
	}
	pid = strings.ToLower(strings.TrimSpace(pid))
	if !ProjectRe.MatchString(pid) {
		return "", nil, fmt.Errorf("Invalid project identifier.")
	}
	existing, ok := pm.runners[pid]
	if !ok {
		projRoot := filepath.Join(pm.ProjectsDir, pid)
		existing = NewMobileRunner(filepath.Join(projRoot, "repo"), filepath.Join(projRoot, "state"), pm.EnvFile, pid)
		existing.RunnerBin = pm.RunnerBin
		if pm.Exec != nil {
			existing.Exec = pm.Exec
		}
		pm.runners[pid] = existing
	}
	return pid, existing, nil
}

func (pm *ProjectManager) ActiveHostPort() *int {
	pm.mu.Lock()
	active := pm.activeProject
	pm.mu.Unlock()
	_, mgr, err := pm.Get(active)
	if err != nil {
		return nil
	}
	state, err := runner.ReadState(filepath.Join(mgr.State, "releases.json"))
	if err != nil || state.Active == nil || state.Active.HostPort <= 0 {
		return nil
	}
	port := state.Active.HostPort
	return &port
}
