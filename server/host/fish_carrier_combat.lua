-- 鱼体载体计算、血量/伤害结算与目标查找（L4 server.host.fish_carrier_combat）。

local GameCfg = require("common.rules.game_cfg")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local Number = require("common.rules.number")
local DamageNotice = require("common.rules.damage_notice")
local FishAnimation = require("server.host.fish_animation")
local RemoteSend = require("server.host.remote_send")

local Combat = {}

function Combat.read_prop(obj, key)
	if obj == nil then return nil end
	local ok, val = pcall(function() return obj[key] end) -- 兼容引擎 userdata 安全读取可选属性
	return ok and val or nil
end

function Combat.is_positive_number(v)
	return Number.is_finite_number(v) and v > 0
end

function Combat.is_non_empty_str(value)
	return type(value) == 'string' and value ~= ''
end

function Combat.read_position(unit)
	if not unit then return nil end
	if unit.GetPosition then return unit:GetPosition() end
	return Combat.read_prop(unit, "Position")
end

function Combat.save_last_pos(carrier, pos)
	if pos then carrier.last_position = { x = pos.x, y = pos.y, z = pos.z } end
end

function Combat.body_id(carrier)
	return carrier and carrier.body and carrier.body.UnitId
end

function Combat.resolve_max_health(opts, cfg, default_max)
	cfg = cfg or GameCfg.FishCarrier or {}
	local v = opts and opts.MaxHealth
	if v == nil then v = cfg.MaxHealth end
	return Combat.is_positive_number(v) and v or default_max
end

function Combat.resolve_mesh(opts, cfg)
	opts = opts or {}
	cfg = cfg or GameCfg.FishCarrier or {}
	if Combat.is_non_empty_str(opts.RenderMeshId) then return FishCustomAssets.resolve_mesh(opts.RenderMeshId) end
	if Combat.is_non_empty_str(cfg.RenderMeshId) then return FishCustomAssets.resolve_mesh(cfg.RenderMeshId) end
	local id = opts.model_id or cfg.model_id
	if id ~= nil and id ~= "" then return FishCustomAssets.resolve_mesh(id) end
	local species = opts.fish_id and GameCfg.Fish[opts.fish_id] or nil
	if species then return FishCustomAssets.resolve_mesh(species) end
	return nil
end

function Combat.resolve_body_unit_type(fish_id)
	local entry = FishCustomAssets.get_species_asset(fish_id)
	return (entry and (entry.AnimGroup == 'A' or entry.AnimGroup == 'B')) and 'AnimatedUnit' or 'WorldUnit'
end

local function read_positive(obj, key)
	local val = Combat.read_prop(obj, key)
	if Combat.is_positive_number(val) then return val end
	return 1
end

function Combat.read_xyz_positive(obj)
	if obj == nil then return 1, 1, 1 end
	return read_positive(obj, 'x'), read_positive(obj, 'y'), read_positive(obj, 'z')
end

function Combat.apply_calibration_scale(base_scale, entry)
	local cal = entry and entry.Calibration and entry.Calibration.Scale
	if cal == nil then return base_scale end
	local bx, by, bz = Combat.read_xyz_positive(base_scale)
	local sx, sy, sz = FishCustomAssets.apply_calibration_scale(entry, bx, by, bz)
	return Vector3.New(sx, sy, sz)
end

function Combat.apply_calibration_yaw(base_rot, yaw_offset_deg)
	if not Number.is_finite_number(yaw_offset_deg) or yaw_offset_deg == 0 then return base_rot end
	local delta = Quaternion.FromEulerAngles(0, math.rad(yaw_offset_deg), 0)
	if base_rot == nil then return delta end
	local ok, composed = pcall(function() return base_rot * delta end)
	if ok and composed ~= nil then return composed end
	print('[FishCarrier] YawOffset 旋转合成失败', tostring(yaw_offset_deg), tostring(composed))
	return base_rot
end

-- 读真血量：抛错、非数字、NaN 都按读不到处理。
local function read_controller_health(controller)
	local health = Combat.read_prop(controller, 'Health')
	return (type(health) == 'number' and health == health) and health or nil
end

function Combat.record_health(mgr, carrier)
	if not carrier or carrier.dead or not carrier.Controller then return end
	local health = read_controller_health(carrier.Controller)
	if health == nil then return end
	local previous = carrier.Health
	local position
	if carrier.body ~= nil then
		local ok, current = pcall(Combat.read_position, carrier.body) -- 载体销毁瞬间允许回落 last_position
		if ok and current ~= nil then position = current end
	end
	position = position or carrier.last_position
	carrier.Health = health
	Combat.save_last_pos(carrier, position)
	if not (carrier.body and carrier.body.UnitId and previous and health < previous) then return end
	if position == nil then
		print('[FishCarrier] 实际扣血缺少受伤位置', carrier.body.UnitId, previous, health)
		return
	end
	local heightOk, size = pcall(function() return carrier.body.Size end) -- 部分简化单位无 Size 字段，高度参数可选
	local payload = DamageNotice.from_health(carrier.body.UnitId, previous, health, position,
		nil, 'fish', heightOk and size and size.y)
	if payload == nil then return end
	print('[FishCarrier] 实际扣血', payload.target_id, previous, health, payload.amount)
	if FishAnimation.trigger_hit then
		local ok_hit, err_hit = pcall(FishAnimation.trigger_hit, carrier)
		if not ok_hit then print('[FishCarrier] 受击动画触发失败', carrier.body.UnitId, tostring(err_hit)) end
	end
	local sent, err = pcall(mgr.damage_publisher or RemoteSend.publish_damage, payload, mgr.remote)
	if not sent then print('[FishCarrier] 伤害通知失败', carrier.body.UnitId, tostring(err)) end
end

function Combat.notify_died(mgr, carrier)
	if not carrier or carrier.dead then return end
	Combat.record_health(mgr, carrier)
	carrier.dead = true
	local health = read_controller_health(carrier.Controller)
	if health ~= nil then carrier.Health = health end
	for _, fn in ipairs(mgr.subscribers) do
		local ok_sub, err_sub = pcall(fn, carrier)
		if not ok_sub then print('[FishCarrier] 死亡订阅回调失败', Combat.body_id(carrier), tostring(err_sub)) end
	end
end

local function unit_in_chain(unit, nodes, uids)
	if unit == nil then return false end
	if nodes[unit] then return true end
	local uid = Combat.read_prop(unit, "UnitId")
	return uid ~= nil and uids[uid] == true
end

function Combat.resolve_carrier(mgr, target)
	if not target then return nil end
	local linked = type(target) == "table" and rawget(target, "carrier") or nil
	local nodes, uids, cur = {}, {}, target
	for _ = 1, 6 do
		if cur == nil then break end
		nodes[cur] = true
		local uid = Combat.read_prop(cur, "UnitId")
		if uid ~= nil then uids[uid] = true end
		local parent = Combat.read_prop(cur, "Parent")
		if parent == nil or parent == cur then break end
		cur = parent
	end
	for _, carrier in pairs(mgr.carriers) do
		if target == carrier or linked == carrier
			or unit_in_chain(carrier.body, nodes, uids)
			or unit_in_chain(carrier.receiver, nodes, uids) then
			return carrier
		end
	end
	return nil
end

function Combat.damage(mgr, carrier, dmg, hit)
	if carrier == nil or carrier.dead or carrier.Controller == nil
		or type(hit) ~= 'table' or type(hit.id) ~= 'number' or not Combat.is_positive_number(dmg) then
		return false
	end
	local before = read_controller_health(carrier.Controller)
	if before == nil then return false end
	local ok, err = pcall(function() carrier.Controller:TakeDamage(dmg) end)
	if not ok then
		print('[FishCarrier] 受击扣血失败', carrier.body and carrier.body.UnitId, tostring(err))
		return false
	end
	Combat.record_health(mgr, carrier)
	local after = read_controller_health(carrier.Controller)
	if after == nil or after >= before then return false end
	if after <= 0 then Combat.notify_died(mgr, carrier) end
	local actual = before - after
	if mgr.damage_listener then
		local sent, notifyErr = pcall(mgr.damage_listener, carrier, actual, hit)
		if not sent then print('[FishCarrier] 有效伤害通知失败', carrier.body and carrier.body.UnitId, tostring(notifyErr)) end
	end
	return true, actual
end

return Combat
