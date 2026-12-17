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

val fetch_models_result_with_net :
  ?timeout:float ->
  net:[< `Generic | `Unix > `Generic ] Eio.Net.ty Eio.Resource.t ->
  clock:_ Eio.Time.clock ->
  Par_code_providers.profile -> (string list, string) result

val verify_connection_with_net :
  net:[< `Generic | `Unix > `Generic ] Eio.Net.ty Eio.Resource.t ->
  clock:_ Eio.Time.clock ->
  Par_code_providers.profile -> (unit, string) result

val verify_connection :
  Par_code_providers.profile -> (unit, string) result

val fetch_models_result :
  Par_code_providers.profile -> (string list, string) result

val upsert_profile_with_consent :
  Par_code_config.config ->
  Par_code_providers.profile ->
  Par_code_config.config

val merge_model_choices :
  fetched:string list -> fallback:string list -> current:string -> string list
(** Provider-first list for the model picker. Fetched models lead, followed
    by fallback and current values not already present, with duplicates
    removed. *)

val pick_default_model :
  existing:Par_code_providers.profile option ->
  fetched:string list -> seed:string list -> string
(** Default model for the connect form: keep a real existing profile's model,
    otherwise prefer the fetched provider list, then the fallback seed. *)

type choice = [ `Index of int | `Name of string ]

val parse_choice : count:int -> string -> choice
(** Number within [1..count] selects that entry; anything else is a name. *)

type local_endpoint = {
  label : string;
  base_url : string;
  models : string list;
}

val local_endpoints : unit -> Par_code_embedding.candidate list
(** Loopback Ollama, LM Studio, llama.cpp, and vLLM candidates in probe
    order. *)

val probe_local_models : ?timeout:float -> unit -> local_endpoint list
(** Probe the local endpoints with a short per-endpoint timeout. Returns only
    reachable services that expose at least one model; never installs
    anything. *)

val probe_local_models_with_net :
  ?timeout:float ->
  net:[< `Generic | `Unix > `Generic ] Eio.Net.ty Eio.Resource.t ->
  clock:_ Eio.Time.clock ->
  unit ->
  local_endpoint list
(** Same probe using an existing Eio network/clock capability (for the TUI,
    which is already inside [Eio_main.run]). *)

val local_profile :
  Par_code_embedding.candidate -> models:string list -> model:string ->
  Par_code_providers.profile
(** Build a keyless profile for a discovered local endpoint. *)

val cloud_choices :
  ?getenv:(string -> string option) ->
  unit ->
  Par_code_providers.preset list * Par_code_providers.preset list
(** [(primary, advanced)]. Primary lists providers whose environment API key
    is already present first, then three recommended cloud presets; advanced
    contains the remaining presets. Local Ollama is excluded because it is
    reached through the local-model path. *)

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
