package tui

import (
	"bytes"
	"context"
	"fmt"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"net/url"
	"strings"
	"time"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
	_ "golang.org/x/image/webp"
	"golang.org/x/sync/semaphore"

	"github.com/xjz6626/mixsocial/internal/domain"
)

const (
	maxMediaPreviews = 9
	maxMediaBytes    = 12 << 20
	maxMediaPixels   = 16_000_000
)

func mergeListMedia(detail *domain.Detail, listItem domain.Item) {
	// Some upstream detail endpoints omit fields already present in the feed.
	// Keep the richer list metadata, notably for unanswered Zhihu questions.
	if detail.Title == "" || detail.Ref.Source == domain.SourceZhihu && detail.Title == "知乎问题" {
		detail.Title = listItem.Title
	}
	if detail.Summary == "" {
		detail.Summary = listItem.Summary
	}
	if detail.Body == "" {
		detail.Body = listItem.Summary
	}
	if detail.Author.Name == "" {
		detail.Author = listItem.Author
	}
	if detail.PublishedAt.IsZero() {
		detail.PublishedAt = listItem.PublishedAt
	}
	if detail.Stats == (domain.Stats{}) {
		detail.Stats = listItem.Stats
	}
	for _, summaryMedia := range listItem.Media {
		merged := false
		for index := range detail.Media {
			media := &detail.Media[index]
			if media.Kind != summaryMedia.Kind {
				continue
			}
			if media.Kind == "video" {
				if media.PreviewURL == "" {
					media.PreviewURL = summaryMedia.PreviewURL
				}
				if media.Duration == 0 {
					media.Duration = summaryMedia.Duration
				}
				merged = true
				break
			}
			if effectivePreviewURL(*media) == effectivePreviewURL(summaryMedia) {
				if media.PreviewURL == "" || media.PreviewURL == media.URL {
					media.PreviewURL = summaryMedia.PreviewURL
				}
				merged = true
				break
			}
		}
		if !merged && effectivePreviewURL(summaryMedia) != "" {
			detail.Media = append(detail.Media, summaryMedia)
		}
	}
}

func mediaSummary(media []domain.Media) string {
	var images, videos int
	for _, item := range media {
		switch item.Kind {
		case "video":
			videos++
		case "image":
			images++
		}
	}
	var parts []string
	if images > 0 {
		parts = append(parts, fmt.Sprintf("▧ %d 图", images))
	}
	if videos > 0 {
		parts = append(parts, fmt.Sprintf("▶ %d 视频", videos))
	}
	return strings.Join(parts, "  ")
}

func (m *Model) prepareMediaLoads() []tea.Cmd {
	ref := m.detail.Ref
	contentWidth := max(24, m.viewport.Width-4)
	seen := make(map[string]bool)
	var commands []tea.Cmd
	queue := func(media domain.Media, width int) {
		if len(commands) >= maxMediaPreviews {
			return
		}
		rawURL := effectivePreviewURL(media)
		spec := m.nativePreviewSpec(width)
		key := rawURL + fmt.Sprintf("\x00%d\x00%d", spec.columns, spec.rows)
		if rawURL == "" || seen[key] {
			return
		}
		seen[key] = true
		if _, cached := m.mediaCache.native(rawURL, spec); cached {
			return
		}
		m.mediaPreviews[rawURL] = mediaPreview{loading: true}
		commands = append(commands, m.loadMediaCmd(ref, rawURL, spec))
	}
	for _, media := range m.detail.Media {
		queue(media, contentWidth)
	}
	for _, comment := range m.detail.Comments {
		for _, media := range comment.Media {
			queue(media, max(20, contentWidth-3))
		}
	}
	return commands
}

func (m Model) loadMediaCmd(ref domain.Ref, rawURL string, spec nativePreviewSpec) tea.Cmd {
	req := m.requestID()
	return func() tea.Msg {
		ctx, cancel := context.WithTimeout(m.foregroundCtx, min(m.timeout, 20*time.Second))
		defer cancel()
		_, err := m.mediaCache.load(ctx, rawURL, ref.Source)
		if err == nil && ctx.Err() == nil {
			_, err = m.mediaCache.renderNative(rawURL, spec)
		}
		return mediaLoadedMsg{layout: m.layout, request: req, ref: ref, url: rawURL, err: err}
	}
}

// Charge the full source raster until downscaling completes. The combined
// budget covers 16 MP (122 MiB at 8 bytes/pixel) across all cache instances.
var decodeBudget = semaphore.NewWeighted(maxMediaPixels)

func decodeImageBytes(ctx context.Context, encoded []byte) (image.Image, error) {
	config, _, err := image.DecodeConfig(bytes.NewReader(encoded))
	if err != nil {
		return nil, fmt.Errorf("不支持的图片格式: %w", err)
	}
	if config.Width <= 0 || config.Height <= 0 || config.Width > maxMediaPixels/config.Height {
		return nil, fmt.Errorf("图片尺寸过大: %d×%d", config.Width, config.Height)
	}
	pixels := int64(config.Width) * int64(config.Height)
	if err := decodeBudget.Acquire(ctx, pixels); err != nil {
		return nil, err
	}
	defer decodeBudget.Release(pixels)
	img, _, err := image.Decode(bytes.NewReader(encoded))
	if err != nil {
		return nil, fmt.Errorf("解码图片: %w", err)
	}
	return scaleTerminalImage(img, mediaDecodeSize, mediaDecodeSize), nil
}

func (m Model) renderMedia(media domain.Media, index, width int) string {
	kind := "图片"
	if media.Kind == "video" {
		kind = "视频"
	}
	metadata := []string{fmt.Sprintf("%s %d", kind, index+1)}
	if media.Width > 0 && media.Height > 0 {
		metadata = append(metadata, fmt.Sprintf("%d×%d", media.Width, media.Height))
	}
	if media.Duration > 0 {
		metadata = append(metadata, formatMediaDuration(media.Duration))
	}
	if media.Format != "" {
		metadata = append(metadata, truncate(media.Format, 24))
	}
	parts := []string{lipgloss.NewStyle().Foreground(mutedColor).Render(strings.Join(metadata, " · "))}
	previewURL := effectivePreviewURL(media)
	if previewURL != "" {
		preview, known := m.mediaPreviews[previewURL]
		spec := m.nativePreviewSpec(width)
		native, cached := m.mediaCache.native(previewURL, spec)
		if !cached && media.PreviewURL != "" && media.PreviewURL != previewURL {
			native, cached = m.mediaCache.native(media.PreviewURL, spec)
		}
		switch {
		case cached:
			parts = append(parts, native.display)
			if native.transmit != "" {
				m.kitty.queue(native)
			}
		case known && preview.error != "":
			parts = append(parts, lipgloss.NewStyle().Foreground(errorColor).Render("预览加载失败: "+truncate(preview.error, max(20, width-8))))
		case known && preview.loading:
			parts = append(parts, lipgloss.NewStyle().Foreground(mutedColor).Render("正在加载预览…"))
		default:
			parts = append(parts, lipgloss.NewStyle().Foreground(mutedColor).Render(fmt.Sprintf("预览未自动加载（每篇最多 %d 项）", maxMediaPreviews)))
		}
	}
	linkURL := media.URL
	linkLabel := "原图"
	if media.Kind == "video" {
		linkLabel = "视频流"
		if linkURL == "" {
			parts = append(parts, lipgloss.NewStyle().Foreground(mutedColor).Render("视频流地址未返回，仅显示封面"))
		}
	}
	if safe := safeHTTPURL(linkURL); safe != "" {
		label := terminalLink(linkLabel, safe)
		parts = append(parts, lipgloss.NewStyle().Foreground(mutedColor).Render(label+"  "+truncate(safe, max(24, width-8))))
	}
	return strings.Join(parts, "\n")
}

func effectivePreviewURL(media domain.Media) string {
	// Image URLs represent the full-size asset; PreviewURL is primarily a
	// video cover or a list-card fallback. Prefer the original whenever the
	// source exposes one.
	if media.Kind == "image" && media.URL != "" {
		return media.URL
	}
	if media.PreviewURL != "" {
		return media.PreviewURL
	}
	if media.Kind == "image" {
		return media.URL
	}
	return ""
}

func (m Model) nativePreviewSpec(width int) nativePreviewSpec {
	columns, rows := min(64, max(12, width)), 18
	if m.imageConfig.protocol == imageProtocolBlocks {
		columns, rows = min(96, max(12, width)), 28
	}
	return nativePreviewSpec{
		config:  m.imageConfig,
		columns: columns,
		rows:    rows,
	}
}

func formatMediaDuration(duration time.Duration) string {
	duration = duration.Round(time.Second)
	if duration < time.Minute {
		return fmt.Sprintf("%d 秒", max(1, int(duration.Seconds())))
	}
	return fmt.Sprintf("%d:%02d", int(duration.Minutes()), int(duration.Seconds())%60)
}

func parseHTTPURL(rawURL string) *url.URL {
	if strings.ContainsAny(rawURL, "\x00\x1b\r\n") {
		return nil
	}
	parsed, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil || parsed.Host == "" || (parsed.Scheme != "http" && parsed.Scheme != "https") {
		return nil
	}
	return parsed
}

func safeHTTPURL(rawURL string) string {
	if parsed := parseHTTPURL(rawURL); parsed != nil {
		return parsed.String()
	}
	return ""
}

func terminalLink(label, rawURL string) string {
	if safeHTTPURL(rawURL) == "" {
		return label
	}
	return "\x1b]8;;" + rawURL + "\x1b\\" + label + "\x1b]8;;\x1b\\"
}

// renderTerminalImage produces a portable true-color half-block preview. It
// does not depend on Kitty/iTerm/Sixel support, so it also works over SSH and
// inside common terminal multiplexers.
func renderTerminalImage(img image.Image, maxWidth, maxRows int) string {
	if img == nil || maxWidth < 1 || maxRows < 1 {
		return ""
	}
	bounds := img.Bounds()
	if bounds.Empty() {
		return ""
	}
	targetWidth := min(bounds.Dx(), maxWidth)
	targetRows := max(1, (bounds.Dy()*targetWidth+bounds.Dx()*2-1)/(bounds.Dx()*2))
	if targetRows > maxRows {
		targetRows = maxRows
		targetWidth = max(1, min(targetWidth, targetRows*2*bounds.Dx()/bounds.Dy()))
	}
	sampled := resizeTerminalImage(img, targetWidth, targetRows*2)
	bounds = sampled.Bounds()
	var output strings.Builder
	for row := 0; row < targetRows; row++ {
		for x := 0; x < targetWidth; x++ {
			sourceX := bounds.Min.X + x
			topY := bounds.Min.Y + row*2
			bottomY := topY + 1
			tr, tg, tb := terminalRGB(sampled.At(sourceX, topY))
			br, bg, bb := terminalRGB(sampled.At(sourceX, bottomY))
			fmt.Fprintf(&output, "\x1b[38;2;%d;%d;%dm\x1b[48;2;%d;%d;%dm▀", tr, tg, tb, br, bg, bb)
		}
		output.WriteString("\x1b[0m")
		if row+1 < targetRows {
			output.WriteByte('\n')
		}
	}
	return output.String()
}

func terminalRGB(value interface{ RGBA() (r, g, b, a uint32) }) (uint8, uint8, uint8) {
	r, g, b, a := value.RGBA()
	// RGBA returns alpha-premultiplied channels. Composite transparent pixels
	// over white so logos and screenshots remain visible in both light and dark terminals.
	r += 0xffff - a
	g += 0xffff - a
	b += 0xffff - a
	return uint8(min(uint32(0xffff), r) >> 8), uint8(min(uint32(0xffff), g) >> 8), uint8(min(uint32(0xffff), b) >> 8)
}

type mediaLoadedMsg struct {
	ref     domain.Ref
	url     string
	request requestID
	layout  int
	err     error
}

type mediaPreview struct {
	error   string
	loading bool
}

func (m Model) receiveMedia(msg mediaLoadedMsg) (tea.Model, tea.Cmd) {
	if msg.request != m.requestID() || m.mode != detailView || m.detail.Ref != msg.ref || msg.layout != m.layout {
		return m, nil
	}
	preview := mediaPreview{}
	if msg.err != nil {
		preview.error = msg.err.Error()
		m.mediaFailed++
	}
	m.mediaPreviews[msg.url] = preview
	m.mediaLoading = max(0, m.mediaLoading-1)
	if m.mediaLoading == 0 {
		if m.mediaFailed > 0 {
			m.status = fmt.Sprintf("详情已载入，%d 项媒体预览失败", m.mediaFailed)
		} else {
			m.status = "详情和媒体已载入"
		}
	} else {
		m.status = fmt.Sprintf("正在加载媒体，剩余 %d 项…", m.mediaLoading)
	}
	m.updateMediaBlocks(msg.url)
	return m, nil
}
