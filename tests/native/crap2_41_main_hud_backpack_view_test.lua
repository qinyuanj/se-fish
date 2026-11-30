-- CRAP 切片 41：client.views.main_hud_backpack_view 里 `project_entry` 拆出的强调态判定与层级/底色样式（refactor 后行为不变）。
-- 失败方式先列：
--   1. 收起态入口按钮与标签用了展开态的层级或选中色（应回落到 HUD_CONTENT / HUD_ACCENT 与白底）；
--   2. 展开态没有把入口按钮提到面板之上（BACKPACK_CONTENT / BACKPACK_LABEL）或没切到选中色；
--   3. 关屏时入口按钮仍可点（Visible / TouchEnabled 未同时关掉），或关屏时仍按「展开」判强调态；
--   4. 关屏只影响显隐，却把共享 backpack_open 顺手复位（应为关屏不动开关，开屏即回强调态）；
--   5. 容量文案没有随后续道具栏快照刷新。

local Eui = require("tests.support.eui_double")
local Tokens = require("client.ui.tokens")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local MainHudBackpackView = require("client.views.main_hud_backpack_view")

local function color_components(color)
  assert.is_not_nil(color, "入口按钮底色应被写入")
  return { color[1], color[2], color[3] }
end

describe("主 HUD 背包入口强调态：层级与底色随可见性/展开态切换（crap2_41）", function()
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

  -- 只挂背包入口：入口投影的四种（可见 × 展开）组合都能在这份最小夹具上跑到。
  local function mount_entry()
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

    local view = RootView.mount(root_node, store, {
      create_node = create_node,
      hud = {
        MainHudBackpackView.spec({
          get_resolution = function() return { x = 1920, y = 1080 } end,
        }),
      },
    })
    assert.is_nil(view.root.fault)
    return { store = store, writer = writer, view = view, nodes = nodes }
  end

  local function assert_resting(node_btn, node_label)
    assert.equals(Tokens.Z.HUD_CONTENT, node_btn.LocalZOrder, "收起态按钮层级")
    assert.equals(Tokens.Z.HUD_ACCENT, node_label.LocalZOrder, "收起态标签层级")
    local white = Tokens.COLOR.TINT_WHITE
    assert.same({ white[1], white[2], white[3] }, color_components(node_btn.ButtonNormalColor), "收起态按钮白底")
  end

  local function assert_highlighted(node_btn, node_label)
    assert.equals(Tokens.Z.BACKPACK_CONTENT, node_btn.LocalZOrder, "展开态按钮提到面板之上")
    assert.equals(Tokens.Z.BACKPACK_LABEL, node_label.LocalZOrder, "展开态标签在按钮之上")
    local selected = Tokens.COLOR.SELECTED
    assert.same({ selected[1], selected[2], selected[3] }, color_components(node_btn.ButtonNormalColor), "展开态选中色")
  end

  it("可见且未展开：入口可点、层级与底色停在常驻 HUD 档，展开后提层换色，收起再回落", function()
    local env = mount_entry()
    local btn, label = env.nodes.BtnBackpack, env.nodes.LabelBackpack
    assert.is_not_nil(btn)
    assert.is_not_nil(label)

    -- 组合一：可见 + 收起
    assert.is_true(btn.Visible)
    assert.is_true(btn.TouchEnabled)
    assert.is_true(label.Visible)
    assert_resting(btn, label)

    -- 组合二：可见 + 展开
    assert.is_true(Eui.click(btn))
    assert_highlighted(btn, label)

    -- 再点一次收起：组合一复现
    assert.is_true(Eui.click(btn))
    assert_resting(btn, label)
  end)

  it("关屏：入口不显不点、层级与底色回落；开关状态保持不变，开屏后回到展开强调态", function()
    local env = mount_entry()
    local btn, label = env.nodes.BtnBackpack, env.nodes.LabelBackpack

    -- 组合二：可见 + 展开
    assert.is_true(Eui.click(btn))
    assert_highlighted(btn, label)

    -- 组合三：关屏 + 仍展开
    env.writer:set_hud_visible(false)
    assert.is_false(btn.Visible)
    assert.is_false(btn.TouchEnabled)
    assert.is_false(label.Visible)
    assert.is_false(Eui.click(btn), "关屏时入口不可点")
    assert_resting(btn, label)

    -- 关屏不动开关：开屏后立刻回到展开强调态（组合二复现）
    env.writer:set_hud_visible(true)
    assert.is_true(btn.Visible)
    assert_highlighted(btn, label)
  end)

  it("容量文案随道具栏快照刷新，不影响层级判定", function()
    local env = mount_entry()
    local btn, label = env.nodes.BtnBackpack, env.nodes.LabelBackpack
    assert.equals("背包", label.Text)

    env.writer:ingest_event("ItemBarState", {
      slotCount = 2,
      slots = {},
      backpackCount = 5,
      backpack = {},
    })
    assert.equals("背包 5 格", label.Text)
    assert_resting(btn, label)

    -- 快照到达后展开仍在强调态
    assert.is_true(Eui.click(btn))
    assert.equals("背包 5 格", label.Text)
    assert_highlighted(btn, label)
  end)
end)
