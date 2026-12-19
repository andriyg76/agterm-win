package main

import (
	"io"
	"os"
	"syscall"
	"unicode/utf16"
	"unsafe"
)

// a parent that ignored Ctrl-C (a former agterm-sh among them) hands that to every process it starts; clearing it lets
// the children take Ctrl-C, while main's signal.Notify keeps this process waiting for them
func init() {
	syscall.NewLazyDLL("kernel32.dll").NewProc("SetConsoleCtrlHandler").Call(0, 0)
}

// spawn runs application with commandLine as given (a passthrough line reaches cmd.exe unquoted, as sshd would hand it),
// in environ when not nil, and returns its exit code. The child inherits the console and standard handles as they are,
// with no STARTF_USESTDHANDLES: os/exec hands them over explicitly with only those handles inheritable, and a zmx attach
// in an agterm-win pane on a CI runner then never drew its screen (#766).
func spawn(application, commandLine string, environ []string) (int, error) {
	app, err := syscall.UTF16PtrFromString(application)
	if err != nil {
		return 0, err
	}
	line, err := syscall.UTF16PtrFromString(commandLine)
	if err != nil {
		return 0, err
	}
	var flags uint32
	var block *uint16
	if environ != nil {
		units := []uint16{}
		for _, entry := range environ {
			units = append(append(units, utf16.Encode([]rune(entry))...), 0)
		}
		block = &append(units, 0)[0]
		flags = syscall.CREATE_UNICODE_ENVIRONMENT
	}
	startup := syscall.StartupInfo{Cb: uint32(unsafe.Sizeof(syscall.StartupInfo{}))}
	var info syscall.ProcessInformation
	if err := syscall.CreateProcess(app, line, nil, nil, true, flags, block, nil, &startup, &info); err != nil {
		return 0, err
	}
	syscall.CloseHandle(info.Thread)
	defer syscall.CloseHandle(info.Process)
	if _, err := syscall.WaitForSingleObject(info.Process, syscall.INFINITE); err != nil {
		return 0, err
	}
	var code uint32
	if err := syscall.GetExitCodeProcess(info.Process, &code); err != nil {
		return 0, err
	}
	return int(int32(code)), nil
}

func isConsole(input io.Reader) bool {
	file, ok := input.(*os.File)
	var mode uint32
	return ok && syscall.GetConsoleMode(syscall.Handle(file.Fd()), &mode) == nil
}
