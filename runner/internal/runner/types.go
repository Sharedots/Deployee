package runner

import "fmt"

const (
	DefaultCPUCores  = 1.0
	DefaultMemoryMiB = 512
	MiB              = 1024 * 1024
)

// Images maps supported language runtimes to pinned base images.
// Iteration order for default version selection uses ImageDefaultOrder.
var Images = map[string]map[string]string{
	"node": {
		"24": "node:24-bookworm-slim",
		"22": "node:22-bookworm-slim",
	},
	"python": {
		"3.13": "python:3.13-slim-bookworm",
		"3.12": "python:3.12-slim-bookworm",
	},
}

var ImageVersionsOrder = map[string][]string{
	"node":   {"24", "22"},
	"python": {"3.13", "3.12"},
}

// RunnerError represents a domain or operational failure in the runner.
type RunnerError struct {
	Message string
}

func (e *RunnerError) Error() string {
	return e.Message
}

func newRunnerError(format string, args ...any) error {
	return &RunnerError{Message: fmt.Sprintf(format, args...)}
}

// HostCapacity describes the Docker daemon's CPU and memory limits.
type HostCapacity struct {
	CPUCores  int  `json:"cpu_cores"`
	MemoryMiB int  `json:"memory_mib"`
	SwapLimit bool `json:"swap_limit"`
}

// Options represents CLI or API overrides passed to Plan and Deploy.
type Options struct {
	Runtime       *string
	Version       *string
	Install       *string
	Build         *string
	Start         *string
	HealthPath    *string
	Port          *int
	CPUCores      *float64
	MemoryMiB     *int
	Image         *string
	EnvFile       string
	HealthTimeout int
}

// Settings holds validated deployment settings produced by Plan.
type Settings struct {
	Runtime    string  `json:"runtime"`
	Version    *string `json:"version"`
	Reason     string  `json:"reason"`
	Install    *string `json:"install"`
	Build      *string `json:"build"`
	Start      *string `json:"start"`
	Port       int     `json:"port"`
	HealthPath string  `json:"health_path"`
	CPUCores   float64 `json:"cpu_cores"`
	MemoryMiB  int     `json:"memory_mib"`
	Image      *string `json:"image"`
}

// PlanOutput is returned by the `plan` CLI command.
type PlanOutput struct {
	Revision string `json:"revision"`
	Settings
}

// Release describes a deployed container revision.
type Release struct {
	Revision    string  `json:"revision"`
	Container   string  `json:"container"`
	HostPort    int     `json:"host_port"`
	HealthPath  string  `json:"health_path"`
	CPUCores    float64 `json:"cpu_cores"`
	MemoryMiB   int     `json:"memory_mib"`
	Image       string  `json:"image,omitempty"`
	ImageDigest string  `json:"image_digest,omitempty"`
}

// ReleasesState is persisted atomically in releases.json.
type ReleasesState struct {
	Active   *Release `json:"active"`
	Previous *Release `json:"previous"`
}
