local R,A=require,assert
local C,Host=R'common.rules.game_cfg',R'tests.support.shop_feed_host'
local S=C.Shop;local ST,SG,LP,S1,FA1=S.Stands,S.Goods,S.list_for_page,S.Stands[1],C.Interact.Fishermen[1].AnchorNames[1]
local h,ov3
describe('7',function()
after_each(function() if h then h:shutdown() end;_G.Vector3,h=ov3,nil end)
it('7-01 7-02 7-03 7-04 7-05 7-06 7-07 7-08 7-09 7-10 7-12 7-13 7-14 7-15 7-18 7-19 7-20 7-21 7-22 7-23 7-24',function()
ov3=rawget(_G,'Vector3');_G.Vector3={New=function(x,y,z) return {x=x,y=y,z=z} end}
local bt,sx,sn,g2={},nil,{},nil
for _,n in ipairs(C.Interact.Fishermen) do for k,p in pairs(n.Exchange or {}) do if type(p)=='string' then bt[p]=true;sx=sx or {a=n.AnchorNames[1],t=k,b=p} end end end
A(sx and #C.Zones==#ST and #SG==50);A.same({'钓具','武器','升级','金币'},S.Pages)
for _,r in ipairs(SG) do
local n,m=r.Number,r.MinStandLevel;A((not r.ItemId or not bt[r.ItemId]) and n~=27 and not sn[n] and m>=1 and m<=#ST and r.Price>0)
sn[n]=true;if not g2 and m==2 and not r.Upgrade and r.ItemId then g2=r end
end
for _,lv in ipairs({1,2,7}) do for _,pg in ipairs({'钓具','武器','升级'}) do local old=false;for _,g in ipairs(LP(lv,pg)) do A(g.MinStandLevel<=lv);if lv>=2 then if g.MinStandLevel==lv then A(not old) else old=true end end end end end
h=Host.start();local A1,SA=S1.AnchorName,'ShopAction'
local p,d=h:join(7010,A1,function(x) A(x:add_item('bass',1));x:select_slot(1) end)
local dc,mv=function() return d.data.coin end,function(a) local q=h.anchors[a].Position;p.Character.Position={x=q.x,y=0,z=q.z} end
local fd,by,rj=function(pl) return h:act(pl or p,'InteractAction',{target='fisherman',action='Feed'}) end,function(n) return h:act(p,SA,{action='Buy',number=n}) end,function() h:leave(p);d=h:rejoin(p) end
for _,b in ipairs({'Sell','Feed','SellAllFish'}) do A(not h:act(p,SA,{action=b})) end
mv(FA1);A(fd().coins>0 and d:item_count'bass'==0)
A(d:add_item'starterRod' and d:add_item'starterRod');d:select_slot(1);A(fd().ok and d:add_item'item135')
for i,e in pairs(d.data.containers[C.Items.ContainerId.ItemBar]) do if e and e.itemId=='item135' then d:select_slot(i) break end end
A(fd().ok);mv(A1);A(d:add_coin(5000,nil,'t'))
local row,u;for _,r in ipairs(SG) do if r.Number==13 then row=r elseif r.Number==51 then u=r end end
local rn,un=row.Number,u.Number;A(by(g2.Number).reason=='item')
local cs=dc();local r1=h:send(p,SA,{action='Buy',number=rn,seq=10});local ec,cnt=cs-row.Price,r1.itemAfter
A(r1.ok and dc()==ec and r1.operation);local dup=h:send(p,SA,{action='Buy',number=rn,seq=10});A((not dup or dup.coinAfter==ec) and d.data.Bait[row.ItemId]==cnt)
rj();A(dc()==ec);local rep=h:send(p,SA,{action='Buy',number=rn,operation=r1.operation});A(rep and rep.ok and dc()==ec and d.data.Bait[row.ItemId]==cnt)
local b0,p0=d:item_bar_capacity(),d:backpack_capacity()
A(by(un).ok and d:shop_upgrade_level(u.Upgrade.kind)==u.Upgrade.level and by(un).reason=='limit')
A(h:act(p,SA,{action='UpgradeStorage'}).ok and d:item_bar_capacity()==b0+1 and d:backpack_capacity()==p0+5)
rj();A(d:purchase_count(un)==1 and d.data.upgrade_level==1 and by(un).reason=='limit')
mv(ST[2].AnchorName);A(by(g2.Number).ok and by(rn).ok and h.snapshots[p.UserId].coin==dc())
local fe,bf=C.Ferry.Routes[1].Return.Price,dc();A(d:spend_coin(fe,nil,'ferry:return') and dc()==bf-fe)
local p2,d2=h:join(7120,sx.a,function(x) A(x:add_item(sx.t));x:select_slot(1) end)
A(fd(p2).exchange.to==sx.b and d2:item_count(sx.b)==1 and C.Blindbox.Currency=='金豆' and C.Platform.BeanCurrency=='金豆')
end)
end)