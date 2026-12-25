let rec rm_rf path =
  try
    match (Unix.lstat path).Unix.st_kind with
    | Unix.S_DIR ->
      Sys.readdir path
      |> Array.iter (fun n -> rm_rf (Filename.concat path n));
      Unix.rmdir path
    | _ -> Unix.unlink path
  with Unix.Unix_error (Unix.ENOENT, _, _) -> ()

let with_temp_dir f =
  let dir = Filename.temp_file "par_approvals_" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)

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

let test_classify_bare_symlink_outside () =
  with_temp_dir (fun root ->
      let ws_dir = Filename.concat root "ws" in
      let outside = Filename.concat root "outside" in
      Unix.mkdir ws_dir 0o700;
      Unix.mkdir outside 0o700;
      let secret = Filename.concat outside "secret.txt" in
      let oc = open_out secret in
      output_string oc "SECRET";
      close_out oc;
      Unix.symlink secret (Filename.concat ws_dir "leak");
      let old = Sys.getcwd () in
      Fun.protect
        ~finally:(fun () -> Sys.chdir old)
        (fun () ->
           Sys.chdir ws_dir;
           let ws =
             match Par.Workspace.of_dir ws_dir with
             | Ok ws -> ws
             | Error _ -> Alcotest.fail "workspace construction failed"
           in
           (match Par_code_approvals.classify ws ~argv:[ "cat"; "leak" ] with
            | Par_code_approvals.In_project ->
              Alcotest.fail "bare symlink to outside file must not be In_project"
            | External_path _ | Sensitive _ | Unknown -> ());
           Alcotest.(check bool) "screen asks for bare symlink" false
             (is_allow (screen [ "cat"; "leak" ]))))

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
      [ "git"; "branch"; "new-branch" ];
      [ "git"; "tag"; "v1.0" ];
      [ "find"; "."; "-fprint"; "created.txt" ];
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

let test_routine_commands () =
  List.iter (fun argv ->
    Alcotest.(check bool) (String.concat " " argv) false
      (is_allow (screen ~mode:`Auto_project argv)))
    [["make"; "deploy"]; ["make"; "test"; "clean"]; ["npm"; "publish"];
     ["git"; "push"]; ["touch"; "local"]; ["dune"; "clean"];
     ["dune"; "build"; "--root"; "../other"]; ["unknown"]; ["rm"; "a"]];
  List.iter (fun argv ->
    Alcotest.(check bool) (String.concat " " argv) true
      (is_allow (screen ~mode:`Auto_project argv)))
    [["make"; "test"]; ["dune"; "runtest"]; ["cargo"; "check"]]

let test_verify_shell () =
  let verify = Par_code_command_review.verification_argv in
  Alcotest.(check (list string)) "test" ["make"; "test"] (verify "make test");
  List.iter (fun cmd ->
    Alcotest.(check (list string)) cmd [] (verify cmd))
    ["make test && echo yes"; "make test\nmake clean"; "make test >log";
     "make test # foo"; "make test;"; "make $target"; "ls"]

let test_ordinary_targets () =
  with_temp_dir (fun root ->
    let ws = Result.get_ok (Par.Workspace.of_dir root) in
    let safe = Par_code_approvals.ordinary_target ws in
    let file = Filename.concat root ".env" in
    Out_channel.with_open_text file (fun oc -> output_string oc "test");
    Unix.symlink file (Filename.concat root "alias");
    Alcotest.(check bool) "new project file" true (safe "./file.ml");
    List.iter (fun name -> Alcotest.(check bool) name false (safe name))
      [""; "../other"; ".env"; ".env.staging"; ".par/permissions.json";
       ".git/config"; "secrets.key"; "alias"; "/etc/hosts"])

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

let test_command_may_write () =
  let write = [
    [ "sh"; "-c"; "echo hi" ];
    [ "python"; "script.py" ];
    [ "find"; "."; "-fprint"; "out.txt" ];
    [ "find"; "."; "-exec"; "rm"; "{}"; ";" ];
    [ "git"; "branch"; "new-branch" ];
    [ "git"; "tag"; "v1" ];
    [ "git"; "push" ];
    [ "git"; "diff"; "--output=/tmp/x" ];
    [ "rm"; "file.txt" ];
    [ "make" ];
    [ "cat"; "$(rm x)" ];
  ] in
  let read_only = [
    [ "cat"; "/etc/hosts" ];
    [ "env" ];
    [ "ps" ];
    [ "git"; "status" ];
    [ "git"; "diff"; "--stat" ];
    [ "find"; "."; "-name"; "*.ml" ];
    [ "pwd" ];
  ] in
  List.iter
    (fun argv ->
       Alcotest.(check bool) ("may write " ^ String.concat " " argv) true
         (Par_code_approvals.command_may_write argv))
    write;
  List.iter
    (fun argv ->
       Alcotest.(check bool) ("read-only " ^ String.concat " " argv) false
         (Par_code_approvals.command_may_write argv))
    read_only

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
      test_case "bare symlink outside" `Quick test_classify_bare_symlink_outside;
    ];
    "screen", [
      test_case "allows in project"  `Quick test_screen_allows_in_project;
      test_case "asks for unsafe"    `Quick test_screen_asks_for_unsafe_commands;
      test_case "routine commands" `Quick test_routine_commands;
      test_case "verification shell" `Quick test_verify_shell;
      test_case "ordinary targets" `Quick test_ordinary_targets;
      test_case "auto_project"       `Quick test_screen_auto_project;
      test_case "always"             `Quick test_screen_always;
      test_case "force_ask"          `Quick test_screen_force_ask;
      test_case "patterns"           `Quick test_screen_patterns;
      test_case "may write guard"    `Quick test_command_may_write;
    ];
  ]
