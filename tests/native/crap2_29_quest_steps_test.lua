-- CRAP 第 2 轮 slice-29：common/quest_steps.lua 拆分出的局部函数与驱动用例的对应关系：
--   is_whole / valid_step / step_need ← "restore 对非表、越界步数与越界计数一律回到初始状态"
--   valid_count                      ← 同上（负数、非整数、已达所需次数）
--   is_seen_entry / restore_seen     ← "restore 还原合法存档，只保留字符串 id 且值为 true 的去重记录"
--   option_matches / matches_step    ← "apply 只在 Kind / ItemId / Category 全部对上时计数"
--   fact_units                       ← "apply 的 count 缺省或非法按 1 推进，小数向下取整"
--   advance_step                     ← "apply 攒满所需次数后步进到下一步并清零"

local QuestSteps = require("common.rules.quest_steps")

local STEPS = {
    { Kind = "PickBait", Text = "拾取鱼饵", Need = 3 },
    { Kind = "Catch", ItemId = "bass", Category = "fish", Text = "钓上鲈鱼", Need = 2 },
    { Kind = "Sell", Text = "卖掉鱼获" },
}

local function fresh()
    return QuestSteps.new()
end

describe("任务步骤存档还原（#CRAP slice-29）", function()
    it("restore 对非表、越界步数与越界计数一律回到初始状态", function()
        assert.same(fresh(), QuestSteps.restore(STEPS, nil))
        assert.same(fresh(), QuestSteps.restore(STEPS, "1/2"))
        -- 步数：非整数 / 0 / 跨过末步
        assert.same(fresh(), QuestSteps.restore(STEPS, { step = 1.5, count = 0 }))
        assert.same(fresh(), QuestSteps.restore(STEPS, { step = 0, count = 0 }))
        assert.same(fresh(), QuestSteps.restore(STEPS, { step = #STEPS + 2, count = 0 }))
        -- 计数：负数 / 非整数 / 已达该步所需次数
        assert.same(fresh(), QuestSteps.restore(STEPS, { step = 1, count = -1 }))
        assert.same(fresh(), QuestSteps.restore(STEPS, { step = 1, count = 0.5 }))
        assert.same(fresh(), QuestSteps.restore(STEPS, { step = 1, count = 3 }))
    end)

    it("restore 还原合法存档，只保留字符串 id 且值为 true 的去重记录", function()
        local state = QuestSteps.restore(STEPS, {
            step = 2,
            count = 1,
            seen = { ["evt-1"] = true, ["evt-2"] = false, [1] = true, ["evt-3"] = 1 },
        })
        assert.same({ step = 2, count = 1, seen = { ["evt-1"] = true } }, state)
    end)

    it("restore 接受停在末步之后（全部完成）的存档", function()
        local state = QuestSteps.restore(STEPS, { step = #STEPS + 1, count = 0, seen = {} })
        assert.same({ step = #STEPS + 1, count = 0, seen = {} }, state)
        assert.is_true(QuestSteps.done(STEPS, state))
    end)

    it("restore 对非表 seen 只回空表", function()
        local state = QuestSteps.restore(STEPS, { step = 1, count = 0, seen = "oops" })
        assert.same({}, state.seen)
    end)
end)

describe("任务事实推进（#CRAP slice-29）", function()
    it("apply 对缺 eventId 或重复 eventId 的事实不计账", function()
        local state = fresh()
        assert.is_false((QuestSteps.apply(STEPS, state, { kind = "PickBait" })))
        state = { step = 1, count = 0, seen = { ["evt-1"] = true } }
        assert.is_false((QuestSteps.apply(STEPS, state, { eventId = "evt-1", kind = "PickBait" })))
    end)

    it("apply 对已全部完成的步骤不再推进", function()
        local state = { step = #STEPS + 1, count = 0, seen = {} }
        assert.is_false((QuestSteps.apply(STEPS, state, { eventId = "evt-x", kind = "Sell" })))
    end)

    it("apply 只在 Kind / ItemId / Category 全部对上时计数", function()
        local state = { step = 2, count = 0, seen = {} }
        -- Kind 不符
        assert.is_false((QuestSteps.apply(STEPS, state, { eventId = "e1", kind = "Sell" })))
        -- ItemId 不符
        assert.is_false((QuestSteps.apply(STEPS, state, { eventId = "e2", kind = "Catch", itemId = "carp", category = "fish" })))
        -- Category 不符
        assert.is_false((QuestSteps.apply(STEPS, state, { eventId = "e3", kind = "Catch", itemId = "bass", category = "loot" })))
        assert.same({}, state.seen)
        -- 全部对上才记账
        local counted, completed = QuestSteps.apply(STEPS, state, { eventId = "e4", kind = "Catch", itemId = "bass", category = "fish" })
        assert.is_true(counted)
        assert.is_false(completed)
        assert.same({ e4 = true }, state.seen)
        assert.equal(1, state.count)
    end)

    it("apply 的 count 缺省或非法按 1 推进，小数向下取整", function()
        local state = fresh()
        local _, first = QuestSteps.apply(STEPS, state, { eventId = "a", kind = "PickBait" })
        assert.is_false(first) -- Need=3，累计 1 还不够
        QuestSteps.apply(STEPS, state, { eventId = "b", kind = "PickBait", count = "x" })
        assert.equal(2, state.count)
        local _, third = QuestSteps.apply(STEPS, state, { eventId = "c", kind = "PickBait", count = 2.7 })
        -- 2 + floor(2.7)=2 → 4 ≥ 3：步进并清零
        assert.is_true(third)
        assert.equal(2, state.step)
        assert.equal(0, state.count)
    end)

    it("apply 攒满所需次数后步进到下一步并清零", function()
        local state = fresh()
        local _, d1 = QuestSteps.apply(STEPS, state, { eventId = "a", kind = "PickBait", count = 2 })
        assert.is_false(d1)
        assert.equal(2, state.count)
        local counted, d2 = QuestSteps.apply(STEPS, state, { eventId = "b", kind = "PickBait", count = 1 })
        assert.is_true(counted)
        assert.is_true(d2)
        assert.equal(2, state.step)
        assert.equal(0, state.count)
    end)

    it("apply 对缺 Need 的步骤一次事实即完成", function()
        local state = { step = 3, count = 0, seen = {} }
        local counted, completed = QuestSteps.apply(STEPS, state, { eventId = "sell-1", kind = "Sell" })
        assert.is_true(counted)
        assert.is_true(completed)
        assert.equal(#STEPS + 1, state.step)
    end)
end)

describe("任务进度文案（#CRAP slice-29）", function()
    it("text 按步号 / 总步数 / 当前计数拼装，完成后回完成文案", function()
        assert.equal("新手任务 1/3：拾取鱼饵（0/3）", QuestSteps.text(STEPS, fresh(), "新手任务", "已完成"))
        assert.equal("新手任务 2/3：钓上鲈鱼（1/2）",
            QuestSteps.text(STEPS, { step = 2, count = 1, seen = {} }, "新手任务", "已完成"))
        -- Need 缺省（1）的步骤不追加计数
        assert.equal("新手任务 3/3：卖掉鱼获",
            QuestSteps.text(STEPS, { step = 3, count = 0, seen = {} }, "新手任务", "已完成"))
        assert.equal("已完成", QuestSteps.text(STEPS, { step = #STEPS + 1, count = 0, seen = {} }, "新手任务", "已完成"))
    end)
end)
