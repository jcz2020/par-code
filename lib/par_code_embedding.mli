(** Zero-config local embedding discovery and runtime status. *)

type candidate_kind = Ollama | Lm_studio | Openai_compatible

type candidate = {
  base_url : string;
  label : string;
  kind : candidate_kind;
  api_key : string option;
  headers : (string * string) list;
}
(** Explicit-base candidates may carry configured credentials; auto-discovery
    candidates always have [api_key = None] and [headers = []]. *)

type discovered = {
  base_url : string;
  model : string;
  dimension : int;
  label : string;
}

type discovery_result =
  | Found of discovered
  | Disabled
  | Not_found

type origin = Configured | Auto_local of string

type index_state =
  | Indexed
  | Unavailable
  | Sync_failed of string
  | Pending of int
(** [Pending n] means n memories still have no vector and the index needs an
    explicit rebuild ([par memory reindex]). *)

type status =
  | Off of string
  | Ready of {
      origin : origin;
      base_url : string;
      model : string;
      dimension : int option;
      index : index_state;
    }

val auto_detect_enabled : ?getenv:(string -> string option) -> unit -> bool
(** [PAR_EMBEDDING_AUTO_DETECT] accepts 0/false/off/no to disable automatic
    local embedding discovery. Default is enabled. *)

val is_loopback_url : string -> bool
val normalize_openai_base : string -> string
val ollama_host_base : string -> string option

val consent_endpoint :
  ?getenv:(string -> string option) ->
  Par_code_config.config ->
  string option
(** Endpoint the memory-embedding consent commands act on: explicit
    [embedding_base_url], otherwise a configured [OLLAMA_HOST], otherwise the
    active provider's embedding endpoint. *)

val filter_candidates :
  allow_candidate:(string -> bool) -> candidate list -> candidate list
(** Apply the consent boundary before any HTTP probe; rejected candidates are
    dropped without touching them. *)

val candidates :
  ?embedding_base_url:string ->
  ?embedding_api_key:string ->
  ?embedding_headers:(string * string) list ->
  ?active_profile:Par_code_providers.profile ->
  ?ollama_host:string ->
  unit ->
  candidate list
(** Deterministic probe order: configured embedding base, active local
    provider base, OLLAMA_HOST, then loopback Ollama/LM Studio/llama.cpp/vLLM
    defaults. Duplicate normalized bases are kept once. *)

val models_from_openai_json : Yojson.Safe.t -> string list
val embedding_models_from_lmstudio_json : Yojson.Safe.t -> string list
val models_from_ollama_tags_json : Yojson.Safe.t -> string list

val models_to_probe :
  ?explicit_embedding_models:string list ->
  ?limit:int ->
  string list ->
  string list
(** Explicit embedding-typed models come first, then names matching embedding
    model patterns; when neither exists, one arbitrary model is tried so a
    dedicated embedding server with a custom model name still works. *)

val parse_embedding_dimension : Yojson.Safe.t -> int option

val discover :
  ?getenv:(string -> string option) ->
  ?timeout_get:float ->
  ?timeout_embed:float ->
  net:[ `Generic ] Eio.Net.ty Eio.Net.t ->
  embedding_base_url:string option ->
  ?embedding_api_key:string ->
  ?embedding_headers:(string * string) list ->
  active_profile:Par_code_providers.profile option ->
  allow_candidate:(string -> bool) ->
  unit ->
  discovery_result
(** Probe local candidates and confirm a model by POSTing a tiny embedding
    request to [<base>/embeddings]. Callers must set the PAR HTTP clock
    ([Par.Http_client.set_clock]) so per-request timeouts are active. *)

val set_status : status -> unit
val status : unit -> status
val format_status : status -> string
val status_line : unit -> string
