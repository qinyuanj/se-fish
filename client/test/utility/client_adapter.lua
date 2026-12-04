-- 客户端 Studio 运行时测试适配器（ADR-0047）。
-- 提供双层 RunService:IsStudio 守卫，统一安全访问 _G.ClientSpoke（Store / services）、GameUI 与 LocalPlayer。
local RunService = game:GetService("RunService") ---@type any
local ClientAdapter = {}
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return ClientAdapter
end

local Players = game:GetService("Players") ---@type any
local GameUI = require("client.host.game_ui")

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

---@return boolean
function ClientAdapter.is_studio()
    return RunService ~= nil and type(RunService.IsStudio) == "function" and RunService:IsStudio() == true
end

---@param restore_context any
---@return table?, string?
function ClientAdapter.validate_context(restore_context)
    ensure_studio()
    if restore_context == nil then return {} end
    if type(restore_context) ~= "table" then return nil, "INVALID_RESTORE_CONTEXT" end
    return restore_context
end

---@param context table?
---@return table?
function ClientAdapter.get_client_spoke(context)
    ensure_studio()
    if type(context) == "table" and type(context.client_spoke) == "table" then
        return context.client_spoke
    end
    local spoke = rawget(_G, "ClientSpoke")
    return type(spoke) == "table" and spoke or nil
end

---@param context table?
---@return table?
function ClientAdapter.get_store(context)
    local spoke = ClientAdapter.get_client_spoke(context)
    return spoke and type(spoke.Store) == "table" and spoke.Store or nil
end

---@param context table?
---@return table?
function ClientAdapter.get_services(context)
    local spoke = ClientAdapter.get_client_spoke(context)
    return spoke and type(spoke.services) == "table" and spoke.services or nil
end

---@param context table?
---@return any
function ClientAdapter.get_local_player(context)
    ensure_studio()
    if type(context) == "table" and context.local_player ~= nil then return context.local_player end
    return Players and Players.LocalPlayer or nil
end

---@param context table?
---@return any
function ClientAdapter.get_ui_root(context)
    ensure_studio()
    if type(context) == "table" and context.ui_root ~= nil then return context.ui_root end
    if GameUI and type(GameUI.get_ui_root) == "function" then
        local ok, root = pcall(function() return GameUI:get_ui_root() end) -- 容错探测 UI 根节点，失败返回 nil 由断言报告
        if ok then return root end
        print("[client.test.client_adapter] GameUI:get_ui_root 失败:", tostring(root))
    end
    return nil
end

---@param store table?
---@return number?
function ClientAdapter.read_coin(store)
    if type(store) ~= "table" or not store.coin or type(store.coin.now) ~= "function" then return nil end
    local value = store.coin:now()
    return type(value) == "number" and value or nil
end

---@param store table?
---@param bait_id string
---@return number
function ClientAdapter.read_bait_count(store, bait_id)
    if type(store) ~= "table" or not store.item_bar or type(store.item_bar.now) ~= "function" then return 0 end
    local bar = store.item_bar:now()
    if type(bar) ~= "table" or type(bar.bait) ~= "table" then return 0 end
    local count = bar.bait[bait_id]
    return type(count) == "number" and count or 0
end

---@param store table?
---@param goods_number number?
---@return number
function ClientAdapter.read_shop_purchases(store, goods_number)
    if type(store) ~= "table" or not store.shop or type(store.shop.now) ~= "function" then return 0 end
    local snap = store.shop:now()
    if type(snap) ~= "table" or type(snap.purchases) ~= "table" then return 0 end
    local count = goods_number ~= nil and snap.purchases[goods_number] or nil
    return type(count) == "number" and count or 0
end

---@param context table?
---@return table
function ClientAdapter.snapshot_state(context)
    ensure_studio()
    local store = ClientAdapter.get_store(context)
    local player = ClientAdapter.get_local_player(context)
    local ui_root = ClientAdapter.get_ui_root(context)
    return {
        has_store = store ~= nil,
        has_services = ClientAdapter.get_services(context) ~= nil,
        has_local_player = player ~= nil,
        has_ui_root = ui_root ~= nil,
        coin = ClientAdapter.read_coin(store),
        worm = ClientAdapter.read_bait_count(store, "worm"),
    }
end

return ClientAdapter
