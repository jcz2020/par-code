(* par_code_connect.ml — "connect a provider" flows shared by the CLI
 * (`par connect`) and mirrored by the TUI `/connect` command.
 *
 * Peer shape (opencode `auth login` / `/connect`): a provider picker, a secret
 * key prompt, and defaults you accept with Enter. Advanced fields stay in
 * `par config advanced`; this module only writes the profile. *)

let prompt ?default ui label =
  let text =
    match default with
    | Some d when String.trim d <> "" -> Printf.sprintf "%s [%s]: " label d
    | _ -> Printf.sprintf "%s: " label
  in
  match Par_code_ui.read_line ui ~prompt:(Par_code_ui.text text) with
  | None -> ""
  | Some s -> if String.trim s = "" then Option.value default ~default:"" else String.trim s

let prompt_secret ui label =
  match Par_code_ui.read_secret ui ~prompt:(Par_code_ui.text (label ^ ": ")) with
  | None -> ""
  | Some s -> String.trim s

let provider_choices () : (int * Par_code_providers.preset) list =
  List.mapi (fun i p -> (i + 1, p)) Par_code_providers.presets

type choice = [ `Index of int | `Name of string ]

let parse_choice ~(count : int) (s : string) : choice =
  let s = String.trim s in
  match int_of_string_opt s with
  | Some n when n >= 1 && n <= count -> `Index n
  | _ -> `Name s

let print_choices ui =
  let open Par_code_ui in
  render_line ui (text "Available providers:") ;
  List.iter
    (fun (n, (p : Par_code_providers.preset)) ->
       let note =
         match p.note with
         | Some note -> "  (" ^ note ^ ")"
         | None -> ""
       in
       render_line ui
         (textf "  %2d) %-28s %-9s %s%s" n p.label
            (Par_code_providers.string_of_api p.api) p.api_base note))
    (provider_choices ());
  render_line ui (text "  (a number or a provider id; blank cancels)")

let resolve_choice (s : string) :
    [ `Preset of Par_code_providers.preset | `Custom of string | `Cancel ] =
  let choices = provider_choices () in
  match parse_choice ~count:(List.length choices) s with
  | `Index n ->
    (match List.assoc_opt n choices with
     | Some preset when preset.Par_code_providers.id = "custom" ->
       `Custom preset.id
     | Some preset -> `Preset preset
     | None -> `Cancel)
  | `Name name ->
    if name = "" then `Cancel
    else
      (match Par_code_providers.find_preset name with
       | Some preset when preset.Par_code_providers.id = "custom" -> `Custom preset.id
       | Some preset -> `Preset preset
       | None -> `Custom (String.trim name))

let needs_explicit_base (name : string) : bool =
  match Par_code_providers.find_preset name with
  | Some p -> p.Par_code_providers.id = "custom"
  | None -> true

let validate_base (p : Par_code_providers.profile) : (unit, string) result =
  let missing_base =
    match p.Par_code_providers.api_base with
    | None -> true
    | Some b -> String.trim b = ""
  in
  if missing_base && needs_explicit_base p.name then
    Error
      (Printf.sprintf
         "%s needs an API base; custom endpoints must set it explicitly"
         p.name)
  else Ok ()

(* One place for the CLI and TUI rules: a profile must name a model, and a
   custom/unknown endpoint must name its API base instead of silently falling
   back to OpenAI's default. *)
let validate_key (p : Par_code_providers.profile) : (unit, string) result =
  match Par_code_providers.find_preset p.Par_code_providers.name with
  | Some preset ->
    (match preset.Par_code_providers.key_env with
     | Some env ->
       let base_is_custom =
         match p.Par_code_providers.api_base with
         | Some b ->
           let b = String.trim b in
           b <> "" && b <> String.trim preset.Par_code_providers.api_base
         | None -> false
       in
       if (not base_is_custom)
          && String.trim (Par_code_providers.effective_api_key p) = ""
       then
         Error
           (Printf.sprintf
              "%s needs an API key; enter one or set %s (use the custom preset for a keyless local endpoint)"
              p.Par_code_providers.name env)
       else Ok ()
     | None -> Ok ())
  | None -> Ok ()

let validate_profile (p : Par_code_providers.profile) : (unit, string) result =
  if String.trim p.Par_code_providers.model = "" then
    Error
      (Printf.sprintf
         "%s needs a model; choose one with `/model %s/<model>`"
         p.name p.name)
  else
    match validate_base p with
    | Error e -> Error e
    | Ok () -> validate_key p

let dedupe_models (models : string list) : string list =
  let rec go seen = function
    | [] -> List.rev seen
    | x :: rest ->
      let x = String.trim x in
      if x = "" || List.mem x seen then go seen rest else go (x :: seen) rest
  in
  go [] models

let fetch_models_with_net ~net ~clock
    (p : Par_code_providers.profile) : string list =
  match validate_base p with
  | Error _ -> []
  | Ok () ->
    (try
       match
         Eio.Time.with_timeout_exn clock 8.0 (fun () ->
             Par_code_providers.list_models_for_profile ~net p)
       with
       | Ok models -> dedupe_models models
       | Error _ -> []
     with _ -> [])

(* A connected provider's catalog is fetched before choosing the default.
   Presets and the profile's previous list are only fallbacks. *)
let fetch_models (p : Par_code_providers.profile) : string list =
  try
    Eio_main.run @@ fun env ->
    fetch_models_with_net ~net:(Eio.Stdenv.net env)
      ~clock:(Eio.Stdenv.clock env) p
  with _ -> []

(* Startup refresh runs in a detached child. Every configured provider is
   attempted independently; one bad endpoint cannot stop the others. *)
let refresh_all () =
  match Par_code_config.load () with
  | None -> ()
  | Some cfg ->
    (try
       Eio_main.run @@ fun env ->
       let net = Eio.Stdenv.net env in
       let clock = Eio.Stdenv.clock env in
       List.iter
         (fun (p : Par_code_providers.profile) ->
            let models = fetch_models_with_net ~net ~clock p in
            if models <> [] then
              Par_code_model_cache.update ~name:p.name ~base:p.api_base models)
         (Par_code_config.profiles cfg)
     with _ -> ())

let merge_model_choices ~(fetched : string list) ~(fallback : string list)
    ~(current : string) : string list =
  let current = String.trim current in
  let seed = if current = "" then [] else [ current ] in
  dedupe_models (seed @ fetched @ fallback)

let choose_model ui ~(default : string) (models : string list) : string =
  let default =
    let d = String.trim default in
    if d <> "" then d
    else match models with m :: _ -> m | [] -> ""
  in
  if models = [] then
    prompt ~default ui "Model (API list unavailable; enter a model)"
  else begin
    Par_code_ui.render_line ui (Par_code_ui.text "Models from the provider:");
    List.iteri
      (fun i m ->
         Par_code_ui.render_line ui
           (Par_code_ui.textf "  %2d) %s" (i + 1) m))
      models;
    let answer = prompt ~default ui "Model (number or name)" in
    match int_of_string_opt answer with
    | Some n when n >= 1 && n <= List.length models -> List.nth models (n - 1)
    | _ -> if answer = "" then default else answer
  end

let report ui (cfg : Par_code_config.config) =
  let active = Par_code_config.active_profile cfg in
  Par_code_ui.render_success ui
    (Printf.sprintf "connected %s / %s" active.name active.model) ;
  Par_code_ui.render_notice ui
    (Printf.sprintf "active provider is %s; in the TUI use /model to pick another model"
       active.name)

(* Interactive add/update. Returns Error for bad input/IO, never raises for a
   user cancel. *)
let run ?(ui=Par_code_ui.create_backend ()) () : (unit, string) result =
  let cfg = match Par_code_config.load () with Some c -> c | None -> Par_code_config.default in
  let active = Par_code_config.active_profile cfg in
  Par_code_ui.render_line ui
    (Par_code_ui.textf "Current: %s / %s" active.name active.model);
  print_choices ui;
  let save (p : Par_code_providers.profile) : (unit, string) result =
    match validate_profile p with
    | Error e ->
      Par_code_ui.render_error ui e;
      Error e
    | Ok () ->
      let cfg = Par_code_config.upsert_profile cfg p in
      Par_code_config.save cfg;
      report ui cfg;
      Ok ()
  in
  let answer = prompt ui "Provider" in
  match resolve_choice answer with
  | `Cancel ->
    Par_code_ui.render_notice ui "connect cancelled";
    Ok ()
  | `Preset preset ->
    let existing =
      Par_code_providers.find_profile (Par_code_config.profiles cfg) preset.id
    in
    let default_base =
      match existing with
      | Some p -> (match p.api_base with Some b -> b | None -> preset.api_base)
      | None -> preset.api_base
    in
    let default_model =
      match existing with
      | Some p when p.model <> "" -> p.model
      | _ -> (match preset.models with m :: _ -> m | [] -> "")
    in
    let key_hint =
      match existing with
      | Some p when p.api_key <> "" -> "API Key (blank = keep current)"
      | _ ->
        (match preset.key_env with
         | Some env -> Printf.sprintf "API Key (blank = read %s)" env
         | None -> "API Key (blank = none)")
    in
    let entered_key = prompt_secret ui key_hint in
    let key =
      if entered_key <> "" then entered_key
      else match existing with Some p -> p.api_key | None -> ""
    in
    let base = prompt ~default:default_base ui "API Base" in
    let base_opt = if base = "" then None else Some base in
    let seed_models =
      match existing with
      | Some p when p.models <> [] -> p.models
      | _ -> preset.models
    in
    let headers = match existing with Some p -> p.headers | None -> [] in
    let session_header =
      Par_code_providers.infer_session_header ~id:preset.id base_opt
    in
    let probe : Par_code_providers.profile =
      { name = preset.id;
        api = preset.api;
        api_base = base_opt;
        api_key = key;
        models = seed_models;
        model = "";
        headers;
        session_header }
    in
    let fetched = fetch_models probe in
    let default_model =
      if String.trim default_model <> "" then default_model
      else match seed_models with m :: _ -> m | [] -> ""
    in
    let models =
      merge_model_choices ~fetched ~fallback:seed_models ~current:default_model
    in
    let model = choose_model ui ~default:default_model models in
    let profile : Par_code_providers.profile =
      { name = preset.id;
        api = preset.api;
        api_base = base_opt;
        api_key = key;
        models;
        model;
        headers;
        session_header }
    in
    if fetched <> [] then
      Par_code_model_cache.update ~name:profile.name ~base:profile.api_base
        fetched;
    save profile
  | `Custom name ->
    let existing =
      Par_code_providers.find_profile (Par_code_config.profiles cfg) name
    in
    let default_base =
      match existing with
      | Some p -> (match p.api_base with Some b -> b | None -> "")
      | None -> ""
    in
    let base = prompt ~default:default_base ui "API Base URL" in
    let base_opt = if base = "" then None else Some base in
    let protocol =
      let d =
        match existing with
        | Some p -> Par_code_providers.string_of_api p.api
        | None -> "openai"
      in
      prompt ~default:d ui "Wire protocol (openai/anthropic/ollama)"
    in
    let api = Par_code_providers.api_of_string protocol in
    let key_hint =
      match existing with
      | Some p when p.api_key <> "" -> "API Key (blank = keep current)"
      | _ -> "API Key (blank = none)"
    in
    let entered = prompt_secret ui key_hint in
    let key =
      if entered <> "" then entered
      else match existing with Some p -> p.api_key | None -> ""
    in
    let seed_models =
      match existing with Some p -> p.models | None -> []
    in
    let probe : Par_code_providers.profile =
      { name;
        api;
        api_base = base_opt;
        api_key = key;
        models = seed_models;
        model = "";
        headers = (match existing with Some p -> p.headers | None -> []);
        session_header =
          Par_code_providers.infer_session_header ~id:name base_opt }
    in
    let fetched = fetch_models probe in
    let default_model =
      match existing with
      | Some p when p.model <> "" -> p.model
      | _ -> (match seed_models with m :: _ -> m | [] -> "")
    in
    let models =
      merge_model_choices ~fetched ~fallback:seed_models ~current:default_model
    in
    let model = choose_model ui ~default:default_model models in
    let profile : Par_code_providers.profile =
      { name; api; api_base = base_opt; api_key = key; models; model;
        headers = (match existing with Some p -> p.headers | None -> []);
        session_header =
          Par_code_providers.infer_session_header ~id:name base_opt }
    in
    if fetched <> [] then
      Par_code_model_cache.update ~name:profile.name ~base:profile.api_base
        fetched;
    save profile

let list ?(ui=Par_code_ui.create_backend ()) () =
  match Par_code_config.load () with
  | None ->
    Par_code_ui.render_notice ui "No config yet. Run `par connect` to add a provider."
  | Some cfg -> Par_code_config.show_summary ~ui cfg

let use ?(ui=Par_code_ui.create_backend ()) (name : string) : (unit, string) result =
  match Par_code_config.load () with
  | None -> Error "no config; run `par connect` first"
  | Some cfg ->
    (match Par_code_config.use_profile cfg name with
     | Error e -> Error e
     | Ok cfg ->
       Par_code_config.save cfg;
       let active = Par_code_config.active_profile cfg in
       Par_code_ui.render_success ui
         (Printf.sprintf "active provider: %s / %s" active.name active.model);
       Ok ())

let remove ?(ui=Par_code_ui.create_backend ()) (name : string) : (unit, string) result =
  match Par_code_config.load () with
  | None -> Error "no config; run `par connect` first"
  | Some cfg ->
    (match Par_code_config.remove_profile cfg name with
     | Error e -> Error e
     | Ok cfg ->
       Par_code_config.save cfg;
       Par_code_ui.render_success ui (Printf.sprintf "removed provider %s" name);
       Ok ())
