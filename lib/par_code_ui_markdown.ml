(* par_code_ui_markdown.ml — Streaming markdown to ANSI renderer.
 *
 * Consumes incremental text chunks (e.g., from an LLM token stream) and
 * produces ANSI-styled strings. Line-based: incomplete markdown constructs
 * are buffered, and only complete lines are emitted per [push].
 *
 * Round-trip property: chunked input produces identical output to whole
 * input. This holds because state carries only [ctx] (code-block flag)
 * and the partial current line; each complete line is rendered
 * independently given [ctx]; [flush] renders the trailing partial
 * identically to a final line emitted by [push].
 *
 * No external dependencies (stdlib only). No regex lib. *)

(* -------------------------------------------------------------------------- *)
(* ANSI escape sequences                                                      *)
(* -------------------------------------------------------------------------- *)

let esc = "\027"

let reset = esc ^ "[0m"
let ansi_bold = esc ^ "[1m"
let ansi_dim = esc ^ "[2m"
let ansi_italic = esc ^ "[3m"
let ansi_underline = esc ^ "[4m"
let ansi_cyan = esc ^ "[36m"
let ansi_reset = esc ^ "[0m"

let wrap_bold s = ansi_bold ^ s ^ reset
let wrap_italic s = ansi_italic ^ s ^ reset
(* v0.18.3 visual pass: inline code used reverse+dim, which painted a grey
   block around every identifier on the line. Cyan reads as code and keeps
   the sentence flow. *)
let wrap_inline_code s = ansi_cyan ^ s ^ reset
(* v0.15.1 visual pass: code is grouped by a left bar instead of being dimmed
   (dim made long code hard to read on a phone and collided with tool lines). *)
let code_bar = "  " ^ ansi_dim ^ "│" ^ reset ^ " "
let wrap_code_line ?(lang = "") s =
  code_bar ^ Par_code_syntax.highlight_line ~lang s

(* v0.15.1 visual pass: a code block is a box with its language on the top
   border and a corner on the bottom one, so it reads as one object instead of
   a run of indented lines. *)
let wrap_code_top (lang : string) =
  let label =
    if String.trim lang = "" then ""
    else " " ^ ansi_bold ^ ansi_cyan ^ String.trim lang ^ reset ^ ansi_dim ^ " "
  in
  ansi_dim ^ ("  ╭─" ^ label) ^ reset

let wrap_code_bottom = ansi_dim ^ "  ╰─" ^ reset
let wrap_heading ?(level = 1) s =
  let bar = if level = 1 then ansi_cyan ^ "▌" ^ reset ^ ansi_bold ^ " " else "" in
  bar ^ ansi_bold ^ ansi_cyan ^ s ^ reset
let wrap_link_text s = ansi_underline ^ s ^ reset
let wrap_link_url s = ansi_dim ^ s ^ reset

(* -------------------------------------------------------------------------- *)
(* String helpers (no regex lib)                                              *)
(* -------------------------------------------------------------------------- *)

let starts_with s prefix =
  let plen = String.length prefix in
  String.length s >= plen && String.sub s 0 plen = prefix

(* Find next occurrence of [sub] in [s] starting at [from]. O(n*m) but fine
   for typical LLM line lengths (hundreds of chars). *)
let index_of_substring ~from s sub =
  let slen = String.length s in
  let sublen = String.length sub in
  if sublen = 0 then Some from
  else if from + sublen > slen then None
  else begin
    let rec loop i =
      if i + sublen > slen then None
      else if String.sub s i sublen = sub then Some i
      else loop (i + 1)
    in
    loop from
  end

let is_space c = c = ' ' || c = '\t' || c = '\n' || c = '\r'

let is_alnum c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')

(* -------------------------------------------------------------------------- *)
(* State                                                                      *)
(* -------------------------------------------------------------------------- *)

type ctx =
  | Normal
  | InCodeBlock of { lang : string }

type state = {
  ctx : ctx;
  line_buf : string;
  table : string list;
}

let initial : state = { ctx = Normal; line_buf = ""; table = [] }

let reset () = ()

(* -------------------------------------------------------------------------- *)
(* Inline parser                                                              *)
(*                                                                            *)
(* Single-pass scanner over a complete line. Recognizes (no nesting):        *)
(*   - `code`                                                                 *)
(*   - **bold** / __bold__                                                    *)
(*   - *italic* / _italic_  (skips mid-word markers to avoid false positives) *)
(*   - [text](url)                                                            *)
(* Unmatched markers emit literally.                                         *)
(* -------------------------------------------------------------------------- *)

(* Try to parse [text](url) starting at position [i] (which is '[').
   Returns Some (text, url, next_pos) if matched. *)
let try_parse_link line i =
  let len = String.length line in
  if i >= len || line.[i] <> '[' then None
  else
    match String.index_from_opt line (i + 1) ']' with
    | None -> None
    | Some close_bracket ->
      let text = String.sub line (i + 1) (close_bracket - i - 1) in
      let after_bracket = close_bracket + 1 in
      if after_bracket >= len || line.[after_bracket] <> '(' then None
      else
        match String.index_from_opt line (after_bracket + 1) ')' with
        | None -> None
        | Some close_paren ->
          let url = String.sub line (after_bracket + 1)
                      (close_paren - after_bracket - 1) in
          Some (text, url, close_paren + 1)

let parse_inline line =
  let len = String.length line in
  let out = Buffer.create (len * 2 + 16) in
  let pos = ref 0 in
  while !pos < len do
    let i = !pos in
    let c = line.[i] in
    if c = '`' then begin
      match String.index_from_opt line (i + 1) '`' with
      | Some close_pos ->
        let code = String.sub line (i + 1) (close_pos - i - 1) in
        Buffer.add_string out (wrap_inline_code code);
        pos := close_pos + 1
      | None ->
        Buffer.add_char out c;
        pos := i + 1
    end
    else if c = '*' && i + 1 < len && line.[i + 1] = '*' then begin
      match index_of_substring ~from:(i + 2) line "**" with
      | Some close_pos ->
        let inner = String.sub line (i + 2) (close_pos - i - 2) in
        Buffer.add_string out (wrap_bold inner);
        pos := close_pos + 2
      | None ->
        Buffer.add_string out "**";
        pos := i + 2
    end
    else if c = '_' && i + 1 < len && line.[i + 1] = '_' then begin
      match index_of_substring ~from:(i + 2) line "__" with
      | Some close_pos ->
        let inner = String.sub line (i + 2) (close_pos - i - 2) in
        Buffer.add_string out (wrap_bold inner);
        pos := close_pos + 2
      | None ->
        Buffer.add_string out "__";
        pos := i + 2
    end
    else if (c = '*' || c = '_')
            && i + 1 < len
            && not (is_space line.[i + 1])
            && (c = '*' || i = 0 || not (is_alnum line.[i - 1])) then begin
      (* Italic single marker. Asymmetric rule: '_' requires preceding
         char to be non-alphanumeric (otherwise snake_case_var matches);
         '*' only requires non-whitespace after. *)
      match String.index_from_opt line (i + 1) c with
      | Some close_pos ->
        let inner = String.sub line (i + 1) (close_pos - i - 1) in
        if String.length inner > 0 && not (is_space inner.[0]) then begin
          Buffer.add_string out (wrap_italic inner);
          pos := close_pos + 1
        end else begin
          Buffer.add_char out c;
          pos := i + 1
        end
      | None ->
        Buffer.add_char out c;
        pos := i + 1
    end
    else if c = '[' then begin
      match try_parse_link line i with
      | Some (text, url, next) ->
        Buffer.add_string out (wrap_link_text text);
        Buffer.add_string out " (";
        Buffer.add_string out (wrap_link_url url);
        Buffer.add_char out ')';
        pos := next
      | None ->
        Buffer.add_char out '[';
        pos := i + 1
    end
    else begin
      Buffer.add_char out c;
      pos := i + 1
    end
  done;
  Buffer.contents out

(* -------------------------------------------------------------------------- *)
(* Line classification                                                        *)
(* -------------------------------------------------------------------------- *)

let try_heading line =
  let len = String.length line in
  if len = 0 || line.[0] <> '#' then None
  else begin
    let level = ref 0 in
    while !level < len && line.[!level] = '#' do incr level done;
    if !level > 6 then None
    else if !level = len then Some (!level, "")
    else if line.[!level] = ' ' then
      Some (!level, String.sub line (!level + 1) (len - !level - 1))
    else None
  end

let try_code_fence line =
  if starts_with line "```" then
    let rest = String.sub line 3 (String.length line - 3) in
    let rest =
      if String.length rest > 0 && rest.[0] = ' ' then
        String.sub rest 1 (String.length rest - 1)
      else rest
    in
    Some rest
  else None

let try_list_item line =
  let len = String.length line in
  let check_prefix prefix =
    let plen = String.length prefix in
    if len >= plen && String.sub line 0 plen = prefix then
      Some (prefix, String.sub line plen (len - plen))
    else None
  in
  match check_prefix "- " with
  | Some _ as x -> x
  | None ->
    (match check_prefix "* " with
     | Some _ as x -> x
     | None ->
       (match check_prefix "+ " with
        | Some _ as x -> x
        | None ->
          (* ordered: "1. ", "12. ", ... *)
          let i = ref 0 in
          while !i < len && line.[!i] >= '0' && line.[!i] <= '9' do incr i done;
          if !i > 0 && !i + 1 < len && line.[!i] = '.' && line.[!i + 1] = ' '
          then
            Some (String.sub line 0 (!i + 2),
                  String.sub line (!i + 2) (len - !i - 2))
          else None))

let try_quote line =
  if starts_with line "> " then
    Some (String.sub line 2 (String.length line - 2))
  else if line = ">" then Some ""
  else None

(* -------------------------------------------------------------------------- *)
(* Tables                                                                     *)
(*                                                                            *)
(* A markdown table arrives one row at a time; it can only be laid out once  *)
(* every row is known (column widths depend on all of them). Rows are        *)
(* buffered until a non-row line ends the table, then drawn as a box:        *)
(*   ┌──────┬──────┐                                                          *)
(*   │ name │ type │                                                          *)
(*   ├──────┼──────┤                                                          *)
(*   │ pop  │ 'a   │                                                          *)
(*   └──────┴──────┘                                                          *)
(* -------------------------------------------------------------------------- *)

let table_row_cells line =
  let t = String.trim line in
  let n = String.length t in
  if n < 2 || t.[0] <> '|' || t.[n - 1] <> '|' then None
  else
    Some
      (String.sub t 1 (n - 2)
       |> String.split_on_char '|'
       |> List.map String.trim)

let is_separator_cell c =
  let c = String.trim c in
  let n = String.length c in
  let c = if n > 0 && c.[0] = ':' then String.sub c 1 (n - 1) else c in
  let n = String.length c in
  let c = if n > 0 && c.[n - 1] = ':' then String.sub c 0 (n - 1) else c in
  c <> "" && String.for_all (fun ch -> ch = '-') c

let is_table_separator cells =
  cells <> [] && List.for_all is_separator_cell cells

(* Display columns: CJK is two cells wide, combining marks are not handled. *)
let display_width s =
  let n = String.length s in
  let rec loop i acc =
    if i >= n then acc
    else
      let c = Char.code s.[i] in
      if c < 0x80 then loop (i + 1) (acc + 1)
      else if c < 0xE0 then loop (i + 2) (acc + 1)
      else if c < 0xF0 then loop (i + 3) (acc + 2)
      else loop (i + 4) (acc + 2)
  in
  loop 0 0

let strip_inline s =
  let b = Buffer.create (String.length s) in
  String.iter (fun ch -> if ch <> '`' && ch <> '*' then Buffer.add_char b ch) s;
  Buffer.contents b

let render_table (lines : string list) : string list =
  let rst = esc ^ "[0m" in
  let rows = List.filter_map table_row_cells lines in
  match rows with
  | header :: sep :: body when is_table_separator sep ->
    let ncols = List.fold_left (fun acc r -> max acc (List.length r)) 1 rows in
    let cell r i = match List.nth_opt r i with Some c -> c | None -> "" in
    let widths =
      Array.init ncols (fun i ->
          List.fold_left
            (fun acc r -> max acc (display_width (strip_inline (cell r i))))
            3 rows)
    in
    let border l mid r =
      ansi_dim ^ l
      ^ String.concat mid
          (Array.to_list
             (Array.map (fun w -> String.concat "" (List.init (w + 2) (fun _ -> "\xe2\x94\x80"))) widths))
      ^ r ^ rst
    in
    let row ~header r =
      let cells =
        List.init ncols (fun i ->
            let c = cell r i in
            let shown = if header then ansi_bold ^ ansi_cyan ^ c ^ rst else parse_inline c in
            let pad =
              max 0 (widths.(i) - display_width (strip_inline c))
            in
            " " ^ shown ^ String.make pad ' ' ^ " ")
      in
      ansi_dim ^ "│" ^ rst ^ String.concat (ansi_dim ^ "│" ^ rst) cells
      ^ ansi_dim ^ "│" ^ rst
    in
    [ border "┌" "┬" "┐"; row ~header:true header; border "├" "┼" "┤" ]
    @ List.map (row ~header:false) body
    @ [ border "└" "┴" "┘" ]
  | _ -> lines

(* -------------------------------------------------------------------------- *)
(* Line rendering (returns content without trailing newline)                  *)
(* -------------------------------------------------------------------------- *)

let list_marker prefix =
  match prefix with
  | "- " | "* " | "+ " -> ansi_cyan ^ "•" ^ ansi_reset ^ " "
  | p -> ansi_bold ^ p ^ ansi_reset

(* Nested bullets arrive with leading spaces; [try_list_item] only matches at
   the start, so peel the indent off and put it back after the marker. *)
let leading_indent line =
  let n = String.length line in
  let rec count i =
    if i < n && line.[i] = ' ' then count (i + 1) else i
  in
  let k = count 0 in
  (String.sub line 0 k, String.sub line k (n - k))

let render_normal_line line =
  let indent, body = leading_indent line in
  match try_heading line with
  | Some (level, content) -> wrap_heading ~level content
  | None ->
    (match try_code_fence line with
     | Some lang -> wrap_code_top lang
     | None ->
       (match try_list_item body with
        | Some (prefix, content) -> indent ^ list_marker prefix ^ parse_inline content
        | None ->
          (match try_quote body with
           | Some content -> indent ^ ansi_dim ^ "▏" ^ ansi_reset ^ " " ^ parse_inline content
           | None -> parse_inline line)))

(* -------------------------------------------------------------------------- *)
(* Push / flush                                                               *)
(* -------------------------------------------------------------------------- *)

let has_pending (st : state) : bool = st.line_buf <> ""

(* v0.15.1: the half line currently being streamed, rendered the way it will
   look once complete. The frame shows it live, so output appears as it
   arrives instead of in whole-line bursts. *)
let render_pending_line (st : state) (line : string) =
  match st.ctx with
  | InCodeBlock { lang } ->
    (* Inside a block a fence without its newline is the closing one. *)
    (match try_code_fence line with
     | Some _ -> wrap_code_bottom
     | None -> wrap_code_line ~lang line)
  | Normal ->
    (* A fence that has not received its newline yet still opens a block. *)
    (match try_code_fence line with
     | Some lang -> wrap_code_top lang
     | None -> render_normal_line line)

let pending_text (st : state) : string =
  if st.line_buf = "" then "" else render_pending_line st st.line_buf

let push (st : state) (chunk : string) : state * string =
  let buf_content = st.line_buf ^ chunk in
  let buf_len = String.length buf_content in
  let out_buf = Buffer.create (buf_len * 2 + 16) in
  let new_ctx = ref st.ctx in
  let table = ref st.table in
  let emit_line s =
    Buffer.add_string out_buf s;
    Buffer.add_char out_buf '\n' in
  let flush_table () =
    if !table <> [] then begin
      List.iter emit_line (render_table !table);
      table := []
    end in
  let rec loop pos =
    if pos >= buf_len then pos
    else
      match String.index_from_opt buf_content pos '\n' with
      | None -> pos
      | Some nl_pos ->
        let line = String.sub buf_content pos (nl_pos - pos) in
        (match !new_ctx with
         | InCodeBlock { lang } ->
           if try_code_fence line <> None then begin
             (* Closing fence *)
             emit_line wrap_code_bottom;
             new_ctx := Normal
           end else begin
             (* Code content line — highlighted, no inline parsing *)
             emit_line (wrap_code_line ~lang line)
           end
         | Normal ->
           (match table_row_cells line with
            | Some _ -> table := !table @ [ line ]
            | None ->
              flush_table ();
              (match try_code_fence line with
               | Some lang ->
                 (* Opening fence — enter code block *)
                 new_ctx := InCodeBlock { lang };
                 emit_line (wrap_code_top lang)
               | None -> emit_line (render_normal_line line))));
        loop (nl_pos + 1)
  in
  let final_pos = loop 0 in
  let remainder = String.sub buf_content final_pos (buf_len - final_pos) in
  ({ ctx = !new_ctx; line_buf = remainder; table = !table }, Buffer.contents out_buf)

let flush (st : state) : string =
  let table =
    if st.table = [] then ""
    else String.concat "" (List.map (fun l -> l ^ "\n") (render_table st.table))
  in
  table ^ if st.line_buf = "" then "" else render_pending_line st st.line_buf
