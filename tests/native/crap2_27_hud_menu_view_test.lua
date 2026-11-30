-- 右上角菜单视图（hud_menu_view）拆分后的行为覆盖。
-- 失败方式先列：
--   1. debug_enabled 注入值被 GameCfg.Debug.Enabled 覆盖，或注入 false 时仍泄漏 GM 调试项；
--   2. 主 HUD 隐藏 / 已有模态弹窗时点击入口仍把菜单展开；恢复后入口点击不再展开；
--   3. 菜单展开时打开任意模态弹窗未自动收起，收起后入口仍保持可点或层级仍停在弹窗内容层。

local Eui = require("tests.support.eui_double")
local GameCfg = require("common.game_cfg")
local Tokens = require("client.ui.tokens")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local HudMenuView = require("client.views.hud_menu_view")

local function make_factory()
  local nodes, created = {}, {}
  local function create_node(kind, props)
    local node = Eui.node({
      Name = props.Name,
      Kind = kind,
      Parent = props.Parent,
      Visible = props.Visible,
      Text = props.Text,
      TouchEnabled = props.TouchEnabled,
    })
    for k, v in pairs(props) do
      if k ~= "Parent" and k ~= "Name" then
        node[k] = v
      end
    end
    nodes[node.Name] = node
    created[#created + 1] = node
    return node
  end
  return create_node, nodes, created
end

describe("Spoke 2A 菜单视图（hud_menu_view 拆分后）", function()
  local saved_globals

  before_each(function()
    saved_globals = {
      Vector2 = rawget(_G, "Vector2"),
      Vector4 = rawget(_G, "Vector4"),
      Color = rawget(_G, "Color"),
      debug_enabled = GameCfg.Debug.Enabled,
    }
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Vector4 = { New = function(l, t, r, b) return { x = l, y = t, z = r, w = b } end }
    _G.Color = { New = function(...) return { ... } end }
  end)

  after_each(function()
    _G.Vector2 = saved_globals.Vector2
    _G.Vector4 = saved_globals.Vector4
    _G.Color = saved_globals.Color
    GameCfg.Debug.Enabled = saved_globals.debug_enabled
  end)

  local function mount_menu(spec_opts)
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root_node = Eui.node({ Name = "UIRoot" })
    local create_node, nodes, created = make_factory()

    local view = RootView.mount(root_node, store, {
      create_node = create_node,
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
      },
      hud = { HudMenuView.spec(spec_opts) },
    })
    assert.is_nil(view.root.fault)
    return { store = store, writer = writer, root_node = root_node, view = view, nodes = nodes, created = created }
  end

  it("debug_enabled 注入值优先于 GameCfg.Debug.Enabled，注入 false 时不泄漏 GM 项", function()
    -- 1) 全局关闭、注入开启 → 出现 GM 调试项
    GameCfg.Debug.Enabled = false
    local on = mount_menu({ debug_enabled = true })
    assert.is_true(Eui.click(on.nodes.BtnMenuEntry))
    assert.is_not_nil(on.nodes.BtnMenuGM)
    assert.equals("GM 调试", on.nodes.BtnMenuGM:FindFirstChild("LabelButtonText", false).Text)
    on.view:dispose()

    -- 2) 全局开启、注入关闭 → 只有 3 个入口
    GameCfg.Debug.Enabled = true
    local off = mount_menu({ debug_enabled = false })
    assert.is_true(Eui.click(off.nodes.BtnMenuEntry))
    assert.is_not_nil(off.nodes.MenuDrawerPanel)
    assert.is_nil(off.nodes.BtnMenuGM)
    off.view:dispose()

    -- 3) 不注入时跟随全局开关
    local follow = mount_menu(nil)
    assert.is_true(Eui.click(follow.nodes.BtnMenuEntry))
    assert.is_not_nil(follow.nodes.BtnMenuGM)
    follow.view:dispose()
  end)

  it("主 HUD 隐藏或已有模态弹窗时入口点击不展开，恢复后正常展开", function()
    GameCfg.Debug.Enabled = false
    local env = mount_menu(nil)
    local entry = env.nodes.BtnMenuEntry

    -- 1) 主 HUD 隐藏 → 点击不展开
    env.writer:set_hud_visible(false)
    Eui.click(entry)
    assert.is_nil(env.nodes.MenuDrawerPanel)
    assert.is_nil(env.nodes.HudMenuDismiss)

    -- 2) 开屏但已有模态弹窗 → 点击仍不展开
    env.writer:set_hud_visible(true)
    env.writer:open_modal("bag")
    assert.is_false(entry.TouchEnabled)
    Eui.click(entry)
    assert.is_nil(env.nodes.MenuDrawerPanel)

    -- 3) 关掉弹窗 → 点击展开，收起层与入口按钮齐备
    env.writer:close_modal("bag")
    assert.is_true(entry.TouchEnabled)
    assert.is_true(Eui.click(entry))
    local drawer = env.nodes.MenuDrawerPanel
    assert.is_not_nil(drawer)
    assert.is_not_nil(env.nodes.BtnMenuCompendium)
    assert.equals(Tokens.Z.HUD_POPUP_CONTENT, entry.LocalZOrder)

    -- 4) 再点一次入口 → 收起，入口层级退回 HUD 内容层
    assert.is_true(Eui.click(entry))
    assert.is_true(drawer.Destroyed)
    assert.equals(Tokens.Z.HUD_CONTENT, entry.LocalZOrder)

    env.view:dispose()
  end)

  it("展开态打开任意模态弹窗立即自动收起，入口同步转为不可点", function()
    GameCfg.Debug.Enabled = false
    local env = mount_menu(nil)

    assert.is_true(Eui.click(env.nodes.BtnMenuEntry))
    local drawer = env.nodes.MenuDrawerPanel
    assert.is_not_nil(drawer)
    assert.equals(Tokens.Z.HUD_POPUP_CONTENT, env.nodes.BtnMenuEntry.LocalZOrder)

    -- 有弹窗打开 → 自动收起（should_auto_close 的活跃弹窗分支）
    env.writer:open_modal("compendium")
    assert.is_true(drawer.Destroyed)
    assert.is_false(env.nodes.BtnMenuEntry.TouchEnabled)
    assert.is_true(env.nodes.BtnMenuEntry.Visible)

    -- 关窗后入口可点，但菜单不会自己弹开
    env.writer:close_modal("compendium")
    assert.is_true(env.nodes.BtnMenuEntry.TouchEnabled)
    assert.equals(Tokens.Z.HUD_CONTENT, env.nodes.BtnMenuEntry.LocalZOrder)

    env.view:dispose()
  end)
end)
