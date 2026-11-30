-- slice-22（CRAP 归零）补充测试：RescueView 抢救目标收集与气泡按钮拆分出来的分支。
-- 锁的行为契约（拆分前后一致）：
--   1. 小队模式：队伍不在 party 状态时不出按钮；自己的行、非濒死相位、玩家列表里查不到的成员、
--      拿不到坐标或超出半径的队友都不入列；只要有濒死/抢救中成员就要置 watch 相位；
--   2. 世界模式：自己与小队成员不参与，其余按相位入列，同样要求坐标可得且在半径内；
--   3. 气泡点击：目标取条目最新的 userId，seq 由交互服务发放（没有发放器就用 1），没有交互服务时静默忽略；
--   4. 气泡建节点失败要销毁已创建的场景节点，不泄漏。

local GameCfg = require('common.game_cfg')
local EngineRead = require('common.engine_read')
local Controls = require('client.ui.controls')
local ViewUtil = require('client.views.view_util')
local RescueView = require('client.views.rescue_view')

local function vec(x, y, z) return { x = x, y = y, z = z } end

local function new_player(user_id, x, phase)
  local player = {
    UserId = user_id,
    Name = "p" .. tostring(user_id),
    attrs = {},
    Character = { Position = vec(x or 0, 0, 0) },
  }
  function player:SetAttribute(key, value) self.attrs[key] = value end
  function player:GetAttribute(key) return self.attrs[key] end
  if phase ~= nil then
    player:SetAttribute("SurvivalPhase", phase)
  end
  return player
end

-- driver 只用到 effect / phase 两个挂载点，这里把回调抓出来手动触发。
local function fake_scope()
  local scope = { effects = {}, phases = {} }
  function scope:effect(name, fn) self.effects[name] = fn end
  function scope:phase(name, state, fn) self.phases[name] = { state = state, fn = fn } end
  return scope
end

local function fake_es()
  return {
    d = function(_, signal)
      if type(signal) == "table" and type(signal.now) == "function" then
        return signal:now()
      end
      return signal
    end,
  }
end

local DRIVER_NAME = "RescueDriver"

local function run_driver(mode, options)
  local shared = {
    rows = { set = function(self, list) self.list = list end },
    get_players = options.no_players and nil or function() return options.players or {} end,
    get_local_player = options.no_local and nil or function() return options.me end,
    is_squad_member = options.no_membership and nil
      or function(user_id) return (options.members or {})[user_id] == true end,
  }
  local spec = RescueView.driver_spec(shared, { name = DRIVER_NAME, mode = mode })
  local scope = fake_scope()
  local ctx = {
    store = {
      party = { now = function() return options.party end },
      position = { now = function() return options.position end },
    },
    clock = {
      second = { now = function() return 0 end },
      on_frame = {},
    },
  }
  spec.mount(scope, ctx)
  scope.effects[DRIVER_NAME .. "Sync"](fake_es())
  return {
    shared = shared,
    spec = spec,
    scope = scope,
    ctx = ctx,
    rows = shared.rows.list or {},
    watch = scope.phases[DRIVER_NAME .. "WatchPhase"].state:now(),
  }
end

describe("RescueView 抢救目标与气泡拆分后的分支", function()
  it("test_driver_squad_collects_downed_mates_in_range", function()
    local me = new_player(1, 0, "alive")
    local mate = new_player(2, 1, "downed")
    local far = new_player(3, 200, "downed")
    local run = run_driver("squad", {
      players = { me, mate, far },
      me = me,
      members = { [1] = true, [2] = true, [3] = true },
      party = {
        state = "party",
        members = {
          { userId = 1, self = true, phase = "downed" },
          { userId = 2, phase = "downed" },
          { userId = 3, phase = "downed" },
        },
      },
      position = vec(0, 0, 0),
    })
    assert.are.equal(1, #run.rows, "只有半径内的濒死队友入列")
    assert.are.equal(2, run.rows[1].userId)
    assert.is_true(run.watch, "有濒死队友时要把 watch 相位置起来")
  end)

  it("test_driver_squad_skips_self_and_non_downed_rows", function()
    local me = new_player(1, 0, "downed")
    local mate = new_player(2, 1, "alive")
    local run = run_driver("squad", {
      players = { me, mate },
      me = me,
      party = {
        state = "party",
        members = {
          { userId = 1, self = true, phase = "downed" },
          { userId = 2, phase = "alive" },
        },
      },
      position = vec(0, 0, 0),
    })
    assert.are.equal(0, #run.rows)
    assert.are.equal(false, run.watch)
  end)

  it("test_driver_squad_ignores_party_not_in_party_state", function()
    local solo = run_driver("squad", { players = {}, position = vec(0, 0, 0), party = { state = "single" } })
    assert.are.equal(0, #solo.rows)
    assert.are.equal(false, solo.watch)

    local missing = run_driver("squad", { players = {}, position = vec(0, 0, 0), party = nil })
    assert.are.equal(0, #missing.rows)
    assert.are.equal(false, missing.watch)
  end)

  it("test_driver_squad_marks_downed_when_position_missing", function()
    local mate = new_player(2, 1, "downed")
    local run = run_driver("squad", {
      players = { mate },
      party = { state = "party", members = { { userId = 2, phase = "downed" } } },
      position = nil,
    })
    assert.are.equal(0, #run.rows, "拿不到自己坐标时不入列")
    assert.is_true(run.watch, "但濒死标记照样要置起来")
  end)

  it("test_driver_squad_skips_members_missing_from_player_list", function()
    local run = run_driver("squad", {
      players = {},
      party = { state = "party", members = { { userId = 99, phase = "downed" } } },
      position = vec(0, 0, 0),
    })
    assert.are.equal(0, #run.rows)
    assert.is_true(run.watch)
  end)

  it("test_driver_world_collects_downed_players_in_range", function()
    local me = new_player(1, 0, "downed")
    local mate = new_player(2, 1, "rescuing")
    local far = new_player(3, 200, "downed")
    local alive = new_player(4, 2, "alive")
    local run = run_driver("world", {
      players = { me, mate, far, alive },
      me = me,
      members = {},
      position = vec(0, 0, 0),
    })
    assert.are.equal(1, #run.rows, "自己、超距与非濒死都不入列")
    assert.are.equal(2, run.rows[1].userId)
    assert.is_true(run.watch)
  end)

  it("test_driver_world_tolerates_missing_hooks", function()
    local mate = new_player(2, 1, "downed")
    local run = run_driver("world", {
      players = { mate },
      no_membership = true,
      position = vec(0, 0, 0),
    })
    assert.are.equal(1, #run.rows, "没有小队查询钩子时按普通玩家处理")

    local none = run_driver("world", { no_players = true, no_local = true, position = vec(0, 0, 0) })
    assert.are.equal(0, #none.rows)
    assert.are.equal(false, none.watch)
  end)

  it("test_driver_refreshes_from_frame_subscription", function()
    local me = new_player(1, 0, "alive")
    local run = run_driver("world", { players = { me }, me = me, position = vec(0, 0, 0) })
    assert.are.equal(0, #run.rows)

    local subscribed
    run.scope.phases[DRIVER_NAME .. "WatchPhase"].fn({
      subscribe = function(_, signal, fn) subscribed = fn end,
    })
    assert.is_true(type(subscribed) == "function", "watch 相位要订阅帧回调")

    local mate = new_player(2, 1, "downed")
    run.ctx.store.party = { now = function() return nil end }
    run.shared.get_players = function() return { me, mate } end
    subscribed()
    assert.are.equal(1, #run.shared.rows.list)
    assert.are.equal(2, run.shared.rows.list[1].userId)
  end)

  -- 气泡：把 Controls.button / ViewUtil.create_anchor_scene_node 换成替身，抓出 on_click 直接点。
  local originals = { button = Controls.button, anchor = ViewUtil.create_anchor_scene_node, destroy = EngineRead.destroy_unit }
  local created, destroyed

  before_each(function()
    created, destroyed = {}, {}
    Controls.button = function(_, _, options)
      created[#created + 1] = options
      return { Node = "button" }
    end
    ViewUtil.create_anchor_scene_node = function() return { Node = "anchor" } end
    EngineRead.destroy_unit = function(node) destroyed[#destroyed + 1] = node end
  end)

  after_each(function()
    Controls.button = originals.button
    ViewUtil.create_anchor_scene_node = originals.anchor
    EngineRead.destroy_unit = originals.destroy
  end)

  local function run_bubble(ctx_of, signal)
    local shared = { rows = { now = function() return {} end } }
    local spec = RescueView.bubble_spec(shared, {
      key_prefix = "rescue:",
      scene_kind = "rescue",
      scene_prefix = "SceneNodeRescue_",
      button_prefix = "BtnRescue",
      log_tag = "[RescueViewTest]",
    })
    spec.mount({}, ctx_of, signal)
    return created[#created]
  end

  it("test_bubble_click_sends_interact_payload", function()
    local sent
    local row = { userId = 7 }
    local spec = run_bubble({
      services = {
        send_interact = function(payload) sent = payload end,
        next_seq = function() return 42 end,
      },
    }, { now = function() return row end })

    assert.are.equal("BtnRescue7", spec.name)
    assert.are.equal(GameCfg.Rescue.PromptText, spec.text)
    assert.is_true(type(spec.on_click) == "function")
    spec.on_click()
    assert.same({
      target = GameCfg.Rescue.Target,
      action = GameCfg.Rescue.Action,
      targetUserId = 7,
      seq = 42,
    }, sent)
  end)

  it("test_bubble_click_falls_back_to_row_when_signal_is_empty", function()
    local sent
    local current = { userId = 11 }
    local signal = { now = function() return current end }
    local spec = run_bubble({
      services = { send_interact = function(payload) sent = payload end, next_seq = function() return 1 end },
    }, signal)

    current = nil
    spec.on_click()
    assert.are.equal(11, sent.targetUserId, "条目暂时读不到时退回挂载时的目标")
  end)

  it("test_bubble_click_without_services_is_silent", function()
    local spec = run_bubble({}, { now = function() return { userId = 7 } end })
    spec.on_click()
    assert.are.equal(1, #created)
    assert.are.equal(0, #destroyed)
    assert.are.equal(0, #destroyed)
  end)

  it("test_bubble_click_without_sender_is_silent", function()
    local sent
    local spec = run_bubble({
      services = { next_seq = function() return 5 end, send_interact = nil },
    }, { now = function() return { userId = 8 } end })
    spec.on_click()
    assert.is_nil(sent)
    assert.are.equal(1, #created)
  end)

  it("test_bubble_click_without_seq_source_uses_seq_one", function()
    local sent
    local spec = run_bubble({
      services = { send_interact = function(payload) sent = payload end },
    }, { now = function() return { userId = 9 } end })
    spec.on_click()
    assert.are.equal(9, sent.targetUserId)
    assert.are.equal(1, sent.seq, "没有序号发放器时用 1")
  end)

  it("test_bubble_mount_destroys_scene_node_when_button_creation_fails", function()
    Controls.button = function() error("按钮创建失败") end
    local shared = { rows = { now = function() return {} end } }
    local spec = RescueView.bubble_spec(shared, {
      scene_kind = "rescue", scene_prefix = "SceneNodeRescue_", button_prefix = "BtnRescue",
      log_tag = "[RescueViewTest]", fail_label = "队友抢救按钮创建失败",
    })
    spec.mount({}, {}, { now = function() return { userId = 3 } end })
    assert.are.equal(1, #destroyed, "建按钮失败要销毁已创建的场景节点")
    assert.same({ Node = "anchor" }, destroyed[1])
    assert.are.equal(0, #created)
  end)
end)
