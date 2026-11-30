# 0030 鱼本体与受击体分离的双单位载体

**Status**: accepted

鱼同时需要原生抓举和技能伤害，但 SE 引擎把这两项能力放在不同单位类型上：`WorldUnit` 支持 `Liftable`，没有可用 `Controller`；脚本可创建的 `EggyUnit(EnableController=true)` 提供 `Controller.Health/TakeDamage`，却不满足鱼本体的抓举要求。给 `WorldUnit` 补 `Controller`、修改单位元表或只保留一种单位都不能形成完整玩法路径。实测依据为 #25 台账 §1 的引擎内成员探测与 M18 复证。

## 决定

- 一条鱼由一个鱼本体和一个 `EggyUnit` 受击体组成，统一由 `server/host/fish_carrier.lua`（`FishCarrier`）创建、登记和解析。
- 鱼本体负责模型、抓举、逃脱、骨骼语义动画和业务轨迹；受击体负责技能命中、血量与死亡信号。业务不得再把 `carrier.body`、`carrier.receiver` 或 `carrier.Controller` 当作可互换目标。
- 每个时刻只有一个位移写入口：业务轨迹拥有本体位置时，由 `FishCarrier:sync_position`（及帧更新）同步受击体；官方 AI（`server/host/fish_ai.lua`，`carrier.ai_owns_movement = true`）拥有受击体位置时，由 `FishCarrier:sync_ai_position` 镜像回本体。切换模式先停止旧指令，再交换写入权。
- `HealthChanged` 与 `Died` 都进入同一死亡收口。通知订阅者前先读取控制器真实血量，`carrier.dead` 保证一次死亡只发布一次。
- 本体与受击体保持碰撞隔离，避免同位动态单位互推。创建受击体失败时整条鱼载体创建失败，不交付只能看、不能受伤的鱼。

## 备选方案（拒绝）

1. **只用 `WorldUnit`**：没有可用 `Controller`，技能包命中后不能可靠扣血。
2. **只用 `EggyUnit` / `HumanUnit`**：不满足原生抓举鱼本体的能力组合。
3. **运行时给单位注入方法或元表**：引擎内部单位不是普通 Lua table，该路径不受支持。
4. **让两个位移系统同时写两个单位**：会产生双向覆盖和帧序依赖；写入权必须显式切换。

## 后果

- 伤害、抓举、AI 和鱼获逻辑都经 `FishCarrier:resolve_carrier` 解释目标身份，不各自猜测单位类型。
- 双单位带来同步与死亡去重成本，这是引擎能力边界强制的结果，不再靠模块头注释重复解释。
- `FishCarrier:despawn` 负责断信号、摘登记、清理动画状态并显式销毁受击体与本体；活鱼作用域在 `on_cleanup` 中调用回收，遵守 [ADR-0032](0032-spoke-native-lifecycle-architecture.md) 的显式所有权原则，不依赖父子销毁级联。

## 骨骼动画载体演进（#435/#439）

随着 47 种自定义鱼模型接入，#435 阶段 0 探针 1（SE `sdk_version: 9.0.315` 真机试玩实测）验证并锁定了骨骼动画鱼的载体选型：

- **单层 `AnimatedUnit` 载体分流**：有骨骼动画的 31 种自定义鱼（`common/cfg/fish_custom_assets.lua` 中 A 组 25 种与 B 组 6 种）的鱼本体改用单层 `AnimatedUnit`，引擎原生支持 `Liftable = true`、`PhysicsActive = true`、`BodyType = 4`、`OnLiftedBegin` / `OnLiftedEnd` 与 `AddNoCollisionPairWithUnit`，与既有 `EggyUnit` 受击体和抓举/逃脱链路完全兼容；无动画自定义鱼（C 组 16 种）与未导入官方占位鱼（9 种）继续使用 `WorldUnit`。
- **0.5 秒初始同步延迟补偿**：建点后服务端设置 0.5 秒同步就绪窗口（`ready_at = now + 0.5`），窗口期内仅记录业务层上报的最新期望语义态（或待触发攻击）而不空发 `PlayAnimation`；帧更新到达 `now >= ready_at` 后自动补播当前最新期望态，避免客户端尚未完成实体同步时丢帧或首播失效。
- **根位移与局部姿态分离**：活体鱼的全局坐标、朝向、追击与逃脱轨迹继续完全由服务端程序驱动（`Position` / `LinearVelocity` / `Rotation` / 官方 AI），骨骼动画仅负责局部游动、行走、攻击与眩晕姿态表现；业务玩法层只向 `FishCarrier` / `server/host/fish_animation.lua` 上报高层语义态（`idle` / `move` / `attack` / `stun`），不泄漏底层动作片段名。
- **被实测拒绝的方案（透明无网格 `WorldUnit` 双层壳）**：探针 1 对照组实测表明，无 `RenderMeshId` 的透明 `WorldUnit` 调用 `Controller:Lift` 会静默失败（`OnLiftedBegin` 不触发），且无物理子 `AnimatedUnit` 不会自动跟随父体位移；因此拒绝双层壳方案，维持「单层本体（`AnimatedUnit` 或 `WorldUnit`）+ `EggyUnit` 受击体」双单位结构。
