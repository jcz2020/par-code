open Cmdliner
open Par

let ui = Par_code_ui.create_backend ()

(* Startup reads the cached release tag only. It used to block on a GitHub
   request before [Cmd.eval] (0.9-8.6s measured on a mobile network, and the
   "2s timeout" was never enforced), and the notice went to stdout where
   notty's first frame wiped it. The notice is now rendered inside the TUI;
   a stale cache is refreshed by a detached child so the next launch sees a
   fresh tag. *)
let startup_update_notice () =
  match Sys.getenv_opt "PAR_NO_UPDATE_CHECK" with
  | Some "1" | Some "true" -> None
  | _ ->
    (if Par_code_upgrade.cache_needs_refresh () then
       match (try `Ok (Unix.fork ()) with _ -> `Failed) with
       | `Ok 0 ->
         (try Par_code_upgrade.fetch_latest_tag ~timeout:5.0 () |> ignore
          with _ -> ());
         exit 0
       | `Ok _ | `Failed -> ());
    Par_code_upgrade.cached_update_notice
      ~current:(Par_code_upgrade.current_version ())

let startup_model_refresh () =
  match Sys.getenv_opt "PAR_NO_MODEL_REFRESH" with
  | Some "1" | Some "true" -> ()
  | _ when not (Par_code_workspace.tty_pair () = (true, true)) -> ()
  | _ ->
    (match Par_code_config.load () with
     | None -> ()
     | Some _ ->
       (match (try `Ok (Unix.fork ()) with _ -> `Failed) with
        | `Ok 0 ->
          (try Par_code_connect.refresh_all () with _ -> ());
          exit 0
        | `Ok _ | `Failed -> ()))

let require_chat_config () =
  match Par_code_config.load () with
  | Some cfg -> cfg
  | None ->
    (match Par_code_config.last_error () with
     | Some e when Sys.file_exists (Par_code_config.config_path ()) ->
       Par_code_ui.render_error ui e;
       exit 1
     | _ ->
       let stdin_tty, stdout_tty = Par_code_workspace.tty_pair () in
       if stdin_tty && stdout_tty then begin
         Par_code_ui.render_notice ui
           "No provider configured. Run par connect now? [Y/n]";
         flush stdout;
         let answer =
           try String.lowercase_ascii (String.trim (input_line stdin))
           with End_of_file -> ""
         in
         if answer = "" || answer = "y" || answer = "yes" then begin
           ignore (Par_code_connect.run ~ui ())
         end;
         match Par_code_config.load () with
         | Some cfg -> cfg
         | None ->
           Par_code_ui.render_error ui "Connect a provider first (par connect).";
           exit 1
       end else
         Par_code_config.require_config ())

let load_cli_images workspace paths =
  let prefixes =
    workspace.Par.Workspace.policy.Par.Workspace.sensitive_prefixes
  in
  List.fold_left
    (fun acc path ->
       match Par_code_image.load ~protected_prefixes:prefixes path with
       | Error e ->
         Par_code_ui.render_error ui ("[image] " ^ e);
         exit 1
       | Ok image ->
         (match Par_code_image.append_checked acc image with
          | Ok next -> next
          | Error e ->
            Par_code_ui.render_error ui ("[image] " ^ e);
            exit 1))
    [] paths

let git_limits_warning ~root =
  if Par_code_workspace.has_git_repo ~root then None
  else
    Some
      (Par_code_i18n.t "git.limited"
       ^ " Run `git init` in the project to enable full approval classification and undo.")

let cmd_chat
    provider_opt api_key_opt api_base_opt model_opt
    persistence_opt db_uri_opt temp_opt prompt_opt max_iter_opt
    max_tokens_opt top_p_opt no_parallel_tools retention_days_opt
    continue_id_opt resume_opt goal_opt max_opt workspace_opt allow_edits
    image_paths =
  let stdin_tty, stdout_tty = Par_code_workspace.tty_pair () in
  if stdin_tty && not stdout_tty then begin
    Par_code_ui.render_error ui
      "standard output is not a terminal; use `par ask \"...\"` or pipe stdin";
    exit 1
  end;
  let interactive = stdin_tty && stdout_tty in
  (match Par_code_config.load () with
   | Some cfg ->
     Par_code_i18n.set_config_language cfg.Par_code_config.language
   | None -> ());
  let workspace =
    match Par_code_workspace.prepare ~interactive ?workspace:workspace_opt () with
    | Ok ws -> ws
    | Error e ->
      Par_code_ui.render_error ui e;
      exit 1
  in
  let cfg = require_chat_config () in
  let cfg =
    Par_code_config.merge cfg
      ~provider:provider_opt ~api_key:api_key_opt ~api_base:api_base_opt
      ~model:model_opt ~persistence:persistence_opt ~db_uri:db_uri_opt
      ~temperature:temp_opt ~system_prompt:prompt_opt ~max_iterations:max_iter_opt
      ~max_tokens:max_tokens_opt ~top_p:top_p_opt
      ~parallel_tool_execution:(if no_parallel_tools then Some false else None)
      ~event_retention_days:retention_days_opt
      ()
  in
  let continue_opt =
    match continue_id_opt with
    | [] -> None
    | "" :: _ -> Some ""
    | id :: _ -> Some id
  in
  let resume_target : Par_code_repl.resume_target =
    Par_code_repl_io.resume_target_of_cli ~resume:resume_opt
      ~continue:continue_opt
  in
  let images = load_cli_images workspace image_paths in
  let startup_warning =
    git_limits_warning ~root:(Par.Workspace.root workspace)
  in
  let update_notice = startup_update_notice () in
  startup_model_refresh ();
  Par_code_setup.setup_runtime cfg ~workspace
    ~allow_noninteractive_edits:allow_edits ~f:(fun rt mem_db ->
    (* No terminal pair to paint a frame on: treat stdin as the question and
       answer in plain text (the same path as `par ask`). *)
    if interactive then
      Par_code_repl.run rt ~mem_db ~resume:resume_target ?goal:goal_opt ?max:max_opt
        ?update_notice ?startup_warning ~initial_images:images ()
    else begin
      (match startup_warning with
       | Some msg -> Par_code_ui.render_warning ui msg
       | None -> ());
      let buf = Buffer.create 4096 in
      (try
         while true do
           Buffer.add_string buf (input_line stdin);
           Buffer.add_char buf '\n'
         done
       with End_of_file -> ());
      let message = String.trim (Buffer.contents buf) in
      if message = "" && images = [] then begin
        Printf.eprintf
          "par needs an interactive terminal; pipe a message in, or use `par ask \"…\"`.\n";
        exit 1
      end;
      let message =
        if message = "" then "Describe and analyze the attached image(s)."
        else message
      in
      Par_code_repl.run_single_shot rt ~mem_db ~message ~allow_edits ~images
    end)
  ()

let term_chat =
  let open Term in
  const cmd_chat
  $ Cli_args.provider_arg $ Cli_args.api_key_arg $ Cli_args.api_base $ Cli_args.model_name
  $ Cli_args.persistence_arg $ Cli_args.db_uri $ Cli_args.temperature_arg
  $ Cli_args.system_prompt_arg $ Cli_args.max_iterations
  $ Cli_args.max_tokens_arg $ Cli_args.top_p_arg $ Cli_args.no_parallel_tools
  $ Cli_args.retention_days $ Cli_args.continue_id_opt $ Cli_args.resume_opt $ Cli_args.goal_opt
  $ Cli_args.max_opt $ Cli_args.workspace_arg $ Cli_args.allow_edits_arg
  $ Cli_args.image_arg

let cmd_ask
    question_tokens
    provider_opt api_key_opt api_base_opt model_opt
    persistence_opt db_uri_opt temp_opt prompt_opt max_iter_opt
    max_tokens_opt top_p_opt no_parallel_tools retention_days_opt
    workspace_opt allow_edits image_paths =
  let question = String.concat " " question_tokens in
  let cfg = require_chat_config () in
  let cfg =
    Par_code_config.merge cfg
      ~provider:provider_opt ~api_key:api_key_opt ~api_base:api_base_opt
      ~model:model_opt ~persistence:persistence_opt ~db_uri:db_uri_opt
      ~temperature:temp_opt ~system_prompt:prompt_opt ~max_iterations:max_iter_opt
      ~max_tokens:max_tokens_opt ~top_p:top_p_opt
      ~parallel_tool_execution:(if no_parallel_tools then Some false else None)
      ~event_retention_days:retention_days_opt
      ()
  in
  let workspace =
    match Par_code_workspace.prepare ~interactive:false ?workspace:workspace_opt () with
    | Ok ws -> ws
    | Error e ->
      Par_code_ui.render_error ui e;
      exit 1
  in
  let images = load_cli_images workspace image_paths in
  let question =
    if question = "" && images <> [] then
      "Describe and analyze the attached image(s)."
    else question
  in
  if question = "" then begin
    Par_code_ui.render_error ui "Usage: par ask [--image PATH] <question>";
    exit 1
  end;
  Par_code_setup.setup_runtime cfg ~workspace
    ~allow_noninteractive_edits:allow_edits ~f:(fun rt mem_db ->
      Par_code_repl.run_single_shot rt ~mem_db ~message:question ~allow_edits
        ~images)
  ()

let term_ask =
  let open Term in
  const cmd_ask
  $ Cli_args.question_arg
  $ Cli_args.provider_arg $ Cli_args.api_key_arg $ Cli_args.api_base $ Cli_args.model_name
  $ Cli_args.persistence_arg $ Cli_args.db_uri $ Cli_args.temperature_arg
  $ Cli_args.system_prompt_arg $ Cli_args.max_iterations
  $ Cli_args.max_tokens_arg $ Cli_args.top_p_arg $ Cli_args.no_parallel_tools
  $ Cli_args.retention_days $ Cli_args.workspace_arg $ Cli_args.allow_edits_arg
  $ Cli_args.image_arg

let info_ask = Cmd.info "ask" ~doc:"Ask a single question and print the answer"

let cmd_config_show all =
  match Par_code_config.load () with
  | Some cfg ->
    if all then Par_code_config.show ~ui cfg
    else Par_code_config.show_summary ~ui cfg
  | None ->
    (match Par_code_config.last_error () with
     | Some e ->
       Par_code_ui.render_error ui
         (Printf.sprintf "Cannot read the configuration:\n%s" e)
     | None ->
       Par_code_ui.render_notice ui
         "No config found. Run `par connect` to add a provider.")

let term_config_show =
  let open Term in
  let all =
    Arg.(value & flag & info [ "all"; "a" ]
           ~doc:"Print every advanced field instead of the summary")
  in
  const cmd_config_show $ all

let info_config_show =
  Cmd.info "show" ~doc:"Print the active provider (--all for every field)"

let cmd_config_set field_opt value_opt =
  match field_opt, value_opt with
  | Some field, Some value ->
    let _cfg = Par_code_config.update_field ~field ~value in
    let display =
      match String.lowercase_ascii field with
      | f when f = "api_key" || f = "judge_api_key"
               || f = "embedding_api_key"
               || String.ends_with ~suffix:"_api_key" f ->
        Par_code_config.mask_api_key value
      | "embedding_headers" -> "<headers>"
      | _ -> value
    in
    Par_code_ui.render_notice ui (Printf.sprintf "Set %s = %s" field display)
  | None, None ->
    Par_code_ui.render_error ui
      "Usage: par config set <field> <value> (use `par config advanced` for the wizard)";
    exit 1
  | Some _, None ->
    Par_code_ui.render_error ui "Usage: par config set <field> <value>";
    exit 1
  | None, Some _ ->
    Par_code_ui.render_error ui "Usage: par config set <field> <value>";
    exit 1

let term_config_set =
  let open Term in
  const cmd_config_set
    $ Arg.(value & pos 0 (some string) None & info [] ~docv:"FIELD" ~doc:"Config field name (provider selects/creates a profile; models sets its list)")
    $ Arg.(value & pos 1 (some string) None & info [] ~docv:"VALUE" ~doc:"Value to set")

let info_config_set =
  Cmd.info "set" ~doc:"Set one config field (scripts; no prompts)"

let cmd_config_advanced () =
  match Par_code_config.load () with
  | None ->
    Par_code_ui.render_error ui
      "No config yet. Run `par connect` first, then `par config advanced`."
  | Some _ -> Par_code_config_wizard.run_wizard ~advanced_only:true ()

let term_config_advanced =
  let open Term in
  const (fun () -> cmd_config_advanced ()) $ const ()

let info_config_advanced =
  Cmd.info "advanced"
    ~doc:"Edit advanced settings only (temperature, iterations, context, approvals, embeddings)"

let cmd_config_menu () =
  (match Par_code_config.load () with
   | Some c ->
     Par_code_config.show_summary ~ui c;
     Par_code_ui.render_line ui (Par_code_ui.text "")
   | None ->
     Par_code_ui.render_notice ui
       "No provider connected yet. Choose 1 below (same flow as `par connect`).");
  Par_code_ui.render_line ui (Par_code_ui.text "Configuration:");
  List.iter
    (fun line -> Par_code_ui.render_line ui (Par_code_ui.text line))
    [ "  1) Connect a provider (picker, masked key, Enter defaults)";
      "  2) Switch active provider";
      "  3) Remove a provider";
      "  4) Advanced settings";
      "  5) Show the active provider";
      "  6) Quit" ];
  let rec loop () =
    match Par_code_ui.read_line ui
            ~prompt:(Par_code_ui.text "Choose [1-6, Enter quits]: ") with
    | None -> ()
    | Some answer ->
      (match String.lowercase_ascii (String.trim answer) with
       | "" | "6" | "q" | "quit" -> ()
       | "1" ->
         (match Par_code_connect.run ~ui () with
          | Ok () -> ()
          | Error e -> Par_code_ui.render_error ui e);
         loop ()
       | "2" ->
         Par_code_connect.list ~ui ();
         (match Par_code_ui.read_line ui
                  ~prompt:(Par_code_ui.text "Profile to activate: ") with
          | Some name when String.trim name <> "" ->
            (match Par_code_connect.use ~ui (String.trim name) with
             | Ok () -> ()
             | Error e -> Par_code_ui.render_error ui e)
          | _ -> Par_code_ui.render_notice ui "unchanged");
         loop ()
       | "3" ->
         Par_code_connect.list ~ui ();
         (match Par_code_ui.read_line ui
                  ~prompt:(Par_code_ui.text "Profile to remove: ") with
          | Some name when String.trim name <> "" ->
            (match Par_code_connect.remove ~ui (String.trim name) with
             | Ok () -> ()
             | Error e -> Par_code_ui.render_error ui e)
          | _ -> Par_code_ui.render_notice ui "unchanged");
         loop ()
       | "4" ->
         (match Par_code_config.load () with
          | Some _ -> Par_code_config_wizard.run_wizard ~advanced_only:true ()
          | None -> Par_code_ui.render_error ui "Connect a provider first (option 1).");
         loop ()
       | "5" ->
         (match Par_code_config.load () with
          | Some c -> Par_code_config.show_summary ~ui c
          | None -> Par_code_ui.render_notice ui "no config yet");
         loop ()
       | _ ->
         Par_code_ui.render_notice ui "Choose 1-6 (Enter quits).";
         loop ())
  in
  loop ()

let term_config_menu =
  let open Term in
  const (fun () -> cmd_config_menu ()) $ const ()

let cmd_connect_run () =
  match Par_code_connect.run () with
  | Ok () -> ()
  | Error e ->
    Par_code_ui.render_error ui e;
    exit 1

let cmd_connect_list () = Par_code_connect.list ()

let cmd_connect_use name =
  match Par_code_connect.use name with
  | Ok () -> ()
  | Error e ->
    Par_code_ui.render_error ui e;
    exit 1

let cmd_connect_remove name =
  match Par_code_connect.remove name with
  | Ok () -> ()
  | Error e ->
    Par_code_ui.render_error ui e;
    exit 1

let term_connect_run =
  let open Term in
  const (fun () -> cmd_connect_run ()) $ const ()

let term_connect_list =
  let open Term in
  const (fun () -> cmd_connect_list ()) $ const ()

let term_connect_use =
  let open Term in
  const cmd_connect_use
  $ Arg.(value & pos 0 string "" & info [] ~docv:"NAME" ~doc:"Provider profile to activate")

let term_connect_remove =
  let open Term in
  const cmd_connect_remove
  $ Arg.(value & pos 0 string "" & info [] ~docv:"NAME" ~doc:"Provider profile to remove")

let cmd_connect_group =
  Cmd.group ~default:term_connect_run
    (Cmd.info "connect" ~doc:"Connect a model provider (picker, masked key, defaults)")
    [ Cmd.v (Cmd.info "list" ~doc:"List connected providers") term_connect_list;
      Cmd.v (Cmd.info "use" ~doc:"Activate a provider profile") term_connect_use;
      Cmd.v (Cmd.info "remove" ~doc:"Remove a provider profile") term_connect_remove; ]

let cmd_config_group =
  Cmd.group ~default:term_config_menu
    (Cmd.info "config" ~doc:"Configure par (menu; advanced settings separately)")
    [ Cmd.v info_config_show term_config_show;
      Cmd.v info_config_set term_config_set;
      Cmd.v info_config_advanced term_config_advanced; ]

let cmd_upgrade check_opt to_opt uninstall_opt purge_opt =
  if purge_opt && not uninstall_opt then begin
    Par_code_ui.render_error ui "--purge requires --uninstall";
    exit 2
  end;
  if uninstall_opt then begin
    let dir = Par_code_config.config_dir () in
    if purge_opt then begin
      if Unix.isatty Unix.stdin then begin
        let prompt =
          Par_code_ui.textf
            "This will delete ALL of %s including config and sessions. Continue? [y/N] "
            dir
        in
        let answer =
          match Par_code_ui.read_line ui ~prompt with
          | Some s -> String.lowercase_ascii (String.trim s)
          | None -> ""
        in
        match answer with
        | "y" | "yes" -> ()
        | _ ->
          Par_code_ui.render_notice ui "Aborted.";
          exit 1
      end else begin
        Par_code_ui.render_error ui
          "--purge requires interactive terminal (stdin must be a tty)";
        exit 2
      end
    end;
    let bin_dir = Par_code_upgrade.running_bin_dir () in
    let cache = Filename.concat dir ".latest-cache.json" in
    let owned = Par_code_upgrade.installed_files ~bin_dir in
    if owned = [] then Par_code_ui.render_notice ui "Nothing to remove.";
    List.iter
      (fun path ->
         Par_code_ui.render_notice ui (Printf.sprintf "Removing %s" path);
         (try Sys.remove path with _ -> ()))
      owned;
    (try Sys.remove cache with _ -> ());
    if purge_opt then begin
      let rec rm_rf p =
        if Sys.file_exists p then
          if Sys.is_directory p then begin
            Array.iter (fun e -> rm_rf (Filename.concat p e)) (Sys.readdir p);
            Unix.rmdir p
          end else Sys.remove p
      in rm_rf dir
    end;
    Par_code_ui.render_success ui "Uninstalled.";
    exit 0
  end;
  if check_opt then begin
    let cur = Par_code_upgrade.current_version () in
    Par_code_ui.render_notice ui "Checking latest release...";
    (match Par_code_upgrade.fetch_latest_tag ~force:true ~timeout:2.0 () with
     | Error `Offline ->
       Par_code_ui.render_notice ui (Printf.sprintf "current: %s" cur);
       Par_code_ui.render_notice ui "offline — could not check latest";
       exit 1
     | Error (`Http msg) ->
       Par_code_ui.render_error ui (Printf.sprintf "Error checking latest: %s" msg);
       exit 1
      | Ok latest ->
        Par_code_ui.render_notice ui (Printf.sprintf "current: %s" cur);
        let lines, code =
          Par_code_upgrade.check_report ~current:cur ~latest
        in
        List.iter (fun line -> Par_code_ui.render_notice ui line) lines;
        exit code)
  end;
  match Par_code_upgrade.perform_upgrade ?target:to_opt () with
  | Ok (`Up_to_date ver) ->
    Par_code_ui.render_notice ui
      (Printf.sprintf "Already at %s - nothing to do" ver)
  | Ok (`Upgraded new_ver) ->
    Par_code_ui.render_success ui (Printf.sprintf "Upgraded to %s" new_ver)
  | Error (`Download_failed msg) ->
    Par_code_ui.render_error ui (Printf.sprintf "Upgrade failed (download): %s" msg);
    exit 1
  | Error `Checksum_mismatch ->
    Par_code_ui.render_error ui
      "Upgrade failed: checksum mismatch (the download may be corrupt - run it again)";
    exit 1
  | Error (`Smoke_test_failed msg) ->
    Par_code_ui.render_error ui (Printf.sprintf "Upgrade failed (smoke test): %s" msg);
    exit 1
  | Error (`Rename_failed msg) ->
    Par_code_ui.render_error ui
      (Printf.sprintf
         "Upgrade failed (install): %s - check write permission on the par binary" msg);
    exit 1
  | Error (`Source_build_failed msg) ->
    Par_code_ui.render_error ui
      (Printf.sprintf "Upgrade failed (source build): %s" msg);
    Par_code_ui.render_notice ui
      "Nothing was replaced; fix the cause above and run 'par upgrade' again.";
    exit 1

let term_upgrade =
  let open Term in
  const cmd_upgrade
  $ Cli_args.upgrade_check_arg $ Cli_args.upgrade_to_arg
  $ Cli_args.upgrade_uninstall_arg $ Cli_args.upgrade_purge_arg

let info_upgrade =
  Cmd.info "upgrade" ~doc:"Check for and install the latest par version"

(* Cmdliner 2.x has no [~aliases], and the update notice has always told people
   to run "par upgrade" — "par update" is the word they reach for instead. *)
let info_update =
  Cmd.info "update" ~doc:"Install the latest par version (same as upgrade)"

let parse_kind = function
  | "preference" -> Ok Par_code_memory.Preference
  | "convention" -> Ok Par_code_memory.Convention
  | "insight"    -> Ok Par_code_memory.Insight
  | "gotcha"     -> Ok Par_code_memory.Gotcha
  | "task_map"   -> Ok Par_code_memory.Task_map
  | s -> Error (Printf.sprintf
    "Unknown kind: %s (expected: preference|convention|insight|gotcha|task_map)" s)

let memory_db_path = function
  | None -> Par_code_config.db_path ()
  | Some cfg ->
    let `Sqlite path = Par_code_config.to_persistence_config cfg in
    path

let with_memory_db f =
  let path = memory_db_path (Par_code_config.load ()) in
  match Par_code_memory.open_db ~path () with
  | Error (`Db_error msg) ->
    Par_code_ui.render_error ui (Printf.sprintf "Error opening memory database: %s" msg);
    exit 1
  | Ok mem_db ->
    Fun.protect ~finally:(fun () -> Par_code_memory.close mem_db) (fun () -> f mem_db)

(* Conversation search lives in the SDK store now; commands that only read
   sessions open the persistence service directly, like the session group. *)
let with_persistence_db config f =
  let path = memory_db_path config in
  let retention = 30.0 *. 24.0 *. 60.0 *. 60.0 in
  match Sqlite_persistence.create ~retention_ttl:retention path with
  | Error e ->
    Par_code_ui.render_error ui
      (Printf.sprintf "Error opening database: %s" (Par_code_setup.error_to_string e));
    exit 1
  | Ok db ->
    Par_code_memory.drop_legacy_conversation_fts (Sqlite_persistence.raw_sqlite3_db db);
    Fun.protect ~finally:(fun () -> Sqlite_persistence.close db) (fun () -> f db)

let role_string = function
  | Types.System -> "system"
  | Types.User -> "user"
  | Types.Assistant -> "assistant"
  | Types.Tool -> "tool"

let format_kind = function
  | Par_code_memory.Preference -> "preference"
  | Par_code_memory.Convention -> "convention"
  | Par_code_memory.Insight    -> "insight"
  | Par_code_memory.Gotcha     -> "gotcha"
  | Par_code_memory.Task_map   -> "task_map"

let format_timestamp ts =
  let tm = Unix.localtime ts in
  Printf.sprintf "%04d-%02d-%02d"
    (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday

let truncate_summary s =
  let cut = Par_code_session.truncate_utf8 s 37 in
  if String.length cut < String.length s then cut ^ "..." else s

let render_memory_table (memories : Par_code_memory.memory list) =
  let rows =
    List.map (fun (m : Par_code_memory.memory) ->
      [ String.sub m.id 0 (min 8 (String.length m.id));
        format_kind m.kind;
        truncate_summary m.summary;
        format_timestamp m.updated_at ]
    ) memories
  in
  Par_code_ui.render_table ui
    ~headers:["ID"; "KIND"; "SUMMARY"; "UPDATED"]
    ~rows

let cmd_memory_list limit =
  with_memory_db (fun mem_db ->
    let project_id = Par_code_memory.resolve_project_id () in
    match Par_code_memory.list mem_db ~project_id ~limit () with
    | Error (`Db_error msg) ->
      Par_code_ui.render_error ui (Printf.sprintf "Error listing memories: %s" msg);
      exit 1
    | Ok [] ->
      Par_code_ui.render_notice ui "No memories found for this project."
    | Ok memories ->
      render_memory_table memories)

let cmd_memory_list_term =
  let open Term in
  const cmd_memory_list $ Cli_args.memory_limit_arg

let info_memory_list = Cmd.info "list" ~doc:"List all memories for this project"

let cmd_memory_add kind_str_opt summary_opt content_opt =
  match kind_str_opt, summary_opt, content_opt with
  | None, _, _ | _, None, _ | _, _, None ->
    Par_code_ui.render_error ui
      "--kind, --summary, and --content are all required";
    exit 1
  | Some kind_str, Some summary, Some content ->
    (match parse_kind kind_str with
     | Error msg ->
       Par_code_ui.render_error ui msg;
       exit 1
     | Ok kind ->
       with_memory_db (fun mem_db ->
         let project_id = Par_code_memory.resolve_project_id () in
         match Par_code_memory.add mem_db ~project_id ~kind ~content ~summary
                 ~citations:[] ~source:`Manual with
         | Error (`Db_error msg) ->
           Par_code_ui.render_error ui
             (Printf.sprintf "Error adding memory: %s" msg);
           exit 1
         | Ok id ->
           Par_code_ui.render_success ui (Printf.sprintf "Added memory #%s" id)))

let cmd_memory_add_term =
  let open Term in
  const cmd_memory_add
  $ Cli_args.memory_kind_arg $ Cli_args.memory_summary_arg
  $ Cli_args.memory_content_arg

let info_memory_add = Cmd.info "add" ~doc:"Add a new memory manually"

let cmd_memory_forget id =
  with_memory_db (fun mem_db ->
    let project_id = Par_code_memory.resolve_project_id () in
    let resolved_id =
      match Par_code_memory.resolve_memory_id mem_db ~project_id id with
      | Ok full_id -> full_id
      | Error msg ->
        Par_code_ui.render_error ui msg;
        exit 1
    in
    match Par_code_memory.forget mem_db ~id:resolved_id with
    | Error (`Db_error msg) ->
      Par_code_ui.render_error ui (Printf.sprintf "Error forgetting memory: %s" msg);
      exit 1
    | Ok () ->
      Par_code_ui.render_success ui (Printf.sprintf "Forgot memory #%s" resolved_id))

let cmd_memory_forget_term =
  let open Term in
  const cmd_memory_forget $ Cli_args.memory_id_arg

let info_memory_forget = Cmd.info "forget" ~doc:"Delete a memory by ID"

let cmd_memory_show id =
  with_memory_db (fun mem_db ->
    let project_id = Par_code_memory.resolve_project_id () in
    let resolved_id =
      match Par_code_memory.resolve_memory_id mem_db ~project_id id with
      | Ok full_id -> full_id
      | Error msg ->
        Par_code_ui.render_error ui msg;
        exit 1
    in
    match Par_code_memory.list mem_db ~project_id ~limit:10000 () with
    | Error (`Db_error msg) ->
      Par_code_ui.render_error ui (Printf.sprintf "Error listing memories: %s" msg);
      exit 1
    | Ok memories ->
      (match List.find_opt (fun (m : Par_code_memory.memory) -> m.id = resolved_id) memories with
       | None ->
         Par_code_ui.render_error ui (Printf.sprintf "memory #%s not found" resolved_id);
         exit 1
       | Some m ->
          let citations_line =
            match m.citations with
            | [] -> []
            | cits -> [ Par_code_ui.textf "Citations:  %s" (String.concat ", " cits) ]
          in
          let last_used_line =
            match m.last_used_at with
            | None -> []
            | Some ts -> [ Par_code_ui.textf "Last used:  %s" (format_timestamp ts) ]
          in
          let source_str =
            match m.source with
            | `Manual -> "manual"
            | `Agent -> "agent"
            | `Import -> "import"
          in
          let image =
            Par_code_ui.vcat (
              [ Par_code_ui.textf "ID:         %s" m.id;
                Par_code_ui.textf "Kind:       %s" (format_kind m.kind);
                Par_code_ui.textf "Summary:    %s" m.summary;
                Par_code_ui.textf "Content:    %s" m.content ]
              @ citations_line
              @ [ Par_code_ui.textf "Created:    %s" (format_timestamp m.created_at);
                  Par_code_ui.textf "Updated:    %s" (format_timestamp m.updated_at) ]
              @ last_used_line
              @ [ Par_code_ui.textf "Used:       %d times" m.usage_count;
                  Par_code_ui.textf "Source:     %s" source_str ]
            )
          in
          Par_code_ui.render_line ui image))

let cmd_memory_show_term =
  let open Term in
  const cmd_memory_show $ Cli_args.memory_id_arg

let info_memory_show = Cmd.info "show" ~doc:"Show full details of a memory by ID"

let cmd_memory_export output =
  with_memory_db (fun mem_db ->
    let project_id = Par_code_memory.resolve_project_id () in
    let md = Par_code_memory.export_markdown mem_db ~project_id in
    if md = "" then
      Par_code_ui.render_notice ui "No memories to export."
    else if output = "stdout" then
      Par_code_ui.render ui (Par_code_ui.text md)
    else begin
      let oc = open_out output in
      output_string oc md;
      close_out oc;
      Par_code_ui.render_success ui (Printf.sprintf "Exported to %s" output)
    end)

let cmd_memory_export_term =
  let open Term in
  const cmd_memory_export $ Cli_args.memory_output_arg

let info_memory_export = Cmd.info "export" ~doc:"Export memories as MEMORY.md"

let cmd_memory_prune dry_run older_than_days =
  with_memory_db (fun mem_db ->
    let project_id = Par_code_memory.resolve_project_id () in
    if dry_run then
      match Par_code_memory.prune_stale_dry_run mem_db ~project_id ~older_than_days with
      | Error (`Db_error msg) ->
        Par_code_ui.render_error ui (Printf.sprintf "Error checking memories: %s" msg);
        exit 1
      | Ok count ->
        Par_code_ui.render_notice ui (Printf.sprintf "Would prune %d stale memories" count)
    else
      match Par_code_memory.prune_stale mem_db ~project_id ~older_than_days with
      | Error (`Db_error msg) ->
        Par_code_ui.render_error ui (Printf.sprintf "Error pruning memories: %s" msg);
        exit 1
      | Ok count ->
        Par_code_ui.render_notice ui (Printf.sprintf "Pruned %d stale memories" count))

let cmd_memory_prune_term =
  let open Term in
  const cmd_memory_prune $ Cli_args.memory_dry_run_arg $ Cli_args.memory_older_than_arg

let info_memory_prune = Cmd.info "prune" ~doc:"Remove stale unused memories"

let format_bytes n =
  let f = float_of_int n in
  let gib = 1024.0 *. 1024.0 *. 1024.0 in
  let mib = 1024.0 *. 1024.0 in
  if f >= gib then Printf.sprintf "%.1f GiB" (f /. gib)
  else if f >= mib then Printf.sprintf "%.1f MiB" (f /. mib)
  else if f >= 1024.0 then Printf.sprintf "%.1f KiB" (f /. 1024.0)
  else Printf.sprintf "%d B" n

let cmd_memory_vacuum full =
  with_memory_db (fun mem_db ->
    let mode = if full then `Full else `Incremental in
    match Par_code_memory.reclaim mem_db ~mode with
    | Error (`Db_error msg) ->
      Par_code_ui.render_error ui
        (Printf.sprintf "Error reclaiming database space: %s" msg);
      exit 1
    | Ok (before, after) ->
      let size s = s.Par_code_memory.page_count * s.Par_code_memory.page_size in
      let before_bytes = size before and after_bytes = size after in
      let freed = max 0 (before_bytes - after_bytes) in
      let mode_note =
        if full then "VACUUM"
        else if before.Par_code_memory.auto_vacuum = 2 then "incremental"
        else "incremental (converted the database to auto_vacuum=INCREMENTAL)"
      in
      Par_code_ui.render_notice ui
        (Printf.sprintf "Reclaimed %s (%s): %s \xe2\x86\x92 %s, free pages %d \xe2\x86\x92 %d"
           (format_bytes freed) mode_note
           (format_bytes before_bytes) (format_bytes after_bytes)
           before.Par_code_memory.freelist_count after.Par_code_memory.freelist_count))

let cmd_memory_vacuum_term =
  let open Term in
  const cmd_memory_vacuum $ Cli_args.memory_vacuum_full_arg

let info_memory_vacuum =
  Cmd.info "vacuum"
    ~doc:"Reclaim disk space freed by pruned sessions and memories"

let cmd_memory_search query =
  with_memory_db (fun mem_db ->
    let project_id = Par_code_memory.resolve_project_id () in
    match Par_code_memory.recall mem_db ~project_id ~query ~limit:10 () with
    | Error (`Db_error msg) ->
      Par_code_ui.render_error ui (Printf.sprintf "Error searching memories: %s" msg);
      exit 1
    | Ok [] ->
      Par_code_ui.render_notice ui "No memories matched your query."
    | Ok memories ->
      render_memory_table memories)

let cmd_memory_search_term =
  let open Term in
  const cmd_memory_search $ Cli_args.memory_query_arg

let info_memory_search = Cmd.info "search" ~doc:"Full-text search memories"

let cmd_memory_consent modes =
  match Par_code_config.load () with
  | None ->
    Par_code_ui.render_error ui
      (Par_code_i18n.t "memory.consent.no_provider");
    exit 1
  | Some cfg ->
    Par_code_i18n.set_config_language cfg.Par_code_config.language;
    let parse_switch = function
      | [] -> `Status
      | [ mode ] ->
        (match String.lowercase_ascii (String.trim mode) with
         | "on" | "enable" -> `Set true
         | "off" | "disable" -> `Set false
         | _ -> `Invalid)
      | _ -> `Invalid
    in
    let modes =
      List.map (fun s -> String.lowercase_ascii (String.trim s)) modes
    in
    (match modes with
     | "embedding" :: rest ->
       (match Par_code_embedding.consent_endpoint cfg with
        | None ->
          Par_code_ui.render_notice ui
            (Par_code_i18n.t "memory.embedding_consent.none")
        | Some endpoint ->
          let render allowed =
            let state =
              Par_code_i18n.t
                (if allowed then "memory.embedding_consent.on"
                 else "memory.embedding_consent.off")
            in
            Par_code_ui.render_notice ui
              (Par_code_i18n.ts "memory.embedding_consent.status"
                 [ endpoint; state ])
          in
          (match parse_switch rest with
           | `Status ->
             render
               (Par_code_config.embedding_memory_allowed cfg endpoint)
           | `Invalid ->
             Par_code_ui.render_error ui
               "usage: par memory consent embedding [on|off]";
             exit 1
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
                       [ Printexc.to_string exn ]);
                  exit 1)))
     | _ ->
       let p, base, allowed = Par_code_config.active_memory_status cfg in
       match parse_switch modes with
       | `Status ->
         let state =
           Par_code_i18n.t
             (if allowed then "memory.state.on" else "memory.state.off")
         in
         Par_code_ui.render_notice ui
           (Par_code_i18n.ts "memory.consent.status" [ state; p.name; base ])
       | `Invalid ->
         Par_code_ui.render_error ui
           "usage: par memory consent [on|off|embedding [on|off]]";
         exit 1
       | `Set allow ->
         let updated = Par_code_config.set_memory_consent cfg p allow in
         (try
            Par_code_config.save updated;
            let message =
              Par_code_i18n.ts
                (if allow then "memory.consent.enabled"
                 else "memory.consent.disabled")
                [ p.name; base ]
            in
            if allow then Par_code_ui.render_success ui message
            else Par_code_ui.render_notice ui message
          with exn ->
            Par_code_ui.render_error ui
              (Par_code_i18n.ts "memory.consent.save_failed"
                 [ Printexc.to_string exn ]);
            exit 1))

let cmd_memory_consent_term =
  let open Term in
  const cmd_memory_consent $ Cli_args.memory_consent_mode_arg

let info_memory_consent =
  Cmd.info "consent"
    ~doc:"Show or change project-memory permission for the active endpoint"

let cmd_memory_search_history query =
  with_persistence_db (Par_code_config.load ()) (fun db ->
    match Sqlite_persistence.search_conversation_history ~limit:10 db query with
    | Error e ->
      Par_code_ui.render_error ui
        (Printf.sprintf "Error searching history: %s"
           (Par_code_setup.error_to_string e));
      exit 1
    | Ok [] ->
      Par_code_ui.render_notice ui "No history matched your query."
    | Ok hits ->
      let rows =
        List.map (fun (h : Types.conversation_search_hit) ->
          [ h.session_id;
            string_of_int h.seq;
            role_string h.message_role;
            truncate_summary h.snippet ]
        ) hits
      in
      Par_code_ui.render_table ui
        ~headers:["SESSION_ID"; "SEQ"; "ROLE"; "SNIPPET"]
        ~rows)

let cmd_memory_reindex () =
  let config = Par_code_config.load () in
  with_persistence_db config (fun db ->
    match Sqlite_persistence.reindex_conversation_search db with
    | Error e ->
      Par_code_ui.render_error ui
        (Printf.sprintf "Error reindexing history: %s"
           (Par_code_setup.error_to_string e));
      exit 1
    | Ok 0 ->
      Par_code_ui.render_notice ui "Conversation index is already up to date."
    | Ok n ->
      Par_code_ui.render_notice ui
        (Printf.sprintf "Indexed %d session(s) still in the single-blob layout." n));
  (* Both indexes must use the same configuration snapshot. *)
  match config with
  | None ->
    Par_code_ui.render_notice ui
      "No config found; skipped the memory vector rebuild."
  | Some cfg ->
    let configured =
      List.exists (Option.fold ~none:false ~some:(fun s -> String.trim s <> ""))
        [cfg.embedding_model; cfg.embedding_base_url]
    in
    let failed = ref true in
    Par_code_setup.setup_runtime cfg ~require_model:false
      ~force_memory_reindex:true ~start_mcp:false
      ~f:(fun _rt mem_db ->
        Par_code_ui.render_notice ui
          (Printf.sprintf "Memory vector index: %s"
             (Par_code_embedding.status_line ()));
        failed := Option.is_none mem_db ||
          (match Par_code_embedding.status () with
           | Ready { index = Indexed; _ } -> false
           | Ready _ -> true
           | Off _ -> configured)) ();
    if !failed then begin
      Par_code_ui.render_error ui "Memory vector rebuild failed.";
      exit 1
    end

let cmd_memory_reindex_term =
  let open Term in
  const cmd_memory_reindex $ const ()

let info_memory_reindex =
  Cmd.info "reindex"
    ~doc:"Rebuild the conversation search index and the memory vector index"

let cmd_memory_search_history_term =
  let open Term in
  const cmd_memory_search_history $ Cli_args.memory_query_arg

let info_memory_search_history =
  Cmd.info "search-history" ~doc:"Full-text search past session transcripts"

let cmd_memory =
  Cmd.group (Cmd.info "memory" ~doc:"Manage project memories")
    [ Cmd.v info_memory_list cmd_memory_list_term;
      Cmd.v info_memory_add cmd_memory_add_term;
      Cmd.v info_memory_forget cmd_memory_forget_term;
      Cmd.v info_memory_show cmd_memory_show_term;
      Cmd.v info_memory_export cmd_memory_export_term;
      Cmd.v info_memory_prune cmd_memory_prune_term;
      Cmd.v info_memory_search cmd_memory_search_term;
      Cmd.v info_memory_consent cmd_memory_consent_term;
      Cmd.v info_memory_search_history cmd_memory_search_history_term;
      Cmd.v info_memory_reindex cmd_memory_reindex_term;
      Cmd.v info_memory_vacuum cmd_memory_vacuum_term; ]

let cmd_plan_list limit =
  match Par_code_plan_tools.list_plans ~limit with
  | Error (`Plan_error msg) ->
    Par_code_ui.render_error ui (Printf.sprintf "Error listing plans: %s" msg);
    exit 1
  | Ok [] ->
    Par_code_ui.render_notice ui "No plans found."
  | Ok plans ->
    let rows =
      List.map (fun (p : Par_code_plan_tools.plan_entry) ->
        [ p.filename;
          string_of_int p.size;
          match p.timestamp with
          | Some ts -> format_timestamp ts
          | None -> "—" ]
      ) plans
    in
    Par_code_ui.render_table ui
      ~headers:["FILE"; "SIZE"; "CREATED"]
      ~rows

let cmd_plan_list_term =
  let open Term in
  const cmd_plan_list $ Cli_args.plan_limit_arg

let info_plan_list = Cmd.info "list" ~doc:"List saved plans"

let cmd_plan_show filename =
  match Par_code_plan_tools.show_plan filename with
  | Error (`Plan_error msg) ->
    Par_code_ui.render_error ui (Printf.sprintf "Error reading plan: %s" msg);
    exit 1
  | Ok content ->
    Par_code_ui.render ui (Par_code_ui.text content)

let cmd_plan_show_term =
  let open Term in
  const cmd_plan_show $ Cli_args.plan_file_arg

let info_plan_show = Cmd.info "show" ~doc:"Display a saved plan"

let cmd_plan_prune older_than_days =
  match Par_code_plan_tools.prune_plans ~older_than_days with
  | Error (`Plan_error msg) ->
    Par_code_ui.render_error ui (Printf.sprintf "Error pruning plans: %s" msg);
    exit 1
  | Ok 0 ->
    Par_code_ui.render_notice ui "No plans to prune."
  | Ok count ->
    Par_code_ui.render_notice ui (Printf.sprintf "Pruned %d plan(s)" count)

let cmd_plan_prune_term =
  let open Term in
  const cmd_plan_prune $ Cli_args.plan_older_than_arg

let info_plan_prune = Cmd.info "prune" ~doc:"Delete old plan files"

let cmd_plan =
  Cmd.group ~default:cmd_plan_list_term
    (Cmd.info "plan" ~doc:"Manage saved plans")
    [ Cmd.v info_plan_list cmd_plan_list_term;
      Cmd.v info_plan_show cmd_plan_show_term;
      Cmd.v info_plan_prune cmd_plan_prune_term; ]

(* -- Session management ----------------------------------------------------- *)

let cmd_session_list limit =
  match Par_code_session.list_sessions ~limit with
  | Error msg ->
    Par_code_ui.render_error ui (Printf.sprintf "Error listing sessions: %s" msg);
    exit 1
  | Ok [] ->
    Par_code_ui.render_notice ui "No sessions found."
  | Ok sessions ->
    let rows =
      List.map (fun s ->
        let short_id = String.sub s.Par_code_session.id 0 (min 8 (String.length s.Par_code_session.id)) in
        let title = s.Par_code_session.title in
        [ short_id;
          title;
          Par_code_session.format_age s.Par_code_session.last_event_at;
          string_of_int s.Par_code_session.event_count ]
      ) sessions
    in
    Par_code_ui.render_table ui
      ~headers:["ID"; "TITLE"; "LAST ACTIVITY"; "EVENTS"]
      ~rows

let cmd_session_list_term =
  let open Term in
  const cmd_session_list $ Cli_args.session_limit_arg

let info_session_list = Cmd.info "list" ~doc:"List saved sessions"

let write_file_atomic path content =
  let tmp = ref None in
  let cleanup () =
    match !tmp with
    | Some p when Sys.file_exists p -> (try Sys.remove p with _ -> ())
    | _ -> ()
  in
  try
    let dir = Filename.dirname path in
    let prefix = Filename.basename path ^ ".tmp." in
    let tmp_path = Filename.temp_file ~temp_dir:dir prefix "" in
    tmp := Some tmp_path;
    let fd = Unix.openfile tmp_path [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
    let oc = Unix.out_channel_of_descr fd in
    Fun.protect
      ~finally:(fun () -> close_out_noerr oc)
      (fun () ->
         output_string oc content;
         flush oc;
         Unix.fsync fd);
    close_out_noerr oc;
    Sys.rename tmp_path path;
    tmp := None
  with
  | Sys_error e ->
    cleanup ();
    Par_code_ui.render_error ui (Printf.sprintf "write failed: %s" e);
    exit 1
  | Unix.Unix_error (e, _, _) ->
    cleanup ();
    Par_code_ui.render_error ui
      (Printf.sprintf "write failed: %s" (Unix.error_message e));
    exit 1

let cmd_session_show id_or_prefix full =
  match Par_code_session.resolve_id id_or_prefix with
  | Error msg ->
    Par_code_ui.render_error ui msg;
    exit 1
  | Ok sid ->
    match Par_code_session.load sid with
    | Error msg ->
      Par_code_ui.render_error ui msg;
      exit 1
    | Ok (Some conv) ->
      let transcript =
        Par_code_session.render_transcript ~session_id:sid ~full conv
      in
      Par_code_ui.render ui (Par_code_ui.text transcript)
    | Ok None ->
      Par_code_ui.render_error ui (Printf.sprintf "Session not found: %s" sid);
      exit 1

let cmd_session_show_term =
  let open Term in
  const cmd_session_show $ Cli_args.session_id_arg $ Cli_args.session_full_arg

let info_session_show = Cmd.info "show" ~doc:"Show session details by ID or prefix"

let cmd_session_export id_or_prefix output full =
  match Par_code_session.resolve_id id_or_prefix with
  | Error msg ->
    Par_code_ui.render_error ui msg;
    exit 1
  | Ok sid ->
    (match Par_code_session.load sid with
     | Error msg ->
       Par_code_ui.render_error ui msg;
       exit 1
     | Ok None ->
       Par_code_ui.render_error ui (Printf.sprintf "Session not found: %s" sid);
       exit 1
     | Ok (Some conv) ->
       let markdown =
         Par_code_session.export_markdown ~session_id:sid ~full conv
       in
       if output = "stdout" then
         Par_code_ui.render ui (Par_code_ui.text markdown)
       else begin
         write_file_atomic output markdown;
         Par_code_ui.render_success ui
           (Printf.sprintf "Exported session %s to %s" sid output)
       end)

let cmd_session_export_term =
  let open Term in
  const cmd_session_export $ Cli_args.session_id_arg
  $ Cli_args.session_output_arg $ Cli_args.session_full_arg

let info_session_export =
  Cmd.info "export" ~doc:"Export a session as Markdown"

let cmd_session_fork id_or_prefix =
  match Par_code_session.resolve_id id_or_prefix with
  | Error msg ->
    Par_code_ui.render_error ui msg;
    exit 1
  | Ok sid ->
    (match Par_code_session.fork sid with
     | Error msg ->
       Par_code_ui.render_error ui (Printf.sprintf "Fork failed: %s" msg);
       exit 1
     | Ok new_id ->
       let short_id = String.sub new_id 0 (min 8 (String.length new_id)) in
       Par_code_ui.render_success ui
         (Printf.sprintf "Forked session %s → %s" sid short_id);
       Par_code_ui.render_notice ui "Use 'par --continue <new-id>' to resume the fork.")

let cmd_session_fork_term =
  let open Term in
  const cmd_session_fork $ Cli_args.session_id_arg

let info_session_fork = Cmd.info "fork" ~doc:"Create a copy of a session with a new ID"

let cmd_session_delete id_or_prefix yes =
  match Par_code_session.resolve_id id_or_prefix with
  | Error msg ->
    Par_code_ui.render_error ui msg;
    exit 1
  | Ok sid ->
    let confirmed =
      if yes then true
      else if Unix.isatty Unix.stdin && Unix.isatty Unix.stdout then begin
        Printf.printf
          "Delete session %s and its saved messages, checkpoints, and cost ledger? [y/N] %!"
          sid;
        match input_line stdin with
        | line ->
          let answer = String.lowercase_ascii (String.trim line) in
          answer = "y" || answer = "yes"
        | exception End_of_file -> false
      end
      else false
    in
    if not confirmed then begin
      Par_code_ui.render_error ui
        "Deletion needs confirmation. Re-run in a terminal or pass --yes.";
      exit 1
    end;
    (match Par_code_session.delete sid with
     | Error msg ->
       Par_code_ui.render_error ui (Printf.sprintf "Delete failed: %s" msg);
       exit 1
     | Ok (result, cleanup_error) ->
       Par_code_ui.render_success ui
         (Printf.sprintf
            "Deleted session %s (%d messages, %d events, %d approvals)."
            sid result.Par.Types.conversation_messages_deleted
            result.Par.Types.events_deleted result.Par.Types.approvals_deleted);
       match cleanup_error with
       | None -> ()
       | Some msg ->
         Par_code_ui.render_error ui
           (Printf.sprintf
              "Session was deleted, but host cleanup failed: %s\nRetry with: par session delete %s --yes"
              msg sid);
         exit 1)

let cmd_session_delete_term =
  let open Term in
  const cmd_session_delete $ Cli_args.session_id_arg
  $ Cli_args.session_yes_arg

let info_session_delete =
  Cmd.info "delete"
    ~doc:"Delete a session, its messages, checkpoints, and host cost ledger"

let cmd_session =
  Cmd.group ~default:cmd_session_list_term
    (Cmd.info "session" ~doc:"List, inspect, and manage saved sessions")
    [ Cmd.v info_session_list cmd_session_list_term;
      Cmd.v info_session_show cmd_session_show_term;
      Cmd.v info_session_fork cmd_session_fork_term;
      Cmd.v info_session_delete cmd_session_delete_term;
      Cmd.v info_session_export cmd_session_export_term; ]

let cmd =
  Cmd.group ~default:term_chat
    (Cmd.info "par" ~version:Par_code_version.version_info
       ~doc:"Interactive coding agent built on the PAR SDK — run 'par' to start the REPL, 'par connect' to add a provider, 'par ask \"question\"' for one-shot")
    [ cmd_connect_group;
      cmd_config_group;
      Cmd.v info_ask term_ask;
      Cmd.v info_upgrade term_upgrade;
      Cmd.v info_update term_upgrade;
      cmd_memory;
      cmd_plan;
      cmd_session; ]

(* Cmdliner wires only --version; accept the conventional -v alias before the
   group is parsed so it needs no config file and skips the update check. *)
let is_version_alias () =
  Array.length Sys.argv = 2 && Sys.argv.(1) = "-v"

let () =
  Mirage_crypto_rng_unix.use_default ();
  if not (Unix.isatty Unix.stdout) then Unix.putenv "TERM" "dumb";
  if is_version_alias () then begin
    print_endline Par_code_version.version_info;
    exit 0
  end;
  exit (Cmd.eval cmd)
