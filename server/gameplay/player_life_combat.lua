-- PlayerLife 伤害判定、命中接线、进食与动作前置门禁（从 player_life.lua 拆出，L2）。
local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local Protocol = require("common.protocol")
local Vitals = require("common.vitals")
local LifeVitals = require("server.gameplay.player_life_vitals")

local LifeCombat = {}

local is_finite = Number.is_finite_number
local pos_num = LifeVitals.pos_num

function LifeCombat.publish_notice(self, actual, hit)
  local env = self.life_env
  local player = env.player
  if not (actual > 0) then return false, "non-positive" end
  local _, uid = EngineRead.read_user_id(player, "PlayerLife.publish_notice")
  local ok_ev, event, reason_ev = EngineRead.call_method(env.remote, "get_re", "PlayerLife.publish_notice", Protocol.S2C.DamageNotice)
  if not ok_ev or not event then
    print("[PlayerLife] DamageNotice 通道获取失败", uid, tostring(reason_ev or "missing"))
    return false, reason_ev or "missing"
  end
  local ok_pos, pos = EngineRead.read_player_position(player, "PlayerLife.publish_notice")
  local ok_send, _, reason_send = EngineRead.call_method(event, "FireAllClients", "PlayerLife.publish_notice", {
    amount = actual, category = hit and hit.category, targetUserId = uid, position = ok_pos and pos or nil,
  })
  if not ok_send then print("[PlayerLife] DamageNotice 广播失败", uid, tostring(reason_send)); return false, reason_send end
  return true
end

local function read_damage_health(player, context)
  local ok, health = EngineRead.read_health(player, context)
  return (ok and is_finite(health)) and health or nil
end

local function damage_lethal(self, before, hit)
  if not LifeVitals.enter_downed(self) then return false end
  LifeCombat.publish_notice(self, before - 1, hit)
  return true, math.max(0, before - 1)
end

local function apply_damage_amount(self, before, amount, hit)
  local starvation = hit and hit.category == "hunger"
  if before - amount <= 0 and not starvation then return damage_lethal(self, before, hit) end
  local player = self.life_env.player
  local ok_ctrl, controller = EngineRead.read_controller(player, "PlayerLife.apply_damage")
  if not ok_ctrl or not controller or type(controller.TakeDamage) ~= "function" then return false end
  if EngineRead.call_method(controller, "TakeDamage", "PlayerLife.apply_damage.TakeDamage", amount) ~= true then return false end
  local after = read_damage_health(player, "PlayerLife.apply_damage.after")
  if not after then return false end
  if after <= 0 or (starvation and self.life_env.states.life_phase:now() == "dead") then
    if not starvation then return damage_lethal(self, before, hit) end
    if self.life_env.states.life_phase:now() == "alive" then LifeVitals.enter_dead(self, false) end
    -- Died 后引擎可能自动 Reborn；业务与 HUD 仍提交 0 血，OnReborn 负责重新锁速。
    self.life_env.states.health:set(0)
    LifeVitals.publish(self)
    LifeCombat.publish_notice(self, before, hit)
    return true, before
  end
  self.life_env.states.health:set(after)
  LifeVitals.write_vitals(self)
  if after >= before then return false end
  LifeCombat.publish_notice(self, before - after, hit)
  return true, before - after
end

function LifeCombat.apply_damage(self, amount, hit)
  local env = self.life_env
  local states, player = env.states, env.player
  if states.life_phase:now() ~= "alive" or env.recovering:now() or not pos_num(amount) then return false end
  local locks = states.gm_locks and states.gm_locks:now() or nil
  if type(locks) == "table" and locks.god_mode == true then return false end
  local before = read_damage_health(player, "PlayerLife.apply_damage.before")
  if not before then return false end
  if type(locks) == "table" and type(locks.lock_health) == "number" then
    if before <= locks.lock_health then return false end
    if before - amount < locks.lock_health then
      amount = before - locks.lock_health
    end
  end
  env.suppress_health_note = true
  local applied, actual = apply_damage_amount(self, before, amount, hit)
  env.suppress_health_note = false
  local ok_h, h = EngineRead.read_health(player, "PlayerLife.apply_damage.finish")
  if ok_h then env.noticed_health = h end
  return applied, actual
end

-- ===== 命中与伤害接线 =====

function LifeCombat.new_hit(self, source, category)
  local env = self.life_env
  env.hit_seq = env.hit_seq + 1
  local ok_uid, uid = EngineRead.read_user_id(source, "PlayerLife.new_hit")
  return {
    id = env.hit_seq,
    category = category,
    source = source,
    sourcePlayer = (ok_uid and uid ~= nil) and source or nil,
    targets = {},
  }
end

function LifeCombat.resolve_hit_source(_, hit)
  return type(hit) == "table" and hit.sourcePlayer or nil
end

function LifeCombat.set_damage_filter(self, filter)
  self.life_env.damage_filter = type(filter) == "function" and filter or nil
end

local function resolve_hit_target(self, hit, target)
  local env = self.life_env
  local opts, player = env.opts, env.player
  local ok_uid, uid = EngineRead.read_user_id(target, "PlayerLife.apply_hit")
  local target_player = (opts.lookup_tree and ok_uid and opts.lookup_tree(uid)) and target
    or (target == player and player or target)
  local ok_tpuid, tpuid = EngineRead.read_user_id(target_player, "PlayerLife.apply_hit")
  if not ok_tpuid and type(opts.players) == "function" then
    for _, candidate in ipairs(opts.players()) do
      local ok_cch, cch = EngineRead.read_character(candidate, "PlayerLife.apply_hit")
      if candidate == target or (ok_cch and cch == target) then
        target_player = candidate
        ok_tpuid, tpuid = EngineRead.read_user_id(target_player, "PlayerLife.apply_hit")
        break
      end
    end
  end
  if not target_player or not ok_tpuid then return nil end
  if hit.sourcePlayer then
    local ok_suid, suid = EngineRead.read_user_id(hit.sourcePlayer, "PlayerLife.apply_hit")
    if not (ok_suid and opts.lookup_tree and opts.lookup_tree(suid)) and target_player ~= player then return nil end
  end
  return target_player, opts.lookup_tree and opts.lookup_tree(tpuid) or nil
end

local function damage_allowed(self, hit)
  local env = self.life_env
  if env.damage_filter == false then env.damage_filter = nil end
  local filter = env.damage_filter
  if filter == nil and env.opts.damage_filter then
    local current = env.opts.damage_filter()
    if type(current) == "function" then filter = current end
  end
  if type(filter) ~= "function" then return true end
  local context = env.opts.damage_context and env.opts.damage_context() or self
  local ok, allowed = pcall(filter, hit, env.player, context)
  return ok and allowed == true
end

function LifeCombat.apply_hit(self, hit, target, amount)
  if type(hit) ~= "table" or type(hit.targets) ~= "table" or type(hit.id) ~= "number" or not pos_num(amount) then
    return false
  end
  local fish_carrier = self.life_env.fish_carrier
  if fish_carrier and type(fish_carrier.resolve_carrier) == "function" then
    local ok, carrier = pcall(fish_carrier.resolve_carrier, fish_carrier, target)
    if ok and carrier then
      local key = "carrier:" .. tostring(carrier)
      if hit.targets[key] or type(fish_carrier.damage) ~= "function" then return false end
      local damaged, actual = fish_carrier:damage(carrier, amount, hit)
      if damaged then hit.targets[key] = true end
      return damaged, actual
    end
  end
  local target_player, tree = resolve_hit_target(self, hit, target)
  if not target_player then return false end
  if tree ~= self then
    if tree and type(tree.apply_hit) == "function" then return tree:apply_hit(hit, target_player, amount) end
    return false
  end
  local player = self.life_env.player
  if not damage_allowed(self, hit) or hit.targets[player.UserId] then return false end
  local applied, actual = LifeCombat.apply_damage(self, amount, hit)
  if applied then hit.targets[player.UserId] = true end
  return applied, actual
end

function LifeCombat.request_action(self, kind)
  if self.life_env.memos.can_act:now() ~= true then return false end
  return kind == "attack" or kind == "throw" or kind == "reel" or kind == "use_item"
end

function LifeCombat.eat(self, item_id, cook_rate)
  local env = self.life_env
  local states, vitals_cfg, player = env.states, env.vitals_cfg, env.player
  if env.memos.can_act:now() ~= true then return false end
  local definition = type(item_id) == "string" and GameCfg.Items.Definitions[item_id]
  if type(definition) ~= "table" or type(definition.EatPercent) ~= "number" then return false end
  local cap = LifeVitals.max_health(self)
  if not cap then return false end
  local rate = pos_num(cook_rate) and cook_rate or 1
  local percent = definition.EatPercent * rate
  local ok_hp
  if percent < 0 then
    local damage = math.floor(cap * -percent / 100)
    ok_hp = damage <= 0 or LifeCombat.apply_damage(self, damage, self:new_hit(player, "eat"))
  else
    local ok_h, health = EngineRead.read_health(player, "PlayerLife.eat")
    ok_hp = (ok_h and health) and LifeVitals.set_controller_health(self, Vitals.restore(math.floor(health), cap, percent)) or false
  end
  if not ok_hp then return false end
  states.hunger:set(Vitals.restore(states.hunger:now(), vitals_cfg.MaxHunger, percent))
  LifeVitals.write_vitals(self)
  return true
end

return LifeCombat
