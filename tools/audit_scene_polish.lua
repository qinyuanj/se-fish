-- 编辑态场景视觉/物理分层契约审计器（ADR-0049 / ADR-0051）。
-- 检查全 7 个钓鱼区的物理代理、地形、视觉壳、主题装饰、存量装饰、局部氛围、Lighting 与临时残留约束。
--
-- 用法（仓库根执行）：
--   lua tools/audit_scene_polish.lua [--editor-instance <port|pid|map-name>] [-h|--help]

local seam = require('tools.seam')

local M = {}

M.ZONE_NAMES = { '01 鱼塘', '02 虾池', '03 蟹湖', '04 树林岛', '05 沙滩岛', '06 礁石岛', '07 火山岛' }
M.EXPECTED_PROXY_COUNT = 18
M.EXPECTED_TERRAIN_COUNT = 16
M.MAX_THEME_POLISH_COUNT = 400
M.MAX_ATMOSPHERE_NODES = 15
M.ALLOWED_LIGHTING_CHILDREN = { ['海雾'] = true }
M.ALLOWED_ATMOSPHERE_TYPES = { SimplePointLight = true, EffectUnit = true, PresetLink = true }
M.NON_PHYSICS_UNIT_TYPES = {
    RenderUnit = true,
    SimplePointLight = true,
    EffectUnit = true,
    PresetLink = true,
    ModelUnit = true,
    SkinUnit = true,
}

local TIER1_ZONES = { 1, 5, 7 }
local TIER2_ZONES = { 2, 3, 4, 6 }

-- 单一 SUMMARY 协议定义：{ 线上键, 报告分组(nil 为顶层), { { 探针字段, 报告字段 }, ... } }
local SUMMARY_SCHEMA = {
    { 'proxy', 'proxy', { { 'proxy_total', 'total' }, { 'proxy_bad', 'bad' } } },
    { 'terrain', 'terrain', { { 'terrain_total', 'total' } } },
    { 'vp', 'visual_polish', { { 'vp_total', 'total' }, { 'vp_bad_col', 'bad_col' }, { 'vp_bad_stat', 'bad_stat' } } },
    { 'tp', 'theme_polish', { { 'tp_total', 'total' }, { 'tp_bad_col', 'bad_col' }, { 'tp_bad_stat', 'bad_stat' }, { 'tp_bad_name', 'bad_name' } } },
    { 'decor', 'decor', { { 'decor_total', 'total' }, { 'decor_bad_col', 'bad_col' }, { 'decor_non_static', 'non_static' } } },
    { 'atmos', 'atmosphere', { { 'atmos_total', 'total' }, { 'atmos_bad_col', 'bad_col' }, { 'atmos_bad_name', 'bad_name' }, { 'atmos_bad_type', 'bad_type' } } },
    { 'tmp', nil, { { 'temp_leftover', 'temp_leftover' } } },
}

local SUMMARY_PATTERN
local SUMMARY_FIELDS = {}
local SUMMARY_INIT_LUA
local SUMMARY_EMIT_LUA

do
    local pat_groups, fmt_groups, init_parts, arg_parts = {}, {}, {}, {}
    for _, group in ipairs(SUMMARY_SCHEMA) do
        local wire, section, fields = group[1], group[2], group[3]
        local pat_slots, fmt_slots = {}, {}
        for _, field in ipairs(fields) do
            SUMMARY_FIELDS[#SUMMARY_FIELDS + 1] = { section = section, key = field[2] }
            pat_slots[#pat_slots + 1] = '(%d+)'
            fmt_slots[#fmt_slots + 1] = '%d'
            init_parts[#init_parts + 1] = field[1] .. ' = 0'
            arg_parts[#arg_parts + 1] = 'summary.' .. field[1]
        end
        pat_groups[#pat_groups + 1] = wire .. '=' .. table.concat(pat_slots, '/')
        fmt_groups[#fmt_groups + 1] = wire .. '=' .. table.concat(fmt_slots, '/')
    end
    SUMMARY_PATTERN = '^' .. table.concat(pat_groups, '|') .. '$'
    SUMMARY_INIT_LUA = 'local summary = { ' .. table.concat(init_parts, ', ') .. ' }\n'
    SUMMARY_EMIT_LUA = string.format(
        'print(string.format("%%s SUMMARY|%s", TAG, %s))\nprint(TAG .. " AUDIT_DONE")\n',
        table.concat(fmt_groups, '|'),
        table.concat(arg_parts, ', ')
    )
end

local USAGE_TEXT = table.concat({
    '用法：lua tools/audit_scene_polish.lua [选项]',
    '选项：',
    '  --editor-instance <id>  指定活体编辑器实例（port / pid / map-name，默认读 EDITOR_INSTANCE）',
    '  -h, --help              显示帮助信息',
}, '\n')

--- 解析命令行参数；遇到未知选项或 --editor-instance 缺值时报错。
---@param argv string[]|nil
---@return { editor_instance: string|nil, help: boolean }
function M.parse_cli_args(argv)
    local opts = { editor_instance = nil, help = false }
    if not argv then return opts end
    local i = 1
    while argv[i] ~= nil do
        local token = argv[i]
        if token == '-h' or token == '--help' then
            opts.help = true
        elseif token == '--editor-instance' then
            local val = argv[i + 1]
            if type(val) ~= 'string' or val == '' or val:sub(1, 1) == '-' then
                error('参数 --editor-instance 缺少实例标识值', 0)
            end
            opts.editor_instance = val
            i = i + 1
        else
            error('未知命令行参数: ' .. tostring(token) .. '（支持 --editor-instance <id>、-h/--help）', 0)
        end
        i = i + 1
    end
    return opts
end

local function render_lua_string_array(items)
    local parts = {}
    for i, item in ipairs(items) do
        parts[i] = string.format('%q', item)
    end
    return '{ ' .. table.concat(parts, ', ') .. ' }'
end

local function render_lua_string_set(set)
    local keys = {}
    for k, enabled in pairs(set) do
        if enabled then keys[#keys + 1] = k end
    end
    table.sort(keys)
    local parts = {}
    for i, k in ipairs(keys) do
        parts[i] = string.format('[%q] = true', k)
    end
    return '{ ' .. table.concat(parts, ', ') .. ' }'
end

-- 编辑态只读审计脚本主体（纯 Lua，兼容 SE 沙盒；头部常量与尾部 SUMMARY 由 build_audit_lua 注入）。
local AUDIT_LUA_BODY = [=[
local World = editor:GetService("World")
local DebugService = editor:GetService("DebugService")
local ok_light, Lighting = pcall(function() return editor:GetService("Lighting") end)

local MAX_DETAIL_FAILS = 30
local detail_fails = 0
local detail_overflow_emitted = false

local function stype(v)
    local ok, t = pcall(type, v)
    return ok and t or ""
end

local function sstr(v)
    if v == nil then return "" end
    local ok, s = pcall(tostring, v)
    return ok and s or ""
end

local function srepr(v)
    if v == nil then return "nil" end
    local ok, s = pcall(tostring, v)
    return ok and s or "?"
end

local function emit_fail(msg)
    print(TAG .. " FAIL|" .. sstr(msg))
end

local function emit_detail_fail(msg)
    if detail_fails < MAX_DETAIL_FAILS then
        detail_fails = detail_fails + 1
        emit_fail(msg)
    elseif not detail_overflow_emitted then
        detail_overflow_emitted = true
        emit_fail("违规明细超过 " .. tostring(MAX_DETAIL_FAILS) .. " 条，其余已省略")
    end
end

-- fail-closed 属性读取：优先 GetProperty，缺值或报错再回退索引；绝不折叠 false。
local function get_prop(u, k)
    local ok, v = pcall(function() return u:GetProperty(k) end)
    if ok and v ~= nil then return true, v end
    local ok2, v2 = pcall(function() return u[k] end)
    if ok2 then return true, v2 end
    if ok then return true, nil end
    return false, nil
end

local function get_name(u)
    local ok, v = get_prop(u, "Name")
    return ok and sstr(v) or ""
end

local function get_unit_type(u)
    local ok, t = pcall(function() return u:GetUnitType() end)
    if not ok or t == nil then return false, nil end
    local ts = sstr(t)
    if ts == "" then return false, nil end
    return true, ts
end

local function get_children(u, path)
    local ok, ch = pcall(function() return u:GetChildren() end)
    if not ok or ch == nil or stype(ch) ~= "table" then
        emit_fail("读取子节点失败: " .. sstr(path))
        return {}
    end
    return ch
end

local function get_collision_volume(u)
    local ok, vol = pcall(function() return DebugService:GetUnitCollisionVolume(u) end)
    if not ok or vol == nil or stype(vol) ~= "number" then return false, nil end
    if vol ~= vol or vol == math.huge or vol == -math.huge then return false, nil end
    return true, vol
end

local function is_link(nm)
    return nm == "PresetLink" or nm == "Link"
end

local function col_flag_bad(ok, v, allow_nil)
    if not ok then return true end
    if v == false then return false end
    if allow_nil and v == nil then return false end
    return true
end

local function check_zero_collision(u, ok_t, utype)
    local allow_nil = ok_t and non_physics_types[utype] == true
    local ok_pa, pa = get_prop(u, "PhysicsActive")
    local ok_cc, cc = get_prop(u, "CanCollide")
    local ok_cq, cq = get_prop(u, "CanQuery")
    local vol_ok, vol = get_collision_volume(u)
    local bad = col_flag_bad(ok_pa, pa, allow_nil)
        or col_flag_bad(ok_cc, cc, allow_nil)
        or col_flag_bad(ok_cq, cq, allow_nil)
        or (not vol_ok) or vol ~= 0
    if not bad then return false, nil end
    return true, string.format(
        "pa=%s:%s cc=%s:%s cq=%s:%s vol=%s:%s",
        tostring(ok_pa), srepr(pa),
        tostring(ok_cc), srepr(cc),
        tostring(ok_cq), srepr(cq),
        tostring(vol_ok), srepr(vol)
    )
end

local function walk_managed_tree(root, root_path, on_unit)
    local function walk(node, prefix)
        for _, c in ipairs(get_children(node, prefix)) do
            local nm = get_name(c)
            if not is_link(nm) then
                local path = prefix .. "/" .. nm
                local ok_t, utype = get_unit_type(c)
                if ok_t and utype == "Folder" then
                    walk(c, path)
                elseif on_unit(c, nm, path, ok_t, utype) then
                    walk(c, path)
                end
            end
        end
    end
    walk(root, root_path)
end

local tp_by_zone, zone_index_by_name, zone_nodes = {}, {}, {}
for i, zn in ipairs(zones) do
    tp_by_zone[i] = 0
    zone_index_by_name[zn] = i
    zone_nodes[i] = {}
end

-- 1. 顶层扫描：TerrainUnit 计数与 7 个钓鱼区定位
local world_children = get_children(World, "World")
for _, top in ipairs(world_children) do
    local nm = get_name(top)
    local ok_t, utype = get_unit_type(top)
    if (ok_t and utype == "TerrainUnit")
        or (not ok_t and (nm:find("地形", 1, true) or nm:find("Terrain", 1, true))) then
        summary.terrain_total = summary.terrain_total + 1
    end
    local zidx = zone_index_by_name[nm]
    if zidx then
        local list = zone_nodes[zidx]
        list[#list + 1] = top
    end
end

-- 2. 全 World 递归扫描临时残留节点
local function scan_temp_list(list, prefix)
    for _, c in ipairs(list) do
        local nm = get_name(c)
        if not is_link(nm) then
            local path = prefix .. "/" .. nm
            if nm:match("^ZZ_Calibration") or nm:match("^__TMP_") then
                summary.temp_leftover = summary.temp_leftover + 1
                emit_fail("临时残留节点: " .. path)
            end
            scan_temp_list(get_children(c, path), path)
        end
    end
end
scan_temp_list(world_children, "World")

-- 3. Lighting 直接子节点审计
if not ok_light or not Lighting then
    emit_fail("无法获取 Lighting 服务")
else
    for _, c in ipairs(get_children(Lighting, "Lighting")) do
        local nm = get_name(c)
        if nm ~= "" then print(TAG .. " LIGHTING|" .. nm) end
    end
end

local function audit_proxy_tree(root, root_path)
    walk_managed_tree(root, root_path, function(c, _, path)
        summary.proxy_total = summary.proxy_total + 1
        local ok_vis, vis = get_prop(c, "ModelVisible")
        local ok_pa, pa = get_prop(c, "PhysicsActive")
        local ok_cc, cc = get_prop(c, "CanCollide")
        local ok_cq, cq = get_prop(c, "CanQuery")
        local vol_ok, vol = get_collision_volume(c)
        local bad = (not ok_vis) or vis ~= false
            or (not ok_pa) or pa ~= true
            or (not ok_cc) or cc ~= true
            or (not ok_cq) or cq ~= true
            or (not vol_ok) or vol <= 0
        if bad then
            summary.proxy_bad = summary.proxy_bad + 1
            emit_fail(string.format(
                "物理代理异常: %s vis=%s:%s pa=%s:%s cc=%s:%s cq=%s:%s vol=%s:%s",
                path, tostring(ok_vis), srepr(vis),
                tostring(ok_pa), srepr(pa), tostring(ok_cc), srepr(cc),
                tostring(ok_cq), srepr(cq), tostring(vol_ok), srepr(vol)
            ))
        end
        return true
    end)
end

local VISUAL_CFG = {
    vp = { total = "vp_total", col = "vp_bad_col", stat = "vp_bad_stat", label = "VisualPolish", emit_stat = true },
    tp = { total = "tp_total", col = "tp_bad_col", stat = "tp_bad_stat", label = "ThemePolish", emit_stat = true, check_tp = true },
    decor = { total = "decor_total", col = "decor_bad_col", stat = "decor_non_static", label = "装饰层", allow_water = true },
}

local function audit_visual_tree(root, root_path, kind, zone_idx)
    local cfg = VISUAL_CFG[kind]
    walk_managed_tree(root, root_path, function(c, nm, path, ok_t, utype)
        local is_water = ok_t and utype == "WaterUnit"
        if is_water and cfg.allow_water then return false end
        summary[cfg.total] = summary[cfg.total] + 1
        if cfg.check_tp then tp_by_zone[zone_idx] = tp_by_zone[zone_idx] + 1 end
        local col_bad, col_detail = check_zero_collision(c, ok_t, utype)
        if is_water then
            col_bad = true
            emit_detail_fail("VisualPolish/ThemePolish禁止放置WaterUnit: " .. path)
        end
        if col_bad then
            summary[cfg.col] = summary[cfg.col] + 1
            if not is_water then emit_detail_fail(cfg.label .. "碰撞异常: " .. path .. " " .. col_detail) end
        end
        local ok_st, st = get_prop(c, "IsStaticOptimization")
        if (not ok_st) or st ~= true then
            summary[cfg.stat] = summary[cfg.stat] + 1
            if cfg.emit_stat then emit_detail_fail(cfg.label .. "未开启静态优化: " .. path) end
        end
        if cfg.check_tp and not nm:match("^TP_") then
            summary.tp_bad_name = summary.tp_bad_name + 1
            emit_detail_fail("ThemePolish非法命名(须TP_前缀): " .. path)
        end
        return true
    end)
end

local function audit_atmosphere_tree(root, root_path)
    walk_managed_tree(root, root_path, function(c, nm, path, ok_t, utype)
        summary.atmos_total = summary.atmos_total + 1
        local col_bad, col_detail = check_zero_collision(c, ok_t, utype)
        if col_bad then
            summary.atmos_bad_col = summary.atmos_bad_col + 1
            emit_detail_fail("Atmosphere碰撞异常: " .. path .. " " .. col_detail)
        end
        if not nm:match("^AT_") then
            summary.atmos_bad_name = summary.atmos_bad_name + 1
            emit_detail_fail("Atmosphere非法命名(须AT_前缀): " .. path)
        end
        if not (ok_t and allowed_atmos_types[utype]) then
            summary.atmos_bad_type = summary.atmos_bad_type + 1
            emit_detail_fail("Atmosphere非法节点类型: " .. path .. " type=" .. tostring(utype))
        end
        return true
    end)
end

-- 4. 逐区检查 5 个受管容器完整性并审计各层
for i, zn in ipairs(zones) do
    local zlist = zone_nodes[i]
    if #zlist == 0 then
        emit_fail("缺失钓鱼区: " .. zn)
    else
        if #zlist > 1 then emit_fail("重复钓鱼区: " .. zn .. " x" .. tostring(#zlist)) end
        local z = zlist[1]
        local pp_name = "Z" .. i .. "_PhysicsProxy"
        local vp_name = "Z" .. i .. "_VisualPolish"
        local tp_name = "Z" .. i .. "_ThemePolish"
        local atm_name = "Z" .. i .. "_Atmosphere"
        local decor_name = "装饰"
        local managed_order = { pp_name, vp_name, tp_name, atm_name, decor_name }
        local managed = {}
        for _, cname in ipairs(managed_order) do managed[cname] = {} end
        for _, child in ipairs(get_children(z, zn)) do
            local bucket = managed[get_name(child)]
            if bucket then bucket[#bucket + 1] = child end
        end
        for _, cname in ipairs(managed_order) do
            local bucket = managed[cname]
            if #bucket == 0 then
                emit_fail("缺失受管容器: " .. zn .. "/" .. cname)
            elseif #bucket > 1 then
                emit_fail("重复受管容器: " .. zn .. "/" .. cname .. " x" .. tostring(#bucket))
            end
        end
        for _, pp in ipairs(managed[pp_name]) do audit_proxy_tree(pp, zn .. "/" .. pp_name) end
        for _, vp in ipairs(managed[vp_name]) do audit_visual_tree(vp, zn .. "/" .. vp_name, "vp", i) end
        for _, tp in ipairs(managed[tp_name]) do audit_visual_tree(tp, zn .. "/" .. tp_name, "tp", i) end
        for _, dec in ipairs(managed[decor_name]) do audit_visual_tree(dec, zn .. "/" .. decor_name, "decor", i) end
        for _, atm in ipairs(managed[atm_name]) do audit_atmosphere_tree(atm, zn .. "/" .. atm_name) end
    end
end

for i = 1, #zones do
    print(string.format("%s ZONE|%d|%d", TAG, i, tp_by_zone[i]))
end
]=]

--- 生成可在编辑态执行的只读场景分层审计脚本。
---@param tag string
---@return string
function M.build_audit_lua(tag)
    if type(tag) ~= 'string' or tag == '' then
        error('审计脚本 tag 必须是非空字符串', 0)
    end
    local header = string.format(
        'local TAG = %q\nlocal zones = %s\nlocal allowed_atmos_types = %s\nlocal non_physics_types = %s\n',
        tag,
        render_lua_string_array(M.ZONE_NAMES),
        render_lua_string_set(M.ALLOWED_ATMOSPHERE_TYPES),
        render_lua_string_set(M.NON_PHYSICS_UNIT_TYPES)
    )
    return header .. SUMMARY_INIT_LUA .. AUDIT_LUA_BODY .. SUMMARY_EMIT_LUA
end

local function parse_summary_payload(payload)
    local raw = { payload:match(SUMMARY_PATTERN) }
    if #raw ~= #SUMMARY_FIELDS then
        error('场景审计 SUMMARY 格式非法: ' .. tostring(payload), 0)
    end
    local parsed = {}
    for i, spec in ipairs(SUMMARY_FIELDS) do
        local n = tonumber(raw[i])
        if n == nil then
            error('场景审计 SUMMARY 数值字段非法(第 ' .. tostring(i) .. ' 项): ' .. tostring(payload), 0)
        end
        if spec.section then
            parsed[spec.section] = parsed[spec.section] or {}
            parsed[spec.section][spec.key] = n
        else
            parsed[spec.key] = n
        end
    end
    return parsed
end

local function consume_payload(payload, state)
    local fail_msg = payload:match('FAIL|(.+)$')
    if fail_msg then state.fails[#state.fails + 1] = fail_msg; return end
    local zidx, zcnt = payload:match('ZONE|(%d+)|(%d+)$')
    if zidx and zcnt then state.by_zone[tonumber(zidx)] = tonumber(zcnt); return end
    local light_name = payload:match('LIGHTING|(.+)$')
    if light_name then state.lighting[#state.lighting + 1] = light_name; return end
    local sum = payload:match('SUMMARY|(.+)$')
    if sum then state.summary = sum; return end
    if payload == 'AUDIT_DONE' or payload:match('%sAUDIT_DONE$') then state.saw_done = true end
end

--- 解析编辑态审计日志行数组（或原始多行文本），返回结构化报告与是否收到 AUDIT_DONE 标记。
---@param lines string[]|string
---@param tag string|nil
---@return table, boolean
function M.parse_audit_lines(lines, tag)
    local line_list = lines
    if type(lines) == 'string' then
        line_list = {}
        for line in lines:gmatch('[^\r\n]+') do line_list[#line_list + 1] = line end
    elseif type(lines) ~= 'table' then
        error('场景审计日志输入必须是行数组或字符串', 0)
    end

    local state = { fails = {}, by_zone = {}, lighting = {}, summary = nil, saw_done = false }
    local has_tag = type(tag) == 'string' and tag ~= ''
    for _, raw_line in ipairs(line_list) do
        if type(raw_line) == 'string' then
            local clean = raw_line:gsub('[\r\n]+$', ''):gsub('"%s*$', '')
            local payload, matched = clean, true
            if has_tag then
                local pos = clean:find(tag, 1, true)
                if not pos then
                    matched = false
                else
                    payload = clean:sub(pos + #tag):gsub('^%s+', '')
                end
            end
            if matched then consume_payload(payload, state) end
        end
    end

    if not state.summary then
        error('场景审计日志缺少 SUMMARY 汇总行', 0)
    end

    local report = parse_summary_payload(state.summary)
    report.theme_polish.by_zone = state.by_zone
    report.lighting = { children = state.lighting }
    report.fails = state.fails
    return report, state.saw_done
end

local function format_tier_summary(by_zone)
    if type(by_zone) ~= 'table' or next(by_zone) == nil then
        return nil
    end
    local function fmt_group(label, indices)
        local parts, total = {}, 0
        for _, idx in ipairs(indices) do
            local cnt = tonumber(by_zone[idx]) or 0
            total = total + cnt
            parts[#parts + 1] = string.format('Z%d=%d', idx, cnt)
        end
        return string.format('%s(%s, 合计%d)', label, table.concat(parts, '/'), total)
    end
    return 'ThemePolish 分布：'
        .. fmt_group('Tier 1[01/05/07]', TIER1_ZONES)
        .. ' | '
        .. fmt_group('Tier 2[02/03/04/06]', TIER2_ZONES)
end

local function check_lighting_children(children, errors)
    local counts = {}
    for _, name in ipairs(children or {}) do
        if not M.ALLOWED_LIGHTING_CHILDREN[name] then
            errors[#errors + 1] = 'Lighting 存在未授权子节点: ' .. tostring(name)
        else
            counts[name] = (counts[name] or 0) + 1
        end
    end
    local required = {}
    for name, allowed in pairs(M.ALLOWED_LIGHTING_CHILDREN) do
        if allowed then required[#required + 1] = name end
    end
    table.sort(required)
    for _, name in ipairs(required) do
        local c = counts[name] or 0
        if c == 0 then
            errors[#errors + 1] = 'Lighting 缺失必需子节点: ' .. name
        elseif c > 1 then
            errors[#errors + 1] = 'Lighting 子节点重复: ' .. name .. ' x' .. tostring(c)
        end
    end
end

local function check_theme_polish_zones(by_zone, expected_total, errors)
    if type(by_zone) ~= 'table' then
        errors[#errors + 1] = 'ThemePolish 缺少分区分布统计（by_zone）'
        return
    end
    local zone_sum = 0
    for i, zn in ipairs(M.ZONE_NAMES) do
        local cnt = by_zone[i]
        if cnt == nil or cnt == 0 then
            errors[#errors + 1] = string.format('ThemePolish 分区 %s 缺失（Z%d=0）', zn, i)
        elseif type(cnt) ~= 'number' or cnt ~= cnt or cnt == math.huge or cnt == -math.huge
            or cnt < 0 or math.floor(cnt) ~= cnt then
            errors[#errors + 1] = string.format('ThemePolish 分区 %s 计数非法（Z%d=%s）', zn, i, tostring(cnt))
        else
            zone_sum = zone_sum + cnt
        end
    end
    if zone_sum ~= expected_total then
        errors[#errors + 1] = string.format(
            'ThemePolish 分区合计与总数不一致（分区合计 %d，总数 %d）',
            zone_sum, expected_total
        )
    end
end

--- 评估结构化审计报告，输出是否通过、全部违规错误与汇总文本。
---@param report table
---@return { ok: boolean, errors: string[], summary_text: string }
function M.evaluate(report)
    if type(report) ~= 'table' then
        error('审计报告对象无效', 0)
    end
    local errors = {}
    local function add_err(cond, fmt, ...)
        if cond then errors[#errors + 1] = string.format(fmt, ...) end
    end

    local proxy = report.proxy or {}
    local terrain = report.terrain or {}
    local vp = report.visual_polish or {}
    local tp = report.theme_polish or {}
    local decor = report.decor or {}
    local atmos = report.atmosphere or {}
    local lighting_children = (report.lighting and report.lighting.children) or {}
    local tmp = report.temp_leftover or 0
    local fails = report.fails or {}

    local pt, pb = proxy.total or 0, proxy.bad or 0
    local terr = terrain.total or 0
    local vpt, vpbc, vpbs = vp.total or 0, vp.bad_col or 0, vp.bad_stat or 0
    local tpt, tpbc, tpbs, tpbn = tp.total or 0, tp.bad_col or 0, tp.bad_stat or 0, tp.bad_name or 0
    local dt, dbc, dns = decor.total or 0, decor.bad_col or 0, decor.non_static or 0
    local at, abc, abn, abt = atmos.total or 0, atmos.bad_col or 0, atmos.bad_name or 0, atmos.bad_type or 0

    add_err(pt ~= M.EXPECTED_PROXY_COUNT, '物理代理数量不等于 %d（实际 %d）', M.EXPECTED_PROXY_COUNT, pt)
    add_err(pb > 0, '物理代理存在异常项（%d 件）', pb)
    add_err(terr ~= M.EXPECTED_TERRAIN_COUNT, 'TerrainUnit 数量不等于 %d（实际 %d）', M.EXPECTED_TERRAIN_COUNT, terr)
    add_err(vpt <= 0, 'VisualPolish 扫描为空（total=0）')
    add_err(vpbc > 0, 'VisualPolish 存在碰撞违规（%d 件）', vpbc)
    add_err(vpbs > 0, 'VisualPolish 存在未开启静态优化项（%d 件）', vpbs)
    add_err(tpt <= 0, 'ThemePolish 扫描为空（total=0）')
    add_err(tpt > M.MAX_THEME_POLISH_COUNT, 'ThemePolish 超出预算上限 %d（实际 %d）', M.MAX_THEME_POLISH_COUNT, tpt)
    add_err(tpbc > 0, 'ThemePolish 存在碰撞违规（%d 件）', tpbc)
    add_err(tpbs > 0, 'ThemePolish 存在未开启静态优化项（%d 件）', tpbs)
    add_err(tpbn > 0, 'ThemePolish 存在非法命名项（%d 件）', tpbn)
    check_theme_polish_zones(tp.by_zone, tpt, errors)
    add_err(dbc > 0, '装饰层存在碰撞违规（%d 件）', dbc)
    add_err(at <= 0, 'Atmosphere 扫描为空（total=0）')
    add_err(at > M.MAX_ATMOSPHERE_NODES, '局部氛围节点超出上限 %d（实际 %d）', M.MAX_ATMOSPHERE_NODES, at)
    add_err(abc > 0, '局部氛围节点存在碰撞违规（%d 件）', abc)
    add_err(abn > 0, '局部氛围节点存在非法命名项（%d 件）', abn)
    add_err(abt > 0, '局部氛围节点存在非法类型项（%d 件）', abt)
    check_lighting_children(lighting_children, errors)
    add_err(tmp > 0, '存在临时残留节点（%d 件）', tmp)
    for _, msg in ipairs(fails) do
        errors[#errors + 1] = tostring(msg)
    end

    local light_desc = #lighting_children > 0 and table.concat(lighting_children, ',') or '无'
    local lines = {
        string.format(
            '场景分层审计：PhysicsProxy=%d(异常%d) | TerrainUnit=%d | VisualPolish=%d(碰撞%d,非静态%d)'
                .. ' | ThemePolish=%d/%d(碰撞%d,非静态%d,非法命名%d) | 装饰=%d(碰撞%d,非静态%d)'
                .. ' | Atmosphere=%d/%d(碰撞%d,非法命名%d,非法类型%d) | Lighting=[%s] | 残留=%d',
            pt, pb, terr,
            vpt, vpbc, vpbs,
            tpt, M.MAX_THEME_POLISH_COUNT, tpbc, tpbs, tpbn,
            dt, dbc, dns,
            at, M.MAX_ATMOSPHERE_NODES, abc, abn, abt,
            light_desc, tmp
        ),
    }
    local tier_line = format_tier_summary(tp.by_zone)
    if tier_line then lines[#lines + 1] = tier_line end

    return {
        ok = #errors == 0,
        errors = errors,
        summary_text = table.concat(lines, '\n'),
    }
end

local probe_seq = 0

local function next_run_id()
    probe_seq = probe_seq + 1
    return string.format('%d_%d_%d', os.time(), math.floor(os.clock() * 1000), probe_seq)
end

local function resolve_tmp_dir(opts)
    local dir = (type(opts) == 'table' and type(opts.tmp_dir) == 'string' and opts.tmp_dir ~= '')
        and opts.tmp_dir or 'tmp'
    dir = dir:gsub('\\', '/'):gsub('/+$', '')
    return dir ~= '' and dir or 'tmp'
end

local function run_editor_cli(edcli, inst, sub_args, action_label, tmp_dir)
    local argv = { edcli }
    if inst and inst ~= '' then
        argv[#argv + 1] = '--editor-instance'
        argv[#argv + 1] = inst
    end
    for _, a in ipairs(sub_args) do
        argv[#argv + 1] = a
    end
    local code, out = seam.capture({ argv = argv, tmp_dir = tmp_dir })
    if code ~= 0 then
        error(string.format('%s失败 (exit=%s): %s', action_label, tostring(code), tostring(out)), 0)
    end
    return out
end

--- 通过活体编辑器执行只读审计脚本并解析日志，返回结构化报告。
---@param editor_instance string|nil
---@param opts { tmp_dir?: string }|nil
---@return table
function M.fetch_from_editor(editor_instance, opts)
    local edcli, cli_err = seam.editor_cli()
    if not edcli then error(cli_err, 0) end
    local inst = editor_instance or os.getenv('EDITOR_INSTANCE')
    local run_id = next_run_id()
    local tag = string.format('[SCENE_POLISH_AUDIT_%s]', run_id)
    local tmp_dir = resolve_tmp_dir(opts)

    seam.ensure_dir(tmp_dir)
    local probe_path = string.format('%s/audit_scene_polish_probe_%s.lua', tmp_dir, run_id)
    local ok_exec, exec_err = pcall(function()
        local f = assert(io.open(probe_path, 'wb'))
        f:write(M.build_audit_lua(tag))
        f:close()
        run_editor_cli(
            edcli, inst,
            { 'exec', '--file', probe_path, '--expect-edit-mode' },
            '编辑态审计脚本执行', tmp_dir
        )
    end)
    os.remove(probe_path)
    if not ok_exec then error(exec_err, 0) end

    local out = run_editor_cli(
        edcli, inst,
        { 'log', 'grep', tag:sub(2, -2), '--context', '0', '--max-matches', '1000' },
        '读取审计日志', tmp_dir
    )
    local lines = {}
    for line in out:gmatch('[^\r\n]+') do
        if line:sub(1, 1) == '>' then
            lines[#lines + 1] = line:gsub('"%s*$', '')
        end
    end

    local report, saw_done = M.parse_audit_lines(lines, tag)
    if not saw_done then
        error('场景审计未收到完整 AUDIT_DONE 输出', 0)
    end
    return report
end

--- CLI 入口：解析参数、执行采集与评估并输出结果。
---@param argv string[]|nil
---@param opts { tmp_dir?: string }|nil
---@return boolean
function M.run(argv, opts)
    local cli_opts = M.parse_cli_args(argv)
    if cli_opts.help then
        print(USAGE_TEXT)
        return true
    end
    local report = M.fetch_from_editor(cli_opts.editor_instance, opts)
    local result = M.evaluate(report)
    print(result.summary_text)
    if not result.ok then
        for _, msg in ipairs(result.errors) do
            print('FAIL: ' .. msg)
        end
        return false
    end
    print('PASS: 全 7 区场景视觉/物理分层契约全部通过')
    return true
end

if arg and arg[0] and arg[0]:find('audit_scene_polish', 1, true) then
    if not M.run(arg) then
        os.exit(1)
    end
end

return M
