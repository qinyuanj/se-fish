local GameCfg = require("common.rules.game_cfg")
local CompendiumView = require("client.views.compendium")
local UnifiedMenuView = require("client.views.unified_menu")
local GuideView = require("client.views.guide")
local MessageView = require("client.views.message")
local StoryView = require("client.views.story")
local GMView = require("client.views.gm")
local Host = require("tests.support.client_hud_host")

describe("客户端图鉴纪录与剩余模态宿主入口（#315）", function()
  Host.use_globals()
  local env, sent

  before_each(function()
    sent = { compendium = 0, records = {}, story = {}, gm = {} }
    env = Host.mount({
      services = {
        request_compendium = function() sent.compendium = sent.compendium + 1 end,
        request_records = function(fishId) sent.records[#sent.records + 1] = fishId end,
        send_story = function(payload) sent.story[#sent.story + 1] = payload end,
        send_gm = function(payload) sent.gm[#sent.gm + 1] = payload end,
      },
      hud = { CompendiumView.entry_spec(), GuideView.spec(), MessageView.spec() },
      modals = {
        menu = UnifiedMenuView.modal_spec(),
        compendium = CompendiumView.modal_spec(),
        story = StoryView.modal_spec(),
        gm = GMView.modal_spec(),
      },
    })
  end)

  after_each(function()
    if env then env:dispose() env = nil end
  end)

  -- 13-07 / 13-08：五项详情、真实保持者与未取得数据。
  it("图鉴七页九十八项展示个人最大重量与真实全服纪录", function()
    env:click("BtnCompendiumEntry")
    assert.same(1, sent.compendium)
    assert.is_not_nil(env:child("PanelUnifiedMenu"))
    local scroll = env:child("CompendiumScrollList")
    assert.is_not_nil(scroll)
    local count = 0
    for _, node in pairs(scroll.children) do
      if tostring(node.Name):match("^CompendiumRow_") then count = count + 1 end
    end
    assert.same(98, count)

    env:ingest("CompendiumState", { state = "ready", unlocked = { bass = true }, catches = { bass = 2 }, weights = { bass = 12.5 }, total = 2 })
    env:click("BtnCompendiumFish_bass")
    assert.same("bass", sent.records[#sent.records])
    env:ingest("RecordsState", { state = "ok", fishId = "bass", weight = 20, holder = "纪录保持者", userId = 9 })
    local detail = env:child("LabelCompendiumDetail").Text
    for _, text in ipairs({ "鲈鱼", "品级", "钓鱼区", "12.5", "20", "纪录保持者" }) do assert.matches(text, detail) end
    env:ingest("RecordsState", { state = "missing", fishId = "carp" })
    assert.matches("20", env:child("LabelCompendiumDetail").Text)
    env:ingest("RecordsState", { state = "unavailable", fishId = "bass" })
    assert.matches("未取得数据", env:child("LabelCompendiumDetail").Text)
  end)

  it("任务和消息是 HUD 投影，剧情已读与 GM 操作只发上行意图", function()
    env:ingest("QuestState", { step = 1, count = 2, need = 5, text = "新手任务：拾取蚯蚓" })
    local quest_label = env:child("QuestLabel")
    assert.is_true(env:child("QuestToggle").Visible)
    assert.matches("拾取蚯蚓", quest_label.Text)
    assert.is_false(quest_label.Visible)
    env:click("QuestToggle")
    assert.is_true(quest_label.Visible)
    env:click("QuestToggle")
    assert.is_false(quest_label.Visible)

    env.writer:show_notice("拾取 5 只蚯蚓")
    assert.same("拾取 5 只蚯蚓", env:child("LabelMessage").Text)

    env:ingest("StoryNotice", { title = "开场", lines = { "欢迎来到钓场" }, read_key = "opening" })
    assert.is_not_nil(env:child("ScreenStory"))
    local story_title, story_body = env:child("DialogueTitle"), env:child("DialogueBody")
    assert.is_nil(story_title.Color)
    assert.is_not_nil(story_title.TextColor)
    assert.is_true(story_title.Position.y > story_body.Position.y and story_body.Position.y > env:child("BtnStoryConfirm").Position.y)
    env:click("BtnStoryConfirm")
    env:click("BtnStoryConfirm")
    assert.same({ action = "read", read_key = "opening" }, sent.story[1])
    env:ingest("StoryState", { read = true, read_key = "opening" })
    assert.is_nil(env:child("ScreenStory"))

    env.writer:open_modal("gm")
    env:click("BtnGMCoin")
    assert.same({ action = "Coin", amount = 100 }, sent.gm[1])
    env:ingest("GMResult", { ok = true, action = "Coin", target = 7 })
    assert.matches("成功", env:child("LabelGMResult").Text)
  end)

  it("切窗、关闭与根 UI 销毁都释放节点和事件连接", function()
    env.writer:open_modal("compendium")
    local compendium = env:child("PanelUnifiedMenu")
    env.writer:open_modal("gm")
    assert.is_true(compendium.Destroyed)
    local gm, button = env:child("ScreenGM"), env:child("BtnGMCoin")
    assert.same(1, button.OnClicked:Count())
    env.writer:close_modal("gm")
    env:assert_cleaned({ gm, button }, false, "关闭 GM")
    env.writer:open_modal("story", { title = "开场", lines = { "文本" }, read_key = "opening" })
    local story = env:child("ScreenStory")
    env.root:Destroy()
    assert.is_true(story.Destroyed)
    assert.same(0, env.root.Destroying:Count())
  end)

  it("盲盒不伪造重量，迟到图鉴与纪录快照不能回滚新状态", function()
    env.writer:open_modal("compendium")
    assert.is_true(env:ingest("CompendiumState", { seq = 2, state = "ready", unlocked = { bass = true }, weights = {}, catches = {}, total = 0, completed = true }))
    assert.is_false(env:ingest("CompendiumState", { seq = 1, state = "ready", unlocked = {}, weights = {}, catches = {}, total = 0 }))
    assert.matches("已收集 1/98", env:child("LabelCompendiumSummary").Text, 1, true)
    assert.matches("已完成", env:child("LabelCompendiumAchievement").Text, 1, true)
    assert.is_false(env:ingest("CompendiumState", { seq = 3, unlocked = true, weights = {} }))
    env:click("BtnCompendiumFish_bass")
    assert.matches("尚未钓取", env:child("LabelCompendiumDetail").Text, 1, true)
    assert.is_true(env:ingest("RecordsState", { seq = 2, fishId = "bass", state = "ok", weight = 3, holder = "新" }))
    assert.is_false(env:ingest("RecordsState", { seq = 1, fishId = "bass", state = "missing" }))
    assert.matches("新", env:child("LabelCompendiumDetail").Text, 1, true)
  end)

  -- 13-17：纪录服务不可用时只展示明确的未取得数据。
  it("未取得数据与平台不可用同文案，过期真实纪录不泄漏缓存过期提示", function()
    env.writer:open_modal("compendium")
    env:click("BtnCompendiumFish_bass")
    for _, step in ipairs({
      { seq = 1, state = "missing", expect = "未取得数据" },
      { seq = 2, state = "unavailable", expect = "未取得数据" },
    }) do
      env:ingest("RecordsState", { seq = step.seq, fishId = "bass", state = step.state })
      assert.matches(step.expect, env:child("LabelCompendiumDetail").Text, 1, true)
    end
    env:ingest("RecordsState", { seq = 3, fishId = "bass", state = "ok", weight = 0.2, holder = "钓鱼佬", stale = true })
    local detail = env:child("LabelCompendiumDetail").Text
    assert.matches("钓鱼佬", detail, 1, true)
    assert.is_nil(string.find(detail, "数据可能过期", 1, true))
  end)

  it("GM 鱼类分页有边界，状态字段按上行意图发送并接收服务器快照", function()
    env.writer:open_modal("gm")
    assert.same(GameCfg.Fish.eel.Name, env:btn_text("BtnGMNextFish_1"))
    env:click("BtnGMNextFish_1")
    assert.same({ action = "NextFish", fishId = "eel" }, sent.gm[#sent.gm])
    env:click("BtnGMFishPrev")
    assert.matches("1/", env:child("LabelGMFishPage").Text, 1, true)
    env:click("BtnGMFishNext")
    assert.matches("2/", env:child("LabelGMFishPage").Text, 1, true)
    assert.is_true(#env:btn_text("BtnGMNextFish_1") > 0)
    env:child("GMInput_coin").Text = "0"
    env:child("GMInput_container").Text = "backpack"
    env:child("GMInput_index").Text = "2"
    env:click("BtnGMApplyState")
    assert.same({ action = "ApplyState", coin = 0, container = "backpack", index = 2 }, sent.gm[#sent.gm])
    env:ingest("GMResult", { ok = true, action = "GetState", snapshot = { coin = 0, upgrade_level = 3 }, status = { slot = "qa-one" } })
    assert.same("0", env:child("GMInput_coin").Text)
    assert.same("3", env:child("GMInput_upgrade_level").Text)
    assert.same("qa-one", env:child("GMInput_slot").Text)
  end)

  it("任务折叠跨快照保留，长文本在面板内换行", function()
    env:ingest("QuestState", { text = "12345678901234567890" })
    local label = env:child("QuestLabel")
    assert.matches("\n", label.Text)
    assert.is_false(label.Visible)
    env:click("QuestToggle")
    assert.is_true(label.Visible)
    env:ingest("QuestState", { text = "新的任务" })
    assert.is_true(label.Visible)
    assert.same("新的任务", label.Text)
    env:click("QuestToggle")
    assert.is_false(label.Visible)
  end)
end)
