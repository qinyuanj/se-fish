# 0012 以真实模块职责建立六层架构与依赖门禁

**Status**: accepted

`se-fish` 的三个运行端目录由宿主工作区约束，不能把 `client`、`server`、`common` 直接当成高低层。此前只把三端 `packages` 标为最底层，未分类、反向依赖和循环依赖没有可执行约束。`fs-monopoly` 已证明分层声明、架构图和门禁可以共用一份真源，但其七层职责不适用于本图。

决定：

- 采用 [架构分层与依赖门禁](../architecture.md) 的六层：入口、应用流程、展示与运行端支撑、共享规则与业务状态、配置内容、官方包。
- 层归属只引用真实模块和现有命名空间。`tools/arch_policy.lua` 是唯一声明，投影到 `policy.edn` 的 `:levels`，测试阻止漂移。
- 门禁进入现有 Busted fast/full 车道，拒绝未分类、反向依赖、跨端加载、模块环和命名空间投影环。`server/_trigger` 仍排除。
- 官方包内部环豁免，包含包外业务的环不豁免。
- 技能行为所需的宿主能力经 `AbilityAPI.behavior_services` 注入（由 `ServerRuntime` 经 `FishAbility` 装配），行为不反向加载组合根；挥砍登记拆到 `server/swing_registry.lua`（`SwingRegistry`），武器持续效果经 `server/host/modifier_leaf.lua`（`ModifierLeaf`）单向投影，不为旧技能环设置白名单。

### 演进：七层单向架构与独立宿主适配层（L4）

随着 Spoke 原生重构完成，原 L2 混杂了领域 Spoke 树（`server/world_host/`）、顶层宿主服务（`save_host` / `platform_host` / `player_data_host`）与运行时编排器（`server_runtime`），原 L4 也混入了含引擎/存储 I/O 的适配模块（`store_handle`、`host_signal`、`records_adapter`）。现演进为七层单向架构（由外到内 L1 → L7，见 [架构分层与依赖门禁](../architecture.md)）：

- **L1 组合根与运行时编排**：`client.main`、`server.main`、`server.server_runtime`（从 `world_host` 上提）；
- **L2 Spoke 树与视图层**：`client.views`、`server.gameplay`（承载原 `world_host` 中的领域树与相位模块）；
- **L3 响应式状态与物种行为**：`client.store`、`server.fish_behaviors`；
- **L4 宿主适配层（独立 Host Adapters & Leaf Sinks）**：`server.host`（收拢持久化/平台/叶子投影/载体/AI/信号路由/交互点 12 个宿主适配模块）、`server.ability_behaviors`、`server.ability_api`、`server.fish_ability`、`server.data.records_adapter`、`client.ui`、`client.game_ui` 等展示适配与 `common.engine_read*` / `common.re_util` / `common.util` / `common.host_signal` / `common.store_handle`；
- **L5 纯领域规则与状态模型（零引擎 I/O）**：`server.data.player_data`、`server.swing_registry`、`client.press_gesture`、`client.main_hud_layout` 与 `common` 纯规则模块；
- **L6 配置内容**：`common.cfg`；
- **L7 包**：三端 `packages`。

备选方案（拒绝）：

1. **照搬 `fs-monopoly` 七层**：本图已有三端运行约束与大量 SE 管理器，层名和目录不能一一对应，搬文件只会制造假边界。
2. **保留三端并列加 packages 两层**：无法区分共享规则、引擎适配和入口组装，也不能防止业务反向依赖。
3. **给技能投影环和上行边登记豁免**：通过 `AbilityAPI.behavior_services` 与 `SwingRegistry` 可以局部破环，无需保留例外。
4. **把 `common.util` 声明为纯工具底层**：它实际依赖 `common.re_util`（`REUtil`）并使用引擎服务，声明会与职责不符。

后果：

- 新独立根模块必须显式归类；已有命名空间的后代继承归属。
- 静态依赖方向与架构图可自动复核，入口注入和 RemoteEvent 仍需行为测试约束。
- 官方包位于最底层，包内部环豁免；质量工具与架构图的范围口径见 [ADR-0043](0043-packages-inside-business-scope.md)。
