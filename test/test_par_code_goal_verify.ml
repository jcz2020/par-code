let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun n -> rm_rf (Filename.concat path n));
      Unix.rmdir path
    end else Sys.remove path

let with_temp_dir f =
  let dir = Filename.temp_file "par_goal_verify_" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)

let test_run_and_timeout () =
  with_temp_dir (fun dir ->
      let old_home = Sys.getenv_opt "HOME" in
      let old_auto = Sys.getenv_opt "PAR_EMBEDDING_AUTO_DETECT" in
      Unix.putenv "HOME" dir;
      Unix.putenv "PAR_EMBEDDING_AUTO_DETECT" "off";
      Fun.protect
        ~finally:(fun () ->
          (match old_home with
           | Some v -> Unix.putenv "HOME" v
           | None -> Unix.putenv "HOME" "");
          (match old_auto with
           | Some v -> Unix.putenv "PAR_EMBEDDING_AUTO_DETECT" v
           | None -> Unix.putenv "PAR_EMBEDDING_AUTO_DETECT" ""))
        (fun () ->
           match
             Par.Workspace.of_dir dir
           with
           | Error _ -> Alcotest.fail "workspace construction failed"
           | Ok workspace ->
             let cfg =
               { Par_code_config.default with
                 api_key = "test-key";
                 model = "gpt-4o";
                 db_uri =
                   Some (Filename.concat dir "par.db");
                 embedding_model = None }
             in
             Par_code_setup.setup_runtime cfg ~workspace
               ~f:(fun rt _mem_db ->
                  (match
                     Par_code_goal_verify.run ~rt
                       ~command:"printf hello"
                       ~timeout:2.0 ~is_cancelled:(fun () -> false) ()
                   with
                   | Par_code_goal_verify.Exited (0, out) ->
                     Alcotest.(check string) "output" "hello" out
                   | Exited (code, out) ->
                     Alcotest.failf "unexpected exit %d: %s" code out
                   | Timed_out _ -> Alcotest.fail "short command timed out"
                   | Cancelled _ -> Alcotest.fail "short command cancelled"
                   | Unavailable msg ->
                     Alcotest.failf "verification unavailable: %s" msg);
                  (match
                     Par_code_goal_verify.run ~rt
                       ~command:"sleep 2"
                       ~timeout:0.1 ~is_cancelled:(fun () -> false) ()
                   with
                   | Par_code_goal_verify.Timed_out _ -> ()
                   | _ -> Alcotest.fail "sleep should time out");
                  let t0 = Unix.gettimeofday () in
                  (match
                     Par_code_goal_verify.run ~rt
                       ~command:"sleep 2 | cat"
                       ~timeout:0.1 ~is_cancelled:(fun () -> false) ()
                   with
                   | Par_code_goal_verify.Timed_out _ ->
                     Alcotest.(check bool) "pipeline timeout returns promptly" true
                       (Unix.gettimeofday () -. t0 < 1.5)
                   | _ -> Alcotest.fail "pipeline should time out");
                  let started = Filename.concat dir "child-started" in
                  let marker = Filename.concat dir "child-survived" in
                  let cmd =
                    Printf.sprintf
                      "(echo started > '%s'; sleep 0.6; touch '%s') & sleep 30"
                      started marker
                  in
                  (match
                     Par_code_goal_verify.run ~rt ~command:cmd
                       ~timeout:0.3 ~is_cancelled:(fun () -> false) ()
                   with
                   | Par_code_goal_verify.Timed_out _ -> ()
                   | _ -> Alcotest.fail "background child command should time out");
                  Alcotest.(check bool) "background child started" true
                    (Sys.file_exists started);
                  Unix.sleepf 0.7;
                  Alcotest.(check bool) "background child was killed with the group" false
                    (Sys.file_exists marker);
                  (match
                     Par_code_goal_verify.run ~rt
                       ~command:
                         "head -c 40000 /dev/zero | base64; head -c 40000 /dev/zero | base64 >&2"
                       ~timeout:5.0 ~is_cancelled:(fun () -> false) ()
                   with
                   | Par_code_goal_verify.Exited (0, out) ->
                     Alcotest.(check bool) "combined output capped at 32 KiB" true
                       (String.length out <= 32 * 1024);
                     Alcotest.(check bool) "combined truncation is visible" true
                       (let needle = "truncated" in
                        let rec contains i =
                          if i + String.length needle > String.length out then false
                          else if String.sub out i (String.length needle) = needle then true
                          else contains (i + 1)
                        in
                        contains 0)
                   | _ -> Alcotest.fail "output-cap command failed");
                  (match
                     Par_code_goal_verify.run ~rt
                       ~command:"head -c 40000 /dev/zero"
                       ~timeout:5.0 ~is_cancelled:(fun () -> false) ()
                   with
                   | Par_code_goal_verify.Exited (0, out) ->
                     Alcotest.(check bool) "single-stream output capped at 32 KiB" true
                       (String.length out <= 32 * 1024);
                     Alcotest.(check bool) "single-stream truncation is visible" true
                       (let needle = "truncated" in
                        let rec contains i =
                          if i + String.length needle > String.length out then false
                          else if String.sub out i (String.length needle) = needle then true
                          else contains (i + 1)
                        in
                        contains 0)
                   | _ -> Alcotest.fail "single-stream output-cap command failed"))
               ()))

let () =
  Alcotest.run "par_code_goal_verify"
    [ "goal_verify", [
        Alcotest.test_case "run and timeout" `Quick test_run_and_timeout;
      ] ]
