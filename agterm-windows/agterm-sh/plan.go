package main

import (
	"crypto/sha256"
	"slices"
	"strings"
)

// Plan is what agterm-sh runs for one line an unchanged upstream client sends over ssh (agtermCore's RemoteSession
// POSIX lines). Win32-OpenSSH would otherwise run them through cmd.exe, which cannot; any other line is left to
// cmd.exe /c as sshd would run it, so the key keeps working for ordinary ssh use.
type Plan struct {
	Kind Kind
	// Args are agtermctl's arguments, or the program's after Executable.
	Args       []string
	Executable string
	// Assignments are NAME=value words set for the program; an empty value unsets NAME.
	Assignments []string
	Code        int
}

type Kind int

const (
	Passthrough Kind = iota
	Agtermctl
	Program
	Exit
)

// goneGuard is what zmx-win runs when the named daemon is absent: RemoteSession.attachCommand's create-only guard.
var goneGuard = []string{"cmd.exe", "/d", "/c", "echo agterm: remote session is gone& exit /b 1"}

func Parse(line string) Plan {
	words, ok := Words(line)
	switch {
	case !ok:
	case slices.Equal(words, []string{"true"}):
		return Plan{Kind: Exit}
	case len(words) == 3 && words[0] == "/bin/sh" && words[1] == "-c":
		return chain(words[2])
	case len(words) > 0 && words[0] == "/usr/bin/env":
		return zmx(words[1:])
	}
	return Plan{Kind: Passthrough}
}

// chain reads `PATH=… && [exec] agtermctl …`, the shape of every RemoteSession agtermctl command; the PATH assignment
// names Mac and Linux directories, so the agtermctl.exe beside agterm-sh replaces it.
func chain(script string) Plan {
	words, ok := Words(script)
	if !ok {
		return Plan{Kind: Passthrough}
	}
	// a probe through a record or destination that carries its words as `{cmd}` (RemoteCommands.invocation)
	if slices.Equal(words, []string{"true"}) {
		return Plan{Kind: Exit}
	}
	if len(words) > 1 && isAssignment(words[0]) && words[1] == "&&" {
		words = words[2:]
	}
	if len(words) > 0 && words[0] == "exec" {
		words = words[1:]
	}
	if len(words) == 0 || words[0] != "agtermctl" || slices.ContainsFunc(words[1:], isOperator) {
		return Plan{Kind: Passthrough}
	}
	return Plan{Kind: Agtermctl, Args: words[1:]}
}

// zmx reads the two zmx lines RemoteSession sends, each with the daemon by its portable name, which is mapped back
// to this host's local one:
//   - `ZMX_…= … <zmx> attach <daemon> /bin/sh -c <guard>`, the POSIX guard swapped for a cmd one;
//   - `ZMX_…= … <zmx> screen <daemon>`, the screen the iPhone's Keep current size reads (upstream #1278).
func zmx(words []string) Plan {
	n := 0
	for n < len(words) && isAssignment(words[n]) {
		n++
	}
	rest := words[n:]
	switch {
	case len(rest) == 6 && rest[1] == "attach" && rest[3] == "/bin/sh" && rest[4] == "-c":
		return Plan{Kind: Program, Executable: rest[0], Args: append([]string{"attach", hostDaemonName(rest[2])}, goneGuard...),
			Assignments: words[:n]}
	case len(rest) == 3 && rest[1] == "screen":
		return Plan{Kind: Program, Executable: rest[0], Args: []string{"screen", hostDaemonName(rest[2])}, Assignments: words[:n]}
	}
	return Plan{Kind: Passthrough}
}

func isAssignment(word string) bool {
	split := strings.IndexByte(word, '=')
	if split <= 0 {
		return false
	}
	for _, c := range word[:split] {
		if c != '_' && !('a' <= c && c <= 'z' || 'A' <= c && c <= 'Z' || '0' <= c && c <= '9') {
			return false
		}
	}
	return true
}

func isOperator(word string) bool {
	switch word {
	case "&&", "||", ";", ";;", "|", "&", "<", ">", ">>", "<<", "(", ")":
		return true
	}
	return false
}

// Words splits line as a POSIX shell does, without expansion; false for an unterminated quote.
func Words(line string) ([]string, bool) {
	runes := []rune(line)
	words := []string{}
	var current strings.Builder
	inWord := false
	var previous rune = -1
	flush := func() {
		if inWord {
			words = append(words, current.String())
		}
		current.Reset()
		inWord = false
	}
	for i := 0; i < len(runes); i++ {
		c := runes[i]
		switch c {
		case ' ', '\t', '\n':
			flush()
		case '\'':
			inWord = true
			for i++; ; i++ {
				if i >= len(runes) {
					return nil, false
				}
				if runes[i] == '\'' {
					break
				}
				current.WriteRune(runes[i])
			}
		case '"':
			inWord = true
			for i++; ; i++ {
				if i >= len(runes) {
					return nil, false
				}
				next := runes[i]
				if next == '"' {
					break
				}
				if next != '\\' {
					current.WriteRune(next)
					continue
				}
				if i++; i >= len(runes) {
					return nil, false
				}
				if !strings.ContainsRune("$`\"\\\n", runes[i]) {
					current.WriteRune('\\')
				}
				if runes[i] != '\n' {
					current.WriteRune(runes[i])
				}
			}
		case '\\':
			inWord = true
			if i++; i >= len(runes) {
				return nil, false
			}
			if runes[i] != '\n' {
				current.WriteRune(runes[i])
			}
		case ';', '&', '|', '<', '>', '(', ')':
			// an unquoted operator is a word of its own, so chain sees `agtermctl x; del y` as more than agtermctl
			flush()
			if previous == c && len(words) > 0 && words[len(words)-1] == string(c) {
				words[len(words)-1] += string(c)
			} else {
				words = append(words, string(c))
			}
		default:
			inWord = true
			current.WriteRune(c)
		}
		previous = c
	}
	flush()
	return words, true
}

// CommandLine is argv as one CreateProcess line, each word read back by the program's C runtime
// (agtermCore's WindowsCommandLine.quoted).
func CommandLine(argv []string) string {
	quoted := make([]string, len(argv))
	for i, argument := range argv {
		quoted[i] = quote(argument)
	}
	return strings.Join(quoted, " ")
}

func quote(argument string) string {
	if argument != "" && !strings.ContainsAny(argument, " \t\"") {
		return argument
	}
	var b strings.Builder
	b.WriteByte('"')
	backslashes := 0
	for _, c := range argument {
		switch c {
		case '\\':
			backslashes++
		case '"':
			b.WriteString(strings.Repeat(`\`, backslashes*2+1) + `"`)
			backslashes = 0
		default:
			b.WriteString(strings.Repeat(`\`, backslashes))
			b.WriteRune(c)
			backslashes = 0
		}
	}
	b.WriteString(strings.Repeat(`\`, backslashes*2) + `"`)
	return b.String()
}

// hostDaemonName is agtermCore's ZmxSupport.hostDaemonName on Windows: a portable pane or scratch daemon name becomes
// agterm-win's short opaque one, base58 of the compact id's SHA-256, a scratch's marked by a leading 0.
func hostDaemonName(portable string) string {
	if body, ok := strings.CutPrefix(portable, "agterm-scratch-"); ok && isCompactID(body) {
		return "0" + opaqueID(body, 15)
	}
	if body, ok := strings.CutPrefix(portable, "agterm-"); ok && isCompactID(body) {
		return opaqueID(body, 16)
	}
	return portable
}

func isCompactID(body string) bool {
	if len(body) != 32 {
		return false
	}
	for _, c := range []byte(body) {
		if !('0' <= c && c <= '9' || 'a' <= c && c <= 'f') {
			return false
		}
	}
	return true
}

func opaqueID(text string, length int) string {
	hash := sha256.Sum256([]byte(text))
	return base58(hash[:])[:length]
}

const base58Alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

func base58(data []byte) string {
	var digits []byte // little-endian base-58 digits
	for _, b := range data {
		carry := int(b)
		for i := range digits {
			carry += int(digits[i]) << 8
			digits[i] = byte(carry % 58)
			carry /= 58
		}
		for ; carry > 0; carry /= 58 {
			digits = append(digits, byte(carry%58))
		}
	}
	for _, b := range data {
		if b != 0 {
			break
		}
		digits = append(digits, 0)
	}
	out := make([]byte, len(digits))
	for i, d := range digits {
		out[len(digits)-1-i] = base58Alphabet[d]
	}
	return string(out)
}
