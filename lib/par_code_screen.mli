(** v0.14.0 S1 — the Notty screen.

    Owns the terminal (alt-screen) and renders a transcript plus a one-line
    status bar. One thread drives it; agent turns and streaming callbacks only
    append. The S0 spike established that input must be detected through
    [Term.fds] readability — [Term.pending] alone never sees raw bytes. *)

type t

val create : unit -> t
(** Enter the alternate screen. [run] releases it. *)

val create_headless : width:int -> height:int -> t
(** Terminal-free screen for benchmarks: [frame] builds an image for the
    given size and nothing is painted. *)

val frame : t -> Notty.image
(** Build the current frame. Exposed for benchmarks and pure tests. *)

val append : t -> Par_code_ui.image -> unit
(** Add an image to the transcript (one or more lines). *)

val append_truncated : t -> Par_code_ui.image -> unit
(** Like {!append} but caps a single image at 60 lines with a "… (N more lines)"
    marker, so one large tool output cannot push the session out of view. *)

val append_text : t -> string -> unit

val filter_items : query:string -> string list -> string list
(** v0.18.4: the picker's typed filter — case-insensitive substring, empty
    query returns the list unchanged. *)

val sanitize_text : string -> string
(** Strip control codepoints and malformed UTF-8 before text reaches Notty. *)

val modal_inner_width : width:int -> int
(** Inner width of a modal/picker box; always fits within the terminal. *)

val box_capacity : body_h:int -> title_h:int -> footer_h:int -> int * bool * int * int
(** v0.18.8: (title rows, separator shown, footer rows, body rows) for a box of
    [body_h] rows. The picker asks this for its real window instead of assuming
    12 rows and being cropped afterwards. *)

val scroll_offset : scroll:int -> total:int -> visible:int -> int
(** Clamp a body scroll offset so the last page cannot be scrolled past. *)

val modal_enter_answer : options:(string * string) list -> string option
(** v0.18.8: Enter's answer for a modal. Every approval modal offers ["n"] and
    Enter therefore denies, as the footer says; a modal without ["n"] returns
    [None], which callers already treat as deny/cancel. *)

val history_step : history:string list -> pos:int option -> int -> int option
(** v0.18.8: one Up/Down step through prompt history. [pos] is an index into
    [history] (newest first); [None] means the composer draft. [None] in the
    result means the draft should be restored. *)

val move_cursor_vertical : string -> int -> int -> int option
(** v0.18.8: move the composer cursor one display line up/down while keeping
    the column. [None] means the cursor is already on the first/last line, so
    the caller may enter or leave history. *)

val render_history_file : string list -> string
(** Serialize history entries (oldest first) as one JSON string per line, so a
    multi-line prompt survives a restart as one entry. *)

val parse_history : string -> string list
(** Parse a history file. JSON-string lines decode to their text; any other
    non-empty line is treated as an entry from the pre-v0.18.8 format. *)

val layout_heights :
  height:int ->
  input_h:int ->
  header_wanted:bool ->
  composer_wanted:bool ->
  menu_wanted:int ->
  queue_wanted:int ->
  int * int * int * int * int
(** Allocate (header, composer, queue, menu, body) rows without pushing the
    input line or status bar off-screen. v0.18.11: on a terminal of three rows
    or fewer the body shrinks to zero instead of cropping the status bar. *)

val status_row_visible : height:int -> bool
(** v0.18.11: the status bar has a row whenever the terminal is at least two
    rows tall. *)

val rule_row_visible : height:int -> bool
(** v0.18.11: the rule below the composer needs three rows. *)

val status_bar_text :
  width:int -> model:string -> mode:string -> extras:string list -> string
(** v0.18.11: the status bar with fields dropped from the end of [extras]
    until it fits, then the model ellipsized. A too-narrow bar keeps a
    complete mode word (short form as a last resort) and never ends with a
    separator. *)

val search_line : width:int -> query:string -> current:string -> string
(** v0.18.11: Ctrl-R's line. On a narrow terminal the label goes first, then
    the query, while the current match keeps its tail visible. *)

val picker_footer : inner_w:int -> string
(** v0.18.11: the longest picker legend that fits the box, instead of a full
    legend cut mid-word. *)

val picker_title :
  title:string -> query:string -> too_small:bool -> inner_w:int -> string
(** v0.18.11 (#51): a box title that fits [inner_w] columns. "too small"
    falls back to "tiny", then to the shortest warning, and a long filter is
    dropped before any half-word reaches the border. *)

val mouse_release : selecting:bool -> moved:bool -> [ `Click | `Copy | `None ]
(** v0.18.11: a release without movement is a click even when the press
    started a tentative text selection. *)

val placeholder_text : lead_w:int -> width:int -> string
(** Pick the longest composer hint that fits the available width. *)

val expand_paste_chips : pastes:(int * string) list -> string -> string * bool
(** v0.18.3: replace [[paste #id · N lines]] chips with their text; the flag
    says whether anything was replaced (such a message skips the prompt
    history). *)

val drop_mouse_tail : string -> string
(** Remove a trailing mouse-report fragment (["<35;12;4M"]) that arrived
    without its escape sequence; such a tail used to be typed into the input
    line when a terminal delivered the report in pieces. *)

val describe_mouse : now:float -> ui:string -> Notty.Unescape.mouse -> string
(** v0.18.9: one line of the optional gesture log. Pure so the format is
    testable without a terminal; [PAR_TUI_EVENT_LOG=<path>] turns the file
    writing on. *)

val append_tool_line : t -> name:string -> key:string -> Par_code_ui.image -> unit
(** Collect a tool line for the current turn; folded into one block on flush.
    [key] is the call's task id, so its result can replace this exact row. *)

val fold_plan : int -> int * int * int
(** How a block of [n] tool lines is folded: (head, hidden, tail). *)

val fold_plan_for :
  verbosity:[ `Minimal | `Normal | `High ] -> int -> int * int * int
(** v0.18.2: the fold for a density level. [Minimal] hides every row behind
    one summary line; [High] never folds. *)

val verbosity_of_string : string -> [ `Minimal | `Normal | `High ]
(** Map the config value (["minimal"], ["high"], anything else) to a level. *)

val set_verbosity : t -> [ `Minimal | `Normal | `High ] -> unit
(** Change the transcript density live; existing blocks re-render on the next
    frame. *)

val mouse_drag_of_string : string -> [ `Select | `Scroll ]
(** v0.18.10: ["scroll"] keeps drag-to-scroll for terminals that encode finger
    drags as mouse drags; anything else (the default) makes a plain drag select
    text. *)

val set_mouse_drag : t -> string -> unit
(** Apply the configured drag semantics to a screen. *)

val drag_starts_selection :
  mode:[ `Select | `Scroll ] -> select_mode:bool -> shift:bool -> bool
(** Ctrl-X or Shift always selects; otherwise the configured mode decides. *)

val summarize_tool_names : string list -> string
(** v0.18: the breakdown shown on the folded-block line, e.g.
    ["5 reads, 3 commands"]. Unknown tool names are counted by their own name. *)

val activity : t -> string
(** Name of the tool running right now ("" when none). *)

val set_activity : t -> string -> unit
(** v0.18.6: let the reasoning stream say what is being thought about in the
    busy line. *)

val verbosity : t -> [ `Minimal | `Normal | `High ]
(** v0.18.11: current transcript density, for the status bar. *)

val replace_tool_line :
  t -> key:string -> ?detail:string option -> Par_code_ui.image -> unit
(** Swap the start row of that call for its result (falls back to the last row
    when no row carries the key). v0.18.1: [detail] is the result excerpt
    [Ctrl-O] shows under that row when the block is expanded. *)

val flush_tools : t -> unit
(** Commit the collected tool lines to the transcript, folding long runs. *)

val reset_transcript : t -> unit
(** v0.18.8: drop the visible transcript (and any selection/scroll state) when
    the REPL switches to another saved session, so the screen never shows one
    conversation while the model holds another. *)

val show_history :
  t -> sid:string -> omitted:int -> Par.Types.message list -> unit
(** Prepend the newest page of the loaded conversation. Older messages are
    formatted as the user scrolls up. No text is added to input history. *)

val capped_split : max:int -> expanded:bool -> 'a list -> 'a list * int
(** v0.18.8: rows to show for a capped entry and how many stay hidden. The
    last row is reserved for the "more lines" marker when collapsed. *)

type file_scan

val start_file_scan : unit -> file_scan
val step_file_scan : file_scan -> budget:int -> string list * bool
(** Resumable @file walk: process at most [budget] entries, return the paths
    found so far and whether the walk finished. *)

val modal_hint : total:int -> visible:int -> scroll:int -> shown:int -> string
(** Footer hint for an approval modal. The long-body form keeps the
    Enter=deny promise; the page range follows it. *)

val strip_copy_decoration : string -> string
(** v0.18.8: turn one rendered line back into copyable text: drop the code
    block's left rail, its right border and the padding those add. *)

val feed : t -> string -> unit
(** Extend the line currently being streamed. *)

val end_line : t -> unit
(** Commit the streamed line to the transcript. *)

val set_partial : t -> string -> unit
(** The half line being streamed, shown after the transcript; empty clears it. *)

val width : t -> int
(** Current terminal width in columns. *)

val overlay_open : t -> bool
(** A modal or picker owns the terminal and its own event/render loop. *)

val composer_state : t -> string * int
val set_composer_state : t -> input:string -> cursor:int -> unit
(** Composer inspection/setup for key-sequence tests. *)

val set_header : t -> string -> unit
(** Title line at the top of the frame; "" hides it. *)

val set_composer_label : t -> string -> unit
(** Label on the composer's top border (the mode); "" hides the border. *)

val set_status : t -> string -> unit

val set_resize_hook : t -> (unit -> unit) option -> unit
(** Rebuild width-dependent chrome after the terminal resizes. *)

val set_command_hook : t -> (string -> bool) option -> unit
(** v0.18.12: handle a slash command typed during a turn immediately. The hook
    returns true when it ran the command; false leaves it for the idle reader. *)

val ask_multi_select :
  t ->
  title:string ->
  items:(string * (string * Par_code_ui.style) list) list ->
  (bool list * string) option
(** Edit-review multi-select modal. Space toggles the current item, arrows or
    j/k move, page keys scroll the focused diff, A selects all, N clears,
    y applies the selection, s opens future permissions and Enter/Esc/n deny. *)

val set_turn_active : t -> bool -> unit
(** v0.15.6: mark a turn as running. While it is, the input line stays
    editable and Enter queues the line instead of submitting to the REPL
    reader. *)

val queue_prompt : t -> string -> unit
(** Remember a line typed during a turn; the dock shows it and the REPL
    delivers it (inside the turn when possible, otherwise as the next turn). *)

val take_queued : t -> string list
(** Remove and return every queued prompt, oldest first. *)

val clear_queued_input : t -> int
(** Clear submitted prompts and deferred commands, retaining input history.
    Returns the number of removed entries. *)

val queue_line : t -> string -> unit
(** v0.18.12: hold a slash command typed during a turn for the next idle
    read; it is never steered into the conversation as a model message. *)

val is_command_line : string -> bool
(** v0.18.12: true when the first token is a known slash command. *)

val withdraw_queued : t -> string option
(** Remove and return the newest queued prompt (Ctrl-U). *)

val queued_count : t -> int

val set_busy : t -> string -> unit(** Transient text (a spinner, elapsed time) shown before the status line while
    a turn runs. Empty clears it. *)

val set_busy_interruptible : t -> bool -> unit
(** Whether the status bar may promise Esc can interrupt the active busy work.
    Recovery uses [false] until PAR can preserve its checkpoint on cancellation. *)

val set_recovery_orphans :
  t -> restore_available:bool -> Par.Types.orphaned_invoke_info list -> unit
(** Replace the actionable recovery banner. The frame chooses a full or compact
    rendering for the current terminal width. *)

val clear_recovery_banner : t -> unit

val status_right_hint :
  interruptible:bool ->
  modal_open:bool ->
  busy:string ->
  turn_active:bool ->
  has_input:bool ->
  left_w:int ->
  width:int ->
  string
(** The right edge of the status bar. A modal owns Esc, so it shows a deny hint
    instead of the turn's interrupt hint. [interruptible:false] suppresses the
    hint entirely for work that has no safe cancellation primitive. *)

val take_cancel_request : t -> bool
(** True once after Ctrl-C was pressed inside a modal during a turn; the REPL
    ticker turns it into a turn cancellation. *)

val clear_cancel_request : t -> unit
(** Drop a stale request at the start of a turn. *)

val line_count : t -> int
(** Lines currently in the transcript, including the streamed half line (for
    tests and the scroll ceiling). *)

val scroll_after_layout :
  scroll:int -> total:int -> body:int -> prev_total:int -> prev_body:int -> int
(** [scroll_after_layout ~scroll ~total ~body ~prev_total ~prev_body] keeps a
    scrolled-up viewport on the same transcript line when a stream, a resize
    or an input-line change alters the frame. A viewport at the bottom
    (scroll = 0) keeps following new output. Exposed for unit tests. *)

val run : t -> tick:(t -> unit) -> unit
(** Frame loop: drain keys, call [tick], render. In browsing mode q quits and
    j/k, Up/Down, PgUp/PgDn scroll. *)

val read_line :
  ?secret:bool ->
  ?cancel_on_escape:bool ->
  ?tick:(t -> unit) ->
  t ->
  prompt:string ->
  string option
(** Read one line through the frame (cursor, history, Tab completion). [None]
    means the screen was closed or the line was cancelled. An empty string
    means Enter on an empty line. [~secret:true] renders bullets, hides the
    text from the frame and does not store it in history. [~cancel_on_escape]
    makes Esc and Ctrl-C abort the line and return [None]. *)

val pump : t -> tick:(t -> unit) -> unit
(** One UI pass; useful from streaming callbacks that need to repaint while an
    agent turn is blocked in [invoke]. *)

val handle_key : t -> page:int -> Notty.Unescape.key -> unit
(** Drive one key through the composer state machine. Exposed for key-sequence
    tests; production code goes through [pump]. *)

val render : t -> unit

val poll_interrupt : ?handle_keys:bool -> t -> bool(** While a turn runs (the REPL reader is idle), drain pending events and report
    whether Esc or Ctrl-C was pressed. Non-interrupt keys are handled only when
    [handle_keys] is true (a turn); commands pass false so typed text is not
    swallowed into a submit nobody reads. A modal keeps its own reader and is
    left alone. *)


val is_running : t -> bool
val stop : t -> unit

val ask :
  t ->
  title:string ->
  body:string list ->
  options:(string * string) list ->
  string option
(** In-frame modal: returns the key the user pressed (a member of [options]),
    or [None] when Esc dismisses it. Blocks until answered. *)

val ask_styled :
  t ->
  title:string ->
  body:(string * Par_code_ui.style) list ->
  options:(string * string) list ->
  string option
(** v0.15.6: the modal with per-line styles (red/green diff rows). *)

val load_history : t -> path:string -> unit
(** Load prompt history from [path] (oldest line first on disk) and remember it
    so later entries are saved back there. *)

val permissions : t -> unit
(** Open the local session permission picker, including during a turn. *)

val pick :
  ?notes:string list ->
  t ->
  title:string ->
  items:string list ->
  initial:int ->
  ?allow_custom:bool ->
  unit ->
  string option
(** A scrollable list picker: Up/Down move, Enter selects (returns the item),
    Esc returns [None]. With [allow_custom], a typed query that matches no
    item is returned as the answer, so a model name can be entered directly.
    Blocks until answered. *)

val close : t -> unit
(** Release the terminal (alt-screen off, cursor restored). [run] does this
    itself; call it explicitly when the caller drives [read_line] directly. *)

val install_cleanup : t -> unit
(** Release the terminal on SIGTERM/SIGHUP before exiting. [at_exit] does not run
    for those signals, so without this the shell is left in raw mode. *)

(** Split a composer line at a byte cursor on UTF-8 boundaries.
    Returns (text before the cursor, the codepoint under it or a space at the
    end, the remainder). A cursor inside a multi-byte codepoint snaps back to
    its start, so a CJK input method cannot make a character disappear. *)
val cursor_split : string -> int -> string * string * string

(** [scroll_before ~avail ~before ~cur] returns the tail of [before] that fits
    in [avail] columns next to [cur], prefixed with "…" when text was dropped.
    Keeps the composer cursor on screen for long single-line input. *)
val scroll_before : avail:int -> before:string -> cur:string -> string * bool

val composer_cursor :
  width:int -> height:int -> top:int -> lead:string -> line:string ->
  cursor_col:int -> int * int
(** Hardware cursor position (column, row; 0-based) for one composer line.
    Mirrors [scroll_before] and clamps to the terminal. *)

(** Normalize clipboard text before folding it into a paste chip: decode UTF-16
    (BOM or alternating NULs), strip ANSI/OSC escapes, normalize CR/CRLF and
    drop NUL bytes. *)
val normalize_paste : string -> string

(** Display width of a string in terminal columns (CJK/emoji count two). *)
val text_width : string -> int

val wrap_text : cols:int -> string -> string list
(** Wrap one string to [cols] display columns (CJK/emoji count two) and return
    the resulting lines. *)

val wrap_runs :
  cols:int ->
  (string * Par_code_ui.style) list ->
  (string * Par_code_ui.style) list list
(** Wrap one logical line of styled runs to [cols] display columns, on word
    boundaries, keeping a list item's hang indent. *)
