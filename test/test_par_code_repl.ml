(* test_par_code_repl.ml — Tests for session cost tracking and /cost output. *)

open Par_code_repl_io

let string_contains s sub =
  let len_s = String.length s in
  let len_sub = String.length sub in
  let rec search i =
    if i + len_sub > len_s then false
    else if String.sub s i len_sub = sub then true
    else search (i + 1)
  in
  len_sub = 0 || search 0

let make_usage ~prompt ~completion ~total =
  Par.Types.{ prompt_tokens = prompt; completion_tokens = completion;
              total_tokens = total; cached_tokens = 0;
              cache_creation_input_tokens = 0; cache_read_input_tokens = 0 }

let test_empty_cost () =
  let s = empty_cost in
  Alcotest.(check int) "llm_calls" 0 s.llm_calls;
  Alcotest.(check int) "prompt_tokens" 0 s.prompt_tokens;
  Alcotest.(check int) "completion_tokens" 0 s.completion_tokens;
  Alcotest.(check int) "total_tokens" 0 s.total_tokens

let test_add_usage_single () =
  let u = make_usage ~prompt:100 ~completion:50 ~total:150 in
  let s = add_usage empty_cost u in
  Alcotest.(check int) "calls" 1 s.llm_calls;
  Alcotest.(check int) "prompt" 100 s.prompt_tokens;
  Alcotest.(check int) "completion" 50 s.completion_tokens;
  Alcotest.(check int) "total" 150 s.total_tokens

let test_add_usage_accumulates () =
  let u1 = make_usage ~prompt:100 ~completion:50 ~total:150 in
  let u2 = make_usage ~prompt:200 ~completion:100 ~total:300 in
  let s = add_usage (add_usage empty_cost u1) u2 in
  Alcotest.(check int) "calls" 2 s.llm_calls;
  Alcotest.(check int) "prompt" 300 s.prompt_tokens;
  Alcotest.(check int) "completion" 150 s.completion_tokens;
  Alcotest.(check int) "total" 450 s.total_tokens

let test_add_usage_zero () =
  let u = make_usage ~prompt:0 ~completion:0 ~total:0 in
  let s = add_usage empty_cost u in
  Alcotest.(check int) "calls" 1 s.llm_calls;
  Alcotest.(check int) "total" 0 s.total_tokens

let test_format_output_zero () =
  let output = format_cost_output ~cost:empty_cost
    ~context_tokens:0 ~turn_count:0 ~metrics:[] in
  Alcotest.(check bool) "has header" true (string_contains output "Session usage:");
  Alcotest.(check bool) "shows 0 calls" true (string_contains output "LLM calls:");
  Alcotest.(check bool) "shows 0 prompt" true (string_contains output "Prompt tokens:");
  Alcotest.(check bool) "shows 0 total" true (string_contains output "Total tokens:");
  Alcotest.(check bool) "shows context size" true (string_contains output "Context size:");
  Alcotest.(check bool) "shows turns" true (string_contains output "Turns completed:");
  Alcotest.(check bool) "has metrics section" true (string_contains output "Operational metrics:");
  Alcotest.(check bool) "has note" true (string_contains output "excludes async")

let test_format_output_with_data () =
  let u = make_usage ~prompt:500 ~completion:250 ~total:750 in
  let s = add_usage (add_usage (add_usage empty_cost u) u) u in
  let output = format_cost_output ~cost:s
    ~context_tokens:4200 ~turn_count:3
    ~metrics:[("llm.calls", 3); ("llm.errors", 0)] in
  Alcotest.(check bool) "shows 3 calls" true (string_contains output "3");
  Alcotest.(check bool) "shows prompt 1500" true (string_contains output "1500");
  Alcotest.(check bool) "shows total 2250" true (string_contains output "2250");
  Alcotest.(check bool) "shows context 4200" true (string_contains output "4200");
  Alcotest.(check bool) "shows llm.calls metric" true (string_contains output "llm.calls");
  Alcotest.(check bool) "shows llm.errors metric" true (string_contains output "llm.errors")

let test_format_output_metrics_list () =
  let metrics = [("a", 1); ("b", 2); ("c", 3)] in
  let output = format_cost_output ~cost:empty_cost
    ~context_tokens:0 ~turn_count:0 ~metrics in
  Alcotest.(check bool) "shows metric a" true (string_contains output "a: 1");
  Alcotest.(check bool) "shows metric b" true (string_contains output "b: 2");
  Alcotest.(check bool) "shows metric c" true (string_contains output "c: 3")

let test_tools_visible_counts_unique () =
  let agents =
    [ ("main", [ "read"; "bash"; "read" ]); ("other", [ "write" ]) ] in
  Alcotest.(check int) "unique tools of main" 2
    (tools_visible_of_agents ~agent_id:"main" agents);
  Alcotest.(check int) "unknown agent" 0
    (tools_visible_of_agents ~agent_id:"missing" agents)

let test_operational_metrics_filters_dead_counters () =
  let sdk =
    [ ("llm_requests_total", 4)
    ; ("events_published_total", 0)
    ; ("events_dropped_total", 0)
    ; ("task_completed_total", 1)
    ; ("tool_invocations_total", 7)
    ; ("tool_schema_tokens_estimate", 0)
    ; ("tools_visible", 0)
    ; ("tools_deferred", 0)
    ]
  in
  let m = operational_metrics ~sdk ~tools_visible:12 in
  Alcotest.(check bool) "keeps llm requests" true
    (List.mem ("llm_requests_total", 4) m);
  Alcotest.(check bool) "keeps tool invocations" true
    (List.mem ("tool_invocations_total", 7) m);
  Alcotest.(check bool) "adds computed tools_visible" true
    (List.mem ("tools_visible", 12) m);
  Alcotest.(check bool) "drops dead event counter" false
    (List.mem_assoc "events_published_total" m);
  Alcotest.(check bool) "drops budget-only counter" false
    (List.mem_assoc "tools_deferred" m)

let test_resume_hint () =
  Alcotest.(check bool) "no orphans" true (Par_code_repl.resume_hint [] = None);
  match Par_code_repl.resume_hint [ ("run-1", "par"); ("run-2", "par") ] with
  | None -> Alcotest.fail "expected a hint for two orphans"
  | Some line ->
    Alcotest.(check bool) "counts them" true
      (string_contains line "2 interrupted");
    Alcotest.(check bool) "names the latest" true
      (string_contains line "run-1");
    Alcotest.(check bool) "mentions discard" true
      (string_contains line "discard")

let test_continue_bare_is_most_recent () =
  match Par_code_repl_io.resume_target_of_cli ~resume:false ~continue:(Some "") with
  | Par_code_repl_io.Resume_most_recent -> ()
  | _ -> Alcotest.fail "bare -c must continue the most recent session"

let test_continue_id_is_that_session () =
  match
    Par_code_repl_io.resume_target_of_cli ~resume:false ~continue:(Some "abc")
  with
  | Par_code_repl_io.Resume_of "abc" -> ()
  | _ -> Alcotest.fail "-c <id> must resume that id"

let test_resume_flag_wins_over_continue () =
  match
    Par_code_repl_io.resume_target_of_cli ~resume:true ~continue:(Some "abc")
  with
  | Par_code_repl_io.Resume_most_recent -> ()
  | _ -> Alcotest.fail "-r must win when both are given"

let test_no_resume_flag () =
  match Par_code_repl_io.resume_target_of_cli ~resume:false ~continue:None with
  | Par_code_repl_io.No_prior -> ()
  | _ -> Alcotest.fail "no flag must start fresh"

(* v0.18: one line closes a turn; its shape must not drift. *)
let test_turn_footer () =
  Alcotest.(check string) "success with tokens"
    "  └ MiniMax-M3.1-flash · 12.4s · 2341 tok"
    (Par_code_repl_io.format_turn_footer ~model:"MiniMax-M3.1-flash"
       ~elapsed:12.4 ~tokens:2341 ~outcome:`Ok);
  Alcotest.(check string) "no token segment when unknown"
    "  └ m · 0.5s"
    (Par_code_repl_io.format_turn_footer ~model:"m" ~elapsed:0.5 ~tokens:0
       ~outcome:`Ok);
  Alcotest.(check string) "cancelled"
    "  └ m · 3.0s · cancelled"
    (Par_code_repl_io.format_turn_footer ~model:"m" ~elapsed:3.0 ~tokens:99
       ~outcome:`Cancelled);
  Alcotest.(check string) "failed"
    "  └ m · 1.0s · failed"
    (Par_code_repl_io.format_turn_footer ~model:"m" ~elapsed:1.0 ~tokens:0
       ~outcome:`Failed);
  let long = String.make 40 'x' in
  Alcotest.(check string) "long model truncated"
    ("  └ " ^ String.make 29 'x' ^ "… · 1.0s")
    (Par_code_repl_io.format_turn_footer ~model:long ~elapsed:1.0 ~tokens:0
       ~outcome:`Ok)

let () =
  Alcotest.run "par_repl"
    [ "cost_state", [
        Alcotest.test_case "empty_cost"         `Quick test_empty_cost;
        Alcotest.test_case "add_usage_single"    `Quick test_add_usage_single;
        Alcotest.test_case "add_usage_accumulates" `Quick test_add_usage_accumulates;
        Alcotest.test_case "add_usage_zero"      `Quick test_add_usage_zero;
      ];
      "format_cost", [
        Alcotest.test_case "output_zero"         `Quick test_format_output_zero;
        Alcotest.test_case "output_with_data"    `Quick test_format_output_with_data;
        Alcotest.test_case "output_metrics_list" `Quick test_format_output_metrics_list;
      ];
      "operational_metrics", [
        Alcotest.test_case "tools_visible_unique" `Quick test_tools_visible_counts_unique;
        Alcotest.test_case "filters_dead_counters" `Quick test_operational_metrics_filters_dead_counters;
      ];
      "resume", [
        Alcotest.test_case "hint_text" `Quick test_resume_hint;
        Alcotest.test_case "bare_continue" `Quick test_continue_bare_is_most_recent;
        Alcotest.test_case "continue_id" `Quick test_continue_id_is_that_session;
        Alcotest.test_case "resume_wins" `Quick test_resume_flag_wins_over_continue;
        Alcotest.test_case "no_flag" `Quick test_no_resume_flag;
      ];
      "turn_footer", [
        Alcotest.test_case "format" `Quick test_turn_footer;
      ];
    ]
