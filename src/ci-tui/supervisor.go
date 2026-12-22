package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	supervisorSpecFile    = "supervisor.json"
	supervisorStartedFile = "started.json"
	supervisorErrFile     = "startup-error.json"
)

type supervisorSpec struct {
	BaseDir    string   `json:"baseDir"`
	SessionID  string   `json:"sessionId"`
	Script     string   `json:"script"`
	Extra      []string `json:"extra,omitempty"`
	Channel    string   `json:"channel"`
	StreamPath string   `json:"streamPath"`
}

type supervisorStarted struct {
	ChildPID         int   `json:"childPid"`
	ChildCreatedNano int64 `json:"childCreatedNano"`
}

type supervisorStartErr struct {
	Error   string `json:"error"`
	CmdPath string `json:"cmdPath"`
}

func envWithoutKeys(env []string, drop ...string) []string {
	out := make([]string, 0, len(env))
	for _, entry := range env {
		key, _, ok := strings.Cut(entry, "=")
		skip := false
		if ok {
			for _, name := range drop {
				if strings.EqualFold(key, name) {
					skip = true
					break
				}
			}
		}
		if !skip {
			out = append(out, entry)
		}
	}
	return out
}

func runBackgroundSupervisor() int {
	specPath := os.Getenv("CI_BG_SPEC")
	if specPath == "" {
		return 1
	}
	data, err := os.ReadFile(specPath)
	if err != nil {
		return 1
	}
	var spec supervisorSpec
	if err := json.Unmarshal(data, &spec); err != nil {
		return 1
	}
	streamFile, err := os.OpenFile(spec.StreamPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		_ = writeJSONAtomic(filepath.Join(spec.Channel, supervisorErrFile), supervisorStartErr{
			Error: err.Error(),
		})
		_ = writeJSONAtomic(filepath.Join(spec.Channel, channelExitFile), channelExitPayload{
			ExitCode:   -1,
			FinishedAt: time.Now().UTC().Format(time.RFC3339),
			Err:        err.Error(),
		})
		return 1
	}
	cmd := engineCommand(spec.BaseDir, spec.Script, spec.Extra, spec.Channel)
	cmd.Dir = spec.BaseDir
	cmd.Stdin = nil
	cmd.Stdout = streamFile
	cmd.Stderr = streamFile
	baseEnv := cmd.Env
	if len(baseEnv) == 0 {
		baseEnv = os.Environ()
	}
	cmd.Env = envWithoutKeys(baseEnv, "CI_BG_SUPERVISOR", "CI_BG_SPEC")
	hideChildWindow(cmd)

	if err := cmd.Start(); err != nil {
		_ = streamFile.Close()
		_ = writeJSONAtomic(filepath.Join(spec.Channel, supervisorErrFile), supervisorStartErr{
			Error:   err.Error(),
			CmdPath: cmd.Path,
		})
		_ = writeJSONAtomic(filepath.Join(spec.Channel, channelExitFile), channelExitPayload{
			ExitCode:   -1,
			FinishedAt: time.Now().UTC().Format(time.RFC3339),
			Err:        err.Error(),
		})
		return 1
	}
	// Дескриптор унаследован дочерним процессом; супервизору он больше не нужен.
	_ = streamFile.Close()

	childPID := cmd.Process.Pid
	childCreated := processCreationTime(childPID)
	_ = writeJSONAtomic(filepath.Join(spec.Channel, supervisorStartedFile), supervisorStarted{
		ChildPID:         childPID,
		ChildCreatedNano: childCreated,
	})

	waitErr := cmd.Wait()
	code := 0
	if cmd.ProcessState != nil {
		code = cmd.ProcessState.ExitCode()
	} else if waitErr != nil {
		code = 1
	}
	errText := ""
	if waitErr != nil {
		errText = waitErr.Error()
	}
	// Корневой супервизор единолично записывает окончательный код выхода до снятия active-session.json.
	_ = writeJSONAtomic(filepath.Join(spec.Channel, channelExitFile), channelExitPayload{
		ExitCode:   code,
		FinishedAt: time.Now().UTC().Format(time.RFC3339),
		Err:        errText,
	})
	if unlock, lerr := acquireSessionLock(spec.BaseDir, 3*time.Second); lerr == nil {
		clearActiveSession(spec.BaseDir, spec.SessionID)
		unlock()
	} else {
		clearActiveSession(spec.BaseDir, spec.SessionID)
	}
	return code
}
