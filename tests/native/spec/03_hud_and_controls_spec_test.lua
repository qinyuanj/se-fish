-- 3-01 3-02 3-03 3-04 3-17 3-18
local Eui,G=require("tests.support.eui_double"),require("common.rules.game_cfg")
local Layout,Store,Root,Spoke=require("client.rules.main_hud_layout"),require("client.store.client_store"),require("client.views.root"),require("common.packages.spoke.api")
local V=function(n) return require("client.views."..n) end
local ok,eq,same=assert,assert.equals,assert.same
local RES,NO=function() return {x=1920,y=1080} end,function() end
local V3=function(x,y,z) return {x=x,y=y,z=z} end
local function f(r,n) return r:FindFirstChild(n,true) end
local function mount(hud,modals)
  local st,w=Store.new({initial_now=100}); local root,nd,all=Eui.node({Name="UIRoot"}),{},{}
  local svc=setmetatable({get_device_resolution=RES,open_modal=function(id,pl) w:open_modal(id,pl) end,set_menu_tab=function(t) w:open_modal("menu",{tab=t}) end,close_modal=function() w:close_modal() end,aim_direction=function() return V3(0,0,1) end},{__index=function() return NO end})
  local v=Root.mount(root,st,{hud=hud,modals=modals,services=svc,create_node=function(k,p)
    p=p or {}; local n=Eui.node({Name=p.Name,Kind=k,Parent=p.Parent,Visible=p.Visible~=false,Text=p.Text or p.ButtonText or "",TouchEnabled=p.TouchEnabled})
    if k=="EUIButton" then n.OnTouchMoved,n.OnTouchCanceled=Eui.Signal(),Eui.Signal() end
    for key,val in pairs(p) do if key~="Parent" and key~="Name" then n[key]=val end end
    if n.Name then nd[n.Name]=n end; all[#all+1]=n; return n
  end})
  ok(not v.root.fault); return root,v,w,nd,all
end
describe("§03",function()
  local sv,ks={},{"Vector2","Vector3","Vector4","Quaternion","Enums","Color"}
  before_each(function()
    for _,k in ipairs(ks) do sv[k]=rawget(_G,k) end; sv.d=G.Debug and G.Debug.Enabled
    local mk=function(x,y,z,w) return {x=x,y=y,z=z,w=w} end
    _G.Vector2,_G.Vector3,_G.Vector4,_G.Quaternion={New=mk},{New=V3},{New=mk},{New=mk,Identity=function() return mk(0,0,0,1) end}
    _G.Enums={SkeletalSocketType={Spine="Spine"}}; _G.Color={New=function(...) return {...} end}
    if G.Debug then G.Debug.Enabled=false end
  end)
  after_each(function() for _,k in ipairs(ks) do _G[k]=sv[k] end; if G.Debug then G.Debug.Enabled=sv.d end end)
  it("3-01 3-02",function()
    local r,v,w,nd,all=mount({V("main_hud_vitals").spec({get_resolution=RES}),V("hud_menu").spec()},{menu=V("unified_menu").modal_spec({})})
    for _,vh in ipairs({{75,60,"75","60"},{100,100,"100","100"}}) do
      w:update_vitals({health=vh[1],max_health=100,hunger=vh[2],max_hunger=100})
      ok(nd.HealthBar_bg.Visible and nd.HungerBar_bg.Visible and nd.HealthBar_label.Text:find(vh[3],1,true) and nd.HungerBar_label.Text:find(vh[4],1,true))
    end
    ok(Eui.click(nd.BtnMenuEntry) and f(r,"BtnMenuTab_compendium") and Eui.click(f(r,"BtnMenuTab_mall")) and f(r,"BtnMallSubTab_blindbox") and f(r,"BtnMallSubTab_platform"))
    for _,n in ipairs(all) do if not n.Destroyed then ok(not tostring(n.Name or ""):lower():find("share",1,true) and not tostring(n.Text or ""):find("分享",1,true)) end end
    v:dispose()
  end)
  it("3-03 3-04",function()
    local bp,IBS=Spoke.State.new("t.bp",false),"ItemBarState"; local o={get_resolution=RES,backpack_open=bp}
    local r,v,w,nd=mount({V("hud_menu").spec(),V("main_hud_item_bar").spec(o),V("main_hud_equip_popups").spec(o),V("main_hud_action_buttons").spec(o),V("attack").spec({backpack_open=bp})})
    w:ingest_event(IBS,{capacity=2,weapons={item134=1,item137=1},held={kind="weapon",id="item134"},bait={worm=3},slots={[1]={itemId="tilapia",count=1}},selectedSlot=1})
    for _,k in ipairs({"WeaponBar","BaitBar","ItemBarSlot1","ItemBarSlot2","BtnMenuEntry","ItemAction2"}) do ok(nd[k]) end
    ok(f(r,"BtnAttack"))
    local rc=Layout.compute({width=1920,height=1080,itemBarSlots=2}).rects
    for _,k in ipairs({"attack_control","item_action","WeaponBar","BaitBar"}) do ok(rc[k]) end
    ok(not f(r,"BtnReload") and not f(r,"AmmoLabel"))
    w:ingest_event(IBS,{weapons={item137=1,item134=1},held={kind="weapon",id="item137"},slots={}})
    local b,l=f(r,"BtnReload"),f(r,"AmmoLabel"); ok(b and b.Visible and l and l.Text:match("^%d+/%d+$")); v:dispose()
  end)
  it("3-17 3-18",function()
    local lk=ok(loadfile("tests/support/local_link.lua"))().open()
    local p,yes=lk:join(1),function() return true end
    local rt,d=lk.lifeHost.runtime,lk:data(p); local tr=rt:get_player_tree(1)
    lk.managers.Vitals.can_eat,lk.managers.Vitals.eat=yes,yes
    local sq=0; local function act(pl) sq=sq+1; pl.seq=sq; lk:request("ItemBarAction",p,pl) end
    local function last(ch) local t=lk.sent[ch]; return t and t[#t] and t[#t].payload end
    d.data.containers.itemBar={}; ok(d:add_item("tilapia")); tr:apply_save_snapshot(d); tr:set_weapons({item134=1}); tr:set_held(nil)
    act({action="Operate",op="eat",slot=1})
    local s1,r1=tr:get_item_bar_snapshot(),last("ItemBarResult")
    same({kind="slot",id="tilapia",slot=1},s1.held); eq("tilapia",s1.slots[1].itemId); ok(r1.ok and r1.held==true)
    act({action="Operate",op="eat",slot=1}); local r2=last("ItemBarResult")
    ok(not tr:get_item_bar_snapshot().slots[1] and r2.ok and r2.held==false and r2.itemId=="tilapia")
    act({action="Operate",op="attack",weapon="item134"}); same({kind="weapon",id="item134"},tr:get_item_bar_snapshot().held)
    local calls={}
    p.Character.Position,p.Character.Rotation,p.Character.Controller.GravityEnabled=V3(0,5,0),{GetForward=function() return V3(0,0,1) end},true
    p.Character.EggyAppearance={BindAppearance=function(_,id) calls[#calls+1]="b:"..id; return 77 end,UnbindAppearance=yes,SetAppearanceByAssetId=function(_,id) calls[#calls+1]="s:"..id; return true end,ResetAppearance=yes}
    local sp,wid,gid=G.Ability.SpecialItem,nil,nil
    for id,k in pairs(sp.Items) do if k=="wings" then wid=id elseif k=="godzilla" then gid=id end end
    ok(d:add_item(wid) and d:add_item(gid)); tr:apply_save_snapshot(d)
    local sw,sg=sp.Wings.AppearanceAssetId,sp.Godzilla.AppearanceAssetId; sp.Wings.AppearanceAssetId,sp.Godzilla.AppearanceAssetId="wS","gS"
    local function has(t) for _,c in ipairs(calls) do if c==t then return true end end end
    local res,err=pcall(function()
      act({action="SelectSlot",value=1}); rt.clock:step(0.05); ok(has("b:wS")); eq("wings",last("SpecialItemState").effect)
      act({action="SelectSlot",value=2}); rt.clock:step(0.05); ok(has("s:gS")); eq("godzilla",last("SpecialItemState").effect)
    end)
    sp.Wings.AppearanceAssetId,sp.Godzilla.AppearanceAssetId=sw,sg; lk:close(); ok(res,err)
  end)
end)
