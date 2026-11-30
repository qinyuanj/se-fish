-- 服务端左手持竿 / 手持外观纯输出叶子投影（ADR-0032 §3、§4 / #297-A1a）：
-- 仅在树底消费 character 与 held_visual_item_id，经注入的 create_unit 单向创建挂点与视觉模型，

local GameCfg = require("common.game_cfg")

local HeldRodLeaf = {}

local function make_vec3(scale)
  return Vector3.New(scale.x, scale.y, scale.z)
end

local function make_color(rgba)
  return Color.New(rgba[1], rgba[2], rgba[3], rgba[4])
end

--- 物品定义是否带可挂载的 Visual.Socket（解析与创建共用同一判据）。
---@param item table|nil
---@return boolean
local function has_socket(item)
  if not item then return false end
  local visual = item.Visual
  if not visual then return false end
  if not visual.Socket then return false end
  return true
end

--- held 处于槽位形态时返回其声明的槽位号。
---@param held table|nil
---@return any
local function slot_from_held(held)
  if type(held) ~= "table" then return nil end
  if held.kind ~= "slot" then return nil end
  return held.slot
end

--- 槽位对应的物品栏条目。
---@param item_bar table|nil
---@param slot any
---@return table|nil
local function bar_entry(item_bar, slot)
  if slot == nil then return nil end
  if type(item_bar) ~= "table" then return nil end
  return item_bar[slot]
end

--- 条目里有效（数量 > 0）的物品 ID。
---@param entry table|nil
---@return string|nil
local function entry_item_id(entry)
  if type(entry) ~= "table" then return nil end
  if (entry.count or 0) <= 0 then return nil end
  return entry.itemId
end

--- 物品 ID 对应的共享配置定义。
---@param item_id string|nil
---@return table|nil
local function item_definition(item_id)
  if not item_id then return nil end
  return GameCfg.Items.Definitions[item_id]
end

--- held 处于武器形态时的手持物品 ID。
---@param held table|nil
---@return string|nil
local function weapon_item_id(held)
  if type(held) ~= "table" then return nil end
  if held.kind ~= "weapon" then return nil end
  return held.id
end

--- 解析当前应投影到左手的视觉物品 ID（鱼竿优先，其次手持带 Visual.Socket 的武器）。
---@param held table|nil
---@param selected_slot number|nil
---@param item_bar table|nil
---@return string|nil
function HeldRodLeaf.resolve_visual_item_id(held, selected_slot, item_bar)
  local slot = slot_from_held(held)
  if type(held) ~= "table" or held.kind == nil then
    slot = selected_slot
  end
  local item_id = entry_item_id(bar_entry(item_bar, slot))
  ---@type table<string, any>?
  local item = item_definition(item_id)
  if not item or item.Type ~= "鱼竿" then
    item_id = weapon_item_id(held)
    item = item_definition(item_id)
  end
  if not has_socket(item) then return nil end
  return item_id
end

--- 鱼竿统一用共享的 RodVisual，其余物品用自身 Visual。
---@param item table
---@return table
local function visual_cfg(item)
  if item.Type == "鱼竿" then return GameCfg.Items.RodVisual end
  return item.Visual
end

--- 建左手挂点。
---@return any mount, string|nil err
local function create_mount(create_unit, uid, character, cfg)
  local ok, mount = pcall(create_unit, "SkeletalSocketMount", {
    Name = "HeldRodMount_" .. uid,
    Parent = character,
    SocketName = cfg.Socket,
  })
  if not ok or not mount then
    return nil, "mount-failed:" .. tostring(mount)
  end
  return mount, nil
end

--- 在挂点下建视觉模型。
---@return any model, string|nil err
local function create_model(create_unit, uid, mount, cfg, item)
  local ok, model = pcall(create_unit, "WorldUnit", {
    Name = "HeldRod_" .. uid,
    Parent = mount,
    RenderMeshId = cfg.Mesh,
    Scale = make_vec3(cfg.Scale),
    PhysicsActive = false,
    CanCollide = false,
    CanTouch = false,
    CanTrigger = false,
    CanQuery = false,
    ModelVisible = true,
    ModelColor1 = make_color(item.IconColor),
  })
  if not ok or not model then
    return nil, "model-failed:" .. tostring(model)
  end
  return model, nil
end

--- 回收半成品；对象已失效时静默忽略。
---@param unit any
local function destroy_quietly(unit)
  if not unit then return end
  pcall(function() unit:Destroy() end)
end

--- 挂点已建好后建模型，模型失败时回收挂点。
---@return any mount, any model, string|nil err
local function build_visual(create_unit, user_id, character, item)
  ---@type table<string, any>
  local cfg = visual_cfg(item)
  local uid = tostring(user_id)

  local mount, mount_err = create_mount(create_unit, uid, character, cfg)
  if not mount then
    return nil, nil, mount_err
  end

  local model, model_err = create_model(create_unit, uid, mount, cfg, item)
  if model then return mount, model, nil end

  destroy_quietly(mount) -- 创建模型失败后回收已创建的挂点，兼容挂点已失效
  return nil, nil, model_err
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
  if not has_socket(item) then
    return nil, nil, "no-visual"
  end

  return build_visual(create_unit, user_id, character, item)
end

--- 归一化可选参数。
---@param opts any
---@return table
local function normalize_opts(opts)
  if type(opts) ~= "table" then return {} end
  return opts
end

--- 从树容器里取信号；容器缺失时返回 nil（等价于旧的内联 and 链）。
---@param container any
---@param key string
---@return any
local function signal_of(container, key)
  if type(container) ~= "table" then return nil end
  return container[key]
end

--- no-visual / invalid-args 属于常规降级，不算投影失败。
---@param err string|nil
---@return boolean
local function is_reportable(err)
  if err == nil then return false end
  if err == "no-visual" then return false end
  if err == "invalid-args" then return false end
  return true
end

--- 上报投影失败：优先走注入回调，否则打日志。
---@param player_tree table
---@param opts table
---@param err string|nil
local function report_failure(player_tree, opts, err)
  if not is_reportable(err) then return end
  player_tree._held_rod_failed = true
  if type(opts.on_error) == "function" then
    opts.on_error("[HeldRodLeaf] 左手持竿投影失败: " .. tostring(err))
    return
  end
  print("[HeldRodLeaf] 左手持竿投影失败", player_tree.user_id, tostring(err))
end

--- 叶子清理时回收模型与挂点。
local function bind_cleanup(es, mount, model)
  es:on_cleanup(function()
    destroy_quietly(model) -- 角色已销毁时引擎可能已连带回收子 Unit
    destroy_quietly(mount) -- 角色已销毁时引擎可能已连带回收挂点
  end)
end

--- character 与 item 都就绪时才建视觉，失败按需上报。
local function attach_visual(es, player_tree, opts, character, item_id)
  if character == nil or type(item_id) ~= "string" then return end
  if type(opts.create_unit) ~= "function" then return end

  local mount, model, err = HeldRodLeaf.create_visual(opts.create_unit, player_tree.user_id, character, item_id)
  if not mount or not model then
    report_failure(player_tree, opts, err)
    return
  end

  bind_cleanup(es, mount, model)
end

--- 叶子主体：读信号 -> 解析依赖 -> 建视觉。
local function project_leaf(es, player_tree, opts)
  local character_sig = signal_of(player_tree.states, "character")
  local item_sig = signal_of(player_tree.memos, "held_visual_item_id")
  if not character_sig or not item_sig then
    return
  end

  local retry_sig = signal_of(player_tree.states, "held_rod_retry")
  if retry_sig then
    local _ = es:d(retry_sig)
  end

  local character = es:d(character_sig)
  local item_id = es:d(item_sig)
  player_tree._held_rod_failed = false
  attach_visual(es, player_tree, opts, character, item_id)
end

---@param s table EffectBuilder
---@param player_tree table
---@param opts? table { create_unit?: function, on_error?: function }
function HeldRodLeaf.mount(s, player_tree, opts)
  opts = normalize_opts(opts)

  return s:effect("Leaf:HeldRodProjection", function(es)
    project_leaf(es, player_tree, opts)
  end)
end

return HeldRodLeaf
