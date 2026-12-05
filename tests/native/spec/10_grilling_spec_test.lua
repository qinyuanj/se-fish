local R,ok=require,assert
local G,L,GC,K=R"common.rules.game_cfg",R"common.rules.lottery_eligibility",R"common.rules.grill_curve",ok(loadfile"tests/support/local_link.lua")()
local F,TK,B,Z="carp","eelHead",G.Items.ContainerId.ItemBar,G.Zones
describe("§10",function()
local k,od
after_each(function() if k then k:close() end;G.Debug=od end)
it("10-01 10-02 10-04 10-05 10-09 10-16 10-17 10-18 10-19 10-20 10-21 10-22 10-23 10-24 10-25",function()
od=G.Debug;G.Debug={Enabled=false};k=K.open()
local rt,ps,q,GR,GS=k.lifeHost.runtime,nil,0,"GrillResult","GrillState"
for _,e in ipairs(k.zone_snapshot.Zones[Z[3].Id].Entities) do if e.role=="Grill" then ps=e.Position;break end end
local tr=function(p) return rt:get_player_tree(p.UserId) end
local ap=function(p,d) tr(p):apply_save_snapshot(d) end
local j=function(i,d,t,m) local p=k:join(i,{position={x=ps.x+(d or 1),y=ps.y,z=ps.z}});local x=k:data(p);if t then ok(x:add_item(t,m) and x:select_slot(1));ap(p,x) end;return p,x end
local gs=function(p) local t=k.sent[GS] or {};for i=#t,1,-1 do if t[i].userId==p.UserId then return t[i].payload.state end end end
local g=function(p,a,e) e=e or {};e.action=a or "Start";q=q+1;e.seq=q;local t=k.sent[GR];local n=t and #t or 0;tr(p):dispatch_action("grill",e);k:tick();t=k.sent[GR] or {};for i=#t,n+1,-1 do if t[i].userId==p.UserId then return t[i].payload end end end
local T,C,b1,nr=function(p,e) return g(p,"Takeout",e) end,function(d,i) return d:item_bar_item_count(i) end,function(d) return d.data.containers[B][1] end,function(a,b) return math.abs(a-b)<1e-3 end
local nc,rc=function(d) local a,b=L.check(b1(d));ok(not a and b=="cooked") end,function(d) return d.extra.recovery and d.extra.recovery.grill end
local rn=function(i,t,m,s,e) local p,d=j(i,1,t,m);ok(g(p,nil,e).ok and C(d,t)==0);k:advance(s or 1);return p,d end
local h={};for _,pt in ipairs(G.Grill.Points) do h[pt.ZoneId]=1 end
ok(not h[Z[1].Id] and not h[Z[2].Id] and G.Grill.Radius==2 and GC.format(1)=="1.00" and GC.format(1.25)=="1.25");for i=3,7 do ok(h[Z[i].Id]) end
local p,d=j(1,5,F,1);ok(g(p).reason=="out-of-range" and C(d,F)==1)
p,d=j(3,1,TK);ok(g(p).reason=="token-warn" and not G.Items.cook_rate(b1(d)) and g(p,nil,{confirm=true}).ok and C(d,TK)==0);k:advance(2);ok(T(p).ok and C(d,TK)==1 and nr(G.Items.cook_rate(b1(d)),1.5));nc(d)
p,d=j(4,1,"item7",1.2);ok(L.check(b1(d)) and g(p).ok);k:advance(2);ok(T(p).ok);nc(d)
local a,da=rn(7,F,1,1,{clientTime=0});local b,db=rn(8,"bass",1.2,1);ok(T(j(9)).reason=="no-session" and nr(T(a,{clientTime=1002.25,rate=1.25}).rate,1.5) and nr(T(b).rate,1.25) and C(da,F)==1 and C(db,"bass")==1)
p=rn(10,F,1);k:leave(p);p,d=j(10);ok(C(d,F)==1 and not T(p).ok)
p,d=rn(11,F,1);local t=tr(p);t:apply_hit(t:new_hit(nil,"t"),p,G.Vitals.MaxHealth);k:tick();local r=T(p);ok(C(d,F)==1 and gs(p)=="idle" and not (r and r.ok))
p,d=rn(12,F,1,1.5);while d:add_item("tilapia",1) do end;ap(p,d);ok(T(p).reason=="full" and C(d,F)==0 and gs(p)=="ready")
k:leave(p);p,d=j(12);ok(C(d,F)==0 and rc(d));d.data.containers[B][1]=nil;ap(p,d);k:save(p);k:leave(p);p,d=j(12);r=T(p);ok(C(d,F)==1 and not rc(d) and not (r and r.ok))
end)
end)
