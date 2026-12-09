- Anti-Jockey

local config = { enabled = true }
local TEAM_OFFSET = 228
local JOCKEY_ATTACKER_OFFSET = 10060
local is_jockeyed = false
local raw_handle = 0

function on_create_move(cmd)
    if not config.enabled then return end

    local local_player = client.get_local_player()
    if not local_player or not local_player:is_alive() then
        is_jockeyed = false
        return
    end

    local local_ptr = entity.get_by_index_raw(local_player:get_index())
    if local_ptr == 0 then
        is_jockeyed = false
        return
    end

    local team = memory.read_int(local_ptr + TEAM_OFFSET)
    if team ~= 2 then
        is_jockeyed = false
        return
    end

    raw_handle = memory.read_int(local_ptr + JOCKEY_ATTACKER_OFFSET)
    local new_state = (raw_handle > 0 and raw_handle ~= 0xFFFFFFFF and raw_handle ~= 2047)

    if new_state and not is_jockeyed then
        is_jockeyed = true
    elseif not new_state and is_jockeyed then
        is_jockeyed = false
    else
        is_jockeyed = new_state
    end

    if is_jockeyed then
        client.set_send_packet(false)
    end
end

function on_paint()
    if not config.enabled then return end
    if is_jockeyed then
        draw.string(fonts.DEBUG, 10, 50, 0, 255, 0, 255, text_align.LEFT, "gay el que lo lea xd")
    end
end

menu.add_main_tab("AntiJockey", function()
    local changed, val = imgui.checkbox("Activar", config.enabled)
    if changed then config.enabled = val end
end)
