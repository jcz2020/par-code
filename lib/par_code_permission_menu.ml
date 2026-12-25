module Policy = Par_code_review_policy

let tr en zh =
  match Par_code_i18n.current () with En -> en | Zh_cn -> zh

let label = function
  | Policy.Ask -> tr "Ask" "要求核准"
  | Project -> tr "Project" "代我核准"
  | Allow -> tr "Full" "完整存取"
  | Default -> tr "Defaults" "配置默认值"

let describe (s : Policy.settings) =
  if s.bash = s.edit then label s.bash
  else String.concat " " [tr "Custom" "自定义"; "Bash"; label s.bash;
                           tr "· edits" "· 编辑"; label s.edit]

let status () =
  let mode = describe (Policy.effective ()) in
  if Policy.unreadable () then mode ^ tr " · review all" " · 全部复审"
  else mode

let status_prefix () =
  match Policy.snapshot () with
  | None -> ""
  | Some _ -> status () ^ " │ "

let manage ~pick ~ask files =
  let title = tr "Protected files · select to change" "复审名单 · 选择文件" in
  let notes = [tr "You excluded these files during review. Approval once keeps protection."
                  "你在审查时排除了这些文件。单次批准后仍会继续复审。"] in
  match pick ~title ~notes ~items:files ~initial:0 with
  | Some path when
      ask ~title:(tr "Remove this file from mandatory review?" "解除此文件的强制复审？")
        ~body:[path; tr "Any pending request stays pending." "待审请求仍需单独决定。"]
        ~options:["y", tr "remove" "解除"; "n", tr "cancel" "取消"] = Some "y" ->
    (match Policy.remove path with
     | Ok () -> ()
     | Error msg -> ignore (ask ~title:(tr "File remains protected" "仍需复审")
                             ~body:[msg] ~options:["n", tr "back" "返回"]))
  | _ -> ()

let show ~pick ~ask =
  let files = Policy.protected () in
  let defaults = Policy.defaults () and overrides = Policy.overrides () in
  let limits = tr "Deny, mandatory review, protected files and Plan limits still apply."
                  "拒绝规则、强制询问、文件复审与 Plan 限制始终生效。" in
  let notes =
    [ tr "From the next check in this session. Pending requests stay pending."
         "仅本会话，从下一次检查生效。待审请求仍需单独决定。";
      limits;
      tr "Ask and Project ignore saved approvals. Builds can run project code."
         "要求核准和代我核准忽略已存放行记录。构建可能执行项目代码。" ]
    @ (if Policy.needs_review () then
         [tr "Possible writes by commands and external tools need confirmation."
             "可能写入的命令与外部工具仍需确认。"] else [])
    @ (if Par_code_permissions.strict () then
         [tr "Strict mode requires every command to be approved."
             "严格模式下每条命令都需核准。"] else [])
  in
  let rows =
    [ `Mode Policy.Ask, tr "Ask · review edits and commands except safe reads"
                          "要求核准 · 编辑与命令逐次确认，安全只读检查除外";
      `Mode Project, tr "Project · routine edits, builds and tests only"
                        "代我核准 · 仅项目内常规编辑、构建与测试";
      `Mode Allow, tr "Full access · skip ordinary edit and command prompts"
                      "完整存取权 · 免除常规编辑与命令确认";
      `Mode Default, tr "Restore defaults · " "恢复配置默认值 · " ^ describe defaults;
      `Files, Printf.sprintf "%s (%d)" (tr "Protected files" "复审名单") (List.length files) ]
  in
  let initial =
    if overrides.bash <> overrides.edit then 0
    else Option.value ~default:0
      (List.find_index (fun (k, _) -> k = `Mode overrides.bash) rows)
  in
  let confirm mode =
    let target = if mode = Policy.Default then defaults else { Policy.bash = mode; edit = mode } in
    let warnings =
      (if target.bash = Allow then
         [tr "Commands can delete files, run project code or publish externally."
             "命令可能删除文件、执行项目代码或向外发布。"] else []) @
      (if target.edit = Allow then
         [tr "Edits may overwrite files without asking." "编辑可能免确认覆盖文件。"] else [])
    in
    let title = if mode = Default then
        tr "Restore defaults · " "恢复配置默认值 · " ^ describe target
      else tr "Enable full access for this session?" "为本会话启用完整存取权？" in
    ask ~title
      ~body:(warnings @ [limits; tr "Use /permissions to revoke access."
                                    "可用 /permissions 收回授权。"])
      ~options:["y", tr "enable" "启用"; "n", tr "cancel" "取消"] = Some "y"
  in
  let title = tr "Permissions · " "权限 · " ^ status () in
  let choices = List.map (fun (key, value) -> value, key) rows in
  match Option.bind (pick ~title ~notes ~items:(List.map fst choices) ~initial)
          (fun value -> List.assoc_opt value choices) with
  | None -> ()
  | Some `Files -> manage ~pick ~ask files
  | Some (`Mode mode) ->
    let full = mode = Policy.Allow ||
      (mode = Default && (defaults.bash = Allow || defaults.edit = Allow)) in
    if not full || confirm mode then Policy.switch mode
