package tui

import (
	"context"
	"fmt"
	"strings"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/xjz6626/mixsocial/internal/domain"
	"github.com/xjz6626/mixsocial/internal/source"
)

const (
	detailPrefetchConcurrency = 3
	mediaPrefetchConcurrency  = 3
)

type prefetchDetailMsg struct {
	generation int
	item       domain.Item
	detail     domain.Detail
	err        error
}

type mediaPrefetchTask struct {
	generation int
	ref        domain.Ref
	url        string
	spec       nativePreviewSpec
}

type prefetchMediaMsg struct {
	task mediaPrefetchTask
	err  error
}

type prefetchState struct {
	prefetchCtx         context.Context
	cancelPrefetch      context.CancelFunc
	prefetchGeneration  int
	detailPrefetchQueue []domain.Item

	detailPrefetchActive int
	detailPrefetchTotal  int
	detailPrefetchDone   int
	detailPrefetchFailed int
	mediaPrefetchQueue   []mediaPrefetchTask
	mediaPrefetchKnown   map[string]bool
	mediaPrefetchActive  int
	mediaPrefetchTotal   int
	mediaPrefetchDone    int
	mediaPrefetchFailed  int
}

func refCacheKey(ref domain.Ref) string {
	return strings.Join([]string{string(ref.Source), ref.Kind, ref.ID, ref.ParentID, ref.Token}, "\x00")
}

func mediaTaskKey(task mediaPrefetchTask) string {
	return fmt.Sprintf("%s\x00%d\x00%d\x00%d", task.url, task.spec.config.protocol, task.spec.columns, task.spec.rows)
}

// Outstanding slots belong to commands, not pages. A canceled command
// releases its slot when its completion reaches Update, even if it is stale.
func (m *Model) stopPrefetch() {
	if m.cancelPrefetch != nil {
		m.cancelPrefetch()
	}
	m.prefetchState = prefetchState{
		prefetchGeneration:   m.prefetchGeneration + 1,
		detailPrefetchActive: m.detailPrefetchActive,
		mediaPrefetchActive:  m.mediaPrefetchActive,
	}
}

func (m *Model) beginPagePrefetch(items []domain.Item) []tea.Cmd {
	m.stopPrefetch()
	m.prefetchCtx, m.cancelPrefetch = context.WithCancel(source.WithPrefetch(context.Background()))

	m.mediaPrefetchKnown = make(map[string]bool)
	for _, item := range items {
		m.queueDetailPrefetch(item)
	}
	return m.startDetailPrefetches()
}

func (m *Model) queueDetailPrefetch(item domain.Item) {
	if item.Ref.Source == "" || item.Ref.ID == "" {
		return
	}
	m.detailPrefetchQueue = append(m.detailPrefetchQueue, item)
	m.detailPrefetchTotal++
}

func (m *Model) startDetailPrefetches() []tea.Cmd {
	var commands []tea.Cmd
	for m.detailPrefetchActive < detailPrefetchConcurrency && len(m.detailPrefetchQueue) > 0 {
		item := m.detailPrefetchQueue[0]
		m.detailPrefetchQueue = m.detailPrefetchQueue[1:]

		m.detailPrefetchActive++
		commands = append(commands, m.prefetchDetailCmd(m.prefetchGeneration, item))
	}
	return commands
}

func (m Model) prefetchDetailCmd(generation int, item domain.Item) tea.Cmd {
	return func() tea.Msg {
		ctx, cancel := context.WithTimeout(m.prefetchCtx, m.timeout)
		defer cancel()
		detail, err := m.loadDetail(ctx, item)
		return prefetchDetailMsg{generation: generation, item: item, detail: detail, err: err}
	}
}

func speculativeURL(media domain.Media) string {
	if media.PreviewURL != "" {
		return media.PreviewURL
	}
	return effectivePreviewURL(media)
}

func (m Model) receivePrefetch(msg prefetchDetailMsg) (tea.Model, tea.Cmd) {
	m.detailPrefetchActive--
	var commands []tea.Cmd
	if msg.generation == m.prefetchGeneration {
		m.detailPrefetchDone++
		if msg.err != nil {
			m.detailPrefetchFailed++
		} else {
			m.cacheDetail(refCacheKey(msg.item.Ref), msg.detail)
			m.enqueueDetailMedia(msg.detail)
			commands = m.startMediaPrefetches()
		}
		m.updatePrefetchStatus()
	}
	commands = append(commands, m.startDetailPrefetches()...)
	return m, tea.Batch(commands...)
}

func (m Model) receiveMediaPrefetch(msg prefetchMediaMsg) (tea.Model, tea.Cmd) {
	m.mediaPrefetchActive--
	if msg.task.generation == m.prefetchGeneration {
		m.mediaPrefetchDone++
		if msg.err != nil {
			m.mediaPrefetchFailed++
		}
		m.updatePrefetchStatus()
	}
	commands := m.startMediaPrefetches()
	return m, tea.Batch(commands...)
}

func (m *Model) enqueueDetailMedia(detail domain.Detail) {
	width := 64
	if m.viewportReady {
		width = max(24, m.viewport.Width-4)
	}
	count := 0
	queue := func(media domain.Media, mediaWidth int) {
		if count >= maxMediaPreviews {
			return
		}
		rawURL := speculativeURL(media)
		if rawURL == "" {
			return
		}
		spec := m.nativePreviewSpec(mediaWidth)
		task := mediaPrefetchTask{
			generation: m.prefetchGeneration,
			ref:        detail.Ref,
			url:        rawURL,
			spec:       spec,
		}
		key := mediaTaskKey(task)
		if m.mediaPrefetchKnown[key] {
			return
		}
		if _, cached := m.mediaCache.native(rawURL, spec); cached {
			m.mediaPrefetchKnown[key] = true
			return
		}
		m.mediaPrefetchKnown[key] = true
		m.mediaPrefetchQueue = append(m.mediaPrefetchQueue, task)
		m.mediaPrefetchTotal++
		count++
	}
	for _, media := range detail.Media {
		queue(media, width)
	}
	for _, comment := range detail.Comments {
		for _, media := range comment.Media {
			queue(media, max(20, width-3))
		}
	}
}

func (m *Model) startMediaPrefetches() []tea.Cmd {
	var commands []tea.Cmd
	for m.mediaPrefetchActive < mediaPrefetchConcurrency && len(m.mediaPrefetchQueue) > 0 {
		task := m.mediaPrefetchQueue[0]
		m.mediaPrefetchQueue = m.mediaPrefetchQueue[1:]
		m.mediaPrefetchActive++
		commands = append(commands, m.prefetchMediaCmd(task))
	}
	return commands
}

func (m Model) prefetchMediaCmd(task mediaPrefetchTask) tea.Cmd {
	return func() tea.Msg {
		ctx, cancel := context.WithTimeout(m.prefetchCtx, min(m.timeout, 20*time.Second))
		defer cancel()
		_, err := m.mediaCache.load(ctx, task.url, task.ref.Source)
		if err == nil && ctx.Err() == nil {
			_, err = m.mediaCache.renderNative(task.url, task.spec)
		}
		return prefetchMediaMsg{task: task, err: err}
	}
}

func (m *Model) updatePrefetchStatus() {
	if m.mode != listView || m.busy || m.pageStatus == "" {
		return
	}
	detailRemaining := m.detailPrefetchTotal - m.detailPrefetchDone
	mediaRemaining := m.mediaPrefetchTotal - m.mediaPrefetchDone
	switch {
	case detailRemaining > 0 || mediaRemaining > 0:
		m.status = fmt.Sprintf("%s · 后台缓存 详情 %d/%d · 媒体 %d/%d",
			m.pageStatus,
			m.detailPrefetchDone, m.detailPrefetchTotal,
			m.mediaPrefetchDone, m.mediaPrefetchTotal,
		)
	case m.detailPrefetchTotal > 0:
		m.status = fmt.Sprintf("%s · 已缓存 %d 个话题", m.pageStatus, m.detailPrefetchTotal-m.detailPrefetchFailed)
		if failures := m.detailPrefetchFailed + m.mediaPrefetchFailed; failures > 0 {
			m.status += fmt.Sprintf("（%d 项失败，进入时重试）", failures)
		}
	default:
		m.status = m.pageStatus
	}
}
