local Style = require('common.game_cfg').InteractionBubble
local Tokens = require('client.ui.tokens')
local World = game:GetService('World')
local Bubble = {}

local LABEL_INSET_X = Tokens.SPACE.LG
local LABEL_INSET_Y = Tokens.SPACE.SM

function Bubble.create_button(parent, name, text, x, onClick)
    local button, label
    local ok, err = pcall(function()
        local color = Style.BackgroundColor
        button = World:CreateUnit('EUIButton', {
            Parent = parent, Name = name, Position = Vector2.New(x, 0),
            Size = Vector2.New(Style.Width, Style.Height), ButtonText = '',
            NormalImage = Style.Image, PressImage = Style.Image, DisableImage = Style.Image,
            ButtonNormalColor = Color.New(color[1], color[2], color[3], color[4]),
        })
        assert(button, '按钮创建失败')
        local label_w = math.max(16, Style.Width - LABEL_INSET_X * 2)
        local label_h = math.max(16, Style.Height - LABEL_INSET_Y * 2)
        local outline = Tokens.COLOR.OUTLINE_DARK
        label = World:CreateUnit('EUITextLabel', {
            Parent = parent, Name = name .. 'Text', Position = Vector2.New(x, 0),
            Size = Vector2.New(label_w, label_h),
            Text = text, FontSize = math.min(Style.FontSize, label_h),
            TextColor = Color.New(255, 255, 255, 255),
            Font = Tokens.font(true),
            FontBold = true,
            FontOutLine = true,
            OutLineColor = Color.New(outline[1], outline[2], outline[3], outline[4]),
            TextAlignmentX = 1,
            TextAlignmentY = 1,
        })
        assert(label, '文字创建失败')
        label.TouchEnabled = false
        label.SwallowTouchEnabled = false
        label.LocalZOrder = 1
        button.TouchEnabled = true
        button.OnClicked:Connect(onClick)
    end)
    if not ok then
        if label then label:Destroy() end
        if button then button:Destroy() end
        print('[InteractionBubble] 创建失败', name, tostring(err))
        return nil
    end
    return button
end

return Bubble
