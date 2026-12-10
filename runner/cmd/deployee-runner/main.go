package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"deployee.local/runner/internal/runner"
)

func main() {
	os.Exit(run(os.Args[1:]))
}

func run(args []string) int {
	topFS := flag.NewFlagSet("deployee-runner", flag.ContinueOnError)
	stateDir := topFS.String("state", ".deployee-runner", "State directory")
	if err := topFS.Parse(args); err != nil {
		return 2
	}
	rest := topFS.Args()
	if len(rest) == 0 {
		fmt.Fprintln(os.Stderr, "DePloyee: action is required (plan, deploy, rollback, status)")
		return 2
	}
	action := rest[0]
	subArgs := rest[1:]

	var result any
	var err error

	switch action {
	case "status":
		result, err = runner.ReadState(filepath.Join(*stateDir, "releases.json"))
	case "rollback":
		fs := flag.NewFlagSet("rollback", flag.ContinueOnError)
		healthTimeout := fs.Int("health-timeout", 30, "Health check timeout in seconds (1..300)")
		if parseErr := fs.Parse(subArgs); parseErr != nil {
			return 2
		}
		if *healthTimeout < 1 || *healthTimeout > 300 {
			fmt.Fprintln(os.Stderr, "DePloyee: --health-timeout must be between 1 and 300.")
			return 2
		}
		stateFile, unlock, lockErr := runner.LockedState(*stateDir)
		if lockErr != nil {
			err = lockErr
			break
		}
		result, err = runner.Rollback(stateFile, *healthTimeout)
		unlock()
	case "plan", "deploy":
		result, err = runPlanOrDeploy(action, *stateDir, subArgs)
	default:
		fmt.Fprintf(os.Stderr, "DePloyee: unknown action %q\n", action)
		return 2
	}

	if err != nil {
		fmt.Fprintf(os.Stderr, "DePloyee: %v\n", err)
		return 1
	}
	encoded, _ := json.MarshalIndent(result, "", "  ")
	fmt.Println(string(encoded))
	return 0
}

func runPlanOrDeploy(action, stateDir string, subArgs []string) (any, error) {
	// Support positional [repo] appearing either before or after flags (like Python argparse).
	var positional []string
	var flagArgs []string
	valueFlags := map[string]bool{
		"--revision": true, "--directory": true, "--runtime": true, "--image": true,
		"--version": true, "--install": true, "--build": true, "--start": true,
		"--port": true, "--health-path": true, "--cpu-cores": true, "--memory-mib": true,
		"--env-file": true, "--health-timeout": true,
	}
	for i := 0; i < len(subArgs); i++ {
		a := subArgs[i]
		if strings.HasPrefix(a, "-") {
			flagArgs = append(flagArgs, a)
			if !strings.Contains(a, "=") && valueFlags[a] && i+1 < len(subArgs) {
				i++
				flagArgs = append(flagArgs, subArgs[i])
			}
		} else {
			positional = append(positional, a)
		}
	}

	fs := flag.NewFlagSet(action, flag.ContinueOnError)
	revision := fs.String("revision", "HEAD", "Git revision")
	directory := fs.String("directory", ".", "Subdirectory in repository")
	runtimeFlag := fs.String("runtime", "", "Runtime (node, python, docker, image)")
	imageFlag := fs.String("image", "", "Container image reference")
	versionFlag := fs.String("version", "", "Runtime version")
	installFlag := fs.String("install", "", "Install command")
	buildFlag := fs.String("build", "", "Build command")
	startFlag := fs.String("start", "", "Start command")
	portFlag := fs.Int("port", -1, "Container port")
	healthPathFlag := fs.String("health-path", "", "Health check path")
	cpuFlag := fs.Float64("cpu-cores", -1, "CPU cores")
	memFlag := fs.Int("memory-mib", -1, "Memory limit MiB")
	envFileFlag := fs.String("env-file", "", "Environment file")
	healthTimeout := fs.Int("health-timeout", 30, "Health timeout seconds")

	if err := fs.Parse(flagArgs); err != nil {
		return nil, err
	}
	setFlags := make(map[string]bool)
	fs.Visit(func(f *flag.Flag) { setFlags[f.Name] = true })

	var opts runner.Options
	if setFlags["runtime"] {
		opts.Runtime = runtimeFlag
	}
	if setFlags["image"] {
		opts.Image = imageFlag
	}
	if setFlags["version"] {
		opts.Version = versionFlag
	}
	if setFlags["install"] {
		opts.Install = installFlag
	}
	if setFlags["build"] {
		opts.Build = buildFlag
	}
	if setFlags["start"] {
		opts.Start = startFlag
	}
	if setFlags["port"] {
		opts.Port = portFlag
	}
	if setFlags["health-path"] {
		opts.HealthPath = healthPathFlag
	}
	if setFlags["cpu-cores"] {
		opts.CPUCores = cpuFlag
	}
	if setFlags["memory-mib"] {
		opts.MemoryMiB = memFlag
	}
	opts.EnvFile = *envFileFlag
	opts.HealthTimeout = *healthTimeout

	var repo string
	if len(positional) > 0 {
		repo = positional[0]
	}

	if opts.Runtime != nil && *opts.Runtime == "image" && repo == "" {
		emptyDir, err := os.MkdirTemp("", "deployee-img-")
		if err != nil {
			return nil, err
		}
		defer os.RemoveAll(emptyDir)
		settings, err := runner.Plan(emptyDir, opts)
		if err != nil {
			return nil, err
		}
		rev := strings.Repeat("0", 40)
		if action == "plan" {
			return runner.PlanOutput{Revision: rev, Settings: settings}, nil
		}
		stateFile, unlock, err := runner.LockedState(stateDir)
		if err != nil {
			return nil, err
		}
		defer unlock()
		return runner.Deploy(runner.OSExecutor{}, stateFile, emptyDir, rev, settings, opts)
	}

	if repo == "" {
		return nil, &runner.RunnerError{Message: "Select a repository directory."}
	}
	resolvedRev, sourceDir, cleanup, err := runner.Snapshot(runner.OSExecutor{}, repo, *revision, *directory)
	if err != nil {
		return nil, err
	}
	defer cleanup()

	settings, err := runner.Plan(sourceDir, opts)
	if err != nil {
		return nil, err
	}
	if action == "plan" {
		return runner.PlanOutput{Revision: resolvedRev, Settings: settings}, nil
	}
	stateFile, unlock, err := runner.LockedState(stateDir)
	if err != nil {
		return nil, err
	}
	defer unlock()
	return runner.Deploy(runner.OSExecutor{}, stateFile, sourceDir, resolvedRev, settings, opts)
}
