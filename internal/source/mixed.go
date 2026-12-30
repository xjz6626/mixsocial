package source

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/xjz6626/mixsocial/internal/domain"
)

type Mixed struct {
	readers map[domain.SourceID]Reader
	order   []domain.SourceID
}

func NewMixed(readers ...Reader) *Mixed {
	m := &Mixed{readers: make(map[domain.SourceID]Reader)}
	for _, reader := range readers {
		if reader == nil {
			continue
		}
		if _, exists := m.readers[reader.ID()]; !exists {
			m.order = append(m.order, reader.ID())
		}
		m.readers[reader.ID()] = reader
	}
	return m
}

func (m *Mixed) Sources() []Reader {
	out := make([]Reader, 0, len(m.order))
	for _, id := range m.order {
		out = append(out, m.readers[id])
	}
	return out
}

func (m *Mixed) Feed(ctx context.Context, sourceID domain.SourceID, cursor string) (domain.Page, error) {
	return m.Browse(ctx, sourceID, ChannelRecommend, cursor)
}

func (m *Mixed) Browse(ctx context.Context, sourceID domain.SourceID, channel Channel, cursor string) (domain.Page, error) {
	return m.LoadPage(ctx, PageRequest{Source: sourceID, Channel: channel, Cursor: cursor}, nil)
}

func browse(ctx context.Context, reader Reader, channel Channel, cursor string) (domain.Page, error) {
	if channelReader, ok := reader.(ChannelReader); ok {
		return channelReader.Browse(ctx, channel, cursor)
	}
	if channel == ChannelRecommend {
		return reader.Feed(ctx, cursor)
	}
	return domain.Page{}, fmt.Errorf("不支持%s频道", channel.Label())
}

func (m *Mixed) Search(ctx context.Context, sourceID domain.SourceID, query, cursor string) (domain.Page, error) {
	return m.LoadPage(ctx, PageRequest{Source: sourceID, Query: query, Cursor: cursor}, nil)
}

// PageRequest carries an opaque cursor for one channel or search. A zero
// channel selects search. Timeout applies independently to each reader.
type PageRequest struct {
	Source        domain.SourceID
	Channel       Channel
	Query, Cursor string
	Timeout       time.Duration
}

func (r PageRequest) read(ctx context.Context, reader Reader, cursor string) (domain.Page, error) {
	if r.Channel == "" {
		return reader.Search(ctx, r.Query, cursor)
	}
	return browse(ctx, reader, r.Channel, cursor)
}

type CommentReader interface {
	Comments(context.Context, domain.Ref, string) (domain.CommentPage, error)
}

func (m *Mixed) Comments(ctx context.Context, ref domain.Ref, cursor string) (domain.CommentPage, error) {
	reader, ok := m.readers[ref.Source].(CommentReader)
	if !ok {
		return domain.CommentPage{}, fmt.Errorf("%s 不支持单独加载评论", ref.Source.Label())
	}
	return reader.Comments(ctx, ref, cursor)
}

func (m *Mixed) Detail(ctx context.Context, ref domain.Ref) (domain.Detail, error) {
	reader, ok := m.readers[ref.Source]
	if !ok {
		return domain.Detail{}, fmt.Errorf("unknown source %q", ref.Source)
	}
	return reader.Detail(ctx, ref)
}

func (m *Mixed) Interactor(id domain.SourceID) (Interactor, bool) {
	reader, ok := m.readers[id]
	if !ok {
		return nil, false
	}
	interactor, ok := reader.(Interactor)
	return interactor, ok
}

func (m *Mixed) Supports(id domain.SourceID, capability Capability) bool {
	reader, ok := m.readers[id]
	return ok && reader.Capabilities().Has(capability)
}

func (m *Mixed) RelationshipInteractor(id domain.SourceID) (RelationshipInteractor, bool) {
	reader, ok := m.readers[id]
	if !ok {
		return nil, false
	}
	interactor, ok := reader.(RelationshipInteractor)
	return interactor, ok
}

func (m *Mixed) Authenticator(id domain.SourceID) (Authenticator, bool) {
	reader, ok := m.readers[id]
	if !ok {
		return nil, false
	}
	authenticator, ok := reader.(Authenticator)
	return authenticator, ok
}

func (m *Mixed) CredentialAuthenticator(id domain.SourceID) (CredentialAuthenticator, bool) {
	reader, ok := m.readers[id]
	if !ok {
		return nil, false
	}
	authenticator, ok := reader.(CredentialAuthenticator)
	return authenticator, ok
}

func (m *Mixed) Close() error {
	var errs []error
	for _, id := range m.order {
		if closer, ok := m.readers[id].(interface{ Close() error }); ok {
			if err := closer.Close(); err != nil {
				errs = append(errs, fmt.Errorf("close %s: %w", m.readers[id].Name(), err))
			}
		}
	}
	return errors.Join(errs...)
}

type sourceResult struct {
	id   domain.SourceID
	page domain.Page
	err  error
}

// LoadPage publishes immutable snapshots in configured round-robin order.
// Only live providers have entries in the mixed cursor. A failed provider
// retains its position for retry alongside the next successful page.
func (m *Mixed) LoadPage(ctx context.Context, req PageRequest, publish func(domain.Page)) (domain.Page, error) {
	return m.NewPageLoad(req).Load(ctx, publish)
}

// PageLoad retains the current round of results so a starting reader can
// join it without replaying successful reads or advancing their cursors.
type PageLoad struct {
	mixed     *Mixed
	req       PageRequest
	cursors   map[domain.SourceID]string
	completed map[domain.SourceID]sourceResult
	succeeded bool
}

func (m *Mixed) NewPageLoad(req PageRequest) *PageLoad {
	return &PageLoad{mixed: m, req: req, completed: make(map[domain.SourceID]sourceResult)}
}

func (l *PageLoad) Load(ctx context.Context, publish func(domain.Page)) (domain.Page, error) {
	m, req := l.mixed, l.req
	if len(m.order) == 0 {
		return domain.Page{}, errors.New("no sources configured")
	}
	cursors := make(map[domain.SourceID]string)
	if req.Source != "" {
		if _, ok := m.readers[req.Source]; !ok {
			return domain.Page{}, fmt.Errorf("unknown source %q", req.Source)
		}
		cursors[req.Source] = req.Cursor
	} else if req.Cursor == "" {
		for _, id := range m.order {
			cursors[id] = ""
		}
	} else {
		if err := json.Unmarshal([]byte(req.Cursor), &cursors); err != nil {
			return domain.Page{}, fmt.Errorf("invalid mixed cursor: %w", err)
		}
		if len(cursors) == 0 {
			return domain.Page{}, errors.New("empty mixed cursor")
		}
		for id := range cursors {
			if m.readers[id] == nil {
				return domain.Page{}, fmt.Errorf("unknown source %q", id)
			}
		}
	}

	l.cursors = cursors
	return l.fetch(ctx, cursors, publish)
}

func (l *PageLoad) Deferred(id domain.SourceID) bool {
	return errors.Is(l.completed[id].err, ErrStarting)
}

// Resume is called serially after Load, once the deferred reader is ready.
func (l *PageLoad) Resume(ctx context.Context, id domain.SourceID) (domain.Page, error) {
	return l.fetch(ctx, map[domain.SourceID]string{id: l.cursors[id]}, nil)
}

func (l *PageLoad) fetch(ctx context.Context, readers map[domain.SourceID]string, publish func(domain.Page)) (domain.Page, error) {
	req := l.req
	results := make(chan sourceResult, len(readers))
	for id, cursor := range readers {
		reader := l.mixed.readers[id]
		if startup, ok := reader.(StartupSource); ok {
			if pending, _ := startup.StartupStatus(); pending != nil {
				results <- sourceResult{id: id, err: ErrStarting}
				continue
			}
		}
		go func() {
			timeout := req.Timeout
			if timeout <= 0 {
				timeout = 45 * time.Second
			}
			child, cancel := context.WithTimeout(ctx, timeout)
			defer cancel()
			// Exactly one result even if a reader ignores cancellation.
			stop := context.AfterFunc(child, func() { results <- sourceResult{id: id, err: child.Err()} })
			page, err := req.read(child, reader, cursor)
			if stop() {
				results <- sourceResult{id, page, err}
			}
		}()
	}

	for remaining := len(readers); remaining > 0; remaining-- {
		result := <-results
		l.completed[result.id] = result
		if req.Source != "" {
			return result.page, result.err
		}
		if result.err != nil {
			continue
		}
		l.succeeded = true
		next := result.page.NextCursor
		if !result.page.HasMore || next == "" || next == l.cursors[result.id] {
			delete(l.cursors, result.id)
		} else {
			l.cursors[result.id] = next
		}
		if publish != nil && remaining > 1 && len(result.page.Items) > 0 {
			page, _ := l.mixed.merge(l.completed)
			publish(page)
		}
	}
	page, err := l.mixed.merge(l.completed)
	if !l.succeeded {
		return page, err
	}
	if len(l.cursors) > 0 {
		encoded, err := json.Marshal(l.cursors)
		if err != nil {
			return page, err
		}
		page.HasMore = true
		page.NextCursor = string(encoded)
	}
	return page, nil
}

func (m *Mixed) merge(completed map[domain.SourceID]sourceResult) (domain.Page, error) {
	var page domain.Page
	var errs []error
	for _, id := range m.order {
		result := completed[id]
		if result.err != nil {
			name := m.readers[id].Name()
			errs = append(errs, fmt.Errorf("%s: %w", name, result.err))
			if !errors.Is(result.err, ErrStarting) {
				page.Notices = append(page.Notices, name+"暂不可用: "+oneLine(result.err.Error()))
			}
		} else {
			page.Notices = append(page.Notices, result.page.Notices...)
		}
	}
	for index := 0; ; index++ {
		added := false
		for _, id := range m.order {
			items := completed[id].page.Items
			if index < len(items) {
				page.Items = append(page.Items, items[index])
				added = true
			}
		}
		if !added {
			break
		}
	}
	return page, errors.Join(errs...)
}

func oneLine(s string) string {
	return strings.Join(strings.Fields(s), " ")
}
