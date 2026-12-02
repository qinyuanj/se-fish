local FishCustomAssets = require("common.cfg.fish_custom_assets")
local GameCfg = require("common.game_cfg")

local HeldRodLeaf = {}

local HELD_CUSTOM_MIN_SCALE = 0.35
local HELD_CUSTOM_MAX_SCALE = 0.65

---@param item table|nil
---@return boolean
local function has_socket(item)
  return item ~= nil and item.Visual ~= nil and item.Visual.Socket ~= nil
end

---@param value number
---@return number
local function clamp_held_scale(value)
  if value < HELD_CUSTOM_MIN_SCALE then return HELD_CUSTOM_MIN_SCALE end
  if value > HELD_CUSTOM_MAX_SCALE then return HELD_CUSTOM_MAX_SCALE end
  return value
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
function HeldRodLeaf.resolve_visual_item_id(held, selected_slot, item_bar, selected_weapon)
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
  if unit then pcall(function() unit:Destroy() end) end
end

--- 单向创建手部挂点与视觉模型；失败时自动清理半成品并返回 nil, nil, err。
---@param create_unit fun(unit_type: string, props: table): any
---@param user_id any
---@param character any
---@param item_id string
---@return any mount, any model, string|nil err
function HeldRodLeaf.create_visual(create_unit, user_id, character, item_id)
  if type(create_unit) ~= "function" or character == nil or type(item_id) ~= "string" then
    return nil, nil, "invalid-args"
  end
  ---@type table<string, any>?
  local item = GameCfg.Items.Definitions[item_id]
  if not has_socket(item) then return nil, nil, "no-visual" end
  assert(item)
  ---@type table<string, any>
  local cfg = item.Type == "鱼竿" and GameCfg.Items.RodVisual or item.Visual
  local uid = tostring(user_id)

  local mount_props = {
    Name = "HeldRodMount_" .. uid,
    Parent = character,
    SocketName = cfg.Socket,
  }
  if type(cfg.SocketOffset) == "table" then
    mount_props.SocketOffset = Vector3.New(
      cfg.SocketOffset.x or 0,
      cfg.SocketOffset.y or 0,
      cfg.SocketOffset.z or 0
    )
  end

  local ok_m, mount = pcall(create_unit, "SkeletalSocketMount", mount_props)
  if not ok_m or not mount then return nil, nil, "mount-failed:" .. tostring(mount) end

  local custom = FishCustomAssets.get_species_asset(item_id)
  local mesh, scale, is_custom
  if custom then
    mesh = custom.Mesh
    local sx, sy, sz = FishCustomAssets.resolve_display_scale(
      custom,
      GameCfg.Fish[item_id],
      nil,
      "GroundScale",
      FishCustomAssets.Scale.GroundScale,
      FishCustomAssets.Scale.GroundMaxScale
    )
    scale = Vector3.New(clamp_held_scale(sx), clamp_held_scale(sy), clamp_held_scale(sz))
    is_custom = true
  else
    mesh = cfg.Mesh
    scale = Vector3.New(cfg.Scale.x, cfg.Scale.y, cfg.Scale.z)
    is_custom = FishCustomAssets.is_custom_mesh(mesh)
  end

  local model_props = {
    Name = "HeldRod_" .. uid,
    Parent = mount,
    RenderMeshId = mesh,
    Scale = scale,
    PhysicsActive = false,
    CanCollide = false,
    CanTouch = false,
    CanTrigger = false,
    CanQuery = false,
    ModelVisible = true,
  }
  if not is_custom and type(item.IconColor) == "table" then
    model_props.ModelColor1 = Color.New(item.IconColor[1], item.IconColor[2], item.IconColor[3], item.IconColor[4])
  end

  local ok_u, model = pcall(create_unit, "WorldUnit", model_props)
  if ok_u and model then return mount, model, nil end

  destroy_quietly(mount)
  return nil, nil, "model-failed:" .. tostring(model)
end

---@param s table EffectBuilder
---@param player_tree table
---@param opts? table { create_unit?: function, on_error?: function }
function HeldRodLeaf.mount(s, player_tree, opts)
  opts = type(opts) == "table" and opts or {}
  return s:effect("Leaf:HeldRodProjection", function(es)
    local character_sig = type(player_tree.states) == "table" and player_tree.states.character or nil
    local item_sig = type(player_tree.memos) == "table" and player_tree.memos.held_visual_item_id or nil
    if not character_sig or not item_sig then return end

    local retry_sig = type(player_tree.states) == "table" and player_tree.states.held_rod_retry or nil
    if retry_sig then es:d(retry_sig) end

    local character = es:d(character_sig)
    local item_id = es:d(item_sig)
    player_tree._held_rod_failed = false
    player_tree.held_visual_model = nil
    player_tree.held_rod_model = nil
    if character == nil or type(item_id) ~= "string" or type(opts.create_unit) ~= "function" then return end

    local mount, model, err = HeldRodLeaf.create_visual(opts.create_unit, player_tree.user_id, character, item_id)
    if not mount or not model then
      if err ~= nil and err ~= "no-visual" and err ~= "invalid-args" then
        player_tree._held_rod_failed = true
        if type(opts.on_error) == "function" then
          opts.on_error("[HeldRodLeaf] 手持道具投影失败: " .. tostring(err))
        else
          print("[HeldRodLeaf] 手持道具投影失败", player_tree.user_id, tostring(err))
        end
      end
      return
    end

    ---@type table<string, any>?
    local item = GameCfg.Items.Definitions[item_id]
    player_tree.held_visual_model = model
    player_tree.held_rod_model = (item ~= nil and item.Type == "鱼竿") and model or nil

    es:on_cleanup(function()
      if player_tree.held_visual_model == model then
        player_tree.held_visual_model = nil
      end
      if player_tree.held_rod_model == model then
        player_tree.held_rod_model = nil
      end
      destroy_quietly(model)
      destroy_quietly(mount)
    end)
  end)
end

return HeldRodLeaf
