package tunnel

import (
	"context"
	"errors"
	"io"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type fakeProcess struct {
	stderr io.ReadCloser
	waitFn func() error
	killFn func() error
}

func (f *fakeProcess) Stderr() io.ReadCloser { return f.stderr }
func (f *fakeProcess) Wait() error           { return f.waitFn() }
func (f *fakeProcess) Kill() error {
	if f.killFn != nil {
		return f.killFn()
	}
	return nil
}

func TestQuickTunnelParsesURLAndVerifiesAndStops(t *testing.T) {
	t.Parallel()
	mgr := NewManager("/usr/local/bin/cloudflared")
	mgr.VerifyURL = func(_ context.Context, rawURL string) bool {
		return rawURL == "https://bright-forest-1234.trycloudflare.com"
	}

	var gotArgs []string
	mgr.Starter = func(ctx context.Context, _ string, args []string, _ []string) (Process, error) {
		gotArgs = append([]string(nil), args...)
		pr, pw := io.Pipe()
		go func() {
			_, _ = pw.Write([]byte("INF +----------------------------------+\n"))
			_, _ = pw.Write([]byte("INF |  https://bright-forest-1234.trycloudflare.com  |\n"))
			<-ctx.Done()
			_ = pw.Close()
		}()
		return &fakeProcess{
			stderr: pr,
			waitFn: func() error {
				<-ctx.Done()
				return ctx.Err()
			},
		}, nil
	}

	st, err := mgr.Start(18080, StartOptions{Mode: ModeQuick})
	if err != nil {
		t.Fatalf("Start error: %v", err)
	}
	if !st.Enabled || st.State != "running" || !st.Verified {
		t.Fatalf("unexpected status: %+v", st)
	}
	if st.URL != "https://bright-forest-1234.trycloudflare.com" {
		t.Fatalf("unexpected URL: %q", st.URL)
	}
	if !slices.Contains(gotArgs, "http://127.0.0.1:18080") {
		t.Fatalf("expected workload port 18080 in args: %v", gotArgs)
	}

	stopped := mgr.Stop()
	if stopped.Enabled || stopped.State != "stopped" {
		t.Fatalf("expected stopped status, got %+v", stopped)
	}
}

func TestNamedTunnelPassesTokenViaEnvNeverCLIArgs(t *testing.T) {
	mgr := NewManager("/usr/local/bin/cloudflared")
	mgr.VerifyURL = func(_ context.Context, _ string) bool { return true }

	secretToken := "eyJhIjoiMTIzNDU2Nzg5MCIsInQiOiJhYmNkZWZnaGlqa2xtbm9wIn0="
	var gotArgs, gotEnv []string
	mgr.Starter = func(ctx context.Context, _ string, args []string, extraEnv []string) (Process, error) {
		gotArgs = append([]string(nil), args...)
		gotEnv = append([]string(nil), extraEnv...)
		pr, pw := io.Pipe()
		go func() {
			_, _ = pw.Write([]byte("INF Registered tunnel connection\n"))
			<-ctx.Done()
			_ = pw.Close()
		}()
		return &fakeProcess{
			stderr: pr,
			waitFn: func() error {
				<-ctx.Done()
				return ctx.Err()
			},
		}, nil
	}

	st, err := mgr.Start(18080, StartOptions{
		Mode:         ModeNamed,
		Token:        secretToken,
		CustomDomain: "api.example.com/",
	})
	if err != nil {
		t.Fatalf("Start named error: %v", err)
	}
	defer mgr.Stop()

	for _, a := range gotArgs {
		if strings.Contains(a, secretToken) {
			t.Fatalf("tunnel token leaked into CLI args: %v", gotArgs)
		}
	}
	if !slices.Contains(gotEnv, "TUNNEL_TOKEN="+secretToken) {
		t.Fatalf("expected TUNNEL_TOKEN in extraEnv, got %v", gotEnv)
	}
	if st.URL != "https://api.example.com" || !st.Verified {
		t.Fatalf("unexpected named tunnel status: %+v", st)
	}
}

func TestAutoReconnectRestartsOnUnexpectedExit(t *testing.T) {
	mgr := NewManager("/usr/local/bin/cloudflared")
	mgr.VerifyURL = func(_ context.Context, _ string) bool { return true }

	var launches atomic.Int32
	mgr.Starter = func(ctx context.Context, _ string, _ []string, _ []string) (Process, error) {
		n := launches.Add(1)
		pr, pw := io.Pipe()
		if n == 1 {
			go func() {
				_, _ = pw.Write([]byte("INF https://first-try-1111.trycloudflare.com\n"))
				time.Sleep(30 * time.Millisecond)
				_ = pw.Close()
			}()
			return &fakeProcess{
				stderr: pr,
				waitFn: func() error {
					time.Sleep(40 * time.Millisecond)
					return errors.New("exit status 1")
				},
			}, nil
		}
		go func() {
			_, _ = pw.Write([]byte("INF https://second-try-2222.trycloudflare.com\n"))
			<-ctx.Done()
			_ = pw.Close()
		}()
		return &fakeProcess{
			stderr: pr,
			waitFn: func() error {
				<-ctx.Done()
				return ctx.Err()
			},
		}, nil
	}

	if _, err := mgr.Start(18080, StartOptions{Mode: ModeQuick}); err != nil {
		t.Fatalf("initial start failed: %v", err)
	}
	defer mgr.Stop()

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		st := mgr.Status()
		if st.Restarts >= 1 && st.URL == "https://second-try-2222.trycloudflare.com" && st.State == "running" {
			return
		}
		time.Sleep(30 * time.Millisecond)
	}
	t.Fatalf("tunnel did not auto-reconnect cleanly, final status: %+v", mgr.Status())
}

func TestTunnelValidationRejectsInvalidInputs(t *testing.T) {
	t.Parallel()
	mgr := NewManager("/usr/local/bin/cloudflared")
	cases := []struct {
		port int
		opts StartOptions
		want string
	}{
		{80, StartOptions{Mode: ModeQuick}, "Invalid workload port"},
		{18080, StartOptions{Mode: "invalid"}, "quick or named"},
		{18080, StartOptions{Mode: ModeNamed, Token: "short"}, "valid Cloudflare tunnel token"},
		{18080, StartOptions{Mode: ModeNamed, Token: "eyJhIjoiMTIzNDU2Nzg5MCIsInQiOiJhYmNkZWZnaGlqa2xtbm9wIn0=", CustomDomain: "not a domain!"}, "valid custom domain"},
	}
	for _, tc := range cases {
		if _, err := mgr.Start(tc.port, tc.opts); err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Fatalf("case (%d, %+v): expected %q, got %v", tc.port, tc.opts, tc.want, err)
		}
	}
}

func TestTunnelConcurrentStartStopAndStatus(t *testing.T) {
	t.Parallel()
	mgr := NewManager("/usr/local/bin/cloudflared")
	mgr.VerifyURL = func(_ context.Context, _ string) bool { return true }
	mgr.Starter = func(ctx context.Context, _ string, _ []string, _ []string) (Process, error) {
		pr, pw := io.Pipe()
		go func() {
			_, _ = pw.Write([]byte("INF https://parallel-stress-7777.trycloudflare.com\n"))
			<-ctx.Done()
			_ = pw.Close()
		}()
		return &fakeProcess{
			stderr: pr,
			waitFn: func() error {
				<-ctx.Done()
				return ctx.Err()
			},
		}, nil
	}

	errCh := make(chan error, 12)
	for i := 0; i < 6; i++ {
		go func() {
			_, err := mgr.Start(18080, StartOptions{Mode: ModeQuick})
			if err != nil && !strings.Contains(err.Error(), "Could not start Cloudflare tunnel") {
				errCh <- err
				return
			}
			errCh <- nil
		}()
		go func() {
			_ = mgr.Status()
			_ = mgr.Stop()
			errCh <- nil
		}()
	}
	for i := 0; i < 12; i++ {
		if err := <-errCh; err != nil {
			t.Fatalf("concurrent tunnel op failed: %v", err)
		}
	}
	// After concurrent churn, a clean Start -> Stop must still succeed deterministically.
	st, err := mgr.Start(18080, StartOptions{Mode: ModeQuick})
	if err != nil || !st.Enabled || st.URL == "" {
		t.Fatalf("post-churn Start failed: err=%v status=%+v", err, st)
	}
	_ = mgr.Stop()
	if st := mgr.Status(); st.Enabled && st.State == "running" {
		t.Fatalf("expected stopped after final Stop(), got %+v", st)
	}
}
