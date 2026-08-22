# 分支状态

> 这是仓库治理用的当前快照，不替代 GitHub 实时状态。执行 merge、删除、rebase、上游同步前必须重新核验。

## `master`

- 默认分支。
- 当前按稳定基线处理。
- 主要保留 v2ray-agent 现有脚本结构和历史。
- 普通仓库治理不在这里顺手开发 AWS/VPS 新功能。

## `codex/aws-node-optimization`

- 用户定制开发分支。
- 2026-08-23 审计时相对 `master`：ahead 3 / behind 0。
- 已涉及 AWS 节点脚本、安装脚本、Docker Reality、TLS、文档和 Shell CI 等实际功能修改。
- 状态：**ACTIVE / HOLD FROM GOVERNANCE**。

治理任务对这个分支默认：

- 不自动合并；
- 不删除；
- 不 rebase；
- 不 reset；
- 不把其他仓库治理改动叠进去。

等该功能线自身测试和验收完成后，再单独决定是否合并到 `master`。
