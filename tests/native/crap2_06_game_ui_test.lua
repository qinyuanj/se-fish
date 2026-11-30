-- CRAP 清理第二轮 slice-06：client/game_ui.lua 的文本/颜色适配层行为用例。
-- 被测入口是真实模块（require 时读 game:GetService("Players")，因此先装引擎全局桩）。
-- 覆盖点：apply_text 的两种控件与缺省、apply_text_color 的两种控件与 nil 颜色、
-- read_text_color 的两种控件与两者都没有时的 nil。
local MODULES = { 'client.game_ui' }

local Fixture = {}

function Fixture:set_up()
    self.saved = { game = rawget(_G, 'game') }
    self.modules = {}
    for _, name in ipairs(MODULES) do
        self.modules[name] = package.loaded[name]
        package.loaded[name] = nil
    end
    self.local_player = { PlayerGui = { EuiManager = { name = 'eui' } } }
    local env = self
    _G.game = { GetService = function(_, name)
        if name == 'Players' then
            return { LocalPlayer = env.local_player,
                GetPlayers = function() return {} end }
        end
    end }
    self.ui = require('client.game_ui')
end

function Fixture:tear_down()
    for _, name in ipairs(MODULES) do package.loaded[name] = self.modules[name] end
    _G.game = self.saved.game
end

local function text_widget()
    local widget = { calls = {} }
    function widget:SetText(value) self.calls[#self.calls + 1] = { 'SetText', value } end
    function widget:SetTextColor(value) self.calls[#self.calls + 1] = { 'SetTextColor', value } end
    function widget:GetTextColor() return 'text-color' end
    return widget
end

local function button_widget()
    local widget = { calls = {} }
    function widget:SetButtonText(value) self.calls[#self.calls + 1] = { 'SetButtonText', value } end
    function widget:SetButtonTextColor(value) self.calls[#self.calls + 1] = { 'SetButtonTextColor', value } end
    function widget:GetButtonTextColor() return 'button-color' end
    return widget
end

describe('GameUI 文本适配', function()
    local f
    before_each(function() f = Fixture; f:set_up() end)
    after_each(function() f:tear_down() end)

    it('文本控件走 SetText', function()
        local widget = text_widget()
        f.ui:apply_text(widget, 'hello')
        assert.equals(1, #widget.calls)
        assert.equals('SetText', widget.calls[1][1])
        assert.equals('hello', widget.calls[1][2])
    end)

    it('按钮控件走 SetButtonText', function()
        local widget = button_widget()
        f.ui:apply_text(widget, 'press')
        assert.equals('SetButtonText', widget.calls[1][1])
        assert.equals('press', widget.calls[1][2])
    end)

    it('空控件与无文本接口都不报错', function()
        f.ui:apply_text(nil, 'x')
        local plain = {}
        f.ui:apply_text(plain, 'x')
        assert.is_nil(next(plain))
    end)

    it('颜色控件走 SetTextColor', function()
        local widget = text_widget()
        f.ui:apply_text_color(widget, { 1, 2, 3 })
        assert.equals('SetTextColor', widget.calls[1][1])
        assert.same({ 1, 2, 3 }, widget.calls[1][2])
    end)

    it('按钮颜色控件走 SetButtonTextColor', function()
        local widget = button_widget()
        f.ui:apply_text_color(widget, 'red')
        assert.equals('SetButtonTextColor', widget.calls[1][1])
        assert.equals('red', widget.calls[1][2])
    end)

    it('空控件与 nil 颜色都不写', function()
        f.ui:apply_text_color(nil, 'red')
        local widget = text_widget()
        f.ui:apply_text_color(widget, nil)
        assert.equals(0, #widget.calls)
    end)

    it('读颜色优先文本控件，其次按钮控件，都没有返回 nil', function()
        assert.equals('text-color', f.ui:read_text_color(text_widget()))
        assert.equals('button-color', f.ui:read_text_color(button_widget()))
        assert.is_nil(f.ui:read_text_color({}))
        assert.is_nil(f.ui:read_text_color(nil))
    end)
end)
