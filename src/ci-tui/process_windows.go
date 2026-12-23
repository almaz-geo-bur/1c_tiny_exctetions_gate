//go:build windows

package main

import (
	"os"
	"os/exec"
	"strconv"
	"syscall"
)

const (
	createNoWindow               = 0x08000000
	createNewProcessGroup        = 0x00000200
	processQueryLimitedInfo      = 0x1000
	stillActiveExitCode          = 259
	processStartTimeToleranceNsn = int64(50_000_000) // 50 ms
)

func hideChildWindow(cmd *exec.Cmd) {
	if cmd == nil {
		return
	}
	cmd.SysProcAttr = &syscall.SysProcAttr{
		HideWindow:    true,
		CreationFlags: createNoWindow | createNewProcessGroup,
	}
}

func processCreationTime(pid int) int64 {
	if pid <= 0 {
		return 0
	}
	h, err := syscall.OpenProcess(processQueryLimitedInfo, false, uint32(pid))
	if err != nil {
		return 0
	}
	defer syscall.CloseHandle(h)
	var creation, exit, kernel, user syscall.Filetime
	if err := syscall.GetProcessTimes(h, &creation, &exit, &kernel, &user); err != nil {
		return 0
	}
	return creation.Nanoseconds()
}

func processAlive(pid int, createdNano int64) bool {
	if pid <= 0 {
		return false
	}
	h, err := syscall.OpenProcess(processQueryLimitedInfo, false, uint32(pid))
	if err != nil {
		return false
	}
	defer syscall.CloseHandle(h)
	var exitCode uint32
	if err := syscall.GetExitCodeProcess(h, &exitCode); err != nil || exitCode != stillActiveExitCode {
		return false
	}
	if createdNano > 0 {
		var creation, exit, kernel, user syscall.Filetime
		if err := syscall.GetProcessTimes(h, &creation, &exit, &kernel, &user); err != nil {
			return false
		}
		diff := creation.Nanoseconds() - createdNano
		if diff < 0 {
			diff = -diff
		}
		if diff > processStartTimeToleranceNsn {
			return false
		}
	}
	return true
}

func killProcessTree(pid int) error {
	if pid <= 0 {
		return os.ErrInvalid
	}
	cmd := exec.Command("taskkill.exe", "/PID", strconv.Itoa(pid), "/T", "/F")
	hideChildWindow(cmd)
	_ = cmd.Run()
	if !processAlive(pid, 0) {
		return nil
	}
	p, err := os.FindProcess(pid)
	if err != nil {
		return err
	}
	return p.Kill()
}
