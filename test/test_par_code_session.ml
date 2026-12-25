open Par_code_session
open Par

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Array.iter
        (fun entry -> rm_rf (Filename.concat path entry))
        (Sys.readdir path);
      Unix.rmdir path
    end
    else Sys.remove path

let with_temp_home f =
  let dir = Filename.temp_file "par_session_delete_" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let old_home = Sys.getenv_opt "HOME" in
  Unix.putenv "HOME" dir;
  Fun.protect
    ~finally:(fun () ->
      (match old_home with
       | Some home -> Unix.putenv "HOME" home
       | None -> Unix.putenv "HOME" "");
      rm_rf dir)
    (fun () -> f dir)

let with_captured_stderr f =
  let path = Filename.temp_file "test_stderr" ".log" in
  let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
  let saved = Unix.dup Unix.stderr in
  Unix.dup2 fd Unix.stderr;
  Unix.close fd;
  Fun.protect
    ~finally:(fun () ->
      flush stderr;
      Unix.dup2 saved Unix.stderr;
      Unix.close saved)
    f;
  let ic = open_in_bin path in
  let n = in_channel_length ic in
  let s = really_input_string ic n in
  close_in ic;
  Sys.remove path;
  s

let test_format_age_seconds () =
  let now = Unix.gettimeofday () in
  Alcotest.(check string) "30 seconds" "30s ago" (format_age (now -. 30.0))

let test_format_age_minutes () =
  let now = Unix.gettimeofday () in
  Alcotest.(check string) "5 minutes" "5m ago" (format_age (now -. 300.0))

let test_format_age_hours () =
  let now = Unix.gettimeofday () in
  Alcotest.(check string) "2 hours" "2h ago" (format_age (now -. 7200.0))

let test_format_age_days () =
  let now = Unix.gettimeofday () in
  Alcotest.(check string) "3 days" "3d ago" (format_age (now -. 259200.0))

let test_resolve_id_full_uuid () =
  let full = "abcdef0123456789abcdef0123456789abcdef01" in
  Alcotest.(check (result string string)) "full UUID passes through"
    (Ok full) (resolve_id full)

let test_resolve_id_short_full_uuid () =
  let full_uuid = "12345678-1234-1234-1234-123456789abc" in
  Alcotest.(check (result string string)) "36 char UUID passes through"
    (Ok full_uuid) (resolve_id full_uuid)

let test_resolve_id_no_match () =
  with_temp_home (fun _ ->
    ignore (Par_code_config.config_dir ());
    Alcotest.(check (result string string)) "no match"
      (Error "No session matches prefix 'zzzzzznosession'")
      (resolve_id "zzzzzznosession");
    let id = "12345678-1234-1234-1234-123456789abc" in
    Alcotest.(check (result string string)) "resume checks full ID in project"
      (Error (Printf.sprintf "No session matches prefix '%s'" id))
      (resolve_scoped_id id))

let test_truncate_utf8_cjk () =
  let s = "用一句话说明 is_palindrome 的时间复杂度，以及更多内容" in
  let cut = truncate_utf8 s 20 in
  Alcotest.(check bool) "result is valid UTF-8" true (String.is_valid_utf_8 cut);
  Alcotest.(check bool) "no longer than the byte budget" true
    (String.length cut <= 20)

let test_truncate_utf8_exact_boundary () =
  let s = "用 recall_memory 搜索 'par'，告诉我返回了几条。" in
  let cut = truncate_utf8 s 50 in
  Alcotest.(check bool) "result is valid UTF-8" true (String.is_valid_utf_8 cut);
  Alcotest.(check int) "cuts before the split character" 48 (String.length cut)

let message role : Types.message =
  { role; content_blocks = []; tool_calls = None; tool_call_id = None; name = None }

let test_turn_count_fallback () =
  let conv =
    { Types.messages =
        [ message Types.User; message Types.Assistant; message Types.User ];
      metadata = [] }
  in
  Alcotest.(check int) "counts user messages" 2
    (turn_count_of_conversation conv)

let test_turn_count_roundtrip () =
  let conv =
    { Types.messages = [ message Types.User ];
      metadata = [ ("other", `String "kept") ] }
  in
  let saved = with_turn_count conv 7 in
  Alcotest.(check int) "metadata wins" 7
    (turn_count_of_conversation saved);
  Alcotest.(check (option string)) "other metadata preserved"
    (Some "kept")
    (match List.assoc_opt "other" saved.metadata with
     | Some (`String s) -> Some s
     | _ -> None);
  Alcotest.(check int) "negative values clamp to zero" 0
    (turn_count_of_conversation (with_turn_count conv (-3)))

let test_migrate_legacy_scopes () =
  let path = Filename.temp_file "test_session_migration" ".db" in
  Sys.remove path;
  let db = Sqlite3.db_open path in
  ignore (Sqlite3.exec db "CREATE TABLE conversations (session_id TEXT PRIMARY KEY, scope TEXT)");
  ignore (Sqlite3.exec db "CREATE TABLE checkpoints (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, project_id TEXT NOT NULL, turn_number INTEGER NOT NULL, checkpoint_json TEXT NOT NULL, created_at REAL NOT NULL)");
  ignore (Sqlite3.exec db
    "INSERT INTO conversations VALUES ('sess-aaa', '')");
  ignore (Sqlite3.exec db
    "INSERT INTO conversations VALUES ('sess-bbb', '')");
  ignore (Sqlite3.exec db
    "INSERT INTO conversations VALUES ('sess-ccc', 'already-set')");
  ignore (Sqlite3.exec db
    "INSERT INTO checkpoints VALUES ('ckpt-1', 'sess-aaa', '/home/user/project', 1, '{}', 1.0)");
  ignore (Sqlite3.exec db
    "INSERT INTO checkpoints VALUES ('ckpt-2', 'sess-bbb', '/home/user/project', 1, '{}', 1.0)");
  Par_code_session.migrate_legacy_scopes db;
  let get_scope sid =
    let stmt = Sqlite3.prepare db "SELECT scope FROM conversations WHERE session_id = ?" in
    ignore (Sqlite3.bind_text stmt 1 sid);
    ignore (Sqlite3.step stmt);
    let s = Sqlite3.column_text stmt 0 in
    ignore (Sqlite3.finalize stmt);
    s
  in
  Alcotest.(check string) "sess-aaa backfilled"
    "/home/user/project" (get_scope "sess-aaa");
  Alcotest.(check string) "sess-bbb backfilled"
    "/home/user/project" (get_scope "sess-bbb");
  Alcotest.(check string) "sess-ccc unchanged"
    "already-set" (get_scope "sess-ccc");
  Par_code_session.migrate_legacy_scopes db;
  Alcotest.(check string) "idempotent sess-aaa"
    "/home/user/project" (get_scope "sess-aaa");
  ignore (Sqlite3.db_close db);
  Sys.remove path

let test_migrate_no_checkpoints () =
  let path = Filename.temp_file "test_session_migration_nockpt" ".db" in
  Sys.remove path;
  let db = Sqlite3.db_open path in
  ignore (Sqlite3.exec db "CREATE TABLE conversations (session_id TEXT PRIMARY KEY, scope TEXT)");
  ignore (Sqlite3.exec db "CREATE TABLE checkpoints (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, project_id TEXT NOT NULL, turn_number INTEGER NOT NULL, checkpoint_json TEXT NOT NULL, created_at REAL NOT NULL)");
  ignore (Sqlite3.exec db
    "INSERT INTO conversations VALUES ('sess-orphan', '')");
  let stderr = with_captured_stderr (fun () ->
    Par_code_session.migrate_legacy_scopes db) in
  let get_scope sid =
    let stmt = Sqlite3.prepare db "SELECT scope FROM conversations WHERE session_id = ?" in
    ignore (Sqlite3.bind_text stmt 1 sid);
    ignore (Sqlite3.step stmt);
    let s = Sqlite3.column_text stmt 0 in
    ignore (Sqlite3.finalize stmt);
    s
  in
  Alcotest.(check string) "orphan left empty"
    "" (get_scope "sess-orphan");
  Alcotest.(check string) "no migration noise when nothing migrated"
    "" stderr;
  ignore (Sqlite3.db_close db);
  Sys.remove path

let test_migrate_multi_checkpoint_latest_wins () =
  let path = Filename.temp_file "test_session_migration_multi" ".db" in
  Sys.remove path;
  let db = Sqlite3.db_open path in
  ignore (Sqlite3.exec db "CREATE TABLE conversations (session_id TEXT PRIMARY KEY, scope TEXT)");
  ignore (Sqlite3.exec db "CREATE TABLE checkpoints (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, project_id TEXT NOT NULL, turn_number INTEGER NOT NULL, checkpoint_json TEXT NOT NULL, created_at REAL NOT NULL)");
  ignore (Sqlite3.exec db
    "INSERT INTO conversations VALUES ('sess-multi', '')");
  ignore (Sqlite3.exec db
    "INSERT INTO checkpoints VALUES ('ckpt-old', 'sess-multi', '/old/project', 1, '{}', 1000.0)");
  ignore (Sqlite3.exec db
    "INSERT INTO checkpoints VALUES ('ckpt-new', 'sess-multi', '/new/project', 5, '{}', 2000.0)");
  Par_code_session.migrate_legacy_scopes db;
  let stmt = Sqlite3.prepare db "SELECT scope FROM conversations WHERE session_id = ?" in
  ignore (Sqlite3.bind_text stmt 1 "sess-multi");
  ignore (Sqlite3.step stmt);
  let scope = Sqlite3.column_text stmt 0 in
  ignore (Sqlite3.finalize stmt);
  Alcotest.(check string) "latest checkpoint wins" "/new/project" scope;
  ignore (Sqlite3.db_close db);
  Sys.remove path

let test_parse_list_limit () =
  let open Par_code_session in
  Alcotest.(check int) "default" 20 (parse_list_limit "");
  Alcotest.(check int) "explicit" 100 (parse_list_limit "100");
  Alcotest.(check int) "zero falls back" 20 (parse_list_limit "0");
  Alcotest.(check int) "capped" 200 (parse_list_limit "999");
  Alcotest.(check int) "garbage falls back" 20 (parse_list_limit "abc")

let test_replay_omitted () =
  let open Par.Types in
  let text = Text_block { text = "x"; cache_control = None } in
  let tool =
    Tool_use_block
      { id = "1"; name = "bash"; arguments = `Null; cache_control = None }
  in
  let msg role content_blocks =
    { role; content_blocks; tool_calls = None; tool_call_id = None; name = None }
  in
  Alcotest.(check int) "plain text is replayable" 0
    (Par_code_session.replay_omitted
       [ msg User [ text ]; msg Assistant [ text ] ]);
  Alcotest.(check int) "tool use omitted" 1
    (Par_code_session.replay_omitted [ msg Assistant [ tool ] ]);
  Alcotest.(check int) "system omitted" 1
    (Par_code_session.replay_omitted [ msg System [ text ] ]);
  Alcotest.(check int) "mixed assistant message counted" 1
    (Par_code_session.replay_omitted [ msg Assistant [ text; tool ] ])

let test_list_sessions_includes_fork_without_events () =
  let path = Filename.temp_file "test_session_list" ".db" in
  Sys.remove path;
  let db = Sqlite3.db_open path in
  ignore (Sqlite3.exec db
    "CREATE TABLE conversations (session_id TEXT PRIMARY KEY, messages_json TEXT NOT NULL DEFAULT '', metadata_json TEXT NOT NULL DEFAULT '', updated_at REAL NOT NULL, turn_count INTEGER NOT NULL DEFAULT 0, scope TEXT)");
  ignore (Sqlite3.exec db
    "CREATE TABLE events (id INTEGER PRIMARY KEY, session_id TEXT NOT NULL, timestamp REAL NOT NULL, payload TEXT)");
  (* The source session wrote events; the fork copied the conversation row
     and wrote none (it is listed the moment it exists, like `/sessions`). *)
  ignore (Sqlite3.exec db
    "INSERT INTO conversations VALUES ('source', '', '', 100.0, 1, '/proj')");
  ignore (Sqlite3.exec db
    "INSERT INTO conversations VALUES ('fork', '', '', 200.0, 1, '/proj')");
  ignore (Sqlite3.exec db
    "INSERT INTO conversations VALUES ('other', '', '', 300.0, 1, '/elsewhere')");
  ignore (Sqlite3.exec db
    "INSERT INTO events (session_id, timestamp) VALUES ('source', 90.0), ('source', 110.0)");
  let got = Par_code_session.list_sessions_from_db db ~scope:"/proj" ~limit:10 in
  Alcotest.(check int) "both project sessions listed" 2 (List.length got);
  Alcotest.(check (list string)) "newest first" [ "fork"; "source" ]
    (List.map (fun (s : Par_code_session.session_info) -> s.id) got);
  let fork = List.find (fun (s : Par_code_session.session_info) -> s.id = "fork") got in
  Alcotest.(check int) "fork has no events" 0 fork.event_count;
  Alcotest.(check (float 0.001)) "fork uses conversation updated_at" 200.0
    fork.last_event_at;
  let source = List.find (fun (s : Par_code_session.session_info) -> s.id = "source") got in
  Alcotest.(check int) "source event count kept" 2 source.event_count;
  Alcotest.(check (float 0.001)) "source uses last event" 110.0
    source.last_event_at;
  ignore (Sqlite3.db_close db);
  Sys.remove path

let scalar_int db sql =
  let stmt = Sqlite3.prepare db sql in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
    (fun () ->
       match Sqlite3.step stmt with
       | Sqlite3.Rc.ROW -> Sqlite3.column_int stmt 0
       | _ -> -1)

let test_delete_atomic_sdk_then_host () =
  with_temp_home (fun _home ->
      ignore (Par_code_config.config_dir ());
      let path = Par_code_config.db_path () in
      let sid = generate_uuid () in
      let conv =
        { Types.messages = [ message Types.User ];
          metadata = [] }
      in
      (match Sqlite_persistence.create ~retention_ttl:0.0 path with
       | Error _ -> Alcotest.fail "create persistence failed"
       | Ok db ->
         (match
            Sqlite_persistence.save_conversation ~scope:"/project" db sid conv
          with
          | Ok () -> ()
          | Error _ -> Alcotest.fail "save conversation failed");
         Sqlite_persistence.close db);
      let host = Sqlite3.db_open path in
      ignore
        (Sqlite3.exec host
           "CREATE TABLE checkpoints (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, project_id TEXT NOT NULL, turn_number INTEGER NOT NULL, checkpoint_json TEXT NOT NULL, created_at REAL NOT NULL)");
      ignore
        (Sqlite3.exec host
           "CREATE TABLE par_code_session_cost (session_id TEXT PRIMARY KEY, requests INTEGER NOT NULL DEFAULT 0, responses INTEGER NOT NULL DEFAULT 0, prompt_tokens INTEGER NOT NULL DEFAULT 0, completion_tokens INTEGER NOT NULL DEFAULT 0, total_tokens INTEGER NOT NULL DEFAULT 0, updated_at REAL NOT NULL)");
      ignore
        (Sqlite3.exec host
           (Printf.sprintf
              "INSERT INTO checkpoints VALUES ('c1', '%s', '/project', 1, '{}', 1.0)"
              sid));
      ignore
        (Sqlite3.exec host
           (Printf.sprintf
              "INSERT INTO par_code_session_cost(session_id, updated_at) VALUES ('%s', 1.0)"
              sid));
      ignore (Sqlite3.db_close host);
      (match delete sid with
       | Error msg -> Alcotest.failf "delete failed: %s" msg
       | Ok (_, cleanup) ->
         Alcotest.(check (option string)) "host cleanup succeeded" None cleanup);
      let check = Sqlite3.db_open path in
      Alcotest.(check int) "SDK conversation removed" 0
        (scalar_int check
           (Printf.sprintf
              "SELECT count(*) FROM conversations WHERE session_id='%s'" sid));
      Alcotest.(check int) "host checkpoints removed" 0
        (scalar_int check
           (Printf.sprintf
              "SELECT count(*) FROM checkpoints WHERE session_id='%s'" sid));
      Alcotest.(check int) "host costs removed" 0
        (scalar_int check
           (Printf.sprintf
              "SELECT count(*) FROM par_code_session_cost WHERE session_id='%s'"
              sid));
      ignore (Sqlite3.db_close check);
      let tombstone_result =
        match Sqlite_persistence.create ~retention_ttl:0.0 path with
        | Error _ -> false
        | Ok db ->
          let rejected =
            match
              Sqlite_persistence.save_conversation ~scope:"/project" db sid
                conv
            with
            | Error _ -> true
            | Ok () -> false
          in
          Sqlite_persistence.close db;
          rejected
      in
      Alcotest.(check bool) "tombstone rejects later save" true
        tombstone_result;
      let stale_host = Sqlite3.db_open path in
      ignore
        (Sqlite3.exec stale_host
           (Printf.sprintf
              "INSERT INTO par_code_session_cost(session_id, updated_at) VALUES ('%s', 2.0)"
              sid));
      ignore (Sqlite3.db_close stale_host);
      (match delete sid with
       | Error msg -> Alcotest.failf "idempotent cleanup retry failed: %s" msg
       | Ok (_, cleanup) ->
         Alcotest.(check (option string)) "retry cleanup succeeded" None cleanup);
      let check_retry = Sqlite3.db_open path in
      Alcotest.(check int) "retry removed stale host cost" 0
        (scalar_int check_retry
           (Printf.sprintf
              "SELECT count(*) FROM par_code_session_cost WHERE session_id='%s'"
              sid));
      ignore (Sqlite3.db_close check_retry))

let test_session_tombstone () =
  (* The tombstone is persisted in the host database, so this must run in an
     isolated HOME: otherwise a previous suite run leaves the id behind and
     the "fresh" assertion fails. *)
  with_temp_home (fun _home ->
    let sid = "00000000-0000-4000-8000-tombstone01" in
    Alcotest.(check bool) "fresh session is not tombstoned" false
      (is_session_deleted sid);
    mark_session_deleted sid;
    Alcotest.(check bool) "marked session is tombstoned" true
      (is_session_deleted sid);
    let sid2 = "00000000-0000-4000-8000-tombstone02" in
    (match delete_host_data sid2 with
     | Ok () -> ()
     | Error msg -> Alcotest.failf "delete_host_data failed: %s" msg);
    Alcotest.(check bool) "host cleanup marks tombstone" true
      (is_session_deleted sid2))

let test_session_tombstone_persisted () =
  with_temp_home (fun _home ->
    let path = Par_code_config.db_path () in
    (* A tombstone written by another process (for example a
       `par session delete` in a second terminal) must be visible here. *)
    let db = Sqlite3.db_open path in
    ignore
      (Sqlite3.exec db
         "CREATE TABLE IF NOT EXISTS par_code_deleted_sessions (session_id TEXT PRIMARY KEY, deleted_at REAL NOT NULL)");
    let stmt =
      Sqlite3.prepare db
        "INSERT OR REPLACE INTO par_code_deleted_sessions (session_id, deleted_at) VALUES (?, ?)"
    in
    ignore (Sqlite3.bind_text stmt 1 "00000000-0000-4000-8000-otherproc1");
    ignore (Sqlite3.bind_double stmt 2 1.0);
    ignore (Sqlite3.step stmt);
    ignore (Sqlite3.finalize stmt);
    ignore (Sqlite3.db_close db);
    Alcotest.(check bool) "tombstone from another process is seen" true
      (is_session_deleted "00000000-0000-4000-8000-otherproc1");
    Alcotest.(check bool) "unknown session is not tombstoned" false
      (is_session_deleted "00000000-0000-4000-8000-otherproc2");
    (* A deletion in this process is persisted as well. *)
    mark_session_deleted "00000000-0000-4000-8000-here00001";
    let db2 = Sqlite3.db_open path in
    let count =
      scalar_int db2
        "SELECT count(*) FROM par_code_deleted_sessions WHERE session_id='00000000-0000-4000-8000-here00001'"
    in
    ignore (Sqlite3.db_close db2);
    Alcotest.(check int) "tombstone is stored in the host database" 1 count)

let () =
  Alcotest.run "par_session"
    [ "format_age", [
        Alcotest.test_case "seconds"  `Quick test_format_age_seconds;
        Alcotest.test_case "minutes"  `Quick test_format_age_minutes;
        Alcotest.test_case "hours"    `Quick test_format_age_hours;
        Alcotest.test_case "days"     `Quick test_format_age_days;
      ];
      "resolve_id", [
        Alcotest.test_case "full_uuid"       `Quick test_resolve_id_full_uuid;
        Alcotest.test_case "short_full_uuid" `Quick test_resolve_id_short_full_uuid;
        Alcotest.test_case "no_match"        `Quick test_resolve_id_no_match;
      ];
      "truncate_utf8", [
        Alcotest.test_case "cjk_boundary"    `Quick test_truncate_utf8_cjk;
        Alcotest.test_case "exact_boundary"  `Quick test_truncate_utf8_exact_boundary;
      ];
      "turn_count", [
        Alcotest.test_case "fallback_to_user_messages" `Quick test_turn_count_fallback;
        Alcotest.test_case "metadata_roundtrip" `Quick test_turn_count_roundtrip;
      ];
      "migrate_legacy_scopes", [
        Alcotest.test_case "backfill_from_checkpoints" `Quick test_migrate_legacy_scopes;
        Alcotest.test_case "no_checkpoints_leaves_empty" `Quick test_migrate_no_checkpoints;
        Alcotest.test_case "multi_checkpoint_latest_wins" `Quick test_migrate_multi_checkpoint_latest_wins;
      ];
      "list_sessions", [
        Alcotest.test_case "limit parsing" `Quick test_parse_list_limit;
        Alcotest.test_case "replay omitted" `Quick test_replay_omitted;
        Alcotest.test_case "fork_without_events_is_listed" `Quick
          test_list_sessions_includes_fork_without_events;
      ];
      "delete", [
        Alcotest.test_case "atomic SDK and host cleanup" `Quick
          test_delete_atomic_sdk_then_host;
        Alcotest.test_case "tombstone lifecycle" `Quick test_session_tombstone;
        Alcotest.test_case "tombstone persisted" `Quick
          test_session_tombstone_persisted;
      ];
    ]
