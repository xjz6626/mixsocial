//go:build !windows

package sidecar

import (
	"os/exec"
	"syscall"
)

func sidecarCommand(binary string, args ...string) *exec.Cmd {
	// The sidecar writes cookies with mode 0644, including after logout.
	// Set the mask only in the child and exec in place to retain its process group.
	shellArgs := []string{"-c", `umask 077 && exec "$@"`, "sh", binary}
	command := exec.Command("/bin/sh", append(shellArgs, args...)...)
	command.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	return command
}

func stopProcess(command *exec.Cmd, force bool) error {
	signal := syscall.SIGTERM
	if force {
		signal = syscall.SIGKILL
	}
	return syscall.Kill(-command.Process.Pid, signal)
}
