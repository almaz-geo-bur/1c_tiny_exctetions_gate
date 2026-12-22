//go:build windows

package main

import (
	"os/exec"
	"testing"
)

func TestHideChildWindowSetsNoWindowOnWindows(t *testing.T) {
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
