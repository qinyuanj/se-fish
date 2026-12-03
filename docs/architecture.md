# 架构分层与依赖门禁

本图采用八层单向架构（七层正式业务架构 + L0 Studio 运行时测试层），保留 `client/`、`server/`、`common/` 三个运行端目录。运行端不是高低层，层归属落实到真实模块或命名空间；不新增 `Domain`、`Engine`、`Adapters` 根包。

## 层级

下表由外到内排列（对应 `tools/arch_policy.lua` 中由内而外的 `rank 7 -> rank 0`）。依赖只能指向同层或更内层，允许跨层向下调用。

| 层 | 真实命名空间 | 职责 |
|---|---|---|
| L0 Studio 运行时测试层 | `client.test`、`common.test`、`server.test` | 物理同树、门禁隔离的 SE Studio 运行时测试框架（仅 `INTEGRATION` 与 `E2E`，单向依赖正式层；[ADR-0047](adr/0047-adopt-studio-runtime-test-framework.md)） |
| L1 组合根与运行时编排 | `client.main`、`server.main`、`server.server_runtime`、`server.runtime` | 唯一组合根与服务端运行时编排器：启动、宿主适配器与玩法树装配、离场三步协议、引擎事件翻译与依赖注入 |
| L2 Spoke 树与视图层 | `server.gameplay`（含 `server.gameplay.player_inventory_actions` 等）；`client.views` | 服务端 Spoke 世界/玩家/活鱼树与相位状态机；客户端 Spoke 视图树与输入、交互流程 |
| L3 响应式状态与物种行为 | `client.store`；`server.fish_behaviors` | 客户端只读响应式状态仓库；按 `Combat` 键注册的全部物种战斗行为，经战斗原语回调上层 |
| L4 宿主适配层（Host Adapters & Leaf Sinks） | `server.host`（含 `server.host.remote_send`、`server.host.world_query`、`server.host.zone_scanner`、`server.host.body_read` 等）、`server.ability_behaviors`、`server.ability_api`、`server.fish_ability`、`server.data.records_adapter`；`client.ui`、`client.game_ui`、`client.host_adapter`、`client.weapon_aim`；`common.engine_read_core`、`common.engine_read`、`common.re_util`、`common.host_signal`、`common.store_handle` | 独立宿主适配器与官方包叶子投影层（存档、平台、玩家数据、能力/属性/效果/手持鱼竿叶子、AI/载体/信号路由/交互点、客户端出站协议与 EUI 原语、引擎/协议适配） |
| L5 纯领域规则与状态模型 | `server.data.*`（`player_data`、`player_data_growth`、`player_data_inventory`、`player_data_migration`；注 `records_adapter` 在 L4）、`server.swing_registry`；`client.press_gesture`、`client.main_hud_layout`；`common.spoke_clock`、`common.game_cfg`、`common.damage_notice`、`common.gar_bite_notice`、`common.protocol`、`AttrModel`、`FishCatch`、`Vitals` 等纯规则模块 | 零引擎 I/O 的纯领域规则、存档数据模型、一次性挥砍登记、主界面布局/手势计算、消费方确定性时钟、配置解析、通知协议与共享玩法计算 |
| L6 配置内容 | `common.cfg` | 鱼、物品、商店、抽奖、盲盒与占位资产数据 |
| L7 包 | `client.packages`、`server.packages`、`common.packages` | 整包交付的库：**官方包**与**自研包**。包内模块纳入架构图与质量度量，门禁仍要求可分类（[ADR-0043](adr/0043-packages-inside-business-scope.md)） |

完整模块名单只有一份：`tools/arch_policy.lua` 的 `M.policy.levels`。已有命名空间的后代继承归属；独立根模块逐个登记，未分类模块会使门禁失败。

## 关键边界

- 三端 `packages` 同属 L7，包内模块直接建类并进入质量度量，业务与包之间的 `require` 显示为真实依赖边。门禁继续扫描包源码并保留原有规则：包不得依赖包外业务，包与包外业务共同形成的循环依赖同样被拒绝（[ADR-0043](adr/0043-packages-inside-business-scope.md)）。
- `client` 与 `server` 互不加载，`common` 不依赖任一端专属模块。
- `common.host_signal`、`common.store_handle`、`server.data.records_adapter` 均含引擎/宿主 I/O，不是纯规则模块；它们统一归属 L4 宿主适配层，与零引擎 I/O 的 L5 纯规则层物理隔离。
- `common.game_cfg` 含配置解析与玩法计算，归 L5；纯配置内容归 L6 的 `common.cfg`。
- `server.ability_api`、`server.ability_behaviors`、`server.fish_ability` 与 `server.host` 同属 L4 宿主适配层。行为需要的宿主能力经 `AbilityAPI.behavior_services` 注入（由 `ServerRuntime` 经 `FishAbility` 装配），行为不得反向加载上层 Spoke 树或组合根。
- `server.fish_behaviors`（L3）注册表在加载时拒绝已配置未注册、配置未知和重复的 `Combat` 键；`FishTree` 与 `CombatPhase`（L2 `server.gameplay`）只保留生命周期、状态优先级、战斗原语、协议和资源清理。对 `GameCfg.FishCombat` 注册行为（含电鳗在内的十个键），宿主不持有物种键字面量或物种招式本体。物种模块不得静态依赖 `server.gameplay` 或 `server.server_runtime`。
- `server.swing_registry`（L5）独立持有带 TTL、一次性消费的挥砍登记，`server.gameplay.player_weapon`（L2）与 `melee_hit`（L4）共同依赖它。时钟异常时拒绝登记与消费；失效读取、施法失败及玩家退出时清除登记，施法失败回复失败。
- 官方包调用边界：遵循「L2 状态与规则（`server.gameplay`）→ L4 无状态投影（`server.host` 等宿主适配器）→ L7 官方 `api.lua`」单向链路；禁止业务代码 `require` 官方包非 `api` 的内部实现模块。
- 武器与生物持续效果由 L2 `server/gameplay/player_effects.lua`（`PlayerEffects`）与 `server/gameplay/entity_effects.lua`（`EntityEffects`）统一持有状态、叠层、计时与 DoT 主权，经 L4 无状态叶子 `server/host/modifier_leaf.lua`（`ModifierLeaf`）单向投影到 L7 `server.packages.modifier_system.api`（默认 `duration = 0`、`removeMode = 0`，暂停/恢复走 `Pause`/`Resume`），近战行为与枪击不经过 `FishAbility` 转发。
- 三端脚本目录与文件名不得与 SE 内置服务名同名（`World`、`MapData`、`Game`、`Camps`、`*Service` 一类）：编辑器按服务名索引脚本树，同名目录在同步时被整棵跳过并报 warn「不会生效」（2026-11-24 实测 `server/World/`）。原避让目录 `server/world_host` 已按真实职责拆解正名为 `server/gameplay`（L2 领域 Spoke 树与相位）、`server/host`（L4 宿主适配器与叶子投影）与 `server/server_runtime.lua`（L1 运行时编排器）（[ADR-0033](adr/0033-script-names-must-not-shadow-se-services.md)）；新增顶层目录或脚本文件前仍须按保留名核对。
- Spoke 原生架构边界（[ADR-0032](adr/0032-spoke-native-lifecycle-architecture.md)）：`common.spoke_clock` 归 L5、`client.store` 归 L3、`server.gameplay` 与 `client.views` 归 L2、`server.server_runtime` 与 `server.runtime` 归 L1；`server.gameplay`、`server.server_runtime` 与 `server.runtime` 严禁直接 `require` `server.ability_api` / `server.ability_behaviors`（经 `FishAbility` 单向装配）。`OwnedUnits`、`MgrMap`、旧客户端双轨 UI 已在 #316 删除，由命名、入口与无句柄 `:Connect(` 守卫阻止恢复。
- L0 Studio 运行时测试层隔离（[ADR-0047](adr/0047-adopt-studio-runtime-test-framework.md)）：`client.test`、`common.test`、`server.test` 位于最外层（`rank 7`），允许单向依赖同端或 `common` 正式层；`tools/arch_policy.lua` 的 `no_studio_test_imports` 规则严禁任何正式业务模块（`client.*`、`common.*`、`server.*` 除各自 `*.test` 外）与 `tools.*` 反向 `require` 测试层。测试层同样遵守跨运行端禁令（`common_independent`、`client_not_server`、`server_not_client`）。

## 可执行门禁

`tests/native/guards/arch_policy_test.lua`（guards 车道）随 fast 与 full 车道运行，检查：

1. 未分类模块；
2. 向内层到外层、包到业务、跨运行端的依赖；
3. 模块循环依赖，以及模块无环但命名空间投影成环的情况；
4. 注释或字符串中的伪 `require` 和 `server/_trigger` 的误纳入；
5. `policy.edn` 的 `:levels` 与 `M.policy.levels` 不一致，或三端包不再最底。

官方包内部的既有循环依赖按包前缀豁免，因为包以官方整包升级为准。任何包含包外业务模块的循环都不豁免。门禁只分析静态 `require`；入口注入、`_G` 与 RemoteEvent 协作不伪装成静态依赖，仍由对应行为测试和入口接线测试约束。

`tests/native/guards/fish_behavior_registry_guard_test.lua` 在去除注释后扫描 `fish_tree.lua` 与 `fish_phases/`，拒绝十个 `FishCombat` 键的字符串字面量；同时验证十键（含 `gar` 与 `eel`）均显式注册，以及缺失、未知和重复注册立即失败。

定向检查与完整收尾：

```sh
lua tools/cli.lua test guards -- tests/native/guards/arch_policy_test.lua
lua tools/cli.lua test full
```

修改分层声明后，用下列命令取得应写入 `policy.edn` 的唯一投影；同步测试会阻止两处漂移。删除模块时一并删掉它的声明，否则残留检查失败：

```sh
lua -e 'local a = require("tools.arch_policy"); io.write(a.levels_edn(a.policy)); os.exit(0)'
```

写回 `policy.edn` 后，如需要可视化投影，再用 dsh-uml-viewer 插件工具 `uml_ir` 重新生成 `docs/uml/se-fish.edn`（该文件仅为视图投影，不作为权威真源）。

决策理由见 [ADR-0012](adr/0012-six-layer-architecture.md)，包职责见 [官方包接入参考](packages-reference.md)。
