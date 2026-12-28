---
worth: yes
where: agterm-windows/agterm-sh/cmd/agterm-askpass/ask.go
added: 2026-12-29
---
# a server window's ssh asks for a security key's touch without telling the user

When a server window's ssh logs in with a FIDO key (`sk-ed25519`, `sk-ecdsa`), OpenSSH runs its askpass with
`SSH_ASKPASS_PROMPT=none` and a message such as "Confirm user presence for key …", then ends the helper itself once the
key was touched. agterm-askpass (#588) exits at once for `none`, so the login works but nothing on screen says that the
key waits for a touch, and the window looks like it hangs until it is touched or ssh gives up.

A fix would have the helper send the message to agterm as a notice that asks nothing, which agterm shows on the
window's strip until the helper ends, and keep the helper running until ssh ends it. `SSH_ASKPASS_PROMPT=confirm`
(ControlMaster ask, `ssh-add -c` keys) could become a Yes/No card the same way; today the helper answers no, as ssh
did before it had an askpass. Found by Codex reviewing the #588 branch; not reproduced with a key.
