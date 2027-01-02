type language = En | Zh_cn

let of_code code =
  match String.lowercase_ascii (String.trim code) with
  | "zh" | "zh-cn" | "zh_cn" | "zh-hans" -> Zh_cn
  | _ -> En

let locale_is_chinese value =
  let value = String.lowercase_ascii (String.trim value) in
  String.starts_with ~prefix:"zh" value

let detect ?(config_language = "auto")
    ?(getenv = Sys.getenv_opt) () =
  match String.lowercase_ascii (String.trim config_language) with
  | "zh-cn" | "zh_cn" | "zh" -> Zh_cn
  | "en" -> En
  | _ ->
    let locale =
      [ "LC_ALL"; "LC_MESSAGES"; "LANG" ]
      |> List.find_map (fun key ->
             match getenv key with
             | Some value when String.trim value <> "" -> Some value
             | _ -> None)
      |> Option.value ~default:""
    in
    if locale_is_chinese locale then Zh_cn else En

let configured_language = ref None

let set_config_language value =
  configured_language := Some (detect ~config_language:value ())

let current () =
  match !configured_language with
  | Some language -> language
  | None -> detect ~config_language:"auto" ()

let catalog lang key =
  match lang, key with
  | En, _ -> None
  | Zh_cn, "stream.retry" ->
    Some "连接中断，模型尚未输出。正在重试当前请求（%s/%s）…"
  | Zh_cn, "stream.partial" ->
    Some "连接中断，回复不完整。为避免重复输出，已停止自动重试。请先核对工具执行结果再继续。"
  | Zh_cn, "stream.empty" ->
    Some "连接中断，当前请求未收到输出。请检查网络和已执行的工具，再继续。"
  | Zh_cn, "save.full" ->
    Some "请先释放会话数据库所在磁盘的空间。"
  | Zh_cn, "save.full_retry" ->
    Some "请先释放会话数据库所在磁盘的空间，再按 r 重试保存。"
  | Zh_cn, "workspace.choose_project" ->
    Some "选择项目目录（留空退出）："
  | Zh_cn, "workspace.no_project" ->
    Some "未选择项目目录"
  | Zh_cn, "connect.choose" ->
    Some "选择连接方式"
  | Zh_cn, "connect.choose_prompt" ->
    Some "请选择"
  | Zh_cn, "connect.choice.local" ->
    Some "本地模型（自动探测 Ollama、LM Studio、llama.cpp、vLLM）"
  | Zh_cn, "connect.choice.cloud" ->
    Some "云供应商"
  | Zh_cn, "connect.choice.more" ->
    Some "更多选项（其他供应商、自定义协议与端点）"
  | Zh_cn, "connect.choice.cancel" ->
    Some "取消"
  | Zh_cn, "connect.cancelled" ->
    Some "已取消连接"
  | Zh_cn, "connect.local.none" ->
    Some "没有发现可用的本地模型服务。请先启动 Ollama、LM Studio、llama.cpp 或 vLLM，然后重试；par-code 不会自动安装服务。"
  | Zh_cn, "connect.local.retry" ->
    Some "重试 [r]、返回 [b] 或取消 [c]"
  | Zh_cn, "connect.verifying" ->
    Some "正在验证连接..."
  | Zh_cn, "connect.verify_retry" ->
    Some "重试验证 [r]、修改表单 [m]、保存为未验证 [u] 或取消 [c]"
  | Zh_cn, "connect.current" ->
    Some "当前：%s / %s"
  | Zh_cn, "connect.connected" ->
    Some "已连接 %s / %s"
  | Zh_cn, "connect.active_hint" ->
    Some "当前供应商为 %s；在 TUI 中可用 /model 切换模型"
  | Zh_cn, "connect.provider_picker" ->
    Some "连接模型供应商"
  | Zh_cn, "connect.provider_prompt" ->
    Some "供应商"
  | Zh_cn, "connect.provider_id" ->
    Some "供应商 ID（例如 my-gateway）"
  | Zh_cn, "connect.provider_list_failed" ->
    Some "[connect] 获取模型列表失败：%s"
  | Zh_cn, "connect.models_from_provider" ->
    Some "供应商返回的模型："
  | Zh_cn, "connect.models_fallback" ->
    Some "回退模型列表（无法获取供应商模型列表）："
  | Zh_cn, "connect.model_prompt" ->
    Some "模型（编号或名称）"
  | Zh_cn, "connect.model_manual" ->
    Some "模型（无法获取列表，请输入模型名）"
  | Zh_cn, "connect.model_title" ->
    Some "选择模型"
  | Zh_cn, "connect.api_key_keep" ->
    Some "API Key（留空保留当前值）"
  | Zh_cn, "connect.api_key_env" ->
    Some "API Key（留空读取环境变量 %s）"
  | Zh_cn, "connect.api_key_none" ->
    Some "API Key（留空表示无）"
  | Zh_cn, "connect.api_base" ->
    Some "API Base"
  | Zh_cn, "connect.api_base_url" ->
    Some "API Base URL"
  | Zh_cn, "connect.protocol" ->
    Some "协议（openai/anthropic/ollama）"
  | Zh_cn, "connect.fix_form" ->
    Some "修改表单 [m] 或取消 [c]"
  | Zh_cn, "connect.verify_failed" ->
    Some "连接检查失败：%s"
  | Zh_cn, "connect.verify_failed_title" ->
    Some "连接检查失败"
  | Zh_cn, "connect.form_incomplete" ->
    Some "供应商表单不完整"
  | Zh_cn, "connect.retry_verification" ->
    Some "重新验证"
  | Zh_cn, "connect.edit_form" ->
    Some "修改表单"
  | Zh_cn, "connect.save_unverified" ->
    Some "保存为未验证"
  | Zh_cn, "connect.saved" ->
    Some "[connect] 已保存 %s"
  | Zh_cn, "connect.local.scanning" ->
    Some "正在探测本地模型服务..."
  | Zh_cn, "connect.local.title" ->
    Some "本地模型"
  | Zh_cn, "connect.local.found" ->
    Some "发现本地模型服务："
  | Zh_cn, "connect.local.service_title" ->
    Some "选择本地模型服务"
  | Zh_cn, "connect.local.model_title" ->
    Some "选择本地模型"
  | Zh_cn, "connect.cloud.heading" ->
    Some "云供应商（优先显示已配置环境 Key 的项）："
  | Zh_cn, "connect.cloud.more" ->
    Some "  %s) 更多选项（另有 %s 个与自定义）"
  | Zh_cn, "connect.back_cancel" ->
    Some "   b) 返回    x) 取消"
  | Zh_cn, "connect.cloud.prompt" ->
    Some "选择云供应商"
  | Zh_cn, "connect.cloud.invalid" ->
    Some "请输入供应商编号、名称，m 查看更多，b 返回，x 取消"
  | Zh_cn, "connect.advanced.heading" ->
    Some "更多供应商和自定义端点："
  | Zh_cn, "connect.custom.choice" ->
    Some "  %s) 自定义（协议与端点）"
  | Zh_cn, "connect.custom.pick" ->
    Some "  + 自定义供应商（ID + 端点）"
  | Zh_cn, "connect.more.pick" ->
    Some "  更多选项（其他供应商、自定义协议/端点）"
  | Zh_cn, "approval.title" ->
    Some "命令审批"
  | Zh_cn, "approval.run_once" ->
    Some "仅运行一次"
  | Zh_cn, "approval.run_once_plain" ->
    Some "本次允许"
  | Zh_cn, "approval.allow_project_command" ->
    Some "在本项目允许这条完整命令"
  | Zh_cn, "approval.deny" ->
    Some "拒绝"
  | Zh_cn, "approval.allow_edits_session" ->
    Some "本次会话允许后续编辑"
  | Zh_cn, "approval.project_code" ->
    Some "运行项目代码"
  | Zh_cn, "approval.outside" ->
    Some "访问项目外路径"
  | Zh_cn, "approval.may_delete" ->
    Some "可能删除文件"
  | Zh_cn, "approval.sensitive" ->
    Some "访问敏感文件"
  | Zh_cn, "approval.unparsed" ->
    Some "无法安全解析该 shell 语法"
  | Zh_cn, "help.title" ->
    Some "常用命令（完整列表：/help all）"
  | Zh_cn, "help.more" ->
    Some "查看单个命令：/help <命令>"
  | Zh_cn, "help.essentials" ->
    Some "常用命令 · /help all · /help <命令>"
  | Zh_cn, "help.keys" ->
    Some "按键"
  | Zh_cn, "help.cmd.help" ->
    Some "显示帮助；查看全部使用 /help all"
  | Zh_cn, "help.cmd.connect" ->
    Some "设置本地或云端模型"
  | Zh_cn, "help.cmd.model" ->
    Some "切换模型或供应商"
  | Zh_cn, "help.cmd.sessions" ->
    Some "打开已保存会话"
  | Zh_cn, "help.cmd.permissions" -> Some "调整本会话权限与文件复审名单"
  | Zh_cn, "help.cmd.undo" ->
    Some "恢复修改前的工作区"
  | Zh_cn, "help.cmd.memory" ->
    Some "查看或删除项目记忆"
  | Zh_cn, "help.cmd.image" ->
    Some "给下一回合附加图片或截图"
  | Zh_cn, "help.cmd.cost" ->
    Some "查看 token 使用量与告警"
  | Zh_cn, "help.cmd.quit" ->
    Some "退出"
  | Zh_cn, "help.key.enter" ->
    Some "发送"
  | Zh_cn, "help.key.newline" ->
    Some "换行"
  | Zh_cn, "help.key.escape" ->
    Some "清空输入或停止当前回合"
  | Zh_cn, "help.key.palette" ->
    Some "打开命令面板"
  | Zh_cn, "help.key.tool" ->
    Some "展开工具详情"
  | Zh_cn, "help.key.exit" ->
    Some "空闲时按两次退出"
  | Zh_cn, "cost.warning_only" ->
    Some "仅告警，尚未自动停止"
  | Zh_cn, "cost.session_usage" ->
    Some "主会话用量（团队单独计量）"
  | Zh_cn, "cost.llm_requests" ->
    Some "模型请求数"
  | Zh_cn, "cost.llm_responses" ->
    Some "模型响应数"
  | Zh_cn, "cost.prompt_tokens" ->
    Some "输入 token"
  | Zh_cn, "cost.output_tokens" ->
    Some "输出 token"
  | Zh_cn, "cost.total_tokens" ->
    Some "总 token"
  | Zh_cn, "cost.foreground_tokens" ->
    Some "当前回合 token"
  | Zh_cn, "cost.context_size" ->
    Some "上下文大小"
  | Zh_cn, "cost.context_value" ->
    Some "tokens（当前）"
  | Zh_cn, "cost.turns_completed" ->
    Some "已完成回合"
  | Zh_cn, "cost.operational_metrics" ->
    Some "运行指标："
  | Zh_cn, "cost.scope_note" ->
    Some "包含主对话、后台生成、评审与普通委派。团队用量按选中的运行单独显示。"
  | Zh_cn, "cost.hard_limits" ->
    Some "PAR 硬限制（仅当前进程；重启后重新计数）："
  | Zh_cn, "cost.per_turn_limit" ->
    Some "单回合输出上限：%d token"
  | Zh_cn, "cost.run_limit" ->
    Some "本次运行总量上限：%d；已用 %d；预留 %d；剩余 %d"
  | Zh_cn, "cost.last_rejection" ->
    Some "最后一次拒绝：%s"
  | Zh_cn, "memory.embedding_consent.none" ->
    Some "当前没有独立的远端 embedding 端点；回环地址的本地模型始终只在本机处理。"
  | Zh_cn, "memory.embedding_consent.status" ->
    Some "远端 embedding 端点 %s 的项目记忆发送：%s"
  | Zh_cn, "memory.embedding_consent.on" ->
    Some "允许在该端点生成记忆向量"
  | Zh_cn, "memory.embedding_consent.off" ->
    Some "仅使用关键词记忆，不向该端点发送记忆内容"
  | Zh_cn, "memory.embedding_consent.saved" ->
    Some "远端 embedding 记忆许可已更新；重启 par-code 后生效。"
  | Zh_cn, "error.quota.per_turn" ->
    Some "单回合输出上限"
  | Zh_cn, "error.quota.per_run" ->
    Some "本次运行总量上限"
  | Zh_cn, "error.quota.scope_run" ->
    Some "当前运行"
  | Zh_cn, "error.quota.scope_agent" ->
    Some "代理 %s"
  | Zh_cn, "error.quota.before_request" ->
    Some "已达到 token 配额（%s：%s；已用 %s；本次计划 %s；范围：%s）；请求在发出前被拒绝，当前运行已不允许继续调用模型。"
  | Zh_cn, "error.quota.after_request" ->
    Some "模型响应后超出 token 配额（%s：%s；已用 %s；本次计划 %s；范围：%s）；本次响应可能已经计费，当前运行已不允许继续调用模型。"
  | Zh_cn, "goal.set" ->
    Some "目标已设置"
  | Zh_cn, "goal.starting" ->
    Some "开始自主执行 — Ctrl+C 暂停，再按一次退出"
  | Zh_cn, "goal.paused" ->
    Some "目标已暂停"
  | Zh_cn, "goal.verify_approve" ->
    Some "Goal 验证需要运行项目代码"
  | Zh_cn, "goal.verify_timeout" ->
    Some "Goal 验证超时，已停止"
  | Zh_cn, "session.none" ->
    Some "没有找到会话"
  | Zh_cn, "memory.none" ->
    Some "没有找到记忆"
  | Zh_cn, "memory.project_memories" ->
    Some "项目记忆"
  | Zh_cn, "memory.none_project" ->
    Some "没有找到项目记忆。"
  | Zh_cn, "memory.kind" ->
    Some "类型"
  | Zh_cn, "memory.summary" ->
    Some "摘要"
  | Zh_cn, "memory.content" ->
    Some "内容"
  | Zh_cn, "memory.citations" ->
    Some "引用"
  | Zh_cn, "memory.source" ->
    Some "来源"
  | Zh_cn, "memory.used" ->
    Some "使用"
  | Zh_cn, "memory.time" ->
    Some "次"
  | Zh_cn, "memory.state.on" ->
    Some "开启"
  | Zh_cn, "memory.state.off" ->
    Some "关闭"
  | Zh_cn, "memory.consent.status" ->
    Some "项目记忆：%s\n供应商：%s\n端点：%s"
  | Zh_cn, "memory.consent.enabled" ->
    Some "已为 %s (%s) 开启项目记忆；使用 /memory consent off 可关闭"
  | Zh_cn, "memory.consent.disabled" ->
    Some "已为 %s (%s) 关闭项目记忆；使用 /memory consent on 可开启"
  | Zh_cn, "memory.consent.off_hint" ->
    Some "%s (%s) 的项目记忆已关闭；运行 /memory consent on 可开启"
  | Zh_cn, "memory.consent.no_provider" ->
    Some "请先连接模型供应商（par connect）"
  | Zh_cn, "memory.consent.save_failed" ->
    Some "无法保存项目记忆设置：%s"
  | Zh_cn, "memory.source.manual" ->
    Some "手动"
  | Zh_cn, "memory.source.agent" ->
    Some "代理"
  | Zh_cn, "memory.source.import" ->
    Some "导入"
  | Zh_cn, "common.retry" ->
    Some "重试"
  | Zh_cn, "common.back" ->
    Some "返回"
  | Zh_cn, "common.cancel" ->
    Some "取消"
  | Zh_cn, "common.yes" ->
    Some "是"
  | Zh_cn, "common.no" ->
    Some "否"
  | Zh_cn, "git.not_repo" ->
    Some "当前目录不是 Git 仓库。"
  | Zh_cn, "git.init_prompt" ->
    Some "现在初始化 Git 仓库吗？[Y/n]"
  | Zh_cn, "git.init_failed" ->
    Some "Git 初始化失败；审批和撤销能力将受限。"
  | Zh_cn, "git.limited" ->
    Some "未检测到 Git 仓库；审批分类和撤销能力可能受限。"
  | _ -> None

let english_default key =
  match key with
  | "stream.retry" -> "Stream interrupted before output. Retrying current request (%s/%s)…"
  | "stream.partial" -> "Response incomplete. Automatic retries stopped to avoid duplicate output. Check tool results before continuing."
  | "stream.empty" -> "Stream interrupted before output. Check the connection and tool results before continuing."
  | "save.full" -> "Free up space on the disk holding the session database."
  | "save.full_retry" -> "Free up space on the disk holding the session database, then press r to retry."
  | "workspace.choose_project" -> "Choose a project folder (blank to quit): "
  | "workspace.no_project" -> "no workspace selected"
  | "connect.choose" -> "How do you want to connect?"
  | "connect.choose_prompt" -> "Choose"
  | "connect.choice.local" ->
    "Local model (probe Ollama, LM Studio, llama.cpp, vLLM)"
  | "connect.choice.cloud" -> "Cloud provider"
  | "connect.choice.more" ->
    "More options (other providers, custom protocol or endpoint)"
  | "connect.choice.cancel" -> "Cancel"
  | "connect.cancelled" -> "connect cancelled"
  | "connect.local.none" ->
    "No local model server was found. Start Ollama, LM Studio, llama.cpp, or vLLM and retry; par-code does not install servers automatically."
  | "connect.local.retry" -> "Retry [r], back [b], or cancel [c]"
  | "connect.verifying" -> "Verifying connection..."
  | "connect.verify_retry" ->
    "Retry verification [r], modify form [m], save as unverified [u], or cancel [c]"
  | "connect.current" -> "Current: %s / %s"
  | "connect.connected" -> "connected %s / %s"
  | "connect.active_hint" ->
    "active provider is %s; in the TUI use /model to pick another model"
  | "connect.provider_picker" -> "Connect a provider"
  | "connect.provider_prompt" -> "Provider"
  | "connect.provider_id" -> "Provider id (e.g. my-gateway)"
  | "connect.provider_list_failed" ->
    "[connect] provider model listing failed: %s"
  | "connect.models_from_provider" -> "Models from the provider:"
  | "connect.models_fallback" ->
    "Fallback model list (provider listing unavailable):"
  | "connect.model_prompt" -> "Model (number or name)"
  | "connect.model_manual" ->
    "Model (API list unavailable; enter a model)"
  | "connect.model_title" -> "Model"
  | "connect.api_key_keep" -> "API Key (blank = keep current)"
  | "connect.api_key_env" -> "API Key (blank = read %s)"
  | "connect.api_key_none" -> "API Key (blank = none)"
  | "connect.api_base" -> "API Base"
  | "connect.api_base_url" -> "API Base URL"
  | "connect.protocol" -> "Wire protocol (openai/anthropic/ollama)"
  | "connect.fix_form" -> "Fix the form [m] or cancel [c]"
  | "connect.verify_failed" -> "connection check failed: %s"
  | "connect.verify_failed_title" -> "Connection check failed"
  | "connect.form_incomplete" -> "Provider form incomplete"
  | "connect.retry_verification" -> "Retry verification"
  | "connect.edit_form" -> "Edit form"
  | "connect.save_unverified" -> "Save as unverified"
  | "connect.saved" -> "[connect] saved %s"
  | "connect.local.scanning" -> "Scanning local model services..."
  | "connect.local.title" -> "Local models"
  | "connect.local.found" -> "Local model services found:"
  | "connect.local.service_title" -> "Local model service"
  | "connect.local.model_title" -> "Local model"
  | "connect.cloud.heading" ->
    "Cloud providers (environment keys first):"
  | "connect.cloud.more" -> "  %s) More options (%s more + custom)"
  | "connect.back_cancel" -> "   b) Back    x) Cancel"
  | "connect.cloud.prompt" -> "Cloud provider"
  | "connect.cloud.invalid" ->
    "Choose a provider number, name, m for more, b for back, or x to cancel"
  | "connect.advanced.heading" -> "More providers and custom endpoints:"
  | "connect.custom.choice" -> "  %s) Custom (raw protocol and endpoint)"
  | "connect.custom.pick" -> "  + custom provider (id + endpoint)"
  | "connect.more.pick" ->
    "  More options (other providers, custom protocol/endpoint)"
  | "approval.title" -> "Command approval"
  | "approval.run_once" -> "run once"
  | "approval.run_once_plain" -> "allow this time"
  | "approval.allow_project_command" ->
    "allow this exact command in this project"
  | "approval.deny" -> "deny"
  | "approval.allow_edits_session" -> "allow edits this session"
  | "approval.project_code" -> "runs project code"
  | "approval.outside" -> "accesses paths outside the project"
  | "approval.may_delete" -> "may delete files"
  | "approval.sensitive" -> "touches sensitive files"
  | "approval.unparsed" -> "shell syntax cannot be parsed safely"
  | "help.title" -> "Common commands (full list: /help all)"
  | "help.more" -> "Inspect one command: /help <command>"
  | "help.essentials" -> "Essentials · /help all · /help <command>"
  | "help.keys" -> "Keys"
  | "help.cmd.help" -> "show this help; /help all for everything"
  | "help.cmd.connect" -> "set up a local or cloud model"
  | "help.cmd.model" -> "switch model or provider"
  | "help.cmd.sessions" -> "open a saved conversation"
  | "help.cmd.permissions" -> "manage session permissions and protected files"
  | "help.cmd.undo" -> "restore the workspace after a change"
  | "help.cmd.memory" -> "review or forget project memory"
  | "help.cmd.image" -> "attach an image or screenshot to the next turn"
  | "help.cmd.cost" -> "show token usage and warnings"
  | "help.cmd.quit" -> "exit"
  | "help.key.enter" -> "send"
  | "help.key.newline" -> "new line"
  | "help.key.escape" -> "clear the line or stop a turn"
  | "help.key.palette" -> "command palette"
  | "help.key.tool" -> "tool details"
  | "help.key.exit" -> "exit when idle"
  | "cost.warning_only" -> "warning only; no automatic stop"
  | "cost.session_usage" -> "Session usage (teams counted separately)"
  | "cost.llm_requests" -> "LLM requests"
  | "cost.llm_responses" -> "LLM responses"
  | "cost.prompt_tokens" -> "Prompt tokens"
  | "cost.output_tokens" -> "Output tokens"
  | "cost.total_tokens" -> "Total tokens"
  | "cost.foreground_tokens" -> "Foreground turn tokens"
  | "cost.context_size" -> "Context size"
  | "cost.context_value" -> "tokens (current)"
  | "cost.turns_completed" -> "Turns completed"
  | "cost.operational_metrics" -> "Operational metrics:"
  | "cost.scope_note" ->
    "Includes foreground, background, judge and delegate calls. Team usage covers the selected run."
  | "cost.hard_limits" ->
    "PAR hard limits (current process only; reset on restart):"
  | "cost.per_turn_limit" -> "Per-turn output limit: %d tokens"
  | "cost.run_limit" ->
    "Runtime total limit: %d; used %d; reserved %d; remaining %d"
  | "cost.last_rejection" -> "Last rejection: %s"
  | "error.quota.per_turn" -> "per-turn output limit"
  | "error.quota.per_run" -> "runtime total limit"
  | "error.quota.scope_run" -> "current runtime"
  | "error.quota.scope_agent" -> "agent %s"
  | "error.quota.before_request" ->
    "Token quota reached (%s: %s; used %s; requested %s; scope: %s). The request was blocked before it was sent; no further model calls are allowed in this runtime."
  | "error.quota.after_request" ->
    "Token quota exceeded after a model response (%s: %s; used %s; requested %s; scope: %s). The response may already be billed; no further model calls are allowed in this runtime."
  | "memory.embedding_consent.none" ->
    "No independent remote embedding endpoint is configured; loopback models always process memory locally."
  | "memory.embedding_consent.status" ->
    "Remote embedding endpoint %s may receive project memory: %s"
  | "memory.embedding_consent.on" ->
    "allowed to create memory embeddings"
  | "memory.embedding_consent.off" ->
    "keyword memory only; no memory content is sent"
  | "memory.embedding_consent.saved" ->
    "Remote embedding memory consent updated; restart par-code to apply it."
  | "goal.set" -> "Goal set"
  | "goal.starting" ->
    "Starting autonomous chain - Ctrl+C pauses, second Ctrl+C exits"
  | "goal.paused" -> "Goal paused"
  | "goal.verify_approve" -> "Goal verification runs project code"
  | "goal.verify_timeout" -> "Goal verification timed out and was stopped"
  | "session.none" -> "No sessions found."
  | "memory.none" -> "No memories found."
  | "memory.project_memories" -> "Project memories"
  | "memory.none_project" -> "No memories found for this project."
  | "memory.kind" -> "Kind"
  | "memory.summary" -> "Summary"
  | "memory.content" -> "Content"
  | "memory.citations" -> "Citations"
  | "memory.source" -> "Source"
  | "memory.used" -> "Used"
  | "memory.time" -> "time"
  | "memory.state.on" -> "on"
  | "memory.state.off" -> "off"
  | "memory.consent.status" ->
    "Project memory: %s\nProvider: %s\nEndpoint: %s"
  | "memory.consent.enabled" ->
    "Project memory enabled for %s (%s); use /memory consent off to disable"
  | "memory.consent.disabled" ->
    "Project memory disabled for %s (%s); use /memory consent on to enable"
  | "memory.consent.off_hint" ->
    "Project memory is off for %s (%s); run /memory consent on to enable it"
  | "memory.consent.no_provider" ->
    "Connect a provider first (par connect)"
  | "memory.consent.save_failed" ->
    "Could not save project-memory setting: %s"
  | "memory.source.manual" -> "manual"
  | "memory.source.agent" -> "agent"
  | "memory.source.import" -> "import"
  | "common.retry" -> "Retry"
  | "common.back" -> "Back"
  | "common.cancel" -> "Cancel"
  | "common.yes" -> "Yes"
  | "common.no" -> "No"
  | "git.not_repo" -> "This folder is not a Git repository."
  | "git.init_prompt" -> "Initialize Git now? [Y/n]"
  | "git.init_failed" ->
    "Git initialization failed; approvals and undo will be limited."
  | "git.limited" ->
    "No Git repository detected; approval classification and undo may be limited."
  | _ -> key

let t ?language key =
  let lang = Option.value language ~default:(current ()) in
  match catalog lang key with
  | Some s -> s
  | None -> english_default key

let tf ?language key f = f (t ?language key)

let ts ?language key values =
  let template = t ?language key in
  let rec replace template values acc =
    if values = [] then acc ^ template
    else
      let n = String.length template in
      let rec find i =
        if i + 2 > n then None
        else if String.sub template i 2 = "%s" then Some i
        else find (i + 1)
      in
      match find 0 with
      | None -> acc ^ template
      | Some i ->
        let value = List.hd values in
        replace
          (String.sub template (i + 2) (n - i - 2))
          (List.tl values)
          (acc ^ String.sub template 0 i ^ value)
  in
  replace template values ""
