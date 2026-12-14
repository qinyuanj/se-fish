-- 设施锚点气泡、离场范围守卫与公共视图助手（归属 L2 client.views）：
-- 统一收拢设施距离/互斥筛选、弹窗超距关闭、仲裁器驱动、物品显示名、可选时钟与道具栏公共发包/拖拽预览。

local ClientHostAdapter = require("client.host.host_adapter")
local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Number = require("common.rules.number")
local ZoneMarkers = require("common.rules.zone_markers")
local Spoke = require("common.packages.spoke.api")
local Tokens = require("client.ui.tokens")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")
local Modal = require("client.views.economy_modal")
local ViewUtil = require("client.views.view_util")

local State = Spoke.State
local FacilityAnchor = {}
local DRAG_PREVIEW_SIZE, DRAG_PREVIEW_OPACITY = 68, 0.72

--- 查找物品显示名（Items.Definitions → Fish），缺失返回 nil。
---@param item_id any
---@return string|nil
function FacilityAnchor.item_name_or_nil(item_id)
  if item_id == nil then return nil end
  local defs = GameCfg.Items and GameCfg.Items.Definitions
  local def = type(defs) == "table" and defs[item_id] or nil
  if type(def) == "table" and type(def.Name) == "string" and def.Name ~= "" then return def.Name end
  local fish = GameCfg.Fish and GameCfg.Fish[item_id] or nil
  if type(fish) == "table" and type(fish.Name) == "string" and fish.Name ~= "" then return fish.Name end
  return nil
end

--- 查找物品显示名，缺失时返回 fallback 或 tostring(item_id)。
---@param item_id any
---@param fallback string|nil
---@return string
function FacilityAnchor.item_display_name(item_id, fallback)
  local name = FacilityAnchor.item_name_or_nil(item_id)
  if name ~= nil then return name end
  if fallback ~= nil then return fallback end
  return item_id ~= nil and tostring(item_id) or ""
end

--- 解析可选时钟对象：优先 ctx.store.clock，其次 ctx.clock。
---@param ctx table|nil
---@return table|nil
function FacilityAnchor.optional_clock(ctx)
  if type(ctx) ~= "table" then return nil end
  if type(ctx.store) == "table" and type(ctx.store.clock) == "table" then return ctx.store.clock end
  return ctx.clock
end

--- 安全读取可选时钟当前秒数；时钟缺失或非有限数时返回 default。
---@overload fun(clock: table|nil, default: number): number
---@param clock table|nil
---@param default number|nil
---@return number|nil
function FacilityAnchor.read_clock(clock, default)
  if type(clock) == "table" and type(clock.now) == "function" then
    local val = clock.now()
    if Number.is_finite_number(val) then return val end
  end
  return default
end

--- 判断角色是否仍在指定锚点的 XZ 交互半径内（坐标缺失按在范围内放行）。
---@param position any
---@param character any
---@param anchor_pos any
---@param base_radius number
---@return boolean
function FacilityAnchor.in_range(position, character, anchor_pos, base_radius)
  if position == nil or anchor_pos == nil then return true end
  local radius = ClientHostAdapter.interaction_radius(character, base_radius)
  local dist_sq = ViewUtil.distance_sq_xz(position, anchor_pos)
  return dist_sq ~= nil and dist_sq <= radius * radius
end

--- 监听玩家离场超距：离开锚点交互半径时自动关闭弹窗或执行回调。
---@param scope table
---@param ctx table
---@param opts table
function FacilityAnchor.watch_anchor_range(scope, ctx, opts)
  local anchor_pos = opts.anchor_pos
  if anchor_pos == nil and type(opts.payload) == "table" then
    anchor_pos = opts.payload.position
    if anchor_pos == nil and type(opts.resolve_anchor_name) == "function" then
      local anchor_name = opts.resolve_anchor_name(opts.payload)
      if type(anchor_name) == "string" and anchor_name ~= "" then
        anchor_pos = ZoneMarkers.anchor_position_of(ViewUtil.zone_snapshot(ctx), anchor_name)
      end
    end
  end
  if anchor_pos == nil then return end
  scope:effect(opts.effect_name, function(es)
    local position, character = es:d(ctx.store.position), es:d(ctx.store.local_character)
    if position ~= nil and not FacilityAnchor.in_range(position, character, anchor_pos, opts.base_radius) then
      if type(opts.on_out_of_range) == "function" then opts.on_out_of_range()
      elseif opts.modal_id ~= nil then Modal.close_modal(ctx, opts.modal_id) end
    end
  end)
end

--- 气泡卸载时若玩家已超出锚点范围且对应弹窗仍打开，则自动关闭。
---@param scope table
---@param ctx table
---@param modal_ids table<string, boolean>
---@param bubble_key string
---@param anchor_pos any
---@param base_radius number
function FacilityAnchor.bind_modal_leave_cleanup(scope, ctx, modal_ids, bubble_key, anchor_pos, base_radius)
  scope:on_cleanup(function()
    local active = ctx.store.active_modal:now()
    if not modal_ids[active] then return end
    local payload = ctx.store.modal_payload:now()
    if type(payload) ~= "table" or payload.bubbleKey ~= bubble_key then return end
    local position, character = ctx.store.position:now(), ctx.store.local_character:now()
    if position ~= nil and FacilityAnchor.in_range(position, character, anchor_pos, base_radius) then return end
    Modal.close_modal(ctx, active)
  end)
end

--- 构造固定锚点列表的设施气泡 spec（统一仲裁器订阅、交互半径判定与过滤）。
---@param opts table
---@return table spec
function FacilityAnchor.facility_bubble_spec(opts)
  return {
    items = function(es, store, ctx)
      local arbiter = ctx and ctx.ui_coord and ctx.ui_coord.interact_arbiter or nil
      if arbiter then arbiter:watch(es) end
      local position, character = es:d(store.position), es:d(store.local_character)
      if opts.require_position and position == nil then return {} end
      local radius = ClientHostAdapter.interaction_radius(character, opts.base_radius)
      local radius_sq, list = radius * radius, {}
      for index, entry in ipairs(opts.anchors or {}) do
        if opts.accept == nil or opts.accept(entry) then
          local dist_sq = ViewUtil.distance_sq_xz(position, entry.position)
          if dist_sq ~= nil and dist_sq <= radius_sq
            and (opts.exclusive == nil or opts.exclusive(arbiter, position, character, entry, index)) then
            list[#list + 1] = opts.map_entry ~= nil and opts.map_entry(entry, index) or entry
          end
        end
      end
      return list
    end,
    key_of = opts.key_of,
    mount = opts.mount,
  }
end

--- 构造动态目标（抢救/组队邀请）仲裁器驱动 spec。
---@param shared table
---@param opts table
---@return table spec
function FacilityAnchor.arbiter_driver_spec(shared, opts)
  local driver_name, source_key = opts.name, opts.source_key
  return {
    name = driver_name,
    mount = function(scope, ctx)
      local watch_active = State.new(driver_name .. ".watch_active", false)
      local arbiter = ctx.ui_coord and ctx.ui_coord.interact_arbiter or nil
      local function refresh()
        local list, has_candidates = opts.collect(shared, ctx)
        shared.rows:set(list)
        local candidates = {}
        for _, row in ipairs(list or {}) do
          candidates[#candidates + 1] = {
            id = tostring(row.userId), position = row.position, radius = opts.range, kind = opts.arbiter_kind,
          }
        end
        if arbiter then arbiter:set_source(source_key, candidates) end
        if type(opts.on_after_sync) == "function" then opts.on_after_sync(shared, list) end
        if watch_active:now() ~= has_candidates then watch_active:set(has_candidates) end
      end
      scope:effect(driver_name .. "Sync", function(es) opts.watch_deps(es, ctx); refresh() end)
      scope:phase(driver_name .. "WatchPhase", watch_active, function(ps) ps:subscribe(ctx.clock.on_frame, refresh) end)
      scope:on_cleanup(function() if arbiter then arbiter:clear_source(source_key) end end)
    end,
  }
end

--- 构造动态目标仲裁器胜出筛选函数（供抢救与组队邀请气泡复用）。
---@param shared table
---@param source_key string
---@return fun(es: table, store: table, ctx: table): table[]
function FacilityAnchor.arbiter_bubble_items(shared, source_key)
  return function(es, store, ctx)
    local arbiter = ctx and ctx.ui_coord and ctx.ui_coord.interact_arbiter or nil
    if arbiter then arbiter:watch(es) end
    local rows = es:d(shared.rows)
    local position, character = es:d(store.position), es:d(store.local_character)
    if position == nil or type(rows) ~= "table" or #rows == 0 then return {} end
    local winners = {}
    for _, row in ipairs(rows) do
      if not arbiter or arbiter:is_winner(source_key, tostring(row.userId), position, character) then
        winners[#winners + 1] = row
      end
    end
    return winners
  end
end

--- 挂载带异常回收保护的 3D 气泡按钮（按钮创建失败时销毁场景节点并落日志）。
---@param scope table
---@param ctx table
---@param opts table
---@return any node
function FacilityAnchor.mount_safe_bubble(scope, ctx, opts)
  local node = ViewUtil.create_anchor_scene_node(scope, ctx, opts.entry, opts.height, opts.scene_kind, opts.scene_name)
  if type(opts.after_node) == "function" then opts.after_node(node) end
  local btn_opts = opts.button_opts
  btn_opts.parent = node
  local ok, err = pcall(Controls.button, scope, ctx, btn_opts)
  if not ok then
    if node ~= nil then EngineRead.destroy_unit(node, opts.cleanup_context or "FacilityAnchor.mount_safe_bubble") end
    if opts.log_detail ~= nil then print(opts.log_tag .. " " .. opts.fail_label, opts.log_detail, tostring(err))
    else print(opts.log_tag .. " " .. opts.fail_label, tostring(err)) end
  end
  return node
end

--- 统一 HUD 操作上行（优先 services.send_hud_operate，缺失时回退 send_item_bar Operate + seq）。
---@param handle table
---@param payload table|nil
function FacilityAnchor.emit_operate(handle, payload)
  local services = type(handle.ctx) == "table" and handle.ctx.services or nil
  if type(services) ~= "table" then return end
  if type(services.send_hud_operate) == "function" then services.send_hud_operate(payload); return end
  if type(services.send_item_bar) ~= "function" then return end
  handle.op_seq = (handle.op_seq or 0) + 1
  local body = { action = "Operate", seq = handle.op_seq }
  for k, v in pairs(type(payload) == "table" and payload or {}) do body[k] = v end
  services.send_item_bar(body)
end

--- 构造道具栏与背包共用的 send_item_bar / send_action 封装。
---@param ctx table|nil
---@param opts table
---@param fallback_raw boolean|nil true 时 send_action 回退传整个 payload，否则优先 payload.value
---@return fun(payload: table), fun(action: string, value: any)
function FacilityAnchor.make_item_bar_senders(ctx, opts, fallback_raw)
  local send_item_bar = opts.send_item_bar or function(payload)
    local services = type(ctx) == "table" and ctx.services or nil
    if type(services) == "table" and type(services.send_item_bar) == "function" then
      services.send_item_bar(payload); return
    end
    if type(opts.send_action) == "function" then
      opts.send_action(payload.action, (not fallback_raw and payload.value ~= nil) and payload.value or payload)
    end
  end
  local send_action = opts.send_action or function(action, value)
    if action == "MoveSlot" and type(value) == "table" then
      send_item_bar({ action = "MoveSlot", from = value.from, index = value.index, target = value.target, slot = value.slot })
      return
    end
    send_item_bar({ action = action, value = value })
  end
  return send_item_bar, send_action
end

--- 创建道具栏/背包共用的拖拽跟手预览图节点。
---@param scope table
---@param ctx table
---@param name string
---@return any
function FacilityAnchor.create_drag_preview(scope, ctx, name)
  local node = Primitives.passive(ctx.create_node(scope, "EUIImage", {
    Name = name, Parent = ctx.root_node, Position = Tokens.vec2(0, 0),
    Size = Tokens.vec2(DRAG_PREVIEW_SIZE, DRAG_PREVIEW_SIZE),
    Image = Tokens.ASSET.SLOT_WOOD_BG, Opacity = DRAG_PREVIEW_OPACITY,
    Visible = false, LocalZOrder = Tokens.Z.OVERLAY_CONTENT,
  }))
  node.Opacity, node.Visible, node.LocalZOrder = DRAG_PREVIEW_OPACITY, false, Tokens.Z.OVERLAY_CONTENT
  return node
end

--- 刷新拖拽跟手预览图（icon / tint / position）。
---@param node any
---@param icon string|nil
---@param icon_color table|nil
---@param pos table|nil
function FacilityAnchor.update_drag_preview(node, icon, icon_color, pos)
  if node == nil or pos == nil then return end
  node.Image = icon or Tokens.ASSET.SLOT_WOOD_BG
  node.Color = ViewUtil.color(type(icon_color) == "table" and icon_color or Tokens.COLOR.WHITE)
  node.Position = Tokens.vec2(pos.x, pos.y)
  node.Visible = true
end

return FacilityAnchor
