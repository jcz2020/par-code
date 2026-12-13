(** Named model-provider profiles and the routing LLM service that lets one
    Runtime reach several providers. *)

type api = Openai | Anthropic | Ollama

val api_of_string : string -> api
val string_of_api : api -> string

type profile = {
  name : string;
  api : api;
  api_base : string option;
  api_key : string;
  models : string list;
  model : string;
  headers : (string * string) list;
  session_header : string option;
}

type preset = {
  id : string;
  label : string;
  api : api;
  api_base : string;
  key_env : string option;
  models : string list;
  note : string option;
}

val presets : preset list
val find_preset : string -> preset option
val effective_api_key : profile -> string
val infer_session_header : ?id:string -> string option -> string option
val profile_of_preset : ?api_key:string -> ?model:string -> preset -> profile

val legacy_profile :
  provider:string -> api_key:string -> api_base:string option ->
  model:string -> models:string list -> profile

val find_profile : profile list -> string -> profile option

val label : profiles:profile list -> profile -> string -> string
(** [label ~profiles p model] is ["p/model"] when more than one profile is
    configured and the bare [model] otherwise. *)

val parse_model_ref : profiles:profile list -> string -> string option * string
(** Splits ["profile/model"] only when the prefix names a configured profile,
    so OpenRouter ids such as ["anthropic/claude-3"] stay intact. *)

val model_config :
  temperature:float -> max_tokens:int option -> top_p:float option ->
  profile -> string -> Par.Types.model_config

val to_yojson : profile -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (profile, string) result
val profiles_of_yojson : Yojson.Safe.t -> profile list

val make_llm_service :
  active:string ref -> profiles:profile list ref ->
  [< `Generic | `Unix > `Generic ] Eio.Net.ty Eio.Resource.t ->
  Par.Types.llm_service
(** Routes each request to the client of the profile named by
    [model_config.provider] ([`Custom name]); falls back to the first profile
    when the tag does not name one. *)

val list_models_for_profile :
  net:[< `Generic | `Unix > `Generic ] Eio.Net.ty Eio.Resource.t ->
  profile -> (string list, string) result
(** Ask one profile's provider for its model catalog. The profile is isolated
    from the active runtime; names are returned without a [profile/] prefix. *)
