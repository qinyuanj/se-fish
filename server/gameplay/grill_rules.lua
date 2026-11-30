-- 烧烤（烤肉架）行为的规则与回包共用件（L2 server.gameplay）：从 player_grill.lua 原样搬出的纯函数，
-- 只读 common.game_cfg / common.grill_curve / common.body_scale 与 EngineRead.client_sender；
-- 函数体不调用 GrillBehavior、不改行为表，行为表用局部别名按原签名继续调用。
local BodyScale = require("common.body_scale")
local EngineRead = require("common.engine_read")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local GameCfg = require("common.game_cfg")
local GrillCurve = require("common.grill_curve")
local Number = require("common.number")
local ZoneMarkers = require("common.zone_markers")

local GrillRules = {}

local ITEM_BAR = GameCfg.Items.ContainerId.ItemBar
local BACKPACK = GameCfg.Items.ContainerId.Backpack

function GrillRules.cfg()
  return GameCfg.Grill
end

function GrillRules.flat_distance(a, b)
  if not a or not b then return math.huge end
  local dx, dz = (a.x or 0) - (b.x or 0), (a.z or 0) - (b.z or 0)
  return math.sqrt(dx * dx + dz * dz)
end

function GrillRules.is_token(item_id)
  local exchanges = GameCfg.Content and GameCfg.Content.Exchanges or {}
  for _, chain in ipairs(exchanges) do
    if chain.EliteToken == item_id or chain.BossToken == item_id then return true end
  end
  return false
end

function GrillRules.grillable(entry)
  if type(entry) ~= "table" or (entry.count or 0) <= 0 then return false end
  local definition = GameCfg.Items.Definitions[entry.itemId]
  if not definition then return false end
  if definition.Type ~= "食物" and definition.Type ~= "极品食物" then return false end
  return GameCfg.Items.cook_rate(entry) == nil
end

--- 容器里取槽位条目：槽位为空或容器不是表时返回 nil。
---@param items any
---@param slot any
---@return any
local function slot_entry(items, slot)
  if not slot or type(items) ~= "table" then return nil end
  return items[slot]
end

--- 槽位条目是否可用：必须是 table 且数量为正。
---@param entry any
---@return boolean
local function usable_entry(entry)
  if type(entry) ~= "table" then return false end
  return (entry.count or 0) > 0
end

--- 读当前选中槽位的条目；不可用时返回 nil, nil。
---@param data table
---@return any, any
function GrillRules.selected_entry(data)
  if type(data) ~= "table" then return nil, nil end
  local state = data.data
  if type(state) ~= "table" then return nil, nil end
  local containers = state.containers
  if type(containers) ~= "table" then return nil, nil end
  local slot = state.selected_slot
  local entry = slot_entry(containers[ITEM_BAR], slot)
  if not usable_entry(entry) then return nil, nil end
  return slot, entry
end

-- 熟度与其存档标记同源：有熟度才写 saved，客户端按此还原。
local function rate_saved(rate)
  return rate and { k = rate } or nil
end

function GrillRules.place(data, item_id, mult, rate, select_slot)
  local pairs_ = {
    { ITEM_BAR, data:item_bar_capacity() },
    { BACKPACK, data:backpack_capacity() },
  }
  for _, pair in ipairs(pairs_) do
    local items = data.data.containers[pair[1]]
    for index = 1, pair[2] do
      local entry = items[index]
      if not entry or (entry.count or 0) <= 0 then
        items[index] = {
          itemId = item_id,
          count = 1,
          containerId = pair[1],
          mult = mult,
          cooked = rate,
          saved = rate_saved(rate),
        }
        if select_slot and pair[1] == ITEM_BAR then data.data.selected_slot = index end
        return true
      end
    end
  end
  return false
end

function GrillRules.ensure_recovery(data)
  if type(data.extra) ~= "table" then data.extra = {} end
  if type(data.extra.recovery) ~= "table" then data.extra.recovery = {} end
  return data.extra.recovery
end

-- 结果回包与状态推送只有频道与载荷字段不同，共用 EngineRead.client_sender 生成。
GrillRules.reply = EngineRead.client_sender({
  tag = "PlayerGrill", channel = "GrillResult", context = "PlayerGrill.reply", field = "action",
})

-- 推送当前烧烤状态到客户端，失败记录带上下文日志。
GrillRules.push_state = EngineRead.client_sender({
  tag = "PlayerGrill", channel = "GrillState", context = "PlayerGrill.push_state", field = "state", verb = "推送失败",
})

function GrillRules.fail(remote, player, reason, seq)
  return GrillRules.reply(remote, player, { seq = seq, ok = false, reason = reason })
end

-- 场景锚点缓存查找；只被 anchor_in_range 使用，留在模块内不导出。
-- 运行期唯一锚点来源是编辑态导出的只读几何表（ADR-0013 / #410）：
-- 烧烤点已开启静态优化，游戏内不再创建完整 Unit，不能再用 World 服务按名查单位。
local function find_anchor(name, cache)
  if cache[name] then return cache[name] end
  local position = ZoneMarkers.anchor_position(name)
  if not position then return nil end
  local anchor = { Name = name, Position = position }
  cache[name] = anchor
  return anchor
end

-- 候选烧烤点是否够得着：锚点按导出的只读几何表查，锚点缺失或超距都算不在。
local function anchor_reached(character, pos, point, cache)
  local anchor = find_anchor(point.AnchorName, cache)
  local center = anchor and anchor.Position
  local radius = BodyScale.interaction_radius(character, GrillRules.cfg().Radius) + (GrillRules.cfg().Slack or 0)
  if center and GrillRules.flat_distance(pos, center) <= radius then return anchor end
  return nil
end

function GrillRules.anchor_in_range(player, cache)
  local character = player and player.Character
  local pos = character and character.Position
  if not pos then return nil, nil end
  for _, point in ipairs(GrillRules.cfg().Points or {}) do
    local anchor = anchor_reached(character, pos, point, cache)
    if anchor then
      return point.AnchorName, anchor
    end
  end
  return nil, nil
end

function GrillRules.rate_of(session, now)
  if session.rate ~= nil then return session.rate end
  local elapsed = now - (session.startedAt or now)
  if GrillCurve.is_burnt(elapsed, GrillRules.cfg()) then return 0 end
  return GrillCurve.rate(elapsed, GrillRules.cfg())
end

function GrillRules.pending_rate(pending, now)
  if type(pending) ~= "table" then return nil end
  if pending.cooked ~= nil then return pending.cooked end
  if type(pending.at) ~= "number" then return nil end
  local elapsed = now - pending.at
  if GrillCurve.is_burnt(elapsed, GrillRules.cfg()) then return 0 end
  return GrillCurve.rate(elapsed, GrillRules.cfg())
end

local function make_vec3(x, y, z)
  local v3 = rawget(_G, "Vector3")
  if type(v3) == "table" and type(v3.New) == "function" then
    return v3.New(x, y, z)
  end
  return { x = x, y = y, z = z }
end

local function make_color(rgba)
  if type(rgba) ~= "table" then return nil end
  local color_ctor = rawget(_G, "Color")
  if type(color_ctor) == "table" and type(color_ctor.New) == "function" then
    return color_ctor.New(rgba[1], rgba[2], rgba[3], rgba[4])
  end
  return nil
end

local function clamp_scale(value, max_scale)
  if not Number.is_finite_number(value) or value <= 0 then return max_scale end
  if value > max_scale then return max_scale end
  return value
end

local function species_body_factor(species)
  local weight = species and species.BaseWeight
  if not Number.is_finite_number(weight) or weight <= 10 then return 1 end
  return 1 + math.log(weight / 10, 10) * 0.5
end

local function resolve_grill_scale(entry, species, mult)
  local scale_cfg = FishCustomAssets.Scale
  local default_scale, max_scale = scale_cfg.GrillScale, scale_cfg.GrillMaxScale
  local base = (entry and Number.is_finite_number(entry.GrillScale) and entry.GrillScale > 0)
    and entry.GrillScale or default_scale
  local m = (Number.is_finite_number(mult) and mult > 0) and mult or 1
  local factor = base * m * species_body_factor(species)
  local cal = entry and entry.Calibration and entry.Calibration.Scale
  if type(cal) == "table" then
    return make_vec3(
      clamp_scale(factor * (Number.is_finite_number(cal.x) and cal.x > 0 and cal.x or 1), max_scale),
      clamp_scale(factor * (Number.is_finite_number(cal.y) and cal.y > 0 and cal.y or 1), max_scale),
      clamp_scale(factor * (Number.is_finite_number(cal.z) and cal.z > 0 and cal.z or 1), max_scale)
    )
  end
  local cal_n = (Number.is_finite_number(cal) and cal > 0) and cal or 1
  local s = clamp_scale(factor * cal_n, max_scale)
  return make_vec3(s, s, s)
end

local function grill_position(anchor_pos)
  if anchor_pos == nil then return nil end
  local ok, vec = EngineRead.read_vec3(anchor_pos, "GrillRules.visual_props")
  if not ok or vec == nil then return anchor_pos end
  local height = GrillRules.cfg().VisualHeight or 0.5
  return make_vec3(vec.x, vec.y + height, vec.z)
end

--- 构造烤架上静态展示单位的属性表：已导入整鱼用自定义网格且跳过纯色染色，
--- 未导入官方整鱼用官方网格与原 VisualColor，非整鱼可烤物沿用占位视觉。
---@param user_id any
---@param item_id string
---@param mult number|nil
---@param anchor_pos any
---@return table
function GrillRules.visual_props(user_id, item_id, mult, anchor_pos)
  local species = GameCfg.Fish[item_id]
  ---@cast species table<string, any>?
  local custom = species and FishCustomAssets.get_species_asset(item_id) or nil
  local mesh, scale_vec, color
  if custom then
    mesh = custom.Mesh
    scale_vec = resolve_grill_scale(custom, species, mult)
  elseif species then
    mesh = FishCustomAssets.resolve_mesh(species) or GameCfg.Loot.ItemMesh
    scale_vec = resolve_grill_scale(nil, species, mult)
    color = make_color(species.VisualColor)
  else
    local item_def = GameCfg.Items.Definitions[item_id]
    ---@cast item_def table<string, any>?
    local visual = item_def and item_def.Visual
    mesh = (visual and visual.Mesh) or GameCfg.Loot.ItemMesh
    local vs = visual and visual.Scale
    if type(vs) == "table" and Number.is_finite_number(vs.x) and Number.is_finite_number(vs.y) and Number.is_finite_number(vs.z) then
      scale_vec = make_vec3(vs.x, vs.y, vs.z)
    else
      local s = FishCustomAssets.Scale.GrillScale
      scale_vec = make_vec3(s, s, s)
    end
    color = item_def and make_color(item_def.IconColor) or nil
  end
  local props = {
    Name = "GrillFish" .. tostring(user_id),
    Position = grill_position(anchor_pos),
    RenderMeshId = mesh,
    Scale = scale_vec,
    PhysicsActive = false, GravityEnabled = false, CanCollide = false, Liftable = false,
  }
  if color ~= nil then props.ModelColor1 = color end
  return props
end

return GrillRules
