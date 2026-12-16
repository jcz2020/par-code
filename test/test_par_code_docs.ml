let read_file path =
  let ic = open_in_bin path in
  let n = in_channel_length ic in
  let s = really_input_string ic n in
  close_in ic;
  s

let readme () =
  let candidates =
    [ "README.md"; "../../README.md"; "../../../README.md";
      Filename.concat
        (Option.value (Sys.getenv_opt "DUNE_SOURCEROOT") ~default:".")
        "README.md" ]
  in
  match List.find_opt Sys.file_exists candidates with
  | Some path -> read_file path
  | None -> Alcotest.fail "README.md not found from test working directory"

let find_substring hay needle =
  let n = String.length hay and m = String.length needle in
  let rec go i =
    if i + m > n then None
    else if String.sub hay i m = needle then Some i
    else go (i + 1)
  in
  go 0

let slice_after hay marker =
  match find_substring hay marker with
  | None -> Alcotest.fail ("marker not found: " ^ marker)
  | Some i -> String.sub hay (i + String.length marker) (String.length hay - i - String.length marker)

let between_markers hay start_marker end_marker =
  let after = slice_after hay start_marker in
  match find_substring after end_marker with
  | None -> Alcotest.fail ("end marker not found: " ^ end_marker)
  | Some i -> String.sub after 0 i

let json_fence block =
  let marker = "```json" in
  let after = slice_after block marker in
  match find_substring after "```" with
  | None -> Alcotest.fail "unterminated README json fence"
  | Some i -> String.trim (String.sub after 0 i)

let test_workflow_example () =
  let block =
    between_markers (readme ())
      "<!-- workflow-example:start -->" "<!-- workflow-example:end -->"
  in
  let source = json_fence block in
  (match Par_code_flow.def_of_string source with
   | Ok def -> Alcotest.(check string) "example flow id" "review-one" def.id
   | Error e -> Alcotest.failf "README workflow example invalid: %s" e)

let test_mcp_examples () =
  let block =
    between_markers (readme ())
      "<!-- mcp-example:start -->" "<!-- mcp-example:end -->"
  in
  let json = Yojson.Safe.from_string (json_fence block) in
  let servers =
    match Yojson.Safe.Util.member "mcp_servers" json with
    | `List items -> items
    | _ -> Alcotest.fail "README MCP example lacks mcp_servers array"
  in
  Alcotest.(check int) "two MCP examples" 2 (List.length servers);
  List.iter
    (fun item ->
       match Par.Mcp_types.server_config_of_yojson item with
       | Ok _ -> ()
       | Error e ->
         Alcotest.failf "README MCP example invalid: %s" e)
    servers

let test_permissions_example () =
  let block =
    between_markers (readme ())
      "<!-- permissions-example:start -->" "<!-- permissions-example:end -->"
  in
  let json = Yojson.Safe.from_string (json_fence block) in
  let rules =
    match Yojson.Safe.Util.member "rules" json with
    | `List items -> items
    | _ -> Alcotest.fail "README permissions example lacks rules array"
  in
  Alcotest.(check bool) "non-empty rules" true (List.length rules >= 4);
  List.iter
    (fun item ->
       match Par_code_permissions.rule_of_json item with
       | Some _ -> ()
       | None -> Alcotest.fail "README permissions rule did not parse")
    rules

let () =
  Alcotest.run "par_code_docs"
    [ "docs", [
        Alcotest.test_case "workflow example" `Quick test_workflow_example;
        Alcotest.test_case "MCP examples" `Quick test_mcp_examples;
        Alcotest.test_case "permissions example" `Quick test_permissions_example;
      ] ]
