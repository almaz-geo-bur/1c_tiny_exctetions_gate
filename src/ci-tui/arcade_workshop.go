package main

import (
	"fmt"
	"strings"

	"github.com/charmbracelet/lipgloss"
	"github.com/charmbracelet/x/ansi"
)

func (g *arcadeGame) renderWorkshop(m model) string {
	const w = 52
	title := styleHeader.Render(" " + strings.ToUpper(arcadeCards[g.mode].title) + " ")
	status := ansi.Truncate(g.gateSummary(m), w-lipgloss.Width(title)-1, "…")
	head := title + strings.Repeat(" ", w-lipgloss.Width(title+status)) + status
	var field []string
	if g.mode == arcadeStack {
		field = g.stack.lines(g)
	} else {
		field = g.rebound.lines(g)
	}
	note := g.toast
	switch {
	case g.phase == arcadeGameOver:
		field[5] = centerLine(styleBadBold.Render("СМЕНА ОКОНЧЕНА"), w)
		field[6] = centerLine(g.cause, w)
		field[7] = centerLine(fmt.Sprintf("Счёт %d    Рекорд за смену %d", g.score, g.bestScore), w)
		note = "Enter заново  ·  Tab игры  ·  Esc к гейту"
	case g.paused:
		field[5] = centerLine(styleArcadeGold.Render("II   ПАУЗА"), w)
		field[6] = centerLine("P / Пробел продолжить    R заново", w)
		note = "Tab игры  ·  Esc к гейту"
	case g.mode == arcadeRebound && !g.rebound.flying:
		edge := styleTrack.Render("│")
		field[9] = edge + centerLine(styleArcadeGold.Render("Пробел · подать мяч"), yardW) + edge
	}
	if g.gateAlert != "" {
		note = g.gateAlert
	}
	if note == "" {
		note = "P пауза   ·   Tab игры   ·   Esc к гейту"
	}
	lines := []string{head, styleTrack.Render(strings.Repeat("─", w))}
	for _, line := range field {
		lines = append(lines, centerLine(line, w))
	}
	lines = append(lines, centerLine(styleHelp.Render(arcadeCards[g.mode].controls), w), centerLine(styleArcadeGold.Render(note), w))
	return strings.Join(lines, "\n")
}

var crateColors = [...]*lipgloss.Style{nil, &styleArcadeShip, &styleArcadeGold, &styleArcadeOk, &styleArcadeShield, &styleArcadeJob, &styleArcadeCOM, &styleArcadeThin}

func (s *stackGame) lines(g *arcadeGame) []string {
	bins := s.bins
	landing := s.landing()
	for _, c := range s.load {
		bins[landing+c.y][s.x+c.x] = -1
	}
	for _, c := range s.load {
		bins[s.y+c.y][s.x+c.x] = s.kind + 1
	}
	var preview [3][8]cell
	for y := range preview {
		for x := range preview[y] {
			preview[y][x].r = ' '
		}
	}
	for _, c := range shipments[s.next] {
		for i := range 2 {
			preview[c.y][2*c.x+i] = cell{'▓', crateColors[s.next+1]}
		}
	}
	sidebar := [rackH]string{
		styleDim.Render("СЛЕДУЮЩИЙ ГРУЗ"),
		renderGridRow(preview[0][:]), renderGridRow(preview[1][:]), renderGridRow(preview[2][:]),
		"", styleArcadeGold.Render(fmt.Sprintf("Счёт      %06d", g.score)),
		fmt.Sprintf("Отгружено %6d", s.layers), fmt.Sprintf("Скорость  %6d", g.wave),
		"", styleDim.Render("Собери полный ряд."),
		styleDim.Render("Два сразу дают ×4."),
		"", styleDim.Render("··  место посадки"),
		styleDim.Render("↑   повернуть груз"),
	}
	lines := make([]string, 0, rackH)
	for y, row := range bins {
		var grid [rackW * 2]cell
		for x, v := range row {
			glyph := ' '
			var ink *lipgloss.Style
			switch {
			case v > 0:
				glyph, ink = '▓', crateColors[v]
			case v < 0:
				glyph, ink = '·', &styleArcadeShip
			case y == rackH-1:
				glyph, ink = '─', &styleTrack
			}
			grid[x*2], grid[x*2+1] = cell{glyph, ink}, cell{glyph, ink}
		}
		edge := styleTrack.Render("│")
		side := sidebar[y]
		lines = append(lines, edge+renderGridRow(grid[:])+edge+"    "+side+strings.Repeat(" ", max(0, 24-lipgloss.Width(side))))
	}
	return lines
}

func (b *reboundGame) lines(g *arcadeGame) []string {
	lines := []string{fmt.Sprintf("Счёт %06d   Цех %02d   Ящиков %02d   %s", g.score, g.wave, b.left, styleArcadeShip.Render(strings.Repeat("●", g.lives)+strings.Repeat("·", 3-g.lives)))}
	var grid [yardH][yardW]cell
	for y := range grid {
		for x := range grid[y] {
			grid[y][x].r = ' '
		}
	}
	for r, row := range b.crates {
		for col, kind := range row {
			if kind == 0 {
				continue
			}
			sign, ink := "▓▓▓", crateColors[1+r]
			switch kind {
			case reinforced:
				sign, ink = "[#]", &styleArcadeCOM
			case explosive:
				sign, ink = "[+]", &styleArcadeGold
			}
			for i, ch := range []rune(sign) {
				grid[r+1][col*crateW+i] = cell{ch, ink}
			}
		}
	}
	for i, ch := range []rune("╘" + strings.Repeat("═", batHalf*2-1) + "╛") {
		grid[yardH-1][b.bat-batHalf+i] = cell{ch, &styleArcadeShip}
	}
	grid[b.y][b.x] = cell{'●', &styleArcadeGold}
	for y := range grid {
		edge := styleTrack.Render("│")
		lines = append(lines, edge+renderGridRow(grid[y][:])+edge)
	}
	return lines
}
