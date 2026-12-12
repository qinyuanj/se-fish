-- PlayerLife 行为钉（CRAP 收尾轮次）：钉住即将被结构拆分的公开行为，
-- 重点补现有 spec 未触达的拒绝/失败分支。只走 Player 公开方法与引擎替身。
local LifeHost = require("tests.support.life_host")
local Player = require("server.gameplay.player")
local PlayerData = require("server.rules.player_data")
local GameCfg = require("common.rules.game_cfg")
local SpokeClock = require("common.rules.spoke_clock")

local function boot(opts)
  opts = opts or {}
  local host = LifeHost.start(opts)
  local player = LifeHost.player(11, 0, 0)
  local data = PlayerData.new(player)
  data:init()
  for key, value in pairs(opts.survival or {}) do
    data.extra.survival[key] = value
  end
  host:add(player, data)
  return host, player, data, host:tree(player)
end

local function join(host, user_id, x)
  local player = LifeHost.player(user_id, x or 0, 0)
  local data = PlayerData.new(player)
  data:init()
  host:add(player, data)
  return player, data, host:tree(player)
end

local function down(tree, player)
  assert.is_true(tree:apply_hit(tree:new_hit(nil, "fishAttack"), player, GameCfg.Vitals.MaxHealth + 10))
  assert.equals("downed", tree.states.life_phase:now())
  return tree
end

local function last_result(host)
  local rows = host.events.SurvivalResult and host.events.SurvivalResult.clients or {}
  return rows[#rows]
end

describe("PlayerLife 行为钉", function()
  local host

  local function fresh(opts)
    if host then host:shutdown() end
    local new_host, player, data, tree = boot(opts)
    host = new_host
    return host, player, data, tree
  end

  after_each(function()
    if host then host:shutdown() end
    host = nil
  end)

  it("扣血时控制器 TakeDamage 未造成变化则不提交状态也不广播", function()
    local host_local, player, _, tree = fresh()
    player.Character.Controller.TakeDamage = function() return true end
    local before = tree.states.health:now()
    local ok = tree:apply_hit(tree:new_hit(nil, "fishAttack"), player, 10)
    assert.is_false(ok)
    assert.equals(before, tree.states.health:now())
    local notices = host_local.events.DamageNotice and host_local.events.DamageNotice.clients or {}
    assert.equals(0, #notices)
  end)

  it("死亡相位处于 recovering 时不接受伤害", function()
    local _, player, _, tree = fresh({ survival = { downed = true, health = 1 } })
    assert.equals("dead", tree.states.life_phase:now())
    assert.is_false(tree:apply_hit(tree:new_hit(nil, "fishAttack"), player, 10))
  end)

  it("未登记来源攻击他人被拒绝，攻击对象用角色对象可解析", function()
    local host_local, _, _, tree = fresh()
    local other = join(host_local, 12, 1)
    local outsider = LifeHost.player(99, 0, 0)
    local other_health = other.Character.Controller.Health
    assert.is_false(tree:apply_hit(tree:new_hit(outsider, "fishAttack"), other, 5))
    assert.equals(other_health, other.Character.Controller.Health)

    local hit = tree:new_hit(nil, "fishAttack")
    assert.is_true(tree:apply_hit(hit, other.Character, 5))
    assert.equals(other_health - 5, other.Character.Controller.Health)
  end)

  it("重登恢复 resolve_request 返回 replay 时不执行恢复，保留死亡相位", function()
    local executions = 0
    local _, _, _, tree = fresh({
      survival = { downed = true, health = 1 },
      save = {
        resolve_request = function() return nil, "replay" end,
        execute = function()
          executions = executions + 1
          return true
        end,
      },
    })
    assert.equals("dead", tree.states.life_phase:now())
    assert.equals(0, executions)
    host:advance(GameCfg.Survival.DeadSec + 1)
    assert.equals("dead", tree.states.life_phase:now())
    assert.equals(0, executions)
  end)

  it("抢救受理拒绝路径：busy", function()
    local host_local, player, _, tree = fresh({
      platform = {
        show_ad = function() return true end,
        purchase = function() return true end,
      },
    })
    local rescuer = join(host_local, 12, 1)
    down(tree, player)
    assert.is_true(tree:handle_survival_action({ action = "FullRevive", mode = "ad", seq = 1 }, true))
    local ok, reason = host_local:tree(rescuer):begin_rescue(player)
    assert.is_false(ok)
    assert.equals("busy", reason)
  end)

  it("抢救受理拒绝路径：施救者濒死", function()
    local host_local, player, _, tree = fresh()
    local rescuer, _, rescuer_tree = join(host_local, 12, 1)
    down(tree, player)
    down(rescuer_tree, rescuer)
    local ok, reason = rescuer_tree:begin_rescue(player)
    assert.is_false(ok)
    assert.equals("rescuer-downed", reason)
  end)

  it("抢救受理拒绝路径：施救者无法行动", function()
    local host_local, player, _, tree = fresh()
    local _, _, rescuer_tree = join(host_local, 12, 1)
    down(tree, player)
    rescuer_tree.states.life_phase:set("alive")
    rescuer_tree:apply_modifier("paralyze", { duration = 5 })
    local ok, reason = rescuer_tree:begin_rescue(player)
    assert.is_false(ok)
    assert.equals("rescuer-cannot-act", reason)
  end)

  it("抢救受理拒绝路径：无位置与超距", function()
    local host_local, player, _, tree = fresh()
    local rescuer, _, rescuer_tree = join(host_local, 12, 1)
    down(tree, player)

    rescuer.Character.Position = nil
    local ok, reason = rescuer_tree:begin_rescue(player)
    assert.is_false(ok)
    assert.equals("no-position", reason)

    rescuer.Character.Position = { x = GameCfg.Rescue.Range + 1, y = 0, z = 0 }
    ok, reason = rescuer_tree:begin_rescue(player)
    assert.is_false(ok)
    assert.equals("too-far", reason)
  end)

  it("抢救受理拒绝路径：施救者未登记", function()
    local _, player, _, tree = fresh()
    down(tree, player)
    local ok, reason = tree:_accept_rescue(LifeHost.player(99, 0, 0))
    assert.is_false(ok)
    assert.equals("no-rescuer", reason)
  end)

  it("呼救按冷却节流，冷却结束后再广播一次", function()
    local host_local, player, _, tree = fresh()
    join(host_local, 12, 1)
    down(tree, player)
    assert.is_true(tree:handle_survival_action({ action = "CallHelp" }, true))
    local helps = host_local.events.SurvivalHelp and host_local.events.SurvivalHelp.clients or {}
    assert.equals(1, #helps)
    assert.equals(GameCfg.Survival.HelpCries[1], helps[1].value.text)

    assert.is_true(tree:handle_survival_action({ action = "CallHelp" }, true))
    assert.equals(1, #helps, "冷却内不重复广播")

    host_local:advance(GameCfg.Survival.HelpCooldownSec + 0.1)
    assert.is_true(tree:handle_survival_action({ action = "CallHelp" }, true))
    assert.equals(2, #helps)
    assert.equals(GameCfg.Survival.HelpCries[2], helps[2].value.text)
  end)

  it("肾上腺素 replay 不扣道具", function()
    local item_id = GameCfg.Survival.AdrenalineItemId
    local executions = 0
    local host_local, player, data, tree = fresh({
      save = {
        resolve_request = function() return nil, "replay" end,
        execute = function()
          executions = executions + 1
          return true
        end,
      },
    })
    data.data.containers[GameCfg.Items.ContainerId.ItemBar][1] = { itemId = item_id, count = 1 }
    down(tree, player)
    assert.is_true(tree:handle_survival_action({ action = "UseAdrenaline", seq = 1 }, true))
    local result = last_result(host_local)
    assert.is_false(result.value.ok)
    assert.equals("replay", result.value.reason)
    assert.equals(1, data:item_count(item_id))
    assert.equals(0, executions)
    assert.equals("downed", tree.states.life_phase:now())
  end)

  it("肾上腺素缺存档接口回 unavailable", function()
    local _, player, _, tree = fresh()
    down(tree, player)
    assert.is_true(tree:handle_survival_action({ action = "UseAdrenaline", seq = 1 }, true))
    local result = last_result(host)
    assert.is_false(result.value.ok)
    assert.equals("unavailable", result.value.reason)
  end)

  it("成长写入改变移速时 reapply_growth 采用成长后的值", function()
    local _, player, _, tree = fresh({
      growth_writer = function(target)
        target.Character.Controller.WalkSpeed = 20
        return true
      end,
    })
    assert.is_true(tree:reapply_growth())
    assert.equals(20, player.Character.Controller.WalkSpeed)
  end)

  it("成长后移速读取失败时 reapply_growth 返回失败", function()
    local real
    local _, player, _, tree = fresh({
      growth_writer = function(target)
        target.Character.Controller = setmetatable({}, {
          __index = function(_, key)
            if key == "WalkSpeed" then error("walkspeed-read-denied") end
            return real[key]
          end,
          __newindex = function(_, key, value)
            if key == "WalkSpeed" then error("walkspeed-write-denied") end
            real[key] = value
          end,
        })
        return true
      end,
    })
    real = player.Character.Controller
    local ok, err = tree:reapply_growth()
    assert.is_false(ok)
    assert.is_not_nil(err)
  end)

  it("满血复活拒绝路径：非法模式", function()
    local host_local, player, _, tree = fresh()
    down(tree, player)
    assert.is_true(tree:handle_survival_action({ action = "FullRevive", mode = "bad", seq = 1 }, true))
    assert.equals("invalid", last_result(host_local).value.reason)
  end)

  it("满血复活拒绝路径：恢复中", function()
    local host_local, _, _, tree = fresh({ survival = { downed = true, health = 1 } })
    assert.is_true(tree:handle_survival_action({ action = "FullRevive", mode = "ad", seq = 1 }, true))
    assert.equals("recovering", last_result(host_local).value.reason)
  end)

  it("满血复活拒绝路径：平台不可用", function()
    local host_local, player, _, tree = fresh()
    down(tree, player)
    assert.is_true(tree:handle_survival_action({ action = "FullRevive", mode = "ad", seq = 1 }, true))
    assert.equals("unavailable", last_result(host_local).value.reason)
  end)

  it("建树挂载窗口内触发 on_second 时 TreeBehavior 已就绪且不抛 nil 异常", function()
    local clock = SpokeClock.new(100)
    local player = LifeHost.player(19, 0, 0)
    local data = PlayerData.new(player)
    data:init()
    data.load_state = "ready"
    data.Player = player

    local observed = {}
    local errors = {}
    local tree = Player.spawn({
      player = player,
      data = data,
      clock = clock,
      logger = {
        error = function(_, ...)
          errors[#errors + 1] = table.concat({ ... }, " ")
        end,
      },
      mounts = {
        survival = function(_, handle)
          observed.tree_before_return = handle.tree
          observed.hunger_before = handle.states.hunger:now()
          clock:advance(1)
          observed.hunger_after = handle.states.hunger:now()
          observed.disposed = handle:is_disposed()
          observed.faulted = handle:is_faulted()
          observed.fault = handle:fault()
        end,
      },
    })

    assert.is_nil(tree:fault())
    assert.is_nil(observed.tree_before_return)
    assert.is_false(observed.disposed)
    assert.is_false(observed.faulted)
    assert.is_nil(observed.fault)
    assert.is_true(observed.hunger_after < observed.hunger_before)
    assert.same({}, errors)
    assert.is_false(tree:is_disposed())
    assert.is_false(tree:is_faulted())
    tree:dispose()
    assert.is_true(tree:is_disposed())
  end)
end)
