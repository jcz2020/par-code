(* par_code_max_mode.ml — Best-of-N candidate fan-out.
 *
 * Each candidate runs Runtime.invoke on its own copy of the conversation with
 * ~update_current:false ~save:false, so the parent session is untouched until a
 * winner is adopted. Candidates are read-only by agent construction: the
 * max_candidate agent gets no write tools. *)

open Par

let candidate_agent_id = "max_candidate"

let candidate_system_prompt = {|
You are one of several independent candidates answering the same request.

You have read-only tools (read, grep, find, ls, memory queries, git inspection).
Use them to ground your answer in the actual code, then answer the request
completely and concretely. You cannot edit files or run commands — describe any
change precisely enough that another agent could apply it. When the user asks
for a command to be run or a file to be changed, write the exact plan; never
pretend the action already happened or invent its output — the execution step
has the full toolset and will do it for real.

Never mention that you are a candidate; never compare yourself to others.
|}

let strategy_seeds = [
  "Angle: minimal change. Find the smallest correct change that satisfies the \
   request, and reuse the helpers that already exist instead of adding new \
   machinery.";
  "Angle: architecture. Read the surrounding design first, then propose the \
   approach that fits the existing structure, even if it touches more places.";
  "Angle: risk. Look for what could break - edge cases, error paths, tests that \
   would fail - and answer from that vantage point, naming the traps.";
]

let seed_for (index : int) : string =
  let n = List.length strategy_seeds in
  List.nth strategy_seeds (if n = 0 then 0 else index mod n)

let candidate_prompt ~(seed : string) ~(message : string) : string =
  Printf.sprintf
    "Your assigned angle for this answer:\n%s\n\nUse it to shape the answer, \
     but never mention, name or describe the angle itself: the user sees only \
     the final response and must not be told that a strategy was assigned.\n\n---\n\nUser request:\n%s"
    seed message

type candidate = {
  index : int;
  text : string;
  conversation : Types.conversation;
  usage : Types.usage_stats;
  events : Types.event list;
}

type outcome = {
  candidates : candidate list;
  failures : (int * string) list;
}

let empty_usage =
  { Types.prompt_tokens = 0
  ; completion_tokens = 0
  ; total_tokens = 0
  ; cached_tokens = 0
  ; cache_creation_input_tokens = 0
  ; cache_read_input_tokens = 0
  }

let add_usage (a : Types.usage_stats) (b : Types.usage_stats) : Types.usage_stats
    =
  { Types.prompt_tokens = a.Types.prompt_tokens + b.Types.prompt_tokens
  ; completion_tokens = a.Types.completion_tokens + b.Types.completion_tokens
  ; total_tokens = a.Types.total_tokens + b.Types.total_tokens
  ; cached_tokens = a.Types.cached_tokens + b.Types.cached_tokens
  ; cache_creation_input_tokens =
      a.Types.cache_creation_input_tokens + b.Types.cache_creation_input_tokens
  ; cache_read_input_tokens =
      a.Types.cache_read_input_tokens + b.Types.cache_read_input_tokens
  }

let merge_usage (usages : Types.usage_stats list) : Types.usage_stats =
  List.fold_left add_usage empty_usage usages

let candidate_usages (o : outcome) : Types.usage_stats list =
  List.map (fun c -> c.usage) o.candidates

let clamp_candidates (n : int) : int = if n < 2 then 2 else if n > 5 then 5 else n

(* v0.18.5: candidates only have read-only tools. If the winner's text says it
   could not run or change anything, returning it as the final answer would
   leave the user's action request undone — the REPL runs the request again
   with the full toolset instead. *)
let admits_no_execution (text : string) : bool =
  let text = String.lowercase_ascii text in
  let contains sub =
    let n = String.length text and m = String.length sub in
    let rec go i =
      if i + m > n then false
      else if String.sub text i m = sub then true
      else go (i + 1)
    in
    m = 0 || go 0
  in
  List.exists contains
    [ "cannot run";
      "can't run";
      "can not run";
      "cannot execute";
      "can't execute";
      "unable to run";
      "unable to execute";
      "没有权限运行";
      "无法运行";
      "不能运行";
      "无法执行";
      "不能执行" ]

let restore_user_message ~(original : string) (c : Types.conversation) :
    Types.conversation =
  let msgs = c.Types.messages in
  let last_user =
    List.fold_left
      (fun acc (i, m) ->
         match m.Types.role with Types.User -> Some i | _ -> acc)
      None
      (List.mapi (fun i m -> (i, m)) msgs)
  in
  match last_user with
  | None -> c
  | Some idx ->
    { c with
      Types.messages =
        List.mapi
          (fun i (m : Types.message) ->
             if i = idx then
               { m with
                 Types.content_blocks =
                   [ Types.Text_block
                       { text = original; cache_control = None } ]
               }
             else m)
          msgs
    }

let error_to_string (e : Types.error_category) =
  match e with
  | Types.Timeout -> "Timeout"
  | Types.Invalid_input s -> Printf.sprintf "Invalid input: %s" s
  | Types.External_failure s -> Printf.sprintf "External failure: %s" s
  | Types.Rate_limited -> "Rate limited"
  | Types.Permission_denied s -> Printf.sprintf "Permission denied: %s" s
  | Types.Internal s -> Printf.sprintf "Internal error: %s" s
  | Types.Embedding_unsupported -> "Embedding unsupported"
  | Types.Cancelled Types.User_cancelled -> "Cancelled by user"
  | Types.Cancelled (Types.Guard_cancelled reason) ->
    Printf.sprintf "Cancelled by guard: %s" reason

let run_candidates ~(rt : Runtime.runtime) ~(agent_id : string)
    ~(message : string) ?(conversation : Types.conversation option)
    ?(system_prompt_appendix : string option) ~(n : int)
    ~(cancellation_token : Types.cancellation_token)
    ?(on_candidate_done : (int -> bool -> unit) option)
    ?(on_candidate_progress : (int -> string -> unit) option) () : outcome =
  let n = clamp_candidates n in
  let slots = Array.make n None in
  let failures = ref [] in
  let report index ok =
    match on_candidate_done with Some f -> f index ok | None -> ()
  in
  let progress index msg =
    match on_candidate_progress with Some f -> f index msg | None -> ()
  in
  let run_one i =
    let prompt = candidate_prompt ~seed:(seed_for i) ~message in
    let events = ref [] in
    let chars = ref 0 in
    let last_report = ref 0 in
    progress i "started";
    match
      Runtime.invoke rt ~agent_id ~message:prompt ?conversation
        ?system_prompt_appendix ~update_current:false ~save:false
        ~on_tool_event:(fun e ->
          (match e with
           | Types.Tool_invoked _ -> Runtime.record_tool_invocation rt
           | _ -> ());
          (match e with
           | Types.Tool_invoked { tool_name; _ } -> progress i tool_name
           | _ -> ());
          events := e :: !events)
        ~on_chunk:(Some (fun chunk ->
          match chunk with
          | Types.Text_delta { text } ->
            chars := !chars + String.length text;
            if !chars - !last_report >= 400 then begin
              last_report := !chars;
              progress i (Printf.sprintf "%d chars" !chars)
            end
          | _ -> ()))
        ~cancellation_token ()
    with
    | Ok r ->
      let text =
        match r.Types.response.Types.text with Some t -> t | None -> ""
      in
      slots.(i) <-
        Some
          { index = i
          ; text
          ; conversation = r.Types.conversation
          ; usage = r.Types.response.Types.usage
          ; events = List.rev !events
          };
      report i true
    | Error (e, _) ->
      failures := (i, error_to_string e) :: !failures;
      report i false
  in
  Eio.Fiber.all (List.init n (fun i () -> run_one i));
  { candidates = List.filter_map (fun x -> x) (Array.to_list slots)
  ; failures = List.rev !failures
  }
