module Snapshot = Par_code_snapshot
module Screen = Par_code_screen

let description (action, file) =
  let label = match action with
    | Snapshot.Overwrite -> "Overwrite"
    | Restore -> "Restore"
    | Remove -> "Remove"
  in
  let display = if String.exists (fun c -> Char.code c < 32) file
    then Printf.sprintf "%S" file else file in
  Printf.sprintf "%-10s %s" label display

let run ~report ~screen ~ui ~workspace ~index ~path =
  let ( let* ) = Result.bind in
  let review () =
    let* plan = Snapshot.preview ~root:(Sys.getcwd ()) ~index in
    let narrow file =
      (* Admission canonicalizes links. Select the original name so a link
         cannot silently select its target instead. *)
      let* _ = Par_code_workspace.admit_file workspace file in
      Snapshot.select_file plan file
    in
    let* plan = match path with None -> Ok plan | Some file -> narrow file in
    let rec confirm (p : Snapshot.preview) =
      let files = List.map (fun ((_, file) as change) ->
        let later = Par_code_turn_report.changed_later report p.target.sha file in
        description change ^ if later then "  [changed after turn]" else "") p.changes in
      let options = [ "y", "restore"; "n", "cancel" ] @
        (if List.length files > 1 then ["f", "one file"] else []) in
      let body =
        ["Manual edits since this snapshot may be lost.";
         "A protection snapshot must succeed before restore."] @ files in
      let title = Printf.sprintf "Undo to %s (%d file%s)?"
          (String.sub p.target.sha 0 8) (List.length files) (if List.length files = 1 then "" else "s") in
      match Screen.ask screen ~title ~body ~options with
      | Some "y" -> Snapshot.apply p
      | Some "f" ->
        let choices = List.combine files (List.map snd p.changes) in
        (match Screen.pick screen ~title:"Restore one file" ~items:files ~initial:0 () with
         | None -> Ok "Undo cancelled"
         | Some label -> let* file = narrow (List.assoc label choices) in confirm file)
      | _ -> Ok "Undo cancelled"
    in
    if plan.changes = [] then Ok "No changes to undo" else confirm plan
  in
  match (try review () with
    | Sys_error e -> Error e
    | Unix.Unix_error (e, _, _) -> Error (Unix.error_message e)) with
  | Error e -> Par_code_ui.render_error ui ("[undo] " ^ e)
  | Ok msg -> Par_code_ui.render_notice ui msg
