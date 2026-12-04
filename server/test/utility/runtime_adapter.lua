-- 服务端 Studio 运行时测试适配器（ADR-0047）。
-- 负责双层 RunService:IsStudio 守卫、显式玩家/上下文校验、QA 存档槽检查以及基线捕获与逆序还原。
local RunService = game:GetService("RunService") ---@type any
local RuntimeAdapter = {}
if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
    return RuntimeAdapter
end

local Players = game:GetService("Players") ---@type any
local DeepCopy = require("common.rules.deep_copy")
local GameCfg = require("common.rules.game_cfg")
local ZoneMarkers = require("common.rules.zone_markers")
local ServerRuntime = require("server.runtime.server_runtime")
local PlayerDataHost = require("server.host.player_data_host")
local SaveHost = require("server.host.save_host")

local function ensure_studio()
    if not RunService or type(RunService.IsStudio) ~= "function" or not RunService:IsStudio() then
        error("NOT_STUDIO")
    end
end

local function is_object_like(value)
    if value == nil then return false end
    local t = type(value)
    return t ~= "number" and t ~= "string" and t ~= "boolean" and t ~= "function" and t ~= "thread"
end

local function clone_position(pos)
    if not is_object_like(pos) then return nil end
    local ok, coords = pcall(function()
        return {
            x = pos.x or pos.X,
            y = pos.y or pos.Y,
            z = pos.z or pos.Z,
        }
    end)
    if not ok or type(coords) ~= "table"
        or type(coords.x) ~= "number" or type(coords.y) ~= "number" or type(coords.z) ~= "number" then
        return nil
    end
    return coords
end

local function set_character_position(character, pos)
    if not character or type(pos) ~= "table" then return false end
    local vec = Vector3 and type(Vector3.New) == "function" and Vector3.New(pos.x, pos.y, pos.z) or pos
    if type(character.SetPosition) == "function" then
        local ok, err = pcall(function() character:SetPosition(vec) end) -- 优先走引擎 SetPosition，失败回退属性写入
        if ok then return true end
        print("[server.test.runtime_adapter] character:SetPosition 失败，尝试回退 Position 写入:", tostring(err))
    end
    local ok, err = pcall(function() character.Position = vec end) -- 回退写入 Position，失败向调用方返回 false
    if not ok then
        print("[server.test.runtime_adapter] character.Position 写入失败:", tostring(err))
    end
    return ok
end

local function shallow_same_map(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    for key, val in pairs(a) do
        if b[key] ~= val then return false end
    end
    for key in pairs(b) do
        if a[key] == nil then return false end
    end
    return true
end

local function same_position(a, b, tol)
    if a == nil and b == nil then return true end
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    local limit = tol or 0.5
    return math.abs(a.x - b.x) <= limit
        and math.abs(a.y - b.y) <= limit
        and math.abs(a.z - b.z) <= limit
end

---@return boolean
function RuntimeAdapter.is_studio()
    return RunService ~= nil and type(RunService.IsStudio) == "function" and RunService:IsStudio() == true
end

---@param context any
---@return table?, string?
function RuntimeAdapter.validate_context(context)
    ensure_studio()
    if context == nil then return {} end
    if type(context) ~= "table" then return nil, "INVALID_CONTEXT" end
    return context
end

---@param context table?
---@return table?
function RuntimeAdapter.get_runtime(context)
    ensure_studio()
    if type(context) == "table" and context.runtime ~= nil then return context.runtime end
    if type(ServerRuntime.current) == "function" then return ServerRuntime.current() end
    return nil
end

---@param context table?
---@return table
function RuntimeAdapter.get_player_data_host(context)
    ensure_studio()
    if type(context) == "table" and context.player_data_host ~= nil then return context.player_data_host end
    local runtime = RuntimeAdapter.get_runtime(context)
    if runtime and type(runtime.hosts) == "table" and runtime.hosts.PlayerDataHost then
        return runtime.hosts.PlayerDataHost
    end
    return PlayerDataHost
end

---@param context table?
---@return table?
function RuntimeAdapter.get_save_host(context)
    ensure_studio()
    if type(context) == "table" and context.save_host ~= nil then return context.save_host end
    local runtime = RuntimeAdapter.get_runtime(context)
    if runtime and type(runtime.hosts) == "table" and runtime.hosts.SaveHost then
        return runtime.hosts.SaveHost
    end
    return SaveHost
end

---@param player any
---@param context table?
---@return table?, string?
function RuntimeAdapter.resolve_player_session(player, context)
    ensure_studio()
    if not is_object_like(player) then return nil, "PLAYER_REQUIRED" end
    local ok_uid, user_id = pcall(function() return player.UserId end)
    if not ok_uid or user_id == nil then return nil, "PLAYER_USER_ID_MISSING" end

    local allow_unlisted = type(context) == "table" and context.allow_unlisted_player == true
    if not allow_unlisted and Players and type(Players.GetPlayers) == "function" then
        local online = Players:GetPlayers()
        local listed = false
        for _, item in ipairs(online or {}) do
            if item == player or item.UserId == user_id then
                listed = true
                break
            end
        end
        if not listed then return nil, "PLAYER_NOT_ONLINE" end
    end

    local runtime = RuntimeAdapter.get_runtime(context)
    local data_host = RuntimeAdapter.get_player_data_host(context)
    local save_host = RuntimeAdapter.get_save_host(context)
    local data = data_host and type(data_host.get_data_inst) == "function" and data_host:get_data_inst(player) or nil
    if not data then return nil, "PLAYER_DATA_NOT_READY" end
    local tree = runtime and type(runtime.get_player_tree) == "function" and runtime:get_player_tree(user_id) or nil

    return {
        player = player,
        user_id = user_id,
        runtime = runtime,
        data_host = data_host,
        save_host = save_host,
        data = data,
        tree = tree,
    }
end

---@param session table
---@param _opts table?
---@return boolean, string?
function RuntimeAdapter.check_qa_slot(session, _opts)
    ensure_studio()
    local save_host = session and session.save_host
    if save_host and type(save_host.status) == "function" then
        local st = save_host:status(session.user_id)
        if type(st) == "table" then
            if st.loadState ~= "ready" then return false, "SAVE_STATE_NOT_READY" end
            local slot = st.currentSlot
            if type(slot) == "string" and slot == "" then return false, "QA_SLOT_REQUIRED" end
        end
    end
    local cfg_slot = GameCfg and GameCfg.Save and GameCfg.Save.QaSlot
    if type(cfg_slot) == "string" and cfg_slot == "" then
        return false, "QA_SLOT_REQUIRED"
    end
    return true
end

---@param session table
---@return table?, string?
function RuntimeAdapter.capture_baseline(session)
    ensure_studio()
    if type(session) ~= "table" or not session.data then return nil, "SESSION_INVALID" end
    local snapshot = session.data:serialize()
    if type(snapshot) ~= "table" then return nil, "SNAPSHOT_UNAVAILABLE" end
    local autosave_paused = false
    if session.save_host and type(session.save_host.status) == "function" then
        local st = session.save_host:status(session.user_id)
        autosave_paused = type(st) == "table" and st.autosavePaused == true
    end
    local ok_char, character = pcall(function() return session.player.Character end)
    local position = ok_char and character and clone_position(character.Position) or nil
    return {
        snapshot = DeepCopy.copy(snapshot),
        autosave_paused = autosave_paused,
        position = position,
    }
end

---@param session table
---@param baseline table
---@param opts table?
---@return boolean, string?
function RuntimeAdapter.restore_baseline(session, baseline, opts)
    ensure_studio()
    if type(session) ~= "table" or type(baseline) ~= "table" or type(baseline.snapshot) ~= "table" then
        return false, "INVALID_BASELINE"
    end

    -- 逆序恢复：1) 先恢复角色坐标（若记录了基线坐标）
    if baseline.position ~= nil then
        local ok_char, character = pcall(function() return session.player.Character end) -- 容错读取引擎 Character 引用
        if not ok_char or not character then
            return false, "CHARACTER_UNAVAILABLE"
        end
        if not set_character_position(character, baseline.position) then
            return false, "RESTORE_POSITION_FAILED"
        end
    end

    -- 2) 恢复 PlayerData，同时保留单调递增的 save_meta 防止同会话后续 SaveOps 序列号倒退。
    local restored = DeepCopy.copy(baseline.snapshot)
    if type(session.data.save_meta) == "table" then
        restored.meta = DeepCopy.copy(session.data.save_meta)
    end
    local applied = session.data:apply_save(restored)
    if not applied then return false, "APPLY_SAVE_FAILED" end

    -- 3) 强推 PlayerTree 同步给客户端
    if session.tree and type(session.tree.apply_save_snapshot) == "function" then
        session.tree:apply_save_snapshot(session.data, { force_push = true })
    elseif session.data_host and type(session.data_host.send_item_bar) == "function" then
        session.data_host:send_item_bar(session.player, true)
    end

    -- 4) 恢复自动存档暂停态；若调用方要求落盘同步回 QA 槽且未暂停，则显式回写
    if session.save_host and type(session.save_host.set_autosave_paused) == "function" then
        session.save_host:set_autosave_paused(session.user_id, baseline.autosave_paused == true)
    end
    if type(opts) == "table" and opts.persist == true and baseline.autosave_paused ~= true
        and session.save_host and type(session.save_host.save) == "function" then
        session.save_host:save(session.user_id, session.data:serialize(), "studio_test_restore")
    end
    return true
end

---@param session table
---@param baseline table
---@return boolean, string?
function RuntimeAdapter.verify_baseline(session, baseline)
    ensure_studio()
    if type(session) ~= "table" or type(baseline) ~= "table" or type(baseline.snapshot) ~= "table" then
        return false, "INVALID_BASELINE"
    end
    local current = session.data:serialize()
    if type(current) ~= "table" then return false, "SNAPSHOT_UNAVAILABLE" end
    if current.coin ~= baseline.snapshot.coin then
        return false, "COIN_MISMATCH:" .. tostring(current.coin) .. "~=" .. tostring(baseline.snapshot.coin)
    end
    if not shallow_same_map(current.bait, baseline.snapshot.bait) then
        return false, "BAIT_MISMATCH"
    end
    if #(current.bar or {}) ~= #(baseline.snapshot.bar or {}) then
        return false, "ITEM_BAR_COUNT_MISMATCH"
    end
    if session.save_host and type(session.save_host.status) == "function" then
        local st = session.save_host:status(session.user_id)
        local paused = type(st) == "table" and st.autosavePaused == true
        if paused ~= (baseline.autosave_paused == true) then
            return false, "AUTOSAVE_PAUSED_MISMATCH"
        end
    end
    if baseline.position ~= nil then
        local ok_char, character = pcall(function() return session.player.Character end) -- 容错读取引擎 Character 引用
        local cur_pos = ok_char and character and clone_position(character.Position) or nil
        if cur_pos == nil then
            return false, "POSITION_UNAVAILABLE"
        end
        if not same_position(cur_pos, baseline.position, 1.5) then
            return false, "POSITION_MISMATCH"
        end
    end
    return true
end

---@param session table
---@param pos table
---@return boolean
function RuntimeAdapter.move_player_to(session, pos)
    ensure_studio()
    if type(session) ~= "table" or type(pos) ~= "table" then return false end
    local ok_char, character = pcall(function() return session.player.Character end)
    if not ok_char or not character then return false end
    return set_character_position(character, pos)
end

---@param level integer?
---@return table?
function RuntimeAdapter.find_shop_stand_position(level)
    ensure_studio()
    local want_level = level or 1
    local stands = GameCfg and GameCfg.Shop and GameCfg.Shop.Stands or {}
    for _, stand in ipairs(stands) do
        if (stand.Level or 1) == want_level then
            local anchor_name = stand.AnchorName or stand.Anchor
            if anchor_name and type(ZoneMarkers.anchor_position_of) == "function" then
                local pos = ZoneMarkers.anchor_position_of(ZoneMarkers.resolve_baked(GameCfg), anchor_name)
                if pos then return clone_position(pos) end
            end
            if stand.Position then return clone_position(stand.Position) end
        end
    end
    return nil
end

return RuntimeAdapter
