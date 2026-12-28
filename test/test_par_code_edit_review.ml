let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun n -> rm_rf (Filename.concat path n));
      Unix.rmdir path
    end else Sys.remove path

let with_temp_dir f =
  let dir = Filename.temp_file "par_edit_review_" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)

let write_file path content =
  let oc = open_out_bin path in
  output_string oc content;
  close_out oc

let json s = Yojson.Safe.from_string s

let string_contains hay needle =
  let rec go i =
    if i + String.length needle > String.length hay then false
    else if String.sub hay i (String.length needle) = needle then true
    else go (i + 1)
  in
  needle = "" || go 0

let get_input (decision : Par_code_edit_review.decision option) =
  match decision with
  | Some d -> d.input
  | None -> Alcotest.fail "selection unexpectedly produced no decision"

let test_edit_partial () =
  with_temp_dir (fun dir ->
      write_file (Filename.concat dir "a.txt") "one\nkeep\ntwo\n";
      let input =
        json
          {|{"path":"a.txt","edits":[{"old":"one","new":"ONE"},{"old":"two","new":"TWO"}]}|}
      in
      let review =
        Option.get
          (Par_code_edit_review.prepare ~cwd:dir ~tool:"edit" ~input ())
      in
      Alcotest.(check int) "two edit items" 2 (List.length review.items);
      let decision = get_input (review.decide [ true; false ]) in
      Alcotest.(check int) "one edit kept" 1
        (Yojson.Safe.Util.(
           decision |> member "edits" |> to_list |> List.length));
      let rejected =
        match Option.get (review.decide [ false; true ]) with
        | d -> d.rejected
      in
      Alcotest.(check int) "one rejected" 1 (List.length rejected);
      Alcotest.(check bool) "rejected label names path" true
        (String.length (List.hd rejected) > 0
         && string_contains (List.hd rejected) "a.txt");
      Alcotest.(check bool) "all selected returns original" true
        (get_input (review.decide [ true; true ]) = input);
      Alcotest.(check bool) "none selected blocks" true
        (review.decide [ false; false ] = None))

let test_patch_partial () =
  with_temp_dir (fun dir ->
      let patch =
        "--- a/x.txt\n+++ b/x.txt\n\
         @@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n\
         @@ -6,3 +6,3 @@\n f\n-g\n+G\n h\n"
      in
      let input =
        `Assoc [ ("patch", `String patch) ]
      in
      let review =
        Option.get
          (Par_code_edit_review.prepare ~cwd:dir ~tool:"apply_patch" ~input ())
      in
      Alcotest.(check int) "two hunks" 2 (List.length review.items);
      let decision = get_input (review.decide [ true; false ]) in
      let modified_patch =
        Yojson.Safe.Util.(decision |> member "patch" |> to_string)
      in
      (match Par.Apply_patch.parse_diff modified_patch with
       | Error e -> Alcotest.failf "modified patch did not parse: %s" e.message
       | Ok ast ->
         let hunks =
           ast |> List.map (fun (f : Par.Apply_patch.file_patch) -> f.hunks)
           |> List.concat
         in
         Alcotest.(check int) "one hunk retained" 1 (List.length hunks));
      let decision = Option.get (review.decide [ false; true ]) in
      Alcotest.(check int) "second rejection recorded" 1
        (List.length decision.rejected))

let test_patch_endings () =
  let module P = Par.Apply_patch in
  let marker = "\\ No newline at end of file\n" in
  let patch =
    "--- a/skip\n+++ b/skip\n@@ -1 +1 @@\n-no\n+yes\n" ^
    "--- a/add\n+++ b/add\n@@ -1 +1 @@\n-x\n" ^ marker ^ "+x\n" ^
    "--- a/drop\n+++ b/drop\n@@ -1 +1 @@\n-x\n+x\n" ^ marker ^
    "--- a/both\n+++ b/both\n@@ -1 +1 @@\n-x\n" ^ marker ^ "+y\n" ^ marker ^
    "--- a/shared\n+++ b/shared\n@@ -1,2 +1,2 @@\n-x\n+y\n end\n" ^ marker ^
    "--- /dev/null\n+++ b/created\n@@ -0,0 +1 @@\n+done\n" ^ marker
  in
  let input = `Assoc ["patch", `String patch] in
  let review = Option.get
      (Par_code_edit_review.prepare ~cwd:"." ~tool:"apply_patch" ~input ()) in
  let decision = get_input (review.decide [false;true;true;true;true;true]) in
  let diff = Yojson.Safe.Util.(decision |> member "patch" |> to_string) in
  let ast = Result.get_ok (P.parse_diff diff) in
  let before = ["add","x"; "drop","x\n"; "both","x"; "shared","x\nend"] in
  match P.apply ~read_file:(fun p -> List.assoc_opt p before)
          ~file_exists:(fun p -> List.mem_assoc p before) ast with
  | Error e -> Alcotest.fail (P.string_of_apply_error e)
  | Ok result ->
    Alcotest.(check (list (pair string string))) "selected files and bytes"
      ["add","x\n"; "both","y"; "created","done"; "drop","x"; "shared","y\nend"]
      (List.sort compare result.staged)

let test_write_endings () =
  with_temp_dir (fun dir ->
      let middle = String.concat "" (List.init 15 (fun i -> string_of_int i ^ "\n")) in
      let text first tail = first ^ "\n" ^ middle ^ tail in
      let check old_tail new_tail =
        write_file (Filename.concat dir "w.txt") (text "first" old_tail);
        let input = `Assoc ["path", `String "w.txt"; "content", `String (text "FIRST" new_tail)] in
        let review = Option.get
            (Par_code_edit_review.prepare ~cwd:dir ~tool:"write" ~input ()) in
        Alcotest.(check int) "separate last change" 2 (List.length review.items);
        let choose bits expected =
          let decision = get_input (review.decide bits) in
          Alcotest.(check string) "complete content" expected
            Yojson.Safe.Util.(decision |> member "content" |> to_string)
        in
        choose [true;false] (text "FIRST" old_tail);
        choose [false;true] (text "first" new_tail)
      in
      List.iter (fun (old_tail,new_tail) -> check old_tail new_tail)
        ["old","new"; "old","new\n"; "old\n","new"; "end","end\n";
         "end\n","end"; "end","end\nnext"; "end\nnext","end";
         "old\ntail","new\ntail"; "old\n","new\n\n"])

let test_write_partial () =
  with_temp_dir (fun dir ->
      let old_lines =
        List.init 20 (fun i -> Printf.sprintf "line-%02d" (i + 1))
      in
      let new_lines =
        List.mapi
          (fun i line ->
             match i with
             | 1 -> "CHANGED-TWO"
             | 15 -> "CHANGED-SIXTEEN"
             | _ -> line)
          old_lines
      in
      let old_content = String.concat "\n" old_lines ^ "\n" in
      let new_content = String.concat "\n" new_lines ^ "\n" in
      write_file (Filename.concat dir "w.txt") old_content;
      let input =
        `Assoc
          [ ("path", `String "w.txt");
            ("content", `String new_content) ]
      in
      let review =
        Option.get
          (Par_code_edit_review.prepare ~cwd:dir ~tool:"write" ~input ())
      in
      Alcotest.(check int) "two write hunks" 2 (List.length review.items);
      let decision = get_input (review.decide [ true; false ]) in
      let content =
        Yojson.Safe.Util.(decision |> member "content" |> to_string)
      in
      let contains needle =
        let rec go i =
          if i + String.length needle > String.length content then false
          else if String.sub content i (String.length needle) = needle then true
          else go (i + 1)
        in
        go 0
      in
      Alcotest.(check bool) "first change applied" true
        (contains "CHANGED-TWO");
      Alcotest.(check bool) "second change omitted" false
        (contains "CHANGED-SIXTEEN");
      Alcotest.(check bool) "trailing newline preserved" true
        (String.length content > 0
         && content.[String.length content - 1] = '\n'))

let test_edit_dependent_partial_is_rejected () =
  with_temp_dir (fun dir ->
      write_file (Filename.concat dir "a.txt") "a";
      let input =
        json
          {|{"path":"a.txt","edits":[{"old":"a","new":"b"},{"old":"b","new":"c"}]}|}
      in
      let review =
        Option.get
          (Par_code_edit_review.prepare ~cwd:dir ~tool:"edit" ~input ())
      in
      Alcotest.(check bool) "dropping first edit blocks later dependent edit" true
        (review.decide [ false; true ] = None);
      match Par_code_edit_review.take_error () with
      | Some msg ->
        Alcotest.(check bool) "error names path" true
          (string_contains msg "a.txt")
      | None -> Alcotest.fail "expected a validation error for dependent edit")

let test_trailing_newline_preview () =
  with_temp_dir (fun dir ->
      write_file (Filename.concat dir "n.txt") "a\n";
      let input =
        `Assoc
          [ ("path", `String "n.txt"); ("content", `String "a") ]
      in
      let review =
        Option.get
          (Par_code_edit_review.prepare ~cwd:dir ~tool:"write" ~input ())
      in
      let body =
        review.items
        |> List.concat_map (fun (item : Par_code_edit_review.item) ->
               List.map fst item.lines)
        |> String.concat "\n"
      in
      Alcotest.(check bool) "mentions trailing newline" true
        (string_contains body "trailing newline");
      Alcotest.(check bool) "does not claim no change" false
        (string_contains body "No content changes");
      let decision = Option.get (review.decide [ true ]) in
      let content =
        Yojson.Safe.Util.(decision.input |> member "content" |> to_string)
      in
      Alcotest.(check string) "corrected content kept" "a" content)

let test_rejected_note () =
  ignore (Par_code_edit_review.take_rejected_appendix ());
  Par_code_edit_review.record_rejected [ "src/a.ml · hunk 2" ];
  match Par_code_edit_review.take_rejected_appendix () with
  | None -> Alcotest.fail "expected a rejected-edit appendix"
  | Some text ->
    Alcotest.(check bool) "names rejected hunk" true
      (let needle = "src/a.ml · hunk 2" in
       let rec go i =
         if i + String.length needle > String.length text then false
         else if String.sub text i (String.length needle) = needle then true
         else go (i + 1)
       in
       go 0);
    Alcotest.(check bool) "queue consumed" true
      (Par_code_edit_review.take_rejected_appendix () = None)

let test_workspace_denies_preview_read () =
  with_temp_dir (fun root ->
      let ws_dir = Filename.concat root "ws" in
      let outside_dir = Filename.concat root "outside" in
      Unix.mkdir ws_dir 0o700;
      Unix.mkdir outside_dir 0o700;
      let secret = Filename.concat outside_dir "secret.txt" in
      write_file secret "SECRET-CONTENT";
      let workspace =
        match Par.Workspace.of_dir ws_dir with
        | Ok ws -> ws
        | Error _ -> Alcotest.fail "workspace construction failed"
      in
      let input =
        `Assoc
          [ ("path", `String (Unix.realpath secret));
            ("content", `String "replacement") ]
      in
      match
        Par_code_edit_review.prepare ~cwd:root ~workspace
          ~tool:"write" ~input ()
      with
      | None -> Alcotest.fail "write outside workspace must still be reviewed"
      | Some review ->
        let preview =
          review.items
          |> List.concat_map (fun (item : Par_code_edit_review.item) ->
                 List.map fst item.lines)
          |> String.concat "\n"
        in
        let contains needle =
          let rec go i =
            if i + String.length needle > String.length preview then false
            else if String.sub preview i (String.length needle) = needle then true
            else go (i + 1)
          in
          go 0
        in
        Alcotest.(check bool) "sensitive content not read into preview" false
          (contains "SECRET-CONTENT");
        Alcotest.(check bool) "safe warning shown" true
          (contains "Cannot preview this path safely");
        Alcotest.(check bool) "selection still maps to original input" true
          (match review.decide [ true ] with
           | Some d -> d.input = input
           | None -> false))

let () =
  Alcotest.run "par_code_edit_review"
    [ "review", [
        Alcotest.test_case "edit partial" `Quick test_edit_partial;
        Alcotest.test_case "patch partial" `Quick test_patch_partial;
        Alcotest.test_case "patch partial EOF markers" `Quick test_patch_endings;
        Alcotest.test_case "write partial EOF selection" `Quick test_write_endings;
        Alcotest.test_case "write partial" `Quick test_write_partial;
        Alcotest.test_case "dependent partial" `Quick test_edit_dependent_partial_is_rejected;
        Alcotest.test_case "trailing newline" `Quick test_trailing_newline_preview;
        Alcotest.test_case "rejected note" `Quick test_rejected_note;
        Alcotest.test_case "workspace preview boundary" `Quick
          test_workspace_denies_preview_read;
      ] ]
