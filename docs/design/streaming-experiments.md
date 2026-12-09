# 流式加载实验数据

> 配套 [streaming-loading.md](streaming-loading.md)。**实测**＝本机跑出的原始数据；**推断**／**猜测**同主文档口径。

## 1. 场景按区统计（实测，离线）

- 来源：本机编辑器缓存快照 `C:/FeverApps/party_pc/Documents/etc/editor_maps/<地图>__pc/unit.mm`，2026-12-08 写入。
- 解码：zstd 解压后为 msgpack，顶层 `unit` 字段是 `UnitId -> 单位属性` 的表；按 `Parent` 建树，统计每个根级单位的后代数，再按名字分组（装饰、水域、设施、摆渡、空气墙）。脚本要点：

```python
raw = zstandard.ZstdDecompressor().stream_reader(open(path, 'rb')).read()
units = dec(msgpack.unpackb(raw, raw=False, strict_map_key=False))['unit']
children[u['Parent']].append(u['UnitId'])  # 建树
roots = [u for u in units.values() if u['Parent'] not in units]
```

- 与编辑器 CLI 导出的差异：快照是最近一次保存的编辑态，不含未保存修改；CLI `scene` 导出需要编辑器登录并打开本图（第 5 节），本轮未取得，所以无法交叉核对。

根级单位（全图 1723 个）：

| 根 | 类型 | 后代 |
| --- | --- | ---: |
| 01 鱼塘 | Folder | 325 |
| 02 虾池 | Folder | 196 |
| 03 蟹湖 | Folder | 624 |
| 04 树林岛 | Folder | 145 |
| 05 沙滩岛 | Folder | 92 |
| 06 礁石岛 | Folder | 224 |
| 07 火山岛 | Folder | 90 |
| TerrainUnit × 5 | TerrainUnit | 位置 (−476, 1, 14.5)、(−128, 1, 14.5)、(−82.7, 0.2, 335.9)、(−281.1, 2.5, 335.8)、(−675.1, 3.5, 347.1) |

按组细分见主文档第 4 节。常驻字段：`Persistent` 856 个 false、867 个未设，0 个 true。

## 2. 客户端依赖审计（实测，静态）

46 条，常驻 10 / 判空 23 / 等待加载 13，逐条见 [streaming-client-audit.md](streaming-client-audit.md)。

## 3. 渡船动态等待（实测，本地 busted）

`tests/native/ferry_test.lua` 中的服务端用例覆盖以下时序（虚拟时钟）：

| 场景 | 用例 | 结果 |
| --- | --- | --- |
| 有人未上报：5 秒后进入 `waiting`，到上船后 10 秒全员开船 | `test_unready_passenger_extends_wait_until_cap_then_everyone_sails` | 通过 |
| 全员在 5 秒内上报：第 5 秒开船，不提前、无 `waiting` | `test_all_aboard_ready_sails_at_countdown_floor_without_waiting_phase` | 通过 |
| 伪造 operation、不在船上报被拒，上报从不结算 | `test_forged_preload_reports_are_rejected_and_never_settle` | 通过 |
| 未上报乘客下船后不再拖船 | `test_passenger_stepping_off_no_longer_holds_the_boat` | 通过 |
| 等待中重进拿到剩余等待秒数，上限不延长 | `test_rejoin_during_wait_receives_remaining_wait_without_extending_cap` | 通过 |

`tests/native/spec/08_ferry_spec_test.lua` 在完整服务端运行时上复核：未上报的在船乘客把开船推迟到 `waiting`；伪造 operation、不在船的上报被拒；全员上报后开船，扣票、退票、到达记录与旧版一致。

## 4. 门禁反例（实测）

绿：`lua tools/cli.lua test guards` → `177 successes / 0 failures / 0 errors`。

红：在 `client/views/shop.lua` 的 `return ShopView` 前注入：

```diff
+local function streaming_counterexample(World) return World:FindFirstChild('02 虾池'), World.Zone end
+
 return ShopView
```

结果 `174 successes / 3 failures / 0 errors`，3 个失败都来自 `streaming_client_guard_test`。真实仓库扫描用例报出：

```text
client/views/shop.lua: 未登记的 FindFirstChild（场景查询须走 client/host/scene_presence.lua）
client/views/shop.lua: 禁止 World.Zone 链式索引场景（未流入时报错）
```

另外两个失败是反例用例与注释剥离用例：它们在真实源码上叠加夹具，所以真实源码变红时也一起变红。注入已用 `git checkout client/views/shop.lua` 撤回。

## 5. 上机实测（未完成）

本轮无法上机。原因（**实测**）：

- 编辑器 CLI 打开测试副本返回 `MAP_NOT_OPENED`，需要账号登录后由云端创建测试副本；不绕过登录。
- 本机另有一个编辑器实例（pid 2452）卡在启动中，用户同时在试玩其他地图，本轮未干扰。

已就绪的工具：

- 客户端探针 `tests/probes/streaming_zone_ready_client.lua`：打印 `AOIType`、`StreamingMainRadius`、Lua 堆，以及每个区域根 `STREAMPROBE initial|in|out <区> <秒>`。运行：`editor-cli exec --platform client --file tests/probes/streaming_zone_ready_client.lua --json`。
- 服务端开船日志：`开船 <航线> 等待=X秒 到等待上限|在船乘客已就绪`。

上机后填表（协议见主文档第 8 节）：

| 机型 | 半径 | 剪影 | 进服首帧(秒) | Lua 堆(KB) | 目的区 in(秒) P50/P95 | 等待=X 秒 P95 | 到上限次数 |
| --- | ---: | --- | ---: | ---: | --- | ---: | ---: |
| iOS 13 最老档 | 64 | 有 | | | | | |
| iOS 13 最老档 | 64 | 无 | | | | | |
| Android 1.5–2 GB | 48 / 64 / 96 | 有 | | | | | |

## 6. 验证命令（实测）

| 命令 | 结果 |
| --- | --- |
| `lua tools/cli.lua test fast` | `1295 successes / 0 failures / 0 errors` |
| `lua tools/cli.lua test guards` | `177 successes / 0 failures / 0 errors` |
| `lua tools/cli.lua test full` | 串行 `1872 successes / 0 failures / 0 errors`，exit 0 |
| `lua tools/cli.lua test full --jobs 8` | `1493 successes / 0 failures / 2 errors`：两个分片卡在子进程 `git --version` 超过 120 秒被判崩溃，与改动无关（基线 `main@44864545` 同样复现 1 个分片超时；卡住分片的文件串行重跑 379/0） |
| `lua tools/cli.lua emmylua` | 门禁通过 |
| `lua tools/cli.lua naming --check` | OK |
| `lua tools/cli.lua size` / `acceptance --check` | 通过 |
