package tui

import (
	"context"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/charmbracelet/bubbles/textinput"
	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"

	"github.com/xjz6626/mixsocial/internal/domain"
	"github.com/xjz6626/mixsocial/internal/source"
)

var (
	accent      = lipgloss.AdaptiveColor{Light: "#A43863", Dark: "#FF7AAE"}
	tiebaColor  = lipgloss.AdaptiveColor{Light: "#2457A6", Dark: "#6FA8FF"}
	xhsColor    = lipgloss.AdaptiveColor{Light: "#B4232C", Dark: "#FF6570"}
	zhihuColor  = lipgloss.AdaptiveColor{Light: "#056DE8", Dark: "#58A6FF"}
	mutedColor  = lipgloss.AdaptiveColor{Light: "#666666", Dark: "#969696"}
	textColor   = lipgloss.AdaptiveColor{Light: "#202020", Dark: "#E8E8E8"}
	borderColor = lipgloss.AdaptiveColor{Light: "#C9C9C9", Dark: "#4A4A4A"}
	errorColor  = lipgloss.AdaptiveColor{Light: "#A11A1A", Dark: "#FF6B6B"}
)

type viewMode int

const (
	listView viewMode = iota
	detailView
	loginView
)

type inputMode int

const (
	inputNone inputMode = iota
	inputSearch
	inputComment
	inputReply
	inputTiebaCredential
	inputZhihuCredential
)

type Model struct {
	mixed   *source.Mixed
	timeout time.Duration

	width  int
	height int
	mode   viewMode
	busy   bool
	status string

	input            textinput.Model
	inputMode        inputMode
	foregroundCtx    context.Context
	cancelForeground context.CancelFunc
	generation       int

	feedState
	detailState
	loginState
	mutationState
	prefetchState
}

func New(mixed *source.Mixed, timeout time.Duration) Model {
	if timeout <= 0 {
		timeout = 45 * time.Second
	}
	input := textinput.New()
	input.Prompt = "搜索 › "
	input.Placeholder = "贴吧吧名 / 小红书或知乎关键词"
	input.CharLimit = 120

	model := Model{
		mixed:   mixed,
		timeout: timeout,
		input:   input,
		status:  "正在加载推荐频道…",
		feedState: feedState{
			channels: []source.Channel{source.ChannelRecommend, source.ChannelHot, source.ChannelFollowing},
			startups: make(map[domain.SourceID]source.StartupSource),
		},
		detailState: detailState{
			kitty:       newKittyPlacements(),
			mediaCache:  newMediaCache(),
			imageConfig: detectTerminalImageConfig(os.Getenv),
			detailCache: make(map[string]domain.Detail),
		},
	}
	model.filters = append(model.filters, "")
	for _, reader := range mixed.Sources() {
		model.filters = append(model.filters, reader.ID())
		if startup, ok := reader.(source.StartupSource); ok {
			model.startups[reader.ID()] = startup
		}
	}
	model.resetForeground()
	model.resetFeed()
	return model
}

// SetImageProtocol applies an explicit image protocol while retaining any
// tmux/Screen passthrough detected from the process environment. An empty or
// "auto" value restores automatic detection.
func (m *Model) SetImageProtocol(value string) error {
	value = strings.ToLower(strings.TrimSpace(value))
	if value == "" || value == "auto" {
		m.imageConfig = detectTerminalImageConfig(os.Getenv)
		return nil
	}
	switch value {
	case "kitty", "iterm", "iterm2", "sixel", "ansi", "blocks", "none", "off":
	default:
		return fmt.Errorf("不支持的图片协议 %q（可选 auto、kitty、iterm2、sixel、blocks）", value)
	}
	m.imageConfig = detectTerminalImageConfig(func(key string) string {
		if key == "MIXSOCIAL_IMAGE_PROTOCOL" {
			return value
		}
		return os.Getenv(key)
	})
	return nil
}

type requestID struct {
	generation int
	source     domain.SourceID
	query      string
	channel    source.Channel
}

func (m Model) requestID() requestID {
	return requestID{m.generation, m.filters[m.filterIndex], m.query, m.currentChannel()}
}

func (m *Model) resetForeground() {
	if m.cancelForeground != nil {
		m.cancelForeground()
	}
	m.foregroundCtx, m.cancelForeground = context.WithCancel(context.Background())
	m.generation++
	m.busy = false
}

func (m *Model) backToList() {
	m.resetForeground()
	m.waitingPage = false
	m.stopPrefetch()
	m.mode = listView
	m.detail = nil
	m.detailKey = ""
	m.commentSelected = 0
	m.pending = nil
	m.viewport.clear()
	m.mediaPreviews = nil
	m.mediaLoading, m.mediaFailed = 0, 0
	m.loginState = loginState{}
}

func (m Model) Update(message tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := message.(type) {
	case startupMsg:
		return m.finishStartup(domain.SourceID(msg))
	case tea.WindowSizeMsg:
		return m.resizeView(msg.Width, msg.Height)
	case pageMsg:
		return m.receivePage(msg)
	case detailMsg:
		return m.receiveDetail(msg)
	case commentsMsg:
		return m.receiveComments(msg)
	case prefetchDetailMsg:
		return m.receivePrefetch(msg)
	case prefetchMediaMsg:
		return m.receiveMediaPrefetch(msg)
	case mediaLoadedMsg:
		return m.receiveMedia(msg)
	case actionMsg:
		return m.finishMutation(msg)
	case loginQRMsg, loginPollMsg, loginStatusMsg, credentialLoginMsg:
		return m.updateLogin(msg)
	case tea.MouseMsg:
		if m.mode == detailView && msg.Action == tea.MouseActionPress {
			switch msg.Button {
			case tea.MouseButtonWheelUp:
				m.viewport.scroll(-3)
			case tea.MouseButtonWheelDown:
				m.viewport.scroll(3)
			}
		}
	case tea.KeyMsg:
		if m.pending != nil {
			return m.confirmMutation(msg)
		}
		if m.inputMode != inputNone {
			return m.updateInput(msg)
		}
		return m.updateKeys(msg)
	}
	return m, nil
}

func (m Model) updateInput(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "esc":
		m.stopInput()
		m.status = "输入已取消"
		return m, nil
	case "enter":
		value := strings.TrimSpace(m.input.Value())
		if value == "" {
			return m, nil
		}
		mode := m.inputMode
		m.stopInput()
		switch mode {
		case inputSearch:
			m.query = value
			cmd := m.startPage(false, false, "正在搜索…")
			return m, cmd
		case inputComment:
			action := pendingAction{kind: actionComment, ref: m.currentRef(), body: value}
			m.askConfirmation(action)
			return m, nil
		case inputReply:
			comment, ok := m.currentComment()
			if !ok {
				m.status = "当前没有可回复的评论"
				return m, nil
			}
			action := pendingAction{kind: actionReply, ref: m.currentRef(), comment: comment.Ref, body: value}
			m.askConfirmation(action)
			return m, nil
		case inputTiebaCredential, inputZhihuCredential:
			target := domain.SourceTieba
			if mode == inputZhihuCredential {
				target = domain.SourceZhihu
			}
			m.backToList()
			m.busy = true
			m.status = "正在校验" + target.Label() + "会话…"
			return m, m.credentialLoginCmd(target, value)
		}
	}
	var command tea.Cmd
	m.input, command = m.input.Update(msg)
	return m, command
}

func (m Model) updateKeys(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	key := msg.String()
	if key == "ctrl+c" || key == "q" {
		m.cancelFeed()
		m.cancelForeground()
		m.stopPrefetch()
		return m, tea.Quit
	}
	if m.inFlightMutation != nil {
		return m, nil
	}
	switch key {
	case "esc", "b", "backspace":
		if m.mode != listView || m.busy && !m.waitingPage {
			m.backToList()
			m.status = "返回信息流"
			m.updatePrefetchStatus()
		}
		return m, nil
	case "tab", "shift+tab":
		step := 1
		if key == "shift+tab" {
			step = -1
		}
		m.filterIndex = (m.filterIndex + step + len(m.filters)) % len(m.filters)
		cmd := m.startPage(false, false, "正在切换到来源："+m.selectedSourceLabel())
		m.switchingSource = true
		return m, cmd
	case "1", "2", "3":
		m.channelIndex = int(key[0] - '1')
		m.query = ""
		cmd := m.startPage(false, false, "正在切换到"+m.currentChannel().Label()+"…")
		return m, cmd
	}
	if m.mode == loginView {
		if key == "L" || key == "r" {
			m.resetForeground()
			m.loginQR = nil
			m.busy = true
			m.status = "正在刷新登录二维码…"
			return m, m.loginQRCmd(m.loginSource)
		}
		return m, nil
	}
	switch key {
	case "L":
		if m.switchingSource && m.waitingPage {
			m.loginAfterBusy = true
			m.status = "当前请求结束后获取" + m.loginTarget().Label() + "登录二维码"
			return m, nil
		}
		return m.startLogin()
	case "B":
		return m.startTiebaCredential()
	case "C":
		return m.startZhihuCredential()
	case "/":
		return m.startInput(inputSearch), textinput.Blink
	case "r":
		if m.mode == detailView && m.detail.CommentsError != "" {
			return m.retryComments()
		}
		return m.refresh()
	}
	if m.busy {
		return m, nil
	}
	if m.mode == detailView {
		switch key {
		case "j", "down":
			m.viewport.scroll(1)
			return m, nil
		case "k", "up":
			m.viewport.scroll(-1)
			return m, nil
		case "J", "K":
			step := 1
			if key == "K" {
				step = -1
			}
			m.selectComment(m.commentSelected + step)
			return m, nil
		case "R":
			if _, ok := m.currentComment(); ok {
				return m.startInput(inputReply), textinput.Blink
			}
			m.status = "当前没有可回复的评论"
			return m, nil
		}
	}
	switch key {
	case "j", "down":
		if m.selected >= len(m.items)-1 {
			return m.loadMore(true)
		}
		m.selected++
	case "n":
		if m.mode == listView {
			return m.loadMore(false)
		}
	case "k", "up":
		m.selected = max(0, m.selected-1)
	case "g", "home":
		if m.mode == listView {
			m.selected = 0
		}
	case "G", "end":
		if m.mode == listView {
			m.selected = max(0, len(m.items)-1)
		}
	case "enter":
		if item, ok := m.currentItem(); ok && m.mode == listView {
			return m.startDetail(item)
		}
	case "l":
		if item, ok := m.currentItem(); ok {
			m.askConfirmation(pendingAction{kind: actionLike, ref: item.Ref, value: !item.Liked})
		}
	case "f":
		if item, ok := m.currentItem(); ok {
			m.askConfirmation(pendingAction{kind: actionFavorite, ref: item.Ref, value: !item.Favorited})
		}
	case "c":
		if _, ok := m.currentItem(); ok {
			return m.startInput(inputComment), textinput.Blink
		}
	}
	return m, nil
}

func (m Model) startInput(mode inputMode) Model {
	m.inputMode = mode
	m.input.SetValue("")
	m.input.EchoMode = textinput.EchoNormal
	m.input.CharLimit = 120
	switch mode {
	case inputSearch:
		m.input.Prompt = "搜索 › "
		m.input.Placeholder = "贴吧吧名 / 小红书或知乎关键词"
	case inputComment:
		m.input.Prompt = "评论 › "
		m.input.Placeholder = "输入评论，回车后仍需确认"
	case inputReply:
		m.input.Prompt = "回复 › "
		m.input.Placeholder = "回复选中评论，回车后仍需确认"
	case inputTiebaCredential:
		m.input.Prompt = "贴吧 BDUSS › "
		m.input.Placeholder = "粘贴 BDUSS 或 BDUSS=...; STOKEN=..."
		m.input.EchoMode = textinput.EchoPassword
		m.input.EchoCharacter = '•'
		m.input.CharLimit = 1024
	case inputZhihuCredential:
		m.input.Prompt = "知乎 Cookie › "
		m.input.Placeholder = "粘贴 z_c0=...; _xsrf=...; d_c0=..."
		m.input.EchoMode = textinput.EchoPassword
		m.input.EchoCharacter = '•'
		m.input.CharLimit = 8192
	}
	m.input.Focus()
	return m
}

func (m Model) selectedSourceLabel() string {
	if m.filterIndex < 0 || m.filterIndex >= len(m.filters) || m.filters[m.filterIndex] == "" {
		return "全部"
	}
	return m.filters[m.filterIndex].Label()
}

func (m Model) listHelp() string {
	for id, startup := range m.startups {
		if selected := m.filters[m.filterIndex]; selected != "" && selected != id {
			continue
		}
		if _, err := startup.StartupStatus(); err != nil {
			return "切到" + id.Label() + "按 r 重试启动 · " + err.Error()
		}
	}
	help := "1/2/3 推荐/热榜/关注  tab 来源  j/k 移动  n 更多  / 搜索"
	switch m.loginTarget() {
	case domain.SourceTieba:
		help += "  L 贴吧扫码  B 导入BDUSS"
	case domain.SourceXHS:
		help += "  L 小红书扫码"
	case domain.SourceZhihu:
		help += "  L 知乎扫码  C 导入Cookie"
	default:
		help += "  L 登录"
	}
	return help + "  q 退出"
}

func (m Model) currentChannel() source.Channel {
	if m.channelIndex < 0 || m.channelIndex >= len(m.channels) {
		return source.ChannelRecommend
	}
	return m.channels[m.channelIndex]
}

func (m *Model) stopInput() {
	m.input.Blur()
	m.input.SetValue("")
	m.inputMode = inputNone
}

func (m Model) currentItem() (domain.Item, bool) {
	if m.mode == detailView && m.detail != nil {
		return m.detail.Item, true
	}
	if m.selected >= 0 && m.selected < len(m.items) {
		return m.items[m.selected], true
	}
	return domain.Item{}, false
}

func (m Model) currentRef() domain.Ref {
	item, _ := m.currentItem()
	return item.Ref
}

func (m Model) currentComment() (domain.Comment, bool) {
	if m.detail == nil || m.commentSelected < 0 || m.commentSelected >= len(m.detail.Comments) {
		return domain.Comment{}, false
	}
	return m.detail.Comments[m.commentSelected], true
}
