package mobileapi

import (
	"archive/zip"
	"bytes"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"strings"
)

const (
	MaxImportZipBytes       = 64 * 1024 * 1024
	MaxImportExtractedBytes = 192 * 1024 * 1024
	MaxImportFileBytes      = 48 * 1024 * 1024
	MaxImportEntries        = 16000
)

// SafeExtractZip validates and extracts a zip archive into outputDir.
// Rejects path traversal, backslashes, drive colons, symlinks, and oversized entries.
// Strips a single top-level directory prefix (e.g. GitHub archive wrapper) if all entries share it.
func SafeExtractZip(rawBytes []byte, outputDir string) error {
	zr, err := zip.NewReader(bytes.NewReader(rawBytes), int64(len(rawBytes)))
	if err != nil {
		return err
	}
	entries := zr.File
	if len(entries) < 1 || len(entries) > MaxImportEntries {
		return fmt.Errorf("Archive entry count is invalid.")
	}

	topDirs := make(map[string]struct{})
	hasNested := false
	for _, info := range entries {
		name := strings.TrimRight(info.Name, "/")
		if name == "" {
			continue
		}
		if strings.Contains(info.Name, "\\") || strings.Contains(info.Name, ":") || strings.HasPrefix(info.Name, "/") {
			return fmt.Errorf("Unsafe archive path: %s", info.Name)
		}
		rawParts := strings.Split(name, "/")
		for _, p := range rawParts {
			if p == "" || p == "." || p == ".." {
				return fmt.Errorf("Unsafe archive path: %s", info.Name)
			}
		}
		topDirs[rawParts[0]] = struct{}{}
		if strings.Contains(name, "/") {
			hasNested = true
		}
	}

	stripPrefix := len(topDirs) == 1 && hasNested
	var totalBytes uint64

	for _, info := range entries {
		// Reject symlinks (mode & 0170000 == 0120000, or info.Mode()&os.ModeSymlink != 0)
		if info.Mode()&os.ModeSymlink != 0 || ((info.ExternalAttrs>>16)&0o170000) == 0o120000 {
			return fmt.Errorf("Symlinks are not supported in repository archives.")
		}
		name := strings.TrimRight(info.Name, "/")
		if name == "" {
			continue
		}
		parts := strings.Split(name, "/")
		if stripPrefix {
			if len(parts) == 1 {
				continue
			}
			parts = parts[1:]
		}
		rel := path.Join(parts...)
		if strings.HasPrefix(rel, "/") || rel == ".." || strings.HasPrefix(rel, "../") {
			return fmt.Errorf("Unsafe archive path: %s", info.Name)
		}
		for _, p := range parts {
			if p == "" || p == "." || p == ".." {
				return fmt.Errorf("Unsafe archive path: %s", info.Name)
			}
		}

		target := filepath.Join(append([]string{outputDir}, parts...)...)
		if info.FileInfo().IsDir() || strings.HasSuffix(info.Name, "/") {
			if err := os.MkdirAll(target, 0o755); err != nil {
				return err
			}
			continue
		}
		if info.UncompressedSize64 > MaxImportFileBytes {
			return fmt.Errorf("File too large in archive: %s", info.Name)
		}
		totalBytes += info.UncompressedSize64
		if totalBytes > MaxImportExtractedBytes {
			return fmt.Errorf("Extracted repository exceeds size limit.")
		}

		if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
			return err
		}
		src, err := info.Open()
		if err != nil {
			return err
		}
		mode := os.FileMode(0o644)
		if (info.ExternalAttrs>>16)&0o111 != 0 {
			mode = 0o755
		}
		dst, err := os.OpenFile(target, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, mode)
		if err != nil {
			_ = src.Close()
			return err
		}
		// Limit read to declared max + 1 to protect against zip bombs lying about UncompressedSize64
		limited := io.LimitReader(src, MaxImportFileBytes+1)
		n, copyErr := io.Copy(dst, limited)
		_ = src.Close()
		closeErr := dst.Close()
		if copyErr != nil {
			return copyErr
		}
		if closeErr != nil {
			return closeErr
		}
		if n > MaxImportFileBytes {
			return fmt.Errorf("File too large in archive: %s", info.Name)
		}
	}
	return nil
}
