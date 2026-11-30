-- Primitives 切片 11 目标函数的行为测试（拆分前后都必须通过）。
-- 失败方式先列：
--   1. dismiss_mask 未用纯 EUILayout、中心点/尺寸算错，或 visible、swallow、z_order 默认值写反；
--   2. dismiss_mask 在回调不是函数、或替身缺事件字段时误接线，在有回调时又漏接线；
--   3. modal_backdrop 未用 EUIImage + MODAL_MASK、Opacity 未取 Tokens 默认值、触控与 z 未回写；
--   4. modal_backdrop 在 animate=false 时仍走补间，或 on_dismiss 非法时误接线；
--   5. resolution 在 options / services / 根节点三条来源与 x/X 两种字段名下取错值，或漏做正整数校验；
--   6. safe_stretch 未按 40% 钳制、尺寸未知时未回退原值、资产无元信息时未返回 nil；
--   7. image 的 StretchArea 四个分支（显式表 / 显式标量 / 自动 / 无）写错；
--   8. label 的对齐、描边开关、字体与 TextColor 写错，或漏禁触控与阴影。

local Eui = require("tests.support.eui_double")
local Layout = require("client.ui.layout")
local Primitives = require("client.ui.primitives")
local Tokens = require("client.ui.tokens")

local saved_globals = {}

local function clear_engine_globals()
  saved_globals = {}
  for _, name in ipairs({ "Vector2", "Vector3", "Vector4", "Color", "Enums" }) do
    saved_globals[name] = _G[name]
    _G[name] = nil
  end
end

local function restore_engine_globals()
  for name, value in pairs(saved_globals) do
    _G[name] = value
  end
  saved_globals = {}
end

-- 最小客户端 ctx 替身：create_node 只把构造参数写到节点上，connect 记录接线。
local function make_ctx()
  local ctx = { root_node = Eui.node({ Name = "root" }), connected = {} }
  function ctx.create_node(scope, kind, props)
    local node = Eui.node({ Name = props.Name or kind, Kind = kind })
    for key, value in pairs(props) do
      if key ~= "Name" then
        node[key] = value
      end
    end
    node.Kind = kind
    node.owner = scope
    return node
  end
  function ctx.connect(scope, signal, callback)
    ctx.connected[#ctx.connected + 1] = { signal = signal, callback = callback }
    return signal:Connect(callback)
  end
  return ctx
end

-- 缺事件字段的替身：EUI 某些层不带 OnClicked / OnTouchEnded 信号。
local function make_bare_ctx()
  local ctx = make_ctx()
  function ctx.create_node(scope, kind, props)
    local node = Eui.node({ Name = props.Name or kind, Kind = kind })
    node.OnClicked = nil
    node.OnTouchEnded = nil
    return node
  end
  return ctx
end

local function with_tween_stub(run)
  local original = Primitives.tween_fade_in
  local calls = {}
  Primitives.tween_fade_in = function(node, opacity, duration)
    calls[#calls + 1] = { node = node, opacity = opacity, duration = duration }
  end
  local ok, err = pcall(run, calls)
  Primitives.tween_fade_in = original
  if not ok then
    error(err, 0)
  end
  return calls
end

describe("Primitives.dismiss_mask", function()
  before_each(clear_engine_globals)
  after_each(restore_engine_globals)

  it("默认建纯 EUILayout 透明层并铺满屏幕", function()
    local ctx = make_ctx()
    local mask = Primitives.dismiss_mask("scope", ctx, { width = 1280, height = 720 })
    assert.are.equal("EUILayout", mask.Kind)
    assert.are.equal("mask_dismiss", mask.Name)
    assert.are.equal(ctx.root_node, mask.Parent)
    assert.is_true(mask.Visible)
    assert.is_true(mask.TouchEnabled)
    assert.is_true(mask.SwallowTouchEnabled)
    assert.are.equal(Tokens.Z.HUD_POPUP_MASK, mask.LocalZOrder)
    assert.same({ x = 640, y = 360 }, mask.Position)
    assert.same({ x = 1280, y = 720 }, mask.Size)
    assert.are.equal(0, #ctx.connected)
  end)

  it("显式 name、parent、visible、swallow、z_order 覆盖默认值", function()
    local ctx = make_ctx()
    local parent = Eui.node({ Name = "layer", Parent = ctx.root_node })
    local mask = Primitives.dismiss_mask("scope", ctx, {
      width = 100,
      height = 50,
      name = "custom_mask",
      parent = parent,
      visible = false,
      swallow = false,
      z_order = 7,
    })
    assert.are.equal("custom_mask", mask.Name)
    assert.are.equal(parent, mask.Parent)
    assert.are.equal(false, mask.Visible)
    assert.are.equal(false, mask.SwallowTouchEnabled)
    assert.are.equal(7, mask.LocalZOrder)
    assert.same({ x = 50, y = 25 }, mask.Position)
  end)

  it("回调是函数时接到 OnClicked 与 OnTouchEnded", function()
    local ctx = make_ctx()
    local hits = {}
    local mask = Primitives.dismiss_mask("scope", ctx, {
      width = 10,
      height = 10,
      on_click = function() hits[#hits + 1] = "click" end,
      on_touch_ended = function() hits[#hits + 1] = "touch" end,
    })
    assert.are.equal(2, #ctx.connected)
    mask.OnClicked:Fire()
    mask.OnTouchEnded:Fire()
    assert.same({ "click", "touch" }, hits)
  end)

  it("回调不是函数或事件字段缺失时不接线", function()
    local ctx = make_ctx()
    Primitives.dismiss_mask("scope", ctx, { width = 10, height = 10, on_click = "nope", on_touch_ended = 1 })
    assert.are.equal(0, #ctx.connected)

    local bare = make_bare_ctx()
    local mask = Primitives.dismiss_mask("scope", bare, {
      width = 10,
      height = 10,
      on_click = function() end,
      on_touch_ended = function() end,
    })
    assert.are.equal(0, #bare.connected)
    assert.is_nil(mask.OnClicked)
  end)
end)

describe("Primitives.modal_backdrop", function()
  before_each(clear_engine_globals)
  after_each(restore_engine_globals)

  it("默认遮罩用 MODAL_MASK 图、半透、吞触控并压在模态 z", function()
    local ctx = make_ctx()
    with_tween_stub(function(calls)
      local mask = Primitives.modal_backdrop("scope", ctx, { width = 800, height = 600 })
      assert.are.equal("EUIImage", mask.Kind)
      assert.are.equal("mask_modal", mask.Name)
      assert.are.equal(ctx.root_node, mask.Parent)
      assert.are.equal(Tokens.ASSET.MODAL_MASK, mask.Image)
      assert.are.equal(Tokens.OPACITY.MODAL_MASK, mask.Opacity)
      assert.is_true(mask.TouchEnabled)
      assert.is_true(mask.SwallowTouchEnabled)
      assert.are.equal(Tokens.Z.MODAL_MASK, mask.LocalZOrder)
      assert.same({ x = 400, y = 300 }, mask.Position)
      assert.same({ x = 800, y = 600 }, mask.Size)
      assert.are.equal(1, #calls)
      assert.are.equal(mask, calls[1].node)
      assert.are.equal(Tokens.OPACITY.MODAL_MASK, calls[1].opacity)
      assert.are.equal(Tokens.ANIM.FAST, calls[1].duration)
    end)
  end)

  it("animate=false 直接落不透明度，且不动画", function()
    local ctx = make_ctx()
    with_tween_stub(function(calls)
      local mask = Primitives.modal_backdrop("scope", ctx, {
        width = 100,
        height = 100,
        opacity = 0.25,
        z_order = 3,
        animate = false,
      })
      assert.are.equal(0.25, mask.Opacity)
      assert.are.equal(3, mask.LocalZOrder)
      assert.are.equal(0, #calls)
    end)
  end)

  it("on_dismiss 只在是函数时接到 OnClicked", function()
    local ctx = make_ctx()
    local fired = 0
    with_tween_stub(function()
      local mask = Primitives.modal_backdrop("scope", ctx, {
        width = 20,
        height = 20,
        on_dismiss = function() fired = fired + 1 end,
      })
      mask.OnClicked:Fire()
      assert.are.equal(1, fired)
    end)
    assert.are.equal(1, #ctx.connected)

    local bare = make_bare_ctx()
    local quiet = make_ctx()
    with_tween_stub(function()
      Primitives.modal_backdrop("scope", quiet, { width = 20, height = 20, on_dismiss = "nope" })
      Primitives.modal_backdrop("scope", bare, { width = 20, height = 20, on_dismiss = function() end })
    end)
    assert.are.equal(0, #quiet.connected)
    assert.are.equal(0, #bare.connected)
  end)
end)

describe("Primitives.resolution", function()
  before_each(clear_engine_globals)
  after_each(restore_engine_globals)

  it("优先采用 options.get_resolution", function()
    local got = Primitives.resolution({}, { get_resolution = function() return { x = 1280, y = 720 } end })
    assert.same({ x = 1280, y = 720 }, got)
  end)

  it("兼容大写 X、Y 字段", function()
    local got = Primitives.resolution({}, { get_resolution = function() return { X = 720, Y = 1280 } end })
    assert.same({ x = 720, y = 1280 }, got)
  end)

  it("注入解析器抛错时回退服务分辨率", function()
    local ctx = { services = { get_device_resolution = function() return { x = 1920, y = 1080 } end } }
    local got = Primitives.resolution(ctx, { get_resolution = function() error("boom") end })
    assert.same({ x = 1920, y = 1080 }, got)
  end)

  it("服务分辨率：函数优先 resolution 值兜底", function()
    local by_fn = { services = { resolution = function() return { x = 640, y = 360 } end } }
    assert.same({ x = 640, y = 360 }, Primitives.resolution(by_fn))
    local by_value = { services = { resolution = { x = 320, y = 240 } } }
    assert.same({ x = 320, y = 240 }, Primitives.resolution(by_value))
  end)

  it("服务缺失时用根节点 Size 兜底", function()
    local ctx = { root_node = { Size = { x = 960, y = 540 } } }
    assert.same({ x = 960, y = 540 }, Primitives.resolution(ctx))
    local throwing = { root_node = setmetatable({}, { __index = function() error("no Size") end }) }
    assert.is_nil(Primitives.resolution(throwing))
  end)

  it("非法或缺失来源一律返回 nil", function()
    assert.is_nil(Primitives.resolution(nil))
    assert.is_nil(Primitives.resolution({}))
    assert.is_nil(Primitives.resolution({}, { get_resolution = function() return { x = 0, y = 720 } end }))
    assert.is_nil(Primitives.resolution({}, { get_resolution = function() return { x = "1280", y = 720 } end }))
    assert.is_nil(Primitives.resolution({}, { get_resolution = function() return 12 end }))
    assert.is_nil(Primitives.resolution({}, { get_resolution = "not_a_function" }))
  end)
end)

describe("Primitives.safe_stretch", function()
  before_each(clear_engine_globals)
  after_each(restore_engine_globals)

  it("尺寸足够时保留自定义九宫格", function()
    local got = Primitives.safe_stretch(Tokens.ASSET.BTN_GOLD, 400, 300, { 24, 24, 36, 36 })
    assert.same({ x = 24, y = 24, z = 36, w = 36 }, got)
  end)

  it("尺寸不足时按 40% 单边上限钳制", function()
    assert.same({ x = 24, y = 24, z = 36, w = 36 },
      Primitives.safe_stretch(Tokens.ASSET.BTN_GOLD, 100, 100, { 24, 24, 36, 36 }))
    assert.same({ x = 20, y = 20, z = 24, w = 24 },
      Primitives.safe_stretch(nil, 60, 50, { 24, 24, 36, 36 }))
  end)

  it("尺寸未知或非正时回退原始值", function()
    assert.same({ x = 24, y = 24, z = 36, w = 36 }, Primitives.safe_stretch(nil, 0, nil, { 24, 24, 36, 36 }))
    assert.same({ x = 24, y = 24, z = 36, w = 36 }, Primitives.safe_stretch(nil, "wide", -5, { 24, 24, 36, 36 }))
  end)

  it("资产元信息里的九宫格参与钳制", function()
    assert.same({ x = 16, y = 16, z = 8, w = 8 }, Primitives.safe_stretch(Tokens.ASSET.BTN_SM_GOLD, 20, 40))
  end)

  it("无自定义且资产无九宫格时返回 nil", function()
    assert.is_nil(Primitives.safe_stretch(Tokens.ASSET.BLOCK, 200, 200))
    assert.is_nil(Primitives.safe_stretch(nil, 200, 200))
  end)
end)

describe("Primitives.image", function()
  before_each(clear_engine_globals)
  after_each(restore_engine_globals)

  it("默认走 BLOCK 占位图、全不透明、不抢触控", function()
    local ctx = make_ctx()
    local node = Primitives.image("scope", ctx, { rect = { x = 10, y = 20, w = 100, h = 50 } })
    assert.are.equal("EUIImage", node.Kind)
    assert.are.equal(Tokens.ASSET.BLOCK, node.Image)
    assert.are.equal(Tokens.OPACITY.SOLID, node.Opacity)
    assert.are.equal(0, node.LocalZOrder)
    assert.are.equal(false, node.TouchEnabled)
    assert.are.equal(false, node.SwallowTouchEnabled)
    assert.same({ x = 10, y = 20 }, node.Position)
    assert.same({ x = 100, y = 50 }, node.Size)
    assert.is_nil(node.StretchArea)
    assert.is_nil(node.Color)
  end)

  it("color、opacity、z_order 与触控开关生效", function()
    local ctx = make_ctx()
    local node = Primitives.image("scope", ctx, {
      rect = { x = 0, y = 0, w = 10, h = 10 },
      color = { 1, 2, 3, 4 },
      opacity = 0.5,
      z_order = 9,
      touch = true,
      swallow = true,
    })
    assert.same({ 1, 2, 3, 4 }, node.Color)
    assert.are.equal(0.5, node.Opacity)
    assert.are.equal(9, node.LocalZOrder)
    assert.is_true(node.TouchEnabled)
    assert.is_true(node.SwallowTouchEnabled)
  end)

  it("显式 stretch 表被钳制、标量 stretch 原样写入", function()
    local ctx = make_ctx()
    local clamped = Primitives.image("scope", ctx, {
      rect = { x = 0, y = 0, w = 60, h = 50 },
      image = Tokens.ASSET.BTN_GOLD,
      stretch = { 24, 24, 36, 36 },
    })
    assert.same({ x = 20, y = 20, z = 24, w = 24 }, clamped.StretchArea)
    local plain = Primitives.image("scope", ctx, { rect = { x = 0, y = 0, w = 60, h = 50 }, stretch = 0 })
    assert.are.equal(0, plain.StretchArea)
  end)

  it("未显式传 stretch 时按资产元信息自动钳制", function()
    local ctx = make_ctx()
    local auto = Primitives.image("scope", ctx, {
      rect = { x = 0, y = 0, w = 20, h = 40 },
      image = Tokens.ASSET.BTN_SM_GOLD,
    })
    assert.same({ x = 16, y = 16, z = 8, w = 8 }, auto.StretchArea)
  end)
end)

describe("Primitives.label", function()
  before_each(clear_engine_globals)
  after_each(restore_engine_globals)

  it("默认居中、圆体、无阴影无描边、禁触控", function()
    local ctx = make_ctx()
    local node = Primitives.label("scope", ctx, { rect = { x = 1, y = 2, w = 300, h = 40 }, text = "你好" })
    assert.are.equal("EUITextLabel", node.Kind)
    assert.are.equal("你好", node.Text)
    assert.are.equal(Tokens.color(Tokens.COLOR.TEXT_DARK), node.TextColor)
    assert.are.equal("YUANTI_REGULAR", node.Font)
    assert.are.equal(Layout.snap4(Tokens.FONT_SIZE.BODY, Tokens.FONT_SIZE.MICRO), node.FontSize)
    assert.are.equal(1, node.TextHorizontalAlignment)
    assert.are.equal(1, node.TextVerticalAlignment)
    assert.are.equal(false, node.ShadowEnabled)
    assert.are.equal(false, node.OutlineEnabled)
    assert.are.equal(false, node.TouchEnabled)
    assert.are.equal(false, node.SwallowTouchEnabled)
    assert.are.equal(0, node.LocalZOrder)
    assert.same({ x = 1, y = 2 }, node.Position)
    assert.same({ x = 300, y = 40 }, node.Size)
  end)

  it("对齐可指定，outline=true 时写描边四件套", function()
    local ctx = make_ctx()
    local node = Primitives.label("scope", ctx, {
      rect = { x = 0, y = 0, w = 100, h = 20 },
      align_x = 0,
      align_y = 2,
      outline = true,
      outline_width = 3,
      outline_color = { 5, 6, 7, 8 },
      outline_opacity = 0.5,
      bold = true,
      visible = false,
      z_order = 5,
    })
    assert.are.equal(0, node.TextHorizontalAlignment)
    assert.are.equal(2, node.TextVerticalAlignment)
    assert.are.equal(true, node.OutlineEnabled)
    assert.are.equal(3, node.OutlineWidth)
    assert.same({ 5, 6, 7, 8 }, node.OutlineColor)
    assert.are.equal(0.5, node.OutlineOpacity)
    assert.are.equal("YUANTI_BOLD", node.Font)
    assert.are.equal(false, node.Visible)
    assert.are.equal(5, node.LocalZOrder)
  end)

  it("缺省 name 时仍可建点，text 缺省为空串", function()
    local ctx = make_ctx()
    local node = Primitives.label("scope", ctx, { rect = { x = 0, y = 0, w = 10, h = 10 } })
    assert.are.equal("", node.Text)
    assert.is_nil(node.Color)
  end)
end)
