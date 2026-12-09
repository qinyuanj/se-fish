# 流式加载方案（7 区按区加载 + 渡船预加载）

> 状态：设计已定，PR1（客户端脚本适配 + 门禁 + 渡船动态等待，不开流式）已实施；PR2（开流式 + 扩区）待人工放大岛屿后实施。
> 实验数据见 [streaming-experiments.md](streaming-experiments.md)。证据标注：**实测**＝本仓库或本机跑出的数据；**推断**＝由官方文档或实测数据推出、未上机验证；**猜测**＝没有依据的初值。

## 1. 目标与约束

- 放大现有 7 区（01 鱼塘 … 07 火山岛），区数不变；区间只能坐渡船通行，加载单元按区切。
- 其他岛保留常驻低模剪影，细节按需加载。
- 性能预算以官方平台推荐的最低配置为准（出处见第 3 节）。
- 渡船保留 5 秒倒计时底线；倒计时期间每位乘客各自预加载目的区；服务端动态等待，上限初值 10 秒、由实验确定；到上限一律传送，慢设备到岸后补加载。扣票、退票幂等语义不变；客户端“已加载”上报须服务端校验。

## 2. 官方依据（逐条附原文与出处）

| 结论 | 原文 | 出处 |
| --- | --- | --- |
| 流式加载最终会把整个世界拉到客户端，收益只在进服那一刻 | “初始范围外的单位会在角色进入游戏后按客户端性能由近到远逐渐加载，最终整个服务端世界都会加载到客户端。” | [README](https://ugc.163.com/manual/se/whitepapers/streaming/README.html) |
| 开关与半径只在构建期生效 | “该字段不能运行时修改。游戏开始后读取，之后脚本赋值不产生效果” | [basics](https://ugc.163.com/manual/se/whitepapers/streaming/basics.html) |
| 默认半径 64 | “`World.StreamingMainRadius` 是 `OnlyStreaming` 模式下的流式加载半径，世界单位，默认 `64`。” | [basics](https://ugc.163.com/manual/se/whitepapers/streaming/basics.html) |
| 跑进未加载区会暂停输入 | “如果该处内容还没有加载到最低半径，当前玩家的客户端侧的游玩操作都会被暂停，直到最低半径内的内容加载完成才恢复。” | [basics](https://ugc.163.com/manual/se/whitepapers/streaming/basics.html) |
| 加载单元是整棵父子树，原子进出 | “规则只有一条：一棵树要么整体在，要么整体不在。” | [streaming-unit](https://ugc.163.com/manual/se/whitepapers/streaming/streaming-unit.html) |
| 不要造过大的树，不要远距离父子或物理约束 | “不要造一棵过大的树。树越大，一次性生成的负载越集中”；“不要给空间上相距很远的单位建父子关系或物理约束。” | [streaming-unit](https://ugc.163.com/manual/se/whitepapers/streaming/streaming-unit.html) |
| 角色突然出现的地方脚下要常驻 | “比较重要的单位，譬如出生点下面的大地板，请包裹在常驻的模型容器下”；“同类的位置还有复活点、传送落点、关卡入口” | [streaming-unit](https://ugc.163.com/manual/se/whitepapers/streaming/streaming-unit.html) |
| 常驻要克制 | “常驻会长期占用客户端内存，滥用会削弱流式加载的整体收益。” | [streaming-unit](https://ugc.163.com/manual/se/whitepapers/streaming/streaming-unit.html) |
| 客户端三类禁用写法 | “`world.A.B.C` 连续索引”；“模块加载时就缓存远处单位的引用”；“用"找不到"判断业务状态” | [script-adaptation](https://ugc.163.com/manual/se/whitepapers/streaming/script-adaptation.html) |
| 等单位用 FindFirstChild + ChildAdded | “`FindFirstChild` 和 `ChildAdded` 两步都要有：只查找会漏掉"还没到"，只监听会漏掉"已经在了"。” | [script-adaptation](https://ugc.163.com/manual/se/whitepapers/streaming/script-adaptation.html) |
| 常驻用 ModelUnit 的 ModelStreamingMode | “Persistent控制ModelUnit下所有单位在客户端初始化阶段就被加载好” | [ModelStreamingMode](https://u5-creator.s3.game.163.com/manual/se/game_api/enum/ModelStreamingMode.html) |
| `BasePart.Persistent` 无效，勿用 | “当前 Streaming 功能暂未启用，修改该字段没有任何效果。” | [BasePart](https://u5-creator.s3.game.163.com/manual/se/game_api/unit/BasePart.html) |

只在实时编辑器元数据（`editor-cli api get`，sdk 9.0.315）读到、静态手册未收录的成员，PR2 前须上机验证：

- `ModelUnit:AddPersistentPlayer(player)` /`RemovePersistentPlayer(player)`：“为模型添加一个持久关联的玩家，该模型对该玩家保持加载状态”。这是“每位乘客各自预加载目的区”的唯一服务端抓手。
- `Unit.StreamingOut`：“AOI 流出时触发”，说明单位会被卸载，客户端不能长期持有场景单位引用。
- `World:WaitForUnit(predicate, timeout)`：协程阻塞，客户端门禁禁止使用。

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

## 4. 现状盘点：按区组件数

数据来源（**实测**，离线）：本机编辑器缓存的最新场景快照 `editor_maps/…/unit.mm`（2026-12-08，zstd + msgpack，未加密），用脚本解码统计。编辑器 CLI 导出因编辑器未登录无法执行，口径差异见实验文档。全图 1723 个单位，7 个区各是一棵根级 Folder 树，也就是今天每区已经是一个加载单元。

| 区 | 后代单位 | WorldUnit | PresetLink | SkinUnit | ModelUnit | 静态优化 | 装饰 | 水域 | 设施 | 摆渡 | 空气墙 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 01 鱼塘 | 325 | 159 | 140 | 16 | 2 | 158 | 252 | 33 | 20 | 4 | 8 |
| 02 虾池 | 196 | 107 | 76 | 7 | 0 | 106 | 128 | 35 | 14 | 6 | 8 |
| 03 蟹湖 | 624 | 284 | 280 | 45 | 9 | 283 | 541 | 46 | 18 | 6 | 8 |
| 04 树林岛 | 145 | 80 | 58 | 0 | 1 | 79 | 89 | 19 | 18 | 6 | 8 |
| 05 沙滩岛 | 92 | 55 | 30 | 0 | 1 | 54 | 33 | 22 | 18 | 6 | 8 |
| 06 礁石岛 | 224 | 102 | 104 | 10 | 1 | 101 | 159 | 5 | 18 | 6 | 8 |
| 07 火山岛 | 90 | 56 | 26 | 1 | 0 | 55 | 26 | 29 | 18 | 4 | 8 |

06 礁石岛另有 `地块` 22。根级还有 5 个 TerrainUnit、FX、脚本与官方包引导，不属于任何区。

关键事实：

- 没有任何单位设了常驻（`Persistent` 856 个 false、867 个未设）。
- 7 区在网格上紧贴、共用边界墙（南排 z −170..185：Z1 x −810..−530、Z2 −530..−275、Z3 −275 以东；北排 z 185..430：Z7、Z6、Z5、Z4 自西向东）。区中心间距 207–660。站在边界上，任何半径都会把邻区整棵树拉进来。
- 03 蟹湖装饰 541 个，是最大的一棵树，也是首个“生成尖峰”嫌疑点。

## 5. 客户端依赖审计（场景组件）

全量 46 条逐条审计（文件:行号、当前是否判空、归类理由）保存在 [streaming-client-audit.md](streaming-client-audit.md)。归类口径：**常驻**＝开局即需、不能等；**判空**＝取不到可安全跳过；**等待加载**＝必须等目标区或宿主对象到达才能继续。

| 范围 | 常驻 | 判空 | 等待加载 | 说明 |
| --- | ---: | ---: | ---: | --- |
| zone_markers 与烘焙几何 | 8 | 4 | 1 | 坐标来自 `common/cfg/scene_geometry.lua` 烘焙表，不读 World 树，天然常驻 |
| 渡船 | 2 | 0 | 2 | 码头锚点是烘焙坐标；场景节点创建依赖 EUI 就绪 |
| 钓点与钓鱼表现 | 0 | 3 | 0 | 预览体全程 pcall 判空 |
| 岛屿战斗 | 0 | 5 | 2 | 枪械与投掷射线依赖本区碰撞 |
| 首领与钓鱼佬外观 | 0 | 5 | 2 | 钓鱼佬外观是唯一按名查的场景单位 |
| 宿主基础对象与 EUI 树 | 1 | 6 | 6 | 本地角色、相机、EUI 管理器 |

PR1 已处理的条目（其余为判空或与流式无关，留档不改）：

| 审计条目 | 原问题 | 处理 |
| --- | --- | --- |
| #28/#29/C1 `client/main.lua:151-169` | 开局对 7 个钓鱼佬外观做 `World:FindFirstChild` 并缓存，流出后引用失效 | 删除开局扫描；只在喂食成功时经 `client/host/scene_presence.lua` 按需查，查不到清缓存，换了新单位就换引用 |
| 全部场景按名查询 | 查询散落各处，无法约束 | 收口到 `ScenePresence`：只在调用时查、从不缓存；`zone_loaded(zone_id)` 判断区域根是否在场 |
| #17 渡船倒计时 | 无“等待同船乘客”阶段 | 新增 `waiting` 阶段与剩余秒数显示；在船且目的区在场时每秒上报 `Preloaded` |
| 区域根名 | 扫描器硬编码一份、客户端无来源 | `GameCfg.Zones[*].SceneRoot` 成为唯一来源，`server/host/zone_scanner.lua` 改为从它派生 |

门禁 `tests/native/guards/streaming_client_guard_test.lua` 锁住三条：客户端禁止阻塞或整树查询；`FindFirstChild` 按台账登记，场景查询只能在 `ScenePresence`；禁止 `World.Xxx` 点号索引场景子节点。反例证明见实验文档 §4。

PR2 必须一起处理、PR1 不开流式时无害的条目：#10/C2 抽奖机开局为 7 区建 3D 气泡、#30 首领世界标签在 3D 节点缺失时回落到屏幕中央、#32 首领预警不按区裁剪、#21/#22 射线依赖本区碰撞。它们在开流式前没有可观察的错误，按“先能观测再修”的原则放进 PR2，用 `zone_loaded` 做门控。

## 6. 美术与搭建分层规范（PR2 扩区时照做）

### 6.1 场景树结构

```text
World
├─ 剪影            ModelUnit，ModelStreamingMode = Persistent
│   ├─ 剪影_01 鱼塘 … 剪影_07 火山岛   每区一个低模外形
├─ 落点_01 鱼塘    ModelUnit，Persistent（每区一个，共 7 个）
│   ├─ 码头地板、渡船停靠位、出生/复活/传送落点地板
├─ 01 鱼塘         Folder，区域根（名字必须等于 GameCfg.Zones[*].SceneRoot）
│   ├─ 地形、装饰、水域、设施、摆渡、空气墙 …
├─ 02 虾池 … 07 火山岛
└─ 全局（天空、FX、脚本、官方包引导）
```

### 6.2 哪些进常驻

| 进常驻 | 理由 |
| --- | --- |
| `剪影` 下的 7 个低模外形 | 约束要求其他岛常驻可见；远景只需轮廓 |
| 每区 `落点_XX` 里的码头地板与落点地板 | 官方要求出生点、复活点、传送落点脚下常驻；渡船到岸就是传送落点 |
| 无（其余全部） | 常驻长期占内存，官方明确要求克制 |

剪影预算（**推断**）：7 个剪影合计面数不超过单区完整细节面数的 10%，单位数不超过 7 × 3 个（每岛一个主体 + 最多两个附件）。这一数字是起始约束，PR2 用第 8 节的探针在最低配机型上复测后再定。

落点规则：

- `落点_XX` 必须放在区域根**之外**。放进区域根会让整棵区树变成常驻，等于没开流式。
- `落点_XX` 只放地板和碰撞，不放装饰。尺寸覆盖渡船到岸位置半径 `BoatRange + Radius`（当前 6 + 5）以上，**推断**取 16×16 世界单位起步。
- 常驻落点里不放会被脚本按名查的单位。

### 6.3 加载单元怎么分组

- 一区一棵区域根树。区域根下的父子关系必须都在本区范围内；禁止跨区父子关系、焊接、约束。
- 根级 5 个 TerrainUnit 按区拆开并挂到对应区域根下；跨区的地形不能留在根级（否则它是一棵独立的大树，跟着玩家走进走出）。
- 区与区之间留水面间隙，宽度不小于 `StreamingMainRadius + 32`。半径保持 64 时间隙至少 96（**推断**：站在本岛边缘时，邻岛最近点落在半径外，邻区整树不会被拉入）。今天各区紧贴共用边界墙，PR2 扩区时必须拉开。
- 03 蟹湖装饰 541 个是最大单棵树。先按一棵树做，探针测到进区尖峰再拆；拆出来的子树挂成区域根下的子 Folder 不改变原子性，只有拆成根级兄弟树才会分批加载。拆成根级兄弟树后，`zone_loaded` 只看主树，装饰树的到达不在就绪判断内，可接受（装饰缺失不影响玩法）。
- 每区的摆渡、空气墙、钓点设施留在区域根内，跟区一起进出。

### 6.4 命名约束

- 区域根名必须等于 `common/rules/game_cfg.lua` 中 `Zones[*].SceneRoot`。服务端扫描器和客户端就绪判断都从这个字段派生；门禁 `streaming_client_guard_test` 会核对两者一致。
- 区域根下不要再出现同名的区域根（`FindFirstChild` 只取第一个）。

## 7. 渡船动态等待

### 7.1 时序

```mermaid
sequenceDiagram
  participant C as 乘客客户端
  participant S as 服务端
  C->>S: Board（扣票，幂等 operation）
  S-->>C: FerryState countdown 5 秒
  loop 每秒
    C->>C: 在船？目的区根在场？
    C->>S: Preloaded(route_id, operation)
  end
  Note over S: 5 秒到：在船乘客都已上报 → 开船
  S-->>C: FerryState waiting（剩余=上限-已过）
  Note over S: 全员上报或到上限 → 开船（传送）
  S->>S: 结算 ferry:confirm（到达记录）
```

规则（已写入 `docs/GameSpec.md` §8.2）：

- 倒计时 `Outbound.CountdownSec = 5` 是下限，不因上报提前。
- 5 秒到后，若在船、可出行的乘客都上报过当前航班的 `Preloaded`，立即开船；否则进入 `waiting`，直到全员上报或距上船满 `Outbound.PreloadCapSec`（初值 10）秒，到上限一律开船。
- 慢设备到岸后由引擎补加载；官方行为是加载到最低半径前暂停该客户端输入，不会掉进虚空，前提是到岸落点常驻（第 6.2 节）。

### 7.2 上报不可信：服务端校验

服务端无从得知客户端真实加载进度，所以上报只被当作“允许提前开船”的信号：

| 校验 | 实现 |
| --- | --- |
| 只认当前航班 | `payload.operation` 必须等于本航线进行中航班的 `operation` |
| 只认此刻在船的人 | 上报时按服务端坐标判定距停靠锚点 ≤ `BoatRange` |
| 只认可出行的人 | 存档已就绪、未离场、未暂停 |
| 上报不碰钱和存档 | `mark_preloaded` 不走 seq、不写存档、不触发扣票/退票/搬运 |

威胁分析：

- 谎报“已加载”：只会让自己那艘船提前开，后果是撒谎者到岸后补加载（自己受损）；不影响他人钱票。
- 拒报：最多把整船拖到上限 10 秒，与旧版“固定倒计时”相比只多 5 秒，且有上限。
- 刷包：上报幂等（重复置同一个标记），且受动作冷却 `ActionCooldownSec` 限流。
- 上报后下船：`passengers_ready` 每帧只统计此刻在船的人；下船的人既不阻塞也不被搬运。

### 7.3 幂等语义不变

扣票（`Board`）、退票、到达记录仍走原有 `operation` + `seq` + `ferryFinal` 账本；动态等待只改变 `depart` 被调用的时刻，不新增结算路径。中途重进的乘客收到剩余倒计时或剩余等待秒数（`on_player_added`）。

### 7.4 PR1 不开流式时的行为

PR1 时所有区域根常驻在场，客户端在收到倒计时状态时就会上报，5 秒到即开船，玩家体验与旧版一致。服务端开船日志 `开船 <route> 等待=X秒 <原因>` 为 PR2 的上限实验提供数据。

### 7.5 PR2 的预加载抓手

PR2 开流式后，客户端判断“目的区根在场”要成立，目的区必须在倒计时期间被拉到乘客客户端。官方静态手册没有“按坐标请求流入”的接口；实时元数据里有 `ModelUnit:AddPersistentPlayer(player)`。方案（**推断**，须上机验证）：

1. 区域根从 Folder 改成 ModelUnit（`ModelStreamingMode` 保持 Atomic 默认）。
2. 倒计时开始时，服务端对每位在船乘客调用目的区根的 `AddPersistentPlayer`。
3. 到岸 + 10 秒，或航班取消、乘客下船、离场时，对应 `RemovePersistentPlayer`。必须与离场清理成对，避免长期常驻。

若上机验证该接口不生效，退路是把目的区落点附近的子树放进常驻（内存换时延），并把上限调高到实测 P95。

## 8. 推荐值与实验协议

| 参数 | 推荐值 | 证据 |
| --- | --- | --- |
| `World.AOIType` | PR1 `None`；PR2 `OnlyStreaming` | 约束 |
| `World.StreamingMainRadius` | 64（默认） | **推断**：区间以渡船通行，半径只影响本岛内的首帧加载；扩区后岛半径约 140–330，64 覆盖落点周边即可。未实测 |
| 区间水面间隙 | ≥ 半径 + 32 | **推断** |
| 常驻剪影 | 合计面数 ≤ 单区 10%，单位 ≤ 21 | **推断**，未实测 |
| 倒计时 | 5 秒（底线不变） | 约束 |
| `PreloadCapSec` | 初值 10；正式值 = max(5, 最低配机型目的区加载耗时 P95)，上限 15 | 初值来自约束；上限 15 是**猜测** |

本轮无法上机实测（原因见实验文档 §5）。上机后按以下协议取数，填入实验文档的表格：

1. 在测试副本中把 `AOIType` 设为 `OnlyStreaming`、半径分别设 48 / 64 / 96，构建。
2. 最低配机型（iOS 13 最老档、Android 1.5–2 GB）进服，跑 `tests/probes/streaming_zone_ready_client.lua`（`editor-cli exec --platform client --file tests/probes/streaming_zone_ready_client.lua --json`），记录每个区域根 `STREAMPROBE in` 的秒数和 Lua 堆。
3. 剪影开销：同一机型分别在“无剪影”“有剪影 Persistent”两种构建下记录进服首帧耗时与 `ProfileService:GetSceneProfileData` 的面数/内存。
4. 渡船：7 条航线各坐 10 次，从服务端日志取 `开船 … 等待=X秒`；`等待 ≤ 5` 即 5 秒内预加载完成。
5. 上限：取步骤 4 中“在船乘客已就绪”样本的 P95；若出现“到等待上限”样本，统计其到岸后补加载耗时。

## 9. 分期

| 期 | 内容 | 前置 |
| --- | --- | --- |
| PR1（本次） | 客户端脚本适配（`ScenePresence`、钓鱼佬外观按需查、区域根名单一来源）、渡船动态等待与上报校验、GameSpec 与验收表同步、流式门禁及反例、探针 | 无；不开流式，行为与旧版一致 |
| PR2 | 美术按第 6 节放大 7 区并分层；开 `OnlyStreaming`；`AddPersistentPlayer` 预加载；第 5 节延后条目用 `zone_loaded` 门控；按第 8 节实测定参 | 人工扩区完成 |
