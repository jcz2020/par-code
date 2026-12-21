(* test_par_code_ui.ml — Tests for par_code_ui primitives, composition,
   dimensions, style construction, backend, and layout. *)

open Par_code_ui

(* ── In-frame modal wiring ─────────────────────────────────────────── *)

let modal_receives_the_question () =
  let seen = ref None in
  set_modal_hook
    (Some
       (fun ~title ~body ~options ->
          seen := Some (title, body, options);
          Some "a"));
  let answer =
    prompt_permission ~command:"touch /tmp/x" ~reason:"policy says ask"
      ~always_pattern:"touch *" ()
  in
  set_modal_hook None;
  Alcotest.(check (option string)) "answer comes from the modal" (Some "a") answer;
  match !seen with
  | None -> Alcotest.fail "modal was never asked"
  | Some (title, body, options) ->
    Alcotest.(check string) "title" "Command approval" title;
    Alcotest.(check int) "body has rows" 3 (List.length body);
    Alcotest.(check int) "options" 3 (List.length options);
    Alcotest.(check (list string)) "keys" [ "y"; "a"; "n" ]
      (List.map fst options)

let modal_absent_falls_back () =
  set_modal_hook None;
  (* No tty in the test harness: the fallback returns None rather than raising. *)
  let answer =
    prompt_permission ~command:"touch /tmp/x" ~reason:"r" ~always_pattern:"p" ()
  in
  Alcotest.(check (option string)) "fallback is a clean None" None answer

(* ── ANSI bridge: streamed markdown must reach the screen ────────── *)

let contains hay needle =
  let hn = String.length hay and nn = String.length needle in
  let rec go i =
    if i + nn > hn then false
    else if String.sub hay i nn = needle then true
    else go (i + 1)
  in
  go 0

let ansi_styles_map_to_runs () =
  let img = of_ansi "\027[1m\027[36mHeading\027[0m\nplain" in
  match lines img with
  | [ [ (t1, s1) ]; [ (t2, s2) ] ] ->
    Alcotest.(check string) "heading text" "Heading" t1;
    Alcotest.(check bool) "bold on" true s1.bold;
    Alcotest.(check bool) "cyan fg" true (s1.fg = Some Cyan);
    Alcotest.(check string) "plain text" "plain" t2;
    Alcotest.(check bool) "bold off after reset" false s2.bold
  | _ -> Alcotest.fail "unexpected run layout from of_ansi"

let streamed_text_reaches_the_sink () =
  let got = ref [] in
  let b = create_screen_backend ~sink:(fun img -> got := !got @ [ img ]) in
  render_llm_chunk b (Par.Types.Text_delta { text = "hello **world**\n" });
  flush_markdown b;
  let text =
    List.concat_map
      (fun img ->
         lines img |> List.map (fun l -> l |> List.map fst |> String.concat ""))
      !got
    |> String.concat ""
  in
  Alcotest.(check bool) "streamed text reaches the sink" true (contains text "hello");
  Alcotest.(check bool) "marks are stripped, words kept" true
    (contains text "world" && not (contains text "**"))

(* v0.18: a reasoning stream becomes one title line instead of being dropped. *)
let thinking_title_takes_the_first_meaningful_line () =
  Alcotest.(check string) "markers stripped" "Fix the parser"
    (thinking_title "**Fix the parser**\nsecond line");
  Alcotest.(check string) "blank lines skipped" "Plan the work"
    (thinking_title "\n\n# Plan the work\nmore");
  Alcotest.(check string) "empty stays empty" "" (thinking_title "\n  \n");
  Alcotest.(check string) "cjk cut on a boundary" "中文…"
    (thinking_title ~max_bytes:6 "中文标题很长")

(* v0.18.6: the reasoning stream feeds the busy line. *)
let thinking_updates_busy_activity () =
  let seen = ref [] in
  set_thinking_hook (Some (fun s -> seen := !seen @ [ s ]));
  let b = create_screen_backend ~sink:(fun _ -> ()) in
  render_llm_chunk b
    (Par.Types.Reasoning_delta { text = "We need to check the config" });
  Alcotest.(check (list string)) "activity while thinking"
    [ "thinking \xc2\xb7 We need to check the config" ] !seen;
  render_llm_chunk b (Par.Types.Text_delta { text = "done\n" });
  Alcotest.(check (option string)) "cleared when text starts" (Some "")
    (List.nth_opt !seen (List.length !seen - 1));
  set_thinking_hook None

let reasoning_renders_one_title_line () =
  let got = ref [] in
  let b = create_screen_backend ~sink:(fun img -> got := !got @ [ img ]) in
  render_llm_chunk b
    (Par.Types.Reasoning_delta { text = "We need to check the config\nand then" });
  flush_markdown b;
  let flat =
    !got
    |> List.concat_map (fun img ->
        lines img |> List.map (fun l -> l |> List.map fst |> String.concat ""))
    |> String.concat ""
  in
  Alcotest.(check bool) "title shown" true (contains flat "✻ We need to check the config");
  Alcotest.(check bool) "only the first line" false (contains flat "and then");
  Alcotest.(check bool) "bare thinking label gone" false (contains flat "✻ thinking")

(* v0.20.1: DeepSeek-style gateways interleave `reasoning_content: ""` with
   content deltas (and may send late reasoning fragments). One answer must
   still produce exactly one ✻ summary line. *)
let interleaved_empty_reasoning_keeps_one_line () =
  let got = ref [] in
  let b = create_screen_backend ~sink:(fun img -> got := !got @ [ img ]) in
  render_llm_chunk b (Par.Types.Reasoning_delta { text = "用户说了你好，应简短回应" });
  render_llm_chunk b (Par.Types.Text_delta { text = "你好" });
  for _ = 1 to 5 do
    render_llm_chunk b (Par.Types.Reasoning_delta { text = "" });
    render_llm_chunk b (Par.Types.Text_delta { text = "！" })
  done;
  render_llm_chunk b (Par.Types.Reasoning_delta { text = "late thought" });
  flush_markdown b;
  let flat =
    !got
    |> List.concat_map (fun img ->
        lines img |> List.map (fun l -> l |> List.map fst |> String.concat ""))
    |> String.concat ""
  in
  let count needle =
    let n = String.length needle in
    let rec go i acc =
      if i + n > String.length flat then acc
      else if String.sub flat i n = needle then go (i + n) (acc + 1)
      else go (i + 1) acc
    in
    go 0 0
  in
  Alcotest.(check int) "one thinking summary" 1 (count "✻");
  Alcotest.(check bool) "title is the reasoning head" true
    (contains flat "✻ 用户说了你好");
  Alcotest.(check bool) "no empty thinking line" false (contains flat "✻ thinking");
  Alcotest.(check bool) "late reasoning not rendered" false
    (contains flat "late thought")


(* ── Composition laws ──────────────────────────────────────────────── *)

let left_id_hcat () =
  let x = text "hello" in
  Alcotest.(check int) "width" (width x) (width (empty <|> x));
  Alcotest.(check int) "height" (height x) (height (empty <|> x))

let right_id_hcat () =
  let x = text "hello" in
  Alcotest.(check int) "width" (width x) (width (x <|> empty));
  Alcotest.(check int) "height" (height x) (height (x <|> empty))

let left_id_vcat () =
  let x = text "hello" in
  Alcotest.(check int) "width" (width x) (width (empty <-> x));
  Alcotest.(check int) "height" (height x) (height (empty <-> x))

let right_id_vcat () =
  let x = text "hello" in
  Alcotest.(check int) "width" (width x) (width (x <-> empty));
  Alcotest.(check int) "height" (height x) (height (x <-> empty))

let associativity_hcat () =
  let a = text "ab" in
  let b = text "cd" in
  let c = text "ef" in
  let lhs = (a <|> b) <|> c in
  let rhs = a <|> (b <|> c) in
  Alcotest.(check int) "width" (width lhs) (width rhs);
  Alcotest.(check int) "height" (height lhs) (height rhs)

let vcat_empty () =
  let result = vcat [] in
  Alcotest.(check int) "width" 0 (width result);
  Alcotest.(check int) "height" 0 (height result)

let hcat_empty () =
  let result = hcat [] in
  Alcotest.(check int) "width" 0 (width result);
  Alcotest.(check int) "height" 0 (height result)

(* ── Dimensions ─────────────────────────────────────────────────────── *)

let width_text () =
  Alcotest.(check int) "width of hello" 5 (width (text "hello"))

let height_text () =
  Alcotest.(check int) "height of hello" 1 (height (text "hello"))

let width_vcat () =
  let x = text "hello" <-> text "world" in
  Alcotest.(check int) "width of stacked" 5 (width x)

let height_vcat () =
  let x = text "hello" <-> text "world" in
  Alcotest.(check int) "height of stacked" 2 (height x)

let width_hcat () =
  let x = text "hello" <|> text "world" in
  Alcotest.(check int) "width of hcat" 10 (width x);
  Alcotest.(check int) "height of hcat" 1 (height x)

let width_different_heights () =
  (* Vertical: shorter image padded; width = max *)
  let a = text "ab" <-> text "cdef" in
  Alcotest.(check int) "width" 4 (width a);
  Alcotest.(check int) "height" 2 (height a)

(* ── textf ──────────────────────────────────────────────────────────── *)

let textf_basic () =
  let img = textf "num=%d" 42 in
  Alcotest.(check int) "width" 6 (width img);
  Alcotest.(check int) "height" 1 (height img)

(* ── Style construction ─────────────────────────────────────────────── *)

let style_fg_bold () =
  let s = style ~fg:Red ~bold:true () in
  (match s.fg with
   | Some Red -> ()
   | _ -> Alcotest.fail "fg should be Red");
  Alcotest.(check bool) "bold" true s.bold;
  Alcotest.(check bool) "italic" false s.italic

let style_bg_italic () =
  let s = style ~bg:Green ~italic:true () in
  (match s.bg with
   | Some Green -> ()
   | _ -> Alcotest.fail "bg should be Green");
  Alcotest.(check bool) "italic" true s.italic;
  Alcotest.(check bool) "bold" false s.bold

let style_dim_reverse () =
  let s = style ~dim:true ~reverse:true () in
  Alcotest.(check bool) "dim" true s.dim;
  Alcotest.(check bool) "reverse" true s.reverse;
  Alcotest.(check bool) "underline" false s.underline

let style_bright_color () =
  let s = style ~fg:(Bright Red) () in
  match s.fg with
  | Some (Bright Red) -> ()
  | _ -> Alcotest.fail "fg should be Bright Red"

let style_palette_color () =
  let s = style ~fg:(Palette 200) () in
  match s.fg with
  | Some (Palette n) -> Alcotest.(check int) "palette" 200 n
  | _ -> Alcotest.fail "fg should be Palette 200"

let style_rgb_color () =
  let s = style ~fg:(Rgb (255, 0, 0)) () in
  match s.fg with
  | Some (Rgb (r, g, b)) ->
    Alcotest.(check int) "r" 255 r;
    Alcotest.(check int) "g" 0 g;
    Alcotest.(check int) "b" 0 b
  | _ -> Alcotest.fail "fg should be Rgb"

let no_style_defaults () =
  let s = no_style in
  Alcotest.(check bool) "fg is None" true (s.fg = None);
  Alcotest.(check bool) "bg is None" true (s.bg = None);
  Alcotest.(check bool) "bold" false s.bold;
  Alcotest.(check bool) "italic" false s.italic;
  Alcotest.(check bool) "underline" false s.underline;
  Alcotest.(check bool) "dim" false s.dim;
  Alcotest.(check bool) "reverse" false s.reverse

(* ── Backend ────────────────────────────────────────────────────────── *)

let backend_create () =
  let _b = create_backend () in ()

let backend_supports_color () =
  let b = create_backend () in
  let _ = supports_color b in ()

let backend_get_size () =
  let b = create_backend () in
  let (cols, rows) = get_size b in
  Alcotest.(check bool) "cols > 0" true (cols > 0);
  Alcotest.(check bool) "rows > 0" true (rows > 0)

let backend_close () =
  let b = create_backend () in
  close b

(* ── Layout ─────────────────────────────────────────────────────────── *)

let hpad_width () =
  let img = hpad 2 3 (text "hi") in
  Alcotest.(check int) "padded width" 7 (width img)

let hpad_height () =
  let img = hpad 2 3 (text "hi") in
  Alcotest.(check int) "height unchanged" 1 (height img)

let vpad_height () =
  let img = vpad 1 0 (text "hi") in
  Alcotest.(check int) "padded height" 2 (height img)

let vpad_width () =
  let img = vpad 1 0 (text "hi") in
  Alcotest.(check int) "width unchanged" 2 (width img)

let hsnap_left_width () =
  let img = hsnap ~align:`Left 10 (text "hi") in
  Alcotest.(check int) "snapped width" 10 (width img)

let hsnap_right_width () =
  let img = hsnap ~align:`Right 10 (text "hi") in
  Alcotest.(check int) "snapped width" 10 (width img)

let hsnap_center_width () =
  let img = hsnap ~align:`Center 10 (text "hi") in
  Alcotest.(check int) "snapped width" 10 (width img)

let hsnap_crop () =
  let img = hsnap ~align:`Left 3 (text "abcdef") in
  Alcotest.(check int) "cropped width" 3 (width img)

let vsnap_top_height () =
  let img = vsnap ~align:`Top 3 (text "hi") in
  Alcotest.(check int) "snapped height" 3 (height img)

let vsnap_crop () =
  let img = text "line1" <-> text "line2" <-> text "line3" in
  let cropped = vsnap ~align:`Top 2 img in
  Alcotest.(check int) "cropped height" 2 (height cropped)

(* ── Empty text ─────────────────────────────────────────────────────── *)

let text_empty_string () =
  let img = text "" in
  Alcotest.(check int) "width" 0 (width img);
  Alcotest.(check int) "height" 0 (height img)

(* ── Streaming think-tag strip ─────────────────────────────────────── *)

let think_strip_complete () =
  let buf = Buffer.create 256 in
  let result = strip_think_streaming buf "<think>hidden</think>visible" in
  Alcotest.(check string) "renders visible" "visible" result;
  Alcotest.(check string) "buffer empty" "" (Buffer.contents buf)

let think_streaming_across_chunks () =
  let buf = Buffer.create 256 in
  let r1 = strip_think_streaming buf "<think>hi" in
  Alcotest.(check string) "chunk1 held" "" r1;
  let r2 = strip_think_streaming buf "dden</think>" in
  Alcotest.(check string) "chunk2 empty" "" r2;
  let r3 = strip_think_streaming buf "real text" in
  Alcotest.(check string) "chunk3 renders" "real text" r3;
  Alcotest.(check string) "buffer empty" "" (Buffer.contents buf)

let think_partial_tag_held_back () =
  let buf = Buffer.create 256 in
  let r1 = strip_think_streaming buf "<t" in
  Alcotest.(check string) "partial held" "" r1;
  Alcotest.(check string) "buf has <t" "<t" (Buffer.contents buf);
  let r2 = strip_think_streaming buf "ext" in
  Alcotest.(check string) "renders <text" "<text" r2;
  Alcotest.(check string) "buffer empty" "" (Buffer.contents buf)

let reasoning_tag_stripped () =
  let buf = Buffer.create 256 in
  let result = strip_think_streaming buf "<reasoning>hidden</reasoning>visible" in
  Alcotest.(check string) "renders visible" "visible" result;
  Alcotest.(check string) "buffer empty" "" (Buffer.contents buf)

let no_think_tag_passthrough () =
  let buf = Buffer.create 256 in
  let result = strip_think_streaming buf "hello world" in
  Alcotest.(check string) "passthrough" "hello world" result;
  Alcotest.(check string) "buffer empty" "" (Buffer.contents buf)

let think_unclosed_at_flush () =
  let buf = Buffer.create 256 in
  let r1 = strip_think_streaming buf "<think>partial" in
  Alcotest.(check string) "held back" "" r1;
  Alcotest.(check string) "leftover" "<think>partial" (Buffer.contents buf)

(* Verify flush_markdown discards (not renders) unclosed <think> content.
   This tests the flush path — separate from strip_think_streaming buffer logic. *)
let think_unclosed_discarded_by_flush () =
  let buf = Buffer.create 256 in
  let _ = strip_think_streaming buf "<think>secret reasoning" in
  (* Buffer now holds "<think>secret reasoning".
     Simulate flush: strip complete tags, then find_unclosed should
     truncate at "<think>" → safe portion is "" → discarded. *)
  let leftover = Buffer.contents buf in
  let stripped = Par.Json_extract.strip_think_tags leftover in
  let len = String.length stripped in
  let rec find_unclosed pos =
    if pos >= len then stripped
    else if stripped.[pos] = '<' then begin
      let r = len - pos in
      if (r >= 7 && String.sub stripped pos 7 = "<think>")
         || (r >= 11 && String.sub stripped pos 11 = "<reasoning>")
      then String.sub stripped 0 pos
      else find_unclosed (pos + 1)
    end
    else find_unclosed (pos + 1)
  in
  let safe = find_unclosed 0 in
  Alcotest.(check string) "unclosed think discarded" "" safe;
  Alcotest.(check bool) "no secret leaked" false
    (String.contains safe 's')

let think_opening_tag_held () =
  let buf = Buffer.create 256 in
  let r1 = strip_think_streaming buf "<think>" in
  Alcotest.(check string) "full open tag held" "" r1;
  Alcotest.(check string) "buf has tag" "<think>" (Buffer.contents buf);
  let r2 = strip_think_streaming buf "hidden</think>show" in
  Alcotest.(check string) "after close renders" "show" r2;
  Alcotest.(check string) "buffer empty" "" (Buffer.contents buf)

let reasoning_streaming_across_chunks () =
  let buf = Buffer.create 256 in
  let r1 = strip_think_streaming buf "<reasoning>hi" in
  Alcotest.(check string) "chunk1 held" "" r1;
  let r2 = strip_think_streaming buf "dden</reasoning>real" in
  Alcotest.(check string) "chunk2 renders" "real" r2;
  Alcotest.(check string) "buffer empty" "" (Buffer.contents buf)

(* ── Render edge cases ─────────────────────────────────────────────── *)

let with_backend_output f =
  (* Force plain output regardless of the terminal running the test. *)
  Unix.putenv "NO_COLOR" "1";
  let path = Filename.temp_file "test_par_ui" ".out" in
  let oc = open_out path in
  let b = create_backend_out oc in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> f b);
  let ic = open_in_bin path in
  let n = in_channel_length ic in
  let s = really_input_string ic n in
  close_in ic;
  Sys.remove path;
  s

let help_lists_each_command_once () =
  let out = with_backend_output (fun b -> render_help b) in
  let lines = String.split_on_char '\n' out in
  let starts_with p s =
    String.length s >= String.length p
    && String.sub s 0 (String.length p) = p
  in
  let command_line cmd =
    List.filter
      (fun l ->
         let t = String.trim l in
         t = cmd
         || (starts_with cmd t
             && String.length t > String.length cmd
             && t.[String.length cmd] = ' '))
      lines
  in
  let names = List.concat_map snd command_groups in
  List.iter
    (fun cmd ->
       Alcotest.(check int) ("listed once: " ^ cmd) 1
         (List.length (command_line cmd)))
    names;
  (* No command is lost from the flat table, and none is listed twice. *)
  Alcotest.(check int) "no duplicate group entries" (List.length names)
    (List.length (List.sort_uniq compare names));
  List.iter
    (fun header ->
       Alcotest.(check bool) ("section " ^ header) true
         (starts_with header
            (List.find_opt (fun l -> String.trim l = header) lines
             |> Option.value ~default:"")))
    [ "Session"; "Work"; "Continuity"; "Skills & tools"; "Workspace";
      "Help"; "Input"; "While a turn runs"; "Transcript" ];
  Alcotest.(check bool) "sections are separated by blank lines" true
    (let rows = List.map String.trim lines in
     let blanks = List.length (List.filter (( = ) "") rows) in
     blanks >= 8);
  Alcotest.(check bool) "never two blank lines in a row" true
    (let rec scan = function
       | a :: b :: rest ->
         not (a = "" && b = "") && scan (b :: rest)
       | _ -> true
     in
     scan (List.map String.trim lines));
  Alcotest.(check bool) "mentions keys" true
    (let h = "Alt+Enter" in
     let rec find i = i + String.length h <= String.length out
                      && (String.sub out i (String.length h) = h || find (i + 1)) in
     find 0)

let render_table_is_single_spaced () =
  let out = with_backend_output (fun b ->
    render_table b ~headers:["A"; "B"] ~rows:[["1"; "2"]; ["3"; "4"]]) in
  Alcotest.(check string) "one newline per row"
    "A  B\n-  -\n1  2\n3  4\n" out

let tool_call_starts_on_a_fresh_line () =
  let out = with_backend_output (fun b ->
    render_llm_chunk b (Par.Types.Text_delta { text = "now." });
    render_llm_chunk b
      (Par.Types.Tool_call_start { tool_call_id = "call-1"; name = "bash" })) in
  (* v0.15.4: the streamed start no longer draws a row of its own — Tool_invoked
     draws it with the arguments — but it still commits the buffered text. *)
  Alcotest.(check string) "buffered text is flushed, no tool row drawn"
    "now.\n" out

let tool_call_draws_one_row () =
  let drawn = ref 0 and replaced = ref [] in
  let details = ref [] in
  let id1 = Par.Types.Task_id.create () in
  let id2 = Par.Types.Task_id.create () in
  ignore (with_backend_output (fun b ->
    set_tool_hooks
      ~line:(fun _ _ _ -> incr drawn)
      ~replace:(fun key _ detail ->
        replaced := key :: !replaced;
        details := detail :: !details)
      ~flush:(fun () -> ());
    render_llm_chunk b
      (Par.Types.Tool_call_start { tool_call_id = "call-1"; name = "web_search" });
    (* Two parallel calls: each result must name its own call, not "the last
       row on screen". *)
    render_tool_event b
      (Par.Types.Tool_invoked { task_id = id1; tool_name = "web_search"; tool_call_id = None });
    render_tool_event b
      (Par.Types.Tool_invoked { task_id = id2; tool_name = "web_search"; tool_call_id = None });
    render_tool_event b
      (Par.Types.Tool_completed
         { task_id = id1; tool_name = "web_search"; tool_call_id = None;
           duration_ms = 12.0; result_preview = Some "ok" });
    (* Leave no hooks behind: the suite runs in one process. *)
    set_tool_hooks ~line:(fun _ _ _ -> ()) ~replace:(fun _ _ _ -> ())
      ~flush:(fun () -> ())));
  Alcotest.(check int) "each call draws one start row" 2 !drawn;
  Alcotest.(check (list string)) "the result replaces its own row"
    [ Par.Types.Task_id.to_string id1 ] !replaced;
  (* v0.18.1: the row carries the decoded excerpt for the expanded block. *)
  Alcotest.(check (list (option string))) "result excerpt passed to the row"
    [ Some "ok" ] !details

(* ── Test runner ─────────────────────────────────────────────────────── *)

let test_permission_lines () =
  let lines =
    Par_code_ui.permission_lines ~command:"rm -rf /tmp/x"
      ~reason:"outside project: /tmp/x" ~always_pattern:"rm *"
  in
  Alcotest.(check int) "three rows" 3 (List.length lines);
  let joined = String.concat "\n" lines in
  let has needle =
    try ignore (Str.search_forward (Str.regexp_string needle) joined 0); true
    with Not_found -> false
  in
  Alcotest.(check bool) "shows the command" true (has "rm -rf /tmp/x");
  Alcotest.(check bool) "shows the reason" true (has "outside project");
  Alcotest.(check bool) "shows the always pattern" true (has "rm *");
  Alcotest.(check bool) "deny is the default" true (has "[Enter] deny")

let finish_reason_notice_mapping () =
  let notice = Par_code_ui.finish_reason_notice in
  (match notice Par.Types.Max_tokens with
   | Some s ->
     Alcotest.(check bool) "max_tokens mentions truncation" true
       (contains s "truncated" && contains s "max_tokens")
   | None -> Alcotest.fail "max_tokens must warn");
  (match notice Par.Types.Content_filter with
   | Some s ->
     Alcotest.(check bool) "content filter names filter" true
       (contains s "content filter" && contains s "content_filter")
   | None -> Alcotest.fail "content_filter must warn");
  Alcotest.(check (option string)) "stop is clean" None (notice Par.Types.Stop);
  Alcotest.(check (option string)) "tool calls are clean" None
    (notice Par.Types.Tool_calls)

let notification_hook_queue_order () =
  Par_code_ui.install_notification_queue ();
  Par_code_ui.notify_notice "notice-one";
  Par_code_ui.notify_warning "warning-two";
  Par_code_ui.notify_error "error-three";
  Par_code_ui.notify_success "success-four";
  Par_code_ui.notify_event "[event] synthetic";
  Alcotest.(check int) "queued five" 5
    (Par_code_ui.pending_notification_count ());
  let seen = ref [] in
  let backend =
    Par_code_ui.create_screen_backend ~sink:(fun img ->
        let text =
          Par_code_ui.lines img
          |> List.map (fun runs -> String.concat "" (List.map fst runs))
          |> String.concat "\n"
        in
        seen := text :: !seen)
  in
  Par_code_ui.drain_notifications backend;
  let all = List.rev !seen |> String.concat "\n" in
  Alcotest.(check int) "drained" 0
    (Par_code_ui.pending_notification_count ());
  List.iter
    (fun needle ->
       Alcotest.(check bool) ("contains " ^ needle) true
         (contains all needle))
    [ "notice-one"; "warning-two"; "error-three"; "success-four";
      "[event] synthetic" ];
  let pos n =
    let rec go i =
      if i + String.length n > String.length all then -1
      else if String.sub all i (String.length n) = n then i
      else go (i + 1)
    in
    go 0
  in
  Alcotest.(check bool) "FIFO order" true
    (pos "notice-one" < pos "warning-two"
     && pos "warning-two" < pos "error-three"
     && pos "error-three" < pos "success-four"
     && pos "success-four" < pos "[event] synthetic");
  Par_code_ui.set_notification_hook None;
  Par_code_ui.clear_notification_queue ()

let notification_no_hook_falls_back_to_stdout () =
  Par_code_ui.set_notification_hook None;
  let tmp = Filename.temp_file "par_notify_stdout" ".txt" in
  let fd =
    Unix.openfile tmp [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600
  in
  let saved = Unix.dup Unix.stdout in
  Fun.protect
    ~finally:(fun () ->
      Unix.dup2 saved Unix.stdout;
      Unix.close saved;
      Unix.close fd;
      (try Sys.remove tmp with _ -> ()))
    (fun () ->
       Unix.dup2 fd Unix.stdout;
       Par_code_ui.notify_event "stdout-event-once";
       flush stdout;
       Unix.dup2 saved Unix.stdout;
       let text = In_channel.with_open_bin tmp In_channel.input_all in
       Alcotest.(check bool) "stdout received notice" true
         (contains text "stdout-event-once");
       let count = ref 0 in
       for i = 0 to String.length text - String.length "stdout-event-once" do
         if String.sub text i (String.length "stdout-event-once")
            = "stdout-event-once"
         then incr count
       done;
       Alcotest.(check int) "printed once" 1 !count)

let () =
  Alcotest.run "par_code_ui"
    [ "composition", [
        Alcotest.test_case "left_id_hcat" `Quick left_id_hcat;
        Alcotest.test_case "right_id_hcat" `Quick right_id_hcat;
        Alcotest.test_case "left_id_vcat" `Quick left_id_vcat;
        Alcotest.test_case "right_id_vcat" `Quick right_id_vcat;
        Alcotest.test_case "associativity" `Quick associativity_hcat;
        Alcotest.test_case "vcat_empty" `Quick vcat_empty;
        Alcotest.test_case "hcat_empty" `Quick hcat_empty;
      ];
      "permission", [
        Alcotest.test_case "prompt rows" `Quick test_permission_lines;
      ];
      "dimensions", [
        Alcotest.test_case "width_text" `Quick width_text;
        Alcotest.test_case "height_text" `Quick height_text;
        Alcotest.test_case "width_vcat" `Quick width_vcat;
        Alcotest.test_case "height_vcat" `Quick height_vcat;
        Alcotest.test_case "width_hcat" `Quick width_hcat;
        Alcotest.test_case "width_different_heights" `Quick width_different_heights;
      ];
      "textf", [
        Alcotest.test_case "basic" `Quick textf_basic;
      ];
      "style", [
        Alcotest.test_case "fg_bold" `Quick style_fg_bold;
        Alcotest.test_case "bg_italic" `Quick style_bg_italic;
        Alcotest.test_case "dim_reverse" `Quick style_dim_reverse;
        Alcotest.test_case "bright_color" `Quick style_bright_color;
        Alcotest.test_case "palette_color" `Quick style_palette_color;
        Alcotest.test_case "rgb_color" `Quick style_rgb_color;
        Alcotest.test_case "no_style" `Quick no_style_defaults;
      ];
      "backend", [
        Alcotest.test_case "create" `Quick backend_create;
        Alcotest.test_case "supports_color" `Quick backend_supports_color;
        Alcotest.test_case "get_size" `Quick backend_get_size;
        Alcotest.test_case "close" `Quick backend_close;
      ];
      "layout", [
        Alcotest.test_case "hpad_width" `Quick hpad_width;
        Alcotest.test_case "hpad_height" `Quick hpad_height;
        Alcotest.test_case "vpad_height" `Quick vpad_height;
        Alcotest.test_case "vpad_width" `Quick vpad_width;
        Alcotest.test_case "hsnap_left" `Quick hsnap_left_width;
        Alcotest.test_case "hsnap_right" `Quick hsnap_right_width;
        Alcotest.test_case "hsnap_center" `Quick hsnap_center_width;
        Alcotest.test_case "hsnap_crop" `Quick hsnap_crop;
        Alcotest.test_case "vsnap_top" `Quick vsnap_top_height;
        Alcotest.test_case "vsnap_crop" `Quick vsnap_crop;
      ];
      "empty", [
        Alcotest.test_case "text_empty_string" `Quick text_empty_string;
      ];
      "think_strip", [
        Alcotest.test_case "complete" `Quick think_strip_complete;
        Alcotest.test_case "streaming_across" `Quick think_streaming_across_chunks;
        Alcotest.test_case "partial_tag" `Quick think_partial_tag_held_back;
        Alcotest.test_case "reasoning_tag" `Quick reasoning_tag_stripped;
        Alcotest.test_case "passthrough" `Quick no_think_tag_passthrough;
        Alcotest.test_case "unclosed" `Quick think_unclosed_at_flush;
        Alcotest.test_case "unclosed_discarded" `Quick think_unclosed_discarded_by_flush;
        Alcotest.test_case "opening_tag_held" `Quick think_opening_tag_held;
        Alcotest.test_case "reasoning_streaming" `Quick reasoning_streaming_across_chunks;
      ];
      "render_edges", [
        Alcotest.test_case "table_single_spaced" `Quick render_table_is_single_spaced;
        Alcotest.test_case "tool_boundary_newline" `Quick tool_call_starts_on_a_fresh_line;
        Alcotest.test_case "tool_call_one_row" `Quick tool_call_draws_one_row;
        Alcotest.test_case "help_lists_each_command_once" `Quick
          help_lists_each_command_once;
      ];
      "modal", [
        Alcotest.test_case "receives_question" `Quick modal_receives_the_question;
        Alcotest.test_case "absent_falls_back" `Quick modal_absent_falls_back;
      ];
      "ansi", [
        Alcotest.test_case "styles_map_to_runs" `Quick ansi_styles_map_to_runs;
        Alcotest.test_case "streamed_text_reaches_sink" `Quick
          streamed_text_reaches_the_sink;
      ];
      "finish_reason", [
        Alcotest.test_case "notice mapping" `Quick
          finish_reason_notice_mapping;
      ];
      "notifications", [
        Alcotest.test_case "hook queue order" `Quick
          notification_hook_queue_order;
        Alcotest.test_case "no hook falls back to stdout" `Quick
          notification_no_hook_falls_back_to_stdout;
      ];
      "thinking", [
        Alcotest.test_case "first_meaningful_line" `Quick
          thinking_title_takes_the_first_meaningful_line;
        Alcotest.test_case "reasoning_renders_one_line" `Quick
          reasoning_renders_one_title_line;
        Alcotest.test_case "interleaved_empty_reasoning" `Quick
          interleaved_empty_reasoning_keeps_one_line;
        Alcotest.test_case "updates_busy_activity" `Quick
          thinking_updates_busy_activity;
      ];
    ]
