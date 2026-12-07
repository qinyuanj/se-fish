-- UI 契约与几何守卫（静态源码红线 + 多分辨率运行期全态节点树巡检）：
-- 锁定根因修复永不回潮：
--   1. 静态红线：禁全屏 EUIButton 透明收起层、禁空贴图、禁 Color(0,0,0,0)/(0,0,0,1)、
--      禁 EUITextLabel 写 .Color/.FontType、禁非法类名 EUIFrame、禁任意非空 ButtonText（含变量传参）、
--      禁臆造/废弃/爆裂资产 ID 回流、全量官方 UI 贴图必须登记在 Tokens.ASSET_META（本机含预设文档时交叉实证）；
--   2. 运行期全态巡检（1920x1080 与 1920x886）：
--      - 预置旧画布（ScreenMain/ScreenShop/DialogNoticeConfirm/ScreenMsg）启动必隐藏且不销毁；
--      - 零未声明全屏暗色遮挡（大面积节点只许 EUILayout 或 14588 且 0 < Opacity <= 0.72）；
--      - 同层可见文本 AABB 零重叠、零越界；
--      - 所有可见文本字号为 4 的倍数、使用圆体、强制 TouchEnabled=false & SwallowTouchEnabled=false；
--      - 所有可见按钮 ButtonText == ""，带子标签的按钮强制满足安全呼吸内边距与字号不超净高；
--      - 所有带 StretchArea 的可见节点满足 top+bottom < h 且 left+right < w（零九宫格折叠爆裂）；
--      - 所有非 free_aspect 且无 StretchArea 的节点长宽比相对原图偏差 <= 1.65x（防拉伸压扁）；
--      - 切弹窗与重连 reset_session 后零残留节点。

local fs = require("tests.support.fs_fixture")
local Spoke = require("common.packages.spoke.api")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local Tokens = require("client.ui.tokens")
local Eui = require("tests.support.eui_double")

local MainHudVitalsView = require("client.views.main_hud_vitals")
local MainHudEquipPopups = require("client.views.main_hud_equip_popups")
local MainHudItemBarView = require("client.views.main_hud_item_bar")
local MainHudActionButtonsView = require("client.views.main_hud_action_buttons")
local AttackView = require("client.views.attack")
local GuideView = require("client.views.guide")
local MessageView = require("client.views.message")
local HudMenuView = require("client.views.hud_menu")
local UnifiedMenuView = require("client.views.unified_menu")
local LootFeedView = require("client.views.loot_feed")
local SquadView = require("client.views.squad")
local GroundLootView = require("client.views.ground_loot")
local GrillView = require("client.views.grill")
local CompendiumView = require("client.views.compendium")
local ShopView = require("client.views.shop")
local BlindboxView = require("client.views.blindbox")
local PlatformShopView = require("client.views.platform_shop")
local LotteryView = require("client.views.lottery")
local GMView = require("client.views.gm")
local StoryView = require("client.views.story")
local FishermanView = require("client.views.fisherman")
local SurvivalOverlayView = require("client.views.survival_overlay")
local ReelOverlayView = require("client.views.reel_overlay")

local function list_lua_files(dir)
  local out = {}
  local lfs = require("lfs")
  local function walk(cur)
    for name in lfs.dir(cur) do
      if name ~= "." and name ~= ".." then
        local full = cur .. "/" .. name
        local mode = lfs.attributes(full, "mode")
        if mode == "directory" then
          walk(full)
        elseif name:match("%.lua$") then
          out[#out + 1] = full
        end
      end
    end
  end
  walk(dir)
  table.sort(out)
  return out
end

local function strip_comments(line)
  return (line:gsub("%-%-.*$", ""))
end

local FORBIDDEN_IMAGE_IDS = {
  ["11081"] = "素面 11081 圆角矩形",
  ["11082"] = "素面 11082 空心圆角框",
  ["11140"] = "低质感重边胶囊 11140（已由 15009 羽化渐变条替代）",
  ["31008"] = "竖版弹窗卡片 31008（已由 11017 深海玻璃板替代）",
  ["15922"] = "高圆角九宫格卡片 15922（矮行易折叠爆裂）",
  ["15925"] = "高圆角九宫格卡片 15925（矮行易折叠爆裂）",
  ["15930"] = "高圆角九宫格卡片 15930（矮行易折叠爆裂）",
  ["15931"] = "高圆角九宫格卡片 15931（矮行易折叠爆裂）",
  ["15376"] = "废弃装饰框 15376",
  ["16345"] = "废弃标签底框 16345",
  ["16346"] = "废弃标签底框 16346",
  ["10072"] = "臆造不存在的按钮 ID 10072",
  ["10088"] = "臆造不存在的按钮 ID 10088",
  ["10089"] = "臆造不存在的按钮 ID 10089",
  ["10090"] = "臆造不存在的按钮 ID 10090",
  ["10091"] = "臆造不存在的按钮 ID 10091",
  ["10092"] = "臆造不存在的按钮 ID 10092",
  ["10093"] = "臆造不存在的按钮 ID 10093",
  ["10094"] = "臆造不存在的按钮 ID 10094",
  ["10095"] = "臆造不存在的按钮 ID 10095",
  ["10096"] = "臆造不存在的按钮 ID 10096",
  ["10097"] = "臆造不存在的按钮 ID 10097",
}

local function load_official_preset_ids()
  local lfs = require("lfs")
  local candidates = {
    ".agents/skills/eggy-se-ui-dev/references/game/presets/eui_img_presets",
    ".dsh/skills/eggy-se-ui-dev/references/game/presets/eui_img_presets",
  }
  for _, dir in ipairs(candidates) do
    local attr = lfs.attributes(dir)
    if attr and attr.mode == "directory" then
      local ids = {}
      local count = 0
      for name in lfs.dir(dir) do
        if name:match("%.md$") then
          local content = fs.slurp(dir .. "/" .. name)
          if content then
            for id in content:gmatch("`(%d%d%d%d%d+)`") do
              if not ids[id] then
                ids[id] = true
                count = count + 1
              end
            end
          end
        end
      end
      if count > 0 then
        return ids, dir
      end
    end
  end
  return nil, nil
end

local function scan_static_violations(dirs, extra_files)
  local violations = {}
  local files = {}
  for _, dir in ipairs(dirs) do
    for _, path in ipairs(list_lua_files(dir)) do
      files[#files + 1] = path
    end
  end
  for _, path in ipairs(extra_files or {}) do
    files[#files + 1] = path
  end

  local official_ids = load_official_preset_ids()

  for _, path in ipairs(files) do
    local body = assert(fs.slurp(path), "读不到 " .. path)
    local is_client_ui_file = path:sub(1, 7) == "client/"
    local line_no = 0
    for raw in (body .. "\n"):gmatch("(.-)\n") do
      line_no = line_no + 1
      local code = strip_comments(raw)
      if code:find('"EUIFrame"', 1, true) or code:find("'EUIFrame'", 1, true) then
        violations[#violations + 1] = string.format("%s:%d 使用了非法类名 EUIFrame", path, line_no)
      end
      if code:find('NormalImage%s*=%s*""') or code:find('PressImage%s*=%s*""')
          or code:find('DisableImage%s*=%s*""') or code:find('Image%s*=%s*""') then
        violations[#violations + 1] = string.format("%s:%d 写了空贴图路径（会导致白块或黑块）", path, line_no)
      end
      if code:find("Color%.New%s*%(%s*0%s*,%s*0%s*,%s*0%s*,%s*[01]%s*%)")
          or code:find("{%s*0%s*,%s*0%s*,%s*0%s*,%s*[01]%s*}") then
        violations[#violations + 1] = string.format("%s:%d 使用了危险黑底色 (0,0,0,0/1)", path, line_no)
      end
      if code:find("%.FontType%s*=") or code:find("FontType%s*=") then
        violations[#violations + 1] = string.format("%s:%d 错写 FontType（引擎属性应为 Font）", path, line_no)
      end
      local bt_expr = code:match("ButtonText%s*=%s*([^,%}%s]+)")
      if bt_expr ~= nil and bt_expr ~= '""' and bt_expr ~= "''" then
        violations[#violations + 1] = string.format("%s:%d 写了非空 ButtonText=%s（会导致双字重影）", path, line_no, bt_expr)
      end
      if code:find("ASSET%.ROUND_RECT") then
        violations[#violations + 1] = string.format("%s:%d 禁止使用废弃 ASSET.ROUND_RECT", path, line_no)
      end
      for id in code:gmatch("official://image/(%d+)") do
        local reason = FORBIDDEN_IMAGE_IDS[id]
        if reason then
          violations[#violations + 1] = string.format("%s:%d 禁止使用 %s（official://image/%s）", path, line_no, reason, id)
        elseif is_client_ui_file then
          local uri = "official://image/" .. id
          if Tokens.ASSET_META[uri] == nil then
            violations[#violations + 1] = string.format("%s:%d 未在 Tokens.ASSET_META 登记的 UI 贴图 %s", path, line_no, uri)
          end
          if official_ids ~= nil and not official_ids[id] then
            violations[#violations + 1] = string.format("%s:%d 贴图 %s 不存在于官方 eui_img_presets 表中", path, line_no, uri)
          end
        end
      end
    end
  end

  if official_ids ~= nil then
    for uri in pairs(Tokens.ASSET_META) do
      local id = uri:match("^official://image/(%d+)$")
      if id == nil or not official_ids[id] then
        violations[#violations + 1] = string.format("Tokens.ASSET_META 包含官方预设表不存在的贴图 %s", tostring(uri))
      end
    end
  end

  return violations
end

local function make_env(width, height)
  local store, writer = ClientStore.new()
  local root = Eui.node({ Name = "UIRoot", Size = { x = width, y = height } })
  -- 预置旧画布节点（模拟编辑器导出树）
  for _, legacy_name in ipairs(Tokens.LEGACY_PRESET_SCREENS) do
    local legacy = Eui.node({ Name = legacy_name, Parent = root, Visible = true, Size = { x = width, y = height } })
    Eui.node({ Name = legacy_name .. "_LegacyBg", Parent = legacy, Kind = "EUIImage", Visible = true, Size = { x = width, y = height } })
  end

  local backpack_open = Spoke.State.new("Guard.backpack_open", false)
  local open_popup = Spoke.State.new("Guard.open_popup", nil)
  local drop_resolvers = {}
  local hud_bridge = {
    backpack_open = backpack_open,
    open_popup = open_popup,
    drop_resolvers = drop_resolvers,
    menu_panel_bounds = nil,
  }
  local services = {
    open_modal = function(id, payload) writer:open_modal(id, payload) end,
    close_modal = function(id) writer:close_modal(id) end,
    set_menu_tab = function(tab) writer:set_menu_tab(tab) end,
    clear_red_dot = function(key) writer:clear_red_dot(key) end,
    set_overlay = function(id, active) writer:set_overlay(id, active) end,
    request_compendium = function() end,
    request_records = function() end,
    request_blindbox_state = function() end,
    open_platform_shop = function() writer:open_modal("platform"); return true end,
    send_platform = function() end,
    send_lottery = function() end,
    send_blindbox = function() end,
    send_gm = function() end,
    send_shop = function() end,
    send_story = function() end,
    send_survival = function() end,
    send_reel = function() end,
    send_close = function() end,
    send_grill = function() end,
    send_squad = function() end,
    send_interact = function() end,
    send_weapon = function() end,
    notify = function(text) writer:show_notice(text) end,
    get_device_resolution = function() return { x = width, y = height } end,
  }

  local view = RootView.mount(root, store, {
    ui_coord = { hud_bridge = hud_bridge, grill_shared = GrillView.new_shared() },
    create_node = function(kind, props)
      props = props or {}
      local node = Eui.node({
        Kind = kind,
        Name = props.Name,
        Parent = props.Parent,
        Visible = props.Visible,
        Text = props.Text,
        Position = props.Position,
        Size = props.Size,
        Opacity = props.Opacity,
        LocalZOrder = props.LocalZOrder,
        TouchEnabled = props.TouchEnabled ~= nil and props.TouchEnabled or (kind == "EUIButton"),
        SwallowTouchEnabled = props.SwallowTouchEnabled,
      })
      for k, v in pairs(props) do
        if k ~= "Parent" and k ~= "Name" and k ~= "Visible" and k ~= "Position" and k ~= "Size"
            and k ~= "Opacity" and k ~= "LocalZOrder" and k ~= "TouchEnabled" and k ~= "SwallowTouchEnabled" then
          node[k] = v
        end
      end
      return node
    end,
    services = services,
    hud = {
      MainHudVitalsView.spec(),
      MainHudEquipPopups.spec({ open_popup = open_popup, backpack_open = backpack_open }),
      MainHudItemBarView.spec({
        backpack_open = backpack_open,
        resolve_drop_target = function(pos) return drop_resolvers.backpack and drop_resolvers.backpack(pos) or nil end,
        on_drop_resolver = function(fn) drop_resolvers.item_bar = fn end,
      }),
      MainHudActionButtonsView.spec({ backpack_open = backpack_open }),
      AttackView.spec({ backpack_open = backpack_open }),
      GuideView.spec(),
      LootFeedView.spec(),
      MessageView.spec(),
      HudMenuView.spec(),
      GMView.hud_spec({ debug_enabled = true }),
      SquadView.hud_spec(),
      GroundLootView.aim_toggle_spec(),
      GrillView.spec(),
    },
    modals = {
      menu = UnifiedMenuView.modal_spec({ debug_enabled = true }),
      compendium = CompendiumView.modal_spec(),
      shop = ShopView.modal_spec(),
      shop_keeper = ShopView.keeper_dialogue_spec(),
      blindbox = BlindboxView.modal_spec(),
      platform = PlatformShopView.modal_spec(),
      lottery = LotteryView.modal_spec(),
      gm = GMView.modal_spec(),
      story = StoryView.modal_spec(),
      fisherman = FishermanView.modal_spec(),
      confirm = FishermanView.confirm_modal_spec(),
    },
    overlays = {
      survival = SurvivalOverlayView.spec(),
      reel = ReelOverlayView.spec(),
      aim_pickup = GroundLootView.aim_spec({ on_pick = function() end }),
    },
  })

  return {
    root = root,
    store = store,
    writer = writer,
    view = view,
    backpack_open = backpack_open,
    open_popup = open_popup,
    width = width,
    height = height,
  }
end

local function collect_visible(root, width, height)
  local list = {}
  local function walk(node, origin_x, origin_y, top_z)
    if node.Destroyed == true or node.Visible == false then
      return
    end
    local pos = node.Position or { x = 0, y = 0 }
    local size = node.Size or { x = 0, y = 0 }
    local cx = origin_x + (pos.x or 0)
    local cy = origin_y + (pos.y or 0)
    local w = size.x or 0
    local h = size.y or 0
    local l, r, b, t = cx - w / 2, cx + w / 2, cy - h / 2, cy + h / 2
    local z = top_z ~= nil and top_z or (node.LocalZOrder or 0)
    list[#list + 1] = {
      node = node,
      l = l, r = r, b = b, t = t, w = w, h = h,
      z = z,
      local_z = node.LocalZOrder or 0,
    }
    for _, ch in pairs(node.children or {}) do
      walk(ch, l, b, z)
    end
  end
  for _, ch in pairs(root.children or {}) do
    walk(ch, 0, 0, nil)
  end
  return list
end

local function rects_overlap(a, b)
  return a.l < b.r - 0.5 and a.r > b.l + 0.5 and a.b < b.t - 0.5 and a.t > b.b + 0.5
end

local function is_valid_yuanti(font)
  if font == nil then
    return false
  end
  local s = tostring(font)
  return s:find("YUANTI_BOLD", 1, true) ~= nil
    or s:find("YUANTI_REGULAR", 1, true) ~= nil
    or s:find("YuanTi", 1, true) ~= nil
end

local function audit_state(env, label)
  local items = collect_visible(env.root, env.width, env.height)
  local screen_area = env.width * env.height
  local blockers = {}
  local labels = {}

  for _, it in ipairs(items) do
    local n = it.node
    assert.is_true(it.w > 0 and it.h > 0, string.format("[%s] 节点 %s 尺寸非正 (%.1fx%.1f)", label, tostring(n.Name), it.w, it.h))
    -- 零未声明全屏暗色遮挡
    if (it.w * it.h) >= screen_area * 0.85 then
      if n.Kind == "EUILayout" then
        -- 合法透明纯容器捕获层
      elseif n.Kind == "EUIImage" then
        assert.equals(Tokens.ASSET.MODAL_MASK, n.Image,
          string.format("[%s] 全屏图片节点 %s 必须使用 14588 遮罩贴图", label, tostring(n.Name)))
        local op = n.Opacity
        assert.is_true(type(op) == "number" and op > 0 and op <= 0.72,
          string.format("[%s] 全屏遮罩 %s 的 Opacity=%s 不在 (0, 0.72]", label, tostring(n.Name), tostring(op)))
        blockers[#blockers + 1] = it
      else
        error(string.format("[%s] 禁止非 EUILayout/14588 全屏节点 %s (Kind=%s)", label, tostring(n.Name), tostring(n.Kind)))
      end
    else
      -- 非全屏节点不越界（允许 2px 舍入误差）
      assert.is_true(it.l >= -2 and it.r <= env.width + 2 and it.b >= -2 and it.t <= env.height + 2,
        string.format("[%s] 节点 %s 越界 (%.1f..%.1f, %.1f..%.1f) vs %dx%d",
          label, tostring(n.Name), it.l, it.r, it.b, it.t, env.width, env.height))
      if n.Kind == "EUIImage" and (n.TouchEnabled == true or (tonumber(n.Opacity) or 1) >= 0.85) then
        blockers[#blockers + 1] = it
      end
    end

    -- 九宫格折叠爆裂守卫（StretchArea 分量顺序: x=top, y=bottom, z=left, w=right）
    if (n.Kind == "EUIImage" or n.Kind == "EUIButton") and type(n.StretchArea) == "table" then
      local s = n.StretchArea
      local top, bottom, left, right = tonumber(s.x) or 0, tonumber(s.y) or 0, tonumber(s.z) or 0, tonumber(s.w) or 0
      assert.is_true(top >= 0 and bottom >= 0 and left >= 0 and right >= 0,
        string.format("[%s] 节点 %s 的 StretchArea 含负值", label, tostring(n.Name)))
      assert.is_true(top + bottom < it.h and left + right < it.w,
        string.format("[%s] 节点 %s 九宫格折叠爆裂: StretchArea=(%.1f,%.1f,%.1f,%.1f) vs %.1fx%.1f",
          label, tostring(n.Name), top, bottom, left, right, it.w, it.h))
    end

    -- 11089 实木物品格仅限 1:1 正方形格位
    if (n.Kind == "EUIImage" or n.Kind == "EUIButton")
        and (n.Image == Tokens.ASSET.SLOT_WOOD_BG or n.NormalImage == Tokens.ASSET.SLOT_WOOD_BG) then
      assert.is_true(math.max(it.w / it.h, it.h / it.w) <= 1.15,
        string.format("[%s] 11089 仅限正方形格位: %s (%.0fx%.0f)", label, tostring(n.Name), it.w, it.h))
    end

    -- 长宽比防拉伸变形守卫（非 free_aspect 且无九宫格的贴图，渲染比例不得偏离原图超 1.65x）
    if (n.Kind == "EUIImage" or n.Kind == "EUIButton") and n.StretchArea == nil then
      local img_uri = n.Kind == "EUIButton" and n.NormalImage or n.Image
      local meta = img_uri ~= nil and Tokens.ASSET_META[img_uri] or nil
      if meta ~= nil and not meta.free_aspect and meta.w > 0 and meta.h > 0 then
        local src_ratio = meta.w / meta.h
        local dst_ratio = it.w / it.h
        local distortion = math.max(dst_ratio / src_ratio, src_ratio / dst_ratio)
        assert.is_true(distortion <= 1.65,
          string.format("[%s] 节点 %s 无九宫格硬拉变形: %s 原图 %dx%d 渲染 %.0fx%.0f (失真 %.2fx)",
            label, tostring(n.Name), tostring(img_uri), meta.w, meta.h, it.w, it.h, distortion))
      end
    end

    if n.Kind == "EUIButton" then
      assert.is_true(n.ButtonText == nil or n.ButtonText == "",
        string.format("[%s] 按钮 %s 违规写入 ButtonText=%q", label, tostring(n.Name), tostring(n.ButtonText)))
      -- 带子标签的按钮必须满足安全呼吸内边距与字号不超净高
      for _, ch in pairs(n.children or {}) do
        if ch.Kind == "EUITextLabel" and ch.Destroyed ~= true and ch.Visible ~= false then
          local csize = ch.Size or { x = 0, y = 0 }
          local cw, ch_h = tonumber(csize.x) or 0, tonumber(csize.y) or 0
          local min_pad_x = it.w <= 64 and 8 or 16
          local min_pad_y = 8
          assert.is_true(it.w - cw >= min_pad_x - 0.5,
            string.format("[%s] 按钮 %s 子标签 %s 水平留白不足: 按钮宽=%.0f 标签宽=%.0f (需>=%d)",
              label, tostring(n.Name), tostring(ch.Name), it.w, cw, min_pad_x))
          assert.is_true(it.h - ch_h >= min_pad_y - 0.5,
            string.format("[%s] 按钮 %s 子标签 %s 垂直留白不足: 按钮高=%.0f 标签高=%.0f (需>=%d)",
              label, tostring(n.Name), tostring(ch.Name), it.h, ch_h, min_pad_y))
          local cfs = tonumber(ch.FontSize) or 0
          assert.is_true(cfs <= ch_h + 0.5,
            string.format("[%s] 按钮 %s 子标签 %s 字号 %d 超过标签净高 %.0f",
              label, tostring(n.Name), tostring(ch.Name), cfs, ch_h))
        end
      end
    elseif n.Kind == "EUITextLabel" then
      assert.is_false(n.TouchEnabled == true,
        string.format("[%s] 文本 %s 必须 TouchEnabled=false", label, tostring(n.Name)))
      assert.is_false(n.SwallowTouchEnabled == true,
        string.format("[%s] 文本 %s 必须 SwallowTouchEnabled=false", label, tostring(n.Name)))
      local fs_val = tonumber(n.FontSize) or 0
      assert.is_true(fs_val >= 16 and fs_val % 4 == 0,
        string.format("[%s] 文本 %s FontSize=%s 不符合 4px 栅格（>=16）", label, tostring(n.Name), tostring(n.FontSize)))
      assert.is_true(is_valid_yuanti(n.Font),
        string.format("[%s] 文本 %s 未使用内置圆体 Font=%s", label, tostring(n.Name), tostring(n.Font)))
      if type(n.Text) == "string" and n.Text ~= "" then
        labels[#labels + 1] = it
      end
    end
  end

  -- 过滤被更高层级不透明面板/全屏模态遮罩覆盖的底层文本，只校验同一可见层的文本零重叠
  local active_labels = {}
  for _, lbl in ipairs(labels) do
    local occluded = false
    for _, blk in ipairs(blockers) do
      if blk.z > lbl.z and rects_overlap(lbl, blk) then
        occluded = true
        break
      end
    end
    if not occluded then
      active_labels[#active_labels + 1] = lbl
    end
  end

  for i = 1, #active_labels do
    for j = i + 1, #active_labels do
      local a, b = active_labels[i], active_labels[j]
      if rects_overlap(a, b) then
        error(string.format(
          "[%s] 可见文本 AABB 重叠: %s(%q %.0f..%.0f,%.0f..%.0f z=%d) 与 %s(%q %.0f..%.0f,%.0f..%.0f z=%d)",
          label,
          tostring(a.node.Name), tostring(a.node.Text), a.l, a.r, a.b, a.t, a.z,
          tostring(b.node.Name), tostring(b.node.Text), b.l, b.r, b.b, b.t, b.z))
      end
    end
  end
end

describe("UI 契约与全态几何守卫", function()
  local oldVector, oldColor, oldVector4

  before_each(function()
    oldVector = rawget(_G, "Vector2")
    oldColor = rawget(_G, "Color")
    oldVector4 = rawget(_G, "Vector4")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
    _G.Vector4 = { New = function(l, t, r, b) return { x = l, y = t, z = r, w = b } end }
  end)

  after_each(function()
    _G.Vector2 = oldVector
    _G.Color = oldColor
    _G.Vector4 = oldVector4
  end)

  it("静态源码红线：全仓 client 与 GameCfg 无黑屏/双字/非法属性/臆造与废弃资产 ID", function()
    local view_files = list_lua_files("client/views")
    local has_file = {}
    for _, path in ipairs(view_files) do has_file[path] = true end
    assert.is_true(has_file["client/views/gm/drawer.lua"] == true, "list_lua_files 应递归覆盖 client/views/gm/drawer.lua")
    assert.is_true(has_file["client/views/gm/drawer_tabs.lua"] == true, "list_lua_files 应递归覆盖 client/views/gm/drawer_tabs.lua")
    local violations = scan_static_violations(
      { "client/ui", "client/views", "common/rules/game_cfg" },
      { "client/host/host_adapter.lua", "common/rules/game_cfg.lua" }
    )
    assert.same({}, violations)
    for k, v in pairs(Tokens.ANIM) do
      assert.is_true(type(v) == "number" and v >= 0.15 and v <= 0.25, "Tokens.ANIM." .. k .. " 越界")
    end
  end)

  it("预置旧画布在 RootView 启动时必须隐藏且不销毁", function()
    local env = make_env(1920, 1080)
    for _, legacy_name in ipairs(Tokens.LEGACY_PRESET_SCREENS) do
      local node = env.root:FindFirstChild(legacy_name, false)
      assert.is_not_nil(node, "缺少预置画布 " .. legacy_name)
      assert.is_false(node.Visible, "预置画布未隐藏 " .. legacy_name)
      assert.is_not_true(node.Destroyed, "不应销毁预置画布 " .. legacy_name)
    end
    env.view:dispose()
  end)

  for _, res in ipairs({ { 1920, 1080 }, { 1920, 886 } }) do
    local tag = res[1] .. "x" .. res[2]
    it("运行期全态巡检 @" .. tag .. "：零黑屏、零文字重叠、4px 圆体与触控安全", function()
      local env = make_env(res[1], res[2])
      local w = env.writer

      -- 准备真实业务数据（必须使用真实 itemId 与配置内物品 ID，使格位文案与堆叠角标真实渲染并接受零重叠守卫巡检）
      w:update_vitals({ health = 80, maxHealth = 100, hunger = 65, maxHunger = 100 })
      w:set_coin(1280)
      w:ingest_event("QuestState", { title = "初次下竿", desc = "去浅水区钓一条小鱼", progress = "0/1" })
      w:ingest_event("ItemBarState", {
        slotCount = 4,
        selectedSlot = 1,
        slots = {
          [1] = { itemId = "starterRod", count = 1 },
          [2] = { itemId = "item167", count = 3 },
          [3] = { itemId = "item144", count = 2 },
        },
        weapons = { item135 = 1, item137 = 1 },
        selectedWeapon = "item135",
        bait = { worm = 5 },
        selectedBait = "worm",
        held = { kind = "weapon", id = "item135" },
        backpackCount = 8,
        backpack = {
          [1] = { itemId = "item167", count = 4 },
          [2] = { itemId = "tilapia", count = 1 },
        },
      })
      w:show_notice("欢迎来到危险垂钓岛")
      w:ingest_event("LootResult", { ok = true, action = "Pickup", id = "g1", itemId = "bass", count = 2 })
      w:ingest_event("LootResult", {
        ok = true, action = "Drop", drop_id = "d1", item_id = "tilapia", count = 1, undo_sec = 5,
      })

      audit_state(env, tag .. ":MainHUD")

      -- 展开左侧开发试玩 GM 抽屉并巡检 4 个 Tab
      local gm_toggle = env.root:FindFirstChild("BtnGMDrawerToggle", true)
      assert.is_not_nil(gm_toggle)
      Eui.click(gm_toggle)
      for _, tab_name in ipairs({ "BtnGMTabAttr", "BtnGMTabItem", "BtnGMTabSave", "BtnGMTabFish" }) do
        local tab_btn = env.root:FindFirstChild(tab_name, true)
        assert.is_not_nil(tab_btn, "缺少 GM Tab 按钮 " .. tab_name)
        Eui.click(tab_btn)
        audit_state(env, tag .. ":GMDrawer:" .. tab_name)
      end
      local gm_collapse = env.root:FindFirstChild("BtnGMDrawerCollapse", true)
      assert.is_not_nil(gm_collapse)
      Eui.click(gm_collapse)

      -- 打开统一菜单并巡检 5 个页签（背包页选中堆叠物以巡检角标与右栏全套按钮）
      local menu_btn = env.root:FindFirstChild("BtnMenuEntry", true)
      assert.is_not_nil(menu_btn)
      Eui.click(menu_btn)
      assert.is_not_nil(env.root:FindFirstChild("PanelUnifiedMenu", true))
      local bag_slot1 = env.root:FindFirstChild("BackpackSlot1", true)
      assert.is_not_nil(bag_slot1)
      Eui.click(bag_slot1)
      for _, tab_id in ipairs({ "backpack", "compendium", "mall", "squad", "settings" }) do
        local tab_btn = env.root:FindFirstChild("BtnMenuTab_" .. tab_id, true)
        assert.is_not_nil(tab_btn, "缺少统一菜单页签 " .. tab_id)
        Eui.click(tab_btn)
        audit_state(env, tag .. ":UnifiedMenu:" .. tab_id)
      end
      w:close_modal("menu")

      -- 展开武器浮层（核心黑屏回归）
      env.open_popup:set("Weapon")
      w:step_clock(0.05)
      local popup_dismiss = env.root:FindFirstChild("PopupDismiss", true)
      assert.is_not_nil(popup_dismiss)
      assert.equals("EUILayout", popup_dismiss.Kind)
      audit_state(env, tag .. ":WeaponPopup")
      Eui.click(popup_dismiss)
      assert.is_nil(env.open_popup:now())

      -- 逐一打开全部互斥弹窗并验证零残留切换
      local modal_cases = {
        { id = "compendium", setup = function() w:ingest_event("CompendiumState", { unlocked = {}, total = 10 }) end },
        {
          id = "shop",
          setup = function()
            w:ingest_event("ItemBarState", {
              slotCount = 4,
              selectedSlot = 1,
              slots = {
                [1] = { itemId = "starterRod", count = 1 },
                [2] = { itemId = "item167", count = 3 },
                [3] = { itemId = "item144", count = 2 },
              },
              weapons = { item135 = 1, item137 = 1 },
              selectedWeapon = "item135",
              bait = { worm = 5 },
              selectedBait = "worm",
              held = { kind = "weapon", id = "item135" },
              backpackCount = 8,
              backpack = {
                [1] = { itemId = "item167", count = 4 },
                [2] = { itemId = "tilapia", count = 1 },
              },
              upgrade_level = 0,
              coin = 990,
            })
            w:ingest_event("ShopResult", {
              ok = true,
              number = 1,
              itemId = "item119",
              name = "科技假饵",
              price = 7,
              count = 1,
              coinAfter = 990,
            })
          end,
        },
        { id = "blindbox", setup = function() w:ingest_event("BlindboxState", { pity = 2, freeDraw = false }) end },
        { id = "platform", setup = function() end },
        { id = "lottery", setup = function() end },
        { id = "gm", setup = function() end },
        { id = "story", setup = function() w:ingest_event("StoryState", { lines = { "欢迎来到钓鱼岛！" } }) end },
        { id = "fisherman", setup = function() w:ingest_event("FishermanState", { npcId = "old_man", lines = { "今天鱼情不错。" } }) end },
        { id = "confirm", payload = { text = "确定花费 100 金币？", onConfirm = function() end } },
      }
      for _, mc in ipairs(modal_cases) do
        if mc.setup then mc.setup() end
        w:open_modal(mc.id, mc.payload)
        w:ingest_event("DamageNotice", { amount = 12, critical = false })
        audit_state(env, tag .. ":Modal:" .. mc.id)
      end
      w:close_modal()

      -- 覆盖蒙版：虚弱、倒地/死亡、收线、瞄准拾取
      w:ingest_event("SurvivalState", { phase = "alive", weakUntil = w.clock:now() + 60 })
      w:set_overlay("survival", true)
      audit_state(env, tag .. ":SurvivalWeak")
      w:ingest_event("SurvivalState", { phase = "downed", endsAt = w.clock:now() + 15 })
      audit_state(env, tag .. ":SurvivalDowned")
      w:set_overlay("survival", false)

      w:ingest_event("ReelState", { active = true, sessionId = 1, progress = 45, fishName = "巨型电鳗" })
      w:set_overlay("reel", true)
      audit_state(env, tag .. ":ReelOverlay")
      w:set_overlay("reel", false)

      w:set_overlay("aim_pickup", true)
      audit_state(env, tag .. ":AimPickup")
      w:set_overlay("aim_pickup", false)

      w:show_notice("guard_toast")
      local toast = env.root:FindFirstChild("MessageToast", true)
      assert.is_not_nil(toast)
      assert.is_true(toast.Visible)
      w:reset_session("guard")
      assert.is_false(toast.Visible)

      env.view:dispose()
    end)
  end
end)
