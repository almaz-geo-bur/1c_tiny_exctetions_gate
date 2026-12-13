package main

import "testing"

func TestKillBeforeProcessStart(t *testing.T) {
	if err := (&engine{}).kill(); err == nil {
		t.Fatal("нельзя подтвердить завершение процесса до его запуска")
	}
}
