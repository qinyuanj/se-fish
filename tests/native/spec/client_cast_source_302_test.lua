-- 礁石抛竿来源可视化宿主动作契约。
-- 失败方式先列：
--   1. 同一 castId:fishId 快照重复建来源单位，脱钩后来源与钓线未销毁；
--   2. 逐帧插值不看收线进度：t 未夹紧到 [0,1]、y 漏掉手部抬升、钓线起点不服手、终点不跟来源；
--   3. 角色优先序错乱：store 里有本地角色仍去读引擎 Players，或 store 缺位时不退化到引擎；
--   4. 角色缺失、Vector3 构造失败或宿主单位写位置失败时仍写半更新坐标，或失败后不清掉来源与钓线。

local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")
local CastSourceView = require("client.views.cast_source")
local GameCfg = require("common.rules.game_cfg")
local FishCustomAssets = require("common.cfg.fish_custom_assets")

local function capture_units(units, with_props)
  return function(kind, props)
    local unit = Eui.node({ Name = props.Name, Kind = kind, Position = props.Position })
    unit.Destroyed = false
    units[#units + 1] = with_props and { kind = kind, props = props, unit = unit } or unit
    return unit
  end
end

local function character_host(character)
  return Host.mock_game_services({ Players = { LocalPlayer = { Character = character } } })
end

describe("礁石来源可视化宿主入口（#302）", function()
  Host.use_globals({ color_mode = "rgba" })

  local function mount_cast(opts)
    opts = opts or {}
    local units = {}
    local env = Host.mount({
      initial_now = 0,
      ui_coord = { reel = opts.reel or { active = function() return true end, progress = function() return 75 end } },
      services = { create_unit = opts.create_unit or capture_units(units, opts.with_props) },
      hud = { CastSourceView.spec() },
    })
    env.units = units
    return env
  end

  local function hook(env, cast_id, fish_id, x)
    env:ingest("CastState", {
      phase = "hooked", castId = cast_id, fishId = fish_id or "item81", reelSession = "s" .. cast_id,
      hookPosition = { x = x or 880, y = 15, z = 144 },
    })
  end

  it("同一上钩快照复用来源，脱钩销毁来源与钓线", function()
    local env = mount_cast()
    hook(env, 37)
    assert.are.equal(2, #env.units)
    assert.are.equal("CastSource_37", env.units[1].Name)
    assert.are.equal(15, env.units[1].Position.y)
    hook(env, 37)
    assert.are.equal(2, #env.units)
    env:ingest("CastState", { phase = "unhooked", castId = 37 })
    assert.is_true(env.units[1].Destroyed and env.units[2].Destroyed)
    env:dispose()
  end)

  it("逐帧把来源单位从入水点插值到角色手上，钓线起点跟角色、终点跟来源，进度越界收敛到端点", function()
    Host.with_globals({ game = character_host({ Position = { x = 1000, y = 30, z = 200 } }) }, function()
      local progress = 0
      local env = mount_cast({ reel = { active = function() return true end, progress = function() return progress end } })
      hook(env, 37)
      local body, line = env.units[1], env.units[2]

      for _, step in ipairs({
        { p = 0, body = { x = 880, y = 15, z = 144 }, line_end = { x = 880, y = 15, z = 144 } },
        { p = 75, body = { x = 940, y = 23.5, z = 172 }, line_end = { x = 940, y = 23.5, z = 172 } },
        { p = 140, body = { x = 1000, y = 32, z = 200 } },
      }) do
        progress = step.p
        env.clock:advance(0.1)
        assert.are.same(step.body, body.Position)
        assert.are.same({ x = 1000, y = 31, z = 200 }, line.Position)
        if step.line_end then assert.are.same(step.line_end, line.EndPosition) end
      end
      env:dispose()
    end)
  end)

  it("角色优先取 store 里的本地角色，store 缺位时才退化到引擎 Players 服务", function()
    Host.with_globals({ game = character_host({ Position = { x = 0, y = 0, z = 0 } }) }, function()
      local env = mount_cast({ reel = { active = function() return true end, progress = function() return 100 end } })
      hook(env, 38)
      local body = env.units[1]

      env.writer:update_camera_target({ Position = { x = 1000, y = 30, z = 200 } }, nil)
      env.clock:advance(0.1)
      assert.are.same({ x = 1000, y = 32, z = 200 }, body.Position)

      env.writer:update_camera_target(nil, nil)
      env.clock:advance(0.1)
      assert.are.same({ x = 0, y = 2, z = 0 }, body.Position)
      env:dispose()
    end)
  end)

  it("角色或向量不可用时该帧不写位置；写位置失败或向量构造失败时清掉来源与钓线", function()
    -- 1. 无角色可跟随：停在入水点
    Host.with_globals({ game = Host.NIL }, function()
      local alone = mount_cast()
      hook(alone, 41)
      alone.clock:advance(0.1)
      assert.are.same({ x = 880, y = 15, z = 144 }, alone.units[1].Position)
      alone:dispose()
    end)

    -- 2. Vector3 构造失败：清掉来源与钓线
    Host.with_globals({ game = character_host({ Position = { x = 1000, y = 30, z = 200 } }) }, function()
      local broken = mount_cast()
      hook(broken, 42)
      Host.with_globals({ Vector3 = Host.NIL }, function() broken.clock:advance(0.1) end)
      assert.is_true(broken.units[1].Destroyed and broken.units[2].Destroyed)
      broken:dispose()

      -- 3. 宿主单位已回收（写位置抛错）：记录日志并清掉来源与钓线
      local recycled = setmetatable(
        { Name = "CastSource_43", Kind = "WorldUnit", destroyed = false, Destroy = function(self) self.destroyed = true end },
        { __newindex = function() error("unit-recycled") end }
      )
      local line_unit
      local write_error = mount_cast({
        create_unit = function(kind, props)
          if kind == "LinkEffectUnit" then
            line_unit = Eui.node({ Name = props.Name, Kind = kind, Position = props.Position })
            return line_unit
          end
          return recycled
        end,
      })
      hook(write_error, 43)
      local logs = Host.capture_print(function() write_error.clock:advance(0.1) end)
      assert.matches("更新来源失败", logs)
      assert.is_true(recycled.destroyed and line_unit.Destroyed)
      write_error:dispose()
    end)
  end)

  it("礁石企鹅上钩展示自定义网格且去染色无特效，未导入空中生物维持官方网格与染色（#440）", function()
    local env = mount_cast({ with_props = true })
    local created_props = env.units

    -- 1. 普通企鹅 item82 & 2. 极品企鹅 item88
    hook(env, 51, "item82", 880)
    assert.are.equal(2, #created_props)
    assert.are.equal("WorldUnit", created_props[1].kind)
    assert.are.equal("LinkEffectUnit", created_props[2].kind)
    assert.are.equal("custom://0h576RFkJMUUJSMWl", created_props[1].props.RenderMeshId)
    assert.near(FishCustomAssets.Scale.PreviewScale, created_props[1].props.Scale.x, 1e-4)
    assert.is_nil(created_props[1].props.ModelColor1)

    hook(env, 52, "item88", 881)
    assert.are.equal(4, #created_props)
    assert.is_true(created_props[1].unit.Destroyed)
    assert.are.equal("custom://0h576RFkJMUUJSMWl", created_props[3].props.RenderMeshId)
    assert.is_nil(created_props[3].props.ModelColor1)
    assert.are.equal("LinkEffectUnit", created_props[4].kind)

    -- 3. 未导入礁石空中生物（极品巨脉蜻蜓 item87、白头鹰 fish47Elite）
    hook(env, 53, "item87", 882)
    local air_species = GameCfg.Fish.item87
    assert.are.equal(6, #created_props)
    assert.are.equal(FishCustomAssets.resolve_mesh(air_species), created_props[5].props.RenderMeshId)
    assert.near(FishCustomAssets.Scale.PreviewScale * 0.30, created_props[5].props.Scale.x, 1e-4)
    assert.is_true(created_props[5].props.Scale.x > 0 and created_props[5].props.Scale.x < 0.60)
    assert.same({ air_species.VisualColor[1], air_species.VisualColor[2], air_species.VisualColor[3] },
      { created_props[5].props.ModelColor1.r, created_props[5].props.ModelColor1.g, created_props[5].props.ModelColor1.b })

    hook(env, 54, "fish47Elite", 883)
    local eagle_species = GameCfg.Fish.fish47Elite
    assert.are.equal(8, #created_props)
    assert.are.equal(FishCustomAssets.resolve_mesh(eagle_species), created_props[7].props.RenderMeshId)
    assert.is_true(created_props[7].props.Scale.x > created_props[5].props.Scale.x and created_props[7].props.Scale.x < 0.70)
    assert.are.equal(eagle_species.VisualColor[1], created_props[7].props.ModelColor1.r)

    -- 4. 透传自定义鱼 Calibration.Scale 与 Calibration.YawOffset（测完还原）
    local penguin = assert(FishCustomAssets.get_species_asset("item82"))
    local saved_cal = penguin.Calibration
    local ok_cal, err_cal = pcall(function()
      Host.with_globals({ Quaternion = { FromEulerAngles = function(rx, ry, rz) return { rx = rx, ry = ry, rz = rz } end } }, function()
        penguin.Calibration = { Scale = 1.2, YawOffset = -45 }
        hook(env, 55, "item82", 884)
        local cal_props = created_props[9].props
        assert.near(FishCustomAssets.Scale.PreviewScale * 1.2, cal_props.Scale.x, 1e-4)
        assert.near(math.rad(-45), cal_props.Rotation.ry, 1e-6)
      end)
    end)
    penguin.Calibration = saved_cal
    env:dispose()
    if not ok_cal then error(err_cal, 0) end
  end)
end)
