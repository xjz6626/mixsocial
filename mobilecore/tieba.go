// Package mobilecore exposes a gomobile-friendly JSON boundary around the
// existing Go sources. Only strings, integers, booleans, byte slices and
// exported concrete types should cross this package boundary.
package mobilecore

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"time"

	"github.com/xjz6626/mixsocial/internal/domain"
	"github.com/xjz6626/mixsocial/internal/source"
	"github.com/xjz6626/mixsocial/internal/source/tieba"
)

type tiebaConfig struct {
	Forums  []string `json:"forums"`
	Timeout string   `json:"timeout"`
}

// Tieba is safe for calls from platform-channel worker threads. Login state is
// intentionally kept in memory: the Flutter layer stores the imported BDUSS in
// Android Keystore / Apple Keychain and restores it after process startup.
type Tieba struct {
	requests *requests[*tieba.Provider]
	timeout  time.Duration
	forums   []string
}

func NewTieba(configJSON string) (*Tieba, error) {
	var config tiebaConfig
	if strings.TrimSpace(configJSON) != "" {
		if err := json.Unmarshal([]byte(configJSON), &config); err != nil {
			return nil, fmt.Errorf("parse Tieba mobile config: %w", err)
		}
	}
	timeout := 45 * time.Second
	if config.Timeout != "" {
		parsed, err := time.ParseDuration(config.Timeout)
		if err != nil || parsed <= 0 {
			return nil, fmt.Errorf("invalid Tieba timeout %q", config.Timeout)
		}
		timeout = parsed
	}
	core := &Tieba{
		timeout: timeout,
		forums:  append([]string(nil), config.Forums...),
	}
	core.requests = newRequests(timeout, core.newProvider)
	return core, nil
}

func (t *Tieba) newProvider() *tieba.Provider {
	return tieba.New(tieba.Config{
		FRSURL: "https://tiebac.baidu.com/c/f/frs/page?cmd=301001",
		Client: &http.Client{Timeout: t.timeout},
		Forums: append([]string(nil), t.forums...),
		// BrowserPath and SessionPath stay empty on mobile. Login is owned by the
		// visible WebView / secure Flutter storage rather than Rod or a JSON file.
	})
}

func (t *Tieba) Browse(channel, cursor string) (string, error) {
	return t.BrowseWithRequest("", channel, cursor)
}

func (t *Tieba) BrowseWithRequest(requestID, channel, cursor string) (string, error) {
	parsed := source.Channel(strings.TrimSpace(channel))
	if parsed == "" {
		parsed = source.ChannelRecommend
	}
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.Browse(op.ctx, parsed, cursor)
	return encode(page, err)
}

func (t *Tieba) Search(query, cursor string) (string, error) {
	return t.SearchWithRequest("", query, cursor)
}

func (t *Tieba) SearchWithRequest(requestID, query, cursor string) (string, error) {
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.Search(op.ctx, query, cursor)
	return encode(page, err)
}

func (t *Tieba) ForumWithRequest(requestID, forum, cursor string, sortType int) (string, error) {
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.Forum(op.ctx, forum, cursor, sortType)
	return encode(page, err)
}

func (t *Tieba) SearchForumWithRequest(requestID, forum, query, cursor string) (string, error) {
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.SearchForumThreads(op.ctx, forum, query, cursor)
	return encode(page, err)
}

func (t *Tieba) FollowingForumsWithRequest(requestID string) (string, error) {
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	forums, err := op.provider.FollowingForums(op.ctx)
	return encode(forums, err)
}

func (t *Tieba) FollowingForumDetailsWithRequest(requestID string) (string, error) {
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	forums, err := op.provider.FollowingForumDetails(op.ctx)
	return encode(forums, err)
}

func (t *Tieba) FollowingAuthorsWithRequest(requestID, cursor string) (string, error) {
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.FollowingAuthors(op.ctx, cursor)
	return encode(page, err)
}

func (t *Tieba) FollowWithRequest(requestID, refJSON string, value bool) error {
	ref, err := relationshipRef(refJSON, domain.SourceTieba)
	if err != nil {
		return err
	}
	op, err := t.requests.acquire(requestID, write)
	if err != nil {
		return err
	}
	defer op.finish()
	return op.provider.Follow(op.ctx, ref, value)
}

func (t *Tieba) FollowingWithRequest(requestID, refJSON string) (string, error) {
	ref, err := relationshipRef(refJSON, domain.SourceTieba)
	if err != nil {
		return "", err
	}
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	value, err := op.provider.Following(op.ctx, ref)
	return encode(map[string]bool{"following": value}, err)
}

func (t *Tieba) FollowForumWithRequest(requestID, forum string, value bool) error {
	op, err := t.requests.acquire(requestID, write)
	if err != nil {
		return err
	}
	defer op.finish()
	return op.provider.FollowForum(op.ctx, forum, value)
}

func (t *Tieba) ForumFollowingWithRequest(requestID, forum string) (string, error) {
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	value, err := op.provider.ForumFollowing(op.ctx, forum)
	return encode(map[string]bool{"following": value}, err)
}

func relationshipRef(refJSON string, sourceID domain.SourceID) (domain.ProfileRef, error) {
	var ref domain.ProfileRef
	if json.Unmarshal([]byte(refJSON), &ref) != nil || ref.Source != sourceID || strings.TrimSpace(ref.ID) == "" || strings.Trim(ref.ID, "0") == "" {
		return domain.ProfileRef{}, fmt.Errorf("无效的作者关注引用")
	}
	return ref, nil
}

func (t *Tieba) ProfileWithRequest(requestID, refJSON, cursor string) (string, error) {
	var ref domain.ProfileRef
	if err := json.Unmarshal([]byte(refJSON), &ref); err != nil {
		return "", fmt.Errorf("无效的贴吧用户引用")
	}
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.Profile(op.ctx, ref, cursor)
	return encode(page, err)
}

func (t *Tieba) Detail(refJSON string) (string, error) {
	return t.DetailWithRequest("", refJSON)
}

func (t *Tieba) DetailWithRequest(requestID, refJSON string) (string, error) {
	return t.DetailPageWithRequest(requestID, refJSON, "", false, false)
}

func (t *Tieba) DetailPageWithRequest(requestID, refJSON, cursor string, reverse, onlyOriginalPoster bool) (string, error) {
	var ref domain.Ref
	if err := json.Unmarshal([]byte(refJSON), &ref); err != nil {
		return "", fmt.Errorf("parse Tieba ref: %w", err)
	}
	if ref.Source == "" {
		ref.Source = domain.SourceTieba
	}
	if ref.Source != domain.SourceTieba || strings.TrimSpace(ref.ID) == "" {
		return "", fmt.Errorf("invalid Tieba ref")
	}
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	detail, err := op.provider.DetailPage(op.ctx, ref, cursor, reverse, onlyOriginalPoster)
	return encode(detail, err)
}

func (t *Tieba) FloorRepliesWithRequest(requestID, refJSON, cursor string) (string, error) {
	var ref domain.Ref
	if err := json.Unmarshal([]byte(refJSON), &ref); err != nil {
		return "", fmt.Errorf("parse Tieba floor ref: %w", err)
	}
	if ref.Source == "" {
		ref.Source = domain.SourceTieba
	}
	if ref.Source != domain.SourceTieba || strings.TrimSpace(ref.ID) == "" || strings.TrimSpace(ref.ParentID) == "" {
		return "", fmt.Errorf("invalid Tieba floor ref")
	}
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.FloorReplies(op.ctx, ref, cursor)
	return encode(page, err)
}

func (t *Tieba) LoginWithCredential(credential string) (string, error) {
	return t.LoginWithCredentialRequest("", credential)
}

func (t *Tieba) LoginWithCredentialRequest(requestID, credential string) (string, error) {
	return t.requests.replace(requestID, credential)
}

// LoginStatusWithRequest checks the existing session without replacing the provider.
func (t *Tieba) LoginStatusWithRequest(requestID string) (string, error) {
	op, err := t.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	status, err := op.provider.LoginStatus(op.ctx)
	return encode(status, err)
}

func (t *Tieba) ClearCredential() { t.requests.reset(false) }
func (t *Tieba) Close()           { t.requests.reset(true) }
func (t *Tieba) PrepareRequest(requestID string, deadlineMillis int64) error {
	return t.requests.prepare(requestID, deadlineMillis)
}
func (t *Tieba) DiscardRequest(requestID string) { t.requests.discard(requestID) }
func (t *Tieba) Cancel(requestID string)         { t.requests.cancel(requestID) }

func encode(value any, err error) (string, error) {
	if err != nil {
		return "", err
	}
	encoded, err := json.Marshal(value)
	if err != nil {
		return "", err
	}
	return string(encoded), nil
}
