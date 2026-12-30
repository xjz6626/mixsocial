package tui

import (
	"context"
	"fmt"
	"time"

	"github.com/charmbracelet/bubbles/textinput"
	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"

	"github.com/xjz6626/mixsocial/internal/domain"
	"github.com/xjz6626/mixsocial/internal/source"
)

type loginState struct {
	loginQR          *qrImage
	loginFrame       string
	loginCompact     bool
	loginRenderError error
	loginExpiresAt   time.Time
	loginSource      domain.SourceID
}

type loginQRMsg struct {
	request   requestID
	challenge source.LoginChallenge
	qr        qrImage
	err       error
}

type loginPollMsg struct{ request requestID }

type loginStatusMsg struct {
	request requestID
	status  source.LoginStatus
	err     error
}

type credentialLoginMsg struct {
	request requestID
	status  source.LoginStatus
	source  domain.SourceID
	err     error
}

func (m Model) updateLogin(message tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := message.(type) {
	case loginQRMsg:
		if msg.request != m.requestID() {
			return m, nil
		}
		m.busy = false
		if msg.err != nil {
			m.status = "获取登录二维码失败: " + msg.err.Error()
			return m, nil
		}
		if msg.challenge.LoggedIn {
			m.mode = listView
			m.status = m.loginSource.Label() + "已经登录"
			return m, nil
		}
		m.loginQR = &msg.qr
		m.formatLoginQR()
		m.loginExpiresAt = time.Now().Add(msg.challenge.Timeout)
		m.mode = loginView
		m.status = "请使用" + loginAppName(m.loginSource) + "扫描二维码"
		return m, m.pollLoginCmd()
	case loginPollMsg:
		if msg.request != m.requestID() {
			return m, nil
		}
		if m.mode != loginView {
			return m, nil
		}
		if !m.loginExpiresAt.IsZero() && time.Now().After(m.loginExpiresAt) {
			m.status = "二维码已过期，按 L 刷新"
			return m, nil
		}
		return m, m.loginStatusCmd()
	case loginStatusMsg:
		if msg.request != m.requestID() {
			return m, nil
		}
		if m.mode != loginView {
			return m, nil
		}
		if msg.err != nil {
			m.status = "等待扫码: " + msg.err.Error()
			return m, m.pollLoginCmd()
		}
		if msg.status.LoggedIn {
			m.status = m.loginSource.Label() + "登录成功"
			if msg.status.Username != "" {
				m.status += ": " + msg.status.Username
			}
			cmd := m.startPage(false, false, m.status)
			return m, cmd
		}
		m.status = "等待扫码确认…"
		return m, m.pollLoginCmd()
	case credentialLoginMsg:
		if msg.request != m.requestID() {
			return m, nil
		}
		m.busy = false
		if msg.err != nil {
			m.status = msg.source.Label() + "登录失败: " + msg.err.Error()
			return m, nil
		}
		m.status = msg.source.Label() + "登录成功"
		if msg.status.Username != "" {
			m.status += ": " + msg.status.Username
		}
		cmd := m.startPage(false, false, m.status)
		return m, cmd

	}
	return m, nil
}

func (m Model) loginQRCmd(id domain.SourceID) tea.Cmd {
	return func() tea.Msg {
		authenticator, ok := m.mixed.Authenticator(id)
		if !ok {
			return loginQRMsg{request: m.requestID(), err: fmt.Errorf("%s数据源不支持扫码登录", id.Label())}
		}
		ctx, cancel := context.WithTimeout(m.foregroundCtx, m.timeout)
		defer cancel()
		challenge, err := authenticator.LoginQRCode(ctx)
		msg := loginQRMsg{request: m.requestID(), challenge: challenge, err: err}
		if err == nil && !challenge.LoggedIn {
			msg.qr, msg.err = decodeQR(ctx, challenge.Image)
		}
		return msg
	}
}

func (m Model) loginStatusCmd() tea.Cmd {
	id := m.loginSource
	return func() tea.Msg {
		authenticator, ok := m.mixed.Authenticator(id)
		if !ok {
			return loginStatusMsg{request: m.requestID(), err: fmt.Errorf("%s数据源不支持登录状态检查", id.Label())}
		}
		ctx, cancel := context.WithTimeout(m.foregroundCtx, m.timeout)
		defer cancel()
		status, err := authenticator.LoginStatus(ctx)
		return loginStatusMsg{request: m.requestID(), status: status, err: err}
	}
}

func (m Model) credentialLoginCmd(id domain.SourceID, credential string) tea.Cmd {
	return func() tea.Msg {
		authenticator, ok := m.mixed.CredentialAuthenticator(id)
		if !ok {
			return credentialLoginMsg{request: m.requestID(), source: id, err: fmt.Errorf("%s数据源不支持凭据登录", id.Label())}
		}
		ctx, cancel := context.WithTimeout(m.foregroundCtx, m.timeout)
		defer cancel()
		status, err := authenticator.LoginWithCredential(ctx, credential)
		return credentialLoginMsg{request: m.requestID(), status: status, source: id, err: err}
	}
}

func (m Model) pollLoginCmd() tea.Cmd {
	return tea.Tick(3*time.Second, func(time.Time) tea.Msg { return loginPollMsg{request: m.requestID()} })
}

func (m Model) startLogin() (tea.Model, tea.Cmd) {
	target := m.loginTarget()
	if _, ok := m.mixed.Authenticator(target); ok {
		m.backToList()
		m.loginSource = target
		m.busy = true
		m.status = "正在获取" + target.Label() + "登录二维码…"
		return m, m.loginQRCmd(target)
	}
	if target == domain.SourceTieba {
		return m.startTiebaCredential()
	}
	if target == domain.SourceZhihu {
		return m.startZhihuCredential()
	}
	m.status = "请先用 Tab 选择贴吧、小红书或知乎来源，再按 L 登录"
	return m, nil
}

func (m Model) startTiebaCredential() (tea.Model, tea.Cmd) {
	if _, ok := m.mixed.CredentialAuthenticator(domain.SourceTieba); !ok {
		m.status = "贴吧数据源不支持 BDUSS 登录"
		return m, nil
	}
	if target := m.loginTarget(); target != "" && target != domain.SourceTieba {
		m.status = "请先用 Tab 切到贴吧来源，再按 B 导入 BDUSS"
		return m, nil
	}
	m.status = "请粘贴 tieba.baidu.com Cookie 中的 BDUSS；输入会被遮罩"
	return m.startInput(inputTiebaCredential), textinput.Blink
}

func (m Model) startZhihuCredential() (tea.Model, tea.Cmd) {
	if _, ok := m.mixed.CredentialAuthenticator(domain.SourceZhihu); !ok {
		m.status = "知乎数据源不支持 Cookie 登录"
		return m, nil
	}
	if target := m.loginTarget(); target != "" && target != domain.SourceZhihu {
		m.status = "请先用 Tab 切到知乎来源，再按 C 导入 Cookie"
		return m, nil
	}
	m.status = "请粘贴 zhihu.com Cookie 中的 z_c0、_xsrf 和 d_c0；输入会被遮罩"
	return m.startInput(inputZhihuCredential), textinput.Blink
}

func loginAppName(id domain.SourceID) string {
	if id == domain.SourceTieba {
		return "百度 App"
	}
	if id == domain.SourceZhihu {
		return "知乎 App"
	}
	return "小红书 App"
}

func (m Model) loginTarget() domain.SourceID {
	filter := m.filters[m.filterIndex]
	if filter != "" {
		return filter
	}
	if item, ok := m.currentItem(); ok {
		return item.Ref.Source
	}
	return ""
}

func (m *Model) formatLoginQR() {
	width := max(36, m.width-4)
	height := max(6, m.height-6)
	qr, err := m.loginQR.render(min(75, max(21, width-4)), max(1, height-2))
	m.loginRenderError = err
	m.loginCompact = usesBraille(qr)
	m.loginFrame = centerBlock(qr, width)
}

func (m Model) renderLogin() string {
	width := max(36, m.width-4)
	height := max(6, m.height-6)
	if m.loginQR == nil {
		return lipgloss.NewStyle().Width(width).Height(height).Padding(1, 2).Foreground(mutedColor).Render("登录二维码尚未载入，按 L 获取。")
	}
	if err := m.loginRenderError; err != nil {
		return lipgloss.NewStyle().Width(width).Height(height).Padding(1, 2).Foreground(errorColor).Render("二维码无法显示: " + err.Error())
	}
	color := xhsColor
	if m.loginSource == domain.SourceTieba {
		color = tiebaColor
	} else if m.loginSource == domain.SourceZhihu {
		color = zhihuColor
	}
	title := lipgloss.NewStyle().Bold(true).Foreground(color).Render(m.loginSource.Label() + "扫码登录")
	remaining := time.Until(m.loginExpiresAt).Round(time.Second)
	if remaining < 0 {
		remaining = 0
	}
	instructions := lipgloss.NewStyle().Foreground(mutedColor).Render("使用" + loginAppName(m.loginSource) + "扫描 · 剩余 " + remaining.String())
	if m.loginCompact {
		instructions += lipgloss.NewStyle().Foreground(mutedColor).Render(" · 紧凑模式；放大终端可切换标准模式")
	}
	return title + "\n" + m.loginFrame + "\n" + instructions
}

func usesBraille(value string) bool {
	for _, char := range value {
		if char >= '\u2800' && char <= '\u28ff' {
			return true
		}
	}
	return false
}
