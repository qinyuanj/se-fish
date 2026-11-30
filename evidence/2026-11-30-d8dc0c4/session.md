# 试玩会话 d8dc0c4（Spec #433 / Issue #444 全图接缝 A 实机校准、高模帧率摸底与取证收口）

- 日期：2026-11-30
- 地图：钓鱼怎么这么危险啊喂！（`6aab8e60ee615830184f4963`）
- 编辑器 pid：47828（log：`C:\FeverApps\party_pc\logs\editor_47828.log`，SE `sdk_version: 9.0.315`，`editor-cli 0.20.20`）
- 试玩会话：`d8dc0c4`（`editor_state=playing`，`in_game_runtime=true`，QA 存档槽 `qa-20261130-103144-536937`，结束后已 `qa-slot off` 切回正式存档配置）
- 基线 commit：`3e30ff06`（分支 `feat/spec-433-custom-models`）
- 对应工单：Spec #433（49 个自定义 3D 模型全量接入）、Issue #444（全图接缝 A 实机试玩校准、多鱼同屏帧率摸底与条款取证收口）

## 结论

1. **部署与试玩通道**：`lua tools/cli.lua deploy` 校验通过（`validate: OK`，`unchanged=340`，`editor_verified=true`）；试玩会话 `d8dc0c4` 全程业务代码 **0 错误、0 警告**（`log trace --play-session d8dc0c4` 仅记录 1 次首跑探针 `debug_code` 误用 `task.wait`，改用 `RunService.Heartbeat` 后全部探针零错误完成）。
2. **七区 47 种自定义活鱼 + 9 种官方占位鱼全量实机核验（56/56 PASS）**：
   - A 组 25 种 + B 组 6 种（31/31）：全部确为单层 `AnimatedUnit`，`RenderMeshId` 精确等于 `custom://...` 配置值（零空模型、零 `90004`），`ModelColor1` 保持默认白 `(255,255,255,255)` 无纯色染色覆盖，`Size=(1.00,1.00,1.00)`、`Position.y≈1.50~1.99` 无穿地或异常尺度；等待 `0.65s`（`>0.5s` 同步就绪窗口）后调用 `set_anim_state('idle'/'move'/'stun')` 与 `trigger_attack_anim`（含 `fish_015` 虾霸两段攻击）零报错。
   - C 组 16 种（16/16）：全部确为 `WorldUnit`，`RenderMeshId` 精确等于配置值，无异常纯色染色；驱动 `update_animation`（含 `fish23Elite` 攻击脉冲与眩晕侧倾）实测 `body.Rotation` 产生变化且 `body.Position` 零漂移（`drift=0.0000`）。
   - 9 种未导入官方占位鱼（9/9：`alligatorGar`、`fish16Boss`、`fish47Elite`、`fish48Boss`、`item81`、`item83`、`item84`、`item85`、`item86`）：全部确为 `WorldUnit`，`RenderMeshId` 有效且非 `90004`，维持既有 `VisualColor` 染色。
   - 抓举、放下、受击致死与 `despawn` 零回归（5/5：`tilapia` A 组、`fish56Boss` B 组、`fish23Elite` C 组、`item7` 极品、`alligatorGar` 占位）：`pctrl:Lift`、`pctrl:Throw`、`FishCarrier:damage` 至死与 `despawn` 彻底销毁均通过。
3. **极品金色特效、静态复用、哥斯拉与 12 处摆渡载具全部通过**：
   - 活体极品自定义鱼（`item7`）：`prime_vfx` 已创建、`EffectId=official://effect/432`、`Duration=-1`、`ForceLoop=true`，位移后同步误差 `0.0000`，`despawn` 后销毁无残留；非极品自定义鱼（`tilapia`）、未导入极品占位（`item87`）与未导入首领（`fish16Boss`）均 `prime_vfx == nil`。
   - 地面掉落物（`GroundLoot` 实机 `place_delivery`）：巨型极品鲶鱼 `item10 (mult=5.0)` 使用 `custom://0h574DUfKQ3x1SWHW`、缩放被 `GroundMaxScale=1.0` 截断为 `(1.00,1.00,1.00)`、附带 `official://effect/432` 特效且清理后销毁无残留；普通整鱼（`tilapia`）与非整鱼（`worm`）均不挂特效。
   - 烧烤点烤鱼（`GrillRules.visual_props` 实机建点）：自定义极品整鱼（`item7`）走 `custom://0h573vyTyI4YdAO8s` 且无 `ModelColor1` 染色、无极品特效叠挂；未导入官方占位鱼（`item81`）走 `official://mesh/7000546` 且保留染色；结束销毁无残留。
   - 礁石钓鱼区客户端上钩来源预览（客户端 `exec`）：企鹅（`item82`）走 `custom://0h576RFkJMUUJSMWl` 且无染色；未导入空中生物（`item81`）走 `official://mesh/7000546` 且保留染色。
   - 特殊道具「哥斯拉」：`SkeletalSocketMount` + 无碰撞（`CanCollide=false`）迷你 `AnimatedUnit`（`custom://0h576wxaCb0l7b0m2`，`Scale=0.25`），`>0.5s` 后播放 `fish_056_a_attack` 零报错，卸下先子体后挂点销毁无残留。
   - 12 处摆渡载具：全部 12 处 `FerryDecor_*` 处于静态合批优化下，运行时零阻挡物理碰撞单位（`runtimeDecors=0, blockingDecors=0`）；两轮覆盖全部 12 个 `Z*_FerryOut` / `Z*_FerryReturn` 锚点（含举鱼状态 `liftOk=true` 与 `BoatRange=6m` 内微移），落定误差 `0.00~0.16m`，均稳稳站立无阻挡、无报错。

## 一、截图环境口径

一次性执行 `lua tools/cli.lua screenshot --info` 返回：

```text
screenshot: 屏幕 \\.\DISPLAY5 0,0 1920x1200 主屏 适配器=GameViewer Virtual Display Adapter
screenshot: 窗口 找不到编辑器进程的窗口；当前可见窗口: 
screenshot: 候选 0 个匹配窗口
screenshot: 判定 不确定
```

本场运行于 `GameViewer Virtual Display Adapter` 虚拟屏且无可见顶层窗口，按规范未循环重试抓屏；本场所有核验结论均以**服务端 + 客户端实时引擎属性回读与 `log grep` / `log trace` 产物**为据（亮屏视觉画面由历史 `2026-11-29-39ebd33` 截图基线与后续有屏真机目视复核承接）。

## 二、七区 47 自定义鱼 + 9 官方占位鱼实机核验汇总

| 类别 | 覆盖数 | 载体类型 | 网格校验 | 染色校验 | 尺寸与高度 | 动画/姿态校验 | 结果 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| A 组自定义活鱼 | 25 | `AnimatedUnit` (25/25) | `custom://...` 精确匹配 (25/25) | 默认白无覆盖 | `Size=(1.00,1.00,1.00)`, `y=1.60~1.99` | `>0.65s` 后 `idle/move/stun/attack` 零报错 | ✅ 25/25 |
| B 组自定义活鱼 | 6 | `AnimatedUnit` (6/6) | `custom://...` 精确匹配 (6/6) | 默认白无覆盖 | `Size=(1.00,1.00,1.00)`, `y=1.51~1.87` | `>0.65s` 后 `walk` 调速与 `attack`（含 `fish_015` 两段）零报错 | ✅ 6/6 |
| C 组自定义活鱼 | 16 | `WorldUnit` (16/16) | `custom://...` 精确匹配 (16/16) | 默认白无覆盖 | `Size=(1.00,1.00,1.00)` | 程序化姿态 `Rotation` 变化且 `drift=0.0000`（含 `fish23Elite`） | ✅ 16/16 |
| 未导入官方占位鱼 | 9 | `WorldUnit` (9/9) | 官方网格精确匹配、非 `90004` (9/9) | 维持 `VisualColor` | `Size=(1.71~3.10, 1.88~3.40, 2.60~5.19)` | 无骨骼降级正常 | ✅ 9/9 |
| 抓举/放下/受击/销毁回归 | 5 | A/B/C/极品/占位代表 | — | — | — | `Lift/Throw/damage/Died/despawn` 零残留 | ✅ 5/5 |

## 三、受控尺寸 / 朝向校准台账（ADR-0004）

- **结论**：**实测零需校准偏差**。
- 依据：全部 47 种自定义鱼在试玩引擎回读 `Size` 均为 `(1.00, 1.00, 1.00)`、无 `NaN`、无异常放大/微缩或穿地；故 `common/cfg/fish_custom_assets.lua` 中全部物种维持 `Calibration = nil`（不写入无依据魔数）。后续有屏人工目视复核若发现个别物种朝向或视觉观感偏差，再按 ADR-0004 受控登记。

## 四、近万面高模多鱼同屏帧率摸底台账

- **压测模型池**：`catfish`（鲶鱼）、`eel`（电鳗）、`item33`（蟛蜞）、`item35`（梭子蟹）、`fish23Elite`（帝王蟹）、`item66`（海牛）、`item67`（海象）、`item98`（鱼龙）、`fish56Boss`（哥斯拉），循环同屏生成于玩家视野前方扇形区域并每帧驱动动画，压测结束自动 `despawn` 全部压测鱼（`DONE cleaned=true`）。
- **测试环境**：Windows 编辑器内单人试玩（SE `sdk_version: 9.0.315`，`GameViewer Virtual Display Adapter` 虚拟屏后台窗口，空场客户端已受后台渲染节流）。

| 阶段 | 同屏高模鱼数 | 采样时长 | 服务端 avgFPS (avg / P95 / max ms) | 客户端 avgFPS (avg / P95 / max ms) | 客户端较基线降幅 |
| --- | --- | --- | --- | --- | --- |
| `baseline_0` | 0 | 4.0s | 30.00 (33.33 / 33.33 / 33.33) | 18.63 (53.67 / 65.11 / 103.80) | 基线 |
| `stress_12` | 12 | 5.0s | 30.00 (33.33 / 33.33 / 33.33) | 14.70 (68.01 / 162.18 / 188.90) | -21.1% |
| `stress_20` | 20 | 5.0s | 30.00 (33.33 / 33.33 / 33.33) | 13.36 (74.86 / 170.13 / 208.76) | -28.3% |
| `stress_30` | 30 | 5.0s | 30.00 (33.33 / 33.33 / 33.33) | 10.70 (93.44 / 208.98 / 226.05) | -42.6% |

- **摸底结论与建议**：
  1. 服务端 30Hz 固定步长在 30 条高模活鱼同屏 + 逐帧动画驱动下零掉帧（P95/max 恒定 `33.33ms`）。
  2. 客户端侧随着同屏近万面高模活鱼数增至 20~30 条，单帧均耗由 `53.67ms` 升至 `74.86ms~93.44ms`（P95 达 `170~209ms`，降幅 `-28.3%~-42.6%`）；尽管本场存在虚拟屏后台节流叠加，仍建议**另立后续优化单**在亮屏真机/移动端复测高模预算，并视结果对近万面鱼种做 LOD/减面或收紧同屏活鱼上限。

## 五、关联条款复验对照表

图例：✅已取证（evidenced）

| 条款 | 结果 | 依据 / 原因 |
| --- | --- | --- |
| 1-15 | ✅ | 49 模型接入后复验：七区 47 种自定义活鱼 + 9 种官方占位鱼（含全部 7 个首领）实机全部可生成、非空模型、无穿地、可放下、可受击致死；本场为双端属性与日志取证（虚拟屏无可见窗），视觉画面承接 `2026-11-29-39ebd33` 基线 |
| 1-17 | ✅ | 49 模型接入后复验：A/B 组 31 种确为 `AnimatedUnit` 且 `idle/move/stun/attack` 零报错，C 组 16 种 `WorldUnit` 程序化姿态 `Rotation` 变化且 `Position` 零漂移，原生抓举/放下/受击/销毁 5/5 零回归 |
| 8-35 | ✅ | 12 处摆渡载具与 `Z*_FerryOut` / `Z*_FerryReturn` 锚点实机复验：12 个锚点在 `BoatRange=6m` 范围内站立与微移均顺畅无阻挡 |
| 8-37 | ✅ | 12 处 `FerryDecor_*` 摆渡载具处于静态合批优化，试玩运行时无阻挡物理碰撞单位（`runtimeDecors=0, blockingDecors=0`），头顶举鱼状态下 12 处锚点通行零阻挡 |

> 说明：A 级条款 `1-14` 由自动化 spec 测试与生产开关台账统一裁定（当前 47 种自定义鱼 + 2 摆渡载具均满足“只改显示不改判定参数、剩余 9 种占位期间玩法路径照常可跑”）。
