-- CRAP 切片 42：底部道具栏默认上行通道与拖拽/空格渲染的行为契约（refactor 后行为不变）。
-- 失败方式先列：
--   1. 未注入 send_action 时点击格位没有经 ctx.services.send_item_bar 上行 SelectSlot（emit_action 拆分前覆盖率 0）；
--   2. 宿主没把 send_item_bar 接成函数时点击冒泡中断，或把非函数值当可调用；
--   3. 拖拽起手缺失或抬手缺落点时误发 MoveSlot；
--   4. 配置里查不到的 itemId 被当有物品渲染，或把上一帧的文案与数量留在格位上。

local Eui = require("tests.support.eui_double")
local GameCfg = require("common.game_cfg")
local MainHudLayout = require("client.main_hud_layout")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local MainHudItemBarView = require("client.views.main_hud_item_bar_view")

local ITEM_ROD = GameCfg.Items.Id.StarterRod

describe("主 HUD 道具栏默认上行与拖拽边界（crap2_42）", function()
  local saved_globals

  before_each(function()
    saved_globals = { Vector2 = rawget(_G, "Vector2"), Color = rawget(_G, "Color") }
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
  end)

  after_each(function()
    _G.Vector2 = saved_globals.Vector2
    _G.Color = saved_globals.Color
  end)

  -- 与 tests/native/spec/client_main_hud_item_bar_test.lua 同口径的替身：节点、信号与商店服务都在测试侧。
  local function mount_hud(opts)
    opts = opts or {}
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root_node = Eui.node({ Name = "UIRoot" })
    local nodes = {}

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
      for k, v in pairs(props) do
        if k ~= "Parent" and k ~= "Name" then
          node[k] = v
        end
      end
      nodes[node.Name] = node
      return node
    end

    local services = opts.services or {}
    if services.create_scene_node_at == nil then
      services.create_scene_node_at = function(position, name)
        local node = Eui.node({
          Name = name,
          Kind = "EUISceneNode",
          Position = position,
          Visible = true,
        })
        node.OnTouchBegan = Eui.Signal()
        node.OnTouchMoved = Eui.Signal()
        node.OnTouchEnded = Eui.Signal()
        nodes[name] = node
        return node
      end
    end

    local view = RootView.mount(root_node, store, {
      create_node = create_node,
      services = services,
      hud = {
        MainHudItemBarView.spec({
          get_resolution = function() return { x = 1920, y = 1080 } end,
          send_action = opts.send_action,
        }),
      },
    })
    assert.is_nil(view.root.fault)
    return { store = store, writer = writer, view = view, nodes = nodes }
  end

  it("未注入 send_action 时点击格位经 ctx.services.send_item_bar 上行 SelectSlot", function()
    local sent = {}
    local env = mount_hud({
      services = {
        send_item_bar = function(payload) sent[#sent + 1] = payload end,
      },
    })

    env.writer:ingest_event("ItemBarState", { slotCount = 3, slots = {} })

    assert.is_true(Eui.click(env.nodes.ItemBarSlot1))
    assert.same({ { action = "SelectSlot", value = 1 } }, sent)

    assert.is_true(Eui.click(env.nodes.ItemBarSlot3))
    assert.same({
      { action = "SelectSlot", value = 1 },
      { action = "SelectSlot", value = 3 },
    }, sent)

    env.view:dispose()
  end)

  it("services.send_item_bar 不是函数时点击静默丢弃，不冒泡中断", function()
    local env = mount_hud({ services = { send_item_bar = false } })

    env.writer:ingest_event("ItemBarState", { slotCount = 2, slots = {} })

    assert.is_true(Eui.click(env.nodes.ItemBarSlot1))
    assert.is_true(Eui.click(env.nodes.ItemBarSlot2))

    env.view:dispose()
  end)

  it("拖拽起手缺失或抬手缺落点时都不发 MoveSlot", function()
    local sent = {}
    local env = mount_hud({
      send_action = function(action, value)
        sent[#sent + 1] = { action = action, value = value }
      end,
    })

    env.writer:ingest_event("ItemBarState", {
      slotCount = 4,
      slots = { [1] = { itemId = ITEM_ROD, count = 1 } },
    })
    local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 4 })
    local c1 = layout.ItemBarSlots[1]

    -- 没有起手就抬手：没有拖拽源
    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({ EndedPosition = { x = c1.x, y = c1.y } })
    assert.same({}, sent)

    -- 起手有，抬手缺 EndedPosition：没有落点
    env.nodes.ItemBarSlot1.OnTouchBegan:Fire({ BeganPosition = { x = c1.x, y = c1.y } })
    env.nodes.ItemBarSlot1.OnTouchEnded:Fire({})
    assert.same({}, sent)

    env.view:dispose()
  end)

  it("配置里查不到的 itemId 按空格渲染，不留用上一帧文案与数量", function()
    local env = mount_hud({})
    local rod_def = GameCfg.Items.Definitions[ITEM_ROD]

    env.writer:ingest_event("ItemBarState", {
      slotCount = 2,
      slots = { [1] = { itemId = ITEM_ROD, count = 2 } },
    })
    assert.is_true(env.nodes.ItemBarIcon1.Visible)
    assert.is_true(env.nodes.ItemBarLabel1.Visible)
    assert.equals(rod_def.Name, env.nodes.ItemBarLabel1.Text)
    assert.equals("2", env.nodes.ItemBarAmount1.Text)

    env.writer:ingest_event("ItemBarState", {
      slotCount = 2,
      slots = { [1] = { itemId = "no_such_item", count = 2 } },
    })
    assert.is_false(env.nodes.ItemBarIcon1.Visible)
    assert.is_false(env.nodes.ItemBarLabel1.Visible)
    assert.equals("", env.nodes.ItemBarLabel1.Text)
    assert.is_false(env.nodes.ItemBarAmount1.Visible)
    assert.equals("", env.nodes.ItemBarAmount1.Text)

    env.view:dispose()
  end)
end)
