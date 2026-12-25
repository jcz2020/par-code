module Report = Par_code_turn_report
open Par.Types

let complete report argv exit_code =
  Report.observe report (Bash_completed {
    task_id = Task_id.create (); tool_name = "bash"; argv; exit_code;
    duration = 0.1; stdout_truncated = false; stderr_truncated = false })

let fresh () =
  let t = Report.create () in
  Report.start t None;
  t

let check t expected =
  Alcotest.(check (list string)) "evidence" expected (Report.lines t ~cancelled:false)

let test_inspect () =
  let t = fresh () in
  check t ["Checks not run"];
  complete t ["cat"; "test"] 0;
  complete t ["git"; "status"] 0;
  check t ["No explicit verification detected"]

let test_retry () =
  let t = fresh () in
  complete t ["dune"; "runtest"] 1;
  complete t ["dune"; "runtest"] 0;
  check t ["failed (exit 1)  dune runtest"; "exit 0  dune runtest"];
  Report.start t None;
  check t ["Checks not run"]

let test_outcomes () =
  let t = fresh () in
  complete t ["make"; "test"] 124;
  complete t ["cargo"; "test"] 130;
  Report.goal t "project-check" (Par_code_goal_verify.Unavailable "denied");
  check t ["timed out  make test"; "cancelled  cargo test"; "not run  project-check"]

let test_cancel () =
  let t = fresh () in
  Report.observe t (Bash_invoked {
    task_id = Task_id.create (); tool_name = "bash"; argv = ["go"; "test"];
    cwd = "."; timeout = 3.; risk = ""; started_at = 0. });
  check t ["no result  go test"];
  Alcotest.(check (list string)) "pending check cancelled" ["cancelled  go test"]
    (Report.lines t ~cancelled:true)

let () =
  Alcotest.run "par_code_turn_report" ["verification", [
    Alcotest.test_case "inspection only" `Quick test_inspect;
    Alcotest.test_case "failed then retried" `Quick test_retry;
    Alcotest.test_case "timeout cancel denied" `Quick test_outcomes;
    Alcotest.test_case "cancelled before completion" `Quick test_cancel;
  ]]
