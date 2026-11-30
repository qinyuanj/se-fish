-- 切片 33：client/views/compendium_view.lua 的 refresh_header / CompendiumBehavior.refresh 拆成局部函数后的契约。
-- 既有 tests/native/spec/13_compendium_grade_filter_test.lua 守品级×分区正交、按钮不重叠与右侧详情；
-- 这里守它没有覆盖的顶部与翻页：只有字面量 true 计入已收集、total 的容错、成就三态、页码文案、
-- 首尾区的翻页闸门，以及未选中行的文本随解锁态切换。
local GameCfg = require("common.game_cfg")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local CompendiumView = require("client.views.compendium_view")
local Eui = require("tests.support.eui_double")

local function child(root, name)
  return root:FindFirstChild(name, true)
end

local function btn_label_text(btn)
  local sub = btn:FindFirstChild("LabelButtonText", false)
  return sub and sub.Text
end

-- 图鉴总行数：把七区的条目数加起来，避免把 98 这种数字抄进测试。
local function total_rows()
  local count = 0
  for page = 1, #GameCfg.Zones do
    count = count + #CompendiumView.page_spec(page).entries
  end
  return count
end

-- 第 1 区里除默认选中项之外的第一个普通鱼（用来观察未选中行的文本与样式）。
local function another_normal_fish(exclude)
  for _, entry in ipairs(CompendiumView.page_spec(1).entries) do
    local fish = GameCfg.Fish[entry.id]
    if entry.id ~= exclude and fish.ZoneId == GameCfg.Zones[1].Id and fish.Grade == "normal" then
      return entry.id
    end
  end
  error("第 1 区没有第二个普通鱼，测试前提被改动了", 0)
end

describe("图鉴顶部摘要、成就与翻页（切片 33 拆分后）", function()
  local root, store, writer, view, oldVector, oldColor

  before_each(function()
    oldVector, oldColor = rawget(_G, "Vector2"), rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    store, writer = ClientStore.new()
    root = Eui.node({ Name = "UIRoot" })
    view = RootView.mount(root, store, {
      services = {
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        request_compendium = function() end,
        request_records = function() end,
      },
      hud = { CompendiumView.entry_spec() },
      modals = { compendium = CompendiumView.modal_spec() },
      create_node = function(kind, props)
        local n = Eui.node({
          Kind = kind,
          Name = props and props.Name,
          Parent = props and props.Parent,
          Visible = props and props.Visible,
          Text = props and props.Text,
          Position = props and props.Position,
          Size = props and props.Size,
          TouchEnabled = kind == "EUIButton",
        })
        if props and props.ButtonText ~= nil then
          n.ButtonText = props.ButtonText
        end
        return n
      end,
    })
  end)

  after_each(function()
    if view then view:dispose() end
    _G.Vector2, _G.Color = oldVector, oldColor
  end)

  local function open_panel()
    Eui.click(child(root, "BtnCompendiumEntry"))
    return child(root, "ScreenCompendium")
  end

  local function summary_text(panel)
    return child(panel, "LabelCompendiumSummary").Text
  end

  local function achievement_text(panel)
    return child(panel, "LabelCompendiumAchievement").Text
  end

  it("摘要与成就：只数字面量 true，total 容错回 0，成就按 state/completed 三态", function()
    local panel = open_panel()
    local rows = total_rows()

    -- 图鉴投影还没到（state ~= ready）：成就行说明暂不可用，计数器停在 0。
    assert.same(string.format("已收集 0/%d，累计钓取 0", rows), summary_text(panel))
    assert.same("通关成就：数据暂不可用", achievement_text(panel))

    -- 只有字面量 true 计入已收集："yes" / 1 / false 都不算。
    assert.is_true(writer:ingest_event("CompendiumState", {
      seq = 1,
      state = "ready",
      unlocked = { bass = true, eel = "yes", carp = 1, tilapia = false },
      total = 12,
      completed = false,
    }))
    assert.same(string.format("已收集 1/%d，累计钓取 12", rows), summary_text(panel))
    assert.same(GameCfg.Achievements.final.Name .. "：未完成", achievement_text(panel))

    -- 不带 total 时计数回落 0，completed 决定成就后缀。
    assert.is_true(writer:ingest_event("CompendiumState", { seq = 2, state = "ready", unlocked = {}, completed = true }))
    assert.same(string.format("已收集 0/%d，累计钓取 0", rows), summary_text(panel))
    assert.same(GameCfg.Achievements.final.Name .. "：已完成", achievement_text(panel))
  end)

  it("页码与翻页闸门：第 1 区上一个禁用，最后一个区下一个禁用", function()
    local panel = open_panel()
    local zones = GameCfg.Zones
    local page_info = child(panel, "LabelCompendiumPageInfo")
    local prev = child(panel, "BtnCompendiumPrevPage")
    local next_btn = child(panel, "BtnCompendiumNextPage")

    assert.same(string.format("第 1/%d 区 · %s", #zones, zones[1].Name), page_info.Text)
    assert.is_true(prev.Disabled)
    assert.is_false(prev.TouchEnabled)
    assert.is_false(next_btn.Disabled)
    assert.is_true(next_btn.TouchEnabled)

    Eui.click(child(panel, "BtnCompendiumPage_" .. tostring(#zones)))
    assert.same(string.format("第 %d/%d 区 · %s", #zones, #zones, zones[#zones].Name), page_info.Text)
    assert.is_false(prev.Disabled)
    assert.is_true(prev.TouchEnabled)
    assert.is_true(next_btn.Disabled)
    assert.is_false(next_btn.TouchEnabled)
  end)

  it("未选中行的文本随解锁态切换，选中行仍走详情", function()
    local panel = open_panel()
    local unlocked_id = another_normal_fish("bass")
    assert.is_true(writer:ingest_event("CompendiumState", {
      seq = 1,
      state = "ready",
      unlocked = { bass = true, [unlocked_id] = true },
      total = 2,
    }))

    assert.same(GameCfg.Fish.bass.Name, btn_label_text(child(panel, "BtnCompendiumFish_bass")))
    assert.same(GameCfg.Fish[unlocked_id].Name, btn_label_text(child(panel, "BtnCompendiumFish_" .. unlocked_id)))
    assert.matches(GameCfg.Fish.bass.Name, child(panel, "LabelCompendiumDetail").Text, 1, true)

    Eui.click(child(panel, "BtnCompendiumFish_" .. unlocked_id))
    for _, node in pairs(panel.children) do
      local id = tostring(node.Name):match("^BtnCompendiumFish_(.+)$")
      if id and not (id == "bass" or id == unlocked_id) then
        assert.same("？？？", btn_label_text(node), id .. " 未解锁行必须显示占位")
      end
    end
  end)
end)
