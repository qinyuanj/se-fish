# 流式加载实验数据

> 配套 [streaming-loading.md](streaming-loading.md)。**实测**＝本机或本仓库跑出的原始数据（注明“离线 / 本地 busted / 本机 PC 编辑器试玩 / 移动端真机”实测口径）；**推断**／**猜测**同主文档口径。

## 1. 场景按钓鱼区统计（实测，离线基线 + 2026-12-10 编辑态实测）

### 1.1 离线基线统计（扩区与分层前，2026-12-08）

- 来源：本机编辑器缓存快照 `C:/FeverApps/party_pc/Documents/etc/editor_maps/<地图>__pc/unit.mm`，2026-12-08 写入。
- 解码：zstd 解压后为 msgpack，顶层 `unit` 字段是 `UnitId -> 单位属性` 的表；按 `Parent` 建树，统计每个根级单位的后代数，再按名字分组（装饰、水域、设施、摆渡、空气墙）。脚本要点：

```python
raw = zstandard.ZstdDecompressor().stream_reader(open(path, 'rb')).read()
units = dec(msgpack.unpackb(raw, raw=False, strict_map_key=False))['unit']
children[u['Parent']].append(u['UnitId'])  # 建树
roots = [u for u in units.values() if u['Parent'] not in units]
```

根级单位（基线全图 1723 个）：

| 钓鱼区根 | 类型 | 后代 |
| --- | --- | ---: |
| 01 鱼塘 | Folder | 325 |
| 02 虾池 | Folder | 196 |
| 03 蟹湖 | Folder | 624 |
| 04 树林岛 | Folder | 145 |
| 05 沙滩岛 | Folder | 92 |
| 06 礁石岛 | Folder | 224 |
| 07 火山岛 | Folder | 90 |
| TerrainUnit × 5 | TerrainUnit | 位置 (−476, 1, 14.5)、(−128, 1, 14.5)、(−82.7, 0.2, 335.9)、(−281.1, 2.5, 335.8)、(−675.1, 3.5, 347.1) |

按组细分见主文档第 4.1 节。该基线时刻常驻字段：`Persistent` 856 个 `false`、867 个未设，0 个 `true`。

### 1.2 编辑态分层与海雾改造实测状态（2026-12-10，#491 / #492）

- 编辑器实例：本机 PC SE 编辑器（`port 19861`，地图 `钓鱼怎么这么危险啊喂！`，`map_id=6aab8e60ee615830184f4963`）。
- 实测读取场景流式配置：`World.AOIType = 2 (OnlyStreaming)`、`World.StreamingMinRadius = 32.0`。
- 7 个钓鱼区根 `01 鱼塘` ~ `07 火山岛` 均为根级 `ModelUnit`（`ModelStreamingMode = 1 / Atomic`），已拉开间距，外边界 `X: [-920, +304]`、`Z: [-170, +606]`。
- 7 个外置常驻安全落点容器 `落点_01 鱼塘` ~ `落点_07 火山岛` 保持 `ModelStreamingMode = 2 (Persistent)` 且位于钓鱼区根之外。
- 已彻底删除顶层 `World/剪影` 容器及其下 7 组共 21 个纯色几何体子单位；在 `Lighting`（光照服务）下新增 SE 原生 `Fog`（`Lighting/海雾`，海雾群岛风，已调浓至 `AtmosphericDensity=4.5 / Start=85 / End=260` 并确认保存）；`World/区间海面`（`ModelStreamingMode = 2 / Persistent`）受 SE `WaterUnit` 单体 `Scale` 1000 钳位上限约束，已改为 3 × 2 共 6 块 `1000 × 40.5 × 1000`（顶面 `Y = -0.35`）无缝拼接，总覆盖 `X: [-1560, +1440]`、`Z: [-750, +1250]`。

## 2. 客户端依赖审计（实测，静态）

46 条，常驻 10 / 判空 23 / 等待加载 13，逐条与最新收口状态（含 PR1 与 #487/#488/#489/#490 收口）见 [streaming-client-audit.md](streaming-client-audit.md)。

## 3. 摆渡动态等待（实测，本地 busted）

`tests/native/ferry_test.lua` 中的服务端用例覆盖以下时序（虚拟时钟）：

| 场景 | 用例 | 结果 |
| --- | --- | --- |
| 有人未上报：5 秒后进入 `waiting`，到上船后 10 秒全员开船 | `test_unready_passenger_extends_wait_until_cap_then_everyone_sails` | 通过 |
| 全员在 5 秒内上报：第 5 秒开船，不提前、无 `waiting` | `test_all_aboard_ready_sails_at_countdown_floor_without_waiting_phase` | 通过 |
| 伪造 `operation`、不在船上报被拒，上报从不结算 | `test_forged_preload_reports_are_rejected_and_never_settle` | 通过 |
| 未上报乘客下船后不再拖船 | `test_passenger_stepping_off_no_longer_holds_the_boat` | 通过 |
| 等待中重进拿到剩余等待秒数，上限不延长 | `test_rejoin_during_wait_receives_remaining_wait_without_extending_cap` | 通过 |

`tests/native/spec/08_ferry_spec_test.lua` 在完整服务端运行时上复核：未上报的在船乘客把开船推迟到 `waiting`；伪造 `operation`、不在船的上报被拒；全员上报后开船，扣船票、退船票、到达记录与旧版一致。

## 4. 守卫反例与客户端 4 处门控回归（实测，本地 busted）

### 4.1 流式客户端守卫反例证明（PR1 基线实测）

绿：`lua tools/cli.lua test guards` 全量通过。

红：在 `client/views/shop.lua` 的 `return ShopView` 前注入：

```diff
+local function streaming_counterexample(World) return World:FindFirstChild('02 虾池'), World.Zone end
+
 return ShopView
```

真实仓库扫描用例报出：

```text
client/views/shop.lua: 未登记的 FindFirstChild（场景查询须走 client/host/scene_presence.lua）
client/views/shop.lua: 禁止 World.Zone 链式索引场景（未流入时报错）
```

反例用例与注释剥离用例随之变红；注入已用 `git checkout client/views/shop.lua` 撤回。

### 4.2 Spec #486 客户端 4 处门控专项回归

- **#487 剪影移除**：`tests/native/guards/streaming_client_guard_test.lua` 断言 `presence.sync_silhouettes == nil`，`tests/native/client_host_adapter_new_test.lua` 与 `tests/native/spec/client_spoke_backbone_test.lua` 回归通过。
- **#488 抽奖机 3D 气泡懒挂载与清理**：`tests/native/lottery_local_test.lua` 覆盖未加载钓鱼区不挂载、流入后懒挂载、流出后销毁节点并清理状态。
- **#489 首领世界标签去 2D 回退与跨钓鱼区预警裁剪**：`tests/native/spec/issue_489_fish_combat_streaming_test.lua`、`tests/native/gar_bite_warning_test.lua`、`tests/native/spec/client_fish_combat_309_test.lua` 覆盖无 3D 场景节点时不回退 2D 屏幕底中、未加载钓鱼区招式/弱点/睡眠预警完整裁剪。
- **#490 爆炸物投掷瞄准 3D 落点指示器门控**：`tests/native/spec/client_main_hud_item_bar_test.lua` 覆盖所在钓鱼区或落点钓鱼区未在场时隐藏/卸载 `ThrowLandingIndicator`，恢复在场后重新挂载，且顶部提示胶囊与投掷链路不受阻断。

## 5. 本机编辑器试玩探针实测（#492，**实测**，口径：本机 PC 编辑器试玩）

> **实测口径说明**：本节全部数据采集自本机 PC SE 编辑器实时试玩会话，用于验证引擎 `OnlyStreaming` 行为与 `ModelUnit:AddPersistentPlayer` / `RemovePersistentPlayer` 真实效力；**不代表移动端最低配真机的首帧耗时或内存上限**（真机压测见第 6 节）。

- **测试时间**：2026-12-10 12:24–12:29（本地时间）
- **实测环境**：本机 PC SE 编辑器（实例 `port 19861`，地图 `钓鱼怎么这么危险啊喂！`，`map_id=6aab8e60ee615830184f4963`，试玩会话 `play_session=857f008`，引擎客户端版本 `1.0.40`，CLI SDK `9.0.315`）
- **场景流式配置**：
  - 编辑态读取 `World.AOIType = 2`（`OnlyStreaming`；注：运行时脚本读 `World.AOIType` 返回 `0`、`World.StreamingMainRadius` 返回 `nil`，但 `World.StreamingMinRadius = 32.0`，且运行态严格按 `OnlyStreaming` 规则进出）
  - 7 个钓鱼区根 `01 鱼塘` ~ `07 火山岛` 均为根级 `ModelUnit`（`ModelStreamingMode = 1 / Atomic`）
  - 7 个外置常驻安全落点容器 `落点_01 鱼塘` ~ `落点_07 火山岛` 独立于钓鱼区根之外
- **官方枚举核验**：`editor-cli docs search "ModelStreamingMode" --docset game-api` 确认 `Enums.ModelStreamingMode` 仅有 3 项：`Default (0)`、`Atomic (1)`、`Persistent (2)`，不存在按玩家常驻枚举项（如 `PersistentPerPlayer`）。

### 5.1 实验 1：初始进图在场状态与 `Atomic` 模式下 `AddPersistentPlayer` / `RemovePersistentPlayer`

玩家位于 `01 鱼塘` 安全落点，客户端初始 Lua 堆约 `39710 KB`（刚进图首次启动探针时 `50906 KB`，GC 后稳定在 `39209–41486 KB`），`World` 顶层仅 `27` 个直接子单位：

```text
[12:25:50.762] [info/client] "P492_C_START" "t0=1796876750.73" "heapKB=39710"
[12:25:50.766] [info/client] "P492_C_INIT"  "fishPond"      "01 鱼塘"   "present"
[12:25:50.778] [info/client] "P492_C_INIT"  "shrimpPond"    "02 虾池"   "absent"
[12:25:50.782] [info/client] "P492_C_INIT"  "crabLake"      "03 蟹湖"   "absent"
[12:25:50.786] [info/client] "P492_C_INIT"  "forestIsland"  "04 树林岛" "absent"
[12:25:50.789] [info/client] "P492_C_INIT"  "beachIsland"   "05 沙滩岛" "absent"
[12:25:50.792] [info/client] "P492_C_INIT"  "reefIsland"    "06 礁石岛" "absent"
[12:25:50.796] [info/client] "P492_C_INIT"  "volcanoIsland" "07 火山岛" "absent"
[12:25:53.086] [info/server] "P492_S_ADD"   "02 虾池"   "dt=1.99"  "ok=true" "err=nil"
[12:25:57.140] [info/server] "P492_S_ADD"   "07 火山岛" "dt=6.05"  "ok=true" "err=nil"
[12:26:03.183] [info/server] "P492_S_REM"   "02+07"     "dt=12.09" "ok2=true" "err2=nil" "ok7=true" "err7=nil"
[12:26:16.043] [info/client] "P492_C_END"   "dt=25.29"  "heapKB=39209"
```

观测结果：服务端对 `02 虾池`、`07 火山岛` 调用 `AddPersistentPlayer(player)` 及后续 `RemovePersistentPlayer(player)` 均无报错（`ok=true, err=nil`），但在随后 10 秒观测窗口内客户端**零条 `IN` 变化**，两座钓鱼区始终保持 `absent`。

### 5.2 实验 2：正向对照（传送至 `02 虾池`）与模式枚举排除

将玩家传送至 `落点_02 虾池/Pad_Z2_Safe` 验证流式加载与客户端探针链路本身正常工作，同时测试对 `03 蟹湖` 传入非常规枚举值 `3` 后调用 `AddPersistentPlayer`：

```text
[12:27:02.075] [info/server] "P492C_S_Z3_M3" "okS=true" "errS=nil" "modeNow=3" "okA=true" "errA=nil"
[12:27:05.089] [info/server] "P492C_S_TP"    "dt=3.03"  "(-187.0,3.4,15.0)"
[12:27:05.188] [info/client] "P492C_CHG"     "OUT" "01 鱼塘" "dt=3.46" "heapKB=41483"
[12:27:05.190] [info/client] "P492C_CHG"     "IN"  "02 虾池" "dt=3.46" "heapKB=41486"
[12:27:11.803] [info/client] "P492C_DONE"    "dt=10.07"
```

观测结果：传送至 `落点_02 虾池/Pad_Z2_Safe` 后约 **0.10 秒** 内，客户端即同步完成 `01 鱼塘 OUT` 与 `02 虾池 IN`（证明引擎 `OnlyStreaming` 进出与客户端探针均 100% 正常工作）；同期 `03 蟹湖` 仍无流入。

### 5.3 实验 3：验证 `AddPersistentPlayer` 对已加载钓鱼区“防流出”及 `Default` / `Persistent` 模式效果

玩家位于 `07 火山岛`（初始仅 `07 火山岛` 为 `PRESENT`，其余 6 座钓鱼区 `ABSENT`）：服务端同时对 `06 礁石岛`（改为 `Default`）、`05 沙滩岛`（改为 `Persistent`）、`07 火山岛`（当前在场）调用 `AddPersistentPlayer(player)`，3 秒后将玩家传送回 `落点_01 鱼塘/Pad_Z1_Safe`：

```text
[12:28:21.786] [info/client] "P492D_C_INIT"  "07 火山岛" "PRESENT"
[12:28:23.108] [info/server] "P492D_S_ADD"   "dt=0.96"   "z5=true" "z6=true" "z7=true"
[12:28:26.112] [info/server] "P492D_S_TP_Z1" "dt=3.96"
[12:28:26.148] [info/client] "P492D_C_CHG"   "OUT" "07 火山岛" "dt=4.38"
[12:28:26.256] [info/client] "P492D_C_CHG"   "IN"  "01 鱼塘"   "dt=4.48"
[12:28:30.101] [info/server] "P492D_S_REM7"  "dt=7.96"   "okR7=true"
[12:28:34.970] [info/client] "P492D_C_DONE"  "dt=13.19"
```

观测结果：
1. 即使在离开前对当前已在场的 `07 火山岛` 调用了 `AddPersistentPlayer(player)`，传送回 `01 鱼塘` 后 **0.04 秒** `07 火山岛` 仍照常 `OUT` 流出；`01 鱼塘` 约 **0.14 秒** 内 `IN` 流入。
2. 运行时把 `05 沙滩岛` 改为 `Persistent` 或 `06 礁石岛` 改为 `Default` 并调用 `AddPersistentPlayer(player)`，同样未促使两座钓鱼区流入。

### 5.4 实测判定结论（路径 B）

在当前引擎版本（`1.0.40` / CLI SDK `9.0.315`）下，`ModelUnit:AddPersistentPlayer` / `RemovePersistentPlayer` 虽返回 `ok=true` 无异常，但在运行态为**静默无实效的空操作**。据此按**路径 B** 收口（#493）：

- 保持 7 个钓鱼区根 `ModelUnit (Atomic)` 结构，严禁扩大常驻范围；
- 不向服务端摆渡模块写入空转的 `AddPersistentPlayer` / `RemovePersistentPlayer` 代码；
- 保留 7 个外置常驻安全落点（`落点_XX`）防坠落兜底 + 引擎原生渐进加载（本机 PC 传送后实测 `0.10–0.15s` 完成目标钓鱼区流入）。
- **与摆渡流程的验证口径（#492 AC2）**：本次探针在三组对照中已直接证伪 `AddPersistentPlayer` / `RemovePersistentPlayer` 的跨钓鱼区预加载与防流出效力，且正对照通过角色传送至安全落点 `落点_XX` 复现了引擎原生距离流式流入（`0.10–0.15s`，与摆渡到岸落地触发的引擎流式机制一致），故不再额外叠加完整摆渡开船流程重测 `AddPersistentPlayer`；与完整摆渡开船日志对齐的端到端延迟观测将在后续移动端真机压测阶段（第 6 节）一并记录。

## 6. 移动端最低配真机压测与上限标定（后续人工实测项，未完成）

本机 PC 编辑器试玩仅覆盖流式机制与 API 效力验证；**移动端最低配真机（iOS 13 最老档、Android 1.5–2 GB）的进服首帧、内存占用、原生流入 P50/P95 及 `Outbound.PreloadCapSec` 最终上限标定**仍保留为后续人工真机实测项。

已就绪的采样工具：

- 客户端探针 `tests/probes/streaming_zone_ready_client.lua`：打印 `AOIType`、`StreamingMainRadius`、Lua 堆，以及每个钓鱼区根 `STREAMPROBE initial|in|out <钓鱼区> <秒>`。运行：`editor-cli exec --platform client --file tests/probes/streaming_zone_ready_client.lua --json`。
- 服务端开船日志：`开船 <航线> 等待=X秒 到等待上限|在船乘客已就绪`。

真机实测回填表（协议见主文档第 8 节，当前远景配置统一为 `Lighting/海雾` + 6 块外扩大洋海面，无常驻剪影）：

| 机型 | 半径 | 远景方案 | 进服首帧(秒) | Lua 堆(KB) | 目的钓鱼区原生 in(秒) P50/P95 | 等待=X 秒 P95 | 到上限次数 |
| --- | ---: | --- | ---: | ---: | --- | ---: | ---: |
| iOS 13 最老档 | 64 | 海雾 + 6 块大洋海面 | | | | | |
| Android 1.5–2 GB | 48 / 64 / 96 | 海雾 + 6 块大洋海面 | | | | | |

## 7. 全仓门禁验证记录（实测，2026-12-10，`feat/ticket-494`）

| 命令 | 结果 |
| --- | --- |
| `lua tools/cli.lua test fast --compact` | `1300 successes / 0 failures / 0 errors / 0 pending`（31.38s，exit 0） |
| `lua tools/cli.lua test guards --compact` | `177 successes / 0 failures / 0 errors / 0 pending`（16.46s，exit 0） |
| `lua tools/cli.lua test full --compact`（串行） | `1886 successes / 0 failures / 0 errors / 0 pending`（42.59s，exit 0） |
| `lua tools/cli.lua test full --jobs 8 --compact` / `--jobs 4 --compact` | Windows 环境下多进程并发分别有 2 个 / 1 个分片在 `doc_link_guard_test` 等子进程调用处超过 120s 超时（与改动无关；串行 `test full` 全量 1886/0/0 通过） |
| `lua tools/cli.lua size` | 门禁通过，257 个文件均在预算内（存量超限 0 个）；三级体积通过（产品 274 文件 / 2425842 B） |
| `lua tools/cli.lua emmylua` | 门禁通过，0 条存量诊断均在基线内 |
| `lua tools/cli.lua naming --check` | `OK：业务源码没有未豁免的旧名字符串或禁用术语` |
