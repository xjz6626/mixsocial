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

	"github.com/xjz6626/mixsocial/internal/domain"
)

// A session owns one entry, including its in-flight request. Detaching it
// invalidates the cache without letting an old fetch repopulate it.
type forumDirectory struct {
	ready   chan struct{}
	cancel  context.CancelFunc
	waiters int
	expires time.Time
	forums  []domain.FollowedForum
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
	forums, err := p.followedForums(ctx)
	if err != nil {
		return nil, err
	}
	names := make([]string, 0, len(forums))
	for _, forum := range forums {
		names = append(names, forum.Name)
	}
	return names, nil
}

func (p *Provider) followedForums(ctx context.Context) ([]domain.FollowedForum, error) {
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
		return slices.Clone(entry.forums), entry.err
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
		return slices.Clone(entry.forums), entry.err
	}
}

func (p *Provider) loadDirectory(ctx context.Context, session sessionData, entry *forumDirectory) {
	forums, err := p.fetchFollowedForums(ctx, session)
	p.sessionMu.Lock()
	defer p.sessionMu.Unlock()
	entry.cancel()
	entry.cancel = nil
	if p.directory != entry {
		forums, err = nil, context.Canceled
	} else if err != nil {
		p.directory = nil
	} else {
		entry.expires = time.Now().Add(5 * time.Minute)
	}
	entry.forums, entry.err = forums, err
	close(entry.ready)
}

func (p *Provider) fetchFollowedForums(ctx context.Context, session sessionData) ([]domain.FollowedForum, error) {
	forums := make([]domain.FollowedForum, 0, 200)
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
				ID        json.RawMessage `json:"forum_id"`
				Name      string          `json:"forum_name"`
				Avatar    string          `json:"avatar"`
				LevelID   json.RawMessage `json:"level_id"`
				LevelName string          `json:"level_name"`
				CurScore  json.RawMessage `json:"cur_score"`
				LevelUp   json.RawMessage `json:"levelup_score"`
				IsSign    any             `json:"is_sign"`
				HotNum    json.RawMessage `json:"hot_num"`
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
			level, _ := strconv.Atoi(rawScalar(forum.LevelID))
			score, _ := strconv.ParseInt(rawScalar(forum.CurScore), 10, 64)
			nextScore, _ := strconv.ParseInt(rawScalar(forum.LevelUp), 10, 64)
			hotNum, _ := strconv.ParseInt(rawScalar(forum.HotNum), 10, 64)
			forums = append(forums, domain.FollowedForum{
				ID:        rawScalar(forum.ID),
				Name:      name,
				Avatar:    normalizeTiebaMediaURL(forum.Avatar),
				Level:     level,
				LevelName: strings.TrimSpace(forum.LevelName),
				Score:     score,
				NextScore: nextScore,
				Signed:    truthy(forum.IsSign),
				HotNum:    hotNum,
			})
			added++
		}
		if !truthy(payload.HasMore) {
			return forums, nil
		}
		if added == 0 {
			return nil, fmt.Errorf("贴吧返回了重复或空的关注列表分页")
		}
	}
	return nil, fmt.Errorf("关注贴吧超过 %d 个，已停止继续读取", maxPages*200)
}

func (p *Provider) FollowingAuthors(ctx context.Context, cursor string) (domain.AuthorPage, error) {
	session, err := p.sessionSnapshot()
	if err != nil {
		return domain.AuthorPage{}, err
	}
	if session.BDUSS == "" || session.UserID == "" {
		return domain.AuthorPage{}, fmt.Errorf("贴吧尚未登录")
	}
	pn := 1
	if strings.TrimSpace(cursor) != "" {
		parsed, parseErr := strconv.Atoi(strings.TrimSpace(cursor))
		if parseErr != nil || parsed < 1 || parsed > 10000 {
			return domain.AuthorPage{}, fmt.Errorf("无效的贴吧关注列表页码")
		}
		pn = parsed
	}
	body, err := p.postSignedFormFor(ctx, p.followListURL, []formValue{
		{key: "BDUSS", value: session.BDUSS},
		{key: "_client_version", value: latestVersion},
		{key: "pn", value: strconv.Itoa(pn)},
		{key: "uid", value: session.UserID},
	}, "贴吧关注用户列表")
	if err != nil {
		return domain.AuthorPage{}, err
	}
	var payload struct {
		ErrorCode  json.RawMessage `json:"error_code"`
		ErrorMsg   string          `json:"error_msg"`
		FollowList []struct {
			ID       json.RawMessage `json:"id"`
			Name     string          `json:"name"`
			NameShow string          `json:"name_show"`
			Portrait string          `json:"portrait"`
			Intro    string          `json:"intro"`
		} `json:"follow_list"`
		HasMore any `json:"has_more"`
	}
	if err := json.Unmarshal(body, &payload); err != nil {
		return domain.AuthorPage{}, fmt.Errorf("解析贴吧关注用户列表: %w", err)
	}
	if code := rawScalar(payload.ErrorCode); code != "" && code != "0" {
		return domain.AuthorPage{}, fmt.Errorf("读取贴吧关注用户列表失败 (%s): %s", code, fallback(payload.ErrorMsg, "会话可能已失效"))
	}
	page := domain.AuthorPage{
		Authors: make([]domain.Author, 0, len(payload.FollowList)),
	}
	seen := make(map[string]bool, len(payload.FollowList))
	for _, entry := range payload.FollowList {
		id := rawScalar(entry.ID)
		if id == "" || id == "0" || seen[id] {
			continue
		}
		seen[id] = true
		displayName := strings.TrimSpace(entry.NameShow)
		if displayName == "" {
			displayName = strings.TrimSpace(entry.Name)
		}
		if displayName == "" {
			displayName = "贴吧用户 " + id
		}
		token, _, _ := strings.Cut(strings.TrimSpace(entry.Portrait), "?")
		profileURL := ""
		if username := strings.TrimSpace(entry.Name); username != "" {
			profileURL = "https://tieba.baidu.com/home/main?un=" + url.QueryEscape(username)
		}
		ref := domain.ProfileRef{
			Source: domain.SourceTieba,
			ID:     id,
			Token:  token,
			URL:    profileURL,
		}
		page.Authors = append(page.Authors, domain.Author{
			Ref:         ref,
			ID:          id,
			Name:        displayName,
			Avatar:      tiebaAvatarURL(entry.Portrait),
			Description: strings.TrimSpace(entry.Intro),
			Following:   true,
		})
	}
	if truthy(payload.HasMore) && len(page.Authors) > 0 {
		page.HasMore = true
		page.NextCursor = strconv.Itoa(pn + 1)
	}
	return page, nil
}

func (p *Provider) feedFollowingAuthors(ctx context.Context, cursor string) (domain.Page, error) {
	pageNumber, offset, moreAuthors := authorBatchCursor(cursor)
	authorsPage, err := p.FollowingAuthors(ctx, strconv.Itoa(pageNumber))
	if err != nil {
		return domain.Page{}, err
	}
	authors := authorsPage.Authors
	if len(authors) == 0 {
		return domain.Page{
			Notices: []string{"贴吧账号暂未关注任何吧友，可在帖子详情或作者菜单中关注作者"},
		}, nil
	}
	const maxAuthors = 6
	if offset >= len(authors) {
		offset = 0
	}
	end := min(offset+maxAuthors, len(authors))
	batch := authors[offset:end]

	type authorResult struct {
		items []domain.Item
		err   error
		name  string
	}
	results := make(chan authorResult, len(batch))
	for _, author := range batch {
		go func(target domain.Author) {
			prof, profErr := p.Profile(ctx, target.Ref, "1")
			if profErr != nil {
				results <- authorResult{err: profErr, name: target.Name}
				return
			}
			for i := range prof.Items {
				prof.Items[i].Author.Following = true
			}
			results <- authorResult{items: prof.Items, name: target.Name}
		}(author)
	}

	var page domain.Page
	var failures []string
	seen := make(map[string]bool)
	for range batch {
		res := <-results
		if res.err != nil {
			failures = append(failures, res.name+": "+res.err.Error())
			continue
		}
		for _, item := range res.items {
			if item.Ref.ID != "" && !seen[item.Ref.ID] {
				seen[item.Ref.ID] = true
				page.Items = append(page.Items, item)
			}
		}
	}
	sortItemsByPublishedDesc(page.Items)
	page.Notices = append(page.Notices, fmt.Sprintf("贴吧关注吧友动态（本批第 %d–%d 位，共读取 %d 位）", offset+1, end, len(authors)))
	for _, failure := range failures {
		page.Notices = append(page.Notices, "吧友动态 "+failure)
	}
	if len(page.Items) == 0 && len(failures) > 0 {
		return page, fmt.Errorf("%s", strings.Join(failures, "; "))
	}
	if end < len(authors) {
		page.HasMore = true
		page.NextCursor = fmt.Sprintf("authors:%d:%d:%t", pageNumber, end, moreAuthors || authorsPage.HasMore)
	} else if authorsPage.HasMore || moreAuthors {
		page.HasMore = true
		page.NextCursor = fmt.Sprintf("authors:%d:0:false", pageNumber+1)
	}
	return page, nil
}

func authorBatchCursor(cursor string) (page, offset int, more bool) {
	if cursor == "" || cursor == "authors" {
		return 1, 0, false
	}
	parts := strings.Split(cursor, ":")
	if len(parts) != 4 || parts[0] != "authors" {
		return 1, 0, false
	}
	page = positiveInt(parts[1], 1)
	offset, _ = strconv.Atoi(parts[2])
	if offset < 0 {
		offset = 0
	}
	more = parts[3] == "true"
	return
}

func sortItemsByPublishedDesc(items []domain.Item) {
	for i := 1; i < len(items); i++ {
		for j := i; j > 0 && items[j].PublishedAt.After(items[j-1].PublishedAt); j-- {
			items[j], items[j-1] = items[j-1], items[j]
		}
	}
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
