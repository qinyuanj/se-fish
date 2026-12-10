local GameCfg = require("common.rules.game_cfg")
local ZoneMarkers = require("common.rules.zone_markers")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local ClientWorld = require("tests.support.economy_client")
local Eui = require("tests.support.eui_double")

describe("抽奖机场景入口（#312 LotteryInteraction）", function()
  local env, options, anchorName, arbiter
  before_each(function()
    local baked = ZoneMarkers.resolve_baked(GameCfg)
    anchorName = GameCfg.Lottery.machine_anchors(baked)[1]
    local snap = { ready = true, Zones = baked.Zones, AnchorPositions = { [anchorName] = { x = 0, y = 5, z = 0 } } }
    arbiter = InteractPromptArbiter.new(nil, { snapshot = snap })
    options = {
      interaction = true,
      zone_snapshot = snap,
      ui_coord = { interact_arbiter = arbiter },
      anchors = { [anchorName] = { Name = anchorName, Position = { x = 0, y = 5, z = 0 } } },
      character = { Position = { x = 0, y = 0, z = 0 }, Size = { y = 2 } },
    }
    env = ClientWorld.new(options)
  end)
  after_each(function()
    if env then env:cleanup(); env = nil end
    arbiter = nil
  end)

  it("test_bubble_per_anchor_and_missing_anchor_is_skipped", function()
    assert.same(1, #env.sceneNodes)
    assert.is_not_nil(env:child("BtnLotteryEnter"))
    assert.is_not_nil(env:child("LabelLotteryEnterTheme"))
  end)

  it("test_bubble_shows_within_radius_and_hides_outside", function()
    local bubble, radius = env.sceneNodes[1], GameCfg.Lottery.Radius
    options.character.Position.x = radius + 1
    env:step(0)
    assert.is_false(bubble.Visible)
    options.character.Position.x = radius - 1
    env:step(0)
    assert.is_true(bubble.Visible)
    options.character.Position.y = 999
    env:step(0)
    assert.is_true(bubble.Visible)
  end)

  it("test_click_opens_screen_and_leaving_range_closes_it", function()
    env:step(0)
    assert.is_true(env.sceneNodes[1].Visible)
    assert.is_true(env:click("BtnLotteryEnter"))
    assert.same("lottery", env.store.active_modal:now())
    options.character.Position.x = 999
    env:step(0)
    assert.is_nil(env.store.active_modal:now())
  end)

  it("test_clear_destroys_bubble_nodes_and_does_not_accumulate", function()
    local bubble = env.sceneNodes[1]
    local button, label = env:child("BtnLotteryEnter"), env:child("LabelLotteryEnterTheme")
    env:cleanup()
    assert.is_true(button.Destroyed)
    assert.is_true(label.Destroyed)
    assert.is_true(bubble.Destroyed)
    assert.same(0, button.OnClicked:Count())
    env = nil
  end)

  it("test_restart_rebuilds_instead_of_stacking_bubbles", function()
    local first, firstButton = env.sceneNodes[1], env:child("BtnLotteryEnter")
    env:cleanup()
    env = ClientWorld.new(options)
    assert.is_true(first.Destroyed)
    assert.same(0, firstButton.OnClicked:Count())
    assert.same(1, #env.sceneNodes)
    assert.are_not.equal(first, env.sceneNodes[1])
  end)

end)

describe("抽奖机 3D 气泡流式懒挂载与清理（#488）", function()
  local env, options, loaded, z1_anchor, z2_anchor, z1_pos, z2_pos, arbiter

  local function active_nodes()
    local list = {}
    for _, node in ipairs(env.sceneNodes) do
      if not node.Destroyed then list[#list + 1] = node end
    end
    return list
  end

  local function active_node_for(anchor_name)
    for _, node in ipairs(env.sceneNodes) do
      if not node.Destroyed and node.Anchor and node.Anchor.Name == anchor_name then
        return node
      end
    end
    return nil
  end

  before_each(function()
    local baked = ZoneMarkers.resolve_baked(GameCfg)
    local anchors = GameCfg.Lottery.machine_anchors(baked)
    z1_anchor, z2_anchor = anchors[1], anchors[2]
    z1_pos = { x = 0, y = 5, z = 0 }
    z2_pos = { x = 400, y = 5, z = 0 }
    local snap = {
      ready = true,
      Zones = baked.Zones,
      AnchorPositions = { [z1_anchor] = z1_pos, [z2_anchor] = z2_pos },
    }
    loaded = { fishPond = true, shrimpPond = false }
    arbiter = InteractPromptArbiter.new(nil, { snapshot = snap })
    options = {
      interaction = true,
      zone_snapshot = snap,
      zone_loaded = function(zone_id) return loaded[zone_id] == true end,
      ui_coord = { interact_arbiter = arbiter },
      anchors = {
        [z1_anchor] = { Name = z1_anchor, Position = z1_pos },
        [z2_anchor] = { Name = z2_anchor, Position = z2_pos },
      },
      character = { Position = { x = 0, y = 0, z = 0 }, Size = { y = 2 } },
    }
    env = ClientWorld.new(options)
  end)

  after_each(function()
    if env then env:cleanup(); env = nil end
    arbiter = nil
  end)

  it("test_only_mounts_bubbles_for_initially_loaded_zones", function()
    assert.same(1, #env.sceneNodes)
    assert.same(1, #active_nodes())
    assert.is_not_nil(active_node_for(z1_anchor))
    assert.is_nil(active_node_for(z2_anchor))
  end)

  it("test_lazy_mounts_bubble_when_zone_loads_and_allows_interaction", function()
    -- 玩家移动到未加载的 02 虾池抽奖机旁，此时不应挂载该区气泡
    options.character.Position = { x = z2_pos.x, y = 0, z = z2_pos.z }
    env:step(0)
    assert.is_nil(active_node_for(z2_anchor))

    -- 玩家静止等待，02 虾池流式加载完成，时钟跨秒后自动懒挂载并立即可交互
    loaded.shrimpPond = true
    env:step(1)
    local z2_node = active_node_for(z2_anchor)
    assert.is_not_nil(z2_node)
    assert.is_true(z2_node.Visible)

    local z2_btn = z2_node:FindFirstChild("BtnLotteryEnter", true)
    assert.is_not_nil(z2_btn)
    assert.is_true(Eui.click(z2_btn))
    assert.same("lottery", env.store.active_modal:now())
  end)

  it("test_unloads_zone_bubble_closes_open_lottery_modal_and_stays_idempotent", function()
    local z1_node = active_node_for(z1_anchor)
    assert.is_not_nil(z1_node)

    -- 进入 02 虾池并打开抽奖机弹窗
    loaded.shrimpPond = true
    options.character.Position = { x = z2_pos.x, y = 0, z = z2_pos.z }
    env:step(1)
    local z2_node = active_node_for(z2_anchor)
    assert.is_not_nil(z2_node)
    local z2_btn = z2_node:FindFirstChild("BtnLotteryEnter", true)
    local z2_label = z2_node:FindFirstChild("LabelLotteryEnterTheme", true)
    assert.is_true(Eui.click(z2_btn))
    assert.same("lottery", env.store.active_modal:now())

    -- 02 虾池流出不在场：成对销毁 3D 节点、按钮与标签并断开信号，同时关闭抽奖机弹窗；01 鱼塘不受影响
    loaded.shrimpPond = false
    env:step(1)
    assert.is_true(z2_node.Destroyed)
    assert.is_true(z2_btn.Destroyed)
    assert.is_true(z2_label.Destroyed)
    assert.same(0, z2_btn.OnClicked:Count())
    assert.is_nil(env.store.active_modal:now())
    assert.is_nil(z1_node.Destroyed)
    assert.same(1, #active_nodes())

    -- 重复停留在不在场态幂等无报错
    env:step(1)
    assert.same(1, #active_nodes())

    -- 再次流入在场态且连续跳秒：只重建 1 个新气泡并可正常再次交互，不重复堆叠
    loaded.shrimpPond = true
    env:step(1)
    env:step(1)
    assert.same(2, #active_nodes())
    local z2_reloaded = active_node_for(z2_anchor)
    assert.is_not_nil(z2_reloaded)
    assert.are_not.equal(z2_node, z2_reloaded)
    assert.is_true(z2_reloaded.Visible)
    local z2_reloaded_btn = z2_reloaded:FindFirstChild("BtnLotteryEnter", true)
    assert.is_true(Eui.click(z2_reloaded_btn))
    assert.same("lottery", env.store.active_modal:now())
  end)

  it("test_dispose_cleans_up_bubbles_and_closes_open_lottery_modal", function()
    local z1_node = active_node_for(z1_anchor)
    assert.is_not_nil(z1_node)
    local z1_btn = z1_node:FindFirstChild("BtnLotteryEnter", true)
    local z1_label = z1_node:FindFirstChild("LabelLotteryEnterTheme", true)
    assert.is_true(z1_node.Visible)
    assert.is_true(Eui.click(z1_btn))
    assert.same("lottery", env.store.active_modal:now())

    env.view:dispose()
    env.view = nil
    assert.is_true(z1_node.Destroyed)
    assert.is_true(z1_btn.Destroyed)
    assert.is_true(z1_label.Destroyed)
    assert.same(0, z1_btn.OnClicked:Count())
    assert.is_nil(env.store.active_modal:now())
  end)

  it("test_reconnect_rebuilds_only_currently_loaded_zones_without_leaking", function()
    loaded.shrimpPond = true
    env:step(1)
    assert.same(2, #active_nodes())
    local old_z1 = active_node_for(z1_anchor)
    local old_z2 = active_node_for(z2_anchor)
    local old_z1_btn = old_z1:FindFirstChild("BtnLotteryEnter", true)
    local old_z2_btn = old_z2:FindFirstChild("BtnLotteryEnter", true)
    assert.is_true(Eui.click(old_z1_btn))
    assert.same("lottery", env.store.active_modal:now())

    loaded.fishPond = false
    loaded.shrimpPond = true
    env.writer:reset_session("reconnect")

    assert.is_true(old_z1.Destroyed)
    assert.is_true(old_z2.Destroyed)
    assert.same(0, old_z1_btn.OnClicked:Count())
    assert.same(0, old_z2_btn.OnClicked:Count())
    assert.is_nil(env.store.active_modal:now())
    assert.same(1, #active_nodes())
    assert.is_nil(active_node_for(z1_anchor))
    local new_z2 = active_node_for(z2_anchor)
    assert.is_not_nil(new_z2)
    assert.are_not.equal(old_z2, new_z2)
  end)
end)
