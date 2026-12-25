(* test_par_code_config.ml — Tests for config mask_api_key, show, and JSON round-trip. *)

open Par_code_config

(* ── mask_api_key ─────────────────────────────────────────────────────── *)

let test_mask_short () =
  Alcotest.(check string) "short key masked" "****" (mask_api_key "abc")

let test_mask_empty () =
  Alcotest.(check string) "empty key" "****" (mask_api_key "")

let test_mask_exactly_four () =
  Alcotest.(check string) "exactly 4 chars" "****" (mask_api_key "abcd")

let test_mask_long () =
  Alcotest.(check string) "long key masked" "****" (mask_api_key "sk-abcdef123456")

let test_mask_five () =
  Alcotest.(check string) "5 chars" "****" (mask_api_key "abcde")

let test_mask_typical () =
  Alcotest.(check string) "typical API key" "****" (mask_api_key "sk-test12345678")

let test_mask_url () =
  Alcotest.(check string) "userinfo hidden"
    "https://****@example.com/v1"
    (mask_url "https://user:pass@example.com/v1");
  Alcotest.(check string) "no userinfo unchanged"
    "https://example.com/v1"
    (mask_url "https://example.com/v1");
  Alcotest.(check string) "@ in a path is not userinfo"
    "https://example.com/@team"
    (mask_url "https://example.com/@team")

(* ── JSON round-trip ──────────────────────────────────────────────────── *)

let string_contains s sub =
  let len_s = String.length s in
  let len_sub = String.length sub in
  let rec search i =
    if i + len_sub > len_s then false
    else if String.sub s i len_sub = sub then true
    else search (i + 1)
  in
  len_sub = 0 || search 0

let test_json_roundtrip () =
  let cfg = { default with
    api_key = "sk-test12345678";
    model = "gpt-4o";
    temperature = 0.5;
    max_tokens = Some 4096;
    top_p = Some 0.9;
    auto_extract = false;
    checkpoint_enabled = false;
    checkpoint_interval = 5;
    context_budget_tokens = 50000;
    context_window_tokens = 64000;
    planner_max_iterations = 30;
    goal_auto_chain = false;
    verbosity = "minimal";
    mouse_drag = "scroll";
  } in
  let json = to_json cfg in
  match of_json json with
  | Error msg -> Alcotest.fail (Printf.sprintf "of_json failed: %s" msg)
  | Ok loaded ->
    Alcotest.(check string) "provider roundtrip" "openai" loaded.provider;
    Alcotest.(check string) "api_key roundtrip" "sk-test12345678" loaded.api_key;
    Alcotest.(check string) "model roundtrip" "gpt-4o" loaded.model;
    Alcotest.(check (float 0.01)) "temperature roundtrip" 0.5 loaded.temperature;
    Alcotest.(check (option int)) "max_tokens roundtrip" (Some 4096) loaded.max_tokens;
    (match loaded.top_p with
     | Some f -> Alcotest.(check (float 0.01)) "top_p roundtrip" 0.9 f
     | None -> Alcotest.fail "top_p should be Some 0.9");
    Alcotest.(check bool) "auto_extract roundtrip" false loaded.auto_extract;
    Alcotest.(check bool) "checkpoint_enabled roundtrip" false loaded.checkpoint_enabled;
    Alcotest.(check int) "checkpoint_interval roundtrip" 5 loaded.checkpoint_interval;
    Alcotest.(check int) "context_budget_tokens roundtrip" 50000 loaded.context_budget_tokens;
    Alcotest.(check int) "context_window_tokens roundtrip" 64000 loaded.context_window_tokens;
    Alcotest.(check int) "planner_max_iterations roundtrip" 30 loaded.planner_max_iterations;
    Alcotest.(check bool) "goal_auto_chain roundtrip" false loaded.goal_auto_chain;
    Alcotest.(check string) "verbosity roundtrip" "minimal" loaded.verbosity;
    Alcotest.(check string) "mouse_drag roundtrip" "scroll" loaded.mouse_drag

let test_json_optional_fields_missing () =
  let json_str = {|{"provider":"anthropic","api_key":"sk-xyz","model":"claude-3","persistence":"sqlite","temperature":0.8,"system_prompt":"hello","max_iterations":30,"parallel_tool_execution":true,"event_retention_days":7.0,"auto_extract":true,"embedding_dimension":1536,"checkpoint_enabled":true,"checkpoint_interval":10,"context_budget_tokens":100000}|} in
  let json = Yojson.Safe.from_string json_str in
  match of_json json with
  | Error msg -> Alcotest.fail (Printf.sprintf "of_json failed: %s" msg)
  | Ok loaded ->
    Alcotest.(check (option int)) "max_tokens missing → None" None loaded.max_tokens;
    (match loaded.top_p with
     | None -> ()
     | Some _ -> Alcotest.fail "top_p should be None");
    Alcotest.(check (option string)) "api_base missing → None" None loaded.api_base;
    Alcotest.(check (option string)) "db_uri missing → None" None loaded.db_uri;
    Alcotest.(check string) "verbosity missing → normal" "normal" loaded.verbosity;
    Alcotest.(check string) "mouse_drag missing → select" "select" loaded.mouse_drag

let test_json_defaults_fallback () =
  let json_str = {|{"provider":"openai","api_key":"","model":"gpt-4o","persistence":"sqlite","temperature":0.7,"system_prompt":"","max_iterations":0,"parallel_tool_execution":true,"event_retention_days":7.0,"auto_extract":true,"embedding_dimension":1536,"checkpoint_enabled":true,"checkpoint_interval":10,"context_budget_tokens":100000}|} in
  let json = Yojson.Safe.from_string json_str in
  match of_json json with
  | Error msg -> Alcotest.fail (Printf.sprintf "of_json failed: %s" msg)
  | Ok loaded ->
    (* empty system_prompt should fall back to default *)
    Alcotest.(check bool) "empty system_prompt → default" true
      (loaded.system_prompt = default_system_prompt);
    (* max_iterations=0 should use the raw value (of_json doesn't validate > 0) *)
    Alcotest.(check int) "max_iterations=0 preserved" 0 loaded.max_iterations

(* ── show output ──────────────────────────────────────────────────────── *)

let capture_stdout f =
  let tmp = Filename.temp_file "par_test_show" ".txt" in
  let fd_out = Unix.openfile tmp [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC] 0o644 in
  let old_stdout = Unix.dup Unix.stdout in
  Unix.dup2 fd_out Unix.stdout;
  Unix.close fd_out;
  (try f () with _ -> ());
  flush stdout;
  Unix.dup2 old_stdout Unix.stdout;
  Unix.close old_stdout;
  let ic = open_in tmp in
  let n = in_channel_length ic in
  let s = Bytes.create n in
  really_input ic s 0 n;
  close_in ic;
  Sys.remove tmp;
  Bytes.to_string s

let test_show_output () =
  let cfg = { default with api_key = "sk-test12345678"; model = "gpt-4o" } in
  let output = capture_stdout (fun () -> show cfg) in
  Alcotest.(check bool) "shows provider" true (string_contains output "provider:");
  Alcotest.(check bool) "shows masked api_key" true (string_contains output "****");
  Alcotest.(check bool) "shows model" true (string_contains output "model:");
  Alcotest.(check bool) "shows temperature" true (string_contains output "temperature:");
  Alcotest.(check bool) "shows max_tokens" true (string_contains output "max_tokens:");
  Alcotest.(check bool) "shows auto_extract" true (string_contains output "auto_extract:");
  Alcotest.(check bool) "shows checkpoint_enabled" true (string_contains output "checkpoint_enabled:");
  Alcotest.(check bool) "shows context_budget_tokens" true (string_contains output "context_budget_tokens:");
  Alcotest.(check bool) "shows context_window_tokens" true (string_contains output "context_window_tokens:");
  Alcotest.(check bool) "system_prompt shows <default>" true (string_contains output "<default>")

let test_show_custom_system_prompt () =
  let cfg = { default with api_key = "x"; system_prompt = "custom prompt here" } in
  let output = capture_stdout (fun () -> show cfg) in
  Alcotest.(check bool) "shows <custom> for non-default prompt" true (string_contains output "<custom>")

(* ── default_mode ────────────────────────────────────────────────────── *)

let test_models_roundtrip () =
  let cfg = { default with models = [ "MiniMax-M3.1-flash"; "MiniMax-M2.5" ] } in
  match of_json (to_json cfg) with
  | Ok loaded ->
    Alcotest.(check (list string)) "models roundtrip"
      [ "MiniMax-M3.1-flash"; "MiniMax-M2.5" ] loaded.models
  | Error e -> Alcotest.fail e

let test_default_mode_is_build () =
  Alcotest.(check bool) "default mode is Build" true
    (default.default_mode = Par_code_mode.Build)

let test_json_roundtrip_default_mode_plan () =
  let cfg = { default with default_mode = Par_code_mode.Plan } in
  let json = to_json cfg in
  match of_json json with
  | Error msg -> Alcotest.fail (Printf.sprintf "of_json failed: %s" msg)
  | Ok loaded ->
    Alcotest.(check bool) "default_mode roundtrip is Plan" true
      (loaded.default_mode = Par_code_mode.Plan)

let test_json_legacy_no_default_mode () =
  (* Simulate a v0.4.x config file that has no default_mode field *)
  let json_str = {|{"provider":"openai","api_key":"sk-test","model":"gpt-4o","persistence":"sqlite","temperature":0.7,"system_prompt":"hello","max_iterations":50,"parallel_tool_execution":true,"event_retention_days":7.0,"auto_extract":true,"embedding_dimension":1536,"checkpoint_enabled":true,"checkpoint_interval":10,"context_budget_tokens":100000}|} in
  let json = Yojson.Safe.from_string json_str in
  match of_json json with
  | Error msg -> Alcotest.fail (Printf.sprintf "of_json failed: %s" msg)
  | Ok loaded ->
    Alcotest.(check bool) "legacy config defaults to Build" true
      (loaded.default_mode = Par_code_mode.Build)

let test_json_legacy_plan_value () =
  let json_str = {|{"provider":"openai","api_key":"","model":"gpt-4o","persistence":"sqlite","temperature":0.7,"system_prompt":"hello","max_iterations":50,"parallel_tool_execution":true,"event_retention_days":7.0,"auto_extract":true,"embedding_dimension":1536,"checkpoint_enabled":true,"checkpoint_interval":10,"context_budget_tokens":100000,"default_mode":"plan"}|} in
  let json = Yojson.Safe.from_string json_str in
  match of_json json with
  | Error msg -> Alcotest.fail (Printf.sprintf "of_json failed: %s" msg)
  | Ok loaded ->
    Alcotest.(check bool) "explicit plan in JSON → Plan" true
      (loaded.default_mode = Par_code_mode.Plan)

let test_show_default_mode () =
  let cfg = { default with api_key = "x"; default_mode = Par_code_mode.Plan } in
  let output = capture_stdout (fun () -> show cfg) in
  Alcotest.(check bool) "shows default_mode" true (string_contains output "default_mode:");
  Alcotest.(check bool) "shows plan" true (string_contains output "plan")

(* ── update_field ────────────────────────────────────────────────────── *)

let setup_test_home f =
  let tmp = Filename.temp_file "par_test_config" "" in
  Sys.remove tmp;
  Unix.mkdir tmp 0o755;
  let prev = try Some (Sys.getenv "HOME") with Not_found -> None in
  Unix.putenv "HOME" tmp;
  (try f tmp with e ->
    (match prev with Some h -> Unix.putenv "HOME" h | None -> ());
    raise e);
  (match prev with Some h -> Unix.putenv "HOME" h | None -> ())

let test_update_string_provider () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"provider" ~value:"  anthropic  " in
    Alcotest.(check string) "provider set" "anthropic" r.provider)

let test_update_string_api_key () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"api_key" ~value:"sk-new-key" in
    Alcotest.(check string) "api_key set" "sk-new-key" r.api_key)

let test_update_mouse_drag () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"mouse_drag" ~value:"scroll" in
    Alcotest.(check string) "mouse_drag set" "scroll" r.mouse_drag;
    let r = update_field ~field:"mouse_drag" ~value:"select" in
    Alcotest.(check string) "mouse_drag back" "select" r.mouse_drag)

let test_update_optional_string_set () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"api_base" ~value:"https://custom.api.com" in
    Alcotest.(check (option string)) "api_base set" (Some "https://custom.api.com") r.api_base)

let test_update_optional_string_empty_clears () =
  setup_test_home (fun _ ->
    let _ = update_field ~field:"api_base" ~value:"https://x.com" in
    let r = update_field ~field:"api_base" ~value:"" in
    Alcotest.(check (option string)) "api_base cleared" None r.api_base)

let test_update_optional_string_none_clears () =
  setup_test_home (fun _ ->
    let _ = update_field ~field:"embedding_model" ~value:"text-embedding-3-small" in
    let r = update_field ~field:"embedding_model" ~value:"none" in
    Alcotest.(check (option string)) "embedding_model cleared" None r.embedding_model)

let test_update_float_temperature () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"temperature" ~value:"0.3" in
    Alcotest.(check (float 0.001)) "temperature set" 0.3 r.temperature)

let test_update_optional_float_set () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"top_p" ~value:"0.95" in
    (match r.top_p with
     | Some f -> Alcotest.(check (float 0.001)) "top_p set" 0.95 f
     | None -> Alcotest.fail "top_p should be Some"))

let test_update_optional_float_clear () =
  setup_test_home (fun _ ->
    let _ = update_field ~field:"top_p" ~value:"0.9" in
    let r = update_field ~field:"top_p" ~value:"" in
    Alcotest.(check (option (float 0.001))) "top_p cleared" None r.top_p)

let test_update_int_max_iterations () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"max_iterations" ~value:"100" in
    Alcotest.(check int) "max_iterations set" 100 r.max_iterations)

let test_update_int_planner_max_iterations () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"planner_max_iterations" ~value:"20" in
    Alcotest.(check int) "planner_max_iterations set" 20 r.planner_max_iterations)

let test_update_int_checkpoint_interval () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"checkpoint_interval" ~value:"5" in
    Alcotest.(check int) "checkpoint_interval set" 5 r.checkpoint_interval)

let test_update_int_context_budget () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"context_budget_tokens" ~value:"50000" in
    Alcotest.(check int) "context_budget_tokens set" 50000 r.context_budget_tokens)

let test_update_int_context_window () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"context_window_tokens" ~value:"64000" in
    Alcotest.(check int) "context_window_tokens set" 64000 r.context_window_tokens)

let test_persistence_config_prefers_db_uri () =
  let cfg = { default with db_uri = Some "/tmp/par-audit.db" } in
  match to_persistence_config cfg with
  | `Sqlite path -> Alcotest.(check string) "db_uri wins" "/tmp/par-audit.db" path

let test_persistence_config_defaults_to_home () =
  let cfg = { default with db_uri = None } in
  match to_persistence_config cfg with
  | `Sqlite path ->
    Alcotest.(check string) "default database name" "par.db" (Filename.basename path)

let test_update_optional_int_set () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"max_tokens" ~value:"8192" in
    Alcotest.(check (option int)) "max_tokens set" (Some 8192) r.max_tokens)

let test_update_optional_int_clear () =
  setup_test_home (fun _ ->
    let _ = update_field ~field:"max_tokens" ~value:"4096" in
    let r = update_field ~field:"max_tokens" ~value:"none" in
    Alcotest.(check (option int)) "max_tokens cleared" None r.max_tokens)

let test_update_bool_true () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"parallel_tool_execution" ~value:"false" in
    Alcotest.(check bool) "set false" false r.parallel_tool_execution;
    let r2 = update_field ~field:"parallel_tool_execution" ~value:"yes" in
    Alcotest.(check bool) "set yes" true r2.parallel_tool_execution)

let test_update_bool_false () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"auto_extract" ~value:"0" in
    Alcotest.(check bool) "set 0" false r.auto_extract;
    let r2 = update_field ~field:"auto_extract" ~value:"true" in
    Alcotest.(check bool) "set true" true r2.auto_extract)

let test_update_bool_case_insensitive () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"checkpoint_enabled" ~value:"FALSE" in
    Alcotest.(check bool) "FALSE" false r.checkpoint_enabled;
    let r2 = update_field ~field:"checkpoint_enabled" ~value:"Yes" in
    Alcotest.(check bool) "Yes" true r2.checkpoint_enabled)

let test_update_default_mode () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"default_mode" ~value:"plan" in
    Alcotest.(check bool) "set to plan" true (r.default_mode = Par_code_mode.Plan);
    let r2 = update_field ~field:"default_mode" ~value:"BUILD" in
    Alcotest.(check bool) "set to build" true (r2.default_mode = Par_code_mode.Build))

let test_update_persistence () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"persistence" ~value:"memory" in
    Alcotest.(check string) "persistence set" "memory" r.persistence)

let test_update_embedding_dimension () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"embedding_dimension" ~value:"768" in
    Alcotest.(check (option int)) "embedding_dimension set" (Some 768)
      r.embedding_dimension;
    let r2 = update_field ~field:"embedding_dimension" ~value:"none" in
    Alcotest.(check (option int)) "none clears to auto" None
      r2.embedding_dimension;
    let r3 = update_field ~field:"embedding_dimension" ~value:"" in
    Alcotest.(check (option int)) "empty clears to auto" None
      r3.embedding_dimension)

let test_update_embedding_headers () =
  setup_test_home (fun _ ->
    let r =
      update_field ~field:"embedding_headers"
        ~value:{|{"X-Test":"value","X-Other":"v2"}|}
    in
    Alcotest.(check (list (pair string string))) "headers parsed in order"
      [ ("X-Test", "value"); ("X-Other", "v2") ] r.embedding_headers;
    let r2 = update_field ~field:"embedding_headers" ~value:"none" in
    Alcotest.(check (list (pair string string))) "none clears headers" []
      r2.embedding_headers;
    let r3 = update_field ~field:"embedding_headers" ~value:"" in
    Alcotest.(check (list (pair string string))) "empty clears headers" []
      r3.embedding_headers)

let test_show_masks_embedding_secrets () =
  let cfg =
    { default with
      embedding_api_key = "embed-secret";
      embedding_headers = [ ("X-Secret", "header-secret") ] }
  in
  let out = capture_stdout (fun () -> show cfg) in
  Alcotest.(check bool) "header names are shown" true
    (string_contains out "X-Secret");
  Alcotest.(check bool) "header value is hidden" false
    (string_contains out "header-secret");
  Alcotest.(check bool) "embedding key is hidden" false
    (string_contains out "embed-secret")

let test_embedding_dimension_auto_defaults_and_json () =
  let cfg = default in
  Alcotest.(check (option int)) "default dimension is auto" None
    cfg.embedding_dimension;
  (match Yojson.Safe.Util.member "embedding_dimension" (to_json cfg) with
   | `Null -> ()
   | _ -> Alcotest.fail "auto dimension must serialize as null");
  let out = capture_stdout (fun () -> show cfg) in
  Alcotest.(check bool) "show labels auto" true
    (string_contains out "<auto>");
  let parse s =
    match of_json (Yojson.Safe.from_string s) with
    | Ok c -> c
    | Error e -> Alcotest.fail e
  in
  let missing =
    parse
      {|{"provider":"openai","api_key":"","model":"gpt-4o","persistence":"sqlite","temperature":0.7,"system_prompt":"h","max_iterations":1,"parallel_tool_execution":true,"event_retention_days":7.0,"auto_extract":false,"checkpoint_enabled":false,"checkpoint_interval":10,"context_budget_tokens":100000}|}
  in
  Alcotest.(check (option int)) "missing dimension loads as auto" None
    missing.embedding_dimension;
  let legacy =
    parse
      {|{"provider":"openai","api_key":"","model":"gpt-4o","persistence":"sqlite","temperature":0.7,"system_prompt":"h","max_iterations":1,"parallel_tool_execution":true,"event_retention_days":7.0,"auto_extract":false,"embedding_dimension":1536,"checkpoint_enabled":false,"checkpoint_interval":10,"context_budget_tokens":100000}|}
  in
  Alcotest.(check (option int)) "legacy integer still loads" (Some 1536)
    legacy.embedding_dimension

let test_update_db_uri () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"db_uri" ~value:"postgres://localhost/db" in
    Alcotest.(check (option string)) "db_uri set" (Some "postgres://localhost/db") r.db_uri)

let test_update_event_retention_days () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"event_retention_days" ~value:"14.5" in
    Alcotest.(check (float 0.001)) "event_retention_days set" 14.5 r.event_retention_days)

let test_update_tool_output () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"tool_output_chars" ~value:"65536" in
    Alcotest.(check int) "tool_output_chars set" 65536 r.tool_output_chars;
    let r2 =
      update_field ~field:"tool_output_retention_days" ~value:"3.5"
    in
    Alcotest.(check (float 0.001)) "retention set" 3.5 r2.tool_output_retention_days)

let test_tool_output_defaults () =
  Alcotest.(check int) "default cap" 32_768 default.tool_output_chars;
  Alcotest.(check (float 0.001)) "default retention" 7.0
    default.tool_output_retention_days

let test_update_embedding_base_url () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"embedding_base_url" ~value:"https://embed.api.com" in
    Alcotest.(check (option string)) "embedding_base_url set" (Some "https://embed.api.com") r.embedding_base_url)

let test_update_saves_to_disk () =
  setup_test_home (fun _ ->
    let _ = update_field ~field:"model" ~value:"claude-3-opus" in
    match load () with
    | None -> Alcotest.fail "config should exist on disk"
    | Some loaded -> Alcotest.(check string) "model persisted" "claude-3-opus" loaded.model)

let test_update_unknown_field () =
  setup_test_home (fun _ ->
    let pid = Unix.fork () in
    if pid = 0 then begin
      (try ignore (update_field ~field:"nonexistent" ~value:"x") with _ -> ());
      exit 0
    end else
      let _, status = Unix.waitpid [] pid in
      match status with
      | Unix.WEXITED n when n <> 0 -> ()
      | _ -> Alcotest.fail "unknown field should exit non-zero")

let test_update_system_prompt_rejected () =
  setup_test_home (fun _ ->
    let pid = Unix.fork () in
    if pid = 0 then begin
      (try ignore (update_field ~field:"system_prompt" ~value:"test") with _ -> ());
      exit 0
    end else
      let _, status = Unix.waitpid [] pid in
      match status with
      | Unix.WEXITED n when n <> 0 -> ()
      | _ -> Alcotest.fail "system_prompt should exit non-zero")

let test_update_invalid_float () =
  setup_test_home (fun _ ->
    let pid = Unix.fork () in
    if pid = 0 then begin
      (try ignore (update_field ~field:"temperature" ~value:"abc") with _ -> ());
      exit 0
    end else
      let _, status = Unix.waitpid [] pid in
      match status with
      | Unix.WEXITED n when n <> 0 -> ()
      | _ -> Alcotest.fail "invalid float should exit non-zero")

let test_update_invalid_int () =
  setup_test_home (fun _ ->
    let pid = Unix.fork () in
    if pid = 0 then begin
      (try ignore (update_field ~field:"max_iterations" ~value:"xyz") with _ -> ());
      exit 0
    end else
      let _, status = Unix.waitpid [] pid in
      match status with
      | Unix.WEXITED n when n <> 0 -> ()
      | _ -> Alcotest.fail "invalid int should exit non-zero")

let test_update_max_iterations_zero () =
  setup_test_home (fun _ ->
    let pid = Unix.fork () in
    if pid = 0 then begin
      (try ignore (update_field ~field:"max_iterations" ~value:"0") with _ -> ());
      exit 0
    end else
      let _, status = Unix.waitpid [] pid in
      match status with
      | Unix.WEXITED n when n <> 0 -> ()
      | _ -> Alcotest.fail "max_iterations=0 should exit non-zero")

let test_update_checkpoint_interval_zero () =
  setup_test_home (fun _ ->
    let pid = Unix.fork () in
    if pid = 0 then begin
      (try ignore (update_field ~field:"checkpoint_interval" ~value:"0") with _ -> ());
      exit 0
    end else
      let _, status = Unix.waitpid [] pid in
      match status with
      | Unix.WEXITED n when n <> 0 -> ()
      | _ -> Alcotest.fail "checkpoint_interval=0 should exit non-zero")

let test_update_context_budget_too_low () =
  setup_test_home (fun _ ->
    let pid = Unix.fork () in
    if pid = 0 then begin
      (try ignore (update_field ~field:"context_budget_tokens" ~value:"500") with _ -> ());
      exit 0
    end else
      let _, status = Unix.waitpid [] pid in
      match status with
      | Unix.WEXITED n when n <> 0 -> ()
      | _ -> Alcotest.fail "context_budget_tokens=500 should exit non-zero")

let test_update_context_window_too_low () =
  setup_test_home (fun _ ->
    let pid = Unix.fork () in
    if pid = 0 then begin
      (try ignore (update_field ~field:"context_window_tokens" ~value:"500") with _ -> ());
      exit 0
    end else
      let _, status = Unix.waitpid [] pid in
      match status with
      | Unix.WEXITED n when n <> 0 -> ()
      | _ -> Alcotest.fail "context_window_tokens=500 should exit non-zero")

let test_update_max_tokens_zero () =
  setup_test_home (fun _ ->
    let pid = Unix.fork () in
    if pid = 0 then begin
      (try ignore (update_field ~field:"max_tokens" ~value:"0") with _ -> ());
      exit 0
    end else
      let _, status = Unix.waitpid [] pid in
      match status with
      | Unix.WEXITED n when n <> 0 -> ()
      | _ -> Alcotest.fail "max_tokens=0 should exit non-zero")

let test_update_invalid_bool () =
  setup_test_home (fun _ ->
    let pid = Unix.fork () in
    if pid = 0 then begin
      (try ignore (update_field ~field:"auto_extract" ~value:"maybe") with _ -> ());
      exit 0
    end else
      let _, status = Unix.waitpid [] pid in
      match status with
      | Unix.WEXITED n when n <> 0 -> ()
      | _ -> Alcotest.fail "invalid bool should exit non-zero")

let test_update_invalid_default_mode () =
  setup_test_home (fun _ ->
    let pid = Unix.fork () in
    if pid = 0 then begin
      (try ignore (update_field ~field:"default_mode" ~value:"debug") with _ -> ());
      exit 0
    end else
      let _, status = Unix.waitpid [] pid in
      match status with
      | Unix.WEXITED n when n <> 0 -> ()
      | _ -> Alcotest.fail "invalid mode should exit non-zero")

let test_unknown_field_lists_all () =
  setup_test_home (fun _ ->
    let tmp_err = Filename.temp_file "par_test_err" ".txt" in
    let fd = Unix.openfile tmp_err [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC] 0o644 in
    let old_stderr = Unix.dup Unix.stderr in
    Unix.dup2 fd Unix.stderr;
    Unix.close fd;
    let pid = Unix.fork () in
    if pid = 0 then begin
      ignore (update_field ~field:"bogus" ~value:"x");
      exit 0
    end else begin
      let _, _ = Unix.waitpid [] pid in
      Unix.dup2 old_stderr Unix.stderr;
      Unix.close old_stderr;
      let ic = open_in tmp_err in
      let n = in_channel_length ic in
      let buf = Bytes.create n in
      really_input ic buf 0 n;
      close_in ic;
      Sys.remove tmp_err;
      let err = Bytes.to_string buf in
      let all_fields = [
        "api_base"; "api_key"; "auto_extract";
        "checkpoint_enabled"; "checkpoint_interval";
        "context_budget_tokens"; "context_window_tokens"; "db_uri"; "default_mode";
        "embedding_base_url"; "embedding_dimension"; "embedding_model";
        "embedding_headers";
        "event_retention_days";
        "max_iterations"; "max_tokens"; "model";
        "parallel_tool_execution"; "persistence"; "planner_max_iterations";
        "provider";
        "system_prompt"; "temperature"; "top_p";
      ] in
      List.iter (fun field ->
        Alcotest.(check bool)
          (Printf.sprintf "lists %s" field)
          true (string_contains err field)
      ) all_fields
    end)

let test_system_prompt_exists () =
  Alcotest.(check bool) "system_prompt field exists" true
    (String.length default.system_prompt > 0)

(* ── goal_auto_chain ──────────────────────────────────────────────────── *)

let test_goal_auto_chain_default () =
  Alcotest.(check bool) "default goal_auto_chain is true" true default.goal_auto_chain

let test_goal_auto_chain_roundtrip_true () =
  let cfg = { default with goal_auto_chain = true } in
  let json = to_json cfg in
  match of_json json with
  | Error msg -> Alcotest.fail (Printf.sprintf "of_json failed: %s" msg)
  | Ok loaded ->
    Alcotest.(check bool) "goal_auto_chain roundtrip true" true loaded.goal_auto_chain

let test_goal_auto_chain_roundtrip_false () =
  let cfg = { default with goal_auto_chain = false } in
  let json = to_json cfg in
  match of_json json with
  | Error msg -> Alcotest.fail (Printf.sprintf "of_json failed: %s" msg)
  | Ok loaded ->
    Alcotest.(check bool) "goal_auto_chain roundtrip false" false loaded.goal_auto_chain

let test_goal_auto_chain_absent_defaults_true () =
  let json_str = {|{"provider":"openai","api_key":"","model":"gpt-4o","persistence":"sqlite","temperature":0.7,"system_prompt":"hello","max_iterations":50,"parallel_tool_execution":true,"event_retention_days":7.0,"auto_extract":true,"embedding_dimension":1536,"checkpoint_enabled":true,"checkpoint_interval":10,"context_budget_tokens":100000}|} in
  let json = Yojson.Safe.from_string json_str in
  match of_json json with
  | Error msg -> Alcotest.fail (Printf.sprintf "of_json failed: %s" msg)
  | Ok loaded ->
    Alcotest.(check bool) "absent goal_auto_chain defaults to true" true loaded.goal_auto_chain

let test_update_goal_auto_chain () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"goal_auto_chain" ~value:"false" in
    Alcotest.(check bool) "set false" false r.goal_auto_chain;
    let r2 = update_field ~field:"goal_auto_chain" ~value:"true" in
    Alcotest.(check bool) "set true" true r2.goal_auto_chain)

let test_show_goal_auto_chain () =
  let cfg = { default with api_key = "x"; goal_auto_chain = true } in
  let output = capture_stdout (fun () -> show cfg) in
  Alcotest.(check bool) "shows goal_auto_chain" true (string_contains output "goal_auto_chain:")

let test_max_mode_defaults () =
  Alcotest.(check bool) "max mode defaults off" false default.max_mode;
  Alcotest.(check int) "three candidates by default" 3 default.max_candidates

let test_max_mode_roundtrip () =
  let cfg = { default with max_mode = true; max_candidates = 5 } in
  match of_json (to_json cfg) with
  | Error e -> Alcotest.fail e
  | Ok cfg' ->
    Alcotest.(check bool) "max_mode roundtrips" true cfg'.max_mode;
    Alcotest.(check int) "max_candidates roundtrips" 5 cfg'.max_candidates

let test_max_mode_absent_defaults () =
  let json = `Assoc [ ("provider", `String "openai"); ("model", `String "gpt-4o") ] in
  match of_json json with
  | Error e -> Alcotest.fail e
  | Ok cfg ->
    Alcotest.(check bool) "absent max_mode defaults off" false cfg.max_mode;
    Alcotest.(check int) "absent max_candidates defaults to 3" 3
      cfg.max_candidates

let test_update_max_mode () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"max_mode" ~value:"true" in
    Alcotest.(check bool) "turned on" true r.max_mode;
    let r2 = update_field ~field:"max_mode" ~value:"false" in
    Alcotest.(check bool) "turned off" false r2.max_mode)

let test_update_max_candidates () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"max_candidates" ~value:"4" in
    Alcotest.(check int) "set to 4" 4 r.max_candidates)

let test_update_max_candidates_out_of_range () =
  setup_test_home (fun _ ->
    let pid = Unix.fork () in
    if pid = 0 then begin
      (try ignore (update_field ~field:"max_candidates" ~value:"9") with _ -> ());
      exit 0
    end
    else
      let _, status = Unix.waitpid [] pid in
      match status with
      | Unix.WEXITED n when n <> 0 -> ()
      | _ -> Alcotest.fail "out-of-range candidates must exit non-zero")

let test_show_max_mode () =
  let cfg = { default with api_key = "x"; max_mode = true; max_candidates = 4 } in
  let output = capture_stdout (fun () -> show cfg) in
  Alcotest.(check bool) "shows max_mode" true (string_contains output "max_mode:");
  Alcotest.(check bool) "shows max_candidates" true
    (string_contains output "max_candidates:")

(* ── Test runner ──────────────────────────────────────────────────────── *)
let with_temp_home f =
  let old = Sys.getenv_opt "HOME" in
  let dir = Filename.temp_file "par-config-home-" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  let rec rm_rf p =
    if Sys.file_exists p then
      if Sys.is_directory p then begin
        Array.iter (fun e -> rm_rf (Filename.concat p e)) (Sys.readdir p);
        Unix.rmdir p
      end else Sys.remove p
  in
  Unix.putenv "HOME" dir;
  Fun.protect
    ~finally:(fun () ->
      (match old with
       | Some h -> Unix.putenv "HOME" h
       | None -> Unix.putenv "HOME" "");
      rm_rf dir)
    f

let file_mode path = (Unix.stat path).Unix.st_perm land 0o777

let test_config_dir_and_save_modes () =
  with_temp_home (fun () ->
      let dir = config_dir () in
      Alcotest.(check int) "config dir 0700" 0o700 (file_mode dir);
      save default;
      Alcotest.(check int) "config file 0600" 0o600 (file_mode (config_path ())))

let test_load_accepts_int_float () =
  with_temp_home (fun () ->
      let json =
        {|{"provider":"openai","api_key":"k","model":"m","event_retention_days":7}|}
      in
      let oc = open_out (config_path ()) in
      output_string oc json;
      close_out oc;
      match load () with
      | Some cfg ->
        Alcotest.(check (float 0.001)) "int accepted for float field" 7.0
          cfg.event_retention_days
      | None -> Alcotest.fail "int-valued float field should load")

let test_load_error_reported () =
  with_temp_home (fun () ->
      let oc = open_out (config_path ()) in
      output_string oc "{";
      close_out oc;
      Alcotest.(check bool) "malformed config returns None" true (load () = None);
      Alcotest.(check bool) "error is reported" true
        (match last_error () with Some _ -> true | None -> false))

(* ── provider profiles (v0.20.0) ───────────────────────────────────── *)

let test_providers_roundtrip () =
  let p : Par_code_providers.profile =
    { name = "opencode"; api = Par_code_providers.Openai;
      api_base = Some "https://opencode.ai/zen/v1"; api_key = "k";
      models = [ "deepseek-v4.1-flash" ]; model = "deepseek-v4.1-flash";
      headers = []; session_header = None }
  in
  let cfg =
    { default with providers = [ p ]; provider = "opencode";
                   api_key = "k"; api_base = p.api_base;
                   model = "deepseek-v4.1-flash";
                   models = [ "deepseek-v4.1-flash" ] }
  in
  match of_json (to_json cfg) with
  | Error e -> Alcotest.fail e
  | Ok loaded ->
    let ps = profiles loaded in
    Alcotest.(check int) "one profile" 1 (List.length ps);
    Alcotest.(check string) "active name" "opencode" (active_profile loaded).name;
    Alcotest.(check (option string)) "base"
      (Some "https://opencode.ai/zen/v1") (active_profile loaded).api_base;
    Alcotest.(check string) "model config tags the profile"
      "opencode"
      (match (to_model_config loaded).Par.Types.provider with
       | `Custom s -> s | _ -> "<not-custom>")

let test_providers_migration () =
  (* A pre-v0.20.0 config has no [providers]; reading it must keep the same
     provider/model and expose one synthesized profile. *)
  let cfg =
    { default with provider = "anthropic"; api_key = "k";
                   api_base = Some "https://api.anthropic.com";
                   model = "claude-sonnet-5-5" }
  in
  let ps = profiles cfg in
  Alcotest.(check int) "one synthesized profile" 1 (List.length ps);
  Alcotest.(check string) "profile name" "anthropic" (List.hd ps).name;
  Alcotest.(check bool) "api is messages" true
    ((List.hd ps).api = Par_code_providers.Anthropic);
  Alcotest.(check string) "active profile" "anthropic" (active_profile cfg).name

let test_select_provider_preset () =
  let cfg = select_provider default "opencode" in
  Alcotest.(check string) "active provider" "opencode" cfg.provider;
  Alcotest.(check (option string)) "preset base"
    (Some "https://opencode.ai/zen/v1") cfg.api_base;
  Alcotest.(check int) "profile added" 1 (List.length cfg.providers);
  Alcotest.(check bool) "default model chosen" true (cfg.model <> "")

let test_select_provider_custom () =
  let cfg = select_provider default "my-gateway" in
  Alcotest.(check string) "active provider" "my-gateway" cfg.provider;
  Alcotest.(check (option string)) "custom has no base yet" None cfg.api_base;
  Alcotest.(check int) "profile added" 1 (List.length cfg.providers)

let test_sync_active_roundtrip () =
  with_temp_home (fun () ->
      let cfg = select_provider default "deepseek" in
      let cfg = set_active_model cfg "deepseek-reasoner" in
      save cfg;
      match load () with
      | None -> Alcotest.fail "saved config must load back"
      | Some loaded ->
        Alcotest.(check int) "save writes providers" 1 (List.length loaded.providers);
        Alcotest.(check string) "active name persisted" "deepseek" loaded.provider;
        Alcotest.(check string) "model persisted" "deepseek-reasoner" loaded.model;
        Alcotest.(check string) "profile mirrors active model"
          "deepseek-reasoner" (active_profile loaded).model)

let test_profile_edit_survives_load () =
  (* profiles 是权威：顶层旧值不能覆盖手改的档案字段（v0.20.0 review P1）。 *)
  with_temp_home (fun () ->
      let json =
        Yojson.Safe.from_string
          {|{"provider":"edited","api_key":"stale-key","api_base":"http://stale/v1","model":"stale-model","providers":[{"name":"edited","api":"openai","api_base":"http://profile/v1","api_key":"profile-key","models":["m"],"model":"m"}],"temperature":0.2,"persistence":"sqlite","system_prompt":"x","max_iterations":5,"parallel_tool_execution":true,"event_retention_days":7.0,"auto_extract":false,"embedding_dimension":1536,"checkpoint_enabled":false,"checkpoint_interval":10,"context_budget_tokens":100000}|}
      in
      match of_json json with
      | Error e -> Alcotest.fail e
      | Ok cfg ->
        let loaded = sync_active cfg in
        let p = active_profile loaded in
        Alcotest.(check (option string)) "profile base wins"
          (Some "http://profile/v1") p.api_base;
        Alcotest.(check string) "profile key wins" "profile-key" p.api_key;
        Alcotest.(check string) "profile model wins" "m" p.model;
        Alcotest.(check string) "top-level mirrors profile"
          "http://profile/v1"
          (match loaded.api_base with Some b -> b | None -> "<none>"))

let test_select_provider_does_not_inherit () =
  let alpha : Par_code_providers.profile =
    { name = "alpha"; api = Par_code_providers.Openai;
      api_base = Some "http://alpha/v1"; api_key = "k";
      models = [ "a1"; "a2" ]; model = "a1"; headers = []; session_header = None }
  in
  let cfg =
    { default with providers = [ alpha ]; provider = "alpha";
                   api_key = "k"; api_base = alpha.api_base;
                   model = "a1"; models = [ "a1"; "a2" ] }
  in
  let switched = select_provider cfg "groq" in
  Alcotest.(check string) "active provider" "groq" switched.provider;
  Alcotest.(check string) "no inherited model list" ""
    (String.concat "," switched.models);
  Alcotest.(check string) "no inherited model" "" switched.model;
  Alcotest.(check string) "groq keeps its own models" ""
    (String.concat "," (active_profile switched).models)

let test_update_api_field () =
  with_temp_home (fun () ->
      let cfg = update_field ~field:"provider" ~value:"anthropic" in
      Alcotest.(check bool) "starts as anthropic" true
        ((active_profile cfg).api = Par_code_providers.Anthropic);
      let cfg = update_field ~field:"api" ~value:"openai" in
      Alcotest.(check bool) "api switched to openai" true
        ((active_profile cfg).api = Par_code_providers.Openai);
      Alcotest.(check bool) "persisted as openai" true
        ((active_profile (Option.get (load ()))).api
         = Par_code_providers.Openai))

let test_merge_provider_uses_preset () =
  let cfg = merge default ~provider:(Some "opencode") () in
  Alcotest.(check string) "active" "opencode" cfg.provider;
  Alcotest.(check (option string)) "preset base"
    (Some "https://opencode.ai/zen/v1") cfg.api_base;
  Alcotest.(check bool) "has a preset model" true (cfg.model <> "")

let test_update_provider_field () =
  with_temp_home (fun () ->
      let cfg = update_field ~field:"provider" ~value:"groq" in
      Alcotest.(check string) "provider switched" "groq" cfg.provider;
      Alcotest.(check (option string)) "preset base"
        (Some "https://api.groq.com/openai/v1") cfg.api_base;
      let cfg = update_field ~field:"models" ~value:"m1, m2" in
      Alcotest.(check (list string)) "models split" [ "m1"; "m2" ] cfg.models;
      let cfg = update_field ~field:"model" ~value:"m2" in
      Alcotest.(check string) "active model" "m2" (active_profile cfg).model)

let test_model_config_for_profile () =
  let cfg = select_provider default "minimax" in
  let mc = model_config_for cfg ~provider:"minimax" "MiniMax-M3.1-flash" in
  Alcotest.(check bool) "tag" true
    (mc.Par.Types.provider = `Custom "minimax");
  Alcotest.(check (option string)) "base"
    (Some "https://api.minimaxi.com/v1") mc.Par.Types.api_base

(* ── connect helpers (v0.20.2) ──────────────────────────────────────── *)

let test_upsert_profile_activates () =
  let p = Par_code_providers.profile_of_preset
      (Option.get (Par_code_providers.find_preset "opencode-go")) in
  let cfg = upsert_profile default p in
  let active = active_profile cfg in
  Alcotest.(check string) "active name" "opencode-go" active.name;
  Alcotest.(check string) "top-level mirrors" "opencode-go" cfg.provider;
  Alcotest.(check (option string)) "session header"
    (Some "x-opencode-session") active.session_header;
  Alcotest.(check (option string)) "base"
    (Some "https://opencode.ai/inference/go/v1") active.api_base

let test_use_profile_switches () =
  let alpha = Par_code_providers.profile_of_preset
      (Option.get (Par_code_providers.find_preset "groq")) in
  let beta = Par_code_providers.profile_of_preset
      (Option.get (Par_code_providers.find_preset "deepseek")) in
  let cfg = upsert_profile (upsert_profile default alpha) beta in
  (match use_profile cfg "groq" with
   | Error e -> Alcotest.fail e
   | Ok switched ->
     Alcotest.(check string) "active switched" "groq" switched.provider;
     Alcotest.(check string) "model follows profile"
       (active_profile switched).model switched.model);
  (match use_profile cfg "nope" with
   | Ok _ -> Alcotest.fail "unknown profile must fail"
   | Error _ -> ())

let test_remove_profile_falls_back () =
  let alpha = Par_code_providers.profile_of_preset
      (Option.get (Par_code_providers.find_preset "groq")) in
  let beta = Par_code_providers.profile_of_preset
      (Option.get (Par_code_providers.find_preset "deepseek")) in
  let cfg = upsert_profile (upsert_profile default alpha) beta in
  (match remove_profile cfg "deepseek" with
   | Error e -> Alcotest.fail e
   | Ok removed ->
     Alcotest.(check int) "one left" 1 (List.length removed.providers);
     Alcotest.(check string) "falls back to remaining" "groq" removed.provider);
  (match remove_profile cfg "missing" with
   | Ok _ -> Alcotest.fail "unknown profile must fail"
   | Error _ -> ());
  (match remove_profile (upsert_profile default alpha) "groq" with
   | Ok _ -> Alcotest.fail "the only profile must not be removed"
   | Error _ -> ())

let test_summary_hides_advanced () =
  let p = Par_code_providers.profile_of_preset ~api_key:"sk-secret"
      (Option.get (Par_code_providers.find_preset "opencode-go")) in
  let cfg = upsert_profile { default with temperature = 0.42 } p in
  let out = String.concat "\n" (summary_lines cfg) in
  Alcotest.(check bool) "active provider" true (string_contains out "provider: opencode-go");
  Alcotest.(check bool) "key masked" true (string_contains out "api_key:  ****");
  Alcotest.(check bool) "no secret leaked" false (string_contains out "sk-secret");
  Alcotest.(check bool) "no advanced fields" false (string_contains out "temperature");
  Alcotest.(check bool) "profile table" true (string_contains out "session=x-opencode-session")

let test_go_session_from_base () =
  let p = Par_code_providers.legacy_profile ~provider:"opencode" ~api_key:"k"
      ~api_base:(Some "https://opencode.ai/inference/go")
      ~model:"m" ~models:[ "m" ] in
  Alcotest.(check (option string)) "go base infers session"
    (Some "x-opencode-session") p.session_header;
  let plain = Par_code_providers.legacy_profile ~provider:"openai" ~api_key:"k"
      ~api_base:(Some "https://api.openai.com/v1") ~model:"m" ~models:[ "m" ] in
  Alcotest.(check (option string)) "other bases do not" None plain.session_header

let test_go_session_from_existing_base () =
  (* Editing an existing opencode profile to a Go endpoint must gain the
     header even though the profile already existed with [None]. *)
  let cfg =
    with_profile default ~name:"opencode"
      ~api_base:"https://opencode.ai/inference/go/v1" ~model:"m" ()
  in
  Alcotest.(check (option string)) "existing profile gains header"
    (Some "x-opencode-session") (active_profile cfg).session_header

let test_validate_connect_profile () =
  let base_profile =
    { Par_code_providers.name = "custom";
      api = Par_code_providers.Openai;
      api_base = None;
      api_key = "k";
      models = [ "m" ];
      model = "m";
      headers = [];
      session_header = None }
  in
  Alcotest.(check bool) "custom needs base" true
    (match Par_code_connect.validate_profile base_profile with
     | Error _ -> true | Ok () -> false);
  Alcotest.(check bool) "custom with base is valid" true
    (match Par_code_connect.validate_profile
             { base_profile with api_base = Some "https://example.test/v1" } with
     | Ok () -> true | Error _ -> false);
  Alcotest.(check bool) "openai may use its default base" true
    (match Par_code_connect.validate_profile
             { base_profile with name = "openai" } with
     | Ok () -> true | Error _ -> false);
  Alcotest.(check bool) "empty model rejected" true
    (match Par_code_connect.validate_profile
             { base_profile with model = ""; api_base = Some "https://example.test/v1" } with
     | Error _ -> true | Ok () -> false)

let with_env_unset name f =
  let old = Sys.getenv_opt name in
  Unix.putenv name "";
  Fun.protect
    ~finally:(fun () ->
      match old with
      | Some v -> Unix.putenv name v
      | None -> Unix.putenv name "")
    f

let test_validate_connect_key () =
  let base_profile =
    { Par_code_providers.name = "custom";
      api = Par_code_providers.Openai;
      api_base = Some "http://127.0.0.1:1234/v1";
      api_key = "";
      models = [ "m" ];
      model = "m";
      headers = [];
      session_header = None }
  in
  (match Par_code_providers.find_preset "openai" with
   | None -> Alcotest.fail "openai preset missing"
   | Some preset ->
     with_env_unset "OPENAI_API_KEY" (fun () ->
         Alcotest.(check bool) "openai default base requires key" true
           (match
              Par_code_connect.validate_profile
                { base_profile with
                  Par_code_providers.name = "openai";
                  api_base = Some preset.Par_code_providers.api_base }
            with
            | Error msg ->
              string_contains msg "needs an API key"
              && string_contains msg "OPENAI_API_KEY"
            | Ok () -> false);
         Alcotest.(check bool) "openai custom local base may be keyless" true
           (match
              Par_code_connect.validate_profile
                { base_profile with Par_code_providers.name = "openai" }
            with
            | Ok () -> true | Error _ -> false);
         Unix.putenv "OPENAI_API_KEY" "env-provided-key";
         Alcotest.(check bool) "openai with env key is valid" true
           (match
              Par_code_connect.validate_profile
                { base_profile with
                  Par_code_providers.name = "openai";
                  api_base = Some preset.Par_code_providers.api_base }
            with
            | Ok () -> true | Error _ -> false)));
  Alcotest.(check bool) "custom keyless profile is valid" true
    (match Par_code_connect.validate_profile base_profile with
     | Ok () -> true | Error _ -> false);
  (match Par_code_providers.find_preset "ollama" with
   | Some preset ->
     Alcotest.(check bool) "ollama blank key is valid" true
       (match
          Par_code_connect.validate_profile
            { base_profile with
              Par_code_providers.name = "ollama";
              api = Par_code_providers.Ollama;
              api_base = Some preset.Par_code_providers.api_base }
        with
        | Ok () -> true | Error _ -> false)
   | None -> ())

let test_model_cache_roundtrip () =
  with_temp_home (fun () ->
      Par_code_model_cache.update ~name:"alpha"
        ~base:(Some "http://alpha/v1") [ "a1"; "a2" ];
      let entries = Par_code_model_cache.load () in
      Alcotest.(check (list string)) "cached models" [ "a1"; "a2" ]
        (Par_code_model_cache.models_for entries ~name:"alpha"
           ~base:(Some "http://alpha/v1"));
      Par_code_model_cache.update ~name:"alpha"
        ~base:(Some "http://alpha/v1") [];
      Alcotest.(check (list string)) "empty update keeps cache" [ "a1"; "a2" ]
        (Par_code_model_cache.models_for (Par_code_model_cache.load ())
           ~name:"alpha" ~base:(Some "http://alpha/v1")))

let test_model_choices_merge () =
  Alcotest.(check (list string)) "provider first + dedupe"
    [ "alpha"; "beta-style"; "fallback"; "current-only" ]
    (Par_code_connect.merge_model_choices
       ~fetched:[ "alpha"; "beta-style"; "alpha" ]
       ~fallback:[ "fallback"; "alpha" ] ~current:"current-only");
  Alcotest.(check (list string)) "empty fetch falls back cleanly"
    [ "current"; "fallback" ]
    (Par_code_connect.merge_model_choices
       ~fetched:[] ~fallback:[ "fallback"; "current" ] ~current:"current")

let test_connect_default_model () =
  let profile : Par_code_providers.profile =
    { name = "p"; api = Par_code_providers.Openai;
      api_base = Some "http://example.test/v1"; api_key = "";
      models = []; model = ""; headers = []; session_header = None }
  in
  let existing = { profile with model = "saved-model" } in
  Alcotest.(check string) "existing model wins"
    "saved-model"
    (Par_code_connect.pick_default_model ~existing:(Some existing)
       ~fetched:[ "fresh-model" ] ~seed:[ "seed-model" ]);
  Alcotest.(check string) "new profile prefers fetched"
    "fresh-model"
    (Par_code_connect.pick_default_model ~existing:None
       ~fetched:[ "fresh-model" ] ~seed:[ "seed-model" ]);
  Alcotest.(check string) "fallback to seed without fetched"
    "seed-model"
    (Par_code_connect.pick_default_model ~existing:None
       ~fetched:[] ~seed:[ "seed-model" ]);
  Alcotest.(check string) "no model available"
    ""
    (Par_code_connect.pick_default_model ~existing:None
       ~fetched:[] ~seed:[])

let test_connect_choices () =
  let choices = Par_code_connect.provider_choices () in
  Alcotest.(check bool) "presets listed" true (List.length choices > 0);
  let count = List.length choices in
  Alcotest.(check bool) "number selects index" true
    (Par_code_connect.parse_choice ~count "2" = `Index 2);
  Alcotest.(check bool) "out of range is a name" true
    (Par_code_connect.parse_choice ~count "999" = `Name "999");
  Alcotest.(check bool) "name is trimmed" true
    (Par_code_connect.parse_choice ~count " groq " = `Name "groq")

let test_local_model_discovery_helpers () =
  let candidates = Par_code_connect.local_endpoints () in
  Alcotest.(check bool) "loopback endpoints exist" true
    (List.length candidates >= 1);
  List.iter
    (fun (c : Par_code_embedding.candidate) ->
       Alcotest.(check bool) ("loopback " ^ c.base_url) true
         (Par_code_embedding.is_loopback_url c.base_url))
    candidates;
  let candidate =
    { Par_code_embedding.base_url = "http://127.0.0.1:1234/v1";
      label = "LM Studio"; kind = Par_code_embedding.Lm_studio;
      api_key = None; headers = [] }
  in
  let p =
    Par_code_connect.local_profile candidate ~models:[ "qwen" ] ~model:"qwen"
  in
  Alcotest.(check string) "local profile name" "lm-studio" p.name;
  Alcotest.(check string) "local profile base"
    "http://127.0.0.1:1234/v1"
    (Option.value p.api_base ~default:"");
  Alcotest.(check string) "local profile keyless" "" p.api_key

let test_cloud_provider_order () =
  let getenv = function
    | "OPENROUTER_API_KEY" -> Some "present"
    | _ -> None
  in
  let primary, advanced = Par_code_connect.cloud_choices ~getenv () in
  Alcotest.(check bool) "has cloud choices" true (List.length primary >= 4);
  Alcotest.(check string) "environment key first" "openrouter"
    (List.hd primary).Par_code_providers.id;
  let primary_ids =
    List.map (fun (p : Par_code_providers.preset) -> p.id) primary
  in
  Alcotest.(check bool) "ollama moved to local" false
    (List.mem "ollama" primary_ids);
  List.iter
    (fun (p : Par_code_providers.preset) ->
       Alcotest.(check bool) ("advanced excludes " ^ p.id) false
         (List.exists
            (fun (q : Par_code_providers.preset) -> q.id = p.id)
            primary))
    advanced

let sample_profile ~name ~base =
  { Par_code_providers.name = name;
    api = Par_code_providers.Openai;
    api_base = Some base;
    api_key = "key";
    models = [ "m" ];
    model = "m";
    headers = [];
    session_header = None }

let test_hard_budget_config_roundtrip () =
  let cfg =
    { default with
      max_tokens_per_turn = Some 4096;
      max_total_tokens = Some 50000 }
  in
  match of_json (to_json cfg) with
  | Error msg -> Alcotest.failf "budget config roundtrip failed: %s" msg
  | Ok loaded ->
    Alcotest.(check (option int)) "per-turn hard limit"
      (Some 4096) loaded.max_tokens_per_turn;
    Alcotest.(check (option int)) "runtime hard limit"
      (Some 50000) loaded.max_total_tokens

let test_embedding_config_and_consent () =
  let endpoint = "https://embed.example.com/v1" in
  let cfg =
    { default with
      embedding_api_key = "embed-secret";
      embedding_headers = [ ("X-Test", "value") ] }
  in
  Alcotest.(check bool) "remote embedding starts disallowed" false
    (embedding_memory_allowed cfg endpoint);
  let allowed = set_embedding_memory_consent cfg endpoint true in
  Alcotest.(check bool) "explicit consent allows endpoint" true
    (embedding_memory_allowed allowed endpoint);
  Alcotest.(check bool) "different endpoint remains disallowed" false
    (embedding_memory_allowed allowed "https://other.example.com/v1");
  Alcotest.(check bool) "loopback remains local-allowed" true
    (embedding_memory_allowed allowed "http://127.0.0.1:11434/v1");
  let getenv = function
    | "OLLAMA_HOST" -> Some "192.168.1.9:11434"
    | _ -> None
  in
  let cfg_no_base = { default with embedding_base_url = None } in
  let ollama_endpoint =
    Par_code_embedding.consent_endpoint ~getenv cfg_no_base
  in
  Alcotest.(check (option string)) "OLLAMA_HOST consent endpoint"
    (Some "http://192.168.1.9:11434/v1") ollama_endpoint;
  let ollama_allowed =
    match ollama_endpoint with
    | Some ep -> set_embedding_memory_consent cfg_no_base ep true
    | None -> cfg_no_base
  in
  Alcotest.(check bool) "OLLAMA_HOST consent authorizes exact endpoint" true
    (embedding_memory_allowed ollama_allowed "http://192.168.1.9:11434/v1");
  Alcotest.(check bool) "other OLLAMA_HOST port stays refused" false
    (embedding_memory_allowed ollama_allowed "http://192.168.1.9:11435/v1");
  match of_json (to_json allowed) with
  | Error msg -> Alcotest.failf "embedding config roundtrip failed: %s" msg
  | Ok loaded ->
    Alcotest.(check string) "embedding key roundtrip"
      "embed-secret" loaded.embedding_api_key;
    Alcotest.(check (list (pair string string))) "embedding headers roundtrip"
      [ ("X-Test", "value") ] loaded.embedding_headers;
    Alcotest.(check bool) "embedding consent roundtrip" true
      (embedding_memory_allowed loaded endpoint)

let test_memory_consent_defaults_and_inheritance () =
  let remote =
    sample_profile ~name:"remote-test" ~base:"https://example.invalid/v1"
  in
  let cfg =
    Par_code_connect.upsert_profile_with_consent default remote
  in
  Alcotest.(check bool) "remote defaults on" true
    (Par_code_config.memory_allowed_for_profile cfg remote);
  let local =
    sample_profile ~name:"local-test" ~base:"http://127.0.0.1:1234/v1"
  in
  let cfg =
    Par_code_connect.upsert_profile_with_consent cfg local
  in
  Alcotest.(check bool) "loopback defaults on" true
    (Par_code_config.memory_allowed_for_profile cfg local);
  let disabled = Par_code_config.set_memory_consent cfg remote false in
  let remote_same_endpoint =
    { remote with model = "m2" }
  in
  let inherited =
    Par_code_connect.upsert_profile_with_consent disabled remote_same_endpoint
  in
  Alcotest.(check bool) "same endpoint keeps explicit off" false
    (Par_code_config.memory_allowed_for_profile inherited remote_same_endpoint);
  let remote_new_endpoint =
    { remote with api_base = Some "https://other.invalid/v1" }
  in
  let changed =
    Par_code_connect.upsert_profile_with_consent inherited remote_new_endpoint
  in
  Alcotest.(check bool) "new endpoint defaults on" true
    (Par_code_config.memory_allowed_for_profile changed remote_new_endpoint)

let test_loopback_matching_is_exact () =
  let cases =
    [ "http://localhost:11434/v1", true;
      "https://localhost/v1", true;
      "http://127.0.0.1:8080/v1", true;
      "https://127.0.0.1/v1", true;
      "http://127.0.0.2/v1", true;
      "http://[::1]:11434/v1", true;
      "http://localhost.invalid/v1", false;
      "http://localhost.evil.com/v1", false;
      "https://localhost.evil.com/v1", false;
      "http://localhost@evil.com/v1", false;
      "https://example.com/v1", false ]
  in
  List.iter
    (fun (base, expected) ->
       Alcotest.(check bool) base expected
         (Par_code_config.is_loopback_base base))
    cases;
  let spoof =
    sample_profile ~name:"local-spoof" ~base:"http://localhost.invalid/v1"
  in
  let cfg = Par_code_connect.upsert_profile_with_consent default spoof in
  Alcotest.(check bool) "missing record defaults on regardless of host form" true
    (Par_code_config.memory_allowed_for_profile cfg spoof)

let test_config_errors_name_file_and_field () =
  (match
     of_json (Yojson.Safe.from_string {|{"language":"fr"}|})
   with
   | Error msg ->
     Alcotest.(check bool) "language field named" true
       (string_contains msg "language")
   | Ok _ -> Alcotest.fail "invalid language must fail");
  (match
     of_json
       (Yojson.Safe.from_string
          {|{"mcp_servers":[{"type":"stdio","name":"x"}]}|})
   with
   | Error msg ->
     Alcotest.(check bool) "mcp index named" true
       (string_contains msg "mcp_servers[0]")
   | Ok _ -> Alcotest.fail "invalid MCP entry must fail");
  with_temp_home (fun () ->
      let dir = config_dir () in
      if not (Sys.file_exists dir) then Unix.mkdir dir 0o700;
      let path = config_path () in
      let oc = open_out path in
      output_string oc {|{"language":"not-a-language"}|};
      close_out oc;
      (match load () with
       | Some _ -> Alcotest.fail "invalid config file must not load"
       | None ->
         (match last_error () with
          | Some msg ->
            Alcotest.(check bool) "file path included" true
              (string_contains msg path);
            Alcotest.(check bool) "field included" true
              (string_contains msg "language")
          | None -> Alcotest.fail "load error should be recorded")))

let test_wizard_keep_and_parse_helpers () =
  let open Par_code_config_wizard in
  Alcotest.(check (option string)) "blank keeps existing string"
    (Some "custom-embed")
    (keep_input ~current:(Some "custom-embed") "   ");
  Alcotest.(check (option string)) "blank keeps absent string" None
    (keep_input ~current:None "");
  Alcotest.(check (option string)) "new string trimmed" (Some "next")
    (keep_input ~current:(Some "old") " next ");
  Alcotest.(check (result (option int) string)) "quota blank keeps"
    (Ok (Some 4096))
    (parse_optional_quota ~current:(Some 4096) "");
  Alcotest.(check (result (option int) string)) "quota blank keeps none"
    (Ok None) (parse_optional_quota ~current:None "  ");
  Alcotest.(check (result (option int) string)) "quota none clears"
    (Ok None) (parse_optional_quota ~current:(Some 4096) "none");
  Alcotest.(check (result (option int) string)) "quota positive sets"
    (Ok (Some 1234)) (parse_optional_quota ~current:None "1234");
  Alcotest.(check bool) "quota zero rejected" true
    (Result.is_error (parse_optional_quota ~current:(Some 4096) "0"));
  Alcotest.(check bool) "quota junk rejected" true
    (Result.is_error (parse_optional_quota ~current:(Some 4096) "abc"));
  Alcotest.(check (result (option int) string)) "dimension blank keeps"
    (Ok (Some 1024))
    (parse_embedding_dimension_input ~current:(Some 1024) "");
  Alcotest.(check (result (option int) string)) "dimension auto clears"
    (Ok None)
    (parse_embedding_dimension_input ~current:(Some 1024) "auto");
  Alcotest.(check (result (option int) string)) "dimension positive sets"
    (Ok (Some 768)) (parse_embedding_dimension_input ~current:None "768");
  Alcotest.(check bool) "dimension zero rejected" true
    (Result.is_error
       (parse_embedding_dimension_input ~current:(Some 1024) "0"));
  Alcotest.(check (result (option (list (pair string string))) string))
    "headers blank keeps" (Ok None) (parse_embedding_headers_input "  ");
  Alcotest.(check (result (option (list (pair string string))) string))
    "headers none clears" (Ok (Some [])) (parse_embedding_headers_input "none");
  Alcotest.(check (result (option (list (pair string string))) string))
    "headers JSON object parses"
    (Ok (Some [ ("X-Test", "value"); ("X-Other", "v2") ]))
    (parse_embedding_headers_input
       {|{"X-Test":"value","X-Other":"v2"}|});
  Alcotest.(check (result (option (list (pair string string))) string))
    "headers empty object clears" (Ok (Some []))
    (parse_embedding_headers_input "{}");
  Alcotest.(check bool) "headers invalid JSON rejected" true
    (Result.is_error (parse_embedding_headers_input "{bad"));
  Alcotest.(check bool) "headers non-string value rejected" true
    (Result.is_error (parse_embedding_headers_input {|{"X-Test":1}|}));
  Alcotest.(check bool) "headers non-object rejected" true
    (Result.is_error (parse_embedding_headers_input "[]"))

let test_header_validation () =
  List.iter (fun name ->
      let raw = Yojson.Safe.to_string (`Assoc [name, `String "value"]) in
      Alcotest.(check bool) "original CLI name validated" true
        (Result.is_error (Par_code_config.parse_embedding_headers raw));
      Alcotest.(check bool) "original wizard name validated" true
        (Result.is_error (Par_code_config_wizard.parse_embedding_headers_input raw));
      Alcotest.(check int) "manual config discards invalid name" 0
        (List.length (Par_code_config.safe_header_pairs [name, "value"])))
    ["X-Test\t"; "\rX-Test"; "X-Test\n"];
  Alcotest.(check (result unit string)) "plain headers pass"
    (Ok ())
    (Par_code_config.validate_header_pairs
       [ ("X-Test", "value"); ("X-Other", "v2") ]);
  Alcotest.(check bool) "CRLF in a value is rejected" true
    (Result.is_error
       (Par_code_config.validate_header_pairs
          [ ("X-Test", "value\r\nX-Injected: injected") ]));
  Alcotest.(check bool) "CRLF in a name is rejected" true
    (Result.is_error
       (Par_code_config.validate_header_pairs
          [ ("X-Test\r\nX-Injected", "value") ]));
  Alcotest.(check bool) "NUL in a value is rejected" true
    (Result.is_error
       (Par_code_config.validate_header_pairs [ ("X-Test", "a\000b") ]));
  Alcotest.(check bool) "empty name is rejected" true
    (Result.is_error
       (Par_code_config.validate_header_pairs [ ("  ", "value") ]));
  Alcotest.(check (list (pair string string)))
    "safe pairs trim names and drop unsafe ones"
    [ ("X-Test", "value") ]
    (Par_code_config.safe_header_pairs
       [ (" X-Test ", "value"); ("X-Bad", "a\r\nb"); ("", "value") ]);
  Alcotest.(check (result (option (list (pair string string))) string))
    "wizard rejects CRLF in a header value"
    (Error
       "value of header \"X-Test\" must not contain control characters")
    (Par_code_config_wizard.parse_embedding_headers_input
       {|{"X-Test":"value\r\nX-Injected: injected"}|})

let test_quota_fields_set_and_clear () =
  setup_test_home (fun _ ->
    let r = update_field ~field:"max_tokens_per_turn" ~value:"4096" in
    Alcotest.(check (option int)) "per-turn quota set" (Some 4096)
      r.max_tokens_per_turn;
    let r = update_field ~field:"max_total_tokens" ~value:"50000" in
    Alcotest.(check (option int)) "total quota set" (Some 50000)
      r.max_total_tokens;
    let r = update_field ~field:"max_tokens_per_turn" ~value:"none" in
    Alcotest.(check (option int)) "per-turn quota clear" None
      r.max_tokens_per_turn;
    let r = update_field ~field:"max_total_tokens" ~value:"" in
    Alcotest.(check (option int)) "total quota clear" None
      r.max_total_tokens)

let () =
  Alcotest.run "par_code_config"
    [ "mask_api_key", [
        Alcotest.test_case "short"     `Quick test_mask_short;
        Alcotest.test_case "empty"     `Quick test_mask_empty;
        Alcotest.test_case "exactly_4" `Quick test_mask_exactly_four;
        Alcotest.test_case "long"      `Quick test_mask_long;
        Alcotest.test_case "five"      `Quick test_mask_five;
        Alcotest.test_case "typical"   `Quick test_mask_typical;
        Alcotest.test_case "url"       `Quick test_mask_url;
      ];
      "filesystem", [
        Alcotest.test_case "dir_and_save_modes" `Quick test_config_dir_and_save_modes;
        Alcotest.test_case "int_float"          `Quick test_load_accepts_int_float;
        Alcotest.test_case "error_reported"     `Quick test_load_error_reported;
      ];
      "json_roundtrip", [
        Alcotest.test_case "roundtrip"          `Quick test_json_roundtrip;
        Alcotest.test_case "optional_missing"   `Quick test_json_optional_fields_missing;
        Alcotest.test_case "defaults_fallback"  `Quick test_json_defaults_fallback;
      ];
      "default_mode", [
        Alcotest.test_case "default_is_build"           `Quick test_default_mode_is_build;
        Alcotest.test_case "roundtrip_plan"             `Quick test_json_roundtrip_default_mode_plan;
        Alcotest.test_case "legacy_no_field"            `Quick test_json_legacy_no_default_mode;
        Alcotest.test_case "legacy_plan_value"          `Quick test_json_legacy_plan_value;
      ];
      "show", [
        Alcotest.test_case "output"              `Quick test_show_output;
        Alcotest.test_case "custom_system_prompt" `Quick test_show_custom_system_prompt;
        Alcotest.test_case "default_mode"        `Quick test_show_default_mode;
      ];
      "persistence_config", [
        Alcotest.test_case "db_uri_wins"       `Quick test_persistence_config_prefers_db_uri;
        Alcotest.test_case "default_home_path" `Quick test_persistence_config_defaults_to_home;
      ];
      "update_field", [
        Alcotest.test_case "string_provider"            `Quick test_update_string_provider;
        Alcotest.test_case "string_api_key"             `Quick test_update_string_api_key;
        Alcotest.test_case "mouse_drag"                  `Quick test_update_mouse_drag;
        Alcotest.test_case "optional_string_set"        `Quick test_update_optional_string_set;
        Alcotest.test_case "optional_string_empty"      `Quick test_update_optional_string_empty_clears;
        Alcotest.test_case "optional_string_none"       `Quick test_update_optional_string_none_clears;
        Alcotest.test_case "float_temperature"          `Quick test_update_float_temperature;
        Alcotest.test_case "optional_float_set"         `Quick test_update_optional_float_set;
        Alcotest.test_case "optional_float_clear"       `Quick test_update_optional_float_clear;
        Alcotest.test_case "int_max_iterations"         `Quick test_update_int_max_iterations;
        Alcotest.test_case "int_planner_max_iterations" `Quick test_update_int_planner_max_iterations;
        Alcotest.test_case "int_checkpoint_interval"    `Quick test_update_int_checkpoint_interval;
        Alcotest.test_case "int_context_budget"         `Quick test_update_int_context_budget;
        Alcotest.test_case "int_context_window"         `Quick test_update_int_context_window;
        Alcotest.test_case "optional_int_set"           `Quick test_update_optional_int_set;
        Alcotest.test_case "optional_int_clear"         `Quick test_update_optional_int_clear;
        Alcotest.test_case "bool_true"                  `Quick test_update_bool_true;
        Alcotest.test_case "bool_false"                 `Quick test_update_bool_false;
        Alcotest.test_case "bool_case_insensitive"      `Quick test_update_bool_case_insensitive;
        Alcotest.test_case "default_mode"               `Quick test_update_default_mode;
        Alcotest.test_case "persistence"                `Quick test_update_persistence;
        Alcotest.test_case "embedding_dimension"        `Quick test_update_embedding_dimension;
        Alcotest.test_case "embedding_dimension_auto"   `Quick
          test_embedding_dimension_auto_defaults_and_json;
        Alcotest.test_case "embedding_headers"           `Quick
          test_update_embedding_headers;
        Alcotest.test_case "embedding_secrets_masked"    `Quick
          test_show_masks_embedding_secrets;
        Alcotest.test_case "db_uri"                     `Quick test_update_db_uri;
        Alcotest.test_case "event_retention_days"       `Quick test_update_event_retention_days;
        Alcotest.test_case "tool_output"                `Quick test_update_tool_output;
        Alcotest.test_case "tool_output_defaults"       `Quick test_tool_output_defaults;
        Alcotest.test_case "embedding_base_url"         `Quick test_update_embedding_base_url;
        Alcotest.test_case "saves_to_disk"              `Quick test_update_saves_to_disk;
        Alcotest.test_case "unknown_field"              `Quick test_update_unknown_field;
        Alcotest.test_case "system_prompt_rejected"     `Quick test_update_system_prompt_rejected;
        Alcotest.test_case "invalid_float"              `Quick test_update_invalid_float;
        Alcotest.test_case "invalid_int"                `Quick test_update_invalid_int;
        Alcotest.test_case "max_iterations_zero"        `Quick test_update_max_iterations_zero;
        Alcotest.test_case "checkpoint_interval_zero"   `Quick test_update_checkpoint_interval_zero;
        Alcotest.test_case "context_budget_too_low"     `Quick test_update_context_budget_too_low;
        Alcotest.test_case "context_window_too_low"     `Quick test_update_context_window_too_low;
        Alcotest.test_case "max_tokens_zero"            `Quick test_update_max_tokens_zero;
        Alcotest.test_case "invalid_bool"               `Quick test_update_invalid_bool;
        Alcotest.test_case "invalid_default_mode"       `Quick test_update_invalid_default_mode;
        Alcotest.test_case "unknown_field_lists_all"    `Quick test_unknown_field_lists_all;
        Alcotest.test_case "system_prompt_exists"       `Quick test_system_prompt_exists;
      ];
      "goal_auto_chain", [
        Alcotest.test_case "default_is_true"            `Quick test_goal_auto_chain_default;
        Alcotest.test_case "roundtrip_true"             `Quick test_goal_auto_chain_roundtrip_true;
        Alcotest.test_case "roundtrip_false"            `Quick test_goal_auto_chain_roundtrip_false;
        Alcotest.test_case "absent_defaults_true"       `Quick test_goal_auto_chain_absent_defaults_true;
        Alcotest.test_case "update_field"               `Quick test_update_goal_auto_chain;
        Alcotest.test_case "show_output"                `Quick test_show_goal_auto_chain;
      ];
      "max_mode", [
        Alcotest.test_case "models_roundtrip"           `Quick test_models_roundtrip;
        Alcotest.test_case "defaults"                   `Quick test_max_mode_defaults;
        Alcotest.test_case "roundtrip"                  `Quick test_max_mode_roundtrip;
        Alcotest.test_case "absent_defaults"            `Quick test_max_mode_absent_defaults;
        Alcotest.test_case "update_field"               `Quick test_update_max_mode;
        Alcotest.test_case "update_candidates"          `Quick test_update_max_candidates;
        Alcotest.test_case "candidates_out_of_range"    `Quick test_update_max_candidates_out_of_range;
        Alcotest.test_case "show_output"                `Quick test_show_max_mode;
      ];
      "providers", [
        Alcotest.test_case "roundtrip"                `Quick test_providers_roundtrip;
        Alcotest.test_case "migration"                `Quick test_providers_migration;
        Alcotest.test_case "select_preset"            `Quick test_select_provider_preset;
        Alcotest.test_case "select_custom"            `Quick test_select_provider_custom;
        Alcotest.test_case "sync_roundtrip"           `Quick test_sync_active_roundtrip;
        Alcotest.test_case "profile_edit_wins"        `Quick test_profile_edit_survives_load;
        Alcotest.test_case "select_no_inherit"        `Quick test_select_provider_does_not_inherit;
        Alcotest.test_case "update_provider"          `Quick test_update_provider_field;
        Alcotest.test_case "update_api"               `Quick test_update_api_field;
        Alcotest.test_case "merge_provider"           `Quick test_merge_provider_uses_preset;
        Alcotest.test_case "model_config_for"         `Quick test_model_config_for_profile;
      ];
      "hard_limits", [
        Alcotest.test_case "budget roundtrip" `Quick
          test_hard_budget_config_roundtrip;
        Alcotest.test_case "embedding config and consent" `Quick
          test_embedding_config_and_consent;
      ];
      "wizard_helpers", [
        Alcotest.test_case "blank keeps, parse, fallback" `Quick
          test_wizard_keep_and_parse_helpers;
        Alcotest.test_case "header validation" `Quick
          test_header_validation;
        Alcotest.test_case "quota set and clear" `Quick
          test_quota_fields_set_and_clear;
      ];
      "connect", [
        Alcotest.test_case "upsert_activates"          `Quick test_upsert_profile_activates;
        Alcotest.test_case "use_switches"              `Quick test_use_profile_switches;
        Alcotest.test_case "remove_falls_back"         `Quick test_remove_profile_falls_back;
        Alcotest.test_case "summary_hides_advanced"    `Quick test_summary_hides_advanced;
        Alcotest.test_case "go_session_from_base"      `Quick test_go_session_from_base;
        Alcotest.test_case "go_session_existing"       `Quick test_go_session_from_existing_base;
        Alcotest.test_case "validate_profile"          `Quick test_validate_connect_profile;
        Alcotest.test_case "validate_connect_key"      `Quick test_validate_connect_key;
        Alcotest.test_case "model_cache"               `Quick test_model_cache_roundtrip;
        Alcotest.test_case "model_choices_merge"       `Quick test_model_choices_merge;
        Alcotest.test_case "connect default model"      `Quick test_connect_default_model;
        Alcotest.test_case "choices"                   `Quick test_connect_choices;
        Alcotest.test_case "local helpers"             `Quick test_local_model_discovery_helpers;
        Alcotest.test_case "cloud ordering"            `Quick test_cloud_provider_order;
        Alcotest.test_case "memory consent"            `Quick test_memory_consent_defaults_and_inheritance;
        Alcotest.test_case "loopback exact"             `Quick test_loopback_matching_is_exact;
        Alcotest.test_case "config errors"             `Quick test_config_errors_name_file_and_field;
      ];
    ]
