package main

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	tea "github.com/charmbracelet/bubbletea"
)

// TestMain перехватывает CI_BG_SUPERVISOR и CI_BG_HELPER до flag.Parse(), чтобы тестовый бинарник принимал -UiChannel как движок.
func TestMain(m *testing.M) {
	if os.Getenv("CI_BG_SUPERVISOR") == "1" {
		os.Exit(runBackgroundSupervisor())
	}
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
	if countFile := os.Getenv("CI_BG_COUNT_FILE"); countFile != "" {
		f, err := os.OpenFile(countFile, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
		if err == nil {
			_, _ = fmt.Fprintf(f, "%d\n", os.Getpid())
			_ = f.Close()
		}
	}
	opID := "20261223-010203-0123456789abcdef0123456789abcdef"
	fmt.Printf("@@ui:{\"kind\":\"operation\",\"text\":\"%s\"}\n", opID)
	fmt.Println("Старт тестового движка")
	_ = os.WriteFile(filepath.Join(channel, operationIDFile), []byte(opID), 0o644)

	switch mode {
	case "detach-attach":
		fmt.Println("@@ui:{\"kind\":\"progress\",\"title\":\"Проверка\",\"elapsed\":3,\"expected\":10,\"done\":1,\"total\":2,\"detail\":\"шаг 1\",\"remaining\":7,\"remainingUnknown\":0}")
		marker := filepath.Join(channel, "continue.flag")
		deadline := time.Now().Add(15 * time.Second)
		for time.Now().Before(deadline) {
			if _, err := os.Stat(marker); err == nil {
				fmt.Println("Продолжение после возврата")
				os.Exit(0)
			}
			time.Sleep(40 * time.Millisecond)
		}
		os.Exit(3)

	case "question":
		fmt.Println("@@ui:{\"kind\":\"confirm\",\"id\":7,\"header\":\"Продолжить?\",\"yes\":\"Да\",\"no\":\"Нет\"}")
		ansPath := filepath.Join(channel, "a-7.json")
		deadline := time.Now().Add(15 * time.Second)
		for time.Now().Before(deadline) {
			if data, err := os.ReadFile(ansPath); err == nil {
				// Как настоящий gate/ui.ps1: удаляем a-7.json сразу после чтения и шлём answered без текста ответа.
				_ = os.Remove(ansPath)
				_ = data
				fmt.Println("@@ui:{\"kind\":\"answered\",\"id\":7}")
				fmt.Println("Ответ принят")
				os.Exit(0)
			}
			time.Sleep(40 * time.Millisecond)
		}
		os.Exit(4)

	case "two-monitors":
		fmt.Println("Строка до выхода")
		marker := filepath.Join(channel, "finish.flag")
		deadline := time.Now().Add(15 * time.Second)
		for time.Now().Before(deadline) {
			if _, err := os.Stat(marker); err == nil {
				fmt.Println("Завершение для двух мониторов")
				os.Exit(5)
			}
			time.Sleep(30 * time.Millisecond)
		}
		os.Exit(9)

	case "stop":
		stopPath := filepath.Join(channel, "stop")
		deadline := time.Now().Add(15 * time.Second)
		for time.Now().Before(deadline) {
			if _, err := os.Stat(stopPath); err == nil {
				fmt.Println("Штатная остановка выполнена")
				os.Exit(1)
			}
			time.Sleep(40 * time.Millisecond)
		}
		os.Exit(5)

	case "error":
		fmt.Println("Диагностическая ошибка")
		os.Exit(7)

	default:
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

	engDup, err := startEngine(baseDir, "run.ps1", nil)
	if err != nil {
		t.Fatalf("повторный startEngine: %v", err)
	}
	if !engDup.attached || engDup.pid != eng1.pid || engDup.getOperationID() != opID {
		t.Fatalf("ожидалось подключение к той же операции: attached=%v pid=%d/%d op=%s/%s",
			engDup.attached, engDup.pid, eng1.pid, engDup.getOperationID(), opID)
	}

	eng2, err := attachEngine(baseDir)
	if err != nil {
		t.Fatalf("attachEngine: %v", err)
	}
	if eng2.pid != eng1.pid || eng2.getOperationID() != opID {
		t.Fatalf("attachEngine вернул не ту сессию: pid=%d op=%s", eng2.pid, eng2.getOperationID())
	}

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
	if meta, err := loadActiveSession(baseDir); err != nil || meta != nil {
		t.Fatalf("active-session.json должен быть очищен после выхода: meta=%+v err=%v", meta, err)
	}
	// Канал сохраняется до плановой уборки (чтобы второй монитор успел дочитать результат).
	if _, err := os.Stat(filepath.Join(eng2.channel, channelExitFile)); err != nil {
		t.Fatalf("exit.json не должен удаляться сразу после cleanup: %v", err)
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

func TestBackgroundQuestionReplayAfterAnswerFileDeleted(t *testing.T) {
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
	if questionAnswered(eng.channel, 7) {
		t.Fatal("вопрос 7 ещё не должен иметь ответа")
	}
	if err := eng.answerQuestion(7, answer{Yes: true}); err != nil {
		t.Fatalf("answerQuestion: %v", err)
	}
	deadline = time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) && processAlive(eng.pid, eng.createdNano) {
		time.Sleep(30 * time.Millisecond)
	}
	// Как в настоящем gate/ui.ps1: a-7.json уже удалён хелпером после чтения.
	if questionAnswered(eng.channel, 7) {
		t.Fatal("a-7.json должен быть удалён движком после чтения")
	}
	code, ok := readExitCode(eng.channel)
	if !ok || code != 0 {
		t.Fatalf("ожидался код выхода 0 после ответа на вопрос, получено ok=%v code=%d", ok, code)
	}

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
		t.Fatal("после удаления a-7.json и события answered вопрос 7 не должен показываться повторно")
	}
	if !saw8 {
		t.Fatal("при replay неотвеченный вопрос 8 должен прийти в интерфейс")
	}
}

func TestBackgroundExitCodeCapturedWithoutScriptExitJson(t *testing.T) {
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
			t.Fatalf("супервизор должен записать код выхода 1 после stop, получено ok=%v code=%d", ok, code)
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
			t.Fatalf("супервизор должен записать код выхода 7 при ошибке, получено ok=%v code=%d", ok, code)
		}
	})
}

func TestBackgroundAttachRefusesMissingSession(t *testing.T) {
	_, err := attachEngine(t.TempDir())
	if err == nil {
		t.Fatal("ожидался отказ attachEngine при отсутствии живой сессии")
	}
}

func TestCleanupRefusesForeignChannelDirectory(t *testing.T) {
	baseDir := t.TempDir()
	foreignDir := t.TempDir()
	sentinel := filepath.Join(foreignDir, "keep.txt")
	if err := os.WriteFile(sentinel, []byte("precious"), 0o644); err != nil {
		t.Fatal(err)
	}
	fakeStream := filepath.Join(foreignDir, streamLogFile)
	_ = os.WriteFile(fakeStream, []byte("log"), 0o644)

	// 1. Внешний каталог в active-session.json отклоняется загрузчиком и не удаляется.
	if err := writeJSONAtomic(activeSessionPath(baseDir), sessionMeta{
		SessionID:   "ci-ui-fake",
		PID:         os.Getpid(),
		CreatedNano: processCreationTime(os.Getpid()),
		Script:      "run.ps1",
		Channel:     foreignDir,
		StreamPath:  fakeStream,
	}); err != nil {
		t.Fatal(err)
	}
	if meta, err := loadActiveSession(baseDir); err == nil || meta != nil {
		t.Fatalf("loadActiveSession должен отклонять чужой каталог: meta=%+v err=%v", meta, err)
	}
	if removeManagedChannel(baseDir, foreignDir, "ci-ui-fake") {
		t.Fatal("removeManagedChannel не должен удалять посторонний каталог")
	}
	if _, err := os.Stat(sentinel); err != nil {
		t.Fatalf("файл в постороннем каталоге удалён: %v", err)
	}

	// 2. Каталог внутри ui/ без корректного session.json также не удаляется.
	unowned := filepath.Join(baseDir, "ui", "ci-ui-unowned")
	if err := os.MkdirAll(unowned, 0o755); err != nil {
		t.Fatal(err)
	}
	unownedFile := filepath.Join(unowned, "keep.txt")
	if err := os.WriteFile(unownedFile, []byte("keep"), 0o644); err != nil {
		t.Fatal(err)
	}
	if removeManagedChannel(baseDir, unowned, "ci-ui-unowned") {
		t.Fatal("removeManagedChannel не должен удалять каталог без подтверждённого session.json")
	}
	if _, err := os.Stat(unownedFile); err != nil {
		t.Fatalf("файл в неподтверждённом каталоге удалён: %v", err)
	}
}

func TestBackgroundConcurrentStartEngineSpawnsOnlyOneProcess(t *testing.T) {
	helperEngineSpec(t, "detach-attach")
	baseDir := t.TempDir()
	countFile := filepath.Join(baseDir, "started-pids.txt")
	t.Setenv("CI_BG_COUNT_FILE", countFile)

	const workers = 4
	results := make([]*engine, workers)
	errs := make([]error, workers)
	var wg sync.WaitGroup
	startGate := make(chan struct{})
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			<-startGate
			results[idx], errs[idx] = startEngine(baseDir, "run.ps1", nil)
		}(i)
	}
	close(startGate)
	wg.Wait()
	defer func() {
		seen := map[int]bool{}
		for _, eng := range results {
			if eng != nil && eng.pid > 0 && !seen[eng.pid] {
				seen[eng.pid] = true
				if processAlive(eng.pid, eng.createdNano) {
					_ = eng.kill()
				}
			}
		}
	}()

	var owner *engine
	attachedCount := 0
	for i, err := range errs {
		if err != nil {
			t.Fatalf("горутина %d: startEngine вернул ошибку: %v", i, err)
		}
		if results[i].attached {
			attachedCount++
		} else {
			owner = results[i]
		}
	}
	if owner == nil {
		t.Fatal("должен быть ровно один первичный запуск")
	}
	defer func() {
		if processAlive(owner.pid, owner.createdNano) {
			_ = owner.kill()
		}
	}()
	if attachedCount != workers-1 {
		t.Fatalf("ожидалось %d подключений к одной операции, получено %d", workers-1, attachedCount)
	}
	for i, eng := range results {
		if eng.pid != owner.pid || eng.sessionID != owner.sessionID {
			t.Fatalf("горутина %d получила другой процесс: pid=%d/%d session=%s/%s",
				i, eng.pid, owner.pid, eng.sessionID, owner.sessionID)
		}
	}
	_ = os.WriteFile(filepath.Join(owner.channel, "continue.flag"), []byte("1"), 0o644)
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) && processAlive(owner.pid, owner.createdNano) {
		time.Sleep(30 * time.Millisecond)
	}
	data, err := os.ReadFile(countFile)
	if err != nil {
		t.Fatalf("чтение %s: %v", countFile, err)
	}
	lines := strings.Fields(string(data))
	if len(lines) != 1 {
		t.Fatalf("ожидался запуск ровно одного процесса-движка, получено %d: %v", len(lines), lines)
	}
}

func TestBackgroundTwoConcurrentMonitorsBothReceiveExitCode(t *testing.T) {
	helperEngineSpec(t, "two-monitors")
	baseDir := t.TempDir()

	eng1, err := startEngine(baseDir, "run.ps1", nil)
	if err != nil {
		t.Fatalf("startEngine: %v", err)
	}
	eng2, err := attachEngine(baseDir)
	if err != nil {
		t.Fatalf("attachEngine: %v", err)
	}

	m1 := &replayCaptureModel{}
	m2 := &replayCaptureModel{}
	p1 := tea.NewProgram(m1, tea.WithInput(bytes.NewReader(nil)), tea.WithOutput(io.Discard), tea.WithoutRenderer())
	p2 := tea.NewProgram(m2, tea.WithInput(bytes.NewReader(nil)), tea.WithOutput(io.Discard), tea.WithoutRenderer())

	res1 := make(chan exitMsg, 1)
	res2 := make(chan exitMsg, 1)
	go func() {
		msg := eng1.wait(p1).(exitMsg)
		eng1.cleanup()
		res1 <- msg
		p1.Send(msg)
	}()
	go func() {
		msg := eng2.wait(p2).(exitMsg)
		eng2.cleanup()
		res2 <- msg
		p2.Send(msg)
	}()
	time.Sleep(150 * time.Millisecond)
	_ = os.WriteFile(filepath.Join(eng1.channel, "finish.flag"), []byte("1"), 0o644)

	if _, err := p1.Run(); err != nil {
		t.Fatalf("p1.Run: %v", err)
	}
	if _, err := p2.Run(); err != nil {
		t.Fatalf("p2.Run: %v", err)
	}
	e1 := <-res1
	e2 := <-res2
	if e1.code != 5 || e2.code != 5 {
		t.Fatalf("оба монитора должны получить код 5: m1=%+v m2=%+v", e1, e2)
	}
	if _, err := os.Stat(filepath.Join(eng1.channel, channelExitFile)); err != nil {
		t.Fatalf("exit.json не должен исчезать во время работы подключённых мониторов: %v", err)
	}
}
