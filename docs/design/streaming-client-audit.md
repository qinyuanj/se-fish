# 流式加载客户端依赖审计（46 条）

> 静态审计基线行号对应 `main@44864545`（PR1 改动前），本文已同步 PR1 与 PR2 / Spec #486（#487–#493）全部收口状态。完整分层与实验结论见 [streaming-loading.md](streaming-loading.md) 第 5 节与 [streaming-experiments.md](streaming-experiments.md)。

- **审计范围**：`client/` 全目录、`common/` 中被 `client/` 调用的场景/配置模块，以及 `server/` 隐含假设、摆渡（`ferry`）全栈结算链路与 `tools/cli.lua test guards` 注册机制。
- **最新流式上下文（Spec #486 定型）**：全图 7 个钓鱼区（`01 鱼塘` … `07 火山岛`）均为根级 `ModelUnit (Atomic)` 按钓鱼区流式加载，钓鱼区之间仅可通过摆渡（`ferry`）通行；原“常驻低模剪影”方案已废止并彻底删除（#487 / #491），改用 SE 原生 `Fog`（`Lighting/海雾`，海雾群岛风）+ 外扩 6 块大洋海面（`World/区间海面`）；7 个外置常驻安全落点（`落点_01 鱼塘` ~ `落点_07 火山岛`）兜底防坠落；摆渡预加载经 #492 试玩实测采纳**路径 B**（#493，不引入空转 `AddPersistentPlayer` 调用）。
- **Spec #486 客户端收口汇总（均已完成）**：
  - **PR1**：#28/#29/C1（钓鱼佬外观改由 `client/host/scene_presence.lua` 按需查询、废除开局扫描）、#17（摆渡去程 `waiting` 阶段与 `Preloaded` 上报）、新增 `tests/native/guards/streaming_client_guard_test.lua`。
  - **#487**：移除 `ScenePresence.sync_silhouettes`、`HostAdapter` 透传与 `client/main.lua` 每 0.5 秒剪影轮询（测试：`tests/native/guards/streaming_client_guard_test.lua`、`tests/native/client_host_adapter_new_test.lua`、`tests/native/spec/client_spoke_backbone_test.lua`）。
  - **#488（#10 / C2）**：`client/views/lottery/interaction.lua` 抽奖机 3D 气泡改为按 `services.zone_loaded` 与 `bubble_dock` 懒挂载并在钓鱼区流出时销毁清理（测试：`tests/native/lottery_local_test.lua`）。
  - **#489（#30 / #31 / #32）**：`client/views/fish_combat.lua` 移除 `create_world_label` 在 `scene == nil` 时的屏幕底中 2D 错误回退，并按 `zone_snapshot` + `zone_loaded` 裁剪未加载钓鱼区的首领招式预警、弱点边界与睡眠/眩晕提示（测试：`tests/native/spec/issue_489_fish_combat_streaming_test.lua`、`tests/native/gar_bite_warning_test.lua`、`tests/native/spec/client_fish_combat_309_test.lua`）。
  - **#490（#24，联动 #21 / #22）**：武器与投掷物理射线保留既有安全回退不阻塞操作；`client/views/main_hud_item_bar_aim.lua` 新增 `is_landing_indicator_ready` 与 `ThrowLandingIndicatorPhase`，仅当玩家所在钓鱼区与目标落点钓鱼区均在场时挂载 `ThrowLandingIndicator`（测试：`tests/native/spec/client_main_hud_item_bar_test.lua`）。
- **树查询静态扫描现状**（`client/` 与 `common/` 非测试源码，由 `tests/native/guards/streaming_client_guard_test.lua` 持续锁定）：
  - `World:FindFirstChild`：**仅 1 处**，已统一收口至 `client/host/scene_presence.lua`。
  - `FindFromPath` / `WaitForChild` / `WaitForUnit` / `GetChildren` / `GetDescendants` / `wait_for_child`：**0 处命中**。
  - UI 树节点 `FindFirstChild`：**4 处**（查询 EUI 控件树而非 `World` 场景单位，见 1.7 节并已登记台账）。

## 依赖归类统计总览

| 归类 | 数量 | 定义与处置原则 | 细分说明 |
|---|---:|---|---|
| **常驻** | **10** | 必须在开局即存在，不可等待流式到达 | 静态烘焙坐标/边界/水域基准（6）、摆渡码头触发与核心倒计时 HUD（3）、UI 节点创建工厂（1） |
| **判空** | **23** | 取不到时可安全跳过或稍后重试 | 场景交互气泡/表现/投掷预览/远方钓鱼区玩家/首领 3D 标点与裁剪（19）+ EUI 树 `FindFirstChild`（4） |
| **等待加载** | **13** | 必须等目标钓鱼区实景/角色/EUI/碰撞到达后才能继续 | 7 个钓鱼区抽奖机/钓鱼佬模型缓存、枪械与投掷射线碰撞、无保护建点节点、启动等待与 EUI/角色/相机就绪（13） |
| **合计** | **46** | 全量已核实调用点 | 覆盖 `zone_markers` / `ferry` / 钓点 / 钓鱼区战斗 / 首领 / 引擎宿主基础对象 / UI 树 |

---

## 一、客户端（及 client 调用的 common）场景与单位依赖全量审计表

### 1.1 `zone_markers` 与静态烘焙场景/水域几何（#1–#13）

| # | 文件:行号（基线） | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 处理建议与收口状态 |
|---:|---|---|---:|---|---|---|
| 1 | `client/main.lua:3` | `local zone_snapshot = ZoneMarkers.resolve_baked(GameCfg)` | 是（缺失抛 `error`） | **常驻** | 7 个钓鱼区边界、安全落点、水域与摆渡锚点坐标需开局即用，且数据源为纯 Lua 烘焙表而非 `WorldUnit`。 | **已定型（PR1）**：保留 `zone_snapshot` 为常驻静态坐标系，实景在场状态统一经 `ScenePresence.zone_loaded(zone_id)` 查询。 |
| 2 | `common/rules/zone_markers.lua:63-101, 260-330` | `ZoneMarkers.resolve_baked` -> `catalogBaked(geom or SceneGeometry, waterGeom or SceneWaterGeometry)` | 是（缺失抛 `error`） | **常驻** | 聚合 7 个钓鱼区 28 面 `Boundary`、62 个锚点及 189 块 `Waters`，是全钓鱼区空间判定与烘焙坐标基准。 | **已定型（PR1 / #491）**：保留静态烘焙表常驻只读特性（剪影已废止删除，无需剪影元数据契约）。 |
| 3 | `client/main.lua:83` -> `client/store/client_store/sanitize.lua:151-168` | `ClientStoreSanitize.resolve_zone(pos, zones)` 遍历 `GameCfg.Zones` 对比 `scene.Boundary` | 是（缺 `pos`/`zones` 返回 `nil`） | **常驻** | 每帧由 `LocalPlayer.Character.Position` 判定玩家所属钓鱼区，用于驱动状态同步与 PK 区/安全区切换。 | **已定型（PR1）**：保持 7 个钓鱼区 `Boundary` 判定常驻，各视图经 `services.zone_loaded` 校验钓鱼区在场态。 |
| 4 | `client/main.lua:143-149, 171-185, 201` | `build_anchors()` 调 `ZoneMarkers.anchor_position_of(zone_snapshot, name)` 预建 7 摊位 / 7 钓鱼佬 / 5 烧烤点锚点表 | 是（缺锚点不入表） | **常驻** | 在 `Task:Spawn` 内仅拷贝纯坐标结构到内存表，不访问 `World` 引擎树。 | 保留纯坐标清单常驻，按距离与在场条件门控交互气泡。 |
| 5 | `client/views/interact_prompt_arbiter.lua:116-150, 236-282, 312-340` | `facility_list()` 汇集全 7 个钓鱼区 5 类设施并在 `nearest_candidate`/`is_exclusive` 读 `snap.AnchorPositions` | 是（校验 `snap.ready` 与 `positions[name]`） | **常驻** | 跨设施唯一提示仲裁器需在摆渡码头处持续可用，且底层坐标来自常驻快照。 | 保留纯坐标近距仲裁，各具体设施视图按所在钓鱼区距离与流式在场态门控挂载。 |
| 6 | `client/views/shop.lua:50-57, 74-89` | `resolve_shop_position` (`ZoneMarkers.anchor_position_of`) 与 `ShopView.bubble_spec.items` | 是（坐标缺时 `distance_sq_xz` 返回 `nil`） | **判空** | Z2–Z7 钓场商店摊位仅当玩家到达该钓鱼区且进入交互半径时才显现气泡，远方钓鱼区未加载时天然不触发。 | 保持坐标判空与近距半径筛选，安全跳过远方未加载钓鱼区。 |
| 7 | `client/views/fisherman.lua:69-79, 149-164` | `resolve_fisherman_position` (`ZoneMarkers.anchor_position_of`) 与 `FishermanView.bubble_spec.items` | 是（坐标缺时跳过） | **判空** | 各钓鱼区钓鱼佬交互气泡仅面向本地近距提供服务，远方钓鱼区未就绪时跳过不影响核心流程。 | 保持近距筛选与判空跳过（外观查找已由 PR1 改至 `ScenePresence` 按需查）。 |
| 8 | `client/views/grill.lua:40-62, 364-368, 380-397` | `in_any_grill_range` (`ZoneMarkers.anchor_position_of(snap, point.AnchorName)`) 与 `GrillView.bubble_spec.items` | 部分（无坐标可查时回退 `return not checked`） | **判空** | 烧烤点仅存在于 Z3–Z7，属按钓鱼区分布的功能设施，未进入对应钓鱼区交互半径前不会挂载气泡。 | 保持烘焙锚点距离筛选与判空保护。 |
| 9 | `client/host/host_adapter.lua:341-347` | `find_lottery_anchor(name)` 读 `ZoneMarkers.anchor_position_of(state.zone_snapshot, name)` | 是（返回 `pos and ... or nil`） | **判空** | 抽奖机按钓鱼区分布（Z1–Z7），仅在对应钓鱼区在场时需要挂载气泡。 | **已完成（#488）**：上游 `LotteryInteraction` 在调用 `find_lottery_anchor` 前先校验 `services.zone_loaded(zone_id)`。 |
| 10 | `client/views/lottery/interaction.lua:97-108, 123` | `mount_bubbles()` 原在启动期遍历 `GameCfg.Lottery.machine_anchors(snap)` 为 Z1–Z7 全部挂载 `create_bubble` | 原为部分（未检钓鱼区在场即全量建节点） | **等待加载** | 开流式后启动阶段立即对未加载的 Z2–Z7 抽奖机建 3D 场景节点会挂接冗余节点且流出后不清理。 | **已完成（#488）**：`client/views/lottery/interaction.lua` 改为按 `services.zone_loaded` + `bubble_dock` 懒挂载与流出 `drop` 销毁清理，回归覆盖 `tests/native/lottery_local_test.lua`。 |
| 11 | `client/host/host_adapter.lua:348-356` | `create_lottery_scene_node`: `eui:CreateSceneUIByPrefabKeyAtPosition(preset, Vector3.New(...))` | 是（`if not eui or not pos then return nil end`） | **判空** | 按给定世界坐标与预设键创建 3D EUI 抽奖气泡，EUI 未就绪时安全返回 `nil` 并被 `LotteryBehavior.create_scene` (`pcall`) 吸收。 | **已完成（#488）**：由 `LotteryBehavior.sync_bubbles` 按钓鱼区在场状态与秒级时钟重试挂载。 |
| 12 | `client/views/main_hud_item_bar_aim.lua:61-72, 144-147` | `water_zone_at(res.x, res.z, services and services.zone_snapshot)` 查烘焙 `Waters` 并写入 `res.y = zone.SurfaceY` | 是（`waters` 兜底 `{}`） | **常驻** | 钓点水域（189 块）与投掷水花落点高度均依赖烘焙 `Waters` 矩形计算，海面/岸边判定必须全程常驻可用。 | **已完成（#490）**：维持 `Waters` 烘焙表常驻，同时对 3D 落点指示器增加钓鱼区在场门控（见 #24）。 |
| 13 | `common/rules/npc_dialogue.lua:67-74, 92-103` | `has_grill(zone_id, zone_snapshot)` 读 `GameCfg.zone_scene` / `GameCfg.Grill.Points` 生成 NPC 对话文案 | 是（缺钓鱼区返回 `nil`） | **常驻** | 纯静态配置规则与文案拼装，不读取任何 `World` 运行时实例。 | 保持现状作为常驻纯数据规则调用。 |

### 1.2 `ferry`（摆渡与码头触发/节点，#14–#17）

| # | 文件:行号（基线） | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 处理建议与收口状态 |
|---:|---|---|---:|---|---|---|
| 14 | `client/views/ferry.lua:180-198, 212-229` | `anchor_of(point.AnchorName, snap)` 遍历 6 条航线共 12 个码头触发点（`Z1_FerryOut`..`Z6_FerryOut`、`Z2_FerryReturn`..`Z7_FerryReturn`） | 是（`center == nil` 返回 `nil`） | **常驻** | 摆渡码头是 7 个钓鱼区之间唯一通道，码头锚点来自常驻烘焙快照。 | 保持码头锚点常驻，近距可见性由玩家距离与仲裁器控制。 |
| 15 | `client/views/ferry.lua:238-243` | `parent = create_at(position, "FerryLeg:" .. key); ctx.own_node(scope, parent)` | 否（依赖启动期 EUI 已就绪） | **等待加载** | 依赖 `host_adapter.create_scene_node_at`，当前由 `client/main.lua` 启动门控保证 `EuiManager` 就绪后才挂载 `RootView`。 | 维持 EUI 就绪门控，后续若重构为异步视图加载建议改走 `Primitives.scene_node_at`。 |
| 16 | `client/host/host_adapter.lua:328-334` | `create_scene_node_at`: `if not eui then error("场景节点创建时 EUI 未就绪", 2) end; ...` | 否（缺 `eui` 主动 `error`） | **等待加载** | 依赖启动期 `EuiManager` 已完成初始化。 | 当前受启动循环保护；后续若改异步挂载可改为返回 `nil` 并由就绪信号重试。 |
| 17 | `client/views/ferry.lua:147-168`（含 `client/views/survival_overlay.lua:111`） | `FerryView.mount` 监听 `S2C.FerryState` 并渲染 `FerryCountdownBg`；`SurvivalOverlay` 读 `FerryView.is_countdown_active` 避让 | 是（`resolution == nil` 返回） | **常驻** | 摆渡发船倒计时与中断退船票通知依赖服务端事件驱动，跨钓鱼区期间需全程常驻防止 UI 丢失或重叠。 | **已完成（PR1）**：已新增 `waiting` 等待同船乘客阶段与剩余秒数展示，并在船且目的钓鱼区在场时每秒上报 `Preloaded`。 |

### 1.3 钓点与钓鱼表现（`Waters` / `BaitSpots` / `CastSourceView`，#18–#20）

| # | 文件:行号（基线） | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 处理建议与收口状态 |
|---:|---|---|---:|---|---|---|
| 18 | `client/views/cast_source.lua:11-20, 118-134` | `world:CreateUnit("WorldUnit", unit_props)` 与 `world:CreateUnit("LinkEffectUnit", ...)`（`06 礁石岛` 上钩鱼预览体与钓线） | 是（`pcall` 包裹，失败回退并清 `self.current = nil`） | **判空** | `06 礁石岛` 专属钓点上钩纯客户端表现，资源暂未就绪时跳过不会阻断服务端钓鱼流程。 | 保持现有 `pcall` 判空兜底，留档不改。 |
| 19 | `client/views/cast_source.lua:163-201` | `EngineRead.write_field(self.body, "Position", p)` / `write_line(self.line, ...)` / `EngineRead.destroy_unit` | 是（`EngineRead` 全套 `pcall`，写失败自动 `self:clear()`） | **判空** | 逐帧将上钩预览模型向本地角色位置插值；跨钓鱼区或角色销毁期间可安全销毁预览单位。 | 保持逐帧 `EngineRead` 判空保护与自动清理。 |
| 20 | `client/views/ground_loot.lua:89-95, 162-168, 244` | `ViewUtil.create_anchor_scene_node` 与 `sync_anchor_position` 同步近身鱼饵刷新点（`BaitSpots`）与地面鱼获 | 是（`node == nil` 跳过，`write_field` 包裹） | **判空** | 服务端在全 7 个钓鱼区刷新鱼饵刷新点并广播 `S2C.LootState`，客户端按交互距离筛选，远方未加载钓鱼区天然不会挂载。 | 保持近距过滤与 `node == nil` 安全跳过。 |

### 1.4 钓鱼区战斗（射线瞄准、投掷落点、抢救与小队世界位置，#21–#27）

| # | 文件:行号（基线） | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 处理建议与收口状态 |
|---:|---|---|---:|---|---|---|
| 21 | `client/host/weapon_aim.lua:48-79` | `converge_tps_dir`: `physics:Raycast(make_vec3(cpos...), make_vec3(dir * ray_len), params)` | 是（`pcall` 包裹，无命中时沿射线延伸 `ray_len`） | **等待加载** | 枪械 TPS 视差收敛依赖本钓鱼区地形与掩体碰撞；开流式后未加载完毕时射线按既有安全逻辑沿最大射程延伸。 | **已收口（#490 规格口径）**：保留既有 `pcall` 与最大射程安全回退不阻塞开火（原剪影方案已彻底删除，无远方剪影遮挡问题）；本钓鱼区加载达最低半径前由引擎暂停输入保障。 |
| 22 | `client/host/weapon_aim.lua:143-169, 233-250` | `resolve_aim_target` -> `raycast_target`: `camera:ScreenPointToRay` + `physics:Raycast` | 是（`pcall` 包裹，无命中时回退至水平面 `y = ground_y`） | **等待加载** | 爆炸物拖动瞄准依赖地表物理网格；未命中时回退至水平面。 | **已收口（#490）**：物理射线保留既有安全回退不阻塞投掷，3D 地表落点指示器由 #24 施加钓鱼区在场门控。 |
| 23 | `client/host/weapon_aim.lua:257-284` | `resolve_fallback_throw_target`: `ViewportPointToRay(0.5,0.5)` + `raycast_target` + `character.Rotation:GetForward()` | 是（多层 `pcall` 回退到角色水平朝向 `range` 处） | **判空** | 快捷投掷的兜底方向估算；即便部分相机/物理探测不可用仍可按角色朝向安全降级。 | 保持现状多层 `pcall` 判空兜底。 |
| 24 | `client/views/main_hud_item_bar_aim.lua:281-310` | `Primitives.scene_node_at(ps, self.ctx, pos, "ThrowLandingIndicator")` | 是（内部 `pcall`，外层判断 `if indicator ~= nil`） | **判空** | 投掷瞄准 3D 红圈辅助预览表现，目标钓鱼区未在场时不应在未加载空地挂载 3D 指示器。 | **已完成（#490）**：`client/views/main_hud_item_bar_aim.lua` 新增 `is_landing_indicator_ready` 与 `ThrowLandingIndicatorPhase`，仅当玩家所在钓鱼区与落点钓鱼区均在场时挂载 `ThrowLandingIndicator`，未就绪或流出时卸载隐藏，回归覆盖 `tests/native/spec/client_main_hud_item_bar_test.lua`。 |
| 25 | `client/views/attack.lua:76-90`（调 `client/host/host_adapter.lua:294-299`） | `services.aim_direction()` -> `WeaponAim:attack_payload()` | 是（`pcall` 包裹，缺失时不上报 `aim` 字段） | **判空** | 单次点击攻击读取瞄准方向，取不到时服务端按角色朝向兜底。 | 保持现有 `pcall` 判空保护。 |
| 26 | `client/main.lua:126` & `client/views/rescue.lua:54-95, 165-170` | `Players:GetPlayers()` + `RescueView.read_player_position` + `ViewUtil.create_anchor_scene_node` | 是（`EngineRead` 判空，`Controls.button` 套 `pcall`） | **判空** | 流式模式下远方钓鱼区玩家 `Character` 可能尚未复制或无坐标，读取不到即可安全忽略抢救气泡。 | 保持 `read_player_position` 判空与近距过滤。 |
| 27 | `client/views/squad.lua:319-348, 418-435` | `get_players()` + `read_player_position` + `create_anchor_scene_node` + `sync_invite_node_positions` | 是（`EngineRead` 判空，`Controls.button` 套 `pcall`） | **判空** | 同上，异地钓鱼区玩家的 `Character` 在本地无实体时可直接跳过近距小队邀请气泡。 | 保持判空与近距过滤。 |

### 1.5 首领、钓鱼佬外观与 3D 场景 EUI 共用底座（#28–#34）

| # | 文件:行号（基线） | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 处理建议与收口状态 |
|---:|---|---|---:|---|---|---|
| 28 | `client/main.lua:151-160` | 原 `find_fisherman_model(npc)` 调 `World:FindFirstChild(npc.ModelName, true)` | 是（两段均套 `pcall` 与判空） | **等待加载** | 原客户端唯一 `World:FindFirstChild`，开局扫描必然漏掉未流入的 Z2–Z7 钓鱼佬外观。 | **已完成（PR1）**：已删除 `client/main.lua` 开局扫描，统一收口至 `client/host/scene_presence.lua` 按需查找（不缓存），并由 `streaming_client_guard_test.lua` 锁定。 |
| 29 | `client/main.lua:162-169, 237-242` & `client/views/fisherman.lua:429-461` | 原启动期 `build_fisherman_models()` 缓存 `models[1..7]`；喂食时缩放脉冲 | 是（带 `pcall`） | **等待加载** | 启动期一次性缓存导致 Z2–Z7 模型为空，且钓鱼区卸载重载后引用失效。 | **已完成（PR1）**：改为喂食成功时经 `ScenePresence.find_unit` 按需解析，查不到清缓存、换新单位即更新引用。 |
| 30 | `client/views/fish_combat.lua:183-196, 229-231, 287-288, 308-311` | `create_world_label` -> `Primitives.scene_node_at(...)`（原在 `scene == nil` 时降级到屏幕底中 2D 标签） | 原为部分（`scene == nil` 会退化为屏幕 2D 标签） | **判空** | 当 3D 场景节点在远方未加载钓鱼区或 EUI 异常时返回 `nil`，原回退会把世界空间红圈预警/弱点错误贴到屏幕正中央。 | **已完成（#489）**：`client/views/fish_combat.lua` 中 `create_world_label` 在 `scene == nil` 时直接返回 `nil`，彻底移除 2D 回退，回归覆盖 `tests/native/spec/issue_489_fish_combat_streaming_test.lua` 与 `tests/native/spec/client_fish_combat_309_test.lua`。 |
| 31 | `client/views/fish_combat.lua:198-216, 249, 289-290` | `create_dot_pool` -> `Primitives.scene_node_at(ps, ctx, pos, "Scene_" .. name)` | 是（`if scene then ... end`） | **判空** | 预警圈边界与弱点扇形圆弧点池属纯 3D 世界标点表现，创建不到可安全跳过。 | **已完成（#489）**：上游 `collect_warnings` 已先按已加载钓鱼区裁剪，未加载钓鱼区不再触发点池创建。 |
| 32 | `client/views/fish_combat.lua:93-95, 335-363` | `collect_warnings` 全量遍历 `store.world_warnings` 与 `combat.list` | 是（纯表判空与坐标校验） | **判空** | 服务端全图下发活鱼/首领战斗数据，流式分钓鱼区后不裁剪会把跨钓鱼区首领预警挂到远方场景中。 | **已完成（#489）**：`client/views/fish_combat.lua` 的 `collect_warnings` 结合 `zone_snapshot`、`services.zone_loaded` 与首领归属裁剪未加载钓鱼区的招式预警、弱点边界与睡眠/眩晕提示，回归覆盖 `tests/native/spec/issue_489_fish_combat_streaming_test.lua` 与 `tests/native/gar_bite_warning_test.lua`。 |
| 33 | `client/host/host_adapter.lua:336-340` & `client/views/view_util.lua:129-140` | `create_anchor_scene_node` 调 `eui:CreateSceneNodeAtPosition(...)` | 部分（`host_adapter` 判空返回 `nil`） | **等待加载** | 交互气泡共用入口，由启动期 EUI 就绪门控保障。 | 维持启动门控；调用方均已按近距与钓鱼区在场态筛选。 |
| 34 | `client/ui/primitives.lua:328-358` | `Primitives.scene_node_at` (`pcall(create_fn, ...)`) 与 `update_world_node` (`safe_write`) | 是（全程 `pcall` / `safe_write`） | **判空** | 统一 World 3D EUI 节点包装器，失败返回 `nil` 供上层跳过，更新节点已隔离异常。 | 保持现有 `pcall` 判空保护，下游（#30）已彻底取消 `nil` 时的 2D 退化。 |

### 1.6 引擎宿主基础对象（`World:CreateUnit`、启动门控、EUI 管理器、相机、本地角色，#35–#42）

| # | 文件:行号（基线） | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 处理建议与收口状态 |
|---:|---|---|---:|---|---|---|
| 35 | `client/main.lua:204` | `create_node = function(kind, props) return World:CreateUnit(kind, props) end` | 否（由下游包裹） | **常驻** | `RootView` 构建基础 UI 树（`EUIImage`/`EUILabel` 等）统一工厂，开局即需通过 `World:CreateUnit` 建立 HUD 容器。 | 保留为常驻 UI 构造工厂，受 `runtime_unit_ledger_guard_test` 锁定。 |
| 36 | `client/main.lua:187-197` | `Task:Spawn` 循环 `while not ui_root and waited < 30 do ... ui_root = GameUI:get_ui_root() end` | 是（30s 超时打印并退出） | **等待加载** | 等待 EUI 根节点就绪后挂载 `RootView`，各 3D 视图再自行响应角色与钓鱼区在场信号。 | **已收口（PR1 + #487–#490）**：启动后无全图扫描或全量 3D 气泡创建，各视图按 `zone_loaded` 与近距条件懒挂载。 |
| 37 | `client/host/game_ui.lua:5-16` | `get_eui_manager`: `if not lp then return nil end; return lp.PlayerGui.EuiManager` | 部分（已判 `lp`） | **等待加载** | 启动门控在 EUI 管理器就绪前循环重试。 | 保持启动门控保护，后续如遇异步 `PlayerGui` 空值可补判空。 |
| 38 | `client/host/host_adapter.lua:163-172` & `client/views/view_util.lua:53-65` | `get_eui_manager` / `read_host_resolution_raw` 链式读取 `Players.LocalPlayer.PlayerGui.EuiManager` | 是（`and` 短路 / `EngineRead.read_field`） | **等待加载** | 视口分辨率与所有 3D 气泡节点依赖 `EuiManager` 到达后初始化和投影。 | 保持安全判空读取。 |
| 39 | `client/main.lua:52-64` & `client/host/host_adapter.lua:74-80, 290-293` & `client/views/cast_source.lua:65-75` | 读取 `Players.LocalPlayer`、`Character`、`Character.Position` | 是（走 `EngineRead` 或 `and` 短路） | **等待加载** | 本地角色是流式加载原点与位置/交互距离计算基准；进图与摆渡传送瞬间角色可能暂未就绪。 | 保持无阻塞判空读取与逐帧同步。 |
| 40 | `client/host/host_adapter.lua:64-69` & `client/views/camera_zoom.lua:57-75, 87-113` | 读 `CameraService.MainCamera`、比对 `camera.TrackingUnit ~= character`、读写 `camera.Distance` | 是（`EngineRead` 与 `pcall` + `nil` 检查） | **等待加载** | 视距同步要求 `MainCamera` 和 `Character` 均已加载且镜头完成绑定。 | 保持 `TrackingUnit` 与 `nil` 防护。 |
| 41 | `client/host/weapon_aim.lua:173-216` | `read_live_camera_pose`、`read_viewport_size`、`read_eui_size` 读 `LiveCamera/MainCamera` 与 `WorldToScreenPoint` | 是（`pcall` + 有限数校验） | **判空** | 每帧将屏幕触点转为 3D 射线，过场或单帧相机姿态缺值时安全返回 `nil` 跳过本次瞄准。 | 保持现有 `pcall` 与有限数值校验回退逻辑。 |
| 42 | `client/host/game_ui.lua:46-56` | `eui:CreateSceneUIByPrefabKeyAttachUnit(prefabKey, attachUnit, ...)` | 部分（仅判 `if not eui`） | **判空** | 遗留工具接口（当前非测试代码无调用点）。 | 保持无调用状态；如将来启用需补 `attachUnit` 判空与 `pcall`。 |

### 1.7 附录：EUI 树内 `FindFirstChild` 调用（#43–#46，非 `World` 场景查询）

> 说明：以下 4 处仅查询本地已自建或官方预设的 UI 控件树，**不访问 `World` 场景空间**，已全部登记在 `tests/native/guards/streaming_client_guard_test.lua` 台账中。

| # | 文件:行号（基线） | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 处理建议与收口状态 |
|---:|---|---|---:|---|---|---|
| 43 | `client/views/root.lua:147-152` | `root_node:FindFirstChild(name, false)` | 是（查函数存在 + `pcall`） | **判空** | 隐藏编辑态遗留预设 UI 屏幕，缺省无影响。 | 已入守卫台账，保持现状。 |
| 44 | `client/views/squad.lua:231` | `local panel = ctx.root_node:FindFirstChild("SquadHud", true) or ctx.root_node` | 否（依赖 `ctx.root_node`） | **判空** | 在 EUI 树查找 `SquadHud` 面板容器，缺省回退 `ctx.root_node`。 | 已入守卫台账。 |
| 45 | `client/ui/controls.lua:96-102` | `button.FindFirstChild and button:FindFirstChild(BUTTON_LABEL_NAME, false) or nil` | 是（查字段 + `pcall`） | **判空** | 查找按钮子文本控件并回退弱表缓存。 | 已入守卫台账，保持现状。 |
| 46 | `client/ui/layout.lua:230-241` | `node.FindFirstChild and node:FindFirstChild("LabelButtonText", false) or nil` | 是（查字段 + `pcall`） | **判空** | 布局变更时同步按钮内文字尺寸，不存在子标签即跳过。 | 已入守卫台账，保持现状。 |

---

## 二、客户端 `require` / 初始化阶段一次性缓存场景引用风险分析

开流式加载后，**初始化阶段一次性扫描或创建全 7 个钓鱼区对象**是最危险的模式：初始半径外（Z2–Z7）非常驻单位尚未到达客户端，或后续跨钓鱼区卸载/重载会导致缓存引用失效。

| 序号 | 缓存位置（`文件:行号`） | 缓存时机 | 原缓存方式与风险 | 收口状态 |
|---:|---|---|---|---|
| C1 | `client/main.lua:162-169, 237-242` -> `client/views/fisherman.lua:429-461` | HUD 挂载阶段 (`Task:Spawn`) | 原 `build_fisherman_models()` 对全 7 个钓鱼区逐一执行 `World:FindFirstChild` 缓存，Z2–Z7 开局为空且流出后引用失效。 | **已完成（PR1）**：已删除开局扫描，统一通过 `ScenePresence.find_unit` 按需查询、不缓存。 |
| C2 | `client/views/lottery/interaction.lua:97-108, 123` -> `client/host/host_adapter.lua:348-356` | HUD 根树挂载阶段 (`overlays.lottery_interaction`) | 原 `mount_bubbles()` 一次性为 Z1–Z7 全部生成 3D 抽奖机气泡，远方未加载钓鱼区挂接冗余节点且不释放。 | **已完成（#488）**：改为按 `services.zone_loaded` 与 `bubble_dock` 懒挂载并在钓鱼区流出时 `drop` 销毁清理（`tests/native/lottery_local_test.lua`）。 |
| C3 | `client/main.lua:3` & `common/rules/zone_markers.lua:312, 327-330` | `require` 模块加载期 | `zone_snapshot` 为纯静态烘焙坐标，曾容易与实景在场状态混淆。 | **已解耦（PR1）**：`zone_snapshot` 仅作静态坐标系，实景在场状态由 `ScenePresence.zone_loaded(zone_id)` 独立提供。 |
| C4 | `client/main.lua:171-185, 201` & `client/views/interact_prompt_arbiter.lua:236-247` | HUD 启动与首轮仲裁 | `build_anchors()` 预建纯坐标清单；仲裁按距离胜出，实际交互距离远小于钓鱼区间距。 | 保持静态坐标仲裁，各设施视图分别门控。 |
| C5 | `client/main.lua:187-202` | HUD 启动协程 (`Task:Spawn`) | 轮询 `GameUI:get_ui_root()` 后挂载 `RootView`。 | **已收口（PR1 + #487–#490）**：不再在启动期触发全图场景查询或全量 3D 气泡挂载，同时已移除 #487 的 0.5 秒剪影轮询。 |

---

## 三、服务端（`server/`）依赖客户端已加载场景的隐含假设

按流式架构，7 个钓鱼区均在服务端完整运行，客户端则按钓鱼区流式加载（非当前钓鱼区由海雾自然渐隐，不保留常驻剪影）。下列服务端逻辑隐含假设“客户端已加载目标钓鱼区场景”，现已同步最新收口口径：

| 序号 | 模块（`文件:行号`） | 服务端行为 | 隐含的客户端场景假设与原风险 | 最新收口状态 |
|---:|---|---|---|---|
| S1 | `server/gameplay/shared/ferry_route.lua:83-104` & `ferry_route_travel.lua:198, 260, 309-362` | 摆渡去程/返程调用 `character:SetPosition(...)` 将玩家传送至目的钓鱼区安全落点（去程含 `Preloaded` / `waiting` 动态等待门控，上限 `PreloadCapSec = 10`）。 | 若目标钓鱼区地面未就绪且脚下无常驻地板，玩家可能坠海。 | **已收口（#491 / #492 / #493 路径 B）**：7 个钓鱼区安全落点已全部外置为常驻 `ModelUnit (Persistent)`（`落点_01 鱼塘` ~ `落点_07 火山岛`），叠加引擎最低半径暂停输入与原生渐进加载，确保传送不坠海；因 `AddPersistentPlayer` 实测无实效，不引入空转预加载调用。 |
| S2 | `server/host/save_store.lua:150-173` (`SaveStore.restore_landing`) | 读档发现上次落点触发 `resolve_safe_spot` 修正时，在 `CharacterAdded` 立即 `SetPosition` 传送至保存钓鱼区的安全落点（可能是 Z2–Z7）。 | 上线落位 Z2–Z7 时目标钓鱼区可能尚未流入。 | **已兜底（#491）**：7 个安全落点外置常驻，角色落位即站在常驻安全落点地板上，由引擎原生渐进加载补齐该钓鱼区。 |
| S3 | `server/gameplay/player/life/vitals.lua:214-232` (`LifeVitals.revive_to`) | 玩家复活触发 `controller:Reborn()` 回到安全落点。 | 复活目标点周边地形尚未流式到达时可能短暂踏空。 | **已兜底（#491）**：安全落点脚下常驻地板覆盖，加载到最低半径前引擎暂停输入防坠落。 |
| S4 | `server/gameplay/player/weapon/combat.lua:38-85` (`gun_hit`) | 接收客户端上报的 `payload.aim`，再在服务端执行全场景 `physics:Raycast`。 | 曾担心远程常驻剪影造成客户端射线阻挡分叉。 | **已收口（#490 / #491）**：常驻剪影已彻底删除，消除剪影遮挡分叉；本钓鱼区物理射线保留既有安全回退不阻塞开火。 |
| S5 | `server/gameplay/player/weapon/throw.lua:31-69, 243, 264` (`resolve_landing`) | 接收客户端 `payload.target` 的 `x,y,z`（校验平面 `Range` 与烘焙 `Waters` 矩形 `SurfaceY`）。 | 客户端目标钓鱼区地表未加载时，3D 落点指示可能误导玩家。 | **已收口（#490）**：客户端 `MainHudItemBarAim` 已按玩家所在钓鱼区与落点钓鱼区在场状态门控 3D `ThrowLandingIndicator`；投掷物理射线保留既有安全回退。 |
| S6 | `server/host/interaction_points.lua:17-40` & `server/gameplay/player/grill_rules.lua:138-167` | 交互合法性（钓场商店摊位/钓鱼佬/抽奖机/烧烤点/摆渡）以服务端坐标对比烘焙 `zone_snapshot`。 | 服务端权威坐标校验不感知客户端流式状态。 | 交互校验保持服务端坐标权威；客户端各视图按近距与钓鱼区在场态门控交互入口（抽奖机气泡已由 #488 门控）。 |
| S7 | `server/gameplay/fish.lua:133-136` & `server/gameplay/fish/phases/boss.lua:130-135, 173` & `server/gameplay/shared/ground_loot.lua:98-155` | 活鱼/首领战斗预警（`S2C.GarBiteNotice`、`S2C.FishCombatState`）及地面鱼饵/鱼获（`S2C.LootState`）全图广播。 | 客户端不裁剪会把未加载钓鱼区的首领预警挂出或退化到屏幕中央。 | **已完成（#489）**：`client/views/fish_combat.lua` 已彻底移除 2D 屏幕底中错误回退，并按 `zone_snapshot` + `zone_loaded` 裁剪跨钓鱼区预警、弱点与睡眠/眩晕提示。 |
| S8 | `server/host/world_query.lua:348-386` -> `server/gameplay/player/fisherman.lua:150-157, 210` | 兑换信物或喂食成功后播吃动作并下发 `InteractResult`。 | 客户端钓鱼佬模型需随钓鱼区流式加载保持有效引用。 | **已完成（PR1）**：客户端喂食成功时通过 `ScenePresence.find_unit` 按需查找当前在场模型，不长期缓存。 |
| S9 | `server/gameplay/fish/phases/boss.lua:112`、`combat.lua:217`、`behaviors/shrimp.lua:82` | 击飞/压回时改写 `player.Character.Position`。 | 假设受击玩家当前所在地块碰撞已就绪。 | 战斗发生在玩家当前已流入的钓鱼区内（且加载至最低半径前暂停输入），实测无异常。 |
| 注 | `server/host/zone_scanner.lua:18-45` | 调用 `world:GetDescendants()` 与 `world:FindFirstChild(zone_name)`。 | 仅用于 `tools/export_scene_geometry.lua` 编辑态离线导出，运行时不使用。 | PR1 已改为从 `GameCfg.Zones[*].SceneRoot` 派生钓鱼区根名，并受 `streaming_client_guard_test` 核对。 |

---

## 四、摆渡（`ferry`）全栈模块清单与扣船票/退船票逻辑定位

### 4.1 摆渡全栈文件清单（`common/` + `client/` + `server/`）

| 端别 | 文件路径 | 核心职责与精确位置 |
|---|---|---|
| **Common 规则** | `common/rules/game_cfg/world_economy.lua` | `L97-105` 7 个钓鱼区首领信物兑换船票清单（`shrimpTicket`, `item147`..`item151`）；`L145-170` 6 条 `GameCfg.Ferry.Routes` 航线（`BoatRange=6`, `Radius=5`, `CountdownSec=5`, `PreloadCapSec=10`, `Return.Price={10,30,90,270,810,2430}`）；`L172-180` `Interact.Fishermen`。 |
| **Common 规则** | `common/rules/zone_markers.lua` | `L162-165` 声明 `FerryOut` / `FerryReturn` 契约；`L268-304` 解析 `Z1_FerryOut..Z6_FerryOut`、`Z2_FerryReturn..Z7_FerryReturn` 锚点及 `FerryDestinations`（两端安全落点）。 |
| **Common 规则** | `common/rules/protocol.lua` | `L18` `C2S.FerryAction`；`L49` `S2C.FerryState`；`L66` `S2C.FerryResult`。 |
| **Common 资产/文案** | `common/cfg/fish_custom_assets.lua` & `common/rules/npc_dialogue.lua` | `fish_custom_assets.lua:39-42`（`M.Ferry` 载具模型资源）；`npc_dialogue.lua:43, 47-65` 摆渡航线与票价对话规则。 |
| **Client** | `client/views/ferry.lua` | `L42-80` 失败/退船票/退金币文案映射与 `on_result` 通知；`L116-174` 监听 `S2C.FerryState` 与渲染发船倒计时条（含 `waiting` 阶段）；`L180-257` `legs_spec` 12 个上船/返程 3D 交互气泡按钮。 |
| **Client** | `client/main.lua`、`client/host/host_adapter.lua`、`client/store/client_store.lua`、`client/store/client_store/inbound.lua` | 挂载 `FerryView.spec()` 与 `legs_spec()`；注册 `send_ferry`；声明 `ferry` 状态切片并透传 `FerryState` / `FerryResult`。 |
| **Client 协同** | `client/views/interact_prompt_arbiter.lua` & `client/views/survival_overlay.lua` | 注册最高优先级组交互提示；`SurvivalOverlay` 监听 `FerryView.is_countdown_active` 防 UI 重叠。 |
| **Server 宿主挂载** | `server/main.lua`、`server/runtime/ports.lua`、`server/runtime/host_wiring.lua`、`server/runtime/host_lifecycle.lua`、`server/runtime/player_session.lua`、`server/gameplay/shared/shared_world.lua` | 绑定 `C2S.FerryAction -> world.ferry:handle`；挂载玩家进出回调 `on_player_added` / `on_player_removing`；挂载 `FerryRoute.mount`。 |
| **Server 换票入口** | `server/gameplay/player/fisherman.lua` | `L95-148, 173-229`（`FishermanBehavior.exchange`）用各钓鱼区首领信物兑换下一钓鱼区船票（扣除信物并发放 `point.Ticket`）。 |
| **Server 核心航线** | `server/gameplay/shared/ferry_route.lua` | `L83-104` `teleport`；`L106-119` `settle`；`L127-152` `on_player_added`（含 `countdown` / `waiting` 状态恢复）；`L154-179` `on_player_removing`；`L186-226` `handle` 幂等与 `Preloaded` 分发；`L228-274` `mount` 帧循环与清理。 |
| **Server 扣船票/退船票核心** | `server/gameplay/shared/ferry_route_travel.lua` | 全量实现去程扣船票、返程扣金币、预加载等待门控（`passengers_ready` / `mark_preloaded`）、登船发船判定、统一结算与全路径自动退船票/退金币恢复台账（含搭便船乘客同行搬运）。 |

### 4.2 扣船票/扣金币与退船票/退金币精确 `文件:行号` 定位

| 类别 | 发生路径 | 精确 `文件:行号` | 核心逻辑说明 |
|---|---|---|---|
| **去程扣船票（Board）** | 玩家在码头发起去程请求 | `server/gameplay/shared/ferry_route_travel.lua:136-173`（核心扣船票写入 `L144-150`） | `TravelBehavior.board` 内先校验航线空闲与码距，再通过 `settle(..., "ferry:board", ...)` 执行 `draft:consume_item(point.Ticket)` 扣掉对应船票，并写入持久化恢复台账 `draft.extra.recovery.ferry`（`action = "Board", ticket = point.Ticket, state = "pending"`）。 |
| **返程扣金币（Return）** | 玩家在目的钓鱼区发起单人返程 | `server/gameplay/shared/ferry_route_travel.lua:175-211`（核心扣金币写入 `L185-188`） | `TravelBehavior.return_back` 通过 `settle(..., "ferry:return", ...)` 执行 `draft:spend_coin(point.Price, nil, "ferry:return")`，同步登记 `draft.extra.recovery.ferry`（`action = "Return", price = point.Price`）。 |
| **统一退船票/退金币原语** | `finish_travel` 结案分支 | `server/gameplay/shared/ferry_route_travel.lua:105-134`（核心回退 `L110-116`） | `TravelBehavior.finish_travel` 在 `delivered == false` 时启动 `ferry:refund` 事务：若是 `"Board"` 则 `draft:add_item(record.ticket)` 退船票（背包满则返回 `"full"`）；否则 `draft:add_coin(record.price, nil, "ferry:return:refund")` 退金币，随后清理 `recovery.ferry` 并写入幂等终态 `ferryFinal`。 |
| **退船票路径 ①：开船未上船或传送失败** | 倒计时/预加载结束 `depart` 结算 | `server/gameplay/shared/ferry_route_travel.lua:240-282`（判定 `L259-265`，结案 `L265-267`） | 遍历在线玩家时，若付款者 `payer` 不在船 `BoatRange` 内（`reason = "not_aboard"`）或 `self:teleport(...)` 返回 `false`（`reason = "teleport"`），直接调用 `finish_travel(..., false, reason)` 退还船票。 |
| **退船票路径 ②：缺锚点或在线服务异常取消** | 开船前预检 `cancel_flight` | `server/gameplay/shared/ferry_route_travel.lua:228-238, 244-253` | `depart` 找不到码头锚点（`"anchor"`）或读取在线玩家列表失败（`"service_error"`）时调用 `cancel_flight`，为付款者执行 `finish_travel(..., false, reason)` 退船票并广播取消。 |
| **退金币路径 ③：返程传送失败** | 返程即时传送分支 | `server/gameplay/shared/ferry_route_travel.lua:198-204` | `self:teleport(...)` 返回 `false` 时，立即走 `finish_travel(..., data, record, false, "teleport")` 退回返程金币。 |
| **退船票/退金币路径 ④：断线/离场/重入中断补偿** | `recover` + 周期轮询 + 进离场钩子 | `server/gameplay/shared/ferry_route_travel.lua:213-226, 284-305` 及 `server/gameplay/shared/ferry_route.lua:148, 154-179, 208, 222, 252-255` | 付款人断线离场时 `on_player_removing` 清掉航班并把用户加入 `recovery_watch_users`；重连入场（`on_player_added`）、再次发起 `handle` 或定时 `update_recoveries` 检测到存档留有 `recovery.ferry` 但内存中已无活动航班时，以 `reason = "interrupted"` 自动退船票/退金币。 |

---

## 五、`tools/cli.lua test guards` 组织机制与已落地流式守卫

### 5.1 现有 Guards 体系与调度链路

1. **CLI 路由**：`tools/cli.lua:39` 将 `test` 子命令分派给 `tools/test.lua`。
2. **车道定义**：`tools/test.lua:21-26` 注册了 `guards` 车道，本质执行 `busted --run=guards`（`fast` 与 `full` 两条主车道以及 `pre-commit` hook 均自动包含 `guards`）。
3. **文件发现规则**：`.busted:22-36` 定义 `guards = { ROOT = { "tests/native/guards" } }`，`tests/native/guards/` 顶层目录下所有以 `_test.lua` 结尾的文件都会被 Busted 自动发现并按字典序执行。
4. **守卫组织范式**：
   - **范式 A**：公共静态检查放在 `tools/code_guards.lua`，由 `tests/native/guards/source_guard_test.lua` 调用；
   - **范式 B**：自包含 Busted 守卫直接放在 `tests/native/guards/`（如 `scene_static_baseline_test.lua`、`runtime_unit_ledger_guard_test.lua` 与已落地的 `streaming_client_guard_test.lua`）。

### 5.2 已落地的流式加载客户端守卫（`tests/native/guards/streaming_client_guard_test.lua`）

PR1 已落地并经 #487 同步收紧，核心锁死四条底线：

1. 客户端非测试源码禁止出现阻塞或整树遍历查询（`WaitForChild` / `WaitForUnit` / `wait_for_child` / `FindFromPath` / `GetChildren` / `GetDescendants`）；
2. 客户端禁止 `World.Xxx` 点号链式索引场景子节点（仅白名单允许 `World` 引擎成员方法、信号与配置字段）；
3. `FindFirstChild` 实施精确次数台账（`client/host/scene_presence.lua` 1 次，加 EUI 树 4 处各 1 次），任何台账外调用立即拦截；
4. 验证 `ScenePresence` 构造期零查询、仅在调用时查询、无剪影同步接口（`presence.sync_silhouettes == nil`），且钓鱼区根名与 `server/host/zone_scanner.lua` 完全一致。
