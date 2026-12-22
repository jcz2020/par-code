type outcome =
  | Exited of int * string
  | Timed_out of string
  | Cancelled of string
  | Unavailable of string

let max_output_bytes = 32 * 1024

let utf8_prefix s max_bytes =
  if String.length s <= max_bytes then s
  else
    let cut = ref (max 0 max_bytes) in
    while !cut > 0 && Char.code s.[!cut] land 0xC0 = 0x80 do
      decr cut
    done;
    String.sub s 0 !cut

let cap_output s =
  if String.length s <= max_output_bytes then s
  else
    let marker = "\n...[output truncated to 32 KiB]" in
    let room = max 0 (max_output_bytes - String.length marker) in
    utf8_prefix s room ^ marker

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
        let shell_argv =
          if Sys.os_type = "Win32" then
            [ "cmd.exe"; "/d"; "/s"; "/c"; command ]
          else
            [ "/bin/sh"; "-c"; command ]
        in
        Par_code_shell.run_streaming ~sw
          ~process_mgr:(Eio.Stdenv.process_mgr env)
          ~cwd:(Eio.Stdenv.cwd env)
          ~cancelled:stop_requested
          ~sleep:(Eio.Time.sleep clock)
          (* Verification has a hard timeout: the command and every process it
             left behind must die with it, so no grace period is granted here.
             The interactive [!command] path keeps the default grace. *)
          ~grace_seconds:0.0
          (* Keep one sentinel byte so a single-stream overflow is still visible
             to [cap_output] and gets the truncation marker. *)
          ~max_capture_bytes:(max_output_bytes + 1)
          shell_argv
      with _exn -> None
    in
    if !timed_out then
      Timed_out
        (Printf.sprintf "%s (%.0fs)"
           (Par_code_i18n.t "goal.verify_timeout") timeout)
    else if !cancelled then Cancelled "verification cancelled"
    else
      (match result with
       | Some (code, out, err, _) -> Exited (code, cap_output (out ^ err))
       | None -> Unavailable "could not start verification command")
