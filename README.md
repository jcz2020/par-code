# par-code: an open-source AI coding agent for the terminal

**An open-source AI coding agent that lives in your terminal.**
Full-screen TUI · persistent project memory · plan and goal modes · MCP · OCaml

[![Release](https://img.shields.io/github/v/release/jcz2020/par-code?display_name=tag&sort=semver)](https://github.com/jcz2020/par-code/releases)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)
[![CI](https://github.com/jcz2020/par-code/actions/workflows/ci.yml/badge.svg)](https://github.com/jcz2020/par-code/actions/workflows/ci.yml)
[![Platforms](https://img.shields.io/badge/platforms-linux%20%7C%20macos-lightgrey)](#platform-support)

`par-code` is a terminal coding agent: you describe a change in plain language,
and it reads your repository, edits files, runs commands, and verifies the
result without leaving the shell. It is written in OCaml on top of the PAR
agent SDK, ships as a single self-contained binary, and keeps its working
memory in a local SQLite database instead of a hosted service.

It is built for people who already live in a terminal and want an agent that
behaves like a careful colleague: it plans before editing, asks before running
destructive commands, snapshots the workspace so changes can be undone, and
never needs a browser, an IDE plugin, or a background daemon.

---

The first application is everyday software development. The longer-term
goal is a team of agents that learns reusable ways of working from outcomes
you approve. Local models and local data remain first-class options.

## Quick start

```sh
# 1. Install (Linux x86_64/arm64, macOS arm64 — no OCaml toolchain needed)
curl -fsSL https://github.com/jcz2020/par-code/releases/latest/download/install.sh | bash

# 2. Connect a provider (picker, masked key, Enter for sensible defaults)
par connect

# 3. Start working
cd ~/your-project && par
```

Or ask a single question without the interface:

```sh
par ask "Why does the release workflow pin actions to commit SHAs?"
```

The installer verifies the published SHA-256 and refuses to install when no
checksum is available (`--allow-no-checksum` or `PAR_ALLOW_NO_CHECKSUM=1` is
the explicit override).
`par upgrade` stages the new binary and libraries, runs `par --version`, and
restores the old set if anything fails. On a platform without a prebuilt
binary it downloads the release source archive, verifies its published
SHA-256, and builds from source.

Continue where you left off — the most recent conversation, or one by id or
unique prefix:

```sh
par -c
par -c 3f2a91c4
```

## Why use it

- **It is a terminal application, not a chat wrapper.** Transcript, status bar,
  streaming markdown, scrollback, mouse wheel, bracketed paste, in-frame
  approval prompts, and resize handling are all part of one full-screen UI.
- **It remembers your project.** Conventions, gotchas, and decisions are stored
  per repository and recalled in later sessions — no re-explaining the layout
  every morning. Inspect and manage them from inside the TUI with `/memory`.
- **It follows your project's rules.** `AGENTS.md` and `CLAUDE.md` in the
  project root (and in `~/.par/`) are loaded into every turn; project-level
  instructions come last so they win on conflict, and `/health` shows what was
  loaded.
- **It asks before it breaks things.** A permission ruleset decides which
  commands run, and whole-workspace snapshots make `/undo` possible.
- **Long sessions keep the thread.** Checkpoints summarize hours of work, and a
  crammed context window is compacted rather than silently truncated.
- **You can watch it work.** Every tool call, diff, and command result is
  rendered in the transcript as it happens, not after the fact.

## Features

### A real terminal interface

`par` opens a full-screen frame: the transcript scrolls, the status bar shows
`model · mode · tokens · context fill · git branch`, and the input line supports
multi-line editing, word-wise motion (`Ctrl/Alt+←/→`, `Alt+Backspace`),
command completion, and history that survives restarts (`~/.par/history`).

Each answer closes with a dim footer (`model · seconds · tokens`) so turns stay
readable, and a running turn shows `thinking · …` while the model reasons. Tool
calls fold into one block with a per-type summary (`… 5 more tool lines ·
5 reads, 3 commands`); `Ctrl-O` or a tap on the block reveals the result
under each row, and `/verbosity` switches between `minimal`, `normal`, and
`high` density. A large paste becomes `[paste #1 · 42 lines]` and is expanded
when the message is sent; `/model` and `/sessions` lists filter as you type, and
a copy confirmation appears briefly at the right of the title line.

Approvals for shell commands and plan submissions appear as in-frame modals, so
the interface never jumps to a second screen. `Ctrl+C` clears the line; pressed
twice it exits. When stdin is not a terminal (`echo "…" | par`), the same binary
answers once and prints plain text.

### Code editing that verifies itself

The agent reads, writes, edits, and patch-applies files, searches with
grep/find, and runs commands through a type-safe bash tool (argv, no shell
injection). It is instructed to check its work with your project's own build and
test commands before claiming success.

### Project memory (local, searchable)

Memory lives in SQLite under `~/.par/par.db` with FTS5 full-text search and
optional vector search, scoped per project (keyed on the git root). A compact
index is injected into the system prompt each turn; the agent can call
`recall_memory` / `remember_memory` itself. Periodic checkpoints extract
salient facts during long sessions, and you can ask it to remember something
explicitly at any time. Project memory is enabled by default for every
configured provider endpoint, including remote providers. Check it with
`/memory consent`, turn it off for the current provider + endpoint with
`/memory consent off`, and turn it back on with `/memory consent on`; the
CLI equivalent is `par memory consent [on|off]`. Independent embedding
consent has the matching `/memory consent embedding [on|off]` and
`par memory consent embedding [on|off]` forms.

Semantic (vector) search needs no embedding configuration when a local
OpenAI-compatible or Ollama endpoint is running. At startup par probes the
configured embedding base, the active loopback provider, `OLLAMA_HOST`, and
common local endpoints (Ollama, LM Studio, llama.cpp, vLLM), confirms a source
with a small `/embeddings` request, and uses the returned model and dimension
automatically; set `PAR_EMBEDDING_AUTO_DETECT=off` to disable probing. An
explicit `embedding_model` still takes precedence, and `embedding_dimension`
may be left unset: the dimension is inferred from the first real vector.
It is optional: keyless
local endpoints start and run without an API key, and if no embedding source
is available search falls back to keyword FTS instead of blocking startup.
Each vector rebuild processes all stored memories. Startup rebuilds a missing
or outdated index automatically for up to 128 memories. Larger stores stay
pending even if just one vector is missing. Keyword search remains available
while a rebuild is pending or after a failure. Check `/health` for the gap.
Run `par memory reindex` to refresh both indexes in the configured database.
This also refreshes a complete vector index after you change endpoints while
keeping the model and dimension. A failed rebuild exits with a nonzero status.
Without an embedding source, you can still rebuild conversation history.
Independent remote embedding endpoints use their own consent, separate from
chat-provider consent: `/memory consent embedding [on|off]` controls whether
memory text may be sent to that endpoint, and takes effect after restart.
The consent is per endpoint: a probe for a remote embedding endpoint that has
not been approved is skipped entirely, and `/distill` refuses to store
distilled memory while the embedding endpoint is unapproved.
Loopback embedding models always process memory locally. Configured embedding
credentials (`embedding_api_key`, `embedding_headers`) are sent only to an
explicitly configured embedding base — never to an auto-discovered candidate.
Changes to the
embedding model or dimension use PAR's transactional re-embedding path and
roll back as a unit if the new endpoint fails.
`/health` shows the embedding source and vector-index state. The sqlite-vec
extension is built and installed beside par; a source build needs a C compiler
(already required by the installer). On macOS the current opam `sqlite3`
bindings compile with loadable extensions disabled, so the shipped `vec0.dylib`
cannot be loaded yet and memory search falls back to keyword/FTS there. If a
query returns no FTS match (notably Chinese substrings such as `缩进` against
`项目使用两空格缩进`), a parameterized
substring fallback searches summaries and content within the project scope.

You stay in control from the shell or from the TUI. The TUI commands are
`/memory` (list), `/memory search <query>`, `/memory show <id>`, `/memory
forget <id>` (asks for confirmation), `/memory export [path]` (default
`MEMORY.md`), and `/memory help`.

```sh
par memory list
par memory search "authentication"
par memory search-history "why did we switch to sqlite"
par memory export -o MEMORY.md     # readable, commit-friendly snapshot
par memory prune --older-than 90 --dry-run
```

Memory kinds: `preference`, `convention`, `insight`, `gotcha`, `task_map`.

### Interrupted replies

In Build, Plan, `/resume` and `par ask`, a stream that breaks before the
current request produces any output can be retried up to twice. The waits
are 2 and 4 seconds. Press Esc in the terminal to cancel while waiting.
Completed tool results stay in the request, so a retry does not rerun those
tools. Retries use the existing iteration budget and may incur provider
charges. `par ask` sends retry notices to standard error.

Once the model sends text, reasoning or tool arguments, an interrupted
reply is marked incomplete. Review the tool results before continuing.
An incomplete tool call is discarded. Plan skips automatic synthesis after
a stream failure, and an autonomous goal pauses until `/goal resume`.

### Long-session continuity

A checkpoint writer runs in the background and records decisions, files
touched, and open threads. When the conversation approaches
`context_budget_tokens`, older turns are replaced by a full checkpoint brief
(task, decisions, files, interfaces, open threads) instead of being cut off
mid-sentence; before the first checkpoint exists, the fallback summary keeps
the original request and the latest user messages. The estimate behind the
status-bar `ctx` percentage and compaction includes the system prompt and tool
schemas and counts non-ASCII/CJK text conservatively. `/checkpoints` lists
checkpoints and `/checkpoint` forces one.

Open the most recent conversation with `par -c`, choose a saved one with
`par --continue ID`, or switch with `/sessions`. The History line identifies
the conversation and counts omitted tool and system content. The transcript
opens at the latest exchange, with code indentation and image placeholders.
Use PgUp to see earlier messages, Ctrl-Home to jump to the beginning, and
Ctrl-End to return to the latest reply. The runtime loads the full conversation
and the terminal formats older pages on demand. Reading history leaves the
saved conversation unchanged and runs no model or tools.

The Recovery strip identifies pending work separately. `/resume list` shows
run IDs, sessions, ages and available actions. A unique run ID prefix works
wherever a run ID is accepted. With multiple interrupted runs, omit the ID
to choose from a list.

- `/resume [ID]` continues the task in its original workspace and session.
  Cancelling returns to the previous session and keeps the checkpoint for retry.
  Queued input stays in input history. Press ↑ to review it before resending.
- `/resume restore [ID]` opens the saved conversation and ends that task
  without invoking the model or tools.
- `/resume hide` hides the strip until you use `/resume list` or restart.
- `/resume discard` asks before removing **all pending runs in this workspace**,
  including their recovery checkpoints, approvals and leases. Saved history
  and files on disk stay in place.

With an empty prompt, Alt+R continues, Alt+O restores, Alt+D opens discard
confirmation, and Alt+H or Esc hides the strip.

If a conversation write fails, the current turn stays in memory. Automatic
checkpoints, goal verification and queued turns wait until the save succeeds.
File changes already on disk remain in place. If SQLite reports `FULL`, free
space on the disk holding the session database before retrying. Export also
needs writable space in the temporary directory. Press `r` to retry the save,
`v` to inspect changes since the undo snapshot, or `e` to export the current
transcript to a private temporary Markdown file. Exporting keeps execution
paused. Press `c` to stop automation, including plan completion, and clear
queued prompts and commands. Press `q` and confirm to exit with unsaved messages. A deleted session cannot be recreated
by retrying. In scripts, `par ask` keeps the answer on standard output, reports
the failed save on standard error and exits with a nonzero status.

If a turn finishes but checkpoint cleanup fails, par keeps the final answer
and reports a warning. If saving is paused, free space and press `r` in that
same session. The save also lets the runtime retire the completed task.
Running the task again could repeat changes already made on disk.

### Plan mode

`/plan` switches to a read-only planner: it can read files, search, and inspect
git state, but cannot write. The result is a saved plan file you can review;
`/build` returns to full tool access. Plans are managed with
`par plan list|show|prune`.

### Goal mode

`/goal <description>` (or `par --goal`) starts an autonomous chain: after each
turn a separate judge model decides whether the goal is actually met. Doom-loop
detection, progress checks, and an error-streak guard stop runs that are going
nowhere, and `Ctrl+C` pauses mid-invoke without losing the conversation.

### Best-of-N reasoning

`/max 3` answers the same request along several strategy angles with read-only
candidates, then a selector picks one and routes it to a single-writer
execution. `/max off` returns to the normal single-pass loop.

### Delegation and workflows

A `delegate` tool spawns an `explore` (read-only) or `general` subagent for
work that can run in parallel. File-defined workflows live in
`.par/flows/<id>.json` and run with `/flow run <id> <spec…>`; a built-in
seven-stage `compose-seven` flow (plan → execute → review → tdd → debug →
verify → merge) is included.

Minimal project flow at `.par/flows/review-one.json`:

<!-- workflow-example:start -->
```json
{
  "id": "review-one",
  "name": "One-step review",
  "version": 1,
  "steps": [
    "Sequential",
    [[
      "Agent_call",
      {
        "agent_id": "explore",
        "prompt_template": "Review this request and list concrete findings: {{spec}}",
        "response_schema": null
      }
    ]]
  ],
  "variables": [["spec", "Review src/"]],
  "failure_policy": ["Continue_on_failure"],
  "parallel_limit": 1,
  "timeout": 120
}
```
<!-- workflow-example:end -->

Run it with `/flow run review-one src/`. If the file is invalid, the error
names the JSON field; `/flow` links back to this section.

`/flow run` returns a run id right away and the run continues in the
background, so the prompt stays usable. `/flow status [run-id]` shows the
current state, `/flow cancel <run-id>` stops a run, and `/flow resume
<run-id>` recovers a run whose process crashed. A workflow that stops on a
`Human_approval` step waits for `/flow approve <run-id> [approver]`; the
approver defaults to `user` and must be one of the step's allowed roles —
otherwise par-code prints the allowed roles and the usage line and leaves the
run suspended. For a role with spaces, type the full name as in
`/flow approve <run-id> release manager`. Internal spaces must match exactly.

### Coding teams (unreleased preview)

In Build mode, use a trusted local project with protection snapshots enabled.
Start with a single writer. A model can also suggest a team. Review the roles,
models, tools and token budget before starting. Press `e` to edit the goal,
`t` to select a saved template, `p` to change parallelism, `y` to start or
`n` to decline. The Lead creates the detailed task list after confirmation.

```text
/team Fix the parser and add a regression test
/agents
/agents review1
/cost
```

Up to four investigations can run together. A Developer implements the
change. An independent Reviewer may request one round of rework. Final
verification requires a successful build or test command. Inspect the
recorded checks with `/agents verify`. A blocked run keeps its evidence.
`/cost` separates the main session from the selected team run. Each role's
total includes its retries and rework.

| Action | Command |
|---|---|
| Inspect or stop active work | `/agents`, `/agents cancel TASK`, `/agents stop` |
| Reopen a saved run in this project | `/agents runs`, then `/agents use RUN` |
| Continue a safe stage or retry the indicated task | `/agents resume`, `/agents retry TASK` |
| Inspect or change future model preferences | `/agents models`, `/agents models reviewer PROFILE/MODEL`, `/agents models reviewer main` |
| Create a read-only investigator and a template | `/roles create analyst Check migration risks`, then `/teams create migration analyst` |
| Start a saved template or save a delivered team | `/team @migration GOAL`, `/teams save NAME` |

For roles and templates use `show ID`, `edit ID ...`, `copy ID NEW`,
`disable ID`, `rollback ID VERSION`, `export ID FILE.json` or
`import FILE.json`. Insert `--user` after the command name for the user
catalogue. Project templates require explicit import and confirmation.
Review project and remote skill instructions separately before starting,
including skills that share a name with a personal skill. A changed skill
or provider endpoint pauses a resumed run. Project mode asks before running
builds outside a Git repository. If you edit a file during approval, review
the updated file before retrying the change.

Model routes are fixed per run. A temporary failure before any tool use can
fall back to the main model once. Review uncertain progress manually before
issuing another task.

`/team --parallel GOAL` allows two writers in separate temporary directories.
External commands can still access other directories. Text files with and
without a final newline can be delivered together. Before integration, par
checks the staged bytes and executable bits against the reviewed files.
Conflicts, changes after review and unsupported patches stop integration.
Files left outside the worker snapshot, including ignored build output,
also block delivery. Inspect and preserve the work in the retained directories.
Inspect the retained paths in `/agents`. Use `/undo` for a protected
write-back and `/agents cleanup` to confirm deletion of delivered directories.
Cleanup rechecks the directory identity and file contents. Older runs without
byte-level evidence require manual inspection and cleanup.

**Local learning** records structured results by default. Use
`/teams learning off` to stop recording or `on` to resume. Give feedback
with `/agents accept feature` or `/agents reject feature`. After three
distinct accepted runs with the same category, workflow, model endpoints
and skill versions, inspect
`/teams learning show feature`, compare `/teams learning evaluate feature`,
or run `/teams learning trial feature GOAL` with normal permissions.
Trials can modify files. Confirm `/teams learning enable feature` to save
the team and role, or `/teams learning skill feature` to save a manual skill.
Model suggestions require a separate choice. Use `/teams learning history`,
`/teams learning export results.json` or `/teams learning clear` to manage
the data. Clearing learning leaves saved templates and PAR run history,
including task goals and outputs, intact.

### Custom skills

Repeated workflows become skills: `./.par/skills/<id>/skill.md` in a project or
`~/.par/skills/<id>/skill.md` for all projects. Only `trigger: manual` skills are
registered as `/<id>`. `/distill` turns a session into a proposed skill, shows
it for confirmation, and writes it atomically. Remote skill sources can be
pulled from URLs on startup.

### MCP servers

Connect Model Context Protocol servers over stdio or HTTP; their tools become
available to the agent, and `/mcp reload` picks up changed commands, URLs, new
servers, and removed ones without restarting the session.

Add entries to `mcp_servers` in `~/.par/config.json` (keep existing keys):

<!-- mcp-example:start -->
```json
{
  "mcp_servers": [
    {
      "type": "stdio",
      "name": "filesystem",
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-filesystem", "."],
      "env": {},
      "cwd": null,
      "startup_timeout": 15.0
    },
    {
      "type": "http",
      "name": "local-docs",
      "url": "http://127.0.0.1:3000/mcp",
      "headers": {},
      "startup_timeout": 10.0
    }
  ]
}
```
<!-- mcp-example:end -->

After editing, run `/mcp reload`. An empty `/mcp` view means no servers are
configured yet; it points back to this example rather than asking for a
process restart.

### Permissions and undo

Open `/permissions` at the prompt or while a turn is running. Use ↑/↓ and
Enter to choose a setting, or Esc to cancel. This local command takes effect
at the next permission check. Running commands continue and pending reviews
still need an answer. The status bar shows **Custom** with both settings
when Bash and edit permissions differ.

| Session setting | What par can do automatically |
| --- | --- |
| Ask | Run safe inspection commands inside the project. Ask before editing or running other commands. |
| Project | Also make routine edits, create ordinary files and run recognized builds and tests in a Git project. Confirm overwrites, file deletions, sensitive targets and unknown commands. |
| Full access | After a second confirmation, run permitted commands and edits without ordinary prompts. Commands may delete files or publish externally. |
| Restore defaults | Return to the configured `bash_approval` and `edit_approval` settings and saved approvals. |

Use Project only in repositories you trust. Even a familiar command such as
`make test` can execute arbitrary project code. Extra arguments and compound
verification scripts require review in Project. Choosing Ask or Project
temporarily ignores saved command approvals and command allow rules.
Goal verification follows the same session choice. Switching modes leaves
configuration, saved approvals and protected files unchanged. Switching
sessions or restarting clears temporary permissions.

Rules in `~/.par/permissions.json` and `./.par/permissions.json` match tool names
and command or path substrings. A matching `deny` takes priority, followed by
`ask`, then `allow`. A wildcard tool still requires the specified substring.
Full access preserves mandatory review, Plan restrictions and workspace
boundaries. `PAR_APPROVAL_STRICT=1` requires confirmation for every agent
command, including Goal verification.

At the end of a turn, `[turn]` lists workspace changes since the pre-turn
snapshot. These may include edits made by other processes. If the snapshot is
unavailable, the file scope is unknown. Recognized checks such as `make test`,
`dune runtest` and `cargo test` show each exit result in order, including failed
attempts before a successful retry. Goal verification commands appear here too.
An exit of zero describes that command alone. Inspection commands and custom
scripts that par cannot identify as checks give no verification claim.
Press Ctrl-O to expand the latest tool block or click a tool row for its output
excerpt.

Use `/snapshots` to list undo points under `.par/snapshot.git`. `/undo` previews
the latest one and `/undo 1` previews the one before it. Review which files
would be overwritten, restored or removed. Manual edits are at risk. A
`changed after turn` marker highlights differences from the latest turn's
file metadata when the snapshot matches. Press `n` or Esc to cancel, `f` to
pick one file from a multi-file preview, or `y` to confirm. You can also start
with `/undo [n] file <path>`. Changes while reviewing require a fresh preview.
If the protection snapshot fails, restoration stops before overwriting files.
A full undo can remove or replace a symbolic link itself. It never follows
a linked parent directory. Single-file undo refuses paths through links.

Use ↑/↓ to focus an edit and PgUp/PgDn to read its diff. Space toggles one
item, `A` selects all and `N` clears the selection. Press `y` to apply the
checked items. Enter, Esc and `n` reject this request. Press `s` to configure
future edits in this session. Returning from settings preserves your position
and selection. Shell permissions are independent.

Excluding even one hunk or rejecting a batch puts the affected files on the
session's mandatory review list. This includes declining a write when a
large file has no diff preview. Approving a later edit once keeps that protection. To remove it, choose **Protected files** in `/permissions` or
press `s` then `p` during review, select one path and confirm.
Protected paths survive reopening the session. Temporary grants expire on
session change. A fork starts with its own list. Commands that may write
files and external tools require confirmation while the list is active.
These checks cover agent requests. They cannot prevent other processes from
editing the workspace. In scripts and piped input, writes require
`--allow-edits` even when an automatic policy would normally allow them.

<!-- permissions-example:start -->
```json
{
  "rules": [
    {"tool": "bash", "match": "git push", "action": "deny"},
    {"tool": "bash", "match": "rm -rf", "action": "deny"},
    {"tool": "write", "match": ".env", "action": "ask"},
    {"tool": "read", "action": "allow"}
  ]
}
```
<!-- permissions-example:end -->

### Sessions

Conversations persist locally. `par session list|show|fork|delete` works from
the shell, `/sessions` picks one from inside the interface, and partial IDs are
enough to resume. `par session delete ID` asks for confirmation in a terminal
and requires `--yes` in scripts; `/session delete [ID]` confirms inside the
TUI. PAR removes the conversation, messages, search rows, events, checkpoints,
leases, and approvals atomically. par-code then removes protected paths, its cost ledger and
host checkpoints in one transaction; provider-consent records are deliberately
kept. A deleted session is marked as deleted, so the background checkpoint and
memory-extraction writers skip it instead of writing new rows for a session
that no longer exists. If host cleanup fails after the SDK deletion committed,
the command prints a full-ID retry command because the operation is idempotent.

## Install

### One line (recommended)

```sh
curl -fsSL https://github.com/jcz2020/par-code/releases/latest/download/install.sh | bash
```

Installs to `~/.par/bin/par` and offers to add it to `PATH`. Custom prefix or
pinned version:

```sh
curl -fsSL https://github.com/jcz2020/par-code/releases/latest/download/install.sh | bash -s -- --prefix /opt/par
curl -fsSL https://github.com/jcz2020/par-code/releases/latest/download/install.sh | bash -s -- --version v0.15.3
```

`par upgrade` checks for and installs newer releases; `par upgrade --check`
only reports. It prints each step (version lookup, download size and
progress, checksum, install) and does nothing when you are already on the
latest release; `--to <tag>` overrides the version, downgrades included.
Release archives ship a `checksums.txt`.

### Platform support

| Platform | Status | Notes |
|---|---|---|
| Linux x86_64 (glibc >= 2.28) | ✅ Pre-built binary | Debian 11+, Ubuntu 20.04+, RHEL/Alma 8+, Fedora |
| Linux arm64 (aarch64) | ✅ Pre-built binary | Raspberry Pi 4/5, AWS Graviton |
| macOS arm64 (Apple Silicon) | ✅ Pre-built binary | Native |
| macOS x86_64 (Intel) | ✅ Pre-built binary | Native x64 runner; `darwin-x64` zip and checksum |
| Windows x86_64 via WSL2 | ✅ Supported | Run the existing Linux build inside a WSL2 distribution; native Windows `.exe`, `C:\` workspaces and PowerShell-hosted TUI are not supported |
| Alpine / musl | ❌ Not yet | Static musl build is a stretch goal |

Binaries bundle SQLite (FTS5, vector extension) and GMP, so they run without
system SQLite or OCaml/opam installed.

### Windows via WSL2

Windows support is temporarily defined as running par-code inside WSL2, not
as a native Windows port:

1. Install or start a supported WSL2 Linux distribution.
2. Open that distribution's shell and install par-code with the normal Linux
   command:

   ```sh
   curl -fsSL https://github.com/jcz2020/par-code/releases/latest/download/install.sh | bash
   ```

3. Keep projects under the WSL2 Linux filesystem, for example
   `~/projects/<name>`, and invoke `par` from inside the distribution.

Native `par.exe`, PowerShell-hosted TUI, Windows drive-letter workspaces, and
Windows tools invoked through WSL interop are outside this support statement.
WSL2 support uses the existing Linux x86_64/arm64 artifact; there is no
separate Windows download. This scope is unchanged by the current release
work: the follow-up fixes touch memory, workflows, configuration and TUI
notices only.

### From source

```sh
opam install par --deps-only --with-test   # PAR SDK, pinned to a release tag
git clone https://github.com/jcz2020/par-code && cd par-code
dune build && dune runtest
dune exec -- par
```

## Configuration

`par connect` writes `~/.par/config.json`. Its first screen offers local
models, cloud providers, and more options. Local mode probes loopback Ollama,
LM Studio, llama.cpp, and vLLM with a short timeout and never installs a
server. Cloud mode lists providers with an existing environment API key first,
then three recommended presets; advanced mode holds the rest plus raw protocol
and endpoint setup. Before saving, par-code fetches the model list and runs a
minimal chat verification; failure keeps the form so you can retry, modify,
save explicitly as unverified, or cancel. Keys are read without echo.
`par connect list`, `par connect use <name>` and `par connect remove <name>`
manage saved profiles.

Model catalogs are cached in `~/.par/models-cache.json`. On every interactive
start par-code launches a detached background refresh for the configured
providers (this keeps the first frame fast and never rewrites `config.json`);
`/model` and the next `/connect` read that cache. Set
`PAR_NO_MODEL_REFRESH=1` in scripts/CI to skip the startup network calls.

The same flow is available inside the interface as `/connect`. Picking an
existing provider updates its key/endpoint/model; picking a new one adds a
profile and switches to it immediately (the status bar and `/model` reflect
the change without a restart). A blank key on an OpenAI-compatible endpoint
is supported for local servers (LM Studio, llama.cpp, vLLM): those profiles
route through PAR's `Custom` transport with no `Authorization` header instead
of sending an empty bearer token; Ollama keeps PAR's `ollama` placeholder key.
When a named preset uses its hosted default endpoint, `par connect` requires a
key (entered or from the preset's environment variable) and names the missing
variable; a non-default local base or the `custom` preset may stay keyless.

`par config` is now a short status + menu (connect / switch / remove /
advanced / show / quit), not a 40-question interview. `par config show` prints
the active provider with the key masked; `par config show --all` prints every
advanced field. `par config set <field> <value>` stays available for scripts, and
`par config advanced` is the only path that asks about tuning fields such as
temperature, iterations, context budgets, approvals, embeddings and judge/max
settings. It also covers the per-turn/per-runtime token quotas, the embedding
key (typed without echo) and embedding headers (a JSON object); pressing Enter
on every prompt keeps the stored configuration unchanged. If an embedding model is configured but cannot be created (for
example a missing key or an unsupported endpoint), par-code prints a warning
and continues with keyword memory search. Typical fields:

| Field | Meaning |
|---|---|
| `provider` | Active provider profile (see “Multiple providers” below) |
| `api_base`, `api_key`, `model` | Endpoint, credential, default model of the active profile |
| `max_tokens`, `top_p`, `temperature` | Generation limits (advanced) |
| `context_window_tokens` | Model context window (default 128000; advanced) |
| `context_budget_tokens` | When older turns collapse into a checkpoint (advanced) |
| `bash_approval`, `edit_approval` | `ask` / `auto_project` / `always` (advanced) |
| `tool_output_chars` | One tool result's preview cap (default 32768); the full output goes to `.par/tool-results/` |
| `tool_output_retention_days` | How long spilled tool output is kept (default 7; `0` keeps forever) |
| `max_candidates` | Default Best-of-N width |
| `verbosity` | Transcript density: `minimal` (one line per tool block), `normal`, or `high` (never fold); `/verbosity` changes it live |
| `mouse_drag` | Plain left-drag behaviour: `select` (default) selects text so a real mouse can copy; `scroll` keeps drag-to-scroll for terminals that report finger drags as mouse drags. Ctrl-X and Shift always select |
| `language` | `auto` (default), `en`, or `zh-CN`; translated host prompts include the connect picker and approval/cost/memory labels. Provider/model-specific messages and some secondary prompts remain English |
| `session_warning_tokens`, `turn_warning_tokens` | Optional warning-only thresholds; session warnings fire once at 80% and 100%, turn warnings fire once at their threshold |
| `max_tokens_per_turn`, `max_total_tokens` | Optional PAR-enforced hard limits for one model turn and the current PAR runtime process. Unset by default; `max_total_tokens` counts all foreground and background model calls and resets on restart. `par config advanced` asks for both (blank keeps, `none` clears) |
| `embedding_base_url`, `embedding_model`, `embedding_dimension`, `embedding_api_key`, `embedding_headers` | Independent OpenAI-compatible embedding endpoint; a non-loopback endpoint starts blocked until `memory_embedding_consents` explicitly allows it. `embedding_dimension` may be left unset to infer it from the first vector; `embedding_api_key` is typed without echo and masked in `config show --all`; `embedding_headers` takes a JSON object (`par config set embedding_headers '{"X-Key":"value"}'`) |
| `goal_verify_timeout_seconds` | Timeout for the Goal verification command (default 120 seconds; output capped at 32 KiB) |
| `memory_provider_consents` | Optional per-provider/endpoint override for sending project memory to a model; missing records and new endpoints default to on |
| `auto_extract`, `checkpoint_*` | Memory extraction and checkpoint cadence |
| `skill_sources` | URLs to pull remote skills from |

Project state lives next to the code: `.par/` holds permissions, snapshots,
flows, and project skills. Global state lives in `~/.par/`. User-level
`~/.par/AGENTS.md` / `CLAUDE.md` and project-level `AGENTS.md` / `CLAUDE.md`
are loaded automatically (project files last, so they take precedence; cap
32 KiB per file, 64 KiB total, symlinks and binary files skipped).

### Multiple providers

One config can hold several named provider profiles; `provider` picks the
active one. Each profile has its own wire protocol (`openai`, `anthropic`, or
`ollama`), endpoint, API key, and model list:

```json
{
  "provider": "opencode",
  "model": "deepseek-v4.1-flash",
  "providers": [
    { "name": "opencode", "api": "openai",
      "api_base": "https://opencode.ai/zen/v1", "api_key": "…",
      "models": ["deepseek-v4.1-flash", "glm-5.4"],
      "model": "deepseek-v4.1-flash" },
    { "name": "anthropic", "api": "anthropic",
      "api_base": "https://api.anthropic.com", "api_key": "…",
      "models": ["claude-sonnet-5-5"], "model": "claude-sonnet-5-5" }
  ]
}
```

- `par connect` adds profiles from presets (openai, anthropic, ollama, opencode,
  opencode-go, openrouter, deepseek, moonshot, zai, bigmodel, groq, mistral,
  xai, minimax, gemini, custom) with masked key input, Enter defaults, and a
  model list fetched from the provider; the menu also switches and removes
  profiles, and a custom endpoint can pick its wire protocol. The `custom`
  preset itself goes through the custom form instead of silently using an
  OpenAI endpoint.
- `par config advanced` edits tuning fields only and keeps existing values when
  a prompt is accepted with Enter. `par config set provider <name>` still
  switches the active profile (a preset name creates it on first use);
  `par config set models a,b,c` sets a manual fallback list; `par config set
  api anthropic` changes a custom profile's protocol. Switching to a preset
  with no built-in model fetches the provider list and asks you to choose one;
  if the endpoint cannot list models, it says so and asks for a model instead.
- In the session, `/connect` adds or updates a provider with the same masked
  flow. `/model` lists every profile as `profile/model` and switches provider
  and model in place; `/provider` switches only the profile. Both are saved to
  `config.json` and need no restart.
- A profile whose key is blank reads the preset's environment variable (for
  example `OPENROUTER_API_KEY`).
- **OpenCode**: `opencode` targets OpenCode Zen (`https://opencode.ai/zen/v1`),
  which speaks OpenAI-compatible chat; for Anthropic-message models use the
  `opencode-anthropic` preset (base `https://opencode.ai/zen`). The **Go**
  gateway (`opencode-go` / `opencode-go-anthropic`) sends the required
  `x-opencode-session` header through PAR's `Custom` provider (PAR >= 0.20.0);
  the session id is generated once per runtime and never persisted.

## Command reference

Inside the interface:

| Command | What it does |
|---|---|
| `/help`, `/help all`, `/help <command>` | Common commands by default · full catalog · one command |
| `/model` | Switch model for the session; `profile/model` switches provider only when the prefix is a configured profile |
| `/provider` | Switch the active provider profile |
| `/connect` | Add/switch a provider (picker, masked key, Enter defaults) |
| `/sessions`, `/session`, `/session delete [ID]` | Pick a saved session · show current session info · confirm and delete one |
| `/plan`, `/build` | Read-only planning mode · full tool access |
| `/goal`, `/max` | Autonomous goal with judge · Best-of-N width |
| `/checkpoints`, `/checkpoint` | List · force a session checkpoint |
| `/memory` | List, search, show, forget, export, or manage chat/embedding consent with `/memory consent [embedding] [on\|off]`; `/memory help` for forms |
| `/resume [ID]`, `/resume restore [ID]`, `/resume list`, `/resume hide`, `/resume discard` | Continue a task, restore its history, list pending runs, hide the strip or confirm workspace-wide discard |
| `/undo [n]`, `/undo [n] file <path>`, `/snapshots` | Roll the workspace or one file back · list snapshots |
| `/image <path>`, `/image clear` | Attach a PNG/JPEG/WebP to the next turn (5 MiB each, 10 MiB per turn) |
| `/skills`, `/distill` | List user skills · turn a workflow into one |
| `/flow run\|status\|cancel\|approve\|resume` | Run file-defined workflows in the background, watch or cancel a run, approve a suspended run, or recover a crashed run |
| `/mcp`, `/mcp reload` | List MCP servers and tools · reload them |
| `/cost`, `/health` | Token usage · runtime health |
| `/verbosity` | Transcript density: `minimal` / `normal` / `high` (cycles with no argument) |
| `/reset`, `/quit` | Reset conversation · exit |

From the shell: `par [--workspace DIR] [--image PATH]`, `par ask [--workspace DIR]
[--image PATH] [--allow-edits] "…"`, `par connect`, `par config …`, `par memory …`,
`par plan …`, `par session list|show|export|fork|delete …`, `par upgrade …`.
`par ask` refuses file changes by default; `--allow-edits` first creates a
pre-turn snapshot. Use `par session export ID -o notes.md` for atomic Markdown,
`par memory reindex` rebuilds the conversation search index and the memory
vector index on demand, and `par memory consent [on|off]` controls project memory for the active
chat endpoint, or `par memory consent embedding [on|off]` for an independent
embedding endpoint.

## How it works

```
bin/main.ml        Cmdliner entry point (subcommands + flags)
   │
   ▼
lib/par_code_setup  build the runtime: tools, agents, middleware, approvals
   │
   ▼
PAR SDK ReAct loop  model ⇄ tools, streaming, persistence
   │
   ▼
~/.par/par.db       conversations, checkpoints, memory (SQLite WAL, FTS5)
```

`par-code` registers its tools, subagents, and middleware on one PAR runtime
per process; every auxiliary model call (checkpointing, memory extraction,
distillation, judging, candidate selection) runs on that same runtime with
saving disabled. [`docs/DECISIONS.md`](docs/DECISIONS.md) records why each
design choice was made, and [`CHANGES.md`](CHANGES.md) lists what shipped in
each release.

## FAQ

**Is par-code free?** The client is open source under Apache-2.0. You bring your
own model endpoint, so you pay only that provider.

**Which models can I use?** Any chat-completions-compatible endpoint (a
messages-style API is supported too). The model is a config field and can be
switched mid-session with `/model`.

**Does it send my code anywhere?** Code is sent to the model endpoint you
configure, and to nothing else. Memory, sessions, checkpoints, and snapshots are
stored locally in SQLite and `.par/`.

**Does it work without a network?** No — it needs your model endpoint. Everything
around it (history, memory search, snapshots) is local.

**Can it edit files and run commands on its own?** It can, and that is why the
permission ruleset, approval modes, and workspace snapshots exist. `deny` rules
win in every mode. Select Ask in `/permissions` to review commands that can
change files. Use `/undo` to preview a snapshot before restoring it.

**How is it different from other terminal agents?** It is one process with no
daemon or plugin layer, its state is a local SQLite file you can inspect, long
sessions are compacted through explicit checkpoints, and the whole thing is
built on a small OCaml agent runtime rather than a JavaScript or Python stack.

**Does it support Chinese and other non-ASCII text?** Yes — input editing,
markdown rendering, and truncation are all UTF-8 and display-width aware.

**Why OCaml?** Startup does not wait on an interpreter or a package loader, the
binary is self-contained, and the agent loop's types are checked at compile
time.

## Roadmap

The released tool includes coding, local memory, delegation, workflows,
permissions, snapshots and recovery. The [strategy](docs/STRATEGY.md) and
[roadmap](docs/ROADMAP.md) distinguish shipped capabilities from work on
role-based teams, independent review, isolated parallel development and
learning from accepted work. Desktop, mobile and optional cloud services
are longer-term goals.

[`CHANGES.md`](CHANGES.md) is the authoritative release log;
[`docs/DECISIONS.md`](docs/DECISIONS.md) records the reasoning behind each
design change.

## 中文速览

源码预览支持在 Build 模式下输入 `/team <目标>`，确认分工后开始协作。
用 `/agents` 查看进度，`/agents stop` 停止。`/team --parallel <目标>` 仅适用于可信项目。
命令仍可能访问工作目录外的文件。详见[本轮验收与限制](docs/M7-TEAM-QA.md)。

`par-code` 是一个开源的终端 AI 编码助手：在命令行里用自然语言描述需求，它会读代码、
改文件、跑命令并自己验证结果。全屏终端界面、按项目保存的长期记忆、计划模式、目标模式、
MCP 支持，整个程序是一个自包含的二进制（macOS/Linux，无需安装 OCaml）。

```sh
curl -fsSL https://github.com/jcz2020/par-code/releases/latest/download/install.sh | bash
par connect   # 选择提供商，输入密钥（不回显），回车接受默认端点与模型
par          # 进入界面
```

## Contributing

Issues and pull requests are welcome. `make dev-deps` installs dependencies,
`dune build` and `dune runtest` are the gates CI runs, and
`bash test/integration/run.sh` runs the end-to-end harness on Linux. Each
subdirectory carries an `AGENTS.md` describing its conventions.

## License

Apache-2.0. See [LICENSE](LICENSE).
