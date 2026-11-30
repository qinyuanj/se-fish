local GameUI = {}
local Players = game:GetService("Players")
---@cast Players Players?

function GameUI.get_eui_manager(_)
    local lp = Players and Players.LocalPlayer
    if not lp then return nil end
    return lp.PlayerGui.EuiManager
end

function GameUI:get_ui_root()
    local euiMgr = self:get_eui_manager()
    if not euiMgr then return end

    return euiMgr:GetRootNode()
end

function GameUI.apply_text(_, target, text)
    if not target then return end
    if target.SetText then
        target:SetText(text)
    elseif target.SetButtonText then
        target:SetButtonText(text)
    end
end

function GameUI.apply_text_color(_, target, color)
    if not target or color == nil then return end
    if target.SetTextColor then
        target:SetTextColor(color)
    elseif target.SetButtonTextColor then
        target:SetButtonTextColor(color)
    end
end

function GameUI.read_text_color(_, target)
    if not target then return nil end
    if target.GetTextColor then
        return target:GetTextColor()
    elseif target.GetButtonTextColor then
        return target:GetButtonTextColor()
    end
    return nil
end

function GameUI:create_scene_node(prefabKey, attachUnit, Offset)
    local eui = self:get_eui_manager()
    if not eui then return nil end
    local Socket = "AttachPoint"

    if not Offset then Offset = Vector3.New(0, 5, 0) end

    local InheritVisible = true
    local sceneNode = eui:CreateSceneUIByPrefabKeyAttachUnit(prefabKey, attachUnit, Socket, Offset, InheritVisible) 
    return sceneNode
end

_G.GameUI = GameUI

return GameUI