(** User-facing state for durable invoke recovery.

    The PAR SDK currently exposes only [(invoke_id, agent_id)]. This module keeps
    the presentation and result bookkeeping host-local until PAR provides richer
    orphan metadata and Runtime-owned mutation. *)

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

val banner :
  width:int ->
  orphans:(string * string) list ->
  restore_available:bool ->
  banner option

val action_command : action -> string option

val short_id : string -> string

val picker_items : (string * string) list -> string list

val discard_all :
  (string * string) list ->
  forget:(string -> (unit, string) result) ->
  (string * string) list * (string * string) list
(** Returns [(remaining, failures)] after attempting every discard. *)
