(** Session management for par-code.

    Provides listing, loading, and partial-ID resolution for saved sessions
    stored in the SQLite conversations table. *)

open Par

type session_info = {
  id : string;
  event_count : int;
  first_event_at : float;
  last_event_at : float;
  title : string;
}

val format_age : float -> string
(** Human-readable age string ("5m ago", "2h ago", "3d ago"). *)

val turn_count_of_conversation : Types.conversation -> int
(** Read the persisted par-code turn count, falling back to the number of user
    messages for sessions saved before this metadata existed. *)

val recovered_turn_count : Par.Types.conversation -> int
val with_turn_count : Types.conversation -> int -> Types.conversation
(** Store the current turn count in conversation metadata. *)

val migrate_legacy_scopes : Sqlite3.db -> unit
(** Backfill empty-scope conversations from checkpoints.project_id.
    Idempotent — no-op when no legacy rows exist. Called automatically
    by [list_sessions]. *)

val list_sessions_from_db : Sqlite3.db -> scope:string -> limit:int -> session_info list
(** List sessions from an already-open database, newest first. Starts from
    [conversations] so a forked session with no events still appears. Title is
    populated by {!list_sessions}; raw callers get a placeholder. *)

val list_sessions : limit:int -> (session_info list, string) result
(** List sessions for the current project, newest first.
    Errors include DB failures. Returns empty list if no sessions. *)

val parse_list_limit : string -> int
(** Parse [/sessions N]: positive N capped at 200, otherwise 20. *)

val replay_omitted : Types.message list -> int
(** Messages whose tool/system content cannot be replayed as text; the TUI
    reports this count instead of silently dropping them. *)

val load : string -> (Types.conversation option, string) result
(** Load a full conversation by session ID. Returns [Ok None] if not found. *)

val load_most_recent_scoped : unit -> ((string * Types.conversation) option, string) result
(** Load the most recent conversation for the current project scope.
    Returns [Ok None] if no sessions exist for this project. *)

val persistence_path : unit -> string
val scoped_orphans :
  workspace:Par.Workspace.workspace -> scope:string ->
  Par.Types.orphaned_invoke_info list ->
  (Par.Types.orphaned_invoke_info list, string) result

val resolve_scoped_id : string -> (string, string) result
val resolve_id : string -> (string, string) result
(** Resolve a session ID or unique prefix to a full session ID.
    If [prefix] is >= 36 chars, treated as full UUID.
    If shorter, searches for unique prefix match; errors if ambiguous. *)

val truncate_utf8 : string -> int -> string
(** [truncate_utf8 s max_bytes] returns a prefix of [s] of at most
    [max_bytes] bytes that ends on a UTF-8 character boundary. *)

val resolve_title : string -> string
(** Extract the first user message from a session as its display title.
    Returns "(unavailable)" if the session cannot be loaded. *)

val render_transcript :
  session_id:string -> full:bool -> Par.Types.conversation -> string
(** Render a saved conversation as readable text. [full=false] keeps compact
    tool results; [full=true] includes full tool results and system messages. *)

val export_markdown :
  session_id:string -> full:bool -> Par.Types.conversation -> string
(** Render a saved conversation as Markdown for shell export. *)

val fork : string -> (string, string) result
(** Fork a session: copy its conversation to a new session ID.
    Returns [Ok new_id] on success. The original session is untouched. *)

val mark_session_deleted : string -> unit
(** Record a session tombstone before deletion starts so background
    checkpoint/extractor fibers skip writes instead of resurrecting rows. The
    tombstone is kept in memory and written to the host database, so another
    process that deletes the session is visible here too. *)

val is_session_deleted : string -> bool
(** Whether [session_id] was deleted, by this process or by another one that
    wrote the tombstone to the host database. The in-memory set is bounded to
    the most recent 1024 ids; UUIDs are never reused. *)

val delete_host_data : string -> (unit, string) result
(** Delete host-owned checkpoints and cost rows for one session in a single
    transaction. Provider consent is endpoint-scoped and is intentionally
    retained. *)

val delete :
  string ->
  ((Par.Types.session_delete_result * string option), string) result
(** Delete one session through PAR's atomic persistence API, then clean the
    host-owned side tables. The second tuple component reports a cleanup error
    after the SDK deletion already committed; rerunning this idempotent
    operation retries that cleanup. *)

val generate_uuid : unit -> string
(** Mint a fresh session identifier. *)
