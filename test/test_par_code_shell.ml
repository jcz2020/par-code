(* test_par_code_shell.ml — process transport cancellation and error mapping. *)

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun n -> rm_rf (Filename.concat path n));
      Unix.rmdir path
    end else Sys.remove path

let with_temp_dir f =
  let dir = Filename.temp_file "par_shell_test_" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)

let contains hay needle =
  let hn = String.length hay and nn = String.length needle in
  let rec go i =
    if i + nn > hn then false
    else String.sub hay i nn = needle || go (i + 1)
  in
  nn = 0 || go 0

let with_eio f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  f ~env ~sw

let run_shell ~env ~sw ?(grace_seconds = 2.0) ?(cancelled = fun () -> false)
    argv =
  Par_code_shell.run_streaming ~sw
    ~process_mgr:(Eio.Stdenv.process_mgr env)
    ~cwd:(Eio.Stdenv.cwd env)
    ~sleep:(Eio.Time.sleep (Eio.Stdenv.clock env))
    ~grace_seconds ~cancelled argv

let test_missing_executable_is_readable () =
  with_eio (fun ~env ~sw ->
      match
        run_shell ~env ~sw [ "/definitely/no/such/par-code-shell-test-exe" ]
      with
      | Some (127, _out, err, false) ->
        Alcotest.(check bool)
          "missing executable maps to command not found" true
          (contains err "command not found: /definitely/no/such/par-code-shell-test-exe")
      | Some (code, _out, err, cancelled) ->
        Alcotest.failf "unexpected result code=%d cancelled=%b err=%s"
          code cancelled err
      | None -> Alcotest.fail "empty argv should only return None")

let test_cancel_sends_sigterm_before_terminate () =
  with_temp_dir (fun dir ->
      let ready = Filename.concat dir "ready" in
      let caught = Filename.concat dir "term-caught" in
      let script =
        Printf.sprintf
          "trap 'echo TERM_SEEN > \"%s\"; exit 0' TERM; echo READY > \"%s\"; while :; do sleep 0.05; done"
          caught ready
      in
      with_eio (fun ~env ~sw ->
          match
            run_shell ~env ~sw ~grace_seconds:0.5
              ~cancelled:(fun () -> Sys.file_exists ready)
              [ "/bin/sh"; "-c"; script ]
          with
          | Some (_code, _out, _err, true) ->
            Alcotest.(check bool)
              "SIGTERM trap ran during the grace period" true
              (Sys.file_exists caught)
          | Some (code, _out, err, cancelled) ->
            Alcotest.failf "graceful cancel failed code=%d cancelled=%b err=%s"
              code cancelled err
          | None -> Alcotest.fail "missing run result"))

let test_cancel_terminates_after_grace () =
  with_temp_dir (fun dir ->
      let ready = Filename.concat dir "ready" in
      let script =
        Printf.sprintf
          "trap '' TERM; echo READY > \"%s\"; while :; do sleep 0.05; done"
          ready
      in
      with_eio (fun ~env ~sw ->
          let t0 = Unix.gettimeofday () in
          match
            run_shell ~env ~sw ~grace_seconds:0.1
              ~cancelled:(fun () -> Sys.file_exists ready)
              [ "/bin/sh"; "-c"; script ]
          with
          | Some (_code, _out, _err, true) ->
            let elapsed = Unix.gettimeofday () -. t0 in
            Alcotest.(check bool)
              "forced termination happens after a short grace" true
              (elapsed < 2.0)
          | Some (code, _out, err, cancelled) ->
            Alcotest.failf "forced cancel failed code=%d cancelled=%b err=%s"
              code cancelled err
          | None -> Alcotest.fail "missing run result"))

let () =
  Alcotest.run "par_code_shell"
    [ "shell", [
        Alcotest.test_case "missing executable is readable" `Quick
          test_missing_executable_is_readable;
        Alcotest.test_case "cancel sends SIGTERM before terminate" `Quick
          test_cancel_sends_sigterm_before_terminate;
        Alcotest.test_case "cancel terminates after grace" `Quick
          test_cancel_terminates_after_grace;
      ] ]
