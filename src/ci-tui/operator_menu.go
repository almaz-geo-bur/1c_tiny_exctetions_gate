package main

import (
	"fmt"
	"slices"
	"strings"
	"unicode"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
	"github.com/charmbracelet/x/ansi"
)

// Главное меню хранит только индексы исходного вопроса. Поиск не меняет ни
// номера ответов движка, ни назначенные клавиши, ни признаки опасных команд.
type menuState struct {
	info     *dialog
	finding  bool
	query    string
	previous int
	page     int
}

func (d *dialog) mainMenu() bool { return d.ev.Kind == "one" && d.ev.Style == "main-menu" }

func normalizedMenu(s string) string { return strings.ReplaceAll(strings.ToLower(s), "ё", "е") }

func (d *dialog) menuMatches() []int {
	terms := strings.Fields(normalizedMenu(d.menu.query))
	rows := make([]int, 0, len(d.ev.Items))
next:
	for i, label := range d.ev.Items {
		if len(terms) > 0 {
			text := normalizedMenu(label + " " + d.itemHint(i) + " " + d.sectionOf(i))
			for _, term := range terms {
				if !strings.Contains(text, term) {
					continue next
				}
			}
		}
		rows = append(rows, i)
	}
	return rows
}

func (d *dialog) menuKey(k tea.KeyMsg) bool {
	s := k.String()
	if s == "f1" {
		d.armed = -1
		d.hits = nil
		lines := []string{d.ev.Header, ""}
		if len(d.menuMatches()) > 0 {
			lines = append(lines, d.sectionOf(d.cursor), d.ev.Items[d.cursor], d.itemHint(d.cursor), "")
		}
		lines = append(lines, d.ev.Notes...)
		if d.ev.Detail != "" {
			lines = append(lines, d.ev.Detail)
		}
		lines = append(lines, "", "Ctrl+F или /   Поиск по командам, разделам и пояснениям", "Esc   Закрыть поиск и вернуть прежний выбор", "Tab и Shift+Tab   Следующий и предыдущий раздел", "↑↓   Выбор команды     Enter   Открыть", "Home и End   Первая и последняя команда", "Цифра или буква вне поиска сразу открывает пункт.", "F2   Скопировать журнал окна")
		d.menu.info = newDialog(uiEvent{Kind: "view", Header: "Команда и клавиши меню", Lines: lines}, d.width, d.height+1)
		return true
	}
	old := d.cursor
	if d.menu.finding {
		switch s {
		case "esc", "ctrl+f":
			d.cursor = d.menu.previous
			d.menu = menuState{}
			d.armed = -1
			d.hits = nil
			return true
		case "backspace", "ctrl+h":
			r := []rune(d.menu.query)
			if len(r) > 0 {
				d.menu.query = string(r[:len(r)-1])
			}
		case "ctrl+u":
			d.menu.query = ""
		case "up", "down", "pgup", "pgdown", "home", "end", "tab", "shift+tab", "enter":
		default:
			if k.Type == tea.KeySpace && len(d.menu.query) < 256 {
				if strings.TrimSpace(d.menu.query) != "" && !strings.HasSuffix(d.menu.query, " ") {
					d.menu.query += " "
				}
			} else if k.Type == tea.KeyRunes {
				for _, r := range k.Runes {
					if unicode.IsPrint(r) && len(d.menu.query) < 256 {
						d.menu.query += string(r)
					}
				}
			} else {
				return true
			}
		}
	} else if s == "/" || s == "ctrl+f" {
		d.menu.finding = true
		d.menu.previous = d.cursor
		d.armed = -1
		d.hits = nil
		return true
	}
	rows := d.menuMatches()
	if len(rows) == 0 {
		d.armed = -1
		d.hits = nil
		return true
	}
	pos := max(0, slices.Index(rows, d.cursor))
	n := len(rows)
	switch s {
	case "enter":
		if slices.Contains(rows, d.cursor) {
			d.finish(answer{Index: d.cursor})
		}
		return true
	case "up":
		pos = (pos + n - 1) % n
	case "down":
		pos = (pos + 1) % n
	case "home":
		pos = 0
	case "end":
		pos = n - 1
	case "pgup":
		pos = max(0, pos-max(1, d.menu.page-1))
	case "pgdown":
		pos = min(n-1, pos+max(1, d.menu.page-1))
	case "tab", "shift+tab":
		first := []int{0}
		for i := 1; i < n; i++ {
			if d.sectionOf(rows[i]) != d.sectionOf(rows[i-1]) {
				first = append(first, i)
			}
		}
		group := 0
		for i, p := range first {
			if p <= pos {
				group = i
			}
		}
		delta := 1
		if s == "shift+tab" {
			delta = -1
		}
		pos = first[(group+delta+len(first))%len(first)]
	default:
		if !d.menu.finding {
			return false
		}
		d.armed = -1
		d.hits = nil
	}
	d.cursor = rows[pos]
	if d.cursor != old {
		d.armed = -1
		d.hits = nil
	}
	return true
}

// Отдельная палитра меню. Подсветка строки дублируется курсором, группы подписаны.
var (
	menuBlue   = lipgloss.NewStyle().Foreground(lipgloss.Color("117")).Bold(true)
	menuSoft   = lipgloss.NewStyle().Foreground(lipgloss.Color("250"))
	menuTitle  = lipgloss.NewStyle().Foreground(lipgloss.Color("231")).Background(lipgloss.Color("24")).Bold(true)
	menuActive = lipgloss.NewStyle().Foreground(lipgloss.Color("16")).Background(lipgloss.Color("117")).Bold(true)
	menuLive   = lipgloss.NewStyle().Foreground(lipgloss.Color("16")).Background(lipgloss.Color("222")).Bold(true)
)

func menuLine(left, right string, w int) string {
	if lipgloss.Width(right)+4 > w {
		right = ""
	}
	left = ansi.Truncate(left, w-lipgloss.Width(right), "…")
	return left + strings.Repeat(" ", max(0, w-lipgloss.Width(left)-lipgloss.Width(right))) + right
}

func (d *dialog) menuView() string {
	if d.menu.info != nil {
		out := d.menu.info.View()
		d.boxW, d.boxH = lipgloss.Width(out), lipgloss.Height(out)
		return out
	}
	w := max(10, min(110, d.width-styleDialog.GetHorizontalFrameSize()))
	h := max(5, d.height-styleDialog.GetVerticalFrameSize())
	rows := d.menuMatches()
	pos := slices.Index(rows, d.cursor)
	count := fmt.Sprintf(" %d / %d ", pos+1, len(rows))
	title := d.ev.Header
	if lipgloss.Width(title+count)+1 > w {
		title = strings.TrimPrefix(title, "Гейт расширений: ")
	}
	if lipgloss.Width(title+count)+1 > w {
		count = ""
	}
	header := []string{menuTitle.Render(menuLine(" "+title, count, w))}
	if d.menu.finding {
		prompt := "Поиск  "
		query := ansi.TruncateLeft(d.menu.query, max(0, lipgloss.Width(d.menu.query)-w+11), "…")
		header = append(header, menuBlue.Render(prompt)+styleBold.Render(query+"▏"))
	}
	for _, note := range append(slices.Clone(d.ev.Notes), d.ev.Detail, d.copyNotice) {
		if note == "" {
			continue
		}
		st := menuSoft
		if strings.Contains(note, "закрыта") || strings.Contains(note, "КРАСН") {
			st = styleWarnBold
		}
		if strings.HasPrefix(note, "ЛОКАЛЬНЫЙ СТЕНД") || note == d.ev.Detail || note == d.copyNotice {
			st = menuBlue
		}
		for _, line := range wrapWords(note, w) {
			if len(header) < h-4 {
				header = append(header, st.Render(line))
			}
		}
	}
	hint := ""
	if pos >= 0 {
		hint = d.itemHint(d.cursor)
		if lipgloss.Width(d.ev.Items[d.cursor])+7 > w {
			hint = d.ev.Items[d.cursor] + "  " + hint
		}
	}
	if d.armed >= 0 {
		hint = "Для подтверждения нажми Enter или щёлкни ещё раз."
	}
	help := "↑↓ выбор · Tab раздел · / поиск · F1 помощь · Esc выход"
	if w >= 84 {
		help = "↑↓ выбор · Tab раздел · Ctrl+F поиск · Enter открыть · F1 подробнее · Esc выход"
	}
	if w < 60 {
		help = "↑↓ выбор · / поиск · F1 помощь · Esc выход"
	}
	if w < 44 {
		help = "↑↓ выбор · / поиск · F1 помощь"
	}
	if d.menu.finding {
		help = "↑↓ выбор · Enter открыть · Esc сбросить поиск"
	}
	if d.menu.finding && w < 46 {
		help = "Enter открыть · Esc сбросить"
	}
	budget := h - len(header) - 1
	footer := []string{menuSoft.Render(ansi.Truncate(help, w, "…"))}
	if budget >= 4 && (hint != "" || len(rows) > budget-3) {
		parts := wrapWords(hint, w-2)
		if len(parts) == 0 {
			parts = []string{""}
		}
		limit := min(2, budget-3)
		if budget >= 8 && len(parts) < limit && len(rows) > budget-3 {
			parts = append(parts, "")
		}
		if len(parts) > limit {
			parts[limit-1] = ansi.Truncate(parts[limit-1], w-3, "") + "…"
			parts = parts[:limit]
		}
		st := menuSoft
		if d.armed >= 0 {
			st = styleWarnBold
		}
		for i := len(parts) - 1; i >= 0; i-- {
			footer = append([]string{st.Render("  " + parts[i])}, footer...)
		}
		footer = append([]string{styleTrack.Render(strings.Repeat("─", w))}, footer...)
	}
	space := max(1, h-len(header)-len(footer))
	d.menu.page = space
	d.hits = nil
	body := []string{}
	if len(rows) == 0 {
		body = append(body, styleWarn.Render("  Ничего не найдено"))
	} else {
		// Блок с выбранной строкой вписывается целиком. При прокрутке повторяем название раздела.
		first := max(0, slices.Index(rows, d.offset))
		first = min(first, max(0, pos))
		cost := func(i, begin int) int {
			if space > 1 && d.sectionOf(rows[i]) != "" && (i == begin || d.sectionOf(rows[i]) != d.sectionOf(rows[i-1])) {
				return 2
			}
			return 1
		}
		for first < pos {
			used := 0
			for i := first; i <= pos; i++ {
				used += cost(i, first)
			}
			if used <= space {
				break
			}
			first++
		}
		d.offset = rows[first]
		for i := first; i < len(rows); i++ {
			id := rows[i]
			n := cost(i, first)
			if len(body)+n > space {
				break
			}
			group := d.sectionOf(id)
			live := strings.Contains(strings.ToLower(group), "рабочая база")
			if n == 2 {
				st := menuBlue
				if live {
					st = styleWarnBold
				}
				label := "  " + strings.ToUpper(group) + "  "
				if first > 0 && first == i {
					label = "↑ " + strings.ToUpper(group) + "  "
				}
				body = append(body, st.Render(ansi.Truncate(label, w, "…"))+styleTrack.Render(strings.Repeat("─", max(0, w-lipgloss.Width(label)))))
			}
			mark := "  "
			if d.isDanger(id) {
				mark = "! "
			}
			label := d.ev.Items[id]
			key := d.itemKey(id)
			if key == "" {
				key = " "
			}
			detail := d.itemHint(id)
			suffix := ""
			if i < len(rows)-1 && len(body)+1+cost(i+1, first) > space {
				suffix = " ↓"
			}
			width := w - lipgloss.Width(suffix)
			if detail != "" && lipgloss.Width(label)+lipgloss.Width(detail)+9 > width {
				detail = ""
			}
			line := mark + menuBlue.Render(key) + "  " + styleText.Render(label)
			if d.isDanger(id) {
				line = styleBadBold.Render(mark + key + "  " + label)
			}
			if id == d.cursor {
				st := menuActive
				if live {
					st = menuLive
				}
				if d.isDanger(id) {
					st = styleBadgeBad
					label = "! " + label
				}
				line = st.Render(menuLine("› "+key+"  "+label, suffix, w))
			} else {
				if detail != "" {
					line = menuLine(line, styleDim.Render("  "+detail+" "), width)
				}
				line = menuLine(line, suffix, w)
			}
			top := len(header) + len(body)
			d.hits = append(d.hits, hitArea{y0: top, y1: top + 1, index: id})
			body = append(body, line)
		}
	}
	if len(rows) > space {
		for len(body) < space {
			body = append(body, "")
		}
	}
	out := styleDialog.Render(strings.Join(append(append(header, body...), footer...), "\n"))
	d.boxW, d.boxH = lipgloss.Width(out), lipgloss.Height(out)
	return out
}
