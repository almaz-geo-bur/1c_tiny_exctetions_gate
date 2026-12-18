package main

import (
	"fmt"
	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/x/ansi"
	"strings"
	"testing"
)

func TestArcadeMenuAndReturn(t *testing.T) {
	for _, size := range [][2]int{{58, 20}, {80, 24}, {120, 38}} {
		m := arcadeTestModel(t, size[0], size[1])
		m, cmd := sendKey(m, tea.KeyMsg{Type: tea.KeyF9})
		if cmd != nil || m.arcade.needsTick() {
			t.Fatal("таймер в меню")
		}
		for i, card := range arcadeCards {
			assertFitsWindow(t, "выбор игры", m)
			x, y := onScreen(t, m, card.title)
			m = mouse(m, x+1, y, tea.MouseButtonLeft)
			g := m.arcade
			if g.mode != arcadeMode(i) || !g.needsTick() {
				t.Fatalf("выбор мышью %v: %s", size, card.title)
			}
			assertFitsWindow(t, card.title, m)
			if size[0] == 58 {
				t.Log("\n" + ansi.Strip(m.View()))
			}
			if g.mode == arcadeRebound {
				m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeySpace})
			}
			old := g.tickGen
			m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeyTab})
			if !g.menu || !g.paused || g.needsTick() {
				t.Fatal("Tab не приостановил партию")
			}
			m, cmd = sendKey(m, tea.KeyMsg{Type: tea.KeyEnter})
			if !g.needsTick() || cmd == nil || g.tickGen == old {
				t.Fatal("не удалось вернуться в игру")
			}
			if _, cmd := m.Update(arcadeTickMsg{gen: old}); cmd != nil || g.tick != 0 {
				t.Fatal("сработал старый таймер")
			}
			m, _ = sendKey(m, runeKey('з'))
			if !g.paused {
				t.Fatal("пауза в русской раскладке")
			}
			assertFitsWindow(t, "пауза", m)
			m, _ = sendKey(m, runeKey('p'))
			next, _ := m.Update(tea.WindowSizeMsg{Width: 37, Height: 16})
			m = next.(model)
			if !g.paused || g.needsTick() {
				t.Fatal("нет паузы при сжатии")
			}
			next, _ = m.Update(tea.WindowSizeMsg{Width: size[0] + 1, Height: size[1]})
			m = next.(model)
			m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeySpace})
			m = ask(m, uiEvent{Kind: "confirm", ID: 77, Header: "Применить изменения?"})
			if g.open || !g.paused || !strings.Contains(m.View(), "Применить изменения?") {
				t.Fatal("пропал вопрос")
			}
			m = ask(m, uiEvent{Kind: "cancel", ID: 77})
			m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeyF9})
			m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeyEnter})
			g.onGateVerdict("ЗЕЛЁНЫЙ. Готово")
			assertFitsWindow(t, "вердикт", m)
			if !strings.Contains(ansi.Strip(m.View()), "ЗЕЛЁНЫЙ") || !g.paused {
				t.Fatal("нет вердикта")
			}
			g.triggerGameOver("Проверка")
			assertFitsWindow(t, "конец", m)
			m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeyTab})
		}
		m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeyEsc})
		if m.arcade.open || m.stopSent {
			t.Fatal("выход из игр остановил гейт")
		}
	}
}

func TestArcadeStack(t *testing.T) {
	m := arcadeTestModel(t, 80, 24)
	m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeyF9})
	m, _ = sendKey(m, runeKey('2'))
	g := m.arcade
	s := &g.stack
	if g.mode != arcadeStack || !s.fits(s.load, s.x, s.y) {
		t.Fatal("нет груза")
	}
	for i, part := range shipments {
		s.load = part
		s.x, s.y = 0, 0
		for range 4 {
			s.rotate()
			if !s.fits(s.load, s.x, s.y) {
				t.Fatalf("поворот груза %d", i)
			}
		}
		if fmt.Sprint(part) != fmt.Sprint(s.load) {
			t.Fatal("поворот не восстановил форму")
		}
	}
	s.x, s.y, s.load = rackW-1, 0, cargo{{0, 0}, {0, 1}, {0, 2}}
	s.rotate()
	if s.x != rackW-3 {
		t.Fatal("поворот у стены")
	}
	for row := rackH - 2; row < rackH; row++ {
		for col := 0; col < rackW-1; col++ {
			s.bins[row][col] = 1
		}
	}
	s.bins[rackH-3][0] = 4
	s.x, s.y, s.load = rackW-1, 0, cargo{{0, 0}, {0, 1}}
	s.layers = 4
	if s.landing() != rackH-2 {
		t.Fatal("проекция")
	}
	m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeySpace})
	if s.layers != 6 || s.bins[rackH-1][0] != 4 || g.wave != 2 || g.score != 405 {
		t.Fatal("не учтена двойная отгрузка")
	}
	for n := 0; n < 40 && g.phase == arcadePlaying; n++ {
		s.key(g, "space")
	}
	if g.phase != arcadeGameOver {
		t.Fatal("переполнение склада")
	}
	m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeyEnter})
	if g.score != 0 || s.layers != 0 || !g.needsTick() {
		t.Fatal("новая игра")
	}
}

func TestArcadeRebound(t *testing.T) {
	m := arcadeTestModel(t, 80, 24)
	m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeyF9})
	m, _ = sendKey(m, runeKey('3'))
	g := m.arcade
	b := &g.rebound
	m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeyLeft})
	if b.x != b.bat || b.flying {
		t.Fatal("подача")
	}
	m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeySpace})
	for range 20 {
		g.step()
	}
	if g.score == 0 || b.left >= 48 {
		t.Fatal("первое попадание")
	}
	b.crates = [4][yardW / crateW]int{}
	b.crates[0][0], b.crates[0][1], b.crates[0][2], b.left = 1, explosive, reinforced, 3
	b.hit(g, 1, 0)
	if b.left != 1 || b.crates[0][2] != 1 {
		t.Fatal("прочность и взрыв")
	}
	b.x, b.y, b.dx, b.dy, b.elapsed = 8, 2, 1, -1, 1
	g.step()
	if g.wave != 2 || b.flying || b.left == 0 {
		t.Fatal("новая партия тары")
	}
	b.flying = true
	b.x, b.y, b.dx, b.dy, b.elapsed = b.bat+2, yardH-2, 1, 1, 1
	g.step()
	if b.dy != -1 || !b.glancing {
		t.Fatal("косой отскок")
	}
	for n := 3; n > 0; n-- {
		b.flying = true
		b.x, b.y, b.dx, b.dy, b.elapsed = 0, yardH-2, -1, 1, 1
		g.step()
		if g.lives != n-1 {
			t.Fatal("промах")
		}
	}
	if g.phase != arcadeGameOver {
		t.Fatal("конец партии")
	}
}

func TestArcadeLongRuns(t *testing.T) {
	for _, key := range []rune{'2', '3'} {
		m := arcadeTestModel(t, 80, 24)
		m, _ = sendKey(m, tea.KeyMsg{Type: tea.KeyF9})
		m, _ = sendKey(m, runeKey(key))
		g := m.arcade
		highest := 1
		rounds := 0
		for i := 0; i < 12000; i++ {
			if g.phase == arcadeGameOver {
				rounds++
				g.startNewGame()
			}
			if g.mode == arcadeRebound {
				b := &g.rebound
				b.key("space")
				if b.y > 6 && b.dy == 1 {
					if b.x < b.bat-1 {
						b.key("left")
					} else if b.x > b.bat+1 {
						b.key("right")
					}
				}
			} else {
				g.stack.key(g, []string{"left", "right", "up", "space", "down"}[g.rng.Intn(5)])
			}
			g.step()
			highest = max(highest, g.wave)
			if i%100 == 0 {
				assertFitsWindow(t, "длинная партия", m)
			}
		}
		t.Logf("игра %c, пройдено партий %d, максимальный уровень %d", key, rounds, highest)
		if g.mode == arcadeRebound && highest < 3 {
			t.Error("дальше второго уровня мяч не прошёл")
		}
	}
}
