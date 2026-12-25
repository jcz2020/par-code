(* A display cursor over the conversation already loaded by the runtime.
   No model, storage or input-history hooks run on this path. *)
open Par.Types
module Ui = Par_code_ui

type t = {
  sid : string;
  total : int;
  omitted : int;
  mutable older : message list;
  mutable fragment : (message_role * string * int) option;
}

let create ~sid ~omitted messages =
  { sid; total = List.length messages; omitted;
    older = List.rev messages; fragment = None }

let has_more t = Option.is_some t.fragment || t.older <> []

let label t =
  Printf.sprintf "History %s · %d messages loaded%s%s"
    (Par_code_recovery.short_id t.sid) t.total
    (if t.omitted > 0 then Printf.sprintf " · %d tool/system omitted" t.omitted else "")
    (if has_more t then " · PgUp" else "")

let body (m : message) =
  match m.role with
  | System | Tool -> ""
  | User | Assistant ->
    let blocks = List.filter_map (function
        | Text_block { text; _ } -> Some text
        | Image_block { media_type; _ } -> Some ("[image " ^ media_type ^ "]")
        | Tool_use_block _ | Tool_result_block _ | Reasoning_block _
        | Redacted_reasoning_block _ -> None) m.content_blocks in
    match blocks with [text] -> text | _ -> String.concat "" blocks

let image role text =
  let name, fg = match role with
    | User -> "You", Ui.Green
    | Assistant -> "par", Ui.Cyan
    | System | Tool -> assert false
  in
  Ui.hcat [Ui.text ~style:(Ui.style ~fg ~bold:true ()) (name ^ " › "); Ui.text text]

(* A single long answer can be larger than all other messages. Split at
   newline boundaries where possible, keeping the newest end visible. *)
let chunk_start text stop =
  let floor = max 0 (stop - 16384) in
  let rec scan i lines last_break =
    if i < floor then
      if floor = 0 then 0
      else if last_break > 0 then last_break
      else
        let start = ref floor in
        while !start < stop && Char.code text.[!start] land 0xc0 = 0x80 do
          incr start
        done;
        !start
    else if text.[i] = '\n' then
      if lines >= 127 then i + 1 else scan (i - 1) (lines + 1) (i + 1)
    else scan (i - 1) lines last_break
  in
  scan (stop - 2) 0 0

let page ?(all = false) ~limit t =
  let rec take left bytes images =
    if not all && (left <= 0 || bytes >= 32768) then images
    else match t.fragment, t.older with
    | None, [] -> images
    | None, msg :: rest ->
      t.older <- rest;
      let text = body msg in
      if String.trim text <> "" then
        t.fragment <- Some (msg.role, text, String.length text);
      take left bytes images
    | Some (role, text, stop), _ ->
      let start = chunk_start text stop in
      t.fragment <- (if start = 0 then None else
        Some (role, text, if text.[start - 1] = '\n' then start - 1 else start));
      let part = String.sub text start (stop - start) in
      let row = if start = 0 then image role part else Ui.text part in
      take (left - 1) (bytes + String.length part) (row :: images)
  in
  take (max 1 limit) 0 []
