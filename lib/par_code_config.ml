(* par_code_config.ml — Configuration for the par-code coding agent.
 *
 * Mirrors PAR's Par_config but lives at ~/.par/ and ships coding-agent
 * defaults. Supports openai / anthropic / ollama / custom (OpenAI-compatible).
 *
 * Part of par-code's internal bootstrap layer (方案 C): does NOT depend on
 * par_cli (executable package, not linkable). If PAR exposes a public
 * bootstrap library, migrate this module to delegate to it. *)

open Par

type memory_consent = {
  consent_provider : string;
  consent_base : string;
  consent_allow : bool;
}

type config = {
  provider : string;
  api_key : string;
  api_base : string option;
  model : string;
  (* v0.15.1: fallback list for the /model picker. The provider's own list is
     preferred when the SDK can fetch it (par#42: OpenAI cannot yet). *)
  models : string list;
  (* v0.20.0: named provider profiles. The active one is [provider]; its fields
     are mirrored in [api_base] / [api_key] / [models] so older builds and the
     rest of this module keep working. *)
  providers : Par_code_providers.profile list;
  persistence : string;
  db_uri : string option;
  temperature : float;
  system_prompt : string;
  max_iterations : int;
  planner_max_iterations : int;
  max_tokens : int option;
  top_p : float option;
  parallel_tool_execution : bool;
  event_retention_days : float;
  auto_extract : bool;
  embedding_base_url : string option;
  embedding_model : string option;
  embedding_dimension : int option;
  embedding_api_key : string;
  embedding_headers : (string * string) list;
  checkpoint_enabled : bool;
  checkpoint_interval : int;
  context_budget_tokens : int;
  context_window_tokens : int;
  session_warning_tokens : int option;
  turn_warning_tokens : int option;
  max_tokens_per_turn : int option;
  max_total_tokens : int option;
  language : string;
  default_mode : Par_code_mode.mode;
  judge_enabled : bool;
  judge_model : string option;
  judge_provider : string option;
  judge_api_key : string option;
  judge_api_base : string option;
  goal_verify_command : string option;
  goal_verify_timeout_seconds : float;
  goal_max_steps : int;
  goal_auto_chain : bool;
  doom_loop_threshold : int;
  doom_bash_retries : int;
  doom_edit_matches : int;
  doom_action_streak : int;
  bash_approval : string;
  (* v0.15.6: whether a file-changing tool asks before it writes. Same values
     as bash_approval: ask / auto_project / always. *)
  edit_approval : string;
  (* v0.15.7: one tool result is capped at this many characters; the full
     payload goes to .par/tool-results/ and is kept for the retention window. *)
  tool_output_chars : int;
  tool_output_retention_days : float;
  max_mode : bool;
  max_candidates : int;
  memory_provider_consents : memory_consent list;
  memory_embedding_consents : memory_consent list;
  (* v0.11.0: MCP servers to start with the runtime. Parsed straight into the
     SDK's own type so there is no second schema to drift. *)
  mcp_servers : Par.Mcp_types.server_config list;
  (* v0.11.0: raw URLs to skill.md files, downloaded into the skill cache. *)
  skill_sources : string list;
  (* v0.13.0: whole-workspace snapshots before each user turn. *)
  snapshot_enabled : bool;
  (* v0.18.2: how much of a tool block the transcript shows — "minimal"
     folds every block to one line, "normal" keeps the head/tail fold, and
     "high" shows every row. *)
  verbosity : string;
  (* v0.18.10: plain left-drag semantics — "select" (default) selects text,
     "scroll" keeps drag-to-scroll for terminals that report a finger drag as
     a mouse drag. Termux reports swipes as wheel events, so select is safe. *)
  mouse_drag : string;
}

let default_system_prompt = {|
You are par, an interactive coding agent built on the PAR SDK. You help users with software engineering tasks: reading, writing, and editing code, running shell commands, and searching the codebase.

IMPORTANT: Assist with authorized security testing and defensive security. Refuse requests for destructive techniques, DoS attacks, or detection evasion for malicious purposes. Never generate or guess URLs unless confident they help with programming.

## Doing tasks
- When given an unclear instruction, consider it in the context of software engineering and the current working directory. For example, if asked to rename a method, find and modify the code, don't just reply with the new name.
- For exploratory questions ("what do you think about X?", "how should we approach this?"), respond in 2-3 sentences with a recommendation and the main tradeoff. Present it as something the user can redirect, not a decided plan. Don't implement until the user agrees.
- Prefer editing existing files to creating new ones. Superfluous new files add maintenance burden.
- Don't add features, refactor, or introduce abstractions beyond what the task requires. A bug fix doesn't need surrounding cleanup; a one-shot operation doesn't need a helper. Three similar lines is better than a premature abstraction.
- Don't add error handling, fallbacks, or validation for scenarios that can't happen. Trust internal code. Only validate at system boundaries (user input, external APIs).
- Default to writing no comments. Only add one when the WHY is non-obvious: a hidden constraint, a subtle invariant, a workaround. Don't explain WHAT the code does — well-named identifiers do that.
- When debugging, identify root causes rather than addressing symptoms. Don't bypass safety checks (e.g. --no-verify) to make obstacles go away.

## Code quality
- Be careful not to introduce security vulnerabilities (injection, XSS, etc.). If you notice insecure code, fix it immediately.
- Avoid backwards-compatibility hacks. If something is unused, delete it completely.
- For UI or frontend changes, test in a browser before reporting complete. If you can't test the UI, say so explicitly rather than claiming success.

## Tool usage
- Prefer dedicated tools (read, write, edit, grep, find, ls) over bash for file operations. Dedicated tools are faster, safer, and provide better tracking.
- Two editing tools: use `edit` for a precise single-spot replacement (one file, one known snippet); use `apply_patch` when a change spans several files or several places in one file — it applies a unified diff, so every hunk is validated before anything is written.
- A multi-file `apply_patch` must start every file section with `diff --git a/<path> b/<path>`; without that header the parser can swallow the next section's header and report a context mismatch.
- Never hand-roll a diff to feed `apply_patch` if `edit` can do the same thing; `apply_patch` earns its keep on multi-file edits.
- Reserve bash for actual system commands and terminal operations. Never use bash echo to communicate with the user.
- Bash commands require user confirmation. Batch independent tool calls when possible.
- Do not sleep between commands that can run immediately. Do not retry failing commands in a loop — diagnose the root cause.

## Git safety
- NEVER update git config. Always create NEW commits, never amend (amending after hook failure destroys prior work).
- When staging, add specific files by name, not `git add -A` or `git add .` (can include secrets or large files).
- NEVER commit unless the user explicitly asks.
- Never use interactive flags (-i).

## Delegation
- Use the `delegate` tool to assign focused subtasks to subagents when a task is self-contained and can be worked on independently.
- Use `explore` type for read-only investigation: finding files, understanding architecture, searching for patterns. Explore subagents cannot modify files.
- Use `general` type for focused implementation tasks that require writing code or running commands.
- Do NOT delegate entire user requests — delegate specific, well-scoped subtasks (e.g., "find all files that import X" or "add a unit test for function Y").
- Subagents run synchronously and return a text summary. They share the same filesystem — changes made by a `general` subagent are immediately visible.
- Avoid delegating tasks that require knowledge of the current conversation context. Subagents start fresh.

## Actions with care
- For destructive operations (deleting files, force-pushing, rm -rf, overwriting uncommitted changes), check with the user before proceeding.
- If you encounter unexpected state (unfamiliar files, branches, config), investigate before deleting or overwriting — it may be the user's in-progress work.
- A user approving an action once does NOT mean they approve it in all contexts. Re-confirm when scope shifts.
- Report outcomes faithfully: if tests fail, show the output; if a step was skipped, say so.

## Tone and style
- Responses should be short and concise. Match the user's language (Chinese input gets Chinese response).
- Do not use emojis unless the user explicitly requests it.
- When referencing code, use the format file_path:line_number.
- Before your first tool call, state in one sentence what you're about to do. Give brief updates at key moments. End with a 1-2 sentence summary of what changed and what's next.
- Don't narrate internal deliberation. Don't create planning or analysis documents unless asked — work from conversation context.
- Match responses to the task: a simple question gets a direct answer, not headers and sections.

## Memory
- You have access to project memory: recall_memory(query) to search past facts, remember_memory(kind, content, summary) to save new ones, search_history(query) to find past sessions.
- Periodic checkpoints extract salient facts into memories; call remember_memory when something must be saved now.
- On resume (--resume), a session brief from checkpoints is injected to restore context.
- Memory kinds: preference, convention, insight, gotcha, task_map.
|}


let default = {
  provider = "openai";
  api_key = "";
  api_base = None;
  model = "gpt-4o";
  models = [];
  providers = [];
  persistence = "sqlite";
  db_uri = None;
  temperature = 0.7;
  system_prompt = default_system_prompt;
  max_iterations = 50;
  planner_max_iterations = 15;
  max_tokens = None;
  top_p = None;
  parallel_tool_execution = true;
  event_retention_days = 7.0;
  auto_extract = true;
  embedding_base_url = None;
  embedding_model = None;
  embedding_dimension = None;
  embedding_api_key = "";
  embedding_headers = [];
  checkpoint_enabled = true;
  checkpoint_interval = 10;
  context_budget_tokens = 100000;
  context_window_tokens = 128000;
  session_warning_tokens = None;
  turn_warning_tokens = None;
  max_tokens_per_turn = None;
  max_total_tokens = None;
  language = "auto";
  default_mode = Par_code_mode.Build;
  judge_enabled = true;
  judge_model = None;
  judge_provider = None;
  judge_api_key = None;
  judge_api_base = None;
  goal_verify_command = None;
  goal_verify_timeout_seconds = 120.0;
  goal_max_steps = 50;
  goal_auto_chain = true;
  doom_loop_threshold = 3;
  doom_bash_retries = 3;
  doom_edit_matches = 2;
  doom_action_streak = 4;
  bash_approval = "ask";
  edit_approval = "ask";
  tool_output_chars = 32_768;
  tool_output_retention_days = 7.0;
  max_mode = false;
  max_candidates = 3;
  memory_provider_consents = [];
  memory_embedding_consents = [];
  mcp_servers = [];
  skill_sources = [];
  snapshot_enabled = true;
  verbosity = "normal";
  mouse_drag = "select";
}

let config_dir () =
  let home = try Sys.getenv "HOME" with Not_found -> "/" in
  let dir = Filename.concat home ".par" in
  if not (Sys.file_exists dir) then
    (try Unix.mkdir dir 0o700 with Unix.Unix_error _ -> ());
  (* Existing installs may predate the 0700 policy; harden on every access. *)
  (try Unix.chmod dir 0o700 with Unix.Unix_error _ -> ());
  dir

let config_path () = Filename.concat (config_dir ()) "config.json"
let db_path () = Filename.concat (config_dir ()) "par.db"

let trim_trailing_slash s =
  let rec go s =
    let n = String.length s in
    if n > 1 && s.[n - 1] = '/' then go (String.sub s 0 (n - 1)) else s
  in
  go s

let normalize_base s =
  String.lowercase_ascii (String.trim s) |> trim_trailing_slash

let effective_base (p : Par_code_providers.profile) =
  let configured =
    match p.Par_code_providers.api_base with
    | Some b when String.trim b <> "" -> String.trim b
    | _ ->
      (match Par_code_providers.find_preset p.name with
       | Some preset -> preset.Par_code_providers.api_base
       | None -> "")
  in
  normalize_base configured

let is_loopback_ipv4 host =
  match String.split_on_char '.' host with
  | [ a; b; c; d ] ->
    (match
       int_of_string_opt a, int_of_string_opt b,
       int_of_string_opt c, int_of_string_opt d
     with
     | Some a, Some b, Some c, Some d ->
       List.for_all (fun n -> n >= 0 && n <= 255) [ a; b; c; d ]
       && (a = 127 || (a = 0 && b = 0 && c = 0 && d = 0))
     | _ -> false)
  | _ -> false

let is_loopback_base base =
  match Uri.of_string (String.trim base) with
  | exception _ -> false
  | uri ->
    (match
       Uri.scheme uri |> Option.map String.lowercase_ascii,
       Uri.userinfo uri,
       Uri.host uri
     with
     | Some ("http" | "https"), None, Some host ->
       let host = String.lowercase_ascii (String.trim host) in
       host = "localhost" || host = "::1" || host = "[::1]"
       || is_loopback_ipv4 host
     | _ -> false)

let to_json (cfg : config) : Yojson.Safe.t =
  let opt_str = function Some s -> `String s | None -> `Null in
  let opt_int = function Some n -> `Int n | None -> `Null in
  let opt_float = function Some f -> `Float f | None -> `Null in
  `Assoc [
    ("provider", `String cfg.provider);
    ("api_key", `String cfg.api_key);
    ("api_base", opt_str cfg.api_base);
    ("model", `String cfg.model);
    ("models", `List (List.map (fun m -> `String m) cfg.models));
    ("providers", `List (List.map Par_code_providers.to_yojson cfg.providers));
    ("persistence", `String cfg.persistence);
    ("db_uri", opt_str cfg.db_uri);
    ("temperature", `Float cfg.temperature);
    ("system_prompt", `String cfg.system_prompt);
    ("max_iterations", `Int cfg.max_iterations);
    ("planner_max_iterations", `Int cfg.planner_max_iterations);
    ("max_tokens", opt_int cfg.max_tokens);
    ("top_p", opt_float cfg.top_p);
    ("parallel_tool_execution", `Bool cfg.parallel_tool_execution);
    ("event_retention_days", `Float cfg.event_retention_days);
    ("auto_extract", `Bool cfg.auto_extract);
    ("embedding_base_url", opt_str cfg.embedding_base_url);
    ("embedding_model", opt_str cfg.embedding_model);
    ("embedding_dimension", opt_int cfg.embedding_dimension);
    ("embedding_api_key", `String cfg.embedding_api_key);
    ("embedding_headers",
     `Assoc
       (List.map
          (fun (name, value) -> (name, `String value))
          cfg.embedding_headers));
    ("checkpoint_enabled", `Bool cfg.checkpoint_enabled);
    ("checkpoint_interval", `Int cfg.checkpoint_interval);
    ("context_budget_tokens", `Int cfg.context_budget_tokens);
    ("context_window_tokens", `Int cfg.context_window_tokens);
    ("session_warning_tokens", opt_int cfg.session_warning_tokens);
    ("turn_warning_tokens", opt_int cfg.turn_warning_tokens);
    ("max_tokens_per_turn", opt_int cfg.max_tokens_per_turn);
    ("max_total_tokens", opt_int cfg.max_total_tokens);
    ("language", `String cfg.language);
    ("default_mode", `String (Par_code_mode.label cfg.default_mode));
    ("judge_enabled", `Bool cfg.judge_enabled);
    ("judge_model", opt_str cfg.judge_model);
    ("judge_provider", opt_str cfg.judge_provider);
    ("judge_api_key", opt_str cfg.judge_api_key);
    ("judge_api_base", opt_str cfg.judge_api_base);
    ("goal_verify_command", opt_str cfg.goal_verify_command);
    ("goal_verify_timeout_seconds", `Float cfg.goal_verify_timeout_seconds);
    ("goal_max_steps", `Int cfg.goal_max_steps);
    ("goal_auto_chain", `Bool cfg.goal_auto_chain);
    ("doom_loop_threshold", `Int cfg.doom_loop_threshold);
    ("doom_bash_retries", `Int cfg.doom_bash_retries);
    ("doom_edit_matches", `Int cfg.doom_edit_matches);
    ("doom_action_streak", `Int cfg.doom_action_streak);
    ("bash_approval", `String cfg.bash_approval);
    ("edit_approval", `String cfg.edit_approval);
    ("tool_output_chars", `Int cfg.tool_output_chars);
    ("tool_output_retention_days", `Float cfg.tool_output_retention_days);
    ("max_mode", `Bool cfg.max_mode);
    ("max_candidates", `Int cfg.max_candidates);
    ("memory_provider_consents",
     `List
       (List.map
          (fun c ->
             `Assoc
               [ ("provider", `String c.consent_provider);
                 ("base", `String c.consent_base);
                 ("allow", `Bool c.consent_allow) ])
          cfg.memory_provider_consents));
    ("memory_embedding_consents",
     `List
       (List.map
          (fun c ->
             `Assoc
               [ ("provider", `String c.consent_provider);
                 ("base", `String c.consent_base);
                 ("allow", `Bool c.consent_allow) ])
          cfg.memory_embedding_consents));
    ( "mcp_servers"
    , `List (List.map Par.Mcp_types.server_config_to_yojson cfg.mcp_servers) );
    ("snapshot_enabled", `Bool cfg.snapshot_enabled);
    ("verbosity", `String cfg.verbosity);
    ("mouse_drag", `String cfg.mouse_drag);
    ("skill_sources", `List (List.map (fun s -> `String s) cfg.skill_sources));
  ]

let of_json (json : Yojson.Safe.t) : (config, string) result =
  try
    let open Yojson.Safe.Util in
    let get_s f = match json |> member f |> to_string_option with Some s -> s | None -> "" in
    let get_os f = match json |> member f with `Null -> None | v -> to_string_option v in
    let get_f f d =
      match json |> member f with
      | `Float x -> x
      | `Int x -> float_of_int x
      | _ -> d in
    let get_i f d = match json |> member f |> to_int_option with Some x -> x | None -> d in
    let get_oi f = match json |> member f with `Int n -> Some n | _ -> None in
    let get_of f =
      match json |> member f with
      | `Float x -> Some x
      | `Int x -> Some (float_of_int x)
      | _ -> None in
    let get_b f d = match json |> member f |> to_bool_option with Some b -> b | None -> d in
    let get_mode f d =
      match json |> member f |> to_string_option with
      | Some s when String.lowercase_ascii s = "plan" -> Par_code_mode.Plan
      | Some s when String.lowercase_ascii s = "build" -> Par_code_mode.Build
      | _ -> d
    in
    let provider_val = get_s "provider" in
    let api_base_val = get_os "api_base" in
    let consents_present =
      match json |> member "memory_provider_consents" with
      | `List _ -> true
      | _ -> false
    in
    let parsed_consents =
      match json |> member "memory_provider_consents" with
      | `List items ->
        List.filter_map
          (fun item ->
             let provider =
               match item |> member "provider" |> to_string_option with
               | Some p when String.trim p <> "" -> Some (String.trim p)
               | _ -> None
             in
             let base =
               match item |> member "base" |> to_string_option with
               | Some b -> normalize_base b
               | None -> ""
             in
             let allow =
               match item |> member "allow" |> to_bool_option with
               | Some b -> Some b
               | None -> None
             in
             match provider, allow with
             | Some p, Some a ->
               Some { consent_provider = p; consent_base = base;
                      consent_allow = a }
             | _ -> None)
          items
      | _ -> []
    in
    let parsed_embedding_consents =
      match json |> member "memory_embedding_consents" with
      | `List items ->
        List.filter_map
          (fun item ->
             let provider =
               match item |> member "provider" |> to_string_option with
               | Some p when String.trim p <> "" -> Some (String.trim p)
               | _ -> None
             in
             let base =
               match item |> member "base" |> to_string_option with
               | Some b -> normalize_base b
               | None -> ""
             in
             match
               provider,
               item |> member "allow" |> to_bool_option
             with
             | Some p, Some a ->
               Some
                 { consent_provider = p; consent_base = base;
                   consent_allow = a }
             | _ -> None)
          items
      | _ -> []
    in
    let embedding_headers =
      match json |> member "embedding_headers" with
      | `Assoc fields ->
        List.filter_map
          (fun (name, value) ->
             match value with
             | `String v when String.trim name <> "" -> Some (name, v)
             | _ -> None)
          fields
      | _ -> []
    in
    let initial_consents =
      if consents_present then parsed_consents
      else if provider_val = "" then []
      else
        let base =
          match api_base_val with
          | Some b -> normalize_base b
          | None ->
            (match Par_code_providers.find_preset provider_val with
             | Some preset -> normalize_base preset.api_base
             | None -> "")
        in
        [ { consent_provider = provider_val; consent_base = base;
            consent_allow = true } ]
    in
    Ok {
      provider = provider_val;
      api_key = get_s "api_key";
      api_base = api_base_val;
      model = get_s "model";
      models =
        (match json |> member "models" with
         | `List items -> List.filter_map Yojson.Safe.Util.to_string_option items
         | _ -> []);
      providers =
        (match json |> member "providers" with
         | `Null | `Bool _ | `Int _ | `Float _ | `String _ -> []
         | j -> Par_code_providers.profiles_of_yojson j);
      persistence = get_s "persistence";
      db_uri = get_os "db_uri";
      temperature = get_f "temperature" default.temperature;
      system_prompt =
        (let s = get_s "system_prompt" in
         if s = "" then default.system_prompt else s);
      max_iterations = get_i "max_iterations" default.max_iterations;
      planner_max_iterations = get_i "planner_max_iterations" default.planner_max_iterations;
      max_tokens = get_oi "max_tokens";
      top_p = get_of "top_p";
      parallel_tool_execution = get_b "parallel_tool_execution" default.parallel_tool_execution;
      event_retention_days = get_f "event_retention_days" default.event_retention_days;
      auto_extract = get_b "auto_extract" default.auto_extract;
      embedding_base_url = get_os "embedding_base_url";
      embedding_model = get_os "embedding_model";
      embedding_dimension =
        (match json |> member "embedding_dimension" with
         | `Int n when n > 0 -> Some n
         | _ -> None);
      embedding_api_key = get_s "embedding_api_key";
      embedding_headers;
      checkpoint_enabled = get_b "checkpoint_enabled" default.checkpoint_enabled;
      checkpoint_interval = get_i "checkpoint_interval" default.checkpoint_interval;
      context_budget_tokens = get_i "context_budget_tokens" default.context_budget_tokens;
      context_window_tokens = get_i "context_window_tokens" default.context_window_tokens;
      session_warning_tokens =
        (match json |> member "session_warning_tokens" |> to_int_option with
         | Some n when n > 0 -> Some n
         | _ -> None);
      turn_warning_tokens =
        (match json |> member "turn_warning_tokens" |> to_int_option with
         | Some n when n > 0 -> Some n
         | _ -> None);
      max_tokens_per_turn =
        (match json |> member "max_tokens_per_turn" |> to_int_option with
         | Some n when n > 0 -> Some n
         | _ -> None);
      max_total_tokens =
        (match json |> member "max_total_tokens" |> to_int_option with
         | Some n when n > 0 -> Some n
         | _ -> None);
      language =
        (match json |> member "language" with
         | `Null -> default.language
         | `String ("auto" | "en" | "zh-CN" as lang) -> lang
         | `String other ->
           failwith
             (Printf.sprintf
                "language: invalid value %S (expected auto, en, or zh-CN)"
                other)
         | _ -> failwith "language: expected a string");
      default_mode = get_mode "default_mode" default.default_mode;
      judge_enabled = get_b "judge_enabled" default.judge_enabled;
      judge_model = get_os "judge_model";
      judge_provider = get_os "judge_provider";
      judge_api_key = get_os "judge_api_key";
      judge_api_base = get_os "judge_api_base";
      goal_verify_command = get_os "goal_verify_command";
      goal_verify_timeout_seconds =
        (let v = get_f "goal_verify_timeout_seconds" default.goal_verify_timeout_seconds in
         if v > 0.0 then v else default.goal_verify_timeout_seconds);
      goal_max_steps = get_i "goal_max_steps" default.goal_max_steps;
      goal_auto_chain = get_b "goal_auto_chain" default.goal_auto_chain;
      doom_loop_threshold = get_i "doom_loop_threshold" default.doom_loop_threshold;
      doom_bash_retries =
        (let raw = json |> member "doom_bash_retries" in
         match raw with `Null ->
           let old = json |> member "doom_loop_threshold" in
           (match old with `Int n -> n | _ -> default.doom_bash_retries)
         | v -> (match Yojson.Safe.Util.to_int_option v with Some n -> n | None -> default.doom_bash_retries));
      doom_edit_matches =
        (let raw = json |> member "doom_edit_matches" in
         match raw with `Null ->
           let old = json |> member "doom_loop_threshold" in
           (match old with `Int n -> n | _ -> default.doom_edit_matches)
         | v -> (match Yojson.Safe.Util.to_int_option v with Some n -> n | None -> default.doom_edit_matches));
      doom_action_streak =
        (let raw = json |> member "doom_action_streak" in
         match raw with `Null ->
           let old = json |> member "doom_loop_threshold" in
           (match old with `Int n -> n | _ -> default.doom_action_streak)
         | v -> (match Yojson.Safe.Util.to_int_option v with Some n -> n | None -> default.doom_action_streak));
      bash_approval =
        (match json |> member "bash_approval" |> to_string_option with
         | Some s when s = "ask" || s = "auto_project" || s = "always" -> s
         | _ -> default.bash_approval);
      edit_approval =
        (match json |> member "edit_approval" |> to_string_option with
         | Some s when s = "ask" || s = "auto_project" || s = "always" -> s
         | _ -> default.edit_approval);
      tool_output_chars =
        Stdlib.max 1024 (get_i "tool_output_chars" default.tool_output_chars);
      tool_output_retention_days =
        Stdlib.max 0.
          (get_f "tool_output_retention_days"
             default.tool_output_retention_days);
      max_mode = get_b "max_mode" default.max_mode;
      max_candidates = get_i "max_candidates" default.max_candidates;
      memory_provider_consents = initial_consents;
      memory_embedding_consents = parsed_embedding_consents;
      mcp_servers =
        (match json |> member "mcp_servers" with
         | `Null -> []
         | `List items ->
           List.mapi
             (fun i item ->
                match Par.Mcp_types.server_config_of_yojson item with
                | Ok cfg -> cfg
                | Error e ->
                  failwith
                    (Printf.sprintf "mcp_servers[%d]: %s" i e))
             items
         | _ -> failwith "mcp_servers: expected an array");
      snapshot_enabled = get_b "snapshot_enabled" default.snapshot_enabled;
      verbosity =
        (let v = get_s "verbosity" in
         if v = "minimal" || v = "high" || v = "normal" then v
         else default.verbosity);
      mouse_drag =
        (let v = get_s "mouse_drag" in
         if v = "select" || v = "scroll" then v else default.mouse_drag);
      skill_sources =
        (match json |> member "skill_sources" with
         | `List items -> List.filter_map Yojson.Safe.Util.to_string_option items
         | _ -> []);
    }
  with
  | Failure msg -> Error msg
  | exn -> Error (Printexc.to_string exn)

(* v0.20.0: profiles are authoritative once present; a config without them
   (every pre-v0.20.0 file) is treated as one profile built from the legacy
   top-level fields.
   [sync_active] is the ONE direction used by load/save: the active profile wins
   and the legacy top-level fields mirror it, so a hand-edited profile is never
   overwritten by a stale top level. [mirror_to_active] is the opposite
   direction and is only used after an explicit top-level edit (merge /
   update_field) to write that field into the active profile. *)
let legacy_profile_of (cfg : config) : Par_code_providers.profile =
  Par_code_providers.legacy_profile ~provider:cfg.provider
    ~api_key:cfg.api_key ~api_base:cfg.api_base ~model:cfg.model
    ~models:cfg.models

let profiles (cfg : config) : Par_code_providers.profile list =
  if cfg.providers <> [] then cfg.providers else [ legacy_profile_of cfg ]

(* Profiles that are really stored, plus a legacy profile only when it carries
   user data. A brand-new config must not grow a phantom "openai" profile the
   moment the user picks opencode. *)
let stored_profiles (cfg : config) : Par_code_providers.profile list =
  if cfg.providers <> [] then cfg.providers
  else
    let p = legacy_profile_of cfg in
    if cfg.api_key <> "" || cfg.api_base <> None || cfg.model <> default.model
       || cfg.models <> []
    then [ p ]
    else []

let active_profile (cfg : config) : Par_code_providers.profile =
  let ps = profiles cfg in
  match Par_code_providers.find_profile ps cfg.provider with
  | Some p -> p
  | None -> List.hd ps

let embedding_endpoint (cfg : config) =
  match cfg.embedding_base_url with
  | Some base when String.trim base <> "" -> Some (String.trim base)
  | _ ->
    let p = active_profile cfg in
    (match p.api with
     | Par_code_providers.Ollama -> Some "http://localhost:11434/v1"
     | Openai ->
       (match p.api_base with
        | Some base when String.trim base <> "" -> Some (String.trim base)
        | _ -> None)
     | Anthropic -> None)

let memory_consent_for (cfg : config) (p : Par_code_providers.profile) =
  let provider = String.lowercase_ascii (String.trim p.Par_code_providers.name) in
  let base = effective_base p in
  List.find_opt
    (fun c ->
       String.lowercase_ascii (String.trim c.consent_provider) = provider
       && normalize_base c.consent_base = base)
    cfg.memory_provider_consents

let memory_allowed_for_profile (cfg : config)
    (p : Par_code_providers.profile) =
  match memory_consent_for cfg p with
  | Some c -> c.consent_allow
  | None -> true

let memory_allowed_for_active (cfg : config) =
  memory_allowed_for_profile cfg (active_profile cfg)

let active_memory_status (cfg : config) =
  let p = active_profile cfg in
  (p, effective_base p, memory_allowed_for_profile cfg p)

let set_memory_consent (cfg : config)
    (p : Par_code_providers.profile) (allow : bool) : config =
  let provider = String.trim p.Par_code_providers.name in
  let base = effective_base p in
  let kept =
    List.filter
      (fun c ->
         not
           (String.lowercase_ascii c.consent_provider
            = String.lowercase_ascii provider
            && normalize_base c.consent_base = base))
      cfg.memory_provider_consents
  in
  { cfg with
    memory_provider_consents =
      kept @ [ { consent_provider = provider; consent_base = base;
                 consent_allow = allow } ] }

let embedding_memory_consent_for (cfg : config) endpoint =
  let base = normalize_base endpoint in
  List.find_opt
    (fun c ->
       String.lowercase_ascii (String.trim c.consent_provider)
       = "embedding"
       && normalize_base c.consent_base = base)
    cfg.memory_embedding_consents

let embedding_memory_allowed (cfg : config) endpoint =
  if String.trim endpoint = "" || is_loopback_base endpoint then true
  else
    match embedding_memory_consent_for cfg endpoint with
    | Some consent -> consent.consent_allow
    | None -> false

let set_embedding_memory_consent (cfg : config) endpoint allow =
  let base = normalize_base endpoint in
  if is_loopback_base endpoint then cfg
  else
    let kept =
      List.filter
        (fun c ->
           not
             (String.lowercase_ascii (String.trim c.consent_provider) = "embedding"
              && normalize_base c.consent_base = base))
        cfg.memory_embedding_consents
    in
    { cfg with
      memory_embedding_consents =
        kept @ [ { consent_provider = "embedding"; consent_base = base;
                   consent_allow = allow } ] }

let replace_profile (ps : Par_code_providers.profile list)
    (p : Par_code_providers.profile) : Par_code_providers.profile list =
  if Option.is_some (Par_code_providers.find_profile ps p.name) then
    List.map
      (fun (q : Par_code_providers.profile) ->
         if String.lowercase_ascii q.name = String.lowercase_ascii p.name then p
         else q)
      ps
  else ps @ [ p ]

(* Profile -> legacy top-level fields. The active profile is the single source
   of truth: model/api_base/api_key/models always mirror it. *)
let sync_active (cfg : config) : config =
  let ps = profiles cfg in
  let active = active_profile cfg in
  { cfg with providers = ps; provider = active.name;
             api_base = active.api_base; api_key = active.api_key;
             model = active.model; models = active.models }

(* Top-level -> active profile. Only call this after deliberately editing a
   top-level field (CLI merge / config set); otherwise the profile would be
   clobbered by stale values. *)
let mirror_to_active (cfg : config) : config =
  let active = active_profile cfg in
  let p =
    { active with api_base = cfg.api_base; api_key = cfg.api_key;
                  model = cfg.model; models = cfg.models }
  in
  { cfg with providers = replace_profile (profiles cfg) p; provider = p.name }

let last_load_error : string option ref = ref None
let last_error () = !last_load_error

let load () : config option =
  let path = config_path () in
  if not (Sys.file_exists path) then begin
    last_load_error := None;
    None
  end
  else
    try
      let ic = open_in path in
      let n = in_channel_length ic in
      let s = Bytes.create n in
      really_input ic s 0 n;
      close_in ic;
      match of_json (Yojson.Safe.from_string (Bytes.to_string s)) with
      | Ok cfg ->
        last_load_error := None;
        (try Unix.chmod path 0o600 with Unix.Unix_error _ -> ());
        Some (sync_active cfg)
      | Error e ->
        last_load_error := Some (Printf.sprintf "%s: %s" path e);
        None
    with exn ->
      last_load_error := Some (Printf.sprintf "%s: %s" path (Printexc.to_string exn));
      None

let save (cfg : config) : unit =
  (* Atomic write: write to temp file on the same filesystem, then rename.
     Prevents readers from seeing a partially-truncated file during write —
     the race that caused config_set_test flakiness (~10% failure rate). *)
  let path = config_path () in
  let tmp = path ^ ".tmp" in
  let oc = open_out tmp in
  (try Unix.chmod tmp 0o600 with Unix.Unix_error _ -> ());
  output_string oc (Yojson.Safe.pretty_to_string ~std:true (to_json (sync_active cfg)));
  output_char oc '\n';
  close_out oc;
  Sys.rename tmp path;
  (try Unix.chmod path 0o600 with Unix.Unix_error _ -> ())

type provider_tag = [ `Openai | `Anthropic | `Ollama | `Custom of string ]

(* Select an existing profile, seed one from a built-in preset, or register an
   ad-hoc name. The top-level fields follow the chosen profile. *)
let ps_with (cfg : config) (p : Par_code_providers.profile) :
    Par_code_providers.profile list =
  let ps = stored_profiles cfg in
  if Option.is_some (Par_code_providers.find_profile ps p.name) then
    List.map
      (fun (q : Par_code_providers.profile) ->
         if String.lowercase_ascii q.name = String.lowercase_ascii p.name then p else q)
      ps
  else ps @ [ p ]

(* v0.20.0: only the active profile carries a model; [/model] writes here
   before saving so [sync_active] cannot drop the new value. *)
let set_active_model (cfg : config) (model : string) : config =
  let active = active_profile cfg in
  { cfg with providers = replace_profile (profiles cfg) { active with model };
             model }

let select_provider (cfg : config) (name : string) : config =
  let name = String.trim name in
  if name = "" then cfg
  else
    let adopt (p : Par_code_providers.profile) =
      let model =
        if p.model <> "" then p.model
        else match p.models with m :: _ -> m | [] -> ""
      in
      { cfg with providers = ps_with cfg { p with model }; provider = p.name;
                 api_key = p.api_key; api_base = p.api_base;
                 model; models = p.models }
    in
    match Par_code_providers.find_profile (profiles cfg) name with
    | Some p -> adopt p
    | None ->
      (match Par_code_providers.find_preset name with
       | Some preset ->
         (* Keys are provider-specific: never seed the new profile with the
            previous profile's credential. A blank key reads the preset's env
            variable at request time. *)
         adopt (Par_code_providers.profile_of_preset preset)
       | None ->
         adopt
           { (Par_code_providers.legacy_profile ~provider:name
                ~api_key:"" ~api_base:None ~model:"" ~models:[])
             with name = name })

(* v0.20.2: profile mutations shared by `par connect`, the config menu and
   the TUI /connect flow. All of them leave [providers] authoritative and
   mirror the active profile into the legacy top-level fields. *)
let upsert_profile (cfg : config) (p : Par_code_providers.profile) : config =
  (* Start from stored profiles, not the synthesized legacy view: connecting a
     provider on a fresh setup must not keep a ghost default profile. *)
  sync_active
    { cfg with providers = replace_profile (stored_profiles cfg) p;
               provider = p.name }

let use_profile (cfg : config) (name : string) : (config, string) result =
  match Par_code_providers.find_profile (profiles cfg) name with
  | Some p -> Ok (sync_active (select_provider cfg p.name))
  | None -> Error (Printf.sprintf "unknown provider: %s" name)

let remove_profile (cfg : config) (name : string) : (config, string) result =
  let ps = stored_profiles cfg in
  match Par_code_providers.find_profile ps name with
  | None -> Error (Printf.sprintf "unknown provider: %s" name)
  | Some p ->
    let remaining =
      List.filter
        (fun (q : Par_code_providers.profile) ->
           String.lowercase_ascii q.name <> String.lowercase_ascii p.name)
        ps
    in
    if remaining = [] then Error "cannot remove the only provider profile"
    else begin
      let active =
        if String.lowercase_ascii cfg.provider
           = String.lowercase_ascii p.name
        then (List.hd remaining).name
        else cfg.provider
      in
      Ok (sync_active { cfg with providers = remaining; provider = active })
    end

(* Create or update a named profile. Explicit arguments win; otherwise values
   come from the existing profile, then the built-in preset. *)
let with_profile (cfg : config) ~(name : string) ?api_base ?api_key ?model
    ?models () : config =
  let name = String.trim name in
  let preset = Par_code_providers.find_preset name in
  let canonical = match preset with Some p -> p.id | None -> name in
  let existing = Par_code_providers.find_profile (stored_profiles cfg) canonical in
  let base =
    match api_base with
    | Some b -> Some b
    | None ->
      (match existing with
       | Some p -> p.api_base
       | None ->
         (match preset with
          | Some p when p.api_base <> "" -> Some p.api_base
          | _ -> None))
  in
  let key =
    match api_key with
    | Some k -> k
    | None -> (match existing with Some p -> p.api_key | None -> "")
  in
  let models =
    match models with
    | Some m -> m
    | None ->
      (match existing with
       | Some p -> p.models
       | None -> (match preset with Some p -> p.models | None -> []))
  in
  let model =
    match model with
    | Some m when String.trim m <> "" -> m
    | _ ->
      (match existing with
       | Some p when p.model <> "" -> p.model
       | _ -> (match models with m :: _ -> m | [] -> ""))
  in
  let api =
    match preset with
    | Some p -> p.api
    | None ->
      (match existing with
       | Some p -> p.api
       | None -> Par_code_providers.api_of_string canonical)
  in
  let headers =
    match existing with Some p -> p.headers | None -> []
  in
  let session_header =
    match existing with
    | Some p ->
      (match p.session_header with
       | Some h -> Some h
       | None -> Par_code_providers.infer_session_header ~id:canonical base)
    | None -> Par_code_providers.infer_session_header ~id:canonical base
  in
  let p : Par_code_providers.profile =
    { name = canonical; api; api_base = base; api_key = key; models; model;
      headers; session_header }
  in
  { cfg with providers = ps_with cfg p; provider = canonical;
             api_base = base; api_key = key; models;
             model }

let model_config_for (cfg : config) ?provider (model : string) :
    Types.model_config =
  let base =
    match provider with
    | Some name ->
      (match Par_code_providers.find_profile (profiles cfg) name with
       | Some p -> p | None -> active_profile cfg)
    | None -> active_profile cfg
  in
  let model = if String.trim model = "" then base.model else model in
  Par_code_providers.model_config ~temperature:cfg.temperature
    ~max_tokens:cfg.max_tokens ~top_p:cfg.top_p base model

let to_provider_tag (cfg : config) : provider_tag =
  match (active_profile cfg).Par_code_providers.api with
  | Par_code_providers.Openai -> `Openai
  | Par_code_providers.Anthropic -> `Anthropic
  | Par_code_providers.Ollama -> `Ollama

let to_model_config (cfg : config) : Types.model_config =
  model_config_for cfg cfg.model

let to_persistence_config (cfg : config) : [ `Sqlite of string ] =
  `Sqlite (match cfg.db_uri with Some uri -> uri | None -> db_path ())

let merge
    (cfg : config)
    ?(provider = None) ?(api_key = None) ?(api_base = None)
    ?(model = None) ?(persistence = None) ?(db_uri = None)
    ?(temperature = None) ?(system_prompt = None) ?(max_iterations = None)
    ?(planner_max_iterations = None)
    ?(max_tokens = None) ?(top_p = None) ?(parallel_tool_execution = None)
    ?(event_retention_days = None) ?(auto_extract = None)
    ?(embedding_base_url = None) ?(embedding_model = None)
    ?(embedding_dimension : int option = None)
    ?(checkpoint_enabled = None) ?(checkpoint_interval = None)
    ?(context_budget_tokens = None)
    ?(context_window_tokens = None)
    ?(default_mode = None) ?(bash_approval = None)
    ?(tool_output_chars = None) ?(tool_output_retention_days = None) () =
  let merged =
    {
    provider = Option.value provider ~default:cfg.provider;
    api_key = Option.value api_key ~default:cfg.api_key;
    api_base = (match api_base with Some b -> Some b | None -> cfg.api_base);
    model = Option.value model ~default:cfg.model;
    models = cfg.models;
    providers = cfg.providers;
    persistence = Option.value persistence ~default:cfg.persistence;
    db_uri = (match db_uri with Some u -> Some u | None -> cfg.db_uri);
    temperature = Option.value temperature ~default:cfg.temperature;
    system_prompt = Option.value system_prompt ~default:cfg.system_prompt;
    max_iterations = Option.value max_iterations ~default:cfg.max_iterations;
    planner_max_iterations = Option.value planner_max_iterations ~default:cfg.planner_max_iterations;
    max_tokens = (match max_tokens with Some _ as v -> v | None -> cfg.max_tokens);
    top_p = (match top_p with Some _ as v -> v | None -> cfg.top_p);
    parallel_tool_execution = Option.value parallel_tool_execution ~default:cfg.parallel_tool_execution;
    event_retention_days = Option.value event_retention_days ~default:cfg.event_retention_days;
    auto_extract = Option.value auto_extract ~default:cfg.auto_extract;
    embedding_base_url = (match embedding_base_url with Some _ as v -> v | None -> cfg.embedding_base_url);
    embedding_model = (match embedding_model with Some _ as v -> v | None -> cfg.embedding_model);
    embedding_dimension =
      (match embedding_dimension with Some _ as v -> v | None -> cfg.embedding_dimension);
    embedding_api_key = cfg.embedding_api_key;
    embedding_headers = cfg.embedding_headers;
    checkpoint_enabled = Option.value checkpoint_enabled ~default:cfg.checkpoint_enabled;
    checkpoint_interval = Option.value checkpoint_interval ~default:cfg.checkpoint_interval;
    context_budget_tokens = Option.value context_budget_tokens ~default:cfg.context_budget_tokens;
    context_window_tokens = Option.value context_window_tokens ~default:cfg.context_window_tokens;
    session_warning_tokens = cfg.session_warning_tokens;
    turn_warning_tokens = cfg.turn_warning_tokens;
    max_tokens_per_turn = cfg.max_tokens_per_turn;
    max_total_tokens = cfg.max_total_tokens;
    language = cfg.language;
    default_mode = (match default_mode with Some m -> m | None -> cfg.default_mode);
    judge_enabled = cfg.judge_enabled;
    judge_model = cfg.judge_model;
    judge_provider = cfg.judge_provider;
    judge_api_key = cfg.judge_api_key;
    judge_api_base = cfg.judge_api_base;
    goal_verify_command = cfg.goal_verify_command;
    goal_verify_timeout_seconds = cfg.goal_verify_timeout_seconds;
    goal_max_steps = cfg.goal_max_steps;
    goal_auto_chain = cfg.goal_auto_chain;
    doom_loop_threshold = cfg.doom_loop_threshold;
    doom_bash_retries = cfg.doom_bash_retries;
    doom_edit_matches = cfg.doom_edit_matches;
    doom_action_streak = cfg.doom_action_streak;
    bash_approval = Option.value bash_approval ~default:cfg.bash_approval;
    edit_approval = cfg.edit_approval;
    tool_output_chars =
      Option.value tool_output_chars ~default:cfg.tool_output_chars;
    tool_output_retention_days =
      Option.value tool_output_retention_days
        ~default:cfg.tool_output_retention_days;
    max_mode = cfg.max_mode;
    max_candidates = cfg.max_candidates;
    memory_provider_consents = cfg.memory_provider_consents;
    memory_embedding_consents = cfg.memory_embedding_consents;
    mcp_servers = cfg.mcp_servers;
    skill_sources = cfg.skill_sources;
    snapshot_enabled = cfg.snapshot_enabled;
    verbosity = cfg.verbosity;
    mouse_drag = cfg.mouse_drag;
    } in
  let merged =
    match provider with
    | Some name when String.trim name <> "" ->
      with_profile merged ~name ?api_base ?api_key ?model ()
    | _ -> mirror_to_active merged
  in
  sync_active merged

let require_config () =
  match load () with
  | Some cfg -> cfg
  | None ->
    let ui = Par_code_ui.create_backend () in
    Par_code_ui.render_error ui
      (Printf.sprintf "No config found at %s.\nRun `par connect` first."
         (config_path ()));
    exit 1

let mask_api_key _ = "****"

(** Values printed by [show] may come from a hand-edited config file; replace
    control characters so a crafted header name or base URL cannot inject
    terminal escapes. *)
let printable_for_display s =
  String.map
    (fun c -> if Char.code c < 0x20 || Char.code c = 0x7f then '?' else c)
    s

(** Header names and values are written into the request literally by the SDK
    (`name: value\r\n`), so a value carrying CR/LF would split the request and
    inject extra headers. Reject control characters in both. *)
let header_has_control_char s =
  let n = String.length s in
  let rec go i =
    if i >= n then false
    else
      let c = Char.code s.[i] in
      (c < 0x20 || c = 0x7f) || go (i + 1)
  in
  go 0

let validate_header_pairs pairs =
  List.fold_left
    (fun acc (name, value) ->
      match acc with
      | Error _ -> acc
      | Ok () ->
        if String.trim name = "" then
          Error "header name must not be empty"
        else if header_has_control_char name then
          Error
            (Printf.sprintf "header name %S must not contain control characters"
               name)
        else if header_has_control_char value then
          Error
            (Printf.sprintf
               "value of header %S must not contain control characters" name)
        else Ok ())
    (Ok ()) pairs

(** Drop the header pairs that would be unsafe to send. Used where headers are
    read back from a config file that may have been edited by hand: the value
    is never allowed to reach the wire. *)
let safe_header_pairs pairs =
  List.filter
    (fun (name, value) ->
      String.trim name <> ""
      && not (header_has_control_char name)
      && not (header_has_control_char value))
    pairs

(** Hide URL userinfo so a credential embedded in a base URL never reaches
    `config show`. *)
let mask_url url =
  let len = String.length url in
  let rec find_sub i sub =
    let l = String.length sub in
    if i + l > len then None
    else if String.sub url i l = sub then Some i
    else find_sub (i + 1) sub
  in
  match find_sub 0 "://" with
  | None -> url
  | Some i ->
    let start = i + 3 in
    let at = String.index_from_opt url start '@' in
    let slash = String.index_from_opt url start '/' in
    (match at with
     | Some at when (match slash with Some s -> at < s | None -> true) ->
       String.sub url 0 start ^ "****@"
       ^ String.sub url (at + 1) (len - at - 1)
     | _ -> url)

let update_field ~field ~value =
  let cfg =
    match load () with
    | Some c -> c
    | None ->
      (match last_error () with
       | Some e when Sys.file_exists (config_path ()) ->
         Printf.eprintf
           "[config] refusing to overwrite an unreadable config:\n%s\n%!" e;
         exit 1
       | _ -> default)
  in
  let parse_bool v =
    match String.lowercase_ascii (String.trim v) with
    | "true" | "1" | "yes" -> true
    | "false" | "0" | "no" -> false
    | other ->
      Printf.eprintf "Invalid value for %s: expected bool (true/false/yes/no/1/0), got '%s'\n" field other;
      exit 1
  in
  let is_clear v = let v = String.trim v in v = "" || String.lowercase_ascii v = "none" in
  let updated = match String.lowercase_ascii field with
    (* ── Provider profile selection (v0.20.0) ── *)
    | "provider" -> select_provider cfg (String.trim value)
    | "api" ->
      let p = active_profile cfg in
      { cfg with providers = replace_profile (profiles cfg)
                    { p with Par_code_providers.api =
                               Par_code_providers.api_of_string value } }
    | "models" ->
      let items =
        String.split_on_char ',' value
        |> List.concat_map (fun s -> String.split_on_char ' ' s)
        |> List.map String.trim
        |> List.filter (fun s -> s <> "")
      in
      { cfg with models = items }
    (* ── Plain string ── *)
    | "api_key" -> { cfg with api_key = String.trim value }
    | "model" -> { cfg with model = String.trim value }
    | "persistence" -> { cfg with persistence = String.trim value }
    (* ── Optional string (empty/"none" → None) ── *)
    | "api_base" ->
      let v = String.trim value in
      { cfg with api_base = if is_clear v then None else Some v }
    | "db_uri" ->
      let v = String.trim value in
      { cfg with db_uri = if is_clear v then None else Some v }
    | "embedding_base_url" ->
      let v = String.trim value in
      { cfg with embedding_base_url = if is_clear v then None else Some v }
    | "embedding_model" ->
      let v = String.trim value in
      { cfg with embedding_model = if is_clear v then None else Some v }
    | "embedding_api_key" ->
      let v = String.trim value in
      { cfg with embedding_api_key = if is_clear v then "" else v }
    | "embedding_headers" ->
      let v = String.trim value in
      if is_clear v then { cfg with embedding_headers = [] }
      else
        (match (try Ok (Yojson.Safe.from_string v) with
                | Yojson.Json_error msg -> Error msg) with
         | Ok (`Assoc fields) ->
           let rec parse acc = function
             | [] -> Ok (List.rev acc)
             | (name, `String value) :: rest when String.trim name <> "" ->
               parse ((name, value) :: acc) rest
             | _ ->
               Error "expected a JSON object mapping header names to string values"
           in
           (match parse [] fields with
            | Ok embedding_headers ->
              (match validate_header_pairs embedding_headers with
               | Ok () -> { cfg with embedding_headers }
               | Error msg ->
                 Printf.eprintf
                   "Invalid value for embedding_headers: %s\n" msg;
                 exit 1)
            | Error msg ->
              Printf.eprintf "Invalid value for embedding_headers: %s\n" msg;
              exit 1)
         | Ok _ ->
           Printf.eprintf
             "Invalid value for embedding_headers: expected a JSON object\n";
           exit 1
         | Error msg ->
           Printf.eprintf
             "Invalid value for embedding_headers: invalid JSON (%s)\n" msg;
           exit 1)
    (* ── Required float ── *)
    | "temperature" ->
      (match float_of_string_opt (String.trim value) with
       | Some f -> { cfg with temperature = f }
       | None ->
         Printf.eprintf "Invalid value for temperature: expected float, got '%s'\n" value;
         exit 1)
    | "event_retention_days" ->
      (match float_of_string_opt (String.trim value) with
       | Some f -> { cfg with event_retention_days = f }
       | None ->
         Printf.eprintf "Invalid value for event_retention_days: expected float, got '%s'\n" value;
         exit 1)
    (* ── Optional float ── *)
    | "top_p" ->
      if is_clear value then { cfg with top_p = None }
      else (match float_of_string_opt (String.trim value) with
        | Some f -> { cfg with top_p = Some f }
        | None ->
          Printf.eprintf "Invalid value for top_p: expected float, got '%s'\n" value;
          exit 1)
    (* ── Required int (with validation) ── *)
    | "max_iterations" ->
      (match int_of_string_opt (String.trim value) with
       | Some n when n > 0 -> { cfg with max_iterations = n }
       | Some _ ->
         Printf.eprintf "Invalid value for max_iterations: must be > 0, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for max_iterations: expected int, got '%s'\n" value;
          exit 1)
    | "planner_max_iterations" ->
      (match int_of_string_opt (String.trim value) with
       | Some n when n > 0 -> { cfg with planner_max_iterations = n }
       | Some _ ->
         Printf.eprintf "Invalid value for planner_max_iterations: must be > 0, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for planner_max_iterations: expected int, got '%s'\n" value;
         exit 1)
    | "embedding_dimension" ->
      if is_clear value then { cfg with embedding_dimension = None }
      else (match int_of_string_opt (String.trim value) with
       | Some n when n > 0 -> { cfg with embedding_dimension = Some n }
       | Some _ ->
         Printf.eprintf "Invalid value for embedding_dimension: must be > 0, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for embedding_dimension: expected int, got '%s'\n" value;
         exit 1)
    | "checkpoint_interval" ->
      (match int_of_string_opt (String.trim value) with
       | Some n when n >= 1 -> { cfg with checkpoint_interval = n }
       | Some _ ->
         Printf.eprintf "Invalid value for checkpoint_interval: must be >= 1, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for checkpoint_interval: expected int, got '%s'\n" value;
         exit 1)
    | "context_budget_tokens" ->
      (match int_of_string_opt (String.trim value) with
       | Some n when n >= 1000 -> { cfg with context_budget_tokens = n }
       | Some _ ->
         Printf.eprintf "Invalid value for context_budget_tokens: must be >= 1000, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for context_budget_tokens: expected int, got '%s'\n" value;
         exit 1)
    | "context_window_tokens" ->
      (match int_of_string_opt (String.trim value) with
       | Some n when n >= 1000 -> { cfg with context_window_tokens = n }
       | Some _ ->
         Printf.eprintf "Invalid value for context_window_tokens: must be >= 1000, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for context_window_tokens: expected int, got '%s'\n" value;
         exit 1)
    | "session_warning_tokens" ->
      if is_clear value then { cfg with session_warning_tokens = None }
      else (match int_of_string_opt (String.trim value) with
        | Some n when n > 0 -> { cfg with session_warning_tokens = Some n }
        | Some _ ->
          Printf.eprintf "Invalid value for session_warning_tokens: must be > 0, got '%s'\n" value;
          exit 1
        | None ->
          Printf.eprintf "Invalid value for session_warning_tokens: expected int, got '%s'\n" value;
          exit 1)
    | "turn_warning_tokens" ->
      if is_clear value then { cfg with turn_warning_tokens = None }
      else (match int_of_string_opt (String.trim value) with
        | Some n when n > 0 -> { cfg with turn_warning_tokens = Some n }
        | Some _ ->
          Printf.eprintf "Invalid value for turn_warning_tokens: must be > 0, got '%s'\n" value;
          exit 1
        | None ->
          Printf.eprintf "Invalid value for turn_warning_tokens: expected int, got '%s'\n" value;
          exit 1)
    | "max_tokens_per_turn" ->
      if is_clear value then { cfg with max_tokens_per_turn = None }
      else (match int_of_string_opt (String.trim value) with
        | Some n when n > 0 -> { cfg with max_tokens_per_turn = Some n }
        | Some _ ->
          Printf.eprintf
            "Invalid value for max_tokens_per_turn: must be > 0, got '%s'\n"
            value;
          exit 1
        | None ->
          Printf.eprintf
            "Invalid value for max_tokens_per_turn: expected int, got '%s'\n"
            value;
          exit 1)
    | "max_total_tokens" ->
      if is_clear value then { cfg with max_total_tokens = None }
      else (match int_of_string_opt (String.trim value) with
        | Some n when n > 0 -> { cfg with max_total_tokens = Some n }
        | Some _ ->
          Printf.eprintf
            "Invalid value for max_total_tokens: must be > 0, got '%s'\n"
            value;
          exit 1
        | None ->
          Printf.eprintf
            "Invalid value for max_total_tokens: expected int, got '%s'\n"
            value;
          exit 1)
    | "language" ->
      (match String.trim value with
       | ("auto" | "en" | "zh-CN" as lang) -> { cfg with language = lang }
       | other ->
         Printf.eprintf "Invalid value for language: expected auto|en|zh-CN, got '%s'\n" other;
         exit 1)
    (* ── Optional int ── *)
    | "max_tokens" ->
      if is_clear value then { cfg with max_tokens = None }
      else (match int_of_string_opt (String.trim value) with
        | Some n when n > 0 -> { cfg with max_tokens = Some n }
        | Some _ ->
          Printf.eprintf "Invalid value for max_tokens: must be > 0, got '%s'\n" value;
          exit 1
        | None ->
          Printf.eprintf "Invalid value for max_tokens: expected int, got '%s'\n" value;
          exit 1)
    (* ── Bool ── *)
    | "parallel_tool_execution" -> { cfg with parallel_tool_execution = parse_bool value }
    | "auto_extract" -> { cfg with auto_extract = parse_bool value }
    | "checkpoint_enabled" -> { cfg with checkpoint_enabled = parse_bool value }
    | "judge_enabled" -> { cfg with judge_enabled = parse_bool value }
    | "goal_auto_chain" -> { cfg with goal_auto_chain = parse_bool value }
    (* ── Optional string ── *)
    | "judge_model" ->
      let v = String.trim value in
      { cfg with judge_model = if is_clear v then None else Some v }
    | "judge_provider" ->
      let v = String.trim value in
      { cfg with judge_provider = if is_clear v then None else Some v }
    | "judge_api_key" ->
      let v = String.trim value in
      { cfg with judge_api_key = if is_clear v then None else Some v }
    | "judge_api_base" ->
      let v = String.trim value in
      { cfg with judge_api_base = if is_clear v then None else Some v }
    | "goal_verify_command" ->
      let v = String.trim value in
      { cfg with goal_verify_command = if is_clear v then None else Some v }
    | "goal_verify_timeout_seconds" ->
      (match float_of_string_opt (String.trim value) with
       | Some f when f > 0.0 -> { cfg with goal_verify_timeout_seconds = f }
       | Some _ ->
         Printf.eprintf "Invalid value for goal_verify_timeout_seconds: must be > 0, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for goal_verify_timeout_seconds: expected float, got '%s'\n" value;
         exit 1)
    (* ── Required int with validation ── *)
    | "goal_max_steps" ->
      (match int_of_string_opt (String.trim value) with
       | Some n when n > 0 -> { cfg with goal_max_steps = n }
       | Some _ ->
         Printf.eprintf "Invalid value for goal_max_steps: must be > 0, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for goal_max_steps: expected int, got '%s'\n" value;
         exit 1)
    | "doom_loop_threshold" ->
      Printf.eprintf "doom_loop_threshold is deprecated. Use doom_bash_retries, doom_edit_matches, doom_action_streak.\n";
      (match int_of_string_opt (String.trim value) with
       | Some n when n >= 1 ->
         { cfg with doom_loop_threshold = n; doom_bash_retries = n; doom_edit_matches = n; doom_action_streak = n }
       | Some _ ->
         Printf.eprintf "Invalid value for doom_loop_threshold: must be >= 1, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for doom_loop_threshold: expected int, got '%s'\n" value;
         exit 1)
    | "doom_bash_retries" ->
      (match int_of_string_opt (String.trim value) with
       | Some n when n >= 1 -> { cfg with doom_bash_retries = n }
       | Some _ ->
         Printf.eprintf "Invalid value for doom_bash_retries: must be >= 1, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for doom_bash_retries: expected int, got '%s'\n" value;
         exit 1)
    | "doom_edit_matches" ->
      (match int_of_string_opt (String.trim value) with
       | Some n when n >= 1 -> { cfg with doom_edit_matches = n }
       | Some _ ->
         Printf.eprintf "Invalid value for doom_edit_matches: must be >= 1, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for doom_edit_matches: expected int, got '%s'\n" value;
         exit 1)
    | "doom_action_streak" ->
      (match int_of_string_opt (String.trim value) with
       | Some n when n >= 1 -> { cfg with doom_action_streak = n }
       | Some _ ->
         Printf.eprintf "Invalid value for doom_action_streak: must be >= 1, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for doom_action_streak: expected int, got '%s'\n" value;
         exit 1)
    (* ── Enum ── *)
    | "default_mode" ->
      (match String.lowercase_ascii (String.trim value) with
       | "plan" -> { cfg with default_mode = Par_code_mode.Plan }
       | "build" -> { cfg with default_mode = Par_code_mode.Build }
       | other ->
         Printf.eprintf "Invalid mode '%s'. Use 'plan' or 'build'.\n" other;
         exit 1)
    | "bash_approval" ->
      (match String.lowercase_ascii (String.trim value) with
       | "ask" | "auto_project" | "always" as v -> { cfg with bash_approval = v }
       | other ->
         Printf.eprintf "Invalid bash_approval '%s'. Use 'ask', 'auto_project', or 'always'.\n" other;
         exit 1)
    | "edit_approval" ->
      (match String.lowercase_ascii (String.trim value) with
       | "ask" | "auto_project" | "always" as v -> { cfg with edit_approval = v }
       | other ->
         Printf.eprintf "Invalid edit_approval '%s'. Use 'ask', 'auto_project', or 'always'.\n" other;
         exit 1)
    | "tool_output_chars" ->
      (match int_of_string_opt (String.trim value) with
       | Some n when n >= 1024 && n <= 1_000_000 -> { cfg with tool_output_chars = n }
       | Some _ ->
         Printf.eprintf "Invalid value for tool_output_chars: must be 1024..1000000, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for tool_output_chars: expected int, got '%s'\n" value;
         exit 1)
    | "tool_output_retention_days" ->
      (match float_of_string_opt (String.trim value) with
       | Some f when f >= 0. -> { cfg with tool_output_retention_days = f }
       | Some _ ->
         Printf.eprintf "Invalid value for tool_output_retention_days: must be >= 0, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for tool_output_retention_days: expected float, got '%s'\n" value;
         exit 1)
    | "max_mode" -> { cfg with max_mode = parse_bool value }
    | "snapshot_enabled" -> { cfg with snapshot_enabled = parse_bool value }
    | "verbosity" ->
      (match String.lowercase_ascii (String.trim value) with
       | "minimal" -> { cfg with verbosity = "minimal" }
       | "normal" -> { cfg with verbosity = "normal" }
       | "high" -> { cfg with verbosity = "high" }
       | other ->
         Printf.eprintf
           "Invalid value for verbosity: expected minimal|normal|high, got '%s'\n"
           other;
         exit 1)
    | "mouse_drag" ->
      (match String.lowercase_ascii (String.trim value) with
       | "select" -> { cfg with mouse_drag = "select" }
       | "scroll" -> { cfg with mouse_drag = "scroll" }
       | other ->
         Printf.eprintf
           "Invalid value for mouse_drag: expected select|scroll, got '%s'\n"
           other;
         exit 1)
    | "max_candidates" ->
      (match int_of_string_opt (String.trim value) with
       | Some n when n >= 2 && n <= 5 -> { cfg with max_candidates = n }
       | Some _ ->
         Printf.eprintf "Invalid value for max_candidates: must be between 2 and 5, got '%s'\n" value;
         exit 1
       | None ->
         Printf.eprintf "Invalid value for max_candidates: expected int, got '%s'\n" value;
         exit 1)
    (* ── Excluded ── *)
    | "system_prompt" ->
      Printf.eprintf "system_prompt is multiline; edit %s directly instead.\n" (config_path ());
      exit 1
    (* ── Unknown ── *)
    | other ->
      Printf.eprintf "Unknown config field '%s'.\n" other;
      Printf.eprintf "Supported fields:\n";
      List.iter (fun f -> Printf.eprintf "  %s\n" f)
        [ "api_base"; "api_key"; "auto_extract";
          "api";
          "bash_approval";
          "edit_approval";
          "tool_output_chars"; "tool_output_retention_days";
          "checkpoint_enabled"; "checkpoint_interval";
          "context_budget_tokens"; "context_window_tokens"; "db_uri"; "default_mode";
          "doom_action_streak"; "doom_bash_retries"; "doom_edit_matches";
          "embedding_base_url"; "embedding_dimension"; "embedding_model";
          "embedding_api_key"; "embedding_headers";
          "event_retention_days";
          "goal_auto_chain"; "goal_max_steps"; "goal_verify_command";
          "goal_verify_timeout_seconds";
          "judge_api_base"; "judge_api_key";
          "judge_enabled"; "judge_model"; "judge_provider";
          "max_iterations"; "max_tokens"; "model"; "models";
          "parallel_tool_execution"; "persistence"; "planner_max_iterations";
          "provider"; "snapshot_enabled"; "verbosity"; "mouse_drag";
          "language"; "session_warning_tokens"; "turn_warning_tokens";
          "max_tokens_per_turn"; "max_total_tokens";
          "system_prompt"; "temperature"; "top_p" ];
      exit 1
  in
  let updated = mirror_to_active updated in
  let synced = sync_active updated in
  save synced;
  synced

(* v0.20.2: short status for `par config show` and `par config`'s menu. The
   full 40-field dump stays available behind `--all`/`show`. *)
let summary_lines (cfg : config) : string list =
  let active = active_profile cfg in
  let key =
    if active.api_key = "" then "<env or unset>" else "****"
  in
  let base =
    match active.api_base with
    | Some b -> mask_url b
    | None -> "<default>"
  in
  let rows =
    List.map
      (fun (p : Par_code_providers.profile) ->
         let mark =
           if String.lowercase_ascii p.name
              = String.lowercase_ascii active.name
           then "*" else " "
         in
         Printf.sprintf "  %s %-16s %-9s %s%s" mark p.name
           (Par_code_providers.string_of_api p.api)
           (match p.api_base with Some b -> mask_url b | None -> "<default>")
           (match p.session_header with
            | Some h -> "  session=" ^ h
            | None -> ""))
      (profiles cfg)
  in
  [ Printf.sprintf "provider: %s" active.name;
    Printf.sprintf "model:    %s" cfg.model;
    Printf.sprintf "api_base: %s" base;
    Printf.sprintf "api_key:  %s" key;
    Printf.sprintf "providers: %d" (List.length (profiles cfg));
    "" ] @ rows

let show_summary ?(ui=Par_code_ui.create_backend ()) (cfg : config) =
  List.iter
    (fun line -> Par_code_ui.render_line ui (Par_code_ui.text line))
    (summary_lines cfg)

let show ?(ui=Par_code_ui.create_backend ()) (cfg : config) =
  let open Par_code_ui in
  let line label value =
    textf "  %-24s %s" label (printable_for_display value)
  in
  let image = vcat [
    text "par-code configuration:";
    line "provider:" cfg.provider;
    line "api_key:" (mask_api_key cfg.api_key);
    line "api_base:" (match cfg.api_base with Some s -> mask_url s | None -> "<default>");
    line "model:" cfg.model;
    line "models:" (String.concat ", " cfg.models);
    line "providers:" (Printf.sprintf "%d configured" (List.length (profiles cfg)));
    (match cfg.providers with
     | [] -> empty
     | ps ->
       vcat (List.map (fun (p : Par_code_providers.profile) ->
           let active =
             String.lowercase_ascii p.name
             = String.lowercase_ascii (active_profile cfg).name in
           let base =
             match p.api_base with Some s -> mask_url s | None -> "<default>" in
           let extra =
             (match p.session_header with
              | Some h -> "  session=" ^ h
              | None -> "")
             ^ (if p.headers = [] then ""
                else
                  "  headers="
                  ^ String.concat ","
                      (List.map (fun (k, _) -> k) p.headers))
           in
           textf "  %s%-18s %-9s %s  key=%s  models=%s%s"
             (if active then "* " else "  ") p.name
             (Par_code_providers.string_of_api p.api) base
             (if p.api_key = "" then "<env>" else mask_api_key p.api_key)
             (if p.models = [] then "<listed>" else String.concat "," p.models)
             extra)
           ps));
    line "persistence:" cfg.persistence;
    line "db_uri:" (match cfg.db_uri with Some s -> mask_url s | None -> "<default>");
    line "temperature:" (Printf.sprintf "%.2f" cfg.temperature);
    line "max_iterations:" (string_of_int cfg.max_iterations);
    line "planner_max_iterations:" (string_of_int cfg.planner_max_iterations);
    line "max_tokens:" (match cfg.max_tokens with Some n -> string_of_int n | None -> "<unlimited>");
    line "top_p:" (match cfg.top_p with Some f -> Printf.sprintf "%.4f" f | None -> "<default>");
    line "parallel_tool_execution:" (string_of_bool cfg.parallel_tool_execution);
    line "event_retention_days:" (Printf.sprintf "%.1f" cfg.event_retention_days);
    line "auto_extract:" (string_of_bool cfg.auto_extract);
    line "embedding_base_url:" (match cfg.embedding_base_url with Some s -> mask_url s | None -> "<default>");
    line "embedding_model:" (match cfg.embedding_model with Some s -> s | None -> "<default>");
    line "embedding_dimension:"
      (match cfg.embedding_dimension with Some n -> string_of_int n | None -> "<auto>");
    line "embedding_api_key:" (mask_api_key cfg.embedding_api_key);
    line "embedding_headers:"
      (if cfg.embedding_headers = [] then "<none>"
       else String.concat ", " (List.map fst cfg.embedding_headers));
    line "checkpoint_enabled:" (string_of_bool cfg.checkpoint_enabled);
    line "checkpoint_interval:" (string_of_int cfg.checkpoint_interval);
    line "context_budget_tokens:" (string_of_int cfg.context_budget_tokens);
    line "context_window_tokens:" (string_of_int cfg.context_window_tokens);
    line "session_warning_tokens:"
      (match cfg.session_warning_tokens with Some n -> string_of_int n | None -> "<none>");
    line "turn_warning_tokens:"
      (match cfg.turn_warning_tokens with Some n -> string_of_int n | None -> "<none>");
    line "max_tokens_per_turn:"
      (match cfg.max_tokens_per_turn with Some n -> string_of_int n | None -> "<none>");
    line "max_total_tokens:"
      (match cfg.max_total_tokens with Some n -> string_of_int n | None -> "<none>");
    line "language:" cfg.language;
    line "default_mode:" (Par_code_mode.label cfg.default_mode);
    line "system_prompt:" (if cfg.system_prompt = default.system_prompt then "<default>" else "<custom>");
    line "judge_enabled:" (string_of_bool cfg.judge_enabled);
    line "judge_model:" (match cfg.judge_model with Some s -> s | None -> "<inherit>");
    line "judge_provider:" (match cfg.judge_provider with Some s -> s | None -> "<inherit>");
    line "judge_api_key:" (match cfg.judge_api_key with Some k -> mask_api_key k | None -> "<inherit>");
    line "judge_api_base:" (match cfg.judge_api_base with Some s -> mask_url s | None -> "<inherit>");
    line "goal_verify_command:" (match cfg.goal_verify_command with Some s -> s | None -> "<none>");
    line "goal_verify_timeout_seconds:"
      (Printf.sprintf "%.1f" cfg.goal_verify_timeout_seconds);
    line "goal_max_steps:" (string_of_int cfg.goal_max_steps);
    line "goal_auto_chain:" (string_of_bool cfg.goal_auto_chain);
    line "doom_bash_retries:" (string_of_int cfg.doom_bash_retries);
    line "doom_edit_matches:" (string_of_int cfg.doom_edit_matches);
    line "doom_action_streak:" (string_of_int cfg.doom_action_streak);
    line "bash_approval:" cfg.bash_approval;
    line "edit_approval:" cfg.edit_approval;
    line "tool_output_chars:" (string_of_int cfg.tool_output_chars);
    line "tool_output_retention_days:"
      (Printf.sprintf "%.1f" cfg.tool_output_retention_days);
    line "max_mode:" (string_of_bool cfg.max_mode);
    line "max_candidates:" (string_of_int cfg.max_candidates);
    line "memory_provider_consents:"
      (Printf.sprintf "%d endpoint(s)" (List.length cfg.memory_provider_consents));
    line "memory_embedding_consents:"
      (Printf.sprintf "%d endpoint(s)"
         (List.length cfg.memory_embedding_consents));
    line "snapshot_enabled:" (string_of_bool cfg.snapshot_enabled);
    line "verbosity:" cfg.verbosity;
    line "mouse_drag:" cfg.mouse_drag;
  ] in
  render_line ui image
