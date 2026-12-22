(* par_code_providers.ml — Named model-provider profiles and the routing
 * LLM service that lets one Runtime talk to several providers.
 *
 * PAR's [llm_service] receives the full [model_config] on every request, so a
 * host-side composite can dispatch each call to the client for the profile the
 * active model belongs to. Nothing here changes PAR: the built-in
 * [Openai_provider] / [Anthropic_provider] still do the wire work. *)

open Par

type api = Openai | Anthropic | Ollama

let api_of_string s =
  match String.lowercase_ascii (String.trim s) with
  | "anthropic" | "messages" -> Anthropic
  | "ollama" -> Ollama
  | _ -> Openai

let string_of_api = function
  | Openai -> "openai"
  | Anthropic -> "anthropic"
  | Ollama -> "ollama"

type profile = {
  name : string;
  api : api;
  api_base : string option;
  api_key : string;
  models : string list;
  (* Last model selected for this profile; /provider returns here. *)
  model : string;
  (* v0.20.1: static headers sent on every request (PAR >= 0.20.0 Custom). *)
  headers : (string * string) list;
  (* Header whose value is generated per request (e.g. x-opencode-session). *)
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

(* Endpoints were probed on 2026-12-13: each answers 401/400 (not 404) to a
   bogus key, so the route exists. Presets are seeds; every field is editable
   afterwards. opencode-go needs a request header PAR cannot send yet — the
   note and docs point at the upstream issue instead of hiding it. *)
let presets : preset list =
  [
    { id = "openai"; label = "OpenAI"; api = Openai;
      api_base = "https://api.openai.com/v1"; key_env = Some "OPENAI_API_KEY";
      models = [ "gpt-5.6-terra"; "gpt-4o" ]; note = None };
    { id = "anthropic"; label = "Anthropic"; api = Anthropic;
      api_base = "https://api.anthropic.com"; key_env = Some "ANTHROPIC_API_KEY";
      models = [ "claude-sonnet-5-5"; "claude-haiku-5-5" ]; note = None };
    { id = "ollama"; label = "Ollama (local)"; api = Ollama;
      api_base = "http://localhost:11434/v1"; key_env = None;
      models = []; note = None };
    { id = "opencode"; label = "OpenCode Zen"; api = Openai;
      api_base = "https://opencode.ai/zen/v1"; key_env = Some "OPENCODE_API_KEY";
      models = [ "deepseek-v4.1-flash"; "glm-5.4"; "claude-sonnet-5-5";
                 "gpt-6-luna" ];
      note = Some "Zen endpoint; Anthropic-protocol models need the opencode-anthropic preset (base https://opencode.ai/zen)" };
    { id = "opencode-anthropic"; label = "OpenCode Zen (messages)"; api = Anthropic;
      api_base = "https://opencode.ai/zen"; key_env = Some "OPENCODE_API_KEY";
      models = [ "claude-sonnet-5-5"; "claude-haiku-5-5"; "qwen3.8-max" ];
      note = Some "Anthropic messages route of OpenCode Zen" };
    { id = "opencode-go"; label = "OpenCode Go"; api = Openai;
      api_base = "https://opencode.ai/inference/go/v1";
      key_env = Some "OPENCODE_GO_API_KEY";
      models = [ "deepseek-v4.1-flash"; "glm-5.4"; "minimax-m4"; "qwen4-max" ];
      note = Some "routes via PAR Custom provider; sends x-opencode-session per request (PAR >= 0.20.0)" };
    { id = "opencode-go-anthropic"; label = "OpenCode Go (messages)"; api = Anthropic;
      api_base = "https://opencode.ai/inference/go";
      key_env = Some "OPENCODE_GO_API_KEY";
      models = [ "claude-haiku-5-5"; "claude-sonnet-5-5" ];
      note = Some "routes via PAR Custom provider; sends x-opencode-session per request (PAR >= 0.20.0)" };
    { id = "openrouter"; label = "OpenRouter"; api = Openai;
      api_base = "https://openrouter.ai/api/v1"; key_env = Some "OPENROUTER_API_KEY";
      models = []; note = None };
    { id = "deepseek"; label = "DeepSeek"; api = Openai;
      api_base = "https://api.deepseek.com/v1"; key_env = Some "DEEPSEEK_API_KEY";
      models = [ "deepseek-chat"; "deepseek-reasoner" ]; note = None };
    { id = "moonshot"; label = "Moonshot / Kimi"; api = Openai;
      api_base = "https://api.moonshot.cn/v1"; key_env = Some "MOONSHOT_API_KEY";
      models = [ "kimi-k2-0905-preview" ]; note = None };
    { id = "zai"; label = "Z.ai / GLM"; api = Openai;
      api_base = "https://api.z.ai/api/paas/v4"; key_env = Some "ZAI_API_KEY";
      models = [ "glm-5.4"; "glm-5.3" ]; note = None };
    { id = "bigmodel"; label = "BigModel (CN)"; api = Openai;
      api_base = "https://open.bigmodel.cn/api/paas/v4";
      key_env = Some "BIGMODEL_API_KEY"; models = [ "glm-4.6" ]; note = None };
    { id = "groq"; label = "Groq"; api = Openai;
      api_base = "https://api.groq.com/openai/v1"; key_env = Some "GROQ_API_KEY";
      models = []; note = None };
    { id = "mistral"; label = "Mistral"; api = Openai;
      api_base = "https://api.mistral.ai/v1"; key_env = Some "MISTRAL_API_KEY";
      models = []; note = None };
    { id = "xai"; label = "xAI"; api = Openai;
      api_base = "https://api.x.ai/v1"; key_env = Some "XAI_API_KEY";
      models = [ "grok-4.7" ]; note = None };
    { id = "minimax"; label = "MiniMax (CN)"; api = Openai;
      api_base = "https://api.minimaxi.com/v1"; key_env = Some "MINIMAX_API_KEY";
      models = [ "MiniMax-M3.1-flash" ]; note = None };
    { id = "gemini"; label = "Google Gemini (OpenAI-compatible)"; api = Openai;
      api_base = "https://generativelanguage.googleapis.com/v1beta/openai";
      key_env = Some "GEMINI_API_KEY"; models = [ "gemini-3.5-flash" ]; note = None };
    { id = "custom"; label = "Custom (OpenAI-compatible)"; api = Openai;
      api_base = ""; key_env = None; models = [];
      note = Some "set api_base explicitly" };
  ]

let find_preset id =
  let id = String.lowercase_ascii (String.trim id) in
  List.find_opt (fun p -> p.id = id) presets

let env_opt name =
  match Sys.getenv_opt name with Some v when String.trim v <> "" -> Some v | _ -> None

let resolve_api_key (p : profile) : string =
  if String.trim p.api_key <> "" then p.api_key
  else
    match find_preset p.name with
    | Some preset ->
      (match preset.key_env with
       | Some env -> Option.value (env_opt env) ~default:""
       | None -> "")
    | None -> ""

(* Local Ollama ignores auth but PAR's OpenAI client rejects an empty key. *)
let effective_api_key (p : profile) : string =
  match resolve_api_key p with
  | "" when p.api = Ollama -> "ollama"
  | key -> key

let contains_sub hay needle =
  let n = String.length needle in
  let h = String.length hay in
  let rec go i =
    if i + n > h then false
    else if String.sub hay i n = needle then true
    else go (i + 1)
  in
  n = 0 || go 0

(* OpenCode's Go gateway routes by a per-request session id. Accept the preset
   id as well as a hand-entered base URL, so "opencode" + Go base does not
   silently lose the header (v0.20.2 review feedback). *)
let infer_session_header ?(id = "") (base : string option) : string option =
  match String.lowercase_ascii id with
  | "opencode-go" | "opencode-go-anthropic" -> Some "x-opencode-session"
  | _ ->
    (match base with
     | Some b when contains_sub (String.lowercase_ascii b) "opencode.ai/inference/go" ->
       Some "x-opencode-session"
     | _ -> None)

let profile_of_preset ?(api_key = "") ?model (preset : preset) : profile =
  let model =
    match model with
    | Some m when String.trim m <> "" -> m
    | _ -> (match preset.models with first :: _ -> first | [] -> "")
  in
  let base = if preset.api_base = "" then None else Some preset.api_base in
  let session_header = infer_session_header ~id:preset.id base in
  { name = preset.id; api = preset.api;
    api_base = base;
    api_key; models = preset.models; model; headers = []; session_header }
let legacy_profile ~provider ~api_key ~api_base ~model ~models : profile =
  let api = api_of_string provider in
  let name = match String.lowercase_ascii (String.trim provider) with
    | "" -> "openai"
    | "custom" -> "custom"
    | s when String.length s > 0 && s.[0] = '+' -> String.sub s 1 (String.length s - 1)
    | s -> s
  in
  { name; api; api_base; api_key; models; model;
    headers = []; session_header = infer_session_header ~id:name api_base }

let find_profile (profiles : profile list) name =
  let name = String.lowercase_ascii (String.trim name) in
  List.find_opt (fun p -> String.lowercase_ascii p.name = name) profiles

(* Labels shown by the picker switch to `profile/model` only when more than one
   profile exists; a single profile keeps bare model names. *)
let label ~(profiles : profile list) (p : profile) model =
  if List.length profiles > 1 then p.name ^ "/" ^ model else model

(* Split `profile/model` only when the prefix names a configured profile.
   OpenRouter ids such as `anthropic/claude-…` must stay intact. *)
let parse_model_ref ~(profiles : profile list) (s : string) : string option * string =
  let s = String.trim s in
  match String.index_opt s '/' with
  | None -> (None, s)
  | Some i ->
    let prefix = String.sub s 0 i in
    let rest = String.sub s (i + 1) (String.length s - i - 1) in
    if String.trim rest = "" then (None, s)
    else
      (match find_profile profiles prefix with
       | Some p -> (Some p.name, rest)
       | None -> (None, s))

let model_config ~temperature ~max_tokens ~top_p (p : profile) model :
    Types.model_config =
  { Types.provider = `Custom p.name;
    model_name = model;
    api_base = p.api_base;
    temperature;
    max_tokens;
    top_p;
    stop_sequences = None;
    thinking_budget_tokens = None;
    context_window = None }

(* ── JSON ─────────────────────────────────────────────────────────────── *)

let to_yojson (p : profile) : Yojson.Safe.t =
  `Assoc [
    ("name", `String p.name);
    ("api", `String (string_of_api p.api));
    ("api_base", (match p.api_base with Some s -> `String s | None -> `Null));
    ("api_key", `String p.api_key);
    ("models", `List (List.map (fun m -> `String m) p.models));
    ("model", `String p.model);
    ("headers", `Assoc (List.map (fun (k, v) -> (k, `String v)) p.headers));
    ("session_header",
     (match p.session_header with Some s -> `String s | None -> `Null));
  ]

let of_yojson (j : Yojson.Safe.t) : (profile, string) result =
  try
    let open Yojson.Safe.Util in
    let name = match j |> member "name" |> to_string_option with
      | Some s when String.trim s <> "" -> String.trim s
      | _ -> "" in
    if name = "" then Error "profile is missing a name"
    else
      let api = match j |> member "api" |> to_string_option with
        | Some s -> api_of_string s
        | None -> Openai in
      let api_base = match j |> member "api_base" with
        | `String s when String.trim s <> "" -> Some (String.trim s)
        | _ -> None in
      let api_key = match j |> member "api_key" |> to_string_option with
        | Some s -> s | None -> "" in
      let models = match j |> member "models" with
        | `List items -> List.filter_map to_string_option items
        | _ -> [] in
      let model = match j |> member "model" |> to_string_option with
        | Some s -> s | None -> (match models with m :: _ -> m | [] -> "") in
      let headers = match j |> member "headers" with
        | `Assoc fields ->
          List.filter_map (fun (k, v) ->
              match v with `String s -> Some (k, s) | _ -> None) fields
        | _ -> [] in
      let session_header = match j |> member "session_header" with
        | `String s when String.trim s <> "" -> Some (String.trim s)
        | _ -> None in
      Ok { name; api; api_base; api_key; models; model; headers; session_header }
  with exn -> Error (Printexc.to_string exn)

let profiles_of_yojson (j : Yojson.Safe.t) : profile list =
  match j with
  | `List items -> List.filter_map (fun item ->
      match of_yojson item with Ok p -> Some p | Error _ -> None) items
  | _ -> []

(* ── Routing LLM service ──────────────────────────────────────────────── *)

let default_base = function
  | Openai -> "https://api.openai.com/v1"
  | Anthropic -> "https://api.anthropic.com"
  | Ollama -> "http://localhost:11434/v1"

(* Failures are reported through the request's error channel instead of
   exiting: one broken profile must not take the whole session down. *)
let error_service msg : Types.llm_service =
  let err : Types.error_category = Types.External_failure msg in
  { complete_fn = (fun _ _ _ -> Error err);
    stream_fn = (fun _ _ _ _ _ -> Error err);
    close_fn = (fun () -> ());
    complete_structured_fn = Some (fun _ _ _ _ -> Error err);
    list_models_fn = Some (fun () -> Error err);
    supports_native_tools_fn = None;
    context_window_fn = None;
    cache_control_fn = None }

let no_profiles_error : Types.error_category =
  Types.External_failure "no provider profiles configured"

let make_llm_service ~(active : string ref) ~(profiles : profile list ref)
    (net : [< `Generic | `Unix > `Generic ] Eio.Net.ty Eio.Resource.t) :
    Types.llm_service =
  let net = (net :> [ `Generic ] Eio.Net.ty Eio.Net.t) in
  let clients : (string, Types.llm_service) Hashtbl.t = Hashtbl.create 8 in
  (* One id per runtime: the gateway routes a conversation by it, and keeping
     it stable lets multi-step turns share a session. *)
  let session_id =
    Printf.sprintf "par-%d-%d" (Unix.getpid ())
      (int_of_float (Unix.gettimeofday () *. 1000.))
  in
  let client_for (p : profile) : Types.llm_service =
    let base = match p.api_base with Some b -> b | None -> default_base p.api in
    (* A hand-edited config can carry CR/LF in a header; never send those. *)
    let profile_headers = Par_code_text.safe_header_pairs p.headers in
    let header_sig =
      String.concat "," (List.map (fun (k, v) -> k ^ "=" ^ v) profile_headers)
      ^ "|" ^ Option.value p.session_header ~default:""
    in
    let key =
      string_of_api p.api ^ "|" ^ p.name ^ "|" ^ base ^ "|"
      ^ effective_api_key p ^ "|" ^ header_sig
    in
    match Hashtbl.find_opt clients key with
    | Some svc -> svc
    | None ->
      let api_key = effective_api_key p in
      (* #71: PAR's Openai provider rejects an empty api_key, but local
         OpenAI-compatible servers legitimately need no auth. Route keyless
         OpenAI/Ollama profiles through the Custom provider with no
         Authorization header instead of returning an error service. *)
      let keyless_openai = api_key = "" && p.api <> Anthropic in
      let custom =
        profile_headers <> [] || Option.is_some p.session_header || keyless_openai
      in
      let svc =
        if custom then begin
          let request_format =
            match p.api with
            | Anthropic -> `Anthropic_compatible
            | Openai | Ollama -> `Openai_compatible
          in
          (* [Custom] has no api_key field; auth is a static header. Explicit
             user headers win (case-insensitively). *)
          let has_header name =
            List.exists
              (fun (k, _) ->
                 String.lowercase_ascii k = String.lowercase_ascii name)
              profile_headers
          in
          let auth =
            if api_key = "" then []
            else match p.api with
              | Anthropic when not (has_header "x-api-key") ->
                [ ("x-api-key", api_key) ]
              | Anthropic -> []
              | _ when not (has_header "authorization") ->
                [ ("Authorization", "Bearer " ^ api_key) ]
              | _ -> []
          in
          let cfg =
            Types.Custom { base_url = base; headers = auth @ profile_headers;
                           request_format }
          in
          match p.api with
          | Anthropic ->
            (match Anthropic_provider.create cfg with
             | Error e -> error_service (Types.string_of_error_category e)
             | Ok t ->
               Anthropic_provider.set_network t net;
               Anthropic_provider.to_llm_service t)
          | Openai | Ollama ->
            (match Openai_provider.create cfg with
             | Error e -> error_service (Types.string_of_error_category e)
             | Ok t ->
               Openai_provider.set_network t net;
               Openai_provider.to_llm_service t)
        end else
          match p.api with
          | Openai | Ollama ->
            let cfg = Types.Openai {
                api_key; base_url = Some base; organization = None;
                embedding_model = None; prompt_cache_key = None } in
            (match Openai_provider.create cfg with
             | Error e -> error_service (Types.string_of_error_category e)
             | Ok t ->
               Openai_provider.set_network t net;
               Openai_provider.to_llm_service t)
          | Anthropic ->
            let cfg = Types.Anthropic { api_key; base_url = Some base } in
            (match Anthropic_provider.create cfg with
             | Error e -> error_service (Types.string_of_error_category e)
             | Ok t ->
               Anthropic_provider.set_network t net;
               Anthropic_provider.to_llm_service t)
      in
      Hashtbl.replace clients key svc;
      svc
  in
  let resolve (mc : Types.model_config) : profile option =
    let ps = !profiles in
    if ps = [] then None
    else
      match find_profile ps (match mc.provider with
        | `Custom name -> name
        | `Openai -> "openai"
        | `Anthropic -> "anthropic"
        | `Ollama -> "ollama") with
      | Some p -> Some p
      | None -> Some (List.hd ps)
  in
  let with_session (p : profile) f =
    match p.session_header with
    | None -> f ()
    | Some name -> Http_headers.with_headers [ (name, session_id) ] f
  in
  let dispatch mc f fallback =
    match resolve mc with
    | None -> fallback ()
    | Some p -> with_session p (fun () -> f p (client_for p))
  in
  let complete mc tools conv =
    dispatch mc (fun _ svc -> svc.Types.complete_fn mc tools conv)
      (fun () -> Error no_profiles_error)
  in
  let stream mc tools conv cfg cb =
    dispatch mc (fun _ svc -> svc.Types.stream_fn mc tools conv cfg cb)
      (fun () -> Error no_profiles_error)
  in
  let complete_structured mc tools conv schema =
    dispatch mc
      (fun _ svc -> match svc.Types.complete_structured_fn with
        | Some f -> f mc tools conv schema
        | None -> svc.Types.complete_fn mc tools conv)
      (fun () -> Error no_profiles_error)
  in
  let static_models () =
    let ps = !profiles in
    List.concat_map
      (fun p -> List.map (label ~profiles:ps p) p.models)
      ps
  in
  let list_models () =
    let ps = !profiles in
    if ps = [] then
      Error no_profiles_error
    else begin
      let active_p =
        match find_profile ps !active with
        | Some p -> p
        | None -> List.hd ps
      in
      let svc = client_for active_p in
      match svc.Types.list_models_fn with
      | Some f ->
        (match with_session active_p f with
         | Ok (_ :: _ as l) -> Ok (List.map (label ~profiles:ps active_p) l)
         | _ -> Ok (static_models ()))
      | None -> Ok (static_models ())
    end
  in
  { Types.complete_fn = complete;
    stream_fn = stream;
    close_fn = (fun () ->
      Hashtbl.iter (fun _ (svc : Types.llm_service) -> svc.Types.close_fn ()) clients;
      Hashtbl.reset clients);
    complete_structured_fn = Some complete_structured;
    list_models_fn = Some list_models;
    supports_native_tools_fn = None;
    context_window_fn = None;
    cache_control_fn = None }

(* A one-profile service for catalog discovery. Keeping the profile list at
   one entry makes [list_models] return bare model ids instead of
   [profile/model] labels. *)
let list_models_for_profile ~(net : [< `Generic | `Unix > `Generic ]
                                       Eio.Net.ty Eio.Resource.t)
    (p : profile) : (string list, string) result =
  let active = ref p.name in
  let profiles = ref [ p ] in
  let svc = make_llm_service ~active ~profiles net in
  Fun.protect
    ~finally:(fun () -> svc.Types.close_fn ())
    (fun () ->
       match svc.Types.list_models_fn with
       | None -> Error "provider does not support model listing"
       | Some f ->
         (match f () with
          | Ok models ->
            (* A provider client may fall back to its static list on a
               network error; that is still useful, but an empty result is
               not a success signal for the catalog. *)
            Ok (List.filter (fun m -> String.trim m <> "") models)
          | Error e -> Error (Types.string_of_error_category e)))
