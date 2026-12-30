package mobilecore

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"time"

	"github.com/xjz6626/mixsocial/internal/domain"
	"github.com/xjz6626/mixsocial/internal/source"
	"github.com/xjz6626/mixsocial/internal/source/zhihu"
)

type zhihuConfig struct {
	Timeout  string `json:"timeout"`
	PageSize int    `json:"pageSize"`
}

// Zhihu is the gomobile-safe JSON boundary around the pure Go provider.
// Flutter owns durable credential storage; the provider keeps only an
// in-memory cookie jar so credentials never enter ordinary app databases.
type Zhihu struct {
	requests *requests[*zhihu.Provider]
	timeout  time.Duration
	pageSize int
}

func NewZhihu(configJSON string) (*Zhihu, error) {
	var config zhihuConfig
	if strings.TrimSpace(configJSON) != "" {
		if err := json.Unmarshal([]byte(configJSON), &config); err != nil {
			return nil, fmt.Errorf("parse Zhihu mobile config: %w", err)
		}
	}
	timeout := 45 * time.Second
	if config.Timeout != "" {
		parsed, err := time.ParseDuration(config.Timeout)
		if err != nil || parsed <= 0 {
			return nil, fmt.Errorf("invalid Zhihu timeout %q", config.Timeout)
		}
		timeout = parsed
	}
	pageSize := config.PageSize
	if pageSize <= 0 {
		pageSize = 10
	}
	if pageSize > 30 {
		return nil, fmt.Errorf("invalid Zhihu page size %d", pageSize)
	}
	core := &Zhihu{
		timeout:  timeout,
		pageSize: pageSize,
	}
	core.requests = newRequests(timeout, core.newProvider)
	return core, nil
}

func (z *Zhihu) newProvider() *zhihu.Provider {
	return zhihu.New(zhihu.Config{
		Client:   &http.Client{Timeout: z.timeout},
		PageSize: z.pageSize,
	})
}

func (z *Zhihu) BrowseWithRequest(requestID, channel, cursor string) (string, error) {
	parsed := source.Channel(strings.TrimSpace(channel))
	if parsed == "" {
		parsed = source.ChannelRecommend
	}
	op, err := z.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.Browse(op.ctx, parsed, cursor)
	return encode(page, err)
}

func (z *Zhihu) SearchWithRequest(requestID, query, cursor string) (string, error) {
	op, err := z.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.Search(op.ctx, query, cursor)
	return encode(page, err)
}

func (z *Zhihu) DetailWithRequest(requestID, refJSON string) (string, error) {
	ref, err := zhihuRef(refJSON)
	if err != nil {
		return "", err
	}
	op, err := z.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	detail, err := op.provider.Content(op.ctx, ref)
	return encode(detail, err)
}

func (z *Zhihu) AnswersWithRequest(requestID, refJSON, cursor string) (string, error) {
	ref, err := zhihuRef(refJSON)
	if err != nil {
		return "", err
	}
	op, err := z.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.Answers(op.ctx, ref, cursor)
	return encode(page, err)
}

func (z *Zhihu) CommentsWithRequest(requestID, refJSON, cursor string) (string, error) {
	ref, err := zhihuRef(refJSON)
	if err != nil {
		return "", err
	}
	op, err := z.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.Comments(op.ctx, ref, cursor)
	return encode(page, err)
}

func (z *Zhihu) FloorRepliesWithRequest(requestID, refJSON, cursor string) (string, error) {
	ref, err := zhihuRef(refJSON)
	if err != nil {
		return "", err
	}
	op, err := z.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.FloorReplies(op.ctx, ref, cursor)
	return encode(page, err)
}

func (z *Zhihu) LikeWithRequest(requestID, refJSON string, value bool) error {
	ref, err := zhihuRef(refJSON)
	if err != nil {
		return err
	}
	op, err := z.requests.acquire(requestID, write)
	if err != nil {
		return err
	}
	defer op.finish()
	return op.provider.Like(op.ctx, ref, value)
}

func (z *Zhihu) FollowWithRequest(requestID, refJSON string, value bool) error {
	ref, err := relationshipRef(refJSON, domain.SourceZhihu)
	if err != nil {
		return err
	}
	op, err := z.requests.acquire(requestID, write)
	if err != nil {
		return err
	}
	defer op.finish()
	return op.provider.Follow(op.ctx, ref, value)
}

func (z *Zhihu) FollowingWithRequest(requestID, refJSON string) (string, error) {
	ref, err := relationshipRef(refJSON, domain.SourceZhihu)
	if err != nil {
		return "", err
	}
	op, err := z.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	value, err := op.provider.Following(op.ctx, ref)
	return encode(map[string]bool{"following": value}, err)
}

func (z *Zhihu) ProfileWithRequest(requestID, refJSON, cursor string) (string, error) {
	ref, err := relationshipRef(refJSON, domain.SourceZhihu)
	if err != nil {
		return "", err
	}
	op, err := z.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.Profile(op.ctx, ref, cursor)
	return encode(page, err)
}

func (z *Zhihu) FollowingAuthorsWithRequest(requestID, cursor string) (string, error) {
	op, err := z.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	page, err := op.provider.FollowingAuthors(op.ctx, cursor)
	return encode(page, err)
}

func (z *Zhihu) CommentWithRequest(requestID, refJSON, body string) error {
	ref, err := zhihuRef(refJSON)
	if err != nil {
		return err
	}
	op, err := z.requests.acquire(requestID, write)
	if err != nil {
		return err
	}
	defer op.finish()
	return op.provider.Comment(op.ctx, ref, body)
}

func (z *Zhihu) ReplyWithRequest(requestID, refJSON, commentJSON, body string) error {
	ref, err := zhihuRef(refJSON)
	if err != nil {
		return err
	}
	comment, err := zhihuRef(commentJSON)
	if err != nil {
		return fmt.Errorf("invalid Zhihu comment ref: %w", err)
	}
	op, err := z.requests.acquire(requestID, write)
	if err != nil {
		return err
	}
	defer op.finish()
	return op.provider.Reply(op.ctx, ref, comment, body)
}

func (z *Zhihu) LoginWithCredentialRequest(requestID, credential string) (string, error) {
	return z.requests.replace(requestID, credential)
}

func (z *Zhihu) LoginStatusWithRequest(requestID string) (string, error) {
	op, err := z.requests.acquire(requestID, read)
	if err != nil {
		return "", err
	}
	defer op.finish()
	status, err := op.provider.LoginStatus(op.ctx)
	return encode(status, err)
}

func (z *Zhihu) ClearCredential() { z.requests.reset(false) }
func (z *Zhihu) Close()           { z.requests.reset(true) }
func (z *Zhihu) PrepareRequest(requestID string, deadlineMillis int64) error {
	return z.requests.prepare(requestID, deadlineMillis)
}
func (z *Zhihu) DiscardRequest(requestID string) { z.requests.discard(requestID) }
func (z *Zhihu) Cancel(requestID string)         { z.requests.cancel(requestID) }

func zhihuRef(value string) (domain.Ref, error) {
	var ref domain.Ref
	if err := json.Unmarshal([]byte(value), &ref); err != nil {
		return domain.Ref{}, fmt.Errorf("parse Zhihu ref: %w", err)
	}
	if ref.Source == "" {
		ref.Source = domain.SourceZhihu
	}
	if ref.Source != domain.SourceZhihu || strings.TrimSpace(ref.ID) == "" {
		return domain.Ref{}, fmt.Errorf("invalid Zhihu ref")
	}
	return ref, nil
}
