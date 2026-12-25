open Par.Types
module History = Par_code_history
module Screen = Par_code_screen

let message role content_blocks : message =
  {role; content_blocks; tool_calls = None; tool_call_id = None; name = None}

let text text = Text_block {text; cache_control = None}
let make messages =
  History.create ~sid:"session-id" ~omitted:(Par_code_session.replay_omitted messages) messages
let plain img =
  Par_code_ui.lines img |> List.concat_map (List.map fst) |> String.concat ""
let page cursor = History.page ~limit:1 cursor |> List.map plain

let test_mixed () =
  let attachment = Image_block {
    source = Url "https://example.org/private"; media_type = "image/png";
    data = "private"; detail = None; cache_control = None } in
  let code = "example\n```ocaml\n  let x = 1\n```" in
  let cursor = make [
    message System [text "hidden"];
    message User [text "see "; attachment];
    message Tool [text "hidden"];
    message Assistant [text code] ] in
  Alcotest.(check string) "header" "History session- · 4 messages loaded · 2 tool/system omitted · PgUp"
    (History.label cursor);
  Alcotest.(check (list string)) "newest first" ["par › " ^ code] (page cursor);
  Alcotest.(check (list string)) "attachment" ["You › see [image image/png]"] (page cursor);
  Alcotest.(check (list string)) "system hidden" [] (page cursor);
  Alcotest.(check bool) "end" false (History.has_more cursor)

let test_empty () =
  List.iter (fun messages ->
    let cursor = make messages in
    Alcotest.(check (list string)) "empty" [] (page cursor);
    Alcotest.(check bool) "no older pages" false (History.has_more cursor))
    [[]; [message System [text "hidden"]; message User [text "  "]]]

let test_long_answers () =
  let check separator answer =
    let cursor = make [message Assistant [text answer]] in
    let last = List.hd (page cursor) in
    Alcotest.(check bool) "end on first page" true (String.ends_with ~suffix:"END" last);
    Alcotest.(check bool) "more pages" true (History.has_more cursor);
    let rec load acc =
      match page cursor with
      | [] -> acc
      | [s] -> load (s :: acc)
      | _ -> Alcotest.fail "page budget exceeded"
    in
    let parts = load [last] in
    Alcotest.(check bool) "valid UTF-8 chunks" true (List.for_all String.is_valid_utf_8 parts);
    Alcotest.(check bool) "lossless" true (String.concat separator parts = "par › " ^ answer)
  in
  check "\n" (String.concat "\n" (List.init 500 string_of_int) ^ "\nEND");
  check "" (String.concat "" (List.init 20000 (fun _ -> "字")) ^ "END")

let test_paging () =
  let screen = Screen.create_headless ~width:80 ~height:24 in
  Fun.protect ~finally:(fun () -> Screen.close screen) (fun () ->
    let messages = List.init 10000 (fun i ->
        message (if i mod 2 = 0 then User else Assistant) [text (string_of_int i)]) in
    Screen.set_turn_active screen true;
    Screen.show_history screen ~sid:"long" ~omitted:0 messages;
    ignore (Screen.frame screen);
    let shown = Screen.line_count screen in
    Alcotest.(check bool) "first page only" true (shown >= 24 && shown <= 100);
    let key k =
      Screen.handle_key screen ~page:20 k;
      ignore (Screen.frame screen)
    in
    key (`Page `Up, []);
    Alcotest.(check bool) "fetch older" true (Screen.line_count screen > shown);
    key (`End, [`Ctrl]);
    key (`Home, [`Ctrl]);
    Alcotest.(check int) "home includes all, once" 10000 (Screen.line_count screen);
    Screen.reset_transcript screen;
    key (`Home, [`Ctrl]);
    Alcotest.(check int) "clear drops cursor" 0 (Screen.line_count screen))

let () =
  Alcotest.run "par_code_history"
    ["replay", [
      Alcotest.test_case "roles, code, attachments and omissions" `Quick test_mixed;
      Alcotest.test_case "empty or invisible" `Quick test_empty;
      Alcotest.test_case "long answers" `Quick test_long_answers;
      Alcotest.test_case "ten thousand messages" `Quick test_paging;
    ]]
