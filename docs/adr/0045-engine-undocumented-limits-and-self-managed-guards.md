# 0045 引擎未公开限额、隐式标签语义与不可用平台接口的自研防线

**Status**: accepted（2026-11-29；沉淀 #323 长期工程防线，已完成编辑器试玩探针采样回填；2026-12-01 回填 PR #452 实机探针结论；2026-12-04 回填 SE `require` 缓存与脚本布局实机探针结论）

SE 官方手册与 `EggyAPI.lua` 对多项容量限额、事件签名标签和受限平台服务未提供公开数值或明确语义。常驻多人世界不能假设平台隐式限额足够宽裕，也不能在未发布阶段绑定仅线上可用的接口。本条 ADR 将引擎未公开数值、未公开语义与已查实不可用接口的长期工程约束统一沉淀；编辑器场景读写归 [ADR-0035](0035-editor-sdk-enumeration-broken-and-exec-bypass.md)，商城与广告超时幂等归 [ADR-0036](0036-platform-commerce-and-ads-not-verifiable-in-editor.md)，本地多窗口与 AI 试玩归 [ADR-0044](0044-editor-local-multiplayer-and-ai-playtest.md)，真实线上复核项归[生产开关台账](../acceptance/production-switches.md)。

## 一、未公开数值与自研限额防线

官方未公开以下四类服务限额常量；业务架构不读取或猜测平台隐式参数，统一在代码侧实施有界规模、聚合与降级：

1. **房间人数上限**
   - **引擎事实**：编辑器试玩服务端探针核实 `Players.MaxPlayers`、`Players.MaxPlayersInternal`、`Players.PreferredPlayers`、`World.MaxPlayers`、`game.MaxPlayers` 均为 `nil`（`SpawnLocationUnit.Capacity` 仅描述单个出生点容纳上限）；官方手册只定性说明世界版支持多人随进随出，房间人数由地图匹配规则与平台侧决定。
   - **自研防线**：玩家状态按 `UserId` 隔离，进出房间不阻塞他人流程；8 人以上并发加入与离开的代码路径由离线多连接夹具（`tests/support/local_link.lua`、`tests/probes/local_link_runtime.lua`）及验收条款 `1-03`、`1-04`、`19-12` 守卫；真实平台房间容量归[生产开关台账](../acceptance/production-switches.md)第 7、10 项。
2. **整图动态单位上限**
   - **引擎事实**：官方仅给出单资源体积限制，未公布整图动态单位总数上限（编辑态右下角状态栏显示静态预算如 `当前1001个组件 | 额外文件 0.0/10000.0`，不代表运行期动态单位上限）；`World` 虽有 `AOIType2*` 半径属性，但 `BasePart.Persistent` 存根明文标注「功能暂未启用，目前修改无任何效果」，编辑态也无法经 CLI 读取流式加载开关。
   - **自研防线**：常驻世界禁止无界增长。编辑态静态合并基线由 `tests/native/guards/scene_static_baseline_test.lua` 锁定；运行期所有 `CreateUnit` 调用点由 `tests/native/guards/runtime_unit_ledger_guard_test.lua` 定额守卫；地面物品在 `server/world_host/ground_loot.lua` 按钓鱼区实施上限回收（`GameCfg.Loot.PerZoneCap = 200`，超限时最早条目闪烁 `FlashBeforeRecycleSec = 30` 秒后销毁退登记）；活鱼在 `server/world_host/fish_tree.lua` 限制逃脱并发（`PerPlayerEscapeCap = 1`、`GlobalEscapePerPlayer = 2`），并在 Spoke 作用域 `on_cleanup` 中显式调用 `FishCarrier:despawn` 对称销毁（[ADR-0032](0032-spoke-native-lifecycle-architecture.md)）。
3. **DataStore 单值上限与四层限流速率**
   - **引擎事实**：`Enums.DataStoreErrorCode`（`EggyAPI.lua`）定义了 `ValueTooLarge = 123` 以及单局队列（`301–304`）、单键（`305–306`、`353`）、单服务器（`311–324`）、全服务器（`331–352`）四层限流码，但均未公布具体字节数或 QPS。
   - **自研防线**：全仓持久化均使用普通 `DataStoreService:GetDataStore`（不接 `OrderedDataStore` / `GetSortedAsync`），分两路自控预算：
     - **玩家存档**（`server/save_host.lua`）：单玩家单键精简快照，自设 `within_budget` 硬上限 `256 KB` 与最近 `64` 条操作幂等记录裁剪，经单飞队列合并写入、60 秒定时自动保存（`AutosaveSec = 60`）、有限重试（`MaxRetries = 3`、`RetryDelaySec = 1`）及 `game:BindToClose` 关服排空。
     - **全服纪录**（`server/world_host/world_records.lua`、`server/data/records_adapter.lua`）：按鱼种键 `rec:<fishId>` 存储紧凑三元组 `{ w, u, n }`，经 `FlushIntervalSec = 5` 秒写合并（仅破纪录时提交 `UpdateAsync`）、30 秒命中缓存 / 5 秒未命中缓存与单飞读合并削峰；遇到限流或超时一律降级为 `unavailable`（界面展示「未取得数据」）。已发布图下的真实限流表现归[生产开关台账](../acceptance/production-switches.md)第 7 项复核。
4. **RemoteEvent 频率与单包大小上限**
   - **引擎事实**：官方未公布频率与包体积上限；公开硬约束为异步单向传参且**不支持直接传递 `CFrame`**（须拆为 `Vector3`、`Quaternion` 或普通 table）。
   - **自研防线**：通道统一由 `common/re_util.lua` 经 `RemoteEvent.New` 创建，服务端用 `REUtil:check_recd` 按 `World:GetServerTime()` 校验每玩家每通道冷却并在 `PlayerRemoving` 清理；高频收线点击在客户端 `client/views/reel_overlay_view.lua` 用 `common/rate_limit.lua` 的 `RateLimit.new_aggregator`（`AggregateSec = 0.1` 秒）聚合成 `{ s, n, q }` 小包，服务端 `server/world_host/fishing_phase.lua` 用 `RateLimit.new_receiver`（`WindowSec = 1.0`、`MaxCount = 10` 及单调序号校验）限频。

## 二、未公开语义的工程判据

1. **API 文档 `触发：local / global` 标签不作为运行端判据**
   - 官方 API 页面在 `RemoteEvent.OnServerEvent` 等纯服务端信号旁同样打印 `触发：local`，官方未定义该标签含义（属引擎内部信号派发分类，绝非「仅客户端触发」）。
   - 订阅端归属与输入可信度一律以公开文档正文的运行端契约、`client/` 与 `server/` 目录隔离以及 `RunService:IsServer()` 显式判断为准；服务端收到 `OnServerEvent` 一律按不可信输入校验，角色与活鱼的 `Died` / `HealthChanged` 一律在服务端订阅并回读 `Controller.Health` 真值（[ADR-0030](0030-dual-unit-fish-carrier.md)）。
2. **`CommodityService:ShowGoodsPurchasePanel(player, rawGoodsId, showTime)` 的 `showTime` 参数**
   - 存根仅标注 `showTime: Float`（展示时间）、返回 void，未说明时间单位、常驻值约定或自动收起时是否有事件通知。
   - 按 [ADR-0036](0036-platform-commerce-and-ads-not-verifiable-in-editor.md)，支付在飞流程统一由服务端 `FlowTimeoutSec = 60` 超时兜底结算并释放 busy，不依赖购买面板展示时长或关闭回调；真实商品接入时在已发布地图的真实设备上核对 `showTime` 表现（归[生产开关台账](../acceptance/production-switches.md)第 1、9 项）。

3. **`BaseController` 致死 `TakeDamage` 与自动 `OnReborn`**
   - 2026-11-30 编辑器试玩（会话 `fb48b70`、`2565179`、`6b27683`）实测：致死 `TakeDamage` 可已触发 `Died` 但 `Health` 仍为 `1`；随后引擎会自动 `OnReborn`，把控制器恢复为满血、默认移速并放回出生点，即使业务 `life_phase` 仍是 `dead`。`Died` 后保留 `Health=1` 不能禁用这次自动复活，公开属性中也没有自动复活开关。
   - 最终干净 QA 会话 `c000998` 复验：死亡时玩家 `Health=0`、`WalkSpeed=0`；业务倒计时后 `phase=alive`、生命 `30`、虚弱移速 `3.5`，落点距出生点 `0.010` 米、距死亡前偏移位置 `5.990` 米，探针 `RESULT=PASS`。
   - 饿死结算由业务状态与玩家 `Health` 属性提交 `0` 血；移速投影显式订阅 `life_phase`，并监听 `OnReborn`，只要业务仍非 `alive` 就立即重新写 `WalkSpeed=0`。免费或满血复活倒计时由业务权威结算，死亡入口显式调用 `Reborn()`，重登恢复不重复调用；真实行为由 `server_life_phase_298_test.lua` 的引擎差异夹具与 QA 试玩探针共同锁定。
4. **`Controller.MaxHealth` 与 `Controller.Health` 多重赋值截断**
   - **引擎事实**（PR #452 实机探针，`play_session = 79ba672` / `ec1d349` / `dc8e407`）：Lua 单条多重赋值 `controller.MaxHealth, controller.Health = max_health, max_health` 在 SE 引擎侧会先落 `Health` 写入并按旧上限（默认 `100`）截断初始血量，导致配置血量大于 `100` 的实体实际初始血量被钳位为 `100`。
   - **自研防线**：禁止在单条多重赋值中同时写 `MaxHealth` 与 `Health`，必须拆分为两条独立顺序赋值语句（先 `controller.MaxHealth = max_health`，后 `controller.Health = max_health`，见 `server/host/fish_carrier.lua`），并由 `tests/native/guards/source_guard_test.lua` 对业务三端源码静态拦截。
5. **原地重连与断线信号（`World:GetReconnectMode = 1` / `Player.LoseClient` / `Player.OnRelay`）**
   - **实机探针读值**（SDK `9.0.315` 编辑器试玩探针，会话 `c08b409` / `f867722`）：
     - 编辑态查询 `World:GetReconnectMode()` 返回 `1`（原地重连；官方语义要求作者自行响应 `Player.OnRelay`，区别于 `0 = 回到出生点重连`）。
     - 试玩会话 `c08b409` 实测服务端在线 `Players:GetPlayers()[1]` 的 `Player.LoseClient` 与 `Player.OnRelay` 均真实存在（`type == "table"`），均支持 `:Connect()` / `:Once()` 及返回句柄 `:Disconnect()`；客户端 `Players.LocalPlayer.OnRelay` 同样存在且可 `:Connect()`。
     - 停止试玩再重启（`play stop` → `play start`，会话 `c08b409` → `f867722`）会完全销毁并重建客户端 Lua VM（`_G` 重置、`ClientSpoke.Store` 为全新表实例）；编辑器 CLI（`0.20.24`）无主动触发同局内单客户端断网、切后台或顶号（Relay）的命令，`ReconnectMode = 1` 下真机同局原地重连/顶号是否复用旧客户端 VM 属编辑器能力边界内未直接观测的真机行为。
   - **自研防线**：
     - **服务端**：`server/main.lua` 在玩家入场时安全探测并绑定 `Player.LoseClient` / `Player.OnRelay`（离场与 `BindToClose` 对称断开）；`ServerRuntime` / `PlayerSession`（`server/server_runtime.lua`、`server/runtime/player_session.lua`）在 `on_player_lose_client` 标记失联态并暂停自动存盘窗口，在 `on_player_relay` 与 `RequestItemBar`（`server/runtime/host_wiring.lua`）清除失联标记、恢复自动存盘并强制下发带单调 `seq` 的全量 `ItemBarState` 权威快照。
     - **客户端**：`client/main.lua` 与 `ClientStoreBinding`（`client/store/client_store/binding.lua`、`client/store/client_store.lua`）监听 `LocalPlayer.OnRelay`，同时兼容真机「复用旧 VM」与「重建 VM」两条路径：触发 `writer:reset_session("relay")`（重置 `connected = false`、`snapshot_seq = 0`、清理过期模态并重绘同步提示）后主动发送 `RequestItemBar` 拉取权威快照；真实断网与顶号表现归 [生产开关台账](../acceptance/production-switches.md)真机复核（代码路径由 `lose_client_sync_test.lua`、`connection_sync_test.lua` 与 `reconnect_shop_seq_test.lua` 锁守）。
6. **自定义 `require` 按字面键缓存与脚本布局边界（`foo.lua` + `foo/` 可用，`foo/init.lua` 与斜杠路径双实例化）**
   - **实机探针读值**（2026-12-04，SDK `9.0.315`、`editor-cli 0.20.24`，地图 `6aab8e60ee615830184f4963`，试玩会话 `053414e`；探针脚本测完已从仓库、宿主与地图清理还原）：
     - SE 试玩服务端沙盒不暴露 Lua 标准 `package` 表（`type(package) == "nil"`，`type(require) == "function"`），模块加载与缓存完全由引擎自定义 `require` 接管。
     - **同级同名文件与目录并存（Skynet 门面模式）全链路可用**：同时部署 `server/test/probe_layout.lua` 与 `server/test/probe_layout/sub.lua` 时，`code validate --strict --json` 通过、`code push` 无告警无覆盖；服务端 `require("server.test.probe_layout")` 返回门面表、`require("server.test.probe_layout.sub")` 返回子模块表，二者严格独立（`distinct_tables = true`）且同键重复 `require` 命中同一实例（`same_key_cached = true`）。
     - **`foo/init.lua` 目录入口与斜杠路径存在双实例化陷阱**：部署 `server/test/probe_init/init.lua` 后，引擎虽同时接受简写 `require("server.test.probe_init")`、显式 `require("server.test.probe_init.init")` 与斜杠写法 `require("server/test/probe_layout/sub")`，但**缓存按传入字符串字面量索引**——实测 `require("server.test.probe_init") == require("server.test.probe_init.init")` 返回 **`false`**，`require("server.test.probe_layout.sub") == require("server/test/probe_layout/sub")` 返回 **`false`**，会导致同一模块文件被重复执行、产生两份分裂的模块单例状态。
   - **自研防线**：写入 [CODING_STANDARDS.md「命名」](../../CODING_STANDARDS.md#命名) 与 [ADR-0034](0034-self-written-code-snake-case.md)——模块由单文件演进为多文件包时统一采用 **`foo.lua`（公共门面）+ `foo/*.lua`（私有实现）**，外部只通过唯一键 `require("...foo")` 访问；**禁止**使用 `foo/init.lua` 作为业务包入口，全仓 `require` 一律使用点分路径（禁止混用斜杠）。

## 三、角色缩放与可动鱼载体的自研兜底与探针

1. **`EggyUnit:SetScale` 3 倍缩放（变大药水）**
   - **编辑器试玩探针读值**（会话 `b23ac0d`，`tests/probes/engine_323_runtime_probe.lua`；2026-12-02 挂点缩放探针复测）：服务端对角色调用 `SetScale(Vector3.New(2, 2, 2))` / `SetScale(Vector3.New(3, 3, 3))` 后，`GetScale()` 与 `.Scale` 立即更新为 `(2.000, 2.000, 2.000)` / `(3.000, 3.000, 3.000)`，还原 `SetScale(Vector3.New(1, 1, 1))` 后精确回到 `(1.000, 1.000, 1.000)`；但 `Controller.CapsuleHeight`（恒为 `1.950`）、`Controller.CapsuleRadius`（恒为 `0.750`）、`Controller.WalkSpeed`（恒为 `7.000`）均不随原生 `SetScale` 自动缩放；角色下挂 `Attachment`（局部 `(0.000, 1.000, 1.000)`、世界 `(-617.000, 1.990, 67.997)`）与 `SkeletalSocketMount.SocketOffset` 均不随角色缩放等比放大（实测 `2x/3x` 下偏移差 `d(offset1-0)` 恒为 `1.0000m`，与 1x 一致），且角色 `SetScale` **不会继承**到挂点下子 `WorldUnit` / `AnimatedUnit` 的 `Scale`（子模型实测恒为 `1.0x`）；服务端单独维持 `3x` 期间，客户端 `World.CurrentCamera` 的 `Distance` 恒为 `13.000`（`FieldOfView = 55.000`、`Mode = 1`、`CameraType = 4`），不会随原生 `SetScale` 自动拉远。
   - **自研防线**：`common/body_scale.lua`（`scale_of`、`scale_offset`、`scale_vec`）、`server/host/attr_leaf.lua`、`common/carry_mount.lua` 与 `client/views/camera_zoom_view.lua` 将角色体型钳制在 `[1, 3]` 倍，调用 `SetScale` 的同时显式投影 `CameraDistance`、`InteractRange`、`BodyScaleCapped` 属性；全仓四大骨骼挂点消费端均接入 `BodyScale` 同步防线：
     - 手持道具挂点（`server/host/held_rod_leaf.lua`）：订阅 `player_tree.memos.body_scale`（缺省回退 `BodyScale.scale_of(character)`），创建与变大/恢复时同步缩放 `SocketOffset`（保留负分量）与手持子模型 `Scale`；
     - 头顶举鱼挂点（`server/gameplay/fish_phases/lifted.lua`）：创建 `FishMount` 与举鱼期间响应 `holder_tree.memos.body_scale` 实时同步 `SocketOffset`（不改活鱼物理与碰撞尺寸）；
     - 特殊道具挂点（`server/gameplay/player_tree/special_item.lua`）：订阅 `env.memos.body_scale` 实时按 `scale_offset`（保留 `z = -0.3` 负号）与 `scale_vec` 同步 `placeholder_mount.SocketOffset` 与 `placeholder_model.Scale`；
     - 近战挥砍挂点（`server/ability_behaviors/melee_hit.lua`）：`spawn_weapon` 按 `BodyScale.scale_of(owner)` 缩放 `ToolMount.SocketOffset` 与 `weapon_unit.Scale`（不改动 `MeleeHitBox` 判定盒）。
     三倍体型在场景中的模型比例、碰撞与相机跟随可用性归条款 `2-18`，钓鱼区顶墙与水下净空归条款 `1-19` 试玩取证。
2. **`AnimatedUnit` 抓举与挂点兼容性**
   - **编辑器试玩探针读值**（会话 `b23ac0d`，`tests/probes/engine_323_runtime_probe.lua`）：运行时新建 `AnimatedUnit`（`BodyType = 4`、`PhysicsActive = true`）实测 `IsA("AnimatedUnit") = true`、`IsA("WorldUnit") = true`、`IsA("BasePart") = true`、`IsA("SpaceUnit") = true`、`IsA("EggyUnit") = false`，`.Controller = nil`（确认无控制器，必须保留双单位架构）；`Liftable` 初始读写与 `false/true` 动态切换均生效（`liftable_toggle = true`），`OnLiftedBegin` / `OnLiftedEnd` 信号存在且可正常订阅与解绑（`signal_connect_ok = true`），`PlayAnimation` / `StopAnimation` / `GetAnimationState` 均可调用；双向挂点实测中，`AnimatedUnit` 作为子级挂入角色 `SkeletalSocketMount(SocketName = "origin", SocketOffset = (0, 1.9, 0))` 匹配成功（`set_parent_ok = true`、`parent_matched = true`），其自身下挂 `Attachment` 与 `SkeletalSocketMount` 亦创建成功；主动调用 `character.Controller:Lift(anim_fish)` 返回成功并真实触发 `OnLiftedBegin` 回调（`lift_call_ok = true`、`on_lifted_begin_fired = true`）。
   - **PR #452 放下与双单位实机探针读值**（`play_session = 79ba672` / `ec1d349` / `dc8e407`）：
     - `controller:Lift(body)` 会对被抓举 `Unit` 造成永久性的跨端 `Position` 复制锁死——即使后续脱钩并销毁 `SkeletalSocketMount`、切回 `BodyType = 4` 并调用 `Throw()` 触发 `OnLiftedEnd`，客户端视角中该 `Unit` 仍冻结在头顶高度，不再随服务端位移同步。
     - 将受击体设为鱼本体子级（`receiver.Parent = body`）会引发 `EggyUnit` AI 反向同步冲突，干扰受击体与本体的位移同步及碰撞行为。
   - **自研防线**：活鱼继续执行 [ADR-0030](0030-dual-unit-fish-carrier.md) 双单位合同（鱼本体使用 `WorldUnit` 或继承自它的 `AnimatedUnit` 承载模型、动作与抓举，`EggyUnit` 受击体负责血量与受击）。放下时不得复用被 `Lift` 污染的旧载体，须经 `FishCarrier:replace_body`（`server/host/fish_carrier.lua`）销毁旧载体并在 `World` 根节点重建干净的 `BodyType = 2` 载体（同步更新登记表、重绑受击体无碰撞对与骨骼动画）；`receiver` 必须挂在 `World` 根节点（禁止 `receiver.Parent = body`），并经 `FishCarrier:attach` / `FishCarrier:replace_body` 与 `FishTree:isolate` / `FishTree:isolate_character`（`server/gameplay/fish_tree.lua`）与本体、角色及场上其它鱼保持碰撞隔离。七个钓鱼区可动鱼三态表现与抓举不回归归条款 `1-17`。

## 四、已查实不可行接口（禁止接入）

1. **脚本主动拉起分享或邀请面板（旧接口已废弃）**
   - `PromptGameInvite`、`PromptLinkSharingAsync` 及其旧事件已废弃；`20261119` 版 `SocialService` 虽新增玩家自发分享后的服务端信号 `SocialService.ShareMap` 与历史分享统计查询（需配合 `IsShareStatsReady`），仍不提供脚本主动弹出系统分享面板的 API。
   - **设计方向**：九步新手任务（条款 `17-01`）不含分享；客户端不摆放无响应分享按钮，`server/platform_host.lua` 对分享请求按 `GameCfg.Platform.Share` 返回明确占位/未开放提示（条款 `17-18`、`19-13`）。后续若接入分享奖励，只能被动监听宿主菜单触发的 `SocialService.ShareMap` 信号，禁止调用任何旧拉起函数名。
2. **未发布图的 `MemoryStoreService`（`UnpublishedPlace = 102`）**
   - `Enums.MemoryStoreErrorCode.UnpublishedPlace = 102` 明文拒绝未发布作品调用。本仓持久化统一采用 `DataStoreService:GetDataStore`，单服高频状态留在 `ServerRuntime` 内存，禁止接入 `MemoryStoreService` 阻塞编辑器与未发布测试图验证。
3. **编辑器内 `TeleportService:ChangeServerAsync` 等跨服接口**
   - `ChangeServerAsync` 在编辑器环境恒返回 `false`（且已在小队中的玩家不可迁移），`ApplyIngameMatchAsync` 与 `ReserveServerAsync` 恒返回 `nil`，`TeleportAsync` 不生效。
   - **设计方向**：全图七个钓鱼区部署在同一场景内，跨钓鱼区往返统一走 `server/world_host/ferry_route.lua` 同服摆渡，禁止将核心玩法流程建立在跨服或跨图传送之上。
