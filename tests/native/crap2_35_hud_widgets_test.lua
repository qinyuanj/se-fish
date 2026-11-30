-- CRAP 清理第二轮 slice-35：client/views/hud_widgets.lua 的 button 拆分行为守护。
-- 以记录型假 ctx 驱动建点，锁定三态贴图回落、九宫格钳制/关闭、三态底色、显隐与层级缺省。

local Tokens = require('client.ui.tokens')
local Primitives = require('client.ui.primitives')
local HudWidgets = require('client.views.hud_widgets')

local ORIGINAL_COLOR = rawget(_G, 'Color')
local ORIGINAL_VEC2 = rawget(_G, 'Vector2')
local ORIGINAL_VEC4 = rawget(_G, 'Vector4')

local BASE = { name = 'BtnBase', x = 10, y = 20, w = 110, h = 40 }

local function spec(over)
    local result = {}
    for key, value in pairs(BASE) do result[key] = value end
    for key, value in pairs(over or {}) do result[key] = value end
    return result
end

local function new_ctx()
    local ctx = { root_node = { Name = 'RootView' }, created = {} }
    -- 生产侧一律点调用 ctx.create_node(scope, kind, props)，桩必须同签名
    ctx.create_node = function(scope, kind, props)
        local node = { Kind = kind, Scope = scope }
        for key, value in pairs(props or {}) do node[key] = value end
        ctx.created[#ctx.created + 1] = node
        return node
    end
    return ctx
end

describe('TestCrap2S35HudWidgets', function()
    local ctx

    before_each(function()
        -- 离线无引擎类型：让 vec2/vec4/color 退回纯表，断言可逐字段比较
        _G.Color, _G.Vector2, _G.Vector4 = nil, nil, nil
        ctx = new_ctx()
    end)

    after_each(function()
        _G.Color, _G.Vector2, _G.Vector4 = ORIGINAL_COLOR, ORIGINAL_VEC2, ORIGINAL_VEC4
    end)

    it('test_defaults_fill_three_state_images_and_colors', function()
        local btn = HudWidgets.button(ctx, 'scope', spec())
        assert.are.equal('EUIButton', btn.Kind)
        assert.are.equal('scope', btn.Scope)
        assert.are.equal('BtnBase', btn.Name)
        assert.same(ctx.root_node, btn.Parent)
        assert.same(10, btn.Position.x)
        assert.same(20, btn.Position.y)
        assert.same(110, btn.Size.x)
        assert.same(40, btn.Size.y)
        assert.are.equal('', btn.ButtonText)
        assert.are.equal(Tokens.ASSET.SLOT_WOOD_BG, btn.NormalImage)
        assert.are.equal(Tokens.ASSET.SLOT_WOOD_BG, btn.PressImage)
        assert.are.equal(Tokens.ASSET.SLOT_WOOD_BG, btn.DisableImage)
        assert.same(16, btn.StretchArea.x)
        assert.same(16, btn.StretchArea.y)
        assert.same(16, btn.StretchArea.z)
        assert.same(16, btn.StretchArea.w)
        assert.is_true(btn.TouchEnabled)
        assert.is_true(btn.SwallowTouchEnabled)
        assert.same(Tokens.color(Tokens.COLOR.HUD_SLOT), btn.ButtonNormalColor)
        assert.same(Tokens.color(Tokens.COLOR.HUD_SLOT_PRESS), btn.ButtonPressColor)
        assert.same(Tokens.color(Tokens.COLOR.DISABLED), btn.ButtonDisableColor)
        assert.same(Tokens.Z.HUD_CONTENT, btn.LocalZOrder)
        -- 未显式给 visible 时不写 Visible
        assert.is_nil(btn.Visible)
    end)

    it('test_explicit_images_parent_and_layer', function()
        local holder = { Name = 'Holder' }
        local btn = HudWidgets.button(ctx, 'scope', spec({
            image = 'official://image/1',
            press_image = 'official://image/2',
            disable_image = 'official://image/3',
            parent = holder,
            z_order = 7,
        }))
        assert.same(holder, btn.Parent)
        assert.are.equal('official://image/1', btn.NormalImage)
        assert.are.equal('official://image/2', btn.PressImage)
        assert.are.equal('official://image/3', btn.DisableImage)
        assert.same(7, btn.LocalZOrder)
    end)

    it('test_custom_stretch_passes_through', function()
        local btn = HudWidgets.button(ctx, 'scope', spec({ stretch = { 4, 5, 6, 7 } }))
        assert.same(4, btn.StretchArea.x)
        assert.same(5, btn.StretchArea.y)
        assert.same(6, btn.StretchArea.z)
        assert.same(7, btn.StretchArea.w)
    end)

    it('test_stretch_false_removes_stretch_area', function()
        local btn = HudWidgets.button(ctx, 'scope', spec({ stretch = false }))
        assert.is_nil(btn.StretchArea)
    end)

    it('test_small_button_clamps_stretch_to_forty_percent', function()
        local btn = HudWidgets.button(ctx, 'scope', spec({ w = 20, h = 30 }))
        -- 上下取 h 的 40% = 12，左右取 w 的 40% = 8
        assert.same(12, btn.StretchArea.x)
        assert.same(12, btn.StretchArea.y)
        assert.same(8, btn.StretchArea.z)
        assert.same(8, btn.StretchArea.w)
    end)

    it('test_color_overrides_win', function()
        local normal = { 1, 2, 3, 255 }
        local press = { 4, 5, 6, 255 }
        local disabled = { 7, 8, 9, 255 }
        local btn = HudWidgets.button(ctx, 'scope', spec({
            normal = normal,
            press = press,
            disabled = disabled,
        }))
        assert.same(normal, btn.ButtonNormalColor)
        assert.same(press, btn.ButtonPressColor)
        assert.same(disabled, btn.ButtonDisableColor)
    end)

    it('test_visible_flag_is_written_only_when_given', function()
        local hidden = HudWidgets.button(ctx, 'scope', spec({ visible = false }))
        assert.is_false(hidden.Visible)
        local shown = HudWidgets.button(ctx, 'scope', spec({ visible = true }))
        assert.is_true(shown.Visible)
    end)

    it('test_touch_and_swallow_can_be_disabled', function()
        local btn = HudWidgets.button(ctx, 'scope', spec({ touch = false, swallow = false }))
        assert.is_false(btn.TouchEnabled)
        assert.is_false(btn.SwallowTouchEnabled)
    end)
end)
