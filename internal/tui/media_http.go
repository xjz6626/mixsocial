package tui

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strings"
	"syscall"
	"time"

	"github.com/xjz6626/mixsocial/internal/domain"
)

type mediaPolicy struct {
	origin  string
	domains []string
}

var mediaPolicies = map[domain.SourceID]mediaPolicy{
	domain.SourceXHS:   {"https://www.xiaohongshu.com/", []string{"xhscdn.com", "xiaohongshu.com"}},
	domain.SourceTieba: {"https://tieba.baidu.com/", []string{"baidu.com", "bdimg.com", "bdstatic.com", "bcebos.com"}},
	domain.SourceZhihu: {"https://www.zhihu.com/", []string{"zhimg.com", "zhihu.com"}},
}

func (p mediaPolicy) allows(u *url.URL) bool {
	if u.Scheme != "https" || u.User != nil || u.Port() != "" && u.Port() != "443" || strings.HasSuffix(u.Host, ":") || len(u.String()) > 8192 {
		return false
	}
	host := strings.ToLower(u.Hostname())
	for _, suffix := range p.domains {
		if host == suffix || strings.HasSuffix(host, "."+suffix) {
			return true
		}
	}
	return false
}

// Control sees the actual resolved socket address, including after DNS changes.
// Use direct connections so an HTTP proxy cannot resolve a different address.
var mediaTransport = &http.Transport{
	DialContext:         (&net.Dialer{Timeout: 10 * time.Second, Control: checkMediaAddress}).DialContext,
	TLSHandshakeTimeout: 10 * time.Second, IdleConnTimeout: 60 * time.Second,
	ForceAttemptHTTP2: true,
}

var globalIPv6 = netip.MustParsePrefix("2000::/3")

var reservedNetworks = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"), netip.MustParsePrefix("100.64.0.0/10"),
	netip.MustParsePrefix("192.0.0.0/24"), netip.MustParsePrefix("192.0.2.0/24"),
	netip.MustParsePrefix("198.18.0.0/15"), netip.MustParsePrefix("198.51.100.0/24"),
	netip.MustParsePrefix("203.0.113.0/24"), netip.MustParsePrefix("240.0.0.0/4"),
	netip.MustParsePrefix("2001::/23"), netip.MustParsePrefix("2001:db8::/32"),
	netip.MustParsePrefix("2002::/16"),
}

func checkMediaAddress(_, address string, _ syscall.RawConn) error {
	dst, err := netip.ParseAddrPort(address)
	if err != nil {
		return err
	}
	ip := dst.Addr().Unmap()
	if !ip.IsGlobalUnicast() || ip.IsPrivate() || ip.Is6() && !globalIPv6.Contains(ip) {
		return fmt.Errorf("禁止访问非公网媒体地址 %s", ip)
	}
	for _, prefix := range reservedNetworks {
		if prefix.Contains(ip) {
			return fmt.Errorf("禁止访问保留媒体地址 %s", ip)
		}
	}
	return nil
}

func (c *mediaCache) fetchImageBytes(ctx context.Context, rawURL string, policy mediaPolicy) ([]byte, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return nil, fmt.Errorf("创建图片请求: %w", err)
	}
	request.Header.Set("User-Agent", "mixsocial/0.3")
	request.Header.Set("Accept", "image/png,image/jpeg,image/webp,image/gif;q=0.9,*/*;q=0.1")
	request.Header.Set("Referer", policy.origin)
	client := http.Client{Transport: c.transport, CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) > 5 || !policy.allows(req.URL) {
			return fmt.Errorf("拒绝媒体重定向")
		}
		req.Header.Set("Referer", policy.origin)
		return nil
	}}
	response, err := client.Do(request)
	if err != nil {
		return nil, fmt.Errorf("下载预览: %w", err)
	}
	defer response.Body.Close()
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		return nil, fmt.Errorf("下载预览: HTTP %d", response.StatusCode)
	}
	if response.ContentLength > maxMediaBytes {
		return nil, fmt.Errorf("图片超过 %d MiB 限制", maxMediaBytes>>20)
	}
	encoded, err := io.ReadAll(io.LimitReader(response.Body, maxMediaBytes+1))
	if err != nil {
		return nil, fmt.Errorf("读取图片: %w", err)
	}
	if len(encoded) > maxMediaBytes {
		return nil, fmt.Errorf("图片超过 %d MiB 限制", maxMediaBytes>>20)
	}
	return encoded, nil
}
