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

let open_ok ?embedding_fn ?dimension () =
  match Par_code_memory.open_db ?embedding_fn ?dimension () with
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

let test_embedding_without_vec0_does_not_break_add () =
  with_temp_home (fun ~tmpdir ->
      let old_cwd = Sys.getcwd () in
      let old_vec = Sys.getenv_opt "PAR_VEC_EXTENSION_PATH" in
      Sys.chdir tmpdir;
      Unix.putenv "PAR_VEC_EXTENSION_PATH" "/nonexistent/vec0.so";
      Fun.protect
        ~finally:(fun () ->
          Sys.chdir old_cwd;
          (match old_vec with
           | Some v -> Unix.putenv "PAR_VEC_EXTENSION_PATH" v
           | None -> Unix.putenv "PAR_VEC_EXTENSION_PATH" ""))
        (fun () ->
           let embed_fn _ = Ok [ Array.of_list [ 0.1; 0.2; 0.3 ] ] in
           let db = open_ok ~embedding_fn:embed_fn ~dimension:3 () in
           Fun.protect
             ~finally:(fun () -> Par_code_memory.close db)
             (fun () ->
                let id =
                  add_mem db ~project_id:"p" ~kind:Gotcha
                    ~content:"auth module has a race condition"
                    ~summary:"auth race"
                in
                Alcotest.(check bool) "add returned id" true (id <> "");
                Alcotest.(check int) "list sees memory" 1
                  (List.length (summaries db ~project_id:"p"));
                Alcotest.(check int) "fts recall still works" 1
                  (List.length
                     (recall_ok db ~project_id:"p" ~query:"auth"));
                Alcotest.(check (option int)) "no vec table exposed" None
                  (Par_code_memory.vector_dimension db);
                (match
                   Par_code_memory.sync_embedding_index db
                     ~embedding_fn:embed_fn ~base_url:"http://mock/v1"
                     ~model:"mock-embed" ~dimension:3
                 with
                 | Error (`Db_error _) -> ()
                 | Ok n ->
                   Alcotest.failf "sync should fail without vec0, got %d" n))))

let raw_int db sql =
  let stmt = Sqlite3.prepare db sql in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
    (fun () ->
       match Sqlite3.step stmt with
       | Sqlite3.Rc.ROW -> Sqlite3.column_int stmt 0
       | _ -> -1)

let raw_text db sql =
  let stmt = Sqlite3.prepare db sql in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
    (fun () ->
       match Sqlite3.step stmt with
       | Sqlite3.Rc.ROW -> Sqlite3.column_text stmt 0
       | _ -> "")

let find_vec_extension () =
  match Sys.getenv_opt "PAR_VEC_EXTENSION_PATH" with
  | Some path when Sys.file_exists path -> Some path
  | _ ->
    List.find_opt Sys.file_exists
      [ "_build/default/bin/vec0.so"; "../bin/vec0.so";
        "_build/default/bin/vec0.dylib"; "../bin/vec0.dylib" ]

(* sqlite3-ocaml compiles with SQLITE3_DISABLE_LOADABLE_EXTENSIONS on macOS,
   where enable_load_extension consequently raises Failure; only run the real
   vec0 sync assertions on hosts whose SQLite binding can load extensions. *)
let sqlite_loadable_extensions_supported () =
  try
    let db = Sqlite3.db_open ":memory:" in
    Fun.protect
      ~finally:(fun () -> ignore (Sqlite3.db_close db))
      (fun () ->
         let ok = Sqlite3.enable_load_extension db true in
         ignore (Sqlite3.enable_load_extension db false);
         ok)
  with _ -> false

let with_vec_extension f =
  if not (sqlite_loadable_extensions_supported ()) then ()
  else
    match Sys.getenv_opt "PAR_VEC_EXTENSION_PATH" with
    | Some path when Sys.file_exists path -> f ()
    | _ ->
      (match find_vec_extension () with
       | None -> ()
       | Some path ->
         let old = Sys.getenv_opt "PAR_VEC_EXTENSION_PATH" in
         Unix.putenv "PAR_VEC_EXTENSION_PATH" path;
         Fun.protect
           ~finally:(fun () ->
             match old with
             | Some v -> Unix.putenv "PAR_VEC_EXTENSION_PATH" v
             | None -> Unix.putenv "PAR_VEC_EXTENSION_PATH" "")
           f)

let test_vector_index_sync_and_rebuild () =
  with_vec_extension (fun () ->
    with_temp_home (fun ~tmpdir:_ ->
        let vec_of dim s =
          let relevant =
            string_contains s "auth" || string_contains s "认证"
          in
          Array.init dim (fun i ->
              if relevant then (if i = 0 then 1.0 else 0.0)
              else if i = 1 then 1.0
              else 0.0)
        in
        let calls = ref [] in
        let embed8 texts =
          calls := !calls @ texts;
          Ok (List.map (vec_of 8) texts)
        in
        let seed = open_ok ~dimension:8 () in
        ignore
          (add_mem seed ~project_id:"p" ~kind:Gotcha
             ~content:"auth module has a race condition"
             ~summary:"auth race");
        Par_code_memory.close seed;
        let db = open_ok ~embedding_fn:embed8 ~dimension:8 () in
        Alcotest.(check (option int)) "vec dimension 8" (Some 8)
          (Par_code_memory.vector_dimension db);
        Alcotest.(check int) "no semantic hit before sync" 0
          (List.length (recall_ok db ~project_id:"p" ~query:"认证"));
        (match
           Par_code_memory.sync_embedding_index db ~embedding_fn:embed8
             ~base_url:"http://mock/v1" ~model:"embed-a" ~dimension:8
         with
         | Ok n -> Alcotest.(check int) "first sync embeds one row" 1 n
         | Error (`Db_error msg) -> failf "first sync failed: %s" msg);
        let hits = recall_ok db ~project_id:"p" ~query:"认证" in
        Alcotest.(check bool) "semantic recall via vec0" true
          (List.exists
             (fun (m : Par_code_memory.memory) ->
                m.summary = "auth race")
             hits);
        let raw = Par_code_memory.raw_db db in
        Alcotest.(check int) "one vector row" 1
          (raw_int raw "SELECT count(*) FROM memory_entries_vec");
        Alcotest.(check string) "state model recorded" "embed-a"
          (raw_text raw
             "SELECT model FROM par_code_embedding_state WHERE id = 1");
        calls := [];
        (match
           Par_code_memory.sync_embedding_index db ~embedding_fn:embed8
             ~base_url:"http://mock/v1" ~model:"embed-b" ~dimension:8
         with
         | Ok n -> Alcotest.(check int) "model change re-embeds all" 1 n
         | Error (`Db_error msg) -> failf "model switch sync failed: %s" msg);
        Alcotest.(check int) "embedding called for new model" 1
          (List.length !calls);
        Alcotest.(check string) "state model updated" "embed-b"
          (raw_text raw
             "SELECT model FROM par_code_embedding_state WHERE id = 1");
        Par_code_memory.close db;
        let embed4 texts = Ok (List.map (vec_of 4) texts) in
        let db4 = open_ok ~embedding_fn:embed4 ~dimension:4 () in
        Fun.protect
          ~finally:(fun () -> Par_code_memory.close db4)
          (fun () ->
             Alcotest.(check (option int)) "dimension switch rebuilds vec table" (Some 4)
               (Par_code_memory.vector_dimension db4);
             (match
                Par_code_memory.sync_embedding_index db4 ~embedding_fn:embed4
                  ~base_url:"http://mock/v1" ~model:"embed-b" ~dimension:4
              with
              | Ok n -> Alcotest.(check int) "dimension change re-embeds" 1 n
              | Error (`Db_error msg) -> failf "dimension switch sync failed: %s" msg);
             let hits4 = recall_ok db4 ~project_id:"p" ~query:"认证" in
             Alcotest.(check bool) "semantic recall after dimension switch" true
               (List.exists
                  (fun (m : Par_code_memory.memory) ->
                     m.summary = "auth race")
                  hits4);
             let raw4 = Par_code_memory.raw_db db4 in
             Alcotest.(check int) "one vector row after rebuild" 1
               (raw_int raw4 "SELECT count(*) FROM memory_entries_vec");
             Alcotest.(check int) "state dimension updated" 4
               (raw_int raw4
                  "SELECT dimension FROM par_code_embedding_state WHERE id = 1"))))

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
        Alcotest.test_case "embedding without vec0 does not break add" `Quick
          test_embedding_without_vec0_does_not_break_add;
        Alcotest.test_case "vector index sync and rebuild" `Quick
          test_vector_index_sync_and_rebuild;
      ] ]
