# par-code 项目知识库

> 项目级规则 + 项目地图。优先级高于全局 agent 指令文件。本文件是全库索引；模块细节在各子目录 AGENTS.md，此处不重复。

**规划基线** 2026-12-26 · main@dc56ebe · [团队验收](docs/M7-TEAM-QA.md) · [PAR #76 复验](docs/PAR-0.23.2-QA.md) · [PAR #78 复验](docs/PAR-0.23.4-QA.md)

## Product direction

规划和架构设计先读 [STRATEGY.md](docs/STRATEGY.md) 的 S01–S10 与 [ROADMAP.md](docs/ROADMAP.md)，核对当前里程碑、Issue、上游版本和实测证据。日常实现沿用已定方向，战略调整遵循战略页重审条件。先在决策账本追加六字段说明，完成后同步路线图、验收与发布记录。团队执行和界面分离，SDK 状态为权威，用户始终掌握审批、停止与经验启用。

## OVERVIEW

par-code 是基于 PAR SDK 的 OCaml 终端编码 agent：`par` 启动 REPL，agent 能读写编辑代码、跑 bash、跨会话记忆项目知识；同时是 PAR SDK 的验证项目——每个功能反哺 PAR 的能力缺口。栈：OCaml 5.4 + dune + Cmdliner + Eio + PAR SDK（Runtime.invoke → ReAct）+ SQLite（WAL，FTS5 + vec0）。当前 `dune-project` 版本 0.21.0；发布史以 `CHANGES.md` 为权威。

## STRUCTURE

```
par-code/
├── bin/              # Cmdliner CLI：main.ml 1003 行，36 flag → bin/AGENTS.md
├── lib/              # 核心模块与团队协作，flat 布局，Par_code_* 前缀 → lib/AGENTS.md
├── test/             # Alcotest 测试程序见 test/dune → test/AGENTS.md
│   └── integration/  # bash/tmux e2e + harness.sh → test/integration/AGENTS.md
├── scripts/          # install.sh / build-macos.sh / checksums.sh / bench-frame.sh / gesture-log.sh / docker/linux-bundle.Dockerfile
├── docs/             # DECISIONS.md（append-only 决策账本）+ STRATEGY.md（战略基准）+ ROADMAP.md（里程碑）
├── vendor/sqlite-vec/ # sqlite-vec 0.1.9 C 源（Dune 编译为 vec0.so/.dylib）
├── bench/            # 无头帧构造基准（100/1000/10000 entry）
├── spike/            # Notty 探针，仍在编译
├── examples/flows/   # flow JSON fixtures
├── .github/          # ci.yml（push/PR matrix）+ release.yml（stable tag 触发）
└── dune-project      # 版本号 + PAR 依赖；无根 dune 文件（配置在 dune-project + per-dir dune）
```

调用链：`bin/main.ml`（Cmdliner 分发）→ `lib/par_code_setup.ml`（建 Runtime、注册 tools/agents/中间件）→ PAR SDK ReAct loop → `~/.par/par.db`（SQLite WAL：memory_entries / conversations / checkpoints）。根文件另有 `Makefile`、`README.md`（用户文档）、`CHANGES.md`（发布记录）、`.editorconfig`。

## WHERE TO LOOK

| 任务 | 位置 | 备注 |
|---|---|---|
| lib 模块职责 / 接口 / lib 级约定 | `lib/AGENTS.md` | 模块地图、LOC、约定、反模式全在彼处 |
| CLI 子命令 / flag / 分发 | `bin/AGENTS.md` | 唯一 OCaml 入口；触 11 个 lib 模块，全库最宽耦合 |
| 单测约定 / 版本断言 | `test/AGENTS.md` | 单个 `test/dune` stanza，chdir 隔离；版本断言在 `test/test_par_code.ml:2` |
| e2e harness | `test/integration/AGENTS.md` | `run.sh`、`harness.sh` API、loopback fault server |
| 角色、用量与团队执行 | `lib/par_code_team.ml`、`par_code_team_workflow.ml`、`par_code_team_worker.ml`、`par_code_team_run.ml` | PAR 实例保存运行状态。辅助调用禁止覆盖主会话，审批按请求串行，任务按 ID 关联，进度不明禁止重放 |
| 交付与模板 | `lib/par_code_team_delivery.ml`、`par_code_snapshot.ml`、`par_code_team_catalog.ml`、`par_code_team_learning.ml` | 复核目录、基线、版本和字节。保留 PAR 的文件末尾换行标记，禁止宿主补写字节。经验和运行记录分开，学习不得增加权限 |
| 团队交互与验收 | `lib/par_code_team_ui.ml`、`test/test_par_code_team.ml`、`test/integration/repl/daily_work_test.sh`、`test/storage_qa.py` | 入口 `/team`、`/agents`、`/roles`、`/teams`。外部命令仅适用于可信项目 |
| 自定义 skill / 命令 | `lib/par_code_skills.ml` + `lib/par_code_distill.ml` | `/skills` + `/distill`；manual-only；细节在 `lib/AGENTS.md` |
| 项目/用户指令与 `/memory` 管理 | `lib/par_code_instructions.ml` + `lib/par_code_memory_ui.ml` | AGENTS.md/CLAUDE.md 加载（32K/64K，project 后置优先）；`/memory` 纯解析渲染 |
| 安装 / 打包 / 平台 | `scripts/` | 无子 AGENTS.md（score 3）；平台与 FTS5 规则见本文件 |
| 查"为什么做了 X" | `docs/DECISIONS.md` | append-only，~140 条，6 字段格式 |
| CI / 发布流水线 | `.github/workflows/` | release.yml 只认 stable tag，actions 按 commit SHA 钉 |

## CODE MAP

| Symbol | 类型 | 位置 | 外部引用* | 角色 |
|---|---|---|---|---|
| `Par_code_ui` | module | `lib/par_code_ui.ml` | 483 | 渲染内核：抽象层 + 表格 / 成本 / 工具行 |
| `Par_code_memory` | module | `lib/par_code_memory.ml` | 153 | 记忆层（SQLite WAL + FTS5/vec0） |
| `Par_code_config` | module | `lib/par_code_config.ml` | 132 | 配置加载 / 合并（1216 行） |
| `Par_code_mode` | module | `lib/par_code_mode.ml` | 124 | Plan/Build 模式状态 |
| `Par_code_ui_markdown` | module | `lib/par_code_ui_markdown.ml` | 120 | streaming markdown→ANSI 状态机；`has_pending` 供工具行前刷半行 |
| `Par_code_goal` | module | `lib/par_code_goal.ml` | 77 | 持久 goal 状态 |
| `Par_code_plan_tools` | module | `lib/par_code_plan_tools.ml` | 73 | plan 工具族 |
| `Par_code_screen` | module | `lib/par_code_screen.ml` | 63 | 全屏 TUI，4393 行，全库最大文件 |
| `Par_code_recovery` | module | `lib/par_code_recovery.ml` | 新 | 中断恢复 banner、动作命令与 discard 结果归并 |
| `Par_code_instructions` | module | `lib/par_code_instructions.ml` | 新 | 用户/项目指令加载（AGENTS.md/CLAUDE.md） |
| `Par_code_memory_ui` | module | `lib/par_code_memory_ui.ml` | 新 | TUI `/memory` 纯解析与渲染 |
| `Par_code_checkpoint` | module | `lib/par_code_checkpoint.ml` | 63 | 长会话连续性；手动 /checkpoint 不触发提取 |
| `Par_code_setup.setup_runtime` | val | `lib/par_code_setup.ml` | 每个子命令 | Runtime 引导，全库汇聚点 |
| `Par_code_repl.run` / `run_single_shot` | val | `lib/par_code_repl.ml` | 8（+~20 内部依赖） | REPL 循环 / `par ask`；2956 行的 hub |

\* 外部引用为 lib/bin/test 中 `Module.` 限定引用的实测计数，签名变更按此排爆炸半径。公共面：28 个 `.mli`；其余模块未封装，bin 直接依赖其表面，改它们等于改 bin。

## CONVENTIONS

仅列跨模块约定；lib 内部约定（per-turn 记忆注入、辅助 agent `~save:false`、128k `context_window_override`、`think_tag_strip` 本地构造、800 行限制、原子写）见 `lib/AGENTS.md`。

- 对话超过 `context_budget_tokens` 时，送模型的上下文替换为最近 checkpoint 的**完整摘要**（Task/Decisions/Files/Interfaces/Open threads）；无 checkpoint 时用 `Par_code_context.fallback_summary` 保留原始请求与最近用户消息；**完整会话仍持久化**，回合后把新增尾巴合并回存档（v0.19.0；`PAR_COMPACT_NON_DESTRUCTIVE=0` 可回退）
- 上下文估算（`Par_code_context.token_estimate`）区分 ASCII（约 4 字符/token）与非 ASCII（2 token/codepoint），并可通过 `~overhead_tokens` 计入 system prompt + 工具 schema（`request_overhead_tokens`）；REPL 的 status `ctx%`、压缩触发/after、`/cost` 都使用含开销的估算
- 项目/用户指令（`Par_code_instructions`）从 `~/.par/AGENTS.md`、`~/.par/CLAUDE.md`、项目根 `AGENTS.md`、`CLAUDE.md` 加载，项目级后置以在冲突时优先；跳过符号链接/二进制，单文件 32 KiB、总 64 KiB，UTF-8 安全截断；通过 `build_instructions_appendix` 同时注入 TUI 与 `run_single_shot`，`/health` 输出 `Instructions: ...`
- 记忆（强记忆）：embedding 是可选增强，未配置或创建失败时 `Par_code_setup` 使用 disabled embedding service，启动不失败（配置了但失败时 warning）；空 key 的 OpenAI 兼容 profile 走 PAR `Custom` transport（无 Authorization 头），Ollama 用 `ollama` 占位 key。`Par_code_memory.recall` 在 hybrid/FTS 返回空时做参数化 `LIKE ESCAPE` 子串回退（按 project scope、更新 usage_count），解决 FTS5 unicode61 把连续中文当单 token 导致中文查不到及提取器去重失效；TUI `/memory` 支持 list/search/show/forget（y/n 确认）/export（默认 `MEMORY.md`，原子写）。未配置 `embedding_model` 时启动调用 `Par_code_embedding.discover` 探测本地源（配置 base、活动 loopback provider、`OLLAMA_HOST`、Ollama/LM Studio/llama.cpp/vLLM 默认端口），真实 `/embeddings` 向量长度决定 dimension；`PAR_EMBEDDING_AUTO_DETECT=off` 关闭；向量索引记录 base_url/model/dimension，变化时清空重嵌，维度变化重建 vec 表，vec0 缺失仅告警并降级关键词。`vendor/sqlite-vec` 由 `bin/dune` 编译到可执行文件旁并由安装/升级包携带。
- 每次 invoke / 落库前 `Par_code_payload.sanitize` 清洗会话：删孤立 tool result、非对象 tool_call 参数归一 `{}`；所有 agent 带 `context_window_override`（默认 128000）+ `context_strategy:None`（v0.8.1+）
- v0.8.2 交互约定：工具/状态行前先 flush pending markdown；`/cost` 只展示真实计数器；手动 `/checkpoint` 不触发提取；doom-loop action-streak 排除 bash/编辑（细节在 `lib/AGENTS.md`）
- v0.9.0 W0/W1/W2（进行中）：用户 skill 放在 `./.par/skills/<id>/skill.md` 或 `~/.par/skills/`；只有 Manual trigger 会被注册为 `/<id>`；SDK 不读 `body_path`，par-code 自己读正文；`/distill` 生成提案、确认后原子写盘，`--force` 先备份（细节在 `lib/AGENTS.md`）
- bash approval 三类：`ask` / `auto_project` / `always`；`ask` 下只有 inspection 命令且路径全部在项目内才自动放行，项目外/敏感/未解析、`find -exec/-delete`、`env`、shell `-c` 必问；`a` 只保存完整命令，历史通配 pattern 忽略；goal 活跃时 `ask` 自动升级 `auto_project`；持久化在 `.par/approvals.json`
- v0.20.2 配置入口分层：默认只用 `par connect` / TUI `/connect`（预设列表、密钥不回显且不入历史、提供商 `/models` 列表选择默认模型、保存即激活）；`par config` 是短摘要+菜单，tuning 字段只在 `par config advanced`，`par config show --all` 才输出全量；`par config set` 保持脚本可用。旧配置无需迁移，`providers` 仍是权威。模型目录缓存在 `~/.par/models-cache.json`，交互启动由 detached child 后台刷新（`PAR_NO_MODEL_REFRESH=1` 关闭）。
- 会话检索归 PAR SDK：`Runtime.search_conversation_history` + `Runtime.reindex_conversation_search`（消息按 `conversation_messages` 行存储，索引在保存事务里维护）；宿主侧不要再建 `conversations` 上的 FTS 或自己注册 `search_history` 工具
- PAR SDK 依赖 `0.23.4-beta.20270103`；tag 固定在 `dune-project` 地板、`ci.yml`、`release.yml` 每个 macOS pin、`docker/linux-bundle.Dockerfile`，`install.sh` / `build-macos.sh` 从 dune-project 解析；Eio ≥ 1.7，Linux release 用 digest 固定的 `manylinux_2_28` x86_64/aarch64 镜像保留 glibc 2.28；宿主子进程统一用 `Par.Process_transport`，不自建 Windows/POSIX 进程树 shim
- Windows 临时支持策略：只支持 WSL2 内运行现有 Linux artifact，项目放在 WSL2 Linux 文件系统；不构建 native `par.exe`，不支持 PowerShell-hosted TUI、`C:\` workspace、Windows 剪贴板或经 WSL interop 调用 Windows 工具。native Windows 仍可另行评估，但不得由 WSL 支持文案暗示已完成
- 缩进：OCaml 2 空格、dune 1 空格（`.editorconfig`）
- 历史记录 append-only：`CHANGES.md` 记"做了什么"、`DECISIONS.md` 记"为什么"，条目只追加不改写

## UNIQUE STYLES

- 中文 prose + 英文 section header（本文件与子目录 AGENTS.md 同款）
- 决策记录走 6 字段格式：tag / before / after / reason / scope / rollback，先记账再动手
- Makefile 仅 5 个 target（build / test / clean / install / dev-deps），其余一律直接 dune

## ANTI-PATTERNS (THIS PROJECT)

硬约束——违反即事故：

1. **PAR SDK 边界**：永不改 `/root/dev/PAR`。编辑 / 创建 / 删除 / `git commit` / `git push` / rebase / 提 PR 全禁止（有 push 权限也不提）；读 PAR 源码理解 API 允许。需要 PAR 改动时，**唯一动作是报缺陷**：先按六字段记进 `docs/DECISIONS.md`（文件 + API + 理由 + 紧迫性），再以本项目身份在 `jcz2020/par` 开 GitHub issue（`gh issue create --repo jcz2020/par`，正文写文件、用 `--body-file`）；即使用户已裁定要改，也走 issue，不在 PAR 仓库改代码 / 提交 / 提 PR。报完**等 PAR 项目自己修**，修好发版后 par-code 再跟进验证；**不在 par-code 侧自建替代实现** —— 绕开会把缺陷盖住，抵消本项目作为 PAR 验证案例的意义（STRATEGY S03，缺口由上游处理）。误改了：`git -C /root/dev/PAR status` → `checkout -- .` 回滚 → 报告，等指示。
2. **版本号不可自动 bump**：`dune-project` 的 `(version …)` 只在用户明确说"发布"时改；同步改 `test/test_par_code.ml:2` 断言；commit `dune build` 重新生成的 `par_code.opam`。
3. **FTS5 必须从 amalgamation 编译**（`-DSQLITE_ENABLE_FTS5`），OS 包 sqlite3 不进 release binary。版本锁 `scripts/sqlite-amalgamation.version`（Linux Dockerfile 与 macOS 脚本共用同一版本号）；Dockerfile 提取版本只用 `grep -E '^[0-9]+'`，绝不用 `cat | tr -d`（注释行会被拼进去）。
4. **并行 agent 禁止 git 写操作**（`stash` / `checkout -- .` / `revert` / `reset` / `clean`）；build 失败只修自己的文件，不动别人的；隔离验证用 `dune build` 的 `_build/`。违反会互相覆盖丢工作（v0.3.1 Wave 1 踩过）。
5. **PAR SDK 钉 tag，不钉分支 tip**：地板写在 `dune-project` 的 `(par (>= 0.23.4-beta.20270103))`；硬编码在 `.github/workflows/ci.yml`、`.github/workflows/release.yml` 每个 macOS pin 和 `scripts/docker/linux-bundle.Dockerfile`，并由 `test_par_code_docs` 校验。`scripts/install.sh` 与 `scripts/build-macos.sh` 从 dune-project 读取同一版本再 pin（各自写死的那份曾与源码脱节，报成 opam 的“no matching version”）。
6. **披露规则**：committed 产物不得出现外部项目 / 公司名。
7. `lib/par_code_version.ml` 由 dune 生成（gitignored），不可手编。
8. **embedding 绝不阻断启动**：`embedding_model` 未配置或创建失败必须降级为关键词检索（`disabled_embedding_service`），不能 exit；空 key 的 OpenAI 兼容本地端点必须能聊天（Custom transport，无空 Bearer），Ollama 占位 key 保持。
9. **中文记忆不能只靠 FTS5**：unicode61 把连续 CJK 当单 token；改 `Par_code_memory.recall` 时保留空结果子串回退，并保持 scope 隔离与参数化查询。

## COMMANDS

```sh
make dev-deps     # 从 dune-project 读取 PAR 标签并安装本项目开发与测试依赖
dune build        # = make build；重新生成 par_code.opam + lib/par_code_version.ml
dune runtest      # = make test；Alcotest 单元测试
bash test/integration/run.sh    # e2e，CI 在 Linux 跑。终端验收需 tmux，跳过的用例不计为通过
dune exec -- par --version; dune exec -- par; dune exec -- par ask "…"
scripts/build-macos.sh [ver]    # dylib bundle + install_name/RPATH 重写（有意不签名）
scripts/checksums.sh            # checksum-*.txt → checksums.txt
docker build --build-arg VERSION=… -f scripts/docker/linux-bundle.Dockerfile --output type=local,dest=artifacts/ .
```

发布（仅在用户明确说"release"后）：bump 流程见 ANTI-PATTERNS #2 → push stable tag `vX.Y.Z`（无 pre-release 后缀）→ release.yml：linux-x64 → linux-arm64 → macos → coordinate → GitHub Release。

## NOTES

- `docs/` 的 v*.md、*-ROADMAP.md 是历史文档，不是现状；战略与路线图描述目标，当前 `.mli` 为权威
- `docs/DECISIONS.md` 保留历史。战略约束、里程碑状态、实际发布分别查 `docs/STRATEGY.md`、`docs/ROADMAP.md`、`CHANGES.md`。
- CI 只容忍 PAR pin 的 exit code 31，其他非零一概失败。主干矩阵为 ubuntu-22.04 / ubuntu-24.04-arm / macos-15 / macos-15-intel，CI 集成测试仅 Linux。
- CI 失败后重发：fix → push main → 删旧 tag → 建新 tag → push tag；release.yml `cancel-in-progress: false`
- 本机可验证：Termux 自身没有 OCaml，但 Ubuntu proot 里有 `~/.opam/5.4.0`（OCaml 5.4.0 + dune 3.24.2）和现成脚本 `~/par-code-build.sh` / `~/par-code-test.sh`；把脚本**路径**交给 `proot-distro login ubuntu -- /bin/bash <script>`（不要用 `bash -lc` 内联，`$()` 会被外层展开）。作者 Linux 主机的 switch 是 `/root/dev/PAR`（OCaml 5.4.1）
- 子目录知识库：`lib/`、`bin/`、`test/`、`test/integration/`——细节在彼处，本文件不重复；`scripts/`、`docs/` 无子文件（分数不足），跨切面规则只在本文件
- 超 800 行限额的文件：`screen` 4393、`repl` 2956、`ui` 1283、`config` 1216、`upgrade` 1041、`setup` 1021——新增功能优先拆模块，勿继续堆行
