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

let repo_file relative =
  let root =
    Option.value (Sys.getenv_opt "DUNE_SOURCEROOT") ~default:"."
  in
  let candidates = [ Filename.concat root relative; relative ] in
  match List.find_opt Sys.file_exists candidates with
  | Some path -> read_file path
  | None -> Alcotest.failf "repository file not found: %s" relative

let count_substring hay needle =
  let rec loop i count =
    match find_substring
            (if i >= String.length hay then "" else String.sub hay i (String.length hay - i))
            needle
    with
    | None -> count
    | Some offset -> loop (i + offset + String.length needle) (count + 1)
  in
  if needle = "" then 0 else loop 0 0

let test_par_pin_consistency () =
  let version = "0.23.2-beta.20261227" in
  let versioned = "v" ^ version in
  let project = repo_file "dune-project" in
  Alcotest.(check bool) "dune-project floor" true
    (find_substring project ("(par (>= " ^ version ^ "))") <> None);
  Alcotest.(check bool) "generated opam floor" true
    (find_substring (repo_file "par_code.opam") ("\"par\" {>= \"" ^ version ^ "\"}") <> None);
  List.iter
    (fun path ->
       let content = repo_file path in
       let pins = count_substring content "opam pin add par" in
       Alcotest.(check bool) (path ^ " pins PAR") true (pins > 0);
       Alcotest.(check int) (path ^ " every PAR pin uses the release tag")
         pins (count_substring content ("par.git#" ^ versioned)))
    [ ".github/workflows/ci.yml";
      ".github/workflows/release.yml";
      "scripts/docker/linux-bundle.Dockerfile" ]

let test_followup_docs_coverage () =
  let readme_text = readme () in
  let changes = repo_file "CHANGES.md" in
  let matrix = repo_file "docs/v0.22.0-ACCEPTANCE-MATRIX.md" in
  (* Machine-checked identifiers only: the surfaces this release changed must
     be reachable from the docs by their stable names. *)
  List.iter
    (fun needle ->
       Alcotest.(check bool) ("README mentions " ^ needle) true
         (find_substring readme_text needle <> None))
    [ "/flow approve"; "/flow status"; "/flow cancel"; "/flow resume";
      "embedding_dimension"; "embedding_headers"; "embedding_api_key";
      "max_tokens_per_turn"; "max_total_tokens"; "/memory consent embedding";
      "WSL2" ];
  List.iter
    (fun needle ->
       Alcotest.(check bool) ("CHANGES mentions " ^ needle) true
         (find_substring changes needle <> None))
    [ "/flow approve"; "embedding_headers"; "embedding_dimension";
      "max_tokens_per_turn"; "max_total_tokens"; "/memory consent embedding";
      "backfill"; "finish_reason" ];
  List.iter
    (fun needle ->
       Alcotest.(check bool) ("acceptance matrix mentions " ^ needle) true
         (find_substring matrix needle <> None))
    [ "flow_approval_test.sh"; "test_par_code_checkpoint";
      "endpoint-specific"; "tombstone" ]

let test_strategy () =
  let require source marker =
    Alcotest.(check bool) marker true (find_substring source marker <> None)
  in
  let strategy = repo_file "docs/STRATEGY.md" in
  let roadmap = repo_file "docs/ROADMAP.md" in
  for i = 1 to 10 do require strategy (Printf.sprintf "| S%02d |" i) done;
  for i = 7 to 12 do require roadmap (Printf.sprintf "| M%d |" i) done;
  List.iter (fun path ->
      let source = repo_file path in
      List.iter (require source) ["STRATEGY.md"; "ROADMAP.md"])
    ["README.md"; "AGENTS.md"];
  List.iter (fun path ->
      let source = repo_file path in
      require source "diff --git separator is optional";
      require source "No newline at end of file")
    ["lib/par_code_config.ml"; "lib/par_code_setup.ml"]

let () =
  Alcotest.run "par_code_docs"
    [ "docs", [
        Alcotest.test_case "strategy and patch format" `Quick test_strategy;
        Alcotest.test_case "workflow example" `Quick test_workflow_example;
        Alcotest.test_case "MCP examples" `Quick test_mcp_examples;
        Alcotest.test_case "permissions example" `Quick test_permissions_example;
        Alcotest.test_case "PAR pin consistency" `Quick
          test_par_pin_consistency;
        Alcotest.test_case "follow-up doc coverage" `Quick
          test_followup_docs_coverage;
      ] ]
