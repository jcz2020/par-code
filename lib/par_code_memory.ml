(* par_code_memory.ml — v0.3.3: storage delegated to PAR SDK Sqlite_memory.
 *
 * Memory CRUD delegates to Par_memory.Sqlite_memory (FTS5 + vec0 + hybrid search).
 * par-code-specific features (kind grouping, render_index, export_markdown,
 * prune_stale, search_history via conversations_fts) are kept as thin wrappers
 * using raw SQL on the shared db handle.
 *
 * Old v0.3.0–v0.3.2 schema (integer id, kind column, citations column) is
 * auto-migrated on first open: data is read, old tables dropped, Sqlite_memory
 * creates new schema, data re-inserted preserving timestamps and usage stats. *)

open Par_memory

let ui_notice msg = Par_code_ui.render_notice (Par_code_ui.create_backend ()) msg

type t = {
  mem : Sqlite_memory.t;
  db : Sqlite3.db;
}

(* Expose raw db handle for checkpoint schema (v0.4.0) *)
let raw_db t = t.db

type kind = Preference | Convention | Insight | Gotcha | Task_map

type memory = {
  id : string;
  project_id : string;
  kind : kind;
  content : string;
  summary : string;
  citations : string list;
  created_at : float;
  updated_at : float;
  last_used_at : float option;
  usage_count : int;
  source : [`Manual | `Agent | `Import];
}

let ( let* ) = Result.bind

let kind_to_string = function
  | Preference -> "preference"
  | Convention -> "convention"
  | Insight    -> "insight"
  | Gotcha     -> "gotcha"
  | Task_map   -> "task_map"

let kind_of_string = function
  | "preference" -> Some Preference
  | "convention" -> Some Convention
  | "insight"    -> Some Insight
  | "gotcha"     -> Some Gotcha
  | "task_map"   -> Some Task_map
  | _            -> None

let source_to_string = function
  | `Manual -> "manual"
  | `Agent  -> "agent"
  | `Import -> "import"

let source_of_string = function
  | "manual" -> Some `Manual
  | "agent"  -> Some `Agent
  | "import" -> Some `Import
  | _        -> None

let wrap_sqlite_error f =
  try Ok (f ())
  with
  | Sqlite3.Error msg -> Error (`Db_error msg)
  | Sqlite3.SqliteError msg -> Error (`Db_error msg)

let map_memory_error = function
  | Ok x -> Ok x
  | Error e -> Error (`Db_error (Memory_error.to_string e))

let citations_to_json (citations : string list) : string =
  Yojson.Safe.to_string (`List (List.map (fun s -> `String s) citations))

let citations_of_json (s : string) : string list =
  match Yojson.Safe.from_string s with
  | `List items -> List.filter_map (function `String s -> Some s | _ -> None) items
  | _ -> []

(* -- Migration from v0.3.0–v0.3.2 schema --------------------------------- *)

let table_exists db name =
  let stmt = Sqlite3.prepare db
    "SELECT name FROM sqlite_master WHERE type='table' AND name=?" in
  let _ = Sqlite3.bind_text stmt 1 name in
  let found = Sqlite3.step stmt = Sqlite3.Rc.ROW in
  let _ = Sqlite3.finalize stmt in
  found

let column_exists db table col =
  let stmt = Sqlite3.prepare db
    (Printf.sprintf "PRAGMA table_info(%s)" table) in
  let found = ref false in
  (try
     while Sqlite3.step stmt = Sqlite3.Rc.ROW do
       if Sqlite3.column_text stmt 1 = col then found := true
     done
   with _ -> ());
  let _ = Sqlite3.finalize stmt in
  !found

type old_memory = {
  o_kind : string;
  o_project_id : string;
  o_content : string;
  o_summary : string;
  o_citations : string list;
  o_created_at : float;
  o_updated_at : float;
  o_last_used_at : float option;
  o_usage_count : int;
  o_source : string;
}

let read_old_memories db =
  if not (table_exists db "memory_entries") then []
  else if not (column_exists db "memory_entries" "kind") then []
  else begin
    let stmt = Sqlite3.prepare db
      "SELECT project_id, kind, content, summary, citations, \
       created_at, updated_at, last_used_at, usage_count, source \
       FROM memory_entries" in
    let results = ref [] in
    (try
       while Sqlite3.step stmt = Sqlite3.Rc.ROW do
         let citations =
           try citations_of_json (Sqlite3.column_text stmt 4)
           with _ -> []
         in
         let last_used =
           if Sqlite3.column_is_null stmt 7 then None
           else Some (Sqlite3.column_double stmt 7)
         in
         results := {
           o_kind = Sqlite3.column_text stmt 1;
           o_project_id = Sqlite3.column_text stmt 0;
           o_content = Sqlite3.column_text stmt 2;
           o_summary = Sqlite3.column_text stmt 3;
           o_citations = citations;
           o_created_at = Sqlite3.column_double stmt 5;
           o_updated_at = Sqlite3.column_double stmt 6;
           o_last_used_at = last_used;
           o_usage_count = Sqlite3.column_int stmt 8;
           o_source = Sqlite3.column_text stmt 9;
         } :: !results
       done
     with _ -> ());
    let _ = Sqlite3.finalize stmt in
    List.rev !results
  end

let drop_old_memory_schema db =
  let cmds = [
    "DROP TRIGGER IF EXISTS memory_ai";
    "DROP TRIGGER IF EXISTS memory_ad";
    "DROP TRIGGER IF EXISTS memory_au";
    "DROP TABLE IF EXISTS memory_entries_fts";
    "DROP TABLE IF EXISTS memory_entries";
  ] in
  List.iter (fun sql -> ignore (Sqlite3.exec db sql)) cmds

let reinsert_migrated db memories =
  List.iter (fun old ->
    let ext_id = Uuidm.to_string (Uuidm.v4_gen (Random.State.make_self_init ()) ()) in
    let metadata = Printf.sprintf "{\"citations\":%s}" (citations_to_json old.o_citations) in
    let categories = Printf.sprintf "[\"%s\"]" old.o_kind in
    let stmt = Sqlite3.prepare db
      "INSERT INTO memory_entries \
       (ext_id, content, summary, scope, metadata, categories, \
        created_at, updated_at, last_used_at, usage_count, source) \
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)" in
    let _ = Sqlite3.bind_text stmt 1 ext_id in
    let _ = Sqlite3.bind_text stmt 2 old.o_content in
    let _ = Sqlite3.bind_text stmt 3 old.o_summary in
    let _ = Sqlite3.bind_text stmt 4 old.o_project_id in
    let _ = Sqlite3.bind_text stmt 5 metadata in
    let _ = Sqlite3.bind_text stmt 6 categories in
    let _ = Sqlite3.bind_double stmt 7 old.o_created_at in
    let _ = Sqlite3.bind_double stmt 8 old.o_updated_at in
    (match old.o_last_used_at with
     | Some t -> let _ = Sqlite3.bind_double stmt 9 t in ()
     | None -> let _ = Sqlite3.bind stmt 9 Sqlite3.Data.NULL in ());
    let _ = Sqlite3.bind_int stmt 10 old.o_usage_count in
    let _ = Sqlite3.bind_text stmt 11 old.o_source in
    let _ = Sqlite3.step stmt in
    let _ = Sqlite3.finalize stmt in
    ()
  ) memories

(* -- legacy conversations_fts cleanup (v0.17.0) ------------------------- *)

(* Earlier releases kept their own FTS index over [conversations.messages_json].
   The SDK now owns conversation search (and stores messages in
   [conversation_messages]), so the old index and its triggers are dead weight:
   drop them once, when still present. *)

let drop_legacy_conversation_fts db =
  let stmts = [
    "DROP TRIGGER IF EXISTS conv_ai";
    "DROP TRIGGER IF EXISTS conv_ad";
    "DROP TRIGGER IF EXISTS conv_au";
    "DROP TABLE IF EXISTS conversations_fts";
  ] in
  List.iter (fun s -> ignore (Sqlite3.exec db s)) stmts

(* -- storage reclaim (v0.16.0) -------------------------------------------- *)

(* Deleting rows only moves pages to the freelist; the file keeps its size.
   These helpers report that free space and give it back, either incrementally
   (no full rewrite) or with a VACUUM. *)

type storage_stats = {
  page_size : int;
  page_count : int;
  freelist_count : int;
  free_bytes : int;
  auto_vacuum : int;
}

let pragma_int db name =
  let stmt = Sqlite3.prepare db ("PRAGMA " ^ name) in
  let value =
    match Sqlite3.step stmt with
    | Sqlite3.Rc.ROW -> Sqlite3.column_int stmt 0
    | _ -> 0
  in
  ignore (Sqlite3.finalize stmt);
  value

let read_storage_stats t =
  let page_size = pragma_int t.db "page_size" in
  let page_count = pragma_int t.db "page_count" in
  let freelist_count = pragma_int t.db "freelist_count" in
  { page_size; page_count; freelist_count;
    free_bytes = freelist_count * page_size;
    auto_vacuum = pragma_int t.db "auto_vacuum" }

let storage_stats t = wrap_sqlite_error (fun () -> read_storage_stats t)

(* A truncated checkpoint keeps the reported file size honest under WAL: without
   it the pages freed by VACUUM sit in the -wal file instead of leaving the
   database files. *)
let checkpoint t =
  ignore (Sqlite3.exec t.db "PRAGMA wal_checkpoint(TRUNCATE)")

let reclaim t ~mode =
  wrap_sqlite_error (fun () ->
    let before = read_storage_stats t in
    (match mode with
     | `Full -> ignore (Sqlite3.exec t.db "VACUUM")
     | `Incremental ->
       if before.auto_vacuum = 2 then
         ignore (Sqlite3.exec t.db "PRAGMA incremental_vacuum")
       else begin
         (* auto_vacuum is a persistent header setting; switching to
            INCREMENTAL only takes effect after one full rewrite. *)
         ignore (Sqlite3.exec t.db "PRAGMA auto_vacuum=INCREMENTAL");
         ignore (Sqlite3.exec t.db "VACUUM")
       end);
    checkpoint t;
    let after = read_storage_stats t in
    (before, after))

(* -- open/close ---------------------------------------------------------- *)

let secure_db_files path =
  List.iter
    (fun p -> (try Unix.chmod p 0o600 with Unix.Unix_error _ -> ()))
    [ path; path ^ "-wal"; path ^ "-shm" ]

let parse_vec_dimension sql =
  let n = String.length sql in
  let sub = "float[" in
  let slen = String.length sub in
  let rec find i =
    if i + slen > n then None
    else if String.sub sql i slen = sub then Some (i + slen)
    else find (i + 1)
  in
  match find 0 with
  | None -> None
  | Some start ->
    let j = ref start in
    while !j < n && (sql.[!j] = ' ' || sql.[!j] = '\t') do incr j done;
    let digits = !j in
    while !j < n && sql.[!j] >= '0' && sql.[!j] <= '9' do incr j done;
    if !j = digits then None
    else int_of_string_opt (String.sub sql digits (!j - digits))

let vector_dimension_of_db db =
  try
    let stmt = Sqlite3.prepare db
      "SELECT sql FROM sqlite_master WHERE type='table' AND name=?" in
    Fun.protect
      ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
      (fun () ->
         ignore (Sqlite3.bind_text stmt 1 "memory_entries_vec");
         match Sqlite3.step stmt with
         | Sqlite3.Rc.ROW ->
           if Sqlite3.column_is_null stmt 0 then None
           else parse_vec_dimension (Sqlite3.column_text stmt 0)
         | _ -> None)
  with _ -> None

let vector_dimension t = vector_dimension_of_db t.db

let drop_vec_index db =
  List.iter
    (fun sql -> try ignore (Sqlite3.exec db sql) with _ -> ())
    [ "DROP TRIGGER IF EXISTS memory_entries_vec_ad";
      "DROP TRIGGER IF EXISTS memory_entries_vec_au";
      "DROP TABLE IF EXISTS memory_entries_vec" ]

let open_db ?embedding_fn ?(dimension = 1536) () =
  let path = Par_code_config.db_path () in
  let migration_db = Sqlite3.db_open path in
  secure_db_files path;
  let old_memories = read_old_memories migration_db in
  let needs_drop = old_memories <> [] in
  if needs_drop then begin
    drop_old_memory_schema migration_db;
    ui_notice (Printf.sprintf "[migration] %d memories to migrate from v0.3.x schema"
      (List.length old_memories))
  end;
  let _ = Sqlite3.db_close migration_db in
  let open_mem ?embedding_fn () =
    match embedding_fn with
    | Some fn -> Sqlite_memory.create ~dimension ~embedding_fn:fn path
    | None -> Sqlite_memory.create ~dimension path
  in
  let mem_result =
    match open_mem ?embedding_fn () with
    | Error e -> Error (`Db_error (Memory_error.to_string e))
    | Ok mem ->
      (match embedding_fn with
       | None -> Ok mem
       | Some fn ->
         (match vector_dimension_of_db mem.Sqlite_memory.db with
          | Some d when d = dimension -> Ok mem
          | Some _ ->
            (* The vec0 table keeps the old dimension until dropped; rebuild
               it at the requested dimension. Existing vectors are rebuilt by
               [sync_embedding_index] after the new service is attached. *)
            drop_vec_index mem.Sqlite_memory.db;
            Sqlite_memory.close mem;
            (match open_mem ~embedding_fn:fn () with
             | Error e -> Error (`Db_error (Memory_error.to_string e))
             | Ok mem2 ->
               (match vector_dimension_of_db mem2.Sqlite_memory.db with
                | Some d2 when d2 = dimension -> Ok mem2
                | _ ->
                  Sqlite_memory.close mem2;
                  (match open_mem () with
                   | Error e -> Error (`Db_error (Memory_error.to_string e))
                   | Ok mem3 -> Ok mem3)))
          | None ->
            (* vec0 is unavailable. A working embedding_fn would make every
               add fail on INSERT into the missing vec table; keep memory
               writes on FTS instead. *)
            Sqlite_memory.close mem;
            (match open_mem () with
             | Error e -> Error (`Db_error (Memory_error.to_string e))
             | Ok mem2 -> Ok mem2)))
  in
  match mem_result with
  | Error e -> Error e
  | Ok mem ->
    let db = mem.Sqlite_memory.db in
    let t = { mem; db } in
    secure_db_files path;
    drop_legacy_conversation_fts db;
    if needs_drop then begin
      reinsert_migrated db old_memories;
      ui_notice (Printf.sprintf "[migration] %d memories migrated successfully"
        (List.length old_memories))
    end;
    Ok t

let close t =
  Sqlite_memory.close t.mem

(* -- embedding index state/rebuild --------------------------------------- *)

let run_sql t sql =
  try
    match Sqlite3.exec t.db sql with
    | Sqlite3.Rc.OK -> Ok ()
    | rc ->
      Error (`Db_error (Printf.sprintf "%s: %s" (Sqlite3.Rc.to_string rc)
                          (Sqlite3.errmsg t.db)))
  with Sqlite3.Error msg -> Error (`Db_error msg)

let ensure_embedding_state_table t =
  run_sql t
    "CREATE TABLE IF NOT EXISTS par_code_embedding_state (\
     id INTEGER PRIMARY KEY CHECK(id = 1), \
     base_url TEXT NOT NULL, \
     model TEXT NOT NULL, \
     dimension INTEGER NOT NULL, \
     updated_at REAL NOT NULL)"

type embedding_state = {
  state_base_url : string;
  state_model : string;
  state_dimension : int;
}

let read_embedding_state t =
  wrap_sqlite_error (fun () ->
      let stmt = Sqlite3.prepare t.db
        "SELECT base_url, model, dimension FROM par_code_embedding_state WHERE id = 1" in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
        (fun () ->
           match Sqlite3.step stmt with
           | Sqlite3.Rc.ROW ->
             Some
               { state_base_url = Sqlite3.column_text stmt 0;
                 state_model = Sqlite3.column_text stmt 1;
                 state_dimension = Sqlite3.column_int stmt 2 }
           | Sqlite3.Rc.DONE -> None
           | rc -> raise (Sqlite3.Error (Sqlite3.Rc.to_string rc))))

let write_embedding_state t ~base_url ~model ~dimension =
  wrap_sqlite_error (fun () ->
      let stmt = Sqlite3.prepare t.db
        "INSERT OR REPLACE INTO par_code_embedding_state \
         (id, base_url, model, dimension, updated_at) \
         VALUES (1, ?, ?, ?, ?)" in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
        (fun () ->
           ignore (Sqlite3.bind_text stmt 1 base_url);
           ignore (Sqlite3.bind_text stmt 2 model);
           ignore (Sqlite3.bind_int stmt 3 dimension);
           ignore (Sqlite3.bind_double stmt 4 (Unix.gettimeofday ()));
           match Sqlite3.step stmt with
           | Sqlite3.Rc.DONE -> ()
           | rc -> raise (Sqlite3.Error (Sqlite3.Rc.to_string rc))))

let read_vector_rowids t =
  wrap_sqlite_error (fun () ->
      let stmt = Sqlite3.prepare t.db
        "SELECT rowid FROM memory_entries_vec" in
      let seen = Hashtbl.create 64 in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
        (fun () ->
           let rec loop () =
             match Sqlite3.step stmt with
             | Sqlite3.Rc.ROW ->
               Hashtbl.replace seen
                 (Int64.to_int (Sqlite3.column_int64 stmt 0)) ();
               loop ()
             | Sqlite3.Rc.DONE -> ()
             | rc -> raise (Sqlite3.Error (Sqlite3.Rc.to_string rc))
           in
           loop (); seen))

let float_array_to_blob (arr : float array) : string =
  let len = Array.length arr in
  let buf = Bytes.create (len * 4) in
  Array.iteri
    (fun i f ->
       let bits = Int32.bits_of_float f in
       Bytes.set_int32_le buf (i * 4) bits)
    arr;
  Bytes.to_string buf

let read_memory_rows t =
  wrap_sqlite_error (fun () ->
      let stmt = Sqlite3.prepare t.db
        "SELECT id, content FROM memory_entries ORDER BY id" in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
        (fun () ->
           let rows = ref [] in
           let rec loop () =
             match Sqlite3.step stmt with
             | Sqlite3.Rc.ROW ->
               let id = Int64.to_int (Sqlite3.column_int64 stmt 0) in
               let content = Sqlite3.column_text stmt 1 in
               rows := (id, content) :: !rows;
               loop ()
             | Sqlite3.Rc.DONE -> ()
             | rc -> raise (Sqlite3.Error (Sqlite3.Rc.to_string rc))
           in
           loop (); List.rev !rows))

let insert_vector_batch t pairs =
  wrap_sqlite_error (fun () ->
      ignore (Sqlite3.exec t.db "BEGIN IMMEDIATE");
      try
        List.iter
          (fun (rowid, vec) ->
             let stmt = Sqlite3.prepare t.db
               "INSERT INTO memory_entries_vec(rowid, embedding) VALUES (?, ?)" in
             Fun.protect
               ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
               (fun () ->
                  ignore (Sqlite3.bind_int64 stmt 1 (Int64.of_int rowid));
                  ignore (Sqlite3.bind_blob stmt 2 (float_array_to_blob vec));
                  match Sqlite3.step stmt with
                  | Sqlite3.Rc.DONE -> ()
                  | rc -> raise (Sqlite3.Error (Sqlite3.Rc.to_string rc))))
          pairs;
        match Sqlite3.exec t.db "COMMIT" with
        | Sqlite3.Rc.OK -> ()
        | rc -> raise (Sqlite3.Error (Sqlite3.Rc.to_string rc))
      with exn ->
        (try ignore (Sqlite3.exec t.db "ROLLBACK") with _ -> ());
        raise exn)

let chunk n xs =
  let rec go acc current count = function
    | [] -> List.rev (List.rev current :: acc)
    | x :: rest when count = n ->
      go (List.rev current :: acc) [ x ] 1 rest
    | x :: rest -> go acc (x :: current) (count + 1) rest
  in
  if n <= 0 then [] else go [] [] 0 xs

let sync_embedding_index t ~embedding_fn ~base_url ~model ~dimension =
  match vector_dimension t with
  | None -> Error (`Db_error "sqlite-vec extension unavailable")
  | Some actual when actual <> dimension ->
    Error (`Db_error
              (Printf.sprintf
                 "vector table dimension %d does not match %d"
                 actual dimension))
  | Some _ ->
    let* () = ensure_embedding_state_table t in
    let* state = read_embedding_state t in
    let state_matches =
      match state with
      | Some s ->
        s.state_base_url = base_url && s.state_model = model
        && s.state_dimension = dimension
      | None -> false
    in
    let* () =
      if state_matches then Ok ()
      else
        (match Sqlite3.exec t.db "DELETE FROM memory_entries_vec" with
         | Sqlite3.Rc.OK -> Ok ()
         | rc ->
           Error (`Db_error (Printf.sprintf "%s: %s"
                               (Sqlite3.Rc.to_string rc) (Sqlite3.errmsg t.db))))
    in
    let* rows = read_memory_rows t in
    let* occupied =
      if state_matches then read_vector_rowids t
      else Ok (Hashtbl.create 8)
    in
    let missing =
      List.filter (fun (id, _) -> not (Hashtbl.mem occupied id)) rows
    in
    let rec embed acc = function
      | [] -> Ok acc
      | batch :: rest ->
        let contents = List.map snd batch in
        (match embedding_fn contents with
         | Error msg ->
           Error (`Db_error ("embedding failed: " ^ msg))
         | Ok vectors ->
           if List.length vectors <> List.length batch then
             Error (`Db_error "embedding response count mismatch")
           else if
             List.exists
               (fun vec -> Array.length vec <> dimension)
               vectors
           then
             Error (`Db_error
                       (Printf.sprintf
                          "embedding dimension mismatch (expected %d)"
                          dimension))
           else
             let pairs =
               List.map2
                 (fun (id, _) vec -> (id, vec))
                 batch vectors
             in
             let* () = insert_vector_batch t pairs in
             embed (acc + List.length batch) rest)
    in
    let* count = embed 0 (chunk 32 missing) in
    let* () = write_embedding_state t ~base_url ~model ~dimension in
    Ok count

let resolve_project_id () =
  let ic = Unix.open_process_in "git rev-parse --show-toplevel 2>/dev/null" in
  let line = try input_line ic with End_of_file -> "" in
  let _ = Unix.close_process_in ic in
  let root = String.trim line in
  if root <> "" then root
  else Sys.getcwd ()

(* -- memory_of_object: convert Sqlite_memory result to par-code type ----- *)

let memory_of_object (obj : Memory_object.memory_object) : memory =
  let kind_str = match obj.Memory_object.categories with
    | s :: _ -> s
    | [] -> "gotcha"
  in
  let kind = match kind_of_string kind_str with Some k -> k | None -> Gotcha in
  let citations =
    match List.assoc_opt "citations" obj.Memory_object.metadata with
    | Some (`List items) ->
      List.filter_map (function `String s -> Some s | _ -> None) items
    | _ -> []
  in
  let source = match source_of_string obj.Memory_object.source with
    | Some s -> s | None -> `Manual
  in
  {
    id = obj.Memory_object.id;
    project_id = Option.value obj.Memory_object.scope ~default:"";
    kind;
    content = obj.Memory_object.content;
    summary = Option.value obj.Memory_object.summary ~default:"";
    citations;
    created_at = obj.Memory_object.created_at;
    updated_at = obj.Memory_object.updated_at;
    last_used_at = obj.Memory_object.last_used_at;
    usage_count = obj.Memory_object.usage_count;
    source;
  }

(* -- row_to_memory: raw SQL row reader (for list/render/export) ---------- *)

let row_to_memory (stmt : Sqlite3.stmt) : memory =
  let ext_id = Sqlite3.column_text stmt 0 in
  let scope = Sqlite3.column_text stmt 1 in
  let categories_json = Sqlite3.column_text stmt 2 in
  let content = Sqlite3.column_text stmt 3 in
  let summary = Sqlite3.column_text stmt 4 in
  let metadata_json = Sqlite3.column_text stmt 5 in
  let created_at = Sqlite3.column_double stmt 6 in
  let updated_at = Sqlite3.column_double stmt 7 in
  let last_used_at =
    if Sqlite3.column_is_null stmt 8 then None
    else Some (Sqlite3.column_double stmt 8)
  in
  let usage_count = Sqlite3.column_int stmt 9 in
  let source_str = Sqlite3.column_text stmt 10 in
  let kind_str =
    try
      match Yojson.Safe.from_string categories_json with
      | `List (s :: _) -> Yojson.Safe.Util.to_string s
      | _ -> "gotcha"
    with _ -> "gotcha"
  in
  let kind = match kind_of_string kind_str with Some k -> k | None -> Gotcha in
  let citations =
    try
      match Yojson.Safe.from_string metadata_json with
      | `Assoc kv ->
        (match List.assoc_opt "citations" kv with
         | Some (`List items) ->
           List.filter_map (function `String s -> Some s | _ -> None) items
         | _ -> [])
      | _ -> []
    with _ -> []
  in
  let source = match source_of_string source_str with Some s -> s | None -> `Manual in
    { id = ext_id; project_id = scope; kind; content; summary;
      citations; created_at; updated_at; last_used_at; usage_count; source }

let collect_rows t sql bind_fn =
  wrap_sqlite_error (fun () ->
    let stmt = Sqlite3.prepare t.db sql in
    let _ = bind_fn stmt in
    let results = ref [] in
    let rec loop () =
      match Sqlite3.step stmt with
      | Sqlite3.Rc.ROW ->
        results := row_to_memory stmt :: !results;
        loop ()
      | Sqlite3.Rc.DONE -> ()
      | rc -> raise (Sqlite3.Error (Sqlite3.Rc.to_string rc))
    in
    loop ();
    let _ = Sqlite3.finalize stmt in
    List.rev !results)

(* -- CRUD ---------------------------------------------------------------- *)

let add t ~project_id ~kind ~content ~summary ~citations ~source =
  let result = Sqlite_memory.add t.mem
    ~content
    ~summary
    ~scope:project_id
    ~metadata:[("citations", `List (List.map (fun s -> `String s) citations))]
    ~categories:[kind_to_string kind]
    ~source:(source_to_string source)
    ()
  in
  match result with
  | Ok obj -> Ok obj.Memory_object.id
  | Error e -> Error (`Db_error (Memory_error.to_string e))

(* FTS5's unicode61 tokenizer treats a contiguous CJK run as one token, so a
   query like 缩进 does not match 项目使用两空格缩进. When the primary hybrid/FTS
   search returns nothing, fall back to parameterized substring matching so
   Chinese and partial-word memories remain recallable without embeddings. *)
let split_whitespace s =
  let len = String.length s in
  let is_ws c = c = ' ' || c = '\t' || c = '\r' || c = '\n' in
  let rec go i acc =
    if i >= len then List.rev acc
    else if is_ws s.[i] then go (i + 1) acc
    else begin
      let j = ref i in
      while !j < len && not (is_ws s.[!j]) do incr j done;
      go !j (String.sub s i (!j - i) :: acc)
    end
  in
  go 0 []

let escape_like s =
  let buf = Buffer.create (String.length s + 4) in
  String.iter
    (fun c ->
       if c = '\\' || c = '%' || c = '_' then Buffer.add_char buf '\\';
       Buffer.add_char buf c)
    s;
  Buffer.contents buf

let bump_usage t ~id =
  try
    let stmt = Sqlite3.prepare t.db
      "UPDATE memory_entries SET usage_count = usage_count + 1, \
       last_used_at = ? WHERE ext_id = ?" in
    ignore (Sqlite3.bind_double stmt 1 (Unix.gettimeofday ()));
    ignore (Sqlite3.bind_text stmt 2 id);
    ignore (Sqlite3.step stmt);
    ignore (Sqlite3.finalize stmt)
  with _ -> ()

let substring_recall t ~project_id ~query ~limit =
  let tokens = split_whitespace query in
  if tokens = [] then Ok []
  else
    wrap_sqlite_error (fun () ->
        let clauses =
          tokens
          |> List.map (fun _ ->
                 " AND (content LIKE ? ESCAPE '\\' OR summary LIKE ? ESCAPE '\\')")
          |> String.concat ""
        in
        let sql =
          "SELECT ext_id, scope, categories, content, summary, metadata, \
           created_at, updated_at, last_used_at, usage_count, source \
           FROM memory_entries WHERE scope = ?"
          ^ clauses ^ " ORDER BY usage_count DESC, updated_at DESC LIMIT ?"
        in
        let stmt = Sqlite3.prepare t.db sql in
        Fun.protect
          ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
          (fun () ->
             ignore (Sqlite3.bind_text stmt 1 project_id);
             let p = ref 2 in
             List.iter
               (fun token ->
                  let pattern = "%" ^ escape_like token ^ "%" in
                  ignore (Sqlite3.bind_text stmt !p pattern); incr p;
                  ignore (Sqlite3.bind_text stmt !p pattern); incr p)
               tokens;
             ignore (Sqlite3.bind_int stmt !p limit);
             let results = ref [] in
             let rec loop () =
               match Sqlite3.step stmt with
               | Sqlite3.Rc.ROW ->
                 results := row_to_memory stmt :: !results;
                 loop ()
               | Sqlite3.Rc.DONE -> ()
               | rc -> raise (Sqlite3.Error (Sqlite3.Rc.to_string rc))
             in
             loop ();
             let rows = List.rev !results in
             List.iter (fun (m : memory) -> bump_usage t ~id:m.id) rows;
             rows))

let recall t ~project_id ~query ?(limit = 5) () =
  let* results =
    map_memory_error (Sqlite_memory.search t.mem
      ~scope:project_id ~limit query)
  in
  let memories = List.map memory_of_object results in
  if memories <> [] then Ok memories
  else substring_recall t ~project_id ~query ~limit

let forget t ~id =
  map_memory_error (Sqlite_memory.delete t.mem id)

let list t ~project_id ?(limit = 50) () =
  let sql =
    "SELECT ext_id, scope, categories, content, summary, metadata, \
     created_at, updated_at, last_used_at, usage_count, source \
     FROM memory_entries WHERE scope = ? \
     ORDER BY updated_at DESC LIMIT ?" in
  collect_rows t sql (fun stmt ->
    let _ = Sqlite3.bind_text stmt 1 project_id in
    let _ = Sqlite3.bind_int stmt 2 limit in
    ())

(* -- render_index (kind-grouped, uses raw SQL for usage_count) ----------- *)

let render_index t ~project_id =
  let recent = match list t ~project_id ~limit:50 () with
    | Ok l -> l | Error _ -> [] in
  let frequent_sql =
    "SELECT ext_id, scope, categories, content, summary, metadata, \
     created_at, updated_at, last_used_at, usage_count, source \
     FROM memory_entries WHERE scope = ? \
     ORDER BY usage_count DESC LIMIT ?" in
  let frequent = match collect_rows t frequent_sql (fun stmt ->
    let _ = Sqlite3.bind_text stmt 1 project_id in
    let _ = Sqlite3.bind_int stmt 2 20 in
    ()) with
    | Ok l -> l | Error _ -> [] in
  let seen = Hashtbl.create 64 in
  let merged = ref [] in
  List.iter (fun (m : memory) ->
    if not (Hashtbl.mem seen m.id) then begin
      Hashtbl.add seen m.id ();
      merged := m :: !merged
    end
  ) (recent @ frequent);
  let all = List.rev !merged in
  if all = [] then ""
  else
    let groups = Hashtbl.create 5 in
    List.iter (fun (m : memory) ->
      let key = kind_to_string m.kind in
      let existing = try Hashtbl.find groups key with Not_found -> [] in
      Hashtbl.replace groups key (m :: existing)
    ) all;
    let kind_order = ["convention"; "preference"; "insight"; "gotcha"; "task_map"] in
    let kind_headers = [
      ("convention", "Conventions"); ("preference", "Preferences");
      ("insight", "Insights"); ("gotcha", "Gotchas"); ("task_map", "Task Maps");
    ] in
    let buf = Buffer.create 2048 in
    let line_count = ref 0 in
    List.iter (fun kind_key ->
      match Hashtbl.find_opt groups kind_key with
      | None -> ()
      | Some mems ->
        let header = List.assoc kind_key kind_headers in
        if !line_count < 200 then begin
          Buffer.add_string buf (Printf.sprintf "## %s\n" header);
          incr line_count;
          List.iter (fun (m : memory) ->
            if !line_count < 200 then begin
              let short_id = String.sub m.id 0 (min 8 (String.length m.id)) in
              Buffer.add_string buf
                (Printf.sprintf "- #%s (%s) — %s\n" short_id (kind_to_string m.kind) m.summary);
              incr line_count
            end
          ) (List.rev mems)
        end
    ) kind_order;
    if !line_count >= 200 then
      Buffer.add_string buf
        (Printf.sprintf "... (%d more memories, use recall_memory to search)\n"
           (List.length all - !line_count));
    Buffer.contents buf

(* -- export_markdown ----------------------------------------------------- *)

let export_markdown t ~project_id =
  let all = match list t ~project_id ~limit:10000 () with
    | Ok l -> l | Error _ -> [] in
  if all = [] then ""
  else
    let groups = Hashtbl.create 5 in
    List.iter (fun (m : memory) ->
      let key = kind_to_string m.kind in
      let existing = try Hashtbl.find groups key with Not_found -> [] in
      Hashtbl.replace groups key (m :: existing)
    ) all;
    let kind_order = ["convention"; "preference"; "insight"; "gotcha"; "task_map"] in
    let kind_headers = [
      ("convention", "Conventions"); ("preference", "Preferences");
      ("insight", "Insights"); ("gotcha", "Gotchas"); ("task_map", "Task Maps");
    ] in
    let buf = Buffer.create 4096 in
    let date_str =
      let tm = Unix.localtime (Unix.gettimeofday ()) in
      Printf.sprintf "%04d-%02d-%02d"
        (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
    in
    Buffer.add_string buf
      (Printf.sprintf "# Project Memory — %s\n\n" project_id);
    Buffer.add_string buf
      (Printf.sprintf "<!-- Auto-generated by `par memory export` on %s. -->\n" date_str);
    Buffer.add_string buf
      "<!-- Do not edit by hand; use `par memory add` / `par memory forget`. -->\n\n";
    List.iter (fun kind_key ->
      match Hashtbl.find_opt groups kind_key with
      | None -> ()
      | Some mems ->
        let header = List.assoc kind_key kind_headers in
        Buffer.add_string buf (Printf.sprintf "## %s\n\n" header);
        List.iter (fun (m : memory) ->
          let ts =
            let tm = Unix.localtime m.updated_at in
            Printf.sprintf "%04d-%02d-%02d"
              (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
          in
          let short_id = String.sub m.id 0 (min 8 (String.length m.id)) in
          Buffer.add_string buf
            (Printf.sprintf "- [%s #%s] %s (updated %s, used %dx)\n"
               (kind_to_string m.kind) short_id m.summary ts m.usage_count);
          Buffer.add_string buf "  ```\n";
          Buffer.add_string buf (Printf.sprintf "  %s\n" m.content);
          if m.citations <> [] then
            Buffer.add_string buf
              (Printf.sprintf "  citations: %s\n"
                 (String.concat ", " m.citations));
          Buffer.add_string buf "  ```\n\n"
        ) (List.rev mems)
    ) kind_order;
    Buffer.contents buf

(* -- prune_stale --------------------------------------------------------- *)

let prune_stale t ~project_id ~older_than_days =
  let cutoff = Unix.gettimeofday () -. (older_than_days *. 86400.0) in
  wrap_sqlite_error (fun () ->
    let stmt = Sqlite3.prepare t.db
      "DELETE FROM memory_entries \
       WHERE scope = ? AND usage_count = 0 AND updated_at < ?" in
    let _ = Sqlite3.bind_text stmt 1 project_id in
    let _ = Sqlite3.bind_double stmt 2 cutoff in
    let rc = Sqlite3.step stmt in
    let _ = Sqlite3.finalize stmt in
    match rc with
    | Sqlite3.Rc.DONE ->
      let deleted = Sqlite3.changes t.db in
      (* Once the database is in incremental mode, give the freed pages back
         right away; otherwise leave it to the explicit `par memory vacuum`. *)
      if deleted > 0 && pragma_int t.db "auto_vacuum" = 2 then begin
        ignore (Sqlite3.exec t.db "PRAGMA incremental_vacuum");
        checkpoint t
      end;
      deleted
    | _ -> raise (Sqlite3.Error (Sqlite3.Rc.to_string rc)))

let prune_stale_dry_run t ~project_id ~older_than_days =
  let cutoff = Unix.gettimeofday () -. (older_than_days *. 86400.0) in
  wrap_sqlite_error (fun () ->
    let stmt = Sqlite3.prepare t.db
      "SELECT COUNT(*) FROM memory_entries \
       WHERE scope = ? AND usage_count = 0 AND updated_at < ?" in
    let _ = Sqlite3.bind_text stmt 1 project_id in
    let _ = Sqlite3.bind_double stmt 2 cutoff in
    let count = ref 0 in
    (match Sqlite3.step stmt with
     | Sqlite3.Rc.ROW -> count := Sqlite3.column_int stmt 0
     | _ -> ());
    let _ = Sqlite3.finalize stmt in
    !count)

(* -- resolve_memory_id (prefix → full UUID) -------------------------------- *)

let resolve_memory_id t ~project_id (prefix : string) =
  if String.length prefix >= 36 then
    Ok prefix
  else
    match list t ~project_id ~limit:10000 () with
    | Error e -> Error (match e with `Db_error msg -> msg)
    | Ok memories ->
      let matches =
        List.filter (fun m ->
          String.starts_with ~prefix m.id
        ) memories
      in
      match matches with
      | [] -> Error (Printf.sprintf "No memory matches prefix '%s'" prefix)
      | [m] -> Ok m.id
      | _ ->
        let count = List.length matches in
        Error (Printf.sprintf "Prefix '%s' matches %d memories — be more specific"
                 prefix count)

