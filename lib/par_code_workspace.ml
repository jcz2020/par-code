let trim_trailing_slash p =
  let rec go s =
    let n = String.length s in
    if n > 1 && s.[n - 1] = '/' then go (String.sub s 0 (n - 1)) else s
  in
  go p

let realpath_opt path =
  if path = "" then None
  else
    try Some (Unix.realpath path)
    with Unix.Unix_error _ | Not_found -> None

let resolve_candidate path =
  let path =
    let p = String.trim path in
    if p = "" then "" else if Filename.is_relative p then Filename.concat (Sys.getcwd ()) p else p
  in
  if path = "" then Error "workspace path is empty"
  else
    match realpath_opt path with
    | None -> Error (Printf.sprintf "workspace does not exist: %s" path)
    | Some canonical ->
      (try
         if (Unix.stat canonical).Unix.st_kind <> Unix.S_DIR then
           Error (Printf.sprintf "workspace is not a directory: %s" canonical)
         else Ok canonical
       with Unix.Unix_error (e, _, _) ->
         Error (Printf.sprintf "cannot inspect workspace %s: %s" canonical
                  (Unix.error_message e)))

let home_dir () =
  match Sys.getenv_opt "HOME" with
  | Some h when String.trim h <> "" ->
    (match realpath_opt h with Some r -> r | None -> trim_trailing_slash h)
  | _ ->
    (try
       let h = (Unix.getpwuid (Unix.getuid ())).Unix.pw_dir in
       match realpath_opt h with Some r -> r | None -> trim_trailing_slash h
     with _ -> "")

let is_under ~prefix path =
  let prefix = trim_trailing_slash prefix in
  let path = trim_trailing_slash path in
  prefix = "/"
  || path = prefix
  || String.starts_with ~prefix:(prefix ^ "/") path

let dedupe strings =
  let seen = Hashtbl.create 16 in
  List.filter
    (fun s ->
       if Hashtbl.mem seen s then false
       else begin Hashtbl.add seen s (); true end)
    strings

let protected_prefix_forms prefix =
  let prefix = trim_trailing_slash (String.trim prefix) in
  if prefix = "" then []
  else
    let canonical =
      try
        let p = trim_trailing_slash (Unix.realpath prefix) in
        if p = prefix then None else Some p
      with Unix.Unix_error _ | Not_found -> None
    in
    match canonical with
    | Some p -> [ prefix; p ]
    | None -> [ prefix ]

let sensitive_prefixes_for_home home =
  let base = Par.Workspace.default_policy () in
  let home = if home = "" then "" else trim_trailing_slash home in
  let extras =
    if home = "" then []
    else
      [ Filename.concat home ".par";
        Filename.concat home ".git-credentials";
        Filename.concat home ".netrc";
        Filename.concat home ".ssh";
        Filename.concat home ".aws";
        Filename.concat home ".gnupg" ]
  in
  dedupe
    (List.concat_map protected_prefix_forms
       (base.Par.Workspace.sensitive_prefixes @ extras))

let unsafe_root_reason ?home root =
  let root = trim_trailing_slash root in
  let home = match home with Some h -> trim_trailing_slash h | None -> home_dir () in
  if root = "/" then Some "the filesystem root exposes every readable path"
  else if home <> "" && root = home then
    Some "the home directory contains credentials and personal files"
  else if home <> "" && is_under ~prefix:root home then
    Some (Printf.sprintf "this folder contains the home directory (%s)" home)
  else
    match
      List.find_opt
        (fun prefix -> is_under ~prefix root)
        (sensitive_prefixes_for_home home)
    with
    | Some prefix ->
      Some (Printf.sprintf "this folder is inside a protected location (%s)" prefix)
    | None -> None

let policy_for_root () =
  let prefixes = sensitive_prefixes_for_home (home_dir ()) in
  Par.Workspace.make_policy ~sensitive_prefixes:prefixes

let runtime_workspace root =
  match resolve_candidate root with
  | Error _ as e -> e
  | Ok canonical ->
    (match unsafe_root_reason canonical with
     | Some reason -> Error (Printf.sprintf "unsafe workspace %s: %s" canonical reason)
     | None ->
       (match Par.Workspace.of_dir ~policy:(policy_for_root ()) canonical with
        | Ok ws -> Ok ws
        | Error e ->
          Error (Printf.sprintf "cannot construct workspace %s: %s"
                   canonical (Par.Types.string_of_error_category e))))

let admit_file workspace path =
  match Par.Workspace.admit workspace path with
  | Ok p -> Ok (Par.Workspace.to_string p)
  | Error e ->
    Error (Printf.sprintf "%s: %s" path (Par.Types.string_of_error_category e))

let tty_pair () =
  let isatty fd =
    try Unix.isatty fd with Unix.Unix_error _ -> false
  in
  (isatty Unix.stdin, isatty Unix.stdout)

let rec find_git_root dir =
  if Sys.file_exists (Filename.concat dir ".git") then Some dir
  else
    let parent = Filename.dirname dir in
    if parent = dir then None else find_git_root parent

let has_git_repo ~root = find_git_root root <> None

let mkdir_p dir =
  let rec go d =
    if d = "" || d = "/" || Sys.file_exists d then ()
    else begin
      go (Filename.dirname d);
      try Unix.mkdir d 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
    end
  in
  go dir

let read_whole_file path =
  try
    let ic = open_in_bin path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () ->
         let n = in_channel_length ic in
         really_input_string ic n)
  with Sys_error _ -> ""

let write_atomic path content =
  try
    mkdir_p (Filename.dirname path);
    let tmp = Printf.sprintf "%s.tmp.%d" path (Unix.getpid ()) in
    let oc =
      open_out_gen [ Open_wronly; Open_creat; Open_trunc; Open_binary ] 0o600 tmp
    in
    Fun.protect
      ~finally:(fun () -> if Sys.file_exists tmp then (try Sys.remove tmp with _ -> ()))
      (fun () ->
         output_string oc content;
         close_out oc;
         Sys.rename tmp path);
    Ok ()
  with Sys_error e -> Error e

let read_all_ic ic =
  let b = Buffer.create 128 in
  let chunk = Bytes.create 256 in
  let rec go () =
    match input ic chunk 0 (Bytes.length chunk) with
    | 0 -> Buffer.contents b
    | n -> Buffer.add_subbytes b chunk 0 n; go ()
    | exception End_of_file -> Buffer.contents b
  in
  go ()

let ensure_git_exclude ~root =
  match find_git_root root with
  | None -> Ok ()
  | Some git_root ->
    let argv =
      [| "git"; "-C"; git_root; "rev-parse"; "--git-path"; "info/exclude" |]
    in
    try
      let ic = Unix.open_process_args_in "git" argv in
      let out = read_all_ic ic in
      let status = Unix.close_process_in ic in
      (match status with
       | Unix.WEXITED 0 ->
         let rel = String.trim out in
         if rel = "" then Ok ()
         else
           let exclude =
             if Filename.is_relative rel then Filename.concat git_root rel else rel
           in
           let existing = read_whole_file exclude in
           let already =
             String.split_on_char '\n' existing
             |> List.exists (fun line ->
                    let line = String.trim line in
                    line = ".par/" || line = ".par")
           in
           if already then Ok ()
           else
             let separator =
               if existing = "" || existing.[String.length existing - 1] = '\n'
               then "" else "\n"
             in
             write_atomic exclude (existing ^ separator ^ ".par/\n")
       | _ -> Error "git rev-parse --git-path info/exclude failed")
    with Sys_error e -> Error e

let prompt_existing_path () =
  let rec ask () =
    Printf.eprintf "%s%!"
      (Par_code_i18n.t "workspace.choose_project");
    match input_line stdin with
    | exception End_of_file -> Error (Par_code_i18n.t "workspace.no_project")
    | line ->
      let line = String.trim line in
      if line = "" then Error (Par_code_i18n.t "workspace.no_project")
      else
        match resolve_candidate line with
        | Ok root ->
          (match unsafe_root_reason root with
           | None -> Ok root
           | Some reason ->
             Printf.eprintf "Cannot use %s: %s\n%!" root reason;
             ask ())
        | Error msg ->
          Printf.eprintf "%s\n%!" msg;
          ask ()
  in
  ask ()

let prepare ?(interactive=false) ?workspace () =
  let requested = Option.map String.trim workspace in
  let start =
    match requested with
    | Some p when p <> "" -> Ok p
    | Some _ -> Error "--workspace requires a directory"
    | None ->
      (try Ok (Sys.getcwd ()) with Sys_error e -> Error e)
  in
  let resolved =
    match start with
    | Error _ as e -> e
    | Ok candidate ->
      (match resolve_candidate candidate with
       | Error _ as e -> e
       | Ok root ->
         (match unsafe_root_reason root with
          | None -> Ok root
          | Some reason when interactive ->
            Printf.eprintf
              "Current folder %s is not safe for an agent workspace: %s.\n%!"
              root reason;
            prompt_existing_path ()
          | Some reason ->
            Error
              (Printf.sprintf
                 "refusing unsafe workspace %s: %s. Run inside a project or pass --workspace DIR."
                 root reason)))
  in
  match resolved with
  | Error _ as e -> e
  | Ok root ->
    (try
       Unix.chdir root;
       (match ensure_git_exclude ~root with
        | Ok () -> ()
        | Error e -> Printf.eprintf "[git] could not ignore .par/: %s\n%!" e);
       runtime_workspace root
     with Unix.Unix_error (e, _, _) ->
       Error (Printf.sprintf "cannot enter %s: %s" root (Unix.error_message e)))
