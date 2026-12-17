let rec rm_rf path =
  try
    match (Unix.lstat path).Unix.st_kind with
    | Unix.S_DIR ->
      Sys.readdir path
      |> Array.iter (fun n -> rm_rf (Filename.concat path n));
      Unix.rmdir path
    | _ -> Unix.unlink path
  with Unix.Unix_error (Unix.ENOENT, _, _) -> ()

let with_temp_dir f =
  let dir = Filename.temp_file "par_image_" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)

let write_file path content =
  let oc = open_out_bin path in
  output_string oc content;
  close_out oc

let read_file path =
  let ic = open_in_bin path in
  let n = in_channel_length ic in
  let s = really_input_string ic n in
  close_in ic;
  s

let png = "\137PNG\r\n\026\n\000\000\000\rIHDR"

let test_load_and_content_blocks () =
  with_temp_dir (fun dir ->
      let path = Filename.concat dir "shot.png" in
      write_file path png;
      match Par_code_image.load path with
      | Error e -> Alcotest.failf "load failed: %s" e
      | Ok image ->
        Alcotest.(check string) "media type" "image/png"
          image.Par_code_image.media_type;
        Alcotest.(check int) "bytes" (String.length png)
          image.Par_code_image.bytes;
        Alcotest.(check string) "label" "[image shot.png]"
          (Par_code_image.label image);
        let blocks =
          Par_code_image.content_blocks ~text:"look" [ image ]
        in
        Alcotest.(check int) "text + image blocks" 2 (List.length blocks);
        Alcotest.(check int) "total bytes" (String.length png)
          (Par_code_image.total_bytes [ image ]);
        match Par_code_image.content_blocks ~text:"" [ image ] with
        | [ Par.Types.Image_block _ ] -> ()
        | _ -> Alcotest.fail "image-only content must contain one Image_block")

let test_rejections () =
  with_temp_dir (fun dir ->
      let text = Filename.concat dir "notes.txt" in
      write_file text "not an image";
      (match Par_code_image.load text with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "text file must not load as an image");
      let fake = Filename.concat dir "fake.png" in
      write_file fake "not really png";
      (match Par_code_image.load fake with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "magic mismatch must be rejected");
      let good = Filename.concat dir "good.png" in
      write_file good png;
      let canonical_dir = Unix.realpath dir in
      (match
         Par_code_image.load ~protected_prefixes:[ canonical_dir ] good
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "protected prefix must be rejected");
      let link = Filename.concat dir "link.png" in
      Unix.symlink good link;
      (match Par_code_image.load link with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "symlink image must be rejected"))

let test_uri_extraction_and_sanitize () =
  with_temp_dir (fun dir ->
      let path = Filename.concat dir "screen shot.png" in
      write_file path png;
      let uri =
        "file://"
        ^ String.concat "%20" (String.split_on_char ' ' path)
      in
      let text, images, warnings =
        Par_code_image.extract_file_uris (uri ^ "\nsummarize this")
      in
      Alcotest.(check (list string)) "no warnings" [] warnings;
      Alcotest.(check int) "one image" 1 (List.length images);
      Alcotest.(check string) "remaining text" "summarize this"
        (String.trim text);
      let message : Par.Types.message =
        { role = Par.Types.User;
          content_blocks =
            Par_code_image.content_blocks ~text:"summarize this" images;
          tool_calls = None;
          tool_call_id = None;
          name = None }
      in
      let conversation : Par.Types.conversation =
        { messages = [ message ]; metadata = [] }
      in
      let clean =
        Par_code_image.sanitize_conversation ~images conversation
      in
      let blocks = (List.hd clean.Par.Types.messages).content_blocks in
      Alcotest.(check bool) "no embedded image remains" false
        (List.exists
           (function Par.Types.Image_block _ -> true | _ -> false)
           blocks);
      Alcotest.(check bool) "filename placeholder is present" true
        (List.exists
           (function
             | Par.Types.Text_block { text = "[image screen shot.png]"; _ } ->
               true
             | _ -> false)
           blocks);
      ignore (read_file path))

let test_sanitize_url_image_block () =
  let block =
    Par.Types.Image_block
      { source = Par.Types.Url "https://example.com/a.png";
        media_type = "image/png";
        data = "";
        detail = None;
        cache_control = None }
  in
  let message : Par.Types.message =
    { role = Par.Types.User;
      content_blocks = [ block ];
      tool_calls = None;
      tool_call_id = None;
      name = None }
  in
  let conv : Par.Types.conversation =
    { messages = [ message ]; metadata = [] }
  in
  let clean = Par_code_image.sanitize_conversation ~images:[] conv in
  let blocks = (List.hd clean.Par.Types.messages).content_blocks in
  Alcotest.(check bool) "url image replaced" true
    (List.exists
       (function
         | Par.Types.Text_block { text = "[image attached]"; _ } -> true
         | _ -> false)
       blocks);
  Alcotest.(check bool) "no image block remains" false
    (List.exists
       (function Par.Types.Image_block _ -> true | _ -> false)
       blocks)

let test_vision_error_detection () =
  Alcotest.(check bool) "image unsupported" true
    (Par_code_image.is_vision_error
       "This model does not support image input");
  Alcotest.(check bool) "unrelated" false
    (Par_code_image.is_vision_error "rate limit")

let () =
  Alcotest.run "par_code_image"
    [ "image", [
        Alcotest.test_case "load and content blocks" `Quick test_load_and_content_blocks;
        Alcotest.test_case "rejections" `Quick test_rejections;
        Alcotest.test_case "URI extraction and sanitize" `Quick test_uri_extraction_and_sanitize;
        Alcotest.test_case "sanitize url image" `Quick test_sanitize_url_image_block;
        Alcotest.test_case "vision error" `Quick test_vision_error_detection;
      ] ]
