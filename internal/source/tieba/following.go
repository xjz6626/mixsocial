package tieba

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"time"
)

// A session owns one entry, including its in-flight request. Detaching it
// invalidates the cache without letting an old fetch repopulate it.
type forumDirectory struct {
	ready   chan struct{}
	cancel  context.CancelFunc
	waiters int
	expires time.Time
	names   []string
	err     error
}

// Caller holds sessionMu. Stop fetching subsequent directory pages as well.
func (p *Provider) invalidateDirectoryLocked() {
	if entry := p.directory; entry != nil && entry.cancel != nil {
		entry.cancel()
	}
	p.directory = nil
}

func (p *Provider) followedForumNames(ctx context.Context) ([]string, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	p.sessionMu.Lock()
	session := p.session
	if p.sessionErr != nil || session.BDUSS == "" {
		err := p.sessionErr
		p.sessionMu.Unlock()
		if err == nil {
			err = fmt.Errorf("贴吧尚未登录")
		}
		return nil, err
	}
	entry := p.directory
	if entry != nil && time.Now().Before(entry.expires) {
		p.sessionMu.Unlock()
		return slices.Clone(entry.names), entry.err
	}
	if entry == nil || !entry.expires.IsZero() {
		// The session owns the fetch. Each caller has its own wait deadline.
		fetchCtx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
		entry = &forumDirectory{ready: make(chan struct{}), cancel: cancel}
		p.directory = entry
		go p.loadDirectory(fetchCtx, session, entry)
	}
	entry.waiters++
	p.sessionMu.Unlock()

	select {
	case <-ctx.Done():
		p.sessionMu.Lock()
		entry.waiters--
		if entry.waiters == 0 && p.directory == entry && entry.cancel != nil {
			p.invalidateDirectoryLocked()
		}
		p.sessionMu.Unlock()
		return nil, ctx.Err()
	case <-entry.ready:
		return slices.Clone(entry.names), entry.err
	}
}

func (p *Provider) loadDirectory(ctx context.Context, session sessionData, entry *forumDirectory) {
	names, err := p.fetchForumNames(ctx, session)
	p.sessionMu.Lock()
	defer p.sessionMu.Unlock()
	entry.cancel()
	entry.cancel = nil
	if p.directory != entry {
		names, err = nil, context.Canceled
	} else if err != nil {
		p.directory = nil
	} else {
		entry.expires = time.Now().Add(5 * time.Minute)
	}
	entry.names, entry.err = names, err
	close(entry.ready)
}

func (p *Provider) fetchForumNames(ctx context.Context, session sessionData) ([]string, error) {
	names := make([]string, 0, 200)
	seen := make(map[string]struct{}, 200)
	const maxPages = 25 // 5,000 forums, above TiebaLite's documented 3,000+ use case.
	for pageNumber := 1; pageNumber <= maxPages; pageNumber++ {
		values := url.Values{
			"tbs":       []string{session.TBS},
			"sort_type": []string{"3"},
			"call_from": []string{"3"},
			"page_no":   []string{strconv.Itoa(pageNumber)},
			"res_num":   []string{"200"},
		}
		req, requestErr := http.NewRequestWithContext(ctx, http.MethodPost, p.followURL, strings.NewReader(values.Encode()))
		if requestErr != nil {
			return nil, requestErr
		}
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		req.Header.Set("Subapp-Type", "hybrid")
		req.Header.Set("User-Agent", "mixsocial-tui/0.2")
		cookies := "BDUSS=" + session.BDUSS
		if session.STOKEN != "" {
			cookies += "; STOKEN=" + session.STOKEN
		}
		req.Header.Set("Cookie", cookies)
		body, requestErr := p.readResponse(req, "贴吧关注列表")
		if requestErr != nil {
			return nil, requestErr
		}
		var payload struct {
			ErrorCode json.RawMessage `json:"error_code"`
			ErrorMsg  string          `json:"error_msg"`
			Forums    []struct {
				Name string `json:"forum_name"`
			} `json:"like_forum"`
			HasMore any `json:"like_forum_has_more"`
		}
		if decodeErr := json.Unmarshal(body, &payload); decodeErr != nil {
			return nil, fmt.Errorf("解析贴吧关注列表: %w", decodeErr)
		}
		if code := rawScalar(payload.ErrorCode); code != "" && code != "0" {
			return nil, fmt.Errorf("读取贴吧关注列表失败 (%s): %s", code, fallback(payload.ErrorMsg, "会话可能已失效"))
		}
		added := 0
		for _, forum := range payload.Forums {
			name := strings.TrimSpace(forum.Name)
			if name == "" {
				continue
			}
			if _, ok := seen[name]; ok {
				continue
			}
			seen[name] = struct{}{}
			names = append(names, name)
			added++
		}
		if !truthy(payload.HasMore) {
			return names, nil
		}
		if added == 0 {
			return nil, fmt.Errorf("贴吧返回了重复或空的关注列表分页")
		}
	}
	return nil, fmt.Errorf("关注贴吧超过 %d 个，已停止继续读取", maxPages*200)
}

func (p *Provider) readResponse(req *http.Request, operation string) ([]byte, error) {
	res, err := p.client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("%s请求失败: %w", operation, err)
	}
	defer res.Body.Close()
	body, err := readLimitedBody(res)
	if err != nil {
		return nil, fmt.Errorf("读取%s响应: %w", operation, err)
	}
	if res.StatusCode < 200 || res.StatusCode >= 300 {
		return nil, fmt.Errorf("%s HTTP %d: %s", operation, res.StatusCode, strings.TrimSpace(string(body)))
	}
	return body, nil
}

func readLimitedBody(response *http.Response) ([]byte, error) {
	return io.ReadAll(io.LimitReader(response.Body, 8<<20))
}

func truthy(value any) bool {
	switch typed := value.(type) {
	case bool:
		return typed
	case float64:
		return typed != 0
	case string:
		result, _ := strconv.ParseBool(typed)
		if result {
			return true
		}
		number, _ := strconv.Atoi(typed)
		return number != 0
	default:
		return false
	}
}
