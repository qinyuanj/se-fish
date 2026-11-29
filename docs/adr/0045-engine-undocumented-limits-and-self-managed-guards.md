# 0045 引擎未公开限额、隐式标签语义与不可用平台接口的自研防线

**Status**: accepted（2026-11-28；沉淀 #323 长期工程防线，试玩探针读值待编辑器采样回填）

SE 官方手册与 `EggyAPI.lua` 对多项容量限额、事件签名标签和受限平台服务未提供公开数值或明确语义。常驻多人世界不能假设平台隐式限额足够宽裕，也不能在未发布阶段绑定仅线上可用的接口。本条 ADR 将引擎未公开数值、未公开语义与已查实不可用接口的长期工程约束统一沉淀；编辑器场景读写归 [ADR-0035](0035-editor-sdk-enumeration-broken-and-exec-bypass.md)，商城与广告超时幂等归 [ADR-0036](0036-platform-commerce-and-ads-not-verifiable-in-editor.md)，本地多窗口与 AI 试玩归 [ADR-0044](0044-editor-local-multiplayer-and-ai-playtest.md)，真实线上复核项归[生产开关台账](../acceptance/production-switches.md)。

## 一、未公开数值与自研限额防线

官方未公开以下四类服务限额常量；业务架构不读取或猜测平台隐式参数，统一在代码侧实施有界规模、聚合与降级：

1. **房间人数上限**
   - **引擎事实**：`Players` 服务无 `MaxPlayers`（`SpawnLocationUnit.Capacity` 仅描述单个出生点容纳上限）；官方手册只定性说明世界版支持多人随进随出，房间人数由地图匹配规则与平台侧决定。
   - **自研防线**：玩家状态按 `UserId` 隔离，进出房间不阻塞他人流程；8 人以上并发加入与离开的代码路径由离线多连接夹具（`tests/support/local_link.lua`、`tests/probes/local_link_runtime.lua`）及验收条款 `1-03`、`1-04`、`19-12` 守卫；真实平台房间容量归[生产开关台账](../acceptance/production-switches.md)第 7、10 项。
2. **整图动态单位上限**
   - **引擎事实**：官方仅给出单资源体积限制，未公布整图单位总数上限；`World` 虽有 `AOIType2*` 半径属性，但 `BasePart.Persistent` 存根明文标注「功能暂未启用，目前修改无任何效果」，编辑态也无法经 CLI 读取流式加载开关。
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

## 三、角色缩放与可动鱼载体的自研兜底与探针

1. **`EggyUnit:SetScale` 3 倍缩放（变大药水）**
   - 官方未承诺 `EggyUnit:SetScale(Vector3(3, 3, 3))` 会同步放大相机跟随距离、业务交互半径或挂点偏移。`common/body_scale.lua` 与 `server/world_host/attr_leaf.lua` 将角色体型钳制在 `[1, 3]` 倍，调用 `SetScale` 的同时显式投影 `CameraDistance`、`InteractRange`、`BodyScaleCapped` 属性并按比例放大各设施/拾取交互判定半径。可复跑沙盒探针脚本 `tests/probes/engine_323_runtime_probe.lua` 已就绪，具体引擎运行时读值（胶囊体尺寸、骨骼挂点偏移与客户端 `CurrentCamera` 参数）待编辑器登录恢复后在试玩态执行采样回填（见 [#323](https://github.com/qinyuanj/se-fish/issues/323)）；三倍体型在场景中的模型比例、碰撞与相机跟随可用性归条款 `2-18`，钓鱼区顶墙与水下净空归条款 `1-19` 试玩取证。
2. **`AnimatedUnit` 抓举与挂点兼容性**
   - `EggyAPI.lua` 中 `AnimatedUnit` 继承自 `WorldUnit`（具备 `Liftable`、`BodyType` 与 `OnLiftedBegin` / `OnLiftedEnd`，同样无 `Controller`），而 `EggyUnit` 直接继承 `SpaceUnit`。活鱼继续执行 [ADR-0030](0030-dual-unit-fish-carrier.md) 双单位合同（鱼本体负责模型、动作与抓举，`EggyUnit` 受击体负责血量与受击）；`tests/probes/engine_323_runtime_probe.lua` 已就绪，具体引擎运行时继承链、动态抓举属性与 `SkeletalSocketMount` 双向挂接读值待编辑器登录恢复后在试玩态执行采样回填（见 [#323](https://github.com/qinyuanj/se-fish/issues/323)），七个钓鱼区可动鱼三态表现与抓举不回归归条款 `1-17`。

## 四、已查实不可行接口（禁止接入）

1. **脚本主动拉起分享或邀请面板（旧接口已废弃）**
   - `PromptGameInvite`、`PromptLinkSharingAsync` 及其旧事件已废弃；`20261119` 版 `SocialService` 虽新增玩家自发分享后的服务端信号 `SocialService.ShareMap` 与历史分享统计查询（需配合 `IsShareStatsReady`），仍不提供脚本主动弹出系统分享面板的 API。
   - **设计方向**：九步新手任务（条款 `17-01`）不含分享；客户端不摆放无响应分享按钮，`server/platform_host.lua` 对分享请求按 `GameCfg.Platform.Share` 返回明确占位/未开放提示（条款 `17-18`、`19-13`）。后续若接入分享奖励，只能被动监听宿主菜单触发的 `SocialService.ShareMap` 信号，禁止调用任何旧拉起函数名。
2. **未发布图的 `MemoryStoreService`（`UnpublishedPlace = 102`）**
   - `Enums.MemoryStoreErrorCode.UnpublishedPlace = 102` 明文拒绝未发布作品调用。本仓持久化统一采用 `DataStoreService:GetDataStore`，单服高频状态留在 `ServerRuntime` 内存，禁止接入 `MemoryStoreService` 阻塞编辑器与未发布测试图验证。
3. **编辑器内 `TeleportService:ChangeServerAsync` 等跨服接口**
   - `ChangeServerAsync` 在编辑器环境恒返回 `false`（且已在小队中的玩家不可迁移），`ApplyIngameMatchAsync` 与 `ReserveServerAsync` 恒返回 `nil`，`TeleportAsync` 不生效。
   - **设计方向**：全图七个钓鱼区部署在同一场景内，跨钓鱼区往返统一走 `server/world_host/ferry_route.lua` 同服摆渡，禁止将核心玩法流程建立在跨服或跨图传送之上。
