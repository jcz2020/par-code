(* par_code_instructions.ml — user/project instruction files (AGENTS.md, CLAUDE.md).
 *
 * Loaded into the per-turn system-prompt appendix so repository conventions
 * survive across sessions without relying on model memory alone. User-level
 * files are read first; project-level files come last so they win on conflict.
 * File reads are bounded, skip non-regular files (symlinks) and binary files. *)

type source = User | Project

type entry = {
  source : source;
  path : string;
  content : string;
  truncated : bool;
}

let max_file_bytes = 32 * 1024
let max_total_bytes = 64 * 1024

let file_names = [ "AGENTS.md"; "CLAUDE.md" ]

let source_label = function User -> "User" | Project -> "Project"

let is_regular_file path =
  try (Unix.lstat path).Unix.st_kind = Unix.S_REG with Unix.Unix_error _ -> false

(* Cut at a UTF-8 codepoint boundary so truncated instructions stay valid text.
   Checks the codepoint that ends at [limit] even when [limit = length s],
   because a caller may already have read an incomplete trailing sequence. *)
let truncate_utf8 (s : string) (limit : int) : string =
  let n = String.length s in
  let limit = max 0 (min limit n) in
  let i = ref limit in
  while !i > 0 && Char.code s.[!i - 1] land 0xC0 = 0x80 do
    decr i
  done;
  let lead_pos = !i - 1 in
  if lead_pos < 0 then ""
  else begin
    let lead = Char.code s.[lead_pos] in
    let needed =
      if lead < 0x80 then 1
      else if lead land 0xE0 = 0xC0 then 2
      else if lead land 0xF0 = 0xE0 then 3
      else if lead land 0xF8 = 0xF0 then 4
      else 1
    in
    let boundary = if lead_pos + needed <= limit then limit else lead_pos in
    String.sub s 0 boundary
  end

let read_regular_file ~limit path =
  if not (is_regular_file path) then None
  else
    try
      let ic = open_in_bin path in
      Fun.protect
        ~finally:(fun () -> close_in_noerr ic)
        (fun () ->
           let total = in_channel_length ic in
           let to_read = min total limit in
           let data = really_input_string ic to_read in
           if String.contains data '\000' then None
           else Some (truncate_utf8 data limit, total > limit))
    with Sys_error _ -> None

let load ~project_root ~config_dir : entry list =
  let seen = Hashtbl.create 4 in
  let entries = ref [] in
  let used = ref 0 in
  let add source path =
    if !used < max_total_bytes && not (Hashtbl.mem seen path) then begin
      Hashtbl.add seen path ();
      let remaining = min max_file_bytes (max_total_bytes - !used) in
      match read_regular_file ~limit:remaining path with
      | None -> ()
      | Some (content, truncated) ->
        used := !used + String.length content;
        entries := { source; path; content; truncated } :: !entries
    end
  in
  List.iter (fun name -> add User (Filename.concat config_dir name)) file_names;
  List.iter (fun name -> add Project (Filename.concat project_root name)) file_names;
  List.rev !entries

let render_entries (entries : entry list) : string =
  match entries with
  | [] -> ""
  | _ ->
    let buf = Buffer.create 2048 in
    Buffer.add_string buf
      "## Project & User Instructions\n\n\
       Files below are ordered user-level first, then project-level. Project-level \
       instructions take precedence when they conflict.\n\n";
    List.iter
      (fun (entry : entry) ->
         Buffer.add_string buf
           (Printf.sprintf "### %s instructions: %s%s\n\n"
              (source_label entry.source) entry.path
              (if entry.truncated then " (truncated)" else ""));
         Buffer.add_string buf entry.content;
         if entry.content <> "" && not (String.ends_with ~suffix:"\n" entry.content)
         then Buffer.add_char buf '\n';
         Buffer.add_char buf '\n')
      entries;
    Buffer.contents buf

let render ~project_root ~config_dir () : string option =
  match load ~project_root ~config_dir with
  | [] -> None
  | entries -> Some (render_entries entries)

let loaded_paths ~project_root ~config_dir () : string list =
  load ~project_root ~config_dir |> List.map (fun (e : entry) -> e.path)
