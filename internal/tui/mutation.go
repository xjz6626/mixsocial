package tui

import (
	"context"
	"fmt"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/xjz6626/mixsocial/internal/domain"
	"github.com/xjz6626/mixsocial/internal/source"
)

type mutationState struct {
	pending            *pendingAction
	inFlightMutation   *pendingAction
	mutationGeneration int
}

type actionKind int

const (
	actionLike actionKind = iota
	actionFavorite
	actionComment
	actionReply
)

type pendingAction struct {
	kind    actionKind
	ref     domain.Ref
	comment domain.Ref
	value   bool
	body    string
}

type actionMsg struct {
	request    requestID
	generation int
	action     pendingAction
	err        error
}

func (m Model) confirmMutation(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "y", "Y":
		m.inFlightMutation, m.pending = m.pending, nil
		m.mutationGeneration++
		m.busy = true
		m.status = "正在执行…"
		return m, m.actionCmd(*m.inFlightMutation)
	case "n", "N", "esc":
		m.pending = nil
		m.status = "已取消"
	}
	return m, nil
}

func (m Model) finishMutation(msg actionMsg) (tea.Model, tea.Cmd) {
	if msg.request != m.requestID() || m.inFlightMutation == nil || msg.generation != m.mutationGeneration {
		return m, nil
	}
	m.inFlightMutation = nil
	m.busy = false

	if msg.err != nil {
		m.status = "操作失败: " + msg.err.Error()
		return m, nil
	}
	m.applyAction(msg.action)
	m.status = actionSuccess(msg.action)
	m.updateMetadata()
	return m, nil
}

func (m Model) actionCmd(action pendingAction) tea.Cmd {
	return func() tea.Msg {
		ctx, cancel := context.WithTimeout(m.foregroundCtx, m.timeout)
		defer cancel()
		interactor, ok := m.mixed.Interactor(action.ref.Source)
		if !ok {
			return actionMsg{request: m.requestID(), generation: m.mutationGeneration, action: action, err: fmt.Errorf("%s 不支持此操作", action.ref.Source.Label())}
		}
		var err error
		switch action.kind {
		case actionLike:
			err = interactor.Like(ctx, action.ref, action.value)
		case actionFavorite:
			err = interactor.Favorite(ctx, action.ref, action.value)
		case actionComment:
			err = interactor.Comment(ctx, action.ref, action.body)
		case actionReply:
			err = interactor.Reply(ctx, action.ref, action.comment, action.body)
		}
		return actionMsg{request: m.requestID(), generation: m.mutationGeneration, action: action, err: err}
	}
}

func (m *Model) askConfirmation(action pendingAction) {
	want := source.Capability(0)
	switch action.kind {
	case actionLike:
		want = source.CapabilityLike
	case actionFavorite:
		want = source.CapabilityFavorite
	case actionComment:
		want = source.CapabilityComment
	case actionReply:
		want = source.CapabilityReply
	}
	if want != 0 && !m.mixed.Supports(action.ref.Source, want) {
		m.status = action.ref.Source.Label() + " 不支持此操作"
		return
	}
	if _, ok := m.mixed.Interactor(action.ref.Source); !ok {
		m.status = action.ref.Source.Label() + " 当前仅支持读取"
		return
	}
	m.pending = &action
	m.status = confirmText(action)
}

func (m *Model) applyAction(action pendingAction) {
	target := canonicalID(action.ref)
	apply := func(item *domain.Item) {
		if canonicalID(item.Ref) != target {
			return
		}
		switch action.kind {
		case actionLike:
			item.Liked = action.value
		case actionFavorite:
			item.Favorited = action.value
		}
	}
	for i := range m.items {
		apply(&m.items[i])
	}
	if m.detail != nil {
		apply(&m.detail.Item)
	}
	for key, detail := range m.detailCache {
		if canonicalID(detail.Ref) == target {
			apply(&detail.Item)
			m.detailCache[key] = detail
		}
	}
}

func confirmText(action pendingAction) string {
	switch action.kind {
	case actionLike:
		if action.value {
			return "确认点赞？"
		}
		return "确认取消点赞？"
	case actionFavorite:
		if action.value {
			return "确认收藏？"
		}
		return "确认取消收藏？"
	case actionComment:
		return "确认发送评论“" + truncate(action.body, 30) + "”？"
	case actionReply:
		return "确认发送回复“" + truncate(action.body, 30) + "”？"
	default:
		return "确认操作？"
	}
}

func actionSuccess(action pendingAction) string {
	switch action.kind {
	case actionLike:
		if action.value {
			return "点赞成功"
		}
		return "已取消点赞"
	case actionFavorite:
		if action.value {
			return "收藏成功"
		}
		return "已取消收藏"
	case actionComment:
		return "评论已发送"
	case actionReply:
		return "回复已发送"
	default:
		return "操作成功"
	}
}
