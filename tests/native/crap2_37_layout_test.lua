-- 切片 37：client.ui.layout 的 Layout.apply 拆分后的行为测试（拆分前后都必须通过）。
-- 失败方式先列：
--   1. node 或 r 为 nil 时照样写 Position/Size，把空矩形灌进节点；
--   2. 子标签查找抛错（FindFirstChild 报错）时整个 apply 崩掉，连带按钮自身矩形都没写；
--   3. 有子标签但没登记过内边距时用错默认值（w/h 阈值那套），或登记过却不按登记值重排；
--   4. 重排子标签时把按钮自身尺寸写歪。

local Layout = require("client.ui.layout")

local function assert_rect(node, expect, label)
  assert.is_not_nil(node.Position, label .. "：Position 缺失")
  assert.is_not_nil(node.Size, label .. "：Size 缺失")
  assert.same({ x = expect.x, y = expect.y }, { x = node.Position.x, y = node.Position.y }, label .. "：位置")
  assert.same({ x = expect.w, y = expect.h }, { x = node.Size.x, y = node.Size.y }, label .. "：尺寸")
end

describe("Layout.apply：节点矩形与按钮子标签安全区（切片 37）", function()
  it("node 为 nil 时原样返回 nil", function()
    assert.is_nil(Layout.apply(nil, { x = 1, y = 2, w = 3, h = 4 }))
  end)

  it("r 为 nil 时原样返回节点且不碰 Position/Size", function()
    local node = {}
    assert.same(node, Layout.apply(node, nil))
    assert.is_nil(node.Position)
    assert.is_nil(node.Size)
  end)

  it("普通节点（没有 FindFirstChild）只写自身矩形", function()
    local node = {}
    local r = { x = 10, y = 20, w = 100, h = 40 }
    assert.same(node, Layout.apply(node, r))
    assert_rect(node, r, "按钮自身")
  end)

  it("FindFirstChild 返回 nil 时不重排子标签", function()
    local node = {
      FindFirstChild = function(_, name, recursive)
        assert.same("LabelButtonText", name)
        assert.is_true(recursive == false)
        return nil
      end,
    }
    local r = { x = 0, y = 0, w = 200, h = 64 }
    assert.same(node, Layout.apply(node, r))
    assert_rect(node, r, "按钮自身")
  end)

  it("有子标签但未登记内边距时按默认阈值重排", function()
    local sub = {}
    local node = { FindFirstChild = function() return sub end }
    local r = { x = 0, y = 0, w = 80, h = 30 } -- w<96、h<40 → 默认 8 / 4
    Layout.apply(node, r)
    assert_rect(sub, Layout.button_label_rect(80, 30, nil, nil, 0), "子标签默认安全区")
    assert_rect(node, r, "按钮自身")
  end)

  it("登记过内边距时按登记值重排子标签", function()
    local sub = {}
    local node = { FindFirstChild = function() return sub end }
    Layout.set_button_label_metrics(node, 20, 9, 3)
    local r = { x = 5, y = 6, w = 200, h = 64 }
    Layout.apply(node, r)
    assert_rect(sub, Layout.button_label_rect(200, 64, 20, 9, 3), "子标签登记安全区")
    assert_rect(node, r, "按钮自身")
  end)

  it("子标签查找抛错时兜住异常，只写按钮自身矩形", function()
    local touched = false
    local sub = setmetatable({}, { __newindex = function() touched = true end })
    local node = {
      FindFirstChild = function()
        error("boom")
        return sub
      end,
    }
    local r = { x = 1, y = 1, w = 120, h = 48 }
    assert.same(node, Layout.apply(node, r))
    assert.is_false(touched, "查找抛错后不应再碰子标签")
    assert_rect(node, r, "按钮自身")
  end)
end)
