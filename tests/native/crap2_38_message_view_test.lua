-- CRAP 切片 38：client/views/message_view.lua 的 MessageView.mount 拆出
-- message_text / visible_text / next_shown_text / project_message 后的行为契约。
-- 失败方式先列：
--   1. 同一文案连续两次投影被重复淡入（拆分后 fade_in 判定漏掉「与上次相同就不动」）；
--   2. 消息隐藏时不把基准文案清空，之后同一文案重新上屏不淡入；
--   3. 非表消息、无 text 字段、空串被当成可显示文案（visible_text 的两条拒绝路径）；
--   4. 投影只改数据不落到节点：toast/label 的 Visible、Text、Opacity 与裁决不一致；
--   5. 拆分后胶囊不再贴在 MainHudLayout 的 hint_primary 上，或标签退化成零尺寸。

local Eui = require("tests.support.eui_double")
local MainHudLayout = require("client.main_hud_layout")
local MessageView = require("client.views.message_view")

describe("顶部消息胶囊投影（crap2_38_message_view）", function()
  local saved_globals

  before_each(function()
    saved_globals = { Vector2 = rawget(_G, "Vector2"), Color = rawget(_G, "Color") }
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
  end)

  after_each(function()
    _G.Vector2 = saved_globals.Vector2
    _G.Color = saved_globals.Color
  end)

  -- 直接挂载：只要一个能记住 effect 回调的 scope 和最小 ctx，不走 Spoke 视图树。
  local function mount()
    local nodes, effects = {}, {}
    local scope = {
      effect = function(_, name, fn) effects[name] = fn end,
    }
    local ctx = {
      root_node = Eui.node({ Name = "UIRoot" }),
      store = { message = nil },
      create_node = function(_, kind, props)
        local node = Eui.node({
          Name = props.Name, Kind = kind, Parent = props.Parent,
          Visible = props.Visible, Text = props.Text, TouchEnabled = props.TouchEnabled,
        })
        for k, v in pairs(props) do
          if k ~= "Parent" and k ~= "Name" then node[k] = v end
        end
        nodes[node.Name] = node
        return node
      end,
    }
    MessageView.mount(scope, ctx, { get_resolution = function() return { x = 1920, y = 1080 } end })
    return { nodes = nodes, effects = effects }
  end

  -- 一次投影：effect 只经 es:d(ctx.store.message) 取消息，这里直接喂值。
  local function project(hud, message)
    hud.effects.MessageProjection({ d = function() return message end })
  end

  local function toast_and_label(hud)
    return hud.nodes.MessageToast, hud.nodes.LabelMessage
  end

  it("挂载即投影：无消息时胶囊与标签都隐藏且文案为空", function()
    local hud = mount()
    local toast, label = toast_and_label(hud)
    assert.is_not_nil(toast)
    assert.is_not_nil(label)

    project(hud, nil)
    assert.is_false(toast.Visible)
    assert.is_false(label.Visible)
    assert.equals("", label.Text)
  end)

  it("新文案上屏：可见、写文案并淡入到 0.92", function()
    local hud = mount()
    local toast, label = toast_and_label(hud)

    project(hud, { text = "成功钓到一条大鱼！" })
    assert.is_true(toast.Visible)
    assert.is_true(label.Visible)
    assert.equals("成功钓到一条大鱼！", label.Text)
    assert.equals(0.92, toast.Opacity)
  end)

  it("同一文案重复投影不重新淡入，换了文案才重新淡入", function()
    local hud = mount()
    local toast = toast_and_label(hud)

    project(hud, { text = "重复文案" })
    assert.equals(0.92, toast.Opacity)

    -- 手动打散不透明度：若重复投影误触发淡入会被拉回 0.92
    toast.Opacity = 0.4
    project(hud, { text = "重复文案" })
    assert.equals(0.4, toast.Opacity)

    project(hud, { text = "换一条文案" })
    assert.equals(0.92, toast.Opacity)
  end)

  it("隐藏后清空基准：同一文案重新上屏仍淡入", function()
    local hud = mount()
    local toast, label = toast_and_label(hud)

    project(hud, { text = "同一条文案" })
    toast.Opacity = 0.4

    project(hud, nil)
    assert.is_false(toast.Visible)
    assert.is_false(label.Visible)
    assert.equals("", label.Text)

    project(hud, { text = "同一条文案" })
    assert.is_true(label.Visible)
    assert.equals(0.92, toast.Opacity)
  end)

  it("非表消息与空串文案都不上屏", function()
    local hud = mount()
    local toast, label = toast_and_label(hud)

    project(hud, "纯字符串消息")
    assert.is_false(toast.Visible)
    assert.is_false(label.Visible)
    assert.equals("", label.Text)

    project(hud, { text = "" })
    assert.is_false(toast.Visible)
    assert.is_false(label.Visible)

    project(hud, { other = "没有 text 字段" })
    assert.is_false(toast.Visible)
  end)

  it("胶囊贴在 MainHudLayout 的 hint_primary 上且标签非零尺寸", function()
    local hud = mount()
    local toast, label = toast_and_label(hud)
    local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 0, reeling = false })
    local expect = layout.rects.hint_primary

    assert.same({ x = expect.x, y = expect.y }, { x = toast.Position.x, y = toast.Position.y })
    assert.same({ x = expect.w, y = expect.h }, { x = toast.Size.x, y = toast.Size.y })
    assert.is_true(label.Size.x > 0 and label.Size.y > 0)
    assert.is_false(toast.TouchEnabled)
    assert.is_false(label.TouchEnabled)
  end)
end)
