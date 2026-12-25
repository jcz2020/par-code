(* Only process events carry execution evidence. A tool request or an
   assistant's conclusion alone cannot establish that a check ran. *)
open Par.Types
module Screen = Par_code_screen

type result = Exit of int | Timeout | Cancelled | Not_run | Pending
type check = { command : string; mutable result : result; output : string option }
let stamp file =
  try
    let s = Unix.lstat file in
    Some (s.st_ino, s.st_size, s.st_mtime, s.st_ctime)
  with Unix.Unix_error _ -> None

type t = {
  mutable reviewed : (string * (int * int * float * float) option) list;
  mutable active : bool;
  mutable before : string option;
  mutable checks : check list;
  mutable other : int;
  pending : (string, check) Hashtbl.t;
}

let create () = {reviewed=[]; active=false; before=None; checks=[]; other=0; pending=Hashtbl.create 8}
let start t before =
  t.active <- true;
  t.reviewed <- [];
  t.before <- before;
  t.checks <- [];
  t.other <- 0;
  Hashtbl.clear t.pending

let is_check = function
  | [] -> false
  | exe :: args ->
    match Filename.basename exe, args with
    | ("pytest" | "pytest3" | "jest" | "vitest" | "ctest" | "ruff" | "eslint"), _
    | ("python" | "python3"), "-m" :: ("pytest" | "unittest") :: _
    | ("dune" | "cargo" | "go" | "make" | "npm" | "pnpm" | "yarn" | "bun"),
        ("test" | "runtest" | "check" | "build" | "lint" | "vet") :: _
    | ("npm" | "pnpm" | "yarn" | "bun"), "run" :: ("test" | "check" | "build" | "lint") :: _
    | "git", "diff" :: "--check" :: _ -> true
    | _ -> false

let add t command result output =
  let c = {command; result; output} in
  t.checks <- c :: t.checks;
  c

let observe t event =
  if t.active then match event with
  | Bash_invoked {task_id; argv; _} when is_check argv ->
    let c = add t (String.concat " " argv) Pending None in
    Hashtbl.replace t.pending (Task_id.to_string task_id) c
  | Bash_completed {task_id; argv; exit_code; _} ->
    let id = Task_id.to_string task_id in
    let outcome = match exit_code with 124 -> Timeout | 130 -> Cancelled | n -> Exit n in
    (match Hashtbl.find_opt t.pending id with
     | Some c -> c.result <- outcome; Hashtbl.remove t.pending id
     | None when is_check argv -> ignore (add t (String.concat " " argv) outcome None)
     | None -> t.other <- t.other + 1)
  | _ -> ()

let goal t command outcome =
  let result, output = match outcome with
    | Par_code_goal_verify.Exited (code, s) -> Exit code, s
    | Timed_out s -> Timeout, s
    | Cancelled s -> Cancelled, s
    | Unavailable s -> Not_run, s in
  ignore (add t command result (Some output))

let label ~cancelled = function
  | Exit 0 -> "exit 0"
  | Exit n -> Printf.sprintf "failed (exit %d)" n
  | Timeout -> "timed out"
  | Cancelled -> "cancelled"
  | Pending when cancelled -> "cancelled"
  | Pending -> "no result"
  | Not_run -> "not run"

let lines t ~cancelled =
  match List.rev t.checks with
  | [] when cancelled -> ["Turn cancelled · no completed verification"]
  | [] when t.other > 0 -> ["No explicit verification detected"]
  | [] -> ["Checks not run"]
  | checks -> List.map (fun c ->
      Printf.sprintf "%s  %s" (label ~cancelled c.result) c.command) checks

let changed_later t sha file =
  t.before = Some sha && List.assoc_opt file t.reviewed <> Some (stamp file)

let finish t screen ~cancelled =
  t.active <- false;
  let files = match t.before with
    | None -> Result.Error "no snapshot"
    | Some sha -> Par_code_snapshot.changed_files_since ~root:(Sys.getcwd ()) ~sha () in
  let scope = match files with
    | Error _ -> "File scope unknown (snapshot unavailable)"
    | Ok [] -> "No workspace changes since snapshot"
    | Ok files ->
      t.reviewed <- List.map (fun file -> file, stamp file) files;
      Printf.sprintf "Workspace changes since snapshot (%d)\n%s" (List.length files)
        (String.concat "\n" (List.map (fun f -> "  " ^ f) files)) in
  Screen.append_truncated screen (Par_code_ui.text ("[turn] " ^ scope));
  Screen.append_text screen (String.concat "\n" (lines t ~cancelled));
  List.iteri (fun i c -> match c.output with
    | Some output when String.trim output <> "" ->
      let key = "goal-check-" ^ string_of_int i in
      let img = Par_code_ui.text "  Goal verification output (Ctrl-O)" in
      Screen.append_tool_line screen ~name:"verification" ~key img;
      Screen.replace_tool_line screen ~key ~detail:(Some output) img
    | _ -> ()) (List.rev t.checks);
  Screen.flush_tools screen
