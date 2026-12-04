
local Spoke = require("common.packages.spoke.api")
local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local AttackView = require("client.views.attack_view")
local Eui = require("tests.support.eui_double")

local function mount(store, sent, notices, opts)
  opts = opts or {}
  local root = Eui.node({ Name = "UIRoot" })
  local view = RootView.mount(root, store, {
    hud = { AttackView.spec({ backpack_open = opts.backpack_open }) },
    services = {
      send_weapon = function(payload) sent[#sent + 1] = payload end,
      notify = function(text) notices[#notices + 1] = text end,
      aim_direction = opts.aim_direction or function() return { x = 0, y = 0.6, z = 0.8 } end,
      get_device_resolution = opts.get_device_resolution or function() return { x = 1920, y = 1080 } end,
    },
    create_node = function(kind, props)
      local node = Eui.node({
        Kind = kind,
        Name = props and props.Name,
        Parent = props and props.Parent,
        Visible = props and props.Visible,
        Text = props and (props.Text or props.ButtonText) or "",
        Position = props and props.Position,
        Size = props and props.Size,
        TouchEnabled = kind == "EUIButton",
      })
      if opts.with_touch and kind == "EUIButton" then
        node.OnTouchBegan = Eui.Signal()
        node.OnTouchEnded = Eui.Signal()
        node.OnTouchCanceled = Eui.Signal()
      end
      return node
    end,
  })
  return root, view
end

local function child(root, name)
  return root:FindFirstChild(name, true)
end

describe("客户端攻击与瞄准投影宿主入口（#300）", function()
  local saved_vector, saved_color

  before_each(function()
    saved_vector = rawget(_G, "Vector2")
    saved_color = rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
  end)

  after_each(function()
    _G.Vector2 = saved_vector
    _G.Color = saved_color
  end)

  it("持武器显示攻击键，点击带相机瞄准上行，失败结果与伤害数字投影后随销毁清掉", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local sent, notices = {}, {}
    local root = mount(store, sent, notices)
    writer:ingest_event("ItemBarState", {
      weapons = { item137 = 1 },
      held = { kind = "weapon", id = "item137" },
      slots = {},
    })
    local control = child(root, "AttackControl")
    local button = child(root, "BtnAttack")
    local label = child(root, "AttackLabel")
    local expected_rect = MainHudLayout.compute({ width = 1920, height = 1080 }).rects.attack_control
    assert.is_not_nil(control)
    assert.is_not_nil(button)
    assert.is_not_nil(label)
    assert.equals(root, control.Parent)
    assert.equals(Tokens.Z.HUD_CONTENT, control.LocalZOrder)
    assert.same({ x = expected_rect.x, y = expected_rect.y }, { x = control.Position.x, y = control.Position.y })
    -- 子按钮相对父容器左下角局部居中，绝不与父容器屏幕坐标二次叠加
    assert.same({ x = expected_rect.w / 2, y = expected_rect.h / 2 }, { x = button.Position.x, y = button.Position.y })
    assert.equals("", button.ButtonText)
    assert.is_true(button.Visible)
    assert.equals("射击", label.Text)

    assert.is_true(Eui.click(button))
    assert.same({ action = "attack", aim = { x = 0, y = 0.6, z = 0.8 } }, sent[#sent])

    writer:ingest_event("WeaponResult", { ok = false, action = "attack", reason = "reloading" })
    assert.equals("换弹中", notices[#notices])

    writer:ingest_event("DamageNotice", {
      amount = 12.4,
      category = "weapon",
      targetUserId = 2,
      position = { x = 1, y = 2, z = 3 },
    })
    local floater = child(root, "DamageFloat")
    assert.is_not_nil(floater)
    assert.equals("12", floater.Text)
    assert.equals(Tokens.Z.HUD_ACCENT, floater.LocalZOrder)
    assert.is_false(floater.TouchEnabled)
    assert.is_true(floater.Position.x > 0 and floater.Position.y > 0, "DamageFloat 不得停留在 (0, 0)")

    writer:set_hud_visible(false)
    assert.is_nil(child(root, "BtnAttack"))
    assert.equals(0, button.OnClicked:Count())

    writer:set_hud_visible(true)
    writer:ingest_event("ItemBarState", {
      weapons = { item137 = 1 },
      held = { kind = "weapon", id = "item137" },
      slots = {},
    })
    button = child(root, "BtnAttack")
    assert.is_not_nil(button)
    root:Destroy()
    assert.is_true(button.Destroyed)
    assert.equals(0, button.OnClicked:Count())
    writer:ingest_event("WeaponResult", { ok = false, reason = "cooldown" })
    assert.is_nil(child(root, "BtnAttack"))
  end)

  it("空手也建攻击键，文案是攻击且点击可发送 action=attack，补齐失败提示", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local sent, notices = {}, {}
    local root = mount(store, sent, notices)
    writer:ingest_event("ItemBarState", { weapons = {}, held = {}, slots = {} })
    local button = child(root, "BtnAttack")
    local label = child(root, "AttackLabel")
    assert.is_not_nil(button)
    assert.is_not_nil(label)
    assert.equals("攻击", label.Text)
    assert.is_true(Eui.click(button))
    assert.equals("attack", sent[#sent].action)

    writer:ingest_event("WeaponResult", { ok = false, action = "attack", reason = "cast-failed" })
    assert.equals("攻击未就绪", notices[#notices])
    writer:ingest_event("WeaponResult", { ok = false, action = "attack", reason = "swing-unavailable" })
    assert.equals("当前无法攻击", notices[#notices])

    writer:ingest_event("ItemBarState", {
      weapons = { item136 = 1 },
      held = { kind = "weapon", id = "item136" },
      slots = {},
    })
    assert.equals("攻击", child(root, "AttackLabel").Text)
    assert.is_not_nil(GameCfg.Ability.MeleeWeapons.item136)
    root:Destroy()
  end)

  it("DamageFloat 向上飘动并在 0.9s 后自动消失，连续同值伤害重置计时与起点", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root = mount(store, {}, {})
    writer:ingest_event("DamageNotice", { amount = 5, category = "weapon" })
    local first = child(root, "DamageFloat")
    assert.is_not_nil(first)
    assert.equals("5", first.Text)
    local start_y = first.Position.y

    -- 推进 0.3s：节点仍在并明显向上飘动
    writer:advance_clock(0.3)
    local mid = child(root, "DamageFloat")
    assert.is_not_nil(mid)
    assert.is_true(mid.Position.y > start_y + 15, "DamageFloat 应明显向上飘动")

    -- 推进至超过 0.85s（总计 0.9s）：自动消失
    writer:advance_clock(0.6)
    assert.is_nil(child(root, "DamageFloat"))

    -- 连续两次同值伤害 5：第二次重置起点与计时器，不会按第一次过期时间提前消失
    writer:ingest_event("DamageNotice", { amount = 5, category = "weapon" })
    local hit1 = child(root, "DamageFloat")
    assert.is_not_nil(hit1)
    writer:advance_clock(0.6)
    assert.is_not_nil(child(root, "DamageFloat"))
    writer:ingest_event("DamageNotice", { amount = 5, category = "weapon" })
    local hit2 = child(root, "DamageFloat")
    assert.is_not_nil(hit2)
    assert.is_not.equal(hit1, hit2)
    assert.equals(start_y, hit2.Position.y)
    -- 再推进 0.4s（距第一次已 1.0s，距第二次仅 0.4s）：仍可见
    writer:advance_clock(0.4)
    assert.is_not_nil(child(root, "DamageFloat"))
    -- 再推进 0.5s（距第二次已 0.9s）：自动消失
    writer:advance_clock(0.5)
    assert.is_nil(child(root, "DamageFloat"))
    root:Destroy()
  end)

  it("长按连发与换弹完全由注入 SpokeClock 短寿命相位驱动，无需引擎 RunService/World", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local sent, notices = {}, {}
    local root = mount(store, sent, notices, { with_touch = true })

    writer:ingest_event("ItemBarState", {
      weapons = { item139 = 1 },
      held = { kind = "weapon", id = "item139" },
      slots = {},
    })
    assert.is_true(GameCfg.Ability.Guns.item139.Auto == true)
    local button = child(root, "BtnAttack")
    button.OnTouchBegan:Fire()
    writer:advance_clock(0.05)
    assert.equals(1, #sent)
    assert.equals("attack", sent[1].action)
    writer:advance_clock(GameCfg.Ability.Guns.item139.IntervalSec)
    assert.equals(2, #sent)
    button.OnTouchEnded:Fire()
    writer:advance_clock(1.0)
    assert.equals(2, #sent)

    writer:ingest_event("ItemBarState", {
      weapons = { item137 = 1 },
      held = { kind = "weapon", id = "item137" },
      slots = {},
    })
    button.OnTouchBegan:Fire()
    writer:advance_clock(GameCfg.Ability.Throw.LongPressSec + 0.1)
    button.OnTouchEnded:Fire()
    assert.equals("reload", sent[#sent].action)
    root:Destroy()
  end)

  it("连发攻击键触发 OnTouchCanceled 后立即停止连发，且长按取消不误发换弹或射击", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local sent, notices = {}, {}
    local root = mount(store, sent, notices, { with_touch = true })

    writer:ingest_event("ItemBarState", {
      weapons = { item139 = 1, item137 = 1 },
      held = { kind = "weapon", id = "item139" },
      slots = {},
    })
    local button = child(root, "BtnAttack")
    button.OnTouchBegan:Fire()
    writer:advance_clock(0.05)
    assert.equals(1, #sent)
    button.OnTouchCanceled:Fire()
    writer:advance_clock(GameCfg.Ability.Guns.item139.IntervalSec * 3)
    assert.equals(1, #sent, "触摸取消后不得继续发送 attack")

    -- 半自动枪长按期间触摸取消不误发 reload/attack
    writer:ingest_event("ItemBarState", {
      weapons = { item139 = 1, item137 = 1 },
      held = { kind = "weapon", id = "item137" },
      slots = {},
    })
    button.OnTouchBegan:Fire()
    writer:advance_clock(GameCfg.Ability.Throw.LongPressSec + 0.1)
    button.OnTouchCanceled:Fire()
    assert.equals(1, #sent)

    root:Destroy()
    assert.equals(0, button.OnTouchCanceled:Count())
  end)

  it("远程武器（#421）：手持枪械显示独立换弹键与实时弹量，满弹/换弹中正确反馈，切近战或展开背包隐藏", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local backpack_open = Spoke.State.new("Test.attack_backpack_open", false)
    local sent, notices = {}, {}
    local root = mount(store, sent, notices, { backpack_open = backpack_open })

    -- 近战武器不显示换弹键与弹量
    writer:ingest_event("ItemBarState", {
      weapons = { item136 = 1, item137 = 1 },
      held = { kind = "weapon", id = "item136" },
      slots = {},
    })
    assert.is_nil(child(root, "BtnReload"))
    assert.is_nil(child(root, "AmmoLabel"))

    -- 切到枪械 item137（基础 10 发）显示独立换弹键与弹量，坐标按 MainHudLayout
    writer:ingest_event("ItemBarState", {
      weapons = { item136 = 1, item137 = 1 },
      held = { kind = "weapon", id = "item137" },
      slots = {},
    })
    local expected = MainHudLayout.compute({ width = 1920, height = 1080 }).rects
    local reload_ctrl = child(root, "ReloadControl")
    local btn_reload = child(root, "BtnReload")
    local ammo_hud = child(root, "AmmoHud")
    local ammo_label = child(root, "AmmoLabel")
    assert.is_not_nil(reload_ctrl)
    assert.is_not_nil(btn_reload)
    assert.is_not_nil(ammo_hud)
    assert.is_not_nil(ammo_label)
    assert.same({ x = expected.reload_button.x, y = expected.reload_button.y },
      { x = reload_ctrl.Position.x, y = reload_ctrl.Position.y })
    assert.same({ x = expected.ammo_label.x, y = expected.ammo_label.y },
      { x = ammo_hud.Position.x, y = ammo_hud.Position.y })
    assert.equals("10/10", ammo_label.Text)
    assert.is_true(btn_reload.Disabled)
    assert.is_false(btn_reload.TouchEnabled)

    -- 商店升级弹容量 1 级（10 -> 15），开火回包同步 14/15，换弹键可点
    writer:ingest_event("ShopResult", { ok = true, kind = "magazine", level = 1 })
    assert.equals("15/15", ammo_label.Text)
    writer:ingest_event("WeaponResult", {
      ok = true, action = "attack", weapon = "item137", ammo = 14, maxAmmo = 15,
    })
    assert.equals("14/15", ammo_label.Text)
    assert.is_false(btn_reload.Disabled)
    assert.is_true(btn_reload.TouchEnabled)

    -- 点击独立换弹键发送 reload，回包后显示换弹中倒计时并禁用按钮，2 秒后回满
    assert.is_true(Eui.click(btn_reload))
    assert.same({ action = "reload" }, sent[#sent])
    writer:ingest_event("WeaponResult", {
      ok = true, action = "reload", weapon = "item137", ammo = 14, maxAmmo = 15, reloadSec = 2,
    })
    assert.truthy(ammo_label.Text:find("换弹", 1, true))
    assert.is_true(btn_reload.Disabled)
    assert.is_false(btn_reload.TouchEnabled)

    writer:advance_clock(1.0)
    assert.truthy(ammo_label.Text:find("换弹", 1, true))
    writer:advance_clock(1.1)
    assert.equals("15/15", ammo_label.Text)
    assert.is_true(btn_reload.Disabled)

    -- 空匣自动换弹回包同步 0/15 -> 换弹中 -> 2 秒后恢复 15/15
    writer:ingest_event("WeaponResult", {
      ok = false, action = "attack", reason = "empty", weapon = "item137",
      ammo = 0, maxAmmo = 15, autoReload = true, reloadSec = 2,
    })
    assert.truthy(ammo_label.Text:find("换弹", 1, true))
    assert.is_true(btn_reload.Disabled)
    writer:advance_clock(2.1)
    assert.equals("15/15", ammo_label.Text)

    -- 背包展开时隐藏/卸载换弹键与弹量；收起后恢复
    backpack_open:set(true)
    assert.is_nil(child(root, "BtnReload"))
    assert.is_nil(child(root, "AmmoLabel"))
    backpack_open:set(false)
    assert.is_not_nil(child(root, "BtnReload"))
    assert.is_not_nil(child(root, "AmmoLabel"))

    -- 切回近战武器后彻底销毁且信号连接归零
    local reload_btn_before = child(root, "BtnReload")
    writer:ingest_event("ItemBarState", {
      weapons = { item136 = 1, item137 = 1 },
      held = { kind = "weapon", id = "item136" },
      slots = {},
    })
    assert.is_nil(child(root, "BtnReload"))
    assert.is_nil(child(root, "AmmoLabel"))
    assert.is_true(reload_btn_before.Destroyed)
    assert.equals(0, reload_btn_before.OnClicked:Count())

    root:Destroy()
  end)
end)
