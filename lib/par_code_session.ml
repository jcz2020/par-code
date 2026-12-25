open Par

type session_info = {
  id : string;
  event_count : int;
  first_event_at : float;
  last_event_at : float;
  title : string;
}

let turn_count_key = "par_code_turn_count"

let turn_count_of_conversation (conv : Types.conversation) : int =
  match List.assoc_opt turn_count_key conv.metadata with
  | Some (`Int n) when n >= 0 -> n
  | _ ->
    List.fold_left
      (fun n (m : Types.message) ->
         if m.role = Types.User then n + 1 else n)
      0 conv.messages

(* A checkpoint already includes the interrupted user message, but any
   stored counter records turns completed before the interruption. *)
let recovered_turn_count (conv : Types.conversation) =
  match List.assoc_opt turn_count_key conv.metadata with
  | Some (`Int n) when n >= 0 -> n + 1
  | _ -> turn_count_of_conversation conv

let with_turn_count (conv : Types.conversation) (turn_count : int) :
    Types.conversation =
  let metadata =
    (turn_count_key, `Int (max 0 turn_count))
    :: List.remove_assoc turn_count_key conv.metadata
  in
  { conv with metadata }

let format_age ts =
  let now = Unix.gettimeofday () in
  let delta = now -. ts in
  if delta < 60.0 then Printf.sprintf "%ds ago" (int_of_float delta)
  else if delta < 3600.0 then Printf.sprintf "%dm ago" (int_of_float (delta /. 60.0))
  else if delta < 86400.0 then Printf.sprintf "%dh ago" (int_of_float (delta /. 3600.0))
  else Printf.sprintf "%dd ago" (int_of_float (delta /. 86400.0))

let persistence_path () =
  match Par_code_config.load () with
  | None -> Par_code_config.db_path ()
  | Some cfg ->
    (match Par_code_config.to_persistence_config cfg with
     | `Sqlite path -> path)

let with_persistence f =
  let path = persistence_path () in
  let retention = 30.0 *. 24.0 *. 60.0 *. 60.0 in
  match Sqlite_persistence.create ~retention_ttl:retention path with
  | Error e ->
    Error (Printf.sprintf "DB error: %s"
      (Par_code_setup.error_to_string e))
  | Ok db ->
    Fun.protect ~finally:(fun () -> Sqlite_persistence.close db) (fun () -> f db)

(* Migrate legacy NULL-scope conversations by backfilling from checkpoints.project_id.
   Idempotent: no-op if no NULL-scope rows exist. *)
let migrate_legacy_scopes db =
  let count_stmt = Sqlite3.prepare db
    "SELECT COUNT(*) FROM conversations WHERE scope = '' OR scope IS NULL" in
  let _ = Sqlite3.step count_stmt in
  let count = Sqlite3.column_int count_stmt 0 in
  ignore (Sqlite3.finalize count_stmt);
  if count = 0 then ()
  else begin
    let stmt = Sqlite3.prepare db
      "UPDATE conversations SET scope = \
       (SELECT project_id FROM checkpoints \
        WHERE checkpoints.session_id = conversations.session_id \
        ORDER BY created_at DESC LIMIT 1) \
       WHERE (scope = '' OR scope IS NULL) \
       AND EXISTS (SELECT 1 FROM checkpoints \
                   WHERE checkpoints.session_id = conversations.session_id)" in
    ignore (Sqlite3.step stmt);
    let migrated = Sqlite3.changes db in
    ignore (Sqlite3.finalize stmt);
    (* Only report an actual migration. Repeating "0 of N" on every
       session-list/fork/show call is pure noise — those rows have no
       checkpoint to backfill from and will never migrate. *)
    if migrated > 0 then
      Printf.eprintf "[migration] %d of %d legacy conversations backfilled with project scope\n"
        migrated count
  end

(* Listing starts from [conversations], not [events]: a fork copies the
   conversation row and writes no events, so an inner join hid it from
   `par session list` until the fork's first turn (#56). A session with no
   events uses its [updated_at] as both timestamps. *)
let list_sessions_from_db (raw_db : Sqlite3.db) ~(scope : string) ~(limit : int) :
    session_info list =
  migrate_legacy_scopes raw_db;
  let stmt =
    Sqlite3.prepare raw_db
      "SELECT c.session_id, COUNT(e.session_id) AS cnt, \
       COALESCE(MIN(e.timestamp), c.updated_at), \
       COALESCE(MAX(e.timestamp), c.updated_at) \
       FROM conversations c \
       LEFT JOIN events e ON e.session_id = c.session_id \
       WHERE c.scope = ? \
       GROUP BY c.session_id \
       ORDER BY 4 DESC \
       LIMIT ?"
  in
  ignore (Sqlite3.bind_text stmt 1 scope);
  ignore (Sqlite3.bind_int stmt 2 limit);
  let results = ref [] in
  let rec fetch () =
    match Sqlite3.step stmt with
    | Sqlite3.Rc.ROW ->
      let sid = Sqlite3.column_text stmt 0 in
      let cnt = Sqlite3.column_int stmt 1 in
      let first_at = Sqlite3.column_double stmt 2 in
      let last_at = Sqlite3.column_double stmt 3 in
      results := { id = sid; event_count = cnt;
                   first_event_at = first_at; last_event_at = last_at;
                   title = "(unavailable)" } :: !results;
      fetch ()
    | Sqlite3.Rc.DONE -> ()
    | _ -> ()
  in
  fetch ();
  ignore (Sqlite3.finalize stmt);
  List.rev !results

let parse_list_limit (arg : string) : int =
  match int_of_string_opt (String.trim arg) with
  | Some n when n > 0 -> min 200 n
  | _ -> 20

let replay_omitted (messages : Types.message list) : int =
  List.fold_left
    (fun n (m : Types.message) ->
       let has_non_text =
         List.exists
           (function Types.Text_block _ | Types.Image_block _ -> false | _ -> true)
           m.content_blocks
       in
       let has_calls =
         match m.tool_calls with Some (_ :: _) -> true | _ -> false
       in
       if m.role = Types.System || m.role = Types.Tool || has_non_text
          || has_calls
       then n + 1
       else n)
    0 messages

let load (session_id : string) : (Types.conversation option, string) result =
  with_persistence (fun db ->
    match Sqlite_persistence.load_conversation db session_id with
    | Ok conv -> Ok conv
    | Error e ->
      Error (Printf.sprintf "load_conversation failed: %s"
        (Par_code_setup.error_to_string e)))

let load_most_recent_scoped () : ((string * Types.conversation) option, string) result =
  with_persistence (fun db ->
    let scope = Par_code_memory.resolve_project_id () in
    match Sqlite_persistence.load_most_recent_conversation ~scope db with
    | Ok result -> Ok result
    | Error e ->
      Error (Printf.sprintf "load_most_recent_conversation failed: %s"
        (Par_code_setup.error_to_string e)))

let conversation_ids_matching_prefix ~prefix : (string list, string) result =
  with_persistence (fun db ->
    let scope = Par_code_memory.resolve_project_id () in
    let raw_db = Sqlite_persistence.raw_sqlite3_db db in
    migrate_legacy_scopes raw_db;
    let stmt =
      Sqlite3.prepare raw_db
        "SELECT session_id FROM conversations WHERE scope = ? AND session_id LIKE ? \
         ORDER BY updated_at DESC LIMIT 2"
    in
    ignore (Sqlite3.bind_text stmt 1 scope);
    ignore (Sqlite3.bind_text stmt 2 (prefix ^ "%"));
    let results = ref [] in
    let rec fetch () =
      match Sqlite3.step stmt with
      | Sqlite3.Rc.ROW -> results := Sqlite3.column_text stmt 0 :: !results; fetch ()
      | Sqlite3.Rc.DONE -> ()
      | _ -> ()
    in
    fetch ();
    ignore (Sqlite3.finalize stmt);
    Ok (List.rev !results))

(* A checkpoint may predate the first conversation save. For legacy rows
   without roots, require a matching saved project instead of guessing. *)
let scoped_orphans ~workspace ~scope infos =
  if infos = [] then Ok [] else
  with_persistence (fun db ->
    let raw = Sqlite_persistence.raw_sqlite3_db db in
    let stmt = Sqlite3.prepare raw
      "SELECT scope FROM conversations WHERE session_id = ?" in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt)) (fun () ->
      let matches (info : Types.orphaned_invoke_info) =
        match Sqlite_persistence.load_invoke_checkpoint db info.invoke_id with
        | Ok (Some cp) when cp.session_id = info.session_id ->
          Sqlite3.Rc.check (Sqlite3.reset stmt);
          Sqlite3.Rc.check (Sqlite3.bind_text stmt 1 info.session_id);
          let roots_match =
            match cp.workspace_roots with
            | Some roots -> roots = workspace.Par.Workspace.roots
            | None -> true
          in
          roots_match &&
          (match Sqlite3.step stmt with
           | Sqlite3.Rc.ROW -> Sqlite3.column stmt 0 = Sqlite3.Data.TEXT scope
           | Sqlite3.Rc.DONE -> Option.is_some cp.workspace_roots
           | _ -> false)
        | _ -> false
      in
      Ok (List.filter matches infos)))

let resolve_scoped_id (prefix : string) : (string, string) result =
  match conversation_ids_matching_prefix ~prefix with
  | Error e -> Error e
  | Ok [] -> Error (Printf.sprintf "No session matches prefix '%s'" prefix)
  | Ok [ s ] -> Ok s
  | Ok matches ->
    Error
      (Printf.sprintf "Prefix '%s' matches %d sessions — be more specific" prefix
         (List.length matches))

let resolve_id prefix =
  if String.length prefix >= 36 then Ok prefix else resolve_scoped_id prefix

let rec first_user_text messages =
  match messages with
  | [] -> "(no user message)"
  | m :: rest ->
    if m.Types.role = Types.User then
      let buf = Buffer.create 64 in
      List.iter (function
        | Types.Text_block { text; _ } -> Buffer.add_string buf text
        | _ -> ()) m.Types.content_blocks;
      let raw = Buffer.contents buf in
      let trimmed = String.trim raw in
      if trimmed = "" then "(empty)" else trimmed
    else first_user_text rest

let truncate_utf8 (s : string) (max_bytes : int) : string =
  let len = String.length s in
  if len <= max_bytes then s
  else begin
    let k = ref max_bytes in
    while !k > 0 && Char.code s.[!k] land 0xC0 = 0x80 do
      decr k
    done;
    let prefix_len =
      if !k = 0 then 0
      else if Char.code s.[!k] >= 0xC0 then !k
      else max_bytes
    in
    String.sub s 0 prefix_len
  end

let checkpoint_title session_id =
  with_persistence (fun db ->
    let raw = Sqlite_persistence.raw_sqlite3_db db in
    try
      let stmt =
        Sqlite3.prepare raw
          "SELECT checkpoint_json FROM checkpoints WHERE session_id = ? \
           ORDER BY created_at DESC LIMIT 1"
      in
      ignore (Sqlite3.bind_text stmt 1 session_id);
      let result =
        match Sqlite3.step stmt with
        | Sqlite3.Rc.ROW ->
          (match
             Par_code_checkpoint.parse_checkpoint_response
               (Sqlite3.column_text stmt 0)
           with
           | Some entry -> Par_code_checkpoint.summarize entry
           | None -> "")
        | _ -> ""
      in
      ignore (Sqlite3.finalize stmt);
      Ok result
    with _ -> Ok "")

let flatten_title s =
  let b = Buffer.create (String.length s) in
  let last_space = ref false in
  String.iter
    (fun c ->
       let space = c = '\n' || c = '\r' || c = '\t' || c = ' ' in
       if space then begin
         if not !last_space then Buffer.add_char b ' ';
         last_space := true
       end else begin
         Buffer.add_char b c;
         last_space := false
       end)
    s;
  String.trim (Buffer.contents b)

let title_for_conversation (session_id : string)
    (conv : Types.conversation) : string =
  let result = flatten_title (first_user_text conv.Types.messages) in
  let result =
    if result = "(no user message)" || result = "(empty)" || result = "" then
      match checkpoint_title session_id with
      | Ok title when String.trim title <> "" -> flatten_title title
      | _ -> result
    else result
  in
  let max_len = 50 in
  let cut = truncate_utf8 result max_len in
  if String.length cut < String.length result then cut ^ "..."
  else result

let resolve_title (session_id : string) : string =
  match load session_id with
  | Ok (Some conv) -> title_for_conversation session_id conv
  | _ -> "(unavailable)"

let list_sessions ~limit : (session_info list, string) result =
  let limit = max 1 (min 200 limit) in
  (* v0.5.5 P0 #2: PAR SDK's [Sqlite_persistence.load_sessions] filters by
     [events.scope], but events don't carry scope in our pipeline (only
     conversations do, via [Runtime.save_conversation ~scope ...]). JOIN
     events with conversations to filter on the column that IS populated.
     When PAR SDK plumbs scope through the event bus, this can revert to
     the simpler [Sqlite_persistence.load_sessions]. *)
  match
    with_persistence (fun db ->
        let scope = Par_code_memory.resolve_project_id () in
        let raw_db = Sqlite_persistence.raw_sqlite3_db db in
        Ok (list_sessions_from_db raw_db ~scope ~limit))
  with
  | Error _ as e -> e
  | Ok sessions ->
    Ok
      (List.map
         (fun (s : session_info) -> { s with title = resolve_title s.id })
         sessions)

let role_label = function
  | Types.System -> "System"
  | Types.User -> "User"
  | Types.Assistant -> "Assistant"
  | Types.Tool -> "Tool"

let clip ~full max_bytes text =
  if full then text
  else
    let text = String.trim text in
    let cut = truncate_utf8 text max_bytes in
    if String.length cut < String.length text then cut ^ "..." else cut

let render_content ~full blocks =
  List.filter_map
    (function
      | Types.Text_block { text; _ } ->
        let text = clip ~full 2000 text in
        Some text
      | Types.Image_block { media_type; _ } ->
        Some (Printf.sprintf "[image %s]" media_type)
      | Types.Tool_use_block { name; arguments; _ } ->
        Some
          (Printf.sprintf "[tool call] %s %s" name
             (clip ~full 400 (Yojson.Safe.to_string arguments)))
      | Types.Tool_result_block { content; _ } ->
        Some (Printf.sprintf "[tool result] %s" (clip ~full 600 content))
      | Types.Reasoning_block _ | Types.Redacted_reasoning_block _ -> None)
    blocks

let render_transcript ~session_id ~full (conv : Types.conversation) : string =
  let title = title_for_conversation session_id conv in
  let b = Buffer.create 2048 in
  Buffer.add_string b (Printf.sprintf "Session %s\n" session_id);
  Buffer.add_string b (Printf.sprintf "Title: %s\n\n" title);
  List.iter
    (fun (m : Types.message) ->
       if full || m.role <> Types.System then begin
         let blocks = render_content ~full m.content_blocks in
         if blocks <> [] then begin
           Buffer.add_string b
             (Printf.sprintf "[%s]\n" (role_label m.role));
           List.iter
             (fun text ->
                Buffer.add_string b text;
                if text = "" || text.[String.length text - 1] <> '\n' then
                  Buffer.add_char b '\n')
             blocks;
           Buffer.add_char b '\n'
         end
       end)
    conv.messages;
  Buffer.contents b |> String.trim |> fun s -> s ^ "\n"

let export_markdown ~session_id ~full (conv : Types.conversation) : string =
  let title = title_for_conversation session_id conv in
  let b = Buffer.create 2048 in
  Buffer.add_string b (Printf.sprintf "# Session %s\n\n" session_id);
  Buffer.add_string b (Printf.sprintf "**Title:** %s\n\n" title);
  List.iter
    (fun (m : Types.message) ->
       if full || m.role <> Types.System then begin
         let blocks = render_content ~full m.content_blocks in
         if blocks <> [] then begin
           Buffer.add_string b (Printf.sprintf "## %s\n\n" (role_label m.role));
           List.iter
             (fun text ->
                Buffer.add_string b text;
                if text = "" || text.[String.length text - 1] <> '\n' then
                  Buffer.add_char b '\n')
             blocks;
           Buffer.add_char b '\n'
         end
       end)
    conv.messages;
  Buffer.contents b

let generate_uuid () =
  let seed = int_of_float (Unix.gettimeofday () *. 1000.0) in
  let state = Random.State.make [| seed; seed lxor 0xdeadbeef; seed lxor 0xfeedface |] in
  let gen = Uuidm.v4_gen state in
  Uuidm.to_string (gen ())

let fork (source_id : string) : (string, string) result =
  match load source_id with
  | Error e -> Error e
  | Ok None -> Error (Printf.sprintf "Session not found: %s" source_id)
  | Ok (Some conv) ->
    let new_id = generate_uuid () in
    let scope = Par_code_memory.resolve_project_id () in
    with_persistence (fun db ->
      match Sqlite_persistence.save_conversation ~scope db new_id conv with
      | Ok () -> Ok new_id
      | Error e ->
        Error (Printf.sprintf "save_conversation failed: %s"
          (Par_code_setup.error_to_string e)))

let table_exists db name =
  let stmt =
    Sqlite3.prepare db
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?"
  in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
    (fun () ->
       ignore (Sqlite3.bind_text stmt 1 name);
       Sqlite3.step stmt = Sqlite3.Rc.ROW)

(* Process-wide tombstones for deleted sessions. Background checkpoint /
   extraction fibers can survive a deletion and would otherwise write rows
   back after the user deleted the session; UUIDs are never reused, so a
   bounded in-memory set is enough (it dies with the process).

   The tombstone is also written to the host database: a deletion performed by
   another process (for example [par session delete] in a second terminal) has
   to be visible to the background writers of a running REPL. *)
let deleted_sessions : (string, unit) Hashtbl.t = Hashtbl.create 16
let deleted_order : string Queue.t = Queue.create ()
let max_deleted_sessions = 1024
let deleted_sessions_table = "par_code_deleted_sessions"

let ensure_deleted_sessions_table db =
  ignore
    (Sqlite3.exec db
       (Printf.sprintf
          "CREATE TABLE IF NOT EXISTS %s (session_id TEXT PRIMARY KEY, deleted_at REAL NOT NULL)"
          deleted_sessions_table))

let prune_deleted_sessions db =
  ignore
    (Sqlite3.exec db
       (Printf.sprintf
          "DELETE FROM %s WHERE session_id NOT IN (SELECT session_id FROM %s ORDER BY deleted_at DESC LIMIT %d)"
          deleted_sessions_table deleted_sessions_table max_deleted_sessions))

let persist_tombstone session_id =
  let path = persistence_path () in
  if Sys.file_exists path then
    try
      let db = Sqlite3.db_open path in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.db_close db))
        (fun () ->
           ignore (Sqlite3.exec db "PRAGMA busy_timeout = 2000");
           ensure_deleted_sessions_table db;
           let stmt =
             Sqlite3.prepare db
               (Printf.sprintf
                  "INSERT OR REPLACE INTO %s (session_id, deleted_at) VALUES (?, ?)"
                  deleted_sessions_table)
           in
           Fun.protect
             ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
             (fun () ->
                ignore (Sqlite3.bind_text stmt 1 session_id);
                ignore
                  (Sqlite3.bind_double stmt 2 (Unix.gettimeofday ()));
                ignore (Sqlite3.step stmt));
           prune_deleted_sessions db)
    with _ -> ()

let tombstone_in_database session_id =
  let path = persistence_path () in
  if not (Sys.file_exists path) then false
  else
    try
      let db = Sqlite3.db_open path in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.db_close db))
        (fun () ->
           ignore (Sqlite3.exec db "PRAGMA busy_timeout = 250");
           if not (table_exists db deleted_sessions_table) then false
           else
             let stmt =
               Sqlite3.prepare db
                 (Printf.sprintf "SELECT 1 FROM %s WHERE session_id = ?"
                    deleted_sessions_table)
             in
             Fun.protect
               ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
               (fun () ->
                  ignore (Sqlite3.bind_text stmt 1 session_id);
                  Sqlite3.step stmt = Sqlite3.Rc.ROW))
    with _ -> false

let remember_deleted sid =
  if not (Hashtbl.mem deleted_sessions sid) then begin
    Hashtbl.add deleted_sessions sid ();
    Queue.push sid deleted_order;
    while Queue.length deleted_order > max_deleted_sessions do
      Hashtbl.remove deleted_sessions (Queue.pop deleted_order)
    done
  end

let mark_session_deleted session_id =
  let sid = String.trim session_id in
  if sid <> "" then begin
    remember_deleted sid;
    persist_tombstone sid
  end

let is_session_deleted session_id =
  let sid = String.trim session_id in
  if Hashtbl.mem deleted_sessions sid then true
  else if tombstone_in_database sid then begin
    (* Cache the positive answer: the id cannot become undeleted. *)
    remember_deleted sid;
    true
  end else false

let delete_host_data (session_id : string) : (unit, string) result =
  mark_session_deleted session_id;
  let path = persistence_path () in
  if not (Sys.file_exists path) then Ok ()
  else
    let db = Sqlite3.db_open path in
    let result =
      try
        ignore (Sqlite3.exec db "PRAGMA busy_timeout = 5000");
        if Sqlite3.exec db "BEGIN IMMEDIATE" <> Sqlite3.Rc.OK then
          Error (Sqlite3.errmsg db)
        else
          let delete_table table =
            if not (table_exists db table) then Ok ()
            else
              let stmt =
                Sqlite3.prepare db
                  (Printf.sprintf
                     "DELETE FROM %s WHERE session_id = ?" table)
              in
              Fun.protect
                ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
                (fun () ->
                   ignore (Sqlite3.bind_text stmt 1 session_id);
                   match Sqlite3.step stmt with
                   | Sqlite3.Rc.DONE -> Ok ()
                   | rc ->
                     Error
                       (Printf.sprintf "%s: %s" table
                          (Sqlite3.Rc.to_string rc)))
          in
          (match
             delete_table "checkpoints",
             delete_table "par_code_session_cost",
             delete_table "par_code_review_paths"
           with
           | Ok (), Ok (), Ok () ->
             if Sqlite3.exec db "COMMIT" = Sqlite3.Rc.OK then Ok ()
             else begin
               ignore (Sqlite3.exec db "ROLLBACK");
               Error (Sqlite3.errmsg db)
             end
           | Error msg, _, _ | _, Error msg, _ | _, _, Error msg ->
             ignore (Sqlite3.exec db "ROLLBACK");
             Error msg)
      with Sqlite3.Error msg ->
        ignore (Sqlite3.exec db "ROLLBACK");
        Error msg
    in
    ignore (Sqlite3.db_close db);
    result

let delete (session_id : string) :
    (Types.session_delete_result * string option, string) result =
  mark_session_deleted session_id;
  match
    with_persistence (fun db ->
        match Sqlite_persistence.delete_session db session_id with
        | Ok result -> Ok result
        | Error e ->
          Error
            (Printf.sprintf "delete_session failed: %s"
               (Par_code_setup.error_to_string e)))
  with
  | Error _ as e -> e
  | Ok result ->
    (match delete_host_data session_id with
     | Ok () -> Ok (result, None)
     | Error msg -> Ok (result, Some msg))

