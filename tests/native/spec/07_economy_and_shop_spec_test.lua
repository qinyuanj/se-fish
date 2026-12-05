local R,A=require,assert
local C,Host,EW,CS,RV,SV,E=R'common.rules.game_cfg',R'tests.support.shop_feed_host',R'tests.support.economy_world',R'client.store.client_store',R'client.views.root',R'client.views.shop',R'tests.support.eui_double'
local S=C.Shop;local ST,SG,LP,S1,FA1=S.Stands,S.Goods,S.list_for_page,S.Stands[1],C.Interact.Fishermen[1].AnchorNames[1]
local h,w,rt,ov3,ov2
local function run()
  ov3,ov2=rawget(_G,'Vector3'),rawget(_G,'Vector2')
  _G.Vector3={New=function(x,y,z) return {x=x,y=y,z=z} end};_G.Vector2={New=function(x,y) return {x=x,y=y} end}
  local baits,smx,vp,sn,sa,g2={},nil,{['钓具']=true,['武器']=true,['升级']=true},{},{},nil
  for _,npc in ipairs(C.Interact.Fishermen) do for tk,pr in pairs(npc.Exchange or {}) do if type(pr)=='string' then baits[pr]=true;smx=smx or {a=npc.AnchorNames[1],tk=tk,b=pr} end end end
  A(smx and #C.Zones==#ST and #SG==50);A.same({'钓具','武器','升级','金币'},S.Pages)
  for _,r in ipairs(SG) do
    local n,m=r.Number,r.MinStandLevel
    A((not r.ItemId or not baits[r.ItemId]) and n~=27 and not sn[n] and n==math.floor(n) and n>=1 and vp[r.Page] and m>=1 and m<=#ST and r.Price>0 and r.PurchaseLimit>=0)
    sn[n]=true;if not g2 and m==2 and not r.Upgrade and r.ItemId then g2=r end
  end
  for lv,st in ipairs(ST) do
    A(lv==st.Level and not sa[st.AnchorName]);sa[st.AnchorName]=true
    for _,pg in ipairs({'钓具','武器','升级'}) do
      local list,exp,old=LP(lv,pg),0,false
      for _,g in ipairs(SG) do if g.Page==pg and g.MinStandLevel<=lv then exp=exp+1 end end;A(exp==#list)
      for _,g in ipairs(list) do local gm=g.MinStandLevel;A(gm<=lv);if lv>=2 then if gm==lv then A(not old) else old=true end end end
      if lv>=2 then local ag=LP(lv,pg);A(#list==#ag);for i,g in ipairs(list) do A(g.Number==ag[i].Number) end end
    end
  end
  A(g2);h=Host.start();local A1,SA=S1.AnchorName,'ShopAction'
  local p,d=h:join(7010,A1,function(x) A(x:add_item('bass',1.0));x:select_slot(1) end)
  local dc,gd,mv=function() return d.data.coin end,function(num) for _,r in ipairs(SG) do if r.Number==num then return r end end end,function(a) local q=h.anchors[a].Position;p.Character.Position={x=q.x,y=0,z=q.z} end
  local feed,buy,upg,rj=function(pl) return h:act(pl or p,'InteractAction',{target='fisherman',action='Feed'}) end,function(n) return h:act(p,SA,{action='Buy',number=n}) end,function() return h:act(p,SA,{action='UpgradeStorage'}) end,function() h:leave(p);d=h:rejoin(p) end
  local fok=function() local r=feed();A(r.ok and r.coins>0);return r end
  local c0=dc();for _,bad in ipairs({'Sell','Feed','SellAllFish'}) do A(not h:act(p,SA,{action=bad})) end
  A(dc()==c0 and d:item_count('bass')==1);mv(FA1);local fr=fok();A(fr.coinAfter==dc() and d:item_count('bass')==0)
  A(d:add_item('starterRod') and d:add_item('starterRod'));d:select_slot(1);fok();A(d:add_item('item135'))
  for idx,e in pairs(d.data.containers[C.Items.ContainerId.ItemBar]) do if e and e.itemId=='item135' then d:select_slot(idx) break end end
  fok();mv(A1);A(d:add_coin(5000,nil,'t'))
  local row,u=gd(13),gd(51);local rn,un,uk,ulv=row.Number,u.Number,u.Upgrade.kind,u.Upgrade.level
  local sb,ul=function(ex) local t={action='Buy',number=rn};for k,v in pairs(ex) do t[k]=v end return h:send(p,SA,t) end,function() return d:shop_upgrade_level(uk) end
  local den=buy(g2.Number);A(not den.ok and den.reason=='item')
  local cs=dc();local r1=sb({seq=10});local expc,cnt=cs-row.Price,r1.itemAfter
  A(r1.ok and r1.coinBefore==cs and r1.coinAfter==expc and dc()==expc and r1.operation)
  local dup=sb({seq=10});A((dup==nil or (dup.ok and dup.coinAfter==expc)) and dc()==expc and d.data.Bait[row.ItemId]==cnt)
  rj();A(dc()==expc);local rep=sb({operation=r1.operation});A(rep and rep.ok and dc()==expc and d.data.Bait[row.ItemId]==cnt)
  A(u.PurchaseLimit==1 and u.Upgrade);local b0,bp0,l0=d:item_bar_capacity(),d:backpack_capacity(),d.data.upgrade_level or 0
  A(buy(un).ok);local ca,la=dc(),ul();A(la==ulv)
  local r2=buy(un);A(not r2.ok and r2.reason=='limit' and dc()==ca and ul()==la)
  local ur=upg();local sn0=h.snapshots[p.UserId]
  A(ur.ok and ur.coinBefore==ca and ur.coinAfter==dc() and sn0 and sn0.upgrade_level==l0+1 and sn0.slotCount==b0+1 and C.Items.BackpackSlotsPerUpgrade==5 and sn0.backpackCount==bp0+5 and d:item_bar_capacity()==b0+1 and d:backpack_capacity()==bp0+5)
  local lu=function() return LP(S1.Level,'升级') end;local lb=lu();rj();A(d:purchase_count(un)==1 and d.data.upgrade_level==1 and ul()==ulv)
  local ag=buy(un);A(not ag.ok and ag.reason=='limit')
  local la2=lu();A(#lb==#la2);for i,r in ipairs(lb) do A(r.Number==la2[i].Number) end
  mv(ST[2].AnchorName);A(buy(g2.Number).ok and buy(rn).ok)
  local rt0=C.Ferry.Routes[1];local fee=rt0.Return and (rt0.Return.Cost or rt0.Return.Price) or 10
  local bf=dc();A(fee>0 and d:spend_coin(fee,nil,'ferry:return') and dc()==bf-fee)
  local p2,d2=h:join(7120,smx.a,function(x) A(x:add_item(smx.tk));x:select_slot(1) end)
  local er=feed(p2);A(er.ok and er.exchange.from==smx.tk and er.exchange.to==smx.b and d2:item_count(smx.tk)==0 and d2:item_count(smx.b)==1)
  local st,wr=CS.new({initial_now=1000});local nts,opens={},0;rt=E.node({Name='UIRoot'});local ch=function(n) return rt:FindFirstChild(n,true) end
  RV.mount(rt,st,{modals={shop=SV.modal_spec()},hud={SV.presentation_spec()},services={close_modal=function(i) wr:close_modal(i) end,open_platform_shop=function() opens=opens+1;return false end,notify=function(t) nts[#nts+1]=t end},create_node=function(k,pr) pr=pr or {};pr.Kind,pr.TouchEnabled,pr.Visible,pr.Text=k,k=='EUIButton',pr.Visible~=false,pr.Text or pr.ButtonText or '';return E.node(pr) end})
  local ck,open_s,ibs=function(n) return E.click(ch(n)) end,function() wr:open_modal('shop',{stand=S1,bubbleKey='shop:Z1_Shop'}) end,function(c) wr:ingest_event('ItemBarState',{coin=c,slots={},backpack={},slotCount=5,backpackCount=20}) end
  ibs(9999);A(st.coin:now()==9999);open_s();mv(A1);A(buy(rn).ok)
  local snc=h.snapshots[p.UserId];A(dc()==snc.coin);wr:ingest_event('ItemBarState',snc);A(dc()==st.coin:now())
  ibs(0);local rw=ch('ShopRow1');if rw then E.click(rw) end
  local sf=ch('BtnShopCoinShortfall');A(sf and sf.Visible and E.click(sf) and opens==1)
  wr:ingest_event('ShopResult',{ok=false,reason='coin'})
  local ln=nts[#nts] or '';A(ln:find('金币不足',1,true) and ln:find('地图商店',1,true))
  A(ck('BtnShopPage4') and ck('BtnOpenPlatformShop') and opens==2 and ck('BtnShopClose') and not st.active_modal:now() and not ch('PanelShop'))
  open_s();A(ch('PanelShop') and ck('BtnShopPage1') and C.Blindbox.Currency=='金豆' and C.Platform.BeanCurrency=='金豆')
  w=EW.new();w:give_premium('item7',1.0);w:persist_ready();local wc=function() return w.data.data.coin end
  local b=wc();w.rolls={1,1,25};A(w:lottery_draw(1,1))
  local r=w:last_result('LotteryResult');A(r.ok and r.coinAfter>b and r.coinAfter==wc())
  C.Debug={Enabled=true};C.Platform.Placeholder.Enabled=true;A(w.data:add_coin(500,nil,'t'));local c1=wc()
  local rs=function() w:resolve_platform('success') end
  A(w:platform_action({action='Purchase',goods='adrenaline1',seq=1}));rs();A(wc()==c1)
  w.rolls={1,1,1};A(w:blindbox_action({action='Draw',count=1,seq=1}));rs();A(wc()==c1)
end
describe('7',function()
  after_each(function() if rt then rt:Destroy() end;if h then h:shutdown() end;if w then w:tear_down() end;_G.Vector3,_G.Vector2,h,w,rt=ov3,ov2,nil,nil,nil end)
  it('7-01 7-02 7-03 7-04 7-05 7-06 7-07 7-08 7-09 7-10 7-12 7-13 7-14 7-15 7-18 7-19 7-20 7-21 7-22 7-23 7-24',run)
end)