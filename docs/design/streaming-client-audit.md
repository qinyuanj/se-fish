# 流式加载客户端依赖审计（46 条）

> 只读静态审计，行号对应基线 `main@44864545`（PR1 改动前）。PR1 已处理条目与延后条目见 [streaming-loading.md](streaming-loading.md) 第 5 节。

- **审计范围**：`client/` 全目录、`common/` 中被 `client/` 调用的场景/配置模块，以及按任务要求补充的 `server/` 隐含假设、`ferry` 全栈结算链路与 `tools/cli.lua test guards` 注册机制（**严格只读，未修改任何仓库文件**）。
- **流式上下文约束**：全图 7 区（`01 鱼塘` … `07 火山岛`）按区切块流式加载，区间仅可通过渡船（`ferry`）通行，未到达岛屿保留常驻低模剪影；开流式后 `World` 下非常驻单位在客户端初始半径外可能暂时不存在。
- **树查询静态扫描结论**（`client/` 与 `common/` 非测试源码）：
  - `World:FindFirstChild`：**仅 1 处**（`client/main.lua:153`，已由 `tests/native/guards/scene_static_baseline_test.lua:149-161` 白名单锁定）。
  - `FindFromPath` / `WaitForChild` / `GetChildren` / `GetDescendants` / `wait_for_child`：**0 处命中**（仅测试文件 `client/test/integration/connection_sync_test.lua:53,118` 存在 UI `FindFirstChild` 替身/断言）。
  - UI 树节点 `FindFirstChild`：**4 处**（查询 EUI 控件树而非 `World` 场景单位，为保完整一并列入 1.7 节）。

## 依赖归类统计总览

| 归类 | 数量 | 定义与处置原则 | 细分说明 |
|---|---:|---|---|
| **常驻** | **10** | 必须在开局即存在，不可等待流式到达 | 静态烘焙坐标/边界/水域基准（6）、渡船码头触发与核心倒计时 HUD（3）、UI 节点创建工厂（1） |
| **判空** | **23** | 取不到时可安全跳过或稍后重试 | 场景交互气泡/表现/投掷预览/远岛玩家/首领 3D 标点与裁剪（19）+ EUI 树 `FindFirstChild`（4） |
| **等待加载** | **13** | 必须等目标区实景/角色/EUI/碰撞到达后才能继续 | 7 区抽奖机/钓鱼佬模型缓存、枪械与投掷射线碰撞、无保护建点节点、启动等待与 EUI/角色/相机就绪（13） |
| **合计** | **46** | 全量已核实调用点 | 覆盖 `zone_markers` / `ferry` / 钓点 / 岛屿战斗 / 首领 / 引擎宿主基础对象 / UI 树 |

---

## 一、客户端（及 client 调用的 common）场景与单位依赖全量审计表

### 1.1 `zone_markers` 与静态烘焙场景/水域几何（#1–#13）

| # | 文件:行号 | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 建议改法（一句） |
|---:|---|---|---:|---|---|---|
| 1 | `client/main.lua:3` | `local zone_snapshot = ZoneMarkers.resolve_baked(GameCfg)` | 是（缺失抛 `error`） | **常驻** | 7 区边界、安全点、水域与渡船锚点坐标需开局即用，且数据源为纯 Lua 烘焙表而非 `WorldUnit`。 | 将 `zone_snapshot` 明确定位为常驻基础坐标系，另行维护客户端各区实景流式就绪表 `streamed_zones`。 |
| 2 | `common/rules/zone_markers.lua:63-101, 260-330` | `ZoneMarkers.resolve_baked` -> `catalogBaked(geom or SceneGeometry, waterGeom or SceneWaterGeometry)` | 是（缺失抛 `error`） | **常驻** | 聚合 7 区 28 面 `Boundary`、62 个锚点及 189 块 `Waters`，是全区空间判定与低模剪影坐标基准。 | 保留静态烘焙表常驻只读特性，并补充按区声明的流式区块及常驻低模剪影元数据契约。 |
| 3 | `client/main.lua:83` -> `client/store/client_store/sanitize.lua:151-168` | `ClientStoreSanitize.resolve_zone(pos, zones)` 遍历 `GameCfg.Zones` 对比 `scene.Boundary` | 是（缺 `pos`/`zones` 返回 `nil`） | **常驻** | 每帧由 `LocalPlayer.Character.Position` 判定玩家所属岛区，用于驱分区流式预热与 PK/安全区切换。 | 保持 7 区 `Boundary` 判定常驻，同时在 `ClientStore` 暴露 `streamed_zones` 状态供视图订阅。 |
| 4 | `client/main.lua:143-149, 171-185, 201` | `build_anchors()` 调 `ZoneMarkers.anchor_position_of(zone_snapshot, name)` 预建 7 商店 / 7 钓鱼佬 / 5 烧烤锚点表 | 是（缺锚点不入表） | **常驻** | 在 `Task:Spawn` 内仅拷贝纯坐标结构到内存表，不访问 `World` 引擎树。 | 保留纯坐标清单常驻，但为每个条目附带 `zoneId` 以便下游气泡视图按已流式区域过滤。 |
| 5 | `client/views/interact_prompt_arbiter.lua:116-150, 236-282, 312-340` | `facility_list()` 汇集全 7 区 5 类设施并在 `nearest_candidate`/`is_exclusive` 读 `snap.AnchorPositions` | 是（校验 `snap.ready` 与 `positions[name]`） | **常驻** | 跨设施唯一提示仲裁器需在渡船码头等常驻节点处持续可用，且底层坐标来自常驻快照。 | 按设施类型与 `zoneId` 增加门控：除常驻渡船码头外，目标区未流式就绪时不得参与近距仲裁胜出。 |
| 6 | `client/views/shop.lua:50-57, 74-89` | `resolve_shop_position` (`ZoneMarkers.anchor_position_of`) 与 `ShopView.bubble_spec.items` | 是（坐标缺时 `distance_sq_xz` 返回 `nil`） | **判空** | Z2–Z7 商店仅当玩家登岛且商店区加载完成后才可交互，未加载该区前可安全跳过气泡渲染。 | 在 `ShopView.bubble_spec.items` 中先判断该商店所属区已流式就绪，未就绪直接跳过。 |
| 7 | `client/views/fisherman.lua:69-79, 149-164` | `resolve_fisherman_position` (`ZoneMarkers.anchor_position_of`) 与 `FishermanView.bubble_spec.items` | 是（坐标缺时跳过） | **判空** | 各岛钓鱼佬交互气泡仅面向本地已加载岛屿提供服务，远岛未就绪时跳过不会影响核心流程。 | 气泡检索与 `watch_fisherman_range` 在目标岛未流式完成前跳过挂载与自动重开。 |
| 8 | `client/views/grill.lua:40-62, 364-368, 380-397` | `in_any_grill_range` (`ZoneMarkers.anchor_position_of(snap, point.AnchorName)`) 与 `GrillView.bubble_spec.items` | 部分（`in_any_grill_range` 在无坐标可查时 `return not checked` 返回 `true`） | **判空** | 烧烤点仅存在于 Z3–Z7，属分区功能设施，未入该岛流式半径前可安全跳过。 | 在 `GrillView.bubble_spec.items` 与 `in_any_grill_range` 加入所在区流式就绪过滤，未加载区直接判为不在交互内。 |
| 9 | `client/host/host_adapter.lua:341-347` | `find_lottery_anchor(name)` 读 `ZoneMarkers.anchor_position_of(state.zone_snapshot, name)` | 是（返回 `pos and ... or nil`） | **判空** | 抽奖机按岛屿分布（Z1–Z7），仅在对应岛区流式存在时需要定位。 | 在 `find_lottery_anchor` 返回坐标前校验该锚点所属区已流式就绪，否则返回 `nil`。 |
| 10 | `client/views/lottery/interaction.lua:97-108, 123` | `mount_bubbles()` 在启动期遍历 `GameCfg.Lottery.machine_anchors(snap)` 为 Z1–Z7 全部挂载 `create_bubble` | 部分（缺锚点跳过，但未检目标岛是否流式加载即全量建节点） | **等待加载** | 开流式后启动阶段立即对未加载的 Z2–Z7 抽奖机调用 3D 场景预设创建，造成剪影岛挂接冗余场景节点且后续不再随流式抵达重挂。 | 改为订阅玩家进入已流式就绪区信号按区懒创建本岛抽奖机气泡，离开卸载区时随作用域清理。 |
| 11 | `client/host/host_adapter.lua:348-356` | `create_lottery_scene_node`: `eui:CreateSceneUIByPrefabKeyAtPosition(preset, Vector3.New(...))` | 是（`if not eui or not pos then return nil end`） | **判空** | 按给定世界坐标与预设键创建 3D EUI 抽奖气泡，EUI 未就绪时可安全返回 `nil` 并被 `LotteryBehavior.create_scene` (`pcall`) 吸收。 | 补充当前坐标所在区流式就绪守卫并保留 `nil` 回退，由按区重挂载事件驱动重试。 |
| 12 | `client/views/main_hud_item_bar_aim.lua:61-72, 144-147` | `water_zone_at(res.x, res.z, services and services.zone_snapshot)` 查烘焙 `Waters` 并写入 `res.y = zone.SurfaceY` | 是（`waters` 兜底 `{}`） | **常驻** | 钓点水域（189 块）与投掷水花落点高度均依赖烘焙 `Waters` 矩形计算，海面/岸边判定必须开局及全时常驻可用。 | 维持 `Waters` 几何表常驻，但在客户端生成投掷落点指示时校验落点所在岛区已在本地流式加载。 |
| 13 | `common/rules/npc_dialogue.lua:67-74, 92-103` | `has_grill(zone_id, zone_snapshot)` 读 `GameCfg.zone_scene` / `GameCfg.Grill.Points` 生成 NPC 对话文案 | 是（缺区返回 `nil`） | **常驻** | 纯静态配置规则与文案拼装，不读取任何 `World` 运行时实例。 | 保持现状作为常驻纯数据规则调用。 |

### 1.2 `ferry`（渡船与码头触发/节点，#14–#17）

| # | 文件:行号 | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 建议改法（一句） |
|---:|---|---|---:|---|---|---|
| 14 | `client/views/ferry.lua:180-198, 212-229` | `anchor_of(point.AnchorName, snap)` 遍历 6 条航线共 12 个码头触发点（`Z1_FerryOut`..`Z6_FerryOut`、`Z2_FerryReturn`..`Z7_FerryReturn`） | 是（`center == nil` 返回 `nil`） | **常驻** | 渡船码头是 7 区之间唯一通道，对应码头触发区与锚点必须划为常驻或最高优先级到达。 | 保持码头锚点常驻，并在 `legs_spec.items` 中按玩家当前 `zone_id` 直接过滤无关远端航线。 |
| 15 | `client/views/ferry.lua:238-243` | `parent = create_at(position, "FerryLeg:" .. key); ctx.own_node(scope, parent)` | **否**（未套 `pcall`，仅查 `type(create_at) == "function"`） | **等待加载** | 直接调用 `host_adapter.create_scene_node_at`（在 EUI 未就绪时抛 `error`），一旦异步初始化未完成会直接打断渡船上船按钮挂载。 | 改用带 `pcall` 的 `Primitives.scene_node_at` 并在 `parent == nil` 时通过 EUI 就绪信号触发重挂而非直接创建裸按钮。 |
| 16 | `client/host/host_adapter.lua:328-334` | `create_scene_node_at`: `if not eui then error("场景节点创建时 EUI 未就绪", 2) end; local node = eui:CreateSceneNodeAtPosition(position); node.Name = name` | **否**（缺 `eui` 主动 `error`，且写 `node.Name` 未包 `pcall`） | **等待加载** | EUI 就绪前直接抛异常，流式异步进图阶段极易触发未捕获错误导致整棵 dock 失效。 | 将缺 `eui` 时的 `error` 改为返回 `nil` 并对 `node.Name` 走 `EngineRead.write_field`，同时暴露 `eui_ready` 信号供上层重试。 |
| 17 | `client/views/ferry.lua:147-168`（含 `client/views/survival_overlay.lua:111`） | `FerryView.mount` 监听 `S2C.FerryState` 并渲染 `FerryCountdownBg`；`SurvivalOverlay` 读 `FerryView.is_countdown_active` 避让 | 是（`resolution == nil` 返回） | **常驻** | 渡船发船倒计时与中断退票通知依赖服务端事件驱动，跨区期间需全程常驻防止 UI 丢失或重叠。 | 保留常驻并在新增“目的地流式加载中”阶段时与倒计时/传送完成态衔接展示提示。 |

### 1.3 钓点与钓鱼表现（`Waters` / `BaitSpots` / `CastSourceView`，#18–#20）

| # | 文件:行号 | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 建议改法（一句） |
|---:|---|---|---:|---|---|---|
| 18 | `client/views/cast_source.lua:11-20, 118-134` | `world:CreateUnit("WorldUnit", unit_props)` 与 `world:CreateUnit("LinkEffectUnit", ...)`（礁石岛上钩鱼预览体与钓线） | 是（`pcall` 包裹，失败回退并清 `self.current = nil`） | **判空** | Z6 礁石岛专属钓点上钩纯客户端表现，资源/分块暂未就绪时跳过不会阻断服务端钓鱼流程。 | 在 `CastSourceBehavior.sync` 前增加 `reefIsland` 流式已就绪检查并保留现有 `pcall` 判空兜底。 |
| 19 | `client/views/cast_source.lua:163-201` | `EngineRead.write_field(self.body, "Position", p)` / `write_line(self.line, ...)` / `EngineRead.destroy_unit` | 是（`EngineRead` 全套 `pcall`，写失败自动 `self:clear()`） | **判空** | 逐帧将上钩预览模型向本地角色位置插值；跨区或角色销毁期间可安全销毁预览单位。 | 保持逐帧 `EngineRead` 判空保护，并在玩家离开 `reefIsland` 流式区时立即 `clear()`。 |
| 20 | `client/views/ground_loot.lua:89-95, 162-168, 244` | `ViewUtil.create_anchor_scene_node` 与 `sync_anchor_position` 同步近身 `BaitSpots` 钓饵点与地面掉落物 | 是（`node == nil` 跳过，`write_field` 包裹） | **判空** | 服务端会在全 7 区刷新 `BaitSpots` 并在全图广播 `S2C.LootState`，远端未加载岛屿的钓饵点气泡可安全忽略。 | 在 `GroundLootView.bubble_spec.items` 按当前所在已流式区裁剪 `row.zoneId`，屏蔽跨区/未加载区物品计算。 |

### 1.4 岛屿战斗（射线瞄准、投掷物落点、互救与小队世界位置，#21–#27）

| # | 文件:行号 | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 建议改法（一句） |
|---:|---|---|---:|---|---|---|
| 21 | `client/host/weapon_aim.lua:48-79` | `converge_tps_dir`: `physics:Raycast(make_vec3(cpos...), make_vec3(dir * ray_len), params)` | 是（`pcall` 包裹，无命中时延射线延伸 `ray_len`） | **等待加载** | 枪械 TPS 视差收敛依赖目标区地形与掩体碰撞；开流式后未加载完毕的区域会射线穿透并打偏，导致客户端与服务端全场景射线判定严重分叉。 | 在开火/切换至战斗岛时要求本区碰撞流式就绪，并对远方低模剪影保留粗包围盒遮挡以防射线无限穿透。 |
| 22 | `client/host/weapon_aim.lua:143-169, 233-250` | `resolve_aim_target` -> `raycast_target`: `camera:ScreenPointToRay` + `physics:Raycast` | 是（`pcall` 包裹，无命中时回退至水平面 `y = ground_y`） | **等待加载** | 爆炸物拖动瞄准依赖岛屿地表物理网格；目标地形未流式加载时射线 miss 会降级到玩家脚底高度，落点显示失真。 | 在当前所在岛区地形流式就绪后再开放投掷物理射线选点，未加载区禁止远距离落点探测。 |
| 23 | `client/host/weapon_aim.lua:257-284` | `resolve_fallback_throw_target`: `ViewportPointToRay(0.5,0.5)` + `raycast_target` + `character.Rotation:GetForward()` | 是（多层 `pcall` 回退到角色水平朝向 `range` 处） | **判空** | 快捷投掷的兜底方向估算；即便部分相机/物理探测不可用仍可按角色朝向安全降级。 | 保持现状多层判空兜底，与 #22 共用所在区地形就绪门控以提升落点精度。 |
| 24 | `client/views/main_hud_item_bar_aim.lua:281-310` | `Primitives.scene_node_at(ps, self.ctx, pos, "ThrowLandingIndicator")` | 是（内部 `pcall`，外层判断 `if indicator ~= nil`） | **判空** | 投掷瞄准 3D 红圈纯辅助预览表现，场景节点创建失败时直接跳过不影响实际投掷上行。 | 保持 `indicator ~= nil` 判空并在当前区未流式加载完成时屏蔽瞄准指示器挂载。 |
| 25 | `client/views/attack.lua:76-90`（调 `client/host/host_adapter.lua:294-299`） | `services.aim_direction()` -> `WeaponAim:attack_payload()` | 是（`pcall` 包裹，缺失时不上报 `aim` 字段） | **判空** | 单次点击攻击读取瞄准方向，取不到时服务端按角色朝向兜底。 | 保持 `pcall` 判空并在战斗区流式未就绪时提示等待区域加载完成。 |
| 26 | `client/main.lua:126` & `client/views/rescue.lua:54-95, 165-170` | `Players:GetPlayers()` + `RescueView.read_player_position` + `ViewUtil.create_anchor_scene_node` | 是（`EngineRead` 判空，`Controls.button` 套 `pcall`） | **判空** | 流式模式下远岛玩家 `Character` 可能尚未复制或无坐标，读取不到即可安全忽略救援气泡。 | 保持 `read_player_position` 判空过滤，跳过所有位于未流式加载区或缺少角色的玩家。 |
| 27 | `client/views/squad.lua:319-348, 418-435` | `get_players()` + `read_player_position` + `create_anchor_scene_node` + `sync_invite_node_positions` | 是（`EngineRead` 判空，`Controls.button` 套 `pcall`） | **判空** | 同上，异岛玩家的 `Character` 在本地无实体时可直接跳过近距组队邀请气泡。 | 保持判空过滤，必要时借助 `player` 所属区信息预筛选同区候选。 |

### 1.5 首领、钓鱼佬模型与 3D 场景 EUI 共用底座（#28–#34）

| # | 文件:行号 | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 建议改法（一句） |
|---:|---|---|---:|---|---|---|
| 28 | `client/main.lua:151-160` | `find_fisherman_model(npc)`: `World:FindFirstChild(npc.ModelName, true)` + `target.Scale` | 是（两段均套 `pcall` 与判空） | **等待加载** | **全客户端唯一保留的 `World:FindFirstChild`**（受守卫测试约束）；开流式后非当前区的 `Z2_FishermanModel`..`Z7_FishermanModel` 在初始半径外必定暂时查不到。 | 取消开局全局扫描，改为进入已流式就绪的岛区时按当前区 `ModelName` 异步/事件式查找并校验存活。 |
| 29 | `client/main.lua:162-169, 237-242` & `client/views/fisherman.lua:429-461` | 启动期 `build_fisherman_models()` 缓存 `models[1..7]`；`FishermanPresentation` 仅在 `InteractResult.ok` 时补查 `resolve_model` 并写 `model.unit.Scale` | 是（`L450`/`L458` 带 `pcall`，出错置 `models[index] = nil`） | **等待加载** | 启动期一次性缓存导致 Z2–Z7 模型长期为空，且直到玩家喂食成功一次后才尝试懒补查；往返切区卸/重载模型后还会触发一次写缩放报错才清缓存。 | 将模型查找绑定到 `store.zone_id` 与区流式完成信号上，切出原岛立即释放 `models[index]`，进岛即刷新引用。 |
| 30 | `client/views/fish_combat.lua:183-196, 229-231, 287-288, 308-311` | `create_world_label` -> `Primitives.scene_node_at(scope, ctx, pos, ...)`（`scene` 为空时降级为 2D 屏底中 `res.x/2, res.y-108`） | 部分（`scene == nil` 仍挂载无 `parent` 的 2D 标签！） | **判空** | 当 3D 场景节点在远端/未流式岛或 EUI 未就绪时返回 `nil`，现代码会**错误地把世界空间红圈预警/弱点贴到屏幕正中央**。 | 当首领所在区未在客户端流式就绪或 `scene == nil` 时直接放弃生成世界字牌，移除跨区无父节点 2D 回退。 |
| 31 | `client/views/fish_combat.lua:198-216, 249, 289-290` | `create_dot_pool` -> `Primitives.scene_node_at(ps, ctx, pos, "Scene_" .. name)` | 是（`if scene then ... end`） | **判空** | 预警圈边界与弱点扇形圆弧点池属纯 3D 世界标点表现，创建不到可安全跳过。 | 配合 #32 在进入本点池前直接剔除非当前流式区首领预警，避免无意义尝试创建。 |
| 32 | `client/views/fish_combat.lua:93-95, 335-363` | `collect_warnings` / `rows_of` 全量遍历 `store.world_warnings` 与 `combat.list` | 是（纯表判空与坐标校验） | **判空** | 服务端全图下发活鱼/首领战斗数据，流式分岛后若客户端不按区过滤会把跨海首领的战斗预警挂载到场景中。 | 根据玩家当前所在区与已流式就绪区对 `collect_warnings`（及按需对 `bar_spec`）做空间/区域裁剪。 |
| 33 | `client/host/host_adapter.lua:336-340` & `client/views/view_util.lua:129-140` | `create_anchor_scene_node` 调 `eui:CreateSceneNodeAtPosition(...)`；`ViewUtil.create_anchor_scene_node` 未套 `pcall` 且无视返回 `nil` | 部分（`host_adapter` 判 `eui and center` 返回 `nil`；`ViewUtil` 未 `pcall` 且 `node == nil` 仍被当作 `parent` 传给按钮） | **等待加载** | 全图所有动态交互气泡共用入口；在 EUI 尚未就绪期间返回 `nil` 会导致调用方把 3D 气泡按钮画在屏幕 2D 原点，若注入会抛错函数则直接崩溃。 | 给 `ViewUtil.create_anchor_scene_node` 加 `pcall`，并在 `node == nil` 时中止子按钮挂载、等待 EUI/区域就绪重挂。 |
| 34 | `client/ui/primitives.lua:328-358` | `Primitives.scene_node_at` (`pcall(create_fn, ...)`) 与 `update_world_node` (`safe_write`) | 是（全程 `pcall` / `safe_write`） | **判空** | 统一 World 3D EUI 节点包装器，失败返回 `nil` 供上层跳过，更新节点已隔离异常。 | 保持现有 `pcall` 判空保护，但调用方不得在返 `nil` 时退化为屏幕常驻按钮（见 #30）。 |

### 1.6 引擎宿主基础对象（`World:CreateUnit`、启动门控、EUI 管理器、相机、本地角色，#35–#42）

| # | 文件:行号 | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 建议改法（一句） |
|---:|---|---|---:|---|---|---|
| 35 | `client/main.lua:204` | `create_node = function(kind, props) return World:CreateUnit(kind, props) end` | **否**（工厂函数裸调，依赖下游包裹） | **常驻** | `RootView` 构建基础 UI 树（`EUIImage`/`EUILabel` 等）统一工厂，开局即需通过 `World:CreateUnit` 建立 HUD 容器。 | 保留为常驻 UI 构造工厂（内部补充 `pcall` 防护与错误日志），严禁借此路径在未流式区建 `WorldUnit` 实体。 |
| 36 | `client/main.lua:187-197` | `Task:Spawn` 循环 `while not ui_root and waited < 30 do ... ui_root = GameUI:get_ui_root() end` | 是（30s 超时打印并退出） | **等待加载** | 启动脚本仅等待 EUI 根节点就绪便立刻挂载全 7 区交互视图与气泡，不等待本地角色生成或起始 `01 鱼塘` 流式区块加载完成。 | 在起始区域/角色就绪事件到来后再挂载世界空间场景 UI，或由视图层分阶段响应区流式就绪。 |
| 37 | `client/host/game_ui.lua:5-16` | `get_eui_manager`: `if not lp then return nil end; return lp.PlayerGui.EuiManager` | 部分（判了 `lp`，**未判 `lp.PlayerGui` 是否为 `nil`**） | **等待加载** | 玩家刚连入/重连或异步实例化 UI 期间 `lp` 已存在但 `PlayerGui` 尚空时会直接报错崩溃，使 `Task:Spawn` 启动门控中断。 | 补全 `lp.PlayerGui` 判空或改用 `EngineRead.read_field` 链式安全读取。 |
| 38 | `client/host/host_adapter.lua:163-172` & `client/views/view_util.lua:53-65` | `get_eui_manager` / `read_host_resolution_raw` 链式读取 `Players.LocalPlayer.PlayerGui.EuiManager` | 是（`and` 短路 / `EngineRead.read_field`） | **等待加载** | 视口分辨率与所有 3D 气泡节点都依赖 `EuiManager` 到达后才能正确初始化和投影坐标。 | 保留安全判空读取，并在 `EuiManager` 首次可用时发出信号以补建之前被跳过的常驻/当区 3D 气泡。 |
| 39 | `client/main.lua:52-64` & `client/host/host_adapter.lua:74-80, 290-293` & `client/views/cast_source.lua:65-75` | 读取 `Players.LocalPlayer`、`Character`、`Character.Position` | 是（走 `EngineRead` 或 `and` 短路） | **等待加载** | 本地角色是流式加载原点与位置/交互距离计算基准；进图与渡船重生瞬间角色可能未到达，需等到达后刷新所在区。 | 保持无阻塞判空读取，并将“本地角色到达 + 所在区碰撞就绪”合成为前端流式就绪前提。 |
| 40 | `client/host/host_adapter.lua:64-69` & `client/views/camera_zoom.lua:57-75, 87-113` | 读 `CameraService.MainCamera`、比对 `camera.TrackingUnit ~= character`、读写 `camera.Distance` | 是（`EngineRead` 与 `pcall` + `nil` 检查） | **等待加载** | 视距同步要求 `MainCamera` 和 `Character` 均已加载且镜头完成绑定后才能读取/修改 `Distance`。 | 保持 `TrackingUnit` 与 `nil` 防护，并在跨岛渡船传送切换状态时重置并重同步镜头距离。 |
| 41 | `client/host/weapon_aim.lua:173-216` | `read_live_camera_pose`、`read_viewport_size`、`read_eui_size` 读 `LiveCamera/MainCamera` 与 `WorldToScreenPoint` | 是（`pcall` + 有限数校验） | **判空** | 每帧将屏幕触点转为 3D 射线，黑屏过场或单帧相机姿态缺值时安全返回 `nil` 跳过本次瞄准即可。 | 保持现有 `pcall` 与有限数值校验回退逻辑。 |
| 42 | `client/host/game_ui.lua:46-56` | `eui:CreateSceneUIByPrefabKeyAttachUnit(prefabKey, attachUnit, ...)` | 部分（只判 `if not eui`，未校验 `attachUnit` 与 `pcall`） | **判空** | 遗留工具接口（当前非测试代码无调用点）；若将来对流式动态单位挂接预设，单位销毁/未到达时需可安全跳过。 | 补充 `attachUnit ~= nil`、未销毁校验与 `pcall` 包裹，若无使用计划建议移除。 |

### 1.7 附录：EUI 树内 `FindFirstChild` 调用（#43–#46，非 `World` 场景查询）

> 说明：以下 4 处仅查询本地已自建或官方预设的 UI 控件树，**不访问 `World` 场景空间**，按 `判空` 计入总表以保证静态扫描 100% 无遗漏。

| # | 文件:行号 | 调用代码片段 | 当前是否已判空 | 归类 | 归类理由 | 建议改法（一句） |
|---:|---|---|---:|---|---|---|
| 43 | `client/views/root.lua:147-152` | `root_node:FindFirstChild(name, false)` | 是（查函数存在 + `pcall`） | **判空** | 隐藏编辑态遗留预设 UI 屏幕，缺省无影响。 | 保持现状即可。 |
| 44 | `client/views/squad.lua:231` | `local panel = ctx.root_node:FindFirstChild("SquadHud", true) or ctx.root_node` | **否**（未判 `ctx.root_node` 与方法存在，无 `pcall`） | **判空** | 在 EUI 树查找 `SquadHud` 面板容器，若容器缺方法或节点未生成会直接报错，但可安全回退 `ctx.root_node`。 | 补全 `ctx.root_node` 判空、`type(...FindFirstChild) == "function"` 检查与 `pcall` 包裹。 |
| 45 | `client/ui/controls.lua:96-102` | `button.FindFirstChild and button:FindFirstChild(BUTTON_LABEL_NAME, false) or nil` | 是（查字段 + `pcall`） | **判空** | 查找按钮子文本控件并回退弱表缓存。 | 保持现状即可。 |
| 46 | `client/ui/layout.lua:230-241` | `node.FindFirstChild and node:FindFirstChild("LabelButtonText", false) or nil` | 是（查字段 + `pcall`） | **判空** | 布局变更时同步按钮内文字尺寸，不存在子标签即跳过。 | 保持现状即可。 |

---

## 二、客户端 `require` / 初始化阶段一次性缓存场景引用风险分析

开流式加载后，**初始化阶段一次性扫描或创建全 7 区对象**是最危险的模式：初始半径外（Z2–Z7）非静态单位尚未到达客户端，或后续跨岛卸载/重载会导致缓存引用失效甚至悬浮错误。

| 序号 | 缓存位置（`文件:行号`） | 缓存时机 | 缓存内容与方式 | 流式加载下的危险后果 | 建议改法 |
|---:|---|---|---|---|---|
| C1 | `client/main.lua:162-169, 237-242` -> `client/views/fisherman.lua:429-461` | HUD 挂载阶段 (`Task:Spawn`) | 调用 `build_fisherman_models()` 对全 7 区 `GameCfg.Interact.Fishermen` 逐一执行 `World:FindFirstChild(npc.ModelName, true)` 并写入 `models[1..7]`。 | **Z2–Z7 模型开局全数缓存为空**；后续仅在 `S2C.InteractResult.ok`（成功喂食一次后）触发 `resolve_model(index)` 补查；若玩家离岛卸载模型再返岛，`model.unit` 已销毁但缓存未同步失效，首帧脉冲会报错后才清空 `models[index] = nil`。 | 废弃开局全图扫描，改为订阅“进入已流式区”事件并按当前 `zone_id` 查找、离区即清缓存。 |
| C2 | `client/views/lottery/interaction.lua:97-108, 123` -> `client/host/host_adapter.lua:348-356` | HUD 根树挂载阶段 (`overlays.lottery_interaction`) | `mount_bubbles()` 一次性遍历 Z1–Z7 所有 `GameCfg.Lottery.machine_anchors(snap)` 并立即调用 `CreateSceneUIByPrefabKeyAtPosition` 生成 7 套 3D EUI 气泡。 | 在远端未流式加载或仅为低模剪影的岛屿预先生成全部 3D 抽奖机场景节点，后续切岛也不会感知实体加载节奏，且 7 组节点常驻不释放。 | 拆为按区 `dock` 或仅当 `store.zone_id` 与目标区均流式就绪时才挂载本区抽奖机气泡。 |
| C3 | `client/main.lua:3` & `common/rules/zone_markers.lua:312, 327-330` | **`require` 模块加载期**（第 3 行） | `local zone_snapshot = ZoneMarkers.resolve_baked(GameCfg)` 解析全部 7 区几何与 189 块水域并将 `snapshot.ready = true` 设为永久就绪。 | 纯坐标数据本身不会空指针，但造成**架构认知分裂**：客户端各模块默认认为“只要 `zone_snapshot.ready == true`，全 7 区场景已完备”，跳过实景到达校验。 | 把 `zone_snapshot`（烘焙坐标）与 `streamed_zones`（客户端实景已到达状态）彻底解耦。 |
| C4 | `client/main.lua:171-185, 201` & `client/views/interact_prompt_arbiter.lua:236-247` | HUD 启动与首轮仲裁 | `build_anchors()` 一次性构建全 7 区商店/钓鱼佬/烧烤静态表；`ArbiterBehavior.facility_list` 永久缓存全 7 区 5 类设施清单在 `self.cached_facilities`。 | 非当前已流式区的设施依然参与 `nearest_candidate` 竞争（虽然半径一般不跨岛，但在跨海边界或刚落地未加载完成时可能提前触发交互提示）。 | 为缓存条目增加 `zoneId` 字段，仲裁层跳过 `streamed_zones[entry.zoneId] ~= true` 的非常驻设施。 |
| C5 | `client/main.lua:187-202` | HUD 启动协程 (`Task:Spawn`) | 仅轮询 `GameUI:get_ui_root()`（最长 30s），不等待 `LocalPlayer.Character` 与初始流式区加载便直接 `RootView.mount` 挂载全图所有视图与 Dock。 | 进图初帧 `Character` 与初始区地面/实体尚在加载中时，`CameraZoom`、世界气泡及物理瞄准均已开始工作，容易在未加载空窗内误触/失败。 | 补充初始区域流式到达与本地角色就绪信号门控，区分纯 2D HUD 与依赖 3D 场景的 Dock 挂载时机。 |

---

## 三、服务端（`server/`）依赖客户端已加载场景的隐含假设

按约束条件，7 区均在服务端完整运行，客户端则按区流式加载（非当前岛仅为常驻低模剪影）。下列服务端逻辑隐含假设“客户端已经加载并渲染/碰撞就绪了目标岛场景”：

| 序号 | 模块（`文件:行号`） | 服务端行为 | 隐含的客户端场景假设 | 开流式后的具体风险 | 建议联动改动 |
|---:|---|---|---|---|---|
| S1 | `server/gameplay/shared/ferry_route.lua:83-104` (`L98-101`) & `ferry_route_travel.lua:198, 260, 309-362` | 渡船出航/返程最终调用 `character:SetPosition(Vector3.New(dest.x, dest.y, dest.z))` 将玩家瞬移至目标区 `SafeSpot`（注：出航已新增 `Preloaded` / `"waiting"` 预加载等待门控，上限 `PreloadCapSec = 10`）。 | 假设出航超时（`deadline` 后）或直接返程（`Return` 无 `Preloaded` 等待）时目标岛地面网格与物理碰撞在客户端已就绪。 | 若 `Return` 返程或出航超过 `PreloadCapSec = 10` 仍强行 `SetPosition` 瞬移且客户端目标岛尚为低模剪影无精确地面碰撞，客户端物理体会在本地下落**穿模掉海**。 | 对 `Return` 同样接入预加载等待门控；出航超时落岛或传送后叠加服务端短时定身/防坠保护，等客户端碰撞就绪后释放。 |
| S2 | `server/host/save_store.lua:150-173` (`SaveStore.restore_landing`, `L155-158`) | 玩家上线读档发现上次落点触发 `resolve_safe_spot` 修正时，在 `CharacterAdded` 立即 `SetPosition` 传送至保存区安全点（可能是 Z2–Z7）。 | 假设客户端在角色首次创建时已完成 Z2–Z7 对应岛屿流式加载。 | 客户端开局默认流式中心在初始位置或刚切到 Z2–Z7，碰撞未就绪即落位导致上线掉海/卡死。 | 服务端读档落位于 Z2–Z7 时同步下发预加载指令，配合无重力过渡态等待客户端该区流式完成。 |
| S3 | `server/gameplay/player/life/vitals.lua:214-232` (`LifeVitals.revive_to`, `L226-230`) | 玩家平台复活或重伤复苏直接触发 `controller:Reborn()`。 | 假设重生目标点附近客户端地形已加载。 | 若重生点与当前死亡位置跨流式区间距较大，客户端尚未完成重生点周边加载即恢复自由控制，可能出现短暂掉地板。 | 跨区重生沿用与渡船相同的目标区流式就绪门控。 |
| S4 | `server/gameplay/player/weapon/combat.lua:38-85` (`gun_hit`, `L69`) | 接收客户端上报的 `payload.aim`（`WeaponAim` 经过客户端 `PhysicsService:Raycast` 视差收敛后的方向），再在服务端执行全场景 `physics:Raycast`。 | 假设客户端与服务端看到的是同一套岛内掩体与地形碰撞。 | 客户端若在流式未完时打到未生成碰撞的掩体或远处的常驻低模剪影，客户端射线会“穿墙打远点”，导致服务端在近处掩体撞墙或双端命中点严重分叉。 | 在岛内战斗前锁死本区碰撞流式就绪，并对低模剪影配置统一粗略防穿透屏蔽/距离限制。 |
| S5 | `server/gameplay/player/weapon/throw.lua:31-69, 243, 264` (`resolve_landing`) | 直接信任客户端 `payload.target` 的 `x,y,z`（仅校验平面 `Range` 与烘焙 `Waters` 矩形 `SurfaceY`），陆地投掷直接使用客户端提供的 `target.y`。 | 假设客户端 `WeaponAim.resolve_aim_target` 已射线命中真实的岛屿地表高度。 | 当目标点所在区客户端地形未流式加载时，客户端射线 miss 回退到玩家脚底平面 `origin.y`，服务端照单全收把炸弹生成在半空或地底。 | 服务端对非水域陆地落点追加服务端地形/射线高度校验，或在客户端未加载目标区时拒绝投掷。 |
| S6 | `server/host/interaction_points.lua:17-40` & `server/gameplay/player/grill_rules.lua:138-167` | 交互合法性（商店/钓鱼佬/抽奖/烧烤/渡船）仅用角色坐标对比烘焙 `zone_snapshot`，不检查客户端加载态。 | 假设客户端只要坐标接近，对应实体与交互动画/UI 在客户端即已可见可操作。 | 一般有 `SafeSpot`/传送缓冲兜底，但若服务端提前放行交互会导致玩家对着空气或尚未流式完成的设施触发状态流转。 | 交互校验保持服务端坐标权威，客户端仅对已流式就绪区放开交互入口；渡船码头设为常驻不受影响。 |
| S7 | `server/gameplay/fish.lua:133-136` & `server/gameplay/fish/phases/boss.lua:130-135, 173` & `server/gameplay/shared/ground_loot.lua:98-155` | 活鱼/首领战斗预警（`S2C.GarBiteNotice`、`S2C.FishCombatState`）及全 7 区地面鱼饵/掉落（`S2C.LootState`）均**全图无差别广播**，且在服务端一次性于全 7 区生成 `WorldUnit`/`EffectUnit`。 | 假设全图动态单位/预警可由所有客户端直接接收并呈现在相应世界坐标。 | 客户端不裁剪时，`FishCombatView` 会在未流式区试图建 3D 节点，甚至当 `scene == nil` 时把远岛首领预警画在屏幕底中 `res.x/2, res.y-108`（`fish_combat.lua:186`）。 | 服务端按需按区推送或附带精确 `zoneId`，客户端视图层必须按已流式就绪区严格过滤表现与 3D 节点生成。 |
| S8 | `server/host/world_query.lua:348-386` -> `server/gameplay/player/fisherman.lua:150-157, 210` | 兑换信物或卖鱼成功后调用 `WorldQuery.play_fisherman_eat` 在服务端 `World:FindFirstChild(model_name, true)` 播吃动作并下发 `InteractResult`。 | 隐含假设客户端附近也已流式加载出同一个 `FishermanModel`，且动画复制与客户端脉冲缩放同步。 | 若客户端钓鱼佬尚未流式就绪，仅能依赖客户端后续 `InteractResult.ok` 兜底补查（见 C1）；流式切区时服务端缓存若模型从未被销毁但客户端重实例化，需注意视觉一致。 | 服务端保持独立驱动；客户端由流式区域到达事件主动同步查找模型，不依赖 `InteractResult` 被动补查。 |
| S9 | `server/gameplay/fish/phases/boss.lua:112`、`combat.lua:217`、`behaviors/shrimp.lua:82` | 直接改写 `player.Character.Position = Vector3.New(...)`（击飞/腾空压回/转陆地落点）。 | 假设受击玩家客户端当前所在地块碰撞完全就绪。 | 只要玩家战斗发生在已流式岛内通常成立；但若在渡船过渡或刚落岛未加载完成期被攻击击飞，有概率陷入未碰撞虚空。 | 保证岛屿流式加载完成前不将玩家投入战斗判定范围。 |
| 注 | `server/host/zone_scanner.lua:18-45` | 调用 `world:GetDescendants()` 与 `world:FindFirstChild(zone_name)`。 | 仅用于 `tools/export_scene_geometry.lua` **编辑态离线导出几何数据**，游戏运行时不使用，不影响流式加载。 | 无需运行时改动；后续若扩展流式导出字段可在此扩采集项。 |

---

## 四、渡船（`ferry`）全栈模块清单与扣票/退票逻辑定位

### 4.1 渡船全栈文件清单（`common/` + `client/` + `server/`）

| 端别 | 文件路径 | 核心职责与精确位置 |
|---|---|---|
| **Common 规则** | `common/rules/game_cfg/world_economy.lua` | `L97-105` 7 区首领信物兑换船票清单（`shrimpTicket`, `item147`..`item151`）；`L145-170` 6 条 `GameCfg.Ferry.Routes` 航线（`BoatRange=6`, `Radius=5`, `CountdownSec=5`, `PreloadCapSec=10`, `Return.Price={10,30,90,270,810,2430}`）；`L172-180` `Interact.Fishermen`。 |
| **Common 规则** | `common/rules/zone_markers.lua` | `L162-165` 声明 `FerryOut` / `FerryReturn` 契约；`L268-304` 解析 `Z1_FerryOut..Z6_FerryOut`、`Z2_FerryReturn..Z7_FerryReturn` 锚点及 `FerryDestinations`（两端 `SafeSpot`）。 |
| **Common 规则** | `common/rules/protocol.lua` | `L18` `C2S.FerryAction`；`L49` `S2C.FerryState`；`L66` `S2C.FerryResult`。 |
| **Common 资产/文案** | `common/cfg/fish_custom_assets.lua` & `common/rules/npc_dialogue.lua` | `fish_custom_assets.lua:39-42` (`M.Ferry` 载具模型资源)；`npc_dialogue.lua:43, 47-65` 渡船航线与票价对话规则。 |
| **Client** | `client/views/ferry.lua` | `L42-80` 失败/退票/退币文案映射与 `on_result` 通知；`L116-174` 监听 `S2C.FerryState` 与渲染发船倒计时条；`L180-257` `legs_spec` 12 个上船/返程 3D 交互气泡按钮。 |
| **Client** | `client/main.lua`、`client/host/host_adapter.lua`、`client/store/client_store.lua`、`client/store/client_store/inbound.lua` | `client/main.lua:18, 215, 269, 308` 挂载 `FerryView.spec()` 与 `legs_spec()`；`host_adapter.lua:200` 注册 `send_ferry`；`client_store.lua:18` 声明 `ferry` 状态切片；`inbound.lua:13, 17, 289` 订阅并透传 `FerryState`/`FerryResult`。 |
| **Client 协同** | `client/views/interact_prompt_arbiter.lua` & `client/views/survival_overlay.lua` | `interact_prompt_arbiter.lua:20, 30-31, 144-150` 注册最高优先级组交互提示；`survival_overlay.lua:9, 111` 监听 `FerryView.is_countdown_active` 防 UI 重叠。 |
| **Server 宿主挂载** | `server/main.lua`、`server/runtime/ports.lua`、`server/runtime/host_wiring.lua`、`server/runtime/host_lifecycle.lua`、`server/runtime/player_session.lua`、`server/gameplay/shared/shared_world.lua` | `server/main.lua:93-94`、`ports.lua:67`、`host_wiring.lua:294-300`、`host_lifecycle.lua:122` 绑定 `C2S.FerryAction -> world.ferry:handle`；`player_session.lua:404, 517` 挂载玩家进出回调 `on_player_added`/`on_player_removing`；`shared_world.lua:10, 62, 112-120` 挂载 `FerryRoute.mount`。 |
| **Server 换票入口** | `server/gameplay/player/fisherman.lua` | `L95-148, 173-229` (`FishermanBehavior.exchange`) 用各区首领信物兑换下一区船票（扣除信物并发放 `point.Ticket`）。 |
| **Server 核心航线** | `server/gameplay/shared/ferry_route.lua` | `L83-104` `teleport`；`L106-119` `settle`；`L127-152` `on_player_added`（含 `countdown`/`waiting` 状态恢复）；`L154-179` `on_player_removing`；`L186-226` `handle` 幂等与 `Preloaded` (`L189`) 分发；`L228-274` `mount` 帧循环与清理。 |
| **Server 扣票/退票核心** | `server/gameplay/shared/ferry_route_travel.lua` | 全量实现出航扣票、返程扣币、预加载等待门控 (`passengers_ready` / `mark_preloaded`, `L309-362`)、登船发船判定、统一结算与全路径自动退票/退币恢复台账。 |

### 4.2 扣票/扣币与退票/退币精确 `文件:行号` 定位

| 类别 | 发生路径 | 精确 `文件:行号` | 核心逻辑说明 |
|---|---|---|---|
| **出航扣票（Board）** | 玩家在码头发起出航请求 | `server/gameplay/shared/ferry_route_travel.lua:136-173`（核心扣票写入 `L144-150`） | `TravelBehavior.board` 内先校验航线空闲与码距，再通过 `settle(..., "ferry:board", ...)` 执行 `draft:consume_item(point.Ticket)`（`L145`）扣掉对应船票，并写入持久化恢复台账 `draft.extra.recovery.ferry`（`action = "Board", ticket = point.Ticket, state = "pending"`）。 |
| **返程扣币（Return）** | 玩家在目的区发起单人返程 | `server/gameplay/shared/ferry_route_travel.lua:175-211`（核心扣币写入 `L185-188`） | `TravelBehavior.return_back` 通过 `settle(..., "ferry:return", ...)` 执行 `draft:spend_coin(point.Price, nil, "ferry:return")`（`L186`），同步登记 `draft.extra.recovery.ferry`（`action = "Return", price = point.Price`）。 |
| **统一退票/退币原语** | `finish_travel` 结案分支 | `server/gameplay/shared/ferry_route_travel.lua:105-134`（核心回退 `L110-116`） | `TravelBehavior.finish_travel` 在 `delivered == false` 时启动 `ferry:refund` 事务：若是 `"Board"` 则 `draft:add_item(record.ticket)`（`L113`）**退票**（背包满则返回 `"full"`）；否则 `draft:add_coin(record.price, nil, "ferry:return:refund")`（`L114`）**退币**，随后清理 `recovery.ferry` 并写入幂等终态 `ferryFinal`。 |
| **退票路径 ①：开船未上船或传送失败** | 倒计时/预加载结束 `depart` 结算 | `server/gameplay/shared/ferry_route_travel.lua:240-282`（判定 `L259-265`，结案 `L265-267`） | 遍历在线玩家时，若付款者 `payer` 不在船 `BoatRange` 内（`reason = "not_aboard"`）或 `self:teleport(...)` 返回 `false`（`reason = "teleport"`），直接调用 `finish_travel(..., false, reason)` 退还船票。 |
| **退票路径 ②：缺锚点或在线服务异常取消** | 开船前预检 `cancel_flight` | `server/gameplay/shared/ferry_route_travel.lua:228-238, 244-253` | `depart` 找不到码头锚点（`"anchor"`）或读取在线玩家列表失败（`"service_error"`）时调用 `cancel_flight`，为付款者执行 `finish_travel(..., false, reason)` 退票并广播取消。 |
| **退币路径 ③：返程传送失败** | 返程即时传送分支 | `server/gameplay/shared/ferry_route_travel.lua:198-204` | `self:teleport(...)` 返回 `false` 时，立即走 `finish_travel(..., data, record, false, "teleport")` 退回返程金币。 |
| **退票/退币路径 ④：断线/离场/重入中断补偿** | `recover` + 周期轮询 + 进离场钩子 | `server/gameplay/shared/ferry_route_travel.lua:213-226, 284-305` 及 `server/gameplay/shared/ferry_route.lua:148, 154-179, 208, 222, 252-255` | 付款人断线离场时 `on_player_removing` 清掉航班并把用户加入 `recovery_watch_users`；重连入场 (`on_player_added`)、再次发起 `handle` 或定时 `update_recoveries` 检测到存档留有 `recovery.ferry` 但内存中已无对应活动航班时，以 `reason = "interrupted"` 调用 `finish_travel(..., false, "interrupted")` 自动退票/退币。 |

---

## 五、`tools/cli.lua test guards` 组织机制与新增流式守卫注册方法

### 5.1 现有 Guards 体系与调度链路

1. **CLI 路由**：`tools/cli.lua:39` 将 `test` 子命令分派给 `tools/test.lua`。
2. **车道定义**：`tools/test.lua:21-26` 注册了 `guards` 车道，本质执行 `busted --run=guards`（`fast` 与 `full` 两条主车道以及 `tools/cli.lua:49` 配置的 git `pre-commit` hook 均自动包含 `guards`）。
3. **文件发现规则（无中心注册表！）**：`.busted:22-36` 定义：
   - `_all` 设置 `pattern = "_test"`、`recursive = false`、`helper = "tests/native/helper.lua"`、`["sort-files"] = true`、`["auto-insulate"] = true`。
   - `guards = { ROOT = { "tests/native/guards" } }`。
   - 因此 **`tests/native/guards/` 顶层目录下所有以 `_test.lua` 结尾的文件**都会被 Busted 自动发现并按文件名字典序执行（子目录不会被递归扫描，如 `tests/native/guards/data/legacy_pascal_names_baseline.txt`）。
4. **现有 25 个守卫的两种组织范式**：
   - **范式 A（引擎/代码静态扫描逻辑放在 `tools/`，测试壳放在 `tests/native/guards/`）**：
     - 例如 `tools/code_guards.lua:362-379` 聚合 `M.check_pcall_baseline`、`M.check_signal_wait`、`M.check_unavailable_platform_apis` 等检查；再由 `tests/native/guards/source_guard_test.lua:873-877` 调用 `cg.self_test()` 与 `cg.run_all(".")`。
   - **范式 B（自包含 Busted 守卫文件直接放在 `tests/native/guards/`）**：
     - **与本次流式审计最直接相关的两份现存示例**：
       1. **`tests/native/guards/scene_static_baseline_test.lua:149-175`**：使用 `LuaSourceStrip.strip_comments_and_strings` 静态扫描源码，锁定 `server/host/interaction_points.lua` 与 `grill_rules.lua` 禁止再出现 `FindFirstChild(`；同时锁定 **`client/main.lua` 严禁 `wait_for_child(`，且仅允许唯一一次非阻塞 `FindFirstChild(npc.ModelName, true)`**。
       2. **`tests/native/guards/runtime_unit_ledger_guard_test.lua:1-74`**：使用 `seam.list_files` 遍历 `client/`、`common/`、`server/`（排除 `/packages/`），通过正则统计所有 `:CreateUnit(` / `.CreateUnit(`，强制每一处调用都登记在顶部 `LEDGER` 台账表（目前客户端登记了 `client/main.lua` 1 处与 `client/views/cast_source.lua` 1 处），多建或少建立即失败。

### 5.2 如何新增并注册一个“流式加载客户端守卫”

- **无需修改 `.busted`、`tools/test.lua` 或任何总控注册表**：只需遵循以下两种方式之一：
  1. **推荐（独立专职守卫 — 范式 B）**：
     - 直接新建文件 **`tests/native/guards/streaming_client_guard_test.lua`**（必须在 `tests/native/guards/` 顶层且后缀为 **`_test.lua`**）。
     - 放好后，执行 `lua tools/cli.lua test guards`（或 `test fast` / `test full`）即会自动发现并运行。
     - 可重点防线示例：
       - 禁止在 `client/`（尤其 `require`/顶层与非流式允许白名单外）新增 `World:FindFirstChild` / `FindFromPath` / `WaitForChild` / `GetChildren` / `GetDescendants`；
       - 禁止无 `pcall` 调用 `create_scene_node_at` / `create_anchor_scene_node` / `CreateSceneNodeAtPosition`（防类似 `ferry.lua:241` 与 `view_util.lua:133` 的裸调风险）；
       - 校验初始化阶段不再一次性缓存或创建跨全 7 区的动态场景实体（如全量扫描 7 个 `Fishermen` 模型或一次性生成全 7 区 3D `Lottery` 气泡）。
  2. **备选（归入现有静态守卫 — 范式 A）**：
     - 若需供其他 CLI 工具复用，可把检查函数加进 `tools/code_guards.lua` 并将其加入 `M.run_all`（`tools/code_guards.lua:364-372` 的 `checks` 表）中，由已有的 `tests/native/guards/source_guard_test.lua:873-877` 自动执行。
- **独立 Guard 最小注册骨架示例**（`tests/native/guards/streaming_client_guard_test.lua`）：

```lua
local seam = require("tools.seam")
local LuaSourceStrip = require("tests.support.lua_source_strip")

local function read_source(path)
  local h = assert(io.open(path, "rb"))
  local src = h:read("*a")
  h:close()
  return src
end

describe("streaming_client_guard", function()
  it("test_client_forbids_blocking_or_unlisted_world_queries", function()
    local allowed_world_find = { ["client/main.lua"] = 1 } -- 流式改造后可进一步收紧至事件驱动白名单
    local violations = {}
    for _, rel in ipairs(seam.list_files("client")) do
      local path = seam.normalize("client/" .. rel)
      if path:match("%.lua$") and not path:match("^client/test/") then
        local code = LuaSourceStrip.strip_comments_and_strings(read_source(path))
        if code:match("WaitForChild%s*%(") or code:match("FindFromPath%s*%(") or code:match("wait_for_child%s*%(") then
          violations[#violations + 1] = path .. " 禁止使用阻塞/路径树查询"
        end
        if code:match("World%s*:%s*FindFirstChild%s*%(") and not allowed_world_find[path] then
          violations[#violations + 1] = path .. " 出现未登记的 World:FindFirstChild"
        end
      end
    end
    assert.same({}, violations)
  end)
end)
```
