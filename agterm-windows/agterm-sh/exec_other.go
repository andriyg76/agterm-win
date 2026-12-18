//go:build !windows

package main

import (
	"io"
	"os/exec"
)

// command lets the package build and test off Windows, where agterm-sh never runs.
func command(application, commandLine string) *exec.Cmd {
	return exec.Command("/bin/sh", "-c", commandLine)
}

func isConsole(io.Reader) bool { return false }
