-- ============================================================
-- Auto Charger Level 自动近战 Charger 练级
-- 参考 HeavenL4D2 API 重写 (HeavenLuaDocumentation.html)
-- 功能: Charger 冲锋接近时自动挥近战命中 (练近战/刷伤害)
-- 预测: 近战判定距离 + 冲锋速度 × (挥刀提前量 + 网络延迟)
-- ============================================================

-- ============================================================
-- 重复加载保护
-- ============================================================
if _G.__acl_guard then
    client.print("[AutoCharger] Already loaded — duplicate blocked")
    return
end
_G.__acl_guard = true

-- ============================================================
-- 常量 (对应 HeavenL4D2 全局常量: team.* / zombie_class.*)
-- ============================================================
local SURVIVOR_TEAM = 2     -- team.SURVIVORS
local INFECTED_TEAM = 3     -- team.INFECTED
local CHARGER_ZC    = 6     -- zombie_class.CHARGER
local APPROACH_DOT  = 100.0 -- 速度在"朝向玩家"方向上的最小投影分量

-- ============================================================
-- 配置默认值
-- ============================================================
local DEFAULTS = {
    { "acl_enabled",       "bool",  false },   -- 总开关
    { "acl_melee_reach",   "float", 100.0 },   -- 近战判定距离 (单位)
    { "acl_swing_lead",    "float", 0.15  },   -- 挥刀提前量 (秒)
    { "acl_trigger_speed", "float", 250.0 },   -- 判定"冲锋中"的最小速度
    { "acl_swing_cooldown","float", 0.5   },   -- 两次挥刀的最小间隔 (秒)
    { "acl_facing_only",   "bool",  true  },   -- 仅对朝向自己的 Charger 挥刀
    { "acl_debug",         "bool",  false },   -- 调试输出
}

local CFG_GETTERS = {
    bool  = client.get_shared_bool,
    int   = client.get_shared_int,
    float = client.get_shared_float,
}
local CFG_SETTERS = {
    bool  = client.set_shared_bool,
    int   = client.set_shared_int,
    float = client.set_shared_float,
}

for _, d in ipairs(DEFAULTS) do
    CFG_SETTERS[d[2]](d[1], d[3])
end

local function cfg(key, typ)       return CFG_GETTERS[typ](key) end
local function setcfg(key, typ, v) CFG_SETTERS[typ](key, v)    end

-- ============================================================
-- 状态 (模块级, 同一会话内持续)
-- ============================================================
local acl_last_swing  = 0.0
local acl_last_debug  = 0.0

-- ============================================================
-- 工具函数
-- ============================================================
-- 计算实体移动速度 (单位/秒); 读不到时返回 0
local function get_speed(ent)
    local ok, vel = pcall(function() return ent:get_velocity() end)
    if not ok or not vel then return 0.0 end
    return math.sqrt(vel.x * vel.x + vel.y * vel.y + vel.z * vel.z)
end

-- 判断实体速度是否朝向目标点 (点积投影)
local function is_approaching(vel, origin, target)
    local dx = target.x - origin.x
    local dy = target.y - origin.y
    local dz = target.z - origin.z
    local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
    if dist < 1.0 then return true end
    local dot = (vel.x * dx + vel.y * dy + vel.z * dz) / dist
    return dot > APPROACH_DOT
end

-- 读取出站延迟 (秒). HeavenL4D2 的 net 是 table, 用 .latency_out 属性
local function get_latency_seconds()
    local net = engine.get_net_channel_info()
    if not net then return 0.0 end
    local lat = tonumber(net.latency_out) or 0.0
    if lat < 0 then lat = 0 end
    if lat > 0.3 then lat = 0.3 end
    return lat
end

-- ============================================================
-- on_create_move: 主逻辑
-- ============================================================
function on_create_move(cmd, local_player)
    if not cfg("acl_enabled", "bool") then return end
    if not cmd or not local_player then return end
    if not local_player:is_alive() then return end
    if not engine.is_in_game() then return end
    if local_player:get_team() ~= SURVIVOR_TEAM then return end

    -- 挥刀冷却
    local now = os.clock()
    if now - acl_last_swing < cfg("acl_swing_cooldown", "float") then return end

    local eye         = local_player:get_eye_position()
    local reach       = cfg("acl_melee_reach",   "float")
    local lead        = cfg("acl_swing_lead",    "float")
    local trig        = cfg("acl_trigger_speed", "float")
    local facing_only = cfg("acl_facing_only",   "bool")
    local debug       = cfg("acl_debug",         "bool")

    local ping = get_latency_seconds()

    -- 选最近且进入打击窗口的 Charger
    local best       = nil
    local best_dist  = math.huge
    local best_spd   = 0.0
    local seen_count = 0

    local max_clients = engine.get_max_clients()
    for i = 1, max_clients do
        local e = entity.get_by_index(i)
        if e and e:is_alive() and e:get_team() == INFECTED_TEAM then
            local ok_zc, zc = pcall(function() return e:get_zombie_class() end)
            if ok_zc and zc == CHARGER_ZC then
                local ok_ghost, is_ghost = pcall(function() return e:is_ghost() end)
                if ok_ghost and not is_ghost then
                    seen_count = seen_count + 1

                    local origin = e:get_origin()
                    local dist = vector.distance(eye, origin)
                    local spd = get_speed(e)

                    -- 方向检查: 仅在明确冲锋时判断朝向
                    local facing = true
                    if facing_only and spd >= trig then
                        local vel = e:get_velocity()
                        facing = (vel ~= nil) and is_approaching(vel, origin, eye)
                    end

                    -- 预测: 速度大则提前挥刀; 速度读不到/站着则退化为贴身挥刀
                    local predict_reach = spd * (lead + ping)
                    if facing and (dist - reach) <= predict_reach and dist < best_dist then
                        best      = e
                        best_dist = dist
                        best_spd  = spd
                    end
                end
            end
        end
    end

    -- 调试: 限频打印扫描状态
    if debug and seen_count > 0 and (now - acl_last_debug) >= 0.5 then
        acl_last_debug = now
        client.print(string.format("[AutoCharger] 检测到 Charger x%d", seen_count))
    end

    if not best then return end

    -- 挥刀
    cmd:set_buttons(cmd:get_buttons() | buttons.IN_ATTACK)
    acl_last_swing = now

    if debug then
        client.print(string.format("[AutoCharger] 挥刀! 距离%.0f 速度%.0f 延迟%.3fs", best_dist, best_spd, ping))
    end
end

-- ============================================================
-- 菜单
-- ============================================================
menu.add_main_tab("Charger练级", function()
    local c, v

    imgui.separator()
    imgui.text_colored(1.0, 0.4, 0.4, 1.0, "Auto Charger Level 自动近战练级")
    imgui.separator()

    c, v = imgui.checkbox("启用", cfg("acl_enabled", "bool"))
    if c then setcfg("acl_enabled", "bool", v) end

    imgui.same_line()
    c, v = imgui.checkbox("调试输出", cfg("acl_debug", "bool"))
    if c then setcfg("acl_debug", "bool", v) end

    imgui.spacing()
    imgui.separator()

    c, v = imgui.slider_float("近战判定距离 (单位)", cfg("acl_melee_reach", "float"), 70.0, 150.0)
    if c then setcfg("acl_melee_reach", "float", v) end

    c, v = imgui.slider_float("挥刀提前量 (秒)", cfg("acl_swing_lead", "float"), 0.0, 0.5)
    if c then setcfg("acl_swing_lead", "float", v) end

    c, v = imgui.slider_float("冲锋判定速度 (单位/秒)", cfg("acl_trigger_speed", "float"), 150.0, 800.0)
    if c then setcfg("acl_trigger_speed", "float", v) end

    c, v = imgui.slider_float("挥刀冷却 (秒)", cfg("acl_swing_cooldown", "float"), 0.2, 2.0)
    if c then setcfg("acl_swing_cooldown", "float", v) end

    c, v = imgui.checkbox("仅对朝向自己的 Charger 挥刀", cfg("acl_facing_only", "bool"))
    if c then setcfg("acl_facing_only", "bool", v) end

    imgui.spacing()
    imgui.separator()
    imgui.text_colored(0.5, 0.5, 0.5, 1.0, "预测: 近战距离 + 冲锋速度 × (提前量 + 延迟)")
end)

-- ============================================================
-- 卸载
-- ============================================================
function on_unload()
    _G.__acl_guard = nil
    acl_last_swing = 0.0
    acl_last_debug = 0.0
    client.print("[AutoCharger] Unloaded")
end

client.print("[AutoCharger] Loaded — 自动近战 Charger 练级")
