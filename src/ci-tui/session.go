package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	activeSessionFile = "active-session.json"
	sessionMetaFile   = "session.json"
	streamLogFile     = "stream.log"
	channelExitFile   = "exit.json"
	operationIDFile   = "operation.id"
)

type sessionMeta struct {
	SessionID   string    `json:"sessionId"`
	PID         int       `json:"pid"`
	CreatedNano int64     `json:"createdNano"`
	Script      string    `json:"script"`
	Extra       []string  `json:"extra,omitempty"`
	Channel     string    `json:"channel"`
	StreamPath  string    `json:"streamPath"`
	OperationID string    `json:"operationId,omitempty"`
	StartedAt   time.Time `json:"startedAt"`
}

type channelExitPayload struct {
	ExitCode   int    `json:"exitCode"`
	FinishedAt string `json:"finishedAt"`
}

func writeJSONAtomic(path string, v any) error {
	data, err := json.Marshal(v)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func activeSessionPath(baseDir string) string {
	return filepath.Join(baseDir, "ui", activeSessionFile)
}

func loadActiveSession(baseDir string) (*sessionMeta, error) {
	path := activeSessionPath(baseDir)
	data, err := os.ReadFile(path)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, nil
		}
		return nil, err
	}
	var meta sessionMeta
	if err := json.Unmarshal(data, &meta); err != nil {
		return nil, nil
	}
	if meta.PID <= 0 || meta.Channel == "" || meta.StreamPath == "" {
		return nil, nil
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
		return nil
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

func readExitCode(channel string) (int, bool) {
	if channel == "" {
		return 0, false
	}
	data, err := os.ReadFile(filepath.Join(channel, channelExitFile))
	if err != nil {
		return 0, false
	}
	var payload channelExitPayload
	if err := json.Unmarshal(data, &payload); err != nil {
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
