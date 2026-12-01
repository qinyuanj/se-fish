-- 出货集边界守卫：三端（client/common/server）的真实目录与文件必须严格匹配 tools/deploy_plan.lua 的显式清单。
-- 防止未登记文件、临时草稿、非 Lua 资产随 robocopy /MIR 静默带进地图宿主目录。
local plan = require("tools.deploy_plan")
local seam = require("tools.seam")

describe("出货集显式清单守卫", function()
  it("test_manifest_keys_match_realms_and_entries_are_sorted_unique", function()
    local realm_set = {}
    for _, realm in ipairs(plan.REALMS) do
      realm_set[realm] = true
      local items = plan.MANIFEST[realm]
      assert.is_table(items, "M.MANIFEST 缺少端: " .. realm)
      assert.is_true(#items > 0, "M.MANIFEST 端为空: " .. realm)
      local seen = {}
      local prev
      for _, item in ipairs(items) do
        assert.is_string(item.name)
        assert.is_boolean(item.dir)
        assert.is_nil(seen[item.name], "M.MANIFEST 重复登记: " .. realm .. "/" .. item.name)
        seen[item.name] = true
        if prev then
          assert.is_true(prev < item.name, "M.MANIFEST 须按字典序排列: " .. realm .. "/" .. item.name)
        end
        prev = item.name
      end
    end
    for realm in pairs(plan.MANIFEST) do
      assert.is_true(realm_set[realm], "M.MANIFEST 含 REALMS 外的端: " .. tostring(realm))
    end
  end)

  it("test_audit_rejects_unregistered_entry_missing_entry_kind_mismatch_and_non_lua", function()
    local spec = {
      client = { { name = "main.lua", dir = false }, { name = "views", dir = true } },
      common = { { name = "util.lua", dir = false } },
      server = { { name = "main.lua", dir = false } },
    }
    local entries = {
      client = {
        { name = "leaked_draft.lua", dir = false },
        { name = "main.lua", dir = false },
        { name = "views", dir = false },
      },
      common = {},
      server = { { name = "main.lua", dir = false } },
    }
    local entry_res = plan.audit_entries(function(r) return entries[r] end, spec)
    assert.is_false(entry_res.ok)
    assert.same({ "client/leaked_draft.lua" }, entry_res.unregistered)
    assert.same({ "common/util.lua" }, entry_res.missing)
    assert.same({ "client/views (expected dir, got file)" }, entry_res.kind_mismatch)

    local files = {
      client = { "main.lua", "views/hud.lua", "views/notes.md", "extra/leak.lua" },
      common = { "util.lua" },
      server = { "main.lua" },
    }
    local file_res = plan.audit_files(function(r) return files[r] end, spec)
    assert.is_false(file_res.ok)
    assert.same({ "client/extra/leak.lua" }, file_res.unregistered)
    assert.same({ "client/views/notes.md" }, file_res.forbidden_ext)
  end)

  it("test_real_realms_match_ship_manifest_with_no_unregistered_or_non_lua_files", function()
    local entry_res = plan.audit_entries(seam.list_entries)
    local file_res = plan.audit_files(seam.list_files)
    assert.is_true(
      entry_res.ok and file_res.ok,
      plan.format_audit(entry_res, file_res)
    )
  end)
end)
