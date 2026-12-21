(* test_par_code_screen.ml — pure layout helpers of the full-screen UI. *)

let wide_chars_break_at_the_column_limit () =
  (* "模" is two columns wide, so a ten-column row holds five of them. *)
  let s = String.concat "" (List.init 12 (fun _ -> "模")) in
  let lines = Par_code_screen.wrap_text ~cols:10 s in
  Alcotest.(check int) "rows" 3 (List.length lines);
  Alcotest.(check string) "first row" "模模模模模" (List.nth lines 0);
  Alcotest.(check string) "last row" "模模" (List.nth lines 2)

let ascii_wraps_without_losing_characters () =
  let lines = Par_code_screen.wrap_text ~cols:10 (String.make 25 'a') in
  Alcotest.(check (list string)) "rows"
    [ "aaaaaaaaaa"; "aaaaaaaaaa"; "aaaaa" ] lines

let text_that_fits_stays_one_line () =
  Alcotest.(check (list string)) "one row" [ "hello" ]
    (Par_code_screen.wrap_text ~cols:40 "hello")

(* v0.15.5: rows break between words, not inside one. *)
let words_wrap_at_boundaries () =
  Alcotest.(check (list string)) "word rows"
    [ "hello world"; "foo bar" ]
    (Par_code_screen.wrap_text ~cols:11 "hello world foo bar")

let long_word_still_hard_splits () =
  Alcotest.(check (list string)) "hard split"
    [ "abcdefghij"; "klmnopqrst"; "uvwxyz" ]
    (Par_code_screen.wrap_text ~cols:10 "abcdefghijklmnopqrstuvwxyz")

(* A wrapped list item keeps its hang, the way a markdown renderer does. *)
let list_continuation_is_indented_under_text () =
  Alcotest.(check (list string)) "ordered hang"
    [ "1. alpha"; "   beta"; "   gamma"; "   delta" ]
    (Par_code_screen.wrap_text ~cols:12 "1. alpha beta gamma delta")

let bullet_continuation_is_indented_under_text () =
  Alcotest.(check (list string)) "bullet hang"
    [ "- one two"; "  three" ]
    (Par_code_screen.wrap_text ~cols:9 "- one two three")

let prose_continuation_has_no_hang () =
  Alcotest.(check (list string)) "plain rows"
    [ "alpha beta"; "gamma" ]
    (Par_code_screen.wrap_text ~cols:10 "alpha beta gamma")

(* A token longer than the remaining row uses that row rather than leaving it
   half empty (CJK runs have no spaces to break on). *)
let long_token_fills_the_current_row () =
  let cjk = String.concat "" (List.init 6 (fun _ -> "模")) in
  Alcotest.(check (list string)) "fills the row"
    [ "ab 模模模"; "模模模" ]
    (Par_code_screen.wrap_text ~cols:10 ("ab " ^ cjk))

(* Chinese typesetting: closing punctuation may not open a row. *)
let punctuation_does_not_open_a_row () =
  Alcotest.(check (list string)) "punctuation stays up"
    [ "模模模"; "模。模" ]
    (Par_code_screen.wrap_text ~cols:8 "模模模模。模")

(* A CJK run that does not fit the remaining space fills it rather than moving
   whole to the next row (Latin words still move whole). *)
let cjk_run_fills_the_remaining_space () =
  Alcotest.(check (list string)) "cjk fills"
    [ "ab 中文内"; "容。" ]
    (Par_code_screen.wrap_text ~cols:12 "ab 中文内容。")

let latin_word_moves_whole () =
  Alcotest.(check (list string)) "word moves"
    [ "ab"; "international" ]
    (Par_code_screen.wrap_text ~cols:13 "ab international")

(* A mixed token that starts in ASCII is a word, not a CJK run: it must not be
   split after its first letter. *)
let ascii_led_token_moves_whole () =
  Alcotest.(check (list string)) "mixed token stays"
    [ "ab"; "x86_64/arm64" ]
    (Par_code_screen.wrap_text ~cols:13 "ab x86_64/arm64")

(* The streaming path hands the row over as several styled runs (the list
   marker, the bold label, the text). Wrapping must keep the space between the
   marker and the label, and hang the continuation under the label. *)
let styled_list_row_keeps_marker_space () =
  let bold = Par_code_ui.style ~bold:true () in
  let rows =
    Par_code_screen.wrap_runs ~cols:40
      [ ("1. ", Par_code_ui.no_style); ("产品定位", bold);
        ("：一个开源的终端 AI 编码 agent", Par_code_ui.no_style) ]
  in
  let row_text r = String.concat "" (List.map fst r) in
  Alcotest.(check (list string)) "marker and hang"
    [ "1. 产品定位：一个开源的终端 AI 编码"; "   agent" ]
    (List.map row_text rows)

(* v0.15.1: the fold arithmetic. Head + hidden + tail must always add up to the
   block size, and a block at or under the threshold is shown whole. *)
let short_block_is_shown_whole () =
  Alcotest.(check (triple int int int)) "eight lines" (8, 0, 0)
    (Par_code_screen.fold_plan 8);
  Alcotest.(check (triple int int int)) "three lines" (3, 0, 0)
    (Par_code_screen.fold_plan 3)

let long_block_keeps_head_and_tail () =
  Alcotest.(check (triple int int int)) "nine lines" (4, 2, 3)
    (Par_code_screen.fold_plan 9);
  Alcotest.(check (triple int int int)) "twenty lines" (4, 13, 3)
    (Par_code_screen.fold_plan 20)

let fold_adds_up () =
  List.iter
    (fun n ->
       let h, hidden, t = Par_code_screen.fold_plan n in
       Alcotest.(check int) (Printf.sprintf "sum for %d" n) n (h + hidden + t))
    [ 9; 10; 17; 40; 200 ]

(* v0.18: the folded line says what is inside the block. *)
(* v0.18.2: density levels decide how much of a tool block is shown. *)
let verbosity_fold_plan () =
  Alcotest.(check (triple int int int)) "minimal hides every row" (0, 3, 0)
    (Par_code_screen.fold_plan_for ~verbosity:`Minimal 3);
  Alcotest.(check (triple int int int)) "minimal on a long block" (0, 12, 0)
    (Par_code_screen.fold_plan_for ~verbosity:`Minimal 12);
  Alcotest.(check (triple int int int)) "normal keeps the head/tail fold" (4, 5, 3)
    (Par_code_screen.fold_plan_for ~verbosity:`Normal 12);
  Alcotest.(check (triple int int int)) "high never folds" (12, 0, 0)
    (Par_code_screen.fold_plan_for ~verbosity:`High 12);
  Alcotest.(check (triple int int int)) "empty block" (0, 0, 0)
    (Par_code_screen.fold_plan_for ~verbosity:`Minimal 0)

(* v0.18.3: large pastes fold into a chip and unfold on send. *)
let paste_chips_expand () =
  let pastes = [ (1, "line1\nline2"); (2, "x") ] in
  let out, used =
    Par_code_screen.expand_paste_chips ~pastes
      "before [paste #1 \xc2\xb7 2 lines] after [paste #2 \xc2\xb7 1 lines]"
  in
  Alcotest.(check string) "chips replaced" "before line1\nline2 after x" out;
  Alcotest.(check bool) "used flag" true used;
  let out, used =
    Par_code_screen.expand_paste_chips ~pastes "keep [paste #9 \xc2\xb7 1 lines]"
  in
  Alcotest.(check string) "unknown chip stays literal" "keep [paste #9 \xc2\xb7 1 lines]" out;
  Alcotest.(check bool) "unknown is not used" false used;
  let out, used = Par_code_screen.expand_paste_chips ~pastes "plain text" in
  Alcotest.(check string) "plain untouched" "plain text" out;
  Alcotest.(check bool) "plain not used" false used;
  (* A chip-looking token with an oversized id must not raise. *)
  let out, used =
    Par_code_screen.expand_paste_chips ~pastes
      "keep [paste #999999999999999999999] here"
  in
  Alcotest.(check string) "oversized id kept literal"
    "keep [paste #999999999999999999999] here" out;
  Alcotest.(check bool) "oversized id not used" false used

(* v0.18.4: the picker filters as you type. *)
let picker_filter_matches () =
  let items = [ "MiniMax-M3"; "MiniMax-M2.5"; "gemini-3-flash" ] in
  Alcotest.(check (list string)) "case-insensitive substring"
    [ "MiniMax-M3"; "MiniMax-M2.5" ]
    (Par_code_screen.filter_items ~query:"minimax" items);
  Alcotest.(check (list string)) "narrow to one" [ "gemini-3-flash" ]
    (Par_code_screen.filter_items ~query:"GEMINI" items);
  Alcotest.(check (list string)) "empty query keeps all" items
    (Par_code_screen.filter_items ~query:"" items);
  Alcotest.(check (list string)) "no match" []
    (Par_code_screen.filter_items ~query:"zzz" items)

let tool_summary_counts_by_kind () =
  Alcotest.(check string) "mixed" "1 command, 1 edit, 2 reads"
    (Par_code_screen.summarize_tool_names [ "read"; "read"; "bash"; "write" ]);
  Alcotest.(check string) "search family" "2 searches"
    (Par_code_screen.summarize_tool_names [ "web_search"; "grep" ]);
  Alcotest.(check string) "unknown keeps its name" "2 calculators"
    (Par_code_screen.summarize_tool_names [ "calculator"; "calculator" ]);
  Alcotest.(check string) "singular" "1 command"
    (Par_code_screen.summarize_tool_names [ "bash" ]);
  Alcotest.(check string) "empty" "" (Par_code_screen.summarize_tool_names [])

(* Doom-loop warnings must wait for every parallel tool row to finish before
   flushing the block, or the pending rows are committed twice. *)
let doom_warning_waits_for_parallel_tools () =
  let contains hay needle =
    let hn = String.length hay and nn = String.length needle in
    let rec go i =
      if i + nn > hn then false
      else String.sub hay i nn = needle || go (i + 1)
    in
    nn = 0 || go 0
  in
  let id0 = Par.Types.Task_id.create () in
  let id1 = Par.Types.Task_id.create () in
  let id2 = Par.Types.Task_id.create () in
  let tool_name = "read" in
  let warning_texts = ref [] in
  let pending = ref [] in
  let committed = ref [] in
  let flushes = ref 0 in
  let replacements = ref [] in
  let events = ref [] in
  let sink img =
    let text =
      Par_code_ui.lines img
      |> List.map (fun runs -> String.concat "" (List.map fst runs))
      |> String.concat "\n"
    in
    warning_texts := text :: !warning_texts;
    events := "warning" :: !events
  in
  let backend = Par_code_ui.create_screen_backend ~sink in
  let line _name key _img = pending := !pending @ [ key ] in
  let replace key _img _detail =
    replacements := key :: !replacements;
    if not (List.mem key !pending) then pending := !pending @ [ key ]
  in
  let flush () =
    incr flushes;
    committed := !committed @ !pending;
    pending := [];
    events := "flush" :: !events
  in
  let doom =
    Par_code_doom_loop.create ~bash_retries:100 ~edit_matches:100
      ~action_streak:2 ()
  in
  let callback =
    Par_code_repl_io.make_tool_event_callback backend ~doom:(Some doom) ()
  in
  let key id = Par.Types.Task_id.to_string id in
  Fun.protect
    ~finally:(fun () ->
      Par_code_ui.set_tool_hooks
        ~line:(fun _ _ _ -> ()) ~replace:(fun _ _ _ -> ())
        ~flush:(fun () -> ()))
    (fun () ->
       Par_code_ui.set_tool_hooks ~line ~replace ~flush;
       let invoked id =
         callback
           (Par.Types.Tool_invoked
              { task_id = id; tool_name; tool_call_id = None })
       in
       let completed id =
         callback
           (Par.Types.Tool_completed
              { task_id = id; tool_name; tool_call_id = None;
                duration_ms = 1.0; result_preview = Some "ok" })
       in
       (* Prime the action streak with one identical completed call. *)
       invoked id0;
       completed id0;
       Par_code_ui.flush_tool_block ();
       pending := [];
       committed := [];
       flushes := 0;
       replacements := [];
       events := [];
       warning_texts := [];
       invoked id1;
       invoked id2;
       completed id1;
       Alcotest.(check int) "no flush while sibling tool is active" 0 !flushes;
       Alcotest.(check int) "no warning before the block is complete" 0
         (List.length !warning_texts);
       Alcotest.(check (list string)) "replaced the completed row only"
         [ key id1 ] !replacements;
       completed id2;
       Alcotest.(check (list string)) "rows stay one each after completion"
         (List.sort compare [ key id1; key id2 ])
         (List.sort compare !committed);
       Alcotest.(check int) "one block flush" 1 !flushes;
       Alcotest.(check int) "warnings rendered once after block commit" 1
         (List.length !warning_texts);
       Alcotest.(check bool) "warning content preserved" true
         (List.exists
            (fun s -> contains s "Action streak signal")
            !warning_texts);
       Alcotest.(check string) "warning lands after flush" "warning"
         (List.hd !events);
       Alcotest.(check string) "flush precedes warning" "flush"
         (List.nth !events 1))

(* Background notices queue until the single paint boundary drains them after
   the streamed answer; draining twice must never duplicate a notice. *)
let notification_queue_drains_after_streamed_text () =
  Par_code_ui.install_notification_queue ();
  let images = ref [] in
  let backend =
    Par_code_ui.create_screen_backend ~sink:(fun img ->
        images := img :: !images)
  in
  let image_text img =
    Par_code_ui.lines img
    |> List.map (fun runs -> String.concat "" (List.map fst runs))
    |> String.concat "\n"
  in
  Fun.protect
    ~finally:(fun () ->
      Par_code_ui.set_notification_hook None;
      Par_code_ui.clear_notification_queue ())
    (fun () ->
       Par_code_ui.render_llm_chunk backend
         (Par.Types.Text_delta { text = "STREAMED_BODY" });
       Par_code_ui.flush_markdown backend;
       let before = List.length !images in
       Par_code_ui.notify_notice "BG_CHECKPOINT_DONE";
       Par_code_ui.notify_event "[event] workflow completed";
       Alcotest.(check int) "no paint from background enqueue" before
         (List.length !images);
       Par_code_ui.drain_notifications backend;
       Par_code_ui.drain_notifications backend;
       let all = List.rev !images |> List.map image_text |> String.concat "\n" in
       let pos needle =
         let rec go i =
           if i + String.length needle > String.length all then -1
           else if String.sub all i (String.length needle) = needle then i
           else go (i + 1)
         in
         go 0
       in
       Alcotest.(check bool) "streamed body before notices" true
         (pos "STREAMED_BODY" >= 0
          && pos "STREAMED_BODY" < pos "BG_CHECKPOINT_DONE"
          && pos "BG_CHECKPOINT_DONE" < pos "[event] workflow completed");
       let count needle =
         let c = ref 0 in
         for i = 0 to String.length all - String.length needle do
           if String.sub all i (String.length needle) = needle then incr c
         done;
         !c
       in
       Alcotest.(check int) "checkpoint notice once" 1
         (count "BG_CHECKPOINT_DONE");
       Alcotest.(check int) "event notice once" 1
         (count "[event] workflow completed");
       Alcotest.(check int) "queue empty" 0
         (Par_code_ui.pending_notification_count ()))

(* v0.15.4: the tail of a split mouse report must never become typed text. *)
let mouse_tail_is_dropped () =
  let check name expected input =
    Alcotest.(check string) name expected (Par_code_screen.drop_mouse_tail input)
  in
  check "bare sgr body" "" "<35;12;4M";
  check "after text" "abc" "abc<35;12;4M";
  check "with escape" "" "\x1b[<35;12;4M";
  check "bracket prefix" "" "[<35;12;4M";
  check "release marker" "hi" "hi<0;3;1m";
  check "ordinary text" "a1;b2;c3x" "a1;b2;c3x";
  check "plain word" "hello" "hello"

(* v0.15.7: the status bar must not promise Esc interrupts while a modal owns
   the keyboard. *)
let test_hint_modal () =
  let h =
    Par_code_screen.status_right_hint ~interruptible:true ~modal_open:true
      ~busy:"3s"
      ~turn_active:true ~has_input:false ~left_w:10 ~width:80
  in
  Alcotest.(check string) "modal hint" "esc deny \xc2\xb7 ctrl-c cancel " h

let test_hint_running () =
  let h =
    Par_code_screen.status_right_hint ~interruptible:true ~modal_open:false
      ~busy:"3s"
      ~turn_active:true ~has_input:false ~left_w:10 ~width:80
  in
  Alcotest.(check string) "running hint" "esc interrupt " h

let test_hint_queue () =
  let h =
    Par_code_screen.status_right_hint ~interruptible:true ~modal_open:false
      ~busy:"3s"
      ~turn_active:true ~has_input:true ~left_w:10 ~width:80
  in
  Alcotest.(check string) "queue hint" "enter queue \xc2\xb7 esc interrupt " h

let test_hint_idle () =
  let h =
    Par_code_screen.status_right_hint ~interruptible:true ~modal_open:false
      ~busy:""
      ~turn_active:false ~has_input:false ~left_w:10 ~width:80
  in
  Alcotest.(check string) "no hint when idle" "" h

let test_hint_not_interruptible () =
  let h =
    Par_code_screen.status_right_hint ~interruptible:false ~modal_open:false
      ~busy:"recover" ~turn_active:false ~has_input:false ~left_w:10 ~width:80
  in
  Alcotest.(check string) "no false interrupt promise" "" h

(* v0.15.7: a scrolled-up viewport must stay on the same top line when
   streaming or a resize changes the frame; the bottom keeps following. *)
let test_scroll_anchor () =
  let check name expected =
    Alcotest.(check int) name expected
  in
  check "bottom follows new output" 0
    (Par_code_screen.scroll_after_layout ~scroll:0 ~total:130 ~body:20
       ~prev_total:100 ~prev_body:20);
  check "middle keeps the same top" 15
    (Par_code_screen.scroll_after_layout ~scroll:10 ~total:105 ~body:20
       ~prev_total:100 ~prev_body:20);
  check "top stays at the top" 85
    (Par_code_screen.scroll_after_layout ~scroll:80 ~total:105 ~body:20
       ~prev_total:100 ~prev_body:20);
  check "taller body keeps the same top" 8
    (Par_code_screen.scroll_after_layout ~scroll:10 ~total:100 ~body:22
       ~prev_total:100 ~prev_body:20);
  check "shorter body keeps the same top" 12
    (Par_code_screen.scroll_after_layout ~scroll:10 ~total:100 ~body:18
       ~prev_total:100 ~prev_body:20);
  check "shrinking content clamps at the bottom" 0
    (Par_code_screen.scroll_after_layout ~scroll:10 ~total:90 ~body:20
       ~prev_total:100 ~prev_body:20)

let cursor_split_keeps_cjk () =
  let check name expected actual =
    Alcotest.(check string) name expected actual
  in
  let before, cur, rest = Par_code_screen.cursor_split "你好ab" 3 in
  check "before 你" "你" before;
  check "cursor char 好" "好" cur;
  check "rest ab" "ab" rest;
  (* A cursor inside a codepoint snaps back to its start instead of splitting
     bytes, so the character stays on screen. *)
  let before, cur, rest = Par_code_screen.cursor_split "你好" 4 in
  check "inside snaps to 好" "你" before;
  check "whole 好 highlighted" "好" cur;
  check "nothing after" "" rest;
  let before, cur, rest = Par_code_screen.cursor_split "ab" 2 in
  check "end keeps text" "ab" before;
  check "cursor is a space" " " cur;
  check "no rest" "" rest;
  let before, cur, rest = Par_code_screen.cursor_split "你a" 0 in
  check "cursor at start" "" before;
  check "first char highlighted" "你" cur;
  check "rest after first" "a" rest;
  let before, cur, rest = Par_code_screen.cursor_split "😀a" 4 in
  check "4-byte emoji kept" "😀" before;
  check "char after emoji" "a" cur;
  check "rest after emoji" "" rest

let composer_scrolls_long_line () =
  let long = String.concat "" (List.init 40 (fun _ -> "abcdefghij")) in
  let shown, dropped = Par_code_screen.scroll_before ~avail:30 ~before:long ~cur:"x" in
  Alcotest.(check bool) "dropped leading text" true dropped;
  Alcotest.(check bool) "ellipsis shown" true (String.starts_with ~prefix:"…" shown);
  Alcotest.(check bool) "cursor still fits" true
    (Par_code_screen.text_width shown + 1 <= 30);
  let short, dropped = Par_code_screen.scroll_before ~avail:50 ~before:"abc" ~cur:"d" in
  Alcotest.(check bool) "short line untouched" false dropped;
  Alcotest.(check string) "short line kept" "abc" short;
  let cjk = String.concat "" (List.init 20 (fun _ -> "你")) in
  let shown, _ = Par_code_screen.scroll_before ~avail:21 ~before:cjk ~cur:"x" in
  Alcotest.(check bool) "CJK scroll respects double width" true
    (Par_code_screen.text_width shown + 1 <= 21)

let composer_cursor_tracks_cjk () =
  let x, y =
    Par_code_screen.composer_cursor ~width:20 ~height:10 ~top:3 ~lead:"> "
      ~line:"你好" ~cursor_col:6
  in
  Alcotest.(check int) "CJK width after the prompt" 6 x;
  Alcotest.(check int) "row follows the layout" 3 y

let composer_cursor_clamps () =
  let x, y =
    Par_code_screen.composer_cursor ~width:5 ~height:5 ~top:9 ~lead:"> "
      ~line:"abcdef" ~cursor_col:6
  in
  Alcotest.(check bool) "x stays on screen" true (x <= 4);
  Alcotest.(check bool) "y stays on screen" true (y <= 4)

let composer_cursor_scrolls () =
  let line = String.make 30 'a' in
  let x, _ =
    Par_code_screen.composer_cursor ~width:10 ~height:20 ~top:0 ~lead:"> "
      ~line ~cursor_col:30
  in
  Alcotest.(check bool) "long line keeps the cursor visible" true (x <= 9)

let modal_long_hint_keeps_enter () =
  let hint =
    Par_code_screen.modal_hint ~total:100 ~visible:10 ~scroll:20 ~shown:10
  in
  Alcotest.(check bool) "enter=deny stays first" true
    (String.starts_with ~prefix:"  [enter] deny" hint)

let paste_normalization () =
  let check name expected text =
    Alcotest.(check string) name expected
      (Par_code_screen.normalize_paste text)
  in
  check "crlf and cr" "a\nb\n" "a\r\nb\r";
  check "ansi sgr stripped" "red" "\027[31mred\027[0m";
  check "osc stripped" "hi" "\027]0;title\007hi";
  check "utf16le ascii decoded" "hi" "\x68\x00\x69\x00";
  check "utf16le bom cjk decoded" "你好" "\xFF\xFE\x60\x4F\x7D\x59";
  check "plain chinese kept" "你好" "你好"

let notty_text_is_sanitized () =
  Alcotest.(check string) "controls and malformed UTF-8 dropped"
    "a    bcde"
    (Par_code_screen.sanitize_text
       ("a\tb\r\nc" ^ "\xC2\x80d\xFFe"));
  Alcotest.(check (list string)) "wrapping drops C1 controls" [ "abcd" ]
    (Par_code_screen.wrap_text ~cols:8 ("a\xC2\x80b\xC2\x9Cc" ^ "d"))

let narrow_layout_budget () =
  Alcotest.(check int) "narrow modal fits" 18
    (Par_code_screen.modal_inner_width ~width:20);
  Alcotest.(check int) "medium modal fits" 38
    (Par_code_screen.modal_inner_width ~width:40);
  Alcotest.(check int) "wide modal capped" 84
    (Par_code_screen.modal_inner_width ~width:120);
  Alcotest.(check (list int)) "queue leaves one body row"
    [ 2; 1; 0; 5; 1 ]
    (let h, c, q, m, b =
       Par_code_screen.layout_heights ~height:12 ~input_h:1
         ~header_wanted:true ~composer_wanted:true ~menu_wanted:6
         ~queue_wanted:3
     in
     [ h; c; q; m; b ]);
  Alcotest.(check (list int)) "normal terminal uses its spare rows"
    [ 2; 1; 3; 6; 5 ]
    (let h, c, q, m, b =
       Par_code_screen.layout_heights ~height:20 ~input_h:1
         ~header_wanted:true ~composer_wanted:true ~menu_wanted:6
         ~queue_wanted:3
     in
     [ h; c; q; m; b ]);
  Alcotest.(check (list int)) "tiny terminal keeps the composer visible"
    [ 0; 0; 0; 2; 1 ]
    (let h, c, q, m, b =
       Par_code_screen.layout_heights ~height:6 ~input_h:1
         ~header_wanted:true ~composer_wanted:true ~menu_wanted:6
         ~queue_wanted:3
     in
     [ h; c; q; m; b ]);
  Alcotest.(check string) "full placeholder fits"
    "Ask anything \xc2\xb7 /help for commands"
    (Par_code_screen.placeholder_text ~lead_w:2 ~width:40);
  Alcotest.(check string) "short placeholder wins" "Ask anything"
    (Par_code_screen.placeholder_text ~lead_w:2 ~width:20);
  Alcotest.(check string) "minimal placeholder wins" "/help"
    (Par_code_screen.placeholder_text ~lead_w:2 ~width:12)

(* v0.18.8: approval modal semantics. *)
let modal_enter_denies () =
  let options = [ ("y", "run once"); ("a", "always"); ("n", "deny") ] in
  Alcotest.(check (option string)) "enter denies" (Some "n")
    (Par_code_screen.modal_enter_answer ~options);
  Alcotest.(check (option string)) "enter closes when no deny key" None
    (Par_code_screen.modal_enter_answer ~options:[ ("y", "yes") ])

let modal_scroll_clamps () =
  Alcotest.(check int) "clamps at the last page" 35
    (Par_code_screen.scroll_offset ~scroll:99 ~total:50 ~visible:15);
  Alcotest.(check int) "negative becomes zero" 0
    (Par_code_screen.scroll_offset ~scroll:(-4) ~total:50 ~visible:15);
  Alcotest.(check int) "short body cannot scroll" 0
    (Par_code_screen.scroll_offset ~scroll:9 ~total:5 ~visible:15)

let modal_box_capacity () =
  let title, sep, footer, body =
    Par_code_screen.box_capacity ~body_h:20 ~title_h:1 ~footer_h:2
  in
  Alcotest.(check (list int)) "title/sep/footer/body" [ 1; 1; 2; 14 ]
    [ title; (if sep then 1 else 0); footer; body ];
  let _, _, footer, body =
    Par_code_screen.box_capacity ~body_h:4 ~title_h:1 ~footer_h:2
  in
  Alcotest.(check int) "tiny box keeps the footer row" 1 footer;
  Alcotest.(check int) "tiny box has no body" 0 body

(* v0.18.8: history navigation must not lose the draft. *)
let history_navigation_steps () =
  let history = [ "newest"; "older" ] in
  Alcotest.(check (option int)) "up from draft enters newest" (Some 0)
    (Par_code_screen.history_step ~history ~pos:None 1);
  Alcotest.(check (option int)) "down from draft does nothing" None
    (Par_code_screen.history_step ~history ~pos:None (-1));
  Alcotest.(check (option int)) "up walks older" (Some 1)
    (Par_code_screen.history_step ~history ~pos:(Some 0) 1);
  Alcotest.(check (option int)) "up stops at oldest" (Some 1)
    (Par_code_screen.history_step ~history ~pos:(Some 1) 1);
  Alcotest.(check (option int)) "down returns to the draft" None
    (Par_code_screen.history_step ~history ~pos:(Some 0) (-1));
  Alcotest.(check (option int)) "empty history stays on the draft" None
    (Par_code_screen.history_step ~history:[] ~pos:None 1)

(* v0.18.8: Up/Down move between lines before they touch history. *)
let multiline_cursor_moves_between_lines () =
  Alcotest.(check (option int)) "first line up leaves history" None
    (Par_code_screen.move_cursor_vertical "ab\ncd" 1 (-1));
  Alcotest.(check (option int)) "last line down leaves history" None
    (Par_code_screen.move_cursor_vertical "ab\ncd" 4 1);
  Alcotest.(check (option int)) "down keeps the column" (Some 4)
    (Par_code_screen.move_cursor_vertical "ab\ncd" 1 1);
  Alcotest.(check (option int)) "up keeps the column" (Some 1)
    (Par_code_screen.move_cursor_vertical "ab\ncd" 4 (-1));
  Alcotest.(check (option int)) "cjk column is a display column" (Some 6)
    (Par_code_screen.move_cursor_vertical "你\nabcdef" 3 1);
  Alcotest.(check (option int)) "clamps to a short target line" (Some 10)
    (Par_code_screen.move_cursor_vertical "abcdef\n你" 5 1)

(* v0.18.8: the history file uses one JSON string per line, and old plain
   files still load. *)
let history_file_is_reversible () =
  let entries = [ "first"; "two\nlines\twith \"quotes\""; "\\backslash" ] in
  let text = Par_code_screen.render_history_file entries in
  Alcotest.(check (list string)) "round trip" entries
    (Par_code_screen.parse_history text);
  Alcotest.(check (list string)) "legacy lines still load"
    [ "old one"; "old two" ]
    (Par_code_screen.parse_history "old one\nold two\n");
  Alcotest.(check (list string)) "blank lines are skipped" [ "a" ]
    (Par_code_screen.parse_history "\na\n\n")

(* v0.18.8: a capped entry shows a marker row and can be expanded. *)
let capped_split_reserves_a_marker () =
  let lines = List.init 100 (fun i -> i) in
  let shown, hidden = Par_code_screen.capped_split ~max:60 ~expanded:false lines in
  Alcotest.(check int) "collapsed reserves the marker row" 59
    (List.length shown);
  Alcotest.(check int) "hidden includes the marker adjustment" 41 hidden;
  let shown, hidden = Par_code_screen.capped_split ~max:60 ~expanded:true lines in
  Alcotest.(check int) "expanded shows everything" 100 (List.length shown);
  Alcotest.(check int) "expanded hides nothing" 0 hidden;
  let shown, hidden = Par_code_screen.capped_split ~max:60 ~expanded:false [ 1 ] in
  Alcotest.(check (list int)) "short entry untouched" [ 1 ] shown;
  Alcotest.(check int) "short entry has no marker" 0 hidden

(* v0.18.8: copying a code block must yield source, not box art. *)
let copy_strips_code_decoration () =
  Alcotest.(check string) "left rail and right border go" "let x = 1"
    (Par_code_screen.strip_copy_decoration
       "  \xe2\x94\x82 let x = 1      \xe2\x94\x82");
  Alcotest.(check string) "top border is not content" ""
    (Par_code_screen.strip_copy_decoration
       "  \xe2\x95\xad\xe2\x94\x80 lang \xe2\x94\x80\xe2\x95\xae");
  Alcotest.(check string) "plain text loses only trailing padding" "hello"
    (Par_code_screen.strip_copy_decoration "hello   ");
  Alcotest.(check string) "prose keeps its characters" "a \xe4\xb8\xad b"
    (Par_code_screen.strip_copy_decoration "a \xe4\xb8\xad b")

(* v0.18.8: the turn gap must occupy a real row. *)
let blank_gap_row_exists () =
  Alcotest.(check int) "a space image is one row" 1
    (List.length (Par_code_ui.lines (Par_code_ui.text " ")));
  Alcotest.(check int) "an empty text is no row" 0
    (List.length (Par_code_ui.lines (Par_code_ui.text "")))

(* v0.18.9: the gesture log has a stable, testable line format. *)
let mouse_events_describe () =
  let d : Notty.Unescape.mouse = (`Press `Left, (12, 5), [ `Shift ]) in
  Alcotest.(check string) "press left"
    "1.500 event=press-left x=12 y=5 mods=shift ui=composer"
    (Par_code_screen.describe_mouse ~now:1.5 ~ui:"composer" d);
  let d : Notty.Unescape.mouse = (`Drag, (7, 3), [ `Ctrl; `Meta ]) in
  Alcotest.(check string) "drag with mods"
    "2.000 event=drag x=7 y=3 mods=ctrl+meta ui=idle"
    (Par_code_screen.describe_mouse ~now:2.0 ~ui:"idle" d);
  let d : Notty.Unescape.mouse = (`Press (`Scroll `Up), (1, 2), []) in
  Alcotest.(check string) "scroll is a press"
    "3.000 event=press-scroll-up x=1 y=2 mods=none ui=modal"
    (Par_code_screen.describe_mouse ~now:3.0 ~ui:"modal" d);
  let d : Notty.Unescape.mouse = (`Release, (9, 9), []) in
  Alcotest.(check string) "release"
    "4.000 event=release x=9 y=9 mods=none ui=picker"
    (Par_code_screen.describe_mouse ~now:4.0 ~ui:"picker" d)

(* v0.18.10: a plain drag selects text unless the user asked for scroll. *)
let drag_mode_decides_selection () =
  Alcotest.(check bool) "select mode selects" true
    (Par_code_screen.drag_starts_selection ~mode:`Select ~select_mode:false
       ~shift:false);
  Alcotest.(check bool) "scroll mode scrolls" false
    (Par_code_screen.drag_starts_selection ~mode:`Scroll ~select_mode:false
       ~shift:false);
  Alcotest.(check bool) "ctrl-x always selects" true
    (Par_code_screen.drag_starts_selection ~mode:`Scroll ~select_mode:true
       ~shift:false);
  Alcotest.(check bool) "shift always selects" true
    (Par_code_screen.drag_starts_selection ~mode:`Scroll ~select_mode:false
       ~shift:true);
  Alcotest.(check string) "config string maps to scroll"
    "scroll"
    (match Par_code_screen.mouse_drag_of_string " Scroll " with
     | `Scroll -> "scroll" | `Select -> "select")

(* v0.18.11: narrow-window degradation (#50 #51 #53 #55). *)
let narrow_status_bar () =
  let extras = [ "par-code"; "123 tok"; "ctx 45%" ] in
  let wide =
    Par_code_screen.status_bar_text ~width:80 ~model:"gpt-4o" ~mode:"build"
      ~extras
  in
  Alcotest.(check string) "wide keeps every field"
    "gpt-4o │ build │ par-code │ 123 tok │ ctx 45%" wide;
  let medium =
    Par_code_screen.status_bar_text ~width:20 ~model:"kimi-k3-256k"
      ~mode:"build" ~extras
  in
  Alcotest.(check bool) "medium fits its columns" true
    (Par_code_text.text_width medium <= 18);
  Alcotest.(check bool) "mode stays whole at twenty columns" true
    (String.ends_with ~suffix:"│ build" medium);
  let narrow =
    Par_code_screen.status_bar_text ~width:10 ~model:"kimi-k3-256k"
      ~mode:"build" ~extras
  in
  Alcotest.(check string) "ten columns keep the mode" "build" narrow;
  let tiny =
    Par_code_screen.status_bar_text ~width:6 ~model:"kimi-k3-256k" ~mode:"plan"
      ~extras
  in
  Alcotest.(check string) "six columns still fit the mode" "plan" tiny;
  let two =
    Par_code_screen.status_bar_text ~width:4 ~model:"kimi-k3-256k" ~mode:"plan"
      ~extras
  in
  Alcotest.(check string) "four columns fall back to one letter" "p" two;
  let sixteen =
    Par_code_screen.status_bar_text ~width:16 ~model:"kimi-k3-256k"
      ~mode:"build" ~extras
  in
  Alcotest.(check bool) "no dangling separator" true
    (not (String.ends_with ~suffix:" │" sixteen)
     && not (String.starts_with ~prefix:"│" sixteen));
  Alcotest.(check bool) "model is ellipsized" true
    (String.contains sixteen '\xe2')

let narrow_search_line () =
  let wide =
    Par_code_screen.search_line ~width:40 ~query:"he" ~current:"/help"
  in
  Alcotest.(check bool) "wide shows the label" true
    (String.starts_with ~prefix:" (reverse-i-search)" wide);
  let medium =
    Par_code_screen.search_line ~width:14 ~query:"he" ~current:"/help"
  in
  Alcotest.(check bool) "medium keeps query and match" true
    (String.contains medium 'h'
     && String.ends_with ~suffix:"/help" medium);
  let narrow =
    Par_code_screen.search_line ~width:8 ~query:"he" ~current:"/help"
  in
  Alcotest.(check bool) "narrow keeps the query" true
    (String.contains narrow 'h');
  Alcotest.(check bool) "narrow truncates the match's head" true
    (String.starts_with ~prefix:"\xe2\x80\xa6"
       (List.nth (String.split_on_char ' ' narrow) 2))

let tiny_layout_keeps_status () =
  let heights height =
    let h, c, q, m, b =
      Par_code_screen.layout_heights ~height ~input_h:1
        ~header_wanted:true ~composer_wanted:true ~menu_wanted:6
        ~queue_wanted:3
    in
    [ h; c; q; m; b ]
  in
  Alcotest.(check (list int)) "three rows: input, rule, status" [ 0; 0; 0; 0; 0 ]
    (heights 3);
  Alcotest.(check (list int)) "two rows: input and status" [ 0; 0; 0; 0; 0 ]
    (heights 2);
  Alcotest.(check bool) "three rows show a status bar" true
    (Par_code_screen.status_row_visible ~height:3);
  Alcotest.(check bool) "two rows show a rule" false
    (Par_code_screen.rule_row_visible ~height:2);
  Alcotest.(check (list int)) "four rows keep one body row" [ 0; 0; 0; 0; 1 ]
    (heights 4)

let click_needs_movement () =
  Alcotest.(check string) "a tap stays a click" "click"
    (match Par_code_screen.mouse_release ~selecting:true ~moved:false with
     | `Click -> "click" | `Copy -> "copy" | `None -> "none");
  Alcotest.(check string) "a drag copies" "copy"
    (match Par_code_screen.mouse_release ~selecting:true ~moved:true with
     | `Click -> "click" | `Copy -> "copy" | `None -> "none");
  Alcotest.(check string) "a scroll drag does nothing on release" "none"
    (match Par_code_screen.mouse_release ~selecting:false ~moved:true with
     | `Click -> "click" | `Copy -> "copy" | `None -> "none");
  Alcotest.(check string) "a plain press is a click" "click"
    (match Par_code_screen.mouse_release ~selecting:false ~moved:false with
     | `Click -> "click" | `Copy -> "copy" | `None -> "none")

let picker_footer_shrinks () =  Alcotest.(check bool) "full legend at 80 columns" true
    (Par_code_text.text_width (Par_code_screen.picker_footer ~inner_w:78) <= 78);
  Alcotest.(check bool) "short legend at 40 columns" true
    (Par_code_text.text_width (Par_code_screen.picker_footer ~inner_w:38) <= 38);
  Alcotest.(check string) "the narrow legend is the short one" "  Enter · Esc"
    (Par_code_screen.picker_footer ~inner_w:14)

let picker_title_fits_the_box () =
  let fits s = Par_code_text.text_width s <= 18 in
  let command =
    Par_code_screen.picker_title ~title:"Command" ~query:"" ~too_small:true
      ~inner_w:18
  in
  Alcotest.(check bool) "command title fits sixteen columns" true (fits command);
  Alcotest.(check bool) "no half word before the border" true
    (String.ends_with ~suffix:"small" command
     || String.ends_with ~suffix:"tiny" command);
  let model =
    Par_code_screen.picker_title ~title:"Model" ~query:"" ~too_small:true
      ~inner_w:18
  in
  Alcotest.(check string) "model keeps the full warning" " Model · too small"
    model;
  let filtered =
    Par_code_screen.picker_title ~title:"Model" ~query:"a-very-long-filter"
      ~too_small:false ~inner_w:18
  in
  Alcotest.(check bool) "a long filter falls back to the title" true
    (Par_code_text.text_width filtered <= 18)

let command_lines_are_recognized () =
  Alcotest.(check bool) "known command" true
    (Par_code_screen.is_command_line "/model");
  Alcotest.(check bool) "command with an argument" true
    (Par_code_screen.is_command_line "  /model  x");
  Alcotest.(check bool) "plain text" false
    (Par_code_screen.is_command_line "hello");
  Alcotest.(check bool) "unknown slash text" false
    (Par_code_screen.is_command_line "/not-a-command")

let file_scan_is_bounded_and_resumable () =
  let old = Sys.getcwd () in
  let dir = Filename.temp_file "par-scan" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  let rec rm_rf p =
    if Sys.file_exists p then
      if Sys.is_directory p then begin
        Array.iter (fun e -> rm_rf (Filename.concat p e)) (Sys.readdir p);
        Unix.rmdir p
      end else Sys.remove p
  in
  Fun.protect
    ~finally:(fun () -> Sys.chdir old; rm_rf dir)
    (fun () ->
       Sys.chdir dir;
       let write p s =
         let oc = open_out p in
         output_string oc s;
         close_out oc
       in
       write "a.txt" "";
       write ".env" "";
       Unix.mkdir "sub" 0o700;
       write "sub/b.txt" "";
       Unix.mkdir "_build" 0o700;
       write "_build/x.txt" "";
       let st = Par_code_screen.start_file_scan () in
       let rec loop n =
         let files, done_ =
           Par_code_screen.step_file_scan st ~budget:1
         in
         if done_ then files
         else if n > 1000 then Alcotest.fail "scan did not finish"
         else loop (n + 1)
       in
       let files = loop 0 in
       Alcotest.(check bool) "regular file" true (List.mem "a.txt" files);
       Alcotest.(check bool) "dotfile included" true (List.mem ".env" files);
       Alcotest.(check bool) "nested file" true (List.mem "sub/b.txt" files);
       Alcotest.(check bool) "build skipped" false
         (List.mem "_build/x.txt" files))

let key_sequence_edits_and_restores_draft () =
  let t = Par_code_screen.create_headless ~width:80 ~height:24 in
  Fun.protect
    ~finally:(fun () -> Par_code_screen.close t)
    (fun () ->
       Par_code_screen.set_turn_active t true;
       let key (k : Notty.Unescape.key) =
         Par_code_screen.handle_key t ~page:10 k
       in
       key (`ASCII 'a', []);
       key (`ASCII 'b', []);
       key (`Arrow `Left, []);
       key (`Backspace, []);
       Alcotest.(check string) "backspace removes the grapheme before the cursor"
         "b" (fst (Par_code_screen.composer_state t));
       Alcotest.(check int) "cursor follows" 0
         (snd (Par_code_screen.composer_state t));
       Par_code_screen.set_composer_state t ~input:"x" ~cursor:1;
       key (`Enter, [ `Meta ]);
       Alcotest.(check string) "Alt+Enter inserts a newline during a turn"
         "x\n" (fst (Par_code_screen.composer_state t));
       let path = Filename.temp_file "par-history" "" in
       let oc = open_out path in
       output_string oc (Par_code_screen.render_history_file [ "older"; "newer" ]);
       close_out oc;
       Par_code_screen.load_history t ~path;
       Sys.remove path;
       Par_code_screen.set_composer_state t ~input:"draft" ~cursor:5;
       key (`Arrow `Up, []);
       Alcotest.(check string) "Up enters history" "newer"
         (fst (Par_code_screen.composer_state t));
       key (`Arrow `Down, []);
       Alcotest.(check string) "Down restores the draft" "draft"
         (fst (Par_code_screen.composer_state t)))

let () =
  Alcotest.run "par_screen"
    [ ( "fold",
        [ Alcotest.test_case "short_block_is_shown_whole" `Quick
            short_block_is_shown_whole
        ; Alcotest.test_case "long_block_keeps_head_and_tail" `Quick
            long_block_keeps_head_and_tail
        ; Alcotest.test_case "fold_adds_up" `Quick fold_adds_up
        ; Alcotest.test_case "tool_summary_counts_by_kind" `Quick
            tool_summary_counts_by_kind
        ; Alcotest.test_case "doom_warning_waits_for_parallel_tools" `Quick
            doom_warning_waits_for_parallel_tools
        ; Alcotest.test_case "notification_queue_drains_after_streamed_text" `Quick
            notification_queue_drains_after_streamed_text
        ; Alcotest.test_case "verbosity_fold_plan" `Quick verbosity_fold_plan
        ; Alcotest.test_case "paste_chips_expand" `Quick paste_chips_expand
        ; Alcotest.test_case "picker_filter_matches" `Quick
            picker_filter_matches
        ] )
    ; ( "wrap",
        [ Alcotest.test_case "wide_chars_break_at_the_column_limit" `Quick
            wide_chars_break_at_the_column_limit
        ; Alcotest.test_case "ascii_wraps_without_losing_characters" `Quick
            ascii_wraps_without_losing_characters
        ; Alcotest.test_case "text_that_fits_stays_one_line" `Quick
            text_that_fits_stays_one_line
        ; Alcotest.test_case "words_wrap_at_boundaries" `Quick
            words_wrap_at_boundaries
        ; Alcotest.test_case "long_word_still_hard_splits" `Quick
            long_word_still_hard_splits
        ; Alcotest.test_case "list_continuation_is_indented_under_text" `Quick
            list_continuation_is_indented_under_text
        ; Alcotest.test_case "bullet_continuation_is_indented_under_text" `Quick
            bullet_continuation_is_indented_under_text
        ; Alcotest.test_case "prose_continuation_has_no_hang" `Quick
            prose_continuation_has_no_hang
        ; Alcotest.test_case "long_token_fills_the_current_row" `Quick
            long_token_fills_the_current_row
        ; Alcotest.test_case "punctuation_does_not_open_a_row" `Quick
            punctuation_does_not_open_a_row
        ; Alcotest.test_case "cjk_run_fills_the_remaining_space" `Quick
            cjk_run_fills_the_remaining_space
        ; Alcotest.test_case "latin_word_moves_whole" `Quick
            latin_word_moves_whole
        ; Alcotest.test_case "ascii_led_token_moves_whole" `Quick
            ascii_led_token_moves_whole
        ; Alcotest.test_case "styled_list_row_keeps_marker_space" `Quick
            styled_list_row_keeps_marker_space
        ] )
    ; ( "mouse",
        [ Alcotest.test_case "tail_is_dropped" `Quick mouse_tail_is_dropped
        ; Alcotest.test_case "events_describe" `Quick mouse_events_describe
        ; Alcotest.test_case "drag_mode" `Quick drag_mode_decides_selection
        ] )
    ; ( "composer",
        [ Alcotest.test_case "cursor_split_keeps_cjk" `Quick
            cursor_split_keeps_cjk
        ; Alcotest.test_case "scrolls_long_line" `Quick
            composer_scrolls_long_line
        ; Alcotest.test_case "cursor_tracks_cjk" `Quick
            composer_cursor_tracks_cjk
        ; Alcotest.test_case "cursor_clamps" `Quick composer_cursor_clamps
        ; Alcotest.test_case "cursor_scrolls" `Quick composer_cursor_scrolls
        ; Alcotest.test_case "paste_normalization" `Quick
            paste_normalization
        ; Alcotest.test_case "notty_text_is_sanitized" `Quick
            notty_text_is_sanitized
        ; Alcotest.test_case "narrow_layout_budget" `Quick
            narrow_layout_budget ] )
    ; ( "status_hint",
        [ Alcotest.test_case "modal" `Quick test_hint_modal
        ; Alcotest.test_case "running" `Quick test_hint_running
        ; Alcotest.test_case "queue" `Quick test_hint_queue
        ; Alcotest.test_case "idle" `Quick test_hint_idle
        ; Alcotest.test_case "not_interruptible" `Quick
            test_hint_not_interruptible
        ] )
    ; ( "modal",
        [ Alcotest.test_case "enter_denies" `Quick modal_enter_denies
        ; Alcotest.test_case "scroll_clamps" `Quick modal_scroll_clamps
        ; Alcotest.test_case "box_capacity" `Quick modal_box_capacity
        ; Alcotest.test_case "long_hint_keeps_enter" `Quick
            modal_long_hint_keeps_enter
        ; Alcotest.test_case "capped_split" `Quick
            capped_split_reserves_a_marker
        ; Alcotest.test_case "copy_strips_code_decoration" `Quick
            copy_strips_code_decoration
        ; Alcotest.test_case "blank_gap_row_exists" `Quick blank_gap_row_exists
        ] )
    ; ( "narrow",
        [ Alcotest.test_case "status_bar" `Quick narrow_status_bar
        ; Alcotest.test_case "search_line" `Quick narrow_search_line
        ; Alcotest.test_case "tiny_layout" `Quick tiny_layout_keeps_status
        ; Alcotest.test_case "mouse_release" `Quick click_needs_movement
        ; Alcotest.test_case "picker_footer" `Quick picker_footer_shrinks
        ; Alcotest.test_case "picker_title" `Quick picker_title_fits_the_box
        ; Alcotest.test_case "command_lines" `Quick command_lines_are_recognized
        ] )
    ; ( "history",
        [ Alcotest.test_case "navigation_steps" `Quick history_navigation_steps
        ; Alcotest.test_case "multiline_cursor_moves" `Quick
            multiline_cursor_moves_between_lines
        ; Alcotest.test_case "file_is_reversible" `Quick
            history_file_is_reversible
        ] )
    ; ( "scroll",
        [ Alcotest.test_case "anchor_keeps_top_line" `Quick
            test_scroll_anchor
        ] )
    ; ( "file_scan",
        [ Alcotest.test_case "bounded_and_resumable" `Quick
            file_scan_is_bounded_and_resumable
        ] )
    ; ( "key_sequence",
        [ Alcotest.test_case "edit_and_history" `Quick
            key_sequence_edits_and_restores_draft
        ] ) ]
