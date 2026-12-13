(** Persisted per-provider model catalogs ({~/.par/models-cache.json}). *)

type entry = {
  name : string;
  base : string option;
  models : string list;
  updated_at : float;
}

val load : unit -> entry list
val models_for : entry list -> name:string -> base:string option -> string list
val update : name:string -> base:string option -> string list -> unit
(** Merge one provider's fetched list into the cache; empty lists are ignored
    so a transient API failure never erases a good catalog. *)
