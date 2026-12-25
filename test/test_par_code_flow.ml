(* test_par_code_flow.ml — v0.10.0 W2: flow definitions on disk.
   Pure checks: parsing, missing files, directory listing. *)

let sample =
  {|{
  "id": "digest",
  "name": "Digest a file",
  "version": 1,
  "steps": ["Agent_call", {"agent_id": "explore", "prompt_template": "Read {{file}} and summarise it.", "response_schema": null}],
  "variables": [["file", "lib/par_code_flow.ml"]],
  "failure_policy": ["Continue_on_failure"],
  "parallel_limit": 4,
  "timeout": 300.0
}|}

let test_sample_parses () =
  match Par_code_flow.def_of_string sample with
  | Ok (def : Par.Types.workflow_def) ->
    Alcotest.(check string) "id" "digest" def.Par.Types.id;
    Alcotest.(check int) "parallel limit" 4 def.Par.Types.parallel_limit
  | Error msg -> Alcotest.failf "sample flow did not parse: %s" msg

let test_bad_json () =
  match Par_code_flow.def_of_string "not json" with
  | Ok _ -> Alcotest.fail "invalid JSON must be rejected"
  | Error _ -> ()

let test_missing_field () =
  match Par_code_flow.def_of_string {|{"id":"x"}|} with
  | Ok _ -> Alcotest.fail "a definition without steps must be rejected"
  | Error _ -> ()

let test_missing_file () =
  match Par_code_flow.load "definitely-not-a-flow" with
  | Ok _ -> Alcotest.fail "a missing file must be an error"
  | Error msg ->
    Alcotest.(check bool) "names the directory" true
      (let needle = ".par/flows" in
       let n = String.length needle and h = String.length msg in
       let rec go i = i + n <= h && (String.sub msg i n = needle || go (i + 1)) in
       go 0)

let test_builtin_seven_stage () =
  (* The built-in must exist without any file on disk: /flow run has to work for
     a user who installed the binary outside this repository. *)
  match Par_code_flow.builtin "compose-seven" with
  | Error e -> Alcotest.failf "builtin: %s" e
  | Ok (def : Par.Types.workflow_def) ->
    Alcotest.(check string) "id" "compose-seven" def.id;
    let steps =
      match def.steps with
      | Par.Types.Sequential steps -> steps
      | _ -> Alcotest.fail "expected Sequential"
    in
    Alcotest.(check int) "seven stages" 7 (List.length steps);
    (* plan, execute, review, tdd, debug, verify, merge: the writer stages are
       what make this a compose flow rather than a read-only one. *)
    let writers =
      List.filter
        (function
          | Par.Types.Agent_call { agent_id = "par"; _ } -> true
          | _ -> false)
        steps
    in
    Alcotest.(check int) "five writer stages" 5 (List.length writers)

let test_with_variable () =
  match Par_code_flow.builtin "compose-seven" with
  | Error e -> Alcotest.failf "builtin: %s" e
  | Ok def ->
    let def = Par_code_flow.with_variable def "spec" "add a flag" in
    let spec =
      List.assoc_opt "spec" def.Par.Types.variables
    in
    Alcotest.(check (option string)) "spec replaced"
      (Some "\"add a flag\"")
      (Option.map Yojson.Safe.to_string spec)

let test_parse_command () =
  let open Par_code_flow in
  Alcotest.(check bool) "empty lists flows" true
    (parse_command "" = List_flows);
  Alcotest.(check bool) "run without spec" true
    (parse_command "run approve" = Run { id = "approve"; spec = None });
  Alcotest.(check bool) "run keeps spec words" true
    (parse_command "run approve fix the bug"
     = Run { id = "approve"; spec = Some "fix the bug" });
  Alcotest.(check bool) "status default" true
    (parse_command "status" = Status None);
  Alcotest.(check bool) "status with id" true
    (parse_command "status run-1" = Status (Some "run-1"));
  Alcotest.(check bool) "cancel" true
    (parse_command "cancel run-1" = Cancel "run-1");
  Alcotest.(check bool) "approve default role" true
    (parse_command "approve run-1"
     = Approve { id = "run-1"; approver = "user" });
  Alcotest.(check bool) "approve named role" true
    (parse_command "approve run-1 reviewer"
     = Approve { id = "run-1"; approver = "reviewer" });
  List.iter (fun role ->
    Alcotest.(check bool) "exact multi-word role" true
      (parse_command ("  approve   run-1   " ^ role ^ "  ")
       = Approve { id = "run-1"; approver = role }))
    ["release manager"; "release  manager"; "项目 管理员"];
  Alcotest.(check bool) "resume" true
    (parse_command "resume run-1" = Resume "run-1");
  Alcotest.(check bool) "malformed is usage" true
    (parse_command "approve" = Usage && parse_command "bogus" = Usage);
  Alcotest.(check bool) "usage documents approve" true
    (let s = usage in
     let needle = "/flow approve <run-id> [approver]" in
     let rec go i =
       i + String.length needle <= String.length s
       && (String.sub s i (String.length needle) = needle || go (i + 1))
     in
     go 0)

let test_check_approver () =
  let check msg expected actual =
    Alcotest.(check (result string string)) msg expected actual
  in
  check "allowed" (Ok "user")
    (Par_code_flow.check_approver ~allowed_roles:(Some [ "user"; "reviewer" ])
       ~approver:"user");
  let wrong =
    Par_code_flow.check_approver ~allowed_roles:(Some [ "user" ]) ~approver:"admin"
  in
  check "wrong role"
    (Error
       "approver 'admin' not allowed; allowed roles: user; usage: /flow approve <run-id> <approver>")
    wrong;
  let empty =
    Par_code_flow.check_approver ~allowed_roles:(Some []) ~approver:"user"
  in
  check "empty roles"
    (Error
       "no allowed roles on this checkpoint; usage: /flow approve <run-id> <approver>")
    empty;
  (* No role restriction means the SDK accepts any approver. *)
  check "unrestricted checkpoint accepts the default approver" (Ok "user")
    (Par_code_flow.check_approver ~allowed_roles:None ~approver:"user")

let () =
  Alcotest.run "par_code_flow"
    [ ( "parse"
      , [ Alcotest.test_case "sample" `Quick test_sample_parses
        ; Alcotest.test_case "bad json" `Quick test_bad_json
        ; Alcotest.test_case "missing field" `Quick test_missing_field
        ; Alcotest.test_case "command parser" `Quick test_parse_command
        ; Alcotest.test_case "approver role check" `Quick test_check_approver
        ] )
    ; ( "builtin"
      , [ Alcotest.test_case "seven stages" `Quick test_builtin_seven_stage
        ; Alcotest.test_case "spec override" `Quick test_with_variable
        ] )
    ; ("disk", [ Alcotest.test_case "missing file" `Quick test_missing_file ])
    ]
