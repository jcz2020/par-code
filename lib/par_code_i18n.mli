(** Small host-side message catalog for the ordinary-user surfaces.

    Diagnostics and logs stay in English. Interactive setup, approvals,
    project selection, Goal, help, cost, memory, and session prompts use this
    catalog. *)

type language = En | Zh_cn

val of_code : string -> language
(** Resolve a configured language code. Unknown values fall back to English. *)

val detect :
  ?config_language:string ->
  ?getenv:(string -> string option) ->
  unit ->
  language
(** Resolve [auto] from [LC_ALL], [LC_MESSAGES], then [LANG]. A Chinese locale
    selects Simplified Chinese; every other locale selects English. *)

val set_config_language : string -> unit
(** Apply the configured [language] value to this process. Called when the
    runtime starts; [auto] remains environment-driven. *)

val current : unit -> language
(** Return the configured language, or resolve [auto] from the environment
    when no language has been set for this process. *)

val t : ?language:language -> string -> string
(** Look up one message key using {!current} unless [language] is supplied.
    Missing keys return the key unchanged so callers notice catalog drift. *)

val tf :
  ?language:language ->
  string ->
  (string -> string) ->
  string
(** Look up [key], then pass the template to [f]. Used for short dynamic
    messages without adding a full format-string API. *)

val ts :
  ?language:language ->
  string ->
  string list ->
  string
(** Look up [key] and replace consecutive [%s] placeholders with [values]. *)
