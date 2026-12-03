-- 哥斯拉头套特殊道具模块（L2 server.gameplay）：外观变身、吐息施放、走廊命中与冷却镜像。
local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Number = require("common.number")
local Protocol = require("common.protocol")
local SpecialItem = require("common.special_item")
local SpecialItemShared = require("server.gameplay.special_item_shared")

local SpecialItemGodzilla = {}

-- 玩家哥斯拉吐息预警 ID 高偏移负区间，与 boss_flight.lua 的 -1..-N 负整数空间完全隔离。
local PLAYER_BREATH_NOTICE_OFFSET = 1000000000
local PLAYER_BREATH_UID_MOD = 1000000000000

local finite = Number.is_finite_number
local breath_remaining = SpecialItemShared.breath_remaining
local character_of = SpecialItemShared.character_of
local engine_call = SpecialItemShared.engine_call
local fail = SpecialItemShared.fail
local fire_client = SpecialItemShared.fire_client
local publish = SpecialItemShared.publish
local read_position = SpecialItemShared.read_position

---@param env SpecialItemEnv
---@param remaining number
local function set_breath_cooldown(env, remaining)
  local mark = env.states.cooldowns:now()
  local next_mark = {}
  if type(mark) == "table" then
    for k, v in pairs(mark) do next_mark[k] = v end
  end
  next_mark.godzillaBreath = remaining
  env.states.cooldowns:set(next_mark)
end

---@param env SpecialItemEnv
---@param payload table<string, any>
local function publish_breath_notice(env, payload)
  if not env.remote then return end
  local ok_ev, ev, reason_ev = EngineRead.call_method(env.remote, "get_re", "SpecialItemPhase.publish_breath_notice", Protocol.S2C.GarBiteNotice)
  if not ok_ev or not ev then
    print("[SpecialItemPhase] GarBiteNotice 获取通道失败", tostring(env.player and env.player.UserId), tostring(reason_ev or "missing"))
    return
  end
  local ok_send, _, reason_send = EngineRead.call_method(ev, "FireAllClients", "SpecialItemPhase.publish_breath_notice", payload)
  if not ok_send then
    print("[SpecialItemPhase] GarBiteNotice 广播失败", tostring(env.player and env.player.UserId), tostring(reason_send))
  end
end

--- 清除当前广播中的哥斯拉吐息预警表现。
---@param env SpecialItemEnv
---@param reason? string
function SpecialItemGodzilla.clear_breath_notice(env, reason)
  if env.breath_notice_id == nil then return end
  local id = env.breath_notice_id
  env.breath_notice_id = nil
  publish_breath_notice(env, { kind = "clear", fishId = id, reason = reason or "end" })
end

--- 将吐息剩余冷却镜像到状态表并在整秒变化时同步客户端。
---@param env SpecialItemEnv
function SpecialItemGodzilla.mirror_cooldown(env)
  if type(env.breath_ready_at) ~= "number" then return end
  local remaining = breath_remaining(env)
  local mark = env.states.cooldowns:now()
  local stored = type(mark) == "table" and mark.godzillaBreath or 0
  if math.abs((stored or 0) - remaining) >= 0.05 then set_breath_cooldown(env, remaining) end
  if math.ceil(remaining - 1e-9) ~= env.published_breath then publish(env) end
end

--- 为角色应用哥斯拉头套外观资产。
---@param env SpecialItemEnv
---@param appearance any
---@return boolean
function SpecialItemGodzilla.apply_skin(env, appearance)
  local ok = engine_call(env, "skin", appearance, function()
    appearance:SetAppearanceByAssetId(GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId)
    return true
  end)
  if ok then
    env.skin_applied = true
    env.appearance = appearance
  end
  return ok
end

--- 还原角色外观以解除哥斯拉变身。
---@param env SpecialItemEnv
---@param appearance any
function SpecialItemGodzilla.reset_skin(env, appearance)
  if not (env.skin_applied and appearance) then return end
  if engine_call(env, "reset", appearance, function() appearance:ResetAppearance(); return true end) then
    env.skin_applied = false
  end
end

---@param tree table<string, any>
---@param env SpecialItemEnv
---@return table[]
local function collect_breath_targets(tree, env)
  local targets, player = {}, env.player
  if type(env.online_players) == "function" then
    local ok, list = pcall(env.online_players)
    if ok and type(list) == "table" then
      for _, other in ipairs(list) do
        if other ~= player then
          local ok_pos, pos = EngineRead.read_player_position(other, "SpecialItemPhase.breath_targets")
          local ok_uid, other_uid = EngineRead.read_user_id(other, "SpecialItemPhase.breath_targets")
          if ok_pos and pos then
            targets[#targets + 1] = {
              key = "player:" .. tostring(ok_uid and other_uid or nil),
              pos = pos,
              apply = function(amount)
                if type(tree.apply_hit) == "function" then
                  tree:apply_hit(tree:new_hit(player, "specialBreath"), other, amount)
                end
              end,
            }
          end
        end
      end
    end
  end
  local fish = env.fish_units
  if type(fish) == "function" then
    local ok, list = pcall(fish)
    fish = ok and list or nil
  end
  if type(fish) ~= "table" then fish = tree.fish_units end
  if type(fish) == "table" then
    for _, entry in pairs(fish) do
      local carrier = entry and (entry.carrier or entry)
      local body = carrier and carrier.body
      local pos = body and read_position(body) or read_position(carrier)
      if carrier and not carrier.dead and pos then
        targets[#targets + 1] = {
          key = "fish:" .. tostring(entry.Id or carrier.Id or "unknown"),
          pos = pos,
          apply = function(amount)
            local hit = tree:new_hit(player, "specialBreath")
            if type(tree.apply_hit) == "function" and tree:apply_hit(hit, carrier, amount) then return end
            if env.fish_carrier and type(env.fish_carrier.damage) == "function" then
              env.fish_carrier:damage(carrier, amount, hit)
            end
          end,
        }
      end
    end
  end
  return targets
end

---@param origin { x: number, y: number, z: number }
---@param forward { x: number, z: number }
---@param pos any
---@param breath table<string, any>
---@return boolean
local function in_corridor(origin, forward, pos, breath)
  if not EngineRead.is_object(pos) or not finite(pos.x) or not finite(pos.y) or not finite(pos.z) then return false end
  local dx, dz = pos.x - origin.x, pos.z - origin.z
  local along = dx * forward.x + dz * forward.z
  return along >= 0 and along <= breath.Range
    and math.abs(dx * forward.z - dz * forward.x) <= breath.Width
    and math.abs(pos.y - origin.y) <= breath.Width
end

---@param env SpecialItemEnv
---@return boolean
local function play_breath_animation(env)
  local model = env.placeholder_model
  if not model then return false end
  local visual = GameCfg.PlaceholderAssets and GameCfg.PlaceholderAssets.Special and GameCfg.PlaceholderAssets.Special.godzilla
  local anim_name = visual and visual.AttackAnim
  if type(anim_name) ~= "string" or anim_name == "" then return false end
  local ok_fn, play_fn = pcall(function() return model.PlayAnimation end)
  if not ok_fn or type(play_fn) ~= "function" then
    return false -- 静态 WorldUnit 降级或无动画接口时静默降级
  end
  local ok_play, err = pcall(play_fn, model, anim_name, { looped = false, speed = 1 })
  if not ok_play then
    print("[SpecialItemPhase] 哥斯拉吐息动画播放失败，静默降级", tostring(env.player and env.player.UserId), tostring(err))
    return false
  end
  return true
end

--- 按时间推进激活中的哥斯拉吐息协程、同步就绪补播与走廊伤害结算。
---@param tree table<string, any>
---@param env SpecialItemEnv
---@param current number
function SpecialItemGodzilla.update_breath(tree, env, current)
  if env.pending_breath_anim and env.placeholder_model ~= nil
      and (env.placeholder_ready_at == nil or current + 1e-9 >= env.placeholder_ready_at) then
    env.pending_breath_anim = false
    play_breath_animation(env)
  end
  if not env.breath then return end
  local bc = GameCfg.Ability.SpecialItem.Godzilla.Breath
  local plan = env.breath.ledger.plan
  while env.breath.tick <= #plan and current + 1e-9 >= env.breath.cast_at + (env.breath.tick - 1) * bc.TickSec do
    local tick = env.breath.tick
    for _, target in ipairs(collect_breath_targets(tree, env)) do
      if in_corridor(env.breath.origin, env.breath.forward, target.pos, bc) then
        local amount = SpecialItem.breath_hit(env.breath.ledger, target.key, tick)
        if amount then target.apply(amount) end
      end
    end
    env.breath.tick = tick + 1
  end
  if current + 1e-9 >= env.breath.cast_at + bc.DurationSec then
    env.breath = nil
    SpecialItemGodzilla.clear_breath_notice(env, "end")
    publish(env)
  end
end

---@param user_id any
---@param character any
---@return { x: number, z: number }|nil
local function resolve_forward(user_id, character)
  local rot_ok, rotation, rot_reason = EngineRead.read_field(character, "Rotation", "SpecialItemPhase.cast_breath")
  if not rot_ok then
    print("[SpecialItemPhase] 角色旋转读取失败", tostring(user_id), tostring(rot_reason))
    return nil
  end
  if not EngineRead.is_object(rotation) then
    print("[SpecialItemPhase] 角色旋转读取失败", tostring(user_id), "no-rotation")
    return nil
  end
  local ok_fwd, forward, fwd_reason = EngineRead.call_method(rotation, "GetForward", "SpecialItemPhase.flat_forward")
  if not ok_fwd then
    print("[SpecialItemPhase] 角色朝向读取失败", tostring(user_id), tostring(fwd_reason))
    return nil
  end
  local ok_v, vec, vec_reason = EngineRead.read_vec3(forward, "SpecialItemPhase.flat_forward")
  if not ok_v or not vec then
    print("[SpecialItemPhase] 角色朝向读取失败", tostring(user_id), tostring(vec_reason))
    return nil
  end
  local len = math.sqrt(vec.x * vec.x + vec.z * vec.z)
  if not finite(len) or len < 1e-6 then
    print("[SpecialItemPhase] 角色水平朝向无效", tostring(user_id), "zero-flat-forward")
    return nil
  end
  return { x = vec.x / len, z = vec.z / len }
end

--- 响应玩家指令施放哥斯拉吐息技能。
---@param env SpecialItemEnv
---@return boolean
function SpecialItemGodzilla.cast_breath(env)
  local player = env.player
  if env.restoring or env.effect ~= "godzilla" then return fail(env, "breath", "not-godzilla") end
  if env.memos.can_act:now() ~= true then return fail(env, "breath", "not-alive") end
  local pos = read_position(character_of(env))
  if not pos then return fail(env, "breath", "no-character") end
  local bc = GameCfg.Ability.SpecialItem.Godzilla.Breath
  if breath_remaining(env) > 0 then return fail(env, "breath", "cooldown") end
  local forward = resolve_forward(player and player.UserId, character_of(env))
  if not forward then return fail(env, "breath", "no-forward") end
  local current = env.clock.now()
  env.breath_ready_at = current + bc.CooldownSec
  set_breath_cooldown(env, bc.CooldownSec)
  local origin = { x = pos.x, y = pos.y, z = pos.z }
  env.breath = { cast_at = current, tick = 1, ledger = SpecialItem.new_breath_ledger(bc), origin = origin, forward = forward }
  if env.placeholder_model ~= nil then
    if env.placeholder_ready_at == nil or current + 1e-9 >= env.placeholder_ready_at then
      env.pending_breath_anim = false
      play_breath_animation(env)
    else
      env.pending_breath_anim = true
    end
  end
  local uid = player and player.UserId
  local uid_part = (finite(uid) and uid ~= 0) and (math.floor(math.abs(uid)) % PLAYER_BREATH_UID_MOD) or 0
  local nid = -(PLAYER_BREATH_NOTICE_OFFSET + uid_part)
  env.breath_notice_id = nid
  publish_breath_notice(env, {
    kind = "lock", fishId = nid, position = origin, yaw = math.atan(forward.x, forward.z),
    range = bc.Range, halfAngleDeg = 0, duration = math.max(bc.WindupSec or 0, bc.DurationSec or 0, 1.2),
    shape = "line", width = bc.Width, move = "playerBreath", notice = "playerBreath",
  })
  fire_client(env, Protocol.S2C.SpecialItemResult, { ok = true, action = "breath", endsAt = current + bc.DurationSec })
  publish(env)
  return true
end

return SpecialItemGodzilla
