package tui

import (
	"fmt"
	"strings"

	"github.com/charmbracelet/lipgloss"

	"github.com/xjz6626/mixsocial/internal/domain"
)

// The viewport owns formatted blocks. A repaint joins only visible lines,
// avoiding a full ANSI width scan when one comment or preview changes.
type detailViewport struct {
	Width, Height, YOffset   int
	blocks                   [][]string
	lines                    int
	mediaStart, commentStart int
	byURL                    map[string][]int
}

func (v *detailViewport) clear() {
	*v = detailViewport{Width: v.Width, Height: v.Height}
}

func (v *detailViewport) scroll(delta int) {
	v.YOffset = clamp(v.YOffset+delta, 0, max(0, v.lines-v.Height))
}

func (v *detailViewport) set(index int, block string) {
	wrapped := lipgloss.NewStyle().Width(v.Width).MaxWidth(v.Width).Render(block)
	lines := strings.Split(wrapped, "\n")
	v.lines += len(lines) - len(v.blocks[index])
	v.blocks[index] = lines
}

func (v *detailViewport) add(block string, media ...domain.Media) {
	index := len(v.blocks)
	if index > 0 {
		v.lines++
	}
	v.blocks = append(v.blocks, nil)
	v.set(index, block)
	for _, asset := range media {
		if raw := effectivePreviewURL(asset); raw != "" {
			v.byURL[raw] = append(v.byURL[raw], index)
		}
	}
}

func (v detailViewport) View() string {
	skip := v.YOffset
	lines := make([]string, 0, v.Height)
	for i, block := range v.blocks {
		if skip >= len(block)+1 {
			skip -= len(block) + 1
			continue
		}
		lines = append(lines, block[skip:min(len(block), skip+v.Height-len(lines))]...)
		if len(lines) == v.Height {
			break
		}
		if i < len(v.blocks)-1 {
			lines = append(lines, "")
		}
		if len(lines) == v.Height {
			break
		}
		skip = 0
	}
	return lipgloss.NewStyle().Height(v.Height).Render(strings.Join(lines, "\n"))
}

func (m Model) metadata() string {
	d := m.detail
	text := sourceBadge(d.Ref.Source) + "  " + fallback(d.Author.Name, "匿名") + "  " + formatTime(d.PublishedAt) + "  " + formatStats(d.Item)
	return lipgloss.NewStyle().Foreground(mutedColor).Render(text)
}

func (m *Model) updateMetadata() {
	if m.detail != nil && m.viewportReady {
		m.viewport.set(1, m.metadata())
	}
}

func (m *Model) syncDetail() {
	if !m.viewportReady || m.detail == nil {
		return
	}
	d, v := m.detail, &m.viewport
	offset := v.YOffset
	v.clear()
	v.byURL = make(map[string][]int)
	width := max(24, v.Width-4)
	v.add(lipgloss.NewStyle().Bold(true).Foreground(textColor).Width(width).Render(d.Title))
	v.add(m.metadata())
	if d.Body != "" {
		v.add(lipgloss.NewStyle().Foreground(textColor).Width(width).Render(d.Body))
	}
	if len(d.Media) > 0 {
		v.add(lipgloss.NewStyle().Bold(true).Render(fmt.Sprintf("媒体 %d 项", len(d.Media))))
		v.mediaStart = len(v.blocks)
		for i, media := range d.Media {
			v.add(m.renderMedia(media, i, width), media)
		}
	}
	if d.Ref.URL != "" {
		v.add(lipgloss.NewStyle().Foreground(mutedColor).Render("原文: " + d.Ref.URL))
	}
	if d.CommentsError != "" {
		v.add(lipgloss.NewStyle().Foreground(errorColor).Bold(true).Width(width).Render("评论加载失败 · 按 r 重试\n" + d.CommentsError))
	} else {
		v.add(lipgloss.NewStyle().Bold(true).Render(fmt.Sprintf("评论 %d", len(d.Comments))))
	}
	v.commentStart = len(v.blocks)
	for i, c := range d.Comments {
		v.add(m.commentBlock(i), c.Media...)
	}
	v.scroll(offset)
}

func (m Model) commentBlock(index int) string {
	width := max(24, m.viewport.Width-4)
	comment := m.detail.Comments[index]
	marker := "  "
	style := lipgloss.NewStyle().Width(width).PaddingLeft(1)
	if index == m.commentSelected {
		marker = "› "
		style = style.BorderLeft(true).BorderForeground(accent)
	}
	line := marker + fallback(comment.Author.Name, "匿名") + " · " + formatTime(comment.PublishedAt) + "\n  " + comment.Body
	if len(comment.Replies) > 0 {
		line += fmt.Sprintf("\n  ↳ %d 条回复", len(comment.Replies))
	}
	for i, media := range comment.Media {
		line += "\n" + m.renderMedia(media, i, max(20, width-3))
	}
	return style.Render(line)
}

func (m *Model) selectComment(index int) {
	old := m.commentSelected
	if index < 0 || index >= len(m.detail.Comments) || old == index {
		return
	}
	m.commentSelected = index
	if !m.viewportReady {
		return
	}
	for _, i := range []int{old, index} {
		m.viewport.set(m.viewport.commentStart+i, m.commentBlock(i))
	}
	m.viewport.scroll(0)
}

func (m *Model) updateMediaBlocks(raw string) {
	v := &m.viewport
	for _, block := range v.byURL[raw] {
		if block >= v.commentStart {
			v.set(block, m.commentBlock(block-v.commentStart))
		} else {
			i := block - v.mediaStart
			v.set(block, m.renderMedia(m.detail.Media[i], i, max(24, v.Width-4)))
		}
	}
	v.scroll(0)
}
