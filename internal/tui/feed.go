package tui

import (
	"context"
	"errors"
	"fmt"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/xjz6626/mixsocial/internal/domain"
	"github.com/xjz6626/mixsocial/internal/source"
)

type startupMsg domain.SourceID

func waitStartup(id domain.SourceID, pending <-chan struct{}) tea.Cmd {
	return func() tea.Msg {
		<-pending
		return startupMsg(id)
	}
}

func (m Model) Init() tea.Cmd {
	commands := []tea.Cmd{m.pageCmd()}
	for id, startup := range m.startups {
		if pending, _ := startup.StartupStatus(); pending != nil {
			commands = append(commands, waitStartup(id, pending))
		}
	}
	return tea.Batch(commands...)
}

func (m Model) startupTarget() domain.SourceID {
	id := m.filters[m.filterIndex]
	if id == "" && len(m.filters) == 2 {
		return m.filters[1]
	}
	return id
}

// Startup and the last page snapshot can arrive in either order. Transfer
// the load to one command at a time and keep the feed generation unchanged.
func (m *Model) resumeMixedPage(load *source.PageLoad) tea.Cmd {
	m.deferred = nil
	for id, startup := range m.startups {
		if !load.Deferred(id) {
			continue
		}
		pending, err := startup.StartupStatus()
		if pending != nil {
			m.deferred = load
			continue
		}
		if err != nil {
			continue
		}
		request, ctx := m.feedID(), m.feedCtx
		m.deferred = nil
		m.pageLoading = true
		return func() tea.Msg {
			page, err := load.Resume(ctx, id)
			return pageMsg{request: request, page: page, err: err, load: load, resumed: id}
		}
	}
	return nil
}

func (m Model) finishStartup(id domain.SourceID) (tea.Model, tea.Cmd) {
	if m.deferred != nil {
		cmd := m.resumeMixedPage(m.deferred)
		return m, cmd
	}
	if !m.waitingForStartup || m.startupTarget() != id || m.busy || m.mode != listView {
		return m, nil
	}
	pending, err := m.startups[id].StartupStatus()
	if pending != nil {
		return m, nil
	}
	m.waitingForStartup = false
	if err != nil {
		m.status = id.Label() + "启动失败，按 r 重试: " + err.Error()
		return m, nil
	}
	cmd := m.startPage(false, false, "正在加载来源："+id.Label())
	return m, cmd
}

// A page can keep arriving while a detail or login request is active.
type feedState struct {
	startups          map[domain.SourceID]source.StartupSource
	waitingForStartup bool
	deferred          *source.PageLoad

	filters      []domain.SourceID
	filterIndex  int
	channels     []source.Channel
	channelIndex int
	items        []domain.Item
	selected     int
	query        string
	notices      []string

	switchingSource, loginAfterBusy bool
	feedCtx                         context.Context
	cancelFeed                      context.CancelFunc
	feedGeneration                  int
	pageLoading, waitingPage        bool
	pageStart                       int
	advance                         bool
	cursor                          string
	pageStatus                      string
}

type pageMsg struct {
	request requestID
	page    domain.Page
	err     error
	next    <-chan pageMsg
	load    *source.PageLoad
	resumed domain.SourceID
}

func (m Model) feedID() requestID {
	id := m.requestID()
	id.generation = m.feedGeneration
	return id
}

func (m *Model) resetFeed() {
	if m.cancelFeed != nil {
		m.cancelFeed()
	}
	m.feedCtx, m.cancelFeed = context.WithCancel(context.Background())
	m.feedGeneration++
	m.deferred = nil
	m.pageLoading, m.waitingPage, m.busy = true, true, true
	m.waitingForStartup = false
	m.switchingSource, m.loginAfterBusy = false, false
}

func (m *Model) startPage(more, advance bool, status string) tea.Cmd {
	m.backToList()
	m.resetFeed()
	if !more {
		m.items = nil
		m.selected = 0
		m.cursor = ""
		m.detailCache = make(map[string]domain.Detail)
		m.detailOrder = nil
	}
	m.pageStart = len(m.items)
	m.advance = advance
	m.status = status
	m.pageStatus = ""
	m.notices = nil
	return m.pageCmd()
}

func (m Model) refresh() (tea.Model, tea.Cmd) {
	id := m.startupTarget()
	if startup := m.startups[id]; startup != nil {
		if pending := startup.RetryStartup(); pending != nil {
			m.backToList()
			m.cancelFeed()
			m.feedGeneration++
			m.pageLoading, m.waitingPage = false, false
			m.waitingForStartup = true
			m.status = id.Label() + "启动中…"
			return m, waitStartup(id, pending)
		}
	}
	cmd := m.startPage(false, false, "正在刷新…")
	return m, cmd
}

func (m Model) loadMore(advance bool) (tea.Model, tea.Cmd) {
	if m.pageLoading || m.cursor == "" {
		return m, nil
	}
	cmd := m.startPage(true, advance, "正在加载更多…")
	return m, cmd
}

func (m Model) pageCmd() tea.Cmd {
	id := m.feedID()
	req := source.PageRequest{Source: id.source, Query: id.query, Channel: id.channel, Cursor: m.cursor, Timeout: m.timeout}
	if req.Query != "" {
		req.Channel = ""
	}
	return func() tea.Msg {
		// At most one emission per reader, so navigation can abandon a stream
		// without leaving a producer waiting for a Bubble Tea command.
		updates := make(chan pageMsg, len(m.filters))
		go func() {
			load := m.mixed.NewPageLoad(req)
			page, err := load.Load(m.feedCtx, func(page domain.Page) {
				updates <- pageMsg{request: id, page: page, next: updates}
			})
			updates <- pageMsg{request: id, page: page, err: err, load: load}
		}()
		return <-updates
	}
}

type itemID struct {
	source   domain.SourceID
	kind, id string
}

func canonicalID(ref domain.Ref) itemID { return itemID{ref.Source, ref.Kind, ref.ID} }

// A snapshot replaces only the unfinished page. Token rotation and changes
// in provider completion order must not move the selection to another item.
func (m *Model) mergePage(items []domain.Item) {
	var selected itemID
	if len(m.items) > 0 {
		selected = canonicalID(m.items[m.selected].Ref)
	}
	// Keep local mutations made while other providers were still loading.
	previous := make(map[itemID]domain.Item, len(m.items)-m.pageStart)
	for _, item := range m.items[m.pageStart:] {
		previous[canonicalID(item.Ref)] = item
	}
	seen := make(map[itemID]bool, m.pageStart+len(items))
	m.items = m.items[:m.pageStart]
	for _, item := range m.items {
		seen[canonicalID(item.Ref)] = true
	}
	for _, item := range items {
		id := canonicalID(item.Ref)
		if seen[id] {
			continue
		}
		seen[id] = true
		if prior, ok := previous[id]; ok {
			item = prior
		}
		if id == selected {
			m.selected = len(m.items)
		}
		m.items = append(m.items, item)
	}
	if m.advance && len(m.items) > m.pageStart {
		m.selected = m.pageStart
		m.advance = false
	}
	m.selected = clamp(m.selected, 0, max(0, len(m.items)-1))
}

func (m Model) receivePage(msg pageMsg) (tea.Model, tea.Cmd) {
	if msg.request != m.feedID() || !m.pageLoading {
		return m, nil
	}
	m.pageLoading = msg.next != nil
	if m.waitingPage {
		m.waitingPage = false
		m.switchingSource = false
		m.busy = false
	}
	m.mergePage(msg.page.Items)
	m.notices = msg.page.Notices
	m.waitingForStartup = errors.Is(msg.err, source.ErrStarting) && m.startups[m.startupTarget()] != nil
	switch {
	case msg.err != nil:
		m.pageStatus = msg.err.Error()
	case len(m.items) == 0:
		m.pageStatus = "没有找到条目"
	case m.query != "":
		m.pageStatus = fmt.Sprintf("“%s” · %d 条", m.query, len(m.items))
	default:
		m.pageStatus = fmt.Sprintf("%s · %d 条", m.currentChannel().Label(), len(m.items))
	}
	if m.pageLoading {
		m.pageStatus += " · 其他来源加载中…"
	} else if msg.err == nil {
		if msg.page.HasMore && (msg.resumed != "" || msg.page.NextCursor != m.cursor) {
			m.cursor = msg.page.NextCursor
		} else {
			m.cursor = ""
		}
	}
	active := m.mode == listView && !m.busy && m.inputMode == inputNone && m.pending == nil
	if active {
		m.status = m.pageStatus
	}
	var next tea.Cmd
	if msg.next != nil {
		next = func() tea.Msg { return <-msg.next }
	}
	if msg.load != nil && m.startupTarget() == "" {
		next = m.resumeMixedPage(msg.load)
	}
	if m.loginAfterBusy {
		m.loginAfterBusy = false
		if active {
			updated, login := m.startLogin()
			return updated, tea.Batch(next, login)
		}
	}
	if next != nil {
		return m, next
	}
	if m.waitingForStartup {
		return m.finishStartup(m.startupTarget())
	}
	if !active || msg.err != nil {
		return m, nil
	}
	items := m.items[m.pageStart:]
	var commands []tea.Cmd
	if msg.resumed != "" && m.prefetchCtx != nil {
		for _, item := range items {
			if item.Ref.Source == msg.resumed {
				m.queueDetailPrefetch(item)
			}
		}
		commands = m.startDetailPrefetches()
	} else {
		commands = m.beginPagePrefetch(items)
	}
	m.updatePrefetchStatus()
	return m, tea.Batch(commands...)
}
