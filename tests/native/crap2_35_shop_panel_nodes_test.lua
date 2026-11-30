-- CRAP 清理第二轮 slice-35：client/views/shop_panel_nodes.lua 的 create_row 拆分行为守护。
-- 用记录型假 ctx（EUI 替身节点）建行，锁定变体/底色随选中切换、图标回落与显隐、
-- 新/状态角标可见性，以及点击只在可选行上落到 selected:set。

local Eui = require('tests.support.eui_double')
local Tokens = require('client.ui.tokens')
local Layout = require('client.ui.layout')
local ShopPanelNodes = require('client.views.shop_panel_nodes')

local ORIGINAL_COLOR = rawget(_G, 'Color')

local function new_ctx()
    local root = Eui.node({ Name = 'RootView', Kind = 'EUIView' })
    local ctx = { root_node = root, created = {}, connections = {} }
    -- 生产侧一律点调用 ctx.create_node(scope, kind, props)
    ctx.create_node = function(scope, kind, props)
        props = props or {}
        local node = Eui.node({
            Name = props.Name or ('node' .. tostring(#ctx.created + 1)),
            Kind = kind,
            Parent = props.Parent,
        })
        for key, value in pairs(props) do
            if key ~= 'Parent' then node[key] = value end
        end
        ctx.created[#ctx.created + 1] = node
        return node
    end
    ctx.connect = function(scope, signal, callback)
        ctx.connections[#ctx.connections + 1] = { signal = signal, callback = callback }
        signal:Connect(callback)
    end
    return ctx
end

local function new_handle(ctx)
    local handle = {
        ctx = ctx,
        list = Eui.node({ Name = 'ShopList', Kind = 'EUIView' }),
        selected = { index = nil },
    }
    function handle.selected:set(index) self.index = index end
    return handle
end

local function base_row(over)
    local row = { name = '小鱼干', priceText = '12', icon = nil, newText = nil, stateText = nil,
        selectable = true }
    for key, value in pairs(over or {}) do row[key] = value end
    return row
end

describe('TestCrap2S35ShopPanelNodes', function()
    local ctx, handle

    before_each(function()
        _G.Color = nil
        ctx = new_ctx()
        handle = new_handle(ctx)
    end)

    after_each(function()
        _G.Color = ORIGINAL_COLOR
    end)

    it('test_plain_row_uses_card_background_and_hidden_icon', function()
        ShopPanelNodes.create_row(handle, 'es', base_row(), 1, false)
        local btn = handle.list:FindFirstChild('ShopRow1')
        assert.is_not_nil(btn)
        assert.are.equal('EUIButton', btn.Kind)
        local bg = btn:FindFirstChild('ShopRowBackground1')
        assert.same(Tokens.color(Tokens.COLOR.MODAL_CARD), bg.Color)
        -- 底板铺满整行卡片（尺寸与行一致）
        local row_size = btn.Size
        assert.same(row_size.x, bg.Size.x)
        assert.same(row_size.y, bg.Size.y)
        local icon = btn:FindFirstChild('ShopRowIcon1')
        assert.is_false(icon.Visible)
        assert.are.equal(Tokens.ASSET.SLOT_WOOD_BG, icon.Image)
        -- EUI 矩形是中心点坐标：左距 6 + 半宽 14 = 20，顶距 4 在 36 高行内翻转为 18
        assert.same(20, icon.Position.x)
        assert.same(18, icon.Position.y)
        assert.same(28, icon.Size.x)
        assert.same(28, icon.Size.y)
    end)

    it('test_selected_row_switches_to_active_background', function()
        ShopPanelNodes.create_row(handle, 'es', base_row(), 2, true)
        local btn = handle.list:FindFirstChild('ShopRow2')
        local bg = btn:FindFirstChild('ShopRowBackground2')
        assert.same(Tokens.color(Tokens.COLOR.MODAL_CARD_ACTIVE), bg.Color)
    end)

    it('test_row_with_icon_shows_it', function()
        ShopPanelNodes.create_row(handle, 'es', base_row({ icon = 'official://image/9' }), 1, false)
        local icon = handle.list:FindFirstChild('ShopRow1'):FindFirstChild('ShopRowIcon1')
        assert.is_true(icon.Visible)
        assert.are.equal('official://image/9', icon.Image)
    end)

    it('test_empty_icon_string_falls_back_to_hidden_slot', function()
        ShopPanelNodes.create_row(handle, 'es', base_row({ icon = '' }), 1, false)
        local icon = handle.list:FindFirstChild('ShopRow1'):FindFirstChild('ShopRowIcon1')
        assert.is_false(icon.Visible)
        assert.are.equal(Tokens.ASSET.SLOT_WOOD_BG, icon.Image)
    end)

    it('test_new_and_state_badges_follow_text_presence', function()
        ShopPanelNodes.create_row(handle, 'es', base_row({ newText = '新', stateText = '' }), 1, false)
        local btn = handle.list:FindFirstChild('ShopRow1')
        local new_label = btn:FindFirstChild('ShopRowNew1')
        local state_label = btn:FindFirstChild('ShopRowState1')
        assert.is_true(new_label.Visible)
        assert.are.equal('新', new_label.Text)
        assert.is_false(state_label.Visible)
    end)

    it('test_click_selects_only_selectable_row', function()
        ShopPanelNodes.create_row(handle, 'es', base_row({ selectable = true }), 3, false)
        assert.are.equal(1, #ctx.connections)
        ctx.connections[1].callback()
        assert.are.equal(3, handle.selected.index)

        local ctx2 = new_ctx()
        local handle2 = new_handle(ctx2)
        ShopPanelNodes.create_row(handle2, 'es', base_row({ selectable = false }), 4, false)
        assert.are.equal(1, #ctx2.connections)
        ctx2.connections[1].callback()
        assert.is_nil(handle2.selected.index)
    end)

    it('test_rows_lay_out_on_two_column_grid_without_overlap', function()
        for index = 1, 3 do
            ShopPanelNodes.create_row(handle, 'es', base_row(), index, false)
        end
        local row1 = handle.list:FindFirstChild('ShopRow1')
        local row2 = handle.list:FindFirstChild('ShopRow2')
        local row3 = handle.list:FindFirstChild('ShopRow3')
        -- 两列栅格：1、2 同排不同列，3 换行回到第一列
        assert.are.equal(row1.Position.y, row2.Position.y)
        assert.is_true(row1.Position.x ~= row2.Position.x)
        assert.are.equal(row1.Position.x, row3.Position.x)
        -- 行距不小于行高，避免上下重叠
        assert.is_true(row1.Position.y - row3.Position.y >= row1.Size.y)
    end)
end)
