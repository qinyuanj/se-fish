-- uml-quality.json 与 .busted 变异车道契约守卫：
-- 1. exclude 必须屏蔽三端官方只读整包（*/packages），避免质量工具扫描外部包；
-- 2. mutatorOptions 指定的 --busted-task 必须在 .busted 中存在，且 ROOT 不得包含 guards 或 slow。
local function read_text(path)
  local f = assert(io.open(path, "rb"), "读取失败: " .. path)
  local text = f:read("a") or ""
  f:close()
  return text
end

local function extract_string_array(json_text, key)
  local body = json_text:match('"' .. key .. '"%s*:%s*%[(.-)%]')
  assert.is_not_nil(body, "uml-quality.json 缺少数组字段: " .. key)
  local items = {}
  for item in body:gmatch('"([^"]*)"') do
    items[#items + 1] = item
  end
  return items
end

describe("TestUmlQualityGuard", function()
  it("excludes all three realm packages directories", function()
    local text = read_text("uml-quality.json")
    local excluded = {}
    for _, entry in ipairs(extract_string_array(text, "exclude")) do
      excluded[entry] = true
    end
    for _, required in ipairs({ "client/packages", "common/packages", "server/packages" }) do
      assert.is_true(excluded[required] == true, "uml-quality.json exclude 缺少 " .. required)
    end
  end)

  it("wires mutatorOptions busted task to a valid lane without guards or slow", function()
    local text = read_text("uml-quality.json")
    local opts = extract_string_array(text, "mutatorOptions")
    local task_name
    for i = 1, #opts do
      if opts[i] == "--busted-task" then
        task_name = opts[i + 1]
        break
      end
      local inline = opts[i]:match("^%-%-busted%-task=(.+)$")
      if inline then
        task_name = inline
        break
      end
    end
    assert.is_not_nil(task_name, "uml-quality.json mutatorOptions 必须显式指定 --busted-task")

    local busted_cfg = assert(dofile(".busted"), "读取 .busted 失败")
    local task = busted_cfg[task_name]
    assert.is_table(task, ".busted 缺少任务: " .. tostring(task_name))
    assert.is_table(task.ROOT, ".busted 任务缺少 ROOT: " .. tostring(task_name))
    assert.is_true(#task.ROOT > 0, ".busted 任务 ROOT 为空: " .. tostring(task_name))

    local forbidden = {
      ["tests/native/guards"] = true,
      ["tests/native/slow"] = true,
    }
    for _, root in ipairs(task.ROOT) do
      assert.is_nil(forbidden[root],
        string.format(".busted 任务 %s 不得包含 %s", tostring(task_name), tostring(root)))
    end
  end)
end)
