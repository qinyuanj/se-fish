-- 主 HUD 1A 左上横向胶囊状态条（血量条、饥饿条、金币胶囊）与 4 条饥饿红边 Spoke 视图测试。
-- 失败方式先列：
--   1. 血量/饥饿条未按 MainHudLayout 排版为横向胶囊 EUILoadingBar，或满值文案溢出框宽 / 与金币胶囊重叠；
--   2. 血量/饥饿/金币变化不随 ClientStore 实时刷新，或脱离饥饿后红边残留可见；
--   3. 饥饿提醒未按 WarnIntervalSec 节流，或重新进入饥饿时不立即再次提醒；
--   4. 重连重置或根 UI 销毁后遗留动态状态区节点，或非法分辨率导致视图崩溃。

local Host = require("tests.support.client_hud_host")
local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Layout = require("client.ui.layout")
local Tokens = require("client.ui.tokens")
local MainHudVitalsView = require("client.views.main_hud_vitals")

local FLASH_NAMES = { "FlashTop", "FlashBottom", "FlashLeft", "FlashRight" }

describe("Spoke 主 HUD 1A 左上横向胶囊状态条与金币视图", function()
  Host.use_globals()

  local function mount_vitals(height, opts)
    opts = opts or {}
    local notices = {}
    local env = Host.mount({
      initial_now = opts.initial_now or 100,
      height = height,
      touch_default = false,
      notices = notices,
      hud = {
        MainHudVitalsView.spec({
          get_resolution = function() return { x = 1920, y = height or 1080 } end,
          notify = function(text) notices[#notices + 1] = text end,
        }),
      },
    })
    return env
  end

  for _, height in ipairs({ 886, 1080, 1238, 1440 }) do
    it("多分辨率排版对齐 MainHudLayout 且横向胶囊状态条与金币胶囊零重叠_" .. height, function()
      local env = mount_vitals(height)
      local r = MainHudLayout.compute({ width = 1920, height = height, itemBarSlots = 8 }).rects

      Host.assert_at(env.nodes.HealthBar_bg, r.HealthBar, "HealthBar_bg")
      Host.assert_at(env.nodes.HungerBar_bg, r.HungerBar, "HungerBar_bg")
      Host.assert_at(env.nodes.CoinIcon, r.coin_icon, "CoinIcon")
      Host.assert_at(env.nodes.CoinLabel, r.coin_label, "CoinLabel")
      assert.equals(Tokens.Z.HUD_BG, env.nodes.HealthBar_bg.LocalZOrder)
      assert.equals(Tokens.Z.HUD_BG, env.nodes.CoinCapsule.LocalZOrder)
      assert.equals(Tokens.Z.HUD_CONTENT, env.nodes.CoinLabel.LocalZOrder)
      assert.equals(Tokens.Z.HUD_FLASH, env.nodes.FlashTop.LocalZOrder)

      local c = GameCfg.Vitals
      env.writer:update_vitals({ health = c.MaxHealth, max_health = c.MaxHealth, hunger = c.MaxHunger, max_hunger = c.MaxHunger })
      assert.equals(tostring(c.MaxHealth), env.nodes.HealthBar_label.Text)
      assert.equals(tostring(c.MaxHunger), env.nodes.HungerBar_label.Text)
      for _, label in ipairs({ env.nodes.HealthBar_label, env.nodes.HungerBar_label }) do
        assert.is_true(utf8.len(label.Text) * label.FontSize <= label.Size.x)
        assert.is_true(label.FontSize <= label.Size.y)
        assert.is_false(label.TouchEnabled)
        assert.is_false(label.SwallowTouchEnabled)
      end
      assert.is_false(Layout.overlaps(Host.rect_of(env.nodes.HealthBar_bg), Host.rect_of(env.nodes.HungerBar_bg)))
      assert.is_false(Layout.overlaps(Host.rect_of(env.nodes.HungerBar_bg), Host.rect_of(env.nodes.CoinCapsule)))
      env:dispose()
    end)
  end

  it("响应式同步血量/饥饿/金币，并在饥饿时闪烁红边与节流提醒、恢复后立刻熄灭", function()
    local env = mount_vitals(1080, { initial_now = 100 })
    local cfg = GameCfg.Vitals

    env.writer:update_vitals({ health = 150, max_health = 300, hunger = 50, max_hunger = 100 })
    env.writer:set_coin(42)
    assert.equals("EUILoadingBar", env.nodes.HealthBar.Kind)
    assert.equals("EUILoadingBar", env.nodes.HungerBar.Kind)
    assert.equals(50, env.nodes.HealthBar.Percent)
    assert.equals(50, env.nodes.HungerBar.Percent)
    assert.equals("150", env.nodes.HealthBar_label.Text)
    assert.equals("50", env.nodes.HungerBar_label.Text)
    assert.equals("42", env.nodes.CoinLabel.Text)
    for _, name in ipairs(FLASH_NAMES) do assert.is_false(env.nodes[name].Visible, name) end
    assert.equals(0, #env.notices)

    env:ingest("ItemBarState", { slots = {}, coin = 388 })
    assert.equals("388", env.nodes.CoinLabel.Text)

    -- 进入饥饿：闪红边并首次提醒；半周期翻转不重弹；超 WarnIntervalSec 再弹
    env.writer:update_vitals({ hunger = 0 })
    assert.same({ cfg.WarnText }, env.notices)
    local expected_on_100 = math.floor(100 / cfg.FlashPeriodSec) % 2 == 0
    assert.equals(expected_on_100, env.nodes.FlashTop.Visible)

    env:step(cfg.FlashPeriodSec, 100 + cfg.FlashPeriodSec)
    assert.equals(not expected_on_100, env.nodes.FlashTop.Visible)
    assert.equals(1, #env.notices)

    env:step(cfg.WarnIntervalSec, 100 + cfg.FlashPeriodSec + cfg.WarnIntervalSec)
    assert.equals(2, #env.notices)

    -- 恢复饥饿立即熄灭，再次饥饿立即提醒
    env.writer:update_vitals({ hunger = 30 })
    for _, name in ipairs(FLASH_NAMES) do assert.is_false(env.nodes[name].Visible, name) end
    env:step(cfg.WarnIntervalSec + 1, 100 + cfg.FlashPeriodSec + cfg.WarnIntervalSec * 2 + 1)
    assert.equals(2, #env.notices)

    env.writer:update_vitals({ hunger = 0 })
    assert.equals(3, #env.notices)
    env:dispose()
  end)

  it("濒死与死亡相位饥饿归零不闪红边、不弹饥饿提醒", function()
    local env = mount_vitals(1080, { initial_now = 100 })
    local cfg = GameCfg.Vitals

    env.writer:update_vitals({ health = 1, max_health = 300, hunger = 0, max_hunger = 100 })
    assert.equals(1, #env.notices)
    for _, name in ipairs(FLASH_NAMES) do assert.is_true(env.nodes[name].Visible, name) end

    for idx, phase in ipairs({ "downed", "dead" }) do
      env:ingest("SurvivalState", { phase = phase })
      for _, name in ipairs(FLASH_NAMES) do assert.is_false(env.nodes[name].Visible, name) end
      env:step(cfg.WarnIntervalSec + 1, 100 + idx * (cfg.WarnIntervalSec + 1))
      assert.equals(1, #env.notices)
    end

    env:ingest("SurvivalState", { phase = "alive" })
    for _, name in ipairs(FLASH_NAMES) do assert.is_true(env.nodes[name].Visible, name) end
    assert.equals(2, #env.notices)
    env:dispose()
  end)

  it("重连重置与销毁后全部动态节点零残留", function()
    local env = mount_vitals(1080)
    local first_batch = env:snapshot_created()
    -- 2*(bg+fill+icon+label) + 3*(CoinCapsule+CoinIcon+CoinLabel) + 4 FlashEdges + 2 SyncBanner = 17
    assert.equals(17, #first_batch)

    env.writer:reset_session("reconnect")
    env:assert_cleaned(first_batch, false, "重连后")
    assert.is_nil(env.nodes.CoinLabel.Destroyed)
    assert.equals("0", env.nodes.CoinLabel.Text)

    env:dispose()
    env:assert_cleaned(env.created, false, "卸载视图树后")
  end)

  it("分辨率读取兼容非 1080p，非法分辨率返回 nil 且视图不崩溃", function()
    local env = Host.mount({
      initial_now = 10, root_name = "ProxyRoot", height = 886, touch_default = false,
      hud = { MainHudVitalsView.spec() },
    })
    local layout_886 = MainHudLayout.compute({ width = 1920, height = 886, itemBarSlots = 8 })
    Host.assert_at(env.nodes.HealthBar_bg, layout_886.rects.HealthBar, "HealthBar_bg @886")
    Host.assert_at(env.nodes.CoinIcon, layout_886.rects.coin_icon, "CoinIcon @886")
    Host.assert_at(env.nodes.CoinLabel, layout_886.rects.coin_label, "CoinLabel @886")
    env.writer:set_coin(77)
    assert.equals("77", env.nodes.CoinLabel.Text)
    env:dispose()

    local env_fb = Host.mount({
      store = env.store, writer = env.writer, root_name = "FallbackRoot", touch_default = false,
      get_resolution = function() return { x = 0 / 0, y = 0 } end,
      hud = { MainHudVitalsView.spec() },
    })
    assert.is_nil(env_fb.nodes.HealthBar)
    env_fb:dispose()
  end)
end)
