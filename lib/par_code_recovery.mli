(** User-facing state for durable invoke recovery. *)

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

val stale_after_seconds : float

val age_label : now:float -> float -> string

val is_stale : now:float -> Par.Types.orphaned_invoke_info -> bool

val status_label : Par.Types.orphaned_invoke_status -> string

val banner :
  now:float ->
  width:int ->
  orphans:Par.Types.orphaned_invoke_info list ->
  restore_available:bool ->
  banner option

val action_command : action -> string option

val short_id : string -> string

val picker_items :
  now:float -> Par.Types.orphaned_invoke_info list -> string list

val guidance :
  width:int -> orphans:Par.Types.orphaned_invoke_info list ->
  restore_available:bool -> string list

val resolve :
  prefix:string -> Par.Types.orphaned_invoke_info list ->
  (Par.Types.orphaned_invoke_info, string) result

val discard_details :
  now:float -> Par.Types.orphaned_invoke_info list -> string list

val discard_all :
  Par.Types.orphaned_invoke_info list ->
  forget:(string -> (unit, string) result) ->
  Par.Types.orphaned_invoke_info list * (string * string) list
(** Returns [(remaining, failures)] after attempting every discard. *)
