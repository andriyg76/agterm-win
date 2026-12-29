package main

import (
	"errors"
	"fmt"
	"os"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

var (
	kernel32                    = syscall.NewLazyDLL("kernel32.dll")
	getNamedPipeServerProcessID = kernel32.NewProc("GetNamedPipeServerProcessId")
	waitNamedPipe               = kernel32.NewProc("WaitNamedPipeW")
)

// errorPipeBusy is ERROR_PIPE_BUSY: every instance of the pipe is taken, as when several sshes ask at once and agterm
// has not made the next one yet.
const errorPipeBusy = syscall.Errno(231)

// dial opens agterm's pipe and checks that the agterm the pipe's name gives serves it, so a program that took that
// name first gets no question it could answer.
func dial(name string) (*os.File, error) {
	const prefix = `\\.\pipe\agterm-askpass-`
	parts := strings.SplitN(strings.TrimPrefix(name, prefix), "-", 2)
	expected, err := strconv.ParseUint(parts[0], 10, 32)
	if !strings.HasPrefix(name, prefix) || len(parts) != 2 || err != nil {
		return nil, fmt.Errorf("%q is not an agterm askpass pipe", name)
	}
	path, err := syscall.UTF16PtrFromString(name)
	if err != nil {
		return nil, err
	}
	// SECURITY_SQOS_PRESENT|SECURITY_IDENTIFICATION: the server may learn who asks but cannot act as this user
	const flags = 0x00100000 | 0x00010000
	// a busy pipe is waited for, up to 10 s, so a login asking beside others joins their question instead of failing
	deadline := time.Now().Add(10 * time.Second)
	handle, err := syscall.CreateFile(path, syscall.GENERIC_READ|syscall.GENERIC_WRITE, 0, nil, syscall.OPEN_EXISTING, flags, 0)
	for errors.Is(err, errorPipeBusy) && time.Now().Before(deadline) {
		waitNamedPipe.Call(uintptr(unsafe.Pointer(path)), 1000)
		handle, err = syscall.CreateFile(path, syscall.GENERIC_READ|syscall.GENERIC_WRITE, 0, nil, syscall.OPEN_EXISTING, flags, 0)
	}
	if err != nil {
		return nil, fmt.Errorf("agterm does not answer on its pipe: %w", err)
	}
	var server uint32
	if ok, _, err := getNamedPipeServerProcessID.Call(uintptr(handle), uintptr(unsafe.Pointer(&server))); ok == 0 {
		syscall.CloseHandle(handle)
		return nil, fmt.Errorf("could not tell who serves the pipe: %w", err)
	}
	if uint64(server) != expected {
		syscall.CloseHandle(handle)
		return nil, fmt.Errorf("the pipe is served by process %d, not agterm's %d", server, expected)
	}
	return os.NewFile(uintptr(handle), name), nil
}
