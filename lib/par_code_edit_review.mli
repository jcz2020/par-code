(** Structured file-change review with per-item partial acceptance. *)

type item = {
  label : string;
  paths : string list;
  lines : (string * Par_code_ui.style) list;
}

type decision = {
  input : Yojson.Safe.t;
  rejected : string list;
}

type t = {
  title : string;
  routine : bool;
  items : item list;
  decide : bool list -> decision option;
}

val prepare :
  cwd:string ->
  ?workspace:Par.Workspace.workspace ->
  tool:string ->
  input:Yojson.Safe.t ->
  unit ->
  t option
(** Build selectable items and a closure that:
    - returns [None] when nothing was selected;
    - returns the original input when everything was selected;
    - otherwise returns the modified tool input accepted by PAR's
      [Hook.Modify].

    [edit] selects edit entries, [apply_patch] selects hunks (with new/deleted
    files kept whole-file), and overwriting [write] selects hunks. *)

val suspend_rejections : unit -> (unit -> unit)
(** Clear per-turn reminders before recovery. The returned function restores
    the previous session's reminders if the recovery fails. *)

val record_rejected : string list -> unit
(** Queue a concise note for the next model turn. *)

val take_rejected_appendix : unit -> string option
(** Consume queued notes as an appendix. Empty when no partial rejection was
    recorded. *)

val take_error : unit -> string option
(** Consume the reason the latest [decide] returned [None] when the user did
    make a selection but it could not be applied safely. *)
