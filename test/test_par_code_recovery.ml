open Par_code_recovery

let test_short_id () =
  Alcotest.(check string) "short" "12345678"
    (short_id "1234567890");
  Alcotest.(check string) "short input" "abc" (short_id "abc");
  Alcotest.(check string) "empty" "?" (short_id "")

let test_single_banner_actions () =
  match
    banner ~width:120
      ~orphans:[ ("eed167c8-787b", "par") ]
      ~restore_available:false
  with
  | None -> Alcotest.fail "expected banner"
  | Some b ->
    Alcotest.(check bool) "shows run id" true
      (String.contains b.text 'e');
    Alcotest.(check bool) "mentions discard" true
      (let needle = "[Discard]" in
       let rec find i =
         i + String.length needle <= String.length b.text
         && (String.sub b.text i (String.length needle) = needle || find (i + 1))
       in
       find 0);
    Alcotest.(check int) "three actions" 3 (List.length b.spans);
    Alcotest.(check bool) "restore hidden" false
      (List.exists (fun s -> s.action = Restore_only) b.spans);
    Alcotest.(check bool) "continue span in bounds" true
      (List.for_all
         (fun s -> s.start_col >= 0 && s.end_col <= String.length b.text)
         b.spans)

let test_restore_action_when_available () =
  match
    banner ~width:160
      ~orphans:[ ("a", "par"); ("b", "par") ]
      ~restore_available:true
  with
  | None -> Alcotest.fail "expected banner"
  | Some b ->
    Alcotest.(check int) "four actions" 4 (List.length b.spans);
    Alcotest.(check bool) "no fake latest" false
      (let needle = "latest" in
       let rec find i =
         i + String.length needle <= String.length b.text
         && (String.sub b.text i (String.length needle) = needle || find (i + 1))
       in
       find 0)

let test_compact_banner () =
  match banner ~width:24 ~orphans:[ ("a", "par") ] ~restore_available:false with
  | None -> Alcotest.fail "expected compact banner"
  | Some b ->
    Alcotest.(check bool) "fits" true (String.length b.text <= 24);
    Alcotest.(check int) "no click spans" 0 (List.length b.spans)

let test_no_banner () =
  Alcotest.(check bool) "none" true
    (banner ~width:80 ~orphans:[] ~restore_available:false = None)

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
    discard_all [ ("ok-1", "par"); ("bad", "par"); ("ok-2", "par") ]
      ~forget:(function
        | "bad" -> Error "db busy"
        | _ -> Ok ())
  in
  Alcotest.(check int) "one remains" 1 (List.length remaining);
  Alcotest.(check string) "failed id" "bad" (fst (List.hd remaining));
  Alcotest.(check int) "one failure" 1 (List.length failures);
  Alcotest.(check string) "failure reason" "db busy" (snd (List.hd failures))

let test_picker_items () =
  let items = picker_items [ ("abcdefghi", "par"); ("x", "explore") ] in
  Alcotest.(check int) "two items" 2 (List.length items);
  Alcotest.(check bool) "keeps full id" true
    (List.exists
       (fun s ->
         String.length s >= String.length "abcdefghi"
         &&
         let needle = "abcdefghi" in
         let rec find i =
           i + String.length needle <= String.length s
           && (String.sub s i (String.length needle) = needle || find (i + 1))
         in
         find 0)
       items)

let () =
  Alcotest.run "par_recovery"
    [ "recovery", [
        Alcotest.test_case "short_id" `Quick test_short_id;
        Alcotest.test_case "single_banner" `Quick test_single_banner_actions;
        Alcotest.test_case "restore_banner" `Quick test_restore_action_when_available;
        Alcotest.test_case "compact_banner" `Quick test_compact_banner;
        Alcotest.test_case "no_banner" `Quick test_no_banner;
        Alcotest.test_case "action_commands" `Quick test_action_commands;
        Alcotest.test_case "discard_partial" `Quick test_discard_partial_failure;
        Alcotest.test_case "picker_items" `Quick test_picker_items;
      ] ]
