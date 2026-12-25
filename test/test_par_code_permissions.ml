(* test_par_code_permissions.ml — v0.13.0 W1 permission rules.

   Pure decisions only: parsing, matching order and subject extraction. The
   file loading path is exercised by hand (it reads $HOME), not here. *)

let ctx ?(input = `Null) tool_name : Par.Hook.tool_call_context =
  { Par.Hook.tool_name; tool_call_id = "t1"; input; has_ui = false }

let rule ?match_ tool action =
  { Par_code_permissions.tool; match_; action }

let test_parse_actions () =
  let parse json = Par_code_permissions.rule_of_json (Yojson.Safe.from_string json) in
  (match parse {|{"tool":"bash","action":"deny"}|} with
   | Some r ->
     Alcotest.(check string) "tool" "bash" r.Par_code_permissions.tool;
     Alcotest.(check bool) "deny" true
       (r.Par_code_permissions.action = Par_code_permissions.Deny)
   | None -> Alcotest.fail "rule not parsed");
  (match parse {|{"tool":"*","action":"block"}|} with
   | Some r ->
     Alcotest.(check bool) "block is deny" true
       (r.Par_code_permissions.action = Par_code_permissions.Deny)
   | None -> Alcotest.fail "alias not parsed");
  Alcotest.(check bool) "unknown action is dropped" true
    (parse {|{"tool":"bash","action":"maybe"}|} = None)

let test_specific_deny () =
  let rules =
    [ rule ~match_:"git push" "bash" Par_code_permissions.Deny;
      rule ~match_:"git" "bash" Par_code_permissions.Allow ]
  in
  let got =
    Par_code_permissions.decide ~rules
      (ctx ~input:(`Assoc [ ("command", `String "git push origin main") ]) "bash")
  in
  Alcotest.(check bool) "deny wins" true
    (got = Some Par_code_permissions.Deny)

let test_case_insensitive_substring () =
  let rules = [ rule ~match_:"RM -RF" "bash" Par_code_permissions.Deny ] in
  let got =
    Par_code_permissions.decide ~rules
      (ctx ~input:(`Assoc [ ("command", `String "rm -rf /tmp/x") ]) "bash")
  in
  Alcotest.(check bool) "matched" true (got = Some Par_code_permissions.Deny)

let test_subject_per_tool () =
  (* write matches on the path, not on the JSON blob *)
  let rules = [ rule ~match_:".env" "write" Par_code_permissions.Deny ] in
  let hit =
    Par_code_permissions.decide ~rules
      (ctx ~input:(`Assoc [ ("path", `String "/app/.env") ]) "write")
  in
  let miss =
    Par_code_permissions.decide ~rules
      (ctx ~input:(`Assoc [ ("path", `String "/app/main.ml") ]) "write")
  in
  Alcotest.(check bool) "path matched" true (hit = Some Par_code_permissions.Deny);
  Alcotest.(check bool) "other path free" true (miss = None)

let test_wildcard_tool () =
  let rules = [ rule "*" Par_code_permissions.Allow ] in
  let got = Par_code_permissions.decide ~rules (ctx "anything") in
  Alcotest.(check bool) "wildcard" true (got = Some Par_code_permissions.Allow)

let test_block_hook () =
  let hook =
    Par_code_permissions.hook [ rule "*" Par_code_permissions.Deny ]
  in
  match hook (ctx "bash") with
  | Par.Hook.Block { reason } ->
    Alcotest.(check bool) "names the tool" true
      (try
         ignore (Str.search_forward (Str.regexp_string "bash") reason 0);
         true
       with Not_found -> false)
  | _ -> Alcotest.fail "expected Block"

let test_deny_overrides_allow () =
  let rules =
    [ rule "*" Par_code_permissions.Allow;
      rule "bash" Par_code_permissions.Deny ]
  in
  let got = Par_code_permissions.decide ~rules (ctx "bash") in
  Alcotest.(check bool) "deny wins over an earlier allow" true
    (got = Some Par_code_permissions.Deny)

let test_ask_hook_bash_allows_prompt () =
  let hook = Par_code_permissions.hook [ rule "*" Par_code_permissions.Ask ] in
  match hook (ctx "bash") with
  | Par.Hook.Allow -> ()
  | _ -> Alcotest.fail "bash ask should fall through to the approval prompt"

let test_ask_hook_non_bash_blocks () =
  let hook = Par_code_permissions.hook [ rule "*" Par_code_permissions.Ask ] in
  match hook (ctx "read") with
  | Par.Hook.Block _ -> ()
  | _ -> Alcotest.fail "non-bash ask must fail closed"

let test_mandatory_review () =
  let decide rules = Par_code_permissions.decide ~rules (ctx "bash") in
  let allow = rule "*" Allow and ask = rule "bash" Ask in
  Alcotest.(check bool) "ask overrides allow" true (decide [allow; ask] = Some Ask);
  Alcotest.(check bool) "deny overrides ask" true
    (decide [allow; ask; rule "bash" Deny] = Some Deny)

let test_switch () =
  let module P = Par_code_review_policy in
  let check label bash edit =
    Alcotest.(check bool) label true (P.effective () = { P.bash; edit }) in
  Fun.protect ~finally:P.clear (fun () ->
    P.activate ~db_path:":memory:" ~scope:"local" ~sid:"A";
    P.configure { Par_code_config.default with bash_approval = "auto_project" };
    check "mixed" Project Ask;
    P.set_permission Allow;
    check "s edits only" Project Allow;
    P.switch Ask;
    check "revoke" Ask Ask;
    P.switch Allow;
    P.set_permission Ask;
    check "edit downgrade" Allow Ask;
    P.switch Project;
    check "both" Project Project;
    P.switch Default;
    check "restored" Project Ask;
    P.switch Allow;
    let prior = P.snapshot () in
    P.activate ~db_path:":memory:" ~scope:"local" ~sid:"B";
    check "new session" Ask Ask;
    P.restore prior;
    check "cancelled session change" Allow Allow)

let test_cancel () =
  let module P = Par_code_review_policy in
  let module Menu = Par_code_permission_menu in
  Fun.protect ~finally:P.clear (fun () ->
    P.activate ~db_path:":memory:" ~scope:"local" ~sid:"A";
    P.switch Project;
    let ask ~title:_ ~body:_ ~options:_ = None in
    let show choose =
      Menu.show ~pick:(fun ~title:_ ~notes:_ ~items ~initial:_ -> choose items) ~ask;
      Alcotest.(check bool) "unchanged" true (P.overrides () = { P.bash = Project; edit = Project })
    in
    show (fun _ -> None);
    show (fun items -> List.nth_opt items 2))

let () =
  Alcotest.run "par_code_permissions"
    [ "rules", [
        Alcotest.test_case "mandatory review" `Quick test_mandatory_review;
        Alcotest.test_case "temporary modes" `Quick test_switch;
        Alcotest.test_case "cancel and decline" `Quick test_cancel;
        Alcotest.test_case "parse actions" `Quick test_parse_actions;
        Alcotest.test_case "specific deny" `Quick test_specific_deny;
        Alcotest.test_case "deny overrides allow" `Quick test_deny_overrides_allow;
        Alcotest.test_case "case insensitive" `Quick test_case_insensitive_substring;
        Alcotest.test_case "subject per tool" `Quick test_subject_per_tool;
        Alcotest.test_case "wildcard tool" `Quick test_wildcard_tool;
        Alcotest.test_case "block hook" `Quick test_block_hook;
        Alcotest.test_case "ask bash" `Quick test_ask_hook_bash_allows_prompt;
        Alcotest.test_case "ask non-bash" `Quick test_ask_hook_non_bash_blocks;
      ];
    ]
