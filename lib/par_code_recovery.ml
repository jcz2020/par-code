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

let short_id id =
  let len = min 8 (String.length id) in
  if len = 0 then "?" else String.sub id 0 len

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

let orphan_count_text n =
  if n = 1 then "1 interrupted run"
  else Printf.sprintf "%d interrupted runs" n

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

let render_banner ~width ~orphans ~restore_available =
  let count = List.length orphans in
  let actions =
    [ Continue; Restore_only; Discard; Hide ]
    |> List.filter (fun action ->
           action <> Restore_only || restore_available)
  in
  let run_detail =
    match orphans with
    | [ (id, agent) ] ->
      Printf.sprintf " | %s (agent %s)" (short_id id) agent
    | _ -> ""
  in
  let prefix =
    Printf.sprintf " ! Recovery | %s%s | " (orphan_count_text count) run_detail
  in
  let labels = List.map action_label actions in
  let full_tail = String.concat "  " labels in
  let full_text = prefix ^ full_tail in
  if Par_code_text.text_width full_text <= width then
    { text = full_text; spans = build_spans prefix actions }
  else
    let compact =
      Printf.sprintf " ! Recovery | %s | /resume | Esc hide"
        (if count = 1 then "1 run" else Printf.sprintf "%d runs" count)
    in
    let text =
      if width <= 0 then ""
      else if Par_code_text.text_width compact <= width then compact
      else String.sub compact 0 width
    in
    { text; spans = [] }

let banner ~width ~orphans ~restore_available =
  if orphans = [] then None
  else Some (render_banner ~width ~orphans ~restore_available)

let picker_items orphans =
  List.map
    (fun (id, agent) ->
      Printf.sprintf "%-8s  agent %s  %s" (short_id id) agent id)
    orphans

let discard_all orphans ~forget =
  List.fold_left
    (fun (remaining_rev, failures_rev) ((id, _) as orphan) ->
      match forget id with
      | Ok () -> (remaining_rev, failures_rev)
      | Error msg ->
        (orphan :: remaining_rev, (id, msg) :: failures_rev))
    ([], []) orphans
  |> fun (remaining, failures) -> (List.rev remaining, List.rev failures)
