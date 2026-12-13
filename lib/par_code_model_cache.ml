(* par_code_model_cache.ml — persisted per-provider model catalogs.
 *
 * A profile's [models] field is a seed/fallback, not the source of truth:
 * providers add and retire models faster than releases. The catalog lives in
 * ~/.par/models-cache.json so a background refresh can update it without
 * rewriting config.json (and without racing a /model selection). *)

type entry = {
  name : string;
  base : string option;
  models : string list;
  updated_at : float;
}

let path () = Filename.concat (Par_code_config.config_dir ()) "models-cache.json"

let same_base a b = Option.equal String.equal a b

let entry_of_json (j : Yojson.Safe.t) : entry option =
  try
    let open Yojson.Safe.Util in
    let name = j |> member "name" |> to_string_option in
    match name with
    | Some name when String.trim name <> "" ->
      let base = j |> member "base" |> to_string_option in
      let models =
        j |> member "models" |> to_list
        |> List.filter_map to_string_option
      in
      let updated_at =
        match j |> member "updated_at" |> to_float_option with
        | Some f -> f
        | None -> 0.0
      in
      Some { name = String.trim name; base; models; updated_at }
    | _ -> None
  with _ -> None

let load () : entry list =
  try
    match Yojson.Safe.from_file (path ()) with
    | `List items -> List.filter_map entry_of_json items
    | _ -> []
  with _ -> []

let save (entries : entry list) =
  let dir = Par_code_config.config_dir () in
  (try Unix.mkdir dir 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  let tmp = path () ^ ".tmp" in
  let json =
    `List
      (List.map
         (fun (e : entry) ->
            `Assoc
              [ ("name", `String e.name);
                ("base",
                 (match e.base with Some b -> `String b | None -> `Null));
                ("models", `List (List.map (fun m -> `String m) e.models));
                ("updated_at", `Float e.updated_at) ])
         entries)
  in
  let oc = open_out tmp in
  (try Unix.chmod tmp 0o600 with Unix.Unix_error _ -> ());
  output_string oc (Yojson.Safe.pretty_to_string ~std:true json);
  output_char oc '\n';
  close_out oc;
  Sys.rename tmp (path ());
  (try Unix.chmod (path ()) 0o600 with Unix.Unix_error _ -> ())

let find (entries : entry list) ~(name : string) ~(base : string option) =
  let name = String.lowercase_ascii (String.trim name) in
  List.find_opt
    (fun (e : entry) ->
       String.lowercase_ascii e.name = name && same_base e.base base)
    entries

let models_for (entries : entry list) ~(name : string) ~(base : string option) =
  match find entries ~name ~base with
  | Some e -> e.models
  | None -> []

let mutex = Mutex.create ()

let update ~(name : string) ~(base : string option) (models : string list) =
  if models <> [] then
    Mutex.protect mutex (fun () ->
        let entries = load () in
        let entry =
          { name; base; models; updated_at = Unix.gettimeofday () }
        in
        let entries =
          entry
          :: List.filter
               (fun (e : entry) ->
                  not
                    (String.lowercase_ascii e.name
                     = String.lowercase_ascii (String.trim name)
                     && same_base e.base base))
               entries
        in
        save entries)
