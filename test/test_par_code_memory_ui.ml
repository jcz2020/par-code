(* test_par_code_memory_ui.ml — parsing and rendering for TUI /memory. *)

let failf fmt = Printf.ksprintf (fun s -> Alcotest.fail s) fmt

let string_contains s sub =
  let len_s = String.length s and len_sub = String.length sub in
  let rec search i =
    if i + len_sub > len_s then false
    else if String.sub s i len_sub = sub then true
    else search (i + 1)
  in
  len_sub = 0 || search 0

let sample_memory ?(id = "d58bffb2-0ee5-4d47-a525-27d3e0394004")
    ?(kind = Par_code_memory.Convention)
    ?(summary = "indent convention")
    ?(content = "Use two spaces")
    ?(citations = [ "AGENTS.md" ])
    ?(usage_count = 2) () : Par_code_memory.memory =
  { id; project_id = "proj"; kind; content; summary; citations;
    created_at = 1.0; updated_at = 2.0; last_used_at = Some 3.0;
    usage_count; source = `Manual }

let test_parse_actions () =
  let check args expected =
    let got = Par_code_memory_ui.parse args in
    if got <> expected then
      failf "parse %S: unexpected action" args
  in
  check "" (Par_code_memory_ui.List None);
  check "list" (List None);
  check "list 5" (List (Some 5));
  check "search chinese 缩进" (Search "chinese 缩进");
  check "show d58b" (Show "d58b");
  check "forget d58b" (Forget "d58b");
  check "delete d58b" (Forget "d58b");
  check "export" (Export None);
  check "export out/M.md" (Export (Some "out/M.md"));
  check "consent" Consent_status;
  check "consent on" Consent_on;
  check "consent off" Consent_off;
  check "consent embedding" Embedding_consent_status;
  check "consent embedding on" Embedding_consent_on;
  check "consent embedding off" Embedding_consent_off;
  check "help" Help;
  List.iter
    (fun needle ->
       Alcotest.(check bool) ("usage contains " ^ needle) true
         (string_contains Par_code_memory_ui.usage needle))
    [ "/memory consent on"; "/memory consent off";
      "/memory consent embedding" ];
  List.iter
    (fun args ->
       match Par_code_memory_ui.parse args with
       | Invalid _ -> ()
       | _ -> failf "expected Invalid for %S" args)
    [ "list 0"; "list -2"; "list abc"; "search"; "show"; "forget";
      "consent maybe"; "consent embedding maybe"; "bogus" ]

let test_format_table () =
  Alcotest.(check string) "empty"
    "No memories found for this project."
    (Par_code_memory_ui.format_table []);
  let m1 = sample_memory () in
  let m2 = sample_memory ~id:"abcdef12-3456-7890-abcd-ef1234567890"
      ~kind:Par_code_memory.Gotcha
      ~summary:"项目统一使用两空格缩进，不要使用制表符，其他约定也写在这里以便查看效果"
      () in
  let out = Par_code_memory_ui.format_table ~title:"Search 缩进" [ m1; m2 ] in
  List.iter
    (fun needle ->
       Alcotest.(check bool) ("table contains " ^ needle) true
         (string_contains out needle))
    [ "Search 缩进 (2):"; "#d58bffb2"; "convention"; "indent convention";
      "#abcdef12"; "gotcha"; "项目统一" ];
  Alcotest.(check bool) "long summary truncated" true
    (string_contains out "...");
  Alcotest.(check int) "header plus two rows" 3
    (List.length (String.split_on_char '\n' out))

let test_format_detail () =
  let m = sample_memory ~summary:"缩进约定" ~content:"使用两空格" () in
  let out = Par_code_memory_ui.format_detail m in
  List.iter
    (fun needle ->
       Alcotest.(check bool) ("detail contains " ^ needle) true
         (string_contains out needle))
    [ "Memory #d58bffb2-0ee5-4d47-a525-27d3e0394004"; "Kind:       convention";
      "Summary:    缩进约定"; "Content:    使用两空格";
      "Citations:  AGENTS.md"; "Source:     manual";
      "Used:       2 times" ]

let () =
  Alcotest.run "par_code_memory_ui"
    [ "memory_ui", [
        Alcotest.test_case "parse actions" `Quick test_parse_actions;
        Alcotest.test_case "format table" `Quick test_format_table;
        Alcotest.test_case "format detail" `Quick test_format_detail;
      ] ]
