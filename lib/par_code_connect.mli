(** Provider connection flows shared by `par connect` and the TUI. *)

val provider_choices : unit -> (int * Par_code_providers.preset) list

val needs_explicit_base : string -> bool
(** True for the [custom] preset and for unknown provider names: those must
    carry a user-supplied API base instead of falling back to a built-in one. *)

val validate_profile : Par_code_providers.profile -> (unit, string) result
(** Shared CLI/TUI rule: a model is required, a custom/unknown provider
    requires an explicit API base, and a known preset with a default endpoint
    requires its API key (entered or via the preset's env var); explicit
    non-default bases may stay keyless for local servers. *)

val validate_base : Par_code_providers.profile -> (unit, string) result
(** The API-base half of the rule, usable before a model has been selected
    (and before any network request is made). *)

val merge_model_choices :
  fetched:string list -> fallback:string list -> current:string -> string list
(** Provider-first list for the model picker, keeping the current model at the
    front and removing duplicates. *)

type choice = [ `Index of int | `Name of string ]

val parse_choice : count:int -> string -> choice
(** Number within [1..count] selects that entry; anything else is a name. *)

val run : ?ui:Par_code_ui.backend -> unit -> (unit, string) result
(** Interactive add/update of one provider: numbered picker, masked key, model
    catalog fetch + selection, save + activate. *)

val refresh_all : unit -> unit
(** Refresh every configured provider's catalog into
    [~/.par/models-cache.json]; used by the detached startup refresh. *)

val list : ?ui:Par_code_ui.backend -> unit -> unit
(** Print the active provider and every profile. *)

val use : ?ui:Par_code_ui.backend -> string -> (unit, string) result
val remove : ?ui:Par_code_ui.backend -> string -> (unit, string) result
