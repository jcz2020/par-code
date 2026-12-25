(* Goal verification uses a shell. Only literal, recognized build/test
   commands may take the project shortcut. Never parse a shell expression
   into an apparently harmless prefix. *)
module Policy = Par_code_review_policy
module Rules = Par_code_permissions
module Approvals = Par_code_approvals

type source = Bash of string list | Verify of string

let verification_argv command =
  let words = String.split_on_char ' ' command |> List.filter ((<>) "") in
  if Approvals.routine_build words then words else []

let approve ~workspace ~ui ~configured ~allow_noninteractive_edits source =
  let interactive = Par_code_ui.modal_installed () in
  let command, argv, may_write = match source with
    | Bash argv -> String.concat " " argv, argv, Approvals.command_may_write argv
    | Verify cmd -> cmd, verification_argv cmd, true
  in
  let gate = Rules.command_gate ~rules:(Rules.load ()) ~interactive
      ~allow_noninteractive_edits ~may_write ~protected:(Policy.needs_review ())
      ~strict:(Rules.strict ()) command in
  let temporary = (Policy.overrides ()).bash <> Default in
  let once reason =
    interactive && Par_code_tool_review.confirm (Lazy.force ui)
      (reason ^ "\nAllow once?\n" ^ command)
  in
  match gate with
  | `Deny -> false
  | `No_write ->
    Par_code_ui.render_warning (Lazy.force ui)
      "[approval] file changes are disabled in one-shot mode; rerun with --allow-edits to permit reviewed snapshots";
    false
  | `Ask_once -> once "Mandatory review."
  | `Allow when not temporary -> true
  | `Allow | `Policy ->
    let policy =
      if interactive then (Policy.effective ()).bash else Policy.of_config configured in
    let mode = match policy with
      | Allow -> `Always | Project -> `Auto_project | Ask | Default -> `Ask in
    let patterns = if temporary then [] else Approvals.load () in
    let has_git_root = Par_code_workspace.has_git_repo ~root:(Par.Workspace.root workspace) in
    match Approvals.screen_command ~mode ~patterns ~has_git_root ~force_ask:false
            ~argv ~full_cmd:command ~workspace:(Some workspace) with
    | Approvals.Allow -> true
    | Ask _ when not interactive -> false
    | Ask reason ->
      let reason = match source with
        | Verify _ -> Par_code_i18n.t "goal.verify_approve"
        | Bash _ -> reason
      in
      if temporary then once reason
      else
        match Par_code_ui.prompt_permission ~backend:(Lazy.force ui)
                ~command ~reason ~always_pattern:command () with
        | Some ("y" | "yes") -> true
        | Some "a" -> Approvals.add command; true
        | _ -> false
