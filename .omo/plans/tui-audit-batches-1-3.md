# 计划：TUI 缺陷审查第 1/2/3 批修复

> 状态：实施中 · 基线 `main@20d20b5`（v0.18.7）· 来源文档：`par-code_TUI_缺陷审查(2).md`、`PAR_CODE_TUI触摸滚动与文本选择方案.md`
> 冻结日期：2026-12-06

## 目标

把缺陷审查中「建议修复顺序」的前三批完整落地，每批一次原子提交；触摸方案只做方案文档要求的「真实事件可观测」部分，不改默认手势。

## 非目标

- 不做触摸方案第 5 节的默认手势切换（先等真机事件日志）。
- 不改 PAR SDK；上游能力缺口按项目规则报 issue 或在宿主侧做成可观测入口。
- 不重做视觉风格；只修行为正确性、可恢复性与性能结构。

## 第 1 批：输入与审批正确性

| 项 | 验收 |
|---|---|
| 审批弹窗 Enter=拒绝 | 提示 `[Enter] deny`，按 Enter 关闭弹窗并返回拒绝；Esc/Ctrl-C 不变 |
| 弹窗长内容可滚动 | PgUp/PgDn（及滚轮）滚动 body，footer 显示位置；窄屏仍看得到当前行 |
| 弹窗鼠标不穿透 | 弹窗打开时鼠标事件只作用于弹窗（滚轮滚动、选项可点），不会点到 transcript |
| 多行 composer | 有换行时 Up/Down 在行间移动；首行 Up 才进历史、末行 Down 才退历史；进入历史前保存草稿、退出时恢复 |
| 回合中 Alt+Enter | 插入换行而不是排队提交；反斜杠续行同样可达 |
| 历史文件可逆 | 多行 prompt 保存后重启仍为一条；旧逐行格式可继续读；写入失败不再完全静默 |

验收：`test_par_code_screen` 新增纯函数用例 + 全量 dune runtest 绿。

## 第 2 批：上下文与任务控制

| 项 | 验收 |
|---|---|
| `/sessions` 切换 | 切换后清空 transcript、画会话边界、渲染所选会话的 user/assistant 文本；turn_count 从会话元数据恢复 |
| `!command` 流式 | 运行中逐行显示 stdout/stderr；状态行显示运行时长；Esc/Ctrl-C 只终止该命令并显示取消状态；结束后显示退出码与耗时 |
| Capped 展开 | 被 60 行截断的内容可点击/`Ctrl-O` 展开看全文；再点收起；提示文字说明可展开 |
| 工具完整结果入口 | 展开详情里保留引擎的 `full output: <path>` 标记（引擎已落盘），不谎称已显示全文 |

验收：screen 纯函数用例 + integration shell 行为 + tmux 真实终端截图。

## 第 3 批：渲染与文本基础设施

| 项 | 验收 |
|---|---|
| 统一宽度/字素模块 | 新 `par_code_text.ml` 提供宽度、字素边界、字符数；selection、markdown 表格、composer、screen 共用 |
| grapheme 安全编辑 | 退格/左右移动/删除按字素簇（组合符、ZWJ、VS16、肤色、地区旗帜） |
| picker / Ctrl-R 非 ASCII | 中文等输入进入查询，退格按 UTF-8 边界 |
| 语义复制 | 复制代码块/表格时去掉边框与右边距，得到可粘贴原文 |
| 长会话成本 | transcript 追加 O(1)；帧只物化可见窗口；Tools entry 与其他 entry 一样有按宽度/密度的渲染缓存 |
| 回合间距 | 空行真实占一行（`runs_to_image []` 已有行为，改为显式 blank 行并测试） |
| 窄屏 picker | 可视行数来自最终布局预算，选中项始终可见 |
| `@` 补全 | token 取光标所在 `@word`；点文件纳入候选（仍跳过 .git/_build 等）；索引有 TTL 刷新 |

验收：新增纯函数用例 + 全量测试 + proot tmux 真机走查（输入、审批、折叠、滚动）。

## 回滚

每批一个 commit，按 `git revert <sha>` 即可整批回滚；无数据格式迁移依赖（历史文件新格式向后兼容读旧格式，旧版本读不到新格式行会忽略，不崩溃）。

## 验证环境

- 构建/测试：proot Ubuntu `~/par-code-build.sh`、`~/par-code-test-full.sh`（脚本路径传入，不内联）。
- 真实界面：proot 内 tmux 运行 `_build/default/bin/main.exe`，用 `send-keys` 操作、`capture-pane` 存档；颜色/CJK 证据用截图以外的方式仅作烟雾验证。
