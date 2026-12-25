(* test_par_code_snapshot.ml — v0.13.0 W2 snapshots.

   Runs real git in a temp directory: the whole point is that it copes with files
   a shell command created or deleted, which a mock could not show. *)

let rec rm_rf path =
  try
    match (Unix.lstat path).Unix.st_kind with
    | Unix.S_DIR ->
      Sys.readdir path
      |> Array.iter (fun n -> rm_rf (Filename.concat path n));
      Unix.rmdir path
    | _ -> Unix.unlink path
  with Unix.Unix_error (Unix.ENOENT, _, _) -> ()

let write_file path content =
  let oc = open_out path in
  output_string oc content;
  close_out oc

let read_file path =
  let ic = open_in_bin path in
  let n = in_channel_length ic in
  let s = really_input_string ic n in
  close_in ic;
  s

let with_workspace f =
  let root = Filename.temp_file "snap_test" "" in
  Sys.remove root;
  Unix.mkdir root 0o700;
  Fun.protect ~finally:(fun () -> rm_rf root) (fun () -> f root)

let test_capture_and_restore () =
  with_workspace (fun root ->
      (* Real lifecycle: snapshot before the turn, the turn then edits, then
         /undo puts the pre-turn state back. *)
      write_file (Filename.concat root "a.txt") "one";
      (match Par_code_snapshot.capture ~root ~reason:"before turn 1" with
       | Error e -> Alcotest.failf "capture: %s" e
       | Ok sha -> Alcotest.(check bool) "recorded" true (sha <> ""));
      write_file (Filename.concat root "a.txt") "two";
      write_file (Filename.concat root "b.txt") "new file";
      (match Par_code_snapshot.undo ~root ~index:0 with
       | Error e -> Alcotest.failf "undo: %s" e
       | Ok _ -> ());
      Alcotest.(check string) "content restored" "one"
        (read_file (Filename.concat root "a.txt"));
      Alcotest.(check bool) "added file removed" false
        (Sys.file_exists (Filename.concat root "b.txt")))

let test_undo_is_reversible () =
  with_workspace (fun root ->
      write_file (Filename.concat root "f.txt") "v1";
      (match Par_code_snapshot.capture ~root ~reason:"before turn 1" with
       | Ok _ -> () | Error e -> Alcotest.failf "capture: %s" e);
      (* the turn rewrites the file; nothing snapshots it yet *)
      write_file (Filename.concat root "f.txt") "v2";
      (match Par_code_snapshot.undo ~root ~index:0 with
       | Ok _ -> () | Error e -> Alcotest.failf "undo: %s" e);
      Alcotest.(check string) "back to v1" "v1"
        (read_file (Filename.concat root "f.txt"));
      (* the pre-undo state was recorded, so one more undo returns to it *)
      (match Par_code_snapshot.undo ~root ~index:0 with
       | Ok _ -> () | Error e -> Alcotest.failf "undo 2: %s" e);
      Alcotest.(check string) "undo of undo" "v2"
        (read_file (Filename.concat root "f.txt")))

let test_no_changes_is_empty () =
  with_workspace (fun root ->
      write_file (Filename.concat root "x.txt") "same";
      (match Par_code_snapshot.capture ~root ~reason:"first" with
       | Ok _ -> () | Error e -> Alcotest.failf "capture: %s" e);
      match Par_code_snapshot.capture ~root ~reason:"again" with
      | Error e -> Alcotest.failf "capture 2: %s" e
      | Ok sha -> Alcotest.(check string) "no snapshot" "" sha)

let test_ignored_paths_survive () =
  with_workspace (fun root ->
      write_file (Filename.concat root "keep.txt") "v1";
      (match Par_code_snapshot.capture ~root ~reason:"v1" with
       | Ok _ -> () | Error e -> Alcotest.failf "capture: %s" e);
      Unix.mkdir (Filename.concat root "_build") 0o700;
      write_file (Filename.concat (Filename.concat root "_build") "out.bin") "junk";
      write_file (Filename.concat root "keep.txt") "v2";
      (match Par_code_snapshot.capture ~root ~reason:"v2" with
       | Ok _ -> () | Error e -> Alcotest.failf "capture: %s" e);
      (match Par_code_snapshot.undo ~root ~index:0 with
       | Ok _ -> () | Error e -> Alcotest.failf "undo: %s" e);
      Alcotest.(check bool) "ignored dir survives" true
        (Sys.file_exists (Filename.concat (Filename.concat root "_build") "out.bin")))

let test_whole_home_guard () =
  let is = Par_code_snapshot.is_whole_home ~home:"/Users/zhu" in
  Alcotest.(check bool) "home itself" true (is "/Users/zhu");
  Alcotest.(check bool) "home with trailing slash" true (is "/Users/zhu/");
  Alcotest.(check bool) "filesystem root" true (is "/");
  Alcotest.(check bool) "a project inside home" false (is "/Users/zhu/code/app");
  Alcotest.(check bool) "a sibling of home" false (is "/Users/z")

let test_changed_files_since () =
  with_workspace (fun root ->
      write_file (Filename.concat root "a.txt") "old";
      (match Par_code_snapshot.capture ~root ~reason:"before" with
       | Ok _ -> () | Error e -> Alcotest.failf "capture: %s" e);
      let sha =
        match Par_code_snapshot.list_entries ~root ~limit:1 () with
        | e :: _ -> e.Par_code_snapshot.sha
        | [] -> Alcotest.fail "snapshot missing"
      in
      write_file (Filename.concat root "a.txt") "new";
      write_file (Filename.concat root "new.txt") "created";
      match
        Par_code_snapshot.changed_files_since ~root ~sha ()
      with
      | Error e -> Alcotest.failf "changed_files_since: %s" e
      | Ok files ->
        Alcotest.(check bool) "modified tracked file" true
          (List.mem "a.txt" files);
        Alcotest.(check bool) "untracked file" true
          (List.mem "new.txt" files))

let test_undo_file_restores_only_one () =
  with_workspace (fun root ->
      write_file (Filename.concat root "a.txt") "a-old";
      write_file (Filename.concat root "b.txt") "b-old";
      (match Par_code_snapshot.capture ~root ~reason:"before" with
       | Ok _ -> () | Error e -> Alcotest.failf "capture: %s" e);
      let sha =
        match Par_code_snapshot.list_entries ~root ~limit:1 () with
        | e :: _ -> e.Par_code_snapshot.sha
        | [] -> Alcotest.fail "snapshot missing"
      in
      write_file (Filename.concat root "a.txt") "a-new";
      write_file (Filename.concat root "b.txt") "b-new";
      write_file (Filename.concat root "c.txt") "c-new";
      (match
         Par_code_snapshot.undo_file ~root ~index:0 ~path:"a.txt"
       with
       | Error e -> Alcotest.failf "undo_file: %s" e
       | Ok (_, changed) ->
         Alcotest.(check bool) "diff list includes b" true
           (List.mem "b.txt" changed);
         Alcotest.(check bool) "diff list includes c" true
           (List.mem "c.txt" changed));
      Alcotest.(check string) "a restored" "a-old"
        (read_file (Filename.concat root "a.txt"));
      Alcotest.(check string) "b untouched" "b-new"
        (read_file (Filename.concat root "b.txt"));
      Alcotest.(check string) "c untouched" "c-new"
        (read_file (Filename.concat root "c.txt"));
      ignore sha)

let test_undo_file_rejects_unsafe_paths () =
  with_workspace (fun root ->
      write_file (Filename.concat root "a.txt") "old";
      (match Par_code_snapshot.capture ~root ~reason:"before" with
       | Ok _ -> () | Error e -> Alcotest.failf "capture: %s" e);
      let bad path =
        match Par_code_snapshot.undo_file ~root ~index:0 ~path with
        | Error _ -> ()
        | Ok _ -> Alcotest.fail ("unsafe path accepted: " ^ path)
      in
      bad "../outside.txt";
      bad ".git/config";
      let link = Filename.concat root "link.txt" in
      Unix.symlink (Filename.concat root "a.txt") link;
      bad "link.txt")

let test_undo_file_preserves_mode () =
  with_workspace (fun root ->
      let script = Filename.concat root "run.sh" in
      write_file script "#!/bin/sh\necho hi\n";
      Unix.chmod script 0o700;
      (match Par_code_snapshot.capture ~root ~reason:"before" with
       | Ok _ -> ()
       | Error e -> Alcotest.failf "capture: %s" e);
      Unix.unlink script;
      (match Par_code_snapshot.undo_file ~root ~index:0 ~path:"run.sh" with
       | Error e -> Alcotest.failf "undo_file: %s" e
       | Ok _ -> ());
      Alcotest.(check string) "script content restored" "#!/bin/sh\necho hi\n"
        (read_file script);
      let perm = (Unix.lstat script).Unix.st_perm in
      Alcotest.(check int) "script mode restored" 0o700 perm)

let test_undo_file_restores_symlink () =
  with_workspace (fun root ->
      let target = Filename.concat root "target.txt" in
      let link = Filename.concat root "link.txt" in
      write_file target "target";
      Unix.symlink "target.txt" link;
      (match Par_code_snapshot.capture ~root ~reason:"before" with
       | Ok _ -> ()
       | Error e -> Alcotest.failf "capture: %s" e);
      Unix.unlink link;
      (match Par_code_snapshot.undo_file ~root ~index:0 ~path:"link.txt" with
       | Error e -> Alcotest.failf "undo_file: %s" e
       | Ok _ -> ());
      Alcotest.(check bool) "link is a symlink" true
        ((Unix.lstat link).Unix.st_kind = Unix.S_LNK);
      Alcotest.(check string) "link target restored" "target.txt"
        (Unix.readlink link))

let test_undo_file_rejects_non_directory_component () =
  with_workspace (fun root ->
      write_file (Filename.concat root "plain") "content";
      (match Par_code_snapshot.capture ~root ~reason:"before" with
       | Ok _ -> ()
       | Error e -> Alcotest.failf "capture: %s" e);
      (match
         Par_code_snapshot.undo_file ~root ~index:0 ~path:"plain/child"
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "non-directory component must be rejected"))

let get = function Ok value -> value | Error msg -> Alcotest.fail msg

let test_undo_links () =
  let open Par_code_snapshot in
  with_workspace (fun outside ->
    let target = Filename.concat outside "target" in
    write_file target "untouched";
    with_workspace (fun root ->
      let file = Filename.concat root in
      Unix.symlink "original" (file "changed");
      write_file (file "regular") "before";
      ignore (get (capture ~root ~reason:"before links"));
      Unix.unlink (file "changed");
      Unix.symlink target (file "changed");
      Unix.symlink "missing" (file "added");
      Unix.unlink (file "regular");
      Unix.symlink target (file "regular");
      ignore (get (undo ~root ~index:0));
      Alcotest.(check string) "restore previous link" "original" (Unix.readlink (file "changed"));
      Alcotest.(check string) "replace link with file" "before" (read_file (file "regular"));
      Alcotest.(check bool) "remove dangling link" false (Array.mem "added" (Sys.readdir root));
      ignore (get (undo ~root ~index:0));
      Alcotest.(check string) "restore added link" "missing" (Unix.readlink (file "added"));
      Alcotest.(check string) "restore replaced link" target (Unix.readlink (file "regular"));
      Alcotest.(check string) "external target unchanged" "untouched" (read_file target)))

let test_undo_link_parent () =
  let open Par_code_snapshot in
  with_workspace (fun outside ->
    let target = Filename.concat outside "child" in
    write_file target "untouched";
    with_workspace (fun root ->
      let dir = Filename.concat root "dir" in
      Unix.mkdir dir 0o700;
      let path = Filename.concat dir "child" in
      write_file path "before";
      ignore (get (capture ~root ~reason:"before"));
      Unix.unlink path;
      Unix.rmdir dir;
      Unix.symlink outside dir;
      Alcotest.(check bool) "linked parent refused" true (Result.is_error (undo ~root ~index:0));
      Alcotest.(check string) "link retained" outside (Unix.readlink dir);
      Alcotest.(check string) "child unchanged" "untouched" (read_file target)))

let test_stale_preview () =
  let open Par_code_snapshot in
  with_workspace (fun root ->
    let path = Filename.concat root "local.txt" in
    write_file path "uncommitted";
    let sha = get (capture ~root ~reason:"before") in
    write_file path "changed";
    let plan = get (preview ~root ~index:0) in
    Alcotest.(check string) "preview does not commit" sha (get (head ~root));
    write_file path "changed while deciding";
    Alcotest.(check bool) "must confirm again" true (Result.is_error (apply plan));
    Alcotest.(check string) "latest edit kept" "changed while deciding" (read_file path))

let test_protection_failure () =
  let open Par_code_snapshot in
  with_workspace (fun root ->
    let path = Filename.concat root "important.txt" in
    write_file path "original";
    ignore (get (capture ~root ~reason:"before"));
    write_file path "manual";
    let plan = get (preview ~root ~index:0) in
    write_file (Filename.concat (git_dir root) "index.lock") "held";
    (match apply plan with
     | Error msg when String.starts_with ~prefix:"Protection snapshot failed" msg -> ()
     | _ -> Alcotest.fail "expected protection failure");
    Alcotest.(check string) "manual edit intact" "manual" (read_file path))

let test_empty_workspace () =
  let open Par_code_snapshot in
  with_workspace (fun root ->
    ignore (get (capture ~root ~reason:"empty"));
    let file = Filename.concat root "新增.txt" in
    write_file file "new";
    let plan = get (preview ~root ~index:0) in
    Alcotest.(check bool) "new file marked for removal" true
      (plan.changes = [Remove, "新增.txt"]);
    ignore (get (apply plan));
    Alcotest.(check bool) "removed" false (Sys.file_exists file);
    ignore (get (undo ~root ~index:0));
    Alcotest.(check string) "protected" "new" (read_file file))

let () =
  Alcotest.run "par_code_snapshot"
    [ "snapshots", [
        Alcotest.test_case "preview expires" `Quick test_stale_preview;
        Alcotest.test_case "protection failure" `Quick test_protection_failure;
        Alcotest.test_case "initially empty" `Quick test_empty_workspace;
        Alcotest.test_case "capture and restore" `Quick test_capture_and_restore;
        Alcotest.test_case "undo is reversible" `Quick test_undo_is_reversible;
        Alcotest.test_case "undo leaf links twice" `Quick test_undo_links;
        Alcotest.test_case "undo refuses linked parent" `Quick test_undo_link_parent;
        Alcotest.test_case "no change, no snapshot" `Quick test_no_changes_is_empty;
        Alcotest.test_case "ignored paths survive" `Quick test_ignored_paths_survive;
        Alcotest.test_case "whole home guard" `Quick test_whole_home_guard;
        Alcotest.test_case "changed files since" `Quick test_changed_files_since;
        Alcotest.test_case "single file undo" `Quick test_undo_file_restores_only_one;
        Alcotest.test_case "single file unsafe paths" `Quick test_undo_file_rejects_unsafe_paths;
        Alcotest.test_case "single file mode" `Quick test_undo_file_preserves_mode;
        Alcotest.test_case "single file symlink" `Quick test_undo_file_restores_symlink;
        Alcotest.test_case "single file non-directory" `Quick test_undo_file_rejects_non_directory_component;
      ];
    ]
