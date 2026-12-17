# agtermctl mcp: an MCP server for agents (#728)

## Why

Agents that drive Windows by looking at the screen (Copilot Actions in the agent workspace) see the terminal
surface as a picture. The control API already answers what an agent needs, so a stdio MCP server over it gives
any MCP client (Claude Code, Copilot CLI, the Windows agent connector) typed tools instead.

## Shape

- `agtermctl mcp` in `agtermCore/Sources/agtermctlKit/McpCommand.swift`: JSON-RPC 2.0 over stdio, one
  newline-delimited message per line (MCP stdio transport), `initialize`, `tools/list`, `tools/call`, `ping`.
- Every tool call becomes one or more `ControlRequest`s through `SocketClient`, so socket resolution
  (`--socket`, `AGTERM_STATE_DIR`) and window targeting (`--window`) behave as in the other subcommands.
- No new dependency: the protocol subset is small enough to encode with `Codable`.
- Shared code in agtermCore, so it builds on macOS too and can go upstream.

## Tools

| tool | CLI command it parses | access |
|------|-----------------------|--------|
| `list_sessions` | `tree` | read |
| `read_pane` | `session text --lines N` | read |
| `wait_status` | `session wait` (in-process, `timeout` capped at 3600 s) | read |
| `notify` | `notify` | notify |
| `type_into_pane` | `session type` | input |
| `run_command` | `session type`, then `session text` until quiet for 1 s | input |

## Safety

- Read tools only by default; `--allow-write` exposes the write tools.
- With write enabled, each write call asks over the target session (Allow, Allow all, Deny; 120 s) unless `--no-confirm`.
- Every call is logged (tool, pane, verdict) to `<state dir>/mcp.log`.

## Steps

1. [x] Protocol core: message types, stdio loop, `initialize` / `tools/list` / `ping`; unit tests on canned
   lines in `agtermctlKitTests`.
2. [x] Read tools over `SocketClient`; tests with the existing fake-socket helpers.
3. [x] Write tools behind `--allow-write`, confirmation through ask, log.
4. [x] Manual check over stdio against the live agterm on Linux (reads; typing in an own companion with `--no-confirm`).
   [x] Windows (win11 VM): build, MCP tests, stdio handshake, a socket failure as a tool error.
   [x] The confirmation ask on the win11 console with a person answering: Allow typed, timeout and Esc typed nothing.
5. [x] Docs: skill, reference.md, commands.html, docs.html, control-api.md. No cookbook recipe: the command is the recipe.
6. [x] Stage 2 prototype: the MSIX registers `agtermctl mcp --allow-write` with Windows' on-device agent registry
   (ODR) through a uap3 appExtension `com.microsoft.windows.ai.mcpServer`, `PublicFolder="mcp"`, `Registration` →
   `mcp\manifest.json`. `msix.ps1` has the packaged agtermctl write that MCPB manifest (`--registration-manifest`,
   hidden), so `_meta["com.microsoft.windows"].static_responses` is what that build answers. makeappx accepts the
   package (win11 VM, 2026-12-17).
   [ ] End to end: the VM (26300.10251, 26H2 Pro) has no `odr.exe`; ODR needs 26220.7262+ and seems gated further.
7. [ ] `--http [--port N]`: Streamable HTTP on 127.0.0.1 (default 8765, a port in use fails), Host, Origin and bearer
   token checks, a thread per connection; a `version` tool. [x] Linux: build, gate tests, curl end to end.
   [ ] Windows build and a client (VS Code) against it on the VM.

## Stage 2: open questions

- Containment: an ODR server from an MSIX runs in a separate session under an agent account and cannot reach the
  user's apps, so the contained agtermctl cannot open the user's control socket. Choices: agterm opens a second,
  opt-in endpoint whose ACL admits the agent account (a deliberate hole in containment, needs the same
  confirmations), or the user's "Reduce protections for agent connectors" test setting. Undecided.
- Consumers: Learn lists Windows Settings and File Explorer connectors, VS / VS Code Copilot agent mode and the
  Agent Framework as ODR hosts; Copilot Actions in the agent workspace is not named.
- The Store has not seen this extension; check its review before a release carries it.
- Sources: learn.microsoft.com/windows/ai/mcp (servers/mcp-containment, servers/mcp-windows-identity,
  servers/mcp-mcpb, odr-tool), github.com/microsoft/mcp-on-windows-samples `mcp-server-csharp/msix`.
