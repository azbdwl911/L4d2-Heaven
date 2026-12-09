-- ============================================================
-- Tank + Infected Aim (合并 TankAim.lua + Target Based Aim Infected)
-- 带可选反作弊绕过 (参考 firebullaim.lua)
-- ============================================================

if _G.__tank_infected_aim_guard then
    client.print("[TankInfectedAim] Already loaded — duplicate blocked")
    return
end
_G.__tank_infected_aim_guard = true

-- ============================================================
-- 默认配置
-- ============================================================
if client.get_shared_bool("tia_initialized", nil) == nil then
    client.set_shared_bool("tia_initialized", true)

    client.set_shared_bool("tia_enabled", true)
    client.set_shared_bool("tia_bypass", false)
    client.set_shared_bool("tia_debug", false)
    client.set_shared_int("tia_aimkey", keys.MOUSE4)

    -- Tank 投石
    client.set_shared_bool("tia_tank_enabled", true)
    client.set_shared_int("tia_throw_style", 1)
    client.set_shared_float("tia_rock_speed", 1450.0)
    client.set_shared_float("tia_gravity", 800.0)
    client.set_shared_float("tia_launch_offset", 55.0)
    client.set_shared_float("tia_target_offset", 40.0)
    client.set_shared_float("tia_pitch_offset", 2.0)
    client.set_shared_float("tia_tank_smooth", 1.0)
    client.set_shared_float("tia_tank_max_range", 2500.0)
    client.set_shared_bool("tia_tank_high_arc", false)

    -- Infected 近战
    client.set_shared_bool("tia_infected_enabled", true)
    client.set_shared_bool("tia_infected_lock_enabled", false)
    client.set_shared_int("tia_infected_selected_idx", 0)
    client.set_shared_float("tia_infected_fov", 180.0)
    client.set_shared_float("tia_infected_smooth", 1.0)
    client.set_shared_float("tia_infected_max_dist", 8192.0)
    client.set_shared_bool("tia_infected_head", true)
    client.set_shared_bool("tia_infected_silent", false)
end

-- ============================================================
-- 反作弊绕过参数 (from firebullaim.lua)
-- ============================================================
local BYP_DELTA_CLOSE     = 300.0
local BYP_DELTA_FAR       = 800.0
local BYP_DELTA_CAP_NEAR  = 1.8
local BYP_DELTA_CAP_MID   = 1.5
local BYP_DELTA_CAP_FAR   = 1.2
local BYP_JITTER_MIN      = 0.20
local BYP_JITTER_MAX      = 0.35
local BYP_SMOOTH          = 4.5
local BYP_LOCK_BREAK_MIN  = 100
local BYP_LOCK_BREAK_MAX  = 180

local byp_jitter_cur_x = 0.0
local byp_jitter_cur_y = 0.0
local byp_jitter_target_x = 0.0
local byp_jitter_target_y = 0.0
local byp_jitter_reseed_counter = 0
local byp_lock_ticks = 0
local byp_next_break_at = BYP_LOCK_BREAK_MIN
local byp_last_angles = nil
local byp_smooth_variation = 1.0
local byp_smooth_var_timer = 0

-- Charger 连撞状态
local charger_last_target_idx = 0
local charger_target_pinned = {}

-- ============================================================
-- 数学辅助
-- ============================================================
local function normalizeAngle(angle)
    while angle > 180 do angle = angle - 360 end
    while angle < -180 do angle = angle + 360 end
    return angle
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
    local dp = normalizeAngle(aa.x - va.x)
    local dy = normalizeAngle(aa.y - va.y)
    return math.sqrt(dp * dp + dy * dy)
end

local function smoothAngles(current, target, factor)
    if factor <= 0 then return target end
    local dx = normalizeAngle(target.x - current.x)
    local dy = normalizeAngle(target.y - current.y)
    local s = 1.0 / factor
    return vector.new(
        normalizeAngle(current.x + dx * s),
        normalizeAngle(current.y + dy * s),
        0
    )
end

local function capDelta(cur, target, max_d)
    local dx = normalizeAngle(target.x - cur.x)
    local dy = normalizeAngle(target.y - cur.y)
    local d = math.sqrt(dx*dx + dy*dy)
    if d <= max_d then return target end
    local sc = max_d / d
    return vector.new(
        normalizeAngle(cur.x + dx * sc),
        normalizeAngle(cur.y + dy * sc),
        0
    )
end

local function updateBypassJitter()
    byp_jitter_reseed_counter = byp_jitter_reseed_counter + 1
    if byp_jitter_reseed_counter >= 6 then
        byp_jitter_reseed_counter = 0
        local mag_x = BYP_JITTER_MIN + math.random() * (BYP_JITTER_MAX - BYP_JITTER_MIN)
        local mag_y = BYP_JITTER_MIN + math.random() * (BYP_JITTER_MAX - BYP_JITTER_MIN)
        local sign_x = (math.random() < 0.5) and 1 or -1
        local sign_y = (math.random() < 0.5) and 1 or -1
        byp_jitter_target_x = sign_x * mag_x
        byp_jitter_target_y = sign_y * mag_y
    end
    byp_jitter_cur_x = byp_jitter_cur_x + (byp_jitter_target_x - byp_jitter_cur_x) * 0.35
    byp_jitter_cur_y = byp_jitter_cur_y + (byp_jitter_target_y - byp_jitter_cur_y) * 0.35
end

local function jitterAngle(ang)
    return vector.new(
        normalizeAngle(ang.x + byp_jitter_cur_x),
        normalizeAngle(ang.y + byp_jitter_cur_y),
        0
    )
end

local function lockBreak(ang)
    return jitterAngle(ang)
end

local function applyBypass(currentAngles, targetAngles, dist)
    updateBypassJitter()

    byp_smooth_var_timer = byp_smooth_var_timer + 1
    if byp_smooth_var_timer >= 10 + math.random(0, 8) then
        byp_smooth_var_timer = 0
        byp_smooth_variation = 0.75 + math.random() * 0.50
    end

    local baseAngles = byp_last_angles or currentAngles
    local effective_smooth = BYP_SMOOTH * byp_smooth_variation
    local smoothed = smoothAngles(baseAngles, targetAngles, effective_smooth)

    local active_cap
    if dist < BYP_DELTA_CLOSE then
        active_cap = BYP_DELTA_CAP_NEAR
    elseif dist < BYP_DELTA_FAR then
        active_cap = BYP_DELTA_CAP_MID
    else
        active_cap = BYP_DELTA_CAP_FAR
    end
    local capped = capDelta(baseAngles, smoothed, active_cap)

    byp_lock_ticks = byp_lock_ticks + 1
    local finalAng
    if byp_lock_ticks >= byp_next_break_at then
        finalAng = lockBreak(capped)
        if byp_lock_ticks >= byp_next_break_at + math.random(1, 3) then
            byp_lock_ticks = 0
            byp_next_break_at = BYP_LOCK_BREAK_MIN + math.random(0, BYP_LOCK_BREAK_MAX - BYP_LOCK_BREAK_MIN)
        end
    else
        finalAng = jitterAngle(capped)
    end

    finalAng = vector.new(
        math.max(-89, math.min(89, normalizeAngle(finalAng.x))),
        math.max(-180, math.min(180, normalizeAngle(finalAng.y))),
        0
    )

    byp_last_angles = finalAng
    return finalAng
end

-- ============================================================
-- Tank 投石物理
-- ============================================================
local function getThrowStylePreset(style)
    if style == 0 then return 1250.0, 35.0
    elseif style == 1 then return 1450.0, 55.0
    elseif style == 2 then return 1650.0, 75.0 end
    return 1450.0, 55.0
end

local function calcProjectilePitch(dx, dy, dz, rock_speed, gravity, use_high_arc)
    local dist_2d = math.sqrt(dx * dx + dy * dy)
    local h = dz
    local v0 = rock_speed
    local g = gravity

    if dist_2d < 1.0 then
        return math.deg(math.atan2(-h, 1.0))
    end

    local a = (g * dist_2d * dist_2d) / (2.0 * v0 * v0)
    local b = -dist_2d
    local c = h + a
    local disc = b * b - 4.0 * a * c

    if disc < 0 then
        local max_dist = math.sqrt((v0 * v0 * (v0 * v0 + 2.0 * g * h)) / (g * g))
        if max_dist <= 0 then max_dist = 1.0 end
        local beyond = math.max(0, dist_2d - max_dist)
        local pitch = -45.0 - beyond * 0.02
        if pitch < -89.0 then pitch = -89.0 end
        return pitch
    end

    local tan_theta
    if use_high_arc then
        tan_theta = (-b + math.sqrt(disc)) / (2.0 * a)
    else
        tan_theta = (-b - math.sqrt(disc)) / (2.0 * a)
    end

    return -math.deg(math.atan(tan_theta))
end

-- ============================================================
-- 目标选择
-- ============================================================
local function isSurvivorPinned(ent)
    if not ent then return false end
    if ent:is_incapacitated() then return true end
    local ok, hang = pcall(function() return ent:is_hanging_from_ledge() end)
    if ok and hang then return true end
    return false
end

local function findClosestSurvivor(local_player, max_dist, exclude_set)
    local eye_pos = local_player:get_eye_position()
    local local_idx = local_player:get_index()
    local max_clients = engine.get_max_clients()

    local best_target = nil
    local best_dist = max_dist + 1.0

    for i = 1, max_clients do
        if i ~= local_idx and not (exclude_set and exclude_set[i]) then
            local ent = entity.get_by_index(i)
            if ent and ent:is_alive() and ent:get_team() == 2 then
                if not isSurvivorPinned(ent) then
                    local target_pos = ent:get_origin()
                    local dist = vector.distance(eye_pos, target_pos)
                    if dist < best_dist then
                        best_dist = dist
                        best_target = ent
                    end
                end
            end
        end
    end

    return best_target, best_dist
end

local function getLockedTarget(local_player, locked_idx, max_dist)
    if locked_idx <= 0 then return nil end
    local player = entity.get_by_index(locked_idx)
    if not player or not player:is_alive() then return nil end
    if player:get_team() ~= 2 then return nil end
    if isSurvivorPinned(player) then return nil end

    local eye_pos = local_player:get_eye_position()
    local target_pos = player:get_origin()
    local dist = vector.distance(eye_pos, target_pos)
    if dist > max_dist then return nil end

    return player, dist
end

-- ============================================================
-- Tank 投石自瞄
-- ============================================================
local function updateTankAim(cmd, local_player)
    if not client.get_shared_bool("tia_tank_enabled", true) then return end
    if local_player:get_zombie_class() ~= 8 then return end

    local target, dist = findClosestSurvivor(local_player, client.get_shared_float("tia_tank_max_range", 2500.0))
    if not target then return end

    local tank_origin = local_player:get_origin()
    local launch_offset = client.get_shared_float("tia_launch_offset", 55.0)
    local launch_pos = vector.new(tank_origin.x, tank_origin.y, tank_origin.z + launch_offset)

    local target_origin = target:get_origin()
    local target_offset = client.get_shared_float("tia_target_offset", 40.0)
    local target_pos = vector.new(target_origin.x, target_origin.y, target_origin.z + target_offset)

    local rock_speed = client.get_shared_float("tia_rock_speed", 1450.0)
    local gravity = client.get_shared_float("tia_gravity", 800.0)
    local pitch_offset = client.get_shared_float("tia_pitch_offset", 2.0)
    local high_arc = client.get_shared_bool("tia_tank_high_arc", false)

    local dx = target_pos.x - launch_pos.x
    local dy = target_pos.y - launch_pos.y
    local dz = target_pos.z - launch_pos.z

    local pred_pitch = calcProjectilePitch(dx, dy, dz, rock_speed, gravity, high_arc)
    local yaw = math.deg(math.atan2(dy, dx))
    local final_pitch = pred_pitch + pitch_offset

    local target_angles = vector.new(final_pitch, yaw, 0)
    local current_angles = cmd:get_viewangles()

    local final_angles
    if client.get_shared_bool("tia_bypass", false) then
        final_angles = applyBypass(current_angles, target_angles, dist)
    else
        local smooth = client.get_shared_float("tia_tank_smooth", 1.0)
        final_angles = smoothAngles(current_angles, target_angles, smooth)
        final_angles.x = normalizeAngle(final_angles.x)
        final_angles.y = normalizeAngle(final_angles.y)
        byp_last_angles = final_angles
    end

    cmd:set_viewangles(final_angles)
    engine.set_view_angles(final_angles)
end

-- ============================================================
-- Infected 近战自瞄
-- ============================================================
local function updateInfectedAim(cmd, local_player)
    if not client.get_shared_bool("tia_infected_enabled", true) then return end

    local lock_enabled = client.get_shared_bool("tia_infected_lock_enabled", false)
    local locked_idx = client.get_shared_int("tia_infected_selected_idx", 0)
    local max_dist = client.get_shared_float("tia_infected_max_dist", 8192.0)
    local target, dist

    if lock_enabled and locked_idx > 0 then
        target, dist = getLockedTarget(local_player, locked_idx, max_dist)
    else
        -- Charger: 50距离内进入过则标记为已撞, 复活/松热键前一直排除
        local is_charger = (local_player:get_zombie_class() == 6)
        if is_charger and charger_last_target_idx > 0 then
            local last_ent = entity.get_by_index(charger_last_target_idx)
            if last_ent and last_ent:is_alive() then
                local my_pos = local_player:get_origin()
                local last_pos = last_ent:get_origin()
                local dx = my_pos.x - last_pos.x
                local dy = my_pos.y - last_pos.y
                local hit_dist_2d = math.sqrt(dx * dx + dy * dy)
                if isSurvivorPinned(last_ent) then
                    charger_target_pinned[charger_last_target_idx] = true
                elseif hit_dist_2d <= 50.0 then
                    -- 水平距离门槛 + 冲锋速度校验, 避免擦边误标
                    local my_vel = local_player:get_velocity()
                    local speed = math.sqrt(my_vel.x * my_vel.x + my_vel.y * my_vel.y)
                    if speed >= 220.0 then
                        charger_target_pinned[charger_last_target_idx] = true
                    end
                end
            end
        end

        local exclude_set = nil
        if is_charger and next(charger_target_pinned) then
            exclude_set = charger_target_pinned
        end
        target, dist = findClosestSurvivor(local_player, max_dist, exclude_set)
    end

    if not target then
        charger_last_target_idx = 0
        return
    end

    local eye_pos = local_player:get_eye_position()
    local target_pos = target:get_origin()
    local aim_pos = client.get_shared_bool("tia_infected_head", true) and target:get_eye_position() or target_pos
    local target_angles = calcAngle(eye_pos, aim_pos)
    local current_angles = cmd:get_viewangles()

    local final_angles
    if client.get_shared_bool("tia_bypass", false) then
        final_angles = applyBypass(current_angles, target_angles, dist)
    else
        local smooth = client.get_shared_float("tia_infected_smooth", 1.0)
        final_angles = smoothAngles(current_angles, target_angles, smooth)
        final_angles.x = normalizeAngle(final_angles.x)
        final_angles.y = normalizeAngle(final_angles.y)
        byp_last_angles = final_angles
    end

    cmd:set_viewangles(final_angles)
    if not client.get_shared_bool("tia_infected_silent", false) then
        engine.set_view_angles(final_angles)
    end

    charger_last_target_idx = target:get_index()
end

-- ============================================================
-- 主逻辑
-- ============================================================
function on_create_move(cmd, local_player)
    if not cmd or not local_player then return end
    if not local_player:is_alive() then return end
    if not engine.is_in_game() then return end
    if local_player:get_team() ~= 3 then return end
    if not client.get_shared_bool("tia_enabled", true) then return end

    local aim_key = client.get_shared_int("tia_aimkey", keys.MOUSE4)
    if not input.is_key_down(aim_key) then
        byp_last_angles = nil
        charger_last_target_idx = 0
        charger_target_pinned = {}
        return
    end

    local zc = local_player:get_zombie_class()
    if zc == 8 then
        updateTankAim(cmd, local_player)
    else
        updateInfectedAim(cmd, local_player)
    end
end

-- ============================================================
-- 菜单
-- ============================================================
local key_names = {}
for k, v in pairs(keys) do
    if type(v) == "number" then
        key_names[v] = k
    end
end

local function drawKeyButton(current_key, target)
    local kn = key_names[current_key] or "MOUSE4"
    local label = target .. "_btn"
    if imgui.button(kn .. "##" .. label) then
        return true
    end
    return false
end

local waiting_key = false
local waiting_target = nil

menu.add_main_tab("Tank + Infected", function()
    local changed, val

    imgui.text_colored(1.0, 0.5, 0.2, 1.0, "Tank Rock + Infected Melee Aim")
    imgui.separator()

    changed, val = imgui.checkbox("启用", client.get_shared_bool("tia_enabled", true))
    if changed then client.set_shared_bool("tia_enabled", val) end

    imgui.spacing()
    imgui.text_colored(1.0, 0.8, 0.4, 1.0, "统一热键")
    imgui.same_line()
    local aimkey = client.get_shared_int("tia_aimkey", keys.MOUSE4)
    local akn = key_names[aimkey] or "MOUSE4"
    local bt = waiting_key and waiting_target == "aimkey" and "..." or akn
    if imgui.button(bt .. "##tia_aimkey") then waiting_key = true; waiting_target = "aimkey" end

    if waiting_key and waiting_target == "aimkey" then
        for k, n in pairs(key_names) do
            if input.is_key_pressed(k) then
                if k == keys.ESCAPE then
                    waiting_key = false; waiting_target = nil
                else
                    client.set_shared_int("tia_aimkey", k)
                    waiting_key = false; waiting_target = nil
                end
                break
            end
        end
    end

    imgui.spacing(); imgui.separator()

    changed, val = imgui.checkbox("反作弊绕过 (默认关闭)", client.get_shared_bool("tia_bypass", false))
    if changed then client.set_shared_bool("tia_bypass", val) end
    imgui.text_colored(0.6, 0.6, 0.6, 1.0, "勾选后启用 firebullaim 风格的角度限幅/抖动/lock-break")

    imgui.spacing(); imgui.separator()

    -- Tank 设置
    imgui.text_colored(0.3, 1.0, 0.3, 1.0, "Tank 投石自瞄")
    changed, val = imgui.checkbox("启用Tank投石", client.get_shared_bool("tia_tank_enabled", true))
    if changed then client.set_shared_bool("tia_tank_enabled", val) end

    local style = client.get_shared_int("tia_throw_style", 1)
    local styles = {"低手 (Underhand)", "侧手 (Side)", "高手 (Overhand)"}
    changed, val = imgui.combo("投掷风格", style, styles)
    if changed then
        client.set_shared_int("tia_throw_style", val)
        local speed, launch = getThrowStylePreset(val)
        client.set_shared_float("tia_rock_speed", speed)
        client.set_shared_float("tia_launch_offset", launch)
    end

    changed, val = imgui.slider_float("石块初速", client.get_shared_float("tia_rock_speed", 1450.0), 400.0, 2000.0)
    if changed then client.set_shared_float("tia_rock_speed", val) end

    changed, val = imgui.slider_float("重力", client.get_shared_float("tia_gravity", 800.0), 400.0, 1200.0)
    if changed then client.set_shared_float("tia_gravity", val) end

    changed, val = imgui.slider_float("出手高度", client.get_shared_float("tia_launch_offset", 55.0), 0.0, 120.0)
    if changed then client.set_shared_float("tia_launch_offset", val) end

    changed, val = imgui.slider_float("目标高度", client.get_shared_float("tia_target_offset", 40.0), 0.0, 80.0)
    if changed then client.set_shared_float("tia_target_offset", val) end

    changed, val = imgui.slider_float("俯仰补偿", client.get_shared_float("tia_pitch_offset", 2.0), -20.0, 20.0)
    if changed then client.set_shared_float("tia_pitch_offset", val) end

    changed, val = imgui.checkbox("高抛弹道", client.get_shared_bool("tia_tank_high_arc", false))
    if changed then client.set_shared_bool("tia_tank_high_arc", val) end

    changed, val = imgui.slider_float("Tank平滑", client.get_shared_float("tia_tank_smooth", 1.0), 1.0, 20.0)
    if changed then client.set_shared_float("tia_tank_smooth", val) end

    changed, val = imgui.slider_float("最大射程", client.get_shared_float("tia_tank_max_range", 2500.0), 500.0, 5000.0)
    if changed then client.set_shared_float("tia_tank_max_range", val) end

    imgui.spacing(); imgui.separator()

    -- Infected 设置
    imgui.text_colored(1.0, 0.4, 0.4, 1.0, "感染者近战自瞄")
    changed, val = imgui.checkbox("启用感染者自瞄", client.get_shared_bool("tia_infected_enabled", true))
    if changed then client.set_shared_bool("tia_infected_enabled", val) end

    changed, val = imgui.checkbox("启用玩家指定锁定", client.get_shared_bool("tia_infected_lock_enabled", false))
    if changed then client.set_shared_bool("tia_infected_lock_enabled", val) end

    local player_names = {"[ None ]"}
    local player_indices = {0}
    local current_selection_idx = 0
    local saved_idx = client.get_shared_int("tia_infected_selected_idx", 0)

    local max_clients = engine.get_max_clients()
    for i = 1, max_clients do
        local player = entity.get_by_index(i)
        if player and player:get_team() == 2 and player:is_alive() then
            local info = engine.get_player_info(i)
            local name = (info and info.name and info.name ~= "") and info.name or ("Player #" .. i)
            table.insert(player_names, name)
            table.insert(player_indices, i)
            if i == saved_idx then
                current_selection_idx = #player_names - 1
            end
        end
    end

    changed, val = imgui.combo("选择玩家", current_selection_idx, player_names)
    if changed then
        client.set_shared_int("tia_infected_selected_idx", player_indices[val + 1] or 0)
    end

    changed, val = imgui.slider_float("视野范围", client.get_shared_float("tia_infected_fov", 180.0), 1.0, 360.0)
    if changed then client.set_shared_float("tia_infected_fov", val) end

    changed, val = imgui.slider_float("感染者平滑", client.get_shared_float("tia_infected_smooth", 1.0), 1.0, 20.0)
    if changed then client.set_shared_float("tia_infected_smooth", val) end

    changed, val = imgui.slider_float("最大距离", client.get_shared_float("tia_infected_max_dist", 8192.0), 100.0, 8192.0)
    if changed then client.set_shared_float("tia_infected_max_dist", val) end

    changed, val = imgui.checkbox("瞄头", client.get_shared_bool("tia_infected_head", true))
    if changed then client.set_shared_bool("tia_infected_head", val) end

    changed, val = imgui.checkbox("静默瞄准", client.get_shared_bool("tia_infected_silent", false))
    if changed then client.set_shared_bool("tia_infected_silent", val) end
end)

function on_unload()
    _G.__tank_infected_aim_guard = nil
    client.print("[TankInfectedAim] Unloaded")
end

