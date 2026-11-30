-- 收线覆盖层（reel_overlay_view）拆分后的行为覆盖。
-- 失败方式先列：
--   1. 进度文案未按 0.5 四舍五入取整，或数值/文案没变时仍每帧重写节点；
--   2. 会话判定放宽：关闭后的会话、非法 session 仍能重建显示；
--   3. 已上钩时挂载不进会话；controller 未按 options.controller → services.reel → 空表 的顺序取用；
--   4. 注入时钟非有限时仍上屏，或点击聚合在无时钟时误发。

local Eui = require("tests.support.eui_double")
local GameCfg = require("common.game_cfg")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local ReelOverlayView = require("client.views.reel_overlay_view")
local SpokeClock = require("common.spoke_clock")

local function child(env, name)
  return env.root:FindFirstChild(name, true)
end

local function mount(opts)
  opts = opts or {}
  local saved_vector, saved_color = rawget(_G, "Vector2"), rawget(_G, "Color")
  _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
  _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }

  local clock = SpokeClock.new(20)
  local store, writer = ClientStore.new({ clock = clock })
  local root = Eui.node({ Name = "UIRoot" })
  local env = {
    clock = clock, store = store, writer = writer, root = root,
    sent = {}, closed = {}, created = {}, reel = {},
    saved_vector = saved_vector, saved_color = saved_color,
  }
  local services = {
    now = opts.now or function() return clock.now() end,
    send_reel = function(payload) env.sent[#env.sent + 1] = payload end,
    send_close = function(payload) env.closed[#env.closed + 1] = payload end,
    get_device_resolution = function() return { x = 1920, y = 1080 } end,
  }
  if not opts.without_reel then
    services.reel = env.reel
  end
  if opts.pre_hook then
    writer:ingest_event("CastState", { phase = "hooked", reelSession = opts.pre_hook, castId = 1 })
  end
  env.view = RootView.mount(root, store, {
    services = services,
    overlays = { reel = ReelOverlayView.spec(opts.reel_options) },
    create_node = function(kind, props)
      local node = Eui.node({
        Kind = kind, Name = props and props.Name, Parent = props and props.Parent,
        Visible = props and props.Visible, Text = props and (props.Text or props.ButtonText) or "",
        Position = props and props.Position, Size = props and props.Size,
        TouchEnabled = kind == "EUIButton",
      })
      env.created[#env.created + 1] = node
      return node
    end,
  })
  function env:dispose()
    if self.view then
      self.view:dispose()
      self.view = nil
    end
    _G.Vector2, _G.Color = self.saved_vector, self.saved_color
  end
  return env
end

describe("客户端收线覆盖层（reel_overlay_view 拆分后）", function()
  it("进度文案按 0.5 四舍五入取整，数值与文案没变就不重写节点", function()
    local env = mount()
    assert.is_nil(child(env, "ReelMask"))

    env.writer:ingest_event("CastState", { phase = "hooked", reelSession = "s1", castId = 1 })
    assert.is_not_nil(child(env, "ReelMask"))
    env.writer:ingest_event("ReelInRE", { action = "started", session = "s1", progress = 50 })
    local mask = child(env, "ReelMask")
    assert.is_not_nil(mask)
    local bar = child(env, "ReelBar")
    assert.equals(50, bar.Percent)
    -- started：提示行取配置文案
    assert.equals(GameCfg.HookAlert.Text, child(env, "HookHint").Text)

    -- 49.6 → 50%；49.2 → 49%
    env.writer:ingest_event("ReelInRE", { action = "progress", session = "s1", progress = 49.6 })
    assert.equals(49.6, bar.Percent)
    assert.equals("收线 50%", child(env, "HookHint").Text)
    env.writer:ingest_event("ReelInRE", { action = "progress", session = "s1", progress = 49.2 })
    assert.equals("收线 49%", child(env, "HookHint").Text)

    -- 同值重发：条与文案都不再赋值（用哨兵观察是否被二次写入）
    child(env, "HookHint").Text = "哨兵"
    bar.Percent = -1
    env.writer:ingest_event("ReelInRE", { action = "progress", session = "s1", progress = 49.2 })
    assert.equals("哨兵", child(env, "HookHint").Text)
    assert.equals(-1, bar.Percent)

    -- 上岸：浮层收掉，文案判定走「鱼已上岸」分支
    env.writer:ingest_event("CastState", { phase = "landed" })
    assert.is_nil(child(env, "ReelMask"))
    env.clock:advance(0.05)
    assert.is_nil(child(env, "HookHint"))
    env:dispose()
  end)

  it("对不上当前会话或非法 session 的进度都被丢弃，关闭后浮层整层收掉", function()
    local env = mount()
    env.writer:ingest_event("CastState", { phase = "hooked", reelSession = "s1", castId = 1 })
    env.writer:ingest_event("ReelInRE", { action = "started", session = "s1", progress = 50 })
    local bar = child(env, "ReelBar")
    assert.is_not_nil(bar)
    assert.equals(50, bar.Percent)

    -- 1) 别的会话的 progress：不命中当前会话，显示原样不动
    env.writer:ingest_event("ReelInRE", { action = "progress", session = "sX", progress = 90 })
    assert.equals(50, bar.Percent)
    assert.equals(GameCfg.HookAlert.Text, child(env, "HookHint").Text)

    -- 2) 非法 session 的 started：set_session 拒绝，不切会话也不改显示
    env.writer:ingest_event("ReelInRE", { action = "started", session = 0, progress = 10 })
    assert.equals(50, bar.Percent)
    env.writer:ingest_event("ReelInRE", { action = "started", session = "", progress = 10 })
    assert.equals(50, bar.Percent)
    assert.equals(0, #env.sent)

    -- 3) 关掉收线：整层销毁并上行关闭
    assert.is_true(Eui.click(child(env, "BtnReelClose")))
    assert.equals(1, #env.closed)
    assert.equals("s1", env.closed[1].session)
    assert.is_nil(child(env, "ReelMask"))
    assert.is_nil(child(env, "ReelPanel"))

    -- 4) 换新会话重新上钩仍然可以重新上屏
    env.writer:ingest_event("CastState", { phase = "hooked", reelSession = "s2", castId = 2 })
    assert.is_not_nil(child(env, "ReelMask"))
    env.writer:ingest_event("ReelInRE", { action = "started", session = "s2", progress = 20 })
    assert.equals(20, child(env, "ReelBar").Percent)
    env:dispose()
  end)

  it("注入时钟非有限时不建插值显示，但仍按权威值上屏且不误发聚合", function()
    local env = mount({ now = function() return 0 / 0 end })
    env.writer:ingest_event("CastState", { phase = "hooked", reelSession = "s9", castId = 2 })
    env.writer:ingest_event("ReelInRE", { action = "started", session = "s9", progress = 30 })
    local bar = child(env, "ReelBar")
    assert.is_not_nil(bar)
    assert.equals(30, bar.Percent)
    assert.equals(GameCfg.HookAlert.Text, child(env, "HookHint").Text)

    env.writer:ingest_event("ReelInRE", { action = "progress", session = "s9", progress = 30.4 })
    assert.equals(30.4, bar.Percent)
    assert.equals("收线 30%", child(env, "HookHint").Text)

    env.clock:advance(0.1)
    assert.equals(0, #env.sent)
    env:dispose()
  end)

  it("已上钩时挂载即进会话；controller 按 options.controller → services.reel → 空表 取用", function()
    -- 1) 上钩后挂载：直接进会话并建层，services.reel 被接管
    local hooked = mount({ pre_hook = "s7" })
    assert.is_not_nil(child(hooked, "ReelMask"))
    assert.equals(GameCfg.ReelIn.Initial, child(hooked, "ReelBar").Percent)
    assert.equals("function", type(hooked.reel.click))
    hooked:dispose()

    -- 2) options.controller 优先，services.reel 不被接管
    local custom = {}
    local with_ctrl = mount({ pre_hook = "s8", reel_options = { controller = custom } })
    assert.is_not_nil(child(with_ctrl, "ReelMask"))
    assert.equals("function", type(custom.click))
    assert.equals("function", type(custom.close))
    assert.is_nil(with_ctrl.reel.click)
    with_ctrl:dispose()

    -- 3) 既无 controller 也无 services.reel：退回空表，点击仍走遮罩自身回调上行
    local bare = mount({ pre_hook = "s10", without_reel = true })
    local mask = child(bare, "ReelMask")
    assert.is_not_nil(mask)
    assert.is_nil(bare.reel.click)
    assert.is_true(Eui.click(mask))
    bare.clock:advance(0.1)
    assert.equals(1, #bare.sent)
    assert.equals("s10", bare.sent[1].s)
    bare:dispose()
  end)
end)
