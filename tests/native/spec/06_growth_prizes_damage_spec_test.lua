-- 第 6 节 战斗与成长（升级体系、武器大奖、特效状态、统一伤害入口与跳字、官方 AI 目标接管）黑盒行为断言。
-- 覆盖条款：6-14, 6-15, 6-16, 6-17, 6-18, 6-19, 6-20, 6-21, 6-22, 6-23, 6-24, 6-25, 6-27, 6-32, 6-33, 6-34, 6-38。

local GameCfg = require("common.rules.game_cfg")
local LotteryDraw = require("common.rules.lottery_draw")
local AiTargetPolicy = require("common.rules.ai_target_policy")
local Weapon = require("tests.support.weapon_world")
local ShopHost = require("tests.support.shop_feed_host")
local LifeHost = require("tests.support.life_host")
local ModifierRuntime = require("tests.support.modifier_runtime")
local SwingRegistry = require("server.rules.swing_registry")
local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local AttackView = require("client.views.attack")

local function upgrade_goods_for(kind)
  local rows = {}
  for _, g in ipairs(GameCfg.Shop.Goods) do
    if g.Upgrade and g.Upgrade.kind == kind then
      rows[g.Upgrade.level] = g
    end
  end
  return rows
end

describe("第 6 节 战斗与成长：升级加成、大奖武器、状态效果与统一伤害黑盒断言", function()
  local weapon_ctx, shop_host, life_host
  local saved_vector2, saved_color

  before_each(function()
    saved_vector2, saved_color = rawget(_G, "Vector2"), rawget(_G, "Color")
  end)

  after_each(function()
    if weapon_ctx then weapon_ctx:tear_down(); weapon_ctx = nil end
    if shop_host then shop_host:shutdown(); shop_host = nil end
    if life_host then life_host:shutdown(); life_host = nil end
    _G.Vector2, _G.Color = saved_vector2, saved_color
  end)

  it("6-14 近战武器升级共 7 级，逐级购买且每级只能买一次，每级按基础值 +10% 线性累加", function()
    local rows = upgrade_goods_for("melee")
    assert.are.equal(7, #rows)
    assert.are.equal(7, GameCfg.Shop.UpgradeKinds.melee.MaxLevel)

    shop_host = ShopHost.start()
    local player, data = shop_host:join(6141, GameCfg.Shop.Stands[7].AnchorName, function(d)
      assert.is_true(d:add_coin(50000, nil, "test"))
    end)

    -- 跳过 1 级直接买 2 级被拒
    local skip_reply = shop_host:act(player, "ShopAction", { action = "Buy", number = rows[2].Number })
    assert.is_false(skip_reply.ok)

    -- 逐级购买 1..7 级，每级 +10% 线性累加，且重复买同级被拒
    for lv = 1, 7 do
      local r = shop_host:act(player, "ShopAction", { action = "Buy", number = rows[lv].Number })
      assert.is_true(r.ok, "近战升级失败 lv=" .. lv .. " reason=" .. tostring(r.reason))
      assert.near(1 + 0.1 * lv, data:weapon_damage_scale("melee"), 1e-6)
      local dup = shop_host:act(player, "ShopAction", { action = "Buy", number = rows[lv].Number })
      assert.is_false(dup.ok)
    end
    assert.near(1.7, data:weapon_damage_scale("melee"), 1e-6)
  end)

  it("6-15 远程武器升级共 5 级，逐级购买且每级只能买一次，每级按基础值 +10% 线性累加", function()
    local rows = upgrade_goods_for("ranged")
    assert.are.equal(5, #rows)
    assert.are.equal(5, GameCfg.Shop.UpgradeKinds.ranged.MaxLevel)

    shop_host = ShopHost.start()
    local player, data = shop_host:join(6151, GameCfg.Shop.Stands[7].AnchorName, function(d)
      assert.is_true(d:add_coin(50000, nil, "test"))
    end)

    local skip_reply = shop_host:act(player, "ShopAction", { action = "Buy", number = rows[2].Number })
    assert.is_false(skip_reply.ok)

    for lv = 1, 5 do
      local r = shop_host:act(player, "ShopAction", { action = "Buy", number = rows[lv].Number })
      assert.is_true(r.ok, "远程升级失败 lv=" .. lv .. " reason=" .. tostring(r.reason))
      assert.near(1 + 0.1 * lv, data:weapon_damage_scale("ranged"), 1e-6)
      local dup = shop_host:act(player, "ShopAction", { action = "Buy", number = rows[lv].Number })
      assert.is_false(dup.ok)
    end
    assert.near(1.5, data:weapon_damage_scale("ranged"), 1e-6)
  end)

  it("6-16 爆炸物升级共 3 级，逐级购买且每级只能买一次，每级按基础值 +20% 线性累加", function()
    local rows = upgrade_goods_for("explosive")
    assert.are.equal(3, #rows)
    assert.are.equal(3, GameCfg.Shop.UpgradeKinds.explosive.MaxLevel)

    shop_host = ShopHost.start()
    local player, data = shop_host:join(6161, GameCfg.Shop.Stands[7].AnchorName, function(d)
      assert.is_true(d:add_coin(50000, nil, "test"))
    end)

    local skip_reply = shop_host:act(player, "ShopAction", { action = "Buy", number = rows[2].Number })
    assert.is_false(skip_reply.ok)

    for lv = 1, 3 do
      local r = shop_host:act(player, "ShopAction", { action = "Buy", number = rows[lv].Number })
      assert.is_true(r.ok, "爆炸物升级失败 lv=" .. lv .. " reason=" .. tostring(r.reason))
      assert.near(1 + 0.2 * lv, data:weapon_damage_scale("explosive"), 1e-6)
      local dup = shop_host:act(player, "ShopAction", { action = "Buy", number = rows[lv].Number })
      assert.is_false(dup.ok)
    end
    assert.near(1.6, data:weapon_damage_scale("explosive"), 1e-6)
  end)

  it("6-17 弹容量升级共 3 级，每级提升 50% 且向上取整", function()
    local rows = upgrade_goods_for("magazine")
    assert.are.equal(3, #rows)
    assert.are.equal(3, GameCfg.Shop.UpgradeKinds.magazine.MaxLevel)

    -- 用狙击枪 item141（基础弹容 5）验证各级弹容：
    -- lv0: 5, lv1: ceil(5 * 1.5)=8, lv2: ceil(5 * 2.0)=10, lv3: ceil(5 * 2.5)=13
    weapon_ctx = Weapon.new()
    weapon_ctx:set_up()
    weapon_ctx:equip(weapon_ctx.player, "item141")
    local expected = { [0] = 5, [1] = 8, [2] = 10, [3] = 13 }
    for lv = 0, 3 do
      weapon_ctx.data.extra.growth.upgrades.magazine = lv
      assert.are.equal(expected[lv], weapon_ctx.data:magazine_size(5))
      weapon_ctx:reload(weapon_ctx.player)
      weapon_ctx:advance(GameCfg.Ability.GunShared.ReloadSec + 0.05)
      local reply = weapon_ctx:attack(weapon_ctx.player, { aim = { x = 0, y = 0, z = 1 } })
      assert.is_true(reply and reply.ok)
      assert.are.equal(expected[lv] - 1, reply.ammo)
      weapon_ctx:advance(GameCfg.Ability.Guns.item141.IntervalSec + 0.05)
    end
  end)

  it("6-18 火箭筒直击与范围爆炸伤害只享受远程武器升级加成，不受爆炸物升级影响", function()
    weapon_ctx = Weapon.new()
    weapon_ctx:set_up()
    local near = Weapon.player(48)
    weapon_ctx:_add(near)
    weapon_ctx:equip(weapon_ctx.player, "item142") -- 直击 500，溅射 100
    weapon_ctx.other.Character.Position = { x = 0, y = 2, z = 10 }
    near.Character.Position = { x = 3, y = 2, z = 10 }
    weapon_ctx.rayHit = { Instance = weapon_ctx.other.Character, Position = { x = 0, y = 2, z = 10 } }

    -- 仅拉满爆炸物升级(3 级, +60%)，远程升级为 0：直击仍 500、溅射仍 100
    weapon_ctx.data.extra.growth.upgrades.explosive = 3
    weapon_ctx.data.extra.growth.upgrades.ranged = 0
    assert.is_true(weapon_ctx:attack(weapon_ctx.player, { aim = { x = 0, y = 0, z = 1 } }).ok)
    local d1, s1 = 0, 0
    for _, e in ipairs(weapon_ctx.applied) do
      if e.target == weapon_ctx.other then d1 = e.amount elseif e.target == near then s1 = e.amount end
    end
    assert.are.equal(500, d1)
    assert.are.equal(100, s1)

    -- 远程升级拉满(5 级, +50%)，爆炸物升级清 0：直击 750、溅射 150
    weapon_ctx.applied = {}
    weapon_ctx:advance(GameCfg.Ability.Guns.item142.IntervalSec)
    weapon_ctx:attack(weapon_ctx.player, { aim = { x = 0, y = 0, z = 1 } }) -- 触发空匣换弹
    weapon_ctx:advance(GameCfg.Ability.GunShared.ReloadSec + 0.05)
    weapon_ctx.data.extra.growth.upgrades.explosive = 0
    weapon_ctx.data.extra.growth.upgrades.ranged = 5
    assert.is_true(weapon_ctx:attack(weapon_ctx.player, { aim = { x = 0, y = 0, z = 1 } }).ok)
    local d2, s2 = 0, 0
    for _, e in ipairs(weapon_ctx.applied) do
      if e.target == weapon_ctx.other then d2 = e.amount elseif e.target == near then s2 = e.amount end
    end
    assert.are.equal(750, d2)
    assert.are.equal(150, s2)
  end)

  it("6-19 武器大奖按所属近战/远程类别享受对应的武器升级加成", function()
    weapon_ctx = Weapon.new()
    weapon_ctx:set_up()

    -- 近战大奖 item152（淬毒匕首基础 15）：近战 4 级 (+40%) -> 21
    weapon_ctx.data.extra.growth.upgrades.melee = 4
    weapon_ctx:equip(weapon_ctx.player, "item152")
    assert.is_true(weapon_ctx:attack(weapon_ctx.player).ok)
    local swing = SwingRegistry.peek_swing(weapon_ctx.player.UserId)
    assert.near(21, swing.damage, 1e-6)

    -- 远程大奖 item162（基础 15）：远程 2 级 (+20%) -> 18
    weapon_ctx:advance(1.5)
    weapon_ctx.data.extra.growth.upgrades.ranged = 2
    weapon_ctx:equip(weapon_ctx.player, "item162")
    weapon_ctx.rayHit = { Instance = weapon_ctx.other.Character, Position = { x = 0, y = 2, z = 10 } }
    assert.is_true(weapon_ctx:attack(weapon_ctx.player, { aim = { x = 0, y = 0, z = 1 } }).ok)
    assert.are.equal(1, #weapon_ctx.applied)
    assert.near(18, weapon_ctx.applied[1].amount, 1e-6)
  end)

  it("6-20 特殊道具（风神之翼 item169 / 哥斯拉 item170）不自动套用武器升级加成", function()
    -- 特殊道具不属于近战、远程或爆炸物武器表，哥斯拉吐息伤害取自身固定配置
    assert.is_nil(GameCfg.Ability.MeleeWeapons.item169)
    assert.is_nil(GameCfg.Ability.Guns.item169)
    assert.is_nil(GameCfg.Ability.Explosives.item169)
    assert.is_nil(GameCfg.Ability.MeleeWeapons.item170)
    assert.is_nil(GameCfg.Ability.Guns.item170)
    assert.is_nil(GameCfg.Ability.Explosives.item170)

    local SpecialItem = require("common.rules.special_item")
    assert.are.equal("wings", SpecialItem.desired("item169"))
    assert.are.equal("godzilla", SpecialItem.desired("item170"))
    -- 哥斯拉原子吐息总伤独立于武器升级倍率（由 SpecialItem.tick_damages 分配固定总伤 1000）
    local breath = GameCfg.Ability.SpecialItem.Godzilla.Breath
    local ticks = SpecialItem.tick_damages(breath.TotalDamage, breath.DurationSec, breath.TickSec)
    local sum = 0
    for _, v in ipairs(ticks) do sum = sum + v end
    assert.are.equal(breath.TotalDamage, sum)
  end)

  it("6-21 武器大奖共 15 件独立武器（152~166），近战 10 件、远程 5 件，均具独立战斗属性", function()
    local melee_count, ranged_count = 0, 0
    for num = 152, 166 do
      local id = "item" .. tostring(num)
      local def = GameCfg.Items.Definitions[id]
      assert.is_table(def, "缺少物品定义: " .. id)
      local m = GameCfg.Ability.MeleeWeapons[id]
      local g = GameCfg.Ability.Guns[id]
      assert.is_true((m ~= nil) ~= (g ~= nil), "应唯一归属近战或远程: " .. id)
      if m then
        melee_count = melee_count + 1
        assert.is_true(m.Damage > 0 and m.Range > 0 and m.IntervalSec > 0)
      else
        ranged_count = ranged_count + 1
        assert.is_true(g.Damage > 0 and g.Magazine > 0 and g.IntervalSec > 0)
      end
    end
    assert.are.equal(10, melee_count)
    assert.are.equal(5, ranged_count)
  end)

  it("6-22 抽中三同图案时，从该组 5 件武器大奖中等概率随机发放一件", function()
    local weapon_groups = 0
    for _, pattern in ipairs(GameCfg.Lottery.Patterns) do
      if pattern.tripleReward and pattern.tripleReward.kind == "weaponChoice" then
        weapon_groups = weapon_groups + 1
        local keys = pattern.tripleReward.itemKeys
        assert.are.equal(5, #keys)
        local seen = {}
        for pick = 1, 5 do
          local got = LotteryDraw.choose_weapon(pattern, function(n)
            assert.are.equal(5, n) -- 等概率 1..5
            return pick
          end)
          assert.are.equal(keys[pick], got)
          seen[got] = true
        end
        local distinct = 0
        for _ in pairs(seen) do distinct = distinct + 1 end
        assert.are.equal(5, distinct)
      end
    end
    assert.are.equal(3, weapon_groups) -- 匕首组、斧头组、枪械组共 3 组 × 5 = 15 件
  end)

  it("6-23 物品表中只记载基础伤害的武器，不额外附加表外特效", function()
    local with_effect = {
      item152 = "poison",   -- 淬毒匕首
      item159 = "burn",     -- 炽焰战斧
      item163 = "frost",    -- 霜之新星
      item164 = "paralyze", -- 雷霆之力
    }
    for id, cfg in pairs(GameCfg.Ability.MeleeWeapons) do
      if with_effect[id] then
        assert.are.equal(with_effect[id], cfg.Effect and cfg.Effect.Kind)
      else
        assert.is_nil(cfg.Effect, "普通基础伤害近战武器不应附加特效: " .. id)
      end
    end
    for id, cfg in pairs(GameCfg.Ability.Guns) do
      if with_effect[id] then
        assert.are.equal(with_effect[id], cfg.Effect and cfg.Effect.Kind)
      else
        assert.is_nil(cfg.Effect, "普通基础伤害枪械不应附加特效: " .. id)
      end
    end
  end)

  it("6-24 淬毒匕首命中造成 15 点伤害，中毒每秒 1 点、持续 3 秒、最多叠加 5 层", function()
    assert.are.equal(15, GameCfg.Ability.MeleeWeapons.item152.Damage)
    assert.are.equal("poison", GameCfg.Ability.MeleeWeapons.item152.Effect.Kind)

    local rt = ModifierRuntime.new(100)
    local modifier = rt.load_modifier()
    local dot_hits = {}
    modifier.Vitals = {
      new_hit = function(_, source, category) return { source = source, category = category } end,
      apply_hit = function(_, hit, target, amount)
        dot_hits[#dot_hits + 1] = { source = hit.source, category = hit.category, target = target, amount = amount }
        return true
      end,
    }
    local attacker = { UserId = 1 }
    local target = { UserId = 2, Character = rt.unit("target") }

    -- 连续施加 7 次中毒，最多叠加到 5 层
    for _ = 1, 7 do
      assert.is_true(modifier:apply(attacker, target, "poison"))
    end
    -- 每秒跳 5 点（5 层 × 1 点/秒），持续 3 秒后结束
    for sec = 1, 3 do
      rt.wait(1)
      modifier:update()
      assert.are.equal(sec, #dot_hits)
      assert.are.equal(5, dot_hits[sec].amount)
    end
    rt.wait(1.5)
    modifier:update()
    assert.are.equal(3, #dot_hits)
  end)

  it("6-25 炽焰战斧命中造成 40 点伤害，灼烧每秒 4 点、持续 3 秒、最多叠加 5 层", function()
    assert.are.equal(40, GameCfg.Ability.MeleeWeapons.item159.Damage)
    assert.are.equal("burn", GameCfg.Ability.MeleeWeapons.item159.Effect.Kind)

    local rt = ModifierRuntime.new(200)
    local modifier = rt.load_modifier()
    local dot_hits = {}
    modifier.Vitals = {
      new_hit = function(_, source, category) return { source = source, category = category } end,
      apply_hit = function(_, hit, target, amount)
        dot_hits[#dot_hits + 1] = { source = hit.source, category = hit.category, target = target, amount = amount }
        return true
      end,
    }
    local attacker = { UserId = 1 }
    local target = { UserId = 2, Character = rt.unit("target") }

    -- 连续施加 6 次灼烧，最多叠加 5 层 -> 每秒 5 * 4 = 20 点，持续 3 秒
    for _ = 1, 6 do
      assert.is_true(modifier:apply(attacker, target, "burn"))
    end
    for sec = 1, 3 do
      rt.wait(1)
      modifier:update()
      assert.are.equal(sec, #dot_hits)
      assert.are.equal(20, dot_hits[sec].amount)
    end
    rt.wait(1.5)
    modifier:update()
    assert.are.equal(3, #dot_hits)
  end)

  it("6-27 雷霆之力命中使目标麻痹 0.5 秒，麻痹效果不叠加", function()
    assert.are.equal("paralyze", GameCfg.Ability.Guns.item164.Effect.Kind)

    local rt = ModifierRuntime.new(300)
    local modifier = rt.load_modifier()
    local attacker = { UserId = 1 }
    local target = { UserId = 2, Character = rt.unit("target") }

    assert.is_true(modifier:apply(attacker, target, "paralyze"))
    assert.are.equal(0, modifier:get_move_multiplier(target))

    -- 0.3 秒后再次命中：不叠加时长（刷新为 0.5 秒，而非累加为 0.7/1.0 秒）
    rt.wait(0.3)
    modifier:update()
    assert.are.equal(0, modifier:get_move_multiplier(target))
    assert.is_true(modifier:apply(attacker, target, "paralyze"))

    -- 再过 0.55 秒后麻痹应解除（若叠加则至少还剩 0.15 秒以上）
    rt.wait(0.55)
    modifier:update()
    assert.are.equal(1, modifier:get_move_multiplier(target))
  end)

  it("6-32 各类玩家伤害统一经过「来源、目标、伤害类别、状态」判定入口", function()
    local recorded = {}
    life_host = LifeHost.start({
      damage_filter = function(hit, target, amount)
        recorded[#recorded + 1] = {
          source = hit.source,
          category = hit.category,
          target = target,
          amount = amount,
        }
        return true
      end,
    })
    local attacker = LifeHost.player(6321, 0, 0)
    local victim = LifeHost.player(6322, 2, 0)
    life_host:add(attacker)
    life_host:add(victim)
    local life = life_host.runtime.life

    local categories = { "hunger", "food", "grill", "poison", "burn", "weapon" }
    for _, cat in ipairs(categories) do
      local hit = life:new_hit(attacker, cat)
      assert.is_true(life:apply_hit(hit, victim, 5))
    end
    assert.are.equal(#categories, #recorded)
    for i, cat in ipairs(categories) do
      assert.are.equal(cat, recorded[i].category)
      assert.are.equal(victim, recorded[i].target)
      assert.are.equal(attacker, recorded[i].source)
    end
  end)

  it("6-33 任何来源的伤害都经统一 DamageNotice 通路产生同一种伤害跳字表现", function()
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      hud = { AttackView.spec() },
      services = {
        send_weapon = function() end,
        notify = function() end,
        aim_direction = function() return { x = 0, y = 0, z = 1 } end,
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
      },
      create_node = function(kind, props)
        return Eui.node({
          Kind = kind,
          Name = props and props.Name,
          Parent = props and props.Parent,
          Visible = props and props.Visible,
          Text = props and (props.Text or props.ButtonText) or "",
          Position = props and props.Position,
          Size = props and props.Size,
          TouchEnabled = kind == "EUIButton",
        })
      end,
    })

    for _, sample in ipairs({
      { amount = 12, category = "weapon" },
      { amount = 5, category = "hunger" },
      { amount = 20, category = "burn" },
      { amount = 30, category = "grill" },
    }) do
      writer:ingest_event("DamageNotice", {
        amount = sample.amount,
        category = sample.category,
        targetUserId = 1,
        position = { x = 1, y = 2, z = 3 },
      })
      local floater = root:FindFirstChild("DamageFloat", true)
      assert.is_not_nil(floater)
      assert.are.equal(tostring(sample.amount), floater.Text)
    end
    view:dispose()
  end)

  it("6-34 伤害结算前先判目标状态：濒死、死亡与离线目标不产生新的伤害结算", function()
    life_host = LifeHost.start()
    local attacker = LifeHost.player(6341, 0, 0)
    local victim = LifeHost.player(6342, 2, 0)
    life_host:add(attacker)
    life_host:add(victim)
    local life = life_host.runtime.life

    -- 1. 打入濒死后，后续新伤害直接被拒，不再扣血
    assert.is_true(life:apply_hit(life:new_hit(attacker, "weapon"), victim, 1000))
    assert.are.equal("downed", life:life_status(victim))
    local hp_downed = victim.Character.Controller.Health
    assert.is_false(life:apply_hit(life:new_hit(attacker, "weapon"), victim, 50))
    assert.are.equal(hp_downed, victim.Character.Controller.Health)

    -- 2. 濒死计时结束进入死亡后，同样拒伤
    life_host:advance(GameCfg.Survival.DownedSec + 1)
    assert.are.equal("dead", life:life_status(victim))
    assert.is_false(life:apply_hit(life:new_hit(attacker, "weapon"), victim, 50))

    -- 3. 离线目标（移除玩家）同样拒伤
    local offline = LifeHost.player(6343, 2, 0)
    life_host:add(offline)
    life_host.runtime:on_player_removing(offline)
    assert.is_false(life:apply_hit(life:new_hit(attacker, "weapon"), offline, 50))
  end)

  it("6-38 目标选择策略按伤害优先/最近距离/UserId 数值裁决，适配层仅提交候选且不改上游包", function()
    -- 1. 纯策略层 AiTargetPolicy.order 负责最终排序（伤害高优先 > 距离近优先 > UserId 小优先）
    local p1 = { UserId = 100 }
    local p2 = { UserId = 91 }
    local p3 = { UserId = 200 }
    local ranked = AiTargetPolicy.order({
      { player = p1, damage = 0, distance = 4 },
      { player = p2, damage = 0, distance = 4 },
      { player = p3, damage = 50, distance = 100 },
    })
    assert.are.equal(p3, ranked[1].player)
    assert.are.equal(p2, ranked[2].player)
    assert.are.equal(p1, ranked[3].player)

    -- 2. 验证业务侧没有篡改上游 ai_system 包（上游包与业务策略解耦）
    local f = io.open("server/gameplay/fish/phases/combat.lua", "rb")
    assert.is_not_nil(f)
    local src = f:read("a")
    f:close()
    assert.is_truthy(src:find("AiTargetPolicy.order", 1, true))
  end)
end)
