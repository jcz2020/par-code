open Par
open Par_code_team
module W = Par_code_team_worker
module F = Par_code_team_workflow
module Run = Par_code_team_run
module Catalog = Par_code_team_catalog
module Learning = Par_code_team_learning

type t = {
  rt: Runtime.runtime; ui: Par_code_ui.backend; screen: Par_code_screen.t;
  scope:string; initialized: (unit,string) result Lazy.t;
  mutable running: W.t option; mutable latest: json option; mutable selected: string option
}

let create rt ui screen scope =
  {rt;ui;screen;scope;initialized=lazy (F.register rt);running=None;latest=None;selected=None}
let say t = Par_code_ui.render_notice t.ui
let warn t = Par_code_ui.render_warning t.ui
let words s = String.split_on_char ' ' s |> List.filter ((<>) "")
let read t =
  let* () = Lazy.force t.initialized in
  let* runs = F.runs t.rt ~scope:t.scope in
  let saved = List.find_opt (fun (s:Types.workflow_store) ->
    Option.fold ~none:true ~some:((=) s.instance.instance_id) t.selected) runs in
  match saved with
  | Some store when field store.instance.state "root" = Workspace.root (Runtime.workspace t.rt) ->
    t.latest <- Some store.instance.state; Ok store
  | _ -> Error "No team in this workspace. Use /team <goal>."

let costs t = Option.iter (fun j ->
  let results = Run.history j in
  let roles = List.map (fun x -> field x "role") results |> List.sort_uniq compare in
  let details = List.map (fun role ->
    let items = List.filter (fun x -> field x "role" = role) results in
    let known = List.exists (fun x ->
      List.exists (fun a -> int a "responses" > 0) (list x "attempts")) items in
    role ^ " " ^ (if known then string_of_int (W.cost items) else "?")) roles in
  say t (Printf.sprintf "Team · %d recorded tokens · %s"
    (W.cost results) (String.concat " · " details))) t.latest

let display t j =
  say t ("Team · " ^ F.status j ^ " · " ^ field j "goal");
  List.iter (fun x ->
    let attempts = list x "attempts" in
    say t (Printf.sprintf "%s · %s · %s · %d attempt(s)"
      (field x "id") (field x "role") (field x "status") (List.length attempts))) (Run.history j);
  costs t;
  if field j "reason" <> "" then warn t (field j "reason");
  if field j "retry" <> "" then say t ("/agents retry " ^ field j "retry");
  if F.status j = "done" then say t (Run.output j "deliver");
  if get (get j "team") "parallel" = `Bool true then
    List.iter (fun d -> say t ("Workspace · " ^ d)) (texts j "dirs")

let live t parts =
  match t.running,parts with
  | Some env,["/agents";"stop"] ->
    Cancellation.request_cancel env.token Types.User_cancelled;
    ignore (Par_code_screen.clear_queued_input t.screen);
    say t "Stopping team"; true
  | Some env,["/agents";"cancel";id] ->
    say t (if W.cancel env id then "Cancelling " ^ id else "Task is not active"); true
  | Some env,["/agents"] ->
    Hashtbl.iter (fun id _ -> say t ("Running · " ^ id)) env.active; true
  | Some _,("/model"|"/provider"|"/connect")::_ ->
    warn t "Models are fixed for the active team"; true
  | _ -> false

let describe team main =
  ("Main · " ^ main) :: List.map (fun r ->
    Printf.sprintf "%s v%d · %s · %s" r.name r.version r.model
      (String.concat ", " (r.capabilities @ r.skills))) team.members

let load_skills team =
  traverse (fun id ->
    match Par_code_skills.find_manual id with
    | None -> Error ("No approved manual skill: " ^ id)
    | Some entry ->
      let* body = Par_code_skills.read_body entry in
      Ok (id,Par_code_skills.source_string entry.source,body))
    (List.sort_uniq compare (List.concat_map (fun r -> r.skills) team.members))

let approve_skills t skills =
  List.for_all (fun (id,source,body) ->
    source = "user" ||
    Par_code_screen.ask t.screen ~title:("Review " ^ source ^ " skill · " ^ id)
      ~body:("Allow these instructions for this run only?" ::
        List.map (fun line -> Yojson.Safe.to_string (str line)) (String.split_on_char '\n' body))
      ~options:["y","allow once";"n","decline"] = Some "y") skills

let active_config rt cfg =
  match List.find_opt (fun (a:Types.agent_config) -> a.id = Par_code_setup.agent_id)
      (Runtime.list_agents rt) with
  | Some {model={provider=`Custom provider;model_name;_};_} ->
    C.set_active_model (C.select_provider cfg provider) model_name
  | _ -> cfg

let rec confirm t cfg goal pack =
  let* () = Catalog.check_enabled t.scope pack in
  let* team,main = freeze cfg pack in
  let* skills = load_skills team in
  let budget = match cfg.max_total_tokens with
    | Some n -> Printf.sprintf "Token budget · %d" n
    | None -> "No team token limit configured" in
  let body = [goal; Printf.sprintf "Team · %s v%d · %s" team.key team.revision budget;
     "Plan → investigate (up to 4) → implement → independent review → verify";
     (if team.parallel then "Up to 2 isolated writers" else "1 writer in this project")] @
    describe team main @ ["Extra model calls and tokens. Project context goes to the listed providers.";
      "Trusted projects only. Commands can access files outside their working directory."] in
  match Par_code_screen.ask t.screen ~title:"Start team?" ~body
    ~options:["y","start";"e","edit goal";"t","template";"p","toggle parallel";"n","decline"] with
  | Some "y" when approve_skills t skills -> Ok (Some (goal,team,skills))
  | Some "t" ->
    (match Par_code_screen.read_line t.screen ~cancel_on_escape:true ~prompt:"Template ID › " with
     | Some id when String.trim id <> "" ->
       let* value = Catalog.lookup ~scope:t.scope Team (String.trim id) in
       let* next = Par_code_team.pack value in
       confirm t cfg goal next
     | _ -> Ok None)
  | Some "p" ->
    let* next = Par_code_team.pack (pack_json {pack with parallel=not pack.parallel}) in
    confirm t cfg goal next
  | Some "e" ->
    (match Par_code_screen.read_line t.screen ~cancel_on_escape:true ~prompt:"Goal › " with
     | Some s when String.trim s <> "" -> confirm t cfg s team
     | _ -> Ok None)
  | _ -> Ok None

let execute t ~cfg ~progress (inst:Types.workflow_instance) =
  t.selected <- Some inst.instance_id;
  let j = inst.state in
  let* team = pack (get j "team") in
  let main = field j "main" in
  let* routes = endpoints cfg team main in
  let* () = check (routes = get j "endpoints") "Model endpoints changed. Team paused." in
  let token = Cancellation.create_token (Runtime.cancellation_root t.rt) in
  let* () = Catalog.check_enabled t.scope team in
  let* skills = load_skills team in
  let* () = check (Run.skill_signature skills = get j "skill_hashes")
      "Role skill changed. Review a new team before continuing." in
  let skills = List.map (fun (id,_,body) -> id,body) skills in
  let env = W.{rt=t.rt;ui=t.ui;cfg;team;main;token;active=Hashtbl.create 4;
               notify=say t;lock=Eio.Semaphore.make 1;skills;spent=W.cost (Run.history j)} in
  t.running <- Some env;
  let* state = Fun.protect ~finally:(fun () ->
      if Cancellation.is_cancelled token then
        ignore (Par_code_screen.clear_queued_input t.screen);
      t.running <- None)
      (fun () -> progress token (fun () -> Run.run env inst)) in
  t.latest <- Some state;
  display t state;
  (match Learning.record t.scope inst.instance_id state with
   | Ok () -> ()
   | Error e -> warn t ("Learning record not saved: " ^ e));
  Ok ()

let handle ?proposal t ~cfg ~session ~progress parts =
  let cfg = active_config t.rt cfg in
  let build () = check (!Par_code_mode.current = Build) "Switch to /build before starting a team" in
  let start pack goal =
    let* () = build () in
    let* () = check (goal <> "") "Usage: /team [--parallel] <goal>" in
    let* answer = confirm t cfg goal pack in
    match answer with
    | None -> say t "Team declined. No roles started."; Ok ()
    | Some (goal,team,skills) ->
      let* () = Lazy.force t.initialized in
      let* inst = Run.begin_run t.rt ~cfg ~scope:t.scope ~session ~goal ~skills team in
      execute t ~cfg ~progress inst in
  let action () =
    let consent text =
      Par_code_screen.ask t.screen ~title:"Team confirmation"
        ~body:(String.split_on_char '\n' text) ~options:["y","yes";"n","no"] = Some "y" in
    let last () = let* saved = read t in Ok saved.instance.state in
    match parts with
    | "/teams"::"learning"::"trial"::name::goal ->
      let* data = Catalog.load t.scope in
      let* _,_,team,_ = Learning.draft data name in
      start team (String.concat " " goal)
    | "/teams"::"learning"::args ->
      let* () = build () in
      Learning.manage ~scope:t.scope ~say:(say t) ~confirm:consent args
    | ("/roles"|"/teams" as name)::args ->
      let* () = build () in
      let* () = Catalog.manage ~scope:t.scope ~say:(say t) ~confirm:consent ~last
        (if name = "/roles" then Role else Team) args in
      (match args with [] | ["--user"] | "show"::_ -> () | _ -> say t "Catalogue updated");
      Ok ()
    | ["/agents";("accept"|"reject" as op);category] ->
      let* s = read t in
      let* draft = Learning.accept t.scope s.instance.instance_id s.instance.state
        category (op="accept") in
      say t (if Option.is_some draft then
        "Candidate ready · /teams learning show " ^ category ^
        " · /teams learning evaluate " ^ category else "Feedback saved locally");Ok ()
    | "/team"::refname::rest when String.starts_with ~prefix:"@" refname ->
      let id = String.sub refname 1 (String.length refname - 1) in
      let* data = Catalog.lookup ~scope:t.scope Team id in
      let* team = pack data in
      start team (String.concat " " rest)
    | ["/team"] when Option.is_some proposal -> start standard (Option.get proposal)
    | "/team"::"--parallel"::rest -> start {standard with parallel=true} (String.concat " " rest)
    | "/team"::rest -> start standard (String.concat " " rest)
    | ["/agents";"models"] ->
      let* team,main = freeze cfg standard in
      List.iter (say t) (describe team main); Ok ()
    | ["/agents";"models";id;model] ->
      let* () = build () in
      let* persisted = match C.load () with
        | Some c when valid_id id -> Ok c
        | _ -> Error "Invalid role or configuration" in
      let* () = if model = "main" then Ok () else Result.map ignore (route cfg model) in
      let rest = List.remove_assoc id persisted.agent_models in
      C.save {persisted with agent_models=(if model = "main" then rest else (id,model)::rest)};
      say t ("Future teams · " ^ id ^ " → " ^ model); Ok ()
    | ["/agents"] -> let* s = read t in display t s.instance.state; Ok ()
    | ["/agents";"runs"] ->
      let* () = Lazy.force t.initialized in
      let* runs = F.runs t.rt ~scope:t.scope in
      List.iter (fun (s:Types.workflow_store) ->
        say t (s.instance.instance_id ^ " · " ^ F.status s.instance.state ^ " · " ^
          field s.instance.state "goal")) runs;
      Ok ()
    | ["/agents";"use";id] ->
      let* () = Lazy.force t.initialized in
      let* runs = F.runs t.rt ~scope:t.scope in
      let* () = check (List.exists (fun (s:Types.workflow_store) -> s.instance.instance_id = id) runs)
          "Run not found" in
      t.selected <- Some id;
      let* s = read t in display t s.instance.state;Ok ()
    | ["/agents";"cleanup"] ->
      let* () = build () in
      let* j = last () in
      let* () = check (F.status j = "done" && get (get j "team") "parallel" = `Bool true)
        "Cleanup only applies to delivered parallel teams" in
      let root = field j "root" in
      let* dirs = traverse (fun dir ->
        let* () = check (dir <> root) "Refusing project cleanup" in
        let* _ = Par_code_team_delivery.workspace ~root dir in Ok dir) (texts j "dirs") in
      if consent ("Delete delivered task directories including ignored files?\n" ^ String.concat "\n" dirs)
      then (let* () = Run.cleanup j in
            say t "Removed delivered workspaces";Ok ())
      else Ok ()
    | ["/agents";"resume"] | ["/agents";"retry";_] ->
      let* () = build () in
      let* s = read t in
      let j = s.instance.state in
      let* () = check (F.ready s &&
          List.mem (F.status j) F.stages &&
          (match parts with [_;"resume"] -> field j "retry" = ""
           | [_;"retry";id] -> field j "retry" = id | _ -> false))
          "Cannot safely resume this task or session. Inspect /agents first." in
      let* p = pack (get j "team") in
      let same = field j "session" = session in
      let notice = if same then "" else "New session. Review all changes and commands.\n" in
      if consent (notice ^ "Continue team at " ^ F.status j ^ "?\n" ^ field j "goal" ^ "\n" ^
                  String.concat "\n" (describe p (field j "main")))
      then if same then execute t ~cfg ~progress s.instance
      else Par_code_review_policy.with_resumed_session
        ~db_path:(Par_code_session.persistence_path ()) ~scope:t.scope ~sid:(field j "session")
        (fun () -> execute t ~cfg ~progress s.instance)
      else Ok ()
    | ["/agents";id] ->
      let* s = read t in
      (match Run.outcome s.instance.state id with
       | None -> Error ("No completed task " ^ id)
       | Some item -> say t (Yojson.Safe.pretty_to_string item);Ok ())
    | _ -> Error "Usage: /agents [ID|models|cancel ID|retry ID|resume|stop]" in
  try match action () with Ok () -> () | Error msg -> warn t msg
  with (Failure _ | Invalid_argument _ | Sys_error _ | Unix.Unix_error _
       | Yojson.Safe.Util.Type_error _) as e -> warn t ("Team paused · " ^ Printexc.to_string e)
