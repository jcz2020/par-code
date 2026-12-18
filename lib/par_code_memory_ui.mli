(* par_code_memory_ui.mli — pure parsing/formatting for the TUI /memory
   command. Side effects (database calls, confirmation, file writing) stay in
   the REPL so this module is directly unit-testable. *)

type action =
  | List of int option
  | Search of string
  | Show of string
  | Forget of string
  | Export of string option
  | Consent_status
  | Consent_on
  | Consent_off
  | Embedding_consent_status
  | Embedding_consent_on
  | Embedding_consent_off
  | Help
  | Invalid of string

val parse : string -> action
val usage : string
val format_kind : Par_code_memory.kind -> string
val format_table : ?title:string -> Par_code_memory.memory list -> string
val format_detail : Par_code_memory.memory -> string
