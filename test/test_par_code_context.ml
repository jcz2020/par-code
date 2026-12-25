open Par.Types

let long_text = String.make 500 'x'

let user_msg () : message =
  { role = User;
    content_blocks = [ Text_block { text = long_text; cache_control = None } ];
    tool_calls = None; tool_call_id = None; name = None;
    }

let assistant_msg ?(tool_calls = []) () : message =
  { role = Assistant;
    content_blocks = [ Text_block { text = long_text; cache_control = None } ];
    tool_calls = (match tool_calls with [] -> None | l -> Some l);
    tool_call_id = None; name = None }

let tool_msg ~tcid ~content () : message =
  { role = Tool;
    content_blocks = [ Text_block { text = content; cache_control = None } ];
    tool_calls = None; tool_call_id = Some tcid; name = None;
    }

let tc id = { id; name = "bash"; arguments = `Assoc [] }

let conv msgs = { messages = msgs; metadata = [] }

let summary = "test summary"

let assert_no_orphans msgs =
  let announced =
    List.fold_left (fun acc m ->
      match m.tool_calls with
      | Some tcs -> List.fold_left (fun s (c : tool_call) -> c.id :: s) acc tcs
      | None -> acc
    ) [] msgs
  in
  List.iter (fun m ->
    match m.role, m.tool_call_id with
    | Tool, Some id ->
      if not (List.mem id announced) then
        Alcotest.failf "orphaned tool_call_id %s (announced: [%s])"
          id (String.concat "; " announced)
    | _ -> ()
  ) msgs

let msgs_of result = result.messages

let test_straddling_pair_not_orphaned () =
  let msgs =
    [ user_msg ();                                    (* 0: first *)
      user_msg (); user_msg (); user_msg ();          (* 1-3 *)
      user_msg (); user_msg (); user_msg ();          (* 4-6 *)
      user_msg ();                                    (* 7 *)
      assistant_msg ~tool_calls:[ tc "X" ] ();        (* 8: DISCARDED *)
      tool_msg ~tcid:"X" ~content:"rX" ();            (* 9: recent[0], orphan *)
      user_msg ();                                    (* 10: recent[1] *)
      user_msg ();                                    (* 11: recent[2] *)
    ] in
  let result = Par_code_context.compact (conv msgs)
    ~budget_tokens:1000 ~summary ~keep_recent:3 () in
  let out = msgs_of result in
  assert_no_orphans out;
  let has_orphan = List.exists (fun m ->
    m.role = Tool && m.tool_call_id = Some "X"
  ) (List.filteri (fun i _ -> i > 1) out) in
  Alcotest.(check bool) "orphan tool result removed" false has_orphan

let test_clean_cut_unchanged () =
  let msgs =
    [ user_msg ();
      user_msg (); user_msg (); user_msg ();
      user_msg (); user_msg (); user_msg ();
      user_msg ();
      user_msg ();
      assistant_msg ~tool_calls:[ tc "a1" ] ();
      tool_msg ~tcid:"a1" ~content:"r1" ();
      user_msg ();
    ] in
  let result = Par_code_context.compact (conv msgs)
    ~budget_tokens:1000 ~summary ~keep_recent:4 () in
  let out = msgs_of result in
  assert_no_orphans out;
  Alcotest.(check int) "msg count" 6 (List.length out);
  Alcotest.(check bool) "tail starts at pos 9"
    ((List.nth out 2).role = User) true

let test_under_budget_noop () =
  let msgs = [ user_msg (); user_msg () ] in
  let input = conv msgs in
  let result = Par_code_context.compact input
    ~budget_tokens:999999 ~summary ~keep_recent:8 () in
  Alcotest.(check int) "unchanged count" 2 (List.length (msgs_of result));
  Alcotest.(check bool) "same object" true (result == input)

let test_parallel_batch_orphans_dropped () =
  let msgs =
    [ user_msg ();                                          (* 0: first *)
      user_msg (); user_msg (); user_msg ();                (* 1-3 *)
      user_msg (); user_msg (); user_msg ();                (* 4-6 *)
      user_msg ();                                          (* 7 *)
      assistant_msg ~tool_calls:[ tc "p1"; tc "p2" ] ();   (* 8: DISCARDED *)
      tool_msg ~tcid:"p1" ~content:"r1" ();                 (* 9: recent[0] *)
      tool_msg ~tcid:"p2" ~content:"r2" ();                 (* 10: recent[1] *)
      user_msg ();                                          (* 11: recent[2] *)
      user_msg ();                                          (* 12: recent[3] *)
    ] in
  let result = Par_code_context.compact (conv msgs)
    ~budget_tokens:1000 ~summary ~keep_recent:4 () in
  let out = msgs_of result in
  assert_no_orphans out;
  Alcotest.(check int) "msg count" 4 (List.length out);
  Alcotest.(check bool) "tail head is User"
    ((List.nth out 2).role = User) true

let test_in_tail_pairs_preserved () =
  let msgs =
    [ user_msg ();                                    (* 0: first *)
      user_msg (); user_msg (); user_msg ();          (* 1-3 *)
      user_msg (); user_msg (); user_msg ();          (* 4-6 *)
      user_msg (); user_msg ();                       (* 7-8 *)
      assistant_msg ~tool_calls:[ tc "t1" ] ();       (* 9: in tail *)
      tool_msg ~tcid:"t1" ~content:"r1" ();           (* 10: in tail, paired *)
      user_msg ();                                    (* 11: in tail *)
    ] in
  let result = Par_code_context.compact (conv msgs)
    ~budget_tokens:1000 ~summary ~keep_recent:3 () in
  let out = msgs_of result in
  assert_no_orphans out;
  Alcotest.(check int) "msg count" 5 (List.length out);
  let tail = List.filteri (fun i _ -> i > 1) out in
  Alcotest.(check bool) "tail starts with Assistant"
    ((List.hd tail).role = Assistant) true;
  Alcotest.(check bool) "tool result follows assistant"
    ((List.nth tail 1).role = Tool) true

let test_with_summary_appends_one_message () =
  let msgs = [ user_msg (); assistant_msg () ] in
  let out = Par_code_context.with_summary (conv msgs) ~summary:"kept-for-later" in
  Alcotest.(check int) "one summary appended" 3 (List.length out.messages);
  match List.nth out.messages 2 with
  | { role = System;
      content_blocks = [ Text_block { text; _ } ]; _ } ->
    Alcotest.(check bool) "summary marker" true
      (String.starts_with ~prefix:"[Session context summary]" text)
  | _ -> Alcotest.fail "last message is not a summary System message"

let test_merge_lenient_after_engine_decoration () =
  let a = user_msg () and b = user_msg () in
  let summary = Par_code_context.summary_message "s" in
  let decorated =
    { summary with
      content_blocks =
        [ Text_block { text = "[Session context summary]\ns\n## Bash tool";
                       cache_control = None } ] }
  in
  let new1 = assistant_msg () in
  let full = conv [ a; b ] in
  let compacted = conv [ a; summary ] in
  let returned = conv [ a; decorated; new1 ] in
  let strict =
    Par_code_context.merge_after_compaction ~strict:true ~full ~compacted
      ~returned
  in
  Alcotest.(check int) "strict tolerates engine decoration" 3
    (List.length strict.messages);
  Alcotest.(check bool) "tail is kept" true
    (List.nth strict.messages 2 == new1)

let test_merge_keeps_full_history () =
  let a = user_msg () and b = user_msg () in
  let c = user_msg () and d = user_msg () in
  let n1 = assistant_msg () and n2 = tool_msg ~tcid:"t" ~content:"r" () in
  let full = conv [ a; b; c; d ] in
  let compacted = conv [ a; b ] in
  let returned =
    { messages = [ a; b; n1; n2 ];
      metadata = [ ("turn_count", `Int 9) ] }
  in
  let merged =
    Par_code_context.merge_after_compaction ~strict:true ~full ~compacted
      ~returned
  in
  Alcotest.(check int) "full + delta" 6 (List.length merged.messages);
  Alcotest.(check bool) "original prefix preserved" true
    (List.nth merged.messages 0 == a && List.nth merged.messages 3 == d);
  Alcotest.(check bool) "new tail appended" true
    (List.nth merged.messages 4 == n1 && List.nth merged.messages 5 == n2);
  Alcotest.(check string) "metadata from returned"
    "9"
    (match List.assoc_opt "turn_count" merged.metadata with
     | Some (`Int n) -> string_of_int n
     | _ -> "")

let test_merge_rejects_non_extension () =
  let a = user_msg () and b = user_msg () in
  let full = conv [ a; b; user_msg () ] in
  let compacted = conv [ assistant_msg (); tool_msg ~tcid:"x" ~content:"y" () ] in
  let returned = conv [ user_msg (); user_msg (); user_msg () ] in
  let merged =
    Par_code_context.merge_after_compaction ~strict:true ~full ~compacted
      ~returned
  in
  Alcotest.(check int) "archive kept unchanged" 3
    (List.length merged.messages)

let test_interrupted_compaction () =
  let full = conv (List.init 16 (fun i ->
    if i mod 2 = 0 then user_msg () else assistant_msg ())) in
  let brief = Par_code_context.compact full ~budget_tokens:1 ~summary () in
  let returned = conv (brief.messages @ [user_msg (); assistant_msg ()]) in
  let merge = Result.get_ok (Par_code_context.recovery_merge
      ~load:(fun () -> Ok (Some full)) returned) in
  let archived = merge returned in
  Alcotest.(check int) "full history, summary and two new messages" 19
    (List.length archived.messages);
  Alcotest.(check bool) "cannot replace missing archive" true
    (Result.is_error (Par_code_context.recovery_merge ~load:(fun () -> Ok None) returned));
  let merge = Result.get_ok (Par_code_context.recovery_merge
      ~load:(fun () -> Alcotest.fail "unnecessary load") full) in
  Alcotest.(check bool) "ordinary history stays intact" true (merge full == full)

let () =
  Alcotest.run "par_code_context"
    [ "compact_orphans", [
        Alcotest.test_case "straddling pair not orphaned"
          `Quick test_straddling_pair_not_orphaned;
        Alcotest.test_case "clean cut unchanged"
          `Quick test_clean_cut_unchanged;
        Alcotest.test_case "under budget no-op"
          `Quick test_under_budget_noop;
        Alcotest.test_case "parallel batch orphans dropped"
          `Quick test_parallel_batch_orphans_dropped;
        Alcotest.test_case "in-tail pairs preserved"
          `Quick test_in_tail_pairs_preserved;
      ];
      "merge_history", [
        Alcotest.test_case "interrupted compact input"
          `Quick test_interrupted_compaction;
        Alcotest.test_case "summary appended"
          `Quick test_with_summary_appends_one_message;
        Alcotest.test_case "full history kept"
          `Quick test_merge_keeps_full_history;
        Alcotest.test_case "lenient after decoration"
          `Quick test_merge_lenient_after_engine_decoration;
        Alcotest.test_case "non-extension rejected"
          `Quick test_merge_rejects_non_extension;
      ] ]
