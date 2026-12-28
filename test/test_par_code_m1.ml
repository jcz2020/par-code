open Par

module Policy = Par_code_review_policy
module Review = Par_code_edit_review
module Permissions = Par_code_permissions

let check = Alcotest.(check bool)

let with_workspace f =
  let dir = Filename.temp_file ~temp_dir:"/tmp" "par-review-" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect
    ~finally:(fun () ->
      Policy.clear ();
      ignore (Review.take_rejected_appendix ());
      Array.iter (fun p -> Sys.remove (Filename.concat dir p)) (Sys.readdir dir);
      Unix.rmdir dir)
    (fun () ->
       let ws = Result.get_ok (Workspace.of_dir dir) in
       let db_path = Filename.concat dir "policy.db" in
       Policy.activate ~db_path ~scope:dir ~sid:"A";
       f dir db_path ws)

let test_policy () =
  with_workspace (fun dir db_path workspace ->
    let activate sid = Policy.activate ~db_path ~scope:dir ~sid in
    let requires = Policy.requires ~workspace in
    Policy.set_permission Allow;
    Policy.exclude ~workspace ["./a.txt"; "a.txt"];
    let absolute = Filename.concat dir "a.txt" in
    check "missing file aliases" true (requires [absolute]);
    check "unknown target" true (requires []);
    check "unresolved path" true (requires ["../a.txt"]);
    check "other file" false (requires ["b.txt"]);
    Out_channel.with_open_text absolute (fun oc -> output_string oc "before");
    Unix.symlink absolute (Filename.concat dir "alias.txt");
    check "symlink" true (requires ["alias.txt"]);
    check "mixed" true (requires ["b.txt"; "a.txt"]);
    Alcotest.(check int) "canonical dedup" 1 (List.length (Policy.protected ()));
    activate "fork";
    check "no fork inheritance" false (Policy.needs_review ());
    check "no temporary grant" true (Policy.permission () = Default);
    Policy.exclude ~workspace ["b.txt"];
    Policy.switch Allow;
    Policy.with_resumed_session ~db_path ~scope:dir ~sid:"A" (fun () ->
      check "resume without temporary grants" true (Policy.permission () = Ask);
      check "old protected" true (requires ["a.txt"]);
      check "current protected" true (requires ["b.txt"]));
    check "returned to caller" true (Policy.permission () = Allow);
    check "old exclusion remains scoped" false (requires ["a.txt"]);
    Policy.activate ~db_path ~scope:"other" ~sid:"A";
    check "project isolation" false (Policy.needs_review ());
    activate "A";
    check "reopen" true (requires ["./a.txt"]);
    check "temporary protection not persisted" false (requires ["b.txt"]);
    check "temporary grant expired" true (Policy.permission () = Default);
    Result.get_ok (Policy.remove (List.hd (Policy.protected ())));
    activate "A";
    check "explicit removal" false (Policy.needs_review ()))

let patch_review dir workspace patch =
  Option.get (Review.prepare ~cwd:dir ~workspace ~tool:"apply_patch"
      ~input:(`Assoc ["patch", `String patch]) ())

let test_hunks () =
  with_workspace (fun dir _ workspace ->
    let patch =
      "--- a/a.txt\n+++ b/a.txt\n@@ -1,1 +1,1 @@\n-one\n+ONE\n\
       @@ -6,1 +6,1 @@\n-two\n+TWO\n" in
    let review = patch_review dir workspace patch in
    let decide answer = Par_code_tool_review.decide ~workspace review answer in
    let all = [true; true] in
    let denied = function Hook.Block _ -> true | _ -> false in
    check "s cannot grant" true (denied (decide (Some (all, "s"))));
    check "all unchecked" true (denied (decide (Some ([false; false], "y"))));
    check "short selection" true (denied (decide (Some ([true], "y"))));
    check "no transient exclusions" false (Policy.needs_review ());
    (match decide (Some ([true; false], "y")) with
     | Hook.Modify _ -> () | _ -> Alcotest.fail "missing partial patch");
    check "file protected" true (Policy.requires ~workspace ["./a.txt"]);
    check "once" true (decide (Some (all, "y")) = Hook.Allow);
    check "still protected" true (Policy.requires ~workspace ["a.txt"]);
    let first = "--- a/b.txt\n+++ b/b.txt\n@@ -1 +1 @@\n-old\n+new\n" in
    let adjacent = patch_review dir workspace (first ^ patch) in
    Alcotest.(check (list string)) "one review item per hunk across adjacent files"
      ["b.txt"; "a.txt"; "a.txt"] (Par_code_tool_review.paths adjacent.items);
    (match adjacent.decide [false; true; false] with
     | None -> Alcotest.fail "second file cannot be selected independently"
     | Some choice ->
       let diff = Yojson.Safe.Util.(choice.input |> member "patch" |> to_string) in
       match Apply_patch.parse_diff diff with
       | Ok [{ new_path = "a.txt"; hunks = [{ old_start = 1; _ }]; _ }] -> ()
       | _ -> Alcotest.fail "selection leaked into a different file or hunk");
    let malformed = patch_review dir workspace (first ^ "+unexpected\n") in
    check "malformed patch cannot be approved" true
      (malformed.decide (List.map (fun _ -> true) malformed.items) = None);
    let review = patch_review dir workspace
        (first ^ "diff --git a/a.txt b/a.txt\n" ^ patch) in
    let targets = Par_code_tool_review.paths review.items in
    check "mixed patch" true (Policy.requires ~workspace targets);
    ignore (Par_code_tool_review.decide ~workspace review None);
    check "deny whole patch" true (Policy.requires ~workspace ["b.txt"]);
    List.iter (fun tool ->
      let input = Yojson.Safe.from_string
          {|{"path":"a.txt","edits":[{"old":"x","new":"y"}],"content":"new"}|} in
      let r = Option.get (Review.prepare ~cwd:dir ~workspace ~tool ~input ()) in
      check tool true (Policy.requires ~workspace (Par_code_tool_review.paths r.items)))
      ["edit"; "write"])

let test_file_operations () =
  with_workspace (fun dir _ workspace ->
    let check_paths ~routine expected patch =
      let review = patch_review dir workspace patch in
      check "project mode eligibility" routine review.routine;
      let targets = Par_code_tool_review.paths review.items |> List.sort_uniq String.compare in
      Alcotest.(check (list string)) "affected paths" expected targets
    in
    check_paths ~routine:true ["new.txt"]
      "--- /dev/null\n+++ b/new.txt\n@@ -0,0 +1 @@\n+new\n";
    check_paths ~routine:false ["old.txt"]
      "--- a/old.txt\n+++ /dev/null\n@@ -1 +0,0 @@\n-old\n";
    check_paths ~routine:false ["new.txt"; "old.txt"]
      "--- a/old.txt\n+++ b/new.txt\n@@ -1 +1 @@\n-old\n+new\n")

let test_overwrite () =
  with_workspace (fun dir _ workspace ->
    let request () =
      let input = `Assoc ["path", `String "target.txt"; "content", `String "new"] in
      Option.get (Review.prepare ~cwd:dir ~workspace ~tool:"write" ~input ()) in
    check "new file" true (request ()).routine;
    Out_channel.with_open_text (Filename.concat dir "target.txt")
      (fun out -> output_string out "original");
    check "whole-file overwrite" false (request ()).routine)

let test_failed_policy () =
  with_workspace (fun dir _ workspace ->
    let notice = ref false in
    Par_code_ui.set_notification_hook (Some (fun n ->
      notice := n.kind = Par_code_ui.Warning));
    Fun.protect ~finally:(fun () -> Par_code_ui.set_notification_hook None)
      (fun () ->
        Policy.activate ~db_path:dir ~scope:dir ~sid:"A";
        Policy.set_permission Allow;
        check "warning" true !notice;
        check "read failure" true (Policy.requires ~workspace ["b.txt"]);
        Policy.exclude ~workspace ["a.txt"];
        check "retry pending" true (Result.is_error (Policy.flush ()))))

let test_gate () =
  let rule ?match_ action = { Permissions.tool = "*"; match_; action } in
  let gate ?(interactive = true) ?(protected = false) ?(strict = false)
      ?(may_write = true) ?(allow_noninteractive_edits = false) rules =
    Permissions.command_gate ~rules ~interactive ~allow_noninteractive_edits
      ~may_write ~protected ~strict "make test" in
  let allow = rule Allow in
  check "wildcard requires match" true (gate [rule ~match_:"other" Deny] = `Policy);
  check "wildcard still matches" true (gate [allow; rule ~match_:"TEST" Deny] = `Deny);
  check "explicit ask" true (gate [rule Ask] = `Ask_once);
  check "strict beats allow" true (gate ~strict:true [allow] = `Ask_once);
  check "protected beats allow" true (gate ~protected:true [allow] = `Ask_once);
  check "read-only" true (gate ~protected:true ~may_write:false [allow] = `Allow);
  check "guard before allow" true (gate ~interactive:false [allow] = `No_write);
  check "explicit script opt-in" true
    (gate ~interactive:false ~allow_noninteractive_edits:true [allow] = `Allow);
  check "forced prompt requires UI" true
    (gate ~interactive:false ~allow_noninteractive_edits:true [rule Ask] = `Deny)

let test_save_error () =
  let render = Par_code_turn_save.save_error in
  let full = "Internal error: SQLite error: FULL" in
  let write = "Internal error: Conversation save: FULL" in
  Alcotest.(check (list string)) "interactive retry"
    [full; "请先释放会话数据库所在磁盘的空间，再按 r 重试保存。"]
    (render ~language:Zh_cn ~interactive:true full);
  Alcotest.(check (list string)) "no interactive keys in scripts"
    [write; "Free up space on the disk holding the session database."]
    (render ~language:En ~interactive:false write);
  List.iter (fun msg ->
    Alcotest.(check (list string)) "unrelated error" [msg]
      (render ~language:En ~interactive:true msg))
    ["Internal error: SQLite error: BUSY"; "FULL"; "Internal error: Conversation save: CONSTRAINT"]

let test_terminal_cleanup () =
  let completed = Par_code_turn_save.completed_with_cleanup_error in
  let detail = "Invoke id completed but checkpoint cleanup failed: unavailable" in
  check "terminal cleanup" true (completed (Types.Internal detail));
  List.iter (fun e -> check "other failure" false (completed e))
    [Types.External_failure detail; Types.Internal "Invoke ";
     Types.Internal "Invoke id failed: checkpoint cleanup failed: unavailable";
     Types.Internal "Invoke  completed but checkpoint cleanup failed: unavailable"]

let test_save () =
  let writes = ref 0 and errors = ref 0 and runs = ref 0 in
  let write () =
    incr writes;
    if !writes < 3 then Error "disk full" else Ok () in
  Par_code_turn_save.until_saved ~write ~on_error:(fun _ ->
    incr errors;
    Alcotest.(check int) "still paused" 0 !runs);
  incr runs;
  Alcotest.(check int) "attempts" 3 !writes;
  Alcotest.(check int) "failures" 2 !errors;
  Alcotest.(check int) "runs" 1 !runs

let () =
  Alcotest.run "daily work"
    ["review", [
       Alcotest.test_case "session boundaries and aliases" `Quick test_policy;
       Alcotest.test_case "partial and repeated edits" `Quick test_hunks;
       Alcotest.test_case "project creation vs overwrite" `Quick test_overwrite;
       Alcotest.test_case "create, delete and rename targets" `Quick test_file_operations;
       Alcotest.test_case "unreadable list" `Quick test_failed_policy;
       Alcotest.test_case "mandatory gates" `Quick test_gate ];
     "save", [Alcotest.test_case "terminal cleanup error" `Quick test_terminal_cleanup;
              Alcotest.test_case "retry the write only" `Quick test_save;
              Alcotest.test_case "database full guidance" `Quick test_save_error]]
