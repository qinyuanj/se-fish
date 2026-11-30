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

--- 本地玩家；共享对象没给钩子时当作没有本地玩家。
local function local_player_of(shared)
  if type(shared.get_local_player) ~= "function" then
    return nil
  end
  return shared.get_local_player()
end

--- 全部玩家；共享对象没给钩子时退化成空表。
local function players_of(shared)
  if type(shared.get_players) ~= "function" then
    return {}
  end
  return shared.get_players()
end

--- 世界视图候选：自己与小队成员不参与，其余读相位；用户 id 顺带回给入列用。
local function world_candidate(shared, player, me)
  local user_id = read_player_user_id(player)
  if player == me then
    return user_id, nil
  end
  if user_id ~= nil and type(shared.is_squad_member) == "function" and shared.is_squad_member(user_id) then
    return user_id, nil
  end
  return user_id, read_player_phase(player)
end

--- 世界目标入列：拿得到坐标且落在半径内才给按钮。
local function add_world_row(list, player, user_id, position, range_sq)
  if position == nil then
    return
  end
  local target_pos = read_player_position(player)
  if target_pos == nil then
    return
  end
  if ViewUtil.distance_sq_xz(position, target_pos) <= range_sq then
    list[#list + 1] = { userId = user_id, position = target_pos }
  end
end

local function collect_world_targets(shared, position)
  local list = {}
  local has_downed = false
  local me = local_player_of(shared)
  local range_sq = GameCfg.Rescue.Range * GameCfg.Rescue.Range
  for _, player in ipairs(players_of(shared)) do
    local user_id, phase = world_candidate(shared, player, me)
    if is_downed_or_rescuing(phase) then
      has_downed = true
      add_world_row(list, player, user_id, position, range_sq)
    end
  end
  return list, has_downed
end

--- 队伍成员 -> 玩家实例；读不到用户 id 的玩家不参与。
local function party_players_by_id(shared)
  local by_id = {}
  for _, player in ipairs(players_of(shared)) do
    local user_id = read_player_user_id(player)
    if user_id ~= nil then
      by_id[user_id] = player
    end
  end
  return by_id
end

--- 队友目标入列：行上标了 self 的不算，本人与拿不到坐标的也不给按钮。
local function add_squad_row(list, row, by_id, me, position, range_sq)
  local target = by_id[row.userId]
  if target == nil or target == me or position == nil then
    return
  end
  local target_pos = read_player_position(target)
  if target_pos == nil then
    return
  end
  if ViewUtil.distance_sq_xz(position, target_pos) <= range_sq then
    list[#list + 1] = { userId = row.userId, position = target_pos }
  end
end

local function collect_squad_targets(shared, party, position)
  local list = {}
  if type(party) ~= "table" or party.state ~= "party" then
    return list, false
  end
  local by_id = party_players_by_id(shared)
  local me = local_player_of(shared)
  local range_sq = GameCfg.Rescue.Range * GameCfg.Rescue.Range
  local has_downed = false
  for _, row in ipairs(party.members or {}) do
    if not row.self and is_downed_or_rescuing(row.phase) then
      has_downed = true
      add_squad_row(list, row, by_id, me, position, range_sq)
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

--- 交互服务里的发送函数与序号发放器；服务缺失时返回 nil。
local function interaction_sender(ctx)
  local services = ctx.services
  if services == nil then
    return nil
  end
  return services.send_interact, services.next_seq
end

--- 点击载荷：目标取条目最新的用户 id，seq 由交互服务发放，没有发放器就用 1。
local function rescue_click_payload(item_signal, row, next_seq)
  local latest = item_signal:now() or row
  return {
    target = GameCfg.Rescue.Target,
    action = GameCfg.Rescue.Action,
    targetUserId = latest.userId,
    seq = type(next_seq) == "function" and next_seq() or 1,
  }
end

--- 抢救按钮点击：没有交互服务时静默忽略。
local function rescue_on_click(ctx, item_signal, row)
  local send, next_seq = interaction_sender(ctx)
  if type(send) ~= "function" then
    return
  end
  send(rescue_click_payload(item_signal, row, next_seq))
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
            rescue_on_click(ctx, item_signal, row)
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
