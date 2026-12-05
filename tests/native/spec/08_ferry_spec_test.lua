local R,A=require,assert
local MC,E,ZF,PD,SR=R'tests.support.module_cache',R'tests.support.eui_double',R'tests.support.zone_fixtures',R'server.rules.player_data',R'server.runtime.server_runtime'
local np,vec=function() end,function(x,y,z) return {x=x,y=y,z=z} end
local sig=function() local s={} return {Connect=function(_,fn) s[#s+1]=fn;return {Disconnect=np} end,Fire=function(_,...) local r for _,fn in ipairs(s) do r=fn(...) end return r end} end
local mkp=function(u,x,y,z)
  local p={UserId=u,teleports=0,CharacterAdded=sig(),CharacterRemoving=sig(),SetAttribute=np}
  p.Character={Position=vec(x,y,z),Size={y=2},Controller={Health=100},SetPosition=function(s,pos) s.Position=pos;p.teleports=p.teleports+1 end};return p
end
local CFG,RT0,rs,vw
local function run()
  local SNAP;CFG,SNAP=ZF.load()
  rs={rawget(_G,'game'),rawget(_G,'Vector2'),rawget(_G,'Vector3'),rawget(_G,'Color'),CFG.Debug};CFG.Debug={Enabled=false}
  local now,wf,SNT,BC,EVS,VAL,ANC,D,RTS,FS,FA=100,false,{},{},{},{},{},{},CFG.Ferry.Routes,'FerryState','FerryAction'
  local RT=RTS[1];local RO,RR=RT.Outbound,RT.Return;local OA,RA,OT,RP,TZ,FZ=RO.AnchorName,RR.AnchorName,RO.Ticket,RR.Price,RT.ToZoneId,RT.FromZoneId
  _G.Vector2={New=function(x,y) return {x=x,y=y} end};_G.Vector3={New=vec};_G.Color={New=function(...) return {...} end}
  for _,sc in pairs(SNAP.Zones) do for _,en in ipairs(sc.Entities) do if en.role=='Ferry' then ANC[en.Name]={Position=vec(en.Position.x,en.Position.y,en.Position.z)} end end end
  local bt,sf=ANC[OA].Position,SNAP.Zones[CFG.Zones[1].Id].SafeSpot
  local P={mkp(1,bt.x,bt.y,bt.z),mkp(2,bt.x+1,bt.y,bt.z+1.5),mkp(3,sf.x,sf.y,sf.z)}
  for i=1,3 do D[i]=PD.new(P[i],np,{zone_snapshot=SNAP});D[i]:init() end
  local RE={check_recd=function() return false end,get_re=function(_,n)
    SNT[n]=SNT[n] or {};EVS[n]=EVS[n] or {OnServerEvent=sig(),FireClient=function(_,p,pl) SNT[n][#SNT[n]+1]={userId=p.UserId,payload=pl} end,FireAllClients=function(_,pl) if n==FS then BC[#BC+1]=pl end end};return EVS[n]
  end}
  local wd={GetServerTime=function() return now end}
  local st={GetAsync=function(_,k) return VAL[k] end,UpdateAsync=function(_,k,fn) if wf then error('wf') end local v=fn(VAL[k]);if v then VAL[k]=v end return v end}
  local svcs={Task={Spawn=function(_,fn) fn() end,Wait=np},World=wd,Players={GetPlayers=function() return P end},DataStoreService={GetDataStore=function() return st end}}
  _G.game={GetService=function(_,n) return svcs[n] end}
  local SV=A(MC.loadfile('server/host/save_host.lua'))();SV.zone_snapshot=SNAP;for i=1,3 do SV:load_into(P[i],D[i]) end
  RT0=SR.new({initial_now=now,zones=CFG.Zones,zone_snapshot=SNAP,remote=RE,save=SV,player_data={get_data_inst=function(_,p) return D[p.UserId] end,send_item_bar=np},
    interact={find_anchor=function(_,n) return ANC[n] end,in_range=function(_,p,pt)
      local a,pos=ANC[pt.AnchorName],p.Character and p.Character.Position;if not a or not pos then return nil end
      local dx,dz=pos.x-a.Position.x,pos.z-a.Position.z;return math.sqrt(dx*dx+dz*dz)<=pt.Radius+pt.Slack and a or nil
    end},players_service=svcs.Players,world_service=wd,on_item_bar_state=np,
    bind_ferry_action=function(fn) RE:get_re(FA).OnServerEvent:Connect(function(p,pl) return fn(p,pl) end) end})
  local upd=function() RT0:step(math.max(0,now-RT0.clock.now()),now) end
  local addp,remp,step=function(i) upd();RT0:on_player_added(P[i]);RT0:on_save_ready(P[i],D[i]) end,function(i) RT0:on_player_removing(P[i]) end,function(dt) now=now+dt;upd() end
  local rep,at=function(u) local l=SNT.FerryResult or {};for i=#l,1,-1 do if l[i].userId==u then return l[i].payload end end end,function(u,a,dx) local p=A(ANC[a]).Position;P[u].Character.Position=vec(p.x+(dx or 0),p.y,p.z) end
  local tk,tp,cn,sc,zn=function(u,r) return D[u]:item_count((r or RT).Outbound.Ticket) end,function(u) return P[u].teleports end,function(u) return D[u].data.coin end,function(u,v) D[u].data.coin=v end,function(u) return D[u].data.Zone end
  local act=function(k,u,sq,rt,ex) rt=rt or RT;local pl={action=k,route_id=rt.Id,seq=sq};for i,v in pairs(ex or {}) do pl[i]=v end upd();return RE:get_re(FA).OnServerEvent:Fire(P[u],pl)==true end
  RT0:start();RT0:mark_started();for i=1,3 do addp(i) end
  A(RO.CountdownSec==5 and D[1]:add_item(OT) and tk(2)==0 and act('Board',1,1) and tk(1)==0 and BC[#BC].phase=='countdown' and BC[#BC].seconds==5)
  step(4);A(tp(1)==0 and tp(2)==0)
  step(1);A(tp(1)==1 and tp(2)==1 and tp(3)==0 and zn(1)==TZ and zn(2)==TZ and D[1].extra.travel.arrived[TZ]==1 and D[2].extra.travel.arrived[TZ]==1 and not D[3].extra.travel.arrived[TZ])
  step(10);A(tp(1)==1 and tp(2)==1);at(1,OA);A(tk(1)==0 and not act('Board',1,2) and rep(1).reason=='ticket' and tp(1)==1)
  A(D[1]:add_item(OT) and act('Board',1,3) and tk(1)==0)
  local sp=vec(sf.x,sf.y,sf.z);P[1].Character.Position,P[2].Character.Position=sp,sp
  step(RO.CountdownSec);A(tp(1)==1 and tp(2)==1 and tk(1)==1 and rep(1).reason=='not_aboard')
  local r1,r2=RTS[1],RTS[2];A(r1.Id~=r2.Id and OA~=RA);at(1,OA);at(2,OA,0.5);A(act('Board',1,4,r1))
  A(D[2]:add_item(OT) and not act('Board',2,1,r1) and rep(2).reason=='sailing' and tk(2,r1)==1)
  at(3,r2.Outbound.AnchorName);A(D[3]:add_item(r2.Outbound.Ticket) and act('Board',3,1,r2))
  at(2,RA);sc(2,RP);A(act('Return',2,2,r1) and cn(2)==0)
  step(2);remp(3);local fs=SNT[FS] or {};local b=#fs;addp(3);local m=fs[#fs]
  A(#fs>b and m.userId==3 and m.payload.phase=='countdown' and m.payload.route_id==RT.Id and m.payload.seconds==3)
  step(3);A(zn(1)==TZ);at(1,RA);sc(1,RP*2)
  A(act('Return',1,10,RT));local rr=rep(1);A(rr and rr.operation and cn(1)==RP and zn(1)==FZ)
  local tp1=tp(1);remp(1);local fr=PD.new(P[1],np,{zone_snapshot=SNAP});fr:init()
  SV:load_into(P[1],fr);D[1]=fr;addp(1);A(zn(1)==FZ and cn(1)==RP)
  act('Return',1,11,RT,{requestId=rr.operation});A(cn(1)==RP and tp(1)==tp1 and #RTS==6)
  for i,r in ipairs(RTS) do
    local pr=10*(3^(i-1));A(r.Return.Price==pr);at(1,r.Return.AnchorName);at(2,r.Return.AnchorName,0.5)
    local t1,t2=tp(1),tp(2);sc(1,pr);sc(2,pr)
    A(act('Return',1,i+20,r) and cn(1)==0 and tp(1)==t1+1 and zn(1)==r.FromZoneId and cn(2)==pr and tp(2)==t2)
  end
  at(1,RA);local tp0=tp(1);sc(1,RP-1);A(not act('Return',1,90) and rep(1).reason=='coin' and cn(1)==RP-1 and tp(1)==tp0)
  sc(1,RP);wf=true;act('Return',1,91);A(cn(1)==RP and tp(1)==tp0)
  local stc,wr=R'client.store.client_store'.new({initial_now=100});local rt,W=E.node({Name='UIRoot'}),'FerryCountdownWarning'
  vw=R'client.views.root'.mount(rt,stc,{hud={R'client.views.ferry'.spec()},services={get_device_resolution=function() return {x=1920,y=1080} end},create_node=function(k,p) p=p or {};p.Kind,p.Visible,p.Text=k,p.Visible~=false,p.Text or p.ButtonText or '';return E.node(p) end})
  A(wr:ingest_event(FS,{phase='countdown',route_id=RT.Id,operation='1:1',seconds=5}))
  local w=rt:FindFirstChild(W,true);A(w and w.Visible and w.Text=='中途下车（船），概不负责！')
  wr:advance_clock(5);A(not rt:FindFirstChild(W,true))
end
describe('8',function()
  after_each(function() if vw then vw:dispose() end;if RT0 then RT0:shutdown() end;if CFG then CFG.Debug=rs[5] end;_G.game,_G.Vector2,_G.Vector3,_G.Color,RT0,vw=rs[1],rs[2],rs[3],rs[4],nil,nil end)
  it('8-11 8-12 8-13 8-14 8-15 8-16 8-17 8-28 8-29 8-30 8-31 8-32 8-33',run)
end)