//go:build !windows

package main

import (
	"errors"
	"io"
	"os"
	"os/exec"
)

// spawn lets the package build and test off Windows, where agterm-sh never runs.
func spawn(application, commandLine string, environ []string) (int, error) {
	cmd := exec.Command("/bin/sh", "-c", commandLine)
	cmd.Stdin, cmd.Stdout, cmd.Stderr, cmd.Env = os.Stdin, os.Stdout, os.Stderr, environ
	var exit *exec.ExitError
	if err := cmd.Run(); err != nil && !errors.As(err, &exit) {
		return 0, err
	}
	return cmd.ProcessState.ExitCode(), nil
}

func isConsole(io.Reader) bool { return false }
