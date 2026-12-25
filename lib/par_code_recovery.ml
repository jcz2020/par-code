open Par.Types

type action =
  | Continue
  | Restore_only
  | Discard
  | Hide

type action_span = {
  action : action;
  start_col : int;
  end_col : int;
}

type banner = {
  text : string;
  spans : action_span list;
}

let stale_after_seconds = 7. *. 24. *. 60. *. 60.

let short_id id =
  let len = min 8 (String.length id) in
  if len = 0 then "?" else String.sub id 0 len

let age_label ~now updated_at =
  let age = max 0. (now -. updated_at) in
  if age < 60. then "<1m old"
  else if age < 3600. then Printf.sprintf "%dm old" (int_of_float (age /. 60.))
  else if age < 86400. then
    Printf.sprintf "%dh old" (int_of_float (age /. 3600.))
  else Printf.sprintf "%dd old" (int_of_float (age /. 86400.))

let is_stale ~now (info : orphaned_invoke_info) =
  now -. info.updated_at >= stale_after_seconds

let status_label = function
  | Interrupted -> "interrupted"
  | Awaiting_approval _ -> "approval waiting"

let action_label = function
  | Continue -> "[Continue]"
  | Restore_only -> "[Restore]"
  | Discard -> "[Discard]"
  | Hide -> "[Hide]"

let action_command = function
  | Continue -> Some "/resume"
  | Restore_only -> Some "/resume restore"
  | Discard -> Some "/resume discard"
  | Hide -> None

let build_spans prefix actions =
  let rec loop offset first acc = function
    | [] -> List.rev acc
    | action :: rest ->
      let start_col = if first then offset else offset + 2 in
      let end_col = start_col + Par_code_text.text_width (action_label action) in
      loop end_col false ({ action; start_col; end_col } :: acc) rest
  in
  loop (Par_code_text.text_width prefix) true [] actions

let run_detail ~now (info : orphaned_invoke_info) =
  let stale = if is_stale ~now info then " | stale" else "" in
  Printf.sprintf " run %s | session %s | %s%s | ~%dk ctx"
    (short_id info.invoke_id) (short_id info.session_id) (age_label ~now info.updated_at) stale
    (info.estimated_context_tokens / 1000)

let summary ~now (orphans : orphaned_invoke_info list) =
  match orphans with
  | [ info ] ->
    Printf.sprintf "%s%s" (status_label info.status) (run_detail ~now info)
  | infos ->
    let stale = List.length (List.filter (is_stale ~now) infos) in
    let approvals =
      List.fold_left
        (fun n (info : orphaned_invoke_info) ->
          match info.status with Interrupted -> n | Awaiting_approval _ -> n + 1)
        0 infos
    in
    Printf.sprintf "%d runs%s%s"
      (List.length infos)
      (if stale = 0 then "" else Printf.sprintf " | %d stale" stale)
      (if approvals = 0 then "" else Printf.sprintf " | %d approval" approvals)

let actions_for ~restore_available orphans =
  let interrupted =
    List.exists
      (fun (info : orphaned_invoke_info) -> info.status = Interrupted)
      orphans
  in
  (if interrupted then
     [ Continue ] @ (if restore_available then [ Restore_only ] else [])
   else [])
  @ [ Discard; Hide ]

let render_banner ~now ~width ~orphans ~restore_available =
  let actions = actions_for ~restore_available orphans in
  let prefix =
    Printf.sprintf " ! Recovery | %s | " (summary ~now orphans)
  in
  let labels = List.map action_label actions in
  let full_tail = String.concat "  " labels in
  let full_text = prefix ^ full_tail in
  if Par_code_text.text_width full_text <= width then
    { text = full_text; spans = build_spans prefix actions }
  else
    let candidates =
      [ " Recovery | " ^ summary ~now orphans ] @
      (match orphans with
       | [info] ->
         let pair = Printf.sprintf "run %s | session %s"
             (short_id info.invoke_id) (short_id info.session_id) in
         [ " Recovery | " ^ status_label info.status ^ " " ^ pair;
           " Recovery | " ^ pair; " " ^ pair ]
       | _ -> [ Printf.sprintf " Recovery | %d runs | /resume list" (List.length orphans) ])
      @ [ Printf.sprintf " Recovery | %d pending" (List.length orphans);
          " /resume list"; " Recovery" ]
    in
    let text = List.find_opt (fun line -> Par_code_text.text_width line <= width)
        candidates |> Option.value ~default:"" in
    { text; spans = [] }

(* Keep each command intact on narrow screens. The list view always exposes
   the full set of operations, including the scope of discard. *)
let guidance ~width ~orphans ~restore_available =
  let available = actions_for ~restore_available orphans in
  let multi = List.length orphans > 1 in
  let hint command meaning =
    let long = command ^ " (" ^ meaning ^ ")" in
    if String.length long < width then long else command
  in
  let commands =
    (if List.mem Continue available then
       [hint "/resume" (if multi then "pick" else "continue")] else [])
    @ (if List.mem Restore_only available then [hint "/resume restore" "end task"] else [])
    @ ["/resume hide"; "/resume list"]
  in
  let rec pack acc line = function
    | [] -> List.rev (if line = "" then acc else line :: acc)
    | command :: rest ->
      let joined = line ^ (if line = "" then " " else "   ") ^ command in
      if String.length joined <= width then pack acc joined rest
      else if line = "" then pack acc "" rest
      else pack (line :: acc) "" (command :: rest)
  in
  if orphans = [] then [] else pack [] "" commands

let banner ~now ~width ~orphans ~restore_available =
  if orphans = [] then None
  else Some (render_banner ~now ~width ~orphans ~restore_available)

let picker_items ~now orphans =
  List.map
    (fun (info : orphaned_invoke_info) ->
       let choices = match info.status with
         | Interrupted -> "continue/restore"
         | Awaiting_approval _ -> "approval waiting"
       in
       Printf.sprintf "run %s  session %s  %s%s  %s  ~%dk ctx  %s  %s"
         (short_id info.invoke_id) (short_id info.session_id)
         (age_label ~now info.updated_at)
         (if is_stale ~now info then " stale" else "") choices
         (info.estimated_context_tokens / 1000) info.agent_id info.invoke_id)
    orphans

let resolve ~prefix orphans : (orphaned_invoke_info, string) result =
  let matches = List.filter (fun (info : orphaned_invoke_info) ->
    String.starts_with ~prefix info.invoke_id) orphans in
  match matches with
  | [] -> Error "Unknown run. Use /resume list to see available runs."
  | [ {status = Interrupted; _} as info ] -> Ok info
  | [ _ ] -> Error "This run is waiting for approval."
  | _ -> Error "Ambiguous run ID. Enter more characters or use /resume list."

let discard_details ~now orphans =
  [ Printf.sprintf "All %d pending runs in this workspace" (List.length orphans);
    "This deletes their recovery checkpoints, pending approvals and leases.";
    "Saved history stays intact. Workspace changes will not be undone." ]
  @ List.map (fun (info : orphaned_invoke_info) ->
      Printf.sprintf "run %s  session %s  %s" info.invoke_id
        (short_id info.session_id) (age_label ~now info.updated_at)) orphans

let discard_all orphans ~forget =
  List.fold_left
    (fun (remaining_rev, failures_rev) ((info : orphaned_invoke_info) as orphan) ->
      match forget info.invoke_id with
      | Ok () -> (remaining_rev, failures_rev)
      | Error msg ->
        (orphan :: remaining_rev, (info.invoke_id, msg) :: failures_rev))
    ([], []) orphans
  |> fun (remaining, failures) -> (List.rev remaining, List.rev failures)
