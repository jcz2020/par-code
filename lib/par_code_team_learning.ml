(* Learning is independent of PAR's operational history. Only structured
   counters and fingerprints are retained here. No prompts, outputs or paths. *)
open Par_code_team
module Catalog = Par_code_team_catalog
let enabled data = get data "learning" = `Bool true
let signature j =
  hash (Yojson.Safe.to_string (`List (List.map (get j)
    ["team";"main";"endpoints";"skill_hashes"])))
let rows data = list data "experience"

let attempt_summary a =
  `Assoc (List.map (fun k -> k,get a k)
    ["model";"tools";"tokens";"responses";"calls";"elapsed";"fallback";"denied"] @
    ["exits",`List (List.map (fun check -> get check "exit") (list a "checks"))])

let sample run j =
  let results = list j "results" in
  let attempts = List.concat_map (fun x -> list x "attempts") results in
  let elapsed = List.fold_left (fun acc a -> acc +. Yojson.Safe.Util.to_float (get a "elapsed")) 0. attempts in
  let steps = List.map (fun t ->
    `Assoc ["id",get t "id";"role",get t "role";"kind",get t "kind";
      "after",get t "after";"status",get t "status";
      "review",(if field t "kind" <> "review" then `Null else
        str (match verdict (field t "output") with
          | Passed -> "passed" | Changes_requested -> "changes" | Blocked -> "blocked"));
      "attempts",`List (List.map attempt_summary (list t "attempts"))]) results in
  `Assoc ["run",str run; "class",str ""; "accepted",`Null; "workflow",str (signature j);
    "team",get (get j "team") "id";"version",get (get j "team") "version";
    "roles",`List (List.map (fun r -> `Assoc ["id",get r "id";"version",get r "version"])
      (list (get j "team") "members"));
    "stage",get j "stage"; "rework",get j "rework"; "steps",`List steps;
    "worker_seconds",`Float elapsed; "tokens",`Int (Par_code_team_worker.total attempts);
    "interventions",`Int (List.length (List.filter (fun a -> get a "denied" = `Bool true) attempts))]

let record scope run j =
  Catalog.update scope (fun data ->
  if not (enabled data) then Ok data
  else
    let rest = List.filter (fun row -> field row "run" <> run) (rows data) in
    Ok (put data ["experience",`List (sample run j :: rest)]))

let successful category workflow data =
  List.filter (fun r -> field r "class" = category && field r "workflow" = workflow &&
    get r "accepted" = `Bool true && field r "stage" = "done") (rows data)
let count_success category workflow data =
  successful category workflow data |> List.map (fun r -> field r "run")
  |> List.sort_uniq compare |> List.length

let feedback data ~run ~category ~accept =
  let* () = check (enabled data && valid_id category && String.length category <= 32)
      "Enable learning and supply a short task category" in
  let* () = check (List.exists (fun r -> field r "run" = run &&
      (not accept || field r "stage" = "done")) (rows data)) "No eligible run" in
  let records = List.map (fun r -> if field r "run" <> run then r
    else put r ["class",str category; "accepted",`Bool accept]) (rows data) in
  Ok (put data ["experience",`List records])

(* Count a model once per accepted run and role. Only the final attempt of
   a successful task qualifies, so a throttled primary gets no credit for
   the fallback's result. Never recommend a previously unused endpoint. *)
let model_evidence matching role =
  let votes = List.concat_map (fun row ->
    list row "steps" |> List.filter_map (fun step ->
      match List.rev (list step "attempts") with
      | final::_ when field step "role" = role.id && field step "status" = "ok" ->
        Some (field final "model",field row "run")
      | _ -> None)) matching |> List.sort_uniq compare in
  let models = List.map fst votes |> List.sort_uniq compare in
  let counts = List.map (fun model ->
    List.length (List.filter (fun (m,_) -> m=model) votes),model) models in
  match List.sort (fun (a,_) (b,_) -> Int.compare b a) counts with
  | (n,model)::others when n >= 3 && List.for_all (fun (m,_) -> m < n) others ->
    Some (`Assoc ["role",str role.id;"model",str model;"accepted_runs",`Int n])
  | _ -> None

let candidate data ~category j =
  let key = signature j in
  let count = count_success category key data in
  let* () = check (enabled data && count >= 3) "Three distinct accepted runs of the same workflow are required" in
  let* p = pack (get j "team") in
  let evidence = successful category key data in
  let routes = List.filter_map (model_evidence evidence) p.members in
  let name = "learned-" ^ category in
  let explorer = List.find (fun r -> r.id="explorer") p.members in
  let r = {explorer with id=name;name;max_concurrency=1;
        description=("Investigate " ^ category ^ " requirements, affected files and regression tests.")} in
  let members =
    if List.length p.members < 8 && not (List.exists (fun role -> role.id = name) p.members)
    then p.members @ [r] else p.members in
  let p = {key=name;revision=1;members;parallel=p.parallel} in
  let* _ = validate r in
  let body = "For " ^ category ^ " tasks use /team @" ^ name ^
    " with the goal. Inspect the plan, independently review changes and verify the result." in
  Ok (`Assoc ["source",str key;"count",`Int count;"role",role_json r;
    "trial",str (signature (put j ["team",pack_json p]));
    "suggested_models",`List routes;
    "team",pack_json p;"skill",str body;"category",str category])

let accept scope run j category accept =
  Catalog.with_current scope (fun data ->
    let* data = feedback data ~run ~category ~accept in
    match candidate data ~category j with
    | Ok draft when accept ->
      let* () = Catalog.write_locked scope (put data ["drafts",put (get data "drafts") [category,draft]]) in
      Ok (Some draft)
    | _ -> let* () = Catalog.write_locked scope data in Ok None)

let metrics rows =
  let count = List.length rows in
  let accepted = List.filter (fun r -> get r "accepted" = `Bool true) rows in
  let sum name = List.fold_left (fun n r -> n + int r name) 0 rows in
  let first = List.filter (fun r -> get r "rework" = `Bool false) accepted in
  let elapsed = List.fold_left (fun n row ->
    n +. Yojson.Safe.Util.to_float (get row "worker_seconds")) 0. rows in
  let reworks = List.length (List.filter (fun row -> get row "rework" = `Bool true) rows) in
  Printf.sprintf "%d runs · %d accepted · %d first pass · %d tokens · %d denials · %d reworked · %.1f worker seconds"
    count (List.length accepted) (List.length first) (sum "tokens") (sum "interventions") reworks elapsed

let draft data name =
  let d = get (get data "drafts") name in
  let* () = check (d <> `Null && enabled data) "No active draft" in
  let* () = check (get d "trial" <> `Null)
    "Legacy draft lacks endpoint and skill evidence. Collect fresh feedback." in
  let matching = successful name (field d "source") data in
  let* () = check (count_success name (field d "source") data >= 3)
      "Evidence changed. Draft no longer eligible." in
  let* p = pack (get d "team") in
  let* r = role (get d "role") in
  Ok (d,matching,p,r)

let manage ~scope ~say ~confirm args =
  let* data = Catalog.load scope in
  let save fields = Catalog.update ~expected:data scope (fun d -> Ok (put d fields)) in
  match args with
  | [] ->
    say (if enabled data then "Local learning on" else "Local learning off");
    List.iter (fun key ->
      let matching = List.filter (fun r -> field r "workflow" = key) (rows data) in
      say (String.sub key 0 10 ^ " · " ^ metrics matching))
      (List.sort_uniq compare (List.map (fun r -> field r "workflow") (rows data)));
    List.iter (fun (key,_) -> say ("Draft · " ^ key)) (Yojson.Safe.Util.to_assoc (get data "drafts"));
    Ok ()
  | ["on"] | ["off"] -> save ["learning",`Bool (args=["on"])]
  | ["history"] -> say (Catalog.encoded (`List (rows data)));Ok ()
  | ["export";path] -> Catalog.export scope path (`List (rows data))
  | ["clear"] ->
    if confirm "Delete local team learning records and drafts?" then
      save ["experience",`List [];"drafts",`Assoc []] else Ok ()
  | [("show"|"evaluate"|"enable"|"skill" as op);name] ->
    let* d,matching,p,r = draft data name in
    let evidence = metrics matching ^ "\nExisting model routes. Extra role is read-only. No added grants." in
    if op = "show" then (say (Catalog.encoded d); Ok ())
    else if op = "evaluate" then begin
      let baseline = List.filter (fun row ->
        field row "class" = name && field row "workflow" = field d "source") (rows data) in
      let trials = List.filter (fun row -> field row "workflow" = field d "trial") (rows data) in
      say ("Historical baseline · " ^ metrics baseline);
      say ("Candidate · " ^ metrics trials);
      List.iter (fun model -> say (Printf.sprintf "Suggested · %s → %s (%d accepted runs)"
        (field model "role") (field model "model") (int model "accepted_runs")))
        (list d "suggested_models");
      say "Potential benefit: reuse investigation and verification steps. No new tool grants.";
      save ["drafts",put (get data "drafts") [name,put d ["evaluated",`Bool true]]]
    end else
      let* () = check (get d "evaluated" = `Bool true) "Evaluate historical evidence first" in
      if op = "enable" then
        if confirm ("Enable versioned team and optional investigation role?\n" ^ evidence ^
            "\n" ^ Catalog.encoded d) then
          Catalog.update ~expected:data scope (fun latest ->
            let* latest = Catalog.publish latest Role (role_json r) in
            Catalog.publish latest Team (pack_json p))
        else Ok ()
      else
        let proposal : Par_code_distill.proposal =
          {id=p.key; name=p.key;description="Reuse an accepted collaboration";body=field d "skill"} in
        let* () = Par_code_distill.validate_proposal ~existing:[] ~force:false proposal in
        if confirm (Par_code_distill.render_skill_file proposal) then
          let* _ = Catalog.with_current ~expected:data scope (fun _ ->
            Par_code_distill.write_skill ~base_dir:(Par.Skill_loader.default_user_skills_dir ())
              ~force:false proposal) in say "Saved manual skill. Use /skills reload.";Ok ()
        else Ok ()
  | _ -> Error "Use /teams learning [on|off|history|export|clear|show|evaluate|enable|skill]"
