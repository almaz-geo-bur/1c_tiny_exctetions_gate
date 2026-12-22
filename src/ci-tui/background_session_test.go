package main

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	tea "github.com/charmbracelet/bubbletea"
)

// TestMain перехватывает CI_BG_HELPER до flag.Parse(), чтобы тестовый бинарник принимал -UiChannel как движок.
func TestMain(m *testing.M) {
	if os.Getenv("CI_BG_HELPER") == "1" {
		runHelperBackgroundEngine()
		return
	}
	os.Exit(m.Run())
}

// runHelperBackgroundEngine используется как CI_ENGINE для реального E2E с дочерним процессом.
func runHelperBackgroundEngine() {
	channel := ""
	mode := os.Getenv("CI_BG_MODE")
	for i := 0; i < len(os.Args)-1; i++ {
		if os.Args[i] == "-UiChannel" {
			channel = os.Args[i+1]
		}
	}
	opID := "20261223-010203-0123456789abcdef0123456789abcdef"
	fmt.Printf("@@ui:{\"kind\":\"operation\",\"text\":\"%s\"}\n", opID)
	fmt.Println("Старт тестового движка")
	_ = os.WriteFile(filepath.Join(channel, operationIDFile), []byte(opID), 0o644)

	writeExit := func(code int) {
		_ = writeJSONAtomic(filepath.Join(channel, channelExitFile), channelExitPayload{
			ExitCode:   code,
			FinishedAt: time.Now().UTC().Format(time.RFC3339),
		})
	}

	switch mode {
	case "detach-attach":
		fmt.Println("@@ui:{\"kind\":\"progress\",\"title\":\"Проверка\",\"elapsed\":3,\"expected\":10,\"done\":1,\"total\":2,\"detail\":\"шаг 1\",\"remaining\":7,\"remainingUnknown\":0}")
		marker := filepath.Join(channel, "continue.flag")
		deadline := time.Now().Add(15 * time.Second)
		for time.Now().Before(deadline) {
			if _, err := os.Stat(marker); err == nil {
				fmt.Println("Продолжение после возврата")
				writeExit(0)
				os.Exit(0)
			}
			time.Sleep(40 * time.Millisecond)
		}
		writeExit(3)
		os.Exit(3)

	case "question":
		fmt.Println("@@ui:{\"kind\":\"confirm\",\"id\":7,\"header\":\"Продолжить?\",\"yes\":\"Да\",\"no\":\"Нет\"}")
		ansPath := filepath.Join(channel, "a-7.json")
		deadline := time.Now().Add(15 * time.Second)
		for time.Now().Before(deadline) {
			if data, err := os.ReadFile(ansPath); err == nil {
				fmt.Printf("Ответ получен: %s\n", string(data))
				writeExit(0)
				os.Exit(0)
			}
			time.Sleep(40 * time.Millisecond)
		}
		writeExit(4)
		os.Exit(4)

	case "stop":
		stopPath := filepath.Join(channel, "stop")
		deadline := time.Now().Add(15 * time.Second)
		for time.Now().Before(deadline) {
			if _, err := os.Stat(stopPath); err == nil {
				fmt.Println("Штатная остановка выполнена")
				writeExit(1)
				os.Exit(1)
			}
			time.Sleep(40 * time.Millisecond)
		}
		writeExit(5)
		os.Exit(5)

	case "error":
		fmt.Println("Диагностическая ошибка")
		writeExit(7)
		os.Exit(7)

	default:
		writeExit(0)
		os.Exit(0)
	}
}

func helperEngineSpec(t *testing.T, mode string) {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("CI_BG_HELPER", "1")
	t.Setenv("CI_BG_MODE", mode)
	t.Setenv("CI_ENGINE", exe)
}

type replayCaptureModel struct {
	events []uiEvent
}

func (m *replayCaptureModel) Init() tea.Cmd { return nil }
func (m *replayCaptureModel) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch ev := msg.(type) {
	case eventMsg:
		m.events = append(m.events, ev.ev)
	case exitMsg:
		return m, tea.Quit
	}
	return m, nil
}
func (m *replayCaptureModel) View() string { return "" }

func TestHideChildWindowSetsNoWindowOnWindows(t *testing.T) {
	if runtime.GOOS != "windows" {
		t.Skip("Windows-specific creation flags")
	}
	cmd := exec.Command("cmd.exe", "/c", "echo ok")
	hideChildWindow(cmd)
	if cmd.SysProcAttr == nil {
		t.Fatal("SysProcAttr должен быть заполнен")
	}
	const want = 0x08000000 | 0x00000200
	if cmd.SysProcAttr.CreationFlags&want != want {
		t.Fatalf("ожидались флаги 0x%x, получено 0x%x", want, cmd.SysProcAttr.CreationFlags)
	}
}

func TestBackgroundDetachAttachKeepsOperationAndPreventsDuplicate(t *testing.T) {
	helperEngineSpec(t, "detach-attach")
	baseDir := t.TempDir()

	eng1, err := startEngine(baseDir, "run.ps1", nil)
	if err != nil {
		t.Fatalf("startEngine: %v", err)
	}
	defer func() {
		if eng1 != nil && processAlive(eng1.pid, eng1.createdNano) {
			_ = eng1.kill()
		}
	}()

	// Ждём появления operation.id и stream.log, имитируем отсоединение (b).
	var opID string
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if opID = readOperationID(eng1.channel); opID != "" {
			break
		}
		time.Sleep(30 * time.Millisecond)
	}
	if opID == "" {
		t.Fatal("не появился operation.id от фонового движка")
	}
	eng1.setOperationID(opID)

	// Повторный startEngine не должен запускать второй конкурирующий процесс.
	engDup, err := startEngine(baseDir, "run.ps1", nil)
	if err != nil {
		t.Fatalf("повторный startEngine: %v", err)
	}
	if !engDup.attached || engDup.pid != eng1.pid || engDup.getOperationID() != opID {
		t.Fatalf("ожидалось подключение к той же операции: attached=%v pid=%d/%d op=%s/%s",
			engDup.attached, engDup.pid, eng1.pid, engDup.getOperationID(), opID)
	}

	// Проверяем явный attachEngine с тем же operationId.
	eng2, err := attachEngine(baseDir)
	if err != nil {
		t.Fatalf("attachEngine: %v", err)
	}
	if eng2.pid != eng1.pid || eng2.getOperationID() != opID {
		t.Fatalf("attachEngine вернул не ту сессию: pid=%d op=%s", eng2.pid, eng2.getOperationID())
	}

	// Запускаем продолжение и проверяем проигрывание stream.log с начала.
	_ = os.WriteFile(filepath.Join(eng2.channel, "continue.flag"), []byte("1"), 0o644)
	deadline = time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) && processAlive(eng2.pid, eng2.createdNano) {
		time.Sleep(30 * time.Millisecond)
	}
	streamData, err := os.ReadFile(eng2.streamPath)
	if err != nil {
		t.Fatalf("чтение stream.log: %v", err)
	}
	streamText := string(streamData)
	for _, want := range []string{"Старт тестового движка", "Продолжение после возврата", "\"kind\":\"progress\""} {
		if !strings.Contains(streamText, want) {
			t.Errorf("в stream.log нет %q: %s", want, streamText)
		}
	}
	code, ok := readExitCode(eng2.channel)
	if !ok || code != 0 {
		t.Fatalf("ожидался exit.json с кодом 0, получено ok=%v code=%d", ok, code)
	}
	eng2.cleanup()
	if meta, _ := loadActiveSession(baseDir); meta != nil {
		t.Fatalf("active-session.json должен быть очищен после cleanup: %+v", meta)
	}
}

func TestBackgroundDetachKeyDoesNotSendStop(t *testing.T) {
	m := testModel(100, 30)
	m.starting, m.running = false, true
	m.eng = &engine{channel: t.TempDir(), operationID: "20261223-000000-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
	next, cmd := m.Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune("b")})
	got := next.(model)
	if !got.detached || got.stopSent || cmd == nil {
		t.Fatalf("клавиша b должна отсоединять без stop: detached=%v stopSent=%v cmd=%v", got.detached, got.stopSent, cmd != nil)
	}
	if _, err := os.Stat(filepath.Join(m.eng.channel, "stop")); err == nil {
		t.Fatal("клавиша b не должна создавать файл stop")
	}
}

func TestBackgroundQuestionAndSkipReplayedAnsweredQuestion(t *testing.T) {
	helperEngineSpec(t, "question")
	baseDir := t.TempDir()
	eng, err := startEngine(baseDir, "run.ps1", nil)
	if err != nil {
		t.Fatalf("startEngine: %v", err)
	}
	defer func() {
		if processAlive(eng.pid, eng.createdNano) {
			_ = eng.kill()
		}
	}()

	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		data, _ := os.ReadFile(eng.streamPath)
		if strings.Contains(string(data), "\"kind\":\"confirm\"") {
			break
		}
		time.Sleep(30 * time.Millisecond)
	}
	// Неотвеченный вопрос не должен пропускаться.
	if questionAnswered(eng.channel, 7) {
		t.Fatal("вопрос 7 ещё не должен иметь ответа")
	}
	// Явный ответ оператора.
	if err := eng.answerQuestion(7, answer{Yes: true}); err != nil {
		t.Fatalf("answerQuestion: %v", err)
	}
	if !questionAnswered(eng.channel, 7) {
		t.Fatal("вопрос 7 должен быть отмечен как отвеченный")
	}
	deadline = time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) && processAlive(eng.pid, eng.createdNano) {
		time.Sleep(30 * time.Millisecond)
	}
	code, ok := readExitCode(eng.channel)
	if !ok || code != 0 {
		t.Fatalf("ожидался код выхода 0 после ответа на вопрос, получено ok=%v code=%d", ok, code)
	}

	// Проверяем, что при повторном подключении отвеченный вопрос 7 пропускается, а неотвеченный 8 приходит.
	replayStream := filepath.Join(eng.channel, streamLogFile)
	extra := "@@ui:{\"kind\":\"confirm\",\"id\":8,\"header\":\"Второй вопрос?\",\"yes\":\"Да\",\"no\":\"Нет\"}\n"
	f, err := os.OpenFile(replayStream, os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		t.Fatalf("открытие stream.log для replay: %v", err)
	}
	if _, err := f.WriteString(extra); err != nil {
		_ = f.Close()
		t.Fatalf("дозапись stream.log для replay: %v", err)
	}
	_ = f.Close()

	rec := &replayCaptureModel{}
	prog := tea.NewProgram(rec, tea.WithInput(bytes.NewReader(nil)), tea.WithOutput(io.Discard), tea.WithoutRenderer())
	reattached := &engine{
		baseDir:     baseDir,
		pid:         eng.pid,
		createdNano: eng.createdNano,
		streamPath:  replayStream,
		channel:     eng.channel,
		attached:    true,
	}
	go func() {
		prog.Send(reattached.wait(prog))
	}()
	if _, err := prog.Run(); err != nil {
		t.Fatalf("replay prog.Run: %v", err)
	}
	var saw7, saw8 bool
	for _, ev := range rec.events {
		if ev.Kind == "confirm" && ev.ID == 7 {
			saw7 = true
		}
		if ev.Kind == "confirm" && ev.ID == 8 {
			saw8 = true
		}
	}
	if saw7 {
		t.Fatal("при replay отвеченный вопрос 7 не должен показываться повторно")
	}
	if !saw8 {
		t.Fatal("при replay неотвеченный вопрос 8 должен прийти в интерфейс")
	}
}

func TestBackgroundGracefulStopAndErrorExitCode(t *testing.T) {
	t.Run("stop", func(t *testing.T) {
		helperEngineSpec(t, "stop")
		baseDir := t.TempDir()
		eng, err := startEngine(baseDir, "run.ps1", nil)
		if err != nil {
			t.Fatal(err)
		}
		if err := eng.requestStop(); err != nil {
			t.Fatal(err)
		}
		deadline := time.Now().Add(5 * time.Second)
		for time.Now().Before(deadline) && processAlive(eng.pid, eng.createdNano) {
			time.Sleep(30 * time.Millisecond)
		}
		code, ok := readExitCode(eng.channel)
		if !ok || code != 1 {
			t.Fatalf("ожидался код выхода 1 после stop, получено ok=%v code=%d", ok, code)
		}
	})

	t.Run("error", func(t *testing.T) {
		helperEngineSpec(t, "error")
		baseDir := t.TempDir()
		eng, err := startEngine(baseDir, "run.ps1", nil)
		if err != nil {
			t.Fatal(err)
		}
		deadline := time.Now().Add(5 * time.Second)
		for time.Now().Before(deadline) && processAlive(eng.pid, eng.createdNano) {
			time.Sleep(30 * time.Millisecond)
		}
		code, ok := readExitCode(eng.channel)
		if !ok || code != 7 {
			t.Fatalf("ожидался код выхода 7 при ошибке, получено ok=%v code=%d", ok, code)
		}
	})
}

func TestBackgroundAttachRefusesMissingSession(t *testing.T) {
	_, err := attachEngine(t.TempDir())
	if err == nil {
		t.Fatal("ожидался отказ attachEngine при отсутствии живой сессии")
	}
}
