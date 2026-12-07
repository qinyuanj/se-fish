-- 架构分层的唯一声明与 Lua 5.4 门禁。业务源码不依赖本模块。
-- levels 与 uml-viewer 一样按“内层优先”排列；靠前的是低层。
local lfs = require('lfs')

local M = {}

M.policy = {
  roots = { 'client', 'common', 'server' },
  -- 只扫描 require 边、不进分层名单的源码根：forbidden 规则对它们同样生效。
  guarded_roots = { 'tools' },
  -- 内层优先（rank 0 -> rank 6，对应 L6 -> L0）：
  -- L6 三端整包库、L5 配置内容、L4 纯领域规则与模型、L3 宿主适配与 UI 底座、L2 状态/视图/玩法、L1 组合根与运行时编排、L0 Studio 运行时测试层。
  levels = {
    -- Rank 0（L6 三端整包库）
    { ids = { 'client.packages', 'server.packages', 'common.packages' } },
    -- Rank 1（L5 配置内容）
    { ids = { 'common.cfg' } },
    -- Rank 2（L4 纯规则与模型，零引擎 I/O）
    { ids = { 'client.rules', 'common.rules', 'server.rules' } },
    -- Rank 3（L3 宿主适配与 UI 底座）
    { ids = { 'client.host', 'client.ui', 'common.host', 'server.host' } },
    -- Rank 4（L2 状态 / 视图 / 玩法）
    { ids = { 'client.store', 'client.views', 'server.gameplay' } },
    -- Rank 5（L1 组合根与运行时编排）
    { ids = { 'server.runtime' }, modules = { 'client.main', 'server.main' } },
    -- Rank 6（L0 Studio 运行时测试层，物理同树、单向依赖正式层，ADR-0047）
    { ids = { 'client.test', 'common.test', 'server.test' } },
  },
  cycle_exempt = { '^client%.packages%.', '^server%.packages%.', '^common%.packages%.' },
  forbidden = {
    { name = 'common_independent', from = { '^common%.' }, to = { '^client%.', '^server%.' } },
    { name = 'client_not_server', from = { '^client%.' }, to = { '^server%.' } },
    { name = 'server_not_client', from = { '^server%.' }, to = { '^client%.' } },
    -- 正式代码引用测试夹具会把假数据带进产物（曾生成 108 条假锚点）。
    { name = 'no_test_imports', from = { '^client%.', '^common%.', '^server%.', '^tools%.' },
      to = { '^tests%.' } },
    -- ADR-0047 物理同树、门禁隔离：正式业务代码与 tools 严禁反向引用三端 Studio 测试层。
    {
      name = 'no_studio_test_imports',
      from = { '^client%.', '^common%.', '^server%.', '^tools%.' },
      exclude_from = {
        '^client%.test$', '^client%.test%.',
        '^common%.test$', '^common%.test%.',
        '^server%.test$', '^server%.test%.',
      },
      to = {
        '^client%.test$', '^client%.test%.',
        '^common%.test$', '^common%.test%.',
        '^server%.test$', '^server%.test%.',
      },
    },
    -- ADR-0032 单向边界：服务端 Spoke 编排与玩法树禁止反向 require 能力宿主叶子模块。
    {
      name = 'spoke_no_legacy_reverse_dep',
      from = {
        '^server%.gameplay$', '^server%.gameplay%.',
        '^server%.runtime$', '^server%.runtime%.',
      },
      to = {
        '^server%.host%.ability_api$', '^server%.host%.ability_behaviors$', '^server%.host%.ability_behaviors%.',
      },
    },
    -- 客户端视图层禁止直连 common.host.re_util，所有出站发包统一经 ctx.services（ClientHostAdapter）。
    { name = 'views_no_direct_re_util', from = { '^client%.views$', '^client%.views%.' }, to = { '^common%.host%.re_util$' } },
    -- 官方包单向依赖边界：非 *.packages.* 的业务模块只能 require 四个官方包的公开 api 入口，
    -- 严禁直接依赖内部实现模块（零豁免）。
    {
      name = 'no_official_package_internals',
      from = { '^client%.', '^common%.', '^server%.', '^tools%.' },
      exclude_from = {
        '^client%.packages%.', '^common%.packages%.', '^server%.packages%.',
      },
      to = {
        '^client%.packages%.official_ai_feature%.', '^common%.packages%.official_ai_feature%.',
        '^server%.packages%.official_ai_feature%.',
        '^client%.packages%.modifier_system%.', '^common%.packages%.modifier_system%.',
        '^server%.packages%.modifier_system%.',
        '^client%.packages%.attr_rule%.', '^common%.packages%.attr_rule%.',
        '^server%.packages%.attr_rule%.',
        '^client%.packages%.ability_system%.', '^common%.packages%.ability_system%.',
        '^server%.packages%.ability_system%.',
      },
      exclude_to = {
        '^client%.packages%.official_ai_feature%.api$', '^common%.packages%.official_ai_feature%.api$',
        '^server%.packages%.official_ai_feature%.api$',
        '^client%.packages%.modifier_system%.api$', '^common%.packages%.modifier_system%.api$',
        '^server%.packages%.modifier_system%.api$',
        '^client%.packages%.attr_rule%.api$', '^common%.packages%.attr_rule%.api$',
        '^server%.packages%.attr_rule%.api$',
        '^client%.packages%.ability_system%.api$', '^common%.packages%.ability_system%.api$',
        '^server%.packages%.ability_system%.api$',
      },
    },
    -- L2 玩法状态与规则层不得跳过 L3 宿主适配层直接 require 四个官方包。
    {
      name = 'no_gameplay_direct_official_packages',
      from = { '^server%.gameplay$', '^server%.gameplay%.' },
      to = {
        '^server%.packages%.official_ai_feature%.', '^common%.packages%.official_ai_feature%.',
        '^server%.packages%.modifier_system%.', '^common%.packages%.modifier_system%.',
        '^server%.packages%.attr_rule%.', '^common%.packages%.attr_rule%.',
        '^server%.packages%.ability_system%.', '^common%.packages%.ability_system%.',
      },
    },
    -- 自研包单向边界：包外模块只能通过 common.packages.spoke.api 与 spoke_eggy.api 访问，
    -- 严禁深 require runtime/reactive 等内部子模块（batch 已由 spoke.api 公开导出）。
    {
      name = 'no_spoke_internals',
      from = { '^client%.', '^common%.', '^server%.', '^tools%.' },
      exclude_from = {
        '^common%.packages%.spoke$', '^common%.packages%.spoke%.',
        '^common%.packages%.spoke_eggy$', '^common%.packages%.spoke_eggy%.',
      },
      to = {
        '^common%.packages%.spoke%.',
        '^common%.packages%.spoke_eggy%.',
      },
      exclude_to = {
        '^common%.packages%.spoke%.api$',
        '^common%.packages%.spoke_eggy%.api$',
      },
    },
    -- L2 同秩隔离：client.store 与 client.views 互不直接依赖（经 client.main 组合根装配与注入）。
    { name = 'store_no_views', from = { '^client%.store$', '^client%.store%.' }, to = { '^client%.views$', '^client%.views%.' } },
    { name = 'views_no_direct_store', from = { '^client%.views$', '^client%.views%.' }, to = { '^client%.store$', '^client%.store%.' } },
    -- L2 活鱼物种行为叶子不得反向依赖其他 gameplay 模块，仅允许同子树内部引用（如 kit）。
    {
      name = 'fish_behaviors_no_other_gameplay',
      from = { '^server%.gameplay%.fish%.behaviors$', '^server%.gameplay%.fish%.behaviors%.' },
      to = { '^server%.gameplay%.' },
      exclude_to = { '^server%.gameplay%.fish%.behaviors$', '^server%.gameplay%.fish%.behaviors%.' },
    },
    -- L2 server.gameplay 三子树隔离（fish / shared / player）：
    -- 1. fish 与 shared 禁止反向依赖 player；
    -- 2. fish 与 shared 互不直接依赖（跨实体协作经由 shared.life_facade 注入或上层编排）。
    {
      name = 'gameplay_subtrees_no_reverse_dep',
      from = { '^server%.gameplay%.fish$', '^server%.gameplay%.fish%.', '^server%.gameplay%.shared$', '^server%.gameplay%.shared%.' },
      to = { '^server%.gameplay%.player$', '^server%.gameplay%.player%.' },
    },
    {
      name = 'gameplay_fish_no_shared',
      from = { '^server%.gameplay%.fish$', '^server%.gameplay%.fish%.' },
      to = { '^server%.gameplay%.shared$', '^server%.gameplay%.shared%.' },
    },
    {
      name = 'gameplay_shared_no_fish',
      from = { '^server%.gameplay%.shared$', '^server%.gameplay%.shared%.' },
      to = { '^server%.gameplay%.fish$', '^server%.gameplay%.fish%.' },
    },
  },
}

local function sorted_keys(map)
  local out = {}
  for key in pairs(map) do out[#out + 1] = key end
  table.sort(out)
  return out
end

local function classify(policy, id)
  for rank, group in ipairs(policy.levels) do
    for _, module in ipairs(group.modules or {}) do
      if id == module then return rank - 1, module end
    end
    for _, prefix in ipairs(group.ids or {}) do
      if id == prefix or id:sub(1, #prefix + 1) == prefix .. '.' then
        return rank - 1, prefix
      end
    end
  end
end

local function matches(id, patterns)
  for _, pattern in ipairs(patterns) do
    if id:match(pattern) then return true end
  end
  return false
end

local function cycles(modules, edges)
  local adjacency, index_of, low, stacked, stack = {}, {}, {}, {}, {}
  local components, counter = {}, 0
  for _, id in ipairs(modules) do adjacency[id] = {} end
  for _, edge in ipairs(edges) do
    if adjacency[edge.from] and adjacency[edge.to] then
      adjacency[edge.from][edge.to] = true
    end
  end
  local function visit(id)
    counter = counter + 1
    index_of[id], low[id] = counter, counter
    stack[#stack + 1], stacked[id] = id, true
    for _, target in ipairs(sorted_keys(adjacency[id])) do
      if not index_of[target] then
        visit(target)
        low[id] = math.min(low[id], low[target])
      elseif stacked[target] then
        low[id] = math.min(low[id], index_of[target])
      end
    end
    if low[id] == index_of[id] then
      local component = {}
      repeat
        local member = table.remove(stack)
        stacked[member] = nil
        component[#component + 1] = member
      until member == id
      if #component > 1 or adjacency[id][id] then
        table.sort(component)
        components[#components + 1] = component
      end
    end
  end
  for _, id in ipairs(modules) do if not index_of[id] then visit(id) end end
  table.sort(components, function(a, b) return a[1] < b[1] end)
  return components
end

local function projection_cycles(modules, edges)
  local views = { [''] = true }
  for _, id in ipairs(modules) do
    local prefix
    for part in id:gmatch('[^.]+') do
      prefix = prefix and prefix .. '.' .. part or part
      views[prefix] = true
    end
  end
  local result = {}
  for _, view in ipairs(sorted_keys(views)) do
    local children, nodes, node_seen = {}, {}, {}
    local prefix = view == '' and '' or view .. '.'
    for _, id in ipairs(modules) do
      if view == '' or id:sub(1, #prefix) == prefix then
        local rest = id:sub(#prefix + 1)
        local segment = rest:match('^([^.]+)')
        if segment then
          local child = prefix .. segment
          children[id] = child
          if not node_seen[child] then nodes[#nodes + 1], node_seen[child] = child, true end
        end
      end
    end
    local projected = {}
    for _, edge in ipairs(edges) do
      local from, to = children[edge.from], children[edge.to]
      if from and to and from ~= to then projected[#projected + 1] = { from = from, to = to } end
    end
    table.sort(nodes)
    for _, component in ipairs(cycles(nodes, projected)) do
      result[#result + 1] = { view = view, component = component }
    end
  end
  return result
end

function M.check(policy, graph)
  local known = {}
  for _, id in ipairs(graph.modules) do known[id] = true end
  -- Skynet 门面自动发现：同时存在 foo 与 foo.* 模块时，foo 为公共门面（排除整包目录 packages）。
  local facade_set, facades = {}, {}
  if policy.enforce_facade_boundary ~= false then
    for _, id in ipairs(graph.modules) do
      local prefix
      for part in id:gmatch('[^.]+') do
        prefix = prefix and prefix .. '.' .. part or part
        if prefix ~= id and known[prefix]
          and not prefix:match('%.packages%.')
          and not prefix:match('^[^.]+%.packages$') then
          if not facade_set[prefix] then
            facade_set[prefix] = true
            facades[#facades + 1] = prefix
          end
        end
      end
    end
    table.sort(facades, function(a, b)
      if #a ~= #b then return #a < #b end
      return a < b
    end)
  end
  local violations = {}
  local function add(item) violations[#violations + 1] = item end
  for _, id in ipairs(graph.modules) do
    if not classify(policy, id) then add({ kind = 'unclassified_module', module = id }) end
  end
  local edges = {}
  for _, edge in ipairs(graph.edges) do
    for _, rule in ipairs(policy.forbidden or {}) do
      local excluded = (rule.exclude_from and matches(edge.from, rule.exclude_from))
        or (rule.exclude_to and matches(edge.to, rule.exclude_to))
      if not excluded and rule.exclude_edges then
        for _, pair in ipairs(rule.exclude_edges) do
          if edge.from:match(pair.from) and edge.to:match(pair.to) then
            excluded = true
            break
          end
        end
      end
      if not excluded and matches(edge.from, rule.from) and matches(edge.to, rule.to) then
        add({ kind = 'forbidden_dependency', rule = rule.name, from = edge.from, to = edge.to })
      end
    end
    for _, facade in ipairs(facades) do
      local prefix = facade .. '.'
      if edge.to:sub(1, #prefix) == prefix then
        if edge.from ~= facade and edge.from:sub(1, #prefix) ~= prefix then
          add({
            kind = 'forbidden_dependency',
            rule = 'facade_private_boundary',
            from = edge.from,
            to = edge.to,
            facade = facade,
          })
          break
        end
      end
    end
    if known[edge.from] and known[edge.to] then
      edges[#edges + 1] = edge
      local from_rank, from_prefix = classify(policy, edge.from)
      local to_rank, to_prefix = classify(policy, edge.to)
      if from_rank and to_rank and from_rank < to_rank then
        add({ kind = 'layer_violation', from = edge.from, to = edge.to,
          from_prefix = from_prefix, to_prefix = to_prefix })
      end
    end
  end
  local seen_cycles = {}
  local function add_cycle(component, view)
    local signature = table.concat(component, ',')
    if seen_cycles[signature] then return end
    seen_cycles[signature] = true
    local exempt = #component > 0
    for _, id in ipairs(component) do
      if not matches(id, policy.cycle_exempt or {}) then exempt = false end
    end
    if not exempt then add({ kind = 'dependency_cycle', cycle = component, view = view }) end
  end
  for _, component in ipairs(cycles(graph.modules, edges)) do add_cycle(component) end
  for _, item in ipairs(projection_cycles(graph.modules, edges)) do
    add_cycle(item.component, item.view)
  end
  table.sort(violations, function(a, b)
    local left, right = a.from or a.module or a.cycle[1], b.from or b.module or b.cycle[1]
    if left ~= right then return left < right end
    return a.kind < b.kind
  end)
  local messages = {}
  for _, item in ipairs(violations) do
    if item.kind == 'dependency_cycle' then
      messages[#messages + 1] = item.kind .. ': ' .. table.concat(item.cycle, ' -> ')
    elseif item.kind == 'unclassified_module' then
      messages[#messages + 1] = item.kind .. ': ' .. item.module
    else
      messages[#messages + 1] = item.kind .. ': ' .. item.from .. ' -> ' .. item.to
    end
  end
  return { ok = #violations == 0, violations = violations,
    message = table.concat(messages, '\n') }
end

local function blank(text)
  return (text:gsub('[^\r\n]', ' '))
end

local function mask(source)
  local out, holes, index = {}, {}, 1
  while index <= #source do
    local char, next_char = source:sub(index, index), source:sub(index + 1, index + 1)
    local long = source:match('^%[(=*)%[', index)
    if char == '-' and next_char == '-' then
      local eqs = source:match('^%[(=*)%[', index + 2)
      local stop
      if eqs then
        local closer = ']' .. eqs .. ']'
        local found = source:find(closer, index + 4 + #eqs, true)
        stop = found and found + #closer - 1 or #source
      else
        local newline = source:find('\n', index, true)
        stop = newline and newline - 1 or #source
      end
      out[#out + 1] = blank(source:sub(index, stop))
      index = stop + 1
    elseif long then
      local closer = ']' .. long .. ']'
      local found = source:find(closer, index + 2 + #long, true)
      local stop = found and found + #closer - 1 or #source
      out[#out + 1] = source:sub(index, stop)
      holes[#holes + 1] = { index + 2 + #long, stop - #closer }
      index = stop + 1
    elseif char == '"' or char == "'" then
      local cursor = index + 1
      while cursor <= #source do
        local current = source:sub(cursor, cursor)
        if current == '\\' then cursor = cursor + 2
        elseif current == char then break
        else cursor = cursor + 1 end
      end
      local stop = math.min(cursor, #source)
      out[#out + 1] = source:sub(index, stop)
      holes[#holes + 1] = { index + 1, stop - 1 }
      index = stop + 1
    else
      out[#out + 1] = char
      index = index + 1
    end
  end
  return table.concat(out), holes
end

local function in_hole(holes, position)
  for _, hole in ipairs(holes) do
    if position >= hole[1] and position <= hole[2] then return true end
  end
  return false
end

-- 「只剩代码」的源码视图：注释与字符串字面量的内容都抹成空格，保留换行与两侧引号，
-- 长度不变，因此行号仍对得上源码。门禁测试按调用点数源码时用它把注释与文案排除在外，
-- 词法切分复用上面的 mask，不另写一份。
function M.code_only(source)
  local text, holes = mask(source)
  local out, cursor = {}, 1
  for _, hole in ipairs(holes) do
    if hole[2] >= hole[1] then
      out[#out + 1] = text:sub(cursor, hole[1] - 1)
      out[#out + 1] = blank(text:sub(hole[1], hole[2]))
      cursor = hole[2] + 1
    end
  end
  out[#out + 1] = text:sub(cursor)
  return table.concat(out)
end

function M.require_literals(source)
  local text, holes = mask(source)
  local items, line, line_at, from = {}, 1, 1, 1
  local function line_of_pos(pos)
    while line_at < pos do
      local nl = text:find('\n', line_at, true)
      if not nl or nl >= pos then
        line_at = pos
        break
      end
      line = line + 1
      line_at = nl + 1
    end
    return line
  end
  while true do
    local first, last = text:find('require', from, true)
    if not first then break end
    from = last + 1
    local before = first > 1 and text:sub(first - 1, first - 1) or ''
    local previous_token = text:sub(1, first - 1):match('([%.:]+)%s*$')
    local after = text:sub(last + 1, last + 1)
    if not in_hole(holes, first)
      and previous_token ~= '.' and previous_token ~= ':'
      and not before:match('[%w_]') and not after:match('[%w_]') then
      local cursor = last + 1
      while text:sub(cursor, cursor):match('%s') do cursor = cursor + 1 end
      local prefix = text:sub(1, first - 1)
      if prefix:match('%f[%w_]pcall%s*%(%s*$') and text:sub(cursor, cursor) == ',' then
        cursor = cursor + 1
        while text:sub(cursor, cursor):match('%s') do cursor = cursor + 1 end
      end
      if text:sub(cursor, cursor) == '(' then
        cursor = cursor + 1
        while text:sub(cursor, cursor):match('%s') do cursor = cursor + 1 end
      end
      local quote = text:sub(cursor, cursor)
      local value
      if quote == '"' or quote == "'" then
        local stop = cursor + 1
        while stop <= #text do
          local char = text:sub(stop, stop)
          if char == '\\' then stop = stop + 2
          elseif char == quote then break
          else stop = stop + 1 end
        end
        -- 只把完整字符串字面量交给 Lua 解码，空环境且不拼接其他源码。
        local literal = text:sub(cursor, stop)
        local decode = load('return ' .. literal, '静态 require 字符串', 't', {})
        if decode then value = decode() end
      else
        local eqs = text:match('^%[(=*)%[', cursor)
        if eqs then
          local start = cursor + 2 + #eqs
          local stop = text:find(']' .. eqs .. ']', start, true)
          if stop then value = text:sub(start, stop - 1):gsub('^\r?\n', '') end
        end
      end
      if type(value) == 'string' then
        items[#items + 1] = { line = line_of_pos(first), value = value }
      end
    end
  end
  return items
end

function M.requires(source)
  local names, seen = {}, {}
  for _, item in ipairs(M.require_literals(source)) do
    local name = item.value:match('^[A-Za-z_][%w_.]*$')
    if name and not seen[name] then
      names[#names + 1], seen[name] = name, true
    end
  end
  table.sort(names)
  return names
end

local function collect(root, relative, files)
  local directory = root .. '/' .. relative
  for entry in lfs.dir(directory) do
    if entry ~= '.' and entry ~= '..' then
      local path = relative .. '/' .. entry
      local attr = lfs.attributes(root .. '/' .. path)
      if attr.mode == 'directory' then
        if entry ~= '_trigger' then collect(root, path, files) end
      elseif attr.mode == 'file' and entry:sub(-4) == '.lua' then
        files[#files + 1] = path
      end
    end
  end
end

function M.scan(root, policy)
  local files, guarded = {}, {}
  for _, source_root in ipairs(policy.roots) do collect(root, source_root, files) end
  for _, source_root in ipairs(policy.guarded_roots or {}) do collect(root, source_root, guarded) end
  local known = {}
  for _, path in ipairs(files) do known[path:sub(1, -5):gsub('/', '.')] = true end
  for _, path in ipairs(guarded) do files[#files + 1] = path end
  table.sort(files)
  local edges = {}
  for _, path in ipairs(files) do
    local id = path:sub(1, -5):gsub('/', '.')
    local handle, err = io.open(root .. '/' .. path, 'rb')
    if not handle then return nil, err end
    local source = handle:read('*a')
    handle:close()
    for _, to in ipairs(M.requires(source)) do edges[#edges + 1] = { from = id, to = to } end
  end
  return { modules = sorted_keys(known), edges = edges }
end

function M.levels_edn(policy)
  local groups = {}
  for _, group in ipairs(policy.levels) do
    local ids = {}
    for _, id in ipairs(group.ids or {}) do ids[#ids + 1] = id end
    for _, id in ipairs(group.modules or {}) do ids[#ids + 1] = id end
    groups[#groups + 1] = '[:' .. table.concat(ids, ' :') .. ']'
  end
  return ':levels [' .. table.concat(groups, ' ') .. ']'
end

-- 声明了却在源码中找不到的模块或命名空间：删模块后漏改声明时由测试拦下。
function M.stale(policy, graph)
  local present = {}
  for _, id in ipairs(graph.modules) do
    local prefix
    for part in id:gmatch('[^.]+') do
      prefix = prefix and prefix .. '.' .. part or part
      present[prefix] = true
    end
  end
  local out = {}
  for _, group in ipairs(policy.levels) do
    for _, id in ipairs(group.ids or {}) do
      if not present[id] then out[#out + 1] = id end
    end
    for _, id in ipairs(group.modules or {}) do
      if not present[id] then out[#out + 1] = id end
    end
  end
  table.sort(out)
  return out
end

return M
