(* par_code_repl_io.ml — REPL support layer.
 *
 * Streaming callbacks, session resume, memory appendix, session cost
 * accounting, and payload debug dumps. Extracted from par_code_repl.ml
 * (v0.8.0) to keep the REPL loop file under the 800-line limit.
 * Pure move: no behavior change. *)

open Par

let string_contains_i ~haystack ~needle =
  let h = String.lowercase_ascii haystack in
  let n = String.lowercase_ascii needle in
  let lh = String.length h and ln = String.length n in
  let rec go i =
    if i + ln > lh then false
    else if String.sub h i ln = n then true
    else go (i + 1)
  in
  ln = 0 || go 0

let stream_print_chunk (ui : Par_code_ui.backend) (chunk : Types.llm_response_chunk) =
  Par_code_ui.render_llm_chunk ui chunk

exception Stream_cancel_requested

let make_stream_cb ?(cancelled = fun () -> false) ui =
  let streamed_text = ref false in
  let cb chunk =
    if cancelled () then raise Stream_cancel_requested;
    (match chunk with Types.Text_delta _ -> streamed_text := true | _ -> ());
    stream_print_chunk ui chunk
  in
  cb, streamed_text

let make_tool_event_callback (ui : Par_code_ui.backend) ?(doom = None)
    ?(on_doom_action : Par_code_doom_loop.action -> unit = fun _ -> ())
    ?rt () =
  let tool_args_buf : (string, string) Hashtbl.t = Hashtbl.create 8 in
  let active_tools : (string, unit) Hashtbl.t = Hashtbl.create 8 in
  let pending_warnings : string Queue.t = Queue.create () in
  let flush_pending_warnings () =
    if Hashtbl.length active_tools = 0 && not (Queue.is_empty pending_warnings)
    then begin
      Par_code_ui.flush_tool_block ();
      Queue.iter (fun msg -> Par_code_ui.render_warning ui msg) pending_warnings;
      Queue.clear pending_warnings
    end
  in
  let warning_after_tools msg =
    (* Doom-loop warnings belong after the whole tool block. Flushing while a
       sibling call is still running commits a half block and reopens the
       remaining rows; queue until the last active tool finishes. *)
    if Hashtbl.length active_tools = 0 then begin
      Par_code_ui.flush_tool_block ();
      Par_code_ui.render_warning ui msg
    end else Queue.push msg pending_warnings
  in
  fun (evt : Types.event) ->
    (* PAR 0.12-beta defines Metrics.incr_tool_invocations but never calls it,
       so /cost reported 0 despite live tool use. Record from the event stream;
       retire when the runtime records invocations itself. *)
    (match rt with
     | Some rt ->
       (* [Tool_invoked] is the engine's per-call event and also covers bash
          (which separately emits Bash_invoked), so counting it alone avoids
          double-counting. *)
       (match evt with
        | Types.Tool_invoked _ -> Runtime.record_tool_invocation rt
        | _ -> ())
     | None -> ());
    (match evt with
     | Types.Bash_invoked { task_id; argv; _ } ->
       Hashtbl.replace tool_args_buf (Types.Task_id.to_string task_id)
         (String.concat " " argv)
     | _ -> ());
    let doom_input =
      match evt, doom with
      | Types.Tool_completed { task_id; tool_name; result_preview; _ }, Some _ ->
        let tid = Types.Task_id.to_string task_id in
        let args_json =
          match Hashtbl.find_opt tool_args_buf tid with
          | Some s -> `String s
          | None ->
            Option.value (Par_code_ui.tool_arguments tid) ~default:(`Assoc [])
        in
        Hashtbl.remove tool_args_buf tid;
        Some (`Completed (tool_name, args_json, result_preview))
      | Types.Tool_failed { task_id; tool_name; _ }, Some _ ->
        let tid = Types.Task_id.to_string task_id in
        let args_json =
          match Hashtbl.find_opt tool_args_buf tid with
          | Some s -> `String s
          | None ->
            Option.value (Par_code_ui.tool_arguments tid) ~default:(`Assoc [])
        in
        Hashtbl.remove tool_args_buf tid;
        Some (`Failed (tool_name, args_json))
      | _ -> None
    in
    (match evt with
     | Types.Tool_invoked { task_id; _ } ->
       Hashtbl.replace active_tools (Types.Task_id.to_string task_id) ()
     | Types.Tool_completed { task_id; _ }
     | Types.Tool_failed { task_id; _ } ->
       Hashtbl.remove active_tools (Types.Task_id.to_string task_id)
     | _ -> ());
    (* Every tool event renders through [render_tool_event]: a failed call is
       one row like a successful one, instead of the legacy bare
       "-> name x (0.0ms)" line that duplicated the row. *)
    Par_code_ui.render_tool_event ui evt;
    (match evt with
     | Types.Tool_completed _ | Types.Tool_failed _ -> flush_pending_warnings ()
     | _ -> ());
    (match doom_input, doom with
     | Some (`Completed (tool_name, args_json, result_preview)), Some d ->
       let action = Par_code_doom_loop.record d {
         tool_name; args_json;
         output = result_preview; failed = false
       } in
       (match action with
        | Par_code_doom_loop.Nudge msg -> warning_after_tools msg
        | Force_judge msg ->
          on_doom_action (Force_judge msg); warning_after_tools msg
        | Abort msg ->
          (* v0.15.4: the REPL's cancel path prints the one abort line; the
             same abort rendered here too and appeared twice. *)
          on_doom_action (Abort msg)
        | Continue -> ())
     | Some (`Failed (tool_name, args_json)), Some d ->
       let action = Par_code_doom_loop.record d {
         tool_name; args_json;
         output = None; failed = true
       } in
       (match action with
        | Par_code_doom_loop.Nudge msg -> warning_after_tools msg
        | Force_judge msg ->
          on_doom_action (Force_judge msg); warning_after_tools msg
        | Abort msg ->
          (* v0.15.4: same as [Tool_completed] — the REPL reports the abort. *)
          on_doom_action (Abort msg)
        | Continue -> ())
     | _ -> ())

let print_help (ui : Par_code_ui.backend) () =
  Par_code_ui.render_help ui

(* v0.18: one line closes every model turn: which model answered, how long it
   took, and how many tokens it spent. Without it a long transcript has no
   visible boundary between turns. *)
type turn_outcome = [ `Ok | `Cancelled | `Failed ]

let format_turn_footer ~(model : string) ~(elapsed : float) ~(tokens : int)
    ~(outcome : turn_outcome) : string =
  let model =
    if String.length model > 30 then String.sub model 0 29 ^ "\xe2\x80\xa6"
    else model
  in
  let parts =
    [ model; Printf.sprintf "%.1fs" elapsed ]
    @ (match outcome with
       | `Ok -> if tokens > 0 then [ Printf.sprintf "%d tok" tokens ] else []
       | `Cancelled -> [ "cancelled" ]
       | `Failed -> [ "failed" ])
  in
  "  \xe2\x94\x94 " ^ String.concat " \xc2\xb7 " parts

let render_turn_footer (ui : Par_code_ui.backend) ~model ~elapsed ~tokens
    ~outcome =
  Par_code_ui.render_line ui
    (Par_code_ui.text (format_turn_footer ~model ~elapsed ~tokens ~outcome)
       ~style:(Par_code_ui.style ~dim:true ()))

let format_health (ui : Par_code_ui.backend) (h : Types.health_status) =
  let runtime_label = if h.Types.runtime_alive then "alive" else "DEAD" in
  let persistence_label = if h.Types.persistence_ok then "ok" else "FAILING" in
  Par_code_ui.render_notice ui (Printf.sprintf "  Runtime:    %s" runtime_label);
  Par_code_ui.render_notice ui (Printf.sprintf "  Persistence: %s" persistence_label)

type resume_target =
  | No_prior
  | Resume_most_recent
  | Resume_of of string

(* v0.15.7: bare [-c] means "continue the most recent session", matching the
   habit other agent CLIs trained. [-r] always means that; an explicit
   [-c <id>] still picks one session. [-r] wins when both are given. *)
let resume_target_of_cli ~(resume : bool) ~(continue : string option) :
    resume_target =
  match resume, continue with
  | true, _ -> Resume_most_recent
  | false, Some "" -> Resume_most_recent
  | false, Some id -> Resume_of id
  | false, None -> No_prior

let load_initial_conv (ui : Par_code_ui.backend) (rt : Runtime.runtime) (target : resume_target) : Types.conversation option =
  match target with
  | No_prior -> None
  | Resume_most_recent ->
    (match Par_code_session.load_most_recent_scoped () with
     | Ok (Some (sid, conv)) ->
       (* v0.15.7: adopt the resumed session id, not just its messages, so the
          next turns append to the same conversation (the explicit -c <id>
          path already does this through Runtime.load_conversation). *)
       (try Runtime.set_session_id rt sid with _ -> ());
       Par_code_ui.render_notice ui (Printf.sprintf "Resumed most recent session: %s" sid);
       Some (Par_code_payload.sanitize conv)
     | Ok None -> Par_code_ui.render_warning ui "No prior session found."; None
     | Error e -> Par_code_ui.render_error ui (Printf.sprintf "Failed to load session: %s" e); None)
  | Resume_of id_or_prefix ->
    (match Par_code_session.resolve_id id_or_prefix with
     | Error msg -> Par_code_ui.render_error ui msg; None
     | Ok sid ->
       (match Runtime.load_conversation rt sid with
        | Ok (Some conv) ->
          Par_code_ui.render_notice ui (Printf.sprintf "Resumed session: %s" sid);
          Some (Par_code_payload.sanitize conv)
        | Ok None -> Par_code_ui.render_error ui (Printf.sprintf "Session not found: %s" sid); None
        | Error e -> Par_code_ui.render_error ui (Printf.sprintf "Failed to load session %s: %s" sid (Par_code_setup.error_to_string e)); None))

let build_memory_appendix (mem_db : Par_code_memory.t option) =
  let allowed =
    match Par_code_config.load () with
    | Some cfg -> Par_code_config.memory_allowed_for_active cfg
    | None -> false
  in
  if not allowed then None
  else
    match mem_db with
    | Some t ->
      let project_id = Par_code_memory.resolve_project_id () in
      let index = Par_code_memory.render_index t ~project_id in
      if index = "" then None else Some ("\n\n## Project Memory\n\n" ^ index)
    | None -> None

(* #79: user/project instruction files are read every turn so edits to
   AGENTS.md / CLAUDE.md take effect without restarting the session. *)
let build_instructions_appendix () =
  let project_root = Par_code_memory.resolve_project_id () in
  let config_dir = Par_code_config.config_dir () in
  Par_code_instructions.render ~project_root ~config_dir ()

let join_appendices (parts : string option list) : string option =
  match List.filter_map Fun.id parts with
  | [] -> None
  | pieces -> Some (String.concat "\n\n" pieces)

(* #74: prefer the full latest checkpoint brief; if there is no usable
   checkpoint, keep the original/latest user requests from the conversation. *)
let compaction_summary
    ~(checkpoint : Par_code_checkpoint.checkpoint_entry option)
    (conv : Par.Types.conversation) : string =
  let from_checkpoint =
    match checkpoint with
    | Some entry -> Par_code_checkpoint.render_entry_brief entry
    | None -> ""
  in
  if String.trim from_checkpoint <> "" then from_checkpoint
  else Par_code_context.fallback_summary conv

(* ── Session cost tracking ──────────────────────────────────────────────── *)

type cost_state = {
  llm_calls : int;
  prompt_tokens : int;
  completion_tokens : int;
  total_tokens : int;
}

let empty_cost = {
  llm_calls = 0;
  prompt_tokens = 0;
  completion_tokens = 0;
  total_tokens = 0;
}

let add_usage (state : cost_state) (usage : Types.usage_stats) : cost_state = {
  llm_calls = state.llm_calls + 1;
  prompt_tokens = state.prompt_tokens + usage.Types.prompt_tokens;
  completion_tokens = state.completion_tokens + usage.Types.completion_tokens;
  total_tokens = state.total_tokens + usage.Types.total_tokens;
}

let add_generate_usage (state : cost_state) (total_tokens : int option) : cost_state = {
  state with
  llm_calls = state.llm_calls + 1;
  total_tokens = state.total_tokens + Option.value total_tokens ~default:0;
}

let format_cost_output ~cost ~context_tokens ~turn_count ~metrics =
  let b = Buffer.create 256 in
  Buffer.add_string b "Session usage:\n";
  Buffer.add_string b (Printf.sprintf "  LLM calls:        %d\n" cost.llm_calls);
  Buffer.add_string b (Printf.sprintf "  Prompt tokens:    %d\n" cost.prompt_tokens);
  Buffer.add_string b (Printf.sprintf "  Output tokens:    %d\n" cost.completion_tokens);
  Buffer.add_string b (Printf.sprintf "  Total tokens:     %d\n" cost.total_tokens);
  Buffer.add_string b (Printf.sprintf "  Context size:     %d tokens (current)\n" context_tokens);
  Buffer.add_string b (Printf.sprintf "  Turns completed:  %d\n" turn_count);
  Buffer.add_string b "\nOperational metrics:\n";
  List.iter (fun (k, v) ->
    Buffer.add_string b (Printf.sprintf "  %s: %d\n" k v)) metrics;
  Buffer.add_string b "\nNote: excludes async checkpoint/extraction calls.\n";
  Buffer.contents b

(* /cost operational metrics. The SDK's event counters (events_published_total,
   events_dropped_total) are never incremented in 0.12-beta, and the schema /
   budget counters are only populated when a budget is configured. Showing
   those dead zeros made the whole section look broken, so keep the counters
   that are real and add the tools visible to the main agent. *)
let tools_visible_of_agents ~agent_id agents =
  match List.assoc_opt agent_id agents with
  | None -> 0
  | Some names -> List.length (List.sort_uniq String.compare names)

let operational_metrics ~sdk ~tools_visible =
  let keep =
    [ "llm_requests_total"; "task_completed_total";
      "task_failed_total"; "tool_invocations_total" ]
  in
  let base = List.filter (fun (k, _) -> List.mem k keep) sdk in
  base @ [ ("tools_visible", tools_visible) ]

(* --- Payload debug dump (v0.7.3+) ---------------------------------------- *)
(* When the provider rejects a replayed conversation (HTTP 400 / Invalid_input),
   dump the exact messages JSON to disk for byte-level root-cause analysis. *)

let max_payload_dump_files = 5
let max_payload_dump_bytes = 2 * 1024 * 1024

let debug_dir () =
  Filename.concat (Filename.concat (Sys.getenv_opt "HOME" |> Option.value ~default:"/tmp") ".par") "debug"

(** List payload-*.json in [dir], keep newest [keep] by mtime, delete the rest.
    Pure-ish: only touches [dir]; returns the kept paths sorted newest-first.
    Returns [[]] on any failure. *)
let prune_payload_files ~dir ~keep =
  (try
     let entries = Sys.readdir dir |> Array.to_list in
     let is_all_digits s =
       let rec go i = i >= String.length s || (s.[i] >= '0' && s.[i] <= '9' && go (i + 1)) in
       String.length s > 0 && go 0
     in
     let payload_files = List.filter (fun f ->
       String.length f > 13 &&
       String.sub f 0 8 = "payload-" &&
       String.ends_with ~suffix:".json" f &&
       is_all_digits (String.sub f 8 (String.length f - 13))
     ) entries in
     let with_mtime = List.filter_map (fun f ->
       let path = Filename.concat dir f in
       match (Unix.stat path).Unix.st_mtime with
       | mtime -> Some (path, mtime)
       | exception _ -> None
     ) payload_files in
     let sorted = List.sort (fun (_, a) (_, b) -> compare b a) with_mtime in
     let keep_list, delete_list =
       let rec split n acc = function
         | [] -> (List.rev acc, [])
         | rest when n <= 0 -> (List.rev acc, rest)
         | x :: xs -> split (n - 1) (x :: acc) xs
       in
       split keep [] sorted
     in
     List.iter (fun (path, _) ->
       (try Sys.remove path with Sys_error _ -> ())
     ) delete_list;
     List.map fst keep_list
   with _ -> [])

(* Two rejections inside the same second would collide on a seconds-resolution
   filename, and the later dump would overwrite the earlier evidence -- which is
   the one thing this diagnostic exists to prevent. The per-process counter keeps
   the name all-digits, which is exactly what [prune_payload_files] matches on. *)
let payload_dump_seq = ref 0

let dump_payload_debug (ui : Par_code_ui.backend) (conv : Types.conversation) =
  (try
     let dir = debug_dir () in
     (* mkdir -p: on a fresh HOME the parent may not exist yet, and a bare
        [mkdir] would turn the whole dump into a silent no-op. *)
     let rec mkdir_p d =
       if not (Sys.file_exists d) then begin
         mkdir_p (Filename.dirname d);
         (try Unix.mkdir d 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
       end
     in
     (try mkdir_p dir with _ -> ());
     (try Unix.chmod dir 0o700 with Unix.Unix_error _ -> ());
     let ts = int_of_float (Unix.gettimeofday ()) in
     incr payload_dump_seq;
     let path =
       Filename.concat dir
         (Printf.sprintf "payload-%d%03d.json" ts (!payload_dump_seq mod 1000))
     in
     let json = Yojson.Safe.to_string
       (`List (List.map Types.message_to_yojson conv.Types.messages)) in
     let len = String.length json in
     let content =
       if len > max_payload_dump_bytes then
         let truncated = String.sub json 0 max_payload_dump_bytes in
         truncated ^ ",{\"_truncated\":true,\"original_bytes\":" ^ string_of_int len ^ "}]"
       else json
     in
     let oc = open_out path in
     (try Unix.chmod path 0o600 with Unix.Unix_error _ -> ());
     (try output_string oc content; close_out oc
      with exn -> (try close_out oc with _ -> ()); raise exn);
     ignore (prune_payload_files ~dir ~keep:max_payload_dump_files);
     Par_code_ui.render_notice ui (Printf.sprintf "[debug] payload dumped to %s" path)
   with _ -> ())

