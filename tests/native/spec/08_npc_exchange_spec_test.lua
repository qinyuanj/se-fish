local R,ok=require,assert
local G,H,ZF=R"common.rules.game_cfg",R"tests.support.shop_feed_host",R"tests.support.zone_fixtures"
local I,B0,BG,FM,MS=G.Items,G.Items.ContainerId.ItemBar,G.Items.ContainerId.Backpack,G.Interact.Fisherman,G.Interact.Fishermen
local GH,EH,ST,TL,DK="garHead","eelHead","shrimpTicket","tilapia","duck"
describe("§08",function()
local h,sv,ou
after_each(function() if sv then sv.UpdateAsync=ou end;if h then h:shutdown() end end)
it("8-01 8-02 8-03 8-04 8-05 8-06 8-07 8-08 8-09 8-10 8-26 8-27",function()
h=H.start{zone_snapshot=ZF.snapshot(G)};local p,d,q=h:join(1,MS[1].AnchorNames[1]);q=0;local x=d.data
local B,cn,ad,sl=function() return x.containers[B0] end,function() return x.coin end,function(i) return d:add_item(i) end,function(i) return d:select_slot(i) end
local R0=function() x.containers[B0],x.containers[BG],x.coin,x.selected_slot,x.selected_bait={},{},0,nil,nil end
local st=function(z,o) local c=h.anchors[MS[z].AnchorNames[1]].Position;p.Character.Position={x=c.x+(o or 1),y=c.y,z=c.z} end
local F=function(e) e=e or {};e.target,e.action="fisherman","Feed";if not (e.seq or e.operation) then q=q+1;e.seq=q end;return h:send(p,"InteractAction",e) end
local S,C,ex,b1=function(i,n) for _=1,n or 1 do ok(ad(i)) end;ok(sl(1)) end,function(i) return d:item_bar_item_count(i) end,function(r,a,b) ok(r.ok and r.exchange.from==a and r.exchange.to==b) end,function() return B()[1].itemId end
local ck=function(a,b) R0();S(a,2);ex(F(),a,b);ok(C(a)==1 and C(b)==1 and cn()==0) end
R0();st(1);S"carp";st(1,FM.Radius+FM.Slack+1.5);ok(#G.Zones==7 and #MS==7 and FM.Radius==5 and not F() and C"carp"==1 and cn()==0)
st(1,4.5);ok(F().ok and C"carp"==0 and cn()==G.Fish.carp.BasePrice)
R0();x.Bait.worm=3;ok(d:select_bait"worm");local r=F();d:select_bait(nil);ok(r.ok and r.category=="bait" and cn()==1 and x.Bait.worm==2)
R0();S"normalRod";ok(F().ok and cn()==I.sale_price"normalRod" and C"normalRod"==0)
B()[1]={itemId="item137",count=1};ok(sl(1) and F().ok and C"item137"==0)
R0();ok(ad(TL) and ad(TL) and ad(GH));x.selected_slot=nil;ok(x.containers[BG][1].itemId==GH and F().reason=="nothing" and C(ST)==0 and cn()==0)
R0();x.Bait.worm=4;S(EH);ok(d:select_bait"worm");r=F();ex(r,EH,DK);ok(not r.coins and cn()==0 and C(DK)==1 and x.Bait.worm==4)
R0();S(GH);B()[1].cooked=1.5;B()[1].saved={k=1.5};r=F();ok(r.ok and not r.exchange and C(ST)==0 and cn()==I.sale_price(GH,nil,1.5) and #G.Content.Exchanges==7)
for z,ch in ipairs(G.Content.Exchanges) do local a,b,c,e=ch.EliteToken,ch.BossBait,ch.BossToken,ch.Result;st(z);ck(a,b)
if z<7 then ck(c,e) else R0();S(c,2);r=F();ok(r.ok and C(c)==1 and c=="item112" and e=="achievement.final" and r.achievement=="final" and d.extra.achievements.final and sl(2) and F().reason=="already-completed" and C"item112"==1) end end
R0();st(1);S(GH);while ad(TL) do end;ok(F().ok and C(GH)==0 and C(ST)==1 and b1()==ST)
R0();S(EH);local m=getmetatable(d).__index;local og=m.can_grant;m.can_grant=function() return false,"full" end
r=F();m.can_grant=og;ok(r.reason=="full" and C(EH)==1 and C(DK)==0 and b1()==EH)
R0();S(GH,2);r=F{seq=100};ok(r.ok and sl(2));F{seq=100};ok(C(GH)==1 and C(ST)==1)
h:leave(p);d=h:rejoin(p);x=d.data;ok(sl(b1()==GH and 1 or 2) and F{operation=r.operation}.ok and C(GH)==1 and C(ST)==1)
R0();S(EH);sv=h.save.Store;ou=sv.UpdateAsync;sv.UpdateAsync=function() error"f" end;r=F();ok(not (r and r.ok) and b1()==EH and C(DK)==0)
end)
end)
