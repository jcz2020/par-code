(** Bounded execution of the user-configured Goal verification command. *)

type outcome =
  | Exited of int * string
  | Timed_out of string
  | Cancelled of string
  | Unavailable of string

val run :
  rt:Par.Runtime.runtime ->
  command:string ->
  timeout:float ->
  is_cancelled:(unit -> bool) ->
  unit ->
  outcome
(** Run [command] through the platform shell with a bounded captured output
    (32 KiB), cancellation polling, and a wall-clock timeout. The caller
    owns user approval and rendering. *)
