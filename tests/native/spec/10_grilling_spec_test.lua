-- 10-01 10-02 10-04 10-05 10-09 10-16 10-17 10-18 10-19 10-20 10-21 10-22 10-23 10-24 10-25
local G,Lot=require("common.rules.game_cfg"),require("common.rules.lottery_eligibility")
local Eui,PF,ZF=require("tests.support.eui_double"),require("tests.support.spec_player_fixture"),require("tests.support.zone_fixtures")
local ok,eq,near,NO=assert,assert.are.equal,assert.near,function() end
local F,PR,TK,BAR="carp","item7","eelHead",G.Items.ContainerId.ItemBar
describe("§10",function()
  local c
  local function dr() while #c.q>0 do table.remove(c.q,1)() end end
  before_each(function()
    c={v={},q={},now=1000,seq=0,ls={},dm={},bus=PF.make_remote_bus(),og=rawget(_G,"game"),od=G.Debug}
    G.Debug={Enabled=false}; c.snap=ZF.snapshot(G); c.sc=c.snap.Zones[G.Zones[3].Id]
    for _,e in ipairs(c.sc.Entities) do if e.role=="Grill" then c.pos=e.Position; break end end
    local st={GetAsync=function(_,k) return c.v[k] end,SetAsync=function(_,k,v) c.v[k]=v end,UpdateAsync=function(_,k,fn) local v=fn(c.v[k]); if v then c.v[k]=v end; return v end}
    local sv={Task={Spawn=function(_,fn) c.q[#c.q+1]=fn end,Wait=NO},DataStoreService={GetDataStore=function() return st end},World={GetServerTime=function() return c.now end},Players={GetPlayers=function() return c.ls end}}
    _G.game={GetService=function(_,n) return sv[n] end,BindToClose=NO}
    c.PD,c.save=ok(loadfile("server/rules/player_data.lua"))(),ok(loadfile("server/host/save_host.lua"))()
    c.rt=ok(loadfile("server/runtime/server_runtime.lua"))().new({
      initial_now=c.now,remote=c.bus.re_util,zone_snapshot=c.snap,save=c.save,
      player_data={get_data_inst=function(_,p) return c.dm[p.UserId] end},players_service=sv.Players,
      world_service={FindFirstChild=function(_,n) if n==c.sc.grill_name then return {Name=n,Position=c.pos} end end},
      create_unit=function(k,p) return {kind=k,Name=p and p.Name,Destroy=function(s) s.Destroyed=true end} end,
      bind_grill_action=function(d) c.bus.get_event("GrillAction").OnServerEvent:Connect(d) end,
    })
    c.rt:start(); c.rt:mark_started()
  end)
  after_each(function() c.rt:shutdown(); _G.game,G.Debug=c.og,c.od end)
  local function j(id,dist)
    local p=PF.make_player(id,c.pos.x+(dist or 1),c.pos.z); p.Character.Position.y=c.pos.y
    p.Character.Controller.TakeDamage=function(s,a) s.Health=math.max(0,s.Health-a); s.HealthChanged:Fire(s.Health); if s.Health<=0 then s.Died:Fire() end end
    local d=c.PD.new(p); d:init(true); c.save:load_into(p,d); dr()
    c.dm[id]=d; c.ls[#c.ls+1]=p; c.rt:on_player_added(p); c.rt:on_save_ready(p,d); dr(); return p,d
  end
  local function lv(p) for i,a in ipairs(c.ls) do if a==p then table.remove(c.ls,i); break end end; c.rt:on_player_removing(p); dr() end
  local function go(p,a,ex)
    local pl=ex or {}; pl.action=a; c.seq=c.seq+1; pl.seq=c.seq
    local ev=c.bus.get_event("GrillResult"); local n0=#ev.clients; c.bus:fire_server("GrillAction",p,pl); dr()
    for i=#ev.clients,n0+1,-1 do if ev.clients[i].player==p then return ev.clients[i].payload end end
  end
  local function S(p,ex) return go(p,"Start",ex) end
  local function T(p,ex) return go(p,"Takeout",ex) end
  local function gs(p) local s=c.bus:last_client("GrillState",p); return s and s.state end
  local function adv(s) c.now=c.now+s; c.rt.clock:advance(s); dr() end
  local function tr(p) return c.rt:get_player_tree(p.UserId) end
  local function gv(p,d,id,m) ok(d:add_item(id,m) and d:select_slot(1)); tr(p):apply_save_snapshot(d) end
  local function cnt(d,id) local n=0; for _,ct in pairs(d.data.containers) do for _,e in pairs(ct) do if (not id or e.itemId==id) and e.count and e.count>0 then n=n+e.count end end end; return n end
  local function b1(d) return d.data.containers[BAR][1] end
  local function rec(d) return d.extra.recovery and d.extra.recovery.grill end
  local function cook1(id,sec) local p,d=j(id); gv(p,d,F,1); ok(S(p).ok); eq(0,cnt(d,F)); adv(sec or 1); return p,d end
  local function ck(r,exp) ok(r.ok); near(exp,r.rate,0.001) end
  it("10-01 10-02 10-04 10-05 10-09 10-16 10-17 10-18",function()
    local has={}; for _,pt in ipairs(G.Grill.Points or {}) do has[pt.ZoneId]=true end
    ok(not has[G.Zones[1].Id] and not has[G.Zones[2].Id]); for i=3,7 do ok(has[G.Zones[i].Id]) end; eq(2,G.Grill.Radius)
    local p1,d1=j(10021,5); gv(p1,d1,F,1); local r=S(p1); ok(not r.ok); eq("out-of-range",r.reason); eq(1,cnt(d1,F))
    local p2,d2=j(10022,1.5); gv(p2,d2,F,1); ok(S(p2).ok)
    local p,d=j(10040); gv(p,d,TK); local w=S(p); ok(not w.ok); eq("token-warn",w.reason); eq(1,cnt(d,TK))
    ok(S(p,{confirm=true}).ok); eq(0,cnt(d,TK)); adv(1.5); ok(T(p).ok); eq(1,cnt(d,TK)); eq(1,cnt(d))
    local sv,sc=rawget(_G,"Vector2"),rawget(_G,"Color")
    _G.Vector2={New=function(x,y) return {x=x,y=y} end}; _G.Color={New=function(...) return {...} end}
    local res,err=pcall(function()
      local GV=require("client.views.grill"); local st,w2=require("client.store.client_store").new({initial_now=1000}); local root=Eui.node({Name="UIRoot"})
      local v=require("client.views.root").mount(root,st,{hud={GV.spec({shared=GV.new_shared()})},services={send_grill=NO,notify=NO,now=function() return st.clock.now() end,get_device_resolution=function() return {x=1920,y=1080} end},create_node=function(k,pr) local n=Eui.node({Kind=k,Name=pr and pr.Name,Parent=pr and pr.Parent}); for key,val in pairs(pr or {}) do n[key]=val end; return n end})
      w2:ingest_event("GrillState",{state="cooking",itemId=F,mult=1.0,startedAt=1000})
      local rt=root:FindFirstChild("GrillRate",true); ok(rt and rt.Text:match("%d+%.%d%d")); eq("倍率 1.00",rt.Text)
      w2:advance_clock(1); eq("倍率 1.25",rt.Text); v:dispose()
    end)
    _G.Vector2,_G.Color=sv,sc; ok(res,err)
    local pa,da=j(10160); gv(pa,da,PR,1.2); ok(Lot.check(b1(da))); ok(S(pa).ok); adv(2); ok(T(pa).ok)
    local o1,r1=Lot.check(b1(da)); ok(not o1); eq("cooked",r1)
    local pb,db=j(10170); gv(pb,db,TK); ok(not G.Items.cook_rate(b1(db))); ok(S(pb,{confirm=true}).ok); adv(2); ok(T(pb).ok)
    near(1.5,G.Items.cook_rate(b1(db)),0.001); local o2,r2=Lot.check(b1(db)); ok(not o2); eq("cooked",r2)
    local pc,dc=j(10180); gv(pc,dc,F,1); ok(S(pc,{clientTime=0}).ok); adv(1); ck(T(pc,{clientTime=1002.25,rate=1.50}),1.25)
  end)
  it("10-19 10-20 10-21 10-22 10-23 10-24 10-25",function()
    local qa,da=j(10191); local qb,db=j(10192); local qc=j(10193)
    gv(qa,da,F,1.0); gv(qb,db,"bass",1.2); ok(S(qa).ok); adv(1); ok(S(qb).ok); adv(1)
    local s=T(qc); ok(not s.ok); eq("no-session",s.reason); ck(T(qa),1.50); ck(T(qb),1.25); eq(1,cnt(da,F)); eq(1,cnt(db,"bass"))
    local p4=cook1(10210); lv(p4); local p4b,d4b=j(10210); eq(1,cnt(d4b,F)); ok(not T(p4b).ok)
    local p5,d5=cook1(10220); local t=tr(p5); t:apply_hit(t:new_hit(nil,"test"),p5,G.Vitals.MaxHealth); dr()
    eq(1,cnt(d5,F)); eq("idle",gs(p5)); local r=T(p5); ok(not (r and r.ok)); eq(1,cnt(d5,F))
    local p,d=cook1(10240,1.5); while d:add_item("tilapia",1) do end; tr(p):apply_save_snapshot(d)
    local f=T(p); ok(not f.ok); eq("full",f.reason); eq(0,cnt(d,F)); eq("ready",gs(p))
    lv(p); eq(0,cnt(d,F)); ok(rec(d))
    local p2,d2=j(10240); eq(0,cnt(d2,F)); ok(rec(d2))
    d2.data.containers[BAR][1]=nil; tr(p2):apply_save_snapshot(d2); c.save:save_explicit(p2.UserId,d2,ok); dr(); lv(p2)
    local p3,d3=j(10240); eq(1,cnt(d3,F)); ok(not rec(d3)); local a=T(p3); ok(not (a and a.ok)); eq(1,cnt(d3,F))
  end)
end)
