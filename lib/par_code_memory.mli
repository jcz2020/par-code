(* par_code_memory.mli — v0.3.3: storage delegated to PAR SDK Sqlite_memory. *)

type t

type kind = Preference | Convention | Insight | Gotcha | Task_map

type memory = {
  id : string;
  project_id : string;
  kind : kind;
  content : string;
  summary : string;
  citations : string list;
  created_at : float;
  updated_at : float;
  last_used_at : float option;
  usage_count : int;
  source : [`Manual | `Agent | `Import];
}

val open_db : ?path:string ->
  ?embedding_fn:Par_memory.Memory_service.embedding_fn ->
  ?embedding_model:string ->
  ?dimension:int ->
  ?infer_dimension:bool ->
  ?force_rebuild:bool ->
  ?max_auto_backfill:int ->
  unit -> (t, [> `Db_error of string]) result
(** [infer_dimension] forwards to PAR's memory store when an embedding
    function is active: the first real vector decides the table dimension
    instead of requiring a preconfigured integer.

    [force_rebuild] rebuilds the vector index even when the gap is larger than
    [max_auto_backfill] (the automatic bound). [max_auto_backfill] caps how
    many missing vectors a start may rebuild on its own; a bigger gap stays
    pending and is reported by [pending_backfill]. *)

val pending_backfill : t -> int
(** Memories that still have no vector. A non-zero value means the vector
    index is incomplete; [par memory reindex] finishes the job. *)

val backfill_note : t -> string option
(** One line about what the last open did to the vector index (a rebuild with
    its duration, or a pending gap). The TUI shows it in the transcript. *)


val vector_dimension : t -> int option
(** Dimension of the active PAR vector index, or [None] when the
    sqlite-vec extension/table is unavailable. *)

val rebuild_embedding_index :
  t -> (int, [> `Db_error of string]) result
(** Request a transactional vector rebuild through PAR and return the number
    of re-embedded memories. Normally a model or dimension change is detected
    and rebuilt while opening the store, so callers rarely need this explicit
    operation. Failure leaves keyword/FTS search intact. *)

val embedding_model : t -> string option
(** The model identity persisted by PAR's memory metadata. *)

val embedding_dimension : t -> int
(** The dimension persisted by PAR for this memory store. *)

val close : t -> unit

val drop_legacy_conversation_fts : Sqlite3.db -> unit
(** v0.17.0: drop the pre-SDK conversation FTS table and its triggers. Safe to
    call on every open; objects absent from a fresh database. *)

val raw_db : t -> Sqlite3.db

val resolve_project_id : unit -> string

val add : t -> project_id:string -> kind:kind -> content:string ->
          summary:string -> citations:string list -> source:[< `Manual | `Agent | `Import] ->
          (string, [> `Db_error of string]) result

val forget : t -> id:string -> (unit, [> `Db_error of string]) result

val list : t -> project_id:string -> ?limit:int -> unit ->
           (memory list, [> `Db_error of string]) result

val recall : t -> project_id:string -> query:string -> ?limit:int -> unit ->
             (memory list, [> `Db_error of string]) result

val render_index : t -> project_id:string -> string

val export_markdown : t -> project_id:string -> string

val prune_stale : t -> project_id:string -> older_than_days:float ->
                  (int, [> `Db_error of string]) result

val prune_stale_dry_run : t -> project_id:string -> older_than_days:float ->
                          (int, [> `Db_error of string]) result

type storage_stats = {
  page_size : int;
  page_count : int;
  freelist_count : int;
  free_bytes : int;
  auto_vacuum : int;  (* 0 = off, 1 = full, 2 = incremental *)
}
(** v0.16.0: page-level picture of the shared database file. *)

val storage_stats : t -> (storage_stats, [> `Db_error of string]) result

val reclaim :
  t ->
  mode:[ `Incremental | `Full ] ->
  (storage_stats * storage_stats, [> `Db_error of string]) result
(** v0.16.0: release pages left on the freelist by deleted sessions/memories.
    [`Incremental] releases the freelist in place (and switches the database to
    auto_vacuum=INCREMENTAL first, which needs one full rewrite); [`Full] always
    runs VACUUM. Returns the stats before and after. *)

val resolve_memory_id : t -> project_id:string -> string ->
                        (string, string) result
