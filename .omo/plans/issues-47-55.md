# 计划：修复 2026-12-09 新增 issue #47–#55

> 状态：实施中 · 基线 `main@d967508`（v0.18.10）· 冻结日期 2026-12-09
> 来源：jcz2020/par-code issues #47–#55（2026-12-09 13:35 提交）

## 目标

把 9 个 issue 按可验证的行为修掉：#47 #48 升级链路、#49 resize 重绘（macOS 待真机确认）、
#50–#53 #55 窄屏/鼠标下的 TUI 正确性、#54 集成测试 harness 的空格路径。

## 非目标

- 不改 PAR SDK；上游缺口仍按项目规则报 issue。
- 不重构 TUI 视觉风格，不改默认手势（`mouse_drag=select` 保留）。
- 不 bump 版本号、不发版（等用户明确说发布）。

## 阶段与验收

### A. 窄屏正确性（#50 #51 #53 #55）

| 项 | 验收 |
|---|---|
| 状态栏降级 | 宽度 40/20/16/14/10/6：不截断单词中间、无悬空 `│`；窄到放不下模型时保留完整 `build`/`plan`，再窄才退到 `b`/`p`；模型截断带 `…` |
| Ctrl-R 搜索行 | 窄窗口优先显示查询与当前匹配；14 列能看到 `` `he': /help ``，更窄时用 `…` 保留匹配尾部 |
| picker 极小窗口 | body 容量为 0 时明确显示 `window too small`，且 Enter 不再确认不可见选项；footer 按可用宽度选短文案 |
| 极矮窗口 | `height=3` 保留 输入+规则+状态，`height=2` 保留 输入+状态，`height=1` 保留输入；不再静默丢状态栏 |

验收：`test_par_code_screen` 新增纯函数用例；proot tmux 在 40/20/16/14/10/6 与 10x4/3/2 抓帧。

### B. 鼠标点击（#52）

默认 `mouse_drag=select` 下按下只记录候选选择；Release 且没有移动 → 走 `handle_click`（tap to expand / 工具行），移动过才复制选择。

验收：proot tmux 20x6 点击 `tap to expand` 立即展开；拖选仍可复制（单测 `click_or_selection` 纯函数）。

### C. resize 重绘（#49）

`frame_sig` 纳入终端尺寸；收到 `Resize` 后 0.5s 内持续重绘，覆盖 SIGWINCH 尺寸晚到的情况。

验收：proot tmux 20x6→40x20 空闲放大立即满屏（本机已通过，作为回归）；macOS 真机按 issue 步骤确认（结论标注）。

### D. 升级包完整性（#47）

- 预编译包内 `par` + 捆绑库作为一个事务安装：逐个备份 → 落位 → `par --version` 冒烟 → 成功清理备份 / 失败整体回滚。
- 卸载删除清单：`bin/par` + `libsqlite3*` / `libgmp*`（`.so*` / `.dylib`），保留 config/db。
- 加真实包布局 fixture 的单测：成功、冒烟失败回滚、卸载清单。

### E. update 语义（#48）

- `par update` 与 `update --check` 忽略 24h 启动缓存，强制远端；`PAR_NO_UPDATE_CHECK` 仍提供显式离线读缓存。
- `--check`：远端更新 → `latest: vX`（exit 1）；相同 → up to date（exit 0）；远端更老 → `installed is newer`（exit 0）。
- 升级成功后回写 cache；新增 cache 决策与 check 文案纯函数测试 + CLI 集成测试（`PAR_MIRROR=127.0.0.1:9` 证明不会用缓存冒充远端）。

### F. 集成 harness（#54）

`tmux_spawn` 对 `HOME`、`PAR_BIN` 做 shell 转义；新增 `repl/path_space_test.sh`：把二进制放到含空格目录，`tmux_wait_for '›'` 必须成功。

## 验证环境

- 构建/单测：proot Ubuntu `~/par-code-build.sh`、`~/par-code-test.sh`。
- 真机 TUI：proot 内 tmux（`-L` 独立 socket），`capture-pane` 存档到 `~/par-issue-qa/fix/`。
- 升级：临时 HOME + 本地 fixture 目录，不联网（`PAR_MIRROR=127.0.0.1:9` 或缓存注入）。

## 回滚

每阶段一个 commit，`git revert <sha>` 可整批回滚；无数据格式迁移（cache 字段未变，卸载新增文件清单是新增行为）。
