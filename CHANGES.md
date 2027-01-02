# CHANGES

## v0.22.0 — Recovery, edit review, and local coding teams (released 2026-12-29)

### M1

- Restore and continue interrupted work under the original project and session.
  Cancelling recovery restores the previous conversation and temporary permissions.
- Pause checkpoints, Goal verification and queued prompts when the conversation
  cannot be saved. Retry only the write, inspect changes, export the in-memory
  conversation or cancel pending work. Report accounting failures separately.
- Separate edit selection (`y`) from future permissions (`s`), keep the focused
  diff visible and remember excluded files until explicitly removed in that session.
- Enforce script write opt-in and mandatory confirmations before automatic
  approval. Avoid guessing the target of concurrent workflow approvals.

### M2

- Open `par -c`, `par --continue ID` and `/sessions` at the latest exchange.
  Page through earlier questions and answers with code and image placeholders
  without invoking the model or changing saved messages.
- Show interrupted runs separately from the open conversation. List or hide
  pending work, continue or restore by unique run ID prefix, and review the
  affected runs before discarding recovery data for the workspace.

### M3

- Show workspace changes and observed check results in turn summaries.
  Preserve failed attempts, timeouts and cancellations across retries in a turn.
- Preview overwrites, restores and removals before undo. Allow file selection
  and cancellation. Stop when the preview is stale or protection fails.
- Record an initial undo point even in an empty project.

### M4

- Switch session permissions with `/permissions` during or between turns.
  Show Bash and edit settings together and require confirmation for full access.
- Manage protected files from the same picker. Keep pending edits and
  per-file review requirements intact when changing permissions.
- Apply the current command policy to Goal verification on every check.
  Honor mandatory review ahead of allow rules and restrict project automation
  to routine edits and recognized builds and tests.

### M5

- Explain how to free space before retrying a failed conversation save when
  SQLite reports a full database. Keep the diagnostic on stderr in scripts.
- Send background warnings and errors to stderr in CLI mode so usage warnings
  stay out of redirected answers.

### M6

- Keep queued input out of the previous session when recovery is cancelled
  or fails. Stopping automation clears pending commands and prompts and
  prevents automatic plan completion after a save retry.
- Keep declined files under review even when a diff is unavailable.
  Whole-workspace undo restores or removes leaf links without following them.
- Limit startup vector rebuilds to stores of at most 128 memories, including
  model and dimension changes. Explicit reindex refreshes complete indexes,
  reports failures through its exit status and uses the configured database
  for conversation history and memory operations.
- Accept multi-word approval roles with exact spacing. Validate original
  embedding header names before trimming in both configuration interfaces.

### PAR SDK 0.23.1-beta.20261226

- Review adjacent file patches independently, including partial selections
  across file boundaries. The SDK checks hunk lengths before review.
- Keep completed answers when checkpoint cleanup reports an error, including
  during recovery. Retrying the save uses the same runtime and never replays
  the task. A script receives cleanup warnings on standard error and keeps
  the answer on standard output.

### Local coding team preview

- Process consecutive terminal submissions one at a time. Keep extended
  help sections visible and preserve spacing in text output.
- Install the vector extension alongside the executable on both recognized
  macOS system identifiers. Finalize usage queries once on every exit path.
- Associate delegated results with task IDs, including identical prompts
  with different outcomes. Run confirmed coding teams with `/team`, inspect
  and cancel work with `/agents` and view recorded team usage with `/cost`.
- Add role model preferences, constrained command execution, sequential
  approvals, independent versioned reviews and a single rework cycle.
  Require a successful integration command and refuse uncertain replays.
- Preview `/team --parallel` in trusted projects. Preserve work in separate
  directories when paths conflict or the staged bytes differ from review.
  Some trailing-newline changes await PAR #76.
- Add versioned `/roles` and `/teams` catalogues, opt-out local feedback,
  evaluated drafts after three accepted runs, optional manual skills and
  explicit template activation. See [acceptance notes](docs/M7-TEAM-QA.md).

### PAR SDK 0.23.2-beta.20261227

- Resolve the PAR #76 limitation above. Parallel delivery now supports a
  mix of text files with and without a final newline. Missing staged files,
  byte mismatches and executable bit changes still block integration.
- Preserve final newline markers when approving part of a patch or file
  overwrite. A rejected change to the ending leaves the original bytes
  intact. See [verification results](docs/PAR-0.23.2-QA.md).

### Coding team review

- Retain completed task evidence when a workspace changes. A blocked
  review takes precedence over a retryable failure in a sibling task.
- Stop integration when a worker file falls outside the snapshot. Recheck
  directory identity and raw bytes before removing delivered workspaces.
- Revalidate edit targets after approval, respect Project mode outside Git,
  and distinguish provider paths with different case on resume.
- Require confirmation for project and remote role skills. Keep cleared
  learning records cleared across concurrent sessions. Separate workflow
  evidence by model routes and skill versions.
- Recognize extra spaces in live team controls and distinguish session
  costs from the selected team's usage. See [review results](docs/TEAM-REVIEW-QA.md).

## v0.21.0 — PAR 0.22/0.23 adoption and follow-up hardening (released 2026-12-22)

### Follow-up hardening: memory, workflows, config, and TUI notices

- **Existing memories get vectors**: opening a memory store whose rows predate
  the vector index backfills the missing embeddings through the SDK's
  transactional rebuild path. If the rebuild fails, par-code keeps running on
  keyword/FTS search instead of exiting, and the reason is visible in
  `/health`.
- **Embedding dimension is optional and auto-inferred**: `embedding_dimension`
  may be left unset (`auto`); the dimension comes from the first real
  `/embeddings` response. Explicit dimensions still win, and a dimension change
  rebuilds the index transactionally.
- **Embedding consent is endpoint-specific**: a remote embedding endpoint only
  receives project memory after an explicit
  `/memory consent embedding on` for that endpoint. Discovery probes skip
  endpoints without consent, and `/distill` refuses to write distilled memory
  when the embedding endpoint is not approved. Loopback endpoints stay
  local-allowed. Configured embedding credentials and headers are only sent to
  an explicitly configured embedding base — never to an auto-discovered
  candidate.
- **Config secrets stay masked**: `par config set embedding_api_key` masks the
  value in its own output and in `par config show --all`, and
  `embedding_headers` accepts a JSON object (or `none` to clear).
  `par config advanced` now covers the `max_tokens_per_turn` /
  `max_total_tokens` quotas, the embedding key (typed without echo), and
  embedding headers; pressing Enter on every prompt leaves the stored
  configuration byte-identical.
- **Async workflow runs and approvals**: `/flow run <id>` returns a run id
  immediately instead of blocking the REPL. `/flow status [run-id]`,
  `/flow cancel <run-id>` and `/flow resume <run-id>` (crash recovery only)
  drive the run; a workflow suspended on a `Human_approval` step can be
  approved with `/flow approve <run-id> [approver]`, which checks the
  checkpoint's allowed roles first (the default approver is `user`). An
  approver outside the allowed roles is rejected with the allowed roles and
  the usage line, and the run stays suspended.
- **Deleted sessions stay deleted**: `/session delete` and
  `par session delete` mark the session as deleted, and the background
  checkpoint/extraction writers skip deleted sessions instead of recreating
  their rows.
- **One painter, queued notices**: background checkpoint, memory extraction and
  workflow events are queued and flushed by the TUI's existing draw boundary,
  so a notice appears exactly once in the transcript instead of racing the
  turn's renderer. Without a TUI (CLI and `par ask`) the same notices still
  print to stdout.
- **Streamed truncation is visible**: a response that ends with
  `finish_reason=max_tokens` or `content_filter` now reports the truncation
  after the partial text instead of silently looking complete.
- **Shell and tool-call polish**: cancelling a `!command` stops the child
  gracefully (SIGTERM grace period, then termination), a missing command is
  reported with a readable error instead of an exception, and a doom-loop
  warning waits for the parallel tool rows it refers to before it is printed.
- **Verification timeouts stay immediate**: the graceful cancel window belongs
  to the interactive `!command` path. A Goal verification that hits its hard
  timeout takes the whole process group down at once, so a command that left
  background children behind cannot keep running after the timeout.
- **Address policy follows the registry in both directions**: besides blocking
  the non-globally-reachable IPv6 ranges, the allocations the registry marks as
  globally reachable inside `2001::/23` (the anycast service addresses, AMT,
  AS112-v6, ORCHIDv2 and the drone remote-id prefix) stay reachable — the same
  rule the IPv4 side already applies to its globally reachable special ranges.
- **Embedding headers cannot inject request headers**: a header value with
  CR/LF is refused when it is set (`par config set embedding_headers`, the
  advanced wizard) and dropped when it is read back from a hand-edited config
  file, so no extra header can be smuggled into an embedding request. Other
  header values are unchanged.
- **Approval roles follow the SDK**: a workflow checkpoint without a
  role list is not restricted, so `/flow approve` accepts the default approver
  there, exactly like the runtime does. A checkpoint with an explicitly empty
  role list still rejects every approver.
- **Configured embedding sources say so**: `/health` now reports an
  embedding endpoint that you configured yourself as `configured` instead of
  `auto-detected`; genuinely auto-detected local endpoints are unchanged.
- **The vector backfill no longer stalls the first turn**: rebuilding vectors
  for memories that predate the vector index now says what it is doing
  (`[memory] backfilling N memories…`), and a start only rebuilds a small gap
  on its own. A bigger gap stays pending — keyword search keeps working, `/health`
  shows how many memories still need a vector, and `par memory reindex` finishes
  the job on demand. The TUI transcript repeats the outcome (`backfilled N
  memories in Xs`, or the pending count with the command), so a pause at
  startup is explained instead of looking like a freeze.
- **A session deleted elsewhere stays deleted**: the tombstone of a deleted
  session is written to the host database as well, so a `par session delete`
  run in another terminal is seen by the background checkpoint and memory
  extraction writers of a running session.
- **The advanced wizard asks the quota questions in order**: the per-turn
  quota is asked before the runtime total (the two used to be swapped by
  OCaml's right-to-left tuple evaluation), so the prompt order matches the
  documentation.
- **Address policy matches the IANA registries**: `fetch_url` rejects
  non-global IPv6 special-purpose prefixes (loopback, link-local, unique-local,
  documentation, and the other reserved ranges) in addition to the existing
  IPv4 rules, so a fetch cannot be steered into a private range.
- **Integration failures stay visible**: the integration harness keeps the
  failing case's output instead of swallowing it, so a red run says why.
- **Backfilled release note**: the unreleased work that aligned the TUI
  ordering barrier (a reasoning block or tool row is committed in the order it
  actually happened) and made project memory default to on for every configured
  endpoint, with explicit per-endpoint `/memory consent [on|off]` and
  `/memory consent embedding [on|off]` switches, is recorded here as well.

### WSL-only Windows support

- **Windows scope**: temporary Windows support now means running the existing
  Linux build inside WSL2. README documents installation and requires projects
  to live in the WSL2 filesystem. This does not add a native Windows artifact
  or a PowerShell installer.
- **Explicit exclusions**: native `par.exe`, PowerShell-hosted TUI, `C:\`
  workspaces, Windows clipboard integration, and Windows tools launched
  through WSL interop are not covered. Native Windows remains deferred rather
  than being disabled by the unavailable `notty-community` package.
- **No runtime shim needed**: par-code runs as a Linux process inside WSL2, so
  its existing Linux terminal, snapshots, paths, upgrade path and
  `Par.Process_transport` behavior remain the supported implementation.

### PAR 0.23 portable process transport

- **PAR 0.23 baseline**: pin moves to `v0.23.0-beta.20261219`, which publishes
  `Par.Process_transport` with portable anonymous pipes, argv spawning,
  cancellation ownership, timeout handling, and POSIX process-group/Windows
  process-tree cleanup.
- **Portable shell and Goal processes**: `!command`, streaming shell output,
  and Goal verification now use `Par.Process_transport` directly. The host's
  self-reexec `setsid` shim, `/proc/self/exe` executable discovery, private
  `Eio_unix.pipe` wiring, and direct `kill(-pid)` cleanup are removed.
  Cancellation and timeout now delegate process-tree cleanup to PAR.
- **Native Windows gate remains honest**: native `notty-community` support is
  still unavailable and the screen/composer code depends on its Unix backend.
  The separate WSL-only strategy is recorded above; no native artifact or
  native-Windows claim is added.

### PAR 0.22 capability adoption

- **PAR 0.22 baseline**: OCaml pin moves to `v0.22.0-beta.20261218`, adding
  independent embeddings, atomic session deletion, enforced resource quotas,
  symlink-safe workspace admission, DNS-pinned HTTP with bounded streaming,
  `.gitignore`-aware builtins, and stricter streaming completion. Linux
  release builds use digest-pinned `manylinux_2_28` images so Eio 1.7/liburing
  build with modern headers while retaining the glibc 2.28 baseline.
- **Hard token limits**: `max_tokens_per_turn` and `max_total_tokens` are
  optional and unset by default. PAR enforces them across primary, background,
  judge, workflow, delegate, and selection calls; `/cost` shows runtime usage,
  remaining budget, and the last rejection. Runtime-wide limits reset when the
  process restarts; the existing session/turn warning ledger remains separate.
- **Session deletion**: `par session delete ID [--yes]` and
  `/session delete [ID]` remove PAR-owned session data atomically, then remove
  host checkpoints and cost rows in one transaction. Deleting the current
  session starts a fresh one. Endpoint/provider consent is retained, and a
  host-cleanup failure prints an idempotent full-ID retry command.
- **Independent embedding provider**: explicit endpoint, model, dimension,
  key, and static headers are supported independently of the chat provider.
  PAR owns model/dimension metadata and transactional re-embedding; the old
  host metadata table is dropped after migration. Remote embedding endpoints
  require separate project-memory consent, while loopback endpoints stay
  local-allowed.
- **Host security adoption**: `fetch_url` passes PAR the exact validated socket
  address on the initial request and every redirect, and supplies explicit
  line, chunk, and body limits before allocation. Workspace regressions cover
  relative, missing-leaf, and absolute symlink escapes. Windows remains
  explicitly unsupported until the public host process transport tracked in
  [jcz2020/par#71](https://github.com/jcz2020/par/issues/71) and a
  Windows-capable terminal backend are available; no artifact or v1.0 claim
  is added.

## v0.20.5 — Ordinary-user usability and safety hardening (released 2026-12-17)

- **Workspace and approval boundaries**: interactive startup refuses `/`, `$HOME`,
  home ancestors, and sensitive system/credential directories as workspace roots;
  `--workspace` and `--allow-edits` are explicit where needed. Non-interactive
  `par ask`/pipes block file-editing tools and write-capable bash without
  `--allow-edits` (snapshots are created first when allowed), while read-only
  commands still use the normal approval prompt instead of a misleading
  "file changes disabled" refusal. Bash approval now inspects bare existing
  filenames and symlinks, `find -fprint/-fprintf/-fls`, and git write
  subcommands; `par connect`/TUI use the Runtime workspace.
- **Local-first, verified provider connection**: `par connect` and TUI
  `/connect` offer local, cloud, and advanced paths; local loopback services are
  probed with short timeouts, environment-key providers sort first, model lists
  come from the provider before fallback seeds, and connection verification
  supports retry, in-place form editing with retained values, explicit
  unverified save, or cancel. Existing profiles keep their selected model, new
  profiles default to the fetched list, corrupt `config.json` is never
  overwritten, and memory consent uses exact URI loopback matching.
- **Session accounting and switching**: every LLM request/response is ledgered
  into `par_code_session_cost`; session and turn token warnings fire at 80%/100%
  as warnings only. `/sessions` switches the Runtime session id and restores the
  selected session, `/reset` mints a fresh id, and both clear session-local
  cost/warning state so `/cost` reports the selected session rather than stale
  totals. Session titles, list entries, and exports share checkpoint-aware
  title normalization.
- **Bounded Goal verification**: project-level `a` approval persists the exact
  verify command; denied, unavailable, or non-zero-exit verification blocks
  goal completion (including doom-force-judge paths). Verification timeout and
  cancellation signal the child process group so pipeline descendants do not
  survive, and captured output is capped at 32 KiB with a visible truncation
  marker even when only one stream overflows. `/goal pause` has localized text
  and the stray bracket in the goal notice is gone.
- **Images, guarded URLs, edit review, and undo**: `--image`/`/image` accept
  PNG/JPEG/WebP with per-image/per-turn caps, keep placeholders in history,
  canonicalize protected prefixes, and only announce queued images that fit;
  `fetch_url` moves DNS into an Eio timeout, blocks private/local IPv6 ranges,
  confirms scheme/host/port, caps responses at 512 KiB, and limits redirects.
  Edit review validates partial selections, reports real apply errors, labels
  include paths, and previews trailing-newline-only writes. Single-file
  `file` undo restores permissions and symlinks, rejects unsafe path traversal
  and `ENOTDIR`, records mode metadata cooperatively, and replaces symlinks
  atomically.
- **Platform, scripts, and docs**: host prompts gain Chinese/English coverage
  with empty `LC_ALL` fallback; export temp files use unique safe creation;
  Intel macOS builds produce native `darwin-x64` artifacts with architecture
  assertions and fixed `find_dylib` lookup; Intel CI/release jobs install the
  checksum-verified official opam binary directly to avoid the Homebrew Darcs
  source-build hang; installer falls back to source when an old tag lacks a
  prebuilt asset; macOS release jobs tolerate opam pin exit code 31; README
  shortcuts/settings and DECISIONS records are updated.

## v0.20.4 — Strong memory foundation (released 2026-12-17)

- **Keyless local endpoints start**: OpenAI-compatible profiles with a blank
  API key now route through PAR's `Custom` transport with no `Authorization`
  header (no empty bearer token), while Ollama keeps PAR's `ollama` placeholder
  key, so LM Studio, llama.cpp, vLLM and similar local servers work without a
  dummy key. Named presets using their hosted default endpoint now reject a
  blank key at connect/save time with a message naming the provider and its
  environment variable; non-default local bases and `custom` stay keyless.
- **Embedding is optional memory infrastructure**: a configured embedding
  failure no longer exits startup. The runtime uses a disabled embedding
  service and memory keeps working with keyword search, printing a warning
  that says semantic embeddings are disabled.
- **Project and user instructions load automatically**: `AGENTS.md` and
  `CLAUDE.md` are read from `~/.par/` first and the project root last (project
  rules win on conflict), with a 32 KiB per-file / 64 KiB total cap, UTF-8-safe
  truncation, and symlink/binary skipping. The same appendix is used by the TUI
  and single-shot paths, and `/health` lists the loaded files.
- **Compaction keeps the whole checkpoint**: older turns now collapse into the
  complete checkpoint brief (task, decisions, files, interfaces, open threads)
  instead of a single task line; before the first checkpoint, a fallback summary
  preserves the original request and latest user messages.
- **Honest context accounting**: token estimates count non-ASCII/CJK text
  conservatively (about 2 tokens per codepoint) and include the system prompt
  plus tool-schema overhead in `/cost`, the status-bar `ctx` percentage, and
  the compaction trigger.
- **TUI `/memory` management**: `/memory` lists project memories, `/memory
  search <query>` searches, `/memory show <id>` shows a memory, `/memory forget
  <id>` asks for y/n confirmation before deleting, and `/memory export [path]`
  writes markdown atomically (default `MEMORY.md`); `/memory help` lists every
  form.
- **Chinese memory recall works without embeddings**: when hybrid/FTS search
  returns nothing, a parameterized substring fallback searches summaries and
  content inside the project scope and updates usage counters. This also fixes
  extractor deduplication for Chinese summaries.
- **Deterministic memory evaluation suite**: new tests cover reopen/persistence,
  project isolation, Chinese substring recall, embedding-failure graceful
  fallback, and memory-index injection.
- **Zero-config local embeddings**: when no `embedding_model` is configured,
  startup probes the configured embedding base, active loopback provider,
  `OLLAMA_HOST`, and common local endpoints (Ollama, LM Studio, llama.cpp,
  vLLM), accepts a source only after a small `/embeddings` request returns a
  real vector, and adopts that model and dimension automatically.
  `PAR_EMBEDDING_AUTO_DETECT=off` disables probing; failures stay non-fatal
  and fall back to keyword memory search. `/health` reports the detected source
  and index state.
- **Vector index stays in sync**: memory records the embedding base URL, model,
  and dimension; changing the source clears and re-embeds vectors, switching
  dimensions rebuilds the vec0 table, and a missing sqlite-vec extension
  warns and stays keyword-only instead of breaking memory writes.
- **sqlite-vec ships with par**: the v0.1.9 loadable extension is compiled from
  the vendored source by Dune beside the executable (`vec0.so` on Linux,
  `vec0.dylib` on macOS), installed by `dune install`, included in Linux/macOS
  release archives, and copied by source installs, upgrades, and uninstall
  bookkeeping, so Linux semantic recall works without a manual extension path.
  On macOS the current opam `sqlite3` bindings compile with loadable extensions
  disabled, so the shipped `vec0.dylib` cannot be loaded yet and memory search
  falls back to keyword/FTS there.

## v0.20.3 — Actionable interrupted-run recovery (released 2026-12-14)

- Interrupted durable invokes now appear as a compact recovery strip above the
  composer instead of a transcript warning. The strip shows status, age,
  stale (>7 days), context estimate, and clickable Continue / Restore /
  Discard / Hide actions; keyboard users can use Shift+R/O/D/H and Esc while
  the composer is empty. A narrow terminal keeps `/resume` and Esc visible.
- `/resume discard` now asks for confirmation and only removes runs whose
  Runtime-owned atomic discard succeeded. Partial failures remain in the strip
  and are reported individually instead of printing a false global `dropped`.
- `/resume restore` consumes an interrupted checkpoint without running the
  model or a tool, adopts its session and conversation, and ends the original
  task. A run waiting for approval is classified separately and is not offered
  as a normal Continue/Restore.
- Continue now runs inside the normal progress lifecycle: a spinner and elapsed
  time stay visible while the checkpoint/model request is pending, resumed tool
  events render in the transcript, and successful completion updates the
  conversation, session, turn count, cost, footer, and status bar.
- Continue is cancellable without losing the recovery point: the first
  Ctrl+C/Esc stops the provider request and keeps the checkpoint for retry.
- PAR dependency moves to `v0.21.0-beta.20261214`, supplying orphan metadata,
  inspect/restore, atomic discard, and keep-on-cancel recovery.

## v0.20.2 — Configuration UX and model catalogs (released 2026-12-14)

- **`par connect` is the default setup path**: a numbered picker over the
  provider presets, a secret key prompt that does not echo or enter history,
  endpoint defaults, and a model picker fed by the provider's `/models` route.
  It writes and activates the profile in one pass; `list`, `use <name>` and
  `remove <name>` manage saved profiles. A hand-entered OpenCode Go endpoint now infers
  `x-opencode-session` just like the preset does.
- **`/connect` inside the TUI**: the same picker and masked composer, reusing
  the full-screen frame. Saving applies the provider/model in place, so the
  status bar and `/model` switch without a restart. Secrets never reach the
  transcript or prompt history.
- **`par config` is a menu, not an interview**: it shows the active provider
  and offers connect / switch / remove / advanced / show / quit. Every tuning
  field (temperature, iterations, context budgets, approvals, embeddings,
  judge/max/doom settings) moved behind `par config advanced` (or the menu's
  Advanced choice); `par config show` prints the short summary and `--all`
  keeps the full dump. `par config set <field> <value>` is unchanged for
  scripts. No-config guidance now names `par connect`.
- `par config set` with no field now prints usage instead of silently starting
  the old 40-question wizard; use `par config advanced` for that wizard.
- **Model catalogs come from the provider**: after the key and endpoint,
  `par connect` asks the provider's `/models` route and presents the returned
  list (numbered in CLI, picker in the TUI); the selected model becomes the
  profile's `model`, while `models` is refreshed from the API instead of being
  hand-filled. If listing fails, the flow says so and permits a manual
  fallback rather than saving an empty model. The list is cached in
  `~/.par/models-cache.json` (0600).
- **Startup refresh does not block the UI**: an interactive start launches a
  detached child that refreshes every configured provider's catalog; `/model`
  merges the cache with the in-process listing. `PAR_NO_MODEL_REFRESH=1`
  disables the background calls for tests/CI.
- **Profile validation is shared by CLI and TUI**: a model is required (a
  default model must be selected), while a `custom`/unknown endpoint must
  provide an explicit API base; a blank base can no longer silently fall back
  to OpenAI.
- **Advanced prompts preserve current values**: Enter no longer rounds a custom
  temperature or replaces a custom embedding endpoint/model/dimension with
  hardcoded OpenAI defaults. TUI `/connect` accepts Esc/Ctrl-C as a real
  cancel.
- Unit coverage for profile upsert/use/remove, Go session inference, short
  summaries, validation, model-cache merging and picker parsing; real pty QA
  for both CLI and TUI connect.

## v0.20.1 — Resilient upgrade downloads (released 2026-12-13)

- **`par upgrade` survives flaky links**: when the built-in download fails
  (HTTP/2 RST, TLS syscall, DNS hiccup), it retries with the system `curl`
  over HTTP/1.1 in 1 MB byte ranges, resuming at chunk granularity, and does
  the same for the `.sha256` fetch. One dropped connection no longer aborts
  the whole upgrade. `PAR_UPGRADE_FORCE_CURL=1` exercises the fallback on a
  healthy network.
- Verified on the same mobile link that aborted the 0.18.12 -> 0.20.0
  download: the ranged curl path fetched and checksum-verified the release
  asset and installed the expected version.

## v0.20.0 — Multi-provider profiles, OpenCode Go, PAR 0.20 (released 2026-12-13)

- **One config, several providers**: `~/.par/config.json` now keeps a
  `providers` list of named profiles (wire protocol, endpoint, key, models,
  default model). `provider` selects the active one; the legacy top-level
  `api_base` / `api_key` / `models` stay in sync so older builds still read the
  file. Pre-v0.20.0 configs load unchanged and gain a synthesized profile.
- **Provider presets**: the wizard and `par config set provider` know openai,
  anthropic, ollama, opencode (Zen), opencode-go, openrouter, deepseek,
  moonshot, zai, bigmodel, groq, mistral, xai, minimax, gemini and custom.
  A blank key falls back to the preset's environment variable.
- **Switch inside the session**: a host-side routing LLM service dispatches
  each request to the client of the profile named in its `model_config`, so
  `/model` can move between providers (listed as `profile/model`) and
  `/provider` can change just the profile — no restart, no lost conversation.
  All registered agents are re-registered with the new model, and the status
  bar/turn footer show `provider:model` when more than one profile exists.
- **OpenCode Go works (PAR 0.20.0)**: the PAR pin moves to
  `v0.20.0-beta.20261213`, whose `Custom` provider accepts static headers and
  `Http_headers.with_headers` binds per-invoke headers. Profiles now carry
  `headers` and `session_header`; `opencode-go` sends a generated
  `x-opencode-session` on every request. Verified against the live gateway on
  both the OpenAI-compatible and Anthropic-messages routes.
- **Reasoning summaries no longer multiply**: gateways that interleave
  `reasoning_content: ""` (or empty content deltas) with answer text used to
  open a new thinking window per delta, printing fragments like
  `✻ 用户说…` and `✻ thinking · 0s` repeatedly. Empty deltas are ignored, late
  reasoning after answer text is not rendered, and one response now yields one
  `✻ <first line> · Ns` summary.
- **Provider profiles are authoritative**: `load`/`save` only mirror the
  active profile into the legacy top-level fields; only an explicit
  `par config set`/CLI merge writes a top-level edit back into a profile. A
  hand-edited `providers[]` entry is no longer overwritten by stale top-level
  values.
- **Switching to an unconfigured preset works**: `/provider opencode` creates
  and activates the profile instead of writing `opencode/<model>` as a model
  name onto the previous profile. The router and `set_model` now read the
  current config and can see profiles added mid-session; `/provider` refuses a
  preset with no model and tells you to use `/model <profile>/<model>`.
- **No cross-profile inheritance**: a profile keeps its own model and model
  list; switching to a preset without a built-in model leaves both empty and
  the next start says `Provider 'x' has no model. Run par config set model`.
- **Ollama works without an API key**: empty Ollama profiles use a placeholder
  credential instead of failing provider/embedding creation at startup.
- **Wizard and CLI manage the full profile set**: the wizard can remove
  profiles and choose openai/anthropic/ollama for a custom endpoint;
  `par config set api anthropic` does the same from the shell.

## v0.19.1 — IME placeholder and verified source installs (released 2026-12-12)

- **Empty composer hint moves into the border**: the `Ask anything · /help for
  commands` hint is now part of the composer's top border instead of the input
  row. The input row contains only the prompt and the hardware cursor, so a
  terminal-drawn IME preedit cannot overlap the hint. Text after the cursor can
  still be temporarily covered by the terminal's IME overlay (#64); that is a
  terminal-layer limitation, not a host-side split or hide-tail workaround.
- **Source installs verify the release bytes**: `install.sh --from-source`
  prefers the release's `source.tar.gz` and verifies its published SHA-256
  before extracting. Tags that predate the source asset fall back to the tag
  clone with an explicit `source not checksum-verified` warning.
- **Source checksums are machine-checkable**: the release now writes
  `par-<tag>-source.tar.gz.sha256` in the standard `hash  filename` form, so
  `checksums.txt` has a filename for every asset and `sha256sum -c` can verify
  the complete set.

## v0.19.0 — Security, delivery, and TUI correctness (released 2026-12-12)

- **`ask` asks for the commands that matter**: the old `safe_commands` /
  `safe_prefixes` whitelist ran before any path check, so `cat ~/.ssh/id_rsa`,
  `env`, `find . -exec …` and `git diff --no-index <outside>` ran without a
  prompt. `lib/par_code_approvals.screen_command` now owns the decision:
  inspection commands pass only when every path is inside the project;
  outside, sensitive, unresolved (`$`/`~`), `find -exec/-delete`, `env`,
  shell `-c`, `xargs`, privilege and container tools always ask.
- **`a` approves one command, not a wildcard**: a positive answer saves the
  exact command; legacy `<word> *` patterns from older versions are ignored
  with a startup notice, so replaying old approvals cannot widen the gate.
  `ask` still prompts for non-inspection commands it always asked for (`make`,
  `pytest`, `git push`); `auto_project` keeps its path policy but no longer
  auto-runs shell strings or `env`. `PAR_APPROVAL_STRICT=1` forces every bash
  command to ask, as the one-command safety fallback.
- **Sensitive names are explicit**: dotenv files, private keys, certificate /
  keystore suffixes and `.ssh`/`.aws`/`.gnupg` paths ask even when they live in
  the project — including bare filenames such as `id_rsa` or `server.pem` — and
  `--flag=value` options have their value classified too.
- **Compaction keeps the archive**: the full conversation is persisted; only a
  compacted copy goes to the model, and the new tail is merged back after the
  turn — including cancelled and failed turns. The prefix check compares the
  message shape (role, tool-call and block counts), so the engine's system
  decoration cannot drop the tail. The checkpoint summary is appended to the
  archive, and the notice renders through the TUI instead of a throwaway stdout
  backend. `PAR_COMPACT_NON_DESTRUCTIVE=0` restores the old destructive
  behaviour for one release.
- **Install, upgrade and release are one transaction**: the installer extracts
  into a staging directory, keeps the old binary and bundled libraries until a
  `par --version` smoke test passes, and rolls back on any failure; the macOS
  zip's extra directory is flattened; missing checksums refuse by default
  (`--allow-no-checksum` / `PAR_ALLOW_NO_CHECKSUM=1` is the explicit override); HTTP 206 resumes are
  accepted; source upgrades download the release source archive and verify
  its published SHA-256 before extracting; relative symlinks resolve against
  the link, so `update` and `--uninstall` operate on the real install.
- **Release cannot publish an unverified tree**: a `verify` job checks that the
  tag/input equals `dune-project`, requires dispatch from `refs/heads/main`,
  runs build + `dune runtest`, and smoke-tests each Linux artifact; the
  macOS job unzips and runs `par --version` before uploading. The SQLite
  amalgamation sets `SQLITE_DEFAULT_FILE_PERMISSIONS=0600`.
- **Secrets and permissions are least-privilege**: `~/.par` is 0700 and
  `config.json`, `par.db`, `history` and payload dumps are 0600 (existing files
  are hardened on access); `config show` prints `****` for keys and hides URL
  userinfo; the wizard no longer echoes a stored key; `deny` wins over a
  broader `allow`; a non-bash `ask` rule fails closed; goal-driven
  `ask → auto_project` prints a one-time notice.
- **PAR SDK follows the camlpdf fix**: the pin moves to
  `v0.18.2-beta.20261212`, which treats `Op_TJ` as a `Pdf.pdfobject list` and
  requires `camlpdf >= 2.9.4`; this clears the Ubuntu x64/arm64 CI blocker
  tracked in #47.
- **TUI correctness debt cleared**: only the turn/shell ticker paints while it
  is active (the backend sink appends), the running tool block keeps one stable
  cache record, `/sessions N` raises the list limit and replay reports omitted
  tool/system messages, the composer places the hardware cursor (IME #59),
  the long approval footer keeps `[enter] deny`, and `@` completion walks the
  tree in bounded steps instead of blocking the first keypress. A headless
  frame benchmark and key-sequence tests lock the behavior in.

## v0.18.13 — Model picker works without a listing route (released 2026-12-10)

- **The composer box closes**: the input's top border gains its right corner and
the rule below ends in a corner too, so the composer reads as a framed box on
wide and narrow terminals alike.
- **`/model` no longer dead-ends when the provider cannot list models**: the
  picker always opens (current model plus any configured ones) and lets you
  type a model name and press Enter; the listing attempt is bounded to 1.5s
  (0.8s mid-turn). Previously an endpoint without `/models` produced only a
  warning and no way forward, and typing `/model` during a turn was queued to
the model as an ordinary message.
- **A forked session is listed immediately**: `par session list` now starts
  from `conversations` and left-joins events, so a fork (which copies the
  conversation and writes no events) appears with `0` events instead of
  staying hidden until its first turn. (#56)
- **Activating a skill can no longer take tools away**: the SDK's demo skills
  are registered dormant (`Manual`, `All_tools`), so a message containing
  "audit"/"review" no longer activates `code-reviewer`'s
  `Only[read; grep; find]` filter and strips `bash` and the editing tools for
  the whole turn; identical repeated read/grep/find calls now count as an
  action streak instead of resetting it, so a stuck research loop is caught. (#57)
- **The integration harness can no longer go green after a timeout**: a
  `tmux_wait_for` timeout now calls `fail`, test cases run under an explicit
  `set -e` subshell judged by exit status, a `FAIL:` line in the output always
  fails the case, and `lib/harness_self_test.sh` locks the behaviour in. (#58)

## v0.18.12 — Settings apply during a turn (released 2026-12-10)

- **Settings apply immediately during a turn**: `/model` (picker or
  `/model <name>`) and `/verbosity` run while a turn is streaming, the way
  Claude Code runs `/model`. Other slash commands are still held for the idle
  reader after the turn (never steered in as messages), and ordinary text
  still queues as a message.

## v0.18.11 — Narrow-window TUI and whole-package upgrades (released 2026-12-10)

- **The chrome degrades instead of clipping**: the status bar drops fields in
  value order, ellipsizes the model and keeps a complete `build`/`plan` down to
  ten columns; Ctrl-R keeps the query and the current match visible on a phone
  width; the picker says `too small` and refuses Enter when no option fits
  (the title shortens to `tiny` when the box is only 18 columns);
  a three-row terminal keeps input, rule and status. (#50 #51 #53 #55)
- **A tap is a tap again**: with the default `mouse_drag=select`, a press only
  starts a tentative selection; a release without movement becomes the click
  that expands `tap to expand` or a tool row, while a real drag still copies. (#52)
- **A resize no longer leaves the old frame on macOS**: a key whose frame
  painted nothing (`/help` then Ctrl-O) could leave the pty's output stopped,
  so later frames were accepted but never reached the terminal. Every paint
  now resumes output with `tcflow(TCOON)` first; the frame signature carries
  the terminal size and a resize keeps repainting briefly. Set
  `PAR_TUI_RESIZE_LOG=<path>` to trace render/paint while diagnosing a
  terminal. (#49)
- **An upgrade replaces the whole package**: the archive's `par` and bundled
  `libsqlite3`/`libgmp` install as one transaction with a smoke test; any
  failure restores the old files. `update --uninstall` removes the same list. (#47)
- **`par update` always asks the remote**: the 24h startup cache no longer
  hides a release from an explicit update or `--check`; `--check` says
  `installed is newer` instead of calling an older tag latest, and a successful
  install refreshes the cache. `PAR_NO_UPDATE_CHECK=1` remains the offline mode. (#48)
- **Integration tests survive a checkout with a space**: `tmux_spawn` quotes
  `HOME` and `PAR_BIN`, with a regression test that launches from such a path. (#54)

## v0.18.10 — Drag defaults from real gestures (released 2026-12-08)

- **A plain drag now selects text**: the real Termux gesture log showed finger
  swipes arrive as wheel events and no drag events at all, so drag-to-scroll
  only ever hurt a real mouse. `mouse_drag` defaults to `select`; set it to
  `scroll` for a terminal that encodes finger drags as mouse drags. Ctrl-X and
  Shift always select.
- **A one-command gesture recorder**: `scripts/gesture-log.sh` checks the par
  version (tries `par upgrade` if needed), points `PAR_TUI_EVENT_LOG` at a fixed
  file, starts par, and after quitting prints the log path, event count and the
  last lines. On Termux it re-enters the Ubuntu proot (passing HOME and the
  PAR_* overrides) whenever the binary found on the host cannot run there.

## v0.18.9 — Gesture logging before the touch work (released 2026-12-07)

- **A gesture log for designing the touch behaviour**: with
  `PAR_TUI_EVENT_LOG=<path>` set, every mouse event is appended as one line
  (timestamp, press/drag/release, button, coordinates, modifiers, and whether
  a modal or picker was open). Unset, nothing is written and behaviour is
  unchanged. This is the first step of the touch/selection design: record what
  a real phone actually sends before changing the default gesture.

## v0.18.8 — Honest approvals, kept drafts and streamed commands (released 2026-12-07)

- **Approval modals say what they do**: Enter denies as the footer promises,
  PgUp/PgDn and the wheel scroll a long diff, option rows are tappable, and
  the transcript underneath no longer receives clicks or drags.
- **The composer keeps multi-line drafts**: Up/Down move between lines before
  history, entering history saves the draft and leaving restores it, Alt+Enter
  and a trailing backslash insert a newline during a turn, and the history file
  is one JSON string per line so a multi-line prompt survives a restart.
- **Commands stream and sessions switch cleanly**: `!command` shows output as
  it arrives, Esc/Ctrl-C stop only that child, `/sessions` clears and replays
  the selected conversation, and a capped entry can be expanded to its full
  text.
- **One text model and a cheaper frame**: `Par_code_text` owns widths and
  grapheme clusters (combining marks, ZWJ emoji, flags), pickers and Ctrl-R
  accept non-ASCII input, copying a code block drops its box, `@` completion
  follows the cursor and includes dotfiles, and the transcript appends in O(1)
  with only the visible entries laid out per frame.

## v0.18.7 — A TUI that survives EOF, resize and narrow screens (released 2026-12-06)

- **The TUI no longer spins or strands a turn on terminal EOF**: a detached
  terminal makes Notty report `End` forever; the busy-state reader ignored it
  and could generate thousands of zero-timeout polls per second. The
  dogfood session `f1d923bf-4cd4-48b2-ac81-b89ca5e112cb` left two interrupted
  invoke checkpoints, and macOS recorded 45,001 `par` wakeups in 9 seconds.
  `End` now cancels the run and stops the screen, and both readers have a
  per-pass event ceiling.
- **A bad frame is no longer a silent blank screen**: control characters and
  malformed UTF-8 are sanitized as codepoints, render failures are logged once,
  and a dedicated error frame replaces the missing UI.
- **Narrow layouts keep their chrome**: modal width follows the terminal, modal
  height preserves both borders before adding body/footer rows, queued prompts
  participate in the height budget, and the composer placeholder shortens
  instead of clipping.
- **Resize and resume keep state readable**: SIGWINCH now rebuilds the
  width-dependent status bar, so shrinking no longer leaves a dangling
  separator from the wider layout. Conversation metadata also persists the
  completed turn count; resumed sessions show the same count instead of
  resetting to zero.

## v0.18.6 — Resilient upgrades and cleaner pastes (released 2026-12-05)

- **Upgrades retry transient downloads**: the Mac dogfood hit two network
  failures in a row (a stalled connect, then EOF) and needed three manual runs.
  Source archives and release assets are now retried up to three times with a
  one-second pause; permanent errors still fail immediately with nothing
  changed.
- **Pasted text is cleaned before it reaches the model**: clipboard content from
  some Mac apps arrives as UTF-16 (NULs alternate), and copied terminal output
  carries ANSI/OSC escapes. `normalize_paste` now decodes UTF-16 (BOM or
  alternating NULs), strips ANSI/OSC sequences, then normalizes CR/CRLF and
  drops NULs — so a 27-line paste no longer reaches the model as fragments.

## v0.18.5 — Max mode can act, not just talk (released 2026-12-04)

- Candidates are read-only by design (no two candidates may race the same
  workspace), so a request like “run this command” could come back as a written
  plan with invented output and nothing actually executed — from the user's side
  the bash tool looked missing. The selector now has explicit rules: when the
  user asked for an action (run a command, change files, verify by running),
  the kind must be `execute` even if a candidate wrote a complete plan; the
  execution step is the main agent with the full toolset. Candidate prompts also
  forbid pretending a command ran or inventing its output.
- The running notice now says the candidates are read-only and the winner will
  execute with the full toolset, so the handoff is not a surprise.
- **Guards against a plan-only answer**: if the winning text literally says it
  could not run or change anything (`admits_no_execution`), or the selector
  fails/times out, the request is re-run with the full toolset instead of the
  plan being returned as the answer.

## v0.18.4 — Input, long lines and max mode no longer wedge the TUI (released 2026-12-03)

- Typing with a Chinese/Japanese/Korean input method made the line look broken:
  the composer highlighted the character under the cursor by taking **one byte**.
  For a CJK codepoint that byte is the start of a 3-byte sequence, so the
  sanitizer dropped it together with the next two bytes and the character the
  user had just typed disappeared. The composer now splits on UTF-8 boundaries
  (`cursor_split`), snaps a cursor that lands inside a codepoint back to its
  start, and the character under the cursor is highlighted whole — including
  its two columns of width.
- **Long input scrolls instead of losing the cursor**: a line wider than the
  composer used to be clipped at the right edge with the cursor off-screen.
  It now shows the tail next to the cursor with a leading `…`, and the tail is
  cut on codepoint boundaries so a wide glyph is never split.
- **Max mode reports progress**: candidates used to run silently until one
  finished, so a best-of-N turn looked frozen. The busy line now follows the
  active candidate (`max 2/3 · grep`, `max 3/3 · 2018 chars`), each finished
  candidate gets a notice, and the selector announces itself. Candidates are
  bounded at 240s and the selector at 60s, so a dead provider cannot leave the
  turn waiting forever.
- **The assigned strategy no longer leaks** into the answer: the candidate
  prompt now tells the model never to mention or describe its angle.

## v0.18.3 — A TUI that reads as typeset, not dumped (released 2026-12-03)

- **Markdown tables are tables**: header/body rows arrive as a buffered block and
  are drawn as an aligned box (`┌─┬─┐` / `│ … │` / `└─┴─┘`) with a bold header,
  instead of printing the literal `| --- |` row. Column widths account for CJK.
- **Code blocks close**: the left rail is now turned into a full box by the
  frame, using the width it already knows — top border carries the language,
  body rows get a right edge, the bottom corner closes it, and the block leaves
  one column between its border and the scrollbar.
- **Inline code reads as code**: cyan instead of the reverse-video grey block
  that painted every identifier; H1 gets a `▌` accent bar, lists use `•`,
  quotes use `▏`, and nested bullets keep their indent.
- **The chrome has hierarchy**: `par` is bold, the version dim and the project
  cyan in the title line; the status bar bolds the model and colours
  `build`/`plan`; the composer's mode label is coloured by mode.

## v0.18.2 — An upgrade that explains and checks itself (released 2026-12-03)

- **Submitting no longer freezes when par runs in your home directory**: every
  turn commits a workspace snapshot before the model call, and that commit ran
  `git add -A` over the whole root with blocking `waitpid` on the UI fiber. In
  `~` it walks the entire home (Library, caches, Photos) while the frame cannot
  paint and keys cannot be read — indistinguishable from a hang. The REPL now
  snapshots cooperatively (the git child runs under an Eio switch, the turn
  ticker stays alive) with a 30s cap, and refuses `HOME` / `/` outright with a
  `[snapshot] skipped` notice instead of freezing.

- **The plan comes first**: `par upgrade` now prints `plan: <current> ->
  <target> (prebuilt <platform> | source build ...)` before moving a byte, so
  nobody waits minutes without knowing which path was chosen.
- **Source platforms upgrade themselves**: when no prebuilt asset exists (or
  `PAR_UPGRADE_FORCE_SOURCE=1`), `par upgrade` downloads the tag's source
  archive, reads its PAR requirement from `dune-project`, runs `opam pin` +
  `opam install --deps-only` + `dune build` in the user's switch, then installs
  through the same atomic replace. It no longer downloads and executes the
  release's `install.sh`; without opam it says what is missing (and the
  installer command to fall back to) instead of shelling out silently.
- **Timeouts are real**: `fetch_latest_tag ?timeout` used to drop its argument
  (`let _timeout = timeout in`); the whole request is now bounded, and HTTP
  reads have a connect timeout plus a per-read idle timeout, so a server that
  accepts and then stalls fails in seconds instead of hanging.
- **Install verifies the version**: the post-swap smoke test parses the
  `par --version` banner and compares it with the target tag; a mismatch rolls
  the previous binary back. Failures say that nothing was replaced.

## v0.18.1 — Stop the frame freezing after you submit (released 2026-12-03)

- Submitting a message could wedge the whole screen: the streaming sink painted
  the Notty terminal from the provider callback at the same time as the turn
  ticker painted it every 150 ms — two fibers writing one terminal. The sink
  now only updates the partial line; the ticker is the single painter during a
  turn (idle input still paints from its own loop). Streaming still advances at
  the ticker cadence.

## v0.18.0 — A TUI that explains itself (released 2026-12-02)

- **Every turn reads as one unit**: the reasoning stream collapses into one dim
  `✻ <first line> · Ns` line (4 KiB buffer, never stored in the conversation),
  folded tool blocks say what is inside (`… 5 more tool lines · 5 reads, 3
  commands`), and each model turn ends with `  └ <model> · <seconds> · <tokens>
  tok` (`cancelled` / `failed` replace the token count).
- **Tool output on demand**: `Ctrl-O` expands the last block and shows each
  call's decoded result excerpt (the SDK's 500-byte preview, with `exit N` /
  `stdout` / `stderr:` for bash), capped at 30 lines per call and 40 per block.
  Tapping the block expands everything; tapping a single row shows only that
  call; tapping the folded summary expands all. Drag still scrolls, Shift/Ctrl-X
  still selects, and clicks outside the transcript or on the scroll bar do
  nothing.
- **Density levels**: `verbosity` (`minimal` / `normal` / `high`) and
  `/verbosity` switch how much of a tool block is shown; the running block folds
  too, `Ctrl-O` during a turn toggles that pending block, and the status bar
  spells out a non-default level (`build·min`, `build·high`).
- **Paste works**: the screen used to drop every paste event. Large pastes now
  fold into `[paste #1 · 42 lines]` and expand when the message is sent (such a
  message skips the prompt history); the turn-time reader forwards bracketed
  paste markers too, so a multi-line paste during a turn is one chip instead of
  one queued message per line.
- **Find things faster**: `/model` and `/sessions` filter as you type;
  `Ctrl-P` opens a filterable command palette that inserts the chosen command;
  `Ctrl-Home` / `Ctrl-End` jump to the transcript's start and end; `/sessions`
  appends the latest checkpoint task (with a fallback to the first open thread,
  decision or changed file) so resuming is a choice rather than a guess.
- **Less noise, more state**: copy confirmations and withdrawn queued messages
  appear as a three-second title-line toast; a long think shows `thinking · …`
  in the busy line; blank rows render again (Notty used to drop zero-height
  images while the scroll count still included them); `/help` is grouped into
  sections and documents the new keys.

## v0.17.0 — Conversation search moves into the SDK (released 2026-12-01)

- **`par memory search-history` uses the SDK index**: PAR 0.18.1 stores one row
  per message and maintains the full-text index inside the save transaction
  (`Runtime.search_conversation_history`). The command prints session, sequence,
  role and snippet, and works for conversations stored in the new layout; older
  single-blob sessions are indexed by `par memory reindex`.
- **`par memory reindex`** migrates sessions still in the single-blob layout
  into the search index (idempotent; already-migrated sessions are skipped).
- **Removed**: the host `search_history` tool (the SDK registers its own) and
  the legacy `conversations_fts` table plus its three triggers, which are
  dropped on the first open of an old database.
- Pinned PAR to `0.18.1-beta.20261201`. Appending a turn now writes only the new
  messages: measured 4-12 ms per save on a 6.6 MB session, down from 47-60 ms
  before the storage change.

## v0.16.0 — Give deleted sessions back their disk space (released 2026-12-01)

- **`par memory vacuum`** releases pages that deleted sessions and memories
  left on the SQLite freelist: deleting rows never shrinks the file, and a
  pruned 649 MB conversation used to keep ~650 MB of dead pages. The default
  releases the freelist in place and, on first use, switches the database to
  `auto_vacuum=INCREMENTAL` (that conversion is one full rewrite); `--full`
  always runs `VACUUM`. Both print `Reclaimed <size>: <before> → <after>,
  free pages <n> → <m>` on success.
- **`par memory prune` reclaims immediately** once the database is in
  incremental mode, so routine cleanup does not need a second command.
- Measured on a synthetic 210 MB database with 180 MB deleted: full rewrite
  146 ms, incremental 308 ms, both ending at 21 MB with no free pages left.
- **Not changed**: a conversation is still one JSON blob and the SDK rewrites
  that blob on every save. Compacting the representation itself is an upstream
  change, not a local workaround.

## v0.15.9 — Start and quit stop scaling with stored history (released 2026-11-27)

- **Startup no longer rebuilds the conversation index**: `conversations_fts`
  was rebuilt (`INSERT INTO … VALUES('rebuild')`) on every launch, which
  re-tokenizes every stored conversation. One 620 MB conversation made that a
  fixed ~10 s tax before the first frame; the v0.15.8 "0.3-0.5 s" figure was
  measured with a small history. The rebuild now runs only when the FTS table
  is first created; the three sync triggers keep it current afterwards.
  Measured on the same database: first frame 10.0 s → 0.33-0.47 s, resuming
  the 620 MB session 18.7 s → 0.41-0.47 s.
- **Quitting no longer rewrites or summarizes**: exit used to save the whole
  conversation unconditionally (4.9 s for 620 MB) and then run a synchronous
  memory-extraction LLM call (3-15 s measured). Exit now writes only when the
  conversation changed since the last save — every turn already saves — and
  memory extraction runs on the periodic checkpoint path only, where
  `auto_extract` and `PAR_NO_AUTO_EXTRACT` now gate it. Measured exit:
  4.9 s / 3-15 s → 0.27-0.49 s.
- **`/exit` works while a turn is running**: a typed `/exit` was queued as
  model input, so quitting waited for the provider to close a stream that had
  already shown its answer (30 s in the measured case). `/exit` and `/quit`
  are now commands during a turn: they cancel it and exit the way a second
  Ctrl-C does.
- **Peer baseline on the same phone**: Pi reaches its composer in ~0.9 s and
  leaves in ~0.6 s; opencode in ~1.4 s and ~0.5 s. Neither rebuilds an index
  or calls a model on the quit path, and both paint a frame before their
  stores are ready. par's binary load was never the problem (`par --version`
  is ~30 ms inside the proot).
- **Known limit**: the 649 MB conversation is still stored as one JSON blob
  and the database keeps ~650 MB of free pages after retention deletes.
  Compacting stored conversations is a separate change.

## v0.15.8 — Fast to start, clear to upgrade (released 2026-11-24)

- **`par` reaches its first frame without waiting for GitHub**: the update
  check used to run a blocking release lookup before the CLI parsed arguments —
  0.86-8.6 s on a mobile network, with the 2 s timeout never enforced — and its
  notice was printed to stdout where the first notty frame wiped it. Startup now
  reads the cached release tag only (zero network), renders the notice in the
  TUI transcript, and refreshes a stale cache from a detached child process so
  the next launch sees a fresh tag. Measured first frame in the proot terminal:
  0.30-0.47 s, down from 2.6 s.
- **`par -v` is accepted**: Cmdliner only wires `--version`, so a lone `-v`
  is now intercepted before the group is parsed. It prints the same version
  line, needs no config file, and skips the update check.
- **`par upgrade` / `par update` show their work and refuse to waste it**:
  every phase prints one flushed `[info]` line on stderr (current version,
  latest lookup, asset name and size, progress every 2 MB, checksum, extract,
  install); stdout keeps only the final result. Already-current is a no-op
  instead of a silent re-download, a build newer than the release is never
  downgraded, and a downgrade requires an explicit `--to`. Install failures
  (rename or smoke test) report as install failures with a permission hint
  instead of "download failed", and a dropped connection says plainly that
  nothing was changed.
- **Checked in the real binary**: a copy in the proot terminal upgraded itself
  to v0.15.6 — 10.3 MB with progress lines, checksum verified, archive
  extracted, binary swapped, smoke test passed, `--version` reporting 0.15.6 —
  and a mid-download connection reset left the original binary untouched. The
  unit suites and the integration suite passed.

## v0.15.7 — A host that holds up (released 2026-11-23)

- **Cancellation is native again**: PAR 0.18 closes the provider socket on
  cancel, so a silent request stops in about a second instead of waiting for
  a byte that never arrives. The host race and the checkpoint snapshot are
  gone; max-mode and `/distill` use the same token, while `/flow run` keeps
  the host fallback because it has no token.
- **Every tool result has one ceiling**: built-in and MCP results share
  `tool_output_chars` (default 32K); an oversized result is written to
  `.par/tool-results/` with a preview and a readable path, and old spill
  files expire. PAR 0.18 also caps results in the engine registry, including
  bash handlers rebuilt by the SDK.
- **Modal keys mean one thing**: inside an approval modal `Esc` denies the
  step and `Ctrl-C` cancels the whole turn; the status bar shows
  `esc deny · ctrl-c cancel` instead of promising an interrupt.
- **The scroll ceiling includes the streamed line**: the unfinished line was
  drawn by the frame but left out of `line_count`, so a long answer could
  stop short of the real top. The streamed partial is counted now, and a
  scrolled-up viewport stays on the same top line while content or the
  composer height changes; PageUp/PageDown, the wheel and drag all reach both
  ends.
- **Ctrl-C exits cleanly**: both the modified `Ctrl+c` and the raw `0x03`
  byte interrupt a running turn; after that cancel, the next Ctrl-C exits
  instead of only clearing the composer.
- **Checked in the real interface**: an arm64 TUI binary built by CI was run
  in the proot terminal against a real provider (300 lines at 50×15) and a
  loopback silent provider; the transcript reached `Line 1` and `Line 300`,
  and the silent turn returned `⊘ [cancelled by user]`. The unit suites ran
  on Ubuntu x64/arm64 and macOS, and the Linux jobs also ran the integration
  suite.

## v0.15.6 — A turn you can stop (released 2026-11-22)

- **Esc stops a silent provider**: cancellation was only a flag, and a
  provider that stopped sending bytes never read it, so `esc interrupt` could
  sit on screen for minutes with no effect. A turn now races the invoke
  against the cancel flag and Eio cancels the blocked read, so Esc / Ctrl-C
  return to the prompt in about a second. A forced cancel keeps the previous
  state instead of minting an empty session.
- **One tool result cannot sink the session**: `grep` returned whole matching
  lines, binary content included; one real session grew to 649 MB and its
  next request carried 136M estimated tokens. Host-registered tools now cap a
  single result at 32K characters, drop control characters, and old sessions
  are capped when loaded. MCP results still wait on the SDK
  ([jcz2020/par#44](https://github.com/jcz2020/par/issues/44)).
- **The transcript is selectable**: drag with Shift, or turn on select mode
  with Ctrl-X and drag on a phone; the selection is copied over OSC 52 and
  the transcript confirms `copied N characters`. Plain drags still scroll.
- **Type while a turn runs**: Enter puts the message in a dock above the
  composer and the runtime receives it at the next tool event; Ctrl-U
  withdraws the newest queued message before it is sent.
- **File edits show a diff first**: `write`, `edit` and `apply_patch` ask with
  a red/green unified diff (`y` once, `a` for the session, `n` to deny);
  `edit_approval` follows `bash_approval` (`ask` / `auto_project` / `always`).
- **`par -c` continues the latest session**: a bare `-c` now works like
  `-r`, `-c <id-or-prefix>` still picks one, and a resumed conversation keeps
  its session id so new turns append instead of starting another session.
- **The loop guard counts calls, not tool variety**: consecutive different
  utilities (echo, get_time, calculator, …) are no longer a "streak"; only
  the same call with the same arguments counts.
- **Checked in the real interface**: a silent provider server, a live
  provider turn with a 200 KB tool result, and the unit suites.

## v0.15.5 — A transcript that reads like text (released 2026-11-22)

- **Tool lines tell the truth**: the runtime hands a tool's result preview over
  as JSON, so the one-line summary said `1 lines` for every file read and
  printed the raw `{"stdout":…}` blob for a command. The preview is decoded
  now: a read reports its real line count (`1 line`, or `8+ lines` when the
  preview was cut at 500 bytes), grep / find / ls report their hit counts,
  bash reports a non-zero exit code and the first line of output, and
  apply_patch reports `N files · +X/-Y`.
- **Rows wrap between words**: the transcript used to break at whichever
  character crossed the edge, so an English word lost its tail to the next
  row and a list item's continuation restarted at the gutter. Rows now break
  between words; a Latin word moves whole to the next row, a run that starts
  in CJK fills the rest of the row, closing punctuation (`。，、；：！？`)
  never opens a row, and a list item's continuation hangs under its text.
- **Checked in the real interface**: 60, 90 and 120 columns with a live
  provider, plus the unit suites.

## v0.15.4 — A frame that survives the terminal (released 2026-11-19)

- **A research turn is not a loop**: consecutive `web_search` / `fetch_url` calls
  (and other read-only tools — read, grep, find, ls, glob, search, fetch,
  browse, lookup, query) reset the doom-loop streak instead of counting as
  "other actions". Twelve searches used to abort the whole turn.
- **One row per tool call**: the streamed call start and the invocation event
  each drew a start line, so every call showed two rows. A call is one line
  again, and a failed call uses that same row instead of the old
  `→ name ✗ (0.0ms)` line.
- **Parallel calls replace their own row**: rows carry the task id of the call
  that produced them, and each call is handed its own arguments in order, so a
  batch of four no longer collapses onto the last row or shows one query four
  times.
- **The transcript keeps arrival order**: anything appended (your message, a
  warning, an error, a notice) first commits the pending half line and tool
  block, so a new message can no longer appear above the tail of the previous
  answer. The doom-loop abort is reported once, and a turn's tool block is
  committed when the turn ends (abort included).
- **Resizing no longer kills the session**: a font-size change sends SIGWINCH,
  which interrupted `select` with `EINTR` and escaped as an uncaught exception
  (exit 125). Signals now mean "look at the terminal again"; a write cut short
  is a lost frame, not a dead process.
- **No idle flicker**: the loop repainted the whole frame every ~50ms even when
  nothing had changed. It now repaints only when the frame changed.
- **Font-size changes re-flow the transcript**: entries keep their source image
  and render at the width in use, so existing answers wrap to the new width
  instead of being clipped.
- **Full-width transcript**: the 110-column readable measure is gone; the body
  uses the window minus the gutter and the scroll bar.
- **Short terminals keep the composer**: rows are budgeted — input line and
  status bar first, then title, composer border, menu, body — so a large font
  or a split window no longer pushes the input line off screen; the scroll
  position is clamped instead of drifting past the top.
- **Terminal input hardening**: a mouse report split across writes no longer
  types its tail into the composer, invalid UTF-8 and control characters are
  dropped before they reach notty, and a frame-building fault is a lost frame
  rather than a crash.

## v0.15.3 — Readable tool calls and an installer that works (released 2026-11-18)

- **PAR SDK `v0.17.3-beta.20261118`** (three hardcoded pin points; the two
  source installers read it from `dune-project`). Both built-in HTTP providers
  now implement `list_models`, so `/model` asks the endpoint instead of relying
  on a hand-written `models` list in the config.
- **Conversation stays valid after an abort**: a tool result is kept only when
  it directly follows the assistant message that announced its call, and a call
  whose result was pruned is dropped, so the provider no longer rejects a
  resumed session with "Tool result call_... has no matching call".
- **Doom-loop messages describe what happened**: they said "aborting goal" on
  turns with no goal, and the marker was printed twice.
- **The frame looks like an application**: a title line names the build and the
  project, and the input sits inside a composer box whose top border carries the
  mode (`╭─ build ───`). The startup banner moved into that title line instead
  of repeating it in the transcript.
- **Tool calls describe themselves**: a call is one transcript line that says
  what was asked and what came back — `✓ read lib/dune · 12 lines · 3.0ms`,
  `✓ grep TODO in lib · 9 matches`, `✓ bash make · ok · 2.5s` — instead of
  `→ read` followed by `✓ read (1.2ms)`. The arguments come from a tool-call
  hook (the events carry none), and the result replaces the start line.
- **Root cause found while testing it**: par-code hand-built its `llm_service`
  record and set `list_models_fn = None`, so even with the SDK fixed the picker
  still answered "not supported". Both provider paths now call the provider's
  own `to_llm_service`, which carries the complete capability set.
- **`/model`**: the config list is now only a fallback for endpoints that do not
  implement the listing route, and when nothing is available the warning says
  why (the provider's error) instead of pointing at the upstream issue.
- **`par update` works**: `update` is an alias of `upgrade`, so the word the
  update notice sends people to (`par upgrade`) has a synonym that also works.
- **The installer replaces an unwritable binary**: a stale `~/.par/bin/par`
  owned by another user (from an earlier `curl | sudo bash`) used to stop the
  install with "sudo rm … and re-run". Replacing it only needs write permission
  on the directory, so the installer now unlinks it and carries on; the sudo
  hint stays for the case where the directory itself is not ours.
- **Source installs pin the SDK the source asks for**: `install.sh` and
  `build-macos.sh` read the version out of the cloned `dune-project` instead of
  repeating it. A hardcoded pin went stale the moment the requirement moved
  (the v0.15.2 installer pinned 0.17.2 while main required 0.17.3 — and its
  log line still said 0.17.1 — and opam only said "no matching version"). A
  source install without `--version` now builds the latest release instead of
  the default branch, and the log line names the version it is pinning.

## v0.15.2 — Visual overhaul (released 2026-11-18)

- **Syntax highlighting**: code blocks are highlighted (comments, strings,
  numbers, keywords) for OCaml, JavaScript/TypeScript, Python, Rust, Go, shell
  and JSON, using the terminal's own eight-colour palette.
- **Boxed code blocks**: a block is a box — the language on the top border, a
  bar down the left edge, a corner at the bottom.
- **Composer placeholder**: an empty input line says `Ask anything · /help for
  commands` in muted grey instead of showing a bare prompt.
- **Finger scrolling**: notty already enables motion reporting (1002/1006), so a
  touch drag arrives as a mouse drag event; it used to be dropped. Dragging now
  scrolls by however far the finger moved, in the same handler as the wheel, so
  it works during a turn too.
- **Scrolling while a turn runs**: the busy-state poll used to drain every event
  and only look for Esc, so PgUp/PgDn, the wheel and shift-arrows did nothing
  exactly when the transcript was long enough to want them; they scroll now, and
  the position is the first thing on the status bar.
- **Working directory in the status bar**, with the git branch as the first field
  to be dropped when the width runs out.
- **Fixed scroll bar drift**: the indicator column followed the widest line of
  the current view, so it slid left as content arrived; the body is snapped to
  the last column so it stays put.
- **Readable measure**: the transcript is capped at 110 columns and centred on
  wide terminals instead of running the full width.
- **Status bar segments**: fields are separated by a rule glyph, and while a turn
  runs the right edge shows `esc interrupt`.


## v0.15.1 — Conversational input (released 2026-11-18)

- **Live progress**: while a turn runs, the status bar animates a spinner and
  the elapsed seconds (a fiber keeps repainting when the provider is quiet), so
  a slow model no longer looks frozen.
- **Multi-line input**: Alt+Enter adds a line, and so does finishing a line with
  a trailing backslash (phone keyboards have no Alt). The composer grows to six
  rows and scrolls with the cursor.
- `/help` now lists the input keys next to the commands.
- **Command menu**: typing `/` shows the matching commands and custom skills
  with their descriptions; Up/Down move, Tab or Enter complete the highlighted
  one (a second Enter runs it), Esc closes the list.
- **Esc interrupts a running turn**: while the model is working, Esc (or
  Ctrl-C) cancels it and the transcript records `[cancelled by user]`. Only the
  interrupt key is read during a turn; approval modals keep their own reader.
- **`/model` picker**: lists the provider's models (SDK list first, then the
  `models` list in the config — the OpenAI provider cannot enumerate yet,
  jcz2020/par#42), Up/Down/Enter/Esc, and re-registers the main agent with the
  chosen model so the next turn uses it; the choice is saved to the config.
- **Foldable tool blocks**: a turn's tool lines now travel as one entry, so a
  block longer than eight lines folds to head + `… N more tool lines (Ctrl-O)` +
  tail, and `Ctrl-O` brings the hidden calls back. Two bugs this exposed and
  fixed: a flushed half line ended the block on every tool line (nothing could
  ever exceed two lines), and a block at or under the threshold was folded
  anyway by the old arithmetic.
- **Visual pass 7**: muted text was being rendered as ordinary text because
  notty has no dim attribute; it now maps to grey, so tool lines and thinking
  lines sit on their own layer on both light and dark terminals.
- **Visual pass 6**: the running line names the tool in flight (`⠹ find 3s`)
  instead of showing a bare spinner, so a long turn says what it is doing.
- **Visual pass 5**: a cancelled turn has its own terminal signature (`⊘`, the
  same weight as `✓` and `✗`) instead of printing as a plain notice.
- **Visual pass 4**: every box (approval modal, model and session pickers) now
  shares one frame language — dim border, accent title on its own row, dim key
  legend; the running-turn clock only appears after two seconds.
- **Visual pass 3**: one turn's tool lines are collected and folded into a single
  block (head and tail kept, the middle becomes a count) instead of scrolling
  the answer away.
- **Visual pass 2**: a one-column scroll indicator appears on the right edge
  once the transcript is taller than the view and moves with the scroll; the
  status bar now fits the terminal instead of being clipped mid-word (branch
  first to drop, then context, then tokens).
- **Real streaming**: the unfinished line is pushed to the frame on every chunk,
  so output appears as it arrives instead of in whole-line bursts (the markdown
  machine only emits a line once it is complete, which is why the frame used to
  jump a line at a time).
- **Visual pass 1**: code blocks are grouped by a left bar instead of being
  dimmed, a blank line separates turns, the user echo is bold, and tool lines
  share one indent and glyph set (`→ name`, `✓ name (12ms)`).
  Plan and acceptance criteria: `docs/v0.15.1-TUI-VISUAL.md`.
- **`!command` passthrough**: a line starting with `!` runs that command
  directly (argv, no shell, no model round trip), prints its output in the
  transcript with the exit code and elapsed time, and still obeys `deny`
  rules from the permission files.
- **`Ctrl-R` reverse search**: type to filter the prompt history, Up/Down or
  `Ctrl-R` again to step through matches, Enter to take one, Esc to restore what
  was being typed.
- **Prompt history survives restarts** again: entries are loaded from and saved
  to `~/.par/history` (newest 200), so Up recalls the previous session too. The
  status bar also shows how full the context is (`ctx 7%`).
- **Word-wise editing**: Ctrl/Alt+Left and Ctrl/Alt+Right move by word, and
  Alt/Ctrl+Backspace (or Delete) removes one; a path counts as a single word.
- **`/sessions`**: lists the saved sessions (id prefix, age, event count) in the
  same picker as `/model` and switches the conversation to the chosen one.
- **`@file` references**: typing `@` lists workspace files (fuzzy, skipping
  `.git`/`_build`/`.par`/`node_modules`); Tab or Enter completes the token
  wherever it sits in the sentence. On submit each referenced file is attached
  to the turn as a `<file path=…>` section (text only, 200 KiB per file).

- The startup notice compared the fetched tag with the running version for
  *inequality*, so a stale cache entry (or any older release) printed
  `info: par v0.13.0 is available (current: 0.15.0)`. Versions are now
  compared numerically and the notice fires only when the fetched tag is
  strictly newer; `par upgrade --check` uses the same comparison for its exit
  code.

## v0.15.0 — One interface (released 2026-11-18)

> **Status**: Released as tag `v0.15.0`. The line interface is gone; the
> framed REPL is the only interactive one.

- The line interface is gone: `par` always runs the full-screen REPL. Without a
  terminal it keeps working as a one-shot: stdin is the question and the reply
  goes out as plain text (`echo "…" | par`), and only an empty stdin exits with
  a message pointing at `par ask`. The CLI commands and the wizard are
  unchanged.
- The `ui` config key is gone with it (an old `"ui": "line"` in a config file
  is ignored), as are the `linenoise` dependency, the `/dev/tty` modal fallback
  for the REPL, and the duplicate history/completion wiring.

## v0.14.1 — Fixes from the phone (released 2026-11-18)

> **Status**: Released as tag `v0.14.1`. No new capability — the full-screen
> interface and the bash tool needed repair before the next feature wave.

- **Ctrl-C at the prompt exits cleanly again**: linenoise raises `Sys.Break`
  from its own C stub, and the old catch clause sat on an already-evaluated
  value, so the escape surfaced as Cmdliner's `internal error, uncaught
  exception: Stdlib.Sys.Break`.
- **`par config set ui tui|line` works**, and `config show` lists `ui` and
  `snapshot_enabled`; before this the only way to reach the full-screen mode was
  hand-editing `~/.par/config.json`.
- **Split escape sequences no longer leak into the input line**: a mouse report
  written in pieces left `[<65;83;39M` in the prompt and submitted it as a
  message. ESC now waits for the next key and swallows a following CSI tail.
- **Long lines wrap instead of being clipped** (uucp display widths, so CJK and
  emoji count two columns), and modal bodies wrap with a hanging indent.
- **Layout**: one column of padding, a rule above the input, a quiet `›` prompt
  (the mode lives in the status bar), a dim status line, and the input line
  clears on submit — the sent message is kept in the transcript as a green
  `› …` line.
- **Markdown renders off the stream too**: a non-streamed answer used to be
  printed as one plain image, so `**bold**`, headings and tables showed raw.
- **Bash contract in the prompt appendix**: every turn states that the bash
  tool takes an argv array and runs it without a shell.
- **PAR SDK pinned to `v0.17.2-beta.20261118`** (all six pin points). It fixes
  jcz2020/par#40 (an integer `timeout` crashed the bash handler) and
  jcz2020/par#41 (the blacklist rejected `$(...)`/backticks even though argv is
  executed directly).

## v0.11.0 — Ecosystem (shipped inside v0.13.0, 2026-11-17)

> **Status**: Shipped together with v0.13.0; see the note in that section.

### Remote skill sources

- `skill_sources` in the config takes raw URLs to `skill.md` files. Startup and
  `/skills reload` download them into `~/.par/skills-remote/<id>/` after
  validating the frontmatter id with the same rules as `/distill` (safe id, not
  a reserved command, not a builtin skill, at most 256 KiB).
- Remote skills are listed as `[remote]` and always lose to a local skill with
  the same id, so a stale download can never shadow an edit. A failed fetch
  reports the URL and keeps the previously cached copy.

**Verified**: a `skill.md` served by a local HTTP server was downloaded at
startup, listed as `/remote-demo … [remote]`, and `/remote-demo obey` answered
`pineapple` from the downloaded body.

### MCP servers (stdio)

- `~/.par/config.json` gains `mcp_servers`, parsed straight into
  `Par.Mcp_types.server_config` — the SDK owns the schema, so there is no second
  copy to drift. Entries are flat objects: `{"type":"stdio","name":…,
  "command":…,"args":[…],"env":{…},"cwd":null,"startup_timeout":20}`.
- `Runtime.create` receives the list together with `mcp_process_mgr`, `mcp_net`
  and `mcp_clock`, so stdio servers start with the runtime.
- `/mcp` lists every running server with its state and pid, the tools it exposes,
  and states plainly that a config change needs a restart.
- **HTTP servers parse and start, but the SDK transport cannot talk to standard
  servers yet**: `initialize` is sent with empty params (strict servers answer
  400) and `parse_sse_response` is never called, so `text/event-stream` replies
  fail to parse. Both reported as `jcz2020/par#37`; par-code does not reimplement
  the protocol. `Http_timeout`'s global clock is set explicitly before
  `Runtime.create` (`jcz2020/par#36`).
- **Hot reload is not implemented** — the SDK binds MCP tools once at startup
  (`runtime.ml:3129`) and `mcp_tools` is private, so a host-side reconnect would
  leave tools registered against a dead server. Reported as `jcz2020/par#35`.
- **No manual descriptor merge.** On 0.16.2 the SDK already puts MCP tools in the
  agents' tool set; appending `Runtime.mcp_tool_descriptors` by hand made startup
  fail with `duplicate tool name: echo`.

**Verified**: a 20-line fake stdio server is spawned at startup, `/mcp` prints
`MCP tools (1): echo`, and a real provider turn called the tool end to end
(`→ echo ✓ (0.0ms)` → `The echo tool returned "mcp-ok"`).

### MCP reload and in-place skill replacement (SDK 0.17)

- PAR pin moves to `v0.17.0-beta.20261117`; 0.16.3 restored the HTTP transport
  (headers, chunked bodies, `text/event-stream`) and 0.17.0 added
  `Runtime.reload_mcp_servers`, `Runtime.replace_skill`,
  `Runtime.unregister_skill`.
- `/mcp reload` re-reads `mcp_servers` and reconciles: an unchanged server keeps
  its instance, a changed or new one is spawned, a removed one is stopped. A
  changed URL/command for an existing name therefore applies without a restart.
- `/skills reload` now calls `Runtime.replace_skill` when a skill's frontmatter
  drifted, so a rewritten prompt override, tool filter or trigger takes effect
  instead of waiting for a restart.

Both upstream blockers closed in `v0.17.1-beta.20261117`: every JSON-RPC
message now carries `"jsonrpc":"2.0"` (`jcz2020/par#38`) and
`Runtime.mcp_tool_bindings` exposes the descriptors paired with their handlers
(`jcz2020/par#39`), which `/mcp reload` feeds to `update_agent_tools` on the
agents that already hold an MCP tool (plus the main agent). Adding a server
therefore needs no restart.

**Verified against the official Python MCP server** (`mcp` 2.3.0,
`transport="streamable-http"`): a session started with no servers, `mcp_servers`
was edited on disk, `/mcp reload` reported
`reloaded: 1 server(s), 1 tool(s); agents updated: par`, and the next turn called
the tool: `→ echo_http ✓ (17.5ms)` returning `http-echo: http-ok`.
## v0.10.1 — Seven-stage compose (shipped inside v0.14.0, 2026-11-17)

> **Status**: Shipped together with v0.14.0; see the note in that section.

- `compose-seven` ships **inside the binary** (a built-in flow, no file needed):
  plan → execute → review → tdd → debug → verify → merge, five stages that may
  edit files and two read-only ones. A file at `.par/flows/compose-seven.json`
  still wins, so it can be tuned per project.
- `/flow run <id> <spec...>`: words after the id replace the definition's
  `spec` variable, so a shipped flow can be pointed at the request without
  editing JSON.
- `examples/flows/compose-seven.json` is the same definition on disk, for
  reading and forking; the v0.10.0 `compose` flow stays as the read-only
  three-stage example.
## v0.14.0 — Polished terminal (released 2026-11-17)

> **Status**: Released as tag `v0.14.0`. This tag also carries v0.10.1 (the
> built-in seven-stage `compose-seven` flow). The full-screen interface is
> opt-in (`ui = "tui"`); `ui = "line"` stays the default for this release.

### Input line: completion and hints (W2)

- Tab completes slash commands (including `/skill-id`) and flow ids after
  `/flow run `; the grey hint under the line explains the command as soon as it
  is typed.
- `Par_code_ui.commands` is now the single list that feeds the help screen, the
  completion list and the hints, so they cannot drift.
### Screen foundation (S1a)

- `par_code_screen` owns the alternate screen: a transcript that other fibers
  append to, a streamed partial line (`feed` / `end_line`), a one-line status
  bar and j/k/PgUp/PgDn scrolling. `Par_code_ui.lines` exposes the image as
  styled runs and `attr_of_style` maps them to Notty attributes, so the screen
  renders what the existing renderers produce instead of re-parsing ANSI.
- Input is detected through `Term.fds` readability (S0's finding); `Term.pending`
  alone never sees raw bytes.

**Not done yet**: the `render_*` call sites still write to stdout, and long
output is not truncated inside the frame — that is S1b.
### Full-screen interface (v0.14)

- `ui = "tui"` runs the REPL inside a Notty frame: transcript, one-line status
  bar (`model · mode · N tok · git branch`), input line with history, Tab
  completion and Ctrl-C semantics copied from Claude Code.
- Approvals and confirmations are in-frame modals; the /dev/tty path stays as
  the fallback for line mode.
- Mouse wheel scrolls three lines, PgUp/PgDn work while editing, bracketed paste
  lands cleanly, and the layout survives resizes.
- `ui = "line"` remains the default; non-TTY runs always use it.
### Streaming answers inside the frame (fix, 2026-11-17)

- A real turn in `ui = "tui"` finished with an empty transcript: the streamed
  markdown renderer wrote straight to stdout, so the next frame painted over the
  answer. Markdown output now goes through `Par_code_ui.of_ansi` into the screen
  sink, which keeps bold/dim/italic/underline/reverse and 8/256/RGB colours.
- **Verified live**: two real turns (one line, then four Chinese lines plus a
  bullet list) render inside the frame with the thinking timer and the status
  bar; `ui = "line"` output is unchanged.

### Approval prompt (W1)

- The bash confirmation is a three-line block instead of one long line: the
  command, *why* it is asking (policy, outside project, sensitive path) and what
  each key does — `[y] run once  [a] always (<prefix> *)  [Enter] deny`.
- `Par_code_ui.permission_lines` builds the text (pure, unit-tested) and
  `render_permission` draws it; `prompt_read` reads the answer, so callers can
  render their own block first.

**Verified live**: `touch /tmp/ui-demo-file` rendered
`⚠ bash wants to run: touch /tmp/ui-demo-file` / `because: the approval policy requires a human here` / `[y] run once  [a] always (touch *)  [Enter] deny`.
## v0.13.0 — Safe and reversible (released 2026-11-17)

> **Status**: Released as tag `v0.13.0`. This tag also carries the v0.11.0
> ecosystem work (MCP, hot reload, remote skills); v0.12.0 was dropped rather
> than skipped by accident — see `docs/DECISIONS.md`.

### Permission rules (W1)

- `~/.par/permissions.json` and `./.par/permissions.json` take a `rules` list:
  `{"tool": "bash", "match": "git push", "action": "deny"}`. The first
  matching rule wins; `tool` may be `*`, `match` is a case-insensitive
  substring of the argument that matters (the command for `bash`, the path for
  file tools) and may be omitted to match every call.
- Actions: `allow` runs the call without asking, `deny` blocks it, `ask` (and no
  match at all) falls through to the existing approval flow. User rules are read
  before project rules, so an operator's deny beats a repository's allow.
- `deny` is enforced for every tool through the tool-call hook; `allow`/`ask`
  for `bash` are applied inside the approval decision.

**Verified**: with a rule denying `touch /tmp/permission-blocked`, the turn
showed `→ bash ✗ (0.0ms)` for that command and the file was never created.

### Workspace snapshots and /undo (W2)

- Every user turn is committed into a shadow git repository at
  `.par/snapshot.git` before the agent runs, so a shell command that rewrites
  or deletes files is covered too — not just the file tools.
- `/undo [n]` puts the workspace back to an earlier snapshot and `/snapshots`
  lists them. The state being replaced is snapshotted first, so an undo can be
  undone; the shadow repo never touches the project's own `.git`, and ignored
  paths (`.par/`, `_build/`, `node_modules/`, …) are left alone.
- `snapshot_enabled` (default true) turns it off.
## v0.10.0 — Parallel delegation (released 2026-11-14)

> **Status**: Released as tag `v0.10.0` (PR #5, `62e8fb6`). The tag also carries
> the v0.11.0 MCP stdio groundwork that landed on main before the cut; the rest
> of v0.11.0 stays unreleased.>
> **Scope**: bounded concurrent fan-out and batch subagent delegation.

### Added — parallelism

- **`delegate_batch` runs up to five read-only `explore` subagents at once.**
  Tasks go through the SDK's own `Runtime.invoke_parallel
  (~parallel_limit:4 ~failure_policy:Continue_on_failure)`, so the bound, the
  policy and the cancellation are the SDK's, not a private copy. A task that
  fails is reported in its own slot and the rest still run; UI lines and
  results are emitted in input order, so two children never interleave on one
  terminal line. A `general` task is rejected: two writers in one workspace
  collide, so write parallelism waits for per-child worktrees.
- **`merge_batch_results` puts the split back in order.** `invoke_parallel`
  returns successes and failures as two lists, each in input order; this pure
  function interleaves them back so slot i answers task i, matching on the task
  text in order (duplicate texts still line up) and never comparing the dispatch
  specs, which carry an approval handler.
- **`test_par_code_delegate.ml`** covers the batch input validation and the
  interleave: all-success, a failure in the middle, duplicate task texts, and a
  missing result surfacing as an internal error.

### Changed — PAR SDK v0.16.0-beta.20261114

- **The SDK pin moves from `v0.12.0-beta.20261023` to
  `v0.16.2-beta.20261114`** in all six places (`dune-project` floor + the five
  install points).
- **The built-in `find` / `grep` work again** — the upstream fix for
  `jcz2020/par#32`. The tag `v0.16.0` shipped only half of it (`find` fixed,
  `grep` still anchored to the start of each line), so the pin lands on
  `v0.16.1`, whose release carries the rest; `v0.16.2` then carries the
  tool-call-hook fix so an approval gate also fires inside a workflow step and
  inside `invoke_parallel` (`jcz2020/par#33`). par-code keeps no search
  replacement of its own: the SDK tools are registered exactly as before.
- **Migration for the four-minor API drift.** `model_config` gained
  `thinking_budget_tokens` and `context_window`; `message` lost
  `reasoning_content` (reasoning now travels as `Reasoning_block` /
  `Redacted_reasoning_block` content blocks, and `llm_response.reasoning` is the
  ordered list); `invoke_result` gained `invoke_id`; `persistence_service`
  replaced `load_all_suspended_workflows_fn` with `load_recoverable_runs_fn` and
  gained the durable-invoke checkpoint and lease hooks; `handler_result` gained
  `Success_content`; `llm_response_chunk` gained `Reasoning_signature`;
  `Http_client.tls_host_of_string` is gone, so the updater builds the
  `Domain_name.t` for SNI itself. The UI's event renderer now ends in a catch-all
  instead of enumerating every observability event.

### Added — workflows

- **`/flow` runs a workflow defined in `.par/flows/<id>.json`.** The file holds
  a PAR `workflow_def` — steps, variables, failure policy, timeout, parallel
  limit — so a flow is reviewable and shareable the way a skill is. par-code
  owns only the file convention and the command: `/flow` lists the definitions,
  `/flow run <id>` executes one, `/flow status [run-id]`, `/flow cancel
  <run-id>`, `/flow resume <run-id>`.
- **Runs execute synchronously, on purpose.** The REPL reads input through a
  blocking C call outside Eio, so a fiber forked by `submit_workflow_async`
  never gets scheduled while the prompt waits — the run stayed `running`
  forever in a live test. `/flow run` uses `submit_workflow` and says out loud
  that it blocks. Because that call blocks *inside* Eio, a second fiber keeps
  running: a poller prints `[flow] still running (Ns)` every five seconds, so a
  long flow is visibly alive instead of a frozen prompt.
- **A step that names an agent which can stop for a human is called out before
  the run starts.** `par` / `general` (bash, writes) and `planner` (asks whether
  to switch mode) have no one to answer inside a workflow step, so `/flow run`
  warns by name rather than hanging silently.
- **Definition format.** `[@@deriving yojson]` decides it: a step is
  `["Agent_call", {...}]`, a nullary variant such as the failure policy is
  `["Continue_on_failure"]`, and `variables` is a list of `[name, value]`
  pairs. `test_par_code_flow.ml` pins a full example so the format cannot drift
  silently.

### Added — crash recovery

- **`/resume` continues an interrupted run.** REPL turns and `par ask` now call
  `Runtime.invoke ~durable:true`: the SDK checkpoints after the first iteration
  and after every completed tool batch, and deletes the row on every terminal
  outcome, so a crash leaves exactly one recoverable row. `Runtime.create`
  rehydrates it; the REPL warns at startup and `/resume` calls
  `recover_invoke`.
- **Semantics: at-least-once.** The iteration in flight when the process died
  runs again; completed tool batches do not. A run suspended for an approval is
  not in the orphan list and `recover_invoke` refuses it.
- `/resume <id>` picks a specific interrupted run; `/resume discard` drops them.
  `Runtime` exposes no delete, so par-code keeps the persistence service in a
  ref and deletes through `delete_invoke_checkpoint_fn`.
- **Verified with a real crash:** two reads done, `kill -9`, restart, `/resume`
  finished the answer with **zero** repeated tool calls, and the checkpoint row
  was gone afterwards. Cancelling a turn leaves no row at all.

### Not adopted — `Runtime.invoke_parallel`

The SDK's parallel entry point is unusable for par-code's fan-out: it routes
each spec through `Workflow_engine.execute_step`, whose `Agent_call` branch
returns only `{"text","tool_calls"}` and drops the conversation and the usage
stats. A best-of-N winner could not be continued, and no token could be billed.
`Par_code_parallel` therefore calls `Runtime.invoke` directly, where the full
`invoke_result` survives. Recorded as a PAR gap in `docs/DECISIONS.md`.

## v0.9.0 — Self-improvement (2026-11-14)

> **Status**: Released 2026-11-14.
>
> **Scope**: user/project skills (W0/W1) and `/distill` (W2). `/dream` (W3) is deferred to v0.9.1.

### Added — skills

- **Custom skills are discovered from `./.par/skills/<id>/skill.md` and
  `~/.par/skills/`.** Only `trigger: manual` entries are registered as slash
  commands; project entries shadow user entries with the same id. The SDK does
  not consume `body_path`, so par-code reads the body and injects it as a
  system-prompt appendix when `/<id>` is invoked.
- **`/skills` lists discovered skills and `/skills reload` rescans both
  directories.** Startup discovery reports rejected files as warnings; built-in
  commands win on id conflicts.
- **`/distill` turns a repeated workflow into a skill.** The tools-free
  `skill-distiller` agent proposes one JSON skill from the request, recent
  session, and memory index. par-code validates the id, reserved ids, existing
  ids, description, and body size, shows the proposal, and writes on
  confirmation through a temp file parsed by `Skill_loader` before the rename.
  `--force` backs up an existing file to `.par/backups/skills/`; `--user`
  targets the user directory. The command is Build-mode only.
- **`test_par_code_distill.ml`** covers proposal parsing, id/description/body
  validation, atomic write, and the `--force` backup (27th Alcotest suite).

### Fixed — skills / distill

- **`/distill --force` can now actually overwrite an existing skill.** The
  distiller is told to invent a fresh id, so a model-proposed id could never
  hit an existing skill and `--force` was unreachable in practice. `--id <id>`
  (or `--id=<id>`) pins the target: the pinned id replaces whatever the model
  returned, it is validated before the LLM call (id shape, reserved commands,
  built-in skill ids), and it requires `--force` when that skill already
  exists. The old file is backed up before the rewrite.
- **`/skills reload` reports precise frontmatter drift.** Previously every
  already-registered skill produced "already registered; frontmatter changes
  require restart" on every reload, changed or not. Reload now diffs the
  runtime's registered descriptor against the freshly parsed one and warns
  only when `name` / `description` / `trigger` / `tool_filter` /
  `system_prompt_override` actually differ, naming the fields. par-code's own
  view (`/skills`, `/<id>` dispatch, body reads) always uses the on-disk
  descriptor; the SDK runtime binding keeps the old values because PAR
  0.12-beta exposes no unregister/replace on `Runtime` (see DECISIONS).
- **Ctrl+C cancels the distiller call instead of exiting the REPL.** `/distill`
  now runs on `Runtime.invoke` with a real cancellation token — the previous
  `invoke_generate` path creates its token internally and cannot be cancelled
  from outside. The token is published through the REPL's SIGINT ladder for
  the duration of the model call only, so the confirmation prompt keeps
  prompt-time signal behaviour. The first Ctrl+C prints `[distill] cancelled`
  and returns to the prompt; the second still force-exits. The SDK only checks
  cancellation between streamed chunks, so the abort lands when the provider's
  stream yields its next chunk or ends; a cancelled call never falls through to
  parsing or writing, even if the provider answers with a partial or empty
  reply.
- **Tests**: `/distill` argument parsing (`--id`, `--id=`, `--user`,
  `--force`, dangling-flag errors), the pinned-id override, built-in skill id
  rejection, and `Par_code_skills.frontmatter_diff` (an unchanged skill
  reports no drift; a body-only edit is not drift).

## v0.8.2 — P2 cleanup from the live walkthrough

> **Status**: Released 2026-11-03.
>
> **Release note**: the v0.8.0 walkthrough left seven P2 findings. Six were
> interaction or visibility defects that made normal work look stuck; they are
> fixed here. The seventh — bash rejecting `$((...))` — is an upstream PAR
> `Bash_blacklist` false positive and remains documented as a known limitation.

### Fixed — interaction

- **Doom-loop no longer counts routine bash or edit sequences.** `bash` and
  `edit`/`write`/`apply_patch` have their own retry/repeat detectors; counting
  them in the action-streak signal made four ordinary bash calls or four
  distinct file edits look like a loop. The streak now covers the remaining
  non-info tools (e.g. `delegate`).
- **Streamed text no longer glues to tool lines.** A pending markdown line is
  flushed before any tool/status line, and `Tool_call_start` ends its own line
  — `... tests now.Now running ...` becomes two lines.
- **Tables are single-spaced.** `par plan list`, `/help`, `/cost` and
  `/session` rows no longer carry an embedded newline on top of the renderer's
  separator.

### Fixed — visibility and sessions

- **`/cost` reports real operational numbers.** Tool invocations are recorded
  from the engine's `Tool_invoked` event, `tools_visible` is computed from the
  main agent's unique tools, and SDK counters that are never incremented in
  0.12-beta are no longer shown as dead zeros.
- **Manual `/checkpoint` no longer triggers memory extraction.** Saving a
  checkpoint is not a request to run an extra LLM call; periodic checkpoints
  still refresh memory.
- **Zero-row migration notices are gone.** `session list/fork/show` only print
  `[migration] ...` when rows were actually backfilled.

### Known limitation

- **bash `$((...))` is still rejected.** PAR 0.12-beta's `Bash_blacklist`
  `dollar-paren` regex (`\$\(.*\)`) matches arithmetic expansion as well as
  command substitution. par-code does not patch PAR; the finding is recorded
  in `docs/DECISIONS.md` as upstream feedback.

## v0.8.1 — Hardening from a live walkthrough

> **Status**: Released 2026-11-03.
>
> **Release note**: a full live-provider walkthrough of v0.8.0 found four
> session-breaking defects. Two could leave a session permanently unusable
> after a single provider error. This patch fixes those, plus the P1 issues
> surfaced by the same walkthrough.

### Fixed — session-breaking

- **Context compression no longer destroys tool history.** The SDK assumed an
  8000-token window for models missing from its static table and fell back to
  truncating the oldest messages; a cut could orphan a tool result and every
  later request failed with `tool id not found (400/2013)`. Agents now receive
  the configured `context_window_tokens` (default 128000) and let the SDK
  summarize with the main model instead of truncating silently.
- **Provider payloads are sanitized before every request and save.** Orphan
  tool results (no announcing assistant tool_call) are dropped, and tool_call
  arguments that are not a JSON object (typically `null`) become `{}`. One
  malformed message can no longer poison every later turn.
- **Memory recall does not wait on an unconfigured embedding service.**
  Embeddings are only used when `embedding_model` is set; otherwise recall is
  keyword-only and returns in milliseconds instead of timing out after ~130s.
- **Doom-loop ignores failed edits.** A failed `edit`/`write`/`apply_patch`
  used to normalize to the same empty output, so six failures counted as six
  near-duplicate edits and aborted the turn. Only successful edits count now;
  a non-goal abort says "turn aborted" instead of "goal aborted".
- **Ctrl+C aborts a streaming answer.** The terminal's cancellation token did
  not stop an in-flight stream; a REPL-side check now aborts on the next
  chunk. It waits for that chunk, so a slow provider can still take seconds.
- **`--db-uri` is honored** by the persistence service instead of always using
  `~/.par/par.db`.

### Fixed — plans, sessions, prompts

- **One plan file per submission.** `plan_submit` overwrites the draft written
  by `write_plan_file` instead of creating a second timestamped copy; the
  automatic post-turn persistence no longer writes a wrap-up file.
- **`par session fork` output resolves.** The printed 8-character id is found
  by prefix lookup, and fork titles no longer emit invalid UTF-8.
- **`apply_patch` multi-file guidance.** The tool description and default
  prompt now state that every file section needs a `diff --git a/<path> b/<path>`
  header; the old failure message pointed at identical-looking text.
- **`/dev/null`, `/dev/stdin`, `/dev/stdout`, `/dev/stderr` are not
  "outside project"**, so commands like `find ... 2>/dev/null` no longer ask
  for approval in `auto_project` mode.
- **UTF-8-safe truncation** for session titles, memory summaries and
  delegation previews.

### Config

- **`context_window_tokens`** (int, default `128000`, minimum `1000`) — the
  model's real context window, used for compression decisions. Set it per
  provider; the previous implicit default was 8000 for unknown models.

## v0.8.0 — Best-of-N (max mode)

> **Status**: Released 2026-11-02.
> 
> **Release note**: the winner's transcript is rewritten back to the user's own
> wording before it is adopted. Candidates run on a wrapper prompt (strategy
> angle + request), and without that rewrite the wrapper would land in the
> saved session, checkpoints and memory extraction as if the user had typed it.

### Added — max mode

- **`/max` and `par --max N`** — `par --max 3` starts a session with max mode
  on; `/max` prints the state, `/max on|off` toggles, `/max 2..5` sets the
  candidate count (out-of-range is rejected without changing state).
- **Three strategy angles** — candidates are not the same prompt run N times.
  Each gets a different angle (minimal change, architecture first, risk first)
  so the N× spend buys genuinely different approaches instead of near-duplicates.
- **A selector agent, not the judge** — `selector` (tools-free, `invoke_generate`)
  picks the best candidate and routes it: `answer` returns the winner's text,
  `execute` hands the winner's instruction to a normal single-writer build turn.
- **Consequences are visible and cheap to undo** — one line per candidate, a
  selection line with the selector's reasoning, and `/cost` counts all N.
  A failing candidate is dropped; all-failed falls back to a plain single pass;
  a broken selector falls back to candidate 1. Ctrl+C cancels every candidate at
  once (they share the turn's cancellation token).
- **Skipped where N× cost is not defensible** — goal chains and plan mode run
  single-pass.

### Changed — internal

- `lib/par_code_repl.ml` (891 lines) split: streaming callbacks, session resume,
  cost accounting and the payload dumper moved to `lib/par_code_repl_io.ml`
  (619 + 290 lines). Test modules that opened `Par_code_repl` for those helpers
  now open the new module.
- The judge and the selector parse model output through one shared
  `Par_code_json_extract.extract_object`, so their tolerance for prose-wrapped
  JSON cannot drift apart.

### Config

- `max_mode` (bool, default `false`) and `max_candidates` (int, default `3`,
  range 2-5), both settable via `par config set` and shown by `par config show`.
  Missing fields in an older config file fall back to the defaults.

## v0.7.5 — PAR SDK 0.12-beta 跟进

> **Status**: Released 2026-11-01. The SDK floor moves from `0.10.0` to
> `0.12.0-beta.20261023` (a PAR release tag), and **every** install path —
> CI, release, the Linux bundle Dockerfile, the macOS build script and the
> source installer — pins that tag instead of following the upstream branch
> tip. Verified end to end on a live provider: a single `apply_patch` call
> edited two files atomically.

### Added — `apply_patch` (arrives with the SDK bump)

- PAR SDK 0.11 added the `apply_patch` built-in tool: it applies a unified
  diff atomically, validates every hunk before writing anything, supports a
  `dry_run` check and skips binary files with a warning. par-code registers
  every built-in binding, so the tool becomes visible to the main agent and
  to the full-capability subagent **with no code change** — the upgrade is
  the feature.
- The default system prompt now says which editing tool to use: `edit` for a
  precise single-spot replacement, `apply_patch` when a change spans several
  files or several places in one file. Without that guidance two editing
  tools make the model pick at random.

### Changed — SDK floor and reproducible builds

- Floor: `(par (>= 0.10.0))` → `(par (>= 0.12.0-beta.20261023))`.
- All five install points pin the `v0.12.0-beta.20261023` tag.
- The released binary self-documents its dependency: `par --version` reports
  the PAR SDK version it was built against.

### Fixed — upstream bash output race (arrives with the SDK bump)

- bash now waits for the output-copy fibers before reading the buffer, so a
  short command can no longer return empty or partial output. The complete
  output feeds the doom-loop detector's `result_preview`, so **loop detection
  now judges on the real result and may intercept loops it previously missed**
  — a fix, not a regression.

### Changed — web tool download ceiling (arrives with the SDK bump)

- A download above 10 MB now **fails** instead of being buffered and
  truncated.

### Known limitations

- `apply_patch` is atomic at the level of the logical patch, not against a
  crash in the middle of writing one file; overlapping patches on the same
  file are last-writer-wins (same convention as `write` / `edit`).
- **Progressive tool loading is not adopted**: PAR's `Tool_registry.register`
  puts every tool in the `Always` layer, so enabling the budget hides
  nothing and saves no tokens — a dead switch. It stays off until the SDK
  offers a declarative way to classify tools.
- The SDK floor points at a **beta** version (PAR has no stable release
  yet). Retirement trigger: when PAR ships 0.12.0 stable, move the floor to
  `>= 0.12.0` and drop the beta note.

---

## v0.7.4 — Provider-error resilience

> **Status**: Shipped 2026-10-30. Pre-release audit passed (full suite green
> with real exit codes, 11/11 integration files, every claim mapped to
> automated coverage). Two P1 and two P2 findings from the audit were fixed
> before the release — including a date-rotated test that had kept the suite
> red since 2026-08-26 unnoticed because no CI run happened afterwards.
> PAR SDK floor stays at `0.10.0`; CI and release now pin that exact
> release tag.

### Fixed — Orphan tool results after context compaction

Context compaction picked the kept tail blind, so the window could start
with `Tool` messages whose announcing assistant had been cut away. Strict
providers reject such orphans (empirically: HTTP 400 code 2013, reproduced
with a minimal payload). The kept window now drops leading orphan tool
results whose `tool_call_id` is never announced inside it. Dropping stale
results is safe — they belong to the discarded region — and extending the
window backwards would re-grow the payload past the budget. An assistant
inside the window can never lose its results, because only the head side is
cut.

### Added — Provider payload dump on invalid-input rejection

When an invocation fails with a provider-rejection-class invalid input
(HTTP 400 body), the recovered conversation's messages are dumped to
`~/.par/debug/payload-<timestamp><seq>.json` so a recurrence is provable at
byte level. Best-effort throughout: it never raises and never changes control
flow. Payloads are truncated at 2 MB and only the newest 5 dumps are kept.
The dump makes future escalation free — the `call_xxx` id in the provider
error can be matched against the recorded payload.

Two hardening details, found by the pre-release audit:

- The dump directory is created with `mkdir -p` semantics. On a fresh
  `$HOME` a bare `mkdir` failed with `ENOENT` and the whole dump became a
  silent no-op — the one situation where the diagnostic must not fail.
- The file name carries a per-process sequence number, still all digits so
  retention matching is unaffected. Previously two rejections inside the
  same second collided on the seconds-resolution name and the later dump
  overwrote the earlier evidence.

### Changed — Reproducible SDK pinning in CI and release builds

The CI and release workflows pinned the PAR SDK to the upstream branch tip,
so the same par-code tag could build two different binaries depending on when
the build ran, and an upstream change could enter a release without any
par-code review. **Every** install path now pins the SDK to the `v0.10.0`
release tag — the version this release was verified against: the CI and
release workflows, the Linux bundle Dockerfile, the macOS build script and
the source installer. The macOS script additionally had an idempotence check
that never matched (opam prints a pinned package as `par.0.10.0`, so the
`grep -qx par` test failed and the script overwrote CI's tag pin with a
branch-tip pin). The SDK upgrade to 0.12-beta is a separate, versioned
change.

### Fixed — Date-rotated prune test (test-only)

`prune_plans` compares the timestamp embedded in the file name against the
cutoff, and the test fixtures hardcoded dates labelled "recent". Once real
time passed those dates the assertions started failing (the suite turned red
on 2026-08-26; no CI run happened afterwards, so it went unnoticed). The
fixtures are now generated relative to the current clock.

### Documentation — Provider 400 (2013) investigation closed

Verdict: transient server-side misvalidation, not a client emission defect.
Only an orphan tool result reproduces the exact error text, and every client
emission path was eliminated with file:line evidence. The two known
limitation records were updated, and the payload dump above was added as a
permanent diagnostic.

---

## v0.7.3 — Autonomous goal chaining

> **Status**: Shipped 2026-08-17. Implementation + dogfood (real LLM,
> 2 sessions) + independent pre-release audit (Phase 1: 385 unit tests +
> 11/11 integration files green; Phase 3: 10 scenarios walkthroughed live
> + source-level, all PASS, 0 P0/P1). PAR SDK floor bumped to `>= 0.10.0`.
> Two known limitations recorded in the v0.7.3 decision entries: SIGINT
> race window at turn tail (cancel notice renders but turn completes Ok
> and chain continues; bounded by doom/max_steps) and intermittent
> provider 400 (2013) on post-abort replay (handled gracefully by the
> error path; root cause uninvestigated).

### Added — Autonomous goal chaining

- `run_chain` driver: after each turn, the chaining decision checks goal
  status, mode, auto_chain flag, doom/cancel state, and error streak. On
  `Chain_continue`, the next turn fires automatically with a generic nudge
  message ("Continue working toward the goal."). Judge feedback rides the
  goal appendix on the following turn, not the continuation message.
- `--goal <objective>` auto-starts the chain immediately with the objective
  as the first message. Restored goals from disk never auto-continue; `/goal
  resume` is explicit.
- `goal_auto_chain` config field (default `true`). Set to `false` for
  v0.7.2 single-turn judge-supervised semantics (feedback printed, waits at
  prompt).
- New module `Par_code_chain` — pure chain-decision functions
  (`should_continue`, `continuation_message`, `cancel_outcome`,
  `sigint_action`, `counts_invoke_error`) + IO companion
  (`run_goal_evaluation`).

### Added — Real in-invoke cancellation (PAR SDK 0.10.0)

- Doom-loop abort now sends `Guard_cancelled` through the per-invoke
  cancellation token, cancelling the current turn mid-invoke (seconds, not
  turn-end). The between-turns flag fallback remains as an idempotent path.
- Ctrl+C during a model/tool turn: first press cancels gracefully, pauses
  the goal, saves the recovered conversation, and returns to the prompt.
  Second press force-exits immediately (`Sys.Signal_ignore` closes the
  reentrant-save window first).
- Cancelled turns save the recovered conversation, increment `turn_count`,
  and set `User_cancelled` → goal paused / `Guard_cancelled` → goal
  aborted with incident.

### Added — Error-streak guard

- Two consecutive non-cancelled invoke errors (excluding iteration-cap
  hits) → `blocked: llm_error_x2`, chain stops. The block is soft and
  resumable via `/goal resume`.
- Non-cancelled error turns skip the goal evaluation ladder entirely (no
  no_progress, no judge, no completion-claim check) — an errored turn
  produced no real assistant reply.

### Changed — Doom abort rendering

- Doom abort text is now honest: "cancelling this turn" (was misleading
  about timing in v0.7.2).

### Documentation — PAR SDK feedback

- Retired: tool_call_id correlation (PAR 0.9.1), `include_usage` streaming
  option (PAR 0.8.6), C5 streaming error propagation (PAR 0.8.6).
- Consumed: v0.7.2 trio (write error guidance, in-invoke cancellation,
  workspace admission) by PAR SDK 0.10.0.
- Filed: `Think_tag_strip` facade gap (trivial, no par-code pain).
- PAR SDK floor bumped to `>= 0.10.0`.

---

## v0.7.2 — Goal usability hardening

> **Status**: Shipped. Every claim live-tested with a real LLM during the
> implementation session (see DECISIONS.md entries of 2026-08-15). Full spec:
> `docs/v0.7.2-ROADMAP.md`.

### Fixed — Invisible confirmation prompts (the 717-second hangouts)

- bash confirmations and the plan→build gate rendered without flushing and
  blocked on `/dev/tty` — the user never saw what was being asked (observed:
  717s and 112s hangs; the gate also consumed the user's next input as its
  answer). Both now route through a shared `prompt_confirm` that flushes
  before reading. Verified live: prompts appear within seconds.
- The plan gate's declined branch now returns `reason: switch_not_confirmed`
  instead of `user_declined: true` — agents misread the old wording as
  "user cancelled the plan" and re-planned.
- Reasoning models: a dim `✻ thinking · Ns` line now closes each thinking
  window instead of minutes of zero output.

### Added — bash_approval three-state policy

- `bash_approval : ask | auto_project | always` (default `ask`, unchanged
  behavior). `auto_project` classifies argv paths + redirect targets via
  `Par.Workspace.admit` — in-workspace commands run freely; external or
  sensitive or unparsable commands ask with the offending paths listed.
  Goal-active upgrades `ask` to `auto_project`. `[y/a/N]`: `a` persists a
  `cmd *` pattern to `.par/approvals.json` (honored across processes).
- New module `Par_code_approvals`.

### Added — Goal lifecycle (verbs, blocked, disk flush, memory-only activation)

- Status gains `Blocked of string` (resumable) distinct from `Aborted`
  (one-way). Verbs: set/pause/resume/block/clear. Every transition flushes to
  `.par/goals/current.json` (previously only `set` did — `/goal clear` left
  stale state on disk). Startup restores a saved goal but never
  auto-continues: `/goal resume` is explicit.

### Added — Doom-loop detector v2 (three signals, real abort)

- bash_retry (normalized argv+output identical-failure streaks), edit_repeat
  (3-line shingles, Jaccard > 0.8, 12-window — catches A-B-A-B the old hash
  detector missed), action_streak (kind-classified). Escalation
  nudge → forced judge → real abort: goal marked Aborted on disk + incident
  JSON in `.par/goals/incidents/` + no further turns. Thresholds configurable
  (`doom_bash_retries`/`doom_edit_matches`/`doom_action_streak`; legacy
  `doom_loop_threshold` inherits when new fields unset). In-invoke
  cancellation remains a PAR SDK feedback item — abort lands between turns.

### Added — No-progress + completion-claim guards

- A turn with zero tools, no `goal_done`, < 200-char reply blocks the goal
  with a visible notice (x2 on the second consecutive occurrence).
- `goal_verify_command` (v0.7.0 field) is finally wired: completion claims
  are verified by running it; exit 0 → `met`, failure → blocked with output
  injected as feedback. Without it, a claim forces an immediate judge pass.
- New module `Par_code_progress`.

### Fixed — Planner fallback saves real plans

- A planner that stops without calling `write_plan_file`/`plan_submit` used
  to auto-save its raw preamble (observed: a 117-byte "I have enough
  context" file) under a misleading "reached step limit" message. Now a
  dedicated no-tool `plan-synthesizer` agent runs ONE synthesis pass
  (discovered: `invoke_generate` rejects tool-carrying agents); six-section
  output is saved with an accurate message, failures save raw output with an
  explicit warning. The plan gate prompt is also visibly flushed (W0).

### Known Limitations

- `auto_project` is argv+regex approximation, not AST-level classification
  (fail-closed on anything unparsable). Full ruleset engine remains v0.13.0.
- Doom-loop abort stops between turns; the in-flight turn completes. If the
  agent manages to finish the task within that final turn (observed in
  acceptance: doom aborted mid-flailing, agent self-recovered in the same
  turn, pytest green), the goal still reads `aborted` — the work is done but
  the goal state won't flip to `met`. Acceptable conservatism; revisit with
  v0.7.3 chaining's judge timing.
- config_set_test has a pre-existing ~2% stale-read flake (overlayfs
  atomic-rename visibility; reproduces on pre-v0.7.2 binaries too).

## v0.7.1 — Planner budget + REPL exit-path hotfix

### Fixed — Planner exhausted its iteration budget before producing a plan

- The planner agent's `max_iterations` was capped at `min cfg.max_iterations 8`
  (= 8 with default config). The prescribed 5-phase workflow needs 7 tool calls
  + a final response = 8 iterations, leaving zero slack. Any LLM "thinking"
  iteration burned the budget, so the planner hit the cap mid-investigation and
  the REPL fell through to the "Plan auto-saved to ... (planner reached step
  limit)" fallback — saving an empty/partial plan instead of a real one.
- **Fix (R3 "一次做对")**:
  - Added a dedicated `planner_max_iterations` config field (default **15**,
    configurable via `par config set planner_max_iterations N` and the wizard).
    The planner no longer piggybacks on the main agent's `max_iterations`.
  - Switched the planner's `early_stopping_method` from the default `Force`
    (returns `Error`) to `Generate`. If the planner does run out of iterations
    mid-investigation, the engine now makes one final "best answer" LLM call
    with the full investigation context, so the user gets a synthesized partial
    plan instead of nothing.

### Fixed — REPL exit ran memory extraction twice

- Three of the four exit paths (`/exit`, Ctrl+D, Ctrl+C at prompt) had
  inconsistent code: only `/exit` called `exit 0`. The Ctrl+D (`None`) and
  Ctrl+C (`Sys.Break`) arms returned unit from `loop ()`, leaving the process
  in an ambiguous state that could re-prompt and trigger a second extraction.
- **Fix**: extracted a shared `exit_normally ()` helper that does
  `save_conversation → maybe_extract → "Bye!" → exit 0`, and routed all three
  normal-exit paths through it. The streaming-time SIGINT handler stays
  separate (intentionally skips extraction for a fast abort while the LLM is
  mid-response).
- Added regression integration tests for Ctrl+D and Ctrl+C at prompt.

## v0.7.0 — Goal-driven autonomy

> **Status**: Shipped. Goal-driven autonomy with judge-supervised mode;
> full autonomous chaining deferred to v0.7.1.

### Added — Goal-driven autonomy

- **`/goal <description>` command** — sets an objective for the agent. The agent
  works toward the goal with an independent judge model evaluating progress.
  Use `/goal` (no args) to see status, `/goal clear` to abort.
- **Independent judge model** — a second LLM with fresh context evaluates
  whether the goal is truly met, preventing the agent from self-deceiving.
  Zero-config: uses the main model in a separate agent context by default.
  Configure via `judge_model`, `judge_provider`, `judge_api_key`,
  `judge_api_base` for a separate model.
- **`goal_done` agent tool** — the agent signals completion via this tool,
  triggering immediate judge verification.
- **Doom-loop detection** — hash-based tool-call repetition detector (threshold
  3, configurable via `doom_loop_threshold`). Escalation: nudge → force judge →
  abort.
- **Goal state persistence** — active goal saved to `.par/goals/current.json`,
  survives crashes.
- **`--goal` CLI flag** — start the REPL with a pre-set goal.

### Added — Config fields (8 new)

- `judge_enabled` (bool, default true)
- `judge_model` (string option, default inherit main model)
- `judge_provider`, `judge_api_key`, `judge_api_base` (string option, default inherit)
- `goal_verify_command` (string option, deterministic check before judge)
- `goal_max_steps` (int, default 50)
- `doom_loop_threshold` (int, default 3)

### Changed — PAR SDK consumption

- Bumped PAR SDK dependency from `>= 0.8.3` to `>= 0.8.6`.
- Consumed PAR v0.8.6 streaming error fix: non-2xx streaming responses now
  surface real error categories (rate_limited, auth failure, etc.) instead of
  silent empty responses. Empty-text fallback now shows finish_reason.

### Changed — Config

- `Par_code_config.save` now uses atomic write (temp-file + rename) to prevent
  readers from seeing partially-truncated files.

### Known Limitations

- Judge-supervised mode evaluates after each user-triggered turn (every 3 steps
  or when `goal_done` is called). Full autonomous chaining (invokes without
  user input) is deferred to v0.7.1.
- Doom-loop detection is mechanical (hash-based) only — no filesystem-mutation
  tracking or semantic similarity (v0.8.0 candidates).

## v0.6.2 — UTF-8 REPL input (linenoise)

> **Status**: Shipped. Patch release — fixes CJK input garbling + Ctrl+C
> regressions surfaced by the linenoise migration. linenoise's bundled C
> confirmed to build cleanly in AlmaLinux 8 Docker + macOS release CI.

### Fixed

- **CJK (Chinese/Japanese/Korean) backspace garbled the REPL prompt**: the
  kernel tty line discipline erases wide characters one byte/column at a
  time even with `IUTF8` set, so typing Chinese and pressing backspace left
  "ghost" characters on screen and eventually scrambled the display. This is
  cross-platform (Linux + macOS), not a macOS-only issue. par-code now uses
  [linenoise](https://github.com/ocaml-community/ocaml-linenoise) for input
  editing (raw mode, UTF-8/wcwidth-aware backspace). One backspace deletes one
  codepoint cleanly, no residue.
- **Ctrl+C during REPL input crashed** (`uncaught exception Stdlib.Sys.Break`):
  linenoise raises `Sys.Break` on Ctrl+C (not `None`); the REPL loop now
  catches it and routes to the same clean save + "Bye!" exit as EOF.
- **Ctrl+C during config wizard / upgrade-confirm crashed** (same `Sys.Break`,
  18 prompt sites via `read_line`). The catch must live in `read_line` — not
  at main's top level — because Cmdliner's `Cmd.eval` swallows uncaught term
  exceptions first. Mapping to `None` was rejected (would make the wizard
  continue + save with defaults). Fix: `read_line` catches `Sys.Break` →
  `exit 130` (SIGINT convention): wizard aborts without saving, upgrade
  confirm aborts without deleting.
- **Slash-command output (`/help`, `/session`, `/cost`) was swallowed after
  the linenoise migration**: linenoise writes the prompt directly to fd 1,
  bypassing OCaml's stdout buffer, so output rendered via `render` (which
  doesn't flush) — e.g. `render_help` — stayed buffered and never appeared.
  Fix: `flush stdout` before each `LNoise.linenoise` call (REPL loop +
  `read_line`). Caught by the tmux integration tests (3 failures), which now
  pass.

### Changed

- **New dependency: `linenoise` (ocaml-linenoise)**. Self-contained — bundled C
  source compiled via dune, no system library. Release Docker/macOS builds need
  no extra system packages beyond the opam dep (confirmed in v0.6.2 CI). Adds
  in-REPL line editing with up-arrow history (persisted at `~/.par/history`,
  capped at ~100 entries).
- **REPL prompt is now plain text** `(build) par> ` (was green-bold). linenoise
  sizes the prompt cursor with `strlen`, so ANSI escape codes would misposition
  it. The colored `render_prompt` is retained for tests/non-linenoise contexts.
- `Par_code_ui.read_line` (config wizard + upgrade prompts) migrated to
  linenoise too — all interactive line-input sites now UTF-8-aware. The
  `/dev/tty` bash y/n confirmation stays on `input_line` (ASCII-only, different
  channel).

## v0.6.1 — Install/upgrade fixes

> **Status**: Shipped. Patch release — no new features, fixes two dead-ends a
> macOS Intel user hit in install + upgrade.

### Fixed

- **install.sh stale-binary `Permission denied`**: the installer copied the
  built binary with a bare `cp` (no `-f`, no pre-clean). A stale
  `~/.par/bin/par` owned by another user (e.g. root, from a prior `sudo` run,
  or the `sudo curl … | bash` footgun where sudo applies only to curl, not
  bash) made `cp` fail with an unactionable "Permission denied". New
  `ensure_target_writable` guard runs before every binary write (both pre-built
  and source paths) and exits early with the exact fix:
  `sudo rm -f ~/.par/bin/par`. Source path also switched to `rm -f` + `cp -f`.
- **`par upgrade` dead-ended on no-prebuilt platforms**: `detect_platform`
  returned a hard `Error ("Unsupported platform: darwin/x86_64")` with no path
  forward, while `install.sh` treats the same platform as "compile from
  source". `perform_upgrade_core` now branches on `detect_platform`: `Error`
  fetches the matching release's `install.sh` and execs it with `--from-source`,
  streaming build progress to the terminal (5-20 min first build). Install and
  upgrade now agree on every platform; `detect_platform`'s `Error` flipped from
  user-facing hard failure to an internal source-fallback signal.
- **Temp-file hygiene in source-fallback**: the installer script was written to
  a pid-based name in `/tmp` via `open_out` (no `O_EXCL`) — a classic tmpfile
  symlink-race vector on shared multi-user systems. Switched to
  `Filename.temp_file` (random name + `O_CREAT|O_EXCL`). No behavioural change.

### Changed

- README Install section collapsed: removed a duplicated Linux x86_64 block and
  four identical `curl | bash` callouts; one command + one line now, pointing
  at the Platform support table for the per-platform matrix.

## v0.6.0 — Subagent delegation

> **Status**: Shipped.

The main agent can now delegate tasks to subagents via the `delegate` tool.

### Added

- **`delegate` tool**: spawn focused subagents for investigation or implementation.
  - `explore` type: read-only investigation (read/grep/find/ls/git/memory tools),
    max 15 iterations
  - `general` type: full capability (read/write/edit/bash/memory/git tools),
    max 25 iterations
  - Synchronous: main agent blocks while subagent runs, result returned as tool
    output
  - Isolated: `~save:false ~update_current:false` — subagent conversation never
    pollutes parent
  - Depth limit = 1: subagents cannot themselves delegate
  - Rendering: subagent tool events (including bash) shown with `[explore]`/
    `[general]` prefix; result preview truncated at 500 chars
  - Safety: cancellation token propagated; 300s timeout; bash confirmation hook
    inherited (runtime-global)

### Fixed

- **Plan mode completely non-functional** (critical): `find_last_assistant_text`
  returned the wrong assistant message due to recursive short-circuit logic.
  Every `/build` saved an empty plan file (1 byte `\n`). Plan content now
  correctly extracted from the last assistant message with non-empty text.
- **Plan not injected into build mode**: plan appendix previously referenced
  `read_file` (non-existent tool name — P0 #1 regression) and only gave a file
  path, not content. Now reads plan file and injects full content into the
  build agent's system prompt on the first build-mode turn.
- **Ctrl+C extraction crash**: SIGINT handler called `Runtime.invoke_generate`
  (extraction) with inconsistent Eio scheduler state, raising
  `Effect.Unhandled(Eio__core__Cancel.Get_context)`. Extraction now skipped on
  Ctrl+C; use `/quit` for clean extraction.

### Changed

- Main agent's default system prompt now includes `## Delegation` section with
  guidance on when to use `explore` vs `general` subagents.
- Integration test harness added: 68 tmux-based E2E tests covering CLI
  subcommands, REPL slash commands, and the v0.5.4 audit bug class.
- install.sh source compile fallback: auto-installs opam + OCaml on platforms
  without pre-built binaries (e.g., macOS Intel).

### Tests

271 unit tests + 68 integration tests. PAR SDK 0.8.3.

---

## v0.5.6 — Audit Wave 2–3 + UX polish

> **Status**: Shipped.

Resolves the remaining audit findings (P1 #5, #7; P2 #11–14) and completes
Wave 2 items now unblocked by PAR SDK 0.8.3 (`stream_options.include_usage`,
`Runtime.save_conversation ?scope`, `Think_tag_strip` middleware).

### Fixed

- **`par config set` limited to 1 field** (P1 #5): `update_field` only
  handled `default_mode`. Extended to all 20 settable config fields with
  type-aware parsing (string / optional string / float / int / bool /
  enum) and validation bounds (max_iterations > 0, checkpoint_interval
  >= 1, context_budget_tokens >= 1000). `system_prompt` excluded
  (multiline — set via wizard).
- **`install.sh` exits 0 on failure** (P1 #7): added `set -e` (was
  `set -u` only). Audited all commands; added `|| true` to 8
  intentional non-zero exit paths (grep pipelines, optional checksum
  fetches, trap cleanup). `set -o pipefail` intentionally omitted
  (POSIX-incompatible + breaks legitimate grep no-match returns).
- **Legacy NULL-scope conversations invisible** (P2 #14): ~40 existing
  conversations had `scope = ''` from before the v0.5.5 write-side fix.
  Added automatic migration in `par_code_session.list_sessions` —
  backfills from `checkpoints.project_id`. Idempotent.
- **`<think>` tag leak in checkpoints and plan files** (P1 #6):
  the middleware (v0.5.5) strips `<think>` from final LLM responses,
  but `parse_checkpoint_response` and `persist_plan_file` needed
  targeted strips for subagent responses with `~save:false`. Both now
  call `Par.Json_extract.strip_think_tags` before JSON extraction /
  file write.
- **`<think>` tag leak in streaming REPL output** (P1 #6):
  the middleware fires `on_after_llm` only (final response) — streaming
  chunks showed `<think>` live. Added a streaming state machine in
  `par_code_ui.strip_think_streaming` that buffers chunks, strips
  complete `<think>...</think>` blocks, detects unclosed opening tags,
  and holds back partial tag prefixes at chunk boundaries.

### Added

- **Source compilation fallback** in `install.sh`: when no pre-built binary
  exists for the user's platform (e.g., macOS Intel x86_64), the installer
  automatically detects this and compiles from source — installs opam +
  OCaml 5.x if missing, pins PAR SDK, builds par-code, installs binary.
  `--from-source` flag forces source compilation even when a pre-built
  binary is available. Supports macOS (Homebrew) and Linux (apt/dnf/pacman/apk).
- **`par memory prune --dry-run`** (P2 #11): preview the count of
  memories that would be pruned without deleting. Uses SELECT COUNT(*)
  with the same WHERE clause as `prune_stale`.
- **`par memory show/forget` prefix resolution** (P2 #12): both
  commands now resolve short UUID prefixes to full IDs, mirroring
  `par session show <prefix>`. Ambiguous prefix → error; unique prefix
  → resolved; no match → error.
- **`/session` output alignment** (P2 #13): Messages line merged into
  `render_session_info` vcat block with `%-10s` label padding. All 4
  lines (Agent/Session/Turns/Messages) now align consistently.
- **`/cost` token counts** (P1 #4): zero code change — PAR SDK 0.8.3
  now sends `stream_options.include_usage`, so token data flows to the
  existing `add_usage` accumulator. `/cost` now shows non-zero prompt /
  output / total tokens.

### Known Limitations

- **Legacy sessions without checkpoints**: the scope migration backfills
  from `checkpoints.project_id`. Sessions from before v0.4.0 (or short
  sessions where the checkpoint cycle never fired) have no checkpoint and
  remain with empty scope — they won't appear in `par session list` for
  any project. Use `par --resume <full-id>` if the session ID is known.
  The migration uses the latest checkpoint's project_id when multiple
  exist (deterministic).

### Tests

269 tests (up from 218), all passing. New coverage: config set (35),
memory prune dry-run + prefix (5), checkpoint think-strip (1),
session migration (2), UI streaming think-strip (8).

---

## v0.5.5 — Hotfix (audit findings)

> **Status**: Shipped.

Resolves 3 P0 release-blocker regressions and 3 P1 critical UX defects
identified in the [2026-08-05 comprehensive audit](docs/DECISIONS.md). Wave 1
fixes par-code internals; Wave 2 consumes PAR SDK 0.8.3 fixes (Runtime
`?scope` plumbing, `stream_options.include_usage`, `reasoning_content` +
`Think_tag_strip` middleware).

### Fixed

- **Plan Mode tool filter** (P0 #1): planner agent's tool allowlist used
  wrong names (`read_file`/`find_files`/`list_directory`) instead of the
  PAR SDK's actual tool names (`read`/`find`/`ls`). Planner could only
  `grep` — could not read files or list directories. README "What the
  planner can do" section updated to match.
- **Session scope write** (P0 #2): all 6 `Runtime.save_conversation`
  callsites in `par_code_repl.ml` (REPL + single-shot) now pass
  `~scope:(resolve_project_id ())`. Previously the write side never set
  scope, so `par session list` / `par -r` / `par --continue <prefix>`
  returned empty despite conversations existing in the DB. Also extends
  `par_code_session.list_sessions` to JOIN events with conversations
  (PAR SDK's `load_sessions` filters by `events.scope`, which is still
  unpopulated in our pipeline; retirement plan in
  `lib/par_code_session.ml:28`).
- **Startup version notice always fires** (P0 #3): GitHub `tag_name`
  returns `"v0.5.5"` (with `v` prefix) but `Par_code_version.version`
  returns `"0.5.5"` (no prefix). The string comparison was always
  unequal. Added `strip_v_prefix` helper in `bin/main.ml` and applied at
  both callsites (startup notice + `par upgrade --check` exit code).
- **REPL prompt invisible until first response** (P1 #8):
  `par_code_ui.render_prompt` didn't flush stdout. On a line-buffered
  pty the prompt stayed buffered until the next `\n` was written, so
  users saw a blank line where `(build) par>` should be. Added
  `flush backend.out` at the end of `render_prompt`.
- **`<think>` tag contamination of conversation history** (P1 #6):
  Reasoning models that embed chain-of-thought inline in `text` (rather
  than via the new `reasoning_content` field added in PAR SDK 0.8.3)
  polluted plan files and checkpoints. Registered `think_tag_strip`
  middleware at all 4 `Runtime.make_agent` callsites. The middleware
  strips `<think>...</think>` and `<reasoning>...</reasoning>` from
  `llm_response.text` via `Par.Json_extract.strip_think_tags` before
  the message enters conversation history. Plan files and checkpoint
  fields are now clean.
- **PAR SDK minimum version bumped** (par `(>= 0.8.1)` → `(>= 0.8.3)`):
  required for `Runtime.save_conversation ?scope`, streaming usage, and
  `reasoning_content`/`Reasoning_delta` types.

### Added

- **`Reasoning_delta` chunk handling** in `par_code_ui.render_llm_chunk`:
  the new streaming chunk variant (introduced by PAR SDK 0.8.3 for
  reasoning-model chain-of-thought deltas) is now explicitly handled —
  hidden from user-visible output. Future work: optional collapsible
  display.
- **`reasoning_content` field propagation** across all `Types.message`
  record construction sites in `lib/` and `test/` (5 sites) for PAR SDK
  0.8.3 API compatibility.

### Known Limitations

- **Streaming display still leaks `<think>` for some models**: the
  middleware runs `on_after_llm` (after streaming completes), so live
  chunks still hit the user's terminal. Conversation history is clean
  (verified), but the live REPL display still shows CoT for models that
  inline `<think>` in `Text_delta` chunks (e.g., some OpenAI-compatible
  reasoning models). Fix requires a streaming-aware buffer-and-strip
  state machine in `par_code_ui.flush_markdown`. Deferred to a future
  release.
- **Legacy conversations (pre-v0.5.5) remain invisible** in
  `par session list`. They have `scope = ''` from before the write-side
  fix. Future migration: backfill `scope` from `checkpoints.project_id`,
  or treat empty scope as "show in all projects" with a UI marker.
- **`par_code_session.list_sessions` uses a custom SQL JOIN** instead
  of `Sqlite_persistence.load_sessions`. The PAR SDK function filters
  by `events.scope`, which our pipeline does not populate. When PAR SDK
  plumbs scope through the event bus, this can revert to the simpler
  SDK call. (Retirement plan documented inline at `lib/par_code_session.ml:28`.)

### Process change

Audit also surfaced that 218/218 unit tests passed but encoded the same
wrong assumptions as the implementations (e.g., `test_par_code_setup.ml`
asserted the same wrong tool names that `par_code_setup.ml` filtered on).
Future releases need an integration-test harness (tmux/expect-based) that
asserts on observed behavior of advertised features. Tracked in
`.sisyphus/plans/v0.5.5.md` Wave 4.

## v0.5.4 — Session management

> **Status**: Shipped.

Browse, inspect, fork, and resume saved sessions — session resume is finally
practical without copy-pasting full UUIDs.

### Added
- **`par session list`**: Table of sessions for the current project — ID
  prefix, auto-generated title (first user message), last activity, event
  count. Bare `par session` defaults to list.
- **`par session show <id>`**: Display session details. Accepts full UUID or
  unique prefix.
- **`par session fork <id>`**: Copy a session's conversation to a new session
  ID. Original session is untouched. Forked session can be resumed with
  `par --continue <new-id>`.
- **`--continue` partial ID matching**: `par --continue abc12345` now resolves
  to the full UUID if the prefix is unique. No more copy-pasting 36-char UUIDs.
- **Session scope filtering**: `par session list` only shows sessions for the
  current project (via `resolve_project_id`).
- **New module**: `lib/par_code_session.ml/mli` — session listing, loading,
  partial ID resolution, title extraction, fork.
- **Tests**: 7 new session tests (format_age + resolve_id).

### Changed
- `is_chat_mode` in `main.ml` recognizes `"session"` subcommand.
- `load_initial_conv` in `par_code_repl.ml` uses `Par_code_session.resolve_id`
  for prefix matching before loading.

## v0.5.3 — REPL rendering fixes

> **Status**: Shipped.

Fixes three issues found through real-world MiniMax provider testing.

### Fixed
- **Tool indicator triple-rendering**: Removed redundant `tool_call_hook` that
  printed `  [tool_name]` alongside the streaming `Tool_call_start` indicator
  and the event `Tool_completed` indicator. Now only two indicators per tool
  call (start + complete).
- **Bash confirmation stdin contention**: Bash confirmation prompts now read
  from `/dev/tty` instead of `stdin`, preventing them from swallowing user
  input intended for the REPL loop. Previously, if the user typed during a
  long-running bash command, those keystrokes were consumed by the bash
  confirmation instead of reaching the REPL.
- **Silent empty responses**: When streaming delivers no text AND `resp.text`
  is empty/None, a diagnostic warning is now printed instead of silently
  showing nothing.

## v0.5.2 — Streaming fallback fix (critical)

> **Status**: Shipped.

Fixes a critical bug where `par` produced no output when the LLM provider's
streaming didn't deliver parseable chunks (common with some OpenAI-compatible
providers). The REPL relied entirely on the streaming callback to display
responses — if streaming failed silently, the response text was discarded.

### Fixed
- **REPL + `par ask`**: After invoke returns Ok, if no text was streamed
  (streaming callback received zero `Text_delta` chunks), the response text
  from `resp.text` is now printed as a fallback. This ensures the user always
  sees the LLM response even when streaming is broken.
- Both `run` (REPL loop) and `run_single_shot` (`par ask`) paths fixed.

## v0.5.1 — Plan CLI + Git Tools

> **Status**: Shipped. 211 tests passing across 12 suites.

Collects deferred items from v0.5.0 §17: plan file management CLI and
read-only git tools for the planner agent.

### Added
- **`par plan list`**: List saved plan files from `.par/plans/` with
  filename, size, and parsed creation timestamp. `--limit`/`-n` flag
  controls max results (default 50). `par plan` (bare) defaults to list.
- **`par plan show <file>`**: Display a saved plan file. Auto-appends
  `.md` if omitted.
- **`par plan prune --older-than <days>`**: Delete plan files older than
  N days (default 30). Parses timestamp from filename (not mtime).
- **`git_status` tool**: Read-only tool for the planner agent. Returns
  current branch and working tree file statuses as structured JSON.
  Uses `Eio.Process` to spawn `git status --porcelain=v1 -b`.
- **`git_log` tool**: Read-only tool for the planner agent. Returns
  recent commit history (hash, message, date) as structured JSON.
  Accepts optional `count` parameter (default 10). Uses `Eio.Process`.
- **`lib/par_code_git_tools.ml` + `.mli`**: New module for git tool
  bindings. `tools ~process_mgr` returns `git_status` and `git_log`
  `Types.tool_binding` list.
- **`lib/par_code_plan_tools.mli`**: New public API file exporting
  `plan_entry` type, `list_plans`, `show_plan`, `prune_plans`,
  `parse_plan_timestamp`.
- **Tests**: 13 new plan tools tests (parse/list/show/prune) + 10 new
  git tools tests (status/log parsing + dotted branch regression). All use temp dirs for isolation.

### Changed
- Planner agent's tool subset now includes `git_status` and `git_log`
  (up from 6 to 8 read-only tools).
- Planner system prompt updated to mention git tools.
- `is_chat_mode` in `main.ml` recognizes `"plan"` subcommand.

## v0.5.0 — Plan Mode

> **Status**: Shipped. 187 tests passing across 11 suites.

A read-only planning mode that runs before code changes. The agent
investigates the codebase and produces a structured markdown plan before
touching any files.

### Added
- **`lib/par_code_mode.ml`**: Mode state module (`type mode = Plan | Build`),
  `switch`, `agent_id_for`, `label`. Single source of truth for current mode.
  Includes `save_current_mode_to_disk` / `load_mode_from_disk` for
  `--resume` mode persistence via `.par/last_session_mode.txt`.
- **`lib/par_code_plan_tools.ml`**: Two LLM-callable tools (`plan_enter`,
  `plan_exit`) for agent-initiated mode switching. `persist_plan_file`
  function extracts the planner's last assistant message and writes it to
  `.par/plans/<ISO8601>.md`.
- **Planner agent**: Registered alongside the main `"par"` agent with a
  read-only tool subset (`read_file`, `grep`, `find_files`, `list_directory`,
  `recall_memory`, `search_history`, `plan_exit`). Distinct system prompt
  guides structured markdown plan output (Goal/Approach/Files/Risks/Steps).
- **`/plan` and `/build` slash commands**: User-driven mode switching.
  `/build` persists the plan file and injects the path into the next
  build-mode turn's system prompt appendix.
- **`plan_exit` auto-persist**: When the agent calls `plan_exit` during a
  ReAct invoke, the REPL detects the Plan→Build transition post-invoke and
  automatically persists the plan file (no need for manual `/build`).
- **`default_mode` config field**: Defaults to `build` (backward compat);
  configurable via wizard or `par config set default_mode plan`. Read at
  REPL startup to initialize the session mode.
- **`--resume` mode restoration**: `par --resume` restores the mode from
  the previous session via `.par/last_session_mode.txt`. New sessions
  (without `--resume`) always start at `default_mode`.
- **REPL prompt mode indicator**: Renders `(plan) par> ` or `(build) par> `.

### Changed
- `Runtime.invoke` in the REPL now uses
  `Par_code_mode.agent_id_for !current` instead of hardcoded `"par"`,
  enabling mode-driven agent dispatch.
- `par_code_ui.render_prompt` now requires a `~mode` parameter.
- Plan-file appendix combines with memory appendix in
  `?system_prompt_appendix` on the first build turn after `/build`.
- `par config set <field> <value>` subcommand added (was wizard-only).

### Architecture
- **Two-agent design**: The planner is a separate registered PAR SDK agent
  with its own tool list. Per-agent tool isolation is the SDK's intended
  primitive, so the LLM never sees write tool schemas in Plan Mode.
- **Module-level mutable ref** (`Par_code_mode.current`): documented
  limitation. Assumes single-runtime-per-process. Acceptable for v0.5.0.
- **File-based plan persistence**: `.par/plans/<timestamp>.md` archive
  format. No DB schema changes. Plans survive sessions, are
  version-controllable.
- **D4 scope compromise**: Plan output is free-form markdown guided by
  system prompt (no `submit_plan` tool). Retirement plan: v0.6.0 evaluates
  whether subagent coordination needs structured plan fields.

### Build Fixes
- **ARM64 Linux**: Dockerfile pins `uring 2.7.0` before pinning PAR SDK.
  Root cause: opam solver picks `eio.1.4` (latest) which requires
  `uring >= 2.15.0`; `uring.2.15.0` builds vendored liburing that fails to
  link on ARM64 AlmaLinux 8. Pinning `uring 2.7.0` cascades the solver to
  `eio.1.3` (which constrains `uring < 2.14.0`). `uring.2.7.0` links
  against system liburing and works on both x86_64 and ARM64.
- **ARM64 Linux**: Added `kernel-headers` + `liburing-devel` to Dockerfile
  dnf install list.

## v0.4.5 — UI abstraction layer + streaming markdown

> A foundational rendering API (`Ui.*`) that decouples business code from
> terminal output. All 175 `printf` sites migrated to structured `Ui.render_*`
> calls. Streaming markdown state machine renders LLM output with ANSI colors
> as it arrives. Discarded PAR SDK signals (tool_call chunks, usage_update,
> bash events) now rendered. Designed for future TUI backend migration
> (v0.14.0 Mosaic/Matrix) without business code changes.

### Added
- **`lib/par_code_ui.ml`** (511 lines): UI abstraction layer with composable
  styled images, ANSI color generation (16/256/RGB), backend with TTY/NO_COLOR
  detection, 13 high-level render functions (`render_error`, `render_warning`,
  `render_llm_chunk`, `render_tool_event`, `render_cost`, `render_table`, etc.)
- **`lib/par_code_ui_markdown.ml`** (318 lines): streaming markdown-to-ANSI
  renderer. Line-based state machine handles headings, code blocks, bold,
  italic, inline code, links. Round-trip property: chunked input produces
  identical output to whole input.
- **Signal restoration**: `stream_print_chunk` now handles all 5
  `llm_response_chunk` variants (was: only Text_delta, rest discarded).
  `make_tool_event_callback` now handles Tool_progress, Bash_invoked,
  Bash_completed (was: discarded via `_ -> ()`).
- **73 new tests**: 36 UI tests (composition laws, dimensions, style, layout,
  backend) + 37 markdown tests (basic rendering, code blocks, partial chunks,
  round-trip property, edge cases, lists, headings).

### Changed
- **175 printf sites migrated**: all `Printf.printf`/`Printf.eprintf` in lib/
  and bin/ replaced with `Ui.render_*` calls. Zero `Printf.printf` remaining
  in production code.
- **Config wizard**: `input_line stdin` → `Ui.read_line` (flushes stdout first;
  future TUI backends can replace with modal input).
- **Memory recall** (from v0.4.3): usage fields workaround continues to work
  through new UI layer.

### Architecture
- **Composable image type**: `Ui.image` is an immutable styled text rectangle.
  Composition operators `<|>` (horizontal) and `<->` (vertical) mirror Notty's
  and Matrix's Image APIs. Future TUI backend swap requires zero business code
  changes — only the `render` function's internals change.
- **Backend abstraction**: `Ui.backend` holds terminal state (size, color
  support, markdown parser state). Auto-detects TTY via `Unix.isatty`,
  respects `NO_COLOR` env var (https://no-color.org) and `TERM=dumb`.
- **Zero new dependencies**: pure ANSI escape codes (no external color lib),
  hand-rolled markdown parser (no regex lib), in-house image type.
- **Future TUI path**: spike confirmed Mosaic/Matrix (Invariant HQ, 2025-2026)
  has Eio-native TUI with x-agent streaming example. `Ui.image` maps 1:1 to
  both Notty's `I.image` and Matrix's `Image.t`.

### Known Limitations
- Streaming markdown parser handles single-line constructs only (no multi-line
  bold). This is a deliberate simplification — each line is parsed independently.
- No syntax highlighting in code blocks (deferred to v0.5.0+ — needs cmarkit AST).
- No `cmarkit` dependency in v0.4.5 (in-house SM only; final-render AST deferred).
- `Ui.render_table` is basic fixed-width columns (no wrapping).

### Hotfixes (post-release, same tag)
- **RNG initialization** (`fix(upgrade): initialize Mirage_crypto_rng at startup`):
  `par upgrade` crashed with "The default generator is not yet initialized"
  because `Mirage_crypto_rng_unix.use_default ()` was only called in
  `setup_runtime` (REPL/ask path), not in the upgrade path which does HTTPS
  directly. Fixed by moving the call to program startup in `bin/main.ml`,
  covering all code paths. Also silently fixed `maybe_check_version ()`
  (startup version check) which was swallowing the same error.
- **HTTP redirect following** (`fix(upgrade): follow HTTP 301/302/303/307/308 redirects`):
  `par upgrade` failed with "HTTP 302" because `http_get` only accepted
  HTTP 200. GitHub release downloads return 302 redirect to
  `objects.githubusercontent.com`. Fixed by adding redirect-following logic
  (up to 5 hops) to `http_get`. Pre-existing latent bug, exposed after the
  RNG fix allowed the code to reach the HTTP request.

### Upgrade urgency
**Medium.** All changes are additive (new module) or output-mechanism swaps
(printf → Ui). No breaking API changes. Users get colored output + structured
tool cards + markdown rendering. Existing scripts that parse par-code output
may see ANSI escape codes if stdout is a TTY.

## v0.4.3 — UX quick patch: cost visibility, config inspection, memory fix

> Four targeted improvements addressing daily-friction points found during
> v0.4.2 post-release review. No new signature capability (that's v0.5.0's
> plan mode); this release closes known UX gaps and a silent memory-quality
> bug.

### Added
- **`/cost` slash command**: per-session token accumulator visible at any
  time. Prints prompt/completion/total tokens, LLM call count, current
  context size via `Par_code_context.token_estimate`, and operational
  metrics from `Runtime.metrics_snapshot` (LLM requests, tool invocations,
  tasks). Notes that async checkpoint/extraction calls are excluded (their
  fiber's `metrics_accumulator` is discarded per v0.4.1 design). The
  accumulator is a pure `cost_state` ref updated only on `Runtime.invoke`
  Ok branches; Error branches do not accumulate.
- **`par config show` subcommand**: prints current configuration with
  `api_key` masked (showing only first 4 + last 4 chars, or first/last
  char for short keys ≤ 8 chars). All 19 fields rendered; `system_prompt`
  shows `<default>` / `<custom>` rather than the (potentially sensitive)
  content. Backward-compatible: bare `par config` still launches the
  wizard via Cmdliner's `~default:term_config_set`. The new `set`
  subcommand exposes the wizard explicitly.
- **6 new config wizard prompts**: `max_tokens`, `top_p`, `auto_extract`,
  `checkpoint_enabled`, `checkpoint_interval`, `context_budget_tokens`.
  Previously these fields were hardcoded to defaults at wizard exit time;
  users had to hand-edit `~/.par/config.json` to change them.

### Fixed
- **Memory `recall` was silently dropping usage stats**: when `recall_memory`
  searched via PAR SDK `Sqlite_memory.search`, the returned `Memory_object.t`
  lacked `last_used_at` and `usage_count` fields (PAR SDK type limitation).
  par-code's own `row_to_memory` (used by `list` / `render_index` /
  `export_markdown`) reads these correctly via raw SQL, but `recall` went
  through the PAR SDK path → `memory_of_object` conversion → fields
  hardcoded to `None` / `0`. Now `recall` does a supplementary
  parameterized SQL query (`fetch_usage_stats`) to fetch the real values
  and patches the converted records via immutable update. Adversarial
  test with `'; DROP TABLE memory_entries; --` as a memory ID passes —
  parameterized bindings are injection-safe. This unblocks usage-count
  visibility for the LLM (recall tool now shows accurate stats) and
  closes a quality-of-life gap for usage-based pruning diagnostics.

### Removed
- **Dead code: `Par_code_memory.bump_usage`**: 11-line function defined
  but never called from any production path. PAR SDK's
  `Sqlite_memory.search_fts` already calls its own internal `bump_usage`
  for every search result (PAR SDK `sqlite_memory.ml:363, 379`), so
  par-code's copy was redundant. Removal is safe — search behavior
  unchanged, all 15 memory tests pass. Public signature `.mli` updated;
  no external consumers per grep.

### Known Limitations
- `/cost` token totals exclude async checkpoint/extraction LLM calls
  (their fiber's `metrics_accumulator` is discarded — see v0.4.1 decision
  `[2026-07-19] v0.4.1: async checkpoint via Eio.Fiber.fork`). Affects
  ~5-10% undercounting in long sessions. Acceptable; the primary value
  is the call count + context size visibility.
- T5 fix is a par-code-side workaround for a PAR SDK limitation
  (`Memory_object.t` lacks usage fields). Filed as PAR SDK feedback for
  upstream addition.

### Architecture
- **Token accumulator pattern**: `cost_state` is an immutable record
  (`{ llm_calls; prompt_tokens; completion_tokens; total_tokens }`);
  `add_usage : cost_state -> Types.usage_stats -> cost_state` is a pure
  function. The REPL holds `cost : cost_state ref`; only `Runtime.invoke`
  Ok branches mutate it. The accumulator type is exported in
  `Par_code_repl` for testability.
- **PAR SDK feedback filed (1 item, not blocking v0.4.3)**:
  `Memory_object.t` lacks `last_used_at : float option` and
  `usage_count : int` fields even though (a) the DB schema has the
  columns, (b) PAR SDK's `row_to_memory` reads them but discards
  (underscore-prefixed), (c) `Sqlite_memory.search_fts` internally
  bumps them via private `bump_usage`. Severity: medium (architectural
  paper-cut; downstream consumers must do supplementary SQL fetch to
  surface usage stats from SDK search results).

### Upgrade urgency
**Low.** All changes are additive (new command, new subcommand, new
wizard prompts) or quality-of-life fixes (memory recall correctness).
No breaking changes; no API removals (only dead code removal). Users
on v0.4.2 do not need to upgrade urgently, but the `/cost` visibility
and `par config show` are daily-use improvements worth getting.

---

## v0.4.2 — Critical fix: multi-turn conversation context (PAR SDK 0.7.8)

> The PAR SDK 0.7.8 bug that silently dropped assistant responses from the
> conversation history has been fixed upstream. par-code v0.4.2 rebuilds
> against the fixed PAR SDK; multi-turn coding sessions now correctly
> preserve assistant context across turns. Checkpoint-writer / extractor
> also see the full dialogue (was seeing only the user side).

### Fixed
- **Multi-turn conversation coherence (critical)**: in v0.4.0 and v0.4.1,
  the conversation returned by `Runtime.invoke` contained only `System` +
  `User` messages — `Assistant` responses were silently dropped. This meant:
  - On each subsequent turn, the LLM could not see its own prior responses,
    degrading coherence in long coding sessions.
  - The checkpoint-writer and memory extractor saw only the user side of the
    dialogue, producing low-quality checkpoints.
  Root cause was in PAR SDK's ReAct engine (`engine.ml:1024-1029`): the
  `Stop`/`Content_filter` terminal branch omitted the `add_assistant_message`
  call that all other terminal branches made. PAR SDK 0.7.8 fixes this with
  a single egress wrap at the loop boundary (Oracle-audited, 4 redundant
  inline appends removed, loop invariant formalized).

### Upgrade urgency
**High for any user running v0.4.0 or v0.4.1.** Run `par upgrade` to get
v0.4.2. Multi-turn coherence is fundamental to coding agent quality; users
on v0.4.0/v0.4.1 have been silently affected.

### No other changes
This is a binary-only rebuild. par-code source itself has no logic changes
beyond the version bump and documentation sync. The fix lives entirely in
the PAR SDK dependency that ships bundled in the binary.

---

## v0.4.1 — Async checkpoints + UX polish

> Four targeted improvements that finish v0.4.0's unfinished business. The
> REPL no longer freezes during checkpoints; long-session transcripts feed
> the checkpoint-writer their latest content; `/checkpoints` shows decisions,
> files, and open threads per entry.

### Added
- **Async checkpoint + extraction (Pillar A)**: `Par_code_checkpoint.run_checkpoint`
  now dispatches its LLM call via `Eio.Fiber.fork ~sw:(Runtime.cancellation_root rt)`
  instead of calling `invoke_generate` synchronously. The 2–5 s checkpoint
  LLM call now runs in a background fiber; the user turn returns immediately.
  Preserves v0.4.0's `~save:false ~update_current:false` isolation. An
  `in_flight` ref throttles concurrent checkpoint dispatches and is reset on
  every fiber exit path (Ok/Error/exception) via `Fun.protect`. See
  DECISIONS.md [2026-07-19] for the Oracle fiber-safety verdict and 9
  engineering caveats.
- **`Par_code_checkpoint.format_checkpoints`**: new public function that
  renders a checkpoint list as multi-line text for the `/checkpoints` REPL
  command (Pillar C). Each entry shows an index, turn number, task headline,
  plus optional `decisions:`, `files:`, and `open:` sections indented
  underneath; empty sections are omitted.

### Changed
- **Transcript truncation switched from first-N to last-N (Pillar B)**:
  `Par_code_checkpoint.serialize_for_checkpoint` and
  `Par_code_extractor.serialize_transcript` now keep the **last** 8000 chars
  of a long transcript instead of the first. Long sessions need the latest
  content for the checkpoint-writer / extractor to capture current state —
  the opening greeting adds nothing.
- **`/checkpoints` REPL command**: now uses `format_checkpoints` (Pillar C)
  to render richer output. Previous single-line `[i] Turn N: task` replaced
  with multi-line entries showing decisions, files, and open threads.

### Confirmed no-op
- **`/checkpoint` extraction chaining (Pillar D)**: investigation during
  plan review (Momus, 2026-07-19) confirmed that `par_code_checkpoint.ml:341`
  already chains `Par_code_extractor.run_extraction` after a successful
  `store_checkpoint`. Both periodic and manual checkpoints route through
  `run_checkpoint`, so both already trigger extraction. No code change
  needed; documented as a confirmed no-op for traceability.

### Architecture
- **Fiber model**: checkpoint/extraction now run as background Eio fibers
  under `rt.cancellation_root`. REPL shutdown propagates cancellation to
  in-flight fibers via PAR SDK's existing switch teardown. No new switch
  lifecycle to manage at the par-code level.
- **PAR SDK Feedback filed (3 items, not blocking v0.4.1)**:
  1. `Event_bus.set_session_id` writes without mutex (`event_bus.ml:141-142`);
     `publish` reads under `use_ro` (`event_bus.ml:56`). In par-code's call
     pattern the value is always identical, so no observable race today.
  2. `rt.last_llm_call_at` / `rt.last_llm_call_status` are plain mutable
     (`runtime.ml:435-436`, `442-443`); lost-update race under concurrent
     fibers. Diagnostic only; health snapshot tolerates stale reads.
  3. `Runtime.invoke_async` lacks `?save` / `?update_current` (re-affirmed).
     This is why par-code uses `Eio.Fiber.fork` directly instead of
     `Invoke_context.fork_invoke` (which is typed for `invoke_result`, not
     `generate_result`).

### Known Limitations
- Checkpoint/extraction LLM calls no longer appear in `rt.metrics`. The
  fiber's `ctx.metrics_accumulator` is allocated fresh and discarded
  (`invoke_generate` doesn't call `Metrics.merge_into`). Acceptable for
  v0.4.1 — these are background bookkeeping calls.
- `rt.last_llm_call_at` / `rt.last_llm_call_status` may briefly reflect the
  checkpoint call instead of the user's call (lost-update race, see PAR SDK
  feedback #2). Health snapshot unaffected in practice.
- Async return-immediately behavior is verified by manual smoke rather than
  unit test. Mocking `invoke_generate` would require an invasive functor
  refactor; deferred to v0.5.0+ if metrics visibility becomes important.
- **PRE-EXISTING (inherited from v0.4.0, not introduced by v0.4.1; FIXED
  in v0.4.2)**: the `conversation` field returned by `Runtime.invoke`
  contained only `System` + `User` messages — `Assistant` responses were
  not included in `conv.messages`. Checkpoint-writer / extractor therefore
  saw only the user side of the dialogue, which limited checkpoint quality.
  Root cause was a missing `add_assistant_message` call in PAR SDK's
  ReAct engine; fixed upstream in PAR SDK 0.7.8 (single egress wrap) and
  consumed by par-code v0.4.2.

### Tests
- 4 new tests in `test_par_code_checkpoint.ml`:
  - `serialize.truncation_keeps_last` — verifies last-N truncation
  - `format.empty_list`, `format.single_minimal`, `format.multi_field_entry`,
    `format.omits_empty_sections` — verify `format_checkpoints` output shape
- All 44 tests (5 + 25 + 14) pass on a clean build.

---

## v0.4.0 — Long-session continuity

> Checkpoint-writer subagent with save/isolation controls, budgeted context
> injection, context reconstruction on resume, periodic mid-session memory
> extraction. Hour-long sessions never lose the thread.

### Added
- **Checkpoint-writer subagent**: a background LLM agent that snapshots session
  state every N turns (default 10) into structured entries (task, decisions,
  files, interfaces, open threads). Uses `invoke_generate rt ~save:false
  ~update_current:false` — checkpoint and extraction calls never clobber the
  user's conversation state or trigger unwanted saves.
- **`checkpoints` table**: new SQLite table for storing checkpoint entries,
  linked by session_id and project_id. FTS5 index created for future search
  capabilities.
- **`/checkpoint` command**: force an immediate checkpoint regardless of turn count.
- **`/checkpoints` command**: list checkpoints for the current session.
- **Context reconstruction on resume**: when `--resume`/`--continue`, the most
  recent checkpoints are rendered into a compact session brief and injected
  as `system_prompt_appendix` on the first turn.
- **Budgeted context injection**: before each `invoke`, if the conversation
  exceeds `context_budget_tokens` (default 100000), older messages are replaced
  with a checkpoint summary while the last 8 messages are kept verbatim.
- **Periodic mid-session memory extraction**: the checkpoint cycle also triggers
  memory extraction via save/isolation controls, so facts appear during long
  sessions without waiting for exit.
- **Config fields**: `checkpoint_enabled` (default true), `checkpoint_interval`
  (default 10), `context_budget_tokens` (default 100000).
- **Env overrides**: `PAR_NO_CHECKPOINT=1` disables checkpointing entirely.

### Changed
- **`par_code_repl.ml`**: turn counter, checkpoint hooks, slash-commands, resume
  brief, budgeted inject.
- **`par_code_setup.ml`**: registers checkpoint-writer agent; bash auto-approve
  for safe commands; tool description overrides.
- **`par_code_memory.ml`**: exposes `raw_db` accessor for checkpoint schema creation.
- **`par_code_config.ml`**: 3 new config fields across type/default/to_json/of_json/merge.

### New modules
- **`par_code_checkpoint.ml/mli`** (328/60 lines): checkpoint storage, serialization,
  JSON parsing, session brief rendering, `run_checkpoint`/`maybe_checkpoint`.
- **`par_code_context.ml/mli`** (99/23 lines): `token_estimate` (chars/4 heuristic),
  `compact` (replace old messages with summary, keep recent verbatim).

### Architecture
- **PAR SDK 0.7.7 save/isolation controls**: checkpoint writer and extractor use
  `invoke_generate ~save:false ~update_current:false` to run safely on the
  user's Runtime without clobbering conversation state or triggering unwanted
  saves. Exit paths use `save_conversation ?conversation:!conv` to save the
  authoritative conversation ref directly.

### PAR SDK Feedback (filed, not applied)
1. `invoke_generate`'s auto-save is inconsistent with `invoke` (which doesn't
   auto-save). Recommend `?persist:bool` parameter.
2. `rt.current_conversation` is unprotected shared mutable state — unsafe for
   concurrent invoke on the same Runtime.
3. `save_conversation` cannot target a specific conversation — recommend
   `?conv` parameter or exposing `rt.services.persistence`.

### Known Limitations
- Token estimation uses chars/4 heuristic (±20% accuracy, compacts conservatively).
- Checkpoint calls are synchronous (~2-5s every N turns). True background fiber
  execution is a future enhancement.
- No incremental/delta checkpoints — each checkpoint is a full snapshot.

## v0.3.3 — PAR SDK 0.7.3 + hybrid memory search

> Memory storage layer delegated to PAR SDK 0.7.3's `Sqlite_memory` module.
> Schema upgraded with auto-migration from v0.3.0–v0.3.2. Memory IDs are now
> UUID strings instead of integers.

### Changed
- **Memory storage migrated to PAR SDK `Sqlite_memory`**: `Par_code_memory` now
  delegates CRUD to `Sqlite_memory.add/search/delete`, gaining FTS5 + vec0 +
  RRF hybrid search infrastructure (from PAR SDK 0.7.3). par-code-specific
  features (`render_index` kind-grouping, `export_markdown`, `prune_stale`,
  `search_history` via `conversations_fts`) are kept as raw SQL wrappers.
- **Memory IDs changed from `int` to UUID strings**: `par memory show`,
  `par memory forget`, and the `remember_memory` tool now use UUID-based IDs
  (e.g. `b7dfb79f-...`) instead of sequential integers.
- **Auto-migration from v0.3.0–v0.3.2 schema**: on first `open_db`, if old
  schema is detected (`kind` column exists), data is read, old tables dropped,
  new schema created via `Sqlite_memory`, and data re-inserted preserving
  timestamps and usage stats.
- **PAR SDK dependency constraint**: added `par.memory` library dependency.

### Added (from earlier unreleased commits)
- **PAR SDK 0.7.3 consumption**: removed Auto-skill workaround; memory index
  now injected per-turn via `?system_prompt_appendix`.
- **Ctrl-C saves session**: SIGINT handler saves conversation + runs memory
  extraction before exiting.
- **Config fallback**: missing `system_prompt` in config.json falls back to
  default instead of silently becoming empty.

### Added
- **Embedding API configuration**: `par config` now supports separate embedding
  settings (`embedding_base_url`, `embedding_model`, `embedding_dimension`).
  Users can use a different provider for embeddings than for chat (e.g.,
  chat via one provider, embeddings via another). Defaults to chat provider config.
- **Hybrid search infrastructure**: `Sqlite_memory` with vec0 + RRF is wired
  via embedding service. When embeddings are available, `recall` uses hybrid
  search (FTS5 + vector). Falls back to FTS5-only when unsupported.

### Known Limitations
- vec0 extension may not be available on all platforms; degrades gracefully
  to FTS5-only when absent.

## v0.3.2 — Linux arm64 pre-built binary support

> Linux ARM64 devices (Raspberry Pi 4/5, AWS Graviton, other aarch64 Linux)
> now supported with one-line installer — no more compiling from source.

### Added
- **Linux arm64 pre-built binary**: new `build-linux-arm64` CI job on
  `ubuntu-24.04-arm` native ARM runner. Same AlmaLinux 8 Docker build base,
  same FTS5-enabled sqlite3 amalgamation. Output: `par-v<ver>-linux-arm64.tar.gz`.
- **install.sh arm64 detection**: `aarch64`/`arm64` → `linux-arm64` platform.
- **`par upgrade` arm64 support**: self-update recognizes `linux-arm64`.

### Changed
- **Dockerfile architecture-aware**: opam binary download and tarball naming
  use `uname -m` instead of hardcoded `x86_64`. Same Dockerfile builds both
  x86_64 and arm64.
- **release.yml**: `coordinate` job `needs` includes `build-linux-arm64`;
  Release assets list includes arm64 tarball + sha256.

## v0.3.1 — Auto-Extraction + History Search

> Session-end memory extraction and full-text search over past conversation
> transcripts. The agent now captures salient facts automatically when you quit,
> and you can search old sessions with `par memory search-history`.

### Added
- **Auto-extraction at session exit**: when the user quits the REPL, an
  extractor agent reads the session transcript and writes salient memories
  (quality-gated: "Will a future agent plausibly act better?"). Disable
  with PAR_NO_AUTO_EXTRACT=1 or auto_extract:false in config.
- **`search_history` agent tool**: FTS5 full-text search over past session
  transcripts. Returns snippets with highlighted match terms.
- **`par memory search-history <query>` CLI**: terminal-native history search.
- **`conversations_fts` FTS5 index**: virtual table indexing the conversations
  table for history search, with auto-backfill on DB open.
- **`lib/par_code_extractor.ml`**: new module — quality-gated extractor prompt,
  transcript serialization, JSON response parsing, deduplication via FTS5 recall.

### Changed
- **`lib/par_code_config.ml`**: added `auto_extract : bool` field (default: true).
- **`lib/par_code_setup.ml`**: registers "memory-extractor" agent (tools=[], pure
  generation) alongside the main "par" agent.
- **`lib/par_code_repl.ml`**: triggers extraction at both exit paths (Ctrl-D, /quit).
- **`lib/par_code_memory.ml`**: ensure_schema now creates conversations_fts + triggers
  + runs 'rebuild' backfill. New search_history function with snippet() highlighting.
- **`lib/par_code_memory_tools.ml`**: added search_history tool binding (3rd tool).

## v0.3.0 — Project Memory

> Cross-session project memory. par-code now remembers conventions, decisions,
> gotchas, and preferences from past sessions. Memories are SQLite-backed with
> FTS5 full-text search, auto-injected into the system prompt as a compact index,
> and searchable via the `recall_memory` agent tool.

### Added
- **Project memory layer** (`lib/par_code_memory.ml`): SQLite-backed memory
  entries with FTS5 virtual table + BM25 ranking, per-project scoping (git root),
  compact index rendering (≤200 lines), and full markdown export. Same `~/.par/par.db`
  file as sessions (PAR SDK 0.6.9+ exposes `Sqlite_persistence.raw_sqlite3_db`).
- **Agent tools**: `recall_memory` (FTS5 search) and `remember_memory` (save new
  memory). The remember tool includes a quality-gate prompt: "Only call this when
  a future agent will plausibly act better."
- **`par memory` subcommand group**: 7 leaf commands — `list`, `add`, `forget`,
  `show`, `export`, `prune`, `search`. CLI-native memory curation without entering
  the REPL.
- **Test module** (`test/test_par_code_memory.ml`): 8 test cases covering schema
  idempotency, FTS5 trigger correctness, recall limit, project isolation, usage
  tracking, prune semantics, and index line cap.

### Changed
- **Bundled sqlite3** now compiled from official amalgamation source with
  `-DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_JSON1` (Linux Dockerfile + macOS build
  script). Previously used OS-package sqlite3 which may not include FTS5.
- **System prompt** now appends a per-project memory index on session start
  (compact, ≤200 lines / ~1K tokens). Index is empty for projects with no memories.
- **`lib/par_code_setup.ml`**: opens memory DB, injects index, registers memory
  tools, closes DB on shutdown. Memory is additive — degrades gracefully if DB
  unavailable.
- **PAR SDK upgraded** from 0.6.7 to 0.6.9 (adds `raw_sqlite3_db` accessor +
  `install_bash_tool ~fs` parameter). Bash tool fix: added `~fs:(Eio.Stdenv.fs env)`
  to match the new PAR API.

### Deferred
- **v0.2.2 (Windows native + code signing)**: deferred pending upstream
  `Eio.Process` Windows implementation. `Eio.Process` is currently
  `failwith "process operations not supported on Windows yet"` in the eio library,
  which blocks PAR SDK's MCP stdio transport and bash tool. Re-scope when eio
  upstream ships Windows process support.

## v0.2.1 — One-line install & self-update

> Distribution release. par-code now ships pre-built binaries for Linux (x86_64,
> glibc ≥ 2.28) and macOS (arm64). Users install with a single `curl | bash`
> command — no OCaml/opam prerequisite. The new `par upgrade` subcommand keeps
> installations current without a package manager.

### Added
- **One-line installer** (`scripts/install.sh`): POSIX sh installer for Linux +
  macOS. Idempotent rc-file updates with `# >>> par >>>` markers. Supports
  `--prefix <path>`, `--version <ver>`, `PAR_PREFIX`, `PAR_MIRROR`,
  `PAR_DISABLE_UPDATE_CHECK` env vars. Bundled C libraries (libsqlite3, libgmp)
  — no system prerequisites.
- **`par upgrade` subcommand** with flags `--check`, `--to <ver>`, `--uninstall`,
  `--purge`. Atomic self-replace via `rename(2)` over running binary + post-swap
  smoke test (3s timeout) + automatic rollback. Cache at
  `~/.par/.latest-cache.json` with 24h TTL + ETag conditional GET.
- **Startup version-check notice** (purely additive): single stderr line when a
  newer version exists, gated by `PAR_NO_UPDATE_CHECK=1`, never blocks, never
  crashes on network failure, fires only in default chat mode (not for
  `par config`, `par ask`, `par --version`, etc.).
- **Pre-built Linux binary** (AlmaLinux 8 build base, glibc ≥ 2.28
  baseline). Bundles `libsqlite3.so.0` + `libgmp.so.10` with `$ORIGIN` RPATH via
  patchelf. AlmaLinux 8's stock gcc 8.5 satisfies OCaml 5.x's C11 atomics
  requirement; no SCL/devtoolset needed.
- **Pre-built macOS arm64 binary**. Bundles `libsqlite3.0.dylib` +
  `libgmp.10.dylib` with `@loader_path` RPATH via `install_name_tool`.
- **Generated version module** (`lib/par_code_version.ml`): emitted at build
  time by a dune `(rule ...)` stanza from `dune-project`'s `(version ...)`
  field via `%{version:par_code}`. Replaces hand-written version constants in
  `lib/par_code.ml` (deleted). CI release builds on a clean tag checkout
  produce a binary whose `Par_code_version.version` matches the tag.
- **Self-update HTTP via eio** (`lib/par_code_upgrade.ml`): uses
  `Cohttp_eio.Client.call` for GET requests (Par.Http_client.do_request is
  POST-only). TLS config reuses `Par.Http_client.tls_config` lazy. SHA256
  verification via `Digestif.SHA256`. No shell-out to curl.
- **CI release pipeline** (`.github/workflows/release.yml`): tag-triggered on
  `v[0-9]+.[0-9]+.[0-9]+` (excludes pre-release tags). Three jobs: build-linux
  (docker build via AlmaLinux 8 Dockerfile), build-macos (macos-15 runner),
  coordinate (concatenate checksums, upload install.sh, create GitHub Release
  via pinned `softprops/action-gh-release@<sha>`). Workflow-dispatch with
  version input for manual re-runs.

### Changed
- `lib/dune` libraries: added `cohttp-eio`, `tls-eio`, `digestif` (all
  transitively available via par SDK; made explicit for manifest correctness
  and to survive removal of transitive deps in future par versions).
- `dune-project` `(depends ...)`: added the same three packages so
  `par_code.opam` reflects them as direct dependencies.
- `bin/main.ml`: `Cmd.group` extended with `par upgrade` subcommand. Version
  info now references `Par_code_version.version_info` (was
  `Par_code.version_info`).
- `test/test_par_code.ml`: version assertions updated to reference
  `Par_code_version.version` / `Par_code_version.version_info`.
- `lib/par_code.ml`: deleted (was 4 lines of hand-written version constants;
  replaced by generated module).
- `.gitignore`: added `lib/par_code_version.ml` (generated file, never
  committed).

## v0.2.0-dev — Interactive coding agent (shipped as part of v0.2.1)

> First working release. par-code is now a functional terminal coding agent
> with REPL, single-shot ask, provider configuration, PAR builtin tools,
> streaming output, and session persistence/resume.

**Rename:** command `par-code` → `par`; config dir `~/.par-code/` → `~/.par/`.

### Added
- Renamed command from `par-code` to `par`; config dir from `~/.par-code/` to `~/.par/`.
- **REPL** (`par`): interactive loop with token streaming to stdout via
  `on_chunk` callback. Coding system prompt (not a generic assistant).
- **Single-shot mode** (`par ask "<question>"`): run one query and exit.
- **Config wizard** (`par config`): interactive setup for provider, model,
  API key. Config stored at `~/.par/config.json`.
- **Session resume** (`par -r` most recent, `par -c <id>` specific).
  DB stored at `~/.par/par.db`.
- **All 20 PAR builtin tools** plus bash via type-safe `install_bash_tool`.
- **Four providers**: openai, anthropic, ollama, custom (use `+name` prefix).
- **CLI flags**: `--provider`, `--api-key`, `--model`, `--session-id`,
  `--resume`, `--continue`.
- **Architecture**: scheme C — par-code's own internal bootstrap layer in
  `lib/` (Par_code_setup, Par_code_config, Par_code_repl). `par_cli` is an
  executable package and cannot be linked. Retirement condition: migrate to
  PAR's bootstrap library if PAR ever exposes one.

### Changed
- Library facade (`lib/`) now includes `Par_code_setup`, `Par_code_config`,
  and `Par_code_repl` modules.
- `par_code.opam` depends on `par` (>= 0.6.2).

## v0.1.0-dev — Project skeleton (UNRELEASED)

> Initial public scaffolding. No agent logic yet — par-code links against the
> PAR SDK and exposes a `par` executable with `--version`/`--help`. The
> interactive coding REPL lands in v0.2.0.

### Added
- dune project (`par_code` package) depending on `par` (>= 0.6.2), cmdliner,
  eio, yojson, with generated `par_code.opam`.
- `par` executable (`bin/`) with cmdliner `--version`/`--help`, CLI arg
  definitions mirroring PAR's CLI for drop-in flag compatibility.
- `par_code` library facade (`lib/`) with `version`.
- Alcotest harness (`test/`).
- Apache-2.0 license, README, CHANGES, CONTRIBUTING, Makefile, editorconfig,
  gitignore, GitHub Actions CI.

### Planning
- Roadmap defined (v0.2.0 → v1.0.0): one user-perceivable capability per
  release. See README "Roadmap" and docs/DECISIONS.md.

## Unreleased · PAR SDK 0.23.4-beta.20270103

- Use PAR #78 to retry the current model request up to twice after an
  interruption before output. Preserve completed tool results and allow
  Esc during the wait. Keep retry progress off standard output in `par ask`.
- Mark partial replies incomplete. Skip plan synthesis and pause autonomous
  continuation when a stream fails. See [verification results](docs/PAR-0.23.4-QA.md).
