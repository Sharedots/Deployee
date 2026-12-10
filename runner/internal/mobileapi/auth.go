package mobileapi

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

var pairingCodeRe = regexp.MustCompile(`^[A-Za-z0-9_-]{43}$`)

// PairingCode reads or atomically creates a 43-char URL-safe pairing token in <stateDir>/pairing-code.
func PairingCode(stateDir string) (string, error) {
	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		return "", err
	}
	file := filepath.Join(stateDir, "pairing-code")
	f, err := os.OpenFile(file, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		if os.IsExist(err) {
			raw, readErr := os.ReadFile(file)
			if readErr != nil {
				return "", readErr
			}
			saved := strings.TrimSpace(string(raw))
			if !pairingCodeRe.MatchString(saved) {
				return "", fmt.Errorf("The runner pairing code file is invalid.")
			}
			return saved, nil
		}
		return "", err
	}
	var raw [32]byte
	if _, err := rand.Read(raw[:]); err != nil {
		_ = f.Close()
		return "", err
	}
	token := base64.RawURLEncoding.EncodeToString(raw[:])
	_, writeErr := f.WriteString(token + "\n")
	closeErr := f.Close()
	if writeErr != nil {
		return "", writeErr
	}
	if closeErr != nil {
		return "", closeErr
	}
	return token, nil
}

// WriteBootstrap writes token and TLS cert fingerprint to <stateDir>/bootstrap.json with 0600 permissions.
func WriteBootstrap(stateDir, token, fingerprint string) error {
	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		return err
	}
	path := filepath.Join(stateDir, "bootstrap.json")
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	payload, err := json.Marshal(map[string]string{
		"token":       token,
		"fingerprint": fingerprint,
	})
	if err != nil {
		_ = f.Close()
		return err
	}
	_, writeErr := f.Write(append(payload, '\n'))
	closeErr := f.Close()
	if writeErr != nil {
		return writeErr
	}
	return closeErr
}
