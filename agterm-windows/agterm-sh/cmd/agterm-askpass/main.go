// agterm-askpass is ssh's SSH_ASKPASS in an agterm-win server window (#588): ssh runs it with its prompt as the only
// argument, and it asks the agterm that started that ssh, over the pipe AGTERM_ASKPASS names, with the window's
// AGTERM_ASKPASS_TOKEN. It prints the answer on stdout and exits 0, or exits 1 when the user cancelled or agterm
// refused. It holds nothing: it asks once and ends, and agterm decides what is asked and what is kept.
package main

import (
	"fmt"
	"os"
)

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "agterm-askpass: ssh runs this with its prompt; it is not meant to be run by hand")
		os.Exit(2)
	}
	// a notice (touch the security key) or a yes-or-no confirmation: agterm is not asked
	if code, ok := alone(os.Getenv("SSH_ASKPASS_PROMPT")); ok {
		os.Exit(code)
	}
	pipe, token := os.Getenv("AGTERM_ASKPASS"), os.Getenv("AGTERM_ASKPASS_TOKEN")
	if pipe == "" || token == "" {
		fmt.Fprintln(os.Stderr, "agterm-askpass: no agterm window to ask (AGTERM_ASKPASS is not set)")
		os.Exit(1)
	}
	connection, err := dial(pipe)
	if err != nil {
		fmt.Fprintln(os.Stderr, "agterm-askpass:", err)
		os.Exit(1)
	}
	defer connection.Close()
	answer, err := ask(connection, token, os.Args[1])
	if err != nil {
		fmt.Fprintln(os.Stderr, "agterm-askpass:", err)
		os.Exit(1)
	}
	_, err = os.Stdout.Write(append(answer, '\n'))
	clear(answer)
	if err != nil {
		os.Exit(1)
	}
}
