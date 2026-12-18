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
  let dir = Filename.temp_file "par_workspace_" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)

let test_unsafe_roots () =
  Alcotest.(check bool) "filesystem root" true
    (Option.is_some (Par_code_workspace.unsafe_root_reason ~home:"/home/u" "/"));
  Alcotest.(check bool) "home itself" true
    (Option.is_some
       (Par_code_workspace.unsafe_root_reason ~home:"/home/u" "/home/u"));
  Alcotest.(check bool) "home ancestor" true
    (Option.is_some
       (Par_code_workspace.unsafe_root_reason ~home:"/home/u" "/home"));
  Alcotest.(check bool) "project inside home" false
    (Option.is_some
       (Par_code_workspace.unsafe_root_reason ~home:"/home/u"
          "/home/u/project"));
  Alcotest.(check bool) "home .par" true
    (Option.is_some
       (Par_code_workspace.unsafe_root_reason ~home:"/home/u"
          "/home/u/.par"));
  Alcotest.(check bool) "home .ssh" true
    (Option.is_some
       (Par_code_workspace.unsafe_root_reason ~home:"/home/u"
          "/home/u/.ssh"));
  Alcotest.(check bool) "etc root" true
    (Option.is_some (Par_code_workspace.unsafe_root_reason ~home:"/home/u" "/etc"));
  Alcotest.(check bool) "var project" true
    (Option.is_some
       (Par_code_workspace.unsafe_root_reason ~home:"/home/u" "/var/tmp/project"))

let test_canonical_protected_prefixes () =
  if Sys.file_exists "/etc" then begin
    let canonical =
      try Unix.realpath "/etc" with Unix.Unix_error _ -> "/etc"
    in
    Alcotest.(check bool) "canonical /etc is protected" true
      (Option.is_some
         (Par_code_workspace.unsafe_root_reason ~home:"/home/u" canonical))
  end;
  with_temp_dir (fun dir ->
      let home = Filename.concat dir "home" in
      let secrets = Filename.concat dir "secrets" in
      Unix.mkdir home 0o700;
      Unix.mkdir secrets 0o700;
      let home_ssh = Filename.concat home ".ssh" in
      Unix.symlink secrets home_ssh;
      Alcotest.(check bool) "symlinked credential target is protected" true
        (Option.is_some
           (Par_code_workspace.unsafe_root_reason ~home
              (Filename.concat secrets "project")));
      Alcotest.(check bool) "symlinked credential alias is protected" true
        (Option.is_some
           (Par_code_workspace.unsafe_root_reason ~home home_ssh)))

let test_prepare_rejects_unsafe () =
  (match Par_code_workspace.prepare ~workspace:"/" () with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "filesystem root must be rejected");
  let home = Sys.getenv "HOME" in
  (match Par_code_workspace.prepare ~workspace:home () with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "HOME must be rejected")

let test_git_exclude_idempotent () =
  with_temp_dir (fun root ->
      let old = Sys.getcwd () in
      Fun.protect
        ~finally:(fun () -> Sys.chdir old)
        (fun () ->
           Sys.chdir root;
           let rc =
             Sys.command "git init -q . 2>/dev/null"
           in
           Alcotest.(check int) "git init" 0 rc;
           Alcotest.(check bool) "detected repo" true
             (Par_code_workspace.has_git_repo ~root);
           (match Par_code_workspace.ensure_git_exclude ~root with
            | Ok () -> ()
            | Error e -> Alcotest.failf "exclude failed: %s" e);
           (match Par_code_workspace.ensure_git_exclude ~root with
            | Ok () -> ()
            | Error e -> Alcotest.failf "second exclude failed: %s" e);
           let exclude =
             Filename.concat root ".git/info/exclude"
           in
           let ic = open_in exclude in
           let content = really_input_string ic (in_channel_length ic) in
           close_in ic;
           let count =
             String.split_on_char '\n' content
             |> List.fold_left
                  (fun n line -> if line = ".par/" then n + 1 else n)
                  0
           in
           Alcotest.(check int) "one .par entry" 1 count;
           let tracked = Filename.concat root ".gitignore" in
           Alcotest.(check bool) "tracked .gitignore untouched" false
             (Sys.file_exists tracked)))

let test_symlink_escape_rejected () =
  with_temp_dir (fun root ->
      let project = Filename.concat root "project" in
      let outside = Filename.concat root "outside" in
      Unix.mkdir project 0o700;
      Unix.mkdir outside 0o700;
      let outside_file = Filename.concat outside "secret.txt" in
      let oc = open_out outside_file in
      output_string oc "do not expose";
      close_out oc;
      Unix.symlink outside (Filename.concat project "out");
      Unix.symlink outside_file (Filename.concat project "leak");
      match Par.Workspace.of_dir project with
      | Error error ->
        Alcotest.failf "test workspace rejected: %s"
          (Par.Types.string_of_error_category error)
      | Ok workspace ->
        List.iter
          (fun path ->
             match Par_code_workspace.admit_file workspace path with
             | Error _ -> ()
             | Ok accepted ->
               Alcotest.failf "workspace escape accepted %s as %s"
                 path accepted)
          [ "out/new.txt"; "leak";
            Filename.concat project "out/another.txt" ])

let () =
  Alcotest.run "par_code_workspace"
    [ "workspace", [
        Alcotest.test_case "unsafe roots" `Quick test_unsafe_roots;
        Alcotest.test_case "canonical protected prefixes" `Quick
          test_canonical_protected_prefixes;
        Alcotest.test_case "prepare rejects unsafe" `Quick test_prepare_rejects_unsafe;
        Alcotest.test_case "git exclude idempotent" `Quick test_git_exclude_idempotent;
        Alcotest.test_case "symlink escape rejected" `Quick
          test_symlink_escape_rejected;
      ] ]
