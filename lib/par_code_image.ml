type t = {
  filename : string;
  media_type : string;
  bytes : int;
  block : Par.Types.content_block;
}

let max_file_bytes = 5 * 1024 * 1024
let max_turn_bytes = 10 * 1024 * 1024

let trim_matching_quotes s =
  let s = String.trim s in
  let n = String.length s in
  if n >= 2
     && ((s.[0] = '"' && s.[n - 1] = '"')
         || (s.[0] = '\'' && s.[n - 1] = '\''))
  then String.sub s 1 (n - 2)
  else s

let hex_value c =
  if c >= '0' && c <= '9' then Some (Char.code c - Char.code '0')
  else if c >= 'a' && c <= 'f' then Some (10 + Char.code c - Char.code 'a')
  else if c >= 'A' && c <= 'F' then Some (10 + Char.code c - Char.code 'A')
  else None

let percent_decode s =
  let b = Buffer.create (String.length s) in
  let n = String.length s in
  let rec loop i =
    if i >= n then Buffer.contents b
    else if s.[i] = '%' && i + 2 < n then
      match hex_value s.[i + 1], hex_value s.[i + 2] with
      | Some hi, Some lo ->
        Buffer.add_char b (Char.chr ((hi lsl 4) lor lo));
        loop (i + 3)
      | _ -> Buffer.add_char b s.[i]; loop (i + 1)
    else begin
      Buffer.add_char b s.[i];
      loop (i + 1)
    end
  in
  loop 0

let path_of_file_uri s =
  let lower = String.lowercase_ascii s in
  if String.starts_with ~prefix:"file://localhost/" lower then
    Some (percent_decode (String.sub s 16 (String.length s - 16)))
  else if String.starts_with ~prefix:"file:///" lower then
    Some (percent_decode (String.sub s 7 (String.length s - 7)))
  else None

let parse_path s =
  let s = trim_matching_quotes s in
  match path_of_file_uri s with
  | Some p -> p
  | None -> s

let image_extension path =
  match String.lowercase_ascii (Filename.extension path) with
  | ".png" -> Some "image/png"
  | ".jpg" | ".jpeg" -> Some "image/jpeg"
  | ".webp" -> Some "image/webp"
  | _ -> None

let starts_with_bytes s bytes =
  let n = String.length bytes in
  String.length s >= n && String.sub s 0 n = bytes

let media_type_of_magic path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () ->
       let n = min 12 (in_channel_length ic) in
       let head = really_input_string ic n in
       if starts_with_bytes head "\137PNG\r\n\026\n" then Some "image/png"
       else if starts_with_bytes head "\255\216\255" then Some "image/jpeg"
       else if String.length head >= 12
               && String.sub head 0 4 = "RIFF"
               && String.sub head 8 4 = "WEBP"
       then Some "image/webp"
       else None)

let protected path prefixes =
  let trim_trailing p =
    let rec go s =
      let n = String.length s in
      if n > 1 && s.[n - 1] = '/' then go (String.sub s 0 (n - 1)) else s
    in
    go p
  in
  List.exists
    (fun prefix ->
       let prefix = trim_trailing (String.trim prefix) in
       let prefix =
         if prefix = "" then ""
         else
           (try Unix.realpath prefix with Unix.Unix_error _ -> prefix)
       in
       prefix <> ""
       && (path = prefix
           || String.starts_with ~prefix:(prefix ^ "/") path))
    prefixes

let load ?(protected_prefixes = []) raw_path =
  let path = parse_path raw_path in
  if path = "" then Error "image path is empty"
  else
    match image_extension path with
    | None ->
      Error
        (Printf.sprintf
           "unsupported image %S; use PNG, JPEG, or WebP"
           path)
    | Some _ ->
      (try
         let link_stat = Unix.lstat path in
         if link_stat.Unix.st_kind = Unix.S_LNK then
           Error (Printf.sprintf "refusing symlink image %S" path)
         else
           let canonical = Unix.realpath path in
           if protected canonical protected_prefixes then
             Error
               (Printf.sprintf
                  "refusing protected path %S as image input" canonical)
           else
             let st = Unix.stat canonical in
             if st.Unix.st_kind <> Unix.S_REG then
               Error (Printf.sprintf "%S is not a regular file" canonical)
             else if st.Unix.st_size = 0 then
               Error (Printf.sprintf "%S is empty" canonical)
             else if st.Unix.st_size > max_file_bytes then
               Error
                 (Printf.sprintf "%S is %d bytes; the per-image limit is %d MiB"
                    canonical st.Unix.st_size (max_file_bytes / (1024 * 1024)))
             else
               match media_type_of_magic canonical with
               | None ->
                 Error
                   (Printf.sprintf
                      "%S is not a valid PNG, JPEG, or WebP image" canonical)
               | Some media_type ->
                 (match
                    Par.Message.image_file canonical ~media_type
                      ~max_bytes:max_file_bytes ()
                  with
                  | Error e -> Error e
                  | Ok block ->
                    Ok
                      { filename = Filename.basename canonical;
                        media_type;
                        bytes = st.Unix.st_size;
                        block })
       with
       | Unix.Unix_error (Unix.ENOENT, _, _) ->
         Error (Printf.sprintf "image does not exist: %S" path)
       | Unix.Unix_error (e, _, _) ->
         Error (Printf.sprintf "cannot read image %S: %s" path
                  (Unix.error_message e))
       | Sys_error e -> Error e)

let total_bytes images =
  List.fold_left (fun n (i : t) -> n + i.bytes) 0 images

let append_checked existing (image : t) =
  let total = total_bytes existing + image.bytes in
  if total > max_turn_bytes then
    Error
      (Printf.sprintf
         "this turn's images total %d bytes; the limit is %d MiB"
         total (max_turn_bytes / (1024 * 1024)))
  else Ok (existing @ [ image ])

let label (image : t) = Printf.sprintf "[image %s]" image.filename

let content_blocks ~text images =
  let text_block =
    if text = "" then []
    else
      [ Par.Types.Text_block { text; cache_control = None } ]
  in
  text_block @ List.map (fun (i : t) -> i.block) images

let is_image_uri token =
  match path_of_file_uri token with
  | Some path -> image_extension path <> None
  | None -> false

let extract_file_uris ?(protected_prefixes = []) message =
  let images = ref [] in
  let warnings = ref [] in
  let kept =
    String.split_on_char '\n' message
    |> List.filter_map (fun line ->
           let token = trim_matching_quotes line in
           if is_image_uri token then
             match load ~protected_prefixes token with
             | Ok image ->
               images := !images @ [ image ];
               None
             | Error e ->
               warnings := e :: !warnings;
               Some line
           else Some line)
  in
  (String.concat "\n" kept, !images, List.rev !warnings)

let source_data block =
  match block with
  | Par.Types.Image_block { source = Base64 data; _ } -> Some data
  | _ -> None

let sanitize_conversation ~images conversation =
  let placeholder_for data =
    match
      List.find_map
        (fun (i : t) ->
           match source_data i.block with
           | Some candidate when candidate = data -> Some (label i)
           | _ -> None)
        images
    with
    | Some text -> text
    | None -> "[image attached]"
  in
  let clean_blocks =
    List.map (function
      | Par.Types.Image_block { source = Base64 data; _ } ->
        Par.Types.Text_block { text = placeholder_for data; cache_control = None }
      | Par.Types.Image_block _ ->
        Par.Types.Text_block { text = "[image attached]"; cache_control = None }
      | other -> other)
  in
  { conversation with
    Par.Types.messages =
      List.map
        (fun (m : Par.Types.message) ->
           { m with content_blocks = clean_blocks m.content_blocks })
        conversation.Par.Types.messages }

let is_vision_error message =
  let s = String.lowercase_ascii message in
  List.exists
    (fun needle ->
       let rec contains i =
         if i + String.length needle > String.length s then false
         else if String.sub s i (String.length needle) = needle then true
         else contains (i + 1)
       in
       contains 0)
    [ "image input"; "vision"; "multimodal"; "image_url";
      "unsupported content"; "image format"; "image is not supported" ]
