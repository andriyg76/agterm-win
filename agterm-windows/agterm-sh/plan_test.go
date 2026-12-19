package main

import (
	"encoding/json"
	"os"
	"os/signal"
	"reflect"
	"strings"
	"testing"
)

// testdata/lines.json pins the lines agtermCore's producers send, in ssh's form and a `{cmd}` record's;
// AgtermWinKitTests' AgtermShLinesTests checks the producers still send them.
func TestProducerLines(t *testing.T) {
	data, err := os.ReadFile("testdata/lines.json")
	if err != nil {
		t.Fatal(err)
	}
	var cases []struct {
		Name      string
		Line      string
		Agtermctl []string
		Program   *struct {
			Executable  string
			Arguments   []string
			Assignments []string
		}
		Exit        *int
		Passthrough bool
	}
	if err := json.Unmarshal(data, &cases); err != nil {
		t.Fatal(err)
	}
	for _, c := range cases {
		want := Plan{Kind: Passthrough}
		switch {
		case c.Agtermctl != nil:
			want = Plan{Kind: Agtermctl, Args: c.Agtermctl}
		case c.Program != nil:
			want = Plan{Kind: Program, Executable: c.Program.Executable, Args: c.Program.Arguments, Assignments: c.Program.Assignments}
		case c.Exit != nil:
			want = Plan{Kind: Exit, Code: *c.Exit}
		}
		if got := Parse(c.Line); !reflect.DeepEqual(got, want) {
			t.Errorf("%s: Parse(%q) = %+v, want %+v", c.Name, c.Line, got, want)
		}
	}
}

func TestParse(t *testing.T) {
	for _, c := range []struct {
		line string
		want Plan
	}{
		{"/bin/sh -c true", Plan{Kind: Exit}},
		{`dir C:\`, Plan{Kind: Passthrough}},
		{"", Plan{Kind: Passthrough}},
		{"'unterminated", Plan{Kind: Passthrough}},
		{"/bin/sh -c 'agtermctl version; del x'", Plan{Kind: Passthrough}},
		{"/usr/bin/env A=1 zmx.exe list", Plan{Kind: Passthrough}},
		{"/usr/bin/env zmx.exe attach other /bin/sh -c x", Plan{Kind: Program, Executable: "zmx.exe",
			Args: append([]string{"attach", "other"}, goneGuard...), Assignments: []string{}}},
		{"/usr/bin/env ZMX_SESSION= ZMX_DIR=/z zmx.exe screen other", Plan{Kind: Program, Executable: "zmx.exe",
			Args: []string{"screen", "other"}, Assignments: []string{"ZMX_SESSION=", "ZMX_DIR=/z"}}},
		{"/usr/bin/env zmx.exe screen other --all", Plan{Kind: Passthrough}},
	} {
		if got := Parse(c.line); !reflect.DeepEqual(got, c.want) {
			t.Errorf("Parse(%q) = %+v, want %+v", c.line, got, c.want)
		}
	}
}

func TestWords(t *testing.T) {
	for _, c := range []struct {
		line string
		want []string
	}{
		{`a 'b c' "d \"e\" \$f \g" h\ i`, []string{"a", "b c", `d "e" $f \g`, "h i"}},
		{"''", []string{""}},
		{"a&&b ; c|d '&'&", []string{"a", "&&", "b", ";", "c", "|", "d", "&", "&"}},
		{`"open`, nil},
	} {
		got, ok := Words(c.line)
		if ok != (c.want != nil) || ok && !reflect.DeepEqual(got, c.want) {
			t.Errorf("Words(%q) = %q, %v, want %q", c.line, got, ok, c.want)
		}
	}
}

func TestCommandLine(t *testing.T) {
	got := CommandLine([]string{`C:\Program Files\zmx.exe`, "attach", "", `say "hi"`, `C:\dir with space\`})
	if want := `"C:\Program Files\zmx.exe" attach "" "say \"hi\"" "C:\dir with space\\"`; got != want {
		t.Errorf("CommandLine = %s, want %s", got, want)
	}
}

// the vectors agtermCore's ZmxSupportTests pins for its own base58
func TestBase58(t *testing.T) {
	if got := base58([]byte("Hello World!")); got != "2NEpo7TZRRrLZSi2U" {
		t.Errorf("base58 = %s", got)
	}
	if got := base58([]byte{0, 0, 1}); got != "112" {
		t.Errorf("base58 = %s", got)
	}
}

// an inherited ZMX_SESSION makes zmx attach switch session instead of reaching the create-only guard
func TestAssignUnsetsWhateverTheCase(t *testing.T) {
	got := assign([]string{"=C:=C:\\x", "Zmx_Session=old", "PATH=p"}, []string{"ZMX_SESSION=", "ZMX_DIR=d"})
	if want := []string{"=C:=C:\\x", "PATH=p", "ZMX_DIR=d"}; !reflect.DeepEqual(got, want) {
		t.Errorf("assign = %q, want %q", got, want)
	}
}

func TestPromptEndsAtExitOrEndOfInput(t *testing.T) {
	interrupts := make(chan os.Signal, 1)
	signal.Notify(interrupts, os.Interrupt)
	s := session{interrupts: interrupts}
	for _, c := range []struct{ input, output string }{
		{"\n/h\ntrue\nexit\nnever\n", "> > " + help + "> > "},
		{"help", "> " + help},
		{"", "> \n"},
	} {
		var output strings.Builder
		if code := s.prompt(strings.NewReader(c.input), &output); code != 0 || output.String() != c.output {
			t.Errorf("prompt(%q) = %d, %q, want %q", c.input, code, output.String(), c.output)
		}
	}
}
