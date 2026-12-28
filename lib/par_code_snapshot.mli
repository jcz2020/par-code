(** Whole-workspace snapshots and undo (v0.13.0 W2).

    Each user turn is committed into a shadow git repository at
    [<root>/.par/snapshot.git] before the agent runs. [undo] restores the
    workspace — including files a shell command deleted — and records the state
    it replaced, so an undo can be undone. *)

type entry = { sha : string; reason : string; time : int }

val git_dir : string -> string
(** [<root>/.par/snapshot.git]; never the project's own `.git`. *)

val capture : root:string -> reason:string -> (string, string) result
(** Commit the current workspace. Returns the commit sha, or [""] when nothing
    changed since the last snapshot. Blocking: the REPL uses [capture_eio]. *)

val is_whole_home : ?home:string -> string -> bool
(** True for ["/"] and for [HOME] itself; those roots are never snapshotted. *)

val capture_eio :
  env:Eio_unix.Stdenv.base ->
  clock:_ Eio.Time.clock ->
  root:string ->
  reason:string ->
  ?timeout:float ->
  unit ->
  ( [ `Captured of string | `Skipped of string ], string ) result
(** Cooperative snapshot for the REPL: the git child runs under an Eio switch
    so the turn ticker can keep painting and reading keys. [Skipped] covers a
    whole-home root; [Error] carries a timeout or git failure. *)

val list_entries :
  root:string -> ?limit:int -> unit -> entry list
(** Newest first. *)

val undo : root:string -> index:int -> (string, string) result
(** [index = 0] goes back one snapshot (the state before the last turn), [1] two
    turns, and so on. Snapshots the current state first, so it is reversible. *)

val head : root:string -> (string, string) result
(** Current snapshot commit, or an error when the shadow repository has not
    been initialized yet. *)

val changed_files_since :
  root:string ->
  sha:string ->
  unit ->
  (string list, string) result
(** Workspace-relative files that differ from [sha], including untracked files
    and excluding snapshot ignores. *)

val undo_file :
  root:string ->
  index:int ->
  path:string ->
  ((string * string list), string) result
(** Restore one regular file from the selected snapshot, or remove it when the
    snapshot did not contain it. Rejects paths outside [root], traversal,
    symlinks, and [.git]/[.par] internals. Returns the restored-from message
    and the files that differed from the target snapshot before restore. *)

val restore : root:string -> sha:string -> (unit, string) result
(** Low-level restore, exposed for tests. Removes files added after [sha] and
    leaves ignored paths (`.par/`, `_build/`, …) alone. *)

type change = Overwrite | Restore | Remove
type preview = private {
  root : string;
  target : entry;
  baseline : string;
  tree : string;
  changes : (change * string) list;
}
val preview : root:string -> index:int -> (preview, string) result
val select_file : preview -> string -> (preview, string) result
val apply : preview -> (string, string) result

val export_workspace : root:string -> baseline:string -> (string,string) result
val workspace_tree : root:string -> baseline:string -> (string,string) result
val worker_tree : root:string -> baseline:string -> worker:string -> (string,string) result
val team_diff : root:string -> baseline:string -> tree:string -> (string list,string) result
val snapshot_tree : root:string -> baseline:string -> (string,string) result
val team_patch : root:string -> baseline:string -> tree:string -> (string,string) result
