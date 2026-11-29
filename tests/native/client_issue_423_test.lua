local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local BlindboxView = require("client.views.blindbox_view")
local CompendiumView = require("client.views.compendium_view")
local Eui = require("tests.support.eui_double")

local function child(root, name)
  return root:FindFirstChild(name, true)
end

local function count_occurrences(text, needle)
  local count, pos = 0, 1
  while true do
    local found = string.find(text, needle, pos, true)
    if not found then return count end
    count = count + 1
    pos = found + #needle
  end
end

describe("Issue #423：盲盒跨面板持久序号与图鉴全服纪录去重前缀", function()
  local root, store, writer, view, sent, old_vector, old_color

  before_each(function()
    old_vector, old_color = rawget(_G, "Vector2"), rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    sent = { blindbox = {}, records = {} }
    store, writer = ClientStore.new()
    root = Eui.node({ Name = "UIRoot" })
    view = RootView.mount(root, store, {
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        send_blindbox = function(payload) sent.blindbox[#sent.blindbox + 1] = payload end,
        request_records = function(fish_id) sent.records[#sent.records + 1] = fish_id end,
      },
      modals = {
        blindbox = BlindboxView.modal_spec(),
        compendium = CompendiumView.modal_spec(),
      },
      create_node = function(kind, props)
        return Eui.node({
          Kind = kind,
          Name = props and props.Name,
          Parent = props and props.Parent,
          Visible = props and props.Visible ~= false,
          Text = props and (props.Text or props.ButtonText) or "",
          Position = props and props.Position,
          Size = props and props.Size,
          TouchEnabled = kind == "EUIButton",
        })
      end,
    })
  end)

  after_each(function()
    if view then view:dispose() end
    _G.Vector2, _G.Color = old_vector, old_color
  end)

  it("盲盒关闭重开面板后序号严格单调递增，重连后归位 seq=1", function()
    writer:open_modal("blindbox")
    local first_panel = child(root, "ScreenBlindbox")
    assert.is_not_nil(first_panel)

    Eui.click(child(root, "BtnBlindboxSingle"))
    assert.same({ action = "Draw", count = 1, seq = 1 }, sent.blindbox[1])

    writer:ingest_event("BlindboxResult", {
      ok = true,
      seq = 1,
      pityAfter = 1,
      operation = { id = "op-1" },
      draws = { { itemKey = "item7", itemName = "七号鱼饵" } },
    })

    writer:close_modal("blindbox")
    assert.is_true(first_panel.Destroyed)

    writer:open_modal("blindbox")
    local second_panel = child(root, "ScreenBlindbox")
    assert.is_not_nil(second_panel)

    Eui.click(child(root, "BtnBlindboxTen"))
    assert.same({ action = "Draw", count = 10, seq = 2 }, sent.blindbox[2])

    writer:ingest_event("BlindboxResult", {
      ok = true,
      seq = 2,
      pityAfter = 2,
      operation = { id = "op-2" },
      draws = { { itemKey = "item7", itemName = "七号鱼饵" } },
    })

    writer:close_modal("blindbox")
    assert.is_true(second_panel.Destroyed)

    writer:open_modal("blindbox")
    Eui.click(child(root, "BtnBlindboxSingle"))
    assert.same({ action = "Draw", count = 1, seq = 3 }, sent.blindbox[3])

    writer:reset_session("reconnect")
    writer:open_modal("blindbox")
    Eui.click(child(root, "BtnBlindboxSingle"))
    assert.same({ action = "Draw", count = 1, seq = 1 }, sent.blindbox[4])
  end)

  it("盲盒收到 State 回包带 highSeq 或 recovery.seq 时抬升会话序号", function()
    writer:open_modal("blindbox")
    writer:ingest_event("BlindboxResult", {
      ok = true,
      action = "State",
      pity = 2,
      highSeq = 5,
    })

    Eui.click(child(root, "BtnBlindboxSingle"))
    assert.same({ action = "Draw", count = 1, seq = 6 }, sent.blindbox[1])

    writer:ingest_event("BlindboxResult", {
      ok = true,
      seq = 6,
      pityAfter = 3,
      operation = { id = "op-6" },
      draws = { { itemKey = "item7" } },
    })

    writer:close_modal("blindbox")
    writer:open_modal("blindbox")
    writer:ingest_event("BlindboxResult", {
      ok = true,
      action = "State",
      pity = 3,
      recovery = { seq = 8, requestId = "tok:blindbox:8", reason = "pending" },
    })
    writer:ingest_event("BlindboxResult", {
      ok = true,
      seq = 8,
      pityAfter = 4,
      operation = { id = "op-8" },
      draws = { { itemKey = "item7" } },
    })

    Eui.click(child(root, "BtnBlindboxTen"))
    assert.same({ action = "Draw", count = 10, seq = 9 }, sent.blindbox[2])
  end)

  it("图鉴详情在未取得数据、尚无纪录、已有纪录及过期状态下均只显示单次全服纪录前缀", function()
    writer:open_modal("compendium")
    writer:ingest_event("CompendiumState", {
      state = "ready",
      unlocked = { bass = true },
      weights = { bass = 12.5 },
      total = 1,
    })
    Eui.click(child(root, "BtnCompendiumFish_bass"))

    -- 1. 初始未取得数据（record == nil）
    local detail_nil = child(root, "LabelCompendiumDetail").Text
    assert.is_nil(string.find(detail_nil, "全服纪录：全服纪录：", 1, true))
    assert.equals(1, count_occurrences(detail_nil, "全服纪录："))
    assert.matches("全服纪录：未取得数据", detail_nil, 1, true)

    -- 2. 服务不可用（unavailable）
    writer:ingest_event("RecordsState", { seq = 1, fishId = "bass", state = "unavailable" })
    local detail_unavail = child(root, "LabelCompendiumDetail").Text
    assert.is_nil(string.find(detail_unavail, "全服纪录：全服纪录：", 1, true))
    assert.equals(1, count_occurrences(detail_unavail, "全服纪录："))
    assert.matches("全服纪录：未取得数据", detail_unavail, 1, true)

    -- 3. 尚无纪录（missing）
    writer:ingest_event("RecordsState", { seq = 2, fishId = "bass", state = "missing" })
    local detail_missing = child(root, "LabelCompendiumDetail").Text
    assert.is_nil(string.find(detail_missing, "全服纪录：全服纪录：", 1, true))
    assert.equals(1, count_occurrences(detail_missing, "全服纪录："))
    assert.matches("全服纪录：未取得数据", detail_missing, 1, true)

    -- 4. 已有纪录（ok）
    writer:ingest_event("RecordsState", {
      seq = 3,
      fishId = "bass",
      state = "ok",
      weight = 20,
      holder = "纪录保持者",
      userId = 9,
    })
    local detail_ok = child(root, "LabelCompendiumDetail").Text
    assert.is_nil(string.find(detail_ok, "全服纪录：全服纪录：", 1, true))
    assert.equals(1, count_occurrences(detail_ok, "全服纪录："))
    assert.matches("全服纪录：20.00 kg（纪录保持者）", detail_ok, 1, true)

    -- 5. 已有纪录带过期标记（ok + stale）
    writer:ingest_event("RecordsState", {
      seq = 4,
      fishId = "bass",
      state = "ok",
      weight = 20,
      holder = "纪录保持者",
      userId = 9,
      stale = true,
    })
    local detail_stale = child(root, "LabelCompendiumDetail").Text
    assert.is_nil(string.find(detail_stale, "全服纪录：全服纪录：", 1, true))
    assert.equals(1, count_occurrences(detail_stale, "全服纪录："))
    assert.matches("全服纪录：20.00 kg（纪录保持者）（数据可能过期）", detail_stale, 1, true)
  end)
end)
