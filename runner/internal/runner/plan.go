package runner

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

var imageRefRe = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9._/-]{0,200}(:[a-zA-Z0-9._-]{1,128})?(@sha256:[a-f0-9]{64})?$`)

var allowedConfigKeys = map[string]bool{
	"runtime":     true,
	"version":     true,
	"install":     true,
	"build":       true,
	"start":       true,
	"health_path": true,
	"port":        true,
	"cpu_cores":   true,
	"memory_mib":  true,
	"image":       true,
}

// HostResources queries Docker daemon CPU and memory enforcement capabilities.
func HostResources(exec Executor) (HostCapacity, error) {
	if exec == nil {
		exec = OSExecutor{}
	}
	out, err := exec.Run("", 16*time.Second, "",
		"docker", "info", "--format",
		"{{.NCPU}} {{.MemTotal}} {{.MemoryLimit}} {{.CPUCfsQuota}} {{.SwapLimit}}",
	)
	if err != nil {
		return HostCapacity{}, newRunnerError("Could not read the Docker host CPU and memory limits.")
	}
	values := strings.Fields(out)
	if len(values) != 5 {
		return HostCapacity{}, newRunnerError("Could not read the Docker host CPU and memory limits.")
	}
	cores, err1 := strconv.Atoi(values[0])
	memory, err2 := strconv.ParseInt(values[1], 10, 64)
	if err1 != nil || err2 != nil {
		return HostCapacity{}, newRunnerError("Could not read the Docker host CPU and memory limits.")
	}
	if cores < 1 || memory < int64(16*MiB) {
		return HostCapacity{}, newRunnerError("Docker reported invalid host capacity.")
	}
	if values[2] != "true" || values[3] != "true" {
		return HostCapacity{}, newRunnerError("This Docker host must support CPU quotas and memory limits.")
	}
	return HostCapacity{
		CPUCores:  cores,
		MemoryMiB: int(memory / int64(MiB)),
		SwapLimit: values[4] == "true",
	}, nil
}

// CheckHostLimits verifies requested CPU and memory fit within Docker host capacity.
func CheckHostLimits(settings Settings, capacity HostCapacity) error {
	if settings.CPUCores > float64(capacity.CPUCores) {
		return newRunnerError("The Docker host has %d CPU cores available.", capacity.CPUCores)
	}
	if settings.MemoryMiB > capacity.MemoryMiB {
		return newRunnerError("The Docker host has %d MiB of RAM available.", capacity.MemoryMiB)
	}
	return nil
}

// ContainerRecipe returns "Dockerfile" or "Containerfile" if present in source.
func ContainerRecipe(source string) string {
	for _, name := range []string{"Dockerfile", "Containerfile"} {
		if info, err := os.Stat(filepath.Join(source, name)); err == nil && !info.IsDir() {
			return name
		}
	}
	return ""
}

func isRegularFile(path string) bool {
	info, err := os.Stat(path)
	return err == nil && !info.IsDir()
}

// Plan inspects source and options to produce validated deployment settings.
func Plan(source string, opts Options) (Settings, error) {
	settings := make(map[string]any)
	configPath := filepath.Join(source, "deployee.toml")
	if isRegularFile(configPath) {
		rawBytes, err := os.ReadFile(configPath)
		if err != nil {
			return Settings{}, err
		}
		parsed, err := ParseFlatTOML(string(rawBytes))
		if err != nil {
			return Settings{}, newRunnerError("Invalid deployee.toml: %v", err)
		}
		var unknown []string
		for k := range parsed {
			if !allowedConfigKeys[k] {
				unknown = append(unknown, k)
			}
			settings[k] = parsed[k]
		}
		if len(unknown) > 0 {
			sort.Strings(unknown)
			return Settings{}, newRunnerError("Unknown configuration keys: %s", strings.Join(unknown, ", "))
		}
	}

	if opts.Runtime != nil {
		settings["runtime"] = *opts.Runtime
	}
	if opts.Version != nil {
		settings["version"] = *opts.Version
	}
	if opts.Install != nil {
		settings["install"] = *opts.Install
	}
	if opts.Build != nil {
		settings["build"] = *opts.Build
	}
	if opts.Start != nil {
		settings["start"] = *opts.Start
	}
	if opts.HealthPath != nil {
		settings["health_path"] = *opts.HealthPath
	}
	if opts.Port != nil {
		settings["port"] = int64(*opts.Port)
	}
	if opts.CPUCores != nil {
		settings["cpu_cores"] = *opts.CPUCores
	}
	if opts.MemoryMiB != nil {
		settings["memory_mib"] = int64(*opts.MemoryMiB)
	}
	if opts.Image != nil {
		settings["image"] = *opts.Image
	}

	recipe := ContainerRecipe(source)
	pythonEvidence := "pyproject.toml"
	if isRegularFile(filepath.Join(source, "requirements.txt")) {
		pythonEvidence = "requirements.txt"
	}
	evidence := map[string]string{
		"node":   "package.json",
		"python": pythonEvidence,
	}

	var runtimeStr string
	var reason string
	if rawRT, hasRT := settings["runtime"]; !hasRT || rawRT == nil {
		if recipe != "" {
			runtimeStr = "docker"
			reason = recipe
		} else {
			var matches []string
			for _, key := range []string{"node", "python"} {
				if isRegularFile(filepath.Join(source, evidence[key])) {
					matches = append(matches, key)
				}
			}
			if len(matches) != 1 {
				matchesText := "none"
				if len(matches) > 0 {
					matchesText = strings.Join(matches, ", ")
				}
				return Settings{}, newRunnerError("Choose a runtime or project directory. Matches: %s", matchesText)
			}
			runtimeStr = matches[0]
			reason = evidence[runtimeStr]
		}
	} else {
		s, ok := rawRT.(string)
		if !ok {
			return Settings{}, newRunnerError("Runtime must be docker, node, python, or image.")
		}
		runtimeStr = s
		reason = "explicit runtime"
	}

	if runtimeStr != "docker" && runtimeStr != "node" && runtimeStr != "python" && runtimeStr != "image" {
		return Settings{}, newRunnerError("Runtime must be docker, node, python, or image.")
	}

	installPtr, err := optionalString(settings, "install")
	if err != nil {
		return Settings{}, err
	}
	buildPtr, err := optionalString(settings, "build")
	if err != nil {
		return Settings{}, err
	}
	startPtr, err := optionalString(settings, "start")
	if err != nil {
		return Settings{}, err
	}
	versionPtr, err := optionalString(settings, "version")
	if err != nil {
		return Settings{}, err
	}
	imagePtr, err := optionalString(settings, "image")
	if err != nil {
		return Settings{}, err
	}

	switch runtimeStr {
	case "image":
		if imagePtr == nil || !imageRefRe.MatchString(*imagePtr) {
			return Settings{}, newRunnerError("Provide a valid container image reference.")
		}
		if installPtr != nil || buildPtr != nil {
			return Settings{}, newRunnerError("Prebuilt images cannot define install or build steps.")
		}
		reason = "prebuilt image"
	case "docker":
		if recipe == "" {
			return Settings{}, newRunnerError("Docker runtime requires a Dockerfile or Containerfile.")
		}
		if installPtr != nil || buildPtr != nil {
			return Settings{}, newRunnerError("Put Docker install and build steps in the Dockerfile.")
		}
		if startPtr != nil {
			return Settings{}, newRunnerError("Set Docker startup in the Dockerfile.")
		}
		if versionPtr != nil {
			return Settings{}, newRunnerError("Set the runtime version in the Dockerfile.")
		}
	case "node":
		pkgPath := filepath.Join(source, "package.json")
		if !isRegularFile(pkgPath) {
			return Settings{}, newRunnerError("Node runtime requires package.json.")
		}
		pkgBytes, err := os.ReadFile(pkgPath)
		if err != nil {
			return Settings{}, err
		}
		var pkg map[string]any
		if err := json.Unmarshal(pkgBytes, &pkg); err != nil || pkg == nil {
			return Settings{}, newRunnerError("package.json must contain an object with an optional scripts object.")
		}
		scripts := map[string]any{}
		if rawScripts, exists := pkg["scripts"]; exists {
			sMap, ok := rawScripts.(map[string]any)
			if !ok || sMap == nil {
				return Settings{}, newRunnerError("package.json must contain an object with an optional scripts object.")
			}
			scripts = sMap
		}
		if installPtr == nil {
			if !isRegularFile(filepath.Join(source, "package-lock.json")) &&
				!isRegularFile(filepath.Join(source, "npm-shrinkwrap.json")) {
				return Settings{}, newRunnerError("Provide an npm lockfile or an explicit install command.")
			}
			v := "npm ci"
			installPtr = &v
		}
		if buildPtr == nil {
			if b, ok := scripts["build"].(string); ok && b != "" {
				v := "npm run build"
				buildPtr = &v
			}
		}
		if startPtr == nil {
			if s, ok := scripts["start"].(string); ok && s != "" {
				v := "npm start"
				startPtr = &v
			}
		}
	case "python":
		hasReq := isRegularFile(filepath.Join(source, "requirements.txt"))
		hasPyproj := isRegularFile(filepath.Join(source, "pyproject.toml"))
		if !hasReq && !hasPyproj {
			return Settings{}, newRunnerError("Python runtime requires requirements.txt or pyproject.toml.")
		}
		if installPtr == nil {
			v := "pip install ."
			if hasReq {
				v = "pip install -r requirements.txt"
			}
			installPtr = &v
		}
	}

	if runtimeStr != "docker" && runtimeStr != "image" && (startPtr == nil || *startPtr == "") {
		return Settings{}, newRunnerError("Set a start command in deployee.toml or pass --start.")
	}

	if versions, ok := Images[runtimeStr]; ok {
		if versionPtr == nil {
			def := ImageVersionsOrder[runtimeStr][0]
			versionPtr = &def
		}
		if _, supported := versions[*versionPtr]; !supported {
			return Settings{}, newRunnerError("Choose a supported %s version: %s.", runtimeStr, strings.Join(ImageVersionsOrder[runtimeStr], ", "))
		}
	}

	for _, step := range []*string{installPtr, buildPtr, startPtr} {
		if step != nil {
			if strings.TrimSpace(*step) == "" || strings.ContainsRune(*step, '\x00') {
				return Settings{}, newRunnerError("Install, build and start commands must be nonempty strings.")
			}
		}
	}

	healthPath := "/"
	if rawHP, ok := settings["health_path"]; ok && rawHP != nil {
		hp, ok := rawHP.(string)
		if !ok {
			return Settings{}, newRunnerError("Health path must be an ASCII HTTP path beginning with /.")
		}
		healthPath = hp
	}
	if !strings.HasPrefix(healthPath, "/") || !isPrintableASCIIPath(healthPath) {
		return Settings{}, newRunnerError("Health path must be an ASCII HTTP path beginning with /.")
	}

	port := 8080
	if rawPort, ok := settings["port"]; ok && rawPort != nil {
		p, ok := asExactInt(rawPort)
		if !ok || p < 1024 || p > 65535 {
			return Settings{}, newRunnerError("Container port must be between 1024 and 65535.")
		}
		port = p
	}

	cpuCores := DefaultCPUCores
	if rawCPU, ok := settings["cpu_cores"]; ok && rawCPU != nil {
		c, ok := asFloat(rawCPU)
		if !ok || math.IsNaN(c) || math.IsInf(c, 0) || c < 0.1 {
			return Settings{}, newRunnerError("CPU limit must be at least 0.1 cores.")
		}
		cpuCores = c
	}

	memoryMiB := DefaultMemoryMiB
	if rawMem, ok := settings["memory_mib"]; ok && rawMem != nil {
		m, ok := asExactInt(rawMem)
		if !ok || m < 16 {
			return Settings{}, newRunnerError("Memory limit must be at least 16 MiB.")
		}
		memoryMiB = m
	}

	return Settings{
		Runtime:    runtimeStr,
		Version:    versionPtr,
		Reason:     reason,
		Install:    installPtr,
		Build:      buildPtr,
		Start:      startPtr,
		Port:       port,
		HealthPath: healthPath,
		CPUCores:   cpuCores,
		MemoryMiB:  memoryMiB,
		Image:      imagePtr,
	}, nil
}

func optionalString(m map[string]any, key string) (*string, error) {
	val, exists := m[key]
	if !exists || val == nil {
		return nil, nil
	}
	s, ok := val.(string)
	if !ok {
		return nil, newRunnerError("Install, build and start commands must be nonempty strings.")
	}
	return &s, nil
}

func isPrintableASCIIPath(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 33 || s[i] > 126 {
			return false
		}
	}
	return true
}

func asExactInt(v any) (int, bool) {
	switch n := v.(type) {
	case int:
		return n, true
	case int64:
		return int(n), true
	default:
		return 0, false
	}
}

func asFloat(v any) (float64, bool) {
	switch n := v.(type) {
	case float64:
		return n, true
	case int:
		return float64(n), true
	case int64:
		return float64(n), true
	default:
		return 0, false
	}
}

// Dockerfile generates a reproducible non-root container recipe for node or python runtimes.
func Dockerfile(settings Settings) (string, error) {
	versions, ok := Images[settings.Runtime]
	if !ok || settings.Version == nil {
		return "", fmt.Errorf("unsupported runtime for generated dockerfile: %s", settings.Runtime)
	}
	image, ok := versions[*settings.Version]
	if !ok {
		return "", fmt.Errorf("unsupported version %q for %s", *settings.Version, settings.Runtime)
	}
	steps := []string{
		fmt.Sprintf("FROM %s", image),
		"WORKDIR /app",
		"COPY . .",
	}
	if settings.Runtime == "node" {
		steps = append(steps,
			"RUN chown -R 1000:1000 /app",
			"USER 1000:1000",
			"ENV HOME=/home/node",
		)
	}
	for _, step := range []*string{settings.Install, settings.Build} {
		if step != nil && *step != "" {
			encoded, _ := json.Marshal([]string{"/bin/sh", "-c", *step})
			steps = append(steps, "RUN "+string(encoded))
		}
	}
	startVal := ""
	if settings.Start != nil {
		startVal = *settings.Start
	}
	encodedCmd, _ := json.Marshal([]string{"/bin/sh", "-c", startVal})
	steps = append(steps, "USER 1000:1000", "CMD "+string(encodedCmd))
	return strings.Join(steps, "\n") + "\n", nil
}
