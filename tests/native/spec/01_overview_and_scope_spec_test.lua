local R,A,T=require,assert,type
local GC,EW,SFH=R'common.rules.game_cfg',R'tests.support.economy_world',R'tests.support.shop_feed_host'
local Link,ID,P=A(loadfile'tests/support/local_link.lua')(),GC.Items.Definitions,{x=241,y=6,z=0}
local function rd(p) local h=A(io.open(p,'rb'));local s=h:read'a';h:close();return s end
local function use(r,m,fn) local ok,err=pcall(fn,r);r[m](r);if not ok then error(err,0) end end
local function gd(id) for _,g in ipairs(GC.Shop.Goods or {}) do if g.ItemId==id then return g end end end
local function S(x) return T(x)=='string' end
local function F(s,k) return s:find(k,1,true) end
it('1-01/1-02/1-03/1-05/1-06/1-07/1-08/1-09/1-10/1-11/1-13',function()
  for _,c in ipairs{{'AGENTS.md','钓鱼怎么这么危险啊喂！'},{'docs/GameSpec.md','渔力全开'},{'GLOSSARY.md','钓鱼怎么这么危险啊喂！'}} do A(F(rd(c[1]),c[2])) end
  local src,sw=rd'server/main.lua',rd'docs/acceptance/production-switches.md'
  A(F(src,'ServerRuntime') and not F(src,'singleplayer') and F(src,'PlatformHost') and F(src,'platform = PlatformHost') and (F(sw,'Platform') or F(sw,'平台')))
  local rods={[1]=true}
  for _,g in ipairs(GC.Shop.Goods or {}) do local d=g.ItemId and ID[g.ItemId];if d and d.Type=='鱼竿' and d.Level then A(g.Price>0);rods[d.Level]=true end end
  for i=1,7 do A(rods[i]) end
  A(#(GC.Content.Exchanges or {})==7)
  for i,c in ipairs(GC.Content.Exchanges) do A(S(c.EliteToken) and S(c.BossBait) and S(c.BossToken) and (i==7 or S(c.Result))) end
  for _,r in pairs(GC.Platform.Goods or {}) do local d=r.itemId and ID[r.itemId];if d then A(d.Type~='鱼竿' and d.Type~='过关道具') end end
  use(Link.open(),'close',function(l)
    local function j(u) return l:join(u,{position=P}) end
    local p1,p2=j(1001),j(1002);local d1,d2=l:data(p1),l:data(p2)
    A(l:hit(p2,p1,'weapon',40));d1:add_coin(500);A(d1:add_item('carp',1.2))
    A(p1.Character.Controller.Health==GC.Vitals.MaxHealth-40 and p2.Character.Controller.Health==GC.Vitals.MaxHealth and d1.data.coin==500 and d2.data.coin==0 and d1:item_count'carp'==1 and d2:item_count'carp'==0)
    l:Squad(p1,{action='Invite',targetUserId=p2.UserId});l:Squad(p2,{action='Accept'})
    local function sq() return l.managers.Squad:same_squad(p1,p2) end
    A(sq() and not l:hit(p1,p2,'weapon',10) and l:Loot('carp',P));local sn=l:loot_snapshot();A(#sn==1 and sn[1].itemId=='carp')
    local ex={};for i=1,8 do ex[i]=j(1100+i) end
    A(l:count()==10 and #l:loot_snapshot()==1 and sq())
    for _,i in ipairs{2,5,7} do A(l:leave(ex[i])) end
    A(l:count()==7 and #l:loot_snapshot()==1 and sq() and l:data(p1) and l:data(p2))
  end)
  use(SFH.start(),'shutdown',function(h)
    local function buy(p,n,q) return h:act(p,'ShopAction',{action='Buy',number=n,seq=q}) end
    local g=A(gd'shrimpRod');local v=GC.Items.sale_price('item102',1.5);A(v>=g.Price)
    local p,d=h:join(1061,GC.Shop.Stands[2].AnchorName,function(x) A(x:add_coin(v,nil,'fish-sale')) end)
    local c0,r=d.data.coin,buy(p,g.Number);A(r and r.ok and d.data.coin==c0-g.Price and d:item_count'shrimpRod'>=1)
    local g2=A(gd'starterRod');local p2,d2=h:join(1091,GC.Shop.Stands[1].AnchorName,function(x) A(x:add_coin(200,nil,'test')) end)
    local c2,n2=d2.data.coin,d2:item_count'starterRod';local r1=buy(p2,g2.Number,99);A(r1 and r1.ok);buy(p2,g2.Number,99)
    A(d2.data.coin==c2-g2.Price and d2:item_count'starterRod'==n2+1)
  end)
  GC.Platform.Goods.adrenaline1.goodsId='goodsAdr1';local iid=GC.Survival.AdrenalineItemId
  for _,c in ipairs{{'success',true,nil,1},{'fail',false,'fail',0}} do
    use(EW.new(),'tear_down',function(w) A(w:platform_action{action='Purchase',goods='adrenaline1',seq=1});w:resolve_platform(c[1]);local res=w:last_result'PlatformResult';A(T(res)=='table' and res.ok==c[2] and (not c[3] or res.reason==c[3]) and w.data:item_count(iid)==c[4]) end)
  end
end)
