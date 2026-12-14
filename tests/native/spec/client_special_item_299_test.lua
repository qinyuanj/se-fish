local Host = require("tests.support.client_hud_host")
local MainHudActionButtonsView = require("client.views.main_hud_action_buttons")

describe("特殊道具统一视图宿主入口（#299）", function()
  Host.use_globals()

  it("风神之翼与哥斯拉状态下动作键切换，失败回执提示冷却，销毁后不再提示", function()
    local env = Host.mount({
      initial_now = 100,
      touch_default = false,
      hud = { MainHudActionButtonsView.spec() },
      services = { resolution = { x = 1920, y = 1080 } },
    })

    env:ingest("ItemBarState", { slotCount = 4, selectedSlot = 1, slots = { [1] = { itemId = "item169", count = 1 } } })
    env:ingest("SpecialItemState", { effect = "wings", airborne = false, breathRemaining = 0 })
    assert.equals("长按飞行", env.nodes.BtnItemActionLabel.Text)

    env:ingest("SpecialItemState", { effect = "godzilla", breathRemaining = 0 })
    assert.equals("原子吐息", env.nodes.BtnItemActionLabel.Text)
    env:ingest("SpecialItemResult", { ok = false, action = "breath", reason = "cooldown" })
    assert.same({ "原子吐息冷却中" }, env.notices)

    env.root:Destroy()
    env:ingest("SpecialItemResult", { ok = false, action = "breath", reason = "cooldown" })
    assert.same({ "原子吐息冷却中" }, env.notices)
  end)
end)
