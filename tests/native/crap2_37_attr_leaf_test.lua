-- 切片 37：server.host.attr_leaf 的 project_components / open_scope / project_walk 拆分后的行为测试。
-- 失败方式先列：
--   1. project_components 漏掉「角色非对象 / 分量非表 / 配置校验失败 / 分量枚举缺失」四条前置校验，或错误消息被改写；
--   2. SetAttrComponent 抛错与返回 false 两种情况混为一谈，或四分量没按 Base→BaseExtra→Ratio→Bonus 顺序写；
--   3. GetAttr 抛错时把异常值当成功值返回；
--   4. open_scope 在角色签名缺失 / 角色非对象 / GetAttrUnit 失败 / EnsureAttrUnit 失败时没有中止，或对外部已有的 AttrUnit 也注册销毁；
--   5. project_walk 在无控制器时崩、被拒时没回滚 WalkSpeed 或没标 rejected，非有限数与负值没归一到 0。

local AttrLeaf = require("server.host.attr_leaf")

local COMPONENT_ENUM = { Base = 1, BaseExtra = 2, Ratio = 3, Bonus = 4 }

-- 属性 API 替身：Enums / Funcs 可逐用例替换，写入与读取都记在 api.log。
local function make_api(opts)
  opts = opts or {}
  local api = {
    log = { set = {}, get = {}, config = {} },
    Enums = { AttrComponentType = COMPONENT_ENUM },
    Funcs = {},
  }
  if opts.enum == "missing" then
    api.Enums = nil
  elseif opts.enum == "invalid" then
    api.Enums = { AttrComponentType = "not-a-table" }
  end
  api.Funcs.GetAttrConfig = function(key)
    api.log.config[#api.log.config + 1] = key
    if opts.config_error then error("config-boom") end
    return opts.config
  end
  api.Funcs.SetAttrComponent = function(character, key, comp_type, comp)
    api.log.set[#api.log.set + 1] = { key = key, comp_type = comp_type, comp = comp, character = character }
    local n = #api.log.set
    if opts.set_error_at == n then error("set-boom") end
    if opts.set_fail_at == n then return false, "rejected:" .. tostring(key) end
    return true
  end
  api.Funcs.GetAttr = function(character, key)
    api.log.get[#api.log.get + 1] = key
    if opts.get_error then error("get-boom") end
    return opts.value
  end
  api.Funcs.GetAttrUnit = function(character)
    if opts.get_unit_error then error("unit-boom") end
    return opts.existing_unit
  end
  api.Funcs.EnsureAttrUnit = function(character)
    if opts.ensure_unit_error then error("ensure-boom") end
    return opts.ensured_unit
  end
  return api
end

local function make_unit()
  local unit = { destroyed = 0 }
  function unit:Destroy()
    self.destroyed = self.destroyed + 1
  end
  return unit
end

local function four_components()
  return { Base = 1, BaseExtra = 2, Ratio = 0.5, Bonus = 3 }
end

-- 挂载一个属性叶子并跑一次 open_scope；返回收集到的错误、投影回调与 cleanup。
local function scope_ctx(opts)
  opts = opts or {}
  local api = make_api(opts)
  local s = { effects = {} }
  function s:effect(name, fn)
    s.effects[name] = fn
    return { name = name }
  end
  local errors, projected = {}, {}
  local states = opts.states
  if states == nil then
    states = { character = "char-sig" }
  elseif states == false then
    states = nil
  end
  local tree = { user_id = 42, states = states, memos = { attr_plan = "plan" } }
  AttrLeaf.mount(s, tree, {
    attr_api = api,
    on_error = function(msg) errors[#errors + 1] = msg end,
    on_projected = function(summary) projected[#projected + 1] = summary end,
  })
  local character = opts.character
  if character == nil and not opts.no_character then character = {} end
  local cs = { effects = {}, cleanups = {}, d_values = { ["char-sig"] = character } }
  function cs:d(sig) return self.d_values[sig] end
  function cs:on_cleanup(fn) self.cleanups[#self.cleanups + 1] = fn end
  function cs:effect(name, fn)
    self.effects[name] = fn
    return { name = name }
  end
  s.effects["Leaf:AttrUnitScope"](cs)
  return { api = api, cs = cs, tree = tree, errors = errors, projected = projected }
end

-- 在 open_scope 之后跑一次投影（Leaf:AttrProjection）。
local function run_projection(opts)
  opts = opts or {}
  if opts.ensured_unit == nil then
    -- 补一个新建 AttrUnit，让 open_scope 走到「挂载投影」那一步
    local patched = {}
    for k, v in pairs(opts) do patched[k] = v end
    patched.ensured_unit = make_unit()
    opts = patched
  end
  local ctx = scope_ctx(opts)
  local effect = ctx.cs.effects["Leaf:AttrProjection"]
  if effect ~= nil then
    local plan = { attributes = opts.attributes or {} }
    effect({
      d = function(_, sig)
        if sig == "plan" then
          return plan
        end
        return nil
      end,
    })
  end
  return ctx
end

describe("AttrLeaf.project_components：四分量写入与错误口径（切片 37）", function()
  it("角色不是对象时返回 no-character", function()
    local api = make_api({ value = 1 })
    local ok, err = AttrLeaf.project_components(api, nil, "PlayerWalkSpeed", four_components())
    assert.is_false(ok)
    assert.same("no-character", err)
    assert.is_true(#api.log.set == 0)
  end)

  it("分量不是表时返回 invalid-components:<key>", function()
    local api = make_api({ value = 1 })
    local ok, err = AttrLeaf.project_components(api, {}, "PlayerWalkSpeed", "bad")
    assert.is_false(ok)
    assert.same("invalid-components:PlayerWalkSpeed", err)
  end)

  it("GetAttrConfig 抛错时透传失败原因", function()
    local api = make_api({ config_error = true, value = 1 })
    local ok, err = AttrLeaf.project_components(api, {}, "PlayerWalkSpeed", four_components())
    assert.is_false(ok)
    assert.matches("^get%-attr%-config%-failed:", err)
    assert.is_true(#api.log.set == 0)
  end)

  it("配置带 Min/Max 钳制时拒绝该业务键", function()
    local api = make_api({ config = { Min = 0 }, value = 1 })
    local ok, err = AttrLeaf.project_components(api, {}, "PlayerWalkSpeed", four_components())
    assert.is_false(ok)
    assert.matches("业务属性键不允许地图钳制配置", err)
  end)

  it("分量枚举缺失或非法时返回 attr-component-enum-missing", function()
    for _, kind in ipairs({ "missing", "invalid" }) do
      local api = make_api({ enum = kind, value = 1 })
      local ok, err = AttrLeaf.project_components(api, {}, "PlayerWalkSpeed", four_components())
      assert.is_false(ok, kind)
      assert.same("attr-component-enum-missing", err, kind)
      assert.is_true(#api.log.set == 0, kind)
    end
  end)

  it("SetAttrComponent 抛错时返回异常文本", function()
    local api = make_api({ set_error_at = 2, value = 1 })
    local ok, err = AttrLeaf.project_components(api, {}, "PlayerWalkSpeed", four_components())
    assert.is_false(ok)
    assert.matches("set%-boom", err)
    assert.is_true(#api.log.set == 2)
  end)

  it("SetAttrComponent 返回 false 时返回它的错误", function()
    local api = make_api({ set_fail_at = 3, value = 1 })
    local ok, err = AttrLeaf.project_components(api, {}, "PlayerWalkSpeed", four_components())
    assert.is_false(ok)
    assert.same("rejected:PlayerWalkSpeed", err)
    assert.is_true(#api.log.set == 3)
  end)

  it("GetAttr 抛错时返回异常文本", function()
    local api = make_api({ get_error = true, value = 1 })
    local ok, err = AttrLeaf.project_components(api, {}, "PlayerWalkSpeed", four_components())
    assert.is_false(ok)
    assert.matches("get%-boom", err)
  end)

  it("成功时按 Base→BaseExtra→Ratio→Bonus 顺序写入并返回最终值", function()
    local components = four_components()
    local api = make_api({ value = 12 })
    local character = {}
    local ok, value = AttrLeaf.project_components(api, character, "PlayerWalkSpeed", components)
    assert.is_true(ok)
    assert.same(12, value)
    assert.same({ "PlayerWalkSpeed" }, api.log.get)
    assert.is_true(#api.log.set == 4)
    for i, name in ipairs({ "Base", "BaseExtra", "Ratio", "Bonus" }) do
      assert.same(COMPONENT_ENUM[name], api.log.set[i].comp_type, name)
      assert.same(components[name], api.log.set[i].comp, name)
      assert.same("PlayerWalkSpeed", api.log.set[i].key, name)
      assert.same(character, api.log.set[i].character, name)
    end
  end)
end)

describe("AttrLeaf.open_scope：AttrUnit 生命周期与投影挂载（切片 37）", function()
  it("角色签名为空时不取单元、不挂投影", function()
    local ctx = scope_ctx({ states = false })
    assert.is_nil(ctx.cs.effects["Leaf:AttrProjection"])
    assert.is_true(#ctx.cs.cleanups == 0)
    assert.same({}, ctx.errors)
  end)

  it("角色签名取不到对象时不取单元、不挂投影", function()
    local ctx = scope_ctx({ no_character = true })
    assert.is_nil(ctx.cs.effects["Leaf:AttrProjection"])
    assert.is_true(#ctx.api.log.set == 0)
    assert.same({}, ctx.errors)
  end)

  it("GetAttrUnit 抛错时上报并可中止", function()
    local unit = make_unit()
    local ctx = scope_ctx({ get_unit_error = true, ensured_unit = unit })
    assert.is_nil(ctx.cs.effects["Leaf:AttrProjection"])
    assert.is_true(#ctx.cs.cleanups == 0)
    assert.is_true(#ctx.errors == 1)
    assert.matches("GetAttrUnit 失败:", ctx.errors[1])
  end)

  it("EnsureAttrUnit 失败时上报并可中止", function()
    local ctx = scope_ctx({ ensured_unit = nil })
    assert.is_nil(ctx.cs.effects["Leaf:AttrProjection"])
    assert.is_true(#ctx.cs.cleanups == 0)
    assert.is_true(#ctx.errors == 1)
    assert.matches("EnsureAttrUnit 失败:", ctx.errors[1])
  end)

  it("EnsureAttrUnit 抛错时上报并可中止", function()
    local ctx = scope_ctx({ ensure_unit_error = true })
    assert.is_nil(ctx.cs.effects["Leaf:AttrProjection"])
    assert.is_true(#ctx.cs.cleanups == 0)
    assert.is_true(#ctx.errors == 1)
    assert.matches("EnsureAttrUnit 失败:", ctx.errors[1])
  end)

  it("外部已有 AttrUnit 时不注册销毁，投影照常挂载", function()
    local existing = make_unit()
    local ctx = scope_ctx({ existing_unit = existing, ensured_unit = existing })
    assert.is_not_nil(ctx.cs.effects["Leaf:AttrProjection"])
    assert.is_true(#ctx.cs.cleanups == 0, "外部已有单元不应由本叶子销毁")
    assert.same(0, existing.destroyed)
  end)

  it("新建 AttrUnit 时 on_cleanup 对称销毁，投影照常挂载", function()
    local unit = make_unit()
    local ctx = scope_ctx({ ensured_unit = unit })
    local effect = ctx.cs.effects["Leaf:AttrProjection"]
    assert.is_not_nil(effect)
    assert.is_true(#ctx.cs.cleanups == 1)
    assert.same(0, unit.destroyed)
    ctx.cs.cleanups[1]()
    assert.same(1, unit.destroyed)
  end)
end)

describe("AttrLeaf.project_walk：移速投影、回滚与钳制（切片 37）", function()
  local function walk_attributes()
    return { PlayerWalkSpeed = four_components() }
  end

  it("属性里没有 PlayerWalkSpeed 时整段跳过", function()
    local character = { Controller = { WalkSpeed = 8 } }
    local ctx = run_projection({ character = character, value = 12, attributes = {} })
    local summary = ctx.projected[1]
    assert.is_not_nil(summary)
    assert.is_nil(summary.values.PlayerWalkSpeed)
    assert.same({}, ctx.errors)
    assert.same(8, character.Controller.WalkSpeed)
  end)

  it("无控制器时仍然回写数值，并记录 WalkSpeed 无控制器", function()
    local character = {}
    local ctx = run_projection({ character = character, value = 12, attributes = walk_attributes() })
    assert.same(12, ctx.projected[1].values.PlayerWalkSpeed)
    assert.is_false(ctx.projected[1].ok)
    assert.matches("^WalkSpeed: no%-controller", ctx.errors[1])
    assert.is_false(ctx.tree.walk_projection_rejected)
  end)

  it("正常投影时写入钳制后的移速并清掉拒绝标记", function()
    local character = { Controller = { WalkSpeed = 8 } }
    local ctx = run_projection({ character = character, value = 12, attributes = walk_attributes() })
    assert.same(12, ctx.projected[1].values.PlayerWalkSpeed)
    assert.is_true(ctx.projected[1].ok)
    assert.same({}, ctx.errors)
    assert.same(12, character.Controller.WalkSpeed)
    assert.is_false(ctx.tree.walk_projection_rejected)
  end)

  it("被拒时标记 rejected 并回滚到先前移速", function()
    local character = { Controller = { WalkSpeed = 7 } }
    local ctx = run_projection({
      character = character,
      set_fail_at = 1,
      attributes = walk_attributes(),
    })
    assert.is_nil(ctx.projected[1].values.PlayerWalkSpeed)
    assert.is_false(ctx.projected[1].ok)
    assert.matches("^PlayerWalkSpeed: rejected:", ctx.errors[1])
    assert.is_true(ctx.tree.walk_projection_rejected)
    assert.same(7, character.Controller.WalkSpeed)
  end)

  it("被拒且控制器读不出先前移速时不回滚、也不崩", function()
    local write_speed
    local controller = setmetatable({}, {
      __index = function() error("ctrl-boom") end,
      __newindex = function(_, key, value) write_speed = value end,
    })
    local ctx = run_projection({
      character = { Controller = controller },
      set_fail_at = 1,
      attributes = walk_attributes(),
    })
    assert.is_true(ctx.tree.walk_projection_rejected)
    assert.matches("^PlayerWalkSpeed: rejected:", ctx.errors[1])
    assert.is_nil(write_speed, "先前移速未知时不应写回 WalkSpeed")
  end)

  it("被拒且角色根本没有控制器时只标 rejected", function()
    local character = {}
    local ctx = run_projection({ character = character, set_fail_at = 1, attributes = walk_attributes() })
    assert.is_true(ctx.tree.walk_projection_rejected)
    assert.matches("^PlayerWalkSpeed: rejected:", ctx.errors[1])
    assert.is_nil(ctx.projected[1].values.PlayerWalkSpeed)
    assert.is_nil(character.Controller)
  end)

  it("非有限数与负值都归一到 0", function()
    for _, value in ipairs({ math.huge, -5 }) do
      local character = { Controller = { WalkSpeed = 8 } }
      local ctx = run_projection({ character = character, value = value, attributes = walk_attributes() })
      assert.same(0, ctx.projected[1].values.PlayerWalkSpeed, tostring(value))
      assert.same(0, character.Controller.WalkSpeed, tostring(value))
    end
  end)

  it("控制器写入失败时记录 WalkSpeed 错误但保留数值", function()
    local controller = setmetatable({}, {
      __index = function() return 8 end,
      __newindex = function() error("write-boom") end,
    })
    local ctx = run_projection({
      character = { Controller = controller },
      value = 12,
      attributes = walk_attributes(),
    })
    assert.same(12, ctx.projected[1].values.PlayerWalkSpeed)
    assert.is_false(ctx.projected[1].ok)
    assert.matches("^WalkSpeed: ", ctx.errors[1])
  end)
end)
