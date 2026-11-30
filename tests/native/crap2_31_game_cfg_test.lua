-- CRAP 第二轮 slice-31：common/game_cfg.lua 的 GameCfg.Items.sale_price 与
-- GameCfg.Shop.list_for_page 拆分后的行为契约（对外返回口径与排序不变）。
-- 失败方式先列：
--   1. 回收倍率档位错位：true / 数字 / 其余三种 cooked 取值算出别的价钱；
--   2. 鱼获与非鱼物品分流错位：鱼走 FishCatch，非鱼走物品表，查不到时返回 nil 而不是报错；
--   3. 出售倍率把非数字当数字用，或非鱼物品丢了 floor 与浮点余量；
--   4. 商店分页过滤顺序变了：锁定商品漏出、未到等级的漏出，或新品不再置顶、同档不按编号排。

local GameCfg = require("common.game_cfg")

-- 临时换掉商品表跑一组受控数据；即便断言失败也一定还原，避免污染同进程的其它用例。
local function with_goods(rows, fn)
    local saved = GameCfg.Shop.Goods
    GameCfg.Shop.Goods = rows
    local ok, err = pcall(fn)
    GameCfg.Shop.Goods = saved
    if not ok then error(err, 0) end
end

local function ids(rows)
    local out = {}
    for index, row in ipairs(rows) do out[index] = row.Id end
    return table.concat(out, ",")
end

describe("商店与回收价配置函数（crap2_31）", function()
    it("按等级过滤、新品置顶、同档按编号排，锁定商品要显式放行", function()
        with_goods({
            { Id = "a", Page = "金币", MinShopLevel = 1, Number = 3 },
            { Id = "b", Page = "金币", MinShopLevel = 2, Number = 1 },
            { Id = "c", Page = "金币", MinShopLevel = 5, Number = 2 },
            { Id = "d", Page = "道具", MinShopLevel = 1, Number = 9 },
        }, function()
            -- 等级 2：a 与 b 可见，b 是本级新品 → 置顶。
            assert.equals("b,a", ids(GameCfg.Shop.list_for_page(2, "金币")))
            -- 显式 false 与省略等价，锁定商品不出现。
            assert.equals("b,a", ids(GameCfg.Shop.list_for_page(2, "金币", false)))
            -- includeLocked：c 放行，新品 b 仍置顶，其余按编号 a(3) 在 c(2) 之后。
            assert.equals("b,c,a", ids(GameCfg.Shop.list_for_page(2, "金币", true)))
            -- 等级 5：c 变成新品置顶，其余按编号 b(1) 先于 a(3)。
            assert.equals("c,b,a", ids(GameCfg.Shop.list_for_page(5, "金币")))
            -- 页过滤：别的页不混进来。
            assert.equals("d", ids(GameCfg.Shop.list_for_page(1, "道具")))
            assert.equals("", ids(GameCfg.Shop.list_for_page(9, "没有这一页")))
        end)
    end)

    it("等级或页名不是期望类型时返回空表而不是报错", function()
        assert.same({}, GameCfg.Shop.list_for_page(nil, "金币"))
        assert.same({}, GameCfg.Shop.list_for_page("2", "金币"))
        assert.same({}, GameCfg.Shop.list_for_page(2, nil))
        assert.same({}, GameCfg.Shop.list_for_page(2, 7))
    end)

    it("回收价：非鱼物品按物品表定价并乘倍率", function()
        assert.equals(3, GameCfg.Items.sale_price("starterRod"))
        assert.equals(1, GameCfg.Items.sale_price("item147"))
        assert.equals(6, GameCfg.Items.sale_price("starterRod", 2))
        -- 倍率不是数字时按 1 倍，不报错也不变价。
        assert.equals(3, GameCfg.Items.sale_price("starterRod", "x"))
        assert.is_nil(GameCfg.Items.sale_price("notAnItem"))
        assert.is_nil(GameCfg.Items.sale_price(nil))
        assert.is_nil(GameCfg.Items.sale_price(123))
    end)

    it("回收价：定价表里缺 BasePrice 的物品视为不可回收", function()
        local probe = "__crap2_31_probe"
        local definitions = GameCfg.Items.Definitions
        definitions[probe] = { Id = probe, Name = "探针物品" }
        local price = GameCfg.Items.sale_price(probe)
        definitions[probe] = nil
        assert.is_nil(price)
    end)

    it("回收价：鱼获走 FishCatch，烤熟档由 cooked 决定倍率", function()
        assert.equals(20, GameCfg.Items.sale_price("garHead"))
        assert.equals(30, GameCfg.Items.sale_price("garHead", nil, true))
        assert.equals(10, GameCfg.Items.sale_price("garHead", nil, 0.5))
        assert.equals(20, GameCfg.Items.sale_price("garHead", nil, false))
        assert.equals(20, GameCfg.Items.sale_price("garHead", nil, "cooked"))
        assert.equals(11, GameCfg.Items.sale_price("bass", 1.99))
        assert.equals(13, GameCfg.Items.sale_price("bass", 1.5, true))   -- 6 × 1.5 × 1.5 取整
    end)
end)
