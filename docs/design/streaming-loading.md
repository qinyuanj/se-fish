# 流式加载方案（7 个钓鱼区按区加载 + 海雾远景与摆渡动态等待）

> 状态：PR1（客户端脚本适配 + 守卫 + 摆渡动态等待）与 PR2 / Spec #486 工程收口已全部落地：
> - 场景已启用 `OnlyStreaming` 并拉开 7 个钓鱼区间距，彻底删除常驻剪影（`World/剪影` 7 组 21 子体），改用 SE 原生 `Fog`（`Lighting/海雾`，海雾群岛风）+ 外扩 6 块大洋海面（`World/区间海面`）（#491，已经地图负责人目视确认并完成保存）；
> - 客户端 4 处门控（#487 删剪影同步接口与轮询、#488 抽奖机 3D 气泡懒挂载与清理、#489 首领世界标签去 2D 回退与跨钓鱼区预警裁剪、#490 爆炸物投掷瞄准 3D 落点指示器按钓鱼区在场门控）已全部合入；
> - 经 #492 本机编辑器试玩探针实测确认 `AddPersistentPlayer` 当前引擎静默无实效，#493 按**路径 B** 结项（保留外置常驻安全落点 + 引擎原生渐进加载，不扩大常驻范围、不引入空转预加载逻辑）；
> - 后续人工实测项：移动端最低配真机压测与 `Outbound.PreloadCapSec` 最终上限标定。
>
> 实验数据见 [streaming-experiments.md](streaming-experiments.md)。证据标注：**实测**＝本仓库或本机跑出的数据；**推断**＝由官方文档或实测数据推出、未上机验证；**猜测**＝没有依据的初值。

## 1. 目标与约束

- 放大并拉开现有 7 个钓鱼区（`01 鱼塘` … `07 火山岛`），数量不变；钓鱼区之间只能通过摆渡通行，加载单元按钓鱼区切分。
- **远景方案（已弃用剪影）**：彻底删除常驻纯色几何体剪影（消除编辑态穿模与运行时色块失真，释放常驻内存与客户端周期轮询开销），改用 SE 原生 `Fog`（海雾群岛风）+ 外扩大洋海面，使本钓鱼区内部视野通透、远景与海天交界自然渐隐，远方未加载钓鱼区随流式流入从海雾中自然浮现。
- 性能预算以官方平台推荐的最低配置为准（出处见第 3 节）。
- 摆渡去程保留 5 秒倒计时底线；服务端保留动态等待上限（初值 10 秒，最终值由移动端最低配真机实验标定），到上限一律传送，慢设备依赖外置常驻安全落点防坠落并由引擎原生渐进加载补齐。扣船票、退船票幂等语义不变；客户端 `Preloaded` 上报须服务端校验。

## 2. 官方依据（逐条附原文与出处）

| 结论 | 原文 | 出处 |
| --- | --- | --- |
| 流式加载最终会把整个世界拉到客户端，收益只在进服那一刻 | “初始范围外的单位会在角色进入游戏后按客户端性能由近到远逐渐加载，最终整个服务端世界都会加载到客户端。” | [README](https://ugc.163.com/manual/se/whitepapers/streaming/README.html) |
| 开关与半径只在构建期生效 | “该字段不能运行时修改。游戏开始后读取，之后脚本赋值不产生效果” | [basics](https://ugc.163.com/manual/se/whitepapers/streaming/basics.html) |
| 默认半径 64 | “`World.StreamingMainRadius` 是 `OnlyStreaming` 模式下的流式加载半径，世界单位，默认 `64`。” | [basics](https://ugc.163.com/manual/se/whitepapers/streaming/basics.html) |
| 跑进未加载处会暂停输入 | “如果该处内容还没有加载到最低半径，当前玩家的客户端侧的游玩操作都会被暂停，直到最低半径内的内容加载完成才恢复。” | [basics](https://ugc.163.com/manual/se/whitepapers/streaming/basics.html) |
| 加载单元是整棵父子树，原子进出 | “规则只有一条：一棵树要么整体在，要么整体不在。” | [streaming-unit](https://ugc.163.com/manual/se/whitepapers/streaming/streaming-unit.html) |
| 不要造过大的树，不要远距离父子或物理约束 | “不要造一棵过大的树。树越大，一次性生成的负载越集中”；“不要给空间上相距很远的单位建父子关系或物理约束。” | [streaming-unit](https://ugc.163.com/manual/se/whitepapers/streaming/streaming-unit.html) |
| 角色突然出现的地方脚下要常驻 | “比较重要的单位，譬如出生点下面的大地板，请包裹在常驻的模型容器下”；“同类的位置还有复活点、传送落点、关卡入口” | [streaming-unit](https://ugc.163.com/manual/se/whitepapers/streaming/streaming-unit.html) |
| 常驻要克制 | “常驻会长期占用客户端内存，滥用会削弱流式加载的整体收益。” | [streaming-unit](https://ugc.163.com/manual/se/whitepapers/streaming/streaming-unit.html) |
| 客户端三类禁用写法 | “`world.A.B.C` 连续索引”；“模块加载时就缓存远处单位的引用”；“用"找不到"判断业务状态” | [script-adaptation](https://ugc.163.com/manual/se/whitepapers/streaming/script-adaptation.html) |
| 等单位用 FindFirstChild + ChildAdded | “`FindFirstChild` 和 `ChildAdded` 两步都要有：只查找会漏掉"还没到"，只监听会漏掉"已经在了"。” | [script-adaptation](https://ugc.163.com/manual/se/whitepapers/streaming/script-adaptation.html) |
| 常驻用 ModelUnit 的 ModelStreamingMode | “Persistent控制ModelUnit下所有单位在客户端初始化阶段就被加载好” | [ModelStreamingMode](https://u5-creator.s3.game.163.com/manual/se/game_api/enum/ModelStreamingMode.html) |
| `BasePart.Persistent` 无效，勿用 | “当前 Streaming 功能暂未启用，修改该字段没有任何效果。” | [BasePart](https://u5-creator.s3.game.163.com/manual/se/game_api/unit/BasePart.html) |

实时编辑器元数据（`editor-cli api get`，CLI SDK `9.0.315`）读到、静态手册未收录的成员及实测结论：

- `ModelUnit:AddPersistentPlayer(player)` / `RemovePersistentPlayer(player)`：API 文档描述为“为模型添加一个持久关联的玩家，该模型对该玩家保持加载状态”，但经 #492 本机编辑器试玩 3 组对照实测（引擎 `1.0.40` / SDK `9.0.315`，详见证据 [streaming-experiments.md](streaming-experiments.md) §5），调用返回 `ok=true` 但在运行时**静默无实效**（既无法将远处未加载钓鱼区拉入客户端，也无法阻止已加载钓鱼区随玩家离开而流出）；且 `Enums.ModelStreamingMode` 仅存在 `Default (0)`、`Atomic (1)`、`Persistent (2)`，无按玩家常驻枚举。因此 #493 按**路径 B** 结项，不引入空转预加载逻辑。
- `Unit.StreamingOut`：“AOI 流出时触发”，说明单位会被卸载，客户端不能长期持有场景单位引用。
- `World:WaitForUnit(predicate, timeout)`：协程阻塞，客户端守卫禁止使用。

官方没有“服务端查询某客户端加载进度”或“按坐标请求流入”的接口。服务端无法验证客户端是否真的加载完，第 7 节据此设计校验。

## 3. 性能预算基准（最低配置）

官方没有公开移动端 CPU/内存最低配置表。能找到的一手出处只有：

| 平台 | 官方口径 | 出处 |
| --- | --- | --- |
| iOS / iPadOS | “兼容性：设备需装有 iOS 13.0 或更高版本。”，包体 2.6 GB | [App Store](https://apps.apple.com/cn/app/%E8%9B%8B%E4%BB%94%E6%B4%BE%E5%AF%B9/id1544884479) |
| Android | 官方入驻页只列包体 1.98 GB，无芯片与运存 | [TapTap](https://www.taptap.cn/app/206776) |
| SE 编辑器（PC） | 最低 Win10 19H2、i5-8500 / R5 5600G、8G 内存、GTX 1050ti | [安装手册](https://u5-creator.s3.game.163.com/manual/se/installation.html) |

第三方汇总（非一手）给出 Android 骁龙 435 / MTK 6595、1.5 GB 内存。

预算基准（**推断**）：以 iOS 13 能装的最老机型档（A9、2 GB 内存，iPhone 6s 级）为约束机型，同时把 Android 1.5 GB 作为下限参考。官方没给面数、单位数或内存硬上限，预算按“相对当前全量加载”定义：首帧需加载的单位数和常驻占比，见第 6、8 节。真机测量工具为 `ProfileService:GetSceneProfileData`、DebugService 面数统计与运行时性能面板。

## 4. 现状盘点：按钓鱼区组件数

### 4.1 原始基线盘点（扩区与分层前，**实测**，离线）

数据来源：本机编辑器缓存快照 `editor_maps/…/unit.mm`（2026-12-08，zstd + msgpack，未加密）解码统计。全图 1723 个单位，7 个钓鱼区各是一棵根级 `Folder` 树：

| 钓鱼区 | 后代单位 | WorldUnit | PresetLink | SkinUnit | ModelUnit | 静态优化 | 装饰 | 水域 | 设施 | 摆渡 | 空气墙 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 01 鱼塘 | 325 | 159 | 140 | 16 | 2 | 158 | 252 | 33 | 20 | 4 | 8 |
| 02 虾池 | 196 | 107 | 76 | 7 | 0 | 106 | 128 | 35 | 14 | 6 | 8 |
| 03 蟹湖 | 624 | 284 | 280 | 45 | 9 | 283 | 541 | 46 | 18 | 6 | 8 |
| 04 树林岛 | 145 | 80 | 58 | 0 | 1 | 79 | 89 | 19 | 18 | 6 | 8 |
| 05 沙滩岛 | 92 | 55 | 30 | 0 | 1 | 54 | 33 | 22 | 18 | 6 | 8 |
| 06 礁石岛 | 224 | 102 | 104 | 10 | 1 | 101 | 159 | 5 | 18 | 6 | 8 |
| 07 火山岛 | 90 | 56 | 26 | 1 | 0 | 55 | 26 | 29 | 18 | 4 | 8 |

`06 礁石岛` 另有 `地块` 22 个；根级还有 5 个 `TerrainUnit`、FX、脚本与官方包引导。基线时所有单位均未设常驻，且 7 个钓鱼区紧贴共用边界墙，其中 `03 蟹湖` 装饰 541 个是最大单棵树，为首个“生成尖峰”嫌疑点。

### 4.2 当前场景流式与远景状态（**实测**，2026-12-10 编辑器）

经过扩区、流式分层与 #491 远景海雾改造，当前已保存地图状态如下：

- `World.AOIType = 2`（`OnlyStreaming`）、`World.StreamingMinRadius = 32.0` 已启用；
- 7 个钓鱼区根 `01 鱼塘` ~ `07 火山岛` 已升级为根级 `ModelUnit`（`ModelStreamingMode = 1 (Atomic)`）并拉开间距，整体外边界为 `X: [-920, +304]`、`Z: [-170, +606]`；
- 已外置 7 个常驻安全落点容器 `落点_01 鱼塘` ~ `落点_07 火山岛`（`ModelStreamingMode = 2 (Persistent)`），独立于钓鱼区根之外；
- 已彻底删除顶层 `World/剪影` 容器及其下 7 组共 21 个基础几何体子单位；
- 已在 `Lighting`（光照服务）下新增 SE 原生 `Fog`（`Lighting/海雾`，海雾群岛风）并将 `World/区间海面`（`ModelStreamingMode = 2 (Persistent)`）外扩为 6 块 `1000 × 40.5 × 1000` 无缝拼接大洋海面（详见第 6.3 节）。

## 5. 客户端依赖审计与门控收口（场景组件）

全量 46 条逐条审计（文件:行号、判空情况、归类理由与收口状态）保存在 [streaming-client-audit.md](streaming-client-audit.md)。归类口径：**常驻**＝开局即需、不能等；**判空**＝取不到可安全跳过；**等待加载**＝必须等目标钓鱼区或宿主对象到达才能继续。

| 范围 | 常驻 | 判空 | 等待加载 | 说明 |
| --- | ---: | ---: | ---: | --- |
| zone_markers 与烘焙几何 | 8 | 4 | 1 | 坐标来自 `common/cfg/scene_geometry.lua` 烘焙表，不读 `World` 树，天然常驻 |
| 摆渡 | 2 | 0 | 2 | 码头锚点是烘焙坐标；场景节点创建依赖 EUI 就绪 |
| 钓点与钓鱼表现 | 0 | 3 | 0 | 预览体全程 `pcall` 判空 |
| 钓鱼区战斗 | 0 | 5 | 2 | 枪械与投掷射线保留安全回退，3D 落点指示器按钓鱼区在场门控 |
| 首领与钓鱼佬外观 | 0 | 5 | 2 | 钓鱼佬外观是唯一按名查的场景单位 |
| 宿主基础对象与 EUI 树 | 1 | 6 | 6 | 本地角色、相机、EUI 管理器 |

### 5.1 PR1 已收口条目

| 审计条目 | 原问题 | 处理 |
| --- | --- | --- |
| #28 / #29 / C1 `client/main.lua:151-169` | 开局对 7 个钓鱼佬外观做 `World:FindFirstChild` 并缓存，流出后引用失效 | 删除开局扫描；只在喂食成功时经 `client/host/scene_presence.lua` 按需查，查不到清缓存，换了新单位就换引用 |
| 全部场景按名查询 | 查询散落各处，无法约束 | 收口到 `ScenePresence`：只在调用时查、从不缓存；`zone_loaded(zone_id)` 判断钓鱼区根是否在场 |
| #17 摆渡倒计时 | 无“等待同船乘客”阶段 | 新增 `waiting` 阶段与剩余秒数显示；在船且目的钓鱼区在场时每秒上报 `Preloaded` |
| 钓鱼区根名 | 扫描器硬编码一份、客户端无来源 | `GameCfg.Zones[*].SceneRoot` 成为唯一来源，`server/host/zone_scanner.lua` 改为从它派生 |

### 5.2 PR2 / Spec #486 客户端 4 处门控收口（均已完成）

| 工单 | 对应审计条目 | 收口实现 | 自动化回归覆盖 |
| --- | --- | --- | --- |
| **#487** | 剪影显隐同步 | 移除 `client/host/scene_presence.lua` 中的 `sync_silhouettes`、`client/host/host_adapter.lua` 透传与 `client/main.lua` 每 0.5 秒剪影轮询，消除常驻剪影查询开销 | `tests/native/guards/streaming_client_guard_test.lua`、`tests/native/client_host_adapter_new_test.lua`、`tests/native/spec/client_spoke_backbone_test.lua` |
| **#488** | #10 / C2 抽奖机 3D 气泡 | `client/views/lottery/interaction.lua` 改为按 `services.zone_loaded` 与 `bubble_dock` 懒挂载在场钓鱼区的抽奖机气泡，钓鱼区流出时自动 `drop` 并销毁 3D 节点、关闭失效弹窗 | `tests/native/lottery_local_test.lua` |
| **#489** | #30 / #31 / #32 首领标签与预警 | `client/views/fish_combat.lua` 中 `create_world_label` 在 `scene == nil` 时直接返回 `nil`（彻底去除屏幕底中 2D 错误回退）；`collect_warnings` 结合 `zone_snapshot`、`zone_loaded` 与首领归属裁剪未加载钓鱼区的招式预警、弱点边界与睡眠/眩晕提示 | `tests/native/spec/issue_489_fish_combat_streaming_test.lua`、`tests/native/gar_bite_warning_test.lua`、`tests/native/spec/client_fish_combat_309_test.lua` |
| **#490** | #24（联动 #21 / #22）爆炸物投掷落点 | 枪械与投掷物理射线保留既有安全回退不阻塞操作；`client/views/main_hud_item_bar_aim.lua` 新增 `is_landing_indicator_ready` 与 `ThrowLandingIndicatorPhase`，仅当玩家所在钓鱼区与目标落点所在钓鱼区均在场时挂载 `ThrowLandingIndicator`，未就绪或流出时隐藏清理 | `tests/native/spec/client_main_hud_item_bar_test.lua` |

守卫 `tests/native/guards/streaming_client_guard_test.lua` 持续锁定四条：客户端禁止阻塞或整树查询；`FindFirstChild` 按台账登记且场景查询仅允许在 `ScenePresence`（同时断言 `sync_silhouettes` 已移除）；禁止 `World.Xxx` 点号索引场景子节点；钓鱼区根名与场景导出扫描器一致。反例证明见实验文档 §4。

## 6. 场景分层、海雾与外扩大洋海面规范（定型方案）

### 6.1 场景树结构

```text
Lighting
└─ 海雾                        Fog（SE 原生海雾群岛风：必须挂于 Lighting 下才生效）

World
├─ 区间海面                    ModelUnit，ModelStreamingMode = Persistent
│   └─ 全局大洋_西南 / 中南 / 东南 / 西北 / 中北 / 东北（3 × 2 共 6 块 1000 × 40.5 × 1000 WaterUnit）
├─ 落点_01 鱼塘 … 落点_07 火山岛  ModelUnit，ModelStreamingMode = Persistent（共 7 个，位于钓鱼区根之外）
│   └─ 各钓鱼区安全落点地板与碰撞（Pad_Z1_Safe … Pad_Z7_Safe）
├─ 01 鱼塘 … 07 火山岛          ModelUnit，ModelStreamingMode = Atomic（名字等于 GameCfg.Zones[*].SceneRoot）
│   └─ 地形、装饰、水域、设施、摆渡、空气墙 …
└─ 全局（天空、TerrainUnit、FX、脚本、官方包引导）
```

### 6.2 哪些进常驻

| 进常驻 | 理由 |
| --- | --- |
| `落点_01 鱼塘` … `落点_07 火山岛` 的安全落点地板与碰撞 | 官方要求角色突然出现位置脚下常驻；摆渡到岸、读档修正与跨钓鱼区重返均落至安全落点 |
| `区间海面` 下的 6 块外扩大洋 `WaterUnit` | 覆盖全海域并延伸至海雾消隐区外，保证任意钓鱼区与视角下无海面矩形切边 |
| 无（其余全部保持非常驻） | 已彻底删除原常驻剪影（`World/剪影` 7 组 21 子体），不再背负常驻低模面数与轮询开销；所有钓鱼区主体保持 `Atomic` 流式加载 |

安全落点规则：

- `落点_XX` 必须放在钓鱼区根**之外**。放进钓鱼区根会让整棵钓鱼区树变成常驻，等于没开流式。
- `落点_XX` 只放地板和碰撞，不放装饰。尺寸覆盖摆渡到岸位置半径 `BoatRange + Radius`（当前 `6 + 5`）以上，**推断**取 `16 × 16` 世界单位起步。
- 常驻安全落点里不放会被脚本按名查的单位。

### 6.3 海雾与外扩大洋海面定型参数（#491 实操定型）

> 说明：以下参数已在编辑器（`map_id=6aab8e60ee615830184f4963`）完成多视角试玩验证、经地图负责人目视确认并执行保存。SE `Fog` 须挂载于 `Lighting`（光照服务）下且 `Enabled = true` 才参与渲染（挂载于 `World` 下无效），且 `AtmosphericDensity` 有效尺度为 `> 1` 浮点浓度。

**1. SE 原生 `Fog`（`Lighting/海雾`，配合 `Lighting.SkyBackground = 205` 晴朗天空）**

| 属性 | 定型值 | 作用说明 |
| --- | --- | --- |
| `Parent` | `Lighting` | 必须挂载在光照服务下才生效 |
| `Enabled` | `true` | 启用雾效 |
| `AtmosphericColor` | `RGBA(180, 218, 245, 255)` | 清透海天淡蓝，避免惨白过曝 |
| `AtmosphericBrightness` | `0.98` | 贴合晴朗天空亮度，不发灰不过曝 |
| `AtmosphericDensity` | `4.5` | 中远景浓郁海雾渐隐 |
| `AtmosphericStartDistance` | `85.0` | 保证本钓鱼区内部（水面、鱼群、设施）清澈通透 |
| `AtmosphericEndDistance` | `260.0` | 跨钓鱼区与海平线外彻底融入海雾 |
| `HeightFogColor` | `RGBA(182, 218, 244, 255)` | 浅蓝贴海薄雾 |
| `HeightFogDensity` | `0.35` | 轻度贴海雾气柔化海平线，不染白近景 |
| `HeightFogBeginHeight` | `-1.5` | 贴近海面（海面顶面 `Y = -0.35`） |
| `HeightFogEndHeight` | `12.0` | 仅覆盖贴海低空，不影响近景与晴朗蓝天 |
| `SunInscatterColor` | `RGBA(255, 244, 220, 255)` | 轻度暖阳大气散射 |
| `SunInscatterExponent` | `6.0` | 柔和散射收束 |
| `SunInscatterStartDistance` | `100.0` | 与大气雾起距协调 |
| `SunInscatterBrightness` | `0.25` | 轻度暖光点缀 |
| `SunInscatterAtmosphericBlend` | `0.45` | 与大气雾融合 |

**2. 外扩全局大洋海面（`World/区间海面`，`ModelStreamingMode = Persistent`）**

SE 引擎单体 `WaterUnit` 存在 `Scale` 上限 `1000 × 1000` 的钳位约束，无法通过单块水体覆盖全海域。定型方案采用 `3 × 2` 共 6 块 `1000 × 40.5 × 1000`（顶面统一 `Y = -0.35`）无缝拼接，并将拼接缝精准置于海峡（`Z = +250`）与钓鱼区外侧（`X = -560 / +440`），彻底消除近海水体接缝与外海矩形切边：

- **总覆盖范围**：`X: [-1560, +1440]`（宽 `3000`），`Z: [-750, +1250]`（长 `2000`）。
- **相对 7 个钓鱼区最外边界（`X: [-920, +304]`、`Z: [-170, +606]`）的外扩余量**：西侧（`07 火山岛` 外）`+640`、东侧（`04 树林岛` 外）`+1136`、南侧（`01 鱼塘`–`03 蟹湖` 南界外）`+580`、北侧（`05 沙滩岛` 北界外）`+644` 世界单位。
- **6 块子单位中心坐标**：
  - `全局大洋_西南 (-1060, -20.6, -250)`、`全局大洋_中南 (-60, -20.6, -250)`、`全局大洋_东南 (940, -20.6, -250)`；
  - `全局大洋_西北 (-1060, -20.6, 750)`、`全局大洋_中北 (-60, -20.6, 750)`、`全局大洋_东北 (940, -20.6, 750)`。

### 6.4 加载单元分组与命名约束

- 一座钓鱼区对应一棵根级 `ModelUnit` 树（`ModelStreamingMode = Atomic`）。钓鱼区根下的父子关系必须全部位于本钓鱼区范围内；禁止跨钓鱼区父子关系、焊接或物理约束。
- 钓鱼区之间保持水面间隙不小于 `StreamingMainRadius + 32`（默认半径 `64` 时间为 `96` 以上，**推断**：站在本钓鱼区边缘时，相邻钓鱼区最近点落在半径外，不会被误拉入）。
- `03 蟹湖` 装饰 541 个是最大单棵树。当前维持整棵 `Atomic` 树，若后续最低配真机实测到进入该钓鱼区时出现明显生成尖峰，再将纯装饰子树拆为根级兄弟树分批加载（`zone_loaded` 仍只看钓鱼区主树，不影响玩法）。
- 每座钓鱼区的摆渡设施、空气墙、钓点与摊位留在钓鱼区根内，随钓鱼区一起进出。
- **命名约束**：钓鱼区根名必须严格等于 `common/rules/game_cfg.lua` 中 `Zones[*].SceneRoot`。服务端扫描器与客户端在场判断均从该字段派生，门禁 `streaming_client_guard_test` 核对两者一致；钓鱼区根下不得再出现同名子节点（`FindFirstChild` 只取第一个）。

## 7. 摆渡动态等待与预加载最终口径

### 7.1 时序

```mermaid
sequenceDiagram
  participant C as 乘客客户端
  participant S as 服务端
  C->>S: Board（扣船票，幂等 operation）
  S-->>C: FerryState countdown 5 秒
  loop 每秒
    C->>C: 在船？目的钓鱼区根在场？
    C->>S: Preloaded(route_id, operation)
  end
  Note over S: 5 秒到：在船乘客都已上报 → 开船
  S-->>C: FerryState waiting（剩余=上限-已过）
  Note over S: 全员上报或到上限 → 开船（传送至目的安全落点）
  S->>S: 结算 ferry:confirm（到达记录）
```

规则（已写入 `docs/GameSpec.md` §8.2）：

- 倒计时 `Outbound.CountdownSec = 5` 是去程下限，不因上报提前。
- 5 秒到后，若在船且可出行的全部乘客（含交船票玩家与搭便船乘客）均已上报当前航班的 `Preloaded`，立即开船；否则进入 `waiting`，直到全员上报或距上船满 `Outbound.PreloadCapSec`（初值 `10` 秒），到上限一律开船。
- 慢设备到岸后依靠外置常驻安全落点防坠落，由引擎原生渐进加载补齐目的钓鱼区；官方行为是在加载到最低半径（`StreamingMinRadius = 32.0`）前暂停该客户端输入，不会掉进虚空。

### 7.2 上报不可信：服务端校验

服务端无从得知客户端真实加载进度，所以 `Preloaded` 上报仅作为“允许提前开船”的信号：

| 校验 | 实现 |
| --- | --- |
| 只认当前航班 | `payload.operation` 必须等于本航线进行中航班的 `operation` |
| 只认此刻在船的人 | 上报时按服务端坐标判定距停靠锚点 `≤ BoatRange` |
| 只认可出行的人 | 存档已就绪、未离场、未暂停 |
| 上报不碰金币与存档 | `mark_preloaded` 不走 `seq`、不写存档、不触发扣船票/退船票/搬运 |

威胁分析：

- 谎报“已加载”：只会让本人所乘航班提前开船，后果是撒谎者到岸后自己等待引擎补加载，不影响他人金币与船票。
- 拒报：最多把整船拖到上限 `10` 秒，与旧版固定倒计时相比最多多等 `5` 秒且有硬上限。
- 刷包：上报幂等（重复置同一个标记），且受动作冷却 `ActionCooldownSec` 限流。
- 上报后下船：`passengers_ready` 每帧只统计此刻在船的乘客；中途下船者既不阻塞发船也不被搬运。

### 7.3 幂等语义不变

去程扣船票（`Board`）、退船票、返程扣金币/退金币与到达记录仍走原有 `operation` + `seq` + `ferryFinal` 账本；动态等待只改变 `depart` 被调用的时刻，不新增结算路径。中途重进的乘客会收到剩余倒计时或剩余等待秒数（`on_player_added`）。

### 7.4 不开流式时的兼容行为

关闭流式时所有钓鱼区根常驻在场，客户端在倒计时阶段即刻上报 `Preloaded`，满 5 秒准时开船，体验与旧版一致。服务端开船日志 `开船 <route> 等待=X秒 <原因>` 持续为后续真机压测提供采样。

### 7.5 摆渡预加载实测结论与最终口径（路径 B，#492 / #493）

经 #492 本机 PC SE 编辑器试玩 3 组对照探针实测（引擎 `1.0.40` / SDK `9.0.315`，原始日志见 [streaming-experiments.md](streaming-experiments.md) §5）：

1. `Enums.ModelStreamingMode` 仅有 `Default (0)`、`Atomic (1)`、`Persistent (2)`，不存在按玩家常驻模式。
2. 对远处未加载钓鱼区调用 `ModelUnit:AddPersistentPlayer(player)` 虽返回 `ok=true` 无报错，但 10 秒窗口内客户端**零流入**；对当前在场钓鱼区先调用 `AddPersistentPlayer` 再传送离开，原钓鱼区仍在 `0.04s` 内正常流出。因此该接口在当前引擎版本下为**静默无实效的空操作**。
3. 正向对照传送至外置常驻安全落点后，本机 PC 客户端在 `0.10–0.15s` 内即自动完成旧钓鱼区流出与目标钓鱼区流入。

依据 Spec #486 / #492 / #493 决策，正式采用**路径 B** 收口：

- **严禁**把整座钓鱼区或大块钓鱼区子树改为常驻，保持 7 个钓鱼区根 `ModelUnit (Atomic)` 的流式内存收益；
- **不向服务端摆渡模块引入空转的 `AddPersistentPlayer` / `RemovePersistentPlayer` 预加载逻辑**；
- 保留 7 个外置常驻安全落点（`落点_01 鱼塘` ~ `落点_07 火山岛`）防坠落兜底 + 引擎原生渐进加载；
- 保留既有摆渡动态等待状态机与服务端开船日志观测点，待移动端最低配真机压测后最终标定 `Outbound.PreloadCapSec`（若未来引擎版本修复 `AddPersistentPlayer`，再按探针复验决定是否启用路径 A）。

## 8. 推荐参数与后续真机压测协议

| 参数 / 项 | 当前值 / 方案 | 证据 |
| --- | --- | --- |
| `World.AOIType` | `OnlyStreaming (2)` | **实测**（编辑态已启用，试玩探针验证生效） |
| `World.StreamingMinRadius` | `32.0` | **实测**（编辑器运行态实测读取） |
| `World.StreamingMainRadius` | `64`（引擎默认） | **推断**：钓鱼区间以摆渡通行，半径覆盖安全落点周边即可；待真机调参 |
| 钓鱼区间水面间隙 | `≥ StreamingMainRadius + 32` | **推断** |
| 远景与海面方案 | 删除剪影，改用 `Lighting/海雾`（SE 原生 `Fog`）+ 6 块外扩大洋海面 | **实测**（#491 多视角试玩视觉确认并已保存） |
| 摆渡预加载口径 | **路径 B**（外置常驻安全落点 + 引擎原生渐进加载，不调 `AddPersistentPlayer`） | **实测**（#492 三组对照探针确认） |
| 去程倒计时 | `5` 秒（底线不变） | 约束（`GameSpec.md` §8.2） |
| `Outbound.PreloadCapSec` | 初值 `10` 秒；正式值待移动端最低配真机实测标定 | 初值来自约束；真机上限待后续人工实测 |

**后续人工真机压测协议（移动端最低配真机，未完成）**：

1. 在已保存海雾与 `OnlyStreaming` 分层的版本上，分别以最低配机型（iOS 13 最老档、Android 1.5–2 GB）进服。
2. 运行客户端探针 `tests/probes/streaming_zone_ready_client.lua`（`editor-cli exec --platform client --file tests/probes/streaming_zone_ready_client.lua --json`），记录进服首帧耗时、`01 鱼塘` 加载完成秒数、Lua 堆及 `ProfileService:GetSceneProfileData` 面数/内存，同时确认海雾与 6 块海面的真机帧率与无接缝表现。
3. 摆渡 6 条航线各往返多次，记录客户端跨钓鱼区传送后目的钓鱼区原生流入耗时（P50/P95）以及服务端日志 `开船 <route> 等待=X秒 <原因>`。
4. 依据最低配真机的传送后流入耗时与玩家体验，最终标定 `Outbound.PreloadCapSec` 与是否需要拆分 `03 蟹湖` 装饰子树，并回填至 [streaming-experiments.md](streaming-experiments.md) §6。

## 9. 分期与交付状态

| 阶段 | 内容 | 状态 |
| --- | --- | --- |
| PR1 | 客户端脚本适配（`ScenePresence`、钓鱼佬外观按需查、钓鱼区根名单一来源）、摆渡动态等待与上报校验、GameSpec 与验收表同步、流式守卫及反例、客户端探针 | 已完成 |
| PR2 / Spec #486 | 场景开启 `OnlyStreaming` 并拉开 7 个钓鱼区间距；彻底删除常驻剪影、改用 `Lighting/海雾` + 6 块外扩大洋海面（#491）；客户端 4 处门控收口（#487/#488/#489/#490）；本机试玩探针验证并按路径 B 结项（#492/#493）；文档同步、术语统一与全仓回归（#494） | 已完成（#491 已目视确认并保存地图） |
| 后续真机压测 | 移动端最低配真机（iOS 13 最老档 / Android 1.5–2 GB）实测首帧、内存、原生流入 P50/P95 与 `PreloadCapSec` 最终定参 | 待人工真机实测 |
