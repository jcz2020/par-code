(* par_code_memory_ui.ml — pure parsing/formatting for /memory. *)

type action =
  | List of int option
  | Search of string
  | Show of string
  | Forget of string
  | Export of string option
  | Consent_status
  | Consent_on
  | Consent_off
  | Embedding_consent_status
  | Embedding_consent_on
  | Embedding_consent_off
  | Help
  | Invalid of string

let usage =
  String.concat "\n"
    [ "Memory commands:";
      "  /memory [list [N]]      List project memories (default 30)";
      "  /memory search <query>  Search project memories";
      "  /memory show <id>       Show a memory (id prefix is accepted)";
      "  /memory forget <id>     Delete a memory after confirmation";
      "  /memory export [path]   Export markdown (default MEMORY.md)";
      "  /memory consent         Show project-memory status for this endpoint";
      "  /memory consent on      Enable project memory for this endpoint";
      "  /memory consent off     Disable project memory for this endpoint";
      "  /memory consent embedding [on|off]";
      "                          Allow or block memory text at the embedding endpoint";
      "  /memory help            Show this help" ]

let split_first s =
  let s = String.trim s in
  match String.index_opt s ' ' with
  | None -> (String.lowercase_ascii s, "")
  | Some i ->
    (String.lowercase_ascii (String.sub s 0 i),
     String.trim (String.sub s (i + 1) (String.length s - i - 1)))

let parse args =
  let s = String.trim args in
  if s = "" then List None
  else
    let head, rest = split_first s in
    match head with
    | "help" | "?" -> Help
    | "list" ->
      if rest = "" then List None
      else
        (match int_of_string_opt rest with
         | Some n when n > 0 -> List (Some n)
         | _ -> Invalid "limit must be a positive integer")
    | "search" ->
      if rest = "" then Invalid "usage: /memory search <query>"
      else Search rest
    | "show" ->
      if rest = "" then Invalid "usage: /memory show <id>"
      else Show rest
    | "forget" | "delete" | "rm" ->
      if rest = "" then Invalid "usage: /memory forget <id>"
      else Forget rest
    | "export" ->
      Export (if rest = "" then None else Some rest)
    | "consent" ->
      let consent_head, consent_rest = split_first rest in
      if consent_head = "embedding" then
        (match String.lowercase_ascii consent_rest with
         | "" -> Embedding_consent_status
         | "on" | "enable" -> Embedding_consent_on
         | "off" | "disable" -> Embedding_consent_off
         | _ ->
           Invalid "usage: /memory consent embedding [on|off]")
      else
        (match String.lowercase_ascii rest with
         | "" -> Consent_status
         | "on" | "enable" -> Consent_on
         | "off" | "disable" -> Consent_off
         | _ -> Invalid "usage: /memory consent [on|off]")
    | other -> Invalid (Printf.sprintf "unknown subcommand '%s'" other)

let format_kind = function
  | Par_code_memory.Preference -> "preference"
  | Convention -> "convention"
  | Insight -> "insight"
  | Gotcha -> "gotcha"
  | Task_map -> "task_map"

let shorten ~max_bytes s =
  let flat =
    String.map
      (fun c -> if c = '\n' || c = '\r' || c = '\t' then ' ' else c)
      s
  in
  let cut = Par_code_session.truncate_utf8 flat max_bytes in
  if String.length cut < String.length flat then cut ^ "..." else flat

let short_id id = String.sub id 0 (min 8 (String.length id))

let format_table ?title (memories : Par_code_memory.memory list) =
  if memories = [] then
    match title with
    | None -> Par_code_i18n.t "memory.none_project"
    | Some t -> t ^ ": none"
  else
    let header =
      match title with
      | None ->
        Printf.sprintf "%s (%d):"
          (Par_code_i18n.t "memory.project_memories")
          (List.length memories)
      | Some t -> Printf.sprintf "%s (%d):" t (List.length memories)
    in
    let rows =
      List.map
        (fun (m : Par_code_memory.memory) ->
           Printf.sprintf "  #%-8s  %-10s  %s"
             (short_id m.id)
             (format_kind m.kind)
             (shorten ~max_bytes:64 m.summary))
        memories
    in
    String.concat "\n" (header :: rows)

let format_detail (m : Par_code_memory.memory) =
  let source =
    match m.source with
    | `Manual -> Par_code_i18n.t "memory.source.manual"
    | `Agent -> Par_code_i18n.t "memory.source.agent"
    | `Import -> Par_code_i18n.t "memory.source.import"
  in
  let field label value = Printf.sprintf "%-12s%s" (label ^ ":") value in
  let lines =
    [ Printf.sprintf "%s #%s"
        (if Par_code_i18n.current () = Par_code_i18n.Zh_cn
         then "记忆" else "Memory") m.id;
      field (Par_code_i18n.t "memory.kind") (format_kind m.kind);
      field (Par_code_i18n.t "memory.summary") m.summary;
      field (Par_code_i18n.t "memory.content") m.content ]
    @ (match m.citations with
       | [] -> []
       | cits ->
         [ field (Par_code_i18n.t "memory.citations")
             (String.concat ", " cits) ])
    @ [ field (Par_code_i18n.t "memory.source") source;
        field (Par_code_i18n.t "memory.used")
          (Printf.sprintf "%d %s" m.usage_count
             (if Par_code_i18n.current () = Par_code_i18n.Zh_cn then
                Par_code_i18n.t "memory.time"
              else if m.usage_count = 1 then "time" else "times")) ]
  in
  String.concat "\n" lines
