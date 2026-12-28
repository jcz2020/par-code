open Par

type t = {
  db : Sqlite3.db;
  mutex : Mutex.t;
}

type snapshot = {
  requests : int;
  responses : int;
  prompt_tokens : int;
  completion_tokens : int;
  total_tokens : int;
}

let empty_snapshot =
  { requests = 0; responses = 0; prompt_tokens = 0;
    completion_tokens = 0; total_tokens = 0 }

let current : t option ref = ref None

let set_current t = current := Some t
let clear_current () = current := None

let create ~path =
  let db = Sqlite3.db_open path in
  (try ignore (Sqlite3.exec db "PRAGMA busy_timeout = 5000") with _ -> ());
  (try ignore (Sqlite3.exec db "PRAGMA journal_mode = WAL") with _ -> ());
  ignore
    (Sqlite3.exec db
       "CREATE TABLE IF NOT EXISTS par_code_session_cost (\
        session_id TEXT PRIMARY KEY, \
        requests INTEGER NOT NULL DEFAULT 0, \
        responses INTEGER NOT NULL DEFAULT 0, \
        prompt_tokens INTEGER NOT NULL DEFAULT 0, \
        completion_tokens INTEGER NOT NULL DEFAULT 0, \
        total_tokens INTEGER NOT NULL DEFAULT 0, \
        updated_at REAL NOT NULL)");
  { db; mutex = Mutex.create () }

let close t =
  Mutex.protect t.mutex (fun () ->
      try ignore (Sqlite3.db_close t.db) with _ -> ())

let snapshot_unlocked t ~session_id =
  let stmt =
    try Some
          (Sqlite3.prepare t.db
             "SELECT requests, responses, prompt_tokens, completion_tokens, total_tokens \
              FROM par_code_session_cost WHERE session_id = ?")
    with _ -> None
  in
  match stmt with
  | None -> empty_snapshot
  | Some stmt ->
    (try
       Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
         (fun () ->
           Sqlite3.Rc.check (Sqlite3.bind_text stmt 1 session_id);
           match Sqlite3.step stmt with
           | Sqlite3.Rc.ROW ->
             { requests = Sqlite3.column_int stmt 0;
               responses = Sqlite3.column_int stmt 1;
               prompt_tokens = Sqlite3.column_int stmt 2;
               completion_tokens = Sqlite3.column_int stmt 3;
               total_tokens = Sqlite3.column_int stmt 4 }
           | _ -> empty_snapshot)
     with _ -> empty_snapshot)

let snapshot t ~session_id =
  Mutex.protect t.mutex (fun () -> snapshot_unlocked t ~session_id)

let current_snapshot ~session_id =
  match !current with
  | None -> empty_snapshot
  | Some t -> snapshot t ~session_id

let add_delta t ~session_id ~requests ~responses ~prompt ~completion ~total =
  if requests = 0 && responses = 0 then ()
  else
    try
      Mutex.protect t.mutex (fun () ->
          let stmt =
            Sqlite3.prepare t.db
              "INSERT INTO par_code_session_cost \
                 (session_id, requests, responses, prompt_tokens, \
                  completion_tokens, total_tokens, updated_at) \
               VALUES (?, ?, ?, ?, ?, ?, ?) \
               ON CONFLICT(session_id) DO UPDATE SET \
                 requests = requests + excluded.requests, \
                 responses = responses + excluded.responses, \
                 prompt_tokens = prompt_tokens + excluded.prompt_tokens, \
                 completion_tokens = completion_tokens + excluded.completion_tokens, \
                 total_tokens = total_tokens + excluded.total_tokens, \
                 updated_at = excluded.updated_at"
          in
          Fun.protect
            ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
            (fun () ->
               let open Sqlite3.Data in
               Sqlite3.Rc.check
                 (Sqlite3.bind_values stmt
                    [ TEXT session_id; INT (Int64.of_int requests);
                      INT (Int64.of_int responses); INT (Int64.of_int prompt);
                      INT (Int64.of_int completion); INT (Int64.of_int total);
                      FLOAT (Unix.gettimeofday ()) ]);
               if Sqlite3.step stmt <> Sqlite3.Rc.DONE then
                 failwith (Sqlite3.errmsg t.db)))
    with ex ->
      (try Par_code_ui.notify_warning
         ("Usage counters not saved: " ^ Printexc.to_string ex)
       with _ -> ())

let record t ~session_id (event : Types.event) =
  let session_id = if String.trim session_id = "" then "_unassigned" else session_id in
  match event with
  | Types.Llm_request_sent _ ->
    add_delta t ~session_id ~requests:1 ~responses:0
      ~prompt:0 ~completion:0 ~total:0
  | Types.Llm_response_received { usage; _ } ->
    add_delta t ~session_id ~requests:0 ~responses:1
      ~prompt:usage.Types.prompt_tokens
      ~completion:usage.Types.completion_tokens
      ~total:usage.Types.total_tokens
  | _ -> ()

let team_observer : (Types.event -> unit) Eio.Fiber.key = Eio.Fiber.create_key ()
let observe_team f run = Eio.Fiber.with_binding team_observer f run

let make_event_bus ?(on_event = fun _ -> ()) t ~switch =
  let bus = Par.Event_bus.create Par.Runtime.default_event_bus_config in
  Par.Event_bus.start_dispatcher bus switch;
  let raw = Par.Event_bus.to_service bus in
  let current_session = ref "" in
  { raw with
    publish_fn =
      (fun evt ->
         let session_id = match Par.Invoke_context.get_current () with
           | Some ctx when String.starts_with ~prefix:"team:" ctx.session_id -> ctx.session_id
           | _ -> !current_session
         in
         (match Eio.Fiber.get team_observer with Some f -> f evt | None -> ());
         record t ~session_id evt;
         (try on_event evt with _ -> ());
         raw.publish_fn evt);
    set_session_id_fn =
      (fun session_id ->
         current_session := session_id;
         raw.set_session_id_fn session_id);
  }
