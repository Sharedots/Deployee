package main

import (
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"errors"
	"flag"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"deployee.local/runner/internal/mobileapi"
	"deployee.local/runner/internal/tunnel"
)

func main() {
	os.Exit(run(os.Args[1:]))
}

func run(rawArgs []string) int {
	var certPath, keyPath string
	var filtered []string
	var positional []string
	valueFlags := map[string]bool{
		"--projects-dir": true, "--state": true, "--env-file": true,
		"--port": true, "--workload-port": true,
	}

	for i := 0; i < len(rawArgs); i++ {
		a := rawArgs[i]
		if a == "--phone-tls" {
			if i+2 >= len(rawArgs) {
				fmt.Fprintln(os.Stderr, "Usage: --phone-tls CERT KEY")
				return 2
			}
			certPath = rawArgs[i+1]
			keyPath = rawArgs[i+2]
			i += 2
			continue
		}
		if strings.HasPrefix(a, "-") {
			filtered = append(filtered, a)
			if !strings.Contains(a, "=") && valueFlags[a] && i+1 < len(rawArgs) {
				i++
				filtered = append(filtered, rawArgs[i])
			}
		} else {
			positional = append(positional, a)
		}
	}

	fs := flag.NewFlagSet("mobile-api", flag.ContinueOnError)
	projectsDirFlag := fs.String("projects-dir", "", "Projects directory")
	stateFlag := fs.String("state", ".deployee-runner", "State directory")
	envFileFlag := fs.String("env-file", "", "Environment file")
	portFlag := fs.Int("port", 9731, "API listen port")
	workloadPortFlag := fs.Int("workload-port", 0, "Workload reverse proxy port")
	if err := fs.Parse(filtered); err != nil {
		return 2
	}

	var repo string
	if len(positional) > 0 {
		repo = positional[0]
	}

	if *projectsDirFlag == "" {
		info, err := os.Stat(repo)
		if repo == "" || err != nil || !info.IsDir() {
			fmt.Fprintln(os.Stderr, "Select an existing local Git checkout or --projects-dir.")
			return 2
		}
	}
	if *envFileFlag != "" {
		info, err := os.Stat(*envFileFlag)
		if err != nil || info.IsDir() {
			fmt.Fprintln(os.Stderr, "Select an existing environment file.")
			return 2
		}
	}

	stateDir, err := filepath.Abs(*stateFlag)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Invalid state directory: %v\n", err)
		return 1
	}

	var projectManager *mobileapi.ProjectManager
	var manager *mobileapi.MobileRunner
	if *projectsDirFlag != "" {
		projDir, err := filepath.Abs(*projectsDirFlag)
		if err != nil {
			fmt.Fprintf(os.Stderr, "Invalid projects directory: %v\n", err)
			return 1
		}
		projectManager = mobileapi.NewProjectManager(projDir, stateDir, *envFileFlag, *workloadPortFlag)
	} else {
		absRepo, err := filepath.Abs(repo)
		if err != nil {
			fmt.Fprintf(os.Stderr, "Invalid repository path: %v\n", err)
			return 1
		}
		manager = mobileapi.NewMobileRunner(absRepo, stateDir, *envFileFlag, "")
	}

	token, err := mobileapi.PairingCode(stateDir)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Could not load pairing code: %v\n", err)
		return 2
	}

	var tlsConfig *tls.Config
	var fingerprint string
	if certPath != "" && keyPath != "" {
		tlsConfig, err = mobileapi.LoadTLSConfig(certPath, keyPath)
		if err != nil {
			fmt.Fprintf(os.Stderr, "Could not load the phone TLS certificate and key: %v\n", err)
			return 2
		}
		sum := sha256.Sum256(tlsConfig.Certificates[0].Certificate[0])
		fingerprint = hex.EncodeToString(sum[:])
		if err := mobileapi.WriteBootstrap(stateDir, token, fingerprint); err != nil {
			fmt.Fprintf(os.Stderr, "Could not write bootstrap.json: %v\n", err)
			return 1
		}
	}

	if *workloadPortFlag > 0 && projectManager != nil {
		workloadSrv := mobileapi.MakeWorkloadServer(*workloadPortFlag, projectManager)
		go func() {
			if err := workloadSrv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
				fmt.Fprintf(os.Stderr, "Workload proxy error: %v\n", err)
			}
		}()
	}

	tunnelMgr := tunnel.NewManager("")
	defer tunnelMgr.Stop()

	srv := mobileapi.MakeServerWithTunnel(*portFlag, manager, token, tlsConfig, projectManager, tunnelMgr)
	ln, err := net.Listen("tcp", srv.Addr)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Could not listen on %s: %v\n", srv.Addr, err)
		return 1
	}
	actualPort := ln.Addr().(*net.TCPAddr).Port

	scheme := "http"
	if tlsConfig != nil {
		scheme = "https"
		fmt.Printf("Certificate fingerprint %s\n", fingerprint)
	}
	fmt.Printf("Runner URL %s://127.0.0.1:%d\n", scheme, actualPort)
	fmt.Printf("Pairing code %s\n", token)

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	go func() {
		<-sigCh
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(ctx)
	}()

	if tlsConfig != nil {
		err = srv.ServeTLS(ln, "", "")
	} else {
		err = srv.Serve(ln)
	}
	if err != nil && !errors.Is(err, http.ErrServerClosed) {
		fmt.Fprintf(os.Stderr, "Server error: %v\n", err)
		return 1
	}
	return 0
}
