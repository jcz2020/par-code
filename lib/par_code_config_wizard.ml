(* par_code_config_wizard.ml — Interactive configuration wizard.
 *
 * Extracted from par_code_config.ml to respect the 800-line static-language
 * file limit. Contains prompt_line and run_wizard only.
 *
 * v0.20.0: the wizard manages named provider profiles. Adding a second
 * profile is a loop, so one run can set up opencode + anthropic + a local
 * ollama endpoint without hand-editing config.json. *)

let prompt_line ui label default =
  let prompt_str = match default with
    | Some d -> Printf.sprintf "%s [%s]: " label d
    | None -> Printf.sprintf "%s: " label
  in
  match Par_code_ui.read_line ui ~prompt:(Par_code_ui.text prompt_str) with
  | Some line when String.trim line <> "" -> String.trim line
  | Some _ -> Option.value default ~default:""
  | None -> Option.value default ~default:""

let ask_yes ui label ~default =
  let suffix = if default then " [Y/n]: " else " [y/N]: " in
  match Par_code_ui.read_line ui ~prompt:(Par_code_ui.text (label ^ suffix)) with
  | Some line ->
    (match String.lowercase_ascii (String.trim line) with
     | "y" | "yes" -> true
     | "n" | "no" -> false
     | _ -> default)
  | None -> default

(* Pure keep/parse helpers for the wizard prompts. Blank always keeps the
   current value; quotas accept [none] to clear; embedding dimension accepts
   [auto] or [none] to return to auto-inference. *)
let keep_input ~current input =
  let s = String.trim input in
  if s = "" then current else Some s

let parse_optional_quota ~current input =
  let s = String.trim input in
  if s = "" then Ok current
  else if String.lowercase_ascii s = "none" then Ok None
  else
    match int_of_string_opt s with
    | Some n when n > 0 -> Ok (Some n)
    | Some _ -> Error "must be > 0"
    | None -> Error "expected an integer or none"

let parse_embedding_dimension_input ~current input =
  let s = String.trim input in
  if s = "" then Ok current
  else if
    String.lowercase_ascii s = "auto" || String.lowercase_ascii s = "none"
  then Ok None
  else
    match int_of_string_opt s with
    | Some n when n > 0 -> Ok (Some n)
    | Some _ -> Error "must be > 0 or auto"
    | None -> Error "expected an integer or auto"

let parse_embedding_headers_input input =
  let s = String.trim input in
  if s = "" then Ok None
  else if String.lowercase_ascii s = "none" then Ok (Some [])
  else
    match
      (try Ok (Yojson.Safe.from_string s)
       with Yojson.Json_error msg -> Error msg)
    with
    | Ok (`Assoc fields) ->
      let rec parse acc = function
        | [] -> Ok (List.rev acc)
        | (name, `String value) :: rest when String.trim name <> "" ->
          parse ((String.trim name, value) :: acc) rest
        | _ ->
          Error "expected a JSON object mapping header names to string values"
      in
      (match parse [] fields with
       | Ok headers ->
         (match Par_code_config.validate_header_pairs headers with
          | Ok () -> Ok (Some headers)
          | Error msg -> Error msg)
       | Error msg -> Error msg)
    | Ok _ ->
      Error "expected a JSON object mapping header names to string values"
    | Error msg -> Error ("invalid JSON (" ^ msg ^ ")")

let show_profiles ui (cfg : Par_code_config.config) =
  let profiles = Par_code_config.profiles cfg in
  let active = (Par_code_config.active_profile cfg).name in
  Par_code_ui.render_line ui (Par_code_ui.textf "Provider profiles (%d):" (List.length profiles));
  List.iter
    (fun (p : Par_code_providers.profile) ->
       let mark = if String.lowercase_ascii p.name = String.lowercase_ascii active
         then "*" else " " in
       Par_code_ui.render_line ui
         (Par_code_ui.textf "  %s %-18s %-9s base=%s models=%s"
            mark p.name (Par_code_providers.string_of_api p.api)
            (match p.api_base with Some b -> Par_code_config.mask_url b | None -> "<default>")
            (if p.models = [] then "<listed>" else String.concat "," p.models)))
    profiles

(* Ask for one profile and return it together with the name to activate. *)
let edit_profile ui (cfg : Par_code_config.config) (profiles : Par_code_providers.profile list) =
  let active = Par_code_config.active_profile cfg in
  let name =
    prompt_line ui
      "Provider (openai/anthropic/ollama/opencode/opencode-anthropic/openrouter/deepseek/moonshot/zai/bigmodel/groq/mistral/xai/minimax/gemini/custom, or a new name)"
      (Some active.name)
  in
  let preset = Par_code_providers.find_preset name in
  let existing = Par_code_providers.find_profile profiles name in
  let canonical =
    match preset with Some p -> p.id | None -> String.trim name in
  let default_base =
    match existing with
    | Some p -> p.api_base
    | None -> (match preset with Some p when p.api_base <> "" -> Some p.api_base | _ -> None)
  in
  let key_default =
    if existing <> None then "<keep>" else ""
  in
  let key_prompt =
    if existing <> None then
      Printf.sprintf "API Key (blank = keep current%s)"
        (match preset with
         | Some p ->
           (match p.key_env with
            | Some env -> Printf.sprintf "; env %s is read when the key is empty" env
            | None -> "")
         | None -> "")
    else
      "API Key (blank = read the provider's environment variable, if any)"
  in
  let api_key =
    match existing with
    | Some p when key_default = "<keep>" ->
      let entered = prompt_line ui key_prompt None in
      if entered = "" then p.api_key else entered
    | _ -> prompt_line ui key_prompt None
  in
  let api_base =
    let prev = match default_base with Some b -> b | None -> "" in
    let entered = prompt_line ui "API Base URL (blank = keep default)" (Some prev) in
    if entered = "" then default_base else Some entered
  in
  let model_default =
    match existing with
    | Some p when p.model <> "" -> p.model
    | _ -> (match preset with
        | Some p -> (match p.models with m :: _ -> m | [] -> "")
        | None -> "")
  in
  let model = prompt_line ui "Model name" (Some model_default) in
  let models_default =
    match existing with
    | Some p when p.models <> [] -> String.concat "," p.models
    | _ -> (match preset with
        | Some p -> String.concat "," p.models
        | None -> "")
  in
  let models_str =
    prompt_line ui "Model list for /model (comma-separated, blank = list from endpoint)"
      (Some models_default)
  in
  let models =
    String.split_on_char ',' models_str
    |> List.map String.trim
    |> List.filter (fun s -> s <> "")
  in
  let api =
    match preset with
    | Some p -> p.api
    | None ->
      let current =
        match existing with Some p -> p.api | None -> Par_code_providers.Openai
      in
      let s =
        prompt_line ui
          "Wire protocol for this custom endpoint (openai/anthropic/ollama)"
          (Some (Par_code_providers.string_of_api current))
      in
      Par_code_providers.api_of_string s
  in
  let headers = match existing with Some p -> p.headers | None -> [] in
  let session_header =
    match existing with
    | Some p ->
      (match p.session_header with
       | Some h -> Some h
       | None -> Par_code_providers.infer_session_header ~id:canonical api_base)
    | None -> Par_code_providers.infer_session_header ~id:canonical api_base
  in
  let profile : Par_code_providers.profile =
    { name = canonical; api; api_base; api_key; models; model;
      headers; session_header }
  in
  (match preset with
   | Some p ->
     (match p.Par_code_providers.note with
      | Some note -> Par_code_ui.render_warning ui ("  note: " ^ note)
      | None -> ())
   | None -> ());
  let profiles =
    if Option.is_some (Par_code_providers.find_profile profiles canonical) then
      List.map
        (fun (p : Par_code_providers.profile) ->
           if String.lowercase_ascii p.name = String.lowercase_ascii canonical then profile else p)
        profiles
    else profiles @ [ profile ]
  in
  (profiles, canonical)

let run_wizard ?(ui=Par_code_ui.create_backend ()) ?(advanced_only=false) () =
  let open Par_code_ui in
  let existing = Par_code_config.load () in
  let base = match existing with Some c -> c | None -> Par_code_config.default in
  if advanced_only then begin
    render_line ui
      (text "Advanced settings (provider connection stays unchanged; `par connect` edits it).");
    render_line ui
      (text "Press Enter to keep a value.")
  end
  else
  (match existing with
   | Some cfg ->
     render_line ui (textf "Current config (%s):" (Par_code_config.config_path ()));
     show_profiles ui cfg;
     render_line ui (text "\nEnter new values or press Enter to keep current.")
   | None ->
     render_line ui (text "Welcome to par! First-time setup.");
     render_line ui (text "Pick a provider by name; presets fill endpoint and models."));
  render_line ui empty;

  let profiles = ref (Par_code_config.profiles base) in
  let active = ref (Par_code_config.active_profile base).name in
  let rec edit_loop () =
    let ps, name = edit_profile ui base !profiles in
    profiles := ps;
    active := name;
    show_profiles ui { base with Par_code_config.providers = !profiles;
                                provider = !active };
    if ask_yes ui "Add another provider profile?" ~default:false then edit_loop ()
  in
  if not advanced_only then edit_loop ();

  (* v0.20.0: profiles can be removed; active falls back to the first one and
     at least one profile is always kept. *)
  let rec remove_loop () =
    if ask_yes ui "Remove a provider profile?" ~default:false then begin
      let name = prompt_line ui "Profile name to remove" None in
      match Par_code_providers.find_profile !profiles name with
      | None ->
        render_warning ui (Printf.sprintf "  unknown profile: %s" name);
        remove_loop ()
      | Some _ when List.length !profiles <= 1 ->
        render_warning ui "  keeping the only provider profile";
        remove_loop ()
      | Some p ->
        if ask_yes ui (Printf.sprintf "Remove profile %s?" p.name) ~default:false
        then begin
          profiles :=
            List.filter
              (fun (q : Par_code_providers.profile) ->
                 String.lowercase_ascii q.name
                 <> String.lowercase_ascii p.name)
              !profiles;
          if String.lowercase_ascii !active = String.lowercase_ascii p.name then
            active := (List.hd !profiles).name;
          show_profiles ui { base with Par_code_config.providers = !profiles;
                                      provider = !active }
        end;
        remove_loop ()
    end
  in
  if not advanced_only then remove_loop ();

  let active_profile =
    match Par_code_providers.find_profile !profiles !active with
    | Some p -> p
    | None -> (match !profiles with p :: _ -> p | [] -> Par_code_config.active_profile base)
  in
  let temp_default =
    (* Keep the stored precision: %.1f turned 0.42 into 0.4 on Enter. *)
    Printf.sprintf "%.15g" base.temperature
  in
  let temp_str = prompt_line ui "Temperature" (Some temp_default) in
  let temperature = match float_of_string_opt temp_str with Some f -> f | None -> base.temperature in

  let max_iter_str =
    prompt_line ui "Max ReAct iterations" (Some (string_of_int base.max_iterations))
  in
  let max_iterations = match int_of_string_opt max_iter_str with Some n when n > 0 -> n | _ -> base.max_iterations in

  let planner_max_iter_str =
    prompt_line ui "Planner max iterations" (Some (string_of_int base.planner_max_iterations))
  in
  let planner_max_iterations =
    match int_of_string_opt planner_max_iter_str with Some n when n > 0 -> n | _ -> base.planner_max_iterations
  in

  render_line ui (text "\n--- Advanced options ---");
  let prompt_quota label current =
    let default_s =
      match current with Some n -> string_of_int n | None -> "none"
    in
    let s =
      prompt_line ui
        (Printf.sprintf "%s (blank = keep, none = clear)" label)
        (Some default_s)
    in
    match parse_optional_quota ~current s with
    | Ok v -> v
    | Error msg ->
      render_warning ui
        (Printf.sprintf "Invalid %s: %s; keeping current" label msg);
      current
  in

  let max_tokens =
    let s = prompt_line ui "max_tokens (blank = keep)" None in
    match s with
    | "" -> base.max_tokens
    | s -> (try Some (int_of_string s) with _ ->
        render_warning ui "Invalid int, keeping current"; base.max_tokens)
  in
  let max_tokens_per_turn, max_total_tokens =
    if advanced_only then begin
      (* Bind one at a time: a tuple would evaluate its components right to
         left and ask for the total quota before the per-turn one. *)
      let per_turn = prompt_quota "max_tokens_per_turn" base.max_tokens_per_turn in
      let total = prompt_quota "max_total_tokens" base.max_total_tokens in
      (per_turn, total)
    end else (base.max_tokens_per_turn, base.max_total_tokens)
  in

  let top_p =
    let s = prompt_line ui "top_p (blank = keep)" None in
    match s with
    | "" -> base.top_p
    | s -> (try Some (float_of_string s) with _ ->
        render_warning ui "Invalid float, keeping current"; base.top_p)
  in

  let auto_extract = ask_yes ui "Enable periodic memory extraction at checkpoints?" ~default:base.auto_extract in
  let checkpoint_enabled = ask_yes ui "Enable session checkpointing?" ~default:base.checkpoint_enabled in
  let goal_auto_chain = ask_yes ui "Enable autonomous goal chaining?" ~default:base.goal_auto_chain in

  let checkpoint_interval =
    let s = prompt_line ui "checkpoint_interval (turns)" (Some (string_of_int base.checkpoint_interval)) in
    (try max 1 (int_of_string s) with _ -> base.checkpoint_interval)
  in

  let context_budget_tokens =
    let s = prompt_line ui "context_budget_tokens" (Some (string_of_int base.context_budget_tokens)) in
    (try max 1000 (int_of_string s) with _ -> base.context_budget_tokens)
  in

  let default_mode =
    let dm_default = Some (Par_code_mode.label base.default_mode) in
    let s = prompt_line ui "Default REPL mode on startup (build/plan)" dm_default in
    match String.lowercase_ascii (String.trim s) with
    | "plan" -> Par_code_mode.Plan
    | "build" -> Par_code_mode.Build
    | _ -> base.default_mode
  in

  let bash_approval =
    let s = prompt_line ui "Bash approval (ask/auto_project/always)" (Some base.bash_approval) in
    let v = String.lowercase_ascii (String.trim s) in
    let v = (match v with "ask" | "auto_project" | "always" -> v | _ -> base.bash_approval) in
    if v = "always" then
      render_line ui (text "  \xe2\x9a\xa0 always: ALL bash commands run without confirmation");
    v
  in

  render_line ui (text "\nEmbedding API (for semantic memory search).");
  render_line ui (text "  Uses the active chat profile by default. Configure separately if it");
  render_line ui (text "  does not support /embeddings or uses a different dimension.");
  let sep_embed =
    ask_yes ui "Configure a separate embedding API?" ~default:(base.embedding_base_url <> None)
  in
  let embedding_base_url, embedding_model, embedding_dimension,
      embedding_api_key, embedding_headers =
    if sep_embed then begin
      let emb_base =
        let current = base.embedding_base_url in
        let hint =
          match current with
          | Some b -> b
          | None -> "https://api.openai.com/v1"
        in
        let prompt_str =
          Printf.sprintf "Embedding API Base URL [%s]: " hint
        in
        match read_line ui ~prompt:(text prompt_str) with
        | Some line -> keep_input ~current line
        | None -> current
      in
      let emb_model =
        let current = base.embedding_model in
        let hint =
          match current with
          | Some m -> m
          | None -> "text-embedding-3-small"
        in
        match read_line ui
                ~prompt:(text (Printf.sprintf "Embedding model name [%s]: " hint)) with
        | Some line -> keep_input ~current line
        | None -> current
      in
      let emb_dim =
        let current = base.embedding_dimension in
        let current_s =
          match current with Some n -> string_of_int n | None -> "auto"
        in
        match read_line ui
                ~prompt:(text (Printf.sprintf "Embedding dimension [%s]: " current_s)) with
        | Some line ->
          (match parse_embedding_dimension_input ~current line with
           | Ok v -> v
           | Error msg ->
             render_warning ui
               (Printf.sprintf
                  "Invalid embedding dimension: %s; keeping current" msg);
             current)
        | None -> current
      in
      let emb_key =
        if not advanced_only then base.embedding_api_key
        else
          match
            Par_code_ui.read_secret ui
              ~prompt:(text "Embedding API key (hidden, blank = keep current): ")
          with
          | Some line when String.trim line <> "" -> String.trim line
          | Some _ | None -> base.embedding_api_key
      in
      let emb_headers =
        if not advanced_only then base.embedding_headers
        else
          let current = base.embedding_headers in
          match
            read_line ui
              ~prompt:(text
                "Embedding headers JSON object (blank = keep, none = clear): ")
          with
          | None -> current
          | Some line ->
            (match parse_embedding_headers_input line with
             | Ok None -> current
             | Ok (Some headers) -> headers
             | Error msg ->
               render_warning ui
                 (Printf.sprintf
                    "Invalid embedding_headers: %s; keeping current" msg);
               current)
      in
      (emb_base, emb_model, emb_dim, emb_key, emb_headers)
    end else
      (base.embedding_base_url, base.embedding_model,
       base.embedding_dimension, base.embedding_api_key,
       base.embedding_headers)
  in

  let cfg =
    { base with
      Par_code_config.providers = !profiles;
      provider = active_profile.name;
      api_key = active_profile.api_key;
      api_base = active_profile.api_base;
      model = (if active_profile.model <> "" then active_profile.model else base.model);
      models = active_profile.models;
      temperature; max_iterations; planner_max_iterations;
      max_tokens; top_p;
      max_tokens_per_turn; max_total_tokens;
      auto_extract; checkpoint_enabled; checkpoint_interval;
      context_budget_tokens; goal_auto_chain;
      embedding_base_url; embedding_model; embedding_dimension;
      embedding_api_key; embedding_headers;
      default_mode; bash_approval;
    }
  in
  Par_code_config.save cfg;
  render_notice ui (Printf.sprintf "\nSaved config to %s" (Par_code_config.config_path ()))
