(** Read-only, newest-page-first access to saved user and assistant text. *)
type t
val create : sid:string -> omitted:int -> Par.Types.message list -> t
val label : t -> string
val has_more : t -> bool
val page : ?all:bool -> limit:int -> t -> Par_code_ui.image list
(** Consume the next group of earlier entries in chronological order. *)
