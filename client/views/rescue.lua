local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local Spoke = require("common.packages.spoke.api")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")

local State = Spoke.State
local RescueView = {}

local function rows_equals(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then return false end
  for i = 1, #a do
    if a[i].userId ~= b[i].userId then return false end
  end
  return true
end

local function is_downed_or_rescuing(phase)
  return phase == "downed" or phase == "rescuing"
end

function RescueView.read_player_user_id(player)
  local ok, user_id = EngineRead.read_user_id(player, "RescueView.read_player_user_id")
  return ok and user_id or nil
end

function RescueView.read_player_phase(player)
  local ok, phase = EngineRead.read_attribute(player, "SurvivalPhase", "RescueView.read_player_phase")
  return ok and phase or nil
end

function RescueView.read_player_position(player)
  local ok, pos = EngineRead.read_player_position(player, "RescueView.read_player_position")
  return ok and pos or nil
end

function RescueView.create_flag_state(label, initial)
  return State.new(label, initial == true)
end

function RescueView.create_state(label, options)
  options = options or {}
  return {
    rows = State.new(label, {}, rows_equals),
    get_players = options.get_players,
    get_local_player = options.get_local_player,
    is_squad_member = options.is_squad_member,
  }
end

local function append_if_in_range(list, user_id, target, position, range_sq)
  if position == nil or target == nil then return end
  local target_pos = RescueView.read_player_position(target)
  if target_pos ~= nil and ViewUtil.distance_sq_xz(position, target_pos) <= range_sq then
    list[#list + 1] = { userId = user_id, position = target_pos }
  end
end

local function collect_world_targets(shared, position)
  local list, has_downed = {}, false
  local me = type(shared.get_local_player) == "function" and shared.get_local_player() or nil
  local range_sq = GameCfg.Rescue.Range * GameCfg.Rescue.Range
  for _, player in ipairs(type(shared.get_players) == "function" and shared.get_players() or {}) do
    local user_id = RescueView.read_player_user_id(player)
    local is_squad = user_id ~= nil and type(shared.is_squad_member) == "function" and shared.is_squad_member(user_id)
    if player ~= me and not is_squad and is_downed_or_rescuing(RescueView.read_player_phase(player)) then
      has_downed = true
      append_if_in_range(list, user_id, player, position, range_sq)
    end
  end
  return list, has_downed
end

local function collect_squad_targets(shared, party, position)
  local list, has_downed = {}, false
  if type(party) ~= "table" or party.state ~= "party" then return list, false end
  local by_id = {}
  for _, player in ipairs(type(shared.get_players) == "function" and shared.get_players() or {}) do
    local user_id = RescueView.read_player_user_id(player)
    if user_id ~= nil then by_id[user_id] = player end
  end
  local me = type(shared.get_local_player) == "function" and shared.get_local_player() or nil
  local range_sq = GameCfg.Rescue.Range * GameCfg.Rescue.Range
  for _, row in ipairs(party.members or {}) do
    if not row.self and is_downed_or_rescuing(row.phase) then
      has_downed = true
      local target = by_id[row.userId]
      if target ~= me then append_if_in_range(list, row.userId, target, position, range_sq) end
    end
  end
  return list, has_downed
end

function RescueView.driver_spec(shared, config)
  local mode, driver_name = config.mode, config.name
  local source_key = "rescue:" .. tostring(mode)
  local arbiter_kind = mode == "squad" and "squad_rescue" or "rescue"
  return {
    name = driver_name,
    mount = function(scope, ctx)
      local watch_active = State.new(driver_name .. ".watch_active", false)
      local arbiter = ctx.ui_coord and ctx.ui_coord.interact_arbiter or nil
      local function refresh()
        local position = ctx.store.position:now()
        local list, has_downed
        if mode == "squad" then
          list, has_downed = collect_squad_targets(shared, ctx.store.party:now(), position)
        else
          list, has_downed = collect_world_targets(shared, position)
        end
        shared.rows:set(list)
        local candidates = {}
        for _, row in ipairs(list or {}) do
          candidates[#candidates + 1] = {
            id = tostring(row.userId),
            position = row.position,
            radius = GameCfg.Rescue.Range,
            kind = arbiter_kind,
          }
        end
        if arbiter then arbiter:set_source(source_key, candidates) end
        if watch_active:now() ~= has_downed then watch_active:set(has_downed) end
      end

      scope:effect(driver_name .. "Sync", function(es)
        if mode == "squad" then es:d(ctx.store.party) end
        es:d(ctx.store.position); es:d(ctx.clock.second)
        refresh()
      end)
      scope:phase(driver_name .. "WatchPhase", watch_active, function(ps)
        ps:subscribe(ctx.clock.on_frame, refresh)
      end)
      scope:on_cleanup(function()
        if arbiter then arbiter:clear_source(source_key) end
      end)
    end,
  }
end

function RescueView.bubble_spec(shared, config)
  local key_prefix = config.key_prefix or ""
  local fail_label = config.fail_label or "抢救按钮创建失败"
  local source_key = config.arbiter_source or "rescue:world"
  return {
    items = function(es, store, ctx)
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
    end,
    key_of = function(row) return key_prefix .. tostring(row.userId) end,
    mount = function(scope, ctx, item_signal)
      local row = item_signal:now()
      local node = ViewUtil.create_anchor_scene_node(
        scope, ctx, row, GameCfg.Rescue.BubbleHeight, config.scene_kind, config.scene_prefix .. tostring(row.userId)
      )
      local ok, err = pcall(function()
        Controls.button(scope, ctx, {
          name = config.button_prefix .. tostring(row.userId), parent = node, rect = Layout.rect(72, 24, 144, 48),
          text = GameCfg.Rescue.PromptText, variant = "hud_gold", font_size = Tokens.FONT_SIZE.BODY,
          z_order = Tokens.Z.HUD_CONTENT,
          on_click = function()
            local services = ctx.services
            if services == nil or type(services.send_interact) ~= "function" then return end
            local latest = item_signal:now() or row
            services.send_interact({
              target = GameCfg.Rescue.Target, action = GameCfg.Rescue.Action,
              targetUserId = latest.userId,
              seq = type(services.next_seq) == "function" and services.next_seq() or 1,
            })
          end,
        })
      end)
      if not ok then
        if node ~= nil then EngineRead.destroy_unit(node, "RescueView.bubble_spec.cleanup") end
        print(config.log_tag .. " " .. fail_label, tostring(err))
      end
    end,
  }
end

local PRESETS = {
  fisherman = {
    state_label = "FishermanView.rescue_rows",
    driver = { name = "FishermanRescueDriver", mode = "world" },
    bubble = {
      key_prefix = "rescue:", scene_kind = "rescue", scene_prefix = "SceneNodeRescue_",
      button_prefix = "BtnRescue", log_tag = "[FishermanView]", fail_label = "抢救按钮创建失败",
      arbiter_source = "rescue:world",
    },
  },
  squad = {
    state_label = "SquadView.rescue_rows",
    driver = { name = "SquadRescueDriver", mode = "squad" },
    bubble = {
      key_prefix = "", scene_kind = "squad_rescue", scene_prefix = "SceneNodeSquadRescue_",
      button_prefix = "BtnSquadRescue", log_tag = "[SquadView]", fail_label = "队友抢救按钮创建失败",
      arbiter_source = "rescue:squad",
    },
  },
}

---@class RescueViewApi
---@field state fun(options: table|nil): table
---@field driver_spec fun(shared: table): table
---@field bubble_spec fun(shared: table): table

--- 取某视图的抢救入口集合：state / driver_spec / bubble_spec。
---@param name string 预设名："fisherman"（钓鱼佬）或 "squad"（小队）
---@return RescueViewApi
function RescueView.view_api(name)
  local preset = PRESETS[name]
  if preset == nil then error("[RescueView] 未知的抢救预设：" .. tostring(name), 3) end
  return {
    state = function(options) return RescueView.create_state(preset.state_label, options) end,
    driver_spec = function(shared) return RescueView.driver_spec(shared, preset.driver) end,
    bubble_spec = function(shared) return RescueView.bubble_spec(shared, preset.bubble) end,
  }
end

return RescueView
