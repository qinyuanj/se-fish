# ADR-0048：消耗品堆叠数据模型、存档兼容与数量协议契约

- 状态：accepted
- 日期：2026-12-02
- 关联范围：`common/inventory_stack.lua`、`server/data/player_data.lua`、`server/gameplay/ground_loot_inventory.lua`、`server/gameplay/player_projection.lua`、`server/host/player_data_host.lua`、`server/gameplay/player_fisherman.lua`

## 背景

在 UI 交互重设计之前，道具栏（`itemBar`）与背包（`backpack`）的所有格位在存档校验、入包、丢弃、拾取与消费路径上均按「每格恒为 1 件」处理（`migrate_container` 硬校验 `integer(slot.n, 1, 1)`，消费与丢弃直接将整格置 `nil`）。

随着药水（加速药水、变大药水）、自救道具（肾上腺素）、爆炸物（鞭炮、手雷、炸药）和首领鱼饵（鸭子、夜明珠等占格鱼饵）的获取量增加，每件单独占格会导致快捷栏与背包迅速被同类消耗品填满，同时玩家无法执行拆分、部分丢弃或部分出售。

另一方面，鱼获（普通鱼、极品鱼、精英/首领掉落的鱼肉与信物）带有个体体重倍率（`mult`）与烧烤状态（`cooked`），每条鱼具有独立身份与售价，绝不能合并堆叠。

## 决策

### 1. 堆叠范围与上限（单一真源：`common/inventory_stack.lua`）

1. **可堆叠范围（仅限相同消耗品，严格排除鱼类）**：
   - 满足以下条件且不在排除集内的物品允许在 `itemBar` / `backpack` 格位中堆叠：
     - 物品类型属于可堆叠消耗品集合：`属性道具`（加速药水 `item167`、变大药水 `item168`）、`自救道具`（肾上腺素 `item171`）、`爆炸物`（鞭炮 `item143`、手雷 `item144`、炸药 `item145`）、占格子的`鱼饵`（`BossBait = true` 且 `Container ~= 'bait'`，如 `duck`、`item121..item126`）；
     - 或物品定义显式声明 `Stackable = true` 或 `MaxStack > 1`（且非鱼类）。
   - **明确排除**：
     - 所有鱼类（`GameCfg.Fish[itemId] ~= nil`）及 `Type == '食物'` / `Type == '极品食物'` 均不可堆叠（上限恒为 `1`）；
     - 任何携带 `mult ~= nil` 或 `cooked ~= nil` 的物品实例均不参与堆叠合并；
     - 独立鱼饵栏物品（`Container == 'bait'`）继续由 `data.Bait[itemId]` 字典计数，武器继续由 `data.weapons[itemId]` 字典计数；
     - 鱼竿（`鱼竿`）、过关道具（`过关道具`）、特殊道具（`特殊道具`）不可堆叠（上限恒为 `1`）。
2. **堆叠上限**：
   - 默认单格堆叠上限 `DEFAULT_MAX_STACK = 99`；
   - 若物品定义配置了合法正整数 `MaxStack`，以 `MaxStack` 为准；
   - 不可堆叠物品 `max_stack(itemId) == 1`。

### 2. `count` 字段语义

- 运行时格位结构保持 `{ itemId, count, containerId, mult?, cooked?, saved? }`：
  - `count` 为正整数，满足 `1 <= count <= max_stack(itemId)`；
  - 读路径（包括投影 `PlayerProjection.copy_slots` 与业务消费逻辑）对缺失 `count` 的条目一律按 `1` 归一化，且快照稳定下发 `count` 字段，保证未感知 `count` 的既有客户端视图向下兼容。
- 自动合并规则：
  - 入包（`PlayerData:add_item` / `grant_item`）、地面拾取（`GroundLootInventory`）、商店购买（`PlayerShop`）、平台商店发放（`PlayerPlatformShop`）、开盲盒（`PlayerBlindbox`）及一键整理背包（`SortBackpack`）对可堆叠消耗品自动优先合并到同类未满格（顺序：先 `ItemBar` 后 `Backpack`，按槽位升序），余量再写入空位；
  - 容量检查（`can_grant` / `can_accept`）计入现有同类未满格的剩余可堆叠空间 + 空位数 × `max_stack(itemId)`，确保原子性，空间不足时不部分写入。
- 消耗递减规则：
  - 吃药水、使用肾上腺素、投掷爆炸物、消耗首领鱼饵、吃可堆叠消耗品等单次消费操作：若 `entry.count > 1` 则 `entry.count = entry.count - 1`，仅当归零时清空该格。

### 3. 旧存档向下兼容迁移策略

- 存档版本号维持 `v = 2`，不引入破坏性结构变更：
  - 既有的 `v = 1` 与 `v = 2` 存档中，格位记录格式为 `{ i = slot, id = itemId, n = count, m = mult?, k = cooked? }`；
  - **向下兼容**：若历史数据中某格未写 `n`（`slot.n == nil`），`migrate_container` 将其平滑归一化为 `n = 1`；
  - **堆叠校验**：`migrate_container` 校验 `slot.n` 为有限正整数且满足 `1 <= slot.n <= InventoryStack.max_stack(slot.id)`：
    - 不可堆叠物品（如鱼、鱼竿）若出现 `n > 1` 仍判为损坏拒绝；
    - 可堆叠消耗品允许 `1 <= n <= 99`（或配置上限），加载后完整保留数量；
  - **不强制重排旧存档**：旧存档中分散在多格的同类消耗品加载时保持原槽位不变（零数据丢失、不打乱玩家原有快捷栏布局），玩家可通过新入包合并或「一键整理背包」合并。

### 4. 拆分 / 丢弃 / 出售数量契约

1. **拆分堆叠（`ItemBarAction`: `action = "SplitStack"`）**：
   - 请求：`{ action = "SplitStack", container = "itemBar"|"backpack"|"hotbar", slot = <int>, count = <int>, target_container = <string?>, target_slot = <int?> }`
   - 规则：仅允许对可堆叠且 `entry.count >= 2` 的格子拆分，`1 <= count < entry.count`；若指定目标空位则落入指定空位，否则在同容器（优先）或另一容器寻找首个空位；空间不足返回 `reason = "full"`。
2. **丢弃数量（`ItemBarAction`: `action = "Drop"`）**：
   - 请求：`{ action = "Drop", container = "itemBar"|"backpack"|"hotbar", index = <int>, count = <int?>, all = <bool?> }`
   - 规则：`all == true` 丢弃整格全部数量；否则默认 `count = 1`（或指定 `1..entry.count`）；生成对应 `count` 的 `GroundLoot` 并登记 5 秒撤销窗口（`UndoDiscard`）。
3. **出售数量（`InteractAction`: `target = "fisherman", action = "Feed"`）**：
   - 请求：`{ target = "fisherman", action = "Feed", seq = <int>, count = <int?>, all = <bool?> }`
   - 规则：默认 `count = 1`；对可堆叠消耗品或鱼饵栏物品支持传 `count` 或 `all = true` 批量出售，按 `单价 × count` 结算金币；不可堆叠物品（如鱼）仅允许 `count = 1`。

## 后果

- 正面：
  - 消耗品堆叠与排除规则集中在 L5 纯规则模块 `common/inventory_stack.lua`，`PlayerData`、`GroundLootInventory`、`PlayerFisherman`、存档校验与客户端预览可共享同一真源；
  - 旧 `v1`/`v2` 存档平滑兼容，既有未感知 `count` 的 UI 与测试无需改动即可继续工作；
  - 彻底消除消费/丢弃直接把整格清零导致的「一次消耗整叠」隐患。
- 约束与代价：
  - 所有消费格位物品的服务端路径（吃药水、自救、投掷、喂食、消耗首领饵、丢弃）必须统一走递减逻辑而非直接置 `nil`；
  - 新增 `common/inventory_stack.lua` 须同步登记于 `tools/arch_policy.lua`（L5）、`policy.edn` 与 `tools/deploy_plan.lua`。
