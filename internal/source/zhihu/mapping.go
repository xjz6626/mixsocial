// Portions of this file are adapted and modified from github.com/JimChengLin/zhihu-tui
// under the Apache License 2.0. See NOTICE and THIRD_PARTY.md.
package zhihu

import (
	"encoding/json"
	"html"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/xjz6626/mixsocial/internal/domain"
)

var (
	blockTagPattern   = regexp.MustCompile(`(?i)<(?:br\s*/?|/?(?:p|div|li|blockquote|h[1-6]|pre))[^>]*>`)
	htmlTagPattern    = regexp.MustCompile(`(?s)<[^>]+>`)
	repeatedNewlines  = regexp.MustCompile(`\n[\t ]*\n(?:[\t ]*\n)+`)
	imageTagPattern   = regexp.MustCompile(`(?is)<img\b[^>]*>`)
	attributePattern  = regexp.MustCompile(`(?is)([a-zA-Z0-9_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))`)
	unsafeHTMLPattern = regexp.MustCompile(`(?is)<(?:script|style)\b[^>]*>.*?</(?:script|style)\s*>`)
)

func pageFromValue(value any, cursor string, offset int) domain.Page {
	if object, ok := value.(map[string]any); ok {
		return pageFromResponse(object, cursor, offset)
	}
	items := itemsFromSlice(sliceValue(value))
	return domain.Page{Items: items}
}

func pageFromResponse(response map[string]any, cursor string, offset int) domain.Page {
	data := responseData(response)
	items := itemsFromSlice(data)
	page := domain.Page{Items: items}
	paging := mapValue(response["paging"])
	if len(paging) == 0 {
		return page
	}
	next := strings.TrimSpace(stringValue(paging["next"]))
	end := boolValue(paging["is_end"])
	if next != "" && next != cursor && !end {
		page.NextCursor = next
		page.HasMore = true
		return page
	}
	if !end && len(data) > 0 {
		page.NextCursor = strconv.Itoa(offset + len(data))
		page.HasMore = true
	}
	return page
}

func responseData(response map[string]any) []any {
	data := sliceValue(response["data"])
	if len(data) == 0 {
		data = sliceValue(response["items"])
	}
	return data
}

func itemsFromSlice(data []any) []domain.Item {
	items := make([]domain.Item, 0, len(data))
	for _, rawValue := range data {
		raw := mapValue(rawValue)
		if adWrapper(raw) {
			continue
		}
		if item, ok := itemFromActivity(raw); ok {
			items = append(items, item)
		}
		for _, grouped := range sliceValue(raw["list"]) {
			if item, ok := itemFromActivity(mapValue(grouped)); ok {
				items = append(items, item)
			}
		}
	}
	return items
}

func adWrapper(raw map[string]any) bool {
	for _, key := range []string{"type", "card_type", "cardType"} {
		switch strings.ToLower(strings.TrimSpace(stringValue(raw[key]))) {
		case "ad", "feed_advert", "commercial":
			return true
		}
	}
	return false
}

func marked(raw map[string]any, keys ...string) bool {
	for _, key := range keys {
		if positiveMarker(raw[key], key == "mcn") {
			return true
		}
	}
	return false
}

func positiveMarker(value any, allowText bool) bool {
	switch v := value.(type) {
	case map[string]any:
		for _, child := range v {
			if positiveMarker(child, true) {
				return true
			}
		}
	case []any:
		for _, child := range v {
			if positiveMarker(child, true) {
				return true
			}
		}
	case string:
		text := strings.TrimSpace(v)
		if number, err := strconv.ParseFloat(text, 64); err == nil {
			return number > 0
		}
		return boolValue(text) || (allowText && text != "" && !strings.EqualFold(text, "false"))
	case bool:
		return v
	default:
		return int64Value(v) > 0
	}
	return false
}

var paidPhrase = regexp.MustCompile(`盐选专栏|盐选故事|开通盐选|盐选会员专享|付费专栏`)
var paidCard = regexp.MustCompile(`(?i)\b(?:data-(?:type|card-type|draft-type)|class)\s*=\s*["'](?:paid|vip|yanxuan)(?:[_-]?(?:card|content))?["']`)
var commercialCard = regexp.MustCompile(`(?i)\b(?:data-(?:type|card-type|draft-type)|class)\s*=\s*["'](?:goods|ecommerce|mcn)(?:[_-]?card)?["']`)

func extractCommercial(raw map[string]any, existing *domain.CommercialSignals) *domain.CommercialSignals {
	var signals domain.CommercialSignals
	if existing != nil {
		signals = *existing
	}
	signals.PaidContent = signals.PaidContent || marked(raw, "is_paid", "paid", "paid_content", "paid_info", "is_vip", "vip", "vip_info",
		"is_pay", "is_paid_content", "is_vip_content", "is_salt", "is_yanxuan", "paywall")
	signals.MCN = signals.MCN || marked(raw, "mcn", "mcn_info", "is_mcn") || marked(mapValue(raw["author"]), "mcn", "mcn_info", "is_mcn")
	signals.ExplicitAd = signals.ExplicitAd || marked(raw, "is_ad", "isAd")
	signals.Sponsored = signals.Sponsored || marked(raw, "sponsored", "is_sponsored")
	signals.Pinned = signals.Pinned || marked(raw, "is_pinned", "is_top")
	signals.ProductCard = signals.ProductCard || marked(raw, "goods", "goods_card", "ecommerce", "ecommerce_card", "mcn_card")
	cardKind := func(card map[string]any) string {
		return strings.ToLower(firstString(card["card_type"], card["cardType"], card["type"]))
	}
	recordKind := func(kind string) {
		switch kind {
		case "goods", "goods_card", "ecommerce", "ecommerce_card":
			signals.ProductCard = true
		case "mcn", "mcn_card":
			signals.MCN, signals.ProductCard = true, true
		case "paid", "vip", "yanxuan":
			signals.PaidContent = true
		}
	}
	recordKind(cardKind(raw))
	var scan func(any)
	scan = func(value any) {
		switch v := value.(type) {
		case string:
			if strings.Contains(v, "//") {
				signals.AddLinks(html.UnescapeString(imageTagPattern.ReplaceAllString(v, "")))
			}
			if commercialCard.MatchString(v) {
				signals.ProductCard = true
			}
			if paidPhrase.MatchString(v) || paidCard.MatchString(v) {
				signals.PaidContent = true
			}
		case []any:
			for _, child := range v {
				scan(child)
			}
		case map[string]any:
			kind := cardKind(v)
			if kind == "image" || kind == "video" {
				return
			}
			recordKind(kind)
			for _, key := range []string{"content", "text", "url", "href", "link", "title", "description", "card", "cards"} {
				scan(v[key])
			}
		}
	}
	for _, key := range []string{"title", "content", "detail", "description", "excerpt", "excerpt_new", "highlight", "cards", "card", "goods", "goods_card", "ecommerce", "ecommerce_card", "mcn_card"} {
		scan(raw[key])
	}
	return signals.Optional()
}

func itemFromActivity(raw map[string]any) (domain.Item, bool) {
	if adWrapper(raw) {
		return domain.Item{}, false
	}
	target := mapValue(raw["target"])
	if len(target) == 0 {
		target = mapValue(raw["object"])
	}
	if adWrapper(target) {
		return domain.Item{}, false
	}
	if nested := mapValue(target["object"]); len(nested) > 0 {
		target = nested
	}
	if len(target) == 0 {
		if question := mapValue(raw["question"]); len(question) > 0 {
			target = cloneMap(question)
			reaction := mapValue(raw["reaction"])
			target["view_count"] = firstValue(reaction["pv"], reaction["new_pv"])
			target["voteup_count"] = firstValue(reaction["upvote_num"], reaction["new_upvote_num"])
			target["comment_count"] = firstValue(reaction["answer_num"], reaction["new_answer_num"])
		}
	}
	wrapped := len(target) > 0
	if !wrapped {
		target = raw
	}
	item, ok := itemFromTarget(target)
	if !ok {
		return domain.Item{}, false
	}
	if wrapped {
		item.CommercialSignals = extractCommercial(raw, item.CommercialSignals)
	}
	if item.Summary == "" {
		highlight := mapValue(raw["highlight"])
		item.Summary = textValue(firstValue(highlight["description"], highlight["content"]))
	}
	if item.PublishedAt.IsZero() {
		item.PublishedAt = unixTime(firstValue(raw["created_time"], raw["created"]))
	}
	return item, true
}

func itemFromTarget(target map[string]any) (domain.Item, bool) {
	if adWrapper(target) {
		return domain.Item{}, false
	}
	kind := normalizedKind(stringValue(target["type"]))
	if kind == "" {
		kind = kindFromURL(stringValue(target["url"]))
	}
	if kind == "" {
		return domain.Item{}, false
	}
	id := strings.TrimSpace(firstString(target["id"], target["url_token"]))
	if id == "" {
		return domain.Item{}, false
	}
	question := mapValue(target["question"])
	authorData := mapValue(target["author"])
	if len(authorData) == 0 {
		authorData = mapValue(target["creator"])
	}
	author := authorFromMap(authorData)
	signals := extractCommercial(target, nil)
	title := textValue(firstValue(target["title"], question["title"], target["name"]))
	summary := contentText(firstValue(target["excerpt_new"], target["excerpt"], target["description"], target["detail"], target["content"]))
	if title == "" {
		title = firstLine(summary)
	}
	if title == "" {
		title = contentTypeLabel(kind)
	}
	parentID := ""
	if kind == "answer" {
		parentID = firstString(question["id"], target["question_id"])
	}
	item := domain.Item{
		Ref: domain.Ref{
			Source: domain.SourceZhihu, ID: id, ParentID: parentID, Token: kind, Kind: kind,
			URL: contentURL(kind, id, parentID),
		},
		Title: title, Summary: summary, Author: author, CommercialSignals: signals,
		Location:    ipInfo(target),
		PublishedAt: unixTime(firstValue(target["created_time"], target["created"], target["published_time"])),
		Stats: domain.Stats{
			Views:     int64Value(firstValue(target["view_count"], target["visit_count"], target["read_count"])),
			Likes:     int64Value(firstValue(target["voteup_count"], target["reaction_count"], target["like_count"], target["liked_count"])),
			Comments:  int64Value(firstValue(target["comment_count"], target["comments_count"])),
			Favorites: int64Value(firstValue(target["favlists_count"], target["favorite_count"], target["collection_count"])),
			Shares:    int64Value(firstValue(target["share_count"], target["shares_count"])),
		},
		Media:     mediaFromTarget(target),
		Liked:     contentLiked(target),
		Favorited: boolValue(firstValue(target["is_collected"], target["is_favorited"])),
	}
	for _, topicValue := range sliceValue(firstValue(target["topics"], question["topics"])) {
		if name := textValue(mapValue(topicValue)["name"]); name != "" {
			item.Tags = append(item.Tags, name)
		}
	}
	return item, true
}

func detailFromTarget(target map[string]any) domain.Detail {
	item, ok := itemFromTarget(target)
	if !ok {
		item = domain.Item{
			Ref:   domain.Ref{Source: domain.SourceZhihu, ID: firstString(target["id"], target["url_token"]), Token: normalizedKind(stringValue(target["type"]))},
			Title: textValue(target["title"]), Author: authorFromMap(mapValue(target["author"])),
		}
	}
	body := contentText(firstValue(target["content"], target["detail"], target["excerpt_new"], target["excerpt"], target["description"]))
	media := append([]domain.Media(nil), item.Media...)
	detail := domain.Detail{Item: item, Body: strings.TrimSpace(body)}
	if item.Ref.Token == "question" {
		page := answerPage(map[string]any{"data": target["top_answers"], "paging": target["answer_paging"]}, item.Ref.ID, "")
		detail.Answers, detail.AnswersNextCursor, detail.AnswersHasMore = page.Items, page.NextCursor, page.HasMore
	} else if raw, ok := target["content"].(string); ok {
		detail.ContentHTML = raw
	}
	detail.Media = media
	return detail
}

func answerPage(response map[string]any, questionID, cursor string) domain.Page {
	page := domain.Page{}
	for _, value := range sliceValue(response["data"]) {
		answer := cloneMap(mapValue(value))
		if adWrapper(answer) {
			continue
		}
		answer["type"] = "answer"
		if item, ok := itemFromTarget(answer); ok {
			item.Ref.ParentID = questionID
			item.Ref.URL = contentURL("answer", item.Ref.ID, questionID)
			page.Items = append(page.Items, item)
		}
	}
	paging := mapValue(response["paging"])
	if next, err := url.Parse(stringValue(paging["next"])); err == nil {
		page.NextCursor = next.Query().Get("offset")
	}
	if _, err := strconv.Atoi(page.NextCursor); err != nil {
		page.NextCursor = ""
	}
	page.HasMore = !boolValue(paging["is_end"]) && page.NextCursor != "" && page.NextCursor != cursor
	return page
}

func authorFromMap(raw map[string]any) domain.Author {
	member := mapValue(raw["member"])
	if len(member) > 0 {
		raw = member
	}
	id := firstString(raw["id"], raw["url_token"])
	token := strings.TrimSpace(stringValue(raw["url_token"]))
	profileURL := ""
	if token != "" {
		profileURL = "https://www.zhihu.com/people/" + url.PathEscape(token)
	}
	return domain.Author{
		Ref:         domain.ProfileRef{Source: domain.SourceZhihu, ID: id, Token: token, URL: profileURL},
		ID:          id,
		Name:        textValue(raw["name"]),
		Avatar:      firstString(raw["avatar_url"], raw["avatar_url_template"], raw["avatar"]),
		Description: textValue(firstValue(raw["headline"], raw["description"])),
		Following:   boolValue(raw["is_following"]),
	}
}

func commentPageFromResponse(response map[string]any, kind, contentID, cursor string) domain.CommentPage {
	page := domain.CommentPage{}
	for _, raw := range sliceValue(response["data"]) {
		comment := commentFromMap(mapValue(raw), kind, contentID, "")
		if comment.Ref.ID != "" && (comment.Body != "" || len(comment.Media) > 0) {
			page.Comments = append(page.Comments, comment)
		}
	}
	paging := mapValue(response["paging"])
	nextURL := strings.TrimSpace(stringValue(paging["next"]))
	if parsed, err := url.Parse(nextURL); err == nil {
		page.NextCursor = parsed.Query().Get("offset")
	}
	page.HasMore = !boolValue(paging["is_end"]) && page.NextCursor != "" && page.NextCursor != cursor
	return page
}

func ipInfo(raw map[string]any) string {
	location, _ := raw["ip_info"].(string)
	return strings.TrimSpace(location)
}

func commentLocation(raw map[string]any) string {
	for _, entry := range sliceValue(raw["comment_tag"]) {
		tag := mapValue(entry)
		if tag["type"] == "ip_info" {
			if location := firstString(tag["text"]); location != "" {
				return location
			}
		}
	}
	return ipInfo(raw)
}

func childCommentPageFromResponse(response map[string]any, kind, contentID, parentCommentID, cursor string) domain.CommentPage {
	page := domain.CommentPage{}
	for _, raw := range sliceValue(response["data"]) {
		comment := commentFromMap(mapValue(raw), kind, contentID, parentCommentID)
		if comment.Ref.ID != "" && (comment.Body != "" || len(comment.Media) > 0) {
			page.Comments = append(page.Comments, comment)
		}
	}
	paging := mapValue(response["paging"])
	nextURL := strings.TrimSpace(stringValue(paging["next"]))
	if parsed, err := url.Parse(nextURL); err == nil {
		page.NextCursor = parsed.Query().Get("offset")
	}
	page.HasMore = !boolValue(paging["is_end"]) && page.NextCursor != "" && page.NextCursor != cursor
	return page
}

func commentFromMap(raw map[string]any, kind, contentID, parentCommentID string) domain.Comment {
	authorData := mapValue(raw["author"])
	if member := mapValue(authorData["member"]); len(member) > 0 {
		authorData = member
	}
	commentID := stringValue(raw["id"])
	comment := domain.Comment{
		CommercialSignals: extractCommercial(raw, nil),
		Ref:               domain.Ref{Source: domain.SourceZhihu, ID: commentID, ParentID: contentID, Token: kind},
		Author:            authorFromMap(authorData),
		Body:              contentText(raw["content"]),
		Location:          commentLocation(raw),
		PublishedAt:       unixTime(firstValue(raw["created_time"], raw["created"])),
		Likes:             int64Value(firstValue(raw["vote_count"], raw["like_count"])),
		ReplyCount:        int64Value(raw["child_comment_count"]),
		Media:             mediaFromContent(raw["content"]),
	}
	if parentCommentID != "" {
		comment.Ref.ParentID = parentCommentID
	}
	for _, rawChild := range sliceValue(raw["child_comments"]) {
		child := commentFromMap(mapValue(rawChild), kind, contentID, commentID)
		if child.Ref.ID != "" && (child.Body != "" || len(child.Media) > 0) {
			comment.Replies = append(comment.Replies, child)
		}
	}
	return comment
}

func mediaFromTarget(target map[string]any) []domain.Media {
	media := mediaFromContent(firstValue(target["content"], target["detail"], target["excerpt_new"], target["excerpt"]))
	for _, value := range []any{target["images"], target["image_list"], target["thumbnail"], target["image_url"], target["cover"]} {
		media = appendUniqueMedia(media, mediaFromStructured(value, "image")...)
	}
	media = appendUniqueMedia(media, mediaFromStructured(target["video"], "video")...)
	return media
}

func mediaFromContent(value any) []domain.Media {
	var media []domain.Media
	switch typed := value.(type) {
	case string:
		for _, tag := range imageTagPattern.FindAllString(typed, -1) {
			attributes := htmlAttributes(tag)
			imageURL := firstNonEmpty(attributes["data-original"], attributes["data-actualsrc"], attributes["data-default-watermark-src"], attributes["src"])
			if imageURL == "" || strings.HasPrefix(imageURL, "data:") {
				continue
			}
			media = appendUniqueMedia(media, domain.Media{
				Kind: "image", URL: normalizeMediaURL(imageURL), PreviewURL: normalizeMediaURL(attributes["data-thumbnail"]),
				Width:  int(int64Value(firstNonEmpty(attributes["data-rawwidth"], attributes["width"]))),
				Height: int(int64Value(firstNonEmpty(attributes["data-rawheight"], attributes["height"]))),
			})
		}
	default:
		for _, rawNode := range sliceValue(typed) {
			node := mapValue(rawNode)
			nodeKind := strings.ToLower(stringValue(node["type"]))
			if nodeKind == "image" || nodeKind == "video" {
				media = appendUniqueMedia(media, mediaFromStructured(node, nodeKind)...)
			}
			media = appendUniqueMedia(media, mediaFromContent(node["content"])...)
		}
	}
	return media
}

func mediaFromStructured(value any, kind string) []domain.Media {
	if value == nil {
		return nil
	}
	if text, ok := value.(string); ok {
		if strings.HasPrefix(text, "http://") || strings.HasPrefix(text, "https://") || strings.HasPrefix(text, "//") {
			return []domain.Media{{Kind: kind, URL: normalizeMediaURL(text)}}
		}
		return nil
	}
	if list, ok := value.([]any); ok {
		var result []domain.Media
		for _, child := range list {
			result = appendUniqueMedia(result, mediaFromStructured(child, kind)...)
		}
		return result
	}
	raw := mapValue(value)
	if len(raw) == 0 {
		return nil
	}
	if nestedKind := strings.ToLower(stringValue(raw["type"])); nestedKind == "image" || nestedKind == "video" {
		kind = nestedKind
	}
	mediaURL := firstString(raw["original_url"], raw["originalUrl"], raw["play_url"], raw["playlist"], raw["url"], raw["src"], raw["image_url"], raw["url_normal"])
	preview := firstString(raw["thumbnail"], raw["thumbnail_url"], raw["cover"], raw["preview_url"])
	var result []domain.Media
	if mediaURL != "" {
		result = append(result, domain.Media{
			Kind: kind, URL: normalizeMediaURL(mediaURL), PreviewURL: normalizeMediaURL(preview),
			Width:    int(int64Value(firstValue(raw["width"], raw["original_width"]))),
			Height:   int(int64Value(firstValue(raw["height"], raw["original_height"]))),
			Duration: time.Duration(int64Value(raw["duration"])) * time.Second,
		})
	}
	for _, key := range []string{"image", "images", "video", "playlist", "cover", "thumbnail"} {
		childKind := kind
		if strings.Contains(key, "image") || key == "cover" || key == "thumbnail" {
			childKind = "image"
		}
		result = appendUniqueMedia(result, mediaFromStructured(raw[key], childKind)...)
	}
	return result
}

func appendUniqueMedia(existing []domain.Media, additions ...domain.Media) []domain.Media {
	seen := make(map[string]bool, len(existing)+len(additions))
	for _, media := range existing {
		seen[media.Kind+"\x00"+media.URL] = true
	}
	for _, media := range additions {
		if media.URL == "" || seen[media.Kind+"\x00"+media.URL] {
			continue
		}
		seen[media.Kind+"\x00"+media.URL] = true
		existing = append(existing, media)
	}
	return existing
}

func htmlAttributes(tag string) map[string]string {
	attributes := make(map[string]string)
	for _, match := range attributePattern.FindAllStringSubmatch(tag, -1) {
		value := firstNonEmpty(match[2], match[3], match[4])
		attributes[strings.ToLower(match[1])] = html.UnescapeString(value)
	}
	return attributes
}

func contentText(value any) string {
	if value == nil {
		return ""
	}
	if text, ok := value.(string); ok {
		return cleanHTML(text)
	}
	var parts []string
	for _, rawNode := range sliceValue(value) {
		node := mapValue(rawNode)
		if strings.EqualFold(stringValue(node["type"]), "image") {
			continue
		}
		if text := contentText(firstValue(node["content"], node["text"], node["title"])); text != "" {
			parts = append(parts, text)
		}
	}
	return strings.TrimSpace(strings.Join(parts, "\n\n"))
}

func cleanHTML(value string) string {
	value = unsafeHTMLPattern.ReplaceAllString(value, "")
	value = imageTagPattern.ReplaceAllString(value, "")
	value = blockTagPattern.ReplaceAllString(value, "\n")
	value = htmlTagPattern.ReplaceAllString(value, "")
	value = html.UnescapeString(value)
	value = strings.ReplaceAll(value, "\r\n", "\n")
	value = repeatedNewlines.ReplaceAllString(value, "\n\n")
	return strings.TrimSpace(value)
}

func contentLiked(target map[string]any) bool {
	if boolValue(firstValue(target["is_liked"], target["liked"], target["is_voted"])) {
		return true
	}
	relationship := mapValue(target["relationship"])
	return int64Value(firstValue(target["voting"], relationship["voting"])) > 0
}

func contentURL(kind, id, parentID string) string {
	switch kind {
	case "answer":
		if parentID != "" {
			return "https://www.zhihu.com/question/" + url.PathEscape(parentID) + "/answer/" + url.PathEscape(id)
		}
		return "https://www.zhihu.com/answer/" + url.PathEscape(id)
	case "article":
		return "https://zhuanlan.zhihu.com/p/" + url.PathEscape(id)
	case "pin":
		return "https://www.zhihu.com/pin/" + url.PathEscape(id)
	case "question":
		return "https://www.zhihu.com/question/" + url.PathEscape(id)
	default:
		return ""
	}
}

func normalizedKind(value string) string {
	value = strings.ToLower(strings.TrimSpace(value))
	value = strings.TrimSuffix(value, "s")
	switch value {
	case "answer", "article", "pin", "question":
		return value
	default:
		return ""
	}
}

func kindFromURL(raw string) string {
	parsed, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	path := parsed.Path
	switch {
	case strings.Contains(path, "/answer/"):
		return "answer"
	case strings.Contains(path, "/question/"):
		return "question"
	case strings.Contains(path, "/pin/"):
		return "pin"
	case strings.Contains(path, "/p/"):
		return "article"
	default:
		return ""
	}
}

func contentTypeLabel(kind string) string {
	switch kind {
	case "answer":
		return "知乎回答"
	case "article":
		return "知乎文章"
	case "pin":
		return "知乎想法"
	case "question":
		return "知乎问题"
	default:
		return "知乎内容"
	}
}

func mapValue(value any) map[string]any {
	result, _ := value.(map[string]any)
	return result
}

func sliceValue(value any) []any {
	result, _ := value.([]any)
	return result
}

func stringValue(value any) string {
	switch typed := value.(type) {
	case string:
		return typed
	case json.Number:
		return typed.String()
	case float64:
		return strconv.FormatFloat(typed, 'f', -1, 64)
	case int:
		return strconv.Itoa(typed)
	case int64:
		return strconv.FormatInt(typed, 10)
	default:
		return ""
	}
}

func firstString(values ...any) string {
	for _, value := range values {
		if result := strings.TrimSpace(stringValue(value)); result != "" {
			return result
		}
	}
	return ""
}

func firstValue(values ...any) any {
	for _, value := range values {
		if value == nil {
			continue
		}
		if text, ok := value.(string); ok && strings.TrimSpace(text) == "" {
			continue
		}
		return value
	}
	return nil
}

func textValue(value any) string { return cleanHTML(stringValue(value)) }

func int64Value(value any) int64 {
	switch typed := value.(type) {
	case json.Number:
		result, _ := typed.Int64()
		return result
	case float64:
		return int64(typed)
	case float32:
		return int64(typed)
	case int:
		return int64(typed)
	case int64:
		return typed
	case string:
		result, _ := strconv.ParseInt(strings.TrimSpace(typed), 10, 64)
		return result
	default:
		return 0
	}
}

func boolValue(value any) bool {
	switch typed := value.(type) {
	case bool:
		return typed
	case string:
		result, _ := strconv.ParseBool(typed)
		return result || typed == "1"
	default:
		return int64Value(value) != 0
	}
}

func unixTime(value any) time.Time {
	seconds := int64Value(value)
	if seconds <= 0 {
		return time.Time{}
	}
	return time.Unix(seconds, 0)
}

func normalizeMediaURL(value string) string {
	value = html.UnescapeString(strings.TrimSpace(value))
	if strings.HasPrefix(value, "//") {
		return "https:" + value
	}
	if strings.HasPrefix(value, "http://") {
		return "https://" + strings.TrimPrefix(value, "http://")
	}
	return value
}

func firstLine(value string) string {
	if index := strings.IndexByte(value, '\n'); index >= 0 {
		return strings.TrimSpace(value[:index])
	}
	return strings.TrimSpace(value)
}

func firstNonEmpty(values ...string) string {
	for _, value := range values {
		if strings.TrimSpace(value) != "" {
			return strings.TrimSpace(value)
		}
	}
	return ""
}
