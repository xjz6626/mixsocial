package tui

import (
	"bytes"
	"image"
	"io"
	"strings"
	"testing"
	"time"

	qrcode "github.com/skip2/go-qrcode"

	"github.com/xjz6626/mixsocial/internal/domain"
	"github.com/xjz6626/mixsocial/internal/source"
)

func renderFixture(n int) Model {
	m := New(source.NewMixed(), time.Second)
	m.resize(100, 32)
	item := topic(domain.SourceZhihu, "example")
	d := domain.Detail{Item: item, Body: strings.Repeat("detail text ", 120), Comments: make([]domain.Comment, n)}
	for i := range d.Comments {
		d.Comments[i].Body = strings.Repeat("comment ", 12)
	}
	m.openDetail(d, item)
	return m
}

func TestDetailInvalidatesOnlyAffectedBlocks(t *testing.T) {
	m := renderFixture(10)
	v := &m.viewport
	body, first, last := &v.blocks[2][0], &v.blocks[v.commentStart][0], &v.blocks[v.commentStart+9][0]
	m.selectComment(1)
	if body != &v.blocks[2][0] || first == &v.blocks[v.commentStart][0] || last != &v.blocks[v.commentStart+9][0] {
		t.Fatal("wrong comment invalidation")
	}
	const raw = "https://pic.zhimg.com/test"
	m.detail.Media = []domain.Media{{Kind: "image", URL: raw}}
	m.prepareDetail()
	body, first = &v.blocks[2][0], &v.blocks[v.commentStart][0]
	send(&m, mediaLoadedMsg{request: m.requestID(), layout: m.layout, ref: m.detail.Ref, url: raw, err: io.ErrUnexpectedEOF})
	if body != &v.blocks[2][0] || first != &v.blocks[v.commentStart][0] || !strings.Contains(strings.Join(v.blocks[v.mediaStart], ""), "预览加载失败") {
		t.Fatal("wrong media invalidation")
	}
}

func kittyFixture(t testing.TB) (Model, nativeImagePreview) {
	t.Helper()
	m := New(source.NewMixed(), time.Second)
	m.resize(100, 36)
	m.imageConfig = terminalImageConfig{protocol: imageProtocolKitty}
	const raw = "https://pic.zhimg.com/kitty.png"
	m.mediaCache.put(raw, image.NewNRGBA(image.Rect(0, 0, 100, 60)))
	preview, err := m.mediaCache.renderNative(raw, m.nativePreviewSpec(92))
	if err != nil {
		t.Fatal(err)
	}
	item := topic(domain.SourceZhihu, "kitty")
	item.Media = []domain.Media{{Kind: "image", URL: raw}}
	m.openDetail(domain.Detail{Item: item}, item)
	return m, preview
}

func TestKittyTransmitsOnceAfterCoalescedFrames(t *testing.T) {
	m, p := kittyFixture(t)
	var out bytes.Buffer
	for range 3 {
		if strings.Contains(m.View(), p.transmit) {
			t.Fatal("payload in frame")
		}
		m.syncDetail()
	}
	if err := m.kitty.flush(&out); err != nil {
		t.Fatal(err)
	}
	if out.String() != p.transmit {
		t.Fatal("missing or duplicated payload")
	}
	out.Reset()
	m.syncDetail()
	if err := m.kitty.flush(&out); err != nil || out.Len() != 0 {
		t.Fatal("resent placement")
	}
}

func BenchmarkDetailRendering(b *testing.B) {
	m := renderFixture(500)
	b.ReportAllocs()
	b.ResetTimer()
	for i := range b.N {
		m.selectComment((i + 1) % 2)
		_ = m.View()
	}
}

func BenchmarkQRRenderingCache(b *testing.B) {
	raw, err := qrcode.Encode("https://example.test/login?qr=cached", qrcode.Low, 128)
	if err != nil {
		b.Fatal(err)
	}
	m := New(source.NewMixed(), time.Second)
	m.resize(100, 40)
	qr, err := decodeQR(b.Context(), raw)
	if err != nil {
		b.Fatal(err)
	}
	m.loginQR = &qr
	m.formatLoginQR()
	m.loginExpiresAt = time.Now().Add(time.Minute)
	b.ReportAllocs()
	b.ResetTimer()
	for range b.N {
		_ = m.renderLogin()
	}
}

func BenchmarkKittyPayloadReuse(b *testing.B) {
	m, p := kittyFixture(b)
	if err := m.kitty.flush(io.Discard); err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for range b.N {
		m.kitty.queue(p)
		if err := m.kitty.flush(io.Discard); err != nil {
			b.Fatal(err)
		}
	}
}

func TestDetailScrollReachesCommentAfterLongURL(t *testing.T) {
	v := detailViewport{Width: 36, Height: 5}
	v.add("原文: https://www.xiaohongshu.com/explore/note?xsec_token=" + strings.Repeat("abc", 60))
	v.add("last comment")
	if v.lines <= v.Height {
		t.Fatalf("wrapped URL missing from scroll range: %d lines", v.lines)
	}
	v.scroll(v.lines)
	if view := v.View(); !strings.Contains(view, "last comment") || strings.Count(view, "\n")+1 != v.Height {
		t.Fatalf("bottom of %dx%d viewport at row %d of %d: %q", v.Width, v.Height, v.YOffset, v.lines, view)
	}
}
