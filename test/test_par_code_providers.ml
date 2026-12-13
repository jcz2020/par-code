(* test_par_code_providers.ml — profiles, presets, model refs, JSON. *)

open Par_code_providers

let profile ?(name = "p") ?(api = Openai) ?api_base ?(api_key = "")
    ?(models = []) ?(model = "") () =
  { name; api; api_base; api_key; models; model; headers = []; session_header = None }

let test_find_preset () =
  Alcotest.(check bool) "opencode preset"
    true (Option.is_some (find_preset "OpenCode"));
  Alcotest.(check bool) "unknown preset" false
    (Option.is_some (find_preset "not-a-provider"));
  Alcotest.(check bool) "at least 15 presets" true
    (List.length presets >= 15)

let test_profile_of_preset () =
  match find_preset "opencode" with
  | None -> Alcotest.fail "opencode preset missing"
  | Some preset ->
    let p = profile_of_preset preset in
    Alcotest.(check string) "name" "opencode" p.name;
    Alcotest.(check (option string)) "base"
      (Some "https://opencode.ai/zen/v1") p.api_base;
    Alcotest.(check string) "model is first preset model"
      (List.hd preset.models) p.model

let test_go_preset_session_header () =
  match find_preset "opencode-go" with
  | None -> Alcotest.fail "opencode-go preset missing"
  | Some preset ->
    let p = profile_of_preset preset in
    Alcotest.(check (option string)) "session header"
      (Some "x-opencode-session") p.session_header;
    Alcotest.(check (list (pair string string))) "no static headers" [] p.headers

let test_legacy_profile_names () =
  let p = legacy_profile ~provider:"anthropic" ~api_key:"k" ~api_base:None
      ~model:"claude" ~models:[] in
  Alcotest.(check string) "name" "anthropic" p.name;
  Alcotest.(check bool) "api" true (p.api = Anthropic);
  let c = legacy_profile ~provider:"+gateway" ~api_key:"" ~api_base:(Some "https://g")
      ~model:"m" ~models:[ "m" ] in
  Alcotest.(check string) "custom name strips +" "gateway" c.name;
  Alcotest.(check (option string)) "custom base" (Some "https://g") c.api_base

let with_env name value f =
  let old = Sys.getenv_opt name in
  Unix.putenv name value;
  Fun.protect f ~finally:(fun () ->
      match old with Some v -> Unix.putenv name v | None ->
        (* No unsetenv in OCaml's Unix; an empty value reads as absent. *)
        Unix.putenv name "")

let test_effective_api_key () =
  let p = profile ~name:"groq" ~api_key:"explicit" () in
  Alcotest.(check string) "stored key wins" "explicit" (effective_api_key p);
  with_env "GROQ_API_KEY" "from-env" (fun () ->
      let p = profile ~name:"groq" () in
      Alcotest.(check string) "preset env fallback" "from-env" (effective_api_key p));
  let p = profile ~name:"unknown-provider" () in
  Alcotest.(check string) "unknown profile has no env" "" (effective_api_key p);
  let ollama = profile ~name:"ollama" ~api:Ollama () in
  Alcotest.(check string) "ollama gets a placeholder key"
    "ollama" (effective_api_key ollama)

let test_label () =
  let a = profile ~name:"a" () and b = profile ~name:"b" () in
  Alcotest.(check string) "single profile bare"
    "m1" (label ~profiles:[ a ] a "m1");
  Alcotest.(check string) "multi profile prefixed"
    "b/m1" (label ~profiles:[ a; b ] b "m1")

let test_parse_model_ref () =
  let a = profile ~name:"opencode" () in
  let profiles = [ a ] in
  Alcotest.(check (pair (option string) string)) "known prefix splits"
    (Some "opencode", "deepseek-v4.1-flash")
    (parse_model_ref ~profiles "opencode/deepseek-v4.1-flash");
  Alcotest.(check (pair (option string) string)) "unknown prefix kept"
    (None, "anthropic/claude-sonnet-5-5")
    (parse_model_ref ~profiles "anthropic/claude-sonnet-5-5");
  Alcotest.(check (pair (option string) string)) "no slash"
    (None, "gpt-4o") (parse_model_ref ~profiles "gpt-4o");
  Alcotest.(check (pair (option string) string)) "empty rest is not a split"
    (None, "opencode/") (parse_model_ref ~profiles "opencode/")

let test_model_config () =
  let p = profile ~name:"opencode" ~api_base:"https://opencode.ai/zen/v1" () in
  let mc = model_config ~temperature:0.3 ~max_tokens:(Some 4096)
      ~top_p:None p "deepseek-v4.1-flash" in
  Alcotest.(check bool) "provider tag is the profile name"
    true (mc.Par.Types.provider = `Custom "opencode");
  Alcotest.(check string) "model" "deepseek-v4.1-flash" mc.Par.Types.model_name;
  Alcotest.(check (option string)) "base"
    (Some "https://opencode.ai/zen/v1") mc.Par.Types.api_base

let test_json_roundtrip () =
  let p = { (profile ~name:"opencode" ~api:Anthropic
               ~api_base:"https://opencode.ai/zen/v1" ~api_key:"k"
               ~models:[ "a"; "b" ] ~model:"a" ()) with
            headers = [ ("x-tenant", "t1") ];
            session_header = Some "x-opencode-session" } in
  match of_yojson (to_yojson p) with
  | Error e -> Alcotest.fail e
  | Ok q ->
    Alcotest.(check string) "name" p.name q.name;
    Alcotest.(check bool) "api" true (q.api = Anthropic);
    Alcotest.(check (option string)) "base" p.api_base q.api_base;
    Alcotest.(check string) "key" "k" q.api_key;
    Alcotest.(check (list string)) "models" [ "a"; "b" ] q.models;
    Alcotest.(check (list (pair string string))) "headers"
      [ ("x-tenant", "t1") ] q.headers;
    Alcotest.(check (option string)) "session header"
      (Some "x-opencode-session") q.session_header;
    Alcotest.(check string) "model" "a" q.model

let test_json_rejects_unnamed () =
  match of_yojson (`Assoc [ ("api", `String "openai") ]) with
  | Ok _ -> Alcotest.fail "a profile without a name must be rejected"
  | Error _ -> ()

let test_profiles_of_yojson_skips_bad () =
  let ok = to_yojson (profile ~name:"good" ()) in
  let parsed = profiles_of_yojson (`List [ `Assoc []; ok; `String "x" ]) in
  Alcotest.(check int) "only the valid profile" 1 (List.length parsed);
  Alcotest.(check string) "valid name" "good" (List.hd parsed).name

let () =
  Alcotest.run "par_code_providers"
    [
      "preset", [
        Alcotest.test_case "find" `Quick test_find_preset;
        Alcotest.test_case "profile_of_preset" `Quick test_profile_of_preset;
        Alcotest.test_case "go_session_header" `Quick test_go_preset_session_header;
      ];
      "profile", [
        Alcotest.test_case "legacy_names" `Quick test_legacy_profile_names;
        Alcotest.test_case "effective_api_key" `Quick test_effective_api_key;
        Alcotest.test_case "label" `Quick test_label;
        Alcotest.test_case "parse_model_ref" `Quick test_parse_model_ref;
        Alcotest.test_case "model_config" `Quick test_model_config;
      ];
      "json", [
        Alcotest.test_case "roundtrip" `Quick test_json_roundtrip;
        Alcotest.test_case "rejects_unnamed" `Quick test_json_rejects_unnamed;
        Alcotest.test_case "skips_bad" `Quick test_profiles_of_yojson_skips_bad;
      ];
    ]
