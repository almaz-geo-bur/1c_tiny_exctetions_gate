package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"
)

const (
	activeSessionFile = "active-session.json"
	sessionMetaFile   = "session.json"
	sessionLockFile   = "session.lock"
	streamLogFile     = "stream.log"
	channelExitFile   = "exit.json"
	operationIDFile   = "operation.id"
	channelDirPrefix  = "ci-ui-"
	channelRetention  = 10 * time.Minute
	staleLockAge      = 30 * time.Second
)

type sessionMeta struct {
	SessionID        string    `json:"sessionId"`
	PID              int       `json:"pid"`
	CreatedNano      int64     `json:"createdNano"`
	ChildPID         int       `json:"childPid,omitempty"`
	ChildCreatedNano int64     `json:"childCreatedNano,omitempty"`
	Script           string    `json:"script"`
	Extra            []string  `json:"extra,omitempty"`
	Channel          string    `json:"channel"`
	StreamPath       string    `json:"streamPath"`
	OperationID      string    `json:"operationId,omitempty"`
	StartedAt        time.Time `json:"startedAt"`
}

type channelExitPayload struct {
	ExitCode   int    `json:"exitCode"`
	FinishedAt string `json:"finishedAt"`
	Err        string `json:"err,omitempty"`
}

type sessionLockHolder struct {
	PID         int   `json:"pid"`
	CreatedNano int64 `json:"createdNano"`
}

var sessionLockMu sync.Mutex

func writeJSONAtomic(path string, v any) error {
	data, err := json.Marshal(v)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp := fmt.Sprintf("%s.%d.%d.tmp", path, os.Getpid(), time.Now().UnixNano())
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

func activeSessionPath(baseDir string) string {
	return filepath.Join(baseDir, "ui", activeSessionFile)
}

func sameDirPath(a, b string) bool {
	if a == "" || b == "" {
		return false
	}
	absA, errA := filepath.Abs(filepath.Clean(a))
	absB, errB := filepath.Abs(filepath.Clean(b))
	if errA != nil || errB != nil {
		return false
	}
	if runtime.GOOS == "windows" {
		return strings.EqualFold(absA, absB)
	}
	return absA == absB
}

func isManagedChannelDir(baseDir, channel, sessionID string) bool {
	if channel == "" || sessionID == "" {
		return false
	}
	if !strings.HasPrefix(sessionID, channelDirPrefix) || filepath.Base(sessionID) != sessionID || strings.ContainsAny(sessionID, `/\`) {
		return false
	}
	absChannel, err := filepath.Abs(filepath.Clean(channel))
	if err != nil {
		return false
	}
	if filepath.Base(absChannel) != sessionID {
		return false
	}
	parent := filepath.Dir(absChannel)
	parentOK := sameDirPath(parent, os.TempDir())
	if !parentOK && baseDir != "" {
		parentOK = sameDirPath(parent, filepath.Join(baseDir, "ui"))
	}
	if !parentOK {
		return false
	}
	fi, err := os.Lstat(absChannel)
	if err != nil || !fi.IsDir() || fi.Mode()&os.ModeSymlink != 0 {
		return false
	}
	data, err := os.ReadFile(filepath.Join(absChannel, sessionMetaFile))
	if err != nil {
		return false
	}
	var stored sessionMeta
	if err := json.Unmarshal(data, &stored); err != nil {
		return false
	}
	if stored.SessionID != sessionID || !sameDirPath(stored.Channel, absChannel) {
		return false
	}
	return true
}

func removeManagedChannel(baseDir, channel, sessionID string) bool {
	if !isManagedChannelDir(baseDir, channel, sessionID) {
		return false
	}
	absChannel, err := filepath.Abs(filepath.Clean(channel))
	if err != nil {
		return false
	}
	if err := os.RemoveAll(absChannel); err != nil {
		return false
	}
	return true
}

func acquireSessionLock(baseDir string, timeout time.Duration) (func(), error) {
	if baseDir == "" {
		return nil, fmt.Errorf("не указана папка гейта для блокировки сеанса")
	}
	uiDir := filepath.Join(baseDir, "ui")
	if err := os.MkdirAll(uiDir, 0o755); err != nil {
		return nil, err
	}
	lockPath := filepath.Join(uiDir, sessionLockFile)
	holderData, err := json.Marshal(sessionLockHolder{
		PID:         os.Getpid(),
		CreatedNano: processCreationTime(os.Getpid()),
	})
	if err != nil {
		return nil, err
	}
	deadline := time.Now().Add(timeout)
	// Внутри одного процесса сериализуем горутины, чтобы не сталкиваться с блокировкой удаления файла в Windows.
	sessionLockMu.Lock()
	for {
		f, err := os.OpenFile(lockPath, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o644)
		if err == nil {
			_, werr := f.Write(holderData)
			cerr := f.Close()
			if werr != nil || cerr != nil {
				for i := 0; i < 20; i++ {
					if rerr := os.Remove(lockPath); rerr == nil || os.IsNotExist(rerr) {
						break
					}
					time.Sleep(5 * time.Millisecond)
				}
				sessionLockMu.Unlock()
				if werr != nil {
					return nil, werr
				}
				return nil, cerr
			}
			var once sync.Once
			return func() {
				once.Do(func() {
					for i := 0; i < 20; i++ {
						if rerr := os.Remove(lockPath); rerr == nil || os.IsNotExist(rerr) {
							break
						}
						time.Sleep(5 * time.Millisecond)
					}
					sessionLockMu.Unlock()
				})
			}, nil
		}
		if !os.IsExist(err) {
			sessionLockMu.Unlock()
			return nil, err
		}
		stale := false
		if data, rerr := os.ReadFile(lockPath); rerr == nil {
			var holder sessionLockHolder
			if jerr := json.Unmarshal(data, &holder); jerr == nil && holder.PID > 0 {
				if !processAlive(holder.PID, holder.CreatedNano) {
					stale = true
				}
			} else if fi, serr := os.Stat(lockPath); serr == nil && time.Since(fi.ModTime()) >= staleLockAge {
				stale = true
			}
		} else if fi, serr := os.Stat(lockPath); serr == nil && time.Since(fi.ModTime()) >= staleLockAge {
			stale = true
		}
		if stale {
			_ = os.Remove(lockPath)
			continue
		}
		if time.Now().After(deadline) {
			sessionLockMu.Unlock()
			return nil, fmt.Errorf("не удалось получить блокировку сеанса %s за %s", lockPath, timeout)
		}
		time.Sleep(25 * time.Millisecond)
	}
}

func pruneCompletedChannels(baseDir, keepSessionID string, retention time.Duration) {
	if baseDir == "" {
		return
	}
	uiDir := filepath.Join(baseDir, "ui")
	entries, err := os.ReadDir(uiDir)
	if err != nil {
		return
	}
	cutoff := time.Now().Add(-retention)
	for _, entry := range entries {
		name := entry.Name()
		if !entry.IsDir() || !strings.HasPrefix(name, channelDirPrefix) || name == keepSessionID {
			continue
		}
		ch := filepath.Join(uiDir, name)
		if !isManagedChannelDir(baseDir, ch, name) {
			continue
		}
		data, err := os.ReadFile(filepath.Join(ch, sessionMetaFile))
		if err != nil {
			continue
		}
		var meta sessionMeta
		if err := json.Unmarshal(data, &meta); err != nil {
			continue
		}
		if meta.PID > 0 && processAlive(meta.PID, meta.CreatedNano) {
			continue
		}
		refPath := filepath.Join(ch, channelExitFile)
		fi, err := os.Stat(refPath)
		if err != nil {
			fi, err = os.Stat(filepath.Join(ch, sessionMetaFile))
			if err != nil {
				continue
			}
		}
		if fi.ModTime().Before(cutoff) {
			removeManagedChannel(baseDir, ch, name)
		}
	}
}

func loadActiveSession(baseDir string) (*sessionMeta, error) {
	path := activeSessionPath(baseDir)
	data, err := os.ReadFile(path)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, nil
		}
		return nil, fmt.Errorf("не удалось прочитать %s: %w", path, err)
	}
	var meta sessionMeta
	if err := json.Unmarshal(data, &meta); err != nil {
		return nil, fmt.Errorf("повреждён файл активной сессии %s: %w", path, err)
	}
	if meta.PID <= 0 || meta.Channel == "" || meta.StreamPath == "" || meta.SessionID == "" {
		return nil, fmt.Errorf("неполные сведения об активной сессии в %s", path)
	}
	if !isManagedChannelDir(baseDir, meta.Channel, meta.SessionID) {
		return nil, fmt.Errorf("недопустимый каталог канала %q в %s", meta.Channel, path)
	}
	if !sameDirPath(filepath.Dir(meta.StreamPath), meta.Channel) || filepath.Base(meta.StreamPath) != streamLogFile {
		return nil, fmt.Errorf("недопустимый путь журнала %q в %s", meta.StreamPath, path)
	}
	if !processAlive(meta.PID, meta.CreatedNano) {
		return nil, nil
	}
	if meta.OperationID == "" {
		meta.OperationID = readOperationID(meta.Channel)
	}
	return &meta, nil
}

func saveSessionMeta(baseDir string, meta *sessionMeta) error {
	if meta == nil || meta.Channel == "" {
		return fmt.Errorf("пустые метаданные сеанса")
	}
	if err := writeJSONAtomic(filepath.Join(meta.Channel, sessionMetaFile), meta); err != nil {
		return err
	}
	return writeJSONAtomic(activeSessionPath(baseDir), meta)
}

func clearActiveSession(baseDir, sessionID string) {
	if baseDir == "" || sessionID == "" {
		return
	}
	path := activeSessionPath(baseDir)
	data, err := os.ReadFile(path)
	if err != nil {
		return
	}
	var meta sessionMeta
	if err := json.Unmarshal(data, &meta); err != nil {
		return
	}
	if meta.SessionID == sessionID {
		_ = os.Remove(path)
	}
}

func readExitPayload(channel string) (channelExitPayload, bool) {
	if channel == "" {
		return channelExitPayload{}, false
	}
	data, err := os.ReadFile(filepath.Join(channel, channelExitFile))
	if err != nil {
		return channelExitPayload{}, false
	}
	var payload channelExitPayload
	if err := json.Unmarshal(data, &payload); err != nil {
		return channelExitPayload{}, false
	}
	return payload, true
}

func readExitCode(channel string) (int, bool) {
	payload, ok := readExitPayload(channel)
	if !ok {
		return 0, false
	}
	return payload.ExitCode, true
}

func readOperationID(channel string) string {
	if channel == "" {
		return ""
	}
	data, err := os.ReadFile(filepath.Join(channel, operationIDFile))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(strings.TrimPrefix(string(data), "\ufeff"))
}

func isQuestionKind(kind string) bool {
	switch kind {
	case "one", "many", "confirm", "text", "view":
		return true
	default:
		return false
	}
}

func questionAnswered(channel string, id int) bool {
	if channel == "" || id <= 0 {
		return false
	}
	_, err := os.Stat(filepath.Join(channel, fmt.Sprintf("a-%d.json", id)))
	return err == nil
}
