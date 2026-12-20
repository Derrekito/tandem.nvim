# tandem.nvim: architecture

Neovim is the interface to a coding agent, with the code as the main surface. The agent
loop, models, sessions and logins stay in the harness: the agent program it drives.

There are two surfaces. **compose** is the box at the cursor, with the latest answer
below the code and the whole conversation in a buffer that is hidden until you open it.
**chat** is docked below the buffer.

## Layers

    surfaces/    compose, chat
       |
    core/        task, request, workspace, edit, session, backend
       |
       +-- backends/   drive a harness        (nvim -> agent)
       +-- editor/     tools an agent may use (agent -> nvim, served over MCP)

Dependency rules, enforced by `tests/architecture_spec.lua`:

1. Surfaces use `core` and shared surface parts. No surface names a harness.
2. `core` never requires a surface, and reaches a backend only through the
   contract below.
3. Only `backends/<name>` knows that harness's flags, wire format or events.
4. `editor/` does not know which harness is calling.
5. One module, one job. If a module needs "and" to describe it, split it.

## Core types

- **Task** (`core/task.lua`): one thing you asked for: a session, the workspace
  it may touch, and how it ends.
- **Workspace** (`core/workspace.lua`): what a task sees and may change. Text
  shown to the agent is a numbered version, unsaved changes included.
- **Edit** (`core/edit.lua`): line changes written against a version. Moved to
  where those lines are now, refused if you changed them, cut down to the lines
  that differ, applied as one undo step.
- **Conversation** (`core/conversation.lua`): turns, the agent that remembers them,
  and replacing that agent when the model or the text changes. compose and chat are
  two looks on it.
- **Transcript** (`core/transcript.lua`): a conversation as Markdown you can edit,
  and back. If it no longer matches what the agent remembers, the agent is
  replaced by one that is told the edited version.

## Backend contract

    tandem.open(opts)    -> session       opts: see core/backend.lua
    session:send(prompt) -> run number
    session:steer(text) / :cancel() / :answer(id, value) / :fork() / :token() / :close()
    session:models(callback)
    session:on(handler)     ready | started | text | tool | approval | notice | done | error | closed
    session.capabilities    { steer, fork, resume, tools, read_only, models }

The details are in the headers of `core/session.lua` (what callers can rely on)
and `core/backend.lua` (what a driver provides).

Lifecycle rules live in `core/session.lua`, once, so a driver only translates a
wire format: every run ends exactly once, events come in order, cancel always
ends the run, and questions nobody can answer are declined.

A surface asks for a capability and degrades without it. It never checks the
backend's name. One session does one run at a time; parallel work means parallel
sessions, so one slow request does not hold up the others.

Every backend must pass `tests/support/conformance.lua`. A fake backend passes it
too, so surfaces are tested without a model. `tests/support/live.lua` is the other half:
with the real agent, that it cannot write, run commands or use other MCP servers, also
in a project whose config tries to allow it. A harness that fails that is not offered.

| Harness | Connection | Notes |
|---|---|---|
| Pi | `pi --mode rpc` | `backends/pi.lua`. Streaming, steering, cancel, fork and extension dialogs are in its protocol |
| Grok | ACP: `grok agent stdio` | `backends/acp.lua` is the protocol, `acp/grok.lua` what is particular to Grok. Deny rules and its sandbox hold it to reading; its tool list does not |
| opencode | ACP: `opencode acp` | `acp/opencode.lua`. An agent defined by tandem that is denied everything but reading and tandem's tools; project config is off, as it could redefine that agent |
| Antigravity | ACP: `agy acp` | `acp/agy.lua`. Ignores its settings flag and runs the project's hooks, so each session gets a data folder with deny rules and works outside the project |
| Claude Code | `claude --print`, JSON lines both ways | `backends/claude.lua`. Restricted mode holds it to reading the project |

## Editor tools

`editor/` serves a workspace over MCP: HTTP on localhost, one listener per nvim,
one random token per task. Any MCP-capable harness gets the same tools, and no
extra process is needed. They are `read_buffer`, `open_file`, `edit_buffer` and
`search_project`.

A workspace can have a `drive`: functions that act on your windows, given to it by a
surface. Only then does its agent get the tools that use them: `look_around`,
`show_place`, `list_places`, `bookmark`, `close_window`, `go_back` and `propose_command`.
The chat has one (`surfaces/drive.lua`); compose does not.

`propose_command` returns at once. The chat asks you when the agent has finished
(`surfaces/command.lua`), and what came of it goes to the agent as your next message. So
no call is left waiting for you, which a harness might time out.

## Safety

- The agent never gets the raw Neovim socket; that would allow anything.
- There is no tool that runs a command. The agent can only suggest one, and the chat runs
  it after you have seen all of it and typed yes. Text that is too long to check, or has
  characters that do not show, is refused.
- Limits are enforced in code, not in prompts. An agent can read the
  project but has no shell and cannot write files. It can edit the buffer you asked
  from, and open other files of the project to edit those (`core/project.lua` says
  which). You do the saving.
- The harness's own permission gate stays on. If it cannot ask, it must block.
