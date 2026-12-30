package tui

import (
	"context"
	"fmt"
	"slices"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/xjz6626/mixsocial/internal/domain"
)

const detailCacheLimit = 128

type detailState struct {
	detailKey       string
	detail          *domain.Detail
	commentSelected int
	viewport        detailViewport
	viewportReady   bool
	layout          int
	mediaPreviews   map[string]mediaPreview
	mediaLoading    int
	mediaFailed     int
	mediaCache      *mediaCache
	imageConfig     terminalImageConfig

	detailCache map[string]domain.Detail
	detailOrder []string

	kitty *kittyPlacements
}

// Keep insertion order across appended pages. Updating a cached detail
// does not add a second eviction slot.
func (m *Model) cacheDetail(key string, detail domain.Detail) {
	if _, exists := m.detailCache[key]; !exists {
		m.detailOrder = append(m.detailOrder, key)
	}
	m.detailCache[key] = detail
	if len(m.detailCache) <= detailCacheLimit {
		return
	}
	var selected string
	if len(m.items) > 0 {
		selected = refCacheKey(m.items[m.selected].Ref)
	}
	for i, oldest := range m.detailOrder {
		if oldest != selected && oldest != m.detailKey {
			delete(m.detailCache, oldest)
			m.detailOrder = slices.Delete(m.detailOrder, i, i+1)
			return
		}
	}
}

type detailMsg struct {
	request requestID
	item    domain.Item
	detail  domain.Detail
	err     error
}

func (m Model) loadDetail(ctx context.Context, item domain.Item) (domain.Detail, error) {
	if err := ctx.Err(); err != nil {
		return domain.Detail{}, err
	}
	detail, err := m.mixed.Detail(ctx, item.Ref)
	if err == nil {
		detail.Media = append([]domain.Media(nil), detail.Media...)
		mergeListMedia(&detail, item)
	}
	return detail, err
}

func (m Model) startDetail(item domain.Item) (tea.Model, tea.Cmd) {
	m.backToList()
	m.detailKey = refCacheKey(item.Ref)
	if detail, ok := m.detailCache[m.detailKey]; ok {
		commands := m.openDetail(detail, item)
		return m, tea.Batch(commands...)
	}
	m.busy = true
	m.status = "正在读取详情…"
	return m, func() tea.Msg {
		ctx, cancel := context.WithTimeout(m.foregroundCtx, m.timeout)
		defer cancel()
		detail, err := m.loadDetail(ctx, item)
		return detailMsg{m.requestID(), item, detail, err}
	}
}

func (m Model) receiveDetail(msg detailMsg) (tea.Model, tea.Cmd) {
	if msg.request != m.requestID() || m.detailKey != refCacheKey(msg.item.Ref) || m.mode != listView {
		return m, nil
	}
	m.busy = false
	if msg.err != nil {
		m.detailKey = ""
		m.status = msg.err.Error()
		return m, nil
	}
	commands := m.openDetail(msg.detail, msg.item)
	return m, tea.Batch(commands...)
}

func (m *Model) openDetail(detail domain.Detail, item domain.Item) []tea.Cmd {
	m.detailKey = refCacheKey(item.Ref)
	m.cacheDetail(m.detailKey, detail)
	m.detail = &detail
	m.mode = detailView
	m.commentSelected = 0
	m.viewport.YOffset = 0
	commands := m.prepareDetail()
	m.status = "详情已载入"
	if m.mediaLoading > 0 {
		m.status = fmt.Sprintf("详情已载入，正在加载 %d 项媒体…", m.mediaLoading)
	} else if len(detail.Media) > 0 {
		m.status = "详情和媒体已从缓存载入"
	}
	return commands
}

func (m *Model) prepareDetail() []tea.Cmd {
	m.layout++
	m.mediaPreviews = make(map[string]mediaPreview)
	commands := m.prepareMediaLoads()
	m.mediaLoading, m.mediaFailed = len(commands), 0
	m.syncDetail()
	return commands
}

func (m *Model) resize(width, height int) {
	m.width, m.height = width, height
	m.input.Width = max(16, width-14)
	m.viewport.Width, m.viewport.Height = max(30, width-4), max(4, height-6)
	m.viewportReady = true
	m.viewport.scroll(0)
}

func (m Model) resizeView(width, height int) (tea.Model, tea.Cmd) {
	previous := m.viewport.Width
	m.resize(width, height)
	if m.loginQR != nil {
		m.formatLoginQR()
	}
	if m.mode == detailView && m.viewport.Width != previous {
		commands := m.prepareDetail()
		return m, tea.Batch(commands...)
	}
	return m, nil
}

type commentsMsg struct {
	request requestID
	ref     domain.Ref
	page    domain.CommentPage
	err     error
}

func (m Model) retryComments() (tea.Model, tea.Cmd) {
	if m.busy {
		return m, nil
	}
	m.busy = true
	m.status = "正在重试评论…"
	ref := m.detail.Ref
	return m, func() tea.Msg {
		ctx, cancel := context.WithTimeout(m.foregroundCtx, m.timeout)
		defer cancel()
		page, err := m.mixed.Comments(ctx, ref, "")
		return commentsMsg{m.requestID(), ref, page, err}
	}
}

func (m Model) receiveComments(msg commentsMsg) (tea.Model, tea.Cmd) {
	if msg.request != m.requestID() || m.mode != detailView || m.detail.Ref != msg.ref {
		return m, nil
	}
	m.busy = false
	if msg.err != nil {
		m.status = "评论加载失败: " + msg.err.Error()
		m.detail.CommentsError = msg.err.Error()
	} else {
		m.detail.CommentsError = ""
		m.detail.Comments = msg.page.Comments
		m.detail.NextCursor, m.detail.HasMore = msg.page.NextCursor, msg.page.HasMore
		m.commentSelected = 0
		m.status = "评论已载入"
	}
	m.cacheDetail(m.detailKey, *m.detail)
	commands := m.prepareDetail()
	return m, tea.Batch(commands...)
}
