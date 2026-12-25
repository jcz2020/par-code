(* par_code_context.ml — Budgeted context injection for long-session continuity.
 *
 * Token estimation (CJK-aware heuristic) and conversation compaction: when the
 * conversation exceeds the token budget, older messages are replaced with a
 * checkpoint summary while the most recent messages are kept verbatim.
 *
 * v0.19.0: compaction produces a *copy* for the model. The host persists the
 * full conversation and merges the new tail back after the turn, so the
 * archive never loses the messages that were compacted away.
 *
 * No tokenizer dependency — the heuristic is deliberately conservative
 * (compacts early), counts non-ASCII codepoints at 2 tokens, and callers add
 * the instruction/tool-schema overhead sent with every request. *)

open Par.Types

(* -------------------------------------------------------------------------- *)
(* Token estimation                                                          *)
(* -------------------------------------------------------------------------- *)

let text_token_estimate (s : string) : int =
  let ascii = ref 0 and non_ascii = ref 0 in
  Uutf.String.fold_utf_8
    (fun () _ v ->
       match v with
       | `Uchar u ->
         if Uchar.to_int u < 0x80 then incr ascii else incr non_ascii
       | `Malformed _ -> incr non_ascii)
    () s;
  ((!ascii + 3) / 4) + (!non_ascii * 2)

let block_token_estimate (block : content_block) : int =
  match block with
  | Text_block { text; _ } ->
    text_token_estimate text
  | Tool_use_block { id; name; arguments; _ } ->
    text_token_estimate (id ^ name ^ Yojson.Safe.to_string arguments)
  | Tool_result_block { tool_use_id; content; _ } ->
    text_token_estimate (tool_use_id ^ content)
  | Image_block { data; _ } ->
    (String.length data + 3) / 4
  | Reasoning_block { text; _ } ->
    text_token_estimate text
  | Redacted_reasoning_block { data; _ } ->
    text_token_estimate data

let message_token_estimate (msg : message) : int =
  let blocks =
    List.fold_left
      (fun acc blk -> acc + block_token_estimate blk)
      0 msg.content_blocks
  in
  let tools =
    match msg.tool_calls with
    | None -> 0
    | Some calls ->
      List.fold_left
        (fun acc (tc : tool_call) ->
           acc
           + text_token_estimate tc.id
           + text_token_estimate tc.name
           + text_token_estimate (Yojson.Safe.to_string tc.arguments))
        0 calls
  in
  blocks + tools

let token_estimate ?(overhead_tokens = 0) (conv : conversation) : int =
  let total =
    List.fold_left
      (fun acc msg -> acc + message_token_estimate msg)
      0 conv.messages
  in
  total + max 0 overhead_tokens

let tool_descriptor_token_estimate (td : tool_descriptor) : int =
  text_token_estimate td.name
  + text_token_estimate td.description
  + text_token_estimate (Yojson.Safe.to_string td.input_schema)
  + (match td.output_schema with
     | Some schema -> text_token_estimate (Yojson.Safe.to_string schema)
     | None -> 0)
  + 8

(* The system prompt and every tool schema are resent on every request. *)
let request_overhead_tokens ~(system_prompt : string)
    ~(tools : tool_descriptor list) : int =
  text_token_estimate system_prompt
  + List.fold_left
      (fun acc td -> acc + tool_descriptor_token_estimate td)
      0 tools
  + 16

(* #74: when compaction runs before any checkpoint exists, keep some of the
   discarded context in the summary instead of only "Session in progress". *)
let take_first_chars n s =
  if n <= 0 then ""
  else begin
    let buf = Buffer.create (min (String.length s) (n * 2)) in
    let taken = ref 0 in
    Uutf.String.fold_utf_8
      (fun () _ v ->
         if !taken < n then begin
           (match v with
            | `Uchar u -> Uutf.Buffer.add_utf_8 buf u
            | `Malformed _ -> Buffer.add_char buf '?');
           incr taken
         end)
      () s;
    let prefix = Buffer.contents buf in
    if Par_code_text.char_count s > n then prefix ^ "..." else prefix
  end

let message_text (msg : message) : string =
  msg.content_blocks
  |> List.filter_map (function
       | Text_block { text; _ } ->
         let text = String.trim text in
         if text = "" then None else Some text
       | _ -> None)
  |> String.concat "\n"

let fallback_summary (conv : conversation) : string =
  let user_texts =
    List.filter_map
      (fun msg ->
         if msg.role = User then
           let text = message_text msg in
           if text = "" then None else Some text
         else None)
      conv.messages
  in
  match user_texts with
  | [] -> "Session in progress (no checkpoint yet)."
  | first :: rest ->
    let last = List.fold_left (fun _ x -> x) first rest in
    let first_short = take_first_chars 240 first in
    if first = last then
      Printf.sprintf
        "Session in progress (no checkpoint yet).\nOriginal user request: %s"
        first_short
    else
      Printf.sprintf
        "Session in progress (no checkpoint yet).\nOriginal user request: %s\nLatest user request: %s"
        first_short (take_first_chars 240 last)

(* -------------------------------------------------------------------------- *)
(* List helpers                                                              *)
(* -------------------------------------------------------------------------- *)

let take_last lst n =
  let len = List.length lst in
  if n >= len then lst
  else
    let rec drop_n xs k =
      match xs with
      | [] -> []
      | _ when k <= 0 -> xs
      | _ :: rest -> drop_n rest (k - 1)
    in
    drop_n lst (len - n)

(* -------------------------------------------------------------------------- *)
(* Conversation compaction                                                   *)
(* -------------------------------------------------------------------------- *)

let make_summary_message (summary : string) : message =
  { role = System;
    content_blocks = [ Text_block {
      text = "[Session context summary]\n" ^ summary;
      cache_control = None } ];
    tool_calls = None;
    tool_call_id = None;
    name = None }

let summary_message = make_summary_message

let compact (conv : conversation) ~budget_tokens ?(overhead_tokens = 0) ~summary
    ?(keep_recent = 8) () : conversation =
  let estimated = token_estimate ~overhead_tokens conv in
  if estimated <= budget_tokens then
    conv
  else
    let msgs = conv.messages in
    let len = List.length msgs in
    if len <= keep_recent + 1 then
      conv
    else
      let first = List.hd msgs in
      let rest = List.tl msgs in
      let recent = take_last rest keep_recent in
      (* Strip leading orphan Tool messages: if the cut lands between an
         Assistant carrying tool_calls and its following Tool results, those
         Tool messages reference an announcing assistant that was discarded.
         Dropping stale tool results is safe — they sit in the discarded-
         history region semantically; extending the tail backward would
         re-grow the payload past budget. An Assistant inside the tail can
         never have its results orphaned because results always follow their
         assistant and only the HEAD side is cut, so leading-Tool handling
         is the complete fix. *)
      let announced_ids =
        List.fold_left (fun acc m ->
          match m.tool_calls with
          | Some tcs ->
            List.fold_left (fun a (tc : tool_call) -> tc.id :: a) acc tcs
          | None -> acc
        ) [] recent
      in
      let rec strip_orphans = function
        | m :: rest when m.role = Tool &&
            (match m.tool_call_id with
             | Some id -> not (List.mem id announced_ids)
             | None -> false) ->
          strip_orphans rest
        | msgs -> msgs
      in
      let recent = strip_orphans recent in
      let summary_msg = make_summary_message summary in
      { conv with messages = first :: summary_msg :: recent }

(** Record that compaction happened without touching the history. The
    summary is appended to the full conversation so a later reader can see
    why a later turn's context differed from the archive. *)
let with_summary (conv : conversation) ~(summary : string) : conversation =
  { conv with messages = conv.messages @ [ make_summary_message summary ] }

let rec drop n xs =
  if n <= 0 then xs
  else match xs with [] -> [] | _ :: rest -> drop (n - 1) rest

let message_shape (m : message) =
  ( m.role,
    m.tool_call_id,
    Option.map List.length m.tool_calls,
    List.length m.content_blocks )

let rec list_prefix_shape xs ys =
  match xs with
  | [] -> true
  | m :: rest ->
    (match ys with
     | n :: tail -> message_shape m = message_shape n && list_prefix_shape rest tail
     | [] -> false)

(** [merge_after_compaction ~strict ~full ~compacted ~returned] appends the
    messages the engine added after the compacted input to the full
    conversation. The compacted prefix (including its summary) is deliberately
    not copied: the archive keeps the original history plus a v0.19.0 summary
    entry. [strict] compares the prefix by shape (role, tool-call count, block
    count) because the engine decorates system text with tool docs before a
    turn; it still refuses a conversation that does not start with the
    compacted messages. *)
let merge_after_compaction ~(strict : bool) ~(full : conversation)
    ~(compacted : conversation) ~(returned : conversation) : conversation =
  let kept = List.length compacted.messages in
  if kept <= 0 || List.length returned.messages < kept then
    { full with metadata = returned.metadata }
  else if strict && not (list_prefix_shape compacted.messages returned.messages) then
    { full with metadata = returned.metadata }
  else
    let delta = drop kept returned.messages in
    { returned with messages = full.messages @ delta }

(* An interrupted invocation can contain just the compact model input.
   Rebuild that prefix against the archive before consuming the checkpoint.
   Keep the original archive out of the model request. *)
let recovery_merge ~(load : unit -> (conversation option, string) result)
    (checkpoint : conversation) : (conversation -> conversation, string) result =
  let marker = "[Session context summary]\n" in
  match checkpoint.messages with
  | _ :: { role = System; content_blocks = [Text_block { text; _ }]; _ } :: _
    when String.starts_with ~prefix:marker text ->
    let summary = String.sub text (String.length marker)
        (String.length text - String.length marker) in
    (match load () with
     | Error msg -> Error msg
     | Ok None -> Error "Cannot find the full history for this compacted run."
     | Ok (Some saved) ->
       let compacted = compact saved ~budget_tokens:0 ~summary () in
       if not (list_prefix_shape compacted.messages checkpoint.messages) then
         Error "Saved history no longer matches this checkpoint. Recovery paused."
       else
         let full = with_summary saved ~summary in
         Ok (fun returned -> merge_after_compaction ~strict:true ~full ~compacted ~returned))
  | _ -> Ok Fun.id
