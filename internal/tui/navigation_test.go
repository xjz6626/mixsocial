package tui

import (
	"context"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"testing"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/xjz6626/mixsocial/internal/domain"
	"github.com/xjz6626/mixsocial/internal/source"
	"github.com/xjz6626/mixsocial/internal/source/demo"
)

func send(m *Model, msg tea.Msg) tea.Cmd {
	updated, cmd := m.Update(msg)
	*m = updated.(Model)
	return cmd
}

func press(m *Model, key string) tea.Cmd {
	return send(m, tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune(key)})
}

type feedReader struct {
	*prefetchTestProvider
	id    domain.SourceID
	fetch func(context.Context, string, string) (domain.Page, error)
}

func (r feedReader) ID() domain.SourceID { return r.id }
func (r feedReader) Feed(ctx context.Context, cursor string) (domain.Page, error) {
	return r.fetch(ctx, "", cursor)
}
func (r feedReader) Search(ctx context.Context, query, cursor string) (domain.Page, error) {
	return r.fetch(ctx, query, cursor)
}

func topic(source domain.SourceID, id string) domain.Item {
	return domain.Item{Ref: domain.Ref{Source: source, ID: id}, Title: id}
}

func TestProgressiveFeedPreservesSelectionAndAppendsByID(t *testing.T) {
	release := make(chan struct{})
	slow := feedReader{id: domain.SourceTieba, fetch: func(ctx context.Context, query, cursor string) (domain.Page, error) {
		select {
		case <-release:
		case <-ctx.Done():
			return domain.Page{}, ctx.Err()
		}
		return domain.Page{Items: []domain.Item{topic(domain.SourceTieba, "1")}}, nil
	}}
	fast := feedReader{id: domain.SourceZhihu, fetch: func(ctx context.Context, query, cursor string) (domain.Page, error) {
		if cursor == "" {
			return domain.Page{Items: []domain.Item{topic(domain.SourceZhihu, "1"), topic(domain.SourceZhihu, "2")}, HasMore: true, NextCursor: "page2"}, nil
		}
		if cursor != "page2" {
			return domain.Page{}, errors.New("wrong cursor")
		}
		duplicate := topic(domain.SourceZhihu, "2")
		duplicate.Ref.Token = "rotated"
		return domain.Page{Items: []domain.Item{duplicate, topic(domain.SourceZhihu, "3")}}, nil
	}}
	m := New(source.NewMixed(slow, fast), time.Second)
	if !m.busy {
		t.Fatal("initial fetch is idle")
	}
	next := send(&m, m.Init()())
	if m.busy || next == nil || !m.pageLoading || len(m.items) != 2 {
		t.Fatal("fast results not interactive")
	}
	press(&m, "j")
	close(release)
	send(&m, next())
	if len(m.items) != 3 || m.items[0].Ref.Source != domain.SourceTieba || m.selected != 2 || m.currentRef().ID != "2" {
		t.Fatalf("merged %+v selected %d", m.items, m.selected)
	}
	more := press(&m, "j")
	if more == nil || !m.busy {
		t.Fatal("end did not page")
	}
	send(&m, more())
	if len(m.items) != 4 || m.items[2].Ref.Token != "" || m.currentRef().ID != "3" || press(&m, "n") != nil {
		t.Fatalf("appended %+v selected %d", m.items, m.selected)
	}
}

func TestSearchPagingAndStaleFeed(t *testing.T) {
	reader := feedReader{id: domain.SourceXHS, fetch: func(ctx context.Context, query, cursor string) (domain.Page, error) {
		return domain.Page{Items: []domain.Item{topic(domain.SourceXHS, query+"-"+cursor)}, HasMore: cursor == "", NextCursor: "more"}, nil
	}}
	m := New(source.NewMixed(reader), time.Second)
	old := m.Init()()
	search := func(query string) tea.Cmd {
		press(&m, "/")
		m.input.SetValue(query)
		return send(&m, tea.KeyMsg{Type: tea.KeyEnter})
	}
	stale := search("first")()
	fresh := search("second")
	send(&m, old)
	send(&m, stale)
	if !m.busy || len(m.items) != 0 {
		t.Fatal("superseded results affected outstanding search")
	}
	send(&m, fresh())
	more := press(&m, "n")
	send(&m, more())
	if m.query != "second" || m.selected != 0 || len(m.items) != 2 || m.items[1].Ref.ID != "second-more" {
		t.Fatalf("unexpected search %+v", m.items)
	}
}

func TestSwitchDiscardsDetailAndClearsActions(t *testing.T) {
	m := New(source.NewMixed(demo.New()), time.Second)
	send(&m, m.Init()())
	enter := tea.KeyMsg{Type: tea.KeyEnter}
	stale := send(&m, enter)()
	load := send(&m, tea.KeyMsg{Type: tea.KeyTab})
	send(&m, stale)
	if !m.busy || m.mode != listView || m.detail != nil || m.currentRef().ID != "" {
		t.Fatal("stale detail changed selection or busy flag")
	}
	send(&m, load())
	open := send(&m, enter)
	send(&m, open())
	if m.mode != detailView {
		t.Fatal("detail unavailable")
	}
	load = send(&m, tea.KeyMsg{Type: tea.KeyTab})
	if m.mode != listView || m.detail != nil || m.currentRef().ID != "" || m.detailKey != "" || len(m.viewport.blocks) != 0 {
		t.Fatal("actionable detail survived tab")
	}
	send(&m, load())
	open = send(&m, enter)
	send(&m, open())
	press(&m, "b")
	if m.mode != listView || m.detail != nil || m.currentRef().ID == "" {
		t.Fatal("back did not restore list target")
	}
}

type writableReader struct {
	*demo.Provider
	writes int
}

func (*writableReader) Capabilities() source.Capability                { return source.CapabilityLike }
func (r *writableReader) Like(context.Context, domain.Ref, bool) error { r.writes++; return nil }
func (*writableReader) Favorite(context.Context, domain.Ref, bool) error {
	panic("unexpected favorite")
}
func (*writableReader) Comment(context.Context, domain.Ref, string) error {
	panic("unexpected comment")
}
func (*writableReader) Reply(context.Context, domain.Ref, domain.Ref, string) error {
	panic("unexpected reply")
}

func TestRepeatedConfirmationDispatchesOneMutation(t *testing.T) {
	r := &writableReader{Provider: demo.New()}
	m := New(source.NewMixed(r), time.Second)
	send(&m, m.Init()())
	press(&m, "l")
	if m.pending == nil {
		t.Fatal("missing confirmation")
	}
	cmd := press(&m, "y")
	if cmd == nil || m.pending != nil || m.inFlightMutation == nil || !m.busy {
		t.Fatal("confirmation was not consumed")
	}
	for _, key := range []string{"y", "Y", "l", "y"} {
		if press(&m, key) != nil {
			t.Fatalf("%q dispatched again", key)
		}
	}
	send(&m, cmd())
	if r.writes != 1 || !m.items[0].Liked || m.busy || m.inFlightMutation != nil {
		t.Fatalf("writes %d busy %t", r.writes, m.busy)
	}
}

type commentReader struct {
	*prefetchTestProvider
	calls int
}

func (*commentReader) ID() domain.SourceID { return domain.SourceZhihu }
func (r *commentReader) Comments(_ context.Context, ref domain.Ref, cursor string) (domain.CommentPage, error) {
	r.calls++
	if ref.ID != "post" || cursor != "" {
		return domain.CommentPage{}, errors.New("wrong target")
	}
	return domain.CommentPage{Comments: []domain.Comment{{Body: "recovered"}}}, nil
}

func TestZhihuCommentsFailureAndRetry(t *testing.T) {
	item := topic(domain.SourceZhihu, "post")
	r := &commentReader{prefetchTestProvider: &prefetchTestProvider{items: []domain.Item{item}, calls: map[string]int{}, details: map[string]domain.Detail{"post": {Item: item, CommentsError: "offline"}}}}
	m := New(source.NewMixed(r), time.Second)
	m.resize(100, 32)
	send(&m, m.Init()())
	open := send(&m, tea.KeyMsg{Type: tea.KeyEnter})
	send(&m, open())
	if view := m.View(); !strings.Contains(view, "offline") || !strings.Contains(view, "按 r 重试") || strings.Contains(view, "评论 0") {
		t.Fatal(view)
	}
	retry := press(&m, "r")
	send(&m, retry())
	if r.calls != 1 || r.prefetchTestProvider.calls["post"] != 1 || m.detail.CommentsError != "" || !strings.Contains(m.View(), "recovered") {
		t.Fatal(m.View())
	}
}

func TestPrefetchSlotsSurviveGenerationChange(t *testing.T) {
	p := &prefetchTestProvider{calls: map[string]int{}}
	m := New(source.NewMixed(p), time.Second)
	items := []domain.Item{topic(p.ID(), "1"), topic(p.ID(), "2"), topic(p.ID(), "3")}
	old := m.beginPagePrefetch(items)
	ctx := m.prefetchCtx
	for range 20 {
		if cmds := m.beginPagePrefetch(items); len(cmds) != 0 {
			t.Fatal("stacked speculative commands")
		}
	}
	if !errors.Is(ctx.Err(), context.Canceled) {
		t.Fatal("old context still active")
	}
	for _, cmd := range old {
		msg := cmd().(prefetchDetailMsg)
		if !errors.Is(msg.err, context.Canceled) {
			t.Fatal(msg.err)
		}
		if send(&m, msg) == nil {
			t.Fatal("slot not reused by latest generation")
		}
	}
	if len(p.calls) != 0 || m.detailPrefetchActive != detailPrefetchConcurrency {
		t.Fatal("obsolete prefetch executed")
	}
	ctx = m.prefetchCtx
	m.startDetail(items[0])
	if !errors.Is(ctx.Err(), context.Canceled) {
		t.Fatal("detail did not cancel prefetch")
	}
}

func TestObsoleteLoginAndMediaCannotChangeNewView(t *testing.T) {
	reader := authDemo{Provider: demo.New(), image: testPNG(t, 29, 29)}
	m := New(source.NewMixed(reader), time.Second)
	m.filterIndex = 1
	m.resize(96, 32)
	qr := press(&m, "L")()
	load := send(&m, tea.KeyMsg{Type: tea.KeyTab})
	if send(&m, qr) != nil || !m.busy || m.mode != listView || m.loginQR != nil {
		t.Fatal("obsolete QR opened")
	}
	send(&m, load())
	item := m.items[0]
	m.backToList()
	m.openDetail(domain.Detail{Item: item}, item)
	old := mediaLoadedMsg{request: m.requestID(), ref: item.Ref, layout: m.layout, url: "old", err: errors.New("stale")}
	press(&m, "b")
	send(&m, tea.KeyMsg{Type: tea.KeyEnter})
	send(&m, old)
	if m.mode != detailView || m.mediaFailed != 0 || len(m.mediaPreviews) != 0 {
		t.Fatal("old media affected reopened detail")
	}
}

func TestInProgressMediaPrefetchStopsOnNavigation(t *testing.T) {
	m := New(source.NewMixed(demo.New()), time.Second)
	m.mediaCache.directory = ""
	m.beginPagePrefetch(nil)
	started := make(chan struct{})
	m.mediaCache.transport = mediaRoundTripFunc(func(r *http.Request) (*http.Response, error) {
		close(started)
		<-r.Context().Done()
		return nil, r.Context().Err()
	})
	item := topic(domain.SourceXHS, "post")
	item.Media = []domain.Media{{Kind: "image", URL: "https://img.xhscdn.com/a.png"}}
	m.enqueueDetailMedia(domain.Detail{Item: item})
	cmd := m.startMediaPrefetches()[0]
	done := make(chan prefetchMediaMsg, 1)
	go func() { done <- cmd().(prefetchMediaMsg) }()
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("missing media request")
	}
	send(&m, tea.KeyMsg{Type: tea.KeyTab})
	select {
	case msg := <-done:
		if !errors.Is(msg.err, context.Canceled) {
			t.Fatalf("media request ended with %v", msg.err)
		}
		send(&m, msg)
		if m.mediaPrefetchActive != 0 || m.mediaPrefetchFailed != 0 {
			t.Fatal("obsolete media updated counters")
		}
	case <-time.After(time.Second):
		t.Fatal("media request survived tab")
	}
}

type startingFeedReader struct {
	feedReader
	ready chan struct{}
}

func (r startingFeedReader) StartupStatus() (<-chan struct{}, error) {
	select {
	case <-r.ready:
		return nil, nil
	default:
		return r.ready, nil
	}
}

func (r startingFeedReader) RetryStartup() <-chan struct{} { return nil }

func TestMixedStartupResumesDeferredReader(t *testing.T) {
	for _, order := range []string{"after page", "before page delivery", "after pagination"} {
		t.Run(order, func(t *testing.T) {
			var otherCalls, xhsCalls int
			other := feedReader{id: domain.SourceTieba, fetch: func(_ context.Context, _, cursor string) (domain.Page, error) {
				otherCalls++
				switch cursor {
				case "":
					return domain.Page{Items: []domain.Item{topic(domain.SourceTieba, "a"), topic(domain.SourceTieba, "b")}, HasMore: true, NextCursor: "second"}, nil
				case "second":
					return domain.Page{Items: []domain.Item{topic(domain.SourceTieba, "c")}}, nil
				default:
					return domain.Page{}, errors.New("unexpected cursor")
				}
			}}
			xhs := startingFeedReader{ready: make(chan struct{}), feedReader: feedReader{id: domain.SourceXHS, fetch: func(_ context.Context, _, cursor string) (domain.Page, error) {
				xhsCalls++
				if cursor != "" {
					return domain.Page{}, errors.New("unexpected XHS cursor")
				}
				return domain.Page{Items: []domain.Item{topic(domain.SourceXHS, "note")}}, nil
			}}}
			m := New(source.NewMixed(other, xhs), time.Second)
			init := m.Init()().(tea.BatchMsg)
			deliverPage := func(cmd tea.Cmd) tea.Cmd {
				msg := cmd().(pageMsg)
				for msg.next != nil {
					msg = send(&m, msg)().(pageMsg)
				}
				if order == "before page delivery" {
					close(xhs.ready)
					send(&m, init[1]())
				}
				return send(&m, msg)
			}
			resume := deliverPage(init[0])
			if m.busy || len(m.items) != 2 || xhsCalls != 0 {
				t.Fatal("deferred reader blocked or joined the initial page")
			}
			press(&m, "j")
			m.items[m.selected].Liked = true
			if order == "after pagination" {
				deliverPage(press(&m, "n"))
			}
			generation, start, calls := m.feedGeneration, m.pageStart, otherCalls
			if order != "before page delivery" {
				close(xhs.ready)
				resume = send(&m, init[1]())
			}
			if resume == nil || m.busy {
				t.Fatal("missing background startup read")
			}
			send(&m, resume())
			if m.feedGeneration != generation || m.pageStart != start || m.currentRef().ID != "b" || !m.items[m.selected].Liked {
				t.Fatal("startup changed the feed, selection or local mutation")
			}
			if otherCalls != calls || xhsCalls != 1 || m.pageLoading || send(&m, startupMsg(domain.SourceXHS)) != nil {
				t.Fatal("startup replayed a reader or left a pending page")
			}
			if order != "after pagination" {
				if len(m.items) != 3 || m.items[1].Ref.ID != "note" {
					t.Fatalf("unexpected mixed order: %+v", m.items)
				}
				more := press(&m, "n")
				if more == nil {
					t.Fatal("lost Tieba cursor")
				}
				send(&m, more())
			}
			wantLast := "c"
			if order == "after pagination" {
				wantLast = "note"
			}
			if len(m.items) != 4 || m.cursor != "" || otherCalls != 2 || xhsCalls != 1 || m.items[3].Ref.ID != wantLast {
				t.Fatalf("wrong final page: %+v, cursor %q, reads %d/%d", m.items, m.cursor, otherCalls, xhsCalls)
			}
		})
	}
}

func TestDetailCacheEvictsOldestAcrossPages(t *testing.T) {
	provider := &prefetchTestProvider{calls: make(map[string]int), details: make(map[string]domain.Detail)}
	for i := range detailCacheLimit + 2 {
		id := strconv.Itoa(i)
		provider.details[id] = domain.Detail{Item: topic(provider.ID(), id)}
	}
	reader := feedReader{prefetchTestProvider: provider, id: provider.ID(), fetch: func(_ context.Context, _, cursor string) (domain.Page, error) {
		if cursor == "" {
			return domain.Page{Items: []domain.Item{provider.details["0"].Item, provider.details["1"].Item}, HasMore: true, NextCursor: "next"}, nil
		}
		var page domain.Page
		for i := range detailCacheLimit {
			page.Items = append(page.Items, provider.details[strconv.Itoa(i+2)].Item)
		}
		return page, nil
	}}
	m := New(source.NewMixed(reader), time.Second)
	m = drainModelCommands(t, m, m.Init())
	more := press(&m, "n")
	m = drainModelCommands(t, m, more)
	cached := func(i int) bool {
		_, ok := m.detailCache[refCacheKey(m.items[i].Ref)]
		return ok
	}
	if len(m.detailCache) != detailCacheLimit || !cached(0) || cached(1) || cached(2) || !cached(detailCacheLimit+1) {
		t.Fatalf("unexpected FIFO eviction: %v", m.detailOrder)
	}
	send(&m, tea.KeyMsg{Type: tea.KeyEnter})
	m.selected = 3
	m.cacheDetail(refCacheKey(m.items[1].Ref), provider.details["1"])
	if len(m.detailOrder) != detailCacheLimit || !cached(0) || !cached(3) || cached(4) {
		t.Fatal("cache update duplicated a slot or evicted the open or selected detail")
	}
	press(&m, "r")
	if len(m.detailCache) != 0 || len(m.detailOrder) != 0 {
		t.Fatal("refresh retained old cache entries")
	}
}
