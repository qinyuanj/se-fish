-- CRAP 第 2 轮 slice-29：server/fish_behaviors/kit.lua 的 chase_step 拆分后：
--   roll_moved      ← "AI 追击按上一帧翻滚起点判定本帧是否位移"
--   chase_via_ai    ← 同上 + "AI 找不到目标时退回自定义巡航"
--   step_position   ← "无 AI 时按速度推进到咬距外"
--   apply_body_step ← "写回 Position 被引擎拒绝时只记日志"
--   chase_via_body  ← 同上两条里的位移 / 静止分支

local Kit = require("server.fish_behaviors.kit")

local PARAMS = { BiteRange = 2, AggroRange = 30 }

local function make_mgr(opts)
    local mgr = { faced = {}, chase = {}, custom = 0, ai = opts.ai }
    function mgr:choose_target(_fish, _pos, _params)
        return opts.target
    end
    function mgr:face(_fish, fx, fz)
        mgr.faced[#mgr.faced + 1] = { fx, fz }
    end
    function mgr:speed(_fish)
        return opts.speed or 10
    end
    if opts.ai then
        opts.ai.Chase = function(_ai, fish, character, speed, bite, aggro)
            mgr.chase[#mgr.chase + 1] = {
                fish = fish, character = character, speed = speed, bite = bite, aggro = aggro,
            }
        end
        opts.ai.custom = function(_ai, _fish)
            mgr.custom = mgr.custom + 1
        end
    end
    return mgr
end

describe("鱼类追击单步（#CRAP slice-29）", function()
    local old_print, old_vector, printed

    before_each(function()
        old_print, old_vector = rawget(_G, "print"), rawget(_G, "Vector3")
        _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
        printed = {}
        _G.print = function(...)
            local parts = {}
            for _, v in ipairs({ ... }) do parts[#parts + 1] = tostring(v) end
            printed[#printed + 1] = table.concat(parts, "\t")
        end
    end)

    after_each(function()
        _G.print, _G.Vector3 = old_print, old_vector
    end)

    it("AI 追击按上一帧翻滚起点判定本帧是否位移", function()
        local ai = {}
        local mgr = make_mgr({ ai = ai, target = { Character = "char1" }, speed = 10 })
        local fish = { Id = 7 }
        local pos = { x = 0, y = 1, z = 0 }
        local tpos = { x = 5, y = 1, z = 0 }

        -- 首次追击没有上一帧起点：交给 ai 追赶，但不算位移
        local first = Kit.chase_step(mgr, fish, pos, tpos, 0.1, PARAMS, "orca")
        assert.is_false(first)
        assert.same({ x = 0, y = 1, z = 0 }, fish.official_roll_from)
        assert.is_nil(fish.roll_from)

        -- 位置变了：算位移，同时把旧起点回落到 roll_from
        local pos2 = { x = 0.5, y = 1, z = 0 }
        local moved = Kit.chase_step(mgr, fish, pos2, tpos, 0.1, PARAMS, "orca")
        assert.is_true(moved)
        assert.same({ x = 0, y = 1, z = 0 }, fish.roll_from)
        assert.same({ x = 0.5, y = 1, z = 0 }, fish.official_roll_from)

        -- 位置没变：不算位移
        local still = Kit.chase_step(mgr, fish, pos2, tpos, 0.1, PARAMS, "orca")
        assert.is_false(still)

        assert.equal(3, #mgr.chase)
        assert.equal("char1", mgr.chase[1].character)
        assert.equal(10, mgr.chase[1].speed)
        assert.equal(2, mgr.chase[1].bite)
        assert.equal(30, mgr.chase[1].aggro)
        assert.equal(0, mgr.custom)
    end)

    it("AI 找不到目标时退回自定义巡航", function()
        local mgr = make_mgr({ ai = {}, target = nil })
        local ok = Kit.chase_step(mgr, {}, { x = 0, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, 0.1, PARAMS, "orca")
        assert.is_false(ok)
        assert.equal(1, mgr.custom)
        assert.equal(0, #mgr.chase)
    end)

    it("无 AI 时按速度推进到咬距外，静止时按 skip_idle 决定是否写回", function()
        local mgr = make_mgr({ speed = 10 })
        local body = {}
        local fish = { Id = 3, carrier = { body = body } }
        local tpos = { x = 10, y = 0, z = 0 }

        -- step = min(10 * 0.5, 10 - 2) = 5，沿 +x 推进
        local ok = Kit.chase_step(mgr, fish, { x = 0, y = 0, z = 0 }, tpos, 0.5, PARAMS, "crab", false, true)
        assert.is_true(ok)
        assert.same({ x = 5, y = 0, z = 0 }, body.Position)
        assert.equal(1, mgr.faced[1][1])
        assert.equal(0, mgr.faced[1][2])

        -- 已在咬距内：skip_idle=true 时不写回
        local idle = Kit.chase_step(mgr, fish, { x = 9, y = 0, z = 0 }, tpos, 0.5, PARAMS, "crab", true, true)
        assert.is_false(idle)
        assert.same({ x = 5, y = 0, z = 0 }, body.Position)

        -- 目标就在脚下：朝向为 nil，skip_idle=false 仍按原地写回
        local same = Kit.chase_step(mgr, fish, { x = 10, y = 0, z = 0 }, tpos, 0.5, PARAMS, "crab", false, nil)
        assert.is_true(same)
        assert.same({ x = 10, y = 0, z = 0 }, body.Position)
    end)

    it("写回 Position 被引擎拒绝时只记日志并返回 false", function()
        local mgr = make_mgr({ speed = 10 })
        local denied = setmetatable({}, { __newindex = function() error("no write") end })
        local fish = { Id = 8, carrier = { body = denied } }
        local pos = { x = 0, y = 0, z = 0 }
        local tpos = { x = 10, y = 0, z = 0 }

        local ok = Kit.chase_step(mgr, fish, pos, tpos, 0.5, PARAMS, "crab", false, nil)
        assert.is_false(ok)
        assert.equal(1, #printed)
        assert.is_truthy(printed[1]:find("追击位移失败", 1, true))
        assert.is_truthy(printed[1]:find("fish=8", 1, true))

        -- plain_id=true 时日志里只留纯 id
        printed = {}
        local ok2 = Kit.chase_step(mgr, fish, pos, tpos, 0.5, PARAMS, "crab", false, true)
        assert.is_false(ok2)
        assert.equal(1, #printed)
        assert.is_nil(printed[1]:find("fish=", 1, true))
    end)
end)
