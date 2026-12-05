local R=require
local C,Acc,World=R('common.rules.game_cfg'),R('tools.acceptance'),R('tests.support.economy_world')
local eq,ok=assert.same,assert
local function cnt(t) local n=0; for _ in pairs(t) do n=n+1 end; return n end
local function ex(p) local h=io.open(p,'rb'); if not h then return false end; h:close(); return true end
local function is(v,t) ok(type(v)==t) end

describe('19',function()
  it('19-01 19-02 19-03 19-04 19-05 19-06 19-07 19-08 19-09 19-10 19-11 19-14',function()
    eq({98,172,50,7,42,6},{cnt(C.Fish),cnt(C.Items.Definitions),#C.Shop.Catalog,#C.Lottery.Patterns,#C.Blindbox.Entries,#C.Ferry.Routes})
    for _,r in ipairs(C.Shop.Catalog) do
      is(r.page,'string'); is(r.price,'number'); ok(r.price>0)
      ok(r.itemKey~=nil and C.Items.Definitions[r.itemKey]~=nil or type(r.itemName)=='string')
    end
    for _,rt in ipairs(C.Ferry.Routes) do is(rt.Outbound.Ticket,'string'); is(rt.Outbound.Zone,'string'); is(rt.Return.Price,'number'); is(rt.Return.Zone,'string') end
    for _,p in ipairs({'lottery','prize_growth','platform','grill'}) do ok(ex('tests/probes/'..p..'_runtime.lua')) end
    for _,p in ipairs({'save_foundation','save','spec/18_session_settlement_contract'}) do ok(ex('tests/native/'..p..'_test.lua')) end
    local inf=Acc.infer(Acc.scan('.'),'.')
    for _,id in ipairs({'19-15','19-16','19-17','19-18','19-19','19-20'}) do eq('blocked',inf.status[id]) end
    local h=ok(io.open('docs/acceptance/production-switches.md','rb')); local doc=h:read('a'); h:close()
    for _,kw in ipairs({'支付','成就','多人'}) do ok(doc:find(kw,1,true)) end
    eq({false,nil},{C.Platform.Placeholder.AllowInPublish,C.Vitals.ReviveBeans})
    local w=World.new(); w.data:grant_item('item167',1); w.data:add_item('carp'); w.data.data.coin=123
    w:persist_ready(); w:reconnect(); eq({1,1,123},{w.data:item_count('item167'),w.data:item_count('carp'),w.data.data.coin}); w:tear_down()
  end)
end)
