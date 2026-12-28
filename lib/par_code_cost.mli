(** Host-owned accounting for every LLM request/response in one Runtime.

    The ledger receives events through a caller-supplied PAR event bus and
    persists per-session counters in par.db. PAR owns provider execution;
    this module owns only host-side observability. *)

type t

type snapshot = {
  requests : int;
  responses : int;
  prompt_tokens : int;
  completion_tokens : int;
  total_tokens : int;
}

val empty_snapshot : snapshot
val create : path:string -> t
val close : t -> unit

val make_event_bus :
  ?on_event:(Par.Types.event -> unit) ->
  t ->
  switch:Eio.Switch.t ->
  Par.Types.event_bus_service
(** [on_event] observes every published event before the SDK dispatcher fans it
    out; exceptions are ignored so accounting never breaks delivery. *)

val set_current : t -> unit
val clear_current : unit -> unit
val current_snapshot : session_id:string -> snapshot

val snapshot : t -> session_id:string -> snapshot
(** Read persisted counters for [session_id]. Unknown sessions yield zeros. *)

val observe_team : (Par.Types.event -> unit) -> (unit -> 'a) -> 'a
