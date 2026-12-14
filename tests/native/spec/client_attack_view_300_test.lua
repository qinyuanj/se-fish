local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local AttackView = require("client.views.attack")
local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")

describe("客户端攻击与瞄准投影宿主入口（#300）", function()
  Host.use_globals()

  local function mount(opts)
    opts = opts or {}
    local sent = {}
    return Host.mount({
      initial_now = 100,
      sent = sent,
      hud = { AttackView.spec({ backpack_open = opts.backpack_open }) },
      services = {
        send_weapon = function(payload) sent[#sent + 1] = payload end,
        aim_direction = opts.aim_direction or function() return { x = 0, y = 0.6, z = 0.8 } end,
        get_device_resolution = opts.get_device_resolution,
      },
    })
  end

  it("持武器显示攻击键，点击带相机瞄准上行，失败结果与伤害数字投影后随销毁清掉", function()
    local env = mount()
    env:ingest("ItemBarState", { weapons = { item137 = 1 }, held = { kind = "weapon", id = "item137" }, slots = {} })
    local control, button, label = env:child("AttackControl"), env:child("BtnAttack"), env:child("AttackLabel")
    local expected_rect = MainHudLayout.compute({ width = 1920, height = 1080 }).rects.attack_control
    assert.equals(env.root, control.Parent)
    assert.equals(Tokens.Z.HUD_CONTENT, control.LocalZOrder)
    assert.same({ x = expected_rect.x, y = expected_rect.y }, { x = control.Position.x, y = control.Position.y })
    assert.same({ x = expected_rect.w / 2, y = expected_rect.h / 2 }, { x = button.Position.x, y = button.Position.y })
    assert.equals("", button.ButtonText)
    assert.is_true(button.Visible)
    assert.equals("射击", label.Text)

    assert.is_true(Eui.click(button))
    assert.same({ action = "attack", aim = { x = 0, y = 0.6, z = 0.8 } }, env.sent[#env.sent])

    env:ingest("WeaponResult", { ok = false, action = "attack", reason = "reloading" })
    assert.equals("换弹中", env.notices[#env.notices])

    env:ingest("DamageNotice", { amount = 12.4, category = "weapon", targetUserId = 2, position = { x = 1, y = 2, z = 3 } })
    local floater = env:child("DamageFloat")
    assert.is_not_nil(floater)
    assert.equals("12", floater.Text)
    assert.equals(Tokens.Z.HUD_ACCENT, floater.LocalZOrder)
    assert.is_false(floater.TouchEnabled)
    assert.is_true(floater.Position.x > 0 and floater.Position.y > 0, "DamageFloat 不得停留在 (0, 0)")

    env.writer:set_hud_visible(false)
    assert.is_nil(env:child("BtnAttack"))
    assert.equals(0, button.OnClicked:Count())

    env.writer:set_hud_visible(true)
    env:ingest("ItemBarState", { weapons = { item137 = 1 }, held = { kind = "weapon", id = "item137" }, slots = {} })
    button = env:child("BtnAttack")
    assert.is_not_nil(button)
    env.root:Destroy()
    env:assert_cleaned({ button }, false, "销毁攻击键")
    env:ingest("WeaponResult", { ok = false, reason = "cooldown" })
    assert.is_nil(env:child("BtnAttack"))
  end)

  it("空手也建攻击键，文案是攻击且点击可发送 action=attack，补齐失败提示", function()
    local env = mount()
    env:ingest("ItemBarState", { weapons = {}, held = {}, slots = {} })
    local button = env:child("BtnAttack")
    assert.equals("攻击", env:child("AttackLabel").Text)
    assert.is_true(Eui.click(button))
    assert.equals("attack", env.sent[#env.sent].action)

    for _, step in ipairs({
      { reason = "cast-failed", text = "攻击未就绪" },
      { reason = "swing-unavailable", text = "当前无法攻击" },
    }) do
      env:ingest("WeaponResult", { ok = false, action = "attack", reason = step.reason })
      assert.equals(step.text, env.notices[#env.notices])
    end

    env:ingest("ItemBarState", { weapons = { item136 = 1 }, held = { kind = "weapon", id = "item136" }, slots = {} })
    assert.equals("攻击", env:child("AttackLabel").Text)
    assert.is_not_nil(GameCfg.Ability.MeleeWeapons.item136)
    env.root:Destroy()
  end)

  it("DamageFloat 向上飘动并在 0.9s 后自动消失，连续同值伤害重置计时与起点", function()
    local env = mount()
    env:ingest("DamageNotice", { amount = 5, category = "weapon" })
    local first = env:child("DamageFloat")
    assert.equals("5", first.Text)
    local start_y = first.Position.y

    env:advance(0.3)
    assert.is_true(env:child("DamageFloat").Position.y > start_y + 15, "DamageFloat 应明显向上飘动")
    env:advance(0.6)
    assert.is_nil(env:child("DamageFloat"))

    env:ingest("DamageNotice", { amount = 5, category = "weapon" })
    local hit1 = env:child("DamageFloat")
    env:advance(0.6)
    assert.is_not_nil(env:child("DamageFloat"))
    env:ingest("DamageNotice", { amount = 5, category = "weapon" })
    local hit2 = env:child("DamageFloat")
    assert.is_not.equal(hit1, hit2)
    assert.equals(start_y, hit2.Position.y)
    env:advance(0.4)
    assert.is_not_nil(env:child("DamageFloat"))
    env:advance(0.5)
    assert.is_nil(env:child("DamageFloat"))
    env.root:Destroy()
  end)

  it("长按连发与换弹完全由注入 SpokeClock 短寿命相位驱动，无需引擎 RunService/World", function()
    local env = mount()
    env:ingest("ItemBarState", { weapons = { item139 = 1 }, held = { kind = "weapon", id = "item139" }, slots = {} })
    assert.is_true(GameCfg.Ability.Guns.item139.Auto == true)
    local button = env:child("BtnAttack")
    button.OnTouchBegan:Fire()
    env:advance(0.05)
    assert.equals(1, #env.sent)
    assert.equals("attack", env.sent[1].action)
    env:advance(GameCfg.Ability.Guns.item139.IntervalSec)
    assert.equals(2, #env.sent)
    button.OnTouchEnded:Fire()
    env:advance(1.0)
    assert.equals(2, #env.sent)

    env:ingest("ItemBarState", { weapons = { item137 = 1 }, held = { kind = "weapon", id = "item137" }, slots = {} })
    button.OnTouchBegan:Fire()
    env:advance(GameCfg.Ability.Throw.LongPressSec + 0.1)
    button.OnTouchEnded:Fire()
    assert.equals("reload", env.sent[#env.sent].action)
    env.root:Destroy()
  end)

  it("连发攻击键触发 OnTouchCanceled 后立即停止连发，且长按取消不误发换弹或射击", function()
    local env = mount()
    env:ingest("ItemBarState", { weapons = { item139 = 1, item137 = 1 }, held = { kind = "weapon", id = "item139" }, slots = {} })
    local button = env:child("BtnAttack")
    button.OnTouchBegan:Fire()
    env:advance(0.05)
    assert.equals(1, #env.sent)
    button.OnTouchCanceled:Fire()
    env:advance(GameCfg.Ability.Guns.item139.IntervalSec * 3)
    assert.equals(1, #env.sent, "触摸取消后不得继续发送 attack")

    env:ingest("ItemBarState", { weapons = { item139 = 1, item137 = 1 }, held = { kind = "weapon", id = "item137" }, slots = {} })
    button.OnTouchBegan:Fire()
    env:advance(GameCfg.Ability.Throw.LongPressSec + 0.1)
    button.OnTouchCanceled:Fire()
    assert.equals(1, #env.sent)

    env.root:Destroy()
    assert.equals(0, button.OnTouchCanceled:Count())
  end)

  it("远程武器（#421）：手持枪械显示独立换弹键与实时弹量，满弹/换弹中正确反馈，切近战或展开背包隐藏", function()
    local backpack_open = Spoke.State.new("Test.attack_backpack_open", false)
    local env = mount({ backpack_open = backpack_open })

    env:ingest("ItemBarState", { weapons = { item136 = 1, item137 = 1 }, held = { kind = "weapon", id = "item136" }, slots = {} })
    assert.is_nil(env:child("BtnReload"))
    assert.is_nil(env:child("AmmoLabel"))

    env:ingest("ItemBarState", { weapons = { item136 = 1, item137 = 1 }, held = { kind = "weapon", id = "item137" }, slots = {} })
    local expected = MainHudLayout.compute({ width = 1920, height = 1080 }).rects
    local reload_ctrl, btn_reload, ammo_hud, ammo_label = env:child("ReloadControl"), env:child("BtnReload"), env:child("AmmoHud"), env:child("AmmoLabel")
    assert.same({ x = expected.reload_button.x, y = expected.reload_button.y }, { x = reload_ctrl.Position.x, y = reload_ctrl.Position.y })
    assert.same({ x = expected.ammo_label.x, y = expected.ammo_label.y }, { x = ammo_hud.Position.x, y = ammo_hud.Position.y })
    assert.equals("10/10", ammo_label.Text)
    assert.is_true(btn_reload.Disabled)
    assert.is_false(btn_reload.TouchEnabled)

    env:ingest("ShopResult", { ok = true, kind = "magazine", level = 1 })
    assert.equals("15/15", ammo_label.Text)
    env:ingest("WeaponResult", { ok = true, action = "attack", weapon = "item137", ammo = 14, maxAmmo = 15 })
    assert.equals("14/15", ammo_label.Text)
    assert.is_false(btn_reload.Disabled)
    assert.is_true(btn_reload.TouchEnabled)

    assert.is_true(Eui.click(btn_reload))
    assert.same({ action = "reload" }, env.sent[#env.sent])
    env:ingest("WeaponResult", { ok = true, action = "reload", weapon = "item137", ammo = 14, maxAmmo = 15, reloadSec = 2 })
    assert.truthy(ammo_label.Text:find("换弹", 1, true))
    assert.is_true(btn_reload.Disabled)
    assert.is_false(btn_reload.TouchEnabled)

    env:advance(1.0)
    assert.truthy(ammo_label.Text:find("换弹", 1, true))
    env:advance(1.1)
    assert.equals("15/15", ammo_label.Text)
    assert.is_true(btn_reload.Disabled)

    env:ingest("WeaponResult", { ok = false, action = "attack", reason = "empty", weapon = "item137", ammo = 0, maxAmmo = 15, autoReload = true, reloadSec = 2 })
    assert.truthy(ammo_label.Text:find("换弹", 1, true))
    assert.is_true(btn_reload.Disabled)
    env:advance(2.1)
    assert.equals("15/15", ammo_label.Text)

    backpack_open:set(true)
    assert.is_nil(env:child("BtnReload"))
    assert.is_nil(env:child("AmmoLabel"))
    backpack_open:set(false)
    local reload_btn_before = env:child("BtnReload")
    assert.is_not_nil(reload_btn_before)
    assert.is_not_nil(env:child("AmmoLabel"))

    env:ingest("ItemBarState", { weapons = { item136 = 1, item137 = 1 }, held = { kind = "weapon", id = "item136" }, slots = {} })
    assert.is_nil(env:child("BtnReload"))
    assert.is_nil(env:child("AmmoLabel"))
    env:assert_cleaned({ reload_btn_before }, false, "切回近战")
    env.root:Destroy()
  end)
end)
