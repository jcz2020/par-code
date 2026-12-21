(* test_par_code_checkpoint.ml — Tests for checkpoint DB logic, JSON parsing,
   session brief rendering, and FTS5 sync. *)

let failf fmt = Printf.ksprintf (fun s -> Alcotest.fail s) fmt

(* ── Helpers ─────────────────────────────────────────────────────────── *)

let string_contains s sub =
  let len_s = String.length s in
  let len_sub = String.length sub in
  let rec search i =
    if i + len_sub > len_s then false
    else if String.sub s i len_sub = sub then true
    else search (i + 1)
  in
  len_sub = 0 || search 0

let with_temp_db f =
  let tmpdir = Filename.temp_file "par_test_" "" in
  Sys.remove tmpdir;
  Unix.mkdir tmpdir 0o755;
  let old_home = (try Sys.getenv "HOME" with Not_found -> "") in
  Unix.putenv "HOME" tmpdir;
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "HOME" old_home;
      let rec rm_rf p =
        if Sys.file_exists p then
          if Sys.is_directory p then begin
            Array.iter (fun e -> rm_rf (Filename.concat p e)) (Sys.readdir p);
            Unix.rmdir p
          end else Sys.remove p
      in
      rm_rf tmpdir)
    (fun () ->
      match Par_code_memory.open_db () with
      | Ok db ->
        let raw = Par_code_memory.raw_db db in
        Par_code_checkpoint.create_schema raw;
        let result = f ~tmpdir db in
        Par_code_memory.close db;
        result
      | Error (`Db_error msg) ->
        failf "open_db failed: %s" msg)

let make_entry ?(task="test task") ?(decisions=[]) ?(files_changed=[])
    ?(interfaces=[]) ?(open_threads=[]) ?(turn_number=1) ?(timestamp=1000.0) () =
  Par_code_checkpoint.{ task; decisions; files_changed; interfaces;
                         open_threads; turn_number; timestamp }

let make_conv ~user_text ~assistant_text =
  Par.Types.
    { messages = [
        { role = User;
          content_blocks = [ Text_block { text = user_text; cache_control = None } ];
          tool_calls = None; tool_call_id = None; name = None };
        { role = Assistant;
          content_blocks = [ Text_block { text = assistant_text; cache_control = None } ];
          tool_calls = None; tool_call_id = None; name = None };
      ];
      metadata = [] }

(* ── Schema tests ─────────────────────────────────────────────────────── *)

let schema_idempotent () =
  with_temp_db (fun ~tmpdir:_ db ->
    let raw = Par_code_memory.raw_db db in
    Par_code_checkpoint.create_schema raw;
    (* Second call should not raise *)
    Par_code_checkpoint.create_schema raw)

let schema_creates_table () =
  with_temp_db (fun ~tmpdir:_ db ->
    let raw = Par_code_memory.raw_db db in
    (* Verify the checkpoints table exists *)
    let stmt = Sqlite3.prepare raw
      "SELECT name FROM sqlite_master WHERE type='table' AND name='checkpoints'" in
    let found = match Sqlite3.step stmt with
      | Sqlite3.Rc.ROW -> Sqlite3.column_text stmt 0 = "checkpoints"
      | _ -> false in
    ignore (Sqlite3.finalize stmt);
    Alcotest.(check bool) "checkpoints table exists" true found)

(* ── Storage CRUD ─────────────────────────────────────────────────────── *)

let store_and_load () =
  with_temp_db (fun ~tmpdir:_ db ->
    let entry = make_entry ~task:"implement feature X"
        ~decisions:["use async"; "OCaml 5"] ~turn_number:5 () in
    (match Par_code_checkpoint.store_checkpoint db
             ~session_id:"s1" ~project_id:"p1" entry with
     | Ok () -> ()
     | Error (`Db_error msg) -> failf "store: %s" msg);
    match Par_code_checkpoint.load_checkpoints db ~session_id:"s1" with
    | Ok [loaded] ->
      Alcotest.(check string) "task" "implement feature X" loaded.Par_code_checkpoint.task;
      Alcotest.(check (list string)) "decisions"
        ["use async"; "OCaml 5"] loaded.Par_code_checkpoint.decisions;
      Alcotest.(check int) "turn_number" 5 loaded.Par_code_checkpoint.turn_number
    | Ok [] -> Alcotest.fail "load returned empty"
    | Ok _ -> Alcotest.fail "load returned too many"
    | Error (`Db_error msg) -> failf "load: %s" msg)

let store_multiple () =
  with_temp_db (fun ~tmpdir:_ db ->
    List.iter (fun n ->
      let entry = make_entry ~task:(Printf.sprintf "turn %d" n) ~turn_number:n () in
      match Par_code_checkpoint.store_checkpoint db
              ~session_id:"s1" ~project_id:"p1" entry with
      | Ok () -> ()
      | Error (`Db_error msg) -> failf "store turn %d: %s" n msg)
      [10; 20; 30];
    match Par_code_checkpoint.load_checkpoints db ~session_id:"s1" with
    | Ok entries ->
      Alcotest.(check int) "count" 3 (List.length entries);
      let turns = List.map (fun e -> e.Par_code_checkpoint.turn_number) entries in
      Alcotest.(check (list int)) "order" [10; 20; 30] turns
    | Error (`Db_error msg) -> failf "load: %s" msg)

let most_recent () =
  with_temp_db (fun ~tmpdir:_ db ->
    List.iter (fun n ->
      let entry = make_entry ~task:(Printf.sprintf "turn %d" n) ~turn_number:n () in
      match Par_code_checkpoint.store_checkpoint db
              ~session_id:"s1" ~project_id:"p1" entry with
      | Ok () -> ()
      | Error (`Db_error msg) -> failf "store turn %d: %s" n msg)
      [10; 20; 30];
    match Par_code_checkpoint.most_recent_checkpoint db ~session_id:"s1" with
    | Ok (Some entry) ->
      Alcotest.(check int) "turn_number" 30 entry.Par_code_checkpoint.turn_number;
      Alcotest.(check string) "task" "turn 30" entry.Par_code_checkpoint.task
    | Ok None -> Alcotest.fail "most_recent returned None"
    | Error (`Db_error msg) -> failf "most_recent: %s" msg)

let project_scoping () =
  with_temp_db (fun ~tmpdir:_ db ->
    let e_a = make_entry ~task:"project A work" ~turn_number:1 () in
    let e_b = make_entry ~task:"project B work" ~turn_number:2 () in
    (match Par_code_checkpoint.store_checkpoint db
             ~session_id:"s1" ~project_id:"proj-A" e_a with
     | Ok () -> ()
     | Error (`Db_error msg) -> failf "store A: %s" msg);
    (match Par_code_checkpoint.store_checkpoint db
             ~session_id:"s1" ~project_id:"proj-B" e_b with
     | Ok () -> ()
     | Error (`Db_error msg) -> failf "store B: %s" msg);
    (* load_checkpoints filters by session_id, not project_id.
       Verify both entries are returned for session s1. *)
    match Par_code_checkpoint.load_checkpoints db ~session_id:"s1" with
    | Ok entries ->
      Alcotest.(check int) "session s1 count" 2 (List.length entries);
      let tasks = List.map (fun e -> e.Par_code_checkpoint.task) entries in
      Alcotest.(check bool) "has project A" true (List.mem "project A work" tasks);
      Alcotest.(check bool) "has project B" true (List.mem "project B work" tasks)
    | Error (`Db_error msg) -> failf "load: %s" msg)

let session_isolation () =
  with_temp_db (fun ~tmpdir:_ db ->
    let e1 = make_entry ~task:"session 1 work" ~turn_number:1 () in
    let e2 = make_entry ~task:"session 2 work" ~turn_number:2 () in
    (match Par_code_checkpoint.store_checkpoint db
             ~session_id:"s1" ~project_id:"p1" e1 with
     | Ok () -> ()
     | Error (`Db_error msg) -> failf "store s1: %s" msg);
    (match Par_code_checkpoint.store_checkpoint db
             ~session_id:"s2" ~project_id:"p1" e2 with
     | Ok () -> ()
     | Error (`Db_error msg) -> failf "store s2: %s" msg);
    match Par_code_checkpoint.load_checkpoints db ~session_id:"s1" with
    | Ok [loaded] ->
      Alcotest.(check string) "s1 task" "session 1 work" loaded.Par_code_checkpoint.task
    | Ok _ -> Alcotest.fail "s1 returned wrong count"
    | Error (`Db_error msg) -> failf "load: %s" msg)

(* ── JSON parsing ─────────────────────────────────────────────────────── *)

let parse_valid_json () =
  let json = {|{"task":"fix auth bug","decisions":["use mutex"],"files_changed":["auth.ml"],"interfaces":["val lock : unit -> unit"],"open_threads":["add tests"]}|} in
  match Par_code_checkpoint.parse_checkpoint_response json with
  | Some entry ->
    Alcotest.(check string) "task" "fix auth bug" entry.Par_code_checkpoint.task;
    Alcotest.(check (list string)) "decisions" ["use mutex"] entry.Par_code_checkpoint.decisions;
    Alcotest.(check (list string)) "files_changed" ["auth.ml"] entry.Par_code_checkpoint.files_changed;
    Alcotest.(check (list string)) "interfaces" ["val lock : unit -> unit"] entry.Par_code_checkpoint.interfaces;
    Alcotest.(check (list string)) "open_threads" ["add tests"] entry.Par_code_checkpoint.open_threads
  | None -> Alcotest.fail "parse returned None"

let parse_empty_lists () =
  let json = {|{"task":"","decisions":[],"files_changed":[],"interfaces":[],"open_threads":[]} |} in
  match Par_code_checkpoint.parse_checkpoint_response json with
  | Some entry ->
    Alcotest.(check string) "task" "" entry.Par_code_checkpoint.task;
    Alcotest.(check (list string)) "decisions" [] entry.Par_code_checkpoint.decisions;
    Alcotest.(check (list string)) "files" [] entry.Par_code_checkpoint.files_changed
  | None -> Alcotest.fail "parse returned None"

let parse_think_wrapped () =
  let think_wrapped = "<think>I should create a checkpoint.</think>{\"task\":\"Fix bug\",\"decisions\":[],\"files_touched\":[],\"interfaces\":[],\"open_threads\":[]}" in
  match Par_code_checkpoint.parse_checkpoint_response think_wrapped with
  | Some entry ->
    Alcotest.(check string) "task" "Fix bug" entry.Par_code_checkpoint.task
  | None -> Alcotest.fail "expected Some entry, got None"

let parse_garbage () =
  match Par_code_checkpoint.parse_checkpoint_response "not json at all" with
  | None -> ()  (* expected *)
  | Some _ -> Alcotest.fail "parse returned Some for garbage"

let parse_missing_fields () =
  let json = {|{"task":"hello"}|} in
  match Par_code_checkpoint.parse_checkpoint_response json with
  | Some entry ->
    Alcotest.(check string) "task" "hello" entry.Par_code_checkpoint.task;
    Alcotest.(check (list string)) "decisions" [] entry.Par_code_checkpoint.decisions;
    Alcotest.(check (list string)) "files" [] entry.Par_code_checkpoint.files_changed;
    Alcotest.(check (list string)) "interfaces" [] entry.Par_code_checkpoint.interfaces;
    Alcotest.(check (list string)) "open_threads" [] entry.Par_code_checkpoint.open_threads
  | None -> Alcotest.fail "parse returned None"

(* ── Session brief rendering ──────────────────────────────────────────── *)

let brief_empty () =
  with_temp_db (fun ~tmpdir:_ db ->
    let brief = Par_code_checkpoint.render_session_brief db ~session_id:"empty" in
    Alcotest.(check string) "empty brief" "" brief)

let brief_with_data () =
  with_temp_db (fun ~tmpdir:_ db ->
    let entry = make_entry ~task:"refactor parser module"
        ~decisions:["split into phases"] ~turn_number:5 () in
    (match Par_code_checkpoint.store_checkpoint db
             ~session_id:"s1" ~project_id:"p1" entry with
     | Ok () -> ()
     | Error (`Db_error msg) -> failf "store: %s" msg);
    let brief = Par_code_checkpoint.render_session_brief db ~session_id:"s1" in
    Alcotest.(check bool) "contains task" true
      (string_contains brief "refactor parser module"))

(* ── Serialization ────────────────────────────────────────────────────── *)

let serialize_basic () =
  let conv = make_conv ~user_text:"fix the login bug"
      ~assistant_text:"I'll check auth.ml for issues" in
  let result = Par_code_checkpoint.serialize_for_checkpoint conv ~turn_number:3 in
  Alcotest.(check bool) "non-empty" true (result <> "");
  Alcotest.(check bool) "contains turn number" true
    (string_contains result "turn 3")

let serialize_too_few_messages () =
  let conv = Par.Types.
    { messages = [
        { role = User;
          content_blocks = [ Text_block { text = "hello"; cache_control = None } ];
          tool_calls = None; tool_call_id = None; name = None };
      ];
      metadata = [] } in
  let result = Par_code_checkpoint.serialize_for_checkpoint conv ~turn_number:1 in
  Alcotest.(check string) "single message returns empty" "" result

let serialize_truncation_keeps_last () =
  (* v0.4.1 Pillar B: when transcript > 8000 chars, the LAST 8000 must be kept
     (not the first 8000 as in v0.4.0). Long sessions need the latest content
     for the checkpoint-writer LLM to capture current state.

     Test layout (buffer ~10100+ chars):
       msg1: 5000 chars with EARLY_MARKER near the start  → position ~50
       msg2: 5000 chars filler                            → position 5000-10000
       msg3: small text with LATE_MARKER at the start     → position ~10050
     Last 8000 = chars 2100..10100. EARLY at 50 → DROPPED. LATE at 10050 → KEPT. *)
  let early_marker = "EARLY_MARKER_MUST_DROP" in
  let late_marker = "LATE_MARKER_MUST_KEEP" in
  let msg1 = early_marker ^ String.make 5000 'A' in
  let msg2 = String.make 5000 'B' in
  let msg3 = late_marker ^ String.make 100 'C' in
  let conv = Par.Types.
    { messages = [
        { role = User;
          content_blocks = [ Text_block { text = msg1; cache_control = None } ];
          tool_calls = None; tool_call_id = None; name = None };
        { role = Assistant;
          content_blocks = [ Text_block { text = msg2; cache_control = None } ];
          tool_calls = None; tool_call_id = None; name = None };
        { role = User;
          content_blocks = [ Text_block { text = msg3; cache_control = None } ];
          tool_calls = None; tool_call_id = None; name = None };
      ];
      metadata = [] } in
  let result = Par_code_checkpoint.serialize_for_checkpoint conv ~turn_number:5 in
  Alcotest.(check bool) "non-empty" true (result <> "");
  Alcotest.(check bool) "keeps the LATE marker (last 8000 chars)"
    true (string_contains result late_marker);
  Alcotest.(check bool) "drops the EARLY marker (truncated away)"
    false (string_contains result early_marker)

(* ── Format checkpoints tests (v0.4.1 Pillar C) ─────────────────────── *)

let format_empty_list () =
  let result = Par_code_checkpoint.format_checkpoints [] in
  Alcotest.(check string) "empty list renders placeholder" "" result

let format_single_minimal () =
  let entry = make_entry ~task:"do thing" ~turn_number:5 () in
  let result = Par_code_checkpoint.format_checkpoints [entry] in
  Alcotest.(check bool) "non-empty" true (result <> "");
  Alcotest.(check bool) "includes index [1]" true (string_contains result "[1]");
  Alcotest.(check bool) "includes turn number" true (string_contains result "Turn 5");
  Alcotest.(check bool) "includes task" true (string_contains result "do thing")

let format_multi_field_entry () =
  (* v0.4.1 Pillar C: /checkpoints should show decisions, files, and open
     threads per entry — not just the one-line task. Empty sections omitted. *)
  let entry = make_entry
    ~task:"refactor auth middleware"
    ~decisions:["use JWT not session cookies"; "token lifetime 1h"]
    ~files_changed:["lib/auth.ml"; "lib/middleware.ml"; "test/test_auth.ml"]
    ~open_threads:["refresh-token rotation not yet implemented"]
    ~turn_number:20
    () in
  let result = Par_code_checkpoint.format_checkpoints [entry] in
  Alcotest.(check bool) "non-empty" true (result <> "");
  Alcotest.(check bool) "includes task line" true
    (string_contains result "refactor auth middleware");
  Alcotest.(check bool) "includes decisions section" true
    (string_contains result "decisions:");
  Alcotest.(check bool) "includes first decision text" true
    (string_contains result "use JWT not session cookies");
  Alcotest.(check bool) "includes files section" true
    (string_contains result "files:");
  Alcotest.(check bool) "includes first file path" true
    (string_contains result "lib/auth.ml");
  Alcotest.(check bool) "includes open threads section" true
    (string_contains result "open:");
  Alcotest.(check bool) "includes the actual open thread text" true
    (string_contains result "refresh-token rotation")

let format_omits_empty_sections () =
  let entry = make_entry
    ~task:"trivial task"
    ~decisions:[] ~files_changed:[] ~open_threads:[]
    ~turn_number:3 () in
  let result = Par_code_checkpoint.format_checkpoints [entry] in
  Alcotest.(check bool) "no decisions section when empty" false
    (string_contains result "decisions:");
  Alcotest.(check bool) "no files section when empty" false
    (string_contains result "files:");
  Alcotest.(check bool) "no open section when empty" false
    (string_contains result "open:")


let make_large_conv n =
  let mk_msg role text =
    Par.Types.{
      role; content_blocks = [Text_block { text; cache_control = None }];
      tool_calls = None; tool_call_id = None; name = None
    }
  in
  let msgs = List.init n (fun i ->
    if i mod 2 = 0 then mk_msg Par.Types.User (String.make 1000 'a')
    else mk_msg Par.Types.Assistant (String.make 1000 'b')
  ) in
  Par.Types.{ messages = msgs; metadata = [] }

let token_estimate_basic () =
  let conv = make_conv
    ~user_text:(String.make 4000 'x')
    ~assistant_text:(String.make 4000 'y')
  in
  let est = Par_code_context.token_estimate conv in
  Alcotest.(check bool) "8000 chars ≈ 2000 tokens (±10%)"
    true (est >= 1800 && est <= 2200)

let token_estimate_empty () =
  let conv = Par.Types.{ messages = []; metadata = [] } in
  let est = Par_code_context.token_estimate conv in
  Alcotest.(check int) "empty = 0 tokens" 0 est

let token_estimate_cjk_conservative () =
  let chinese = String.concat "" (List.init 100 (fun _ -> "\xe4\xb8\xad")) in
  let conv = make_conv ~user_text:chinese ~assistant_text:"ok" in
  let est = Par_code_context.token_estimate conv in
  (* 100 CJK chars are ~300 UTF-8 bytes; the old bytes/4 heuristic said 76.
     A conservative estimator must not treat them as 0.75 tokens each. *)
  Alcotest.(check bool) "CJK text is conservatively estimated" true
    (est >= 150 && est <= 350)

let compact_under_budget () =
  let conv = make_conv ~user_text:"hello" ~assistant_text:"hi" in
  let result = Par_code_context.compact conv ~budget_tokens:10000 ~summary:"S" () in
  Alcotest.(check int) "unchanged when under budget" 2 (List.length result.Par.Types.messages)

let compact_over_budget () =
  let conv = make_large_conv 20 in
  let est_before = Par_code_context.token_estimate conv in
  let result = Par_code_context.compact conv ~budget_tokens:100 ~summary:"COMPACTED" () in
  let msg_count = List.length result.Par.Types.messages in
  let est_after = Par_code_context.token_estimate result in
  Alcotest.(check bool) "messages reduced (≤10)" true (msg_count <= 10);
  Alcotest.(check bool) "tokens reduced" true (est_after < est_before);
  let first = List.hd result.Par.Types.messages in
  Alcotest.(check string) "first message preserved"
    (String.make 1000 'a')
    (match first.Par.Types.content_blocks with
     | Par.Types.Text_block { text; _ } :: _ -> text
     | _ -> "");
  let second = List.nth result.Par.Types.messages 1 in
  Alcotest.(check bool) "summary message present"
    true
    (match second.Par.Types.role, second.Par.Types.content_blocks with
     | Par.Types.System, [Par.Types.Text_block { text; _ }] ->
       string_contains text "COMPACTED"
     | _ -> false)

let compact_too_few () =
  let conv = make_large_conv 5 in
  let result = Par_code_context.compact conv ~budget_tokens:1 ~summary:"S" () in
  Alcotest.(check int) "too few messages → unchanged" 5
    (List.length result.Par.Types.messages)

(* ── Test runner ──────────────────────────────────────────────────────── *)

(* v0.18.11: the session picker's one-line summary. *)
let compact_with_overhead_triggers () =
  let conv = make_large_conv 12 in
  let base = Par_code_context.token_estimate conv in
  let unchanged =
    Par_code_context.compact conv ~budget_tokens:base ~summary:"S" ()
  in
  Alcotest.(check int) "no compaction at exact budget without overhead"
    12 (List.length unchanged.Par.Types.messages);
  let compacted =
    Par_code_context.compact conv ~budget_tokens:base ~overhead_tokens:500
      ~summary:"S" ()
  in
  Alcotest.(check bool) "overhead tips the session over budget" true
    (List.length compacted.Par.Types.messages < 12)

let token_estimate_includes_overhead () =
  let conv = make_conv ~user_text:"hello" ~assistant_text:"hi" in
  let base = Par_code_context.token_estimate conv in
  Alcotest.(check int) "overhead added verbatim" (base + 1234)
    (Par_code_context.token_estimate ~overhead_tokens:1234 conv)

let sample_tool : Par.Types.tool_descriptor =
  { name = "sample";
    description = String.make 400 'd';
    input_schema = `Assoc [ ("type", `String "object") ];
    output_schema = None;
    permission = Par.Types.Allow;
    timeout = None;
    concurrency_limit = None;
    on_update = None;
    cache_control = None }

let request_overhead_counts_prompt_and_tools () =
  let base =
    Par_code_context.request_overhead_tokens ~system_prompt:"short" ~tools:[]
  in
  let with_prompt =
    Par_code_context.request_overhead_tokens
      ~system_prompt:(String.make 4000 's') ~tools:[]
  in
  let with_tool =
    Par_code_context.request_overhead_tokens ~system_prompt:"short"
      ~tools:[ sample_tool ]
  in
  Alcotest.(check bool) "4000 ASCII chars add ~1000 tokens" true
    (with_prompt - base >= 900);
  Alcotest.(check bool) "tool description/schema add tokens" true
    (with_tool - base >= 100)

let render_entry_brief_full () =
  let entry =
    make_entry ~task:"ship strong memory"
      ~decisions:[ "use hybrid search"; "keep FTS fallback" ]
      ~files_changed:[ "lib/par_code_memory.ml" ]
      ~interfaces:[ "embedding_fn" ]
      ~open_threads:[ "add /memory" ]
      ~turn_number:7 ()
  in
  let text = Par_code_checkpoint.render_entry_brief entry in
  List.iter
    (fun needle ->
       Alcotest.(check bool) ("contains " ^ needle) true
         (string_contains text needle))
    [ "Checkpoint (turn 7)"; "ship strong memory"; "use hybrid search";
      "keep FTS fallback"; "lib/par_code_memory.ml"; "embedding_fn";
      "add /memory" ];
  Alcotest.(check string) "empty entry renders empty" ""
    (Par_code_checkpoint.render_entry_brief (make_entry ~task:"" ()))

let compaction_summary_prefers_checkpoint () =
  let conv = make_conv ~user_text:"original" ~assistant_text:"ok" in
  let entry =
    make_entry ~task:"ship memory" ~decisions:[ "DECISION_SENTINEL" ]
      ~files_changed:[ "file_sentinel.ml" ]
      ~interfaces:[ "interface_sentinel" ]
      ~open_threads:[ "thread_sentinel" ] ~turn_number:3 ()
  in
  let summary =
    Par_code_repl_io.compaction_summary ~checkpoint:(Some entry) conv
  in
  List.iter
    (fun needle ->
       Alcotest.(check bool) ("summary contains " ^ needle) true
         (string_contains summary needle))
    [ "DECISION_SENTINEL"; "file_sentinel.ml"; "interface_sentinel";
      "thread_sentinel" ]

let compaction_summary_falls_back_to_requests () =
  let mk role text =
    Par.Types.
      { role;
        content_blocks = [ Text_block { text; cache_control = None } ];
        tool_calls = None; tool_call_id = None; name = None }
  in
  let conv : Par.Types.conversation =
    { messages =
        [ mk User "ORIGINAL_REQUEST_SENTINEL";
          mk Assistant (String.make 5000 'x');
          mk User "LATEST_REQUEST_SENTINEL" ];
      metadata = [] }
  in
  let summary =
    Par_code_repl_io.compaction_summary ~checkpoint:None conv
  in
  Alcotest.(check bool) "original request kept" true
    (string_contains summary "ORIGINAL_REQUEST_SENTINEL");
  Alcotest.(check bool) "latest request kept" true
    (string_contains summary "LATEST_REQUEST_SENTINEL");
  Alcotest.(check bool) "not just a placeholder" true
    (string_contains summary "no checkpoint yet")

let summary_prefers_task () =
  Alcotest.(check string) "task trimmed" "do X"
    (Par_code_checkpoint.summarize (make_entry ~task:"  do X  " ()))

let summary_falls_back () =
  Alcotest.(check string) "open thread" "finish Y"
    (Par_code_checkpoint.summarize
       (make_entry ~task:" " ~open_threads:[ ""; "  finish Y " ] ()));
  Alcotest.(check string) "decision" "use sqlite"
    (Par_code_checkpoint.summarize
       (make_entry ~task:"" ~decisions:[ "use sqlite" ] ()));
  Alcotest.(check string) "file" "lib/dune"
    (Par_code_checkpoint.summarize
       (make_entry ~task:"" ~files_changed:[ "lib/dune" ] ()));
  Alcotest.(check string) "all empty" ""
    (Par_code_checkpoint.summarize (make_entry ~task:"" ()))

let scalar_int_cp db sql =
  let stmt = Sqlite3.prepare db sql in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
    (fun () ->
       match Sqlite3.step stmt with
       | Sqlite3.Rc.ROW -> Sqlite3.column_int stmt 0
       | _ -> -1)

let deleted_session_skips_checkpoint_and_extraction () =
  with_temp_db (fun ~tmpdir:_ db ->
      let raw = Par_code_memory.raw_db db in
      let conv = make_conv ~user_text:"hello" ~assistant_text:"hi" in
      let gone sid = sid = "deleted-session" in
      (* Both functions bail out before touching the runtime; a tombstoned
         session must produce no checkpoint and no extracted memory. *)
      (match
         Par_code_checkpoint.run_checkpoint_result
           ~extract:true ~is_deleted:gone ~rt:(Obj.magic ()) db
           ~session_id:"deleted-session" ~project_id:"p" conv ~turn_number:1
       with
       | Ok `Skipped -> ()
       | Ok (`Stored _) -> Alcotest.fail "deleted session stored a checkpoint"
       | Error msg -> Alcotest.failf "unexpected error: %s" msg);
      Par_code_extractor.run_extraction ~session_id:"deleted-session"
        ~is_deleted:gone (Obj.magic ()) db ~project_id:"p" conv;
      Alcotest.(check int) "no checkpoint rows written" 0
        (scalar_int_cp raw
           "SELECT count(*) FROM checkpoints WHERE session_id='deleted-session'");
      Alcotest.(check int) "no memory rows extracted" 0
        (scalar_int_cp raw "SELECT count(*) FROM memory_entries"))

let () =
  Alcotest.run "par_checkpoint"
    [ "schema", [
        Alcotest.test_case "idempotent"      `Quick schema_idempotent;
        Alcotest.test_case "creates_table"   `Quick schema_creates_table;
      ];
      "crud", [
        Alcotest.test_case "store_and_load"  `Quick store_and_load;
        Alcotest.test_case "store_multiple"  `Quick store_multiple;
        Alcotest.test_case "most_recent"     `Quick most_recent;
        Alcotest.test_case "project_scoping" `Quick project_scoping;
        Alcotest.test_case "session_isolation" `Quick session_isolation;
      ];
      "json", [
        Alcotest.test_case "valid_json"      `Quick parse_valid_json;
        Alcotest.test_case "empty_lists"     `Quick parse_empty_lists;
        Alcotest.test_case "think_wrapped"   `Quick parse_think_wrapped;
        Alcotest.test_case "garbage"         `Quick parse_garbage;
        Alcotest.test_case "missing_fields"  `Quick parse_missing_fields;
      ];
      "brief", [
        Alcotest.test_case "empty"           `Quick brief_empty;
        Alcotest.test_case "with_data"       `Quick brief_with_data;
      ];
      "summary", [
        Alcotest.test_case "prefers_task"    `Quick summary_prefers_task;
        Alcotest.test_case "falls_back"      `Quick summary_falls_back;
      ];
      "serialize", [
        Alcotest.test_case "basic"           `Quick serialize_basic;
        Alcotest.test_case "too_few_messages" `Quick serialize_too_few_messages;
        Alcotest.test_case "truncation_keeps_last" `Quick serialize_truncation_keeps_last;
      ];
      "format", [
        Alcotest.test_case "empty_list"        `Quick format_empty_list;
        Alcotest.test_case "single_minimal"    `Quick format_single_minimal;
        Alcotest.test_case "multi_field_entry" `Quick format_multi_field_entry;
        Alcotest.test_case "omits_empty_sections" `Quick format_omits_empty_sections;
      ];
      "context", [
        Alcotest.test_case "token_estimate_basic" `Quick token_estimate_basic;
        Alcotest.test_case "token_estimate_empty" `Quick token_estimate_empty;
        Alcotest.test_case "token_estimate_cjk_conservative" `Quick
          token_estimate_cjk_conservative;
        Alcotest.test_case "compact_under_budget" `Quick compact_under_budget;
        Alcotest.test_case "compact_over_budget" `Quick compact_over_budget;
        Alcotest.test_case "compact_too_few" `Quick compact_too_few;
        Alcotest.test_case "compact_with_overhead_triggers" `Quick
          compact_with_overhead_triggers;
        Alcotest.test_case "token_estimate_includes_overhead" `Quick
          token_estimate_includes_overhead;
        Alcotest.test_case "request_overhead_counts_prompt_and_tools" `Quick
          request_overhead_counts_prompt_and_tools;
      ];
      "compaction_summary", [
        Alcotest.test_case "render_entry_brief_full" `Quick
          render_entry_brief_full;
        Alcotest.test_case "prefers_checkpoint" `Quick
          compaction_summary_prefers_checkpoint;
        Alcotest.test_case "falls_back_to_requests" `Quick
          compaction_summary_falls_back_to_requests;
      ];
      "deleted_guards", [
        Alcotest.test_case "skip checkpoint and extraction" `Quick
          deleted_session_skips_checkpoint_and_extraction;
      ];
    ]
