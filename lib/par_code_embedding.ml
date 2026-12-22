(* par_code_embedding.ml — zero-config local embedding discovery.
 *
 * Discovery is cheap, bounded and loopback-only by default; a source is
 * accepted only after a tiny /embeddings request returns a real vector, so
 * its length supplies the dimension without a hardcoded model table. *)

type candidate_kind = Ollama | Lm_studio | Openai_compatible

type candidate = {
  base_url : string;
  label : string;
  kind : candidate_kind;
  (* Credentials are populated only for a configured explicit embedding base;
     auto-discovered loopback candidates must never receive them. *)
  api_key : string option;
  headers : (string * string) list;
}

type discovered = {
  base_url : string;
  model : string;
  dimension : int;
  label : string;
}

type discovery_result =
  | Found of discovered
  | Disabled
  | Not_found

type origin = Configured | Auto_local of string

type index_state =
  | Indexed
  | Unavailable
  | Sync_failed of string
  | Pending of int

type status =
  | Off of string
  | Ready of {
      origin : origin;
      base_url : string;
      model : string;
      dimension : int option;
      index : index_state;
    }

let string_contains s sub =
  let len_s = String.length s and len_sub = String.length sub in
  let rec search i =
    if i + len_sub > len_s then false
    else if String.sub s i len_sub = sub then true
    else search (i + 1)
  in
  len_sub = 0 || search 0

let starts_with ~prefix s = String.starts_with ~prefix s

let trim_trailing_slashes s =
  let n = String.length s in
  let rec find i =
    if i > 0 && s.[i - 1] = '/' then find (i - 1) else i
  in
  let k = find n in
  if k = n then s else String.sub s 0 k

let with_scheme url =
  let u = String.trim url in
  if u = "" then ""
  else if starts_with ~prefix:"http://" u || starts_with ~prefix:"https://" u
  then u
  else if starts_with ~prefix:"//" u then "http:" ^ u
  else "http://" ^ u

let scheme_length url =
  if starts_with ~prefix:"https://" url then 8
  else if starts_with ~prefix:"http://" url then 7
  else 0

let hostport_and_path url =
  let u = with_scheme url in
  let start = scheme_length u in
  let rest = String.sub u start (String.length u - start) in
  match String.index_opt rest '/' with
  | None -> (rest, "")
  | Some i ->
    (String.sub rest 0 i, String.sub rest i (String.length rest - i))

let is_loopback_url url =
  Par_code_config.is_loopback_base (with_scheme url)

let normalize_openai_base url =
  let u = trim_trailing_slashes (with_scheme url) in
  if u = "" then ""
  else
    let start = scheme_length u in
    match String.index_from_opt u start '/' with
    | Some _ -> u
    | None -> u ^ "/v1"

let has_explicit_port hp =
  let hp = String.trim hp in
  if hp = "" then false
  else if hp.[0] = '[' then
    match String.index_opt hp ']' with
    | Some i -> i + 1 < String.length hp && hp.[i + 1] = ':'
    | None -> false
  else
    let colons =
      let count = ref 0 in
      String.iter (fun c -> if c = ':' then incr count) hp;
      !count
    in
    colons = 1

let ollama_host_base host =
  let h = String.trim host in
  if h = "" then None
  else
    let h = trim_trailing_slashes (if starts_with ~prefix:"http://" h
                                  || starts_with ~prefix:"https://" h
                                  then h else "http://" ^ h) in
    let start = scheme_length h in
    let scheme = String.sub h 0 start in
    let rest = String.sub h start (String.length h - start) in
    let hp, path =
      match String.index_opt rest '/' with
      | None -> (rest, "")
      | Some i ->
        (String.sub rest 0 i, String.sub rest i (String.length rest - i))
    in
    if hp = "" then None
    else
      let hp = if has_explicit_port hp then hp else hp ^ ":11434" in
      Some (normalize_openai_base (scheme ^ hp ^ path))

let auto_detect_enabled ?(getenv = Sys.getenv_opt) () =
  match getenv "PAR_EMBEDDING_AUTO_DETECT" with
  | None -> true
  | Some v ->
    not
      (List.mem (String.lowercase_ascii (String.trim v))
         [ "0"; "false"; "off"; "no" ])

let port_of_base url =
  let hp, _ = hostport_and_path url in
  let hp = String.trim hp in
  let port_part =
    if hp = "" then None
    else if hp.[0] = '[' then
      match String.index_opt hp ']' with
      | Some i when i + 1 < String.length hp && hp.[i + 1] = ':' ->
        Some (String.sub hp (i + 2) (String.length hp - i - 2))
      | _ -> None
    else
      match String.rindex_opt hp ':' with
      | Some i -> Some (String.sub hp (i + 1) (String.length hp - i - 1))
      | None -> None
  in
  match port_part with
  | Some p -> int_of_string_opt (String.trim p)
  | None ->
    if starts_with ~prefix:"https://" (with_scheme url) then Some 443
    else if String.trim url <> "" then Some 80 else None

let kind_of_url url =
  match port_of_base url with
  | Some 11434 -> Ollama
  | Some 1234 -> Lm_studio
  | _ -> Openai_compatible

let consent_endpoint ?(getenv = Sys.getenv_opt)
    (cfg : Par_code_config.config) : string option =
  match cfg.Par_code_config.embedding_base_url with
  | Some base when String.trim base <> "" -> Some (String.trim base)
  | _ ->
    let from_ollama =
      match getenv "OLLAMA_HOST" with
      | Some host when String.trim host <> "" -> ollama_host_base host
      | _ -> None
    in
    (match from_ollama with
     | Some base -> Some base
     | None -> Par_code_config.embedding_endpoint cfg)

let filter_candidates ~(allow_candidate : string -> bool) cands : candidate list =
  List.filter (fun (c : candidate) -> allow_candidate c.base_url) cands

let candidates ?embedding_base_url ?embedding_api_key ?embedding_headers
    ?active_profile ?ollama_host () =
  let seen = Hashtbl.create 8 in
  let acc = ref [] in
  let add ?kind ?api_key ?(headers = []) ~label url =
    let normalized = normalize_openai_base url in
    if normalized <> "" && not (Hashtbl.mem seen normalized) then begin
      Hashtbl.add seen normalized ();
      acc :=
        { base_url = normalized; label;
          kind = Option.value kind ~default:(kind_of_url normalized);
          api_key; headers }
        :: !acc
    end
  in
  (match embedding_base_url with
   | Some u when String.trim u <> "" ->
     let api_key =
       match embedding_api_key with
       | Some k when String.trim k <> "" -> Some (String.trim k)
       | _ -> None
     in
     let headers = Option.value embedding_headers ~default:[] in
     add ?api_key ~headers ~label:"embedding_base_url" u
   | _ -> ());
  (match active_profile with
   | Some p ->
     let p : Par_code_providers.profile = p in
     (match p.api_base with
      | Some u
        when is_loopback_url u && p.api <> Par_code_providers.Anthropic ->
        add ~label:("active provider " ^ p.name) u
      | _ -> ())
   | None -> ());
  (match ollama_host with
   | Some h ->
     (match ollama_host_base h with
      | Some u -> add ~kind:Ollama ~label:"OLLAMA_HOST" u
      | None -> ())
   | None -> ());
  List.iter
    (fun (label, kind, url) -> add ~kind ~label url)
    [ ("Ollama", Ollama, "http://127.0.0.1:11434/v1");
      ("LM Studio", Lm_studio, "http://127.0.0.1:1234/v1");
      ("llama.cpp", Openai_compatible, "http://127.0.0.1:8080/v1");
      ("vLLM", Openai_compatible, "http://127.0.0.1:8000/v1") ];
  List.rev !acc

(* ── JSON parsing / model ranking ─────────────────────────────────────── *)

let string_field name json =
  try
    match Yojson.Safe.Util.member name json with
    | `String s -> Some s
    | _ -> None
  with _ -> None

let list_field name json =
  try Some (Yojson.Safe.Util.member name json |> Yojson.Safe.Util.to_list)
  with _ -> None

let models_from_openai_json json =
  match list_field "data" json with
  | None -> []
  | Some items ->
    List.filter_map
      (fun item ->
         match string_field "id" item with
         | Some id when String.trim id <> "" -> Some (String.trim id)
         | _ -> None)
      items

let embedding_models_from_lmstudio_json json =
  match list_field "data" json with
  | None -> []
  | Some items ->
    List.filter_map
      (fun item ->
         match string_field "id" item, string_field "type" item with
         | Some id, Some t
           when String.trim id <> ""
                && List.mem (String.lowercase_ascii (String.trim t))
                     [ "embeddings"; "embedding" ] ->
           Some (String.trim id)
         | _ -> None)
      items

let models_from_ollama_tags_json json =
  match list_field "models" json with
  | None -> []
  | Some items ->
    List.filter_map
      (fun item ->
         let name =
           match string_field "name" item with
           | Some n when String.trim n <> "" -> Some n
           | _ -> string_field "model" item
         in
         match name with
         | Some n when String.trim n <> "" -> Some (String.trim n)
         | _ -> None)
      items

let embedding_name_patterns =
  [ "embed"; "embedding"; "bge"; "e5"; "gte"; "nomic"; "mxbai";
    "minilm"; "snowflake"; "jina"; "arctic" ]

let is_embedding_model_name name =
  let n = String.lowercase_ascii name in
  List.exists (fun pat -> string_contains n pat) embedding_name_patterns

let dedupe xs =
  let seen = Hashtbl.create 8 in
  List.filter
    (fun x ->
       if Hashtbl.mem seen x then false
       else (Hashtbl.add seen x (); true))
    xs

let models_to_probe ?(explicit_embedding_models = []) ?(limit = 4) models =
  let clean = dedupe (List.filter (fun s -> String.trim s <> "") models) in
  let explicit = dedupe (List.filter (fun s -> String.trim s <> "")
                           explicit_embedding_models) in
  let matched = List.filter is_embedding_model_name clean in
  let preferred = dedupe (explicit @ matched) in
  let extra =
    if preferred = [] then
      (match clean with m :: _ -> [ m ] | [] -> [])
    else []
  in
  let ordered = dedupe (preferred @ extra) in
  if limit <= 0 then []
  else
    let rec take n = function
      | _ when n <= 0 -> []
      | [] -> []
      | x :: xs -> x :: take (n - 1) xs
    in
    take limit ordered

let parse_embedding_dimension json =
  let number = function `Float f -> Some f | `Int i -> Some (float_of_int i)
    | _ -> None in
  let item_length item =
    match
      try Some (Yojson.Safe.Util.member "embedding" item
                |> Yojson.Safe.Util.to_list)
      with _ -> None
    with
    | None -> None
    | Some values ->
      let ok =
        values <> []
        && List.for_all (fun v -> Option.is_some (number v)) values
      in
      if ok then Some (List.length values) else None
  in
  match list_field "data" json with
  | None -> None
  | Some items -> List.find_map item_length items

(* ── bounded HTTP probes ──────────────────────────────────────────────── *)

let user_agent = "par-code/" ^ Par_code_version.version

let http_request ~auth_headers ~net ~base_url ~path_suffix ~method_ ~body
    ~timeout =
  try
    let parsed = Par.Http_client.parse_url base_url in
    let path = parsed.path ^ path_suffix in
    let headers =
      Par.Http_headers.merge
        [ [ ("Accept", "application/json"); ("User-Agent", user_agent) ];
          auth_headers ]
    in
    let request =
      match method_ with
      | `GET ->
        Par.Http_client.build_http_get ~host:parsed.host ~path ~headers
      | `POST ->
        Par.Http_client.build_http_request ~host:parsed.host ~path
          ~headers:(("Content-Type", "application/json") :: headers) ~body
    in
    let resp =
      Par.Http_client.do_request_to_buffer net parsed request ~timeout
    in
    if resp.status >= 200 && resp.status < 300 then Some resp.body else None
  with _ -> None

let get_json ~auth_headers ~net ~base_url ~path_suffix ~timeout =
  match
    http_request ~auth_headers ~net ~base_url ~path_suffix ~method_:`GET
      ~body:"" ~timeout
  with
  | None -> None
  | Some body ->
    (try Some (Yojson.Safe.from_string body) with _ -> None)

let post_json ~auth_headers ~net ~base_url ~path_suffix ~body ~timeout =
  match
    http_request ~auth_headers ~net ~base_url ~path_suffix ~method_:`POST
      ~body ~timeout
  with
  | None -> None
  | Some resp_body ->
    (try Some (Yojson.Safe.from_string resp_body) with _ -> None)

let root_of_base base =
  let b = normalize_openai_base base in
  if String.ends_with ~suffix:"/v1" b then
    String.sub b 0 (String.length b - 3)
  else b

let candidate_auth_headers (c : candidate) =
  let key_headers =
    match c.api_key with
    | Some key when String.trim key <> "" ->
      [ ("Authorization", "Bearer " ^ String.trim key) ]
    | _ -> []
  in
  Par.Http_headers.merge [ key_headers; c.headers ]

let probe_candidate ~net ~timeout_get ~timeout_embed (c : candidate) =
  let auth_headers = candidate_auth_headers c in
  let models =
    match
      get_json ~auth_headers ~net ~base_url:c.base_url ~path_suffix:"models"
        ~timeout:timeout_get
    with
    | Some j -> models_from_openai_json j
    | None -> []
  in
  let root = root_of_base c.base_url in
  let explicit_embedding_models =
    match
      get_json ~auth_headers ~net ~base_url:root
        ~path_suffix:"api/v0/models" ~timeout:timeout_get
    with
    | Some j -> embedding_models_from_lmstudio_json j
    | None -> []
  in
  let models =
    if models <> [] then models
    else
      match
        get_json ~auth_headers ~net ~base_url:root ~path_suffix:"api/tags"
          ~timeout:timeout_get
      with
      | Some j -> models_from_ollama_tags_json j
      | None -> []
  in
  let models =
    if models = [] then explicit_embedding_models else models
  in
  let try_models =
    models_to_probe ~explicit_embedding_models models
  in
  let rec loop = function
    | [] -> None
    | model :: rest ->
      let body =
        Yojson.Safe.to_string
          (`Assoc
             [ ("model", `String model);
               ("input", `List [ `String "par embedding probe" ]) ])
      in
      (match
         post_json ~auth_headers ~net ~base_url:c.base_url
           ~path_suffix:"embeddings" ~body ~timeout:timeout_embed
       with
       | Some json ->
         (match parse_embedding_dimension json with
          | Some dimension when dimension > 0 ->
            Some { base_url = c.base_url; model; dimension; label = c.label }
          | _ -> loop rest)
       | None -> loop rest)
  in
  loop try_models

let discover ?(getenv = Sys.getenv_opt) ?(timeout_get = 0.35)
    ?(timeout_embed = 0.8) ~net ~embedding_base_url ?embedding_api_key
    ?embedding_headers ~active_profile ~allow_candidate () =
  if not (auto_detect_enabled ~getenv ()) then Disabled
  else
    let ollama_host =
      match getenv "OLLAMA_HOST" with
      | Some h when String.trim h <> "" -> Some h
      | _ -> None
    in
    let cands =
      candidates ?embedding_base_url ?embedding_api_key ?embedding_headers
        ?active_profile ?ollama_host ()
      |> filter_candidates ~allow_candidate
    in
    let rec loop = function
      | [] -> Not_found
      | c :: rest ->
        (match probe_candidate ~net ~timeout_get ~timeout_embed c with
         | Some d -> Found d
         | None -> loop rest)
    in
    loop cands

(* ── status for /health ───────────────────────────────────────────────── *)

let current_status = ref (Off "not initialized")

let set_status s = current_status := s
let status () = !current_status
let format_status = function
  | Off reason ->
    Printf.sprintf "off (%s); keyword memory search" reason
  | Ready { origin; base_url; model; dimension; index } ->
    let origin_s =
      match origin with
      | Configured -> "configured"
      | Auto_local label -> "auto-detected (" ^ label ^ ")"
    in
    let index_s =
      match index with
      | Indexed -> "vector index ready"
      | Unavailable -> "sqlite-vec unavailable; keyword fallback"
      | Sync_failed msg ->
        Printf.sprintf "vector index sync failed (%s); keyword fallback" msg
      | Pending n ->
        Printf.sprintf
          "vector index pending (%d memories without vectors); run par memory reindex"
          n
    in
    let dims_s =
      match dimension with
      | Some n -> Printf.sprintf "%d dims" n
      | None -> "auto"
    in
    Printf.sprintf "%s: %s @ %s (%s; %s)"
      origin_s model base_url dims_s index_s

let status_line () = format_status !current_status
