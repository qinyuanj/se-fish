local GameCfg = require("common.rules.game_cfg")
local GmFramework = require("common.rules.gm_framework")

describe("common.gm_framework L5 契约与注册表", function()
  it("属性锁归一化与单项/批量更新严格校验范围", function()
    local d = GmFramework.default_locks()
    assert.is_false(d.god_mode)
    assert.is_false(d.lock_health)
    assert.is_false(d.lock_hunger)
    assert.is_false(d.no_cooldown)
    assert.is_false(d.infinite_ammo)
    assert.is_false(d.speed_mult)
    assert.equals(0, GmFramework.active_lock_count(d))

    local ok, l1 = GmFramework.set_lock(d, "god_mode", true)
    assert.is_true(ok)
    assert.is_true(l1.god_mode)

    local ok2, l2 = GmFramework.set_lock(l1, "lock_health", true, { health = 145.7, max_health = 300 })
    assert.is_true(ok2)
    assert.equals(145, l2.lock_health)

    local ok3, l3 = GmFramework.set_lock(l2, "speed_mult", 2)
    assert.is_true(ok3)
    assert.equals(2, l3.speed_mult)
    assert.equals(3, GmFramework.active_lock_count(l3))

    local ok_one, l4 = GmFramework.set_lock(l3, "speed_mult", 1)
    assert.is_true(ok_one)
    assert.is_false(l4.speed_mult)

    local bad_key = GmFramework.set_lock(d, "fly_hack", true)
    assert.is_false(bad_key)
    local bad_speed = GmFramework.set_lock(d, "speed_mult", 99)
    assert.is_false(bad_speed)
    local bad_hp = GmFramework.set_lock(d, "lock_health", 0)
    assert.is_false(bad_hp)

    local ok_batch, patched = GmFramework.patch_locks(d, { no_cooldown = true, infinite_ammo = true, lock_hunger = 180 })
    assert.is_true(ok_batch)
    assert.is_true(patched.no_cooldown)
    assert.is_true(patched.infinite_ammo)
    assert.equals(180, patched.lock_hunger)
  end)

  it("物品动态目录覆盖全量 GameCfg.Items.Definitions 且分页稳定", function()
    local catalog = GmFramework.build_item_catalog()
    local def_count = 0
    for _ in pairs(GameCfg.Items.Definitions) do def_count = def_count + 1 end
    assert.equals(def_count, #catalog.all)

    local sum = 0
    for _, cat in ipairs(GmFramework.ITEM_CATEGORIES) do
      local list = catalog.by_category[cat.id]
      assert.is_true(#list > 0, "分类为空: " .. cat.id)
      sum = sum + #list
    end
    assert.equals(def_count, sum)

    local page1, p1, total_p = GmFramework.page_slice(catalog.by_category.food, 1, 8)
    assert.equals(1, p1)
    assert.is_true(total_p >= 2)
    assert.equals(8, #page1)
    local _, p_clamped = GmFramework.page_slice(catalog.by_category.food, 9999, 8)
    assert.equals(total_p, p_clamped)
  end)

  it("所有存档预设仅引用合法存在的物品 ID", function()
    assert.is_true(#GmFramework.SAVE_PRESETS >= 4)
    for _, preset in ipairs(GmFramework.SAVE_PRESETS) do
      assert.equals(preset, GmFramework.get_save_preset(preset.id))
      for _, item in ipairs(preset.items or {}) do
        assert.is_not_nil(GameCfg.Items.Definitions[item.itemId],
          "预设 " .. preset.id .. " 引用了不存在的物品 " .. tostring(item.itemId))
        assert.is_true(item.count >= 1)
      end
    end
  end)

  it("命令注册表支持按域查询与外部动态扩展", function()
    assert.is_not_nil(GmFramework.get_command("SetAttrLock"))
    assert.is_not_nil(GmFramework.get_command("ResetSave"))
    assert.is_not_nil(GmFramework.get_command("WipeSave"))
    assert.is_not_nil(GmFramework.get_command("ClearInventory"))
    assert.is_true(#GmFramework.list_commands("save") >= 6)
    assert.is_true(#GmFramework.list_commands("attr") >= 6)

    local ok = GmFramework.register_command({ action = "CustomProbe", domain = "world", label = "自定义探针" })
    assert.is_true(ok)
    assert.equals("自定义探针", GmFramework.get_command("CustomProbe").label)
  end)
end)
