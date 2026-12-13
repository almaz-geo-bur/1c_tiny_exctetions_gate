package main

import (
	"fmt"
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
	"github.com/charmbracelet/x/ansi"
)

func operatorFixture() uiEvent {
	return uiEvent{Kind: "one", Style: "main-menu", Header: "Гейт расширений: demo_test на localhost",
		Items: []string{"Прогон на том, что есть в базе", "Загрузить из Git", "Показать состояние баз", "Откатить обновление", "Настройки", "Выход"},
		Keys:  []string{"2", "4", "f", "e", "l", "p"}, Hints: []string{"", "ветка main", "блокировки и сеансы", "вернуть прежнюю версию", "", ""},
		Sections: []string{"Тестовая база", "", "Рабочая база", "", "Гейт", ""}, Danger: []int{3}}
}

func TestOperatorMenuSectionsAndInfo(t *testing.T) {
	ev := operatorFixture()
	ev.Hints[1] = "сверить"
	ev.Hints[3] = "сверить перед откатом"
	d := newDialog(ev, 64, 18)
	d.Update(tea.KeyMsg{Type: tea.KeyCtrlF})
	d.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune("свер")})
	v := ansi.Strip(d.View())
	if !strings.Contains(v, "ТЕСТОВАЯ БАЗА") || !strings.Contains(v, "РАБОЧАЯ БАЗА") {
		t.Fatalf("нет заголовков при неполных группах\n%s", v)
	}
	d.Update(tea.KeyMsg{Type: tea.KeyTab})
	d.Update(tea.KeyMsg{Type: tea.KeyF1})
	if v = ansi.Strip(d.View()); !strings.Contains(v, "сверить перед откатом") {
		t.Fatalf("потерялось пояснение\n%s", v)
	}
	d.Update(tea.KeyMsg{Type: tea.KeyEsc})
	if d.finished || d.cursor != 3 || !strings.Contains(ansi.Strip(d.View()), "свер") {
		t.Fatal("справка изменила поиск")
	}
}

func TestOperatorScrolledJournal(t *testing.T) {
	m := testModel(76, 22)
	m.running = true
	m.starting = false
	for i := 0; i < 80; i++ {
		m.appendLine(fmt.Sprintf("Строка %d", i))
	}
	m.refreshLog()
	next, _ := m.Update(tea.KeyMsg{Type: tea.KeyPgUp})
	m = next.(model)
	if !strings.Contains(ansi.Strip(m.viewFooter()), "не в конце") {
		t.Fatal("не видно, что журнал прокручен")
	}
	next, _ = m.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune("а")})
	m = next.(model)
	if !m.follow || !m.logView.AtBottom() || strings.Contains(ansi.Strip(m.viewFooter()), "не в конце") {
		t.Fatal("не удалось вернуться к текущим событиям")
	}
}

func TestOperatorMenuFind(t *testing.T) {
	d := newDialog(operatorFixture(), 84, 24)
	d.Update(tea.KeyMsg{Type: tea.KeyTab})
	if d.cursor != 2 || d.finished {
		t.Fatal("Tab не перешёл к рабочей базе")
	}
	d.Update(tea.KeyMsg{Type: tea.KeyShiftTab})
	if d.cursor != 0 {
		t.Fatal("Shift+Tab не вернул в тестовую базу")
	}
	d.Update(tea.KeyMsg{Type: tea.KeyCtrlF})
	for _, r := range "СЕАНС" {
		d.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{r}})
	}
	view := ansi.Strip(d.View())
	if d.finished || strings.Contains(view, "Загрузить из Git") || !strings.Contains(view, "Показать состояние баз") || !strings.Contains(view, "РАБОЧАЯ БАЗА") {
		t.Fatalf("результат поиска\n%s", view)
	}
	d.Update(tea.KeyMsg{Type: tea.KeyEnter})
	if !d.finished || d.result.Index != 2 {
		t.Fatal("потерян исходный номер команды")
	}
}

func TestOperatorMenuNoResults(t *testing.T) {
	m := ask(testModel(66, 19), operatorFixture())
	for _, r := range "/q123" {
		next, _ := m.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{r}})
		m = next.(model)
	}
	if m.dialog == nil || m.stopSent || !strings.Contains(ansi.Strip(m.View()), "Ничего не найдено") {
		t.Fatal("ввод в поиске вызвал команду или остановку")
	}
	for _, key := range []tea.KeyType{tea.KeyDown, tea.KeyEnter, tea.KeyEsc} {
		m.dialog.Update(tea.KeyMsg{Type: key})
	}
	if m.dialog.finished || m.dialog.cursor != 0 || !strings.Contains(ansi.Strip(m.View()), "Загрузить из Git") {
		t.Fatal("Esc должен вернуть исходное меню")
	}
	m.dialog.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'4'}})
	if !m.dialog.finished || m.dialog.result.Index != 1 {
		t.Fatal("после поиска не работают горячие клавиши")
	}
}

func TestOperatorMenuMouseAndResize(t *testing.T) {
	m := ask(testModel(80, 24), operatorFixture())
	d := m.dialog
	d.Update(tea.KeyMsg{Type: tea.KeyCtrlF})
	d.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune("откат")})
	x, y := onScreen(t, m, "Откатить обновление")
	m = mouse(m, x+1, y, tea.MouseButtonLeft)
	if d.finished || d.armed != 3 {
		t.Fatal("первый щелчок не должен запускать откат")
	}
	m = mouse(m, x+1, y, tea.MouseButtonLeft)
	if m.dialog != nil || d.result.Index != 3 {
		t.Fatal("второй щелчок не выбрал исходный пункт")
	}
	for _, size := range [][2]int{{40, 14}, {48, 16}, {64, 18}, {80, 24}, {120, 42}} {
		ev := operatorFixture()
		ev.Notes = []string{"Вход в рабочую базу закрыт", "Ночной прогон прошёл с замечаниями"}
		ev.Detail = "Доступна версия 20261205.120000. Нажмите m, чтобы обновить гейт."
		for i := 0; i < 24; i++ {
			ev.Items = append(ev.Items, fmt.Sprintf("Обновить расширения документа %d", i))
			ev.Sections = append(ev.Sections, "")
			ev.Hints = append(ev.Hints, strings.Repeat("подробности ", 12))
		}
		d := newDialog(ev, size[0], size[1])
		for range ev.Items {
			d.Update(tea.KeyMsg{Type: tea.KeyDown})
			v := d.View()
			if lipgloss.Width(v) > size[0] || lipgloss.Height(v) > size[1]-1 || !strings.Contains(ansi.Strip(v), "›") {
				t.Fatalf("%v строка %d не помещается:\n%s", size, d.cursor, ansi.Strip(v))
			}
		}
	}
}
