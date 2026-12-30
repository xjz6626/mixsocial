package tui

import (
	"fmt"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/charmbracelet/lipgloss"

	"github.com/xjz6626/mixsocial/internal/domain"
)

func (m Model) View() string {
	width := max(40, m.width)
	header := lipgloss.NewStyle().Bold(true).Foreground(accent).Render("mixsocial")
	channels := make([]string, 0, len(m.channels))
	for index, channel := range m.channels {
		style := lipgloss.NewStyle().Foreground(mutedColor)
		if index == m.channelIndex && m.query == "" {
			style = style.Foreground(accent).Bold(true).Underline(true)
		}
		channels = append(channels, style.Render(fmt.Sprintf("%d %s", index+1, channel.Label())))
	}
	filters := make([]string, 0, len(m.filters))
	for index, id := range m.filters {
		label := "全部"
		if id != "" {
			label = id.Label()
			if startup := m.startups[id]; startup != nil {
				pending, err := startup.StartupStatus()
				switch {
				case pending != nil:
					label += "(启动中)"
				case err != nil:
					label += "(失败)"
				default:
					label += "(就绪)"
				}
			}
		}
		style := lipgloss.NewStyle().Foreground(mutedColor)
		if index == m.filterIndex {
			style = style.Foreground(accent).Bold(true).Underline(true)
		}
		filters = append(filters, style.Render(label))
	}
	top := header + "  " + strings.Join(channels, "  ") + "    来源 " + strings.Join(filters, "  ")
	top = lipgloss.NewStyle().Width(width).Padding(0, 1).Render(top)

	var content string
	if m.mode == loginView {
		content = m.renderLogin()
	} else if m.mode == detailView {
		if m.viewportReady {
			content = m.viewport.View()
		}
	} else {
		content = m.renderList()
	}

	statusStyle := lipgloss.NewStyle().Foreground(mutedColor)
	if strings.Contains(m.status, "失败") || strings.Contains(m.status, "不可用") || strings.Contains(m.status, "HTTP") {
		statusStyle = statusStyle.Foreground(errorColor)
	}
	status := statusStyle.Render(singleLine(m.status, max(20, width-4)))
	if m.pending != nil {
		status = lipgloss.NewStyle().Foreground(accent).Bold(true).Render(confirmText(*m.pending) + "  [y/N]")
	}
	if m.inputMode != inputNone {
		status = m.input.View()
	}
	help := m.listHelp()
	if m.mode == detailView {
		help = "j/k 滚动  J/K 选评论  R 回复  b 返回  L 登录  l 点赞  f 收藏  c 评论  q 退出"
		if m.detail.CommentsError != "" {
			help = "r 重试评论  " + help
		}
	} else if m.mode == loginView {
		help = "使用" + loginAppName(m.loginSource) + "扫码  L/r 刷新二维码  b/esc 返回  q 退出"
	}
	help = singleLine("图片 "+m.imageConfig.statusLabel()+"  ·  "+help, max(20, width-4))
	footer := lipgloss.NewStyle().BorderTop(true).BorderForeground(borderColor).Width(max(20, width-2)).Padding(0, 1).Render(status + "\n" + lipgloss.NewStyle().Foreground(mutedColor).Render(help))
	return top + "\n" + content + "\n" + footer
}

func (m Model) renderList() string {
	width := max(36, m.width-4)
	available := max(4, m.height-7)
	if len(m.items) == 0 {
		message := "暂无内容。按 / 搜索；贴吧搜索词按吧名解释。"
		if len(m.notices) > 0 {
			message += "\n\n" + strings.Join(m.notices, "\n")
		}
		return lipgloss.NewStyle().Width(width).Height(available).Padding(1, 2).Foreground(mutedColor).Render(message)
	}
	// Each topic uses two content lines plus a blank separator. Keeping the
	// separator in the row budget prevents dense lists from visually merging.
	rows := max(1, available/4)
	start := 0
	if m.selected >= rows {
		start = m.selected - rows + 1
	}
	end := min(len(m.items), start+rows)
	var blocks []string
	for index := start; index < end; index++ {
		item := m.items[index]
		marker := "  "
		style := lipgloss.NewStyle().Width(width).Padding(0, 1)
		if index == m.selected {
			marker = "› "
			style = style.BorderLeft(true).BorderForeground(accent)
		}
		title := item.Title
		if title == "" {
			title = firstLine(item.Summary)
		}
		meta := sourceBadge(item.Ref.Source) + "  " + fallback(item.Author.Name, "匿名") + "  " + formatTime(item.PublishedAt)
		stats := formatStats(item)
		if stats != "" {
			meta += "  " + stats
		}
		if media := mediaSummary(item.Media); media != "" {
			meta += "  " + media
		}
		block := marker + truncate(title, max(12, width-6)) + "\n" + "  " + meta
		blocks = append(blocks, style.Render(block))
	}
	if len(m.notices) > 0 && start == 0 {
		blocks = append([]string{lipgloss.NewStyle().Foreground(mutedColor).Render("提示: " + singleLine(strings.Join(m.notices, " · "), width))}, blocks...)
	}
	return lipgloss.NewStyle().Width(width).Height(available).Padding(0, 1).Render(strings.Join(blocks, "\n\n"))
}

func sourceBadge(id domain.SourceID) string {
	color := accent
	if id == domain.SourceTieba {
		color = tiebaColor
	} else if id == domain.SourceXHS {
		color = xhsColor
	} else if id == domain.SourceZhihu {
		color = zhihuColor
	}
	return lipgloss.NewStyle().Foreground(color).Bold(true).Render("[" + id.Label() + "]")
}

func formatStats(item domain.Item) string {
	var fields []string
	if item.Stats.Views > 0 {
		fields = append(fields, "阅 "+compactNumber(item.Stats.Views))
	}
	if item.Stats.Likes > 0 || item.Liked {
		prefix := "赞 "
		if item.Liked {
			prefix = "♥ "
		}
		fields = append(fields, prefix+compactNumber(item.Stats.Likes))
	}
	if item.Stats.Comments > 0 {
		fields = append(fields, "评 "+compactNumber(item.Stats.Comments))
	}
	if item.Stats.Favorites > 0 || item.Favorited {
		prefix := "藏 "
		if item.Favorited {
			prefix = "★ "
		}
		fields = append(fields, prefix+compactNumber(item.Stats.Favorites))
	}
	return strings.Join(fields, "  ")
}

func compactNumber(value int64) string {
	if value >= 10000 {
		return strconv.FormatFloat(float64(value)/10000, 'f', 1, 64) + "万"
	}
	return strconv.FormatInt(value, 10)
}

func formatTime(value time.Time) string {
	if value.IsZero() {
		return "时间未知"
	}
	delta := time.Since(value)
	if delta >= 0 && delta < time.Hour {
		return fmt.Sprintf("%d 分钟前", max(1, int(delta.Minutes())))
	}
	if delta >= 0 && delta < 24*time.Hour {
		return fmt.Sprintf("%d 小时前", max(1, int(delta.Hours())))
	}
	return value.Format("01-02 15:04")
}

func truncate(value string, limit int) string {
	value = strings.Join(strings.Fields(value), " ")
	if utf8.RuneCountInString(value) <= limit {
		return value
	}
	runes := []rune(value)
	return string(runes[:max(1, limit-1)]) + "…"
}

func singleLine(value string, limit int) string { return truncate(value, limit) }

func firstLine(value string) string {
	if index := strings.IndexByte(value, '\n'); index >= 0 {
		return value[:index]
	}
	return value
}

func fallback(value, replacement string) string {
	if strings.TrimSpace(value) == "" {
		return replacement
	}
	return value
}

func clamp(value, low, high int) int { return min(max(value, low), high) }
