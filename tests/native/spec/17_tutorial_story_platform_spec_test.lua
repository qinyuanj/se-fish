local R,A=require,assert
local C,ND,PA,CS,RV,SV,MV,E,EW,ZF=R'common.rules.game_cfg',R'common.rules.npc_dialogue',R'common.cfg.placeholder_assets',R'client.store.client_store',R'client.views.root',R'client.views.story',R'client.views.message',R'tests.support.eui_double',R'tests.support.economy_world',R'tests.support.zone_fixtures'
local np,w,vw,sv=function() end
local function run()
  local ph=C.Platform.Placeholder;local cp=ph.CoinPage
  sv={C.Debug,C.Debug.Enabled,C.Story.StoryId,rawget(_G,'Vector2'),rawget(_G,'Color'),ph.Enabled,ph.AllowInPublish,cp.CoinPerUnit,cp.Offers[1].goodsId,ph.Ads.revive}
  _G.Vector2={New=function(x,y) return {x=x,y=y} end};_G.Color={New=function(...) return {...} end};w=EW.new()
  local P,D,wp=w.player,w.data,w.platform
  local rc=function() w:persist_ready();w:reconnect();P,D=w.player,w.data end
  local q,lr,pa,rp,nt,ad=function() return D.extra.quest end,function(n) return w:last_result(n or 'PlatformResult') end,function(t) return w:platform_action(t) end,function() return wp:resolve_placeholder(P,'cancel') end,function(k,p) return w:notify(k,p) end,function(fn) return wp:show_ad(P,'revive','revive',fn or np) end
  local qs,cid,d=C.Quest.Steps,C.Items.ContainerId,D.data;local IB,BP=cid.ItemBar,cid.Backpack
  local steps={{'PickBait','p',5},{'Feed','f',5},{'Buy',{itemId='starterRod',eventId='b'}},{'EquipBait',{itemId='worm',eventId='e'}},{'CastWater',{eventId='c'}},{'Land'},{'DropShore',{itemId='bass',eventId='d'}},{'Kill',{itemId='bass',eventId='k'}},{'Feed',{category='fish',eventId='z'}}}
  local q1,q2=qs[1],qs[2]
  A(#qs==9 and q1.ItemId=='worm' and q1.Need==5 and q2.ItemId=='worm' and q2.Need==5 and qs[3].ItemId=='starterRod' and qs[9].Category=='fish')
  local c0,b0,p0=d.coin,#d.containers[IB],#d.containers[BP]
  for i,s in ipairs(steps) do
    A(qs[i].Kind==s[1])
    if s[3] then
      for j=1,5 do
        A(nt(s[1],{itemId='worm',count=1,eventId=s[2]..j}) and q().step==(j<5 and i or i+1) and (j==5 or q().count==j))
        if i==2 and j==3 then rc();A(q().step==2 and q().count==3) end
      end
      if i==2 then for _,r in ipairs({'PickBait','Feed','CastWater','Kill'}) do A(not nt(r,{itemId='worm',count=5,eventId='o'..r})) end A(q().step==3) end
    elseif s[1]=='Land' then A(w:landing('bass',1,1701) and q().step==i+1)
    else A(nt(s[1],s[2]) and q().step==i+1) end
  end
  d=D.data;A(d.coin==c0 and #d.containers[IB]==b0 and #d.containers[BP]==p0 and not next(d.weapons))
  C.Debug={Enabled=false};local f,pr=R'server.rules.player_data'.new({UserId=1,SetAttribute=np},np),nil;f:init()
  local fd=f.data;local fc=fd.containers;A(fd.coin==0 and #fc[IB]==0 and #fc[BP]==0 and not next(fd.Bait) and not next(fd.weapons))
  for _,x in ipairs(C.Shop.Catalog or {}) do if x.itemKey==C.Items.Id.StarterRod then pr=x.price break end end
  local wp0=C.Interact.Fisherman.BaitPrice[C.Items.Id.Worm];A(pr==5 and wp0==1 and pr==fd.coin+5*wp0);C.Debug=sv[1]
  local sent,root,st,wr={},E.node({Name='UIRoot'}),CS.new();local c=function(n) return root:FindFirstChild(n,true) end
  vw=RV.mount(root,st,{services={get_device_resolution=function() return {x=1920,y=1080} end,open_modal=function(i,p) wr:open_modal(i,p) end,close_modal=function(i) wr:close_modal(i) end,send_story=function(p) sent[#sent+1]=p end},hud={MV.spec()},modals={story=SV.modal_spec()},create_node=function(k,p) p=p or {};p.Kind,p.TouchEnabled=k,k=='EUIButton';return E.node(p) end})
  local rs=function() w:clear_events();w:request('RequestStory');return lr('StoryNotice') end
  C.Story.StoryId=nil;local n=rs()
  A(n and n.read_key=='opening' and #n.title>0 and #n.lines>0 and not n.title:find('TODO',1,true) and not n.lines[1]:find('TODO',1,true))
  wr:ingest_event('StoryNotice',n);local ml,sk=c('LabelMessage'),c('BtnDialogueSkip')
  A(c('ScreenStory') and #c('DialogueTitle').Text>0 and #c('DialogueBody').Text>0 and (ml and ml.Text or '')=='' and sk)
  E.click(sk);A(sent[1].action=='read' and sent[1].read_key=='opening');w:request('StoryRead',sent[1])
  local sr=lr('StoryState');A(sr and sr.read);wr:ingest_event('StoryState',sr);A(not c('ScreenStory') and D.extra.story.read.opening)
  rc();A(not rs())
  local snap=ZF.snapshot(C);A(#C.Zones==7)
  local nm=function(id) local a=type(id)=='string' and id:match('^achievement%.(.+)$');return a and C.Achievements[a].Name or C.Items.Definitions[id].Name end
  local fz=function(tb,id) for _,r in ipairs(tb) do if r.ZoneId==id then return r end end end
  for _,z in ipairs(C.Zones) do
    local t,ex,npc=ND.describe(z.Id,snap),fz(C.Content.Exchanges,z.Id),fz(C.Interact.Fishermen,z.Id)
    A(t and #t>0 and ex and npc and t:find(z.Name,1,true))
    for _,k in ipairs({nm(ex.EliteToken),nm(npc.Exchange[ex.EliteToken]),nm(ex.BossToken),nm(npc.Exchange[ex.BossToken]),'烧烤点','抽奖'}) do A(t:find(k,1,true)) end
  end
  local sid,calls,nts,now,p='s',0,{},100,{UserId=1};C.Story.StoryId=sid
  local dt,sg={Player=p,inited=true,extra={story={read={}}}},E.Signal();local rd=function() return dt.extra.story.read.opening end
  local s=setmetatable({States={},requested={},player_data={get_data_inst=function() return dt end},Save={next_operation=function() return {id='1:1'} end,execute=function(_,_,dd,_,fn,dn) local r=fn(dd);if dn then dn(true,r) end return true end},service={OnStoryStart=sg,OnStoryEnd=sg,OnStorySkip=sg,StartStory=function(_,tg,x) calls=calls+1;A(tg==p and x==sid);return true end},players_service={GetPlayers=function() return {p} end},World={GetServerTime=function() return now end},remote={get_re=function(_,x) return {FireClient=function(_,_,pl) nts[x]=nts[x] or {};nts[x][#nts[x]+1]=pl end} end}},{__index=R'server.gameplay.player_tree.story'})
  local sp=function() return s.States[1].phase end;s:begin(p);A(calls==1 and sp()=='pending' and not rd())
  now=now+C.Story.StartTimeoutSec+1;s:update();A(sp()=='fallback' and #nts.StoryNotice==1 and not rd())
  s.States[1]=nil;s:begin(p);s:on_signal('OnStoryStart',p,sid);A(sp()=='started');s:on_signal('OnStorySkip',p,sid);A(rd())
  local iid,PF,NR,AD1,NO=C.Survival.AdrenalineItemId,'PlaceholderFlow','不发放真实付费权益','adrenaline1','not_open'
  local chk=function(g,k,nr) local r=lr();A(r.action==PF and (not g or r.goodsId==g) and (not k or r.kind==k) and (not nr or tostring(r.notice):find(NR,1,true)));return r end
  C.Debug.Enabled,ph.Enabled=true,true;local o=cp.Offers[1];A(pa({action='OpenCoinShop'}))
  local pg=lr();A(pg.ok and pg.action=='CoinShop' and pg.offers[1].goodsId==o.goodsId and pg.offers[1].coin==o.price*sv[8])
  cp.CoinPerUnit,o.goodsId=250,'f.c';A(pa({action='BuyCoin',goods=o.key,seq=1}));local fl=chk('f.c');A(fl.open and fl.coin==o.price*250 and rp())
  for _,id in ipairs({sv[10],'f.a'}) do ph.Ads.revive=id;A(ad());chk(id,'ad');A(rp()) end
  local cfg={Fish={b={Id='b',Tier='normal',BaseWeight=2,Health=40,Price=10},f={Id='f',Tier='boss',BaseWeight=80,Health=500,VisualColor={1,2,3,255}}},Items={Definitions={b={Name='鲈',Type='食物',Price=10,EatPercent=15},r={Name='竿',Type='鱼竿',Price=5,ReelPower=1},fr={Name='正',Type='鱼竿',Price=99,Icon='f://9'}}}}
  PA.apply(cfg);local df=cfg.Items.Definitions;local fb,ib,sr0,fc0=cfg.Fish.b,df.b,df.r,cfg.Fish.f.VisualColor
  A(fb.VisualColor and ib.Icon and sr0.Visual and fb.BaseWeight==2 and fb.Health==40 and ib.Price==10 and ib.EatPercent==15 and sr0.Price==5 and sr0.ReelPower==1 and df.fr.Icon=='f://9' and fc0[1]==1 and fc0[4]==255)
  local buy=function(sq) return pa({action='Purchase',goods=AD1,seq=sq}) end
  local c1,coin0=D:item_count(iid),D.data.coin;A(buy(2));chk(nil,nil,true);A(rp() and D:item_count(iid)==c1 and D.data.coin==coin0)
  A(ad());chk(nil,nil,true);A(rp());w.failRecordReads=true;w:request('RecordsRequest',{fishId='bass',seq=1});A(lr('RecordsState').state=='unavailable')
  C.Debug.Enabled,ph.Enabled,ph.AllowInPublish=false,true,false;local cb,br=wp:can_purchase(P,AD1);A(not cb and br==NO and buy(3))
  local pr2=lr();A(not pr2.ok and pr2.reason==NO and not wp:has_flow(P));local ao,ar=ad(function() error('no') end);A(not ao and ar==NO and not wp:has_flow(P))
end
describe('17',function()
  after_each(function()
    if vw then vw:dispose() end;if w then w:tear_down() end;local ph=C.Platform.Placeholder;local cp=ph.CoinPage
    C.Debug,C.Debug.Enabled,C.Story.StoryId,_G.Vector2,_G.Color,ph.Enabled,ph.AllowInPublish,cp.CoinPerUnit,cp.Offers[1].goodsId,ph.Ads.revive=table.unpack(sv,1,10)
    w,vw=nil,nil
  end)
  it('17-01 17-02 17-03 17-04 17-05 17-06 17-07 17-08 17-09 17-10 17-11 17-12 17-13 17-14 17-15 17-16 17-19 17-20 17-21 17-22',run)
end)