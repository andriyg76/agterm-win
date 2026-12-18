// agterm-sh is Windows OpenSSH's DefaultShell, so any client reaches this host as a POSIX one: whichever of agterm-win
// and agterm-server serves this user's state (#637); Parse says what it runs. sshd starts it per session as
// `agterm-sh.exe -c <command>`, as does a remotes.conf record naming it with `-c {cmd}`; `--state-dir DIR` first reaches
// a server in a state directory of its own instead. A key's forced command gets SSH_ORIGINAL_COMMAND, but
// OpenSSH_for_Windows 9.5 hands every session multiplexed over one connection the first session's command, and a Mac
// multiplexes its remote window's commands (#331). With no command it reads lines at a `> ` prompt.
package main

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

func main() {
	// Ctrl-C and Ctrl-Break reach every process on the console; this one only waits for its child, which takes them
	interrupts := make(chan os.Signal, 1)
	signal.Notify(interrupts, os.Interrupt)
	args := os.Args[1:]
	if len(args) >= 2 && args[0] == "--state-dir" {
		os.Setenv("AGTERM_STATE_DIR", args[1])
		args = args[2:]
	}
	shell := os.Getenv("ComSpec")
	if shell == "" {
		shell = `C:\Windows\System32\cmd.exe`
	}
	s := session{shell: shell, interrupts: interrupts}
	if len(args) >= 2 && (args[0] == "-c" || args[0] == "/c") {
		os.Exit(s.dispatch(strings.Join(args[1:], " ")))
	}
	if line, ok := os.LookupEnv("SSH_ORIGINAL_COMMAND"); ok {
		os.Exit(s.dispatch(line))
	}
	os.Exit(s.prompt(os.Stdin, os.Stdout))
}

type session struct {
	shell      string
	interrupts chan os.Signal
}

func (s session) dispatch(line string) int {
	plan := Parse(line)
	switch plan.Kind {
	case Agtermctl:
		self, err := os.Executable()
		if err != nil {
			return failed("agtermctl.exe", err)
		}
		agtermctl := filepath.Join(filepath.Dir(self), "agtermctl.exe")
		return run(agtermctl, CommandLine(append([]string{agtermctl}, plan.Args...)), nil)
	case Program:
		return run(plan.Executable, CommandLine(append([]string{plan.Executable}, plan.Args...)), plan.Assignments)
	case Exit:
		return plan.Code
	}
	return run(s.shell, CommandLine([]string{s.shell})+" /c "+line, nil)
}

const help = `agterm-sh runs each line as one command:
  /bin/sh -c '[PATH=… &&] [exec] agtermctl ARGS'          agtermctl.exe beside agterm-sh with ARGS
  /usr/bin/env [NAME=value …] ZMX attach NAME /bin/sh -c GUARD   attach to a zmx session
  cmd, %ComSpec%     an interactive cmd.exe; its exit returns here
  powershell         an interactive Windows PowerShell; its exit returns here
  help, /h           this list
  exit               end the session, as end of input does
  anything else      runs as %ComSpec% /c LINE
`

// prompt reads lines at `> ` and runs each as dispatch does, until `exit` or the end of input.
func (s session) prompt(input io.Reader, output io.Writer) int {
	reader := bufio.NewReader(input)
	console := isConsole(input)
	for {
		drain(s.interrupts)
		fmt.Fprint(output, "> ")
		line, err := reader.ReadString('\n')
		if err != nil && line == "" {
			// a console read that Ctrl-C cut short returns nothing, as end of input does
			if console && errors.Is(err, io.EOF) && interrupted(s.interrupts) {
				fmt.Fprintln(output)
				continue
			}
			fmt.Fprintln(output)
			return 0
		}
		switch command := strings.TrimSpace(line); strings.ToLower(command) {
		case "":
		case "exit":
			return 0
		case "help", "/h":
			fmt.Fprint(output, help)
		case "cmd", "%comspec%":
			run(s.shell, CommandLine([]string{s.shell}), nil)
		case "powershell":
			path, lookErr := exec.LookPath("powershell.exe")
			if lookErr != nil {
				failed("powershell.exe", lookErr)
				break
			}
			run(path, CommandLine([]string{path}), nil)
		default:
			s.dispatch(command)
		}
		if err != nil {
			return 0
		}
	}
}

func drain(interrupts chan os.Signal) {
	for {
		select {
		case <-interrupts:
		default:
			return
		}
	}
}

// interrupted waits briefly for the console's Ctrl-C, whose handler runs on a thread of its own.
func interrupted(interrupts chan os.Signal) bool {
	select {
	case <-interrupts:
		return true
	case <-time.After(100 * time.Millisecond):
		return false
	}
}

// run starts application with commandLine on this process's console and standard handles, with assignments applied to
// its environment, and returns its exit code.
func run(application, commandLine string, assignments []string) int {
	cmd := command(application, commandLine)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	if len(assignments) > 0 {
		cmd.Env = assign(os.Environ(), assignments)
	}
	if err := cmd.Start(); err != nil {
		return failed(application, err)
	}
	var exit *exec.ExitError
	if err := cmd.Wait(); err != nil && !errors.As(err, &exit) {
		return failed(application, err)
	}
	return cmd.ProcessState.ExitCode()
}

func failed(application string, err error) int {
	fmt.Fprintf(os.Stderr, "agterm-sh: could not start %s: %v\n", application, err)
	return 127
}

// assign applies NAME=value words to environ; an empty value unsets NAME. Windows names ignore case.
func assign(environ, assignments []string) []string {
	environ = slices.Clone(environ)
	for _, assignment := range assignments {
		name, value, _ := strings.Cut(assignment, "=")
		environ = slices.DeleteFunc(environ, func(entry string) bool { return strings.EqualFold(envName(entry), name) })
		if value != "" {
			environ = append(environ, assignment)
		}
	}
	return environ
}

// envName is entry's name; Windows keeps per-drive directories as `=C:=C:\…`, whose name starts with `=`.
func envName(entry string) string {
	if i := strings.IndexByte(entry[min(1, len(entry)):], '='); i >= 0 {
		return entry[:i+1]
	}
	return entry
}
