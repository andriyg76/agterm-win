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
6. [ ] Stage 2 research (separate plan): ODR registration from the MSIX, agent-workspace account vs the
   user's control pipe ACL.
