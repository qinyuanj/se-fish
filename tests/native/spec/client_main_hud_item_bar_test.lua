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
local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local ClientStore = require("client.store.client_store")
local WeaponAim = require("client.host.weapon_aim")
local RootView = require("client.views.root")
local AttackView = require("client.views.attack")
local MainHudItemBarView = require("client.views.main_hud_item_bar")

local State = spoke.State

local ITEM_ROD = GameCfg.Items.Id.StarterRod
local ITEM_FISH = GameCfg.Items.Id.Tilapia
local ITEM_GRENADE = "item144" -- 爆炸物：手雷

local function assert_at(node, rect, label)
  assert.is_not_nil(node, label)
  assert.same({ x = rect.x, y = rect.y }, { x = node.Position.x, y = node.Position.y }, label)
  assert.same({ x = rect.w, y = rect.h }, { x = node.Size.x, y = node.Size.y }, label)
end

describe("Spoke 主 HUD 底部道具栏视图（#297-B3b2）", function()
  local saved_globals

  before_each(function()
    saved_globals = {
      Vector2 = rawget(_G, "Vector2"),
      Color = rawget(_G, "Color"),
    }
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
  end)

  after_each(function()
    _G.Vector2 = saved_globals.Vector2
    _G.Color = saved_globals.Color
  end)

  local function mount_hud(opts)
    opts = opts or {}
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root_node = Eui.node({ Name = "UIRoot" })
    local nodes = {}
    local created = {}

    local function create_node(kind, props)
      local node = Eui.node({
        Name = props.Name,
        Kind = kind,
        Parent = props.Parent,
        Visible = props.Visible,
        Text = props.Text,
        TouchEnabled = props.TouchEnabled,
      })
      node.OnTouchBegan = Eui.Signal()
      node.OnTouchMoved = Eui.Signal()
      node.OnTouchEnded = Eui.Signal()
      node.OnTouchCanceled = Eui.Signal()
      for k, v in pairs(props) do
        if k ~= "Parent" and k ~= "Name" then
          node[k] = v
        end
      end
      nodes[node.Name] = node
      created[#created + 1] = node
      return node
    end

    local scene_nodes = {}
    local services = {
      zone_loaded = opts.zone_loaded,
      zone_snapshot = opts.zone_snapshot,
      create_scene_node_at = function(position, name)
        local node = Eui.node({
          Name = name,
          Kind = "EUISceneNode",
          Position = position,
          Visible = true,
        })
        node.OnTouchBegan = Eui.Signal()
        node.OnTouchMoved = Eui.Signal()
        node.OnTouchEnded = Eui.Signal()
        node.OnTouchCanceled = Eui.Signal()
        nodes[name] = node
        scene_nodes[#scene_nodes + 1] = node
        created[#created + 1] = node
        return node
      end,
    }

    local resolution_fn = opts.get_resolution or function()
      return { x = 1920, y = opts.height or 1080 }
    end
    services.get_device_resolution = resolution_fn
    services.send_weapon = opts.send_weapon
    services.aim_direction = opts.aim_direction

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
    for _, spec in ipairs(opts.extra_hud or {}) do
      hud_specs[#hud_specs + 1] = spec
    end

    local view = RootView.mount(root_node, store, {
      create_node = create_node,
      services = services,
      hud = hud_specs,
    })
    assert.is_nil(view.root.fault)
    return {
      store = store,
      writer = writer,
      root_node = root_node,
      view = view,
      nodes = nodes,
      scene_nodes = scene_nodes,
      created = created,
    }
  end

  it("动态槽数 2..8 随 slotCount 扩容重排与缩容卸载，且严格遵守按钮无 Color 及高 ZOrder 文字", function()
    local env = mount_hud({ height = 1080 })

    -- 初始默认 2 格
    local slot1 = env.nodes.ItemBarSlot1
    local slot2 = env.nodes.ItemBarSlot2
    assert.is_not_nil(slot1)
    assert.is_not_nil(slot2)
    assert.is_nil(env.nodes.ItemBarSlot3)
    assert.is_nil(slot1.Color)
    assert.is_true(env.nodes.ItemBarIcon1.LocalZOrder > slot1.LocalZOrder)
    assert.is_true(env.nodes.ItemBarLabel1.LocalZOrder > env.nodes.ItemBarIcon1.LocalZOrder)
    assert.is_true(env.nodes.ItemBarAmount1.LocalZOrder > env.nodes.ItemBarIcon1.LocalZOrder)

    local layout2 = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 2 })
    local cells2 = MainHudItemBarView.compute_slot_rects(layout2, 2)
    assert_at(slot1, cells2[1], "ItemBarSlot1(2)")
    assert_at(slot2, cells2[2], "ItemBarSlot2(2)")

    -- 扩容到 5 格：复用前 2 格节点并重排，新增 3..5 格
    env.writer:ingest_event("ItemBarState", {
      slotCount = 5,
      slots = {},
    })
    local layout5 = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 5 })
    local cells5 = MainHudItemBarView.compute_slot_rects(layout5, 5)
    assert.equals(slot1, env.nodes.ItemBarSlot1)
    assert.equals(slot2, env.nodes.ItemBarSlot2)
    assert_at(slot1, cells5[1], "ItemBarSlot1(5)")
    assert_at(env.nodes.ItemBarSlot5, cells5[5], "ItemBarSlot5(5)")
    assert.is_nil(env.nodes.ItemBarSlot6)

    -- 扩容到上限 8 格（超上限值钳制到 8）
    env.writer:ingest_event("ItemBarState", {
      slotCount = 12,
      slots = {},
    })
    local layout8 = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 8 })
    local cells8 = MainHudItemBarView.compute_slot_rects(layout8, 8)
    assert_at(env.nodes.ItemBarSlot8, cells8[8], "ItemBarSlot8(8)")
    assert.is_nil(env.nodes.ItemBarSlot9)

    -- 缩容回 3 格：4..8 格节点销毁且信号连接归零
    local slot8 = env.nodes.ItemBarSlot8
    local icon8 = env.nodes.ItemBarIcon8
    local label8 = env.nodes.ItemBarLabel8
    local amount8 = env.nodes.ItemBarAmount8
    env.writer:ingest_event("ItemBarState", {
      slotCount = 3,
      slots = {},
    })
    assert.is_true(slot8.Destroyed)
    assert.is_true(icon8.Destroyed)
    assert.is_true(label8.Destroyed)
    assert.is_true(amount8.Destroyed)
    assert.equals(0, slot8.OnClicked:Count())
    assert.equals(0, slot8.OnTouchBegan:Count())
    assert.equals(0, slot8.OnTouchEnded:Count())

    env.view:dispose()
  end)

  it("渲染物品图标、烤熟前缀、数量与选中态高亮，点击槽位发送 SelectSlot", function()
    local actions = {}
    local env = mount_hud({
      height = 1080,
      send_action = function(action, value)
        actions[#actions + 1] = { action = action, value = value }
      end,
    })

    local fish_def = GameCfg.Items.Definitions[ITEM_FISH]
    local rod_def = GameCfg.Items.Definitions[ITEM_ROD]

    env.writer:ingest_event("ItemBarState", {
      slotCount = 4,
      selectedSlot = 2,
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

    -- 点击第 1 格发送 SelectSlot
    assert.is_true(Eui.click(env.nodes.ItemBarSlot1))
    assert.equals(1, #actions)
    assert.same({ action = "SelectSlot", value = 1 }, actions[1])

    env.view:dispose()
  end)

  it("拖拽跨格命中目标发送 MoveSlot，短距微动与拖回自身不误发", function()
    local actions = {}
    local env = mount_hud({
      height = 1080,
      send_action = function(action, value)
        actions[#actions + 1] = { action = action, value = value }
      end,
    })

    env.writer:ingest_event("ItemBarState", {
      slotCount = 4,
      slots = {
        [1] = { itemId = ITEM_ROD, count = 1 },
      },
    })

    local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 4 })
    local cells = MainHudItemBarView.compute_slot_rects(layout, 4)
    local c1, c3 = cells[1], cells[3]

    -- 短距微动（< 10px）：不触发 MoveSlot
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = c1.x + 5, y = c1.y + 4 } })
    assert.equals(0, #actions)

    -- 拖回自身格内（移动 >= 10px 但仍在槽 1 范围内）：不触发 MoveSlot
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x - 15, y = c1.y } })
    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = c1.x + 15, y = c1.y } })
    assert.equals(0, #actions)

    -- 从槽 1 拖到槽 3：发送 MoveSlot
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = c3.x, y = c3.y } })
    assert.equals(1, #actions)
    assert.same({
      action = "MoveSlot",
      value = {
        from = GameCfg.Items.ContainerId.ItemBar,
        index = 1,
        target = GameCfg.Items.ContainerId.ItemBar,
        slot = 3,
      },
    }, actions[1])

    env.view:dispose()
  end)

  it("爆炸物长按投掷（#421）：点按直投；长按期间实时显示地面落点指示并钳制射程，松手按指示坐标直投且销毁零残留", function()
    local actions = {}
    local throws = {}
    local notices = {}
    local env = mount_hud({
      height = 1080,
      send_action = function(action, value)
        actions[#actions + 1] = { action = action, value = value }
      end,
      on_throw = function(slot, target)
        throws[#throws + 1] = { slot = slot, target = target }
      end,
      resolve_aim_target = function(pos)
        return { x = pos.x, y = 2, z = pos.y }
      end,
      notify = function(msg)
        notices[#notices + 1] = msg
      end,
    })

    env.writer:update_spatial({ x = 100, y = 2, z = 100 }, {})
    env.writer:ingest_event("ItemBarState", {
      slotCount = 3,
      slots = {
        [1] = { itemId = ITEM_GRENADE, count = 2 },
        [2] = { itemId = ITEM_ROD, count = 1 },
      },
    })

    local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 3 })
    local c1 = layout.ItemBarSlots[1]

    -- 1. 短按爆炸物槽（0.1s < LongPressSec）：直投且消费紧随的 OnClicked（不发 SelectSlot）
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
    env.writer:advance_clock(0.1)
    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = c1.x, y = c1.y } })
    assert.is_true(Eui.click(env.nodes.ItemBarSlot1))
    assert.equals(1, #throws)
    assert.same({ slot = 1, target = nil }, throws[1])
    assert.equals(0, #actions)
    assert.is_nil(env.nodes.ThrowLandingIndicator)

    -- 2. 长按爆炸物槽（0.5s >= LongPressSec）：按住期间立即挂载世界地面落点指示器，不需等松手
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
    env.writer:advance_clock(0.5)

    local indicator = env.nodes.ThrowLandingIndicator
    local ring = env.nodes.ThrowLandingRing
    local label = env.nodes.ThrowLandingLabel
    local banner = env.nodes.ThrowAimBanner
    assert.is_not_nil(indicator)
    assert.equals("EUISceneNode", indicator.Kind)
    assert.is_not_nil(ring)
    assert.is_not_nil(label)
    assert.is_not_nil(banner)
    assert.is_nil(env.nodes.ThrowAimOverlay)

    -- 开始拖动后按手指射线实时更新落点指示器
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 106, y = 108 } })
    assert.near(106, indicator.Position.x, 1e-6)
    assert.near(108, indicator.Position.z, 1e-6)

    -- 按住拖动超过最大射程（距角色 50m > 20m）：指示器实时钳制在 Throw.Range (20m) 圆周上
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 130, y = 140 } })
    local range = GameCfg.Ability.Throw.Range
    assert.near(100 + range * 0.6, indicator.Position.x, 1e-6)
    assert.near(100 + range * 0.8, indicator.Position.z, 1e-6)

    -- 松开手指直接按当前指示器锁定坐标投出，并同步销毁指示器与提示胶囊（不要求二次点击屏幕）
    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = 130, y = 140 } })
    assert.is_true(Eui.click(env.nodes.ItemBarSlot1))
    assert.equals(0, #actions)
    assert.is_true(indicator.Destroyed)
    assert.is_true(ring.Destroyed)
    assert.is_true(label.Destroyed)
    assert.is_true(banner.Destroyed)
    assert.equals(2, #throws)
    assert.equals(1, throws[2].slot)
    assert.near(100 + range * 0.6, throws[2].target.x, 1e-6)
    assert.near(2, throws[2].target.y, 1e-6)
    assert.near(100 + range * 0.8, throws[2].target.z, 1e-6)

    -- 3. 非爆炸物槽短按不触发投掷，正常发 SelectSlot
    local c2 = layout.ItemBarSlots[2]
    env.nodes.ItemBarSlot2.OnTouchBegan:Fire({ BeganPosition = { x = c2.x, y = c2.y } })
    env.writer:advance_clock(0.1)
    env.nodes.ItemBarSlot2.OnTouchEnded:Fire({ EndedPosition = { x = c2.x, y = c2.y } })
    assert.is_true(Eui.click(env.nodes.ItemBarSlot2))
    assert.equals(2, #throws)
    assert.equals(1, #actions)
    assert.same({ action = "SelectSlot", value = 2 }, actions[1])

    -- 4. 长按进入爆炸物瞄准态后触发 OnTouchCanceled：销毁落点指示器与顶部胶囊、不误投、后续帧不复现
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = 104, y = 104 } })
    env.writer:advance_clock(0.5)
    local cancel_ind = env.nodes.ThrowLandingIndicator
    local cancel_banner = env.nodes.ThrowAimBanner
    assert.is_not_nil(cancel_ind)
    assert.is_not_nil(cancel_banner)
    assert.is_nil(cancel_ind.Destroyed)
    env.nodes.ItemBarSlot1.OnTouchCanceled:Fire()
    assert.is_true(cancel_ind.Destroyed)
    assert.is_true(cancel_banner.Destroyed)
    assert.equals(2, #throws, "触摸取消不得误发投掷")
    env.writer:advance_clock(0.5)
    assert.is_true(env.nodes.ThrowLandingIndicator == cancel_ind and cancel_ind.Destroyed)

    env.view:dispose()
  end)

  it("爆炸物落点解析：宿主相机或物理服务缺失/异常时回退无目标直投，射线命中才带落点", function()
    local saved_game = rawget(_G, "game")
    local ok, err = pcall(function()
      local good_ray = { Origin = { x = 0, y = 5, z = 0 }, Direction = { x = 0, y = 0, z = -1 } }
      local fixed_camera = { ScreenPointToRay = function() return good_ray end }
      local function host(camera, physics)
        return {
          GetService = function(_, service)
            if service == "CameraService" then return camera end
            if service == "PhysicsService" then return physics end
            return nil
          end,
        }
      end
      local cases = {
        { name = "game 缺失：没有相机服务可发射线", game = nil, expect = nil },
        { name = "相机服务缺失：ScreenPointToRay 不可用", game = host(nil, nil), expect = nil },
        {
          name = "ScreenPointToRay 抛错：射线构造失败不冒泡",
          game = host({ ScreenPointToRay = function() error("camera-down") end }, nil),
          expect = nil,
        },
        {
          name = "射线缺 Origin：没有起点可探测",
          game = host({ ScreenPointToRay = function() return { Direction = { x = 0, y = 0, z = -1 } } end }, nil),
          expect = nil,
        },
        { name = "物理服务缺失：射线无命中", game = host(fixed_camera, nil), expect = nil },
        {
          name = "命中点缺 Position：无落点可投",
          game = host(fixed_camera, { Raycast = function() return {} end }),
          expect = nil,
        },
        {
          name = "命中点坐标非有限数：丢弃坏落点",
          game = host(fixed_camera, { Raycast = function() return { Position = { x = 0 / 0, y = 12, z = 360 } } end }),
          expect = nil,
        },
        {
          name = "命中点有效：投掷携带命中坐标",
          game = host(fixed_camera, { Raycast = function() return { Position = { x = 640, y = 12, z = 360 } } end }),
          expect = { x = 640, y = 12, z = 360 },
        },
      }

      local observed, expected = {}, {}
      for _, case in ipairs(cases) do
        _G.game = case.game
        local throws = {}
        local env = mount_hud({
          height = 1080,
          on_throw = function(slot, target) throws[#throws + 1] = { slot = slot, target = target } end,
        })
        env.writer:ingest_event("ItemBarState", {
          slotCount = 3,
          slots = { [1] = { itemId = ITEM_GRENADE, count = 1 } },
        })
        local c1 = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 3 }).ItemBarSlots[1]
        -- 长按进入落点指示态后拖动并松手直投，走默认落点解析
        env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
        env.writer:advance_clock(0.5)
        assert.is_not_nil(env.nodes.ThrowLandingIndicator, case.name)
        env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 640, y = 360 } })
        env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = 640, y = 360 } })

        assert.equals(1, #throws, case.name)
        observed[#observed + 1] = { name = case.name, target = throws[1].target }
        expected[#expected + 1] = { name = case.name, target = case.expect }
        env.view:dispose()
      end
      assert.same(expected, observed)
    end)

    _G.game = saved_game
    if not ok then
      error(err, 0)
    end
  end)

  it("爆炸物坐标换算与长按一致性：EUI转物理像素(Y翻转)、depth=0、Raycast 200m缩放、LiveCamera未拖动与松手一致", function()
    local saved_game = rawget(_G, "game")
    local saved_game_ui = rawget(_G, "GameUI")
    local ok, err = pcall(function()
      local screen_calls, raycast_calls = {}, {}
      local vp_called = false
      local live_cam = {
        Position = { x = 100, y = 10, z = 100 },
        Rotation = { GetForward = function() return { x = 0, y = -0.5, z = 0.8660254 } end },
      }
      local camera = {
        LiveCamera = live_cam,
        WorldToScreenPoint = function(_, pt)
          -- 验证探测点为 live.Position + forward * 10，返回物理视口中心 (672.5, 504.5) => 1345x1009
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
      local next_hit = { Position = { x = 100, y = 2, z = 112 } }
      local physics = {
        Raycast = function(_, origin, dir, params)
          raycast_calls[#raycast_calls + 1] = { origin = origin, dir = dir, params = params }
          return next_hit
        end,
      }
      _G.GameUI = { get_ui_root = function() return { Size = { X = 1920, Y = 1441 } } end }
      _G.game = {
        GetService = function(_, service)
          if service == "CameraService" then return camera end
          if service == "PhysicsService" then return physics end
          return nil
        end,
      }

      local throws = {}
      local env = mount_hud({
        height = 1080,
        on_throw = function(slot, target) throws[#throws + 1] = { slot = slot, target = target } end,
      })
      env.writer:update_spatial({ x = 100, y = 2, z = 100 }, {})
      env.writer:ingest_event("ItemBarState", {
        slotCount = 3,
        slots = { [1] = { itemId = ITEM_GRENADE, count = 3 } },
      })
      local c1 = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 3 }).ItemBarSlots[1]

      -- 1. 长按底部槽位不拖动：走 LiveCamera 正前射线（不调 ScreenPointToRay 也不调 ViewportPointToRay），
      --    Raycast 收到长度 200 的缩放向量；松手即便微偏仍在按钮上也投向指示器原落点
      env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
      env.writer:advance_clock(0.5)
      local ind1 = env.nodes.ThrowLandingIndicator
      assert.is_not_nil(ind1)
      assert.is_false(vp_called)
      assert.equals(0, #screen_calls)
      assert.is_true(#raycast_calls >= 1)
      local d1 = raycast_calls[#raycast_calls].dir
      assert.near(200, math.sqrt(d1.x * d1.x + d1.y * d1.y + d1.z * d1.z), 1e-4)
      assert.near(100, ind1.Position.x, 1e-6)
      assert.near(112, ind1.Position.z, 1e-6)

      -- 故意切掉 next_hit 后微偏松手：因为从未拖动，不重新用底部槽位 EndedPosition 射射线，直接按指示器坐标投出
      next_hit = { Position = { x = 999, y = 2, z = 999 } }
      env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = c1.x + 2, y = c1.y + 1 } })
      assert.equals(0, #screen_calls)
      assert.equals(1, #throws)
      assert.same({ x = 100, y = 2, z = 112 }, throws[1].target)

      -- 2. 长按后拖动到 EUI 屏幕坐标 (960, 360.25)：验证 EUI -> 物理像素换算与 Y 轴翻转、depth=0、Raycast 200m 缩放
      next_hit = { Position = { x = 105, y = 2, z = 110 } }
      env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
      env.writer:advance_clock(0.5)
      env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 960, y = 360.25 } })
      assert.equals(1, #screen_calls)
      assert.near(960 * (1345 / 1920), screen_calls[1].x, 1e-4)
      assert.near((1441 - 360.25) * (1009 / 1441), screen_calls[1].y, 1e-4)
      assert.equals(0, screen_calls[1].depth)
      local d2 = raycast_calls[#raycast_calls].dir
      assert.near(0, d2.x, 1e-6)
      assert.near(-120, d2.y, 1e-4)
      assert.near(160, d2.z, 1e-4)
      local ind2 = env.nodes.ThrowLandingIndicator
      assert.near(105, ind2.Position.x, 1e-6)
      assert.near(110, ind2.Position.z, 1e-6)

      env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = 960, y = 360.25 } })
      assert.equals(2, #throws)
      assert.same({ x = 105, y = 2, z = 110 }, throws[2].target)

      env.view:dispose()
    end)

    _G.game = saved_game
    _G.GameUI = saved_game_ui
    if not ok then
      error(err, 0)
    end
  end)

  it("backpack_open 展开时保留底部道具栏可见并取消长按落点指示；hud_visible=false 关屏时全隐藏", function()
    local backpack_open = State.new("Test.itembar_backpack_open", false)
    local env = mount_hud({
      height = 1080,
      backpack_open = backpack_open,
      notify = function() end,
    })

    env.writer:ingest_event("ItemBarState", {
      slotCount = 3,
      slots = {
        [1] = { itemId = ITEM_GRENADE, count = 1 },
      },
    })

    -- 按住达到长按阈值进入落点指示态
    local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 3 })
    local c1 = layout.ItemBarSlots[1]
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
    env.writer:advance_clock(0.5)
    local indicator = env.nodes.ThrowLandingIndicator
    assert.is_not_nil(indicator)

    -- 展开背包：取消落点指示器，同时保留底部道具栏可见可交互（支持道具栏↔背包双向拖拽）
    backpack_open:set(true)
    assert.is_true(indicator.Destroyed)
    for i = 1, 3 do
      assert.is_true(env.nodes["ItemBarSlot" .. i].Visible)
      assert.is_true(env.nodes["ItemBarSlot" .. i].TouchEnabled)
    end
    assert.is_true(env.nodes.ItemBarIcon1.Visible)
    assert.is_true(env.nodes.ItemBarLabel1.Visible)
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

    -- 重新开屏：槽位恢复可见可点，有物品格恢复图标与文字
    env.writer:set_hud_visible(true)
    backpack_open:set(false)
    assert.is_true(env.nodes.ItemBarSlot1.Visible)
    assert.is_true(env.nodes.ItemBarSlot1.TouchEnabled)
    assert.is_true(env.nodes.ItemBarIcon1.Visible)
    assert.is_true(env.nodes.ItemBarLabel1.Visible)
    assert.is_false(env.nodes.ItemBarAmount1.Visible)
    assert.is_true(env.nodes.ItemBarSlot2.Visible)
    assert.is_false(env.nodes.ItemBarIcon2.Visible)

    env.view:dispose()
  end)

  it("重连重置与根 UI 销毁后全部槽位、落点指示节点及信号连接归零", function()
    local env = mount_hud({
      height = 1080,
      notify = function() end,
    })

    env.writer:ingest_event("ItemBarState", {
      slotCount = 4,
      slots = {
        [1] = { itemId = ITEM_GRENADE, count = 2 },
      },
    })

    -- 按住达到长按阈值进入落点指示态，确保重连时连同 ThrowLandingIndicator 一并清理
    local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 4 })
    local c1 = layout.ItemBarSlots[1]
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
    env.writer:advance_clock(0.5)
    assert.is_not_nil(env.nodes.ThrowLandingIndicator)

    local first_batch = {}
    for i = 1, #env.created do
      first_batch[i] = env.created[i]
    end
    assert.is_true(#first_batch >= 17)

    -- 1. 重连重置：上一轮全部节点销毁且所有事件连接归零，新一轮以干净默认 2 格重建
    env.writer:reset_session("reconnect")
    for _, node in ipairs(first_batch) do
      assert.is_true(node.Destroyed, "重连后旧节点必须销毁: " .. tostring(node.Name))
      assert.equals(0, node.OnClicked:Count(), "重连后 OnClicked 连接必须归零: " .. tostring(node.Name))
      assert.equals(0, node.OnTouchBegan:Count(), "重连后 OnTouchBegan 连接必须归零: " .. tostring(node.Name))
      assert.equals(0, node.OnTouchMoved:Count(), "重连后 OnTouchMoved 连接必须归零: " .. tostring(node.Name))
      assert.equals(0, node.OnTouchEnded:Count(), "重连后 OnTouchEnded 连接必须归零: " .. tostring(node.Name))
      assert.equals(0, node.OnTouchCanceled:Count(), "重连后 OnTouchCanceled 连接必须归零: " .. tostring(node.Name))
    end
    assert.is_nil(env.nodes.ItemBarSlot1.Destroyed)
    assert.equals(1, env.nodes.ItemBarSlot1.OnClicked:Count())

    -- 2. 宿主根 UI 销毁：全部节点销毁且全部连接归零
    env.root_node:Destroy()
    for _, node in ipairs(env.created) do
      assert.is_true(node.Destroyed, "根 UI 销毁后节点不得残留: " .. tostring(node.Name))
      assert.equals(0, node.OnClicked:Count(), "根 UI 销毁后 OnClicked 连接必须归零: " .. tostring(node.Name))
      assert.equals(0, node.OnTouchBegan:Count(), "根 UI 销毁后 OnTouchBegan 连接必须归零: " .. tostring(node.Name))
      assert.equals(0, node.OnTouchMoved:Count(), "根 UI 销毁后 OnTouchMoved 连接必须归零: " .. tostring(node.Name))
      assert.equals(0, node.OnTouchEnded:Count(), "根 UI 销毁后 OnTouchEnded 连接必须归零: " .. tostring(node.Name))
      assert.equals(0, node.OnTouchCanceled:Count(), "根 UI 销毁后 OnTouchCanceled 连接必须归零: " .. tostring(node.Name))
    end
  end)

  it("流式门控（#490）：当前钓鱼区未在场时长按爆炸物不创建 3D 落点指示器，拖动与松手流程无报错", function()
    local zones = {
      fishPond = { Boundary = { MinX = 80, MaxX = 120, MinZ = 80, MaxZ = 120 } },
    }
    local loaded = { fishPond = false }
    local throws = {}
    local env = mount_hud({
      height = 1080,
      zone_loaded = function(zone_id) return loaded[zone_id] == true end,
      zone_snapshot = { Zones = zones },
      on_throw = function(slot, target) throws[#throws + 1] = { slot = slot, target = target } end,
      resolve_aim_target = function(pos) return { x = pos.x, y = 2, z = pos.y } end,
      notify = function() end,
    })

    env.writer:update_spatial({ x = 100, y = 2, z = 100 }, zones)
    env.writer:ingest_event("ItemBarState", {
      slotCount = 3,
      slots = { [1] = { itemId = ITEM_GRENADE, count = 2 } },
    })

    local c1 = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 3 }).ItemBarSlots[1]
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
    env.writer:advance_clock(0.5)

    -- 未在场：顶部提示正常挂载，但不创建 3D 落点指示器
    assert.is_not_nil(env.nodes.ThrowAimBanner)
    assert.is_nil(env.nodes.ThrowLandingIndicator)
    assert.equals(0, #env.scene_nodes)

    -- 拖动更新落点仍不建红圈且无报错
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 106, y = 108 } })
    assert.is_nil(env.nodes.ThrowLandingIndicator)
    assert.equals(0, #env.scene_nodes)

    -- 松手正常发投掷并清理 2D 提示胶囊
    local banner = env.nodes.ThrowAimBanner
    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = 106, y = 108 } })
    assert.equals(1, #throws)
    assert.equals(1, throws[1].slot)
    assert.near(106, throws[1].target.x, 1e-6)
    assert.near(108, throws[1].target.z, 1e-6)
    assert.is_true(banner.Destroyed)

    env.view:dispose()
  end)

  it("流式门控（#490）：瞄准期间钓鱼区在场翻转与跨区拖入未在场钓鱼区实时挂载与卸载，松手与退场清理干净", function()
    local zones = {
      fishPond = { Boundary = { MinX = 80, MaxX = 120, MinZ = 80, MaxZ = 120 } },
      shrimpPond = { Boundary = { MinX = 121, MaxX = 160, MinZ = 80, MaxZ = 120 } },
    }
    local loaded = { fishPond = false, shrimpPond = false }
    local throws = {}
    local env = mount_hud({
      height = 1080,
      zone_loaded = function(zone_id) return loaded[zone_id] == true end,
      zone_snapshot = { Zones = zones },
      on_throw = function(slot, target) throws[#throws + 1] = { slot = slot, target = target } end,
      resolve_aim_target = function(pos) return { x = pos.x, y = 2, z = pos.y } end,
      notify = function() end,
    })

    -- 玩家站在 fishPond 靠东边界，射程 20m 可覆盖到相邻 shrimpPond（MinX=121）
    env.writer:update_spatial({ x = 115, y = 2, z = 100 }, zones)
    env.writer:ingest_event("ItemBarState", {
      slotCount = 3,
      slots = { [1] = { itemId = ITEM_GRENADE, count = 3 } },
    })

    local c1 = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 3 }).ItemBarSlots[1]
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
    env.writer:advance_clock(0.5)
    -- 拖动落点到 fishPond 内 (116, 102)，此时 fishPond 未在场
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 116, y = 102 } })
    assert.is_nil(env.nodes.ThrowLandingIndicator)

    -- 1. 瞄准期间 fishPond 恢复在场并推时钟：立即懒挂载指示器并落在真实坐标上
    loaded.fishPond = true
    env.writer:advance_clock(0.1)
    local ind1 = env.nodes.ThrowLandingIndicator
    local ring1 = env.nodes.ThrowLandingRing
    assert.is_not_nil(ind1)
    assert.is_nil(ind1.Destroyed)
    assert.is_true(ind1.Visible)
    assert.near(116, ind1.Position.x, 1e-6)
    assert.near(2.15, ind1.Position.y, 1e-6)
    assert.near(102, ind1.Position.z, 1e-6)
    assert.is_not_nil(ring1)

    -- 2. 同区内继续拖动：复用指示器实时更新位置
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 118, y = 104 } })
    assert.equals(ind1, env.nodes.ThrowLandingIndicator)
    assert.near(118, ind1.Position.x, 1e-6)
    assert.near(104, ind1.Position.z, 1e-6)

    -- 3. 拖动落点进入未在场的相邻钓鱼区 shrimpPond (x=125)：指示器立即卸载销毁
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 125, y = 104 } })
    assert.is_true(ind1.Destroyed)
    assert.is_true(ring1.Destroyed)

    -- 4. 拖回已在场的 fishPond (x=117)：重新挂载并显示在最新坐标
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 117, y = 105 } })
    local ind2 = env.nodes.ThrowLandingIndicator
    assert.is_not_nil(ind2)
    assert.is_nil(ind2.Destroyed)
    assert.is_true(ind2.Visible)
    assert.near(117, ind2.Position.x, 1e-6)
    assert.near(105, ind2.Position.z, 1e-6)

    -- 5. 当前钓鱼区在瞄准期间卸载并推时钟：指示器立即卸载销毁
    loaded.fishPond = false
    env.writer:advance_clock(0.1)
    assert.is_true(ind2.Destroyed)

    -- 6. 再次恢复在场并松手投掷：指示器重建后随松手彻底销毁且发出投掷
    loaded.fishPond = true
    env.writer:advance_clock(0.1)
    local ind3 = env.nodes.ThrowLandingIndicator
    local banner = env.nodes.ThrowAimBanner
    assert.is_not_nil(ind3)
    assert.is_nil(ind3.Destroyed)

    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = 117, y = 105 } })
    assert.is_true(ind3.Destroyed)
    assert.is_true(banner.Destroyed)
    assert.equals(1, #throws)
    assert.near(117, throws[1].target.x, 1e-6)
    assert.near(105, throws[1].target.z, 1e-6)

    -- 7. 再次长按在场后根 UI 销毁：全部创建节点销毁且连接归零
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
    env.writer:advance_clock(0.5)
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 116, y = 100 } })
    assert.is_nil(env.nodes.ThrowLandingIndicator.Destroyed)
    env.root_node:Destroy()
    for _, node in ipairs(env.created) do
      assert.is_true(node.Destroyed, "退场销毁后节点不得残留: " .. tostring(node.Name))
      assert.equals(0, node.OnClicked:Count())
      assert.equals(0, node.OnTouchBegan:Count())
      assert.equals(0, node.OnTouchMoved:Count())
      assert.equals(0, node.OnTouchEnded:Count())
      assert.equals(0, node.OnTouchCanceled:Count())
    end
  end)

  it("流式门控（#490）：启用 zone_loaded 且无有效落点时不以 (0, 0.15, 0) 伪坐标强建指示器，拿到真实落点后再挂载", function()
    local next_target = nil
    local env = mount_hud({
      height = 1080,
      zone_loaded = function() return true end,
      resolve_aim_target = function() return next_target end,
      notify = function() end,
    })

    env.writer:ingest_event("ItemBarState", {
      slotCount = 3,
      slots = { [1] = { itemId = ITEM_GRENADE, count = 2 } },
    })

    local c1 = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 3 }).ItemBarSlots[1]
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
    env.writer:advance_clock(0.5)

    -- 无有效落点时，绝不创建 (0, 0.15, 0) 伪坐标红圈
    assert.is_not_nil(env.nodes.ThrowAimBanner)
    assert.is_nil(env.nodes.ThrowLandingIndicator)
    assert.equals(0, #env.scene_nodes)

    -- 拖动获得真实落点后才在真实坐标创建指示器
    next_target = { x = 108, y = 2, z = 112 }
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 640, y = 360 } })
    local ind = env.nodes.ThrowLandingIndicator
    assert.is_not_nil(ind)
    assert.equals(1, #env.scene_nodes)
    assert.near(108, ind.Position.x, 1e-6)
    assert.near(2.15, ind.Position.y, 1e-6)
    assert.near(112, ind.Position.z, 1e-6)

    -- 拖动途中再次失去有效落点时立即隐藏/卸载，不滞留旧位置
    next_target = nil
    env.nodes.ItemBarSlot1.OnTouchMoved:Fire({ MovedPosition = { x = 645, y = 360 } })
    assert.is_true(ind.Destroyed)

    env.view:dispose()
  end)

  it("流式门控（#490）：钓鱼区未在场且射线无命中时，快捷投掷、长按回退与枪械攻击保留安全回退且不锁死按钮", function()
    local saved_game = rawget(_G, "game")
    local ok, err = pcall(function()
      local zones = {
        fishPond = { Boundary = { MinX = 80, MaxX = 120, MinZ = 80, MaxZ = 120 } },
      }
      local live_cam = {
        Position = { x = 100, y = 10, z = 100 },
        Rotation = { GetForward = function() return { x = 0, y = -0.5, z = 0.8660254 } end },
      }
      local character = { Position = { x = 100, y = 2, z = 100 } }
      _G.game = {
        GetService = function(_, service)
          if service == "CameraService" then return { LiveCamera = live_cam } end
          if service == "PhysicsService" then return { Raycast = function() return nil end } end
          if service == "Players" then return { LocalPlayer = { Character = character } } end
          return nil
        end,
      }

      local weapon_calls = {}
      local env = mount_hud({
        height = 1080,
        zone_loaded = function() return false end,
        zone_snapshot = { Zones = zones },
        send_weapon = function(payload) weapon_calls[#weapon_calls + 1] = payload end,
        aim_direction = function() return WeaponAim:attack_payload().aim end,
        notify = function() end,
        extra_hud = { AttackView.spec() },
      })

      env.writer:update_spatial({ x = 100, y = 2, z = 100 }, zones)
      env.writer:ingest_event("ItemBarState", {
        slotCount = 3,
        selectedWeapon = "item137",
        weapons = { item137 = 1 },
        slots = { [1] = { itemId = ITEM_GRENADE, count = 2 } },
      })

      -- 1. 快捷投掷（点按爆炸物槽）：不被锁死，直投且不建 3D 落点指示器
      local c1 = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 3 }).ItemBarSlots[1]
      env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
      env.writer:advance_clock(0.1)
      env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = c1.x, y = c1.y } })
      assert.equals(1, #weapon_calls)
      assert.equals("throw", weapon_calls[1].action)
      assert.equals(1, weapon_calls[1].slot)
      assert.is_nil(weapon_calls[1].target)
      assert.is_nil(env.nodes.ThrowLandingIndicator)

      -- 2. 长按爆炸物槽：不建 3D 指示器，松手仍走水平面射线安全回退发出有限落点
      env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
      env.writer:advance_clock(0.5)
      assert.is_nil(env.nodes.ThrowLandingIndicator)
      env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = c1.x, y = c1.y } })
      assert.equals(2, #weapon_calls)
      assert.equals("throw", weapon_calls[2].action)
      assert.is_table(weapon_calls[2].target)
      assert.near(100, weapon_calls[2].target.x, 1e-4)
      assert.near(2, weapon_calls[2].target.y, 1e-4)
      assert.is_true(weapon_calls[2].target.z > 100)

      -- 3. 枪械攻击键：未加载且 Raycast 无命中时保持可交互、不抛错并携带安全回退 aim 方向
      assert.is_true(env.nodes.BtnAttack.TouchEnabled)
      assert.is_true(Eui.click(env.nodes.BtnAttack))
      assert.equals(3, #weapon_calls)
      assert.equals("attack", weapon_calls[3].action)
      local aim = weapon_calls[3].aim
      assert.is_table(aim)
      local len = math.sqrt(aim.x * aim.x + aim.y * aim.y + aim.z * aim.z)
      assert.near(1, len, 1e-4)
      assert.is_true(aim.z > 0)

      env.view:dispose()
    end)

    _G.game = saved_game
    if not ok then
      error(err, 0)
    end
  end)
end)
