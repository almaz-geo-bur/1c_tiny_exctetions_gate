//go:build !windows

package main

import (
	"os"
	"os/exec"
	"syscall"
)

func hideChildWindow(cmd *exec.Cmd) {}

func processCreationTime(pid int) int64 {
	return 0
}

func processAlive(pid int, createdNano int64) bool {
	if pid <= 0 {
		return false
	}
	p, err := os.FindProcess(pid)
	if err != nil {
		return false
	}
	return p.Signal(syscall.Signal(0)) == nil
}

func killProcessTree(pid int) error {
	if pid <= 0 {
		return os.ErrInvalid
	}
	p, err := os.FindProcess(pid)
	if err != nil {
		return err
	}
	return p.Kill()
}
