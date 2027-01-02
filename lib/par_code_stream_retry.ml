open Par

(* PAR #78 reports interruptions as External_failure strings. Only accept the
   SDK's known frame errors. Unknown failures must never authorize a replay. *)
let interrupted ~chunks =
  let frame phase = Http_client.stream_interruption_message ~phase ~chunks in
  let frames = List.map frame
      [ "status_line"; "headers"; "chunk_size"; "chunk_data"; "chunk_delimiter";
        "trailers"; "body"; "sse" ] in
  let sse = frame "sse" ^ ": " in
  fun message -> List.mem message frames || String.starts_with ~prefix:sse message

let before_output = interrupted ~chunks:0
let partial_output = interrupted ~chunks:1

let is_interruption (error : Types.error_category) =
  match error with
  | Types.External_failure s -> before_output s || partial_output s
  | _ -> false

let config : Retry.retry_config =
  { max_attempts = 2; base_delay = 2.; max_delay = 4. }

(* Agents outlive individual invocations. Keep the SDK's retry counters local
   to one model request, even across concurrent turns or a tool round-trip. *)
type turn = {
  token : Cancellation.t option;
  mutable retry : Types.middleware_hook Lazy.t;
}

let active : turn Eio.Fiber.key = Eio.Fiber.create_key ()
let fresh () = lazy (Retry.retry ~config ())

let with_turn ?token f =
  Eio.Fiber.with_binding active { token; retry = fresh () } f

let wait clock token delay =
  match token with
  | None -> Eio.Time.sleep clock delay
  | Some token ->
    let cancelled, wake = Eio.Promise.create () in
    let unregister = Cancellation.register_cancel_hook token
        (fun () -> ignore (Eio.Promise.try_resolve wake ())) in
    Fun.protect ~finally:unregister (fun () ->
      if not (Cancellation.is_cancelled token) then
        Eio.Fiber.first
          (fun () -> Eio.Time.sleep clock delay)
          (fun () -> Eio.Promise.await cancelled))

let middleware ~clock : Types.middleware_hook =
  let after_llm _ =
    Option.iter (fun turn ->
      if Lazy.is_val turn.retry then turn.retry <- fresh ()) (Eio.Fiber.get active);
    None
  in
  let on_error conv (error : Types.error_category) =
    match Eio.Fiber.get active, error with
    | Some turn, Types.External_failure message when before_output message ->
      let hook = Lazy.force turn.retry in
      let action = Option.bind hook.on_error (fun decide -> decide conv error) in
      (* PAR schedules the next iteration with the existing conversation. It
         delegates the delay and progress display to the caller. *)
      (match action with
       | Some (Types.Error { retryable = true; metadata; _ }) ->
         (match List.assoc_opt "attempt" metadata, List.assoc_opt "delay" metadata with
          | Some (`Int attempt), Some (`Float delay) ->
            Par_code_ui.notify_warning (Par_code_i18n.ts "stream.retry"
              [string_of_int attempt; string_of_int config.max_attempts]);
            wait clock turn.token delay
          | _ -> ())
       | _ -> ());
      action
    | _ -> None
  in
  { name = "stream_retry"; on_before_llm = None; on_after_llm = Some after_llm;
    on_before_tool = None; on_after_tool = None; on_error = Some on_error }
