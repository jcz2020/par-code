open Par

module Policy = Par_code_review_policy
module Review = Par_code_edit_review
module Permissions = Par_code_permissions

let decline = Hook.Block { reason = "the user declined this file change" }

let confirm backend question =
  match Par_code_ui.prompt_confirm ~backend question with
  | Some ("y" | "yes") -> true
  | _ -> false

let paths items = List.concat_map (fun (item : Review.item) -> item.paths) items

let decide ~workspace (review : Review.t) answer =
  match answer with
  | Some (bits, "y") when List.length bits = List.length review.items ->
    (match review.decide bits with
     | None ->
       let reason = Option.value (Review.take_error ())
           ~default:"no proposed edits were selected" in
       Hook.Block { reason }
     | Some decision ->
       let omitted = List.combine review.items bits
         |> List.filter_map (fun (item, keep) -> if keep then None else Some item) in
       Policy.exclude ~workspace (paths omitted);
       Review.record_rejected decision.rejected;
       if omitted = [] then Hook.Allow else Hook.Modify { input = decision.input })
  | Some _ -> Hook.Block { reason = "invalid edit selection" }
  | None ->
    Policy.exclude ~workspace (paths review.items);
    Review.record_rejected (List.map (fun (item : Review.item) -> item.label) review.items);
    decline

let hook ?workspace ?protection_workspace ?admit_target ?(label = "") ~rt ~ui ~allow_noninteractive_edits (ctx : Hook.tool_call_context) =
  let rules = Permissions.load () in
  let action = Permissions.decide ~rules ctx in
  let interactive = Par_code_ui.modal_installed () in
  let editing = List.mem (String.lowercase_ascii ctx.tool_name)
    [ "write"; "write_file"; "edit"; "str_replace"; "apply_patch";
      "write_plan_file"; "plan_submit" ] in
  let external_tool = List.exists (fun (d : Types.tool_descriptor) ->
      d.name = ctx.tool_name) (Runtime.mcp_tool_descriptors rt) in
  let force = action = Some Permissions.Ask in
  let no_write = Hook.Block { reason =
    "file changes are disabled in one-shot mode; rerun with --allow-edits to permit reviewed snapshots" } in
  if action = Some Permissions.Deny then Permissions.hook rules ctx
  else if not interactive && (editing || external_tool) && not allow_noninteractive_edits
  then no_write
  else if external_tool && (force || Policy.needs_review ()) then
    if interactive && confirm (Lazy.force ui)
      (Printf.sprintf "Allow external tool %s once? It may change protected files.\n%s"
         ctx.tool_name (Yojson.Safe.to_string ctx.input)) then Hook.Allow else decline
  else if not editing then Permissions.hook rules ctx
  else
    let workspace = Option.value workspace ~default:(Runtime.workspace rt) in
    let protection = Option.value protection_workspace ~default:workspace in
    let review = Review.prepare ~cwd:(Workspace.root workspace) ~workspace
        ~tool:ctx.tool_name ~input:ctx.input () in
    (* A file may exceed the preview limit even when its path is known. *)
    let targets = match review with
      | Some r -> paths r.items
      | None ->
        (match String.lowercase_ascii ctx.tool_name, ctx.input with
         | ("write" | "write_file" | "edit" | "str_replace"), `Assoc fields ->
           (match List.assoc_opt "path" fields with
            | Some (`String p) when String.trim p <> "" -> [p]
            | _ -> [])
         | _ -> [])
    in
    if Option.fold ~none:false ~some:(fun allowed ->
        targets = [] || not (List.for_all allowed targets)) admit_target then
      Hook.Block { reason = "Target outside this role's write permissions" }
    else if ctx.tool_name = "apply_patch" && targets = [] then begin
      let reason = "Cannot verify patch targets or hunk lengths. No files changed." in
      Par_code_ui.notify_warning reason;
      Hook.Block { reason }
    end else if not interactive then
      if force || Policy.needs_review () then decline else Hook.Allow
    else
      let policy = (Policy.effective ()).edit in
      let routine () =
        Option.fold ~none:false ~some:(fun r -> r.Review.routine) review &&
        targets <> [] &&
        Par_code_workspace.has_git_repo ~root:(Workspace.root workspace) &&
        List.for_all (Par_code_approvals.ordinary_target workspace) targets
      in
      if not (force || Policy.requires ~workspace:protection targets ||
              Par_code_edit_preview.should_ask ~policy ~routine) then Hook.Allow
      else
      let stamp () = Par_code_file_revision.targets workspace targets in
      let before = stamp () in
      let current () =
        Result.is_ok before && before = stamp () &&
        Option.fold ~none:true ~some:(fun allowed -> List.for_all allowed targets) admit_target
      in
      let stale () =
        let reason = "Edit target changed or unverifiable. Review the file again." in
        Par_code_ui.notify_warning reason;
        Hook.Block {reason}
      in
      match review with
      | None ->
        if confirm (Lazy.force ui)
            (Printf.sprintf "%sAllow %s once without a diff preview?\n%s"
               label ctx.tool_name (Yojson.Safe.to_string ctx.input))
        then (if current () then Hook.Allow else stale ())
        else begin
          Policy.exclude ~workspace:protection targets;
          Review.record_rejected targets;
          decline
        end
      | Some r ->
        let items = List.map (fun (i : Review.item) -> i.label, i.lines) r.items in
        let answer = Par_code_ui.prompt_multi_review ~backend:(Lazy.force ui)
            ~title:(label ^ r.title) ~items () in
        if Option.is_some answer && not (current ()) then stale ()
        else decide ~workspace:protection r answer
