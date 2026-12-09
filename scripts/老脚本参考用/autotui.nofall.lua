-- AutoShove++ with Network Monitor
-- Made by twilight

-- 初始化共享变量
if client.get_shared_bool("autoshove_enabled", nil) == nil then
    client.set_shared_bool("autoshove_enabled", false)
    client.set_shared_float("autoshove_range", 78.0)
    client.set_shared_float("autoshove_delay", 0.0)
    client.set_shared_bool("autoshove_silent", true)
    client.set_shared_bool("autoshove_legit", false)

    client.set_shared_bool("autoshove_target_hunter", true)
    client.set_shared_bool("autoshove_target_jockey", true)
    -- client.set_shared_bool("autoshove_target_smoker", true)
    -- client.set_shared_bool("autoshove_target_spitter", true)
    client.set_shared_bool("autoshove_target_boomer", true)
end

-- 全局变量
local zombie_names = {
    [1] = "Smoker",
    [2] = "Boomer",
    [3] = "Hunter",
    [4] = "Spitter",
    [5] = "Jockey"
}

local NOFALL_THRESHOLD = 560.0
local NOFALL_SEQUENCE_SHIFT = 90000

local last_shove_time = 0
local last_server_ip = ""
local last_connection_reset_time = 0

-- 网络状态数据
local netdata = {
    last_update = 0,
    cached_stats = {}
}

-- 格式化时间
local function format_time(seconds)
    if seconds < 60 then
        return string.format("%.1f秒", seconds)
    elseif seconds < 3600 then
        local minutes = math.floor(seconds / 60)
        local secs = seconds % 60
        return string.format("%d分%.1f秒", minutes, secs)
    else
        local hours = math.floor(seconds / 3600)
        local minutes = math.floor((seconds % 3600) / 60)
        local secs = seconds % 60
        return string.format("%d时%d分%.1f秒", hours, minutes, secs)
    end
end

local function calc_angle(src, dst)
    local delta = vector.new(
        dst.x - src.x,
        dst.y - src.y,
        dst.z - src.z
    )
    
    local hyp = math.sqrt(delta.x * delta.x + delta.y * delta.y)
    
    local pitch = math.deg(math.atan2(-delta.z, hyp))
    local yaw = math.deg(math.atan2(delta.y, delta.x))
    
    return vector.new(pitch, yaw, 0)
end

local function normalize_angle(angle)
    while angle > 180 do angle = angle - 360 end
    while angle < -180 do angle = angle + 360 end
    return angle
end

local function is_entity_behind_player(local_player, entity)
    local local_angles = local_player:get_eye_angles()
    local eye_pos = local_player:get_eye_position()
    local target_pos = entity:get_origin()
    
    local to_target = calc_angle(eye_pos, target_pos)
    
    local yaw_diff = normalize_angle(to_target.y - local_angles.y)
    
    return math.abs(yaw_diff) > 90
end

local function can_shove_now()
    local gv = get_global_vars()
    if not gv then return false end
    
    local current_time = gv.curtime
    local delay = client.get_shared_float("autoshove_delay", 0.5)

    if current_time - last_shove_time >= delay then
        last_shove_time = current_time
        return true
    end
    
    return false
end

local function is_target_enabled(z_class)
    local name = zombie_names[z_class]
    if not name then return false end
    local key = "autoshove_target_" .. name:lower()
    return client.get_shared_bool(key, false)
end

-- 智能推搡判断函数
local function should_shove_entity(local_player, entity, range)
    local eye_pos = local_player:get_eye_position()
    local target_pos = entity:get_origin()
    local dist = vector.distance(eye_pos, target_pos)

    local z_class = entity:get_zombie_class()

    if not is_target_enabled(z_class) then
        return false
    end

    local effective_range = range
    if z_class == 2 then
        effective_range = 105
    end

    if dist > effective_range then
        return false
    end

    local legit_mode = client.get_shared_bool("autoshove_legit", false)
    if legit_mode and is_entity_behind_player(local_player, entity) then
        return false
    end

    return true
end

-- 更新网络数据
local function update_network_stats()
    if not engine.is_connected() then
        netdata.cached_stats = { "未连接到服务器" }
        return
    end

    local net = engine.get_net_channel_info()
    if not net then
        netdata.cached_stats = { "无法获取网络信息" }
        return
    end

    local serverAddress = net.address or "未知"

    netdata.cached_stats = {
        string.format("服务器: %s", serverAddress),
        string.format("延迟 发送/接收: %.1f / %.1f 毫秒", net.latency_out * 1000, net.latency_in * 1000),
        string.format("丢包: %.2f%% | 阻塞: %.2f%%", net.loss_out * 100, net.choke_out * 100),
        string.format("速度: %.1f KB/s 发送 | %.1f KB/s 接收", net.data_out / 1024, net.data_in / 1024),
        string.format("数据包: %.1f/秒 发送 | %.1f/秒 接收", net.packets_out, net.packets_in),
        string.format("总流量: %.2f MB 发送 | %.2f MB 接收", net.total_data_out / 1024 / 1024, net.total_data_in / 1024 / 1024),
        string.format("已连接: %.1f 秒", net.time_connected),
        string.format("超时时间: %.1f秒 | 正在超时: %s", net.timeout_seconds, tostring(net.is_timing_out))
    }
end

-- 绘制网络状态界面
function on_end_scene()
    local now = os.clock()
    if now - netdata.last_update > 1.0 then
        update_network_stats()
        netdata.last_update = now
    end

    if imgui.begin("视奸状态", 0) then
        if netdata.cached_stats and #netdata.cached_stats > 0 then
            for _, line in ipairs(netdata.cached_stats) do
                imgui.text(line)
            end
        else
            imgui.text("正在获取数据...")
        end
        
        imgui.separator()
        imgui.text_colored(0.7, 1.0, 0.7, 1.0, "自动推重置机制")
        
        if engine.is_connected() then
            local net = engine.get_net_channel_info()
            if net and net.address then
                imgui.text(string.format("当前IP: %s", net.address))
                
                if net.time_connected then
                    imgui.text(string.format("连接时间: %s", format_time(net.time_connected)))
                    
                    local time_to_reset = 60 - (net.time_connected % 60)
                    imgui.text(string.format("下次重置: %s", format_time(time_to_reset)))
                end
            end
        else
            imgui.text("未连接到服务器，重置机制未激活")
        end
        
        imgui.text("基于连接时间，每1分钟重置一次")
        
        imgui["end"]()
    end
end

function on_create_move_prediction(cmd, local_player)
    if not cmd or not local_player then return end
    if not local_player:is_alive() then return end
    if not engine.is_in_game() then return end
    if local_player:get_team() ~= 2 then return end

    -- 通过网络状态检测重置自动推功能
    -- 【功能检查】：这段代码逻辑正确
    -- 1. 检查是否连接到服务器
    -- 2. 检测服务器IP变化，变化时立即重置
    -- 3. 每1分钟（60秒）重置一次
    -- 4. 重置时设置 last_shove_time = -9999 确保可以立即推
    local gv = get_global_vars()
    if gv then
        if engine.is_connected() then
            local net = engine.get_net_channel_info()
            if net and net.address then
                local server_ip = net.address
                local current_time_connected = net.time_connected or 0

                if server_ip ~= last_server_ip then
                    last_server_ip = server_ip
                    last_connection_reset_time = current_time_connected
                    last_shove_time = -9999
                    client.print("服务器变化，自动推功能已重置")
                elseif current_time_connected < last_connection_reset_time then
                    last_connection_reset_time = current_time_connected
                    last_shove_time = -9999
                    client.print("重新连接，自动推功能已重置")
                elseif current_time_connected > 0 then
                    local current_minute = math.floor(current_time_connected / 60)
                    local last_reset_minute = math.floor(last_connection_reset_time / 60)

                    if current_minute > last_reset_minute then
                        last_connection_reset_time = current_time_connected
                        last_shove_time = -9999
                        client.print("自动推功能已重置（连接时间：" .. format_time(current_time_connected) .. "）")
                    end
                end
            end
        end
    end

    local pAddr = entity.get_by_index_raw(local_player:get_index())
    local eb = modules.get_engine_base()
    local ptr1 = memory.read_int(eb + 4352236)
    local netChannel = (ptr1 ~= 0) and memory.read_int(ptr1 + 24) or 0

    if pAddr ~= 0 and netChannel ~= 0 then
        local tickbase = memory.read_float(pAddr + 0x11FC)
        local cond1 = memory.read_int(pAddr + 0x1F84)

        if (tickbase > NOFALL_THRESHOLD) or (cond1 ~= 0) then
            local currentSeq = memory.read_int(netChannel + 8)
            memory.write_int(netChannel + 8, currentSeq + NOFALL_SEQUENCE_SHIFT, false)
        end
    end

    local enabled = client.get_shared_bool("autoshove_enabled", false)
    if not enabled then return end

    if not can_shove_now() then return end

    local range = client.get_shared_float("autoshove_range", 78.0)
    local silent = client.get_shared_bool("autoshove_silent", true)
    local legit_mode = client.get_shared_bool("autoshove_legit", false)

    local eye_pos = local_player:get_eye_position()
    local max_clients = engine.get_max_clients()
    
    for i = 1, max_clients do
        local entity = entity.get_by_index(i)
        
        if entity and entity:is_alive() and entity:get_team() == 3 then
            if not entity:is_ghost() then
                local z_class = entity:get_zombie_class()
                
                if is_target_enabled(z_class) then
                    if should_shove_entity(local_player, entity, range) then
                        if legit_mode then
                            local current_buttons = cmd:get_buttons()
                            cmd:set_buttons(current_buttons | buttons.IN_ATTACK2)
                        else
                            local aim_angles = calc_angle(eye_pos, entity:get_eye_position())
                            
                            cmd:set_viewangles(aim_angles)
                            
                            if not silent then
                                engine.set_view_angles(aim_angles)
                            end
                            
                            local current_buttons = cmd:get_buttons()
                            cmd:set_buttons(current_buttons | buttons.IN_ATTACK2)
                        end
                        
                        return
                    end
                end
            end
        end
        
        ::continue::
    end
end

menu.add_sub_tab("Aimbot", "自动推++", function()
    local changed, new_val
    
    imgui.separator()
    imgui.text_colored(1.0, 0.4, 0.4, 1.0, "原作者:twilight FMC二改融合翻译")
    imgui.text_colored(0.3, 1.0, 0.3, 1.0, "✓ 无下落保护 已启用")
    imgui.separator()
    
    changed, new_val = imgui.checkbox("启用自动推", client.get_shared_bool("autoshove_enabled", false))
    if changed then client.set_shared_bool("autoshove_enabled", new_val) end
    
    imgui.spacing()
    imgui.text_colored(0.7, 0.7, 1.0, 1.0, "通用设置")
    imgui.separator()
    
    changed, new_val = imgui.slider_float("推搡范围 (单位)", client.get_shared_float("autoshove_range", 78.0), 78.0, 92.0)
    if changed then client.set_shared_float("autoshove_range", new_val) end
    
    changed, new_val = imgui.slider_float("推搡延迟 (秒)", client.get_shared_float("autoshove_delay", 0.0), 0.0, 2.0)
    if changed then client.set_shared_float("autoshove_delay", new_val) end
    
    imgui.spacing()
    imgui.text_colored(0.7, 1.0, 0.7, 1.0, "模式设置")
    imgui.separator()
    
    changed, new_val = imgui.checkbox("静默推搡", client.get_shared_bool("autoshove_silent", true))
    if changed then client.set_shared_bool("autoshove_silent", new_val) end
    imgui.same_line()
    imgui.text_colored(0.6, 0.6, 0.6, 1.0, "(隐藏视角突变)")
    
    changed, new_val = imgui.checkbox("Legit模式", client.get_shared_bool("autoshove_legit", false))
    if changed then client.set_shared_bool("autoshove_legit", new_val) end
    imgui.same_line()
    imgui.text_colored(0.6, 0.6, 0.6, 1.0, "(无视角突变，仅正面目标)")
    
    imgui.spacing()
    imgui.text_colored(1.0, 1.0, 0.7, 1.0, "目标选择")
    imgui.separator()
    
    changed, new_val = imgui.checkbox("Hunter", client.get_shared_bool("autoshove_target_hunter", false))
    if changed then client.set_shared_bool("autoshove_target_hunter", new_val) end
    
    changed, new_val = imgui.checkbox("Jockey", client.get_shared_bool("autoshove_target_jockey", false))
    if changed then client.set_shared_bool("autoshove_target_jockey", new_val) end

    -- changed, new_val = imgui.checkbox("Smoker", client.get_shared_bool("autoshove_target_smoker", false))
    -- if changed then client.set_shared_bool("autoshove_target_smoker", new_val) end

    -- changed, new_val = imgui.checkbox("Spitter", client.get_shared_bool("autoshove_target_spitter", false))
    -- if changed then client.set_shared_bool("autoshove_target_spitter", new_val) end
    
    changed, new_val = imgui.checkbox("Boomer", client.get_shared_bool("autoshove_target_boomer", false))
    if changed then client.set_shared_bool("autoshove_target_boomer", new_val) end
    
    imgui.spacing()
    imgui.separator()
    imgui.text_colored(0.5, 0.5, 0.5, 1.0, "激活目标:")
    local active_names = {}
    if client.get_shared_bool("autoshove_target_hunter", false) then table.insert(active_names, "Hunter") end
    if client.get_shared_bool("autoshove_target_jockey", false) then table.insert(active_names, "Jockey") end
    -- if client.get_shared_bool("autoshove_target_smoker", false) then table.insert(active_names, "Smoker") end
    -- if client.get_shared_bool("autoshove_target_spitter", false) then table.insert(active_names, "Spitter") end
    if client.get_shared_bool("autoshove_target_boomer", false) then table.insert(active_names, "Boomer") end
    
    if #active_names > 0 then
        imgui.text_colored(0.7, 0.7, 0.7, 1.0, table.concat(active_names, ", "))
    else
        imgui.text_colored(0.8, 0.3, 0.3, 1.0, "未选择")
    end
end)

client.print("网络状态面板 + 无下落保护 已加载")




