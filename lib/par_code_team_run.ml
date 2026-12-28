(* Coding team policy. PAR executes one durable transition at a time. *)
open Par
open Par_code_team
module D = Par_code_team_delivery
module S = Par_code_snapshot
module Worker = Par_code_team_worker
module Flow = Par_code_team_workflow

let skill_signature skills =
  `Assoc (List.map (fun (id,source,body) -> id,str (hash (source ^ "\000" ^ body))) skills)

let begin_run rt ~cfg ~scope ~session ~goal ~skills team =
  let* team,main = freeze cfg team in
  let* routes = endpoints cfg team main in
  let root = Workspace.root (Runtime.workspace rt) in
  let* () = check (String.trim goal <> "" && cfg.snapshot_enabled)
      "Specify a goal and enable protection snapshots before starting a team" in
  let* baseline = D.capture root in
  let* initial = S.snapshot_tree ~root ~baseline in
  let initial_state = `Assoc [
    "scope",str scope; "session",str session; "goal",str goal; "stage",str "plan";
    "team",pack_json team; "main",str main; "endpoints",routes; "root",str root;
    "baseline",str baseline; "initial",str initial; "results",`List []; "dirs",`List [];
    "dir_ids",`List []; "skill_hashes",skill_signature skills;
    "rework",`Bool false; "reason",str ""; "retry",str ""; "revision",str initial] in
  Flow.create rt ~scope ~initial_state

let history j = list j "results"
let outcome j id = task_result (history j) id
let result j id = Option.get (outcome j id)
let output j id = field (result j id) "output"
let record j items =
  let ids = List.map (fun item -> field item "id") items in
  let retained = List.filter (fun x -> not (List.mem (field x "id") ids)) (history j) in
  put j ["results",`List (retained @ items)]

let progress j next fields =
  put j (["stage",str next; "reason",str ""; "retry",str ""] @ fields)
let blocked j msg = progress j "blocked" [] |> fun j -> put j ["reason",str msg]
let reports results =
  String.concat "\n" (List.map (fun x -> field x "id" ^ ": " ^ field x "output") results)
let numbered prefix i = prefix ^ string_of_int (i+1)
let dev i = numbered "dev" i
let review_id j i = numbered (if get j "rework" = `Bool true then "rereview" else "review") i
let devs j = List.mapi (fun i _ -> result j (dev i)) (texts j "dirs")
let revision x = field (get x "artifact") "revision"
let deliverables j = List.map2 (fun dir item -> dir,revision item) (texts j "dirs") (devs j)
let validate_dirs j =
  D.validate_dirs ~root:(field j "root") ~parallel:(get (get j "team") "parallel" = `Bool true)
    (texts j "dirs") (texts j "dir_ids")
let verify_versions j =
  let* () = validate_dirs j in
  let root = field j "root" and baseline = field j "baseline" in
  let* _ = traverse (fun (dir,item) ->
    let* () = D.verify ~root ~baseline ~dir ~revision:(revision item) in
    if dir = root then Ok () else D.verify_bytes dir (get item "worker_bytes"))
    (List.combine (texts j "dirs") (devs j)) in Ok ()

let cleanup j =
  let* () = verify_versions j in
  let* _ = traverse (fun ((dir,expected),item) ->
      D.cleanup_one ~root:(field j "root") ~dir ~expected ~bytes:(get item "worker_bytes"))
    (List.combine (List.combine (texts j "dirs") (texts j "dir_ids")) (devs j)) in
  Ok ()
let as_artifact ~base ~version kind item =
  put item ["artifact",submit_artifact ~task_id:(field item "id") ~kind
    ~source:(field item "role") ~base ~revision:version]

let failed j items next =
  let j = record j items in
  (* An uncertain effect in a sibling must take precedence over a
     retryable transport error, irrespective of completion order. *)
  let problem = match List.find_opt (fun x ->
    not (List.mem (field x "status") ["ok";"failed"]) ||
    (field x "status" = "ok" && get x "kind" = str "review" &&
     verdict (field x "output") = Blocked)) items with
    | Some x -> Some x
    | None -> List.find_opt (fun x -> field x "status" = "failed") items in
  match problem with
  | None -> next j
  | Some x ->
    let reason = field x "id" ^ " · " ^ field x "output" in
    if field x "status" = "failed" then
      Ok (put j ["reason",str reason; "retry",get x "id"])
    else Ok (blocked j reason)

let review_instructions =
  "Inspect this exact revision. Check the goal, diff and evidence. Run the project's tests when available. \
   First line must be exactly Passed, Changes requested, or Blocked. Explain the evidence below. \
   If verification is unavailable, return Blocked."

let put_message text item = put item ["message",str text]

let step (env:Worker.t) j =
  (* Retain replies even when a later filesystem or validation step fails.
     This is local to the current PAR transition, never a second journal. *)
  let completed = ref j in
  let remember item = completed := record !completed [item]; item in
  let transition () =
  let root = field j "root" and baseline = field j "baseline" and goal = field j "goal" in
  let primary = Runtime.workspace env.rt and p = env.team in
  let dispatch ?(redo=false) workspace t =
    let id = field t "id" in
    let previous = outcome j id in
    match previous with
    | Some old when field j "retry" <> "" && field j "retry" <> id -> old
    | Some old when field old "status" = "ok" && not redo -> old
    | _ ->
      let attempts = Option.fold ~none:[] ~some:(fun old -> list old "attempts") previous in
      let message = "Goal: " ^ goal ^ "\nTask " ^ id ^ "\n" ^ field t "message" in
      remember (Worker.call env ~workspace ~task:t ~message ~attempts) in
  let assign id assignee kind message after =
    let t = task ~id ~assignee ~kind ~message ~after in
    let* _ = request_task p (history j) ~from:"lead" t
      |> fun r -> match outcome j id with Some _ -> Ok [] | None -> r in
    Ok t in
  let unchanged () = D.verify ~root ~baseline ~dir:root ~revision:(field j "revision") in
  let* () = validate_dirs j in
  let* () = unchanged () in
  match Flow.status j with
  | "plan" ->
    let* t = assign "plan" "lead" "plan"
      "Split the goal. Return only JSON with investigations (1-4 strings) and changes (1-2 strings). \
       Each change must include its tests. Separate independent files only." [] in
    let item = dispatch primary t in
    failed j [item] (fun j ->
      match plan (output j "plan") with
      | Error e -> Ok (blocked j e)
      | Ok (investigations,changes) ->
        let changes = if p.parallel then changes else [String.concat "\n" changes] in
        List.iteri (fun i msg -> env.notify (numbered "explore" i ^ " · " ^ msg)) investigations;
        List.iteri (fun i msg -> env.notify (dev i ^ " · " ^ msg)) changes;
        let* dirs = D.prepare ~root ~baseline ~parallel:p.parallel (List.length changes) in
        Ok (progress j "explore" ["investigations",strings investigations;
          "changes",strings changes;"dirs",strings dirs;
          "dir_ids",strings (List.map D.identity dirs)]))
  | "explore" ->
    let explorers = List.filter (fun r -> List.mem "investigation" r.accepts) (List.rev p.members) in
    let slots = List.concat_map (fun r -> List.init r.max_concurrency (fun _ -> r.id)) explorers in
    let* tasks = traverse (fun (i,msg) ->
      assign (numbered "explore" i) (List.nth slots (i mod List.length slots))
        "investigation" msg ["plan"]) (List.mapi (fun i s -> i,s) (texts j "investigations")) in
    let limits = List.map (fun r -> r.id, Eio.Semaphore.make r.max_concurrency) explorers in
    let items = Eio.Fiber.List.map ~max_fibers:4 (fun t ->
        let sem = List.assoc (field t "role") limits in
        Eio.Semaphore.acquire sem;
        Fun.protect ~finally:(fun () -> Eio.Semaphore.release sem) (fun () -> dispatch primary t))
      tasks in
    failed j items (fun j -> Ok (progress j "implement" []))
  | ("implement" | "rework") as phase ->
    let redo = phase = "rework" in
    let explorers = List.filter (fun x -> field x "kind" = "investigation") (history j) in
    let* jobs = traverse (fun (i,dir) ->
      let* workspace = D.workspace ~root dir in
      let* () = (match outcome j (dev i) with
        | Some it when p.parallel -> D.verify_bytes dir (get it "worker_bytes")
        | _ -> Ok ()) in
      let* () = D.verify ~root ~baseline ~dir
        ~revision:(match outcome j (dev i) with Some it -> revision it | None -> field j "initial") in
      let feedback = if redo then "\nAddress this review:\n" ^ output j (numbered "review" i) else "" in
      let* t = assign (dev i) "developer" "implementation"
        (List.nth (texts j "changes") i ^ "\nInvestigation:\n" ^ reports explorers ^ feedback)
        (List.map (fun x -> field x "id") explorers) in
      Ok (workspace,t,dir))
      (List.mapi (fun i dir -> i,dir) (texts j "dirs") |> List.filter (fun (i,_) ->
         not redo || verdict (output j (numbered "review" i)) = Changes_requested)) in
    let replies = Eio.Fiber.List.map ~max_fibers:2 (fun (ws,t,dir) ->
      let redo = redo && (field j "retry" = "" || field j "retry" = field t "id") in
      let item = dispatch ~redo ws t in
      let* version = D.tree ~root ~baseline dir in
      let item = as_artifact ~base:baseline ~version "CodeDiff" item in
      let* item = if not p.parallel then Ok item else
        let* bytes = Par_code_file_revision.directory dir in
        Ok (put item ["worker_bytes",str bytes]) in
      Ok (remember item)) jobs in
    let* items = traverse Fun.id replies in
    let* version = D.tree ~root ~baseline root in
    let* () = if p.parallel then unchanged () else Ok () in
    let j = put j ["revision",str version] in
    failed j items (fun j -> Ok (progress j "review" ["rework",`Bool redo]))
  | "review" ->
    let* () = verify_versions j in
    let* items = traverse (fun (i,(dir,version)) ->
      let* ws = D.workspace ~root dir in
      let* paths = S.team_diff ~root ~baseline ~tree:version in
      let* patch = S.team_patch ~root ~baseline ~tree:version in
      let* () = check (String.length patch <= 96_000 &&
        List.for_all (Par_code_approvals.ordinary_target ws) paths)
         "Diff too large or sensitive. Inspect the retained workspace." in
      let id = review_id j i in
      let message = Printf.sprintf "%s\nRevision %s\n%s\n%s" review_instructions
        version (output j (dev i)) patch in
      let* t = match outcome j id with Some t -> Ok (put_message message t) | None ->
        let* ts = request_review p (history j) ~author:(dev i) ~id ~message in
        Ok (List.hd (List.rev ts)) in
      let item = dispatch ws t |> put_message "Independent review" in
      Ok (remember (as_artifact ~base:baseline ~version "Report" item)))
      (List.mapi (fun i a -> i,a) (deliverables j)) in
    failed j items (fun j ->
      let* () = verify_versions j in
      let verdicts = List.map (fun x -> verdict (field x "output")) items in
      if List.mem Blocked verdicts then Ok (blocked j (reports items))
      else if List.mem Changes_requested verdicts then
        if request_changes ~attempts:(if get j "rework" = `Bool true then 2 else 1)
        then Ok (progress j "rework" [])
        else Ok (blocked j ("Lead intervention required\n" ^ reports items))
      else Ok (progress j (if p.parallel then "integrate" else "verify") []))
  | "integrate" ->
    let* () = verify_versions j in
    let* () = check (List.for_all (fun (i,item) ->
      let review = result j (review_id j i) in
      valid_review ~artifact:(field item "id") ~revision:(revision review)
        ~current:(revision item) ~reviewer:(field review "role") ~author:(field item "role")
        ~outcome:(verdict (field review "output"))) (List.mapi (fun i x -> i,x) (devs j)))
      "Missing independent review" in
    let* version = D.merge env ~baseline ~verify_workers:(fun () -> verify_versions j) (deliverables j) in
    Ok (progress j "verify" ["revision",str version])
  | "verify" ->
    let* t = assign "verify" "reviewer" "verification"
      (review_instructions ^ "\nVerify the integrated project. Execute an applicable build or test command. A successful command is required.\n" ^ reports (devs j))
      (List.mapi (fun i _ -> review_id j i) (devs j)) in
    let item = dispatch primary t |> as_artifact ~base:baseline ~version:(field j "revision") "TestResult" in
    failed j [item] (fun j ->
      if verdict (output j "verify") = Passed then Ok (progress j "deliver" [])
      else Ok (blocked j (output j "verify")))
  | "deliver" ->
    let* t = assign "deliver" "lead" "delivery"
      ("Summarize changes, evidence, costs and unresolved risks. Never invent tests.\n" ^
       reports (history j)) ["verify"] in
    let item = dispatch primary t |> put_message "Delivery report" in
    failed j [item] (fun j ->
      let* () = unchanged () in Ok (progress j "done" []))
  | _ -> Error "No runnable stage"
  in
  try match transition () with Ok state -> state | Error msg -> blocked !completed msg
  with (Sys_error _ | Unix.Unix_error _ | Invalid_argument _ | Failure _
       | Yojson.Safe.Util.Type_error _) as e -> blocked !completed (Printexc.to_string e)


let run (env:Worker.t) (instance:Types.workflow_instance) =
  let* () = Worker.register env in
  let rec advance (instance:Types.workflow_instance) =
    let j = instance.state in
    if not (List.mem (Flow.status j) Flow.stages) then Ok j else
    let* () = Par_code_review_policy.flush () in
    let* () = check (not (Cancellation.is_cancelled env.token)) "Team stopped" in
    let* () = check (not (Option.fold ~none:false
        ~some:(fun n -> Worker.cost (history j) >= n) env.cfg.max_total_tokens))
        (Printf.sprintf "Team token budget exhausted · %d recorded tokens" (Worker.cost (history j))) in
    let* next = Flow.advance env.rt instance (fun () ->
      let after = step env j in
      if Cancellation.is_cancelled env.token then progress after "stopped" [] else after)
      |> Result.map_error (fun msg ->
           "Team paused · " ^ msg ^ ". Check /agents before continuing. No automatic replay.") in
    if field next.state "retry" <> "" then Ok next.state else advance next in
  advance instance
