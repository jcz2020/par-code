open Par_code_session
open Par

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
  Alcotest.(check (result string string)) "no match"
    (Error "No session matches prefix 'zzzzzznosession'")
    (resolve_id "zzzzzznosession")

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
    ]
