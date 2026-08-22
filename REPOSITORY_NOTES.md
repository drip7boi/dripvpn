# 仓库维护记录

## 2026-08-23：非侵入式治理

本轮只增加仓库级说明，没有修改任何安装脚本、协议配置、AWS 节点代码、Docker Reality、TLS、服务器配置或现有 README。

新增：

- `AGENTS.md`：明确默认分支、定制开发分支、上游同步和生产/VPS 操作边界；
- `BRANCH_STATUS.md`：记录当前 `master` 与 `codex/aws-node-optimization` 的职责，防止治理任务误删或误合并正在开发的功能线。

当前 `codex/aws-node-optimization` 继续保持独立开发状态。本轮不改变它，也不改变 `master` 的运行逻辑。
