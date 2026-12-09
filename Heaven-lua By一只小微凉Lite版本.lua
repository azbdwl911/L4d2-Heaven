-- ============================================================
-- FMC Lite: 防猴 + AWP速射 + 快捷发言
-- 从 firebullaim.lua 阉割, 仅保留基础功能
-- ============================================================

-- ============================================================
-- 重复加载保护
-- ============================================================
if _G.__fb_lite_guard then
    client.print("[FMC Lite] Already loaded -- duplicate blocked")
    return
end
_G.__fb_lite_guard = true

-- ============================================================
-- Anti-Jockey 参数
-- ============================================================
local AJ_TEAM_OFFSET = 228
local AJ_JOCKEY_ATTACKER_OFFSET = 10060
local is_jockeyed = false
local aj_raw_handle = 0

-- ============================================================
-- 配置默认值
-- ============================================================
local DEFAULTS = {
    -- 防猴
    { "antijockey_enabled",  "bool",  true   },
    -- AWP速射
    { "awprapid_enabled",      "bool",  false  },
    { "awprapid_key",          "int",   keys.MOUSE5 },
    { "awprapid_wait_shoot",   "float", 0.055 },
    { "awprapid_wait_shove",   "float", 0.050  },
    { "awprapid_wait_cooldown","float", 0.110  },
    -- 快捷发言 (8个槽位)
    { "quicksay_1_enabled", "bool",  false  },
    { "quicksay_1_key",     "int",   keys.KEY_F },
    { "quicksay_2_enabled", "bool",  false  },
    { "quicksay_2_key",     "int",   keys.KEY_G },
    { "quicksay_3_enabled", "bool",  false  },
    { "quicksay_3_key",     "int",   keys.KEY_H },
    { "quicksay_4_enabled", "bool",  false  },
    { "quicksay_4_key",     "int",   keys.KEY_V },
    { "quicksay_5_enabled", "bool",  false  },
    { "quicksay_5_key",     "int",   keys.KEY_B },
    { "quicksay_6_enabled", "bool",  false  },
    { "quicksay_6_key",     "int",   keys.KEY_N },
    { "quicksay_7_enabled", "bool",  false  },
    { "quicksay_7_key",     "int",   keys.KEY_Z },
    { "quicksay_8_enabled", "bool",  false  },
    { "quicksay_8_key",     "int",   keys.KEY_X },
}

local CFG_GETTERS = {
    bool = client.get_shared_bool,
    int = client.get_shared_int,
    float = client.get_shared_float,
}

local CFG_SETTERS = {
    bool = client.set_shared_bool,
    int = client.set_shared_int,
    float = client.set_shared_float,
}

for _, d in ipairs(DEFAULTS) do
    local key, typ, val = d[1], d[2], d[3]
    CFG_SETTERS[typ](key, val)
end

local function cfg(key, typ)      return CFG_GETTERS[typ](key) end
local function setcfg(key, typ, v) CFG_SETTERS[typ](key, v)   end

-- ============================================================
-- AWP速射: 射击→推搡取消拉栓→循环
-- ============================================================
local awp_state     = "idle"
local awp_timer     = 0
local awp_key_prev  = false

-- ============================================================
-- 快捷发言
-- ============================================================
local QUICKSAY_SLOTS = 8
local quicksay_key_prev = {}
local quicksay_cooldown = {}
local quicksay_config = {}
local quicksay_texts = {
    "!vip",
    "!admintime",
    "!admin",
    "!rygive",
    "!tail",
    "!tails",
    "!kx",
    "!bosstank",
}
for i = 1, QUICKSAY_SLOTS do
    quicksay_key_prev[i] = false
    quicksay_cooldown[i] = 0
    local enabled_key = "quicksay_" .. i .. "_enabled"
    local hotkey_key = "quicksay_" .. i .. "_key"
    quicksay_config[i] = {
        enabled = enabled_key,
        key = hotkey_key,
        target = hotkey_key,
        button_id = "##qsbtn_" .. i,
        input_id = "##qstxt_" .. i,
    }
end

local function quicksay_update()
    local now = os.clock()
    for i = 1, QUICKSAY_SLOTS do
        local q = quicksay_config[i]
        if not cfg(q.enabled, "bool") then
            quicksay_key_prev[i] = false
        else
            local qs_hotkey = cfg(q.key, "int")
            local holding = input.is_key_down(qs_hotkey)
            local pressed = holding and not quicksay_key_prev[i]
            quicksay_key_prev[i] = holding
            if pressed and now >= quicksay_cooldown[i] then
                local text = quicksay_texts[i]
                if text and text ~= "" then
                    client.execnormal("say " .. text)
                    quicksay_cooldown[i] = now + 0.3
                end
            end
        end
    end
end

local function awprapid_update(cmd)
    if not cfg("awprapid_enabled", "bool") then
        awp_state = "idle"
        return
    end

    local awp_hotkey = cfg("awprapid_key", "int")
    local now     = os.clock()
    local holding = input.is_key_down(awp_hotkey)
    local pressed = holding and not awp_key_prev
    awp_key_prev   = holding

    local wait_shoot    = cfg("awprapid_wait_shoot",    "float")
    local wait_shove    = cfg("awprapid_wait_shove",    "float")
    local wait_cooldown = cfg("awprapid_wait_cooldown", "float")

    if awp_state == "idle" then
        if pressed then
            cmd:set_buttons(cmd:get_buttons() | buttons.IN_ATTACK)
            awp_timer = now
            awp_state = "shooting"
        end
    elseif awp_state == "shooting" then
        if not holding then
            awp_state = "idle"
        elseif now - awp_timer >= wait_shoot then
            cmd:set_buttons(cmd:get_buttons() | buttons.IN_ATTACK2)
            awp_timer = now
            awp_state = "shoving"
        else
            cmd:set_buttons(cmd:get_buttons() | buttons.IN_ATTACK)
        end
    elseif awp_state == "shoving" then
        if not holding then
            awp_state = "idle"
        elseif now - awp_timer >= wait_shove then
            awp_timer = now
            awp_state = "cooldown"
        else
            cmd:set_buttons(cmd:get_buttons() | buttons.IN_ATTACK2)
        end
    elseif awp_state == "cooldown" then
        if not holding then
            awp_state = "idle"
        elseif now - awp_timer >= wait_cooldown then
            cmd:set_buttons(cmd:get_buttons() | buttons.IN_ATTACK)
            awp_timer = now
            awp_state = "shooting"
        end
    end
end

-- ============================================================
-- on_create_move: 防猴 + AWP + 快捷发言
-- ============================================================
function on_create_move(cmd, local_player)
    -- ========== Anti-Jockey ==========
    if cfg("antijockey_enabled", "bool") and local_player and local_player:is_alive() and engine.is_in_game() then
        local aj_ptr = entity.get_by_index_raw(local_player:get_index())
        if aj_ptr == 0 then
            is_jockeyed = false
        else
            local team = memory.read_int(aj_ptr + AJ_TEAM_OFFSET)
            if team ~= 2 then
                is_jockeyed = false
            else
                aj_raw_handle = memory.read_int(aj_ptr + AJ_JOCKEY_ATTACKER_OFFSET)
                local new_state = (aj_raw_handle > 0 and aj_raw_handle ~= 0xFFFFFFFF and aj_raw_handle ~= 2047)
                is_jockeyed = new_state
            end
        end
    else
        is_jockeyed = false
    end

    if is_jockeyed then
        client.set_send_packet(false)
    end

    -- 改键超时保护
    if waiting_key then
        key_wait_tick = key_wait_tick + 1
        if key_wait_tick > 300 or input.is_key_pressed(keys.ESCAPE) then
            waiting_key = false; key_target = nil; key_wait_tick = 0
        end
        return
    end

    -- 基础安全检查
    if not local_player or not local_player:is_alive() then return end
    if not engine.is_in_game() then return end

    -- ========== AWP速射 ==========
    awprapid_update(cmd)

    -- ========== 快捷发言 ==========
    quicksay_update()
end

-- ============================================================
-- 改键状态
-- ============================================================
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
local key_wait_tick = 0

-- ============================================================
-- 菜单
-- ============================================================
menu.add_main_tab("FMC Lite", function()
    local c, v

    local t = os.clock() * 0.8
    local r = math.sin(t) * 0.35 + 0.65
    local g = math.sin(t + 2.094) * 0.35 + 0.65
    local b = math.sin(t + 4.189) * 0.35 + 0.65
    imgui.push_style_color(0, r, g, b, 1.0)
    if imgui.button("Bilibili-一只小微凉鸭 闲鱼01电竞") then
        os.execute("start https://space.bilibili.com/2132149975")
    end
    imgui.pop_style_color(1)

    imgui.spacing(); imgui.separator()

    -- 基础保护
    c,v=imgui.checkbox("防止猴子", cfg("antijockey_enabled","bool"))
    if c then setcfg("antijockey_enabled","bool",v) end

    imgui.spacing();imgui.separator()

    -- AWP速射
    imgui.text_colored(0.6, 1.0, 0.6, 1.0, "AWP速射 取消拉栓")
    c,v=imgui.checkbox("启用AWP速射", cfg("awprapid_enabled","bool"))
    if c then setcfg("awprapid_enabled","bool",v) end

    local ak=cfg("awprapid_key","int")
    local akn = key_names[ak] or "MOUSE5"
    local abt=(waiting_key and key_target=="awprapid_key") and "..." or akn
    if imgui.button(abt .. "##awprapid_key") then waiting_key=true;key_target="awprapid_key" end
    imgui.same_line();imgui.text("速射热键")

    if waiting_key and key_target=="awprapid_key" then
        for k,n in pairs(key_names) do
            if input.is_key_pressed(k) then
                if k==keys.ESCAPE then waiting_key=false;key_target=nil
                else setcfg("awprapid_key","int",k);waiting_key=false;key_target=nil end
                break
            end
        end
    end

    c,v=imgui.slider_float("射击延迟", cfg("awprapid_wait_shoot","float"), 0.02, 0.15)
    if c then setcfg("awprapid_wait_shoot","float",v) end
    imgui.same_line()
    imgui.text_colored(0.6, 0.6, 0.6, 1.0, "(子弹射出后等多久推)")

    c,v=imgui.slider_float("推搡时长", cfg("awprapid_wait_shove","float"), 0.05, 0.30)
    if c then setcfg("awprapid_wait_shove","float",v) end
    imgui.same_line()
    imgui.text_colored(0.6, 0.6, 0.6, 1.0, "(推搡取消拉栓动画)")

    c,v=imgui.slider_float("冷却间隔", cfg("awprapid_wait_cooldown","float"), 0.10, 0.80)
    if c then setcfg("awprapid_wait_cooldown","float",v) end
    imgui.same_line()
    imgui.text_colored(0.6, 0.6, 0.6, 1.0, "(推完后等多久下一枪,无伤害就调高)")

    imgui.spacing();imgui.separator()

    -- 快捷发言
    imgui.text_colored(1.0, 0.8, 1.0, 1.0, "快捷发言 (" .. QUICKSAY_SLOTS .. " 槽位)")

    for i = 1, QUICKSAY_SLOTS do
        local q = quicksay_config[i]
        local en = cfg(q.enabled, "bool")
        c,v=imgui.checkbox("槽位" .. i .. " 启用", en)
        if c then setcfg(q.enabled, "bool", v) end
        imgui.same_line()

        local k=cfg(q.key, "int")
        local kn = key_names[k] or "?"
        local bt=(waiting_key and key_target==q.target) and "..." or kn
        if imgui.button(bt .. q.button_id) then waiting_key=true;key_target=q.target end
        imgui.same_line();imgui.text("热键")

        if waiting_key and key_target==q.target then
            for kk,nn in pairs(key_names) do
                if input.is_key_pressed(kk) then
                    if kk==keys.ESCAPE then waiting_key=false;key_target=nil
                    else setcfg(q.key, "int", kk);waiting_key=false;key_target=nil end
                    break
                end
            end
        end

        c,v=imgui.input_text(q.input_id, quicksay_texts[i], 64)
        if c then quicksay_texts[i] = v end
    end
end)

-- ============================================================
-- on_unload: 清理所有状态
-- ============================================================
function on_unload()
    _G.__fb_lite_guard = nil
    is_jockeyed = false
    aj_raw_handle = 0
    client.print("[FMC Lite] Unloaded")
end

client.print("[FMC Lite] Loaded -- 防猴 + AWP速射 + 快捷发言 (最精简)")
