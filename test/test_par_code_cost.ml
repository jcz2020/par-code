open Par

let with_temp_path f =
  let path = Filename.temp_file "par_cost_" ".db" in
  Sys.remove path;
  Fun.protect
    ~finally:(fun () ->
      List.iter (fun p -> if Sys.file_exists p then Sys.remove p)
        [ path; path ^ "-wal"; path ^ "-shm" ])
    (fun () -> f path)

let test_ledger_roundtrip () =
  with_temp_path (fun path ->
      Eio_main.run @@ fun _env ->
      Eio.Switch.run @@ fun sw ->
      let ledger = Par_code_cost.create ~path in
      Fun.protect
        ~finally:(fun () -> Par_code_cost.close ledger)
        (fun () ->
           let bus = Par_code_cost.make_event_bus ledger ~switch:sw in
           let task = Types.Task_id.create () in
           bus.Types.set_session_id_fn "session-a";
           bus.Types.publish_fn
             (Types.Llm_request_sent { task_id = task; model = "m" });
           bus.Types.publish_fn
             (Types.Llm_response_received
                { task_id = task;
                  usage =
                    { Types.prompt_tokens = 120;
                      completion_tokens = 30;
                      total_tokens = 150;
                      cached_tokens = 0;
                      cache_creation_input_tokens = 0;
                      cache_read_input_tokens = 0 } });
           let first =
             Par_code_cost.snapshot ledger ~session_id:"session-a"
           in
           Alcotest.(check int) "requests" 1 first.requests;
           Alcotest.(check int) "responses" 1 first.responses;
           Alcotest.(check int) "prompt" 120 first.prompt_tokens;
           Alcotest.(check int) "completion" 30 first.completion_tokens;
           Alcotest.(check int) "total" 150 first.total_tokens;
           Par_code_cost.set_current ledger;
           Fun.protect
             ~finally:(fun () -> Par_code_cost.clear_current ())
             (fun () ->
                let current =
                  Par_code_cost.current_snapshot ~session_id:"session-a"
                in
                Alcotest.(check int) "current total" 150 current.total_tokens));
      let reopened = Par_code_cost.create ~path in
      Fun.protect
        ~finally:(fun () -> Par_code_cost.close reopened)
        (fun () ->
           let snap = Par_code_cost.snapshot reopened ~session_id:"session-a" in
           Alcotest.(check int) "persisted" 150 snap.total_tokens;
           let other =
             Par_code_cost.snapshot reopened ~session_id:"unknown"
           in
           Alcotest.(check int) "isolated session" 0 other.total_tokens))

let test_cost_write_warning () =
  with_temp_path (fun path ->
    Eio_main.run @@ fun _env ->
    Eio.Switch.run @@ fun sw ->
    let ledger = Par_code_cost.create ~path in
    let warnings = ref [] in
    Par_code_ui.set_notification_hook (Some (fun n ->
      if n.kind = Warning then warnings := n.text :: !warnings));
    Fun.protect
      ~finally:(fun () ->
        Par_code_ui.set_notification_hook None;
        Par_code_cost.close ledger)
      (fun () ->
        let db = Sqlite3.db_open path in
        Sqlite3.Rc.check (Sqlite3.exec db
          "CREATE TRIGGER fail_cost BEFORE INSERT ON par_code_session_cost \
           BEGIN SELECT RAISE(ABORT, 'disk full'); END");
        ignore (Sqlite3.db_close db);
        let bus = Par_code_cost.make_event_bus ledger ~switch:sw in
        bus.set_session_id_fn "S";
        bus.publish_fn (Types.Llm_request_sent
          { task_id = Types.Task_id.create (); model = "local" });
        Alcotest.(check int) "no usage recorded" 0
          (Par_code_cost.snapshot ledger ~session_id:"S").requests;
        Alcotest.(check bool) "independent warning" true
          (match !warnings with
           | [msg] -> String.starts_with ~prefix:"Usage counters not saved" msg
           | _ -> false)))

let () =
  Alcotest.run "par_code_cost"
    [ "cost", [
        Alcotest.test_case "write warning" `Quick test_cost_write_warning;
        Alcotest.test_case "ledger roundtrip" `Quick test_ledger_roundtrip;
      ] ]
