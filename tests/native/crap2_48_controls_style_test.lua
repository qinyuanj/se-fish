-- 切片 48：client/ui/controls.lua 的 set_button_style 拆出「解析变体样式」与「写回子标签外观」后的契约。
-- 守的是拆分前后必须一模一样的外部行为，先列会红的方式：
--   1. 未登记的变体名必须回落到 secondary，不能把按钮刷成无图/无色；
--   2. 读不到按钮宽高（Size 缺失或非表）时必须只写外观、不动子标签矩形，不能把 nil 写进去；
--   3. 变体要描边要写宽度/颜色/透明度，不要描边只关开关，且新节点上不留旧宽度；
--   4. 子标签查找抛错或根本没有子标签时，按钮自身三态图仍要写全，不能中途断掉；
--   5. 大号/紧凑/默认三档取图与安全九宫格 StretchArea 不能因为多一层函数而丢；
--   6. set_button_enabled 禁用要切 disabled 变体，启用只在给了 active_variant 时才切外观。
local Controls = require("client.ui.controls")
local Layout = require("client.ui.layout")
local Tokens = require("client.ui.tokens")

local LABEL = "LabelButtonText"
local A, C = Tokens.ASSET, Tokens.COLOR

-- 假按钮只提供本函数真正读写的字段（Size 与 FindFirstChild），
-- 用来构造真节点造不出的边界：读不到尺寸、查找时抛错、干脆没有子标签。
local function fake_button(opts)
  opts = opts or {}
  local node = {
    Name = "BtnFake",
    FindFirstChild = function(_, name, recursive)
      if opts.raise == true then
        error("FindFirstChild 在已销毁节点上被调用", 0)
      end
      if name ~= LABEL or recursive ~= false then
        return nil
      end
      return opts.label
    end,
  }
  if opts.raise_size == true then
    -- 已销毁节点读 Size 会抛错，走 pcall 兜底分支。
    setmetatable(node, {
      __index = function(_, key)
        if key == "Size" then
          error("节点已销毁", 0)
        end
        return nil
      end,
    })
  else
    node.Size = opts.size
  end
  return node
end

local function fake_label()
  return { Name = LABEL, Text = "确定" }
end

-- 与 set_button_style 里同样的「整块按钮矩形」口径，喂给 Layout.apply 复用已登记的内边距。
local function full_rect(size)
  return { x = size.x / 2, y = size.y / 2, w = size.x, h = size.y }
end

local function sub_of(button)
  return button:FindFirstChild(LABEL, false)
end

describe("按钮外观变体与子标签写回（切片 48 拆分后）", function()
  it("按钮为 nil 时直接返回，不碰任何节点", function()
    assert.is_nil(Controls.set_button_style(nil, "gold"))
  end)

  it("未登记的变体名回落到 secondary 的三态图、三态色与文本外观", function()
    local size = { x = 200, y = 64 }
    local known = fake_button({ size = size, label = fake_label() })
    local unknown = fake_button({ size = size, label = fake_label() })
    Controls.set_button_style(known, "secondary")
    Controls.set_button_style(unknown, "not_a_variant_48")
    for _, key in ipairs({
      "NormalImage", "PressImage", "DisableImage",
      "ButtonNormalColor", "ButtonPressColor", "ButtonDisableColor",
    }) do
      assert.same(known[key], unknown[key])
    end
    local sub_known, sub_unknown = sub_of(known), sub_of(unknown)
    assert.same(Tokens.color(C.WHITE), sub_unknown.TextColor)
    assert.same(sub_known.TextColor, sub_unknown.TextColor)
    assert.same(sub_known.Font, sub_unknown.Font)
    assert.same(Tokens.font(true), sub_unknown.Font)
    assert.is_true(sub_unknown.OutlineEnabled)
    assert.same(Tokens.color(C.OUTLINE_BLUE), sub_unknown.OutlineColor)
  end)

  it("按宽高选大号/紧凑/默认三档图，并照样写安全九宫格", function()
    local big = fake_button({ size = { x = 200, y = 64 } })
    Controls.set_button_style(big, "blue")
    assert.same(A.BTN_BLUE, big.NormalImage)
    assert.same(A.BTN_BLUE, big.PressImage)
    assert.same(A.BTN_DISABLED, big.DisableImage)

    local compact = fake_button({ size = { x = 120, y = 48 } })
    Controls.set_button_style(compact, "secondary")
    assert.same(A.BTN_SM_BLUE, compact.NormalImage)
    assert.same(A.BTN_SM_BLUE_PRESS, compact.PressImage)

    local standard = fake_button({ size = { x = 168, y = 48 } })
    Controls.set_button_style(standard, "secondary")
    assert.same(A.BTN_PILL_BLUE, standard.NormalImage)
    assert.same(A.BTN_PILL_BLUE_PRESS, standard.PressImage)
    assert.is_not_nil(standard.StretchArea)
  end)

  it("子标签矩形与 Layout.apply 用同一份内边距重排的结果一致", function()
    local size = { x = 240, y = 72 }
    local button = fake_button({ size = size, label = fake_label() })
    Controls.set_button_style(button, "gold")
    local sub = sub_of(button)
    assert.is_not_nil(sub.Position)
    assert.is_not_nil(sub.Size)
    local x, y, w, h = sub.Position.x, sub.Position.y, sub.Size.x, sub.Size.y
    assert.is_true(w <= size.x and h <= size.y)
    Layout.apply(button, full_rect(size))
    assert.same(x, sub.Position.x)
    assert.same(y, sub.Position.y)
    assert.same(w, sub.Size.x)
    assert.same(h, sub.Size.y)
  end)

  it("读不到按钮宽高时只写外观，子标签矩形保持不动", function()
    for _, size in ipairs({ "big", { x = 0, y = 0 } }) do
      local button = fake_button({ size = size, label = fake_label() })
      Controls.set_button_style(button, "tab")
      local sub = sub_of(button)
      assert.is_nil(sub.Position)
      assert.is_nil(sub.Size)
      assert.same(Tokens.color(C.TEXT_MUTED), sub.TextColor)
      assert.is_false(sub.OutlineEnabled)
    end
  end)

  it("缺 Size 或读 Size 抛错时，同样只写外观、不重排子标签", function()
    local missing = fake_button({ label = fake_label() })
    local raising = fake_button({ size = { x = 160, y = 48 }, raise_size = true, label = fake_label() })
    -- 引擎侧 Size 常是 userdata（file handle 同样无 x/y），取不到尺寸就不重排。
    local foreign = fake_button({ size = io.stdout, label = fake_label() })
    for _, button in ipairs({ missing, raising, foreign }) do
      Controls.set_button_style(button, "tab")
      local sub = sub_of(button)
      assert.is_nil(sub.Position)
      assert.is_nil(sub.Size)
      assert.same(Tokens.color(C.TEXT_MUTED), sub.TextColor)
      assert.same(Tokens.font(false), sub.Font)
    end
  end)

  it("变体要描边就写宽度颜色透明度，不要描边就只关开关", function()
    local danger = fake_button({ size = { x = 160, y = 48 }, label = fake_label() })
    Controls.set_button_style(danger, "danger")
    local sub = sub_of(danger)
    assert.is_true(sub.OutlineEnabled)
    assert.same(2, sub.OutlineWidth)
    assert.same(0.85, sub.OutlineOpacity)
    assert.same(Tokens.color(C.OUTLINE_DARK), sub.OutlineColor)
    assert.same(Tokens.font(true), sub.Font)

    local tab = fake_button({ size = { x = 160, y = 48 }, label = fake_label() })
    Controls.set_button_style(tab, "tab")
    local tab_sub = sub_of(tab)
    assert.is_false(tab_sub.OutlineEnabled)
    assert.is_nil(tab_sub.OutlineWidth)
    assert.is_nil(tab_sub.OutlineOpacity)
    assert.is_nil(tab_sub.OutlineColor)
    assert.same(Tokens.font(false), tab_sub.Font)
  end)

  it("子标签查找抛错或没有子标签时，按钮三态图仍写全", function()
    local broken = fake_button({ size = { x = 160, y = 48 }, raise = true })
    Controls.set_button_style(broken, "tab_active")
    assert.same(A.BLOCK, broken.NormalImage)
    assert.same(A.BLOCK, broken.PressImage)
    assert.same(A.BLOCK, broken.DisableImage)
    assert.same(Tokens.color(C.MODAL_CARD_ACTIVE), broken.ButtonNormalColor)
    assert.same(Tokens.color(C.MODAL_CARD_PRESS), broken.ButtonPressColor)
    assert.same(Tokens.color(C.DISABLED), broken.ButtonDisableColor)

    local bare = fake_button({ size = { x = 160, y = 48 } })
    Controls.set_button_style(bare, "card")
    assert.same(A.BLOCK, bare.NormalImage)
    assert.same(Tokens.color(C.MODAL_CARD), bare.ButtonNormalColor)
  end)

  it("禁用切 disabled 变体，启用只在给了 active_variant 时才切外观", function()
    local size = { x = 160, y = 48 }
    local button = fake_button({ size = size, label = fake_label() })
    Controls.set_button_style(button, "card")
    Controls.set_button_enabled(button, false)
    assert.is_true(button.Disabled)
    assert.is_false(button.TouchEnabled)
    assert.same(A.BTN_DISABLED, button.NormalImage)
    assert.same(Tokens.color(C.TEXT_SOFT_WHITE), sub_of(button).TextColor)
    assert.is_false(button:FindFirstChild(LABEL, false).OutlineEnabled)

    Controls.set_button_enabled(button, true, "tab_active")
    assert.is_false(button.Disabled)
    assert.is_true(button.TouchEnabled)
    assert.same(Tokens.color(C.MODAL_CARD_ACTIVE), button.ButtonNormalColor)

    local fresh = fake_button({ size = size })
    Controls.set_button_enabled(fresh, true)
    assert.is_nil(fresh.NormalImage)
  end)
end)
