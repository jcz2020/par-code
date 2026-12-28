(* Product types shared by the terminal and the workflow adapter. *)
open Par
module C = Par_code_config
module P = Par_code_providers
type json = Yojson.Safe.t
type role = {
  id : string; version : int; name : string; description : string;
  model : string; fallback : bool; skills : string list;
  capabilities : string list; accepts : string list; max_concurrency : int
}
type pack = { key : string; revision : int; members : role list; parallel : bool }
type verdict = Passed | Changes_requested | Blocked

let ( let* ) = Result.bind
let str x : json = `String x
let strings xs : json = `List (List.map str xs)
let get j key = Yojson.Safe.Util.member key j
let field j key = Yojson.Safe.Util.to_string (get j key)
let int j key = Yojson.Safe.Util.to_int (get j key)
let list j key = Yojson.Safe.Util.to_list (get j key)
let texts j key = List.map Yojson.Safe.Util.to_string (list j key)
let put j fields : json =
  `Assoc (fields @ List.filter (fun (k, _) -> not (List.mem_assoc k fields))
            (Yojson.Safe.Util.to_assoc j))
let valid_id id =
  String.length id > 0 && String.length id <= 48 &&
  String.for_all (function 'a'..'z' | '0'..'9' | '_' | '-' -> true | _ -> false) id
let check b msg = if b then Ok () else Error msg
let clean s = String.for_all (fun c -> c >= ' ' && c <> '\127') s
let unique xs = List.length xs = List.length (List.sort_uniq compare xs)
let uid () = Types.Task_id.to_string (Types.Task_id.create ())
let hash s = Digestif.SHA256.(to_hex (digest_string s))

let builtin id name description capabilities accepts max_concurrency =
  { id; name; description; capabilities; accepts; max_concurrency;
    version = 1; model = ""; skills = []; fallback = true }

let defaults = [
  builtin "lead" "Lead" "Decompose the goal and deliver evidence. Never certify your own work."
    ["read";"search"] ["plan";"delivery"] 1;
  builtin "explorer" "Explorer" "Investigate the repository. Report facts, paths and risks."
    ["read";"search"] ["investigation"] 4;
  builtin "developer" "Developer" "Implement the assigned change. Run relevant tests and report results."
    ["read";"search";"write";"verify"] ["implementation"] 2;
  builtin "reviewer" "Reviewer" "Independently inspect the specified revision and run verification. Do not edit."
    ["read";"search";"verify"] ["review";"verification"] 1
]
let standard = {key="coding"; revision=1; members=defaults; parallel=false}

let role_json r : json =
  `Assoc ["id",str r.id; "version",`Int r.version; "name",str r.name;
    "description",str r.description; "model",str r.model;
    "fallback",str (if r.fallback then "main" else "none");
    "skills",strings r.skills; "capabilities",strings r.capabilities;
    "accepts",strings r.accepts; "max_concurrency",`Int r.max_concurrency]

let validate r =
  let reference = List.find_opt (fun b -> b.id = r.id) defaults in
  let ceiling, accepts, limit = match reference with
    | Some b -> b.capabilities, b.accepts, b.max_concurrency
    | None -> ["read";"search"], ["investigation"], 4
  in
  let subset xs ys = unique xs && List.for_all (fun x -> List.mem x ys) xs in
  let* () = check (valid_id r.id && r.version > 0 && r.name <> "" &&
                  String.length r.name <= 80 && String.length r.description <= 4096 &&
                  List.for_all clean [r.name;r.description;r.model]) "Invalid role definition" in
  let* () = check (subset r.capabilities ceiling && r.accepts <> [] &&
                   subset r.accepts accepts && List.for_all valid_id r.skills &&
                   r.max_concurrency > 0 && r.max_concurrency <= limit)
      ("Role exceeds its allowed scope: " ^ r.id) in
  Ok r

let role j =
  try
    let fallback = field j "fallback" in
    let* () = check (List.mem fallback ["none";"main"]) "Invalid fallback" in
    validate { id=field j "id"; version=int j "version"; name=field j "name";
      description=field j "description"; model=field j "model"; fallback=fallback="main";
      skills=texts j "skills"; capabilities=texts j "capabilities";
      accepts=texts j "accepts"; max_concurrency=int j "max_concurrency" }
  with Yojson.Safe.Util.Type_error _ -> Error "Malformed role"

let rec traverse f = function
  | [] -> Ok []
  | x::xs -> let* y = f x in let* ys = traverse f xs in Ok (y::ys)

let pack_json p : json =
  `Assoc ["id",str p.key; "version",`Int p.revision; "parallel",`Bool p.parallel;
          "members",`List (List.map role_json p.members)]

let pack j =
  try
    let key = field j "id" and revision = int j "version" in
    let parallel = Yojson.Safe.Util.to_bool (get j "parallel") in
    let* members = traverse role (list j "members") in
    let ids = List.map (fun r -> r.id) members in
    let* () = check (valid_id key && revision > 0 && unique ids && List.length ids <= 8 &&
      List.for_all (fun b -> List.exists (fun r ->
         b.id=r.id && List.for_all (fun k -> List.mem k r.accepts) b.accepts &&
         (not parallel || r.id <> "developer" || r.max_concurrency = 2)) members) defaults)
      "Missing or incompatible team roles" in
    Ok {key;revision;parallel;members}
  with Yojson.Safe.Util.Type_error _ -> Error "Malformed team"

let route cfg reference =
  let profiles = C.profiles cfg in
  let provider, model = P.parse_model_ref ~profiles reference in
  match provider with
  | None -> Error ("Expected configured profile/model: " ^ reference)
  | Some name ->
    match P.find_profile profiles name with
    | Some p when C.memory_allowed_for_profile cfg p && clean model && model <> "" ->
      Ok (C.model_config_for cfg ~provider:name model)
    | _ -> Error ("Unauthorized model endpoint: " ^ name)

let freeze (cfg:C.config) p =
  let main = (C.active_profile cfg).name ^ "/" ^ cfg.model in
  let* members = traverse (fun r ->
    let model = Option.value (List.assoc_opt r.id cfg.agent_models)
      ~default:(if r.model = "" then main else r.model) in
    let* _ = route cfg model in Ok {r with model}) p.members in
  let* _ = route cfg main in
  Ok ({p with members},main)

let endpoint (profile:P.profile) =
  (* Paths can identify distinct tenants even when only case differs. *)
  let base = match profile.api_base with
    | Some s when String.trim s <> "" -> String.trim s
    | _ -> C.effective_base profile in
  hash (P.string_of_api profile.api ^ " " ^ base)

let endpoints cfg p main =
  let* routes = traverse (fun key ->
    let* m = route cfg key in
    match m.provider with
    | `Custom name ->
      (match P.find_profile (C.profiles cfg) name with
      | Some p -> Ok (key,str (endpoint p))
      | None -> Error "Missing profile")
    | _ -> Error "Unknown route")
    (List.sort_uniq compare (main :: List.map (fun r -> r.model) p.members)) in
  Ok (`Assoc routes : json)

let tools r =
  List.concat_map (function
    | "read" -> ["read";"ls"] | "search" -> ["grep";"find"]
    | "verify" -> ["bash"] | "write" -> ["edit";"write";"apply_patch"] | _ -> [])
    r.capabilities

let can_fallback r ~main ~used_tool ~cancelled (error : Types.error_category) =
  r.fallback && r.model <> main && not (used_tool || cancelled) &&
  match error with
  | Types.Timeout | Rate_limited -> true
  | External_failure msg ->
    List.mem msg ["502";"503";"504";"connection reset";"temporarily unavailable"] ||
    List.exists (fun prefix -> String.starts_with ~prefix msg)
      ["Server error 502:";"Server error 503:";"Server error 504:"]
  | _ -> false

let verdict text =
  match String.split_on_char '\n' (String.trim text) with
  | line::_ when String.trim line = "Passed" -> Passed
  | line::_ when String.trim line = "Changes requested" -> Changes_requested
  | _ -> Blocked

let valid_review ~artifact ~revision ~current ~reviewer ~author ~outcome =
  artifact <> "" && revision <> "" && revision = current &&
  reviewer <> author && outcome = Passed

let plan text =
  try
    let j = Yojson.Safe.from_string (String.trim text) in
    let investigations = texts j "investigations" and changes = texts j "changes" in
    let* () = check (investigations <> [] && List.length investigations <= 4 &&
            changes <> [] && List.length changes <= 2 &&
            List.for_all (fun s -> String.trim s <> "" && String.length s <= 4096)
              (investigations @ changes)) "Lead plan exceeds team limits" in
    Ok (investigations,changes)
  with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> Error "Invalid Lead plan"

let task ~id ~assignee ~kind ~message ~after : json =
  `Assoc ["id", str id; "role", str assignee; "kind", str kind;
          "message", str message; "after", strings after]

let request_task p tasks ~from t =
  let id = field t "id" and target = field t "role" and deps = texts t "after" in
  let accepts = List.exists (fun r -> r.id = target && List.mem (field t "kind") r.accepts) p.members in
  let known k = List.exists (fun e -> field e "id" = k) tasks in
  let* () = check (valid_id id && accepts && not (known id) && unique deps &&
      List.for_all known deps && List.length tasks < 32 &&
      (from = "lead" || (from = "developer" && target = "reviewer" &&
         List.exists (fun e -> List.mem (field e "id") deps && field e "role" = from) tasks)))
      "Unapproved delegation or cyclic dependency" in
  Ok (tasks @ [t])

let task_result results id = List.find_opt (fun j -> field j "id" = id) results
let task_status results id =
  match task_result results id with None -> "pending" | Some j -> field j "status"
let submit_artifact ~task_id ~kind ~source ~base ~revision : json =
  `Assoc ["task",str task_id; "type",str kind; "source",str source;
          "baseline",str base; "revision",str revision]
let request_review p tasks ~author ~id ~message =
  request_task p tasks ~from:"developer"
    (task ~id ~assignee:"reviewer" ~kind:"review" ~message ~after:[author])
let request_changes ~attempts = attempts = 1
let complete_task ~task ~status ~output ~artifact ~attempts =
  put task ["status",str status; "output",str output; "artifact",artifact; "attempts",`List attempts]
