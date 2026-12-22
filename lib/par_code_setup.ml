(* par_code_setup.ml — Runtime bootstrap layer (方案 C).
 *
 * Encapsulates PAR SDK wiring: persistence, LLM/embedding services, runtime
 * creation, builtin-tool registration, bash-tool install, agent registration.
 * bin/main.ml calls [setup_runtime] instead of duplicating PAR's bin/main.ml.
 *
 * Retirement condition: if PAR exposes a public bootstrap library, migrate
 * this module to delegate to it. *)

open Par

(* PAR's bash tool runs an argv array directly, with no shell, and its policy
   rejects command substitution before the command runs. The model does not
   know that from the tool schema, so it keeps writing `bash -lc "$(...)"` and
   burning turns on calls that can only be refused; every turn carries this
   short contract as a system-prompt appendix. *)
let bash_tool_contract =
  "## Bash tool\n\n\
   The `bash` tool runs an argv array directly, with no shell. Do not wrap \
   commands in `sh -c` or `bash -lc`, and do not use `$(...)`, backticks, \
   `eval`, pipes or redirection: the tool's policy rejects those calls before \
   anything runs. One command per call; use read/write/edit/grep for file work. \
   The default timeout is 30 s — pass a larger `timeout` (seconds, up to 600) \
   for builds and test runs."

let ui = lazy (Par_code_ui.create_backend ())let ui_render_error msg = Par_code_ui.render_error (Lazy.force ui) msg
let ui_render_warning msg = Par_code_ui.render_warning (Lazy.force ui) msg
let ui_render_notice msg = Par_code_ui.render_notice (Lazy.force ui) msg
let ui_render msg = Par_code_ui.render (Lazy.force ui) msg

(* v0.5.5 P1 #6: strip <think>...</think> and <reasoning>...</reasoning> tags
   from LLM responses for models that inline chain-of-thought in [text]
   (rather than emitting the separate [reasoning_content] field added in
   PAR SDK 0.8.3). Constructed here in par-code because PAR SDK 0.8.3 ships
   the middleware but does not yet re-export it via the public [Par] facade.
   Retirement: replace with [Par.Think_tag_strip.create ()] when PAR SDK
   exposes it. *)
let think_tag_strip_middleware : Types.middleware_hook =
  let open Par in
  {
    Types.name = "think_tag_strip";
    on_before_llm = None;
    on_after_llm = Some (fun resp ->
      match resp.Types.text with
      | Some text ->
        let stripped = Json_extract.strip_think_tags text in
        if stripped = text then None
        else Some { resp with Types.text = Some stripped }
      | None -> None);
    on_before_tool = None;
    on_after_tool = None;
    on_error = None;
  }

let contains_ci ~needle haystack =
  let haystack = String.lowercase_ascii haystack in
  let needle = String.lowercase_ascii needle in
  let hl = String.length haystack and nl = String.length needle in
  let rec go i =
    if nl = 0 then true
    else if i + nl > hl then false
    else if String.sub haystack i nl = needle then true
    else go (i + 1)
  in
  go 0

let error_to_string (e : Types.error_category) =
  match e with
  | Types.Timeout ->
    "Provider request timed out. Check the network and retry."
  | Types.Invalid_input s
    when contains_ci ~needle:"api key" s
         || contains_ci ~needle:"unauthorized" s ->
    "Authentication rejected. Check or update the API key with /connect."
  | Types.Invalid_input s
    when contains_ci ~needle:"model" s
         && (contains_ci ~needle:"not found" s
             || contains_ci ~needle:"unknown" s
             || contains_ci ~needle:"does not exist" s) ->
    "The selected model was rejected. Use /model or /connect to choose another."
  | Types.Invalid_input s when Par_code_image.is_vision_error s ->
    "This model did not accept the image input. Remove the image or switch to a vision-capable model."
  | Types.Invalid_input s -> Printf.sprintf "Invalid input: %s" s
  | Types.External_failure s when Par_code_image.is_vision_error s ->
    "This model did not accept the image input. Remove the image or switch to a vision-capable model."
  | Types.External_failure s
    when contains_ci ~needle:"network" s
         || contains_ci ~needle:"connection" s
         || contains_ci ~needle:"dns" s
         || contains_ci ~needle:"refused" s
         || contains_ci ~needle:"tls" s ->
    "Cannot reach the provider endpoint. Check the API base and network connection."
  | Types.External_failure s -> Printf.sprintf "Provider request failed: %s" s
  | Types.Rate_limited ->
    "Provider rate limit reached. Wait and retry, or check your provider account."
  | Types.Quota_exceeded rejection ->
    Par_code_error.quota_rejection_to_string rejection
  | Types.Permission_denied s
    when contains_ci ~needle:"api key" s
         || contains_ci ~needle:"unauthorized" s
         || contains_ci ~needle:"401" s
         || contains_ci ~needle:"authentication" s
         || contains_ci ~needle:"forbidden" s ->
    "Authentication failed. Check or update the API key with /connect."
  | Types.Permission_denied s -> Printf.sprintf "Permission denied: %s" s
  | Types.Internal s -> Printf.sprintf "Internal error: %s" s
  | Types.Embedding_unsupported -> "Embedding unsupported"
  | Types.Cancelled Types.User_cancelled -> "Cancelled by user"
  | Types.Cancelled (Types.Guard_cancelled reason) -> Printf.sprintf "Cancelled by guard: %s" reason

let ensure_rng () = Mirage_crypto_rng_unix.use_default ()

(* The REPL needs a clock to pace a progress poller while [/flow run] blocks. *)
let clock_ref : _ Eio.Time.clock option ref = ref None
(* Eio capabilities only exist inside [setup_runtime]; the REPL's cooperative
   snapshot needs the process manager and a switch, so keep [env] too. *)
let env_ref : Eio_unix.Stdenv.base option ref = ref None
let env () = !env_ref
(* The REPL's !--command passthrough needs the runtime's process manager and
   working directory, both of which only exist inside [setup_runtime]; the
   closure is registered there so callers do not have to carry Eio types. *)
let run_shell_ref : (string list -> (int * string * string) option) option ref =
  ref None

(* v0.18.8: the streaming flavour — stdout/stderr line callbacks and a cancel
   probe — for the REPL's [!command] passthrough. *)
type shell_stream_result = int * string * string * bool

let run_shell_stream_ref :
    (string list ->
     on_line:([ `Stdout | `Stderr ] -> string -> unit) ->
     cancelled:(unit -> bool) ->
     shell_stream_result option)
    option
    ref =
  ref None

let run_shell (argv : string list) : (int * string * string) option =
  match !run_shell_ref with Some f -> f argv | None -> None

let run_shell_stream (argv : string list)
    ~(on_line : [ `Stdout | `Stderr ] -> string -> unit)
    ~(cancelled : unit -> bool) : shell_stream_result option =
  match !run_shell_stream_ref with
  | Some f -> f argv ~on_line ~cancelled
  | None ->
    (match !run_shell_ref with
     | Some f ->
       (match f argv with
        | Some (code, out, err) -> Some (code, out, err, false)
        | None -> None)
     | None -> None)
let clock () = !clock_ref

let make_persistence_service (cfg : Par_code_config.config) =
  let (`Sqlite path) = Par_code_config.to_persistence_config cfg in
  let retention = cfg.Par_code_config.event_retention_days *. 24. *. 60. *. 60. in
  match Sqlite_persistence.create ~retention_ttl:retention path with
  | Error e ->
    ui_render_error (Printf.sprintf "Error opening SQLite database (%s): %s" path (error_to_string e));
    exit 1
  | Ok t ->
    (* The pre-SDK conversation FTS is dead weight now that the store owns
       search; drop it on every open so any entry point cleans it up. *)
    Par_code_memory.drop_legacy_conversation_fts (Sqlite_persistence.raw_sqlite3_db t);
    { Types.
      save_events_fn = (fun ?scope events -> Sqlite_persistence.save_events ?scope t events);
      load_events_fn = (fun task_id -> Sqlite_persistence.load_events t task_id);
      load_events_by_session_fn = (fun ?scope sid -> Sqlite_persistence.load_events_by_session ?scope t sid);
      load_sessions_fn = (fun ?scope limit -> Sqlite_persistence.load_sessions ?scope t limit);
      delete_session_fn = (fun sid -> Sqlite_persistence.delete_session t sid);
      save_task_state_fn = (fun ts -> Sqlite_persistence.save_task_state t ts);
      load_task_state_fn = (fun task_id -> Sqlite_persistence.load_task_state t task_id);
      save_workflow_state_fn = (fun id status ckpt -> Sqlite_persistence.save_workflow_state t id status ckpt);
      load_workflow_state_fn = (fun id -> Sqlite_persistence.load_workflow_state t id);
      load_recoverable_runs_fn = (fun () -> Sqlite_persistence.load_recoverable_runs t);
      save_workflow_def_fn = (fun id def -> Sqlite_persistence.save_workflow_def t id def);
      load_all_workflow_defs_fn = (fun () -> Sqlite_persistence.load_all_workflow_defs t);
      create_workflow_store_fn = (fun store ->
        Sqlite_persistence.create_workflow_store t store);
      commit_workflow_store_fn = (fun ~expected_fencing_token store ->
        Sqlite_persistence.commit_workflow_store t
          ~expected_fencing_token store);
      load_workflow_store_fn = (fun id ->
        Sqlite_persistence.load_workflow_store t id);
      list_workflow_stores_fn = (fun () ->
        Sqlite_persistence.list_workflow_stores t);
      append_workflow_command_fn = (fun command ->
        Sqlite_persistence.append_workflow_command t command);
      append_workflow_inbox_event_fn = (fun event ->
        Sqlite_persistence.append_workflow_inbox_event t event);
      claim_workflow_lease_fn = (fun ~instance_id ~owner ~pid ~ttl ->
        Sqlite_persistence.claim_workflow_lease t ~instance_id ~owner ~pid
          ~ttl);
      release_workflow_lease_fn = (fun ~instance_id ~owner ->
        Sqlite_persistence.release_workflow_lease t ~instance_id ~owner);
      save_conversation_fn = (fun ?scope sid conv -> Sqlite_persistence.save_conversation ?scope t sid conv);
      load_conversation_fn = (fun sid -> Sqlite_persistence.load_conversation t sid);
      load_conversations_fn = (fun ?scope limit -> Sqlite_persistence.load_conversations ?scope t limit);
      search_conversation_history_fn = (fun ?scope ?session_id ?limit query ->
        Sqlite_persistence.search_conversation_history ?scope ?session_id ?limit t query);
      reindex_conversation_search_fn = (fun ?scope () ->
        Sqlite_persistence.reindex_conversation_search ?scope t);
      load_tool_result_fn = (fun session_id tool_call_id ->
        Sqlite_persistence.load_tool_result t session_id tool_call_id);
       load_most_recent_conversation_fn = (fun ?scope () -> Sqlite_persistence.load_most_recent_conversation ?scope t);
      save_pending_approval_fn = (fun ~run_id ~agent_id ~payload ~expires_at ->
        Sqlite_persistence.save_pending_approval t ~run_id ~agent_id ~payload ~expires_at);
      load_pending_approval_fn = (fun ~run_id ->
        Sqlite_persistence.load_pending_approval t ~run_id);
      delete_pending_approval_fn = (fun ~run_id ->
        Sqlite_persistence.delete_pending_approval t ~run_id);
      (* PAR 0.16 durable-invoke surface: checkpoints while a run is in flight
         and the cross-runtime lease that keeps two runtimes off one row. *)
      save_invoke_checkpoint_fn = (fun ckpt ->
        Sqlite_persistence.save_invoke_checkpoint t ckpt);
      load_invoke_checkpoint_fn = (fun id ->
        Sqlite_persistence.load_invoke_checkpoint t id);
      list_invoke_checkpoints_fn = (fun () ->
        Sqlite_persistence.list_invoke_checkpoints t);
      delete_invoke_checkpoint_fn = (fun id ->
        Sqlite_persistence.delete_invoke_checkpoint t id);
      delete_invoke_state_fn =
        (fun ~invoke_id ?approval_run_id ?lease_owner () ->
          Sqlite_persistence.delete_invoke_state t ~invoke_id ?approval_run_id
            ?lease_owner ());
      claim_invoke_lease_fn = (fun ~invoke_id ~owner ~pid ~ttl ->
        Sqlite_persistence.claim_invoke_lease t ~invoke_id ~owner ~pid ~ttl);
      release_invoke_lease_fn = (fun ~invoke_id ~owner ->
        Sqlite_persistence.release_invoke_lease t ~invoke_id ~owner);
      list_invoke_leases_fn = (fun () -> Sqlite_persistence.list_invoke_leases t);
      close_fn = (fun () -> Sqlite_persistence.close t);
    }

let make_llm_service (tag : Par_code_config.provider_tag) api_key api_base
    (net : [< `Generic | `Unix > `Generic ] Eio.Net.ty Eio.Resource.t) =
  let open Types in
  let net_gen = (net :> [ `Generic ] Eio.Net.ty Eio.Net.t) in
  let wrap_openai ?(base_url = api_base) () =
    let cfg = Openai { api_key; base_url; organization = None; embedding_model = None; prompt_cache_key = None } in
    match Openai_provider.create cfg with
    | Error e ->
      ui_render_error (Printf.sprintf "Error creating OpenAI provider: %s" (error_to_string e));
      exit 1
    | Ok t ->
      Openai_provider.set_network t net_gen;
      (* v0.15.3: the provider builds its own complete service now, which is the
         only way to_pick up list_models (par#42). Hand-building the record is
         what silently dropped the capability. *)
      Openai_provider.to_llm_service t
  in
  match tag with
  | `Openai -> wrap_openai ()
  | `Ollama -> wrap_openai ~base_url:(Some "http://localhost:11434/v1") ()
  | `Custom _ ->
    (match api_base with
     | None ->
       ui_render_error "Error: custom provider requires --api-base";
       exit 1
     | _ -> wrap_openai ())
  | `Anthropic ->
    let cfg = Anthropic { api_key; base_url = api_base } in
    (match Anthropic_provider.create cfg with
     | Error e ->
       ui_render_error (Printf.sprintf "Error creating Anthropic provider: %s" (error_to_string e));
       exit 1
     | Ok t ->
       Anthropic_provider.set_network t net_gen;
       (* As above: the provider's own service carries list_models. *)
       Anthropic_provider.to_llm_service t)

let disabled_embedding_service () : Types.embedding_service =
  { embed_fn = (fun _msgs -> Error Types.Embedding_unsupported);
    close_fn = (fun () -> ()) }

let embedding_base_url_for (tag : Par_code_config.provider_tag)
    api_base ~embedding_base_url =
  match embedding_base_url with
  | Some u when String.trim u <> "" -> String.trim u
  | _ ->
    (match tag, api_base with
     | `Ollama, _ -> "http://localhost:11434/v1"
     | `Openai, Some b when String.trim b <> "" -> String.trim b
     | `Openai, _ -> ""
     | `Anthropic, _ | `Custom _, _ -> "")

let make_openai_embedding_service ?api_key ?(headers = []) ~base_url ~model
    ?session_header
    (net : [< `Generic | `Unix > `Generic ] Eio.Net.ty Eio.Resource.t) :
    (Types.embedding_service, string) result =
  let open Types in
  if String.trim base_url = "" then Error "embedding API base URL is empty"
  else
    let net_gen = (net :> [ `Generic ] Eio.Net.ty Eio.Net.t) in
    let api_key =
      match api_key with
      | Some key when String.trim key <> "" -> Some (String.trim key)
      | _ -> None
    in
    match
      Openai_provider.create_embedding ?api_key ~headers ~base_url
        ~model ()
    with
    | Error e -> Error (error_to_string e)
    | Ok client ->
      Openai_provider.set_network client net_gen;
      let session_id =
        Printf.sprintf "par-embed-%d-%d" (Unix.getpid ())
          (int_of_float (Unix.gettimeofday () *. 1000.))
      in
      let call f =
        match session_header with
        | Some name ->
          Par.Http_headers.with_headers [ (name, session_id) ] f
        | None -> f ()
      in
      Ok
        { embed_fn = (fun msgs -> call (fun () -> Openai_provider.embed client msgs));
          close_fn = (fun () -> Openai_provider.close client) }

(* #71: embedding support is optional memory infrastructure. Creating the
   client must never exit the process or block chat startup; callers get an
   error string and fall back to keyword-only memory search. *)
let make_embedding_service_result (tag : Par_code_config.provider_tag)
    api_key api_base ?embedding_base_url ?embedding_model
    ?(embedding_api_key = "") ?(embedding_headers = [])
    ?(profile_headers = []) ?session_header net :
    (Types.embedding_service, string) result =
  match embedding_model with
  | None -> Error "no embedding model configured"
  | Some model when String.trim model = "" -> Error "no embedding model configured"
  | Some model ->
    let explicit =
      match embedding_base_url with
      | Some base when String.trim base <> "" -> true
      | _ -> false
    in
    let base_url =
      embedding_base_url_for tag api_base ~embedding_base_url
    in
    let key = if explicit then embedding_api_key else api_key in
    let headers = if explicit then embedding_headers else profile_headers in
    let session_header = if explicit then None else session_header in
    if base_url = "" then
      Error "the active provider has no embeddings endpoint; set embedding_base_url"
    else
      make_openai_embedding_service ?api_key:(if key = "" then None else Some key)
        ~headers ~base_url ~model ?session_header net

let make_runtime_config ?embedding_provider (cfg : Par_code_config.config) =
  { Types.
    persistence = Par_code_config.to_persistence_config cfg;
    event_bus = Runtime.default_event_bus_config;
    default_quota =
      { Runtime.default_quota with
        max_tokens_per_turn = cfg.Par_code_config.max_tokens_per_turn;
        max_total_tokens = cfg.Par_code_config.max_total_tokens };
    shutdown = Runtime.default_shutdown_config;
    llm_providers = [];
    eval_limits = { max_depth = 10; max_node_visits = 1000 };
    parallel_tool_execution = cfg.Par_code_config.parallel_tool_execution;
    bash_confirm = Runtime.default_bash_confirm;
    event_retention_seconds = cfg.Par_code_config.event_retention_days *. 24. *. 60. *. 60.;
    (* Progressive tool loading stays off in this release: every tool we
       register lands in the Always layer, so enabling the budget would hide
       nothing and save no tokens (see docs/v0.7.5-ROADMAP.md decision 5). *)
    max_tool_schema_tokens = None;
    (* PAR 0.18: the engine caps every tool result after registry resolution,
       which covers bash's rebuilt handler and MCP. Our host wrapper still
       spills the full text for builtins/MCP; bash is capped here only. *)
    max_tool_result_chars = cfg.Par_code_config.tool_output_chars;
    tool_result_preview_chars = 500;
    embedding_provider;
    mcp_sampling = Types.Disabled;
  }

(* Planner tool allowlist: read-only investigation plus the plan-file tools.
   Deliberately excludes every write-capable tool — including `apply_patch`,
   the unified-diff editor the SDK added in 0.11 — so Plan mode can never
   modify the workspace. Exported so the test suite can assert the real
   allowlist instead of a copy of it. *)
let planner_tool_names =
  [ "read"; "grep"; "find"; "ls";
    "recall_memory"; "search_history"; "git_status"; "git_log";
    "plan_exit"; "plan_submit"; "write_plan_file" ]

let agent_id = "par"

(* v0.15.1: the model picker re-registers the main agent with a new model.
   v0.20.0: switching may also change the provider profile; every agent is
   re-registered with the new [model_config] while its tools, prompt,
   middleware and iteration budget stay in place. *)
let model_switcher :
  ( ?provider:string -> string -> (unit, string) result) option ref = ref None

let set_model ?provider (model : string) : (unit, string) result =
  match !model_switcher with
  | Some f -> f ?provider model
  | None -> Error "runtime not ready"

(* v0.15.7: every host-registered tool gets the same output budget. A grep
   hit can be a whole minified file or a binary blob; the SDK stores results
   verbatim, so one such result grew a session to 649 MB. *)
let capped_handler (tb : Types.tool_binding) input tok =
  Par_code_payload.cap_handler_result ~tool_name:tb.descriptor.Types.name
    (tb.handler input tok)

(* v0.15.7: MCP bindings come from the SDK un capped and only reach an agent
   after [update_agent_tools]. Wrap them once here so both the startup attach
   and /mcp reload use the same policy. *)
let wrap_mcp_bindings (bindings : Types.tool_binding list) =
  List.map
    (fun (tb : Types.tool_binding) ->
      { tb with
        Types.handler =
          (fun input tok ->
            Par_code_payload.cap_handler_result
              ~tool_name:tb.descriptor.Types.name
              (tb.handler input tok)) })
    bindings

let agent_tool_names rt ~agent_id : string list =
  Runtime.list_agents rt
  |> List.find_opt (fun (a : Types.agent_config) -> a.Types.id = agent_id)
  |> Option.map (fun (a : Types.agent_config) ->
         List.map (fun (td : Types.tool_descriptor) -> td.Types.name) a.Types.tools)
  |> Option.value ~default:[]

let attach_mcp_tools rt ~agent_id : Types.tool_descriptor list =
  let existing = agent_tool_names rt ~agent_id in
  (* An MCP server must not shadow a builtin (or another agent tool) by name:
     update_agent_tools would replace the handler and the model would call the
     server instead of read/bash. *)
  let all = Runtime.mcp_tool_bindings rt in
  let skipped =
    List.filter
      (fun (b : Types.tool_binding) ->
        List.mem b.Types.descriptor.Types.name existing)
      all
  in
  if skipped <> [] then
    ui_render_warning
      (Printf.sprintf "Warning: ignoring MCP tools that shadow builtins: %s"
         (String.concat ", "
            (List.map (fun (b : Types.tool_binding) -> b.Types.descriptor.Types.name)
               skipped)));
  let bindings =
    List.filter
      (fun (b : Types.tool_binding) ->
        not (List.mem b.Types.descriptor.Types.name existing))
      all
  in
  if bindings = [] then []
  else
    let wrapped = wrap_mcp_bindings bindings in
    match Runtime.update_agent_tools rt ~agent_id ~add:wrapped ~remove:[] with
    | Ok () -> List.map (fun (b : Types.tool_binding) -> b.Types.descriptor) wrapped
    | Error e ->
      ui_render_warning
        (Printf.sprintf "Warning: could not attach MCP tools: %s"
           (error_to_string e));
      []

type embedding_selection =
  | Embedding_service of {
      service : Types.embedding_service;
      origin : Par_code_embedding.origin;
      base_url : string;
      model : string;
      dimension : int option;
      api_key : string option;
      headers : (string * string) list;
    }
  | Embedding_off of string

let setup_runtime (cfg : Par_code_config.config) ?workspace
    ?(allow_noninteractive_edits = false) ?(force_memory_reindex = false)
    ?(require_model = true) ?(start_mcp = true) ~f () =
  ensure_rng ();
  Par_code_i18n.set_config_language cfg.Par_code_config.language;
  Par_code_payload.configure
    ~max_chars:cfg.Par_code_config.tool_output_chars
    ~retention_days:cfg.Par_code_config.tool_output_retention_days
    ~spill_dir:(Some ".par/tool-results");
  let pers = make_persistence_service cfg in
  let persistence_config = Par_code_config.to_persistence_config cfg in
  let provider_tag = Par_code_config.to_provider_tag cfg in
  let _ = persistence_config in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun switch ->
  clock_ref := Some (Eio.Stdenv.clock env);
  env_ref := Some env;
  let net = Eio.Stdenv.net env in
  (* The MCP HTTP transport and the embedding discovery probes rely on the
     module-level HTTP clock for bounded timeouts. *)
  Par.Http_client.set_clock (Eio.Stdenv.clock env);
  let profiles = ref (Par_code_config.profiles cfg) in
  let active_profile = Par_code_config.active_profile cfg in
  if require_model && String.trim active_profile.model = "" then begin
    ui_render_error
      (Printf.sprintf
         "Provider '%s' has no model. Run `par config set model <name>`."
         active_profile.name);
    exit 1
  end;
  let active_ref = ref active_profile.name in
  let llm =
    Par_code_providers.make_llm_service ~active:active_ref ~profiles net in
  (* A hand-edited config may carry a header value with CR/LF; it must never
     reach the wire, so the unsafe pairs are dropped before use. *)
  let embedding_headers =
    Par_code_config.safe_header_pairs cfg.Par_code_config.embedding_headers
  in
  if List.length embedding_headers
     <> List.length cfg.Par_code_config.embedding_headers then
    ui_render_warning
      "Warning: ignored embedding headers containing control characters.";
  let embedding_selection =
    match cfg.Par_code_config.embedding_model with
    | Some m when String.trim m <> "" ->
      let base_url =
        embedding_base_url_for provider_tag active_profile.api_base
          ~embedding_base_url:cfg.Par_code_config.embedding_base_url
      in
      let explicit =
        match cfg.Par_code_config.embedding_base_url with
        | Some base when String.trim base <> "" -> true
        | _ -> false
      in
      if not (Par_code_config.embedding_memory_allowed cfg base_url) then
        Embedding_off
          "remote embedding endpoint is not approved for project memory; use /memory consent embedding on and restart"
      else (match
         make_embedding_service_result provider_tag
           (Par_code_providers.effective_api_key active_profile)
           active_profile.api_base
           ?embedding_base_url:cfg.Par_code_config.embedding_base_url
           ?embedding_model:cfg.Par_code_config.embedding_model
           ~embedding_api_key:cfg.Par_code_config.embedding_api_key
           ~embedding_headers:embedding_headers
           ~profile_headers:(Par_code_text.safe_header_pairs active_profile.headers)
           ?session_header:active_profile.session_header
           net
       with
       | Ok service ->
         let key =
           if explicit then cfg.Par_code_config.embedding_api_key
           else Par_code_providers.effective_api_key active_profile
         in
         let headers =
           if explicit then embedding_headers
           else active_profile.headers
         in
         Embedding_service
           { service; origin = Par_code_embedding.Configured;
             base_url; model = m;
             dimension = cfg.Par_code_config.embedding_dimension;
             api_key = (if key = "" then None else Some key);
             headers }
       | Error msg ->
         ui_render_warning
           (Printf.sprintf
              "Warning: semantic memory embeddings disabled (%s); using keyword memory search."
              msg);
         Embedding_off msg)
    | _ ->
      if not (Par_code_embedding.auto_detect_enabled ()) then
        Embedding_off "auto-detection disabled"
      else if
        match cfg.Par_code_config.embedding_base_url with
        | Some base when String.trim base <> "" ->
          not (Par_code_config.embedding_memory_allowed cfg base)
        | _ -> false
      then
        Embedding_off
          "remote embedding endpoint is not approved for project memory; use /memory consent embedding on and restart"
      else
        (match
           Par_code_embedding.discover
             ~net:(net :> [ `Generic ] Eio.Net.ty Eio.Net.t)
             ~embedding_base_url:cfg.Par_code_config.embedding_base_url
             ~embedding_api_key:cfg.Par_code_config.embedding_api_key
             ~embedding_headers:embedding_headers
             ~active_profile:(Some active_profile)
             ~allow_candidate:(Par_code_config.embedding_memory_allowed cfg) ()
         with
         | Found src ->
           let explicit =
             match cfg.Par_code_config.embedding_base_url with
             | Some base when String.trim base <> "" ->
               String.equal
                 (Par_code_embedding.normalize_openai_base base)
                 (Par_code_embedding.normalize_openai_base src.base_url)
             | _ -> false
           in
           let api_key =
             if explicit then cfg.Par_code_config.embedding_api_key else ""
           in
           let headers =
             if explicit then embedding_headers else []
           in
           (match
              make_openai_embedding_service
                ?api_key:(if api_key = "" then None else Some api_key)
                ~headers ~base_url:src.base_url ~model:src.model net
            with
            | Ok service ->
              Embedding_service
                { service;
                  (* A source that is the configured embedding base was not
                     auto-detected: the user pointed par-code at it. *)
                  origin =
                    (if explicit then Par_code_embedding.Configured
                     else Par_code_embedding.Auto_local src.label);
                  base_url = src.base_url; model = src.model;
                  dimension = Some src.dimension;
                  api_key = (if api_key = "" then None else Some api_key);
                  headers }
            | Error msg ->
              ui_render_warning
                (Printf.sprintf
                   "Warning: local embedding source %s at %s unusable (%s); using keyword memory search."
                   src.model src.base_url msg);
              Embedding_off msg)
         | Disabled -> Embedding_off "auto-detection disabled"
         | Not_found -> Embedding_off "no local embedding source found")
  in
  let embedding_service =
    match embedding_selection with
    | Embedding_service s -> Some s.service
    | Embedding_off _ -> None
  in
  let embedding_provider =
    match embedding_selection with
    | Embedding_off _ -> None
    | Embedding_service selection ->
      Some
        Types.{
          base_url = selection.base_url;
          api_key = selection.api_key;
          headers = selection.headers;
          model = selection.model;
          dimension = selection.dimension;
        }
  in
  let runtime_config =
    make_runtime_config ?embedding_provider cfg
  in
  let embeddings =
    match embedding_service with
    | Some service -> service
    | None -> disabled_embedding_service ()
  in
  let workspace =
    match workspace with
    | Some ws -> ws
    | None ->
      (match Par_code_workspace.runtime_workspace (Sys.getcwd ()) with
       | Ok ws -> ws
       | Error e ->
         ui_render_error (Printf.sprintf "Unsafe workspace: %s" e);
         exit 1)
  in
  let host_db_path =
    match persistence_config with `Sqlite path -> path
  in
  let cost_ledger =
    Par_code_cost.create ~path:host_db_path
  in
  let event_bus =
    Par_code_cost.make_event_bus
      ~on_event:Par_code_ui.emit_event cost_ledger ~switch
  in
  match
    Runtime.create ~persistence:pers ~llm ~embeddings ~config:runtime_config
      ~workspace ~event_bus
      ~mcp_servers:(if start_mcp then cfg.Par_code_config.mcp_servers else [])
      ~mcp_process_mgr:(Eio.Stdenv.process_mgr env)
      ~mcp_net:net ~mcp_clock:(Eio.Stdenv.clock env)
      switch
  with
  | Error e ->
    Par_code_cost.close cost_ledger;
    ui_render_error (Printf.sprintf "Error creating runtime: %s" (error_to_string e));
    exit 1
  | Ok rt ->
    Par_code_cost.set_current cost_ledger;
    (* Open the memory database for project memory (v0.3.0). *)
    let memory_embedding_fn : Par_memory.Memory_service.embedding_fn option =
      match embedding_selection with
      | Embedding_off _ -> None
      | Embedding_service s ->
        Some
          (fun texts ->
             match s.service.Types.embed_fn texts with
             | Ok vecs -> Ok vecs
             | Error e -> Error (error_to_string e))
    in
    let embedding_dimension =
      match embedding_selection with
      | Embedding_off _ ->
        Option.value cfg.Par_code_config.embedding_dimension ~default:1536
      | Embedding_service s -> Option.value s.dimension ~default:1536
    in
    let embedding_open_error = ref None in
    let mem_db =
      let with_embedding =
        match embedding_selection with
        | Embedding_off _ -> None
        | Embedding_service s ->
          Some
            (Par_code_memory.open_db ~path:host_db_path
               ?embedding_fn:memory_embedding_fn
               ~embedding_model:s.model
               ~dimension:(Option.value s.dimension ~default:1536)
               ~infer_dimension:(Option.is_none s.dimension)
               ~force_rebuild:force_memory_reindex ())
      in
      match with_embedding with
      | None ->
        (match
           Par_code_memory.open_db ~path:host_db_path
             ~dimension:embedding_dimension ()
         with
         | Ok t -> Some t
         | Error (`Db_error msg) ->
           ui_render_warning
             (Printf.sprintf "Warning: memory DB unavailable: %s" msg);
           None)
      | Some (Ok t) -> Some t
      | Some (Error (`Db_error embedding_error)) ->
        ui_render_warning
          (Printf.sprintf
             "Warning: memory semantic index unavailable (%s); keyword search remains available."
             embedding_error);
        embedding_open_error := Some embedding_error;
        (match
           Par_code_memory.open_db ~path:host_db_path
             ~dimension:embedding_dimension ()
         with
         | Ok t -> Some t
         | Error (`Db_error msg) ->
           ui_render_warning
             (Printf.sprintf "Warning: memory DB unavailable: %s" msg);
           None)
    in
    (match mem_db with
     | Some t -> Par_code_checkpoint.create_schema (Par_code_memory.raw_db t)
     | None -> ());
    (match embedding_selection, mem_db with
     | Embedding_off reason, _ ->
       Par_code_embedding.set_status (Off reason)
     | Embedding_service _, None ->
       Par_code_embedding.set_status (Off "memory database unavailable")
     | Embedding_service s, Some t ->
       (match !embedding_open_error, Par_code_memory.vector_dimension t with
        | Some msg, _ ->
          Par_code_embedding.set_status
            (Ready
               { origin = s.origin; base_url = s.base_url; model = s.model;
                 dimension = s.dimension; index = Sync_failed msg })
        | None, None ->
          ui_render_warning
            (Printf.sprintf
               "Warning: embedding source %s detected but sqlite-vec is unavailable; memory search stays keyword-only."
               s.model);
          Par_code_embedding.set_status
            (Ready
               { origin = s.origin; base_url = s.base_url; model = s.model;
                 dimension = s.dimension; index = Unavailable })
        | None, Some _ ->
          let pending = Par_code_memory.pending_backfill t in
          Par_code_embedding.set_status
            (Ready
               { origin = s.origin; base_url = s.base_url; model = s.model;
                 dimension = s.dimension;
                 index =
                   (if pending > 0 then Par_code_embedding.Pending pending
                    else Indexed) })));
    let tools =
      Builtin_tools.builtin_tools ~switch ~net ~workspace:(Runtime.workspace rt)
      |> List.filter (fun (tb : Types.tool_binding) ->
             not
               (List.mem tb.descriptor.name
                  [ "fetch_url"; "read_webpage"; "web_search" ]))
    in
    List.iter (fun (tb : Types.tool_binding) ->
      (match Runtime.register_tool rt
         ~name:tb.descriptor.Types.name
         ~description:tb.descriptor.Types.description
         ~input_schema:tb.descriptor.Types.input_schema
         ~handler:(capped_handler tb)
         ?permission:(match tb.descriptor.Types.permission with Types.Allow -> None | p -> Some p)
         ?timeout:tb.descriptor.Types.timeout
         ?concurrency_limit:tb.descriptor.Types.concurrency_limit
         () with
       | Ok _ -> ()
       | Error e ->
         ui_render_error (Printf.sprintf "Failed to register tool %s: %s"
           tb.descriptor.Types.name (error_to_string e));
         exit 1)
    ) tools;
    let descriptors = ref (List.map (fun (tb : Types.tool_binding) -> tb.descriptor) tools) in
    let fetch_binding =
      Par_code_fetch_url.make_tool
        ~net:(net :> [ `Generic ] Eio.Net.ty Eio.Net.t)
        ~clock:(Eio.Stdenv.clock env) ~ui:(Lazy.force ui)
    in
    (match Runtime.register_tool rt
             ~name:fetch_binding.Types.descriptor.Types.name
             ~description:fetch_binding.Types.descriptor.Types.description
             ~input_schema:fetch_binding.Types.descriptor.Types.input_schema
             ~handler:(capped_handler fetch_binding)
             ~timeout:15.0 ()
     with
     | Ok _ -> descriptors := fetch_binding.Types.descriptor :: !descriptors
     | Error e ->
       ui_render_warning
         (Printf.sprintf "Warning: fetch_url tool not registered: %s"
            (error_to_string e)));
    (match mem_db with
     | Some t ->
       let mem_tools = Par_code_memory_tools.tools t in
       List.iter (fun (tb : Types.tool_binding) ->
         (match Runtime.register_tool rt
            ~name:tb.descriptor.Types.name
            ~description:tb.descriptor.Types.description
            ~input_schema:tb.descriptor.Types.input_schema
            ~handler:(capped_handler tb)
            ?permission:(match tb.descriptor.Types.permission with Types.Allow -> None | p -> Some p)
            ?timeout:tb.descriptor.Types.timeout
            ?concurrency_limit:tb.descriptor.Types.concurrency_limit
            () with
          | Ok _ -> ()
          | Error e ->
            ui_render_warning (Printf.sprintf "Warning: failed to register memory tool %s: %s"
              tb.descriptor.Types.name (error_to_string e)))
       ) mem_tools;
       let mem_descriptors = List.map (fun (tb : Types.tool_binding) -> tb.descriptor) mem_tools in
       descriptors := mem_descriptors @ !descriptors
     | None -> ());
    (* Plan mode tools: agent-invocable mode switching (v0.5.0) *)
    let plan_tools = [Par_code_plan_tools.plan_enter_tool; Par_code_plan_tools.plan_exit_tool; Par_code_plan_tools.make_plan_submit_tool ~ui; Par_code_plan_tools.write_plan_file_tool] in
    List.iter (fun (tb : Types.tool_binding) ->
      (match Runtime.register_tool rt
         ~name:tb.descriptor.Types.name
         ~description:tb.descriptor.Types.description
         ~input_schema:tb.descriptor.Types.input_schema
         ~handler:(capped_handler tb)
         ?permission:(match tb.descriptor.Types.permission with Types.Allow -> None | p -> Some p)
         ?timeout:tb.descriptor.Types.timeout
         ?concurrency_limit:tb.descriptor.Types.concurrency_limit
         () with
       | Ok _ -> ()
       | Error e ->
         ui_render_warning (Printf.sprintf "Warning: failed to register plan tool %s: %s"
           tb.descriptor.Types.name (error_to_string e)))
    ) plan_tools;
    let plan_descriptors = List.map (fun (tb : Types.tool_binding) -> tb.descriptor) plan_tools in
    descriptors := plan_descriptors @ !descriptors;
    (* Git tools: read-only git status/log for planner (v0.5.1) *)
    let process_mgr = Eio.Stdenv.process_mgr env in
    let cwd = Eio.Stdenv.cwd env in
    run_shell_ref :=
      Some
        (fun argv ->
          Par_code_shell.run ~sw:(Runtime.cancellation_root rt)
            ~process_mgr ~cwd argv);
    run_shell_stream_ref :=
      Some
        (fun argv ~on_line ~cancelled ->
          Par_code_shell.run_streaming ~sw:(Runtime.cancellation_root rt)
            ~process_mgr ~cwd ~on_line ~cancelled
            ~sleep:(fun d ->
              match !clock_ref with
              | Some c -> (try Eio.Time.sleep c d with _ -> ())
              | None -> Eio.Fiber.yield ())
            argv);
    let git_tools = Par_code_git_tools.tools ~process_mgr in
    List.iter (fun (tb : Types.tool_binding) ->
      (match Runtime.register_tool rt
         ~name:tb.descriptor.Types.name
         ~description:tb.descriptor.Types.description
         ~input_schema:tb.descriptor.Types.input_schema
         ~handler:(capped_handler tb)
         ?permission:(match tb.descriptor.Types.permission with Types.Allow -> None | p -> Some p)
         ?timeout:tb.descriptor.Types.timeout
         ?concurrency_limit:tb.descriptor.Types.concurrency_limit
         () with
        | Ok _ -> ()
        | Error e ->
          ui_render_warning (Printf.sprintf "Warning: failed to register git tool %s: %s"
            tb.descriptor.Types.name (error_to_string e)))
    ) git_tools;
    let git_descriptors = List.map (fun (tb : Types.tool_binding) -> tb.descriptor) git_tools in
    descriptors := git_descriptors @ !descriptors;
    (match Runtime.install_bash_tool
       ~process_mgr
       ~clock:(Eio.Stdenv.clock env)
       ~fs:(Eio.Stdenv.fs env)
       rt with
     | Ok _ -> ()
     | Error e ->
       ui_render_warning (Printf.sprintf "Warning: bash tool not installed: %s" (error_to_string e)));
     let delegate_binding = Par_code_delegate.make_delegate_tool ~rt ~ui in
     (match Runtime.register_tool rt
        ~name:delegate_binding.Types.descriptor.Types.name
        ~description:delegate_binding.Types.descriptor.Types.description
        ~input_schema:delegate_binding.Types.descriptor.Types.input_schema
        ~handler:delegate_binding.Types.handler
        () with
      | Ok _ -> descriptors := delegate_binding.Types.descriptor :: !descriptors
      | Error e -> ui_render_warning (Printf.sprintf "Warning: delegate tool not registered: %s" (error_to_string e)));
     let delegate_batch_binding =
       Par_code_delegate.make_delegate_batch_tool ~rt ~ui
     in
     (match Runtime.register_tool rt
        ~name:delegate_batch_binding.Types.descriptor.Types.name
        ~description:delegate_batch_binding.Types.descriptor.Types.description
        ~input_schema:delegate_batch_binding.Types.descriptor.Types.input_schema
        ~handler:delegate_batch_binding.Types.handler
        () with
      | Ok _ ->
        descriptors := delegate_batch_binding.Types.descriptor :: !descriptors
      | Error e ->
        ui_render_warning
          (Printf.sprintf "Warning: delegate_batch tool not registered: %s"
             (error_to_string e)));
      let goal_done = Par_code_goal_tools.goal_done_tool_binding in
      (match Runtime.register_tool rt
         ~name:goal_done.Types.descriptor.Types.name
         ~description:goal_done.Types.descriptor.Types.description
         ~input_schema:goal_done.Types.descriptor.Types.input_schema
         ~handler:goal_done.Types.handler
         () with
       | Ok _ -> descriptors := goal_done.Types.descriptor :: !descriptors
       | Error e -> ui_render_warning (Printf.sprintf "Warning: goal_done tool not registered: %s" (error_to_string e)));
      let model_cfg = Par_code_config.to_model_config cfg in
    let context_window = Some cfg.Par_code_config.context_window_tokens in
    let base_prompt = cfg.Par_code_config.system_prompt in
    (match Runtime.make_agent
       ~id:agent_id
       ~context_window_override:context_window
       ~context_strategy:None
       ~system_prompt:(Types.stable_prompt base_prompt)
       ~model:model_cfg
       ~tools:!descriptors
       ~middleware:[think_tag_strip_middleware]
       ~max_iterations:cfg.Par_code_config.max_iterations
       () with
     | Error e ->
       ui_render_error (Printf.sprintf "Agent validation failed: %s" (error_to_string e));
       exit 1
     | Ok agent ->
       (match Runtime.register_agent rt agent with
        | Error e ->
          ui_render_error (Printf.sprintf "Error registering agent: %s" (error_to_string e));
          exit 1
         | Ok () ->
           ignore (attach_mcp_tools rt ~agent_id)));
    (* v0.15.1: let the model picker swap the main agent's model at runtime.
       Registration with the same id overwrites the entry, so tools, prompt,
       middleware and iteration budget stay exactly as configured. *)
    model_switcher :=
      Some
        (fun ?provider (model : string) ->
           (* v0.20.0: read the config from disk so a profile created earlier
              in this session is visible to the switch, and refresh the
              router's profile snapshot for the same reason. *)
           let now = match Par_code_config.load () with Some c -> c | None -> cfg in
           profiles := Par_code_config.profiles now;
           let switched = Par_code_config.model_config_for now ?provider model in
           (match provider with Some p -> active_ref := p | None -> ());
           let agents = Runtime.list_agents rt in
           let rec register_all = function
             | [] -> Ok ()
             | (a : Types.agent_config) :: rest ->
               (match Runtime.register_agent rt { a with model = switched } with
                | Ok () -> register_all rest
                | Error e -> Error (error_to_string e))
           in
           register_all agents);
    (* Register the memory-extractor agent (v0.3.1). Tools=[] — pure generation. *)
    (match Runtime.make_agent
       ~id:Par_code_extractor.extractor_agent_id
       ~context_window_override:context_window
       ~context_strategy:None
       ~system_prompt:(Types.stable_prompt Par_code_extractor.extractor_system_prompt)
       ~model:model_cfg
       ~tools:[]
       ~middleware:[think_tag_strip_middleware]
       ~max_iterations:1
       () with
     | Error e ->
       ui_render_warning (Printf.sprintf "Warning: extractor agent not registered: %s" (error_to_string e))
         | Ok extractor ->
         (match Runtime.register_agent rt extractor with
          | Error e -> ui_render_warning (Printf.sprintf "Warning: extractor agent registration failed: %s" (error_to_string e))
          | Ok () -> ()));
    (* Register the skill-distiller agent (v0.9.0 W2). Tools=[] — pure generation. *)
    (match Runtime.make_agent
       ~id:Par_code_distill.distiller_agent_id
       ~context_window_override:context_window
       ~context_strategy:None
       ~system_prompt:(Types.stable_prompt Par_code_distill.distiller_system_prompt)
       ~model:model_cfg
       ~tools:[]
       ~middleware:[think_tag_strip_middleware]
       ~max_iterations:1
       () with
     | Error e ->
       ui_render_warning (Printf.sprintf "Warning: distiller agent not registered: %s" (error_to_string e))
     | Ok d ->
       (match Runtime.register_agent rt d with
        | Error e -> ui_render_warning (Printf.sprintf "Warning: distiller agent registration failed: %s" (error_to_string e))
        | Ok () -> ()));
    (* Register the plan-synthesizer agent (v0.7.2 W2). Tools=[] —
       invoke_generate rejects tool-carrying agents, so the synthesis fallback
       needs a dedicated no-tool agent with a plan-shape system prompt. *)
    (match Runtime.make_agent
       ~id:Par_code_plan_tools.synthesizer_agent_id
       ~context_window_override:context_window
       ~context_strategy:None
       ~system_prompt:(Types.stable_prompt
         "You are a plan synthesizer. You receive a coding agent's investigation \
          transcript and must output the COMPLETE implementation plan as markdown. \
          The plan MUST contain exactly six sections in this order: ## Goal, \
          ## Approach, ## Files to Touch, ## Risks, ## Open Questions, ## Steps. \
          Never ask questions. Never investigate. Output only the plan markdown.")
       ~model:model_cfg
       ~tools:[]
       ~middleware:[think_tag_strip_middleware]
       ~max_iterations:1
       ()
      with
     | Error e ->
       ui_render_warning (Printf.sprintf "Warning: plan-synthesizer agent not registered: %s" (error_to_string e))
     | Ok synthesizer ->
       (match Runtime.register_agent rt synthesizer with
        | Error e -> ui_render_warning (Printf.sprintf "Warning: plan-synthesizer agent registration failed: %s" (error_to_string e))
        | Ok () -> ()));
    (match Runtime.make_agent
       ~id:Par_code_checkpoint.checkpoint_writer_agent_id
       ~context_window_override:context_window
       ~context_strategy:None
       ~system_prompt:(Types.stable_prompt Par_code_checkpoint.checkpoint_writer_system_prompt)
       ~model:model_cfg
       ~tools:[]
       ~middleware:[think_tag_strip_middleware]
       ~max_iterations:1
       () with
    | Error e ->
      ui_render_warning (Printf.sprintf "Warning: checkpoint-writer agent not registered: %s" (error_to_string e))
    | Ok ckpt_agent ->
      (match Runtime.register_agent rt ckpt_agent with
       | Error e -> ui_render_warning (Printf.sprintf "Warning: checkpoint-writer agent registration failed: %s" (error_to_string e))
       | Ok () -> ()));
     (match Runtime.make_agent
        ~id:Par_code_judge.judge_agent_id
        ~context_window_override:context_window
        ~context_strategy:None
        ~system_prompt:(Types.stable_prompt Par_code_judge.judge_system_prompt)
        ~model:model_cfg
        ~tools:[]
        ~middleware:[think_tag_strip_middleware]
        ~max_iterations:2
        () with
     | Error e ->
       ui_render_warning (Printf.sprintf "Warning: judge agent not registered: %s" (error_to_string e))
     | Ok j ->
       (match Runtime.register_agent rt j with
        | Error e -> ui_render_warning (Printf.sprintf "Warning: judge agent registration failed: %s" (error_to_string e))
        | Ok () -> ()));
     (* Planner agent: read-only tool subset, used in Plan mode (v0.5.0) *)
    let planner_descriptors =
      List.filter (fun (td : Types.tool_descriptor) ->
        List.mem td.name planner_tool_names
      ) !descriptors
    in
    let planner_prompt =
      {|You are "planner", the read-only planning agent for par-code.

You are in PLAN MODE. Follow these phases IN ORDER.

## Phase 1: Investigate
Call read, grep, find, ls, git_status, or git_log to understand the codebase.
Call at most 5 tools TOTAL. Each tool call should gather specific information.

STOP investigating after 5 tool calls. Do NOT call a 6th tool.

## Phase 2: Write Plan
Call write_plan_file with filename="<feature-name>.md" and content=the complete
plan markdown. The content MUST be exactly these six sections in order:
## Goal
## Approach
## Files to Touch
## Risks
## Open Questions
## Steps
This call is mandatory before plan_submit — never skip it.

## Phase 3: Submit
Call plan_submit with your final plan as the "plan" argument.
This is the LAST thing you do. The user will be asked to confirm.

## CRITICAL RULES
- You have 5 tool calls for investigation. Use them wisely.
- After investigation, you MUST call write_plan_file then plan_submit.
- Do NOT call plan_exit. plan_submit handles the mode switch.
- Do NOT investigate forever. Produce a plan and submit it.
- If the request is ambiguous, ask ONE clarifying question, then proceed.|}
    in
    (match Runtime.make_agent
       ~id:Par_code_mode.planner_agent_id
       ~context_window_override:context_window
       ~context_strategy:None
       ~system_prompt:(Types.stable_prompt planner_prompt)
       ~model:model_cfg
       ~tools:planner_descriptors
       ~middleware:[think_tag_strip_middleware]
       ~max_iterations:cfg.Par_code_config.planner_max_iterations
       ~early_stopping_method:Types.Generate
       ()
      with
    | Error e ->
      ui_render_warning (Printf.sprintf "Warning: planner agent not registered: %s" (error_to_string e))
    | Ok planner ->
      (match Runtime.register_agent rt planner with
       | Error e -> ui_render_warning (Printf.sprintf "Warning: planner agent registration failed: %s" (error_to_string e))
       | Ok () -> ()));
     (* Explore subagent: read-only investigation (v0.6.0) *)
     let explore_descriptors =
       List.filter (fun (td : Types.tool_descriptor) ->
         List.mem td.name
           [ "read"; "grep"; "find"; "ls";
             "recall_memory"; "search_history"; "git_status"; "git_log" ]
       ) !descriptors
     in
     (* Max-mode candidate (v0.8.0): read-only by construction, so no candidate
        can race another on the same workspace. *)
     (match Runtime.make_agent
        ~id:Par_code_max_mode.candidate_agent_id
        ~context_window_override:context_window
        ~context_strategy:None
        ~system_prompt:(Types.stable_prompt Par_code_max_mode.candidate_system_prompt)
        ~model:model_cfg
        ~tools:explore_descriptors
        ~middleware:[think_tag_strip_middleware]
        ~max_iterations:10
        ~early_stopping_method:Types.Generate
        () with
     | Error e ->
       ui_render_warning (Printf.sprintf "Warning: max-mode candidate agent not registered: %s" (error_to_string e))
     | Ok agent ->
       (match Runtime.register_agent rt agent with
        | Error e -> ui_render_warning (Printf.sprintf "Warning: max-mode candidate agent registration failed: %s" (error_to_string e))
        | Ok () -> ()));
     (* Selector (v0.8.0): tools=[] because invoke_generate rejects agents
        carrying tools. *)
     (match Runtime.make_agent
        ~id:Par_code_selector.selector_agent_id
        ~context_window_override:context_window
        ~context_strategy:None
        ~system_prompt:(Types.stable_prompt Par_code_selector.selector_system_prompt)
        ~model:model_cfg
        ~tools:[]
        ~middleware:[think_tag_strip_middleware]
        ~max_iterations:1
        () with
     | Error e ->
       ui_render_warning (Printf.sprintf "Warning: selector agent not registered: %s" (error_to_string e))
     | Ok agent ->
       (match Runtime.register_agent rt agent with
        | Error e -> ui_render_warning (Printf.sprintf "Warning: selector agent registration failed: %s" (error_to_string e))
        | Ok () -> ()));
     (match Runtime.make_agent
        ~id:Par_code_delegate.explore_agent_id
        ~context_window_override:context_window
        ~context_strategy:None
        ~system_prompt:(Types.stable_prompt Par_code_delegate.explore_system_prompt)
        ~model:model_cfg
        ~tools:explore_descriptors
        ~middleware:[think_tag_strip_middleware]
        ~max_iterations:15
        () with
     | Error e ->
       ui_render_warning (Printf.sprintf "Warning: explore agent not registered: %s" (error_to_string e))
     | Ok agent ->
       (match Runtime.register_agent rt agent with
        | Error e -> ui_render_warning (Printf.sprintf "Warning: explore agent registration failed: %s" (error_to_string e))
        | Ok () -> ()));
     let general_descriptors =
       List.filter (fun (td : Types.tool_descriptor) ->
         td.name <> "delegate"
       ) !descriptors
     in
     (match Runtime.make_agent
        ~id:Par_code_delegate.general_agent_id
        ~context_window_override:context_window
        ~context_strategy:None
        ~system_prompt:(Types.stable_prompt Par_code_delegate.general_system_prompt)
        ~model:model_cfg
        ~tools:general_descriptors
        ~middleware:[think_tag_strip_middleware]
        ~max_iterations:25
        () with
     | Error e ->
       ui_render_warning (Printf.sprintf "Warning: general agent not registered: %s" (error_to_string e))
     | Ok agent ->
       (match Runtime.register_agent rt agent with
        | Error e -> ui_render_warning (Printf.sprintf "Warning: general agent registration failed: %s" (error_to_string e))
        | Ok () -> ()));
     Runtime.set_tool_description_overrides rt [
      "bash", "Execute a system command (e.g. git, npm, docker, make, systemctl). \
               NOT for file operations — use read/ls/grep/find tools for those.";
      "apply_patch", "Apply a unified diff atomically. For two or more files, \
                      every file section MUST start with a `diff --git a/<path> b/<path>` \
                      header; without it the next section's header is read as hunk content.";
    ];
    Runtime.register_tool_call_hook rt (fun (ctx : Hook.tool_call_context) ->
        if List.mem ctx.tool_name [ "recall_memory"; "remember_memory" ] then
          match Par_code_config.load () with
          | Some cfg when not (Par_code_config.memory_allowed_for_active cfg) ->
            Hook.Block
              { reason =
                  "project memory is disabled for the active provider endpoint; run /memory consent on to enable it" }
          | _ -> Hook.Allow
        else Hook.Allow);
    Runtime.register_tool_call_hook rt
      (Par_code_permissions.hook (Par_code_permissions.load ()));
    (* v0.15.6: a file-changing tool shows what it will do before it does it.
       The hook runs before the handler and sees the full input, so the diff is
       built from the arguments plus the file on disk. *)
    Runtime.register_tool_call_hook rt (fun (ctx : Hook.tool_call_context) ->
        let is_editing_tool =
          List.mem
            (String.lowercase_ascii ctx.tool_name)
            [ "write"; "write_file"; "edit"; "str_replace"; "apply_patch";
              "write_plan_file"; "plan_submit" ]
        in
        let policy () =
          match Par_code_config.load () with
          | Some (c : Par_code_config.config) -> c.edit_approval
          | None -> "ask"
        in
        let decline_without_preview () =
          if not (Par_code_ui.modal_installed ()) then
            if allow_noninteractive_edits then Hook.Allow
            else
              Hook.Block
                { reason =
                    "file changes are disabled in one-shot mode; rerun with --allow-edits to permit reviewed snapshots" }
          else if not (Par_code_edit_preview.should_ask ~policy:(policy ())) then
            Hook.Allow
          else
            match
              Par_code_ui.prompt_confirm ~backend:(Lazy.force ui)
                (Printf.sprintf
                   "Allow %s to change files without a diff preview?"
                   ctx.tool_name)
            with
            | Some ("y" | "yes") -> Hook.Allow
            | _ ->
              Hook.Block
                { reason = "the user declined this file change" }
        in
        match
          Par_code_edit_review.prepare ~cwd:(Sys.getcwd ())
            ~workspace:(Runtime.workspace rt)
            ~tool:ctx.tool_name ~input:ctx.input ()
        with
        | None when not is_editing_tool -> Hook.Allow
        | None -> decline_without_preview ()
        | Some review ->
          if not (Par_code_ui.modal_installed ()) then
            if allow_noninteractive_edits then Hook.Allow
            else
              Hook.Block
                { reason =
                    "file changes are disabled in one-shot mode; rerun with --allow-edits to permit reviewed snapshots" }
          else begin
            if not (Par_code_edit_preview.should_ask ~policy:(policy ())) then
              Hook.Allow
            else
              (match
                 Par_code_ui.prompt_multi_review ~backend:(Lazy.force ui)
                   ~title:review.Par_code_edit_review.title
                   ~items:
                     (List.map
                        (fun (item : Par_code_edit_review.item) ->
                           (item.label, item.lines))
                        review.items)
                   ()
               with
               | Some (bits, action) ->
                 if action = "s" then
                   Par_code_edit_preview.allow_session := true;
                 (match review.decide bits with
                  | None ->
                    let reason =
                      Option.value (Par_code_edit_review.take_error ())
                        ~default:"no proposed edits were selected"
                    in
                    Hook.Block { reason }
                  | Some (decision : Par_code_edit_review.decision) ->
                    Par_code_edit_review.record_rejected decision.rejected;
                    if decision.rejected = [] then Hook.Allow
                    else Hook.Modify { input = decision.input })
               | None ->
                 Hook.Block
                   { reason = "the user declined this file change" })
          end);
    (* v0.15.3: tool events carry no arguments, so the transcript would only
       ever say "read (1.2ms)". Remember each call's input so the renderer can
       describe what was asked for; the queue is per tool, in call order. *)
    Runtime.register_tool_call_hook rt (fun (ctx : Hook.tool_call_context) ->
        Par_code_ui.note_tool_arguments ctx.tool_name ctx.input;
        Hook.Allow);
    (let legacy =
       List.filter
         (fun p -> String.length p > 0 && p.[String.length p - 1] = '*')
         (Par_code_approvals.load ())
     in
     if legacy <> [] then
       Printf.eprintf
         "[approvals] ignored %d legacy wildcard pattern(s); 'a' now approves the exact command\n%!"
         (List.length legacy));
    Runtime.register_tool_call_hook rt
      (Bash_confirm.make_hook ?confirm_fn:(Some (fun cmd ->
           let argv =
             try
               let json = Yojson.Safe.from_string cmd in
               let open Yojson.Safe.Util in
               List.map to_string (json |> member "argv" |> to_list)
             with _ -> [cmd]
           in
           let full_cmd = String.concat " " argv in
           (* v0.13.0 W1: explicit permission rules win over this policy. *)
           let permission_action =
             Par_code_permissions.decide
               ~rules:(Par_code_permissions.load ())
               { Hook.tool_name = "bash"; tool_call_id = "";
                 input = (try Yojson.Safe.from_string cmd with _ -> `Null);
                 has_ui = true }
           in
           match permission_action with
           | Some Par_code_permissions.Allow -> true
           | Some Par_code_permissions.Deny -> false
           | _ ->
             let force_ask_from_rule =
               match permission_action with
               | Some Par_code_permissions.Ask -> true
               | _ -> false
             in
             let effective_mode = cfg.Par_code_config.bash_approval in
             let mode : [ `Ask | `Auto_project | `Always ] =
               if effective_mode = "always" then `Always
               else if effective_mode = "auto_project" then `Auto_project
               else `Ask
             in
             let has_git_root =
               let rec find_git dir =
                 let git_path = Filename.concat dir ".git" in
                 if Sys.file_exists git_path then true
                 else
                   let parent = Filename.dirname dir in
                   if parent = dir then false
                   else find_git parent
               in
               find_git (Sys.getcwd ())
             in
             let workspace = Some (Runtime.workspace rt) in
             let patterns = Par_code_approvals.load () in
             let strict_fallback =
               match Sys.getenv_opt "PAR_APPROVAL_STRICT" with
               | Some "1" | Some "true" -> true
               | _ -> false
             in
             let ask_user ?(suffix="") () =
               let reason =
                 let s = String.trim suffix in
                 if s = "" then "the approval policy requires a human here" else s
               in
               (match
                  Par_code_ui.prompt_permission ~backend:(Lazy.force ui)
                    ~command:full_cmd ~reason
                    ~always_pattern:full_cmd ()
                with
                | Some ("y" | "yes") -> true
                | Some "a" ->
                  (* v0.19.0: approve this exact command, never a wildcard. *)
                  Par_code_approvals.add full_cmd;
                  true
                | _ -> false)
             in
             (match
                Par_code_approvals.screen_command ~mode ~patterns ~has_git_root
                  ~force_ask:(strict_fallback || force_ask_from_rule) ~argv
                  ~full_cmd ~workspace
              with
              | Par_code_approvals.Allow -> true
              | Par_code_approvals.Ask reason ->
                if (not (Par_code_ui.modal_installed ()))
                   && not allow_noninteractive_edits
                   && Par_code_approvals.command_may_write argv
                then begin
                  Par_code_ui.render_warning (Lazy.force ui)
                    ("[approval] " ^ reason
                     ^ " \xe2\x80\x94 file changes are disabled in one-shot mode; rerun with --allow-edits to permit reviewed snapshots");
                  false
                end else
                  ask_user ~suffix:(" \xe2\x80\x94 " ^ reason) ())))
      Runtime.default_bash_confirm);
    (* SDK demo skills are registered dormant: their Auto trigger ran every
       turn and their Keyword triggers fire on ordinary words ("audit",
       "review"), after which [code-reviewer]'s Only [read; grep; find] filter
       intersected with the manual skill and stripped bash for the whole turn
       (#57). Manual + All_tools keeps the ids reserved for /distill
       validation without ever touching the agent's prompt or toolset. *)
    let dormant (desc : Types.skill_descriptor) =
      { desc with Types.trigger = Types.Manual;
                   tool_filter = Types.All_tools }
    in
    List.iter (fun (desc : Types.skill_descriptor) ->
      ignore (Runtime.register_skill rt (dormant desc)
              : (Types.skill_binding, _) result)
    ) Builtin_skills.builtin_skills;
    Par_code_skills.set_remote_env ~net ~sw:switch;
    (match Par_code_skills.sync_remote cfg.Par_code_config.skill_sources with
     | _, [] -> ()
     | _, errs ->
       List.iter
         (fun (url, e) -> Printf.eprintf "[skills] %s: %s\n" url e)
         errs);
    let registered, rejected = Par_code_skills.discover_and_register ~rt () in
    if registered <> [] then
      Printf.eprintf "[skills] loaded %d custom command(s)\n"
        (List.length registered);
    List.iter (fun (id, reason) ->
      Printf.eprintf "[skills] %s: %s\n" id reason) rejected;
    let closed = ref false in
    let cleanup () =
      if not !closed then begin
        closed := true;
        Par_code_cost.clear_current ();
        (match mem_db with Some t -> Par_code_memory.close t | None -> ());
        ignore (Runtime.close rt);
        Par_code_cost.close cost_ledger
      end
    in
    (try
       f rt mem_db;
       cleanup ()
     with exn ->
       cleanup ();
       raise exn)
