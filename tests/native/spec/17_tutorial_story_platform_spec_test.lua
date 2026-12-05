local R,A=require,assert
local C,ND,PA,EW,ZF=R'common.rules.game_cfg',R'common.rules.npc_dialogue',R'common.cfg.placeholder_assets',R'tests.support.economy_world',R'tests.support.zone_fixtures'
local np,w,sv=function() end
describe('17',function()
after_each(function() if w then w:tear_down() end;local p=C.Platform.Placeholder;local c=p.CoinPage;C.Debug,C.Debug.Enabled,C.Story.StoryId,p.Enabled,p.AllowInPublish,c.CoinPerUnit,c.Offers[1].goodsId,p.Ads.revive=table.unpack(sv,1,8);w=nil end)
it('17-01 17-02 17-03 17-04 17-05 17-06 17-07 17-08 17-09 17-10 17-11 17-12 17-13 17-14 17-15 17-16 17-19 17-20 17-21 17-22',function()
local ph,W,B,OP=C.Platform.Placeholder,'worm','bass','opening'
local cp=ph.CoinPage
sv={C.Debug,C.Debug.Enabled,C.Story.StoryId,ph.Enabled,ph.AllowInPublish,cp.CoinPerUnit,cp.Offers[1].goodsId,ph.Ads.revive}
w=EW.new();local P,D,wp=w.player,w.data,w.platform
local IB,BP=C.Items.ContainerId.ItemBar,C.Items.ContainerId.Backpack
local X,L,M,Q=function() w:persist_ready();w:reconnect();P,D=w.player,w.data end,function(n) return w:last_result(n or 'PlatformResult') end,function(a,g,q) return w:platform_action({action=a,goods=g,seq=q}) end,function() return wp:resolve_placeholder(P,'cancel') end
local ct=D.data.containers;local c0,b0,p0=D.data.coin,#ct[IB],#ct[BP];A(#C.Quest.Steps==9)
for i,s in ipairs({{'PickBait',1},{'Feed',1},{'Buy','starterRod'},{'EquipBait',W},{'CastWater'},{'Land'},{'DropShore',B},{'Kill',B},{'Feed',nil,'fish'}}) do
local k=s[1];A(C.Quest.Steps[i].Kind==k)
if s[2]==1 then
for j=1,5 do A(w:notify(k,{itemId=W,count=1,eventId=i..j}));if i==2 and j==3 then X();A(D.extra.quest.step==2 and D.extra.quest.count==3) end end
if i==2 then A(not w:notify('Kill',{itemId=W,count=5,eventId='ok'})) end
elseif k=='Land' then A(w:landing(B,1,1701))
else A(w:notify(k,{itemId=s[2],category=s[3],eventId='e'..i})) end
A(D.extra.quest.step==i+1)
end
ct=D.data.containers;A(D.data.coin==c0 and #ct[IB]==b0 and #ct[BP]==p0 and not next(D.data.weapons))
C.Debug={Enabled=false};local f=R'server.rules.player_data'.new({UserId=1,SetAttribute=np},np);f:init()
local fd=f.data;A(fd.coin==0 and #fd.containers[IB]==0 and #fd.containers[BP]==0 and not next(fd.Bait) and not next(fd.weapons))
local pr;for _,x in ipairs(C.Shop.Catalog) do if x.itemKey=='starterRod' then pr=x.price break end end
A(pr==5 and C.Interact.Fisherman.BaitPrice[W]==1);C.Debug,C.Story.StoryId=sv[1],nil
local Y=function() w:clear_events();w:request('RequestStory');return L('StoryNotice') end
local n=Y();A(n and n.read_key==OP and not n.title:find('TODO',1,true))
w:request('StoryRead',{action='read',read_key=OP});A(L('StoryState').read and D.extra.story.read[OP]);X();A(not Y())
local snap=ZF.snapshot(C);A(#C.Zones==7)
for _,z in ipairs(C.Zones) do local t=ND.describe(z.Id,snap);A(t:find(z.Name,1,true) and t:find('烧烤点',1,true) and t:find('抽奖',1,true)) end
local p={UserId=1};C.Story.StoryId='s'
local s=setmetatable({States={[1]={player=p,read_key=OP,storyId='s',phase='started'}},remote={get_re=function() return {FireClient=np} end}},{__index=R'server.gameplay.player_tree.story'})
s:on_signal('OnStorySkip',p,'s');A(s.States[1].phase=='read')
local iid,NO,NR=C.Survival.AdrenalineItemId,'not_open','不发放真实付费权益'
C.Debug.Enabled,ph.Enabled=true,true;local o=cp.Offers[1];A(M('OpenCoinShop') and L().offers[1].coin==o.price*sv[6])
cp.CoinPerUnit,o.goodsId=250,'f.c';A(M('BuyCoin',o.key,1) and L().coin==o.price*250 and Q())
ph.Ads.revive='f.a';A(wp:show_ad(P,'revive','revive',np) and L().notice:find(NR,1,true) and Q())
local cfg={Fish={b={Id='b',Tier='normal',Health=40}},Items={Definitions={b={Name='鲈',Type='食物'},r={Name='竿',Type='鱼竿',Icon='f://9'}}}}
PA.apply(cfg);A(cfg.Fish.b.VisualColor and cfg.Items.Definitions.b.Icon and cfg.Items.Definitions.r.Icon=='f://9')
local c1,cn0=D:item_count(iid),D.data.coin;A(M('Purchase','adrenaline1',2) and L().notice:find(NR,1,true) and Q() and D:item_count(iid)==c1 and D.data.coin==cn0)
w.failRecordReads=true;w:request('RecordsRequest',{fishId=B,seq=1});A(L('RecordsState').state=='unavailable')
C.Debug.Enabled,ph.AllowInPublish=false,false;local cb,br=wp:can_purchase(P,'adrenaline1');A(not cb and br==NO and M('Purchase','adrenaline1',3) and L().reason==NO)
local ao,ar=wp:show_ad(P,'revive','revive',np);A(not ao and ar==NO)
end)
end)