(* test_par_code_memory_eval.ml — deterministic evaluation of the memory
   subsystem: persistence across reopen, project isolation, Chinese substring
   recall, embedding-failure fallback, and memory-index injection. *)

let failf fmt = Printf.ksprintf (fun s -> Alcotest.fail s) fmt

let string_contains s sub =
  let len_s = String.length s and len_sub = String.length sub in
  let rec search i =
    if i + len_sub > len_s then false
    else if String.sub s i len_sub = sub then true
    else search (i + 1)
  in
  len_sub = 0 || search 0

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Array.iter (fun e -> rm_rf (Filename.concat path e)) (Sys.readdir path);
      Unix.rmdir path
    end else Sys.remove path

let with_temp_home f =
  let tmpdir = Filename.temp_file "par_mem_eval_" "" in
  Sys.remove tmpdir;
  Unix.mkdir tmpdir 0o755;
  let old_home = Sys.getenv_opt "HOME" in
  Unix.putenv "HOME" tmpdir;
  Fun.protect
    ~finally:(fun () ->
      (match old_home with Some h -> Unix.putenv "HOME" h | None -> Unix.putenv "HOME" "");
      rm_rf tmpdir)
    (fun () -> f ~tmpdir)

let open_ok ?embedding_fn () =
  match Par_code_memory.open_db ?embedding_fn () with
  | Ok db -> db
  | Error (`Db_error msg) -> failf "open_db failed: %s" msg

let add_mem db ~project_id ~kind ~content ~summary =
  match Par_code_memory.add db ~project_id ~kind ~content ~summary
          ~citations:[] ~source:`Manual with
  | Ok id -> id
  | Error (`Db_error msg) -> failf "add failed: %s" msg

let summaries db ~project_id =
  match Par_code_memory.list db ~project_id () with
  | Ok ms -> List.map (fun (m : Par_code_memory.memory) -> m.summary) ms
  | Error (`Db_error msg) -> failf "list failed: %s" msg

let recall_ok db ~project_id ~query =
  match Par_code_memory.recall db ~project_id ~query () with
  | Ok ms -> ms
  | Error (`Db_error msg) -> failf "recall(%s) failed: %s" query msg

let test_reopen_and_scope_isolation () =
  with_temp_home (fun ~tmpdir:_ ->
      let db = open_ok () in
      ignore (add_mem db ~project_id:"project-a" ~kind:Convention
                ~content:"OCaml uses two-space indentation"
                ~summary:"indent convention");
      ignore (add_mem db ~project_id:"project-a" ~kind:Convention
                ~content:"Always run dune runtest before commit"
                ~summary:"test convention");
      ignore (add_mem db ~project_id:"project-b" ~kind:Preference
                ~content:"Beta project prefers tabs"
                ~summary:"tab convention");
      Par_code_memory.close db;
      let db2 = open_ok () in
      Fun.protect
        ~finally:(fun () -> Par_code_memory.close db2)
        (fun () ->
           Alcotest.(check (list string)) "project-a memories survive reopen"
             [ "test convention"; "indent convention" ]
             (summaries db2 ~project_id:"project-a");
           Alcotest.(check (list string)) "project-b isolated"
             [ "tab convention" ] (summaries db2 ~project_id:"project-b");
           let hits = recall_ok db2 ~project_id:"project-a" ~query:"indentation" in
           Alcotest.(check int) "one recall hit" 1 (List.length hits);
           Alcotest.(check string) "correct memory"
             "indent convention" (List.hd hits).Par_code_memory.summary;
           Alcotest.(check int) "no cross-project recall" 0
             (List.length (recall_ok db2 ~project_id:"project-a" ~query:"tabs"))))

let test_chinese_substring_recall () =
  with_temp_home (fun ~tmpdir:_ ->
      let db = open_ok () in
      Fun.protect
        ~finally:(fun () -> Par_code_memory.close db)
        (fun () ->
           ignore (add_mem db ~project_id:"cn" ~kind:Convention
                     ~content:"项目统一使用两空格缩进，不要使用制表符"
                     ~summary:"缩进约定");
           List.iter
             (fun query ->
                let hits = recall_ok db ~project_id:"cn" ~query in
                Alcotest.(check bool)
                  (Printf.sprintf "Chinese query %s finds the memory" query)
                  true
                  (List.exists
                     (fun (m : Par_code_memory.memory) ->
                        m.summary = "缩进约定")
                     hits))
             [ "缩进"; "两空格"; "制表符" ];
           Alcotest.(check int) "unrelated Chinese query returns none" 0
             (List.length (recall_ok db ~project_id:"cn" ~query:"完全无关"))))

let test_embedding_failure_falls_back_to_fts () =
  with_temp_home (fun ~tmpdir:_ ->
      let failing_embedding _ = Error "embedding endpoint offline" in
      let db = open_ok ~embedding_fn:failing_embedding () in
      Fun.protect
        ~finally:(fun () -> Par_code_memory.close db)
        (fun () ->
           ignore (add_mem db ~project_id:"p" ~kind:Gotcha
                     ~content:"auth module has a race condition"
                     ~summary:"auth race");
           ignore (add_mem db ~project_id:"p" ~kind:Convention
                     ~content:"项目统一使用两空格缩进"
                     ~summary:"中文缩进");
           let english = recall_ok db ~project_id:"p" ~query:"auth" in
           Alcotest.(check bool) "English FTS fallback works" true
             (List.exists
                (fun (m : Par_code_memory.memory) -> m.summary = "auth race")
                english);
           let chinese = recall_ok db ~project_id:"p" ~query:"缩进" in
           Alcotest.(check bool) "Chinese substring fallback works" true
             (List.exists
                (fun (m : Par_code_memory.memory) -> m.summary = "中文缩进")
                chinese)))

let test_index_injection_contains_memories () =
  with_temp_home (fun ~tmpdir:_ ->
      let db = open_ok () in
      Fun.protect
        ~finally:(fun () -> Par_code_memory.close db)
        (fun () ->
           ignore (add_mem db ~project_id:"p" ~kind:Convention
                     ~content:"Use two spaces" ~summary:"indent convention");
           ignore (add_mem db ~project_id:"p" ~kind:Gotcha
                     ~content:"DB rewrite is slow" ~summary:"slow save gotcha");
           let index = Par_code_memory.render_index db ~project_id:"p" in
           List.iter
             (fun needle ->
                Alcotest.(check bool) ("index contains " ^ needle) true
                  (string_contains index needle))
             [ "## Conventions"; "## Gotchas"; "indent convention";
               "slow save gotcha" ]))

let () =
  Alcotest.run "par_code_memory_eval"
    [ "memory_eval", [
        Alcotest.test_case "reopen and scope isolation" `Quick
          test_reopen_and_scope_isolation;
        Alcotest.test_case "Chinese substring recall" `Quick
          test_chinese_substring_recall;
        Alcotest.test_case "embedding failure falls back to FTS" `Quick
          test_embedding_failure_falls_back_to_fts;
        Alcotest.test_case "index injection" `Quick
          test_index_injection_contains_memories;
      ] ]
