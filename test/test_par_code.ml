let test_version () =
  Alcotest.(check string) "version is 0.18.10" "0.18.10" Par_code_version.version

let test_version_info_prefix () =
  Alcotest.(check bool) "version_info starts with 'par '"
    true (Astring.String.is_prefix ~affix:"par " Par_code_version.version_info)

let test_config_paths () =
  let path = Par_code_config.config_path () in
  let dir = Par_code_config.config_dir () in
  let db = Par_code_config.db_path () in
  Alcotest.(check bool) "config dir is ~/.par"
    true (Astring.String.is_infix ~affix:".par" dir);
  Alcotest.(check bool) "config path ends with .par/config.json"
    true (Astring.String.is_infix ~affix:".par/config.json" path);
  Alcotest.(check bool) "db path ends with par.db"
    true (Astring.String.is_suffix ~affix:"par.db" db);
  Alcotest.(check bool) "config dir is not the old ~/.par-code"
    false (Astring.String.is_infix ~affix:".par-code" dir)

let test_agent_id () =
  Alcotest.(check string) "agent_id is par" "par" Par_code_setup.agent_id

let test_config_roundtrip () =
  let cfg : Par_code_config.config =
    { Par_code_config.default with
      provider = "ollama";
      api_key = "sk-test-123";
      api_base = Some "http://localhost:11434/v1";
      model = "llama3";
      temperature = 0.5;
      max_iterations = 25; }
  in
  let json = Par_code_config.to_json cfg in
  match Par_code_config.of_json json with
  | Error e -> Alcotest.fail e
  | Ok cfg' ->
    Alcotest.(check string) "provider roundtrip" cfg.provider cfg'.provider;
    Alcotest.(check string) "api_key roundtrip" cfg.api_key cfg'.api_key;
    Alcotest.(check string) "model roundtrip" cfg.model cfg'.model;
    Alcotest.(check (float 0.01)) "temperature roundtrip" cfg.temperature cfg'.temperature;
    Alcotest.(check int) "max_iterations roundtrip" cfg.max_iterations cfg'.max_iterations;
    Alcotest.(check (option string)) "api_base roundtrip" cfg.api_base cfg'.api_base

let test_mask_api_key () =
  Alcotest.(check string) "short key" "****"
    (Par_code_config.mask_api_key "abcd");
  Alcotest.(check string) "medium key" "a****f"
    (Par_code_config.mask_api_key "abcdef");
  Alcotest.(check string) "long key" "sk-t****1234"
    (Par_code_config.mask_api_key "sk-test-1234")

let test_version_compare () =
  let newer ~latest ~current =
    Par_code_upgrade.is_newer ~latest ~current
  in
  Alcotest.(check bool) "0.15.1 > 0.15.0" true (newer ~latest:"v0.15.1" ~current:"0.15.0");
  Alcotest.(check bool) "0.10.0 < 0.15.0" false (newer ~latest:"v0.10.0" ~current:"0.15.0");
  Alcotest.(check bool) "0.13.0 < 0.15.0" false (newer ~latest:"0.13.0" ~current:"0.15.0");
  Alcotest.(check bool) "equal is not newer" false (newer ~latest:"v0.15.0" ~current:"0.15.0");
  Alcotest.(check bool) "pre-release suffix ignored" false
    (newer ~latest:"v0.15.0-beta.1" ~current:"0.15.0")

let test_upgrade_decision () =
  let decide ~current ~resolved ~explicit =
    Par_code_upgrade.decide_upgrade ~current ~resolved ~explicit
  in
  Alcotest.(check bool) "same version is a no-op" true
    (decide ~current:"0.15.7" ~resolved:"v0.15.7" ~explicit:false
     = Par_code_upgrade.Already_current);
  Alcotest.(check bool) "explicit --to the current version is still a no-op" true
    (decide ~current:"0.15.7" ~resolved:"0.15.7" ~explicit:true
     = Par_code_upgrade.Already_current);
  Alcotest.(check bool) "newer release upgrades" true
    (decide ~current:"0.15.7" ~resolved:"v0.15.8" ~explicit:false
     = Par_code_upgrade.Newer_available "v0.15.8");
  Alcotest.(check bool) "older release downgrades only when explicit" true
    (decide ~current:"0.15.7" ~resolved:"v0.15.6" ~explicit:true
     = Par_code_upgrade.Downgrade "v0.15.6");
  Alcotest.(check bool) "a newer local build is never replaced by an older release" true
    (decide ~current:"0.16.0" ~resolved:"v0.15.7" ~explicit:false
     = Par_code_upgrade.Current_is_ahead)

let test_banner_version () =
  Alcotest.(check (option string)) "plain banner" (Some "0.18.1")
    (Par_code_upgrade.banner_version "par 0.18.1");
  Alcotest.(check (option string)) "first line wins" (Some "0.18.1")
    (Par_code_upgrade.banner_version "par 0.18.1 (build abc)\nextra");
  Alcotest.(check (option string)) "not a par banner" None
    (Par_code_upgrade.banner_version "not par");
  Alcotest.(check (option string)) "empty output" None
    (Par_code_upgrade.banner_version "")

let test_par_requirement () =
  Alcotest.(check (option string)) "pinned floor"
    (Some "0.18.1-beta.20261201")
    (Par_code_upgrade.par_requirement
       "(lang dune 3.17)\n(par (>= 0.18.1-beta.20261201))\n");
  Alcotest.(check (option string)) "missing" None
    (Par_code_upgrade.par_requirement "(lang dune 3.17)\n")

let () =
  Alcotest.run "par"
    [ "version", [ Alcotest.test_case "version" `Quick test_version;
                   Alcotest.test_case "version_info prefix" `Quick test_version_info_prefix;
                   Alcotest.test_case "compare" `Quick test_version_compare;
                   Alcotest.test_case "upgrade decision" `Quick test_upgrade_decision;
                   Alcotest.test_case "banner version" `Quick test_banner_version;
                   Alcotest.test_case "par requirement" `Quick test_par_requirement ];
      "identity", [ Alcotest.test_case "agent_id" `Quick test_agent_id ];
      "config", [ Alcotest.test_case "paths are ~/.par" `Quick test_config_paths;
                  Alcotest.test_case "JSON round-trip" `Quick test_config_roundtrip;
                  Alcotest.test_case "api key mask" `Quick test_mask_api_key ] ]
