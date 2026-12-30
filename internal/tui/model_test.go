package tui

import (
	"bytes"
	"context"
	"errors"
	"image"
	"image/color"
	"image/png"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/charmbracelet/bubbles/textinput"
	tea "github.com/charmbracelet/bubbletea"
	qrcode "github.com/skip2/go-qrcode"

	"github.com/xjz6626/mixsocial/internal/domain"
	"github.com/xjz6626/mixsocial/internal/source"
	"github.com/xjz6626/mixsocial/internal/source/demo"
	"github.com/xjz6626/mixsocial/internal/source/xhs"
)

type authDemo struct {
	*demo.Provider
	image []byte
}

type mediaRoundTripFunc func(*http.Request) (*http.Response, error)

func (f mediaRoundTripFunc) RoundTrip(request *http.Request) (*http.Response, error) {
	return f(request)
}

type credentialDemo struct {
	*demo.Provider
	credential string
	id         domain.SourceID
}

func (a *credentialDemo) ID() domain.SourceID {
	if a.id != "" {
		return a.id
	}
	return domain.SourceTieba
}
func (a *credentialDemo) Name() string { return "test credential source" }
func (a *credentialDemo) LoginStatus(context.Context) (source.LoginStatus, error) {
	return source.LoginStatus{LoggedIn: a.credential != "", Username: "bob"}, nil
}
func (a *credentialDemo) LoginWithCredential(_ context.Context, credential string) (source.LoginStatus, error) {
	a.credential = credential
	return source.LoginStatus{LoggedIn: true, Username: "bob", UserID: "42"}, nil
}

func (a authDemo) ID() domain.SourceID { return domain.SourceXHS }
func (a authDemo) Name() string        { return "test xhs" }
func (a authDemo) LoginQRCode(context.Context) (source.LoginChallenge, error) {
	return source.LoginChallenge{Image: a.image, Timeout: time.Minute}, nil
}
func (a authDemo) LoginStatus(context.Context) (source.LoginStatus, error) {
	return source.LoginStatus{LoggedIn: true, Username: "alice"}, nil
}

func TestModelLoadsAndOpensDemo(t *testing.T) {
	model := New(source.NewMixed(demo.New()), time.Second)
	message := model.Init()().(pageMsg)
	updated, _ := model.Update(message)
	model = updated.(Model)
	if len(model.items) != 2 {
		t.Fatalf("items = %d", len(model.items))
	}
	updated, command := model.Update(tea.KeyMsg{Type: tea.KeyEnter})
	model = updated.(Model)
	if command == nil {
		t.Fatal("enter did not request detail")
	}
	updated, _ = model.Update(command())
	model = updated.(Model)
	if model.mode != detailView || model.detail == nil {
		t.Fatal("detail was not opened")
	}
}

func TestSearchInput(t *testing.T) {
	model := New(source.NewMixed(demo.New()), time.Second)
	updated, _ := model.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'/'}})
	model = updated.(Model)
	if model.inputMode != inputSearch {
		t.Fatal("search input did not focus")
	}
}

func TestRenderQRCode(t *testing.T) {
	img := image.NewGray(image.Rect(0, 0, 29, 29))
	var encoded bytes.Buffer
	if err := png.Encode(&encoded, img); err != nil {
		t.Fatal(err)
	}
	rendered, err := renderQRCode(encoded.Bytes(), 29)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(rendered, "\x1b[40m") {
		t.Fatalf("QR output did not contain dark cells: %q", rendered)
	}
}

func TestRenderQRCodeRegeneratesScannableGrid(t *testing.T) {
	encoded, err := qrcode.Encode("https://example.test/login?token=terminal-qr", qrcode.Medium, 128)
	if err != nil {
		t.Fatal(err)
	}
	rendered, err := renderQRCode(encoded, 75)
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(rendered, "\n")
	if len(lines) < 13 {
		t.Fatalf("regenerated QR is too short: %d lines", len(lines))
	}
	if !strings.HasPrefix(lines[0], "\x1b[47m ") || strings.Contains(lines[0], "\x1b[40m") {
		t.Fatalf("regenerated QR is missing its white quiet zone: %q", lines[0])
	}
}

func TestRenderQRCodeRecoversImageWithoutQuietZone(t *testing.T) {
	encoded, err := qrcode.Encode("https://example.test/qr/no-margin", qrcode.Low, 128)
	if err != nil {
		t.Fatal(err)
	}
	img, err := png.Decode(bytes.NewReader(encoded))
	if err != nil {
		t.Fatal(err)
	}
	bounds := img.Bounds()
	dark := image.Rect(bounds.Max.X, bounds.Max.Y, bounds.Min.X, bounds.Min.Y)
	for y := bounds.Min.Y; y < bounds.Max.Y; y++ {
		for x := bounds.Min.X; x < bounds.Max.X; x++ {
			r, g, b, _ := img.At(x, y).RGBA()
			if r+g+b < 3*0x8000 {
				if dark.Empty() {
					dark = image.Rect(x, y, x+1, y+1)
				} else {
					dark = dark.Union(image.Rect(x, y, x+1, y+1))
				}
			}
		}
	}
	if dark.Empty() {
		t.Fatal("test QR contains no dark modules")
	}
	var cropped bytes.Buffer
	if err := png.Encode(&cropped, img.(interface {
		SubImage(image.Rectangle) image.Image
	}).SubImage(dark)); err != nil {
		t.Fatal(err)
	}
	rendered, err := renderQRCode(cropped.Bytes(), 75)
	if err != nil {
		t.Fatal(err)
	}
	first := strings.Split(rendered, "\n")[0]
	if !strings.HasPrefix(first, "\x1b[47m ") || strings.Contains(first, "\x1b[40m") {
		t.Fatalf("recovered QR is missing its quiet zone: %q", first)
	}
}

func TestRenderQRCodeUsesCompactBrailleWhenTerminalIsShort(t *testing.T) {
	encoded, err := qrcode.Encode(strings.Repeat("compact-terminal-login-token-", 8), qrcode.Low, 256)
	if err != nil {
		t.Fatal(err)
	}
	rendered, err := renderQRCode(encoded, 75, 18)
	if err != nil {
		t.Fatal(err)
	}
	if lines := strings.Count(rendered, "\n") + 1; lines > 18 {
		t.Fatalf("compact QR uses %d rows", lines)
	}
	if !strings.ContainsAny(rendered, "⣿⠿⣶⣤⡀") {
		t.Fatalf("compact QR did not use braille cells: %q", rendered)
	}
}

func TestEmbeddedLoginFlow(t *testing.T) {
	img := image.NewGray(image.Rect(0, 0, 29, 29))
	var encoded bytes.Buffer
	if err := png.Encode(&encoded, img); err != nil {
		t.Fatal(err)
	}
	model := New(source.NewMixed(authDemo{Provider: demo.New(), image: encoded.Bytes()}), time.Second)
	model.filterIndex = 1
	updated, _ := model.Update(tea.WindowSizeMsg{Width: 80, Height: 30})
	model = updated.(Model)
	updated, command := model.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'L'}})
	model = updated.(Model)
	if command == nil {
		t.Fatal("login key did not request a QR code")
	}
	updated, poll := model.Update(command())
	model = updated.(Model)
	if model.mode != loginView || model.loginQR == nil || model.loginFrame == "" || poll == nil {
		t.Fatalf("login view was not opened: %+v", model)
	}
	updated, refresh := model.Update(model.loginStatusCmd()())
	model = updated.(Model)
	if model.mode != listView || !strings.Contains(model.status, "alice") || refresh == nil {
		t.Fatalf("successful login was not applied: %+v", model)
	}
}

func TestTiebaCredentialLoginIsMasked(t *testing.T) {
	provider := &credentialDemo{Provider: demo.New()}
	model := New(source.NewMixed(provider), time.Second)
	model.filterIndex = 1
	updated, command := model.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'L'}})
	model = updated.(Model)
	if command == nil || model.inputMode != inputTiebaCredential || model.input.EchoMode != textinput.EchoPassword {
		t.Fatalf("Tieba credential input was not opened and masked: %+v", model)
	}
	credential := strings.Repeat("x", 192)
	model.input.SetValue(credential)
	updated, login := model.Update(tea.KeyMsg{Type: tea.KeyEnter})
	model = updated.(Model)
	if login == nil {
		t.Fatal("credential was not submitted")
	}
	updated, refresh := model.Update(login())
	model = updated.(Model)
	if provider.credential != credential || !strings.Contains(model.status, "bob") || refresh == nil {
		t.Fatalf("credential login was not applied: status=%q credential=%q", model.status, provider.credential)
	}
}

func TestZhihuCredentialLoginIsMasked(t *testing.T) {
	provider := &credentialDemo{Provider: demo.New(), id: domain.SourceZhihu}
	model := New(source.NewMixed(provider), time.Second)
	model.filterIndex = 1
	updated, command := model.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'C'}})
	model = updated.(Model)
	if command == nil || model.inputMode != inputZhihuCredential || model.input.EchoMode != textinput.EchoPassword {
		t.Fatalf("Zhihu credential input was not opened and masked: %+v", model)
	}
	cookie := "z_c0=zc; _xsrf=xs; d_c0=dc"
	model.input.SetValue(cookie)
	updated, login := model.Update(tea.KeyMsg{Type: tea.KeyEnter})
	model = updated.(Model)
	if login == nil {
		t.Fatal("Zhihu credential was not submitted")
	}
	updated, refresh := model.Update(login())
	model = updated.(Model)
	if provider.credential != cookie || !strings.Contains(model.status, "知乎登录成功") || refresh == nil {
		t.Fatalf("Zhihu credential login was not applied: status=%q credential=%q", model.status, provider.credential)
	}
}

func TestSourceSpecificLoginHelp(t *testing.T) {
	provider := &credentialDemo{Provider: demo.New()}
	xhs := authDemo{Provider: demo.New()}
	zhihu := &credentialDemo{Provider: demo.New(), id: domain.SourceZhihu}
	model := New(source.NewMixed(provider, xhs, zhihu), time.Second)
	model.filterIndex = 1
	if help := model.listHelp(); !strings.Contains(help, "贴吧扫码") || !strings.Contains(help, "BDUSS") {
		t.Fatalf("Tieba help = %q", help)
	}
	model.filterIndex = 2
	if help := model.listHelp(); !strings.Contains(help, "小红书扫码") || strings.Contains(help, "BDUSS") {
		t.Fatalf("XHS help = %q", help)
	}
	model.filterIndex = 3
	if help := model.listHelp(); !strings.Contains(help, "知乎扫码") || !strings.Contains(help, "Cookie") || strings.Contains(help, "BDUSS") {
		t.Fatalf("Zhihu help = %q", help)
	}
}

func TestLoginPressedDuringSourceSwitchIsQueuedForNewSource(t *testing.T) {
	img := image.NewGray(image.Rect(0, 0, 29, 29))
	var encoded bytes.Buffer
	if err := png.Encode(&encoded, img); err != nil {
		t.Fatal(err)
	}
	tiebaProvider := &credentialDemo{Provider: demo.New()}
	xhsProvider := authDemo{Provider: demo.New(), image: encoded.Bytes()}
	model := New(source.NewMixed(tiebaProvider, xhsProvider), time.Second)
	model.filterIndex = 1
	model.busy = true

	updated, load := model.Update(tea.KeyMsg{Type: tea.KeyTab})
	model = updated.(Model)
	if model.filterIndex != 2 || load == nil || !model.busy {
		t.Fatalf("source switch was not dispatched: %+v", model)
	}
	updated, _ = model.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'L'}})
	model = updated.(Model)
	if !model.loginAfterBusy {
		t.Fatal("login was not queued while source was loading")
	}
	updated, command := model.Update(load())
	model = updated.(Model)
	if command == nil || model.loginSource != domain.SourceXHS {
		t.Fatalf("queued login target = %q, command nil = %v", model.loginSource, command == nil)
	}
	message := command()
	if _, ok := message.(loginQRMsg); !ok {
		t.Fatalf("queued command returned %T", message)
	}
}

func TestChannelKeys(t *testing.T) {
	model := New(source.NewMixed(demo.New()), time.Second)
	updated, command := model.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'2'}})
	model = updated.(Model)
	if model.currentChannel() != source.ChannelHot || command == nil {
		t.Fatalf("hot channel was not selected: %+v", model)
	}
	updated, _ = model.Update(command())
	model = updated.(Model)
	if len(model.items) == 0 || !strings.Contains(strings.Join(model.notices, " "), "热榜") {
		t.Fatalf("hot channel did not load: %+v", model)
	}
}

func TestRenderListLeavesBlankLineBetweenTopics(t *testing.T) {
	model := New(source.NewMixed(demo.New()), time.Second)
	model.items = []domain.Item{
		{Ref: domain.Ref{Source: domain.SourceTieba, ID: "1"}, Title: "first"},
		{Ref: domain.Ref{Source: domain.SourceXHS, ID: "2"}, Title: "second"},
	}
	model.width, model.height = 80, 30
	rendered := model.renderList()
	first := strings.Index(rendered, "first")
	second := strings.Index(rendered, "second")
	hasBlankLine := false
	between := ""
	if first >= 0 && second > first {
		between = rendered[first:second]
		for _, line := range strings.Split(between, "\n") {
			if strings.TrimSpace(line) == "" {
				hasBlankLine = true
				break
			}
		}
	}
	if !hasBlankLine {
		t.Fatalf("topics do not have a blank separator: %q", between)
	}
}

func TestDownloadAndRenderMediaPreview(t *testing.T) {
	img := image.NewNRGBA(image.Rect(0, 0, 8, 4))
	for y := 0; y < 4; y++ {
		for x := 0; x < 8; x++ {
			img.Set(x, y, color.NRGBA{R: uint8(x * 24), G: uint8(y * 50), B: 90, A: 255})
		}
	}
	var encoded bytes.Buffer
	if err := png.Encode(&encoded, img); err != nil {
		t.Fatal(err)
	}
	cache := newMediaCache()
	cache.directory = ""
	cache.transport = mediaRoundTripFunc(func(request *http.Request) (*http.Response, error) {
		if request.Header.Get("Accept") == "" || request.Header.Get("User-Agent") == "" {
			t.Error("media request is missing headers")
		}
		if got := request.Header.Get("Referer"); got != "https://www.xiaohongshu.com/" {
			t.Errorf("media Referer = %q", got)
		}
		return &http.Response{
			StatusCode: http.StatusOK,
			Header:     http.Header{"Content-Type": []string{"image/png"}},
			Body:       io.NopCloser(bytes.NewReader(encoded.Bytes())),
			Request:    request,
		}, nil
	})

	model := New(source.NewMixed(), time.Second)
	model.mediaCache = cache
	ref := domain.Ref{Source: domain.SourceXHS, URL: "https://www.xiaohongshu.com/explore/n1?xsec_token=secret&other=value#fragment"}
	const raw = "https://img.xhscdn.com/preview.png"
	msg := model.loadMediaCmd(ref, raw, model.nativePreviewSpec(8))().(mediaLoadedMsg)
	loaded, _ := cache.get(raw)
	err := msg.err
	if err != nil {
		t.Fatal(err)
	}
	rendered := renderTerminalImage(loaded, 8, 2)
	if !strings.Contains(rendered, "\x1b[38;2;") || strings.Count(rendered, "\n")+1 > 2 {
		t.Fatalf("unexpected terminal preview: %q", rendered)
	}
}

func TestMergeListMediaAddsVideoCoverToDetailStream(t *testing.T) {
	detail := domain.Detail{Item: domain.Item{Media: []domain.Media{{Kind: "video", URL: "https://video.example/stream.mp4"}}}}
	listItem := domain.Item{Media: []domain.Media{{Kind: "video", PreviewURL: "https://img.example/cover.webp", Duration: 9 * time.Second}}}
	mergeListMedia(&detail, listItem)
	if len(detail.Media) != 1 || detail.Media[0].PreviewURL != "https://img.example/cover.webp" || detail.Media[0].Duration != 9*time.Second {
		t.Fatalf("video cover was not merged: %+v", detail.Media)
	}
}

func TestSidecarStartupDoesNotBlockMixedFeedAndRetriesIndependently(t *testing.T) {
	results := make(chan error, 2)
	start := func(ctx context.Context) error {
		select {
		case err := <-results:
			return err
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	client := &http.Client{Transport: mediaRoundTripFunc(func(r *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(
			`{"success":true,"data":{"feeds":[{"id":"ready"}]}}`))}, nil
	})}
	provider := xhs.New(xhs.Config{Client: client, StartSidecar: start, StartupTimeout: 5 * time.Second})
	mixed := source.NewMixed(demo.New(), provider)
	defer mixed.Close()
	model := New(mixed, time.Second)
	model.resize(120, 40)
	commands := model.Init()().(tea.BatchMsg)
	updated, _ := model.Update(commands[0]())
	model = updated.(Model)
	if len(model.items) != 2 || model.busy || !strings.Contains(model.View(), "小红书(启动中)") {
		t.Fatalf("pending startup blocked demo: %s", model.View())
	}
	results <- errors.New("browser failed")
	updated, _ = model.Update(commands[1]())
	model = updated.(Model)
	if !strings.Contains(model.View(), "小红书(失败)") || !strings.Contains(model.View(), "browser failed") {
		t.Fatalf("missing startup failure: %s", model.View())
	}
	updated, load := model.Update(tea.KeyMsg{Type: tea.KeyShiftTab})
	updated, _ = updated.Update(load())
	updated, retry := updated.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'r'}})
	model = updated.(Model)
	if retry == nil || model.busy || !strings.Contains(model.View(), "小红书(启动中)") {
		t.Fatalf("retry blocked UI: %s", model.View())
	}
	results <- nil
	updated, load = model.Update(retry())
	if load == nil {
		t.Fatal("retry did not reload selected source")
	}
	updated, _ = updated.Update(load())
	model = updated.(Model)
	if !strings.Contains(model.View(), "小红书(就绪)") || len(model.items) != 1 || model.items[0].Ref.ID != "ready" {
		t.Fatalf("unexpected feed after retry: %s", model.View())
	}
}
