# 钓鱼怎么这么危险啊喂！

蛋仔派对世界版（状态同步，SE）地图的 Lua 源码。

**语言**：思考、进度说明与最终回复一律用中文；产出物见文末「团队协作约定」。

## 按任务读取

- **探索代码**：先读 `docs/agents/domain.md`，按其中指引读取领域资料；ADR 索引在 `docs/adr/README.md`。
- **玩法与术语**：玩法与系统设计以 `docs/GameSpec.md` 与 `common/cfg/` 为准（策划原稿与数值表 `docs/design/` 已移出版本库，仅保留本地开发期查阅）；起名或写玩家可见文案前查 `GLOSSARY.md`。
- **技术方案**：涉及平台能力、工具链或生命周期前，先查 `docs/adr/README.md` 读相关条目；长期边界与引擎探针实测读值已收口沉淀在 [ADR-0045](docs/adr/0045-engine-undocumented-limits-and-self-managed-guards.md) 与[生产开关台账](docs/acceptance/production-switches.md)（[#323](https://github.com/qinyuanj/se-fish/issues/323) 已收口）；[#397](https://github.com/qinyuanj/se-fish/issues/397) 已定案沉淀进 `docs/GameSpec.md` 与共享配置。
- **编码与审查**：编写或审查 SE 业务 Lua 前，读 `CODING_STANDARDS.md`。
- **命名与改名**：批量改名（codemod）与旧名字符串键检查走 `lua tools/cli.lua naming [--recon|--apply|--check]`（#337），改名前先跑 `--recon` 看清单。
- **开发工作流**：修改代码、运行测试、同步宿主或操作编辑器前，以及整理过程产物时，读 `docs/agents/workflow.md`；选测试先看[「按改动选测试」](docs/agents/workflow.md#按改动选测试)。
- **截图**：取证统一走 `lua tools/cli.lua screenshot`，细节见 `docs/agents/editor-cli.md`「截图」条。
- **出货集与开发区**：仓库采用同仓三区划分，出货集真源在 `tools/deploy_plan.lua`（`M.REALMS` 与 `M.MANIFEST`，三端 60 个一级条目，由 `ship_manifest_guard_test` 锁定）；共享开发区与本地保留开发期区的读点账本、三级体积预算与导航见 `docs/agents/dev-zone.md`。
- **架构导航**：架构分层与模块依赖的权威真源是三端源码与 `tools/arch_policy.lua`；`docs/uml/` 已移出版本库仅保留本地生成，不再纳入 `arch_policy_test` 门禁。
- **架构分层**：新增模块、调整模块职责或依赖方向前，读 `docs/architecture.md`；层归属与门禁唯一声明在 `tools/arch_policy.lua`。
- **spoke 运行时**：写或评审调用 `common.packages.spoke.*` 或 `common.packages.spoke_eggy.*` 的代码前，读 `.dsh/skills/spoke/`（库与技能都是上游 spoke 仓库的整包拷贝，两边都不就地修改）；宿主包独立成包、依赖单向，见 [ADR-0022](docs/adr/0022-introduce-spoke-runtime.md)。技能 `references/eggy-integration.md` 允许消费方自选 submodule 或纯拷贝：本仓取纯拷贝，SHA 记账在 [packages 参考](docs/packages-reference.md)。
- **Spoke 调研**：改 Spoke 运行时、评估上游做法或写架构方案前，读 `docs/research/SPOKE_ARCHITECTURE_REPORT.md`（本仓现状快照）与 `docs/research/SPOKE_BASE_DEFENCE_RESEARCH.md`（上游 05_BaseDefence 固定提交调研）。
- **场景几何与动态单位**：改动场景预摆单位、静态优化或区域几何前，读 [ADR-0013](docs/adr/0013-scene-markers-as-zone-geometry-source.md)；运行期只读几何表在 `common/cfg/scene_geometry.lua`、`common/cfg/scene_water_geometry.lua`，改完跑 `lua tools/export_scene_geometry.lua --check`，静态化与锚点基线由 `tests/native/guards/scene_static_baseline_test.lua` 锁定。
- **界面设计**：设计、实现或评审客户端 EUI 界面前，读 `DESIGN.md`（本仓增补）与 `.dsh/skills/eggy-se-ui-dev/SKILL.md`（通用 EUI 与默认金蓝规范，运行时规范见其 `references/game/`）。
- **美术资产**：美术创作工作流（Blender 无头链路、Meshy、动画碰撞探针、美术资产概要）已从主线移除，完整保留在 git tag `art-workflow-archive-v1`（`git show art-workflow-archive-v1:docs/agents/art-pipeline.md`）；现存资产盘点见 `docs/art-model-inventory.md`，尺寸口径见 `docs/adr/0004-fish-asset-scale.md`。
- **验收与条款**：判断某项做完没有、新增待办或收口工单前，先读 `docs/acceptance/README.md`（条款入口）；两列格式、等级后缀与新增条款的受控入口见 `docs/acceptance/TEMPLATE.md`，已关闭旧单的未完成项去向见 `docs/acceptance/legacy-ledger.md`。
- **Issue**：读写前看 `docs/agents/issue-tracker.md`；打 triage 标签前看 `docs/agents/triage-labels.md`。单据在 GitHub `qinyuanj/se-fish`，用 `gh` 操作。

## 修改边界

- **服务端宿主**：宿主服务放在 `server/` 对应职责模块，标记 `SpokeHost = true` 并由 `server/main.lua` 显式注入 `ServerRuntime`；运行时统一管理启动、玩家加入/离场、帧更新与清理，不恢复 `MgrMap`。
- **界面**：视图放在 `client/views/`，由 `RootView` 的 Spoke 视图树统一建点和清理，经 `ClientStore` 读取状态；不恢复 `MgrGameUI` 或旧 `ScreenHandlers` 双轨入口。
- **共享配置**：数值配置集中在 `common/game_cfg.lua`；技能配置在 `GameCfg.Ability`。
- **生成内容**：`data/` 只读，修改须回编辑器重新导出，经 VS Code Eggitor 插件落到宿主目录（插件在本仓仅此用途，不做插件开发），再用 `lua tools/cli.lua sync` 回灌；`unit_scripts/` 由引擎生成，不在本仓库管理。

<!-- [teamai:culture:start] -->
<!-- DO NOT EDIT: This section is auto-managed by teamai -->

## Team Culture (teamai)

## Team: netease

# 团队协作约定

适用于所有任务。

1. **思考与回复使用中文。**
2. **产出物用中文。** 仓库文档、代码注释、commit 信息、PR 描述和写给 agent 的文件使用中文；代码标识符与文件名使用英文。
3. **专有名词与代码原样保留。** 工具名、skill 名、命令、路径和代码片段不翻译。Matt skills 保持上游英文原文。
4. **用户明确要求其他语言时以用户为准。** 引用英文原文时保留原文，并附中文说明。

<!-- [teamai:culture:end] -->

<!-- [teamai:recall-rules:start] -->
<!-- DO NOT EDIT: This section is auto-managed by teamai -->

## Team Knowledge Recall (teamai)

**Before** starting a task that involves code changes, debugging,
or design decisions, you **SHOULD** search the team knowledge base
(learnings, docs, skills, rules and the codebase wiki) by running:

```bash
teamai recall "<3-6 high-signal keywords from the task>"
```

unless one of these skip conditions applies:

1. **User already provided context** — the user referenced specific files,
   gave a solution, or said "the answer is in this directory/file".
2. **Local files have the answer** — the task info is directly available
   from the current workspace (e.g. fixing an obvious bug in the current file).
3. **Trivial/local change** — small modifications to known files (typo fix,
   parameter tweak, formatting) that need no additional knowledge.
4. **Task domain is outside team knowledge coverage** — the task is
   unrelated to this team's systems/workflows. `teamai recall --check "<keywords>"`
   answers `RELEVANT` or `NOT_RELEVANT` without reading anything.

Matching is lexical: give each domain term in every language the team
writes in, and keep names, identifiers, error codes and paths as they are.
Read the files recall returns for their full content. If its output contains
`Nothing was searched:`, show that line to the user instead of concluding the
team has no knowledge on the topic.

<!-- [teamai:recall-rules:end] -->
