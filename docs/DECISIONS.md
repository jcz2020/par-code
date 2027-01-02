# Decisions

## [2026-12-07] 真实走查：resize 状态栏残留与恢复后 turn count 归零

**Tag**: Fix

**变更前**: 真实会话从 100×40 缩到 40×12 后，状态栏仍是宽屏时生成的完整字符串，被 Notty 在行尾裁成 `par-code │`。同一真实会话正常退出后通过 `-c` 恢复，`/session` 从退出前的 `Turns: 1` 变为 `Turns: 0`，因为 REPL 的 turn counter 只存在于进程内。

**变更后**: `Par_code_screen` 新增 resize hook，Notty 的 `Resize` 事件在空闲 pump 和回合 ticker 中都会触发 REPL 按新宽度重建 header/status；新增 tmux `resize_test.sh` 防回归。会话 metadata 写入 `par_code_turn_count`，保存前先更新；旧会话无该字段时按 User 消息数回退推断。

**原因**: 这两项都不是数据损坏，却会让恢复后的真实界面与操作前不一致。resize 场景只有实际缩放才能发现，turn count 只有跨进程恢复才能发现，因此都纳入真实走查回归。

**影响范围**: `lib/par_code_screen.ml|.mli`、`lib/par_code_repl.ml`、`lib/par_code_session.ml|.mli`、`test/test_par_code_session.ml`、`test/integration/lib/harness.sh`、`test/integration/repl/resize_test.sh`、`CHANGES.md`、AGENTS 索引；无 schema 或 CLI 变更。

**回退方式**: 回退本提交即可；已有 `par_code_turn_count` metadata 不会影响旧版本读取。

## [2026-12-07] TUI dogfood：终端 EOF 自旋、静默空帧与窄屏裁切

**Tag**: Fix

**变更前**: 会话 `f1d923bf-4cd4-48b2-ac81-b89ca5e112cb` 在长任务中留下两个未收尾的 durable invoke；系统诊断 `par_2026-12-05-023425_jcdeMacBook-Pro.wakeups_resource.diag` 记录 `par` 在 9 秒内产生 45,001 次 wakeup，约 5,290 次/秒。回合中的 `poll_interrupt` 把 Notty `End` 当作无事件忽略，但 `Term.pending` 在 EOF 后持续为真，循环没有退路。另有三个视觉缺陷：帧构建异常被静默吞掉后只剩空窗口；24–40 列终端里模态框使用固定最小宽度并被裁切，且纵向未给上下边框留足行；队列 Dock 未计入高度预算，可把输入框和状态栏挤出屏幕。

**变更后**: `End` 在回合内等同终端断开，触发中断并停止 screen；`poll_interrupt` 与 `pump` 每轮最多消费 256 个事件。所有进入帧的文本按 UTF-8 codepoint 清洗，删除 malformed、C0、DEL 与 C1 控制符；帧异常每个不同错误只记录一次 stderr，并绘制可见的 `TUI render failed` 帧。新增统一高度分配函数，header/composer/menu/queue/body 不再超窗；模态框宽度限制在终端内，高度先保留上下边框，再按空间加入标题、分隔、正文与 footer；composer placeholder 会按宽度退回短文案。

**原因**: EOF、异常帧和窄屏溢出都会让用户看到“卡死、空屏或崩溃”，但旧路径既没有退出条件也没有诊断信息。wakeup 报告把“看起来崩了”的会话与真实的忙循环、持久化断点对应起来，因此必须在事件循环和渲染边界同时修复。

**影响范围**: `lib/par_code_screen.ml|.mli`、`test/test_par_code_screen.ml`、`CHANGES.md`、`lib/AGENTS.md`；无数据库 schema、配置字段、CLI 或版本号变更。

**回退方式**: 回退本提交即可恢复旧的 reader/layout；若只需绕开 EOF 自旋，可单独恢复 `poll_interrupt` 的 `End` 分支与事件上限，不影响其余视觉修复。

## [2026-11-19] 真机截图三处缺陷：调研轮被 doom-loop 误杀、工具行画两行、中止提示打两遍

**Tag**: Fix

**变更前**: 0.15.3 真机跑小红书调研（`web_search` / `fetch_url`），模型连续 12 次搜索被抓成 `Action streak signal: N consecutive other actions`（4 次 Nudge、8 次 Force_judge、12 次 Abort），整轮作废；每次调用在转写区留两行——一行无参数的 `→ web_search`、一行带参数的 `✓ web_search · …`，因为流式 `Tool_call_start` 和事件 `Tool_invoked` 各画一行，而结果只替换最后一行；中止提示打印两遍（`par_code_repl_io` 与 `par_code_repl` 各一遍）；被中止的那轮工具行不折叠，十几行堆在屏上。

**变更后**: `classify_tool` 用一个只读名字规则（`read`/`grep`/`find`/`ls` 之外，`_search`/`fetch_`/`browse`/`lookup`/`query` 也算）把调研类工具归为 `info`，连续调用会重置 action-streak 而不是累加；`render_llm_chunk` 的 `Tool_call_start` 只刷出半行 markdown、不再画工具行，起始行由带参数的 `Tool_invoked` 画；工具行改成按 task id 替换——并行批次里每个结果替换自己那一行，不再是“替换最后一行”；参数记录从“每个工具名一个最新值”改成“每工具一个 FIFO 队列”，调用时按顺序摘下自己的入参，否则并行同批 4 次调用会全部显示最后一次的参数（真机抓帧看到 4 行都是 `web_search · b4`）；`par_code_repl_io` 不再渲染 doom-loop 中止行（`goal_active` 参数随之删除），由 REPL 的取消路径统一打一次；失败调用也走同一个工具行（不再有 `→ name ✗ (0.0ms)` 旧格式）；每轮结束（含中止/报错）调 `flush_tool_block`，工具块立即提交并按 8 行折叠。

**原因**: action-streak 的作用是发现“重复且无进展的行动”，而只读搜索每次带新查询、产出新信息，不是循环；误杀发生在最需要多步检索的调研任务上，代价是整轮结果全部丢掉。工具行重复与中止提示重复属于纯渲染缺陷，会让用户以为一次调用失败了一次、或者以为被中止了两次。

**影响范围**: `lib/par_code_doom_loop.ml`、`lib/par_code_ui.ml|.mli`、`lib/par_code_screen.ml|.mli`、`lib/par_code_repl_io.ml`、`lib/par_code_repl.ml`、`test/test_par_code_doom_loop.ml`、`test/test_par_code_ui.ml`。

**回退方式**: 回退本提交即可；三处分别是阈值分类与渲染顺序，无 schema、config 或 CLI 变更。

**已知限制**: 只读识别基于工具名——一个名字里带 read/search 但会改状态的 MCP 工具会被当 info，不再单独计数。

## [2026-11-19] 转写顺序、重绘频率与触摸滑动残留

**Tag**: Fix

**变更前**: 用户/报错/通知行是直接追加到转写区的，而上一条流式半行与未提交的工具块渲染在转写区之后，所以新消息或告警会跑到旧消息上面；空闲循环每 50ms 无条件重绘整帧，手机上看着持续闪烁；终端把一条鼠标报告拆成几次写入时，失去前导 ESC 的尾巴（`<35;12;4M`）会被当成键入文字落进输入行下限。

**变更后**: `Par_code_screen.append` 先提交待处理内容（流式半行 + 工具块）再追加任何一行，顺序等于发生顺序；帧带签名（`frame_sig`），只有签名变化或有事件时才 `render`，空闲不再重绘；输入空闲改为等待 4ms 静默（上限 30ms），并新增 `drop_mouse_tail` 剔除尾部鼠标报告碎片，CSI 结束符到来时回退误输入的 `[`。

**原因**: 转写区顺序是可信度的底线；每秒 20 次的整帧重绘在手机终端上就是闪烁；输入行冒出 `;12;4M` 之类的字符是明显的坏味道。

**影响范围**: `lib/par_code_screen.ml|.mli`、`lib/par_code_ui.ml`、`test/test_par_code_screen.ml`。

**回退方式**: 回退本提交即可；无 schema / config / CLI 变更。

## [2026-11-19] 改字号（SIGWINCH）把会话打崩

**Tag**: Fix

**变更前**: 用户改终端字号时，Termux 发 SIGWINCH；OCaml 的 `Unix.select` 被信号打断就抛 `Unix.EINTR`，键盘泵里四处 `select` 都没接，异常没人捕获，进程直接死（真机报 `par: internal error, uncaught exception: Unix.Unix_error(Unix.EINTR, "select", "")`，退出码 125）。

**变更后**: 新增 `select_ready` 统一包住 `select`，EINTR 视为“没有数据”，让循环回头重查 `Term.pending`（resize 事件在那里）；`Term.event` 同样捕获 EINTR；写帧被信号打断时把帧签名清空，下一轮重画而不是退出。

**原因**: 改字号是普通操作，不应该丢掉会话；而且它发生在最不可能去看错误输出的界面里，看起来就是“崩了”。

**影响范围**: `lib/par_code_screen.ml`。

**回退方式**: 回退本提交即可。

**同类问题自查（同日）**: 同一类“能弄死会话”的入口又找出三处并一并堵上：① 输入行光标后那段文字未经 `sanitize_text` 就进了 `I.string`（粘贴/输入含控制字符就会抛）；② `wrap_runs` 的 `Malformed` 分支把非法 UTF-8 字节原样交给 notty（曾报 `Notty: control char: U+80` 直杀界面），现在直接丢掉；③ `render` 只接 EINTR，帧构建里任何其它异常都会终止进程，现在一律当“丢一帧”处理并清签名重画。另外确认：全库只剩 `par_code_snapshot.ml` 一处 `Unix.read`，已带 EINTR 重试；终端缩到 12×6 仍不崩（内容被裁切）；转写条目渲染前现在统一过 `sanitize_text`。

## [2026-11-19] 去掉转写区的 110 列上限与居中留白

**Tag**: Design

**变更前**: v0.15.2 给转写区定了 110 列可读宽度，宽终端上左右留白居中。当时只考虑了“长行不好读”的排版经验，但这个工具的主内容是代码、日志、diff 和表格，它们需要宽度；同时输入框与状态栏是满宽的，转写区缩在中间造成版面对不上，平板上尤其明显。

**变更后**: `content_cols = max 8 (width - 2)`，`content_margin` 删除，正文按「左留 1 列 gutter + 右留 1 列滚动条」铺满窗口。

**原因**: 用户明确要求去掉（“当然去掉”）；满宽与 opencode、Claude Code 这类工具的版面一致。

**影响范围**: `lib/par_code_screen.ml`。

**回退方式**: 回退本提交即可；无持久化或配置变更。

**已知限制**: 极宽窗口（>200 列）上纯段落文本行依旧会很长；若以后想区分“正文限宽 / 代码满宽”，需要在渲染层标注内容类型，不在本次范围。

## [2026-11-19] 矮窗口版面挤压与滚动无上限

**Tag**: Fix

**变更前**: 帧的固定行（标题 2 + 输入 1–6 + 输入框边 2 + 菜单 6 + 状态栏 1）是硬编码的，小于约 12 行时输入行和状态栏被挤到屏幕之外（40×8 开菜单、6 行多行输入时都发生过），你看不到自己在打什么；拖动滚动只累加不封顶，拉过去之后往下拖第一下“像卡住了”。

**变更后**: 按行数预算分配空间：输入行与状态栏优先，剩余行依次给标题、输入框边框、菜单（最多 3–6 行）、正文（至少 1 行）；输入行高度不超过 `h-4`；帧绘制前把 `scroll` 夹在 `total - body_h` 内。

**原因**: 大字号/分屏是很常见的用法，版面不能被固定行数弄崩成一屏只有菜单。

**影响范围**: `lib/par_code_screen.ml`。

**回退方式**: 回退本提交即可。

**验证**: 40×8 开菜单时输入行与状态栏可见；60×12 下三行多行输入正常；/help、/cost、/session 在 60×12 正常渲染；单测与构建退出码 0。

## [2026-11-19] 改字号后转写内容重新换行

**Tag**: Fix

**变更前**: 转写条目存的是“按当时列宽渲染好的 notty 图像”，改字号（窗口宽度变了）后旧行不会重排，窄回来时右侧被裁切——去掉 110 列上限后这个问题更明显。

**变更後**: 条目改为保存**源图像 + 按列数缓存的渲染结果**（`render_cache`）；绘制时按当前 `content_cols` 重渲染，宽度变了才重算。超长图像的 60 行截断也从“写入时”挪到“绘制时”（新增 `Capped` 条目），否则截断会绑死在一个宽度上。工具块同样改为存源图像、绘制时渲染。

**原因**: 改字号是常见操作，被裁切的内容等于丢信息。

**影响范围**: `lib/par_code_screen.ml`。

**回退方式**: 回退本提交即可；无持久化变更。

**验证**: proot 真 TUI：140 列写入长句 → 缩到 60 列，用户消息与回答都重新换行（不再裁切），进程存活；构建与单测退出码 0。

**已知限制**: 转写区内容是在写入时按当时的列宽渲染的，改字号后旧行不会重新换行（新宽度更窄时右侧会被裁切）；重排需要把转写条目改为保存源图像、绘制时再渲染，留到下一步。

## [2026-11-03] v0.9.0 范围裁决：self-improvement，执行级 best-of-N 推迟

**Tag**: Scope

**变更前**: README/STRATEGY 承诺 v0.9.0 = self-improvement（`/dream` + `/distill` + 自定义 slash 命令），但 `docs/v0.8.0-ROADMAP.md` 决策 4 把执行级 best-of-N（每候选一个 worktree、胜者 diff 回灌）也推迟到 v0.9.0；两处范围来源冲突，且 v0.9.0 没有规格文件。

**变更后**: v0.9.0 = self-improvement；执行级 best-of-N 推迟到 v0.10+，触发条件仍是“用户频繁要求换个实现再来一版”。规格落到 `docs/v0.9.0-ROADMAP.md`（R1 决策 1..7）；实施顺序 W0/W1（skill 发现 + 自定义 `/命令` + `/skills`）先行，W2 `/distill`、W3 `/dream` 随后。版本号仍为 0.8.2，发布时才 bump 0.9.0。

**原因**: README/STRATEGY 是对外承诺；执行级 best-of-N 的退役条件尚未出现，且它需要先解决 worktree 脏工作区基线，属于更高风险的范围扩张。self-improvement 直接复用 SDK 已有的 `Skill_loader` / `register_skill` 与记忆层，增量明确、可回退。

**影响范围**: `docs/v0.9.0-ROADMAP.md`（新）、README roadmap 行、CHANGES（发布时）、STRATEGY、DECISIONS、AGENTS（新模块/命令）；实现从 `main`（`7130653`）切分支，发布前不 bump 版本。

**回退方式**: 删除 v0.9.0 ROADMAP 与相关实现，范围回到“未定”；执行级 best-of-N 的推迟记录保留，作为后续触发条件。

**已知限制**: PAR 0.12-beta 的 `skill_descriptor.body_path` 没有运行时消费者，par-code 自己读正文；Auto/Keyword 用户 skill 默认不启用（`skills_auto_activate` 随 W4 补）；`/skills reload` 对已注册 id 的 frontmatter 变更需要重启（SDK 没有公开的 unregister/replace）；`/dream`/`/distill` 的辅助 LLM 调用成本暂不计入 turn 级 `/cost`。

## [2026-11-03] v0.8.2：清理真机审计的 P2（交互噪声与死指标）

**Tag**: Release

**变更前**: v0.8.0 真机审计留下 7 条 P2：① 连续 4 次正常 bash 调用被 doom-loop 的 action-streak 判成循环；② 流式文本与工具状态行粘连（`now.Now running`），因为 markdown 行缓冲在工具事件前没有刷出；③ `/cost` 的 `tool_invocations_total`、`events_published_total`、`tools_visible` 恒为 0；④ 手动 `/checkpoint` 顺带触发一次记忆提取；⑤ `session list/fork/show` 反复打印 `[migration] 0 of 33 legacy conversations ...`；⑥ `par plan list`、`/help`、`/cost` 的两列表格行间多空行；⑦ bash 拒绝 `$((...))` 算术展开。

**变更后**: action-streak 排除 `bash` 与编辑类工具（它们分别由 bash_retry / edit_repeat 负责），其余非 info 工具的连续计数保持不变；`Par_code_ui_markdown` 新增 `has_pending`，`Par_code_ui` 在渲染任何工具/状态行前先刷出 pending markdown 行，`Tool_call_start` 改为独占一行；`/cost` 在事件回调里对 `Tool_invoked` 调用 `Runtime.record_tool_invocation`（每个工具调用一次，bash 不重复计），`tools_visible` 由主 agent 的去重工具数实时计算，SDK 从未递增的事件/预算计数器不再展示；手动 `/checkpoint` 传 `~extract:false`，周期 checkpoint 仍保留提取；迁移提示只在真正迁移了行时打印；表格行不再内嵌 `\n`，由 `render_line` 统一补一个行尾换行。

**原因**: 这些 P2 单条不致命，但会让用户误判 agent 在死循环、把正常的工具调用看成坏掉的指标、或在保存 checkpoint 时意外等待一次提取。action-streak 的误报最危险——它会在普通“读-改-跑”工作流里触发 Nudge/Force_judge，甚至 Abort。表格多空行和流式粘连则直接影响可读性。

**影响范围**: `lib/par_code_doom_loop.ml`、`lib/par_code_ui_markdown.ml|.mli`、`lib/par_code_ui.ml`、`lib/par_code_repl_io.ml`、`lib/par_code_repl.ml`、`lib/par_code_checkpoint.ml|.mli`、`lib/par_code_max_mode.ml`、`lib/par_code_session.ml`、`test/test_par_code_doom_loop.ml`、`test/test_par_code_ui.ml`、`test/test_par_code_repl.ml`、`test/test_par_code_session.ml`、`dune-project`、`test/test_par_code.ml`、`par_code.opam`、README/CHANGES/STRATEGY/AGENTS。

**发布**: 版本号 `0.8.2`（`dune-project` + 版本断言 + 重新生成的 `par_code.opam`），tag `v0.8.2` 发布；三个平台产物由 release workflow 构建。

**回退方式**: 回退本提交即可；无 schema、config 或 CLI 变更。`/cost` 会重新显示 SDK 的原始指标列表（含恒零项）。

**已知限制**:
- **bash `$((...))` 仍会被拒**：这是 PAR 0.12-beta 的 `Bash_blacklist` 中 `dollar-paren` 正则 `\$\(.*\)` 的误匹配（它本意是拦 `$(...)` 命令替换）。par-code 按项目规则不改 PAR；已记录为上游反馈，建议把正则收窄到 `\$\([^()]` 或单独解析算术展开。
- **`/cost` 的 tool_invocations 口径**：只统计主 agent 与 max-mode 候选的 `Tool_invoked`；checkpoint/extractor/judge/selector 等辅助调用与 delegate 子 agent 的内部工具调用不计入，这与原有“excludes async checkpoint/extraction calls”的说明一致。
- **SDK 指标缺口**：`events_published_total` / `events_dropped_total` 在 0.12-beta 中从未递增；`tools_visible` 仅在配置了 `max_tool_schema_tokens` 时由 SDK 填充。par-code 不再展示这些死值，等上游补上计数后可恢复。

## [2026-11-03] v0.8.1：真机走查后的会话韧性修复

**Tag**: Release

**变更前**: v0.8.0 用安装版 + 真实 provider 做完整走查，发现四个会打断会话的 P0：① 未知模型被 PAR 按 8000 token 窗口处理，截断历史时留下孤立 tool result，provider 返回 400(2013)，且 par-code 把截断后的 recovered conversation 落库，会话永久损坏；② 默认配置下 `recall_memory` 无条件走 embedding（`embedding_model=None` 也建了 embedding_fn），每次卡 ~130s；③ 模型一次 `arguments: null` 的 tool call 会让之后每轮都 400；④ doom-loop 把失败的 `edit`/`write`/`apply_patch` 归一化成相同空输出，6 次失败就中止整轮。

**变更后**: 新增 `par_code_payload.sanitize`，在 invoke 前、错误恢复、会话恢复与落库前删除孤立 Tool、把非对象 tool_call 参数规范成 `{}`；新增 `context_window_tokens` 配置（默认 128000），所有 agent 传 `~context_window_override` 并设 `~context_strategy:None`，让 SDK 用主模型摘要；仅当 `embedding_model` 非空时才向 memory 层传 embedding_fn；doom-loop 的 edit-repeat 只统计成功编辑，非 goal 中止文案改为 turn。P1 一并修复：plan_submit 覆写草稿（一次只留一个 plan 文件）、fork 前缀改查 conversations 表、UTF-8 安全截断、apply_patch 多文件段头提示、`/dev/null` 白名单、`--db-uri` 真正生效、Ctrl+C 在流式回调里本地中止。

**原因**: 这些不是边角问题——前两个能让用户的会话在正常长度下直接不可用，第三个只需模型偶发一次畸形参数，第四个会让普通补丁任务被误杀。走查证据（payload dump、events、DB 中的孤立 tool result）表明根因在 par-code 的装配层与错误恢复策略，不在模型。

**影响范围**: `lib/par_code_payload.ml|.mli`（新）、`lib/par_code_config.ml`、`lib/par_code_config_wizard.ml`、`lib/par_code_setup.ml`、`lib/par_code_repl.ml`、`lib/par_code_repl_io.ml`、`lib/par_code_plan_tools.ml|.mli`、`lib/par_code_session.ml|.mli`、`lib/par_code_doom_loop.ml`、`lib/par_code_approvals.ml`、`lib/par_code_ui.ml`、`bin/main.ml`、测试与文档。

**回退方式**: 删除 tag `v0.8.1`，版本号退回 `0.8.0`。`context_window_tokens` 缺省时仍按 128000 处理；旧配置文件无需迁移。

**已知限制**: Ctrl+C 流式中止依赖“下一个 chunk 到达”，慢 provider 仍可能等待数秒；PAR 的 cancellation token 本应在流式回调中生效，上游修复后可移除本地 abort。`context_window_tokens` 的默认值 128000 是保守选择，具体模型窗口需用户按 provider 设置。

## [2026-11-02] v0.8.0 发布：max mode 落地，并经独立代码评审修正会话污染

**Tag**: Release

**变更前**: 每回合只有单路 `Runtime.invoke`。v0.8.0 的 max mode 实现已合入 `main`（只读候选 fan-out + selectors 分流），但版本号仍是 `0.7.5`，且候选跑在包装 prompt（策略角度 + 用户请求）上——胜出候选的会话被接管时，这段包装会作为“用户原话”写进会话存档、checkpoint 与记忆提取。

**变更后**: 版本号 `0.8.0`（`dune-project` + 版本断言 + 重新生成的 `par_code.opam`），tag `v0.8.0` 发布。发布前跑了一轮独立代码评审（外部 reviewer 逐行读 diff + 自跑 build/test），提出 1 条 HIGH：会话污染。修复方式是在接管前把胜出会话里最后一条 user 消息重写回用户原话（`Par_code_max_mode.restore_user_message`），并补了三条单测；真机验证：存储的会话里 `assigned angle` 为 0 命中、用户原话保留。同轮评审的 4 条低危项也一并处理：去掉无意义的 `Eio.Semaphore`（fiber 数就等于上限）、`truncate` 改成 UTF-8 边界安全、候选全都因取消而失败时直接返回取消而不是再发一次注定失败的 invoke、删掉两条镜像实现细节的垃圾测试。

**原因**: v0.5.4 的教训是“测试全绿不等于功能可用”，所以发布门禁包含独立评审 + 真机走查。本次评审价值在于抓到了单测无法发现的问题：单测断言的是“会话被接管”，而没断言“接管后的会话里用户说了什么”。走查还确认了两件与产品无关但会误伤验证的事：审计脚本没应答 bash 审批提示时会看起来像“卡住”，以及在回合尾部立刻 kill 会丢掉最后一次 `save_conversation`。

**影响范围**: `dune-project`、`test/test_par_code.ml`（版本断言）、`par_code.opam`（生成物）、`lib/par_code_max_mode.ml|.mli`（restore + 移除 semaphore/copy）、`lib/par_code_selector.ml`（UTF-8 截断）、`lib/par_code_repl.ml`（接管前重写 + 取消检查）、`test/test_par_code_max_mode.ml`、README/CHANGES/STRATEGY/AGENTS/ROADMAP 五份文档。

**回退方式**: 删除 tag `v0.8.0` 并把版本号退回 `0.7.5`；`max_mode` 默认关闭，退回后行为与 v0.7.5 一致（新增字段缺省即旧行为）。

**已知限制**:
- **Severity**: LOW（MINOR 发布，max mode 默认关闭）。
- 候选偶尔会被上游 provider 拒绝（已知的瞬时 400 / tool-id 误判类），此时该路候选计入“failed”并在状态行与逐条警告里明示，其余候选继续；这条路径在本次走查里真实出现过。
- 执行级 best-of-N（每候选一个 worktree）仍推迟到 v0.9.0（写冲突风险，退役条件在 ROADMAP §3）。

## [2026-11-01] v0.7.5 发布：SDK 0.12-beta 落地并经真机 dogfood 验证

**Tag**: Release

**变更前**: 工作树已含 v0.7.5 的全部实现（地板升级、`apply_patch` 采纳与提示、完整 bash 输出、五个安装点钉 tag），版本号仍是 `0.7.4`，且 `apply_patch` 只在单元测试层面被验证过——没有任何一次真机模型调用证明它在这条接线里真的能改文件。

**变更后**: 版本号 `0.7.5`（`dune-project` + 版本断言 + 重新生成的 `par_code.opam`），tag `v0.7.5` 发布。发布前用真机 provider 做了一次 dogfood：模型对两个文件发起**一次** `apply_patch`，返回 “2 files changed, 2 insertions, 0 deletions”，两文件首行注释均正确落盘。dogfood 学到的两件事已固化为测试：单文件与多文件补丁都必须真的改到工作区文件。

**原因**: v0.7.4 的教训是“发布前没在真实环境验证”会把缺陷拖到 CI 才暴露；`apply_patch` 是本版唯一的新能力面，它的价值等于“模型能用它改对文件”，只能用真机调用证明。dogfood 还暴露出一条真实格式约束（多文件补丁需要 `diff --git` 分段头，否则第二个文件头会被当作 hunk 内容吞掉），这正是测试该钉住的行为。

**影响范围**: `dune-project`、`test/test_par_code.ml`（版本断言）、`par_code.opam`（生成物）、`test/test_par_code_setup.ml`（新增两条 `apply_patch` 落盘测试）、README/CHANGES/STRATEGY/DECISIONS 四份文档的状态同步。

**回退方式**: 删除 tag `v0.7.5` 并把版本号退回 `0.7.4`；本版无新增运行时逻辑，回退不影响上一版行为。

**已知限制**:
- **Severity**: LOW（PATCH 发布，无破坏性变更）。
- 多文件补丁必须带 `diff --git` 分段头；裸拼两段 `---`/`+++` 会被解析成 hunk 内容（SDK 解析器行为，par-code 侧只能钉格式并写进测试）。
- 端到端验证覆盖一次双文件补丁；更复杂的补丁形状（重命名、删除、超大上下文）仍只有单元测试覆盖。

## [2026-11-01] SDK 地板升到 0.12-beta：采用新能力，并让构建可复现

**Tag**: Architecture

**变更前**: par-code 的 SDK 地板是 `(par (>= 0.10.0))`，而安装路径（CI、release、Linux bundle Dockerfile、macOS 构建脚本、源码安装器）各自把 PAR 钉在**上游分支 tip**——同一个 par-code tag 的两次构建可以产出两个不同的二进制，上游的任何变化（包括新增必填 record 字段）会在不经 par-code 任何评审的情况下直接让构建失败。v0.7.4 首次发布就是这么失败的（三个平台全红于 `Some record fields are undefined: max_tool_schema_tokens`）。

**变更后**: 地板升到 `(par (>= 0.12.0-beta.20261023))`（PAR 的发布 tag），五个安装点统一钉该 tag。同步完成三处必修（两处 `runtime_config` 字面量补必填字段、一处 `Types.event` 穷举匹配补新构造子 arm）。随升级**零代码**获得 `apply_patch` 内置工具，并在默认 system prompt 里给出它与 `edit` 的分流指引。同时把 doom-loop 检测器的"编辑类工具"判定扩展到 `apply_patch`——否则改用补丁的 agent 循环会漏检。

**原因**: 上游已经能单方面弄坏 par-code 的构建，而"上游更新了"这种变化此前完全绕过 par-code 的评审与验证。把依赖钉到 tag 把"可复现"变成构建的默认属性；把地板升级变成一次有意识、有测试、有版本的迁移，则是让"上游新能力"能被真正吃下（`apply_patch`、完整 bash 输出），而不是每次构建被动接受。

**影响范围**: `dune-project`（地板约束）、`lib/par_code_setup.ml`（`runtime_config` + planner 工具白名单常量）、`lib/par_code_ui.ml`（事件匹配）、`lib/par_code_doom_loop.ml`（编辑类工具判定）、`lib/par_code_config.ml`（system prompt 指引）、五个安装点（CI/release/Dockerfile/macOS 脚本/安装器）、README/CHANGES/AGENTS 文档。

**回退方式**: 地板回退到 `0.10.0` 并把安装点的 tag 改回 `v0.10.0`；三处必修是加性的（补字段 / 补 arm），随 SDK 降级需一并去掉；prompt 指引与 doom-loop 判定可独立回退。

**已知限制**:
- **Severity**: LOW（行为面为增量）——新工具默认可见是行为变化，靠 prompt 指引分流。
- 地板指向一个 **beta** 版本（PAR 尚无稳定版）。**退役触发**：PAR 发布 0.12.0 稳定版后切到 `>= 0.12.0` 并去掉 beta 说明。
- `apply_patch` 的原子性覆盖"逻辑补丁"，不覆盖"单文件写到一半崩溃"；同文件重叠补丁 last-writer-wins（与 `write`/`edit` 同约定）。
- bash 输出变完整后，doom-loop 的判据更准，**可能出现以前没有的拦截**（修复带来的行为变化，不是回归）。

## [2026-11-01] 渐进式工具加载不进本版：开关语义为空

**Tag**: Architecture

**变更前**: 规划 v0.7.5 时打算把 PAR 0.11 的渐进式工具加载（`runtime_config.max_tool_schema_tokens` + `tool_search` 元工具）做成一个配置开关（`tool_schema_budget`），默认关闭、用户可选。

**变更后**: 该开关不进 v0.7.5，`max_tool_schema_tokens` 固定为 `None`（关闭）。缺口作为 PAR SDK feedback 归档（要求面向消费者的声明式分类入口）。

**原因**: 核读实现后发现该开关**语义为空**：`Tool_registry.register`（即 `Runtime.register_tool` 走的路径）把工具固定放进 `Always` 层（`tool_registry.ml:21`），只有 `register_searchable` 才进 `Searchable` 层（`:29`）；开预算时 runtime 只把 `tool_search` 自己注册成 searchable（`runtime.ml:705-709`），而引擎的渐进模式只隐藏 `Searchable` 层工具（`engine.ml:646-680`）。par-code 的全部内置工具都走 `register_tool` → 全在 `Always` 层 → 开预算的结果是**没有任何工具被隐藏、token 也省不到**。一个"用户以为开了在省 token"的空开关比没有开关更糟。

**影响范围**: v0.7.5 范围（`lib/par_code_setup.ml` 的 `max_tool_schema_tokens = None`）；所有想用渐进式加载的 PAR 消费端普遍受影响（同一条 feedback 已归档到 `docs/DECISIONS.md` 的 PAR SDK Feedback 条目）。

**回退方式**: 该字段与接线都在 PAR 侧；par-code 侧只需把 `None` 换成一个配置项即可重新开放。

**已知限制**:
- **Severity**: LOW（无行为变化）——本版不提供该能力。
- **退役条件**：① PAR 提供声明式分类（哪些内置工具可被检索）；或 ② par-code 决定自定义分层并接受"检索失败就丢核心工具"的风险。届时重新评估放在 v0.8.0 还是 v0.9.0。

## [2026-10-30] v0.7.4 released — provider-error resilience

**Tag**: Release

**变更前**: v0.7.3 已发布，main 上挂着 3 个已推送但未发版的提交（provider 400(2013) 调查结案、上下文裁切后孤儿 tool result 修复、provider payload 调试 dump）；测试套件自 2026-08-26 起实际为红（`prune_plans` 测试夹具把硬编码日期当"最近"），但此后没有 CI 运行，因此无人发现；CI 与 release 把 PAR SDK 钉在**分支 tip**，同一个 par-code tag 的两次构建可能产出不同二进制。

**变更后**: v0.7.4 发布。上下文裁切不再把孤儿 tool result 发给 provider；provider 拒绝类 invalid_input 会把会话 dump 到 `~/.par/debug/`，任何复现都可字节级举证；CI 与 release 改为钉 PAR `v0.10.0` release tag（本次验证所用的 SDK 版本），产物可复现。发布前审计修复 2 个 P1 + 2 个 P2，其中 P1 之一就是那个潜伏约四周的红测。

**原因**: 这批修复合在一起构成同一个主题——"provider 报错时，par-code 必须能自证发生了什么"。孤儿 tool result 是 provider 侧 400 (2013) 的唯一已知触发条件，而 payload dump 是把下一次复现变成可举证事实的手段；两者都直接服务于"错误可诊断"。产物可复现则是发布纪律问题：分支 tip 钉法让上游变化绕过 par-code 的任何评审直接进产物。

**影响范围**: `lib/par_code_repl.ml`（dump 加固）、`test/test_par_code_payload_dump.ml`（写路径覆盖）、`test/test_par_code_plan_tools.ml`（夹具按时钟生成）、`.github/workflows/{ci,release}.yml`（SDK pin）、`dune-project` + `test/test_par_code.ml`（版本）、CHANGES/README/STRATEGY/DECISIONS 文档同步。

**回退方式**: 版本号可回退（把 `dune-project` 改回并重建）；CI 的 SDK pin 可改回分支 tip（代价是回到不可复现状态）；dump 加固与测试为纯增量，删除即回到原行为。

**已知限制**:
- **Severity**: LOW（无新功能面）— 本版是修复版，不引入新交互面。
- 真机 LLM 走查本轮**未做**（会消耗 provider 额度）；v0.7.4 的三条声明现在全部有自动化覆盖，按审计技能的分层规则不属于必须走查的类别。
- payload dump 的写路径虽有测试，但**从未在真实 provider 拒绝中触发过**（按设计，它是复发时的取证手段，不是常规路径）。
- 本机 opam switch 的 PAR 仍钉在本地仓库 `main`（已装版本为 0.10.0，与 CI 现在钉的 `v0.10.0` 一致）；若有人执行 `opam upgrade par`，本地会跳到 0.12-beta 并因新地板字段而编译失败——这正是 v0.7.5 要处理的升级。

## [2026-10-22] PAR SDK Feedback: 工具分层没有面向消费者的声明式分类入口（渐进式加载对消费端无效）

**Tag**: PAR SDK Feedback

**变更前**: par-code 规划采纳 0.11+ 的渐进式工具加载（`runtime_config.max_tool_schema_tokens` + `tool_search` 元工具）时核读实现，发现三层事实：① `Tool_registry.register`（即 `Runtime.register_tool` 走的路径）把工具固定放进 `Always` 层（`lib/core/tool_registry.ml:21`），只有 `register_searchable` 才进 `Searchable`（`:29`）；② 开预算时 runtime 只把 `tool_search` 自己 `register_searchable`（`lib/core/runtime.ml:705-709`），**不会**把任何内置工具分类；③ 引擎的渐进模式只隐藏 `Searchable` 层工具（`lib/core/engine.ml:646-680`）。因此消费端把 `max_tool_schema_tokens` 设成 `Some n` 的结果是：没有任何工具被隐藏、token 也省不到——一个语义上"开了等于没开"的开关。par-code 的全部内置工具都走 `Runtime.register_tool`（`lib/par_code_setup.ml:214-232`），全部落在 `Always` 层。

**变更后**: 已 filed upstream。建议最小正确修复（按优先级）：① 给 `runtime_config` 一个声明式分类（如 `searchable_tools : string list` 或按工具类别的默认分层策略），由 runtime 在注册时据此调用 `register_searchable`，避免消费端逐个 `set_layer`；② 或明确文档化"渐进式加载要求消费端把工具注册为 searchable"，并在 `register_tool` 上给出 `?layer` 参数；③ 至少让 `tool_search` 在"无任何 searchable 工具"时给出可诊断的提示，而不是静默无效果。消费端当前可达的手工路径是 `Runtime.tool_registry rt`（`runtime.mli:516`）+ `Tool_registry.set_layer`，但把 `bash`/`write` 这类核心工具藏到可能失败的检索后面是产品决策与风险，不该由 SDK 静默承担。

**原因**: 渐进式加载的价值在于把工具描述符的 token 成本降下来，而成本只来自"被隐藏的那部分"。当前分层模型把"注册"和"可见性策略"绑死在 `Always` 上，导致这个特性对消费端**默认无效**——文档写得像是开箱可用，实现上却要求消费端先做一遍没有产品依据的分层决定。par-code 因此把该开关移出 v0.7.5（见 `docs/v0.7.5-ROADMAP.md` 决策 5），而不是"默认关闭地暴露一个死开关"。

**影响范围**: par-code v0.7.5 范围（已移出，不阻塞）；任何想用渐进式工具加载的 PAR 消费端。PAR 侧的 `Tool_registry` 与 `runtime_config` 公开接口。

**回退方式**: N/A（filing only — PAR SDK source change needed）。

**已知限制**:
- **Severity**: MEDIUM — 不是 bug，是特性未接线到消费端；开箱无效比没有该特性更误导。
- par-code 侧的处置已定：本版不做，等上游给出声明式分类或产品决策明确后再评估（退役条件已写入 ROADMAP 决策 5）。
- 另一条相关但独立的上游事实：`Image_block` 新增 `detail : string option [@default None]` 只影响 JSON 解码，不影响 record 构造（par-code 从不构造 image block，无影响）——这一点 PAR 自己的 CHANGES 表述为"直接构造 `Image_block` 的代码必须补 `detail = None`"，准确但不完整，容易让消费端误以为存在构造期破坏。

## [2026-10-22] 构建可复现化：PAR SDK pin 从分支 tip 改为发布 tag

**Tag**: Infrastructure

**变更前**: CI 与 release workflow 都以 `opam pin add par https://github.com/jcz2020/par.git -y` 把 PAR SDK 钉在**默认分支 tip**（`.github/workflows/ci.yml:29`、`.github/workflows/release.yml:137`）；本机 dev switch 同样钉在本地仓库的 `main`（`git+file:///root/dev/PAR#main`）。实测后果：① 已发布二进制不可复现——v0.7.3 的构建取的是 2026-08-17 那一刻的 PAR tip；② **本地与 CI 不是同一份 SDK**——本地 PAR `main` 领先 origin/main 3 个提交（`ff8e31c`、`7b647cd`、`bfb4691`）且有 8 个未提交改动，CI 看不到这些；③ 上游任何变化会在下次发版时静默进入 par-code 构建，无需 par-code 改任何代码。

**变更后**: （v0.7.5 实施时落地）CI 与 release 的 pin 改为带 tag：`opam pin add par https://github.com/jcz2020/par.git#v0.11.0-beta.20261013 -y`（保留现有 `rc -ne 31` 容错），发布说明记录 SDK 版本；本地 switch 也钉到同一 tag。地板约束从 `(par (>= 0.10.0))` 提到 `(>= 0.11.0-beta.20261013)`。

**原因**: 依赖钉在分支 tip 意味着"同一个 par-code tag 的两次构建可以是两个不同的二进制"。这类不可复现性在出问题时无法定位（是 par-code 变了还是 SDK 变了？），也让"上游已更新"这类变化绕过 par-code 的 review 直接进产物。PAR 已经有可用 tag（`v0.11.0-beta.20261013`、`v0.10.0` …），且未发布到公共 opam 仓库（只能源码安装），所以 tag 是当前唯一能做到可复现的钉法。

**影响范围**: `.github/workflows/ci.yml`、`.github/workflows/release.yml`、`dune-project`（依赖约束）、本机 opam switch 的 pin、发布说明模板。不改 par-code 运行时代码。

**回退方式**: pin 改回不带 tag 的分支 tip 即可（一条命令），代价是回到不可复现状态。

**已知限制**:
- **Severity**: MEDIUM — 不影响功能，影响可诊断性与发版可信度。
- pin 到 tag 后，PAR 出新 tag 需要手动跟进（有意为之：可复现性优先）。复核节奏 = 每次 par-code 发版前看一次 PAR 有无新 tag。
- 钉 tag 意味着 par-code 的 SDK 地板暂时指向一个 **beta** 版本（PAR 尚未发布稳定版）。**退役触发**：PAR 发布 0.11.0 稳定版后，把地板切到 `>= 0.11.0` 并在 README 说明不再需要 beta 地板；若 PAR 发布到公共 opam 仓库，改用 `opam install par.<version>` 版本约束。

## [2026-10-21] PAR SDK Feedback: 并发原语缺会话维度 + invoke_async 缺 save/update_current

**Tag**: PAR SDK Feedback

**变更前**: par-code 规划 v0.8.0（max mode / Best-of-N）时，核读 PAR SDK 并发能力，发现两块缺口：① `Runtime.invoke_parallel` 的分支是**无状态** `Agent_call`（`workflow_engine.ml:141-157`：`Engine.run_agent` 收 prompt、产出 `{text, tool_calls}` JSON），返回类型 `parallel_invoke_result.successes : (agent_dispatch_spec * Yojson.Safe.t) list`（`runtime.mli:13-17`）——**拿不到分支的 conversation**；`agent_dispatch_spec`（`runtime.mli:5-11`）也没有 per-branch conversation 入口。② `Runtime.invoke_async`（`runtime.mli:275-289`）没有 `?save` / `?update_current` 参数，而 `Runtime.invoke` 的 `~update_current` 默认 `true`（`runtime.mli:1180`）→ 并发调用会写 `rt.current_conversation`（`runtime.ml:1153`/`1168`），虽有 mutex（`runtime.ml:100-102`）但语义仍是 last-writer-wins。

**变更后**: 已 filed upstream。建议最小正确修复（按优先级）：① 给 `agent_dispatch_spec` 加可选 `?conversation`，并让 `parallel_invoke_result.successes` 携带分支的 `invoke_result`（含 conversation），使"同一会话的 N 个候选 + 选出胜者并接续"成为一等能力；② 给 `Runtime.invoke_async` 补 `?save` / `?update_current`（与 `invoke` 对齐）。备选（若 ① 成本过高）：新增 `Runtime.invoke_parallel_conv` 便利 API，语义 = 并发跑同一 agent 的 N 份会话副本、返回各分支会话。

**原因**: "并行多 agent" 与 "同一会话的 N 个候选" 是两种不同的并行语义。PAR 现有 `invoke_parallel` 只覆盖前者（`docs/sdk/parallel.md` 也自述为 "run N agents in parallel and merge"）。max mode 这类场景——同一请求、同一上下文、多个候选、胜者接续——在 SDK 层没有对应原语，只能由应用侧自行编排，把"并发正确性"风险留给每个应用重复解决。

**影响范围**: par-code v0.8.0 max mode（本次按应用侧编排实现，不阻塞）；PAR SDK 侧的 workflow `Agent_call` 步骤（若采纳 ① 则需同步支持分支会话）。注意：PAR 0.11.0-beta 已把 `current_conversation` 改为 mutex 保护，方向正确，但未解决"分支会话不可取回"的语义缺口。

**回退方式**: N/A（filing only — PAR SDK source change needed）。

**已知限制**:
- **Severity**: MEDIUM — 不是 bug，是能力缺口；影响所有"并发 + 会话接续"场景。
- par-code 侧的临时路径已定：`Runtime.invoke` + 每候选独立会话副本 + `~update_current:false ~save:false` + par-code 自己 fan-out（Eio fiber + Semaphore + 共享取消 token）。该路径在 PAR 0.10.0（当前已装版本）即可工作，不依赖上游改动。
- **Retirement trigger**: PAR 具备会话级并发原语后，par-code 的自编排 fan-out 退役，切换到 SDK API。

**2026-11-02 复核（SDK `v0.12.0-beta.20261023`，即 par-code 当前地板）**: 两条缺口在最新 tag 上都没修——`runtime.mli:315-329` 的 `invoke_async` 依旧没有 `?save` / `?update_current`；`runtime.mli:484` 的 `invoke_parallel` 签名未变，`agent_dispatch_spec`（`:5-11`）仍无 conversation 入口，`parallel_invoke_result.successes`（`:13-17`）仍是 `(agent_dispatch_spec * Yojson.Safe.t) list`。同日 `Runtime.invoke`（`:293`）仍带 `?update_current`（`:306`）与 `?save`（`:307`），应用侧编排路径继续可用。下方 5 条缺陷本次未逐条重跑复现，只标注“未见修复”。

**附：同一次核读发现的其余上游缺陷（同一 feedback 条目）**

1. **`docs/sdk/parallel.md` 与源码多处不符**（文档页多处描述的是"设计意图"而非实际行为）：`:63-64,72` 声称结果含 `cancelled` / `duration` 字段——源码里只有 `successes` / `failures` / `merged`；`:129` 声称未传 `merge_fn` 时结果被包成 JSON 列表——实际 `merged = None`；`:101` 声称 `Fail_fast` 会取消其余分支——实际不取消，只是整批返回 `Error`；`:96,102` 声称 `Conditional` 会执行 `on_failure` 步骤——实际从未执行（等价 `Continue_on_failure`）；`:268` 声称内部构造 workflow `Parallel` 节点提交——实际直接 fork fiber 跑 `execute_step`，无 workflow run、无 `workflow_run_id`；`:9,150` 声称每 agent 独立 tool registry——只有带 `workspace = Some _` 的 spec 才有独立 registry，否则共用一个。
2. **`failure_policy = Conditional` 在两条路径上语义不一致**：`invoke_parallel` 便利 API 直接忽略 `on_failure`（`runtime.ml:2085-2086`，`Conditional _ -> Result.Ok { successes; failures; merged }`），而 workflow `Sequential` 路径会正常执行它（`workflow_engine.ml:300-303`）。同一个 `failure_policy` 类型（`types.ml:1216-1219`）在两处行为不同，且文档只描述了会执行的那一种——按 `invoke_parallel` 文档使用 `Conditional` 的应用会静默拿到错误行为。
3. **`agent_dispatch_spec.blocking_approval` 字段全库无人读取**：`runtime.mli:10` 自标 "reserved for v0.8.1"，实际任何分支都不消费它。
4. **PAR 自己的 changelog 注记过期**：`CHANGES.md:309` 称 `invoke_parallel` 不捕获 per-branch `Engine.Approval_pending`，实际已捕获（`runtime.ml:2016-2053`；已装 0.10.0 同样，`_opam/lib/par/core/runtime.ml:1809`）。后果：因审批挂起而中断的分支会以 `successes` 里的 `{"status":"suspended"}` 形式出现，而不是 `failures`——合并/消费侧必须显式过滤，否则会把"挂起标记"当成答案。
5. **部分结果的前提条件未文档化**：取消后能否拿到部分结果，取决于等待方 fiber 是否存活（`Eio.Promise.await` 是取消点）——若取消 token 的 switch 覆盖了调用方，`invoke_parallel` 直接不返回。

以上 5 条不阻塞 par-code v0.8.0（我们不使用 `invoke_parallel`），但会让任何按文档使用该 API 的应用踩坑，建议上游一并修正。

## [2026-10-21] v0.8.0 max mode 架构决策：候选只读 + 会话副本 fan-out

**Tag**: Architecture

**变更前**: par-code 每回合只有单路 `Runtime.invoke`（`lib/par_code_repl.ml:515`），一条思路一条实现。judge agent 判的是"goal 是否达成"（`lib/par_code_judge.ml`），不参与"哪个方案更好"。

**变更后**: 新增 max mode（默认关闭，`max_mode` + `max_candidates` 配置，REPL `/max`，CLI `--max N`）。一次回合的流程 = N 路并发只读候选（各自持有父会话的副本）→ 选择器（独立 `selector` agent，`tools:[]`，走 `invoke_generate`）挑出胜者并判定"直接作答"还是"需要执行"→ 胜者会话被父 REPL 接管；需要执行时由**单路** build 回合落地。全套范围决策见 `docs/v0.8.0-ROADMAP.md` §3。

**原因**: 三条约束交叉决定了这条路线——① 同一工作区 N 路并发写必然互相覆盖，所以候选必须只读、执行必须单路；② `Runtime.invoke_parallel` 的分支不携带会话（见同日 PAR SDK Feedback 条目），拿不到胜出候选的会话就接不下去；③ `Runtime.invoke` 的 `~update_current:false` + 显式 `?conversation:` 组合是当前唯一能保证父会话不被并发候选污染的调用姿势。执行级 best-of-N（每候选一个 git worktree 并发改、胜者 diff 回灌）是更彻底的形态，但要先解决"worktree 从 HEAD 起、看不到主工作区未提交改动"的基线问题，作为**范围妥协**推迟到 v0.9.0，退役条件与触发信号已写进 ROADMAP §3 决策 4。

**影响范围**: `lib/par_code_config.ml`（两个新字段）、`lib/par_code_repl.ml`（回合分流 + `/max`）、`lib/par_code_setup.ml`（注册 candidate/selector 两个 agent）、新增 `lib/par_code_max_mode.ml` 与 `lib/par_code_selector.ml`、`bin/cli_args.ml`（`--max`）、README/CHANGES/STRATEGY/AGENTS.md 文档同步。

**回退方式**: `max_mode` 默认关闭 + 独立 kill switch，关闭即回到 v0.7.3 的单路行为；新增字段全部可选，旧配置文件用默认值兜底。

**实现注记 (2026-11-02)**: 按上述路线落地，实现上有四处偏离草案时的假设，均已写入规格对照记录：① 候选 agent 独立注册为 `max_candidate`（工具白名单 = 只读子集），只读由构造保证而不是靠 prompt；② 选择器判定 `answer` 时不再复制一遍收尾逻辑，而是合成一个 `Types.invoke_result`（胜者文本 + 各路累加 usage + 胜者会话）交给既有 `Ok` 分支，渲染/计费/落库/checkpoint 全部沿用；③ 候选与本轮 invoke 共用一个 `turn_token`，Ctrl+C 一次性停掉 N 路；④ goal chain 续跑（`~chained:true`）与 Plan 模式跳过 max mode——自主循环里 N 倍成本不可控，规划模式已有专门的 planner 通路。同时把 `par_code_repl.ml` 的支撑层（流式回调、会话恢复、成本统计、payload dump）拆到 `par_code_repl_io.ml`，让回合接线落在 800 行红线以内。

---

## [2026-08-26] PAR SDK Feedback: recover_on_cancel 单遍扫描顺序缺陷

**Tag**: PAR SDK Feedback

**变更前**: `engine.ml:577-613` 的 `recover_on_cancel` 在循环顶部取消路径触发时，对对话中所有历史 assistant tool_call 进行单遍正向扫描，用 `seen_tool_ids`（仅累积当前位置之前遇到的 result id）判断悬空。由于 result 始终出现在对应 assistant 之后，已完成的 tool pair 也会被误判为悬空，导致每个历史 tool_call 都追加一条重复的 `[cancelled]` Tool synthetic fill。docstring 声明作用域为"trailing Assistant message(s)"，但代码遍历整个对话——作用域和算法双重缺陷。

**变更后**: 已 filed upstream。建议最小正确修复：两遍扫描——第一遍收集所有已有 result 的 tool_call_id，第二遍从 assistant 宣布的 tool_calls 中差集出真正悬空的 id。可选加固：在 engine 层出口包装（`engine.ml:1482-1502`）增加配对断言（每个 tool_call 有且仅有一个对应 result）。实证复现：构造一条包含已完成 assistant+tool pair 的对话 → 触发循环顶部 cancel → 观察出现重复 `[cancelled]` Tool fill。

**原因**: `recover_on_cancel` 的 `seen_tool_ids` 只累积扫描过程中遇到的 result id，但 result 在 assistant 之后才出现——当循环位置在 assistant 处时，尚未见到其 result，故该 assistant 的 tool_call 被误判为悬空。算法本质上无法用单遍正向扫描完成配对差集。

**影响范围**: v0.7.3 取消重放场景（[2026-08-17] release 条目 + [2026-08-15] SIGINT ladder 条目 已知限制中的 provider 400 (2013) 调查）。对所有含历史 tool pair 的对话执行 cancel 路径时触发——每次 cancel 会多追加 N 条垃圾 synthetic fill（N = 历史已完成 tool_call 数量），对话体积无谓增长。

**回退方式**: N/A（filing only — PAR SDK source change needed）。

**已知限制**:
- **Severity**: LOW — 对话污染（junk growth per cancel-with-history），**非** 2013 generator。实测证实重复 tool_call_id 被 provider 接受（HTTP 200），故此缺陷不会产生导致 400 (2013) 的孤儿 tool result。
- **与 2013 事件的关系**: v0.7.3 dogfood 中两次 2013 **并非**由 `recover_on_cancel` 引起——DB 最终状态零 `[cancelled]` markers 证明该路径从未触发。2013 结案原因见同日已知限制更新（MiniMax 服务端瞬时误判）。
- **Suggested upstream fix**: two-pass（先收集所有 result id，再差集 announced ids）+ engine egress pairing assertion。
- **Retirement trigger**: PAR SDK ship two-pass fix。

## [2026-08-17] v0.7.3 released — autonomous goal chaining (PAR SDK 0.10.0 cancellation)

**Tag**: Release

**变更前**: v0.7.2 goal mode was judge-supervised single-turn — agent
ran one user-initiated turn, judge evaluated, feedback printed, then
waited at the prompt. Doom-loop abort waited for the current turn to
finish before marking the goal aborted (messaging was misleadingly
honest about timing). Ctrl+C always killed the process and lost the
in-flight turn's recovered conversation.

**变更后**: `run_chain` driver feeds `execute_turn`'s `Chain_continue`
outcomes back as the next user message without touching linenoise
history; judge cadence unchanged (every 3 steps + on claims/done);
generic-nudge continuation (Oracle N1: judge feedback rides the goal
appendix, not the message). `--goal` CLI auto-starts the chain with
the objective as the first turn; `/goal` chains after the next
build-mode turn; restore-from-disk stays memory-only (`/goal resume`
explicit). Per-invoke cancellation token consumed from PAR SDK 0.10.0
(`Cancellation.create_token (cancellation_root rt)` + `~cancellation_token`
on `Runtime.invoke`, cleared in `Fun.protect` finally). Doom Abort =
`request_cancel (Guard_cancelled "doom-loop: <msg>")` for real mid-invoke
unwind; between-turns flag fallback remains as idempotent path. SIGINT
ladder: 1st Ctrl+C → `Request_cancel` + `[cancelling — Ctrl+C again to
force exit]`; 2nd → `Force_exit` with `Sys.set_signal Sys.sigint
Sys.Signal_ignore` first (R4: closes reentrant-save window); at prompt
or judge window → `Exit_now` (v0.5.4 behavior). `Cancelled` arm saves
the recovered conversation, increments `turn_count`, User → paused
+ `[goal paused — /goal resume to continue]`, Guard → aborted +
`write_incident` (R2: `doom_abort` cleared so exactly one incident per
abort). Error-streak: 2 consecutive non-cancelled, non-hit-cap invoke
errors → `block_goal "llm_error_x2"` + visible warning (R1: error turns
skip the goal ladder entirely — `run_goal_evaluation ~skip_ladder:!turn_errored`
— so no `no_progress` misattribution from a nonexistent assistant
reply). `goal_auto_chain : bool = true` config field with full 9-touchpoint
lifecycle as kill switch. PAR SDK floor bumped to `>= 0.10.0`. PAR SDK
feedback retirements (tool_call_id 0.9.1, include_usage 0.8.6, streaming
error 0.8.6) + v0.7.2 trio (actionable tool errors, in-invoke cancellation,
workspace admission) marked Consumed by 0.10.0; `Think_tag_strip` facade
gap filed (trivial upstream ask).

**原因**: PAR SDK 0.10.0 shipped the cancellation primitives this
needed (first-class cancellation, replay-valid recovered conversations,
instructive workspace rejection metadata). v0.7.2's lying abort text
and Ctrl+C-during-invoke loss of conversation were real-user-friction
items. The goal mode gained usable "walk-away autonomy" only after the
REPL gained a way to interrupt a running turn cleanly and resume a
chain from the recovered state.

**影响范围**: `lib/par_code_repl.ml` (execute_turn extraction + run_chain
+ cancellation wiring), `lib/par_code_chain.ml` + `.mli` (new module:
pure decision table + `run_goal_evaluation` IO companion),
`lib/par_code_config.ml` + `lib/par_code_config_wizard.ml` (extracted to
stay under the 800-line static limit; added `goal_auto_chain` field),
`bin/cli_args.ml` (`--goal` doc), `test/integration/repl/goal_chain_test.sh`
(new, LLM-free with dead-endpoint config). PAR SDK dependency:
`>= 0.10.0`. 11 atomic commits (`ffddfd4..0c9eb7a`). 385 unit tests +
11/11 integration files green; Phase 3 walkthrough (10 v0.7.3 scenarios)
PASS live + source-level, 0 P0/P1.

**回退方式**: `git revert 0c9eb7a..ffddfd4` for full rollback (reverts
the release commit and the 10 implementation commits). Partial
reversion: commit 7 (`4e6f8c0`) alone reverts the cancellation wiring
(returns doom to between-turns flag, Ctrl+C to save+exit); commit 8
(`3afc074`) alone reverts the chaining driver (returns to v0.7.2
judge-supervised mode); commit 4 (`bd15dff`) alone reverts the kill
switch (`goal_auto_chain=false` would not exist; chained turns would
auto-continue regardless).

**已知限制**: SIGINT turn-tail race — if the 1st Ctrl+C lands after
the turn's final cancellation check-point (invoke returning Ok), the
"[cancelling]" notice still renders but the turn completes and the
chain continues (`cancel_pending` resets at next turn entry); bounded
by doom and `goal_max_steps`. Follow-up: don't reset `cancel_pending` at
entry, or treat repeat SIGINT within N seconds as force-exit regardless
of entry reset. 间歇性 provider 400 (2013) 已结案（见 [2026-08-26] PAR SDK Feedback 条目）——唯一致命形状是孤儿 tool result（对生产端点最小 payload 实证复现），但客户端全部产生路径逐一排除；失败重放与随后成功的 /goal resume 携带同一消息数组，判定 MiniMax 服务端瞬时误判（自愈）。复发时用 payload dump（~/.par/debug/）与报错内 call_xxx 比对可一锤定音。
PAR's `Retry` middleware (retry_on Timeout/Rate_limited/External_failure)
exists but is not wired by par-code — transient provider blips surface
as consecutive errors and block at x2 (soft, resumable). Model-level
goal drift observed in long sessions (model declared an active goal
"fictional" and worked from conversation history); bounded by the
judge verifying per the active goal.

## Open PAR SDK feedback

- Mode concept → [2026-07-27] First-class mode concept
- Plan/task primitive → [2026-07-27] Plan/task primitive
- `set_session_id` mutex → [2026-07-19] 3 items surfaced by v0.4.1 async work
- `last_llm_call` atomicity → [2026-07-19] 3 items surfaced by v0.4.1 async work
- `invoke_async` `?save`/`?update_current` → [2026-07-19] 3 items surfaced by v0.4.1 async work
- `Think_tag_strip` facade → [2026-08-15] Think_tag_strip not re-exported via Par facade — 仍开放（2026-08-26 复核：pinned PAR 0.10.0 的 par.ml 无 middleware 再导出）
- Nested-invoke depth-limiting — anticipated for v0.7.0+, still unfilled, no par-code pain yet（v0.7.3 时点复核：仍无 par-code 痛点）
- `recover_on_cancel` ordering → [2026-08-26] PAR SDK Feedback: recover_on_cancel 单遍扫描顺序缺陷

## [2026-08-15] v0.7.3 架构: Chaining structure (D1) + judge cadence freeze (D5)

**Tag**: v0.7.3 架构

**变更前**: Turn body was inline in `loop()`, no continuation type, no
chaining driver. Judge cadence was implicitly "after every turn."

**变更后**: Extracted `execute_turn` (returns `Chain_continue of string |
Chain_stop`) and `run_chain` (tail-recursive driver). Continuation message
is a generic nudge ("Continue working toward the goal.") with no feedback
parameter. Judge cadence frozen: every 3 steps + on completion claims +
on `goal_done` signal. New module `Par_code_chain` with pure decision
functions + IO companion `run_goal_evaluation`.

**原因**: Testability (pure functions in chain.ml), file-size limit
(repl.ml stays under 800), single seam for both prompt-initiated and
chain-initiated turns. Cadence freeze controls cost (chaining multiplies
turns, unlimited judge calls would blow budget).

**影响范围**: lib/par_code_chain.ml (new), lib/par_code_repl.ml
(extract + wiring), lib/par_code_chain.mli.

**回退方式**: Revert commits 6 and 8 independently; repl.ml returns
to inline turn body.

**已知限制**: none open.

## [2026-08-15] v0.7.3 架构: SIGINT ladder (D2) + doom guard-cancel (D3) + cancelled-conv handling (D4)

**Tag**: v0.7.3 架构

**变更前**: Ctrl+C always saved and exited. Doom-loop abort set a
between-turns flag only ("current turn will finish"). Cancelled invokes
died, conversation lost.

**变更后**: Stateful SIGINT ladder — 1st Ctrl+C during invoke cancels the
turn (goal pauses), 2nd force-exits (Signal_ignore closes reentrant-save
window). Doom abort sends `Guard_cancelled` through the per-invoke
cancellation token for real mid-invoke unwind. Cancelled turns save the
recovered conversation, increment turn_count, render a reason-distinct
notice (`User_cancelled` → paused, `Guard_cancelled` → aborted +
incident), and never auto-resume.

**原因**: v0.7.2 shipped a lying abort text; PAR SDK 0.10.0 provides
real cancellation checkpoints. Preserving recovered conversation follows
PAR's replay-validity contract. Ctrl+C escape hatch is essential for
stuck-tool scenarios in a synchronous REPL.

**影响范围**: lib/par_code_repl.ml (signal handler, execute_turn,
cancelled arm), lib/par_code_chain.ml (sigint_action, cancel_outcome).

**回退方式**: Revert commit 7; Ctrl+C returns to save+exit, doom
returns to between-turns flag.

**已知限制**: synchronous REPL means no mid-chain steering between
turns (steering queue noted as future option). Dogfood (W10) found a
SIGINT race window: if the 1st Ctrl+C lands after the turn's final
cancellation check-point (invoke returning Ok), the "[cancelling]"
notice still renders but the turn completes and the chain continues
(cancel_pending resets at next turn entry); bounded by doom/max_steps.
Follow-up candidate: don't reset cancel_pending at entry, or treat a
repeat SIGINT within N seconds as force-exit regardless of entry reset.
间歇性 provider 400 (2013) 已结案（见 [2026-08-26] PAR SDK Feedback 条目）——唯一致命形状是孤儿 tool result（对生产端点最小 payload 实证复现），但客户端全部产生路径逐一排除；失败重放与随后成功的 /goal resume 携带同一消息数组，判定 MiniMax 服务端瞬时误判（自愈）。复发时用 payload dump（~/.par/debug/）与报错内 call_xxx 比对可一锤定音。

## [2026-08-15] v0.7.3 架构: --goal auto-start (D6) + goal_auto_chain kill switch (D7)

**Tag**: v0.7.3 架构

**变更前**: `--goal` set the objective but idled at the prompt.
Chaining was the only behavior; no kill switch.

**变更后**: `--goal <objective>` auto-starts the autonomous chain
immediately. `/goal <objective>` from the prompt also chains after the
next build turn. Restored goals from disk stay memory-only (no
auto-continue). `goal_auto_chain : bool = true` config field (default
true; false = v0.7.2 single-turn judge-supervised semantics) added at
all 9 config touchpoints (type, default, JSON, merge, update_field,
wizard, show, valid-keys, display).

**原因**: Makes `--goal` honest (user expects autonomy). Kill switch
preserves escape hatch for debugging or cost-sensitive environments.

**影响范围**: lib/par_code_repl.ml (run_chain call site),
bin/cli_args.ml (--goal docstring), lib/par_code_config.ml (+wizard).

**回退方式**: Set `goal_auto_chain=false` or revert commits 4/9.

**已知限制**: none open.

## [2026-08-15] v0.7.3 行为: Error-streak guard + R1 ladder-skip + N3 retry note

**Tag**: v0.7.3 架构

**变更前**: Only `goal_max_steps` (50) bounded chain length. Error
turns ran the full goal ladder (advance_step, no_progress, claims,
judge), misattributing "no_progress" from stale/empty assistant text.

**变更后**: 2 consecutive non-cancelled, non-hit-cap invoke errors
→ `blocked: llm_error_x2`, chain stops. Non-cancelled error turns
skip the entire goal evaluation ladder (Oracle R1) — no_progress/judge
semantics presume a real assistant reply, and an errored turn produced
none. Doom-flag consumption always runs so mid-turn doom aborts are
honored even on errored turns.

**原因**: Dead endpoints should not churn 50 wasted LLM calls in CI
or production. Ladder-on-Error caused nondeterministic blocking (fresh
session: 1 error → no_progress; ongoing session: 2 errors →
llm_error_x2).

**影响范围**: lib/par_code_chain.ml (should_continue, counts_invoke_error,
run_goal_evaluation ~skip_ladder), lib/par_code_repl.ml (streak wiring,
llm_error_x2 block path).

**回退方式**: Revert commit 8 (hunk-level).

**已知限制**: PAR ships a Retry middleware (retry on
Timeout/Rate_limited/External_failure) but par-code does NOT wire it —
so x2 blocks on transient provider blips. Wiring retry is a future scope
call; the block is soft/resumable via `/goal resume`.

## [2026-08-15] PAR SDK Feedback: v0.7.2 trio — consumed by PAR SDK 0.10.0

**Tag**: PAR SDK Feedback

**变更前**: Three gaps filed during v0.7.2 (referenced in the v0.7.2 scope
decision): (1) write-tool absolute-path error lacked actionable guidance —
the agent saw a raw `Permission denied` or `No such file or directory` when
attempting to write outside the workspace, with no structured metadata or
remediation hint; (2) in-invoke cancellation API missing — there was no
first-class way to signal cancellation mid-turn from par-code's doom-loop
abort or user-initiated Ctrl+C pause; (3) workspace path-admission semantics
unconfirmed — par-code's `auto_project` classifier used argv+regex heuristics
to decide whether a bash command's paths stay inside the workspace, but the
PAR SDK had no canonical admission-check API to validate against.

**变更后**: All three gaps consumed by PAR SDK 0.10.0:
1. **Actionable tool errors**: PAR 0.10.0 ships instructive path-rejection
   messages with metadata codes (e.g. `METADATA:workspace_violation`) on
   write-tool attempts outside the workspace. Agent sees clear guidance
   instead of raw OS errors.
2. **First-class cancellation**: PAR 0.10.0 introduces `Types.cancel_reason`,
   a `Cancellation` module, and per-iteration/tool/chunk cancellation
   checkpoints. par-code v0.7.3 consumes this for doom-loop abort (Guard
   cancel) and Ctrl+C pause.
3. **Workspace path-admission**: PAR 0.10.0 exposes `Par.Workspace.admit` +
   `workspace_*` metadata codes. par-code's `auto_project` classifier already
   consumes `admit` for bash approval classification.

**原因**: v0.7.2 scope decision identified these as blockers for goal-mode
autonomous chaining. PAR SDK 0.10.0 shipped all three primitives, closing
every gap.

**影响范围**: lib/par_code_setup.ml (write-tool error surfacing),
lib/par_code_repl.ml (doom abort + Ctrl+C cancellation wiring),
lib/par_code_config.ml (bash approval auto_project classifier).

**回退方式**: N/A (upstream shipped; workarounds removed).

**已知限制**: none open.

## [2026-08-15] PAR SDK Feedback: Think_tag_strip not re-exported via Par facade

**Tag**: PAR SDK Feedback

**变更前**: par-code carries a local 23-line `think_tag_strip` middleware
(lib/par_code_setup.ml:18-40, 8 agent-registration sites) because PAR ships
`lib/middleware/think_tag_strip.ml` but omits it from the Par facade module
list (lib/par.ml).

**变更后**: filed as open feedback — trivial upstream ask: add
`module Think_tag_strip = Think_tag_strip` to the facade.

**原因**: single source of truth; par-code duplicates logic PAR already
maintains.

**影响范围**: PAR lib/par.ml only; retirement on par-code side = replace
local middleware with `Par.Think_tag_strip.create ()`.

**回退方式**: N/A (filing only).

**已知限制**: severity trivial; no par-code pain beyond duplication.

## [2026-08-15] v0.7.2 实现期决策：invoke_generate 拒绝带工具 agent → 专用 plan-synthesizer

**Tag**: PAR SDK 边界 / 架构

**变更前**: W2 计划让综合兜底复用 planner agent 调 `invoke_generate`。
**变更后**: 注册专用 `plan-synthesizer` agent（tools=[]、六节形状 system
prompt、max_iterations=1），综合调用指向它。
**原因**: 带上调试日志实测发现 PAR SDK `invoke_generate` 对带工具集的
agent 直接返回 `Invalid_input "... generate mode requires tool-free..."`。
planner 必须带只读工具集，二者不可兼得。extractor（无工具）从未踩过此坑。
**影响范围**: lib/par_code_plan_tools.ml（agent id）、lib/par_code_setup.ml
（注册，镜像 extractor 模板）。
**回退方式**: 若 SDK 未来放开限制，可切回 planner；专用 agent 无耦合。
**已知限制**: 多一个常驻 agent 注册（纯生成，无成本直到被调用）。

## [2026-08-15] v0.7.2 实现期决策：doom 回调经 on_doom_action hook 设 flag（而非回调内直接改 goal）

**Tag**: 架构 / 并发

**变更前**: 首版 W3 实现里回调只渲染消息——`doom_abort`/`doom_force_judge`
有消费端无生产端，升级阶梯形同虚设（orchestrator 实测发现）。
**变更后**: `make_tool_event_callback` 增加 `?on_doom_action` hook；
Abort/Force_judge 时经闭包设置 run 局部 flag（Abort 同时携带 msg ref 供
incident 落盘）；between-turns 拦截消费 flag 并落 goal 状态。
**原因**: 回调是模块级函数拿不到 run 的局部 ref；直接传 ref 列表会随
信号种类膨胀。单一 hook 让"检测"（模块级）与"后果"（run 局部）解耦，
测试时可注入 no-op。
**影响范围**: lib/par_code_repl.ml（callback 签名 + run 接线）。
**回退方式**: hook 有默认 no-op，可整体移除而不动检测器。
**已知限制**: 轮内（invoke 进行中）仍只能渲染消息，真正的状态落盘在
invoke 返回后（诚实文案已声明 "current turn will finish"）。

## [2026-08-15] v0.7.2 范围：autonomous goal chaining 推迟一版，改为 goal 可用性收尾

**Tag**: Roadmap / 范围级变更

**变更前**: STRATEGY.md roadmap 排定 v0.7.2 = 全自主 goal chaining（judge
验证通过后自动续 turn，无需用户输入）。

**变更后**: v0.7.2 = goal/plan 可用性收尾（`docs/v0.7.2-ROADMAP.md`，
W0–W7）；chaining 移至 v0.7.3，前置条件为 v0.7.2 验收全绿。

**原因**: 两轮真实 LLM 实测证明 goal mode 在真实写任务上完全不可用：
- v0.7.1 后代跑 QA（生产主力模型）：plan mode 落盘 117 字节客套话；
  goal mode 静默放弃；doom-loop Abort 只打印不中止
- 同模型双 agent 对照走查（同端点同模型、专用 fixture、双副本同任务）：
  三个隐形等待点（bash 确认与 plan 闸门渲染后不 flush 永不可见，后者还会
  吃掉用户下一句输入；推理模型思考期零输出）+ goal 漂移零防护（agent 修错
  任务后自报完成，护栏全程沉默）。对照 agent 三局全胜且全部胜在 harness
  层而非模型层
在单轮跑不通、用户看不到等待点的地基上叠加自动续轮会放大 judge 误判与
成本失控。机制根因均已锚定到 file:line（详见 ROADMAP §1.3）。

**影响范围**: 排期推迟一版；v0.7.2 工作量（W0–W7，10 个原子 commit）与
chaining 原估相当；产生 3 条 PAR SDK Feedback（write 工具错误文本出路
指引、invoke 内取消 API、Workspace 路径包含判定 API 语义确认）。

**回退方式**: v0.7.2 提前完成且 dogfood 良好 → v0.7.3 chaining 直接开工，
无结构性锁定；本决策无代码耦合，纯排期变更。

**已知限制**: `auto_project` 审批判定是 argv+正则近似而非语法解析级 AST
判定（对齐目标 harness 用后者；引入解析器的成本留待 v0.13.0 完整规则引擎
时评估）；轮内强制终止依赖 PAR SDK 反馈进度（当前降级为轮间拦截）；
思考计时行与跨会话记忆召回的最终验证依赖人工 dogfood。

## [2026-08-12] v0.7.1: Dedicated `planner_max_iterations` config + `Generate` early-stop

**Tag**: Architecture / Config

**变更前**: Planner agent's `max_iterations` was computed as
`min cfg.max_iterations 8` at registration (`lib/par_code_setup.ml:441`).
The planner's system prompt prescribes a 5-phase workflow that needs 7 tool
calls (5 investigation + `write_plan_file` + `plan_submit`) + 1 closing LLM
response = 8 iterations total. Budget exactly equal to demand left zero slack,
so any LLM "thinking" iteration, parallel-tool-call batching, retry, or
off-script behavior burned the cap mid-investigation. The engine's default
`early_stopping_method = Force` then returned `Error (Internal "Max iterations
exceeded")`, and the REPL's auto-save fallback printed
`"Plan auto-saved to ... (planner reached step limit)."` — saving whatever
partial text the planner had emitted (often just the preamble "let me
investigate"), not a real plan.

**变更后**:
1. Added dedicated `planner_max_iterations : int` config field (default **15**,
   ~2× the old cap). Follows the existing `max_iterations` lifecycle exactly:
   type, default, `to_json`, `of_json`, `merge`, `update_field`, wizard,
   `show`, valid-keys list. Configurable via `par config set planner_max_iterations N`
   and the interactive wizard. No CLI flag (matches `goal_max_steps`,
   `context_budget_tokens`, `checkpoint_interval` — all config-file only).
2. Planner agent's `early_stopping_method` switched from default `Force` to
   `Types.Generate`. When the iteration budget does exhaust, the PAR SDK
   engine now appends `"Based on the work done so far, provide your best
   final answer."` to the conversation and makes one more LLM call with the
   full investigation context, returning `Ok (resp, conv')` instead of
   `Error`. User gets a synthesized partial plan instead of nothing.

**原因**:
- Budget of 8 was a leftover from an early planner prototype; the prompt grew
  to 7 mandatory tool calls but the cap was never re-checked. Tight coupling
  to `cfg.max_iterations` (main agent budget) meant raising one raised both,
  which is wrong — main agent and planner have different workflow shapes.
- `Force` policy is appropriate for the main agent (errors should surface
  loudly) but wrong for the planner, whose entire purpose is to produce a
  plan. An error mid-investigation gives the user nothing; a synthesized
  best-effort answer at least captures what the planner learned.
- R3 "一次做对": rather than just bumping `8` to `15`, do the structural fix
  (dedicated field + Generate policy) so the same class of bug doesn't recur
  when the planner prompt evolves again.

**影响范围**:
- `lib/par_code_config.ml` — 9 touchpoints (type/default/json/wizard/set/show/keys)
- `lib/par_code_setup.ml:441–442` — agent registration
- `test/test_par_code_config.ml` — +1 unit test, +1 field in round-trip + unknown-field list
- `par_code.opam` — no dependency change
- **Public API**: adds one config field. Non-breaking — old configs without
  the field load fine via `get_i "planner_max_iterations" default.planner_max_iterations`
  fallback. No existing config behavior changes.
- **Migration**: users with `max_iterations = N < 15` who relied on the
  `min N 8` behavior will now see the planner get 15 (not 8). This is the
  intended fix; no migration action needed.

**回退方式**:
- Field removal: revert `par_code_config.ml` and `par_code_setup.ml` changes;
  the field is additive and unused elsewhere.
- Behavioral revert: change `par_code_setup.ml:442` back to
  `~early_stopping_method:Types.Force` (or remove the line entirely — `Force`
  is the default).
- Cap revert: change `par_code_setup.ml:441` back to
  `~max_iterations:(min cfg.Par_code_config.max_iterations 8)`.
- All three are independent and individually reversible.

**已知限制**:
- `Generate` policy's effectiveness depends on the LLM's ability to synthesize
  from the investigation trail. If the planner spent most iterations on tool
  calls and never produced substantial assistant text, the synthesized answer
  may be thin. Not manually verified end-to-end in this release (audit env
  lacked a working LLM provider); covered by type system + PAR SDK contract
  test (`test_engine_assistant_message.ml` test 9).
- `planner_max_iterations` has no CLI flag (`--planner-max-iterations`). This
  matches the convention for "internal" config fields (`goal_max_steps`,
  `context_budget_tokens`, `checkpoint_interval`). Add later if users ask.

## [2026-08-12] v0.7.1: Unified REPL exit path (`exit_normally`)

**Tag**: Bugfix / Architecture

**变更前**: Four exit paths in `lib/par_code_repl.ml` had inconsistent
post-conditions. Only `/exit`-`/quit` and the streaming-time SIGINT handler
called `exit 0`. The Ctrl+D (`None`) and Ctrl+C-at-prompt (`Sys.Break`)
arms returned unit from `loop ()` without terminating the process, leaving
the OCaml runtime in an ambiguous state that could re-prompt the user and
trigger a second memory-extraction pass. User-visible symptom: type Ctrl+D
at the prompt → `[extracting memories...]` → `Bye!` → fresh prompt →
`[extracting memories...]` again → user hits Ctrl+C → second `Bye!`.

**变更后**: Extracted a shared `exit_normally ()` helper inside `run` that
performs `save_conversation → maybe_extract → render_notice "\nBye!" → exit 0`.
Routed three of the four exit paths through it (`/exit`, `/quit`, Ctrl+D,
Ctrl+C at prompt). The streaming-time SIGINT handler stays separate — it
intentionally skips `maybe_extract` for a fast abort while the LLM is
mid-response.

**原因**:
- Three code paths doing nearly the same thing with subtly different
  post-conditions is the textbook setup for the bug that shipped. Centralize
  or repeat the mistake.
- Streaming-SIGINT stays separate because its requirements differ: when the
  user hits Ctrl+C mid-LLM-response, they want immediate termination, not a
  30-second extraction pass. Conflating the two would either slow the fast
  path or lose extraction on the normal path.

**影响范围**:
- `lib/par_code_repl.ml:218–223` (new `exit_normally` helper) + lines 237,
  240, 288 (three call sites). Streaming SIGINT handler at lines 214–217
  unchanged.
- `test/integration/repl/basics_test.sh` — +2 regression tests
  (`test_ctrl_d_exits_cleanly`, `test_ctrl_c_at_prompt_exits_cleanly`) using
  tmux to verify process death within 1s.

**回退方式**:
- Revert `lib/par_code_repl.ml` to pre-v0.7.1 state. The `exit_normally`
  helper is purely a refactoring extract; removing it just inlines the code
  back.

**已知限制**:
- Exact reproduction of the original double-extraction bug was not captured
  in tmux before the fix (the bug was intermittent and depended on signal
  delivery timing). The new regression tests verify the FIXED behavior
  (process exits within 1s of Ctrl+D / Ctrl+C); they don't retroactively
  prove the old bug existed. The user's transcript from the original report
  is the primary evidence.

## [2026-08-10] PAR SDK Feedback: parallel tool-call error loses tool_call_id

**Tag**: PAR SDK Feedback

> **Retired [2026-08-15]**: fixed in PAR SDK 0.9.1 (tool_call_id correlation, 5 bugs). Retirement trigger met — the plan auto-save fallback it mandated was already superseded by the v0.7.2 synthesis fallback (kept as a quality feature, not a workaround).

**变更前**: par-code v0.7.0 plan mode walkthrough with MiniMax-M3 found that
when the LLM makes parallel tool calls and some fail, the subsequent API
request returns 400 with `"invalid params, tool result's tool id
(call_xxx) not found (2013)"`. Root cause: PAR SDK's engine, when processing
multiple tool results from a single assistant message, sends a tool result
message whose `tool_call_id` doesn't match the LLM's original tool call IDs.
The mismatch is specific to error results (when `handler_result = Error`).

**变更后**: Filed as PAR SDK gap. par-code mitigations:
1. Planner `max_iterations` lowered to 8 (reduces parallel call chains)
2. Plan auto-save fallback: if planner reaches step limit without calling
   `plan_submit`, extract last assistant text and save as plan file
3. With affected providers (MiniMax), plan mode still produces empty plan
   files due to this bug — not fixable on par-code side

**原因**: Discovered during real LLM walkthrough (MiniMax-M3 via
`api.minimaxi.com/v1`). Error message is provider-specific:
`tool result's tool id(call_c3c9d58cabf149f7b1c4d0ff) not found (2013)`.

**影响范围**: All par-code features that trigger parallel tool calls where
some succeed and some fail. Not limited to plan mode.

**回退方式**: N/A (filing only — PAR SDK source change needed).

**已知限制**:
- **Severity**: HIGH — breaks plan mode with affected providers
- **Proposed upstream fix**: In `/root/dev/PAR/lib/core/engine.ml`, verify
  that every tool result message carries the exact `tool_call_id` from the
  corresponding assistant tool call, even when the handler returns `Error`.
  The error path may be generating synthetic IDs or dropping the original.
- **Retirement trigger**: When PAR SDK ships the fix, remove the plan
  auto-save fallback (it becomes unnecessary) and restore planner
  `max_iterations` to the user-configured value.

## [2026-08-09] v0.7.0 architecture — goal-driven autonomy design decisions

> Six architectural decisions for v0.7.0 "Goal-driven autonomy", all
> classified per the "一次做对" R1-R4 framework.

**变更前**: v0.7.0 was the next roadmap item. No design decisions recorded.

**变更后**: Six decisions made during implementation:

1. **Goal is orthogonal to Mode (R1 architecturally-correct)**: `Goal` is NOT
   a third variant of `Par_code_mode.t` (alongside Plan/Build). It's a separate
   `goal_state` ref. Plan/Build change which agent runs + which tools it has;
   Goal changes loop control (judge, continuation, doom-detection). Adding
   Goal to the mode type would be a disguised scope compromise (R4).

2. **Judge default = zero-config, main model in separate context (R1 + R3)**:
   `judge_enabled = true`, `judge_model = None` (inherits main model). Research
   ("progress mirage" arXiv:2607.25152): separate-context same-model drops
   false-acceptance from ~100% to ~44%; separate model is best. Zero-config is
   strictly better than nothing and upgrades cleanly. Alternative (require
   explicit config) blocks the headline feature behind setup — rejected.

3. **Judge-supervised mode, not full autonomous chaining (R2 scope compromise
   with retirement plan)**: v0.7.0 evaluates the goal after each
   user-triggered turn (every 3 steps or on `goal_done`). Full autonomous
   chaining (invokes without user input) deferred to v0.7.1. Rationale: the
   REPL loop restructuring for autonomous chaining is the highest-risk change
   (Slice 6 in the plan); judge-supervised mode delivers 80% of the value at
   20% of the risk. Retirement: v0.7.1 adds `goal_loop` recursion to chain
   invokes.

4. **Doom-loop detection = mechanical hash-based, threshold 3 (R1)**: Hash
   `(tool_name, args)`, detect N consecutive identical, escalate at 3→6→9.
   No filesystem-mutation tracking or semantic similarity (deferred to v0.8.0).
   Industry consensus (ForgeCode, LangSight, Vstorm): threshold 3 has zero
   reported false positives.

5. **Goal storage = flat JSON file, not SQLite (R1 + R3)**: Goal persists to
   `.par/goals/current.json`. Human-readable, no schema migration, matches
   Codex/goalkeeper pattern. The conversation history already lives in SQLite;
   the goal is a thin session-scoped pointer.

6. **PAR SDK bumped 0.8.3 → 0.8.6 (R3 one-shot)**: Consumes streaming error
   fix (C5 retirement). Low risk — zero API surface changes between 0.8.3 and
   0.8.6. Two workaround retirements: C1 (Memory_object usage fields, already
   retired in code, Superseded marker added) and C5 (streaming error
   propagation, consumed in this version).

**原因**: v0.7.0 is the first "autonomy" release. The architectural decisions
above determine how the agent self-regulates (judge), self-corrects
(doom-loop), and persists intent (goal state). Getting these right avoids
costly rework in v0.7.1+.

**影响范围**: 4 new modules (`par_code_doom_loop`, `par_code_goal`,
`par_code_judge`, `par_code_goal_tools`), 8 new config fields, `/goal`
slash command, `goal_done` agent tool, `--goal` CLI flag, PAR SDK dep bump.

**回退方式**: `/goal` command and goal features are additive — removing the
new modules + config fields + slash command reverts to v0.6.2 behavior. The
PAR SDK dep bump is a 1-line revert in `dune-project`.

**已知限制**:
- Judge-supervised mode (not full autonomous) — see decision 3 above.
- Doom-loop detection is mechanical only — see decision 4 above.
- Two PAR SDK gaps anticipated but not yet formally filed (doom-loop primitive,
  nested invoke depth-limiting) — will file if v0.7.1 implementation confirms.

## [2026-08-09] PAR SDK upgrade assessment — v0.8.3 → v0.8.6 (v0.7.0 prep)

> Pre-v0.7.0 investigation. Searched whether PAR SDK can support v0.7.0's
> three needs (independent judge model, nested subagent calls, doom-loop
> detection) without upstream changes, and whether any existing par-code
> workarounds are retirement-eligible against newer PAR versions.

**变更前**: par-code v0.6.2 pins `par {>= "0.8.3"}`. Local opam pin metadata
reads 0.8.3 even though `/root/dev/PAR` source `dune-project` is at 0.8.6
(the metadata lag is normal — opam caches the version at last install).
PAR SDK has shipped three patch releases since (0.8.4, 0.8.5, 0.8.6); their
contents and relevance to v0.7.0 had not been assessed.

**变更后**: Assessment complete. Findings:

**A. v0.8.4 / v0.8.5 / v0.8.6 contain zero API surface changes** — confirmed
by both `CHANGES.md` and per-tag `git log` (each version has exactly one
commit). 0.8.4 and 0.8.5 are test mock-path portability fixes (so opam-repo
CI users can run `dune runtest`). 0.8.6 is one production-relevant fix:
`Http_client.do_request_streaming` now raises `Http_status_error` for
non-2xx streaming responses instead of silently swallowing the error body.
The OpenAI/Anthropic providers' existing `map_http_status` handlers (dead
code in the production streaming path before 0.8.6) are now reachable.

**B. v0.7.0's three needs are all buildable from existing v0.8.3 primitives**
(no PAR SDK blocker):

| v0.7.0 need | PAR SDK primitive | Status |
|---|---|---|
| Independent judge model | `Runtime.register_llm_provider ~id` + `Runtime.make_agent ~model:{provider_id; ...}` + `Runtime.invoke_structured ~response_schema` | Fully composable. `skill_descriptor.expected_output` comment in `types.mli:341-346` shows PAR is design-aware of judge use-case. |
| Nested subagent calls | `handler_result.Handoff` (lateral transfer within ReAct loop) + `Runtime.invoke` from tool handler (already used by v0.6.0 `delegate`) | Safe — `invoke_context` is fiber-local via `Eio.Fiber.with_binding`; `?save:false ~update_current:false` isolates. Handoff ≠ true nesting but is sufficient for v0.7.0. |
| Doom-loop detection | `max_iterations` + `max_execution_time` + `early_stopping_method` + `context_compression_threshold` (all pre-existing) | **No PAR SDK primitive exists.** par-code must build tool-call dedup + progress heuristics at app level (as middleware or `register_tool_call_hook`). |

**C. Two existing workarounds are retirement-eligible**:

- **C1 (Memory_object usage fields)** — **fully retired in code, DECISIONS.md
  Superseded marker added today**. PAR v0.8.1 exposed `last_used_at` /
  `usage_count` on the public type; `lib/par_code_memory.ml:304-305` reads
  them directly. The v0.4.3 supplementary-SQL fetch is gone.
- **C5 (streaming error propagation)** — **Retired [2026-08-15] (consumed)**.
  Fallback string removed from `lib/` (grep-verified); `error_category` surfaced at
  all rendering sites.

**D. Two PAR SDK gaps anticipated for v0.7.0** (NOT yet filed as formal
feedback — per `par-sdk-feedback` skill, file when implementation actually
hits the gap, not before):

1. **Doom-loop detection primitive** (anticipated 🟡 WORKAROUND): no
   `tool_call_dedup` or no-progress hook on `agent_config`. par-code must
   implement at app level (~30-50 LOC for tool-call hash tracker +
   breaker). Will file formally when v0.7.0 doom-loop implementation
   confirms the gap is real.
2. **Nested invoke depth-limiting** (anticipated 🟡 WORKAROUND): no
   `?depth:int` parameter on `Runtime.invoke` and no `max_call_depth` on
   `agent_config`. par-code v0.6.0 `delegate` already does manual depth
   limiting; v0.7.0 judge-handoff will need the same. Will file formally
   if v0.7.0 implementation hits a depth-limiting wall that manual code
   cannot cleanly handle.

**原因**: Per STRATEGY.md §2 (Dual Role), par-code's first response to a
PAR limitation is to confirm whether PAR can already do it. This assessment
unblocks v0.7.0 planning: no PAR SDK changes are required to start, all
three needs compose from existing primitives, and the v0.8.6 streaming fix
is a bonus that improves error diagnostics when consumed.

**影响范围**:
- `docs/DECISIONS.md` (this entry + Superseded marker on the 2026-07-20
  Memory_object feedback entry)
- v0.7.0 prep tasks tracked (NOT executed in this assessment):
  - `opam upgrade par` in the `/root/dev/PAR` switch to refresh pin metadata 0.8.3 → 0.8.6
  - bump `par {>= "0.8.3"}` → `par {>= "0.8.6"}` in `dune-project` after pin refresh
  - consume PAR v0.8.6 streaming error fix in `par_code_repl.ml:407,469` (C5 retirement)
- Zero par-code source changes from this assessment alone.

**回退方式**: N/A (filing + supersede marker only). The Superseded marker
on the Memory_object entry reflects already-shipped code reality; reverting
the marker would not un-retire the workaround.

**已知限制**:
- Local opam pin metadata lag (0.8.3 vs source 0.8.6) means `dune build`
  currently links against whatever code is at `/root/dev/PAR` HEAD (which
  is post-v0.8.6 source). The version-string constraint in `dune-project`
  is the only formal declaration — bumping it requires the pin refresh.
- v0.7.0 anticipated gaps (doom-loop primitive, depth-limiting) are
  hypotheses based on reading PAR SDK surface area, not implementation
  experience. Either may turn out to be cleanly workaroundable (downgrade
  to 🟢) or genuinely blocking (upgrade to 🔴) once v0.7.0 work starts.

---

## [2026-08-07] linenoise migration for UTF-8/wide-char REPL input

> User reported Chinese (CJK) input couldn't be backspaced cleanly in the
> REPL — characters left "ghost" residue and the screen scrambled after a
> few backspaces. Reproduced on Linux (not macOS-only).

**变更前**: par-code read REPL input via stdlib `input_line stdin`, relying
entirely on the kernel tty line discipline (canonical/cooked mode) for line
editing. The line discipline erases wide characters (CJK = 2 terminal columns)
one byte/column at a time even with `IUTF8` set — it has no `wcwidth` table.
So backspace on Chinese left half-erased "ghost" characters that accumulated
into a scrambled screen. Cross-platform (Linux + macOS), because the root cause
is the kernel line-discipline, not par-code. Setting `IUTF8` was confirmed
insufficient (it was already set in the repro pty; wide-char display erase
still failed).

**变更后**: par-code now uses [linenoise][ln] (`ocaml-linenoise`, module
`LNoise`) for interactive line input. linenoise takes over the terminal in raw
mode during `readline` and does UTF-8/wcwidth-aware editing itself (one
backspace = one codepoint, correct column erase), then restores the terminal.
Migrated sites: the REPL main loop (`par_code_repl.ml`) and
`Par_code_ui.read_line` (config wizard + upgrade prompts = 11 sites). The
`/dev/tty` bash y/n confirmation stays on `input_line` (ASCII-only, different
channel). Up-arrow history is persisted at `~/.par/history`.

**原因**:
- cooked-mode CJK backspace is fundamentally broken (kernel has no display-
  width awareness); no termios flag fixes it. The only correct fix is to take
  over input editing.
- linenoise is the standard OCaml solution: battle-tested, BSD-licensed,
  self-contained bundled C (no system lib), adds history/completion for free.
  A hand-rolled raw-mode editor would be 300-500 lines with many correctness
  traps (terminal width/wrapping, signals, wide-char widths) — worse than the
  bug if done poorly. "一次做对": use the proven library.

**影响范围**:
- New opam dependency `linenoise (>= 1.3)` in `dune-project`; linked in
  `lib/dune`. Self-contained C, so release Docker (AlmaLinux 8) + macOS builds
  need NO extra system packages — only the opam dep flows through
  `opam install . --deps-only`.
- REPL prompt is now plain text (`(build) par> `) — linenoise sizes the
  prompt cursor with `strlen`, so ANSI color codes would misposition it. The
  colored `render_prompt` is retained (tests + non-linenoise contexts).
- Ctrl+C during input: linenoise raises `Sys.Break` (not `None`); the REPL
  loop catches it → clean save + "Bye!" exit. The streaming-time SIGINT
  handler is unchanged.
- `par ask` with piped stdin: unchanged — linenoise auto-detects non-tty and
  falls back to a plain `fgetc` loop.

**回退方式**: Revert the commits. `input_line stdin` path is still present in
git history. No on-disk format change (`~/.par/history` is a new optional file;
its absence is handled).

[ln]: https://github.com/ocaml-community/ocaml-linenoise

## [2026-08-07] install.sh + par upgrade: stale-binary permission fix + source-fallback parity

> Real user on macOS Intel hit two dead-ends in one session: install failed
> with a confusing `cp: Permission denied`, and `par upgrade` returned a bare
> "Unsupported platform: darwin/x86_64" with no path forward.

**变更前**：
- `install.sh` copied the built binary with a bare `cp` (no `-f`, no pre-clean).
  A stale `~/.par/bin/par` owned by another user (e.g. root, from a prior
  `sudo` run or the `sudo curl … | bash` footgun where sudo applies only to
  curl) made `cp` fail with an unactionable "Permission denied".
- `par_code_upgrade.ml`'s `detect_platform` returned a hard
  `Error (Download_failed "Unsupported platform: …")` for any platform without
  a pre-built binary (notably macOS Intel). But `install.sh` treats the same
  platform as "compile from source" (supported). So install said "yes" and
  upgrade said "no" — a user who installed from source could never self-update.

**变更后**：
- `install.sh`: new `ensure_target_writable` guard runs before every binary
  write (both the pre-built `install_binary` and the source `install_from_source`
  paths). On a non-writable stale binary it exits early with the exact fix:
  `sudo rm -f '~/.par/bin/par' && re-run`, plus a note that
  `sudo curl … | bash` does not elevate bash (use `curl … | sudo bash`). The
  source path also switched to `rm -f` + `cp -f` with the same actionable hint.
- `par_code_upgrade.ml`: `perform_upgrade_core` now branches on
  `detect_platform ()`. `Error` no longer dead-ends — it fetches the matching
  release's `install.sh` and execs it with `--from-source --prefix <current>
  --version <tag>`, streaming build progress to the user's stdout/stderr
  (5-20 min on first build). Install and upgrade now agree on every platform.

**原因**：
- Install/upgrade parity is an architectural property, not a nicety: a feature
  the installer advertises (source compile on Intel Mac) that `par upgrade`
  refuses to redo is a broken contract.
- The bare-`cp` failure was the #1 install failure mode for anyone who had
  ever touched `sudo`; the fix turns a mystifying shell error into a one-line
  remediation.

**影响范围**：
- `scripts/install.sh` (guard helper + two call sites).
- `lib/par_code_upgrade.ml` (`perform_upgrade_core` restructured; `detect_platform`
  and the public `perform_upgrade` signature unchanged — no `.mli` change).
- `README.md` (Self-update section + platform table now state upgrade works
  via source fallback on Intel Mac).

**回退方式**：
- Revert the two files. No on-disk format, schema, or config change — the
  behaviour change is purely in the install/upgrade code paths.
- Open enhancement (not taken now, per user's scope-B choice): ship a
  pre-built `darwin-x64` binary via a `macos-13` CI runner to eliminate the
  source-compile cost on Intel Mac entirely. This decision does not preclude
  that; it is complementary.

## [2026-08-07] User-reported runtime issues (v0.5.6, MiniMax-M3)

> Real user on macOS hitting two issues. Root cause diagnosed from
> terminal session output. Not audit findings — production feedback.

**变更前**: v0.5.6 shipped with all audit findings resolved. No
production usage data since release.

**变更后**: Two issues surfaced from a real user running `par` with
MiniMax-M3 via a third-party API endpoint:

**Issue A — Streaming provider silently swallows API errors (PAR SDK gap)**
- Symptom: every message returns `⚠ [no response text received — provider
  streaming may be broken]` with no diagnostic detail.
- Root cause: user set `max_tokens: 100000000` (100M). The API rejected
  the request (HTTP 400 or error embedded in SSE stream), but PAR SDK's
  `openai_provider` streaming path did not surface the error to the caller.
  The user saw "streaming may be broken" instead of the actual API rejection.
- Fix applied (user-side): `par config set max_tokens none` resolved
  the immediate issue. MiniMax-M3 then responded correctly.
- Upstream gap: PAR SDK's streaming error handling needs to propagate
  API error objects (HTTP 4xx/5xx and SSE error events) to the caller
  so par-code can display them. Currently these are silently dropped.
- Severity: MEDIUM — users with misconfigured providers see a confusing
  message with no actionable diagnostic.
- Recommended upstream fix: in `openai_provider.ml` streaming path,
  check for `error` field in SSE data chunks and HTTP status codes;
  return as `Error` on the stream or raise to the caller.

**Issue B — Ctrl+C during extraction crashes with unhandled Eio effect**
- Symptom: pressing Ctrl+C to exit while memory extraction is running
  produces `✗ [extraction failed: Stdlib.Effect.Unhandled(Eio__core__Cancel.Get_context)]`.
- Root cause: Ctrl+C triggers Eio fiber cancellation. The extraction
  subagent (running via `Runtime.invoke_generate ~save:false`) doesn't
  handle the `Eio.Cancel.Get_context` effect, causing an unhandled
  exception in the extraction code path.
- Workaround: use `/quit` instead of Ctrl+C — `/quit` saves state and
  exits cleanly without triggering Eio cancel.
- Severity: LOW — only affects Ctrl+C exit during the brief extraction
  window (session-end memory extraction). `/quit` works correctly.
- Fix direction: wrap extraction in `Eio.Cancel.try_with` or catch
  `Effect.Unhandled` in the extraction dispatch path. ~5 LOC.

**原因**: Production usage with a non-standard provider (MiniMax via
custom API base) exposed edge cases not covered by the v0.5.4 audit
(which used an OpenAI-compatible reasoning model). The max_tokens
validation in `par config set` (checks `> 0` but no upper bound) allowed
an absurdly large value that most APIs reject.

**影响范围**:
- Issue A: PAR SDK `openai_provider.ml` (streaming error path) + par-code
  error display. Affects all users with misconfigured providers.
- Issue B: `par_code_extractor.ml` / `par_code_repl.ml` (Ctrl+C handling).
  Affects users who Ctrl+C during extraction.

**回退方式**: N/A (diagnostic record, no code changes).

**已知限制**:
- `par config set max_tokens` accepts any positive integer. Consider
  adding an upper-bound warning (e.g., > 200000 is likely a mistake).
- Issue A cannot be fixed in par-code alone — requires PAR SDK streaming
  error propagation. File as PAR SDK feedback when prioritized.
- Issue B can be fixed in par-code (~5 LOC Eio cancel handling) but is
  low-priority given the `/quit` workaround.

---

## [2026-08-05] v0.5.6 scope — clear all audit findings + UX polish

**变更前**: v0.5.5 shipped Wave 1 fixes (P0 #1, #3; P1 #8, #9 partial #6)
but Wave 2 (P0 #2, P1 #4, P1 #6 streaming) was believed gated on PAR SDK
upstream changes. Wave 3 (P1 #5, #7) and P2 items (#11–14) were deferred
to v0.6.0+.

**变更后**: PAR SDK v0.8.3 shipped all 3 Wave 2 blockers
(`Runtime.save_conversation ?scope`, `stream_options.include_usage`,
`Think_tag_strip` middleware). v0.5.6 scope expanded to "全清" — clear
all remaining audit findings + add deferred UX improvements. 8 items
implemented across 14 files, +51 tests (218→269).

Key realizations during implementation:
- v0.5.5 had already shipped MORE than its plan stated: scope threading
  at all 6 `save_conversation` callsites, `Think_tag_strip` middleware at
  all 4 agents, and `Reasoning_delta` chunk handling. The DECISIONS.md
  audit entry was stale relative to the actual v0.5.5 codebase.
- v0.5.6 remaining work was smaller than estimated: T6 (scope migration)
  reduced to backfill-only, T8a (think strips) reduced to 2 targeted
  strips (~4 LOC) since middleware registration was already done.

**原因**: PAR SDK unblock removed the gate. Clearing all audit findings
in one release is architecturally cleaner than spreading them across
v0.6.0+ (R5 — "一次做对").

**影响范围**: lib/par_code_config.ml, lib/par_code_memory.{ml,mli},
lib/par_code_session.{ml,mli}, lib/par_code_ui.{ml,mli},
lib/par_code_repl.ml, lib/par_code_checkpoint.ml,
lib/par_code_plan_tools.ml, bin/cli_args.ml, bin/main.ml,
scripts/install.sh, +5 test files.

**回退方式**: Each fix is independently revertable via `git revert`.

**已知限制**:
- `/cost` token counts (P1 #4) verified at code level — PAR SDK sends
  `stream_options.include_usage`, existing `add_usage` reads it. Runtime
  smoke test with a real LLM deferred to release verification.
- Streaming `<think>` strip handles common cases (tag at start,
  across chunks, unclosed at flush) but not adversarial inputs
  (e.g., `<think>` nested inside a code block). Acceptable for v0.5.6.

---

## [2026-08-05] v0.5.4 comprehensive audit — 3 P0 + 7 P1 findings, v0.5.5 hotfix planned

> First full end-to-end audit since project inception. Driven via tmux
> against `par 0.5.4` (PAR SDK `v0.7.10-62-gb22e17a`) using a chain-of-thought-
> leaking OpenAI-compatible reasoning model. Full audit report:
> `.sisyphus/audits/2026-08-05-comprehensive-walkthrough.md` (local,
> gitignored). Fix soundness verified by deep code-path analysis (file:line
> evidence in report).

**变更前**：v0.5.4 shipped with three marquee features (session management,
clean Ctrl+C exit, partial-UUID resume). Unit tests pass 218/218. No
end-to-end integration testing had ever been performed; the project relied
on unit tests + manual smoke during release.

**变更后**：Comprehensive audit identified **3 release-blocker defects
(P0)** and **7 critical UX defects (P1)**. v0.5.5 hotfix planned in two
waves (see §Wave breakdown below). 4 of the P1s require PAR SDK upstream
fixes (see [2026-08-05] PAR SDK Feedback entry below). Findings and
fix strategies:

**P0 #1 — Plan Mode planner tool filter uses wrong names** (release blocker)
- Symptom: planner agent in Plan Mode can only `grep`; cannot `read`/`find`/`ls`.
- Root cause: `lib/par_code_setup.ml:326-330` filters on `"read_file"` /
  `"find_files"` / `"list_directory"` but PAR SDK exposes them as `read` /
  `find` / `ls` (`/root/dev/PAR/lib/tools/builtin_tools.ml:726,798,880`).
- README "What the planner can do" section repeats the wrong names.
- Fix: rename in filter + planner system prompt + README. ~7 LOC, 15 min.
- Architecturally correct (R1): pure bugfix, no scope compromise.

**P0 #2 — Session management non-functional end-to-end (scope never written)**
- Symptom: `par session list`, `par -r`, `par --continue <prefix>` all return
  empty despite 40 conversations in DB.
- Root cause: write side (`par_code_repl.ml:198,206,253,360,374,434`) calls
  `Runtime.save_conversation rt ?conversation:!conv ()` without `~scope`;
  read side (`par_code_session.ml:31`) filters by `scope`. All 40 DB rows
  have `scope = ''`. Regression introduced in commit `ba3692f` (only the
  read path was updated).
- PAR SDK gap: `Runtime.save_conversation` (`runtime.ml:687`) doesn't
  accept `~scope`, even though the underlying `Sqlite_persistence.save_conversation`
  (`sqlite_persistence.ml:693`) does. See PAR SDK Feedback entry below.
- Fix options:
  - (A) **Architecturally correct**: PAR SDK extends `Runtime.save_conversation`
    to forward `?scope`. ~3 LOC PAR SDK change. **PREFERRED — wait for upstream.**
  - (B) **Scope compromise (R2)**: par-code bypasses Runtime, calls
    `Sqlite_persistence.save_conversation ~scope` directly. Requires
    threading `Types.persistence_service` handle from `par_code_setup.ml`
    through to `par_code_repl.ml`'s `run`/`run_single_shot`. ~20 LOC.
    Retirement plan: revert to Runtime API once PAR SDK ships (R2 — has
    explicit retirement condition).
- Migration: ~40 existing conversations have `scope = ''`. Backfill from
  `checkpoints.project_id` (which IS populated) or treat empty-scope as
  "show in all projects" with `(no project)` marker.
- Fix effort: ~20 LOC (Option B) or ~3 LOC PAR SDK + 5 LOC par-code (Option A).

**P0 #3 — Startup version notice always fires**
- Symptom: every `par` launch (without `PAR_NO_UPDATE_CHECK=1`) prints
  `info: par v0.5.4 is available (current: 0.5.4). Run 'par upgrade'.`
  `par upgrade --check` always exits 1.
- Root cause: `bin/main.ml:654` `| Ok latest when latest <> cur ->`
  compares `"v0.5.4"` (GitHub `tag_name`, with `v`) to `"0.5.4"`
  (`Par_code_version.version`, no `v`). Always unequal. Same bug at
  `main.ml:175` (`par upgrade --check` exit code).
- Fix: strip leading `v` from `latest` before comparing. Helper ~5 LOC +
  2 call-site changes. ~10 min.
- Architecturally correct (R1): pure bugfix.

**P1 #4 — `/cost` token counts always zero** (PAR SDK blocker)
- Symptom: `/cost` shows correct LLM call count but always 0 prompt/output
  tokens.
- Root cause: PAR SDK `openai_provider.ml:259` streams with `"stream":true`
  but omits `stream_options: {"include_usage": true}`. OpenAI-compatible
  APIs only emit usage in the final chunk when explicitly requested.
- Re-tiered from P0 to P1: `/cost` still shows LLM call count and context
  size correctly — degraded, not completely non-functional.
- **PAR SDK fix required** (see Feedback entry). No feasible par-code
  workaround (would need duplicate non-streaming request — defeats
  streaming UI purpose).

**P1 #5 — `par config set` only supports 1 of 21 fields**
- Symptom: `par config set temperature 0.5` → `Unknown config field`.
- Root cause: `lib/par_code_config.ml:295-310` `update_field` hardcodes
  match on `"default_mode"` only.
- Fix effort: ~80-100 LOC (revised up from initial 50 estimate). Each
  field needs type coercion (int/float/bool/string/null) + validation.
  `system_prompt` skipped (multiline — set via wizard only).
- Architecturally correct (R1): consistency fix.

**P1 #6 — `<think>` tag leak corrupts 3 surfaces** (partially PAR SDK blocker)
- Symptom: chain-of-thought tags from reasoning models
  leak into (a) plan files (only `<think>` block persisted), (b) checkpoints
  (4/7 DB rows have empty fields), (c) REPL / `par ask` output.
- Root cause: par-code passes through raw assistant text. PAR SDK HAS a
  `Think_tag_strip` middleware (`/root/dev/PAR/lib/middleware/think_tag_strip.ml`)
  but par-code does NOT register it at any of the 4 `Runtime.make_agent`
  call sites (`par_code_setup.ml:280-286` etc., all default `~middleware:[]`).
  Additionally, `parse_checkpoint_response` (`par_code_checkpoint.ml:191`)
  calls `extract_json_object` without stripping `<think>` first — fragile
  when `<think>` contains JSON examples.
- Fix layers:
  - (a) Register `Think_tag_strip.create ()` middleware at all 4 agents
    (4 LOC) — fixes non-streaming responses.
  - (b) Strip `<think>` in `extract_json_object` (2 LOC) — fixes
    checkpoint parsing.
  - (c) Strip in `persist_plan_file` (2 LOC) — fixes plan file content.
  - (d) Streaming path: need buffer-and-strip in flush_markdown step
    (10-20 LOC state machine) — fixes REPL output.
- Note: existing checkpoint `ead94af2-...` has literal task text
  `"Add a test case verifying parse_checkpoint_response handles responses
  wrapped in think tags"` — team knew, never implemented.

**P1 #7 — `install.sh` exits 0 on failure**
- Symptom: `sh install.sh --version v999.999.999` (nonexistent) prints
  `[error] download failed` but exits 0.
- Root cause: `scripts/install.sh:14` has `set -u` but no `set -e` /
  `set -o pipefail`.
- Fix complexity: `set -e` alone is safe (most error paths already use
  `|| { error; exit 1; }`). `set -o pipefail` is dangerous — grep pipeline
  at line 144 returns non-zero when checksum file has no match. Need
  ~5-8 `|| true` annotations on intentionally-non-fatal commands.
- Architecturally correct (R1).

**P1 #8 — REPL prompt invisible until first response** (re-tiered from P0)
- Symptom: after banner, user sees blank line instead of `(build) par>`.
- Root cause: `lib/par_code_ui.ml:266-267` `render` doesn't flush stdout.
  `render_prompt` (line 468-473) calls `render`. stdout is line-buffered
  (tmux pty); won't flush until next `\n`.
- Fix: add `flush b.out` at end of `render_prompt`. 1 LOC, 2 min.
  (Note: do NOT add flush to `render` itself — `render_line` already
  flushes; double-flushing is harmless but the contract is "render is
  unflushed for batch operations".)
- Architecturally correct (R1).

**P1 #9 — README MCP/Workflows overstatement** (corrected from initial report)
- Initial claim: MCP, Skills, Workflows all unwired.
- **Correction**: Skills IS wired (`par_code_setup.ml:442-444` registers
  `Builtin_skills.builtin_skills`: code-reviewer, summarizer, translator,
  rag-assistant). Only MCP client and Workflows engine are unwired.
- Fix: README capabilities table — annotate MCP as "persistence wired;
  client init deferred — v0.11.0", Workflows as "state persistence
  registered; engine not yet invoked — v0.10.0". Remove Skills entry
  fix (correctly claimed).

**P1 #10 — DROPPED (false positive)**
- Initial claim: `par session show <prefix>` returns EXIT 0 on not-found.
- **Verification**: `bin/main.ml:570-587` correctly calls `exit 1` on all
  error paths (resolve_id error at line 574, load error at line 579,
  Ok None at line 587). Cmdliner exits 0 only on the success path.
- This finding is incorrect; no bug present.

**原因**：
1. Unit tests encoded the same wrong assumptions as the implementations
   they were meant to verify (e.g., `test_par_code_setup.ml` asserts
   the same wrong tool names that `par_code_setup.ml` filters on). The
   tests pass because both sides agree on the wrong contract.
2. No integration test harness drives the public CLI surface end-to-end.
   Per AGENTS.md global §"工程习惯与规矩" R3 ("一次做对"), the project
   needs an integration-test layer (tmux/expect) that asserts on
   observed behavior, not just internal state.
3. The v0.5.4 release notes advertised Session Management without an
   end-to-end smoke test of `par session list` returning non-empty.
   Per §"工程习惯与规矩" R3, advertised features must be smoke-tested
   before ship.

**影响范围**：
- P0 #1: `lib/par_code_setup.ml:326-330, 334-364` + `README.md:281-284`
- P0 #2: `lib/par_code_repl.ml` (6 call sites) + `lib/par_code_session.ml:28-43`
  + `lib/par_code_setup.ml` (thread persistence through) + PAR SDK `runtime.ml:687`
- P0 #3: `bin/main.ml:175, 654`
- P1 #4: PAR SDK `openai_provider.ml:259`
- P1 #5: `lib/par_code_config.ml:295-310`
- P1 #6: `lib/par_code_setup.ml` (4 agent sites) + `lib/par_code_checkpoint.ml:174-192`
  + `lib/par_code_plan_tools.ml:138-150` + `lib/par_code_ui.ml:301-307` (flush_markdown)
- P1 #7: `scripts/install.sh:14, 144`
- P1 #8: `lib/par_code_ui.ml:468-473`
- P1 #9: `README.md:8-10, 37-39`

**回退方式**：Audit itself is documentation-only; no code changes to
revert. Each fix ships as an atomic commit in v0.5.5 / v0.5.6 (per wave
breakdown below). Individual revert via `git revert <commit>`.

**已知限制**：
- 3 of the 10 findings (P0 #2, P1 #4, P1 #6 streaming) require PAR SDK
  upstream changes. User will direct PAR SDK team to confirm + fix before
  v0.5.5 Wave 2 begins (per user instruction 2026-08-05).
- Audit did not exercise: actual `par upgrade` self-replace runtime test
  (code-reviewed only — atomic_replace + smoke + rollback looks solid),
  context compaction at 100k+ tokens (cost-prohibitive), macOS/ARM
  cross-platform builds (hardware-bound). These remain as future audit work.
- Coverage matrix of feature → test existence not produced (future work).
- Audit was conducted against locally-built binary on PAR SDK
  `v0.7.10-62-gb22e17a`. Release artifact at github.com/jcz2020/par-code
  is built against PAR SDK `v0.8.2-3-ga377a70` — minor SDK version skew.
  Re-running P0/P1 verification against the release binary is recommended
  after v0.5.5 ships.

### Wave breakdown for fixes

**Wave 1 (par-code only, ships as v0.5.5 immediately)**:
- P0 #1 — Plan Mode tool filter fix (~7 LOC, 15 min)
- P0 #3 — Version comparison fix (~7 LOC, 10 min)
- P1 #8 — REPL prompt flush (1 LOC, 2 min)
- P1 #9 — README MCP/Workflows annotation (5 LOC docs, 10 min)

**Wave 2 (after PAR SDK fixes ship, v0.5.6 or v0.5.5延期)**:
- P0 #2 — Session scope write (3 LOC PAR SDK + 5 LOC par-code, OR
  20 LOC par-code bypass if PAR SDK can't ship promptly)
- P1 #4 — Token tracking via `stream_options.include_usage` (3 LOC PAR SDK)
- P1 #6 — `<think>` tag middleware registration (4 LOC par-code after
  PAR SDK exposes clean middleware constructor) + extract_json_object
  strip (2 LOC) + persist_plan_file strip (2 LOC) + streaming state
  machine (10-20 LOC)

**Wave 3 (par-code only, v0.6.0 bundle)**:
- P1 #5 — `par config set` extended to all 20 settable fields (~80-100 LOC)
- P1 #7 — install.sh `set -e` + audit of intentional non-zero exits (~5-8 LOC)

**Wave 4 (process improvement, ongoing)**:
- Integration test harness: tmux/expect-based E2E tests for each P0/P1 path
- Test coverage matrix: feature → test existence audit
- Per-release smoke checklist: every advertised feature gets an E2E test
  before ship

## [2026-08-05] PAR SDK Feedback: 3 gaps surfaced by v0.5.4 audit

**Tag**: PAR SDK Feedback

**变更前**：v0.5.4 audit identified three PAR SDK gaps that block par-code
fixes. Per AGENTS.md §1 (PAR SDK boundary), par-code cannot fix these
in-tree.

**变更后**：No PAR SDK change yet. User will direct PAR SDK team to
confirm + fix before v0.5.5 Wave 2 work begins (per user instruction
2026-08-05). par-code Wave 1 fixes (P0 #1, P0 #3, P1 #8, P1 #9) do NOT
depend on PAR SDK and can proceed immediately.

**原因**：Per AGENTS.md §1 and the par-code `par-sdk-feedback` skill,
gaps discovered during par-code development must be filed upstream with
file:line evidence, severity, and a workaround status. Per STRATEGY.md
§2 (Dual Role), the first response to a PAR limitation is to fix PAR,
not work around it in par-code.

**影响范围**：Upstream PAR SDK only (`/root/dev/PAR/`). Zero par-code
source changes from this entry alone.

**回退方式**：N/A (filing only).

**已知限制**：

1. **`Runtime.save_conversation` doesn't accept `?scope` parameter**
   (`/root/dev/PAR/lib/core/runtime.ml:687-694`). The function signature
   is `save_conversation rt ?(conversation : Types.conversation option) ()`
   but the underlying persistence service fn type at
   `/root/dev/PAR/lib/core/types.ml:1243` IS `save_conversation_fn :
   ?scope:string -> string -> conversation -> (...)`, and the sqlite
   implementation at `/root/dev/PAR/lib/persistence/sqlite_persistence.ml:693`
   correctly binds `?scope` to the `scope` column. The Runtime wrapper
   simply drops the parameter.
   - **Severity**: HIGH — blocks P0 #2 (session management non-functional).
   - **Recommended upstream fix**: Add `?scope:string` parameter to
     `Runtime.save_conversation`, forward to `save_conversation_fn`.
     ~3 LOC + signature update in `runtime.mli`.
   - **par-code workaround**: bypass Runtime.save_conversation in
     `par_code_repl.ml`, call `Sqlite_persistence.save_conversation ~scope`
     directly (pattern already used in `par_code_session.ml:120` for fork).
     Requires threading `Types.persistence_service` from setup through to
     repl. ~20 LOC. **Workaround is a scope compromise (R2)** with
     retirement plan: revert to Runtime API once upstream ships.

2. **`openai_provider` streaming omits `stream_options.include_usage`**
   > **Retired [2026-08-15]**: fixed in PAR SDK 0.8.3 (stream_options.include_usage + empty-choices usage propagation); /cost add_usage consumes streamed usage since v0.5.6.
   (`/root/dev/PAR/lib/providers/openai_provider.ml:259`). The provider
   adds `("stream", `Bool true)` to the request body but never adds
   `("stream_options", `Assoc [("include_usage", `Bool true)])`. Per
   the OpenAI-compatible streaming spec, the final chunk omits the
   `usage` field unless `include_usage: true` is explicitly requested.
   PAR SDK's
   usage-parsing code at `openai_provider.ml:372-374, 541-543` is correct
   — the data simply never arrives.
   - **Severity**: MEDIUM — degrades par-code `/cost` slash command
     (claim 14.1 broken: token counts always zero).
   - **Recommended upstream fix**: When `stream=true`, add
     `("stream_options", `Assoc [("include_usage", `Bool true)])` to
     the request body in `build_request_body`. ~3 LOC.
   - **par-code workaround**: NONE feasible. The REPL UI requires
     streaming for responsive output; a duplicate non-streaming request
     would double LLM cost + latency.

3. **`<think>` tag handling not exposed as default middleware**
   (`/root/dev/PAR/lib/middleware/think_tag_strip.ml` exists but is opt-in).
   Reasoning models (those that emit chain-of-thought inline such as
   `<think>...</think>` tagged variants) corrupt plan files, checkpoints,
   and REPL output. PAR SDK HAS the middleware but par-code (and
   likely other SDK consumers) doesn't know to register it. Result:
   CoT tags corrupt plan files, checkpoints, and REPL output.
   - **Severity**: MEDIUM — UI pollution across 3 surfaces.
   - **Recommended upstream fix** (one of):
     - (a) Make `Think_tag_strip` part of the default middleware stack
       when an OpenAI-compatible provider is detected. Most non-reasoning
       models don't emit `<think>` so the middleware is a no-op for them.
     - (b) Add a `Types.llm_response.reasoning : string option` field and
       have providers parse `<think>` into it, leaving `text` clean.
       Cleaner long-term but requires API change.
     - (c) Document the middleware prominently in PAR SDK quickstart so
       consumers know to register it.
   - **par-code workaround**: register middleware at all 4
     `Runtime.make_agent` sites in `par_code_setup.ml` (~4 LOC). Plus
     add explicit `<think>` strip in `par_code_checkpoint.ml:extract_json_object`
     and `par_code_plan_tools.persist_plan_file` (4 LOC). Plus streaming
     state machine (10-20 LOC). Total ~20-30 LOC.

**Re-evaluation trigger**: PAR SDK 0.9.0 release. **Would enable**: clean
P0 #2 fix (3 LOC instead of 20), accurate `/cost`, clean CoT model support
without per-call-site workarounds.

## [2026-08-04] v0.5.2–v0.5.4 shipped — Streaming fix + REPL polish + Session management

**变更前**：v0.5.1 shipped Plan CLI + git tools but had three critical UX issues:
(1) provider streaming failures caused silent empty responses, (2) tool
indicator triple-rendering + bash confirmation stdin contention made the REPL
messy, (3) session resume required copy-pasting 36-char UUIDs with no way to
list or browse past sessions.

**变更后**：Three patch releases shipped:
- v0.5.2: Streaming fallback — after invoke returns Ok, if no Text_delta was
  streamed, print `resp.text` as fallback. If `resp.text` is also empty, print
  a diagnostic warning instead of silently showing nothing.
- v0.5.3: Removed redundant `tool_call_hook` (triple→double indicator). Bash
  confirmation reads `/dev/tty` instead of `stdin` (fixes stdin contention
  where user input during long bash commands was swallowed). Ctrl+C exits
  cleanly (`Bye!` + exit 0) instead of crash-like (`Interrupted` + exit 130).
- v0.5.4: New `par session list/show/fork` CLI commands. Session listing shows
  ID prefix + auto-generated title (first user message) + last activity +
  event count. `--continue` accepts partial UUIDs (unique prefix resolution).
  Session fork copies conversation to new session ID. New module
  `lib/par_code_session.ml/mli`.

**原因**：These are quality-of-life fixes that make par-code practical for
daily use. The streaming fallback fixed a show-stopper bug (no response from
certain OpenAI-compatible providers when streaming delivered no chunks).
The REPL fixes addressed output readability. Session
management was the #1 UX gap vs competitor tools — users couldn't discover
or resume past sessions without external tools.

**影响范围**：
- v0.5.2: `lib/par_code_repl.ml` (streaming callback + fallback print)
- v0.5.3: `lib/par_code_setup.ml` (removed tool_call_hook + /dev/tty),
  `lib/par_code_repl.ml` (Ctrl+C clean exit), `lib/par_code_ui.ml` (event
  match arms)
- v0.5.4: `lib/par_code_session.ml/mli` (new), `bin/main.ml` (session CLI +
  is_chat_mode), `bin/cli_args.ml` (session args), `lib/par_code_repl.ml`
  (partial ID resolution in load_initial_conv)

**回退方式**：Each release is independent. Revert via `git revert <tag>`.
Session management is pure addition — removing it doesn't affect v0.5.0 Plan
Mode or v0.5.1 Plan CLI functionality.

**已知限制**：
1. Session titles are derived from the first user message (truncated to 50
   chars). No AI-generated titles or manual rename yet.
2. Partial ID resolution loads up to 200 sessions for prefix matching —
   adequate for now but could be slow with thousands of sessions.
3. Fork copies the full conversation but does NOT copy checkpoints or
   memory associations — the forked session starts fresh for checkpoint
   tracking.
4. `--resume` (most recent) still loads across all projects (no scope
   filter on the Runtime API). Only `par session list` and `--continue`
   are project-scoped.

## [2026-07-29] v0.5.1 shipped — Plan CLI + Git Tools

**变更前**：v0.5.0 shipped Plan Mode but deferred 4 items to §17: `par plan
list/show/prune` CLI subcommands and dedicated `git_status`/`git_log`
read-only tools for the planner agent. The planner had no way to inspect
git state (its tool filter excluded bash), and saved plans accumulated in
`.par/plans/` with no management interface.

**变更后**：v0.5.1 ships. Version bumped to 0.5.1 in dune-project +
par_code.opam + test assertion. Tag v0.5.1 pushed; Release workflow builds
Linux x64/arm64 + macOS arm64. Four items delivered:
1. `par plan list` (default for bare `par plan`) — lists `.par/plans/*.md`
   with filename, size, parsed creation timestamp (newest-first).
2. `par plan show <file>` — reads plan content, auto-appends `.md`.
3. `par plan prune --older-than <days>` — deletes old plans by filename
   timestamp (not mtime).
4. `git_status` + `git_log` — read-only tool bindings using `Eio.Process`
   with `tok.switch` for fiber safety. Planner filter updated from 6→8
   read-only tools.

New files: `lib/par_code_git_tools.ml/mli`, `lib/par_code_plan_tools.mli`.
Modified: `par_code_plan_tools.ml` (+list/show/prune/parse_plan_timestamp),
`par_code_setup.ml` (git tool registration + planner filter + prompt),
`bin/cli_args.ml` + `bin/main.ml` (plan subcommands + is_chat_mode).
Tests: 13 plan tools + 10 git tools = 23 new tests (211 total).

**原因**：Collects v0.5.0's deferred items into a focused patch release.
Plan CLI makes the accumulated `.par/plans/` directory manageable. Git
tools give the planner visibility into working-tree state and commit
history — essential for producing accurate plans. Both are small,
self-contained features that round out the Plan Mode UX.

**影响范围**：14 files (10 modified, 4 new). Zero PAR SDK changes.
Zero new dependencies (eio already in lib/dune). Users: `curl install.sh
| bash` now installs v0.5.1; existing v0.5.0 users get offered the
upgrade via startup version check.

**回退方式**：Git tag and GitHub Release are permanent. Code state can
be reverted via `git revert`. The plan CLI and git tools are pure
additions — removing them doesn't affect v0.5.0 Plan Mode functionality.

**已知限制**：
1. `git_log` count parameter not validated/clamped — negative values
   produce invalid git args, but git exits non-zero and the handler
   returns a clean error. Read-only, no security impact.
2. `show_plan` reads outside `.par/plans/` if given a path like
   `../../etc/passwd` — consistent with `cat` behavior for a local CLI
   (same-user, no privilege boundary). Defense-in-depth (basename-only)
   deferred.
3. `parse_plan_timestamp` uses Fliegel-Van Flandern algorithm — handles
   all Gregorian dates correctly. The earlier v0.5.1-dev JDN float
   formula had a +0.5 day offset bug, now fixed.

## [2026-07-28] v0.5.0 ARM64 build: pin uring 2.7.0 to avoid vendored liburing failure

**变更前**：Docker build for ARM64 AlmaLinux 8 pulled `eio.1.4` (latest from
opam), which requires `uring >= 2.15.0`. `uring.2.15.0` builds its own
vendored liburing from source, which fails to link on ARM64 AlmaLinux 8
(`collect2: ld returned 1 exit status`). x86_64 was unaffected (possibly
due to Docker layer cache from prior releases).

**变更后**：Dockerfile pins `uring 2.7.0` before pinning PAR SDK. This
cascades the opam solver to `eio.1.3` (which constrains
`uring < 2.14.0`). `uring.2.7.0` does not build vendored liburing — it
links against the system liburing installed via `liburing-devel`.

**原因**：ARM64 users (Raspberry Pi, AWS Graviton) need pre-built binaries.
Skipping ARM64 was considered (commit `5969d36`) but reversed after root
cause analysis. The pin is a par-code-side workaround — no PAR SDK change.

**影响范围**：`scripts/docker/linux-bundle.Dockerfile` only. Affects both
x86_64 and ARM64 Docker builds (x86_64 unaffected by the pin since it was
already using a compatible uring version via cache).

**回退方式**：Remove the `opam pin add uring 2.7.0 -y` line from the
Dockerfile. Upstream fix: when `eio.1.4+` / `uring.2.15.0+` ARM64
compilation is fixed upstream, the pin becomes unnecessary.

**已知限制**：Pins par-code's Docker builds to `eio.1.3` instead of latest.
When PAR SDK adds features that require `eio.1.4+`, the pin will need to be
revisited (either fix the ARM64 liburing build or find an alternative).

## [2026-07-28] v0.5.0 plan_exit auto-persist (post-invoke mode-change detection)

**变更前**：When the planner called `plan_exit` tool to self-switch from
Plan to Build, no plan file was persisted (the tool handler signature
`Yojson.t -> cancellation_token -> handler_result` lacks conversation
access). Only manual `/build` slash command persisted plans.

**变更后**：REPL checks after each `Runtime.invoke`: if mode transitioned
Plan→Build during the invoke (detected via `mode_before_invoke` capture),
automatically calls `persist_plan_file` from the returned conversation.

**原因**：Agent self-switching via `plan_exit` is the smooth UX path
("Plan ready, switching to build"). Losing the plan on this path was
broken UX.

**影响范围**：`lib/par_code_repl.ml` (14 lines added in the invoke
result handling section).

**回退方式**：Remove the post-invoke mode-change check block.

**已知限制**：If the invoke returns Error (no conversation update),
persistence is skipped. The plan content is still in the streamed output
but not saved to file.

## [2026-07-27] v0.5.0 Plan Mode Architecture

**变更前**: par-code had a single "par" agent that both investigated and
modified code. No mode separation; the agent could write/edit/bash at any
time.

**变更后**: Two registered agents, "par" (build, all tools) and "planner"
(read-only subset: read_file/grep/find_files/list_directory/recall_memory/
search_history/plan_exit). Mode switch = swap `~agent_id` in
`Runtime.invoke`. Conversation shared across both agents. Plan output
persisted to `.par/plans/<ISO8601>.md`. `plan_enter`/`plan_exit` tools let
the agent self-switch.

**原因**: Plan mode (research, plan, execute) is the v0.5.0 capability.
Per-agent tool isolation is PAR SDK's intended primitive, so the LLM only
sees tools registered on the current agent. Two-agent design also sets up
v0.6.0 subagent delegation.

**影响范围**: New files `lib/par_code_mode.ml/mli`, `lib/par_code_plan_tools.ml`.
Modified: `par_code_setup.ml` (planner registration + tool registration),
`par_code_repl.ml` (mode-aware dispatch + slash commands + appendix),
`par_code_ui.ml/mli` (render_prompt mode param), `par_code_config.ml`
(default_mode field), `bin/main.ml` (config set subcommand).

**回退方式**: Set `default_mode: build` in config (already default). The
plan mode code paths are dormant unless the user types `/plan` or the agent
calls `plan_enter`. Removing v0.5.0 = delete the new files + revert the
modified files.

**已知限制**:
1. Module-level mutable ref (`Par_code_mode.current`) — single-runtime
   assumption. Documented in `.mli`.
2. D4 scope compromise: plan output is free-form markdown (no `submit_plan`
   tool). Retirement plan: v0.6.0 evaluates structured plan fields.
3. Plan/Build conversation history is shared — planner sees past builder
   tool calls, builder sees past planner analysis. Integration tested but
   may require prompt engineering for edge cases.

## [2026-07-27] PAR SDK Feedback: First-class mode concept

**Tag**: PAR SDK Feedback

**变更前**: par-code v0.5.0 simulates "modes" (Plan/Build) by swapping
`~agent_id` in `Runtime.invoke` and maintaining a module-level mutable
ref `Par_code_mode.current`.

**变更后**: No PAR SDK change. par-code works around the gap.

**原因**: PAR SDK has no first-class `current_mode` field on Runtime or
invoke_context. The workaround is functional but adds par-code-side state
management that PAR SDK could own.

**影响范围**: par-code only. Future PAR SDK evolution.

**回退方式**: N/A (no PAR SDK change to revert).

**已知限制**:
- Priority: low (v0.5.0 ships without it)
- Re-evaluation trigger: if v0.6.0+ adds more modes (debug, review,
  refactor), the agent-swap pattern becomes unwieldy. At that point,
  request PAR SDK to add `mode : string` field on invoke_context or
  runtime.
- Would enable: mode-aware hooks (instead of agent-swap), mode-transition
  events, cross-session mode persistence in SDK.

## [2026-07-27] PAR SDK Feedback: Plan/task primitive

**Tag**: PAR SDK Feedback

**变更前**: par-code v0.5.0 stores plans as markdown files in
`.par/plans/<timestamp>.md`. No PAR SDK primitive for plan artifacts.

**变更后**: No PAR SDK change. Plans are app-level.

**原因**: PAR SDK has no "task" or "plan" artifact type. Plans are
conversation content + files.

**影响范围**: par-code only. Future PAR SDK evolution.

**回退方式**: N/A.

**已知限制**:
- Priority: medium (v0.6.0 will feel the gap)
- Re-evaluation trigger: v0.6.0 subagent coordination needs structured
  plan handoff between builder and delegated planner subagent. At that
  point, request PAR SDK to add a `Task` or `Plan` artifact type.
- Would enable: cross-agent plan sharing, plan status tracking
  (not-started / in-progress / complete), plan-based tool filtering.

## [2026-07-21] v0.4.5: UI abstraction layer — composable styled images

**变更前**: par-code used `Printf.printf`/`Printf.eprintf` directly throughout
lib/ and bin/ (175 call sites across 8 files). No structured rendering — LLM
streaming output was plain text, tool events were single-line `→ X ✓`,
markdown was unrendered. PAR SDK chunk variants (Tool_call_start,
Tool_call_delta, Usage_update) and event variants (Tool_progress,
Bash_invoked, Bash_completed) were silently discarded via `_ -> ()`.

**变更后**: New `lib/par_code_ui.ml` module provides a composable styled image
abstraction. Business code builds `Ui.image` values via primitives (`text`,
`textf`, composition operators `<|>`/`<->`, layout `hpad`/`vpad`/`hsnap`).
Backend abstraction renders images to terminal via ANSI escape codes.
13 high-level `render_*` functions handle common patterns (errors, warnings,
LLM chunks, tool events, tables, cost summaries). All 175 printf sites
migrated. All PAR SDK chunk/event variants now rendered.

**原因**: User feedback identified two concerns: (1) current output is visually
rough (no colors, no markdown rendering, no structured tool cards), (2)
continuing to add features on top of printf-based rendering would increase
future TUI refactor cost. The abstraction layer solves both: immediate visual
improvement via ANSI + structured layout, and future-proof API that maps 1:1
to Notty and Matrix/Mosaic TUI backends.

**影响范围**: 2 new modules (par_code_ui.ml/mli, par_code_ui_markdown.ml/mli),
7 modified files (all lib/ + bin/), 2 new test files (73 new tests).
Zero new external dependencies.

**回退方式**: Each file's printf→Ui migration is a pure output-mechanism swap.
Reverting to printf requires restoring the old code (the logic is unchanged,
only the output calls differ). The Ui module itself is a pure addition.

**已知限制**: Streaming markdown handles single-line constructs only. No syntax
highlighting. Basic table rendering (no wrapping). Future TUI backend (v0.14.0)
will add Mosaic/Matrix as an alternative render target.

## [2026-07-21] v0.4.5: streaming markdown state machine

**变更前**: LLM streaming output was rendered as plain text via
`Printf.printf "%s%!" text`. No markdown parsing — headings, bold, code
blocks, etc. appeared as literal markdown syntax in the terminal.

**变更后**: `lib/par_code_ui_markdown.ml` implements a streaming markdown
parser. Line-based state machine buffers incomplete lines, parses complete
lines for inline formatting (bold, italic, code, links), and handles block
constructs (headings, code fences, lists, quotes). Output is ANSI-styled text.
Round-trip property verified: feeding a document in arbitrary chunks produces
identical output to feeding it whole.

**原因**: Markdown rendering is the #1 visual improvement for LLM output.
Streaming (incremental) parsing is required because LLM output arrives token
by token, not as a complete document. No OCaml streaming markdown library
exists (omd is stale alpha, cmarkit is for complete documents). In-house
state machine based on streaming-markdown.js pattern.

**影响范围**: `lib/par_code_ui_markdown.ml` (318 lines) + `.mli` (41 lines),
`test/test_par_code_ui_markdown.ml` (37 tests including 3 round-trip property tests).

**回退方式**: Disable markdown rendering by routing Text_delta chunks directly
to `output_string` instead of through the markdown state machine. The module
is a pure addition.

**已知限制**: Single-line constructs only (no multi-line bold). Hand-rolled
parser (no regex lib) — handles common cases but may miss edge cases in
Complex CommonMark. Strikethrough deferred (terminal support varies).

## [2026-07-20] v0.4.3: per-session token accumulator for `/cost` command

**变更前**: par-code's REPL had no way to show token usage. PAR SDK's
`Metrics.counters` type tracks only operational counts (`llm_requests_total`,
`task_completed_total`, `task_failed_total`, `tool_invocations_total`,
`events_published_total`, `events_dropped_total`) — no token-level fields.
`Types.usage_stats` carries per-call token counts (`prompt_tokens`,
`completion_tokens`, `total_tokens`, etc.) returned in
`invoke_result.response.usage`, but nothing accumulated these across calls.

**变更后**: `lib/par_code_repl.ml` adds an immutable `cost_state` record
plus a mutable `cost_state ref` in the `run` function. After each
`Runtime.invoke` returns `Ok { Types.response; conversation }`, the
accumulator is updated: `cost := add_usage !cost resp.Types.usage`. Error
branches do NOT touch the accumulator. A new `/cost` slash command prints
the accumulator state, current context size (via
`Par_code_context.token_estimate !conv`), turn count, and the operational
metrics list from `Runtime.metrics_snapshot rt`.

**原因**: `/cost` was the top P0 user-pain item from the v0.4.2 post-release
review. Token usage visibility is foundational for users to understand
session cost and debug context-window exhaustion. PAR SDK's `Metrics` module
architecture (operational counts only) means token accumulation must live
in downstream consumers; par-code is the right place.

**影响范围**: `lib/par_code_repl.ml` (+72 lines: new `cost_state` type,
`empty_cost`, `add_usage`, `format_cost_output` helpers, `cost` ref,
`/cost` slash command, `/help` update, Ok-branch accumulator update),
`test/test_par_code_repl.ml` (NEW: 7 tests covering cost_state operations
and format_cost_output formatting).

**回退方式**: Remove the `cost` ref, `add_usage` call in Ok branch, `/cost`
slash command case, and `/help` line. The accumulator is a pure addition
with no side effects on existing code paths.

**已知限制**: Async checkpoint/extraction LLM calls (v0.4.1 Eio.Fiber.fork
dispatch) bypass the accumulator — their fiber's metrics are discarded.
`/cost` output explicitly notes this exclusion. Affects ~5-10% undercounting
in long sessions. Acceptable for v0.4.3; tracked for v0.5.0+ if metrics
visibility becomes important (would require PAR SDK enhancement to merge
fiber metrics back into `rt.metrics`).

## [2026-07-20] v0.4.3: memory `recall` usage-field workaround (PAR SDK limitation)

**变更前**: `Par_code_memory.recall` delegated to
`Sqlite_memory.search` (PAR SDK), which returns
`Memory_object.memory_object list`. That type lacks `last_used_at` and
`usage_count` fields entirely. par-code's `memory_of_object` conversion
hardcoded these to `None` / `0`. Result: the `recall_memory` LLM tool
showed stale usage stats even though the DB columns were being maintained
correctly by PAR SDK's internal `Sqlite_memory.search_fts` bump_usage.

**变更后**: `Par_code_memory.recall` now runs a supplementary parameterized
SQL query (`fetch_usage_stats`) after `Sqlite_memory.search` returns. The
query binds all returned memory IDs via `Sqlite3.bind` (never string
interpolation — injection-safe), reads `(last_used_at, usage_count)` from
the `memory_entries` table, and the converted `memory` records are patched
via immutable record update before return. Empty result list short-circuits
to avoid generating invalid `IN ()` SQL. Exceptions in the supplementary
query are caught and degrade gracefully to returning unpatched memories
(consistent with par-code's existing `with _ -> ()` style for raw SQL).

**原因**: PAR SDK's `Memory_object.t` (`lib/memory/memory_object.mli:1-11`)
was designed without usage-tracking fields. The DB schema has the columns
(`sqlite_memory.ml:81-82`), the SDK's `row_to_memory` reads them but
discards (underscore-prefixed at `sqlite_memory.ml:208-212`), and
`search_fts` internally bumps them via private `bump_usage`
(`sqlite_memory.ml:327, 363, 379, 399, 417, 482`). The data is in the DB
and being maintained — it just isn't surfaced through the SDK's public
type. Per AGENTS.md §1 (PAR SDK boundary), the workaround belongs on the
par-code side, with PAR SDK feedback filed for the upstream fix.

**影响范围**: `lib/par_code_memory.ml` (+30 lines: `fetch_usage_stats`
helper + `recall` modification), `test/test_par_code_memory.ml` (+2 new
tests: `recall_usage.returns_usage_fields` and
`recall_usage.safe_with_metachar_ids` — adversarial SQL injection test).

**回退方式**: Revert `recall` to direct `List.map memory_of_object results`.
The supplementary query is a pure addition.

**已知限制**: One extra SQL query per `recall` call (negligible — indexed
by `ext_id`, returns ≤ `limit` rows). The underlying PAR SDK limitation
remains: `Memory_object.t` still lacks the fields, so any future code path
that uses `Sqlite_memory.search` directly (without going through par-code's
`recall`) will still drop them. PAR SDK feedback filed separately
([2026-07-20] PAR SDK Feedback entry below).

## [2026-07-20] PAR SDK Feedback: Memory_object.t lacks usage-tracking fields

> **Superseded [2026-08-09]**: PAR SDK v0.8.1 shipped `last_used_at` and
> `usage_count` as public fields on `Memory_object.memory_object` (CHANGES.md
> v0.8.1 §"Memory service": "exposed on public type — were internal-only,
> maintained by `bump_usage`, affected `list_all` ordering"). par-code
> consumes them directly at `lib/par_code_memory.ml:304-305`
> (`memory_of_object` conversion reads `obj.Memory_object.last_used_at` and
> `obj.Memory_object.usage_count`). The v0.4.3 supplementary-SQL workaround
> in `Par_code_memory.recall` is fully removed; no `fetch_usage` or
> `supplementary` references remain. The raw-SQL paths in `row_to_memory`
> (line 311+) are unrelated bulk-listing queries, not the recall workaround.
> Retirement recorded as part of the v0.7.0 PAR SDK upgrade assessment.

Per global AGENTS.md §1 and the par-code par-sdk-feedback skill, one PAR
SDK gap surfaced during v0.4.3 implementation. Tracked here for upstream
action; does not block v0.4.3 (worked around in par-code).

1. **`Memory_object.memory_object` lacks `last_used_at` / `usage_count`
   fields** (`lib/memory/memory_object.mli:1-11`). The DB schema has both
   columns (`sqlite_memory.ml:81-82`); the SDK's `row_to_memory` reads
   them but discards (`sqlite_memory.ml:208-212`, underscore-prefixed);
   the SDK's `search_fts` internally bumps them via private `bump_usage`
   (`sqlite_memory.ml:327, 363, 379, 399, 417, 482`). The data is in the
   DB and being maintained — it just isn't surfaced through the SDK's
   public type. Downstream consumers needing usage stats from search
   results must do a supplementary SQL fetch (par-code v0.4.3 workaround
   in `Par_code_memory.recall`). **Severity**: medium (architectural
   paper-cut; the type design implies usage-tracking is unsupported,
   when in fact it's half-implemented but invisible).

   Suggested upstream fix: add `last_used_at : float option` and
   `usage_count : int` to `Memory_object.memory_object`. Update
   `row_to_memory` to populate them (read columns 8-9 instead of
   discarding). Update `Sqlite_memory.add` signature to NOT accept them
   (correct as-is: new memories start at 0/None). No schema migration
   needed — columns already exist.

## [2026-07-19] v0.4.2: critical fix — multi-turn conversation context (PAR SDK 0.7.8)

**变更前**: v0.4.0 and v0.4.1 shipped a binary bundling PAR SDK 0.7.8
*before* the engine.ml fix landed. PAR SDK's `Engine.run_agent` had a bug
at `engine.ml:1024-1029` (the `Stop`/`Content_filter` terminal branch of
the ReAct loop): the `add_assistant_message` call was missing — every
other terminal branch called it. The result: `Runtime.invoke` returned
an `invoke_result` whose `response.text` held the final assistant content
but whose `conversation.messages` was missing the corresponding
`{role=Assistant; ...}` entry. This silently degraded:

- Multi-turn coherence: the LLM could not see its own prior responses on
  subsequent turns (the conversation passed via `?conversation` lacked
  Assistant entries).
- Checkpoint-writer / extractor quality: the LLM saw only the user side
  of the dialogue.

**变更后**: PAR SDK 0.7.8 fixed the root cause via a single egress wrap
at the loop boundary (`engine.ml:1165`:

  `let conv_final = if needs_append then add_assistant_message conv_pre resp else conv_pre in`)

— eliminating the "remember-to-call-add_assistant_message" pattern that
had already produced one missing-branch bug. Oracle audited the fix
across three rounds of review; the final commit closed an idempotency
hole where the egress wrap could double-append in handoff scenarios.

par-code v0.4.2 rebuilds against the fixed PAR SDK 0.7.8. No par-code
source changes beyond version bump and documentation sync. Manual smoke
2026-07-19 confirmed: 2-turn session now produces `[System; User;
Assistant; User; Assistant]` in `conv.messages` (was `[System; User;
User]` before the fix); `/checkpoint` successfully stores; extraction
runs.

**原因**: multi-turn coherence is foundational to coding-agent quality.
v0.4.0 and v0.4.1 users have been silently affected. Critical-path
patch release — no other changes bundled.

**影响范围**: Binary-only rebuild. `dune-project`, `par_code.opam`,
`test/test_par_code.ml` (version assertion bumped 0.4.1 → 0.4.2),
`README.md` (Status line + roadmap), `CHANGES.md` (v0.4.2 section;
v0.4.1 Known Limitations note updated to point at v0.4.2 as the fix),
`docs/STRATEGY.md` (§8 + §9), this DECISIONS entry.

**回退方式**: Revert to PAR SDK pre-fix state and rebuild (no par-code
source rollback needed). Discouraged — the fix is architecturally
correct (single egress wrap is strictly better than 7 scattered inline
appends).

**已知限制**: None. The fix is closed-form — every Ok-bearing terminal
path now flows through the single egress wrap. PAR SDK 0.7.8's test
suite includes P0 handoff + generate coverage that exercises this path
(added in commit `0e835a1`).

### Historical reference

The bug was discovered during v0.4.1 manual smoke testing (2026-07-19)
when `/checkpoint` showed `[System; User; User]` instead of
`[System; User; Assistant; User; Assistant]`. Explore-agent diagnosis
2026-07-19 traced root cause to `engine.ml:1024-1029`. PAR SDK fix
landed upstream the same day.

## [2026-07-19] v0.4.1: async checkpoint via Eio.Fiber.fork (Oracle SAFE WITH CAVEATS)

**变更前**: v0.4.0 shipped checkpoint-writer + extractor as synchronous
`invoke_generate` calls inside the user's REPL turn. Every N turns (default
10) the user waited 2–5 s while the checkpoint LLM call completed before
the `par>` prompt returned. The v0.4.0 plan had flagged async as a target
but the ckpt_rt workaround (later eliminated) consumed the design surface;
the synchronous-at-turn-boundary path shipped.

**变更后**: `Par_code_checkpoint.run_checkpoint` now dispatches its
`invoke_generate ~save:false ~update_current:false` call via
`Eio.Fiber.fork ~sw:(Par.Runtime.cancellation_root rt)`. The user turn
returns immediately; the LLM call, JSON parse, store, and downstream
`run_extraction` all run in the background fiber. An `in_flight : bool ref`
in the REPL state throttles concurrent dispatches and is reset on every
fiber exit path (Ok/Error/exn) via `Fun.protect`. v0.4.0's
`~save:false ~update_current:false` isolation is preserved unchanged.

**原因**: synchronous checkpoint at every N turns was the most concrete
user-visible flaw in v0.4.0. PAR SDK 0.7.7 already ships `Eio.Fiber.fork`
and `Runtime.cancellation_root`; the v0.4.0 ckpt_rt elimination
([2026-07-18]) cleared the architectural surface needed to consume them
directly. Oracle review (2026-07-19) of every shared-state mutation in
`invoke_generate` (`runtime.ml:859-947`) returned **SAFE WITH CAVEATS**
under `~save:false ~update_current:false` for par-code's single-REPL
workload. The 9 engineering caveats are baked into the implementation.

**影响范围**: `lib/par_code_checkpoint.ml` (run_checkpoint / maybe_checkpoint
signatures gain `in_flight:bool ref`; new `format_checkpoints` and
`truncate_to_last_n` helpers also added in this version),
`lib/par_code_checkpoint.mli` (signature updates + new exposed vals),
`lib/par_code_extractor.ml` (local copy of last-N truncation helper),
`lib/par_code_repl.ml` (new `in_flight_checkpoint` ref in run state;
`/checkpoint` and `/checkpoints` command paths updated; periodic
`maybe_checkpoint` call site updated), `test/test_par_code_checkpoint.ml`
(5 new tests covering Pillar B truncation + Pillar C formatting),
`CHANGES.md` (v0.4.1 section), `docs/STRATEGY.md` (§8 + §9 updated),
`docs/DECISIONS.md` (this entry + 3 PAR SDK feedback items below).

**回退方式**: Revert to synchronous `invoke_generate` (drop the
`Eio.Fiber.fork` wrapper, drop `in_flight` plumbing). All other v0.4.1
changes (Pillar B truncation, Pillar C format_checkpoints, Pillar D
no-op confirmation) are pure additions and can stay.

**已知限制**:
1. Checkpoint/extraction LLM calls no longer appear in `rt.metrics` —
   the fiber's `ctx.metrics_accumulator` is discarded (no `merge_into`).
   Acceptable for v0.4.1; tracked for v0.5.0+ if metrics visibility
   becomes important.
2. `rt.last_llm_call_at` / `rt.last_llm_call_status` may briefly reflect
   the checkpoint call instead of the user's call (lost-update race on
   `runtime.ml:435-436, 442-443`). Diagnostic only; health snapshot
   tolerates stale reads.
3. Async return-immediately behavior verified by manual smoke rather than
   unit test. Mocking `invoke_generate` would require invasive functor
   refactor; deferred.
4. `compute_active_skill_effects` (`runtime.ml:886`) reads
   `rt.user_activated_skills` live (not snapshotted, unlike `invoke`
   at `runtime.ml:742`). Dormant race today — par-code never mutates
   this field after setup — but a future contributor adding mid-session
   skill toggling would activate it. Code comment in `run_checkpoint`
   flags this.

### Oracle evidence summary (full table in `.sisyphus/plans/v0.4.1.md`)

| Shared field | Touch under `~save:false ~update_current:false` | Race | Verdict |
|---|---|---|---|
| `rt.session_id` (`runtime.ml:861-867`) | Write only if None | None — REPL sets at first turn | SAFE |
| `Event_bus.current_session_id` (`event_bus.ml:141-142`) | Unconditional write, no mutex | Theoretical, always same value | SAFE |
| `rt.last_llm_call_{at,status}` (`runtime.ml:435-436,442-443`) | Write (record_llm_*) | Lost-update | SAFE (diagnostic) |
| `rt.metrics` (`metrics.ml:2-7`) | incr_llm via fiber-local ctx | None — invoke_generate never merges | SAFE |
| `rt.current_conversation` (`runtime.ml:938,944`) | Never read; write gated | None | SAFE |
| `rt.user_activated_skills` (`runtime.ml:886`) | Read live (not snapshot) | Dormant in par-code | SAFE |
| `rt.services.llm` | Concurrent HTTP | Stateless providers | SAFE |
| `save_conversation` (`runtime.ml:939-940`) | All paths gated | None | SAFE |

### 9 engineering caveats baked into implementation

1. `try ... with exn` inside fork body — `invoke_generate` handles LLM errors
   but PAR SDK or Eio can raise unexpected exceptions.
2. `~sw:(Par.Runtime.cancellation_root rt)` — not a fresh switch.
3. Snapshot `transcript` and `conv` by value before `Eio.Fiber.fork`.
4. `in_flight : bool ref` throttle; reset via `Fun.protect ~finally`.
5. Do NOT `Promise.await` the fiber handle — fire-and-forget.
6. All three REPL exit paths (SIGINT/EOF/`/quit`) let `rt.cancellation_root`
   teardown propagate cancellation via PAR SDK's normal close path.
7. Accept `rt.metrics` under-count (documented in CHANGES).
8. Accept `last_llm_call_*` flapping (documented in CHANGES).
9. Code comment flags the `user_activated_skills` live read.

### Type-mismatch note (why `Eio.Fiber.fork` instead of `Invoke_context.fork_invoke`)

`Invoke_context.fork_invoke` (`invoke_context.mli:96-100`) is typed for
closures returning `(invoke_result, error_category * conversation) result`,
but `Runtime.invoke_generate` returns `(generate_result, error_category *
conversation) result`. These are distinct types in `types.mli`. The
proposed `fork_invoke`-based sketch in the original v0.4.1 plan would not
have compiled. Using `Eio.Fiber.fork` directly (which is what `fork_invoke`
calls underneath, minus the type-restricted handle wrapping) is the
architecturally correct path. PAR SDK feedback item #3 tracks this gap.

## [2026-07-19] PAR SDK Feedback: 3 items surfaced by v0.4.1 async work

Per global AGENTS.md §1 and the par-code par-sdk-feedback skill, three
PAR SDK gaps surfaced during v0.4.1 implementation. Tracked here for
upstream action; none blocks v0.4.1.

1. **`Event_bus.set_session_id` writes without mutex** (`event_bus.ml:141-142`).
   `publish` reads under `Eio.Mutex.use_ro` (`event_bus.ml:56`), but the
   setter is bare assignment. In par-code's call pattern the value is
   always identical (read from already-set `rt.session_id`), so no
   observable race today. Future PAR SDK consumers that vary session_id
   per fiber would hit this. **Severity**: low (workaround: caller-side
   discipline).

2. **`rt.last_llm_call_at` / `rt.last_llm_call_status` are plain mutable**
   (`runtime.ml:435-436, 442-443`). Lost-update race under concurrent
   fibers. **Severity**: low (diagnostic only; readers at
   `runtime.ml:1776-1777` health snapshot and `par_capi.ml:1132-1136`
   FFI tolerate stale reads).

3. **`Runtime.invoke_async` lacks `?save` / `?update_current`** (re-affirmed
   from v0.4.0 feedback). The closure signature of
   `Invoke_context.fork_invoke` (`invoke_context.mli:96-100`) is typed
   for `invoke_result`, not `generate_result`. Both gaps force consumers
   needing async + isolation to bypass PAR SDK's async primitives and
   call `Eio.Fiber.fork` directly. **Severity**: medium (architectural
   paper-cut; encourages consumers to invent their own async patterns).

## [2026-07-18] Architecture: eliminate ckpt_rt, use PAR SDK 0.7.7 save/isolation controls

**变更前**：v0.4.0 used a separate checkpoint Runtime (`ckpt_rt`) with no-op persistence to isolate checkpoint/extractor `invoke_generate` calls from the user's Runtime. This was a ~50-line workaround for PAR SDK's lack of save/isolation controls.

**变更后**：PAR SDK v0.7.7 shipped `?save:bool` and `?update_current:bool` on `invoke_generate`, and `?conversation:` on `save_conversation`. par-code now runs checkpoint/extractor on the user's Runtime with `~save:false ~update_current:false`. The separate Runtime, no-op persistence, and second LLM service are eliminated. Exit paths use `save_conversation ?conversation:!conv` to save the authoritative ref directly.

**原因**：The ckpt_rt was a workaround for a PAR SDK limitation. With the limitation fixed at root (PAR SDK 0.7.7), the workaround is unnecessary overhead — a second Runtime, second LLM connection, and duplicate agent registrations. Removing it simplifies the architecture and reduces resource consumption.

**影响范围**：`lib/par_code_checkpoint.ml` (run_checkpoint/maybe_checkpoint use rt instead of ckpt_rt), `lib/par_code_extractor.ml` (invoke_generate gains ~save:false ~update_current:false), `lib/par_code_setup.ml` (removed ckpt_rt creation + agent registrations), `lib/par_code_repl.ml` (removed ~ckpt_rt parameter), `bin/main.ml` (simplified callbacks).

**回退方式**：Revert to ckpt_rt architecture. The checkpoint module still accepts `~rt` which can be either the user's or a separate Runtime.

**已知限制**：`invoke_generate` with `~save:false ~update_current:false` still mutates `rt.session_id` (if None), `event_bus`, and metrics. In par-code's single-threaded REPL, these are benign (session_id is already set, metrics inflation is negligible). Not full fiber-safe isolation — reduced shared-state dependency, not eliminated.

## [2026-07-16] v0.4.0 shipped — Long-session continuity

**变更前**：v0.3.3 shipped (hybrid memory search). v0.4.0 was unimplemented. Long sessions relied on the full conversation being passed to each invoke, eventually exceeding the model's context window with no recovery mechanism.

**变更后**：v0.4.0 shipped. Version bumped to 0.4.0 in dune-project + par_code.opam + test assertion. Tag v0.4.0 pushed; Release workflow built Linux x64/arm64 + macOS arm64 binaries successfully (all 4 jobs green); GitHub Release published. README/CHANGES/STRATEGY synced.

**原因**：v0.4.0 delivers the signature capability "hours-long sessions never lose the thread" via four pillars: (1) checkpoint-writer subagent on a separate isolated Runtime, (2) budgeted context injection (chars/4 heuristic compaction), (3) context reconstruction on resume, (4) periodic mid-session memory extraction. The separate Runtime architecture was Oracle-reviewed and confirmed as architecturally correct (R1/R3). Live testing verified all features end-to-end with real LLM calls, finding and fixing 7 bugs (think-tag JSON parsing, infinite loop, exception guard gaps, missing extractor registration on ckpt_rt, false compaction notices).

**影响范围**：2 commits — feat(v0.4.0) (14 files, +1120 lines) + release bump (7 files). New modules: par_code_checkpoint.ml/mli (351/60 lines), par_code_context.ml/mli (99/23 lines). New tests: 20 checkpoint tests. Users: `curl install.sh | bash` now installs v0.4.0; existing users get offered the upgrade.

**回退方式**：Git tag and GitHub Release are permanent. Code state can be reverted via `git revert`. Memory schema is backward-compatible (checkpoints table is additive).

**已知限制**：(1) Token estimation uses chars/4 heuristic (±20% accuracy). (2) Checkpoint calls are synchronous (~2-5s every N turns). (3) Checkpoint content quality depends on model capability (weaker models may return trivial/empty checkpoints). (4) PAR SDK feedback filed (3 items: invoke_generate auto-save inconsistency, current_conversation shared mutable, save_conversation lacks ?conv parameter).

## [2026-07-16] v0.4.0: separate checkpoint Runtime for isolation

**变更前**：par-code used a single `Runtime` instance for all LLM calls (main agent + memory extractor). The extractor ran synchronously at session exit, so no concurrency issue existed.

**变更后**：v0.4.0 adds a checkpoint-writer subagent that runs `invoke_generate` during the session (not just at exit). PAR SDK's `invoke_generate` clobbers `rt.current_conversation` (line 917) and auto-saves (line 918), which would corrupt the user's saved session if run on the shared Runtime. A **separate `Runtime` instance** (`ckpt_rt`) with no-op persistence is created at setup time. Checkpoint calls only affect `ckpt_rt`'s state. The user's `rt` is never touched.

**原因**：PAR SDK's `Runtime` has unprotected shared mutable state (`current_conversation`, `session_id`). Concurrent `invoke_generate` on the same runtime races — the last writer wins, potentially saving the checkpoint's conversation as the user's session. The separate Runtime eliminates this race class structurally rather than relying on cooperative-scheduling reasoning. Oracle confirmed this is the architecturally-correct choice (R1/R3).

**影响范围**：`lib/par_code_setup.ml` (creates `ckpt_rt`), `lib/par_code_repl.ml` (accepts `~ckpt_rt`), `bin/main.ml` (threads `ckpt_rt`). No PAR SDK changes.

**回退方式**：Remove `ckpt_rt`, pass `None` as the `~ckpt_rt` parameter. Checkpointing is disabled but all other functionality continues. The separate Runtime is a pure addition — no existing behavior changes when `ckpt_rt = None`.

**已知限制**：Creates a second LLM provider connection (minor resource overhead). The long-term clean fix is a PAR SDK `?persist:bool` parameter on `invoke_generate` (tracked as PAR feedback #1). When PAR ships that, the separate Runtime can be collapsed back to one with the flag.

## [2026-07-16] v0.4.0: Context Ledger pattern for checkpoint storage

**变更前**：No checkpoint mechanism existed. Long sessions relied on the full conversation being passed to each `invoke`, eventually exceeding the model's context window.

**变更后**：Checkpoint entries are structured JSON records (task, decisions, files_changed, interfaces, open_threads) stored in a `checkpoints` SQLite table with FTS5 index. Each entry is ~300 tokens. On resume, the most recent entries are rendered into a compact session brief injected as `system_prompt_appendix`.

**原因**：Research into production coding-agent continuity patterns identified "Context Ledger" (structured entries at semantic boundaries + retrievable pointers) as the highest-leverage approach. Unlike prose summarization (lossy, compounds errors across cycles), structured entries are compact and lossless — each entry captures what matters without degrading through repeated summarization.

**影响范围**：`lib/par_code_checkpoint.ml` (new, 328 lines), `test/test_par_code_checkpoint.ml` (new, 15 tests), `lib/par_code_memory.ml` (+raw_db accessor).

**回退方式**：Delete the `checkpoints` table and checkpoint module. The `checkpoints_fts` virtual table and triggers are safe to drop. No data dependency exists on checkpoint entries — they are pure additions to the session state.

**已知限制**：Each checkpoint is a full snapshot (no delta/incremental). FTS5 search is keyword-based (no semantic search yet). Delta checkpoints and embedding-based retrieval are deferred to v0.5.0+.

## [2026-07-16] v0.4.0: Budgeted context injection (chars/4 heuristic)

**变更前**：The full conversation was passed to every `invoke` call. No token budget checking. Long sessions would eventually hit the model's context window limit, causing truncated or failed calls.

**变更后**：Before each `invoke`, `Par_code_context.token_estimate` computes a rough token count (total chars / 4). If over `context_budget_tokens` (default 100000), older messages are replaced with a single summary message (from the most recent checkpoint) while the last 8 messages are kept verbatim. A notice is printed to stderr.

**原因**：A real tokenizer (per-model token tables, BPE-style) would add an external dependency and per-model tables. The chars/4 heuristic is deliberately conservative (over-estimates → compacts early) and sufficient for a v0.4.0 MVP. The PAR SDK's internal `context_strategy = Summarize` handles within-turn trimming; this par-code-level budgeting controls what reaches PAR in the first place.

**影响范围**：`lib/par_code_context.ml` (new, 99 lines), `lib/par_code_repl.ml` (budget check before invoke).

**回退方式**：Set `context_budget_tokens` to a very large value (e.g., 999999) in config. Compaction never triggers.

**已知限制**：±20% accuracy (chars/4 heuristic). A real tokenizer can replace this in v0.5.0+ without API changes — the `token_estimate` function signature stays the same.

## [2026-07-16] v0.4.0: Periodic mid-session memory extraction

**变更前**：Memory extraction ran only at session exit (synchronous, blocking the user for 2-5 seconds). Facts discovered during a long session weren't available as memories until the session ended.

**变更后**：The checkpoint cycle (every N turns) also triggers memory extraction via the checkpoint Runtime (`ckpt_rt`). Facts appear in the memory index mid-session. Exit-time extraction remains as a safety net (synchronous, unchanged from v0.3.1).

**原因**：The `fork_invoke` deferred item from v0.3.3 (DECISIONS.md [2026-07-11]) is consumed: the separate checkpoint Runtime provides the isolation that `fork_invoke` was meant to enable. Mid-session extraction makes long sessions more productive — the agent can recall facts it discovered earlier in the same session.

**影响范围**：`lib/par_code_checkpoint.ml` (calls `run_extraction` after storing checkpoint), `lib/par_code_repl.ml` (checkpoint cycle triggers both checkpoint + extraction).

**回退方式**：Disable checkpointing via `PAR_NO_CHECKPOINT=1`. Exit-time extraction still runs (v0.3.1 behavior).

**已知限制**：Extraction runs synchronously on `ckpt_rt` (~2-5s every N turns). True background fiber execution is a future enhancement. The `ckpt_rt`'s `invoke_generate` auto-save is a no-op (by design), so extracted conversations don't pollute the DB.

## [2026-07-15] v0.3.3 shipped — PAR SDK 0.7.3 + hybrid memory search

**变更前**：v0.3.2 shipped (Linux arm64). v0.3.3 unreleased with 6 commits on main: PAR SDK 0.7.3 consumption (per-turn memory injection, skill-workaround removed), `Sqlite_memory` storage migration (memory IDs int → UUID, schema auto-migrated from v0.3.0–v0.3.2), embedding API configuration (independent embedding provider), hybrid search infrastructure (FTS5 + vec0 + RRF), UX fixes (Ctrl-C saves session, config fallback), and doc sync.

**变更后**：v0.3.3 shipped. Version bumped to 0.3.3 in `dune-project`, `par_code.opam`, and `test/test_par_code.ml`. Tag `v0.3.3` pushed; Release workflow built Linux x64 + Linux arm64 + macOS arm64 binaries successfully (all 4 jobs green); GitHub Release published. README/CHANGES/STRATEGY synced to shipped state.

**原因**：The 6 unreleased commits formed a closed architectural-cleanup loop (consume PAR SDK 0.7.3 + standardize memory storage on PAR SDK `Sqlite_memory`). Holding them unshipped would defer the hybrid-search infrastructure value and inflate v0.4.0 into a large release. Shipping now clears the deck for v0.4.0 (long-session continuity: checkpoint-writer + `fork_invoke` background extraction).

**影响范围**：Release commit (`dune-project`, `par_code.opam`, `test/test_par_code.ml`) + doc-sync commit (`README.md`, `CHANGES.md`, `docs/STRATEGY.md`, `docs/DECISIONS.md`). No code changes in either commit. Users: `curl install.sh | bash` now installs v0.3.3; existing users get offered the upgrade via the startup version check.

**回退方式**：Git tag and GitHub Release are permanent (users may have already installed v0.3.3). Code state can be reverted via `git revert <release-sha>`. **Memory schema migration is NOT reversible** — v0.3.3's `Sqlite_memory` migration drops old tables after reading; users upgrading from v0.3.0–v0.3.2 should have exported memories first (`par memory export > backup.md`). See [2026-07-11] migration decision for details.

**已知限制**：(1) CI workflow's `ubuntu-24.04-arm` job failed during release due to a transient GitHub ARM-runner network issue (`ports.ubuntu.com` unreachable — IPv6 "Network is unreachable", IPv4 timeout); re-run separately. The Release workflow (Docker-based, AlmaLinux 8) was unaffected and produced correct arm64 artifacts. (2) vec0 extension availability varies by platform; degrades gracefully to FTS5-only when absent.

## [2026-07-11] v0.3.3: migrate memory storage to PAR SDK Sqlite_memory

**变更前**：par-code used a custom `Par_code_memory` module with its own schema (`id INTEGER PK`, `kind TEXT`, `citations TEXT`, `project_id TEXT`) and FTS5 keyword search only.

**变更后**：Storage layer delegated to PAR SDK 0.7.3 `Sqlite_memory`. Memory CRUD uses `Sqlite_memory.add/search/delete`; par-code-specific features (kind-grouped `render_index`, `export_markdown`, `prune_stale`, `search_history` via `conversations_fts`) kept as raw SQL wrappers. Memory IDs changed from `int` to UUID strings (`ext_id`). Old v0.3.0–v0.3.2 schema auto-migrated on first `open_db` (detects `kind` column, reads data, drops old tables, re-inserts preserving timestamps and usage stats).

**原因**：PAR SDK 0.7.3 shipped `Sqlite_memory` with FTS5 + vec0 vector search + RRF hybrid search (need #4). Migration enables future semantic search capabilities. par-code's custom schema is replaced by PAR SDK's standard schema (`ext_id`, `scope`, `metadata`, `categories`), reducing maintenance burden.

**影响范围**：`lib/par_code_memory.ml` (full rewrite), `lib/par_code_memory.mli` (id: int→string), `lib/par_code_memory_tools.ml` (id serialization), `lib/par_code_extractor.ml` (dedup type), `bin/main.ml` (CLI format strings), `bin/cli_args.ml` (id arg: int→string), `lib/dune` (+par.memory dependency), `test/test_par_code_memory.ml` (adapted for new types).

**回退方式**：Revert to old `Par_code_memory` module. The migration drops old tables after reading, so old data is lost without backup. Users upgrading to v0.3.3 should export memories first (`par memory export > backup.md`) if they want a safety net.

**已知限制**：vec0 扩展在极少数环境下可能不可用（自动降级为 FTS5 关键词搜索）。Embedding API 可通过 `par config` 单独配置（`embedding_base_url`、`embedding_model`、`embedding_dimension`），支持聊天和 embedding 使用不同 provider。

## [2026-07-11] Deferred: fork_invoke for background extraction (target v0.4.0)

**变更前**：Memory extraction runs synchronously at session exit, blocking the user for 2-5 seconds while the extractor agent runs one LLM call. No extraction happens during the session.

**变更后**（计划）：Use PAR SDK 0.7.3 `fork_invoke` to run extraction in a background fiber. User exits immediately; extraction completes asynchronously. Additionally, periodic mid-session extraction (every N turns) becomes possible.

**原因**：PAR SDK 0.7.3 shipped `fork_invoke` + `invoke_async` + fiber-local `invoke_context` (need #3). par-code's current synchronous-at-exit approach was a workaround for PAR SDK's lack of safe concurrent invoke.

**归属**：v0.4.0（长会话连续性）。fork_invoke 是 v0.4.0 checkpoint-writer subagent 的实现基础——后台提取只是顺手做的事，主线是"长时间会话不掉链子"。不单独版本化。

**已知限制**：PAR SDK `rt.current_conversation` 仍是共享可变状态，两个并发 invoke 会 race。使用时必须显式传 `?conversation`，且只在用户侧 invoke 上调 `save_conversation`，后台 invoke 不碰 `current_conversation`。

**回退方式**：维持现状（同步退出时提取），不影响功能。

## [2026-07-11] Deferred: migrate to PAR SDK Sqlite_memory for vector/hybrid search (独立基建版本)

> **Consumed [2026-07-11]**: Migration completed in v0.3.3. See [2026-07-11] v0.3.3 decision above. Embedding wiring deferred.

**变更前**：par-code 使用自建的 `Par_code_memory` 模块，仅支持 FTS5 关键词搜索。记忆检索依赖词面匹配——用户问"认证"搜不到写着"auth"的记忆。

**变更后**（计划）：迁移存储层到 PAR SDK 0.7.3 的 `Sqlite_memory`，获得 vec0 向量搜索 + RRF 混合搜索能力。记忆检索从关键词匹配升级为语义搜索。

**原因**：PAR SDK 0.7.3 shipped `Par.Memory` module (`Sqlite_memory`) with FTS5 + vec0 + RRF (need #4)。par-code 的 `Par_code_memory` 已验证模式可行，上游化是 STRATEGY.md §2 双角色职责。

**归属**：独立基建版本（v0.3.3 或 v0.4.0 与 v0.5.0 之间）。不绑定特定功能版本——它是存储层升级，用户面感知是"搜记忆更准了"。

**迁移要点**：
- `kind` (Preference/Convention/...) → `categories: ["preference"]`
- `project_id` → `scope: project_id`
- `citations` → `metadata: [("citations", `List [...])]`
- 保留 par-code 专有功能作为 wrapper：`render_index`（kind-grouped）、`export_markdown`、`prune_stale`、`search_history`（conversations_fts，PAR SDK 的 builtin 版本更弱）
- 需写 `Memory_service.memory_service` → `Types.memory_service` 类型适配器

**回退方式**：维持现状（FTS5 关键词搜索），不影响功能。

## [2026-07-11] Consume PAR SDK 0.7.3: remove skill workaround + adopt per-turn memory injection

**变更前**：PAR SDK 0.6.9 had two gaps: (1) Auto-trigger skills silently replaced the agent system prompt via `system_prompt_override`; par-code worked around this by downgrading Auto→Manual before registration. (2) `Runtime.make_agent` took `system_prompt` once at registration; par-code baked the memory index into the system prompt at session start (static for the entire session).

**变更后**：(1) Workaround removed — PAR SDK 0.7.3 strips `system_prompt_override = None` for Auto-trigger skills in `compute_active_skill_effects` (commit 344bef7). Builtin skills now register as-is. (2) Memory index is injected per-turn via `?system_prompt_appendix` parameter on `Runtime.invoke` — fresh on every turn, reflecting mid-session memory additions immediately.

**原因**：PAR SDK 0.7.3 shipped all four needs par-code raised (#1 Auto-skill fix, #2 per-turn system prompt, #3 fork_invoke, #4 Par.Memory). This change consumes #1 and #2 — the highest-value, lowest-risk improvements. #3 (background extraction) and #4 (Sqlite_memory migration) deferred to future versions.

**影响范围**：`dune-project` (par >= 0.7.3), `lib/par_code_setup.ml` (remove workaround + simplify system_prompt + pass mem_db to callback), `lib/par_code_repl.ml` (build_memory_appendix + ?system_prompt_appendix on invoke), `bin/main.ml` (pass mem_db through callback), `lib/par_code_setup.ml` make_persistence_service (forward ?scope parameter added in 0.7.3).

**回退方式**：Revert to PAR SDK 0.6.9 constraint, restore Auto→Manual workaround, restore static memory baking. But this loses per-turn memory freshness and requires maintaining the workaround.

**已知限制**：Memory index rendering runs once per turn (fast indexed query, <1ms). `fork_invoke` (#3) and `Sqlite_memory` migration (#4) not yet consumed — tracked for v0.4.0+.

## [2026-07-09] Auto-trigger skills downgraded to Manual (system_prompt_override fix)

> **Superseded [2026-07-11]**: PAR SDK 0.7.3 strips system_prompt_override for Auto skills. Workaround removed. See [2026-07-11] decision above.

**变更前**：par-code registered all PAR SDK builtin skills as-is. The `summarizer` and `rag-assistant` skills have `trigger=Auto` + `system_prompt_override=Some(Stable_prompt ...)`, causing them to activate on every turn and replace the agent's system prompt entirely via `apply_skill_effect_to_config` (PAR SDK `runtime.ml:406`).

**变更后**：Skills with `trigger=Auto` are downgraded to `trigger=Manual` before registration. The skills remain available for explicit activation but no longer auto-activate and clobber the system prompt.

**原因**：A user test session with a third-party LLM provider revealed the model responding as "expert summarizer" instead of the coding agent identity. Root cause: the summarizer skill's `Stable_prompt` override completely replaced par-code's `"You are par, an interactive coding assistant..."` system prompt on every turn. The model literally received the skill's override text as its system prompt.

**影响范围**：`lib/par_code_setup.ml` (skill registration — `List.map` downgrade before `register_skill`).

**回退方式**：Remove the `List.map` filter; register `Builtin_skills.builtin_skills` directly.

**已知限制**：`summarizer` and `rag-assistant` now require explicit user activation (Manual trigger). PAR SDK should fix the root cause: `trigger=Auto` skills should not carry `system_prompt_override`. Tracked as PAR SDK feedback item.

## [2026-07-09] SIGINT handler saves conversation before exit

**变更前**：Ctrl-C (SIGINT) killed the process immediately with no cleanup. Conversations from interrupted sessions were never persisted, making them invisible to `search_history`.

**变更后**：A `Sys.set_signal Sys.sigint` handler in the REPL calls `save_conversation` + `maybe_extract` before `exit 130`.

**原因**：User test session showed `search_history` returning 0 results after the previous session was terminated with Ctrl-C. The REPL had handlers for Ctrl-D (EOF) and `/quit` but none for SIGINT — the process died before `save_conversation` could run.

**影响范围**：`lib/par_code_repl.ml` (signal handler in `run`).

**回退方式**：Remove the `Sys.set_signal` call.

**已知限制**：If SIGINT arrives mid-stream during an LLM response, the conversation is saved in a potentially incomplete state. Acceptable — partial history is better than no history.

## [2026-07-09] system_prompt falls back to default when missing from config

**变更前**：`of_json`'s `get_s` returned `""` for missing string fields with no fallback. If `system_prompt` was absent from `config.json`, it silently became empty — unlike `temperature`/`max_iterations` which had explicit defaults.

**变更后**：`system_prompt` falls back to `default.system_prompt` when the field is empty or absent.

**原因**：Inconsistency with other config fields that had defaults. An empty `system_prompt` would cause `Runtime.make_agent` validation failure (`runtime.ml:115`) with a confusing error message.

**影响范围**：`lib/par_code_config.ml` (`of_json` function).

**回退方式**：Revert to `get_s "system_prompt"` without fallback.

**已知限制**：Only `system_prompt` has the fallback. Other string fields (`provider`, `api_key`, `model`, `persistence`) still return `""` for missing fields — correct behavior, as these must be explicitly set.

## [2026-07-06] v0.3.2: Linux arm64 pre-built binary via native ARM runner

**变更前**：Pre-built binaries only for Linux x86_64 and macOS arm64. ARM Linux users (Raspberry Pi, AWS Graviton) had to compile from source (~20-30 min on Pi).

**变更后**：Added `build-linux-arm64` CI job on GitHub's `ubuntu-24.04-arm` native ARM runner. Same AlmaLinux 8 Docker build base, same FTS5 sqlite3 amalgamation. install.sh and `par upgrade` recognize `aarch64`/`arm64`.

**原因**：User reported Raspberry Pi compilation pain. GitHub opened free ARM runners for public repos (2025). Same Dockerfile works for both architectures (architecture-aware opam download + tarball naming via `uname -m`). No cross-compilation complexity.

**影响范围**：release.yml (new job), Dockerfile (architecture-aware), install.sh (arm64 detection), par_code_upgrade.ml (arm64 platform), README platform table.

**回退方式**：Remove `build-linux-arm64` job from release.yml. ARM users fall back to source compilation.

**已知限制**：Alpine Linux (musl) still unsupported — static musl binary is a separate stretch goal.

## [2026-07-06] Auto-extraction at session exit (not background)

**变更前**：No auto-extraction. Memories only written via explicit `remember_memory` tool or `par memory add` CLI.

**变更后**：After REPL session exit, an extractor agent reads the transcript and writes salient memories.

**原因**：PAR SDK cannot safely run parallel/background agents (shared mutable state `current_conversation` corrupts on reentrant `invoke`). Synchronous extraction at exit avoids all concurrency issues. Cost: one LLM call (~2-5s) at exit, acceptable.

**影响范围**：lib/par_code_extractor.ml (NEW), lib/par_code_repl.ml (exit trigger), lib/par_code_setup.ml (extractor agent registration).

**回退方式**：Set PAR_NO_AUTO_EXTRACT=1 or auto_extract:false. Background extraction deferred to v0.3.2+ pending PAR SDK invoke_async support.

**已知限制**：Extraction runs once per session (at exit), not per-turn. No background extraction during active session.

## [2026-07-06] History search via FTS5 on raw messages_json

**变更前**：No way to search past session transcripts. Users had to manually resume individual sessions.

**变更后**：FTS5 virtual table `conversations_fts` indexes the `messages_json` column of the existing `conversations` table. `search_history` agent tool + `par memory search-history` CLI provide FTS5 BM25 search with snippet highlighting.

**原因**：FTS5 is already available (bundled sqlite3 with v0.3.0). Indexing raw JSON is pragmatic — JSON syntax noise dilutes BM25 ranking slightly, but `snippet()` extracts relevant fragments. A flattened text column would improve quality but needs a PAR SDK schema change (conversations table is created by Sqlite_persistence).

**影响范围**：lib/par_code_memory.ml (conversations_fts schema + search_history), lib/par_code_memory_tools.ml (search_history tool), bin/main.ml (CLI command).

**回退方式**：N/A (additive feature).

**已知限制**：History search is global, not project-scoped (conversations table lacks project_id column). FTS5 over JSON has minor quality degradation vs flattened text.

## [2026-07-06] v0.2.2 deferred; v0.3.0 prioritized

**变更前**：Roadmap had v0.2.2 (Windows native + code signing) as the next release after v0.2.1.

**变更后**：v0.2.2 deferred. v0.3.0 (project memory) is now the active development target.

**原因**：Research revealed the PAR SDK dependency stack cannot build on Windows today — `Eio.Process` (needed by PAR's MCP stdio transport and bash tool) is unimplemented on Windows (`failwith "process operations not supported on Windows yet"`). Shipping a Windows binary that crashes on first process spawn would be a scope compromise disguised as architecture (R1 violation). Code signing alone (without Windows) was too thin to justify a release.

**影响范围**：README roadmap table, STRATEGY.md §8 Roadmap Posture, release pipeline (no Windows CI job added).

**回退方式**：When eio upstream ships `Eio.Process` for Windows, re-scope v0.2.2 with Windows native + signing.

**已知限制**：Windows users must use WSL in the meantime.

## [2026-07-06] v0.3.0 memory architecture: SQLite+FTS5 over filesystem

**变更前**：No memory layer existed. Public reference projects in the same category use filesystem-based memory (markdown files + LLM-as-retriever).

**变更后**：SQLite-backed memory with FTS5 virtual table + BM25 ranking, per-project scoping. DB is source of truth; `MEMORY.md` is auto-generated export only.

**原因**：par-code is SQLite-native (par.db already exists, sqlite3-ocaml is a hard dep, pre-built binary bundles libsqlite3). FTS5 gives transactional writes + search for free. Filesystem-based memory would require parsing markdown back to structured data and loses transactional guarantees. Diverges from public reference projects' filesystem choice, which was driven by their runtime constraints, not a principled DB aversion.

**影响范围**：New module `lib/par_code_memory.ml`, new tools (`recall_memory`, `remember_memory`), new CLI subcommand group (`par memory`).

**回退方式**：N/A (new feature, no prior state to revert to).

**已知限制**：FTS5 unicode61 tokenizer is suboptimal for CJK (Chinese/Japanese/Korean) text — treats codepoints as individual tokens. Acceptable for v0.3.0 (most memories are English or mixed); revisit in v0.3.1+ if CJK recall quality is poor.

## [2026-07-06] v0.3.0 memory storage: shared par.db via PAR SDK accessor

**变更前**：PAR SDK's `Sqlite_persistence.t` was opaque — no way for downstream apps to add tables.

**变更后**：PAR SDK 0.6.9 adds `val raw_sqlite3_db : t -> Sqlite3.db` (1-line accessor). par-code opens a second connection to the same `~/.par/par.db` with WAL mode for memory tables.

**原因**：Per STRATEGY.md §2 dual-role mandate, when par-code finds a PAR limitation, the first response is to fix PAR. The accessor is read-only and trivially correct. Opening a separate `memory.db` was the fallback (Path C) if PAR didn't ship the accessor.

**影响范围**：PAR SDK 0.6.9 (new `raw_sqlite3_db` in `sqlite_persistence.mli`); par-code `lib/par_code_memory.ml` (opens same DB file, WAL mode).

**回退方式**：If the accessor causes issues, switch to separate `~/.par/memory.db` (Path C). Migration: copy memory tables to new DB, point `open_db` at the new path.

**已知限制**：Two connections to the same SQLite file requires WAL mode (enabled by `open_db`). If PAR SDK later switches away from SQLite, memory tables need migration.

## [2026-07-06] MEMORY.md as auto-generated export, not source of truth

**变更前**：Public reference projects treat their memory file (various naming conventions) as the source of truth — agent reads and writes it directly.

**变更后**：par-code's DB is the source of truth. `par memory export` generates a read-only `MEMORY.md` for human consumption / git commit. par-code never reads `MEMORY.md` back.

**原因**：DB-first gives transactional writes, FTS5 search, usage tracking, and per-project scoping for free. Filesystem-first would require parsing markdown back to structured data, which is fragile and loses these guarantees.

**影响范围**：`par memory export` command, README "Project Memory" section (documents the export-only contract).

**回退方式**：N/A (design decision, not a regression).

**已知限制**：If a user edits the exported `MEMORY.md` by hand, those edits are lost on the next export. Documented in the export command output.

## [2026-07-02] Founding: par-code as a PAR-SDK coding agent

**变更前**：—（新项目）

**变更后**：初始化 `par-code` —— 基于 PAR (Programmable Agent Runtime) SDK 的
交互式编码 Agent，同时作为 PAR 项目的实战验证案例。

**原因**：
- 充分利用 PAR SDK 的全部能力（ReAct、工具分发、类型安全 bash、MCP、skills、
  workflow、流式），从 coding 视角验证 PAR 成熟度。
- 继承 PAR 的 CLI 约定（cmdliner、bin/ 布局），保持 flag 兼容。

**关键决策**（经与用户确认）：
1. **集成路径**：OCaml 原生 SDK（`opam pin add par`），而非 Python binding 或包装 CLI
   二进制 —— 真正继承 PAR 的 OCaml CLI 代码，验证面最广。
2. **Agent 形态**：交互式编码助手（类主流编码 agent 终端 REPL）。
3. **MVP 范围**：v0.1.0 仅项目骨架 + README，不含 agent 逻辑。
4. **许可**：Apache-2.0（含专利授权，区别于 PAR 的 MIT）。
5. **仓库名**：`jcz2020/par-code`（公开）。

**影响范围**：整个仓库（dune 工程、bin/、lib/、test/、文档、CI）。

**回退方式**：删除仓库 / `git reset --hard`（初始 commit 前）。

**已知限制**：
- PAR 尚未发布到公开 opam 仓库，需 `opam pin add par https://github.com/jcz2020/par.git`。
- GitHub Actions（`.github/workflows/ci.yml`）已推送（gh token 已补 `workflow` scope）。

## [2026-07-02] Architecture: scheme-C bootstrap layer

**变更前**：par-code 依赖 PAR 的 `par_cli` 可执行包提供 bootstrap 能力
（配置解析、CLI 参数、启动流程）。

**变更后**：par-code 在 `lib/` 中实现自己的内部 bootstrap 层（Par_code_setup,
Par_code_config, Par_code_repl），不依赖 `par_cli`。

**原因**：`par_cli` 是可执行包（executable package），OCaml 的 dune 构建系统
不允许库链接可执行包。要使用 `par_cli` 的 bootstrap 能力，必须 fork 或重写，
而非直接依赖。因此选择自建轻量 bootstrap 层，通过 PAR SDK 的库接口（而非 CLI
接口）驱动 agent 循环。

**影响范围**：
- `lib/`：新增 Par_code_setup、Par_code_config、Par_code_repl 三个模块。
- `bin/`：仅负责命令行参数解析和调用 lib/ 层。
- 构建：`par_code` 库不再尝试链接 `par_cli`。
- 用户体验：配置路径 `~/.par/config.json`。

**回退方式**：若 PAR 未来暴露 bootstrap 库（library），可将三个模块迁移至
该库的 wrapper，现有 API 不受影响。

**已知限制**：
- 与 PAR 的 CLI flag 定义存在重复维护成本（PAR 升级 CLI 时需同步检查）。
- 配置路径与 PAR 分离，用户需分别管理两套配置。

## Roadmap（2026-07-02 经源码核查后确认）

> 先对 PAR 与对齐目标做了双侧源码逐条核查（PAR 9 大能力全部真实；目标 9 个招牌
> 特性全部实打实实现、非 stub；PAR 在记忆/上下文整块为零覆盖）。据此重定路线图。

每版交付**一个**用户可感知的核心功能（垂直薄片，做完即可演示）；版本号最小递增，
核心能力对齐前不升 1.0。

- **v0.1.0** ✅ 项目骨架（链接 PAR SDK，`par --version` 可用）。
- **v0.2.0** 能用：交互编码 agent（REPL + provider 配置 + read/write/edit/grep/find/bash + 流式 + 会话持久）。
- **v0.3.0** 记得住：项目记忆（MEMORY.md + FTS5 全文检索 + memory/history 工具）。
- **v0.4.0** 长程不断线：checkpoint-writer 子 agent + 预算式上下文注入 + 上下文重建（最硬一役，PAR 零覆盖块）。
- **v0.5.0** 先想后做：plan 模式（只读）+ build/plan 切换 + plan_enter/plan_exit。
- **v0.6.0** 会分身：general/explore 子 agent + actor 工具 + 任务树。
- **v0.7.0** 干到底：/goal + 独立 judge 模型 + doom_loop 检测。
- **v0.8.0** 择优：max-mode（N 路并行候选 + judge 选取）。
- **v0.9.0** 会自学：/dream + /distill + 自定义 slash 命令系统。
- **v0.10.0** 全流程编排：compose 模式 + 内置 plan/execute/review/tdd/debug/verify/merge skill。
- **v0.11.0** 连万物：MCP OAuth + 热重载 + 多源 skill（远程 URL/.claude/.agents 等）。
- **v0.12.0** 懂代码：LSP 集成（诊断/跳定义/引用/调用层级）+ lsp 工具。
- **v0.13.0** 安全可控：权限规则集（allow/ask/deny + 持久批准）+ 文件快照/undo。
- **v0.14.0** 好用好看：富 TUI（流式渲染 + 内联权限提示 + i18n）。
- **v1.0.0** 核心能力对齐里程碑（v0.2–v0.14 齐备 + 稳定化）。
- **1.x** 扩展轨（按需）：语音输入/控制、插件系统、codesearch、notebook_edit、apply_patch、LSP rename。

**排序原则**：先能用再出彩（0.2 地基）；招牌优先且难度爬坡（0.3–0.4 直接上记忆/长程
零覆盖块；0.5–0.8 自主性爬坡；0.9–0.10 自进化+编排）；安全/UX 收口（0.13–0.14 兜底 1.0）。

## [2026-07-02] 路线插入 v0.2.1：一键安装 + 自更新

> ⚠️ **范围已修订** — 本条的签名策略、Windows 处理、target 数量已被下一条
> `[2026-07-02] v0.2.1 范围修订` 更新（v0.2.1 改为 Linux+macOS only，Windows
> 整体推 v0.2.2，bundle C 库，CentOS 7 build base）。以下原文保留作历史审计；
> **实施时以下一条为准**。

**变更前**：v0.2.0 之后直接进 v0.3.0（项目记忆）。用户安装 par-code 必须先装
OCaml + opam，再 `opam pin add par`（源码编译 PAR SDK），再装 par-code。这是当前
最大的上手门槛。

**变更后**：在 v0.2.0 ✅ 与 v0.3.0 之间插入 **v0.2.1**——一键安装与自更新版本。
三大支柱：

1. **预编译二进制分发**（GitHub Releases，覆盖 linux-x64 / linux-x64-musl /
   darwin-arm64 / darwin-x64 / windows-x64 五个 target）。用户**无需**安装
   OCaml/opam/PAR 源码。opam 源码 pin 路径降级为"开发者路径"，仍保留。
2. **一键安装脚本**：`scripts/install.sh`（POSIX sh，Linux+macOS）和
   `scripts/install.ps1`（PowerShell 5.1+，Windows）。检测平台 → 下载对应包 →
   SHA256 校验 → 解压到 `~/.par/bin/` → 提示 PATH。
3. **内置 `par upgrade` 子命令**：自更新，不依赖系统包管理器。`--check` /
   `--to <ver>` / `--uninstall`。启动时后台版本检查（24h 缓存 + ETag，
   `PAR_NO_UPDATE_CHECK=1` 可关）。

**原因**：
- 当前安装链路（装 OCaml → 装 opam → pin PAR 源码 → 装 par-code）是用户上手最大
  阻力。业界公开参考实现（同类编码 agent CLI）**无一**强制用户装编译器工具链；
  全部走预编译二进制 + 安装脚本。par-code 必须对齐这一基线，否则 v0.3.0+ 的能力
  再强也没有用户量基础。
- "以后哪怕迭代再多次也能用"——CI 在 tag 推送时自动产出三平台二进制 + 校验文件 +
  版本清单，零人工介入；`par upgrade` 让用户不依赖任何包管理器即可升级。
- 插入 v0.2.1（而非把它塞进 v0.3.0）的原因：v0.3.0（项目记忆）已经是一个完整
  能力，再叠加分发系统会让 v0.3.0 范围过大；分发是独立垂直薄片，值得独占一个版本。

**签名策略（R1/R2 标注）**：

| 平台 | v0.2.1 决策 | 性质 | R1/R2 标注 |
|---|---|---|---|
| macOS | **不签名** | 架构正确 | **R1 = 架构正确**：CLI 经 `curl\|bash` 装到 `~/.par/bin/`，不经过 Gatekeeper（Gatekeeper 只拦 `.app` bundle 和带 quarantine 属性的浏览器下载）。业界公开参考项目的 macOS CLI 同样不签名，理由相同。**不是妥协，是判断**。可能永远不签（除非未来出 Desktop GUI）。 |
| Windows | **v0.2.1 不签，v0.2.2 签** | 范围妥协 | **R1 = 范围妥协**：未签名 Windows 二进制会触发 Defender 误报和 SmartScreen 警告（参考项目 issue 已实证），是真实 UX 问题。v0.2.1 不签**仅因为**云代码签名服务账户审核需 1-3 个工作日，会阻塞 v0.2.1 发布节奏。**R2 退役条件**：v0.2.2 发布签名版 Windows 二进制时，README 的"SmartScreen 绕过指南"同步删除，未签名状态正式退役。 |
| Linux | N/A | — | 无签名概念。 |

**R3（一次做对 vs 分两步）评估**：理想态是 v0.2.1 直接签 Windows。分两步合法，因
满足 R3 分步条件中的 (b) 依赖未完成的上游（签名账户审核）+ (c) 需未知技术验证
（云签名服务集成）+ (d) 用户明确指示。第 1 步（v0.2.1）已为第 2 步铺路：README
明确警告 + 本决策记录 + 退役条件齐备。

**R4 自问**：抛开开发周期，只看用户长远体验，v0.2.1 不签 Windows 还成立吗？答：
不签是**短期阵痛**（用户读一段绕过指南），换来的是 v0.2.1 能立即发布 + Windows
原生构建 spike 也能在 v0.2.1 周期内验证。若强行等签名账户下来再发，会让 Linux/
macOS 用户也陪等。分两步是主动提议，不是被动妥协。

**影响范围**：
- 路线图：README 路线表插入 v0.2.1 行；v0.3.0 及之后所有版本号顺延（实质上不变，
  仅 v0.2.x 段多一个版本）。
- 新增目录：`scripts/`（install.sh / install.ps1）。
- 新增 CI：`.github/workflows/release.yml`；`.github/workflows/ci.yml` 矩阵加
  `windows-2022`。
- 新增 lib 模块：`lib/par_code_upgrade.ml` + `.mli`。
- 改动：`bin/cli_args.ml` + `bin/main.ml`（加 `par upgrade` 子命令）。
- 文档：README 安装章节重写；CHANGES.md 在发布时加 v0.2.1-dev 段。
- 不影响：v0.2.0 现有功能（REPL/config/ask/persistence）冻结不动；`par_code.opam`
  作为开发者路径保留。

**回退方式**：
- 整个 v0.2.1 范围可逆：删除 `scripts/`、`release.yml`、`par_code_upgrade.ml`，
  还原 README/DECISIONS/CHANGES，路线表回到 v0.2.0 → v0.3.0 直连。
- Windows 原生构建若 spike 失败：Windows 在 v0.2.1 降级为 WSL 安装路径（install.ps1
  检测/安装 WSL 后跑 Linux 二进制），原生 Windows 推到 v0.2.2。spike 结果记录在
  本文件追加段落。

**已知限制**：
- **Windows 原生构建未验证**：OCaml + `eio` + `sqlite3` + `mirage-crypto-rng` 在
  `windows-2022` runner 上能否干净编译是 v0.2.1 启动时的第一个 spike 任务。
- **二进制大小未知**：静态/动态链接 PAR + sqlite3 + crypto 后的体积待首次 release
  实测。若 >50MB，v0.2.2 立项瘦身任务。
- **未签名 Windows 体验差**：v0.2.1 用户首次运行会看到 SmartScreen 警告，README
  需明确指引绕过（"More info" → "Run anyway"）。
- **arm64 Linux / arm64 Windows / baseline 变体不在 v0.2.1**：v0.2.1 只覆盖 4 个
  高流量 target（含 musl），arm 系列推到 v0.2.3+。
- **GitHub API 速率限制**：匿名 60 次/小时。`par upgrade --check` 必须用 ETag 条件
  请求（304 不计数）+ 24h 本地缓存。
- **首页安装 URL 待定**：install 脚本的 canonical URL（是 github.io / 自定义域 /
  GitHub Releases raw）在 v0.2.1 实施期决定。

**详细实施计划**：`.sisyphus/plans/v0.2.1.md`。

## [2026-07-02] v0.2.1 范围修订：Linux + macOS only，Windows 整体推 v0.2.2

**变更前**：v0.2.1 立项范围是"Linux + macOS + Windows 三平台一键安装 + 自更新"。Windows v0.2.1
不签名、签名推 v0.2.2；macOS 不签名（架构正确）；分发产物 5 个 target（linux-x64 / linux-x64-musl /
darwin-arm64 / darwin-x64 / windows-x64）。原 plan 在 `.sisyphus/plans/v0.2.1.md`（commit
`acbc469`）。

**变更后**：基于两份独立评审（plan 严苛性评审 + 架构评审）发现 4 个 BLOCKER 级工程根因，**v0.2.1
范围收缩**：

1. **平台收缩**：v0.2.1 只发 **Linux (x86_64, glibc ≥ 2.17) + macOS (arm64)** 两个 target。
   Windows（含签名）整体推到 **v0.2.2**。darwin-x64（Intel Mac）由"arm64 binary 走 Rosetta"覆盖；
   native x64 推到 v0.2.2 决策（universal lipo vs 永久 Rosetta-only）。linux-x64-musl 推到 v0.2.3
   且要求 musl-**static**（动态 musl 只在 Alpine 能跑，几乎零价值，已从范围移除）。

2. **C 库打包**（新增 IN）：v0.2.1 **bundle** `libsqlite3.so.0` + `libgmp.so.10`（Linux）/对应
   `.dylib`（macOS）到 tarball/zip，与 `par` 同目录，RPATH 设 `$ORIGIN`（Linux）/
   `@loader_path`（macOS）。**这一步同时是 v0.3.0 FTS5 的硬前置**（FTS5 是 sqlite3 编译期扩展；
   若 v0.2.1 走 system sqlite，v0.3.0 必须强制用户换 FTS5-enabled libsqlite3——跨发行版不可行）。
   典型"一次做对"原则（R3）应用：现在 bundle = v0.3.0 只重编 bundled sqlite，不是分发革命。

3. **Linux 构建 base 改为 CentOS 7**（glibc 2.17，manylinux 标准）：用 `container: centos:7`
   在 GitHub Actions 里跑。Ubuntu 22.04（glibc 2.35）构建的产物在 Ubuntu 20.04 / Debian 11 /
   RHEL 8 上跑不起来——评审指出原 plan 的 verification #1 只测 ubuntu:22.04 = 自测自。

4. **`par upgrade` 加 post-swap smoke test + rollback**：原 plan 直接 atomic replace，新版本
   启动 crash 无回滚。修订后：replace 后 fork 子进程跑 `par --version`（3s 超时），exit≠0 则
   reverse-swap 回 `.old` 并报错。代价 ~20 行代码，救命的鲁棒性。

5. **新增 `lib/par_code_version.ml` 生成模块**：解决"`par upgrade --check` 怎么知道当前版本"
   的实现空白。dune 规则从 `dune-project` 的 `(version)` 字段生成 `let version = "..."`。

6. **完整性模型显式化**：v0.2.1 完整性 = HTTPS + checksum（**仅防传输损坏，不防 MITM**）。
   真正的对抗完整性（签名）随 v0.2.2 Windows 一起。README + 本文件明确措辞，避免用户误以为
   checksum 是安全保证。

7. **CI cache 策略明确**：三层 cache（`setup-ocaml` 内置 + dune `_build` + PAR source pin）
   把首次 release 从 ~30min 压到 ≤15min。

8. **启动版本检查是"purely additive"**：与 v0.2.0 "frozen" Non-Goal 修订——加一条 stderr 行、
   不阻塞、`PAR_NO_UPDATE_CHECK=1` 可关。v0.2.0 REPL/config/ask 行为不变。

**原因**（评审关键发现摘要）：
- **Windows 承诺与 fallback 矛盾**：原 plan 的 "Windows spike 失败 → WSL fallback" 是伪清晰——
  WSL 不是 Windows-native（装机率 <5%），等于 silently 砍 Windows 但 README 还写"Works on
  Windows"。诚实做法是显式声明 "v0.2.1 = Linux+macOS only"，Windows 整体推 v0.2.2。
- **Linux glibc 兼容性是 silent breakage**：ubuntu-22.04 build 在企业主流发行版（Ubuntu 20.04
  LTS、Debian 11、RHEL 8）上启动失败。必须用 CentOS 7（glibc 2.17）做 build base 才能覆盖
  "几乎所有 Linux"。
- **C 库不 bundle = 二进制跑不起来**：`libsqlite3.so.0` + `libgmp.so.10` 在 minimal 容器 / 企业
  Server 上不存在。bundle 是 standard practice（Haskell Stack / Rust sqlite3 crate / esy-packed
  都这么做）。
- **darwin-x64 构建机制未定**：GitHub 已退役 Intel runner（`macos-13` 退出倒计时），`macos-15`
  是 M1。产 x64 native 需双 build + lipo，复杂度不值得（Intel Mac 已 EOL，Rosetta 兼容 arm64）。
- **musl-dynamic 几乎零价值**：原 plan 的 musl tarball 描述为"动态链接 musl"——只在 Alpine 能
  跑，而 Alpine 用户 `apk add` 装依赖本就能用 glibc 版。真 musl 价值在 static linking，推到 v0.2.3。

**R3（一次做对 vs 分两步）评估**：
- Windows：理想态是 v0.2.1 直接三平台。分两步合法（R3 b/c/d 全满足：Windows 原生构建未验证、
  签名基础设施账户审核延迟、用户明确指示）。第 1 步（v0.2.1 Linux+macOS）已为第 2 步（v0.2.2
  Windows）铺路：release.yml 预留 Windows job slot、CI Docker 化方便后续加 Windows 容器、bundle
  策略对 Windows DLL 同样适用。
- darwin-x64：分两步合法（Rosetta 是合理桥接，非"以后再说"）。
- sqlite3 bundle：**不分两步**——R3 直接一次做对。v0.3.0 FTS5 是真实 landmine。
- musl-static：分两步合法（v0.2.3 独立任务，v0.2.1 不阻塞）。

**R4 自问**：抛开周期，只看用户长远体验，v0.2.1 砍 Windows 还成立吗？答：成立。Windows 半
承诺（unsigned + Defender 误报 + SmartScreen 拦截）比"v0.2.1 不发 Windows，README 明确说 v0.2.2
带签名一起"用户体验更差。砍掉换诚实，且把签名基础设施 + Windows 原生构建验证（spike）放
到 v0.2.2 周期里专心做。

**影响范围**：
- README 路线表：v0.2.1 描述改为"Linux + macOS"；新增 v0.2.2 行（Windows native + 签名 +
  darwin-x64）。
- `.sisyphus/plans/v0.2.1.md`：整体重写（279 行 → ~350 行）。新增：bundle C 库、CentOS 7
  Docker build、post-swap smoke test、Version.ml 生成、4-wave dependency graph（移除原 spike
  节点）、可执行 verification 21 条（含 disclosure grep 命令 + e2e upgrade 脚本 spec）、
  CI cache 策略。
- 不影响：v0.2.0 现有功能冻结不变（除 purely additive 启动 hook）。
- v0.2.2 范围扩大：原仅"Windows 签名"，现 + "Windows 原生二进制 + install.ps1 + darwin-x64"。
  v0.2.2 立项时第一动作仍是"Windows 原生构建 spike"。

**回退方式**：
- 本决策本身可逆：还原 README v0.2.1 行 + 删除本 DECISIONS 段，回到 commit `acbc469` 状态。
- v0.2.1 实施过程中若 CentOS 7 上 OCaml 5.2 编译失败（gcc 4.8 太老）：fallback 到 Debian
  `bullseye`（glibc 2.31，gcc 10）。在 Wave 1 决策，记录在本文件追加段。

**已知限制**：
- **Intel Mac 用户**：v0.2.1 不发 native x64 二进制，靠 Rosetta 跑 arm64。性能损失 ~20-40%，
  对 CLI 可接受。native x64 在 v0.2.2 决策。
- **Alpine Linux 用户**：v0.2.1 不支持（glibc-only）。v0.2.3 跟随 musl-static 一起。
- **Windows 用户**：v0.2.1 不支持。v0.2.2 跟随签名一起（unsigned Windows 用户体验灾难，
  必须签）。
- **v0.2.1 完整性仅 HTTPS**：checksum 防传输损坏，不防 MITM。企业 / 高安全场景等 v0.2.2
  签名。
- **CentOS 7 OCaml 5.2 编译未验证**：gcc 4.8.5 可能太老。Wave 1 第一动作验证，失败则 fallback
  Debian bullseye。
- **bundle 后二进制 + 库体积**：估计 15-25MB。可接受，瘦身是后续可选项。

**评审证据**：
- Plan 严苛性评审（Momus）：11 BLOCKER + 12 FLAG + 15 NIT，总评 CONDITIONAL PASS。
- 架构评审（Oracle）：4 BLOCKER（glibc 兼容、darwin-x64 runner、C 库打包、Windows spike 语义）
  + 9 实现级 RISK + 4 可持续性 RISK，总评"不进实施，否则回炉"。
- 本修订解决全部 4 个架构 BLOCKER + 全部 plan BLOCKER 的根因。

**详细实施计划**：`.sisyphus/plans/v0.2.1.md`（已重写，反映本范围修订）。

## [2026-07-03] Linux bundle base: CentOS 7 + devtoolset-11

**变更前**：v0.2.1 计划假设 `centos:7` Docker base + 系统 gcc 4.8.5 即可编译 OCaml 5.x，glibc 2.17 baseline。

**变更后**：发现 OCaml 5.x 的 configure.ac 硬性拒绝 gcc < 4.9（exit code 69），原因：OCaml 5.x 运行时依赖 C11 `_Atomic` 与 `<stdatomic.h>`，gcc 4.8 不支持 C11。解决方案：在 `centos:7` 上安装 Software Collections（SCL）的 `devtoolset-11-gcc` + `devtoolset-11-gcc-c++`，构建命令用 `scl enable devtoolset-11 bash -c '...'` 包装获得 gcc 11。**glibc baseline 不变**（仍为 2.17，由 base image 决定），仅升级编译器。

**原因**：
- OCaml 5.x configure step 在 gcc 4.8.x 上直接 fail，不可绕过。
- CentOS 7 的 gcc 4.8.5 是系统默认，无法通过简单 yum upgrade 升级。
- SCL（Software Collections）是 Red Hat 官方支持的并行工具链方案，与 manylinux2014 wheel 构建使用的方法相同。
- 替代方案比较：(A) `debian:bullseye`（glibc 2.31，丢失 CentOS 7/Debian 10/Ubuntu 18.04 用户）;(C) `almalinux:8`（glibc 2.28，丢失 CentOS 7 用户）。Option B 是唯一保留原 plan "覆盖几乎所有 Linux" 承诺的方案。

**影响范围**：
- `scripts/docker/linux-bundle.Dockerfile`：base image 不变（仍 `FROM centos:7`），增加 EPEL + SCL 安装步骤，所有 build 命令在 `scl enable devtoolset-11` 子 shell 内执行。
- `release.yml`（待 Wave 3 编写）：build-linux job 引用此 Dockerfile，无需特殊改动。
- README（待 Wave 4 编写）：Linux 系统需求仍为 glibc ≥ 2.17，不变。
- `docs/STRATEGY.md` §Release Strategy：Linux baseline 仍为 glibc 2.17，不变。

**回退方式**：
- 若 SCL 在某些 CentOS 7 衍生镜像（Oracle Linux 7、Amazon Linux 2）上不可用：fallback 到 Option A `debian:bullseye`，README 改写 Linux 需求为 glibc ≥ 2.31，损失约 5-10% Linux 用户（CentOS 7/Debian 10/Ubuntu 18.04）。
- 若 devtoolset-11 不稳定：降级到 devtoolset-9（gcc 9，仍满足 C11 要求）。

**已知限制**：
- CentOS 7 已于 2024-06-30 EOL，`yum` 默认 repo 失效，需 sed 改道 `vault.centos.org`。
- `bubblewrap`（opam 沙箱依赖）在 CentOS 7 + Docker 组合下不稳，故构建用 `opam init --disable-sandboxing` 绕过。
- SCL 安装会增加 Docker 构建时间约 1-2 分钟（首次），通过 CI cache 缓解。
- 此方案仅解决"编译"问题；运行时不需要 SCL（最终用户的机器无需安装 devtoolset）。

## [2026-07-03] par_code_upgrade.ml HTTP client: Cohttp_eio.Client.call (GET via Par.Http_client TLS)

**变更前**：v0.2.1 plan §Pillar 3 设想 `par_code_upgrade.ml` 使用 `Par.Http_client.do_request` 发 HTTP 请求。

**变更后**：发现 `Par.Http_client.do_request` **硬编码 POST method**（http_client.ml:317，POST 是 `Cohttp_eio.Client.call` 的固定参数）。GET 请求（GitHub Releases API 的 `/releases/latest`、二进制资产下载）需要直接使用 `Cohttp_eio.Client.call ~sw ~headers client \`GET uri`。TLS 配置仍复用 PAR 的 `Par.Http_client.tls_config`（lazy_t）与 `tls_host_of_string`；构造 cohttp-eio client 时传入本地 `tls_wrapper` 复用 PAR 的 TLS 上下文。

**原因**：
- `Par.Http_client.do_request` 的签名 + 实现都是 POST-only，GET 路径不可达。
- 改 PAR SDK 暴露 GET 是 PAR 上游的决策（v0.6.6+ 候选项），par-code 不应为此阻塞。
- `cohttp-eio` 是 PAR 的既有 transitive 依赖（PAR 的 http_client.ml 已经使用），par-code 链接 par 时已经间接拉入 cohttp-eio 的代码；显式声明它为 par-code 的 direct 依赖只是把"既成事实"写进 manifest。

**影响范围**：
- `lib/dune`：`libraries` 字段增加 `cohttp-eio`、`tls-eio`、`digestif`（digestif 用于 SHA256 校验，与 HTTP 无关但同期加入）。
- `dune-project` 的 `(package ... (depends ...))`：必须增加 `cohttp-eio`、`tls-eio`、`digestif`（W4-T4 配套修改），以保持 `par_code.opam` 元数据完整。
- `lib/par_code_upgrade.ml`：`tls_wrapper` + `make_client` + `http_get` 三个本地 helper 直接使用 `Cohttp_eio.Client.call` + `Par.Http_client.tls_config`。
- 用户安装路径：`opam install par-code` 会显式安装这三个包（之前作为 par 的 transitive deps 也会安装，差异仅在 manifest 元数据）。
- 退役条件：当 PAR SDK v0.6.6+ 暴露 GET-able HTTP 接口时，把 `par_code_upgrade.ml` 改回使用 `Par.Http_client.do_request`，并把 `cohttp-eio`、`tls-eio` 从 par-code 的 direct deps 移除（恢复为 transitive）。

**回退方式**：
- 完全可逆：删除 `lib/dune` 中的 3 个 libraries 条目，删除 `dune-project` depends 中的对应条目，删除 `par_code_upgrade.ml` 中的 `tls_wrapper`/`make_client`/`http_get` helper。回到没有 upgrade 模块的状态。

**已知限制**：
- 显式 direct dep 会触发 opam solver 在 par-code 单独安装时（无 par）尝试拉 cohttp-eio，但 cohttp-eio 在 opam repo 一直存在，不会引入安装失败。
- 如果 PAR SDK 未来 rename 或 restructure 其 Http_client 模块，par-code 的 `tls_wrapper` 需要同步调整。这是 par-code 与 PAR 的既有耦合（不是新引入的）。

## [2026-07-03] Bundle libsqlite3 + libgmp next to `par` binary (R3 "do it right once")

**变更前**：v0.2.0 阶段，par-code 假设用户机器上有 `libsqlite3.so.0` 和 `libgmp.so.10`（通过 opam 系统依赖声明）。

**变更后**：v0.2.1 预编译二进制分发将 `libsqlite3.so.0`（Linux）/ `libsqlite3.0.dylib`（macOS）和 `libgmp.so.10` / `libgmp.10.dylib` 与 `par` 二进制放在同一目录，通过 RPATH `$ORIGIN`（Linux）/ `@loader_path`（macOS）让二进制优先找到 bundled 版本。

**原因**：
- 预编译二进制分发的基本要求是"用户机器什么都不用预装"。`libsqlite3` 和 `libgmp` 在 minimal 容器（Alpine、distroless）、企业 Server（RHEL 8 minimal）上均不存在；不 bundle = 二进制启动失败。
- **R3 "一次做对"原则的直接应用**：v0.3.0 计划引入 FTS5 全文检索，FTS5 是 sqlite3 的**编译期**扩展（`-DSQLITE_ENABLE_FTS5`）。如果 v0.2.1 用 system sqlite，v0.3.0 必须强制用户切换到 FTS5-enabled libsqlite3——这在跨发行版场景不可行。bundle 之后，v0.3.0 只是重编 bundled sqlite3，不是分发革命。
- 同类项（`libgmp`）：mirage-crypto-rng 间接依赖 libgmp，同理需要 bundle。
- 业界同类预编译 CLI 项目均采用 bundle 策略，已是标准做法。

**影响范围**：
- `scripts/docker/linux-bundle.Dockerfile`（W2-T2）：构建后将 `libsqlite3.so.0` + `libgmp.so.10` 复制到 `/out/`，`patchelf --set-rpath '$ORIGIN'` 设置 RPATH。
- `scripts/build-macos.sh`（W2-T3）：构建后将 `libsqlite3.0.dylib` + `libgmp.10.dylib` 复制到 staging 目录，`install_name_tool -add_rpath @loader_path par` + `-id @rpath/<name>` + `-change <abspath> @rpath/<name>`。
- `scripts/install.sh`（W1-T1）：解压 tarball/zip 到 `$PREFIX/bin/`，二进制与 dylib 同目录；RPATH/$ORIGIN 让运行时自动找到 bundled libs。
- 二进制大小：约 15-25 MB（含 libs）。可接受，瘦身是后续可选项。
- 退役条件：永远不会退役（bundle 是终态）。如未来切换到 static linking（musl），bundle .so 阶段会被 static .a 替代。

**回退方式**：
- Linux：删除 Dockerfile 中 `cp /usr/lib64/libsqlite3.so.0 /out/` 和 `cp /usr/lib64/libgmp.so.10 /out/` 两行 + `patchelf --set-rpath` 行。回到 system-lib 链接（但二进制将在 minimal 容器上启动失败）。
- macOS：删除 build-macos.sh 中的 `install_name_tool` 调用。

**已知限制**：
- bundle 的 .so 是 CentOS 7 构建的版本（glibc 2.17 baseline）。若用户机器 glibc < 2.17 仍会失败——但 glibc < 2.17 的 Linux 已绝迹。
- bundled sqlite3 不带 FTS5（v0.2.1 暂不需要）。v0.3.0 重编时切到 FTS5-enabled sqlite3 amalgamation 源码。
- macOS 上 `install_name_tool` 操作要求二进制未签名——v0.2.1 不签名（架构正确），符合。

## [2026-07-03] v0.2.1 integrity model: HTTPS + SHA256 checksum (transport corruption only)

**变更前**：v0.2.0 没有二进制分发，integrity 由 opam 系统保证（opam 本身有签名链路）。

**变更后**：v0.2.1 预编译二进制通过 GitHub Releases 分发，integrity = HTTPS + GitHub 基础设施 + SHA256 checksum 文件。**显式声明：仅防传输损坏，不防对抗性 MITM**。checksums.txt 与二进制一同发布在 release 中——一个能替换二进制的 MITM 也能替换 checksums.txt。

**原因**：
- HTTPS + GitHub 基础设施已覆盖绝大多数真实威胁模型（用户 ISP 注入广告、CDN cache poisoning、传输 bit rot）。
- SHA256 checksum 检测传输损坏（bit flip、truncated download）。
- 真正的对抗性 integrity（cosign/sigstore 签名 checksums、Authenticode 签名 Windows 二进制）需代码签名基础设施，与 v0.2.2 Windows 签名一并上线。
- 提前半步（仅签名 checksums.txt 但不签名二进制）的边际价值低——攻击者替换二进制 + 替换 checksums.txt 是单一动作。

**影响范围**：
- `scripts/install.sh`（W1-T1）：`verify_sha256` 函数下载 `<asset>.sha256` 与二进制一同校验。注释明确说明 "transport corruption detection only, NOT adversarial integrity"。
- `lib/par_code_upgrade.ml`（W1-T3）：`perform_upgrade` 调用 `verify_sha256 ~expected:hash archive` 校验下载内容。
- `README.md`（W4-T1）：install 章节明确措辞 "v0.2.1 integrity = HTTPS + transport-corruption check; adversarial integrity (signed checksums) lands in v0.2.2 with signing"。
- 退役条件：v0.2.2 上线签名 checksums.txt + Authenticode 签名 Windows 二进制时，本条目退役（措辞更新为"已签名"）。

**回退方式**：
- 移除 `verify_sha256` 调用 → 回到无校验（不可取，仅作回退路径描述）。
- 增加签名验证（cosign verify）——这是 v0.2.2 的工作，不在 v0.2.1 范围。

**已知限制**：
- 企业 / 高安全场景用户应等 v0.2.2 签名版本，或在 v0.2.1 自行 GPG-verify 下载内容。
- checksums.txt 与二进制同 release——MITM 攻击者可同时替换。GitHub Releases 的 HTTPS 是唯一防线。
- 没有 key rotation 机制——签名基础设施落地时（v0.2.2）再设计。

## [2026-07-03] Linux bundle base 从 CentOS 7 + devtoolset-11 切换到 AlmaLinux 8

> ⚠️ **取代上一条** `[2026-07-03] Linux bundle base: CentOS 7 + devtoolset-11`。以下为实际发布采用的决策。

**变更前**：v0.2.1 计划使用 `centos:7` + SCL `devtoolset-11`（gcc 11 via Software Collections），glibc 2.17 baseline。

**变更后**：改用 `almalinux:8`（stock gcc 8.5，glibc 2.28 baseline）。不再需要 SCL / devtoolset。

**原因**：
- CentOS 7 于 2024-06-30 EOL，`mirrorlist.centos.org` DNS 已下线。
- `vault.centos.org` 的 SCL 仓库路径不稳定——在 5 轮 CI 迭代中均无法可靠拉取 devtoolset-11。
- AlmaLinux 8 是 CentOS 8 的社区后继，stock gcc 8.5 已满足 OCaml 5.x 的 C11 atomics 要求（gcc ≥ 4.9），无需 SCL。
- glibc 从 2.17 升到 2.28：失去 CentOS 7 / Debian 10 / Ubuntu 18.04 用户（均已 EOL）。

**影响范围**：
- `scripts/docker/linux-bundle.Dockerfile`：`FROM almalinux:8`，`dnf install gcc`（不再需要 `scl enable devtoolset-11`）。
- README / CHANGES.md：Linux 需求从 glibc ≥ 2.17 改为 glibc ≥ 2.28。
- `release.yml`：step name 从 "CentOS 7" 改为 "AlmaLinux 8"。

**回退方式**：还原 Dockerfile 为 `FROM centos:7` + SCL 方案（但 CentOS 7 vault 不稳定，不推荐）。

**已知限制**：
- CentOS 7 / Debian 10 / Ubuntu 18.04 用户无法使用预编译二进制（均已 EOL）。
- 如未来需要覆盖 glibc < 2.28 的发行版，需引入 musl-static 构建（v0.2.3 计划）。

## [2026-11-12] v0.9.0 `/distill --id`：钉住目标 id，让 `--force` 真正可达

**变更前**：distiller 的 system prompt 要求模型「不要复用已有 skill id」，所以提案永远是全新 id；`validate_proposal` 的「已存在」分支只能等模型恰好撞上已有 id 才触发，`--force` 实际不可达——用户没有办法改写一个已存在的 skill。

**变更后**：`/distill` 新增 `--id <id>`（也支持 `--id=<id>`）。钉住的 id 覆盖模型返回的 id（`pin_target_id`），并在调用模型之前先用 `check_target_id` 校验形状 / 保留命令 / 内置 skill id；目标 id 已存在时必须同时给 `--force`，写入前把旧文件备份到 `.par/backups/skills/`。

**原因**：`--force` 的语义是「覆盖已有 skill」，但 id 由模型决定，用户无法指定目标；不给一个钉住 id 的入口，`--force` 就是死代码。

**影响范围**：`par_code_distill`（`args` / `parse_args` / `pin_target_id` / `run` 签名）、REPL `/distill` 分支、`/help` 文案；skill 的 id 由用户决定，与模型无关。

**回退方式**：去掉 `--id` 分支（`target_id` 恒为 `None`，`pin_target_id` 退化为恒等）→ 回到模型自选 id。

## [2026-11-12] v0.9.0 `/distill` 改用 `Runtime.invoke`：Ctrl+C 取消而不是退出 REPL

**变更前**：`/distill` 用 `Runtime.invoke_generate`。它内部自建 token（`Cancellation.create_token rt.cancellation_root`）且不接受外部 token；同时 `/distill` 运行在 REPL 的 `execute_turn` 之外，`in_invoke` 为 false，SIGINT 阶梯走 `Exit_now`——Ctrl+C 直接保存会话并退出整个 REPL，distiller 调用无法取消。

**变更后**：改用 `Runtime.invoke ~cancellation_token`（与 judge 同一模式：tools=[] 的 agent 走一次 ReAct 迭代即返回），并传 `~on_chunk:(Some noop)` 启用流式路径，使取消能在分块之间被观察到。REPL `/distill` 分支把 token 发布到 `turn_token_ref` 并把 `in_invoke := true`，作用域仅限模型调用（确认提示阶段已经恢复），因此提示态的 Ctrl+C 语义不变。第一次 Ctrl+C 取消调用并打印 `[distill] cancelled`，第二次仍强制退出。

**原因**：`invoke_generate` 没有 `?cancellation_token` 参数，无法从 REPL 取消；这是 SDK 的既有形状，不需要 PAR 改动。

**影响范围**：`par_code_distill.run`（新增 `?cancellation_token` 与 `?on_invoke`，尾随 `()` 以避免 warning 16）、REPL `/distill` 分支。

**实测补充（2026-11-12）**：取消的生效点是「下一个 streamed chunk 或流结束」——SDK 只在流式累加器里检查 token。真机验证时 SIGINT 把 provider 的流提前关掉，`invoke` 返回 `Ok` + 空文本（不是 `Cancelled` 错误），于是 `run` 打印了误导性的 `model did not return a JSON object`。因此 `run` 在 `Ok` 分支也必须检查 token：已取消就只打印 `[distill] cancelled`，绝不进解析/校验/写盘（否则一个完整回复仍会被送去征求写入确认）。副作用：取消不会像本地事件那样瞬时，最长等到模型的下一个分块。

**回退方式**：改回 `invoke_generate` 并去掉 token 发布（Ctrl+C 恢复为退出 REPL）。

## [2026-11-12] v0.9.0 `/skills reload` 只报精确 drift：PAR 无 skill 重绑入口

**变更前**：`/skills reload` 对每个已注册 skill 都输出 `already registered; frontmatter changes require restart`，不区分是否真的改了。

**变更后**：reload 时把运行时已注册的 descriptor 与新解析的 descriptor 逐字段比较（`frontmatter_diff`：name / description / trigger / tool_filter / system_prompt_override），只有真正漂移才警告并列出字段名。par-code 自己的视图（`/skills` 列表、`/<id>` 调度、body 读取）始终使用磁盘上的新 descriptor。

**原因**：PAR 0.12-beta 的 `Runtime` 只暴露 `register_skill` / `list_skills`，没有 unregister / replace；`Skill_registry.replace` / `remove` 存在，但 `rt.skills` 是抽象 `runtime` 的私有字段、`Skill_registry.t` 也是抽象类型，par-code 无法访问。重复 id 注册返回 `Duplicate_skill`，绑定保持旧值。因此进程内重绑不可能，只能如实报告「哪些字段要重启才生效」。**PAR 侧需求**：`Runtime.replace_skill : runtime -> Types.skill_descriptor -> (unit, error_category) result`（或 `Runtime.unregister_skill`），实现为 `Skill_registry.replace` / `remove` + 重建 `activate` 闭包；紧迫性低——手动 skill 的 body 与展示已实时，只有 tool_filter / system_prompt_override 需要重启。

**影响范围**：`par_code_skills`（`frontmatter_diff` / `registered_descriptor` / `builtin_skill_ids`）、`/skills reload` 与 `/distill` 写后 reload 的警告文案。

**回退方式**：恢复无条件重启提示（删掉 `frontmatter_diff` 比较）。

## [2026-11-13] v0.10.0 并发底座：自建 `Par_code_parallel`，不用 `Runtime.invoke_parallel`

**变更前**：max-mode 的候选扇出是手写 `Eio.Fiber.all`，没有并发上限；`delegate` 工具一次只派一个子任务，多个互不依赖的探查只能串行，或赌模型在一轮里发多次工具调用。

**变更后**：新增 `Par_code_parallel.map ?parallel_limit`——基于 `Eio.Fiber.List.map ~max_fibers`（默认 4，钳制 1..16），保持输入顺序，逐项把异常收成 `Error exn`，`Eio.Cancel.Cancelled` 原样上抛（吞掉取消会把「被取消」伪装成「部分成功」）。新增 `delegate_batch` 工具，一次并发跑 1–5 个**只读** `explore` 子任务；单个任务失败或崩溃只占自己那一格，其余照跑；UI 与结果按输入顺序输出，避免多个子代理在同一行交错。`general` 子任务被拒绝，并指回 `delegate`——同一 workspace 里两个写者会互踩（v0.3.1 的事故类型），写并行要等 per-child worktree 到位（v0.10.0 下一刀）。

**原因**：SDK 的 `Runtime.invoke_parallel` 不能直接用——它把每个 spec 交给 `Workflow_engine.execute_step`，`Agent_call` 分支只回 `{"text","tool_calls"}`（`workflow_engine.ml:141-155`），conversation 与 usage 被丢弃：胜者无法续写，`/cost` 无法记账。自建扇出走 `Runtime.invoke`，完整的 `invoke_result` 得以保留。**PAR 侧需求**：让 `parallel_invoke_result.successes` 带回原始 `llm_response`（或给 `agent_dispatch_spec` 一个「返回完整响应」的开关）；紧迫性中——par-code 已绕过，功能不受阻，但其他 app 会重复实现同一层。

**影响范围**：`lib/par_code_parallel.ml/.mli`（新）、`par_code_delegate`（`delegate_batch` / `batch_max_tasks` / `text_of_response`）、`par_code_setup`（工具注册）、`test/test_par_code_parallel.ml`、`test/dune`。

**回退方式**：删除 `par_code_parallel` 与 `delegate_batch` 注册，回到单任务 `delegate`；max-mode 不动，仍走它自己的扇出。

## [2026-11-13] PAR 缺口（P0）：`find` / `grep` 的 glob 永远匹配不到任何文件

**变更前**：par-code 直接使用 SDK 内置的 `find` / `grep` 工具，并假设它们可用；`delegate` 子代理与主 agent 共用这批描述符。

**变更后**：记录缺口，未动 PAR。真实 provider dogfood（`delegate_batch` 三路探查）中，`find` 与 `grep` 对所有模式返回空；单独让主 agent 直接调用这两个工具复测，结果相同（`find=EMPTY`、`grep=EMPTY`）。

**原因**：`tools/builtin_tools.ml` 里两个工具都先 `Str.quote` 再替换星号。`Str.quote "*.ml"` 得到 `\*\.ml`（星号前已加转义反斜杠），随后 `Str.global_replace (Str.regexp "\\*") "[^/]*"` 只换掉星号字符、留下那个反斜杠，最终正则变成 `\[^/]*\.ml`——要求文件名里有一个字面反斜杠，所以永远不匹配。本地用同一段代码复现：`*.ml` → `\[^/]*\.ml`、`**/*.ml` → `\[^/]*\[^/]*/\[^/]*\.ml`、`*` → `\[^/]*`，对 `code.ml` 全部为 false。`grep` 是同一错误模式（`.*` 版本，行 ~1031），默认 glob 同样必死。不含 `*` 的精确名午（如 `dune`）可以匹配，所以这个 bug 在简单手测下容易漏过。

**PAR 侧需求**：把 glob→regex 改成「逐字符转义后再展开通配符」，而不是先 `Str.quote` 整体再替换。另：`find` 的 `walk` 只对 `Filename.basename` 匹配，所以 `**/*.ml` 这类带目录的模式也无法工作，建议对相对路径匹配。**紧迫性：高**——编码 agent 的检索能力为 0，子代理会因此把迭代预算烧在无效调用上（本次 dogfood 中 explore 正是这样撞到 `Max iterations exceeded`）。

**影响范围**：PAR `tools/builtin_tools.ml`（`glob_match` ~L927、grep 的 `glob_re` ~L1031）；par-code 侧所有依赖 `find` / `grep` 的路径（主 agent、planner、explore 子代理、max-mode 候选）。

**回退方式**：无需回退（仅记录）。按项目定位**不在 par-code 侧自建替代工具**：缺陷归 PAR 修，修好发版后 par-code 跟进验证并关闭本条。

**上游 issue**：https://github.com/jcz2020/par/issues/32

**2026-11-13 验证（PAR `v0.16.0-beta.20261114`）**：release note 声称两个工具都修了，实测只修了一半——`find` 对 `lib` + `*.ml` 返回 32 条（与磁盘一致，已修）；`grep` 仍返回 0 条，`glob=**/*` 也为空。根因：`builtin_tools.ml:1072` 仍是 `Str.string_match regex line 0`（锚定行首，`let distiller_agent_id = ...` 在第 4 列永远不中），且 `:1063` 仍用 basename 过滤，带目录的 glob 永不匹配。证据已补到 issue 评论。**本条保持 OPEN**，等 PAR 修后半部分。

**2026-11-14 验证（PAR `v0.16.1-beta.20261114`）——已修复，可关闭**：`find` 返回 32 条（与磁盘一致）；`grep` 返回 4 条带行号命中，首条为 `lib/par_code_distill.ml:328: ... Runtime.invoke rt ~agent_id:distiller_agent_id ...`（第 36 列开始——正是锤定匹配永远找不到的情形）。par-code 侧全程无替代实现，工具就是 SDK 原版。

## [2026-11-13] v0.10.0 PAR SDK 升级：`v0.12.0-beta.20261023` → `v0.16.0-beta.20261114`

**变更前**：par-code 钉在 `v0.12.0-beta.20261023`（6 处），`find` / `grep` 因上游缺陷全废（#32）。

**变更后**：6 处 pin 全部改为 `v0.16.1-beta.20261114`（先升到 0.16.0 验证，发现只修了 `find`；PAR 在 `main` 上补齐 `grep` 后发了 0.16.1，再升一次）；本机 switch 重装为 0.16.1；按四个小版本的 API 漂移逐项迁移（`model_config` + `thinking_budget_tokens` / `context_window`；`message` 去 `reasoning_content`，推理改走 `Reasoning_block` / `Redacted_reasoning_block` 与 `llm_response.reasoning`；`invoke_result` + `invoke_id`；`persistence_service` 用 `load_recoverable_runs_fn` 替代 `load_all_suspended_workflows_fn`，并补上 durable-invoke 的 checkpoint / lease 六个钩子；`handler_result` + `Success_content`；`llm_response_chunk` + `Reasoning_signature`；`Http_client.tls_host_of_string` 没了，升级器自己构造 `Domain_name.t` 作 SNI）。

**原因**：上游发布 v0.16 并修复了 #32。按项目定位，PAR 修好发版后 par-code 跟进——不绕开、不自建替代。

**影响范围**：`dune-project` + 5 个安装点；`lib/par_code_config.ml` / `context.ml` / `setup.ml` / `ui.ml` / `upgrade.ml` / `repl.ml`；`test/` 四个套件的字段与构造；`lib/dune` 新增 `domain-name` 依赖。

**回退方式**：pin 退回 `v0.12.0-beta.20261023` 并 `opam install par -y`，同时回滚上述六个模块的迁移。


## [2026-11-14] v0.9.0 范围收窄：`/dream` 推迟到 v0.9.1

**变更前**：README 的 v0.9.0 行承诺"`/dream` + `/distill` + 自定义 slash 命令"，`docs/v0.9.0-ROADMAP.md` 的 W3 是 `/dream`。

**变更后**：v0.9.0 实际交付自定义 slash 命令（`/skills`）与 `/distill`；`/dream` 拆到 v0.9.1，README 新增 v0.9.1 行，CHANGES 的 Scope 段注明推迟。

**原因**：`/dream` 从未实现（lib 无对应模块，REPL 无此命令）。v0.9.0 的核心价值是"把重复工作流固化成 skill"，`/distill` 已完整交付并通过单测与真机 dogfood；扣住整个版本去等一个尚未开始的记忆整理能力，会让已完成的切片无法发布。记忆整理与技能沉淀是两条主线，分开成版更符合"一版一能力"。

**影响范围**：`README.md` roadmap 行（v0.9.0 标 ✅ 并收窄描述，新增 v0.9.1 行）、`CHANGES.md` 的 v0.9.0 Scope 段；无代码改动。

**回退方式**：若决定先做 `/dream`，删除 v0.9.1 行、恢复 v0.9.0 原描述，并把版本号退回未发布状态。

## [2026-11-14] v0.10.0 并行归位：自建 `Par_code_parallel` 退役

**变更前**：`delegate_batch` 走自建的有界扇出（`Eio.Fiber.List.map ~max_fibers`），因为这层是 0.12 时代为了绕开 `invoke_parallel` 只回 JSON 而写的。

**变更后**：直接调 `Runtime.invoke_parallel ~parallel_limit:4 ~failure_policy:Continue_on_failure ~cancellation_token`；新增纯函数 `merge_batch_results` 把 SDK 拆出的 successes / failures 按 `spec.input` 归并回输入序。`par_code_parallel.ml/.mli` 与其 fan-out 测试删除，原文件里的 `delegate_batch` 入参用例保留并改名为 `test_par_code_delegate.ml`。

**原因**：0.15 起 `parallel_success` 带回 `conversation`，而 `delegate_batch` 只需要 text —— 自建层已经没有存在理由。按项目定位，能用 SDK 现成能力就不自己造。

**影响范围**：`lib/par_code_delegate.ml/.mli`、`test/dune`、`test/test_par_code_delegate.ml`（新）、`lib/AGENTS.md`；删除 `lib/par_code_parallel.*` 与 `test/test_par_code_parallel.ml`。max-mode 不动：它要 usage，而 step 结果只回 text/tool_calls。

**回退方式**：恢复 `Par_code_parallel` 与旧调用点（历史在 git 里）。

## [2026-11-14] v0.10.0 崩溃恢复：durable invoke + `/resume`

**变更前**：REPL 的一轮与 `par ask` 都是非持久化 invoke；进程被杀，进行中的这一轮（连同已完成的工具调用）全部丢失，重启后没有任何痕迹。

**变更后**：两处 invoke 都带 `~durable:true`，SDK 在首轮迭代后与每个完成的工具批次后写检查点，任何终态删除该行。`Runtime.create` 把残留行重建为孤儿，REPL 启动时用 `list_orphaned_invokes` 提示，`/resume` 调 `recover_invoke` 把会话接回，`/resume <id>` 指定，`/resume discard` 丢弃（`Runtime` 无删除入口，通过 setup 暴露的 persistence service 调 `delete_invoke_checkpoint_fn`）。

**原因**：Compose 的卖点是"端到端长跑"，跑一半崩了不能续等于没做完；而 SDK 的 durable invoke 已经把这套机制做好了，属于"能用现成能力就不自己造"。

**影响范围**：`lib/par_code_repl.ml`（两处 invoke、孤儿提示、`/resume` 分支）、`lib/par_code_setup.ml`（persistence ref）、`lib/par_code_ui.ml`（help 行）、`test/test_par_code_repl.ml`（`resume_hint` 用例）。

**回退方式**：去掉两处 `~durable:true` 即回到旧行为；`/resume` 在无孤儿时不显示。

## [2026-11-14] v0.10.0 W2 工作流接线：`.par/flows/*.json` + `/flow`

**变更前**：PAR 的 workflow 引擎只在 setup 里注册了持久化字段，从未被调用（README 能力表：「engine not yet invoked — roadmap v0.10.0」）。用户没有任何办法定义或运行一个流程。

**变更后**：流程定义放在 `.par/flows/<id>.json`（内容就是一个 PAR `workflow_def`：steps / variables / failure_policy / timeout / parallel_limit）。`/flow` 列出定义，`/flow run <id>` 同步执行，`/flow status [run-id]`、`/flow cancel <run-id>`、`/flow resume <run-id>` 管运行。

**原因**：这是路线图 v0.10 Compose 的底座 —— Compose 要"给一段 spec 跑完 plan→execute→review"，前提是能定义并驱动一个流程。用文件而不是配置项，是因为流程要能评审、能 diff、能像 skill 一样分享。

**影响范围**：`lib/par_code_flow.ml/.mli`（新）、`lib/par_code_repl.ml`（`/flow` 分支）、`lib/par_code_ui.ml`（help 行）、`test/test_par_code_flow.ml`（新）、`test/dune`。

**回退方式**：删掉 `/flow` 分支与 `par_code_flow`，引擎回到"只注册不调用"的旧状态。

**附：为什么是同步执行**：REPL 的输入走 linenoise（Eio 之外的阻塞 C 调用），`submit_workflow_async` 叉出去的 fiber 在提示符等待时永远得不到调度 —— 真机验证时流程一直停在 `running`。改用 `submit_workflow` 阻塞调用方后 22.1 秒完成（`completed (success, 22.1s)`）。代价是 `/flow cancel` 只能作用于上一个进程留下的运行。
||||||| 91e4145

## [2026-11-14] v0.10.0 W3 最小切片：只读三段式 flow

**变更前**：`/flow` 只能跑项目里自定义的定义，仓库不自带任何示例；流程步骤之间怎么传值没有先例可循。

**变更后**：新增 `examples/flows/compose.json`（规划 → 给出具体改动方案 → 评审，三步都是只读 `explore`），并把 `Par_code_flow.load` 改成先找 `.par/flows/`、再回落到 `examples/flows/`，所以示例开箱能跑。

**原因**：路线图 v0.10 承诺"给一段 spec，它设计、编码、评审、测试"。最小切片先把"多阶段串联"跑通 —— 引擎会把每步结果绑成 `result_N` / `result_N.text`，所以后一步可以用 `{{result_0.text}}` 拿到前一步的输出。

**影响范围**：`examples/flows/compose.json`（新）、`lib/par_code_flow.ml/.mli`（双目录查找）、`test/test_par_code_flow.ml`。

**回退方式**：删掉示例并把 `load` 的回落去掉。

**遗留（重要）**：工作流步骤**不会把工具事件渲染到 REPL，也没有人能回答审批**。真机验证时两版都卡死过：先用 `planner` 阶段，它在流程里弹"切 build 模式？[y/N]"；换成 `par` 真写文件，又卡在写/命令阶段的交互上。所以本切片的三段全部只读，写阶段必须等"工作流审批接线"之后再做。`/flow run` 是同步阻塞且中途无输出的，用户只能等终态。

## [2026-11-14] v0.10.0 工作流可见性：进度轮询 + 交互 agent 预警

**变更前**：`/flow run` 同步阻塞且中途无任何输出；一个跑两分钟的流程，用户面对的是冻结的提示符。若定义里写了会停下等人的 agent（`planner` / `par` / `general`），流程会静默挂死到超时。

**变更后**：`/flow run` 在提交前先扫描定义里的 `agent_id`，命中交互类 agent 就按名字警告；提交后起一个后台 fiber，每 5 秒打印 `[flow] still running (Ns)`，直到运行结束。轮询能工作是因为 `submit_workflow` 阻塞在 Eio 内部，调度器仍会跑其他 fiber —— 与 REPL 输入那个纯 C 阻塞不同。

**原因**：真机验证时三段式跑了 97.7 秒，期间提示符毫无动静，只能靠外部观察进程判断死活；这不是可接受的终端体验。

**影响范围**：`lib/par_code_repl.ml`（`/flow run` 分支）、`lib/par_code_flow.ml/.mli`（`agent_ids` / `interactive_agents`）、`lib/par_code_setup.ml`（暴露 clock）。

**回退方式**：删掉轮询 fiber 与预警分支。

## [2026-11-14] v0.10.0 工作流内不做交互审批：直接拒绝而不是挂住

**变更前**：par-code 的 bash 审批在工具处理方法内部弹终端提问。工作流步骤里没有人能回答，于是命令一直等输入，整个 `/flow run` 静默挂到超时。

**变更后**：`Par_code_setup.non_interactive` 标志，`/flow run` 期间置真，`ask_user` 直接返回 false（命令被拒并把结果告诉模型），运行结束在 `Fun.protect` 里复位。定义里出现会停下等人的 agent 时仍会先警告，但文案改成"bash 会被拒绝而不是提问"。

**原因**：先说结论 —— **这不是 PAR 缺口**。引擎本身有 `Human_approval` 步骤 + `Wf_suspended` + `approve_workflow`，且 `Tool_call` 步骤遇到审批会明确返回 `Approval not supported in workflow Tool_call step`，不会挂。挂住的是 par-code 自己的交互式 bash 提示，属于我们的接线问题，不该报给上游。

**影响范围**：`lib/par_code_setup.ml`（标志 + `ask_user` 分支）、`lib/par_code_repl.ml`（`/flow run` 的置位/复位与警告文案）。

**回退方式**：删掉标志与两处置位，恢复"流程内弹问"的旧行为（不推荐）。

## [2026-11-14] 更正：工作流内不禁止交互审批，提示照常送到终端

**变更前**：上一条记录了"流程期间 `non_interactive` 置真，bash 审批直接拒绝而不是弹问"。

**变更后**：撤掉拒绝逻辑，`non_interactive` 只作为信号保留；`/flow run` 前的警告改成"审批提示仍会送到这个终端，出现了就回答；没人看着的运行会等待"。

**原因**：那个结论建立在一个没验证的前提上 —— 以为流程里的提问没人能回答。可测试本身就跑在 tmux 里，提示是可以输入 `y` 的；我把"我没去回答"当成了"无法回答"，于是写了一条不必要的限制。复核 SDK 也确认审批通道完整（`Human_approval` / `approve_workflow`，`Tool_call` 步骤遇到审批明确报不支持）。

**影响范围**：`lib/par_code_setup.ml`（`ask_user` 恢复提问）、`lib/par_code_repl.ml`（警告文案）、`lib/AGENTS.md`。

**回退方式**：无需回退（本更正即撤回上一条的实现部分）。

## [2026-11-14] PAR 缺口：并行/工作流路径丢掉 tool_call_hooks，审批被静默绕过

**变更前**：par-code 的 bash 审批注册成 `Runtime.register_tool_call_hook`（`Bash_confirm.make_hook`），在 `Runtime.invoke` 的回合里生效。

**变更后**：记录缺口，未改 PAR。实测：同一条 `echo ... > ../outside-marker.txt`，在普通 REPL 回合里弹出 `[y/a/N]`（tmux 里能看到并回答）；在同一条命令放进 `/flow run` 的 `Agent_call` 步骤后，**没有任何提示直接执行**，文件被创建在工作区外。另一次 `rm -f` 同样静默放行。

**原因**：`Runtime.invoke` 通过 `Invoke_context` 把 `tool_call_hooks` 带到引擎（`invoke_context.tool_call_hooks_snapshot`），但 `Workflow_engine.run_agent_call` 直接调 `Engine.run_agent ... ctx.registry`，既没有 `~tool_call_hooks`，`exec_context` 里也没有这个字段；`invoke_parallel` 同样如此。于是应用层的审批策略在这两条路径上完全失效 —— 不是"问了没人答"，而是**根本没问**。**PAR 侧需求**：把 runtime 注册的 tool_call_hooks 显式接进 `exec_context` 并传给 `Engine.run_agent`（`submit_workflow` 与 `invoke_parallel` 两条路径都要）。**紧迫性：高** —— 这是审批绕过，不是体验问题。

**影响范围**：PAR `core/workflow_engine.ml`（`run_agent_call` / `exec_context`）、`core/runtime.ml`（`invoke_parallel` 的 `base_ctx`）；par-code 侧走这两条路径的所有 bash 调用（`/flow`、`delegate_batch`）。

**回退方式**：无需回退（仅记录）。上游修复后，用同样的对照实验复验：普通回合与流程回合应都弹审批。

**上游 issue**：https://github.com/jcz2020/par/issues/33

**2026-11-14 验证（PAR `v0.16.2-beta.20261114`）——已修复，可关闭**：同一条 `..` 命令放进 `/flow run`，终端弹出 `⚠ bash: ... [y/a/N]`，答 `N` 后命令未执行（`ABSENT`），流程 7.3 秒正常收尾。对照上一版：同样的流程无提示直接写穿工作区。上游在审计中还找出三处同类绕过，一并修了。
## 2026-11-14 · MCP 复用 SDK 的 server_config，不手工合并描述符

- **tag**：mcp-w0-reuse-sdk-schema / no-manual-descriptor-merge
- **before**：配置文件里若加 MCP 服务器，par-code 需要自己定义一套 schema；工具要手工并进 agent。
- **after**：`mcp_servers` 字段直接用 `Par.Mcp_types.server_config`（含 `server_config_of_yojson`），`Runtime.create` 传 `~mcp_servers ~mcp_process_mgr ~mcp_net ~mcp_clock`；工具由 SDK 自动注入，par-code 只额外提供 `/mcp` 列表。
- **reason**：两套 schema 必然漂移；手工合并会与 SDK 的自动注入撞名 —— 实测启动直接失败（`duplicate tool name: echo`），这是最有力的证据。
- **scope**：仅 stdio（`command`/`args`/`env`/`cwd`/`startup_timeout`）；HTTP/SSE、OAuth、热重载留到后续版本。
- **rollback**：删掉 config 字段与 create 的两个可选参数即可回到无 MCP 状态（`mcp_servers` 缺省为 `[]`）。
## 2026-11-14 · MCP 热重载：SDK 无接口，报上游而不是本地绕

- **tag**：mcp-hot-reload-upstream-gap
- **before**：v0.11 计划里写"服务器热重载"，容易误以为改成读 config + 重连即可。
- **after**：`/mcp` 显示每个服务器的 id/状态/pid 与工具清单，并明确提示"改配置需重启"；热重载本身不动，等上游提供 `Runtime.reload_mcp_servers`（`jcz2020/par#35`）。
- **reason**：`rt.mcp_tools`（`core/runtime.ml:104`）是私有可变字段，只在 `create` 里写一次（`:3129`）；`Mcp_server.spawn/stop` 与 `htbl_set/remove` 虽然公开，但工具表改不了，手工重连会得到"进程在跑、每次调用都被拒"的假象 —— 比不做更糟。
- **scope**：只影响运行时增删服务器；启动时读取配置、工具注入照常。skill 的 replace 缺失是同一类缺口，已在 issue 里一并说明。
- **rollback**：上游提供接口后，把 `/mcp` 的提示换成真正的 reload 分支，并用同一套假 server 验证"改了 config 不重启即生效"。
## 2026-11-14 · MCP HTTP 传输：配置与启动就位，协议缺陷留给上游

- **tag**：mcp-http-upstream-defects
- **before**：`mcp_servers` 只验证过 stdio；HTTP 条目能否工作未知。
- **after**：HTTP 条目能解析、能启动、能连到服务器（实测服务器收到 `initialize` POST）；但 SDK 的 HTTP 传输有两处协议缺陷，标准服务器一律失败，因此只把能力边界写进文档，不在本地补协议实现。
- **reason**：实测证据 —— (1) 客户端发出的 `initialize` 参数是空对象 `{}`，缺 `protocolVersion`/`capabilities`/`clientInfo`，官方 Python SDK 直接回 400；(2) `mcp_transport_http.ml` 里 `content_type_is`（132 行）与 `parse_sse_response`（140 行）是死代码，`request_response` 永远按纯 JSON 解析，而标准服务器默认回 `text/event-stream`。
- **scope**：stdio 服务器不受影响（已在 v0.11.0 验证可用）。HTTP 需等 `jcz2020/par#37` 修复后再复验；另有一条前置耦合是 `jcz2020/par#36`（`Http_timeout` 全局 clock 只在构造 provider 客户端时被设置，par-code 已在 create 前显式 `set_clock`）。
- **rollback**：上游修复后，用同一个 `MCPServer("fake-http")` + `streamable-http` 服务器跑通 `/mcp` 与一次工具调用，再把文档里的"仅 stdio"限制删掉。
## 2026-11-14 · 远程 skill 源：下载进缓存，本地永远优先

- **tag**：remote-skills-cache-and-precedence
- **before**：skill 只能来自 `./.par/skills/` 与 `~/.par/skills/`；路线上写的是"multi-source（远程 URL）"。
- **after**：config 新增 `skill_sources`（skill.md 的原始 URL 列表）。启动与 `/skills reload` 时下载 → 用与本地相同的 frontmatter 解析器校验 id → 原子写入 `~/.par/skills-remote/<id>/skill.md`，再作为第三种来源 `remote` 参与扫描。优先级 project > user > remote，下载永远压不过本地同名 skill。
- **reason**：把"能拉远程"和"能信远程"分开 —— 远程内容是不可信输入，所以只接受 markdown + frontmatter，id 必须匹配 `[a-z0-9-]` 且不撞内置命令/内置 skill，路径由 id 决定，下载无法写到缓存目录之外；单文件上限 256 KiB，超限/解析失败只报错不落盘，失败时保留旧缓存而不是删掉。
- **scope**：只做"取一份 skill.md"这一种形态；index/manifest、签名校验、私有源鉴权都不在本切片。网络上下文由 setup 注入（`Eio` 的 brand 参数放不进模块级 ref，按 SDK 自己的做法用 `Obj.repr` 存、用时 `Obj.obj` 取回）。
- **rollback**：把 `skill_sources` 清空即可；缓存目录可整个删除，不影响本地 skill。
## 2026-11-17 · SDK 0.17：热重载与 skill 原位替换，HTTP 仍缺 jsonrpc 字段

- **tag**：sdk-0.17-reload-and-skill-replace
- **before**：SDK 0.16.2 下改 `mcp_servers` 或 skill frontmatter 都要重启；HTTP MCP 传输不可用（#35/#37）。
- **after**：pin 升到 `v0.17.0-beta.20261117`。`/mcp reload` 走 `Runtime.reload_mcp_servers`（按 server_name 声明式对账，同名改 URL/command 立即生效）；`/skills reload` 检测到 frontmatter 漂移时走 `Runtime.replace_skill`，不再提示“重启后生效”。
- **reason**：上游 0.16.3 修好了 HTTP 传输的报文/SSE/chunked，0.17.0 补了 reload 与 replace 两个 API。实测 `/mcp reload` 输出 `reloaded: 1 server(s), 1 tool(s)`，`/skills reload` 输出 `frontmatter changed (description); binding replaced`。
- **scope**：**新增/移除服务器仍要重启** —— reload 只返回 descriptor，SDK 没有公开 MCP `tool_binding` 的取法，`update_agent_tools` 装不进去（`jcz2020/par#39`，`/mcp reload` 会把这条提示打出来）。**HTTP MCP 对严格服务器仍不可用** —— SDK 的 JSON-RPC 请求体缺 `"jsonrpc":"2.0"`，官方 Python server 直接 400；我用 curl 复现了“缺字段 400 / 有字段 200”，并从 `mcp_types.ml:337` 的 `request_to_yojson` 确认只发 id/method/params（`jcz2020/par#38`）。
- **rollback**：pin 退回 `v0.16.2-beta.20261114` 并回滚两处调用即可；`/mcp reload` 与 `/skills reload` 的旧行为（提示重启）仍在注释里可恢复。


## 2026-11-17 · SDK 0.17.1：#38/#39 闭环，MCP 热重载完整

- **tag**：sdk-0.17.1-mcp-reload-complete
- **before**：0.17.0 时 `/mcp reload` 只能改同名服务器的 URL/命令，新增服务器仍要重启（缺 binding 访问器），HTTP MCP 对严格服务器 400（缺 `jsonrpc` 字段）。
- **after**：pin 升到 `v0.17.1-beta.20261117`。`/mcp reload` 现在把 `Runtime.mcp_tool_bindings` 过滤出新增工具，用 `update_agent_tools ~add ~remove` 装到“本来持有 MCP 工具”的 agent 与主 agent `par` 上。
- **reason**：上游 0.17.1 补了 `jsonrpc` 成员（解析器也变严格）并公开 `mcp_tool_bindings`。真机验证：会话启动时 `mcp_servers` 为空，改配置后 `/mcp reload` 输出 `reloaded: 1 server(s), 1 tool(s); agents updated: par`，下一轮模型直接调用成功，终端有 `→ echo_http ✓ (17.5ms)` 工具行、返回值 `http-echo: http-ok`。
- **scope**：只更新持有 MCP 工具的 agent（`explore` 与 max-mode 候选仍无 MCP 工具，保持只读）；工具名冲突仍由 SDK 报 `Invalid_input`。`Http_timeout.set_clock` 那行保留 —— 0.17 的 `Http_timeout` 虽标为 superseded，但设置它无副作用，等确认无用再删。
- **rollback**：pin 退回 `v0.17.0-beta.20261117` 并恢复 `/mcp reload` 的“提示重启”分支。


## 2026-11-17 · 砍掉 v0.12 的 LSP，资源转向 v0.13 安全可回滚

- **tag**：drop-lsp-from-roadmap
- **before**：路线图 v0.12 写着 code intelligence（LSP 诊断/跳转/引用 + lsp 工具），并已有一版 WIP 实现（分支 `feat/v0.12.0-lsp`，`66a5d34`）。
- **after**：v0.12 从路线图撤下（标记 dropped），不再投入；分支从远端删除，本地保留作参考；下一个要做的方向改为 v0.13 的权限规则 + 文件快照/撤销，版本编号不变。
- **reason**：收益与成本倒挂。① 诊断：agent 本来就会跑构建和测试，拿到的是权威错误，LSP 诊断反而可能与真实构建不一致；② 跳转/引用：`find`/`grep` + 读文件已覆盖绝大多数场景，剩下那点收益要用户按语言配服务器；③ 补全对 agent 无用（那是给人的）。成本却是长期的：每个语言一个服务器、版本不匹配就出怪问题 —— 本次实测连续踩到多行响应头、诊断 uri 位置、进程退出卡死三个坑，且必须装真服务器才能发现。主流 agent（Claude Code、Codex 一类）同样不走 LSP。
- **scope**：不发布任何 LSP 能力；`lsp_servers` 配置与 `lsp` 工具随分支一起搁置，main 上不存在。以后若要重做，先解决退出路径（独立 switch 或带超时的读）。
- **rollback**：本地分支 `feat/v0.12.0-lsp` 与 `docs/DECISIONS.md` 本条记录即可恢复；路线图把 v0.12 行改回即可重新排期。


## 2026-11-17 · v0.13 W1：用户自定义权限规则（allow / ask / deny）

- **tag**：permission-rules-first-match
- **before**：只有 bash 有一套写死的安全命令白名单 + 启发式审批，用户无法表达“这类命令一律禁止/一律放行”；其它工具没有任何拦截点。
- **after**：`~/.par/permissions.json` 与 `./.par/permissions.json` 的 `rules` 列表按顺序匹配，**第一条命中的规则生效**；`tool` 支持 `*`，`match` 是“关键参数”的大小写不敏感子串（bash 取命令、文件工具取路径），省略则匹配所有调用。`deny` 通过 tool_call_hook 对所有工具生效；bash 的 `allow`（免询问）与 `ask`（照旧询问）在审批决策里处理。用户级规则先于项目级读入，所以运维的 deny 压过仓库的 allow。
- **reason**：把“能做什么”从程序里写死的启发式，变成用户可读、可版本化、可审计的配置；也让危险模式（`rm -rf`、`git push`）能提前一刀切，而不是靠每次人工点确认。
- **scope**：只做静态规则，不做“本次会话临时允许”之外的持久化授权；快照/撤销（W2）尚未开始。规则文件缺失或格式错误时按“无规则”处理，不阻断启动。
- **rollback**：删掉两个 `permissions.json` 即回到纯启发式审批；代码侧删除 `par_code_permissions.ml` 与 setup 里的两处注册即可。


## 2026-11-17 · v0.13 W2：整仓快照与 /undo（影子 git 仓库）

- **tag**：workspace-snapshots-shadow-git
- **before**：只有会话级的 checkpoint（对话摘要），文件本身没有回退能力；bash 删掉或改写文件后无法恢复。
- **after**：每轮用户输入前，把整个工作区提交进 `.par/snapshot.git`（裸仓库 + 显式 work-tree，不碰项目自己的 `.git`）。`/undo [n]` 恢复到更早的快照，`/snapshots` 列出最近 10 条；恢复前先把“当前状态”也存一条，所以撤销本身可以再撤销。被忽略的路径（`.par/`、`_build/`、`node_modules/` 等）不参与。`snapshot_enabled` 可关闭。
- **reason**：按文件备份覆盖不了 shell 命令的副作用（删文件、批量改名、构建脚本改写），而整仓快照天然覆盖；选 git 是因为它已经处理了内容寻址、忽略规则与恢复语义，不用自己写一套存储。
- **scope**：只看工作区，不含被 `.gitignore` 排除的路径与 `.par/` 自身；大仓库的首轮快照会慢一些（受 git 自身性能约束）；不替代用户的版本控制，快照仓库只在本机 `.par/` 下。
- **rollback**：删掉 `.par/snapshot.git` 并设 `snapshot_enabled: false`；代码侧移除 `par_code_snapshot.ml` 与 REPL 的两处调用即可。


## 2026-11-17 · v0.10.1：七阶段 compose 内置进二进制 + spec 由命令行给

- **tag**：builtin-compose-seven
- **before**：v0.10.0 只发了三段式（plan → 提议改动 → 评审，全只读），七阶段（execute/review/tdd/debug/verify/merge）一直是承诺未兑现；示例流程也只存在于仓库的 `examples/flows/`，装到别处的二进制用不了。
- **after**：`compose-seven` 作为**内置流程**编译进二进制（`Par_code_flow.builtin_source`），无文件也能 `/flow run compose-seven`；文件同 id 仍然优先，方便按项目改写。`/flow run <id> <spec…>` 把 id 之后的词覆盖到 `spec` 变量，用户不必编辑 JSON。七个阶段里 5 个用 `par`（可写），plan/review 用只读 `explore`。
- **reason**：示例目录随二进制分发不了，内置才谈得上“开箱可用”；而写死 spec 的流程没法用，所以把 spec 提升成命令参数。
- **scope**：流程仍是**同步执行**（REPL 输入是阻塞的 C 调用），跑起来会占住提示符，靠 `[flow] still running` 报活；merge 阶段只产出提交信息，**不自动提交**（沿用“未经用户要求不提交”的规矩）。
- **rollback**：删除 `builtin_source` 与 REPL 的 spec 解析即可回到 v0.10.0 的三段式；文件形式的七阶段仍可用。


## 2026-11-17 · v0.14 W1：审批提示改成带理由的三行块

- **tag**：approval-prompt-block
- **before**：`⚠ bash: <cmd> [y/a/N]` 一行挤完，看不出为什么问、`a` 到底授权了什么范围。
- **after**：三行块——命令、原因（策略要求/在项目外/触及敏感路径）、每个键的含义，`a` 会显示将要写入的放行模式（`<首词> *`）。`permission_lines` 是纯函数（单测覆盖），`prompt_read` 抽出来让调用方先渲染再读入。
- **reason**：审批是唯一的人机安全边界，含糊的提示会训练用户“无脑按 y”。把原因和授权范围写清楚，才谈得上安全。
- **scope**：只改 bash 审批的呈现；`allow` 规则与 `always` 模式的持久化语义不变。文件工具目前不询问，故不涉及。
- **rollback**：恢复 setup 里旧的 `prompt_confirm` 一行式消息即可；`permission_lines` 可保留或删除。


## 2026-11-17 · v0.14 技术选型：nottui，不自研、不翻译

- **tag**：v0.14-tui-nottui
- **before**：终端是行式的（linenoise 输入 + 直写 stdout），没有全屏、状态栏、弹窗布局；评估过自研屏幕层（约 600–1000 行）与翻译 bubbletea/ratatui。
- **after**：采用 `notty-community 0.2.4` + `nottui 0.5` + `lwd 0.5`（OCaml 5.4 实测安装成功），只写 par-code 应用层（约 300–500 行）。计划冻结在 `docs/v0.14.0-ROADMAP.md`，分 S0–S4 五段，每段有验收标准与回滚点。
- **reason**：原版 `notty` 要求 `ocaml < 4.14` 装不上，`lambda-term` 绑 Lwt 与 Eio 冲突 —— 但社区分叉 `notty-community` 支持 OCaml 5，且 nottui 已提供整帧绘制、按键解析、resize 事件和 `Term.fds`。自研等于重做这些基础设施并长期维护 terminfo/宽度/粘贴；翻译 bubbletea 则是 3000+ 行重写且要迁就 Elm 架构。opencode 的精细度来自 Bubble Tea + Lipgloss，nottui 在 OCaml 里承担同一角色。
- **scope**：第一版不做语法高亮引擎（先用 ANSI 着色代码块/差异）、不做图片协议、不做 Windows；8 条手感清单是唯一验收口径。
- **rollback**：配置 `ui = "tui" | "line"` 默认 line；v0.13.0 tag 为基线；每阶段独立 revert。


## 2026-11-17 · v0.14 收尾范围：i18n 推迟，界面先做能用的

- **tag**：v0.14-scope-i18n-deferred
- **before**：路线图 v0.14 写的是「rich TUI（streaming render、inline permission prompts、i18n）」。
- **after**：全屏、状态栏、模态审批、滚动、粘贴都已落地；**i18n 不在 v0.14 交付**，推迟到 v1.0 之后，等界面文案稳定再抽字符串表。
- **reason**：现在的用户界面文案是英文、用户是中文读者 —— 但 i18n 要求把所有面向用户的字符串抽出、维护两份、并给测试加语言维度，工作量与「让终端好用」不是一回事。先把界面形态定下来，避免翻译两遍。
- **scope**：CLI 输出、状态栏、弹窗全部仍为英文；文档与决策记录保持中文。
- **rollback**：随时可开展 i18n，不影响现有结构（文案集中在 ui 模块与少量 REPL 分支里）。


## 2026-11-17 · v0.14 修复：流式回答改走屏幕通道（ANSI 桥）

- **tag**：v0.14-stream-into-frame
- **before**：流式 markdown 渲染器把 ANSI 字符串直接 `output_string` 到 stdout。全屏模式下终端归 Notty 帧所有，下一帧重绘就把回答盖掉 —— 真实回合结束时转写区是空的，而数据库里回复完整、token 也照常累计。
- **after**：`Par_code_ui.emit_markdown` 在装有 sink 时把 ANSI 文本经 `Par_code_ui.of_ansi` 转成 image 交给屏幕，行模式仍写 stdout。`of_ansi` 覆盖 markdown 渲染器实际用到的 SGR 子集（bold/dim/italic/underline/reverse，8/256/RGB 前后景），其余转义丢弃。新增两个单测：样式映射、流式文本确到 sink。
- **reason**：回答是编码 agent 的主输出，看不见等于功能不可用；此前 QA 该行的验收口径只写“不崩溃”，所以没暴露。
- **scope**：只改输出通路；markdown 渲染器、行模式输出、弹窗与工具行渲染都不变。
- **rollback**：把 `flush_markdown` / `flush_pending_line` / `render_llm_chunk` 改回直接 `output_string backend.out` 即可。

## 2026-11-17 · v0.14 发版：全屏界面先不翻默认

- **tag**：v0.14-default-ui-line
- **before**：冻结的路线图写「S4 验收通过后才翻转默认」，8 条手感清单在本轮已全部实测通过（全屏稳定、状态栏、滚动、弹窗、中文对齐、不闪、粘贴、resize 与滚轮）。
- **after**：v0.14.0 仍以 `ui = "line"` 为默认，`ui = "tui"` 显式开启。
- **reason**：全屏只在 proot Ubuntu 的 tmux 里验过，手机 Termux 的真实终端、以及不同 TERM（tmux-256color → xterm/linux）下的行为没有证据；默认值一旦翻转，所有用户从第一屏起就踩未知风险。先把 TUI 作为可选项发出去，收一轮真实使用反馈再翻。
- **scope**：只影响默认值，不影响功能；非 TTY 强制 line 的行为不变。翻默认需要新的决策记录。
- **rollback**：改 `par_code_config.ml` 的 `ui` 默认值为 `"tui"` 即可（或 `par config set ui tui` 让单机提前用上）。

## 2026-11-18 · 上游缺陷：bash 工具的整数 `timeout` 直接让处理器崩溃

- **tag**：par-bash-int-timeout-crash
- **before**：模型按 schema 的 `"type": "number"` 传 `{"argv":[...],"timeout":30}` 时，PAR 的 bash handler 在 `lib/core/runtime.ml:595`（以及 `lib/tools/builtin_tools.ml:1474`）用 `Yojson.Safe.Util.to_float_option` 读 `timeout`；JSON 只有一个 number 类型，Yojson 的实现只接受 `Float`/`Null`，遇到 `Int` 抛 `Type_error("Expected float or null, got int")`，整个工具调用变成 `Tool handler crashed: ...`，命令根本没执行。
- **after**：par-code 侧不改 SDK（遵守项目规则），以本项目身份在 `jcz2020/par` 开 issue，等上游修好后跟版验证。
- **reason**：这是 SDK 的 JSON 数字处理缺陷，不是模型用法错误；在 par-code 侧拦截或改写参数会把问题藏起来。
- **scope**：只影响带整数 `timeout` 的 bash 调用；不带 timeout 时默认 30s，长命令（如 `dune runtest`）会超时。
- **rollback**：无（未改代码）。

## 2026-11-18 · 上游缺陷：bash 黑名单把命令替换当注入拦掉，但工具根本不走 shell

- **tag**：par-bash-subst-false-positive
- **before**：`Bash_blacklist` 的 `dollar-paren`（`\$\(.*\)`）与 `backtick-subst` 会拒绝任何含 `$(...)` 或反引号的 argv，例如 `ps -p $(pgrep x)`、`eval $(opam env)`；而 bash 工具是 `Exec { argv; ... }` 直接执行 argv（`runtime.ml`），不经过 shell，参数里的 `$(...)` 只是字面文本，永远不会被求值。
- **after**：同样只报上游，在 `jcz2020/par` 开 issue，建议把注入类规则限定在真正经过 shell 的执行路径，或至少收窄到 argv0 为 `sh`/`bash` 的情况。
- **reason**：这条规则在直接执行模型下是纯误杀，却让日常开发命令（进程查询、环境初始化）大批被拒，模型只能反复重试，bash 失败率因此很高。
- **scope**：影响所有使用 Coder 策略的 bash 调用；par-code 侧缓解手段只有提示词（已在每轮 appendix 说明 argv 无 shell）。
- **rollback**：无（未改代码）。

## 2026-11-18 · 全屏界面改为默认（v0.14.2）

- **tag**：v0.14-default-ui-tui
- **before**：v0.14.0 发布时 `ui` 默认 `"line"`（决策 `v0.14-default-ui-line`），理由是 TUI 只在 proot 的 tmux 里验过。
- **after**：默认改为 `"tui"`；非 TTY（管道、CI、重定向）仍强制走 `"line"`，`par config set ui line` 可随时退回。
- **reason**：用户在真实手机上连续使用后明确要求全屏做默认——行式界面本来就是权宜之计，v0.14.1 修完输入回显、换行、markdown、鼠标拆包之后，全屏已经覆盖日常使用。
- **scope**：只改默认值；显式写了 `"ui": "line"` 的既有配置保持不动。
- **rollback**：把 `par_code_config.ml` 的默认值改回 `"line"`，或用户侧 `par config set ui line`。

## 2026-11-18 · 删掉行式界面（v0.15.0）

- **tag**：v0.15-remove-line-ui
- **before**：`ui` 在 `"line"` 与 `"tui"` 之间切换，行式界面由 linenoise 提供输入、`/dev/tty` 提供弹窗回退；两套界面各自维护历史、补全与重绘。
- **after**：行式界面整体删除——REPL 只在全屏里运行，非 TTY 直接报错并提示用 `par ask`；`ui` 配置字段、`linenoise` 依赖、REPL 的历史/补全回调、行模式的 `/dev/tty` 弹窗回退一并移除；`Par_code_ui.read_line` 保留为 CLI 向导的 stdin 问答。
- **reason**：用户判定行式界面只是权宜之计。保留第二套界面的成本是双份输入/渲染路径与双份回归面（v0.14.0 的三处缺陷都出在这条分支上），收益只剩“非 TTY 也能聊”，而 `par ask` 已经覆盖一次性调用。
- **scope**：非 TTY 运行 `par` 不再降级为行式界面，而是走单次问答（stdin 即问题、输出纯文本，空 stdin 才报错），所以 `echo "…" | par` 这类脚本仍可用；破坏性变更主要在配置字段与界面本身，故走 minor。
- **rollback**：回退到 v0.14.1 tag；代码侧恢复 `run` 里的 `screen = None` 分支与 `linenoise` 依赖即可。

## 2026-11-22 · 工具行摘要解析运行时给出的 JSON 预览（v0.15.5）

- **tag**：v0.15.5-tool-summary-json
- **before**：`par_code_tool_summary` 把 `Tool_completed.result_preview` 当纯文本：数行数、截首行。但这个字段是 `Yojson.Safe.to_string output`，换行是转义的两字符 `\n`，于是 `read` 永远显示 `1 lines`，`bash` / `write` 把 `{"stdout":…}` 原样当摘要；单测喂的是纯文本，测的是一条生产里不存在的路径。
- **after**：先解析 JSON——字符串取全文、列表按行拼接、对象按 content / stdout / stderr / text / output / message / result 取；`read` 报真实行数（单数 `1 line`）、`grep` / `find` / `ls` 报条目数、`bash` 报非零退出码与首行输出、`apply_patch` 报 `N files · +X/-Y`。preview 超 500 字节会被引擎截断并追加 `... (N bytes total)`，此时改为手工提取字符串字段，计数标成 `8+ lines`，不把截断值冒充全量。
- **reason**：工具行是用户判断「刚才干了什么」的唯一入口；错误数字比没有数字更糟。旧的 15 条单测全绿，只说明实现与测试同错。
- **scope**：只改摘要格式化，不改工具事件、参数缓存或折叠逻辑；截断标记依赖引擎现有文案，引擎改变措辞时退化为普通计数。
- **rollback**：revert 该文件与 `test_par_code_tool_summary.ml`，工具行回到「1 lines」。

## 2026-11-22 · 转写区按词折行、列表悬挂缩进（v0.15.5）

- **tag**：v0.15.5-word-wrap
- **before**：`wrap_runs` 按码点硬折：英文单词从中间断开、列表续行回到最左侧、中文的句号逗号可能落在行首；`1. **粗体**：…` 这种多 run 行还会丢掉标记后的空格。
- **after**：按空白切 token 折行——拉丁词放不下就整体移到下一行，CJK 开头的 run 或整行放不下的 token 就地填满当前行，关闭标点（`。，、；：！？）】》」` 与 ASCII `,.;:!?)]}%`）不落行首（把前一字符一起推到下一行），列表续行按标记宽度悬挂缩进；行尾空白在折行时裁掉。
- **reason**：折行是每屏都看到的东西，断词与错位直接影响可读性；这些规则正是终端里成熟编码工具的默认行为。
- **scope**：只改显示层折行；markdown 渲染器、转写条目缓存与 60 行截断不变（仍按当前列宽重算）。
- **rollback**：revert `par_code_screen.ml` 的 `wrap_runs` 及其单测，回到逐码点折行。

## 2026-11-22 · 转写区选中复制（v0.15.6）

- **tag**：v0.15.6-selection-copy
- **before**：鼠标只用于滚动；手机上看着一段回答想复制，没有任何办法。
- **after**：转写区按「绝对行号 + 显示列」记录选区，绘制时把选中字符改成反色；`Shift+拖拽` 或 `Ctrl-X` 选择模式（手机没有 Shift）拖拽选字，松开即复制。剪贴板统一走 OSC 52（base64，由终端模拟器自己落到系统剪贴板；Termux 支持这一序列）。复制后追加一行 `✓ copied N characters`，字符数按码点而非字节。普通拖拽仍是滚动（按需验证过 `↑N`）。
- **reason**：全部是显示层工作：转写条目已缓存折行后的 runs（v0.15.4 重排），选区只需在绘制前对 runs 改样式，不需要终端层面的选择支持。
- **scope**：只覆盖转写区；输入行与弹窗内的选择仍交给终端自身。OSC 52 是否生效取决于终端，无法确认时只能给提示。
- **rollback**：删掉 `par_code_selection` / `par_code_clipboard` 与鼠标选区分支，滚动恢复到只认 drag。

## 2026-11-22 · 回合中排队投递（v0.15.6）

- **tag**：v0.15.6-queued-prompts
- **before**：回合运行时输入行被冻结，只能 Esc 打断；想补一句得整轮重来。
- **after**：运行中输入行保持可编辑，Enter 把消息放进屏幕自己的排队区（转写区回显，composer 上方 dock 显示最多两条预览与 Ctrl-U 撤回）；每个工具事件把排队消息交给 `Runtime.steer`，引擎在下一轮循环开头并入对话；回合结束仍有剩余时由 REPL 取出发起 follow-up 回合。`Ctrl-U` 在输入为空时撤回最新一条排队消息，被撤回的不再投递。
- **reason**：opencode 的排队消息可以查看与撤销，而 SDK 的 steering 队列没有“撤回”入口；把待发消息先留在屏幕，才能在交给运行时之前真正撤销。工具事件是天然的投递点：引擎在每一步开头 drain，不需要修改 SDK。
- **scope**：只影响回合运行期的输入路由；空输入 Esc 仍是中断，Ctrl-C 行为不变。弹窗打开时键盘属于弹窗。
- **rollback**：去掉 `queued` 字段、dock 与投递逻辑，运行期按键恢复为只认 Esc/滚动。

## 2026-11-22 · 改文件前的 diff 审批（v0.15.6）

- **tag**：v0.15.6-edit-approval
- **before**：`write` / `edit` / `apply_patch` 直接执行，工作区快照只能事后回滚；模型改了什么，用户在执行前看不到。
- **after**：新增工具钩子（在权限 deny 规则之后），在处理器执行前拿到完整入参：`write` 对比现有内容与 `content`，`edit` 在内存里按 `{old,new}` 套用后对比，`apply_patch` 直接展示 patch；弹窗以红删绿增的 unified diff（上下文 3 行、超长折叠）询问 `y 允许一次 / a 本次会话允许 / n 拒绝`，拒绝返回 `Block`，工具结果是 `Permission_denied`。新配置 `edit_approval`（默认 `ask`，可选 `auto_project` / `always`）与 `bash_approval` 对齐。
- **reason**：`Hook.tool_call_context` 带 `input : Yojson.Safe.t` 且钩子在执行前运行（`lib/core/hook.ml:11-18`、`lib/core/engine.ml:1111`），所以这是纯宿主侧能力，不改 SDK。
- **scope**：只覆盖内置写文件工具；MCP 或将来的自定义写工具不在内。工作区外路径本来就由工具拒绝，`auto_project` 因此等同于放行。没有 TUI 的入口（`par ask`、管道）无法弹窗，直接放行以保持旧行为。
- **rollback**：`par config set edit_approval always` 即恢复现状；代码侧删掉该钩子。

## 2026-11-22 · `par -c` 不带参数继续最近会话（v0.15.7）

- **tag**：cli-continue-bare
- **before**：`-c/--continue` 必须跟一个 SESSION 参数，裸 `par -c` 直接报 `option '-c' needs an argument`；只有 `-r/--resume` 能继续最近会话。而且恢复最近会话时只载入了历史消息，没沿用它的 session id（实测 `/session` 显示新 id），后续内容会写成一个新会话。
- **after**：`-c` 的参数改成可选（不带值 = 最近会话，`-c SESSION` 语义不变），无参数时与 `-r` 等价；`Resume_most_recent` 恢复时调用 `Runtime.set_session_id`，后续回合追加到同一会话。真实验证：`par -c` 启动后 `/session` 显示恢复的 id，聊一轮后该会话从 5 条消息变为 7 条。
- **reason**：用户按其他 agent CLI 的习惯使用 `par -c`；且 `-r`/裸 `-c` 都语义上叫“继续”，却把后续内容写进新 id，会让会话列表越用越碎。
- **scope**：只改 CLI 参数可选性、决策函数与会话 id 继承；无 tty 时 `par -c` 仍走单次问答（没有可恢复的交互上下文）。
- **rollback**：把 `continue_id_opt` 还原为必选 `some string`，并移除 `set_session_id` 调用。

## 2026-11-22 · 守卫只把「同一调用重复」算作连击（v0.15.7）

- **tag**：v0.15.7-action-streak-fingerprint
- **before**：`action streak` 把所有既不是 bash/edit、也不带读类动词的工具都归为 `other`，于是「测试全部可用工具」这种一轮里依次调用 echo、get_time、calculator、generate_uuid… 的正常行为会在第 4 个工具时报 `Action streak signal`，第 8 个强制评审（真机截图复现）。
- **after**：连击键改成「工具名 + 入参 JSON」：只有同一个调用以相同参数再次出现才累加，换工具或换参数都从 1 重新计数；读类工具仍清零，bash 与编辑工具仍豁免。
- **reason**：守卫要抓的是「重复做同一件没用的事」，不是「工具种类多」；按调用指纹判定同时保留了真正卡死时的 4/8/12 三级信号。
- **scope**：只改 action streak 的计数键与提示文案；`bash_retry`、`edit_repeat` 的判定不变。
- **rollback**：把 action_action 分支还原为按 `kind` 计数（`other` 共用计数）。

## 2026-11-22 · Esc 能打断不说话的模型请求（v0.15.7）

- **tag**：v0.15.7-forced-cancel
- **before**：取消令牌只是一个原子标志（SDK `cancellation.ml`），provider 在一段时间内一个字节都不发时没有任何代码去读这个标志，所以 Esc / Ctrl-C 要等 socket 自己返回才生效。用本地「收下请求但永不回包」的服务复现：35 秒内按 Esc、Ctrl-C 都无效。真机截图里的 317s 就是同一个形态：请求发出去后卡住，界面一直显示 `esc interrupt`。
- **after**：交互回合把 `Runtime.invoke` 与「取消标志」赛跑（`Eio.Fiber.first`）：标志一置位就取消 invoke 所在的 Eio fiber，阻塞中的网络读会立刻抛取消，界面回到空闲并显示 `⊘ [cancelled by user]`。非用户取消（令牌路径）仍走引擎自己的 `Error (Cancelled, recovered_conv)`；强制取消没有引擎恢复的会话，因此不保存、不新建空会话。
- **reason**：用户要的是「按 Esc 能停下来」，而不是「等 provider 超时后停下来」；Eio 取消能中断阻塞读，是 SDK 标志之外唯一真正生效的机制。
- **scope**：只覆盖 REPL 的单个 invoke（含 max-mode 回退到单次的情况）；max-mode 候选并行、后台 judge/checkpoint 仍只靠令牌。弹窗里的 Esc 仍是「拒绝本次工具」，不是取消回合。
- **rollback**：去掉 `single` 里的 `Eio.Fiber.first` 包装，回到只传取消令牌。

## 2026-11-22 · 单个工具结果上限 32K 字符（v0.15.7）

- **tag**：v0.15.7-tool-result-cap
- **before**：工具结果原样进入会话。`grep` 会把一整行（可能是压缩文件/二进制内容）作为一条结果返回，真机会话因此长到 649 MB；上下文估算 1.36 亿 token，压缩器只能丢掉整条消息、对单条巨消息无能为力，每次请求都要先序列化巨量 JSON，于是 provider 断开、界面卡死。
- **after**：宿主注册每个工具时套一层 `Par_code_payload.cap_handler_result`：单个结果为字符串时截到 32K 字符、列表保留能放下的项并补 `truncated` 标记、结构化结果逐字段截断，同时去掉 NUL 等控制字符；载入/保存会话时 `sanitize` 也对 Tool 消息做同样上限，旧的大会话重启后会被收敛。实测同一轮里 grep 与 read 的工具消息分别为 32,752 / 32,751 字符，持久化检查点总共 88 KB。
- **reason**：问题不在“压缩策略不够强”，而在单条工具结果没有上限；不设上限，任何压缩都只能丢整条消息，且请求体本身就会把宿主卡住。
- **scope**：只覆盖宿主注册的工具（内置、memory、plan、git）；MCP 工具由 SDK 自己注册，仍需上游加同样的结果上限。32K 是字符数，不是 token；读大文件仍可能被截断，模型应改用多次读取/计数命令。
- **rollback**：去掉 `capped_handler` 包装与 `sanitize` 里的 Tool 截断。

## 2026-11-22 · PAR 缺陷：静默请求无法取消、工具结果无上限

- **tag**：par-defect-cancel-and-result-cap
- **before**：SDK 0.16.1 里两处缺陷：`lib/core/cancellation.ml:21` 的 `request_cancel` 只写原子标志；`lib/core/engine.ml:219` 只在收到流式分片时检查标志，`lib/providers/openai_provider.ml` 的读循环不等数据时没有轮询，所以 provider 一个字节都不发时取消永远不生效。另外 `lib/tools/builtin_tools.ml` 的 `grep` 返回整行、不设上限也不跳过二进制，`lib/core/context_manager.mli` 的 `truncate_conversation` 只能整条丢消息；实测一条工具结果让会话长到 649 MB，上下文估算 136,793,636 token，压缩后只减了 124，请求反复被 provider 断开。
- **after**：以本项目身份在 `jcz2020/par` 开 issue #44 报告（不在 PAR 仓库改代码）；par-code 侧只做宿主能做的缓解：Esc 用 Eio 强制取消 invoke、宿主注册的工具结果封顶 32K。MCP 工具结果与 turn 内请求体仍由 SDK 控制，等上游修复。
- **reason**：两个问题都在 SDK 层：宿主无法用令牌打断阻塞读，也无法给 SDK 自己注册的 MCP 工具结果加帽；继续在宿主加替代实现只会掩盖缺陷。
- **scope**：只记录与报告，不修改 `/root/dev/PAR` 或任何 PAR 产物。
- **rollback**：无代码变更；关闭 issue 即可。

## 2026-11-22 · 工具结果落盘与 MCP 统一包装（v0.15.7）

- **tag**：v0.15.7-result-spill-mcp
- **before**：宿主只给内置工具结果封顶，MCP 工具由 SDK 注册、未经过包装；超限结果直接截掉，模型看不到被截掉的部分，只能重跑命令。MCP 工具还只在 `/mcp reload` 时才挂到主 agent。
- **after**：新增 `tool_output_chars`（默认 32K）与 `tool_output_retention_days`（默认 7 天）配置；超限结果原子写入 `.par/tool-results/`（0600），对话里返回预览 + 文件路径，模型可用 `read` 分段读；启动与每次落盘清理旧文件。启动时把 `mcp_tool_bindings` 包一层并挂到主 agent，`/mcp reload` 复用同一 helper。修复了嵌套 JSON（MCP 的 `{"content":[{"text":…}]}`）只给外层截断、内部大字符串仍打进会话的缺陷。
- **reason**：行业做法是统一入口封顶、超限内容落盘可恢复；只在每个工具旁打补丁会漏掉 MCP。
- **scope**：只覆盖宿主注册和 MCP 工具；引擎内部请求体仍受上游 #44 控制。落盘文件可能含敏感内容，依赖 0600 + `.par/` 忽略 + 保留期。
- **rollback**：`tool_output_chars` 调到 1000000 关闭截断；删除 `wrap_mcp_bindings` 与启动挂载。

## 2026-11-22 · 强制取消前快照检查点（v0.15.7）

- **tag**：v0.15.7-cancel-snapshot
- **before**：强制取消拿不到引擎返回的会话；取消完成后引擎已删掉 durable 检查点，事后读取只能拿到空或回合前的会话，已完成的工具结果丢失。
- **after**：invoke 传宿主生成的 `invoke_id`；取消标志置位时，在 `Eio.Fiber.first` 取消 invoke **之前**读取 `load_invoke_checkpoint_fn` 并保存到内存；恢复时优先用这份快照，没有检查点则保留用户消息。会话为空时不保存。
- **reason**：检查点的生命周期与取消清理冲突；提前一拍读是唯一能保住已完成工具结果的位置。
- **scope**：只覆盖主回合的强制取消；检查点只到最后一个完成的工具批次，正在执行的工具仍可能已产生副作用。
- **rollback**：去掉 `~invoke_id` 与快照逻辑，回到只保存回合前会话。

## 2026-11-22 · 弹窗按键语义与状态栏（v0.15.7）

- **tag**：v0.15.7-modal-keys
- **before**：弹窗打开时状态栏仍写 `esc interrupt`，但 Esc 实际只拒绝当前工具；Ctrl-C 在弹窗里被忽略，要取消整轮得先关弹窗再按。
- **after**：状态栏按 `modal` 状态切换：弹窗内 `esc deny · ctrl-c cancel`，无弹窗运行中 `esc interrupt`；Ctrl-C 在弹窗内拒绝当前工具并置 `cancel_request`，ticker 消费后取消回合。
- **reason**：提示与实际行为必须一致；两段式（Esc 拒绝一步、Ctrl-C 取消整轮）是成熟工具的共同语义。
- **scope**：只改状态栏提示与弹窗按键；bash/edit 审批策略不变。
- **rollback**：恢复旧提示与 modal 键分支，保留 `cancel_request` 字段不消费。

## 2026-11-22 · 取消覆盖 max-mode、/distill 与 /flow（v0.15.7）

- **tag**：v0.15.7-cancel-coverage
- **before**：只有主回合与 max-mode 之外的 invoke 靠 token 标志，静默时不生效；`/distill`、`/flow run` 在空闲期阻塞，没有按键读取器，Esc 根本到不了它们。
- **after**：抽出 `with_interrupt`（取消标志与 fiber 赛跑）；max-mode 候选、`/distill`、`/flow run` 都套这一层，且命令执行期间用 `with_progress` 的 ticker 读键；Esc 置 `cancel_pending` 后取消对应 fiber。
- **reason**：用户看到的所有长运行都应当能被同一个键停掉，而不是只有回合内。
- **scope**：后台 checkpoint/extractor/judge 不接用户取消；flow 取消只停本地执行，远端 run 记录沿用现有状态。
- **rollback**：逐入口去掉 `with_progress`/`with_interrupt` 包装。

## 2026-11-22 · 升级 PAR 0.18：取消与结果上限交回 SDK（v0.15.7）

- **tag**：par-0.18-followup
- **before**：PAR 0.17.3 的取消只是原子标志，静默 provider 不响应；宿主用 `Eio.Fiber.first` 强制取消并在取消前快照检查点，bash 的 handler 由 `install_bash_tool` 在 per-call registry 重建，绕过宿主封顶。
- **after**：钉 `v0.18.0-beta.20261122`；`runtime_config.max_tool_result_chars` 接到 `tool_output_chars`（引擎在 registry 解析后封顶，bash/MCP 都覆盖）；删掉主回合、max-mode、`/distill` 的宿主强制取消与检查点快照，改用 SDK 的原生取消（`request_cancel` 现在会 shutdown socket）；`/flow run` 保留宿主 race，因为它没有取消 token；内置/MCP 的宿主包装与落盘保留（SDK 只截断，不落盘）。
- **reason**：宿主强杀会抢在 SDK 优雅取消之前，丢掉引擎恢复的半轮流式文本；上游已修，继续保留反而降低行为质量。
- **scope**：bash 现在受 SDK 32K 封顶但没有落盘；`/flow` 仍是宿主取消；MCP 结果由宿主落盘 + SDK 封顶双保险。
- **rollback**：把 `dune-project`/三处 pin 改回 0.17.3，恢复主回合的 race/snapshot（历史实现），并去掉 `max_tool_result_chars` 接线。

## 2026-11-23 · 接受 `par -v` 作为 `--version` 别名（未发布）

- **tag**：v-next-version-short-flag
- **before**：Cmdliner 只为 `Cmd.info ~version` 生成 `--version`；`par -v` 落到默认 term 解析，报 unknown option 并以非零退出。`is_chat_mode` 早已把 `-v` 当作非 chat 模式，入口却从未实现。
- **after**：`bin/main.ml` 的 `let ()` 在 `Cmd.eval cmd` 之前判断 `Sys.argv` 是否恰好为 `["par"; "-v"]`，是则打印 `Par_code_version.version_info` 并 exit 0；同时跳过启动更新检查。集成测试 `version_config_test.sh` 新增 `-v` 与"无配置也能用 `-v`"两条断言。
- **reason**：`-v` 是 `--version` 的通行简写（git、docker、rg 都接受），缺失时用户只看到 unknown option。走 argv 预判而不加 term flag，是因为默认 term 会先调 `Par_code_config.require_config`，没配 provider 的新机器上 `par -v` 会先报"未配置"。
- **scope**：只处理唯一参数形式的 `-v`；`par -v <其它参数>`、子命令上的 `--version` 仍由 Cmdliner 报错。`--version` 行为不变（仍由 Cmdliner 输出）。
- **rollback**：删掉 `is_version_alias` 及其在 `let ()` 里的分支，测试里删两条用例。

## 2026-11-23 · upgrade/update 分阶段进度与防呆判定（未发布）

- **tag**：v-next-upgrade-visible
- **before**：`par upgrade` / `par update` 从查到版本、下载整个包、校验、解压到替换二进制全程无输出，几十秒里只有光标在闪，用户以为卡住；已经是新版时仍会静默重下重装；本地构建比发行版新时会被静默降级；替换失败（如没有写权限）被归成 "Upgrade failed (download)"，指向错误方向。
- **after**：升级流程每个阶段向 stderr 打一行带 flush 的 `[info]`（current / checking latest / downloading 大小与每 2 MB 进度 / verifying checksum / extracting / installing）；`decide_upgrade` 纯函数决定 Already_current / Current_is_ahead / Newer_available / Downgrade 四种走向，同版本与"本地更新"直接返回 `Up_to_date` 不下载，降级只接受显式 `--to`；`perform_upgrade` 返回值改为 `[\`Upgraded | \`Up_to_date]`，新增 `Rename_failed` 错误分支并把提示指向二进制写权限；`--check` 先打印 "Checking latest release..."，`--uninstall` 先打印将删除的路径；单测补 `decide_upgrade` 五条断言。
- **reason**：长时间静默是"卡住"观感的唯一来源；升级是最不能猜的命令（会改写正在运行的二进制），必须每步可观测、可解释，并且默认不动比当前更本地的构建。
- **scope**：进度走 stderr，stdout 只留最终结果；下载进度按 2 MB 粒度（服务端没给 Content-Length 时只报累计字节）。版本查询本身仍无硬超时，只靠文案说明在等网络。
- **rollback**：删掉 `info` 调用、`decide_upgrade` 与 `Up_to_date`/`Rename_failed` 分支，恢复 `perform_upgrade` 返回 string 与旧错误映射。

## 2026-11-24 · 启动不再等 GitHub（v0.15.8）

- **tag**：v0.15.8-startup-cache-only
- **before**：`maybe_check_version` 在 `Cmd.eval` 之前同步请求 `releases/latest`；`fetch_latest_tag ~timeout:2.0` 的 timeout 参数从未生效，缓存过期时首帧被整段阻塞（proot/移动网络实测 0.86–8.6 秒）。提示还打到 stdout，随后被 notty 首帧整屏覆盖——用户既等了，也没看到。
- **after**：启动只读 `~/.par/.latest-cache.json`（`cached_update_notice`，零网络）；缓存缺失或超过 24h 时 fork 一个脱离子进程调 `fetch_latest_tag` 刷新缓存（下一次启动生效），父进程立即继续。提示字符串传给 `Par_code_repl.run ?update_notice`，写进 TUI 转写区。`is_chat_mode` 随旧路径一起删除。
- **reason**：分解实测显示启动成本几乎全在这一次网络请求上（runtime 构建 54–75ms，`--version` 37–42ms；`--check` 单次 2.6s）；提示在 TUI 里又看不见，等待等于白等。
- **scope**：只覆盖启动提示；`par upgrade --check` / `par upgrade` 仍同步联网（显式命令）。fork 依赖 POSIX；子进程不碰终端。首个缓存刷新在一代之内才生效（首启后第二次才会提示新版本）。
- **rollback**：`startup_update_notice` 改回同步 `fetch_latest_tag` + `render_notice`，恢复 `maybe_check_version`/`is_chat_mode`，`Par_code_repl.run` 去掉 `?update_notice`。

## 2026-11-25 · 启动/退出热路径只做局部工作（未发布）

- **tag**：unreleased-startup-exit-hot-path
- **before**：`Par_code_memory.create_conversations_fts` 每次启动都执行 `INSERT INTO conversations_fts(...) VALUES('rebuild')`，把 `conversations.messages_json` 全量重新分词；本机 649 MB 的会话让首帧固定多等约 10 秒（`sqlite3` 单独计时 rebuild = 10.3 s）。退出路径做两件重活：无条件 `save_conversation`（整段会话 JSON 重写，649 MB 实测 4.9 s）和同步 `maybe_extract`（一次 LLM 调用，实测 3–15 s）。
- **after**：FTS 重建只在 `conversations_fts` 表不存在时执行，之后由 `conv_ai/ad/au` 三个触发器增量维护。退出只在 `conv` 自上次保存后被替换过时保存（物理不等判定）；移除退出提取，`auto_extract` / `PAR_NO_AUTO_EXTRACT` 改接周期 checkpoint 的提取开关（`maybe_checkpoint ?extract`）。实测：首帧 10.0 s → 0.33–0.47 s；恢复 649 MB 会话 18.7 s → 0.41–0.47 s；退出 4.9 s / 3–15 s → 0.27–0.49 s。同机对照 pi 0.9 s / 0.6 s、opencode 1.4 s / 0.5 s。
- **reason**：启动和退出是每次都发生、用户直接感知的路径，只能做与数据量无关的局部工作；全量索引重建有现成增量替代（触发器），退出提取有现成替代（周期 checkpoint，v0.4.0 起就有）。DECISIONS 2026-07-06 接受退出提取是因为当时没有后台/周期提取，2026-07-11 已计划把它移出退出路径。
- **scope**：只动 `par_code_memory.create_conversations_fts`、`par_code_repl` 的保存/退出路径、`par_code_checkpoint.maybe_checkpoint`、`par_code_repl_io.maybe_extract`（删除）与 `par_code_screen` 的忙时回车分支。回合进行中的 `/exit` / `/quit` 现在等同“取消 + 退出”（同连按两次 Ctrl-C），不再是排队输入；其它斜杠命令仍排队。`/checkpoint` 仍 `~extract:false`；`par ask` 的单次路径不变；会话体量（649 MB 单行 / 650 MB 空闲页）未处理，压缩是后续独立项。
- **rollback**：`create_conversations_fts` 恢复无条件 rebuild；退出路径恢复 `save_conversation` + `maybe_extract`；`maybe_checkpoint` 的 `?extract` 与 `auto_extract` 接线一起回退。

## 2026-11-27 · 删除后回收磁盘空间（v0.16.0 未发布）

- **tag**：storage-reclaim-vacuum
- **before**：删除会话/记忆只把页放回 SQLite freelist，数据库文件不缩；被保留期删掉的 649 MB 会话仍让库占着约 650 MB 空闲页。
- **after**：新增 `par memory vacuum [--full]`。默认把库切到 `auto_vacuum=INCREMENTAL`（首次转换是一次全量重写）并释放空闲页，`--full` 直接 `VACUUM`；`memory prune` 删除后若库已是增量模式则顺手回收。回收结束后做 `wal_checkpoint(TRUNCATE)`，避免释放的页停在 `-wal` 里。合成库实测（210 MB、删掉 180 MB）：全量 146 ms、增量 308 ms，两者都缩到 21 MB 且 freelist 归零。
- **reason**：磁盘占用是用户直接感知的成本；会话存储格式（单行 JSON、每轮整段重写）属 SDK 的 `Sqlite_persistence`，而空闲页回收是纯数据库维护，宿主侧可以独立收口，不必等上游。
- **scope**：`par_code_memory.storage_stats` / `reclaim`、`prune_stale` 的回收联动、`bin/main.ml` 的 `memory vacuum` 子命令与 `cli_args` 的 `--full`；不改表结构、不在启动路径做 `VACUUM`、不做压缩编码。单行 JSON 的整段重写另报 PAR issue。
- **rollback**：删掉子命令与 prune 联动即可；`auto_vacuum=INCREMENTAL` 是库级持久设置，回滚无需改回（不改变数据）。

## 2026-11-27 · 会话保存每次整段重写（报 PAR #45）

- **tag**：upstream-save-conversation-full-rewrite
- **before**：PAR SDK `par__Sqlite_persistence.save_conversation`（`~/.opam/5.4.0/lib/par/`，0.18.0-beta.20261122）先用 `conversation_messages_to_json` 重新编码整段消息，再 `INSERT OR REPLACE` 整行；620 MB 会话实测单次保存约 4.9 s，且单行 JSON 让回收只能靠 VACUUM。
- **after**：本侧不改存储，以本项目身份在 jcz2020/par#45 报缺陷/需求（要增量持久化，如按轮追加或 metadata-only 更新），等上游发版后 par-code 再跟进验证；本侧只做删除后的空间回收（见 storage-reclaim-vacuum）。
- **reason**：项目定位是 PAR SDK 验证案例，在宿主侧另做一套增量存储会把 SDK 的限制盖住，抵消验证价值（STRATEGY §2）。紧迫性：中——不阻塞功能，但长会话每轮保存的代价随体量线性增长。
- **scope**：只报 issue（https://github.com/jcz2020/par/issues/45）；不改 PAR 仓库，不在 par-code 侧自建替代实现。
- **rollback**：不适用（无代码变更）。

## 2026-11-28 · 验证 PAR #45（v2 会话存储）与检索适配缺口

- **tag**：upstream-v2-conversation-store
- **before**：上游 `main`（5b33a70，未发版）把 `conversations.messages_json` 的整段重写改成 `conversation_messages` 每条消息一行、只写后缀；v2 行把 `messages_json` 存 `''`。而 par-code 的 `conversations_fts` 正索引这一列。
- **after**：本机把 `par` 钉到 5b33a70 验证：par-code 构建与全部套件通过；6.6 MB 会话追加保存 4–12 ms（tag 版 47–60 ms）；真实回合后 `messages_json` 长度 0、`conversation_messages` 5 行，`search-history` 对 v2 会话 0 命中。数据与三个问题已回到 #45（comment-7239472786）；验证后 pin 已恢复为 `git+https://github.com/jcz2020/par.git#v0.18.0-beta.20261122` 并重建。
- **reason**：项目定位是 PAR 验证案例，上游修复是否破坏宿主的 FTS 扩展必须实测。会话检索是 par-code 自己的扩展，适配 `conversation_messages` 属于本侧职责；但当前 tag 没有该表，不能先合入代码。
- **scope**：只做验证与计划（`docs/v0.16.0-STORAGE.md` 的「后续」节）；未改 PAR 仓库、未改 par-code 代码，pin 已恢复。
- **rollback**：不适用（无代码变更；pin 已回到 tag）。

## 2026-12-01 · 上游把会话检索收进 SDK（等发版后适配）

- **tag**：upstream-conversation-search-api
- **before**：上游 `5b33a70` 改成每条消息一行；`f98d8d6` 又把检索做进 SDK（`Runtime.search_conversation_history`、`reindex_conversation_search`、内置 `search_history` 工具），并明确 `conversation_messages` 是内部实现、不要自行索引；`Types.persistence_service` 同时新增两个必填字段。
- **after**：本机在 `f98d8d6` 下实测：par-code 因缺 `search_conversation_history_fn` / `reindex_conversation_search_fn` 编译失败（预期内的破坏性字段新增），已回报 #45（comment-7315720879）；pin 已恢复 tag 并重建，套件全绿。适配计划见 `docs/v0.16.0-STORAGE.md` 的「后续」节：补两字段、删私有 FTS 与触发器、CLI 改走 API、删自建 `search_history` 工具、调用一次 reindex。
- **reason**：检索从「宿主自己索引」变成 SDK 能力；继续维护私有索引会与上游重复，且再次被存储布局变化打穿。
- **scope**：计划与验证；未改 par-code 代码（当前 tag 下无法编译），未改 PAR 仓库。
- **rollback**：不适用（无代码变更）。

## 2026-12-01 · 会话检索交给 SDK（v0.17.0 未发布）

- **tag**：sdk-owned-conversation-search
- **before**：par-code 自建 `conversations_fts`（external content over `conversations.messages_json` + 三个触发器）并注册自己的 `search_history` 工具；PAR 0.18.1 起消息按行存储、`messages_json` 为空，这套索引对新会话失效。
- **after**：pin 到 `v0.18.1-beta.20261201`；`make_persistence_service` 补 `search_conversation_history_fn` / `reindex_conversation_search_fn`；删除自建 FTS、三个触发器、`Par_code_memory.search_history` 与宿主 `search_history` 工具；`par memory search-history` 改走 `Sqlite_persistence.search_conversation_history`；新增 `par memory reindex` 调 `reindex_conversation_search`；`open_db` 时 DROP 旧的 `conversations_fts` 对象。
- **reason**：上游把检索做成 SDK 能力（索引在保存事务内维护），宿主自建索引既重复又会被存储布局变化打穿；上游明确 `conversation_messages` 是内部实现、应走 API。
- **scope**：记忆库自己的 FTS5/vec0（`Par_memory`）不动；只删会话检索的宿主扩展。旧库首次打开会 DROP `conversations_fts`，那是我们自己的对象。
- **rollback**：pin 与代码绑定，单独回退不可行；要回退就同时恢复 `0.18.0` pin 与旧的 FTS/工具代码。

## 2026-12-01 · TUI：一轮对话读起来像一个整体（未发布）

- **tag**：tui-turn-readability
- **before**：思考过程整段丢弃，只在结束处留一行 `✻ thinking · Ns`；工具块折叠行只说 `N more tool lines`；回答结束后没有回合边界或本轮开销，长会话里分不清哪几行属于同一轮。
- **after**：思考结束后显示 `✻ <推理首行> · Ns`（只取首行，缓冲上限 4 KiB，内容不进会话）；折叠行变成 `… N more tool lines · 5 reads, 3 commands (Ctrl-O)`，窄屏先丢分类；每次模型回合结束追加 `  └ <model> · <秒> · <token> tok`，取消/失败时写 `cancelled` / `failed`。
- **reason**：对标成熟 agent TUI 的回合读感（思考折叠成标题、工具分组摘要、回合页脚），三处都是纯渲染改动，不碰交互模型和持久化。来源与优先级见 `reference/par-code/opencode-tui-borrowables.md`。
- **scope**：`par_code_ui`（思考标题）、`par_code_screen`（折叠摘要与块的名称携带）、`par_code_repl_io` / `par_code_repl`（页脚）；计划冻结在 `docs/v0.18.0-TUI-TURN-READABILITY.md`。
- **rollback**：三处独立可 revert；去掉页脚不影响前两项。

## 2026-12-01 · TUI：Ctrl-O 展开看工具输出（未发布）

- **tag**：tui-tool-detail-on-expand
- **before**：工具块只有一行摘要；`Ctrl-O` 展开后仍然只有摘要，看不到 read 读到了什么、bash 的 stdout/stderr 是什么。手机上没有悬停，也没有别的入口。
- **after**：`Tool_completed.result_preview` 解码成文本（bash 按 `exit N` / stdout / `stderr:` 分组），随结果行存进工具块；展开时在每行下以缩进灰色显示，单行工具最多 30 行、一个块最多 40 行，超出显示 `… (more output hidden)`。
- **reason**：数据已在 SDK 事件里（500 字节预览），只是没渲染出来；做可见的输出比新增一套结果捕获更小且无需改工具管道。完整输出（超过预览上限）留给后续按 task id 接管工具结果。
- **scope**：`par_code_tool_summary.detail`、`par_code_ui` 的 `replace` 钩子参数、`par_code_screen` 的 `tool_row.tr_detail` 与展开渲染；不改折叠阈值与键位。
- **rollback**：去掉 `detail` 与展开分支即可；三处均不涉持久化。

## 2026-12-01 · TUI：/help 分节与空行渲染修复（未发布）

- **tag**：tui-help-sections
- **before**：`/help` 是 20 条命令 + 17 条键位的一长串，没有分组；`runs_to_image` 把空行映射为 `I.empty`（高度 0），Notty 的 vcat 会吞掉它，而 `line_count` 仍然计这一行——回合之间的空行、`/help` 的分节空行都不显示，滚动与帧高也会对不上。
- **after**：命令按 Session / Work / Continuity / Skills & tools / Workspace / Help 分组，按键按 Input / While a turn runs / Transcript 分组，`command_groups` 作为唯一分布并由单测保证每个命令只出现一次；空行改用单空格 image 占一行，分节空行和回合间距真实可见，帧高与 `line_count` 一致。
- **reason**：手机上看 `/help` 要能不靠颜色找到命令；空行是现有间距设计（`turn_gap`）的直接实现，修它是让既有设计真正生效，而不是新增样式。
- **scope**：`par_code_ui.command_groups` / `render_help`、`par_code_screen.runs_to_image`；不改键位、不改命令行为。
- **rollback**：两处独立 revert；空行修复回退后仅失去空行与滚动一致性。

## 2026-12-01 · TUI：转录密度档位（未发布）

- **tag**：tui-verbosity-levels
- **before**：工具块只能在固定规则下折叠（≤8 行全显，>8 行留头尾），用户不能按场景选择：手机上想看简短回答，长任务里又想看每次调用。
- **after**：配置项 `verbosity`（minimal / normal / high，默认 normal）与 `/verbosity` 命令（无参循环）；minimal 把每个工具块折成一行 `⋯ N tools · 2 reads (Ctrl-O)`，high 永不折叠，normal 保持现状；已有块立即重绘，选择写回 `~/.par/config.json`。运行中的 pending 工具块也走同一折叠（与 `line_count` 共用 `block_runs`），不再在回答开始前铺满屏幕。
- **reason**：信息密度是 opencode 清单里的下一档手机体验问题；做成配置+命令而不是新界面元素，避免再占状态栏。
- **scope**：`par_code_config.verbosity`、`par_code_screen.fold_plan_for` / `set_verbosity` / `block_runs` 的 `~verbosity`、`par_code_repl` 的 `/verbosity`；不改思考行、页脚与键位。
- **rollback**：去掉配置字段与命令分支，`fold_plan_for` 回退到 `fold_plan`；无持久化格式破坏（未知字段忽略）。

## 2026-12-01 · TUI：大段粘贴折叠（未发布）

- **tag**：tui-paste-chips
- **before**：`pump` 对 notty 的 `Paste` 事件直接 `()`，bracketed paste 下粘进输入框毫无反应；就算修成直达，多行日志也会把输入区撑满。
- **after**：小粘贴（≤4 行、≤300 字节）原样插入光标处；大粘贴存进屏幕内部表并插入 chip `[paste #1 · 42 lines]`，发送时按 chip 展开成完整文本，回显保留 chip，展开过的消息不写输入历史；\r\n / \r 归一、NUL 丢弃；弹窗/选择器/搜索期间忽略粘贴。回合进行中由 poll_interrupt 同样转发 Paste Start/End，否则多行粘贴会被当成逐行回车排队。
- **reason**：手机最常见的输入是粘一段报错或日志；openai 类终端 agent 都把它当一行为默认。chip 保留位置信息（可在中间句子里粘），原文只在发送时展开。
- **scope**：`par_code_screen.handle_paste` / `expand_paste_chips` / Enter 两条路径与 `read_line` 历史跳过；不改 `@文件` 与 `!命令`。
- **rollback**：删掉 `handle_paste` 与展开调用，恢复 `Paste -> ()`；chip 表只在内存。

## 2026-12-02 · TUI：选择器输入过滤（未发布）

- **tag**：tui-picker-filter
- **before**：`/model` 与 `/sessions` 共用的 `pick` 只能方向键/PgUp/PgDn 逐条移动；模型列表几十条、会话列表上百条，手机上翻找成本很高。
- **after**：选择器里键入即按不区分大小写子串过滤，标题显示 `filter: …`，无匹配显示 `(no match)`；Backspace 逐字退，过滤词为空时关闭；方向/翻页/Enter 作用于过滤后的列表，返回值仍是原始条目。
- **reason**：只改共用选择器一处，`/model` 与 `/sessions` 同时受益；模糊打分排序会引入不确定顺序，子串过滤可预测。
- **scope**：`par_code_screen.picker` 的 `p_query`、`filter_items`、`picker_key` 与渲染；不改选择器尺寸/边框，不增加删除/标题。
- **rollback**：去掉 `p_query` 与键入分支即可；`filter_items` 无副作用。

## 2026-12-02 · TUI：点按工具块展开输出（未发布）

- **tag**：tui-tap-tool-block
- **before**：手机上没有 `Ctrl-O`，工具块的结果详情只能靠物理键盘快捷键；普通单击/点按在转录区没有作用。
- **after**：单击/点按工具块切换展开状态（与 Ctrl-O 同一状态），拖拽仍滚动、Shift/Ctrl-X 仍选中复制；点击按帧内可见行换算绝对行后用 `click_target` 定位条目，点转录区外无效。回合进行中的待定块也可点。
- **reason**：触屏上没有比“点一下”更自然的入口；用未占用的单击手势不改变拖拽/选择语义。
- **scope**：`press_at`/`press_moved`、`click_target`/`handle_click`、`handle_mouse` 的 Press/Drag/Release 分支；不改 Ctrl-O 与选择逻辑。
- **rollback**：删除点击字段与 `handle_click` 调用。

## 2026-12-02 · TUI：点按单个工具行看输出（未发布）

- **tag**：tui-per-row-tool-tap
- **before**：点工具块是整块展开，十行调用共享 40 行详情预算，只想看某一行的输出时粒度太粗。
- **after**：折叠状态下点某一行只展开它的结果，再点收起；有行打开时该块不做头尾折叠（否则点不到），详情共享 40 行预算；点摘要行整块展开（等 Ctrl-O），整块展开时点任意行收起。`block_layout` 为每条渲染行记录来源（行/详情/摘要），点击按偏移定位。
- **reason**：手机上没有比“点哪行看哪行”更自然的粒度；布局元数据同时消除了靠行数猜映射的隐式约定。
- **scope**：`tool_row.tr_open`、`block_layout`/`detail_runs`、`click_target`/`click_block`；不改 Ctrl-O 整块语义与选择/滚动。
- **rollback**：`click_block` 恢复为整块切换，`block_layout` 可保留。

## 2026-12-03 · TUI：提交后画面冻结（双 fiber 同时写终端）

- **tag**：tui-single-renderer
- **before**：`set_partial_sink` 在 provider 回调 fiber 里直接 `Par_code_screen.render`，而回合 ticker 每 150ms 也在 render；两个 Eio fiber 同时写同一个 Notty 终端。用户报告 macOS 上回车后整个 TUI 卡死。
- **after**：partial sink 只更新 `t.partial`，回合期间由 ticker 唯一负责绘制（空闲输入仍由 read_line 自己的 pump 绘制）；流式仍以 150ms 步进。
- **reason**：Notty 的 `Term.image` 不是并发安全的；即便不是冻结的唯一诱因，也必须消除这个真实的数据竞争。
- **scope**：`par_code_repl` 的 partial sink 一行；不改 ticker、渲染协议与流式内容。
- **rollback**：恢复 sink 里的 `render` 调用。

## 2026-12-02 · TUI：思考流实时提示（未发布）

- **tag**：tui-live-thinking-activity
- **before**：模型长时间思考时状态栏只有 `⠹ 12s`，与卡住无法区分；推理内容要等结束才作为 `✻ …` 行出现。
- **after**：每个 `Reasoning_delta` 把 `thinking · <首行标题>` 送到忙碌行（`Par_code_ui.set_thinking_hook` → `Par_code_screen.set_activity`），正文开始时清空；结束后仍写 `✻ …` 折叠行。
- **reason**：利用已有的忙碌行，不改转录与布局；首行标题复用 `thinking_title`，最长 48 字节。
- **scope**：`par_code_ui` 的 thinking hook 与 `report_thinking`、`par_code_screen.set_activity`、`par_code_repl` 钩子接线；不动推理内容的存储与最终折叠行。
- **rollback**：去掉 hook 与 `report_thinking` 调用即可。

## 2026-12-02 · TUI：复制确认改为标题行 toast（未发布）

- **tag**：tui-toast-copy-confirmation
- **before**：拖选复制后向转录区追加 `  ✓ copied N characters`，一次临时操作污染长会话；滚动位置也随之变化。
- **after**：确认改为标题行右侧的绿色 toast，3 秒后自动消失（`toast_message` 按时间判断，帧签名包含它所以过期时会重绘）；剪贴板失败仍在转录区报错。
- **reason**：复制是瞬时动作，不产生对话内容，不应占一行历史；opencode 同样用 toast。
- **scope**：`par_code_screen.toast`/`show_toast`/`toast_message`、标题行渲染与 `frame_sig`、`copy_selection`；不改选择与剪贴板实现。
- **rollback**：把 `copy_selection` 恢复为 `append` 即可，toast 字段可保留不用。

## 2026-12-02 · TUI：Ctrl-P 命令面板（未发布）

- **tag**：tui-command-palette
- **before**：只有输入以 `/` 开头时才会弹出命令菜单；想查找一个命令得先敲斜杠并记住前缀。
- **after**：空闲时按 `Ctrl-P` 打开可过滤的命令列表（命令 + 描述，复用 `pick` 的键入过滤），Enter 把 `/cmd ` 插入输入框（留一个空格好接参数），Esc 关闭；回合进行中不响应，避免与轮询抢输入。
- **reason**：发现入口从“记得命令名”变成“搜索描述”，与 `/model`、`/sessions` 同一套过滤交互；插入而非直接执行，让需要参数的命令可以直接编辑。
- **scope**：`palette_requested` 标志、`handle_key` 的 Ctrl-P、`read_line` 中的 `pick` 调用；`pick` 定义提前到 `read_line` 之前。不改命令语义与菜单。
- **rollback**：删掉 Ctrl-P 分支与 `read_line` 的面板块即可。

## 2026-12-02 · TUI：Ctrl-Home/End 跳转转录首尾（未发布）

- **tag**：tui-transcript-jump-keys
- **before**：长转录只能 PgUp/PgDn 逐页翻或滚动轮滑；回到底部要按很多次（End 只移动输入光标）。
- **after**：`Ctrl-Home` 滚到转录顶部（`line_count - body_h`），`Ctrl-End` 回到底部；普通 Home/End 仍只移动输入光标；`/help` 的 Transcript 段写明。
- **reason**：终端用户对 Ctrl-Home/End 的预期就是跳到首尾；不改普通键位，不影响输入编辑。
- **scope**：`handle_key` 的 Home/End 分支与帮助文案；无持久化。
- **rollback**：删掉带 `when ctrl` 的两条分支。

## 2026-12-02 · TUI：会话列表显示任务摘要（未发布）

- **tag**：tui-session-task-snippet
- **before**：`/sessions` 只有 `id8 · 时间 · N events`，上百个会话里无法分辨哪个是要续的那次。
- **after**：用宿主自己的 `checkpoints` 表按 `project_id` 分组取每个会话最新一条的 `task`，附在列表项后面（`· <首行 28 字节>`）；一次分组查询，不加载任何会话内容，无检查点的项目与以前一样。task 为空时回退到首个 open_thread / decision / changed file（`summarize`）。
- **reason**：会话标题需要内容，而 checkpoints 已经是宿主持有的摘要；不去读 SDK 内部 `conversation_messages`，保持边界。
- **scope**：`par_code_checkpoint.latest_tasks`、`/sessions` 的 items 拼装；无新存储、无迁移。
- **rollback**：删掉 `snippet` 拼接与 `latest_tasks` 调用。

## 2026-12-03 · upgrade：自己完成源码升级，超时与版本核对都真实生效（未发布）

- **tag**：upgrade-native-source-and-timeouts
- **before**：没有预编译产物的平台（Intel Mac）由 `par upgrade` 下载 release 的 `install.sh` 再执行，升级命令本身说不清计划、无法自己回滚；`fetch_latest_tag ?timeout` 被 `let _timeout = timeout in` 丢弃，HTTP 读写没有时限，连接被接受后不回包会永久挂住；安装后的 smoke test 只检查输出以 `par ` 开头，不核对版本。
- **after**：新增原生源码路径：下载 tag 源码包 → 从它的 `dune-project` 解析 PAR 版本 → 用户在用的 switch 里 `opam pin`/`opam install --deps-only`/`dune build` → 同一原子替换 + 精确版本冒烟（banner 与目标 tag 逐字比较，不符回滚）。缺 opam 时只报缺什么并给安装器兜底命令；`PAR_UPGRADE_FORCE_SOURCE=1` 可强制源码路径。`fetch_latest_tag` 用 `Eio.Time.with_timeout_exn` 包住整个请求，`http_get` 增加连接 20s 与读取空闲 60s 的超时；升级前先打印 `plan: current -> target (prebuilt/source)`，失败归入 `Source_build_failed` 并明确“没有替换任何东西”。
- **reason**：升级是唯一会替换自身二进制的命令，必须可解释、可中止、可回滚；把工作外包给远程 shell 脚本等于把这三件事交给了别人。超时参数存在却无效比没有更危险，因为它让人以为有保护。
- **scope**：`lib/par_code_upgrade.ml`（http_get/fetch_latest_tag_core/install_from_source/atomic_replace_core）、`lib/par_code_upgrade.mli`、`bin/main.ml` 的错误分支、`test/test_par_code.ml` 的 banner 与 par_requirement 单测；不改 `scripts/install.sh` 与版本号。
- **rollback**：还原上述四个文件的本次 diff；源码路径与预编译路径共用 `atomic_replace_core`，删掉 `install_from_source` 分支即回到旧的下载资产逻辑。

## 2026-12-03 · snapshot：每轮快照不再阻塞 UI，拒绝整个 HOME

- **tag**：snapshot-off-ui-fiber
- **before**：非链式回合开始前同步调用 `capture`，内部 `Unix.create_process_env` + `waitpid` 等 git；在用户 Mac 的 home 目录（`--work-tree /Users/zhujunchen`）里 `git add -A` 扫全屋，整个 Eio domain 被阻塞：画面静止、Esc/Ctrl-C 读不到、`pgrep` 能看到 par 与 git 都还在。`par ask` 不走 TUI，所以正常。
- **after**：`capture_eio ~env ~clock ~root ~reason ?timeout` 在 Eio switch 下跑 git，ticker 继续绘制/读键，30s 超时释放 switch（SIGKILL git）；`is_whole_home` 对 `HOME` 与 `/` 直接跳过并打印 `[snapshot] skipped: not snapshotting the whole home directory - run par inside a project`。阻塞版 `capture` 保留给测试与 CLI。
- **reason**：快照是为了 undo，不是为了扫全盘；把可选的 undo 点变成必须等待的全盘扫描，用一个可选功能换掉了整个 UI 的响应性。
- **scope**：`par_code_snapshot`（capture_eio/is_whole_home）、`par_code_setup.env`、`par_code_repl` 的快照调用（包在 `with_progress` 里），新增 `whole home guard` 单测；预编译/升级路径不动。
- **rollback**：把 `par_code_repl` 的快照调用改回 `capture` 并删掉 `capture_eio`/`env_ref`。

## 2026-12-03 · TUI：markdown 排版与代码框（未发布）

- **tag**：tui-typeset-markdown
- **before**：表格原样吐出 `| --- |`；行内代码用反显+灰底，像一块块脏灰块；标题只有颜色没有结构；代码块只有左侧 `│` 和上下 `╭─`/`╰─`，右边悬空；标题行、状态栏、composer 都是一色灰。
- **after**：表格先缓冲整块、按列宽（含 CJK 双宽）对齐后画成完整边框，表头加粗；行内代码改青色；H1 带 `▌`，列表 `•`，引用 `▏`，嵌套列表保留缩进；屏幕层用已知宽度把代码左轨补成完整盒子（顶/右/底边框，与滚动条留一列）；标题行 `par` 加粗、版本灰、目录青，状态栏模型加粗、build/plan 分色，composer 模式标签分色。
- **reason**：终端里“看着简陋”主要不是颜色，而是结构信息缺失：表格不是表格、代码块没有边界、层级全靠同一套灰字。排版层把结构还给内容，屏幕层负责宽度相关的装饰（只有它知道终端宽）。
- **scope**：`par_code_ui_markdown`（表格缓冲/行内样式/标题/列表/引用/display_width）、`par_code_screen`（frame_code_row(s)、标题行/状态栏/composer 着色）、`test_par_code_ui_markdown`（改为断言新样式并新增表格用例）。
- **rollback**：还原这两个模块与测试的本次 diff；代码框仅在 `entry_runs`/`partial_runs` 追加 run，去掉 `frame_code_rows` 即回到左轨。

## 2026-12-03 · TUI：输入法下 composer 不再变形（未发布）

- **tag**：composer-utf8-cursor
- **before**：输入法提交中文后，光标处字符会消失/错位，整行看起来“变形”。根因：渲染 composer 时用 `String.sub after 0 1` 取光标下字符，中文是 3 字节，只取首字节；`sanitize_text` 丢弃非法字节，后续 `String.sub after 1` 又从字符中间开始，于是该字符整体从显示上消失。
- **after**：新增 `cursor_split input cursor`（纯函数，光标落在多字节内部时回退到字符起点），composer 按完整 codepoint 高亮（宽字符占两列）；新增 `cursor_split_keeps_cjk` 单测覆盖中文光标在中间/行尾。
- **reason**：所有编辑操作（退格/删除/左右移）本来就按 codepoint 走，只有渲染按字节切；这是显示层与编辑层不一致，不是输入法本身的问题。
- **scope**：`par_code_screen`（`utf8_char_len`/`cursor_split`/`scroll_before` + composer 光标行）与 `.mli`、`test_par_code_screen`。
- **rollback**：把 composer 行改回按字节切（不建议），删掉 `cursor_split` 与测试。

## 2026-12-03 · max 模式：可观测、有上限、不泄露角度（未发布）

- **tag**：max-mode-progress-deadline
- **before**：用户开 max 后「TUI 卡死」。真相：三个候选并行但没有任何流式输出，候选工具调用不进界面，完成后还有一次静默的选择器 LLM 调用；工具型提示下两三轮就要 30–90s 甚至更久，屏幕上只有一行 “3 candidates running...”与转动的秒数。`Runtime.invoke` 没有超时，选择器也没有；候选答案里还会出现“角度契合说明”这类无用元话。
- **after**：`run_candidates ?on_candidate_progress` 上报 started / 工具名 / 每 400 字符计数，REPL 把它们写进忙碌行（`max 2/3 · grep`、`max 3/3 · 2018 chars`）；候选汇总保持在 notice；选择器开始前打印 `selecting the best answer...` 并设 activity。候选整体 240s、选择器 60s 超时：超时取消 token 并明确告知。候选 prompt 明确要求不得提及或描述所给角度。
- **reason**：max 模式的成本决定了它慢，慢不等于卡；用户需要看到「哪个候选在干什么」。超时是最后一道保险：沉默的 provider 不能把整轮挂到天荒地老。角度是内部策略，不应出现在用户可见答案里。
- **scope**：`par_code_max_mode`（progress 回调 + prompt）、`par_code_repl`（with_deadline、activity、选择器提示）；无存储、无协议变化。
- **rollback**：去掉 `on_candidate_progress` 与 `with_deadline` 包装，恢复原 prompt 尾句。

## 2026-12-04 · max 模式：动作请求走进执行步，不让候选冒充执行（未发布）

- **tag**：max-mode-execute-action-requests
- **before**：用户报「max 模式可能存在 bash 工具不可用」。候选 agent 按设计只有只读工具（read/grep/find/ls/记忆/git 巡检），遇到“运行命令/改文件”的请求只能写计划；选择器把 answer 定义为“文字已满足请求”，于是可能选 Answer——计划回给了用户，命令从未真正执行，甚至候选会给出一段看似真实的输出。执行步其实有完整工具集，但从未被触发。
- **after**：选择器提示把 answer/execute 重新界定：只要用户要求的是动作（运行命令、改文件、跑一下验证），即使候选给了完整计划也必须选 execute，并在 plan 里写“真的执行并报告实际输出”；候选提示明确禁止假称已执行或编造输出。max 启动通知改为“candidates running (read-only; the winner executes with the full toolset)”。另加两个确定性守卫：选中的答案若自己承认无法运行/执行（`admits_no_execution`）则改走主 agent 全工具重跑；选择器失败/超时也不再拿 candidate 1 当答案，而是以 `execute`+原始请求重跑。
- **reason**：max 的并行候选必须只读（避免多个候选互相竞写），但这只能限制候选，不能限制用户拿到的结果；动作请求的落点必须是主 agent 的执行步。不让候选冒充执行，也不让选择器把计划当答案。
- **scope**：`par_code_selector`（选择器系统提示）、`par_code_max_mode.candidate_system_prompt`、`par_code_repl` 的候选开始通知；无存储/协议变化。
- **rollback**：恢复旧的 answer/execute 定义与候选提示句，去掉通知里的括号说明。

## 2026-12-05 · 升级下载重试与粘贴清洗（未发布）

- **tag**：upgrade-retry-and-paste-normalize
- **before**：Mac 真机 `par update` 连续两次死在源码包下载（`connect: no data for 20s`、`End_of_file`），第三次手动重跑才成功；粘贴 27 行诊断文本后模型看到的却是残片（标题/列表/命令大量缺失）。后者在本机用同构 27 行中文+命令文本复现失败——粘贴链路本身是好的，更可能是剪贴板编码（UTF-16）或 ANSI 转义造成。
- **after**：源码包与 release 资产下载最多 3 次、间隔 1s 重试（永久错误仍立即失败）；`normalize_paste` 先识别并解码 UTF-16（BOM 或交替 NUL）、剥离 ANSI CSI/OSC 序列，再做 CR/CRLF 归一与 NUL 丢弃；新增 6 条粘贴归一化单测（CRLF、SGR、OSC、UTF-16LE ASCII、UTF-16 BOM 中文、普通中文保留）。
- **reason**：升级是用户主动发起的网络动作，瞬时失败不应要求人手重试；粘贴内容来自不可控的剪贴板，进入模型前必须变成干净的 UTF-8，否则模型只能看到残片。
- **scope**：`par_code_upgrade`（`download_with_retries` 包裹源码包/资产下载）、`par_code_screen`（`looks_utf16`/`utf16_to_utf8`/`strip_ansi`/`normalize_paste`）及 mli、`test_par_code_screen`。
- **rollback**：去掉 `download_with_retries` 包装恢复单次下载；还原 `normalize_paste` 为仅 CR/NUL 处理并删掉新增测试。
## [2026-12-07] TUI 审批弹窗：Enter=拒绝、长内容滚动、鼠标不穿透

**Tag**: Fix

**变更前**: 弹窗提示写着 [Enter] deny，但键盘状态机只处理 Esc 与字母键，Enter 落入默认分支什么也不做；长 diff 或长命令只保留头部，没有滚动入口；弹窗打开时鼠标事件仍交给转录区，点击会穿透到底层工具块。

**变更后**: Enter 走 modal_enter_answer：有 n 选项时返回 n（拒绝），没有则关闭并返回空答案；PgUp/PgDn 与滚轮滚动 body，footer 显示当前行段；选项改为独立可点击行，帧里记录绝对行号供命中和点击；modal/picker 打开时 handle_mouse 只服务弹窗（滚轮滚动、选项点选），不再触达 transcript。

**原因**: 审批是安全确认，用户按提示操作必须产生提示所说的结果；长内容看不全就不能算“看过并同意”；手机上选项必须可点，否则只能靠键盘。

**影响范围**: lib/par_code_screen.ml|.mli（modal 记录、box_capacity、scroll_offset、handle_key/handle_mouse、帧渲染）、test/test_par_code_screen.ml；无配置与存储变化。

**回退方式**: 回退本提交；旧历史文件与旧界面行为不受影响。

## [2026-12-07] 多行 composer 草稿与历史文件 JSONL

**Tag**: Fix

**变更前**: Up/Down 无条件进入 history_move，直接把历史字符串赋给输入框，多行草稿被整份覆盖且没有草稿槽；回合进行中 Alt+Enter 被 turn_active 的 Enter 分支抢先，无法换行；历史文件按行原样写、按行读，一条多行 prompt 重启后碎成多条。

**变更后**: 有换行时 Up/Down 先用 move_cursor_vertical 在行间移动，只有首行 Up / 末行 Down 才进出历史；进入历史前保存 (input,cursor) 草稿，离开时恢复；Alt+Enter 与行尾反斜杠分支排在 turn_active 之前；历史文件改为每行一个 JSON 字符串（render_history_file/parse_history），非 JSON 行按旧的逐行格式读取，写失败打一次 stderr 诊断而不是静默吞掉。

**原因**: 草稿丢失是数据损失；回合中不能换行让长提示没法写；历史格式若不可逆，再次启动就是错的粒度，且旧文件没有边界信息无法事后修复。

**影响范围**: lib/par_code_screen.ml|.mli（history_step、move_cursor_vertical、hist_draft、save/load_history、handle_key）、test/test_par_code_screen.ml；磁盘格式向后兼容。

**回退方式**: 回退本提交；新格式文件在旧版本下会被当作普通行读入（不崩溃），需要时可手工转回。

## [2026-12-07] transcript 数组 + 行高索引，帧只物化可见条目

**Tag**: Perf

**变更前**: transcript 是 entry list，每次追加都用 list @ [e] 复制列表骨脊（累计二次复杂度）；每帧 all_runs 对全部历史 List.concat_map 并重新布局工具块，即使终端只显示几十行；Tools 条目没有渲染缓存。

**变更后**: transcript 是可增长 entry array（容量翻倍、追加 O(1) 摊销）；每个 entry 的行高按当前宽度与密度缓存在 heights，新条目只算新槽位，resize/密度/展开变化才全量重算；visible_runs 按高度走到首个可见条目，只物化视口内的 entry；Tools 块按 (cols, verbosity, bx_rev) 缓存布局，展开/点开单行会 bump rev。

**原因**: 长会话的可感知卡顿来自“历史越长每帧越贵”，而不是单帧的绝对常数；把成本绑定到视口与变化，是唯一不改交互的分界。

**影响范围**: lib/par_code_screen.ml|.mli（transcript/t_used/heights、append_entry、ensure_heights、visible_runs、block_runs_cached、toggle/click 失效）、test/test_par_code_screen.ml；无存储变化。

**回退方式**: 回退本提交恢复列表与全量布局；已有会话内容不受影响。

## [2026-12-07] 统一文本模型 par_code_text 与字素编辑

**Tag**: Fix

**变更前**: 三套宽度规则各自为政：selection 把零宽组合符算成一列，markdown 表格按 UTF-8 字节长度猜列宽，composer 按 codepoint 切分，导致组合 emoji、ZWJ 家庭、旗帜的宽度/光标/删除单位互相矛盾；picker 与 Ctrl-R 只收 ASCII，中文查询无法键入。

**变更后**: 新增 lib/par_code_text.ml：width_of/text_width 以字素簇为单位（簇宽取最宽码点，旗帜固定 2 列，组合符/ZWJ 为 0），clusters/cluster_before/cluster_after/cluster_start_at 提供边界；selection、markdown 表格、wrap、composer 的移动/删除/光标切分全部改用它；picker 与 Ctrl-R 接收 Uchar 查询，退格按簇边界。

**原因**: 用户感知的单位是字素，不是码点也不是字节；宽度与编辑若不一致，CJK/emoji 必然错位。统一模块也让表格与正文不再各猜一套。

**影响范围**: lib/par_code_text.ml（新）、lib/par_code_selection.ml、lib/par_code_ui_markdown.ml、lib/par_code_screen.ml|.mli、test/test_par_code_text.ml、test/dune；无存储变化。

**回退方式**: 回退本提交，删除 par_code_text 与对应测试；宽度回到各模块旧算法。

## [2026-12-07] TUI 手势事件日志开关（PAR_TUI_EVENT_LOG）

**Tag**: Feature

**变更前**: 触摸方案需要先确认真机上手指滑动、长按拖动、真实鼠标拖动分别编码成什么事件，但 TUI 没有可用的原始事件输出，只能靠猜。

**变更后**: 设 PAR_TUI_EVENT_LOG=<path> 时，handle_mouse 把每个事件追加一行：时间戳、press/drag/release、按键类型、坐标、修饰键，以及当时是否 modal/picker；不设变量时完全不写文件、不改变行为。describe_mouse 是纯函数并有单测。

**原因**: 设备类型无法从 SGR 事件推断，唯一可靠的办法是记录真实序列再决定默认手势；日志必须可选，避免日常运行产生无谓 IO 与隐私内容。

**影响范围**: lib/par_code_screen.ml|.mli、test/test_par_code_screen.ml、CHANGES.md、lib/AGENTS.md。

**回退方式**: 删掉日志函数与调用点，移除环境变量说明。
## [2026-12-08] 触摸方案：默认拖动改为选择，手势日志定案

**Tag**: Fix

**变更前**: 鼠标左键拖动默认按“滚动转录区”处理（v0.18.6 为手机手指拖动加的兼容行为）。真实手势日志显示：Termux 把手指滑动在终端层转成 `press-scroll-up/down` 脉冲（209 次）、整份日志 `event=drag` 为 0（长按拖动被 Termux 原生选择截获），轻点是 press-left/release 双事件。也就是说拖动分支只影响真实鼠标：用户想拖选文字时会变成滚动。

**变更后**: 新增配置 `mouse_drag = select | scroll`，默认 `select`：普通左键拖动开始文本选择；`scroll` 保留旧的拖动滚动，给确实把手指拖动编码成鼠标拖动的终端。Ctrl-X 与 Shift+拖动始终选择。GUI 打开弹窗/选择器时仍由它们独占指针。

**原因**: 默认手势必须服务于真实设备的行为；真机数据表明手指滚动已由滚轮覆盖，拖动留给选择没有任何冲突，反而修复鼠标不能拖选的问题。`scroll` 作为兼容模式保留，避免对其他终端一刀切。

**影响范围**: `lib/par_code_config.ml`（字段/default/to_json/of_json/set/show/supported）、`lib/par_code_config_wizard.ml`（记录字面量）、`lib/par_code_screen.ml|.mli`（mouse_drag 字段、drag_starts_selection、set_mouse_drag）、`lib/par_code_repl.ml`（启动时应用配置）、`test/test_par_code_screen.ml`、`test/test_par_code_config.ml`、`test/integration/cli/config_set_test.sh`、`README.md`、`CHANGES.md`；无存储迁移。

**回退方式**: `par config set mouse_drag scroll` 立即恢复旧手势；彻底回退则删除该字段与 screen 分支，恢复 `t.select_mode || shift` 判断。

## [2026-12-09] 窄窗口界面按价值降级，点击不再被选择吞掉

**Tag**: Fix

**变更前**: 状态栏用 `max 20 (width-2)` 的预算，10 列仍按 20 列选字段，最后被 `hsnap` 硬切成半个单词并留下悬空 `│`；Ctrl-R 固定拼 `(reverse-i-search)` 前缀，窄屏只看得到标签；picker 在 body 容量为 0 时仍把 `visible` 抬到 1，按 Enter 会确认一个不可见的选项；`layout_heights` 的 `room`/`body` 都 `max 1`，三行窗口画四行而把状态栏挤没；默认 `mouse_drag=select` 的 Press 直接进入选择态，从未设置 `press_at`，Release 走不到 `handle_click`，`tap to expand` 点不开。

**变更后**: `status_bar_text` 按 width 依次丢弃 extras（branch→ctx→tok→dir）、再省略模型名、最后才把模式缩成首字母；`search_line` 先丢标签再保留查询与匹配尾部；picker 记录 `p_visible`，容量为 0 时标题显示 `too small` 且 Enter 不生效；`layout_heights` 允许 body=0，2/3 行窗口分别保留输入+状态、输入+规则+状态；`mouse_release` 纯函数让“未移动的 Release = 点击”，`frame_sig` 纳入终端尺寸并在 Resize 后 0.5s 内持续重绘；macOS 上 #49 的 `/help`+Ctrl-O 场景会让 pty 输出被停住（写成功但 master 读不到），所以每次 render 前调 `Unix.tcflow stdout TCOON` 恢复输出。

**原因**: 手机与分屏是真实使用场景，ephemeral 的窗口比桌面窄得多；任何交互控件都不应“看得到却点不开”，也不应“看不见却能被我确认”。点击与拖选必须由移动距离区分，而不是由按下动作预先决定。

**影响范围**: `lib/par_code_screen.ml|.mli`、`lib/par_code_repl.ml`、`test/test_par_code_screen.ml`；无配置与存储变化。

**回退方式**: 回退本提交，状态栏回到 REPL 内预算选择，picker 回到强制 1 行可见，鼠标回到按下即选择。

## [2026-12-09] 升级按整包事务，显式 update 不信启动缓存

**Tag**: Fix

**变更前**: 预编译升级只 rename `par`，archive 里的 `libsqlite3`/`libgmp` 永远停在旧版，冒烟失败也只回滚主程序；`--uninstall` 只删 `par` 与 cache。`update` 与 `--check` 复用启动用的 24h 缓存，发布后一天内发现不了新版，缓存 tag 比当前旧时还会把它称作 latest 并 exit 0。

**变更后**: `package_files` 找出 archive 里全部运行文件，`install_files_core` 先逐个备份再落位、冒烟失败整体恢复；`installed_files` 供卸载删除 `par`+`bundled libs`。`fetch_latest_tag ~force:true` 供显式 update/check，`check_report` 统一文案与退出码（远端更老输出 `installed is newer`），安装成功后 `record_latest_tag` 回写缓存；`PAR_NO_UPDATE_CHECK=1` 仍是唯一离线读缓存入口。

**原因**: “升级成功但仍在跑旧 SQLite”会让安全修复静默失效；用户显式执行 update 时，24 小时的启动优化不能变成新的真相来源。

**影响范围**: `lib/par_code_upgrade.ml|.mli`、`bin/main.ml`、`test/test_par_code.ml`、`test/integration/cli/update_cache_test.sh`、`test/integration/lib/harness.sh`、`test/integration/repl/path_space_test.sh`；cache 文件字段未变。

**回退方式**: 回退本提交；已安装的旧布局无需迁移，卸载回到只删主二进制。

## [2026-12-10] 回合中输入的 slash 命令延迟到回合结束执行

**Tag**: Fix

**变更前**: 回合进行中 `turn_active` 时，Enter 一律进 `queue_prompt`；工具边界或收尾时 `take_queued` 的行全部 `Runtime.steer` 进会话。用户在一轮回答进行中输入 `/model`，它会被当成用户消息发给模型，而不是执行命令。

**变更后**: 回合中输入的设置类命令 `/model`（带参数直接切换，裸命令弹 picker；模型列表优先用缓存/配置，必要时 0.8s 超时调 listing）与 `/verbosity` 通过 `on_command` 立即执行，不必等回合结束；其余 slash 命令进 `queue_line`/`pending_lines`，回合结束后由 `read_line` 返回并照常分发。`deliver_or_defer` 在工具边界与收尾兜底，未知 `/text` 保持普通输入。

**原因**: slash 命令不是对话内容；把它 steer 给模型既浪费一轮，又让用户以为命令失效。延迟执行保留了“回合中可以先打字”的体验，同时不改变命令语义。

**影响范围**: `lib/par_code_screen.ml|.mli`、`lib/par_code_repl.ml`、`test/test_par_code_screen.ml`、`CHANGES.md`、`lib/AGENTS.md`；无存储变化。

**回退方式**: 回退本提交，回合中的输入回到 `queue_prompt` 并由 `Runtime.steer` 投递。

## [2026-12-10] /model 在没有 listing 路由时允许手输模型名

**Tag**: Fix

**变更前**: 代理端点不实现 `/models`（或超时）时，`/model` 只打印 `no list available`，既无 picker 也无办法切换；回合中的即时路径也只能提示等待。

**变更后**: `pick ~allow_custom:true` 允许在 query 无匹配时把输入当作答案；`/model` 的候选来自 `models_cache` → 配置 `models` → 限时 listing（1.5s，回合中 0.8s），并总是并入当前模型；listing 失败先提示后仍开 picker，用户直接键入模型名回车即可切换。

**原因**: 列表路由是增强而不是前提；没有它时用户仍应该有可走的路径，否则 `/model` 就是死路。

**影响范围**: `lib/par_code_screen.ml|.mli`（picker `allow_custom`）、`lib/par_code_repl.ml`、`CHANGES.md`、`lib/AGENTS.md`；无存储变化。

**回退方式**: 回退本提交，`/model` 在没有列表时回到 warning-only 行为。

## [2026-12-10] session list 从 conversations 出发，fork 立即可见

**Tag**: Fix

**变更前**: `list_sessions` 以 `events e JOIN conversations c` 为主表，fork 只复制会话行不写事件，因此新 fork 的会话在 `par session list` 里完全消失（`session show` 与 TUI `/sessions` 都能看到），直到它产生第一条事件。

**变更后**: 查询改为 `conversations c LEFT JOIN events e`，事件数为 0 也列出；没有事件时 `first/last` 取 `conversations.updated_at`，排序仍按最后活动。查询抽成 `list_sessions_from_db` 以便用临时库直接测试。

**原因**: `conversations` 才是“会话存在”的事实来源，`events` 只是活动记录；用内连接把存储事实和活动统计耦合在一起，正是 #56 的成因。

**影响范围**: `lib/par_code_session.ml|.mli`、`test/test_par_code_session.ml`、`CHANGES.md`；不迁移数据。

**回退方式**: 回退本提交，恢复 events 内连接（fork 重新隐藏）。

## [2026-12-10] 内置 demo skill 休眠注册，只读重复调用纳入 doom-loop

**Tag**: Fix

**变更前**: `Builtin_skills.builtin_skills` 原样注册：`summarizer`/`rag-assistant` 是 `Auto`（每轮都参与合成），`code-reviewer`/`translator` 是 `Keyword`。消息里出现 “audit” 或 “review” 就会激活 `code-reviewer`，其 `Only [read; grep; find]` 与手动技能求交，把 bash 和编辑工具从这一轮剥掉（#57：审计技能只拿到 3 个只读工具、无限循环）。同一轮里 read/grep/find 还会重置 action-streak，循环没有任何信号可用。

**变更后**: 内置 demo skill 以 `Manual` + `All_tools` 注册（id 仍保留给 `/distill` 冲突校验），不再自动激活、也永远不会裁剪工具；action-streak 对只读工具也生效，但键是“工具名+参数”，相同调用连发才累加，不同查询照旧重置。

**原因**: “技能只增强提示词，不该静默拿走工具集”是产品承诺；把 demo skill 的演示性 `Only` 过滤器叠加到真实技能上，会让一次正常审计变成无法完成任务的三工具循环。保留只读工具的调研豁免，但“同一个调用再发一次”不是调研。

**影响范围**: `lib/par_code_setup.ml`（注册前降级）、`lib/par_code_doom_loop.ml`、`test/test_par_code_doom_loop.ml`、`CHANGES.md`、`lib/AGENTS.md`。

**回退方式**: 回退本提交（内置 skill 恢复原 descriptor，info 工具恢复无条件重置）。

## [2026-12-10] 集成 harness 以退出码为准，超时即失败

**Tag**: Fix

**变更前**: `run_tests` 用 `if ( "$func" )` 运行用例，bash 在该上下文抑制 `errexit`，`tmux_wait_for` 超时只 `return 1` 时用例会继续跑完并返回 0，于是日志里出现 `FAIL:` 仍计 PASS（#58）。

**变更后**: `tmux_wait_for` 超时改调 `fail`（`exit 1`）；`run_tests` 改用 `out="$( ( set -e; "$func" ) 2>&1 )"` 并看退出码，输出里出现 `^FAIL:` 也判失败；新增 `lib/harness_self_test.sh`（由 `run.sh` 一并发现）专门验证“helper 只 `return 1` 也算失败”。

**原因**: 绿的前提是“测过且通过”，而不是“没来得及失败”；用一个不可能失败的外层判断包着用例，等于把超时当成通过。

**影响范围**: `test/integration/lib/harness.sh`、`test/integration/run.sh`、`test/integration/lib/harness_self_test.sh`、`CHANGES.md`。

**回退方式**: 回退本提交，恢复 `if ( "$func" )` 与 `return 1`。

## [2026-12-11] v0.19.0：安全与数据批次合并

**Tag**: Decision

**变更前**: 计划把安全/数据（A）与交付/密钥（B）分成两个版本讨论，版本号未定。

**变更后**: A+B 合并为 **v0.19.0** 目标；`dune-project` 仍停在 0.18.13，直到用户明确发版时再 bump，并同步 `test/test_par_code.ml:2`。

**原因**: 安全绕过、破坏性压缩、安装器/发布门、密钥权限同属“现有行为不可信”，分两次发会让第一批修完仍不能宣称可信；合并成一个有完整验收矩阵的波次更省发布成本。

**影响范围**: `docs/v0.19.0-GAP-PLAN.md`、`CHANGES.md`（发版时）、`docs/DECISIONS.md`；无代码。

**回退方式**: 若范围过大，回退为只发 A 的 v0.18.14，B 顺延；不涉及代码回滚。

## [2026-12-11] bash 审批：项目内自动、项目外必问

**Tag**: Fix

**变更前**: `safe_commands`/`safe_prefixes` 只按首词/字符串前缀直接放行；`cat ~/.ssh/id_rsa`、`env`、`find -exec`、`git diff --no-index <外部>` 绕过弹窗（P0）。`always` 回答 `a` 保存 `<first_word> *`，会把批准范围静默放大。

**变更后**: 白名单只保留无副作用命令；读文件类与 git 读子命令统一走 `classify`（项目内放行，外部/敏感/未解析询问）；`find -exec/-delete`、`env/printenv`、shell `-c`、`xargs`、`sudo/su` 等一律询问；`git --no-index/--ext-diff/--output` 询问；`a` 只保存当前完整命令，历史通配 pattern 不再授权；`ask` 对非白名单命令仍保持“必问”，`auto_project` 才做项目内自动。

**原因**: 审批的承诺是“危险命令先问”；首词/前缀匹配把通道打开，且 `find` 让白名单变成任意执行。

**影响范围**: `lib/par_code_setup.ml`、`lib/par_code_approvals.ml|.mli`、`test/test_par_code_approvals.ml`、`CHANGES.md`、`docs/AGENTS.md`（审批语义）。

**回退方式**: 保留一个版本的“全部必问”安全兜底开关；若新策略不可用，回退到全部询问，不回退到旧首词白名单。

## [2026-12-11] 上下文压缩：完整会话存档 + 压缩副本送模型

**Tag**: Fix

**变更前**: 回合前超预算 → `compact` → `conv := compacted` → 回合末写回；原始消息从 `conversation_messages` 永久消失，历史搜索与 `/sessions` 都无法找回（P1）。

**变更后**: 内存保留完整会话并只持久化它；需要压缩时生成压缩副本，仅把副本传给 `Runtime.invoke ?conversation`；返回后把新增尾巴追加回完整会话。压缩提示走 TUI 转录 sink 或写入事件，不再写临时 stdout backend。

**原因**: 压缩应改变“送给模型的上下文”，不应删除“用户的历史存档”；这是与对照工具的核心差距之一。

**影响范围**: `lib/par_code_context.ml`、`lib/par_code_repl.ml`、`test/test_par_code_context.ml`、`test/test_par_code_repl.ml`、`CHANGES.md`、`docs/AGENTS.md`。

**回退方式**: 环境开关 `PAR_COMPACT_NON_DESTRUCTIVE=0` 回到旧行为一个版本；确认迁移无风险后移除。

## [2026-12-11] 会话树：价值判断先行，暂缓完整树

**Tag**: Decision

**变更前**: 计划把“会话树”列为下一代数据模型，候选方案为宿主最小树或上游消息级树。

**变更后**: 先做价值判断；结论是暂缓完整树。若未来出现真实需求，先实现最小切片（从第 N 条分叉 → 新会话 + parent/label metadata + `/sessions` 分组），再决定是否上游化。

**原因**: 无 issue、无用户请求；现有 `/sessions`+fork、checkpoint、`/undo`、`-c`、max-mode 已覆盖多数替代路径；完整树的存储/搜索/迁移成本高，且可能与未来的上游模型冲突。

**影响范围**: `docs/v0.19.0-GAP-PLAN.md` P6.1；无代码。

**回退方式**: 若用户确认要做，另立实施计划；本决策不阻塞其它批次。

## [2026-12-11] 扩展平台：先提需求 issue，不实现代码

**Tag**: Decision

**变更前**: 计划要求决定“暂不做代码插件”还是“启动扩展 API 设计”。

**变更后**: 在 `jcz2020/par-code` 提一条 feature issue，明确需求、边界与安全约束；本波次不实现任何代码扩展。

**原因**: 扩展平台是产品定位问题，且进程内扩展拥有宿主权限；先把需求与安全模型公开化，避免在代码里先做一个不可撤销的扩展点。

**影响范围**: GitHub issue（待回填链接）、`docs/v0.19.0-GAP-PLAN.md` P6.2；无代码。

**回退方式**: 关闭/改写 issue 即可；不影响 A–C 批次。

## [2026-12-11] 上游缺口：工具结果 preview 固定 500 字节

**Tag**: Gap

**变更前**: 宿主 TUI 展开工具行只能看到 `Tool_completed.result_preview`；引擎在 `core/engine.ml:1255-1257` 把超过 500 字节的结果截成前 500 字节 + `... (N bytes total)`。宿主自有结果可落盘 32K，但引擎内建（如 bash）结果没有完整入口。

**变更后**: 按项目规则在 `jcz2020/par` 报 issue，请求可配置 preview 上限或完整结果访问；等待上游修复，不在 par-code 侧自建替代存储。非破坏压缩经核实只需宿主 `~save:false` + 完整会话存档，不需要 SDK 配合，故不另报。

**原因**: “展开”看不到完整输出是真实的可用性缺口；按项目边界只报缺陷，不绕开。

**影响范围**: GitHub issue（待回填链接）、`test_par_code_tool_summary.ml`（如未来上游提供完整结果，补相应测试）；无代码。

**回退方式**: 若上游拒绝，记录决定并在 TUI 保留现有 excerpt 与磁盘路径提示；不建平行存储。

## [2026-12-11] issue 已建：#60 扩展需求、#46 上游 preview

**Tag**: Record

**变更前**: 2026-12-11 的决策只写了“将提 issue”，没有编号。

**变更后**: par-code 扩展平台需求为 https://github.com/jcz2020/par-code/issues/60；上游工具结果 preview 缺口为 https://github.com/jcz2020/par/issues/46。会话树仍按价值判断暂缓，未建 issue。

**原因**: 把公开讨论入口固定下来，后续评论与验收能回到同一编号。

**影响范围**: `docs/v0.19.0-GAP-PLAN.md`、`docs/DECISIONS.md`；无代码。

**回退方式**: 若需求否决不实现，关闭对应 issue 并保留记录。

## [2026-12-11] 安装、升级与发布：staging、校验和、测试门

**Tag**: Fix

**变更前**: 安装器直接解压到 `PREFIX/bin` 并原地覆盖；macOS zip 多一层目录导致 `par` 找不到；缺校验和时只告警继续；HTTP 206 被当作失败；源码升级执行未校验的 tag 归档；相对符号链接按 cwd 解析；`--uninstall` 猜 `~/.par/bin`；release 不跑测试、dispatch 可用任意 ref/版本发布。

**变更后**: 安装器先解压到 `PREFIX/bin/.par-stage.<pid>`，备份旧 binary/库，`par --version` 冒烟通过后才落位，失败完整回滚；macOS 包自动拍平一层；缺校验和默认拒绝（`--allow-no-checksum` / `PAR_ALLOW_NO_CHECKSUM=1` 才继续），`checksums.txt` 同时接受旧式裸哈希与新式“哈希 + 文件名”；接受 206 续传；源码升级下载 release 源码包并校验发布的 SHA-256，校验通过才解压；符号链接按链接所在目录解析并 realpath；`--uninstall` 用运行中的可执行路径；release 新增 `verify` job（tag/input 必须等于 `dune-project`，dispatch 仅限 `refs/heads/main`，跑 build + `dune runtest`），Linux 产物解包后跑 `par --version`，macOS 产物解压后同样冒烟。

**原因**: 交付链的承诺是“装上去的确实是这个版本、失败不动旧版本”；原实现把下载、解压、覆盖、发布各自当作独立步骤，任一步失败都可能留下半套文件或发布未测试的树。

**影响范围**: `scripts/install.sh`、`scripts/checksums.sh`、`scripts/build-macos.sh`、`scripts/docker/linux-bundle.Dockerfile`、`.github/workflows/release.yml`、`lib/par_code_upgrade.ml|.mli`、`bin/main.ml`、`test/test_par_code.ml`、`test/integration/lib/installer_test.sh`、`test/integration/cli/upgrade_test.sh`。

**回退方式**: 安装器保留旧版本脚本一个 release；发布门是独立 job，可先降为 warn；源码升级可临时设 `PAR_UPGRADE_FORCE_SOURCE=1` 走安装器兜底。

## [2026-12-11] 密钥与权限：最小可见、deny 优先、ask 失败关闭

**Tag**: Fix

**变更前**: `~/.par` 0755，`config.json`/`par.db`/`history` 0644；`config show` 泄露 key 的前后各 4 位；向导把完整 key 作为默认值回显；用户级 `allow` 可遮项目 `deny`；非 bash 工具的 `ask` 规则静默放行；goal 激活时 `ask` 升级为 `auto_project` 无提示；配置浮点字段只接受 `Float`，解析失败统一显示“No config found”。

**变更后**: `~/.par` 0700，配置/数据库/历史/payload 0600（已有文件在访问时修复）；key 一律显示 `****`，`api_base`/`db_uri`/embedding URL 的 userinfo 脱敏；向导留空保留旧 key、不回显；`decide` 先找任意 `Deny` 再按首条命中；非 bash 的 `ask` 返回 Block；goal 升级只提示一次；`get_f`/`get_of` 接受 Int，`load` 记录具体解析错误并由 `config show` 显示。

**原因**: 本地密钥和审批弹窗是用户唯一能看见的安全边界；把“看过并同意”降级成“默认允许”或把密钥写进终端历史，都会让边界名存实亡。

**影响范围**: `lib/par_code_config.ml`、`lib/par_code_config_wizard.ml`、`lib/par_code_memory.ml`、`lib/par_code_permissions.ml`、`lib/par_code_repl_io.ml`、`lib/par_code_setup.ml`、`bin/main.ml`、`README.md`、`test/test_par_code_config.ml`、`test/test_par_code_permissions.ml`。

**回退方式**: 权限位可用显式 `chmod` 修复脚本回退；key 掩码/URL 脱敏是纯展示，可单独回退；`ask` 的 Block 可改回 Allow 一个版本，但不回退到用户 allow 遮 deny。

## [2026-12-11] TUI 正确性：单绘制者、重放边界、硬件光标与有界索引

**Tag**: Fix

**变更前**: 回合中 backend sink 与 ticker 都可能写 Notty；`pending_block` 每帧新建记录，`bx_rev` 永远为 0，缓存无法命中；`/sessions` 固定 20 条且重放只显示 user/assistant 文本，工具/系统消息静默消失；composer 从不调用 `Term.cursor`，macOS 输入法预编辑没有硬件光标（#59）；长审批 footer 丢掉 Enter=拒绝；复制 toast 声称已复制；`@` 首次索引同步扫全树。

**变更后**: 回合/命令 ticker 活跃时只有 ticker 绘制，sink 只 append；pending 工具块使用 `t.pending_bx` 稳定记录，行/展开变化才 bump `bx_rev`；`/sessions N`（上限 200）可加载更多，重放后报告“N message(s) contain tool/system content not replayed”；composer 按 `scroll_before` 计算硬件光标并在 `Term.image` 后调用 `Term.cursor`，modal/picker/search 隐藏；长审批 footer 以 `[enter] deny` 开头；toast 改为 “sent N characters to the clipboard”（不声称终端已采纳）；`@` 索引改为可恢复的 `file_scan`，每次按键/pump 最多处理 200 项，点文件纳入、构建/依赖目录跳过。

**原因**: 双绘制会在 macOS 冻结整屏；缓存键永远为 0 让长回合每帧重排；静默省略工具消息会让用户把旧会话当成完整上下文；IME 预编辑没有硬件光标是输入法不可用的结构性原因；同步扫盘会在首次 `@` 时卡住 composer。

**影响范围**: `lib/par_code_screen.ml|.mli`、`lib/par_code_repl.ml`、`lib/par_code_session.ml|.mli`、`lib/par_code_ui.ml`、`bench/`、`scripts/bench-frame.sh`、`test/test_par_code_screen.ml`、`test/test_par_code_session.ml`。

**回退方式**: 逐项独立；单绘制者可用 sink 直接 render 回退（不推荐），`/sessions` 限制/重放提示与 `@` 扫描可单独回退；硬件光标在 `Term.cursor` 调用处可禁用。macOS 真机验证仍走 #59 issue 评论，不在宿主侧假设已通过。

## [2026-12-11] v0.19.0 发布被 PAR × camlpdf 2.9.4 兼容性阻塞

**Tag**: Gap

**变更前**: main 已推送 `51a332f`；CI run https://github.com/jcz2020/par-code/actions/runs/48864649450 在 ubuntu-22.04 与 ubuntu-24.04-arm 上编译 PAR 0.18.1-beta.20261201 失败：`lib/documents/pdf_loader.ml:59` 把 `Pdf.pdfobject list` 当成 `Pdf.pdfobject`，opam 选中 camlpdf 2.9.4；macOS job 仍排队。

**变更后**: 按项目边界只向上游报缺陷，不在 par-code 修改 PAR、不自建 PDF 解析替代，也不静默 pin 依赖；发布暂停在 tag 之前，等 PAR 修复并发版后重跑 main CI 再打 v0.19.0。是否临时固定 camlpdf 作为构建锁，作为待决策 issue 交给用户拍板。

**原因**: 这是上游 PAR 与依赖 API 漂移，不是本批 par-code 代码错误；在宿主侧绕开会把上游缺陷盖住，违背本项目作为 PAR 验证案例的边界。

**影响范围**: `docs/DECISIONS.md`；无 par-code 代码改动；上游 issue（待回填链接）与待决策 issue（待回填链接）。

**回退方式**: 若上游拒绝/延迟，用户可选择 pin camlpdf 或暂缓发布；仍不修改 PAR 仓库。

## [2026-12-11] 待决策与上游缺陷 issue 已建：#61、#62、#47

**Tag**: Record

**变更前**: 会话树结论仍只在计划里标“待确认”；v0.19.0 的 camlpdf/PAR 阻塞还没有 GitHub 讨论入口；上游 issue 链接待回填。

**变更后**: 会话树待决策为 https://github.com/jcz2020/par-code/issues/61；v0.19.0 发布阻塞/路径待决策为 https://github.com/jcz2020/par-code/issues/62；上游 camlpdf 2.9.4 兼容缺陷为 https://github.com/jcz2020/par/issues/47。

**原因**: 把需要用户拍板的事项从聊天移到公开、可追踪的 issue；上游缺陷按项目规则单独报给 PAR，不在宿主侧绕开。

**影响范围**: `docs/DECISIONS.md`、`docs/v0.19.0-GAP-PLAN.md`（链接回填）；无代码。

**回退方式**: 若 issue 被关闭/合并，保留本记录；不涉及代码回滚。

## [2026-12-11] 安装器 --from-source 待决策 issue #63

**Tag**: Record

**变更前**: P3 review 指出 scripts/install.sh 的 --from-source 仍走 git clone，没有源码包 SHA-256；它是已知限制，但没有独立讨论入口。

**变更后**: 待决策 issue 为 https://github.com/jcz2020/par-code/issues/63，选项为保持现状 / 新 tag 优先源码包校验并旧 tag 回退 / 全面改用源码包。

**原因**: 这是安装器源码路径的工程取舍，不是当前 v0.19.0 发布阻塞；放到 GitHub 上与 #62 分开拍板。

**影响范围**: `docs/DECISIONS.md`、`docs/v0.19.0-GAP-PLAN.md`；无代码。

**回退方式**: 若决定不改，关闭 #63 并保留记录。

## [2026-12-12] PAR v0.18.2-beta.20261212 修复 camlpdf 2.9.4，恢复 v0.19.0 发布

**Tag**: Dependency

**变更前**: PAR `v0.18.1-beta.20261201` 与 camlpdf 2.9.4 的 `Pdfops.Op_TJ` 类型不兼容，main CI run 48864649450 在 Ubuntu x64/arm64 失败；PAR #47 已报，v0.19.0 停在 tag 之前。

**变更后**: 上游发布 `v0.18.2-beta.20261212`，`pdf_loader` 按 `Pdf.pdfobject list` 处理 `Op_TJ`，并要求 `camlpdf >= 2.9.4`。par-code 将 dune-project 地板、CI/release pin、Dockerfile pin 与相关测试/注释同步到该 tag；重跑 main CI 后再决定打 v0.19.0 tag。

**原因**: 这是 #47 的正式上游修复，按项目边界应通过升级 PAR pin 跟进，而不是在 par-code 侧绕开或临时 pin camlpdf。

**影响范围**: `dune-project`、`.github/workflows/ci.yml`、`.github/workflows/release.yml`、`scripts/docker/linux-bundle.Dockerfile`、`lib/par_code_upgrade.ml|.mli`、`test/test_par_code.ml`、`AGENTS.md`；`par_code.opam` 由 dune 重新生成；无 schema/CLI 变更。

**回退方式**: 若新 tag 回归，回退本提交并重新 pin `v0.18.1-beta.20261201`（需同时把 camlpdf 约束回 2.9.x）；不在 PAR 仓库修改代码。

## [2026-12-12] #64：空 composer placeholder 移出 IME 光标行，tail overlay 留在终端层

**Tag**: Fix / Gap

**变更前**: 空 composer 的 `Ask anything · /help for commands` 画在输入行，正好占着硬件 IME 光标；终端把拼音预编辑串画在光标上时，后半段 placeholder 和光标后已有文本会被盖住。

**变更后**: placeholder 只在 composer 顶边框显示；空输入行只画 prompt 和光标。tail 遮挡不拆行、不藏字，作为终端层 preedit overlay 限制记录在 #64；不在 PAR 或终端仓库改代码，也不向外部仓库提 issue。

**原因**: 终端 IME preedit 不向应用发送 composition 事件或宽度，应用层无法知道 preedit 的实际覆盖范围。对照主流 CLI/TUI 实现，应用层只同步真实光标（#59 已做），没有解决 tail overlay 的先例；终端自身的编辑器把 preedit 作为 display-only 插入并平移后续内容，说明完整修法在终端视图层。

**影响范围**: `lib/par_code_screen.ml`、`test/integration/repl/startup_test.sh`、`CHANGES.md`、`docs/DECISIONS.md`；无 schema/CLI/依赖变更，无外部仓库改动。

**回退方式**: 回退本提交即可恢复输入行 placeholder；#64 继续保持 open，等终端层行为改变或终端修复后复验。

## [2026-12-12] #63 B：源码安装优先校验 release source.tar.gz

**Tag**: Delivery / Security

**变更前**: `scripts/install.sh --from-source` 只按 tag `git clone`，依赖 TLS + tag ref，没有源码包字节校验；release 的 source `.sha256` 还是裸哈希，`checksums.txt` 的源码行无法被 `sha256sum -c` 直接使用。

**变更后**: 新 tag 优先下载 `par-<tag>-source.tar.gz`，用随资产发布的 SHA-256 校验后解压、构建；没有源码包的旧 tag 回退 `git clone --branch <tag>`，并打印明确的 `source not checksum-verified` 警告。release 的 source `.sha256` 改为标准 `hash  filename`，`checksums.txt` 每行都有文件名。

**原因**: #63 的 B 方案在不破坏旧 tag 安装的前提下，把新 release 的源码安装绑定到可验证的字节；旧 tag 没有 source 资产，只能保留 tag 级回退并显式告知未校验。

**影响范围**: `scripts/install.sh`、`.github/workflows/release.yml`、`test/integration/lib/installer_test.sh`、`CHANGES.md`；无 PAR 变更、无外部 issue。

**回退方式**: 回退本提交即可恢复仅 git clone 的旧路径；已发布的新 tag 资产不受影响。


## [2026-12-13] v0.20.0 多模型提供商：profiles + 路由 llm service；OpenCode Go 等上游 header 能力

**Tag**: Feature / Gap

**变更前**: 配置只有一套 `provider/api_base/api_key/model`；`/model` 只能换同一 endpoint 的模型名，换供应商要手工改 JSON 并重启。OpenCode Zen 的 OpenAI 兼容端点可直接用，但 OpenCode Go 网关（`https://opencode.ai/inference/go/v1`）对每个请求都要求 `x-opencode-session` 头，否则返回 `400 MissingSessionID`（2026-12-13 实测，listing 与 chat 均如此）；PAR 的 `Openai_provider`/`Anthropic_provider` 只发送固定的 auth/Content-Type 头，`Types.Custom {headers;…}` 只有声明、没有实现。

**变更后**: `~/.par/config.json` 新增 `providers` 档案数组（name/api/api_base/api_key/models/model），顶层字段继续同步，旧配置读取时合成单档案；宿主实现路由 `llm_service`，按 `model_config.provider = Custom <profile>` 把每次请求分发给对应 provider 客户端。新增 15+ 内置预设（openai/anthropic/ollama/opencode/opencode-anthropic/opencode-go/opencode-go-anthropic/openrouter/deepseek/moonshot/zai/bigmodel/groq/mistral/xai/minimax/gemini/custom），`/model` 显示 `profile/model` 并原地切换，`/provider` 切档案，`par config set provider|models` 与向导可增删档案。OpenCode Go 预设保留并标注依赖上游 header 能力；按项目边界向 `jcz2020/par` 报 issue #48，par-code 侧不写代理/自建 provider 绕行。

**原因**: PAR 的 `llm_service` 每次请求都携带完整 `model_config`，宿主路由不需要重建 Runtime，也不改变 PAR 的 provider wire 行为；多档案是“多供应商 + 会话内切换”的最小完整模型。OpenCode Go 的阻塞点是上游缺少自定义请求头能力，属于 PAR 能力缺口而不是 par-code 的配置问题，按 ANTI-PATTERNS #1 只能报上游并等待发版。

**影响范围**: 新增 `lib/par_code_providers.ml|.mli`；改 `par_code_config`/`par_code_setup`/`par_code_repl`/`par_code_config_wizard`/`par_code_ui`、`docs/v0.20.0-multi-provider.md`、`test/`；`~/.par/config.json` 增加 `providers`（对旧版是忽略字段）；无 DB schema 变更；无 PAR 代码改动。

**回退方式**: 清空 `providers` 即回到顶层单 provider 行为（`profiles` 会合成一个档案）；代码级回退本批提交并删除新模块即可，config 顶层字段始终与当前档案同步，旧版 par 可直接读取。

## [2026-12-13] v0.20.0 review 修复：档案权威方向、会话内新建档案、跨档案隔离、ollama key

**Tag**: Fix

**变更前**: review 发现四类可复现缺陷：(1) `sync_active` 同时承担“档案→顶层”和“顶层→档案”，加载时用顶层旧值覆盖手改的 `providers[]`；(2) `/provider <未配置预设>` 把 `预设/模型` 当模型名写到旧档案，`set_model` 与路由器都只认启动快照；(3) 切到无模型预设时 model/models 继承上一档案，`/model` 出现错前缀；(4) ollama 预设空 key 使 embedding/provider 创建在启动时报 `api_key must not be empty`。向导/决策还声称能删档案但未实现。

**变更后**: 拆成两个方向——`sync_active` 只做档案→顶层（load/save 用），`mirror_to_active`/`set_active_model` 只在显式 CLI 编辑后把顶层改动写回当前档案；路由器的 profiles 改为可变引用，`set_model` 从磁盘读取当前配置后再切换，`/provider` 先保存新档案再重新注册；跨档案不再继承 model/models；无模型预设启动时报 `Provider 'x' has no model`；`effective_api_key` 对 Ollama 给占位 key；向导支持删除档案、自定义端点选协议，`par config set api` 可改协议。

**原因**: 档案是唯一真源，顶层字段只能是镜像；否则手改 JSON 与“providers 权威”的文档承诺互相矛盾。会话内新建档案必须让路由器看到同一份配置，否则状态栏/请求落点会与实际档案不一致。ollama 本地服务不校验鉴权，PAR 的 OpenAI 客户端却拒绝空 key，占位值是宿主侧最小且不改变 wire 行为的修法。

**影响范围**: `lib/par_code_config.ml`、`lib/par_code_providers.ml|.mli`、`lib/par_code_setup.ml`、`lib/par_code_repl.ml`、`lib/par_code_config_wizard.ml`、`test/test_par_code_config.ml`、`test/test_par_code_providers.ml`、README/CHANGES/计划文档；无 PAR 代码改动，OpenCode Go 仍等上游 #48。

**回退方式**: 回退本批提交回到 review 前的 v0.20.0 工作区；`providers` 字段与顶层镜像格式未变，配置无需迁移。

## [2026-12-13] PAR v0.20.0-beta.20261213：Custom provider 头 + opencode-go 打通

**Tag**: Dependency / Feature

**变更前**: PAR pin `v0.18.2-beta.20261212`；`Custom` provider 只有类型声明没有实现，provider 请求不能带自定义 header。OpenCode Go 网关要求每个请求带 `x-opencode-session`，par-code 侧只能把 Go 预设标成不可用并等上游。

**变更后**: pin 升到 `v0.20.0-beta.20261213`（dune-project:34、ci.yml:45、release.yml 两处、docker/linux-bundle.Dockerfile:100；install.sh/build-macos.sh 仍从 dune-project 解析）。profiles 新增 `headers` 与 `session_header`；路由对带 header/session 的档案用 `Types.Custom`（openai/anthropic 两种 request_format），auth 以静态头注入（`Authorization`/`x-api-key`，用户头优先）；`session_header` 由 `Par.Http_headers.with_headers` 绑定（每个 runtime 一个 id，随请求发送、不落盘）。`opencode-go`/`opencode-go-anthropic` 预设直接可用。宿主补上 PAR 0.20 的 `load_tool_result_fn` 与 `runtime_config.tool_result_preview_chars`。

**原因**: #48 已在 PAR v0.20.0 发布，按项目边界通过升级 pin 跟进，不在 par-code 侧写代理或自建 provider。per-invoke session header 是上游提供的能力，固定静态 header 只是其中一档。

**影响范围**: `dune-project`、CI/release pin、Dockerfile、`lib/par_code_providers.ml|.mli`、`lib/par_code_config.ml`、`lib/par_code_config_wizard.ml`、`lib/par_code_setup.ml`、测试与文档；无 DB schema 变更，无 PAR 代码改动。

**回退方式**: 把 pin 与 `Custom` 分发回退到 0.18.2 前，并移除 profile 的 headers/session_header 字段；Go 预设会重新变为不可用，其他预设不受影响。


## [2026-12-13] 流式推理摘要只保留一条：忽略空 reasoning/空 content 交错

**Tag**: Fix

**变更前**: `render_llm_chunk` 对每个 `Text_delta` 都关闭 thinking 窗口，对每个 `Reasoning_delta`（包括空串）都开新窗口。DeepSeek 风格网关会在 content delta 上附带 `reasoning_content: ""`（实测：`R:"" + C:"…"` 交错），于是每次内容分片都重新开窗、关闭时各打一行，最终出现多条 `✻ 用户说…`/`✻ thinking · 0s` 碎片。

**变更后**: `backend` 增加 `answer_started`：空 reasoning delta 不渲染也不开窗；答案文本开始后到达的推理碎片不再开新窗口；空标题不打印；`Tool_call_start` 与 `flush_markdown` 重置标记，使同一回合的多次 LLM 调用仍各有一条摘要。单测用 `R:""`+content 交替与迟到的非空推理断言只出现一条 ✻。

**原因**: 摘要是给用户看“模型想了什么方向”，每个流分片刷一行既不是信息也不可读；空 delta 是网关心跳，不是模型思考内容。

**影响范围**: `lib/par_code_ui.ml`、`test/test_par_code_ui.ml`；只影响 TUI 渲染，不改会话内容、协议或数据库。

**回退方式**: 回退本提交即可恢复逐 delta 的旧行为（碎片行会回归）。

## [2026-12-13] v0.20.1 升级下载加固：内置失败后 curl HTTP/1.1 分段续传

**Tag**: Fix / Delivery

**变更前**: `par upgrade` 预编译包只走内置 cohttp 下载，失败重试 3 次；移动网络下 release CDN 会反复 RST/截断（0.18.12 → 0.20.0 实测：6 MB 后 connection abort、DNS 失败、connection closed by peer），单流长连接每次从头重来，最终升级失败。安装器自己的 curl 也同样在 HTTP/2 长流上被重置。

**变更后**: 内置下载失败（或 `PAR_UPGRADE_FORCE_CURL=1`）时，回退到系统 `curl`：HTTP/1.1、1 MB Range 分片、每片最多 5 次重试、逐片打印进度，最后校验发布 SHA-256；`.sha256` 获取也有同样回退。任一方式成功都继续原有原子替换与精确版本冒烟。

**原因**: 官方资产与 checksum 本身没问题（分段拉取后 SHA 与 checksums.txt 一致），失败点在长连接的传输层；把“可恢复的单位”从整包缩小到 1 MB，是这份网络环境下唯一稳定通过的路径，同时保留内置下载作为首选。

**影响范围**: `lib/par_code_upgrade.ml`（新增 `curl_segmented_download` 与两处回退）、`CHANGES.md`、版本 0.20.1；无协议/schema/配置格式变更，无外部依赖新增（curl 可选，缺失则保留原错误）。

**回退方式**: 回退本提交即恢复纯内置下载；`PAR_UPGRADE_FORCE_CURL` 不再生效。

## [2026-12-14] v0.20.2 配置体验：connect 默认路径，advanced 单独入口

**Tag**: Product / UX

**变更前**: `par config`（无参数）把提供商、密钥、端点、模型和全部高级字段塞进一次长问答；密钥在终端回显，base/model 需要手输；没有 `connect/list/use/remove`；TUI 只能切换已有档案；`par config show` 默认倾泻所有字段。opencode 的 `/connect` + `auth login/list/switch/logout`、Codex 的 onboarding 表单（secret 用圆点掩码、Bedrock/GCP 等高级 provider 单独一路）、Gemini 的“先选认证方式”都把默认连接和高级设置分层。

**变更后**: `par connect` 成为默认入口：编号预设、密钥不回显、端点/模型回车默认、保存即激活，并支持 `list/use/remove`；`/connect` 在 TUI 内复用 picker 与掩码 composer；`par config` 变成短摘要+菜单，`par config advanced` 才询问高级字段，`par config show` 默认摘要、`--all` 保留全量；旧配置和 `config set` 继续可用；手填 Go 端点也会推断 `x-opencode-session`。

**原因**: 默认路径应该只问“用哪家、密钥是多少”，其余都能从预设得到；把 40 个 tuning 问题放进首次配置既劝退用户，也让密钥/端点手输这类真正需要输入的内容失去焦点。按成熟工具的源码行为分层，而不是继续给旧向导打补丁。

**影响范围**: 新增 `lib/par_code_connect.ml|.mli`；修改 `lib/par_code_config.ml`（profile helpers/summary）、`lib/par_code_config_wizard.ml`（advanced-only）、`lib/par_code_screen.ml`（`read_line ~secret`，掩码且跳过历史/回显）、`lib/par_code_ui.ml`（commands/read_secret）、`lib/par_code_repl.ml`（`/connect`）、`bin/main.ml`（connect 组、config 菜单/advanced/show --all）；更新 README/CHANGES/AGENTS/计划文档。配置 JSON 格式不变，无 DB/schema 变更。

**回退方式**: 回退本批提交；配置格式未变，旧 `providers` 文件仍可直接加载。若仅需恢复旧向导入口，可把 `par config` 默认 term 指回 `run_wizard ()`，`par connect` 与 `/connect` 不依赖该入口。

## [2026-12-14] v0.20.2 模型目录：API 获取、默认模型选择、启动异步刷新

**Tag**: Product / Data

**变更前**: `par connect` 让用户手输 `Model`，`models` 也是可手填的列表；空模型没有校验，预设无内置模型时会保存一个无法使用的默认模型。`/model` 只依赖当前会话的 listing，启动后切换 provider 看不到其他 provider 的最新模型。

**变更后**: 连接时按 profile 的 endpoint/key 调 `list_models_for_profile`，CLI 用编号列表、TUI 用 picker 选择默认模型；`models` 保存 API 返回的目录（失败时才保留 seed），`model` 必须非空；`custom` 的 base 必须显式提供。目录缓存在 `~/.par/models-cache.json`（0600），交互启动由 detached child 在后台刷新所有已配置 provider；`/model` 合并缓存。`PAR_NO_MODEL_REFRESH=1` 可关闭后台请求。

**原因**: 模型名迭代快，手填既容易错也很快过期；用 provider 的 `/models` 作为目录来源、把默认模型的选择交给用户，才是可维护的默认流程。启动刷新使用独立进程，避免 TUI 主 fiber 在 `Unix.select` 时空转等网络，也避免后台写 `config.json` 覆盖用户选择。

**影响范围**: 新增 `lib/par_code_model_cache.ml|.mli`；`lib/par_code_providers.ml|.mli` 增加单 profile listing；`lib/par_code_connect.ml|.mli`、`lib/par_code_repl.ml`、`bin/main.ml` 接入；集成 harness 默认 `PAR_NO_MODEL_REFRESH=1`。不改变 `config.json` schema，缓存不含密钥；无 DB/schema 变更。

**回退方式**: 回退本批提交即可恢复手输模型；`models-cache.json` 可删除，配置仍能加载。若只想关闭后台请求，设 `PAR_NO_MODEL_REFRESH=1`，不改缓存/配置格式。

## [2026-12-14] 中断恢复 UX：宿主可操作性先修，恢复语义缺口回到 PAR

**Tag**: Product / UX / PAR boundary

**变更前**: 启动 warning 只是 transcript 文本，用户必须记住 `/resume discard`；discard 在部分删除失败时仍清空 host orphan 列表；`/resume` 同步调用 `Runtime.recover_invoke`，没有 progress ticker、工具事件、标准取消或阶段反馈。SDK 只暴露 `(invoke_id, agent_id)`，没有稳定更新时间、inspect、原子的 Runtime-aware discard、restore-only，且取消恢复会删除 checkpoint。

**变更后**: par-code 先实现当前 SDK 能保证的部分：可点击/快捷键操作的 recovery action strip、会话内 Hide、带确认的 discard、部分失败保留、多个 orphan 的 picker，以及 Continue 的进度/工具事件和标准回合收尾。更深的能力不在宿主侧绕过 checkpoint；按 PAR 边界提交 issue，等上游提供 orphan 元数据、`inspect_orphaned_invoke`、`restore_orphaned_invoke`、`discard_orphaned_invoke` 与 `recover_invoke` 的 keep-on-cancel 后，再接入 Restore only 和可暂停恢复。

**原因**: 本地读取一个数百 KB checkpoint 只需几十毫秒，慢的主体是恢复后重新请求大上下文模型；只有把“恢复会话”和“继续执行任务”拆开，才能同时解决慢与不可控。直接操作 SQLite 或抛异常模拟取消会让 Runtime orphan/lease 与数据库分叉，掩盖 PAR 的真实能力缺口，违反项目作为验证案例的边界。

**影响范围**: `lib/par_code_recovery.ml|.mli`（新）、`lib/par_code_repl.ml`、`lib/par_code_screen.ml|.mli`、`test/dune`、`test/test_par_code_recovery.ml`（新）、`test/test_par_code_repl.ml`、README/CHANGES/AGENTS；同时向 `jcz2020/par` 提交恢复元数据/原子清理与 restore-only/keep-on-cancel 两个 issue。无 DB schema 或配置格式变更。

**回退方式**: 删除 recovery action strip 的启动接线并恢复旧 `resume_hint` warning；新模块和测试可整体移除，checkpoint 数据格式不受影响。PAR issue 保持为跟踪记录，不需要回滚外部仓库。

## [2026-12-14] PAR v0.21.0：恢复元数据、restore-only、keep-on-cancel 接入

**Tag**: Dependency / UX

**变更前**: PAR pin 为 `v0.20.0-beta.20261213`；宿主只能拿到 `(invoke_id, agent_id)`，discard 通过 persistence service 直接删 checkpoint，Continue 没有安全取消，恢复列表无法显示 age、context、stale 或审批状态。

**变更后**: pin 升到 `v0.21.0-beta.20261214`（dune-project、CI、release 两处、Linux bundle；install/build-macos 继续从 dune-project 解析）。启动改用 `list_orphaned_invoke_infos`，banner/picker 显示 age、7 天 stale、context estimate 和 `Interrupted` / `Awaiting_approval`；`/resume restore` 走 `restore_orphaned_invoke`，只恢复会话和 session、不执行模型/工具；Continue 使用 cancellation token + `on_cancel:\`Keep_checkpoint`，取消后保留 banner 和 checkpoint；discard 改用 `Runtime.discard_orphaned_invoke` 原子清理 checkpoint/approval/lease/orphan。`persistence_service` 补 `delete_invoke_state_fn`，删除旧的宿主 persistence ref。

**原因**: 上游已经把恢复生命周期收进 Runtime，宿主继续维护自己的删除路径会形成双状态；metadata 和 keep-on-cancel 也让 picker、Restore only、慢请求取消可以按真实状态工作，而不是靠推断。

**影响范围**: `dune-project`、CI/release/Docker pin、`lib/par_code_setup.ml`、`lib/par_code_recovery.ml|.mli`、`lib/par_code_repl.ml`、`lib/par_code_screen.ml|.mli`、相关测试与文档。无 DB/config schema 变更；旧 `list_orphaned_invokes` 保持兼容但宿主不再使用。

**回退方式**: 把 PAR pin 和恢复调用回退到 v0.20.0 版本；checkpoint 数据无需迁移。宿主需恢复 persistence-service discard 和旧 warning 路径，Restore only/keep-on-cancel 随之不可用。

## [2026-12-16] v0.20.3 普通用户评估：问题入账并分流 issue

**Tag**: Record / Audit

**变更前**: 2026-12-16 的 v0.20.3 普通用户视角评估发现宿主与 PAR 上游缺陷，只存在于会话报告，没有仓库记录和 GitHub 讨论入口。

**变更后**: 新增 `docs/v0.20.3-ordinary-user-audit.md` 完整记录评估基线、功能/体验缺陷、已验证项、未覆盖范围与 embedding 定位；宿主缺陷提交 par-code #70-#82，上游缺陷提交 PAR #51（流式 EOF 误判成功）与 #52（find/grep 忽略 .gitignore）；现有 #69 只覆盖 MCP 重启提示，本轮文档/配置缺口另立 #81。本轮只记录与立项，不修改代码。

**原因**: 把评估结论变成可追踪的仓库记录与 issue；宿主问题留在 par-code，PAR 上游根因按项目边界只报缺陷，不在宿主绕开或自建替代实现。

**影响范围**: `docs/v0.20.3-ordinary-user-audit.md`（新）、`docs/DECISIONS.md`；无代码、依赖、配置或数据库变更；工作区记录尚未提交。

**回退方式**: 删除新增文档与本节记录即可；已提交的外部 issue 保留为跟踪记录，不随代码回退。

## [2026-12-16] 空 key 本地端点与可选 embedding（#71）

**Tag**: Fix / Provider / Memory

**变更前**: 配置 `api_key: ""` 指向无需鉴权的 OpenAI 兼容本地端点时，`par ask` 在启动阶段报 `Error creating embedding provider: Invalid input: api_key must not be empty` 并退出 1；即使未配置 `embedding_model` 也无条件创建 embedding 服务。OpenAI 兼容 profile 的空 key 会被当作空 Bearer 发送。

**变更后**: `Par_code_providers.make_llm_service` 对空 key 的 OpenAI 兼容 profile 改走 PAR `Custom` transport（不发送 `Authorization` 头，显式 headers/session_header 仍保留）；Ollama 继续用 `ollama` 占位 key 走 Openai 客户端；`Par_code_connect.validate_profile` 对使用默认端点的已知预设要求 key（输入或预设环境变量），缺失时在保存前报出 provider 与 env var 名称，非默认本地 base 和 `custom` 仍可空 key；`Par_code_setup` 的 `make_embedding_service_result` 改为返回 result，`embedding_model` 未配置或创建失败时使用 `disabled_embedding_service`，内存层拿不到 embedding_fn 时只做关键词检索。配置了 embedding 但失败时打印 warning 并继续启动。

**原因**: 本地模型端点通常不鉴权，聊天启动不应依赖 embedding；语义记忆是增强项，缺 key 或端点不支持时降级为 FTS/子串检索而不是阻断主流程。

**影响范围**: `lib/par_code_providers.ml`、`lib/par_code_setup.ml`、`lib/par_code_connect.ml|.mli`、`test/integration/lib/openai_mock.py`、`test/integration/cli/keyless_provider_test.sh`、`test/test_par_code_config.ml`、`test/test_par_code_providers.ml`、`test/test_par_code_setup.ml`；无配置或数据库 schema 变更。

**回退方式**: 恢复 OpenAI 兼容 profile 无条件使用 Openai provider（Ollama 占位 key 行为不变）与启动时强制创建 embedding 的逻辑，删除 `validate_key` 与 keyless 集成测试；已有 profile 配置不变。

## [2026-12-16] 自动加载用户与项目指令文件（#79）

**Tag**: Feature / Memory / Prompt

**变更前**: 仓库或用户目录里的 `AGENTS.md` / `CLAUDE.md` 不会进入模型上下文；项目规则只能每次手工粘贴，抓包确认请求里只有 system + user 两条消息。

**变更后**: 新增 `lib/par_code_instructions.ml|.mli`：依次读取 `~/.par/AGENTS.md`、`~/.par/CLAUDE.md`、项目根 `AGENTS.md`、项目根 `CLAUDE.md`，项目文件排在最后以在冲突时优先；跳过符号链接与二进制文件，单文件 32 KiB、总计 64 KiB 上限并按 UTF-8 码点截断；渲染成 system-prompt appendix 同时接入 TUI 与单次问答路径，`/health` 列出实际加载的文件路径（未加载时显示 `Instructions: none`）。

**原因**: 强记忆的第一层是仓库自己的规则；用户级规则提供默认，项目级规则必须能覆盖它。加载必须可预期、有上限、可观测，不能静默截断或读入任意链接/二进制。

**影响范围**: 新增 `lib/par_code_instructions.ml|.mli`、`test/test_par_code_instructions.ml`、`test/integration/cli/instructions_test.sh`；`lib/par_code_repl_io.ml` 新增 `build_instructions_appendix`，`lib/par_code_repl.ml` 在 TUI 与 `run_single_shot` 的 appendix 拼接并扩展 `/health`；README/AGENTS 文档同步；不改变配置或数据库。

**回退方式**: 删除新模块与调用点，恢复只拼 memory appendix 的旧行为；删除/health 的 Instructions 行即可，不需要迁移数据。

## [2026-12-16] 完整检查点摘要与更保守的上下文估算（#74/#75）

**Tag**: Fix / Context / Compaction

**变更前**: 自动压缩只取 `checkpoint.entry.task` 一行，丢失 decisions/files/interfaces/open_threads；尚无检查点时摘要固定为 `Session in progress`。token 估算只按会话消息字节数除以 4，不含 system prompt 与工具 schema，中文按 3 字节/字只算约 0.75 token/字，导致 `ctx N%` 偏低且压缩触发过晚。

**变更后**: `Par_code_checkpoint.render_entry_brief` 输出完整五段摘要（空段省略）；`Par_code_repl_io.compaction_summary` 优先使用最新检查点全文摘要，无检查点时用 `Par_code_context.fallback_summary` 保留原始请求与最近用户消息。`Par_code_context` 改为 ASCII 4 字符/token、非 ASCII 2 token/codepoint，并新增 `request_overhead_tokens`（system prompt + 工具 schema）；`compact` 接受 `~overhead_tokens`，REPL 的状态栏 `ctx%`、压缩触发/压缩后估算、`/cost` 与压缩摘要统一计入该开销。

**原因**: 压缩的目的就是跨过长会话保留决策和待办，只留任务标题等于丢失记忆；估算必须覆盖实际发送的完整请求和 CJK 字节成本，否则中文或工具密集会话会在宿主不知情时超出上下文窗口。

**影响范围**: `lib/par_code_checkpoint.ml|.mli`、`lib/par_code_context.ml|.mli`、`lib/par_code_repl.ml`、`lib/par_code_repl_io.ml`、`test/test_par_code_checkpoint.ml`、`test/test_par_code_context.ml`、`test/integration/lib/openai_mock.py`；无会话/schema 变更。

**回退方式**: 恢复 `compaction_summary` 只取 task 的旧实现与 `token_estimate` 的单一 bytes/4 公式，去掉 `request_overhead_tokens` 调用；已持久化会话/检查点无需改动。

## [2026-12-16] TUI `/memory` 管理与中文记忆回退（强记忆评测）

**Tag**: Feature / Memory / TUI

**变更前**: TUI 里没有记忆管理入口，只能退出或另开终端敲 `par memory ...`。内存检索依赖 FTS5 unicode61：连续中文被当作单个 token，`缩进` 无法匹配 `项目使用两空格缩进`，中文查询返回空，提取器的去重也因 recall 为空失效；测试只覆盖脱敏的英文查询。

**变更后**: 新增纯模块 `Par_code_memory_ui.ml|.mli` 与 REPL `/memory [list [N] | search <query> | show <id> | forget <id> | export [path] | help]`：forget 先弹 y/n 确认，export 用临时文件 + rename 原子写（默认 `MEMORY.md`），`/help` 的 Continuity 组列出 `/memory`。`Par_code_memory.recall` 保留优先的 hybrid/FTS 检索，当结果为空时按空白切分 token 做参数化 `LIKE ... ESCAPE` 子串匹配（summary/content、按 project scope 隔离、按 usage/updated 排序并递增 usage_count）。新增 `test_par_code_memory_eval.ml` 覆盖重开持久化、项目隔离、中文子串召回、embedding 失败回退和索引注入，新增 `test_par_code_memory_ui.ml` 覆盖解析与渲染。

**原因**: 强记忆需要用户能看见、搜索、删除、导出被记住的内容；中文用户的关键词必须能被找到，且在没有向量服务时也不能失效。子串回退只读参数化查询并从 recall 公共入口进入，避免每个调用方各自打补丁。

**影响范围**: `lib/par_code_memory.ml`、`lib/par_code_memory_ui.ml|.mli`、`lib/par_code_repl.ml`、`lib/par_code_ui.ml`、`test/dune`、`test/test_par_code_memory_eval.ml`、`test/test_par_code_memory_ui.ml`；不改 FTS 表结构/schema；无版本号变更。

**回退方式**: 删除 memory_ui 模块与 `/memory` 分支及帮助项，恢复 `recall` 直接返回 `Sqlite_memory.search` 结果的实现；已有记忆数据不受影响。

## [2026-12-16] 零配置本地 embedding 探测与 vec0 随包分发（强记忆）

**Tag**: Feature / Provider / Memory / Packaging

**变更前**: `embedding_model` 默认空，语义记忆必须手工配置模型和 base；本机已运行的 Ollama / LM Studio / llama.cpp / vLLM 不会被发现。向量索引不记录 embedding 来源，切换模型、维度或端点后旧向量继续被复用；PAR 的 opam 安装和 par-code 发布归档没有携带 sqlite-vec 可执行扩展，运行时找不到 `vec0.so`/`vec0.dylib` 就静默或告警降级为关键词检索。

**变更后**: 新增 `Par_code_embedding.ml|.mli`：未配置 `embedding_model` 时启动按“配置的 embedding base → 活动 profile 的 loopback api_base → OLLAMA_HOST → 127.0.0.1 的 Ollama/LM Studio/llama.cpp/vLLM”顺序探测候选，只有真实 `/embeddings` 返回合法向量才采用该模型，并用响应向量长度作为 dimension；`PAR_EMBEDDING_AUTO_DETECT=off/false/no/0` 可关闭自动探测；检测失败、无源或创建服务失败只 warning 并保持关键词检索，`/health` 显示 origin/base/model/dimension/索引状态。`Par_code_memory.open_db` 在维度不匹配时 drop 并重建 vec0 表，`sync_embedding_index` 在 `par_code_embedding_state` 记录 base_url/model/dimension，来源变化时清空旧向量并重嵌所有记忆；vec0 不可用时告警并降级关键词写入/检索而不阻塞启动。`vendor/sqlite-vec/`（v0.1.9 源文件、头文件与许可证）由 `bin/dune` 用系统 `cc` 编译为可执行旁的 `vec0.so`（Linux）/`vec0.dylib`（macOS）；Dockerfile、build-macos、install.sh 源码安装、升级归档与卸载清单都携带该扩展。新增单测和 CLI/TUI 集成测试覆盖自动探测、显式禁用、OLLAMA_HOST、源/维度切换重建索引、缺 vec0 降级和 TUI `/memory search` 语义召回。

**原因**: 强记忆要把配置复杂度藏起来、把能力做成默认可用：用户机器已有本地 embedding 服务时不应再手工编辑 advanced 配置；语义索引必须能识别来源变化，否则模型/维度切换后旧向量会造成错误召回；sqlite-vec 是 PAR 记忆层的实际运行时依赖，只在开发机偶发现不足以让发布版和源码安装用户获得语义记忆。

**影响范围**: 新增 `lib/par_code_embedding.ml|.mli`、`vendor/sqlite-vec/`、`test/test_par_code_embedding.ml`、`test/integration/cli/embedding_auto_test.sh`、`test/integration/repl/embedding_health_test.sh`；`lib/par_code_setup.ml`、`lib/par_code_repl.ml`、`lib/par_code_memory.ml|.mli`、`bin/dune`、`scripts/install.sh`、`scripts/build-macos.sh`、`scripts/docker/linux-bundle.Dockerfile`、`lib/par_code_upgrade.ml`、`test/test_par_code_memory_eval.ml`、`test/test_par_code.ml`、`test/integration/lib/installer_test.sh`；README/AGENTS/CHANGES 同步；无配置 schema 或版本号变更。

**回退方式**: 删除 `Par_code_embedding` 模块与启动自动探测分支、移除 `vendor/sqlite-vec`/`bin/dune` 编译规则和打包脚本里的 `vec0` 条目；恢复 `open_db`/`sync_embedding_index` 的旧行为并删除 `par_code_embedding_state`（或直接忽略该表，旧库仍可被 FTS 读取）；用户已有配置无需迁移。

## [2026-12-17] 内置本地 embedding 服务前，先补 PAR 的独立 embedding provider

**Tag**: Feature / PAR boundary

**变更前**: PAR v0.21.0-beta.20261214 的 `runtime_config.llm_providers` 把 embedding 配置绑在聊天 LLM provider 上：只有 `Openai` 带 `embedding_model`，`Ollama` 没有 embedding 模型字段，`Anthropic`/`Custom` 也不能作为独立 embedding 来源；配置式初始化从主 LLM provider 派生唯一 embeddings 服务。`Types.embedding_service` 虽是公开 record，但 `Openai_provider` 只导出 `to_llm_service`，没有对应的 embedding service 构造入口，宿主想让聊天和 embedding 使用不同 provider，只能自己另建 provider 并手拼 `{ embed_fn; close_fn }`。同时 `Sqlite_memory` 只保存固定维度，未记录当前 embedding 模型身份，也没有换模型后的重嵌入/重建入口。par-code 若为“内置 embedding 模型服务”把这些都做在宿主侧，会掩盖 SDK 的 provider 与记忆一致性缺口。

**变更后**: 不改 PAR 仓库，也不在 par-code 侧自建替代 provider 或本地推理实现。向 `jcz2020/par` 提交 issue，标题为 “Support independent embedding provider configuration (including local services)”，请求：把 embedding provider 与聊天 LLM provider 解耦，允许独立配置 endpoint/base URL、凭据或静态 headers、模型名与维度；支持 OpenAI-compatible/Ollama 的本地端点，并提供受支持的 embedding service 构造入口；在 `Sqlite_memory` 中记录模型/维度身份并暴露重嵌入或重建路径，保留现有 `Runtime.create ~embeddings` 与 `embedding_fn` 兼容入口。等 PAR 发版并升级 par-code pin 后，再接入宿主的本地模型下载、进程生命周期与配置 UI。

**原因**: 本地模型权重和推理进程可以由 par-code 托管，但 provider 配置、service 构造与向量模型一致性属于 SDK 边界。上游提供独立 embedding provider 后，par-code 只需管理服务生命周期并复用公开接口，不必复制 SDK 抽象或维护自定义迁移逻辑，也符合本项目以 PAR 验证案例定位的约束。

**影响范围**: `docs/DECISIONS.md` 与 `jcz2020/par` issue；本次不改 par-code 代码、不触碰 PAR 仓库。后续上游采纳预计涉及 PAR 的 provider config、Runtime 初始化和 `Sqlite_memory` schema/重建 API，再影响 par-code 的 `lib/par_code_config.ml`、`lib/par_code_setup.ml` 与 `lib/par_code_memory.ml|.mli`。

**回退方式**: 删除本 decisions 条目即可撤回记录，PAR 仓库无改动。后续实现按独立提交回退，不迁移现有 memory 数据。

## [2026-12-17] 普通用户可用性计划：安全、工作流、输入与可观测性

**Tag**: Feature / Safety / UX

**变更前**: 交互启动可落在 `$HOME` 或 `/`，一次性模式在无 TTY 时仍允许编辑；连接向导只按 provider 平铺，不优先本地模型或环境密钥，失败时也不验证连接；没有宿主全量成本账本、图片输入、受控 URL 读取、中英切换和分级编辑审查；Goal 验证命令绕过统一超时/输出上限；`/undo` 只能整工作区回滚。

**变更后**: `--workspace`/TTY 判定与工作区门禁拒绝 `/`、`$HOME` 及祖先目录，保护 `~/.par/` 和常见凭据；`ask`/管道默认禁止写工具，`--allow-edits` 先建快照。`Par_code_cost` 订阅 `Llm_request_sent`/`Llm_response_received` 并持久化到宿主表 `par_code_session_cost`，只告警不擅自停任务。连接向导改为本地/云/高级三层，本地端点短超时探测，模型列表以 provider 返回项优先，失败支持重试、修改、未验证保存或取消。宿主新增轻量 i18n、Goal 验证受控执行、PNG/JPEG/WebP 图片输入（`--image`、`/image`，单图 5 MiB、单回合 10 MiB，历史只存文件名占位）、`fetch_url`（域名确认、私网阻断、5 次重定向、15s、512 KiB、会话缓存、不可信标记）、按文件/hunk 的部分编辑接受、下一轮拒绝附录和 `/undo [n] file <path>`。README 的 MCP/workflow/permissions 示例由测试解析；Intel macOS 加入原生 x64 构建与安装映射。`/help` 默认只显示核心命令，`par session show/export` 与 `/sessions` 使用真实首条用户消息标题。

**原因**: 普通用户首先需要“不误读家目录、不丢输入、看得懂失败、知道花了多少、能只撤销一个文件”；这些能力必须由宿主闭环，不能靠终端兼容性、用户手改 SQLite 或隐含人工判断。硬 token 配额、SDK 会话删除和原生 Windows 属于 PAR 公共契约，par-code 不在宿主绕开。

**影响范围**: `lib/par_code_{workspace,cost,goal_verify,i18n,image,fetch_url,edit_review}.*`、`lib/par_code_{setup,repl,repl_io,config,connect,ui,screen,session,snapshot,approvals}.*`、`bin/{main,cli_args}.ml`、`scripts/{install.sh,build-macos.sh}`、`.github/workflows/{ci,release}.yml`、README、`test/test_par_code_{workspace,cost,goal_verify,i18n,image,fetch_url,edit_review,docs,config,snapshot}.ml` 与相关既有测试；SQLite 只新增宿主 `par_code_session_cost` 表，不改 SDK schema/版本号。

**回退方式**: 新配置字段均为可选，旧 `config.json` 可继续读取；可逐模块移除新命令/工具与 UI 入口，保留成本表不影响旧版本。安全门禁、非交互写保护、`.par/` Git 排除和上游 Windows 门禁不做静默放宽。

## [2026-12-17] 会话树（#61）：采纳推荐项 A，暂缓完整树

**Tag**: Decision / Sessions / #61

**变更前**: issue #61 讨论是否投入完整会话树；仓库已有线性 session、fork、checkpoint 与 `/undo`，但尚无真实的普通用户需求证明需要树形 UI 和跨分支合并模型。

**变更后**: 采纳推荐项 A：暂缓完整会话树，继续保留 fork、线性 session、checkpoint 和 `/undo`；先完成本次普通用户可用性、存储性能与真实用户测试，再依据实际需求开最小切片，不提前建设树状导航和分支合并。issue #61 以该决策闭环，若后续出现可验证的普通用户需求再重新打开。

**原因**: 会话树增加持久化模型、UI 导航和合并语义的复杂度，而当前风险更高的是首次连接、上下文连续性、撤销和跨平台可用性；没有用户证据的树形投入会挤压这些高频问题。

**影响范围**: `docs/DECISIONS.md` 与 `jcz2020/par-code#61`；不改代码、SDK schema 或现有会话格式。

**回退方式**: 无需代码回退；重新打开 #61，按届时的真实需求单独提交最小切片设计。

## [2026-12-17] 普通用户可用性批次 review 修复：安全边界、连接、会话与观测

**Tag**: Fix / Safety / UX

**变更前**: 2026-12-17 对 `3ed4afc..301195c` 的只读 review 确认了多项宿主侧缺陷：Bash 审批只看路径样式参数且符号链接可绕过；`par ask`/管道虽默认禁止编辑工具，但 `write_plan_file`/`find -fprint`/`git branch|tag` 等仍可在无快照下写文件；`~/.par`、`/etc` 等敏感目录本身可被当作 workspace root；图片保护前缀未先 canonicalize；`par connect` 会在旧配置解析失败时覆盖整份 `config.json`，重连已有 profile 会把模型改成 `/models` 第一项，失败后修改表单丢失已填值；loopback 用字符串前缀判断会把 `localhost.invalid` 误当本地并自动同意共享项目记忆；`/sessions`/`/reset` 不同步 Runtime session id 会导致串会话/成本归属错误；Goal 验证的 `a` 不落盘、doom 强判可在验证被拒时仍标 Met、超时只杀 shell 且输出上限 stdout/stderr 各算一份；单文件撤销丢原模式且把符号链接写成文本；编辑审查部分接受会留下失效的后续 edit、拒绝标签缺路径、只改尾随换行误报无变化；图片超限仍提示 queued；`fetch_url` 用同步 DNS 且确认 key 不含端口，部分 IPv6 特殊范围未拦截。

**变更后**: 宿主侧按阶段修复并由回归测试覆盖：审批路径候选覆盖裸文件名/已存在文件和 `find -fprint|fprintf|fls`、`git branch/tag/remote` 不再当只读，bash 审批使用 Runtime workspace；无 `--allow-edits` 时非交互 bash 的 Ask 动作直接失败关闭，`write_plan_file`/`plan_submit` 纳入编辑 hook；工作区拒绝敏感前缀内的 root；图片保护前缀先 realpath 且 `Image_block` 任意来源都清理；`par connect` 加载失败不覆盖配置，重连保留原模型，Modify/Edit form 以 draft 保留已填值，TUI 校验失败可返回编辑；loopback 用 URI 精确比较 scheme/host 并拒绝 userinfo；`/sessions` 设置 Runtime session id 且 `/reset` 铸新 id，切换/重置清理告警状态，保存显式带 session id；Goal 验证 `a` 写入项目 approvals，doom 强判在验证不可用时阻断，shell 超时/取消不再等待管道子进程，输出统一截到 32 KiB；单文件撤销用变更文件的模式元数据恢复精确权限并恢复符号链接；编辑审查校验部分选择并保留错误、标签带路径、尾换行有可见 diff；图片只对成功入队项提示；`fetch_url` 使用 Eio 解析并置于超时内、确认 key 含端口、IPv6 特殊网段收紧；README、release Intel pin 容错、build-macos 架构断言/函数顺序与安装器旧 tag 源码回退同步。

**原因**: 这些行为直接关系到用户数据（会话/配置/项目记忆）不被误写、误发或被不可逆地破坏；修复放在宿主边界并保留 PAR 公共契约，不在 par-code 侧自建替代实现。

**影响范围**: `lib/par_code_{approvals,setup,workspace,image,config,connect,repl,session,chain,goal_verify,shell,snapshot,edit_review,fetch_url,i18n,embedding}.ml|.mli`、`bin/main.ml`、`README.md`、`scripts/{build-macos.sh,install.sh}`、`.github/workflows/release.yml` 及对应 `test_par_code_*` 回归用例；不 bump 版本号，不改 PAR pin 或 SQLite schema（快照模式元数据只写入 `.par/snapshot.git/par-code-modes/`）。

**回退方式**: 每个模块可按阶段独立 revert；新增配置字段与一致性记录均为可选/可忽略，旧 config 与快照仍可读；快照模式元数据缺失时回退到原 git mode/默认 0644，不影响 `/undo` 主流程。

## [2026-12-17] PAR 上游缺陷：Workspace.admit 符号链接逃逸与 Http_client 解析/流式缓冲边界

**Tag**: PAR boundary / Security

**变更前**: PAR `0.21.0-beta.20261214` 的 `Workspace.admit` 对相对路径和不存在叶子路径只用词法归一化：项目内 `out -> /tmp/outside` 时写 `out/new.txt` 会真的落盘到工作区外；相对符号链接 `leak -> 外部文件` 也会返回 `Ok`。同时 `Http_client.connect_tcp` 在校验后重新解析主机（DNS 重绑定），`do_stream` 的 `read_line`/chunked reader 可在宿主 512 KiB 上限检查前分配大块内存。par-code 的审批与 `fetch_url` 依赖这些接口，宿主无法在不复制 SDK HTTP/workspace 实现的前提下完全封住。

**变更后**: 不改 PAR 仓库，也不在 par-code 侧自建替代实现。向 `jcz2020/par` 提交两个 bug issue：
- [jcz2020/par#64](https://github.com/jcz2020/par/issues/64) “Workspace.admit follows symlinks outside the workspace root (relative and missing-leaf paths)”：要求对相对路径和任意未创建叶子解析现有父目录符号链接后再做 root/sensitive 校验。
- [jcz2020/par#65](https://github.com/jcz2020/par/issues/65) “Http_client re-resolves DNS after validation and buffers unbounded line/chunk data in do_stream”：要求提供校验后绑定连接地址的接口（保留 SNI/Host），并对 `do_stream` 行/chunk 读取在分配前执行上限或提供调用方可控的字节级流式读取。

**原因**: 地址解析与流式读取、workspace 准入属于 PAR 的公共运行时边界；宿主绕过会掩盖上游缺陷并形成第二套语义，违反项目“发现限制先修 PAR”的约定。

**影响范围**: `docs/DECISIONS.md` 与 `jcz2020/par` issues；本次不改 PAR 代码；par-code 侧只修复宿主可独立承担的部分（审批路径分类、Eio DNS 超时、端口粒度确认、IPv6 过滤、尺寸后置上限）。

**回退方式**: 删除本条目与对应 issue 记录即可；不改变当前 pin、版本号或构建流程。


## [2026-12-17] Token 配额执行需由 PAR 提供真实 `resource_quota`

**Tag**: PAR boundary / Cost / Safety

**变更前**: par-code 可以统计请求和 token，但 PAR 的 `resource_quota` 尚未在所有调用路径真正执行 `max_tokens_*` 限制；宿主若在每次调用前自行拦截，会覆盖主对话、后台提取、judge、workflow、delegate、max 和 selector，并形成与 SDK 冲突的第二套预算语义。

**变更后**: 宿主侧先交付全量成本账本、会话/回合 80%/100% 告警和“仅告警，尚未自动停止”文案，不伪称硬预算；按项目规则向 `jcz2020/par` 提交 issue，要求 `resource_quota` 统一覆盖所有 invoke、异步生成、judge、workflow、delegate、Best-of-N 和 selector，并提供可观测的拒绝原因与剩余额度。PAR 发版并升级 pin 后，par-code 再启用硬停止 UI 与回归测试。

**原因**: 成本执行属于 Runtime/Engine 的统一资源边界；只在宿主抽样拦截会漏掉后台调用，也会让真实余额与用户看到的停止状态不一致。

**影响范围**: `docs/DECISIONS.md`、`jcz2020/par` issue，以及已有宿主 `lib/par_code_cost.ml`/`lib/par_code_repl.ml` 的告警文案；本次不改 PAR 仓库。

**回退方式**: 删除本条目和上游 issue 不影响已交付的账本与告警；未来硬预算实现以独立配置开关回退为告警模式，不删除账本。

## [2026-12-17] 会话删除需由 PAR 提供级联删除 API

**Tag**: PAR boundary / Sessions / Data

**变更前**: 宿主没有公开的会话删除 API，`conversations`、`conversation_messages`、事件和 SDK checkpoint 均由 PAR persistence 拥有。宿主直接 `DELETE` SDK 表会破坏搜索索引、恢复状态和未来迁移，也会在没有事务保证时留下孤儿数据。

**变更后**: 暂不在宿主直删 SDK 表；先向 `jcz2020/par` 提交 issue，要求公开按 session ID 原子删除会话、消息、事件/索引和 SDK checkpoint 的 API，并返回可清理的宿主扩展记录或删除钩子。API 发布后 par-code 再实现 `par session delete`、TUI 删除入口，并联动清理 `par_code_session_cost`、宿主 checkpoint、成本与同意记录；失败时保持会话可恢复。

**原因**: 会话数据所有权和索引一致性属于 SDK persistence；宿主绕过会造成隐蔽的数据损坏，也无法满足“删除失败可回滚”的验收。

**影响范围**: `docs/DECISIONS.md`、`jcz2020/par` issue；本次不新增删除命令、不改 SQLite schema。

**回退方式**: 删除本条目即可；未来实现以 SDK API 为边界，可移除宿主命令而保留会话数据，无需迁移既有库。

## [2026-12-17] 原生 Windows 支持作为 v1.0 GA 门禁

**Tag**: PAR boundary / Platform / Release gate

**变更前**: PAR 当前缺少经过验证的原生 Windows 进程、管道、信号/取消、文件、网络和 SQLite 组合能力；par-code 若用 WSL、Git Bash 或宿主 shim 伪装 Windows 支持，会掩盖 SDK 缺口并给普通用户不完整的审批/取消/撤销体验。

**变更后**: 向 `jcz2020/par` 提交原生 Windows 支持 issue，要求进程/管道/信号取消、路径与权限、终端和 SQLite/vec0 打包在 Windows 上通过 smoke test，并有 CI；在 PAR 发布前 par-code 不宣称支持 Windows、不加 shim、不生成 Windows release artifact，继续发布 macOS（arm64/x64）与 Linux（x64/arm64）。Windows 原生 smoke test 通过并进入 release 流水线后，才允许发布 `v1.0`。

**原因**: Windows 是普通用户覆盖面最大的未满足平台，但正确性必须由 PAR 的公共运行时与 CI 证明；宿主 shim 会把平台缺陷变成长期的不可维护兼容层。

**影响范围**: `docs/DECISIONS.md`、`jcz2020/par` issue、README 平台表与 release 门禁说明；本次不改 PAR 仓库、不改变版本号或发布流程。

**回退方式**: 删除本条目即可；未来 Windows 实现按独立 PAR 发布与 par-code artifact 上线，可只移除 Windows artifact 而保留其他平台。

## [2026-12-17] #61 重新打开：撤销此前选择，暂不做决定

**Tag**: Decision / Sessions / #61

**变更前**: 2026-12-17 的条目记录“采纳推荐项 A，暂缓完整会话树”，并据此关闭 issue #61。

**变更后**: 根据维护者明确要求，撤销上述选择并重新打开 `jcz2020/par-code#61`。目前不对会话树方案作任何选择，不启动完整树或最小切片实现；现有线性 session、fork、checkpoint 和 `/undo` 行为保持不变。本条目按 append-only 规则追加，覆盖先前记录而不改写历史。

**原因**: 会话树方案尚未由维护者决定，不能把“暂缓完整树”固化为已采纳方向；需要保持 issue 开放等待进一步决策。

**影响范围**: `docs/DECISIONS.md` 与 `jcz2020/par-code#61`；不改代码、SDK schema、现有会话格式或版本号。

**回退方式**: 无需代码回退；未来决策以新的 append-only 条目记录，并据此更新 issue。

## [2026-12-17] v0.20.5 review 修复：成本归属、连接默认模型、非交互只读审批与进程组清理

**Tag**: Fix / Safety / Reliability

**变更前**: 第二轮 review 发现上一批修复仍有宿主侧缺口：`capture_eio` 里的 `record_modes` 使用同步 git/文件调用，可能重新卡住 TUI；`/reset` 和切换无 ledger 的会话时 `/cost` 与告警回退到进程级旧成本；CLI `par connect` 的新预设会被幽灵 legacy profile 或 preset seed 压住已拉取模型列表；非交互 `par ask` 把所有 Ask 类 bash（包括 `cat /etc/hosts`、`env`）都误报成文件修改拒绝；Goal 验证非零退出在 judge 路径仍可能标成完成，单流 32 KiB 截断缺少提示；单文件撤销创建符号链不是原子的，超时仅杀 `/bin/sh` 不清理管道子进程。

**变更后**: `capture_eio` 改用 Eio git 列文件并在模式采集中每批 `yield`；删除 session 成本对全局 `!cost` 的回退，`/sessions` 与 `/reset` 清零当前成本与状态栏；connect 以 `stored_profiles` 判断既有档案并新增 `pick_default_model`（真实旧模型保留、新档案优先 fetched）；新增 `command_may_write`，仅对可能写文件的 bash 在无 `--allow-edits` 时失败关闭，只读命令继续走原审批提示；Goal 验证非零退出在 claim/doom/mod-3 路径统一阻断，输出采集保留 1 字节哨兵让截断标记可靠出现；单文件符号链恢复改为同目录临时链 + rename；`Par_code_shell` 用 `Eio_unix.Process.spawn_unix ~pgid:0` 启动并在取消/超时/异常时向进程组发 TERM/KILL，回归测试覆盖后台子进程清理。

**原因**: 这些是普通用户在手机上使用 par-code 时直接可见的正确性、数据隔离和响应性边界；修复保持宿主职责不变，不绕过 PAR 上游 #64/#65。

**影响范围**: `lib/par_code_{snapshot,repl,connect,approvals,setup,chain,goal_verify,shell}.ml|.mli`、对应单测与 `test/integration/cli/ordinary_user_test.sh`，以及 CHANGES/AGENTS/版本号；无配置 schema 或 PAR pin 变更。

**回退方式**: 按模块独立 revert 可恢复旧行为；新增 `pick_default_model`/`command_may_write` 仅宿主内部使用，旧 config、快照和 session 数据无需迁移。

## [2026-12-17] macOS Intel CI：跳过 setup-ocaml，直装官方校验过的 opam 二进制

**Tag**: CI / Platform / macOS

**变更前**: `ci.yml` 与 `release.yml` 的 `macos-15-intel` 任务使用 `ocaml/setup-ocaml@v3`；该 action 在当前 Intel runner 上安装 opam 时会拉取 Darcs，由 Homebrew 从源码构建，v0.20.5 main CI 连续两次 attempt 都卡在 `Run ocaml/setup-ocaml@v3` 20–30 分钟（同次 Ubuntu x64/arm64 与 macOS arm64 均在 5–10 分钟内完成）。

**变更后**: Intel 任务跳过 setup-ocaml，直接下载官方 `opam-2.6.1-x86_64-macos` 二进制并以固定 SHA-256 `c5bb19c813ae9a4317b5ff2845ba52a51c96648c08faa0ecc14900fb61b198c7` 校验，执行 `opam init --disable-sandboxing` 与 `opam switch create 5.4.0 ocaml-base-compiler.5.4.0`，把 opam 目录、`OPAMSWITCH=5.4.0`、`OPAMYES=1` 写入 GitHub Actions 环境；其余 Linux/ARM64 macOS 任务保持 setup-ocaml 不变。

**原因**: 这是 GitHub/Homebrew Intel runner 的安装链路问题；跳过 Darcs 源码构建，同时用固定哈希校验官方二进制，保持构建可复现与供应链可审计。

**影响范围**: `.github/workflows/ci.yml`、`.github/workflows/release.yml`；不改 par-code 代码、版本号或构建脚本。

**回退方式**: 恢复两处 `ocaml/setup-ocaml@v3`/固定 SHA 步骤即可；不影响已发布产物。

## [2026-12-17] v0.20.5 Linux 打包兼容 Eio 1.3：进程组隔离改用自启动 shim

**Tag**: Fix / Compatibility / Release

**变更前**: v0.20.5 的进程组清理在 `Par_code_shell` 直接使用 `Eio_unix.Process.spawn_unix ~pgid:0`；该参数在 Eio 1.4 才加入，而 release 的 Linux AlmaLinux 8 ARM64 镜像为规避旧 uring 构建问题固定 `uring 2.7.0` 并把 Eio 求解到 1.3，导致 `build-linux` 与 `build-linux-arm64` 都在 `par_code_shell.ml` 编译失败，Release run `50154576742` 无法产出 Linux 产物（同一提交在 Ubuntu CI 与 macOS 因安装 Eio 1.4+ 通过）。

**变更后**: 移除对 `~pgid` 的编译期依赖；`Par_code_shell` 在模块启动时识别内部参数 `--par-internal-spawn-pgid`，调用 `Unix.setsid` 后 `execvp` 真正的命令；正常启动时用 `/proc/self/exe`（macOS 回退到 `Sys.executable_name`/PATH 解析）找到自身，通过 Eio 的 `spawn_unix` 以 `[self; --par-internal-spawn-pgid; ...argv]` 启动，从而让直接子进程成为进程组组长，取消/超时仍可 `kill(-pid)` 清理管道后代。找不到目标命令时仍走 Eio 原生 `Executable_not_found` 路径以保留提示。

**原因**: 保持 v0.20.5 的行为修复与 Eio 1.3 构建兼容性，同时不依赖 Docker 镜像的 `setsid` 工具或修改 release 镜像的既有 uring/Eio 约束。

**影响范围**: 仅 `lib/par_code_shell.ml`；`test/test_par_code_goal_verify.ml` 的后台子进程回归测试覆盖该路径；修复后重推 main、删除失败 tag 并重建 `v0.20.5`。无配置 schema、PAR pin 或版本号变化。

**回退方式**: 恢复 `Eio_unix.Process.spawn_unix ~pgid:0` 并移除隐藏启动参数/自解析逻辑即可；但会重新破坏 Eio 1.3 的 release 构建。

## [2026-12-18] v0.20.5 复核：工作区与图片统一保护 canonical 路径前缀

**Tag**: Fix / Safety / macOS

**变更前**: `Par_code_image.protected` 在 v0.20.5 对保护前缀做了 `realpath`，但 `Par_code_workspace.sensitive_prefixes_for_home` 仍只保留原始前缀（如 `/etc`、`/var`）。macOS 上这些路径实际解析到 `/private/etc`、`/private/var`，导致同一目录在 workspace 准入与图片保护中结论相反：`/private/etc` 或 `/private/var` 内的项目可被当作 workspace，而项目内的图片却被判为受保护路径；集成测试的临时 HOME 落在 `/private/var/folders` 后也因此在图片用例上失败。

**变更后**: `Par_code_workspace` 为每个保护前缀同时保留原始形式和 `realpath` 形式并去重，然后用于 workspace 安全判断和传给 PAR 的 `sensitive_prefixes`；图片保护继续按 canonical 文件路径比较，因此两边语义一致。新增单测覆盖 `/etc` 的 canonical 别名与凭据目录符号链接，新增集成断言拒绝 `--workspace /etc`；集成 harness 把隔离 HOME 固定创建在允许的 `/tmp` 下，避免测试项目故意落入 `/private/var`。

**原因**: 保护系统与凭据目录是安全边界；不能因为 macOS 的 `/private` 别名或测试临时目录位置而放行受保护根目录，也不能让 workspace 与图片使用两套判断。修复放在宿主侧的前缀构造，不修改 PAR SDK，也不需要上游改动。

**影响范围**: `lib/par_code_workspace.ml`、`test/test_par_code_workspace.ml`、`test/integration/lib/harness.sh`、`test/integration/cli/ordinary_user_test.sh`；无配置 schema、PAR pin 或版本号变化，不移动已发布的 `v0.20.5` tag。

**回退方式**: 删除 `protected_prefix_forms` 并恢复只保留原始前缀即可回退；但会重新允许 macOS `/private/etc`、`/private/var` 绕过 workspace 保护并复现图片误拒。

## [2026-12-18] 普通用户复核二：TUI 顺序屏障、项目记忆默认开启与显式开关

**Tag**: Fix / TUI / Memory

**变更前**: 多轮“reasoning + tool call”且中间没有正文时，thinking 摘要直接写入 transcript，而工具行仍在 `tool_block` 等待正文触发提交，导致灰色消息与工具调用乱序；工具完成后的 doom-loop 警告也可能早于工具行更新。项目记忆对远端 endpoint 默认关闭，且 `/connect` 直接写入 `allow=false` 后没有界面能重新开启，hook 却提示用户去 `/connect` 或 `/provider`；`/memory help` 不提供 consent 命令。默认 `/help` 在 `80x24` 仍会滚出标题，连接向导的部分提示仍只有英文。回合结束时 `changed_files_since` 的同步 `waitpid` 若被 Eio 信号打断会抛出未捕获 `EINTR`，在并发候选回退场景可偶发退出 125。

**变更后**: TUI 在新的 thinking 窗口打开和 thinking 摘要输出前统一提交 pending tool block，工具完成事件先更新工具行再输出触发警告；无正文/思考插入的连续工具仍保持同一折叠块。项目记忆缺失记录视为允许，新连接和新 endpoint 默认开启；同 provider + 规范化 endpoint 保留用户显式开关，旧配置中的显式 `false` 不静默翻转。新增 TUI `/memory consent [on|off]` 与 CLI `par memory consent [on|off]`，立即持久化并作用于下一回合/工具调用；`/provider`、`/model` 不再弹同意框或取消切换，关闭时显示 `/memory consent on` 提示；hook 错误改指向该命令。默认 `/help` 压缩为单页 80x24，连接向导按键/文案补齐中英双语。`Par_code_snapshot.run_argv` 的 `waitpid` 对 `EINTR` 重试，回合尾摘要不再因并发信号崩溃。

**原因**: 项目记忆是模型上下文的一部分，已选择 provider 后默认开启，避免功能被不可见默认值锁死；用户仍可按 endpoint 主动关闭。TUI 时间线必须保持模型实际发生顺序，否则用户无法判断哪条思考对应哪次工具调用。

**影响范围**: `lib/par_code_{ui,screen,repl,repl_io,connect,config,memory_ui,setup,i18n}.ml|.mli`、`bin/{main,cli_args}.ml`、README、单测与 `test/integration/{cli/ordinary_user_test.sh,repl/basics_test.sh,lib/openai_mock.py}`；`memory_provider_consents` JSON 结构不变的默认语义修正，旧配置无需迁移；不改 PAR pin、版本号或 release tag。

**回退方式**: 可分别回退 TUI ordering 屏障、记忆默认/命令和帮助/本地化改动；显式 `false` 记录和数据库结构均兼容旧版本。回退新默认会恢复远端不可见关闭及误导入口，不建议回退。

## [2026-12-18] PAR 0.22 能力接入：硬预算、会话删除、独立 embedding 与安全边界

**Tag**: PAR boundary / Cost / Sessions / Memory / Security

**变更前**: PAR 0.21 的 `resource_quota` 只部分执行，宿主仅有成本告警；会话删除、独立 embedding provider、workspace symlink 加固和 HTTP DNS 绑定/分配前流式上限都缺少公共 API。Windows 原生支持也因此被 PAR #57 阻塞。Linux 发布镜像为兼容旧 liburing 固定 `uring 2.7.0` 并把 Eio 降到 1.3，无法满足 PAR 0.22 的 Eio 1.7 地板。

**变更后**: PAR pin 升到 `v0.22.0-beta.20261218`；Linux 容器改用 digest 固定的 `manylinux_2_28` x86_64/aarch64 镜像并移除旧 uring pin，保留 glibc 2.28 用户基线。宿主将可选 `max_tokens_per_turn`/`max_total_tokens` 原样映射到 `runtime_config.default_quota`，默认关闭；PAR 统一执行并在 `/cost` 展示运行时 token、预留、剩余和最后拒绝，`Quota_exceeded` 区分请求前/后。新增 `par session delete ID [--yes]` 与 TUI `/session delete [ID]`：SDK 原子删除后，宿主在同一 SQLite 事务清理成本账本和 checkpoints；供应商/端点同意不属于会话数据，明确保留；清理失败用幂等全 ID 重试。embedding 配置补充独立 API key/static headers，宿主仍负责本地发现，模型/维度身份和事务性重建由 PAR `Sqlite_memory` 持有，旧宿主状态表只在成功迁移后删除；远端 embedding 使用与聊天分离的 `memory_embedding_consents`，回环地址本地放行。`fetch_url` 将 Eio 解析并校验后的具体地址传给每次 `Http_client.do_stream`，同时传入行、chunk、正文上限；workspace symlink 逃逸由 PAR 修复并经宿主回归覆盖。

**原因**: PAR 0.22 已交付公共契约，宿主继续保留私有预算拦截、直接操作 SDK 向量表或自行做 HTTP/workspace 替代实现会形成第二套语义并掩盖上游缺陷。硬 `max_total_tokens` 是 PAR 当前 runtime 生命周期状态，不跨进程持久化；把它伪装成跨重启限额会让用户看到错误余额，因此继续与持久成本账本分开显示。独立 embedding 会把项目记忆文本发往另一端点，聊天 provider 的许可不能自动外推。Windows 的 PAR 内部 `Portable_process_pipe` 尚未作为公开宿主 API 导出，已报 [jcz2020/par#71](https://github.com/jcz2020/par/issues/71)；`notty-community 0.2.4` 也仍标记 `os != win32`，继续不生成 Windows 产物，不宣称 v1.0。

**影响范围**: `dune-project`、`par_code.opam`、CI/release/release Dockerfile、`lib/par_code_{config,setup,memory,error,i18n,repl,session,fetch_url,ui,memory_ui}.*`、`bin/{main,cli_args}.ml`、相关单元/集成测试、README/CHANGES/AGENTS。SQLite 只继续使用宿主表 `par_code_session_cost` 与 checkpoints；SDK schema 不变，旧配置均可读取。不修改版本号、PAR 仓库或既有 release tag。

**回退方式**: 依赖 pin 与 Linux builder 必须整体回退到可共同求解的 PAR/Eio/uring 组合；功能可按模块回退，新增配置字段均为可选且旧版本忽略。新 `par_code_session_cost`/checkpoint 删除仅作用于对应 session，回退不会破坏 SDK 数据；已由 PAR 重写的向量元数据若回退到旧宿主版本，会触发旧版本重新发现/重建。安全边界、未授权远端 embedding 和 Windows 门禁不得用静默放宽开关回退。

## [2026-12-19] PAR 0.23 接入便携进程运输；Windows 门禁剩终端层

**Tag**: PAR boundary / Process / Windows

**变更前**: PAR 0.22 的 `Portable_process_pipe` 是内部模块。`Par_code_shell` 为 `!command` 维护自启动 `--par-internal-spawn-pgid` shim、`/proc/self/exe`/`PATH` 解析、私有 `Eio_unix.pipe` 和直接 `kill(-pid)`，仍无法编译或清理原生 Windows 进程树；Goal 验证固定调用 `/bin/sh`。PAR #71 已记录该公共宿主接口缺口。

**变更后**: PAR #71 由 PR #72 关闭，`v0.23.0-beta.20261219` 发布 `Par.Process_transport`。本仓将 PAR pin 升到该 tag，`Par_code_shell.run_streaming` 直接使用 `create_pipes`、`spawn`、`await` 与 `terminate`，删除所有自启动/进程组 shim 和直接 Unix pipe/kill；`!command` 与 Goal 验证共享该路径，Goal 在 Windows 使用 `cmd.exe /d /s /c`、其他平台继续 `/bin/sh -c`。Windows 进程运输缺口解除，但 `notty-community` 仍标记 `os != win32`，`Par_code_screen`/composer 还依赖 `Notty_unix`、termios、Unix.select 与信号；Windows 继续不生成 artifact，不宣称 v1.0。

**原因**: 匿名管道读写、取消所有权、POSIX 进程组与 Windows 进程树清理属于 PAR 公共运行时边界；宿主继续维护 shim 会复制语义并掩盖平台缺陷。终端输入/整帧渲染是宿主终端库职责，PAR 的 process transport 不解决 `Notty_unix` 不可用问题，因此不能把 #71 关闭误报成 Windows 已可用。

**影响范围**: `dune-project`、`par_code.opam`、CI/release/Docker PAR pins、`lib/par_code_shell.ml`、`lib/par_code_goal_verify.ml|.mli`、文档和既有 shell/goal 回归。无配置或 SQLite schema 变化，不修改 PAR 仓库，不 bump par-code 版本号。

**回退方式**: 依赖 pin 与 shell/goal 改动必须整体回退到可编译的 PAR 0.22 及其旧实现；只回退 PAR pin 会缺 `Process_transport`。回退后 POSIX 行为可恢复，但原生 Windows 进程树阻塞重新出现。

## [2026-12-19] Windows 临时策略改为只支持 WSL2

**Tag**: Decision / Platform / Windows

**变更前**: 平台表把 Windows 标为未支持，并等待原生终端后端、Windows 路径层、DLL 打包与签名之后才讨论 Windows；这与用户当前希望覆盖 Windows 普通用户的目标不匹配，也使已经在 PAR 0.23 完成的 Linux 产物无法服务 Windows 用户。

**变更后**: 临时将“支持 Windows”定义为在 WSL2 Linux 发行版中运行现有 Linux x86_64/arm64 artifact。README 给出在 WSL2 内运行 Linux `install.sh` 的步骤，并要求项目位于 WSL2 Linux 文件系统；不新增 native `par.exe`、PowerShell installer、Windows TUI 或 Windows release job。native Windows 的终端、路径、剪贴板、安装/升级与代码签名条件保留为未来恢复项，不能由 WSL 支持文案暗示已经完成。

**原因**: WSL2 中的 par-code 是普通 Linux 进程，可以复用已测试的 Linux 终端、`/undo`、路径门禁、SQLite、升级和 `Par.Process_transport` 语义，避免维护第二套终端与权限实现。Native Windows 仍需 `notty-community` 之外的完整屏幕/输入后端及多项宿主移植，成本与风险不属于当前阶段。WSL interop 调用 `.exe` 会绕开 WSL 内路径、进程和撤销边界，故明确排除。

**影响范围**: `README.md` 平台表与 WSL2 安装说明、`CHANGES.md`、`AGENTS.md`、`docs/v0.22.0-ACCEPTANCE-MATRIX.md`；不修改代码、PAR pin、版本号、release workflow 或已有 Linux/macOS artifact。

**回退方式**: 删除本策略条目和 README 的 WSL2 支持声明即可回到“Windows 未支持、等待 native port”的口径；已有 Linux artifact 无需变化。未来启动 native Windows 时，重新以终端、路径、安装/升级、签名和原生 CI 为完整门禁，不能用 WSL2 验收替代。

## [2026-12-22] 记忆向量回填与维度自适应：回填走 SDK 事务路径，维度可留空自动推断

**Tag**: Memory / Embedding / PAR boundary

**变更前**: 宿主只在写记忆时顺带写向量，已有记忆行没有向量时既不回填，关键词检索仍是唯一可用的路径；`embedding_dimension` 是必填的固定值，用户必须先知道服务端返回多少维才能填对，填错时索引无法使用；维度只能由用户显式给出这一条路。

**变更后**: 打开记忆库时若已存在的行数多于向量行数，宿主调用 SDK 的事务性重建接口回填缺失向量，回填失败则整库降级为关键词检索并继续启动，不阻断进程；`embedding_dimension` 改为可选（未配置即 `auto`），维度由第一次真实 `/embeddings` 响应的向量长度推断，显式值仍然优先，维度变化重建索引。宿主不再自己写向量表、不自己判断维度，也不在失败时 exit。

**原因**: 向量表的所有权、事务重建与维度元数据属于 SDK 的公共能力；宿主自建第二套语义会掩盖上游缺陷，也会让“旧记忆没有向量”这种真实状态长期不可见。回填失败必须降级而不是退出，是项目对“记忆永远不阻断启动”的既有约定。

**影响范围**: `lib/par_code_memory.ml`、`lib/par_code_setup.ml`、`lib/par_code_embedding.ml`、`lib/par_code_config.ml` 及对应单测与集成用例；SQLite schema 由 SDK 管理，宿主不再持有向量元数据表；不修改 PAR 仓库、版本号或配置字段语义（仅维度变为可选）。

**回退方式**: 移除打开记忆库时的回填调用并把维度恢复为必填即可回退；已有向量与关键词检索数据不受影响。

## [2026-12-22] 记忆同意边界：按端点授权，探测与蒸馏共用同一同意

**Tag**: Memory / Privacy / Security

**变更前**: 独立 embedding 端点的同意只在“已经配好 embedding_model 并要写入记忆”这一条路径上生效；启动时的自动发现会按候选列表依次探测，远端 embedding 候选即使没有同意也会被探测到；`/distill` 生成的技能记忆不区分端点同意状态。

**变更后**: 同意的判定单位是端点：`embedding_base_url` 存在时以它为准，否则用 `OLLAMA_HOST`，再否则用当前 provider 的 embedding 端点。自动发现在探测前就按同意过滤候选，未获同意的远端端点根本不会被请求；`/distill` 在 embedding 端点未获同意时拒绝写入并说明原因；回环端点始终按本地处理。配置的 embedding 凭据与自定义头只发送给显式配置的 embedding base，自动发现的候选永远拿不到这些凭据。

**原因**: 把项目记忆发往另一个端点与聊天端点是两件不同的事，聊天侧的同意不能自动外推到 embedding 侧；探测本身就是一次数据外发，所以在探测前过滤而不是事后丢弃。凭据外发面最小化意味着“配置里存在 key”不应等于“任何候选都可能收到 key”。

**影响范围**: `lib/par_code_embedding.ml|.mli`、`lib/par_code_setup.ml`、`lib/par_code_distill.ml|.mli`、`lib/par_code_repl.ml`、`bin/main.ml` 及单测与集成用例；`memory_embedding_consents` 的结构与既有语义不变，旧配置无需迁移；不修改 PAR 仓库。

**回退方式**: 移除探测前的候选过滤、放开 `/distill` 的端点检查并恢复凭据共享即可回退；但会重新出现未授权远端探测与凭据外泄面，不建议回退。

## [2026-12-22] 删除会话采用墓碑：后台 checkpoint 与抽取不得写回已删会话

**Tag**: Sessions / Concurrency / Data integrity

**变更前**: 删除会话只清理 SDK 行与宿主成本/checkpoint 行，没有留下“该会话已被删除”的标记；后台 checkpoint 写入与记忆抽取各自独立持有会话 id，删除之后仍可能为该会话重新落库，于是用户刚删掉的会话又出现在列表里。

**变更后**: 宿主在删除前为会话写入墓碑标记（会话 id 与删除状态），删除路径本身不再等待后台任务；后台 checkpoint 与抽取在写入前检查墓碑，已删除会话直接跳过存储与抽取。这样删除保持即时，后台任务也不会复活会话数据。

**原因**: 等待后台任务结束会把“删除”变成一个不可预测的阻塞操作；与后台写者串行化则需要跨 fiber 的锁与超时。更稳的做法是让写入方对“已删除”这一终态负责——墓碑是幂等的，重复删除无害，也不需要在删除路径上等任何后台任务。

**影响范围**: `lib/par_code_session.ml|.mli`、`lib/par_code_checkpoint.ml|.mli`、`lib/par_code_extractor.ml`、`lib/par_code_repl.ml` 及单测；SQLite 增加宿主自有的墓碑记录，SDK schema 不变；不修改 PAR 仓库。

**回退方式**: 移除墓碑读写与写入前的跳过判断即可回退；删除将重新可能被后台任务复活。

## [2026-12-22] 异步工作流与 Human_approval：运行不阻塞 REPL，审批按角色校验

**Tag**: Workflow / TUI / PAR boundary

**变更前**: `/flow run` 使用同步提交接口，整个工作流跑完或挂起之前 REPL 被占住，用户既看不到进度也无法处理需要回答的审批步骤；没有审批命令，也没有事件通知，挂起原因只能靠反复查询状态推断。

**变更后**: `/flow run` 改用 SDK 的异步提交接口，立即返回 run id 并登记活跃运行；`/flow status [run-id]`、`/flow cancel <run-id>`、`/flow resume <run-id]`（仅崩溃恢复）继续走对应 SDK 接口；新增 `/flow approve <run-id> [approver]`，先确认运行确实挂在 `Human_approval` 步骤上，再按该检查点允许的角色校验审批者（默认 `user`），角色不符时显示允许角色与用法且不调用审批接口，校验通过后在独立 fiber 中执行审批并经统一通知队列回报结果。审批请求事件通过事件总线转成一条带 run id、提示文本与允许角色的通知，且同一次挂起只出现一次。

**原因**: 同步运行把 REPL 变成只读终端，审批场景因此不可用；异步提交是 SDK 已提供的公共能力，宿主不必自建运行表。审批是安全边界：批准者必须在步骤声明的角色集合内，空集合意味着无人可批，因此默认行为是拒绝而不是放行。

**影响范围**: `lib/par_code_flow.ml|.mli`、`lib/par_code_repl.ml`、`lib/par_code_ui.ml|.mli`（通知队列）、`lib/par_code_screen.ml|.mli`（空闲时让出调度以便后台 fiber 收尾）及单测与新增集成用例；不引入完整 Workflow_runtime，不修改 PAR 仓库、版本号或既有 `/flow` 命令语义。

**回退方式**: 把 `/flow run` 改回同步提交并移除 approve 分支即可回退；REPL 会再次被运行占用。

## [2026-12-22] TUI 后台通知走统一队列：单绘制者，冲刷点固定

**Tag**: TUI / Concurrency

**变更前**: 后台 checkpoint、记忆抽取与工作流事件各自直接向转录区写入，与回合内的 ticker 同时绘制同一个终端；提示可能重复出现、顺序错乱，或与工具行交错。

**变更后**: 界面层提供统一的通知队列与事件钩子：没有安装钩子时（CLI 与 `par ask`）行为不变，仍打印到 stdout；TUI 安装钩子后，后台 notice/warning/error/event 进入队列，由主循环与进度 ticker 的既有绘制边界统一冲刷，每个提示在转录区只出现一次。转录区在绘制边界之外由 sink 追加并绘制一次。

**原因**: 回合内外的提示来自不同 fiber，但终端只有一个写入者；把绘制权收敛到既有边界比在每个调用点加锁更少出错，也保证“提示出现一次、且顺序与实际发生一致”这条用户可见约定。

**影响范围**: `lib/par_code_ui.ml|.mli`、`lib/par_code_checkpoint.ml`、`lib/par_code_extractor.ml`、`lib/par_code_cost.ml|.mli`、`lib/par_code_setup.ml`、`lib/par_code_repl.ml` 及单测与新增集成用例；无配置或 schema 变化。

**回退方式**: 移除钩子安装即可回到直接写入行为；提示会再次出现重复与竞态。

## [2026-12-22] shell 取消保留宽限期，spawn 失败给出可读错误

**Tag**: Shell / Process / UX

**变更前**: 取消或超时 `!command` 时子进程被立即终止，来不及清理自己的临时状态；命令不存在时抛出的底层错误直接冒泡到界面，用户看到的是异常文本而不是“命令没找到”。

**变更后**: 取消路径先发 SIGTERM 并留出宽限期，超时后再升级为强制终止，让子进程有机会收尾；spawn 失败被翻译成可读错误文本并走正常错误通道。`Par_code_shell` 继续使用 SDK 的进程运输接口，宿主不自行实现进程树清理。

**原因**: 立即 SIGKILL 会让子进程留下半写文件；可读错误是普通用户能直接行动的信息。宽限期与进程树清理本身属于 SDK 边界，宿主只补“何时终止”的策略。

**影响范围**: `lib/par_code_shell.ml`、`lib/par_code_repl.ml` 及单测与集成用例；不修改 PAR 仓库或进程运输语义。

**回退方式**: 取消宽限期、恢复直接抛出异常即可回退；子进程不再有机会自行收尾。

## [2026-12-22] fetch_url 地址策略对齐 IANA 特殊用途地址登记

**Tag**: Security / Network

**变更前**: `fetch_url` 只检查 IPv4 私网/回环/链路本地等常见段，IPv6 只覆盖回环、ULA、链路本地等少数前缀；若干非全局可达的 IPv6 特殊用途前缀（丢弃前缀、文档段、基准段等）没有被拦截。

**变更后**: 地址判定按 IANA 特殊用途地址登记（`Globally Reachable=False` 与保留段）补齐 IPv6 前缀，并保留 IPv4 现行规则与既有兼容阻断；对登记中标注为全局可达的公共特殊段不做误封。错误文案改为准确描述“私有、本地或非公开地址”。新增单测覆盖 IPv4/IPv6 两侧的允许与拒绝边界。

**原因**: 目的地址校验的规则应来自公开登记而不是手写印象，否则漏掉一段就等于放行一段；同样，误封全局可达段会让合法请求无故失败。

**影响范围**: `lib/par_code_fetch_url.ml`、`test/test_par_code_fetch_url.ml`；不改 SDK、不改配置、不引入新依赖。

**回退方式**: 恢复原 IPv6 前缀集合即可回退；对应前缀会重新放行。

## [2026-12-22] 优雅取消的宽限期只给交互式命令，Goal 验证超时立即收掉整组

**Tag**: Fix / Process / Regression

**变更前**: T5 为交互式 `!command` 恢复了 SIGTERM → 宽限 → terminate 的取消序列，并把 2 秒宽限设成了 `Par_code_shell.run_streaming` 的默认值。Goal 验证走的也是同一个入口且没有覆盖该默认值，于是硬超时先给直接子进程发 SIGTERM、2 秒后才 terminate 整个进程组：超时后命令留下的后台子进程在宽限期内继续运行并产生副作用，F3 全量单测中 “background child was killed with the group” 因此红灯。

**变更后**: `run_streaming` 在 `grace_seconds <= 0` 时直接 terminate，不进入 SIGTERM 阶段；`Par_code_goal_verify.run` 显式传 `~grace_seconds:0.0`，恢复“命令连同它留下的进程一起死掉”的硬超时契约。交互式 `!command` 继续使用默认 2 秒宽限，shell 单测的 trap 脚本仍能观察到 SIGTERM 先于 terminate。

**原因**: 宽限期是给“还可能需要收尾的交互式命令”的，不是给“有硬超时承诺的验证命令”的。两种语义共用一个默认值时，后加入的宽限会把旧契约悄悄改掉；把它变成调用点显式选择的参数，两条路径各自说清自己的承诺。

**影响范围**: `lib/par_code_shell.ml`、`lib/par_code_goal_verify.ml`、对应单测；不改变 SDK 的进程运输语义，不恢复宿主自建的进程组/信号外壳。

**回退方式**: 去掉 `grace_seconds:0.0` 并让 `run_streaming` 恢复一律先发 SIGTERM 即可回退；但 Goal 验证超时将再次留下后台进程。

## [2026-12-22] 地址策略双向对齐登记：全局可达的子段保持放行

**Tag**: Fix / Security / Network

**变更前**: T3 按 IANA 特殊用途地址登记补齐 IPv6 封堵时，把整个 `2001::/23`（IETF 协议分配）作为不可达处理，连带封掉了登记中标注 `Globally Reachable=True` 的子分配：`2001:1::1/128`、`2001:1::2/128`、`2001:1::3/128`（anycast 服务地址）、AMT `2001:3::/32`、AS112-v6 `2001:4:112::/48`、ORCHIDv2 `2001:20::/28` 与无人机远程识别前缀 `2001:30::/28`。IPv4 侧同期刻意保留了全局可达的 AS112/AMT 段，两侧规则因此不一致。

**变更后**: IPv6 判定新增 `globally_reachable_in_2001_23`：`2001::/23` 默认仍然封堵，仅上述登记为全局可达的子段放行；基准段 `2001:2::/48`、已废止 ORCHID 段 `2001:10::/28`、文档段 `2001:db8::/32`、私网/回环/链路本地/ULA/组播等既有阻断一律不变。单测同时覆盖放行段与仍需封堵的段。

**原因**: 封堵的目的不是“把特殊段全关掉”，而是“不让请求被导向非公开地址”。登记本身把同一大段里的部分分配标成全局可达，逐段照抄登记才是“与登记一致”；只封不放会让合法目标无故失败，与 IPv4 侧已有的取舍相互矛盾。

**影响范围**: `lib/par_code_fetch_url.ml`、`test/test_par_code_fetch_url.ml`；不改 SDK、不改配置、不引入新依赖，既有私网阻断范围不变。

**回退方式**: 删除 `globally_reachable_in_2001_23` 判断并恢复整段封堵即可回退；这些全局可达的特殊分配会重新不可达。

## [2026-12-22] embedding header 值禁止控制字符：配置入口拒绝，使用入口再兜底

**Tag**: Fix / Security / Config

**变更前**: `embedding_headers` 的名字与取值都不做校验，而 SDK 会把它们原样拼成 `name: value\r\n` 写进请求（`http_client.ml:77`）。实测把取值写成 `value\r\nX-Injected: injected-value` 后，请求里真的多出一个 `x-injected` 头（`review-header-injection.log`）。`par config set embedding_headers` 与高级向导都接受这样的取值。

**变更后**: 配置层新增共享校验 `Par_code_config.validate_header_pairs`：名字与取值都不得含 CR/LF 等控制字符，名字不得为空。`config set` 遇到非法值按既有惯例非零退出且不落盘，向导遇到非法值保留当前值并告警；此外读取配置时用 `Par_code_config.safe_header_pairs` 再兜一层，手工改过的配置文件里带控制字符的整对 header 会被丢弃并提示，避免绕过设置入口。

**原因**: header 是逐字节进请求的，用户可见的“粘贴一段配置”很容易带进换行；只在校验入口拦一次不够，因为配置文件本身可以被手工编辑。写入前拒绝 + 使用前丢弃，两处都不改变合法 header 的行为。

**影响范围**: `lib/par_code_config.ml`、`lib/par_code_config_wizard.ml`、`lib/par_code_setup.ml`、对应单测与 `test/integration/cli/{config_set,embedding_auto}_test.sh`；provider profile 的 `headers` 只能来自内置预设，不在本条范围内。不改 SDK、配置结构或版本号。

**回退方式**: 去掉 `validate_header_pairs` 的调用与 `safe_header_pairs` 的过滤即可回退；控制字符会重新进入请求。

## [2026-12-22] `/flow approve` 的角色校验与 SDK 对齐：无角色限制即不限制

**Tag**: Fix / Workflow / PAR boundary

**变更前**: `Par_code_flow.check_approver` 把 `allowed_roles` 的空列表和 `None` 一律当作“无人可批”，而 SDK 的 `approve_workflow` 只在 `Some roles` 且不含审批者时报错，`None` 表示该检查点没有角色限制。结果是：同一个检查点，SDK 认为可以批准，宿主却拒绝。

**变更后**: 校验函数接受 `string list option`：`None` 放行（与 SDK 一致），`Some []` 拒绝并提示，`Some roles` 走成员校验；REPL 把检查点的 `allowed_roles` 原样传下去，状态提示在无角色限制时显示 `allowed roles: (any)`。`Human_approval` 步骤本身始终写入角色集合，所以现有流程的可见行为不变。

**原因**: 审批是安全边界，但边界应当由运行时定义；宿主再加一条更严的规则，只会让“SDK 能批、TUI 不能批”的运行卡死，且偏离 SDK 的公共语义。

**影响范围**: `lib/par_code_flow.ml|.mli`、`lib/par_code_repl.ml`、`test/test_par_code_flow.ml`；不引入新的工作流引擎，不改 SDK。

**回退方式**: 把 `None` 重新当作空列表拒绝即可回退；无角色限制的检查点会再次无法批准。

## [2026-12-22] `/health` 不再把显式配置的 embedding 端点说成“自动发现”

**Tag**: Fix / UX / Embedding

**变更前**: 启动时的自动发现分支固定把来源标成 `Auto_local src.label`，而显式 `embedding_base_url` 的标签就是 `embedding_base_url`，于是状态行显示 `auto-detected (embedding_base_url)`——用户明明是自己指定的端点，却被说成自动发现。

**变更后**: 发现结果与配置的 `embedding_base_url` 规范化后一致时，来源标为 `Configured`；其余（活动 loopback provider、`OLLAMA_HOST`、常见本地端口）仍标为 `Auto_local`，标签保持不变。

**原因**: 状态行的作用是让用户知道记忆文本发去了哪里；把用户自己指定的端点说成自动发现，会让人误以为存在一个没被自己控制的来源。

**影响范围**: `lib/par_code_setup.ml` 发现分支；`/health` 文案随之调整，不改配置结构、SDK 或版本号。

**回退方式**: 把该分支的来源固定回 `Auto_local src.label` 即可回退；文案会再次把显式端点说成自动发现。

## [2026-12-22] 记忆向量回填：可见、有上限、可手动完成

**Tag**: Fix / Memory / UX

**变更前**: 已有记忆缺向量时，宿主在 `Par_code_memory.open_db` 里直接调用 SDK 的 `rebuild_embeddings`，也就是启动阶段、首句回答之前；SDK 按 32 行一批，耗时随存量线性增长。实测 8 条未索引记忆 + 慢端点会让第一轮从 1.06 秒变成 6.29 秒，屏幕上没有任何提示（`review-startup-backfill.log`）。失败时虽然会退化成关键词检索并告警，但“等待多久”完全不可预期。

**变更后**: 回填前后各打一条提示（`[memory] backfilling N memories…` / `[memory] backfilled N memories in X.Xs`）；单次自动回填只处理不超过 128 条（4 批）的缺口，更大的缺口不自动重建，而是保持“待重建”状态：关键词检索照常可用，`/health` 显示还差多少条向量，宿主在 TUI 启动时也会在转写区提示一次。既有的 `par memory reindex`（原本只重建会话检索索引）扩展为同时重建记忆向量索引，用户可以随时显式完成。

**原因**: SDK 的重建接口是全量且事务性的，宿主没有分批接口，也不该自己写向量表。可控的部分是“什么时候做、做多少、做之前说清楚”：把无上限的启动阻塞变成有提示的有限工作，并把剩余部分交给一条用户随时可以执行的命令，既保住 IS-1 的自动补齐承诺，又不让第一轮被拖住。真正的增量接口属于上游需求，只开 issue，不在宿主侧自建替代实现。

**影响范围**: `lib/par_code_memory.ml|.mli`、`lib/par_code_embedding.ml|.mli`（新增“待重建”索引状态）、`lib/par_code_setup.ml`、`lib/par_code_repl.ml`、`bin/main.ml`（`par memory reindex`）及对应单测与集成用例；宿主仍然只调用 SDK 的 `rebuild_embeddings`，不改 SDK、不改配置结构。

**回退方式**: 把自动回填上限调回无限并去掉提示即可回退；第一轮又会随存量线性变慢。回退“待重建”状态会需要同时回退 `par memory reindex` 的向量重建部分。

## [2026-12-22] 删除会话的墓碑落盘：跨进程可见

**Tag**: Fix / Sessions / Data integrity

**变更前**: 删除会话的墓碑只存在于执行删除的那个进程的有界内存集合里。同一进程内的后台 checkpoint/抽取会被挡住，但另一个终端里的 `par session delete` 对正在运行的 TUI 不可见：那个 TUI 的后台写入仍可能为已删除的会话 id 落一行 checkpoint（会话本身不会复活，SDK 行已经删掉）。

**变更后**: 墓碑在删除时同时写入宿主自己的表 `par_code_deleted_sessions`（会话 id + 删除时间，按最近 1024 条裁剪）；`is_session_deleted` 先查内存集合，未命中再读宿主表，读表失败按“未删除”处理（与现状一致的失败开放）。这样跨进程的删除也能被后台写入者看见。

**原因**: “已删除”是会话数据的终态，应该由所有写入者都能读到的事实来表达，而不是由哪个进程执行了删除来决定。墓碑表是宿主自有的小表，不进入 SDK schema。

**影响范围**: `lib/par_code_session.ml|.mli`、`test/test_par_code_session.ml`；新增一张宿主表，不改 SDK schema、不改配置、不改版本号。

**回退方式**: 去掉落库与读库逻辑、只保留内存集合即可回退；跨进程的删除将重新对后台写入者不可见。

## [2026-12-22] 向导里的配额提示按顺序提问

**Tag**: Fix / Config / UX

**变更前**: `let a, b = (prompt_a (), prompt_b ())` 这种写法里 OCaml 按右到左求值，于是向导先问 `max_total_tokens`、再问 `max_tokens_per_turn`，与文档里写的顺序相反。两个提示各自带名字，功能没错，但用户按文档数到第几个问题就会答错字段。

**变更后**: 两个配额逐个绑定、逐个提问，顺序与文档一致；其余提示顺序不变。

**原因**: 向导的提示顺序是用户界面的一部分，实现里不能依赖语言的求值顺序；把两个副作用放进元组是最容易踩的写法。

**影响范围**: `lib/par_code_config_wizard.ml`、`test/integration/cli/config_set_test.sh`（新增“打字写入”用例，顺带固定提示顺序）；不改配置结构与 SDK。

**回退方式**: 改回元组写法即可回退；提示顺序会再次与文档相反。

## [2026-12-23] M1 · 恢复归属和未保存回合

**Tag**: Fix / Sessions / Reliability

**变更前**: 继续中断任务可能沿用上一个会话的 ID，保存错误被当作成功，自动验证和排队消息仍会执行。

**变更后**: 宿主按检查点所属会话写回。失败时保留本轮内容，暂停后续步骤，允许查看、导出、重试。保存成功才继续，重试不重复调用工具。只读切换和取消不混用历史。

**原因**: 用户需要知道文件和对话各自保存到了哪里。存储错误与原生崩溃分别验证。

**影响范围**: REPL、会话、恢复、单次问答和用量提示。复用现有持久化 API。

**回退方式**: 保留保存结果检查和会话归属验证，必要时关闭自动续跑并提示手动重试。

## [2026-12-23] M1 · 审批不改变勾选，已排除文件持续复审

**Tag**: Fix / Permissions / UX

**变更前**: s 直接全选并允许进程内后续编辑。拒绝记录只用来提示模型，脚本写保护和并发审批提示依赖执行分支。

**变更后**: s 只调整后续权限，y 应用本次选择。按会话保存实际排除的文件路径，显式解除前持续询问。先检查禁止规则、写入授权和强制复审，再决定是否自动执行。审批事件归属不明确时不推断任务编号。

**原因**: 用户的选择应同时约束当前补丁和随后再次提出的修改。错误的审批目标会使确认失去意义。

**影响范围**: 编辑预览、审批钩子、终端交互、会话状态、Goal 验证和工作流提示。临时提权不落盘。

**回退方式**: 若局部授权或名单不可用则退回逐项确认，保留禁止规则和已排除文件的保护。

## [2026-12-23] M1 · 多文件补丁的解析边界

**Tag**: SDK / Apply_patch / P1

**变更前**: 在 0.23.0-beta.20261219 的 `lib/tools/apply_patch.ml` 中，`Par.Apply_patch.parse_diff` 会把紧接在修改块后的下一组文件头读为删除和增加行。两个目标、三个修改块的输入只返回第一个文件名。

**变更后**: 向 SDK 提交复现用例。宿主对修改块行数与声明不一致的结果拒绝执行，保留原始补丁供核对。等待上游发布修复后复验，不在宿主实现另一套解析器。

**原因**: P1。审查目标缺失会导致用户无法判断哪些文件受到影响，也无法按真实目标筛选修改块。

**影响范围**: 多文件统一差异的目标识别、编辑审查及按文件复审。格式完整且边界清楚的补丁继续使用现有 SDK 路径。

**回退方式**: 上游修复后用连续文件头、普通内容行和创建删除场景验证新版本，再评估是否保留一致性检查。

## [2026-12-23] M2 · 重开会话时显示实际问答，区分中断任务

**Tag**: UX / Sessions / Recovery

**变更前**: 启动续接只报告会话 ID，切换会话时逐条回绘全部消息。中断横幅展示任务短 ID，用户看不到所属会话，手输命令需要完整编号。

**变更后**: 共用只读历史视图，先排版最近问答，向上翻页时再补早期内容。保留角色、换行、附件占位和省略说明。独立展示中断任务、所属会话与键盘命令，区分继续、仅恢复、隐藏和确认丢弃。短编号只在唯一匹配时生效。

**原因**: 用户打开终端就能判断工作停在哪里。阅读记录应当无需新请求，继续任务必须由用户主动选择。

**影响范围**: 启动续接、会话选择、恢复、终端历史与中断提示。沿用现有持久化与模型输入，分页仅控制显示成本。

**回退方式**: 可独立回退历史分页和横幅布局，保留会话归属核对、明确操作和丢弃确认。

## [2026-12-23] M3 · 回合证据与撤销范围

**Tag**: UX / Verification / Undo

**变更前**: 回合仅报数量，命令事件可能漏记。撤销直接覆盖工作区，保护快照暂存失败可能被当成无改动。

**变更后**: 固定回合起点，按工作区差异与实际命令事件列出证据。撤销展示目标及覆盖、恢复、移除范围，允许缩小到单文件。确认后复核范围，保护失败停止。

**原因**: 工作区可能同时有用户或其他进程写入。用户需要区分验证结果和模型判断，并能在覆盖之前取消。

**影响范围**: 交互回合小结、目标验证、影子仓库和撤销确认。保留原项目索引。

**回退方式**: 可独立回退小结布局。保留保护快照错误传递和撤销前确认。

## [2026-12-24] M4 · 会话内切换核准方式（#88）

**Tag**: UX / Permissions / Goal

**变更前**: 命令、验证和编辑各自读取策略，验证可复用先前的核准。编辑自动放行只检查仓库是否存在，复审名单只能从待审编辑进入。

**变更后**: 在本地用 /permissions 同步切换命令与编辑，s 仍只改后续编辑。显式逐次核准与项目自动模式优先于既有放行记录，完整存取需再次确认。项目自动模式只识别常规构建、测试和经工作区核验的普通编辑。复审名单单独管理，拒绝、强制询问和工作模式限制始终生效。

**原因**: 用户需要在任务执行中撤回授权，清楚下一次检查的范围。单次确认不应变成长期授权，排除文件也不能因切换模式而失去保护。

**影响范围**: 交互状态栏、会话切换、编辑审查、命令与目标验证。临时权限只在内存中生效，沿用现有规则文件与会话复审表。

**回退方式**: 可撤回选择器与临时提权入口，保留逐次核准、项目风险检查、强制规则和文件复审。

## [2026-12-24] M4 回归 · 本机非回环测试地址

**Tag**: Tests / Network / Consent

**变更前**: 远程嵌入授权测试只按默认路由选择本机地址，虚拟网卡可能无法将请求送到本机测试服务。

**变更后**: 优先选取主机名解析且能在本机绑定的非回环地址，找不到时沿用路由探测。测试服务仅绑定所选地址。

**原因**: 同一二进制在虚拟网卡上收不到授权后的探测，换成本机局域网地址后原断言全部通过。

**影响范围**: 仅集成测试。保留授权前零请求、授权后实际向量请求和索引结果的检查。

**回退方式**: 可独立回退测试选址逻辑，无需调整运行时权限或嵌入配置。

## [2026-12-25] M5 · 隔离验证存储和日常任务

**Tag**: QA / Storage / Sessions

**变更前**: 保存失败主要依赖触发器注入，尚未验证实际文件系统无剩余空间时，从写入失败到重试和重开会话的完整表现。

**变更后**: 只向临时创建、容量受限的专用镜像写入填充文件，分别检查错误提示、重试次数、历史完整性与进程退出。以隔离数据集记录大库启动与多回合耗时，使用合成项目验证日常任务。

**原因**: SQL 语句中止、卷空间耗尽和原生崩溃需要不同的复现证据。正常回归通过不能单独证明原生崩溃已经修复。

**影响范围**: 手工验收程序、隔离测试及报告。仅使用临时数据库和项目，上游问题等待上游处理。

**回退方式**: 可单独停用压力测试，保留常规回归用例和复现记录。

## [2026-12-25] M5 · 终态检查点删除失败交由上游处理

**Tag**: P1 / Runtime / Durable invoke

**变更前**: 在依赖版本 0.23.0-beta.20261219 中，lib/core/runtime.ml 的 Runtime.invoke 终态清理调用 delete_invoke_checkpoint_fn。lib/persistence/sqlite_persistence.ml 的 delete_invoke_checkpoint 返回错误时，运行时记录日志后仍返回调用结果。

**变更后**: 向上游报告并保留两种失败用例。等待上游发版后复验。宿主不删检查点、不隐藏恢复条、不按会话或消息内容推断调用终态。

**原因**: 真实卷零剩余空间时，释放空间重试可保存完整回复，但重启仍出现同一次调用的继续入口。仅阻止检查点删除也能复现。误继续可能重复执行用户已经完成的工作，优先级高。

**影响范围**: 持久调用结束和重启恢复。与原生崩溃分开追踪，保留真实中断和待审批调用的恢复能力。

**回退方式**: 此项不改变宿主运行时。上游修复后按固定版本验证，保留故障注入回归。

## [2026-12-25] M5 · 会话保存失败时提示释放空间

**Tag**: UX / Storage

**变更前**: 保存对话时存储层返回 SQLite error: FULL，用户只看到错误码和通用重试操作。

**变更后**: 识别明确的数据库已满错误，交互界面提示释放数据库所在卷的空间后按 r 重试。脚本在标准错误给出空间提示，保留错误原文和退出状态。

**原因**: 卷仍然写满时立刻重试会再次失败。应在重试前告诉用户可以采取的操作。

**影响范围**: 仅会话保存错误的展示和测试。保留原来的暂停、导出和保存路径。

**回退方式**: 移除提示及其展示断言即可，不影响会话数据。

## [2026-12-25] M5 · 脚本输出与后台诊断分流

**Tag**: CLI / Output

**变更前**: 在零剩余空间下运行单次问答，计数器保存告警先于模型回复进入标准输出。即使脚本检查退出码，重定向的答案文件仍会混入告警。

**变更后**: 没有通知钩子时，后台 Warning 和 Error 通知走标准错误，普通通知仍走标准输出。交互界面继续使用已有的通知队列。

**原因**: 让调用者能够独立保留答案与诊断，同时完整报告存储故障。

**影响范围**: 后台通知无钩子的输出流选择。验证真实写满时答案、错误和退出码，并回归现有队列测试。

**回退方式**: 还原无钩子的默认输出流即可。

## [2026-12-25] M6 · 恢复回滚、停止执行与文件复审

**Tag**: Sessions / Approval / Undo

**变更前**: 恢复失败后排队的输入可能被送回先前会话，停止自动执行仍可能触发排队命令或计划补全。无预览写入被拒绝时未记住文件。整体撤销在遇到新增链接时会拒绝整个操作。

**变更后**: 回滚时清除本次恢复的待投递输入并提示从输入历史取回。停止时清空所有待执行队列，跳过自动计划补全。文件目标独立于预览判断。整体撤销仅操作快照中记录的末级链接本身，保留父目录检查和显式路径限制。

**原因**: 用户的输入、拒绝决定与停止指令在切换上下文后仍应生效。撤销预览应与执行一致。

**影响范围**: 交互恢复、保存失败菜单、编辑确认、工作区快照及相应回归。沿用已有会话保护表和撤销前保护快照。

**回退方式**: 分别回退对应交互及快照处理，无需更改存储格式。回退后需重新验证跨会话和文件保护行为。

## [2026-12-25] M6 · 显式重建与日常启动分开处理

**Tag**: Memory / CLI / Workflow / Config

**变更前**: 自动回填按缺口决定是否启动全量计算。显式重建可能跳过完整索引或把失败报告为成功。会话索引和向量索引可能使用不同数据库。多词审批角色无法输入，部分配置名称在校验前已被修剪。

**变更后**: 按实际全量重建规模控制自动计算，显式重建在无缺口时也调用已发布的重建接口，并报告失败。两个阶段使用同一生效数据库。审批命令保留角色名称，配置写入前统一校验原始字段。

**原因**: 限制启动开销，确保用户可手动刷新索引并由脚本判断结果。保持角色和配置输入与既定契约一致。

**影响范围**: 继续由 SDK 管理向量表、身份元数据和重建事务。普通问答保留关键词降级。未实现宿主侧增量索引或替代上游恢复机制。

**回退方式**: 按模块回退命令、启动和输入处理，保留数据库内容，无需迁移。

## [2026-12-26] 跟进 PAR v0.23.1-beta.20261226 的补丁与检查点修复

**Tag**: SDK / Review / Persistence

**变更前**: 旧版 SDK 可能把相邻文件的补丁合并到同一个目标。已完成任务的检查点删除失败后，重新打开会话仍可能出现继续执行入口。直接换用新 SDK 后，脚本在磁盘写满时会把清理诊断拼入答案，恢复中的已完成会话也可能被误判为失败。

**变更后**: 同步依赖下限、构建标签和校验，开发依赖安装也读取同一标签。由 SDK 解析补丁并检查行数，宿主只校验目标、展示和执行选择。终态清理失败时保留最终会话，沿用同一运行时的保存入口。脚本将诊断写入标准错误，保存失败以非零状态退出。

**原因**: 上游 #73、#74 已随固定标签发布。新契约要求将完成后的持久化错误和执行失败区分开。不得重放已完成的工具或模型调用。

**影响范围**: 编辑复审、终端会话、恢复和脚本。当前 SDK 将终态清理错误封装在 Internal 文本中，匹配集中在保存模块，其他错误沿用原有分支。检查点的标记、重试和清理完全由 SDK 负责。

**回退方式**: 一并回退宿主适配、依赖与验证。旧版不能保证相邻补丁的审查范围或终态恢复安全，降级前确认没有未完任务。

## [2026-12-26] S01–S10 · 从主力编码工具到可复用的多角色团队

**Tag**: Strategy / M7–M12 / supersedes terminal-only positioning

**变更前**: 战略快照将终端和特定语言生态作为长期边界。已有临时委派、技能和工作流没有共同的团队交付标准。

**变更后**: 软件开发为首个完整场景。近期稳定本地编码体验，中期提供可控团队，长期基于用户确认的经验演化角色与工作流。采纳 STRATEGY.md 的 S01–S10 与 ROADMAP.md 的 M7–M12，替代此前未实施的 M7–M9 编号。桌面、移动和可选云服务共享操作及事件接口，独立交付。

**原因**: 用户需要日常主力工具，也希望复用长期积累的分工。把角色、流程和交付物版本独立于渲染，能保留未来多端、跨领域扩展能力。

**影响范围**: 项目规划、产品文档与后续开发约束。保留 PAR 验证职责、本地优先、用户最终控制、开源和模型中立。目标不等于已发布功能。

**回退方式**: 如出现战略重审条件，追加取代本条的新决策，更新战略快照、路线图与索引。既有会话、授权和历史账本保持原状。

## [2026-12-26] M7.2 · 终端每次只交付一行

**Tag**: M7 / TUI / input

**变更前**: 同批终端事件共用一个提交槽。第二条输入可能覆盖第一条，或在下次读取前丢失。连续设置目标和发起验证时缺乏独立回归。

**变更后**: 普通提交立即结束当前轮读取，剩余按键由下一个交互状态消费。运行中排队和粘贴保留原有语义。单独测试无间隔输入及第二个目标的保存故障。

**原因**: 以应用处理完命令的结果验证输入归属，避免用时间延迟掩盖故障。

**影响范围**: 终端事件读取、连续提交和 Goal 回归。同步去除已由上游修复的旧补丁格式限制。

**回退方式**: 可单独撤回读取边界变更，保留连续输入复现与故障测试。

## [2026-12-26] M8–M9 · 由 PAR 管理团队执行，宿主绑定角色与交付物

**Tag**: S03 / S04 / S05 / S07 / S09

**变更前**: 并行委派用输入文本拼接成功和失败，重名任务可能错位。切换模型覆盖所有角色。普通工具审批没有团队归属。

**变更后**: 用独立任务标识关联回执。同一 Runtime 内按角色注册受限工具，每次调用使用独立上下文与审批归属。团队工作流的定义、命令、执行租约、状态和恢复交给 PAR。宿主只描述编码阶段、产物版本、权限和验收。未确认组队前不发出角色调用，未确认执行进度时拒绝自动重放。

**原因**: 分工必须能撤销、追溯和恢复。模型切换或角色声明不能突破当前授权，界面与执行规则应可独立验证。

**影响范围**: 委派、角色模型、协作命令、审批与用量。默认保留单人路径和旧配置。

**回退方式**: 停止新团队入口，保留既有工作流定义和结果供查询，恢复普通单人调用。

## [2026-12-26] M10–M12 · 工作区与可复用经验的信任边界

**Tag**: S02 / S05 / S06 / S10

**变更前**: 文件工具与审批共用主目录，可复用经验只覆盖手动技能。

**变更后**: 通过 PAR 的单次调用工作区重建文件工具，命令仍由 SDK 执行。隔离任务由相同快照产生，合入复核基线、审查版本、权限和保护路径。角色与流程模板固定版本，项目输入先审查。学习只记录本地结构化反馈，同类三次成功后提出候选，人工确认再启用。

**原因**: 需要保护用户在运行期间新增的修改，避免把不可信项目内容或模型建议转化为权限。

**影响范围**: 工作区、快照、模板、经验和授权。外部命令没有进程级隔离，限可信项目。

**回退方式**: 关闭并行和学习，切回已知模板版本。保留待处理的工作目录及用户成果。

## [2026-12-26] M10 · 等待上游保留补丁末尾换行

**Tag**: P0 / PAR 0.23.1-beta.20261226 / Apply_patch.apply

**变更前**: 两个独立开发目录分别产出含末尾换行的文件。按统一差异整合时，文件从 5 字节变为 4 字节，整合后的内容校验拒绝交付。

**变更后**: 在调用写入工具前校验 PAR 暂存结果与审查版本。任何不一致都暂停整合，保留工作目录与保护快照，向上游报告并等待正式版本。宿主不补换行、不重写解析器、不另建写入器。

**原因**: 直接调用上游 lib/tools/apply_patch.ml 的 Apply_patch.parse_diff 与 Apply_patch.apply，新增单行文件得到缺少末尾换行的 staged 结果。lib/tools/builtin_tools.ml 直接写入该内容。产物与审查版本不一致，阻塞此类自动合入。

**影响范围**: M10 自动写回和依赖精确换行的补丁。独立复现不需要模型、文件写入或并发。串行协作及模型、角色和学习的验证可继续。

**回退方式**: 等上游发版，复验含换行和无换行的新建、修改、多文件，再评估恢复相关合入。保留写入前后校验。

## [2026-12-26] M7.3 · macOS 源码安装携带向量扩展

**Tag**: #91 / bin/dune / install

**变更前**: 扩展已经构建。安装规则只识别 macos，实际编译器的 system 是 macosx。空前缀安装只包含 par，手工复制扩展会掩盖问题。

**变更后**: 兼容两个平台标识，在每个 CI 平台从空前缀安装并检查平台对应文件，单独验证实际加载。

**原因**: 源码安装后需要通过程序所在目录发现向量扩展，即使未设置额外环境变量。

**影响范围**: 源码安装和 CI 验证。发布打包与缺少扩展时的关键词降级保持原样。

**回退方式**: 撤回安装条件和新增 CI 检查，继续通过独立发布包验证扩展。

## [2026-12-26] M7.3 · 用量读取的语句清理

**Tag**: #86 / native diagnostics / usage counters

**变更前**: 用量查询正常路径和异常路径各有一次 finalize。若正常清理自身抛错，异常路径会再次尝试清理同一语句。

**变更后**: 语句清理集中在单个退出处理器，保留互斥和读取失败时的空计数。记录实际链接和写满复验。

**原因**: 排除潜在重复清理路径。未拿到原始原生诊断，也没有复现段错误，不能将本项直接认定为原故障的根因。

**影响范围**: 只改变宿主的用量查询语句生命周期。上游连接和语句由上游管理。

**回退方式**: 单独恢复原用量查询，保留故障证据和独立排查项。

## [2026-12-26] M8–M12 · 恢复时核对角色输入与工作目录

**Tag**: S05 / S08 / S09 / team recovery

**变更前**: 初版恢复只比对提供商端点和产物版本。角色引用的技能内容、同名目录和会话中的权限可能发生变化。经验从执行记录复制尝试详情，可能带入命令参数。

**变更后**: 以当前主 Agent 为默认模型，单独保存未来角色偏好。对已同意的技能内容和分配目录固定身份，恢复、交付和清理前复核。已停用角色不能由旧模板重新启动。经验只保留经过选择的字段。团队写满测试检查停止调度和拒绝重放。

**原因**: 持久实例跨越会话与配置变更，恢复时不能隐含同意新的输入、权限或目录。运行证据与可导出的学习记录需要不同的留存范围。

**影响范围**: 本地团队启动、重试、模板、经验及清理。受阻状态保留成果和现有审批要求，PAR 管理执行与存储。

**回退方式**: 暂停相关团队操作并保留查询和原始工作目录。保留常规会话和受保护文件，数据不足时不得猜测归属。

## [2026-12-26] M8.6 · Full 下仍限制子角色的文件写入目标

**Tag**: S05 / team tool review / protected metadata

**变更前**: 在隔离测试项目启用 Full，模拟开发角色向 `.par/team-note` 写入成功。此目录在快照之外，后续整合校验无法保护其中的配置。

**变更后**: 子角色写入、编辑和补丁逐个核实相对路径及实际工作区，在应用用户审批策略前拒绝项目元数据、敏感文件、链接和无法确定的目标。普通单人编辑仍使用原授权策略。

**原因**: 角色不能通过文件工具变更仓库历史或项目授权，Full 也不能突破这个边界。

**影响范围**: 串行与独立开发目录中的文件工具。外部构建脚本仍须由用户信任，工作目录不提供进程隔离。

**回退方式**: 若项目文件分类有误，先禁用受影响的团队写入，补充分类型用例再收窄规则。保留元数据保护。

## [2026-12-27] M7.1 / M10.6 · 接入 PAR #76，保留部分审批的行尾语义

**Tag**: S03 / S05 / PAR #76 / v0.23.2-beta.20261227

**变更前**: PAR 0.23.1 将新增文件的 `"done\n"` 暂存成 4 字节，交付检查拒绝写回。部分批准补丁时宿主只重建正文行，部分批准覆盖写入时依据最后一个选择事后调整换行。

**变更后**: 所有构建入口固定到上游发布标签 `v0.23.2-beta.20261227`（`b1adb7c`）。预览和选中块保留 SDK 的旧侧与新侧行尾标记。由 PAR 应用补丁并决定内容，继续核对工作目录、基线、审查版本、字节和可执行位。

**原因**: #76 的原始探针在新标签上得到预期的 5 字节。只批准部分变更时也要兑现用户看到的范围，不能擅自变更未选中的文件末尾。

**影响范围**: 本地构建、CI、发布依赖、补丁及覆盖写入的分块审查、并行文本交付与回归用例。项目版本和权限边界保持不变。

**回退方式**: 同时撤回依赖与新版字段适配，恢复 0.23.1 的构建和对应验收预期。遇到不一致继续保留独立目录并暂停整合，禁止在宿主补写字节。

## [2026-12-28] M8–M12 · 多角色评审后的授权、证据与交付保护

**Tag**: S02 / S05 / S06 / S09 / 团队预览

**变更前**: 团队命令未完整复用项目判定，端点路径丢失大小写，审批等待期间文件可变化，同名项目技能可以覆盖用户版本。阶段校验失败可能丢弃完成记录，受阻审查可能被可重试错误掩盖。独立目录的忽略文件和原始字节未纳入完整复核。学习目录可能被旧确认覆盖，成功证据未区分技能与端点。

**变更后**: 角色沿用当前命令权限并核对实际目标与端点，项目及远程技能须明确复审。统一运行中控制命令的分词。保留阶段内已返回的尝试与用量，优先处理受阻审查。独立目录检测未纳入快照的路径，绑定原始内容与目录身份，清理前逐个复核。学习写入串行校验，按冻结的路由与技能区分证据。

**原因**: 用户确认只对所见版本生效。不得把漏交当作完成、清理他人文件、复活已删除的记录或因其他任务失败而重复扣费。

**影响范围**: 宿主编辑审查、团队权限、运行状态和目录、学习与终端交互。旧记录保留供查看，无法证明版本或来源时暂停自动操作。沿用 PAR 的工作流和补丁执行，项目版本保持 0.21.0。

**回退方式**: 关闭受影响的团队入口，保留运行记录和工作目录，分模块撤回接入。无法核实的审查、清理及旧候选由用户重新确认，禁止自动执行。

## [2026-12-28] M7 · 在安装前缀验证平台向量扩展

**Tag**: S01 / S09 / macOS 安装验收

**变更前**: 向量测试识别平台扩展后，独立查询仍加载固定的 vec0.so。开发构建目录同时含两个文件名，掩盖了 macOS 安装目录只含 vec0.dylib 的差异。

**变更后**: 验收查询优先使用显式有效的扩展路径，否则使用安装目录中的平台文件。构建验收同时检查 SQLite 绑定是否支持加载扩展。

**原因**: 安装版需要通过同样的向量写入与行数验证。缺少加载能力的本机绑定会触发预期的关键词降级，不能当作向量通过。

**影响范围**: 集成测试与本机隔离依赖，保留原有向量断言及发布打包方式。

**回退方式**: 撤回测试路径调整时单列安装版验收结果，保留按平台分发的扩展。

## [2026-12-28] M7 · 非回环模型授权测试的本地地址

**Tag**: S02 / S09 / 测试隔离

**变更前**: 本机主机名解析没有返回局域网地址时，授权测试采用默认路由的源地址。隧道地址可绑定但本地模拟服务没有收到授权后的请求。

**变更后**: macOS 优先枚举活动网络接口中的本机非回环地址，再使用现有主机名和默认路由探测。继续要求授权前零请求，授权后观察真实向量请求。

**原因**: 默认路由由隧道接管时仍需验证本机模拟服务的收发双方。

**影响范围**: 只调整测试地址选择，不调整产品的端点分类和授权规则。

**回退方式**: 恢复原地址选择并在未接入隧道的测试机复核相同断言。

## [2026-12-28] M8 · 区分主会话和选中团队的用量

**Tag**: S09 / 终端走查 / 成本归属

**变更前**: 走查中主会话显示 10 Token，选中团队显示 60 Token。标题声称主会话已统计所有调用，容易让人误认为团队重复计入。

**变更后**: 中英文标题明确主会话统计范围，提示团队单独计量。保持主会话与独立角色的用量归属。

**原因**: 用户可以切换选中的团队，也可以恢复其他会话创建的团队。混加会把不同会话的消耗计入当前回合。

**影响范围**: /cost 展示与回归测试，计数器和预算算法保持不变。

**回退方式**: 保留分账，按终端反馈调整主会话与团队的提示。

## [2026-12-29] M7.1 · 向 PAR 报告流式请求提前断开时的错误分类

**Tag**: S03 / S05 / S09 / P0 / PAR v0.23.2-beta.20261227

**变更前**: par-code 0.22.0 在本地模拟服务发送状态行前、响应头中途、分块长度行前或分块正文中途断开时，均显示 `Internal error: End_of_file`，本轮直接结束。无分块的响应缺少结束标记时则能报告流不完整。读文件成功后请求模型也可触发此问题。

**变更后**: 向 PAR 报告 `lib/providers/http_client.ml` 的 `read_response_headers`、`read_chunked_line` 与 `lib/providers/openai_provider.ml` 的 `stream`，要求区分传输中断、取消、回调异常和已输出的内容。等待上游发布后复验，宿主不按异常字符串重试整轮。

**原因**: 连续多轮中断影响日常编码。`lib/middleware/retry.ml` 的 `Retry.is_retryable` 不识别这类内部错误。宿主没有可靠的断开阶段信息，重放整轮可能重复执行已经生效的命令。

**影响范围**: 跟踪流式模型请求及完成工具调用后的下一次请求。两轮独立终端试验均保留已完成的读取结果，重启后也可从会话继续。实际连接由哪一端关闭尚未确认。

**回退方式**: 若上游已有等价分类接口，按发布标签复验并关闭重复报告。此次不改 SDK 依赖、运行配置和重试策略。

上游跟踪见 [PAR #78](https://github.com/jcz2020/par/issues/78)。

## [2027-01-03] M7.1 · 接入 PAR #78，重试尚未输出的模型请求

**Tag**: S03 / S05 / S09 / PAR #78 / v0.23.4-beta.20270103

**变更前**: 0.23.2 将截断的 HTTP 响应报告为内部错误。隔离复验确认 0.23.4 能报告中断阶段与输出状态，但主会话尚未注册重试钩子。仅断开首次连接时，仍只发出一次请求。

**变更后**: 固定已发布的 0.23.4。Build、Plan、主会话恢复与单次问答使用 PAR 的重试中间件。仅在 SDK 明确报告当前流未产生增量时允许最多两次重试，显示进度，等待时可取消。已收到部分内容时提示回答不完整。由 SDK 控制当前请求的重新调度并保留此前工具结果。

**原因**: 重启整轮可能重复执行命令。收到文本、推理或工具参数后，重放还可能重复输出或误用残缺参数。鉴权、限额、其他外部错误和用户取消不触发此策略。

**影响范围**: 主会话流式调用、重试提示、SDK 依赖和本地回环验收。重试占用现有迭代预算，服务端可能另计请求费用。后台提取、团队角色和委派维持原策略。

**回退方式**: 先移除主会话重试钩子和调用作用域，保留新版错误分类。若必须回退 SDK，同步恢复依赖、构建脚本和版本断言，再复验中断、取消与工具执行次数。

## [2027-01-03] M7.1 · 断流失败后停止派生请求

**Tag**: S05 / S09 / PAR #78 / Plan / Goal

**变更前**: 回环记录显示 Plan 在收到部分文本并报错后仍发起计划合成。自动 Goal 在首次失败后还可能直接发出下一轮。

**变更后**: SDK 明确报告断流且当前调用失败时跳过计划合成，暂停自动执行的 Goal。用户核对工具结果后可用 `/goal resume` 继续。

**原因**: 失败回合缺少完整回答。继续派生模型请求会消耗额外预算，也可能重复已有工作。

**影响范围**: 仅限最终返回断流错误的主会话。成功重试、正常规划、迭代上限和其他错误保留原有处理。

**回退方式**: 移除 Plan 和 Goal 的断流分支，再检查计划合成与自动接续的实际请求数。
