-- 编辑态场景视觉/物理分层契约审计器（ADR-0049 / ADR-0051）。
-- 检查全 7 个钓鱼区的物理代理、地形、视觉壳、主题装饰、存量装饰、局部氛围、Lighting 与临时残留约束。
--
-- 用法（仓库根执行）：
--   lua tools/audit_scene_polish.lua [--editor-instance <port|pid|map-name>] [-h|--help]

local seam = require('tools.seam')

local M = {}

M.ZONE_NAMES = { '01 鱼塘', '02 虾池', '03 蟹湖', '04 树林岛', '05 沙滩岛', '06 礁石岛', '07 火山岛' }
M.EXPECTED_PROXY_COUNT = 35
M.EXPECTED_TERRAIN_COUNT = 12
M.MAX_THEME_POLISH_COUNT = 400
M.MAX_ATMOSPHERE_NODES = 15
M.ALLOWED_LIGHTING_CHILDREN = { ['海雾'] = true }

local TIER1_ZONES = { 1, 5, 7 }
local TIER2_ZONES = { 2, 3, 4, 6 }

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

-- 编辑态只读审计脚本主体（由 build_audit_lua 在顶部注入 TAG 与 zones）。
local AUDIT_LUA_BODY = [=[
local World = editor:GetService("World")
local DebugService = editor:GetService("DebugService")
local ok_light, Lighting = pcall(function() return editor:GetService("Lighting") end)

local MAX_DETAIL_FAILS = 30
local detail_fails = 0
local detail_overflow_emitted = false

local function sstr(v)
    if v == nil then return "" end
    local ok, s = pcall(tostring, v)
    return ok and s or ""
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

-- fail-closed 属性读取：优先 GetProperty，回退索引；绝不将 false 折叠为 nil。
local function get_prop(u, k)
    local ok, v = pcall(function() return u:GetProperty(k) end)
    if ok then return true, v end
    local ok2, v2 = pcall(function() return u[k] end)
    if ok2 then return true, v2 end
    return false, nil
end

local function get_name(u)
    local ok, v = get_prop(u, "Name")
    if not ok then return "" end
    return sstr(v)
end

local function get_unit_type(u)
    local ok, t = pcall(function() return u:GetUnitType() end)
    if not ok or t == nil then return false, nil end
    local ts = sstr(t)
    if ts == "" then return false, nil end
    return true, ts
end

local function get_children(u)
    local ok, ch = pcall(function() return u:GetChildren() end)
    if not ok or ch == nil then return {} end
    local ok_t, is_tbl = pcall(function() return type(ch) == "table" end)
    if ok_t and is_tbl then return ch end
    return {}
end

local function get_collision_volume(u)
    local ok, vol = pcall(function() return DebugService:GetUnitCollisionVolume(u) end)
    if not ok or vol == nil then return false, nil end
    local ok_t, is_num = pcall(function() return type(vol) == "number" end)
    if not ok_t or not is_num or vol ~= vol or vol == math.huge or vol == -math.huge then
        return false, nil
    end
    return true, vol
end

local function is_link(nm)
    return nm == "PresetLink" or nm == "Link"
end

local function check_zero_collision(u)
    local ok_pa, pa = get_prop(u, "PhysicsActive")
    local ok_cc, cc = get_prop(u, "CanCollide")
    local ok_cq, cq = get_prop(u, "CanQuery")
    local vol_ok, vol = get_collision_volume(u)
    local bad = (not ok_pa) or pa == true
        or (not ok_cc) or cc == true
        or (not ok_cq) or cq == true
        or (not vol_ok) or vol > 0
    if not bad then return false, nil end
    return true, string.format(
        "pa=%s:%s cc=%s:%s cq=%s:%s vol=%s:%s",
        tostring(ok_pa), tostring(pa),
        tostring(ok_cc), tostring(cc),
        tostring(ok_cq), tostring(cq),
        tostring(vol_ok), tostring(vol)
    )
end

local summary = {
    proxy_total = 0, proxy_bad = 0,
    terrain_total = 0,
    vp_total = 0, vp_bad_col = 0, vp_bad_stat = 0,
    tp_total = 0, tp_bad_col = 0, tp_bad_stat = 0, tp_bad_name = 0,
    decor_total = 0, decor_bad_col = 0, decor_bad_stat = 0,
    atmos_total = 0, atmos_bad_col = 0, atmos_bad_name = 0,
    temp_leftover = 0,
}

local tp_by_zone = {}
local zone_index_by_name = {}
local zone_nodes = {}
for i, zn in ipairs(zones) do
    tp_by_zone[i] = 0
    zone_index_by_name[zn] = i
    zone_nodes[i] = {}
end

-- 1. 顶层扫描：TerrainUnit 计数 + 7 个钓鱼区定位（检测重复与缺失）
for _, top in ipairs(get_children(World)) do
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
local function scan_temp_leftover(parent, prefix)
    for _, c in ipairs(get_children(parent)) do
        local nm = get_name(c)
        if not is_link(nm) then
            local path = prefix .. "/" .. nm
            if nm:match("^ZZ_Calibration") or nm:match("^__TMP_") then
                summary.temp_leftover = summary.temp_leftover + 1
                emit_fail("临时残留节点: " .. path)
            end
            scan_temp_leftover(c, path)
        end
    end
end
scan_temp_leftover(World, "World")

-- 3. Lighting 直接子节点审计
if not ok_light or not Lighting then
    emit_fail("无法获取 Lighting 服务")
else
    for _, c in ipairs(get_children(Lighting)) do
        local nm = get_name(c)
        if nm ~= "" then
            print(TAG .. " LIGHTING|" .. nm)
        end
    end
end

local function audit_proxy_tree(root, root_path)
    local function walk(node, prefix)
        for _, c in ipairs(get_children(node)) do
            local nm = get_name(c)
            if not is_link(nm) then
                local path = prefix .. "/" .. nm
                local ok_t, utype = get_unit_type(c)
                if ok_t and utype == "Folder" then
                    walk(c, path)
                else
                    summary.proxy_total = summary.proxy_total + 1
                    local ok_vis, vis = get_prop(c, "ModelVisible")
                    local ok_pa, pa = get_prop(c, "PhysicsActive")
                    local ok_cc, cc = get_prop(c, "CanCollide")
                    local ok_cq, cq = get_prop(c, "CanQuery")
                    local vol_ok, vol = get_collision_volume(c)
                    local bad = (not ok_vis) or vis == true
                        or (not ok_pa) or pa ~= true
                        or (not ok_cc) or cc ~= true
                        or (not ok_cq) or cq ~= true
                        or (not vol_ok) or vol <= 0
                    if bad then
                        summary.proxy_bad = summary.proxy_bad + 1
                        emit_fail(string.format(
                            "物理代理异常: %s vis=%s:%s pa=%s:%s cc=%s:%s cq=%s:%s vol=%s:%s",
                            path,
                            tostring(ok_vis), tostring(vis),
                            tostring(ok_pa), tostring(pa),
                            tostring(ok_cc), tostring(cc),
                            tostring(ok_cq), tostring(cq),
                            tostring(vol_ok), tostring(vol)
                        ))
                    end
                    walk(c, path)
                end
            end
        end
    end
    walk(root, root_path)
end

local function audit_visual_tree(root, root_path, kind, zone_idx)
    local function walk(node, prefix)
        for _, c in ipairs(get_children(node)) do
            local nm = get_name(c)
            if not is_link(nm) then
                local path = prefix .. "/" .. nm
                local ok_t, utype = get_unit_type(c)
                if ok_t and utype == "Folder" then
                    walk(c, path)
                elseif not (ok_t and utype == "WaterUnit") then
                    local col_bad, col_detail = check_zero_collision(c)
                    local ok_st, st = get_prop(c, "IsStaticOptimization")
                    local stat_bad = (not ok_st) or st ~= true
                    if kind == "vp" then
                        summary.vp_total = summary.vp_total + 1
                        if col_bad then
                            summary.vp_bad_col = summary.vp_bad_col + 1
                            emit_detail_fail("VisualPolish碰撞异常: " .. path .. " " .. col_detail)
                        end
                        if stat_bad then
                            summary.vp_bad_stat = summary.vp_bad_stat + 1
                            emit_detail_fail("VisualPolish未开启静态优化: " .. path)
                        end
                    elseif kind == "tp" then
                        summary.tp_total = summary.tp_total + 1
                        tp_by_zone[zone_idx] = tp_by_zone[zone_idx] + 1
                        if col_bad then
                            summary.tp_bad_col = summary.tp_bad_col + 1
                            emit_detail_fail("ThemePolish碰撞异常: " .. path .. " " .. col_detail)
                        end
                        if stat_bad then
                            summary.tp_bad_stat = summary.tp_bad_stat + 1
                            emit_detail_fail("ThemePolish未开启静态优化: " .. path)
                        end
                        if nm:match("^Z%d+_") then
                            summary.tp_bad_name = summary.tp_bad_name + 1
                            emit_detail_fail("ThemePolish非法命名(禁Z<n>_前缀): " .. path)
                        end
                    elseif kind == "decor" then
                        summary.decor_total = summary.decor_total + 1
                        if col_bad then
                            summary.decor_bad_col = summary.decor_bad_col + 1
                            emit_detail_fail("装饰层碰撞异常: " .. path .. " " .. col_detail)
                        end
                        if stat_bad then
                            summary.decor_bad_stat = summary.decor_bad_stat + 1
                        end
                    end
                    walk(c, path)
                end
            end
        end
    end
    walk(root, root_path)
end

local function audit_atmosphere_tree(root, root_path)
    local function walk(node, prefix)
        for _, c in ipairs(get_children(node)) do
            local nm = get_name(c)
            if not is_link(nm) then
                local path = prefix .. "/" .. nm
                local ok_t, utype = get_unit_type(c)
                if ok_t and utype == "Folder" then
                    walk(c, path)
                else
                    summary.atmos_total = summary.atmos_total + 1
                    local col_bad, col_detail = check_zero_collision(c)
                    if col_bad then
                        summary.atmos_bad_col = summary.atmos_bad_col + 1
                        emit_detail_fail("Atmosphere碰撞异常: " .. path .. " " .. col_detail)
                    end
                    if nm:match("^Z%d+_") then
                        summary.atmos_bad_name = summary.atmos_bad_name + 1
                        emit_detail_fail("Atmosphere非法命名(禁Z<n>_前缀): " .. path)
                    end
                    walk(c, path)
                end
            end
        end
    end
    walk(root, root_path)
end

-- 4. 逐区检查受管容器（检测重复容器）并审计各层
for i, zn in ipairs(zones) do
    local zlist = zone_nodes[i]
    if #zlist == 0 then
        emit_fail("缺失钓鱼区: " .. zn)
    else
        if #zlist > 1 then
            emit_fail("重复钓鱼区: " .. zn .. " x" .. tostring(#zlist))
        end
        local z = zlist[1]
        local pp_name = "Z" .. i .. "_PhysicsProxy"
        local vp_name = "Z" .. i .. "_VisualPolish"
        local tp_name = "Z" .. i .. "_ThemePolish"
        local atm_name = "Z" .. i .. "_Atmosphere"
        local decor_name = "装饰"
        local managed = {
            [pp_name] = {},
            [vp_name] = {},
            [tp_name] = {},
            [atm_name] = {},
            [decor_name] = {},
        }
        for _, child in ipairs(get_children(z)) do
            local cname = get_name(child)
            local bucket = managed[cname]
            if bucket then
                bucket[#bucket + 1] = child
            end
        end
        for cname, bucket in pairs(managed) do
            if #bucket > 1 then
                emit_fail("重复受管容器: " .. zn .. "/" .. cname .. " x" .. tostring(#bucket))
            end
        end
        for _, pp in ipairs(managed[pp_name]) do
            audit_proxy_tree(pp, zn .. "/" .. pp_name)
        end
        for _, vp in ipairs(managed[vp_name]) do
            audit_visual_tree(vp, zn .. "/" .. vp_name, "vp", i)
        end
        for _, tp in ipairs(managed[tp_name]) do
            audit_visual_tree(tp, zn .. "/" .. tp_name, "tp", i)
        end
        for _, dec in ipairs(managed[decor_name]) do
            audit_visual_tree(dec, zn .. "/" .. decor_name, "decor", i)
        end
        for _, atm in ipairs(managed[atm_name]) do
            audit_atmosphere_tree(atm, zn .. "/" .. atm_name)
        end
    end
end

for i = 1, #zones do
    print(string.format("%s ZONE|%d|%d", TAG, i, tp_by_zone[i]))
end

print(string.format(
    "%s SUMMARY|proxy=%d/%d|terrain=%d|vp=%d/%d/%d|tp=%d/%d/%d/%d|decor=%d/%d/%d|atmos=%d/%d/%d|tmp=%d",
    TAG,
    summary.proxy_total, summary.proxy_bad,
    summary.terrain_total,
    summary.vp_total, summary.vp_bad_col, summary.vp_bad_stat,
    summary.tp_total, summary.tp_bad_col, summary.tp_bad_stat, summary.tp_bad_name,
    summary.decor_total, summary.decor_bad_col, summary.decor_bad_stat,
    summary.atmos_total, summary.atmos_bad_col, summary.atmos_bad_name,
    summary.temp_leftover
))
print(TAG .. " AUDIT_DONE")
]=]

--- 生成可在编辑态执行的只读场景分层审计脚本。
---@param tag string
---@return string
function M.build_audit_lua(tag)
    if type(tag) ~= 'string' or tag == '' then
        error('审计脚本 tag 必须是非空字符串', 0)
    end
    local header = string.format(
        'local TAG = %q\nlocal zones = %s\n',
        tag,
        render_lua_string_array(M.ZONE_NAMES)
    )
    return header .. AUDIT_LUA_BODY
end

local SUMMARY_PATTERN = table.concat({
    '^proxy=(%d+)/(%d+)',
    '|terrain=(%d+)',
    '|vp=(%d+)/(%d+)/(%d+)',
    '|tp=(%d+)/(%d+)/(%d+)/(%d+)',
    '|decor=(%d+)/(%d+)/(%d+)',
    '|atmos=(%d+)/(%d+)/(%d+)',
    '|tmp=(%d+)$',
})

local function parse_summary_payload(payload)
    local raw = { payload:match(SUMMARY_PATTERN) }
    if #raw ~= 17 then
        error('场景审计 SUMMARY 格式非法: ' .. tostring(payload), 0)
    end
    local nums = {}
    for i = 1, 17 do
        local n = tonumber(raw[i])
        if n == nil then
            error('场景审计 SUMMARY 数值字段非法(第 ' .. tostring(i) .. ' 项): ' .. tostring(payload), 0)
        end
        nums[i] = n
    end
    return nums
end

--- 解析编辑态审计日志行数组，返回结构化报告与是否收到 AUDIT_DONE 标记。
---@param lines string[]
---@param tag string|nil
---@return table, boolean
function M.parse_audit_lines(lines, tag)
    if type(lines) ~= 'table' then
        error('场景审计日志输入必须是行数组', 0)
    end
    local fails = {}
    local by_zone = {}
    local lighting_children = {}
    local summary_payload = nil
    local saw_done = false
    local has_tag = type(tag) == 'string' and tag ~= ''

    for _, raw_line in ipairs(lines) do
        if type(raw_line) == 'string' then
            local clean = raw_line:gsub('[\r\n]+$', ''):gsub('"%s*$', '')
            local payload = clean
            local matched = true
            if has_tag then
                local pos = clean:find(tag, 1, true)
                if not pos then
                    matched = false
                else
                    payload = clean:sub(pos + #tag):gsub('^%s+', '')
                end
            end
            if matched then
                local fail_msg = payload:match('FAIL|(.+)$')
                if fail_msg then
                    fails[#fails + 1] = fail_msg
                else
                    local zidx, zcnt = payload:match('ZONE|(%d+)|(%d+)$')
                    if zidx and zcnt then
                        by_zone[tonumber(zidx)] = tonumber(zcnt)
                    else
                        local light_name = payload:match('LIGHTING|(.+)$')
                        if light_name then
                            lighting_children[#lighting_children + 1] = light_name
                        else
                            local sum = payload:match('SUMMARY|(.+)$')
                            if sum then
                                summary_payload = sum
                            elseif payload == 'AUDIT_DONE' or payload:match('%sAUDIT_DONE$') then
                                saw_done = true
                            end
                        end
                    end
                end
            end
        end
    end

    if not summary_payload then
        error('场景审计日志缺少 SUMMARY 汇总行', 0)
    end
    local n = parse_summary_payload(summary_payload)

    local report = {
        proxy = { total = n[1], bad = n[2] },
        terrain = { total = n[3] },
        visual_polish = { total = n[4], bad_col = n[5], bad_stat = n[6] },
        theme_polish = {
            total = n[7],
            bad_col = n[8],
            bad_stat = n[9],
            bad_name = n[10],
            by_zone = by_zone,
        },
        decor = { total = n[11], bad_col = n[12], bad_stat = n[13] },
        atmosphere = { total = n[14], bad_col = n[15], bad_name = n[16] },
        lighting = { children = lighting_children },
        temp_leftover = n[17],
        fails = fails,
    }
    return report, saw_done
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

--- 评估结构化审计报告，输出是否通过、全部违规错误与汇总文本。
---@param report table
---@return { ok: boolean, errors: string[], summary_text: string }
function M.evaluate(report)
    if type(report) ~= 'table' then
        error('审计报告对象无效', 0)
    end
    local errors = {}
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
    local dt, dbc, dbs = decor.total or 0, decor.bad_col or 0, decor.bad_stat or 0
    local at, abc, abn = atmos.total or 0, atmos.bad_col or 0, atmos.bad_name or 0

    if pt ~= M.EXPECTED_PROXY_COUNT then
        errors[#errors + 1] = string.format('物理代理数量不等于 %d（实际 %d）', M.EXPECTED_PROXY_COUNT, pt)
    end
    if pb > 0 then
        errors[#errors + 1] = string.format('物理代理存在异常项（%d 件）', pb)
    end
    if terr ~= M.EXPECTED_TERRAIN_COUNT then
        errors[#errors + 1] = string.format('TerrainUnit 数量不等于 %d（实际 %d）', M.EXPECTED_TERRAIN_COUNT, terr)
    end
    if vpt <= 0 then
        errors[#errors + 1] = 'VisualPolish 扫描为空（total=0）'
    end
    if vpbc > 0 then
        errors[#errors + 1] = string.format('VisualPolish 存在碰撞违规（%d 件）', vpbc)
    end
    if vpbs > 0 then
        errors[#errors + 1] = string.format('VisualPolish 存在未开启静态优化项（%d 件）', vpbs)
    end
    if tpt > M.MAX_THEME_POLISH_COUNT then
        errors[#errors + 1] = string.format('ThemePolish 超出预算上限 %d（实际 %d）', M.MAX_THEME_POLISH_COUNT, tpt)
    end
    if tpbc > 0 then
        errors[#errors + 1] = string.format('ThemePolish 存在碰撞违规（%d 件）', tpbc)
    end
    if tpbs > 0 then
        errors[#errors + 1] = string.format('ThemePolish 存在未开启静态优化项（%d 件）', tpbs)
    end
    if tpbn > 0 then
        errors[#errors + 1] = string.format('ThemePolish 存在非法命名项（%d 件）', tpbn)
    end
    if dbc > 0 then
        errors[#errors + 1] = string.format('装饰层存在碰撞违规（%d 件）', dbc)
    end
    if at > M.MAX_ATMOSPHERE_NODES then
        errors[#errors + 1] = string.format('局部氛围节点超出上限 %d（实际 %d）', M.MAX_ATMOSPHERE_NODES, at)
    end
    if abc > 0 then
        errors[#errors + 1] = string.format('局部氛围节点存在碰撞违规（%d 件）', abc)
    end
    if abn > 0 then
        errors[#errors + 1] = string.format('局部氛围节点存在非法命名项（%d 件）', abn)
    end
    check_lighting_children(lighting_children, errors)
    if tmp > 0 then
        errors[#errors + 1] = string.format('存在临时残留节点（%d 件）', tmp)
    end
    for _, msg in ipairs(fails) do
        errors[#errors + 1] = tostring(msg)
    end

    local light_desc = #lighting_children > 0 and table.concat(lighting_children, ',') or '无'
    local lines = {
        string.format(
            '场景分层审计：PhysicsProxy=%d(异常%d) | TerrainUnit=%d | VisualPolish=%d(碰撞%d,非静态%d)'
                .. ' | ThemePolish=%d/%d(碰撞%d,非静态%d,非法命名%d) | 装饰=%d(碰撞%d,非静态%d)'
                .. ' | Atmosphere=%d/%d(碰撞%d,非法命名%d) | Lighting=[%s] | 残留=%d',
            pt, pb, terr,
            vpt, vpbc, vpbs,
            tpt, M.MAX_THEME_POLISH_COUNT, tpbc, tpbs, tpbn,
            dt, dbc, dbs,
            at, M.MAX_ATMOSPHERE_NODES, abc, abn,
            light_desc, tmp
        ),
    }
    local tier_line = format_tier_summary(tp.by_zone)
    if tier_line then
        lines[#lines + 1] = tier_line
    end

    return {
        ok = #errors == 0,
        errors = errors,
        summary_text = table.concat(lines, '\n'),
    }
end

local function run_editor_cli(edcli, inst, sub_args, action_label)
    local argv = { edcli }
    if inst and inst ~= '' then
        argv[#argv + 1] = '--editor-instance'
        argv[#argv + 1] = inst
    end
    for _, a in ipairs(sub_args) do
        argv[#argv + 1] = a
    end
    local code, out = seam.capture({ argv = argv })
    if code ~= 0 then
        error(string.format('%s失败 (exit=%s): %s', action_label, tostring(code), tostring(out)), 0)
    end
    return out
end

--- 通过活体编辑器执行只读审计脚本并解析日志，返回结构化报告。
---@param editor_instance string|nil
---@return table
function M.fetch_from_editor(editor_instance)
    local edcli, cli_err = seam.editor_cli()
    if not edcli then error(cli_err, 0) end
    local inst = editor_instance or os.getenv('EDITOR_INSTANCE')
    local tag = string.format('[SCENE_POLISH_AUDIT_%d]', os.time())

    seam.ensure_dir('tmp')
    local probe_path = string.format('tmp/audit_scene_polish_probe_%d.lua', os.time())
    local ok_exec, exec_err = pcall(function()
        local f = assert(io.open(probe_path, 'wb'))
        f:write(M.build_audit_lua(tag))
        f:close()
        run_editor_cli(
            edcli,
            inst,
            { 'exec', '--file', probe_path, '--expect-edit-mode' },
            '编辑态审计脚本执行'
        )
    end)
    os.remove(probe_path)
    if not ok_exec then
        error(exec_err, 0)
    end

    local out = run_editor_cli(
        edcli,
        inst,
        { 'log', 'grep', tag:sub(2, -2), '--context', '0', '--max-matches', '1000' },
        '读取审计日志'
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
---@return boolean
function M.run(argv)
    local opts = M.parse_cli_args(argv)
    if opts.help then
        print(USAGE_TEXT)
        return true
    end
    local report = M.fetch_from_editor(opts.editor_instance)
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
