(* A project may offer templates but cannot activate them. Accepted versions
   are copied into a user-owned catalogue, scoped by canonical project root. *)
open Par_code_team
type kind = Role | Team
let key = function Role -> "roles" | Team -> "teams"
let encoded data = Yojson.Safe.pretty_to_string ~std:true data ^ "\n"
let file scope = Filename.concat (C.config_dir ())
  ("team-library-" ^ (if scope = "" then "user" else hash scope) ^ ".json")
let blank : json = `Assoc ["roles",`Assoc []; "teams",`Assoc [];
  "learning",`Bool true; "experience",`List []; "drafts",`Assoc []]

let read_file path =
  try
    let stat = Unix.lstat path in
    if stat.st_kind <> S_REG || stat.st_size > 4_194_304 then Error "Unsafe or oversized file"
    else Ok (In_channel.with_open_bin path (fun ic -> Yojson.Safe.from_string (In_channel.input_all ic)))
  with Sys_error e | Yojson.Json_error e -> Error e
    | Unix.Unix_error (e,_,_) -> Error (Unix.error_message e)

let load scope =
  let path = file scope in
  if Sys.file_exists path then read_file path else Ok blank

let write_locked scope data =
  let path = file scope and data = encoded data in
  if String.length data > 4_194_304 then Error "Catalogue full. Export or delete old learning records."
  else
    let tmp,oc = Filename.open_temp_file ~temp_dir:(C.config_dir ()) "team" ".tmp" in
    Fun.protect ~finally:(fun () ->
      close_out_noerr oc; if Sys.file_exists tmp then Sys.remove tmp) (fun () ->
      output_string oc data; flush oc; Unix.fsync (Unix.descr_of_out_channel oc);
      close_out oc; Sys.rename tmp path; Ok ())

(* Lock a stable sibling, since atomic replacement changes the catalogue inode.
   Never hold the lock while the user is reviewing a prompt. *)
let with_current ?expected scope f =
  let fd = Unix.openfile (file scope ^ ".lock") [O_CREAT;O_RDWR;O_CLOEXEC] 0o600 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
    Unix.lockf fd Unix.F_LOCK 0;
    let* data = load scope in
    let* () = check (Option.fold ~none:true ~some:((=) data) expected)
      "Catalogue changed. Review the current records before continuing." in
    f data)

let update ?expected scope f =
  with_current ?expected scope (fun data ->
    let* next = f data in
    if next = data then Ok () else write_locked scope next)

let entry data kind id = get (get data (key kind)) id
let set data kind id history =
  put data [key kind,put (get data (key kind)) [id,history]]
let versions history = if history = `Null then [] else list history "versions"
let active history =
  if history = `Null || int history "active" < 0 then None else List.nth_opt (versions history) (int history "active")
let builtin kind id = match kind with
  | Role -> Option.map role_json (List.find_opt (fun r -> r.id=id) defaults)
  | Team when id = "coding" -> Some (pack_json standard)
  | Team -> None
let lookup ~scope kind id =
  let* data = load scope in
  let* user = load "" in
  let here = entry data kind id in
  let h = if here = `Null then entry user kind id else here in
  let value = if h = `Null then builtin kind id else active h in
  match value with Some v -> Ok v | None -> Error ("Unknown or disabled " ^ id)

(* Teams embed versioned roles. A later edit must not silently alter the
   template, but an explicit disable still prevents starting it. *)
let require_enabled local user p =
  let enabled kind id =
    let h = entry local kind id in
    let h = if h = `Null then entry user kind id else h in
    check (h = `Null || Option.is_some (active h)) ("Disabled " ^ id) in
  let* () = enabled Team p.key in
  let* _ = traverse (fun r -> enabled Role r.id) p.members in
  Ok ()

let check_enabled scope p =
  let* local = load scope in
  let* user = load "" in
  require_enabled local user p

let validate_item kind j = match kind with
  | Role -> let* r = role j in Ok (role_json r)
  | Team -> let* p = pack j in Ok (pack_json p)

let publish data kind value =
  let* item = validate_item kind value in
  let id = field item "id" in
  let* () = check (Option.is_none (builtin kind id)) "Copy a built-in before editing it" in
  let old = versions (entry data kind id) in
  let next = List.length old in
  let item = put item ["version",`Int (next+1)] in
  Ok (set data kind id (`Assoc ["active",`Int next; "versions",`List (old @ [item])]))

let switch data kind id version =
  let h = entry data kind id in
  let* () = check (h <> `Null && version >= 0 && version <= List.length (versions h))
    "No such saved version" in
  Ok (set data kind id (put h ["active",`Int (version-1)]))

let export scope filename data =
  let* () = check (Filename.basename filename=filename && Filename.check_suffix filename ".json")
      "Use a new .json file in the project root" in
  let path = Filename.concat scope filename in
  let oc = open_out_gen [Open_wronly;Open_creat;Open_excl;Open_binary] 0o600 path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc (encoded data);close_out oc;Ok ())

let manage ~scope ~say ~confirm ~last kind args =
  let target,args = match args with "--user"::xs -> "",xs | _ -> scope,args in
  let lookup = lookup ~scope:target in
  let publish_here item =
    let* item = validate_item kind item in
    if confirm ("Review before enabling " ^ key kind ^ "\n" ^ encoded item)
    then update target (fun data -> publish data kind item)
    else Error "Nothing enabled" in
  let new_team id names =
    let* extra = traverse (fun name ->
        let* value = lookup Role name in role value) names in
    publish_here (pack_json {standard with key=id;members=defaults @ extra}) in
  let description id words = { (List.nth defaults 1) with
      id; name=id; description=String.concat " " words; model=""; max_concurrency=1 } in
  match args with
  | [] ->
    let* data = load target in
    let builtins = if kind = Role then List.map (fun r -> r.id) defaults else ["coding"] in
    say (String.concat " · " builtins);
    List.iter (fun (id,h) -> say (Printf.sprintf "%s · %s (%d versions)" id
      (match active h with Some v -> "v" ^ string_of_int (int v "version") | None -> "disabled")
      (List.length (versions h)))) (Yojson.Safe.Util.to_assoc (get data (key kind)));
    Ok ()
  | ["show";id] -> let* item = lookup kind id in say (encoded item);Ok ()
  | ["disable";id] -> update target (fun data -> switch data kind id 0)
  | ["rollback";id;n] ->
    update target (fun data -> switch data kind id (Option.value (int_of_string_opt n) ~default:(-1)))
  | ["copy";src;id] ->
    let* value = lookup kind src in
    let value = if kind = Role then
        put value ["id",str id;"capabilities",strings ["read";"search"];
          "accepts",strings ["investigation"];"model",str ""] else put value ["id",str id] in
    publish_here value
  | ["import";filename] ->
    let* () = check (Filename.basename filename = filename && Filename.check_suffix filename ".json")
      "Import a regular JSON file in the project root" in
    let* item = read_file (Filename.concat scope filename) in publish_here item
  | ["export";id;filename] ->
    let* item = lookup kind id in export scope filename item
  | ["save";id] when kind = Team ->
    let* state = last () in
    let* () = check (field state "stage" = "done") "Only completed teams can be saved" in
    publish_here (put (get state "team") ["id",str id])
  | ("create"|"edit")::id::names when kind = Team -> new_team id names
  | ("create"|"edit")::id::(_::_ as words) ->
    publish_here (role_json (description id words))
  | _ -> Error "Use [--user] show|create|edit|copy|disable|import|export|rollback|save"
