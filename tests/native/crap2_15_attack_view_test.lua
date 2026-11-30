-- 切片 15：attack_view 拆分后新增分支（弹量同步、换弹计时、失败文案、飘字过滤）的行为锁。
local GameCfg = require("common.game_cfg")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local AttackView = require("client.views.attack_view")
local Eui = require("tests.support.eui_double")

local function child(root, name) return root:FindFirstChild(name, true) end

local RELOAD_SEC = GameCfg.Ability.GunShared.ReloadSec

describe("攻击视图弹量、换弹与飘字投影（切片 15）", function()
  local saved_vector, saved_color, ctx

  local function mount()
    local root = Eui.node({ Name = "UIRoot" })
    RootView.mount(root, ctx.store, {
      hud = { AttackView.spec() },
      services = {
        send_weapon = function(payload) ctx.sent[#ctx.sent + 1] = payload end,
        notify = function(text) ctx.notices[#ctx.notices + 1] = text end,
        aim_direction = function() return { x = 0, y = 0.6, z = 0.8 } end,
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
      },
      create_node = function(kind, props)
        return Eui.node({
          Kind = kind, Name = props and props.Name, Parent = props and props.Parent,
          Visible = props and props.Visible,
          Text = props and (props.Text or props.ButtonText) or "",
          Position = props and props.Position, Size = props and props.Size,
          TouchEnabled = kind == "EUIButton",
        })
      end,
    })
    return root
  end

  local function hold_gun(writer)
    writer:ingest_event("ItemBarState", {
      weapons = { item137 = 1 }, held = { kind = "weapon", id = "item137" }, slots = {},
    })
  end

  before_each(function()
    saved_vector, saved_color = rawget(_G, "Vector2"), rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    ctx = { sent = {}, notices = {} }
    ctx.store, ctx.writer = ClientStore.new({ initial_now = 100 })
    ctx.root = mount()
    hold_gun(ctx.writer)
    ctx.label, ctx.reload = child(ctx.root, "AmmoLabel"), child(ctx.root, "BtnReload")
  end)

  after_each(function()
    ctx.root:Destroy()
    _G.Vector2, _G.Color = saved_vector, saved_color
  end)

  it("换弹回执开启计时，跨过换弹秒数后补满并禁用按钮", function()
    assert.is_not_nil(ctx.label)
    assert.is_not_nil(ctx.reload)
    local full = ctx.label.Text
    assert.matches("/", full, 1, true)
    ctx.writer:ingest_event("WeaponResult", { ok = true, action = "ammo", ammo = 4, maxAmmo = 10 })
    assert.same("4/10", ctx.label.Text)
    assert.is_false(ctx.reload.Disabled)
    assert.is_true(Eui.click(ctx.reload))
    assert.same({ action = "reload" }, ctx.sent[#ctx.sent])
    ctx.writer:ingest_event("WeaponResult", { ok = false, action = "reload", reason = "reloading" })
    assert.matches("换弹中", ctx.label.Text, 1, true)
    assert.is_true(ctx.reload.Disabled)
    ctx.writer:advance_clock(RELOAD_SEC + 0.2)
    assert.same("10/10", ctx.label.Text)
    assert.is_true(ctx.reload.Disabled)
    assert.matches("换弹", child(ctx.reload, "LabelButtonText").Text, 1, true)
  end)

  it("弹量回执写数与剩余秒数，缺省换弹秒数只写数", function()
    ctx.writer:ingest_event("WeaponResult", { ok = true, action = "ammo", ammo = 7, maxAmmo = 10, reloadSec = 2 })
    assert.matches("换弹中", ctx.label.Text, 1, true)
    ctx.writer:ingest_event("WeaponResult", { ok = true, action = "ammo", ammo = 7, maxAmmo = 10 })
    assert.same("7/10", ctx.label.Text)
    assert.is_false(ctx.reload.Disabled)
    assert.matches("换弹", child(ctx.reload, "LabelButtonText").Text, 1, true)
  end)

  it("满弹回执补满弹匣，非法数值与非表载荷不写入", function()
    ctx.writer:ingest_event("WeaponResult", { ok = true, action = "ammo", ammo = 3, maxAmmo = 10 })
    assert.same("3/10", ctx.label.Text)
    ctx.writer:ingest_event("WeaponResult", { ok = false, action = "attack", reason = "mag-full" })
    assert.same("10/10", ctx.label.Text)
    ctx.writer:ingest_event("WeaponResult", { ok = true, action = "ammo", ammo = -1, maxAmmo = 0 })
    assert.same("10/10", ctx.label.Text)
    local sent, notices = #ctx.sent, #ctx.notices
    ctx.writer:ingest_event("WeaponResult", "不是表")
    assert.same(sent, #ctx.sent)
    assert.same(notices, #ctx.notices)
  end)

  it("空匣自动换弹回执直接进入换弹态", function()
    ctx.writer:ingest_event("WeaponResult", { ok = false, action = "attack", reason = "empty", autoReload = true })
    assert.matches("换弹中", ctx.label.Text, 1, true)
    assert.is_true(ctx.reload.Disabled)
  end)

  it("武器失败回执翻成玩家文案，未知原因走兜底", function()
    ctx.writer:ingest_event("WeaponResult", { ok = false, action = "attack", reason = "reloading" })
    assert.same("换弹中", ctx.notices[#ctx.notices])
    ctx.writer:ingest_event("WeaponResult", { ok = false, action = "attack", reason = "???" })
    assert.matches("武器操作失败", ctx.notices[#ctx.notices], 1, true)
    local notices = #ctx.notices
    ctx.writer:ingest_event("WeaponResult", { ok = true, action = "reload" })
    assert.same(notices, #ctx.notices)
  end)

  it("伤害回执只收有限数，非法数值不建飘字", function()
    ctx.writer:ingest_event("DamageNotice", { amount = "abc" })
    assert.is_nil(child(ctx.root, "DamageFloat"))
    ctx.writer:ingest_event("DamageNotice", { amount = 12.4, critical = true })
    assert.same("12", child(ctx.root, "DamageFloat").Text)
    ctx.writer:ingest_event("DamageNotice", { amount = 7 })
    assert.same("7", child(ctx.root, "DamageFloat").Text)
  end)
end)
