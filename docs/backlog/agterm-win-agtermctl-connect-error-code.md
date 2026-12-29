---
worth: yes
where: agtermCore/Sources/agtermctlKit/SocketClient.swift (connect, the os(Windows) branch), UnixSocket.connected
added: 2026-12-29
---
# agterm-win: agtermctl drops the connect error code

On Windows `SocketClient.connect` turns any failed `UnixSocket.connected(path:)` into
"connect(PATH) failed — agterm may be stopped or unable to accept connections": `connected` returns nil and the
`WSAGetLastError` behind it is lost. Other platforms print `strerror(errno)` and pick the hint from it.

Seen in the 0.50.0 live check on Azure: Codex 0.179 runs commands under its Workspace sandbox, where the connect to
`%USERPROFILE%\.local\state\agterm-win\agterm-<hash>.sock` fails while agterm runs and the same command
outside the sandbox connects. The message sent Codex to "agterm is stopped" and it showed the plan in the chat
instead of opening the review. The skill now tells an agent to ask to run the command outside the sandbox (0.50.0);
agtermctl itself should say which failure it was.

Missing: `connected` keeps the error, and the message names it, with a hint for access denied (`WSAEACCES`, 10013),
which a sandbox's restricted token gives, apart from a missing socket or a refusal. The code under `codex sandbox`
was not read here: that sandbox refused even a redirect into the workspace folder, so check which code it gives first.
