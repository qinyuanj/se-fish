local seam = require("tools.seam")
local guard = require("tools.naming_guard")
local glossary_guard = require("tools.glossary_guard")

local M = {}

local USAGE = [[
用法：
  lua tools/cli.lua naming --check [--root DIR]

  --check   扫描 client/common/server 的旧名字符串与禁用术语，报文件:行号
  --root    目标仓库根，默认当前 worktree
]]

local function usage(message)
  if message then io.stderr:write(message .. "\n") end
  io.stderr:write(USAGE)
  return 2
end

function M.main(args, env)
  local check = false
  local root = env.repo_root
  local i = 1
  while i <= #args do
  local arg = args[i]
  if arg == "--help" or arg == "-h" then
    io.write(USAGE)
    return 0
  elseif arg == "--check" then
    check = true
  elseif arg == "--root" then
    i = i + 1
    if not args[i] or args[i] == "" then return usage("--root 需要目录") end
    root = args[i]
  else
    return usage("未知参数：" .. arg)
  end
  i = i + 1
  end
  if not check then return usage("缺模式：--check") end

  local target, err = seam.absolute(root)
  if not target then return usage(err) end

  local ok, bad, reason = pcall(guard.scan, target, env.repo_root)
  if not ok then
    io.stderr:write(string.format("naming: guard.scan(%s) 失败：%s\n", target, tostring(bad)))
    return 2
  end
  if not bad then
    io.stderr:write(string.format("naming: guard.scan(%s) 失败：%s\n", target, tostring(reason)))
    return 2
  end
  local ok_g, bad_g, reason_g = pcall(glossary_guard.scan, target)
  if not ok_g then
    io.stderr:write(string.format("naming: glossary_guard.scan(%s) 失败：%s\n", target, tostring(bad_g)))
    return 2
  end
  if not bad_g then
    io.stderr:write(string.format("naming: glossary_guard.scan(%s) 失败：%s\n", target, tostring(reason_g)))
    return 2
  end
  for _, item in ipairs(bad) do
    io.write(string.format("%s  %q -> %s（%s）\n", item.where, item.literal, item.new_name, item.why))
  end
  for _, item in ipairs(bad_g) do
    io.write(string.format("%s  %q -> %s（%s）\n", item.where, item.literal, item.new_name, item.why))
  end
  local total = #bad + #bad_g
  if total == 0 then
    io.write("OK：业务源码没有未豁免的旧名字符串或禁用术语\n")
    return 0
  end
  io.write(string.format("FAIL：%d 处旧名字符串，%d 处禁用术语\n", #bad, #bad_g))
  return 1
end

return M
