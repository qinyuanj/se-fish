-- 抽奖面板行为测试（CRAP 切片 21）。
-- 失败方式清单：未选中格位、可投注、不可投注（烤过）、失败回执（已知与未知原因）、
-- operation id 重复、seq 对不上的旧回执、回包超时、三轴依次定格、recovered 直出结果。
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local LotteryView = require("client.views.lottery_view")
local SpokeClock = require("common.spoke_clock")
local Eui = require("tests.support.eui_double")

local function child(root, name)
  return root:FindFirstChild(name, true)
end

local function premium_slots()
  return { { itemId = "item7", count = 1, mult = 1 } }
end

describe("抽奖面板：下注文案、结果文案与滚轴分段定格（CRAP 21）", function()
  local root, store, writer, view, clock, sent, oldVector2, oldColor

  before_each(function()
    oldVector2, oldColor = rawget(_G, "Vector2"), rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    sent = {}
    clock = SpokeClock.new(0)
    store, writer = ClientStore.new({ clock = clock })
    root = Eui.node({ Name = "UIRoot" })
    view = RootView.mount(root, store, {
      services = {
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        send_lottery = function(payload) table.insert(sent, payload) end,
      },
      hud = {},
      modals = { lottery = LotteryView.modal_spec() },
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
    _G.Vector2, _G.Color = oldVector2, oldColor
  end)

  it("未选中格位：下注行给出提示语，按钮不可点也不上行", function()
    writer:open_modal("lottery")
    assert.equals("请先在道具栏选中一件极品食物", child(root, "LabelLotteryBet").Text)
    assert.is_false(Eui.click(child(root, "BtnLotteryDraw")))
    assert.equals(0, #sent)
  end)

  it("选中极品食物：下注行带名称与估价，点击只上行 Draw，等待期间再点无效", function()
    writer:ingest_event("ItemBarState", { selectedSlot = 1, slots = premium_slots() })
    writer:open_modal("lottery")
    local bet = child(root, "LabelLotteryBet")
    assert.matches("极品罗非鱼", bet.Text)
    assert.matches("3", bet.Text)
    assert.is_true(Eui.click(child(root, "BtnLotteryDraw")))
    assert.same({ action = "Draw", slot = 1, seq = 1 }, sent[1])
    assert.is_false(Eui.click(child(root, "BtnLotteryDraw")))
    assert.equals(1, #sent)
  end)

  it("不可投注条目：下注行取失败原因，按钮禁用", function()
    writer:ingest_event("ItemBarState", { selectedSlot = 1, slots = { { itemId = "item7", cooked = 1 } } })
    writer:open_modal("lottery")
    assert.equals("烤过的物品不能抽奖", child(root, "LabelLotteryBet").Text)
    assert.is_false(Eui.click(child(root, "BtnLotteryDraw")))
    assert.equals(0, #sent)
  end)

  it("失败回执：按原因写提示并清等待，未知原因走兜底文案", function()
    writer:ingest_event("ItemBarState", { selectedSlot = 1, slots = premium_slots() })
    writer:open_modal("lottery")
    local label = child(root, "LabelLotteryResult")
    Eui.click(child(root, "BtnLotteryDraw"))
    writer:ingest_event("LotteryResult", { ok = false, reason = "range" })
    assert.equals("请靠近抽奖机", label.Text)
    assert.is_true(Eui.click(child(root, "BtnLotteryDraw")))
    assert.same({ action = "Draw", slot = 1, seq = 2 }, sent[2])
    writer:ingest_event("LotteryResult", { ok = false, reason = "weird" })
    assert.equals("抽奖失败，请稍后再试", label.Text)
  end)

  it("operation id 去重：同一单只处理一次；pair/triple/未中奖文案各自成句", function()
    writer:open_modal("lottery")
    local label = child(root, "LabelLotteryResult")
    writer:ingest_event("LotteryResult", {
      ok = true, recovered = true, operation = { id = 7 },
      axes = { 1, 2, 1 }, outcome = "pair", coins = 8, patternName = "鳄雀鳝",
    })
    assert.matches("×2", label.Text)
    assert.matches("8", label.Text)
    -- 同一单的重复回执被丢弃：即使换成 triple 也不改文案
    writer:ingest_event("LotteryResult", {
      ok = true, recovered = true, operation = { id = 7 },
      axes = { 1, 1, 1 }, outcome = "triple", patternName = "鳄雀鳝", prize = { name = "淬毒匕首" },
    })
    assert.matches("×2", label.Text)
    -- 新单 triple 且带回奖品名
    writer:ingest_event("LotteryResult", {
      ok = true, recovered = true, operation = { id = 8 },
      axes = { 3, 3, 3 }, outcome = "triple", patternName = "蟹老板", prize = { name = "淬毒匕首" },
    })
    assert.matches("淬毒匕首", label.Text)
    assert.equals("蟹老板", child(root, "LabelReelMiddle").Text)
    -- triple 但没带奖品：文案落到「大奖」
    writer:ingest_event("LotteryResult", {
      ok = true, recovered = true, operation = { id = 9 },
      axes = { 1, 1, 1 }, outcome = "triple",
    })
    assert.matches("大奖", label.Text)
    -- 未中奖：三滚轴仍按轴下标填图样，文案走兜底
    writer:ingest_event("LotteryResult", {
      ok = true, recovered = true, operation = { id = 10 },
      axes = { 1, 2, 3 }, outcome = "none",
    })
    assert.equals("未中奖，再接再厉", label.Text)
    assert.equals("鳄雀鳝", child(root, "LabelReelLeft").Text)
    assert.equals("小白龙", child(root, "LabelReelRight").Text)
    assert.equals("蟹老板", child(root, "LabelReelMiddle").Text)
  end)

  it("滚动：seq 对不上的旧回执丢弃，三轴按 AxisOrder 依次定格后才出结果", function()
    writer:ingest_event("ItemBarState", { selectedSlot = 1, slots = premium_slots() })
    writer:open_modal("lottery")
    local label = child(root, "LabelLotteryResult")
    Eui.click(child(root, "BtnLotteryDraw"))
    -- 还在等待，seq 对不上的回执丢弃
    writer:ingest_event("LotteryResult", { ok = true, seq = 99, axes = { 1, 1, 1 }, outcome = "pair", coins = 1 })
    assert.equals("", label.Text)
    -- 不带 seq 的回执照常处理：进入滚动
    writer:ingest_event("LotteryResult", { ok = true, axes = { 1, 2, 1 }, outcome = "pair", coins = 8, patternName = "鳄雀鳝" })
    assert.equals("抽奖中…", label.Text)
    clock:advance(0.1)
    assert.equals("抽奖中…", label.Text)
    assert.equals("?", child(root, "LabelReelLeft").Text)
    clock:advance(2.9)
    assert.equals("鳄雀鳝", child(root, "LabelReelLeft").Text)
    assert.equals("?", child(root, "LabelReelRight").Text)
    clock:advance(0.5)
    assert.equals("小白龙", child(root, "LabelReelRight").Text)
    clock:advance(0.5)
    assert.equals("鳄雀鳝", child(root, "LabelReelMiddle").Text)
    assert.matches("8", label.Text)
  end)

  it("回包超时：到点清等待并恢复按钮，再按下发的是下一个 seq", function()
    writer:ingest_event("ItemBarState", { selectedSlot = 1, slots = premium_slots() })
    writer:open_modal("lottery")
    Eui.click(child(root, "BtnLotteryDraw"))
    assert.is_false(Eui.click(child(root, "BtnLotteryDraw")))
    clock:advance(1.0)
    assert.is_false(Eui.click(child(root, "BtnLotteryDraw")))
    clock:advance(4.5)
    assert.is_true(Eui.click(child(root, "BtnLotteryDraw")))
    assert.same({ action = "Draw", slot = 1, seq = 2 }, sent[2])
  end)
end)
