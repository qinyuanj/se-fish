-- 客户端收线覆盖层宿主入口契约。
-- 失败方式先列：
--   1. 上钩不挂载收线条、点击不上行聚合、进度下行不刷新显示；
--   2. 关闭、脱钩、上岸、濒死或根销毁后残留节点与监听；
--   3. 设备分辨率不按 options.get_resolution → services.get_device_resolution → 宿主 EUI 的顺序回退，宿主抛错被吞成静默 nil，或全部不可用时仍半建遮罩。

local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")
local ReelOverlayView = require("client.views.reel_overlay")

describe("客户端收线覆盖层宿主入口（#302）", function()
  Host.use_globals({ color_mode = "rgba" })

  local function mount(opts)
    opts = opts or {}
    local sent, closed, reel = {}, {}, {}
    local env = Host.mount({
      initial_now = 20,
      sent = sent,
      without_device_resolution = opts.without_device_resolution,
      get_resolution = opts.get_device_resolution,
      ui_coord = { reel = reel },
      overlays = { reel = ReelOverlayView.spec(opts.reel_options) },
      services = {
        send_reel = function(payload) sent[#sent + 1] = payload end,
        send_close = function(payload) closed[#closed + 1] = payload end,
      },
    })
    env.closed, env.reel = closed, reel
    return env
  end

  it("上钩才挂载收线条，点击经聚合上行，进度下行刷新显示", function()
    local env = mount()
    assert.is_nil(env:child("ReelMask"))
    env:ingest("CastState", { phase = "hooked", reelSession = "s1", castId = 1 })
    local mask = env:child("ReelMask")
    assert.are.equal("EUILayout", mask.Kind)
    assert.same({ x = 960, y = 540 }, { x = mask.Position.x, y = mask.Position.y })
    assert.are.equal("function", type(env.reel.click))

    env:ingest("ReelState", { action = "started", session = "s1", progress = 50 })
    assert.are.equal(50, env:child("ReelBar").Percent)
    assert.is_true(Eui.click(mask))
    env.clock:advance(0.1)
    assert.same({ { s = "s1", n = 1, q = 1 } }, env.sent)

    env:ingest("ReelState", { action = "progress", session = "s1", progress = 55, q = 1 })
    assert.are.equal(55, env:child("ReelBar").Percent)
    assert.are.equal("55%", env:child("ReelBar_label").Text)
    assert.are.equal("连续点击收线", env:child("HookHint").Text)
    assert.are.equal("结束收线", env:btn_text("BtnReelClose"))
    env:dispose()
  end)

  it("关闭、脱钩、上岸、濒死和根销毁都逆序释放节点与监听", function()
    local env = mount()
    env:ingest("CastState", { phase = "hooked", reelSession = "s1", castId = 1 })
    env:ingest("ReelState", { action = "started", session = "s1", progress = 50 })
    local close = env:child("BtnReelClose")
    assert.is_true(Eui.click(close))
    assert.are.same({ session = "s1" }, env.closed[1])
    assert.is_nil(env:child("ReelMask"))

    env:ingest("CastState", { phase = "hooked", reelSession = "s2", castId = 2 })
    env:ingest("ReelState", { action = "unhooked", session = "s2", progress = 0 })
    env:ingest("CastState", { phase = "unhooked" })
    assert.is_nil(env:child("ReelMask"))

    env:ingest("CastState", { phase = "hooked", reelSession = "s3", castId = 3 })
    env:ingest("SurvivalState", { phase = "downed" })
    assert.is_nil(env:child("ReelMask"))

    env:ingest("SurvivalState", { phase = "alive" })
    env:ingest("CastState", { phase = "hooked", reelSession = "s4", castId = 4 })
    assert.is_true(env:alive_count() > 0)
    env.root:Destroy()
    assert.are.equal(0, env:alive_count())
    assert.are.equal(0, close.OnClicked:Count())
  end)

  it("设备分辨率按 options → services → 宿主 EUI 依次回退，全部不可用时不建整层", function()
    local function host_game(eui_manager)
      return Host.mock_game_services({ Players = { LocalPlayer = { PlayerGui = { EuiManager = eui_manager } } } })
    end
    local cases = {
      {
        name = "options 注入优先", session = "r1", cast = 1,
        game = host_game({ GetDeviceResolution = function() return { x = 800, y = 600 } end }),
        opts = { get_device_resolution = function() return { x = 1920, y = 1080 } end, reel_options = { get_resolution = function() return { x = 1280, y = 720 } end } },
        size = { x = 1280, y = 720 },
      },
      {
        name = "options 抛错回退 services", session = "r2", cast = 2,
        opts = { get_device_resolution = function() return { x = 1600, y = 900 } end, reel_options = { get_resolution = function() error("options-broken") end } },
        size = { x = 1600, y = 900 }, log = "读取分辨率失败",
      },
      {
        name = "宿主 EUI 分辨率", session = "r3", cast = 3,
        game = host_game({ GetDeviceResolution = function() return { x = 1600, y = 900 } end }),
        opts = { get_device_resolution = function() return { x = 0, y = 0 } end },
        size = { x = 1600, y = 900 },
      },
      {
        name = "宿主 EUI 抛错不建整层", session = "r4", cast = 4,
        game = host_game({ GetDeviceResolution = function() error("eui-down") end }),
        opts = { without_device_resolution = true }, log = "读取宿主 EUI 分辨率失败",
      },
      {
        name = "无宿主无注入不建整层", session = "r5", cast = 5,
        game = Host.NIL,
        opts = { without_device_resolution = true }, log = "未获取到有效设备分辨率，返回 nil",
      },
    }

    for _, case in ipairs(cases) do
      local overrides = case.game ~= nil and { game = case.game } or {}
      Host.with_globals(overrides, function()
        local env
        local logs = Host.capture_print(function()
          env = mount(case.opts)
          env:ingest("CastState", { phase = "hooked", reelSession = case.session, castId = case.cast })
        end)
        local mask = env:child("ReelMask")
        if case.size then
          assert.is_not_nil(mask, case.name)
          assert.are.same(case.size, { x = mask.Size.x, y = mask.Size.y }, case.name)
        else
          assert.is_nil(mask, case.name)
        end
        if case.log then assert.matches(case.log, logs) end
        env:dispose()
      end)
    end
  end)
end)
