# 计划：普通用户可用性批次审查修复（2026-12-17）

> 状态：已完成（v0.20.5 发布收口）· 基线 `main@301195c`（审查范围 `3ed4afc..301195c`）· 冻结日期 2026-12-17
> 来源：本轮只读审查（见 memory `reference/par-code/usability-batch-review-2026-12-17`）与用户「修」指令

## 目标

修复本轮审查确认的、属于 par-code 宿主侧的缺陷：工作区/审批/非交互写保护、连接向导与记忆同意、会话切换与成本状态、Goal 验证、单文件撤销、编辑审查、图片队列、fetch_url 超时/尺寸、文档/脚本一致性，并补上对应回归测试。

## 非目标

- 不改 PAR SDK；上游缺口（`Workspace.admit` 符号链接父目录逃逸、`Http_client` 连接时重解析/DNS pinning）按项目规则记 `docs/DECISIONS.md` 并开 `jcz2020/par` issue，不在 par-code 自建替代实现。
- 不 bump 版本号、不发版；不做与本次修复无关的 TUI 视觉重构。

## 阶段与验收

### A. 安全边界与审批

- 审批路径候选覆盖裸文件名、所有参数/重定向和 `find -fprint/-fprintf/-fls` 等写文件动作；`git branch/tag/remote` 的写子命令不再当只读；符号链接读取会被 admit/解析拦截。
- `par ask`/管道无 `--allow-edits` 时，编辑类工具、`write_plan_file`/`plan_submit` 及会写文件的 bash 动作失败关闭；`--allow-edits` 先建快照；交互式批准 bash 写操作也有快照路径（或明确阻止）。
- 敏感目录（`~/.par`、`~/.ssh`、`~/.aws`、`/etc` 等）本身不能作为 workspace root。
- 图片保护前缀先 canonicalize 再比较；记录 `Url` 图片块也以占位符清理（若类型支持）。
- 验收：审批/工作区/图片单测新增对应用例；真实二进制 mock 复现 `cat symlink`、`find -fprint`、`write_plan_file` 均被拒绝或不落盘。

### B. 连接向导与记忆同意

- `par connect` 在 `config.json` 解析失败且存在时先报错退出，不覆盖原配置；重连已有 profile 时优先保留原模型；失败后的 Modify/Edit form 保留已输入字段；TUI 校验失败提供重试/修改/取消；补提示里的 `m` 选项。
- loopback 判定改为解析 URI 后精确比较 scheme/host（覆盖 `localhost`、`127.0.0.1`、`[::1]`，含对应 https），不再被 `localhost.invalid` 等前缀欺骗；保存同意与 `ensure_memory_consent` 复用同一判定。
- 验收：新增 config/connect 纯函数单测；真实二进制复现本地伪前缀不自动同意、坏配置不被覆盖、模型不被覆盖。

### C. 会话切换与成本状态

- `/sessions` 选择后调用 `Runtime.set_session_id`（并同步恢复当前会话状态）；`/reset` 铸造并设置新 session id；切换/重置时清理 `session_warning_level`、`last_turn_tokens` 等进程级状态；保存时显式传 `~session_id` 防止写错会话。
- 修复 `turn_warning_tokens` 空操作回退与 session 告警回退；标题/导出统一走同一标题解析（含 checkpoint fallback、截断、换行规范化）。
- 验收：单测/集成创建 A/B 两个会话后切换，B 增长且 A 不被覆盖；成本表按 session 归属正确。

### D. Goal 验证、撤销与编辑审查、图片

- Goal 验证 `a` 持久化到项目 approvals；`doom_force_judge` 在验证被拒/不可用时不标记 goal met；超时/取消杀进程组或避免等待管道子进程；输出统一限制 32 KiB 总量并带截断提示。
- 单文件撤销保留原文件权限/类型（符号链接按链接恢复），`reject_symlinks` 捕获 `ENOTDIR`/`normalize_target` 不再抛裸异常；覆盖删除后恢复场景。
- 编辑审查：部分接受按保留项重新计算预览/提示不匹配；拒绝标签带文件路径；仅尾随换行变化生成可见 diff；partial write 失败给出真实错误。
- 图片队列只对成功加入 `pending_images` 的图片提示 queued；失败项给出明确 notice 且不让用户误解。
- 验收：新增 `test_par_code_goal_verify`、`test_par_code_snapshot`、`test_par_code_edit_review`、图片/REPL 相关回归测试。

### E. fetch_url、文档与发布脚本

- `fetch_url` 的 DNS 解析进入 Eio 超时或明确边界（不让同步调用卡死事件循环）；响应读取前强制总字节上限（含 chunked/超长行）；域名确认 key 含端口；IPv6 特殊范围（site-local/NAT64/6to4）补全。
- 上游 DNS 重绑定/连接重解析与 workspace symlink 逃逸只记 DECISIONS + 开 PAR issue。
- 对齐 README 与实现（恢复快捷键改为实际 Meta 或恢复 Shift 并说明；语言覆盖、告警阈值、32 KiB 上限、connect 表单行为）；i18n 修复 `LC_ALL=""` 回退、Goal 超时文案、未配对 `]`；导出临时文件使用安全创建（`O_EXCL`/唯一名、保留权限约定）。
- 发布/脚本：Intel pin 步骤容错 exit 31；macOS 构建脚本明确目标架构行为并避免误标；安装器对无 `darwin-x64` 资产的旧 tag 保留源码回退；修正 `find_dylib` 定义顺序。
- 验收：相关脚本/文档测试通过；不破坏 CI 现有工作流。

### F. 验证与收尾

- 运行 `~/par-code-build.sh` 与 `~/par-code-test.sh`（proot Ubuntu），确认全部单测通过。
- 用真实二进制 + mock 复现回归：审批绕过、`find -fprint`、`write_plan_file`、loopback 伪前缀、坏配置覆盖、模型覆盖、symlink workspace 逃逸仍需作为 PAR 上游证据记录。
- 检查 `git status`/`git diff`，核对 `docs/DECISIONS.md` 已追加本次决策与上游 issue 记录；不留下临时文件在仓库内。

## 回滚

每个阶段独立修改并保留可单独 `git revert` 的边界；新增配置字段均为可选，不迁移既有数据。若某阶段回归，按阶段回退对应改动，不影响其他已验收阶段；上游 issue 记录本身不影响代码回退。

## Review 追加修复（2026-12-17）

- 收口修复：/reset 成本归属、/sessions 切换状态、CLI connect 新预设默认模型、非交互只读 bash 审批、Goal 非零退出与单流截断提示、快照模式采集协作化、符号链撤销原子性、超时进程组清理。
- 回归验证：聚焦单测通过；真实二进制验证 /reset 成本清零、connect 采用 fetched 模型、只读 cat 走审批提示；随后运行全量单测与集成测试。
- 发布：v0.20.5，按仓库流程提交 main、等 CI 绿灯后推稳定 tag，核对 Release 产物。
