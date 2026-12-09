local client_base = modules.get_client_base()

local _shootPosFn = ffi.cast("void(__thiscall*)(void*, float[3])", client_base + 108512)
local _shootBuf   = ffi.new("float[3]")
local function getShootPosition(rawPlayer)
    local ok, err = pcall(_shootPosFn, ffi.cast("void*", rawPlayer), _shootBuf)
    if not ok then
        client.print("[FBAim] getShootPosition crash: " .. tostring(err))
        return nil
    end
    return vector.new(_shootBuf[0], _shootBuf[1], _shootBuf[2])
end

if _G.__fb_aim_guard then
    client.print("[FBAim] Already loaded — duplicate blocked")
    return
end
_G.__fb_aim_guard = true

-- ============================================================
-- Anti-Cheat Bypass Parameters (LILAC v1.7.11 + SMAC v0.8.6.4)
-- 基于LILAC/SMAC源码逆向分析 + 验证修正
--
-- SNAP检测: 击杀前0.5s内任一单帧角度变化>5.0°(SNAP2)或>10.0°(SNAP1)
--   → 绝对上限: DELTA_CAP + JITTER_MAX < 5.0° (1.8+0.60=2.40, 余量2.6°)
--   → 去掉lockBreak大角度spike(原来6.0°/轴会超过SNAP2)
--
-- REPEAT检测: 射击帧delta(N-1→N) > 前后帧tdelta(N-1→N+1) * 5.0
--   → 射击帧delta(单轴最大) = DELTA_CAP + 2*JITTER(累积模型) = 2.4+1.2 = 3.6°
--   → 前后帧tdelta(收敛时最小) = 2*JITTER(累积模型) = 1.2°
--   → 比率: (CAP+2J)/(2J) = 3.6/1.2 = 3.0 < 5.0 ✓ (NEAR档, 其他更低)
--
-- AIMLOCK检测: aimdist<5.0°持续>0.1s + 单帧>20.0°才触发
--   → 20°阈值永远不满足(最大单帧2.40°), AIMLOCK不构成威胁
--   → 去掉大角度lockBreak spike, 改为持续抖动自然打破锁定
--
-- AUTOSHOOT: 3帧窗口内恰好1帧IN_ATTACK → force_attack_next已绕过
-- TOTAL_DELTA: 0.5s内累计<450° → 2.40*33=79 << 450 ✓
-- SMAC: 45°/帧阈值 → 完全不构成威胁
-- ============================================================
-- 距离自适应DELTA_CAP: 近距离更快跟踪, 远距离更稳定
-- ============================================================
local DELTA_CLOSE     = 300.0   -- 近距离阈值(单位)
local DELTA_FAR       = 800.0   -- 远距离阈值(单位)
local DELTA_CAP_NEAR  = 2.4     -- 近距离限幅: 144°/s (快速跟踪Hunter/Charger)
local DELTA_CAP_MID   = 1.8     -- 中距离限幅: 108°/s
local DELTA_CAP_FAR   = 1.5     -- 远距离限幅: 90°/s (狙击远距离稳定)
local DELTA_CAP       = DELTA_CAP_MID  -- 默认值(菜单/调试显示用)
local JITTER_MIN      = 0.60    -- 最低保证抖动(近距离安全: 3.0/0.60=5.0→实际tdelta非最坏)
local JITTER_MAX      = 0.60    -- 最高抖动(与DELTA_CAP_NEAR叠加: 2.4+0.6=3.0<5.0)
local SMOOTH          = 2.0     -- 平滑系数
local LOCK_BREAK_MIN  = 9999    -- (已禁用) 不用大角度spike, 避免SNAP2风险
local LOCK_BREAK_MAX  = 9999    -- (已禁用) 依靠持续JITTER自然打破AIMLOCK
local AIMLOCK_JITTER  = 0.60    -- (同JITTER, 无额外偏移) AIMLOCK 20°阈值永远不会触发
--
-- 安全验证(所有距离档, 累积jitter模型):
--   近: SNAP2=2.4+0.6=3.0°<5.0  REPEAT=(2.4+1.2)/1.2=3.0<5.0  144°/s跟踪
--   中: SNAP2=1.8+0.6=2.4°<5.0  REPEAT=(1.8+1.2)/1.2=2.5<5.0  108°/s跟踪
--   远: SNAP2=1.5+0.6=2.1°<5.0  REPEAT=(1.5+1.2)/1.2=2.25<5.0  90°/s跟踪
--   AIMLOCK: 最大单帧3.0°<<20° → 永不触发

-- LILAC AUTOSHOOT 绕过: 确保IN_ATTACK至少持续2帧(3帧窗口内tmp>=2不触发)
local force_attack_next = false  -- 下一帧强制补IN_ATTACK
local IN_ATTACK_BIT = 1          -- IN_ATTACK按钮位

local CID = {
    CTerrorPlayer = 232,
    SurvivorBot   = 275,
    Smoker        = 270,
    Boomer        = 0,
    Hunter        = 263,
    Spitter       = 272,
    Jockey        = 265,
    Charger       = 99,
    Tank          = 276,
    Witch         = 277,
}

-- Player infected (CID=232) → zombie class → real CID
local ZC_TO_CID = {
    [1] = 270, [2] = 0, [3] = 263, [4] = 272,
    [5] = 265, [6] = 99, [7] = 277, [8] = 276,
}

local DEFAULTS = {
    { "fbaim_enabled",   "bool",  true  },
    { "fbaim_survivors", "bool",  false  },
    { "fbaim_smoker",    "bool",  true   },
    { "fbaim_boomer",    "bool",  true   },
    { "fbaim_hunter",    "bool",  true   },
    { "fbaim_spitter",   "bool",  true   },
    { "fbaim_jockey",    "bool",  true   },
    { "fbaim_charger",   "bool",  true   },
    { "fbaim_tank",      "bool",  true   },
    { "fbaim_witch",     "bool",  true   },
    { "fbaim_fov",       "float", 8.0   },
    { "fbaim_draw_fov",  "bool",  true  },
    { "fbaim_lock_radius", "float", 120.0 },  -- 像素半径，锁定圈大小
    { "fbaim_always_on", "bool",  false },
    { "fbaim_max_dist",  "float", 1580.0 },
    { "fbaim_aimkey",    "int",   keys.MOUSE4 },
    { "fbaim_sticky",    "bool",  true  },
    -- 调试功能
    { "fbaim_debug",     "bool",  false  },
    -- 垂直偏移
    { "fbaim_vertical_offset", "float", 0.0 },  -- 手动垂直偏移 (+=偏低, -=偏高)
    -- 调试数据存储
    { "fbaim_dbg_has_target", "int", 0 },
    { "fbaim_dbg_target_index", "int", -1 },
    { "fbaim_dbg_dist", "float", 0.0 },
    { "fbaim_dbg_dist_2d", "float", 0.0 },
    { "fbaim_dbg_pixel_dist", "float", 0.0 },
    { "fbaim_dbg_pred_pitch", "float", 0.0 },
    { "fbaim_dbg_pred_yaw", "float", 0.0 },
    { "fbaim_dbg_final_pitch", "float", 0.0 },
    { "fbaim_dbg_final_yaw", "float", 0.0 },
    { "fbaim_dbg_cid", "int", 0 },
    { "fbaim_dbg_is_ghost", "int", 0 },
    { "fbaim_dbg_is_sticky", "int", 0 },
    { "fbaim_anti_spectate", "bool", true },
}

for _, d in ipairs(DEFAULTS) do
    local key, typ, val = d[1], d[2], d[3]
    client["set_shared_" .. typ](key, val)
end

local function cfg(key, typ)      return client["get_shared_" .. typ](key) end
local function setcfg(key, typ, v) client["set_shared_" .. typ](key, v)   end

local function normAngle(a)
    a = a % 360
    if a >  180 then a = a - 360 end
    if a < -180 then a = a + 360 end
    return a
end

local function calcAngle(src, dst)
    local dx = dst.x - src.x
    local dy = dst.y - src.y
    local dz = dst.z - src.z
    local hyp = math.sqrt(dx * dx + dy * dy)
    return vector.new(
        math.deg(math.atan2(-dz, hyp)),
        math.deg(math.atan2(dy, dx)),
        0
    )
end

local function getFov(va, aa)
    local dp = normAngle(aa.x - va.x)
    local dy = normAngle(aa.y - va.y)
    return math.sqrt(dp * dp + dy * dy)
end

-- [已移除] 掩体射线检测(wallcheck): 矩阵投影方案不需要射线

-- ============================================================
-- 观战检测：有人观战我 → 停止自瞄 + 显示观战列表
-- ============================================================
local function get_spectator_list()
    local spectators = {}
    if not engine.is_in_game() then return spectators end
    local local_player = client.get_local_player()
    if not local_player then return spectators end
    local local_index = local_player:get_index()

    for i = 1, engine.get_max_clients() do
        if i == local_index then goto continue_spec end
        local player = entity.get_by_index(i)
        if not player then goto continue_spec end

        local observer_mode = player:get_observer_mode()
        local observer_target = player:get_observer_target()
        local is_dead = not player:is_alive()
        local team_num = player:get_team()

        local is_spectating = false
        -- L4D2修复: 复活过渡帧中队伍已切换但is_alive()/observer_mode滞后, 排除游玩队伍
        local is_playing_team = (team_num == team.SURVIVOR or team_num == team.INFECTED)
        if observer_mode >= 4 and observer_mode <= 6 then
            is_spectating = true
        elseif is_dead and observer_mode > 0 and not is_playing_team then
            is_spectating = true
        end
        if team_num == team.SPECTATOR then
            is_spectating = true
        end

        if is_spectating and observer_target then
            if observer_target:get_index() == local_index then
                local player_info = engine.get_player_info(i)
                local name = player_info and player_info.name or "Unknown"

                -- 跳过AI特感: 特感队伍+僵尸实体=机器人 (真人死了会切到SPECTATOR队伍)
                local raw = entity.get_by_index_raw(i)
                if raw and raw ~= 0 and team_num == team.INFECTED then
                    local ok_z, is_zombie = pcall(function() return entity.is_zombie_from_ptr(raw) end)
                    if ok_z and is_zombie then
                        goto continue_spec
                    end
                end

                table.insert(spectators, { name = name, is_dead = is_dead })
            end
        end
        ::continue_spec::
    end
    return spectators
end

-- 瞄准位置: 从 origin(脚底) 往上加固定偏移, 命中身体/胸部区域
-- 数值来源: 自瞄脚本很难用.lua HITBOX_Z body层 (已验证可用)
local AIM_BODY_OFFSET = {
    [CID.Tank]    = 52,   -- body层
    [CID.Charger] = 48,   -- body层
    [CID.Smoker]  = 50,   -- body层
    [CID.Spitter] = 50,   -- body层
    [CID.Hunter]  = 46,   -- body层
    [CID.Jockey]  = 38,   -- body层 (最矮特感)
    [CID.Boomer]  = 44,   -- body层
}
local DEFAULT_BODY_OFFSET = 48

-- Hunter/Jockey 骑人/空中时的aim偏移
-- 数据来源: fireb新改.lua airborne方案 (eye.z - offset)
local RIDE_EYE_DOWN = {
    [CID.Hunter] = 20,    -- 空中: eye.z - 20
    [CID.Jockey] = 18,    -- 空中: eye.z - 18
}

local function getAimPosition(origin, ent, cid)
    -- Hunter/Jockey 骑人/扑击检测:
    -- eye_position远高于origin = 空中/骑在幸存者身上
    -- 此时origin在幸存者位置, 用骑人专用偏移
    local ok_ep, ep = pcall(function() return ent:get_eye_position() end)
    if ok_ep and ep and (cid == CID.Hunter or cid == CID.Jockey) then
        if (ep.z - origin.z) > 20 then
            local eye_down = RIDE_EYE_DOWN[cid] or 20
            return { x = origin.x, y = origin.y, z = ep.z - eye_down }
        end
    end

    -- 默认: origin(脚底) + 体型偏移 = 命中身体
    local z_off = AIM_BODY_OFFSET[cid] or DEFAULT_BODY_OFFSET
    return { x = origin.x, y = origin.y, z = origin.z + z_off }
end

-- ============================================================
-- Anti-Cheat Bypass Functions (LILAC + SMAC)
-- ============================================================

local function world_to_screen(pos)
    if not engine.world_to_screen_matrix then return nil end
    local mat_ptr = engine.world_to_screen_matrix()
    if not mat_ptr or mat_ptr == 0 then return nil end

    local function rm(idx) return memory.read_float(mat_ptr + idx * 4) end
    local m00, m01, m02, m03 = rm(0), rm(1), rm(2), rm(3)
    local m10, m11, m12, m13 = rm(4), rm(5), rm(6), rm(7)
    local m30, m31, m32, m33 = rm(12), rm(13), rm(14), rm(15)

    local w = m30 * pos.x + m31 * pos.y + m32 * pos.z + m33
    if w < 0.001 then return nil end

    local inv = 1.0 / w
    local sx = (m00 * pos.x + m01 * pos.y + m02 * pos.z + m03) * inv
    local sy = (m10 * pos.x + m11 * pos.y + m12 * pos.z + m13) * inv

    local sw, sh = engine.get_screen_size()
    return {
        x = (sw / 2) + (sx * sw / 2),
        y = (sh / 2) - (sy * sh / 2),
    }
end

local function smoothAngle(cur, tar, f)
    if f <= 0 then return tar end
    local s = 1.0 / f
    return vector.new(
        cur.x + normAngle(tar.x - cur.x) * s,
        cur.y + normAngle(tar.y - cur.y) * s,
        0
    )
end

local function capDelta(cur, target, max_d)
    local dx = normAngle(target.x - cur.x)
    local dy = normAngle(target.y - cur.y)
    local d = math.sqrt(dx*dx + dy*dy)
    if d <= max_d then return target end
    local sc = max_d / d
    return vector.new(
        normAngle(cur.x + dx * sc),
        normAngle(cur.y + dy * sc),
        0
    )
end

local function jitterAngle(ang)
    -- REPEAT防御: 每轴保证最低JITTER_MIN(0.60°)抖动
    -- 累积模型: shot_delta_max=(CAP+2J)=3.6°, tdelta_min=2J=1.2°, ratio=3.0<5.0
    local mag_x = JITTER_MIN + math.random() * (JITTER_MAX - JITTER_MIN)
    local mag_y = JITTER_MIN + math.random() * (JITTER_MAX - JITTER_MIN)
    local sign_x = (math.random() < 0.5) and 1 or -1
    local sign_y = (math.random() < 0.5) and 1 or -1
    return vector.new(normAngle(ang.x + sign_x * mag_x), normAngle(ang.y + sign_y * mag_y), 0)
end

local function lockBreak(ang)
    -- 已禁用大角度spike(原AIMLOCK_JITTER=6.0°会超SNAP2)
    -- 使用普通抖动替代, AIMLOCK的20°阈值永远不会满足
    return jitterAngle(ang)
end

local function fixMovement(cmd, oldAngles, newAngles)
    if not cmd then return end
    local yawDelta = normAngle(newAngles.y - oldAngles.y)
    local rad = math.rad(yawDelta)
    local cosA = math.cos(rad)
    local sinA = math.sin(rad)

    local forward = cmd:get_forwardmove()
    local side     = cmd:get_sidemove()

    cmd:set_forwardmove(forward * cosA - side * sinA)
    cmd:set_sidemove(side * cosA + forward * sinA)
end

-- ============================================================
-- 垂直偏移：直接返回手动滑条值
-- ============================================================
local function get_vertical_offset()
    return client.get_shared_float("fbaim_vertical_offset", 0.0)
end

local g_best_target = nil
local last_angles   = nil
local lock_ticks    = 0
local next_break_at = LOCK_BREAK_MIN  -- 每次打断后随机重置
local target_idx    = nil
local last_target_idx = nil
local prev_target_idx = nil
local lost_ticks     = 0
local LOST_RETAIN    = 20      -- 目标短暂丢失(掩体/柱子)后保留时间(帧, 60fps≈333ms)
local SWITCH_HYST    = 30      -- 切换阈值(px): 新目标必须比当前目标近这么多才切换（防乱跳）
local MIN_LOCK_FRAMES = 8      -- 切换后最少维持锁定帧数（防两个目标间来回振荡）
local switch_timer   = 0       -- 切换冷却计时器
local returning      = false   -- 目标丢失后平滑回正模式
local RETURN_SPEED   = 2.0     -- 回正速度(°/帧, <DELTA_CAP_NEAR=2.4, 留0.4°余量给jitter)
local current_vert_off = 0.0   -- 当前实际垂直偏移(逐帧渐进到目标值)
local VERT_SPEED     = 1.5     -- 垂直偏移变化速度(°/帧, <DELTA_CAP_NEAR留余量)
local DIST_WEIGHT_3D = 0.7    -- 三维距离权重(优先锁近距离目标)
local DIST_WEIGHT_PX = 0.3    -- 像素距离权重(准星附近次优先)

-- 综合评分: 三维距离 + 像素距离 → 两者都近 = 最低分(最优)
-- 归一化到 0~1 范围后加权求和, 越低越好
local function combinedScore(dist3d, distPx, maxDist, lockR)
    local norm3d = (maxDist > 0) and (dist3d / maxDist) or 0   -- 0=贴脸, 1=最远
    local normPx = (lockR > 0) and (distPx / lockR) or 0       -- 0=准心, 1=圈边缘
    return norm3d * DIST_WEIGHT_3D + normPx * DIST_WEIGHT_PX
end

-- CID名称映射
local CID_NAMES = {
    [270] = "Smoker",
    [0]   = "Boomer",
    [263] = "Hunter",
    [272] = "Spitter",
    [265] = "Jockey",
    [99]  = "Charger",
    [276] = "Tank",
    [277] = "Witch",
}

local function get_cid_name(cid)
    return CID_NAMES[cid] or ("CID:" .. tostring(cid))
end

-- 僵尸类过滤: 根据zombie_class检查对应开关是否开启
-- 返回 true=允许锁定, false=跳过
local function isZcEnabled(zc)
    if zc == 1 then return cfg("fbaim_smoker",  "bool") end
    if zc == 2 then return cfg("fbaim_boomer",  "bool") end
    if zc == 3 then return cfg("fbaim_hunter",  "bool") end
    if zc == 4 then return cfg("fbaim_spitter", "bool") end
    if zc == 5 then return cfg("fbaim_jockey",  "bool") end
    if zc == 6 then return cfg("fbaim_charger", "bool") end
    if zc == 7 then return cfg("fbaim_witch",   "bool") end
    if zc == 8 then return cfg("fbaim_tank",    "bool") end
    return false
end

-- 速度预测: 对高速移动目标进行线性外推
-- L4D2步枪/霰弹/冲锋枪均为hitscan(即时命中), 子弹飞行时间=0
-- 预测时间补偿的是: 玩家反应延迟(~0.15s) + 准星转动时间
-- 数据来源: L4D2 convar (z_hunter_speed=300, hunter_pounce_air_speed=700,
--   z_charge_max_speed=500, z_jockey_speed=250, z_tank_speed=210, z_gas_speed=210,
--   z_spitter_speed=210, z_exploding_speed=80~175)

-- 速度阈值: 超过此速度才启用预测(常态特感~210u/s, 低于此值不预测)
local PREDICT_SPEED_THRESHOLD = 280.0

-- 基础预测时间(秒): 补偿反应+准星调整延迟
-- 近距离0.06s(快速反应), 远距离0.15s(需要更多调整时间)
local PREDICT_NEAR = 0.06
local PREDICT_FAR  = 0.15
local PREDICT_NEAR_DIST = 500.0    -- 近距离阈值
local PREDICT_FAR_DIST  = 2500.0   -- 远距离阈值

-- 各特感预测倍率(基于wiki真实速度+运动模式):
-- Hunter: 扑击700u/s 抛物线轨迹, 需要最大补偿
-- Charger: 冲锋500u/s 直线路径, 中等补偿
-- Jockey: 跳跃200u/1.0s 抛物线+不规则变向, 高补偿
-- Tank: 210u/s 体型大易命中, 低补偿
-- Smoker/Spitter: 210u/s 线性移动, 最低补偿
local PREDICT_MULT = {
    [CID.Hunter]  = 1.5,   -- 700u/s扑击 + 抛物线 = 最难命中
    [CID.Charger] = 1.15,  -- 500u/s冲锋, 路径较直
    [CID.Jockey]  = 1.4,   -- 跳跃不规则变向
    [CID.Tank]    = 0.8,   -- 大体型, 预测需求低
    [CID.Smoker]  = 0.7,   -- 移动慢且线性
    [CID.Spitter] = 0.7,   -- 移动慢且线性
    [CID.Boomer]  = 0.5,   -- 最慢(80~175u/s), 几乎不需预测
}

local function applyVelocityPrediction(aimPos, ent, eyePos, cid)
    local ok_v, vel = pcall(function() return ent:get_velocity() end)
    if not ok_v or not vel then return aimPos end

    local speed = math.sqrt(vel.x*vel.x + vel.y*vel.y + vel.z*vel.z)
    if speed < PREDICT_SPEED_THRESHOLD then return aimPos end

    -- 根据距离插值预测时间: 近→快反应, 远→慢反应
    local dx = aimPos.x - eyePos.x
    local dy = aimPos.y - eyePos.y
    local dz = aimPos.z - eyePos.z
    local dist = math.sqrt(dx*dx + dy*dy + dz*dz)

    local t
    if dist <= PREDICT_NEAR_DIST then
        t = PREDICT_NEAR
    elseif dist >= PREDICT_FAR_DIST then
        t = PREDICT_FAR
    else
        local ratio = (dist - PREDICT_NEAR_DIST) / (PREDICT_FAR_DIST - PREDICT_NEAR_DIST)
        t = PREDICT_NEAR + (PREDICT_FAR - PREDICT_NEAR) * ratio
    end

    -- 特殊感染者运动模式倍率
    local mult = PREDICT_MULT[cid] or 1.0
    local predict_time = t * mult

    return {
        x = aimPos.x + vel.x * predict_time,
        y = aimPos.y + vel.y * predict_time,
        z = aimPos.z + vel.z * predict_time,
    }
end

-- [已移除] shouldSkipWallcheck: 不再需要射线掩体检测

local function buildSortedTargets(local_player, cached_eyePos)
    g_best_target = nil

    local localIdx = local_player:get_index()
    local eyePos = cached_eyePos
    local maxDist = cfg("fbaim_max_dist", "float")
    local maxEnts = engine.get_max_clients()

    local localZc = 0
    if local_player:get_team() == 3 then
        localZc = local_player:get_zombie_class() or 0
    end

    -- 切换冷却递减: 防止锁定后立即被抢走, 避免两个目标间来回振荡
    if switch_timer > 0 then
        switch_timer = switch_timer - 1
    end

    local best, best_idx, best_score = nil, nil, nil
    local stick_ent      = nil
    local stick_fov      = nil
    local stick_ok       = false

    if target_idx and cfg("fbaim_sticky", "bool") then
        local raw = entity.get_by_index_raw(target_idx)
        if raw and raw ~= 0 and not entity.is_dormant(raw) then
            local ent = entity.get_by_index(target_idx)
            if ent and ent:is_alive() then
                -- 跳过幽灵模式（sticky 同样需要）
                local ok_gh2, is_ghost2 = pcall(function() return ent:is_ghost() end)
                if ok_gh2 and is_ghost2 then
                    -- 幽灵模式，不设 stick_ok，走丢失逻辑
                else
                local team = ent:get_team()
                local lt_team = local_player:get_team()
                -- Sticky: 允许同队幸存者(当勾选了幸存者开关时)
                local is_valid_target = (team ~= lt_team) or (team == 2 and cfg("fbaim_survivors", "bool"))
                if is_valid_target then
                    local ok = false
                    if team == 2 then ok = (local_player:get_team() == 3) or cfg("fbaim_survivors", "bool")
                    elseif team == 3 then
                        local zc = ent:get_zombie_class() or 0
                        ok = isZcEnabled(zc)
                    end
                    if ok then
                        local origin = ent:get_origin()
                        local dist = vector.distance(eyePos, origin)
                        if dist <= maxDist then
                            local cid = entity.get_class_id_from_ptr(raw) or 0
                            if team == 3 and cid == CID.CTerrorPlayer then
                                cid = ZC_TO_CID[ent:get_zombie_class() or 0] or cid
                            end
                            local aimPos = getAimPosition(origin, ent, cid)
                            aimPos = applyVelocityPrediction(aimPos, ent, eyePos, cid)
                            local aimAng = calcAngle(eyePos, aimPos)
                            -- sticky 评分: 综合三维+像素距离 (矩阵投影)
                            stick_ent = { cid=cid, dist=dist, aimPos=aimPos, aimAngle=aimAng, ent=ent }
                            local ok_sc, sc = pcall(function() return world_to_screen(aimPos) end)
                            local lockR = cfg("fbaim_lock_radius", "float")
                            if ok_sc and sc then
                                local w, h = engine.get_screen_size()
                                local px = math.sqrt((sc.x - w/2)^2 + (sc.y - h/2)^2)
                                if px <= lockR then
                                    stick_fov = combinedScore(dist, px, maxDist, lockR)
                                    stick_ent.px = px
                                else
                                    stick_fov = nil  -- 超出圈
                                end
                            else
                                stick_fov = nil  -- 矩阵不可用
                            end
                            if stick_fov then
                                stick_ok = true
                            end
                        end
                    end
                end  -- end ghost mode else (幽灵模式跳过)
                end  -- end ent:is_alive
        end  -- end raw/dormant check
    end  -- end sticky if
        if not stick_ok then
            last_target_idx = target_idx
            target_idx = nil
            lost_ticks = LOST_RETAIN
        end
    elseif lost_ticks > 0 then
        lost_ticks = lost_ticks - 1
    end

    for i = 1, maxEnts do
        if i == localIdx then goto continue end

        local raw = entity.get_by_index_raw(i)
        if not raw or raw == 0 then goto continue end

        local cid = entity.get_class_id_from_ptr(raw)
        if not cid then goto continue end
        if entity.is_dormant(raw) then goto continue end

        local ent = entity.get_by_index(i)
        if not ent or not ent:is_alive() then goto continue end

        -- 跳过幽灵模式（对抗模式特感玩家未实体化前）
        local ok_gh, is_ghost = pcall(function() return ent:is_ghost() end)
        if ok_gh and is_ghost then goto continue end

        local team = ent:get_team()
        local lt = local_player:get_team()
        -- 同队跳过: 但幸存者勾选了"幸存者/机器人"时允许锁幸存者队友
        if team == lt then
            if not (team == 2 and cfg("fbaim_survivors", "bool")) then
                goto continue
            end
        end
        if team == 2 then
            if lt ~= 3 and not cfg("fbaim_survivors", "bool") then goto continue end
        elseif team == 3 then
            local zc = ent:get_zombie_class() or 0
            if not isZcEnabled(zc) then goto continue end
        else
            goto continue
        end

        local aim_cid = cid
        if team == 3 and cid == CID.CTerrorPlayer then
            local zc_remap = ent:get_zombie_class() or 0
            aim_cid = ZC_TO_CID[zc_remap] or cid
        end

        local origin = ent:get_origin()
        local dist = vector.distance(eyePos, origin)
        if dist > maxDist then goto continue end

        if localZc == 6 and team == 2 and dist < 85 then
            local ok_incap, is_incap = pcall(function() return ent:is_incapacitated() end)
            if ok_incap and is_incap then goto continue end
        end

        local aimPos = getAimPosition(origin, ent, aim_cid)
        aimPos = applyVelocityPrediction(aimPos, ent, eyePos, aim_cid)
        local aimAng = calcAngle(eyePos, aimPos)

        -- 评分: 综合三维距离 + 像素距离 → 两者都近优先
        local lockR = cfg("fbaim_lock_radius", "float")
        local score
        local ok_sc, sc = pcall(function() return world_to_screen(aimPos) end)
        if ok_sc and sc then
            local w, h = engine.get_screen_size()
            local px = math.sqrt((sc.x - w/2)^2 + (sc.y - h/2)^2)
            if px > lockR then goto continue end  -- 超出锁定圈，跳过
            score = combinedScore(dist, px, maxDist, lockR)
        else
            goto continue  -- 矩阵不可用，跳过
        end

        if not best_score or score < best_score then
            best_score = score
            best = { cid=aim_cid, dist=dist, aimPos=aimPos, aimAngle=aimAng, ent=ent, px=px }
            best_idx = i
        end

        ::continue::
    end

    if stick_ok and stick_fov then
        if best_score and cfg("fbaim_sticky", "bool") then
            -- 综合评分比较: 新目标必须比sticky目标好一定幅度才切换
            -- 转换SWITCH_HYST(px)到综合评分空间: px/lockR * DIST_WEIGHT_PX
            local lockR_hyst = cfg("fbaim_lock_radius", "float")
            local hyst_score = (lockR_hyst > 0) and (SWITCH_HYST / lockR_hyst * DIST_WEIGHT_PX) or 0
            if stick_fov <= best_score + hyst_score then
                best = stick_ent
                best_idx = target_idx
                best_score = stick_fov
            elseif switch_timer > 0 then
                -- 切换冷却中: sticky目标不如新目标, 但未过冷却期 → 保持不变防振荡
                best = stick_ent
                best_idx = target_idx
                best_score = stick_fov
            end
        else
            best = stick_ent
            best_idx = target_idx
        end
    end

    if best_idx then
        -- 目标变化时重置切换冷却
        if best_idx ~= target_idx then
            switch_timer = MIN_LOCK_FRAMES
        end
        target_idx = best_idx
        lost_ticks = 0
        last_target_idx = best_idx
        g_best_target = { cid=best.cid, dist=best.dist, aimPos=best.aimPos, aimAngle=best.aimAngle, ent=best.ent }
    end
end

local function resetAimState()
    g_best_target = nil
    target_idx = nil
    last_target_idx = nil
    prev_target_idx = nil
    lost_ticks = 0
    last_angles = nil
    lock_ticks = 0
    next_break_at = LOCK_BREAK_MIN
    current_vert_off = 0.0
    returning = false
    client.set_shared_int("fbaim_dbg_has_target", 0)
end

function on_create_move(cmd, local_player)
    -- 改键超时保护: 5秒(300tick)未按键自动取消
    if waiting_key then
        key_wait_tick = key_wait_tick + 1
        if key_wait_tick > 300 or input.is_key_pressed(keys.ESCAPE) then
            waiting_key = false
            key_target = nil
            key_wait_tick = 0
        end
        return
    end
    if not cfg("fbaim_enabled", "bool") then
        client.set_shared_int("fbaim_dbg_has_target", 0)
        return
    end
    if not local_player or not local_player:is_alive() then
        resetAimState()
        return
    end
    if not engine.is_in_game() then return end

    -- 观战检测: 有人观战时停止自瞄 (由on_end_scene每帧更新shared_bool, 此处仅读取)
    if cfg("fbaim_anti_spectate", "bool") and client.get_shared_bool("fbaim_has_spectator", false) then
        resetAimState()
        return
    end

    -- 缓存eyePos: 只计算一次, 供buildSortedTargets和调试共用(避免重复FFI调用)
    local myRaw = entity.get_by_index_raw(local_player:get_index())
    local cached_eyePos = nil
    if myRaw and myRaw ~= 0 then
        cached_eyePos = getShootPosition(myRaw)
    end
    if not cached_eyePos then
        local o = local_player:get_origin()
        cached_eyePos = vector.new(o.x, o.y, o.z + 64)
    end

    local always_on = cfg("fbaim_always_on", "bool")
    if not always_on then
        local aimkey = cfg("fbaim_aimkey", "int")
        if aimkey == 0 or not input.is_key_down(aimkey) then
            resetAimState()
            return
        end
    end

    buildSortedTargets(local_player, cached_eyePos)

    if not g_best_target then
        client.set_shared_int("fbaim_dbg_has_target", 0)
        -- 目标丢失: 平滑回正到玩家自然视角(不悬停)
        if last_angles then
            returning = true
            local natural = cmd:get_viewangles()
            local returned = capDelta(last_angles, natural, RETURN_SPEED)
            fixMovement(cmd, cmd:get_viewangles(), returned)
            cmd:set_viewangles(returned)
            -- 检查是否已回正完毕
            local dx = normAngle(returned.x - natural.x)
            local dy = normAngle(returned.y - natural.y)
            if math.sqrt(dx*dx + dy*dy) < 0.5 then
                returning = false
                last_angles = nil
                lock_ticks = 0
            else
                last_angles = returned
            end
        end
        return
    end

    -- 有新目标: 退出回正模式
    returning = false

    if target_idx and target_idx ~= prev_target_idx then
        last_angles = nil
    end
    prev_target_idx = target_idx

    local baseAngles = (last_angles or cmd:get_viewangles())
    local smoothed  = smoothAngle(baseAngles, g_best_target.aimAngle, SMOOTH)
    -- 距离自适应DELTA_CAP: 近距离更快跟踪, 远距离更稳定
    local active_cap
    if g_best_target.dist < DELTA_CLOSE then
        active_cap = DELTA_CAP_NEAR
    elseif g_best_target.dist < DELTA_FAR then
        active_cap = DELTA_CAP_MID
    else
        active_cap = DELTA_CAP_FAR
    end
    local capped    = capDelta(baseAngles, smoothed, active_cap)

    lock_ticks = lock_ticks + 1
    local finalAng
    if lock_ticks >= next_break_at then
        finalAng = lockBreak(capped)
        if lock_ticks >= next_break_at + math.random(1, 3) then
            lock_ticks = 0
            next_break_at = LOCK_BREAK_MIN + math.random(0, LOCK_BREAK_MAX - LOCK_BREAK_MIN)
        end
    else
        finalAng = jitterAngle(capped)
    end

    -- 应用垂直偏移预设(逐帧渐进, 不绕过DELTA_CAP)
    local target_vert = get_vertical_offset()
    local vert_diff = target_vert - current_vert_off
    if math.abs(vert_diff) > 0.01 then
        local vert_step = math.max(-VERT_SPEED, math.min(VERT_SPEED, vert_diff))
        current_vert_off = current_vert_off + vert_step
    else
        current_vert_off = target_vert
    end
    if current_vert_off ~= 0 then
        finalAng = vector.new(normAngle(finalAng.x + current_vert_off), finalAng.y, 0)
    end
    -- 存储当前激活的DELTA_CAP供调试面板显示
    client.set_shared_float("fbaim_dbg_active_cap", active_cap)

    finalAng = vector.new(
        math.max(-89, math.min(89, normAngle(finalAng.x))),
        math.max(-180, math.min(180, normAngle(finalAng.y))),
        0
    )

    fixMovement(cmd, cmd:get_viewangles(), finalAng)

    cmd:set_viewangles(finalAng)

    -- LILAC AUTOSHOOT 绕过: 确保IN_ATTACK在3帧窗口内出现>=2次
    -- 原理: LILAC检查shot前后3帧的IN_ATTACK计数, 恰好1次=自瞄嫌疑
    local player_attacking = (cmd:get_buttons() & IN_ATTACK_BIT) ~= 0
    if force_attack_next then
        cmd:set_buttons(cmd:get_buttons() | IN_ATTACK_BIT)
        force_attack_next = false
    end
    if g_best_target and player_attacking then
        force_attack_next = true  -- 下帧补一次IN_ATTACK
    end

    last_angles = finalAng

    -- 更新调试数据
    if cfg("fbaim_debug", "bool") and g_best_target then
        client.set_shared_int("fbaim_dbg_has_target", 1)
        client.set_shared_int("fbaim_dbg_target_index", g_best_target.ent and g_best_target.ent:get_index() or -1)
        client.set_shared_float("fbaim_dbg_dist", g_best_target.dist)
        local ok_sc, sc = pcall(function() return world_to_screen(g_best_target.aimPos) end)
        local pixel_dist = 0
        if ok_sc and sc then
            local w, h = engine.get_screen_size()
            pixel_dist = math.sqrt((sc.x - w/2)^2 + (sc.y - h/2)^2)
        end
        client.set_shared_float("fbaim_dbg_pixel_dist", pixel_dist)
        client.set_shared_float("fbaim_dbg_pred_pitch", g_best_target.aimAngle and g_best_target.aimAngle.x or 0)
        client.set_shared_float("fbaim_dbg_pred_yaw", g_best_target.aimAngle and g_best_target.aimAngle.y or 0)
        client.set_shared_int("fbaim_dbg_cid", g_best_target.cid or 0)
        local is_sticky = (target_idx == prev_target_idx)
        client.set_shared_int("fbaim_dbg_is_sticky", is_sticky and 1 or 0)
        -- 幽灵模式检测值
        if g_best_target.ent then
            local ok_gh, gh_val = pcall(function() return g_best_target.ent:is_ghost() end)
            client.set_shared_int("fbaim_dbg_is_ghost", ok_gh and gh_val and 1 or 0)
        else
            client.set_shared_int("fbaim_dbg_is_ghost", 0)
        end
        -- 二维距离(x-y平面)
        if g_best_target.aimPos and cached_eyePos then
            local dx2d = g_best_target.aimPos.x - cached_eyePos.x
            local dy2d = g_best_target.aimPos.y - cached_eyePos.y
            client.set_shared_float("fbaim_dbg_dist_2d", math.sqrt(dx2d*dx2d + dy2d*dy2d))
        end
        client.set_shared_float("fbaim_dbg_final_pitch", finalAng.x)
        client.set_shared_float("fbaim_dbg_final_yaw", finalAng.y)
    elseif cfg("fbaim_debug", "bool") then
        client.set_shared_int("fbaim_dbg_has_target", 0)
    end
end

local key_names = {
    [keys.MOUSE1]="MOUSE1",[keys.MOUSE2]="MOUSE2",[keys.MOUSE3]="MOUSE3",
    [keys.MOUSE4]="MOUSE4",[keys.MOUSE5]="MOUSE5",
    [keys.KEY_A]="A",[keys.KEY_B]="B",[keys.KEY_C]="C",[keys.KEY_D]="D",
    [keys.KEY_E]="E",[keys.KEY_F]="F",[keys.KEY_G]="G",[keys.KEY_H]="H",
    [keys.KEY_I]="I",[keys.KEY_J]="J",[keys.KEY_K]="K",[keys.KEY_L]="L",
    [keys.KEY_M]="M",[keys.KEY_N]="N",[keys.KEY_O]="O",[keys.KEY_P]="P",
    [keys.KEY_Q]="Q",[keys.KEY_R]="R",[keys.KEY_S]="S",[keys.KEY_T]="T",
    [keys.KEY_U]="U",[keys.KEY_V]="V",[keys.KEY_W]="W",[keys.KEY_X]="X",
    [keys.KEY_Y]="Y",[keys.KEY_Z]="Z",
    [keys.SPACE]="SPACE",[keys.SHIFT]="SHIFT",[keys.CTRL]="CTRL",[keys.ALT]="ALT",
    [keys.ESCAPE]="ESC"
}

local waiting_key   = false
local key_target    = nil
local key_wait_tick = 0  -- 改键超时计数器(5秒=300tick自动取消)

function on_end_scene()
    -- 观战检测: 每帧算一次，结果通过shared_bool传给on_create_move（避免每tick遍历）
    local specs = {}
    if cfg("fbaim_anti_spectate", "bool") then
        specs = get_spectator_list()
        client.set_shared_bool("fbaim_has_spectator", #specs > 0)

        -- 观战列表显示
        if #specs > 0 then
            if imgui.begin("##fbaim_spectator_list", 0) then
                imgui.text_colored(1.0, 0.6, 0.3, 1.0, "=== 观战列表 [" .. #specs .. "] ===")
                imgui.separator()
                for i, spec in ipairs(specs) do
                    if spec.is_dead then
                        imgui.text_colored(1.0, 0.471, 0.471, 1.0, spec.name .. " [DEAD]")
                    else
                        imgui.text(spec.name)
                    end
                end
                imgui["end"]()
            end
        end
    end

    local debug = cfg("fbaim_debug", "bool")
    if not debug then return end

    local has_target = cfg("fbaim_dbg_has_target", "int")
    if has_target == 0 then return end

    local enabled = cfg("fbaim_enabled", "bool")
    if not imgui.begin("FBAim 调试面板", 0) then
        imgui["end"]()
        return
    end

    imgui.set_window_size(340, 380, 0)

    imgui.text_colored(1.0, 0.5, 0.2, 1.0, "=== FBAim 调试面板 ===")

    local status = enabled and "运行中" or "已关闭"
    if enabled then
        imgui.text_colored(0.2, 1.0, 0.2, 1.0, "状态: " .. status)
    else
        imgui.text_colored(1.0, 0.3, 0.3, 1.0, "状态: " .. status)
    end

    imgui.separator()

    -- 目标信息
    local target_idx_val = cfg("fbaim_dbg_target_index", "int")
    local target_name = "无"
    if target_idx_val > 0 then
        local info = engine.get_player_info(target_idx_val)
        if info then
            target_name = info.name
        end
    end

    local cid_val = cfg("fbaim_dbg_cid", "int")
    local cid_name = get_cid_name(cid_val)

    imgui.text("目标: #" .. target_idx_val .. " " .. target_name)
    imgui.text("类型: " .. cid_name)
    imgui.text(string.format("三维距离: %.0f 单位", cfg("fbaim_dbg_dist", "float")))
    imgui.text(string.format("二维距离: %.0f 单位", cfg("fbaim_dbg_dist_2d", "float")))
    imgui.text(string.format("像素距离: %.1f px", cfg("fbaim_dbg_pixel_dist", "float")))
    imgui.text_colored(0.5, 0.8, 0.5, 1.0, string.format("评分权重: 3D=%.0f%% 像素=%.0f%%",
        DIST_WEIGHT_3D * 100, DIST_WEIGHT_PX * 100))

    imgui.separator()
    imgui.text_colored(1.0, 1.0, 0.5, 1.0, "角度信息:")

    imgui.text(string.format("预测俯仰: %.2f 度", cfg("fbaim_dbg_pred_pitch", "float")))
    imgui.text(string.format("最终俯仰: %.2f 度", cfg("fbaim_dbg_final_pitch", "float")))
    imgui.text(string.format("预测偏航: %.2f 度", cfg("fbaim_dbg_pred_yaw", "float")))
    imgui.text(string.format("最终偏航: %.2f 度", cfg("fbaim_dbg_final_yaw", "float")))

    imgui.separator()
    imgui.text_colored(0.6, 0.6, 0.6, 1.0, "状态标志:")
    local is_sticky = cfg("fbaim_dbg_is_sticky", "int") == 1
    local is_ghost = cfg("fbaim_dbg_is_ghost", "int") == 1
    imgui.text(string.format("粘性锁定: %s | 幽灵模式: %s | 回正: %s",
        is_sticky and "是" or "否",
        is_ghost and "是" or "否",
        returning and "是" or "否"))

    imgui.separator()
    imgui.text_colored(0.7, 0.7, 1.0, 1.0, "当前设置:")
    imgui.text(string.format("锁定半径: %.0f px", cfg("fbaim_lock_radius", "float")))
    imgui.text(string.format("最大距离: %.0f 单位", cfg("fbaim_max_dist", "float")))
    imgui.text(string.format("粘性锁定: %s", cfg("fbaim_sticky", "bool") and "开启" or "关闭"))

    imgui.separator()
    imgui.text_colored(1.0, 0.7, 0.7, 1.0, "反作弊参数:")
    imgui.text(string.format("限幅: <=%.1f° (自适应)", client.get_shared_float("fbaim_dbg_active_cap", DELTA_CAP)))
    imgui.text(string.format("抖动: %.2f - %.2f°", JITTER_MIN, JITTER_MAX))
    imgui.text(string.format("平滑: %.1f | 打断: %d~%d帧", SMOOTH, LOCK_BREAK_MIN, LOCK_BREAK_MAX))
    imgui.text(string.format("断锁计数: %d/%d", lock_ticks, next_break_at))

    -- 垂直偏移状态
    local vert_manual = cfg("fbaim_vertical_offset", "float")
    if vert_manual ~= 0 then
        imgui.separator()
        imgui.text_colored(0.6, 1.0, 0.8, 1.0, "垂直偏移:")
        imgui.text(string.format("偏移: %+.2f 度", vert_manual))
    end

    imgui["end"]()
end

function on_paint()
    -- 观战提示：有人观战时显示红色警告文字
    if cfg("fbaim_anti_spectate", "bool") and client.get_shared_bool("fbaim_has_spectator", false) then
        local w, h = engine.get_screen_size()
        if w > 0 and h > 0 then
            draw.string(fonts.ESP_NAME, w / 2, h * 0.15, 1.0, 0.2, 0.2, 1.0, text_align.CENTERX, "SPECTATING - AIM PAUSED")
        end
    end

    if not cfg("fbaim_draw_fov", "bool") then return end
    if not cfg("fbaim_enabled", "bool") then return end
    local lp = client.get_local_player()
    if not lp or not lp:is_alive() then return end
    local w, h = engine.get_screen_size()
    if w <= 0 or h <= 0 then return end
    local lockR = cfg("fbaim_lock_radius", "float")
    local r = math.max(5, lockR)
    local cx, cy = math.floor(w / 2), math.floor(h / 2)
    local segs = 64
    for i = 1, segs do
        local a1 = (i - 1) / segs * math.pi * 2
        local a2 = i / segs * math.pi * 2
        draw.line(
            math.floor(cx + r * math.cos(a1)), math.floor(cy + r * math.sin(a1)),
            math.floor(cx + r * math.cos(a2)), math.floor(cy + r * math.sin(a2)),
            1.0, 0.3, 0.3, 0.5
        )
    end
end

menu.add_main_tab("FMC的自瞄",function()
    local c,v

    c,v=imgui.checkbox("启用", cfg("fbaim_enabled","bool"))
    if c then setcfg("fbaim_enabled","bool",v) end

    c,v=imgui.checkbox("常开模式", cfg("fbaim_always_on","bool"))
    if c then setcfg("fbaim_always_on","bool",v) end

    if not cfg("fbaim_always_on","bool") then
        local ck=cfg("fbaim_aimkey","int")
        local kn = key_names[ck] or "MOUSE4"
        local bt=(waiting_key and key_target=="fbaim_aimkey") and "..." or kn
        if imgui.button(bt) then waiting_key=true;key_target="fbaim_aimkey" end
        imgui.same_line();imgui.text("自瞄热键")

        if waiting_key and key_target=="fbaim_aimkey" then
            for k,n in pairs(key_names) do
                if input.is_key_pressed(k) then
                    if k==keys.ESCAPE then waiting_key=false;key_target=nil
                    else setcfg("fbaim_aimkey","int",k);waiting_key=false;key_target=nil end
                    break
                end
            end
        end
    end

    imgui.spacing();imgui.separator()

    imgui.columns(2, "aim_panels", false)
    imgui.set_column_width(0, imgui.get_window_width() * 0.5 - 8)

    imgui.text_colored(0.3,1,0.3,1,"[幸存者] 特感目标")
    imgui.spacing()

    c,v=imgui.checkbox("暗鬼 Smoker", cfg("fbaim_smoker","bool"))
    if c then setcfg("fbaim_smoker","bool",v) end
    c,v=imgui.checkbox("爆血者 Boomer", cfg("fbaim_boomer","bool"))
    if c then setcfg("fbaim_boomer","bool",v) end
    c,v=imgui.checkbox("猎手 Hunter", cfg("fbaim_hunter","bool"))
    if c then setcfg("fbaim_hunter","bool",v) end
    c,v=imgui.checkbox("腐液者 Spitter", cfg("fbaim_spitter","bool"))
    if c then setcfg("fbaim_spitter","bool",v) end
    c,v=imgui.checkbox("小丑 Jockey", cfg("fbaim_jockey","bool"))
    if c then setcfg("fbaim_jockey","bool",v) end
    c,v=imgui.checkbox("冲锋者 Charger", cfg("fbaim_charger","bool"))
    if c then setcfg("fbaim_charger","bool",v) end
    c,v=imgui.checkbox("Tank", cfg("fbaim_tank","bool"))
    if c then setcfg("fbaim_tank","bool",v) end
    -- c,v=imgui.checkbox("巫女 Witch", cfg("fbaim_witch","bool"))
    -- if c then setcfg("fbaim_witch","bool",v) end

    imgui.next_column()

    imgui.text_colored(1,0.5,0,1,"[特感] 幸存者目标")
    imgui.spacing()

    imgui.text_colored(0.5,0.5,0.5,1, "自动检测 队伍=3")
    imgui.text_colored(0.5,0.5,0.5,1, "按住热键 → 锁定幸存者")

    c,v=imgui.checkbox("幸存者 / 机器人", cfg("fbaim_survivors","bool"))
    if c then setcfg("fbaim_survivors","bool",v) end
    imgui.text_colored(0.5,0.5,0.5,1, "(仅幸存者侧)")

    imgui.columns(1)
    imgui.spacing();imgui.separator()

    c,v=imgui.slider_float("锁定半径 (像素)", cfg("fbaim_lock_radius","float"), 10.0, 1000.0)
    if c then setcfg("fbaim_lock_radius","float",v) end
    imgui.same_line()
    c,v=imgui.checkbox("显示圈", cfg("fbaim_draw_fov","bool"))
    if c then setcfg("fbaim_draw_fov","bool",v) end

    c,v=imgui.slider_float("最大距离", cfg("fbaim_max_dist","float"), 200.0, 8192.0)
    if c then setcfg("fbaim_max_dist","float",v) end

    c,v=imgui.checkbox("粘性锁定", cfg("fbaim_sticky","bool"))
    if c then setcfg("fbaim_sticky","bool",v) end
    imgui.spacing()
    c,v=imgui.checkbox("观战检测 (有人观战→停自瞄)", cfg("fbaim_anti_spectate","bool"))
    if c then setcfg("fbaim_anti_spectate","bool",v) end

    imgui.spacing();imgui.separator()

    -- 垂直偏移
    c,v=imgui.slider_float("垂直偏移 (度)", cfg("fbaim_vertical_offset","float"), -10.0, 10.0)
    if c then setcfg("fbaim_vertical_offset","float",v) end
    imgui.same_line()
    imgui.text_colored(0.6, 0.6, 0.6, 1.0, "(+=偏低, -=偏高)")

    imgui.spacing();imgui.separator()

    -- 调试功能
    imgui.text_colored(0.5, 0.8, 1.0, 1.0, "调试功能")
    c,v=imgui.checkbox("调试叠加层", cfg("fbaim_debug","bool"))
    if c then setcfg("fbaim_debug","bool",v) end
    imgui.same_line()
    imgui.text_colored(0.6, 0.6, 0.6, 1.0, "(实时显示瞄准数据)")

    imgui.spacing();imgui.separator()
    imgui.text_colored(0.3,0.9,0.3,1,"反作弊绕过 (LILAC+SMAC)")
    imgui.text_colored(0.5,0.5,0.5,1,
        string.format("自适应限幅: 近<%.0f→%.1f° 中→%.1f° 远>%.0f→%.1f°  当前:%.1f°",
            DELTA_CLOSE, DELTA_CAP_NEAR, DELTA_CAP_MID, DELTA_FAR, DELTA_CAP_FAR,
            client.get_shared_float("fbaim_dbg_active_cap", DELTA_CAP)))
    imgui.text_colored(0.5,0.5,0.5,1,
        string.format("平滑=%.1f 抖动=%.2f-%.2f°  打断=%d~%dt  计数:%d/%d",
            SMOOTH, JITTER_MIN, JITTER_MAX, LOCK_BREAK_MIN, LOCK_BREAK_MAX, lock_ticks, next_break_at))
    imgui.text_colored(0.5,0.8,0.5,1,
        string.format("评分: 3D权重%.0f%% + 像素权重%.0f%% (两者都近优先)",
            DIST_WEIGHT_3D * 100, DIST_WEIGHT_PX * 100))
    imgui.spacing()
    imgui.text_colored(1,0.2,0.2,1,"脚本FMC开发  适用于Heaven  测试版本 1.05")
    imgui.spacing()
    imgui.separator()
    imgui.text_colored(0.6,0.6,0.8,1,"=== 修复记录 ===")
    imgui.text_colored(0.5,0.5,0.5,1,"1.修复乱锁问题 -> 锁屏幕中心最近目标")
    imgui.text_colored(0.5,0.5,0.5,1,"2.增加矩阵投影绘制 + 锁定圈范围控制")
    imgui.text_colored(0.5,0.5,0.5,1,"3.Charger撞人特化(dist<85且倒地->跳过)")
    imgui.text_colored(0.5,0.5,0.5,1,"4.修复幽灵模式锁定(is_ghost API)")
    imgui.text_colored(0.5,0.5,0.5,1,"5.world_to_screen改用aimPos(胸部)非origin(脚底)")
    imgui.text_colored(0.5,0.5,0.5,1,"6.新增调试叠加层 + 距离分段修正 + 垂直偏移预设")
    imgui.text_colored(0.5,0.5,0.5,1,"7.反作弊参数全面优化(基于LILAC/SMAC源码逆向)")
    imgui.text_colored(0.5,0.5,0.5,1,"8.距离自适应DELTA_CAP(近144°/s 中108°/s 远90°/s)")
end)

function on_unload()
    _G.__fb_aim_guard = nil
    g_best_target = nil
    target_idx = nil
    last_target_idx = nil
    prev_target_idx = nil
    lost_ticks = 0
    last_angles = nil
    lock_ticks = 0
    next_break_at = LOCK_BREAK_MIN
    current_vert_off = 0.0
    returning = false
    client.print("[FBAim] Unloaded")
end

client.print("[FBAim v2] Loaded - FULL SILENT + LILAC/SMAC Bypass + FFI EyePos + Hunter/Jockey Optimize")





