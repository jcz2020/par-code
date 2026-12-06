(* test_par_code_text.ml — the shared terminal text model. *)

let text_width_counts_display_columns () =
  let w = Par_code_text.text_width in
  Alcotest.(check int) "ascii" 1 (w "a");
  Alcotest.(check int) "cjk is two columns" 2 (w "你");
  Alcotest.(check int) "two cjk" 4 (w "你好");
  Alcotest.(check int) "combining accent adds no column" 1 (w "e\xcc\x81");
  Alcotest.(check int) "emoji family is one glyph" 2 (w "\xf0\x9f\x91\xa8\xe2\x80\x8d\xf0\x9f\x91\xa9\xe2\x80\x8d\xf0\x9f\x91\xa7");
  Alcotest.(check int) "flag is one glyph" 2 (w "\xf0\x9f\x87\xa8\xf0\x9f\x87\xb3");
  Alcotest.(check int) "skin tone joins the base" 2 (w "\xf0\x9f\x91\x8d\xf0\x9f\x8f\xbd")

let clusters_are_user_characters () =
  let count s = List.length (Par_code_text.clusters s) in
  Alcotest.(check int) "combining accent" 1 (count "e\xcc\x81");
  Alcotest.(check int) "emoji family" 1
    (count "\xf0\x9f\x91\xa8\xe2\x80\x8d\xf0\x9f\x91\xa9\xe2\x80\x8d\xf0\x9f\x91\xa7");
  Alcotest.(check (list (pair int int))) "flag pair" [ (0, 8) ]
    (Par_code_text.clusters "\xf0\x9f\x87\xa8\xf0\x9f\x87\xb3");
  Alcotest.(check int) "three ascii" 3 (count "abc");
  Alcotest.(check int) "ascii then cjk" 2 (count "a你")

let cluster_boundaries () =
  let s = "e\xcc\x81x" in
  Alcotest.(check int) "before the x is the cluster start" 0
    (Par_code_text.cluster_before s 3);
  Alcotest.(check int) "after the base covers the accent" 3
    (Par_code_text.cluster_after s 0);
  Alcotest.(check int) "after the x" 4 (Par_code_text.cluster_after s 3)

let char_count_is_codepoints () =
  Alcotest.(check int) "ascii" 3 (Par_code_text.char_count "abc");
  Alcotest.(check int) "cjk" 2 (Par_code_text.char_count "你好");
  Alcotest.(check int) "combining counts both codepoints" 2
    (Par_code_text.char_count "e\xcc\x81")

let () =
  Alcotest.run "par_text"
    [ ( "width",
        [ Alcotest.test_case "display columns" `Quick
            text_width_counts_display_columns ] )
    ; ( "clusters",
        [ Alcotest.test_case "user characters" `Quick clusters_are_user_characters
        ; Alcotest.test_case "boundaries" `Quick cluster_boundaries ] )
    ; ( "count",
        [ Alcotest.test_case "codepoints" `Quick char_count_is_codepoints ] ) ]
