local R=require
local E,Ly,St,Rt,Sp=R"tests.support.eui_double",R"client.rules.main_hud_layout",R"client.store.client_store",R"client.views.root",R"common.packages.spoke.api"
local ok,NO,yes,mk=assert,function() end,function() return true end,function(x,y,z,w) return {x=x,y=y,z=z,w=w} end
local RS=function() return mk(1920,1080) end
describe("§03",function()
local sv,lk,v
after_each(function() if v then v:dispose() end;if lk then lk:close() end;_G.Vector4,_G.Quaternion,_G.Enums=sv[1],sv[2],sv[3] end)
it("3-01 3-02 3-03 3-04 3-17 3-18",function()
sv={rawget(_G,"Vector4"),rawget(_G,"Quaternion"),rawget(_G,"Enums")}
lk=ok(loadfile"tests/support/local_link.lua")().open()
_G.Vector4,_G.Quaternion,_G.Enums={New=mk},{New=mk,Identity=function() return mk(0,0,0,1) end},{SkeletalSocketType={Spine="Spine"}}
local s,w=St.new();local r,bp=E.node{Name="R"},Sp.State.new("b",false)
local V,F=function(n) return R("client.views."..n) end,function(n) return r:FindFirstChild(n,true) end
local o,IB,TL,W1,W2,B,M={get_resolution=RS,backpack_open=bp},"ItemBarState","tilapia","item134","item137","BtnMenu","BtnMallSubTab_"
local h={V"hud_menu".spec(),V"attack".spec{backpack_open=bp}};for n in ("vitals item_bar equip_popups action_buttons"):gmatch"%S+" do h[#h+1]=V("main_hud_"..n).spec(o) end
v=Rt.mount(r,s,{hud=h,modals={menu=V"unified_menu".modal_spec{}},services=setmetatable({get_device_resolution=RS,open_modal=function(i,p) w:open_modal(i,p) end,set_menu_tab=function(t) w:open_modal("menu",{tab=t}) end},{__index=function() return NO end}),create_node=function(k,p) p=p or {};local n=E.node(p);n.Kind,n.Text,n.OnTouchMoved,n.OnTouchCanceled=k,p.Text or p.ButtonText or "",E.Signal(),E.Signal();for a,b in pairs(p) do n[a]=b end;local t=(n.Name or "")..(n.Text or "");ok(not t:lower():find"share" and not t:find"分享");return n end})
w:update_vitals{health=75,max_health=100,hunger=60,max_hunger=100};ok(not v.root.fault and F"HealthBar_label".Text:find"75" and F"HungerBar_label".Text:find"60" and E.click(F(B.."Entry")) and F(B.."Tab_compendium") and E.click(F(B.."Tab_mall")) and F(M.."blindbox") and F(M.."platform"))
w:ingest_event(IB,{capacity=2,weapons={[W1]=1,[W2]=1},held={kind="weapon",id=W1},bait={worm=3},slots={{itemId=TL,count=1}}})
for k in ("HealthBar_bg HungerBar_bg WeaponBar BaitBar ItemBarSlot1 ItemBarSlot2 ItemAction2 BtnAttack"):gmatch"%S+" do ok(F(k)) end
local rc=Ly.compute{width=1920,height=1080,itemBarSlots=2}.rects;ok(rc.attack_control and rc.item_action and not F"BtnReload" and not F"AmmoLabel")
w:ingest_event(IB,{weapons={[W2]=1},held={kind="weapon",id=W2},slots={}});ok(F"BtnReload".Visible and F"AmmoLabel".Text:match"^%d+/%d+$")
local p,rt=lk:join(1),lk.lifeHost.runtime;local d,tr,vt,q,IR,O=lk:data(p),rt:get_player_tree(1),lk.managers.Vitals,0,"ItemBarResult","Operate";vt.can_eat,vt.eat=yes,yes
local ls,sn,A=function(c) local t=lk.sent[c];return t and t[#t] and t[#t].payload end,function() return tr:get_item_bar_snapshot() end,function(t) q=q+1;t.seq=q;lk:request("ItemBarAction",p,t) end
d.data.containers.itemBar={};ok(d:add_item(TL));tr:apply_save_snapshot(d);tr:set_weapons{[W1]=1};A{action=O,op="eat",slot=1};local r1=ls(IR);A{action=O,op="eat",slot=1};local r2=ls(IR);A{action=O,op="attack",weapon=W1}
ok(r1.ok and not r1.held and not sn().slots[1] and not r2.ok and r2.reason=="empty" and sn().held.id==W1 and d:add_item"item169" and d:add_item"item170");tr:apply_save_snapshot(d)
for i,ef in ipairs{"wings","godzilla"} do A{action="SelectSlot",value=i};rt.clock:step(0.05);ok(ls"SpecialItemState".effect==ef) end
end)
end)
