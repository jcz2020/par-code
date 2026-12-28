(** The interactive session owns one active policy. Only excluded paths
    persist. A failed load requires review for every edit. *)
type t
type permission = Default | Ask | Project | Allow
type settings = { bash : permission; edit : permission }

val activate : db_path:string -> scope:string -> sid:string -> unit
val snapshot : unit -> t option
val restore : t option -> unit
val with_resumed_session : db_path:string -> scope:string -> sid:string -> (unit -> 'a) -> 'a
val clear : unit -> unit

val of_config : string -> permission
val configure : Par_code_config.config -> unit
val defaults : unit -> settings
val overrides : unit -> settings
val effective : unit -> settings
val switch : permission -> unit
(** Replace both overrides atomically. [Default] drops temporary grants. *)

val unreadable : unit -> bool
val permission : unit -> permission
val set_permission : permission -> unit
(** Change only the edit override from the pending review. *)

val protected : unit -> string list
val needs_review : unit -> bool
val requires : workspace:Par.Workspace.workspace -> string list -> bool
val exclude : workspace:Par.Workspace.workspace -> string list -> unit
val remove : string -> (unit, string) result
val flush : unit -> (unit, string) result
(** Retry exclusions that could not be saved during tool review. *)
