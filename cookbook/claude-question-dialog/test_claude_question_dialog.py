#!/usr/bin/env python3

import json
import os
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = Path(os.environ.get("CLAUDE_QUESTION_DIALOG_SCRIPT", HERE / "claude-question-dialog.sh"))


def call(questions, **extra):
    return {"hook_event_name": "PreToolUse", "tool_name": "AskUserQuestion", "tool_input": {"questions": questions}, **extra}


THEME = {"question": "Which theme?", "header": "Theme", "multiSelect": False,
         "options": [{"label": "Light", "description": "bright"}, {"label": "Dark"}]}
TOOLS = {"question": "Which tools?", "header": "Tools", "multiSelect": True,
         "options": [{"label": "git"}, {"label": "jq"}, {"label": "fzf"}]}


class ClaudeQuestionDialogTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.replies = self.home / "replies"
        self.calls = self.home / "calls.jsonl"
        bin_dir = self.home / "bin"
        bin_dir.mkdir()
        fake = bin_dir / "agtermctl"
        # each call logs its argv and answers with the next line of the replies file
        fake.write_text(textwrap.dedent(f"""\
            #!/bin/bash
            reply() {{ n=$(($(cat {self.home}/n 2>/dev/null || echo 0) + 1)); echo $n > {self.home}/n; sed -n "${{n}}p" {self.replies}; }}
            case "$1 $2" in
            "agent-question "*) sleep 3; exit 0 ;;
            "session "*) echo "$3" >> {self.home}/status; exit 0 ;;
            "ask result") reply; exit 0 ;;
            "ask cancel") echo "$3" >> {self.home}/cancelled; exit 0 ;;
            esac
            python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' "$@" >> {self.calls}
            case " $* " in *" --no-block "*) echo '{{"id":"A1"}}' ;; *) reply ;; esac
        """))
        fake.chmod(0o755)
        # stands in for Claude Code: runs the hooks of one call side by side, agterm's agent-question among them
        claude = bin_dir / "claude"
        claude.write_text("#!/bin/bash\n[ -n \"$HELD\" ] && { agtermctl agent-question >/dev/null 2>&1 & }\nbash \"$1\"\n")
        claude.chmod(0o755)
        self.env = {"PATH": f"{bin_dir}:{os.environ['PATH']}", "HOME": str(self.home),
                    "AGTERM_SESSION_ID": "S1", "AGTERM_PANE_ID": "P1", "CLAUDE_CODE_ENTRYPOINT": "cli"}

    def run_hook(self, payload, replies, **env):
        self.replies.write_text("".join(json.dumps(r) + "\n" for r in replies))
        (self.home / "n").unlink(missing_ok=True)
        # orphaned, so the agent that runs this test is not in the hook's ancestry
        done = subprocess.run(["bash", "-c", '("$@" <&0 &)', "-", str(self.home / "bin" / "claude"), str(SCRIPT)], input=json.dumps(payload), capture_output=True, text=True,
                              env={**self.env, **env}, timeout=20)
        self.assertEqual(done.returncode, 0)
        self.assertEqual(done.stderr, "")
        return json.loads(done.stdout) if done.stdout.strip() else None

    def asks(self):
        return [json.loads(line) for line in self.calls.read_text().splitlines()] if self.calls.exists() else []

    def test_answers_carry_labels_and_typed_text_in_the_hook_decision(self):
        payload = call([THEME, TOOLS])
        decision = self.run_hook(payload, [
            {"result": "answered", "id": "send", "selected": ["1"]},
            {"result": "answered", "id": "send", "selected": ["0", "2"], "text": "ripgrep"},
        ])
        out = decision["hookSpecificOutput"]
        self.assertEqual(out["permissionDecision"], "allow")
        self.assertEqual(out["updatedInput"]["questions"], payload["tool_input"]["questions"])
        self.assertEqual(out["updatedInput"]["answers"], {"Which theme?": "Dark", "Which tools?": "git, fzf, ripgrep"})
        first, second = self.asks()
        self.assertEqual(first[first.index("--target") + 1], "S1")
        self.assertEqual(first[first.index("--pane-id") + 1], "P1")
        self.assertNotIn("--multiple", first)
        self.assertIn("--multiple", second)
        self.assertEqual((self.home / "status").read_text().split(), ["blocked", "active"])

    def test_empty_checkbox_send_is_asked_again_then_handed_back(self):
        empty = {"result": "answered", "id": "send", "selected": []}
        self.assertIsNone(self.run_hook(call([TOOLS]), [empty, empty]))
        self.assertEqual(len(self.asks()), 2)

    def test_anything_but_send_leaves_the_question_to_claude(self):
        for reply in ({"result": "escaped"}, {"result": "answered", "id": "cancel"}, {"result": "cancelled"}):
            with self.subTest(reply=reply):
                self.assertIsNone(self.run_hook(call([THEME]), [reply]))
                self.calls.unlink(missing_ok=True)

    def test_callers_nobody_watches_open_no_dialog(self):
        send = {"result": "answered", "id": "send", "selected": ["0"]}
        self.assertIsNone(self.run_hook(call([THEME], agent_id="sub-1"), [send]))
        self.assertIsNone(self.run_hook(call([THEME]), [send], CLAUDE_CODE_ENTRYPOINT="sdk-cli"))
        self.assertEqual(self.asks(), [])

    def test_dialog_closes_once_a_paired_phone_holds_the_question(self):
        (self.home / ".ssh").mkdir()
        (self.home / ".ssh" / "authorized_keys").write_text("ssh-ed25519 AAAA agterm-phone:iphone\n")
        send = {"result": "answered", "id": "send", "selected": ["0"]}
        pending = {"result": "pending"}
        self.assertEqual(self.run_hook(call([THEME]), [pending, send])["hookSpecificOutput"]["updatedInput"]["answers"],
                         {"Which theme?": "Light"})
        self.calls.unlink()
        self.assertIsNone(self.run_hook(call([THEME]), [pending] * 10, HELD="1"))
        self.assertIn("--no-block", self.asks()[0])
        self.assertEqual((self.home / "cancelled").read_text().split(), ["A1"])

if __name__ == "__main__":
    unittest.main()
