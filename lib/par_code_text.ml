(* par_code_text — one terminal text model for every layer.

   Display width, UTF-8 codepoint counting and user-perceived clusters used to
   live in three places that disagreed: the selection assumed every zero-width
   codepoint was one column, the markdown table guessed by UTF-8 byte length,
   and the composer stepped by codepoint. Grapheme clusters are the unit a
   user sees: [e + combining accent] is one character, a ZWJ family emoji is
   one character, and a flag is one character. *)

let is_extender (u : Uchar.t) : bool =
  match Uucp.Gc.general_category u with
  | `Mn | `Me | `Cf -> true
  | _ -> false

let is_variation_selector (u : Uchar.t) : bool =
  let c = Uchar.to_int u in
  (c >= 0xFE00 && c <= 0xFE0F) || (c >= 0xE0100 && c <= 0xE01EF)

let is_emoji_modifier (u : Uchar.t) : bool =
  let c = Uchar.to_int u in
  c >= 0x1F3FB && c <= 0x1F3FF

let is_regional_indicator (u : Uchar.t) : bool =
  let c = Uchar.to_int u in
  c >= 0x1F1E6 && c <= 0x1F1FF

let is_zwj (u : Uchar.t) : bool = Uchar.to_int u = 0x200D

(** Terminal columns for one codepoint. Combining marks, format characters
    (ZWJ) and variation selectors take none; uucp decides wide vs narrow. *)
let width_of (u : Uchar.t) : int =
  if is_regional_indicator u then 2
  else
    match Uucp.Break.tty_width_hint u with
    | w when w > 0 -> w
    | _ -> if is_extender u || is_variation_selector u then 0 else 1

(* v0.18.8: [text_width] is defined below [clusters]; a grapheme is as wide
   as its widest codepoint, so an emoji family is one 2-column glyph, a flag is
   2 columns, and [e + combining accent] is one column. *)


(** Codepoints, not bytes: "copied 7 characters" must match what the user
    sees when the text is Chinese. *)
let char_count (s : string) : int =
  Uutf.String.fold_utf_8 (fun n _ _ -> n + 1) 0 s

(** (byte start, byte end) of every user-perceived cluster, in order. The
    rules covered are the ones that actually occur in prompts and terminal
    output: combining marks, variation selectors, emoji modifiers, ZWJ
    sequences and regional-indicator pairs. *)
let utf8_len_of (u : Uchar.t) : int =
  let c = Uchar.to_int u in
  if c < 0x80 then 1 else if c < 0x800 then 2 else if c < 0x10000 then 3 else 4

(** (byte start, byte end) of every user-perceived cluster, in order. The
    rules covered are the ones that actually occur in prompts and terminal
    output: combining marks, variation selectors, emoji modifiers, ZWJ
    sequences and regional-indicator pairs. *)
let clusters (s : string) : (int * int) list =
  let cps = ref [] in
  ignore
    (Uutf.String.fold_utf_8
       (fun () off v ->
          match v with
          | `Uchar u -> cps := (off, utf8_len_of u, u) :: !cps
          | `Malformed _ -> cps := (off, 1, Uchar.of_int 0xFFFD) :: !cps)
       () s);
  let cps = List.rev !cps in
  let out = ref [] in
  let rec go current_start current_end prev_was_zwj prev_ri = function
    | [] ->
      if current_start >= 0 then out := (current_start, current_end) :: !out
    | (off, len, u) :: rest ->
      let joins =
        current_start >= 0
        && (is_extender u || is_variation_selector u || is_emoji_modifier u
            || is_zwj u || prev_was_zwj
            || (is_regional_indicator u && prev_ri))
      in
      if joins then go current_start (off + len) (is_zwj u) false rest
      else begin
        if current_start >= 0 then out := (current_start, current_end) :: !out;
        go off (off + len) (is_zwj u) (is_regional_indicator u) rest
      end
  in
  go (-1) (-1) false false cps;
  List.rev !out

(** Byte offset where the cluster ending at [i] starts. [i] is clamped to the
    string; a malformed byte is its own unit. *)
let cluster_before (s : string) (i : int) : int =
  let i = min (max 0 i) (String.length s) in
  if i = 0 then 0
  else
    match clusters (String.sub s 0 i) with
    | [] -> 0
    | l -> fst (List.nth l (List.length l - 1))

(** Byte offset just past the cluster starting at [i]. *)
let cluster_after (s : string) (i : int) : int =
  let n = String.length s in
  let i = min (max 0 i) n in
  if i = n then n
  else
    match
      List.find_opt (fun (a, _) -> a = i) (clusters s)
    with
    | Some (_, b) -> min b n
    | None ->
      (* [i] landed inside a cluster (a caller gave a codepoint boundary):
         finish that cluster. *)
      (match List.find_opt (fun (a, b) -> a < i && i < b) (clusters s) with
       | Some (_, b) -> b
       | None -> i + 1)

(** Start of the cluster that contains [i], or [i] itself when it is already
    a cluster boundary. This is where a cursor may sit. *)
let cluster_start_at (s : string) (i : int) : int =
  let i = min (max 0 i) (String.length s) in
  if i = 0 || i = String.length s then i
  else
    let cs = clusters s in
    if List.exists (fun (a, _) -> a = i) cs then i
    else
      match List.find_opt (fun (a, b) -> a < i && i < b) cs with
      | Some (a, _) -> a
      | None -> i

let text_width (s : string) : int =
  let cluster_width (a, b) =
    let sub = String.sub s a (b - a) in
    let w = ref 0 in
    let folder () _ (v : [ `Malformed of string | `Uchar of Uchar.t ]) =
      match v with
      | `Malformed _ -> w := max !w 1
      | `Uchar u -> w := max !w (width_of u)
    in
    ignore (Uutf.String.fold_utf_8 folder () sub);
    !w
  in
  List.fold_left (fun acc c -> acc + cluster_width c) 0 (clusters s)

(* -- HTTP header hygiene -------------------------------------------------- *)

(* Header names and values are written into a request literally
   (["name: value\\r\\n"]), so a value carrying CR/LF would split it and inject
   extra headers. *)
let header_has_control_char s =
  let n = String.length s in
  let rec go i =
    if i >= n then false
    else
      let c = Char.code s.[i] in
      (c < 0x20 || c = 0x7f) || go (i + 1)
  in
  go 0

let validate_header_pairs pairs =
  List.fold_left
    (fun acc (name, value) ->
      match acc with
      | Error _ -> acc
      | Ok () ->
        let name = String.trim name in
        if name = "" then Error "header name must not be empty"
        else if header_has_control_char name then
          Error
            (Printf.sprintf "header name %S must not contain control characters"
               name)
        else if header_has_control_char value then
          Error
            (Printf.sprintf
               "value of header %S must not contain control characters" name)
        else Ok ())
    (Ok ()) pairs

(** Drop the pairs that would be unsafe to send, and trim names. Used where
    headers may come from a hand-edited config file. *)
let safe_header_pairs pairs =
  List.filter_map
    (fun (name, value) ->
      let name = String.trim name in
      if name = "" || header_has_control_char name
         || header_has_control_char value
      then None
      else Some (name, value))
    pairs
