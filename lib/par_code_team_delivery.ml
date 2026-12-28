open Par
open Par_code_team
module S = Par_code_snapshot

let capture root =
  let* () = check (not (S.is_whole_home root)) "Unsafe project root" in
  let* _ = S.capture ~root ~reason:"Team protection snapshot" in
  S.head ~root

let tree ~root ~baseline dir =
  if dir = root then S.workspace_tree ~root ~baseline
  else S.worker_tree ~root ~baseline ~worker:dir

let conflicts paths =
  let paths = List.map String.lowercase_ascii paths in
  not (unique paths) || List.exists (fun a ->
    List.exists (fun b -> String.starts_with ~prefix:(a ^ "/") b) paths) paths

let verify ~root ~baseline ~dir ~revision =
  let* current = tree ~root ~baseline dir in
  check (current = revision) ("Review invalidated by changes in " ^ dir)

let workspace ~root dir =
  if dir = root then Par_code_workspace.runtime_workspace dir
  else
    let parent = Filename.dirname dir in
    let* () = check (Unix.realpath dir = dir && (parent = Unix.realpath "/tmp" ||
      (parent = Unix.realpath (Filename.get_temp_dir_name ()) &&
       Filename.dirname parent = Unix.realpath "/tmp")) &&
      String.starts_with ~prefix:"par-team-" (Filename.basename dir) &&
      (Unix.lstat dir).st_kind = S_DIR && (Unix.stat dir).st_uid = Unix.getuid () &&
      (Unix.stat dir).st_perm land 0o077 = 0) "Invalid worker directory" in
    Par_code_workspace.runtime_workspace dir

let identity dir =
  let st = Unix.lstat dir in
  Printf.sprintf "%d/%d" st.st_dev st.st_ino

let validate_dirs ~root ~parallel dirs identities =
  let* () = check (unique dirs && List.length dirs = List.length identities &&
    List.for_all (fun dir -> (dir <> root) = parallel) dirs)
    "Invalid team workspace list" in
  let* _ = traverse (fun (dir,expected) ->
    let* _ = workspace ~root dir in
    check (identity dir = expected) "Team directory replaced. Inspect the retained workspace.")
    (List.combine dirs identities) in
  Ok ()

let prepare ~root ~baseline ~parallel count =
  let* base = S.snapshot_tree ~root ~baseline in
  if not parallel then Ok [root] else
    traverse (fun _ ->
      let* dir = S.export_workspace ~root ~baseline in
      let* _ = workspace ~root dir in
      let* () = verify ~root ~baseline ~dir ~revision:base in
      Ok dir) (List.init count Fun.id)

let read_file dir path =
  let full = Filename.concat dir path in
  if Sys.file_exists full && Unix.realpath full = full && (Unix.lstat full).st_kind = S_REG
  then Some (In_channel.with_open_bin full In_channel.input_all)
  else None

let matches_review ~root ~dir ~staged path =
  let executable dir =
    let full = Filename.concat dir path in
    Sys.file_exists full && (Unix.stat full).st_perm land 0o111 <> 0 in
  match List.assoc_opt path staged, read_file dir path with
  | Some bytes, Some reviewed -> bytes = reviewed && executable dir = executable root
  | _ -> false

let verify_bytes dir expected =
  let* actual = Par_code_file_revision.directory dir in
  check (str actual = expected) ("Review invalidated by workspace bytes in " ^ dir)

let merge (env:Par_code_team_worker.t) ~baseline ~verify_workers revisions =
  let ws = Runtime.workspace env.rt in
  let root = Workspace.root ws in
  let* base = S.snapshot_tree ~root ~baseline in
  let unchanged () =
    let* () = verify ~root ~baseline ~dir:root ~revision:base in
    verify_workers () in
  let* () = unchanged () in
  let* changes = traverse (fun (dir,tree) ->
    let* files = S.team_diff ~root ~baseline ~tree in
    let* patch = S.team_patch ~root ~baseline ~tree in
    let* worker = workspace ~root dir in
    let* () = check (List.for_all (fun path ->
        clean path && Par_code_approvals.ordinary_target ws path &&
        Par_code_approvals.ordinary_target worker path &&
        List.for_all (fun dir ->
          let full = Filename.concat dir path in
          if Sys.file_exists full then
            Unix.realpath full = full && (Unix.lstat full).st_kind = S_REG
          else not (Sys.file_exists (Filename.dirname full)) ||
               Unix.realpath (Filename.dirname full) = Filename.dirname full)
          [root;dir]) files) "Unsafe or unsupported team path" in
    Ok (files,patch)) revisions in
  let files = List.concat_map fst changes in
  let* () = check (not (conflicts files)) "Conflicting task paths. Workspaces retained." in
  if files = [] then Ok base else
  let patch = String.concat "" (List.map snd changes) in
  let input = `Assoc ["patch",str patch; "dry_run",`Bool false] in
  let* ast = match Apply_patch.parse_diff patch with
    | Ok l -> Ok l
    | Error _ -> Error "Cannot safely parse the combined diff" in
  let parsed = List.map (fun (fp:Apply_patch.file_patch) ->
        if fp.new_path = "" then fp.old_path else fp.new_path) ast in
  let* () = check (not (List.exists (fun (fp:Apply_patch.file_patch) ->
    fp.is_binary || fp.is_deleted || fp.hunks = []) ast)) "Unsupported file operation" in
  let* () = check (List.sort compare parsed = List.sort compare files)
    "The patch does not cover every changed file" in
  let* staged = match Apply_patch.apply ~read_file:(read_file root)
      ~file_exists:(fun path -> Sys.file_exists (Filename.concat root path)) ast with
    | Ok r -> Ok r.staged
    | Error e -> Error (Apply_patch.string_of_apply_error e) in
  let reviewed () = List.for_all2 (fun (dir,_) (paths,_) ->
      List.for_all (matches_review ~root ~dir ~staged) paths) revisions changes in
  let* () = check (reviewed ())
      "Staged bytes or modes differ from review. No changes applied." in
  let ctx = Hook.{tool_name="apply_patch";tool_call_id="team-merge";input;has_ui=true} in
  let* () = match Par_code_tool_review.hook ~rt:env.rt ~ui:(lazy env.ui)
      ~label:("Lead · integrate · " ^ root ^ "\n") ~allow_noninteractive_edits:false ctx with
    | Hook.Allow -> Ok ()
    | _ -> Error "Integration requires approval of the complete reviewed revision" in
  let* () = unchanged () in
  let* _ = capture root in
  let* () = unchanged () in
  let* () = check (not (Cancellation.is_cancelled env.token)) "Stopped" in
  match Tool_registry.resolve (Runtime.tool_registry env.rt) "apply_patch" with
  | None -> Error "Missing PAR patch tool"
  | Some apply ->
    match apply input env.token with
    | Types.Success _ ->
      let* current = tree ~root ~baseline root in
      let* actual = S.team_diff ~root ~baseline ~tree:current in
      let* () = check (List.sort compare actual = List.sort compare files && reviewed () &&
        List.for_all (fun (path,bytes) -> read_file root path = Some bytes) staged)
        "Integration verification failed. Inspect /undo and retained workspaces." in
      Ok current
    | Types.Error e -> Error e.message
    | _ -> Error "Unconfirmed integration. Do not replay."

(* Never follow a symlink when discarding an approved private directory. *)
let rec remove_tree dir =
  if (Unix.lstat dir).st_kind = Unix.S_DIR then begin
    Array.iter (fun name -> remove_tree (Filename.concat dir name)) (Sys.readdir dir);
    Unix.rmdir dir
  end else Sys.remove dir

(* Claim a private directory by rename, then check the object we actually
   claimed. A replacement at the public name never becomes a deletion target. *)
let cleanup_one ~root ~dir ~expected ~bytes =
  let* () = validate_dirs ~root ~parallel:true [dir] [expected] in
  let* () = verify_bytes dir bytes in
  let holder = Filename.temp_dir ~temp_dir:(Filename.dirname dir) "par-clean-" "" in
  let claimed = Filename.concat holder "worker" in
  Fun.protect ~finally:(fun () -> try Unix.rmdir holder with Unix.Unix_error _ -> ()) (fun () ->
    Unix.rename dir claimed;
    let saved msg = Error (msg ^ " · inspect " ^ claimed) in
    try
      if identity claimed <> expected then saved "Workspace replaced during cleanup"
      else match verify_bytes claimed bytes with
        | Error msg -> saved msg
        | Ok () -> remove_tree claimed; Ok ()
    with Unix.Unix_error (e,_,_) -> saved (Unix.error_message e))
