let test_version () =
  Alcotest.(check string) "version is 0.20.4" "0.20.4" Par_code_version.version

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
  Alcotest.(check string) "medium key" "****"
    (Par_code_config.mask_api_key "abcdef");
  Alcotest.(check string) "long key" "****"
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

let test_platform_for_uname () =
  Alcotest.(check bool) "darwin arm64"
    true
    (Par_code_upgrade.platform_for_uname "Darwin" "arm64"
     = Ok ("darwin-arm64", "zip"));
  Alcotest.(check bool) "darwin x64"
    true
    (Par_code_upgrade.platform_for_uname "Darwin" "x86_64"
     = Ok ("darwin-x64", "zip"));
  Alcotest.(check bool) "linux arm64"
    true
    (Par_code_upgrade.platform_for_uname "Linux" "aarch64"
     = Ok ("linux-arm64", "tar.gz"));
  Alcotest.(check bool) "unknown is rejected"
    true
    (match Par_code_upgrade.platform_for_uname "Plan9" "mips" with
     | Error (`Download_failed _) -> true
     | Ok _ -> false)

let test_par_requirement () =
  Alcotest.(check (option string)) "pinned floor"
    (Some "0.18.2-beta.20261212")
    (Par_code_upgrade.par_requirement
       "(lang dune 3.17)\n(par (>= 0.18.2-beta.20261212))\n");
  Alcotest.(check (option string)) "missing" None
    (Par_code_upgrade.par_requirement "(lang dune 3.17)\n")

(* v0.18.11 (#47 #48): upgrade payload transaction, uninstall list, and the
   one comparison behind [--check]. *)
let check_report_newer () =
  let lines, code =
    Par_code_upgrade.check_report ~current:"0.18.10" ~latest:"v0.18.11"
  in
  Alcotest.(check int) "newer exits 1" 1 code;
  Alcotest.(check bool) "newer names latest" true
    (List.exists (fun l -> Astring.String.is_infix ~affix:"v0.18.11" l) lines)

let check_report_older () =
  let lines, code =
    Par_code_upgrade.check_report ~current:"0.18.10" ~latest:"v0.18.6"
  in
  Alcotest.(check int) "older exits 0" 0 code;
  Alcotest.(check bool) "older says installed is newer" true
    (List.exists (fun l -> Astring.String.is_infix ~affix:"installed is newer" l)
       lines);
  Alcotest.(check bool) "older is not called latest" false
    (List.exists (fun l -> Astring.String.is_prefix ~affix:"latest:" l) lines)

let check_report_same () =
  let _, code =
    Par_code_upgrade.check_report ~current:"0.18.10" ~latest:"v0.18.10"
  in
  Alcotest.(check int) "same exits 0" 0 code

let with_temp_dir f =
  let path = Filename.temp_file "par-pkg-" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  Fun.protect ~finally:(fun () ->
      let rec rm p =
        if Sys.is_directory p then begin
          Array.iter (fun e -> rm (Filename.concat p e)) (Sys.readdir p);
          Unix.rmdir p
        end else if Sys.file_exists p then Sys.remove p
      in
      try rm path with _ -> ())
    (fun () -> f path)

let write_file path content =
  let oc = open_out_bin path in
  output_string oc content;
  close_out oc

let read_file path =
  let ic = open_in_bin path in
  let s = really_input_string ic (in_channel_length ic) in
  close_in ic;
  s

let pkg_fixture root =
  let staging = Filename.concat root "staging" in
  let bin = Filename.concat root "bin" in
  Unix.mkdir staging 0o700;
  Unix.mkdir bin 0o700;
  write_file (Filename.concat staging "par") "new-par";
  write_file (Filename.concat staging "libsqlite3.so.0") "new-sqlite";
  write_file (Filename.concat staging "libgmp.so.10") "new-gmp";
  write_file (Filename.concat staging "vec0.so") "new-vec0";
  write_file (Filename.concat bin "par") "old-par";
  write_file (Filename.concat bin "libsqlite3.so.0") "old-sqlite";
  write_file (Filename.concat bin "libgmp.so.10") "old-gmp";
  write_file (Filename.concat bin "vec0.so") "old-vec0";
  (staging, bin)

let package_plan ~staging ~bin =
  match Par_code_upgrade.package_files ~staging with
  | None -> Alcotest.fail "fixture has no par binary"
  | Some (main, libs) ->
    (main, Filename.concat bin "par")
    :: List.map (fun p -> (p, Filename.concat bin (Filename.basename p))) libs

let test_package_success () =
  with_temp_dir (fun root ->
      let staging, bin = pkg_fixture root in
      let files = package_plan ~staging ~bin in
      Alcotest.(check int) "binary plus three libraries" 4 (List.length files);
      match Par_code_upgrade.install_files_core ~files ~smoke:(fun () -> Ok ()) with
      | Error (`Rename_failed m) -> Alcotest.fail m
      | Error (`Smoke_test_failed m) -> Alcotest.fail m
      | Ok () ->
        Alcotest.(check string) "binary replaced" "new-par"
          (read_file (Filename.concat bin "par"));
        Alcotest.(check string) "sqlite replaced" "new-sqlite"
          (read_file (Filename.concat bin "libsqlite3.so.0"));
        Alcotest.(check string) "gmp replaced" "new-gmp"
          (read_file (Filename.concat bin "libgmp.so.10"));
        Alcotest.(check string) "vec0 replaced" "new-vec0"
          (read_file (Filename.concat bin "vec0.so"));
        Alcotest.(check bool) "no backup left behind" false
          (Sys.file_exists (Filename.concat bin "par.old")))

let test_package_rollback () =
  with_temp_dir (fun root ->
      let staging, bin = pkg_fixture root in
      let files = package_plan ~staging ~bin in
      (match
         Par_code_upgrade.install_files_core ~files
           ~smoke:(fun () -> Error "version mismatch")
       with
       | Error (`Smoke_test_failed m) ->
         Alcotest.(check string) "smoke reason kept" "version mismatch" m
       | Ok () -> Alcotest.fail "a failed smoke test must not succeed"
       | Error (`Rename_failed m) -> Alcotest.fail m);
      Alcotest.(check string) "binary rolled back" "old-par"
        (read_file (Filename.concat bin "par"));
      Alcotest.(check string) "sqlite rolled back" "old-sqlite"
        (read_file (Filename.concat bin "libsqlite3.so.0"));
      Alcotest.(check string) "gmp rolled back" "old-gmp"
        (read_file (Filename.concat bin "libgmp.so.10"));
      Alcotest.(check string) "vec0 rolled back" "old-vec0"
        (read_file (Filename.concat bin "vec0.so"));
      Alcotest.(check bool) "no backup left behind" false
        (Sys.file_exists (Filename.concat bin "libgmp.so.10.old")))

let test_package_rollback_failure_keeps_backup () =
  with_temp_dir (fun root ->
      let staging, bin = pkg_fixture root in
      let files = package_plan ~staging ~bin in
      let par = Filename.concat bin "par" in
      (match
         Par_code_upgrade.install_files_core ~files
           ~smoke:(fun () ->
             (try Sys.remove par with _ -> ());
             Unix.mkdir par 0o700;
             write_file (Filename.concat par "blocker") "x";
             Error "force rollback failure")
       with
       | Error (`Smoke_test_failed _) -> ()
       | Error (`Rename_failed m) -> Alcotest.fail m
       | Ok () -> Alcotest.fail "a failed smoke test must not succeed");
      Alcotest.(check bool) "old binary kept when restore cannot rename" true
        (Sys.file_exists (par ^ ".old"));
      Alcotest.(check string) "old content is intact" "old-par"
        (read_file (par ^ ".old"));
      Alcotest.(check bool) "failed destination is still a directory" true
        (Sys.is_directory par))

let test_verify_sha256 () =
  let expected =
    "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
  in
  Alcotest.(check bool) "known digest matches" true
    (Par_code_upgrade.verify_sha256 ~expected "hello");
  Alcotest.(check bool) "wrong digest is rejected" false
    (Par_code_upgrade.verify_sha256 ~expected "hello!");
  Alcotest.(check bool) "sha256sum filename form is accepted" true
    (Par_code_upgrade.verify_sha256
       ~expected:(expected ^ "  par-v0.18.13.tar.gz") "hello")

let test_installed_files () =
  with_temp_dir (fun bin ->
      write_file (Filename.concat bin "par") "p";
      write_file (Filename.concat bin "libsqlite3.so.0") "s";
      write_file (Filename.concat bin "libgmp.10.dylib") "g";
      write_file (Filename.concat bin "vec0.so") "v";
      write_file (Filename.concat bin "notes.txt") "n";
      let files = Par_code_upgrade.installed_files ~bin_dir:bin in
      Alcotest.(check (list string)) "par and bundled libraries only"
        [ Filename.concat bin "par"; Filename.concat bin "libgmp.10.dylib";
          Filename.concat bin "libsqlite3.so.0"; Filename.concat bin "vec0.so" ]
        files)

let test_resolve_bin_path () =
  with_temp_dir (fun root ->
      let real = Filename.concat root "real-par" in
      write_file real "x";
      (* macOS exposes /var as a symlink to /private/var; [resolve_bin_path]
         canonicalizes the target, so compare against the real path too. *)
      let real = try Unix.realpath real with _ -> real in
      let link = Filename.concat root "par" in
      Unix.symlink "real-par" link;
      Alcotest.(check string)
        "relative symlink resolves next to the link, not the cwd" real
        (Par_code_upgrade.resolve_bin_path ~executable:link);
      let sub = Filename.concat root "bin" in
      Unix.mkdir sub 0o700;
      let up = Filename.concat sub "par" in
      Unix.symlink "../real-par" up;
      Alcotest.(check string) "parent-relative symlink resolves" real
        (Par_code_upgrade.resolve_bin_path ~executable:up);
      Alcotest.(check string) "plain executable stays absolute" real
        (Par_code_upgrade.resolve_bin_path ~executable:real))

let test_normalize_target () =
  Alcotest.(check string) "bare version gets v" "v0.18.13"
    (Par_code_upgrade.normalize_target "0.18.13");
  Alcotest.(check string) "tagged version unchanged" "v0.18.13"
    (Par_code_upgrade.normalize_target "v0.18.13")

let () =
  Alcotest.run "par"
    [ "version", [ Alcotest.test_case "version" `Quick test_version;
                   Alcotest.test_case "version_info prefix" `Quick test_version_info_prefix;
                   Alcotest.test_case "compare" `Quick test_version_compare;
                   Alcotest.test_case "upgrade decision" `Quick test_upgrade_decision;
                   Alcotest.test_case "banner version" `Quick test_banner_version;
                   Alcotest.test_case "platform mapping" `Quick test_platform_for_uname;
                   Alcotest.test_case "par requirement" `Quick test_par_requirement ];
      "identity", [ Alcotest.test_case "agent_id" `Quick test_agent_id;
                    Alcotest.test_case "check newer" `Quick check_report_newer;
                    Alcotest.test_case "check older" `Quick check_report_older;
                    Alcotest.test_case "check same" `Quick check_report_same;
                    Alcotest.test_case "package install" `Quick test_package_success;
                    Alcotest.test_case "package rollback" `Quick test_package_rollback;
                    Alcotest.test_case "rollback failure keeps backup" `Quick
                      test_package_rollback_failure_keeps_backup;
                    Alcotest.test_case "source checksum" `Quick test_verify_sha256;
                    Alcotest.test_case "installed files" `Quick test_installed_files;
                    Alcotest.test_case "symlink path" `Quick test_resolve_bin_path;
                    Alcotest.test_case "target normalization" `Quick test_normalize_target ];
      "config", [ Alcotest.test_case "paths are ~/.par" `Quick test_config_paths;
                  Alcotest.test_case "JSON round-trip" `Quick test_config_roundtrip;
                  Alcotest.test_case "api key mask" `Quick test_mask_api_key ] ]
