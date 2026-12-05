-- 第 6 节 战斗与成长（基础战斗、近战/枪械/爆炸物/换弹/表真源/连发火箭筒）黑盒行为断言。
-- 覆盖条款：6-01, 6-02, 6-03, 6-04, 6-05, 6-06, 6-07, 6-09, 6-10, 6-11, 6-12, 6-28。

local GameCfg = require("common.rules.game_cfg")
local Weapon = require("tests.support.weapon_world")
local SwingRegistry = require("server.rules.swing_registry")
local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local AttackView = require("client.views.attack")

local function shop_good_by_item(item_id)
  for _, row in ipairs(GameCfg.Shop.Goods) do
    if row.ItemId == item_id then return row end
  end
  return nil
end

local function mount_attack_view(store, sent)
  local root = Eui.node({ Name = "UIRoot" })
  local view = RootView.mount(root, store, {
    hud = { AttackView.spec() },
    services = {
      send_weapon = function(payload) sent[#sent + 1] = payload end,
      notify = function() end,
      aim_direction = function() return { x = 0, y = 0, z = 1 } end,
      get_device_resolution = function() return { x = 1920, y = 1080 } end,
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
      if kind == "EUIButton" then
        node.OnTouchBegan = Eui.Signal()
        node.OnTouchEnded = Eui.Signal()
        node.OnTouchCanceled = Eui.Signal()
      end
      return node
    end,
  })
  return root, view
end

describe("第 6 节 战斗与成长：武器、换弹、连发与爆炸物黑盒断言", function()
  local ctx
  local saved_vector2, saved_color

  before_each(function()
    saved_vector2, saved_color = rawget(_G, "Vector2"), rawget(_G, "Color")
    ctx = Weapon.new()
    ctx:set_up()
  end)

  after_each(function()
    if ctx then ctx:tear_down(); ctx = nil end
    _G.Vector2, _G.Color = saved_vector2, saved_color
  end)

  it("6-01 空手攻击造成 5 点伤害、攻击间隔 0.5 秒、命中范围 2 米", function()
    -- 默认不装备任何武器（空手）
    assert.are.equal(5, GameCfg.Ability.Unarmed.Damage)
    assert.are.equal(0.5, GameCfg.Ability.Unarmed.IntervalSec)
    assert.are.equal(2, GameCfg.Ability.Unarmed.Range)

    local reply = ctx:attack(ctx.player)
    assert.is_true(reply and reply.ok)
    local swing = SwingRegistry.peek_swing(ctx.player.UserId)
    assert.is_table(swing)
    assert.are.equal(5, swing.damage)
    assert.are.equal(2, swing.range)

    -- 0.4 秒内仍在冷却期，拒绝攻击
    ctx:advance(0.4)
    local cd_reply = ctx:attack(ctx.player)
    assert.is_false(cd_reply and cd_reply.ok)
    assert.are.equal("cooldown", cd_reply.reason)

    -- 满 0.5 秒后可再次攻击
    ctx:advance(0.11)
    local next_reply = ctx:attack(ctx.player)
    assert.is_true(next_reply and next_reply.ok)
  end)

  it("6-02 指虎、匕首、斧头的近战命中范围分别为 2 米、3 米、4 米", function()
    local expected = {
      { id = "item134", range = 2 }, -- 指虎
      { id = "item135", range = 3 }, -- 匕首
      { id = "item136", range = 4 }, -- 斧头
    }
    for _, case in ipairs(expected) do
      ctx:equip(ctx.player, case.id)
      local reply = ctx:attack(ctx.player)
      assert.is_true(reply and reply.ok, "攻击失败: " .. case.id)
      local swing = SwingRegistry.peek_swing(ctx.player.UserId)
      assert.is_table(swing)
      assert.are.equal(case.range, swing.range)
      ctx:advance(1.5)
    end
  end)

  it("6-03 普通子弹备弹无限，只受弹匣容量限制，多次打空换弹均可补满", function()
    ctx:equip(ctx.player, "item138") -- 霰弹枪基础弹容 2
    local mag = GameCfg.Ability.Guns.item138.Magazine
    assert.are.equal(2, mag)

    -- 连续打空并换弹 3 轮，无需任何备弹物品也能无限补满
    for _ = 1, 3 do
      local r1 = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
      assert.is_true(r1 and r1.ok)
      assert.are.equal(1, r1.ammo)
      ctx:advance(GameCfg.Ability.Guns.item138.IntervalSec)

      local r2 = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
      assert.is_true(r2 and r2.ok)
      assert.are.equal(0, r2.ammo)
      ctx:advance(GameCfg.Ability.Guns.item138.IntervalSec)

      -- 空匣再次射击触发自动换弹（返回 empty），等待 2 秒换弹完成后弹匣再次回满
      local empty_reply = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
      assert.is_false(empty_reply and empty_reply.ok)
      assert.are.equal("empty", empty_reply.reason)
      ctx:advance(GameCfg.Ability.GunShared.ReloadSec + 0.05)

      local r3 = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
      assert.is_true(r3 and r3.ok)
      assert.are.equal(1, r3.ammo)
      ctx:advance(GameCfg.Ability.Guns.item138.IntervalSec)
      ctx:reload(ctx.player)
      ctx:advance(GameCfg.Ability.GunShared.ReloadSec + 0.05)
    end
  end)

  it("6-04 空匣自动换弹，手动换弹与自动换弹耗时相同均为 2 秒", function()
    assert.are.equal(2, GameCfg.Ability.GunShared.ReloadSec)
    ctx:equip(ctx.player, "item142") -- 火箭筒弹容 1

    -- 1. 打空后空匣触发自动换弹：1.9 秒时仍在换弹中拒绝射击，满 2.0 秒后可射
    local r1 = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
    assert.is_true(r1 and r1.ok)
    assert.are.equal(0, r1.ammo)
    ctx:advance(GameCfg.Ability.Guns.item142.IntervalSec)
    local auto_start = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
    assert.is_false(auto_start and auto_start.ok)
    assert.are.equal("empty", auto_start.reason)

    ctx:advance(1.9)
    local during_auto = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
    assert.is_false(during_auto and during_auto.ok)
    assert.are.equal("reloading", during_auto.reason)
    ctx:advance(0.15)
    local after_auto = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
    assert.is_true(after_auto and after_auto.ok)

    -- 2. 切手枪（弹容 10），打 1 发后手动换弹，同样耗时 2 秒
    ctx:advance(2.5)
    ctx:equip(ctx.player, "item137")
    assert.is_true(ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } }).ok)
    local manual = ctx:reload(ctx.player)
    assert.is_true(manual and manual.ok)
    ctx:advance(1.9)
    local during_manual = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
    assert.is_false(during_manual and during_manual.ok)
    assert.are.equal("reloading", during_manual.reason)
    ctx:advance(0.15)
    local after_manual = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
    assert.is_true(after_manual and after_manual.ok)
    assert.are.equal(9, after_manual.ammo)
  end)

  it("6-05 冲锋枪、自动步枪与连发火箭筒支持长按连续攻击，其余武器按次攻击", function()
    local expected_auto = {
      item139 = true, -- 冲锋枪
      item140 = true, -- 自动步枪
      item165 = true, -- 武器大奖自动步枪
      item166 = true, -- 连发火箭筒
    }
    -- 核对全部枪械配置：仅这 3 把为 Auto = true（及同类自动步枪大奖检查）
    assert.is_true(GameCfg.Ability.Guns.item139.Auto == true)
    assert.is_true(GameCfg.Ability.Guns.item140.Auto == true)
    assert.is_true(GameCfg.Ability.Guns.item166.Auto == true)
    for id, cfg in pairs(GameCfg.Ability.Guns) do
      if not expected_auto[id] then
        assert.is_true(cfg.Auto ~= true, "非连发枪械不应开启 Auto: " .. id)
      end
    end

    -- 客户端 AttackView 长按行为：装备冲锋枪(item139)长按期间随帧自动连发，装备手枪(item137)长按只发 1 次
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    local store, writer = ClientStore.new({ initial_now = 100 })
    local sent = {}
    local root, view = mount_attack_view(store, sent)

    writer:ingest_event("ItemBarState", {
      weapons = { item139 = 1, item137 = 1 },
      held = { kind = "weapon", id = "item139" },
      slots = {},
    })
    local btn = root:FindFirstChild("BtnAttack", true)
    btn.OnTouchBegan:Fire()
    writer:step_clock(0.2, 100.2)
    writer:step_clock(0.2, 100.4)
    btn.OnTouchEnded:Fire()
    assert.is_true(#sent >= 2, "冲锋枪长按应连续触发多次攻击")

    local count_before = #sent
    writer:ingest_event("ItemBarState", {
      weapons = { item139 = 1, item137 = 1 },
      held = { kind = "weapon", id = "item137" },
      slots = {},
    })
    btn = root:FindFirstChild("BtnAttack", true)
    btn.OnTouchBegan:Fire()
    writer:step_clock(1.2, 101.6)
    writer:step_clock(1.2, 102.8)
    btn.OnTouchEnded:Fire()
    -- 手枪不启用长按连发（OnTouchBegan 不额外启动连发，仅按次触发）
    assert.is_true(#sent - count_before <= 1)
    view:dispose()
  end)

  it("6-06 商店普通枪械与近战武器的伤害、间隔与基础弹容量以商店商品表为准", function()
    local melee_ids = { "item134", "item135", "item136" }
    for _, id in ipairs(melee_ids) do
      local good = shop_good_by_item(id)
      local cfg = GameCfg.Ability.MeleeWeapons[id]
      assert.is_table(good, "商店缺少近战武器: " .. id)
      assert.is_table(cfg)
      assert.is_true(cfg.Damage > 0)
      assert.is_true(cfg.IntervalSec > 0)
    end
    -- 核对商店枪械：手枪/霰弹枪/冲锋枪/自动步枪/狙击枪/火箭筒
    local gun_table = {
      item137 = { Damage = 10, IntervalSec = 1.0, Magazine = 10 },
      item138 = { Damage = 20, IntervalSec = 1.5, Magazine = 2 },
      item139 = { Damage = 13, IntervalSec = 0.15, Magazine = 30 },
      item140 = { Damage = 20, IntervalSec = 0.2, Magazine = 30 },
      item141 = { Damage = 200, IntervalSec = 1.5, Magazine = 5 },
      item142 = { Damage = 500, IntervalSec = 2.0, Magazine = 1 },
    }
    for id, exp in pairs(gun_table) do
      assert.is_table(shop_good_by_item(id), "商店缺少枪械: " .. id)
      local cfg = GameCfg.Ability.Guns[id]
      assert.are.equal(exp.Damage, cfg.Damage)
      assert.are.equal(exp.IntervalSec, cfg.IntervalSec)
      assert.are.equal(exp.Magazine, cfg.Magazine)
    end
  end)

  it("6-07 武器大奖（152~166）的数值以物品表为准，全部存在于物品表与战斗配置中", function()
    for num = 152, 166 do
      local id = "item" .. tostring(num)
      local def = GameCfg.Items.Definitions[id]
      assert.is_table(def, "物品表缺少武器大奖: " .. id)
      local cfg = GameCfg.Ability.MeleeWeapons[id] or GameCfg.Ability.Guns[id]
      assert.is_table(cfg, "战斗配置缺少武器大奖: " .. id)
      assert.is_true(cfg.Damage > 0)
    end
    -- 典型以物品表为准的武器大奖数值校验
    assert.are.equal(15, GameCfg.Ability.MeleeWeapons.item152.Damage)
    assert.are.equal(40, GameCfg.Ability.MeleeWeapons.item159.Damage)
    assert.are.equal(68, GameCfg.Ability.MeleeWeapons.item161.Damage)
    assert.are.equal(500, GameCfg.Ability.Guns.item166.Damage)
  end)

  it("6-09 火箭筒直击与 5 米范围爆炸分开结算，同一目标不因同一段伤害重复命中", function()
    ctx:equip(ctx.player, "item142") -- 火箭筒直击 500，溅射 100 / 5 米
    local near_target = Weapon.player(44)
    local far_target = Weapon.player(45)
    ctx:_add(near_target)
    ctx:_add(far_target)

    ctx.other.Character.Position = { x = 0, y = 2, z = 10 }      -- 直击目标
    near_target.Character.Position = { x = 3, y = 2, z = 10 }    -- 距爆点 3 米（5 米内）
    far_target.Character.Position = { x = 8, y = 2, z = 10 }     -- 距爆点 8 米（5 米外）

    ctx.rayHit = {
      Instance = ctx.other.Character,
      Position = { x = 0, y = 2, z = 10 },
    }
    local reply = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
    assert.is_true(reply and reply.ok)

    local direct_other, splash_other, splash_near, hit_far = 0, 0, 0, 0
    for _, entry in ipairs(ctx.applied) do
      if entry.target == ctx.other then
        if entry.amount == 500 then direct_other = direct_other + 1
        elseif entry.amount == 100 then splash_other = splash_other + 1 end
      elseif entry.target == near_target then
        if entry.amount == 100 then splash_near = splash_near + 1 end
      elseif entry.target == far_target then
        hit_far = hit_far + 1
      end
    end
    -- 直击目标恰好受 1 次直击(500)且不被范围爆炸重复命中；5 米内邻近目标受 1 次范围爆炸(100)
    assert.are.equal(1, direct_other)
    assert.are.equal(0, splash_other)
    assert.are.equal(1, splash_near)
    -- 5 米外目标不受伤
    assert.are.equal(0, hit_far)
  end)

  it("6-10 爆炸物每次投掷消耗一件，耗尽后不可再投掷", function()
    local slot = ctx:give_explosive(ctx.player, "item143", 2)
    assert.are.equal(2, ctx.data:item_bar_item_count("item143"))

    local r1 = ctx:throw(ctx.player, slot, { x = 0, y = 2, z = 10 })
    assert.is_true(r1 and r1.ok)
    assert.are.equal(1, ctx.data:item_bar_item_count("item143"))

    local r2 = ctx:throw(ctx.player, slot, { x = 0, y = 2, z = 10 })
    assert.is_true(r2 and r2.ok)
    assert.are.equal(0, ctx.data:item_bar_item_count("item143"))

    local r3 = ctx:throw(ctx.player, slot, { x = 0, y = 2, z = 10 })
    assert.is_false(r3 and r3.ok)
  end)

  it("6-11 单击投掷爆炸物向前方 20 米抛出，自定义落点在 20 米射程内按选定点落地", function()
    assert.are.equal(20, GameCfg.Ability.Throw.Range)
    local slot = ctx:give_explosive(ctx.player, "item143", 2)
    ctx.player.Character.Position = { x = 0, y = 2, z = 0 }

    -- 1. 单击投掷（不传 target）：默认落点在前方 20 米 (0, 2, 20)
    ctx.other.Character.Position = { x = 0, y = 2, z = 20 }
    local r1 = ctx:throw(ctx.player, slot, nil)
    assert.is_true(r1 and r1.ok)
    ctx:advance(GameCfg.Ability.Throw.FlightSec + 0.05)
    assert.is_true(#ctx.applied >= 1)
    assert.are.equal(ctx.other, ctx.applied[1].target)

    -- 2. 长按选定落点 (6, 2, 8)（距玩家 10 米）：松开后投向选定点并命中该点目标
    ctx.applied = {}
    ctx.other.Character.Position = { x = 6, y = 2, z = 8 }
    local r2 = ctx:throw(ctx.player, slot, { x = 6, y = 2, z = 8 })
    assert.is_true(r2 and r2.ok)
    ctx:advance(GameCfg.Ability.Throw.FlightSec + 0.05)
    assert.is_true(#ctx.applied >= 1)
    assert.are.equal(ctx.other, ctx.applied[1].target)
  end)

  it("6-12 爆炸落地时对 5 米范围内的目标结算爆炸伤害，范围外不受伤", function()
    assert.are.equal(5, GameCfg.Ability.Throw.ExplosionRadius)
    local slot = ctx:give_explosive(ctx.player, "item143", 1) -- 手雷基础伤害 100
    local outside = Weapon.player(46)
    ctx:_add(outside)

    local center = { x = 0, y = 2, z = 10 }
    ctx.other.Character.Position = { x = 4.5, y = 2, z = 10 } -- 4.5 米内
    outside.Character.Position = { x = 6.0, y = 2, z = 10 }   -- 6.0 米外

    local reply = ctx:throw(ctx.player, slot, center)
    assert.is_true(reply and reply.ok)
    ctx:advance(GameCfg.Ability.Throw.FlightSec + 0.05)

    local hit_inside, hit_outside = 0, 0
    for _, entry in ipairs(ctx.applied) do
      if entry.target == ctx.other then
        hit_inside = hit_inside + 1
        assert.are.equal(GameCfg.Ability.Explosives.item143.Damage, entry.amount)
      elseif entry.target == outside then
        hit_outside = hit_outside + 1
      end
    end
    assert.are.equal(1, hit_inside)
    assert.are.equal(0, hit_outside)
  end)

  it("6-28 连发火箭筒直击 500 点、周围 5 米 100 点、射击间隔 1 秒、基础弹容量 10", function()
    local cfg = GameCfg.Ability.Guns.item166
    assert.are.equal(500, cfg.Damage)
    assert.are.equal(100, cfg.Splash.Damage)
    assert.are.equal(5, cfg.Splash.Radius)
    assert.are.equal(1.0, cfg.IntervalSec)
    assert.are.equal(10, cfg.Magazine)

    ctx:equip(ctx.player, "item166")
    local near = Weapon.player(47)
    ctx:_add(near)
    ctx.other.Character.Position = { x = 0, y = 2, z = 10 }
    near.Character.Position = { x = 4, y = 2, z = 10 }
    ctx.rayHit = { Instance = ctx.other.Character, Position = { x = 0, y = 2, z = 10 } }

    local r1 = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
    assert.is_true(r1 and r1.ok)
    assert.are.equal(9, r1.ammo)

    local direct_dmg, splash_near = 0, 0
    for _, entry in ipairs(ctx.applied) do
      if entry.target == ctx.other and entry.amount == 500 then direct_dmg = entry.amount end
      if entry.target == near and entry.amount == 100 then splash_near = entry.amount end
    end
    assert.are.equal(500, direct_dmg)
    assert.are.equal(100, splash_near)

    -- 0.9 秒冷却拒绝，1.0 秒后可再次连发
    ctx:advance(0.9)
    assert.is_false(ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } }).ok)
    ctx:advance(0.15)
    local r2 = ctx:attack(ctx.player, { aim = { x = 0, y = 0, z = 1 } })
    assert.is_true(r2 and r2.ok)
    assert.are.equal(8, r2.ammo)
  end)
end)
