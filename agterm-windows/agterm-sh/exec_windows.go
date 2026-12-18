package main

import (
	"io"
	"os"
	"os/exec"
	"syscall"
)

// a parent that ignored Ctrl-C (a former agterm-sh among them) hands that to every process it starts; clearing it lets
// the children take Ctrl-C, while main's signal.Notify keeps this process waiting for them
func init() {
	syscall.NewLazyDLL("kernel32.dll").NewProc("SetConsoleCtrlHandler").Call(0, 0)
}

// command runs application with commandLine as given: a passthrough line reaches cmd.exe unquoted, as sshd would hand it.
func command(application, commandLine string) *exec.Cmd {
	return &exec.Cmd{Path: application, Args: []string{application}, SysProcAttr: &syscall.SysProcAttr{CmdLine: commandLine}}
}

func isConsole(input io.Reader) bool {
	file, ok := input.(*os.File)
	var mode uint32
	return ok && syscall.GetConsoleMode(syscall.Handle(file.Fd()), &mode) == nil
}
