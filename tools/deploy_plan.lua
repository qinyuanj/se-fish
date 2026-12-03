-- 部署计划：仓库根白名单 → 本仓库拥有的子树清单。纯模块：不碰文件系统、不起子进程，
-- 目录清单由调用方注入（tools/deploy.lua 交给 tools/seam 枚举）。部署规则在这里回答
-- 一次，镜像与编辑器收尾只搬字节。
local M = {}

-- 官方强制的工作区根目录，即部署白名单；顺序即部署顺序。
-- 重置粒度是每个端下的一级子树；宿主端根下仓库没有的条目见 M.stale；
-- 白名单之外的内容（无论仓库根还是宿主目录）一律不碰。
M.REALMS = { "client", "common", "server" }

-- 出货集内仅允许纯 Lua 源码文件，防止文档、图片、备份或临时文件混入三端。
M.ALLOWED_EXTENSIONS = { [".lua"] = true }

-- 出货集显式清单：三端根下允许存在且镜像进宿主目录的全部一级条目（按名排序）。
-- 新增或删除三端根下文件/子目录时必须同步登记，否则 ship_manifest_guard_test 判红。
M.MANIFEST = {
  client = {
    { name = "game_ui.lua", dir = false },
    { name = "host_adapter.lua", dir = false },
    { name = "main.lua", dir = false },
    { name = "main_hud_layout.lua", dir = false },
    { name = "packages", dir = true },
    { name = "press_gesture.lua", dir = false },
    { name = "store", dir = true },
    { name = "test", dir = true },
    { name = "ui", dir = true },
    { name = "views", dir = true },
    { name = "weapon_aim.lua", dir = false },
  },
  common = {
    { name = "ai_target_policy.lua", dir = false },
    { name = "attr_model.lua", dir = false },
    { name = "blindbox_draw.lua", dir = false },
    { name = "body_scale.lua", dir = false },
    { name = "boss_phase.lua", dir = false },
    { name = "carry_mount.lua", dir = false },
    { name = "cfg", dir = true },
    { name = "content_validation.lua", dir = false },
    { name = "damage_notice.lua", dir = false },
    { name = "deep_copy.lua", dir = false },
    { name = "engine_read.lua", dir = false },
    { name = "engine_read_core.lua", dir = false },
    { name = "fish_catch.lua", dir = false },
    { name = "flight_path.lua", dir = false },
    { name = "game_cfg.lua", dir = false },
    { name = "gar_bite_notice.lua", dir = false },
    { name = "gm_framework.lua", dir = false },
    { name = "grill_curve.lua", dir = false },
    { name = "host_signal.lua", dir = false },
    { name = "inventory_stack.lua", dir = false },
    { name = "lottery_draw.lua", dir = false },
    { name = "lottery_eligibility.lua", dir = false },
    { name = "math_water_judge.lua", dir = false },
    { name = "npc_dialogue.lua", dir = false },
    { name = "number.lua", dir = false },
    { name = "packages", dir = true },
    { name = "protocol.lua", dir = false },
    { name = "quest_steps.lua", dir = false },
    { name = "rate_limit.lua", dir = false },
    { name = "re_util.lua", dir = false },
    { name = "records.lua", dir = false },
    { name = "reel_display.lua", dir = false },
    { name = "reel_progress.lua", dir = false },
    { name = "special_item.lua", dir = false },
    { name = "spoke_clock.lua", dir = false },
    { name = "store_handle.lua", dir = false },
    { name = "test", dir = true },
    { name = "vitals.lua", dir = false },
    { name = "zone_markers.lua", dir = false },
  },
  server = {
    { name = "_trigger", dir = true },
    { name = "ability_api.lua", dir = false },
    { name = "ability_behaviors", dir = true },
    { name = "data", dir = true },
    { name = "fish_ability.lua", dir = false },
    { name = "fish_behaviors", dir = true },
    { name = "fish_behaviors.lua", dir = false },
    { name = "gameplay", dir = true },
    { name = "host", dir = true },
    { name = "main.lua", dir = false },
    { name = "packages", dir = true },
    { name = "runtime", dir = true },
    { name = "server_runtime.lua", dir = false },
    { name = "swing_registry.lua", dir = false },
    { name = "test", dir = true },
  },
}

local function index_manifest(entries)
  local map = {}
  for _, item in ipairs(entries or {}) do
    map[item.name] = item.dir == true
  end
  return map
end

-- 审计三端一级条目是否与显式清单严格一致（不碰文件系统，由调用方注入 list_entries）。
-- 返回 { ok = bool, unregistered = {...}, missing = {...}, kind_mismatch = {...} }。
function M.audit_entries(list_entries, manifest, realms)
  local spec = manifest or M.MANIFEST
  local unregistered, missing, kind_mismatch = {}, {}, {}
  for _, realm in ipairs(realms or M.REALMS) do
    local expected = index_manifest(spec[realm])
    local seen = {}
    for _, child in ipairs(list_entries(realm) or {}) do
      local rel = realm .. "/" .. child.name
      seen[child.name] = true
      local expect_dir = expected[child.name]
      if expect_dir == nil then
        unregistered[#unregistered + 1] = rel
      elseif expect_dir ~= (child.dir == true) then
        kind_mismatch[#kind_mismatch + 1] = string.format(
          "%s (expected %s, got %s)",
          rel,
          expect_dir and "dir" or "file",
          child.dir and "dir" or "file"
        )
      end
    end
    for name in pairs(expected) do
      if not seen[name] then
        missing[#missing + 1] = realm .. "/" .. name
      end
    end
  end
  table.sort(unregistered)
  table.sort(missing)
  table.sort(kind_mismatch)
  return {
    ok = #unregistered == 0 and #missing == 0 and #kind_mismatch == 0,
    unregistered = unregistered,
    missing = missing,
    kind_mismatch = kind_mismatch,
  }
end

-- 审计三端内全部递归文件：必须落在已登记的一级条目下，且扩展名在白名单内。
-- list_files(realm) 返回相对 realm 的正斜杠路径列表（如 "views/hud.lua" 或 "main.lua"）。
function M.audit_files(list_files, manifest, realms, allowed_extensions)
  local spec = manifest or M.MANIFEST
  local exts = allowed_extensions or M.ALLOWED_EXTENSIONS
  local unregistered, forbidden_ext = {}, {}
  for _, realm in ipairs(realms or M.REALMS) do
    local expected = index_manifest(spec[realm])
    for _, sub in ipairs(list_files(realm) or {}) do
      local rel = realm .. "/" .. sub
      local head, rest = sub:match("^([^/]+)/(.*)$")
      local top = head or sub
      local expect_dir = expected[top]
      if expect_dir == nil then
        unregistered[#unregistered + 1] = rel
      elseif expect_dir and (not rest or rest == "") then
        unregistered[#unregistered + 1] = rel
      elseif (not expect_dir) and rest ~= nil then
        unregistered[#unregistered + 1] = rel
      end
      local ext = sub:match("(%.[^./]+)$") or ""
      if not exts[ext:lower()] then
        forbidden_ext[#forbidden_ext + 1] = rel
      end
    end
  end
  table.sort(unregistered)
  table.sort(forbidden_ext)
  return {
    ok = #unregistered == 0 and #forbidden_ext == 0,
    unregistered = unregistered,
    forbidden_ext = forbidden_ext,
  }
end

function M.format_audit(entry_res, file_res)
  local lines = {}
  if entry_res then
    if #entry_res.unregistered > 0 then
      lines[#lines + 1] = "三端未登记一级路径: " .. table.concat(entry_res.unregistered, ", ")
    end
    if #entry_res.missing > 0 then
      lines[#lines + 1] = "出货清单已登记但磁盘缺失: " .. table.concat(entry_res.missing, ", ")
    end
    if #entry_res.kind_mismatch > 0 then
      lines[#lines + 1] = "出货清单类型不符: " .. table.concat(entry_res.kind_mismatch, ", ")
    end
  end
  if file_res then
    if #file_res.unregistered > 0 then
      lines[#lines + 1] = "三端未登记文件路径: " .. table.concat(file_res.unregistered, ", ")
    end
    if #file_res.forbidden_ext > 0 then
      lines[#lines + 1] = "三端禁止的非出货文件扩展名: " .. table.concat(file_res.forbidden_ext, ", ")
    end
  end
  return table.concat(lines, "\n")
end

-- 本仓库拥有的子树清单：<端>/<child>，仓库路径与宿主目录路径同名。
-- 三端 packages/ 与业务子目录同样归本仓库，镜像与 clean 一视同仁。
-- list_entries(realm) 返回 { {name=, dir=}, ... }（调用方保证按名排序）。
-- 返回 { {rel=, dir=, src=, dst=}, ... }；dir 在这里定一次，后续不再问文件系统。
function M.targets(workspace, list_entries, realms)
  local targets = {}
  for _, realm in ipairs(realms or M.REALMS) do
    for _, child in ipairs(list_entries(realm)) do
      local rel = realm .. "/" .. child.name
      targets[#targets + 1] = {
        rel = rel,
        dir = child.dir,
        src = rel,
        dst = workspace .. "/" .. rel,
      }
    end
  end
  return targets
end

-- 宿主残留清单：宿主 <端>/ 下有、仓库 <端>/ 下没有的一级条目（仓库已删的散文件或整棵子树）。
-- 宿主端根专用于镜像，这些条目只会是旧部署留下的，镜像前删掉；端以外的宿主内容不在清单里。
-- list_entries 同时回答仓库端根（realm）与宿主端根（workspace/realm），宿主端根不存在时返回空表。
-- 返回 { {rel=, dir=, dst=}, ... }，按端、再按名排序。
function M.stale(workspace, list_entries, realms)
  local stale = {}
  for _, realm in ipairs(realms or M.REALMS) do
    local owned = {}
    for _, child in ipairs(list_entries(realm)) do owned[child.name] = true end
    for _, child in ipairs(list_entries(workspace .. "/" .. realm)) do
      if not owned[child.name] then
        local rel = realm .. "/" .. child.name
        stale[#stale + 1] = { rel = rel, dir = child.dir, dst = workspace .. "/" .. rel }
      end
    end
  end
  return stale
end

return M
