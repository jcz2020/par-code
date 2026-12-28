(* Git attributes can normalize content. Approvals and cleanup must also
   bind the exact bytes on disk, independently of the snapshot tree. *)
module H = Digestif.SHA256

let digest path =
  In_channel.with_open_bin path (fun ic ->
    let buf = Bytes.create 65536 in
    let rec read ctx =
      match In_channel.input ic buf 0 (Bytes.length buf) with
      | 0 -> H.to_hex (H.get ctx)
      | len -> read (H.feed_bytes ctx ~len buf)
    in read H.empty)

let regular path (st:Unix.stats) =
  if st.st_kind <> S_REG then failwith "Expected a regular file";
  let bytes = digest path in
  let after = Unix.lstat path in
  if {after with st_atime=st.st_atime} <> st then failwith "File changed during verification";
  Printf.sprintf "%d:%d:%d:%d:%s" st.st_dev st.st_ino st.st_perm st.st_nlink bytes

let checked f =
  try Ok (f ()) with
  | Unix.Unix_error (e,_,_) -> Error (Unix.error_message e)
  | Sys_error msg | Failure msg -> Error msg

let targets workspace paths =
  checked (fun () ->
    List.sort_uniq compare paths |> List.map (fun path ->
      let path = match Par_code_workspace.admit_file workspace path with
        | Ok p -> p | Error msg -> failwith msg in
      match Unix.lstat path with
      | st -> path,Some (regular path st)
      | exception Unix.Unix_error (Unix.ENOENT,_,_) -> path,None))

let directory root =
  let rec walk ctx path =
    let st = Unix.lstat path in
    if st.st_kind = S_DIR then (
      let names = Sys.readdir path in
      Array.sort String.compare names;
      let ctx = Array.fold_left (fun ctx name ->
        let ctx = H.feed_string ctx ("D" ^ name ^ "\000") in
        walk ctx (Filename.concat path name)) ctx names in
      H.feed_string ctx "E")
    else H.feed_string ctx ("F" ^ regular path st ^ "\000")
  in
  checked (fun () -> H.to_hex (H.get (walk H.empty root)))
