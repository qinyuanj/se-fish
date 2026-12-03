# 领域文档（Domain Docs）

工程类 skill 探索本仓库代码前该读什么。

## 探索前先读

- **`GLOSSARY.md`**（仓库根）：领域术语表，给出每个玩法概念该说的词与该避开的说法。
- **`docs/adr/`**：先查 [ADR 索引](../adr/README.md)，按需读与你要动的区域相关的 ADR。
- **架构分层**：新增模块或调整依赖前读 [架构分层与依赖门禁](../architecture.md)。
- **工程约定**：修改代码、运行测试或操作编辑器前读 [开发工作流](workflow.md)；出货集边界与开发区读点导航见 [开发区索引与读点账本](dev-zone.md)；质量工具（dsh-uml-viewer 插件的 `uml_crap`、`uml_mutate`、`uml_dry`，范围在 `uml-quality.json` 的 `standardTools`）见开发工作流的「架构图与质量工具」。
- **Spoke 调研**：改 Spoke 运行时、评估上游做法或写架构方案前，读 `docs/research/SPOKE_ARCHITECTURE_REPORT.md`（本仓现状快照）与 `docs/research/SPOKE_BASE_DEFENCE_RESEARCH.md`（上游 05_BaseDefence 固定提交调研）。
- **美术资产**：美术创作工作流已从主线移除，完整保留在 git tag `art-workflow-archive-v1`（`git show art-workflow-archive-v1:docs/agents/art-pipeline.md`）；现存资产盘点见 `docs/art-model-inventory.md`，尺寸口径见 `docs/adr/0004-fish-asset-scale.md`。

不存在的文件**静默跳过**。`/domain-modeling` 在术语或决策真正定下来时按需创建。

## 文件布局

单 context（本仓库就是这个布局）：

```
/
├── GLOSSARY.md
├── docs/adr/
│   └── 0001-....md
└── client/  common/  server/     ← 三端代码（官方强制的 SE 工作区根）
```

出现 `GLOSSARY-MAP.md` 时才是多 context：根放系统级决策，`<context>/GLOSSARY.md` 与 `<context>/docs/adr/` 放各自的。

## 用术语表的词

输出里提到领域概念时（issue 标题、重构提案、假设、测试名），用 `GLOSSARY.md` 定义的说法，不要漂到术语表明确避开的同义词。

需要用的概念术语表里没有，是个信号：要么你在发明项目不用的说法（回头想想），要么是真空缺（记下来交给 `/domain-modeling`）。

## ADR 冲突要摆到台面上

输出与既有 ADR 冲突时，明说，不默默覆盖：

> _与 ADR-NNNN（……）冲突，但值得重开，因为……_
