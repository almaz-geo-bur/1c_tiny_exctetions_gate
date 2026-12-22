package main

// Движок - run.ps1 или deploy.ps1. ci.exe запускает его с ключом -UiChannel <папка>, читает его вывод
// построчно и отвечает на вопросы файлами в папке канала. Протокол описан в ui.ps1.

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	tea "github.com/charmbracelet/bubbletea"
)

const uiPrefix = "@@ui:"

// uiEvent - строка «@@ui:{json}» из вывода движка.
type uiEvent struct {
	deployPlanFields
	Kind        string     `json:"kind"`
	ID          int        `json:"id"`
	Header      string     `json:"header"`
	Notes       []string   `json:"notes"`
	Items       []string   `json:"items"`
	Steps       []string   `json:"steps"`
	Parallel    []string   `json:"parallel"`
	Groups      []string   `json:"groups"`
	Value       string     `json:"value"`
	Secret      bool       `json:"secret"`
	Danger      []int      `json:"danger"`
	Current     string     `json:"current"`
	Blocks      []subBlock `json:"blocks"`
	Preselected []int      `json:"preselected"`
	AllowEmpty  bool       `json:"allowEmpty"` // вопрос many: Enter без отметок - ответ «ни одного», а не отказ
	Restart     bool       `json:"restart"`    // событие close: после выхода открыть ci заново (новый ci.exe)
	DefaultNo   bool       `json:"defaultNo"`  // вопрос confirm: Enter сразу выбирает «нет»
	Sections    []string   `json:"sections"`   // вопрос one: заголовок группы перед пунктом, "" - нет; по одному на пункт
	Keys        []string   `json:"keys"`       // вопрос one: своя клавиша пункта (1-9, a-z) вместо порядковой; по одной на пункт
	Hints       []string   `json:"hints"`      // вопрос one: пояснение пункта серым рядом с подписью, "" - нет; по одному на пункт
	Status      string     `json:"status"`     // событие step: итог долгой операции - OK, WARN или FAIL
	Ops         bool       `json:"ops"`        // событие plan: план долгих операций без вердикта, шаги закрывает событие step
	Yes         string     `json:"yes"`
	No          string     `json:"no"`
	Lines       []string   `json:"lines"`
	Poll        bool       `json:"poll"`
	Style       string     `json:"style"`
	As          string     `json:"as"`       // событие next: "section" или "line"
	Summary     string     `json:"summary"`  // событие fold: короткая сводка рядом с заголовком
	Expanded    bool       `json:"expanded"` // событие fold: раскрыт ли изначально
	Text        string     `json:"text"`
	More        []string   `json:"more"`
	Title       string     `json:"title"`
	Elapsed     float64    `json:"elapsed"`
	Expected    float64    `json:"expected"`
	// Сколько осталось всего прогона по оценке скрипта, секунд; -1 - неизвестно. RemainingUnknown - сколько
	// оставшихся шагов без статистики (их время в оценку не вошло).
	Remaining        *float64 `json:"remaining"`
	RemainingUnknown int      `json:"remainingUnknown"`
	Done             int      `json:"done"`
	Total            int      `json:"total"`
	Detail           string   `json:"detail"`
}

// answer - ответ на вопрос, файл a-<id>.json в папке канала.
type answer struct {
	Cancel  bool   `json:"cancel"`
	Index   int    `json:"index"`
	Indexes []int  `json:"indexes"`
	Yes     bool   `json:"yes"`
	Text    string `json:"text"`
}

// Сообщения от движка в модель.
type lineMsg struct {
	text   string
	stderr bool
}
type eventMsg struct{ ev uiEvent }
type exitMsg struct {
	code int
	err  error
}

type engine struct {
	baseDir          string
	sessionID        string
	pid              int
	createdNano      int64
	childPID         int
	childCreatedNano int64
	cmd              *exec.Cmd
	streamPath       string
	channel          string
	started          time.Time
	script           string
	attached         bool
	mu               sync.Mutex
	operationID      string
}

func (e *engine) setOperationID(id string) {
	if e == nil || id == "" {
		return
	}
	e.mu.Lock()
	changed := e.operationID != id
	e.operationID = id
	base, sid, pid, created, childPID, childCreated, script, ch, sp, started := e.baseDir, e.sessionID, e.pid, e.createdNano, e.childPID, e.childCreatedNano, e.script, e.channel, e.streamPath, e.started
	e.mu.Unlock()
	if changed && base != "" && sid != "" && ch != "" && isManagedChannelDir(base, ch, sid) {
		if unlock, err := acquireSessionLock(base, 2*time.Second); err == nil {
			defer unlock()
			// Не перезаписываем active-session.json, если уже началась другая операция.
			if cur, cerr := loadActiveSession(base); cerr == nil && cur != nil && cur.SessionID == sid {
				_ = saveSessionMeta(base, &sessionMeta{
					SessionID:        sid,
					PID:              pid,
					CreatedNano:      created,
					ChildPID:         childPID,
					ChildCreatedNano: childCreated,
					Script:           script,
					Channel:          ch,
					StreamPath:       sp,
					OperationID:      id,
					StartedAt:        started,
				})
			}
		}
	}
}

func (e *engine) getOperationID() string {
	if e == nil {
		return ""
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.operationID
}

// envWithoutPSModulePath убирает PSModulePath перед запуском powershell.exe: PowerShell 7 (pwsh)
// передаёт дочерним процессам путь к своим модулям в начале PSModulePath, из-за чего в Windows PowerShell 5.1
// ломается загрузка Microsoft.PowerShell.Utility (включая Import-PowerShellDataFile). Без этой переменной
// Windows PowerShell 5.1 сам собирает штатный PSModulePath из реестра и системного каталога.
func envWithoutPSModulePath(env []string) []string {
	out := make([]string, 0, len(env))
	for _, entry := range env {
		if key, _, ok := strings.Cut(entry, "="); ok && strings.EqualFold(key, "PSModulePath") {
			continue
		}
		out = append(out, entry)
	}
	return out
}

// engineCommand - чем запускать движок. Переменная CI_ENGINE (команда через «|») - для проверки ci.exe
// без 1С: подставляется поддельный движок.
func engineCommand(baseDir, script string, extra []string, channel string) *exec.Cmd {
	if fake := os.Getenv("CI_ENGINE"); fake != "" {
		parts := strings.Split(fake, "|")
		args := append(parts[1:], extra...)
		args = append(args, "-UiChannel", channel)
		return exec.Command(parts[0], args...)
	}
	args := []string{"-NoProfile", "-ExecutionPolicy", "Bypass", "-File", filepath.Join(baseDir, script)}
	args = append(args, extra...)
	args = append(args, "-UiChannel", channel)
	cmd := exec.Command("powershell.exe", args...)
	cmd.Env = envWithoutPSModulePath(os.Environ())
	return cmd
}

func attachEngine(baseDir string) (*engine, error) {
	meta, err := loadActiveSession(baseDir)
	if err != nil {
		return nil, fmt.Errorf("не удалось прочитать состояние фоновой операции: %w", err)
	}
	if meta == nil {
		return nil, errors.New("активная фоновая операция не найдена")
	}
	return &engine{
		baseDir:          baseDir,
		sessionID:        meta.SessionID,
		pid:              meta.PID,
		createdNano:      meta.CreatedNano,
		childPID:         meta.ChildPID,
		childCreatedNano: meta.ChildCreatedNano,
		streamPath:       meta.StreamPath,
		channel:          meta.Channel,
		started:          meta.StartedAt,
		script:           meta.Script,
		attached:         true,
		operationID:      meta.OperationID,
	}, nil
}

func startEngine(baseDir, script string, extra []string) (*engine, error) {
	if os.Getenv("CI_ENGINE") == "" {
		scriptPath := filepath.Join(baseDir, script)
		if _, err := os.Stat(scriptPath); err != nil {
			return nil, fmt.Errorf("не удалось открыть %s. Проверьте путь и восстановите скрипт из установленного комплекта. Затем нажмите Enter. Причина: %w", scriptPath, err)
		}
	}
	unlock, err := acquireSessionLock(baseDir, 5*time.Second)
	if err != nil {
		return nil, fmt.Errorf("не удалось заблокировать запуск %s: %w", script, err)
	}
	defer unlock()

	// Если уже идёт фоновая операция, подключаемся к ней вместо запуска второго конкурирующего процесса.
	meta, err := loadActiveSession(baseDir)
	if err != nil {
		return nil, fmt.Errorf("не удалось проверить активную фоновую операцию: %w", err)
	}
	if meta != nil {
		return &engine{
			baseDir:          baseDir,
			sessionID:        meta.SessionID,
			pid:              meta.PID,
			createdNano:      meta.CreatedNano,
			childPID:         meta.ChildPID,
			childCreatedNano: meta.ChildCreatedNano,
			streamPath:       meta.StreamPath,
			channel:          meta.Channel,
			started:          meta.StartedAt,
			script:           meta.Script,
			attached:         true,
			operationID:      meta.OperationID,
		}, nil
	}
	pruneCompletedChannels(baseDir, "", channelRetention)

	// Папка канала - в папке гейта (ui\), а не в %TEMP%: сессионную временную папку RDP Windows чистит при
	// отключении, и вопрос, оставшийся без ответа на ночь, уже не получал ответа. Не вышло - %TEMP%, как раньше.
	uiDir := filepath.Join(baseDir, "ui")
	_ = os.MkdirAll(uiDir, 0o755)
	channel, err := os.MkdirTemp(uiDir, channelDirPrefix)
	if err != nil {
		channel, err = os.MkdirTemp("", channelDirPrefix)
	}
	if err != nil {
		return nil, fmt.Errorf("не удалось создать папку для связи с %s. Проверьте свободное место и право записи в %s или временную папку Windows. Затем нажмите Enter. Причина: %w", script, uiDir, err)
	}
	streamPath := filepath.Join(channel, streamLogFile)
	sessionID := filepath.Base(channel)
	spec := supervisorSpec{
		BaseDir:    baseDir,
		SessionID:  sessionID,
		Script:     script,
		Extra:      extra,
		Channel:    channel,
		StreamPath: streamPath,
	}
	specPath := filepath.Join(channel, supervisorSpecFile)
	if err := writeJSONAtomic(specPath, spec); err != nil {
		_ = os.RemoveAll(channel)
		return nil, fmt.Errorf("не удалось подготовить параметры запуска %s. Проверьте право записи в %s. Затем нажмите Enter. Причина: %w", script, channel, err)
	}
	exe, err := os.Executable()
	if err != nil {
		_ = os.RemoveAll(channel)
		return nil, fmt.Errorf("не удалось определить путь к ci.exe для запуска %s: %w", script, err)
	}
	supCmd := exec.Command(exe)
	supCmd.Dir = baseDir
	supCmd.Stdin = nil
	supCmd.Stdout = nil
	supCmd.Stderr = nil
	supCmd.Env = append(envWithoutKeys(os.Environ(), "CI_BG_SUPERVISOR", "CI_BG_SPEC"),
		"CI_BG_SUPERVISOR=1",
		"CI_BG_SPEC="+specPath,
	)
	hideChildWindow(supCmd)
	if err := supCmd.Start(); err != nil {
		_ = os.RemoveAll(channel)
		return nil, fmt.Errorf("не запустился супервизор для %s. Проверьте доступность %s. Затем нажмите Enter. Причина: %w", script, exe, err)
	}
	supPID := supCmd.Process.Pid
	supCreated := processCreationTime(supPID)
	started := time.Now()
	// Освобождаем объект процесса, чтобы супервизор не оставался привязан к монитору.
	_ = supCmd.Process.Release()

	startedPath := filepath.Join(channel, supervisorStartedFile)
	errPath := filepath.Join(channel, supervisorErrFile)
	var childStarted supervisorStarted
	deadline := time.Now().Add(5 * time.Second)
	for {
		if data, rerr := os.ReadFile(errPath); rerr == nil {
			var se supervisorStartErr
			_ = json.Unmarshal(data, &se)
			_ = killProcessTree(supPID)
			_ = os.RemoveAll(channel)
			cmdPath := se.CmdPath
			if cmdPath == "" {
				cmdPath = script
			}
			return nil, fmt.Errorf("не запустился %s. Проверьте, что программа %s доступна и разрешена к запуску из %s. Затем нажмите Enter. Причина: %s", script, cmdPath, baseDir, se.Error)
		}
		if data, rerr := os.ReadFile(startedPath); rerr == nil {
			if jerr := json.Unmarshal(data, &childStarted); jerr == nil && childStarted.ChildPID > 0 {
				break
			}
		}
		if !processAlive(supPID, supCreated) || time.Now().After(deadline) {
			_ = killProcessTree(supPID)
			_ = os.RemoveAll(channel)
			return nil, fmt.Errorf("не удалось дождаться запуска %s. Проверьте доступность программы и права запуска в %s. Затем нажмите Enter.", script, baseDir)
		}
		time.Sleep(20 * time.Millisecond)
	}

	newMeta := &sessionMeta{
		SessionID:        sessionID,
		PID:              supPID,
		CreatedNano:      supCreated,
		ChildPID:         childStarted.ChildPID,
		ChildCreatedNano: childStarted.ChildCreatedNano,
		Script:           script,
		Extra:            extra,
		Channel:          channel,
		StreamPath:       streamPath,
		StartedAt:        started,
	}
	if err := saveSessionMeta(baseDir, newMeta); err != nil {
		if childStarted.ChildPID > 0 {
			_ = killProcessTree(childStarted.ChildPID)
		}
		_ = killProcessTree(supPID)
		_ = os.RemoveAll(channel)
		return nil, fmt.Errorf("не удалось зарегистрировать сеанс %s: %w", script, err)
	}
	return &engine{
		baseDir:          baseDir,
		sessionID:        sessionID,
		pid:              supPID,
		createdNano:      supCreated,
		childPID:         childStarted.ChildPID,
		childCreatedNano: childStarted.ChildCreatedNano,
		streamPath:       streamPath,
		channel:          channel,
		started:          started,
		script:           script,
	}, nil
}

// Модель уже приняла engineStartedMsg: даже короткий процесс не пришлёт выход раньше запуска.
func (e *engine) wait(p *tea.Program) tea.Msg {
	if e.cmd != nil {
		var (
			waitErr error
			code    int
		)
		waitDone := make(chan struct{})
		go func() {
			waitErr = e.cmd.Wait()
			if e.cmd.ProcessState != nil {
				code = e.cmd.ProcessState.ExitCode()
			}
			close(waitDone)
		}()
		e.tailStream(p, waitDone)
		return exitMsg{code: code, err: waitErr}
	}
	e.tailStream(p, nil)
	for tries := 0; tries < 5; tries++ {
		if payload, ok := readExitPayload(e.channel); ok {
			var exitErr error
			if payload.ExitCode != 0 && payload.Err != "" {
				exitErr = errors.New(payload.Err)
			}
			return exitMsg{code: payload.ExitCode, err: exitErr}
		}
		time.Sleep(20 * time.Millisecond)
	}
	return exitMsg{code: -1, err: errors.New("фоновый процесс завершился без exit.json")}
}

func (e *engine) emitLine(p *tea.Program, raw string, skipQuestions map[int]bool) {
	line := strings.TrimRight(raw, "\r")
	line = strings.TrimPrefix(line, "\ufeff")
	if strings.HasPrefix(line, uiPrefix) {
		var ev uiEvent
		if err := json.Unmarshal([]byte(line[len(uiPrefix):]), &ev); err == nil {
			if ev.Kind == "operation" && ev.Text != "" {
				e.setOperationID(ev.Text)
			}
			if skipQuestions != nil && isQuestionKind(ev.Kind) {
				if skipQuestions[ev.ID] || questionAnswered(e.channel, ev.ID) {
					return
				}
			}
			if skipQuestions != nil && ev.Kind == "answered" {
				return
			}
			p.Send(eventMsg{ev: ev})
			return
		}
	}
	p.Send(lineMsg{text: line})
}

func collectResolvedQuestionIDs(data []byte) map[int]bool {
	resolved := make(map[int]bool)
	for _, raw := range bytes.Split(data, []byte("\n")) {
		line := strings.TrimRight(string(raw), "\r")
		line = strings.TrimPrefix(line, "\ufeff")
		if !strings.HasPrefix(line, uiPrefix) {
			continue
		}
		var ev uiEvent
		if err := json.Unmarshal([]byte(line[len(uiPrefix):]), &ev); err == nil && (ev.Kind == "cancel" || ev.Kind == "answered") && ev.ID > 0 {
			resolved[ev.ID] = true
		}
	}
	return resolved
}

func (e *engine) tailStream(p *tea.Program, waitDone <-chan struct{}) {
	var f *os.File
	var err error
	for tries := 0; tries < 20; tries++ {
		f, err = os.Open(e.streamPath)
		if err == nil {
			break
		}
		time.Sleep(25 * time.Millisecond)
	}
	if err != nil {
		if waitDone != nil {
			<-waitDone
		}
		return
	}
	defer f.Close()

	var partial []byte
	buf := make([]byte, 32*1024)
	if e.attached {
		// Сначала проигрываем уже записанную историю, пропуская отвеченные и снятые вопросы.
		initial, _ := io.ReadAll(f)
		resolved := collectResolvedQuestionIDs(initial)
		lines := bytes.Split(initial, []byte("\n"))
		for i := 0; i < len(lines)-1; i++ {
			e.emitLine(p, string(lines[i]), resolved)
		}
		if len(lines) > 0 && len(lines[len(lines)-1]) > 0 {
			partial = append(partial, lines[len(lines)-1]...)
		}
	}

	lastOpCheck := time.Time{}
	drain := func(flushPartial bool) {
		for {
			n, rerr := f.Read(buf)
			if n > 0 {
				chunk := append(partial, buf[:n]...)
				partial = nil
				for {
					idx := bytes.IndexByte(chunk, '\n')
					if idx < 0 {
						partial = append(partial, chunk...)
						break
					}
					e.emitLine(p, string(chunk[:idx]), nil)
					chunk = chunk[idx+1:]
				}
			}
			if rerr != nil {
				break
			}
		}
		if flushPartial && len(partial) > 0 {
			e.emitLine(p, string(partial), nil)
			partial = nil
		}
	}

	for {
		drain(false)
		if time.Since(lastOpCheck) >= 500*time.Millisecond {
			lastOpCheck = time.Now()
			if e.getOperationID() == "" {
				if opID := readOperationID(e.channel); opID != "" {
					e.setOperationID(opID)
					p.Send(eventMsg{ev: uiEvent{Kind: "operation", Text: opID}})
				}
			}
		}
		if waitDone != nil {
			select {
			case <-waitDone:
				drain(true)
				return
			default:
				time.Sleep(50 * time.Millisecond)
			}
		} else {
			if !processAlive(e.pid, e.createdNano) {
				drain(true)
				return
			}
			time.Sleep(80 * time.Millisecond)
		}
	}
}

// answerQuestion кладёт ответ в папку канала. Сначала во временный файл, потом переименование:
// движок не прочитает недописанный ответ.
func (e *engine) answerQuestion(id int, a answer) error {
	if a.Indexes == nil {
		a.Indexes = []int{}
	}
	data, err := json.Marshal(a)
	if err != nil {
		return err
	}
	// Папку канала могли удалить (чистка временных файлов): создаём заново - движок ждёт ответ по тому же пути.
	if err := os.MkdirAll(e.channel, 0o755); err != nil {
		return err
	}
	final := filepath.Join(e.channel, fmt.Sprintf("a-%d.json", id))
	tmp := final + ".tmp"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, final)
}

// requestStop - просьба движку остановиться штатно (со снятием блокировок).
func (e *engine) requestStop() error {
	if err := os.MkdirAll(e.channel, 0o755); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(e.channel, "stop"), []byte("stop"), 0o644)
}

// kill - если движок не реагирует на просьбу.
func (e *engine) kill() error {
	if e == nil {
		return fmt.Errorf("процесс ещё не запущен")
	}
	var firstErr error
	if e.childPID > 0 && processAlive(e.childPID, e.childCreatedNano) {
		if err := killProcessTree(e.childPID); err != nil && firstErr == nil {
			firstErr = err
		}
	}
	if e.pid > 0 {
		if err := killProcessTree(e.pid); err != nil && firstErr == nil {
			firstErr = err
		}
		return firstErr
	}
	if e.cmd == nil || e.cmd.Process == nil {
		if firstErr != nil {
			return firstErr
		}
		return fmt.Errorf("процесс ещё не запущен")
	}
	return killProcessTree(e.cmd.Process.Pid)
}

// cleanup снимает отметку завершённой сессии, но не удаляет общий каталог канала:
// его могут дочитывать другие подключённые мониторы. Старые каналы убирает pruneCompletedChannels.
func (e *engine) cleanup() {
	if e == nil || e.baseDir == "" || e.sessionID == "" {
		return
	}
	if e.pid > 0 && processAlive(e.pid, e.createdNano) {
		return
	}
	if unlock, err := acquireSessionLock(e.baseDir, 2*time.Second); err == nil {
		clearActiveSession(e.baseDir, e.sessionID)
		unlock()
	} else {
		clearActiveSession(e.baseDir, e.sessionID)
	}
}
