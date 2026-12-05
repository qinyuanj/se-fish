-- 条款 9-04 与 9-05（docs/acceptance/09-multiplayer-rules.md）：
-- 9-04：多人同场时活鱼、地面物品、摆渡与设施仍是共享世界里的同一份权威副本，
--       不因当前单人开发而改成按玩家各存一份；
-- 9-05：伤害、抢救与队伍变更在重复请求、同时触发和断线重连下都只结算一次，
--       重放同一请求不产生第二次效果（抢救段见 tests/native/spec/09_rescue_test.lua，
--       本文件补齐「伤害」与「队伍变更」两段完整黑盒断言）。
--
-- 黑盒入口：本地多连接夹具 tests/support/local_link.lua 装配真实 ServerRuntime、
-- SharedWorldTree（GroundLoot / FerryRoute / SquadDock / BaitSpots）、LifeFacade 与 FishHost。
-- 失败方式（先列后写）：
--   1. 多人同场时活鱼、地面物品、摆渡或设施被拆成按玩家各自一份，玩家间互相不可见或各自结算（9-04）；
--   2. 同一伤害 hit 重复触发、并发致命攻击或目标断线重连后重放同一 hit 产生第二次扣血（9-05 伤害）；
--   3. 小队邀请接受/拒绝/离队在重复请求、并发竞争或断线重连重放时产生重复成员或二次解散（9-05 队伍变更）。
local GameCfg = require('common.rules.game_cfg')
local Link = assert(loadfile('tests/support/local_link.lua'))()

local ARENA = { x = 241, y = 6, z = 0 }

local VEC_MT
VEC_MT = {
  __add = function(a, b) return setmetatable({ x = a.x + b.x, y = a.y + b.y, z = a.z + b.z }, VEC_MT) end,
  __sub = function(a, b) return setmetatable({ x = a.x - b.x, y = a.y - b.y, z = a.z - b.z }, VEC_MT) end,
  __mul = function(a, b)
    if type(a) == 'number' then return setmetatable({ x = a * b.x, y = a * b.y, z = a * b.z }, VEC_MT) end
    return setmetatable({ x = a.x * b, y = a.y * b, z = a.z * b }, VEC_MT)
  end,
}

local function vec(x, y, z)
  return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, VEC_MT)
end

local function at(base, dx, dz)
  return vec(base.x + (dx or 0), base.y, base.z + (dz or 0))
end

local function last_sent_for(link, channel, user_id)
  local found
  for _, row in ipairs(link.sent[channel] or {}) do
    if row.userId == user_id then found = row.payload end
  end
  return found
end

local function count_sent(link, channel, predicate)
  local n = 0
  for _, row in ipairs(link.sent[channel] or {}) do
    if not predicate or predicate(row) then n = n + 1 end
  end
  return n
end

local function signal()
  local slots = {}
  return {
    Connect = function(_, fn)
      slots[#slots + 1] = fn
      return { Disconnect = function() end }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(slots) }) do fn(...) end
    end,
  }
end

describe('条款 9-04 / 9-05 共享世界权威副本与伤害/队伍变更幂等', function()
  local link, old_quaternion

  before_each(function()
    old_quaternion = rawget(_G, 'Quaternion')
    _G.Quaternion = {
      FromEuler = function(x, y, z) return { x = x or 0, y = y or 0, z = z or 0 } end,
      FromEulerAngles = function(x, y, z)
        return {
          x = x or 0, y = y or 0, z = z or 0,
          GetForward = function() return vec(0, 0, 1) end,
        }
      end,
      New = function(x, y, z, w) return { x = x or 0, y = y or 0, z = z or 0, w = w or 1 } end,
    }
    link = Link.open()
    _G.Vector3 = { New = vec }
    local orig_get_service = _G.game.GetService
    local unit_seq = 0
    _G.game.GetService = function(self, name)
      local svc = orig_get_service(self, name)
      if name == 'World' and type(svc) == 'table' and type(svc.CreateUnit) == 'function' then
        local orig_create = svc.CreateUnit
        return setmetatable({
          CreateUnit = function(world_self, kind, props)
            local unit = orig_create(world_self, kind, props)
            unit_seq = unit_seq + 1
            unit.UnitId = unit.UnitId or unit_seq
            unit.OnLiftedBegin = unit.OnLiftedBegin or signal()
            unit.OnLiftedEnd = unit.OnLiftedEnd or signal()
            unit.AddNoCollisionPairWithUnit = unit.AddNoCollisionPairWithUnit or function() end
            unit.Rotation = unit.Rotation or { GetForward = function() return vec(0, 0, 1) end }
            if props and props.EnableController and not unit.Controller then
              unit.Controller = {
                Health = 300, MaxHealth = 300,
                HealthChanged = signal(), Died = signal(),
                TakeDamage = function(ctrl, amount)
                  ctrl.Health = math.max(0, ctrl.Health - amount)
                  ctrl.HealthChanged:Fire(ctrl.Health)
                end,
              }
            end
            return unit
          end,
        }, { __index = svc })
      end
      return svc
    end
  end)
  after_each(function()
    if link then link:close() end
    _G.Quaternion = old_quaternion
  end)

  -- ===== 9-04：共享世界权威副本 =====

  it('9-04 多人同场时活鱼、地面物品、摆渡与设施共用共享世界的同一份权威副本', function()
    local a = link:join(9401, { position = at(ARENA, 0, 0) })
    local b = link:join(9402, { position = at(ARENA, 1, 0) })
    local c = link:join(9403, { position = at(ARENA, 2, 0) })
    local runtime = link.lifeHost.runtime
    local world = runtime:get_world()

    -- 1. 活鱼：玩家 A 钓起并放下活鱼，全服共享同一份权威活鱼实例，对多玩家可见且同步受击。
    a.Character.Controller.Lift = function(_, body)
      if body and body.OnLiftedBegin then body.OnLiftedBegin:Fire(a.Character) end
    end
    assert.is_truthy(runtime:receive_landed(a, { fishId = 'bass', mult = 1, reelSerial = 9401 }))
    assert.is_true(runtime:drop_fish(a), '玩家 A 放下活鱼失败')
    local snap_all = runtime:fish_snapshot()
    assert.is_true(#snap_all >= 1, '共享世界应存在已放下的活鱼实例')
    local fish = snap_all[#snap_all]
    local fish_id = fish.id
    local hp_before = fish.health
    -- 对共享活鱼造成伤害后，任意视角读取的都是同一份剩余血量。
    assert.is_true(runtime:damage_fish(fish_id, 10), '对共享活鱼造成伤害失败')
    local after_all = runtime:fish_snapshot()
    local found_after
    for _, row in ipairs(after_all) do
      if row.id == fish_id then found_after = row break end
    end
    assert.is_not_nil(found_after, '活鱼受击后仍应在共享世界内')
    assert.is_true(found_after.health < hp_before, '共享活鱼血量应同步扣减')

    -- 2. 地面物品：落到共享世界的同一份实例；创建者离场不带走，两人抢拾只结算一次。
    local loot = assert(link:Loot('bass', at(ARENA, 0, 0)), '共享地面物品生成失败')
    assert.same(1, #link:loot_snapshot())
    assert.is_true(link:leave(a))
    assert.same(1, #link:loot_snapshot(), '玩家离场不得带走共享地面物品')
    assert.is_true(link:pickup(b, loot.id or loot.Id), '玩家 B 拾取共享地面物品失败')
    assert.is_false(link:pickup(c, loot.id or loot.Id), '玩家 C 不得再次拾取已被取走的同一份物品')
    assert.same(0, #link:loot_snapshot())

    -- 3. 摆渡与设施：全部钓鱼区的摆渡航线、鱼饵刷新点与地面物品 Dock 挂在全局唯一共享世界上，
    --    而非按玩家各自存一份。
    local tree_b = runtime:get_player_tree(b.UserId)
    local tree_c = runtime:get_player_tree(c.UserId)
    assert.is_not_nil(tree_b)
    assert.is_not_nil(tree_c)
    assert.is_nil(tree_b.ferry_routes, '摆渡航线不得按玩家树各自存一份')
    assert.is_nil(tree_c.ground_loot, '地面物品不得按玩家树各自存一份')
    assert.is_not_nil(world.ferry, '共享世界必须持有唯一摆渡控制器')
    for _, zone_cfg in ipairs(GameCfg.Zones) do
      local zone = world:get_zone(zone_cfg.Id)
      assert.is_not_nil(zone, '共享世界缺少钓鱼区：' .. zone_cfg.Id)
      assert.is_not_nil(zone.ground_loot, zone_cfg.Id .. ' 缺少共享地面物品 Dock')
      assert.is_not_nil(zone.bait_spots, zone_cfg.Id .. ' 缺少共享鱼饵设施 Dock')
      assert.is_not_nil(zone.ferry_routes, zone_cfg.Id .. ' 缺少共享摆渡航线 Dock')
    end
  end)

  -- ===== 9-05（伤害段）：重复请求、同时触发与断线重连幂等 =====

  it('9-05 伤害在重复请求、同时致命触发与断线重连重放同一命中下都只结算一次', function()
    local attacker1 = link:join(9501, { position = at(ARENA, 0, 0) })
    local attacker2 = link:join(9502, { position = at(ARENA, 0.5, 0) })
    local target = link:join(9503, { position = at(ARENA, 1, 0) })
    local vitals = link.managers.Vitals
    local max_hp = GameCfg.Vitals.MaxHealth

    -- 1. 重复请求：同一 hit 连续应用两次，只扣一次血。
    local shared_hit = vitals:new_hit(attacker1, 'melee')
    local ok1, actual1 = vitals:apply_hit(shared_hit, target, 40)
    local ok2, actual2 = vitals:apply_hit(shared_hit, target, 40)
    assert.is_true(ok1)
    assert.same(40, actual1)
    assert.is_false(ok2, '重放同一 hit 不得产生第二次伤害')
    assert.is_nil(actual2)
    assert.same(max_hp - 40, target.Character.Controller.Health)

    -- 2. 断线重连重放：目标离场重连后（同一 UserId），重放旧的同一 hit 仍不产生第二次伤害。
    assert.is_true(link:leave(target))
    local reconnected = link:join(9503, { position = at(ARENA, 1, 0) })
    local hp_after_reconnect = reconnected.Character.Controller.Health
    local ok_replay = vitals:apply_hit(shared_hit, reconnected, 40)
    assert.is_false(ok_replay, '断线重连后重放同一 hit 不得再次扣血')
    assert.same(hp_after_reconnect, reconnected.Character.Controller.Health)

    -- 3. 同时触发（并发致命伤害）：两名攻击者同时造成致命伤害，只结算一次进入濒死，
    --    第二击被拦截，不产生二次扣血或直接跳过濒死死亡。
    local lethal1 = vitals:new_hit(attacker1, 'gun')
    local lethal2 = vitals:new_hit(attacker2, 'gun')
    local first_ok = vitals:apply_hit(lethal1, reconnected, max_hp + 50)
    local second_ok = vitals:apply_hit(lethal2, reconnected, max_hp + 50)
    assert.is_true(first_ok, '第一记致命伤害应使目标进入濒死')
    assert.is_false(second_ok, '并发第二记致命伤害不得在濒死后再次结算')
    assert.same('downed', link:phase(reconnected))
    assert.same(1, reconnected.Character.Controller.Health)
  end)

  -- ===== 9-05（队伍变更段）：重复请求、同时触发与断线重连幂等 =====

  it('9-05 队伍变更在重复请求、同时触发与断线重连重放旧请求下都只结算一次', function()
    local p1 = link:join(9511, { position = at(ARENA, 0, 0) })
    local p2 = link:join(9512, { position = at(ARENA, 0.5, 0) })
    local p3 = link:join(9513, { position = at(ARENA, 1, 0) })
    local p4 = link:join(9514, { position = at(ARENA, 1.5, 0) })
    local squad = link.managers.Squad

    -- 1. 重复接受：同一邀请连续两次 Accept，只入队一次，第二次返回 no-invite 且名单无重复。
    link:Squad(p1, { action = 'Invite', targetUserId = p2.UserId })
    link:Squad(p2, { action = 'Accept', fromUserId = p1.UserId })
    assert.is_true(last_sent_for(link, 'SquadResult', p2.UserId).ok)
    assert.same(2, squad:count(p1))
    link:Squad(p2, { action = 'Accept', fromUserId = p1.UserId })
    local dup_accept = last_sent_for(link, 'SquadResult', p2.UserId)
    assert.is_false(dup_accept.ok)
    assert.same('no-invite', dup_accept.reason)
    assert.same(2, squad:count(p1))

    -- 2. 重复拒绝：同一邀请连续两次 Decline，第一次生效、第二次返回 no-invite。
    link:Squad(p1, { action = 'Invite', targetUserId = p3.UserId })
    link:Squad(p3, { action = 'Decline' })
    assert.is_true(last_sent_for(link, 'SquadResult', p3.UserId).ok)
    link:Squad(p3, { action = 'Decline' })
    local dup_decline = last_sent_for(link, 'SquadResult', p3.UserId)
    assert.is_false(dup_decline.ok)
    assert.same('no-invite', dup_decline.reason)

    -- 3. 同时触发（3 人满员竞争）：p3 和 p4 同时收到来自 p1 的邀请并连续 Accept，
    --    只有先接受的 p3 入队，p4 被拒（full），小队人数严格停在 3。
    link:Squad(p1, { action = 'Invite', targetUserId = p3.UserId })
    link:Squad(p1, { action = 'Invite', targetUserId = p4.UserId })
    link:Squad(p3, { action = 'Accept', fromUserId = p1.UserId })
    link:Squad(p4, { action = 'Accept', fromUserId = p1.UserId })
    assert.is_true(squad:same_squad(p1, p3))
    assert.is_false(squad:same_squad(p1, p4))
    assert.same(3, squad:count(p1))
    local p4_res = last_sent_for(link, 'SquadResult', p4.UserId)
    assert.is_false(p4_res.ok)
    assert.same('full', p4_res.reason)

    -- 4. 断线重连重放：p3 离线后重连，只恢复一次到原小队且成员无重复；
    --    重放离线前的旧 Accept 不产生第二次入队。
    assert.is_true(link:leave(p3))
    assert.same(2, squad:count(p1))
    local p3_back = link:join(9513, { position = at(ARENA, 1, 0) })
    assert.is_true(squad:same_squad(p1, p3_back))
    assert.same(3, squad:count(p1))
    link:Squad(p3_back, { action = 'Accept', fromUserId = p1.UserId })
    assert.is_false(last_sent_for(link, 'SquadResult', p3_back.UserId).ok)
    assert.same(3, squad:count(p1))

    -- 5. 重复离队与并发离队解散：先让 p3 离队变为 2 人小队，再让 p1 与 p2 同时 Leave，
    --    随后 p1 重复 Leave；解散只触发一次，不残留小队归属。
    link:Squad(p3_back, { action = 'Leave' })
    assert.same(2, squad:count(p1))
    local states_before = count_sent(link, 'SquadState', function(row)
      return row.payload and row.payload.notice == 'left'
    end)
    link:Squad(p1, { action = 'Leave' })
    assert.is_false(squad:same_squad(p1, p2))
    assert.same(0, squad:count(p1))
    assert.same(0, squad:count(p2))
    link:Squad(p2, { action = 'Leave' })
    link:Squad(p1, { action = 'Leave' })
    assert.same(0, squad:count(p1))
    assert.same(0, squad:count(p2))
    local states_after = count_sent(link, 'SquadState', function(row)
      return row.payload and row.payload.notice == 'left'
    end)
    -- 仅 p1 首次离队触发一次 left/解散广播（p1 与 p2 各收一条 notice='left'），后续两次重放不再触发解散通知。
    assert.same(states_before + 2, states_after, '重复/并发离队不得触发第二次解散通知')
  end)
end)
