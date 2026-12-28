package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

type exchange struct {
	sent  bytes.Buffer
	reply *bytes.Reader
}

func (e *exchange) Write(p []byte) (int, error) { return e.sent.Write(p) }
func (e *exchange) Read(p []byte) (int, error)  { return e.reply.Read(p) }

func TestAnAnswerIsTheReplyAfterItsStatusByte(t *testing.T) {
	e := &exchange{reply: bytes.NewReader([]byte("Asecret word"))}
	answer, err := ask(e, "t1", "me@dev's password: ")
	if err != nil || string(answer) != "secret word" {
		t.Fatalf("answer %q, error %v", answer, err)
	}
	line := e.sent.String()
	if !strings.HasSuffix(line, "\n") || strings.Count(line, "\n") != 1 {
		t.Fatalf("one line expected, sent %q", line)
	}
	var sent request
	if err := json.Unmarshal([]byte(line), &sent); err != nil || sent != (request{Token: "t1", Prompt: "me@dev's password: "}) {
		t.Fatalf("sent %+v, %v", sent, err)
	}
}

func TestARefusalOrNoReplyIsNotAnAnswer(t *testing.T) {
	for _, reply := range []string{"R", "", "Xsomething"} {
		e := &exchange{reply: bytes.NewReader([]byte(reply))}
		if answer, err := ask(e, "t", "p"); !errors.Is(err, errRefused) || answer != nil {
			t.Fatalf("reply %q: answer %q, error %v", reply, answer, err)
		}
	}
}

func TestALongPromptIsCut(t *testing.T) {
	e := &exchange{reply: bytes.NewReader([]byte("A"))}
	if _, err := ask(e, "t", strings.Repeat("x", 3*requestLimit)); err != nil {
		t.Fatal(err)
	}
	if e.sent.Len() > requestLimit {
		t.Fatalf("request of %d bytes", e.sent.Len())
	}
}

func TestANoticeOrAConfirmationAsksAgtermNothing(t *testing.T) {
	for _, c := range []struct {
		mode string
		code int
		ok   bool
	}{{"none", 0, true}, {"confirm", 1, true}, {"", 0, false}, {"other", 0, false}} {
		if code, ok := alone(c.mode); code != c.code || ok != c.ok {
			t.Errorf("SSH_ASKPASS_PROMPT=%q: exit %d, alone %v; want %d, %v", c.mode, code, ok, c.code, c.ok)
		}
	}
}
