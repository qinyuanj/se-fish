-- CRAP 切片 39：RootView.mount 的两条入参守卫与缺省 options 装配（拆分装配数据源 helper 后不变）。
-- 失败方式先列：
--   1. root_node 为空时进到装配阶段，报错位置从调用方（level 2）漂到库内部；
--   2. store 不是表时先按 root_node 建了节点才报错，宿主留下半棵视图树；
--   3. 省略 options 时四个可选集合没有缺省空表，RootBody 遍历 nil 直接崩；
--   4. 缺省装配出的句柄不能用（查不到 Dock、dispose 报错）。
local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")

local function newStore()
  return ClientStore.new({ initial_now = 100 })
end

describe("CRAP 切片 39 根视图装配入口", function()
  it("root_node 为空直接报错，不进入装配", function()
    local ok, err = pcall(RootView.mount, nil, newStore())
    assert.is_false(ok, "root_node 为空却挂上了")
    assert.matches("RootView.mount 需要非空 root_node", tostring(err), nil, true)
  end)

  it("store 不是表直接报错，不建任何节点", function()
    local ok, err = pcall(RootView.mount, Eui.node({ Name = "UIRoot" }), "not-a-store")
    assert.is_false(ok, "store 不是表却挂上了")
    assert.matches("RootView.mount 需要只读 ClientStore", tostring(err), nil, true)
  end)

  it("options 全省略时装配体可用：数据源缺省空表、句柄可查 Dock 可释放", function()
    local view = RootView.mount(Eui.node({ Name = "UIRoot" }), newStore())
    assert.is_nil(view.root.fault, "缺省 options 下装配体报错了")
    assert.is_nil(view:get_dock("Missing"), "未挂载的 Dock 却查得到")
    view:dispose()
  end)
end)
