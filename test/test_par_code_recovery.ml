open Par_code_recovery

let now = 1_800_000_000.

let info ?(updated_at = now -. 3600.) ?(status = Par.Types.Interrupted)
    ?(tokens = 85_000) id =
  { Par.Types.invoke_id = id;
    agent_id = "par";
    session_id = "session-" ^ id;
    updated_at;
    iteration = 37;
    message_count = 113;
    estimated_context_tokens = tokens;
    status }

let approval id =
  info ~status:
    (Par.Types.Awaiting_approval
       { approval_id = "approval-" ^ id;
         agent_id = "par";
         tool_name = "bash";
         expires_at = now +. 300. })
    id

let contains s needle =
  let rec find i =
    i + String.length needle <= String.length s
    && (String.sub s i (String.length needle) = needle || find (i + 1))
  in
  needle = "" || find 0

let test_short_id () =
  Alcotest.(check string) "short" "12345678"
    (short_id "1234567890");
  Alcotest.(check string) "short input" "abc" (short_id "abc");
  Alcotest.(check string) "empty" "?" (short_id "")

let test_age_and_stale () =
  Alcotest.(check string) "minutes" "5m old"
    (age_label ~now (now -. 300.));
  Alcotest.(check string) "hours" "2h old"
    (age_label ~now (now -. 7200.));
  Alcotest.(check string) "days" "8d old"
    (age_label ~now (now -. (8. *. 86400.)));
  Alcotest.(check bool) "fresh" false
    (is_stale ~now (info ~updated_at:(now -. 86400.) "fresh"));
  Alcotest.(check bool) "stale" true
    (is_stale ~now (info ~updated_at:(now -. (8. *. 86400.)) "stale"))

let test_single_banner_actions () =
  match
    banner ~now ~width:160
      ~orphans:[ info "eed167c8-787b" ]
      ~restore_available:true
  with
  | None -> Alcotest.fail "expected banner"
  | Some b ->
    Alcotest.(check bool) "shows run id" true
      (contains b.text "eed167c8");
    Alcotest.(check bool) "shows context" true (contains b.text "85k ctx");
    Alcotest.(check int) "four actions" 4 (List.length b.spans);
    Alcotest.(check bool) "restore visible" true
      (List.exists (fun s -> s.action = Restore_only) b.spans);
    Alcotest.(check bool) "spans in bounds" true
      (List.for_all
         (fun s -> s.start_col >= 0 && s.end_col <= String.length b.text)
         b.spans)

let test_stale_marker () =
  match
    banner ~now ~width:200
      ~orphans:[ info ~updated_at:(now -. (8. *. 86400.)) "old" ]
      ~restore_available:true
  with
  | None -> Alcotest.fail "expected banner"
  | Some b -> Alcotest.(check bool) "stale" true (contains b.text "stale")

let test_approval_has_no_continue () =
  match
    banner ~now ~width:160 ~orphans:[ approval "waiting" ]
      ~restore_available:true
  with
  | None -> Alcotest.fail "expected banner"
  | Some b ->
    Alcotest.(check bool) "approval status" true
      (contains b.text "approval waiting");
    Alcotest.(check bool) "no continue" false
      (List.exists (fun s -> s.action = Continue) b.spans);
    Alcotest.(check bool) "no restore" false
      (List.exists (fun s -> s.action = Restore_only) b.spans);
    Alcotest.(check int) "discard and hide" 2 (List.length b.spans)

let test_compact_banner () =
  match
    banner ~now ~width:24 ~orphans:[ info "a" ] ~restore_available:true
  with
  | None -> Alcotest.fail "expected compact banner"
  | Some b ->
    Alcotest.(check bool) "fits" true (String.length b.text <= 24);
    Alcotest.(check int) "no click spans" 0 (List.length b.spans)

let test_guidance () =
  let runs = [info "aaaaaaaa-1"; info "aaaaaaaa-2"] in
  List.iter (fun width ->
    let lines = guidance ~width ~orphans:runs ~restore_available:true in
    let text = String.concat "\n" lines in
    Alcotest.(check bool) "fits" true
      (List.for_all (fun s -> Par_code_text.text_width s <= width) lines);
    List.iter (fun cmd -> Alcotest.(check bool) cmd true (contains text cmd))
      ["/resume (pick)"; "/resume restore"; "/resume hide"; "/resume list"])
    [24; 32; 44; 80; 160];
  let waiting = guidance ~width:80 ~orphans:[approval "blocked"] ~restore_available:true in
  Alcotest.(check bool) "no continue while waiting" false
    (contains (String.concat " " waiting) "continue");
  Alcotest.(check bool) "ambiguous prefix refused" true
    (Result.is_error (resolve ~prefix:"aaaaaaaa" runs));
  Alcotest.(check bool) "waiting run refused" true
    (Result.is_error (resolve ~prefix:"block" [approval "blocked"]));
  Alcotest.(check bool) "unique prefix" true
    (resolve ~prefix:"aaaaaaaa-2" runs = Ok (List.nth runs 1));
  let details = discard_details ~now runs |> String.concat "\n" in
  Alcotest.(check bool) "scope and workspace" true
    (contains details "All 2 pending runs" && contains details "will not be undone")

let test_hit_areas () =
  let b = Option.get (banner ~now ~width:200 ~orphans:[info "run-1234"]
      ~restore_available:true) in
  List.iter (fun span ->
    let label = String.sub b.text span.start_col (span.end_col - span.start_col) in
    Alcotest.(check string) "click targets displayed label"
      (match span.action with Continue -> "[Continue]" | Restore_only -> "[Restore]"
       | Discard -> "[Discard]" | Hide -> "[Hide]") label) b.spans

let test_no_banner () =
  Alcotest.(check bool) "none" true
    (banner ~now ~width:80 ~orphans:[] ~restore_available:true = None)

let test_action_commands () =
  Alcotest.(check (option string)) "continue" (Some "/resume")
    (action_command Continue);
  Alcotest.(check (option string)) "restore" (Some "/resume restore")
    (action_command Restore_only);
  Alcotest.(check (option string)) "discard" (Some "/resume discard")
    (action_command Discard);
  Alcotest.(check (option string)) "hide" None (action_command Hide)

let test_discard_partial_failure () =
  let remaining, failures =
    discard_all [ info "ok-1"; info "bad"; info "ok-2" ]
      ~forget:(function
        | "bad" -> Error "db busy"
        | _ -> Ok ())
  in
  Alcotest.(check int) "one remains" 1 (List.length remaining);
  Alcotest.(check string) "failed id" "bad"
    (List.hd remaining).Par.Types.invoke_id;
  Alcotest.(check int) "one failure" 1 (List.length failures);
  Alcotest.(check string) "failure reason" "db busy" (snd (List.hd failures))

let test_picker_items () =
  let items = picker_items ~now [ info "abcdefghi"; approval "waiting" ] in
  Alcotest.(check int) "two items" 2 (List.length items);
  Alcotest.(check bool) "keeps full id" true
    (List.exists (fun s -> contains s "abcdefghi") items);
  Alcotest.(check bool) "marks approval" true
    (List.exists (fun s -> contains s "waiting") items)

let () =
  Alcotest.run "par_recovery"
    [ "recovery", [
        Alcotest.test_case "keyboard guidance and unique prefixes" `Quick test_guidance;
        Alcotest.test_case "click offsets" `Quick test_hit_areas;
        Alcotest.test_case "short_id" `Quick test_short_id;
        Alcotest.test_case "age_stale" `Quick test_age_and_stale;
        Alcotest.test_case "single_banner" `Quick test_single_banner_actions;
        Alcotest.test_case "stale_marker" `Quick test_stale_marker;
        Alcotest.test_case "approval_banner" `Quick test_approval_has_no_continue;
        Alcotest.test_case "compact_banner" `Quick test_compact_banner;
        Alcotest.test_case "no_banner" `Quick test_no_banner;
        Alcotest.test_case "action_commands" `Quick test_action_commands;
        Alcotest.test_case "discard_partial" `Quick test_discard_partial_failure;
        Alcotest.test_case "picker_items" `Quick test_picker_items;
      ] ]
