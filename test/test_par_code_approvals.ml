let test_add_load_roundtrip () =
  let orig = Sys.getcwd () in
  let tmp_dir = Filename.temp_file "approvals_test" "" in
  Sys.remove tmp_dir;
  Unix.mkdir tmp_dir 0o755;
  Unix.chdir tmp_dir;
  Par_code_approvals.add "pytest *";
  Par_code_approvals.add "npm test";
  let loaded = Par_code_approvals.load () in
  Alcotest.(check int) "two patterns" 2 (List.length loaded);
  Alcotest.(check (list string)) "patterns match"
    ["pytest *"; "npm test"] loaded;
  Par_code_approvals.add "pytest *";
  let loaded2 = Par_code_approvals.load () in
  Alcotest.(check int) "no duplicate" 2 (List.length loaded2);
  Unix.chdir orig

let test_load_missing_file () =
  let orig = Sys.getcwd () in
  let tmp_dir = Filename.temp_file "approvals_test" "" in
  Sys.remove tmp_dir;
  (try Unix.mkdir tmp_dir 0o755 with _ -> ());
  Unix.chdir tmp_dir;
  let loaded = Par_code_approvals.load () in
  Alcotest.(check int) "missing file returns empty" 0 (List.length loaded);
  Unix.chdir orig

let test_classify_in_project_relative () =
  match Par.Workspace.of_cwd () with
  | Error _ -> Alcotest.fail "of_cwd failed"
  | Ok ws ->
    let r = Par_code_approvals.classify ws ~argv:["ls"; "lib/foo.ml"] in
    Alcotest.(check bool) "relative path is In_project" true
      (r = Par_code_approvals.In_project)

let test_classify_in_project_no_paths () =
  match Par.Workspace.of_cwd () with
  | Error _ -> Alcotest.fail "of_cwd failed"
  | Ok ws ->
    let r = Par_code_approvals.classify ws ~argv:["pytest"; "-q"] in
    Alcotest.(check bool) "no paths is In_project" true
      (r = Par_code_approvals.In_project)

let test_classify_dev_null_is_in_project () =
  match Par.Workspace.of_cwd () with
  | Error _ -> Alcotest.fail "of_cwd failed"
  | Ok ws ->
    let r =
      Par_code_approvals.classify ws
        ~argv:["bash"; "-lc"; "find . -name '*.ml' 2>/dev/null | head -20"]
    in
    Alcotest.(check bool) "/dev/null does not make a command external" true
      (r = Par_code_approvals.In_project)

let test_classify_external_path () =
  match Par.Workspace.of_cwd () with
  | Error _ -> Alcotest.fail "of_cwd failed"
  | Ok ws ->
    let r = Par_code_approvals.classify ws ~argv:["ls"; "/tmp/definitely-outside-par-code-xyz"] in
    (match r with
     | Par_code_approvals.External_path ps ->
       Alcotest.(check int) "one external path" 1 (List.length ps)
     | other ->
       Alcotest.fail (Printf.sprintf "expected External_path, got %s"
         (match other with In_project -> "In_project" | Unknown -> "Unknown" | Sensitive _ -> "Sensitive" | External_path _ -> "External_path")))

let test_classify_sensitive () =
  (* /etc/passwd is External_path when workspace is CWD (not under root).
     To test Sensitive: use a workspace rooted at HOME; $HOME/.ssh/test
     IS under root AND hits the sensitive prefix → Permission_denied. *)
  let home = try Sys.getenv "HOME" with Not_found -> "/" in
  match Par.Workspace.of_dir home with
  | Error _ -> Alcotest.fail "of_dir HOME failed"
  | Ok ws ->
    let ssh_path = Filename.concat (Filename.concat home ".ssh") "test_key" in
    let r = Par_code_approvals.classify ws ~argv:["cat"; ssh_path] in
    (match r with
     | Par_code_approvals.Sensitive ps ->
       Alcotest.(check int) "one sensitive path" 1 (List.length ps)
     | other ->
       Alcotest.fail (Printf.sprintf "expected Sensitive for %s, got %s" ssh_path
         (match other with In_project -> "In_project" | Unknown -> "Unknown" | Sensitive _ -> "Sensitive" | External_path _ -> "External_path")))

let test_classify_etc_external () =
  match Par.Workspace.of_cwd () with
  | Error _ -> Alcotest.fail "of_cwd failed"
  | Ok ws ->
    let r = Par_code_approvals.classify ws ~argv:["cat"; "/etc/passwd"] in
    (match r with
     | Par_code_approvals.External_path ps ->
       Alcotest.(check int) "one external path" 1 (List.length ps)
     | other ->
       Alcotest.fail (Printf.sprintf "expected External_path, got %s"
         (match other with In_project -> "In_project" | Unknown -> "Unknown" | Sensitive _ -> "Sensitive" | External_path _ -> "External_path")))

let test_classify_delete_command () =
  match Par.Workspace.of_cwd () with
  | Error _ -> Alcotest.fail "of_cwd failed"
  | Ok ws ->
    let r = Par_code_approvals.classify ws ~argv:["rm"; "-rf"; "lib/"] in
    (match r with
     | Par_code_approvals.External_path ps ->
       Alcotest.(check string) "argv0 as path" "rm" (List.hd ps)
     | other ->
       Alcotest.fail (Printf.sprintf "expected External_path for rm, got %s"
         (match other with In_project -> "In_project" | Unknown -> "Unknown" | Sensitive _ -> "Sensitive" | External_path _ -> "External_path")))

let test_classify_dotdot_unknown () =
  match Par.Workspace.of_cwd () with
  | Error _ -> Alcotest.fail "of_cwd failed"
  | Ok ws ->
    let r = Par_code_approvals.classify ws ~argv:["cat"; "../outside"] in
    Alcotest.(check bool) ".. path is Unknown" true
      (r = Par_code_approvals.Unknown)

let test_classify_flag_value_external () =
  match Par.Workspace.of_cwd () with
  | Error _ -> Alcotest.fail "of_cwd failed"
  | Ok ws ->
    let r =
      Par_code_approvals.classify ws
        ~argv:["git"; "log"; "--output=/tmp/par-approvals-outside-xyz"]
    in
    (match r with
     | Par_code_approvals.External_path ps ->
       Alcotest.(check bool) "flag value is external" true
         (List.exists (fun p -> p = "/tmp/par-approvals-outside-xyz") ps)
     | other ->
       Alcotest.fail
         (Printf.sprintf "expected External_path, got %s"
            (match other with
             | In_project -> "In_project"
             | Unknown -> "Unknown"
             | Sensitive _ -> "Sensitive"
             | External_path _ -> "External_path")))

let test_classify_unresolved_shell_meta () =
  match Par.Workspace.of_cwd () with
  | Error _ -> Alcotest.fail "of_cwd failed"
  | Ok ws ->
    let r =
      Par_code_approvals.classify ws ~argv:["cat"; "$HOME/.ssh/id_rsa"]
    in
    Alcotest.(check bool) "unexpanded token is Unknown" true
      (r = Par_code_approvals.Unknown)

let test_classify_sensitive_bare_names () =
  match Par.Workspace.of_cwd () with
  | Error _ -> Alcotest.fail "of_cwd failed"
  | Ok ws ->
    List.iter
      (fun name ->
         match Par_code_approvals.classify ws ~argv:["cat"; name] with
         | Par_code_approvals.Sensitive _ -> ()
         | _ ->
           Alcotest.fail (Printf.sprintf "%s should be Sensitive" name))
      [ "id_rsa"; "id_ed25519"; "server.pem"; "deploy.key"; "vault.kdbx";
        ".env" ]

let test_classify_sensitive_name () =
  match Par.Workspace.of_cwd () with
  | Error _ -> Alcotest.fail "of_cwd failed"
  | Ok ws ->
    let r = Par_code_approvals.classify ws ~argv:["cat"; ".env"] in
    (match r with
     | Par_code_approvals.Sensitive ps ->
       Alcotest.(check string) "dotenv is sensitive" ".env" (List.hd ps)
     | other ->
       Alcotest.fail
         (Printf.sprintf "expected Sensitive, got %s"
            (match other with
             | In_project -> "In_project"
             | Unknown -> "Unknown"
             | Sensitive _ -> "Sensitive"
             | External_path _ -> "External_path")))

let screen_workspace () =
  match Par.Workspace.of_cwd () with
  | Ok ws -> ws
  | Error _ -> Alcotest.fail "of_cwd failed"

let screen ?(mode = `Ask) ?(patterns = []) ?(has_git_root = true)
    ?(force_ask = false) argv =
  Par_code_approvals.screen_command ~mode ~patterns ~has_git_root ~force_ask
    ~argv ~full_cmd:(String.concat " " argv)
    ~workspace:(Some (screen_workspace ()))

let is_allow = function
  | Par_code_approvals.Allow -> true
  | Par_code_approvals.Ask _ -> false

let test_screen_allows_in_project () =
  List.iter
    (fun argv ->
       Alcotest.(check bool) ("allow " ^ String.concat " " argv) true
         (is_allow (screen argv)))
    [ [ "pwd" ];
      [ "cat"; "README.md" ];
      [ "cat"; "lib/par_code_approvals.ml" ];
      [ "git"; "status" ];
      [ "find"; "."; "-name"; "*.ml" ];
      [ "ls"; "-la" ] ]

let test_screen_asks_for_unsafe_commands () =
  List.iter
    (fun argv ->
       Alcotest.(check bool) ("ask " ^ String.concat " " argv) false
         (is_allow (screen argv)))
    [ [ "cat"; "/etc/passwd" ];
      [ "cat"; ".env" ];
      [ "cat"; "id_rsa" ];
      [ "cat"; "server.pem" ];
      [ "cat"; "deploy.key" ];
      [ "cat"; "~/.ssh/id_rsa" ];
      [ "env" ];
      [ "find"; "."; "-exec"; "rm"; "-rf"; "{}"; ";" ];
      [ "sh"; "-c"; "echo hi" ];
      [ "python"; "-c"; "print(1)" ];
      [ "git"; "diff"; "--no-index"; "/etc/passwd"; "x" ];
      [ "git"; "log"; "--output=/tmp/par-approvals-outside-xyz" ];
      [ "git"; "push" ];
      [ "rm"; "foo" ];
      [ "make" ] ]

let test_screen_auto_project () =
  Alcotest.(check bool) "auto_project allows project build" true
    (is_allow (screen ~mode:`Auto_project [ "make" ]));
  Alcotest.(check bool) "auto_project allows in-project read" true
    (is_allow (screen ~mode:`Auto_project [ "cat"; "README.md" ]));
  Alcotest.(check bool) "auto_project asks for env" false
    (is_allow (screen ~mode:`Auto_project [ "env" ]));
  Alcotest.(check bool) "auto_project asks for shell -c" false
    (is_allow (screen ~mode:`Auto_project [ "sh"; "-c"; "echo hi" ]));
  Alcotest.(check bool) "auto_project without git asks" false
    (is_allow (screen ~mode:`Auto_project ~has_git_root:false [ "pwd" ]))

let test_screen_force_ask () =
  Alcotest.(check bool) "force_ask overrides in-project" false
    (is_allow (screen ~force_ask:true [ "pwd" ]));
  Alcotest.(check bool) "force_ask overrides always" false
    (is_allow (screen ~mode:`Always ~force_ask:true [ "pwd" ]))

let test_screen_always () =
  Alcotest.(check bool) "always allows external read" true
    (is_allow (screen ~mode:`Always [ "cat"; "/etc/passwd" ]))

let test_screen_patterns () =
  let exact = [ "cat"; "/etc/passwd" ] in
  Alcotest.(check bool) "exact approval allows" true
    (is_allow (screen ~patterns:[ String.concat " " exact ] exact));
  Alcotest.(check bool) "legacy wildcard is ignored" false
    (is_allow (screen ~patterns:[ "cat *" ] [ "cat"; "/etc/passwd" ]));
  Alcotest.(check bool) "prefix pattern is not honored" false
    (is_allow (screen ~patterns:[ "cat" ] [ "cat"; "/etc/passwd" ]))

let () =
  let open Alcotest in
  run "Approvals" [
    "store", [
      test_case "add+load roundtrip" `Quick test_add_load_roundtrip;
      test_case "missing file"       `Quick test_load_missing_file;
    ];
    "classify", [
      test_case "in_project relative" `Quick test_classify_in_project_relative;
      test_case "in_project no paths" `Quick test_classify_in_project_no_paths;
      test_case "dev_null in_project" `Quick test_classify_dev_null_is_in_project;
      test_case "external path"       `Quick test_classify_external_path;
      test_case "sensitive"           `Quick test_classify_sensitive;
      test_case "etc external"        `Quick test_classify_etc_external;
      test_case "delete command"      `Quick test_classify_delete_command;
      test_case "dotdot unknown"      `Quick test_classify_dotdot_unknown;
      test_case "flag value external" `Quick test_classify_flag_value_external;
      test_case "unresolved shell"    `Quick test_classify_unresolved_shell_meta;
      test_case "sensitive name"      `Quick test_classify_sensitive_name;
      test_case "sensitive bare names" `Quick test_classify_sensitive_bare_names;
    ];
    "screen", [
      test_case "allows in project"  `Quick test_screen_allows_in_project;
      test_case "asks for unsafe"    `Quick test_screen_asks_for_unsafe_commands;
      test_case "auto_project"       `Quick test_screen_auto_project;
      test_case "always"             `Quick test_screen_always;
      test_case "force_ask"          `Quick test_screen_force_ask;
      test_case "patterns"           `Quick test_screen_patterns;
    ];
  ]
