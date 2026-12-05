local R=require
local C,World,RG=R('common.rules.game_cfg'),R('tests.support.economy_world'),R('tests.support.random_guard')
local I,B,eq,ok=C.Items,C.Blindbox,assert.same,assert
local BAR,BP=I.ContainerId.ItemBar,I.ContainerId.Backpack

describe('15',function()
  it('15-02 15-03 15-04 15-05 15-06 15-07 15-08 15-12 15-13 15-14 15-15 15-16 15-17',function()
    local ph,dbg=C.Platform.Placeholder.Enabled,C.Debug and C.Debug.Enabled
    C.Debug,C.Platform.Placeholder.Enabled={Enabled=true},true
    local w=World.new()
    local function draw(n,seq,rolls) w.rolls=rolls or {1000}; ok(w:blindbox_draw(n,seq)); w:resolve_platform('success') end
    local function lt() return w.data.extra.lottery end
    local function gi() return w:ground_items() end
    local function cd() w:advance(B.ActionCooldownSec+0.1) end
    local seen,tw,wp={},0,0; eq({42,1,200},{#B.Entries,B.Multiplier,C.Loot.PerZoneCap})
    ok(I.MaxBackpackSlots>0 and I.MaxBackpackSlots<math.huge)
    for _,e in ipairs(B.Entries) do
      eq(nil,seen[e.itemKey]); seen[e.itemKey]=true; local d=ok(I.Definitions[e.itemKey])
      eq({'极品食物',d.BasePrice,1},{d.Type,e.basePrice,e.multiplier})
      ok(e.weight>0 and e.basePrice>0); tw,wp=tw+e.weight,wp+e.weight*e.basePrice
    end
    eq(1000,tw); ok(math.abs(wp/tw-166.075)<1e-9)
    for _,kw in ipairs({'满','地','其他玩家可拾取'}) do ok(B.FullNoticeText:find(kw,1,true)) end
    draw(1,1); local bar=w.data.data.containers[BAR]; local s=ok(bar[1])
    eq({1,'item7',1,I.Definitions.item7.BasePrice},{w.data:item_count('item7'),s.itemId,s.mult,I.sale_price('item7',s.mult,nil)})
    for i=1,I.InitialItemBarSlots do bar[i]=bar[i] or {itemId='carp',count=1} end
    w:persist_ready(); cd(); draw(1,2); local hit=false
    for _,e in pairs(w.data.data.containers[BP]) do if e and e.itemId=='item7' then hit=true; break end end
    ok(hit); while w.data:add_item('carp') do end; w:persist_ready(); eq(0,#gi())
    cd(); draw(1,3); eq({1,'item7'},{#gi(),gi()[1].itemId})
    cd(); w.rolls,w.failDeliveries={1000},true; ok(w:blindbox_draw(1,4))
    local req=ok(next(lt().intents)); w:resolve_platform('success')
    ok(next(lt().deliveries)~=nil); eq(1,#gi())
    w:reconnect(); ok(next(lt().deliveries)~=nil and w:blindbox_query(4,req))
    w.failDeliveries=false; w:pump(); eq(2,#gi()); eq(nil,next(lt().deliveries))
    w:tear_down(); w=World.new(); draw(10,1,{1000,1000,1000,1,1000,1000,1000,1000,1000,1000})
    local r=w:last_result('BlindboxResult'); eq({true,10,'item108',6},{r.ok,#r.draws,r.draws[4].itemKey,lt().pity})
    w:tear_down(); RG.restore(); C.Platform.Placeholder.Enabled=ph; if C.Debug then C.Debug.Enabled=dbg end
  end)
end)
