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
      if not first then begin
        let sep = "  " in
        let start_col = offset + Par_code_text.text_width sep in
        let label = action_label action in
        let end_col = start_col + Par_code_text.text_width label in
        loop end_col false
          ({ action; start_col; end_col } :: acc) rest
      end else begin
        let label = action_label action in
        let end_col = Par_code_text.text_width label in
        loop end_col false
          ({ action; start_col = 0; end_col } :: acc) rest
      end
  in
  loop (Par_code_text.text_width prefix) true [] actions

let run_detail ~now (info : orphaned_invoke_info) =
  let stale = if is_stale ~now info then " | stale" else "" in
  Printf.sprintf " | %s | %s%s | ~%dk ctx"
    (short_id info.invoke_id) (age_label ~now info.updated_at) stale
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
    let compact =
      Printf.sprintf " ! Recovery | %d run(s) | /resume | Esc hide"
        (List.length orphans)
    in
    let text =
      if width <= 0 then ""
      else if Par_code_text.text_width compact <= width then compact
      else String.sub compact 0 width
    in
    { text; spans = [] }

let banner ~now ~width ~orphans ~restore_available =
  if orphans = [] then None
  else Some (render_banner ~now ~width ~orphans ~restore_available)

let picker_items ~now orphans =
  List.map
    (fun (info : orphaned_invoke_info) ->
      Printf.sprintf "%-8s  %-15s  %s%s  ~%dk ctx  agent %s  %s"
        (short_id info.invoke_id) (status_label info.status)
        (age_label ~now info.updated_at)
        (if is_stale ~now info then " stale" else "")
        (info.estimated_context_tokens / 1000) info.agent_id
        info.invoke_id)
    orphans

let discard_all orphans ~forget =
  List.fold_left
    (fun (remaining_rev, failures_rev) ((info : orphaned_invoke_info) as orphan) ->
      match forget info.invoke_id with
      | Ok () -> (remaining_rev, failures_rev)
      | Error msg ->
        (orphan :: remaining_rev, (info.invoke_id, msg) :: failures_rev))
    ([], []) orphans
  |> fun (remaining, failures) -> (List.rev remaining, List.rev failures)
