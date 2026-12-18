package main

import (
	"fmt"
	"strconv"
	"strings"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
	"github.com/charmbracelet/x/ansi"
)

type arcadeMode int

const (
	arcadeHunt arcadeMode = iota
	arcadeStack
	arcadeRebound
	arcadeModeCount
)

var arcadeCards = [arcadeModeCount]struct {
	title, story, controls string
	art                    [3]string
	ink                    *lipgloss.Style
}{
	{"Охота на сеансы", "Все вышли. Кроме тех, кто «на минутку».", "← → полёт    Пробел огонь",
		[3]string{"[1С] [1С]", "    │    ", "  ◄═▲═►  "}, &styleArcadeShip},
	{"Поддонный мир", "По базе влезает. Дальше твоя очередь.", "← → сдвиг    ↑ поворот    ↓ вниз    Пробел бросок",
		[3]string{"   ▓▓    ", "   ▓▓▓▓  ", " ██░░████"}, &styleArcadeGold},
	{"Бой тары", "По документам хрупкое. Проверим?", "← → ракетка    Пробел подача    [+] взрыв",
		[3]string{"▓▓▓░░░▓▓▓", "     ●   ", "  ╘═══╛  "}, &styleArcadeOk},
}

func (g *arcadeGame) chooseGame(key string) tea.Cmd {
	switch key {
	case "up", "w", "left":
		g.selected = (g.selected + arcadeModeCount - 1) % arcadeModeCount
		return nil
	case "down", "s", "right", "tab":
		g.selected = (g.selected + 1) % arcadeModeCount
		return nil
	case "1", "2", "3":
		g.selected = arcadeMode(key[0] - '1')
	case "enter", "space":
	case "p":
		if g.phase != arcadePlaying {
			return nil
		}
		g.selected = g.mode
	default:
		return nil
	}
	if g.selected == g.mode && g.phase == arcadePlaying {
		g.menu, g.paused, g.gateAlert = false, false, ""
		g.buttons = nil
		return g.scheduleTick()
	}
	return g.startNewGame()
}

func (g *arcadeGame) renderMenu(m model) string {
	w := g.arenaW + 2
	title := styleHeader.Render(" ЦЕХ 404  /  ИГРЫ ")
	status := g.gateSummary(m)
	lines := []string{title + strings.Repeat(" ", max(1, w-lipgloss.Width(title+status))) + ansi.Truncate(status, w-lipgloss.Width(title)-1, "…"), styleTrack.Render(strings.Repeat("─", w))}
	for i, c := range arcadeCards {
		id := strconv.Itoa(i + 1)
		mark, heading := "  ", c.ink.Render(" "+id+"  "+c.title+" ")
		if g.selected == arcadeMode(i) {
			mark, heading = "› ", styleHeader.Render(" "+id+"  "+c.title+" ")
		}
		if g.phase == arcadePlaying && g.mode == arcadeMode(i) {
			heading += styleArcadeOk.Render(fmt.Sprintf("   II  %d", g.score))
		}
		for y, extra := range []string{heading, styleDim.Render(c.story), ""} {
			prefix := "  "
			if y == 0 {
				prefix = mark
			}
			lines = append(lines, ansi.Truncate(prefix+c.ink.Render(c.art[y])+"  "+extra, w, "…"))
			g.buttons = append(g.buttons, arcadeButton{action: id, x0: 2, x1: 2 + w, y: len(lines)})
		}
	}
	lines = append(lines, styleTrack.Render(strings.Repeat("─", w)), centerLine(arcadeCards[g.selected].ink.Render(arcadeCards[g.selected].controls), w))
	hint := "↑ ↓ выбор    1–3 сразу играть    Esc к гейту"
	play := "В БОЙ"
	if g.phase == arcadePlaying {
		if g.selected == g.mode {
			play = "ПРОДОЛЖИТЬ"
		} else {
			hint = "Новая игра завершит предыдущую партию"
		}
	}
	if g.gateAlert != "" {
		hint = g.gateAlert
	}
	lines = append(lines, centerLine(styleHelp.Render(hint), w))
	start, exit := styleButtonActive.Render("Enter · "+play), styleButton.Render("Esc · К ГЕЙТУ")
	row := start + "  " + exit
	x := 2 + (w-lipgloss.Width(row))/2
	lines = append(lines, centerLine(row, w))
	g.buttons = append(g.buttons, arcadeButton{action: strconv.Itoa(int(g.selected) + 1), x0: x, x1: x + lipgloss.Width(start), y: len(lines)},
		arcadeButton{action: "close", x0: x + lipgloss.Width(start) + 2, x1: x + lipgloss.Width(row), y: len(lines)})
	return strings.Join(lines, "\n")
}
