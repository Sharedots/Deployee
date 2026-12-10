package runner

import (
	"archive/tar"
	"io"
	"os"
	"path"
	"path/filepath"
	"strings"
	"time"
)

// Snapshot extracts a committed git tree from repo at revision/directory into a temporary directory.
// The caller must invoke the returned cleanup function when done.
func Snapshot(exec Executor, repo, revision, directory string) (resolvedRev string, sourceDir string, cleanup func(), err error) {
	if exec == nil {
		exec = OSExecutor{}
	}
	if strings.Contains(directory, "\\") || strings.Contains(directory, ":") || strings.HasPrefix(directory, "/") {
		return "", "", nil, newRunnerError("Project directory must be relative to the repository.")
	}
	cleanPosix := path.Clean(strings.ReplaceAll(directory, "\\", "/"))
	if cleanPosix == ".." || strings.HasPrefix(cleanPosix, "../") || strings.Contains("/"+cleanPosix+"/", "/../") {
		return "", "", nil, newRunnerError("Project directory must be relative to the repository.")
	}

	revOut, err := exec.Run(repo, 60*time.Second, "", "git", "rev-parse", "--verify", "--end-of-options", revision+"^{commit}")
	if err != nil {
		return "", "", nil, err
	}
	resolvedRev = strings.TrimSpace(revOut)

	tree := resolvedRev
	if cleanPosix != "." && cleanPosix != "" {
		tree = resolvedRev + ":" + cleanPosix
	}
	catOut, err := exec.Run(repo, 60*time.Second, "", "git", "cat-file", "-t", tree)
	if err != nil {
		return "", "", nil, err
	}
	kind := strings.TrimSpace(catOut)
	if kind != "tree" && kind != "commit" {
		return "", "", nil, newRunnerError("Project directory must select a committed tree.")
	}

	tmpDir, err := os.MkdirTemp("", "deployee-")
	if err != nil {
		return "", "", nil, err
	}
	cleanup = func() {
		_ = os.RemoveAll(tmpDir)
	}
	defer func() {
		if err != nil {
			cleanup()
			cleanup = nil
		}
	}()

	archivePath := filepath.Join(tmpDir, "source.tar")
	sourceDir = filepath.Join(tmpDir, "source")
	if err = os.MkdirAll(sourceDir, 0o755); err != nil {
		return "", "", nil, err
	}
	if _, err = exec.Run(repo, 60*time.Second, "", "git", "archive", "--format=tar", "-o", archivePath, tree); err != nil {
		return "", "", nil, err
	}

	if err = extractSafeTar(archivePath, sourceDir); err != nil {
		return "", "", nil, err
	}
	return resolvedRev, sourceDir, cleanup, nil
}

func extractSafeTar(archivePath, destDir string) error {
	f, err := os.Open(archivePath)
	if err != nil {
		return err
	}
	defer f.Close()

	tr := tar.NewReader(f)
	for {
		hdr, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
		if hdr.Typeflag == tar.TypeXGlobalHeader || hdr.Typeflag == tar.TypeXHeader {
			continue
		}
		rawName := hdr.Name
		if strings.HasPrefix(rawName, "/") || strings.Contains(rawName, "\\") || strings.Contains(rawName, ":") {
			return newRunnerError("Unsupported archive entry: %s", rawName)
		}
		trimmed := strings.TrimSuffix(rawName, "/")
		if trimmed == "" || trimmed == "." {
			if hdr.Typeflag == tar.TypeDir {
				continue
			}
			return newRunnerError("Unsupported archive entry: %s", rawName)
		}
		parts := strings.Split(trimmed, "/")
		for _, p := range parts {
			if p == "" || p == "." || p == ".." {
				return newRunnerError("Unsupported archive entry: %s", rawName)
			}
		}
		if hdr.Typeflag != tar.TypeDir && hdr.Typeflag != tar.TypeReg {
			return newRunnerError("Unsupported archive entry: %s", rawName)
		}

		target := filepath.Join(append([]string{destDir}, parts...)...)
		if hdr.Typeflag == tar.TypeDir {
			if err := os.MkdirAll(target, 0o755); err != nil {
				return err
			}
			continue
		}
		if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
			return err
		}
		mode := os.FileMode(0o644)
		if hdr.Mode&0o111 != 0 {
			mode = 0o755
		}
		out, err := os.OpenFile(target, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
		if err != nil {
			return err
		}
		_, copyErr := io.Copy(out, tr)
		closeErr := out.Close()
		if copyErr != nil {
			return copyErr
		}
		if closeErr != nil {
			return closeErr
		}
	}
	return nil
}
