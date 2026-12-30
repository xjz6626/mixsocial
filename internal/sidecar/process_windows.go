//go:build windows

package sidecar

import "os/exec"

func sidecarCommand(binary string, args ...string) *exec.Cmd {
	return exec.Command(binary, args...)
}

func stopProcess(command *exec.Cmd, _ bool) error {
	return command.Process.Kill()
}
