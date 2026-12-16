type outcome =
  | Exited of int * string
  | Timed_out of string
  | Cancelled of string
  | Unavailable of string

let max_output_bytes = 32 * 1024

let run ~rt ~command ~timeout ~is_cancelled () =
  ignore rt;
  match Par_code_setup.env (), Par_code_setup.clock () with
  | None, _ | _, None ->
    Unavailable "runtime process environment is not available"
  | Some env, Some clock ->
    let started = Unix.gettimeofday () in
    let cancelled = ref false in
    let timed_out = ref false in
    let stop_requested () =
      if is_cancelled () then begin cancelled := true; true end
      else if timeout > 0.0 && Unix.gettimeofday () -. started >= timeout then begin
        timed_out := true;
        true
      end else false
    in
    let result =
      try
        Eio.Switch.run @@ fun sw ->
        Par_code_shell.run_streaming ~sw
          ~process_mgr:(Eio.Stdenv.process_mgr env)
          ~cwd:(Eio.Stdenv.cwd env)
          ~cancelled:stop_requested
          ~sleep:(Eio.Time.sleep clock)
          ~max_capture_bytes:max_output_bytes
          [ "/bin/sh"; "-c"; command ]
      with _exn -> None
    in
    if !timed_out then
      Timed_out (Printf.sprintf "verification timed out after %.0fs" timeout)
    else if !cancelled then Cancelled "verification cancelled"
    else
      (match result with
       | Some (code, out, err, _) -> Exited (code, out ^ err)
       | None -> Unavailable "could not start verification command")
