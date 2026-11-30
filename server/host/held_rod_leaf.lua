local GameCfg = require("common.game_cfg")

local HeldRodLeaf = {}

---@param item table|nil
---@return boolean
local function has_socket(item)
  return item ~= nil and item.Visual ~= nil and item.Visual.Socket ~= nil
end

--- 解析当前应投影到左手的视觉物品 ID（鱼竿优先，其次手持带 Visual.Socket 的武器）。
---@param held table|nil
---@param selected_slot number|nil
---@param item_bar table|nil
---@return string|nil
function HeldRodLeaf.resolve_visual_item_id(held, selected_slot, item_bar)
  local slot = selected_slot
  if type(held) == "table" and held.kind ~= nil then
    slot = held.kind == "slot" and held.slot or nil
  end
  local entry = (slot ~= nil and type(item_bar) == "table") and item_bar[slot] or nil
  local item_id = (type(entry) == "table" and (entry.count or 0) > 0) and entry.itemId or nil
  ---@type table<string, any>?
  local item = item_id and GameCfg.Items.Definitions[item_id] or nil
  if not item or item.Type ~= "鱼竿" then
    item_id = (type(held) == "table" and held.kind == "weapon") and held.id or nil
    item = item_id and GameCfg.Items.Definitions[item_id] or nil
  end
  return has_socket(item) and item_id or nil
end

local function destroy_quietly(unit)
  if unit then pcall(function() unit:Destroy() end) end
end

--- 单向创建左手挂点与视觉模型；失败时自动清理半成品并返回 nil, nil, err。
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

  local ok_m, mount = pcall(create_unit, "SkeletalSocketMount", {
    Name = "HeldRodMount_" .. uid,
    Parent = character,
    SocketName = cfg.Socket,
  })
  if not ok_m or not mount then return nil, nil, "mount-failed:" .. tostring(mount) end

  local ok_u, model = pcall(create_unit, "WorldUnit", {
    Name = "HeldRod_" .. uid,
    Parent = mount,
    RenderMeshId = cfg.Mesh,
    Scale = Vector3.New(cfg.Scale.x, cfg.Scale.y, cfg.Scale.z),
    PhysicsActive = false,
    CanCollide = false,
    CanTouch = false,
    CanTrigger = false,
    CanQuery = false,
    ModelVisible = true,
    ModelColor1 = Color.New(item.IconColor[1], item.IconColor[2], item.IconColor[3], item.IconColor[4]),
  })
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
    if character == nil or type(item_id) ~= "string" or type(opts.create_unit) ~= "function" then return end

    local mount, model, err = HeldRodLeaf.create_visual(opts.create_unit, player_tree.user_id, character, item_id)
    if not mount or not model then
      if err ~= nil and err ~= "no-visual" and err ~= "invalid-args" then
        player_tree._held_rod_failed = true
        if type(opts.on_error) == "function" then
          opts.on_error("[HeldRodLeaf] 左手持竿投影失败: " .. tostring(err))
        else
          print("[HeldRodLeaf] 左手持竿投影失败", player_tree.user_id, tostring(err))
        end
      end
      return
    end

    es:on_cleanup(function()
      destroy_quietly(model)
      destroy_quietly(mount)
    end)
  end)
end

return HeldRodLeaf
