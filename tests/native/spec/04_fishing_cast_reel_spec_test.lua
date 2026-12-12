local R,A=require,assert
local GC,H,RVH,Eui=R'common.rules.game_cfg',R'tests.support.fishing_host',R'tests.support.reel_view_host',R'tests.support.eui_double'
local CS,RV,HUD,RO,CK=R'client.store.client_store',R'client.views.root',R'client.views.main_hud_action_buttons',R'client.views.reel_overlay',R'common.rules.spoke_clock'
local W=GC.Items.Id.Worm
it('4-01/4-02/4-03/4-04/4-05/4-08/4-09/4-10/4-12/4-27',function()
  local e,sv2,sc=nil,rawget(_G,'Vector2'),rawget(_G,'Color')
  local function wb() return (e.data.data.Bait or {})[W] or 0 end
  local function ls() return e:last_state() end
  local function au(k) return e:alive_units(k) end
  local function rp() local r=e:reel_replies();return r[#r].progress end
  local function D() e:dispose() end
  local ok,err=pcall(function()
  e=H.new{position={x=9999,y=2,z=9999},bait_count=3};local b0=wb();A(b0>=3);e:cast();local s=ls()
  A(s.phase=='idle' and s.result.reason=='invalidLanding' and wb()==b0 and au'CastLine_'==0)
  e.player.Character.Position={x=-11.75,y=2,z=-20};e:cast();A(ls().phase=='cast' and wb()==b0-1);D()
  e=H.new{bait_count=4};b0=wb();A(GC.Casting.HookDelaySec==3);e:cast();local s1=ls();A(s1.phase=='cast' and wb()==b0-1 and au'CastLine_'==1)
  e:cast();local s2=ls();A(s2.phase=='cast' and s2.castId==s1.castId and s2.result.reason=='alreadyCasting' and wb()==b0-1 and au'CastLine_'==1)
  e:advance(2.9);A(ls().phase=='cast');e:advance(0.1);s=ls();A(s.phase=='hooked' and GC.Fish[s.fishId] and type(s.reelSession)=='string' and wb()==b0-1)
  local tr=e.player.Character.played_tracks;local n0=#tr;for q=1,5 do e:click(s.reelSession,2,q) end
  A(ls().phase=='landed' and wb()==b0-1 and #tr>n0 and tr[#tr].anim==GC.Casting.LandedAnimation and au'LandedFish_'==1);D()
  local sn=R'tests.support.zone_fixtures'.snapshot(GC);sn.Casting={['fishPond.water']={},WaterCircle2={}}
  e=H.new{zone_snapshot=sn,bait_count=2};b0=wb();e:cast();A(wb()==b0-1);e:hook();s=ls();A(s.phase=='idle' and s.result.reason=='noFish' and wb()==b0-1 and au'CastLine_'==0);D()
  for _,c in ipairs{{W,2,nil,60},{'item126',1,'fish56Boss',50}} do e=H.new{bait=c[1],bait_count=c[2]};e:cast();e:hook();s=ls();if c[3] then A(s.fishId==c[3]) end A(rp()==50);e:advance(1);A(rp()==45);e:click(s.reelSession,1,1);A(rp()==c[4]);D() end
  e=RVH.new();e:hook('s1',1);local br,pn=e:child'ReelBar',e:child'ReelPanel'
  A(br.TouchEnabled~=true and pn.SwallowTouchEnabled==true and not Eui.click(br))
  e.clock:advance(0.1);A(#e.sent==0 and math.abs(49.5-br.Percent)<=0.05)
  A(e.reel.click's1');e.clock:advance(0.1);A(#e.sent==1 and br.Percent>53);assert.same({s='s1',n=1,q=1},e.sent[1]);D();e=nil
  _G.Vector2={New=function(x,y) return {x=x,y=y} end};_G.Color={New=function(r,g,b,a) return {r,g,b,a} end}
  local ck,rt,nd,cl,co=CK.new(100),Eui.node{Name='UIRoot'},{},{},{}
  local st,wr=CS.new{clock=ck};local rs=function() return {x=1920,y=1080} end
  local vw=RV.mount(rt,st,{
    ui_coord={reel=co},services={now=function() return ck.now() end,get_device_resolution=rs,send_reel=function() end,send_close=function(p) cl[#cl+1]=p end},
    create_node=function(k,p) local t={Kind=k,Text=p and (p.Text or p.ButtonText) or '',TouchEnabled=p and p.TouchEnabled~=nil and p.TouchEnabled or k=='EUIButton'};for a,v in pairs(p or {}) do t[a]=v end local n=Eui.node(t);if k=='EUIButton' then n.OnTouchBegan,n.OnTouchEnded=Eui.Signal(),Eui.Signal() end if n.Name then nd[n.Name]=n end return n end,
    hud={HUD.spec{get_resolution=rs,on_reel_click=function(x) if co.click then co.click(x) end end}},overlays={reel=RO.spec()},
  })
  e={view=vw};A(vw.root.fault==nil)
  wr:ingest_event('CastState',{phase='hooked',reelSession='s1',castId=1});wr:ingest_event('ReelState',{action='started',session='s1',progress=50})
  local HA=GC.HookAlert
  A(A(rt:FindFirstChild('HookHint',true)).Text==HA.Text)
  local bt=nd.ItemAction2;A(nd.BtnItemActionLabel.Text=='点击收线')
  local c0,q=bt.ButtonNormalColor,HA.BreathPeriodSec/4
  wr:step_clock(q,100+q);assert.is_not.same(c0,bt.ButtonNormalColor)
  A(type(HA.Sound)=='string' and #HA.Sound>0 and (HA.Volume or 0)>0)
  local p0=co.progress();for _,m in ipairs{'shop','menu','compendium'} do wr:open_modal(m);ck:advance(1);wr:close_modal(m) end
  A(#cl==0 and co.active's1' and math.abs((p0-15)-co.progress())<=0.5)
  wr:ingest_event('CastState',{phase='idle',holding={fishId=GC.Items.Id.Tilapia}});A(bt.Visible and bt.TouchEnabled and nd.BtnItemActionLabel.Text=='放下')
  end)
  if e then if e.dispose then D() elseif e.view then e.view:dispose() end end
  _G.Vector2,_G.Color=sv2,sc;if not ok then error(err,0) end
end)
