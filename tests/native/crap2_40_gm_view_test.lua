-- 切片 40：client.views.gm_view 的 GM 回包投影补测（CRAP 第二轮清零）。
-- 先列失败方式：
--   1. 成功回包没拼出「服务端确认：<动作> 成功」，或动作缺失时没退回「操作」；
--   2. 失败回包没拼出「操作失败：<原因>」，或原因缺失时没退回「请求未通过」；
--   3. 带 damage 时没追加「，伤害=N」；
--   4. snapshot.coin / snapshot.upgrade_level 没回填输入框，或 status.slot 没回填；
--   5. snapshot 缺失、不是 table 或缺字段时崩溃或把输入框写坏。
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local GMView = require("client.views.gm_view")
local Eui = require("tests.support.eui_double")

local function child(root, name)
  return root:FindFirstChild(name, true)
end

describe("GM 回包投影（slice-40）", function()
  local root, store, writer, view, old_vector, old_color

  before_each(function()
    old_vector, old_color = rawget(_G, "Vector2"), rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    store, writer = ClientStore.new()
    root = Eui.node({ Name = "UIRoot" })
    view = RootView.mount(root, store, {
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        send_gm = function() end,
      },
      modals = { gm = GMView.modal_spec() },
      create_node = function(kind, props)
        return Eui.node({
          Kind = kind,
          Name = props and props.Name,
          Parent = props and props.Parent,
          Visible = props and props.Visible,
          Text = props and props.Text,
          ButtonText = props and props.ButtonText,
          Position = props and props.Position,
          Size = props and props.Size,
          Color = props and props.Color,
          TouchEnabled = kind == "EUIButton",
        })
      end,
    })
    writer:open_modal("gm")
  end)

  after_each(function()
    if view then view:dispose() end
    _G.Vector2, _G.Color = old_vector, old_color
  end)

  it("成功回包拼出确认文案并在带伤害时追加后缀", function()
    writer:ingest_event("GMResult", { ok = true, action = "Coin", damage = 7 })
    assert.same("服务端确认：Coin 成功，伤害=7", child(root, "LabelGMResult").Text)
  end)

  it("成功回包缺动作时退回「操作」，失败回包缺原因时退回「请求未通过」", function()
    writer:ingest_event("GMResult", { ok = true })
    assert.same("服务端确认：操作 成功", child(root, "LabelGMResult").Text)
    writer:ingest_event("GMResult", { ok = false })
    assert.same("操作失败：请求未通过", child(root, "LabelGMResult").Text)
    writer:ingest_event("GMResult", { ok = false, reason = "数量不足" })
    assert.same("操作失败：数量不足", child(root, "LabelGMResult").Text)
  end)

  it("快照回填金币、强化等级与存档槽", function()
    writer:ingest_event("GMResult", {
      ok = true,
      action = "Coin",
      snapshot = { coin = 123, upgrade_level = 4 },
      status = { slot = 2 },
    })
    assert.same("123", child(root, "GMInput_coin").Text)
    assert.same("4", child(root, "GMInput_upgrade_level").Text)
    assert.same("2", child(root, "GMInput_slot").Text)
  end)

  it("快照缺失或不是 table 时不动输入框，缺 slot 时只回填有的字段", function()
    writer:ingest_event("GMResult", {
      ok = true,
      action = "Coin",
      snapshot = { coin = 50, upgrade_level = 1 },
      status = { slot = 3 },
    })
    writer:ingest_event("GMResult", { ok = false, snapshot = "bad" })
    assert.same("50", child(root, "GMInput_coin").Text)
    assert.same("1", child(root, "GMInput_upgrade_level").Text)
    assert.same("3", child(root, "GMInput_slot").Text)
    writer:ingest_event("GMResult", { ok = true, snapshot = { coin = 60 }, status = {} })
    assert.same("60", child(root, "GMInput_coin").Text)
    assert.same("1", child(root, "GMInput_upgrade_level").Text)
    assert.same("3", child(root, "GMInput_slot").Text)
  end)
end)
