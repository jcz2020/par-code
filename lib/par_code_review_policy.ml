(* Only exclusions are durable. An automatic grant belongs to one active
   review context and expires on every session change. *)
module Paths = Set.Make (String)

type permission = Default | Ask | Project | Allow
type settings = { bash : permission; edit : permission }
type t = {
  db_path : string;
  scope : string;
  sid : string;
  mutable overrides : settings;
  mutable defaults : settings;
  mutable paths : Paths.t;
  mutable unreadable : bool;
  mutable pending : Paths.t;
}

let current : t option ref = ref None

let snapshot () = !current
let restore saved = current := saved
let clear () = current := None

let with_db t f =
  try
    let db = Sqlite3.db_open t.db_path in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db)) (fun () ->
      Sqlite3.busy_timeout db 1000;
      Sqlite3.Rc.check (Sqlite3.exec db
        "CREATE TABLE IF NOT EXISTS par_code_review_paths (\
         scope TEXT NOT NULL, session_id TEXT NOT NULL, path TEXT NOT NULL, \
         PRIMARY KEY(scope, session_id, path))");
      Ok (f db))
  with ex -> Error (Printexc.to_string ex)

let statement db t sql args f =
  let stmt = Sqlite3.prepare db sql in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt)) (fun () ->
    Sqlite3.Rc.check (Sqlite3.bind_values stmt
      (List.map (fun s -> Sqlite3.Data.TEXT s) (t.scope :: t.sid :: args)));
    f stmt)

let update t sql path =
  with_db t (fun db ->
    statement db t sql [path] (fun stmt ->
      if Sqlite3.step stmt <> Sqlite3.Rc.DONE then failwith (Sqlite3.errmsg db)))

let activate ~db_path ~scope ~sid =
  let t = { db_path; scope; sid; paths = Paths.empty; pending = Paths.empty;
            overrides = { bash = Default; edit = Default };
            defaults = { bash = Ask; edit = Ask }; unreadable = true } in
  current := Some t;
  match with_db t (fun db ->
    statement db t
      "SELECT path FROM par_code_review_paths WHERE scope = ? AND session_id = ?" []
      (fun stmt ->
        let rec read acc =
          match Sqlite3.step stmt with
          | Sqlite3.Rc.ROW -> read (Paths.add (Sqlite3.column_text stmt 0) acc)
          | Sqlite3.Rc.DONE -> acc
          | _ -> failwith (Sqlite3.errmsg db)
        in
        read Paths.empty)) with
  | Ok paths -> t.paths <- paths; t.unreadable <- false
  | Error msg ->
    Par_code_ui.notify_warning ("Cannot load protected files. Reviewing all edits. " ^ msg)

let of_config = function
  | "always" -> Allow | "auto_project" -> Project | _ -> Ask

let configure (cfg : Par_code_config.config) =
  Option.iter (fun t ->
    t.defaults <- { bash = of_config cfg.bash_approval; edit = of_config cfg.edit_approval })
    !current

let defaults () =
  match !current with Some t -> t.defaults | None -> { bash = Ask; edit = Ask }

let overrides () =
  match !current with Some t -> t.overrides | None -> { bash = Default; edit = Default }

let effective () =
  let d = defaults () and o = overrides () in
  let resolve fallback = function Default -> fallback | p -> p in
  { bash = resolve d.bash o.bash; edit = resolve d.edit o.edit }

let permission () = (overrides ()).edit

let set_permission edit =
  Option.iter (fun t -> t.overrides <- { t.overrides with edit }) !current

let switch mode =
  Option.iter (fun t -> t.overrides <- { bash = mode; edit = mode }) !current

(* A resumed team temporarily belongs to its original review context. Keep
   the caller's exclusions as a floor without copying them into the other
   session's persistent list. *)
let with_resumed_session ~db_path ~scope ~sid f =
  let before = snapshot () in
  Fun.protect ~finally:(fun () -> restore before) (fun () ->
    activate ~db_path ~scope ~sid;
    switch Ask;
    (match before, !current with
     | Some original, Some resumed when original.scope = scope ->
       resumed.paths <- Paths.union resumed.paths original.paths;
       resumed.unreadable <- resumed.unreadable || original.unreadable
     | _ -> ());
    f ())

let unreadable () = match !current with Some t -> t.unreadable | None -> false

let protected () =
  match !current with None -> [] | Some t -> Paths.elements t.paths

let needs_review () =
  match !current with None -> false | Some t -> t.unreadable || not (Paths.is_empty t.paths)

let requires ~workspace paths =
  match !current with
  | None -> false
  | Some t ->
    t.unreadable ||
    (not (Paths.is_empty t.paths) &&
     (paths = [] || List.exists (fun path ->
        match Par_code_workspace.admit_file workspace path with
        | Error _ -> true
        | Ok p -> Paths.mem p t.paths) paths))

let flush () =
  match !current with
  | None -> Ok ()
  | Some t ->
    Paths.fold (fun path result ->
      Result.bind result (fun () ->
        update t
          "INSERT OR IGNORE INTO par_code_review_paths(scope,session_id,path) VALUES(?,?,?)"
          path
        |> Result.map (fun () -> t.pending <- Paths.remove path t.pending)))
      t.pending (Ok ())

let exclude ~workspace paths =
  Option.iter (fun t ->
    List.iter (fun path ->
      match Par_code_workspace.admit_file workspace path with
      | Error _ -> ()
      | Ok p ->
        t.paths <- Paths.add p t.paths;
        t.pending <- Paths.add p t.pending) paths;
    match flush () with
    | Ok () -> ()
    | Error msg -> Par_code_ui.notify_warning
        ("Protected files are in memory. Will retry on save. " ^ msg))
    !current

let remove path =
  match !current with
  | None -> Error "No active session"
  | Some t ->
    update t "DELETE FROM par_code_review_paths WHERE scope=? AND session_id=? AND path=?" path
    |> Result.map (fun () ->
      t.paths <- Paths.remove path t.paths;
      t.pending <- Paths.remove path t.pending)
