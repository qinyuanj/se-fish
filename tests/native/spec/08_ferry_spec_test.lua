local R,A=require,assert
local function ts(s) return R('tests.support.'..s) end
local MC,ZF,F,PD,SR=ts'module_cache',ts'zone_fixtures',ts'spec_player_fixture',R'server.rules.player_data',R'server.runtime.server_runtime'
local np,vec,CFG,RT0,rs=function() end,function(x,y,z) return {x=x,y=y,z=z} end
describe('8',function()
after_each(function() if RT0 then RT0:shutdown() end;if CFG then CFG.Debug=rs[3] end;_G.game,_G.Vector3,RT0=rs[1],rs[2],nil end)
it('8-11 8-12 8-13 8-14 8-15 8-16 8-17 8-28 8-29 8-30 8-31 8-32 8-33',function()
local SNAP;CFG,SNAP=ZF.load()
rs={rawget(_G,'game'),rawget(_G,'Vector3'),CFG.Debug};CFG.Debug={Enabled=false};_G.Vector3={New=vec}
local now,wf,VAL,ANC,D,RTS,FS,B1,R1=100,false,{},{},{},CFG.Ferry.Routes,'FerryState','Board','Return'
local RT=RTS[1];local RO,RR=RT.Outbound,RT.Return;local OA,RA,OT,RP,TZ,FZ=RO.AnchorName,RR.AnchorName,RO.Ticket,RR.Price,RT.ToZoneId,RT.FromZoneId
for _,sc in pairs(SNAP.Zones) do for _,en in ipairs(sc.Entities) do if en.role=='Ferry' then ANC[en.Name]={Position=en.Position} end end end
local bt,sf,bus,P,hfn=ANC[OA].Position,SNAP.Zones[CFG.Zones[1].Id].SafeSpot,F.make_remote_bus(),{}
local svcs={Task={Spawn=function(_,f) f() end,Wait=np},World={GetServerTime=function() return now end},Players={GetPlayers=function() return P end},DataStoreService={GetDataStore=function() return {GetAsync=function(_,k) return VAL[k] end,UpdateAsync=function(_,k,f) if wf then error'wf' end local v=f(VAL[k]);if v then VAL[k]=v end return v end} end}}
_G.game={GetService=function(_,n) return svcs[n] end}
local SV=A(MC.loadfile'server/host/save_host.lua')();SV.zone_snapshot=SNAP
for i,u in ipairs({{bt.x,bt.y,bt.z},{bt.x+1,bt.y,bt.z+1.5},{sf.x,sf.y,sf.z}}) do local p=F.make_player(i,u[1],u[3]);p.teleports=0;p.Character.Position=vec(u[1],u[2],u[3]);p.Character.SetPosition=function(s,q) s.Position=q;p.teleports=p.teleports+1 end;P[i]=p;D[i]=PD.new(p,np,{zone_snapshot=SNAP});D[i]:init();SV:load_into(p,D[i]) end
RT0=SR.new({initial_now=now,zones=CFG.Zones,zone_snapshot=SNAP,remote=bus.re_util,save=SV,player_data={get_data_inst=function(_,p) return D[p.UserId] end},interact={find_anchor=function(_,n) return ANC[n] end,in_range=function(_,p,t) local a,q=ANC[t.AnchorName],p.Character.Position;return a and (q.x-a.Position.x)^2+(q.z-a.Position.z)^2<=(t.Radius+t.Slack)^2 and a or nil end},players_service=svcs.Players,world_service=svcs.World,bind_ferry_action=function(f) hfn=f end})
local U=function() RT0:step(math.max(0,now-RT0.clock.now()),now) end
local G,K,Rm=function(i) U();RT0:on_player_added(P[i]);RT0:on_save_ready(P[i],D[i]) end,function(d) now=now+d;U() end,function(i) RT0:on_player_removing(P[i]) end
local Q,M=function(u) return bus:last_client('FerryResult',P[u]) end,function(u,a,x) local p=ANC[a].Position;P[u].Character.Position=vec(p.x+(x or 0),p.y,p.z) end
local T,C0,S0,Z0=function(u) return P[u].teleports end,function(u) return D[u].data.coin end,function(u,v) D[u].data.coin=v end,function(u) return D[u].data.Zone end
local X=function(k,u,q,r,e) r=r or RT;local l={action=k,route_id=r.Id,seq=q};for i,v in pairs(e or {}) do l[i]=v end U();return hfn(P[u],l)==true end
RT0:start();RT0:mark_started();for i=1,3 do G(i) end
A(RO.CountdownSec==5 and D[1]:add_item(OT) and X(B1,1,1) and D[1]:item_count(OT)==0 and bus:last_broadcast(FS).seconds==5)
local PL,o1='Preloaded',bus:last_broadcast(FS).operation
K(4);A(T(1)==0 and T(2)==0);A(X(PL,1,nil,RT,{operation=o1}) and not X(PL,3,nil,RT,{operation=o1}) and not X(PL,2,nil,RT,{operation='forged'}))
K(1);A(T(1)==0 and T(2)==0 and bus:last_broadcast(FS).phase=='waiting');A(X(PL,2,nil,RT,{operation=o1}));K(0.1);A(T(1)==1 and T(2)==1 and T(3)==0 and Z0(1)==TZ and Z0(2)==TZ and D[1].extra.travel.arrived[TZ]==1 and not D[3].extra.travel.arrived[TZ])
M(1,OA);A(not X(B1,1,2) and Q(1).reason=='ticket')
A(D[1]:add_item(OT) and X(B1,1,3));P[1].Character.Position,P[2].Character.Position=sf,sf
K(5);A(T(1)==1 and D[1]:item_count(OT)==1 and Q(1).reason=='not_aboard')
M(1,OA);M(2,OA,0.5);A(X(B1,1,4) and D[2]:add_item(OT) and not X(B1,2,1) and Q(2).reason=='sailing');local o2=bus:last_broadcast(FS).operation
M(3,RTS[2].Outbound.AnchorName);A(D[3]:add_item(RTS[2].Outbound.Ticket) and X(B1,3,1,RTS[2]))
M(2,RA);S0(2,RP);A(X(R1,2,2) and C0(2)==0)
K(2);Rm(3);G(3);A(bus:last_client(FS,P[3]).seconds==3)
A(X(PL,1,nil,RT,{operation=o2}));K(3);A(Z0(1)==TZ);M(1,RA);S0(1,RP*2);A(X(R1,1,10));local op=Q(1).operation;A(op and C0(1)==RP and Z0(1)==FZ)
local t1=T(1);Rm(1);D[1]=PD.new(P[1],np,{zone_snapshot=SNAP});D[1]:init();SV:load_into(P[1],D[1]);G(1);A(Z0(1)==FZ and C0(1)==RP)
X(R1,1,11,RT,{requestId=op});A(C0(1)==RP and T(1)==t1 and #RTS==6)
for i,r in ipairs(RTS) do A(r.Return.Price==10*(3^(i-1))) end
M(1,RA);S0(1,RP-1);A(not X(R1,1,90) and Q(1).reason=='coin');S0(1,RP);wf=true;X(R1,1,91);A(C0(1)==RP and T(1)==t1)
local sv2,sc=rawget(_G,'Vector2'),rawget(_G,'Color')
_G.Vector2={New=function(x,y) return {x=x,y=y} end};_G.Color={New=function(...) return {...} end}
local Eu,CS,RV,FV=ts'eui_double',R'client.store.client_store',R'client.views.root',R'client.views.ferry'
local st,wr=CS.new({initial_now=100});local rt=Eu.node({Name='UIRoot'})
local vw=RV.mount(rt,st,{hud={FV.spec()},services={get_device_resolution=function() return {x=1920,y=1080} end,send_ferry=np,notify=np},create_node=function(k,pr) return Eu.node({Kind=k,Name=pr and pr.Name,Parent=pr and pr.Parent,Text=pr and pr.Text or '',Position=pr and pr.Position,Size=pr and pr.Size}) end})
wr:ingest_event(FS,{phase='countdown',route_id=RT.Id,seconds=5,operation='op1'})
local wn=rt:FindFirstChild('FerryCountdownWarning',true);A(wn and wn.Text=='中途下车（船），概不负责！' and wn.Position.y<0)
vw:dispose();_G.Vector2,_G.Color=sv2,sc
end)
end)