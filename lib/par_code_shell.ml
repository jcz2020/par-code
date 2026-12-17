(* par_code_shell — the `!command` passthrough.

   A line the user types as `!<command>` runs directly instead of going to the
   model. It is deliberately NOT a shell: there is no pipeline, globbing, or
   substitution, so what runs is exactly the argv that was typed. Permission
   deny rules still apply, because they express the operator's wishes about the
   repository, not about the agent. *)

let is_space = function ' ' | '\t' -> true | _ -> false

(** Split a command line into argv with shell-like quoting but no expansion:
    single quotes are literal, a backslash escapes the next byte, and an
    unterminated quote yields the tokens collected so far. *)
let split_argv (line : string) : string list =
  let n = String.length line in
  let tokens = ref [] in
  let buf = Buffer.create 16 in
  let in_token = ref false in
  let i = ref 0 in
  let flush () =
    if !in_token then begin
      tokens := Buffer.contents buf :: !tokens;
      Buffer.clear buf;
      in_token := false
    end
  in
  while !i < n do
    let c = line.[!i] in
    (match c with
     | c when is_space c ->
       flush ();
       incr i
     | '\'' ->
       in_token := true;
       incr i;
       while !i < n && line.[!i] <> '\'' do
         Buffer.add_char buf line.[!i];
         incr i
       done;
       if !i < n then incr i
     | '"' ->
       in_token := true;
       incr i;
       while !i < n && line.[!i] <> '"' do
         if line.[!i] = '\\' && !i + 1 < n then begin
           Buffer.add_char buf line.[!i + 1];
           i := !i + 2
         end else begin
           Buffer.add_char buf line.[!i];
           incr i
         end
       done;
       if !i < n then incr i
     | '\\' when !i + 1 < n ->
       in_token := true;
       Buffer.add_char buf line.[!i + 1];
       i := !i + 2
     | c ->
       in_token := true;
       Buffer.add_char buf c;
       incr i)
  done;
  flush ();
  List.rev !tokens

(** The deny rule that covers this command, if any. *)
let deny_reason (cmd : string) : string option =
  let ctx : Par.Hook.tool_call_context =
    { Par.Hook.tool_name = "bash";
      tool_call_id = "";
      input = `Assoc [ ("command", `String cmd) ];
      has_ui = true }
  in
  match Par_code_permissions.decide ~rules:(Par_code_permissions.load ()) ctx with
  | Some Par_code_permissions.Deny -> Some cmd
  | _ -> None

(** Run [argv] in [cwd] and capture its output. The command inherits the
    caller's stdin only if it asks for one; a passthrough command that needs a
    terminal is out of scope here. *)
let rec run ~(sw : Eio.Switch.t) ~(process_mgr : _ Eio.Process.mgr)
    ~(cwd : Eio.Fs.dir_ty Eio.Path.t) (argv : string list) :
    (int * string * string) option =
  match run_streaming ~sw ~process_mgr ~cwd argv with
  | None -> None
  | Some (code, out, err, _cancelled) -> Some (code, out, err)

(** v0.18.8: the same passthrough, but stdout/stderr arrive line by line while
    the command runs. A [!command] used to show nothing until the process
    ended, so a long build looked like a freeze; [cancelled] is polled while
    waiting and sends SIGTERM (then SIGKILL after two seconds) to the child's
    process group so pipeline descendants do not outlive a cancelled command.
    [sleep] comes from the caller because this module has no clock.
    Returns [(code, stdout, stderr, cancelled)]. *)
    and run_streaming ~(sw : Eio.Switch.t) ~(process_mgr : _ Eio.Process.mgr)
    ~(cwd : Eio.Fs.dir_ty Eio.Path.t)
    ?(on_line : [ `Stdout | `Stderr ] -> string -> unit = fun _ _ -> ())
    ?(cancelled : unit -> bool = fun () -> false)
    ?(sleep : float -> unit = fun _ -> Eio.Fiber.yield ())
    ?(max_capture_bytes = max_int) (argv : string list) :
    (int * string * string * bool) option =
  match argv with
  | [] -> None
  | prog :: _ ->
    let out = Buffer.create 1024 in
    let err = Buffer.create 256 in
    let feed buf tag (chunk : string) =
      let room = max 0 (max_capture_bytes - Buffer.length buf) in
      if room > 0 then
        Buffer.add_substring buf chunk 0 (min room (String.length chunk));
      String.split_on_char '\n' chunk |> List.iter (on_line tag)
    in
    let read_all flow buf tag =
      let chunk = Cstruct.create 4096 in
      let rec go () =
        match Eio.Flow.single_read flow chunk with
        | 0 -> ()
        | n ->
          let bytes = Cstruct.to_bytes chunk in
          feed buf tag (Bytes.sub_string bytes 0 n);
          go ()
        | exception End_of_file -> ()
      in
      go ()
    in
    let attempt () =
      ignore sw;
      Eio.Switch.run @@ fun sw2 ->
      let stdin_r, stdin_w = Eio_unix.pipe sw2 in
      let out_r, out_w = Eio_unix.pipe sw2 in
      let err_r, err_w = Eio_unix.pipe sw2 in
      let fd flow =
        match Eio_unix.Resource.fd_opt flow with
        | Some fd -> fd
        | None -> failwith "Unix process manager required for shell commands"
      in
      let proc =
        Eio_unix.Process.spawn_unix ~sw:sw2 process_mgr ~cwd ~pgid:0
          ~fds:[ 0, fd stdin_r, `Blocking;
                 1, fd out_w, `Blocking;
                 2, fd err_w, `Blocking ]
          argv
      in
      (* The parent must let go of the pipe ends the child inherited or the
         reader fibers never see EOF after the process exits. *)
      Eio.Flow.close stdin_r;
      Eio.Flow.close stdin_w;
      Eio.Flow.close out_w;
      Eio.Flow.close err_w;
      let pid = Eio.Process.pid proc in
      let signal_group signal =
        try Unix.kill (-pid) signal
        with Unix.Unix_error _ ->
          (try Eio.Process.signal proc signal with _ -> ())
      in
      let completed = ref false in
      Fun.protect
        ~finally:(fun () ->
          if not !completed then signal_group Sys.sigkill)
        (fun () ->
           let readers_done = ref 0 in
           Eio.Fiber.fork_daemon ~sw:sw2 (fun () ->
               read_all out_r out `Stdout;
               incr readers_done;
               `Stop_daemon);
           Eio.Fiber.fork_daemon ~sw:sw2 (fun () ->
               read_all err_r err `Stderr;
               incr readers_done;
               `Stop_daemon);
           let finished = ref false in
           let was_cancelled = ref false in
           Eio.Fiber.fork ~sw:sw2 (fun () ->
               let grace = ref 0.0 in
               while not !finished do
                 if cancelled () then begin
                   if not !was_cancelled then begin
                     was_cancelled := true;
                     signal_group Sys.sigterm
                   end else if !grace >= 2.0 then begin
                     signal_group Sys.sigkill;
                     grace := -1000.0
                   end;
                   grace := if !grace < 0.0 then !grace else !grace +. 0.05
                 end;
                 sleep 0.05
               done);
           let status = Eio.Process.await proc in
           finished := true;
           if !was_cancelled then signal_group Sys.sigkill;
           let waited = ref 0.0 in
           while !readers_done < 2 && !waited < 0.5 do
             (try sleep 0.02 with _ -> ());
             waited := !waited +. 0.02
           done;
           let code = match status with `Exited n -> n | `Signaled _ -> 128 in
           completed := true;
           (code, !was_cancelled))
    in
    (try
       let code, was_cancelled = attempt () in
       Some (code, Buffer.contents out, Buffer.contents err, was_cancelled)
     with
     | Eio.Cancel.Cancelled _ as ex -> raise ex
     | ex ->
       let msg = Printexc.to_string ex in
       let contains hay needle =
         let nh = String.length hay and nn = String.length needle in
         let rec go i = i + nn <= nh && (String.sub hay i nn = needle || go (i + 1)) in
         nn > 0 && go 0
       in
       let msg =
         if contains msg "Executable_not_found" then
           Printf.sprintf "command not found: %s" prog
         else if msg = "" then Printf.sprintf "cannot run %s" prog
         else msg
       in
       Some (127, Buffer.contents out, msg, false))
