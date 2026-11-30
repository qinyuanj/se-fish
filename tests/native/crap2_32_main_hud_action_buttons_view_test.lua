-- CRAP 清理 slice-32：client/views/main_hud_action_buttons_view.lua 的 emit_operate 拆出来的分支补行为测试。
-- 覆盖：优先走 send_hud_operate 原样透传、回退 send_item_bar 时补 Operate 报文与单调序号、
--      两条通道都缺时静默不发。

local Eui = require("tests.support.eui_double")
local GameCfg = require("common.game_cfg")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local MainHudActionButtonsView = require("client.views.main_hud_action_buttons_view")

local ITEM_ROD = GameCfg.Items.Id.StarterRod

describe("主 HUD 动作键上行通道（CRAP slice-32）", function()
  local saved_vector2, saved_color, view

  before_each(function()
    saved_vector2, saved_color = rawget(_G, "Vector2"), rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
  end)

  after_each(function()
    if view then
      view:dispose()
      view = nil
    end
    _G.Vector2, _G.Color = saved_vector2, saved_color
  end)

  --- 挂右侧动作键；services 由调用方决定上行通道，节点按名收集。
  local function mount_hud(services)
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
      if kind == "EUIButton" then
        node.OnTouchBegan = Eui.Signal()
        node.OnTouchEnded = Eui.Signal()
      end
      for k, v in pairs(props) do
        if k ~= "Parent" and k ~= "Name" then
          node[k] = v
        end
      end
      nodes[node.Name] = node
      return node
    end
    view = RootView.mount(root_node, store, {
      create_node = create_node,
      services = services,
      hud = {
        MainHudActionButtonsView.spec({
          get_resolution = function() return { x = 1920, y = 1080 } end,
        }),
      },
    })
    assert.is_nil(view.root.fault)
    return { store = store, writer = writer, nodes = nodes, view = view }
  end

  --- 选中第一格鱼竿：丢弃键可见可点，丢弃报文带 slot = 1。
  local function select_rod(writer)
    writer:ingest_event("ItemBarState", {
      slotCount = 4,
      selectedSlot = 1,
      slots = { [1] = { itemId = ITEM_ROD, count = 1 } },
    })
  end

  it("只有 send_item_bar 时补 Operate 报文并带单调序号", function()
    local sent = {}
    local env = mount_hud({ send_item_bar = function(payload) sent[#sent + 1] = payload end })
    select_rod(env.writer)
    assert.is_true(Eui.click(env.nodes.ItemDiscard))
    assert.same({ action = "Operate", seq = 1, op = "discard", slot = 1 }, sent[1])
    assert.is_true(Eui.click(env.nodes.ItemDiscard))
    assert.same({ action = "Operate", seq = 2, op = "discard", slot = 1 }, sent[2])
  end)

  it("有 send_hud_operate 时原样透传，不额外加序号", function()
    local sent = {}
    local env = mount_hud({ send_hud_operate = function(payload) sent[#sent + 1] = payload end })
    select_rod(env.writer)
    assert.is_true(Eui.click(env.nodes.ItemDiscard))
    assert.same({ op = "discard", slot = 1 }, sent[1])
  end)

  it("两条上行通道都没有时静默不发", function()
    local env = mount_hud({})
    select_rod(env.writer)
    assert.is_true(Eui.click(env.nodes.ItemDiscard))
    assert.is_nil(env.view.root.fault)
  end)
end)
