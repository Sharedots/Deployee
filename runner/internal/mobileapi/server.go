package mobileapi

import (
	"bytes"
	"crypto/subtle"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"net/http"
	"net/http/httputil"
	"net/url"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"deployee.local/runner/internal/runner"
	"deployee.local/runner/internal/tunnel"
)

func sendJSON(w http.ResponseWriter, status int, body any) {
	encoded, _ := json.Marshal(body)
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Length", strconv.Itoa(len(encoded)))
	w.WriteHeader(status)
	_, _ = w.Write(encoded)
}

// NewAPIHandler builds the authenticated /v1/* HTTP handler.
func NewAPIHandler(manager *MobileRunner, token string, projectManager *ProjectManager) http.Handler {
	return NewAPIHandlerWithTunnel(manager, token, projectManager, nil)
}

// NewAPIHandlerWithTunnel builds the authenticated /v1/* HTTP handler with optional Cloudflare tunnel supervision.
func NewAPIHandlerWithTunnel(manager *MobileRunner, token string, projectManager *ProjectManager, tunnelMgr *tunnel.Manager) http.Handler {
	expectedAuth := []byte("Bearer " + token)
	resolveTarget := func(queryProject, bodyProject string) (string, *MobileRunner, error) {
		if projectManager == nil {
			return "", manager, nil
		}
		targetPID := bodyProject
		if targetPID == "" {
			targetPID = queryProject
		}
		return projectManager.Get(targetPID)
	}

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		supplied := []byte(r.Header.Get("Authorization"))
		if subtle.ConstantTimeCompare(supplied, expectedAuth) != 1 {
			sendJSON(w, http.StatusUnauthorized, map[string]string{"error": "Runner pairing code is incorrect."})
			return
		}

		switch r.Method {
		case http.MethodGet:
			queryProject := r.URL.Query().Get("project")
			pid, target, err := resolveTarget(queryProject, "")
			if err != nil {
				sendJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
				return
			}
			switch r.URL.Path {
			case "/v1/status":
				payload, err := target.Status()
				if err != nil {
					sendJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "Could not read runner state or logs."})
					return
				}
				if projectManager != nil {
					payload["project_id"] = pid
					payload["workload_port"] = projectManager.WorkloadPort
				}
				sendJSON(w, http.StatusOK, payload)
			case "/v1/logs":
				logs, err := target.Logs()
				if err != nil {
					sendJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "Could not read runner state or logs."})
					return
				}
				sendJSON(w, http.StatusOK, map[string]string{"output": logs})
			case "/v1/resources":
				var exec runner.Executor = runner.OSExecutor{}
				if target != nil && target.Exec != nil {
					exec = target.Exec
				}
				res, err := runner.HostResources(exec)
				if err != nil {
					sendJSON(w, http.StatusServiceUnavailable, map[string]string{"error": err.Error()})
					return
				}
				sendJSON(w, http.StatusOK, res)
			case "/v1/tunnel/status":
				if tunnelMgr == nil {
					sendJSON(w, http.StatusOK, tunnel.Status{State: "stopped", Mode: tunnel.ModeQuick, Available: false})
					return
				}
				sendJSON(w, http.StatusOK, tunnelMgr.Status())
			default:
				sendJSON(w, http.StatusNotFound, map[string]string{"error": "Unknown runner endpoint."})
			}

		case http.MethodPost:
			if r.URL.Path == "/v1/import" {
				if r.ContentLength <= 0 || r.ContentLength > MaxImportZipBytes {
					sendJSON(w, http.StatusBadRequest, map[string]string{"error": "Archive size must be between 1 byte and 64 MiB."})
					return
				}
				raw, err := io.ReadAll(io.LimitReader(r.Body, MaxImportZipBytes+1))
				if err != nil || len(raw) == 0 || len(raw) > MaxImportZipBytes {
					sendJSON(w, http.StatusBadRequest, map[string]string{"error": "Archive size must be between 1 byte and 64 MiB."})
					return
				}
				pid, target, err := resolveTarget("", r.Header.Get("X-Deployee-Project"))
				if err != nil {
					sendJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
					return
				}
				if projectManager != nil && pid != "" {
					_ = projectManager.SetActiveProject(pid)
				}
				result, err := target.ImportZip(
					raw,
					r.Header.Get("X-Deployee-Revision"),
					r.Header.Get("X-Deployee-Repo"),
					r.Header.Get("X-Deployee-Branch"),
				)
				if err != nil {
					sendJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
					return
				}
				sendJSON(w, http.StatusOK, result)
				return
			}

			mediaType, _, _ := mime.ParseMediaType(r.Header.Get("Content-Type"))
			if r.ContentLength <= 0 || r.ContentLength > 65536 || mediaType != "application/json" {
				sendJSON(w, http.StatusBadRequest, map[string]string{"error": "Expected a JSON request under 64 KB."})
				return
			}
			rawBody, err := io.ReadAll(io.LimitReader(r.Body, 65537))
			if err != nil || len(rawBody) == 0 || len(rawBody) > 65536 {
				sendJSON(w, http.StatusBadRequest, map[string]string{"error": "Expected a JSON request under 64 KB."})
				return
			}
			var data map[string]any
			if err := json.Unmarshal(rawBody, &data); err != nil || data == nil {
				sendJSON(w, http.StatusBadRequest, map[string]string{"error": "Expected an object."})
				return
			}
			bodyProject, _ := data["project"].(string)
			pid, target, err := resolveTarget("", bodyProject)
			if err != nil {
				sendJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
				return
			}

			switch r.URL.Path {
			case "/v1/plan":
				planned, err := target.Preview(data)
				if err != nil {
					sendJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
					return
				}
				sendJSON(w, http.StatusOK, planned)
			case "/v1/deploy", "/v1/rollback":
				if projectManager != nil && pid != "" {
					_ = projectManager.SetActiveProject(pid)
				}
				action := strings.TrimPrefix(r.URL.Path, "/v1/")
				if err := target.Start(action, data); err != nil {
					sendJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
					return
				}
				sendJSON(w, http.StatusAccepted, map[string]string{"job": "running"})
			case "/v1/stop":
				if tunnelMgr != nil {
					tunnelMgr.Stop()
				}
				res, err := target.StopActive()
				if err != nil {
					sendJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "Runner operation could not be started."})
					return
				}
				sendJSON(w, http.StatusOK, res)
			case "/v1/tunnel/stop":
				if tunnelMgr == nil {
					sendJSON(w, http.StatusOK, tunnel.Status{State: "stopped", Mode: tunnel.ModeQuick, Available: false})
					return
				}
				sendJSON(w, http.StatusOK, tunnelMgr.Stop())
			case "/v1/tunnel/start":
				if tunnelMgr == nil || !tunnelMgr.Available() {
					sendJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "Cloudflare tunnel binary (cloudflared) is not installed on this runner."})
					return
				}
				workloadPort := 0
				if projectManager != nil {
					activePort := projectManager.ActiveHostPort()
					if activePort == nil {
						sendJSON(w, http.StatusBadRequest, map[string]string{"error": "Deploy a backend workload before starting a public HTTPS tunnel."})
						return
					}
					if projectManager.WorkloadPort > 0 {
						workloadPort = projectManager.WorkloadPort
					} else {
						workloadPort = *activePort
					}
				} else if target != nil {
					state, readErr := runner.ReadState(filepath.Join(target.State, "releases.json"))
					if readErr != nil || state.Active == nil || state.Active.HostPort <= 0 {
						sendJSON(w, http.StatusBadRequest, map[string]string{"error": "Deploy a backend workload before starting a public HTTPS tunnel."})
						return
					}
					workloadPort = state.Active.HostPort
				}
				modeStr, _ := data["mode"].(string)
				tokStr, _ := data["token"].(string)
				domStr, _ := data["custom_domain"].(string)
				st, startErr := tunnelMgr.Start(workloadPort, tunnel.StartOptions{
					Mode:         tunnel.Mode(modeStr),
					Token:        tokStr,
					CustomDomain: domStr,
				})
				if startErr != nil {
					sendJSON(w, http.StatusBadRequest, map[string]string{"error": RedactSecrets(startErr.Error())})
					return
				}
				sendJSON(w, http.StatusOK, st)
			default:
				sendJSON(w, http.StatusNotFound, map[string]string{"error": "Unknown runner endpoint."})
			}

		default:
			sendJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "Unknown runner endpoint."})
		}
	})
}

// MakeServer constructs the HTTP/HTTPS control-plane server.
func MakeServer(port int, manager *MobileRunner, token string, tlsConfig *tls.Config, projectManager *ProjectManager) *http.Server {
	return MakeServerWithTunnel(port, manager, token, tlsConfig, projectManager, nil)
}

// MakeServerWithTunnel constructs the control-plane server with optional tunnel supervision.
func MakeServerWithTunnel(port int, manager *MobileRunner, token string, tlsConfig *tls.Config, projectManager *ProjectManager, tunnelMgr *tunnel.Manager) *http.Server {
	host := "127.0.0.1"
	if tlsConfig != nil {
		host = "0.0.0.0"
	}
	return &http.Server{
		Addr:              fmt.Sprintf("%s:%d", host, port),
		Handler:           NewAPIHandlerWithTunnel(manager, token, projectManager, tunnelMgr),
		TLSConfig:         tlsConfig,
		ReadHeaderTimeout: 8 * time.Second,
	}
}

// NewWorkloadHandler constructs an isolated reverse proxy forwarding only to the active workload container port.
// Management routes (/v1/*) are never exposed.
func NewWorkloadHandler(projectManager *ProjectManager) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		targetPort := projectManager.ActiveHostPort()
		if targetPort == nil {
			body := []byte("No active DePloyee backend deployment.")
			w.Header().Set("Content-Type", "text/plain; charset=utf-8")
			w.Header().Set("Content-Length", strconv.Itoa(len(body)))
			w.WriteHeader(http.StatusServiceUnavailable)
			_, _ = w.Write(body)
			return
		}
		targetURL, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", *targetPort))
		proxy := httputil.NewSingleHostReverseProxy(targetURL)
		proxy.Transport = &http.Transport{
			ResponseHeaderTimeout: 30 * time.Second,
		}
		proxy.ErrorHandler = func(rw http.ResponseWriter, _ *http.Request, _ error) {
			errBody := []byte("Backend container did not respond.")
			rw.Header().Set("Content-Type", "text/plain; charset=utf-8")
			rw.Header().Set("Content-Length", strconv.Itoa(len(errBody)))
			rw.WriteHeader(http.StatusBadGateway)
			_, _ = rw.Write(errBody)
		}
		// Ensure upstream receives clean request without leaking hop headers
		origDirector := proxy.Director
		proxy.Director = func(req *http.Request) {
			origDirector(req)
			req.Header.Del("Connection")
			req.Header.Del("Keep-Alive")
		}
		var buf bytes.Buffer
		_ = buf
		proxy.ServeHTTP(w, r)
	})
}

// MakeWorkloadServer constructs the isolated workload reverse-proxy HTTP server.
func MakeWorkloadServer(port int, projectManager *ProjectManager) *http.Server {
	return &http.Server{
		Addr:              fmt.Sprintf("0.0.0.0:%d", port),
		Handler:           NewWorkloadHandler(projectManager),
		ReadHeaderTimeout: 10 * time.Second,
	}
}

// LoadTLSConfig loads an X509 cert/key pair with TLS 1.2 minimum.
func LoadTLSConfig(certFile, keyFile string) (*tls.Config, error) {
	cert, err := tls.LoadX509KeyPair(certFile, keyFile)
	if err != nil {
		return nil, err
	}
	if len(cert.Certificate) == 0 {
		return nil, errors.New("empty certificate chain")
	}
	return &tls.Config{
		MinVersion:   tls.VersionTLS12,
		Certificates: []tls.Certificate{cert},
	}, nil
}
