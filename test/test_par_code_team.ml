open Par_code_team
module D = Par_code_team_delivery
module L = Par_code_team_learning
module K = Par_code_team_catalog
module S = Par_code_snapshot
let ok = function Ok x -> x | Error msg -> Alcotest.fail msg
let yes msg value = Alcotest.(check bool) msg true value
let no msg value = Alcotest.(check bool) msg false value
let rejected msg result = yes msg (Result.is_error result)
let explorer = List.nth defaults 1

let roles () =
  yes "round trip" (ok (pack (pack_json standard)) = standard);
  List.iter (fun cap ->
    rejected cap (validate {explorer with id="custom";capabilities=[cap]}))
    ["verify";"write";"publish";"delegate";"bash"];
  rejected "reviewer cannot write" (validate {(List.nth defaults 3) with capabilities=["write"]});
  rejected "duplicate role" (pack (pack_json {standard with members=defaults @ [explorer]}));
  List.iter (fun (name, ids) ->
    let extra = List.map (fun id -> {explorer with id;name=id}) ids in
    let t = {standard with key=name;members=defaults @ extra} in
    yes name (ok (pack (pack_json t)) = t))
    ["software",["architect";"qa"]; "research",["analyst";"fact-checker"];
     "design",["product";"interaction"]]

let delegation () =
  let request id after = task ~id ~assignee:"developer" ~kind:"implementation"
      ~message:"same" ~after in
  let submit = request_task standard in
  let tasks = ok (submit [] ~from:"lead" (request "one" [])) in
  let tasks = ok (submit tasks ~from:"lead" (request "two" ["one"])) in
  rejected "self" (submit tasks ~from:"lead" (request "three" ["three"]));
  rejected "replace dependency" (submit tasks ~from:"lead" (request "one" ["two"]));
  rejected "unapproved dispatch" (submit tasks ~from:"explorer" (request "three" []));
  let review tasks author id = ok (request_review standard tasks ~author ~id ~message:"inspect") in
  let ts = review (review tasks "two" "r1") "one" "r2" in
  Alcotest.(check (list string)) "FIFO by request"
    ["one";"two";"r1";"r2"] (List.map (fun t -> field t "id") ts)

let reviews () =
  let review = valid_review ~artifact:"diff" ~revision:"1" ~author:"dev" ~outcome:Passed in
  no "self" (review ~reviewer:"dev" ~current:"1");
  no "stale" (review ~reviewer:"review" ~current:"2");
  yes "bound" (review ~reviewer:"review" ~current:"1");
  yes "one rework" (request_changes ~attempts:1);
  no "no loop" (request_changes ~attempts:2);
  yes "unknown blocks" (verdict "maybe passed" = Blocked);
  yes "invalid counts" (Result.is_error (plan {|{"investigations":[],"changes":["bad"]}|}))

let sibling_error () =
  let j = `Assoc ["results",`List []] in
  let item id status = `Assoc ["id",str id;"status",str status;"output",str status] in
  let a = item "dev1" "failed" and b = item "dev2" "uncertain" in
  List.iter (fun items ->
    let state = ok (Par_code_team_run.failed j items (fun _ -> Alcotest.fail "advanced")) in
    yes "unconfirmed sibling blocks" (field state "stage" = "blocked" && field state "retry" = "");
    yes "both results retained" (List.length (list state "results") = 2))
    [[a;b];[b;a]]

let blocked_sibling () =
  let j = `Assoc ["results",`List []] in
  let review id status output =
    let task = task ~id ~assignee:"reviewer" ~kind:"review" ~message:"test" ~after:[] in
    complete_task ~task ~status ~output ~attempts:[] ~artifact:`Null in
  let a = review "review1" "ok" "Blocked\nEnvironment missing" in
  let b = review "review2" "failed" "503" in
  List.iter (fun items ->
    let state = ok (Par_code_team_run.failed j items (fun _ -> Alcotest.fail "advanced")) in
    yes "block before retry" (field state "stage" = "blocked" && field state "retry" = "");
    yes "both reviews retained" (list state "results" = items))
    [[a;b];[b;a]]

let routing () =
  let r = {explorer with model="alt/fast"} in
  let fallback = can_fallback r ~main:"base/main" in
  let allowed = fallback ~used_tool:false ~cancelled:false in
  yes "limit" (allowed Rate_limited);
  yes "temporary" (allowed (External_failure "Server error 503: temporarily unavailable"));
  no "non-transient" (allowed (External_failure "Unexpected HTTP 422: 503"));
  no "deny" (allowed (Permission_denied "no"));
  no "cancel" (fallback ~used_tool:false ~cancelled:true Timeout);
  no "effect" (fallback ~used_tool:true ~cancelled:false Timeout);
  no "same model" (can_fallback r ~main:r.model ~used_tool:false ~cancelled:false Timeout);
  let cfg = {C.default with agent_models=["reviewer","local/review"]} in
  yes "role config round trip" ((ok (C.of_json (C.to_json cfg))).agent_models = cfg.agent_models);
  rejected "no unknown profile" (route cfg "unknown/fast")

let commands () =
  let ws = ok (Par_code_workspace.runtime_workspace (Sys.getcwd ())) in
  let allowed = Par_code_team_worker.command_ok ~workspace:ws in
  yes "test" (allowed ["make";"test"]);
  List.iter (fun argv -> no (String.concat " " argv) (allowed argv))
    [["git";"push"];["git";"commit"];["git";"reset"];["sh";"-c";"anything"];
     ["find";".";"-delete"];["make";"publish"];["git";"diff";"--output=out"]]

let catalogue () =
  let saved = {standard with key="mine"} in
  let first = ok (K.publish K.blank Team (pack_json saved)) in
  let second = ok (K.publish first Team (pack_json {saved with parallel=true})) in
  let get_active data = K.active (K.entry data Team "mine") in
  let selected data = ok (pack (Option.get (get_active data))) in
  yes "new" ((selected second).parallel && (selected second).revision = 2);
  let rolled = ok (K.switch second Team "mine" 1) in
  yes "rollback" (selected rolled = saved);
  yes "old instance" (selected first = saved);
  no "disabled" (Option.is_some (get_active (ok (K.switch second Team "mine" 0))));
  let extra = {explorer with id="analyst"} in
  let with_role = {saved with members=extra :: defaults} in
  let user = ok (K.publish K.blank Role (role_json extra)) in
  let disabled = ok (K.switch user Role extra.id 0) in
  ok (K.require_enabled first user with_role);
  rejected "embedded disabled role" (K.require_enabled first disabled with_role);
  rejected "disabled team" (K.require_enabled (ok (K.switch first Team saved.key 0)) user with_role);
  rejected "built-in" (K.publish K.blank Team (pack_json standard))

let learning () =
  let j = `Assoc ["team",pack_json standard; "results",`List []; "stage",str "done";
    "goal",str "sensitive";"rework",`Bool false] in
  let sample = L.sample "1" j in
  yes "private" (get sample "goal" = `Null);
  let attempt = L.attempt_summary (`Assoc ["checks",`List [
      `Assoc ["command",strings ["private argument"];"exit",`Int 1]]]) in
  yes "no arguments" (get attempt "checks" = `Null && get attempt "exits" = `List [`Int 1]);
  let data n = put K.blank ["experience",`List (List.init n (fun i ->
      put sample ["run",str (string_of_int i); "accepted",`Bool true;"class",str "fix"]))] in
  let offer d = L.candidate d ~category:"fix" j in
  rejected "2" (offer (data 2));
  let three = data 3 in
  let d = ok (offer three) in
  let step = `Assoc ["role",str "explorer";"status",str "ok";"attempts",`List [
    `Assoc ["model",str "throttled"]; `Assoc ["model",str "completed"]]] in
  let votes = List.map (fun row -> put row ["steps",`List [step;step]]) (L.rows three) in
  let suggestion = Option.get (L.model_evidence votes explorer) in
  yes "distinct successes" (int suggestion "accepted_runs" = 3);
  yes "successful fallback" (field suggestion "model" = "completed");
  no "insufficient evidence" (Option.is_some (L.model_evidence (List.tl votes) explorer));
  yes "read-only candidate" (tools (ok (role (get d "role"))) = tools explorer);
  rejected "duplicate" (offer (put three ["experience",`List (List.init 3 (fun _ ->
      List.hd (L.rows three)))]));
  rejected "rejected feedback" (offer (ok (L.feedback three ~category:"fix" ~run:"0" ~accept:false)));
  rejected "disabled" (offer (put three ["learning",`Bool false]))

let workflow_evidence () =
  let j = `Assoc ["team",pack_json standard;"results",`List [];"stage",str "done";
    "main",str "local/model";"endpoints",str "first";"skill_hashes",str "first"] in
  let accepted j id = put (L.sample id j) ["class",str "fix";"accepted",`Bool true] in
  List.iter (fun key ->
    let changed = put j [key,str "second"] in
    let rows = [accepted j "1";accepted j "2";accepted changed "3"] in
    rejected key (L.candidate (put K.blank ["experience",`List rows]) ~category:"fix" changed))
    ["main";"endpoints";"skill_hashes"];
  let signature source = Par_code_team_run.skill_signature ["audit",source,"same"] in
  no "skill provenance" (signature "user" = signature "project")

let stale_learning () =
  let home = Sys.getenv "HOME" and dir = Filename.temp_dir "team-consent" "" in
  Fun.protect ~finally:(fun () -> Unix.putenv "HOME" home; D.remove_tree dir) (fun () ->
    Unix.putenv "HOME" dir;
    let scope = dir and say _ = () and yes_once _ = true in
    let j = `Assoc ["team",pack_json standard;"results",`List [];"stage",str "done";
      "rework",`Bool false] in
    List.iter (fun run ->
      ok (L.record scope run j);
      ignore (ok (L.accept scope run j "fix" true))) ["a";"b";"c"];
    let manage confirm = L.manage ~scope ~say ~confirm in
    ok (manage yes_once ["evaluate";"fix"]);
    let concurrent _ =
      ok (manage yes_once ["clear"]); ok (manage yes_once ["off"]); true in
    rejected "stale confirmation" (manage concurrent ["enable";"fix"]);
    let data = ok (K.load scope) in
    no "consent remains off" (L.enabled data);
    yes "records stay cleared" (L.rows data = [] && get data "drafts" = `Assoc []);
    rejected "no team published" (K.lookup ~scope Team "learned-fix"))

let replaced_cleanup () =
  let make () = Filename.temp_dir ~temp_dir:"/tmp" "par-team-" "" |> Unix.realpath in
  let a = make () and b = make () and root = make () in
  let previous = b ^ "-original" in
  Fun.protect ~finally:(fun () -> List.iter (fun p -> if Sys.file_exists p then D.remove_tree p)
    [root;a;b;previous]) (fun () ->
    let first = D.identity a and second = D.identity b in
    let bytes = str (ok (Par_code_file_revision.directory a)) in
    ok (D.validate_dirs ~root ~parallel:true [a;b] [first;second]);
    ok (D.cleanup_one ~root ~dir:a ~expected:first ~bytes);
    Unix.rename b previous;
    Unix.mkdir b 0o700;
    let sentinel = Filename.concat b "sentinel" in
    Out_channel.with_open_bin sentinel (fun oc -> output_string oc "new");
    let replacement_bytes = str (ok (Par_code_file_revision.directory b)) in
    rejected "identity changed between removals"
      (D.cleanup_one ~root ~dir:b ~expected:second ~bytes:replacement_bytes);
    yes "replacement retained" (Sys.file_exists sentinel))

let staged_delivery () =
  let root = Filename.temp_dir ~temp_dir:"/tmp" "team-stage-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> D.remove_tree root) (fun () ->
    let dir = Filename.concat root "worker" in
    Unix.mkdir dir 0o700;
    let file = Filename.concat dir "new.txt" in
    let matches staged = D.matches_review ~root ~dir ~staged "new.txt" in
    no "missing both" (matches []);
    Out_channel.with_open_bin file (fun oc -> output_string oc "done\n");
    no "missing from staged files" (matches []);
    no "missing LF" (matches ["new.txt","done"]);
    yes "exact new file" (matches ["new.txt","done\n"]);
    Unix.chmod file 0o700;
    no "new executable" (matches ["new.txt","done\n"]);
    Unix.unlink file;
    Out_channel.with_open_bin (Filename.concat root "new.txt") (fun oc -> output_string oc "done\n");
    Unix.symlink "../new.txt" file;
    no "worker replaced by link" (matches ["new.txt","done\n"]))

let workspaces () =
  yes "case collision" (D.conflicts ["x";"X"]);
  yes "prefix" (D.conflicts ["dir";"dir/file"]);
  no "distinct" (D.conflicts ["a";"b"]);
  let root = Filename.temp_dir ~temp_dir:"/tmp" "team-test" "" |> Unix.realpath in
  let file = Filename.concat root "user.txt" in
  let write text = Out_channel.with_open_bin file (fun oc -> output_string oc text) in
  Fun.protect ~finally:(fun () -> D.remove_tree root) (fun () ->
    write "dirty";
    let ws = ok (Par_code_workspace.runtime_workspace root) in
    let allowed = Par_code_team_worker.writable_target ws in
    yes "regular" (allowed "user.txt");
    yes "new subdirectory" (allowed "src/new.txt");
    Unix.symlink "user.txt" (Filename.concat root "alias");
    List.iter (fun path -> no path (allowed path))
      ["alias";".git/HEAD";"src/.GIT/index";".par/permissions.json";
       ".env.local";"../outside";file];
    Unix.unlink (Filename.concat root "alias");
    let baseline = ok (D.capture root) in
    let revision = ok (S.snapshot_tree ~root ~baseline) in
    let dir = ok (S.export_workspace ~root ~baseline) in
    let verify () = D.validate_dirs ~root ~parallel:true [dir] in
    let initial = [D.identity dir] in
    ok (verify () initial);
    let saved = dir ^ "-original" in
    Unix.rename dir saved;
    Fun.protect ~finally:(fun () -> D.remove_tree saved) (fun () ->
      Unix.symlink saved dir;
      rejected "symlink refused" (verify () initial);
      Unix.unlink dir;
      Unix.mkdir dir 0o700;
      rejected "same path different directory" (verify () initial);
      Unix.rmdir dir);
    ok (D.verify ~root ~baseline ~dir:root ~revision);
    write "later";
    rejected "edited during review" (D.verify ~root ~baseline ~dir:root ~revision);
    Alcotest.(check string) "user wins" "later" (In_channel.with_open_bin file In_channel.input_all))

let () =
  Alcotest.run "par_code_team"
    ["team", List.map (fun (name,test) -> Alcotest.test_case name `Quick test)
        ["role limits and templates",roles; "delegation",delegation; "reviews",reviews;
         "routing",routing; "command limits",commands; "catalogue",catalogue;
         "blocked sibling",blocked_sibling; "workflow evidence",workflow_evidence;
         "stale learning confirmation",stale_learning; "replaced cleanup",replaced_cleanup;
         "learning",learning; "staged bytes and mode",staged_delivery;
         "workspaces",workspaces; "uncertain sibling",sibling_error]]
