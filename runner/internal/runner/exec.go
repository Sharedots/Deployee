package runner

import (
	"bytes"
	"context"
	"os/exec"
	"strings"
	"time"
)

// Executor runs external commands (git, docker) and can be mocked in tests.
type Executor interface {
	Run(cwd string, timeout time.Duration, input string, name string, args ...string) (string, error)
}

// OSExecutor executes commands via os/exec with a context timeout.
type OSExecutor struct{}

func (OSExecutor) Run(cwd string, timeout time.Duration, input string, name string, args ...string) (string, error) {
	if timeout <= 0 {
		timeout = 60 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()

	cmd := exec.CommandContext(ctx, name, args...)
	if cwd != "" {
		cmd.Dir = cwd
	}
	if input != "" {
		cmd.Stdin = strings.NewReader(input)
	}
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr

	if err := cmd.Run(); err != nil {
		sub := ""
		if len(args) > 0 {
			sub = " " + args[0]
		}
		if ctx.Err() == context.DeadlineExceeded {
			return "", newRunnerError("%s%s failed: TimeoutExpired", name, sub)
		}
		return "", newRunnerError("%s%s failed: %v", name, sub, err)
	}
	return stdout.String(), nil
}
