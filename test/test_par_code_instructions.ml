open Par_code_instructions

let string_contains s sub =
  let len_s = String.length s and len_sub = String.length sub in
  let rec search i =
    if i + len_sub > len_s then false
    else if String.sub s i len_sub = sub then true
    else search (i + 1)
  in
  len_sub = 0 || search 0

let rec rm_rf path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | st ->
    if st.Unix.st_kind = Unix.S_DIR then begin
      Array.iter (fun e -> rm_rf (Filename.concat path e)) (Sys.readdir path);
      Unix.rmdir path
    end else Sys.remove path

let with_temp_dirs f =
  let root = Filename.temp_file "par_instr_" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  let config_dir = Filename.concat root "config" in
  let project_root = Filename.concat root "project" in
  Unix.mkdir config_dir 0o755;
  Unix.mkdir project_root 0o755;
  Fun.protect
    ~finally:(fun () -> rm_rf root)
    (fun () -> f ~root ~config_dir ~project_root)

let write_file path content =
  let oc = open_out_bin path in
  output_string oc content;
  close_out oc

let entry_paths entries = List.map (fun (e : entry) -> e.path) entries

let test_precedence_and_render () =
  with_temp_dirs (fun ~root:_ ~config_dir ~project_root ->
      write_file (Filename.concat config_dir "AGENTS.md") "GLOBAL_AGENT";
      write_file (Filename.concat config_dir "CLAUDE.md") "GLOBAL_CLAUDE";
      write_file (Filename.concat project_root "AGENTS.md") "PROJECT_AGENT";
      write_file (Filename.concat project_root "CLAUDE.md") "PROJECT_CLAUDE";
      let entries = load ~project_root ~config_dir in
      Alcotest.(check (list string)) "user then project order"
        [ Filename.concat config_dir "AGENTS.md";
          Filename.concat config_dir "CLAUDE.md";
          Filename.concat project_root "AGENTS.md";
          Filename.concat project_root "CLAUDE.md" ]
        (entry_paths entries);
      Alcotest.(check bool) "nothing truncated" true
        (List.for_all (fun (e : entry) -> not e.truncated) entries);
      match render ~project_root ~config_dir () with
      | None -> Alcotest.fail "expected rendered instructions"
      | Some rendered ->
        Alcotest.(check bool) "global agent included" true
          (string_contains rendered "GLOBAL_AGENT");
        Alcotest.(check bool) "global claude included" true
          (string_contains rendered "GLOBAL_CLAUDE");
        Alcotest.(check bool) "project agent included" true
          (string_contains rendered "PROJECT_AGENT");
        Alcotest.(check bool) "project claude included" true
          (string_contains rendered "PROJECT_CLAUDE");
        let pos needle =
          let rec find i =
            if i + String.length needle > String.length rendered then -1
            else if String.sub rendered i (String.length needle) = needle then i
            else find (i + 1)
          in
          find 0
        in
        Alcotest.(check bool) "project content appears after user content" true
          (pos "GLOBAL_AGENT" >= 0 && pos "PROJECT_AGENT" > pos "GLOBAL_AGENT");
        Alcotest.(check bool) "heading present" true
          (string_contains rendered "## Project & User Instructions"))

let test_empty_when_missing () =
  with_temp_dirs (fun ~root:_ ~config_dir ~project_root ->
      Alcotest.(check int) "no entries" 0
        (List.length (load ~project_root ~config_dir));
      Alcotest.(check bool) "render is None" true
        (render ~project_root ~config_dir () = None);
      Alcotest.(check int) "no loaded paths" 0
        (List.length (loaded_paths ~project_root ~config_dir ())))

let test_skips_symlink_and_binary () =
  with_temp_dirs (fun ~root ~config_dir ~project_root ->
      let outside = Filename.concat root "outside.txt" in
      write_file outside "OUTSIDE_SECRET";
      Unix.symlink outside (Filename.concat project_root "AGENTS.md");
      write_file (Filename.concat project_root "CLAUDE.md")
        "binary\000content";
      let entries = load ~project_root ~config_dir in
      Alcotest.(check int) "symlink and binary skipped" 0 (List.length entries);
      Alcotest.(check bool) "render is None" true
        (render ~project_root ~config_dir () = None))

let test_caps_file_and_total () =
  with_temp_dirs (fun ~root:_ ~config_dir ~project_root ->
      let chunk = String.make (30 * 1024) 'a' in
      write_file (Filename.concat config_dir "AGENTS.md") chunk;
      write_file (Filename.concat config_dir "CLAUDE.md") chunk;
      write_file (Filename.concat project_root "AGENTS.md") chunk;
      write_file (Filename.concat project_root "CLAUDE.md") chunk;
      let entries = load ~project_root ~config_dir in
      Alcotest.(check int) "three entries fit under total cap"
        3 (List.length entries);
      let lengths = List.map (fun (e : entry) -> String.length e.content) entries in
      Alcotest.(check int) "first full 30K" (30 * 1024) (List.nth lengths 0);
      Alcotest.(check int) "second full 30K" (30 * 1024) (List.nth lengths 1);
      Alcotest.(check int) "third capped at remaining total"
        (max_total_bytes - 60 * 1024) (List.nth lengths 2);
      let third = List.nth entries 2 in
      Alcotest.(check bool) "third marked truncated" true third.truncated;
      Alcotest.(check bool) "total never exceeds cap" true
        (List.fold_left (fun acc (e : entry) -> acc + String.length e.content) 0 entries
         <= max_total_bytes))

let test_truncates_utf8_on_codepoint_boundary () =
  with_temp_dirs (fun ~root:_ ~config_dir ~project_root ->
      let chinese = String.concat "" (List.init 12000 (fun _ -> "\xe4\xb8\xad")) in
      write_file (Filename.concat project_root "AGENTS.md") chinese;
      match load ~project_root ~config_dir with
      | [ entry ] ->
        Alcotest.(check bool) "truncated" true entry.truncated;
        Alcotest.(check bool) "byte length within cap" true
          (String.length entry.content <= max_file_bytes);
        let chars = Par_code_text.char_count entry.content in
        Alcotest.(check int) "ends on a whole Chinese codepoint"
          (max_file_bytes / 3) chars
      | _ -> Alcotest.fail "expected one truncated entry")

let () =
  Alcotest.run "par_code_instructions"
    [ "instructions", [
        Alcotest.test_case "precedence and render" `Quick
          test_precedence_and_render;
        Alcotest.test_case "empty when missing" `Quick
          test_empty_when_missing;
        Alcotest.test_case "skips symlink and binary" `Quick
          test_skips_symlink_and_binary;
        Alcotest.test_case "caps file and total" `Quick
          test_caps_file_and_total;
        Alcotest.test_case "truncates UTF-8 on boundary" `Quick
          test_truncates_utf8_on_codepoint_boundary;
      ] ]
