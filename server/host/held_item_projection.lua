-- 服务端手持物品视觉无状态单向投影（L3 server.host）：
-- 将玩家当前手持物品（鱼竿、鱼获/食物、近战/远程武器等带 Visual.Socket 的物品）单向投影至手部挂点与模型。
local BodyRead = require("server.host.body_read")
local BodyScale = require("common.rules.body_scale")
local EngineRead = require("common.host.engine_read")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local GameCfg = require("common.rules.game_cfg")

local HeldItemProjection = {}

---@param item table|nil
---@return boolean
local function has_socket(item)
  return item ~= nil and item.Visual ~= nil and item.Visual.Socket ~= nil
end

local function resolve_held_spec(item_id, item)
  ---@type table<string, any>
  local cfg = item.Type == "鱼竿" and GameCfg.Items.RodVisual or item.Visual
  local species = GameCfg.Fish[item_id]
  local item_def = (item.Type == "鱼竿" and cfg ~= item.Visual) and { Visual = cfg, IconColor = item.IconColor } or item
  local visual = FishCustomAssets.resolve_context_visual(item_id, species, item_def, "held", nil)
  return cfg, visual
end

local function apply_held_body_scale(mount, model, cfg, visual, scale_factor, user_id)
  if type(cfg.SocketOffset) == "table" and mount ~= nil then
    local off = BodyScale.scale_offset(cfg.SocketOffset, scale_factor)
    EngineRead.write_field(mount, "SocketOffset", Vector3.New(off.x, off.y, off.z), "HeldItemProjection.body_scale:" .. tostring(user_id))
  end
  if model ~= nil then
    local sc = BodyScale.scale_vec({ x = visual.sx, y = visual.sy, z = visual.sz }, scale_factor)
    local ok, err = pcall(function() model.Scale = Vector3.New(sc.x, sc.y, sc.z) end) -- 销毁态安全写入
    if not ok then
      print("[HeldItemProjection] operation=sync_scale user_id=" .. tostring(user_id) .. " error=" .. tostring(err))
    end
  end
end

---@param item_bar table|nil
---@param slot number|nil
---@return string|nil
local function slot_item_id(item_bar, slot)
  local entry = (slot ~= nil and type(item_bar) == "table") and item_bar[slot] or nil
  return (type(entry) == "table" and (entry.count or 0) > 0) and entry.itemId or nil
end

---@param item_id string|nil
---@return string|nil
local function socketed_item_id(item_id)
  if type(item_id) ~= "string" then return nil end
  ---@type table<string, any>?
  local item = GameCfg.Items.Definitions[item_id]
  return has_socket(item) and item_id or nil
end

--- 解析当前应投影到手部挂点的视觉物品 ID（覆盖鱼竿、食物/极品食物、近战/远程武器等带 Visual.Socket 的物品）。
---@param held table|nil
---@param selected_slot number|nil
---@param item_bar table|nil
---@param selected_weapon string|nil
---@return string|nil
function HeldItemProjection.resolve_visual_item_id(held, selected_slot, item_bar, selected_weapon)
  if type(held) == "table" and held.kind ~= nil then
    if held.kind == "weapon" then
      return socketed_item_id(held.id)
    end
    if held.kind == "slot" then
      return socketed_item_id(slot_item_id(item_bar, held.slot))
    end
  end

  local selected_id = slot_item_id(item_bar, selected_slot)
  if selected_id ~= nil then
    return socketed_item_id(selected_id)
  end

  return socketed_item_id(selected_weapon)
end

local function destroy_quietly(unit)
  if unit then EngineRead.destroy_unit(unit, "HeldItemProjection.destroy_quietly") end
end

local function create_visual_with_spec(create_unit, user_id, character, cfg, visual, scale_factor)
  local uid = tostring(user_id)
  local mount_props = {
    Name = "HeldRodMount_" .. uid,
    Parent = character,
    SocketName = cfg.Socket,
  }
  if type(cfg.SocketOffset) == "table" then
    local off = BodyScale.scale_offset(cfg.SocketOffset, scale_factor)
    mount_props.SocketOffset = Vector3.New(off.x, off.y, off.z)
  end
  local rot = EngineRead.make_yaw_rotation(visual.yaw_offset)
  if rot ~= nil then
    mount_props.SocketRotation = rot
  end

  local ok_m, mount = pcall(create_unit, "SkeletalSocketMount", mount_props)
  if not ok_m or not mount then
    local reason = "mount-failed:" .. tostring(mount)
    print("[HeldItemProjection]", user_id, reason)
    return nil, nil, reason
  end

  local sc = BodyScale.scale_vec({ x = visual.sx, y = visual.sy, z = visual.sz }, scale_factor)
  local model_props = {
    Name = "HeldRod_" .. uid,
    Parent = mount,
    RenderMeshId = visual.mesh,
    Scale = Vector3.New(sc.x, sc.y, sc.z),
    PhysicsActive = false,
    CanCollide = false,
    CanTouch = false,
    CanTrigger = false,
    CanQuery = false,
    ModelVisible = true,
  }
  if not visual.is_custom then
    local color = EngineRead.make_color(visual.color)
    if color ~= nil then model_props.ModelColor1 = color end
  end

  local ok_u, model = pcall(create_unit, "WorldUnit", model_props)
  if ok_u and model then return mount, model, nil end

  destroy_quietly(mount)
  local reason = "model-failed:" .. tostring(model)
  print("[HeldItemProjection]", user_id, reason)
  return nil, nil, reason
end

--- 单向创建手部挂点与视觉模型；失败时自动清理半成品并返回 nil, nil, err。
---@param create_unit fun(unit_type: string, props: table): any
---@param user_id any
---@param character any
---@param item_id string
---@param body_scale? number
---@return any mount, any model, string|nil err
function HeldItemProjection.create_visual(create_unit, user_id, character, item_id, body_scale)
  if type(create_unit) ~= "function" or character == nil or type(item_id) ~= "string" then
    return nil, nil, "invalid-args"
  end
  ---@type table<string, any>?
  local item = GameCfg.Items.Definitions[item_id]
  if not has_socket(item) then return nil, nil, "no-visual" end
  assert(item)
  local cfg, visual = resolve_held_spec(item_id, item)
  local scale_factor = body_scale ~= nil and BodyScale.sanitize(body_scale) or BodyRead.scale_of(character)
  return create_visual_with_spec(create_unit, user_id, character, cfg, visual, scale_factor)
end

---@param s table EffectBuilder
---@param player_ctx table
---@param opts? table { create_unit?: function, on_error?: function }
function HeldItemProjection.mount(s, player_ctx, opts)
  opts = type(opts) == "table" and opts or {}
  return s:effect("Leaf:HeldRodProjection", function(es)
    local character_sig = type(player_ctx.states) == "table" and player_ctx.states.character or nil
    local item_sig = type(player_ctx.memos) == "table" and player_ctx.memos.held_visual_item_id or nil
    if not character_sig or not item_sig then return end

    local retry_sig = type(player_ctx.states) == "table" and player_ctx.states.held_rod_retry or nil
    if retry_sig then es:d(retry_sig) end

    local character = es:d(character_sig)
    local item_id = es:d(item_sig)
    player_ctx._held_rod_failed = false
    player_ctx.held_visual_model = nil
    player_ctx.held_rod_model = nil
    if character == nil or type(item_id) ~= "string" or type(opts.create_unit) ~= "function" then return end

    ---@type table<string, any>?
    local item = GameCfg.Items.Definitions[item_id]
    if not has_socket(item) then return end
    assert(item)
    local cfg, visual = resolve_held_spec(item_id, item)
    local body_scale_sig = type(player_ctx.memos) == "table" and player_ctx.memos.body_scale or nil
    local initial_scale = BodyRead.read_memo_or_character(player_ctx.memos, character)

    local mount, model, err = create_visual_with_spec(
      opts.create_unit, player_ctx.user_id, character, cfg, visual, initial_scale
    )
    if not mount or not model then
      if err ~= nil and err ~= "no-visual" and err ~= "invalid-args" then
        player_ctx._held_rod_failed = true
        if type(opts.on_error) == "function" then
          opts.on_error("[HeldItemProjection] 手持物品投影失败: " .. tostring(err))
        else
          print("[HeldItemProjection] 手持物品投影失败", player_ctx.user_id, tostring(err))
        end
      end
      return
    end

    player_ctx.held_visual_model = model
    player_ctx.held_rod_model = (item.Type == "鱼竿") and model or nil

    if body_scale_sig then
      local applied_scale = initial_scale
      es:effect("Leaf:HeldRodBodyScale", function(bs)
        local current_scale = BodyScale.sanitize(bs:d(body_scale_sig))
        if current_scale ~= applied_scale then
          applied_scale = current_scale
          apply_held_body_scale(mount, model, cfg, visual, current_scale, player_ctx.user_id)
        end
      end)
    end

    es:on_cleanup(function()
      if player_ctx.held_visual_model == model then
        player_ctx.held_visual_model = nil
      end
      if player_ctx.held_rod_model == model then
        player_ctx.held_rod_model = nil
      end
      destroy_quietly(model)
      destroy_quietly(mount)
    end)
  end)
end

return HeldItemProjection
