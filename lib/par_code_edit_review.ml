type item = {
  label : string;
  paths : string list;
  lines : (string * Par_code_ui.style) list;
}

type decision = {
  input : Yojson.Safe.t;
  rejected : string list;
}

type t = {
  title : string;
  routine : bool;
  items : item list;
  decide : bool list -> decision option;
}

let rejected_queue : string list list ref = ref []
let decide_error : string option ref = ref None

let take_error () =
  let e = !decide_error in
  decide_error := None;
  e

let suspend_rejections () =
  let previous = !rejected_queue in
  rejected_queue := [];
  fun () -> rejected_queue := previous

let record_rejected labels =
  if labels <> [] then rejected_queue := !rejected_queue @ [ labels ]

let take_rejected_appendix () =
  match !rejected_queue with
  | [] -> None
  | batches ->
    rejected_queue := [];
    let lines =
      batches
      |> List.concat_map (List.map (fun label -> "  - " ^ label))
    in
    Some
      ("\n\n## Rejected edits\n\n"
       ^ "The user rejected or omitted the following proposed changes. "
       ^ "They were not applied. Do not assume they exist or retry them "
       ^ "without addressing the user's intent.\n\n"
       ^ String.concat "\n" lines)

let string_field json key =
  match Yojson.Safe.Util.member key json with
  | `String s -> Some s
  | _ -> None

let set_string_field json key value =
  match json with
  | `Assoc fields ->
    `Assoc ((key, `String value) :: List.remove_assoc key fields)
  | _ -> json

let first_line s =
  match String.index_opt s '\n' with
  | Some i -> String.sub s 0 i
  | None -> s

let styled_line line =
  (line, Par_code_edit_preview.diff_style line)

let filter_map2 f xs ys =
  let rec go acc xs ys =
    match xs, ys with
    | [], _ | _, [] -> List.rev acc
    | x :: xt, y :: yt ->
      (match f x y with
       | Some value -> go (value :: acc) xt yt
       | None -> go acc xt yt)
  in
  go [] xs ys

let hunk_string_of_par (h : Par.Apply_patch.hunk) =
  let header =
    Printf.sprintf "@@ -%d,%d +%d,%d @@"
      h.old_start h.old_count h.new_start h.new_count
  in
  let body =
    List.map
      (function
        | Par.Apply_patch.Context s -> " " ^ s
        | Added s -> "+" ^ s
        | Removed s -> "-" ^ s)
      h.lines
  in
  header :: body

let hunk_preview (h : Par.Apply_patch.hunk) =
  List.map styled_line (hunk_string_of_par h)

let file_patch_string (fp : Par.Apply_patch.file_patch) =
  let old_path = if fp.old_path = "" then fp.new_path else fp.old_path in
  let new_path = if fp.new_path = "" then fp.old_path else fp.new_path in
  let header =
    Printf.sprintf "diff --git a/%s b/%s" old_path new_path
  in
  let from_line =
    if fp.is_new then "--- /dev/null" else "--- a/" ^ old_path
  in
  let to_line =
    if fp.is_deleted then "+++ /dev/null" else "+++ b/" ^ new_path
  in
  let hunks = List.concat_map hunk_string_of_par fp.hunks in
  String.concat "\n" ([ header; from_line; to_line ] @ hunks) ^ "\n"

let ast_string patches =
  patches |> List.map file_patch_string |> String.concat ""

let apply_selected_patch ~old_text patch =
  match Par.Apply_patch.parse_diff patch with
  | Error e -> Error (Printf.sprintf "patch parse failed at line %d: %s" e.line_num e.message)
  | Ok ast ->
    (match
       Par.Apply_patch.apply ~read_file:(fun _ -> Some old_text)
         ~file_exists:(fun _ -> true) ast
     with
     | Error e -> Error (Par.Apply_patch.string_of_apply_error e)
     | Ok result ->
       (match result.Par.Apply_patch.staged with
        | [ (_, content) ] -> Ok content
        | [] -> Ok old_text
        | _ -> Error "partial write produced multiple files"))

let has_trailing_newline s =
  String.length s > 0 && s.[String.length s - 1] = '\n'

let replace_trailing_newline ~like s =
  let without =
    if has_trailing_newline s then
      String.sub s 0 (String.length s - 1)
    else s
  in
  if has_trailing_newline like then without ^ "\n" else without

let unified_hunks_full ~(context : int) ~(old_text : string)
    ~(new_text : string) : string list =
  if old_text = new_text then []
  else
    let arr = Array.of_list (Par_code_diff.ops old_text new_text) in
    let n = Array.length arr in
    let old_at = Array.make (n + 1) 0 and new_at = Array.make (n + 1) 0 in
    Array.iteri
      (fun i op ->
         old_at.(i + 1) <-
           old_at.(i)
           + (match op with Par_code_diff.Keep _ | Del _ -> 1 | Add _ -> 0);
         new_at.(i + 1) <-
           new_at.(i)
           + (match op with Par_code_diff.Keep _ | Add _ -> 1 | Del _ -> 0))
      arr;
    let changes = ref [] in
    Array.iteri
      (fun i op ->
         match op with
         | Par_code_diff.Keep _ -> ()
         | Del _ | Add _ -> changes := i :: !changes)
      arr;
    let changes = List.rev !changes in
    if changes = [] then []
    else
      let groups = ref [] in
      List.iter
        (fun idx ->
           match !groups with
           | (s, e) :: rest when idx - e <= 2 * context ->
             groups := (s, idx) :: rest
           | _ -> groups := (idx, idx) :: !groups)
        changes;
      List.rev !groups
      |> List.map (fun (s, e) ->
             let start = max 0 (s - context) in
             let stop = min (n - 1) (e + context) in
             let old_count = ref 0 and new_count = ref 0 in
             for k = start to stop do
               match arr.(k) with
               | Keep _ -> incr old_count; incr new_count
               | Del _ -> incr old_count
               | Add _ -> incr new_count
             done;
             let rows =
               let out = ref [] in
               for k = start to stop do
                 out :=
                   (match arr.(k) with
                    | Keep l -> " " ^ l
                    | Del l -> "-" ^ l
                    | Add l -> "+" ^ l)
                   :: !out
               done;
               List.rev !out
             in
             String.concat "\n"
               (Printf.sprintf "@@ -%d,%d +%d,%d @@"
                  (old_at.(start) + 1) !old_count
                  (new_at.(start) + 1) !new_count
                :: rows))

let selections items selected =
  let selected =
    if List.length selected = List.length items then selected
    else List.init (List.length items) (fun i -> List.nth_opt selected i = Some true)
  in
  let rejected =
    filter_map2
      (fun (item : item) chosen -> if chosen then None else Some item.label)
      items selected
  in
  (selected, rejected)

let read_preview ~workspace ~cwd path =
  let full =
    if Filename.is_relative path then Filename.concat cwd path else path
  in
  let admitted =
    match workspace with
    | None -> Ok full
    | Some ws -> Par_code_workspace.admit_file ws full
  in
  match admitted with
  | Error _ -> None
  | Ok full -> Par_code_edit_preview.read_file full

let build_edit ~cwd ?workspace ~input edits_json =
  let parsed =
    List.filter_map
      (fun entry ->
         match string_field entry "old", string_field entry "new" with
         | Some old_, Some new_ -> Some (entry, old_, new_)
         | _ -> None)
      edits_json
  in
  if parsed = [] then None
  else
    let path_label =
      match string_field input "path" with
      | Some p when String.trim p <> "" -> p
      | _ -> "(unknown path)"
    in
    let paths = Option.to_list (string_field input "path") in
    let labels =
      List.mapi
        (fun i (_, old_, _) ->
           Printf.sprintf "edit %d · %s: %s" (i + 1) path_label (first_line old_))
        parsed
    in
    let rec previews current acc labels parsed =
      match labels, parsed with
      | [], _ -> List.rev acc
      | label :: label_rest, (_, old_, new_) :: parsed_rest ->
        (match Par_code_edit_preview.apply_edits current [ (old_, new_) ] with
         | Ok next ->
           let lines =
             Par_code_edit_preview.unified_body ~old_text:current ~new_text:next
           in
           previews next ({ label; paths; lines } :: acc) label_rest parsed_rest
         | Error missing ->
           let lines =
             [ (Printf.sprintf
                  "This edit does not match the current text: %s"
                  (first_line missing),
                Par_code_edit_preview.diff_style ("-" ^ first_line missing)) ]
           in
           previews current ({ label; paths; lines } :: acc) label_rest parsed_rest)
      | _ -> List.rev acc
    in
    let old_text =
      match string_field input "path" with
      | None -> ""
      | Some path ->
        Option.value (read_preview ~workspace ~cwd path) ~default:""
    in
    let items = previews old_text [] labels parsed in
    let decide bits =
      decide_error := None;
      let bits, rejected = selections items bits in
      if not (List.exists Fun.id bits) then None
      else if List.for_all Fun.id bits then
        Some { input; rejected = [] }
      else
        let chosen =
          filter_map2
            (fun entry keep -> if keep then Some entry else None)
            parsed bits
        in
        let chosen_pairs =
          List.map (fun (_, old_, new_) -> (old_, new_)) chosen
        in
        (match Par_code_edit_preview.apply_edits old_text chosen_pairs with
         | Error missing ->
           decide_error :=
             Some
               (Printf.sprintf
                  "selected edits do not apply after omitting earlier edits (%s: missing %s); include the earlier edit or reject this one"
                  path_label (first_line missing));
           None
         | Ok _ ->
           let chosen_entries =
             List.map (fun (json, _, _) -> json) chosen
           in
           let modified =
             match input with
             | `Assoc fields ->
               `Assoc (("edits", `List chosen_entries) :: List.remove_assoc "edits" fields)
             | _ -> input
           in
           Some { input = modified; rejected })
    in
    Some { title = "Review edits"; routine = true; items; decide }

let patch_paths (fp : Par.Apply_patch.file_patch) =
  [fp.old_path; fp.new_path]
  |> List.filter (fun p -> p <> "" && p <> "/dev/null")
  |> List.sort_uniq String.compare

(* A malformed AST cannot identify all targets reliably. In particular,
   adjacent file headers can be consumed as body rows in a single hunk.
   Check the SDK result only, never interpret or repair the patch here. *)
let consistent_patch (fp : Par.Apply_patch.file_patch) =
  patch_paths fp <> [] && List.for_all (fun (h : Par.Apply_patch.hunk) ->
    let old_count, new_count = List.fold_left (fun (old, next) -> function
      | Par.Apply_patch.Context _ -> old + 1, next + 1
      | Removed _ -> old + 1, next
      | Added _ -> old, next + 1) (0, 0) h.lines in
    h.old_count = old_count && h.new_count = new_count) fp.hunks

let build_patch_ast ~input patches =
  let item_specs = ref [] in
  List.iter
    (fun (fp : Par.Apply_patch.file_patch) ->
       let path =
         if fp.new_path <> "" && fp.new_path <> "/dev/null" then fp.new_path else fp.old_path
       in
       if fp.is_new || fp.is_deleted || fp.hunks = [] then
         item_specs :=
           (`File (path, fp.is_new, fp.is_deleted, patch_paths fp)) :: !item_specs
       else
         List.iteri
           (fun i _h ->
              item_specs := (`Hunk (path, fp, i)) :: !item_specs)
           fp.hunks)
    patches;
  let specs = List.rev !item_specs in
  let items =
    List.map
      (fun spec ->
         match spec with
         | `File (path, true, _, paths) ->
           { paths; label = "create " ^ path;
             lines =
               [ ("create " ^ path,
                  Par_code_edit_preview.diff_style ("+++ " ^ path)) ] }
         | `File (path, _, true, paths) ->
           { paths; label = "delete " ^ path;
             lines =
               [ ("delete " ^ path,
                  Par_code_edit_preview.diff_style ("--- " ^ path)) ] }
         | `File (path, _, _, paths) ->
           { paths; label = "patch " ^ path;
             lines =
               [ ("patch " ^ path,
                  Par_code_edit_preview.diff_style ("diff " ^ path)) ] }
         | `Hunk (path, (fp : Par.Apply_patch.file_patch), i) ->
           let h = List.nth fp.hunks i in
           { paths = patch_paths fp; label = Printf.sprintf "%s · hunk %d" path (i + 1);
             lines =
               (Printf.sprintf "%s · hunk %d" path (i + 1),
                Par_code_edit_preview.diff_style
                  (Printf.sprintf "@@ -%d +%d @@" h.old_start h.new_start))
               :: hunk_preview h })
      specs
  in
  let decide bits =
    let bits, rejected = selections items bits in
    if not (List.exists Fun.id bits) then None
    else if List.for_all Fun.id bits then Some { input; rejected = [] }
    else
      let bit_at = ref 0 in
      let choose_one () =
        let index = !bit_at in
        incr bit_at;
        Option.value (List.nth_opt bits index) ~default:false
      in
      let chosen_patches =
        List.filter_map
          (fun (fp : Par.Apply_patch.file_patch) ->
             if fp.is_new || fp.is_deleted || fp.hunks = [] then
               if choose_one () then Some fp else None
             else
               let hunks =
                 List.filter
                   (fun _ -> choose_one ())
                   fp.hunks
               in
               if hunks = [] then None
               else Some { fp with hunks })
          patches
      in
      if chosen_patches = [] then None
      else
        let patch = ast_string chosen_patches in
        Some { input = set_string_field input "patch" patch; rejected }
  in
  let routine = List.for_all (fun (fp : Par.Apply_patch.file_patch) ->
    not fp.is_deleted && fp.hunks <> [] && List.length (patch_paths fp) = 1)
      patches in
  Some { title = "Review patch"; routine; items; decide }

let build_write ~cwd ?workspace ~input path content =
  let full =
    if Filename.is_relative path then Filename.concat cwd path else path
  in
  let admitted =
    match workspace with
    | None -> Ok full
    | Some ws -> Par_code_workspace.admit_file ws full
  in
  match admitted with
  | Error e ->
    let item =
      { paths = [path]; label = "write " ^ path;
        lines =
          [ (Printf.sprintf "Cannot preview this path safely: %s" e,
             Par_code_edit_preview.diff_style "") ] }
    in
    Some
      { title = "Review write"; routine = false;
        items = [ item ];
        decide =
          (function
            | [ true ] -> Some { input; rejected = [] }
            | _ -> None) }
  | Ok full ->
  if not (Sys.file_exists full) then
    let lines =
      Par_code_edit_preview.unified_body ~old_text:"" ~new_text:content
    in
    let item = { paths = [path]; label = "create " ^ path; lines } in
    Some
      { title = "Review write"; routine = true;
        items = [ item ];
        decide =
          (function
            | [ true ] -> Some { input; rejected = [] }
            | _ -> None) }
  else
    match Par_code_edit_preview.read_file full with
    | None -> None
    | Some old_text ->
      let hunks = unified_hunks_full ~context:3 ~old_text ~new_text:content in
      if hunks = [] then
        if old_text = content then
          let item =
            { paths = [path]; label = "no change to " ^ path;
              lines = [ ("No content changes", Par_code_edit_preview.diff_style " ") ] }
          in
          Some
            { title = "Review write"; routine = false;
              items = [ item ];
              decide =
                (function
                  | [ true ] -> Some { input; rejected = [] }
                  | _ -> None) }
        else
          let item =
            { paths = [path]; label = "trailing newline change in " ^ path;
              lines =
                [ ("Only the trailing newline changes:",
                   Par_code_edit_preview.diff_style "@@");
                  (Printf.sprintf "- old trailing newline: %s"
                     (if has_trailing_newline old_text then "yes" else "no"),
                   Par_code_edit_preview.diff_style "-");
                  (Printf.sprintf "+ new trailing newline: %s"
                     (if has_trailing_newline content then "yes" else "no"),
                   Par_code_edit_preview.diff_style "+") ] }
          in
          Some
            { title = "Review write"; routine = false;
              items = [ item ];
              decide =
                (function
                  | [ true ] -> Some { input; rejected = [] }
                  | _ -> None) }
      else
        let items =
          List.mapi
            (fun i hunk ->
               { paths = [path]; label = Printf.sprintf "%s · hunk %d" path (i + 1);
                 lines = List.map styled_line (String.split_on_char '\n' hunk) })
            hunks
        in
        let decide bits =
          decide_error := None;
          let bits, rejected = selections items bits in
          if not (List.exists Fun.id bits) then None
          else if List.for_all Fun.id bits then Some { input; rejected = [] }
          else
            let selected_hunks =
              filter_map2
                (fun hunk keep -> if keep then Some hunk else None)
                hunks bits
            in
            let patch =
              String.concat "\n"
                ([ "--- a/" ^ path; "+++ b/" ^ path ] @ selected_hunks)
              ^ "\n"
            in
            (match apply_selected_patch ~old_text patch with
             | Error e ->
               decide_error :=
                 Some (Printf.sprintf "selected hunks could not be applied to %s: %s" path e);
               None
             | Ok selected_content ->
               let last_selected =
                 match List.rev bits with
                 | last :: _ -> last
                 | [] -> false
               in
               let like = if last_selected then content else old_text in
               let content =
                 replace_trailing_newline ~like selected_content
               in
               Some
                 { input = set_string_field input "content" content;
                   rejected })
        in
        Some { title = "Review write"; routine = false; items; decide }

let prepare ~(cwd : string) ?workspace ~(tool : string)
    ~(input : Yojson.Safe.t) () : t option =
  decide_error := None;
  match String.lowercase_ascii tool with
  | "edit" | "str_replace" ->
    (match Yojson.Safe.Util.member "edits" input with
     | `List entries -> build_edit ~cwd ?workspace ~input entries
     | _ -> None)
  | "write" | "write_file" ->
    (match string_field input "path" with
     | None -> None
     | Some path ->
       let content = Option.value (string_field input "content") ~default:"" in
       build_write ~cwd ?workspace ~input path content)
  | "apply_patch" ->
    (match string_field input "patch" with
     | None -> None
     | Some patch ->
       (match Par.Apply_patch.parse_diff patch with
        | Ok patches when patches <> [] && List.for_all consistent_patch patches ->
          build_patch_ast ~input patches
        | Ok _ | Error _ ->
          let proposal =
            Par_code_edit_preview.for_tool ~cwd ~tool ~input
          in
          (match proposal with
           | None -> None
           | Some p ->
             let item = { paths = []; label = "Unverified patch"; lines = p.body } in
             Some { title = p.title; routine = false; items = [item]; decide = (fun _ -> None) })))
  | _ -> None
