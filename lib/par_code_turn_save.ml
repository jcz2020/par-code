(* Keep the continuation on the caller's stack. Only the captured write can
   run again while a save is pending. The SDK guards deleted IDs in the
   same transaction as the write. *)
let write rt ~scope ~session_id conversation =
  try
    Par.Runtime.save_conversation rt ~scope ~session_id ~conversation ()
    |> Result.map_error Par_code_setup.error_to_string
  with
  | Eio.Cancel.Cancelled _ as ex -> raise ex
  | ex -> Error (Printexc.to_string ex)

let save_error ?language ~interactive error =
  match error with
  | "Internal error: SQLite error: FULL"
  | "Internal error: Conversation save: FULL" ->
    let key = if interactive then "save.full_retry" else "save.full" in
    [error; Par_code_i18n.t ?language key]
  | _ -> [error]

let export ~session_id conv =
  try
    let body = Par_code_session.export_markdown ~session_id ~full:true conv in
    let path, oc = Filename.open_temp_file ~perms:0o600 "par-unsaved-" ".md" in
    (try
       output_string oc body;
       close_out oc;
       Ok path
     with ex ->
       close_out_noerr oc;
       (try Sys.remove path with _ -> ());
       raise ex)
  with ex -> Error (Printexc.to_string ex)

let changes ~snapshot =
  let root = Sys.getcwd () in
  if not snapshot then ["No snapshot for this turn. Check the workspace on disk."]
  else
    match Result.bind (Par_code_snapshot.head ~root) (fun sha ->
              Par_code_snapshot.changed_files_since ~root ~sha ()) with
    | Error _ -> ["Cannot read the undo snapshot. Check the workspace on disk."]
    | Ok [] -> ["No files changed since the undo snapshot."]
    | Ok files -> Printf.sprintf "%d file(s) changed on disk" (List.length files) :: files

let rec until_saved ~write ~on_error =
  match write () with
  | Ok () -> ()
  | Error msg ->
    on_error msg;
    until_saved ~write ~on_error

let interactive ~screen ~ui ~write ~session_id ~turn ~snapshot ~stopped ~stop conv =
  let attempts = ref 0 in
  let status = ref [] in
  let ask = Par_code_screen.ask screen in
  let quit () =
    Par_code_screen.close screen;
    Printf.eprintf "Conversation not saved. Workspace changes remain on disk.\n%!";
    exit 1
  in
  let on_error error =
    incr attempts;
    let files =
      try changes ~snapshot with
      | Eio.Cancel.Cancelled _ as ex -> raise ex
      | _ -> ["Cannot inspect the workspace. File changes remain on disk."]
    in
    let rec prompt () =
      if not (Par_code_screen.is_running screen) then quit ();
      let title =
        if !stopped then "Conversation not saved · automation stopped"
        else "Conversation not saved · automation paused"
      in
      let body =
        !status @
        [ Printf.sprintf "Session %s · turn %d · save attempt %d"
            (Par_code_recovery.short_id session_id) turn !attempts ]
        @ save_error ~interactive:true error
        @ [ "Latest messages are in memory. File changes remain on disk." ]
        @ files
      in
      match ask ~title ~body
              ~options:([ "r", "retry save"; "e", "export unsaved conversation";
                          "v", "view changes" ]
                        @ (if !stopped then [] else ["c", "stop automation and clear queue"])
                        @ ["q", "quit without saving"]) with
      | Some "r" -> ()
      | Some "e" ->
        status := [ (match export ~session_id conv with
          | Ok path -> "Exported to " ^ path
          | Error msg -> "Export failed: " ^ msg) ];
        prompt ()
      | Some "v" ->
        ignore (ask ~title:"Changes on disk" ~body:files ~options:["b", "back"]);
        prompt ()
      | Some "c" -> stop (); prompt ()
      | None when Par_code_screen.take_cancel_request screen ->
        stop (); prompt ()
      | Some "q" ->
        if ask ~title:"Discard unsaved messages and exit?"
             ~body:["Workspace changes will remain on disk."]
             ~options:["y", "discard messages"; "n", "back"] = Some "y"
        then quit () else prompt ()
      | _ -> prompt ()
    in
    prompt ()
  in
  until_saved ~write ~on_error;
  if !attempts > 0 then begin
    List.iter (Par_code_ui.render_notice ui) !status;
    Par_code_ui.render_success ui
      (if !stopped then "Conversation saved. Automation stopped."
       else "Conversation saved. Resuming.")
  end
