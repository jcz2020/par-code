(* par_code_connect.ml — "connect a provider" flows shared by the CLI
 * (`par connect`) and mirrored by the TUI `/connect` command.
 *
 * Peer shape (opencode `auth login` / `/connect`): a provider picker, a secret
 * key prompt, and defaults you accept with Enter. Advanced fields stay in
 * `par config advanced`; this module only writes the profile. *)

let t = Par_code_i18n.t

let prompt ?default ui label =
  let text =
    match default with
    | Some d when String.trim d <> "" -> Printf.sprintf "%s [%s]: " label d
    | _ -> Printf.sprintf "%s: " label
  in
  match Par_code_ui.read_line ui ~prompt:(Par_code_ui.text text) with
  | None -> ""
  | Some s -> if String.trim s = "" then Option.value default ~default:"" else String.trim s

let prompt_action ?default ui label =
  let text =
    match default with
    | Some d when String.trim d <> "" -> Printf.sprintf "%s [%s]: " label d
    | _ -> Printf.sprintf "%s: " label
  in
  match Par_code_ui.read_line ui ~prompt:(Par_code_ui.text text) with
  | None -> "cancel"
  | Some s ->
    let s = String.trim s in
    if s = "" then Option.value default ~default:"cancel" else s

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
         "%s needs a model; choose one with /connect or /model"
         p.name)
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

let fetch_models_result_with_net ?(timeout = 8.0) ~net ~clock
    (p : Par_code_providers.profile) : (string list, string) result =
  match validate_base p with
  | Error e -> Error e
  | Ok () ->
    (try
       match
         Eio.Time.with_timeout_exn clock timeout (fun () ->
             Par_code_providers.list_models_for_profile ~net p)
       with
       | Ok models -> Ok (dedupe_models models)
       | Error e -> Error e
     with
     | Eio.Time.Timeout -> Error "provider model listing timed out"
     | exn -> Error (Printexc.to_string exn))

let fetch_models_with_net ~net ~clock (p : Par_code_providers.profile) : string list =
  match fetch_models_result_with_net ~net ~clock p with
  | Ok models -> models
  | Error _ -> []

let fetch_models_result (p : Par_code_providers.profile) :
    (string list, string) result =
  try
    Eio_main.run @@ fun env ->
    fetch_models_result_with_net ~net:(Eio.Stdenv.net env)
      ~clock:(Eio.Stdenv.clock env) p
  with exn -> Error (Printexc.to_string exn)

let verify_connection_with_net ~net ~clock
    (p : Par_code_providers.profile) : (unit, string) result =
  match validate_profile p with
  | Error e -> Error e
  | Ok () ->
    let p = { p with model = String.trim p.model } in
    let active = ref p.name in
    let profiles = ref [ p ] in
    let service =
      Par_code_providers.make_llm_service ~active ~profiles net
    in
    Fun.protect
      ~finally:(fun () -> service.close_fn ())
      (fun () ->
         let message role text : Par.Types.message =
           { role;
             content_blocks =
               [ Par.Types.Text_block { text; cache_control = None } ];
             tool_calls = None;
             tool_call_id = None;
             name = None }
         in
         let conv : Par.Types.conversation =
           { messages =
               [ message Par.Types.System "Reply with OK.";
                 message Par.Types.User "OK?" ];
             metadata = [] }
         in
         let mc =
           Par_code_providers.model_config ~temperature:0.0
             ~max_tokens:(Some 4) ~top_p:None p p.model
         in
         try
           match
             Eio.Time.with_timeout_exn clock 10.0 (fun () ->
                 service.complete_fn mc [] conv)
           with
           | Ok _ -> Ok ()
           | Error e -> Error (Par.Types.string_of_error_category e)
         with
         | Eio.Time.Timeout -> Error "connection check timed out"
         | exn -> Error (Printexc.to_string exn))

let verify_connection (p : Par_code_providers.profile) : (unit, string) result =
  try
    Eio_main.run @@ fun env ->
    verify_connection_with_net ~net:(Eio.Stdenv.net env)
      ~clock:(Eio.Stdenv.clock env) p
  with exn -> Error (Printexc.to_string exn)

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
  let fetched = dedupe_models fetched in
  let rest = dedupe_models (fallback @ (if current = "" then [] else [ current ])) in
  if fetched = [] then
    dedupe_models ((if current = "" then [] else [ current ]) @ rest)
  else
    fetched @ List.filter (fun m -> not (List.mem m fetched)) rest

let pick_default_model ~(existing : Par_code_providers.profile option)
    ~(fetched : string list) ~(seed : string list) : string =
  match existing with
  | Some p when String.trim p.Par_code_providers.model <> "" ->
    String.trim p.Par_code_providers.model
  | _ ->
    (match fetched with
     | m :: _ -> m
     | [] ->
       (match seed with
        | m :: _ -> m
        | [] -> ""))

let choose_model ?(fetched = true) ui ~(default : string)
    (models : string list) : string =
  let default =
    let d = String.trim default in
    if d <> "" then d
    else match models with m :: _ -> m | [] -> ""
  in
  if models = [] then
    prompt ~default ui (t "connect.model_manual")
  else begin
    Par_code_ui.render_line ui
      (Par_code_ui.text
         (if fetched then t "connect.models_from_provider"
          else t "connect.models_fallback"));
    List.iteri
      (fun i m ->
         Par_code_ui.render_line ui
           (Par_code_ui.textf "  %2d) %s" (i + 1) m))
      models;
    let answer = prompt ~default ui (t "connect.model_prompt") in
    match int_of_string_opt answer with
    | Some n when n >= 1 && n <= List.length models -> List.nth models (n - 1)
    | _ -> if answer = "" then default else answer
  end

type local_endpoint = {
  label : string;
  base_url : string;
  models : string list;
}

let local_endpoints () =
  Par_code_embedding.candidates ()
  |> List.filter (fun (c : Par_code_embedding.candidate) ->
         Par_code_embedding.is_loopback_url c.base_url)

let local_profile_name (c : Par_code_embedding.candidate) =
  let label = String.lowercase_ascii c.label in
  if String.starts_with ~prefix:"ollama" label then "ollama-local"
  else if String.starts_with ~prefix:"lm studio" label then "lm-studio"
  else if String.starts_with ~prefix:"llama.cpp" label then "llama-cpp"
  else if String.starts_with ~prefix:"vllm" label then "vllm"
  else "local"

let local_profile (c : Par_code_embedding.candidate) ~(models : string list)
    ~(model : string) : Par_code_providers.profile =
  let api =
    match c.kind with
    | Par_code_embedding.Ollama -> Par_code_providers.Ollama
    | Lm_studio | Openai_compatible -> Par_code_providers.Openai
  in
  { name = local_profile_name c;
    api;
    api_base = Some c.base_url;
    api_key = "";
    models;
    model;
    headers = [];
    session_header = None }

let probe_local_models_with_net ?(timeout = 0.75)
    ~(net : [< `Generic | `Unix > `Generic ] Eio.Net.ty Eio.Resource.t)
    ~clock () : local_endpoint list =
  List.filter_map
    (fun (c : Par_code_embedding.candidate) ->
       let probe = local_profile c ~models:[] ~model:"" in
       match fetch_models_result_with_net ~timeout ~net ~clock probe with
       | Ok models when models <> [] ->
         Some
           { label = c.label; base_url = c.base_url;
             models = dedupe_models models }
       | Ok _ | Error _ -> None)
    (local_endpoints ())

let probe_local_models ?(timeout = 0.75) () : local_endpoint list =
  try
    Eio_main.run @@ fun env ->
    probe_local_models_with_net ~timeout
      ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env) ()
  with _ -> []

let has_env_key getenv (p : Par_code_providers.preset) =
  match p.key_env with
  | Some name ->
    (match getenv name with
     | Some v when String.trim v <> "" -> true
     | _ -> false)
  | None -> false

let take n xs =
  let rec go k acc = function
    | _ when k <= 0 -> List.rev acc
    | [] -> List.rev acc
    | x :: rest -> go (k - 1) (x :: acc) rest
  in
  go n [] xs

let cloud_choices ?(getenv = Sys.getenv_opt) ()
    : Par_code_providers.preset list * Par_code_providers.preset list =
  let cloud =
    List.filter
      (fun (p : Par_code_providers.preset) -> p.id <> "ollama")
      Par_code_providers.presets
  in
  let with_env, without_env = List.partition (has_env_key getenv) cloud in
  let recommended = take 3 without_env in
  let primary =
    dedupe_models
      (List.map (fun (p : Par_code_providers.preset) -> p.id) with_env
       @ List.map (fun (p : Par_code_providers.preset) -> p.id) recommended)
    |> List.filter_map Par_code_providers.find_preset
  in
  let primary_ids =
    List.map (fun (p : Par_code_providers.preset) -> p.id) primary
  in
  let advanced =
    List.filter
      (fun (p : Par_code_providers.preset) -> not (List.mem p.id primary_ids))
      cloud
  in
  (primary, advanced)

let report ui (cfg : Par_code_config.config) =
  let active = Par_code_config.active_profile cfg in
  Par_code_ui.render_success ui
    (Par_code_i18n.ts "connect.connected" [ active.name; active.model ]);
  Par_code_ui.render_notice ui
    (Par_code_i18n.ts "connect.active_hint" [ active.name ]);
  let _, base, allowed = Par_code_config.active_memory_status cfg in
  if allowed then
    Par_code_ui.render_notice ui
      (Par_code_i18n.ts "memory.consent.enabled" [ active.name; base ])
  else
    Par_code_ui.render_warning ui
      (Par_code_i18n.ts "memory.consent.off_hint" [ active.name; base ])

let upsert_profile_with_consent (cfg : Par_code_config.config)
    (p : Par_code_providers.profile) : Par_code_config.config =
  let existing =
    Par_code_providers.find_profile (Par_code_config.profiles cfg) p.name
  in
  let inherited =
    match existing with
    | Some old
      when Par_code_config.effective_base old
           = Par_code_config.effective_base p ->
      Par_code_config.memory_consent_for cfg old
    | _ -> None
  in
  let cfg = Par_code_config.upsert_profile cfg p in
  match inherited with
  | Some consent ->
    Par_code_config.set_memory_consent cfg p consent.consent_allow
  | None -> Par_code_config.set_memory_consent cfg p true

(* Interactive add/update. Returns Error for bad input/IO, never raises for a
   user cancel. *)
let run ?(ui=Par_code_ui.create_backend ()) () : (unit, string) result =
  let loaded = Par_code_config.load () in
  let load_error =
    match loaded, Par_code_config.last_error () with
    | None, Some e when Sys.file_exists (Par_code_config.config_path ()) -> Some e
    | _ -> None
  in
  match load_error with
  | Some e -> Error e
  | None ->
  let cfg = match loaded with Some c -> c | None -> Par_code_config.default in
  Par_code_i18n.set_config_language cfg.Par_code_config.language;
  let active = Par_code_config.active_profile cfg in
  Par_code_ui.render_line ui
    (Par_code_ui.text
       (Par_code_i18n.ts "connect.current" [ active.name; active.model ]));
  let save_validated (p : Par_code_providers.profile) : (unit, string) result =
    let cfg = upsert_profile_with_consent cfg p in
    Par_code_config.save cfg;
    report ui cfg;
    Ok ()
  in
  let rec verify_or_save p
      : [ `Saved | `Modify | `Cancel of string option ] =
    match validate_profile p with
    | Error e ->
      Par_code_ui.render_error ui e;
      let action =
        String.lowercase_ascii
          (prompt_action ~default:"m" ui
             (t "connect.fix_form"))
      in
      if action = "c" || action = "cancel" then `Cancel (Some e)
      else `Modify
    | Ok () ->
      Par_code_ui.render_notice ui (Par_code_i18n.t "connect.verifying");
      (match verify_connection p with
       | Ok () -> ignore (save_validated p); `Saved
       | Error e ->
         Par_code_ui.render_error ui
           (Par_code_i18n.ts "connect.verify_failed" [ e ]);
         let action =
           String.lowercase_ascii
             (prompt_action ~default:"r" ui
                (Par_code_i18n.t "connect.verify_retry"))
         in
         match action with
         | "r" | "" -> verify_or_save p
         | "m" | "modify" -> `Modify
         | "u" | "unverified" ->
           ignore (save_validated p); `Saved
         | _ -> `Cancel None)
  in
  let probe_models (p : Par_code_providers.profile) =
    match fetch_models_result p with
    | Ok models -> models
    | Error e ->
      Par_code_ui.render_warning ui
        (Par_code_i18n.ts "connect.provider_list_failed" [ e ]);
      []
  in
  let rec connect_preset ?draft
      (preset : Par_code_providers.preset) () =
    let existing =
      match draft with
      | Some p -> Some p
      | None ->
        Par_code_providers.find_profile
          (Par_code_config.stored_profiles cfg) preset.id
    in
    let default_base =
      match existing with
      | Some p -> (match p.api_base with Some b -> b | None -> preset.api_base)
      | None -> preset.api_base
    in
    let key_hint =
      match existing with
      | Some p when p.api_key <> "" -> t "connect.api_key_keep"
      | _ ->
        (match preset.key_env with
         | Some env ->
           Par_code_i18n.ts "connect.api_key_env" [ env ]
         | None -> t "connect.api_key_none")
    in
    let entered_key = prompt_secret ui key_hint in
    let key =
      if entered_key <> "" then entered_key
      else match existing with Some p -> p.api_key | None -> ""
    in
    let base = prompt ~default:default_base ui (t "connect.api_base") in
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
    let fetched = probe_models probe in
    let default_model =
      pick_default_model ~existing ~fetched ~seed:seed_models
    in
    let models =
      merge_model_choices ~fetched ~fallback:seed_models ~current:default_model
    in
    let model =
      choose_model ~fetched:(fetched <> []) ui ~default:default_model models
    in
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
    match verify_or_save profile with
    | `Saved -> Ok ()
    | `Cancel None ->
      Par_code_ui.render_notice ui (Par_code_i18n.t "connect.cancelled");
      Ok ()
    | `Cancel (Some e) -> Error e
    | `Modify -> connect_preset ~draft:profile preset ()
  and connect_custom ?draft
      name () =
    let existing =
      match draft with
      | Some p -> Some p
      | None ->
        Par_code_providers.find_profile
          (Par_code_config.stored_profiles cfg) name
    in
    let default_base =
      match existing with
      | Some p -> (match p.api_base with Some b -> b | None -> "")
      | None -> ""
    in
    let base = prompt ~default:default_base ui (t "connect.api_base_url") in
    let base_opt = if base = "" then None else Some base in
    let protocol =
      let d =
        match existing with
        | Some p -> Par_code_providers.string_of_api p.api
        | None -> "openai"
      in
      prompt ~default:d ui (t "connect.protocol")
    in
    let api = Par_code_providers.api_of_string protocol in
    let key_hint =
      match existing with
      | Some p when p.api_key <> "" -> t "connect.api_key_keep"
      | _ -> t "connect.api_key_none"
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
    let fetched = probe_models probe in
    let default_model =
      pick_default_model ~existing ~fetched ~seed:seed_models
    in
    let models =
      merge_model_choices ~fetched ~fallback:seed_models ~current:default_model
    in
    let model =
      choose_model ~fetched:(fetched <> []) ui ~default:default_model models
    in
    let profile : Par_code_providers.profile =
      { name; api; api_base = base_opt; api_key = key; models; model;
        headers = (match existing with Some p -> p.headers | None -> []);
        session_header =
          Par_code_providers.infer_session_header ~id:name base_opt }
    in
    if fetched <> [] then
      Par_code_model_cache.update ~name:profile.name ~base:profile.api_base
        fetched;
    match verify_or_save profile with
    | `Saved -> Ok ()
    | `Cancel None ->
      Par_code_ui.render_notice ui (Par_code_i18n.t "connect.cancelled");
      Ok ()
    | `Cancel (Some e) -> Error e
    | `Modify -> connect_custom ~draft:profile name ()
  in
  let print_presets ?(show_env = false) presets =
    List.iteri
      (fun i (p : Par_code_providers.preset) ->
         let env_mark =
           if show_env && has_env_key Sys.getenv_opt p then " [env key]" else ""
         in
         Par_code_ui.render_line ui
           (Par_code_ui.textf "  %2d) %-28s %-9s %s%s" (i + 1) p.label
              (Par_code_providers.string_of_api p.api) p.api_base env_mark))
      presets
  in
  let endpoint_of_draft (p : Par_code_providers.profile) =
    match p.api_base with
    | None -> None
    | Some base ->
      let base = String.trim base in
      if base = "" then None
      else
        let models =
          if p.models <> [] then p.models
          else if String.trim p.model <> "" then [ p.model ]
          else []
        in
        let label =
          match
            List.find_opt
              (fun (c : Par_code_embedding.candidate) ->
                 String.lowercase_ascii (Par_code_embedding.normalize_openai_base c.base_url)
                 = String.lowercase_ascii (Par_code_embedding.normalize_openai_base base))
              (local_endpoints ())
          with
          | Some c -> c.label
          | None -> p.name
        in
        Some { label; base_url = base; models }
  in
  let rec local_flow ?draft () =
    let discovered =
      match draft with
      | Some p ->
        (match endpoint_of_draft p with Some e -> [ e ] | None -> [])
      | None ->
        Par_code_ui.render_notice ui (t "connect.local.scanning");
        probe_local_models ()
    in
    match discovered with
    | [] ->
      Par_code_ui.render_warning ui (Par_code_i18n.t "connect.local.none");
      let action =
        String.lowercase_ascii
          (prompt_action ~default:"r" ui
             (Par_code_i18n.t "connect.local.retry"))
      in
      (match action with
       | "r" | "" -> local_flow ()
       | "b" | "back" -> `Back
       | _ -> `Done (Ok ()))
    | found ->
      let chosen =
        match found with
        | [ one ] -> one
        | _ ->
          Par_code_ui.render_notice ui (t "connect.local.found");
          List.iteri
            (fun i (e : local_endpoint) ->
               Par_code_ui.render_line ui
                 (Par_code_ui.textf "  %2d) %-14s %s" (i + 1) e.label
                    e.base_url))
            found;
          let answer = prompt ~default:"1" ui (t "connect.provider_prompt") in
          match int_of_string_opt answer with
          | Some n when n >= 1 && n <= List.length found ->
            List.nth found (n - 1)
          | _ -> List.hd found
      in
      let candidate =
        local_endpoints ()
        |> List.find_opt (fun (c : Par_code_embedding.candidate) ->
               c.base_url = chosen.base_url && c.label = chosen.label)
      in
      let candidate =
        Option.value candidate
          ~default:
            { Par_code_embedding.base_url = chosen.base_url;
              label = chosen.label; kind = Par_code_embedding.Openai_compatible;
              api_key = None; headers = [] }
      in
      let default_model =
        match draft with
        | Some p when String.trim p.model <> "" -> p.model
        | _ -> (match chosen.models with m :: _ -> m | [] -> "")
      in
      let model =
        choose_model ~fetched:true ui ~default:default_model chosen.models
      in
      let profile = local_profile candidate ~models:chosen.models ~model in
      (match verify_or_save profile with
       | `Saved -> `Done (Ok ())
       | `Cancel None ->
         Par_code_ui.render_notice ui (Par_code_i18n.t "connect.cancelled");
         `Done (Ok ())
       | `Cancel (Some e) -> `Done (Error e)
       | `Modify -> local_flow ~draft:profile ())
  and cloud_menu () =
    let primary, advanced = cloud_choices () in
    Par_code_ui.render_line ui
      (Par_code_ui.text (t "connect.cloud.heading"));
    print_presets ~show_env:true primary;
    Par_code_ui.render_line ui
      (Par_code_ui.text
         (Par_code_i18n.ts "connect.cloud.more"
            [ string_of_int (List.length primary + 1);
              string_of_int (List.length advanced) ]));
    Par_code_ui.render_line ui
      (Par_code_ui.text (t "connect.back_cancel"));
    let answer = prompt_action ~default:"1" ui (t "connect.cloud.prompt") in
    let lower = String.lowercase_ascii (String.trim answer) in
    if lower = "" || lower = "1" then
      match primary with p :: _ -> `Run (connect_preset p) | [] -> cloud_menu ()
    else if lower = "m" || lower = "more" then `Menu advanced_menu
    else if lower = "b" || lower = "back" then `Back
    else if lower = "x" || lower = "c" || lower = "cancel" then
      `Done (Ok ())
    else
      match int_of_string_opt lower with
      | Some n when n >= 1 && n <= List.length primary ->
        `Run (connect_preset (List.nth primary (n - 1)))
      | Some n when n = List.length primary + 1 -> `Menu advanced_menu
      | _ ->
        (match Par_code_providers.find_preset lower with
         | Some p when p.id <> "ollama" -> `Run (connect_preset p)
         | _ ->
           Par_code_ui.render_warning ui
             (t "connect.cloud.invalid");
           `Menu cloud_menu)
  and advanced_menu () =
    let _, advanced = cloud_choices () in
    Par_code_ui.render_line ui
      (Par_code_ui.text (t "connect.advanced.heading"));
    print_presets advanced;
    let custom_index = List.length advanced + 1 in
    Par_code_ui.render_line ui
      (Par_code_ui.text
         (Par_code_i18n.ts "connect.custom.choice"
            [ string_of_int custom_index ]));
    Par_code_ui.render_line ui
      (Par_code_ui.text (t "connect.back_cancel"));
    let answer = prompt_action ui (t "connect.provider_prompt") in
    let lower = String.lowercase_ascii (String.trim answer) in
    if lower = "b" || lower = "back" then `Menu cloud_menu
    else if lower = "x" || lower = "c" || lower = "cancel" || lower = "" then
      `Done (Ok ())
    else if lower = "custom" then `Run (connect_custom "custom")
    else
      match int_of_string_opt lower with
      | Some n when n >= 1 && n <= List.length advanced ->
        `Run (connect_preset (List.nth advanced (n - 1)))
      | Some n when n = custom_index -> `Run (connect_custom "custom")
      | _ ->
        (match Par_code_providers.find_preset lower with
         | Some p when p.id = "custom" -> `Run (connect_custom "custom")
         | Some p -> `Run (connect_preset p)
         | None ->
           if String.trim lower = "" then `Done (Ok ())
           else `Run (connect_custom lower))
  in
  let rec dispatch = function
    | `Done result -> result
    | `Run f -> f ()
    | `Back -> top ()
    | `Menu f -> dispatch (f ())
  and top () =
    Par_code_ui.render_notice ui (Par_code_i18n.t "connect.choose");
    Par_code_ui.render_line ui
      (Par_code_ui.textf "  1) %s" (Par_code_i18n.t "connect.choice.local"));
    Par_code_ui.render_line ui
      (Par_code_ui.textf "  2) %s" (Par_code_i18n.t "connect.choice.cloud"));
    Par_code_ui.render_line ui
      (Par_code_ui.textf "  3) %s" (Par_code_i18n.t "connect.choice.more"));
    Par_code_ui.render_line ui
      (Par_code_ui.textf "  x) %s" (Par_code_i18n.t "connect.choice.cancel"));
    let answer =
      String.lowercase_ascii
        (String.trim (prompt_action ~default:"1" ui (t "connect.choose_prompt")))
    in
    match answer with
    | "" | "1" | "l" | "local" -> dispatch (local_flow ())
    | "2" | "c" | "cloud" -> dispatch (cloud_menu ())
    | "3" | "m" | "more" -> dispatch (advanced_menu ())
    | "0" | "x" | "q" | "quit" | "cancel" ->
      Par_code_ui.render_notice ui (Par_code_i18n.t "connect.cancelled");
      Ok ()
    | name ->
      (match int_of_string_opt name with
       | Some n when n >= 4 && n <= List.length Par_code_providers.presets ->
         let p = List.nth Par_code_providers.presets (n - 1) in
         if p.id = "custom" then connect_custom "custom" ()
         else connect_preset p ()
       | _ ->
         (match Par_code_providers.find_preset name with
          | Some p when p.id = "custom" -> connect_custom "custom" ()
          | Some p -> connect_preset p ()
          | None -> connect_custom name ()))
  in
  top ()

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
