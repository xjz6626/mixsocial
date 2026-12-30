package zhihu

import (
	"context"
	"fmt"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/xjz6626/mixsocial/internal/domain"
)

type ProfileStat struct {
	Name  string `json:"name"`
	Count string `json:"count"`
}

type ProfilePage struct {
	Ref         domain.ProfileRef `json:"ref"`
	Name        string            `json:"name"`
	Avatar      string            `json:"avatar,omitempty"`
	Description string            `json:"description,omitempty"`
	Location    string            `json:"location,omitempty"`
	Stats       []ProfileStat     `json:"stats,omitempty"`
	Items       []domain.Item     `json:"items"`
	NextCursor  string            `json:"nextCursor,omitempty"`
	HasMore     bool              `json:"hasMore"`
	Following   *bool             `json:"following,omitempty"`
}

// The member followers route uses POST/DELETE, with the existing cookie and
// XSRF headers. Confirm the target and state through the member resource.
func (p *Provider) Following(ctx context.Context, ref domain.ProfileRef) (bool, error) {
	_, state, err := p.followingMember(ctx, ref)
	return state, err
}

func (p *Provider) Profile(ctx context.Context, ref domain.ProfileRef, cursor string) (ProfilePage, error) {
	if ref.Source != domain.SourceZhihu || strings.TrimSpace(ref.ID) == "" || strings.Trim(ref.ID, "0") == "" {
		return ProfilePage{}, fmt.Errorf("无效的知乎作者引用")
	}
	token := strings.TrimSpace(firstNonEmpty(ref.Token, ref.ID))
	if strings.ContainsAny(token, "/?#%\\ \t\r\n") {
		return ProfilePage{}, fmt.Errorf("无效的知乎作者编号")
	}
	offset := 0
	section := "answers"
	rawCursor := strings.TrimSpace(cursor)
	if strings.HasPrefix(rawCursor, "posts:") {
		section = "posts"
		rawCursor = strings.TrimSpace(strings.TrimPrefix(rawCursor, "posts:"))
	} else if rawCursor == "posts" {
		section = "posts"
		rawCursor = ""
	}
	if rawCursor != "" {
		parsed, err := strconv.Atoi(rawCursor)
		if err != nil || parsed < 0 || parsed > 100000 {
			return ProfilePage{}, fmt.Errorf("无效的知乎主页游标")
		}
		offset = parsed
	}
	member, err := p.api.getMap(ctx, p.api.endpoints.APIV4+"/members/"+url.PathEscape(token), url.Values{
		"include": {"headline,description,follower_count,following_count,answer_count,articles_count,voteup_count,is_following,ip_info"},
	})
	if err != nil {
		return ProfilePage{}, err
	}
	id, slug := stringValue(member["id"]), stringValue(member["url_token"])
	if (id != "" && slug != "" && id != ref.ID && slug != ref.ID) || (ref.Token != "" && slug != "" && slug != ref.Token) {
		return ProfilePage{}, fmt.Errorf("知乎主页返回的作者与请求不一致")
	}
	author := authorFromMap(member)
	if author.Ref.ID == "" {
		author.Ref.ID = ref.ID
	}
	if author.Ref.Token == "" {
		author.Ref.Token = token
	}
	if author.Name == "" {
		author.Name = token
	}
	location := strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(textValue(member["ip_info"])), "IP 属地"))
	location = strings.TrimSpace(strings.TrimPrefix(location, "："))
	location = strings.TrimSpace(strings.TrimPrefix(location, ":"))
	result := ProfilePage{
		Ref:         author.Ref,
		Name:        author.Name,
		Avatar:      author.Avatar,
		Description: textValue(firstValue(member["headline"], member["description"])),
		Location:    location,
		Items:       []domain.Item{},
	}
	if state, ok := member["is_following"].(bool); ok {
		cookies, err := p.api.cookieSnapshot()
		if err != nil {
			return ProfilePage{}, err
		}
		if hasRequiredCookies(cookies) {
			result.Following = &state
		}
	}
	for _, stat := range []struct {
		name string
		key  string
	}{
		{"回答", "answer_count"},
		{"文章", "articles_count"},
		{"关注者", "follower_count"},
		{"关注", "following_count"},
	} {
		result.Stats = append(result.Stats, ProfileStat{
			Name:  stat.name,
			Count: strconv.FormatInt(int64Value(member[stat.key]), 10),
		})
	}
	endpointSuffix := "/answers"
	defaultItemType := "answer"
	includeFields := "data[*].content,excerpt,voteup_count,comment_count,created_time,updated_time,author,question"
	if section == "posts" {
		endpointSuffix = "/articles"
		defaultItemType = "article"
		includeFields = "data[*].content,excerpt,voteup_count,comment_count,created,updated,author,image_url"
	}
	contentResp, err := p.api.getMap(ctx, p.api.endpoints.APIV4+"/members/"+url.PathEscape(token)+endpointSuffix, url.Values{
		"include": {includeFields},
		"offset":  {strconv.Itoa(offset)},
		"limit":   {strconv.Itoa(p.pageSize)},
		"sort_by": {"created"},
	})
	if err != nil {
		return ProfilePage{}, err
	}
	rawEntries := responseData(contentResp)
	for _, value := range rawEntries {
		entry := cloneMap(mapValue(value))
		if stringValue(entry["type"]) == "" {
			entry["type"] = defaultItemType
		}
		if item, ok := itemFromTarget(entry); ok {
			if item.Author.ID == "" {
				item.Author = author
			}
			result.Items = append(result.Items, item)
		}
	}
	paging := mapValue(contentResp["paging"])
	if !boolValue(paging["is_end"]) && len(result.Items) > 0 {
		nextOffset := ""
		if parsed, parseErr := url.Parse(stringValue(paging["next"])); parseErr == nil && parsed.Query().Get("offset") != "" {
			nextOffset = parsed.Query().Get("offset")
		} else {
			nextOffset = strconv.Itoa(offset + len(rawEntries))
		}
		if nextOffset != "" && nextOffset != rawCursor {
			if section == "posts" {
				result.NextCursor = "posts:" + nextOffset
			} else {
				result.NextCursor = nextOffset
			}
			result.HasMore = true
		}
	}
	return result, nil
}

func (p *Provider) FollowingAuthors(ctx context.Context, cursor string) (domain.AuthorPage, error) {
	cookies, err := p.api.cookieSnapshot()
	if err != nil {
		return domain.AuthorPage{}, err
	}
	if !hasRequiredCookies(cookies) {
		return domain.AuthorPage{}, loginError{message: "知乎尚未登录"}
	}
	offset := 0
	if strings.TrimSpace(cursor) != "" {
		parsed, err := strconv.Atoi(strings.TrimSpace(cursor))
		if err != nil || parsed < 0 || parsed > 100000 {
			return domain.AuthorPage{}, fmt.Errorf("无效的知乎关注列表游标")
		}
		offset = parsed
	}
	me, err := p.api.getMap(ctx, p.api.endpoints.APIV4+"/me", nil)
	if err != nil {
		return domain.AuthorPage{}, err
	}
	selfToken := strings.TrimSpace(firstString(me["url_token"], me["id"]))
	if selfToken == "" {
		return domain.AuthorPage{}, fmt.Errorf("知乎未返回当前账号标识")
	}
	resp, err := p.api.getMap(ctx, p.api.endpoints.APIV4+"/members/"+url.PathEscape(selfToken)+"/followees", url.Values{
		"include": {"data[*].answer_count,articles_count,gender,follower_count,is_followed,is_following,badge[?(type=best_answerer)].topics,headline,avatar_url"},
		"offset":  {strconv.Itoa(offset)},
		"limit":   {"20"},
	})
	if err != nil {
		return domain.AuthorPage{}, err
	}
	rawList := responseData(resp)
	result := domain.AuthorPage{
		Authors: make([]domain.Author, 0, len(rawList)),
	}
	seen := make(map[string]bool, len(rawList))
	for _, entry := range rawList {
		author := authorFromMap(mapValue(entry))
		if author.ID == "" || seen[author.ID] {
			continue
		}
		seen[author.ID] = true
		author.Following = true
		result.Authors = append(result.Authors, author)
	}
	paging := mapValue(resp["paging"])
	if !boolValue(paging["is_end"]) && len(result.Authors) > 0 {
		nextOffset := ""
		if parsed, parseErr := url.Parse(stringValue(paging["next"])); parseErr == nil {
			nextOffset = parsed.Query().Get("offset")
		}
		if _, parseErr := strconv.Atoi(nextOffset); parseErr != nil {
			nextOffset = strconv.Itoa(offset + len(rawList))
		}
		if nextOffset != "" && nextOffset != cursor {
			result.HasMore = true
			result.NextCursor = nextOffset
		}
	}
	return result, nil
}

func (p *Provider) followingMember(ctx context.Context, ref domain.ProfileRef) (string, bool, error) {
	if ref.Source != domain.SourceZhihu || strings.TrimSpace(ref.ID) == "" || strings.Trim(ref.ID, "0") == "" {
		return "", false, fmt.Errorf("无效的知乎作者引用")
	}
	cookies, err := p.api.cookieSnapshot()
	if err != nil {
		return "", false, err
	}
	if !hasRequiredCookies(cookies) {
		return "", false, loginError{message: "知乎关注操作需要有效登录"}
	}
	token := strings.TrimSpace(firstNonEmpty(ref.Token, ref.ID))
	if strings.ContainsAny(token, "/?#%\\ \t\r\n") {
		return "", false, fmt.Errorf("无效的知乎作者编号")
	}
	member, err := p.api.getMap(ctx, p.api.endpoints.APIV4+"/members/"+url.PathEscape(token), url.Values{"include": {"is_following"}})
	if err != nil {
		return "", false, err
	}
	id, slug := stringValue(member["id"]), stringValue(member["url_token"])
	if (id != ref.ID && slug != ref.ID) || (ref.Token != "" && slug != "" && slug != ref.Token) {
		return "", false, fmt.Errorf("知乎返回的作者与关注目标不一致")
	}
	state, ok := member["is_following"].(bool)
	if !ok {
		return "", false, fmt.Errorf("知乎未返回可确认的作者关注状态")
	}
	return token, state, nil
}

func (p *Provider) Follow(ctx context.Context, ref domain.ProfileRef, value bool) error {
	token, current, err := p.followingMember(ctx, ref)
	if err != nil {
		return err
	}
	if current == value {
		return nil
	}
	method := http.MethodPost
	if !value {
		method = http.MethodDelete
	}
	response, err := p.api.mutateJSON(ctx, method, p.api.endpoints.APIV4+"/members/"+url.PathEscape(token)+"/followers", nil,
		map[int]bool{http.StatusOK: true, http.StatusCreated: true, http.StatusNoContent: true})
	if err != nil {
		return err
	}
	if response["error"] != nil {
		return fmt.Errorf("知乎拒绝了关注操作，请刷新核对")
	}
	if code, ok := response["code"]; ok && stringValue(code) != "0" {
		return fmt.Errorf("知乎关注操作未确认成功")
	}
	for _, key := range []string{"is_following", "followed"} {
		if actual, present := response[key]; present {
			if actual != value {
				return fmt.Errorf("知乎返回的关注状态与请求不一致，请刷新核对")
			}
		}
	}
	actual, err := p.Following(ctx, ref)
	if err != nil {
		return fmt.Errorf("关注请求已提交，但状态未能确认，请刷新核对: %w", err)
	}
	if actual != value {
		return fmt.Errorf("知乎尚未确认关注状态，请刷新核对；未重复提交")
	}
	return nil
}
