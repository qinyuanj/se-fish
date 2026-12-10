# 领域文档

工程技能探索代码库时应如何使用本仓库的领域文档。

## 探索前读取

- 根目录的 **`GLOSSARY.md`**；或者
- 根目录的 **`GLOSSARY-MAP.md`**（如果存在）：它指向每个 context 各自的 `GLOSSARY.md`，读取与当前主题相关的文件。
- **`docs/adr/`**：读取与即将修改的领域相关的 ADR。在 multi-context 仓库中，还要检查 `src/<context>/docs/adr/` 下该 context 的决策记录。

如果以上文件不存在，**直接继续**。不要提示文件缺失，也不要建议提前创建。`/domain-modeling` 技能（可通过 `/grill-with-docs` 和 `/improve-codebase-architecture` 使用）会在术语或决策真正得到确认时按需创建它们。

## 文件结构

Single-context 仓库（大多数仓库）：

```
/
├── GLOSSARY.md
├── docs/adr/
│   ├── 0001-event-sourced-orders.md
│   └── 0002-postgres-for-write-model.md
└── src/
```

Multi-context 仓库（根目录存在 `GLOSSARY-MAP.md`）：

```
/
├── GLOSSARY-MAP.md
├── docs/adr/                          ← 系统级决策
└── src/
    ├── ordering/
    │   ├── GLOSSARY.md
    │   └── docs/adr/                  ← context 级决策
    └── billing/
        ├── GLOSSARY.md
        └── docs/adr/
```

## 使用 glossary 的词汇

当输出涉及领域概念时（无论是在 issue 标题、重构提案、假设还是测试名称中），使用 `GLOSSARY.md` 定义的术语。不要改用 glossary 明确要求避免的同义词。

如果所需概念尚未收录到 glossary，说明可能正在创造项目中并不存在的说法（应重新考虑），或者确实存在术语缺口（记录下来供 `/domain-modeling` 处理）。

## 标记 ADR 冲突

如果输出与现有 ADR 矛盾，应明确指出，而不是静默覆盖：

> 与 ADR-0007（event-sourced orders）矛盾，但值得重新讨论，因为……
