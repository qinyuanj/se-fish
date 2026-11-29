local EngineRead = require("common.engine_read")
local GameCfg = require("common.game_cfg")
local Spoke = require("common.packages.spoke.api")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local Controls = require("client.ui.controls")
local ViewUtil = require("client.views.view_util")

local State = Spoke.State

local RescueView = {}

local function rows_equals(a, b)
  if a == b then
    return true
  end
  if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i].userId ~= b[i].userId then
      return false
    end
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

local read_player_user_id = RescueView.read_player_user_id
local read_player_phase = RescueView.read_player_phase
local read_player_position = RescueView.read_player_position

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

local function collect_world_targets(shared, position)
  local list = {}
  local has_downed = false
  local me = type(shared.get_local_player) == "function" and shared.get_local_player() or nil
  local players = type(shared.get_players) == "function" and shared.get_players() or {}
  local range_sq = GameCfg.Rescue.Range * GameCfg.Rescue.Range
  for _, player in ipairs(players) do
    local user_id = read_player_user_id(player)
    local squad_owned = user_id ~= nil and type(shared.is_squad_member) == "function" and shared.is_squad_member(user_id)
    local phase = player ~= me and not squad_owned and read_player_phase(player) or nil
    if is_downed_or_rescuing(phase) then
      has_downed = true
      if position ~= nil then
        local target_pos = read_player_position(player)
        local dist_sq = target_pos ~= nil and ViewUtil.distance_sq_xz(position, target_pos) or nil
        if dist_sq ~= nil and dist_sq <= range_sq then
          list[#list + 1] = { userId = user_id, position = target_pos }
        end
      end
    end
  end
  return list, has_downed
end

local function collect_squad_targets(shared, party, position)
  local list = {}
  local has_downed = false
  if type(party) ~= "table" or party.state ~= "party" then
    return list, false
  end
  local me = type(shared.get_local_player) == "function" and shared.get_local_player() or nil
  local players = type(shared.get_players) == "function" and shared.get_players() or {}
  local by_id = {}
  for _, player in ipairs(players) do
    local user_id = read_player_user_id(player)
    if user_id ~= nil then
      by_id[user_id] = player
    end
  end
  local range_sq = GameCfg.Rescue.Range * GameCfg.Rescue.Range
  for _, row in ipairs(party.members or {}) do
    if not row.self and is_downed_or_rescuing(row.phase) then
      has_downed = true
      local target = by_id[row.userId]
      if target ~= nil and target ~= me and position ~= nil then
        local target_pos = read_player_position(target)
        local dist_sq = target_pos ~= nil and ViewUtil.distance_sq_xz(position, target_pos) or nil
        if dist_sq ~= nil and dist_sq <= range_sq then
          list[#list + 1] = { userId = row.userId, position = target_pos }
        end
      end
    end
  end
  return list, has_downed
end

function RescueView.driver_spec(shared, config)
  local mode = config.mode
  local driver_name = config.name
  return {
    name = driver_name,
    mount = function(scope, ctx)
      local watch_active = State.new(driver_name .. ".watch_active", false)

      local function refresh()
        local position = ctx.store.position:now()
        local list, has_downed
        if mode == "squad" then
          list, has_downed = collect_squad_targets(shared, ctx.store.party:now(), position)
        else
          list, has_downed = collect_world_targets(shared, position)
        end
        shared.rows:set(list)
        if watch_active:now() ~= has_downed then
          watch_active:set(has_downed)
        end
      end

      scope:effect(driver_name .. "Sync", function(es)
        if mode == "squad" then
          es:d(ctx.store.party)
        end
        es:d(ctx.store.position)
        es:d(ctx.clock.second)
        refresh()
      end)

      scope:phase(driver_name .. "WatchPhase", watch_active, function(ps)
        ps:subscribe(ctx.clock.on_frame, refresh)
      end)
    end,
  }
end

function RescueView.bubble_spec(shared, config)
  local key_prefix = config.key_prefix or ""
  local scene_kind = config.scene_kind
  local scene_prefix = config.scene_prefix
  local button_prefix = config.button_prefix
  local log_tag = config.log_tag
  local fail_label = config.fail_label or "抢救按钮创建失败"

  return {
    items = function(es)
      return es:d(shared.rows)
    end,
    key_of = function(row)
      return key_prefix .. tostring(row.userId)
    end,
    mount = function(scope, ctx, item_signal)
      local row = item_signal:now()
      local node = ViewUtil.create_anchor_scene_node(
        scope, ctx, row, GameCfg.Rescue.BubbleHeight, scene_kind, scene_prefix .. tostring(row.userId)
      )
      local ok, err = pcall(function()
        Controls.button(scope, ctx, {
          name = button_prefix .. tostring(row.userId),
          parent = node,
          rect = Layout.rect(72, 24, 144, 48),
          text = GameCfg.Rescue.PromptText,
          variant = "hud_gold",
          font_size = Tokens.FONT_SIZE.BODY,
          z_order = Tokens.Z.HUD_CONTENT,
          on_click = function()
            local latest = item_signal:now() or row
            local next_seq = ctx.services and ctx.services.next_seq
            local send = ctx.services and ctx.services.send_interact
            if type(send) == "function" then
              send({
                target = GameCfg.Rescue.Target,
                action = GameCfg.Rescue.Action,
                targetUserId = latest.userId,
                seq = type(next_seq) == "function" and next_seq() or 1,
              })
            end
          end,
        })
      end)
      if not ok then
        if node ~= nil then
          EngineRead.destroy_unit(node, "RescueView.bubble_spec.cleanup")
        end
        print(log_tag .. " " .. fail_label, tostring(err))
        return
      end
    end,
  }
end

-- 两个宿主视图（钓鱼佬 / 小队）的抢救浮层只在文案、节点前缀与目标来源上不同；
-- 预设集中在这里，各视图按名字取入口，不再各写一份参数表。
local PRESETS = {
    fisherman = {
        state_label = "FishermanView.rescue_rows",
        driver = { name = "FishermanRescueDriver", mode = "world" },
        bubble = {
            key_prefix = "rescue:", scene_kind = "rescue", scene_prefix = "SceneNodeRescue_",
            button_prefix = "BtnRescue", log_tag = "[FishermanView]", fail_label = "抢救按钮创建失败",
        },
    },
    squad = {
        state_label = "SquadView.rescue_rows",
        driver = { name = "SquadRescueDriver", mode = "squad" },
        bubble = {
            key_prefix = "", scene_kind = "squad_rescue", scene_prefix = "SceneNodeSquadRescue_",
            button_prefix = "BtnSquadRescue", log_tag = "[SquadView]", fail_label = "队友抢救按钮创建失败",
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
    if preset == nil then
        error("[RescueView] 未知的抢救预设：" .. tostring(name), 3)
    end
    return {
        state = function(options)
            return RescueView.create_state(preset.state_label, options)
        end,
        driver_spec = function(shared)
            return RescueView.driver_spec(shared, preset.driver)
        end,
        bubble_spec = function(shared)
            return RescueView.bubble_spec(shared, preset.bubble)
        end,
    }
end

return RescueView
