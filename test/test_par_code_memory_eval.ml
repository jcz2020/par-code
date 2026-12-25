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

let open_ok ?embedding_fn ?embedding_model ?dimension () =
  match
    Par_code_memory.open_db ?embedding_fn ?embedding_model ?dimension ()
  with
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
                   Par_code_memory.rebuild_embedding_index db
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
        ignore
          (add_mem seed ~project_id:"p" ~kind:Convention
             ~content:"认证流程需要审计"
             ~summary:"auth audit");
        Par_code_memory.close seed;
        let db =
          open_ok ~embedding_fn:embed8 ~embedding_model:"embed-a" ~dimension:8 ()
        in
        Alcotest.(check (option int)) "vec dimension 8" (Some 8)
          (Par_code_memory.vector_dimension db);
        Alcotest.(check int) "backfill embedded both legacy memories" 2
          (List.length !calls);
        let hits = recall_ok db ~project_id:"p" ~query:"认证" in
        Alcotest.(check bool) "semantic recall via vec0" true
          (List.exists
             (fun (m : Par_code_memory.memory) ->
                m.summary = "auth race")
             hits);
        Alcotest.(check bool) "semantic recall includes second memory" true
          (List.exists
             (fun (m : Par_code_memory.memory) ->
                m.summary = "auth audit")
             hits);
        let raw = Par_code_memory.raw_db db in
        Alcotest.(check int) "two vector rows after backfill" 2
          (raw_int raw "SELECT count(*) FROM memory_entries_vec");
        Alcotest.(check int) "two memory rows survive" 2
          (raw_int raw "SELECT count(*) FROM memory_entries");
        Alcotest.(check string) "PAR metadata model recorded" "embed-a"
          (raw_text raw
             "SELECT value FROM memory_store_meta WHERE key = 'embedding_model'");
        Par_code_memory.close db;
        calls := [];
        let db =
          open_ok ~embedding_fn:embed8 ~embedding_model:"embed-b" ~dimension:8 ()
        in
        let raw2 = Par_code_memory.raw_db db in
        Alcotest.(check int) "embedding called for both memories on new model" 2
          (List.length !calls);
        Alcotest.(check string) "PAR metadata model updated" "embed-b"
          (raw_text raw2
             "SELECT value FROM memory_store_meta WHERE key = 'embedding_model'");
        Par_code_memory.close db;
        let embed4 texts = Ok (List.map (vec_of 4) texts) in
        let db4 =
          open_ok ~embedding_fn:embed4 ~embedding_model:"embed-b" ~dimension:4 ()
        in
        Fun.protect
          ~finally:(fun () -> Par_code_memory.close db4)
          (fun () ->
             Alcotest.(check (option int)) "dimension switch rebuilds vec table" (Some 4)
               (Par_code_memory.vector_dimension db4);
             let hits4 = recall_ok db4 ~project_id:"p" ~query:"认证" in
             Alcotest.(check bool) "semantic recall after dimension switch" true
               (List.exists
                  (fun (m : Par_code_memory.memory) ->
                     m.summary = "auth race")
                  hits4);
             let raw4 = Par_code_memory.raw_db db4 in
             Alcotest.(check int) "two vector rows after rebuild" 2
               (raw_int raw4 "SELECT count(*) FROM memory_entries_vec");
             Alcotest.(check string) "PAR metadata dimension updated" "4"
               (raw_text raw4
                  "SELECT value FROM memory_store_meta WHERE key = 'embedding_dimension'"))))

let test_backfill_failure_falls_back_to_keyword () =
  with_vec_extension (fun () ->
    with_temp_home (fun ~tmpdir:_ ->
      let seed = open_ok ~dimension:8 () in
      ignore
        (add_mem seed ~project_id:"p" ~kind:Gotcha
           ~content:"auth module has a race condition"
           ~summary:"auth race");
      ignore
        (add_mem seed ~project_id:"p" ~kind:Convention
           ~content:"项目统一使用两空格缩进"
           ~summary:"indent rule");
      Par_code_memory.close seed;
      let failing _ = Error "embedding endpoint offline" in
      (match
         Par_code_memory.open_db ~embedding_fn:failing ~embedding_model:"embed-x"
           ~dimension:8 ()
       with
       | Error (`Db_error msg) ->
         Alcotest.(check bool) "error explains backfill failure" true
           (string_contains msg "embedding backfill")
       | Ok _ -> Alcotest.fail "open must fail when backfilling old memories fails");
      let keyword = open_ok () in
      Fun.protect
        ~finally:(fun () -> Par_code_memory.close keyword)
        (fun () ->
           Alcotest.(check int) "memories remain after failed backfill" 2
             (List.length (summaries keyword ~project_id:"p"));
           Alcotest.(check bool) "keyword recall still works" true
             (List.exists
                (fun (m : Par_code_memory.memory) -> m.summary = "auth race")
                (recall_ok keyword ~project_id:"p" ~query:"auth")))))

let test_bounded_backfill_stays_pending () =
  with_vec_extension (fun () ->
    with_temp_home (fun ~tmpdir:_ ->
      (* Seed rows without vectors. *)
      let seed = open_ok ~dimension:8 () in
      List.iter
        (fun i ->
           ignore
             (add_mem seed ~project_id:"p" ~kind:Gotcha
                ~content:(Printf.sprintf "memory number %d" i)
                ~summary:(Printf.sprintf "summary %d" i)))
        [ 1; 2; 3 ];
      Par_code_memory.close seed;
      let embed8 texts =
        Ok
          (List.map
             (fun s ->
                Array.init 8 (fun i ->
                    if string_contains s "memory" then (if i = 0 then 1.0 else 0.0)
                    else 0.0))
                texts)
      in
      (* A gap above the automatic bound is not rebuilt on start: the store
         stays usable on keywords and says what is pending. *)
      let pending =
        match
          Par_code_memory.open_db ~embedding_fn:embed8
            ~embedding_model:"embed-bounded" ~dimension:8 ~max_auto_backfill:2 ()
        with
        | Ok db ->
          let n = Par_code_memory.pending_backfill db in
          let note = Par_code_memory.backfill_note db in
          Par_code_memory.close db;
          (n, note)
        | Error (`Db_error msg) -> failf "bounded open failed: %s" msg
      in
      Alcotest.(check int) "gap above the bound stays pending" 3 (fst pending);
      Alcotest.(check bool) "the pending gap is explained" true
        (match snd pending with
         | Some note -> string_contains note "par memory reindex"
         | None -> false);
      (* An explicit rebuild finishes the job. *)
      let rebuilt =
        match
          Par_code_memory.open_db ~embedding_fn:embed8
            ~embedding_model:"embed-bounded" ~dimension:8 ~force_rebuild:true ()
        with
        | Ok db ->
          let n = Par_code_memory.pending_backfill db in
          let note = Par_code_memory.backfill_note db in
          Par_code_memory.close db;
          (n, note)
        | Error (`Db_error msg) -> failf "forced open failed: %s" msg
      in
      Alcotest.(check int) "forced rebuild clears the pending count" 0
        (fst rebuilt);
      Alcotest.(check bool) "the rebuild is reported with its size" true
        (match snd rebuilt with
         | Some note -> string_contains note "backfilled 3 memories"
         | None -> false)))

let test_full_rebuild_budget () =
  with_vec_extension (fun () ->
    with_temp_home (fun ~tmpdir:_ ->
      let rows = ref 0 in
      let embed texts =
        rows := !rows + List.length texts;
        Ok (List.map (fun _ -> Array.make 8 1.) texts)
      in
      let add db content =
        ignore (add_mem db ~project_id:"p" ~kind:Gotcha ~content ~summary:content)
      in
      let check ?(force=false) model ~pending ~expected =
        rows := 0;
        let db =
          match Par_code_memory.open_db ~embedding_fn:embed ~embedding_model:model
                  ~dimension:8 ~max_auto_backfill:2 ~force_rebuild:force () with
          | Ok db -> db
          | Error (`Db_error msg) -> failf "open %s failed: %s" model msg
        in
        Fun.protect ~finally:(fun () -> Par_code_memory.close db) (fun () ->
          Alcotest.(check int) "actual embedded rows" expected !rows;
          Alcotest.(check int) "pending vectors" pending
            (Par_code_memory.pending_backfill db);
          if pending > 0 then begin
            let note = Option.value ~default:"" (Par_code_memory.backfill_note db) in
            Alcotest.(check bool) "reports total work" true
              (string_contains note "full rebuild: 3 rows");
            Alcotest.(check bool) "keyword recall stays usable" true
              (List.exists (fun (m : Par_code_memory.memory) -> m.summary = "third")
                 (recall_ok db ~project_id:"p" ~query:"third"))
          end)
      in
      let seed = open_ok ~dimension:8 () in
      List.iter (add seed) ["first"; "second"];
      Par_code_memory.close seed;
      check "first-model" ~pending:0 ~expected:2;
      let extra = open_ok ~dimension:8 () in
      add extra "third";
      Par_code_memory.close extra;
      check "first-model" ~pending:1 ~expected:0;
      check ~force:true "first-model" ~pending:0 ~expected:3;
      check "first-model" ~pending:0 ~expected:0;
      check ~force:true "first-model" ~pending:0 ~expected:3;
      check "second-model" ~pending:3 ~expected:0;
      check "first-model" ~pending:0 ~expected:0;
      check ~force:true "second-model" ~pending:0 ~expected:3;
      check "second-model" ~pending:0 ~expected:0))

let test_infer_dimension_from_first_write () =
  with_vec_extension (fun () ->
    with_temp_home (fun ~tmpdir:_ ->
        let embed8 texts =
          Ok
            (List.map
               (fun s -> Array.init 8 (fun i -> if string_contains s "auth" then (if i = 0 then 1.0 else 0.0) else if i = 1 then 1.0 else 0.0))
               texts)
        in
        let db =
          match
            Par_code_memory.open_db ~embedding_fn:embed8
              ~embedding_model:"embed-infer" ~infer_dimension:true ()
          with
          | Ok db -> db
          | Error (`Db_error msg) -> failf "infer open failed: %s" msg
        in
        Fun.protect
          ~finally:(fun () -> Par_code_memory.close db)
          (fun () ->
             ignore
               (add_mem db ~project_id:"p" ~kind:Gotcha
                  ~content:"auth module has a race condition"
                  ~summary:"auth race");
             Alcotest.(check (option int)) "dimension inferred from vector" (Some 8)
               (Par_code_memory.vector_dimension db);
             let raw = Par_code_memory.raw_db db in
             Alcotest.(check string) "meta records inferred dimension" "8"
               (raw_text raw
                  "SELECT value FROM memory_store_meta WHERE key = 'embedding_dimension'");
             Alcotest.(check int) "vector row inserted" 1
               (raw_int raw "SELECT count(*) FROM memory_entries_vec");
             Alcotest.(check bool) "semantic recall works after inference" true
               (List.exists
                  (fun (m : Par_code_memory.memory) -> m.summary = "auth race")
                  (recall_ok db ~project_id:"p" ~query:"认证")))))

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
        Alcotest.test_case "backfill failure falls back to keyword" `Quick
          test_backfill_failure_falls_back_to_keyword;
        Alcotest.test_case "infer dimension from first write" `Quick
          test_infer_dimension_from_first_write;
        Alcotest.test_case "bounded backfill stays pending" `Quick
          test_bounded_backfill_stays_pending;
        Alcotest.test_case "full rebuild budget and forced refresh" `Quick
          test_full_rebuild_budget;
      ] ]
