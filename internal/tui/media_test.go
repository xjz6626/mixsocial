package tui

import (
	"context"
	"errors"
	"image"
	"net/http"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/xjz6626/mixsocial/internal/domain"
	"github.com/xjz6626/mixsocial/internal/source"
)

func TestMediaPolicyRejectsForeignRequestsAndRedirects(t *testing.T) {
	const allowed = "https://sns.xhscdn.com/a?token=private"
	invalid := []string{
		"http://sns.xhscdn.com/a", "https://evilxhscdn.com/x", "https://xhscdn.com.attacker.test/x",
		"https://u:p@img.xhscdn.com/a", "https://img.xhscdn.com:8443/x", "https://pic.zhimg.com/x",
		"https://127.0.0.1/x", "https://[::1]/x", "https://localhost/x", "https://169.254.169.254/",
	}
	for _, raw := range invalid {
		t.Run(raw, func(t *testing.T) {
			c := newMediaCache()
			c.directory = ""
			calls := 0
			c.transport = mediaRoundTripFunc(func(r *http.Request) (*http.Response, error) {
				calls++
				if r.URL.String() != allowed {
					t.Errorf("unauthorized request %s", r.URL)
				}
				return &http.Response{StatusCode: 302, Header: http.Header{"Location": {raw}}, Body: http.NoBody, Request: r}, nil
			})
			if _, err := c.load(t.Context(), raw, domain.SourceXHS); err == nil || calls != 0 {
				t.Fatalf("initial err=%v calls=%d", err, calls)
			}
			if _, err := c.load(t.Context(), allowed, domain.SourceXHS); err == nil || calls != 1 {
				t.Fatalf("redirect err=%v calls=%d", err, calls)
			}
		})
	}
}

func TestMediaDialPolicy(t *testing.T) {
	for _, address := range []string{"127.0.0.1:443", "10.0.0.1:443", "172.16.1.1:443", "192.168.1.1:443", "100.64.0.1:443", "169.254.169.254:443", "[::1]:443", "[fc00::2]:443", "[fe80::1]:443", "[::ffff:10.0.0.1]:443", "[64:ff9b::a00:1]:443"} {
		if checkMediaAddress("tcp", address, nil) == nil {
			t.Errorf("accepted %s", address)
		}
	}
	for _, address := range []string{"8.8.8.8:443", "[2606:4700:4700::1111]:443"} {
		if err := checkMediaAddress("tcp", address, nil); err != nil {
			t.Error(err)
		}
	}
}

func TestPrefetchUsesProviderOriginAndThumbnailThroughRedirect(t *testing.T) {
	for _, tc := range []struct {
		id           domain.SourceID
		host, origin string
	}{
		{domain.SourceXHS, "img.xhscdn.com", "https://www.xiaohongshu.com/"},
		{domain.SourceTieba, "img.bdimg.com", "https://tieba.baidu.com/"},
		{domain.SourceZhihu, "pic.zhimg.com", "https://www.zhihu.com/"},
	} {
		t.Run(string(tc.id), func(t *testing.T) {
			m := New(source.NewMixed(), time.Second)
			m.mediaCache.directory = ""
			m.beginPagePrefetch(nil)
			encoded := testPNG(t, 12, 6)
			calls := 0
			m.mediaCache.transport = mediaRoundTripFunc(func(r *http.Request) (*http.Response, error) {
				calls++
				if got := r.Header.Get("Referer"); got != tc.origin {
					t.Errorf("referrer = %q", got)
				}
				if r.URL.Path == "/thumb" {
					return &http.Response{StatusCode: 302, Header: http.Header{"Location": {"/cdn"}}, Body: http.NoBody, Request: r}, nil
				}
				if r.URL.Path != "/cdn" {
					t.Errorf("unexpected URL %s", r.URL)
				}
				return imageResponse(r, encoded), nil
			})
			item := topic(tc.id, "a")
			item.Ref.URL = "https://attacker.test/?xsec_token=private"
			item.Media = []domain.Media{{Kind: "image", URL: "https://" + tc.host + "/large", PreviewURL: "https://" + tc.host + "/thumb?signature=private"}}
			m.enqueueDetailMedia(domain.Detail{Item: item})
			cmd := m.startMediaPrefetches()[0]
			msg := cmd().(prefetchMediaMsg)
			if msg.err != nil || calls != 2 {
				t.Fatalf("err=%v calls=%d", msg.err, calls)
			}
		})
	}
}

func TestDecodeBudgetChargesPixelsAndReleasesOnCancellation(t *testing.T) {
	png := testPNG(t, 32, 32)
	if !decodeBudget.TryAcquire(maxMediaPixels - 1023) {
		t.Fatal("budget unavailable")
	}
	defer decodeBudget.Release(maxMediaPixels - 1023)
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Millisecond)
	defer cancel()
	if _, err := decodeImageBytes(ctx, png); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("over-budget decode: %v", err)
	}
	if _, err := decodeImageBytes(t.Context(), testPNG(t, 31, 32)); err != nil {
		t.Fatal(err)
	}
}

func TestMediaCacheConcurrentFlightsAndReplacement(t *testing.T) {
	const raw = "https://img.xhscdn.com/cached"
	encoded := testPNG(t, 16, 16)
	c := newMediaCache()
	c.directory = ""
	var calls atomic.Int32
	c.transport = mediaRoundTripFunc(func(r *http.Request) (*http.Response, error) {
		calls.Add(1)
		return imageResponse(r, encoded), nil
	})
	var wg sync.WaitGroup
	for range 48 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if _, err := c.load(t.Context(), raw, domain.SourceXHS); err != nil {
				t.Error(err)
			}
		}()
	}
	wg.Wait()
	if calls.Load() != 1 {
		t.Fatalf("downloads: %d", calls.Load())
	}
	spec := nativePreviewSpec{columns: 8, rows: 4}
	for i := range 12 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := range 80 {
				if i%3 == 0 {
					c.put(raw, image.NewRGBA(image.Rect(0, 0, 8+j%2, 4)))
					continue
				}
				if _, err := c.renderNative(raw, spec); err != nil {
					t.Error(err)
				}
				c.native(raw, spec)
			}
		}()
	}
	wg.Wait()
	if c.lru.Len() != 1 || c.bytes != c.entries[raw].bytes {
		t.Fatalf("inconsistent accounting %d %d", c.lru.Len(), c.bytes)
	}
}

func TestCanceledMediaOwnerDoesNotPoisonForeground(t *testing.T) {
	const raw = "https://img.xhscdn.com/a"
	c := newMediaCache()
	c.directory = ""
	started := make(chan struct{})
	encoded := testPNG(t, 10, 10)
	c.transport = mediaRoundTripFunc(func(r *http.Request) (*http.Response, error) {
		if source.IsPrefetch(r.Context()) {
			close(started)
			<-r.Context().Done()
			return nil, r.Context().Err()
		}
		return imageResponse(r, encoded), nil
	})
	ctx, cancel := context.WithCancel(source.WithPrefetch(t.Context()))
	defer cancel()
	done := make(chan error, 1)
	go func() { _, err := c.load(ctx, raw, domain.SourceXHS); done <- err }()
	<-started
	cancel()
	if _, err := c.load(t.Context(), raw, domain.SourceXHS); err != nil {
		t.Fatal(err)
	}
	if err := <-done; !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
}
