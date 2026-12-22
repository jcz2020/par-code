(* par_code_shell — the `!command` passthrough.

   A line the user types as `!<command>` runs directly instead of going to the
   model. It is deliberately NOT a shell: there is no pipeline, globbing, or
   substitution, so what runs is exactly the argv that was typed. Permission
   deny rules still apply, because they express the operator's wishes about the
   repository, not about the agent. *)

let is_space = function ' ' | '\t' -> true | _ -> false

exception Spawn_error of string

(** [contains_substring haystack needle] — Eio reports spawn failures through
    [Printexc.to_string], which prefixes the payload with the exception path
    ([Eio.Io Process Executable_not_found "..."]), so the error kind can only be
    recognised as a substring, never as a prefix. *)
let contains_substring haystack needle =
  let n = String.length haystack and m = String.length needle in
  if m = 0 then true
  else
    let rec go i =
      if i + m > n then false
      else if String.sub haystack i m = needle then true
      else go (i + 1)
    in
    go 0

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

(** Run [argv] in [cwd] and capture its output. Commands receive EOF on stdin
    and do not inherit the interactive terminal. *)
let rec run ~(sw : Eio.Switch.t) ~(process_mgr : _ Eio.Process.mgr)
    ~(cwd : Eio.Fs.dir_ty Eio.Path.t) (argv : string list) :
    (int * string * string) option =
  match run_streaming ~sw ~process_mgr ~cwd argv with
  | None -> None
  | Some (code, out, err, _cancelled) -> Some (code, out, err)

(** Stream stdout/stderr through PAR's portable process transport.

    Cancellation is two-stage: the first time [cancelled] returns [true] the
    direct child gets [SIGTERM] through [Par.Process_transport.signal] and the
    command has [grace_seconds] (default 2.0, injectable for tests) to flush
    and exit on its own; once the grace period is over [terminate] kills the
    whole POSIX process group or Windows process tree. On Windows
    [Par.Process_transport.signal] maps every signal to [TerminateProcess] and
    only reaches the direct child, so there is no graceful stage and
    cancellation goes straight to [terminate]. Readers receive EOF when the
    transport closes the inherited pipe handles. [sleep] comes from the caller
    because this module has no clock.
    Returns [(code, stdout, stderr, cancelled)]. *)
and run_streaming ~(sw : Eio.Switch.t) ~(process_mgr : _ Eio.Process.mgr)
    ~(cwd : Eio.Fs.dir_ty Eio.Path.t)
    ?(on_line : [ `Stdout | `Stderr ] -> string -> unit = fun _ _ -> ())
    ?(cancelled : unit -> bool = fun () -> false)
    ?(sleep : float -> unit = fun _ -> Eio.Fiber.yield ())
    ?(grace_seconds = 2.0) ?(max_capture_bytes = max_int) (argv : string list) :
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
      let pipes =
        Par.Process_transport.create_pipes ~sw:sw2 process_mgr
      in
      let proc =
        match
          Par.Process_transport.spawn ~sw:sw2 ~process_mgr ~pipes ~cwd argv
        with
        | Ok proc -> proc
        | Error error ->
          Par.Process_transport.close_pipes pipes;
          raise
            (Spawn_error
               (match error with
                | Par.Types.External_failure msg
                  when contains_substring msg "Executable_not_found" ->
                  Printf.sprintf "command not found: %s" prog
                | _ -> Par_code_error.error_to_string error))
      in
      Eio.Flow.close (Par.Process_transport.stdin pipes);
      let completed = ref false in
      Fun.protect
        ~finally:(fun () ->
          if not !completed then
            Par.Process_transport.terminate proc;
          Par.Process_transport.close_pipes pipes)
        (fun () ->
           let readers_done = ref 0 in
           Eio.Fiber.fork_daemon ~sw:sw2 (fun () ->
               read_all (Par.Process_transport.stdout pipes) out `Stdout;
               incr readers_done;
               `Stop_daemon);
           Eio.Fiber.fork_daemon ~sw:sw2 (fun () ->
               read_all (Par.Process_transport.stderr pipes) err `Stderr;
               incr readers_done;
               `Stop_daemon);
           let finished = ref false in
           let was_cancelled = ref false in
           let poll = 0.05 in
           Eio.Fiber.fork ~sw:sw2 (fun () ->
               (* [grace_left] is [None] while nothing was cancelled yet, then
                  counts the remaining grace period down to the forced
                  [terminate]. *)
               let rec go grace_left =
                 if !finished then ()
                 else
                   match grace_left with
                   | None ->
                     if cancelled () then begin
                       was_cancelled := true;
                       (* A grace period only makes sense where the command may
                          still flush state. Goal verification has a hard
                          timeout and must take the whole process group down at
                          once, so it asks for [grace_seconds = 0]. *)
                       if Sys.os_type = "Win32" || grace_seconds <= 0.0 then
                         Par.Process_transport.terminate proc
                       else begin
                         Par.Process_transport.signal proc Sys.sigterm;
                         go (Some grace_seconds)
                       end
                     end else begin
                       sleep poll;
                       go None
                     end
                   | Some left ->
                     if left <= 0.0 then Par.Process_transport.terminate proc
                     else begin
                       sleep poll;
                       go (Some (left -. poll))
                     end
               in
               go None);
           let status = Par.Process_transport.await proc in
           finished := true;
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
     | Spawn_error msg -> Some (127, Buffer.contents out, msg, false)
     | ex ->
       let msg = Printexc.to_string ex in
       let msg =
         if msg = "" then Printf.sprintf "cannot run %s" prog
         else msg
       in
       Some (127, Buffer.contents out, msg, false))
