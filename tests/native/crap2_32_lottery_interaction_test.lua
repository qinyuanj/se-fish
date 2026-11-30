-- CRAP 清理 slice-32：client/views/lottery_interaction.lua 的 update 拆出来的分支补行为测试。
-- 覆盖：位置取值三条路径（投影位置 / 角色坐标 / 全缺）、平距与跨设施独占判定、
--      气泡显隐读写与写失败兜底、换台才动作、离开机器收起抽奖面板（含 close_modal 缺失）。

local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local LotteryInteraction = require("client.views.lottery_interaction")
local ZoneMarkers = require("common.zone_markers")
local Eui = require("tests.support.eui_double")

describe("抽奖机文字泡位置投影（CRAP slice-32）", function()
  local saved_positions, saved_ready, saved_vec3, view_env

  before_each(function()
    saved_positions, saved_ready = ZoneMarkers.anchor_positions, ZoneMarkers.ready
    saved_vec3 = rawget(_G, "Vector3")
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    ZoneMarkers.ready = true
    ZoneMarkers.anchor_positions = {
      Z1_Shop = { x = 0, y = 1, z = 0 },
      Z1_Lottery = { x = 10, y = 1, z = 0 },
    }
  end)

  after_each(function()
    if view_env then
      view_env.view:dispose()
      view_env = nil
    end
    ZoneMarkers.anchor_positions, ZoneMarkers.ready = saved_positions, saved_ready
    _G.Vector3 = saved_vec3
  end)

  --- 只挂抽奖交互的 HUD：角色来源与文字泡场景节点都可注入。
  local function new_view(opts)
    opts = opts or {}
    local store, writer = ClientStore.new({ initial_now = 1000 })
    local root = Eui.node({ Name = "UIRoot" })
    local nodes, closes = {}, {}
    local character = opts.character
    local services = {
      local_character = function() return character end,
      find_lottery_anchor = function(name)
        local pos = ZoneMarkers.anchor_position(name)
        return pos and { Name = name, Position = pos } or nil
      end,
      create_lottery_scene_node = function(_, anchor)
        local node
        if opts.make_scene_node then
          node = opts.make_scene_node(anchor)
        else
          node = Eui.node({ Name = "LotteryBubble_" .. anchor.Name, Visible = false })
        end
        nodes[anchor.Name] = node
        return node
      end,
      close_modal = function(id)
        closes[#closes + 1] = id
        writer:close_modal(id)
      end,
    }
    if opts.close_modal == false then services.close_modal = nil end
    local env = { store = store, writer = writer, root = root, nodes = nodes, closes = closes }
    env.set_character = function(value) character = value end
    env.view = RootView.mount(root, store, {
      hud = { LotteryInteraction.spec() },
      services = services,
      create_node = function(kind, props)
        return Eui.node({
          Kind = kind,
          Name = props and props.Name,
          Parent = props and props.Parent,
          Visible = props and props.Visible ~= false,
          Text = props and (props.Text or props.ButtonText) or "",
          TouchEnabled = kind == "EUIButton",
        })
      end,
    })
    view_env = env
    return env
  end

  local function player(x, interact_range)
    return {
      Position = { x = x, y = 1, z = 0 },
      GetAttribute = function(_, key) return key == "InteractRange" and interact_range or nil end,
    }
  end

  it("位置投影进圈才点亮气泡，走远再熄灭", function()
    local env = new_view()
    local bubble = env.nodes.Z1_Lottery
    assert.is_not_nil(bubble)
    assert.is_false(bubble.Visible)
    env.writer:update_spatial({ x = 9, y = 1, z = 0 }, player(9))
    assert.is_true(bubble.Visible)
    env.writer:update_spatial({ x = 100, y = 1, z = 0 }, player(100))
    assert.is_false(bubble.Visible)
  end)

  it("投影位置缺失时退回角色坐标", function()
    local env = new_view()
    env.writer:update_camera_target(player(9), nil)
    assert.is_true(env.nodes.Z1_Lottery.Visible)
  end)

  it("位置与角色都缺失时按远处处理", function()
    local env = new_view()
    env.writer:update_camera_target(nil, nil)
    assert.is_false(env.nodes.Z1_Lottery.Visible)
  end)

  it("圈内但被更近的设施抢占时不点亮", function()
    ZoneMarkers.anchor_positions.Z1_Shop = { x = 11.5, y = 1, z = 0 }
    local env = new_view()
    env.writer:update_spatial({ x = 11, y = 1, z = 0 }, player(11))
    assert.is_false(env.nodes.Z1_Lottery.Visible)
  end)

  it("同一台机器重复同步不重复动作，离开时收起抽奖面板", function()
    local env = new_view()
    env.writer:open_modal("lottery")
    env.writer:update_spatial({ x = 9, y = 1, z = 0 }, player(9))
    assert.equals("lottery", env.store.active_modal:now())
    assert.equals(0, #env.closes)
    env.writer:update_spatial({ x = 9.2, y = 1, z = 0 }, player(9.2))
    assert.equals(0, #env.closes)
    env.writer:update_spatial({ x = 100, y = 1, z = 0 }, player(100))
    assert.equals(1, #env.closes)
    assert.same("lottery", env.closes[1])
    assert.is_nil(env.store.active_modal:now())
  end)

  it("服务层没有 close_modal 时离开机器只保持现状", function()
    local env = new_view({ close_modal = false })
    env.writer:open_modal("lottery")
    env.writer:update_spatial({ x = 9, y = 1, z = 0 }, player(9))
    env.writer:update_spatial({ x = 200, y = 1, z = 0 }, player(200))
    assert.equals("lottery", env.store.active_modal:now())
  end)

  it("气泡显隐写失败只打日志，恢复后还能再次点亮", function()
    local real, fail = nil, { value = false }
    local env = new_view({
      make_scene_node = function(anchor)
        real = Eui.node({ Name = "LotteryBubble_" .. anchor.Name, Visible = false })
        return setmetatable({}, {
          __index = real,
          __newindex = function(_, key, value)
            if key == "Visible" and fail.value then error("boom") end
            real[key] = value
          end,
        })
      end,
    })
    assert.is_not_nil(real)
    assert.is_false(real.Visible)
    fail.value = true
    env.writer:update_spatial({ x = 9, y = 1, z = 0 }, player(9))
    assert.is_false(real.Visible)
    fail.value = false
    env.writer:update_spatial({ x = 100, y = 1, z = 0 }, player(100))
    assert.is_false(real.Visible)
    env.writer:update_spatial({ x = 9, y = 1, z = 0 }, player(9))
    assert.is_true(real.Visible)
  end)
end)
