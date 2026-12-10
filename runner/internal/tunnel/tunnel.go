package tunnel

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"sync"
	"time"
)

var (
	quickURLRe     = regexp.MustCompile(`https://[a-zA-Z0-9-]+\.trycloudflare\.com`)
	customDomainRe = regexp.MustCompile(`^https?://[a-zA-Z0-9.-]+(:[0-9]{1,5})?$`)
	cfTokenRe      = regexp.MustCompile(`^[A-Za-z0-9_=-]{20,1000}$`)
)

// Mode selects the Cloudflare tunnel mode.
type Mode string

const (
	ModeQuick Mode = "quick"
	ModeNamed Mode = "named"
)

// Status describes the current public HTTPS tunnel state.
type Status struct {
	Enabled   bool   `json:"enabled"`
	Mode      Mode   `json:"mode"`
	State     string `json:"state"`
	URL       string `json:"url,omitempty"`
	Verified  bool   `json:"verified"`
	Available bool   `json:"available"`
	Restarts  int    `json:"restarts"`
	Error     string `json:"error,omitempty"`
}

// StartOptions configures a Cloudflare tunnel start request.
type StartOptions struct {
	Mode         Mode   `json:"mode"`
	Token        string `json:"token,omitempty"`
	CustomDomain string `json:"custom_domain,omitempty"`
}

// Process abstracts a running tunnel subprocess for testability.
type Process interface {
	Stderr() io.ReadCloser
	Wait() error
	Kill() error
}

// Starter spawns a cloudflared process.
type Starter func(ctx context.Context, bin string, args []string, extraEnv []string) (Process, error)

type osProcess struct {
	cmd    *exec.Cmd
	stderr io.ReadCloser
}

func (p *osProcess) Stderr() io.ReadCloser { return p.stderr }
func (p *osProcess) Wait() error           { return p.cmd.Wait() }
func (p *osProcess) Kill() error {
	if p.cmd.Process != nil {
		return p.cmd.Process.Kill()
	}
	return nil
}

func defaultStarter(ctx context.Context, bin string, args []string, extraEnv []string) (Process, error) {
	cmd := exec.CommandContext(ctx, bin, args...)
	if len(extraEnv) > 0 {
		cmd.Env = append(os.Environ(), extraEnv...)
	}
	stderr, err := cmd.StderrPipe()
	if err != nil {
		return nil, err
	}
	cmd.Stdout = io.Discard
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	return &osProcess{cmd: cmd, stderr: stderr}, nil
}

// Manager supervises a cloudflared tunnel targeting ONLY the isolated workload port.
type Manager struct {
	Binary    string
	Starter   Starter
	VerifyURL func(ctx context.Context, rawURL string) bool

	mu       sync.Mutex
	status   Status
	cancel   context.CancelFunc
	doneCh   chan struct{}
	lastPort int
}

// NewManager creates a tunnel manager; if bin is empty, it searches PATH for "cloudflared".
func NewManager(bin string) *Manager {
	if bin == "" {
		if found, err := exec.LookPath("cloudflared"); err == nil {
			bin = found
		}
	}
	return &Manager{
		Binary:    bin,
		Starter:   defaultStarter,
		VerifyURL: defaultVerifyURL,
		status: Status{
			Mode:      ModeQuick,
			State:     "stopped",
			Available: bin != "",
		},
	}
}

func defaultVerifyURL(ctx context.Context, rawURL string) bool {
	client := &http.Client{
		Timeout: 6 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return false
	}
	resp, err := client.Do(req)
	if err != nil {
		return false
	}
	_ = resp.Body.Close()
	return resp.StatusCode >= 200 && resp.StatusCode < 400
}

// Available reports whether the cloudflared binary is present.
func (m *Manager) Available() bool {
	m.mu.Lock()
	bin := m.Binary
	m.mu.Unlock()
	if bin != "" {
		return true
	}
	_, err := exec.LookPath("cloudflared")
	return err == nil
}

// Status returns a snapshot of the current tunnel state.
func (m *Manager) Status() Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	st := m.status
	st.Available = m.Binary != "" || st.Available
	return st
}

// Start launches (or restarts) a supervised tunnel against workloadPort.
// It waits until the public URL is discovered (and verified) or returns an error.
func (m *Manager) Start(workloadPort int, opts StartOptions) (Status, error) {
	if workloadPort < 1024 || workloadPort > 65535 {
		return Status{}, fmt.Errorf("Invalid workload port for tunnel.")
	}
	mode := opts.Mode
	if mode == "" {
		mode = ModeQuick
	}
	if mode != ModeQuick && mode != ModeNamed {
		return Status{}, fmt.Errorf("Tunnel mode must be quick or named.")
	}
	var args []string
	var extraEnv []string
	var expectedURL string

	if mode == ModeQuick {
		args = []string{"tunnel", "--no-autoupdate", "--url", fmt.Sprintf("http://127.0.0.1:%d", workloadPort)}
	} else {
		tok := strings.TrimSpace(opts.Token)
		if !cfTokenRe.MatchString(tok) {
			return Status{}, fmt.Errorf("Provide a valid Cloudflare tunnel token.")
		}
		if opts.CustomDomain != "" {
			dom := strings.TrimRight(strings.TrimSpace(opts.CustomDomain), "/")
			if !strings.HasPrefix(dom, "http://") && !strings.HasPrefix(dom, "https://") {
				dom = "https://" + dom
			}
			if !customDomainRe.MatchString(dom) {
				return Status{}, fmt.Errorf("Provide a valid custom domain URL.")
			}
			expectedURL = dom
		}
		// Pass token via environment variable, never as a CLI argument.
		args = []string{"tunnel", "--no-autoupdate", "run"}
		extraEnv = []string{"TUNNEL_TOKEN=" + tok}
	}

	bin := m.Binary
	if bin == "" {
		found, err := exec.LookPath("cloudflared")
		if err != nil {
			return Status{}, fmt.Errorf("cloudflared is not installed in this runtime.")
		}
		bin = found
	}

	// Stop any existing tunnel before starting a new one.
	m.Stop()

	ctx, cancel := context.WithCancel(context.Background())
	readyCh := make(chan struct{})
	var readyOnce sync.Once
	signalReady := func() {
		readyOnce.Do(func() { close(readyCh) })
	}

	m.mu.Lock()
	m.Binary = bin
	m.cancel = cancel
	m.doneCh = make(chan struct{})
	m.lastPort = workloadPort
	m.status = Status{
		Enabled:   true,
		Mode:      mode,
		State:     "starting",
		URL:       expectedURL,
		Available: true,
	}
	doneCh := m.doneCh
	m.mu.Unlock()

	go m.supervise(ctx, doneCh, bin, args, extraEnv, expectedURL, signalReady)

	select {
	case <-readyCh:
	case <-time.After(18 * time.Second):
		m.Stop()
		return Status{}, fmt.Errorf("Timed out waiting for Cloudflare tunnel URL.")
	}

	st := m.Status()
	if st.State == "error" || !st.Enabled {
		errMsg := st.Error
		if errMsg == "" {
			errMsg = "Could not start Cloudflare tunnel."
		}
		m.Stop()
		return Status{}, errors.New(errMsg)
	}
	if st.URL != "" && m.VerifyURL != nil {
		verifyCtx, vCancel := context.WithTimeout(context.Background(), 8*time.Second)
		verified := m.VerifyURL(verifyCtx, st.URL)
		vCancel()
		m.mu.Lock()
		if m.status.Enabled && m.status.URL == st.URL {
			m.status.Verified = verified
			st = m.status
		}
		m.mu.Unlock()
	}
	return st, nil
}

func (m *Manager) supervise(
	ctx context.Context,
	doneCh chan struct{},
	bin string,
	args []string,
	extraEnv []string,
	expectedURL string,
	signalReady func(),
) {
	defer close(doneCh)
	backoff := 1 * time.Second
	restarts := 0

	for {
		if ctx.Err() != nil {
			signalReady()
			return
		}

		proc, err := m.Starter(ctx, bin, args, extraEnv)
		if err != nil {
			m.mu.Lock()
			m.status.State = "error"
			m.status.Error = fmt.Sprintf("Failed to launch cloudflared: %v", err)
			m.mu.Unlock()
			signalReady()
			return
		}

		discoveredURL := expectedURL
		if expectedURL != "" {
			m.mu.Lock()
			m.status.State = "running"
			m.status.URL = expectedURL
			m.status.Error = ""
			m.mu.Unlock()
			signalReady()
		}

		stderr := proc.Stderr()
		scanDone := make(chan struct{})
		go func() {
			defer close(scanDone)
			if stderr == nil {
				return
			}
			scanner := bufio.NewScanner(stderr)
			scanner.Buffer(make([]byte, 4096), 64*1024)
			for scanner.Scan() {
				line := scanner.Text()
				if discoveredURL == "" {
					if match := quickURLRe.FindString(line); match != "" {
						discoveredURL = match
						m.mu.Lock()
						m.status.State = "running"
						m.status.URL = discoveredURL
						m.status.Error = ""
						m.mu.Unlock()
						signalReady()
					}
				}
				if expectedURL != "" && strings.Contains(line, "Registered tunnel connection") {
					m.mu.Lock()
					m.status.State = "running"
					m.status.Error = ""
					m.mu.Unlock()
				}
			}
		}()

		waitErr := proc.Wait()
		<-scanDone

		if ctx.Err() != nil {
			signalReady()
			return
		}

		// Process exited unexpectedly while still enabled -> auto-reconnect with backoff
		restarts++
		m.mu.Lock()
		m.status.State = "reconnecting"
		m.status.Verified = false
		m.status.Restarts = restarts
		if waitErr != nil {
			m.status.Error = fmt.Sprintf("Tunnel exited (%v); reconnecting…", waitErr)
		} else {
			m.status.Error = "Tunnel closed; reconnecting…"
		}
		m.mu.Unlock()
		signalReady()

		select {
		case <-ctx.Done():
			return
		case <-time.After(backoff):
		}
		if backoff < 30*time.Second {
			backoff *= 2
			if backoff > 30*time.Second {
				backoff = 30 * time.Second
			}
		}
	}
}

// Stop terminates any active supervised tunnel and resets status to stopped.
func (m *Manager) Stop() Status {
	m.mu.Lock()
	cancel := m.cancel
	doneCh := m.doneCh
	m.cancel = nil
	m.doneCh = nil
	m.status = Status{
		Enabled:   false,
		Mode:      m.status.Mode,
		State:     "stopped",
		Available: m.Binary != "" || m.status.Available,
	}
	st := m.status
	m.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	if doneCh != nil {
		select {
		case <-doneCh:
		case <-time.After(3 * time.Second):
		}
	}
	return st
}
