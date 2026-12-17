-- 自动摆渡载具分型规格与水路入海泊位偏移配置（L5 common.cfg，纯数据表，零引擎依赖）。
local FishCustomAssets = require("common.cfg.fish_custom_assets")

local FerryVehicleSpecs = {}

FerryVehicleSpecs.VehicleKind = {
  Cart = "cart",
  Boat = "boat",
}

-- 按水陆航线分型的摆渡载具规格：
-- 陆路摆渡车（0.75 等比缩放，约 4.78m×4.80m×11.41m，底面原点，车顶 5.90m < 木栅牌匾底面 6.20m）；
-- 水路摆渡船（3.5 等比缩放，约 5.10m×4.63m×17.38m，几何中心原点，吃水校准水面 Y=-0.25m）。
FerryVehicleSpecs.Specs = {
  cart = {
    kind = "cart",
    deck_mesh_id = "official://mesh/50242",
    hull_mesh_id = FishCustomAssets.Ferry.cart,
    hull_skin_id = FishCustomAssets.Ferry.cart_skin,
    hull_scale = { x = 0.75, y = 0.75, z = 0.75 },
    deck_y = 1.40,
    hull_y_offset = -0.30, -- 视觉壳底面位于 Y=1.10m，紧贴沥青路面（1.08~1.09m）
    visual_yaw_offset = 0, -- 摆渡车模型实测车头朝本地 +Z，无需偏航补偿
    deck_scale = { x = 1.45, y = 0.20, z = 2.60 }, -- 4.35m × 0.60m × 7.80m 车斗隐藏承重甲板
    trigger_scale = { x = 1.45, y = 1.10, z = 2.60 },
    trigger_y_offset = 1.40,
    deck_half_x = 2.20,
    deck_half_z = 4.00,
    deck_board_margin = 0.45, -- 收紧陆路水平余量，避免车旁 5m 交互圈路面误判在车上
    deck_min_y_offset = -0.05, -- 最低 Y=1.35m，严格高于沥青路面站立高度（1.0~1.15m）且充分覆盖 1.70m 车斗顶面
    deck_max_y_offset = 4.20,
    embark_stand_y_offset = 1.40,
    -- 陆路车停于路面锚点处，发车前岸边下车站位设于车北侧路沿（在锚点 5m 交互圈内且严格位于车体甲板之外）
    shore_spot_offset = { dx = 0, dy = 0.5, dz = 4.5, min_base_y = 1.10 },
  },
  boat = {
    kind = "boat",
    deck_mesh_id = "official://mesh/50242",
    hull_mesh_id = FishCustomAssets.Ferry.boat,
    hull_skin_id = FishCustomAssets.Ferry.boat_skin,
    hull_scale = { x = 3.5, y = 3.5, z = 3.5 },
    deck_y = 0.35, -- 甲板顶面 +0.65m，与木栈桥 +0.55m 平顺衔接
    hull_y_offset = 0.0, -- 实测黄金吃水高度：水面 Y=-0.25m 下船体几何中心 Y=0.35m 舱底干爽、螺旋桨不悬空
    visual_yaw_offset = math.pi, -- 摆渡船模型实测尖船头朝本地 -Z、船尾朝 +Z，绑父前补偿 pi 对齐甲板 +Z 前向
    deck_scale = { x = 1.50, y = 0.20, z = 3.80 }, -- 4.50m × 0.60m × 11.40m 船舱隐藏承重甲板
    trigger_scale = { x = 1.50, y = 1.10, z = 3.80 },
    trigger_y_offset = 1.40,
    deck_half_x = 2.40,
    deck_half_z = 5.80,
    deck_board_margin = 1.10,
    deck_min_y_offset = -0.80,
    deck_max_y_offset = 4.20,
    embark_stand_y_offset = 1.40,
    shore_spot_offset = { dx = 0, dy = 0.5, dz = 0 },
  },
}

FerryVehicleSpecs.LandRouteIds = {
  ["fishPond>shrimpPond"] = true,
  ["shrimpPond>crabLake"] = true,
}

-- 水路 4 条跨海航线 8 个停泊位的临海外推偏移（保持冻结区域标记零变更，外推 12~13m 脱离沙滩与木栈桥物理代理）。
FerryVehicleSpecs.WaterBerthOffsets = {
  ["crabLake>forestIsland"] = { start = { dx = 0, dz = 13 }, dest = { dx = 0, dz = -12 } },
  ["forestIsland>beachIsland"] = { start = { dx = -12, dz = 0 }, dest = { dx = 12, dz = 0 } },
  ["beachIsland>reefIsland"] = { start = { dx = -12, dz = 0 }, dest = { dx = 13, dz = 0 } },
  ["reefIsland>volcanoIsland"] = { start = { dx = -13, dz = 0 }, dest = { dx = 12, dz = 0 } },
}

return FerryVehicleSpecs
