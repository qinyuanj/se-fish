-- CRAP 切片 39：占位显示层三档兜底（品级色 / 图标 / 图标色）在拆分 helper 后逐档不变。
-- 失败方式先列：
--   1. 与鱼同 id 的掉落物改吃分类图标（本该统一用占位鱼图标），地面掉落物看起来和别的东西一样；
--   2. 图标色优先级错位：同 id 鱼的品级色丢失退成白色，或物品专属色被鱼品级色抢走；
--   3. 分类查不到时仍往物品上写显示字段，把未分类物品染成占位外观；
--   4. 分类查不到时连同一批鱼种的品级色也一起漏补。
local PlaceholderAssets = require('common.cfg.placeholder_assets')

--- 合成一份只含显示层关心的最小配置。
local function synthetic(fish, items)
    return { Fish = fish or {}, Items = { Definitions = items or {} } }
end

describe('CRAP 切片 39 占位显示层优先级', function()
    it('与鱼同 id 的掉落物用占位鱼图标与鱼种品级色', function()
        local fish = { item49 = { Grade = 'elite' } }
        local items = { item49 = { Type = '食物' } }
        PlaceholderAssets.apply(synthetic(fish, items))
        local category = PlaceholderAssets.Categories['食物']

        assert.are.equal('official://image/11164', items.item49.Icon,
            '与鱼同 id 的掉落物没有用占位鱼图标，改用了分类图标')
        assert.same(category.Mesh, items.item49.Visual.Mesh, '分类模型没有落到物品上')
        assert.same(PlaceholderAssets.Grades.elite, fish.item49.VisualColor, '鱼种没有补上精英品级色')
        assert.same(PlaceholderAssets.Grades.elite, items.item49.IconColor,
            '图标色没有退到同 id 鱼的品级色（落成了白色兜底或分类色）')
    end)

    it('图标色优先级：物品专属色 > 鱼种品级色 > 白色兜底', function()
        local fish = { item49 = { Grade = 'rare' } }
        local items = {
            item152 = { Type = '食物' },
            item49 = { Type = '食物' },
            probePlain = { Type = '食物' },
        }
        PlaceholderAssets.apply(synthetic(fish, items))

        assert.same(PlaceholderAssets.ItemColors.item152, items.item152.IconColor,
            '物品专属色没有优先')
        assert.same(PlaceholderAssets.Grades.rare, items.item49.IconColor,
            '没有同 id 物品专属色时没有退到鱼种品级色')
        assert.same({ 255, 255, 255, 255 }, items.probePlain.IconColor,
            '三档都缺时没有退成白色兜底')
    end)

    it('分类查不到的物品一个显示字段都不写，同批鱼种品级色照旧补', function()
        local fish = { probeUnknown = { Grade = 'boss' } }
        local items = { probeUnknown = { Type = '不存在的分类' } }
        PlaceholderAssets.apply(synthetic(fish, items))

        assert.is_nil(items.probeUnknown.Icon, '未分类物品被塞了图标')
        assert.is_nil(items.probeUnknown.Visual, '未分类物品被塞了分类模型')
        assert.is_nil(items.probeUnknown.IconColor, '未分类物品被塞了图标色')
        assert.same(PlaceholderAssets.Grades.boss, fish.probeUnknown.VisualColor,
            '物品分类缺失连累了鱼种品级色补缺')
    end)
end)
