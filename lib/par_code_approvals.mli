(* par_code_approvals.mli — Bash approval pattern store + workspace classifier. *)

(** {1 Pattern store} *)

(** Load persisted approval patterns from [.par/approvals.json].
    Returns [[]] if the file is missing or corrupt. *)
val load : unit -> string list

(** [add pattern] appends [pattern] to the store and writes atomically. *)
val add : string -> unit

(** {1 Workspace classifier} *)

(** Classification of a bash command relative to a workspace. *)
type class_ =
  | In_project
  | External_path of string list
  | Sensitive of string list
  | Unknown

(** [classify ws ~argv] classifies a bash command by inspecting its argv
    tokens for path-like arguments and testing each against [Workspace.admit].

    Error mapping (documented in-module):
    - [Ok _] → path is in-project (not collected)
    - [Error (Invalid_input "absolute path not under any workspace root")] → external
    - [Error (Permission_denied _)] → sensitive
    - [Error (Invalid_input "path contains ..")] → Unknown (fail-closed)
    - [Error (Invalid_input "path contains :")] → Unknown (fail-closed)
    - [Error _] → Unknown (fail-closed)

    If no path-like tokens are found, returns [In_project].
    Delete-class commands (rm/mv/dd/shred/truncate) are forced to
    [External_path [argv0]] regardless of paths. Tokens containing [$, ~ or]
    a backtick are [Unknown] (the shell would expand them; the store cannot
    resolve them). Sensitive basenames (dotenv, private keys, certificate
    suffixes) and conventional secret directories are [Sensitive] even when
    their path is inside the workspace. *)
val classify : Par.Workspace.workspace -> argv:string list -> class_

val ordinary_target : Par.Workspace.workspace -> string -> bool
(** Admitted, non-sensitive project file suitable for routine editing. *)

val routine_build : string list -> bool
(** Complete argument vectors for conventional project builds and tests. *)

(** {1 Bash approval policy} *)

(** [Allow] runs the command; [Ask reason] must reach a human (the reason is
    shown in the approval modal). *)
type command_verdict =
  | Allow
  | Ask of string

(** [screen_command ~mode ~patterns ~has_git_root ~force_ask ~argv ~full_cmd
    ~workspace] is the pure approval decision. [force_ask] makes every command
    ask (the `PAR_APPROVAL_STRICT=1` safety fallback). Persisted patterns are
    exact command strings; patterns ending in [*] are legacy wildcards and are
    ignored. [Always] allows everything, [Ask] auto-allows only inspection
    commands whose paths are in the project, and [Auto_project] adds known builds
    and tests. [env/printenv], shell interpreters with [-c],
    [find -exec/-delete], [git] options that read/write outside or push, and
    unresolved shell expansions always ask. *)
val screen_command :
  mode:[ `Ask | `Auto_project | `Always ] ->
  patterns:string list ->
  has_git_root:bool ->
  force_ask:bool ->
  argv:string list ->
  full_cmd:string ->
  workspace:Par.Workspace.workspace option ->
  command_verdict

(** Conservative check used by the one-shot write guard: [true] when the
    command may change files (delete/move/redirect-like flags, shell
    interpreters, [find] write actions, git writes, unknown commands), and
    [false] for known read-only inspection commands. *)
val command_may_write : string list -> bool
