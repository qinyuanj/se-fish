-- 8-01 8-02 8-03 8-04 8-05 8-06 8-07 8-08 8-09 8-10 8-26 8-27
local G,Host,PD,ZF=require("common.rules.game_cfg"),require("tests.support.shop_feed_host"),require("server.rules.player_data"),require("tests.support.zone_fixtures")
local ok,eq,same=assert,assert.equals,assert.same
local BAR,BAG,FM,FMS=G.Items.ContainerId.ItemBar,G.Items.ContainerId.Backpack,G.Interact.Fisherman,G.Interact.Fishermen
local GH,EH,ST,TL,DK="garHead","eelHead","shrimpTicket","tilapia","duck"
describe("§08",function()
  local e
  local function dd() return e.d.data end
  local function bar() return dd().containers[BAR] end
  local function coin() return dd().coin end
  local function ss(i) ok(e.d:select_slot(i)) end
  local function rs()
    local f=PD.new(e.p,nil,{zone_snapshot=e.snap}); f:init()
    local sm=e.d.save_meta; e.d.data,e.d.extra=f.data,f.extra; e.d.save_meta,f.data.save_meta=sm,sm
    e.host.results[1].InteractResult={}; e.host.sync_counts[1]=0
  end
  local function st(zi,dx) local c=e.anchors[FMS[zi].AnchorNames[1]].Position; e.p.Character.Position={x=c.x+(dx or 1),y=c.y,z=c.z} end
  local function fd(ex)
    local pl={target="fisherman",action="Feed"}; for k,v in pairs(ex or {}) do pl[k]=v end
    if pl.seq==nil and pl.requestId==nil and pl.operation==nil then e.seq=e.seq+1; pl.seq=e.seq end
    return e.host:send(e.p,"InteractAction",pl)
  end
  local function gv(id,m) ok(e.d:add_item(id,m)); local b=bar(); for i=1,e.d:item_bar_capacity() do if b[i] and b[i].itemId==id and b[i].mult==m then return i end end end
  local function sel(id,m) local s=gv(id,m); ss(s); return s end
  local function cnt(id) local n=0; for _,ct in pairs(dd().containers) do for _,x in pairs(ct) do if x.itemId==id then n=n+(x.count or 1) end end end; return n end
  before_each(function()
    local snap=ZF.snapshot(G); local host=Host.start({zone_snapshot=snap})
    local p,d=host:join(1,FMS[1].AnchorNames[1])
    e={snap=snap,host=host,p=p,d=d,anchors=host.anchors,seq=0}; rs(); st(1)
  end)
  after_each(function() e.host:shutdown(); e=nil end)
  it("8-01 8-02 8-03 8-04 8-05 8-06 8-07 8-10",function()
    same({7,7,5},{#G.Zones,#FMS,FM.Radius}); sel("carp")
    st(1,FM.Radius+FM.Slack+1.5); ok(not fd()); same({1,0},{cnt("carp"),coin()})
    st(1,4.5); ok(fd().ok); same({0,G.Fish.carp.BasePrice},{cnt("carp"),coin()})
    for zi=2,7 do rs(); st(zi,4.0); sel(TL); ok(fd().ok); eq(G.Fish.tilapia.BasePrice,coin()) end
    rs(); st(1); dd().Bait.worm=3; ok(e.d:select_bait("worm"))
    local rb=fd(); ok(rb.ok); same({"bait",1,2},{rb.category,coin(),dd().Bait.worm}); e.d:select_bait(nil)
    for _,id in ipairs({"normalRod","item147"}) do local c0,pr=coin(),G.Items.sale_price(id); sel(id); ok(fd().ok); same({c0+pr,0},{coin(),cnt(id)}) end
    bar()[1]={itemId="item137",count=1}; ss(1)
    local c0,wp=coin(),G.Items.sale_price("item137"); eq(75,wp); ok(fd().ok); same({c0+wp,0},{coin(),cnt("item137")})
    rs(); ok(e.d:add_item(TL) and e.d:add_item(TL) and e.d:add_item(GH))
    local bag=dd().containers[BAG]; eq(GH,bag[1].itemId); dd().selected_slot,dd().selected_bait=nil,nil
    local r1=fd(); ok(not r1.ok); eq("nothing",r1.reason); same({1,0,0},{cnt(GH),cnt(ST),coin()})
    bar()[1]=nil; dd().selected_slot=1; ok(not fd().ok); eq(GH,bag[1].itemId)
    rs(); dd().Bait.worm=4; sel(EH); ok(e.d:select_bait("worm"))
    local r2=fd(); ok(r2.ok and not r2.coins); same({from=EH,to=DK},r2.exchange); same({0,1,4},{coin(),cnt(DK),dd().Bait.worm})
    rs(); local s=sel(GH); bar()[s].saved={[G.Items.CookedFlag]=true}
    local r3=fd(); ok(r3.ok and not r3.exchange); same({0,G.Items.sale_price(GH,nil,true)},{cnt(ST),coin()})
    eq(7,#G.Content.Exchanges)
    for zi,ch in ipairs(G.Content.Exchanges) do
      rs(); st(zi); sel(ch.EliteToken); gv(ch.EliteToken)
      local re=fd(); ok(re.ok); same({from=ch.EliteToken,to=ch.BossBait},re.exchange); same({1,1,0},{cnt(ch.EliteToken),cnt(ch.BossBait),coin()})
      rs(); sel(ch.BossToken); gv(ch.BossToken)
      local rf=fd(); ok(rf.ok); eq(1,cnt(ch.BossToken))
      if zi==7 then
        same({"item112","achievement.final","final"},{ch.BossToken,ch.Result,rf.achievement})
        ok(e.d.extra.achievements.final); ss(bar()[2] and 2 or gv("item112"))
        local rd=fd(); ok(not rd.ok); same({"already-completed",1},{rd.reason,cnt("item112")})
      else eq(1,cnt(ch.Result)); same({from=ch.BossToken,to=ch.Result},rf.exchange) end
    end
  end)
  it("8-08 8-09 8-26",function()
    local s=sel(GH); while e.d:add_item(TL) do end
    ok(fd().ok); same({0,1,ST},{cnt(GH),cnt(ST),bar()[s].itemId})
    rs(); local ts=sel(EH); local mt=getmetatable(e.d).__index; local orig=mt.can_grant
    mt.can_grant=function() return false,"full" end
    local r,err=pcall(function() local rej=fd(); ok(not rej.ok); eq("full",rej.reason); same({1,0,EH},{cnt(EH),cnt(DK),bar()[ts].itemId}) end)
    mt.can_grant=orig; ok(r,err)
    rs(); sel(GH); local sv=e.host.save.Store; local ou,calls,fail=sv.UpdateAsync,0,false
    sv.UpdateAsync=function(s0,k,fn) calls=calls+1; if fail then error("datastore-write-failed") end; return ou(s0,k,fn) end
    local r2,e2=pcall(function()
      ok(fd().ok); same({1,0,1},{calls,cnt(GH),cnt(ST)})
      sel(EH); fail=true; local rf=fd(); ok(not (rf and rf.ok)); same({1,0},{cnt(EH),cnt(DK)})
    end)
    sv.UpdateAsync=ou; ok(r2,e2)
  end)
  it("8-27",function()
    sel(EH); gv(EH); ok(fd({seq=42}).ok); ss(2); fd({seq=42}); same({1,1},{cnt(EH),cnt(DK)})
    rs(); sel(GH); gv(GH); local r1=fd({seq=100}); ok(r1.ok and type(r1.operation)=="table")
    e.host:leave(e.p); e.d=e.host:rejoin(e.p)
    local b,rem=bar(),nil; for i=1,e.d:item_bar_capacity() do if b[i] and b[i].itemId==GH then rem=i; break end end
    ss(rem); ok(fd({operation=r1.operation}).ok); same({1,1},{cnt(GH),cnt(ST)})
  end)
end)
