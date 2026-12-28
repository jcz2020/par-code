(* A PAR workflow owns the command inbox, leases, attempts and durable
   state. The local capability exists only while the caller drives its own
   command. A file flow or replayed command cannot invoke a team worker. *)
open Par
open Par_code_team
module W = Workflow_runtime

let definition = "par-code-team"
let tool = "par_code_team_action"
let stages = ["plan";"explore";"implement";"review";"rework";"integrate";"verify";"deliver"]
let status j = field j "stage"
let validate j =
  try
    let phase = status j in
    let ok = List.mem phase ("done" :: "blocked" :: "stopped" :: stages)
      && field j "scope" <> "" && field j "goal" <> "" &&
      Result.is_ok (pack (get j "team")) &&
      unique (List.map (fun t -> field t "id") (list j "results"))
    in
    if ok then Ok () else Error (Types.Invalid_input "Invalid team state")
  with Yojson.Safe.Util.Type_error _ -> Error (Types.Invalid_input "Malformed team state")
let codec = W.make_state_codec ~state_schema_version:1 ~encode:Fun.id
  ~decode:(fun j -> Result.map (fun () -> j) (validate j)) ~validate ()
let sdk r = Result.map_error Types.string_of_error_category r
let binding : (string * (unit -> json) option ref) Eio.Fiber.key = Eio.Fiber.create_key ()
let run_action input _token =
  let rejected () = Types.Error {category=Invalid_input "team"; retryable=false;
    metadata=[]; message="No active team command"} in
  match Eio.Fiber.get binding, input with
  | Some (key, callback), `String received when received = key ->
    (match !callback with
     | None -> rejected ()
     | Some f ->
       callback := None;
       Types.Success (f ()))
  | _ -> rejected ()

let register rt =
  let* _ = sdk (Runtime.register_tool rt ~name:tool ~description:"Internal team transition"
    ~input_schema:(`Assoc ["type",str "string"]) ~handler:run_action ()) in
  let transitions = List.map (fun phase ->
      W.{name="run-" ^ phase; on=Command; event_name=phase;
        guard=Some (Types.Equals (Variable "stage", Literal (str phase)));
        action={set_state=[]; result_var=None;
          step=Some (Tool_call {tool_name=tool;input=str "{{payload}}"})}}) stages in
  let* _ = sdk (W.register_definition (Runtime.workflow_runtime rt)
    ~id:definition ~version:1 ~name:"Coding team" codec ~transitions
    ~timeout:3600. ~max_transitions:128 ()) in Ok ()

let create rt ~scope ~initial_state =
  sdk (W.create_instance_typed (Runtime.workflow_runtime rt) codec
    ~definition_id:definition ~definition_version:1 ~business_key:(hash scope ^ "-" ^ uid ()) ~initial_state ())
let runs rt ~scope =
  let* all = sdk (W.query_instances (Runtime.workflow_runtime rt)
    ~definition_id:definition ~definition_version:1
    ~state_predicate:(fun j -> get j "scope" = str scope) ()) in
  let all = List.sort (fun (a:Types.workflow_store) (b:Types.workflow_store) ->
    compare b.instance.created_at a.instance.created_at) all in
  Ok (List.filter (fun (s:Types.workflow_store) ->
    field s.instance.state "root" = Workspace.root (Runtime.workspace rt)) all)
let ready (s:Types.workflow_store) =
  s.instance.phase = Types.Instance_active &&
  not (List.exists (fun (c:Types.workflow_command) -> c.status = Command_pending) s.commands)
let advance rt (instance:Types.workflow_instance) f =
  let w = Runtime.workflow_runtime rt and id = instance.instance_id in
  let* current = sdk (W.get_store w id) in
  let* () = check (match current with
    | Some s -> ready s && s.instance.state_version = instance.state_version
    | None -> false) "Progress uncertain or changed. Inspect the saved run before continuing." in
  let key = uid () and name = status instance.state in
  let* receipt = sdk (W.send_command w ~instance_id:id ~name ~payload:(str key)
    ~idempotency_key:(string_of_int instance.state_version) ~source:"par-code" ()) in
  let* () = check (not receipt.duplicate) "Command already submitted. No replay." in
  let callback = ref (Some f) in
  let* s,_ = Eio.Fiber.with_binding binding (key, callback) (fun () ->
    sdk (Runtime.run_workflow_instance_once rt ~instance_id:id ~owner:key)) in
  let* () = check (s.instance.state_version = instance.state_version + 1 &&
    s.instance.phase = Types.Instance_active && Option.is_none !callback)
    (match s.instance.last_error with Some e -> Types.string_of_error_category e
     | None -> "PAR did not commit the team transition. Check the workspace before retrying.") in
  Ok s.instance
