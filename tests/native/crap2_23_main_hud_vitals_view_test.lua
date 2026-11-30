-- CRAP 第 2 轮 slice-23：client/views/main_hud_vitals_view.lua 拆分后的行为回归。
-- 拆分出的局部函数与驱动用例的对应关系：
--   apply_visibility / set_edges_visible     ← "关屏时状态条与金币一并隐藏"
--   vitals_values / field_or                 ← 两条用例里的血量/饥饿刷新
--   starving_and_visible / mount_starving_fx ← "饥饿时关屏不提醒，开屏立刻提醒并闪红边"
--   build_bars / build_coin / build_flash_edges ← 挂载即建点（两条用例的 nodes 断言）

local Eui = require("tests.support.eui_double")
local GameCfg = require("common.game_cfg")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local MainHudVitalsView = require("client.views.main_hud_vitals_view")

local VISIBLE_NODES = {
  "HealthBar_bg", "HealthBar_label", "HungerBar_bg", "HungerBar_label",
  "CoinCapsule", "CoinIcon", "CoinLabel",
}
local EDGE_NAMES = { "FlashTop", "FlashBottom", "FlashLeft", "FlashRight" }

describe("Spoke 主 HUD 1A 状态条显隐（#CRAP slice-23）", function()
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

  local function mount_vitals()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local nodes = {}
    local notices = {}
    local view = RootView.mount(Eui.node({ Name = "UIRoot" }), store, {
      create_node = function(kind, props)
        local node = Eui.node({
          Name = props.Name,
          Kind = kind,
          Parent = props.Parent,
          Visible = props.Visible,
          Text = props.Text,
          TouchEnabled = props.TouchEnabled,
        })
        for k, v in pairs(props) do
          if k ~= "Parent" and k ~= "Name" then node[k] = v end
        end
        nodes[node.Name] = node
        return node
      end,
      hud = {
        MainHudVitalsView.spec({
          get_resolution = function() return { x = 1920, y = 1080 } end,
          notify = function(text) notices[#notices + 1] = text end,
        }),
      },
    })
    assert.is_nil(view.root.fault)
    return { store = store, writer = writer, view = view, nodes = nodes, notices = notices }
  end

  local function assert_all(env, names, visible)
    for _, name in ipairs(names) do
      assert.is_not_nil(env.nodes[name], name)
      assert.equals(visible, env.nodes[name].Visible, name)
    end
  end

  it("关屏时状态条与金币一并隐藏，恢复后只回显它们且红边保持熄灭", function()
    local env = mount_vitals()
    env.writer:update_vitals({ health = 120, max_health = 300, hunger = 40, max_hunger = 100 })
    env.writer:set_coin(7)

    env.writer:set_hud_visible(false)
    assert_all(env, VISIBLE_NODES, false)
    assert_all(env, EDGE_NAMES, false)

    env.writer:set_hud_visible(true)
    assert_all(env, VISIBLE_NODES, true)
    -- 红边只在饥饿闪烁态点亮，恢复显隐不会把它拉亮
    assert_all(env, EDGE_NAMES, false)

    -- 半缺字段合并刷新：只给 health，饥饿沿用上次取值
    env.writer:update_vitals({ health = 150 })
    assert.equals("血 150", env.nodes.HealthBar_label.Text)
    assert.equals("饥饿度 40", env.nodes.HungerBar_label.Text)
    assert.equals(50, env.nodes.HealthBar.Percent)
    assert.equals("7", env.nodes.CoinLabel.Text)
    assert.equals(0, #env.notices)

    env.view:dispose()
  end)

  it("饥饿时关屏不提醒也不闪红边，开屏后立刻提醒并开始闪烁", function()
    local env = mount_vitals()
    local cfg = GameCfg.Vitals

    env.writer:set_hud_visible(false)
    env.writer:update_vitals({ health = 100, max_health = 300, hunger = 0, max_hunger = 100 })
    assert.equals(0, #env.notices)
    assert_all(env, EDGE_NAMES, false)

    env.writer:set_hud_visible(true)
    assert.equals(1, #env.notices)
    assert.equals(cfg.WarnText, env.notices[1])
    local on_100 = math.floor(100 / cfg.FlashPeriodSec) % 2 == 0
    assert_all(env, EDGE_NAMES, on_100)

    -- 半周期后红边整体翻转
    env.writer:step_clock(cfg.FlashPeriodSec, 100 + cfg.FlashPeriodSec)
    assert_all(env, EDGE_NAMES, not on_100)

    env.view:dispose()
  end)
end)
