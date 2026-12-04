-- #441 特殊道具「哥斯拉」接入迷你自定义模型与吐息动作（原生行为测试）
-- 覆盖：
--   1. 配置真源：Special.godzilla 使用 FishCustomAssets.GodzillaMini、0.25 缩放、AnimatedUnit 与 fish_056_a_attack；
--   2. 选中挂载：SkeletalSocketMount + 无碰撞迷你 AnimatedUnit（无 ModelColor1，不碰角色外观通道）；
--   3. 原子吐息：安全调用 PlayAnimation('fish_056_a_attack', { looped = false, speed = 1 })，伤害/冷却/预警照常；
--   4. 降级容错：AnimatedUnit 建点失败降级静态 WorldUnit；无 PlayAnimation 或 PlayAnimation 抛错静默降级；
--   5. 显式销毁顺序：切槽、取消选中、吐息打断、濒死/死亡、玩家离场均先销毁子体再销毁挂点，零残留零报错。
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local GameCfg = require("common.rules.game_cfg")
local ServerRuntime = require("server.runtime.server_runtime")

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return {
        Disconnect = function()
          for i, h in ipairs(handlers) do
            if h == fn then table.remove(handlers, i) return end
          end
        end,
      }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
    end,
  }
end

local function vec(x, y, z)
  return { x = x, y = y, z = z }
end

local function make_character(x, y, z, fx, fz)
  local character = {
    Position = vec(x, y, z),
    Rotation = { GetForward = function() return { x = fx or 0, y = 0, z = fz or 1 } end },
    Controller = {
      GravityEnabled = true,
      WalkSpeed = 6,
      Health = GameCfg.Vitals.MaxHealth,
      MaxHealth = GameCfg.Vitals.MaxHealth,
      TakeDamage = function(self, amount) self.Health = self.Health - amount end,
      Reborn = function(self) self.Health = self.MaxHealth end,
    },
    Calls = {},
  }
  character.EggyAppearance = {
    SetAppearanceByAssetId = function(_, asset_id)
      character.Calls[#character.Calls + 1] = { "skin", asset_id }
      return true
    end,
    ResetAppearance = function()
      character.Calls[#character.Calls + 1] = { "resetSkin" }
      return true
    end,
  }
  return character
end

local function make_player(id, x, y, z, fx, fz)
  local attributes = {}
  return {
    UserId = id,
    Character = make_character(x, y or 5.01, z, fx, fz),
    GetAttribute = function(_, key) return attributes[key] end,
    SetAttribute = function(_, key, value) attributes[key] = value end,
  }
end

local function make_data(player, item_id, zone)
  local bar = {}
  if item_id then bar[1] = { itemId = item_id, count = 1 } end
  return {
    Player = player,
    inited = true,
    load_state = "ready",
    data = {
      FishCoin = 0,
      Zone = zone or "fishPond",
      selected_slot = item_id and 1 or nil,
      upgrade_level = 0,
      containers = {
        [GameCfg.Items.ContainerId.ItemBar] = bar,
        [GameCfg.Items.ContainerId.Backpack] = {},
      },
      Bait = {},
      weapons = {},
    },
    extra = {
      cooldowns = {},
      survival = { health = GameCfg.Vitals.MaxHealth, hunger = GameCfg.Vitals.MaxHunger },
    },
  }
end

local function make_re()
  local events = {}
  return {
    events = events,
    check_recd = function() return false end,
    get_re = function(_, name)
      events[name] = events[name] or {
        clients = {},
        all = {},
        OnServerEvent = signal(),
        FireClient = function(self, target, payload)
          self.clients[#self.clients + 1] = { player = target, value = payload }
          if name == "SpecialItemResult" then target.last_result = payload end
          if name == "SpecialItemState" then target.lastState = payload end
        end,
        FireAllClients = function(self, payload)
          self.all[#self.all + 1] = payload
        end,
      }
      return events[name]
    end,
  }
end

describe("特殊道具「哥斯拉」迷你自定义模型与吐息动作（#441）", function()
  local runtime, events, re, player, other, data, other_data
  local created, destroy_log
  local fail_animated, play_anim_err, fail_model_destroy
  local saved_vec3, saved_skin

  local function select_item(target, item_id)
    local record = target == player and data or other_data
    local bar = record.data.containers[GameCfg.Items.ContainerId.ItemBar]
    bar[1] = item_id and { itemId = item_id, count = 1 } or nil
    record.data.selected_slot = item_id and 1 or nil
    runtime:get_player_tree(target.UserId):apply_save_snapshot(record)
  end

  local function act(target, payload)
    events.SpecialItemAction.OnServerEvent:Fire(target, payload)
  end

  local function boot(item_id, other_item)
    created = {}
    destroy_log = {}
    re = make_re()
    events = re.events
    player = make_player(1, 6, 5.01, 40)
    other = make_player(2, 8, 5.01, 40)
    data = make_data(player, item_id)
    other_data = make_data(other, other_item)
    runtime = ServerRuntime.new({
      damage_filter = function() return true end,
      initial_now = 1000,
      remote = re,
      player_data = {
        get_data_inst = function(_, target)
          if target == player then return data end
          if target == other then return other_data end
        end,
      },
      create_unit = function(unit_type, props)
        if fail_animated and unit_type == "AnimatedUnit" then
          error("animated-unit-unavailable")
        end
        local unit = {
          UnitType = unit_type,
          Props = props,
          Name = props and props.Name,
          Parent = props and props.Parent,
          RenderMeshId = props and props.RenderMeshId,
          Scale = props and props.Scale,
          SocketName = props and props.SocketName,
          SocketOffset = props and props.SocketOffset,
          ModelColor1 = props and props.ModelColor1,
          PhysicsActive = props and props.PhysicsActive,
          CanCollide = props and props.CanCollide,
          CanTouch = props and props.CanTouch,
          CanTrigger = props and props.CanTrigger,
          CanQuery = props and props.CanQuery,
          Destroyed = false,
          AnimCalls = {},
        }
        unit.Destroy = function(self)
          if fail_model_destroy and self.UnitType ~= "SkeletalSocketMount" then
            error("model-destroy-failed")
          end
          self.Destroyed = true
          if type(self.Name) == "string" and self.Name:sub(1, 18) == "SpecialPlaceholder" then
            destroy_log[#destroy_log + 1] = self.UnitType
          end
        end
        if unit_type == "AnimatedUnit" then
          unit.PlayAnimation = function(self, anim_name, opts)
            self.AnimCalls[#self.AnimCalls + 1] = { name = anim_name, opts = opts }
            if play_anim_err then error(play_anim_err) end
          end
        end
        if type(unit.Name) == "string" and unit.Name:sub(1, 18) == "SpecialPlaceholder" then
          created[#created + 1] = unit
        end
        return unit
      end,
      fish_carrier = {
        Fish = {},
        resolve_carrier = function(_, target)
          return type(target) == "table" and target.carrier or nil
        end,
        damage = function(_, carrier, amount)
          carrier.Damage = (carrier.Damage or 0) + amount
          carrier.hits = (carrier.hits or 0) + 1
          return true, amount
        end,
      },
    })
    runtime:start()
    runtime:mark_started()
    runtime:on_player_added(player)
    runtime:on_save_ready(player, data)
    runtime:on_player_added(other)
    runtime:on_save_ready(other, other_data)
    runtime.clock:step(0.05)
  end

  before_each(function()
    saved_vec3 = rawget(_G, "Vector3")
    saved_skin = GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId
    GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId = nil
    _G.Vector3 = { New = vec }
    fail_animated = false
    play_anim_err = nil
    fail_model_destroy = false
  end)

  after_each(function()
    if runtime then runtime:shutdown() end
    runtime = nil
    _G.Vector3 = saved_vec3
    GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId = saved_skin
  end)

  it("配置真源使用迷你哥斯拉自定义模型、0.25 缩放、AnimatedUnit 与吐息动作名", function()
    local visual = GameCfg.PlaceholderAssets and GameCfg.PlaceholderAssets.Special and GameCfg.PlaceholderAssets.Special.godzilla
    assert.is_table(visual)
    assert.equals(FishCustomAssets.GodzillaMini, visual.Mesh)
    assert.equals("custom://0h576wxaCb0l7b0m2", visual.Mesh)
    assert.equals("AnimatedUnit", visual.UnitType)
    assert.equals("fish_056_a_attack", visual.AttackAnim)
    assert.equals("origin", visual.Socket)
    assert.same({ x = 0.25, y = 0.25, z = 0.25 }, visual.Scale)
    assert.is_nil(saved_skin, "默认生产配置下哥斯拉应走迷你模型挂件而非角色皮肤覆盖")
  end)

  it("选中哥斯拉创建骨骼挂点与无碰撞迷你 AnimatedUnit，无整体染色且不碰角色皮肤通道", function()
    boot("item170")
    assert.equals(2, #created)
    local mount, model = created[1], created[2]
    assert.equals("SkeletalSocketMount", mount.UnitType)
    assert.equals(player.Character, mount.Parent)
    assert.equals("origin", mount.SocketName)
    assert.same({ x = 0, y = 1, z = -0.3 }, mount.SocketOffset)

    assert.equals("AnimatedUnit", model.UnitType)
    assert.equals(mount, model.Parent)
    assert.equals("custom://0h576wxaCb0l7b0m2", model.RenderMeshId)
    assert.same({ x = 0.25, y = 0.25, z = 0.25 }, model.Scale)
    assert.is_false(model.PhysicsActive)
    assert.is_false(model.CanCollide)
    assert.is_false(model.CanTouch)
    assert.is_false(model.CanTrigger)
    assert.is_false(model.CanQuery)
    assert.is_nil(model.ModelColor1, "自定义模型不得施加整体 ModelColor1 染色")
    assert.same({}, player.Character.Calls, "不得改动角色本体外观/皮肤通道")
    assert.equals("godzilla", player.lastState and player.lastState.effect)
  end)

  it("触发原子吐息时播放 fish_056_a_attack 并照常结算伤害、预警与冷却", function()
    boot("item170")
    runtime.clock:step(0.5)
    local model = created[2]
    local carrier = { dead = false, body = { Position = vec(6, 5.01, 55) }, Damage = 0, hits = 0 }
    runtime:get_player_tree(player.UserId).fish_units = { { Id = "f1", carrier = carrier } }

    act(player, { action = "breath" })
    assert.is_true(player.last_result and player.last_result.ok)
    assert.equals(1, #model.AnimCalls)
    assert.equals("fish_056_a_attack", model.AnimCalls[1].name)
    assert.same({ looped = false, speed = 1 }, model.AnimCalls[1].opts)

    runtime.clock:step(3)
    local breath = GameCfg.Ability.SpecialItem.Godzilla.Breath
    assert.equals(breath.TotalDamage, carrier.Damage)
    assert.equals(1, other.Character.Controller.Health)
    assert.is_true(events.GarBiteNotice and #events.GarBiteNotice.all >= 2)
    assert.equals("lock", events.GarBiteNotice.all[1].kind)
    assert.equals("clear", events.GarBiteNotice.all[#events.GarBiteNotice.all].kind)

    act(player, { action = "breath" })
    assert.is_false(player.last_result.ok)
    assert.equals("cooldown", player.last_result.reason)
  end)

  it("装备后 <0.5s 施放吐息，到达 0.5s 时自动补播一次；卸下/销毁后不误播", function()
    boot("item170")
    local model = created[2]
    -- 挂载仅 0.05s，立即施放吐息不空发 PlayAnimation
    act(player, { action = "breath" })
    assert.is_true(player.last_result and player.last_result.ok)
    assert.equals(0, #model.AnimCalls)

    -- 推进至 0.4s（总计 0.45s < 0.5s）仍不播
    runtime.clock:step(0.4)
    assert.equals(0, #model.AnimCalls)

    -- 到达 0.5s 自动补播一次，且后续帧不重复播
    runtime.clock:step(0.06)
    assert.equals(1, #model.AnimCalls)
    assert.equals("fish_056_a_attack", model.AnimCalls[1].name)
    assert.same({ looped = false, speed = 1 }, model.AnimCalls[1].opts)
    runtime.clock:step(0.5)
    assert.equals(1, #model.AnimCalls)

    -- 冷却结束后重新装备，在 <0.5s 施放吐息后立即切槽卸下，超过 0.5s 后绝不误播
    runtime.clock:step(GameCfg.Ability.SpecialItem.Godzilla.Breath.CooldownSec + 1)
    select_item(player, "carp")
    select_item(player, "item170")
    local model2 = created[#created]
    assert.equals("AnimatedUnit", model2.UnitType)
    act(player, { action = "breath" })
    assert.is_true(player.last_result and player.last_result.ok)
    assert.equals(0, #model2.AnimCalls)

    select_item(player, "carp")
    assert.is_true(model2.Destroyed)
    runtime.clock:step(1.0)
    assert.equals(0, #model2.AnimCalls)
  end)

  it("AnimatedUnit 建点失败时自动降级静态 WorldUnit，吐息静默降级且伤害冷却正常", function()
    fail_animated = true
    boot("item170")
    assert.equals(2, #created)
    local mount, model = created[1], created[2]
    assert.equals("SkeletalSocketMount", mount.UnitType)
    assert.equals("WorldUnit", model.UnitType)
    assert.equals(mount, model.Parent)
    assert.equals("custom://0h576wxaCb0l7b0m2", model.RenderMeshId)
    assert.same({ x = 0.25, y = 0.25, z = 0.25 }, model.Scale)
    assert.is_false(model.PhysicsActive)
    assert.is_false(model.CanCollide)
    assert.is_nil(model.ModelColor1)
    assert.is_nil(model.PlayAnimation)

    local carrier = { dead = false, body = { Position = vec(6, 5.01, 55) }, Damage = 0, hits = 0 }
    runtime:get_player_tree(player.UserId).fish_units = { { Id = "f1", carrier = carrier } }
    act(player, { action = "breath" })
    assert.is_true(player.last_result and player.last_result.ok)
    runtime.clock:step(3)
    assert.equals(GameCfg.Ability.SpecialItem.Godzilla.Breath.TotalDamage, carrier.Damage)
    assert.is_true((player.lastState and player.lastState.breathRemaining or 0) > 0)
  end)

  it("PlayAnimation 抛错时静默降级，不中断吐息伤害、预警与冷却结算", function()
    play_anim_err = "anim-play-boom"
    boot("item170")
    runtime.clock:step(0.5)
    local model = created[2]
    local carrier = { dead = false, body = { Position = vec(6, 5.01, 55) }, Damage = 0, hits = 0 }
    runtime:get_player_tree(player.UserId).fish_units = { { Id = "f1", carrier = carrier } }

    act(player, { action = "breath" })
    assert.is_true(player.last_result and player.last_result.ok)
    assert.equals(1, #model.AnimCalls)
    runtime.clock:step(3)
    assert.equals(GameCfg.Ability.SpecialItem.Godzilla.Breath.TotalDamage, carrier.Damage)
    assert.equals(1, other.Character.Controller.Health)
    assert.is_true((player.lastState and player.lastState.breathRemaining or 0) > 0)
  end)

  it("切槽、取消选中、濒死/死亡打断与玩家离场均先销毁子体再销毁挂点且零残留", function()
    boot("item170")
    local mount1, model1 = created[1], created[2]
    -- 1. 吐息中切槽打断
    act(player, { action = "breath" })
    assert.is_true(player.last_result.ok)
    select_item(player, "carp")
    assert.is_true(model1.Destroyed)
    assert.is_true(mount1.Destroyed)
    assert.same({ "AnimatedUnit", "SkeletalSocketMount" }, destroy_log)
    assert.equals("clear", events.GarBiteNotice.all[#events.GarBiteNotice.all].kind)

    -- 2. 重新选中后濒死/死亡打断
    destroy_log = {}
    select_item(player, "item170")
    local mount2, model2 = created[3], created[4]
    assert.is_false(model2.Destroyed)
    assert.is_false(mount2.Destroyed)
    local tree = runtime:get_player_tree(player.UserId)
    assert.is_true(tree:apply_hit(tree:new_hit(other, "fishAttack"), player, 9999))
    assert.equals("downed", tree.states.life_phase:now())
    assert.is_true(model2.Destroyed)
    assert.is_true(mount2.Destroyed)
    assert.same({ "AnimatedUnit", "SkeletalSocketMount" }, destroy_log)

    -- 复活后自动重新挂载，再测试离场清理
    runtime.clock:advance(15)
    assert.equals("dead", tree.states.life_phase:now())
    runtime.clock:advance(30)
    assert.equals("alive", tree.states.life_phase:now())
    assert.equals(6, #created)
    local mount3, model3 = created[5], created[6]
    assert.is_false(model3.Destroyed)
    assert.is_false(mount3.Destroyed)

    destroy_log = {}
    runtime:on_player_removing(player)
    assert.is_true(model3.Destroyed)
    assert.is_true(mount3.Destroyed)
    assert.same({ "AnimatedUnit", "SkeletalSocketMount" }, destroy_log)
  end)

  it("子体销毁失败时不提前销毁挂点，恢复后重试仍严格先删子体再删挂点", function()
    boot("item170")
    local mount, model = created[1], created[2]
    fail_model_destroy = true
    select_item(player, nil)
    assert.is_false(model.Destroyed)
    assert.is_false(mount.Destroyed, "子体尚未销毁时不得提前销毁父挂点")

    fail_model_destroy = false
    runtime.clock:advance(1.1)
    assert.is_true(model.Destroyed)
    assert.is_true(mount.Destroyed)
    assert.same({ "AnimatedUnit", "SkeletalSocketMount" }, destroy_log)
  end)
end)
