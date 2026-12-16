(** Safe project workspace resolution and Git-state isolation. *)

val resolve_candidate : string -> (string, string) result
(** Canonicalize an existing directory. Relative paths resolve against the
    current directory; missing paths and non-directories are rejected. *)

val unsafe_root_reason : ?home:string -> string -> string option
(** Return why [root] is unsafe as an agent workspace, or [None].
    Rejects [/], [$HOME], and every ancestor of [$HOME]. A directory inside
    [$HOME] is allowed. *)

val runtime_workspace : string -> (Par.Workspace.workspace, string) result
(** Build a PAR workspace rooted at [root] with the default sensitive
    prefixes extended by par-code's global config directory and common
    credential files. *)

val admit_file : Par.Workspace.workspace -> string -> (string, string) result
(** Resolve a file path through the PAR workspace policy and return its
    canonical absolute path. *)

val ensure_git_exclude : root:string -> (unit, string) result
(** Append [.par/] to the enclosing repository's real Git
    [info/exclude] exactly once. Non-Git directories are a no-op.
    Worktrees and repositories with a [.git] file are supported. *)

val has_git_repo : root:string -> bool
(** True when [root] or an ancestor contains [.git], including worktrees where
    [.git] is a file. *)

val tty_pair : unit -> bool * bool
(** [(stdin_is_tty, stdout_is_tty)], defensively returning [false] on
    errors. *)

val prepare :
  ?interactive:bool ->
  ?workspace:string ->
  unit ->
  (Par.Workspace.workspace, string) result
(** Resolve and validate the process workspace, optionally prompting for a
    path in an interactive terminal when the default directory is unsafe.
    On success the process changes to the selected directory, ensures Git
    ignores [.par/] when applicable, and returns the guarded workspace. *)
