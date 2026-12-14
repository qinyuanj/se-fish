-- #297-B3b2 客户端主 HUD 底部道具栏动态格位、拖拽换格与爆炸物长按手势 Spoke 视图黑盒契约测试。
-- 失败方式先列：
--   1. 动态槽数（2..8）未按 MainHudLayout 排版、扩容未保留旧格并增挂新格、缩容未销毁多余格或 EUIButton 误写 Color；
--   2. 点击选槽未发送 SelectSlot、选中态高亮错误、烤熟前缀/图标/数量渲染错误；
--   3. 拖拽跨格未按几何命中发送 MoveSlot，或短距离微动/拖回自身误发 MoveSlot；
--   4. 爆炸物槽点按未直投、长按期间未实时显示世界地面落点指示 ThrowLandingIndicator 或松手未按指示坐标直投、投掷后误发 SelectSlot；
--   5. backpack_open 展开未隐藏底部道具栏与取消长按落点指示；
--   6. 重连重置或根 UI 销毁后遗留槽位/落点指示节点，或 OnClicked/OnTouchBegan/OnTouchMoved/OnTouchEnded 连接未归零；
--   7. 爆炸物选点落点在宿主相机或物理服务缺失/抛错时冒泡中断，或把缺 Position、非有限数的命中点当落点投掷。

local spoke = require("common.packages.spoke.api")
local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")
local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local WeaponAim = require("client.host.weapon_aim")
local AttackView = require("client.views.attack")
local MainHudItemBarView = require("client.views.main_hud_item_bar")

local State = spoke.State
local ITEM_ROD = GameCfg.Items.Id.StarterRod
local ITEM_FISH = GameCfg.Items.Id.Tilapia
local ITEM_GRENADE = "item144" -- 爆炸物：手雷

local function slot1_pos(slot_count)
  return MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = slot_count or 3 }).ItemBarSlots[1]
end

describe("Spoke 主 HUD 底部道具栏视图（#297-B3b2）", function()
  Host.use_globals()

  local function mount_hud(opts)
    opts = opts or {}
    local resolution_fn = opts.get_resolution or function() return { x = 1920, y = opts.height or 1080 } end
    local hud_specs = {
      MainHudItemBarView.spec({
        get_resolution = resolution_fn,
        send_action = opts.send_action,
        on_throw = opts.on_throw,
        on_aim_begin = opts.on_aim_begin,
        resolve_aim_target = opts.resolve_aim_target,
        notify = opts.notify,
        backpack_open = opts.backpack_open,
      }),
    }
    for _, spec in ipairs(opts.extra_hud or {}) do hud_specs[#hud_specs + 1] = spec end
    return Host.mount({
      initial_now = 100,
      height = opts.height,
      get_resolution = resolution_fn,
      touch_default = false,
      services = {
        zone_loaded = opts.zone_loaded,
        zone_snapshot = opts.zone_snapshot,
        send_weapon = opts.send_weapon,
        aim_direction = opts.aim_direction,
      },
      hud = hud_specs,
    })
  end

  it("动态槽数 2..8 随 slotCount 扩容重排与缩容卸载，且严格遵守按钮无 Color 及高 ZOrder 文字", function()
    local env = mount_hud({ height = 1080 })
    local slot1, slot2 = env.nodes.ItemBarSlot1, env.nodes.ItemBarSlot2
    assert.is_not_nil(slot1)
    assert.is_not_nil(slot2)
    assert.is_nil(env.nodes.ItemBarSlot3)
    assert.is_nil(slot1.Color)
    assert.is_true(env.nodes.ItemBarIcon1.LocalZOrder > slot1.LocalZOrder)
    assert.is_true(env.nodes.ItemBarLabel1.LocalZOrder > env.nodes.ItemBarIcon1.LocalZOrder)
    assert.is_true(env.nodes.ItemBarAmount1.LocalZOrder > env.nodes.ItemBarIcon1.LocalZOrder)

    local cells2 = MainHudItemBarView.compute_slot_rects(MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 2 }), 2)
    Host.assert_at(slot1, cells2[1], "ItemBarSlot1(2)")
    Host.assert_at(slot2, cells2[2], "ItemBarSlot2(2)")

    -- 扩容到 5 格：复用前 2 格节点并重排，新增 3..5 格
    env:ingest("ItemBarState", { slotCount = 5, slots = {} })
    local cells5 = MainHudItemBarView.compute_slot_rects(MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 5 }), 5)
    assert.equals(slot1, env.nodes.ItemBarSlot1)
    assert.equals(slot2, env.nodes.ItemBarSlot2)
    Host.assert_at(slot1, cells5[1], "ItemBarSlot1(5)")
    Host.assert_at(env.nodes.ItemBarSlot5, cells5[5], "ItemBarSlot5(5)")
    assert.is_nil(env.nodes.ItemBarSlot6)

    -- 扩容到上限 8 格（超上限值钳制到 8）
    env:ingest("ItemBarState", { slotCount = 12, slots = {} })
    local cells8 = MainHudItemBarView.compute_slot_rects(MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 8 }), 8)
    Host.assert_at(env.nodes.ItemBarSlot8, cells8[8], "ItemBarSlot8(8)")
    assert.is_nil(env.nodes.ItemBarSlot9)

    -- 缩容回 3 格：4..8 格节点销毁且信号连接归零
    local slot8, icon8, label8, amount8 = env.nodes.ItemBarSlot8, env.nodes.ItemBarIcon8, env.nodes.ItemBarLabel8, env.nodes.ItemBarAmount8
    env:ingest("ItemBarState", { slotCount = 3, slots = {} })
    env:assert_cleaned({ slot8, icon8, label8, amount8 }, true, "缩容后")
    env:dispose()
  end)

  it("渲染物品图标、烤熟前缀、数量与选中态高亮，点击槽位发送 SelectSlot", function()
    local actions = {}
    local env = mount_hud({
      send_action = function(action, value) actions[#actions + 1] = { action = action, value = value } end,
    })
    local fish_def, rod_def = GameCfg.Items.Definitions[ITEM_FISH], GameCfg.Items.Definitions[ITEM_ROD]

    env:ingest("ItemBarState", {
      slotCount = 4, selectedSlot = 2,
      slots = {
        [1] = { itemId = ITEM_FISH, count = 3, cooked = GameCfg.Items.CookedPriceScale },
        [2] = { itemId = ITEM_ROD, count = 1 },
      },
    })

    -- 第 1 格：烤熟鱼（count > 1 显示 ×3 角标）
    assert.is_true(env.nodes.ItemBarIcon1.Visible)
    assert.equals(fish_def.Icon, env.nodes.ItemBarIcon1.Image)
    assert.equals(GameCfg.Grill.CookedPrefix .. fish_def.Name, env.nodes.ItemBarLabel1.Text)
    assert.is_true(env.nodes.ItemBarAmount1.Visible)
    assert.equals("×3", env.nodes.ItemBarAmount1.Text)
    assert.same(Tokens.COLOR.HUD_SLOT, env.nodes.ItemBarSlot1.ButtonNormalColor)

    -- 第 2 格：选中高亮（单件不显示数量角标）
    assert.is_true(env.nodes.ItemBarIcon2.Visible)
    assert.equals(rod_def.Name, env.nodes.ItemBarLabel2.Text)
    assert.is_false(env.nodes.ItemBarAmount2.Visible)
    assert.equals("", env.nodes.ItemBarAmount2.Text)
    assert.same(Tokens.COLOR.SELECTED, env.nodes.ItemBarSlot2.ButtonNormalColor)

    -- 第 3 格：空槽隐藏图标与文案
    assert.is_false(env.nodes.ItemBarIcon3.Visible)
    assert.is_false(env.nodes.ItemBarLabel3.Visible)
    assert.is_false(env.nodes.ItemBarAmount3.Visible)

    assert.is_true(Eui.click(env.nodes.ItemBarSlot1))
    assert.same({ { action = "SelectSlot", value = 1 } }, actions)
    env:dispose()
  end)

  it("拖拽跨格命中目标发送 MoveSlot，短距微动与拖回自身不误发", function()
    local actions = {}
    local env = mount_hud({
      send_action = function(action, value) actions[#actions + 1] = { action = action, value = value } end,
    })
    env:ingest("ItemBarState", { slotCount = 4, slots = { [1] = { itemId = ITEM_ROD, count = 1 } } })

    local cells = MainHudItemBarView.compute_slot_rects(MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 4 }), 4)
    local c1, c3 = cells[1], cells[3]

    -- 短距微动（< 10px）与拖回自身格内不触发 MoveSlot
    Host.drag(env.nodes.ItemBarSlot1, c1, { x = c1.x + 5, y = c1.y + 4 })
    Host.drag(env.nodes.ItemBarSlot1, { x = c1.x - 15, y = c1.y }, { x = c1.x + 15, y = c1.y })
    assert.equals(0, #actions)

    -- 从槽 1 拖到槽 3：发送 MoveSlot
    Host.drag(env.nodes.ItemBarSlot1, c1, c3)
    assert.same({ {
      action = "MoveSlot",
      value = { from = GameCfg.Items.ContainerId.ItemBar, index = 1, target = GameCfg.Items.ContainerId.ItemBar, slot = 3 },
    } }, actions)
    env:dispose()
  end)

  it("爆炸物长按投掷（#421）：点按直投；长按期间实时显示地面落点指示并钳制射程，松手按指示坐标直投且销毁零残留", function()
    local actions, throws = {}, {}
    local env = mount_hud({
      send_action = function(action, value) actions[#actions + 1] = { action = action, value = value } end,
      on_throw = function(slot, target) throws[#throws + 1] = { slot = slot, target = target } end,
      resolve_aim_target = function(pos) return { x = pos.x, y = 2, z = pos.y } end,
    })
    env:spatial({ x = 100, y = 2, z = 100 })
    env:ingest("ItemBarState", {
      slotCount = 3,
      slots = { [1] = { itemId = ITEM_GRENADE, count = 2 }, [2] = { itemId = ITEM_ROD, count = 1 } },
    })

    local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 3 })
    local c1, c2 = layout.ItemBarSlots[1], layout.ItemBarSlots[2]

    -- 1. 短按爆炸物槽（0.1s < LongPressSec）：直投且消费紧随的 OnClicked（不发 SelectSlot）
    Host.press_hold(env.nodes.ItemBarSlot1, c1, 0.1, env.writer)
    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = c1.x, y = c1.y } })
    assert.is_true(Eui.click(env.nodes.ItemBarSlot1))
    assert.same({ { slot = 1, target = nil } }, throws)
    assert.equals(0, #actions)
    assert.is_nil(env.nodes.ThrowLandingIndicator)

    -- 2. 长按爆炸物槽（0.5s >= LongPressSec）：按住期间立即挂载世界地面落点指示器
    Host.press_hold(env.nodes.ItemBarSlot1, c1, 0.5, env.writer)
    local indicator, ring, label, banner = env.nodes.ThrowLandingIndicator, env.nodes.ThrowLandingRing, env.nodes.ThrowLandingLabel, env.nodes.ThrowAimBanner
    assert.is_not_nil(indicator)
    assert.equals("EUISceneNode", indicator.Kind)
    assert.is_not_nil(ring)
    assert.is_not_nil(label)
    assert.is_not_nil(banner)
    assert.is_nil(env.nodes.ThrowAimOverlay)

    -- 拖动实时更新并钳制在 Throw.Range (20m) 圆周上
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 106, y = 108 } })
    assert.near(106, indicator.Position.x, 1e-6)
    assert.near(108, indicator.Position.z, 1e-6)

    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 130, y = 140 } })
    local range = GameCfg.Ability.Throw.Range
    assert.near(100 + range * 0.6, indicator.Position.x, 1e-6)
    assert.near(100 + range * 0.8, indicator.Position.z, 1e-6)

    -- 松手按当前锁定坐标直投，并销毁指示器与提示胶囊
    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = 130, y = 140 } })
    assert.is_true(Eui.click(env.nodes.ItemBarSlot1))
    assert.equals(0, #actions)
    assert.is_true(indicator.Destroyed and ring.Destroyed and label.Destroyed and banner.Destroyed)
    assert.equals(2, #throws)
    assert.equals(1, throws[2].slot)
    assert.near(100 + range * 0.6, throws[2].target.x, 1e-6)
    assert.near(2, throws[2].target.y, 1e-6)
    assert.near(100 + range * 0.8, throws[2].target.z, 1e-6)

    -- 3. 非爆炸物槽短按不触发投掷，正常发 SelectSlot
    Host.press_hold(env.nodes.ItemBarSlot2, c2, 0.1, env.writer)
    env.nodes.ItemBarSlot2.OnTouchEnded:Fire({ EndedPosition = { x = c2.x, y = c2.y } })
    assert.is_true(Eui.click(env.nodes.ItemBarSlot2))
    assert.equals(2, #throws)
    assert.same({ { action = "SelectSlot", value = 2 } }, actions)

    -- 4. 长按瞄准态触发 OnTouchCanceled：销毁指示器与胶囊、不误投、后续帧不复现
    Host.press_hold(env.nodes.ItemBarSlot1, { x = 104, y = 104 }, 0.5, env.writer)
    local cancel_ind, cancel_banner = env.nodes.ThrowLandingIndicator, env.nodes.ThrowAimBanner
    assert.is_not_nil(cancel_ind)
    assert.is_not_nil(cancel_banner)
    assert.is_nil(cancel_ind.Destroyed)
    env.nodes.ItemBarSlot1.OnTouchCanceled:Fire()
    assert.is_true(cancel_ind.Destroyed and cancel_banner.Destroyed)
    assert.equals(2, #throws, "触摸取消不得误发投掷")
    env:advance(0.5)
    assert.is_true(env.nodes.ThrowLandingIndicator == cancel_ind and cancel_ind.Destroyed)
    env:dispose()
  end)

  it("爆炸物落点解析：宿主相机或物理服务缺失/异常时回退无目标直投，射线命中才带落点", function()
    local good_ray = { Origin = { x = 0, y = 5, z = 0 }, Direction = { x = 0, y = 0, z = -1 } }
    local fixed_camera = { ScreenPointToRay = function() return good_ray end }
    local function host(camera, physics)
      return Host.mock_game_services({ CameraService = camera, PhysicsService = physics })
    end
    local cases = {
      { name = "game 缺失：没有相机服务可发射线", game = Host.NIL, expect = nil },
      { name = "相机服务缺失：ScreenPointToRay 不可用", game = host(nil, nil), expect = nil },
      { name = "ScreenPointToRay 抛错：射线构造失败不冒泡", game = host({ ScreenPointToRay = function() error("camera-down") end }, nil), expect = nil },
      { name = "射线缺 Origin：没有起点可探测", game = host({ ScreenPointToRay = function() return { Direction = { x = 0, y = 0, z = -1 } } end }, nil), expect = nil },
      { name = "物理服务缺失：射线无命中", game = host(fixed_camera, nil), expect = nil },
      { name = "命中点缺 Position：无落点可投", game = host(fixed_camera, { Raycast = function() return {} end }), expect = nil },
      { name = "命中点坐标非有限数：丢弃坏落点", game = host(fixed_camera, { Raycast = function() return { Position = { x = 0 / 0, y = 12, z = 360 } } end }), expect = nil },
      { name = "命中点有效：投掷携带命中坐标", game = host(fixed_camera, { Raycast = function() return { Position = { x = 640, y = 12, z = 360 } } end }), expect = { x = 640, y = 12, z = 360 } },
    }

    local observed, expected = {}, {}
    local c1 = slot1_pos(3)
    for _, case in ipairs(cases) do
      Host.with_globals({ game = case.game }, function()
        local throws = {}
        local env = mount_hud({ on_throw = function(slot, target) throws[#throws + 1] = { slot = slot, target = target } end })
        env:ingest("ItemBarState", { slotCount = 3, slots = { [1] = { itemId = ITEM_GRENADE, count = 1 } } })
        Host.press_hold(env.nodes.ItemBarSlot1, c1, 0.5, env.writer)
        assert.is_not_nil(env.nodes.ThrowLandingIndicator, case.name)
        env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 640, y = 360 } })
        env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = 640, y = 360 } })
        assert.equals(1, #throws, case.name)
        observed[#observed + 1] = { name = case.name, target = throws[1].target }
        expected[#expected + 1] = { name = case.name, target = case.expect }
        env:dispose()
      end)
    end
    assert.same(expected, observed)
  end)

  it("爆炸物坐标换算与长按一致性：EUI转物理像素(Y翻转)、depth=0、Raycast 200m缩放、LiveCamera未拖动与松手一致", function()
    local screen_calls, raycast_calls, vp_called = {}, {}, false
    local next_hit = { Position = { x = 100, y = 2, z = 112 } }
    local camera = {
      LiveCamera = { Position = { x = 100, y = 10, z = 100 }, Rotation = { GetForward = function() return { x = 0, y = -0.5, z = 0.8660254 } end } },
      WorldToScreenPoint = function(_, pt)
        assert.near(100, pt.x, 1e-4)
        assert.near(5, pt.y, 1e-4)
        assert.near(108.660254, pt.z, 1e-4)
        return { X = 672.5, Y = 504.5, Z = 10 }, true
      end,
      ScreenPointToRay = function(_, x, y, depth)
        screen_calls[#screen_calls + 1] = { x = x, y = y, depth = depth }
        return { Origin = { x = 100, y = 10, z = 100 }, Direction = { x = 0, y = -3, z = 4 } }
      end,
      ViewportPointToRay = function()
        vp_called = true
        return { Origin = { x = 0, y = 0, z = 0 }, Direction = { x = -1, y = 1, z = 0 } }
      end,
    }
    local physics = {
      Raycast = function(_, origin, dir, params)
        raycast_calls[#raycast_calls + 1] = { origin = origin, dir = dir, params = params }
        return next_hit
      end,
    }

    Host.with_globals({
      GameUI = { get_ui_root = function() return { Size = { X = 1920, Y = 1441 } } end },
      game = Host.mock_game_services({ CameraService = camera, PhysicsService = physics }),
    }, function()
      local throws = {}
      local env = mount_hud({ on_throw = function(slot, target) throws[#throws + 1] = { slot = slot, target = target } end })
      env:spatial({ x = 100, y = 2, z = 100 })
      env:ingest("ItemBarState", { slotCount = 3, slots = { [1] = { itemId = ITEM_GRENADE, count = 3 } } })
      local c1 = slot1_pos(3)

      -- 1. 长按不拖动：走 LiveCamera 正前射线、Raycast 200m 缩放，微偏松手按原指示器坐标投出
      Host.press_hold(env.nodes.ItemBarSlot1, c1, 0.5, env.writer)
      local ind1 = env.nodes.ThrowLandingIndicator
      assert.is_not_nil(ind1)
      assert.is_false(vp_called)
      assert.equals(0, #screen_calls)
      assert.is_true(#raycast_calls >= 1)
      local d1 = raycast_calls[#raycast_calls].dir
      assert.near(200, math.sqrt(d1.x * d1.x + d1.y * d1.y + d1.z * d1.z), 1e-4)
      assert.near(100, ind1.Position.x, 1e-6)
      assert.near(112, ind1.Position.z, 1e-6)

      next_hit = { Position = { x = 999, y = 2, z = 999 } }
      env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = c1.x + 2, y = c1.y + 1 } })
      assert.equals(0, #screen_calls)
      assert.same({ x = 100, y = 2, z = 112 }, throws[1].target)

      -- 2. 长按拖动：验证 EUI -> 物理像素换算与 Y 翻转、depth=0、Raycast 200m 缩放
      next_hit = { Position = { x = 105, y = 2, z = 110 } }
      Host.press_hold(env.nodes.ItemBarSlot1, c1, 0.5, env.writer)
      env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 960, y = 360.25 } })
      assert.equals(1, #screen_calls)
      assert.near(960 * (1345 / 1920), screen_calls[1].x, 1e-4)
      assert.near((1441 - 360.25) * (1009 / 1441), screen_calls[1].y, 1e-4)
      assert.equals(0, screen_calls[1].depth)
      local d2 = raycast_calls[#raycast_calls].dir
      assert.near(0, d2.x, 1e-6)
      assert.near(-120, d2.y, 1e-4)
      assert.near(160, d2.z, 1e-4)
      assert.near(105, env.nodes.ThrowLandingIndicator.Position.x, 1e-6)
      assert.near(110, env.nodes.ThrowLandingIndicator.Position.z, 1e-6)

      env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = 960, y = 360.25 } })
      assert.same({ x = 105, y = 2, z = 110 }, throws[2].target)
      env:dispose()
    end)
  end)

  it("backpack_open 展开时保留底部道具栏可见并取消长按落点指示；hud_visible=false 关屏时全隐藏", function()
    local backpack_open = State.new("Test.itembar_backpack_open", false)
    local env = mount_hud({ backpack_open = backpack_open })
    env:ingest("ItemBarState", { slotCount = 3, slots = { [1] = { itemId = ITEM_GRENADE, count = 1 } } })

    Host.press_hold(env.nodes.ItemBarSlot1, slot1_pos(3), 0.5, env.writer)
    local indicator = env.nodes.ThrowLandingIndicator
    assert.is_not_nil(indicator)

    -- 展开背包：取消落点指示器，同时保留底部道具栏可见可交互
    backpack_open:set(true)
    assert.is_true(indicator.Destroyed)
    for i = 1, 3 do
      assert.is_true(env.nodes["ItemBarSlot" .. i].Visible)
      assert.is_true(env.nodes["ItemBarSlot" .. i].TouchEnabled)
    end
    assert.is_true(env.nodes.ItemBarIcon1.Visible and env.nodes.ItemBarLabel1.Visible)
    assert.is_false(env.nodes.ItemBarAmount1.Visible)
    assert.is_false(env.nodes.ItemBarIcon2.Visible)

    -- 关屏（hud_visible=false）：底部道具栏全部隐藏并禁点
    env.writer:set_hud_visible(false)
    for i = 1, 3 do
      assert.is_false(env.nodes["ItemBarSlot" .. i].Visible)
      assert.is_false(env.nodes["ItemBarSlot" .. i].TouchEnabled)
      assert.is_false(env.nodes["ItemBarIcon" .. i].Visible)
      assert.is_false(env.nodes["ItemBarLabel" .. i].Visible)
      assert.is_false(env.nodes["ItemBarAmount" .. i].Visible)
    end

    -- 重新开屏：槽位恢复可见可点
    env.writer:set_hud_visible(true)
    backpack_open:set(false)
    assert.is_true(env.nodes.ItemBarSlot1.Visible and env.nodes.ItemBarSlot1.TouchEnabled)
    assert.is_true(env.nodes.ItemBarIcon1.Visible and env.nodes.ItemBarLabel1.Visible)
    assert.is_false(env.nodes.ItemBarAmount1.Visible)
    assert.is_true(env.nodes.ItemBarSlot2.Visible)
    assert.is_false(env.nodes.ItemBarIcon2.Visible)
    env:dispose()
  end)

  it("重连重置与根 UI 销毁后全部槽位、落点指示节点及信号连接归零", function()
    local env = mount_hud({})
    env:ingest("ItemBarState", { slotCount = 4, slots = { [1] = { itemId = ITEM_GRENADE, count = 2 } } })
    Host.press_hold(env.nodes.ItemBarSlot1, slot1_pos(4), 0.5, env.writer)
    assert.is_not_nil(env.nodes.ThrowLandingIndicator)

    local first_batch = env:snapshot_created()
    assert.is_true(#first_batch >= 17)

    -- 1. 重连重置：上一轮全部节点销毁且所有事件连接归零，新一轮以干净默认 2 格重建
    env.writer:reset_session("reconnect")
    env:assert_cleaned(first_batch, true, "重连后")
    assert.is_nil(env.nodes.ItemBarSlot1.Destroyed)
    assert.equals(1, env.nodes.ItemBarSlot1.OnClicked:Count())

    -- 2. 宿主根 UI 销毁：全部节点销毁且全部连接归零
    env.root_node:Destroy()
    env:assert_cleaned(env.created, true, "根 UI 销毁后")
  end)

  it("流式门控（#490）：当前钓鱼区未在场时长按爆炸物不创建 3D 落点指示器，拖动与松手流程无报错", function()
    local zones = { fishPond = { Boundary = { MinX = 80, MaxX = 120, MinZ = 80, MaxZ = 120 } } }
    local throws = {}
    local env = mount_hud({
      zone_loaded = function() return false end,
      zone_snapshot = { Zones = zones },
      on_throw = function(slot, target) throws[#throws + 1] = { slot = slot, target = target } end,
      resolve_aim_target = function(pos) return { x = pos.x, y = 2, z = pos.y } end,
    })
    env:spatial({ x = 100, y = 2, z = 100 }, zones)
    env:ingest("ItemBarState", { slotCount = 3, slots = { [1] = { itemId = ITEM_GRENADE, count = 2 } } })

    Host.press_hold(env.nodes.ItemBarSlot1, slot1_pos(3), 0.5, env.writer)
    assert.is_not_nil(env.nodes.ThrowAimBanner)
    assert.is_nil(env.nodes.ThrowLandingIndicator)
    assert.equals(0, #env.scene_nodes)

    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 106, y = 108 } })
    assert.is_nil(env.nodes.ThrowLandingIndicator)
    assert.equals(0, #env.scene_nodes)

    local banner = env.nodes.ThrowAimBanner
    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = 106, y = 108 } })
    assert.equals(1, #throws)
    assert.equals(1, throws[1].slot)
    assert.near(106, throws[1].target.x, 1e-6)
    assert.near(108, throws[1].target.z, 1e-6)
    assert.is_true(banner.Destroyed)
    env:dispose()
  end)

  it("流式门控（#490）：瞄准期间钓鱼区在场翻转与跨区拖入未在场钓鱼区实时挂载与卸载，松手与退场清理干净", function()
    local zones = {
      fishPond = { Boundary = { MinX = 80, MaxX = 120, MinZ = 80, MaxZ = 120 } },
      shrimpPond = { Boundary = { MinX = 121, MaxX = 160, MinZ = 80, MaxZ = 120 } },
    }
    local loaded = { fishPond = false, shrimpPond = false }
    local throws = {}
    local env = mount_hud({
      zone_loaded = function(zone_id) return loaded[zone_id] == true end,
      zone_snapshot = { Zones = zones },
      on_throw = function(slot, target) throws[#throws + 1] = { slot = slot, target = target } end,
      resolve_aim_target = function(pos) return { x = pos.x, y = 2, z = pos.y } end,
    })
    env:spatial({ x = 115, y = 2, z = 100 }, zones)
    env:ingest("ItemBarState", { slotCount = 3, slots = { [1] = { itemId = ITEM_GRENADE, count = 3 } } })

    local c1 = slot1_pos(3)
    Host.press_hold(env.nodes.ItemBarSlot1, c1, 0.5, env.writer)
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 116, y = 102 } })
    assert.is_nil(env.nodes.ThrowLandingIndicator)

    -- 1. 瞄准期间 fishPond 恢复在场并推时钟：立即懒挂载指示器
    loaded.fishPond = true
    env:advance(0.1)
    local ind1, ring1 = env.nodes.ThrowLandingIndicator, env.nodes.ThrowLandingRing
    assert.is_not_nil(ind1)
    assert.is_nil(ind1.Destroyed)
    assert.is_true(ind1.Visible)
    assert.near(116, ind1.Position.x, 1e-6)
    assert.near(2.15, ind1.Position.y, 1e-6)
    assert.near(102, ind1.Position.z, 1e-6)
    assert.is_not_nil(ring1)

    -- 2. 同区内拖动复用指示器；3. 拖入未在场 shrimpPond 立即卸载；4. 拖回 fishPond 重建
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 118, y = 104 } })
    assert.equals(ind1, env.nodes.ThrowLandingIndicator)
    assert.near(118, ind1.Position.x, 1e-6)
    assert.near(104, ind1.Position.z, 1e-6)

    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 125, y = 104 } })
    assert.is_true(ind1.Destroyed and ring1.Destroyed)

    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 117, y = 105 } })
    local ind2 = env.nodes.ThrowLandingIndicator
    assert.is_not_nil(ind2)
    assert.is_nil(ind2.Destroyed)
    assert.is_true(ind2.Visible)
    assert.near(117, ind2.Position.x, 1e-6)
    assert.near(105, ind2.Position.z, 1e-6)

    -- 5. 瞄准期间卸载立即销毁；6. 恢复在场并松手投掷销毁
    loaded.fishPond = false
    env:advance(0.1)
    assert.is_true(ind2.Destroyed)

    loaded.fishPond = true
    env:advance(0.1)
    local ind3, banner = env.nodes.ThrowLandingIndicator, env.nodes.ThrowAimBanner
    assert.is_not_nil(ind3)
    assert.is_nil(ind3.Destroyed)

    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = 117, y = 105 } })
    assert.is_true(ind3.Destroyed and banner.Destroyed)
    assert.equals(1, #throws)
    assert.near(117, throws[1].target.x, 1e-6)
    assert.near(105, throws[1].target.z, 1e-6)

    -- 7. 再次长按在场后根 UI 销毁：全部节点销毁且连接归零
    Host.press_hold(env.nodes.ItemBarSlot1, c1, 0.5, env.writer)
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 116, y = 100 } })
    assert.is_nil(env.nodes.ThrowLandingIndicator.Destroyed)
    env.root_node:Destroy()
    env:assert_cleaned(env.created, true, "退场销毁后")
  end)

  it("流式门控（#490）：启用 zone_loaded 且无有效落点时不以 (0, 0.15, 0) 伪坐标强建指示器，拿到真实落点后再挂载", function()
    local next_target = nil
    local env = mount_hud({
      zone_loaded = function() return true end,
      resolve_aim_target = function() return next_target end,
    })
    env:ingest("ItemBarState", { slotCount = 3, slots = { [1] = { itemId = ITEM_GRENADE, count = 2 } } })

    Host.press_hold(env.nodes.ItemBarSlot1, slot1_pos(3), 0.5, env.writer)
    assert.is_not_nil(env.nodes.ThrowAimBanner)
    assert.is_nil(env.nodes.ThrowLandingIndicator)
    assert.equals(0, #env.scene_nodes)

    next_target = { x = 108, y = 2, z = 112 }
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 640, y = 360 } })
    local ind = env.nodes.ThrowLandingIndicator
    assert.is_not_nil(ind)
    assert.equals(1, #env.scene_nodes)
    assert.near(108, ind.Position.x, 1e-6)
    assert.near(2.15, ind.Position.y, 1e-6)
    assert.near(112, ind.Position.z, 1e-6)

    next_target = nil
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 645, y = 360 } })
    assert.is_true(ind.Destroyed)
    env:dispose()
  end)

  it("流式门控（#490）：钓鱼区未在场且射线无命中时，快捷投掷、长按回退与枪械攻击保留安全回退且不锁死按钮", function()
    local zones = { fishPond = { Boundary = { MinX = 80, MaxX = 120, MinZ = 80, MaxZ = 120 } } }
    local live_cam = { Position = { x = 100, y = 10, z = 100 }, Rotation = { GetForward = function() return { x = 0, y = -0.5, z = 0.8660254 } end } }
    local character = { Position = { x = 100, y = 2, z = 100 } }

    Host.with_globals({
      game = Host.mock_game_services({
        CameraService = { LiveCamera = live_cam },
        PhysicsService = { Raycast = function() return nil end },
        Players = { LocalPlayer = { Character = character } },
      }),
    }, function()
      local weapon_calls = {}
      local env = mount_hud({
        zone_loaded = function() return false end,
        zone_snapshot = { Zones = zones },
        send_weapon = function(payload) weapon_calls[#weapon_calls + 1] = payload end,
        aim_direction = function() return WeaponAim:attack_payload().aim end,
        extra_hud = { AttackView.spec() },
      })
      env:spatial({ x = 100, y = 2, z = 100 }, zones)
      env:ingest("ItemBarState", {
        slotCount = 3, selectedWeapon = "item137", weapons = { item137 = 1 },
        slots = { [1] = { itemId = ITEM_GRENADE, count = 2 } },
      })

      local c1 = slot1_pos(3)
      -- 1. 快捷投掷：不被锁死，直投且不建 3D 指示器
      Host.press_hold(env.nodes.ItemBarSlot1, c1, 0.1, env.writer)
      env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = c1.x, y = c1.y } })
      assert.equals(1, #weapon_calls)
      assert.same({ action = "throw", slot = 1 }, { action = weapon_calls[1].action, slot = weapon_calls[1].slot })
      assert.is_nil(weapon_calls[1].target)
      assert.is_nil(env.nodes.ThrowLandingIndicator)

      -- 2. 长按爆炸物槽：不建 3D 指示器，松手走水平面射线安全回退
      Host.press_hold(env.nodes.ItemBarSlot1, c1, 0.5, env.writer)
      assert.is_nil(env.nodes.ThrowLandingIndicator)
      env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = c1.x, y = c1.y } })
      assert.equals(2, #weapon_calls)
      assert.equals("throw", weapon_calls[2].action)
      assert.near(100, weapon_calls[2].target.x, 1e-4)
      assert.near(2, weapon_calls[2].target.y, 1e-4)
      assert.is_true(weapon_calls[2].target.z > 100)

      -- 3. 枪械攻击键：未加载且无命中时保持可交互并携带单位回退 aim
      assert.is_true(env.nodes.BtnAttack.TouchEnabled)
      assert.is_true(Eui.click(env.nodes.BtnAttack))
      assert.equals(3, #weapon_calls)
      assert.equals("attack", weapon_calls[3].action)
      local aim = weapon_calls[3].aim
      assert.near(1, math.sqrt(aim.x * aim.x + aim.y * aim.y + aim.z * aim.z), 1e-4)
      assert.is_true(aim.z > 0)
      env:dispose()
    end)
  end)
end)
