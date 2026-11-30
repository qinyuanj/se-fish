-- CRAP 第 2 轮 slice-29：client/views/guide_view.lua 的 mount 拆分后：
--   resolve_layout   ← "分辨率缺失时不建点"
--   build_pieces     ← 所有用例都能拿到 QuestBackground / QuestLabel / QuestToggle
--   toggle_text      ← "折叠显示 ▶ 前缀、展开显示 ▼ 前缀" + "无任务时正文留空"
--   make_render      ← 同上的显隐、展开动画与收起
--   quest_is_visible ← "任务被隐藏或文案为空时不展示"
--   apply_quest      ← "任务投影到达后胶囊出现"

local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local GuideView = require("client.views.guide_view")

local function child(root, name)
    return root:FindFirstChild(name, true)
end

describe("任务引导条（#CRAP slice-29）", function()
    local oldVector, oldColor

    before_each(function()
        oldVector, oldColor = rawget(_G, "Vector2"), rawget(_G, "Color")
        _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
        _G.Color = { New = function(...) return { ... } end }
    end)

    after_each(function()
        _G.Vector2, _G.Color = oldVector, oldColor
    end)

    local function mount(resolution)
        local store, writer = ClientStore.new({ initial_now = 10 })
        local root = Eui.node({ Name = "UIRoot" })
        local view = RootView.mount(root, store, {
            services = {
                get_device_resolution = function() return resolution end,
                notify = function() end,
            },
            hud = { GuideView.spec() },
            create_node = function(kind, props)
                local node = Eui.node({
                    Kind = kind,
                    Name = props and props.Name,
                    Parent = props and props.Parent,
                    Visible = props and props.Visible,
                    Text = props and (props.Text or props.ButtonText) or "",
                    ButtonText = props and props.ButtonText,
                    Position = props and props.Position,
                    Size = props and props.Size,
                    Color = props and props.Color,
                    TouchEnabled = kind == "EUIButton",
                })
                return node
            end,
        })
        return { root = root, writer = writer, view = view }
    end

    it("分辨率缺失时不建点", function()
        local env = mount(nil)
        assert.is_nil(child(env.root, "QuestBackground"))
        assert.is_nil(child(env.root, "QuestToggle"))
        env.view:dispose()
    end)

    it("任务投影到达后胶囊出现，折叠显示 ▶、点击展开显示详情与 ▼", function()
        local env = mount({ x = 1920, y = 1080 })
        local toggle = child(env.root, "QuestToggle")
        local toggle_label = child(env.root, "QuestToggleLabel")
        local detail_bg = child(env.root, "QuestBackground")
        local detail = child(env.root, "QuestLabel")
        assert.is_not_nil(toggle)
        assert.is_not_nil(toggle_label)

        -- 没有任务时整体隐藏，直接点胶囊也不切换状态
        assert.is_false(toggle.Visible)
        toggle.OnClicked:Fire()
        assert.is_false(toggle.Visible)
        assert.is_false(detail_bg.Visible)

        env.writer:ingest_event("QuestState", { text = "新手任务：拾取 5 只蚯蚓并前往鱼塘抛竿" })
        assert.is_true(toggle.Visible)
        assert.is_true(toggle.TouchEnabled)
        assert.is_true(toggle_label.Visible)
        assert.is_truthy(toggle_label.Text:find("▶ ", 1, true))
        assert.is_false(detail_bg.Visible)
        assert.is_false(detail.Visible)

        -- 点击展开：背景与详情出现，前缀切成 ▼
        assert.is_true(Eui.click(toggle))
        assert.is_true(detail_bg.Visible)
        assert.is_true(detail.Visible)
        assert.is_truthy(toggle_label.Text:find("▼ ", 1, true))
        assert.is_truthy(detail.Text:find("蚯蚓", 1, true) ~= nil or detail.Text ~= "")

        -- 再点一次收起
        assert.is_true(Eui.click(toggle))
        assert.is_false(detail_bg.Visible)
        assert.is_false(detail.Visible)
        assert.is_truthy(toggle_label.Text:find("▶ ", 1, true))

        env.view:dispose()
    end)

    it("hud_visible=false、任务被隐藏或文案为空时整体收起并清空正文", function()
        local env = mount({ x = 1920, y = 1080 })
        local toggle = child(env.root, "QuestToggle")
        local toggle_label = child(env.root, "QuestToggleLabel")

        env.writer:set_hud_visible(false)
        env.writer:ingest_event("QuestState", { text = "关屏期间的任务" })
        assert.is_false(toggle.Visible)
        assert.is_false(toggle_label.Visible)
        assert.equal("", toggle_label.Text)

        env.writer:set_hud_visible(true)
        env.writer:ingest_event("QuestState", { text = "被隐藏的任务", hidden = true })
        assert.is_false(toggle.Visible)
        assert.equal("", toggle_label.Text)

        env.writer:ingest_event("QuestState", { text = "" })
        assert.is_false(toggle.Visible)

        env.writer:ingest_event("QuestState", { text = 123 })
        assert.is_false(toggle.Visible)

        env.writer:ingest_event("QuestState", { text = "重新出现的任务" })
        assert.is_true(toggle.Visible)

        env.view:dispose()
    end)
end)
