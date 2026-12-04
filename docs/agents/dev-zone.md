# 开发区索引与读点账本

本文定义本仓库在同仓分区架构下的三区边界（产品出货集、共享开发区、本地保留开发期区），登记全部非出货目录的读取点与治理规则。

重算当前工作区受管体积统计请运行 `lua tools/cli.lua size --report`；检查指定文件的 `se-fish-budget-v1` token 数请运行 `lua tools/cli.lua size <file1> [file2...]`。

## 同仓三区边界

仓库按是否出货与是否入 Git 分为三区，全部由门禁强制锁定。

1. **产品出货集（Git 受管，分级上限 3 MiB）**。唯一真源在 [tools/deploy_plan.lua](../../tools/deploy_plan.lua) 的 `M.REALMS` 与 `M.MANIFEST`，覆盖 `client/`、`common/`、`server/` 共 21 个一级条目（`client` 8、`common` 5、`server` 8；其中包含以「物理同树、门禁隔离」策略接入的 3 个 Studio 运行时测试目录 `client/test`、`common/test`、`server/test`，见 [ADR-0047](../adr/0047-adopt-studio-runtime-test-framework.md)）。目录结构由 [ship_manifest_guard_test.lua](../../tests/native/guards/ship_manifest_guard_test.lua) 守卫（三端出现未登记一级路径或非 `.lua` 文件立即红灯），单文件体量由 [tools/size_budget.lua](../../tools/size_budget.lua) 的 5500 token 门禁守卫；[tools/repo_budget.lua](../../tools/repo_budget.lua) 在 `product` 桶之前前置拦截 `dev-studio-tests`（`dev` 分级，上限 `256 KiB` = `262144` B，文件数 `*`），使 `product` 桶（3 MiB = `3145728` B，文件数 `*` 不锁死）仍只计量正式业务与包代码，在兜住出货集总量的同时与按 5500 token 拆分新文件解耦。
2. **共享开发区（Git 受管，分级上限）**。所有 CI 与协作者冷 clone 必须读取的测试、工具、知识文档、受管技能与 CI 离线只读引擎真源（`EggyAPI.lua` 与 `data/`）。由 `repo_budget.lua` 的 `dev-*` 分级上限约束，不进入地图部署。
3. **本地保留开发期区（`.gitignore` 忽略，不入 Git，磁盘本地保留）**。仅用于本地开发期查阅、缓存或试玩复盘的大二进制与派生文件，已通过 `git rm --cached` 移出版本库并在 `.gitignore` 登记，同时由 `repo_budget.lua` 的 5 个 `zero-*` 桶锁死 `0 B / 0 文件`，防止 `git add -f` 回流。

## 开发循环导航

去权威化后，不再以 `.metrics/` 或 `docs/uml/se-fish.edn` 作为真源。日常任务按以下入口查找资料。

| 阶段 | 任务 | 唯一入口 |
|---|---|---|
| write | 查术语、玩法规格与配置真源 | [GLOSSARY.md](../../GLOSSARY.md)、[GameSpec.md](../GameSpec.md)、`common/rules/game_cfg.lua` |
| write | 查编码规范与架构分层边界 | [CODING_STANDARDS.md](../../CODING_STANDARDS.md)、[architecture.md](../architecture.md)、[tools/arch_policy.lua](../../tools/arch_policy.lua) |
| write | 查 Spoke 运行时与官方包约束 | [.dsh/skills/spoke/SKILL.md](../../.dsh/skills/spoke/SKILL.md)、[packages-reference.md](../packages-reference.md) |
| write | 查引擎 API 与历史决策 | `lua tools/cli.lua docs search`、[ADR 索引](../adr/README.md) |
| test | 跑单测、守卫、体积与类型门禁 | `lua tools/cli.lua test`、`lua tools/cli.lua size`、`lua tools/cli.lua emmylua` |
| deploy | 镜像三端到宿主并做编辑器校验 | `lua tools/cli.lua deploy`（末行核对 `editor_verified=true`） |
| accept | 跑条款反推与编辑器试玩取证 | `lua tools/cli.lua acceptance --check`、[acceptance/README.md](../acceptance/README.md)、[editor-cli.md](editor-cli.md) |
| archive | 查阅已归档美术工作流 | `git show art-workflow-archive-v1:docs/agents/art-pipeline.md` |

## 共享开发区读点账本（Git 受管）

读取点按开发循环五类标注，分别为 `write`（编写与评审）、`test`（离线单测与守卫）、`deploy`（同步与部署）、`accept`（试玩与条款验收）、`archive`（历史追溯）。

| 目标路径 | 预算桶（上限） | 读取点 | 读者 | 失效条件 |
|---|---|---|---|---|
| `client/test/`、`common/test/`、`server/test/` | `dev-studio-tests`（256 KiB） | test / accept | SE 编辑器试玩 VM 与 `playtest_ctl.lua studio-test`（物理同树、门禁隔离，不计入 `product` 桶；[ADR-0047](../adr/0047-adopt-studio-runtime-test-framework.md)） | 对应 Studio 运行时测试套件废弃或框架退场时清理 |
| `tests/native/`、`tests/support/`、`tests/probes/` | `dev-tests`（3200 KiB / 3.125 MiB） | test / accept | `busted`（`fast`、`full`、`guards`、`spec`）、`tools/acceptance.lua` 与 CI | 对应业务模块或条款删除时同步清理 |
| `tools/` | `dev-tools`（600 KiB） | write / test / deploy / accept | `lua tools/cli.lua`、CI 与 pre-commit | 工具对应子命令废弃时删除 |
| `types/` | `dev-tools`（600 KiB） | write / test | EmmyLua（`.emmyrc.json`）、`package_types_guard_test.lua` 与 `types/studio_test/`（Studio 运行时测试契约） | 对应 `packages/` 或 Studio 测试底座删除时同步删除 |
| `.github/`、`.vscode/`、根工程配置（7 文件） | `dev-tools`（600 KiB） | write / test / deploy | GitHub Actions、VS Code、`busted`、EmmyLua、Git、`eggy_json_guard` | 对应工具退出工作流时清理 |
| `docs/acceptance/`、`docs/adr/`、`docs/agents/`、`docs/research/`、`docs/GameSpec.md`、`docs/` 其余根文档、根知识文档（4 文件） | `dev-docs`（600 KiB） | write / test / accept / archive | 开发者、agent、`tools/acceptance.lua` 与文档守卫 | 结论完全落地并归档或规范改版时更新 |
| `.agents/`、`.dsh/` | `dev-skills`（256 KiB） | write / accept | `verify-se-fish` 与上游同版本 `spoke` 技能（ADR-0022） | 试玩流程变更或升级 `spoke` 时替换 |
| `EggyAPI.lua` | `dev-engine-refs`（800 KiB） | write / test | CI `lua tools/cli.lua emmylua`（缺它实测产生 313 条诊断）与本地 IDE | 未来打包进 Release 供 CI 下载后转入本地保留区 |
| `data/`（5 文件） | `dev-engine-refs`（800 KiB） | test / deploy（反向 `sync`） | `attack_animation_test.lua`、`01_placeholder_asset_visual_test.lua` 与 `sync.lua` | 未来拆分测试资产真源或打包进 Release 后转入本地保留区 |

## 本地保留开发期区账本（不入 Git，磁盘保留）

以下目录与文件留在本地工作区满足日常开发、调试与查阅需求，由 `.gitignore` 忽略并由 `repo_budget.lua` 的 `zero-*` 桶锁死 `0 B / 0 文件`。

| 本地路径 | 预算桶（锁定） | 原受管体积 | 读取点 | 本地用途与重建方式 |
|---|---|---|---|---|
| `docs/design/` | `zero-design-bin`（0 B / 0 文件） | 7 文件 / 4,508,217 B | archive | 本地查阅策划原始表格与需求稿；已沉淀至 `docs/GameSpec.md` 与 `common/cfg/`，不入版本库 |
| `.metrics/` | `zero-metrics`（0 B / 0 文件） | 9 文件 / 733,552 B | archive | 本地按需运行 `crapper`、`dry`、`mutate` 的质量快照缓存 |
| `docs/uml/` | `zero-uml`（0 B / 0 文件） | 1 文件 / 317,115 B | write（可选） | 本地 `dsh-uml-viewer` 按 `policy.edn` 生成的视图投影，已与 `arch_policy_test.lua` 解绑 |
| `EggyEditorAPI.lua` | `zero-editor-stub`（0 B / 0 文件） | 1 文件 / 87,904 B | write（偶发） | 本地查阅编辑时 API（`.emmyrc.json` 已忽略、CI 零读取），`lua tools/cli.lua sync` 可从宿主随时重建 |
| `evidence/` | `zero-evidence`（0 B / 0 文件） | 5 文件 / 45,151 B | accept（本地） | 本地试玩会话过程记录；不再参与 `tools/acceptance.lua` 仓库反推，正式试玩结论归档至 Issue/PR |
| `tmp/`、`target/`、`.toolcache/`、`learn/`、`log.txt`、`luacov.*.out` | `.gitignore` 忽略 | 无 | write / test / accept | 临时截图、测试缓存、工具下载与个人学习产物，随时可删可重建 |

## 体积收敛效果

以 `46257bd1` 为整治起点（772 文件 / 12,868,200 B，产品占 20.16%），移出 5 类本地保留开发期内容（23 文件，含后续新增的第 5 份 `evidence/`）后，仓库受管体积降至约 6.89 MiB（755 文件 / 7,228,691 B），净减约 5.38 MiB（降幅 43.8%），产品出货集占比升至 35.9%，三端产品内容零改动。历史 pack（`.git`）体积回收由独立历史重写方案执行（详见历史清洗记录）。
