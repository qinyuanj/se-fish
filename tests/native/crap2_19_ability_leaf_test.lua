-- crap2_19 ability_leaf 拆分后行为契约测试（#297-A2 能力叶子投影层）：
-- 失败方式先列：
--   1. 拆分后锚点创建/挂载/行为挂接失败分支不再「先销毁再上报」，或上报文案被改；
--   2. CdTime/CastTime 写属性失败被吞掉，不再按原文案上报，或失败后技能不再照常装配；
--   3. 首帧未就绪技能的重试不再按帧时间戳判到期，超时不再上报 / 不再出列，成功时下标丢失；
--   4. 技能管理器创建/挂载失败后仍去订阅重试，或 cleanup 不再停止已装配技能、不再销毁管理器；
--   5. cast_ability 的 cannot-act / no-character / 官方包抛错三条出口语义漂移；
--   6. can_act 守卫与 make_cast_guard 的归属判定（本树玩家/角色/UserId vs 其他单位）漂移。

local AbilityLeaf = require("server.host.ability_leaf")

local function make_signal(value)
  local sig = { value = value }
  function sig:now() return self.value end
  function sig:set(v) self.value = v end
  return sig
end

local function make_character()
  local ch = { Name = "PlayerCharacter" }
  function ch:GetChildren() return {} end
  return ch
end

local function make_player_tree(character, opts)
  opts = opts or {}
  return {
    user_id = opts.user_id or 42,
    player = opts.player or { Name = "Player" },
    states = { character = make_signal(character) },
    memos = { can_act = make_signal(opts.can_act ~= false) },
    clock = { now = function() return opts.now or 100 end, on_frame = { Name = "ClockFrame" } },
    is_disposed = function() return opts.disposed == true end,
  }
end

local function make_script(fail_keys)
  local script = { attrs = {} }
  function script:SetAttribute(key, value)
    if fail_keys and fail_keys[key] then
      error("attr-write-fail:" .. key)
    end
    self.attrs[key] = value
  end
  return script
end

local function make_destroyable(label, log)
  local node = { label = label }
  function node:Destroy() log[#log + 1] = label end
  return node
end

local function make_api()
  local api = { added = {}, stopped = {}, script = nil }
  api.AddAbility = function(character, asset_id, index)
    api.added[#api.added + 1] = { character = character, asset_id = asset_id, index = index }
    return api.script
  end
  api.StopAbility = function(character, index)
    api.stopped[#api.stopped + 1] = index
  end
  return api
end

-- 叶子的 effect 表与作用域对象（as / cs 同形）。
local function make_effect_builder()
  local captured = {}
  local builder = {
    effect = function(_, name, fn)
      captured[name] = fn
      return name
    end,
  }
  return captured, builder
end

local function make_scope()
  local scope = { cleanups = {}, effects = {}, subscribed = {} }
  function scope:on_cleanup(fn) self.cleanups[#self.cleanups + 1] = fn end
  function scope:effect(name, fn)
    self.effects[name] = fn
    return name
  end
  function scope:subscribe(sig, fn) self.subscribed[#self.subscribed + 1] = { sig = sig, fn = fn } end
  function scope:d(sig) return sig:now() end
  return scope
end

-- 跑完 AbilityLeaf.mount 并把 AbilityScope 打开，拿到两条作用域 effect 的入口。
local function boot_leaf(opts, player_tree)
  local captured, builder = make_effect_builder()
  AbilityLeaf.mount(builder, player_tree, opts)
  local scope = make_scope()
  captured["Leaf:AbilityScope"](scope)
  return scope
end

local function open_manager(scope)
  local cs = make_scope()
  scope.effects["Leaf:AbilityManagerScope"](cs)
  return cs
end

describe("crap2_19 AbilityLeaf 拆分后行为契约", function()
  it("can_act_for：非表、已销毁、memos.can_act=false 一律拒绝，无 memo 时放行", function()
    assert.is_false(AbilityLeaf.can_act_for(nil))
    assert.is_false(AbilityLeaf.can_act_for("player"))
    assert.is_false(AbilityLeaf.can_act_for(make_player_tree(make_character(), { disposed = true })))
    assert.is_false(AbilityLeaf.can_act_for(make_player_tree(make_character(), { can_act = false })))
    local bare = make_player_tree(make_character())
    bare.memos = {}
    assert.is_true(AbilityLeaf.can_act_for(bare))
    bare.memos = nil
    assert.is_true(AbilityLeaf.can_act_for(bare))
  end)

  it("make_cast_guard：本树玩家/当前角色/同 UserId 单位走 can_act，其他单位一律放行", function()
    local character = make_character()
    local tree = make_player_tree(character, { can_act = false })
    local guard = AbilityLeaf.make_cast_guard(tree)
    assert.is_false(guard(tree.player))
    assert.is_false(guard(character))
    assert.is_false(guard({ Name = "SameUid", UserId = 42 }))
    assert.is_true(guard({ Name = "OtherUnit", UserId = 7 }))
  end)

  it("cast_ability：cannot-act 与 no-character 两条出口语义不变", function()
    local api = { CastAbility = function() error("should-not-be-called") end }
    local ok, err = AbilityLeaf.cast_ability(make_player_tree(make_character(), { can_act = false }), 1, nil, nil, nil, { ability_api = api })
    assert.is_false(ok)
    assert.equals("cannot-act", err)

    local ok2, err2 = AbilityLeaf.cast_ability(make_player_tree(nil), 1, nil, nil, nil, { ability_api = api })
    assert.is_false(ok2)
    assert.equals("no-character", err2)
  end)

  it("cast_ability：成功时透传参数与返回值，官方包抛错时返回错误文本", function()
    local character = make_character()
    local tree = make_player_tree(character)
    local calls = {}
    local api = {
      CastAbility = function(ch, index, point, dir, target)
        calls[#calls + 1] = { ch = ch, index = index, point = point, dir = dir, target = target }
        return true
      end,
    }
    local ok, err = AbilityLeaf.cast_ability(tree, 7, "rp", "rd", "rt", { ability_api = api })
    assert.is_true(ok)
    assert.is_nil(err)
    assert.equals(character, calls[1].ch)
    assert.equals(7, calls[1].index)
    assert.equals("rp", calls[1].point)
    assert.equals("rd", calls[1].dir)
    assert.equals("rt", calls[1].target)

    api.CastAbility = function() error("cast-boom") end
    local ok2, err2 = AbilityLeaf.cast_ability(tree, 7, nil, nil, nil, { ability_api = api })
    assert.is_false(ok2)
    assert.is_truthy(err2:find("cast-boom", 1, true))
  end)

  it("mount：缺 register_cast_guard 时不注册 cleanup，未知选项被忽略", function()
    local scope = boot_leaf({ ability_api = make_api(), unknown_option = true, retry_count = 2 }, make_player_tree(make_character()))
    assert.equals(0, #scope.cleanups)
  end)

  it("open_scope：register_cast_guard 注册守卫，cleanup 优先调返回的 unregister", function()
    local calls = {}
    local scope = boot_leaf({
      ability_api = make_api(),
      register_cast_guard = function(guard)
        calls.registered = guard
        return function() calls.unregistered = true end
      end,
    }, make_player_tree(make_character()))
    assert.equals("function", type(calls.registered))
    assert.equals(1, #scope.cleanups)
    scope.cleanups[1]()
    assert.is_true(calls.unregistered)
  end)

  it("open_scope：register 未返回 unregister 时退回 opts.unregister_cast_guard", function()
    local calls = {}
    local scope = boot_leaf({
      ability_api = make_api(),
      register_cast_guard = function(guard) calls.guard = guard end,
      unregister_cast_guard = function(guard) calls.unregistered = guard end,
    }, make_player_tree(make_character()))
    assert.equals("function", type(calls.guard))
    scope.cleanups[1]()
    assert.equals(calls.guard, calls.unregistered)
  end)

  it("open_scope：unregister 抛错只吞掉不冒泡", function()
    local scope = boot_leaf({
      ability_api = make_api(),
      register_cast_guard = function() return function() error("scope-closed") end end,
    }, make_player_tree(make_character()))
    assert.has_no.errors(function() scope.cleanups[1]() end)
  end)

  it("open_manager_scope：创建并挂载管理器、装配初始技能、cleanup 停技能并销毁管理器", function()
    local character = make_character()
    local script = make_script()
    local api = make_api()
    api.script = script
    local destroyed = {}
    local manager = make_destroyable("manager", destroyed)
    local errors = {}
    local scope = boot_leaf({
      ability_api = api,
      manager_preset = "MgrPreset",
      create_asset = function(key)
        if key == "MgrPreset" then return { manager } end
        return nil
      end,
      initial_abilities = { { AssetId = "skill-1", Index = 3, CdSec = 2, CastSec = 0.5 } },
      on_error = function(msg) errors[#errors + 1] = msg end,
    }, make_player_tree(character))
    local cs = open_manager(scope)
    assert.equals(character, manager.Parent)
    assert.equals(2, script.attrs.CdTime)
    assert.equals(0.5, script.attrs.CastTime)
    assert.equals(0, #errors)
    assert.equals(0, #cs.subscribed)
    assert.equals(1, #cs.cleanups)
    cs.cleanups[1]()
    assert.equals(3, api.stopped[1])
    assert.equals("manager", destroyed[1])
  end)

  it("open_manager_scope：管理器预设创建失败只上报，不订阅也不注册 cleanup", function()
    local errors = {}
    local scope = boot_leaf({
      ability_api = make_api(),
      manager_preset = "MgrPreset",
      create_asset = function() return nil end,
      on_error = function(msg) errors[#errors + 1] = msg end,
    }, make_player_tree(make_character()))
    local cs = open_manager(scope)
    assert.equals(1, #errors)
    assert.is_truthy(errors[1]:find("技能管理器预设创建失败", 1, true))
    assert.equals(0, #cs.subscribed)
    assert.equals(0, #cs.cleanups)
  end)

  it("open_manager_scope：挂载失败先销毁管理器再上报原文案", function()
    local destroyed = {}
    local manager = setmetatable({}, {
      __newindex = function() error("parent-fail") end,
      __index = { Destroy = function() destroyed[#destroyed + 1] = "manager" end },
    })
    local errors = {}
    local scope = boot_leaf({
      ability_api = make_api(),
      manager_preset = "MgrPreset",
      create_asset = function(key)
        if key == "MgrPreset" then return { manager } end
        return nil
      end,
      on_error = function(msg) errors[#errors + 1] = msg end,
    }, make_player_tree(make_character()))
    local cs = open_manager(scope)
    assert.equals("manager", destroyed[1])
    assert.equals(1, #errors)
    assert.is_truthy(errors[1]:find("技能管理器挂载失败", 1, true))
    assert.equals(0, #cs.cleanups)
  end)

  it("open_manager_scope：无角色信号或角色不可读时直接返回，不创建任何资产", function()
    local created = {}
    local opts = {
      ability_api = make_api(),
      manager_preset = "MgrPreset",
      create_asset = function(key)
        created[#created + 1] = key
        return { make_destroyable("manager", {}) }
      end,
    }
    local cs = open_manager(boot_leaf(opts, make_player_tree(nil)))
    assert.equals(0, #created)
    assert.equals(0, #cs.cleanups)
    local cs2 = open_manager(boot_leaf(opts, make_player_tree("not-a-character")))
    assert.equals(0, #created)
    assert.equals(0, #cs2.cleanups)
  end)

  local function anchor_opts(assets, errors, entry, extra)
    local api = make_api()
    api.script = make_script()
    local opts = {
      ability_api = api,
      manager_preset = "MgrPreset",
      create_asset = function(key) return assets[key] end,
      initial_abilities = { entry },
      on_error = function(msg) errors[#errors + 1] = msg end,
    }
    for k, v in pairs(extra or {}) do opts[k] = v end
    return opts, api
  end

  it("锚点：预设创建失败上报原文案且不挂载", function()
    local errors, destroyed = {}, {}
    local assets = { MgrPreset = { make_destroyable("manager", destroyed) } }
    local opts = anchor_opts(assets, errors, { AssetId = "skill-a", Index = 1, Anchor = "AnchorPreset" })
    local cs = open_manager(boot_leaf(opts, make_player_tree(make_character())))
    assert.equals(1, #errors)
    assert.is_truthy(errors[1]:find("锚点预设创建失败", 1, true))
    assert.equals(0, #destroyed)
    cs.cleanups[1]()
  end)

  it("锚点：挂载失败先销毁锚点再上报原文案", function()
    local errors, destroyed = {}, {}
    local anchor = setmetatable({}, {
      __newindex = function() error("anchor-parent-fail") end,
      __index = { Destroy = function() destroyed[#destroyed + 1] = "anchor" end },
    })
    local assets = { MgrPreset = { make_destroyable("manager", destroyed) }, AnchorPreset = { anchor } }
    local opts = anchor_opts(assets, errors, { AssetId = "skill-b", Index = 2, Anchor = "AnchorPreset" })
    open_manager(boot_leaf(opts, make_player_tree(make_character())))
    assert.equals("anchor", destroyed[1])
    assert.equals(1, #errors)
    assert.is_truthy(errors[1]:find("锚点挂载失败", 1, true))
  end)

  it("锚点：attach_anchor 返回 false 先销毁锚点再上报，成功时挂到技能脚本下", function()
    local errors, destroyed = {}, {}
    local anchor = make_destroyable("anchor", destroyed)
    local assets = { MgrPreset = { make_destroyable("manager", destroyed) }, AnchorPreset = { anchor } }
    local opts = anchor_opts(assets, errors, { AssetId = "skill-c", Index = 4, Anchor = "AnchorPreset" }, {
      attach_anchor = function() return false end,
    })
    open_manager(boot_leaf(opts, make_player_tree(make_character())))
    assert.equals("anchor", destroyed[1])
    assert.equals(1, #errors)
    assert.is_truthy(errors[1]:find("锚点行为挂接失败", 1, true))

    local ok_errors, ok_destroyed = {}, {}
    local ok_anchor = make_destroyable("anchor", ok_destroyed)
    local ok_assets = { MgrPreset = { make_destroyable("manager", ok_destroyed) }, AnchorPreset = { ok_anchor } }
    local attached = {}
    local ok_opts, ok_api = anchor_opts(ok_assets, ok_errors, { AssetId = "skill-d", Index = 5, Anchor = "AnchorPreset" }, {
      attach_anchor = function(target, behavior)
        attached.target = target
        attached.behavior = behavior
        return true
      end,
    })
    open_manager(boot_leaf(ok_opts, make_player_tree(make_character())))
    assert.equals(ok_anchor.Parent, ok_api.script)
    assert.equals(ok_anchor, attached.target)
    assert.equals(0, #ok_errors)
    assert.equals(0, #ok_destroyed)
  end)

  it("try_equip_entry：CdTime 写属性失败按原文案上报但技能照常装配", function()
    local errors = {}
    local api = make_api()
    api.script = make_script({ CdTime = true })
    local destroyed = {}
    local scope = boot_leaf({
      ability_api = api,
      manager_preset = "MgrPreset",
      create_asset = function(key)
        if key == "MgrPreset" then return { make_destroyable("manager", destroyed) } end
        return nil
      end,
      initial_abilities = { { AssetId = "skill-e", Index = 6, CdSec = 1.5 } },
      on_error = function(msg) errors[#errors + 1] = msg end,
    }, make_player_tree(make_character()))
    local cs = open_manager(scope)
    assert.equals(1, #errors)
    assert.is_truthy(errors[1]:find("设置 CdTime 失败", 1, true))
    cs.cleanups[1]()
    assert.equals(6, api.stopped[1])
  end)

  local function pending_leaf(api, extra)
    local destroyed = {}
    local errors = {}
    local opts = {
      ability_api = api,
      manager_preset = "MgrPreset",
      create_asset = function(key)
        if key == "MgrPreset" then return { make_destroyable("manager", destroyed) } end
        return nil
      end,
      initial_abilities = { { AssetId = "skill-p", Index = 5 } },
      on_error = function(msg) errors[#errors + 1] = msg end,
    }
    for k, v in pairs(extra or {}) do opts[k] = v end
    local scope = boot_leaf(opts, make_player_tree(make_character()))
    return open_manager(scope), errors, destroyed
  end

  it("retry_pending：未到期的帧不动 attempts，无帧对象时退回时钟时间", function()
    local api = make_api()
    local cs, errors = pending_leaf(api, { retry_count = 3, retry_interval = 0.5 })
    assert.equals(1, #cs.subscribed)
    local retry = cs.subscribed[1].fn
    retry({ now = 100 })
    assert.equals(1, #api.added)
    retry(nil)
    assert.equals(1, #api.added)
    assert.equals(0, #errors)
  end)

  it("retry_pending：重试仍失败到 retry_count 后上报超时并出列", function()
    local api = make_api()
    local cs, errors = pending_leaf(api, { retry_count = 3, retry_interval = 0.5 })
    local retry = cs.subscribed[1].fn
    retry({ now = 101 })
    assert.equals(0, #errors)
    retry({ now = 102 })
    assert.equals(1, #errors)
    assert.is_truthy(errors[1]:find("装备技能超时", 1, true))
    cs.cleanups[1]()
    assert.equals(0, #api.stopped)
  end)

  it("retry_pending：重试成功时记录 Index 并出列，cleanup 按记录停技能", function()
    local api = make_api()
    local cs = pending_leaf(api, { retry_count = 9 })
    api.script = make_script()
    cs.subscribed[1].fn({ now = 500 })
    cs.cleanups[1]()
    assert.equals(5, api.stopped[1])
    assert.equals(1, #api.stopped)
  end)
end)
