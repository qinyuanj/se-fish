local GameCfg = require("common.game_cfg")
local ClientWorld = require("tests.support.economy_client")

-- crap2 slice-20：盲盒界面把 on_result_projection / result_text / free_slots 拆成局部函数后，
-- 回包投影、结果文案与空位判定必须保持原有可观察行为。断言只走界面节点文本、通知与上行请求。
describe("盲盒回包投影与文案（crap2 slice-20）", function()
  local env
  before_each(function() env = ClientWorld.new() end)
  after_each(function()
    if env then env:cleanup() end
    env = nil
  end)

  local function open() env:open("blindbox") end
  local function text() return env:child("LabelBlindboxResult").Text end
  local function pity() return env:child("LabelBlindboxPity").Text end
  local function single() return env:child("BtnBlindboxSingle") end

  it("逐行打保底与落地标签，缺 itemName 回落到 itemKey", function()
    open()
    env:ingest("BlindboxResult", {
      ok = true, seq = 1, pityAfter = 0, operation = { id = "op-tags" },
      draws = {
        { itemKey = "item1", itemName = "罗非鱼", guaranteed = true, landed = true },
        { itemKey = "item2", jackpot = true, landed = true },
        { itemKey = "item3" },
      },
    })
    assert.same("1. 罗非鱼（保底，落在地上）\n2. item2（大奖，落在地上）\n3. item3", text())
  end)

  it("待交付时落地标签换成待交付，并提示不要重复购买", function()
    open()
    env:ingest("BlindboxResult", {
      ok = true, seq = 1, pityAfter = 0, operation = { id = "op-pending" }, deliveryPending = true,
      draws = { { itemKey = "item9", landed = true } },
    })
    assert.same("1. item9（待交付）", text())
    assert.same("奖品已记录，落地交付待恢复；请稍后查看，勿重复购买", env.notices[#env.notices])
  end)

  it("落地溢出时按件数提示掉在地上", function()
    open()
    env:ingest("BlindboxResult", {
      ok = true, seq = 1, operation = { id = "op-ground" }, grounded = 2,
      draws = { { itemKey = "item1", landed = true } },
    })
    assert.same("背包已满：2 件物品落在面前地上，其他玩家可拾取", env.notices[#env.notices])
    assert.same("1. item1（落在地上）", text())
  end)

  it("空 draws 的成功回包给空文案，失败回包按原因表取文案", function()
    open()
    env:ingest("BlindboxResult", { ok = true, seq = 1, operation = { id = "op-empty" } })
    assert.same("", text())
    env:ingest("BlindboxResult", { ok = false, seq = 2, reason = "unavailable" })
    assert.same(GameCfg.Blindbox.UnavailableText, text())
    env:ingest("BlindboxResult", { ok = false, seq = 3, reason = "cancel" })
    assert.same("已取消购买", text())
    env:ingest("BlindboxResult", { ok = false, seq = 4, reason = "no-such-reason" })
    assert.same(GameCfg.Platform.UnavailableText, text())
  end)

  it("State 握手带 recovery 时接管序号并挂起，超时按原请求号查询", function()
    open()
    env:click("BtnBlindboxSingle")
    assert.same({ action = "Draw", count = 1, seq = 1 }, env.sent.blindbox[1])
    env:ingest("BlindboxResult", {
      ok = true, action = "State", pity = 2, recovery = { seq = 7, requestId = "req-7" },
    })
    assert.matches("已连续 2 次", pity())
    assert.is_false(single().TouchEnabled)
    env:step(GameCfg.Blindbox.ResultTimeoutSec)
    assert.same({ action = "Query", count = 1, seq = 7, requestId = "req-7" }, env.sent.blindbox[2])
  end)

  it("没有 operation 的回包不算重放，待交付标记变化也照常更新", function()
    open()
    env:ingest("BlindboxResult", { ok = true, seq = 1, draws = { { itemKey = "i1", itemName = "甲" } } })
    assert.same("1. 甲", text())
    env:ingest("BlindboxResult", { ok = true, seq = 2, draws = { { itemKey = "i2", itemName = "乙" } } })
    assert.same("1. 乙", text())
    env:ingest("BlindboxResult", { ok = true, seq = 3, operation = { id = "op-1" }, draws = { { itemKey = "i3", itemName = "丙" } } })
    assert.same("1. 丙", text())
    env:ingest("BlindboxResult", {
      ok = true, seq = 3, operation = { id = "op-1" }, deliveryPending = true,
      draws = { { itemKey = "i4", itemName = "丁" } },
    })
    assert.same("1. 丁", text())
  end)

  it("同一次交付的重放只解锁按钮，不覆盖结果文本", function()
    open()
    env:ingest("BlindboxResult", {
      ok = true, seq = 1, operation = { id = "op-9" }, draws = { { itemKey = "i1", itemName = "甲" } },
    })
    local notices = #env.notices
    env:ingest("BlindboxResult", {
      ok = true, seq = 1, operation = { id = "op-9" }, draws = { { itemKey = "i2", itemName = "乙" } },
    })
    assert.same("1. 甲", text())
    assert.same(notices, #env.notices)
    assert.is_true(single().TouchEnabled)
  end)

  it("快照结构不全时不算满，混合占用只数真空位", function()
    open()
    env:click("BtnBlindboxSingle")
    assert.same(1, #env.sent.blindbox)
    env:ingest("BlindboxResult", { ok = false, seq = 1, reason = "cancel" })

    env:bar({ slots = {} })
    env:click("BtnBlindboxSingle")
    assert.same(2, #env.sent.blindbox)
    env:ingest("BlindboxResult", { ok = false, seq = 2, reason = "cancel" })

    env:bar({ slotCount = 3, slots = { { count = 1 }, { count = 0 }, {} }, backpackCount = 2,
      backpack = { { count = 5 }, { count = 1 } } })
    env:click("BtnBlindboxSingle")
    assert.same(3, #env.sent.blindbox)
  end)

  it("空位不足时先要求二次确认，再点一次才发请求", function()
    open()
    env:bar({ slotCount = 1, slots = { { count = 1 } }, backpackCount = 1, backpack = { { count = 3 } } })
    env:click("BtnBlindboxSingle")
    assert.same(0, #env.sent.blindbox)
    assert.same(GameCfg.Blindbox.FullNoticeText, env.notices[#env.notices])
    assert.same(GameCfg.Blindbox.FullNoticeText .. "\n再点一次确认抽取", text())
    env:click("BtnBlindboxSingle")
    assert.same(1, #env.sent.blindbox)
    assert.same({ action = "Draw", count = 1, seq = 1 }, env.sent.blindbox[1])
  end)
end)
