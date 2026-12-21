(** par_code_ui — UI abstraction layer.

    All rendering goes through composable [image] values.  The current
    backend is printf + ANSI escape codes; future TUI backends (Notty,
    Matrix/Mosaic) can implement the same interface without changing
    call sites.

    Design principle: the image/style/backend types must be 1:1
    mappable to Notty's [I.image] / [A.attr] and Matrix's
    [Image.t] / [Style.t]. *)

(** {1 Types} *)

(** Terminal color.  ANSI 16 + 256-palette + 24-bit true color. *)
type color =
  | Default
  | Black | Red | Green | Yellow | Blue | Magenta | Cyan | White
  | Bright of color  (** Bright Black, Bright Red, ... *)
  | Palette of int   (** 0–255 *)
  | Rgb of int * int * int  (** 24-bit true color *)

(** Visual style.  Combine fields record-style. *)
type style = {
  fg : color option;
  bg : color option;
  bold : bool;
  italic : bool;
  underline : bool;
  dim : bool;         (** aka "faint" — ANSI SGR code 2 *)
  reverse : bool;     (** aka "inverse" — ANSI SGR code 7 *)
}

(** Styled text rectangle.  Immutable. *)
type image

(** Backend handle — holds terminal state (output channels, color
    capability, cached dimensions). *)
type backend

(** Structured access for backends that render their own cells (the Notty
    screen): one list per line, each entry a run of text with its style. *)
val lines : image -> (string * style) list list

(** Parse ANSI-styled text (the streaming markdown renderer's output) back
    into an image. Escapes outside the SGR subset are dropped. *)
val of_ansi : string -> image

(** v0.18: the one-line title shown for a reasoning stream. The first
    non-empty line survives, leading markdown markers are stripped, and the
    result is cut on a UTF-8 boundary at [max_bytes]. *)
val thinking_title : ?max_bytes:int -> string -> string

(** {1 Styles} *)

(** No style — default terminal rendering. *)
val no_style : style

(** Construct a style with named optional fields.  Unspecified fields
    default to [false] / [None]. *)
val style :
  ?fg:color -> ?bg:color ->
  ?bold:bool -> ?italic:bool -> ?underline:bool ->
  ?dim:bool -> ?reverse:bool ->
  unit -> style

(** {1 Primitives} *)

(** Empty image (zero width, zero height). *)
val empty : image

(** Single-line styled text.  Does not wrap. *)
val text : ?style:style -> string -> image

(** Printf-style formatted single-line text.
    Example: [textf ~style:s "count: %d" n] *)
val textf : ?style:style -> ('a, Format.formatter, unit, image) format4 -> 'a

(** {1 Composition} *)

(** Horizontal composition — [left <|> right]. *)
val ( <|> ) : image -> image -> image

(** Vertical composition — [top <-> bottom]. *)
val ( <-> ) : image -> image -> image

(** Horizontal concatenation — [hcat \[a; b; c\]] = [a <|> b <|> c]. *)
val hcat : image list -> image

(** Vertical concatenation — [vcat \[a; b; c\]] = [a <-> b <-> c]. *)
val vcat : image list -> image

(** {1 Layout} *)

(** Pad horizontally.  [hpad left right img] adds [left] spaces on
    the left and [right] spaces on the right. *)
val hpad : int -> int -> image -> image

(** Pad vertically.  [vpad top bottom img] adds [top] blank lines
    above and [bottom] blank lines below. *)
val vpad : int -> int -> image -> image

(** Snap to target width.  Crops if wider, pads if narrower.
    Default [align = `Left]. *)
val hsnap : ?align:[`Left | `Center | `Right] -> int -> image -> image

(** Snap to target height.  Crops if taller, pads if shorter.
    Default [align = `Top]. *)
val vsnap : ?align:[`Top | `Middle | `Bottom] -> int -> image -> image

(** {1 Dimensions} *)

(** Width in columns (longest line). *)
val width : image -> int

(** Height in rows (number of lines). *)
val height : image -> int

(** {1 Backend} *)

(** Create a backend writing to a specific output channel.
    Useful for testing (pipe/Buffer). *)
val create_backend_out : out_channel -> backend

(** Create a backend.  Auto-detects TTY, [NO_COLOR] env var
    ({https://no-color.org}), and [TERM=dumb]. *)
val create_backend : unit -> backend

val create_screen_backend : sink:(image -> unit) -> backend
(** A backend whose rendered images go to [sink] instead of stdout. The screen
    passes its own append function, so every [render_*] call site lands inside
    the frame without changing. *)

val set_tool_hooks :
  line:(string -> string -> image -> unit) ->
  replace:(string -> image -> string option -> unit) ->
  flush:(unit -> unit) ->
  unit
(** v0.15.1: route tool lines to the screen so one turn's calls fold into a
    block; [replace] swaps a start line for its result and [flush] commits the
    block. v0.15.4: [line] carries the tool name and the task id, [replace] the
    task id, so parallel calls replace their own row instead of the last one.
    v0.18.1: [replace] also passes the result excerpt the expanded block shows
    under that row. *)

val set_thinking_hook : (string -> unit) option -> unit
(** v0.18.6: the reasoning stream reports a short "thinking · …" title here so
    the busy line is not a bare spinner; an empty string clears it. *)

val note_tool_arguments : string -> Yojson.Safe.t -> unit
(** Remember a call's arguments so the transcript can say what was asked for. *)

val flush_tool_block : unit -> unit
(** Commit whatever tool lines are pending (the REPL calls this at turn start). *)

val set_partial_sink : backend -> (string -> unit) -> unit
(** v0.15.1: where the unfinished line goes on every streamed chunk ("" clears
    it). The screen draws it after the transcript so output appears live. *)

(** Render image to terminal (no trailing newline). *)
val render : backend -> image -> unit

(** Render image followed by a newline. *)
val render_line : backend -> image -> unit

(** Read a line from stdin with a prompt.  Flushes stdout before
    reading stdin.  Returns [None] on EOF. *)
val read_line : backend -> prompt:image -> string option

(** Like [read_line], but disables terminal echo for the line when stdin is a
    tty (API keys). A newline is printed after the hidden input. *)
val read_secret : backend -> prompt:image -> string option

(** Terminal size [(columns, rows)].  Falls back to [(80, 24)] if
    detection fails. *)
val get_size : backend -> int * int

(** Whether the backend renders color. *)
val supports_color : backend -> bool

(** Release terminal resources (no-op for the printf backend). *)
val close : backend -> unit

(** {1 High-level rendering} *)

val render_error : backend -> string -> unit
type notification_kind = Notice | Warning | Error | Success | Event

type notification = { kind : notification_kind; text : string }

val set_notification_hook : (notification -> unit) option -> unit
val queue_notification : notification -> unit
val install_notification_queue : unit -> unit
val clear_notification_queue : unit -> unit
val pending_notification_count : unit -> int
val render_notification : backend -> notification -> unit
val notify : notification_kind -> string -> unit
val notify_notice : string -> unit
val notify_warning : string -> unit
val notify_error : string -> unit
val notify_success : string -> unit
val notify_event : string -> unit
val drain_notifications : backend -> unit
(** [notify_*] enqueues when a hook is installed (the TUI installs
    [install_notification_queue]) and otherwise renders to stdout through a
    fresh backend, preserving one-shot/CLI output. [drain_notifications]
    renders queued notifications to [backend] in FIFO order; call it only at a
    single TUI paint boundary. *)

val set_event_hook : (Par.Types.event -> unit) option -> unit
val emit_event : Par.Types.event -> unit
(** Event-bus fan-out hook used by [Par_code_cost.make_event_bus]; the REPL
    turns relevant workflow events into queued notices. *)

val render_warning : backend -> string -> unit
val render_notice : backend -> string -> unit
val render_success : backend -> string -> unit

val render_cancel : backend -> string -> unit
(** The stopped-by-user state. *)

(** Render [msg], flush, then read one line from /dev/tty (stdin fallback).
    Returns [Some trimmed_input] on success, [None] on EOF/error.
    The flush is load-bearing — without it the prompt stays block-buffered. *)
val permission_lines :
  command:string -> reason:string -> always_pattern:string -> string list
(** The approval question, one line per row: command, reason, keys. Pure. *)

val render_permission : backend -> string list -> unit

val set_modal_hook :
  (title:string -> body:string list -> options:(string * string) list ->
   string option)
  option ->
  unit
(** Install the in-frame modal. When set, [prompt_permission] asks through it
    instead of reading /dev/tty. *)

val set_styled_modal_hook :
  (title:string -> body:(string * style) list ->
   options:(string * string) list -> string option)
  option ->
  unit
(** v0.15.6: modal hook that keeps per-line styles (the edit diff). *)

val set_multi_modal_hook :
  (title:string ->
   items:(string * (string * style) list) list ->
   (bool list * string) option)
  option ->
  unit
(** Install the multi-select edit-review modal. *)

val modal_installed : unit -> bool
(** Whether a screen is driving the UI; non-interactive runs skip prompts. *)

val prompt_edit :
  ?backend:backend ->
  title:string ->
  lines:(string * style) list ->
  unit ->
  string option
(** Ask before a file-changing tool call; returns y / a / n, or [None]. *)

val prompt_multi_review :
  ?backend:backend ->
  title:string ->
  items:(string * (string * style) list) list ->
  unit ->
  (bool list * string) option
(** Choose individual edits/hunks. The second value is ["y"] for this call or
    ["s"] when the user also allowed later edits this session. *)

val prompt_permission :
  ?backend:backend ->
  command:string ->
  reason:string ->
  always_pattern:string ->
  unit ->
  string option
(** Ask whether a bash command may run. Returns the key the user chose
    (["y"], ["a"], ["n"]) or [None]. *)

val prompt_read : ?backend:backend -> unit -> string option
(** Flush and read one line from the terminal (stdlib fallback when there is no
    tty). Used by callers that render their own block before asking. *)

val prompt_confirm : ?backend:backend -> ?style:style -> string -> string option

(** Render a PAR SDK LLM response chunk.  Handles all 5 variants:
    - [Text_delta]: feeds through markdown state machine
    - [Tool_call_start]: flushes the pending markdown line; the tool row
      itself is drawn when [Tool_invoked] arrives, so a call is one line
    - [Tool_call_delta]: no-op (could show spinner)
    - [Usage_update]: no-op (could update live counter)
    - [Done]: flushes markdown state *)
val finish_reason_notice : Par.Types.finish_reason -> string option
(** Human-facing notice for abnormal response termination: [Max_tokens] and
    [Content_filter] produce one warning string; [Stop] and [Tool_calls]
    produce [None]. *)

val render_llm_chunk : backend -> Par.Types.llm_response_chunk -> unit

(** Render a PAR SDK tool event.  Handles [Tool_invoked]/[completed]/[failed]/[progress],
    [Bash_invoked]/[completed].  Other events are no-ops. *)
val render_tool_event : backend -> Par.Types.event -> unit

val tool_arguments : string -> Yojson.Safe.t option
(** Arguments remembered by the tool-call hook for [task_id], when available. *)

(** Cost summary for session display. *)
type cost_summary = {
  llm_calls : int;
  llm_requests : int;
  prompt_tokens : int;
  completion_tokens : int;
  total_tokens : int;
  foreground_tokens : int;
  context_tokens : int;
  turn_count : int;
  metrics : (string * int) list;
  budgets : string list;
  warnings : string list;
}

val render_cost : backend -> cost_summary -> unit
val render_session_info : backend -> agent_id:string -> session_id:string -> turn_count:int -> message_count:int -> unit

val render_delegation_start : backend -> agent_type:string -> task:string -> unit
val render_delegation_tool_event : backend -> agent_type:string -> Par.Types.event -> unit
val render_delegation_result : backend -> agent_type:string -> text:string -> unit
val render_delegation_error : backend -> agent_type:string -> error:string -> unit

val render_prompt : backend -> Par_code_mode.mode -> unit
val commands : (string * string) list
(** Slash commands and their one-line descriptions: the single source for help,
    Tab completion and the hint under the prompt. *)

val command_description : string -> string option

val command_groups : (string * string list) list
(** v0.18.1: [\/help] renders commands in these sections. Every command in
    {!commands} appears in exactly one group. *)

val render_help : backend -> unit
(** Render the complete command and key-binding reference. *)

val render_help_core : backend -> unit
(** Render the ordinary-user essentials; [/help all] keeps the complete
    reference reachable without overwhelming the first 80x24 screen. *)

(** Simple fixed-width column table renderer. *)
val render_table : backend -> headers:string list -> rows:string list list -> unit

(** Flush pending markdown content and reset the parser state.
    Call this when an LLM response ends abnormally (error path) to avoid
    stale content garbling the next response. The [Done] chunk handles
    this automatically; this function is for error paths that bypass [Done]. *)
val flush_markdown : backend -> unit

(** Streaming think-tag strip.  Appends [chunk] to [buf], strips complete
    [think] and [reasoning] blocks (opening + closing tags inclusive) via
    [Par.Json_extract.strip_think_tags], and holds back unclosed / partial
    opening tags.  Returns the safe-to-render text; [buf] retains the
    held-back residue for the next call. *)
val strip_think_streaming : Buffer.t -> string -> string
