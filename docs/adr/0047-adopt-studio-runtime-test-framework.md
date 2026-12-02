# 0047 以「物理同树、门禁隔离、双轨互补」接入官方 Studio 运行时测试框架

**Status**: accepted（2026-12-02），取代 [ADR-0046](0046-keep-busted-do-not-adopt-studio-test-framework.md)

本仓在保留 `busted` 离线测试体系承担全部 `UNIT`、纯逻辑、仓库守卫与离线多连接仿真的基础上，以「**物理同树、门禁隔离、双轨互补**」策略接入官方 SE Studio 运行时测试框架（源自 `.agents/skills/eggy-se-lua-test-automation`），仅在编辑器试玩 VM 内承载 `INTEGRATION` 与 `E2E` 运行时测试，不建立 Studio `UNIT` 业务入口。

## 背景与演进原因

- `busted` 离线测试车道（`tests/native/`、`tests/native/guards/`、`tests/native/spec/`、`tests/native/slow/`）运行在无编辑器的 Lua 5.4 环境，持续承担纯规则 `UNIT`、静态门禁、条款黑盒断言、CI `full`、变异测试与覆盖率职责，不可替代。
- 然而离线测试对真实 SE 引擎运行时、真实 `RemoteEvent` 双端网络闭环，以及 `ClientStore` / `PlayerShop` / `SaveHost` / 角色位姿在试玩 VM 内的真实联动存在自动化验证空白。此前依赖 `tests/probes/` 单次脚本注入难以沉淀为可复用的跨端回归套件，也缺少统一的结构化日志协议、父子 run 因果核验与自动逆序基线还原。
- SE 编辑器仅将三端（`client/`、`common/`、`server/`）脚本树同步进试玩 VM，试玩沙箱无法 `require` 仓库 `tests/` 目录。因此运行时测试底座必须物理落位于三端目录，但通过五项仓库门禁与正式业务代码彻底隔离，消除 [ADR-0046](0046-keep-busted-do-not-adopt-studio-test-framework.md) 当时指出的四项冲突，且无需破坏 `busted` 离线车道与 CI `full`。

## 决定

1. **双轨互补分工（不替代 `busted`，不建 Studio `UNIT`）**
   - `busted` 继续作为离线 `UNIT`、静态门禁、离线多连接仿真（`local_link`）、条款黑盒断言、CI `full`、变异测试（`uml_mutate`）与覆盖率（`uml_crap`）的唯一测试框架。
   - 官方 Studio 运行时测试框架仅承接真实试玩 VM 内的 `INTEGRATION`（`server/test/integration_test.lua`、`client/test/integration_test.lua`）与跨端 `E2E`（`server/test/e2e_test.lua`、`client/test/e2e_client.lua`），不建立 Studio `UNIT` 业务入口（`common/test/framework_test.lua` 仅用于验证测试底座本身）。

2. **官方共享测试底座原样零改动拷贝**
   - `common/test/framework.lua`、`common/test/fixtures.lua`、`common/test/runner.lua`、`common/test/framework_test.lua` 四个文件从官方技能参考目录原样零改动拷贝，不就地修改，后续随上游整包升级。

3. **五项仓库门禁联动（物理同树、门禁隔离）**
   - **显式出货清单**（[tools/deploy_plan.lua](../../tools/deploy_plan.lua)）：`M.MANIFEST` 显式登记 `client/test`、`common/test`、`server/test`（三端一级条目共 64 项：`client` 11、`common` 38、`server` 15），由 [ship_manifest_guard_test.lua](../../tests/native/guards/ship_manifest_guard_test.lua) 锁定，三端仍仅允许 `.lua` 文件。
   - **架构分层与反向依赖禁令**（[tools/arch_policy.lua](../../tools/arch_policy.lua)）：新增 Rank 7（L0 Studio 运行时测试层：`client.test` / `common.test` / `server.test`），允许测试层单向依赖正式层；同时新增 `no_studio_test_imports` 禁止规则，严禁任何正式业务代码或 `tools/` 反向 `require` 三端测试层；测试层仍受跨运行端隔离规则约束（`common.test` 不依赖 `client`/`server`，`client.test` 与 `server.test` 互不加载）。
   - **质量工具范围排除**（[uml-quality.json](../../uml-quality.json)）：`standardTools.exclude` 排除 `client/test`、`common/test`、`server/test`，避免测试代码污染 `uml_crap`、`uml_dry`、`uml_mutate` 的业务范围度量。
   - **三级体积预算独立 dev 桶**（[tools/repo_budget.lua](../../tools/repo_budget.lua) 与 [tools/repo_budget_baseline.txt](../../tools/repo_budget_baseline.txt)）：在 `product` 桶之前前置拦截 `dev-studio-tests`（`dev` 分级，上限 `262144` B = 256 KiB，文件数 `*`），使 `product` 桶仍只计量正式业务与包代码，不因引入运行时测试而挤压产品预算。
   - **命名、源码与类型门禁精准豁免**：
     - 命名 L3（[naming_guard_test.lua](../../tests/native/guards/naming_guard_test.lua)）：整体豁免原样拷贝的 `common/test/`；本仓自写的 `server/test/` 与 `client/test/` 仅放行官方入口契约 `*ForTest` 后缀（如 `RunForTest`、`ListSuitesForTest`、`StartForTest`、`StopForTest`、`GetDiagnosticsForTest`），其余非契约 `PascalCase` 方法仍严格拦截。
     - 源码守卫（[source_guard_test.lua](../../tests/native/guards/source_guard_test.lua)）：仅豁免 `common/test/framework.lua` 直接调用 `RemoteEvent.New`（用于创建 `QATestCommand` / `QATestReport`），业务源码依旧强制经由 `common.re_util` 创建。
     - EmmyLua（[.emmyrc.json](../../.emmyrc.json) 与 `types/studio_test/`）：在 `workspace.ignoreDir` 与 `workspace.ignoreGlobs` 中排除 `common/test` 与 `common/test/**`，并通过 `types/studio_test/{framework,fixtures,runner}.lua` 为 `server/test/` 与 `client/test/` 提供静态类型契约。

4. **宿主最小上下文**
   - **服务端零侵入**：`server/test/` 直接复用既有 `ServerRuntime.current()`、`PlayerDataHost`、`SaveHost` 等服务端公开入口，不改动 `server/main.lua` 或业务宿主代码。
   - **客户端受控只读暴露**：仅在 [client/main.lua](../../client/main.lua) 中通过 `RunService:IsStudio() == true` 校验后，向 `_G.ClientSpoke` 额外暴露只读 `services`（`ClientHostAdapter` 实例）；非 Studio 运行时绝不暴露该字段。

5. **运行期安全守卫、存档前提、跨端协议与宿主机采集**
   - **双层 `RunService:IsStudio()` 守卫**：`server/test/` 与 `client/test/` 所有模块在文件顶层校验 `RunService:IsStudio()`（非 Studio 直接返回空表、不加载后续依赖），并在每个对外入口函数内层再次校验（非 Studio 立即 `error("NOT_STUDIO")`），保证正式线上环境零副作用。
   - **QA 存档槽硬前提与逆序基线还原**：`server/test/utility/runtime_adapter.lua` 强校验当前处于隔离 QA 存档槽（禁止在正式存档上运行），执行前捕获玩家状态基线，结束或异常时通过预登记清理逆序还原并核验还原结果。
   - **跨端 `QATestCommand` / `QATestReport` 协议约束**：由 `server/test/e2e_test.lua` 与 `client/test/e2e_client.lua` 实现。服务端通过 `QATestCommand` 定向 `FireClient(player, payload)`，通过 `QATestReport.OnServerEvent` 接收上报并强校验 `sender == player`；协议状态机严格遵循 `PROBE -> READY/BUSY -> BEGIN_RUN -> STARTED -> EXECUTE -> STEP_DONE -> FINISH/CANCEL -> FINISHED`；预登记逆序收尾保证服务端根 `RESULT` 晚于客户端子 `RESULT`，若客户端清理或还原失败则调用 `Runner.BlockForTest("CHILD_EVIDENCE_LEFTOVER")` 阻断后续 run。
   - **宿主机统一调度与结构化日志采集**：由 [.agents/skills/verify-se-fish/scripts/playtest_ctl.lua](../../.agents/skills/verify-se-fish/scripts/playtest_ctl.lua) 的 `studio-test` 子命令（`framework` / `framework-server` / `framework-client` / `server-int` / `client-int` / `e2e` / `e2e-start` / `e2e-stop` / `e2e-diag`）触发，配合 `.agents/skills/verify-se-fish/scripts/studio_test_log.lua` 按 `play_session` 有界轮询并解析单行结构化日志 `[TEST][UNIT|INTEGRATION|E2E] <EVENT> key=value ...`，自动校验 `run`/`parent`/`realm` 父子关系、`cleanup`/`restore` 状态与缺 `RESULT` 未完成态。

6. **证据边界**
   - Studio 运行时测试**不替代** `busted` 离线单测、静态守卫与 CI 门禁。
   - 自动化协议断言**不替代**真实触控点击、视觉构图、贴地/遮挡检查与 `lua tools/cli.lua screenshot` 截图取证（见 [证据分级](../acceptance/evidence-levels.md)）。
   - 本决策**不改变** [ADR-0044](0044-editor-local-multiplayer-and-ai-playtest.md) 定义的本地多人四层边界（L1～L4），亦不改变 [生产开关台账](../acceptance/production-switches.md) 的发布前签署要求。

## 后果

- 仓库形成「离线 `busted`（`UNIT` + 守卫 + `local_link` + 验收黑盒） + 试玩 VM Studio 框架（`INTEGRATION` + 跨端 `E2E`） + `verify-se-fish` 真实输入与截图」三层互补验证体系。
- 三端源码树物理包含 `client/test/`、`common/test/`、`server/test/`，但通过五项门禁隔离（`deploy_plan`、`arch_policy`、`uml-quality.json`、`repo_budget` 与命名/源码/EmmyLua 精准豁免）及双层 `IsStudio()` 守卫确保正式业务代码、质量度量、产品体积预算与线上运行态零污染。
- 后续扩展试玩回归套件时，新集成用例落位 `server/test/integration/` 或 `client/test/integration/`，新跨端 E2E 套件成对落位 `server/test/e2e/` 与 `client/test/e2e/`；严禁在正式业务模块中反向 `require` 测试层，严禁就地修改 `common/test/` 上游底座。
