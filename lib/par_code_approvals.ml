open Par

let approvals_path () =
  Filename.concat (Filename.concat (Sys.getcwd ()) ".par") "approvals.json"

let load () : string list =
  let path = approvals_path () in
  if not (Sys.file_exists path) then []
  else
    try
      let ic = open_in path in
      let n = in_channel_length ic in
      let s = Bytes.create n in
      really_input ic s 0 n;
      close_in ic;
      match Yojson.Safe.from_string (Bytes.to_string s) with
      | `List xs -> List.filter_map Yojson.Safe.Util.to_string_option xs
      | _ -> []
    with _ -> []

let add (pattern : string) : unit =
  let current = load () in
  let updated =
    if List.mem pattern current then current
    else current @ [pattern]
  in
  let path = approvals_path () in
  let par_dir = Filename.concat (Sys.getcwd ()) ".par" in
  if not (Sys.file_exists par_dir) then
    (try Unix.mkdir par_dir 0o755 with Unix.Unix_error _ -> ());
  let tmp = path ^ ".tmp" in
  let oc = open_out tmp in
  let json = `List (List.map (fun s -> `String s) updated) in
  output_string oc (Yojson.Safe.pretty_to_string ~std:true json);
  output_char oc '\n';
  close_out oc;
  Sys.rename tmp path

type class_ =
  | In_project
  | External_path of string list
  | Sensitive of string list
  | Unknown

let delete_class_commands = ["rm"; "mv"; "dd"; "shred"; "truncate"]

let looks_like_path s =
  String.contains s '/' ||
  (String.length s > 0 && s.[0] = '.') ||
  (String.length s > 0 && s.[0] = '/')

let is_special_file s =
  List.mem s [ "/dev/null"; "/dev/stdin"; "/dev/stdout"; "/dev/stderr" ]

let extract_redirect_targets s =
  let targets = ref [] in
  let len = String.length s in
  let i = ref 0 in
  while !i < len do
    if !i < len - 1 && s.[!i] = '>' then begin
      let j = ref (!i + 1) in
      if !j < len && s.[!j] = '>' then incr j;
      while !j < len && (s.[!j] = ' ' || s.[!j] = '\t') do incr j done;
      let start = !j in
      while !j < len && s.[!j] <> ' ' && s.[!j] <> ';' && s.[!j] <> '|' && s.[!j] <> '&' do incr j done;
      if !j > start then
        targets := String.sub s start (!j - start) :: !targets;
      i := !j
    end else
      incr i
  done;
  List.rev !targets

let extract_shell_string_args argv =
  let result = ref [] in
  let args = Array.of_list argv in
  for i = 0 to Array.length args - 1 do
    let a = args.(i) in
    if (a = "-c" || String.length a > 2 && String.sub a 0 2 = "-c") && i + 1 < Array.length args then begin
      let shell_str = args.(i + 1) in
      result := extract_redirect_targets shell_str @ !result;
      let tokens = String.split_on_char ' ' shell_str in
      List.iter (fun t ->
        if looks_like_path t then result := t :: !result
      ) tokens
    end
  done;
  !result

let string_ends_with ~suffix s =
  let ls = String.length s and lx = String.length suffix in
  ls >= lx && String.sub s (ls - lx) lx = suffix

let string_has_shell_meta s =
  String.contains s '$' || String.contains s '~' || String.contains s '`'

let sensitive_basenames =
  [ ".env"; ".env.local"; ".env.development"; ".env.production";
    "id_rsa"; "id_ed25519"; "id_ecdsa"; ".git-credentials"; ".netrc" ]

let sensitive_suffixes = [ ".pem"; ".key"; ".p12"; ".pfx"; ".kdbx" ]

let sensitive_components = [ ".ssh"; ".aws"; ".gnupg" ]

(** True for files a model must not read through a silent bash command:
    dotenv files, private keys and certificate/keystore suffixes, plus the
    conventional secret directories. `.env.example` is intentionally not
    listed: templates carry no secrets. *)
let is_sensitive_path p =
  let base = Filename.basename p in
  let parts = String.split_on_char '/' p in
  List.mem base sensitive_basenames
  || List.exists (fun suffix -> string_ends_with ~suffix base) sensitive_suffixes
  || List.exists (fun component -> List.mem component parts) sensitive_components

let flag_value a =
  if String.length a > 1 && a.[0] = '-' then
    match String.index_opt a '=' with
    | Some i when i + 1 < String.length a ->
      Some (String.sub a (i + 1) (String.length a - i - 1))
    | _ -> None
  else None

(** Path-like tokens, including the value of [--flag=value] options (for
    example [git diff --no-index=/outside] and [--output=/tmp/log]). *)
let path_exists p =
  try
    ignore (Unix.lstat p);
    true
  with Unix.Unix_error _ -> false

let path_candidates argv =
  let out = ref [] in
  let add a =
    if looks_like_path a || is_sensitive_path a || path_exists a then
      out := a :: !out
  in
  (match argv with
   | [] -> ()
   | _argv0 :: args -> List.iter add args);
  List.iter
    (fun a ->
       match flag_value a with
       | Some v when looks_like_path v || is_sensitive_path v || path_exists v ->
         out := v :: !out
       | _ -> ())
    argv;
  List.rev !out

let inspect_commands =
  [ "ls"; "cat"; "head"; "tail"; "grep"; "find"; "wc"; "diff";
    "stat"; "file"; "du"; "df"; "which"; "pwd"; "echo"; "date";
    "whoami"; "hostname"; "uname"; "uptime" ]

let always_ask_commands =
  [ "env"; "printenv"; "ps"; "top"; "sudo"; "su"; "doas"; "xargs";
    "kill"; "pkill"; "killall"; "crontab"; "systemctl"; "service";
    "launchctl"; "docker"; "podman"; "kubectl"; "helm"; "gh" ]

let shell_interpreters =
  [ "sh"; "bash"; "zsh"; "dash"; "fish"; "python"; "python3";
    "node"; "ruby"; "perl"; "pwsh" ]

let git_read_subcommands = [ "status"; "log"; "diff"; "show" ]

let is_git_read argv =
  match argv with
  | "git" :: sub :: _ -> List.mem sub git_read_subcommands
  | _ -> false

let has_shell_string argv =
  List.exists
    (fun a ->
       a = "-c"
       || (String.length a >= 2 && a.[0] = '-'
           && a.[String.length a - 1] = 'c'))
    argv

let find_runs_programs argv =
  match argv with
  | "find" :: _ ->
    List.exists
      (fun a ->
         List.mem a
           [ "-exec"; "-execdir"; "-ok"; "-okdir"; "-delete";
             "-fprint"; "-fprint0"; "-fprintquoted"; "-fprintf"; "-fls" ])
      argv
  | _ -> false

let git_runs_outside_or_pushes argv =
  match argv with
  | "git" :: _ ->
    List.exists
      (fun a ->
         a = "--no-index" || a = "--ext-diff" || a = "--output"
         || a = "-c" || a = "--config-env" || a = "push"
         || (String.length a >= 10 && String.sub a 0 10 = "--ext-diff")
         || (String.length a >= 9 && String.sub a 0 9 = "--output="))
      argv
  | _ -> false

let trim_trailing_slash p =
  let rec go s =
    let n = String.length s in
    if n > 1 && s.[n - 1] = '/' then go (String.sub s 0 (n - 1)) else s
  in
  go p

let path_under ~root path =
  let root = trim_trailing_slash root in
  if root = "/" then String.length path > 0 && path.[0] = '/'
  else
    path = root
    || (String.length path > String.length root
        && String.sub path 0 (String.length root) = root
        && path.[String.length root] = '/')

let resolved_outside_root ws c =
  let root = Par.Workspace.root ws in
  let full = if Filename.is_relative c then Filename.concat root c else c in
  try
    let canonical = Unix.realpath full in
    let canonical_root =
      try Unix.realpath root with Unix.Unix_error _ -> root
    in
    not (path_under ~root:canonical_root canonical)
  with Unix.Unix_error _ -> false

let classify (ws : Par.Workspace.workspace) ~(argv : string list) : class_ =
  let argv0 = match argv with x :: _ -> x | [] -> "" in
  let is_delete = List.exists (fun cmd -> argv0 = cmd) delete_class_commands in
  if is_delete then External_path [argv0]
  else
    let candidates = path_candidates argv in
    let candidates = extract_shell_string_args argv @ candidates in
    if candidates = [] then In_project
    else
      let external_paths = ref [] in
      let sensitive_paths = ref [] in
      let unknown = ref false in
      List.iter (fun c ->
        if not !unknown && not (is_special_file c) then
          if string_has_shell_meta c then unknown := true
          else if resolved_outside_root ws c then
            external_paths := c :: !external_paths
          else if is_sensitive_path c then
            sensitive_paths := c :: !sensitive_paths
          else
          match Workspace.admit ws c with
          | Ok _ -> ()
          | Error (Types.Invalid_input msg) when msg = "absolute path not under any workspace root" ->
            external_paths := c :: !external_paths
          | Error (Types.Permission_denied _) ->
            sensitive_paths := c :: !sensitive_paths
          | Error _ ->
            (* Error mapping table:
               - Invalid_input "path contains .." → Unknown (fail-closed)
               - Invalid_input "path contains :"  → Unknown (fail-closed)
               - any other error                  → Unknown (fail-closed)
               We treat all non-mapped errors as Unknown for safety. *)
            unknown := true
      ) candidates;
      if !unknown then Unknown
      else if !external_paths <> [] then External_path (List.rev !external_paths)
      else if !sensitive_paths <> [] then Sensitive (List.rev !sensitive_paths)
      else In_project

type command_verdict =
  | Allow
  | Ask of string

let reason_of_class ~argv = function
  | In_project -> Par_code_i18n.t "approval.project_code"
  | External_path paths ->
    let argv0 = match argv with x :: _ -> x | [] -> "" in
    if List.mem argv0 delete_class_commands then
      Printf.sprintf "%s (%s)"
        (Par_code_i18n.t "approval.may_delete")
        (String.concat ", " paths)
    else
      Printf.sprintf "%s: %s"
        (Par_code_i18n.t "approval.outside")
        (String.concat ", " paths)
  | Sensitive paths ->
    Printf.sprintf "%s: %s"
      (Par_code_i18n.t "approval.sensitive")
      (String.concat ", " paths)
  | Unknown -> Par_code_i18n.t "approval.unparsed"

(* Match complete argv shapes only. Arbitrary targets, scripts and extra
   arguments can change the operation, including publishing or cleaning. *)
let routine_build = function
  | ["make"] | ["make"; ("build" | "test" | "check")]
  | ["dune"; ("build" | "runtest" | "test")]
  | ["cargo"; ("build" | "check" | "test")]
  | ["go"; ("build" | "test"); "./..."]
  | ["go"; ("build" | "test")] | ["pytest"]
  | [("npm" | "pnpm" | "yarn"); "test"]
  | [("npm" | "pnpm" | "yarn"); "run"; "build"] -> true
  | _ -> false

(* Require both the requested name and the admitted path to be ordinary
   project files. Do not infer safety from the presence of .git alone. *)
let ordinary_target workspace path =
  let root = Workspace.root workspace in
  let safe_name name =
    let lower = String.lowercase_ascii name in
    not (is_sensitive_path lower) &&
    not (String.starts_with ~prefix:".env." (Filename.basename lower)) &&
    not (List.exists (function ".git" | ".par" | ".." -> true | _ -> false)
           (String.split_on_char '/' lower))
  in
  let ordinary path =
    try
      let st = Unix.lstat path in
      st.st_kind = Unix.S_REG && st.st_nlink = 1
    with Unix.Unix_error (Unix.ENOENT, _, _) -> true
       | Unix.Unix_error _ -> false
  in
  path <> "" && safe_name path &&
  match Par_code_workspace.admit_file workspace path with
  | Error _ -> false
  | Ok target ->
    path_under ~root target && safe_name target && ordinary target

(** The whole bash approval policy as one pure decision.

    Order: [Always] → persisted exact patterns → commands that are never
    silently run (env/printenv, interpreters with a shell string, find
    actions that run programs, git options that read/write outside or
    push) → unresolved shell expansions → mode. In [Ask] only the
    inspection commands are auto-approved when all their paths are inside
    the project; anything else still asks, preserving the old ask-mode
    contract. [Auto_project] adds known build and test commands. Persisted patterns
    that still end in [*] are legacy wildcards from before v0.19.0 and are
    ignored; a new 'a' saves the exact command. *)
let screen_command ~(mode : [ `Ask | `Auto_project | `Always ])
    ~(patterns : string list) ~(has_git_root : bool) ~(force_ask : bool)
    ~(argv : string list) ~(full_cmd : string)
    ~(workspace : Par.Workspace.workspace option) : command_verdict =
  let argv0 = match argv with x :: _ -> x | [] -> "" in
  let exact_patterns =
    List.filter (fun p -> not (string_ends_with ~suffix:"*" p)) patterns
  in
  if force_ask then Ask "PAR_APPROVAL_STRICT=1 asks for every bash command"
  else if mode = `Always then Allow
  else if List.mem full_cmd exact_patterns then
    Allow
  else if List.mem argv0 always_ask_commands then
    Ask (Printf.sprintf "approval required for %s" argv0)
  else if List.mem argv0 shell_interpreters && has_shell_string argv then
    Ask (Par_code_i18n.t "approval.unparsed")
  else if find_runs_programs argv then
    Ask "find -exec/-delete/-fprint runs programs or writes files"
  else if git_runs_outside_or_pushes argv then
    Ask "git option reads/writes outside the project or pushes"
  else if List.exists string_has_shell_meta argv then
    Ask (Par_code_i18n.t "approval.unparsed")
  else
    let inspect = List.mem argv0 inspect_commands || is_git_read argv in
    let decide_by_path () =
      match workspace with
      | None -> Ask "no workspace to classify the command against"
      | Some ws ->
        (match classify ws ~argv with
         | In_project -> Allow
         | other -> Ask (reason_of_class ~argv other))
    in
    match mode with
    | `Ask ->
      if inspect then decide_by_path ()
      else Ask (Par_code_i18n.t "approval.project_code")
    | `Auto_project ->
      if not has_git_root then
        Ask (Par_code_i18n.t "approval.outside")
      else if inspect || routine_build argv then decide_by_path ()
      else Ask "only routine project builds and tests run automatically"
    | `Always -> Allow

let read_only_always_ask =
  [ "env"; "printenv"; "ps"; "top"; "kill"; "pkill"; "killall" ]

(** Conservative answer to "could this command change files?" for the
    non-interactive write guard. Unknown commands count as writable; known
    inspection commands and read-only git commands do not. *)
let command_may_write argv =
  let argv0 = match argv with x :: _ -> x | [] -> "" in
  if List.exists string_has_shell_meta argv then true
  else if List.mem argv0 delete_class_commands then true
  else if List.mem argv0 shell_interpreters then true
  else if find_runs_programs argv then true
  else if git_runs_outside_or_pushes argv then true
  else
    match argv with
    | "env" :: _ :: _ -> true
    | "git" :: sub :: _ -> not (List.mem sub git_read_subcommands)
    | [ "git" ] -> true
    | _ ->
      if List.mem argv0 inspect_commands then false
      else if List.mem argv0 read_only_always_ask then false
      else true
