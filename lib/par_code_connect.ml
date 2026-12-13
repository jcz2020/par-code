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
     | Some preset -> `Preset preset
     | None -> `Cancel)
  | `Name name ->
    if name = "" then `Cancel
    else
      (match Par_code_providers.find_preset name with
       | Some preset -> `Preset preset
       | None -> `Custom (String.trim name))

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
    let model = prompt ~default:default_model ui "Model" in
    let models =
      match existing with
      | Some p when p.models <> [] -> p.models
      | _ -> preset.models
    in
    let profile : Par_code_providers.profile =
      { name = preset.id;
        api = preset.api;
        api_base = base_opt;
        api_key = key;
        models;
        model;
        headers = (match existing with Some p -> p.headers | None -> []);
        session_header =
          Par_code_providers.infer_session_header ~id:preset.id base_opt }
    in
    let cfg = Par_code_config.upsert_profile cfg profile in
    Par_code_config.save cfg;
    report ui cfg;
    Ok ()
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
    let model = prompt ~default:(match existing with Some p -> p.model | None -> "") ui "Model" in
    let models_str =
      let d =
        match existing with
        | Some p -> String.concat "," p.models
        | None -> ""
      in
      prompt ~default:d ui "Models (comma-separated, blank = list from endpoint)"
    in
    let models =
      String.split_on_char ',' models_str
      |> List.map String.trim
      |> List.filter (fun s -> s <> "")
    in
    let profile : Par_code_providers.profile =
      { name; api; api_base = base_opt; api_key = key; models; model;
        headers = (match existing with Some p -> p.headers | None -> []);
        session_header =
          Par_code_providers.infer_session_header ~id:name base_opt }
    in
    let cfg = Par_code_config.upsert_profile cfg profile in
    Par_code_config.save cfg;
    report ui cfg;
    Ok ()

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
