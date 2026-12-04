-- #90 迁移：电鳗技能装配失败路径（原 tests/gameplay/eel_ability_failure_test.lua，6 例）。
-- describe / it 名沿用旧类名与方法名；注册顺序 = 旧套件实际执行顺序（单类，方法按字典序）。
-- #86 装配失败方式：AddAbility/属性/锚点抛错遗留半初始化对象；销毁失败丢失重试入口。
--
-- 迁移纪律：
--   * 全部走 pcall 失败路径，断言的就是「失败之后清理做到哪一步」，因此不改成功路径、不放宽断言；
--   * 旧 set_up 一开始就记下全局 game 与 package.loaded['server.ability_api']，teardown 原样放回。
--     这里改成逐案例 before_each/after_each：已验证 Busted 在 before_each 抛错时仍执行 after_each
--     （探针记录见 issue-90-mapping.md），所以「夹具建到一半失败也清理」与 LuaUnit 语义一致；
--     after_each 只读快照里已有的字段，不会把没替换过的环境写成别的值。
--   * 夹具对象全部是 describe 的局部变量，不新增任何全局（旧文件靠 `env = self` 复用一个 upvalue，
--     迁移后由 ctx 直接承载，销毁计数与 failDestroy 开关都在 ctx 上，跨案例互不残留）。
--   * 每例用 loadfile 重新取一份 MgrAbility；包内 AddAbility 与本图 attach_anchor 分别注入，
--     避免旧聚合入口的桩掩盖真实调用路径。
local saved

describe('TestEelAbilityFailure', function()
    local ctx
    before_each(function()
        saved = { game = rawget(_G, 'game'), api = package.loaded['server.host.ability_api'], vendor = package.loaded['server.packages.ability_system.api'] }
        ctx = { destroyed = 0 }
        ctx.manager = { Destroy = function()
            if ctx.failDestroy then error('destroy-failed') end
            ctx.destroyed = ctx.destroyed + 1
        end }
        ctx.world = { CreateAsset = function() return { ctx.manager } end }
        _G.game = { GetService = function(_, name)
            if name == 'World' then return ctx.world end
            return {}
        end }
        ctx.api = {}
        ctx.vendor = { AddAbility = function() error('add-failed') end }
        package.loaded['server.packages.ability_system.api'] = ctx.vendor
        package.loaded['server.host.ability_api'] = ctx.api
        ctx.mgr = assert(loadfile('server/host/fish_ability.lua'))()
        ctx.fish = { Id = 1, fish_id = 'eel', carrier = { receiver = {} } }
    end)
    after_each(function()
        _G.game = saved.game
        package.loaded['server.host.ability_api'] = saved.api
        package.loaded['server.packages.ability_system.api'] = saved.vendor
    end)

    -- AddAbility 直接抛错：半初始化的 manager 必须被销毁，鱼身上不留技能记录。
    it('test_add_failure_cleans_partial_manager', function()
        ctx.mgr:equip_fish(ctx.fish)
        ctx.mgr:update(0.1)
        assert.is_nil(ctx.fish.ability_record)
        assert.same(1, ctx.destroyed)
        assert.is_nil(next(ctx.mgr.pending_fish_equip))
    end)

    -- 锚点挂接失败：先清锚点再清 manager，顺序是「后建的先销毁」。
    it('test_anchor_attach_failure_cleans_anchor_then_manager', function()
        local cleaned = {}
        local anchor = {
            SetAttribute = function() end,
            Destroy = function() cleaned[#cleaned + 1] = 'anchor' end,
        }
        ctx.vendor.AddAbility = function() return { SetAttribute = function() end } end
        ctx.api.attach_anchor = function() error('anchor-attach-failed') end
        ctx.manager.Destroy = function() cleaned[#cleaned + 1] = 'manager' end
        ctx.mgr:equip_fish(ctx.fish)
        ctx.world.CreateAsset = function() return { anchor } end
        ctx.mgr:update(0.1)
        assert.is_nil(ctx.fish.ability_record)
        assert.same({ 'anchor', 'manager' }, cleaned)
        assert.is_nil(next(ctx.mgr.pending_fish_cleanup))
        assert.is_nil(next(ctx.mgr.pending_fish_equip))
    end)

    -- 锚点资源建不出来：manager 销毁干净，不留待重试队列。
    it('test_anchor_creation_failure_cleans_partial_manager', function()
        ctx.vendor.AddAbility = function() return { SetAttribute = function() end } end
        ctx.mgr:equip_fish(ctx.fish)
        ctx.world.CreateAsset = function() error('anchor-create-failed') end
        ctx.mgr:update(0.1)
        assert.is_nil(ctx.fish.ability_record)
        assert.same(1, ctx.destroyed)
        assert.is_nil(next(ctx.mgr.pending_fish_cleanup))
        assert.is_nil(next(ctx.mgr.pending_fish_equip))
    end)

    -- SetAttribute 抛错（技能对象已建出来）：同样要回收 manager。
    it('test_attribute_failure_cleans_partial_manager', function()
        ctx.vendor.AddAbility = function() return { SetAttribute = function() error('attribute-failed') end } end
        ctx.mgr:equip_fish(ctx.fish)
        ctx.mgr:update(0.1)
        assert.is_nil(ctx.fish.ability_record)
        assert.same(1, ctx.destroyed)
        assert.is_nil(next(ctx.mgr.pending_fish_equip))
    end)

    -- 等待间隙被取消：后续步进不得继续装配，也不能多销毁一次。
    it('test_cancel_during_wait_does_not_resume_equipping', function()
        local attempts = 0
        ctx.vendor.AddAbility = function()
            attempts = attempts + 1
            return nil, 'manager-not-ready'
        end
        ctx.mgr:equip_fish(ctx.fish)
        ctx.mgr:update(0.05)
        assert.same(1, attempts)
        -- 冷却期内再步进不重复尝试
        ctx.mgr:update(0.05)
        assert.same(1, attempts)
        ctx.mgr:remove_fish(ctx.fish)
        assert.is_nil(ctx.fish.ability_record)
        assert.same(1, ctx.destroyed)
        assert.is_nil(next(ctx.mgr.pending_fish_equip))
        ctx.mgr:update(0.2)
        assert.same(1, attempts)
        assert.same(1, ctx.destroyed)
    end)

    -- 重试超次必须回收半初始化 manager 并退出待装配队列。
    it('test_retry_timeout_cleans_partial_manager', function()
        local attempts = 0
        ctx.vendor.AddAbility = function()
            attempts = attempts + 1
            return nil, 'manager-not-ready'
        end
        ctx.mgr:equip_fish(ctx.fish)
        for _ = 1, 50 do
            ctx.mgr:update(0.1)
        end
        assert.same(50, attempts)
        assert.is_nil(ctx.fish.ability_record)
        assert.same(1, ctx.destroyed)
        assert.is_nil(next(ctx.mgr.pending_fish_equip))
    end)

    -- 销毁失败必须留在重试入口，update 再试一次才清干净。
    it('test_failed_destroy_is_retried_by_update', function()
        ctx.mgr:equip_fish(ctx.fish)
        ctx.failDestroy = true
        ctx.mgr:remove_fish(ctx.fish)
        assert.is_not_nil(ctx.fish.ability_record)
        assert.is_nil(next(ctx.mgr.pending_fish_equip))
        ctx.failDestroy = false
        ctx.mgr:update(0.1)
        assert.is_nil(ctx.fish.ability_record)
        assert.same(1, ctx.destroyed)
        ctx.mgr:update(0.1)
        assert.same(1, ctx.destroyed)
    end)

    -- 问题 #9 & #8：电鳗装配写入 StartTime = 0（非 start_time），cast_fish 直调 AbilityAPI.cast_ability 不绕道 self.ai
    it('test_eel_equip_sets_StartTime_and_cast_fish_calls_ability_api_directly', function()
        local anchor_attrs = {}
        local anchor = {
            SetAttribute = function(_, k, v) anchor_attrs[k] = v end,
            Destroy = function() end,
        }
        local cast_calls = {}
        local ai_calls = 0
        ctx.vendor.AddAbility = function() return { SetAttribute = function() end } end
        ctx.api.attach_anchor = function() return true end
        ctx.api.cast_ability = function(receiver, index)
            cast_calls[#cast_calls + 1] = { receiver = receiver, index = index }
            return true
        end
        ctx.mgr.ai = { cast_fish = function() ai_calls = ai_calls + 1; return true end }

        ctx.mgr:equip_fish(ctx.fish)
        ctx.world.CreateAsset = function() return { anchor } end
        ctx.mgr:update(0.1)

        assert.same(0, anchor_attrs.StartTime)
        assert.is_nil(anchor_attrs.start_time)
        assert.same(0, anchor_attrs.Duration)
        assert.is_true(ctx.mgr:cast_fish(ctx.fish))
        assert.same(0, ai_calls)
        assert.same(1, #cast_calls)
        assert.same(ctx.fish.carrier.receiver, cast_calls[1].receiver)
    end)
end)
