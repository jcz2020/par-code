# PAR 0.23.2 · 行尾与并行交付验收

2026-12-27 在 `main@dc56ebe` 的工作区副本上验证。par-code 仍为 0.21.0，未发布。上游 [预发布标签 `v0.23.2-beta.20261227`](https://github.com/jcz2020/par/releases/tag/v0.23.2-beta.20261227) 指向 `b1adb7c`，包含 `3e5ccca` 的修复与 `606847e` 的二进制读写断言。本记录更新[团队验收](M7-TEAM-QA.md)中 [PAR #76](https://github.com/jcz2020/par/issues/76) 的结论。

## Results

| 验收项 | 结果 | 观察 |
|---|---|---|
| #76 最小复现 | PASS | 相同新增文件差异，0.23.1 暂存 `"done"`（4 字节），0.23.2 暂存 `"done\n"`（5 字节） |
| SDK 补丁与实际写入 | PASS | 上游补丁组 24 项，包含新增、修改、混合行尾、相邻文件、多块偏移、上下文不匹配和试运行 |
| 部分审批 | PASS | 只升级依赖时两个新增单测失败。适配后保留旧侧、新侧和共享末行标记。终端取消第一项，原文件不变，另外两个文件分别变为 `"new\n"` 和 `"new"` |
| 分块覆盖写入 | PASS | 单独接受或拒绝文件末尾修改，比较完整内容。覆盖添加末行、删除末行、仅切换末尾换行、末尾空行和共享上下文 |
| 两个开发角色 | PASS | 分别测试同时新增两个 5 字节文件、两个 4 字节文件，以及同时修改已有的两个文件，一个增加换行、另一个删除换行。交付后和重启清理后直接读取字节，未涉及的用户文件保持原样 |
| 保护与撤销 | PASS | 同路径冲突不写回。单测拒绝缺失、字节不符、可执行位变化、工作文件替换为链接。混合行尾用例在清理后用 `/undo` 恢复两个原文件，逐字节比较 |

## Reproduction

Intel Mac，macOS 26.7.3，OCaml 5.4.1，dune 3.23.1，tmux 3.8。独立依赖目录、配置和项目，终端连接本地模拟服务。下列探针只链接发布标签构建的 PAR 库。

```ocaml
let () =
  let module P = Par.Apply_patch in
  let diff = "--- /dev/null\n+++ b/new.txt\n@@ -0,0 +1 @@\n+done\n" in
  let ast = Result.get_ok (P.parse_diff diff) in
  let result = Result.get_ok (P.apply ~read_file:(fun _ -> None)
      ~file_exists:(fun _ -> false) ast) in
  assert (List.assoc "new.txt" result.staged = "done\n")
```

```sh
dune build
PAR_FORCE_VEC_TEST=1 dune runtest --force
bash test/integration/run.sh
prefix="$(mktemp -d)"
dune install --prefix="$prefix" par_code
"$prefix/bin/par" --version
PAR_BIN="$prefix/bin/par" bash test/integration/repl/daily_work_test.sh 'parallel team|partial patch retains'
for mode in cleanup_failure disk ask team history; do
  python3 test/storage_qa.py "$prefix/bin/par" "$mode" || exit 1
done
```

## Regression scope

- 55 个宿主单测程序共 887 项通过。生成的 opam 依赖、CI、三个发布任务和 Linux 镜像均核对固定标签。安装前缀内有可执行程序和向量扩展。
- 集成测试 29 个文件全部通过。27 个文件报告 204 项，另外两个为框架自检及静默服务取消测试。安装后再跑部分审批与并行写回 5 项，全部通过。
- 同一版 SDK 另跑调用持久化 27 项、工作流 16 项、恢复 7 项、租约 3 项、额度 12 项。加上补丁组共 89 项通过。
- 存储专项 5 项通过。终态清理失败后重开无残留。写满专用 64 MiB 测试卷后，交互重试只保存一份答复，脚本返回 1 并分离输出与告警，团队暂停且重启后未重放。大历史库用例完成 15 次冷启动、30 轮保存和完整性检查。
- 大历史库用例要求 3 GiB 可用空间。本机系统盘不足，在测试脚本副本中仅调整该用例的临时目录到独立卷，保留容量检查和全部断言。测试工作目录采用规范路径，以免将系统临时目录别名当作工作文件链接。

## Limits

#76 的文本写回阻塞已解除。链接、删除、二进制与模式变更仍不自动整合。独立目录不限制外部命令访问其他目录，仅适用于可信项目。尚未验证当前改动的四平台 CI、真实模型长任务、另一种 Mac 架构或 #86 的原生崩溃复现。
