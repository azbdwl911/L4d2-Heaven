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
-- Anti-Cheat Bypass Parameters (LILAC + SMAC)
-- ============================================================
local DELTA_CAP       = 6.0
local JITTER_MIN      = 0.05
local JITTER_MAX      = 0.35
local SMOOTH          = 5.0
local AIMLOCK_BREAK   = 12
local AIMLOCK_JITTER  = 1.8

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
    [5] = 265, [6] = 99, [8] = 276,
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
    { "fbaim_lock_radius", "float", 200.0 },  -- 像素半径，锁定圈大小
    { "fbaim_always_on", "bool",  false },
    { "fbaim_max_dist",  "float", 8192.0 },
    { "fbaim_aimkey",    "int",   keys.MOUSE4 },
    { "fbaim_wallcheck", "bool",  false  },
    { "fbaim_sticky",    "bool",  true  },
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

local function isVisible(eyePos, origin, entIdx, cid, ent)
    local start_t = { x = eyePos.x, y = eyePos.y, z = eyePos.z }
    local targetRaw = entity.get_by_index_raw(entIdx)

    -- 统一用 eye_position 作为基准（与 getAimPosition 对齐）
    local baseZ = origin.z
    local ok_ep, ep = pcall(function() return ent:get_eye_position() end)
    if ok_ep and ep then
        local eye_down = AIM_EYE_DOWN[cid] or DEFAULT_EYE_DOWN
        if cid == CID.Hunter or cid == CID.Jockey then
            local dz = math.abs(ep.z - origin.z)
            if dz > 20 then
                local air_extra = (cid == CID.Jockey) and 4 or 6
                baseZ = ep.z - (eye_down + air_extra)
            else
                local ok_f, flags = pcall(function() return ent:get_flags() end)
                if ok_f and flags and bit.band(flags, 4) ~= 0 then
                    local crouch_extra = (cid == CID.Jockey) and 2 or 4
                    baseZ = ep.z - (eye_down + crouch_extra)
                else
                    baseZ = ep.z - eye_down
                end
            end
        else
            baseZ = ep.z - eye_down
        end
    end

    local heights
    if cid == CID.Jockey then
        heights = { baseZ + 10, baseZ, baseZ - 13 }
    elseif cid == CID.Hunter then
        heights = { baseZ + 12, baseZ, baseZ - 14 }
    else
        heights = { baseZ + 16, baseZ, baseZ - 14 }
    end

    for _, hz in ipairs(heights) do
        local pt = { x = origin.x, y = origin.y, z = hz }

        local tr
        local ok = pcall(function()
            tr = trace.clip_ray_to_entity(start_t, pt, entIdx)
        end)
        if ok and tr and tr.did_hit then
            return true
        end

        local tr2
        local ok2 = pcall(function()
            tr2 = trace.line(start_t, pt)
        end)
        if ok2 and tr2 then
            if tr2.fraction > 0.97 then return true end
            if tr2.entity_index and tr2.entity_index == entIdx then return true end
            if tr2.entity and targetRaw and tr2.entity == targetRaw then return true end
        end
    end

    return false
end

-- 瞄准位置：基于眼睛位置往下偏移（参考和平精英骨骼方案）
-- eye_position 始终在头部区域，往下偏移=胸部，自动适应任何模型高度
local AIM_EYE_DOWN = {
    -- 眼睛往下偏移量（单位），正值表示从眼睛往脚方向
    [CID.Tank]    = 22,   -- 大个子，眼睛高，偏移大
    [CID.Charger] = 20,
    [CID.Smoker]  = 20,
    [CID.Spitter] = 20,
    [CID.Boomer]  = 18,   -- 矮胖
    [CID.Hunter]  = 20,
    [CID.Jockey]  = 14,   -- 最矮，偏移最小
}
local DEFAULT_EYE_DOWN = 20

local function getAimPosition(origin, ent, cid)
    -- 统一用 eye_position 作为基准
    local ok_ep, ep = pcall(function() return ent:get_eye_position() end)
    if not ok_ep or not ep then
        -- fallback: 用 origin + 固定值
        local z = 38
        return { x = origin.x, y = origin.y, z = origin.z + z }
    end

    local eye_down = AIM_EYE_DOWN[cid] or DEFAULT_EYE_DOWN

    -- Hunter/Jockey 空中状态特殊处理
    if cid == CID.Hunter or cid == CID.Jockey then
        local dz = math.abs(ep.z - origin.z)
        if dz > 20 then
            -- 空中扑人/骑人：模型拉长/前倾，眼睛位置偏高，多往下偏移
            local air_extra = (cid == CID.Jockey) and 4 or 6
            return { x = origin.x, y = origin.y, z = ep.z - (eye_down + air_extra) }
        end
        -- 蹲伏状态：眼睛自然降低，但再额外降低一点确保打到胸
        local ok_f, flags = pcall(function() return ent:get_flags() end)
        if ok_f and flags and bit.band(flags, 4) ~= 0 then
            local crouch_extra = (cid == CID.Jockey) and 2 or 4
            return { x = origin.x, y = origin.y, z = ep.z - (eye_down + crouch_extra) }
        end
    end

    -- 默认：眼睛往下偏移到上胸部
    return { x = origin.x, y = origin.y, z = ep.z - eye_down }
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
    local jx = (math.random()*2-1)*(JITTER_MIN+math.random()*(JITTER_MAX-JITTER_MIN))
    local jy = (math.random()*2-1)*(JITTER_MIN+math.random()*(JITTER_MAX-JITTER_MIN))
    return vector.new(normAngle(ang.x+jx), normAngle(ang.y+jy), 0)
end

local function lockBreak(ang)
    local jx = (math.random()*2-1)*AIMLOCK_JITTER
    local jy = (math.random()*2-1)*AIMLOCK_JITTER
    return vector.new(normAngle(ang.x+jx), normAngle(ang.y+jy), 0)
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

local g_best_target = nil
local last_angles   = nil
local lock_ticks    = 0
local target_idx    = nil
local last_target_idx = nil
local prev_target_idx = nil
local lost_ticks     = 0
local LOST_RETAIN    = 3
local SWITCH_HYST    = 30  -- 切换阈值(px): 新目标必须比当前目标好这么多才切换（防乱跳）

local function buildSortedTargets(local_player)
    g_best_target = nil

    local localIdx = local_player:get_index()
    local localRaw = entity.get_by_index_raw(localIdx)

    local eyePos
    if localRaw and localRaw ~= 0 then
        eyePos = getShootPosition(localRaw)
    end
    if not eyePos then
        local o = local_player:get_origin()
        eyePos = vector.new(o.x, o.y, o.z + 64)
    end

    local viewAngles = local_player:get_eye_angles()
    local maxDist    = cfg("fbaim_max_dist", "float")
    local fovLimit   = cfg("fbaim_fov",      "float")
    local maxEnts    = engine.get_max_clients()

    local localZc = 0
    if local_player:get_team() == 3 then
        localZc = local_player:get_zombie_class() or 0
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
                if team ~= local_player:get_team() then
                    local ok = false
                    if team == 2 then ok = (local_player:get_team() == 3) or cfg("fbaim_survivors", "bool")
                    elseif team == 3 then
                        local zc = ent:get_zombie_class() or 0
                        ok = (zc == 1 and cfg("fbaim_smoker",  "bool"))
                          or (zc == 2 and cfg("fbaim_boomer",  "bool"))
                          or (zc == 3 and cfg("fbaim_hunter",  "bool"))
                          or (zc == 4 and cfg("fbaim_spitter", "bool"))
                          or (zc == 5 and cfg("fbaim_jockey",  "bool"))
                          or (zc == 6 and cfg("fbaim_charger", "bool"))
                          or (zc == 8 and cfg("fbaim_tank",    "bool"))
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
                            local aimAng = calcAngle(eyePos, aimPos)
                            -- [注释] 纯矩阵模式，FOV 过滤暂时关闭
                            -- local fov = getFov(viewAngles, aimAng)
                            -- if fov <= fovLimit then
                                if not cfg("fbaim_wallcheck", "bool") or isVisible(eyePos, origin, target_idx, cid, ent) then
                                    stick_ent = { cid=cid, dist=dist, aimPos=aimPos, aimAngle=aimAng }
                            -- sticky 评分: 矩阵投影 → 像素距离 + 圈内过滤（投影 aimPos 对齐瞄准点）
                            local ok_sc, sc = pcall(function() return world_to_screen(aimPos) end)
                            local lockR = cfg("fbaim_lock_radius", "float")
                            if ok_sc and sc then
                                local w, h = engine.get_screen_size()
                                local px = math.sqrt((sc.x - w/2)^2 + (sc.y - h/2)^2)
                                if px <= lockR then
                                    stick_fov = px
                                else
                                    stick_fov = nil  -- 超出圈，不保留sticky
                                end
                            else
                                stick_fov = nil  -- 矩阵不可用
                            end
                                    if stick_fov then
                                        stick_ok = true
                                    end
                                end
                            -- end  -- [注释] FOV过滤结束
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
        if team == lt then goto continue end
        if team == 2 then
            if lt ~= 3 and not cfg("fbaim_survivors", "bool") then goto continue end
        elseif team == 3 then
            local zc = ent:get_zombie_class() or 0
            if zc == 1 and not cfg("fbaim_smoker",  "bool") then goto continue end
            if zc == 2 and not cfg("fbaim_boomer",  "bool") then goto continue end
            if zc == 3 and not cfg("fbaim_hunter",  "bool") then goto continue end
            if zc == 4 and not cfg("fbaim_spitter", "bool") then goto continue end
            if zc == 5 and not cfg("fbaim_jockey",  "bool") then goto continue end
            if zc == 6 and not cfg("fbaim_charger", "bool") then goto continue end
            if zc == 8 and not cfg("fbaim_tank",    "bool") then goto continue end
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
        local aimAng = calcAngle(eyePos, aimPos)
        -- [注释] 纯矩阵模式，FOV 过滤暂时关闭
        -- local fov = getFov(viewAngles, aimAng)
        -- if fov > fovLimit then goto continue end

        if cfg("fbaim_wallcheck", "bool") and not isVisible(eyePos, origin, i, aim_cid, ent) then goto continue end

        -- 评分: 矩阵投影 → 屏幕像素距离 + 圈内过滤
        -- local score = fov  -- [备用] 纯FOV模式
        local lockR = cfg("fbaim_lock_radius", "float")
        local score
        local ok_sc, sc = pcall(function() return world_to_screen(aimPos) end)
        if ok_sc and sc then
            local w, h = engine.get_screen_size()
            score = math.sqrt((sc.x - w/2)^2 + (sc.y - h/2)^2)
            if score > lockR then goto continue end  -- 超出锁定圈，跳过
        else
            goto continue  -- 矩阵不可用，跳过
        end

        if not best_score or score < best_score then
            best_score = score
            best = { cid=aim_cid, dist=dist, aimPos=aimPos, aimAngle=aimAng }
            best_idx = i
        end

        ::continue::
    end

    if stick_ok and stick_fov then
        if best_score and cfg("fbaim_sticky", "bool") then
            -- 准心优先模式：新目标必须比当前目标好 SWITCH_HYST px 以上才切换（防乱跳）
            if stick_fov <= best_score + SWITCH_HYST then
                best = stick_ent
                best_idx = target_idx
            end
        else
            best = stick_ent
            best_idx = target_idx
        end
    end

    if best_idx then
        target_idx = best_idx
        lost_ticks = 0
        last_target_idx = best_idx
        g_best_target = { cid=best.cid, dist=best.dist, aimPos=best.aimPos, aimAngle=best.aimAngle }
    end
end

function on_create_move(cmd, local_player)
    if waiting_key then return end
    if not cfg("fbaim_enabled", "bool") then return end
    if not local_player or not local_player:is_alive() then
        g_best_target = nil
        target_idx = nil
        last_target_idx = nil
        prev_target_idx = nil
        lost_ticks = 0
        last_angles = nil
        lock_ticks = 0
        return
    end
    if not engine.is_in_game() then return end

    local always_on = cfg("fbaim_always_on", "bool")
    if not always_on then
        local aimkey = cfg("fbaim_aimkey", "int")
        if aimkey == 0 or not input.is_key_down(aimkey) then
            g_best_target = nil
            target_idx = nil
            last_target_idx = nil
            prev_target_idx = nil
            lost_ticks = 0
            last_angles = nil
            lock_ticks = 0
            return
        end
    end

    buildSortedTargets(local_player)

    if not g_best_target then return end

    if target_idx and target_idx ~= prev_target_idx then
        last_angles = nil
    end
    prev_target_idx = target_idx

    local baseAngles = (last_angles or cmd:get_viewangles())
    local smoothed  = smoothAngle(baseAngles, g_best_target.aimAngle, SMOOTH)
    local capped    = capDelta(baseAngles, smoothed, DELTA_CAP)

    lock_ticks = lock_ticks + 1
    local finalAng
    if lock_ticks >= AIMLOCK_BREAK then
        finalAng = lockBreak(capped)
        if lock_ticks >= AIMLOCK_BREAK+math.random(1,3) then lock_ticks=0 end
    else
        finalAng = jitterAngle(capped)
    end

    finalAng = vector.new(
        math.max(-89, math.min(89, normAngle(finalAng.x))),
        math.max(-180, math.min(180, normAngle(finalAng.y))),
        0
    )

    fixMovement(cmd, cmd:get_viewangles(), finalAng)

    cmd:set_viewangles(finalAng)

    last_angles = finalAng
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

function on_end_scene()
end

function on_paint()
    if not cfg("fbaim_draw_fov", "bool") then return end
    if not cfg("fbaim_enabled", "bool") then return end
    local lp = client.get_local_player()
    if not lp or not lp:is_alive() then return end
    local w, h = draw.get_screen_size()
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

    c,v=imgui.checkbox("掩体检测 (射线)", cfg("fbaim_wallcheck","bool"))
    if c then setcfg("fbaim_wallcheck","bool",v) end
    imgui.same_line()
    c,v=imgui.checkbox("粘性锁定", cfg("fbaim_sticky","bool"))
    if c then setcfg("fbaim_sticky","bool",v) end

    imgui.spacing();imgui.separator()
    imgui.text_colored(0.3,0.9,0.3,1,"反作弊绕过 (LILAC+SMAC)")
    imgui.text_colored(0.5,0.5,0.5,1,
        string.format("限幅<=%.1f° 平滑=%.1f 抖动=%.2f-%.2f°  打断=%dt  计数:%d/%d",
            DELTA_CAP, SMOOTH, JITTER_MIN, JITTER_MAX, AIMLOCK_BREAK, lock_ticks, AIMLOCK_BREAK))
    imgui.spacing()
    imgui.text_colored(1,0.2,0.2,1,"脚本FMC开发  适用于Heaven  测试版本 1.04")
    imgui.spacing()
    imgui.separator()
    imgui.text_colored(0.6,0.6,0.8,1,"=== 修复记录 ===")
    imgui.text_colored(0.5,0.5,0.5,1,"1.修复乱锁问题 -> 锁屏幕中心最近目标")
    imgui.text_colored(0.5,0.5,0.5,1,"2.增加矩阵投影绘制 + 锁定圈范围控制")
    imgui.text_colored(0.5,0.5,0.5,1,"3.Charger撞人特化(dist<85且倒地->跳过)")
    imgui.text_colored(0.5,0.5,0.5,1,"4.修复幽灵模式锁定(is_ghost API)")
    imgui.text_colored(0.5,0.5,0.5,1,"5.world_to_screen改用aimPos(胸部)非origin(脚底)")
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
    client.print("[FBAim] Unloaded")
end

client.print("[FBAim v2] Loaded - FULL SILENT + LILAC/SMAC Bypass + FFI EyePos + Hunter/Jockey Optimize")

