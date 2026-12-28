(* v0.14.0 S1 — the Notty screen: alt-screen frame, scrollback, status line.

   One thread owns the terminal. The loop polls the read fd (see S0: [pending]
   alone never sees raw bytes), renders a frame, and sleeps briefly; anything
   else — agent turns, streaming callbacks — only appends to the transcript and
   the next frame picks it up. *)

(* ------------------------------------------------------------------ *)
(* Style bridge                                                        *)
(* ------------------------------------------------------------------ *)

let rec color_of (c : Par_code_ui.color) : Notty.A.color option =
  let open Notty.A in
  match c with
  | Par_code_ui.Default -> None
  | Black -> Some black
  | Red -> Some red
  | Green -> Some green
  | Yellow -> Some yellow
  | Blue -> Some blue
  | Magenta -> Some magenta
  | Cyan -> Some cyan
  | White -> Some white
  | Bright Black -> Some lightblack
  | Bright Red -> Some lightred
  | Bright Green -> Some lightgreen
  | Bright Yellow -> Some lightyellow
  | Bright Blue -> Some lightblue
  | Bright Magenta -> Some lightmagenta
  | Bright Cyan -> Some lightcyan
  | Bright White -> Some lightwhite
  | Bright (Palette n) | Palette n -> Some (gray n)
  | Bright (Rgb _) | Rgb _ -> None
  | Bright c -> color_of c

let rgb_of (c : Par_code_ui.color) : (int * int * int) option =
  match c with
  | Par_code_ui.Rgb (r, g, b) | Par_code_ui.Bright (Rgb (r, g, b)) -> Some (r, g, b)
  | _ -> None

let attr_of_style (s : Par_code_ui.style) : Notty.A.t =
  let open Notty.A in
  let color_attr (mk : color -> t) (c : Par_code_ui.color) : t =
    match rgb_of c with
    | Some (r, g, b) -> mk (rgb_888 ~r ~g ~b)
    | None -> (match color_of c with Some c -> mk c | None -> empty)
  in
  let fg_attr =
    match s.Par_code_ui.fg with
    | Some c -> color_attr (fun c -> fg c) c
    | None -> empty
  in
  let bg_attr =
    match s.Par_code_ui.bg with
    | Some c -> color_attr (fun c -> bg c) c
    | None -> empty
  in
  let style_attr =
    let acc = empty in
    let acc = if s.Par_code_ui.bold then acc ++ st bold else acc in
    let acc = if s.Par_code_ui.italic then acc ++ st italic else acc in
    let acc = if s.Par_code_ui.underline then acc ++ st underline else acc in
    let acc = if s.Par_code_ui.reverse then acc ++ st reverse else acc in
    acc
  in
  (* v0.15.1: notty has no dim attribute, so a muted style used to render as
     ordinary text and tool lines lost their layer. Map it to a grey
     foreground instead: readable on light and dark terminals alike. *)
  let dim_attr =
    if s.Par_code_ui.dim && s.Par_code_ui.fg = None then fg lightblack else empty
  in
  fg_attr ++ bg_attr ++ dim_attr ++ style_attr

(* ------------------------------------------------------------------ *)
(* Screen state                                                        *)
(* ------------------------------------------------------------------ *)

type modal = {
  title : string;
  body : (string * Par_code_ui.style) list;
  options : (string * string) list;  (* key, label *)
  (* v0.18.8: a long diff or command can be taller than the box. The body
     scrolls with PgUp/PgDn and the wheel; the footer says where it is. *)
  mutable m_scroll : int;
  mutable m_total : int;   (* body rows after wrapping *)
  mutable m_visible : int; (* rows the box actually shows *)
  (* Multi-select review (file/hunk approval). When [m_items] is [None] this
     is an ordinary key-choice modal. *)
  m_items : (string * (string * Par_code_ui.style) list) list option;
  m_selected : bool array;
  mutable m_cursor : int;
}

(* v0.15.1: model picker — a list that scrolls, unlike a modal's one-key choice. *)
type picker = {
  p_title : string;
  p_notes : string list;
  p_items : string list;
  mutable p_query : string;   (* v0.18.4: typed filter, case-insensitive substring *)
  mutable p_index : int;
  mutable p_answer : string option;
  (* v0.18.12: a provider without a listing route still lets the user type a
     model name; Enter on a query that matches nothing returns the query. *)
  p_allow_custom : bool;
  (* v0.18.11: rows the last frame actually painted. Zero means the window is
     too short to show any option, so Enter must not confirm one. *)
  mutable p_visible : int;
}

(* v0.18.4: a list with a hundred entries needs a filter, not just arrows.
   Case-insensitive substring keeps it predictable on a phone keyboard.
   Defined next to the type because the frame renders through it. *)
let contains_ci (hay : string) (needle : string) : bool =
  let hay = String.lowercase_ascii hay and needle = String.lowercase_ascii needle in
  let n = String.length needle in
  if n = 0 then true
  else
    let h = String.length hay in
    let rec go i = i + n <= h && (String.sub hay i n = needle || go (i + 1)) in
    go 0

let filter_items ~(query : string) (items : string list) : string list =
  if query = "" then items
  else List.filter (fun item -> contains_ci item query) items

let picker_items (p : picker) : string list =
  filter_items ~query:p.p_query p.p_items

type search = {
  mutable s_query : string;
  mutable s_index : int;
  s_saved : string;   (* input restored on Esc *)
  s_cursor : int;
}

(* v0.15.4: an entry keeps the SOURCE image and renders at the width in use,
   so changing the font size re-flows the transcript instead of clipping it.
   The rendered result is cached per column count. *)
type render_cache = {
  mutable rc_cols : int;
  (* v0.15.6: cache styled runs rather than images. The frame converts only
     the visible slice to notty images, and a mouse selection has to rewrite
     the runs of the selected cells before that. *)
  mutable rc_runs : (string * Par_code_ui.style) list list;
  (* v0.18.8: [Capped] entries cache both the collapsed and the expanded
     rendering; the flag says which one [rc_runs] holds. *)
  mutable rc_expanded : bool;
}

type entry =
  | Line of Par_code_ui.image * render_cache
  | Capped of capped
  | Tools of tool_block

and capped = {
  c_img : Par_code_ui.image;
  c_cache : render_cache;
  (* v0.18.8: the 60-line cap is a display default, not data loss: a tap (or
     Ctrl-O) shows the whole image. *)
  mutable c_expanded : bool;
}

and tool_block = {
  (* v0.18: the tool name travels with its line so the folded summary can say
     what is inside ("5 reads, 3 commands") instead of just how many rows.
     v0.18.1: a row also carries the result excerpt [Ctrl-O] reveals.
     v0.18.8: the laid-out runs are cached until the width, verbosity or a
     row's state changes ([bx_rev]). *)
  mutable bx_rows : tool_row list;
  mutable bx_expanded : bool;
  mutable bx_rev : int;
  mutable bx_cache_key : string;
  mutable bx_cache_runs : (string * Par_code_ui.style) list list;
}

and tool_row = {
  tr_key : string;
  tr_name : string;
  tr_img : Par_code_ui.image;
  tr_detail : string option;
  (* v0.18.13: a tap on this row shows only its result excerpt. *)
  mutable tr_open : bool;
}

type file_scan = {
  mutable fs_dirs : (string * int) list;
  mutable fs_entries : (string * int) list;
  mutable fs_out : string list;
  mutable fs_count : int;
  mutable fs_done : bool;
}

type recovery_hit = {
  rh_row : int;
  rh_start : int;
  rh_end : int;
  rh_action : Par_code_recovery.action;
}

type t = {
  term : Notty_unix.Term.t;
  (* Oldest first. A turn's tool lines travel as one foldable entry so Ctrl-O
     can bring the hidden ones back without rebuilding the transcript. *)
  mutable transcript : entry array;
  mutable replay : Par_code_history.t option;
  (* v0.18.8: append is O(1) amortised and the frame materialises only the
     visible rows. [heights] caches each entry's row count for the current
     width and verbosity; [heights_scan_from] points at the first slot whose
     height has not been computed for this configuration yet. *)
  mutable t_used : int;
  mutable heights : int array;
  mutable heights_sum : int;
  mutable heights_scan_from : int;
  mutable heights_valid : bool;
  mutable heights_cols : int;
  mutable heights_verbosity : [ `Minimal | `Normal | `High ];
  mutable partial : string;               (* line being streamed *)
  (* v0.15.1: tool lines of the current turn, folded into one block when the
     answer arrives so a long tool sequence does not bury it. Each row carries
     the task id of the call that produced it (v0.15.4), so a parallel batch
     can replace its own row instead of the last one. v0.18 adds the tool name
     for the folded summary; v0.18.1 adds the result excerpt. *)
  mutable tool_block : tool_row list;
  (* v0.18.2: whether the not-yet-committed tool block is expanded; Ctrl-O
     toggles this while a turn runs instead of the previous finished block. *)
  mutable pending_expanded : bool;
  (* v0.19.0: one stable record for the running tool block. Rebuilding it each
     frame reset [bx_rev] to 0, so the (cols, verbosity, rev) cache could never
     hit. The record is updated only when the row list or expansion changes. *)
  pending_bx : tool_block;
  (* v0.18.2: how much of a tool block to show. Minimal folds every block to
     one line, high never folds; normal is the head/tail fold. Changed live by
     [/verbosity]. *)
  mutable verbosity : [ `Minimal | `Normal | `High ];
  (* v0.18.10: plain left-drag semantics. [Select] is the default so a real
     mouse can copy text; [Scroll] is the compatibility mode for terminals that
     report a finger drag as a mouse drag (this phone reports swipes as wheel). *)
  mutable mouse_drag : [ `Select | `Scroll ];
  (* Name of the tool currently running, for the activity line. *)
  mutable activity : string;

  (* v0.15.3: the frame gains a title line and a composer that says which mode
     it is in. Both are set by the REPL; an empty string keeps the row out, so a
     tiny terminal loses no space. *)
  mutable header : string;
  (* v0.18.7: a transient message shown at the right of the title line; copy
     confirmations use it so a long transcript is not pushed by them. *)
  mutable toast : (string * float) option;
  (* v0.18.8: Ctrl-P asks the idle input loop to open the command palette. *)
  mutable palette_requested : bool;
  mutable composer_label : string;
  mutable status : string;
  mutable scroll : int;                   (* lines up from the bottom *)
  (* v0.15.2: last pointer position while dragging, so a swipe scrolls.
     Termux reports a touch drag as a mouse drag once motion tracking is on,
     which notty enables with 1002/1006 in its mouse mode. *)
  mutable drag_y : int option;
  (* v0.18.5: a left click that did not move toggles the tool block under the
     pointer, which is the natural gesture on a phone (Ctrl-O stays). *)
  mutable press_at : (int * int) option;
  mutable press_moved : bool;
  mutable running : bool;
  mutable last_key : string;
  (* v0.14.0 S2: the input line. *)
  mutable input : string;
  mutable cursor : int;                   (* byte offset into [input] *)
  (* v0.18.3: a large paste is folded into a chip such as
     [[paste #1 · 42 lines]]; the text lives here until the line is sent. *)
  mutable pastes : (int * string) list;
  mutable next_paste_id : int;
  mutable skip_history_once : bool;
  (* v0.18.3: notty reports bracketed paste as Start/End with the text
     arriving as ordinary key events in between; [pasting] routes those keys
     to the input line and a final pass folds a large pasted block. *)
  mutable pasting : bool;
  mutable paste_anchor : int;
  mutable prompt : string;
  mutable history : string list;          (* newest first *)
  (* v0.15.1: where the history is persisted (set by [load_history]). *)
  mutable history_path : string option;
  mutable hist_pos : int option;
  (* v0.18.8: the draft that was in the composer when history navigation
     started, so Up/Down cannot silently destroy a multi-line prompt. *)
  mutable hist_draft : (string * int) option;
  mutable submitted : string option;
  mutable editing : bool;          (* keys go to the input line *)
  (* v0.20.2: API keys typed into the composer are rendered as bullets and
     never enter the prompt history. *)
  mutable secret_input : bool;
  (* v0.20.2: a secret prompt can cancel with Esc/Ctrl-C instead of silently
     clearing the line and continuing. [line_cancelled] is consumed by
     [read_line], which returns [None]. *)
  mutable cancel_on_escape : bool;
  mutable line_cancelled : bool;
  mutable last_ctrl_c : float option;
  (* Width-dependent chrome is rebuilt after SIGWINCH. *)
  mutable on_resize : (unit -> unit) option;
  (* v0.18.12: setting commands that may run in the middle of a turn. The hook
     returns true when it handled the line; false falls back to the deferred
     command queue. *)
  mutable on_command : (string -> bool) option;
  (* A terminal can deliver an escape sequence in several writes; when notty
     has already turned the leading ESC into a key, the rest arrives as text
     ([<65;83;39M for a mouse wheel). These two fields let the key handler
     swallow that tail instead of typing it into the input line. *)
  mutable escape_at : float option;
  mutable csi_drop : bool;
  mutable modal : modal option;
  mutable modal_answer : string option;
  (* v0.18.8: absolute screen rows of the modal's option lines, so a tap can
     answer the modal on a phone. Filled by the frame. *)
  mutable modal_option_rows : (int * string) list;
  (* v0.15.7: a Ctrl-C inside a modal denies the tool and asks the turn's
     ticker to cancel the whole turn; the ticker consumes it. *)
  mutable cancel_requested : bool;
  (* v0.15.1: a scrollable list picker (model selection). *)
  mutable picker : picker option;
  (* v0.15: a live "working" line while the model runs; set from the REPL's
     ticker fiber so the frame keeps moving when no chunks arrive. *)
  mutable busy : string;
  (* Recovery can wait on a large model request without a safe cancellation
     primitive. Keep the spinner, but do not promise Esc can stop it. *)
  mutable busy_interruptible : bool;
  (* A resize-stable recovery prompt. The frame derives compact/full text and
     click hitboxes from the current width. *)
  mutable recovery_orphans : Par.Types.orphaned_invoke_info list;
  mutable recovery_restore_available : bool;
  mutable recovery_hits : recovery_hit list;
  (* v0.15.1: slash-command menu while the input starts with a command. *)
  mutable menu : (string * string) list;
  mutable menu_index : int;
  mutable files : string list option;
  (* v0.19.0: @ completion walks the tree in small steps instead of blocking
     the first keypress on a full scan. [files_scan] is the resumable cursor;
     the idle/turn pump advances it. *)
  mutable files_scan : file_scan option;
  (* v0.18.8: the @file index expires instead of living forever, so a file
     created this session shows up without a restart. *)
  mutable files_at : float option;
  (* Byte span of the @token the file menu is completing. *)
  mutable menu_token : (int * int) option;
  (* Set after accepting or dismissing the menu, so the refresh at the end of
     the same keypress does not reopen it. *)
  mutable menu_suppress : bool;
  (* v0.15.1: Ctrl-R reverse search over the prompt history. *)
  mutable search : search option;
  (* v0.15.6: mouse selection over the transcript. Points are (absolute
     transcript line, display column). [view] is the slice the last frame
     painted, so a mouse row can be turned into a transcript line. *)
  mutable sel :
    (Par_code_selection.point * Par_code_selection.point) option;
  mutable select_mode : bool;
  mutable selecting : bool;
  mutable view : (int * int * int) option;
  (* v0.15.6: a turn is running inside [invoke]. Typing is allowed then; Enter
     queues the line, which is shown above the composer and delivered to the
     runtime as soon as the next tool boundary (or the end of the turn) comes. *)
  mutable turn_active : bool;
  mutable queued : string list;
  (* v0.18.12: slash commands typed during a turn are not model messages; they
     wait here and are handed to the next idle read as if just typed. *)
  mutable pending_lines : string list;
  (* v0.15.4: the last frame we actually painted. The idle loop wakes every
     50ms; repainting an unchanged frame made the TUI flicker on a phone, so a
     render only happens when this signature changes. *)
  mutable last_sig : string;
  (* v0.18.11: after a resize, keep repainting briefly: on some terminals the
     new winsize lands a moment after SIGWINCH, and the stale dims would leave
     the grown area blank until the next key. *)
  mutable resize_until : float;
  (* v0.18.7: keep the last frame-build error so a broken frame is visible and
     logged once, instead of silently leaving the terminal blank. *)
  mutable last_render_error : string;
  (* v0.15.7: previous frame's line count and body height, used to keep a
     scrolled-up viewport on the same transcript line while a stream or a
     resize changes the frame around it. *)
  mutable last_total : int;
  mutable last_body_h : int;
  (* v0.19.0 (#59): hardware cursor position for the composer, computed by the
     frame and applied after the image. [None] hides it (modal/picker/search). *)
  mutable cursor_pos : (int * int) option;
  (* Benchmark/test hook: a headless screen has no tty to ask for a size. *)
  mutable size_override : (int * int) option;
  (* Terminal attributes as they were before notty took the tty. A signal
     handler cannot safely call into notty (it can deadlock on a lock the
     interrupted code holds), so the cleanup path restores from here. *)
  saved_tty : Unix.terminal_io option;
}

let create_with_term (term : Notty_unix.Term.t) : t =
  let saved_tty =
    try Some (Unix.tcgetattr Unix.stdin) with Unix.Unix_error _ -> None
  in
  { term;
    saved_tty;
    transcript = [||];
    replay = None;
    t_used = 0;
    heights = [||];
    heights_sum = 0;
    heights_scan_from = 0;
    heights_valid = true;
    heights_cols = -1;
    heights_verbosity = `Normal;
    partial = "";
    tool_block = [];
    pending_bx =
      { bx_rows = []; bx_expanded = false; bx_rev = 0;
        bx_cache_key = ""; bx_cache_runs = [] };
    verbosity = `Normal;
    mouse_drag = `Select;
    pending_expanded = false;
    activity = "";
    header = "";
    toast = None;
    palette_requested = false;
    composer_label = "";
    status = "";
    scroll = 0;
    drag_y = None;
    press_at = None;
    press_moved = false;
    running = true;
    last_key = "";
    escape_at = None;
    csi_drop = false;
    input = "";
    cursor = 0;
    pastes = [];
    next_paste_id = 1;
    skip_history_once = false;
    pasting = false;
    paste_anchor = 0;
    prompt = "> ";
    history = [];
    history_path = None;
    hist_pos = None;
    hist_draft = None;
    submitted = None;
    editing = false;
    secret_input = false;
    cancel_on_escape = false;
    line_cancelled = false;
    last_ctrl_c = None;
    on_resize = None;
    on_command = None;
    modal = None;
    modal_answer = None;
    modal_option_rows = [];
    cancel_requested = false;
    picker = None;
    busy = "";
    busy_interruptible = true;
    recovery_orphans = [];
    recovery_restore_available = false;
    recovery_hits = [];
    menu = [];
    menu_index = 0;
    files = None;
    files_scan = None;
    files_at = None;
    menu_token = None;
    menu_suppress = false;
    search = None;
    sel = None;
    select_mode = false;
    selecting = false;
    view = None;
    turn_active = false;
    queued = [];
    pending_lines = [];
    last_sig = "";
    resize_until = 0.0;
    last_render_error = "";
    last_total = 0;
    last_body_h = 0;
    cursor_pos = None;
    size_override = None }

let create () : t =
  create_with_term (Notty_unix.Term.create ~mouse:true ~bpaste:true ())

(* A terminal-free screen for benchmarks: the frame is built for a fixed size
   and never painted. The pipe-backed term supplies the notty image type. *)
let create_headless ~(width : int) ~(height : int) : t =
  let input_r, input_w = Unix.pipe () in
  let output_r, output_w = Unix.pipe () in
  Unix.close input_w;
  Unix.close output_r;
  let term =
    Notty_unix.Term.create ~dispose:false ~input:input_r ~output:output_w
      ~mouse:false ~bpaste:false ()
  in
  let t = create_with_term term in
  t.size_override <- Some (width, height);
  t

(* Notty rejects control characters inside [I.string] (it raises on "\n"),
   and model output is full of them. Split runs on newlines into separate lines
   and drop the rest, so a multi-line run can never take the frame down. *)
let displayable_uchar u =
  let c = Uchar.to_int u in
  c >= 0x20 && c <> 0x7f && not (c >= 0x80 && c <= 0x9f)

let utf8_of_uchar (u : Uchar.t) : string =
  let b = Buffer.create 4 in
  Uutf.Buffer.add_utf_8 b u;
  Buffer.contents b

let utf8_count (s : string) : int =
  Uutf.String.fold_utf_8 (fun n _ _ -> n + 1) 0 s

let sanitize_text (s : string) : string =
  let b = Buffer.create (String.length s) in
  let rec loop d =
    match Uutf.decode d with
    | `Uchar u ->
      (match Uchar.to_int u with
       | 0x09 -> Buffer.add_string b "    "
       | 0x0d -> ()
       | _ when displayable_uchar u -> Uutf.Buffer.add_utf_8 b u
       | _ -> ());
      loop d
    | `Malformed _ -> loop d
    | `End -> ()
    | `Await -> ()
  in
  loop (Uutf.decoder ~encoding:`UTF_8 (`String s));
  Buffer.contents b

(** One-line preview of a queued prompt for the dock. *)
let preview_text (s : string) : string =
  let s =
    match String.index_opt s '\n' with
    | Some i -> String.sub s 0 i
    | None -> s
  in
  if String.length s > 48 then String.sub s 0 47 ^ "…" else s

let split_runs (runs : (string * Par_code_ui.style) list) :
    (string * Par_code_ui.style) list list =
  let lines = ref [] in
  let current = ref [] in
  let flush () =
    lines := List.rev !current :: !lines;
    current := []
  in
  List.iter
    (fun (text, sty) ->
       let parts = String.split_on_char '\n' text in
       List.iteri
         (fun i part ->
            if i > 0 then flush ();
            let part = sanitize_text part in
            if part <> "" then current := (part, sty) :: !current)
         parts)
    runs;
  flush ();
  List.rev !lines

(* v0.14.1: notty clips a string at the frame edge, which cut answers
   mid-sentence on narrow terminals (a phone is 40–60 columns). Wrap here, with
   CJK/emoji widths from uucp. Wrapping happens when text enters the transcript,
   so a resize does not re-flow what is already on screen. *)
(* Display width and string width live in one place so the selection and the
   wrapper cannot disagree about where a column is. *)
let display_width = Par_code_selection.width_of
let text_width = Par_code_selection.text_width
let cluster_before = Par_code_text.cluster_before
let cluster_after = Par_code_text.cluster_after

(* v0.18.11: narrow terminals degrade the chrome instead of clipping it. A
   truncation keeps the budget in display columns and ends with an ellipsis. *)
let truncate_to_width ~(width : int) (s : string) : string =
  if width <= 0 then ""
  else if text_width s <= width then s
  else begin
    let buf = Buffer.create (String.length s) in
    let used = ref 0 in
    let limit = width - 1 in
    let i = ref 0 in
    while !i < String.length s && !used < limit do
      let dec = String.get_utf_8_uchar s !i in
      let len = Uchar.utf_decode_length dec in
      let w =
        if Uchar.utf_decode_is_valid dec then
          Par_code_text.width_of (Uchar.utf_decode_uchar dec)
        else 1
      in
      if !used + w > limit then i := String.length s
      else begin
        Buffer.add_substring buf s !i len;
        used := !used + w;
        i := !i + len
      end
    done;
    Buffer.contents buf ^ "\xe2\x80\xa6"
  end

(* Keep the tail instead of the head, for a match whose end is the useful
   part on a narrow screen. *)
let truncate_from_left ~(width : int) (s : string) : string =
  if width <= 0 then ""
  else if text_width s <= width then s
  else begin
    let pieces = ref [] in
    let i = ref 0 in
    while !i < String.length s do
      let dec = String.get_utf_8_uchar s !i in
      let len = Uchar.utf_decode_length dec in
      let w =
        if Uchar.utf_decode_is_valid dec then
          Par_code_text.width_of (Uchar.utf_decode_uchar dec)
        else 1
      in
      pieces := (String.sub s !i len, w) :: !pieces;
      i := !i + len
    done;
    let budget = ref (width - 1) in
    let acc = ref [] in
    List.iter
      (fun (piece, w) ->
         if w <= !budget then begin
           budget := !budget - w;
           acc := piece :: !acc
         end)
      !pieces;
    "\xe2\x80\xa6" ^ String.concat "" !acc
  end

let bar_join parts = String.concat " \xe2\x94\x82 " parts

(* v0.18.11: the status bar drops low-value fields first, then ellipsizes the
   model, and always keeps a complete mode word while it fits. The result has
   no trailing separator and never exceeds [width] columns. *)
let status_bar_text ~(width : int) ~(model : string) ~(mode : string)
    ~(extras : string list) : string =
  let width = max 0 (width - 2) in
  let fits s = text_width s <= width in
  let rec drop = function
    | [] -> None
    | extras ->
      let s = bar_join (List.filter (fun x -> x <> "") (model :: mode :: extras)) in
      if fits s then Some s
      else
        match List.rev extras with
        | [] -> None
        | _ :: tl -> drop (List.rev tl)
  in
  match drop extras with
  | Some s -> s
  | None ->
    let base_mode =
      match String.index_opt mode '\xc2' with
      | Some i -> String.sub mode 0 i
      | None -> mode
    in
    let mode =
      if fits base_mode then base_mode
      else if width >= 1 && base_mode <> "" then String.sub base_mode 0 1
      else ""
    in
    if mode = "" then ""
    else begin
      let room = width - text_width mode - 3 in
      if model <> "" && room >= 2 then
        truncate_to_width ~width:room model ^ " \xe2\x94\x82 " ^ mode
      else mode
    end

(* v0.18.11: Ctrl-R's label is the first thing to give up on a narrow screen;
   the query and the current match stay visible, tail first. *)
let search_line ~(width : int) ~(query : string) ~(current : string) : string =
  let width = max 1 (width - 1) in
  let full = Printf.sprintf " (reverse-i-search) `%s': %s" query current in
  if text_width full <= width then full
  else
    let medium = Printf.sprintf " `%s': %s" query current in
    if text_width medium <= width then medium
    else
      let label = if query = "" then " " else " " ^ query ^ ": " in
      let room = width - text_width label in
      if room >= 1 then
        let current =
          if text_width current <= room then current
          else truncate_from_left ~width:room current
        in
        label ^ current
      else if query <> "" then truncate_to_width ~width query
      else truncate_from_left ~width current

(* v0.18.11: a picker footer that fits the box instead of being cut mid-word. *)
let picker_footer ~(inner_w : int) : string =
  [ "  type to filter \xc2\xb7 \xe2\x86\x91/\xe2\x86\x93 move \xc2\xb7 Enter select \xc2\xb7 Esc close";
    "  filter \xc2\xb7 Enter \xc2\xb7 Esc";
    "  Enter \xc2\xb7 Esc" ]
  |> List.find_opt (fun s -> text_width s <= inner_w)
  |> Option.value ~default:" Enter \xc2\xb7 Esc"

(* v0.18.11 (#51): a picker title must fit the box. " Command · too small"
   is wider than " Model · too small" and used to lose its last word to the
   border, so pick the longest complete variant that fits, then ellipsize. *)
let picker_title ~(title : string) ~(query : string) ~(too_small : bool)
    ~(inner_w : int) : string =
  let fits s = text_width s <= inner_w in
  let candidates =
    if too_small then
      [ " " ^ title ^ " \xc2\xb7 too small";
        " " ^ title ^ " \xc2\xb7 tiny";
        " too small" ]
    else if query = "" then [ " " ^ title ]
    else
      [ Printf.sprintf " %s \xc2\xb7 filter: %s" title query; " " ^ title ]
  in
  match List.find_opt fits candidates with
  | Some s -> s
  | None ->
    (match List.rev candidates with
     | last :: _ -> truncate_to_width ~width:inner_w last
     | [] -> "")

(* v0.18.11: a release is a click only when the pointer did not move. A
   selection that never moved must not swallow the tap that expands a block. *)
let mouse_release ~(selecting : bool) ~(moved : bool) :
    [ `Click | `Copy | `None ] =
  if selecting && moved then `Copy
  else if selecting then `Click
  else if moved then `None
  else `Click

(* v0.18.11: a terminal shorter than four rows still keeps the input and the
   status bar; the frame stops drawing rows it cannot afford. *)
let status_row_visible ~(height : int) : bool = height >= 2
let rule_row_visible ~(height : int) : bool = height >= 3

let modal_inner_width ~(width : int) : int =
  max 1 (min 84 (max 1 (width - 2)))

(* v0.18.8: one budget for every box. Title rows are reserved first, then a
   separator, then footer rows, and the rest belongs to the body. Keeping the
   arithmetic here is what lets the picker ask for the real capacity instead
   of assuming 12 rows and being cropped afterwards. *)
let box_capacity ~(body_h : int) ~(title_h : int) ~(footer_h : int) :
    int * bool * int * int =
  let inner_h = max 0 (body_h - 2) in
  let title = min (max 0 title_h) inner_h in
  let after_title = inner_h - title in
  let separator = after_title >= 2 in
  let after_sep = after_title - if separator then 1 else 0 in
  let footer = min (max 0 footer_h) after_sep in
  let body = after_sep - footer in
  (title, separator, footer, body)

(* v0.18.8: where a scrolled body starts, clamped so the last page cannot be
   scrolled past. *)
let scroll_offset ~(scroll : int) ~(total : int) ~(visible : int) : int =
  max 0 (min scroll (max 0 (total - visible)))

(* v0.18.8: Enter follows the legend. Every approval-shaped modal offers "n";
   Enter then means deny, as the footer promises. A modal without ["n"]
   closes with no answer, which callers already read as deny/cancel. *)
let modal_enter_answer ~(options : (string * string) list) : string option =
  if List.mem_assoc "n" options then Some "n" else None

(* Allocate the flexible frame rows in one place. Input, status and the rule
   are already reserved by [height - input_h - 2]; the remaining rows go to
   header, composer, menu, queued prompts and transcript in that order. The
   transcript keeps at least one row so a queued prompt on a tiny terminal can
   never push the composer or status bar below the bottom edge. *)
let layout_heights ~(height : int) ~(input_h : int) ~(header_wanted : bool)
    ~(composer_wanted : bool) ~(menu_wanted : int) ~(queue_wanted : int) :
    int * int * int * int * int =
  let status_h = if status_row_visible ~height then 1 else 0 in
  let rule_h = if rule_row_visible ~height then 1 else 0 in
  let room = max 0 (height - input_h - status_h - rule_h) in
  let header_h = if header_wanted && room >= 6 then 2 else 0 in
  let composer_h =
    if composer_wanted && room - header_h >= 4 then 1 else 0
  in
  let available = max 0 (room - header_h - composer_h) in
  let menu_h = min (max 0 menu_wanted) (max 0 (available - 1)) in
  let queue_h =
    min (max 0 queue_wanted) (max 0 (available - menu_h - 1))
  in
  let body_h = max 0 (available - menu_h - queue_h) in
  (header_h, composer_h, queue_h, menu_h, body_h)

let placeholder_text ~(lead_w : int) ~(width : int) : string =
  [ "Ask anything \xc2\xb7 /help for commands"; "Ask anything"; "/help" ]
  |> List.find_opt (fun s -> lead_w + text_width s + 1 <= width)
  |> Option.value ~default:""

(** v0.15.7: the right edge of the status bar. A modal owns Esc, so the turn
    hint must not promise that Esc interrupts the run. *)
let status_right_hint ~interruptible ~modal_open ~busy ~turn_active
    ~has_input ~left_w ~width =
  let rec pick = function
    | [] -> ""
    | s :: tl -> if left_w + text_width s + 2 <= width then s else pick tl
  in
  if modal_open then pick [ "esc deny \xc2\xb7 ctrl-c cancel "; "esc deny " ]
  else if busy = "" || not interruptible then ""
  else
    let wanted =
      if turn_active && has_input then
        [ "enter queue \xc2\xb7 esc interrupt "; "esc interrupt " ]
      else [ "esc interrupt " ]
    in
    pick wanted

(* v0.15.5: wrap on word boundaries. The old folder broke at whichever
   codepoint crossed the limit, so an English word lost its tail to the next
   row, and a list item's continuation row started back at the gutter instead
   of under its text. Tokens are whitespace / non-whitespace runs; a row breaks
   before a token that does not fit, and a token longer than the row (a path, a
   URL, a run of CJK with no spaces) is hard-split as before. *)
let is_wrap_space c = c = ' ' || c = '\t'

(* A run that STARTS in CJK can break between any two characters, so it may
   fill the rest of the current row. A Latin word may not: it moves whole to
   the next row unless it is longer than a row by itself. Checking the first
   character (not "contains CJK") keeps mixed tokens like "x86_64/arm64"
   intact — they are words with a closing punctuation mark on the end. *)
let starts_with_cjk (s : string) : bool =
  if s = "" then false
  else
    let d = Uutf.decoder ~encoding:`UTF_8 (`String s) in
    match Uutf.decode d with
    | `Uchar u ->
      let c = Uchar.to_int u in
      (c >= 0x2E80 && c <= 0x9FFF) || (c >= 0xF900 && c <= 0xFAFF)
      || (c >= 0xFE30 && c <= 0xFE4F) || (c >= 0xFF00 && c <= 0xFFEF)
    | `Malformed _ | `End | `Await -> false

(* Closing punctuation that must not open a row (Chinese typesetting keeps it
   with the character before it; the ASCII set catches the same shape inside a
   long URL or path). *)
let is_no_start_char (u : Uchar.t) : bool =
  match Uchar.to_int u with
  | 0x3002 | 0xFF0C | 0x3001 | 0xFF1B | 0xFF1A | 0xFF1F | 0xFF01 | 0xFF09
  | 0x3011 | 0x300B | 0x300D | 0x300F | 0x201D | 0x2019 -> true
  | c -> c = 0x2C || c = 0x2E || c = 0x3B || c = 0x3A || c = 0x3F || c = 0x21
         || c = 0x29 || c = 0x5D || c = 0x7D || c = 0x25

let space_run (s : string) : bool =
  s <> "" && String.for_all is_wrap_space s

(* Where a list item's text starts ("  - ", "  1. "), so wrapped rows line up
   under it. Only a real list marker counts; tool and code rows keep a plain
   wrap. *)
let hanging_indent (line : string) : int =
  let n = String.length line in
  let i = ref 0 in
  while !i < n && is_wrap_space line.[!i] do incr i done;
  if !i >= n then 0
  else begin
    let j = ref !i in
    (if line.[!j] = '-' || line.[!j] = '*' || line.[!j] = '+' then incr j
     else begin
       while !j < n && line.[!j] >= '0' && line.[!j] <= '9' do incr j done;
       if !j < n && line.[!j] = '.' then incr j
     end);
    if !j > !i && !j < n && is_wrap_space line.[!j] then begin
      while !j < n && is_wrap_space line.[!j] do incr j done;
      text_width (String.sub line 0 !j)
    end else 0
  end

let tokenize_run ((txt, sty) : string * Par_code_ui.style) :
    (string * Par_code_ui.style) list =
  let out = ref [] in
  let buf = Buffer.create 16 in
  let state = ref None in
  let flush () =
    if Buffer.length buf > 0 then begin
      out := (Buffer.contents buf, sty) :: !out;
      Buffer.clear buf
    end
  in
  String.iter
    (fun c ->
       let sp = is_wrap_space c in
       (match !state with
        | Some prev when prev <> sp -> flush (); state := Some sp
        | None -> state := Some sp
        | Some _ -> ());
       Buffer.add_char buf c)
    txt;
  flush ();
  List.rev !out

let wrap_runs ~(cols : int) (runs : (string * Par_code_ui.style) list) :
    (string * Par_code_ui.style) list list =
  let cols = max 8 cols in
  let wrap_line (runs : (string * Par_code_ui.style) list) =
    let tokens = List.concat_map tokenize_run runs in
    let hang = hanging_indent (String.concat "" (List.map fst runs)) in
    let out = ref [] in
    let cur = ref [] in
    let used = ref 0 in
    let wrapped = ref false in
    let trim_row (runs : (string * Par_code_ui.style) list) =
      (* Only the LAST run can carry the break space; trimming every run ate
         the space between a list marker and the bold text that followed it
         ("1. **product**"). *)
      let rec go = function
        | [] -> []
        | (s, sty) :: tl ->
          let n = ref (String.length s) in
          while !n > 0 && is_wrap_space s.[!n - 1] do decr n done;
          if !n = 0 then go tl
          else
            let s' = if !n = String.length s then s else String.sub s 0 !n in
            (s', sty) :: tl
      in
      List.rev (go (List.rev runs))
    in
    let add ((s, sty) as tok) =
      (match !cur with
       | (prev, psty) :: tl when psty = sty -> cur := (prev ^ s, psty) :: tl
       | _ -> cur := tok :: !cur);
      used := !used + text_width s
    in
    let flush_wrapped () =
      out := trim_row (List.rev !cur) :: !out;
      cur := [];
      used := 0;
      wrapped := true
    in
    let start_row () =
      if !used = 0 && !wrapped && hang > 0 then
        add (String.make hang ' ', Par_code_ui.no_style)
    in
    let hard_split (s, sty) =
      let piece = Buffer.create (String.length s) in
      let pw = ref 0 in
      let last_cp = ref "" and last_w = ref 0 in
      let utf8_of u =
        let b = Buffer.create 4 in
        Uutf.Buffer.add_utf_8 b u;
        Buffer.contents b
      in
      let flush_piece () =
        if Buffer.length piece > 0 then begin
          cur := (Buffer.contents piece, sty) :: !cur;
          used := !used + !pw;
          Buffer.clear piece;
          pw := 0;
          last_cp := "";
          last_w := 0;
          flush_wrapped ();
          start_row ()
        end
      in
      start_row ();
      ignore
        (Uutf.String.fold_utf_8
           (fun () _ v ->
              match v with
              | `Malformed _ ->
                (* v0.15.4: bytes that are not valid UTF-8 used to be copied
                   through to [I.string], where notty reads a stray 0x80–0x9F
                   byte as a control character and raises — taking the whole
                   session down. Drop them, as [sanitize_text] drops C0. *)
                ()
              | `Uchar u when displayable_uchar u ->
                let w = display_width u in
                if !pw > 0 && !used + !pw + w > cols then begin
                  if is_no_start_char u && !last_cp <> "" then begin
                    (* Move the last character down with the punctuation so
                       the new row does not open with "。" / "：" / ")". *)
                    let carry = !last_cp and cw = !last_w in
                    Buffer.truncate piece
                      (Buffer.length piece - String.length carry);
                    pw := !pw - cw;
                    flush_piece ();
                    Buffer.add_string piece carry;
                    pw := cw;
                    last_cp := carry;
                    last_w := cw
                  end else flush_piece ()
                end;
                Uutf.Buffer.add_utf_8 piece u;
                pw := !pw + w;
                last_cp := utf8_of u;
                last_w := w
              | `Uchar _ -> ())
           () s);
      if Buffer.length piece > 0 then begin
        cur := (Buffer.contents piece, sty) :: !cur;
        used := !used + !pw
      end
    in
    List.iter
      (fun ((s, _) as tok) ->
         let w = text_width s in
         if space_run s then begin
           if !used = 0 then begin
             (* Leading spaces are the first row's own layout; a continuation
                row gets [hang] instead below. *)
             if not !wrapped then add tok
           end else if !used + w > cols then flush_wrapped ()
           else add tok
         end else begin
           let fits = !used + w <= cols in
           if fits then begin
             start_row ();
             add tok
           end else if w > cols || (starts_with_cjk s && !used > 0) then begin
             (* A token that cannot start a row of its own (a URL, a path) or a
                CJK run fills the rest of the current row instead of leaving
                it half empty and starting over. *)
             start_row ();
             hard_split tok
           end else begin
             flush_wrapped ();
             start_row ();
             add tok
           end
         end)
      tokens;
    if !cur <> [] || !out = [] then begin
      out := trim_row (List.rev !cur) :: !out;
      cur := [];
      used := 0
    end;
    List.rev !out
  in
  List.concat_map wrap_line (split_runs runs)

(* vcat pads every line to the image's width with a run of spaces; when such a
   line is wrapped to the frame width the padding spills onto a second line and
   shows up as a blank row (v0.15.1: /help was double-spaced). Trailing blanks
   are invisible in a terminal, so drop them. *)
let trim_trailing_spaces (runs : (string * Par_code_ui.style) list) =
  let trim_right s =
    let n = ref (String.length s) in
    while !n > 0 && s.[!n - 1] = ' ' do
      decr n
    done;
    String.sub s 0 !n
  in
  let rec go = function
    | [] -> []
    | (txt, sty) :: tl ->
      let stripped = trim_right txt in
      if stripped = "" then go tl
      else (stripped, sty) :: tl
  in
  go (List.rev runs) |> List.rev

(* v0.18.3 visual pass: markdown emits a left rail for code; the frame turns
   it into a full box (top label, right edge, bottom corner) using the width
   it already knows. Lines that do not fit keep their rail but get no edge. *)
let frame_code_row ~(cols : int)
    (runs : (string * Par_code_ui.style) list) =
  let plain = String.concat "" (List.map fst runs) in
  let w = text_width plain in
  if String.starts_with ~prefix:"  ╭─" plain then
    runs
    @ [ (" "
         ^ String.concat "" (List.init (max 0 (cols - 2 - w)) (fun _ -> "─")),
         Par_code_ui.style ~dim:true ())
      ; ("╮", Par_code_ui.style ~dim:true ()) ]
  else if String.starts_with ~prefix:"  ╰─" plain then
    [ ( "  ╰"
        ^ String.concat "" (List.init (max 0 (cols - 4)) (fun _ -> "─"))
        ^ "╯",
        Par_code_ui.style ~dim:true () ) ]
  else if String.starts_with ~prefix:"  │" plain then
    if w <= cols - 1 then
      runs
      @ [ (String.make (cols - 1 - w) ' ', Par_code_ui.style ~dim:true ())
        ; ("│", Par_code_ui.style ~dim:true ()) ]
    else runs
  else runs

let frame_code_rows ~cols rows = List.map (frame_code_row ~cols) rows

let to_notty_runs ~(cols : int) (img : Par_code_ui.image) :
    (string * Par_code_ui.style) list list =
  List.concat_map
    (fun runs ->
       List.concat_map (wrap_runs ~cols) (split_runs runs)
       |> List.map trim_trailing_spaces)
    (Par_code_ui.lines img)

let runs_to_image (runs : (string * Par_code_ui.style) list) : Notty.image =
  let open Notty in
  match runs with
  (* A blank line must still take a row: [I.empty] has height 0, so Notty's
     vcat swallowed it and every empty line (turn gaps, /help section breaks)
     disappeared from the frame while [line_count] still counted it. A single
     space keeps the row without changing the text. *)
  | [] -> I.string A.empty " "
  | _ ->
    I.hcat
      (List.map
         (fun (txt, sty) ->
            (* v0.15.4: last line of defence — every string that reaches notty
               is clean, or a control character takes the frame down. *)
            I.string (attr_of_style sty) (sanitize_text txt))
         runs)

let wrap_text ~cols (s : string) : string list =
  wrap_runs ~cols [ (s, Par_code_ui.no_style) ]
  |> List.map (fun runs -> String.concat "" (List.map fst runs))

(* v0.15.1 phase 4: the spacing scale. A device-specific calibration should
   be a change here, not a hunt through the frame builder. [gutter] is the left
   margin of the transcript; [turn_gap] is the blank line that separates one
   turn from the next. *)
let gutter = 1
let turn_gap = 1

let screen_size (t : t) =
  match t.size_override with
  | Some size -> size
  | None -> Notty_unix.Term.size t.term

let overlay_open (t : t) = t.modal <> None || t.picker <> None

let width (t : t) = fst (screen_size t)

let composer_state (t : t) = (t.input, t.cursor)

let set_composer_state (t : t) ~(input : string) ~(cursor : int) =
  t.input <- input;
  t.cursor <- max 0 (min cursor (String.length input))

(* v0.15.2: a 200-column tablet-wide terminal turns prose into unreadable long
   lines, so the transcript is capped at a comfortable measure and centred. On
   a phone the cap never applies. *)
(* v0.15.4: no readable-measure cap. Prose wants short lines, but this is a
   coding terminal: code, logs, diffs and tables were being wrapped and the
   transcript sat in a narrow column in the middle of a wide screen while the
   composer and status bar spanned the full width. The body now uses the whole
   window minus the gutter and the scroll-bar column. *)
let content_cols (t : t) = max 8 (width t - 2)

(* v0.15.4: entries keep the SOURCE image plus a render cache keyed by column
   count, so changing the font size re-flows the transcript instead of
   clipping it. *)
let fresh_cache () : render_cache = { rc_cols = -1; rc_runs = []; rc_expanded = false }

(* v0.18.8: the transcript grows by doubling and appends do not copy it. *)
let reserve_entries (t : t) ~needed (e : entry) =
  if needed > Array.length t.transcript then begin
    let cap = max needed (max 32 (Array.length t.transcript * 2)) in
    let next = Array.make cap e in
    Array.blit t.transcript 0 next 0 t.t_used;
    t.transcript <- next;
    let h = Array.make cap (-1) in
    Array.blit t.heights 0 h 0 t.t_used;
    t.heights <- h
  end

let append_entry (t : t) (e : entry) =
  reserve_entries t ~needed:(t.t_used + 1) e;
  t.transcript.(t.t_used) <- e;
  t.heights.(t.t_used) <- -1;
  t.t_used <- t.t_used + 1

(* Any change that alters an existing entry's row count (expansion, resize,
   verbosity) forces a recomputation on the next frame. *)
let invalidate_heights (t : t) = t.heights_valid <- false

let append_raw (t : t) (img : Par_code_ui.image) =
  append_entry t (Line (img, fresh_cache ()))

(* v0.18.2: while a turn is still running the pending tool rows were drawn
   un-folded, so a 20-call turn flooded the screen until the answer started.
   Render the pending block through the same fold as a committed one. *)
let pending_block (t : t) : tool_block =
  let b = t.pending_bx in
  if b.bx_rows != t.tool_block || b.bx_expanded <> t.pending_expanded then begin
    b.bx_rows <- t.tool_block;
    b.bx_expanded <- t.pending_expanded;
    b.bx_rev <- b.bx_rev + 1
  end;
  b

let commit_tools (t : t) =
  if t.tool_block <> [] then begin
    let rows = t.tool_block in
    t.tool_block <- [];
    t.pending_expanded <- false;
    t.activity <- "";
    t.pending_bx.bx_rows <- [];
    t.pending_bx.bx_expanded <- false;
    append_entry t
      (Tools
         { bx_rows = rows; bx_expanded = false; bx_rev = 0;
           bx_cache_key = ""; bx_cache_runs = [] })
  end

(* v0.15.4: anything appended to the transcript (a notice, a warning, an
   error, the user's own line) must land after what is already on screen. The
   streamed half line and the pending tool block render *after* the
   transcript, so they are committed first — otherwise a message sent during
   or right after a turn appeared above the answer it followed. *)
let commit_pending (t : t) =
  if t.partial <> "" then begin
    let p = t.partial in
    t.partial <- "";
    append_raw t (Par_code_ui.text p)
  end;
  commit_tools t

let append (t : t) (img : Par_code_ui.image) =
  commit_pending t;
  append_raw t img

(* v0.14.0 S1b: a frame is not a scroll buffer — one huge tool output must not
   push everything else out. Cap the lines taken from a single image and mark
   the cut. *)
let max_lines_per_image = 60

(* v0.18.8: how much of a capped entry to show. Expanded shows everything;
   otherwise the last row is the "more" marker, so the entry still occupies at
   most [max] rows. Returns (shown lines, hidden count). *)
let capped_split ~(max : int) ~(expanded : bool) (lines : 'a list) :
    'a list * int =
  let n = List.length lines in
  if expanded || n <= max then (lines, 0)
  else
    let rec take k l =
      if k <= 0 then [] else match l with [] -> [] | h :: tl -> h :: take (k - 1) tl
    in
    (take (max - 1) lines, n - max + 1)

let append_truncated (t : t) (img : Par_code_ui.image) =
  (* The cap is applied when the entry is drawn: line count depends on the
     width in use, so trimming here would bake in one width. *)
  append_entry t
    (Capped { c_img = img; c_cache = fresh_cache (); c_expanded = false })

let append_text (t : t) (s : string) =
  append t (Par_code_ui.text s)

(* v0.15.1: collect this turn's tool lines, then fold them on release. Up to
   eight lines survive intact; beyond that the head and tail stay and the
   middle collapses into a count, so the block keeps a size ceiling. *)
let append_tool_line (t : t) ~(name : string) ~(key : string)
    (img : Par_code_ui.image) =
  t.activity <- name;
  t.tool_block <-
    t.tool_block
    @ [ { tr_key = key; tr_name = name; tr_img = img; tr_detail = None;
          tr_open = false } ]

(* The result of a tool call replaces the row of that same call. Without the
   key a parallel batch (four invocations, four results) overwrote the last row
   each time and left stale start lines behind. *)
let replace_tool_line (t : t) ~(key : string) ?(detail = None)
    (img : Par_code_ui.image) =
  let update r = { r with tr_img = img; tr_detail = detail } in
  if key <> "" && List.exists (fun r -> r.tr_key = key) t.tool_block then begin
    t.tool_block <-
      List.map (fun r -> if r.tr_key = key then update r else r) t.tool_block;
    invalidate_heights t
  end else
    match List.rev t.tool_block with
    | [] ->
      t.tool_block <-
        [ { tr_key = key; tr_name = ""; tr_img = img; tr_detail = detail;
            tr_open = false } ]
    | r :: rest ->
      t.tool_block <- List.rev (update r :: rest)

let flush_tools (t : t) = commit_tools t

(* v0.18.8: /sessions switches the conversation the model sees. The screen must
   drop the old transcript at that point, or the user keeps reading one
   session while sending to another. *)
let reset_transcript (t : t) =
  t.replay <- None;
  t.transcript <- [||];
  t.heights <- [||];
  t.t_used <- 0;
  t.heights_sum <- 0;
  t.heights_scan_from <- 0;
  t.heights_valid <- true;
  t.partial <- "";
  t.tool_block <- [];
  t.pending_expanded <- false;
  t.sel <- None;
  t.selecting <- false;
  t.select_mode <- false;
  t.scroll <- 0;
  t.view <- None;
  t.last_total <- 0;
  t.last_body_h <- 0;
  t.last_sig <- "";
  t.last_key <- ""

(* v0.15.1: the fold. Up to eight lines show as they are; longer runs keep the
   head and the tail with a count in the middle. Ctrl-O flips [bx_expanded] on
   the most recent block, which is what brings the hidden lines back. *)
let max_block_lines = 8

(* How many lines of a block of [n] survive the fold: head, hidden, tail. Kept
   pure and exported so the arithmetic is testable without a terminal. *)
let fold_plan (n : int) : int * int * int =
  if n <= max_block_lines then (n, 0, 0) else (4, n - 7, 3)

(* v0.18.2: the fold depends on how dense the reader wants the transcript.
   [Minimal] keeps only the summary line, [High] never folds. *)
let fold_plan_for ~(verbosity : [ `Minimal | `Normal | `High ]) (n : int) :
    int * int * int =
  match verbosity with
  | `High -> (n, 0, 0)
  | `Normal -> fold_plan n
  | `Minimal -> if n <= 0 then (0, 0, 0) else (0, n, 0)

let verbosity_of_string (s : string) : [ `Minimal | `Normal | `High ] =
  match String.lowercase_ascii (String.trim s) with
  | "minimal" -> `Minimal
  | "high" -> `High
  | _ -> `Normal

(* v0.18.10: [select] (the default) starts a text selection on a plain drag;
   [scroll] keeps the old drag-to-scroll for terminals that encode finger
   drags as mouse drags. Ctrl-X and Shift always select. *)
let mouse_drag_of_string (s : string) : [ `Select | `Scroll ] =
  match String.lowercase_ascii (String.trim s) with
  | "scroll" -> `Scroll
  | _ -> `Select

let drag_starts_selection ~(mode : [ `Select | `Scroll ])
    ~(select_mode : bool) ~(shift : bool) : bool =
  select_mode || shift || mode = `Select

let set_mouse_drag (t : t) (s : string) : unit =
  t.mouse_drag <- mouse_drag_of_string s

let set_verbosity (t : t) (v : [ `Minimal | `Normal | `High ]) =
  t.verbosity <- v

(* v0.18: a folded block says what is inside it, not only how many rows are
   hidden. Tools are bucketed the way a reader thinks about them; a tool whose
   name does not match any bucket keeps its own name. Pure so the wording is
   testable without a terminal. *)
let summarize_tool_names (names : string list) : string =
  let has n sub =
    let ln = String.length n and ls = String.length sub in
    let rec go i =
      if ls = 0 then true
      else if i + ls > ln then false
      else if String.sub n i ls = sub then true
      else go (i + 1)
    in
    go 0
  in
  let category raw =
    let n = String.lowercase_ascii raw in
    match n with
    | "bash" | "shell" | "command" | "terminal" -> "command"
    | "read" | "view" | "cat" -> "read"
    | "write" | "edit" | "apply_patch" | "patch" | "create" -> "edit"
    | "ls" | "list" | "glob" | "find" | "grep" | "search" -> "search"
    | "delegate" | "delegate_batch" | "task" | "agent" -> "agent"
    | _ ->
      if has n "search" || has n "fetch" || has n "browse" || has n "lookup"
         || has n "query"
      then "search"
      else if has n "read" then "read"
      else if has n "write" || has n "edit" then "edit"
      else if has n "bash" || has n "shell" then "command"
      else n
  in
  let counts =
    List.fold_left
      (fun acc name ->
         let c = category name in
         let prev = match List.assoc_opt c acc with Some k -> k | None -> 0 in
         (c, prev + 1) :: List.remove_assoc c acc)
      [] names
  in
  let label (c, k) =
    let noun =
      match c with
      | "command" -> if k = 1 then "command" else "commands"
      | "edit" -> if k = 1 then "edit" else "edits"
      | "read" -> if k = 1 then "read" else "reads"
      | "search" -> if k = 1 then "search" else "searches"
      | "agent" -> if k = 1 then "agent" else "agents"
      | other -> if k = 1 then other else other ^ "s"
    in
    Printf.sprintf "%d %s" k noun
  in
  let order = [ "command"; "edit"; "read"; "search"; "agent" ] in
  let ranked =
    List.filter_map
      (fun c -> match List.assoc_opt c counts with
        | Some k -> Some (c, k)
        | None -> None)
      order
  in
  let others =
    List.filter (fun (c, _) -> not (List.mem c order)) counts
    |> List.sort (fun (a, _) (b, _) -> compare a b)
  in
  String.concat ", " (List.map label (ranked @ others))

(* v0.18.13: every rendered line remembers which row (or the summary) produced
   it, so a click can target one call's output instead of the whole block. *)
let detail_runs ~cols ~(budget : int ref) (r : tool_row) =
  match r.tr_detail with
  | Some d when String.trim d <> "" && !budget > 0 ->
    let lines = String.split_on_char '\n' d in
    let total = List.length lines in
    let take_n = Stdlib.min !budget total in
    budget := !budget - take_n;
    let rec take k = function
      | [] -> []
      | _ when k <= 0 -> []
      | x :: xs -> x :: take (k - 1) xs
    in
    let shown = take take_n lines in
    let more =
      if total > take_n then [ "    … (more output hidden)" ] else []
    in
    List.concat_map
      (fun line ->
         to_notty_runs ~cols
           (Par_code_ui.textf "    %s" line
              ~style:(Par_code_ui.style ~dim:true ())))
      (shown @ more)
  | _ -> []

let block_layout ~cols ~(verbosity : [ `Minimal | `Normal | `High ])
    (b : tool_block) :
    ((string * Par_code_ui.style) list
     * [ `Row of int | `Detail of int | `Summary ]) list =
  let base_of r = to_notty_runs ~cols r.tr_img in
  let rows = b.bx_rows in
  if b.bx_expanded then begin
    (* Expanded: every row, every excerpt, one 40-line budget for the block. *)
    let budget = ref 40 in
    List.concat
      (List.mapi
         (fun i r ->
            List.map (fun runs -> (runs, `Row i)) (base_of r)
            @ List.map (fun runs -> (runs, `Detail i))
                (detail_runs ~cols ~budget r))
         rows)
  end
  else if List.exists (fun r -> r.tr_open) rows then begin
    (* One or more rows were tapped open: show all rows so the tapped one is
       reachable, details only where the reader asked for them. *)
    let budget = ref 40 in
    List.concat
      (List.mapi
         (fun i r ->
            List.map (fun runs -> (runs, `Row i)) (base_of r)
            @ (if r.tr_open then
                 List.map (fun runs -> (runs, `Detail i))
                   (detail_runs ~cols ~budget r)
               else []))
         rows)
  end
  else begin
    let flat =
      List.concat
        (List.mapi
           (fun i r -> List.map (fun runs -> (runs, `Row i)) (base_of r))
           rows)
    in
    let n = List.length flat in
    let head, hidden, tail = fold_plan_for ~verbosity n in
    let rec take k l =
      if k <= 0 then [] else match l with [] -> [] | h :: tl -> h :: take (k - 1) tl
    in
    let rec drop k l =
      if k <= 0 then l else match l with [] -> [] | _ :: tl -> drop (k - 1) tl
    in
    let head_lines = take head flat in
    if hidden <= 0 then head_lines
    else begin
      let names =
        List.filteri (fun i _ -> i >= head && i < head + hidden)
          (List.concat
             (List.map
                (fun r ->
                   List.init (List.length (base_of r)) (fun _ -> r.tr_name))
                rows))
      in
      let summary = summarize_tool_names names in
      let base =
        match verbosity with
        | `Minimal ->
          Printf.sprintf "  ⋯ %d %s" n (if n = 1 then "tool" else "tools")
        | `Normal | `High -> Printf.sprintf "  … %d more tool lines" hidden
      in
      let hint = " (Ctrl-O)" in
      let full = base ^ (if summary = "" then "" else " · " ^ summary) ^ hint in
      let with_hint = base ^ hint in
      let text =
        if text_width full <= cols then full
        else if text_width with_hint <= cols then with_hint
        else base
      in
      head_lines
      @ List.map
          (fun runs -> (runs, `Summary))
          (to_notty_runs ~cols (Par_code_ui.text text))
      @ drop (n - tail) flat
    end
  end

let block_runs ~cols ~verbosity b = List.map fst (block_layout ~cols ~verbosity b)

(* v0.18.8: laying out a tool block used to run on every frame for every
   block in the transcript. The result only changes with the width, the
   density, or a row/expansion toggle, all of which bump [bx_rev]. *)
let block_runs_cached ~cols ~verbosity (b : tool_block) =
  let v = match verbosity with `Minimal -> 0 | `Normal -> 1 | `High -> 2 in
  let key = Printf.sprintf "%d|%d|%d" cols v b.bx_rev in
  if b.bx_cache_key <> key then begin
    b.bx_cache_runs <- block_runs ~cols ~verbosity b;
    b.bx_cache_key <- key
  end;
  b.bx_cache_runs

let touch_block (b : tool_block) = b.bx_rev <- b.bx_rev + 1


(* v0.18.8: a tap on a truncated entry reveals the rest. *)
let toggle_capped (c : capped) =
  c.c_expanded <- not c.c_expanded;
  c.c_cache.rc_cols <- -1

let toggle_last_block (t : t) =
  if t.tool_block <> [] then t.pending_expanded <- not t.pending_expanded
  else begin
    let rec find i =
      if i < 0 then None else match t.transcript.(i) with
      | Tools b -> Some (Tools b)
      | Capped c -> Some (Capped c)
      | Line _ -> find (i - 1)
    in
    match find (t.t_used - 1) with
    | Some (Tools b) ->
      b.bx_expanded <- not b.bx_expanded;
      touch_block b;
      invalidate_heights t
    | Some (Capped c) ->
      toggle_capped c;
      invalidate_heights t
    | Some (Line _) | None -> ()
  end

(* v0.15.1: the streamed half line, replaced wholesale by the REPL on every
   chunk so the frame shows text as it arrives. *)
let set_partial (t : t) (s : string) = t.partial <- s

(* Streaming: [feed] extends the partial line, [end_line] commits it. *)
let feed (t : t) (s : string) = t.partial <- t.partial ^ s

let end_line (t : t) =
  if t.partial <> "" then begin
    let p = t.partial in
    t.partial <- "";
    append_raw t (Par_code_ui.text p)
  end

let set_status (t : t) (s : string) = t.status <- s

let set_resize_hook (t : t) (f : (unit -> unit) option) = t.on_resize <- f

let set_command_hook (t : t) (f : (string -> bool) option) =
  t.on_command <- f

(** v0.15.6: while a turn runs, the input line stays editable and Enter
    steers instead of submitting to the (idle) REPL reader. *)
let set_turn_active (t : t) (on : bool) = t.turn_active <- on

(* v0.15.6: prompts typed during a turn wait here until the REPL hands them to
   the runtime. Keeping them in the screen is what makes them visible and
   withdrawable before they are delivered. *)
let queue_prompt (t : t) (line : string) =
  if String.trim line <> "" then t.queued <- t.queued @ [ line ]

let take_queued (t : t) : string list =
  let q = t.queued in
  t.queued <- [];
  q

(* v0.18.12: a command typed during a turn is kept for the idle reader
   instead of being steered into the conversation. *)
let queue_line (t : t) (line : string) =
  if String.trim line <> "" then t.pending_lines <- t.pending_lines @ [ line ]

let clear_queued_input (t : t) =
  let count = List.length t.queued + List.length t.pending_lines in
  t.queued <- [];
  t.pending_lines <- [];
  count

(* v0.18.12: a line starting with a known slash command is not a model
   message when typed mid-turn; it waits for the idle reader. *)
let is_command_line (line : string) : bool =
  match String.split_on_char ' ' (String.trim line) with
  | cmd :: _ ->
    cmd <> "" && List.exists (fun (c, _) -> c = cmd) Par_code_ui.commands
  | [] -> false

let withdraw_queued (t : t) : string option =
  match List.rev t.queued with
  | [] -> None
  | last :: rest ->
    t.queued <- List.rev rest;
    Some last

let queued_count (t : t) = List.length t.queued

let set_header (t : t) (s : string) = t.header <- s

(* v0.18.7: transient title-line notice, three seconds. *)
let show_toast (t : t) (msg : string) =
  t.toast <- Some (msg, Unix.gettimeofday () +. 3.0)

let toast_message (t : t) : string option =
  match t.toast with
  | Some (msg, until) when Unix.gettimeofday () < until -> Some msg
  | _ -> None
let set_composer_label (t : t) (s : string) = t.composer_label <- s

(** A transient line shown before the status text while a turn runs. *)
let set_busy (t : t) (s : string) = t.busy <- s

let set_busy_interruptible (t : t) (on : bool) =
  t.busy_interruptible <- on

let clear_recovery_banner (t : t) =
  t.recovery_orphans <- [];
  t.recovery_hits <- []

let set_recovery_orphans (t : t) ~restore_available orphans =
  t.recovery_orphans <- orphans;
  t.recovery_restore_available <- restore_available;
  t.recovery_hits <- []

let submit_recovery_action (t : t) (action : Par_code_recovery.action) =
  match Par_code_recovery.action_command action with
  | None -> clear_recovery_banner t
  | Some command when t.input = "" ->
    t.submitted <- Some command;
    t.cursor <- 0;
    t.editing <- false;
    t.skip_history_once <- true
  | Some _ -> ()

(** v0.15.7: Ctrl-C inside a modal asks the running turn to stop after
    denying the modal's step. The REPL ticker consumes the flag. *)
let take_cancel_request (t : t) : bool =
  let v = t.cancel_requested in
  t.cancel_requested <- false;
  v

let clear_cancel_request (t : t) = t.cancel_requested <- false

let activity (t : t) = t.activity

let verbosity (t : t) = t.verbosity

(* v0.18.6: the reasoning stream updates the busy line ("thinking · …") so a
   long silent think is not just a spinner. *)
let set_activity (t : t) (s : string) = t.activity <- s

let entry_runs ~cols ~(verbosity : [ `Minimal | `Normal | `High ])
    (e : entry) : (string * Par_code_ui.style) list list =
  match e with
  | Line (img, cache) ->
    if cache.rc_cols <> cols then begin
      cache.rc_runs <- frame_code_rows ~cols:(cols - 1) (to_notty_runs ~cols img);
      cache.rc_cols <- cols
    end;
    cache.rc_runs
  | Capped c ->
    if c.c_cache.rc_cols <> cols
       || c.c_cache.rc_expanded <> c.c_expanded then begin
      let lines = frame_code_rows ~cols:(cols - 1) (to_notty_runs ~cols c.c_img) in
      let shown, hidden =
        capped_split ~max:max_lines_per_image ~expanded:c.c_expanded lines
      in
      let kept =
        if hidden <= 0 then shown
        else
          shown
          @ to_notty_runs ~cols
              (Par_code_ui.textf "… (%d more lines) · tap to expand" hidden)
      in
      c.c_cache.rc_runs <- kept;
      c.c_cache.rc_cols <- cols;
      c.c_cache.rc_expanded <- c.c_expanded
    end;
    c.c_cache.rc_runs
  | Tools b -> block_runs_cached ~cols ~verbosity b

(* v0.15.7: the streamed half line is part of what the viewport draws.
   Leaving it out of [line_count] made the scroll ceiling too small whenever a
   chunk carried more than one line: scrolling to the top stopped in the
   middle of the transcript, and the frame then reflowed as the chunk grew. *)
let partial_runs (t : t) ~(cols : int) :
    (string * Par_code_ui.style) list list =
  if t.partial = "" then []
  else frame_code_rows ~cols:(cols - 1) (to_notty_runs ~cols (Par_code_ui.text t.partial))

(* v0.18.8: per-entry row counts for the current width and density. New
   entries extend the scan; a resize, a density change or an expansion forces
   one full pass. The frame then touches only the entries the viewport shows. *)
let ensure_heights (t : t) =
  let cols = content_cols t in
  if
    (not t.heights_valid) || cols <> t.heights_cols
    || t.heights_verbosity <> t.verbosity
  then begin
    t.heights_cols <- cols;
    t.heights_verbosity <- t.verbosity;
    t.heights_scan_from <- 0;
    t.heights_sum <- 0;
    t.heights_valid <- true
  end;
  for i = t.heights_scan_from to t.t_used - 1 do
    let h =
      List.length
        (entry_runs ~cols ~verbosity:t.verbosity t.transcript.(i))
    in
    t.heights.(i) <- h;
    t.heights_sum <- t.heights_sum + h
  done;
  t.heights_scan_from <- t.t_used

let line_count (t : t) =
  let cols = content_cols t in
  ensure_heights t;
  t.heights_sum
  + (if t.tool_block = [] then 0
     else
       List.length
         (block_runs_cached ~cols ~verbosity:t.verbosity (pending_block t)))
  + List.length (partial_runs t ~cols)

(* [scroll] measures distance from the bottom. Unlike a new reply,
   prepended history must not increase that distance or move the viewport. *)
let prepend_history ?(all = false) t history =
  let limit = max 32 (min 100 (snd (screen_size t))) in
  let entries = Par_code_history.page ~all ~limit history
    |> List.map (fun img -> Line (img, fresh_cache ())) in
  let n = List.length entries in
  (match entries with
   | [] -> ()
   | first :: _ ->
    ensure_heights t;
    let old = t.t_used in
    reserve_entries t ~needed:(old + n) first;
    Array.blit t.transcript 0 t.transcript n old;
    Array.blit t.heights 0 t.heights n old;
    let previous = t.heights_sum in
    List.iteri (fun i entry ->
      t.transcript.(i) <- entry;
      let rows = entry_runs ~cols:t.heights_cols ~verbosity:t.verbosity entry in
      t.heights.(i) <- List.length rows;
      t.heights_sum <- t.heights_sum + t.heights.(i)) entries;
    t.t_used <- old + n;
    t.heights_scan_from <- t.t_used;
    let added = t.heights_sum - previous in
    t.last_total <- t.last_total + added;
    let shift (row, col) = row + added, col in
    t.sel <- Option.map (fun (a, b) -> shift a, shift b) t.sel);
  n

let show_history t ~sid ~omitted messages =
  let history = Par_code_history.create ~sid ~omitted messages in
  t.replay <- Some history;
  if prepend_history t history = 0 then
    append_text t "No saved user or assistant messages in this session.";
  t.scroll <- 0;
  t.last_sig <- ""

(* v0.15.7: when the frame gains or loses lines, a viewport that is scrolled
   up must stay on the same content. [scroll] is measured from the bottom, so
   keep the top index fixed by moving the offset with the layout; at the
   bottom (scroll = 0) new output keeps following the tail. *)
let scroll_after_layout ~(scroll : int) ~(total : int) ~(body : int)
    ~(prev_total : int) ~(prev_body : int) : int =
  if scroll <= 0 then 0
  else begin
    let next = scroll + (total - prev_total) - (body - prev_body) in
    let next = max 0 next in
    min next (max 0 (total - body))
  end

(* ------------------------------------------------------------------ *)
(* Input line                                                          *)
(* ------------------------------------------------------------------ *)

let set_prompt (t : t) (p : string) = t.prompt <- p

(* v0.15.4: a terminal can deliver a mouse report split across writes. When
   the leading ESC is lost (or the drag arrives while the app is not yet in
   mouse mode) the tail "<35;12;4M" used to be typed into the input line —
   the garbage that showed up in the bottom-left corner on a touch drag. *)
let mouse_tail_re =
  Str.regexp
    "\\(\x1b\\[<\\|\x1b\\[M\\)?\\(\\[\\)?\\(<\\)?[0-9]+;[0-9]+;[0-9]+[Mm]"

let drop_mouse_tail (s : string) : string =
  let n = String.length s in
  if n = 0 || (s.[n - 1] <> 'M' && s.[n - 1] <> 'm') then s
  else begin
    let rec scan i =
      if i >= n then s
      else if Str.string_match mouse_tail_re s i && Str.match_end () = n then
        String.sub s 0 i
      else scan (i + 1)
    in
    scan 0
  end

let put_back (t : t) (s : string) =
  let before = String.sub t.input 0 t.cursor in
  let after = String.sub t.input t.cursor (String.length t.input - t.cursor) in
  let merged = before ^ s ^ after in
  let cleaned = drop_mouse_tail merged in
  let removed = String.length merged - String.length cleaned in
  t.input <- cleaned;
  t.cursor <- t.cursor + String.length s - removed

(* v0.18.6: clipboard text is not always clean UTF-8. A paste from some Mac
   apps arrives as UTF-16 (NULs alternate), and copied terminal output carries
   ANSI escapes. Both used to reach the model as garbage; decode/clean before
   the text is folded into a chip. *)
let looks_utf16 (s : string) : bool =
  let n = String.length s in
  if n < 4 || n mod 2 <> 0 then false
  else
    let b0 = Char.code s.[0] and b1 = Char.code s.[1] in
    let has_bom = (b0 = 0xFF && b1 = 0xFE) || (b0 = 0xFE && b1 = 0xFF) in
    if has_bom then true
    else begin
      let zeros_lo = ref 0 and zeros_hi = ref 0 in
      let half = n / 2 in
      for i = 0 to half - 1 do
        if s.[2 * i] = '\000' then incr zeros_lo;
        if s.[(2 * i) + 1] = '\000' then incr zeros_hi
      done;
      (half >= 4 && !zeros_hi * 2 >= half && !zeros_lo * 10 <= half)
      || (half >= 4 && !zeros_lo * 2 >= half && !zeros_hi * 10 <= half)
    end

let utf16_to_utf8 (s : string) : string =
  let n = String.length s in
  let little = Char.code s.[0] <> 0xFE in
  let b = Buffer.create n in
  let start =
    if n >= 2 && ((Char.code s.[0] = 0xFF && Char.code s.[1] = 0xFE)
                  || (Char.code s.[0] = 0xFE && Char.code s.[1] = 0xFF))
    then 2 else 0
  in
  let unit_at k =
    if k + 1 >= n then -1
    else if little then Char.code s.[k] lor (Char.code s.[k + 1] lsl 8)
    else (Char.code s.[k] lsl 8) lor Char.code s.[k + 1]
  in
  let i = ref start in
  while !i + 1 < n do
    let u = unit_at !i in
    i := !i + 2;
    if u >= 0xD800 && u <= 0xDBFF && !i + 1 < n then begin
      let u2 = unit_at !i in
      if u2 >= 0xDC00 && u2 <= 0xDFFF then begin
        i := !i + 2;
        Buffer.add_utf_8_uchar b
          (Uchar.of_int (0x10000 + ((u - 0xD800) lsl 10) + (u2 - 0xDC00)))
      end else Buffer.add_utf_8_uchar b (Uchar.of_int 0xFFFD)
    end else if u >= 0xD800 && u <= 0xDFFF then
      Buffer.add_utf_8_uchar b (Uchar.of_int 0xFFFD)
    else Buffer.add_utf_8_uchar b (Uchar.of_int u)
  done;
  Buffer.contents b

let strip_ansi (s : string) : string =
  let n = String.length s in
  let b = Buffer.create n in
  let i = ref 0 in
  while !i < n do
    if s.[!i] = '\027' then begin
      incr i;
      if !i < n && s.[!i] = '[' then begin
        incr i;
        while !i < n && not (let c = Char.code s.[!i] in c >= 0x40 && c <= 0x7E) do
          incr i
        done;
        if !i < n then incr i
      end else if !i < n && s.[!i] = ']' then begin
        incr i;
        while
          !i < n
          && s.[!i] <> '\007'
          && not (s.[!i] = '\027' && !i + 1 < n && s.[!i + 1] = '\\')
        do
          incr i
        done;
        if !i < n then
          if s.[!i] = '\007' then incr i else i := !i + 2
      end else if !i < n then incr i
    end else begin
      Buffer.add_char b s.[!i];
      incr i
    end
  done;
  Buffer.contents b

let normalize_paste (s : string) : string =
  let s = if looks_utf16 s then utf16_to_utf8 s else s in
  let s = strip_ansi s in
  let b = Buffer.create (String.length s) in
  let n = String.length s in
  let i = ref 0 in
  while !i < n do
    (match s.[!i] with
     | '\r' when !i + 1 < n && s.[!i + 1] = '\n' -> Buffer.add_char b '\n'; incr i
     | '\r' -> Buffer.add_char b '\n'
     | '\000' -> ()
     | c -> Buffer.add_char b c);
    incr i
  done;
  Buffer.contents b

let paste_line_count (s : string) : int =
  let n = ref 1 in
  String.iter (fun c -> if c = '\n' then incr n) s;
  !n

(* Replace every [[paste #id · N lines]] chip with the text it stands for.
   Returns the line and whether anything was replaced (the caller then keeps
   the message out of the prompt history). Pure so the rewrite is testable. *)
let expand_paste_chips ~(pastes : (int * string) list) (line : string) :
    string * bool =
  let n = String.length line in
  let b = Buffer.create (String.length line) in
  let used = ref false in
  let i = ref 0 in
  let prefix = "[paste #" in
  let plen = String.length prefix in
  while !i < n do
    if !i + plen <= n && String.sub line !i plen = prefix then begin
      let j = ref (!i + plen) in
      let start = !j in
      while !j < n && line.[!j] >= '0' && line.[!j] <= '9' do incr j done;
      if !j > start then begin
        let id_opt =
          try Some (int_of_string (String.sub line start (!j - start)))
          with _ -> None
        in
        match id_opt with
        | None ->
          Buffer.add_char b line.[!i];
          incr i
        | Some id ->
          let close = ref !j in
          while !close < n && line.[!close] <> ']' do incr close done;
          if !close < n then
            match List.assoc_opt id pastes with
            | Some text ->
              Buffer.add_string b text;
              used := true;
              i := !close + 1
            | None ->
              Buffer.add_char b line.[!i];
              incr i
          else begin
            Buffer.add_char b line.[!i];
            incr i
          end
      end else begin
        Buffer.add_char b line.[!i];
        incr i
      end
    end else begin
      Buffer.add_char b line.[!i];
      incr i
    end
  done;
  (Buffer.contents b, !used)

let paste_fold_lines = 4
let paste_fold_bytes = 300

let expand_pastes (t : t) (line : string) : string =
  let expanded, used = expand_paste_chips ~pastes:t.pastes line in
  if used then begin
    t.pastes <- [];
    t.skip_history_once <- true
  end;
  expanded

let handle_paste (t : t) (text : string) =
  let text = normalize_paste text in
  let lines = paste_line_count text in
  if String.trim text <> "" then
    if lines <= paste_fold_lines && String.length text <= paste_fold_bytes then
      put_back t text
    else begin
      let id = t.next_paste_id in
      t.next_paste_id <- id + 1;
      let pastes = t.pastes @ [ (id, text) ] in
      (* Bound the table: a chip deleted without sending should not keep the
         text alive forever. *)
      let pastes =
        let excess = List.length pastes - 20 in
        if excess > 0 then List.filteri (fun k _ -> k >= excess) pastes
        else pastes
      in
      t.pastes <- pastes;
      put_back t (Printf.sprintf "[paste #%d \xc2\xb7 %d lines]" id lines)
    end

let begin_paste (t : t) =
  (* During a turn [t.editing] is false (read_line returned), but typing still
     goes to the composer; paste must be protected there too, or each newline
     in a multi-line paste would queue a separate message. *)
  if (t.editing || t.turn_active) && t.modal = None && t.picker = None
     && t.search = None then begin
    t.pasting <- true;
    t.paste_anchor <- t.cursor
  end

(* The text between Start and End has already been typed into the input; take
   it back out and either keep it as-is or replace it with a chip. *)
let finish_paste (t : t) =
  if t.pasting then begin
    t.pasting <- false;
    let anchor = t.paste_anchor in
    let cursor = t.cursor in
    if cursor > anchor && anchor >= 0 && cursor <= String.length t.input then begin
      let inserted = String.sub t.input anchor (cursor - anchor) in
      let before = String.sub t.input 0 anchor in
      let after =
        String.sub t.input cursor (String.length t.input - cursor)
      in
      t.input <- before ^ after;
      t.cursor <- anchor;
      handle_paste t inserted
    end
  end

(* v0.18.4: the composer used to split the character under the cursor by one
   byte. v0.18.8 moved every composer operation (moves, deletion, wrapping)
   to [Par_code_text]'s grapheme clusters, so this byte-level helper is gone. *)

let cursor_split (input : string) (cursor : int) : string * string * string =
  let n = String.length input in
  let cursor = Par_code_text.cluster_start_at input (min (max 0 cursor) n) in
  let after = String.sub input cursor (n - cursor) in
  if after = "" then (String.sub input 0 cursor, " ", "")
  else
    let k = cluster_after input cursor - cursor in
    ( String.sub input 0 cursor,
      String.sub after 0 k,
      String.sub after k (String.length after - k) )

let scroll_before ~(avail : int) ~(before : string) ~(cur : string) : string * bool =
  let bw = text_width before and cw = text_width cur in
  if bw + cw <= avail then (before, false)
  else begin
    let room = max 0 (avail - cw - 1) in
    let start = ref (String.length before) and total = ref 0 in
    let go = ref true in
    while !go && !start > 0 do
      let p = cluster_before before !start in
      let cw = text_width (String.sub before p (!start - p)) in
      if !total + cw > room then go := false
      else begin
        total := !total + cw;
        start := p
      end
    done;
    (("…" ^ String.sub before !start (String.length before - !start)), !start > 0)
  end

let prefix_within (s : string) (max_w : int) : string =
  let n = String.length s in
  let i = ref 0 and total = ref 0 and stop = ref false in
  while not !stop && !i < n do
    let k = cluster_after s !i - !i in
    let w = text_width (String.sub s !i k) in
    if !total + w > max_w then stop := true
    else begin
      total := !total + w;
      i := !i + k
    end
  done;
  String.sub s 0 !i

let delete_back (t : t) =
  if t.cursor > 0 then begin
    (* v0.18.8: step back one grapheme cluster, so a combining accent, a ZWJ
       emoji or a flag is removed whole. *)
    let i = cluster_before t.input t.cursor in
    t.input <- String.sub t.input 0 i
               ^ String.sub t.input t.cursor (String.length t.input - t.cursor);
    t.cursor <- i
  end

(* v0.15.1: word-wise motion/editing, the Ctrl-Left / Alt-Backspace habits a
   shell gives. A run of non-spaces counts as one word (paths are one word). *)
let prev_word_start (s : string) (i : int) : int =
  let i = ref (min i (String.length s)) in
  while !i > 0 && s.[!i - 1] = ' ' do
    decr i
  done;
  while !i > 0 && s.[!i - 1] <> ' ' do
    decr i
  done;
  !i

let next_word_end (s : string) (i : int) : int =
  let n = String.length s in
  let i = ref (min i n) in
  while !i < n && s.[!i] = ' ' do
    incr i
  done;
  while !i < n && s.[!i] <> ' ' do
    incr i
  done;
  !i

let delete_word_back (t : t) =
  let i = prev_word_start t.input t.cursor in
  t.input <-
    String.sub t.input 0 i
    ^ String.sub t.input t.cursor (String.length t.input - t.cursor);
  t.cursor <- i

let delete_word_forward (t : t) =
  let j = next_word_end t.input t.cursor in
  t.input <-
    String.sub t.input 0 t.cursor
    ^ String.sub t.input j (String.length t.input - j)

let delete_forward (t : t) =
  if t.cursor < String.length t.input then begin
    let j = cluster_after t.input t.cursor in
    t.input <- String.sub t.input 0 t.cursor
               ^ String.sub t.input j (String.length t.input - j)
  end

let move_left (t : t) =
  if t.cursor > 0 then t.cursor <- cluster_before t.input t.cursor

let move_right (t : t) =
  if t.cursor < String.length t.input then
    t.cursor <- cluster_after t.input t.cursor

let kill_to_start (t : t) =
  t.input <- String.sub t.input t.cursor (String.length t.input - t.cursor);
  t.cursor <- 0

let kill_to_end (t : t) = t.input <- String.sub t.input 0 t.cursor

let kill_word (t : t) =
  let i = ref t.cursor in
  while !i > 0 && t.input.[!i - 1] = ' ' do decr i done;
  while !i > 0 && t.input.[!i - 1] <> ' ' do decr i done;
  t.input <- String.sub t.input 0 !i
             ^ String.sub t.input t.cursor (String.length t.input - t.cursor);
  t.cursor <- !i

(* Completion candidates: slash commands, skill ids, and flow ids after
   "/flow run ". Shared with the REPL so the list cannot drift. *)
let all_commands () =
  List.map fst Par_code_ui.commands
  @ List.map
      (fun (e : Par_code_skills.entry) -> "/" ^ e.descriptor.id)
      (Par_code_skills.list_custom ())

let starts_with ~prefix s =
  String.length s >= String.length prefix
  && String.sub s 0 (String.length prefix) = prefix

(* v0.15.1: the menu opencode shows while a command is being typed. It lists
   commands and custom skills, is driven by Up/Down, and Enter completes the
   highlighted one unless the typed text already is it. *)
(* v0.19.0: @file completion used to walk the whole tree synchronously on the
   first keypress. The walk is now a resumable state machine; each keypress or
   pump step handles a bounded number of entries, so a large repo cannot freeze
   the composer. Dotfiles are included; only dependency/build/internal trees are
   skipped. *)
let file_skip =
  [ ".git"; "_build"; ".par"; "node_modules"; ".omo"; ".opencode";
    "_opam"; ".cache" ]

let start_file_scan () =
  { fs_dirs = [ (".", 0) ]; fs_entries = []; fs_out = []; fs_count = 0;
    fs_done = false }

let step_file_scan (st : file_scan) ~(budget : int) : string list * bool =
  let steps = ref 0 in
  let rec loop () =
    if st.fs_done || !steps >= budget then ()
    else
      match st.fs_entries with
      | (path, depth) :: rest ->
        st.fs_entries <- rest;
        incr steps;
        let name = Filename.basename path in
        if name = "" || name = "." || name = ".." || List.mem name file_skip
        then loop ()
        else
          (match (try Some (Sys.is_directory path) with Sys_error _ -> None) with
           | Some true ->
             st.fs_dirs <- (path, depth + 1) :: st.fs_dirs;
             loop ()
           | Some false ->
             st.fs_count <- st.fs_count + 1;
             let rel =
               if String.length path > 2 && String.sub path 0 2 = "./" then
                 String.sub path 2 (String.length path - 2)
               else path
             in
             st.fs_out <- rel :: st.fs_out;
             if st.fs_count > 4000 then st.fs_done <- true else loop ()
           | None -> loop ())
      | [] ->
        (match st.fs_dirs with
         | [] -> st.fs_done <- true
         | (dir, depth) :: rest ->
           st.fs_dirs <- rest;
           incr steps;
           if depth > 8 then loop ()
           else
             (match Sys.readdir dir with
              | exception Sys_error _ -> loop ()
              | entries ->
                Array.iter
                  (fun n ->
                     if n <> "" then
                       st.fs_entries <-
                         (Filename.concat dir n, depth) :: st.fs_entries)
                  entries;
                loop ()))
  in
  loop ();
  (List.rev st.fs_out, st.fs_done)

let fuzzy_match ~(needle : string) (hay : string) : bool =
  let needle = String.lowercase_ascii needle in
  let hay = String.lowercase_ascii hay in
  let n = ref 0 in
  let ok = ref true in
  String.iter
    (fun c ->
       if !n < String.length needle && c = needle.[!n] then incr n)
    hay;
  if !n < String.length needle then ok := false;
  !ok

let refresh_menu (t : t) =
  if t.menu_suppress then begin
    t.menu <- [];
    t.menu_token <- None;
    t.menu_suppress <- false
  end else
  let file_items () =
    (* v0.18.8: the token under the cursor, not "the last @word". A space or
       a newline ends the token, so editing an earlier @reference completes
       the right one. *)
    let token_at_cursor () =
      let n = String.length t.input in
      let c = min (max 0 t.cursor) n in
      let is_sep ch = ch = ' ' || ch = '\t' || ch = '\n' in
      let start = ref c in
      while !start > 0 && not (is_sep t.input.[!start - 1]) do decr start done;
      let stop = ref c in
      while !stop < n && not (is_sep t.input.[!stop]) do incr stop done;
      let token = String.sub t.input !start (!stop - !start) in
      if token <> "" && token.[0] = '@' then
        Some (token, !start, String.length token)
      else None
    in
    match token_at_cursor () with
    | None ->
      t.menu_token <- None;
      t.files_scan <- None;
      []
    | Some (token, pos, len) ->
      let needle = String.sub token 1 (String.length token - 1) in
      t.menu_token <- Some (pos, len);
      let now = Unix.gettimeofday () in
      let files =
        match t.files, t.files_at with
        | Some f, Some at when now -. at < 10.0 -> f
        | _ ->
          let st =
            match t.files_scan with
            | Some st -> st
            | None ->
              let st = start_file_scan () in
              t.files_scan <- Some st;
              st
          in
          let files, done_ = step_file_scan st ~budget:200 in
          t.files <- Some files;
          if done_ then begin
            t.files_scan <- None;
            t.files_at <- Some now
          end;
          files
      in
      files
      |> List.filter (fun p -> fuzzy_match ~needle p)
      |> List.filteri (fun i _ -> i < 50)
      |> List.map (fun p -> ("@" ^ p, ""))
  in
  let items =
    match String.split_on_char ' ' t.input with
    | [ partial ] when partial <> "" && partial.[0] = '/' ->
      let all =
        Par_code_ui.commands
        @ List.map
            (fun (e : Par_code_skills.entry) ->
               ("/" ^ e.descriptor.id, "custom skill"))
            (Par_code_skills.list_custom ())
      in
      List.filter (fun (cmd, _) -> starts_with ~prefix:partial cmd) all
    | _ -> file_items ()
  in
  t.menu <- items;
  t.menu_index <- min t.menu_index (max 0 (List.length items - 1))

let pump_file_index (t : t) ~(budget : int) : bool =
  match t.files_scan with
  | None -> false
  | Some st ->
    let files, done_ = step_file_scan st ~budget in
    t.files <- Some files;
    if done_ then begin
      t.files_scan <- None;
      t.files_at <- Some (Unix.gettimeofday ());
      refresh_menu t
    end;
    true

(* [value] is either a slash command or an "@path" reference; for the latter
   replace only the trailing token so earlier words survive. *)
let accept_menu (t : t) (value : string) =
  (if value <> "" && value.[0] = '@' then
     match t.menu_token with
     | Some (pos, len) when pos + len <= String.length t.input ->
       t.input <-
         String.sub t.input 0 pos ^ value
         ^ String.sub t.input (pos + len) (String.length t.input - pos - len)
     | _ -> t.input <- value
   else t.input <- value);
  t.cursor <- String.length t.input;
  t.menu <- [];
  t.menu_token <- None;
  t.menu_suppress <- true

let complete (t : t) =  let text = t.input in
  let starts_with ~prefix s =
    String.length s >= String.length prefix
    && String.sub s 0 (String.length prefix) = prefix
  in
  let candidates =
    match String.split_on_char ' ' text with
    | [ partial ] when partial <> "" && partial.[0] = '/' ->
      List.filter (starts_with ~prefix:partial) (all_commands ())
    | [ "/flow"; "run"; partial ] ->
      List.filter (starts_with ~prefix:partial) (Par_code_flow.available ())
    | _ -> []
  in
  (* Several candidates: complete to their longest common prefix, the same
     behaviour a shell gives, instead of dumping a list over the frame. *)
  let common_prefix xs =
    match xs with
    | [] -> ""
    | first :: rest ->
      let rec lcp a b i =
        if i >= String.length a || i >= String.length b || a.[i] <> b.[i]
        then String.sub a 0 i
        else lcp a b (i + 1)
      in
      List.fold_left (fun acc s -> lcp acc s 0) first rest
  in
  match candidates with
  | [ one ] ->
    t.input <- one;
    t.cursor <- String.length one
  | [] -> ()
  | many ->
    let prefix = common_prefix many in
    if String.length prefix > String.length t.input then begin
      t.input <- prefix;
      t.cursor <- String.length prefix
    end

(* v0.15.1: prompt history survives restarts again (dropping the line
   interface took the old ~/.par/history loader with it). Newest first in
   memory, oldest first on disk. *)
(* v0.18.8: one JSON string per line. The old format wrote the prompt raw and
   split it again on load, so a multi-line prompt came back as several
   entries. Old single-line files still parse: a line that is not a JSON
   string is taken literally. *)
let render_history_file (entries : string list) : string =
  let lines =
    List.map (fun l -> Yojson.Safe.to_string (`String l)) entries
  in
  match lines with [] -> "" | _ -> String.concat "\n" lines ^ "\n"

let parse_history (text : string) : string list =
  String.split_on_char '\n' text
  |> List.filter_map (fun line ->
         if String.trim line = "" then None
         else
           match Yojson.Safe.from_string line with
           | `String s -> Some s
           | _ -> Some line
           | exception _ -> Some line)

let save_history (t : t) =
  match t.history_path with
  | None -> ()
  | Some path ->
    (try
       let tmp = path ^ ".tmp" in
       let entries =
         List.rev (List.filteri (fun i _ -> i < 200) t.history)
       in
       let oc = open_out tmp in
       (try Unix.chmod tmp 0o600 with Unix.Unix_error _ -> ());
       output_string oc (render_history_file entries);
       close_out oc;
       Sys.rename tmp path;
       (try Unix.chmod path 0o600 with Unix.Unix_error _ -> ())
     with exn ->
       (* Not fatal, but not invisible either: a broken history file used to
          look like the feature simply did not work. *)
       Printf.eprintf "[tui] history save: %s\n%!" (Printexc.to_string exn))

let load_history (t : t) ~(path : string) =
  t.history_path <- Some path;
  (try Unix.chmod path 0o600 with Unix.Unix_error _ -> ());
  try
    let ic = open_in path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () ->
         let text =
           let b = Buffer.create 1024 in
           (try
              while true do
                Buffer.add_string b (input_line ic);
                Buffer.add_char b '\n'
              done
            with End_of_file -> ());
           Buffer.contents b
         in
         t.history <- List.rev (parse_history text))
  with Sys_error _ -> ()

let search_matches (t : t) (q : string) : string list =
  if q = "" then t.history
  else begin
    let q = String.lowercase_ascii q in
    let n = String.length q in
    List.filter
      (fun h ->
         let h = String.lowercase_ascii h in
         let m = String.length h in
         let rec go i = i + n <= m && (String.sub h i n = q || go (i + 1)) in
         go 0)
      t.history
  end

let search_current (t : t) : string =
  match t.search with
  | None -> ""
  | Some s ->
    (match List.nth_opt (search_matches t s.s_query) (max 0 s.s_index) with
     | Some m -> m
     | None -> "")

let search_begin (t : t) =
  t.search <-
    Some { s_query = ""; s_index = 0; s_saved = t.input; s_cursor = t.cursor }

let search_cancel (t : t) =
  (match t.search with
   | Some s ->
     t.input <- s.s_saved;
     t.cursor <- s.s_cursor
   | None -> ());
  t.search <- None

let search_accept (t : t) =
  let m = search_current t in
  if m <> "" then begin
    t.input <- m;
    t.cursor <- String.length m
  end;
  t.search <- None

let search_handle (t : t) (k : _) ~(ctrl : bool) =
  match t.search with
  | None -> ()
  | Some s ->
    (match k with
     | `Uchar u ->
       s.s_query <- s.s_query ^ utf8_of_uchar u;
       s.s_index <- 0
     | `ASCII c when not ctrl ->
       let c = if c >= 'A' && c <= 'Z' then Char.lowercase_ascii c else c in
       s.s_query <- s.s_query ^ String.make 1 c;
       s.s_index <- 0
     | `Backspace ->
       if s.s_query <> "" then
         s.s_query <-
           String.sub s.s_query 0
             (Par_code_text.cluster_before s.s_query
                (String.length s.s_query));
       s.s_index <- 0
     | `ASCII c when ctrl && (c = 'r' || c = 'R') ->
       s.s_index <- s.s_index + 1
     | `Arrow `Up -> s.s_index <- s.s_index + 1
     | `Arrow `Down -> s.s_index <- max 0 (s.s_index - 1)
     | `Enter -> search_accept t
     | `Escape -> search_cancel t
     | _ -> ())

let history_push (t : t) (line : string) =
  if String.trim line <> "" then begin
    t.history <- line :: List.filter (fun h -> h <> line) t.history;
    t.history <- List.filteri (fun i _ -> i < 200) t.history;
    save_history t
  end;
  t.hist_pos <- None;
  t.hist_draft <- None

(* v0.18.8: history navigation as a pure step so Up/Down can be tested
    without a terminal. [pos] is the index into [history] (newest first);
    [None] means the composer holds the draft, not history. *)
let history_step ~(history : string list) ~(pos : int option) (delta : int) :
    int option =
  let n = List.length history in
  if n = 0 then None
  else
    match pos with
    | None -> if delta > 0 then Some 0 else None
    | Some p ->
      let p' = p + delta in
      if p' < 0 then None else Some (min p' (n - 1))

(* v0.18.8: a multi-line composer moves the cursor between lines with
    Up/Down; [None] means the cursor is already on the boundary line, so the
    caller may enter or leave history. Columns are display columns, so a CJK
    or emoji line lines up. *)
let cursor_line_col (s : string) (cursor : int) : int * int =
  let cursor = min (max 0 cursor) (String.length s) in
  let line = ref 0 and col = ref 0 in
  for i = 0 to cursor - 1 do
    if s.[i] = '\n' then begin incr line; col := 0 end else incr col
  done;
  (!line, !col)

let offset_at_col (line : string) (want : int) : int =
  let n = String.length line in
  let i = ref 0 and w = ref 0 in
  while !i < n && !w < want do
    let k = max 1 (cluster_after line !i - !i) in
    let cw = text_width (String.sub line !i k) in
    if !w + cw > want then i := n
    else begin
      w := !w + cw;
      i := !i + k
    end
  done;
  min !i n

let move_cursor_vertical (input : string) (cursor : int) (delta : int) :
    int option =
  let lines = String.split_on_char '\n' input in
  let n_lines = List.length lines in
  let line, col_bytes = cursor_line_col input cursor in
  if delta < 0 && line = 0 then None
  else if delta > 0 && line >= n_lines - 1 then None
  else begin
    let starts =
      let start = ref 0 in
      List.map
        (fun l ->
           let here = !start in
           start := here + String.length l + 1;
           here)
        lines
    in
    let want =
      let cur = List.nth lines line in
      text_width (String.sub cur 0 (min col_bytes (String.length cur)))
    in
    let target = max 0 (min (n_lines - 1) (line + delta)) in
    let target_line = List.nth lines target in
    let offset = offset_at_col target_line want in
    Some (List.nth starts target + offset)
  end

let history_move (t : t) (delta : int) =
  match history_step ~history:t.history ~pos:t.hist_pos delta with
  | None ->
    (match t.hist_draft with
     | Some (text, cursor) ->
       t.hist_draft <- None;
       t.input <- text;
       t.cursor <- cursor
     | None -> ());
    t.hist_pos <- None
  | Some pos ->
    (match t.hist_pos with
     | None -> t.hist_draft <- Some (t.input, t.cursor)
     | Some _ -> ());
    (match List.nth_opt t.history pos with
     | Some text ->
       t.hist_pos <- Some pos;
       t.input <- text;
       t.cursor <- String.length text
     | None -> ())

(* ------------------------------------------------------------------ *)
(* Frame                                                               *)
(* ------------------------------------------------------------------ *)

let all_runs (t : t) ~(cols : int) :
    (string * Par_code_ui.style) list list =
  let entries = Array.to_list (Array.sub t.transcript 0 t.t_used) in
  List.concat_map (entry_runs ~cols ~verbosity:t.verbosity) entries
  @ (if t.tool_block = [] then []
     else block_runs_cached ~cols ~verbosity:t.verbosity (pending_block t))
  @ partial_runs t ~cols

let visible_runs (t : t) ~(height : int) :
    int * (int * (string * Par_code_ui.style) list) list =
  let cols = content_cols t in
  ensure_heights t;
  let pending =
    if t.tool_block = [] then []
    else block_runs_cached ~cols ~verbosity:t.verbosity (pending_block t)
  in
  let partial = partial_runs t ~cols in
  let total = t.heights_sum + List.length pending + List.length partial in
  let start = max 0 (min (total - height - t.scroll) total) in
  let rec drop k l =
    if k <= 0 then l else match l with [] -> [] | _ :: tl -> drop (k - 1) tl
  in
  let rec take k l =
    if k <= 0 then [] else match l with [] -> [] | h :: tl -> h :: take (k - 1) tl
  in
  let out = ref [] in
  let idx = ref start in
  let need = ref height in
  (* Walk the cached heights (not the rendered lines) to the first visible
     entry, then materialise only the entries the viewport needs. *)
  let i = ref 0 and off = ref start in
  while !i < t.t_used && !off >= t.heights.(!i) do
    off := !off - t.heights.(!i);
    incr i
  done;
  while !need > 0 && !i < t.t_used do
    let runs = entry_runs ~cols ~verbosity:t.verbosity t.transcript.(!i) in
    let slice = take !need (drop !off runs) in
    List.iter (fun r -> out := (!idx, r) :: !out) slice;
    idx := !idx + List.length slice;
    need := !need - List.length slice;
    off := 0;
    incr i
  done;
  if !need > 0 then begin
    let pend_off = if !i >= t.t_used then max 0 (!off - t.heights_sum) else 0 in
    let tail = drop pend_off (pending @ partial) in
    let slice = take !need tail in
    List.iter (fun r -> out := (!idx, r) :: !out) slice;
    idx := !idx + List.length slice
  end;
  (start, List.rev !out)

(* v0.15.6: a selected line renders in reverse video; the selection is stored
   in transcript coordinates so it survives scrolling and re-wrapping. *)
let selection_runs (t : t) (line : int)
    (runs : (string * Par_code_ui.style) list) =
  match t.sel with
  | None -> runs
  | Some (a, b) ->
    (match Par_code_selection.line_span a b line with
     | None -> runs
     | Some (from, to_) -> Par_code_selection.select_runs runs ~from ~to_)

(** v0.19.0 (#59): where the hardware cursor belongs inside the composer.
    [lead] is the prompt/continuation indent; [cursor_col] is the byte offset
    in [line]. Horizontal scrolling mirrors [scroll_before] so the cursor stays
    over the same character the frame paints. *)
let composer_cursor ~(width : int) ~(height : int) ~(top : int) ~(lead : string)
    ~(line : string) ~(cursor_col : int) : int * int =
  let cursor_col = min (max 0 cursor_col) (String.length line) in
  let before = String.sub line 0 cursor_col in
  let _, cur, _ = cursor_split line cursor_col in
  let avail = max 1 (width - text_width lead) in
  let before, _ = scroll_before ~avail ~before ~cur in
  let x = text_width lead + text_width before in
  (min (max 0 x) (max 0 (width - 1)),
   min (max 0 top) (max 0 (height - 1)))

let modal_hint ~(total : int) ~(visible : int) ~(scroll : int)
    ~(shown : int) : string =
  if total <= visible then
    "  [enter] deny · [esc] deny · ctrl-c cancels the turn"
  else
    Printf.sprintf "  [enter] deny · lines %d-%d of %d · pgup/pgdn"
      (scroll + 1) (scroll + shown) total

let frame (t : t) : Notty.image =
  let open Notty in
  let open Notty.I in
  let w, h = screen_size t in
  (* Multi-line input (Alt+Enter inserts a newline): show at most six rows and
     keep the cursor's row in view. *)
  let input_lines =
    match String.split_on_char '\n' t.input with [] -> [ "" ] | ls -> ls
  in
  let empty_composer =
    t.input = "" && t.editing && t.modal = None && t.picker = None
    && t.search = None
  in
  let n_lines = List.length input_lines in
  let cursor_line, cursor_col =
    let before = String.sub t.input 0 t.cursor in
    let ls = String.split_on_char '\n' before in
    let n = List.length ls in
    (n - 1, String.length (List.nth ls (n - 1)))
  in
  let max_input_h = 6 in
  (* v0.15.4: a six-row composer must not squeeze the status bar off a short
     terminal — keep at least one body row plus the status line and the rule. *)
  let input_h =
    max 1 (min (min max_input_h n_lines) (max 1 (h - 4)))
  in
  let first_line = max 0 (min (cursor_line - input_h + 1) (n_lines - input_h)) in
  (* v0.15.4: the frame must fit the window. On a short terminal (a phone with a
     large font, a small split) the fixed rows used to push the input line and
     the status bar off the bottom, so you could not see what you typed. Room
     is handed out in order: input and status always, then header, composer,
     menu, and whatever is left is the body. *)
  let menu_wanted = min 6 (List.length t.menu) in
  let queued_wanted =
    match t.queued with
    | [] -> 0
    | [ _ ] -> 2
    | _ -> 3
  in
  let recovery_banner =
    Par_code_recovery.banner ~now:(Unix.gettimeofday ()) ~width:w
      ~orphans:t.recovery_orphans
      ~restore_available:t.recovery_restore_available
  in
  let guidance = Par_code_recovery.guidance ~width:w ~orphans:t.recovery_orphans
      ~restore_available:t.recovery_restore_available in
  let recovery_wanted = match recovery_banner with
    | Some _ -> 1 + List.length guidance
    | None -> 0 in
  let queue_wanted = recovery_wanted + queued_wanted in
  let header_h, composer_h, queue_h, menu_h, body_h =
    layout_heights ~height:h ~input_h
      ~header_wanted:(t.header <> "")
      ~composer_wanted:(t.composer_label <> "")
      ~menu_wanted ~queue_wanted
  in
  (* v0.18.11: on a terminal too short for the full frame, the fixed rows
     themselves shrink; a body of zero rows is legal here. *)
  let status_visible = status_row_visible ~height:h in
  let rule_visible = rule_row_visible ~height:h in
  let cursor_top =
    header_h + body_h + composer_h + menu_h + queue_h
    + (cursor_line - first_line)
  in
  let menu_rows =
    let n = List.length t.menu in
    let visible = min n menu_h in
    if visible <= 0 then []
    else begin
      let first = max 0 (min (t.menu_index - visible + 1) (n - visible)) in
      List.filteri (fun i _ -> i >= first && i < first + visible) t.menu
      |> List.mapi (fun j (cmd, desc) ->
           let i = first + j in
           let selected = i = t.menu_index in
           let sty =
             if selected then
               Par_code_ui.style ~fg:Par_code_ui.Green ~bold:true ()
             else Par_code_ui.no_style
           in
           I.hsnap ~align:`Left w
             (I.string (attr_of_style sty)
                (sanitize_text
                   ((if selected then " \xe2\x96\xb8 " else "   ")
                    ^ cmd
                    ^ String.make (max 1 (16 - String.length cmd)) ' '
                    ^ desc))))
    end
  in
  (* v0.15.6: prompts queued during a turn get a dock of their own above the
     composer. Two are shown in full, the rest as a count; Ctrl-U withdraws the
     newest before it is delivered. *)
  let queue_start = header_h + body_h + composer_h + menu_h in
  let recovery_rows =
    match recovery_banner with
    | None -> []
    | Some banner ->
      t.recovery_hits <-
        if queue_h < 1 then []
        else
          List.map
            (fun (span : Par_code_recovery.action_span) ->
              { rh_row = queue_start;
                rh_start = span.start_col;
                rh_end = span.end_col;
                rh_action = span.action })
            banner.spans;
      I.hsnap ~align:`Left w
        (I.string A.(fg yellow ++ st bold) (sanitize_text banner.text))
      :: List.map (fun line -> I.string A.(fg lightwhite) line) guidance
  in
  if recovery_banner = None then t.recovery_hits <- [];
  let queued_rows =
    match t.queued with
    | [] -> []
    | msgs ->
      let shown =
        List.filteri (fun i _ -> i < 2) msgs
        |> List.map (fun msg ->
               I.hsnap ~align:`Left w
                 (I.string A.(fg lightblack)
                    (sanitize_text (" \xe2\x8f\xb3 queued \xc2\xb7 " ^ preview_text msg))))
      in
      let more = List.length msgs - 2 in
      if more > 0 then
        shown
        @ [ I.hsnap ~align:`Left w
              (I.string A.(fg lightblack)
                 (sanitize_text (Printf.sprintf " \xe2\x8f\xb3 … %d more queued \xc2\xb7 Ctrl-U withdraw" more))) ]
      else
        shown
        @ [ I.hsnap ~align:`Left w
              (I.string A.(fg lightblack)
                 (sanitize_text "   Ctrl-U withdraws the newest")) ]
  in
  let queue_rows =
    List.filteri (fun i _ -> i < queue_h) (recovery_rows @ queued_rows)
  in
  (* v0.15.4: a drag keeps adding to [scroll]; without a ceiling, scrolling
     past the top left a large value behind and the next drag down appeared
     stuck. Clamp before drawing. *)
  (match t.replay with
   | Some history when t.scroll > 0 && Par_code_history.has_more history
                       && t.scroll + body_h >= line_count t ->
     ignore (prepend_history t history)
   | _ -> ());
  let total = line_count t in
  t.scroll <-
    scroll_after_layout ~scroll:t.scroll ~total ~body:body_h
      ~prev_total:t.last_total ~prev_body:t.last_body_h;
  t.last_total <- total;
  t.last_body_h <- body_h;
  let max_top = max 0 (total - body_h) in
  if t.scroll > max_top then t.scroll <- max_top;
  let body =
    if body_h <= 0 then begin
      t.view <- None;
      I.empty
    end else begin
    let start, lines = visible_runs t ~height:body_h in
    (* v0.15.6: remember which transcript lines this frame shows, so a mouse
       row maps back to the line the pointer is over. *)
    t.view <- Some (start, header_h, body_h);
    I.vcat
      (List.map
         (fun (idx, runs) -> runs_to_image (selection_runs t idx runs))
         lines)
    |> fun img ->
    I.vsnap ~align:`Top body_h
      (I.pad ~l:gutter ~r:0 img)
    (* The bar is pinned to the last column: without the snap its position
       followed the widest line of whatever was on screen, which made it drift
       left as new content arrived. *)
    |> fun img -> I.hsnap ~align:`Left (max 1 (w - 1)) img
    end
  in
  (* v0.15.1 visual pass 2: a one-column scroll indicator on the right edge.
     It only appears when the transcript is taller than the view, so the frame
     stays quiet in the common case. *)
  let body =
    if total <= body_h || body_h <= 0 then body
    else begin
      let thumb = max 1 (body_h * body_h / total) in
      let top =
        ((max_top - min t.scroll max_top) * (body_h - thumb)) / max 1 max_top
      in
      let bar =
        I.vcat
          (List.init body_h (fun i ->
               I.string
                 A.(fg (if i >= top && i < top + thumb then lightwhite else lightblack))
                 (if i >= top && i < top + thumb then "█" else "│")))
      in
      I.hcat [ body; bar ]
    end
  in
  let input_line =
    t.cursor_pos <- None;
    let input_visible = t.modal = None && t.picker = None && t.editing in
    match t.search with
    | Some s ->
      I.vsnap ~align:`Bottom input_h
        (I.hsnap ~align:`Left w
           (I.string A.(fg cyan)
              (sanitize_text
                 (search_line ~width:w ~query:s.s_query
                    ~current:(search_current t)))))
    | None ->
    let indent = " " ^ t.prompt in
    let cont_indent = String.make (String.length indent) ' ' in
    (* The placeholder is chrome, not input text: it lives on the composer's
       top border so a terminal-drawn IME preedit at the input cursor cannot
       overlap it. The input row below is only the prompt and cursor. *)
    if empty_composer then begin
      t.cursor_pos <-
        Some
          ( min (text_width indent) (max 0 (w - 1)),
            min (max 0 cursor_top) (max 0 (h - 1)) );
      I.hsnap ~align:`Left w
        (I.string A.(fg green ++ st bold) (sanitize_text indent))
    end
    else if t.secret_input then begin
      (* v0.20.2: bullets only; the key never reaches the frame or the
         terminal's own echo (the composer is drawn by notty). *)
      let bullets =
        String.concat "" (List.init (utf8_count t.input) (fun _ -> "•"))
      in
      let avail = max 0 (w - text_width indent) in
      let shown = prefix_within bullets avail in
      if input_visible then
        t.cursor_pos <-
          Some
            ( min (max 0 (text_width indent + text_width shown)) (max 0 (w - 1)),
              min (max 0 cursor_top) (max 0 (h - 1)) );
      I.hsnap ~align:`Left w
        (I.hcat
           [ I.string A.(st bold) (sanitize_text indent)
             ; I.string A.empty (sanitize_text shown) ])
    end
    else
    let rows =
      List.filteri
        (fun i _ -> i >= first_line && i < first_line + input_h)
        input_lines
      |> List.mapi (fun j line ->
             let i = first_line + j in
             let lead = if i = 0 then indent else cont_indent in
             if i = cursor_line then begin
               let before, cur, rest = cursor_split line cursor_col in
               let avail = max 1 (w - text_width lead) in
               let before, _ = scroll_before ~avail ~before ~cur in
               let rest_w = max 0 (avail - text_width before - text_width cur) in
               let rest = prefix_within rest rest_w in
               if input_visible then
                 t.cursor_pos <-
                   Some
                     (composer_cursor ~width:w ~height:h ~top:cursor_top
                        ~lead ~line ~cursor_col);
               I.hsnap ~align:`Left w
                 (I.hcat
                    [ I.string A.(st bold) (sanitize_text (lead ^ before))
                      ; I.string A.(st reverse) (sanitize_text cur)
                      ; I.string A.empty (sanitize_text rest) ])
             end else
               I.hsnap ~align:`Left w
                 (I.string A.empty (sanitize_text (lead ^ line))))
    in
    I.vcat rows
  in
  let status =
    let hint =
      if t.last_key = "" then "" else Printf.sprintf "  [%s]" t.last_key
    in
    (* The scroll position goes first: a long bar would otherwise clip it, and
       it is the one field that explains why the transcript is not at the end. *)
    let scroll_hint =
      if t.scroll = 0 then "" else Printf.sprintf "↑%d · " t.scroll
    in
    let text =
      match t.busy, t.status with
      | "", s -> s
      | b, "" -> b
      | b, s -> b ^ " · " ^ s
    in
    (* v0.15.6: while the pointer is selecting, the bar says what the drag
       does instead of the usual facts. *)
    let text =
      if t.select_mode then "select · drag to copy · Ctrl-X/Esc exit"
      else text
    in
    let permission = Par_code_permission_menu.status_prefix () in
    let left = " " ^ scroll_hint ^ permission ^ text ^ hint in
    (* v0.18.3 visual pass: the bar carries hierarchy — model bold, mode in
       its colour, the rest quiet — instead of one grey run. *)
    let styled_status (s : string) =
      let segs = Str.split (Str.regexp_string " │ ") s in
      let one i seg =
        let attr =
          if i = 0 then A.(fg lightwhite ++ st bold)
          else if String.starts_with ~prefix:"build" seg then A.(fg green ++ st bold)
          else if String.starts_with ~prefix:"plan" seg then A.(fg yellow ++ st bold)
          else A.(fg lightblack)
        in
        I.string attr (sanitize_text seg)
      in
      let rec go i = function
        | [] -> []
        | [ x ] -> [ one i x ]
        | x :: tl ->
          one i x :: I.string A.(fg lightblack) " │ " :: go (i + 1) tl
      in
      I.hcat (go 0 segs)
    in
    (* v0.15.1: while a turn runs, the right edge says how to stop it. *)
    let left_w = text_width left in
    (* A long bar wins: the hint is dropped rather than clipping the facts. *)
    let right =
      status_right_hint ~interruptible:t.busy_interruptible
        ~modal_open:(t.modal <> None) ~busy:t.busy
        ~turn_active:t.turn_active ~has_input:(String.trim t.input <> "")
        ~left_w ~width:w
    in
    let gap = max 1 (w - left_w - text_width right) in
    let left_img =
      I.hcat
        [ I.string A.empty " "
        ; (if scroll_hint = "" then I.empty
           else I.string A.(fg yellow) (sanitize_text scroll_hint))
        ; I.string A.(fg cyan ++ st bold) permission
        ; styled_status text
        ; (if hint = "" then I.empty
           else I.string A.(fg lightblack) (sanitize_text hint)) ]
    in
    I.hsnap ~align:`Left w
      (I.hcat
         [ left_img
         ; I.string A.empty (String.make gap ' ')
         ; I.string A.(fg lightblack) (sanitize_text right) ])
  in
  (* v0.18.11: a two-row terminal still has room for the status bar; the
     frame drops it only when the input itself would lose a row. *)
  let status = if status_visible then status else I.empty in
  let rule =
    I.string A.(fg lightblack) (String.concat "" (List.init w (fun _ -> "─")))
  in
  let body =
    let inner_w =
      match t.modal with
      | Some { m_items = Some _; _ } -> max 1 (w - 4)
      | _ -> modal_inner_width ~width:w
    in
    let box ~title ~rows ~footer =
      let border l r =
        I.string A.(fg lightblack)
          (l ^ String.concat "" (List.init inner_w (fun _ -> "─")) ^ r)
      in
      (* v0.15.1: one visual language for every box — the title carries the
         accent and the weight, body rows are plain, the key legend is dim.
         v0.15.6: rows carry their own style so a diff can be red/green. *)
      let row0 (sty : Par_code_ui.style) s =
        I.hcat
          [ I.string A.(fg lightblack) "│"
            ; I.hsnap ~align:`Left inner_w
                (I.string (attr_of_style sty) (sanitize_text s))
            ; I.string A.(fg lightblack) "│" ]
      in
      let styled_row (s, sty) = row0 sty s in
      let rec take k l =
        if k <= 0 then []
        else match l with [] -> [] | h :: tl -> h :: take (k - 1) tl
      in
      (* v0.18.8: one capacity calculation for title, separator, footer and
         body — the caller uses the same function to page the body. *)
      let title_h, show_separator, footer_h, cap =
        box_capacity ~body_h ~title_h:(List.length title)
          ~footer_h:(List.length footer)
      in
      let title = take title_h title in
      let footer = take footer_h footer in
      let n = List.length rows in
      let rows =
        if n <= cap then rows
        else if cap <= 1 then take cap rows
        else
          take (cap - 1) rows
          @ [ ( Printf.sprintf "  … (%d more lines)" (n - cap + 1),
                Par_code_ui.style ~dim:true () ) ]
      in
      let content =
        I.vcat
          (border "┌" "┐"
           :: List.map styled_row title
           @ (if show_separator then [ border "├" "┤" ] else [])
           @ List.map styled_row rows
           @ List.map styled_row footer
           @ [ border "└" "┘" ])
      in
      (* v0.18.8: a short box is centred in the body area; the offset lets the
         frame turn a tapped row back into the option it painted. *)
      let content_h = List.length title + (if show_separator then 1 else 0)
                      + List.length rows + List.length footer + 2 in
      let top_pad = max 0 ((body_h - content_h) / 2) in
      (I.vsnap ~align:`Middle body_h (I.hsnap ~align:`Middle w content),
       top_pad, title_h, show_separator, List.length rows)
    in
    match t.modal, t.picker with
    | None, None -> body
    | None, Some p ->
      let all = picker_items p in
      let total = List.length all in
      (* v0.18.8: the box names the row budget; the picker must not assume it
         can paint 12 rows and then be cropped. v0.18.11: when the window fits
         no row at all, say so and make Enter refuse the hidden selection. *)
      let notes = List.concat_map (wrap_text ~cols:inner_w) p.p_notes in
      let _, _, footer_h, cap =
        box_capacity ~body_h ~title_h:(1 + List.length notes) ~footer_h:1 in
      let cap_rows = max 0 cap in
      p.p_visible <- cap_rows;
      let visible = min 12 (min total (max 1 cap_rows)) in
      let last = max 0 (total - 1) in
      let p_index = min (max 0 p.p_index) last in
      let first =
        max 0 (min (p_index - visible + 1) (max 0 (total - visible)))
      in
      let items =
        if total = 0 then
          [ ("   (no match)", Par_code_ui.style ~dim:true ()) ]
        else if cap_rows = 0 then []
        else
          List.filteri (fun i _ -> i >= first && i < first + visible) all
          |> List.mapi (fun j s ->
                 let i = first + j in
                 ( (if i = p_index then " ▸ " else "   ") ^ s,
                   Par_code_ui.style ~bold:true () ))
      in
      let title =
        picker_title ~title:p.p_title ~query:p.p_query ~too_small:(cap_rows = 0)
          ~inner_w:(modal_inner_width ~width:w)
      in
      let footer =
        if footer_h <= 0 then []
        else
          [ (picker_footer ~inner_w:(modal_inner_width ~width:w),
             Par_code_ui.style ~dim:true ()) ]
      in
      let img, _, _, _, _ =
        box
          ~title:((title, Par_code_ui.style ~fg:Par_code_ui.Cyan ~bold:true ())
                  :: List.map (fun s -> s, Par_code_ui.no_style) notes)
          ~rows:items ~footer
      in
      img
    | Some m, _ ->
      let leading_spaces s =
        let n = ref 0 in
        while !n < String.length s && s.[!n] = ' ' do incr n done;
        !n
      in
      let wrapped_with (s, sty) =
        let lead = leading_spaces s in
        let body = String.sub s lead (String.length s - lead) in
        let indent = " " ^ String.make lead ' ' in
        wrap_text ~cols:(max 8 (inner_w - 1 - lead)) body
        |> List.map (fun l -> (indent ^ l, sty))
      in
      let title_sty = Par_code_ui.style ~fg:Par_code_ui.Cyan ~bold:true () in
      let title_rows, review_rows =
        match m.m_items with
        | None -> wrapped_with (m.title, title_sty), None
        | Some items ->
          let selected = Array.fold_left (fun n v -> if v then n + 1 else n) 0 m.m_selected in
          let label, lines = List.nth items m.m_cursor in
          let title = Printf.sprintf "%s · %d/%d · %d selected · pending"
              m.title (m.m_cursor + 1) (List.length items) selected in
          let mark = if m.m_selected.(m.m_cursor) then "[x]" else "[ ]" in
          let header = Printf.sprintf " > %s %s" mark label in
          let style = Par_code_ui.style ~bold:true () in
          let rows = [(" " ^ title, title_sty);
                      (truncate_to_width ~width:inner_w header, style)] in
          let lines =
            if text_width header > inner_w then (label, style) :: lines
            else match lines with
              | (first, _) :: rest when first = label && rest <> [] -> rest
              | _ -> lines
          in
          rows, Some lines
      in
      let body_rows =
        match review_rows with
        | Some rows ->
          List.concat_map (fun (line, sty) ->
            wrap_text ~cols:(max 1 (inner_w - 2)) line
            |> List.map (fun part -> (" " ^ part, sty))) rows
        | None -> List.concat_map wrapped_with m.body
      in
      (* v0.18.8: one row per option so a tap can answer, plus a hint row that
         also reports the scroll position of a long body. *)
      let option_rows =
        match review_rows with
        | Some _ ->
          [ (" ↑↓ item   PgUp/PgDn diff   Space toggle   A all   N none",
              Par_code_ui.style ~dim:true ()) ]
        | None ->
          List.map
            (fun (k, label) ->
               (Printf.sprintf "  [%s] %s" k label,
                Par_code_ui.style ~bold:true ()))
            m.options
      in
      let _, _, _, cap =
        box_capacity ~body_h ~title_h:(List.length title_rows)
          ~footer_h:(List.length option_rows + 1)
      in
      m.m_total <- List.length body_rows;
      m.m_visible <- max 0 cap;
      m.m_scroll <-
        scroll_offset ~scroll:m.m_scroll ~total:m.m_total ~visible:m.m_visible;
      let rec drop k l =
        if k <= 0 then l else match l with [] -> [] | _ :: tl -> drop (k - 1) tl
      in
      let rec take k l =
        if k <= 0 then []
        else match l with [] -> [] | h :: tl -> h :: take (k - 1) tl
      in
      let shown = take m.m_visible (drop m.m_scroll body_rows) in
      let hint =
        match review_rows with
        | Some _ ->
          Printf.sprintf " y apply   n/Enter/Esc deny   s future edits   %d-%d/%d"
            (m.m_scroll + 1) (m.m_scroll + List.length shown) m.m_total
        | None ->
          modal_hint ~total:m.m_total ~visible:m.m_visible ~scroll:m.m_scroll
            ~shown:(List.length shown)
      in
      let footer =
        option_rows @ [ (hint, Par_code_ui.style ~dim:true ()) ]
      in
      let img, top_pad, title_h, sep, body_used =
        box ~title:title_rows ~rows:shown ~footer
      in
      (* The footer follows the title, separator and body rows. Only record
         hit rows when the whole box fit; a cropped frame cannot map taps. *)
      let title_h', sep', footer_h', _ =
        box_capacity ~body_h ~title_h:(List.length title_rows)
          ~footer_h:(List.length footer)
      in
      let content_h =
        title_h' + (if sep' then 1 else 0) + body_used + footer_h' + 2
      in
      if content_h <= body_h then begin
        let option_top =
          header_h + top_pad + 1 + title_h + (if sep then 1 else 0)
          + body_used
        in
        t.modal_option_rows <-
          List.mapi
            (fun i (k, _) -> (option_top + i, k))
            m.options
      end else t.modal_option_rows <- [];
      img
  in
  let header =
    if header_h = 0 then I.empty
    else
      let base = " " ^ t.header in
      (* v0.18.3 visual pass: the title line is typographic, not one grey
         string — bold name, dim version, accent for the project. *)
      let title_line =
        match Str.bounded_split (Str.regexp_string " · ") t.header 2 with
        | [ left; right ] ->
          let left = String.trim left in
          let right = String.trim right in
          let name, ver =
            match String.split_on_char ' ' left with
            | name :: rest when rest <> [] -> (name, String.concat " " rest)
            | _ -> (left, "")
          in
          I.hcat
            [ I.string A.(fg lightwhite ++ st bold) (sanitize_text (" " ^ name))
            ; I.string A.(fg lightblack)
                (sanitize_text (" " ^ ver ^ " \xc2\xb7 "))
            ; I.string A.(fg cyan) (sanitize_text right) ]
        | _ -> I.string A.(fg lightblack) (sanitize_text base)
      in
      let line =
        match toast_message t with
        | None -> title_line
        | Some msg ->
          let label = sanitize_text msg in
          let pad = Stdlib.max 1 (w - text_width base - text_width label - 1) in
          I.hcat
            [ title_line
            ; I.string A.empty (String.make pad ' ')
            ; I.string A.(fg green) label ]
      in
      let second =
        match t.replay with
        | None -> rule
        | Some history ->
          I.hsnap ~align:`Left w
            (I.string A.(fg lightblack) (sanitize_text (" " ^ Par_code_history.label history)))
      in
      I.vcat [ I.hsnap ~align:`Left w line; second ]
  in
  let composer =
    if composer_h = 0 then I.empty
    else
      let border_w = Stdlib.max 1 (w - 1) in
      let top = "╭─ " in
      let base_label =
        truncate_to_width ~width:(Stdlib.max 0 (border_w - 5)) t.composer_label
      in
      let empty_hint =
        if empty_composer then
          let room =
            Stdlib.max 0 (border_w - 10 - text_width base_label)
          in
          placeholder_text ~lead_w:0 ~width:room
        else ""
      in
      let label =
        if empty_hint = "" then base_label
        else
          truncate_to_width ~width:(Stdlib.max 0 (border_w - 5))
            (base_label ^ " · " ^ empty_hint)
      in
      let label_attr =
        if String.starts_with ~prefix:"plan" base_label then A.(fg yellow ++ st bold)
        else A.(fg green ++ st bold)
      in
      let rest = " " in
      let used = text_width (top ^ label ^ rest) in
      let pad = Stdlib.max 0 (border_w - used - 1) in
      I.hsnap ~align:`Left border_w
        (I.hcat
           [ I.string A.(fg lightblack) top
           ; I.string label_attr (sanitize_text label)
           ; I.string A.(fg lightblack)
               (rest ^ String.concat "" (List.init pad (fun _ -> "─")) ^ "╮") ])
  in
  (* The composer's top border opens the box; the rule below the input closes
     it, so the input sits inside the frame instead of floating under a rule. *)
  let bottom_rule =
    if not rule_visible then I.empty
    else if composer_h = 0 then rule
    else
      let border_w = Stdlib.max 1 (w - 1) in
      I.hsnap ~align:`Left border_w
        (I.string A.(fg lightblack)
           ("\xe2\x95\xb0"
            ^ String.concat "" (List.init (Stdlib.max 0 (border_w - 2)) (fun _ -> "\xe2\x94\x80"))
            ^ "\xe2\x95\xaf"))
  in
  header <-> I.vsnap ~align:`Top body_h body <-> composer <-> I.vcat menu_rows
  <-> I.vcat queue_rows
  <-> input_line <-> bottom_rule <-> status

(** v0.14.0 S2: Ctrl-C follows Claude Code — with input it clears the line, with
    an empty line a second press within two seconds exits. Ctrl-D exits from an
    empty line, Esc clears the line. *)
let ctrl_c (t : t) =
  if t.cancel_on_escape then begin
    t.input <- "";
    t.cursor <- 0;
    t.line_cancelled <- true
  end else
  let now = Unix.gettimeofday () in
  if t.input <> "" then begin
    t.input <- "";
    t.cursor <- 0;
    t.last_ctrl_c <- Some now;
    t.status <- "input cleared — Ctrl-C again to exit"
  end else
    match t.last_ctrl_c with
    | Some at when now -. at < 2.0 ->
      t.running <- false;
      t.submitted <- None
    | _ ->
      t.last_ctrl_c <- Some now;
      t.status <- "press Ctrl-C again to exit"

(* v0.15.7: a Ctrl-C that interrupts a turn also prepares the idle exit
   ladder. Without this the next press only cleared the input and a second
   one was needed, so a user pressing Ctrl-C to stop a stuck turn saw the
   session "not exiting" for several presses. *)
let note_turn_interrupt (t : t) =
  t.input <- "";
  t.cursor <- 0;
  t.last_ctrl_c <- Some (Unix.gettimeofday ())

(* v0.15.6: selection mode for a terminal without a Shift key (a phone):
   Ctrl-X turns a plain drag into a text selection. *)
let toggle_select_mode (t : t) =
  t.select_mode <- not t.select_mode;
  if not t.select_mode then begin
    t.sel <- None;
    t.selecting <- false
  end;
  t.last_key <- ""

(* v0.15.6: the echo a sent message leaves in the transcript, shared by the
   normal submit path and a steer sent during a turn. *)
let answer_modal (t : t) (answer : string option) =
  t.modal_answer <- answer;
  t.modal <- None

let echo_user_line (t : t) (line : string) =
  (if t.partial <> "" then end_line t);
  (if t.tool_block <> [] then flush_tools t);
  if String.trim line <> "" then begin
    for _ = 1 to turn_gap do
      (* v0.18.8: [text ""] is an empty image with no row; a single space is a
         row that the renderer trims to blank. Without it the gap loop added
         height zero and turns ran together. *)
      append t (Par_code_ui.text " ")
    done;
    append t
      (Par_code_ui.textf "\xe2\x80\xba %s" line
         ~style:(Par_code_ui.style ~fg:Par_code_ui.Green ~bold:true ()))
  end

let handle_key (t : t) ~(page : int) ((k, mods) : Notty.Unescape.key) =
  let ctrl = List.mem `Ctrl mods in
  if t.pasting then begin
    (* Inside bracketed paste every byte is text: Enter must insert a newline,
       not submit the line. *)
    (match k with
     | `ASCII c -> put_back t (String.make 1 c)
     | `Enter -> put_back t "\n"
     | `Tab -> put_back t "\t"
     | _ -> ())
  end else
  match t.modal, t.search with
  | Some modal, _ when Option.is_some modal.m_items ->
    let items = Option.get modal.m_items in
    let last = max 0 (List.length items - 1) in
    (match k, mods with
     | `ASCII c, mods
       when ((List.mem `Ctrl mods && (c = 'c' || c = 'C'))
              || c = '\003') ->
       if t.turn_active || t.busy <> "" then begin
         t.cancel_requested <- true;
         note_turn_interrupt t
       end;
       answer_modal t None
     | (`Escape | `Enter), _ -> answer_modal t None
     | `ASCII 'n', _ -> answer_modal t None
     | (`Arrow `Up | `ASCII 'k'), _ ->
       if modal.m_cursor > 0 then begin
         modal.m_cursor <- modal.m_cursor - 1;
         modal.m_scroll <- 0
       end
     | (`Arrow `Down | `ASCII 'j'), _ ->
       if modal.m_cursor < last then begin
         modal.m_cursor <- modal.m_cursor + 1;
         modal.m_scroll <- 0
       end
     | `Page (`Up | `Down as dir), _ ->
       let step = max 1 (modal.m_visible - 1) in
       modal.m_scroll <- scroll_offset
         ~scroll:(modal.m_scroll + (if dir = `Up then -step else step))
         ~total:modal.m_total ~visible:modal.m_visible
     | _ when modal.m_visible = 0 -> ()
     | (`ASCII ' ' | `ASCII '\t'), _ ->
       if Array.length modal.m_selected > 0 then begin
         let i = modal.m_cursor in
         modal.m_selected.(i) <- not modal.m_selected.(i)
       end
     | (`ASCII 'A' | `ASCII 'a'), _ ->
       Array.fill modal.m_selected 0 (Array.length modal.m_selected) true
     | `ASCII 'N', _ ->
       Array.fill modal.m_selected 0 (Array.length modal.m_selected) false
     | (`ASCII 'y' | `ASCII 'Y'), _ ->
       if Array.exists Fun.id modal.m_selected then begin
         answer_modal t (Some "y")
       end
     | (`ASCII 's' | `ASCII 'S'), _ ->
       answer_modal t (Some "s")
     | _ -> ())
  | Some modal, _ ->
    (* A modal owns the keyboard: only its keys, Esc, and Ctrl-C matter. *)
    (match k, mods with
     | `ASCII c, mods
       when ((List.mem `Ctrl mods && (c = 'c' || c = 'C'))
              || c = '\003') ->
       (* Ctrl-C denies this step and cancels the active run (a turn, or a
          command like /distill that raised the modal). *)
       if t.turn_active || t.busy <> "" then begin
         t.cancel_requested <- true;
         note_turn_interrupt t
       end;
       t.modal_answer <- None;
       t.modal <- None
     | `Enter, _ ->
       (* v0.18.8: the footer says [Enter] deny; make Enter deny. *)
       answer_modal t (modal_enter_answer ~options:modal.options)
     | `Page `Up, _ ->
       modal.m_scroll <-
         scroll_offset ~scroll:(modal.m_scroll - 10) ~total:modal.m_total
           ~visible:modal.m_visible
     | `Page `Down, _ ->
       modal.m_scroll <-
         scroll_offset ~scroll:(modal.m_scroll + 10) ~total:modal.m_total
           ~visible:modal.m_visible
     | _ ->
       let key =
         match k with
         | `Escape -> Some ""
         | `ASCII c ->
           let c = if c >= 'A' && c <= 'Z' then Char.lowercase_ascii c else c in
           Some (String.make 1 c)
         | _ -> None
       in
       (match key with
        | Some "" ->
          answer_modal t None
        | Some k when List.mem_assoc k modal.options ->
          answer_modal t (Some k)
        | _ -> ignore ctrl))
  | None, Some _ -> search_handle t k ~ctrl
  | None, None ->
  let ascii = match k with `ASCII c -> Some c | _ -> None in
  let recovery_key =
    if t.recovery_orphans = [] || t.input <> "" then None
    else
      match k, mods with
      | (`ASCII 'r' | `ASCII 'R'), mods when List.mem `Meta mods ->
        Some Par_code_recovery.Continue
      | (`ASCII 'o' | `ASCII 'O'), mods when List.mem `Meta mods ->
        Some Par_code_recovery.Restore_only
      | (`ASCII 'd' | `ASCII 'D'), mods when List.mem `Meta mods ->
        Some Par_code_recovery.Discard
      | (`ASCII 'h' | `ASCII 'H'), mods when List.mem `Meta mods ->
        Some Par_code_recovery.Hide
      | _ -> None
  in
  if
    match recovery_key with
    | Some Par_code_recovery.Restore_only ->
      if t.recovery_restore_available then begin
        submit_recovery_action t Par_code_recovery.Restore_only;
        true
      end else false
    | Some action ->
      submit_recovery_action t action;
      true
    | None -> false
  then ()
  else if t.csi_drop then begin
    (* Dropping the tail of a split escape sequence (a mouse report arrives as
       ESC + "[<65;83;39M" when the terminal writes it in pieces). *)
    (match ascii with
     | Some c when (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c = '~' ->
       t.csi_drop <- false;
       (* The '[' of "ESC[<" can be delivered as text when the report is split
          inside that first fragment: take it back so a drag never leaves a
          stray bracket in the input line. *)
       let n = String.length t.input in
       if n > 0 && t.input.[n - 1] = '[' && t.cursor = n then begin
         t.input <- String.sub t.input 0 (n - 1);
         t.cursor <- n - 1
       end
     | _ -> ())
  end else begin
    (* ESC followed by "[" or "O" belongs to an escape sequence; ESC followed
       by anything else was a real Escape press. *)
    (match t.escape_at, ascii with
     | Some _, Some ('[' | 'O') ->
       t.escape_at <- None;
       t.csi_drop <- true
     | Some _, _ ->
       t.escape_at <- None;
       let input_was_empty = t.input = "" in
       if t.editing then begin
         t.input <- "";
         t.cursor <- 0
       end;
       if t.recovery_orphans <> [] && input_was_empty then
         clear_recovery_banner t
     | None, _ -> ());
  if not t.csi_drop then
  if t.editing || t.turn_active then
    match k with
    | `Arrow `Up when t.menu <> [] ->
      t.menu_index <- max 0 (t.menu_index - 1)
    | `Arrow `Down when t.menu <> [] ->
      t.menu_index <- min (List.length t.menu - 1) (t.menu_index + 1)
    | `Tab when t.menu <> [] ->
      (match List.nth_opt t.menu t.menu_index with
       | Some (value, _) -> accept_menu t value
       | None -> complete t)
    | `Enter when t.menu <> []
                   && (match List.nth_opt t.menu t.menu_index with
                       | Some (value, _) -> value <> String.trim t.input
                       | None -> false) ->
      (* Completes the highlighted entry; a second Enter runs/sends it. *)
      (match List.nth_opt t.menu t.menu_index with
       | Some (value, _) -> accept_menu t value
       | None -> ())
    | `Escape when t.menu <> [] ->
      t.menu <- [];
      t.menu_suppress <- true
    | `Enter when List.mem `Meta mods ->
      (* Alt+Enter: compose a multi-line message; Enter still submits. This
         must come before the turn_active arm, or Alt+Enter during a turn
         queues the line instead of inserting a newline. *)
      put_back t "\n"
    | `Enter
      when t.input <> ""
           && t.input.[String.length t.input - 1] = '\\' ->
      (* shell-style continuation: a trailing backslash starts a new line,
         for terminals/keyboards where Alt+Enter is awkward (a phone). It
         also applies while a turn runs, where the Enter arm below would
         otherwise queue it. *)
      let len = String.length t.input in
      t.input <- String.sub t.input 0 (len - 1) ^ "\n";
      t.cursor <- String.length t.input
    | `Enter when t.turn_active ->
      let line = t.input in
      if String.trim line <> "" then begin
        if not t.secret_input then echo_user_line t line;
        let expanded = expand_pastes t line in
        t.input <- "";
        t.cursor <- 0;
        if not t.secret_input && not t.skip_history_once then
          history_push t line;
        t.skip_history_once <- false;
        (* (unreleased): /exit and /quit are commands, not model input. Queuing
           them made quitting wait for a turn the provider can keep open long
           after its text has arrived. Treat them like the second Ctrl-C:
           cancel the turn and let the REPL exit when it unwinds. *)
        if String.trim line = "/exit" || String.trim line = "/quit" then begin
          t.cancel_requested <- true;
          t.running <- false;
          t.submitted <- None;
          note_turn_interrupt t
        end else if is_command_line expanded then
          (match t.on_command with
           | Some run when run expanded -> ()
           | _ -> queue_line t expanded)
        else queue_prompt t expanded
      end
    | `Enter ->
      let line = t.input in
      t.submitted <- Some (expand_pastes t line);
      t.input <- "";
      t.cursor <- 0;
      t.editing <- false;
      (* v0.15.4: a previous turn can end with an unfinished streamed line or
         an uncommitted tool block (interrupt, provider error). Those render
         *after* the transcript, so without this the new message appeared
         above the tail of the old answer. Commit them first. *)
      (if t.partial <> "" then end_line t);
      (if t.tool_block <> [] then flush_tools t);
      (* The frame owns the screen: once the input line clears, the message
         the user just sent would be gone. Keep it in the transcript, the way
         a shell keeps the command line it echoed. Secrets never appear. *)
      if not t.secret_input then echo_user_line t line
    | `Escape when t.select_mode ->
      t.select_mode <- false;
      t.sel <- None;
      t.selecting <- false
    | `Escape when t.cancel_on_escape ->
      t.input <- "";
      t.cursor <- 0;
      t.line_cancelled <- true
    | `Escape ->
      (* Hold the decision until the next key: a lone ESC is a key press, but
         the same byte starts every CSI sequence, and a terminal may write the
         rest of the sequence a moment later. *)
      t.escape_at <- Some (Unix.gettimeofday ())
    | `Backspace when ctrl || List.mem `Meta mods -> delete_word_back t
    | `Delete when ctrl || List.mem `Meta mods -> delete_word_forward t
    | `Arrow `Left when ctrl || List.mem `Meta mods ->
      t.cursor <- prev_word_start t.input t.cursor
    | `Arrow `Right when ctrl || List.mem `Meta mods ->
      t.cursor <- next_word_end t.input t.cursor
    | `Backspace -> delete_back t
    | `Delete -> delete_forward t
    | `Arrow `Left -> move_left t
    | `Arrow `Right -> move_right t
    | `Arrow `Up when List.mem `Shift mods -> t.scroll <- t.scroll + 1
    | `Arrow `Down when List.mem `Shift mods -> t.scroll <- max 0 (t.scroll - 1)
    | `Arrow `Up ->
      (match move_cursor_vertical t.input t.cursor (-1) with
       | Some c -> t.cursor <- c
       | None -> history_move t 1)
    | `Arrow `Down ->
      (match move_cursor_vertical t.input t.cursor 1 with
       | Some c -> t.cursor <- c
       | None -> history_move t (-1))
    | `Home when ctrl ->
      (* v0.18.9: jump the transcript, not the line, with Ctrl-Home. *)
      Option.iter (fun history -> ignore (prepend_history ~all:true t history)) t.replay;
      (match t.view with
       | Some (_, _, height) ->
         t.scroll <- max 0 (line_count t - height)
       | None -> t.scroll <- max 0 (line_count t - 1))
    | `End when ctrl -> t.scroll <- 0
    | `Home -> t.cursor <- 0
    | `End -> t.cursor <- String.length t.input
    | `Tab -> complete t
    | `Page `Up -> t.scroll <- t.scroll + page
    | `Page `Down -> t.scroll <- max 0 (t.scroll - page)
    | `ASCII c when ctrl ->
      (* notty delivers Ctrl-C as 'C' (0x43) with a Ctrl modifier, not 0x03. *)
      let c = if c >= 'A' && c <= 'Z' then Char.lowercase_ascii c else c in
      (match c with
       | 'c' | '\003' -> ctrl_c t
       | 'd' | '\004' ->
         if t.input = "" then begin
           t.running <- false;
           t.submitted <- None
         end
       | 'a' -> t.cursor <- 0
       | 'e' -> t.cursor <- String.length t.input
       | 'u' ->
         if t.turn_active && t.input = "" && t.queued <> [] then begin
           match withdraw_queued t with
           | Some line ->
             (* v0.18.12: withdrawing is a transient action; a toast keeps the
                transcript free of it, like the copy confirmation. *)
             show_toast t
               (Printf.sprintf "withdrawn: %s" (preview_text line))
           | None -> ()
         end else kill_to_start t
       | 'k' -> kill_to_end t
       | 'w' -> kill_word t
       | 'r' -> search_begin t
       | 'o' -> toggle_last_block t
       | 'x' -> toggle_select_mode t
       | 'p' ->
         (* v0.18.8: the palette opens from the idle reader, not mid-turn. *)
         if not t.turn_active then t.palette_requested <- true
       | _ -> ())
    | `ASCII c ->
      (* Control keys arrive as bare ASCII codes (Tab = 0x09, Ctrl-C = 0x03),
         not as a modified key: normalize them here. *)
      (match c with
       | '\t' -> complete t
       | '\003' -> ctrl_c t
       | '\004' ->
         if t.input = "" then begin
           t.running <- false;
           t.submitted <- None
         end
       | '\001' -> t.cursor <- 0
       | '\005' -> t.cursor <- String.length t.input
       | '\021' -> kill_to_start t
       | '\013' -> kill_to_end t
       | '\023' -> kill_word t
       | _ when Char.code c < 0x20 -> ()
       | _ -> put_back t (String.make 1 c))
    | `Uchar u ->
      put_back t (utf8_of_uchar u)
    | _ -> ()
  else
    match k with
    | `ASCII ('x' | 'X') when List.mem `Ctrl mods -> toggle_select_mode t
    | `Escape when t.select_mode ->
      t.select_mode <- false;
      t.sel <- None;
      t.selecting <- false
    | `ASCII ('q' | 'Q') -> t.running <- false
    | `ASCII 'j' -> t.scroll <- max 0 (t.scroll - 1)
    | `ASCII 'k' -> t.scroll <- t.scroll + 1
    | `ASCII 'g' -> t.scroll <- 0
    | `Arrow `Up -> t.scroll <- t.scroll + 1
    | `Arrow `Down -> t.scroll <- max 0 (t.scroll - 1)
    | `Page `Up -> t.scroll <- t.scroll + page
    | `Page `Down -> t.scroll <- max 0 (t.scroll - page)
    | _ ->
      t.last_key <-
        (match k with
         | `ASCII c -> String.make 1 c
         | `Uchar u -> Printf.sprintf "U+%04X" (Uchar.to_int u)
         | _ -> "special")
  end

let frame_sig (t : t) : string =
  let w, h = screen_size t in
  let sel =
    match t.sel with
    | None -> ""
    | Some ((a, b), (c, d)) -> Printf.sprintf "%d,%d:%d,%d" a b c d
  in
  Printf.sprintf "%dx%d|%d|%d|%d|%d|%s|%d|%d|%s|%s|%s|%b|%s|%b|%b|%s|%b|%d|%b|%d|%d"
    w h t.t_used (String.length t.partial) t.scroll
    (List.length t.tool_block) t.status t.menu_index (List.length t.menu)
    t.activity t.header (t.composer_label ^ Par_code_permission_menu.status_prefix ()) (t.picker <> None)
    (Option.value (toast_message t) ~default:"")
    (t.modal <> None) t.editing sel t.select_mode
    (List.length t.queued) t.turn_active (String.length t.input) t.cursor

let render_error_frame (t : t) (exn : exn) : Notty.image =
  let open Notty in
  let w, h = screen_size t in
  let message =
    sanitize_text ("TUI render failed: " ^ Printexc.to_string exn)
  in
  let inner_w = max 1 (w - 2) in
  let lines = wrap_text ~cols:(max 8 inner_w) message in
  let rec first n = function
    | [] -> []
    | _ when n <= 0 -> []
    | x :: xs -> x :: first (n - 1) xs
  in
  let rows = first (max 1 (min h 6)) lines in
  I.vcat
    (List.map
       (fun line ->
          I.hsnap ~align:`Left inner_w
            (I.string A.(fg red ++ st bold) line))
       rows)
  |> fun img -> I.pad ~l:1 ~t:0 ~r:1 img
  |> fun img -> I.vsnap ~align:`Middle (max 1 h) img

(* v0.18.11 (#49): an opt-in trace for a terminal that keeps an old frame
   after a resize; leaving the variable unset writes nothing. *)
let resize_log_path = Sys.getenv_opt "PAR_TUI_RESIZE_LOG"

let log_resize s =
  match resize_log_path with
  | None -> ()
  | Some path ->
    (try
       let oc = open_out_gen [ Open_append; Open_creat ] 0o600 path in
       Printf.fprintf oc "%.3f %s\n%!" (Unix.gettimeofday ()) s;
       close_out oc
     with _ -> ())

(* v0.18.11 (#49): on macOS a key whose frame produced no bytes can leave the
   pty's output stopped - later writes are accepted but the master reads
   nothing until another input event. TCOON is a no-op on a healthy pty and
   resumes a stopped one, so every paint clears that state first. *)
let resume_output () =
  (try Unix.tcflow Unix.stdout Unix.TCOON with _ -> ())

let render (t : t) =
  resume_output ();
  t.last_sig <- frame_sig t;
  (* v0.15.4: a SIGWINCH arriving mid-write interrupts the terminal write, and
     any frame-building fault is just a lost frame. Neither is worth the
     session. Keep a visible diagnostic frame and log distinct failures once
     so a bad transcript cannot turn into a silent blank terminal. *)
  try
    let size = screen_size t in
    log_resize (Printf.sprintf "render %dx%d" (fst size) (snd size));
    Notty_unix.Term.image t.term (frame t);
    (try Notty_unix.Term.cursor t.term t.cursor_pos with _ -> ());
    log_resize "painted";
    t.last_render_error <- ""
  with exn ->
    let message = Printexc.to_string exn in
    log_resize (Printf.sprintf "render failed: %s" message);
    if message <> t.last_render_error then
      Printf.eprintf "[tui] render: %s\n%!" message;
    t.last_render_error <- message;
    t.last_sig <- "";
    (try
       Notty_unix.Term.image t.term (render_error_frame t exn);
       (try Notty_unix.Term.cursor t.term None with _ -> ());
       log_resize "error frame painted"
     with e ->
       log_resize (Printf.sprintf "error frame failed: %s" (Printexc.to_string e)))

(** During a turn the REPL's own reader is not running. This drains pending
    events and reports an interrupt key (Esc, or Ctrl-C) without touching the
    input line; every other key is ignored. Modals keep their own reader. *)
(* One place for pointer scrolling: the wheel steps by three lines, a drag
   scrolls by however far the finger moved (content follows the finger). *)
(* v0.15.6: turn a mouse position into (transcript line, display column).
   [view] is set every frame; rows outside the body clamp to its edges so a
   drag can run past the bottom of the screen and still extend. *)
(* v0.18.9: an optional gesture log for the touch/selection investigation.
   SGR mouse events do not say whether they came from a finger, a mouse or a
   pen, so the only reliable way to design the default gesture is to record
   what a real device sends. Setting PAR_TUI_EVENT_LOG to a path appends one
   line per event; leaving it unset writes nothing and changes nothing. *)
let event_log_path = Sys.getenv_opt "PAR_TUI_EVENT_LOG"

let button_name (b : Notty.Unescape.button) : string =
  match b with
  | `Left -> "left"
  | `Middle -> "middle"
  | `Right -> "right"
  | `Scroll `Up -> "scroll-up"
  | `Scroll `Down -> "scroll-down"

let mods_name (mods : Notty.Unescape.mods) : string =
  let one = function `Ctrl -> Some "ctrl" | `Shift -> Some "shift" | `Meta -> Some "meta" in
  match List.filter_map one mods with
  | [] -> "none"
  | l -> String.concat "+" l

let describe_mouse ~(now : float) ~(ui : string)
    (((ev, (x, y), mods) : Notty.Unescape.mouse)) : string =
  let what =
    match ev with
    | `Press b -> "press-" ^ button_name b
    | `Drag -> "drag"
    | `Release -> "release"
  in
  Printf.sprintf "%.3f event=%s x=%d y=%d mods=%s ui=%s" now what x y
    (mods_name mods) ui

let log_event (line : string) =
  match event_log_path with
  | None -> ()
  | Some path ->
    (try
       let oc =
         open_out_gen [ Open_wronly; Open_creat; Open_append ] 0o600 path
       in
       output_string oc line;
       output_char oc '\n';
       close_out oc
     with Sys_error _ -> ())

let body_point (t : t) (x, y) : Par_code_selection.point option =
  match t.view with
  | None -> None
  | Some (first, top, height) ->
    let y = max top (min (top + height - 1) y) in
    Some (first + (y - top), max 0 (x - gutter))

(* v0.18.8: remove the visual box a code block is drawn in, leaving the text
   the user meant to copy. *)
let strip_copy_decoration (line : string) : string =
  let rail = "  \xe2\x94\x82 " in
  let line =
    if starts_with ~prefix:rail line then
      String.sub line (String.length rail) (String.length line - String.length rail)
    else line
  in
  let line =
    if starts_with ~prefix:"  \xe2\x95\xad" line
       || starts_with ~prefix:"  \xe2\x95\xb0" line
    then ""
    else line
  in
  let n = ref (String.length line) in
  while !n > 0 && line.[!n - 1] = ' ' do decr n done;
  if !n >= 3 && String.sub line (!n - 3) 3 = "\xe2\x94\x82" then begin
    n := !n - 3;
    while !n > 0 && line.[!n - 1] = ' ' do decr n done
  end;
  String.sub line 0 !n

let selection_text (t : t) : string =
  match t.sel with
  | None -> ""
  | Some (a, b) ->
    let lines = all_runs t ~cols:(content_cols t) in
    let text = Par_code_selection.text_of_lines lines a b in
    (* v0.18.8: a coding agent's copy should be pasteable source, not a
       screenshot: drop code-block rails, the right border and the padding
       that only exists on screen. *)
    String.split_on_char '\n' text
    |> List.map strip_copy_decoration
    |> String.concat "\n"

let copy_selection (t : t) =
  match t.sel with
  | None -> ()
  | Some (a, b) when a = b -> t.sel <- None
  | Some (a, b) ->
    let text = selection_text t in
    if text = "" then t.sel <- None
    else begin
      (match Par_code_clipboard.copy_any text with
       | Ok () ->
         show_toast t
           (Printf.sprintf "sent %d characters to the clipboard"
              (Par_code_selection.char_count text))
       | Error e ->
         append t
           (Par_code_ui.textf "  \xe2\x9a\xa0 clipboard unavailable: %s" e
              ~style:(Par_code_ui.style ~fg:Par_code_ui.Yellow ())));
      t.sel <- Some (a, b)
    end

(* v0.18.5: a tap on a tool block toggles its details. v0.18.13: a tap on one
   row opens only that call's excerpt; the line offset is kept so the caller
   can tell a row from the folded summary. *)
let click_target (t : t) (line : int) :
    [ `Tools of tool_block * int | `Capped of capped | `Pending of int | `None ] =
  ensure_heights t;
  if line < t.heights_sum then begin
    let i = ref 0 and prev = ref 0 in
    while !i < t.t_used && !prev + t.heights.(!i) <= line do
      prev := !prev + t.heights.(!i);
      incr i
    done;
    if !i >= t.t_used then `None
    else
      let off = line - !prev in
      match t.transcript.(!i) with
      | Tools b -> `Tools (b, off)
      | Capped c -> `Capped c
      | Line _ -> `None
  end else if t.tool_block <> [] then begin
    let cols = content_cols t in
    let n =
      List.length
        (block_runs_cached ~cols ~verbosity:t.verbosity (pending_block t))
    in
    let off = line - t.heights_sum in
    if off >= 0 && off < n then `Pending off else `None
  end else `None

let click_block (t : t) ~(set_expanded : bool -> unit) (b : tool_block)
    (off : int) =
  if b.bx_expanded then set_expanded false
  else
    match
      List.nth_opt
        (block_layout ~cols:(content_cols t) ~verbosity:t.verbosity b)
        off
    with
    | Some (_, `Row i) | Some (_, `Detail i) ->
      (match List.nth_opt b.bx_rows i with
       | Some r ->
         r.tr_open <- not r.tr_open;
         touch_block b;
         invalidate_heights t
       | None -> ())
    | Some (_, `Summary) -> set_expanded true
    | None -> set_expanded true

let handle_click (t : t) ((x, y) : int * int) =
  match
    List.find_opt
      (fun hit ->
        hit.rh_row = y && x >= hit.rh_start && x < hit.rh_end)
      t.recovery_hits
  with
  | Some hit -> submit_recovery_action t hit.rh_action
  | None ->
    match t.view with
    | Some (_, top, height) when y >= top && y < top + height ->
      (match body_point t (x, y) with
       (* The rightmost column is the scroll bar, not content. *)
       | Some (line, col) when col < content_cols t ->
         (match click_target t line with
          | `Tools (b, off) ->
            click_block t
              ~set_expanded:(fun v -> b.bx_expanded <- v; touch_block b;
                                     invalidate_heights t)
              b off
          | `Capped c ->
            toggle_capped c;
            invalidate_heights t
          | `Pending off ->
            let pb = pending_block t in
            click_block t ~set_expanded:(fun v -> t.pending_expanded <- v) pb off
          | `None -> ())
       | _ -> ())
    | _ -> ()

let handle_mouse (t : t) (m : Notty.Unescape.mouse) =
  let ui =
    if t.modal <> None then "modal"
    else if t.picker <> None then "picker"
    else if t.editing then "composer"
    else "idle"
  in
  log_event (describe_mouse ~now:(Unix.gettimeofday ()) ~ui m);
  (* v0.18.8: a modal or picker owns the pointer too. Previously a click or a
     drag went straight to the transcript, so a tap could scroll or open a
     tool block underneath the approval box. *)
  match t.modal with
  | Some modal -> begin
      (match m with
       | `Press (`Scroll `Up), _, _ ->
         modal.m_scroll <-
           scroll_offset ~scroll:(modal.m_scroll - 3) ~total:modal.m_total
             ~visible:modal.m_visible
       | `Press (`Scroll `Down), _, _ ->
         modal.m_scroll <-
           scroll_offset ~scroll:(modal.m_scroll + 3) ~total:modal.m_total
             ~visible:modal.m_visible
       | `Press `Left, (_, y), _ ->
         (match List.assoc_opt y t.modal_option_rows with
          | Some key -> answer_modal t (Some key)
          | None -> ())
       | _ -> ())
    end
  | None ->
  match t.picker with
  | Some p -> begin
      let n = List.length (picker_items p) in
      (match m with
       | `Press (`Scroll `Up), _, _ -> p.p_index <- max 0 (p.p_index - 1)
       | `Press (`Scroll `Down), _, _ ->
         p.p_index <- min (max 0 (n - 1)) (p.p_index + 1)
       | _ -> ())
    end
  | None ->
  match m with
  | `Press (`Scroll `Up), _, _ -> t.scroll <- t.scroll + 3
  | `Press (`Scroll `Down), _, _ -> t.scroll <- max 0 (t.scroll - 3)
  | `Press `Left, pos, mods ->
    (* v0.18.11: remember the press either way. In select mode it starts a
       tentative selection; a release without movement turns it back into a
       click, so a tap still opens a folded block. *)
    t.press_at <- Some pos;
    t.press_moved <- false;
    if
      drag_starts_selection ~mode:t.mouse_drag ~select_mode:t.select_mode
        ~shift:(List.mem `Shift mods)
    then begin
      (match body_point t pos with
       | Some p ->
         t.sel <- Some (p, p);
         t.selecting <- true;
         t.drag_y <- None
       | None ->
         t.selecting <- false;
         t.drag_y <- None)
    end else begin
      (match t.drag_y with
       | Some last ->
         let delta = snd pos - last in
         if delta <> 0 then t.scroll <- max 0 (t.scroll + delta)
       | None -> ());
      t.drag_y <- Some (snd pos)
    end
  | `Drag, pos, _ ->
    (match t.press_at with
     | Some p when pos <> p -> t.press_moved <- true
     | _ -> ());
    if t.selecting then begin
      (match t.sel, body_point t pos with
       | Some (a, _), Some p -> t.sel <- Some (a, p)
       | _ -> ())
    end else if not t.select_mode && t.mouse_drag = `Scroll then begin
      (match t.drag_y with
       | Some last ->
         let delta = snd pos - last in
         if delta <> 0 then t.scroll <- max 0 (t.scroll + delta)
       | None -> ());
      t.drag_y <- Some (snd pos)
    end
  | `Release, _, _ ->
    let action =
      mouse_release ~selecting:t.selecting ~moved:t.press_moved
    in
    t.selecting <- false;
    (match action with
     | `Copy -> copy_selection t
     | `Click ->
       (match t.press_at with Some pos -> handle_click t pos | None -> ());
       t.sel <- None
     | `None -> ());
    t.press_at <- None;
    t.press_moved <- false;
    t.drag_y <- None
  | _ -> ()

(* v0.15.4: a font-size change makes the terminal send SIGWINCH, and an
   interrupted [Unix.select] raises EINTR. That used to escape as an uncaught
   exception and kill the session. A signal means "check the terminal again",
   so report "no data" and let the caller re-check [Term.pending]. *)
let select_ready (fd : Unix.file_descr) (timeout : float) : bool =
  try
    let r, _, _ = Unix.select [ fd ] [] [] timeout in
    r <> []
  with Unix.Unix_error (Unix.EINTR, _, _) -> false

let max_events_per_poll = 256

let poll_interrupt ?(handle_keys = true) (t : t) : bool =
  if overlay_open t then false
  else begin
    let read_fd, _ = Notty_unix.Term.fds t.term in
    let hit = ref false in
    let drained = ref 0 in
    let page = 10 in
    (* v0.15.6: a modal opened by the turn itself takes over the keyboard; the
       ticker must stop reading so the two event loops cannot fight over the
       terminal. *)
    let failed = ref false in
    while
      t.running && (not !failed) && t.modal = None
      && !drained < max_events_per_poll
      && (Notty_unix.Term.pending t.term || select_ready read_fd 0.0)
    do
      incr drained;
      (try
         (match Notty_unix.Term.event t.term with
          | `End ->
            (* A detached or closed terminal leaves [Notty.pending] true while
               every read returns End. Treat it like an interrupt; ignoring it
               spins thousands of times per second and strands the turn. *)
            note_turn_interrupt t;
            t.running <- false;
            hit := true
          | `Resize _ -> Option.iter (fun f -> f ()) t.on_resize
          | `Key ((`Escape, _) as k) when not t.select_mode ->
            ignore k;
            hit := true
          | `Key ((`ASCII c, mods) as k)
            when ((c = 'c' || c = 'C') && List.mem `Ctrl mods)
                 || c = '\003' ->
            ignore k;
            note_turn_interrupt t;
            hit := true
          | `Key k ->
            (* v0.15.6: typing is allowed during a turn; Enter hands the line to
               the steer hook instead of the (idle) REPL reader. Commands that
               are not turns pass [~handle_keys:false] so typing is not
               swallowed into a submit nobody reads. *)
            if handle_keys then handle_key t ~page k
          | `Mouse m -> if handle_keys then handle_mouse t m
          (* v0.18.3 follow-up: bracketed paste markers must reach the same
             state machine during a turn, or every pasted newline is queued as
             a separate message. *)
          | `Paste `Start -> begin_paste t
          | `Paste `End -> finish_paste t)
       with exn ->
         failed := true;
         Printf.eprintf "[tui] poll: %s\n%!" (Printexc.to_string exn))
    done;
    ignore (pump_file_index t ~budget:100);
    !hit
  end

let picker_append (p : picker) (c : char) =
  if c >= ' ' && c <> '\127' then begin
    p.p_query <- p.p_query ^ String.make 1 c;
    p.p_index <- 0
  end

(* v0.18.8: a picker filter may be Chinese, Japanese or a non-ASCII model
   name; only the ASCII path used to reach the query. *)
let picker_append_text (p : picker) (s : string) =
  if s <> "" then begin
    p.p_query <- p.p_query ^ s;
    p.p_index <- 0
  end

let picker_backspace (p : picker) =
  let q = p.p_query in
  let n = String.length q in
  if n > 0 then begin
    let cut = Par_code_text.cluster_before q n in
    p.p_query <- String.sub q 0 cut;
    p.p_index <- 0
  end

let picker_key (p : picker) (k : Notty.Unescape.special)
    (set_answer : string option -> unit) =
  let items = picker_items p in
  let n = List.length items in
  match k with
  | `Arrow `Up -> p.p_index <- max 0 (p.p_index - 1)
  | `Arrow `Down -> p.p_index <- min (max 0 (n - 1)) (p.p_index + 1)
  | `Page `Up -> p.p_index <- max 0 (p.p_index - 10)
  | `Page `Down -> p.p_index <- min (max 0 (n - 1)) (p.p_index + 10)
  | `Backspace ->
    if p.p_query <> "" then picker_backspace p else set_answer None
  | `Enter ->
    if p.p_visible > 0 then
      (match List.nth_opt items p.p_index with
       | Some v -> set_answer (Some v)
       | None ->
         let typed = String.trim p.p_query in
         if p.p_allow_custom && typed <> "" then set_answer (Some typed))
  | `Escape -> set_answer None
  | _ -> ()

let pump (t : t) ~(tick : t -> unit) =
  (* One pass of the UI loop: drain input, let [tick] update state, render.
     Waiting goes through [Unix.select] with a real timeout: a keystroke wakes
     the loop immediately, and an idle prompt costs one wakeup every 50ms
     instead of a spin. *)
  let changed = ref false in
  let read_fd, _ = Notty_unix.Term.fds t.term in
  let ready =
    if t.running && not (Notty_unix.Term.pending t.term) then
      select_ready read_fd 0.05
    else true
  in
  (* A terminal can deliver an escape sequence in several writes (Termux ships
     the ESC of a mouse report apart from the rest). Settling for a few
     milliseconds lets notty parse the whole sequence instead of reporting the
     bare ESC and typing the tail into the input line. *)
  (* v0.15.4: wait for the input to go quiet (up to 30ms) instead of a fixed
     8ms. Termux splits a mouse report across writes; a half-read sequence used
     to be reported as separate keys and typed into the input line. *)
  if ready && t.running then begin
    let quiet = ref false in
    let deadline = Unix.gettimeofday () +. 0.03 in
    while (not !quiet) && Unix.gettimeofday () < deadline do
      if not (select_ready read_fd 0.004) then quiet := true
    done
  end;
  let drained = ref 0 in
  while
    t.running
    (* Leave the next line in Notty until read_line has consumed this one.
       In-turn submissions use the separate queue and keep draining. *)
    && Option.is_none t.submitted
    && !drained < max_events_per_poll
    && (Notty_unix.Term.pending t.term || select_ready read_fd 0.0)
  do
    incr drained;
    (try
       match Notty_unix.Term.event t.term with
    | `End ->
      changed := true;
      t.running <- false
    | `Resize dim ->
      changed := true;
      t.resize_until <- Unix.gettimeofday () +. 0.5;
      log_resize
        (Printf.sprintf "resize %dx%d" (fst dim) (snd dim));
      Option.iter (fun f -> f ()) t.on_resize
    | `Key (k, mods) ->
      changed := true;
      (match t.picker with
       | Some p ->
         (match k with
          | #Notty.Unescape.special as sp ->
            picker_key p sp (fun answer ->
                p.p_answer <- answer;
                if answer = None then t.picker <- None)
          | `ASCII c -> picker_append p c
          | `Uchar u -> picker_append_text p (utf8_of_uchar u))
       | None ->
         let _, h = screen_size t in
         handle_key t ~page:(max 1 (h / 2)) (k, mods);
         refresh_menu t)
    | `Mouse m ->
      changed := true;
      handle_mouse t m
    | `Paste `Start ->
      changed := true;
      begin_paste t
    | `Paste `End ->
      changed := true;
      finish_paste t
     with Unix.Unix_error (Unix.EINTR, _, _) -> ())
  done;
  (match t.escape_at with
   | Some at when Unix.gettimeofday () -. at >= 0.12 ->
     t.escape_at <- None;
     let input_was_empty = t.input = "" in
     if t.editing then begin
       t.input <- "";
       t.cursor <- 0
     end;
     if t.recovery_orphans <> [] && input_was_empty then
       clear_recovery_banner t;
     changed := true
   | _ -> ());
  if t.running then begin
    if pump_file_index t ~budget:200 then changed := true;
    tick t;
    (* v0.15.4: repaint only when the frame actually changed. The loop wakes
       every 50ms, so an unconditional render redrew the same picture ~20 times
       a second — that is the flicker seen on a phone. *)
    let now = Unix.gettimeofday () in
    if !changed || frame_sig t <> t.last_sig || now < t.resize_until then
      render t
  end

let run (t : t) ~(tick : t -> unit) : unit =
  Fun.protect
    ~finally:(fun () -> Notty_unix.Term.release t.term)
    (fun () -> while t.running do pump t ~tick done)

(* Read one line through the frame. Returns [None] when the screen is closing. *)
(** A scrollable list picker: [Some item] on Enter, [None] on Esc. *)
let pick ?(notes = []) (t : t) ~(title : string) ~(items : string list) ~(initial : int)
    ?(allow_custom = false) () :
    string option =
  if items = [] && not allow_custom then None
  else begin
    let p =
      { p_title = title; p_notes = notes;
        p_items = items;
        p_query = "";
        p_index = max 0 (min initial (List.length items - 1));
        p_answer = None;
        p_visible = 0;
        p_allow_custom = allow_custom }
    in
    t.picker <- Some p;
    (* A picker may replace another picker without a frame in between. *)
    t.last_sig <- "";
    let rec loop () =
      if not t.running then None
      else
        match p.p_answer, t.picker with
        | Some v, _ ->
          t.picker <- None;
          Some v
        | None, None -> None
        | None, Some _ ->
          pump t ~tick:(fun _ -> ());
          loop ()
    in
    loop ()
  end

let read_line ?(secret = false) ?(cancel_on_escape = false)
    ?(tick = fun (_ : t) -> ()) (t : t) ~(prompt : string) : string option =
  set_prompt t prompt;
  t.secret_input <- secret;
  t.cancel_on_escape <- cancel_on_escape;
  t.line_cancelled <- false;
  t.input <- "";
  t.cursor <- 0;
  t.pastes <- [];
  t.skip_history_once <- false;
  t.pasting <- false;
  t.pending_expanded <- false;
  t.hist_pos <- None;
  t.hist_draft <- None;
  t.palette_requested <- false;
  t.menu <- [];
  t.menu_index <- 0;
  t.submitted <- None;
  t.scroll <- 0;
  t.editing <- true;
  let rec loop () =
    if t.line_cancelled then None
    else if not t.running then None
    else
      match t.pending_lines with
      | line :: rest ->
        t.pending_lines <- rest;
        if not t.secret_input then history_push t line;
        Some line
      | [] ->
      match t.submitted with
      | Some line ->
        t.editing <- false;
        t.submitted <- None;
        if t.secret_input then ()
        else if t.skip_history_once then t.skip_history_once <- false
        else history_push t line;
        Some line
      | None ->
        pump t ~tick;
        if t.palette_requested then begin
          t.palette_requested <- false;
          let items =
            List.map
              (fun (cmd, desc) -> Printf.sprintf "%-14s %s" cmd desc)
              Par_code_ui.commands
          in
          (match pick t ~title:"Command" ~items ~initial:0 () with
           | Some line ->
             let cmd =
               match String.index_opt line ' ' with
               | Some i -> String.sub line 0 i
               | None -> line
             in
             put_back t (cmd ^ " ")
           | None -> ())
        end;
        loop ()
  in
  Fun.protect ~finally:(fun () ->
      t.secret_input <- false;
      t.cancel_on_escape <- false;
      t.line_cancelled <- false) loop

let is_running (t : t) = t.running

let stop (t : t) = t.running <- false

(* In-frame modal. Returns the chosen key, or None on Esc. *)
let rec ask (t : t) ~(title : string) ~(body : string list)
    ~(options : (string * string) list) : string option =
  let bold = Par_code_ui.style ~bold:true () in
  ask_styled t ~title ~body:(List.map (fun s -> (s, bold)) body) ~options

(** v0.15.6: the same modal with per-line styles, used by the edit approval so
    a diff reads red/green. *)
and ask_styled (t : t) ~(title : string)
    ~(body : (string * Par_code_ui.style) list)
    ~(options : (string * string) list) : string option =
  t.modal <-
    Some
      { title; body; options; m_scroll = 0; m_total = 0; m_visible = 0;
        m_items = None; m_selected = [||]; m_cursor = 0 };
  t.modal_option_rows <- [];
  t.modal_answer <- None;
  let rec loop () =
    if not t.running then None
    else
      match t.modal_answer with
      | Some k ->
        t.modal_answer <- None;
        Some k
      | None ->
        if t.modal = None then None
        else begin
          pump t ~tick:(fun _ -> ());
          loop ()
        end
  in
  loop ()

let permission_pick t ~title ~notes ~items ~initial =
  pick ~notes t ~title ~items ~initial ()

let permissions t =
  Par_code_permission_menu.show ~pick:(permission_pick t) ~ask:(ask t)

let future_edits t =
  let module Policy = Par_code_review_policy in
  let files = Policy.protected () in
  let mode = Par_code_permission_menu.describe (Policy.effective ()) in
  let options = ["y", "allow future edits this session"; "r", "ask for each edit"]
    @ (if files = [] then [] else ["p", "manage protected files"])
    @ ["n", "back"] in
  match ask t ~title:"Future edits · current request stays pending"
          ~body:[ "Current setting: " ^ mode;
                  Printf.sprintf "Protected files (%d) and mandatory rules still require review."
                    (List.length files) ] ~options with
  | Some "y" -> Policy.set_permission Allow
  | Some "r" -> Policy.set_permission Ask
  | Some "p" ->
    Par_code_permission_menu.manage ~pick:(permission_pick t) ~ask:(ask t) files
  | _ -> ()

let ask_multi_select (t : t) ~(title : string)
    ~(items : (string * (string * Par_code_ui.style) list) list)
    : (bool list * string) option =
  if items = [] then None else
  let selected = Array.make (List.length items) true in
  let modal =
    { title; body = []; options = [];
      m_scroll = 0; m_total = 0; m_visible = 0;
      m_items = Some items; m_selected = selected; m_cursor = 0 }
  in
  t.modal <- Some modal;
  t.modal_option_rows <- [];
  t.modal_answer <- None;
  let rec loop () =
    if not t.running then None
    else
      match t.modal_answer with
      | Some "s" ->
        future_edits t;
        t.modal_answer <- None;
        t.modal_option_rows <- [];
        t.modal <- Some modal;
        loop ()
      | Some action ->
        t.modal_answer <- None;
        t.modal <- None;
        Some (Array.to_list modal.m_selected, action)
      | None ->
        if t.modal = None then None
        else begin
          pump t ~tick:(fun _ -> ());
          loop ()
        end
  in
  loop ()

(* Kill signals do not run [at_exit], so a SIGTERM used to leave the shell in
   raw mode with the alt screen still owned. The handler touches nothing but
   syscalls: write the restore sequence, put the tty attributes back, then die
   from SIGKILL (calling [exit] here would run at_exit under an interrupted
   lock, which hangs). *)
let restore_tty (t : t) : unit =
  let seq =
    "\027[?1049l\027[?25h\027[?1000l\027[?1002l\027[?1006l\027[?2004l\027[0m"
  in
  (try ignore (Unix.write_substring Unix.stdout seq 0 (String.length seq))
   with Unix.Unix_error _ -> ());
  (match t.saved_tty with
   | Some io ->
     (try Unix.tcsetattr Unix.stdin Unix.TCSANOW io with Unix.Unix_error _ -> ())
   | None -> ())

let install_cleanup (t : t) : unit =
  List.iter
    (fun (sig_ : int) ->
       try
         Sys.set_signal sig_
           (Sys.Signal_handle
              (fun _ ->
                 restore_tty t;
                 (try Unix.kill (Unix.getpid ()) Sys.sigkill with _ -> ())))
       with Invalid_argument _ -> ())
    [ Sys.sigterm; Sys.sighup ]

let close (t : t) =
  t.running <- false;
  Notty_unix.Term.release t.term

(* v0.15.0: suspend/resume existed for /dev/tty modals under the line
   interface; the frame owns every prompt now. *)
