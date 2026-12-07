# 架构分层与依赖门禁

本图采用七秩单向架构（六层正式业务架构 + L0 Studio 运行时测试层），保留 `client/`、`server/`、`common/` 三个运行端目录。运行端不是高低层，层归属落实到真实模块或命名空间；不新增 `Domain`、`Engine`、`Adapters` 根包。

## 层级

下表由外到内排列（对应 `tools/arch_policy.lua` 中由内而外的 `rank 6 -> rank 0`）。依赖只能指向同层或更内层，允许跨层向下调用。

| 层 | 真实命名空间 | 职责 |
|---|---|---|
| L0 Studio 运行时测试层 | `client.test`、`common.test`、`server.test` | 物理同树、门禁隔离的 SE Studio 运行时测试框架（仅 `INTEGRATION` 与 `E2E`，单向依赖正式层；[ADR-0047](adr/0047-adopt-studio-runtime-test-framework.md)） |
| L1 组合根与运行时编排 | `client.main`、`server.main`、`server.runtime`（含 `server.runtime.server_runtime`） | 唯一组合根与服务端运行时编排器：启动、宿主适配器与玩法树装配、离场三步协议、引擎事件翻译与依赖注入 |
| L2 状态 / 视图 / 玩法层 | `client.store`、`client.views`、`server.gameplay`（按 `fish/`、`shared/`、`player/` 三子树隔离） | 客户端只读响应式状态仓库与 Spoke 视图树（同秩隔离、经 `client.main` 注入）；服务端 Spoke 活鱼树/行为/相位（`fish/`）、世界与跨实体共享（`shared/`）及玩家树（`player/`） |
| L3 宿主适配与 UI 底座 | `server.host`（含 `host_signal`、`store_handle`、`records_adapter`、`ability_api`、`ability_adapter`、`fish_ability`、`ability_behaviors`、`anchor_scheduler`、`body_projection`、`held_item_projection`、`modifier_projection`、`remote_send`、`world_query`、`zone_scanner`、`body_read` 等）、`client.host`（`game_ui`、`host_adapter`、`weapon_aim`）、`client.ui`、`common.host`（`engine_read_core`、`engine_read`、`re_util`） | 独立宿主适配器、UI 原语与官方包单向投影层（存档、平台、玩家数据、能力驱动适配、体型/效果/手持物品投影、AI/载体/信号路由/交互点、客户端出站协议与 EUI 原语、引擎/协议适配） |
| L4 纯领域规则与状态模型 | `client.rules`（`main_hud_layout`、`press_gesture`）、`common.rules`（`spoke_clock`、`game_cfg`、`damage_notice`、`gar_bite_notice`、`protocol`、`attr_model`、`fish_catch`、`vitals` 等 31 模块）、`server.rules`（`player_data*` 4 模块、`swing_registry`） | 零引擎 I/O 的纯领域规则、存档数据模型、一次性挥砍登记、主界面布局/手势计算、消费方确定性时钟、配置解析、通知协议与共享玩法计算 |
| L5 配置内容 | `common.cfg` | 鱼、物品、商店、抽奖、盲盒与占位资产数据 |
| L6 包 | `client.packages`、`server.packages`、`common.packages` | 整包交付的库：**官方包**与**自研包**。包内模块纳入架构图与质量度量，门禁仍要求可分类（[ADR-0043](adr/0043-packages-inside-business-scope.md)） |

完整模块名单只有一份：`tools/arch_policy.lua` 的 `M.policy.levels`（18 个命名空间前缀 + 2 个根入口模块 `client.main`、`server.main`）。已有命名空间的后代继承归属；未分类模块会使门禁失败。

## 关键边界

- 三端 `packages` 同属 L6，包内模块直接建类并进入质量度量，业务与包之间的 `require` 显示为真实依赖边。门禁继续扫描包源码并保留原有规则：包不得依赖包外业务，包与包外业务共同形成的循环依赖同样被拒绝（[ADR-0043](adr/0043-packages-inside-business-scope.md)）。
- `client` 与 `server` 互不加载，`common` 不依赖任一端专属模块。
- 单端专属的引擎/宿主适配统一归属各端 L3（`server.host`、`client.host`、`client.ui`），双端公共引擎读取与 RE 定位归 `common.host`（`engine_read_core`、`engine_read`、`re_util`），与零引擎 I/O 的 L4 纯规则层（`client.rules`、`common.rules`、`server.rules`）物理隔离；原单端伪共享的 `host_signal` 与 `store_handle` 已归入 `server.host`。
- `common.rules.game_cfg` 含配置解析与玩法计算，归 L4；纯配置内容归 L5 的 `common.cfg`。
- `server.host.ability_api`、`server.host.ability_behaviors`、`server.host.fish_ability` 同属 L3 宿主适配层。行为需要的宿主能力经 `AbilityAPI.behavior_services` 注入（由 `ServerRuntime` 经 `FishAbility` 装配），行为不得反向加载上层 Spoke 树或组合根。
- `server.gameplay`（L2）与 `client.store` / `client.views`（L2）按三子树、16 条静态 `forbidden` 规则及通用门面私有边界守卫（`facade_private_boundary`）严格隔离：
  - `server.gameplay.fish`（门面 `fish.lua` + 私有 `fish/lifecycle`、`fish/phases/*`、`fish/behaviors/*`）：`behaviors/registry` 在加载时拒绝已配置未注册、配置未知和重复的 `Combat` 键；`Fish` 与 `CombatPhase` 不持有物种键字面量，`behaviors` 不得反向依赖其他 `gameplay` 模块（`fish_behaviors_no_other_gameplay`）。
  - `server.gameplay.shared/`（`shared_world`、`entity_effects`、`ferry_route*`、`ground_loot*`、`life_facade`、`pk_damage_filter`、`squad`、`world_records`）与 `fish` 互不直接依赖（`gameplay_fish_no_shared`、`gameplay_shared_no_fish`），跨实体协作经 `life_facade` 注入或由 `server.runtime` 编排。
  - `server.gameplay.player`（门面 `player.lua` + 私有 `player/{assembly,persistence,projection}`、`fishing_phase*`、`life`、`inventory`、`weapon`、`special_item`、`gm` 及各功能模块 `shop`/`lottery`/`blindbox`/`effects` 等）允许单向依赖 `shared/`，而 `fish` 与 `shared/` 均严禁反向依赖 `player`（`gameplay_subtrees_no_reverse_dep`）。
  - `client.store` 与 `client.views` 同属 Rank 4 且互不直接依赖（`store_no_views`、`views_no_direct_store`），统一由 `client.main` 组合根装配与注入。
  - 同级 `foo.lua` + `foo/*.lua`（排除 `*/packages/`）自动构成 Skynet 门面簇（当前全仓共 15 对，含 `server.gameplay.fish` 与 `server.gameplay.player`）：`facade_private_boundary` 禁止包外生产代码直连 `foo/*.lua` 私有实现（`tests/` 允许白盒访问）。
- `server.rules.swing_registry`（L4）独立持有带 TTL、一次性消费的挥砍登记，`server.gameplay.player.weapon`（L2）与 `server.host.ability_behaviors.melee_hit`（L3）共同依赖它。时钟异常时拒绝登记与消费；失效读取、施法失败及玩家退出时清除登记，施法失败回复失败。
- 官方包调用边界：遵循「L2 状态与规则（`server.gameplay`）→ L3 无状态投影/驱动适配器（`server.host`）→ L6 官方 `api.lua`」单向链路；禁止业务代码 `require` 官方包非 `api` 的内部实现模块（`no_official_package_internals` 零豁免）。
- 武器与生物持续效果由 L2 `server/gameplay/player/effects.lua`（`PlayerEffects`）与 `server/gameplay/shared/entity_effects.lua`（`EntityEffects`）统一持有状态、叠层、计时与 DoT 主权，经 L3 无状态投影 `server/host/modifier_projection.lua`（`ModifierProjection`）单向投影到 L6 `server.packages.modifier_system.api`（默认 `duration = 0`、`removeMode = 0`，暂停/恢复走 `Pause`/`Resume`），近战行为与枪击不经过 `FishAbility` 转发。
- 三端脚本目录与文件名不得与 SE 内置服务名同名（`World`、`MapData`、`Game`、`Camps`、`*Service` 一类）：编辑器按服务名索引脚本树，同名目录在同步时被整棵跳过并报 warn「不会生效」（2026-11-24 实测 `server/World/`）。原避让目录 `server/world_host` 已按真实职责拆解正名为 `server/gameplay/`（L2 领域 Spoke 树与相位）、`server/host/`（L3 宿主适配器与单向投影）与 `server/runtime/`（L1 运行时编排器）（[ADR-0033](adr/0033-script-names-must-not-shadow-se-services.md)）；新增顶层目录或脚本文件前仍须按保留名核对。
- Spoke 原生架构边界（[ADR-0032](adr/0032-spoke-native-lifecycle-architecture.md)）：`common.rules.spoke_clock` 归 L4、`client.store` / `client.views` / `server.gameplay` 归 L2、`server.runtime` 归 L1；`server.gameplay` 与 `server.runtime` 严禁直接 `require` `server.host.ability_api` / `server.host.ability_behaviors`（经 `FishAbility` 单向装配）。`OwnedUnits`、`MgrMap`、旧客户端双轨 UI 已在 #316 删除，由命名、入口与无句柄 `:Connect(` 守卫阻止恢复。
- L0 Studio 运行时测试层隔离（[ADR-0047](adr/0047-adopt-studio-runtime-test-framework.md)）：`client.test`、`common.test`、`server.test` 位于最外层（`rank 6`），允许单向依赖同端或 `common` 正式层；`tools/arch_policy.lua` 的 `no_studio_test_imports` 规则严禁任何正式业务模块（`client.*`、`common.*`、`server.*` 除各自 `*.test` 外）与 `tools.*` 反向 `require` 测试层。测试层同样遵守跨运行端禁令（`common_independent`、`client_not_server`、`server_not_client`）。

## 可执行门禁

`tests/native/guards/arch_policy_test.lua`（guards 车道）随 fast 与 full 车道运行，检查：

1. 未分类模块；
2. 向内层到外层、包到业务、跨运行端、16 条静态 `forbidden` 禁向依赖以及 `facade_private_boundary` 动态门面私有边界；
3. 模块循环依赖，以及模块无环但命名空间投影成环的情况；
4. 注释或字符串中的伪 `require` 和 `server/_trigger` 的误纳入；
5. `policy.edn` 的 `:levels` 与 `M.policy.levels` 不一致，或三端包不再最底。

官方包内部的既有循环依赖按包前缀豁免，因为包以官方整包升级为准。任何包含包外业务模块的循环都不豁免。门禁只分析静态 `require`；入口注入、`_G` 与 RemoteEvent 协作不伪装成静态依赖，仍由对应行为测试和入口接线测试约束。

`tests/native/guards/fish_behavior_registry_guard_test.lua` 在去除注释后扫描 `server/gameplay/fish.lua` 与 `server/gameplay/fish/phases/`，拒绝十个 `FishCombat` 键的字符串字面量；同时验证十键（含 `gar` 与 `eel`）均显式注册，以及缺失、未知和重复注册立即失败。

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
