(* par_code_repl.ml — Interactive REPL loop.
 *
 * Drives Runtime.invoke with token streaming, slash-command dispatch, and
 * session resume (most-recent / by-id). *)

open Par

open Par_code_repl_io

(* Constructor re-export so existing callers keep using
   [Par_code_repl.Resume_most_recent] etc. *)
type resume_target = Par_code_repl_io.resume_target =
  | No_prior
  | Resume_most_recent
  | Resume_of of string

let run (rt : Runtime.runtime) ~(mem_db : Par_code_memory.t option) ~resume ?goal
    ?max ?update_notice ?startup_warning ?(initial_images = []) () =
  (* v0.15.0: the full-screen interface is the only one; [cmd_chat] sends a
     non-TTY run down the one-shot path before it gets here. *)
  let git_branch =
    try
      let ic = Unix.open_process_in "git rev-parse --abbrev-ref HEAD 2>/dev/null" in
      let line = try input_line ic with End_of_file -> "" in
      ignore (Unix.close_process_in ic);
      String.trim line
    with _ -> ""
  in
  let startup_cfg = Par_code_config.load () in
  let model_name =
    ref
      (match startup_cfg with
       | Some c -> c.Par_code_config.model
       | None -> "")
  in
  (* v0.20.0: with several provider profiles the status bar and turn footer
     say which one the model belongs to. *)
  let profile_name =
    ref
      (match startup_cfg with
       | Some c -> (Par_code_config.active_profile c).name
       | None -> "")
  in
  let multi_profile =
    ref
      (match startup_cfg with
       | Some c -> List.length (Par_code_config.profiles c) > 1
       | None -> false)
  in
  let model_label () =
    if !multi_profile && !profile_name <> "" && !model_name <> "" then
      !profile_name ^ ":" ^ !model_name
    else !model_name
  in
  (* v0.18.12: models listed once are reusable, so /model can open its picker
     during a turn without waiting on the provider's listing route. *)
  let models_cache = ref [] in
  (* v0.15.1: "ctx N%" in the status bar, refreshed with every prompt; the
     updater lives after [conv] is declared. *)
  let ctx_part = ref "" in
  let refresh_status (s : Par_code_screen.t) ~tokens =
    let mode =
      match !Par_code_mode.current with
      | Par_code_mode.Build -> "build"
      | Par_code_mode.Plan -> "plan"
    in
    (* v0.18.11: non-default density is visible, so a folded transcript has an
       explanation on screen. *)
    let mode =
      match Par_code_screen.verbosity s with
      | `Minimal -> mode ^ "\xc2\xb7min"
      | `High -> mode ^ "\xc2\xb7high"
      | `Normal -> mode
    in
    (* v0.15.1: fit the bar to the terminal instead of letting it clip
       mid-word. v0.18.11: [status_bar_text] owns the degradation; the REPL
       only orders the fields by value (branch, context, tokens, then dir). *)
    (* v0.15.2: the bar says where you are. The directory survives longer
       than the token count because it answers "which project am I in". *)
    let dir =
      let c = Sys.getcwd () in
      let base = Filename.basename c in
      let name = if base = "" || base = "." then c else base in
      (* A deep checkout can put a long path here; the tail is what tells you
         which project you are in. *)
      if String.length name > 24 then
        "…" ^ String.sub name (String.length name - 23) 23
      else name
    in
    let extras =
      List.filter (fun x -> x <> "")
        [ dir; Printf.sprintf "%d tok" tokens; !ctx_part; git_branch ]
    in
    (* v0.15.3: the frame is a window now — a title line names the build and the
       project, and the composer carries the mode on its top border. *)
    Par_code_screen.set_header s
      (Printf.sprintf "par %s \xc2\xb7 %s" Par_code_version.version dir);
    Par_code_screen.set_composer_label s mode;
    Par_code_screen.set_status s
      (Par_code_screen.status_bar_text
         ~width:(Par_code_screen.width s -
                 Par_code_selection.text_width (Par_code_permission_menu.status_prefix ()))
         ~model:(model_label ()) ~mode ~extras)
  in
  let screen =
    let s = Par_code_screen.create () in
    Par_code_screen.install_cleanup s;
    Par_code_screen.load_history s
      ~path:(Filename.concat (Par_code_config.config_dir ()) "history");
    (* v0.15.6: Enter during a turn queues the line in the screen; the tool
       event wrapper below hands it to the runtime so the model sees it at the
       next step. *)
    Par_code_ui.set_modal_hook
      (Some (fun ~title ~body ~options ->
           Par_code_screen.ask s ~title ~body ~options));
    (* v0.15.6: the edit approval keeps its diff colours. *)
    Par_code_ui.set_styled_modal_hook
      (Some (fun ~title ~body ~options ->
           Par_code_screen.ask_styled s ~title ~body ~options));
    Par_code_ui.set_multi_modal_hook
      (Some (fun ~title ~items ->
           Par_code_screen.ask_multi_select s ~title ~items));
    s
  in
  (* v0.19.0: exactly one fiber may write the terminal. While a turn/shell
     ticker is active it owns the paint; the backend sink only appends.
     Outside a ticker (idle notices, command output) the sink paints once. *)
  let ticker_painters = ref 0 in
  let ui =
    Par_code_ui.create_screen_backend ~sink:(fun img ->
        Par_code_screen.append_truncated screen img;
        if !ticker_painters = 0 then Par_code_screen.render screen)
  in
  Par_code_ui.install_notification_queue ();
  let drain_notices () = Par_code_ui.drain_notifications ui in
  (* A store whose memories predate the vector index needs a rebuild; say so in
     the transcript. Startup text printed to stdout is wiped by the first
     frame, so the note has to travel with the store handle. *)
  (match mem_db with
   | Some t ->
     (match Par_code_memory.backfill_note t with
      | Some note -> Par_code_ui.notify_warning note
      | None ->
        if Par_code_memory.pending_backfill t > 0 then
          Par_code_ui.notify_warning
            (Printf.sprintf
               "[memory] %d memories have no vector yet; run `par memory reindex` to build the index (keyword search stays available)"
               (Par_code_memory.pending_backfill t))
        else ())
   | None -> ());
  let active_flow_runs : (string, unit) Hashtbl.t = Hashtbl.create 8 in
  let remember_active_flow id = Hashtbl.replace active_flow_runs id () in
  let forget_active_flow id = Hashtbl.remove active_flow_runs id in
  let active_flow_ids () =
    Hashtbl.fold (fun id () acc -> id :: acc) active_flow_runs []
  in
  let roles_text roles =
    match roles with [] -> "(none)" | roles -> String.concat ", " roles
  in
  let workflow_event_notices = function
    | Types.Workflow_started { workflow_run_id } ->
      let id = Types.Workflow_run_id.to_string workflow_run_id in
      remember_active_flow id;
      [ Printf.sprintf "[event] workflow %s started" id ]
    | Types.Workflow_completed { workflow_run_id } ->
      let id = Types.Workflow_run_id.to_string workflow_run_id in
      forget_active_flow id;
      [ Printf.sprintf "[event] workflow %s completed" id ]
    | Types.Workflow_failed { workflow_run_id; error } ->
      let id = Types.Workflow_run_id.to_string workflow_run_id in
      forget_active_flow id;
      [ Printf.sprintf "[event] workflow %s failed: %s" id
          (Par_code_setup.error_to_string error) ]
    | Types.Approval_requested { prompt; allowed_roles } ->
      let active = active_flow_ids () in
      let matching =
        active
        |> List.filter (fun id ->
               match
                 Runtime.get_workflow_status rt
                   (Types.Workflow_run_id.of_string id)
               with
               | Ok (Types.Wf_suspended cp) ->
                 (match cp.allowed_roles with
                  | Some roles -> roles = allowed_roles
                  | None -> true)
               | _ -> false)
        |> List.sort String.compare
      in
      (match matching with
       | [] ->
         [ Printf.sprintf "[event] approval requested: %s (roles: %s)" prompt
             (roles_text allowed_roles) ]
       | [id] when List.length active = 1 ->
         [ Printf.sprintf
             "[event] approval requested for %s: %s (allowed roles: %s; status: suspended (waiting for approval)); run /flow approve %s <role>"
             id prompt (roles_text allowed_roles) id ]
       | _ ->
         [ "[event] approval requested by one of several workflows. Check /flow status <id> before approving." ])
    | _ -> []
  in
  let report = Par_code_turn_report.create () in
  Par_code_ui.set_event_hook
    (Some (fun evt ->
         Par_code_turn_report.observe report evt;
         List.iter Par_code_ui.notify_event (workflow_event_notices evt)));
  let pending_images = ref initial_images in
  (match startup_warning with
   | Some msg -> Par_code_ui.render_warning ui msg
   | None -> ());
  let protected_image_prefixes () =
    let ws = Runtime.workspace rt in
    ws.Par.Workspace.policy.Par.Workspace.sensitive_prefixes
  in
  List.iter
    (fun (image : Par_code_image.t) ->
       Par_code_ui.render_notice ui
         ("[image] queued " ^ Par_code_image.label image))
    initial_images;
  (* v0.15.8: the startup update notice lives in the transcript. It used to be
     printed to stdout before notty took the screen, which wiped it. *)
  (match update_notice with
   | Some tag ->
     Par_code_screen.append_truncated screen
       (Par_code_ui.textf
          "info: par %s is available (current: %s). Run 'par upgrade'."
          tag Par_code_version.version)
   | None -> ());
  (* v0.15.1: stream the unfinished line. The markdown machine emits a line at
     a time, so without this hook the frame only moved in whole-line bursts.
     v0.18.1: the sink only updates state. Painting from the provider callback
     while the turn ticker also paints means two fibers write the same Notty
     terminal; on macOS that wedged the whole screen after submitting. The
     ticker repaints every 150 ms during a turn, which is the streaming cadence. *)
  Par_code_ui.set_partial_sink ui (fun s ->
      Par_code_screen.set_partial screen s);
  (* v0.15.1: tool lines for one turn collect in the screen and fold when the
     answer starts, so a long tool sequence cannot bury the reply. *)
  Par_code_ui.set_tool_hooks
    ~line:(fun name key img -> Par_code_screen.append_tool_line screen ~name ~key img)
    ~replace:(fun key img detail ->
      Par_code_screen.replace_tool_line screen ~key ~detail img)
    ~flush:(fun () -> Par_code_screen.flush_tools screen);
  (* v0.18.6: a long think says what it is about in the busy line. *)
  Par_code_ui.set_thinking_hook
    (Some (fun s -> Par_code_screen.set_activity screen s));
  (* v0.7.3 W5: per-invoke cancellation state. turn_token_ref holds the
     current turn's token while Runtime.invoke is in flight (cleared in a
     Fun.protect finally, Oracle R3(b)); in_invoke/cancel_pending drive the
     SIGINT ladder (reset at every execute_turn entry). Declared before the
     progress ticker, which cancels the turn on Esc. *)
  let turn_token_ref : Types.cancellation_token option ref = ref None in
  let in_invoke = ref false in
  let cancel_pending = ref false in
  (* A turn blocks the main fiber inside [invoke]; Eio keeps other fibers
     running, so a ticker can keep the status line moving (spinner + elapsed)
     even when the provider sends nothing for a while. *)
  let with_progress ?(handle_keys = true) ?(interruptible = true) f =
    Par_code_screen.clear_cancel_request screen;
    Par_code_screen.set_busy_interruptible screen interruptible;
    cancel_pending := false;
    let finished = ref false in
    (match Par_code_setup.clock () with
     | Some clock ->
       incr ticker_painters;
       Eio.Fiber.fork
         ~sw:(Par.Runtime.cancellation_root rt)
         (fun () ->
            let frames =
              [| "\xe2\xa0\x8b"; "\xe2\xa0\x99"; "\xe2\xa0\xb9"; "\xe2\xa0\xb8";
                 "\xe2\xa0\xbc"; "\xe2\xa0\xb4"; "\xe2\xa0\xa6"; "\xe2\xa0\xa7";
                 "\xe2\xa0\x87"; "\xe2\xa0\x8f" |]
            in
            let start = Unix.gettimeofday () in
            let i = ref 0 in
            while not !finished do
              (try Eio.Time.sleep clock 0.15 with _ -> ());
              if not !finished then
                (* v0.15.6: one bad tick must not kill the only reader the turn
                   has. Log it and keep the loop alive. *)
                (try
                   drain_notices ();
                   incr i;
                   let overlay = Par_code_screen.overlay_open screen in
                   let cancel_now =
                     interruptible
                     &&
                     (Par_code_screen.take_cancel_request screen
                      || (not overlay
                          && Par_code_screen.poll_interrupt ~handle_keys screen))
                   in
                   (if cancel_now then begin
                      cancel_pending := true;
                      match !turn_token_ref with
                      | Some tok ->
                        Par.Cancellation.request_cancel tok Types.User_cancelled
                      | None -> ()
                    end);
                   let elapsed = Unix.gettimeofday () -. start in
                   let activity = Par_code_screen.activity screen in
                   let label =
                     frames.(!i mod Array.length frames)
                     ^ (if activity = "" then "" else " " ^ activity)
                   in
                   Par_code_screen.set_busy screen
                     (if elapsed < 2.0 then label
                      else Printf.sprintf "%s %.0fs" label elapsed);
                   if not overlay then
                     (try Par_code_screen.render screen with _ -> ())
                 with exn ->
                   Printf.eprintf "[tui] progress tick: %s\n%!"
                     (Printexc.to_string exn))
            done)
     | None -> ());
    Fun.protect
      ~finally:(fun () ->
        finished := true;
        if !ticker_painters > 0 then decr ticker_painters;
        Par_code_screen.set_busy screen "";
        Par_code_screen.set_busy_interruptible screen true;
        cancel_pending := false)
      f
  in
  (* v0.18: provider requests cancel natively, so this race is only used for
     the synchronous workflow start, which has no cancellation token. *)
  (* v0.18.8: [!command] keeps the frame alive while it runs and lets Esc or
     Ctrl-C stop just that child. The shell module has no clock, so the ticker
     owns the timer and the render pass; output lines reach the transcript
     from the command's own fiber and never paint directly. *)
  let with_shell_progress f =
    let cancel = ref false in
    let finished = ref false in
    (match Par_code_setup.clock () with
     | Some clock ->
       incr ticker_painters;
       Eio.Fiber.fork
         ~sw:(Par.Runtime.cancellation_root rt)
         (fun () ->
            let start = Unix.gettimeofday () in
            while not !finished do
              (try Eio.Time.sleep clock 0.15 with _ -> ());
              if not !finished then
                (try
                   drain_notices ();
                   let overlay = Par_code_screen.overlay_open screen in
                   if
                     (not overlay)
                     && Par_code_screen.poll_interrupt ~handle_keys:false screen
                   then cancel := true;
                   let elapsed = Unix.gettimeofday () -. start in
                   Par_code_screen.set_busy screen
                     (Printf.sprintf "[shell] %.1fs" elapsed);
                   if not overlay then Par_code_screen.render screen
                 with _ -> ())
            done)
     | None -> ());
    Fun.protect
      ~finally:(fun () ->
        finished := true;
        if !ticker_painters > 0 then decr ticker_painters;
        Par_code_screen.set_busy screen "")
      (fun () -> f ~cancelled:(fun () -> !cancel))
  in
  (* v0.18.4: best-of-N can legitimately take minutes (three tool-using
     candidates plus a selector call). A deadline guarantees the turn ends
     instead of looking frozen forever, and the progress callback keeps the
     busy line moving while candidates run. *)
  let with_deadline ~seconds ~on_timeout f =
    match Par_code_setup.clock () with
    | None -> f ()
    | Some clock ->
      let result = ref None in
      Eio.Fiber.first
        (fun () -> result := Some (f ()))
        (fun () -> Eio.Time.sleep clock seconds);
      (match !result with Some v -> v | None -> on_timeout ())
  in
  (* v0.5.5 P0 #2: tag every save with the current project scope so that
     `par session list` / `par -r` / `par --continue <prefix>` filter
     correctly. PAR SDK 0.8.3 surfaced ?scope through Runtime.save_conversation. *)
  let scope = Par_code_memory.resolve_project_id () in
  (* v0.15.3: the frame header names the build, so the transcript
     no longer opens with a banner line. *)
  ();
  let conv : Types.conversation option ref = ref (load_initial_conv ui rt resume) in
  let session_id = ref (Some (Runtime.get_session_id rt)) in
  let review_db = Par_code_session.persistence_path () in
  let activate_review sid =
    Par_code_review_policy.activate ~db_path:review_db ~scope ~sid;
    Par_code_review_policy.configure
      (Option.value startup_cfg ~default:Par_code_config.default)
  in
  let turn_count = ref 0 in
  (* (unreleased): exiting only rewrites the conversation when it changed since the
     last save. Every turn already saves; on a 620 MB conversation the
     redundant exit write cost ~5 s (measured on a phone). [conv] is replaced
     by a fresh record on every turn, so physical inequality is the dirty bit. *)
  let saved_conv : Types.conversation option ref = ref !conv in
  let saving = ref false and stop_after_save = ref false in
  let snapshot_ready = ref false in
  let clear_queued_input () =
    let local = Par_code_screen.clear_queued_input screen in
    local + List.length (Runtime.drain_steering rt)
  in
  let drop_session_input () =
    if clear_queued_input () > 0 then
      Par_code_ui.render_warning ui
        "Queued input was not sent. Press Up to review it before sending again."
  in
  let stop_automation () =
    stop_after_save := true;
    Par_code_goal.clear_done_signal ();
    ignore (clear_queued_input ());
    match !Par_code_goal.current with
    | Some g when g.status = Par_code_goal.Active -> Par_code_goal.pause_goal ()
    | _ -> ()
  in
  let save_conv () =
    match !conv, !session_id with
    | Some c, Some sid ->
      let pending = Par_code_session.with_turn_count c !turn_count in
      conv := Some pending;
      let write () =
        Result.bind (Par_code_review_policy.flush ()) (fun () ->
          Par_code_turn_save.write rt ~scope ~session_id:sid pending)
      in
      saving := true;
      Fun.protect ~finally:(fun () -> saving := false) (fun () ->
        Par_code_turn_save.interactive ~screen ~ui ~write ~session_id:sid
          ~turn:!turn_count ~snapshot:!snapshot_ready ~stopped:stop_after_save
          ~stop:stop_automation pending;
        saved_conv := !conv)
    | None, _ -> ()
    | Some _, None -> failwith "Missing active session"
  in
  let save_conv_if_dirty () = if !conv != !saved_conv then save_conv () in
  let orphans =
    ref
      (match Runtime.list_orphaned_invoke_infos rt with
       | Ok infos ->
         (match Par_code_session.scoped_orphans ~workspace:(Runtime.workspace rt)
                  ~scope infos with
          | Ok scoped -> scoped
          | Error msg -> Par_code_ui.render_warning ui ("[resume] " ^ msg); [])
       | Error e ->
         Par_code_ui.render_error ui
           (Printf.sprintf "[resume] could not list interrupted runs: %s"
              (Par_code_setup.error_to_string e));
         [])
  in
  let last_flow : string option ref = ref None in
  let set_recovery_state () =
    Par_code_screen.set_recovery_orphans screen ~restore_available:true
      !orphans
  in
  set_recovery_state ();
  let drop_orphan_local id =
    orphans :=
      List.filter
        (fun (info : Par.Types.orphaned_invoke_info) ->
          info.invoke_id <> id)
        !orphans;
    set_recovery_state ()
  in
  let pick_orphan ~title runs =
    match runs with
    | [] -> None
    | [ info ] when List.length !orphans = 1 -> Some info
    | runs ->
      let choices =
        List.map2
          (fun info label -> (label, info))
          runs
          (Par_code_recovery.picker_items ~now:(Unix.gettimeofday ()) runs)
      in
      let items = List.map fst choices in
      (match
         Par_code_screen.pick screen ~title ~items ~initial:0
           ()
       with
       | None -> None
       | Some label -> List.assoc_opt label choices)
  in
  let select_orphan ~title requested =
    if requested <> "" then Par_code_recovery.resolve ~prefix:requested !orphans
    else
      let available = List.filter (fun (info : Types.orphaned_invoke_info) ->
        info.status = Types.Interrupted) !orphans in
      match available with
      | [] -> Error "All pending runs are waiting for approval."
      | _ ->
        (match pick_orphan ~title available with
         | None -> Error "No run selected."
         | Some info -> Ok info)
  in
  let confirm_discard () =
    let body = Par_code_recovery.discard_details ~now:(Unix.gettimeofday ()) !orphans in
    Par_code_screen.ask screen ~title:"Discard interrupted recovery?"
      ~body ~options:[ ("y", "discard"); ("n", "cancel") ]
    = Some "y"
  in
  let memory_find t ~project_id id =
    match Par_code_memory.resolve_memory_id t ~project_id id with
    | Error msg -> Error msg
    | Ok full_id ->
      (match Par_code_memory.list t ~project_id ~limit:10000 () with
       | Error (`Db_error msg) -> Error msg
       | Ok memories ->
         (match
            List.find_opt
              (fun (m : Par_code_memory.memory) -> m.id = full_id)
              memories
          with
          | Some m -> Ok m
          | None -> Error (Printf.sprintf "memory #%s not found" full_id)))
  in
  let handle_memory_command args =
    let handle_consent allow =
      match Par_code_config.load () with
      | None ->
        Par_code_ui.render_error ui
          (Par_code_i18n.t "memory.consent.no_provider")
      | Some cfg ->
        let p, base, _ = Par_code_config.active_memory_status cfg in
        let updated = Par_code_config.set_memory_consent cfg p allow in
        (try
           Par_code_config.save updated;
           let msg =
             Par_code_i18n.ts
               (if allow then "memory.consent.enabled"
                else "memory.consent.disabled")
               [ p.name; base ]
           in
           if allow then Par_code_ui.render_success ui msg
           else Par_code_ui.render_notice ui msg
         with exn ->
           Par_code_ui.render_error ui
             (Par_code_i18n.ts "memory.consent.save_failed"
                [ Printexc.to_string exn ]))
    in
    let handle_embedding_consent action =
      match Par_code_config.load () with
      | None ->
        Par_code_ui.render_error ui
          (Par_code_i18n.t "memory.consent.no_provider")
      | Some cfg ->
        (match Par_code_embedding.consent_endpoint cfg with
         | None ->
           Par_code_ui.render_notice ui
             (Par_code_i18n.t "memory.embedding_consent.none")
         | Some endpoint ->
           let current = Par_code_config.embedding_memory_allowed cfg endpoint in
           let render current =
             let state =
               Par_code_i18n.t
                 (if current then "memory.embedding_consent.on"
                  else "memory.embedding_consent.off")
             in
             Par_code_ui.render_notice ui
               (Par_code_i18n.ts "memory.embedding_consent.status"
                  [ endpoint; state ])
           in
           (match action with
            | `Status -> render current
            | `Set allow ->
              if Par_code_config.is_loopback_base endpoint then
                render true
              else
                let updated =
                  Par_code_config.set_embedding_memory_consent cfg endpoint allow
                in
                (try
                   Par_code_config.save updated;
                   render
                     (Par_code_config.embedding_memory_allowed updated endpoint);
                   Par_code_ui.render_notice ui
                     (Par_code_i18n.t "memory.embedding_consent.saved")
                 with exn ->
                   Par_code_ui.render_error ui
                     (Par_code_i18n.ts "memory.consent.save_failed"
                        [ Printexc.to_string exn ]))))
    in
    let parsed = Par_code_memory_ui.parse args in
    match parsed with
    | Par_code_memory_ui.Consent_status ->
      (match Par_code_config.load () with
       | None ->
         Par_code_ui.render_error ui
           (Par_code_i18n.t "memory.consent.no_provider")
       | Some cfg ->
         let p, base, allowed = Par_code_config.active_memory_status cfg in
         let state =
           Par_code_i18n.t
             (if allowed then "memory.state.on" else "memory.state.off")
         in
         Par_code_ui.render_notice ui
           (Par_code_i18n.ts "memory.consent.status"
              [ state; p.name; base ]))
    | Par_code_memory_ui.Consent_on -> handle_consent true
    | Par_code_memory_ui.Consent_off -> handle_consent false
    | Par_code_memory_ui.Embedding_consent_status ->
      handle_embedding_consent `Status
    | Par_code_memory_ui.Embedding_consent_on ->
      handle_embedding_consent (`Set true)
    | Par_code_memory_ui.Embedding_consent_off ->
      handle_embedding_consent (`Set false)
    | _ ->
    match mem_db with
    | None ->
      Par_code_ui.render_warning ui "[memory] memory database unavailable"
    | Some t ->
      let project_id = Par_code_memory.resolve_project_id () in
      match parsed with
      | Par_code_memory_ui.Help ->
        Par_code_ui.render_notice ui Par_code_memory_ui.usage
      | Par_code_memory_ui.Invalid msg ->
        Par_code_ui.render_error ui ("[memory] " ^ msg);
        Par_code_ui.render_notice ui Par_code_memory_ui.usage
      | Par_code_memory_ui.List limit_opt ->
        let limit = Option.value ~default:30 limit_opt in
        (match Par_code_memory.list t ~project_id ~limit () with
         | Error (`Db_error msg) ->
           Par_code_ui.render_error ui (Printf.sprintf "[memory] %s" msg)
         | Ok [] ->
           Par_code_ui.render_notice ui "No memories found for this project."
         | Ok memories ->
           Par_code_ui.render_notice ui
             (Par_code_memory_ui.format_table memories);
           Par_code_ui.render_notice ui
             "Use /memory show <id>, /memory forget <id>, /memory search <query>, or /memory export [path].")
      | Par_code_memory_ui.Search query ->
        (match Par_code_memory.recall t ~project_id ~query ~limit:10 () with
         | Error (`Db_error msg) ->
           Par_code_ui.render_error ui (Printf.sprintf "[memory] %s" msg)
         | Ok [] ->
           Par_code_ui.render_notice ui
             (Printf.sprintf "No memories matched '%s'." query)
         | Ok memories ->
           Par_code_ui.render_notice ui
             (Par_code_memory_ui.format_table
                ~title:(Printf.sprintf "Memory search: %s" query) memories))
      | Par_code_memory_ui.Show id ->
        (match memory_find t ~project_id id with
         | Ok m ->
           Par_code_ui.render_notice ui (Par_code_memory_ui.format_detail m)
         | Error msg -> Par_code_ui.render_error ui ("[memory] " ^ msg))
      | Par_code_memory_ui.Forget id ->
        (match memory_find t ~project_id id with
         | Error msg -> Par_code_ui.render_error ui ("[memory] " ^ msg)
         | Ok m ->
           let body =
             String.split_on_char '\n'
               (Par_code_memory_ui.format_table ~title:"Forget memory" [ m ])
             @ [ "This permanently removes the memory from this project." ]
           in
           let answer =
             Par_code_screen.ask screen ~title:"Forget memory?"
               ~body ~options:[ ("y", "forget"); ("n", "cancel") ]
           in
           if answer = Some "y" then
             (match Par_code_memory.forget t ~id:m.id with
              | Ok () ->
                Par_code_ui.render_success ui
                  (Printf.sprintf "Forgot memory #%s"
                     (String.sub m.id 0 (min 8 (String.length m.id))))
              | Error (`Db_error msg) ->
                Par_code_ui.render_error ui (Printf.sprintf "[memory] %s" msg))
           else Par_code_ui.render_notice ui "[memory] cancelled")
      | Par_code_memory_ui.Export path_opt ->
        let path = Option.value ~default:"MEMORY.md" path_opt in
        let md = Par_code_memory.export_markdown t ~project_id in
        if md = "" then
          Par_code_ui.render_notice ui "No memories to export."
        else begin
          let dir = Filename.dirname path and base = Filename.basename path in
          try
            let tmp = Filename.temp_file ~temp_dir:dir (base ^ ".") ".tmp" in
            (try
               let oc = open_out_bin tmp in
               Fun.protect
                 ~finally:(fun () -> close_out_noerr oc)
                 (fun () -> output_string oc md);
               Sys.rename tmp path
             with exn ->
               (try Sys.remove tmp with _ -> ());
               raise exn);
            Par_code_ui.render_success ui
              (Printf.sprintf "Exported project memories to %s" path)
          with Sys_error msg ->
            Par_code_ui.render_error ui
              (Printf.sprintf "[memory] export failed: %s" msg)
        end
      | Par_code_memory_ui.Consent_status
      | Par_code_memory_ui.Consent_on
      | Par_code_memory_ui.Consent_off
      | Par_code_memory_ui.Embedding_consent_status
      | Par_code_memory_ui.Embedding_consent_on
      | Par_code_memory_ui.Embedding_consent_off -> assert false
  in
  let discard_orphans ids =
    let remaining, failures =
      Par_code_recovery.discard_all !orphans ~forget:(fun id ->
        if not (List.mem id ids) then Ok ()
        else
          match Runtime.discard_orphaned_invoke rt ~invoke_id:id with
          | Ok () -> Ok ()
          | Error e -> Error (Par_code_setup.error_to_string e))
    in
    orphans := remaining;
    set_recovery_state ();
    List.iter
      (fun (id, msg) ->
        Par_code_ui.render_error ui
          (Printf.sprintf "[resume] could not drop %s: %s" id msg))
      failures;
    if failures = [] then
      Par_code_ui.render_success ui
        (if List.length ids = 1 then "[resume] dropped 1 run"
         else Printf.sprintf "[resume] dropped %d runs" (List.length ids))
    else
      Par_code_ui.render_warning ui
        (Printf.sprintf "[resume] kept %d run(s) after partial cleanup"
           (List.length failures))
  in
  let replay_conversation ?(initial = false) ~sid (c : Types.conversation) =
    if not initial then Par_code_screen.reset_transcript screen;
    let omitted = Par_code_session.replay_omitted c.messages in
    Par_code_screen.show_history screen ~sid ~omitted c.messages
  in
  let request_overhead_tokens () =
    match
      Runtime.list_agents rt
      |> List.find_opt (fun (a : Types.agent_config) ->
             a.Types.id = Par_code_setup.agent_id)
    with
    | None -> 0
    | Some a ->
      Par_code_context.request_overhead_tokens
        ~system_prompt:(Types.prompt_text a.Types.system_prompt)
        ~tools:a.Types.tools
  in
  let update_ctx () =
    let window =
      match Par_code_config.load () with
      | Some c -> Stdlib.max 1 c.Par_code_config.context_window_tokens
      | None -> 128000
    in
    ctx_part :=
      (match !conv with
       | Some c ->
         let used =
           Par_code_context.token_estimate
             ~overhead_tokens:(request_overhead_tokens ()) c
         in
         Printf.sprintf "ctx %d%%" (Stdlib.min 100 (used * 100 / window))
       | None -> "")
  in
  let is_first_turn = ref true in
  let first_turn_appendix = ref None in
  (* v0.4.1 Pillar A: throttle flag — set true while a checkpoint fiber is in
     flight, false otherwise. Prevents stacking background LLM calls if user
     hammers turns faster than the checkpoint LLM responds. Reset by the fiber
     on every exit path (Ok/Error/exn) via Fun.protect. *)
  let in_flight_checkpoint = ref false in
  let cost = ref empty_cost in
  let last_turn_tokens = ref 0 in
  let session_warning_level = ref 0 in
  let turn_warning_shown = ref false in
  let session_cost_snapshot () =
    match !session_id with
    | Some sid when String.trim sid <> "" ->
      Par_code_cost.current_snapshot ~session_id:sid
    | _ -> Par_code_cost.empty_snapshot
  in
  Par_code_screen.set_resize_hook screen
    (Some
       (fun () ->
         refresh_status screen ~tokens:!cost.Par_code_repl_io.total_tokens));
  let last_plan_path : string option ref = ref None in
  let goal_feedback : string option ref = ref None in
  let invoke_start_time = ref 0.0 in
  let hit_cap = ref false in
  let no_progress_streak = ref 0 in
  (* v0.7.3 W6: invoke-error streak (Oracle R1/B16) — reset on Ok,
     untouched on Cancelled, blocks the goal at 2. *)
  let consecutive_invoke_errors = ref 0 in
  let loaded_cfg = Par_code_config.load () in
  (* v0.18.2: transcript density from the config; /verbosity changes it live. *)
  let verbosity =
    ref
      (match loaded_cfg with
       | Some c -> Par_code_screen.verbosity_of_string c.Par_code_config.verbosity
       | None -> `Normal)
  in
  Par_code_screen.set_verbosity screen !verbosity;
  (* v0.18.10: plain drag selects text by default; [mouse_drag = "scroll"]
     restores drag-to-scroll for terminals that encode finger drags as drags. *)
  Par_code_screen.set_mouse_drag screen
    (match loaded_cfg with
     | Some c -> c.Par_code_config.mouse_drag
     | None -> Par_code_config.default.mouse_drag);
  (* v0.18.12: setting commands apply during a turn, the way Claude Code runs
     /model and /effort immediately. Interactive pickers keep working because
     the turn's ticker yields while the picker owns the frame.
     v0.20.0: a selection may name a provider profile as [profile/model]. *)
  let current_config () =
    match Par_code_config.load () with
    | Some c -> c
    | None -> Par_code_config.default
  in
  let model_choices (listed : string list) : string list =
    let cfg = current_config () in
    let profiles = Par_code_config.profiles cfg in
    let cache = Par_code_model_cache.load () in
    let configured =
      List.concat_map
        (fun (p : Par_code_providers.profile) ->
           let models =
             match
               Par_code_model_cache.models_for cache ~name:p.name
                 ~base:p.api_base
             with
             | [] -> p.models
             | models -> models
           in
           List.map (fun m -> Par_code_providers.label ~profiles p m) models)
        profiles
    in
    let rec dedupe seen = function
      | [] -> List.rev seen
      | x :: rest ->
        if List.mem x seen then dedupe seen rest else dedupe (x :: seen) rest
    in
    dedupe [] (configured @ listed)
  in
  let current_model_choice () =
    let cfg = current_config () in
    Par_code_providers.label ~profiles:(Par_code_config.profiles cfg)
      (Par_code_config.active_profile cfg) !model_name
  in
  let apply_model_now ?(announce_memory = false) ?provider (m : string) : unit =
    let old = current_config () in
    let cfg = old in
    let profiles = Par_code_config.profiles cfg in
    let provider, model =
      match provider with
      | Some p -> (Some p, m)
      | None -> Par_code_providers.parse_model_ref ~profiles m
    in
    let allow_literal =
      match provider with
      | Some _ -> true
      | None ->
        let known =
          List.mem (String.trim m) (model_choices [])
          || List.mem (String.trim m) cfg.models
        in
        (match String.index_opt (String.trim m) '/' with
         | None -> true
         | Some _ when known -> true
         | Some i ->
           let prefix = String.sub (String.trim m) 0 i in
           if Par_code_providers.find_profile profiles prefix <> None then true
           else
             match
               Par_code_screen.ask screen
                 ~title:"Use literal model name?"
                 ~body:
                   [ Printf.sprintf
                       "No provider profile is named '%s'." prefix;
                     Printf.sprintf
                       "Use '%s' as a literal model on %s?"
                       (String.trim m) cfg.Par_code_config.provider ]
                 ~options:[ ("y", "use literal model"); ("n", "cancel") ]
             with
             | Some "y" -> true
             | _ -> false)
    in
    if not allow_literal then begin
      Par_code_ui.render_cancel ui
        (Printf.sprintf "[model] unchanged — unknown provider prefix in '%s'" m)
    end else begin
      let cfg =
        match provider with
        | Some p -> Par_code_config.select_provider cfg p
        | None -> cfg
      in
      let cfg = Par_code_config.set_active_model cfg model in
      (* Persist first: [Par_code_setup.set_model] reads the config from disk so
         a profile created by this very command is visible to the switch. *)
      Par_code_config.save cfg;
      (match Par_code_setup.set_model ?provider model with
       | Error e ->
         (* The runtime did not move; put the old config back. *)
         Par_code_config.save old;
         Par_code_ui.notify_error (Printf.sprintf "[model] %s" e)
       | Ok () ->
         model_name := model;
         profile_name := cfg.provider;
         multi_profile := List.length (Par_code_config.profiles cfg) > 1;
         models_cache := [];
         refresh_status screen ~tokens:!cost.Par_code_repl_io.total_tokens;
         let shown =
           match provider with
           | Some p -> Printf.sprintf "%s/%s" p model
           | None -> model
         in
         Par_code_ui.notify_success
           (Printf.sprintf "model \xe2\x86\x92 %s" shown);
         let target, base, allowed =
           Par_code_config.active_memory_status cfg
         in
         let show_status () =
           if allowed then
             Par_code_ui.notify_success
               (Par_code_i18n.ts "memory.consent.enabled"
                  [ target.name; base ])
           else
             Par_code_ui.notify_warning
               (Par_code_i18n.ts "memory.consent.off_hint"
                  [ target.name; base ])
         in
         if announce_memory then show_status ()
         else if not allowed then show_status ())
    end
  in
  let apply_provider_now (name : string) : unit =
    let cfg = current_config () in
    let profiles = Par_code_config.profiles cfg in
    let target =
      match Par_code_providers.find_profile profiles name with
      | Some p -> Some p
      | None ->
        Option.map Par_code_providers.profile_of_preset
          (Par_code_providers.find_preset name)
    in
    match target with
    | None ->
      Par_code_ui.notify_error
        (Printf.sprintf
           "[provider] unknown provider '%s'; try /provider to list" name)
    | Some p ->
      let model =
        if p.model <> "" then p.model
        else match p.models with m :: _ -> m | [] -> ""
      in
      if model = "" then
        Par_code_ui.notify_error
          (Printf.sprintf
             "[provider] %s has no model yet; use /model %s/<model>" p.name p.name)
      else apply_model_now ~provider:p.name model
  in
  let rec connect_provider ?(cloud = false) ?draft () =
    let tr = Par_code_i18n.t in
    let cfg = current_config () in
    let choices =
      if cloud then
        let primary, _ = Par_code_connect.cloud_choices () in
        List.mapi (fun i p -> (i + 1, p)) primary
      else Par_code_connect.provider_choices ()
    in
    let custom_item =
      if cloud then tr "connect.more.pick"
      else tr "connect.custom.pick"
    in
    let items =
      List.map
        (fun (n, (p : Par_code_providers.preset)) ->
           let note =
             match p.note with
             | Some note -> "  (" ^ note ^ ")"
             | None -> ""
           in
           Printf.sprintf "%2d) %-26s %s%s" n p.label p.id note)
        choices
      @ [ custom_item ]
    in
    let exception Cancel_connect in
    let read_prompt ?(secret = false) prompt =
      match Par_code_screen.read_line screen ~secret ~cancel_on_escape:true ~prompt with
      | Some s -> String.trim s
      | None -> raise Cancel_connect
    in
    let fetch_models (p : Par_code_providers.profile) =
      match Par_code_connect.validate_base p with
      | Error _ -> []
      | Ok () ->
      match Par_code_setup.env (), Par_code_setup.clock () with
      | Some env, Some clock ->
        (match
           Par_code_connect.fetch_models_result_with_net
             ~net:(Eio.Stdenv.net env) ~clock p
         with
         | Ok models -> models
         | Error e ->
           Par_code_ui.render_warning ui
             (Par_code_i18n.ts "connect.provider_list_failed" [ e ]);
           [])
      | _ -> []
    in
    let verify_connection (p : Par_code_providers.profile) =
      match Par_code_setup.env (), Par_code_setup.clock () with
      | Some env, Some clock ->
        Par_code_connect.verify_connection_with_net
          ~net:(Eio.Stdenv.net env) ~clock p
      | _ -> Error "runtime is not available"
    in
    let choose_model ~default models =
      let default =
        let d = String.trim default in
        if d <> "" then d else match models with m :: _ -> m | [] -> ""
      in
      if models = [] then
        read_prompt (tr "connect.model_manual" ^ ": ")
      else
        match
          Par_code_screen.pick screen ~title:(tr "connect.model_title")
            ~items:models
            ~initial:(Option.value (List.find_index (( = ) default) models) ~default:0)
            ~allow_custom:true ()
        with
        | Some m -> m
        | None -> raise Cancel_connect
    in
    let existing_for name =
      Par_code_providers.find_profile (Par_code_config.stored_profiles cfg) name
    in
    let finish (p : Par_code_providers.profile) model =
      let p = { p with model } in
      match Par_code_connect.validate_profile p with
      | Error e ->
        Par_code_ui.render_error ui
          (Printf.sprintf "[connect] %s: %s"
             (tr "connect.form_incomplete") e);
        let edit_label = tr "connect.edit_form" in
        let cancel_label = tr "common.cancel" in
        (match
           Par_code_screen.pick screen ~title:(tr "connect.form_incomplete")
             ~items:[ edit_label; cancel_label ] ~initial:0 ()
         with
         | Some label when label = edit_label ->
           connect_provider ~cloud ~draft:p ()
         | _ -> Par_code_ui.render_notice ui (tr "connect.cancelled"))
      | Ok () ->
        let save () =
           let cfg = Par_code_connect.upsert_profile_with_consent cfg p in
           Par_code_config.save cfg;
           Par_code_ui.render_success ui
             (Par_code_i18n.ts "connect.saved" [ p.name ]);
           apply_model_now ~announce_memory:true ~provider:p.name model
        in
        let rec check () =
          match verify_connection p with
          | Ok () -> save ()
          | Error e ->
            Par_code_ui.render_error ui
              (Par_code_i18n.ts "connect.verify_failed" [ e ]);
            let retry_label = tr "connect.retry_verification" in
            let edit_label = tr "connect.edit_form" in
            let unverified_label = tr "connect.save_unverified" in
            let cancel_label = tr "common.cancel" in
            (match
               Par_code_screen.pick screen
                 ~title:(tr "connect.verify_failed_title")
                 ~items:[ retry_label; edit_label; unverified_label;
                          cancel_label ]
                 ~initial:0 ()
             with
             | Some label when label = retry_label -> check ()
             | Some label when label = edit_label ->
               connect_provider ~cloud ~draft:p ()
             | Some label when label = unverified_label -> save ()
             | _ -> Par_code_ui.render_notice ui (tr "connect.cancelled"))
        in
        check ()
    in
    let run_preset (preset : Par_code_providers.preset)
        (draft : Par_code_providers.profile option) =
        let existing =
          match draft with Some p -> Some p | None -> existing_for preset.id
        in
        let key_note =
          match existing with
          | Some p when p.api_key <> "" -> tr "connect.api_key_keep"
          | _ ->
            (match preset.key_env with
             | Some env ->
               Par_code_i18n.ts "connect.api_key_env" [ env ]
             | None -> tr "connect.api_key_none")
        in
        let typed_key =
          read_prompt ~secret:true
            (Printf.sprintf "%s — %s: " preset.label key_note)
        in
        let key =
          if typed_key <> "" then typed_key
          else match existing with Some p -> p.api_key | None -> ""
        in
        let base_default =
          match existing with
          | Some p -> (match p.api_base with Some b -> b | None -> preset.api_base)
          | None -> preset.api_base
        in
        let typed_base =
          read_prompt
            (Printf.sprintf "%s [%s]: " (tr "connect.api_base") base_default)
        in
        let base = if typed_base = "" then base_default else typed_base in
        let base_opt = if base = "" then None else Some base in
        let seed_models =
          match existing with
          | Some p when p.models <> [] -> p.models
          | _ -> preset.models
        in
        let headers = match existing with Some p -> p.headers | None -> [] in
        let probe : Par_code_providers.profile =
          { name = preset.id;
            api = preset.api;
            api_base = base_opt;
            api_key = key;
            models = seed_models;
            model = "";
            headers;
            session_header =
              Par_code_providers.infer_session_header ~id:preset.id base_opt }
        in
        let fetched = fetch_models probe in
        let default_model =
          Par_code_connect.pick_default_model ~existing ~fetched ~seed:seed_models
        in
        let models =
          Par_code_connect.merge_model_choices ~fetched
            ~fallback:seed_models ~current:default_model
        in
        let model = choose_model ~default:default_model models in
        let repo : Par_code_providers.profile =
          { name = preset.id;
            api = preset.api;
            api_base = base_opt;
            api_key = key;
            models;
            model;
            headers;
            session_header =
              Par_code_providers.infer_session_header ~id:preset.id base_opt }
        in
        if fetched <> [] then
          Par_code_model_cache.update ~name:repo.name ~base:repo.api_base fetched;
        finish repo model
    in
    let run_custom name (draft : Par_code_providers.profile option) =
          let existing =
            match draft with Some p -> Some p | None -> existing_for name
          in
          let base_default =
            match existing with
            | Some p -> (match p.api_base with Some b -> b | None -> "")
            | None -> ""
          in
          let typed_base =
            read_prompt
              (Printf.sprintf "%s [%s]: "
                 (tr "connect.api_base_url") base_default)
          in
          let base = if typed_base = "" then base_default else typed_base in
          let base_opt = if base = "" then None else Some base in
          let protocol_default =
            match existing with
            | Some p -> Par_code_providers.string_of_api p.api
            | None -> "openai"
          in
          let protocol =
            let s = read_prompt
                (Printf.sprintf "%s [%s]: "
                   (tr "connect.protocol")
                   protocol_default) in
            if s = "" then protocol_default else s
          in
          let key_prompt =
            match existing with
            | Some p when p.api_key <> "" -> tr "connect.api_key_keep"
            | _ -> tr "connect.api_key_none"
          in
          let typed_key =
            read_prompt ~secret:true (key_prompt ^ ": ")
          in
          let key =
            if typed_key <> "" then typed_key
            else match existing with Some p -> p.api_key | None -> ""
          in
          let api = Par_code_providers.api_of_string protocol in
          let seed_models =
            match existing with Some p -> p.models | None -> []
          in
          let probe : Par_code_providers.profile =
            { name;
              api;
              api_base = base_opt;
              api_key = key;
              models = seed_models;
              model = "";
              headers = (match existing with Some p -> p.headers | None -> []);
              session_header =
                Par_code_providers.infer_session_header ~id:name base_opt }
          in
          let fetched = fetch_models probe in
          let default_model =
            Par_code_connect.pick_default_model ~existing ~fetched ~seed:seed_models
          in
          let models =
            Par_code_connect.merge_model_choices ~fetched
              ~fallback:seed_models ~current:default_model
          in
          let model = choose_model ~default:default_model models in
          let repo : Par_code_providers.profile =
            { name;
              api;
              api_base = base_opt;
              api_key = key;
              models;
              model;
              headers = (match existing with Some p -> p.headers | None -> []);
              session_header =
                Par_code_providers.infer_session_header ~id:name base_opt }
          in
          if fetched <> [] then
            Par_code_model_cache.update ~name:repo.name ~base:repo.api_base fetched;
          finish repo model
    in
    (try
       let action =
         match draft with
         | Some p ->
           (match Par_code_providers.find_preset p.name with
            | Some preset when preset.id <> "custom" -> `Preset (preset, Some p)
            | _ -> `Custom (p.name, Some p))
         | None ->
           (match
              Par_code_screen.pick screen ~title:(tr "connect.provider_picker")
                ~items
                ~initial:0 ()
            with
            | None -> `Cancel
            | Some chosen ->
              let idx =
                Option.value (List.find_index (( = ) chosen) items) ~default:0
              in
              let custom_preset =
                idx < List.length choices
                && (snd (List.nth choices idx)).Par_code_providers.id = "custom"
              in
              if cloud && idx >= List.length choices then `More
              else if idx < List.length choices && not custom_preset then
                let _, preset = List.nth choices idx in
                `Preset (preset, None)
              else `Custom_form custom_preset)
       in
       match action with
       | `Cancel -> Par_code_ui.render_notice ui (tr "connect.cancelled")
       | `More -> connect_provider ()
       | `Preset (preset, draft) -> run_preset preset draft
       | `Custom (name, draft) -> run_custom name draft
       | `Custom_form custom_preset ->
         let name =
           if custom_preset then "custom"
           else read_prompt (tr "connect.provider_id" ^ ": ")
         in
         if name = "" then
           Par_code_ui.render_notice ui (tr "connect.cancelled")
         else run_custom name None
     with Cancel_connect ->
       Par_code_ui.render_notice ui (tr "connect.cancelled"))
  in
  let rec connect_now () =
    let local_item = Par_code_i18n.t "connect.choice.local" in
    let cloud_item = Par_code_i18n.t "connect.choice.cloud" in
    let more_item = Par_code_i18n.t "connect.choice.more" in
    match
      Par_code_screen.pick screen ~title:(Par_code_i18n.t "connect.choose")
        ~items:[ local_item; cloud_item; more_item ] ~initial:0 ()
    with
    | Some choice when choice = local_item -> connect_local ()
    | Some choice when choice = cloud_item -> connect_provider ~cloud:true ()
    | Some _ -> connect_provider ()
    | None -> Par_code_ui.render_notice ui (Par_code_i18n.t "connect.cancelled")
  and connect_local ?draft () =
    let tr = Par_code_i18n.t in
    let discovered =
      match draft with
      | Some (p : Par_code_providers.profile) ->
        (match p.api_base with
         | Some base when String.trim base <> "" ->
           let base = String.trim base in
           let models =
             if p.models <> [] then p.models
             else if String.trim p.model <> "" then [ p.model ]
             else []
           in
           let label =
             match
               List.find_opt
                 (fun (c : Par_code_embedding.candidate) ->
                    String.lowercase_ascii
                      (Par_code_embedding.normalize_openai_base c.base_url)
                    = String.lowercase_ascii
                        (Par_code_embedding.normalize_openai_base base))
                 (Par_code_connect.local_endpoints ())
             with
             | Some c -> c.label
             | None -> p.name
           in
           [ { Par_code_connect.label; base_url = base; models } ]
         | _ -> [])
      | None ->
        Par_code_ui.render_notice ui (tr "connect.local.scanning");
        (match Par_code_setup.env (), Par_code_setup.clock () with
         | Some env, Some clock ->
           (try
              Par_code_connect.probe_local_models_with_net
                ~net:(Eio.Stdenv.net env) ~clock ()
            with _ -> [])
         | _ -> [])
    in
    match discovered with
    | [] ->
      Par_code_ui.render_warning ui (Par_code_i18n.t "connect.local.none");
      let retry_label = tr "common.retry" in
      let back_label = tr "common.back" in
      let cancel_label = tr "common.cancel" in
      (match
         Par_code_screen.pick screen ~title:(tr "connect.local.title")
           ~items:[ retry_label; back_label; cancel_label ] ~initial:0 ()
       with
       | Some label when label = retry_label ->
         (match draft with
          | Some p -> connect_local ~draft:p ()
          | None -> connect_local ())
       | Some label when label = back_label -> connect_now ()
       | _ -> Par_code_ui.render_notice ui (tr "connect.cancelled"))
    | found ->
      let label_of (e : Par_code_connect.local_endpoint) =
        Printf.sprintf "%-14s  %s" e.label e.base_url
      in
      let endpoint =
        match found with
        | [ one ] -> Some one
        | _ ->
          (match
             Par_code_screen.pick screen
               ~title:(tr "connect.local.service_title")
               ~items:(List.map label_of found) ~initial:0 ()
           with
           | Some label ->
             List.find_opt (fun e -> label_of e = label) found
           | None -> None)
      in
      (match endpoint with
       | None -> connect_now ()
       | Some endpoint ->
         let default_model =
           match draft with
           | Some p when String.trim p.model <> "" -> String.trim p.model
           | _ -> (match endpoint.models with m :: _ -> m | [] -> "")
         in
         let model_items =
           if default_model <> "" && not (List.mem default_model endpoint.models)
           then endpoint.models @ [ default_model ]
           else endpoint.models
         in
         let model =
           match
             Par_code_screen.pick screen
               ~title:(tr "connect.local.model_title")
               ~items:model_items
               ~initial:
                 (Option.value
                    (List.find_index (( = ) default_model) model_items)
                    ~default:0)
               ~allow_custom:true ()
           with
           | Some m -> String.trim m
           | None -> ""
         in
         if model = "" then connect_now ()
         else begin
           let candidate =
             match
               List.find_opt
                 (fun (c : Par_code_embedding.candidate) ->
                    c.base_url = endpoint.base_url && c.label = endpoint.label)
                 (Par_code_connect.local_endpoints ())
             with
             | Some c -> c
             | None ->
               { Par_code_embedding.base_url = endpoint.base_url;
                 label = endpoint.label;
                 kind = Par_code_embedding.Openai_compatible;
                 api_key = None; headers = [] }
           in
           let profile =
             Par_code_connect.local_profile candidate
               ~models:endpoint.models ~model
           in
           let save () =
             let cfg = current_config () in
             let stored =
               Par_code_connect.upsert_profile_with_consent cfg profile
             in
             Par_code_config.save stored;
             Par_code_model_cache.update
               ~name:profile.name ~base:profile.api_base endpoint.models;
             Par_code_ui.render_success ui
               (Par_code_i18n.ts "connect.saved" [ profile.name ]);
             apply_model_now ~announce_memory:true ~provider:profile.name model
           in
           let rec verify () =
             match Par_code_connect.validate_profile profile with
             | Error e ->
               Par_code_ui.render_error ui
                 (Printf.sprintf "[connect] %s: %s"
                    (tr "connect.form_incomplete") e);
               let edit_label = tr "connect.edit_form" in
               let cancel_label = tr "common.cancel" in
               (match
                  Par_code_screen.pick screen
                    ~title:(tr "connect.form_incomplete")
                    ~items:[ edit_label; cancel_label ] ~initial:0 ()
                with
                | Some label when label = edit_label ->
                  connect_local ~draft:profile ()
                | _ -> Par_code_ui.render_notice ui (tr "connect.cancelled"))
             | Ok () ->
               let checked =
                 match Par_code_setup.env (), Par_code_setup.clock () with
                 | Some env, Some clock ->
                   Par_code_connect.verify_connection_with_net
                     ~net:(Eio.Stdenv.net env) ~clock profile
                 | _ -> Error "runtime is not available"
               in
               (match checked with
                | Ok () -> save ()
                | Error e ->
                  Par_code_ui.render_error ui
                    (Par_code_i18n.ts "connect.verify_failed" [ e ]);
                  let retry_label = tr "connect.retry_verification" in
                  let edit_label = tr "connect.edit_form" in
                  let unverified_label = tr "connect.save_unverified" in
                  let cancel_label = tr "common.cancel" in
                  match
                    Par_code_screen.pick screen
                      ~title:(tr "connect.verify_failed_title")
                      ~items:[ retry_label; edit_label; unverified_label;
                               cancel_label ]
                      ~initial:0 ()
                  with
                  | Some label when label = retry_label -> verify ()
                  | Some label when label = edit_label ->
                    connect_local ~draft:profile ()
                  | Some label when label = unverified_label -> save ()
                  | _ -> Par_code_ui.render_notice ui (tr "connect.cancelled"))
           in
           verify ()
         end)
  in
  let verbosity_label = function
    | `Minimal -> "minimal"
    | `Normal -> "normal"
    | `High -> "high"
  in
  let apply_verbosity_now (v : [ `Minimal | `Normal | `High ]) : unit =
    verbosity := v;
    Par_code_screen.set_verbosity screen v;
    (match Par_code_config.load () with
     | Some c ->
       Par_code_config.save { c with Par_code_config.verbosity = verbosity_label v }
     | None -> ());
    refresh_status screen ~tokens:!cost.Par_code_repl_io.total_tokens;
    Par_code_ui.notify_success
      (Printf.sprintf "verbosity \xe2\x86\x92 %s" (verbosity_label v))
  in
  let team = Par_code_team_ui.create rt ui screen scope in
  let team_proposal = ref None in
  let team_progress token run =
    Par_code_screen.set_turn_active screen true;
    turn_token_ref := Some token;
    in_invoke := true;
    Fun.protect ~finally:(fun () ->
        Par_code_screen.set_turn_active screen false;
        turn_token_ref := None;
        in_invoke := false)
      (fun () -> with_progress run)
  in
  let immediate_command (line : string) : bool =
    let trimmed = String.trim line in
    match String.split_on_char ' ' trimmed with
    | _ when Par_code_team_ui.live team (Par_code_team_ui.words trimmed) -> true
    | "/permissions" :: _ ->
      Par_code_screen.permissions screen;
      true
    | "/model" :: rest ->
      let arg = String.trim (String.concat " " rest) in
      if arg <> "" then (apply_model_now arg; true)
      else begin
        let listed =
          let cached = if !models_cache <> [] then !models_cache else [] in
          if cached <> [] then cached
          else
            match Par_code_setup.clock () with
            | Some clock ->
              (try
                 match
                   Eio.Time.with_timeout_exn clock 0.8 (fun () ->
                       Runtime.list_models rt ())
                 with
                 | Ok (_ :: _ as l) -> l
                 | _ -> []
               with _ -> [])
            | None ->
              (match Runtime.list_models rt () with
               | Ok (_ :: _ as l) -> l
               | _ -> [])
        in
        let models = model_choices listed in
        if models <> [] then models_cache := models;
        let current = current_model_choice () in
        let models =
          if current = "" || List.mem current models then models
          else current :: models
        in
        (if models = [] || models = [ current ] then
           Par_code_ui.render_notice ui
             "[model] provider list unavailable; type a model name and press Enter");
        (match
           Par_code_screen.pick screen ~title:"Model" ~items:models
             ~initial:(Option.value (List.find_index (( = ) current) models) ~default:0)
             ~allow_custom:true ()
         with
         | Some m -> apply_model_now m
         | None -> ());
        true
      end
    | "/provider" :: rest ->
      let arg = String.trim (String.concat " " rest) in
      if arg <> "" then (apply_provider_now arg; true)
      else begin
        let cfg = current_config () in
        let profiles = Par_code_config.profiles cfg in
        let active = (Par_code_config.active_profile cfg).name in
        let items =
          List.map
            (fun (p : Par_code_providers.profile) ->
               Printf.sprintf "%s%s%s"
                 (if String.lowercase_ascii p.name
                     = String.lowercase_ascii active then "* " else "  ")
                 p.name
                 (if p.model = "" then "" else "  (" ^ p.model ^ ")"))
            profiles
        in
        match
          Par_code_screen.pick screen ~title:"Provider" ~items
            ~initial:(Option.value
                        (List.find_index
                           (fun (p : Par_code_providers.profile) ->
                              String.lowercase_ascii p.name
                              = String.lowercase_ascii active)
                           profiles)
                        ~default:0)
            ~allow_custom:true ()
        with
        | Some item ->
          let name =
            item |> String.trim
            |> fun s -> if String.length s >= 2 && String.sub s 0 2 = "* "
              then String.sub s 2 (String.length s - 2) else s
          in
          let name = match String.index_opt name ' ' with
            | Some i -> String.sub name 0 i
            | None -> name in
          (apply_provider_now name; true)
        | None -> true
      end
    | "/verbosity" :: rest ->
      let arg =
        String.lowercase_ascii (String.trim (String.concat " " rest))
      in
      let next =
        match arg with
        | "minimal" -> Some `Minimal
        | "normal" -> Some `Normal
        | "high" -> Some `High
        | "" ->
          Some
            (match !verbosity with
             | `Minimal -> `Normal
             | `Normal -> `High
             | `High -> `Minimal)
        | _ -> None
      in
      (match next with
       | None ->
         Par_code_ui.render_warning ui
           "[verbosity] usage: /verbosity [minimal|normal|high]"
       | Some v -> apply_verbosity_now v);
      true
    | _ -> false
  in
  Par_code_screen.set_command_hook screen (Some immediate_command);
  let ckpt_enabled = match loaded_cfg with Some c -> c.Par_code_config.checkpoint_enabled | None -> true in
  let ckpt_interval = match loaded_cfg with Some c -> c.Par_code_config.checkpoint_interval | None -> 10 in
  let ctx_budget = match loaded_cfg with Some c -> c.Par_code_config.context_budget_tokens | None -> 100000 in
  let goal_max_steps = match loaded_cfg with Some c -> c.Par_code_config.goal_max_steps | None -> 50 in
  let goal_auto_chain = match loaded_cfg with Some c -> c.Par_code_config.goal_auto_chain | None -> true in
  let goal_verify_cmd = match loaded_cfg with Some c -> c.Par_code_config.goal_verify_command | None -> None in
  let goal_verify_timeout =
    match loaded_cfg with
    | Some c -> c.Par_code_config.goal_verify_timeout_seconds
    | None -> 120.0
  in
  let env_no_ckpt = match Sys.getenv_opt "PAR_NO_CHECKPOINT" with Some "1" | Some "true" -> true | _ -> false in
  (* (unreleased): [auto_extract] now gates the periodic checkpoint's memory
     extraction. It used to gate only the synchronous exit extraction, which
     was removed from the quit path; keeping the setting inert would leave
     `config set auto_extract false` doing nothing. *)
  let auto_extract_on =
    match Sys.getenv_opt "PAR_NO_AUTO_EXTRACT" with
    | Some "1" | Some "true" -> false
    | _ -> (match loaded_cfg with Some c -> c.Par_code_config.auto_extract | None -> true)
  in
  let max_mode_on =
    ref (match loaded_cfg with Some c -> c.Par_code_config.max_mode | None -> false)
  in
  let max_n =
    ref (match loaded_cfg with Some c -> c.Par_code_config.max_candidates | None -> 3)
  in
  let max_chain_notice = ref false in
  let cost_precounted = ref false in
  (match max with
   | Some n ->
     let n = Par_code_max_mode.clamp_candidates n in
     max_mode_on := true;
     max_n := n;
     Par_code_ui.render_notice ui
       (Printf.sprintf "[max mode] on \xe2\x80\x94 %d candidates per turn" n)
   | None -> ());
  (match resume with
   | No_prior ->
     (match loaded_cfg with
      | Some c -> Par_code_mode.current := c.Par_code_config.default_mode
      | None -> ())
   | Resume_most_recent | Resume_of _ ->
     (match Par_code_mode.load_mode_from_disk () with
      | Some m -> Par_code_mode.current := m
      | None ->
        (match loaded_cfg with
         | Some c -> Par_code_mode.current := c.Par_code_config.default_mode
         | None -> ())));
  at_exit Par_code_mode.save_current_mode_to_disk;
  (* W4: restore goal from disk on startup — memory-only, no auto-continue *)
  (match resume with
   | No_prior -> ()
   | Resume_most_recent | Resume_of _ ->
     (match Par_code_goal.load_goal_from_disk () with
      | Some g ->
        Par_code_goal.restore_goal g;
        let obj_display =
          if String.length g.Par_code_goal.objective > 60 then
            String.sub g.Par_code_goal.objective 0 57 ^ "..."
          else g.Par_code_goal.objective
        in
        Par_code_ui.render_notice ui
          (Printf.sprintf "[goal restored: %s (step %d/%d, %s) — /goal resume to continue]"
             obj_display g.Par_code_goal.step_count g.Par_code_goal.max_steps
             (Par_code_goal.status_label g.Par_code_goal.status))
      | None -> ()));
  let bind_session ?(source = `Open) ~sid conversation =
    let recovered = source = `Restore || source = `Continue in
    Runtime.set_session_id rt sid;
    session_id := Some sid;
    conv := conversation;
    saved_conv := if recovered then None else conversation;
    turn_count := (match conversation with
      | None -> 0
      | Some c when recovered -> Par_code_session.recovered_turn_count c
      | Some c -> Par_code_session.turn_count_of_conversation c);
    (* Continue has already activated the target policy for tool execution. *)
    if source <> `Continue then activate_review sid;
    cost := empty_cost;
    session_warning_level := 0;
    last_turn_tokens := 0;
    turn_warning_shown := false;
    consecutive_invoke_errors := 0;
    no_progress_streak := 0;
    goal_feedback := None;
    last_plan_path := None;
    snapshot_ready := false;
    stop_after_save := false;
    if source <> `Initial then begin
      pending_images := [];
      Par_code_goal.clear_done_signal ();
      (match !Par_code_goal.current with
       | Some g when g.status = Par_code_goal.Active -> Par_code_goal.pause_goal ()
       | _ -> ())
    end;
    if source <> `Continue then ignore (Par_code_edit_review.take_rejected_appendix ());
    is_first_turn := true;
    first_turn_appendix :=
      (match conversation, mem_db with
       | Some _, Some t ->
         (try
            let brief = Par_code_checkpoint.render_session_brief t ~session_id:sid in
            if brief = "" then None else Some brief
          with _ -> None)
       | _ -> None);
    refresh_status screen ~tokens:0
  in
  let initial_sid = Runtime.get_session_id rt in
  bind_session ~source:`Initial ~sid:initial_sid !conv;
  Option.iter (replay_conversation ~initial:true ~sid:initial_sid) !conv;
  let with_checkpoint (info : Types.orphaned_invoke_info) f =
    let failed msg = Par_code_ui.render_error ui ("[resume] " ^ msg) in
    match Runtime.inspect_orphaned_invoke rt ~invoke_id:info.invoke_id with
    | Error err -> failed (Par_code_setup.error_to_string err)
    | Ok inspection when inspection.info.session_id <> info.session_id ->
      failed "The checkpoint changed. Reopen this project before continuing."
    | Ok inspection ->
      (match Par_code_context.recovery_merge
               ~load:(fun () -> Par_code_session.load info.session_id)
               inspection.conversation with
       | Error msg -> failed msg
       | Ok merge -> f inspection merge)
  in
  let adopt_restored ~merge (inspection : Types.orphaned_invoke_inspection) =
    let info = inspection.Types.info in
    let restored = Par_code_payload.sanitize (merge inspection.Types.conversation) in
    bind_session ~source:`Restore ~sid:info.session_id (Some restored);
    replay_conversation ~sid:info.session_id restored;
    save_conv ();
    drop_orphan_local info.invoke_id;
    Par_code_ui.render_success ui
      (Printf.sprintf "[resume] restored session %s; interrupted task ended"
         (Par_code_recovery.short_id info.session_id))
  in
  let doom_detector = Par_code_doom_loop.create
    ?bash_retries:(Option.map (fun c -> c.Par_code_config.doom_bash_retries) loaded_cfg)
    ?edit_matches:(Option.map (fun c -> c.Par_code_config.doom_edit_matches) loaded_cfg)
    ?action_streak:(Option.map (fun c -> c.Par_code_config.doom_action_streak) loaded_cfg)
    () in
  let doom_force_judge = ref false in
  let doom_abort_msg = ref None in
  let doom_abort = ref false in
  let make_tool_event ?rt () =
    make_tool_event_callback ui ?rt ~doom:(Some doom_detector)
      ~on_doom_action:(fun act ->
        match act with
        | Par_code_doom_loop.Abort msg ->
          doom_abort := true; doom_abort_msg := Some msg;
          (* W5: doom abort is REAL now — cancel the in-flight invoke
             (Guard_cancelled, PAR SDK 0.10.0). The between-turns flag
             consumption in run_goal_evaluation stays as the idempotent
             fallback when no token is in flight. *)
          (match !turn_token_ref with
           | Some tok ->
             Par.Cancellation.request_cancel tok
               (Types.Guard_cancelled ("doom-loop: " ^ msg))
           | None -> ())
        | Par_code_doom_loop.Force_judge _ -> doom_force_judge := true
        | _ -> ()) ()
  in
  let on_tool_event_base = make_tool_event ~rt () in
  (* v0.18.12: a slash command typed during a turn must not be steered into
     the conversation as a user message. Hold it for the idle reader; only
     ordinary text goes to the runtime. *)
  let is_command_line line =
    match String.split_on_char ' ' (String.trim line) with
    | cmd :: _ ->
      cmd <> "" && List.exists (fun (c, _) -> c = cmd) Par_code_ui.commands
    | [] -> false
  in
  let deliver_or_defer lines =
    let cmds, msgs = List.partition is_command_line lines in
    List.iter (Par_code_screen.queue_line screen) cmds;
    List.iter (Runtime.steer rt) msgs
  in
  (* v0.15.6: a tool boundary is the cheapest point to hand queued prompts to
     the runtime: the engine drains steering at the start of the next loop, and
     the screen no longer needs to know about the runtime. *)
  let on_tool_event ev =
    on_tool_event_base ev;
    (match ev with
     | Types.Tool_invoked _ | Types.Tool_completed _ | Types.Tool_failed _ ->
       deliver_or_defer (Par_code_screen.take_queued screen)
     | _ -> ())
  in
  (* Replaying the winning candidate's events must render them (and feed the
     doom detector) without recording their tool invocations a second time. *)
  let replay_tool_event = make_tool_event () in
  (* W5: SIGINT ladder — 1st Ctrl+C during an invoke cancels the turn
     (goal pauses on return), 2nd force-exits (Signal_ignore closes the
     reentrant save window first, Oracle R4). At the prompt / outside a
     model turn it still saves + exits (v0.5.4 behavior). The judge
     window has no token — Ctrl+C there exits (documented design). *)
  Sys.set_signal Sys.sigint (Sys.Signal_handle (fun _ ->
    if !saving then stop_automation () else
    match Par_code_chain.sigint_action
            ~in_invoke:!in_invoke ~cancel_pending:!cancel_pending with
    | Par_code_chain.Request_cancel ->
      (match !turn_token_ref with
       | Some tok ->
         cancel_pending := true;
         Par.Cancellation.request_cancel tok Types.User_cancelled;
         Par_code_ui.notify_notice
           "\n[cancelling \xe2\x80\x94 Ctrl+C again to force exit]"
       | None ->
         (* tiny race: invoke just returned; treat as prompt-time *)
         save_conv_if_dirty ();
         Par_code_ui.render_notice ui "\nBye!";
         exit 0)
    | Par_code_chain.Force_exit ->
      Sys.set_signal Sys.sigint Sys.Signal_ignore;
      save_conv_if_dirty ();
      Par_code_ui.render_notice ui "\nBye!";
      exit 0
    | Par_code_chain.Exit_now ->
      save_conv_if_dirty ();
      Par_code_ui.render_notice ui "\nBye!";
      exit 0));
   let exit_normally () =
     save_conv_if_dirty ();
     (* (unreleased): extraction no longer runs on the quit path. It was one LLM
        round trip over the transcript — measured 3-15 s here — and the
        per-turn checkpoint already extracts mid-session. DECISIONS 2026-07-06
        accepted that cost only because background extraction did not exist;
        it does now. *)
     Par_code_ui.render_notice ui "\nBye!";
     exit 0
   in
   (* v0.14.2: the screen keeps its own in-memory history; there is no second
      input library to persist it for. *)
   (* v0.7.3 W4: the turn body, extracted verbatim from loop()'s
      normal-input branch so the chaining driver (W6) can invoke it
      without user input. Closes over the run-scoped refs (conv,
      turn_count, session_id, ...) on purpose — no parameterization.
      [v0.7.3 W6] Returns the chaining outcome (continue only while goal
      Active + Build + auto_chain + no cancel/doom/exn + errors < 2;
      Oracle R1 skips the ladder on errored turns). history_add/
      history_save stay in loop()'s input branch — chained messages are
      not user input. *)
    let execute_turn ?(skills : string list option)
        ?(skill_appendix : string option)
        ~(chained : bool) (message : string) : Par_code_chain.turn_outcome =
      let turn_images =
        if chained then []
        else begin
          let images = !pending_images in
          pending_images := [];
          List.iter
            (fun (image : Par_code_image.t) ->
               Par_code_ui.render_notice ui
                 ("[image] attached " ^ Par_code_image.label image))
            images;
          images
        end
      in
      turn_warning_shown := false;
      (if
         !max_mode_on && not !max_chain_notice
         && (chained
             || match !Par_code_goal.current with
                | Some g -> g.Par_code_goal.status = Par_code_goal.Active
                | None -> false)
       then begin
         max_chain_notice := true;
         Par_code_ui.render_notice ui
           "[max mode] skipped during the goal chain \xe2\x80\x94 cost would scale with N"
       end);
      conv := Option.map Par_code_payload.sanitize !conv;
      (* v0.15.1: a new turn must not inherit the previous turn's pending tool
         block; flush whatever is left before the first tool of this one. *)
      Par_code_ui.flush_tool_block ();
      (* v0.13.0 W2: remember the workspace before a user turn touches it. The
         snapshot covers shell commands too, which per-file backups cannot. *)
      let snapshots_on =
        match Par_code_config.load () with
        | Some (c : Par_code_config.config) -> c.snapshot_enabled
        | None -> true
      in
      let before = ref None in
      snapshot_ready := false;
      stop_after_save := false;
      (if (not chained) && snapshots_on then
         let reason =
           if String.length message > 80 then String.sub message 0 80 ^ "…"
           else message
         in
         (* v0.18.2: a home-directory `git add -A` used to block the whole
            domain (frame frozen, no key reads). The cooperative capture keeps
            the ticker alive and refuses the whole home outright. *)
         match Par_code_setup.env (), Par_code_setup.clock () with
         | Some env, Some clock ->
           Par_code_screen.set_activity screen "[snapshot] saving an undo point";
           let snap =
             with_progress (fun () ->
                 Par_code_snapshot.capture_eio ~env ~clock
                   ~root:(Sys.getcwd ()) ~reason ())
           in
           Par_code_screen.set_activity screen "";
           (match snap with
            | Ok (`Captured sha) when sha <> "" ->
              before := Some sha;
              snapshot_ready := true;
              Par_code_ui.render_notice ui
                (Printf.sprintf "[snapshot] %s" (String.sub sha 0 8))
            | Ok (`Captured _) ->
              before := Result.to_option (Par_code_snapshot.head ~root:(Sys.getcwd ()));
              snapshot_ready := Option.is_some !before
            | Ok (`Skipped msg) | Error msg ->
              Par_code_ui.render_notice ui
                (Printf.sprintf "[snapshot] skipped: %s" msg))
         | _ -> ());
      Par_code_turn_report.start report !before;
      let max_turn_active () =
        !max_mode_on
        && turn_images = []
        && (not chained)
        && skills = None
        && !Par_code_mode.current = Par_code_mode.Build
        && (match !Par_code_goal.current with
            | Some g when g.Par_code_goal.status = Par_code_goal.Active -> false
            | _ -> true)
      in
             cancel_pending := false;
             Par_code_screen.clear_cancel_request screen;
             in_invoke := true;
             let turn_cancelled = ref false and turn_errored = ref false and turn_exn = ref false in
             let stream_cancelled = ref false in
             let stream_interrupted = ref false in
             (* v0.18: token baseline for the per-turn footer. Taken before the
                invoke so a max-mode batch or a retry inside the turn counts. *)
             let cost_before_turn = !cost.total_tokens in
            (try
              let invoke_conversation = ref !conv in
              let compacted_input = ref None in
              let non_destructive_compaction =
                match Sys.getenv_opt "PAR_COMPACT_NON_DESTRUCTIVE" with
                | Some "0" | Some "false" -> false
                | _ -> true
              in
              (match !conv with
              | Some c ->
                let overhead = request_overhead_tokens () in
                let estimated =
                  Par_code_context.token_estimate ~overhead_tokens:overhead c
                in
                if estimated > ctx_budget then begin
                  let checkpoint = match !session_id, mem_db with
                    | Some sid, Some t ->
                      (match Par_code_checkpoint.most_recent_checkpoint t ~session_id:sid with
                       | Ok entry -> entry
                       | Error _ -> None)
                    | _ -> None
                  in
                  let summary = compaction_summary ~checkpoint c in
                  let compacted =
                    Par_code_context.compact c ~budget_tokens:ctx_budget
                      ~overhead_tokens:overhead ~summary ()
                  in
                  let after =
                    Par_code_context.token_estimate ~overhead_tokens:overhead compacted
                  in
                  if after < estimated then begin
                    Par_code_ui.render_notice ui
                      (Printf.sprintf
                         "[context compacted at turn %d \xe2\x80\x94 ~%dk \xe2\x86\x92 ~%dk tokens]"
                         !turn_count (estimated / 1000) (after / 1000));
                    invoke_conversation := Some compacted;
                    if non_destructive_compaction then begin
                      compacted_input := Some compacted;
                      conv := Some (Par_code_context.with_summary c ~summary)
                    end else conv := Some compacted
                  end
                end
              | None -> ());
             let memory_appendix =
                let mem_app = build_memory_appendix mem_db in
                match !is_first_turn, !first_turn_appendix with
                | true, Some brief ->
                  is_first_turn := false;
                  (match mem_app with Some ma -> Some (brief ^ ma) | None -> Some brief)
                | _ -> mem_app
              in
              let plan_appendix = match !last_plan_path with
                | Some path ->
                  (try
                    let ic = open_in path in
                    let len = in_channel_length ic in
                    let buf = Bytes.create len in
                    really_input ic buf 0 len;
                    close_in ic;
                    let plan_text = Bytes.to_string buf in
            Some (Printf.sprintf
                       "\n\n## Mode Switch: Plan -> Build\n\nYour operational mode has changed from plan to build. The plan below was produced in plan mode and approved by the user. Execute it now.\n\n%s" plan_text)
                  with Sys_error _ ->
                    Some (Printf.sprintf
                      "\n\n## Plan Reference\n\nYour plan was saved to `%s`." path))
                | None -> None
              in
              let goal_appendix =
                match !goal_feedback, !Par_code_goal.current with
                | Some feedback, _ ->
                  goal_feedback := None;
                  Some (Printf.sprintf
                    "\n\n## Goal Status\n\nYou are working toward a goal. The judge evaluated your last turn and found the goal NOT YET MET.\n\nJudge feedback: %s\n\nContinue working toward the goal. Address the judge's feedback." feedback)
                | None, Some g when g.Par_code_goal.status = Par_code_goal.Active ->
                  Some (Printf.sprintf
                    "\n\n## Active Goal\n\nYou are working toward this goal: %s\n\nWork toward this goal. When you believe it is complete, call the goal_done tool with a summary of what you accomplished." g.Par_code_goal.objective)
                | _ -> None
              in
              let combined_appendix =
                join_appendices
                  [ build_instructions_appendix (); memory_appendix;
                    plan_appendix; goal_appendix;
                    (if chained || !Par_code_mode.current <> Build || goal_appendix <> None
                     then None else Some
                       "For a large coding task needing several roles and independent review, you may propose a team before doing work. Reply with just /team to show the user a proposal. Never claim it has started.");
                    Par_code_edit_review.take_rejected_appendix () ]
              in
               let turn_appendix =
                 let rest =
                   match combined_appendix, skill_appendix with
                   | None, None -> None
                   | Some a, None -> Some a
                   | None, Some s -> Some ("## Skill Instructions\n\n" ^ s)
                   | Some a, Some s ->
                     Some (a ^ "\n\n## Skill Instructions\n\n" ^ s)
                 in
                 Some
                   (match rest with
                    | None -> Par_code_setup.bash_tool_contract
                    | Some r -> Par_code_setup.bash_tool_contract ^ "\n\n" ^ r)
               in
               let mode_before_invoke = !Par_code_mode.current in
               invoke_start_time := Unix.gettimeofday ();
               hit_cap := false;
               cost_precounted := false;
               let tool_count_before = match !conv with
                 | Some c -> List.length c.Types.messages
                 | None -> 0
               in
                let stream_cb, streamed_text =
                  make_stream_cb
                    ~cancelled:(fun () ->
                      if !cancel_pending then (stream_cancelled := true; true) else false)
                    ui in
               let max_turn = max_turn_active () in
               let invoke_result =
                 let turn_token =
                   Par.Cancellation.create_token (Par.Runtime.cancellation_root rt) in
                 turn_token_ref := Some turn_token;
                 Par_code_screen.set_turn_active screen true;
                 Fun.protect
                   ~finally:(fun () ->
                     turn_token_ref := None;
                     in_invoke := false;
                     Par_code_screen.set_turn_active screen false)
                   (fun () ->
                      let single msg =
                        Par_code_stream_retry.with_turn ~token:turn_token @@ fun () ->
                        Runtime.invoke_content rt
                          ~agent_id:(Par_code_mode.agent_id_for !Par_code_mode.current)
                          ~content:(Par_code_image.content_blocks ~text:msg turn_images)
                          ?conversation:!invoke_conversation
                          ~on_tool_event
                          ~on_chunk:(Some stream_cb)
                          ~enable_handoff:true
                          ?system_prompt_appendix:turn_appendix
                          ?skills
                          ~cancellation_token:turn_token
                          ~durable:true
                          ()
                      in
                      if not max_turn then single message
                      else begin
                        let n = !max_n in
                        Par_code_ui.render_notice ui
                          (Printf.sprintf
                             "[max mode] %d candidates running (read-only; the winner executes with the full toolset)..."
                             n);
                        Par_code_screen.set_activity screen
                          (Printf.sprintf "max · %d candidates" n);
                        let outcome =
                          with_deadline ~seconds:240.0
                            ~on_timeout:(fun () ->
                              Par.Cancellation.request_cancel turn_token
                                Types.User_cancelled;
                              Par_code_ui.render_warning ui
                                "[max mode] timed out after 240s \xe2\x80\x94 candidates cancelled";
                              { Par_code_max_mode.candidates = []; failures = [] })
                            (fun () ->
                               Par_code_max_mode.run_candidates ~rt
                                 ~agent_id:Par_code_max_mode.candidate_agent_id
                                 ~message ?conversation:!invoke_conversation
                                 ?system_prompt_appendix:combined_appendix ~n
                                 ~cancellation_token:turn_token
                                 ~on_candidate_done:(fun i ok ->
                                   Par_code_ui.render_notice ui
                                     (Printf.sprintf
                                        "  candidate %d/%d \xc2\xb7 %s"
                                        (i + 1) n
                                        (if ok then "done" else "failed")))
                                 ~on_candidate_progress:(fun i msg ->
                                   Par_code_screen.set_activity screen
                                     (Printf.sprintf "max %d/%d \xc2\xb7 %s"
                                        (i + 1) n msg))
                                 ())
                        in
                        match outcome.Par_code_max_mode.candidates with
                        | [] ->
                          if Par.Cancellation.is_cancelled turn_token then
                            Error
                              ( Types.Cancelled Types.User_cancelled
                              , (match !invoke_conversation with
                                 | Some c -> c
                                 | None -> { Types.messages = []; metadata = [] }) )
                          else begin
                            Par_code_ui.render_warning ui
                              "[max mode] all candidates failed \xe2\x80\x94 running a single pass";
                            single message
                          end
                        | cands ->
                          let texts =
                            List.map
                              (fun (c : Par_code_max_mode.candidate) ->
                                 c.Par_code_max_mode.text)
                              cands
                          in
                          let selector_fallback =
                            { Par_code_selector.default_choice with
                              kind = Par_code_selector.Execute
                            ; reasoning = "selector unavailable" }
                          in
                          let choice =
                            Par_code_ui.render_notice ui
                              "[max mode] selecting the best answer...";
                            Par_code_screen.set_activity screen "max \xc2\xb7 selecting";
                            with_deadline ~seconds:60.0
                              ~on_timeout:(fun () ->
                                Par_code_ui.render_warning ui
                                  "[max mode] selector timed out \xe2\x80\x94 running the request with the full toolset";
                                selector_fallback)
                              (fun () ->
                                 match
                                   Par_code_selector.choose ~rt
                                     ~user_message:message texts
                                 with
                                 | Ok ch -> ch
                                 | Error msg ->
                                   Par_code_ui.render_warning ui
                                     (Printf.sprintf
                                        "[max mode] selector failed (%s) \xe2\x80\x94 running the request with the full toolset"
                                        msg);
                                   selector_fallback)
                          in
                          Par_code_screen.set_activity screen "";
                          let idx =
                            if
                              choice.Par_code_selector.index
                              < List.length cands
                              && choice.Par_code_selector.index >= 0
                            then choice.Par_code_selector.index
                            else 0
                          in
                          let winner = List.nth cands idx in
                          List.iter replay_tool_event winner.Par_code_max_mode.events;
                          let failed =
                            List.length outcome.Par_code_max_mode.failures
                          in
                          List.iter
                            (fun (i, msg) ->
                               Par_code_ui.render_warning ui
                                 (Printf.sprintf
                                    "[max mode] candidate %d failed \xe2\x80\x94 %s"
                                    (i + 1) msg))
                            outcome.Par_code_max_mode.failures;
                          Par_code_ui.render_notice ui
                            (Printf.sprintf
                               "[max mode] selected candidate %d/%d%s \xe2\x80\x94 %s"
                               (winner.Par_code_max_mode.index + 1)
                               (List.length cands)
                               (if failed = 0 then ""
                                else Printf.sprintf " (%d failed)" failed)
                               (if choice.Par_code_selector.reasoning = "" then
                                  "no reasoning given"
                                else choice.Par_code_selector.reasoning));
                          cost :=
                            List.fold_left add_usage !cost
                              (Par_code_max_mode.candidate_usages outcome);
                          cost := add_generate_usage !cost choice.Par_code_selector.total_tokens;
                          (match choice.Par_code_selector.kind with
                           | Par_code_selector.Answer ->
                             if
                               Par_code_max_mode.admits_no_execution
                                 winner.Par_code_max_mode.text
                             then begin
                               Par_code_ui.render_notice ui
                                 "[max mode] the winning answer could not execute the request \xe2\x80\x94 running it with the full toolset";
                               single message
                             end else begin
                               cost_precounted := true;
                               Ok
                                 { Types.response =
                                     { Types.text =
                                         Some winner.Par_code_max_mode.text
                                     ; reasoning = []
                                     ; tool_calls = None
                                     ; finish_reason = Types.Stop
                                     ; usage = Par_code_max_mode.empty_usage
                                     ; model = ""
                                     }
                                 ; conversation =
                                     Par_code_payload.sanitize
                                       (Par_code_max_mode.restore_user_message
                                          ~original:message
                                          winner.Par_code_max_mode.conversation)
                                 ; approval_pending = None
                                 ; invoke_id = None
                                 }
                             end
                           | Par_code_selector.Execute ->
                             let winner_conv =
                               Par_code_payload.sanitize
                                 (Par_code_max_mode.restore_user_message
                                    ~original:message
                                    winner.Par_code_max_mode.conversation)
                             in
                             invoke_conversation := Some winner_conv;
                             if !compacted_input = None then
                               conv := Some winner_conv;
                             let plan = choice.Par_code_selector.plan in
                             Par_code_ui.render_notice ui
                               "[max mode] executing the selected approach";
                             single
                               (if String.trim plan = "" then message else plan))
                      end)
               in
               last_plan_path := None;
                (* v0.15.4: a turn that ends on tool calls (or is aborted mid-tool)
                   must commit its tool block, otherwise the rows stay unfolded
                   on screen until the next message. *)
                Par_code_ui.flush_tool_block ();
               let finish_conversation ?(strict = true)
                   (returned : Types.conversation) =
                 let returned =
                   Par_code_image.sanitize_conversation ~images:turn_images returned
                 in
                 let returned = Par_code_payload.sanitize returned in
                 match !compacted_input, !conv with
                 | Some compacted, Some full ->
                   Par_code_context.merge_after_compaction ~strict ~full
                     ~compacted ~returned
                 | _ -> returned
               in
                (match invoke_result with
                | Error (Types.Cancelled reason, recovered_conv) ->
                   turn_cancelled := true;
                   (* v0.15.7: a forced cancel now recovers the checkpoint or
                      keeps the user's message, so there is something to
                      save. An empty conversation still mints no session. *)
                   if recovered_conv.Types.messages <> [] then begin
                     conv := Some (finish_conversation recovered_conv);
                     Par_code_ui.flush_markdown ui;
                     incr turn_count;
                     save_conv ()
                   end else Par_code_ui.flush_markdown ui;
                  (match Par_code_chain.cancel_outcome reason with
                   | Par_code_chain.Pause_goal ->
                     (match !Par_code_goal.current with
                      | Some g when g.Par_code_goal.status = Par_code_goal.Active ->
                        Par_code_goal.pause_goal ();
                        Par_code_ui.render_notice ui
                          (Par_code_i18n.t "goal.set"
                           ^ " \xe2\x80\x94 /goal resume to continue")
                      | _ -> Par_code_ui.render_cancel ui "[cancelled by user]")
                   | Par_code_chain.Abort_goal r ->
                     (match !Par_code_goal.current with
                      | Some g when g.Par_code_goal.status = Par_code_goal.Active ->
                        Par_code_goal.mark_status Par_code_goal.Aborted;
                        ignore (Par_code_doom_loop.write_incident
                                  ~signal:"doom_loop" ~reason:r ~normalized:"" ~original:"");
                        Par_code_ui.render_error ui
                          ("goal aborted (doom loop) \xe2\x80\x94 " ^ r)
                      | _ ->
                        Par_code_ui.render_error ui
                          ("turn aborted (doom loop) \xe2\x80\x94 " ^ r)));
                  doom_abort := false; doom_force_judge := false;
                  cancel_pending := false
                | Error (e, final) when Par_code_turn_save.completed_with_cleanup_error e ->
                  conv := Some (finish_conversation final);
                  Par_code_turn_save.show_completed ui ~streamed:!streamed_text final;
                  Par_code_ui.render_warning ui (Par_code_setup.error_to_string e);
                  consecutive_invoke_errors := 0;
                  incr turn_count;
                  save_conv ()
                | Error (e, recovered_conv) ->
                   stream_interrupted := Par_code_stream_retry.is_interruption e;
                   conv := Some (finish_conversation recovered_conv);
                   (if turn_images <> []
                       && Par_code_image.is_vision_error
                            (Par.Types.string_of_error_category e ^ " "
                             ^ Par_code_setup.error_to_string e)
                    then begin
                      Par_code_screen.set_composer_state screen
                        ~input:message ~cursor:(String.length message);
                      Par_code_ui.render_warning ui
                        "The model rejected image input. The text task is back in the composer; remove the image or switch to a vision-capable model."
                    end);
                  (match e with
                   | Types.Invalid_input s
                     when String.length s > 0 && s.[0] = '{' ->
                     dump_payload_debug ui recovered_conv
                   | _ -> ());
                  Par_code_ui.flush_markdown ui;
                  if string_contains_i
                       ~haystack:(Par_code_setup.error_to_string e)
                       ~needle:"max iterations exceeded"
                  then hit_cap := true;
                  if Par_code_chain.counts_invoke_error e then
                    incr consecutive_invoke_errors;
                  turn_errored := true;
                  if !stream_cancelled then begin
                    turn_cancelled := true;
                    Par_code_ui.render_cancel ui "[cancelled by user]"
                  end else
                    Par_code_ui.render_error ui (Par_code_setup.error_to_string e);
                 save_conv ()
              | Ok { Types.response = resp; conversation = returned_conv; _ } ->
                 conv := Some (finish_conversation returned_conv);
                 if !stream_cancelled then begin
                   turn_cancelled := true;
                   Par_code_ui.flush_markdown ui;
                   Par_code_ui.render_cancel ui "[cancelled by user]"
                 end else begin
                   Par_code_ui.flush_markdown ui;
                  let has_visible_text =
                    if not !streamed_text then
                      (match resp.Types.text with
                       | Some text when text <> "" ->
                         (* Not streamed, but the answer is still markdown: run it
                            through the same renderer so `**bold**`, headings and
                            tables come out styled instead of raw. *)
                         Par_code_ui.render_llm_chunk ui
                           (Par.Types.Text_delta { text });
                         Par_code_ui.flush_markdown ui;
                         true
                       | Some _ | None ->
                         let reason = match resp.Types.finish_reason with
                           | Types.Content_filter -> " (content filter)"
                           | Types.Max_tokens -> " (max tokens)"
                           | _ -> ""
                         in
                         Par_code_ui.render_warning ui
                           (Printf.sprintf "[model returned no text%s]" reason);
                         false)
                    else true
                  in
                  if has_visible_text then
                    (match
                       Par_code_ui.finish_reason_notice
                         resp.Types.finish_reason
                     with
                     | Some notice -> Par_code_ui.render_warning ui notice
                     | None -> ());
                  Par_code_ui.render_line ui Par_code_ui.empty;
                 end;
                 if not !cost_precounted then cost := add_usage !cost resp.Types.usage;
                 consecutive_invoke_errors := 0;
                incr turn_count;
                save_conv ();
                (if not (!stop_after_save || !turn_cancelled || chained) &&
                    mode_before_invoke = Build && goal_appendix = None &&
                    Option.map String.trim resp.text = Some "/team" &&
                    resp.finish_reason = Stop then team_proposal := Some message);
                 if not !stop_after_save && not env_no_ckpt && ckpt_enabled then begin
                   (match mem_db, !conv, !session_id with
                    | Some t, Some c, Some sid ->
                      let pid = Par_code_memory.resolve_project_id () in
                      Par_code_checkpoint.maybe_checkpoint ~rt t
                        ~is_deleted:Par_code_session.is_session_deleted
                        ~in_flight:in_flight_checkpoint
                        ~session_id:sid ~project_id:pid c
                        ~turn_number:!turn_count ~enabled:ckpt_enabled ~interval:ckpt_interval
                        ~extract:auto_extract_on
                    | _ -> ())
                 end);
              if !stop_after_save then turn_cancelled := true;
              (if not !stop_after_save && mode_before_invoke = Par_code_mode.Plan
                && !Par_code_mode.current = Par_code_mode.Build
                && not (Par_code_plan_tools.submitted_plan_pending ()) then begin
                 (match !conv with
                  | Some c ->
                    (match Par_code_plan_tools.persist_plan_file c with
                     | Some path ->
                       last_plan_path := Some path;
                       Par_code_ui.render_notice ui (Printf.sprintf "Plan saved to %s" path)
                     | None -> ())
                  | None -> ())
                end);
                if not !stop_after_save then Par_code_chain.run_goal_evaluation
                  ~rt ~ui ~conv ~goal_feedback ~no_progress_streak
                  ~goal_verify_cmd ~doom_abort ~doom_abort_msg ~doom_force_judge
                  ~tool_count_before ~skip_ladder:!turn_errored
                  ~on_verify:(Par_code_turn_report.goal report)
                  ~goal_verify_timeout
                  ~is_cancelled:(fun () -> !cancel_pending) ()
             with ex ->
              turn_exn := true;
              (match ex with
               | Par_code_repl_io.Stream_cancel_requested ->
                 turn_cancelled := true;
                 cancel_pending := false;
                 doom_abort := false;
                 doom_force_judge := false;
                 Par_code_ui.flush_markdown ui;
                 (match !conv with
                  | Some _ -> save_conv ()
                  | None -> ());
                 Par_code_ui.render_cancel ui "[cancelled by user]"
               | _ ->
                 Par_code_ui.render_error ui
                   (Printf.sprintf "\n[error] %s" (Printexc.to_string ex))));
                (match Par_code_plan_tools.consume_submitted_plan () with
                  | Some path ->
                    last_plan_path := Some path;
                    Par_code_ui.render_success ui
                      (Printf.sprintf "Plan saved to %s. Switched to BUILD mode." path)
                  | None ->
                    if not !stop_after_save && not !turn_cancelled && not !stream_interrupted
                       && !Par_code_mode.current = Par_code_mode.Plan
                       && not (Par_code_plan_tools.plan_file_written_since !invoke_start_time)
                    then begin
                      (match !conv with
                       | Some c ->
                         (match Par_code_plan_tools.try_synthesize_plan rt c with
                          | Ok text when Par_code_plan_tools.has_six_sections text ->
                            (match Par_code_plan_tools.persist_text text with
                             | Some path ->
                               last_plan_path := Some path;
                               let prefix = if !hit_cap
                                 then "planner hit iteration cap"
                                 else "planner stopped early"
                               in
                               Par_code_ui.render_notice ui
                                 (Printf.sprintf "%s \xe2\x80\x94 synthesized plan saved to %s" prefix path)
                             | None -> ())
                          | _ ->
                            (match Par_code_plan_tools.persist_plan_file c with
                             | Some path ->
                               last_plan_path := Some path;
                               Par_code_ui.render_warning ui
                                 (Printf.sprintf "[plan synthesis failed \xe2\x80\x94 saved raw planner output to %s]" path)
                             | None -> ()))
                       | None -> ())
                     end);
                (* v0.18: close the turn visually before the chain/goal
                   machinery decides what comes next. The footer says which
                   model answered, how long it took, and what it spent. *)
                let footer_outcome =
                  if !turn_cancelled then `Cancelled
                  else if !turn_errored || !turn_exn then `Failed
                  else `Ok
                in
                Par_code_repl_io.render_turn_footer ui
                  ~model:(model_label ())
                  ~elapsed:(Unix.gettimeofday () -. !invoke_start_time)
                  ~tokens:(!cost.total_tokens - cost_before_turn)
                  ~outcome:footer_outcome;
                Par_code_turn_report.finish report screen ~cancelled:!turn_cancelled;
                let turn_tokens = !cost.total_tokens - cost_before_turn in
                last_turn_tokens := turn_tokens;
                let cfg_now = current_config () in
                let ledger = session_cost_snapshot () in
                (match cfg_now.Par_code_config.turn_warning_tokens with
                 | Some limit when limit > 0 && turn_tokens >= limit
                                  && not !turn_warning_shown ->
                   turn_warning_shown := true;
                   Par_code_ui.render_warning ui
                     (Printf.sprintf
                        "[budget warning] this turn used %d tokens (warning at %d); warning only, not stopped"
                        turn_tokens limit)
                 | _ -> ());
                (match cfg_now.Par_code_config.session_warning_tokens with
                 | Some limit when limit > 0 ->
                   let pct = ledger.total_tokens * 100 / limit in
                   if pct >= 100 && !session_warning_level < 100 then begin
                     session_warning_level := 100;
                     Par_code_ui.render_warning ui
                       (Printf.sprintf
                          "[budget warning] session used %d tokens (%d%% of %d); warning only, not stopped"
                          ledger.total_tokens pct limit)
                   end else if pct >= 80 && !session_warning_level < 80 then begin
                     session_warning_level := 80;
                     Par_code_ui.render_warning ui
                       (Printf.sprintf
                          "[budget warning] session used %d tokens (%d%% of %d); warning only, not stopped"
                          ledger.total_tokens pct limit)
                   end
                 | _ -> ());
                (* v0.7.3 W6: chaining decision — AFTER goal evaluation +
                   plan fallback so verdicts/blocks/switches are applied.
                   should_continue covers goal/mode/auto_chain/doom/cancel/
                   errors<2 (doom_abort reads false — live doom was already
                   consumed into an Aborted status above). *)
                let chain_st : Par_code_chain.chain_state = {
                  Par_code_chain.goal = !Par_code_goal.current;
                  mode = !Par_code_mode.current;
                  auto_chain = goal_auto_chain;
                  doom_aborted = !doom_abort;
                  cancelled = !turn_cancelled;
                  consecutive_invoke_errors = !consecutive_invoke_errors;
                } in
                if !turn_cancelled || !turn_exn then Par_code_chain.Chain_stop
                else if Par_code_chain.should_continue chain_st then
                  if !stream_interrupted then begin
                    Par_code_goal.pause_goal ();
                    Par_code_ui.render_notice ui (Par_code_i18n.t "goal.paused" ^ " · /goal resume");
                    Par_code_chain.Chain_stop
                  end else
                    Par_code_chain.Chain_continue (Par_code_chain.continuation_message ())
                else if !consecutive_invoke_errors >= 2 then begin
                  (* B16: should_continue said no on the streak — block here. *)
                  (match !Par_code_goal.current with
                   | Some g when g.Par_code_goal.status = Par_code_goal.Active ->
                     Par_code_goal.block_goal "llm_error_x2";
                     Par_code_ui.render_warning ui
                       "[goal blocked \xe2\x80\x94 LLM errors x2; check provider config, /goal resume to retry]"
                   | _ -> ());
                  Par_code_chain.Chain_stop
                end
                else Par_code_chain.Chain_stop
   in
   (* v0.7.3 W6: the chaining driver — feeds execute_turn's continuation
      back in as the next user message; no user input, no history entries.
      Tail-recursive, bounded by execute_turn's stop conditions. *)
   (* v0.15.1: @path references pull the file into the turn. The transcript keeps
     the message as typed; the model receives the text plus <file> sections. *)
  let expand_file_refs (message : string) : string =
    let max_bytes = 200 * 1024 in
    let n = String.length message in
    let is_space = function ' ' | '\t' | '\n' | '\r' -> true | _ -> false in
    let seen = Hashtbl.create 8 in
    let refs = Buffer.create 1024 in
    let workspace = Par.Runtime.workspace rt in
    let warn msg = Par_code_ui.render_warning ui msg in
    let add_file path =
      if path = "" || Hashtbl.mem seen path then ()
      else begin
        Hashtbl.add seen path ();
        match Par_code_workspace.admit_file workspace path with
        | Error e ->
          warn (Printf.sprintf "[file] skipped %s (%s)" path e)
        | Ok full ->
          (try
             let ic = open_in_bin full in
             Fun.protect
               ~finally:(fun () -> close_in_noerr ic)
               (fun () ->
                  let len = in_channel_length ic in
                  if len > max_bytes then
                    warn
                      (Printf.sprintf
                         "[file] skipped %s (%d bytes exceeds 200 KiB limit)"
                         path len)
                  else begin
                    let body = really_input_string ic len in
                    if String.contains body '\000' then
                      warn (Printf.sprintf "[file] skipped %s (binary file)" path)
                    else
                      Buffer.add_string refs
                        (Printf.sprintf "\n\n<file path=\"%s\">\n%s\n</file>"
                           path body)
                  end)
           with Sys_error e -> warn (Printf.sprintf "[file] skipped %s (%s)" path e))
      end
    in
    let rec scan i =
      if i >= n then ()
      else if
        message.[i] = '@'
        && (i = 0 || is_space message.[i - 1])
      then begin
        let j = i + 1 in
        if j >= n then ()
        else
          let path, next =
            if message.[j] = '"' || message.[j] = '\'' then begin
              let quote = message.[j] in
              let k = ref (j + 1) in
              while !k < n && message.[!k] <> quote do incr k done;
              let path =
                if !k > j + 1 then String.sub message (j + 1) (!k - j - 1)
                else ""
              in
              (path, if !k < n then !k + 1 else n)
            end else begin
              let k = ref j in
              while !k < n && not (is_space message.[!k]) do incr k done;
              (String.sub message j (!k - j), !k)
            end
          in
          add_file path;
          scan next
      end else scan (i + 1)
    in
    scan 0;
    message ^ Buffer.contents refs
  in
  let rec run_chain (message : string) : unit =
     (match with_progress (fun () -> execute_turn ~chained:true message) with
      | Par_code_chain.Chain_stop -> ()
      | Par_code_chain.Chain_continue next -> run_chain next)
   in
  (* v0.15.6: prompts typed while a turn was running live in the screen until
     delivered. At the start of every prompt hand them to the runtime, then run
     whatever the runtime has queued as a follow-up turn, so nothing typed is
     dropped even when the turn ended before a tool boundary. *)
  let rec deliver_queued_turns (fuel : int) : unit =
    if fuel > 0 then begin
      let local = Par_code_screen.take_queued screen in
      deliver_or_defer local;
      match Runtime.drain_steering rt with
      | [] -> ()
      | msgs ->
        let message = String.concat "\n\n" msgs in
        (match with_progress (fun () -> execute_turn ~chained:true message) with
         | Par_code_chain.Chain_stop -> ()
         | Par_code_chain.Chain_continue next -> run_chain next);
        deliver_queued_turns (fuel - 1)
    end
  in
  let begin_fresh_session () =
    bind_session ~sid:(Par_code_session.generate_uuid ()) None
  in
  let delete_session_now (requested : string) =
    let target =
      let requested = String.trim requested in
      if requested <> "" then
        match Par_code_session.resolve_scoped_id requested with
        | Ok id -> Some id
        | Error msg ->
          Par_code_ui.render_error ui (Printf.sprintf "[session] %s" msg);
          None
      else
        match Par_code_session.list_sessions ~limit:100 with
        | Error msg ->
          Par_code_ui.render_error ui
            (Printf.sprintf "[session] cannot list sessions: %s" msg);
          None
        | Ok [] ->
          Par_code_ui.render_notice ui "[session] no saved sessions to delete";
          None
        | Ok sessions ->
          let items =
            List.map
              (fun (s : Par_code_session.session_info) ->
                 Printf.sprintf "%s  %s" s.id s.title)
              sessions
          in
          (match
             Par_code_screen.pick screen
               ~title:"Delete which session?" ~items ~initial:0 ()
           with
           | None -> None
           | Some item ->
             String.sub item 0 (min 36 (String.length item)) |> Option.some)
    in
    match target with
    | None -> ()
    | Some sid ->
      let confirmed =
        Par_code_screen.ask screen
          ~title:"Delete saved session?"
          ~body:
            [ sid;
              "This removes its messages, search index, checkpoints, and cost ledger. Workspace files and provider consent are kept." ]
          ~options:[ ("y", "delete"); ("n", "cancel") ]
        = Some "y"
      in
      if not confirmed then
        Par_code_ui.render_notice ui "[session] deletion cancelled"
      else
        let was_current =
          match !session_id with
          | Some current -> current = sid
          | None -> false
        in
        (* Mark before Runtime.delete_session starts: a background checkpoint
           or extractor fiber may already be waiting on a model response. *)
        Par_code_session.mark_session_deleted sid;
        let outcome =
          match Runtime.delete_session rt sid with
          | Error e ->
            Error
              (Printf.sprintf "delete_session failed: %s"
                 (Par_code_setup.error_to_string e))
          | Ok result ->
            (match Par_code_session.delete_host_data sid with
             | Ok () -> Ok (result, None)
             | Error msg -> Ok (result, Some msg))
        in
        (match outcome with
         | Error msg ->
           Par_code_ui.render_error ui (Printf.sprintf "[session] %s" msg)
         | Ok (result, cleanup_error) ->
           orphans := List.filter (fun (info : Types.orphaned_invoke_info) ->
             info.session_id <> sid) !orphans;
           set_recovery_state ();
           if was_current then begin
             Par_code_screen.reset_transcript screen;
             begin_fresh_session ();
             Par_code_ui.render_notice ui
               "[session] deleted the current conversation; started a fresh session"
           end;
           Par_code_ui.render_success ui
             (Printf.sprintf
                "[session] deleted %s (%d messages, %d events, %d approvals)"
                (String.sub sid 0 (min 8 (String.length sid)))
                result.Par.Types.conversation_messages_deleted
                result.Par.Types.events_deleted
                result.Par.Types.approvals_deleted);
           (match cleanup_error with
            | None -> ()
            | Some msg ->
              Par_code_ui.render_warning ui
                (Printf.sprintf
                   "[session] host cleanup incomplete: %s; retry with /session delete %s"
                   msg sid)))
  in
  let rec loop () =
    deliver_queued_turns 8;
    (* Flush first so output rendered by a slash command (which does not flush)
       is on screen before the frame redraws around the input line. *)
    flush stdout;
    (* The screen owns input; Sys.Break can still land here from a signal
       outside the screen loop, and Cmdliner would print it as an internal
       error, so it exits like a normal quit. *)
    let read_input () =
      drain_notices ();
      update_ctx ();
      refresh_status screen ~tokens:!cost.Par_code_repl_io.total_tokens;
      (* The mode lives in the status bar; keep the input line quiet. *)
      (* Yield regularly while idle so background workflow/checkpoint fibers
         can finish and their queued notices paint without another keypress. *)
      let tick _ =
        Eio.Fiber.yield ();
        drain_notices ()
      in
      Par_code_screen.read_line screen ~tick ~prompt:"\xe2\x80\xba "
    in
    let line = try read_input () with Sys.Break -> exit_normally () in
    match line with
    | None ->
      exit_normally ()
    | Some line ->
      let trimmed = String.trim line in
      if trimmed = "" then loop ()
      else if trimmed.[0] = '!' then begin
        let cmd =
          String.trim (String.sub trimmed 1 (String.length trimmed - 1))
        in
        (match Par_code_shell.split_argv cmd with
         | [] -> Par_code_ui.render_notice ui "[shell] usage: !<command>"
         | argv ->
           (match Par_code_shell.deny_reason cmd with
            | Some _ ->
              Par_code_ui.render_error ui
                (Printf.sprintf "[shell] %s is denied by the permission rules"
                   cmd)
            | None ->
              (let started = Unix.gettimeofday () in
               let rendered = ref 0 in
               let stderr_rendered = ref false in
               let announced_truncation = ref false in
               let on_line tag line =
                 (match tag with
                  | `Stderr -> stderr_rendered := true
                  | `Stdout -> ());
                 if String.trim line <> "" then
                   if !rendered < 1000 then begin
                     incr rendered;
                     let prefix =
                       match tag with `Stdout -> "  " | `Stderr -> "! "
                     in
                     Par_code_screen.append_text screen (prefix ^ line)
                   end else if not !announced_truncation then begin
                     announced_truncation := true;
                     Par_code_screen.append_text screen
                       "  … (more output not shown; see the command's own log)"
                   end
               in
               let result =
                 with_shell_progress (fun ~cancelled ->
                     Par_code_setup.run_shell_stream argv ~on_line ~cancelled)
               in
               match result with
               | None ->
                 Par_code_ui.render_warning ui
                   "[shell] no process manager in this runtime"
               | Some (code, _out, err, was_cancelled) ->
                 (* Spawn errors (notably a missing executable) are returned in
                    [err] without ever flowing through [on_line]. Surface them
                    on screen; ordinary stderr was already streamed with the
                    [! ] prefix. *)
                 if String.trim err <> "" && not !stderr_rendered then
                   String.split_on_char '\n' err
                   |> List.iter (fun line ->
                          if String.trim line <> "" then
                            Par_code_screen.append_text screen ("! " ^ line));
                 let elapsed = Unix.gettimeofday () -. started in
                 if was_cancelled then
                   Par_code_ui.render_cancel ui
                     (Printf.sprintf "[shell] %s \xe2\x86\x92 cancelled after %.1fs"
                        cmd elapsed)
                 else
                   Par_code_ui.render_notice ui
                     (Printf.sprintf "[shell] %s \xe2\x86\x92 exit %d in %.1fs"
                        cmd code elapsed))));
        loop ()
      end
      else if trimmed.[0] = '/' then begin
        let parts = String.split_on_char ' ' trimmed in
        let cmd = match parts with c :: _ -> c | [] -> "" in
        (match cmd with
         | "/team" | "/agents" | "/roles" | "/teams" ->
           save_conv_if_dirty ();
           Par_code_team_ui.handle ?proposal:!team_proposal team ~cfg:(current_config ())
             ~session:(Runtime.get_session_id rt) ~progress:team_progress
             (Par_code_team_ui.words trimmed)
         | "/help" ->
           let rest =
             if String.length trimmed > 5 then
               String.trim (String.sub trimmed 5 (String.length trimmed - 5))
             else ""
           in
           (if rest = "" then Par_code_ui.render_help_core ui
            else if rest = "all" then Par_code_ui.render_help ui
            else
              let name =
                if String.length rest > 0 && rest.[0] = '/' then rest else "/" ^ rest
              in
              match Par_code_ui.command_description name with
              | Some desc ->
                Par_code_ui.render_notice ui (Printf.sprintf "%s — %s" name desc)
              | None ->
                Par_code_ui.render_warning ui
                  (Printf.sprintf "Unknown command help topic '%s'; try /help all" rest));
           loop ()
         | "/image" ->
           let arg =
             if String.length trimmed > 6 then
               String.trim
                 (String.sub trimmed 6 (String.length trimmed - 6))
             else ""
           in
           let lower = String.lowercase_ascii arg in
           if arg = "" then begin
             if !pending_images = [] then
               Par_code_ui.render_notice ui
                 "/image PATH attaches PNG, JPEG, or WebP; /image clear removes queued images"
             else begin
               Par_code_ui.render_notice ui "Images queued for the next turn:";
               List.iter
                 (fun (image : Par_code_image.t) ->
                    Par_code_ui.render_notice ui
                      ("  " ^ Par_code_image.label image))
                 !pending_images
             end
           end else if lower = "clear" then begin
             pending_images := [];
             Par_code_ui.render_notice ui "Queued images cleared"
           end else begin
             let protected_prefixes = protected_image_prefixes () in
             match Par_code_image.load ~protected_prefixes arg with
             | Error e ->
               Par_code_ui.render_error ui ("[image] " ^ e)
             | Ok image ->
               (match Par_code_image.append_checked !pending_images image with
                | Error e -> Par_code_ui.render_error ui ("[image] " ^ e)
                | Ok images ->
                  pending_images := images;
                  Par_code_ui.render_success ui
                    (Printf.sprintf "[image] queued %s (%d queued)"
                       (Par_code_image.label image) (List.length images)))
           end;
           loop ()
         | "/model" ->
           let arg =
             if String.length trimmed > 6 then
               String.trim (String.sub trimmed 6 (String.length trimmed - 6))
             else ""
           in
           if arg <> "" then (apply_model_now arg; loop ())
           else begin
           (* v0.15.3: the SDK lists models itself now (par#42 fixed in PAR
              0.17.3), so the config list is only a fallback for endpoints that
              do not implement the listing route. v0.20.0: the picker merges
              every configured profile and labels them [profile/model]. *)
           let listed =
             with_progress ~handle_keys:false (fun () ->
                 let attempt seconds =
                   match Par_code_setup.clock () with
                   | Some clock ->
                     (try
                        Some
                          (Eio.Time.with_timeout_exn clock seconds (fun () ->
                               Runtime.list_models rt ()))
                      with _ -> None)
                   | None -> Some (Runtime.list_models rt ())
                 in
                 (* v0.20.0: a cold TLS handshake to a remote profile can miss
                    the interactive budget. One explicit /model gets a second,
                    longer attempt before falling back to the cached list. *)
                 match attempt 1.5 with
                 | Some (Ok (_ :: _)) as ok -> ok
                 | _ -> attempt 3.0)
           in
           let models =
             model_choices
               (match listed with Some (Ok (_ :: _ as l)) -> l | _ -> [])
           in
           (if models <> [] then models_cache := models);
           let current = current_model_choice () in
           let why =
             match listed with
             | Some (Error e) -> Types.string_of_error_category e
             | Some (Ok _) -> "the endpoint returned no models"
             | None -> "the listing timed out"
           in
           let models =
             if current = "" || List.mem current models then models
             else current :: models
           in
           (if models = [] || models = [ current ] then
              Par_code_ui.render_notice ui
                (Printf.sprintf
                   "[model] no list from provider (%s); type a model name" why));
           (match
              Par_code_screen.pick screen ~title:"Model" ~items:models
                ~initial:(Option.value (List.find_index (( = ) current) models) ~default:0)
                ~allow_custom:true ()
            with
            | None -> Par_code_ui.render_notice ui "[model] unchanged"
            | Some m -> apply_model_now m);
           loop ()
           end
         | "/provider" ->
           let arg =
             if String.length trimmed > 9 then
               String.trim (String.sub trimmed 9 (String.length trimmed - 9))
             else ""
           in
           if arg <> "" then (apply_provider_now arg; loop ())
           else begin
           let cfg = current_config () in
           let profiles = Par_code_config.profiles cfg in
           let active = (Par_code_config.active_profile cfg).name in
           let items =
             List.map
               (fun (p : Par_code_providers.profile) ->
                  Printf.sprintf "%s%s%s"
                    (if String.lowercase_ascii p.name
                        = String.lowercase_ascii active then "* " else "  ")
                    p.name
                    (if p.model = "" then "" else "  (" ^ p.model ^ ")"))
               profiles
           in
           (match
              Par_code_screen.pick screen ~title:"Provider" ~items
                ~initial:(Option.value
                            (List.find_index
                               (fun (p : Par_code_providers.profile) ->
                                  String.lowercase_ascii p.name
                                  = String.lowercase_ascii active)
                               profiles)
                            ~default:0)
                ~allow_custom:true ()
            with
            | None -> Par_code_ui.render_notice ui "[provider] unchanged"
            | Some item ->
              let name = String.trim item in
              let name =
                if String.length name >= 2 && String.sub name 0 2 = "* "
                then String.sub name 2 (String.length name - 2) else name
              in
              let name = match String.index_opt name ' ' with
                | Some i -> String.sub name 0 i
                | None -> name in
              apply_provider_now name);
           loop ()
           end
         | "/connect" -> connect_now (); loop ()
         | line
           when String.length line >= 9
                && String.sub line 0 9 = "/sessions"
                && (String.length line = 9 || line.[9] = ' ') ->
           let limit =
             if String.length line <= 9 then 20
             else
               Par_code_session.parse_list_limit
                 (String.sub line 9 (String.length line - 9))
           in
           (match Par_code_session.list_sessions ~limit with
            | Error e ->
              Par_code_ui.render_error ui (Printf.sprintf "[sessions] %s" e)
            | Ok [] -> Par_code_ui.render_notice ui "[sessions] none saved yet"
            | Ok sessions ->
              (* v0.18.10: show what each session was about, from its latest
                 checkpoint, so resume is a choice rather than a guess. *)
              let tasks =
                match mem_db with
                | Some db ->
                  Par_code_checkpoint.latest_tasks db
                    ~project_id:(Par_code_memory.resolve_project_id ())
                | None -> []
              in
              let snippet sid =
                match List.assoc_opt sid tasks with
                | Some task when String.trim task <> "" ->
                  " \xc2\xb7 " ^ Par_code_ui.thinking_title ~max_bytes:28 task
                | _ -> ""
              in
              let items =
                List.map
                  (fun (s : Par_code_session.session_info) ->
                     let id = String.sub s.id 0 (min 8 (String.length s.id)) in
                     let title = s.title in
                     let title =
                       match String.trim title with
                       | "" | "(unavailable)" | "(empty)" ->
                         (match List.assoc_opt s.id tasks with
                          | Some task when String.trim task <> "" ->
                            Par_code_ui.thinking_title ~max_bytes:32 task
                          | _ -> "(untitled)")
                       | t -> Par_code_ui.thinking_title ~max_bytes:32 t
                     in
                     Printf.sprintf "%s  %s  %s  %d events%s" id title
                       (Par_code_session.format_age s.last_event_at)
                       s.event_count (snippet s.id))
                  sessions
              in
              (match
                 Par_code_screen.pick screen
                   ~title:
                     (if limit = 20 then
                        "Sessions (latest 20; /sessions 100 for more)"
                      else Printf.sprintf "Sessions (latest %d)" limit)
                   ~items ~initial:0 ()
               with
               | None -> ()
               | Some label ->
                 let prefix =
                   match String.index_opt label ' ' with
                   | Some i -> String.sub label 0 i
                   | None -> label
                 in
                 (match Par_code_session.resolve_scoped_id prefix with
                  | Error e ->
                    Par_code_ui.render_error ui (Printf.sprintf "[sessions] %s" e)
                  | Ok full ->
                    (match Par_code_session.load full with
                     | Error e ->
                       Par_code_ui.render_error ui
                         (Printf.sprintf "[sessions] %s" e)
                     | Ok None ->
                       Par_code_ui.render_warning ui
                         "[sessions] that session could not be loaded"
                     | Ok (Some c) ->
                       let c = Par_code_payload.sanitize c in
                       bind_session ~sid:full (Some c);
                       replay_conversation ~sid:full c;
                       Par_code_ui.render_success ui
                         (Printf.sprintf "session \xe2\x86\x92 %s (%d messages)"
                            (String.sub full 0 (min 8 (String.length full)))
                            (List.length c.Types.messages))))));
           loop ()
         | "/session" ->
           if trimmed = "/session delete"
              || String.starts_with ~prefix:"/session delete " trimmed
           then begin
             let requested =
               if trimmed = "/session delete" then ""
               else
                 String.sub trimmed 16 (String.length trimmed - 16)
             in
             delete_session_now requested;
             loop ()
           end else begin
             let msg_count = match !conv with
               | None -> 0
               | Some c -> List.length c.Types.messages
             in
             Par_code_ui.render_session_info ui
               ~agent_id:Par_code_setup.agent_id
               ~session_id:(match !session_id with Some s -> s | None -> "none")
               ~turn_count:!turn_count
               ~message_count:msg_count
           end
         | "/verbosity" ->
           let arg =
             let n = String.length "/verbosity" in
             String.trim (String.sub trimmed n (String.length trimmed - n))
           in
           let next =
             match String.lowercase_ascii arg with
             | "minimal" -> Some `Minimal
             | "normal" -> Some `Normal
             | "high" -> Some `High
             | "" ->
               Some
                 (match !verbosity with
                  | `Minimal -> `Normal
                  | `Normal -> `High
                  | `High -> `Minimal)
             | _ -> None
           in
           (match next with
            | None ->
              Par_code_ui.render_warning ui
                "[verbosity] usage: /verbosity [minimal|normal|high]"
            | Some v -> apply_verbosity_now v);
           loop ()
         | "/health" ->
           format_health ui (Runtime.health rt);
           Par_code_ui.render_notice ui
             ("  Embedding:  " ^ Par_code_embedding.status_line ());
           let project_root = Par_code_memory.resolve_project_id () in
           let config_dir = Par_code_config.config_dir () in
           let paths =
             Par_code_instructions.loaded_paths ~project_root ~config_dir ()
           in
           Par_code_ui.render_notice ui
             (match paths with
              | [] -> "  Instructions: none"
              | _ -> "  Instructions: " ^ String.concat ", " paths)
         | "/reset" ->
             begin_fresh_session ();
             Par_code_screen.reset_transcript screen;
             Par_code_ui.render_notice ui "[conversation reset]"
           | "/memory" ->
           let args =
             if String.length trimmed > 7 then
               String.sub trimmed 7 (String.length trimmed - 7)
             else ""
           in
           handle_memory_command args;
           loop ()
         | "/checkpoint" ->
             (match mem_db, !conv, !session_id with
              | Some t, Some c, Some sid ->
                let pid = Par_code_memory.resolve_project_id () in
                (* Manual /checkpoint is synchronous, but progress and the
                   final outcome belong to the active TUI backend. *)
                Par_code_ui.render_notice ui "[checkpoint] saving...";
                (try
                   match
                     Par_code_checkpoint.run_checkpoint_result ~rt t
                       ~is_deleted:Par_code_session.is_session_deleted
                       ~session_id:sid ~project_id:pid c ~turn_number:!turn_count
                       ~extract:false
                   with
                   | Ok (`Stored n) ->
                     Par_code_ui.render_success ui
                       (Printf.sprintf "[checkpoint stored at turn %d]" n)
                   | Ok `Skipped ->
                     Par_code_ui.render_notice ui "[checkpoint] nothing to save"
                   | Error msg -> Par_code_ui.render_error ui msg
                 with exn ->
                   Par_code_ui.render_error ui
                     (Printf.sprintf "[checkpoint failed: %s]"
                        (Printexc.to_string exn)))
              | _ ->
                Par_code_ui.render_warning ui "[checkpoint unavailable \xe2\x80\x94 need active session]");
            loop ()
          | "/checkpoints" ->
            (match mem_db, !session_id with
             | Some t, Some sid ->
               (match Par_code_checkpoint.load_checkpoints t ~session_id:sid with
                | Ok [] -> Par_code_ui.render_notice ui "No checkpoints for this session."
                | Ok entries ->
                  let rendered = Par_code_checkpoint.format_checkpoints entries in
                  Par_code_ui.render_notice ui rendered
                | Error (`Db_error msg) -> Par_code_ui.render_error ui (Printf.sprintf "Error: %s" msg))
             | _ -> Par_code_ui.render_warning ui "[checkpoints unavailable]");
            loop ()
         | "/quit" | "/exit" ->
             exit_normally ()
          | "/permissions" ->
            ignore (immediate_command trimmed);
            loop ()
          | "/undo" ->
            let rest =
              if String.length trimmed > 5 then
                String.trim (String.sub trimmed 5 (String.length trimmed - 5))
              else ""
            in
            let tokens = Par_code_shell.split_argv rest in
            let parse_undo tokens =
              match tokens with
              | [] -> Some (0, None)
              | [ n ] ->
                (match int_of_string_opt n with
                 | Some i -> Some (Stdlib.max 0 i, None)
                 | None -> None)
              | "file" :: path ->
                if path = [] then None
                else Some (0, Some (String.concat " " path))
              | n :: "file" :: path ->
                (match int_of_string_opt n with
                 | Some i when path <> [] ->
                   Some (Stdlib.max 0 i, Some (String.concat " " path))
                 | _ -> None)
              | _ -> None
            in
            (match parse_undo tokens with
             | None ->
               Par_code_ui.render_warning ui
                 "usage: /undo [n] | /undo [n] file <path>"
             | Some (index, path) ->
               Par_code_undo.run ~report ~screen ~ui ~workspace:(Runtime.workspace rt) ~index ~path);
            loop ()
          | "/snapshots" ->
            let entries =
              Par_code_snapshot.list_entries ~root:(Sys.getcwd ()) ~limit:10 ()
            in
            if entries = [] then
              Par_code_ui.render_notice ui "No snapshots yet."
            else begin
              Par_code_ui.render_notice ui "Snapshots (newest first):";
              List.iteri
                (fun i (e : Par_code_snapshot.entry) ->
                   Par_code_ui.render_notice ui
                     (Printf.sprintf "  %2d  %s  %s" i
                        (String.sub e.sha 0 8) e.reason))
                entries
            end;
            loop ()
          | "/cost" ->
            let metrics =
              let agents =
                Runtime.list_agents rt
                |> List.map (fun (a : Types.agent_config) ->
                     (a.id,
                      List.map (fun (t : Types.tool_descriptor) -> t.name)
                        a.tools))
              in
              let visible =
                Par_code_repl_io.tools_visible_of_agents
                  ~agent_id:Par_code_setup.agent_id agents
              in
              Par_code_repl_io.operational_metrics
                ~sdk:(Runtime.metrics_snapshot rt) ~tools_visible:visible
            in
            let context_tokens = match !conv with
              | Some c ->
                Par_code_context.token_estimate
                  ~overhead_tokens:(request_overhead_tokens ()) c
              | None -> 0
            in
            let cfg_now = current_config () in
            let ledger = session_cost_snapshot () in
            let quota = Runtime.quota_state rt () in
            let budgets =
              (match quota.Types.max_tokens_per_turn with
               | Some limit ->
                 [ Par_code_i18n.ts "cost.per_turn_limit"
                     [ string_of_int limit ] ]
               | None -> [])
              @
              (match quota.Types.max_total_tokens with
               | Some limit ->
                 [ Par_code_i18n.ts "cost.run_limit"
                     [ string_of_int limit;
                       string_of_int quota.Types.consumed_tokens;
                       string_of_int quota.Types.reserved_tokens;
                       string_of_int
                         (Option.value quota.Types.remaining_tokens
                            ~default:0) ] ]
               | None -> [])
              @
              (match quota.Types.last_rejection with
               | Some rejection ->
                 [ Par_code_i18n.ts "cost.last_rejection"
                     [ Par_code_error.quota_rejection_to_string rejection ] ]
               | None -> [])
            in
            let warnings =
              (match cfg_now.Par_code_config.session_warning_tokens with
               | Some limit when limit > 0 && ledger.total_tokens >= limit ->
                 [ Printf.sprintf
                     "session token warning reached: %d / %d (warning only; no automatic stop)"
                     ledger.total_tokens limit ]
               | _ -> [])
              @
              (match cfg_now.Par_code_config.turn_warning_tokens with
               | Some limit when limit > 0 && !last_turn_tokens >= limit ->
                 [ Printf.sprintf
                     "last turn token warning reached: %d / %d (warning only; no automatic stop)"
                     !last_turn_tokens limit ]
               | _ -> [])
            in
            let summary : Par_code_ui.cost_summary = {
              llm_calls = ledger.responses;
              llm_requests = ledger.requests;
              prompt_tokens = ledger.prompt_tokens;
              completion_tokens = ledger.completion_tokens;
              total_tokens = ledger.total_tokens;
              foreground_tokens = !cost.total_tokens;
              context_tokens;
              turn_count = !turn_count;
              metrics;
              budgets;
              warnings;
            } in
            Par_code_ui.render_cost ui summary;
            Par_code_team_ui.costs team
          | "/plan" ->
            let prev = Par_code_mode.switch Plan in
            if prev = Plan then
              Par_code_ui.render_notice ui "Already in plan mode."
            else
              Par_code_ui.render_success ui "Switched to PLAN mode. Agent will investigate and produce a plan. Use /build to start implementing.";
            loop ()

          | "/build" ->
            let prev = Par_code_mode.switch Build in
            if prev = Build then
              Par_code_ui.render_notice ui "Already in build mode."
            else begin
               (match !conv with
                | Some c ->
                  (match Par_code_plan_tools.persist_plan_file c with
                   | Some path ->
                     last_plan_path := Some path;
                     Par_code_ui.render_notice ui (Printf.sprintf "Plan saved to %s" path)
                   | None ->
                     Par_code_ui.render_warning ui "Could not save plan file (no assistant message or write error).")
                | None -> ());
              Par_code_ui.render_success ui "Switched to BUILD mode."
            end;
            loop ()
          | "/max" ->
            let rest =
              if String.length trimmed > 4 then
                String.trim (String.sub trimmed 4 (String.length trimmed - 4))
              else ""
            in
            (match String.lowercase_ascii rest with
             | "" ->
               Par_code_ui.render_notice ui
                 (Printf.sprintf
                    "[max mode: %s, %d candidates] usage: /max on | off | <2-5>"
                    (if !max_mode_on then "on" else "off") !max_n)
             | "on" ->
               max_mode_on := true;
               Par_code_ui.render_success ui
                 (Printf.sprintf
                    "Max mode on: %d candidates per turn (cost scales with N)."
                    !max_n)
             | "off" ->
               max_mode_on := false;
               Par_code_ui.render_notice ui "[max mode off]"
             | other ->
               (match int_of_string_opt other with
                | Some n when n >= 2 && n <= 5 ->
                  max_mode_on := true;
                  max_n := n;
                  Par_code_ui.render_success ui
                    (Printf.sprintf "Max mode on: %d candidates per turn." n)
                | _ ->
                  Par_code_ui.render_warning ui
                    "[max mode] candidates must be between 2 and 5"));
            loop ()
          | "/goal" ->
            let rest = if String.length trimmed > 5 then String.trim (String.sub trimmed 5 (String.length trimmed - 5)) else "" in
            if rest = "clear" then begin
              Par_code_goal.clear_goal ();
              Par_code_goal.clear_done_signal ();
              Par_code_ui.render_notice ui "[goal cleared]"
            end else if rest = "pause" then begin
              Par_code_goal.pause_goal ();
              Par_code_ui.render_notice ui
                (Par_code_i18n.t "goal.paused")
            end else if rest = "resume" then begin
              if Par_code_goal.resume_goal () then
                Par_code_ui.render_notice ui "[goal resumed — agent will continue next turn]"
              else
                Par_code_ui.render_warning ui "[cannot resume: goal not paused/blocked]"
            end else if rest = "" then
              (match !Par_code_goal.current with
               | Some g -> Par_code_ui.render_notice ui
                   (Printf.sprintf "[active goal: %s] (step %d/%d, %s)"
                      g.Par_code_goal.objective g.Par_code_goal.step_count
                      g.Par_code_goal.max_steps (Par_code_goal.status_label g.Par_code_goal.status))
               | None -> Par_code_ui.render_notice ui "[no active goal]")
            else begin
              if !Par_code_mode.current = Plan then
                ignore (Par_code_mode.switch Build);
              Par_code_goal.set_goal ~objective:rest ~max_steps:goal_max_steps ();
              Par_code_ui.render_success ui
                (Printf.sprintf "%s: %s\nAgent will be evaluated by the judge after each turn. Use goal_done tool when you believe the goal is met."
                   (Par_code_i18n.t "goal.set") rest)
            end;
            loop ()
          | "/skills" ->
            let rest =
              if String.length trimmed > 7 then
                String.trim (String.sub trimmed 7 (String.length trimmed - 7))
              else ""
            in
            if rest = "reload" then begin
              let sources =
                match Par_code_config.load () with
                | Some (c : Par_code_config.config) -> c.skill_sources
                | None -> []
              in
              let _, fetch_errs = Par_code_skills.sync_remote sources in
              List.iter
                (fun (url, reason) ->
                   Par_code_ui.render_warning ui
                     (Printf.sprintf "[skills] %s: %s" url reason))
                fetch_errs;
              let registered, rejected = Par_code_skills.reload ~rt () in
              Par_code_ui.render_notice ui
                (Printf.sprintf "[skills] reloaded: %d custom command(s)"
                   (List.length registered));
              List.iter
                (fun (id, reason) ->
                   Par_code_ui.render_warning ui
                     (Printf.sprintf "[skills] %s: %s" id reason))
                rejected
            end else if rest = "" then begin
              let entries = Par_code_skills.list_custom () in
              if entries = [] then
                Par_code_ui.render_notice ui
                  "No custom skills. Add .par/skills/<id>/skill.md (or ~/.par/skills/) and run /skills reload."
              else begin
                Par_code_ui.render_notice ui "Custom commands:";
                List.iter
                  (fun (e : Par_code_skills.entry) ->
                     Par_code_ui.render_notice ui
                       (Printf.sprintf "  /%s  %s  [%s]"
                          e.Par_code_skills.descriptor.id
                          e.Par_code_skills.descriptor.description
                          (Par_code_skills.source_string e.Par_code_skills.source)))
                  entries
              end
            end else
              Par_code_ui.render_warning ui "usage: /skills | /skills reload";
            loop ()
          | "/resume" ->
            let rest =
              if String.length trimmed > 7 then
                String.trim (String.sub trimmed 7 (String.length trimmed - 7))
              else ""
            in
            (match !orphans with
             | [] ->
               Par_code_screen.clear_recovery_banner screen;
               Par_code_ui.render_notice ui "[resume] nothing to resume"
             | _ when rest = "hide" ->
               Par_code_screen.clear_recovery_banner screen;
               Par_code_ui.render_notice ui "[resume] hidden. Use /resume list to show pending runs."
             | _ when rest = "list" ->
               set_recovery_state ();
               let items = Par_code_recovery.picker_items ~now:(Unix.gettimeofday ()) !orphans in
               Par_code_screen.append_text screen
                 (String.concat "\n" (["Pending runs in this workspace"] @ items @
                   [ "/resume [ID] continues an interrupted run.";
                     "/resume restore [ID] loads history and ends the task without running it.";
                     "/resume hide hides the banner. /resume discard asks before removing all pending runs." ]))
             | _ when rest = "discard" ->
               let ids =
                 List.map
                   (fun (info : Types.orphaned_invoke_info) -> info.invoke_id)
                   !orphans
               in
               if confirm_discard () then discard_orphans ids
               else Par_code_ui.render_notice ui "[resume] discard cancelled"
             | _ when rest = "restore" || String.starts_with ~prefix:"restore " rest ->
               let requested =
                 if rest = "restore" then ""
                 else
                   String.trim
                     (String.sub rest 7 (String.length rest - 7))
               in
               (match select_orphan ~title:"Restore interrupted session" requested with
                | Error msg -> Par_code_ui.render_warning ui ("[resume] " ^ msg)
                | Ok info ->
                  with_checkpoint info (fun _ merge ->
                    match Runtime.restore_orphaned_invoke rt ~invoke_id:info.invoke_id with
                    | Error e ->
                      Par_code_ui.render_error ui
                        (Printf.sprintf "[resume] restore %s failed: %s"
                           info.invoke_id (Par_code_setup.error_to_string e))
                    | Ok inspection ->
                      adopt_restored ~merge inspection;
                      refresh_status screen
                        ~tokens:!cost.Par_code_repl_io.total_tokens))
             | _ ->
               (match select_orphan ~title:"Continue interrupted run" rest with
                | Error msg -> Par_code_ui.render_warning ui ("[resume] " ^ msg)
                | Ok info ->
                  with_checkpoint info (fun inspection merge ->
                    let id = info.invoke_id in
                    let previous_sid = Runtime.get_session_id rt in
                    let previous_review = Par_code_review_policy.snapshot () in
                    let previous_rejections = Par_code_edit_review.suspend_rejections () in
                    let rollback () =
                      Runtime.set_session_id rt previous_sid;
                      Par_code_review_policy.restore previous_review;
                      previous_rejections ();
                      (match !conv with
                       | None -> Par_code_screen.reset_transcript screen
                       | Some c -> replay_conversation ~sid:previous_sid c);
                      drop_session_input ();
                      refresh_status screen ~tokens:!cost.total_tokens
                    in
                    Runtime.set_session_id rt info.session_id;
                    if previous_sid <> info.session_id then activate_review info.session_id;
                    replay_conversation ~sid:info.session_id (merge inspection.conversation);
                    if previous_sid <> info.session_id then drop_session_input ();
                    Par_code_ui.render_notice ui
                      (Printf.sprintf
                         "[resume] continuing %s; finished tool batches will not run \
                          again" id);
                    let started = Unix.gettimeofday () in
                    Par_code_screen.set_activity screen
                      "recover \xc2\xb7 reading checkpoint";
                    let stream_cb, streamed = Par_code_repl_io.make_stream_cb ui in
                    let resume_tool_event ev =
                      (match ev with
                       | Types.Tool_invoked { tool_name; _ } ->
                         Par_code_screen.set_activity screen
                           (Printf.sprintf "recover \xc2\xb7 tool %s" tool_name)
                       | Types.Tool_completed _ | Types.Tool_failed _ ->
                         Par_code_screen.set_activity screen
                           "recover \xc2\xb7 waiting for model"
                       | _ -> ());
                      on_tool_event ev
                    in
                    Par_code_turn_report.start report None;
                    let recovered =
                      let token =
                        Par.Cancellation.create_token
                          (Par.Runtime.cancellation_root rt)
                      in
                      turn_token_ref := Some token;
                      in_invoke := true;
                      Par_code_screen.set_turn_active screen true;
                      Fun.protect
                        ~finally:(fun () ->
                          turn_token_ref := None;
                          in_invoke := false;
                          Par_code_screen.set_turn_active screen false)
                        (fun () ->
                          try
                            Ok
                              (with_progress (fun () ->
                                 Par_code_screen.set_activity screen
                                   "recover \xc2\xb7 waiting for model";
                                 Par_code_stream_retry.with_turn ~token @@ fun () ->
                                 Runtime.recover_invoke rt ~invoke_id:id ~save:false ~update_current:false
                                   ~cancellation_token:token
                                   ~on_cancel:`Keep_checkpoint
                                   ~on_tool_event:resume_tool_event
                                   ~on_chunk:(Some stream_cb) ()))
                          with ex -> Error ex)
                    in
                    Par_code_screen.set_activity screen "";
                    let save_continued ?usage final =
                      let conversation = Par_code_payload.sanitize (merge final) in
                      bind_session ~source:`Continue ~sid:info.session_id (Some conversation);
                      Option.iter (fun u -> cost := add_usage !cost u) usage;
                      save_conv ();
                      drop_orphan_local id;
                      refresh_status screen ~tokens:!cost.Par_code_repl_io.total_tokens;
                      Par_code_ui.render_success ui (Printf.sprintf "[resume] %s continued" id)
                    in
                    (match recovered with
                     | Error ex ->
                       Par_code_ui.flush_markdown ui;
                       Par_code_ui.flush_tool_block ();
                       rollback ();
                       Par_code_ui.render_error ui
                         (Printf.sprintf "[resume] %s failed: %s" id
                            (Printexc.to_string ex))
                     | Ok (Error (err, final)) when Par_code_turn_save.completed_with_cleanup_error err ->
                       Par_code_ui.flush_tool_block ();
                       Par_code_turn_save.show_completed ui ~streamed:!streamed final;
                       Par_code_ui.render_warning ui (Par_code_setup.error_to_string err);
                       save_continued final
                     | Ok (Error (err, _)) ->
                       Par_code_ui.flush_markdown ui;
                       Par_code_ui.flush_tool_block ();
                       rollback ();
                       (match err with
                        | Types.Cancelled _ ->
                          Par_code_ui.render_cancel ui
                            (Printf.sprintf
                               "[resume] %s cancelled; checkpoint kept for retry"
                               id)
                        | _ ->
                          Par_code_ui.render_error ui
                            (Printf.sprintf "[resume] %s failed: %s" id
                               (Par_code_setup.error_to_string err)));
                       set_recovery_state ()
                     | Ok (Ok result) ->
                       Par_code_ui.flush_tool_block ();
                       Par_code_ui.flush_markdown ui;
                       (match result.Types.approval_pending with
                        | Some approval ->
                          rollback ();
                          Par_code_ui.render_warning ui
                            (Printf.sprintf
                               "[resume] paused for approval of %s; /resume can retry \
                                after the approval expires or is resolved"
                               approval.Types.tool_name);
                          set_recovery_state ()
                        | None ->
                          if not !streamed then
                            (match result.Types.response.Types.text with
                             | Some t when String.trim t <> "" ->
                               Par_code_ui.render_notice ui t
                             | _ ->
                               Par_code_ui.render_warning ui
                                 "[model returned no text]");
                          save_continued ~usage:result.Types.response.Types.usage result.conversation;
                          Par_code_repl_io.render_turn_footer ui
                            ~model:result.Types.response.Types.model
                            ~elapsed:(Unix.gettimeofday () -. started)
                            ~tokens:
                              !cost.Par_code_repl_io.total_tokens
                            ~outcome:`Ok
                        );
                       if result.Types.approval_pending <> None then
                         Par_code_ui.flush_markdown ui);
                    Par_code_turn_report.finish report screen
                      ~cancelled:(match recovered with Ok (Error (Types.Cancelled _, _)) -> true | _ -> false))));
            loop ()
          | "/mcp" ->
            let rest =
              if String.length trimmed > 4 then
                String.trim (String.sub trimmed 4 (String.length trimmed - 4))
              else ""
            in
            if rest = "reload" then begin
              let servers =
                match Par_code_config.load () with
                | Some (c : Par_code_config.config) -> c.mcp_servers
                | None -> []
              in
              let names_of tools =
                List.map (fun (d : Par.Types.tool_descriptor) -> d.name) tools
              in
              let before = names_of (Runtime.mcp_tool_descriptors rt) in
              (match Runtime.reload_mcp_servers rt ~servers with
               | Error e ->
                 Par_code_ui.render_error ui
                   (Printf.sprintf "[mcp] reload failed: %s"
                      (Par_code_setup.error_to_string e))
               | Ok descriptors ->
                 let after = names_of descriptors in
                 let added = List.filter (fun n -> not (List.mem n before)) after in
                 let removed = List.filter (fun n -> not (List.mem n after)) before in
                 let servers_now = ref 0 in
                 Par.Types.htbl_iter (Runtime.mcp_servers rt) (fun _ _ -> incr servers_now);
                 (* PAR 0.17.1 exposes the bindings behind the descriptors, so a
                    reloaded tool can be installed on an agent that is already
                    registered. Only agents that already hold an MCP tool are
                    touched — `explore` stays read-only by construction — plus
                    the main agent, which is where a first server shows up. *)
                 let bindings =
                   Par_code_setup.wrap_mcp_bindings
                     (Runtime.mcp_tool_bindings rt)
                 in
                 let add = bindings in
                 let holds_mcp (a : Par.Types.agent_config) =
                   List.exists
                     (fun (td : Par.Types.tool_descriptor) -> List.mem td.name before)
                     a.tools
                 in
                 let touched = ref [] in
                 List.iter
                   (fun (a : Par.Types.agent_config) ->
                      if holds_mcp a || a.id = Par_code_setup.agent_id then begin
                        let held = names_of a.tools in
                        let base_names =
                          List.filter (fun n -> not (List.mem n before)) held
                        in
                        let remove =
                          List.filter (fun n -> List.mem n held)
                            (List.sort_uniq compare (before @ after))
                        in
                        let add_for_agent =
                          List.filter
                            (fun (b : Par.Types.tool_binding) ->
                              not (List.mem b.descriptor.name base_names)
                              && (List.mem b.descriptor.name held
                                  || List.mem b.descriptor.name added))
                            add
                        in
                        match
                          Runtime.update_agent_tools rt ~agent_id:a.id
                            ~add:add_for_agent ~remove
                        with
                        | Ok () -> touched := a.id :: !touched
                        | Error e ->
                          Par_code_ui.render_warning ui
                            (Printf.sprintf "[mcp] %s: tools not updated: %s" a.id
                               (Par_code_setup.error_to_string e))
                      end)
                   (Runtime.list_agents rt);
                 Par_code_ui.render_notice ui
                   (Printf.sprintf
                      "[mcp] reloaded: %d server(s), %d tool(s); agents updated: %s"
                      !servers_now (List.length after)
                      (match !touched with [] -> "none" | ids -> String.concat ", " (List.rev ids)));
                 if added <> [] || removed <> [] then
                   Par_code_ui.render_notice ui
                     (Printf.sprintf
                        "[mcp] tool set changed (added: [%s], removed: [%s])"
                        (String.concat ", " added) (String.concat ", " removed)))
            end else begin
              let running = Runtime.mcp_servers rt in
            let rows = ref [] in
            Par.Types.htbl_iter running (fun id srv -> rows := (id, srv) :: !rows);
            let tools = Runtime.mcp_tool_descriptors rt in
            if !rows = [] then
              Par_code_ui.render_notice ui
             "No MCP servers. Add \"mcp_servers\" to ~/.par/config.json \
              (README.md, \"MCP servers\", has copy-paste stdio and HTTP \
              examples), then run /mcp reload."
            else begin
              Par_code_ui.render_notice ui
                (Printf.sprintf "MCP servers (%d), tools (%d):" (!rows |> List.length)
                   (List.length tools));
              List.iter
                (fun ((id : Par.Mcp_types.server_id), (srv : Par.Mcp_server.t)) ->
                   let state =
                     match Par.Mcp_server.status srv with
                     | Par.Mcp_server.Ready _ -> "ready"
                     | Par.Mcp_server.Starting -> "starting"
                     | Par.Mcp_server.Stopped -> "stopped"
                     | Par.Mcp_server.Failed _ -> "failed"
                   in
                   Par_code_ui.render_notice ui
                     (Printf.sprintf "  %s  %s  pid %d" (id :> string) state
                        (Par.Mcp_server.pid srv)))
                (List.rev !rows);
              List.iter
                (fun (td : Par.Types.tool_descriptor) ->
                   Par_code_ui.render_notice ui ("    tool: " ^ td.name))
                tools;
              Par_code_ui.render_notice ui
                "Edit ~/.par/config.json, then run /mcp reload to apply changes."
            end
            end;
            loop ()

          | "/flow" ->
            let rest =
              if String.length trimmed > 5 then
                String.trim (String.sub trimmed 5 (String.length trimmed - 5))
              else ""
            in
            let with_run id f =
              let run_id = Par.Types.Workflow_run_id.of_string id in
              f id run_id
            in
            let approval_roles (cp : Par.Types.workflow_checkpoint) =
              cp.allowed_roles
            in
            let roles_text_opt roles =
              match roles with
              | None -> "(any)"
              | Some roles -> roles_text roles
            in
            let status_text id st =
              match st with
              | Par.Types.Wf_suspended cp ->
                Printf.sprintf
                  "%s; allowed roles: %s; /flow approve %s <role>"
                  (Par_code_flow.status_line st)
                  (roles_text_opt (approval_roles cp)) id
              | _ -> Par_code_flow.status_line st
            in
            (match Par_code_flow.parse_command rest with
             | Par_code_flow.List_flows ->
               (match Par_code_flow.available () with
                | [] ->
                  Par_code_ui.render_notice ui
                    "No flows yet. Add .par/flows/<id>.json with a PAR \
                     workflow_def; README.md \"Delegation and workflows\" has \
                     a minimal copy-paste example."
                | ids ->
                  Par_code_ui.render_notice ui "Flows:";
                  List.iter
                    (fun id -> Par_code_ui.render_notice ui ("  " ^ id))
                    ids)
             | Par_code_flow.Run { id; spec } ->
               (match Par_code_flow.load id with
                | Error msg ->
                  Par_code_ui.render_error ui ("[flow] " ^ msg)
                | Ok def ->
                  let def =
                    match spec with
                    | None -> def
                    | Some spec ->
                      Par_code_flow.with_variable def "spec" spec
                  in
                  let unsafe =
                    List.filter
                      (fun a -> List.mem a Par_code_flow.interactive_agents)
                      (Par_code_flow.agent_ids def)
                  in
                  (match unsafe with
                   | [] -> ()
                   | ids ->
                     Par_code_ui.render_warning ui
                       (Printf.sprintf
                          "[flow] %s may stop and ask for approval. The prompt still \
                           reaches this terminal, so answer it when it appears; a run \
                           nobody is watching waits."
                          (String.concat ", " ids)));
                  match
                    Runtime.submit_workflow_async rt
                      (Par_code_flow.workflow_of def)
                  with
                  | Error e ->
                    Par_code_ui.render_error ui
                      ("[flow] could not start: "
                      ^ Par_code_setup.error_to_string e)
                  | Ok run_id ->
                    let id = Par.Types.Workflow_run_id.to_string run_id in
                    remember_active_flow id;
                    last_flow := Some id;
                    let status =
                      match Runtime.get_workflow_status rt run_id with
                      | Error _ -> Par_code_flow.status_line Par.Types.Wf_running
                      | Ok st -> Par_code_flow.status_line st
                    in
                    Par_code_ui.render_success ui
                      (Printf.sprintf "[flow] %s: %s" id status))
             | Par_code_flow.Status id_opt ->
               let id = match id_opt with Some id -> Some id | None -> !last_flow in
               (match id with
                | None ->
                  Par_code_ui.render_notice ui
                    "[flow] no run yet; /flow status <run-id>"
                | Some id ->
                  with_run id (fun id run_id ->
                      match Runtime.get_workflow_status rt run_id with
                      | Error e ->
                        Par_code_ui.render_error ui
                          ("[flow] " ^ Par_code_setup.error_to_string e)
                      | Ok st ->
                        Par_code_ui.render_notice ui
                          (Printf.sprintf "[flow] %s: %s" id (status_text id st))))
             | Par_code_flow.Cancel id ->
               with_run id (fun id run_id ->
                   match Runtime.cancel_workflow rt run_id with
                   | Error e ->
                     Par_code_ui.render_error ui
                       ("[flow] " ^ Par_code_setup.error_to_string e)
                   | Ok () ->
                     Par_code_ui.render_notice ui
                       (Printf.sprintf "[flow] %s cancelled" id))
             | Par_code_flow.Approve { id; approver } ->
               with_run id (fun id run_id ->
                   match Runtime.get_workflow_status rt run_id with
                   | Error e ->
                     Par_code_ui.render_error ui
                       ("[flow] " ^ Par_code_setup.error_to_string e)
                   | Ok (Par.Types.Wf_suspended cp) ->
                     (match
                       Par_code_flow.check_approver
                         ~allowed_roles:(approval_roles cp) ~approver
                     with
                      | Error msg ->
                        Par_code_ui.render_warning ui
                          (Printf.sprintf "[flow] %s: %s" id msg)
                      | Ok approver ->
                        Par_code_ui.render_notice ui
                          (Printf.sprintf
                             "[flow] approving %s as %s (continues in background)"
                             id approver);
                        Eio.Fiber.fork ~sw:(Runtime.cancellation_root rt)
                          (fun () ->
                            match
                              Runtime.approve_workflow rt run_id ~approver
                            with
                            | Error e ->
                              Par_code_ui.notify_error
                                (Printf.sprintf
                                   "[flow] %s approve failed: %s" id
                                   (Par_code_setup.error_to_string e))
                            | Ok () ->
                              (match
                                 Runtime.get_workflow_status rt run_id
                               with
                               | Error e ->
                                 Par_code_ui.notify_error
                                   (Printf.sprintf "[flow] %s: %s" id
                                      (Par_code_setup.error_to_string e))
                               | Ok st ->
                                 Par_code_ui.notify_success
                                   (Printf.sprintf "[flow] approved %s: %s" id
                                      (status_text id st)))))
                   | Ok st ->
                     Par_code_ui.render_warning ui
                       (Printf.sprintf
                          "[flow] %s is not waiting for approval: %s" id
                          (Par_code_flow.status_line st)))
             | Par_code_flow.Resume id ->
               with_run id (fun id run_id ->
                   match Runtime.get_workflow_status rt run_id with
                   | Error e ->
                     Par_code_ui.render_error ui
                       ("[flow] " ^ Par_code_setup.error_to_string e)
                   | Ok (Par.Types.Wf_suspended cp) ->
                     Par_code_ui.render_warning ui
                       (Printf.sprintf
                          "[flow] %s is suspended (waiting for approval); use /flow approve %s <role> (allowed roles: %s)"
                          id id (roles_text_opt (approval_roles cp)))
                   | Ok _ ->
                     (match Runtime.recover_workflow rt run_id with
                      | Error e ->
                        Par_code_ui.render_error ui
                          ("[flow] " ^ Par_code_setup.error_to_string e)
                      | Ok None ->
                        Par_code_ui.render_warning ui
                          (Printf.sprintf
                             "[flow] %s was not recovered (no orphaned running checkpoint)"
                             id)
                      | Ok (Some r) ->
                        Par_code_ui.render_success ui
                          (Printf.sprintf "[flow] %s done: %s in %.1fs" id
                             (match r.Types.status with
                              | `Success -> "success"
                              | `Partial -> "partial"
                              | `Failed -> "failed")
                             r.Types.elapsed)))
             | Par_code_flow.Usage ->
               Par_code_ui.render_warning ui
                 ("usage: " ^ Par_code_flow.usage));
            loop ()
          | "/distill" ->
            let rest =
              if String.length trimmed > 8 then
                String.trim (String.sub trimmed 8 (String.length trimmed - 8))
              else ""
            in
            if !Par_code_mode.current = Par_code_mode.Plan then
              Par_code_ui.render_warning ui
                "/distill writes a skill file; switch to build mode first (/build)"
            else begin
              (* v0.9.0 W2: the distiller is a real LLM call. Scope the turn
                 token to it so the first Ctrl+C cancels that call instead of
                 killing the REPL; the second press still force-exits. The
                 confirmation prompt runs outside the scope, so it keeps the
                 normal prompt-time signal behaviour. *)
              let tok =
                Par.Cancellation.create_token (Par.Runtime.cancellation_root rt)
              in
              with_progress ~handle_keys:false (fun () ->
                Par_code_distill.run ~rt ~ui ~mem_db
                  ~memory_allowed:
                    (Par_code_config.memory_allowed_for_active
                       (current_config ()))
                  ~conv:!conv ~args:rest ~cancellation_token:tok
                  ~on_invoke:(fun active ->
                    if active then begin
                      cancel_pending := false;
                      in_invoke := true;
                      turn_token_ref := Some tok
                    end else begin
                      turn_token_ref := None;
                      in_invoke := false
                    end)
                  ())
            end;
            loop ()
          | cmd when String.length cmd > 1 ->
            let id = String.sub cmd 1 (String.length cmd - 1) in
            (match Par_code_skills.find_manual id with
             | None ->
               Par_code_ui.render_error ui
                 (Printf.sprintf "Unknown command: %s (try /help or /skills)" cmd)
             | Some entry ->
               let args =
                 if String.length trimmed > String.length cmd then
                   String.trim
                     (String.sub trimmed (String.length cmd)
                        (String.length trimmed - String.length cmd))
                 else ""
               in
               (match Par_code_skills.read_body entry with
                | Error e ->
                  Par_code_ui.render_error ui
                    (Printf.sprintf "[skill %s] %s"
                       entry.Par_code_skills.descriptor.id e)
                | Ok body ->
                  ignore
                    (execute_turn ~chained:false
                       ~skills:[entry.Par_code_skills.descriptor.id]
                       ~skill_appendix:body args)))
          | _ ->
            Par_code_ui.render_error ui
              (Printf.sprintf "Unknown command: %s (try /help)" cmd)
         );
         loop ()
       end else begin
            (* Oracle R3(a): user turn may chain; prompt resumes after. *)
            let remaining, dropped_images, warnings =
              Par_code_image.extract_file_uris
                ~protected_prefixes:(protected_image_prefixes ())
                trimmed
            in
            List.iter
              (fun warning ->
                 Par_code_ui.render_warning ui ("[image] " ^ warning))
              warnings;
            if dropped_images <> [] then begin
              let queued = ref !pending_images in
              List.iter
                (fun image ->
                   match Par_code_image.append_checked !queued image with
                   | Error e -> Par_code_ui.render_error ui ("[image] " ^ e)
                   | Ok next ->
                     queued := next;
                     Par_code_ui.render_notice ui
                       ("[image] queued " ^ Par_code_image.label image))
                dropped_images;
              pending_images := !queued
            end;
            let remaining =
              if String.trim remaining = "" && !pending_images <> [] then
                "Describe and analyze the attached image(s)."
              else remaining
            in
            team_proposal := None;
            (match
               with_progress (fun () ->
                 execute_turn ~chained:false (expand_file_refs remaining))
             with
             | Par_code_chain.Chain_stop -> ()
             | Par_code_chain.Chain_continue next -> run_chain next);
            (match !team_proposal with
             | None -> ()
             | Some _ ->
               Par_code_team_ui.handle ?proposal:!team_proposal team ~cfg:(current_config ())
                 ~session:(Runtime.get_session_id rt) ~progress:team_progress ["/team"];
               team_proposal := None);
            loop ()
      end
  in
  (* v0.14.0 W2: Tab completion over slash commands / skill ids / flow ids is
     handled inside [Par_code_screen]; nothing is registered here any more. *)
  (match goal with
   | Some g when g <> "" ->
     Par_code_goal.set_goal ~objective:g ~max_steps:goal_max_steps ();
     Par_code_ui.render_success ui
       (Printf.sprintf "%s: %s\n%s" (Par_code_i18n.t "goal.set") g
          (Par_code_i18n.t "goal.starting"));
     run_chain g
   | _ -> ());
  loop ()

let run_single_shot (rt : Runtime.runtime) ~(mem_db : Par_code_memory.t option)
    ~message ~allow_edits ~images =
  let ui = Par_code_ui.create_backend () in
  if allow_edits then begin
    match Par_code_setup.env (), Par_code_setup.clock () with
    | Some env, Some clock ->
      (match
         Par_code_snapshot.capture_eio ~env ~clock ~root:(Sys.getcwd ())
           ~reason:"before one-shot edits" ()
       with
       | Ok (`Captured _) -> ()
       | Ok (`Skipped msg) | Error msg ->
         Par_code_ui.render_error ui
           ("cannot create an undo snapshot; refusing one-shot edits: " ^ msg);
         exit 1)
    | _ ->
      Par_code_ui.render_error ui
        "cannot create an undo snapshot in this environment; refusing one-shot edits";
      exit 1
  end;
  let scope = Par_code_memory.resolve_project_id () in
  let memory_appendix = build_memory_appendix mem_db in
  let system_appendix =
    join_appendices
      [ Some Par_code_setup.bash_tool_contract;
        build_instructions_appendix (); memory_appendix ]
  in
  let stream_cb, streamed_text = make_stream_cb ui in
  let content = Par_code_image.content_blocks ~text:message images in
  let result =
    Par_code_stream_retry.with_turn @@ fun () ->
    Runtime.invoke_content rt
     ~agent_id:Par_code_setup.agent_id
     ~content
     ~on_tool_event:(make_tool_event_callback ui ~rt ())
     ~on_chunk:(Some stream_cb)
     ~enable_handoff:true
     ?system_prompt_appendix:system_appendix
     ~durable:true
     ()
  in
  (match result with
   | Error (e, final) when Par_code_turn_save.completed_with_cleanup_error e ->
     Par_code_turn_save.show_completed ui ~streamed:!streamed_text final;
     Printf.eprintf "Warning: %s\n%!" (Par_code_setup.error_to_string e);
     Par_code_turn_save.save_single_shot rt ~scope ~images final
   | Error (e, _) ->
     Par_code_ui.flush_markdown ui;
     Par_code_ui.render_error ui (Par_code_setup.error_to_string e);
     exit 1
    | Ok { Types.response = resp; conversation = conv; _ } ->
      Par_code_ui.flush_markdown ui;
       let has_visible_text =
         if not !streamed_text then
           (match resp.Types.text with
            | Some text when text <> "" ->
              Par_code_ui.render_llm_chunk ui (Par.Types.Text_delta { text });
              Par_code_ui.flush_markdown ui;
              true
            | Some _ | None ->
              let reason = match resp.Types.finish_reason with
                | Types.Content_filter -> " (content filter)"
                | Types.Max_tokens -> " (max tokens)"
                | _ -> ""
              in
              Par_code_ui.render_warning ui
                (Printf.sprintf "[model returned no text%s]" reason);
              false)
         else true
       in
       if has_visible_text then
         (match Par_code_ui.finish_reason_notice resp.Types.finish_reason with
          | Some notice -> Par_code_ui.render_warning ui notice
          | None -> ());
      Par_code_ui.render_line ui Par_code_ui.empty;
      Par_code_turn_save.save_single_shot rt ~scope ~images conv)
