package main

import (
	"encoding/json"
	"errors"
	"io"
)

// requestLimit is agterm's bound on a request; a longer prompt is cut, so the question still reaches the user.
const requestLimit = 16 * 1024

const (
	answered byte = 'A'
	refused  byte = 'R'
)

// errRefused is the user cancelling, or agterm refusing the question.
var errRefused = errors.New("not answered")

type request struct {
	Token  string `json:"token"`
	Prompt string `json:"prompt"`
}

// ask sends one request line and reads agterm's reply: a status byte, then for an answer its bytes to the end.
func ask(connection io.ReadWriter, token, prompt string) ([]byte, error) {
	if len(prompt) > requestLimit/2 {
		prompt = prompt[:requestLimit/2]
	}
	line, err := json.Marshal(request{Token: token, Prompt: prompt})
	if err != nil {
		return nil, err
	}
	if _, err := connection.Write(append(line, '\n')); err != nil {
		return nil, err
	}
	reply, err := io.ReadAll(io.LimitReader(connection, 64*1024))
	if err != nil && !errors.Is(err, io.EOF) {
		clear(reply)
		return nil, err
	}
	if len(reply) == 0 || reply[0] != answered {
		clear(reply)
		return nil, errRefused
	}
	return reply[1:], nil
}

// alone answers a prompt that asks agterm nothing, from ssh's SSH_ASKPASS_PROMPT: "none" is a notice, such as a security
// key's touch, that ssh ends by itself (exit 0); "confirm" is a yes or no this helper cannot show, so it says no (exit
// 1), as ssh decided before agterm-win gave it an askpass. Neither shows a question, counts as a Cancel or holds the
// window's logins. ok is false for any other value, which agterm answers.
func alone(mode string) (code int, ok bool) {
	switch mode {
	case "none":
		return 0, true
	case "confirm":
		return 1, true
	}
	return 0, false
}
