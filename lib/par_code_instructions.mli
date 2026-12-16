(** User- and project-level instruction files (AGENTS.md, CLAUDE.md). *)

type source = User | Project

type entry = {
  source : source;
  path : string;
  content : string;
  truncated : bool;
}

val max_file_bytes : int
val max_total_bytes : int

val load : project_root:string -> config_dir:string -> entry list
(** Read [config_dir/AGENTS.md], [config_dir/CLAUDE.md], then
    [project_root/AGENTS.md], [project_root/CLAUDE.md]. Missing, binary,
    symlinked and over-limit files are skipped or truncated; project files come
    last so they take precedence on conflict. *)

val render_entries : entry list -> string

val render : project_root:string -> config_dir:string -> unit -> string option
(** Remarkup appendix for [Runtime.invoke ~system_prompt_appendix], or [None]
    when no instruction files exist. *)

val loaded_paths : project_root:string -> config_dir:string -> unit -> string list
(** Paths that were actually loaded, in precedence order. *)
