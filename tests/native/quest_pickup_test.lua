-- 回归（九步新手任务第一步）：成功拾取地面蚯蚓后，权威库存与任务计数同时推进；
-- 重复事件与失败事件不得重复推进。
-- 缺口来源：#301 把旧 MgrLoot 拆成 ground_loot_inventory 时，旧模块的
-- Quest.Notify('PickBait', { itemId, count, eventId = 'loot:' .. id }) 没有迁移，拾取只加速了库存。
--
-- 只走业务入口：客户端 ItemBarAction {action='PickBait'...} 同形请求 {action='Pickup', value=<地面 id>}
-- 经 RemoteEvent 到 GroundLootHost.handle_item_bar_action → try_pickup；断言玩家可观察的权威库存与
-- 任务状态，不断言任何私有 helper 的调用次数。
local Link = assert(loadfile('tests/support/local_link.lua'))()

local ZONE = 'fishPond'
local WORM = 'worm'
-- 鱼塘安全点（区夹具 Z1_Safe 的真实坐标）与第二区野外点，两者相距远超拾取半径。
local SPOT = { x = 6.26, y = 5.01, z = -0.71 }
local FAR = { x = 241, y = 6, z = 0 }

describe('拾取蚯蚓推进九步新手任务的第一次计数', function()
  local link

  before_each(function() link = Link.open() end)
  after_each(function() if link then link:close() end end)

  local function tree_of(player) return link.lifeHost.runtime:get_player_tree(player.UserId) end
  local function quest_of(player) return tree_of(player).quest end
  local function held_worm(player) return (tree_of(player).states.bait:now() or {})[WORM] or 0 end

  --- 在世界里落一份蚯蚓，返回新出现的那个地面 id（按前后差集取，不猜下标）。
  local function place_worm()
    local world = link.lifeHost.runtime:get_world()
    local before = {}
    for _, row in pairs(link:loot_snapshot()) do before[row.id or row.Id] = true end
    assert(world:place_ground_item(ZONE, {
      kind = 'bait', itemId = WORM, count = 1, x = SPOT.x, y = SPOT.y, z = SPOT.z,
    }), '地面蚯蚓没有落下来')
    for _, row in pairs(link:loot_snapshot()) do
      local id = row.id or row.Id
      if not before[id] and row.itemId == WORM then return id end
    end
    error('地面快照里找不到刚落的蚯蚓')
  end

  local function on_ground(id)
    for _, row in pairs(link:loot_snapshot()) do
      if type(row) == 'table' and (row.id or row.Id) == id then return true end
    end
    return false
  end

  local function pick(player, id)
    return link:request('ItemBarAction', player, { action = 'Pickup', value = tostring(id) })
  end

  it('一次成功拾取同时让库存 +1 与任务计数 +1', function()
    local player = link:join(4101, { position = SPOT })
    local loot_id = place_worm()
    local quest = assert(quest_of(player), '玩家树上没有挂 PlayerQuest')
    local bait_before = held_worm(player)
    assert.same(1, quest:get_state(player).step)
    assert.same(0, quest:get_state(player).count)

    pick(player, loot_id)
    link:advance(1)

    assert.same(bait_before + 1, held_worm(player), '成功拾取后权威库存没有加蚯蚓')
    assert.is_false(on_ground(loot_id), '成功拾取后地面还留着这一份蚯蚓')
    assert.same(1, quest:get_state(player).count, '成功拾取后任务计数没有推进')
    assert.same(1, link:data(player).extra.quest.count, '任务计数没有落进权威存档')
    assert.same(bait_before + 1, link:data(player).data.Bait.worm, '拾取的蚯蚓没有落进权威存档')
  end)

  it('重复事件与失败事件都不重复推进库存与任务', function()
    local player = link:join(4201, { position = SPOT })
    local far = link:join(4202, { position = FAR })
    local first = place_worm()
    local second = place_worm()
    local quest = assert(quest_of(player))
    local bait_before, far_bait_before = held_worm(player), held_worm(far)

    pick(player, first)
    link:advance(1)
    assert.same(bait_before + 1, held_worm(player))
    assert.same(1, quest:get_state(player).count)

    -- 同一个地面 id 再来一次：物品已经不在了，库存与任务都不能再涨
    pick(player, first)
    link:advance(1)
    assert.same(bait_before + 1, held_worm(player), '重复事件又加了一份库存')
    assert.same(1, quest:get_state(player).count, '重复事件又推进了一次任务')

    -- 超距的玩家拾取失败：两边的可观察状态都不变，地面物品还在
    pick(far, second)
    link:advance(1)
    assert.same(far_bait_before, held_worm(far), '超距拾取竟然加到了库存')
    assert.same(0, quest_of(far):get_state(far).count, '失败事件推进了任务')
    assert.is_true(on_ground(second), '失败事件把地面物品弄丢了')

    -- 换回站在跟前的玩家：计数继续往下走，不被上一次事件吞掉
    pick(player, second)
    link:advance(1)
    assert.same(bait_before + 2, held_worm(player))
    assert.same(2, quest:get_state(player).count, '第二次成功拾取没有继续计数')
  end)
end)
