-- 术语防回退守卫（#472）：拦截已清理的 GLOSSARY.md _Avoid_ 禁用词回流到三端自写代码。
-- 扫描范围：client/、common/、server/ 下的 .lua（排除 packages/、_trigger/、data/），
-- 与 tools/naming_guard.lua 共挂 `lua tools/cli.lua naming --check`。
-- 仅拦截高置信、无歧义的已清理禁用词，天然放行 CODING_STANDARDS.md 四类豁免：
--   1. 具体地名专名配置 ID（forestIsland / beachIsland / reefIsland / volcanoIsland）；
--   2. 策划原始编号物品键（itemNNN）；
--   3. 英文代码标识符中的小写 boss、颜色常量（TEXT_GOLD / hud_gold）、物种名（goldfish）、
--      通用目录（build_item_catalog / GameCfg.Shop.Catalog）、reeling、CarryMount / FishCatch / Jackpot；
--   4. */packages/、_trigger/、data/ 与引擎/外部契约。
local lfs = require("lfs")

local M = {}

local ROOTS = { "client", "common", "server" }
local SKIP_DIR_NAMES = { packages = true, _trigger = true, data = true }

local RULES = {
  -- 英文禁用词（标识符 / 字段 / 字面量）
  { id = "party_lower", pattern = "%f[%w_%-]party%f[^%w_]", suggestion = "squad", why = "术语对齐：Squad / 小队" },
  { id = "party_snake", pattern = "%f[%w_]party_[%w_]+%f[^%w_]", suggestion = "squad_*", why = "术语对齐：Squad / 小队" },
  { id = "party_camel", pattern = "%f[%w_]party[A-Z][%w_]*%f[^%w_]", suggestion = "squad*", why = "术语对齐：Squad / 小队" },
  { id = "party_pascal", pattern = "%f[%w_]Party[%w_]*%f[^%w_]", suggestion = "Squad*", why = "术语对齐：Squad / 小队" },
  { id = "hotbar", pattern = "[Hh][Oo][Tt][Bb][Aa][Rr]", suggestion = "item_bar / ItemBar", why = "术语对齐：Item bar / 道具栏" },
  { id = "min_shop_level", pattern = "%f[%w_][Mm]inShopLevel%f[^%w_]", suggestion = "MinStandLevel / minStandLevel", why = "术语对齐：Stand level / 摊位等级" },
  { id = "min_shop_level_snake", pattern = "%f[%w_]min_shop_level%f[^%w_]", suggestion = "min_stand_level", why = "术语对齐：Stand level / 摊位等级" },
  { id = "fish_coin", pattern = "%f[%w_][Ff]ishCoin%f[^%w_]", suggestion = "coin / Coin", why = "术语对齐：Coin / 金币" },
  { id = "fish_coin_snake", pattern = "%f[%w_]fish_coin%f[^%w_]", suggestion = "coin", why = "术语对齐：Coin / 金币" },
  { id = "reel_in", pattern = "%f[%w_]ReelIn[%w_]*%f[^%w_]", suggestion = "Reel / ReelAction / ReelState / CloseReel", why = "术语对齐：Reel / 收线" },
  { id = "close_reel_in", pattern = "%f[%w_]CloseReelIn%f[^%w_]", suggestion = "CloseReel", why = "术语对齐：Reel / 收线" },
  { id = "reel_in_snake", pattern = "%f[%w_]reel_in%f[^%w_]", suggestion = "reel", why = "术语对齐：Reel / 收线" },
  { id = "safe_point", pattern = "%f[%w_][Ss]afePoint%f[^%w_]", suggestion = "SafeSpot / safeSpot", why = "术语对齐：Safe spot / 安全落点" },
  { id = "safe_point_snake", pattern = "safe_point", suggestion = "safe_spot", why = "术语对齐：Safe spot / 安全落点" },
  { id = "dying", pattern = "%f[%w_]dying%f[^%w_]", suggestion = "downed", why = "术语对齐：Downed / 濒死" },
  { id = "dying_remaining", pattern = "%f[%w_]dyingRemaining%f[^%w_]", suggestion = "downedRemaining", why = "术语对齐：Downed / 濒死" },
  { id = "dying_remaining_snake", pattern = "%f[%w_]dying_remaining%f[^%w_]", suggestion = "downed_remaining", why = "术语对齐：Downed / 濒死" },
  { id = "grade_dot", pattern = "%.Grade%f[^%w_]", suggestion = ".Tier", why = "术语对齐：Tier / 品级" },
  { id = "grade_assign", pattern = "%f[%w_]Grade%s*=%s*[^=]", suggestion = "Tier =", why = "术语对齐：Tier / 品级" },
  { id = "extra_collection", pattern = "extra%.collection%f[^%w_]", suggestion = "extra.compendium", why = "术语对齐：Compendium / 图鉴" },
  { id = "catalog_spec", pattern = "%f[%w_]catalog_spec%f[^%w_]", suggestion = "compendium_spec", why = "术语对齐：Compendium / 图鉴" },
  { id = "bag_key", pattern = "%f[%w_]bag_key%f[^%w_]", suggestion = "bucket_key / backpack", why = "术语对齐：Backpack / 背包" },
  { id = "draft_bag", pattern = "%f[%w_]draft_bag%f[^%w_]", suggestion = "draft_bucket / backpack", why = "术语对齐：Backpack / 背包" },
  { id = "loot_box", pattern = "%f[%w_][Ll]ootBox%f[^%w_]", suggestion = "blindbox / Blindbox", why = "术语对齐：Map blindbox / 地图盲盒" },
  { id = "loot_box_snake", pattern = "%f[%w_]loot_box%f[^%w_]", suggestion = "blindbox", why = "术语对齐：Map blindbox / 地图盲盒" },
  { id = "slot_machine", pattern = "%f[%w_][Ss]lotMachine%f[^%w_]", suggestion = "lottery / Lottery", why = "术语对齐：Lottery / 抽奖机" },
  { id = "slot_machine_snake", pattern = "%f[%w_]slot_machine%f[^%w_]", suggestion = "lottery", why = "术语对齐：Lottery / 抽奖机" },
  { id = "fishing_pole", pattern = "%f[%w_][Ff]ishingPole%f[^%w_]", suggestion = "rod / Rod", why = "术语对齐：Rod / 鱼竿" },
  { id = "fishing_pole_snake", pattern = "%f[%w_]fishing_pole%f[^%w_]", suggestion = "rod", why = "术语对齐：Rod / 鱼竿" },
  { id = "fishing_minigame", pattern = "%f[%w_][Ff]ishingMinigame%f[^%w_]", suggestion = "reel / Reel", why = "术语对齐：Reel / 收线" },
  { id = "fishing_minigame_snake", pattern = "%f[%w_]fishing_minigame%f[^%w_]", suggestion = "reel", why = "术语对齐：Reel / 收线" },
  { id = "weapon_skin", pattern = "%f[%w_][Ww]eaponSkin%f[^%w_]", suggestion = "weapon / Weapon", why = "术语对齐：Weapon / 武器" },
  { id = "weapon_skin_snake", pattern = "%f[%w_]weapon_skin%f[^%w_]", suggestion = "weapon", why = "术语对齐：Weapon / 武器" },
  { id = "worm_point", pattern = "%f[%w_][Ww]ormPoint%f[^%w_]", suggestion = "baitDig / BaitDig", why = "术语对齐：Bait dig / 挖饵点" },
  { id = "worm_point_snake", pattern = "%f[%w_]worm_point%f[^%w_]", suggestion = "bait_dig", why = "术语对齐：Bait dig / 挖饵点" },
  { id = "shop_level", pattern = "%f[%w_][Ss]hopLevel%f[^%w_]", suggestion = "standLevel / StandLevel", why = "术语对齐：Stand level / 摊位等级" },
  { id = "shop_level_snake", pattern = "%f[%w_]shop_level%f[^%w_]", suggestion = "stand_level", why = "术语对齐：Stand level / 摊位等级" },
  -- 中文禁用词（文案 / 注释）
  { id = "zh_hotbar", plain = "快捷栏", suggestion = "道具栏", why = "术语对齐：Item bar / 道具栏" },
  { id = "zh_lift", plain = "顶鱼", suggestion = "举鱼", why = "术语对齐：Lift / 举鱼" },
  { id = "zh_rod", plain = "钓竿", suggestion = "鱼竿", why = "术语对齐：Rod / 鱼竿" },
  { id = "zh_stand_level", plain = "商店等级", suggestion = "摊位等级", why = "术语对齐：Stand level / 摊位等级" },
  { id = "zh_coin", plain = "鱼币", suggestion = "金币", why = "术语对齐：Coin / 金币" },
  { id = "zh_squad", plain = "队伍", suggestion = "小队", why = "术语对齐：Squad / 小队" },
  { id = "zh_bite", plain = "咬钩", suggestion = "上钩", why = "术语对齐：Hooked / 上钩" },
  { id = "zh_reel_pull", plain = "拉线", suggestion = "收线", why = "术语对齐：Reel / 收线" },
  { id = "zh_slot_machine", plain = "老虎机", suggestion = "抽奖机", why = "术语对齐：Lottery / 抽奖机" },
  { id = "zh_laba", plain = "拉霸", suggestion = "抽奖机", why = "术语对齐：Lottery / 抽奖机" },
  { id = "zh_hitchhike", plain = "蹭车", suggestion = "蹭船", why = "术语对齐：Hitchhike / 蹭船" },
  { id = "zh_compendium", plain = "图册", suggestion = "图鉴", why = "术语对齐：Compendium / 图鉴" },
  { id = "zh_stand_keeper", plain = "鱼塘老板", suggestion = "摊主", why = "术语对齐：Stand keeper / 摊主" },
  { id = "zh_bait_dig", plain = "蚯蚓点", suggestion = "挖饵点", why = "术语对齐：Bait dig / 挖饵点" },
  { id = "zh_boss_bait_sp", plain = "BOSS 专用鱼饵", suggestion = "首领鱼饵", why = "术语对齐：Boss bait / 首领鱼饵" },
  { id = "zh_boss_bait", plain = "BOSS专用鱼饵", suggestion = "首领鱼饵", why = "术语对齐：Boss bait / 首领鱼饵" },
  { id = "zh_water_zone_ring", plain = "水圈", suggestion = "逻辑水域", why = "术语对齐：Water zone / 逻辑水域" },
  { id = "zh_water_zone_circle", plain = "圆圈水域", suggestion = "逻辑水域", why = "术语对齐：Water zone / 逻辑水域" },
  { id = "zh_water_zone_marker", plain = "水域标记", suggestion = "逻辑水域", why = "术语对齐：Water zone / 逻辑水域" },
  { id = "zh_water_body_judge", plain = "判定水面", suggestion = "视觉水体", why = "术语对齐：Water body / 视觉水体" },
}

M.RULES = RULES

local function normalize(path)
  return (tostring(path):gsub("\\", "/"))
end

function M.in_scope(path)
  local normalized = normalize(path)
  local root = normalized:match("^([^/]+)/")
  local in_root = false
  for _, candidate in ipairs(ROOTS) do
    if root == candidate then
      in_root = true
      break
    end
  end
  if not in_root or not normalized:match("%.lua$") then return false end
  for segment in normalized:gmatch("[^/]+") do
    if SKIP_DIR_NAMES[segment] then return false end
  end
  return true
end

local function slurp(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local body = f:read("a")
  f:close()
  return body
end

local function is_dir(path)
  return lfs.attributes(path, "mode") == "directory"
end

local function walk(path, rel, out)
  for entry in lfs.dir(path) do
    if entry ~= "." and entry ~= ".." then
      local full = path .. "/" .. entry
      local sub = rel == "" and entry or (rel .. "/" .. entry)
      local mode = lfs.attributes(full, "mode")
      if mode == "directory" then
        if not SKIP_DIR_NAMES[entry] then walk(full, sub, out) end
      elseif mode == "file" and entry:match("%.lua$") then
        out[#out + 1] = { full = full, rel = sub }
      end
    end
  end
end

-- 单文件扫描；非受管路径（packages/_trigger/data 或三端外）直接放行返回空表。
function M.scan_source(rel, src)
  rel = normalize(rel)
  if not M.in_scope(rel) then return {} end
  local bad = {}
  local line_no = 0
  for line in (tostring(src or "") .. "\n"):gmatch("([^\n]*)\n") do
    line_no = line_no + 1
    for _, rule in ipairs(RULES) do
      local matched
      if rule.plain then
        if line:find(rule.plain, 1, true) then matched = rule.plain end
      else
        local s, e = line:find(rule.pattern)
        if s then matched = line:sub(s, e) end
      end
      if matched then
        bad[#bad + 1] = {
          where = rel .. ":" .. line_no,
          rule = rule.id,
          literal = matched,
          new_name = rule.suggestion,
          why = rule.why,
        }
      end
    end
  end
  return bad
end

-- 全仓扫描：client/、common/、server/，排除 packages/、_trigger/、data/。
function M.scan(root)
  root = normalize(root)
  local files = {}
  for _, top in ipairs(ROOTS) do
    local dir = root .. "/" .. top
    if is_dir(dir) then walk(dir, top, files) end
  end
  table.sort(files, function(a, b) return a.rel < b.rel end)
  if #files == 0 then
    return nil, "没有扫到任何业务文件（client/common/server 都不存在？目标根：" .. root .. "）"
  end
  local bad = {}
  for _, file in ipairs(files) do
    local src = slurp(file.full)
    if src then
      for _, item in ipairs(M.scan_source(file.rel, src)) do
        bad[#bad + 1] = item
      end
    end
  end
  return bad
end

return M
