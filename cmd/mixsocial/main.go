package main

import (
	"context"
	"flag"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/xjz6626/mixsocial/internal/sidecar"
	"github.com/xjz6626/mixsocial/internal/source"
	"github.com/xjz6626/mixsocial/internal/source/demo"
	"github.com/xjz6626/mixsocial/internal/source/tieba"
	"github.com/xjz6626/mixsocial/internal/source/xhs"
	"github.com/xjz6626/mixsocial/internal/source/zhihu"
	"github.com/xjz6626/mixsocial/internal/tui"
)

func main() {
	os.Exit(run())
}

func run() int {
	var (
		demoMode      = flag.Bool("demo", false, "use offline demo data only")
		useTieba      = flag.Bool("tieba", true, "enable Baidu Tieba")
		useXHS        = flag.Bool("xhs", true, "enable Xiaohongshu")
		useZhihu      = flag.Bool("zhihu", true, "enable Zhihu")
		forums        = flag.String("tieba-forums", envOr("MIXSOCIAL_TIEBA_FORUMS", ""), "comma-separated Tieba home forums")
		tiebaSession  = flag.String("tieba-session", os.Getenv("MIXSOCIAL_TIEBA_SESSION"), "Tieba session file (user config directory by default)")
		zhihuSession  = flag.String("zhihu-session", os.Getenv("MIXSOCIAL_ZHIHU_SESSION"), "Zhihu session file (user config directory by default)")
		browserPath   = flag.String("browser", os.Getenv("MIXSOCIAL_BROWSER"), "Chromium path for embedded login (auto-detected by default)")
		xhsURL        = flag.String("xhs-endpoint", envOr("MIXSOCIAL_XHS_ENDPOINT", "http://127.0.0.1:18060"), "xiaohongshu-mcp HTTP endpoint")
		xhsToken      = registerToken(flag.CommandLine)
		xhsManaged    = flag.Bool("xhs-managed", true, "automatically start and stop the Xiaohongshu sidecar")
		xhsBinary     = flag.String("xhs-sidecar", os.Getenv("MIXSOCIAL_XHS_SIDECAR"), "path to xiaohongshu-mcp (auto-detected by default)")
		xhsStartup    = flag.Duration("xhs-startup-timeout", 15*time.Minute, "maximum time for first sidecar/browser startup")
		imageProtocol = flag.String("image-protocol", envOr("MIXSOCIAL_IMAGE_PROTOCOL", "auto"), "image protocol: auto, kitty, iterm2, sixel, or blocks")
		timeout       = flag.Duration("timeout", 45*time.Second, "request timeout")
	)
	flag.Parse()
	token := xhsToken()

	var readers []source.Reader
	var managedSidecar *sidecar.Manager
	if *demoMode {
		readers = append(readers, demo.New())
	} else {
		client := &http.Client{Timeout: *timeout}
		if *useTieba {
			sessionPath := strings.TrimSpace(*tiebaSession)
			if sessionPath == "" {
				var pathErr error
				sessionPath, pathErr = statePath("tieba-session.json")
				if pathErr != nil {
					fmt.Fprintf(os.Stderr, "mixsocial: resolve Tieba session path: %v (login will not persist)\n", pathErr)
				}
			}
			readers = append(readers, tieba.New(tieba.Config{
				Client: client, Forums: splitComma(*forums), SessionPath: sessionPath, BrowserPath: *browserPath,
			}))
		}
		if *useXHS {
			sessionPath, logPath, err := xhsPaths()
			config := xhs.Config{
				Client: client, Endpoint: *xhsURL, Token: token, SessionPath: sessionPath,
				GuardSession: *xhsManaged, StartupTimeout: *xhsStartup,
			}
			if *xhsManaged {
				if err == nil {
					managedSidecar, err = sidecar.New(sidecar.Config{
						Endpoint: *xhsURL, Binary: *xhsBinary, Token: token,
						SessionPath: sessionPath, LogPath: logPath,
					})
				}
				if err != nil {
					config.StartSidecar = func(context.Context) error { return err }
				} else {
					config.StartSidecar = managedSidecar.Ensure
				}
			}
			readers = append(readers, xhs.New(config))
		}
		if *useZhihu {
			sessionPath := strings.TrimSpace(*zhihuSession)
			if sessionPath == "" {
				var pathErr error
				sessionPath, pathErr = statePath("zhihu-session.json")
				if pathErr != nil {
					fmt.Fprintf(os.Stderr, "mixsocial: resolve Zhihu session path: %v (login will not persist)\n", pathErr)
				}
			}
			readers = append(readers, zhihu.New(zhihu.Config{Client: client, SessionPath: sessionPath}))
		}
	}
	if len(readers) == 0 {
		fmt.Fprintln(os.Stderr, "mixsocial: no sources enabled")
		return 2
	}
	mixed := source.NewMixed(readers...)
	defer func() {
		// Join any outstanding Ensure call before stopping the owned process.
		if err := mixed.Close(); err != nil {
			fmt.Fprintln(os.Stderr, "mixsocial:", err)
		}
		if managedSidecar != nil {
			if err := managedSidecar.Close(); err != nil {
				fmt.Fprintln(os.Stderr, "mixsocial:", err)
			}
		}
	}()
	model := tui.New(mixed, *timeout)
	if err := model.SetImageProtocol(*imageProtocol); err != nil {
		fmt.Fprintln(os.Stderr, "mixsocial:", err)
		return 2
	}
	program := tea.NewProgram(model, tea.WithOutput(model.TerminalOutput(os.Stdout)), tea.WithAltScreen(), tea.WithMouseCellMotion())
	if _, err := program.Run(); err != nil {
		fmt.Fprintf(os.Stderr, "mixsocial: %v\n", err)
		return 1
	}
	return 0
}

// Resolve the environment only after parsing so flag usage has no secret default.
func registerToken(flags *flag.FlagSet) func() string {
	token := flags.String("xhs-token", "", "optional sidecar bearer token (MIXSOCIAL_XHS_TOKEN)")
	return func() string {
		supplied := false
		flags.Visit(func(f *flag.Flag) {
			if f.Name == "xhs-token" {
				supplied = true
			}
		})
		if supplied {
			return *token
		}
		return os.Getenv("MIXSOCIAL_XHS_TOKEN")
	}
}

func xhsPaths() (sessionPath, logPath string, err error) {
	sessionPath, err = statePath("xhs-session.json")
	if err != nil {
		return "", "", err
	}
	defaultLogPath, err := statePath("xhs-sidecar.log")
	if err != nil {
		return "", "", err
	}
	sessionPath = envOr("MIXSOCIAL_XHS_SESSION", sessionPath)
	logPath = envOr("MIXSOCIAL_XHS_LOG", defaultLogPath)
	return sessionPath, logPath, nil
}

func statePath(name string) (string, error) {
	configDir, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(configDir, "mixsocial", name), nil
}

func splitComma(value string) []string {
	var result []string
	for _, part := range strings.Split(value, ",") {
		if part = strings.TrimSpace(part); part != "" {
			result = append(result, part)
		}
	}
	return result
}

func envOr(name, fallback string) string {
	if value := strings.TrimSpace(os.Getenv(name)); value != "" {
		return value
	}
	return fallback
}
