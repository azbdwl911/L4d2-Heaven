--=============================================================================
-- LILAC + SMAC Dual Anti-Cheat Bypass BunnyHop + Strafe
-- Based on original by aika
-- Bypass: LILAC BHOP detection + SMAC Speedhack detection
--=============================================================================

local IN_JUMP = 2
local IN_SPEED = 1024
local MOVETYPE_WALK = 2
local MOVETYPE_NOCLIP = 8
local MOVETYPE_LADDER = 9
local MOVETYPE_OBSERVER = 10

if client.get_shared_bool("bhop_dual_initialized", nil) == nil then
    client.set_shared_bool("bhop_dual_initialized", true)
    client.set_shared_bool("bhop_enabled", false)
    client.set_shared_bool("strafe_enabled", false)
    client.set_shared_int("bhop_key", 32)
end

local function normalize_rad(angle)
    angle = angle % (2 * math.pi)
    if angle > math.pi then
        angle = angle - 2 * math.pi
    elseif angle < -math.pi then
        angle = angle + 2 * math.pi
    end
    return angle
end

local function angle_diff_rad(a1, a2)
    return normalize_rad(a1 - a2)
end

local function is_key_down(k)
    if k == 0 then return false end
    local ok, res = pcall(function() return input.is_key_down(k) end)
    if ok then return res end
    ok, res = pcall(function() return client.is_key_down(k) end)
    if ok then return res end
    return false
end

local function get_random_range(min_val, max_val)
    return min_val + math.random() * (max_val - min_val)
end

--=============================================================================
-- LILAC + SMAC: 稳定节奏状态机
--=============================================================================
local max_consecutive = 2       -- 实际 3 次起跳一组，下一次落地只松 1 tick，给 LILAC High 留足余量
local consecutive_bhops = 0     -- 当前稳定连跳计数
local break_next_ground = false -- 下一次落地执行 1 tick 松跳
local prime_release_ground = true -- 启用后先松一次地面跳，清掉旧检测窗口
local air_ticks = 0             -- 离地后的 tick 计数
local last_was_ground = false

local function reset_bhop_stats()
    consecutive_bhops = 0
    break_next_ground = false
    prime_release_ground = true
    air_ticks = 0
    last_was_ground = false
end

local function apply_bhop(cmd, local_player, jump_active)
    local buttons = cmd:get_buttons()
    local on_ground = local_player:is_on_ground()
    local landed_this_tick = on_ground and not last_was_ground

    if not jump_active then
        reset_bhop_stats()
        last_was_ground = on_ground
        return
    end

    if on_ground then
        air_ticks = 0

        if prime_release_ground or break_next_ground then
            -- 只松开 1 个地面 tick，避免旧版 2~5 tick 随机延迟导致“卡脚”。
            cmd:set_buttons(buttons & ~IN_JUMP)
            prime_release_ground = false
            break_next_ground = false
            consecutive_bhops = 0
        else
            cmd:set_buttons(buttons | IN_JUMP)

            if landed_this_tick then
                consecutive_bhops = consecutive_bhops + 1
                if consecutive_bhops >= max_consecutive then
                    break_next_ground = true
                end
            end
        end
    else
        air_ticks = air_ticks + 1

        if air_ticks == 2 or air_ticks == 5 then
            -- 空中两次单 tick 上升沿；随后继续松开，保证下一次落地仍有干净边沿。
            cmd:set_buttons(buttons | IN_JUMP)
        else
            cmd:set_buttons(buttons & ~IN_JUMP)
        end
    end

    last_was_ground = on_ground
end

local function apply_strafe(cmd, local_player)
    local move_type = local_player:get_move_type()
    if move_type == MOVETYPE_NOCLIP or move_type == MOVETYPE_LADDER or move_type == MOVETYPE_OBSERVER then return end
    if local_player:is_on_ground() then return end

    local velocity = local_player:get_velocity()
    local speed = math.sqrt(velocity.x^2 + velocity.y^2)
    if speed < 2 then return end

    local max_speed = 250
    local air_accel = 300
    local wish_speed = 300

    local term = (wish_speed / air_accel) / max_speed * 100.0 / speed

    local perfect_delta = 0.0
    if term > -1.0 and term < 1.0 then
        perfect_delta = math.acos(term)
    end

    if perfect_delta ~= 0.0 then
        local view_angles = cmd:get_viewangles()
        local yaw_rad = math.rad(view_angles.y)

        local vel_dir = math.atan2(velocity.y, velocity.x) - yaw_rad
        local wish_ang = math.atan2(-cmd:get_sidemove(), cmd:get_forwardmove())

        local delta = angle_diff_rad(vel_dir, wish_ang)

        local human_error = get_random_range(-0.05, 0.05)
        perfect_delta = perfect_delta + human_error

        local move_dir = delta < 0.0 and (vel_dir + perfect_delta) or (vel_dir - perfect_delta)

        local speed_variation = get_random_range(0.92, 1.0)
        cmd:set_forwardmove(math.cos(move_dir) * 450 * speed_variation)
        cmd:set_sidemove(-math.sin(move_dir) * 450 * speed_variation)
    end
end

function on_create_move(cmd, local_player)
    if not cmd or not local_player or not local_player:is_alive() then return end

    if local_player:get_move_type() ~= MOVETYPE_WALK then
        reset_bhop_stats()
        return
    end

    local buttons = cmd:get_buttons()

    if client.get_shared_bool("bhop_enabled", false) then
        local bhop_key = client.get_shared_int("bhop_key", 0)
        local key_active = false

        if bhop_key == 0 then
            key_active = (buttons & IN_JUMP) ~= 0
        else
            key_active = is_key_down(bhop_key)
        end

        if key_active then
            cmd:set_buttons(buttons | IN_JUMP)
            apply_bhop(cmd, local_player, true)
        else
            reset_bhop_stats()
        end
    else
        reset_bhop_stats()
    end

    if client.get_shared_bool("strafe_enabled", false) then
        apply_strafe(cmd, local_player)
    end
end

function on_end_scene()
    if not menu.is_open() then return end

    if not imgui.begin("连跳助手+", 0) then
        imgui["end"]()
        return
    end

    imgui.text_colored(0.3, 0.8, 1.0, 1.0, "LILAC + SMAC 双重反作弊绕过")
    imgui.separator()

    local bhop_enabled = client.get_shared_bool("bhop_enabled", false)
    local changed, val = imgui.checkbox("启用连跳", bhop_enabled)
    if changed then
        client.set_shared_bool("bhop_enabled", val)
        bhop_enabled = val
        reset_bhop_stats()
        client.print("[连跳+] " .. (val and "已启用" or "已禁用"))
    end

    local keys = {"任意（跳跃键绑定）", "空格", "Alt", "Shift", "V", "C"}
    local codes = {0, 32, 18, 16, 86, 67}
    local current_key = client.get_shared_int("bhop_key", 0)
    local current_idx = 0
    for i, v in ipairs(codes) do
        if v == current_key then
            current_idx = i - 1
            break
        end
    end

    local k_changed, k_val = imgui.combo("连跳按键", current_idx, keys)
    if k_changed then
        client.set_shared_int("bhop_key", codes[k_val + 1])
        client.print("[连跳+] 按键设置为 " .. keys[k_val + 1])
    end

    imgui.separator()

    local strafe_enabled = client.get_shared_bool("strafe_enabled", false)
    changed, val = imgui.checkbox("自动侧身", strafe_enabled)
    if changed then
        client.set_shared_bool("strafe_enabled", val)
        strafe_enabled = val
        client.print("[连跳+] 侧身" .. (val and "已启用" or "已禁用"))
    end

    if strafe_enabled then
        if imgui.begin_child("strafe_panel", 0, 60, true) then
            imgui.text_colored(0.4, 0.8, 1.0, 1.0, "模式: 拟人化侧身")
            imgui.text_colored(0.7, 0.7, 0.7, 1.0, "• 微小角度误差")
            imgui.text_colored(0.7, 0.7, 0.7, 1.0, "• 速度随机波动")
        end
        imgui.end_child()

        local lp = client.get_local_player()
        if lp and lp:is_alive() and not lp:is_on_ground() then
            local vel = lp:get_velocity()
            local sp = math.sqrt(vel.x^2 + vel.y^2)
            imgui.text_colored(0.7, 0.7, 0.7, 1.0, string.format("速度: %.1f", sp))
        end
    end

    imgui.spacing()
    imgui.separator()

    imgui.text_colored(0.4, 1.0, 0.4, 1.0, "反检测状态:")
    imgui.text_colored(0.6, 0.6, 0.6, 1.0, "[LILAC] 连续次数: " .. consecutive_bhops .. "/" .. max_consecutive)
    imgui.text_colored(0.6, 0.6, 0.6, 1.0, "[LILAC] 下次松跳: " .. (prime_release_ground and "初始化落地" or (break_next_ground and "下次落地" or (math.max(0, max_consecutive - consecutive_bhops) .. " 次后"))))
    imgui.text_colored(0.6, 0.6, 0.6, 1.0, "[SMAC] 空中切边 tick: " .. air_ticks)

    imgui.spacing()
    imgui.separator()

    imgui.text_colored(0.5, 0.5, 0.5, 1.0, "按住跳跃键激活")
    if bhop_enabled then
        imgui.text_colored(0.0, 1.0, 0.0, 1.0, "● 运行中 (双重安全)")
    else
        imgui.text_colored(1.0, 0.0, 0.0, 1.0, "○ 未激活")
    end

    imgui["end"]()
end

client.print("[连跳+] LILAC+SMAC 双重反作弊绕过已加载")

