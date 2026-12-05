-- 6-01 6-02 6-03 6-04 6-05 6-06 6-07 6-09 6-10 6-11 6-12 6-28
local G,W,Sw,Eui=require("common.rules.game_cfg"),require("tests.support.weapon_world"),require("server.rules.swing_registry"),require("tests.support.eui_double")
local A,ok,eq,same=G.Ability,assert,assert.are.equal,assert.same
local Gn,Ml,P=A.Guns,A.MeleeWeapons,function(x,y,z) return {x=x,y=y,z=z} end
local AIM,GRN={aim=P(0,0,1)},"item143"
local function good(id) for _,r in ipairs(G.Shop.Goods) do if r.ItemId==id then return r end end end
describe("§06",function()
  local c,sv,sc
  local function atk(a) return c:attack(c.player,a) end
  local function adv(t) c:advance(t) end
  local function eqp(id) c:equip(c.player,id) end
  local function thr(s,pt) return c:throw(c.player,s,pt) end
  local function pos(u,x,y,z) u.Character.Position=P(x,y,z) end
  local function hits(t,d) local n=0; for _,e in ipairs(c.applied) do if e.target==t and (not d or e.amount==d) then n=n+1 end end; return n end
  before_each(function() sv,sc=rawget(_G,"Vector2"),rawget(_G,"Color"); c=W.new(); c:set_up() end)
  after_each(function() c:tear_down(); c=nil; _G.Vector2,_G.Color=sv,sc end)
  it("6-01 6-02 6-03 6-04",function()
    same({5,0.5,2},{A.Unarmed.Damage,A.Unarmed.IntervalSec,A.Unarmed.Range}); ok(atk().ok)
    local sw=Sw.peek_swing(c.player.UserId); same({5,2},{sw.damage,sw.range})
    adv(0.4); eq("cooldown",atk().reason); adv(0.11); ok(atk().ok); adv(1.5)
    for _,x in ipairs({{"item134",2},{"item135",3},{"item136",4}}) do eqp(x[1]); ok(atk().ok); eq(x[2],Sw.peek_swing(c.player.UserId).range); adv(1.5) end
    eqp("item138"); local iv,rl=Gn.item138.IntervalSec,A.GunShared.ReloadSec+0.05; same({2,2},{Gn.item138.Magazine,A.GunShared.ReloadSec})
    for _=1,3 do
      for a=1,0,-1 do local r=atk(AIM); ok(r.ok); eq(a,r.ammo); adv(iv) end
      eq("empty",atk(AIM).reason); adv(rl); local r3=atk(AIM); ok(r3.ok); eq(1,r3.ammo); adv(iv); c:reload(c.player); adv(rl)
    end
    eqp("item142"); eq(0,atk(AIM).ammo); adv(Gn.item142.IntervalSec); eq("empty",atk(AIM).reason)
    adv(1.9); eq("reloading",atk(AIM).reason); adv(0.15); ok(atk(AIM).ok)
    adv(2.5); eqp("item137"); ok(atk(AIM).ok and c:reload(c.player).ok)
    adv(1.9); eq("reloading",atk(AIM).reason); adv(0.15); local r=atk(AIM); ok(r.ok); eq(9,r.ammo)
  end)
  it("6-05 6-06 6-07",function()
    local auto={item139=true,item140=true,item165=true,item166=true}
    for id,cfg in pairs(Gn) do eq(auto[id]==true,cfg.Auto==true,id) end
    _G.Vector2={New=function(x,y) return {x=x,y=y} end}; _G.Color={New=function(...) return {...} end}
    local st,w=require("client.store.client_store").new({initial_now=100}); local sent,root={},Eui.node({Name="UIRoot"})
    local v=require("client.views.root").mount(root,st,{hud={require("client.views.attack").spec()},services={send_weapon=function(p) sent[#sent+1]=p end,notify=function() end,aim_direction=function() return P(0,0,1) end,get_device_resolution=function() return {x=1920,y=1080} end},create_node=function(k,pr) pr=pr or {}; local n=Eui.node({Kind=k,Name=pr.Name,Parent=pr.Parent,Visible=pr.Visible,Text=pr.Text or pr.ButtonText or "",Position=pr.Position,Size=pr.Size,TouchEnabled=k=="EUIButton"}); if k=="EUIButton" then n.OnTouchCanceled=Eui.Signal() end; return n end})
    local function hold(id,dt,t1,t2)
      w:ingest_event("ItemBarState",{weapons={item139=1,item137=1},held={kind="weapon",id=id},slots={}})
      local b=root:FindFirstChild("BtnAttack",true); b.OnTouchBegan:Fire(); w:step_clock(dt,t1); w:step_clock(dt,t2); b.OnTouchEnded:Fire()
    end
    hold("item139",0.2,100.2,100.4); ok(#sent>=2); local n0=#sent; hold("item137",1.2,101.6,102.8); ok(#sent-n0<=1); v:dispose()
    for _,id in ipairs({"item134","item135","item136"}) do local m=Ml[id]; ok(good(id) and m.Damage>0 and m.IntervalSec>0) end
    for id,e in pairs({item137={10,1.0,10},item138={20,1.5,2},item139={13,0.15,30},item140={20,0.2,30},item141={200,1.5,5},item142={500,2.0,1}}) do local g=Gn[id]; ok(good(id)); same(e,{g.Damage,g.IntervalSec,g.Magazine}) end
    for n=152,166 do local id="item"..n; local cfg=Ml[id] or Gn[id]; ok(G.Items.Definitions[id] and cfg and cfg.Damage>0) end
    same({15,40,68,500},{Ml.item152.Damage,Ml.item159.Damage,Ml.item161.Damage,Gn.item166.Damage})
  end)
  it("6-09 6-10 6-11 6-12 6-28",function()
    local o,near,far=c.other,W.player(44),W.player(45); c:_add(near); c:_add(far)
    pos(o,0,2,10); pos(near,3,2,10); pos(far,8,2,10); c.rayHit={Instance=o.Character,Position=P(0,2,10)}
    eqp("item142"); ok(atk(AIM).ok); same({1,0,1,0},{hits(o,500),hits(o,100),hits(near,100),hits(far)})
    local g=Gn.item166; same({500,100,5,1.0,10},{g.Damage,g.Splash.Damage,g.Splash.Radius,g.IntervalSec,g.Magazine})
    adv(2.5); c.applied={}; eqp("item166"); pos(near,4,2,10)
    local r1=atk(AIM); ok(r1.ok); eq(9,r1.ammo); same({1,1},{hits(o,500),hits(near,100)})
    adv(0.9); ok(not atk(AIM).ok); adv(0.15); local r2=atk(AIM); ok(r2.ok); eq(8,r2.ammo)
    same({20,5},{A.Throw.Range,A.Throw.ExplosionRadius})
    local s,fl=c:give_explosive(c.player,GRN,2),A.Throw.FlightSec+0.05; pos(c.player,0,2,0)
    for i,pt in ipairs({{P(0,2,20),nil},{P(6,2,8),P(6,2,8)}}) do
      c.applied={}; o.Character.Position=pt[1]; ok(thr(s,pt[2]).ok); eq(2-i,c.data:item_bar_item_count(GRN)); adv(fl); eq(o,c.applied[1].target)
    end
    ok(not thr(s,P(0,2,10)).ok); c.applied={}; local s2,out=c:give_explosive(c.player,GRN,1),W.player(46); c:_add(out)
    pos(o,4.5,2,10); pos(out,6.0,2,10); ok(thr(s2,P(0,2,10)).ok); adv(fl); same({1,0},{hits(o,A.Explosives[GRN].Damage),hits(out)})
  end)
end)
