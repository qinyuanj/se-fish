-- 4-13 4-14 4-15 4-16 4-17 4-18 4-19 4-20 4-21 4-22 4-23 4-24 4-25 4-26 4-28
local G,FC=require("common.rules.game_cfg"),require("common.rules.fish_catch")
local Host,Esc,Eco,Snap=require("tests.support.fishing_host"),require("tests.support.fish_escape"),require("tests.support.economy_world"),require("server.runtime.fish_snapshot")
local ok,eq,same,near=assert,assert.are.equal,assert.same,assert.near
local F,Z,BAR,ONE=G.Fish,G.Casting.Zones,G.Items.ContainerId.ItemBar,function() return 1 end
local TL,AG="tilapia","alligatorGar"
local function step(e,dt) e.now=e.now+dt; e.mgr:update(dt) end
local function v3(z) return _G.Vector3.New(-11.75,2,z) end
describe("§04",function()
  local esc,cast,eco
  local function drop(id,m,z) local f=esc:held_fish(nil,id,m); if z then f.carrier.body.Position=v3(z) end; esc.mgr:drop(esc.player); return f end
  after_each(function()
    if esc then esc:tear_down(); esc=nil end
    if cast then cast:dispose(); cast=nil end
    if eco then eco:tear_down(); eco=nil end
  end)
  it("4-14 4-15 4-16",function()
    local sp,fp,low,high=Z["shrimpPond.water"],Z["fishPond.water"],{},{}
    for r=1,200 do local pk=function(t) return ((r-1)%t)+1 end; low[FC.select(sp,1,"sausage",pk)]=true; high[FC.select(sp,2,"sausage",pk)]=true end
    for id in pairs(low) do local f=F[id]; ok(f.RodLevel<=1 and (f.Bait==0 or f.Bait=="sausage")) end
    ok(not low.fish15Elite and high.fish15Elite); eq("fishPond",F[FC.select(fp,7,"worm",ONE)].ZoneId)
    for _,b in ipairs({false,"sausage"}) do eq(0,F[FC.select(fp,1,b or nil,ONE)].Bait) end
    for _,zk in ipairs({"fishPond","shrimpPond","crabLake","forestIsland","beachIsland","reefIsland","volcanoIsland"}) do
      local id=FC.select(Z[zk..".water"],1,"nonexistent_bait",ONE); ok(id); same({0,1},{F[id].Bait,F[id].RodLevel})
    end
  end)
  it("4-17 4-18",function()
    for _,x in ipairs({{"item126","fish56Boss"},{"item121","fish16Boss"}}) do
      cast=Host.new({bait=x[1],bait_count=1}); cast:cast(); cast:hook()
      same({"hooked",x[2]},{cast:last_state().phase,cast:last_state().fishId}); cast:dispose(); cast=nil
    end
    cast=Host.new({bait="duck",bait_count=1}); eq(1,cast.data:item_bar_item_count("duck"))
    cast:cast(); eq(0,cast.data:item_bar_item_count("duck")); cast:hook(); eq(AG,cast:last_state().fishId)
    cast:advance(10.2); same({"idle",0},{cast:last_state().phase,cast.data:item_bar_item_count("duck")})
  end)
  it("4-19 4-20 4-21 4-22 4-23",function()
    eq(1.00,FC.multiplier(function(a,b) same({100,200},{a,b}); return a end))
    eq(1.50,FC.multiplier(function() return 150 end)); eq(2.00,FC.multiplier(function(_,b) return b end))
    local sp,s2={BaseWeight=1.25,BasePrice=10},{BasePrice=3,BaseWeight=0.33}
    same({1.25,1.88,2.50,0.12},{FC.weight(sp,1.00),FC.weight(sp,1.50),FC.weight(sp,2.00),FC.weight({BaseWeight=0.1},1.15)})
    same({10,15,20},{FC.price(sp,1.00),FC.price(sp,1.50),FC.price(sp,2.00)})
    same({3,0.44,5},{FC.price(s2,1.33),FC.weight(s2,1.33),FC.cooked_price(s2,1.33,1.5)})
    eco=Eco.new(); eco:give_premium("item7",1.5); eco:persist_ready(); eco.rolls={22,22,43}
    ok(eco:lottery_draw(1,1)); local r=eco:last_result("LotteryResult")
    same({"pair",4,2,8,r.coinBefore+8},{r.outcome,r.betValue,r.multiplier,r.coins,r.coinAfter})
  end)
  it("4-13 4-24 4-25 4-26",function()
    esc=Esc.new(); esc:set_up(); esc:prepare(); esc.mgr.physics=esc.physics; local st=esc.mgr.State
    for _,x in ipairs({{TL,1.2,st.escaping},{"item7",1.5,st.escaping},{"eel",1.3,st.Combat},{AG,1.4,st.Combat}}) do eq(x[3],drop(x[1],x[2]).State) end
    local f=drop(TL,1.2,-25); eq(st.escaping,f.State); step(esc,0.4); local t0=f.turn_at
    ok(type(f.heading)=="table"); eq(3,G.FishUnit.TurnSec); step(esc,3.0); ok(f.turn_at>t0)
    f.carrier.body.Position=v3(-10); step(esc,0.1); ok(not esc.mgr.Fish[f.Id])
    for _,x in ipairs({{"eel",1.1,180},{AG,1.2,300}}) do
      local tn=esc.now; local c=drop(x[1],x[2]); eq(st.Combat,c.State); eq(x[3],F[x[1]].EscapeSec)
      near(tn+x[3],c.flee_at,1e-6); eq(c.flee_at,Snap.fish_row(c).flee_at)
    end
    local e=drop("eel",1.1,-25); e.Move={Name="discharge",strike_at=esc.now+5}
    step(esc,0.4); step(esc,181); eq(st.escaping,e.State); ok(e.straight_escape and not e.Move)
    local hx,hz=e.heading.x,e.heading.z
    esc.hits={{Instance={Name="Wall",CanCollide=true},Distance=0.5}}; step(esc,1/G.FishUnit.RayHz+0.05)
    ok(math.abs(e.heading.x-hx)>1e-3 or math.abs(e.heading.z-hz)>1e-3)
    esc.hits={}; e.carrier.body.Position=v3(-10); step(esc,0.1); ok(not esc.mgr.Fish[e.Id])
  end)
  it("4-28",function()
    local lk=ok(loadfile("tests/support/local_link.lua"))().open()
    local p1,p2,m=lk:join(401),lk:join(402),1.67; local rt=lk.lifeHost.runtime
    rt:get_player_tree(401):set_item_bar({[1]={itemId=TL,count=1,containerId=BAR,mult=m}})
    lk:request("ItemBarAction",p1,{action="Drop",container=BAR,index=1})
    local gid; for _,r in ipairs(lk:loot_snapshot()) do if r.itemId==TL then gid=r.id or r.Id; break end end
    ok(gid and lk:pickup(p2,gid))
    local pk; for _,e in pairs(rt:get_player_tree(402):get_item_bar_snapshot().slots or {}) do if type(e)=="table" and e.itemId==TL then pk=e; break end end
    same({m,FC.weight(F[TL],m),FC.price(F[TL],m)},{pk and pk.mult,FC.weight(F[TL],pk.mult),FC.price(F[TL],pk.mult)}); lk:close()
  end)
end)
