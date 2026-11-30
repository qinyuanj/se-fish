-- #CRAP 切片 07：combat 阶段补行为测试。
-- 目标：把 handle_combat_request / publish_combat 这类"只被其它用例间接蹭到"的入口钉住，
-- 并顺带覆盖目标筛选（is_target_valid / choose_target）与帧推进（update_combat）的分支。
-- 夹具用手写最小管理器 + 手写鱼/玩家表，不拉整棵 FishTree，失败时定位到单条分支。
local CombatPhase = require('server.gameplay.fish_phases.combat')
local GameCfg = require('common.game_cfg')

local function vec(x, y, z) return { x = x, y = y, z = z } end

local function capturePrint()
  local saved = _G.print
  local lines = {}
  _G.print = function(...)
    local words = {}
    for _, value in ipairs({ ... }) do words[#words + 1] = tostring(value) end
    lines[#lines + 1] = table.concat(words, ' ')
  end
  return function() _G.print = saved end, lines
end

--- 造一个只装了 CombatPhase 方法的最小管理器：players / remove / set_state 等副作用桩自己记日志。
local function newManager()
  local mgr = {
    Fish = {},
    State = { escaping = 'escaping' },
    players_list = {},
    calls = {},
    bites = {},
    sent = {},
    all = {},
  }
  mgr.Vitals = {
    can_take_damage = function(_, player)
      return player ~= nil and player.alive ~= false and (player.health or 100) > 0
    end,
  }
  mgr.AiTarget = {
    set_focus = function(_, fish, player) mgr.calls[#mgr.calls + 1] = { 'focus', fish, player } end,
    select = function(_, _, candidates)
      table.sort(candidates, function(a, b)
        if a.damage ~= b.damage then return a.damage > b.damage end
        return a.distance < b.distance
      end)
      return candidates
    end,
  }
  function mgr:players() return self.players_list end
  function mgr:remove(fish) self.calls[#self.calls + 1] = { 'remove', fish } end
  function mgr:boss_phase_enabled() return self.boss_phase == true end
  function mgr:update_boss_phase(fish, now) self.calls[#self.calls + 1] = { 'boss', fish, now } end
  function mgr:end_boss_attack(fish, reason) self.calls[#self.calls + 1] = { 'end_boss_attack', reason } end
  function mgr:release_carried(fish, carrier, reason) self.calls[#self.calls + 1] = { 'release_carried', reason } end
  function mgr:set_state(fish, state)
    fish.State = state
    self.calls[#self.calls + 1] = { 'set_state', state }
  end
  function mgr:set_heading(fish, fx, fz) self.calls[#self.calls + 1] = { 'set_heading', fx, fz } end
  function mgr:update_escaping(fish, now) self.calls[#self.calls + 1] = { 'update_escaping', now } end
  CombatPhase.install(mgr, {
    distanceSq = function(a, b) return (a.x - b.x) ^ 2 + (a.z - b.z) ^ 2 end,
    readPosition = function(unit) return unit and unit.Position or nil end,
    flatDirection = function(dx, dz) return dx, dz end,
    towardWater = function(pos) return pos.x, pos.z end,
    inWater = function(pos) return pos.y < 0 end,
    publishBite = function(_, payload) mgr.bites[#mgr.bites + 1] = payload end,
  })
  return mgr
end

--- 鱼：默认停在战斗中、招式 bite、朝向水面外（陆地）。
local function newFish(id, fishId)
  return {
    Id = id,
    fish_id = fishId or 'alligatorGar',
    State = 'combat',
    carrier = { body = { Position = vec(0, 0, 0) } },
    threat = {},
    Move = { Name = 'bite', Center = vec(0, 0, 0) },
    Phase = { Phase = 'land' },
    flee_at = 1000,
  }
end

local function newPlayer(id, x, z)
  return { UserId = id, alive = true, health = 100,
    Character = { Position = vec(x or 0, 0, z or 0), Controller = { Health = 100 } } }
end

local function callNames(mgr)
  local names = {}
  for _, call in ipairs(mgr.calls) do names[#names + 1] = call[1] .. ':' .. tostring(call[2]) end
  return table.concat(names, ',')
end

describe('crap2_07 combat 阶段', function()
  local mgr, savedVector3

  before_each(function()
    savedVector3 = rawget(_G, 'Vector3')
    _G.Vector3 = savedVector3 or { New = function(x, y, z) return { x = x, y = y, z = z } end }
    mgr = newManager()
  end)
  after_each(function()
    _G.Vector3 = savedVector3
  end)

  it('handle_combat_request 没有玩家或没有频道时返回 false', function()
    assert(not mgr:handle_combat_request(nil), '没玩家必须拒绝')
    assert(not mgr:handle_combat_request(newPlayer(1)), '没战斗频道必须拒绝')
  end)

  it('handle_combat_request 只给已公布的战斗鱼发快照', function()
    local sent = {}
    mgr.combat_re = { FireClient = function(_, player, payload) sent[#sent + 1] = { player, payload } end }
    local live = newFish(11)
    live.combat_published = true
    local quiet = newFish(12)
    mgr.Fish = { [11] = live, [12] = quiet }
    local player = newPlayer(7)
    assert(mgr:handle_combat_request(player) == true, '成功路径返回 true')
    assert(#sent == 1, '只发已公布的鱼，实际发了 ' .. #sent)
    assert(sent[1][1] == player, '快照发给请求的玩家')
    assert(sent[1][2].id == 11, '快照带鱼 Id')
  end)

  it('handle_combat_request 单条发送失败只打日志并继续', function()
    local restore, lines = capturePrint()
    local fired = {}
    mgr.combat_re = { FireClient = function(_, _, payload)
      fired[#fired + 1] = payload.id
      if payload.id == 21 then error('fire-failed') end
    end }
    local bad = newFish(21)
    bad.combat_published = true
    local good = newFish(22)
    good.combat_published = true
    mgr.Fish = { [21] = bad, [22] = good }
    assert(mgr:handle_combat_request(newPlayer(1)) == true)
    restore()
    assert(#fired == 2, '两条都要尝试，实际 ' .. #fired)
    local hit = false
    for _, line in ipairs(lines) do
      if line:find('战斗快照发送失败', 1, true) then hit = true end
    end
    assert(hit, '发送失败必须打日志')
  end)

  it('publish_combat 对没配战斗的鱼种直接跳过', function()
    local fish = newFish(31, 'not-a-fish')
    mgr.combat_publisher = function() error('不该被调用') end
    mgr:publish_combat(fish)
    assert(fish.combat_published == nil, '没战斗配置不写公布状态')
  end)

  it('publish_combat 离场且从未公布过时不广播', function()
    local fish = newFish(32)
    fish.combat_published = nil
    mgr.combat_publisher = function(payload) mgr.sent[#mgr.sent + 1] = payload end
    mgr:publish_combat(fish, true)
    assert(#mgr.sent == 0, '没公布过就不必发离场')
    assert(fish.combat_published == nil, '离场不改公布状态')
  end)

  it('publish_combat 逃跑态按未公布处理并广播', function()
    local fish = newFish(33)
    fish.State = 'escaping'
    mgr.combat_publisher = function(payload) mgr.sent[#mgr.sent + 1] = payload end
    mgr:publish_combat(fish)
    assert(#mgr.sent == 1, '逃跑也要广播一次')
    assert(fish.combat_published == false, '逃跑态算未公布')
    assert(mgr.sent[1].state == 'escaping', '载荷带逃跑态')
  end)

  it('publish_combat 没有广播通道时只记状态', function()
    local fish = newFish(34)
    assert(mgr:publish_combat(fish) == nil and fish.combat_published == true, '没通道也要记已公布')
  end)

  it('publish_combat 回退到 RemoteEvent 全量广播', function()
    mgr.combat_re = { FireAllClients = function(_, payload) mgr.all[#mgr.all + 1] = payload end }
    mgr:publish_combat(newFish(35))
    assert(#mgr.all == 1, '没有注入 publisher 时走 RemoteEvent')
    assert(mgr.all[1].id == 35)
  end)

  it('publish_combat 广播抛错只打日志', function()
    local restore, lines = capturePrint()
    mgr.combat_publisher = function() error('broadcast-failed') end
    mgr:publish_combat(newFish(36))
    restore()
    local hit = false
    for _, line in ipairs(lines) do
      if line:find('战斗状态广播失败', 1, true) then hit = true end
    end
    assert(hit, '广播失败必须打日志')
  end)

  it('is_target_valid 逐条挡住无效目标', function()
    local pos = vec(0, 0, 0)
    assert(not mgr:is_target_valid(nil, pos, nil), '没玩家无效')
    local downed = newPlayer(2)
    downed.alive = false
    assert(not mgr:is_target_valid(downed, pos, nil), '倒下玩家无效')
    local noBody = newPlayer(3)
    noBody.Character = nil
    assert(not mgr:is_target_valid(noBody, pos, nil), '没角色无效')
    local dead = newPlayer(4)
    dead.health = 0
    assert(not mgr:is_target_valid(dead, pos, nil), '血量 0 无效')
    local ok, cp = mgr:is_target_valid(newPlayer(5, 3, 4), pos, nil)
    assert(ok == true and cp.x == 3 and cp.z == 4, '有效目标要回坐标')
  end)

  it('is_target_valid 按仇恨范围过滤', function()
    local params = { AggroRange = 5 }
    assert(mgr:is_target_valid(newPlayer(6, 3, 4), vec(0, 0, 0), params) == true, '5 格内有效')
    assert(not mgr:is_target_valid(newPlayer(7, 6, 0), vec(0, 0, 0), params), '超出仇恨范围无效')
  end)

  it('choose_target 有效覆盖目标直接聚焦', function()
    local fish = newFish(41)
    local player = newPlayer(9, 2, 0)
    fish.target_override = player
    local target, cp = mgr:choose_target(fish, vec(0, 0, 0), nil)
    assert(target == player and cp.x == 2, '覆盖目标直接返回')
    assert(mgr.calls[1][1] == 'focus', '要通知 AiTarget 聚焦')
  end)

  it('choose_target 覆盖目标失效时清空并回落到威胁值排序', function()
    local fish = newFish(42)
    local dead = newPlayer(8)
    dead.alive = false
    fish.target_override = dead
    local strong = newPlayer(10, 1, 0)
    local weak = newPlayer(11, 2, 0)
    local gone = newPlayer(12, 9, 9)
    mgr.players_list = { strong, weak }
    fish.threat = { [strong] = 5, [weak] = 1, [gone] = 9 }
    local target = mgr:choose_target(fish, vec(0, 0, 0), { AggroRange = 20 })
    assert(fish.target_override == nil, '失效覆盖要清掉')
    assert(target == strong, '按威胁值取第一')
    assert(fish.threat[gone] == nil, '离场玩家的仇恨要清掉')
    assert(fish.threat[strong] == 5, '在场玩家仇恨保留')
  end)

  it('update_combat 坐标读不到就移除', function()
    local fish = newFish(51)
    fish.carrier = { body = {} }
    mgr:update_combat(fish, 1)
    assert(mgr.calls[1][1] == 'remove' and mgr.calls[1][2] == fish, '读不到坐标要移除')
  end)

  it('update_combat 到点转逃跑并重设朝向', function()
    local fish = newFish(52)
    fish.flee_at = 10
    mgr.Ability = { remove_fish = function(_, f) mgr.calls[#mgr.calls + 1] = { 'remove_fish', f } end }
    mgr:update_combat(fish, 20)
    assert(fish.State == 'escaping', '要切到逃跑态')
    assert(fish.straight_escape == true, '要走直线逃跑')
    local names = callNames(mgr)
    assert(names:find('remove_fish', 1, true), '要把鱼从 Ability 摘掉：' .. names)
    assert(names:find('set_heading', 1, true), '要重设朝向：' .. names)
    assert(names:find('update_escaping:20', 1, true), '要立刻推一帧逃跑：' .. names)
  end)

  it('update_combat 腾空逃脱先把身体压回地面', function()
    local fish = newFish(53)
    fish.flee_at = 10
    fish.Move = { Name = 'dive', Center = vec(0, 5, 0) }
    fish.carrier.body.Position = vec(1, 9, 2)
    mgr:update_combat(fish, 20)
    assert(fish.carrier.body.Position.y == 5, '落地高度取移动中心 y，实际 ' .. tostring(fish.carrier.body.Position.y))
    assert(fish.State == 'escaping', '落地后照常转逃跑')
  end)

  it('update_combat 落地写入失败只打日志', function()
    local restore, lines = capturePrint()
    local fish = newFish(54)
    fish.flee_at = 10
    fish.Move = { Name = 'jump', Center = vec(0, 5, 0) }
    local flat = vec(3, 9, 4)
    fish.carrier.body = setmetatable({}, {
      __index = function(_, key) if key == 'Position' then return flat end end,
      __newindex = function() error('position-write-failed') end,
    })
    mgr:update_combat(fish, 20)
    restore()
    local hit = false
    for _, line in ipairs(lines) do
      if line:find('腾空逃脱落地失败', 1, true) then hit = true end
    end
    assert(hit, '落地失败要打日志')
    assert(fish.State == 'escaping', '落地失败也照常转逃跑')
  end)

  it('update_combat 被控时清零速度并原地不动', function()
    local fish = newFish(55)
    fish.controlled = true
    mgr.Modifier = { is_controlled = function(_, f) return f.controlled == true end }
    mgr:update_combat(fish, 5)
    local velocity = fish.carrier.body.LinearVelocity
    assert(velocity and velocity.x == 0 and velocity.y == 0 and velocity.z == 0, '被控要清零速度')
    assert(fish.State == 'combat', '被控不切态')
  end)

  it('update_combat 首领阶段交给 boss 相处理', function()
    local fish = newFish(56)
    mgr.boss_phase = true
    mgr:update_combat(fish, 7)
    local names = callNames(mgr)
    assert(mgr.calls[1][1] == 'boss' and mgr.calls[1][3] == 7, '要进首领相：' .. names)
  end)

  it('update_combat 无追捕配置的鱼走到帧尾也不报错', function()
    local fish = newFish(57, 'fish47Elite')
    assert(GameCfg.FishCombat[GameCfg.Fish.fish47Elite.Combat] == nil, '该鱼种本就没有追捕表')
    mgr:update_combat(fish, 7)
    assert(#mgr.calls == 0, '不应产生副作用调用')
    assert(fish.State == 'combat')
  end)

  it('combat_payload 分在场与离场两种形状', function()
    local fish = newFish(58)
    fish.carrier.body.Position = vec(5, 6, 7)
    local gone = mgr:combat_payload(fish, true)
    assert(gone.id == 58 and gone.state == 'gone', '离场载荷只带 id/state')
    local live = mgr:combat_payload(fish, false)
    assert(live.id == 58 and live.fishId == 'alligatorGar', '在场载荷带鱼种')
    assert(live.state == 'combat' and live.phase == 'land', '在场载荷带状态与阶段')
    assert(live.position.x == 5 and live.position.y == 6 and live.position.z == 7, '在场载荷带坐标')
  end)
end)
