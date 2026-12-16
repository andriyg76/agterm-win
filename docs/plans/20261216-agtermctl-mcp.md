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

## Tools (first cut)

| tool | control requests | mode |
|------|------------------|------|
| `list_sessions` | `tree` | read |
| `read_pane` | `session.screen` / scrollback | read |
| `session_status` | `session.status` | read |
| `wait_status` | `session.wait` | read |
| `notify` | `session.notify` | read |
| `type_into_pane` | `session.type` | write |
| `run_command` | `session.type` + wait for exit status | write |

Exact request names to be checked against `ControlRequest` before coding.

## Safety

- Read tools only by default; `--allow-write` exposes the write tools.
- With write enabled, each write call asks the user through `agtermctl ask` unless `--no-confirm`.
- Every call is logged (tool, pane, verdict) to `<state dir>/mcp.log`.

## Steps

1. [ ] Protocol core: message types, stdio loop, `initialize` / `tools/list` / `ping`; unit tests on canned
   lines in `agtermctlKitTests`.
2. [ ] Read tools over `SocketClient`; tests with the existing fake-socket helpers.
3. [ ] Write tools behind `--allow-write`, confirmation through ask, log.
4. [ ] Manual check: `claude mcp add agterm -- agtermctl mcp` on Linux and on the win11 VM.
5. [ ] Docs: agtermctl reference, a cookbook recipe.
6. [ ] Stage 2 research (separate plan): ODR registration from the MSIX, agent-workspace account vs the
   user's control pipe ACL.
