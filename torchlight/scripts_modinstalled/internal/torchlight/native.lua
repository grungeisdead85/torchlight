--@ module = true
-- internal/torchlight/native.lua
-- ==========================================
-- TORCHLIGHT: TALKING TO THE HOOK DLL
-- ==========================================
-- The Lua side of dfhooks_torchlight.dll (hook/torchlight_dll.cpp). The
-- DLL never assumes DF's layout: this file hands it every address and
-- offset DFHack knows, through one shared block of memory whose address
-- the DLL publishes in the environment variable TORCHLIGHT_BLOCK. The
-- same pattern as Detailed Weather's native.lua and Stockhook.
--
-- STAGE 4 (layouts 2 to 4): darkness and day/night, the moon and the clouds. At map load this fills the
-- block (renderer, viewports, view corner, map, clock, tiletype table),
-- sends the settings (settings.lua: to_dll) and turns the lighting on; at
-- unload it turns it off and tells the DLL the map is gone, so the DLL
-- never reads a map that isn't there.
-- ==========================================

-- ==========================================
-- THE BLOCK (torchlight_dll.cpp: THE BLOCK)
-- ==========================================
-- Same offsets as the DLL's struct Block. Change one side, change the
-- other, and raise LAYOUT in both.
local LAYOUT = 20
local OFF = {
    magic = 0, layout = 8, enabled = 12, install = 16, hooked = 20, install_failed = 24,
    change = 28, change_done = 32, map_ready = 36,
    renderer = 40, main_viewport = 48, lower_viewports = 56, force_full = 64,
    window_x = 72, window_y = 80, window_z = 88,
    block_index = 96, x_count_block = 104, y_count_block = 112, z_count_block = 120,
    cur_year = 128, cur_year_tick = 136,
    off_origin_x = 144, off_origin_y = 148, off_zoom = 152, off_sdl_renderer = 156,
    lower_count = 160, off_flag = 164, off_dim_x = 168, off_dim_y = 172,
    off_tiletype = 176, off_designation = 180, outside_mask = 184, hidden_mask = 188,
    night_rgb = 192, under_rgb = 196, cycle_ticks = 200, dusk_ticks = 204,
    clock = 208, daylight_milli = 216, sky_rgb = 220,
    prerender_calls = 224, plans = 232, frames = 240, frames_lit = 248,
    df_cells = 256, own_cells = 264, full_frames = 272, unplanned = 280, full_redraws = 288,
    plan_us_total = 296, plan_us_max = 304, draw_us_total = 312, draw_us_max = 320,
    screen_cells = 328, df_cells_last = 332, own_cells_last = 336, sky_cells_last = 340,
    tile_px_last = 344, sdl_ok = 348, renderer_class = 352,
    tt_open = 416,
    -- layout 3
    subterranean_mask = 2464, flow_mask = 2468, sunset_milli = 2472, covered_cells_last = 2476,
    query_x = 2480, query_y = 2484, query_serial = 2488, query_done = 2492,
    q_z = 2496, q_depth = 2500, q_tt = 2504, q_des = 2508, q_class = 2512, q_why = 2516,
    -- layout 4
    full_rgb = 2520, clouds_milli = 2524, cover_target = 2528, cover_now = 2532, moon_milli = 2536,
    -- layout 5
    force_phase = 2544, force_moon = 2548, force_cover = 2552, torch_radius = 2556, torch_rgb = 2560,
    light_count = 2564, light_serial = 2568, lights_in_view = 2572, lit_cells_last = 2576, fields_made = 2580,
    light_us_total = 2584, light_us_max = 2592, tt_block = 2600, lights = 4648,
    -- layout 19 (lights[32768] = 524288 bytes from 4648 -> 528936)
    season_swing = 528936, sunrise_at = 528940, sunset_at = 528944,
    magma_mask = 528952, magma_radius = 528956, magma_rgb = 528960, fire_radius = 528964, fire_rgb = 528968,
    magma_cells_last = 528972, glow_cells_last = 528976,
    held_torch_radius = 528980, held_torch_rgb = 528984,
    lantern_radius = 528988, lantern_rgb = 528992,
    campfire_radius = 528996, campfire_rgb = 529000,
    mat_radius = 529004,   -- uint32[18]: 0..9 plant_*, 10..17 metal_*
    mat_gain = 529076,     -- uint32[18]
    bloom_strength = 529148,
    haze_strength = 529152,
    bloom_custom_ok = 529156,
    off_occupancy = 529160,
    occ_bldg_mask = 529164,
    occ_bldg_shift = 529168,
    -- layout 20
    lamppost_radius = 529172,
    lamppost_rgb = 529176,
}
local MAT_KINDS = 18
local MAX_LIGHTS = 32768  -- the DLL's light list (MAX_LIGHTS), 16 bytes a light: x, y, z, kind
local CLASS_BYTES = 64
local TT_TABLE = 2048

-- Raw memory, through DFHack's typed views (as stockhook.lua does):
-- df.reinterpret_cast(type, address).value reads or writes one value.
local function peek(t, a) return df.reinterpret_cast(t, a).value end
local function poke(t, a, v) df.reinterpret_cast(t, a).value = v end

-- A DF object's address: the second value of :sizeof().
local function addr_of(ref) local _, a = ref:sizeof(); return a end

-- The block's address, or nil and why.
local function block()
    local s = os.getenv('TORCHLIGHT_BLOCK')
    if not s or s == '' then
        return nil, "no hook DLL loaded (TORCHLIGHT_BLOCK not set): dfhooks_torchlight.dll isn't in DF's folder"
    end
    local base = tonumber(s, 16)
    if not base then return nil, 'TORCHLIGHT_BLOCK unreadable: ' .. s end
    local magic = {}
    for i = 0, 7 do magic[#magic + 1] = string.char(peek('uint8_t', base + i)) end
    if table.concat(magic) ~= 'TLHOOK01' then return nil, 'block magic wrong' end
    local layout = peek('uint32_t', base + OFF.layout)
    if layout ~= LAYOUT then
        return nil, ('block layout %d, this file speaks %d: update both together'):format(layout, LAYOUT)
    end
    return base
end

local function read_string(a, n)
    local out = {}
    for i = 0, n - 1 do
        local c = peek('uint8_t', a + i)
        if c == 0 then break end
        out[#out + 1] = string.char(c)
    end
    return table.concat(out)
end

-- ==========================================
-- WHAT THE DLL NEEDS TO KNOW
-- ==========================================
-- A tile_designation bit as a mask, set on a scratch word through DFHack's
-- own layout (Detailed Weather's native.lua: designation_mask); the
-- fallback is where df-structures puts it.
local function designation_mask(name, fallback)
    local ok, mask = pcall(function()
        local raw = df.new('uint32_t')
        raw.value = 0
        local d = df.reinterpret_cast(df.tile_designation, addr_of(raw))
        d[name] = true
        local m = raw.value
        df.delete(raw)
        return m
    end)
    if ok and mask and mask ~= 0 then return mask end
    return fallback
end

-- The DLL's open-tile table: 1 where the level below shows through
-- (shape EMPTY or RAMP_TOP, as Detailed Weather's snow walk reads them),
-- and its light-blocking table: 1 for basic shape Wall (torchlight_dll.cpp:
-- TORCHES).
local function fill_tiletypes(base)
    local shape = df.tiletype_shape
    local wall = df.tiletype_shape_basic.Wall
    local last = math.min(df.tiletype._last_item, TT_TABLE - 1)
    for tt = 0, TT_TABLE - 1 do
        local f, b = 0, 0
        if tt <= last and df.tiletype[tt] then
            local s = df.tiletype.attrs[tt].shape
            if s == shape.EMPTY or s == shape.RAMP_TOP or s == shape.TWIG then f = 1 end
            b = df.tiletype_shape.attrs[s].basic_shape == wall and 1 or 0
            -- (stage 6E) 2: a tree's or mushroom's own wall (trunk, cap): it
            -- shades a torch but a glowing plant's light passes through it
            local m = df.tiletype.attrs[tt].material
            if b == 1 and (m == df.tiletype_material.TREE or m == df.tiletype_material.MUSHROOM) then b = 2 end
        end
        poke('uint8_t', base + OFF.tt_open + tt, f)
        poke('uint8_t', base + OFF.tt_block + tt, b)
    end
end

-- ==========================================
-- STARTING AND STOPPING
-- ==========================================
-- At each map load: fills every address and offset, the table and the
-- settings, says the map is ready and asks for the hooks (patched by the
-- DLL on its next frame, once a session). Returns true, or nil and why.
function start(settings_dll)
    local base, why = block()
    if not base then return nil, why end
    if peek('uint32_t', base + OFF.install_failed) == 1 then
        return nil, "the DLL refused to hook this session: see torchlight_hook.log in DF's folder"
    end
    poke('uint32_t', base + OFF.map_ready, 0)   -- (nothing read while the addresses change)

    -- ---- THE RENDERER: its object and the fields DF places tiles by ----
    -- (measured 2026-12-15, torchlight-screen-probe.lua: DFHack's offsets
    -- for these match the 53.17 exe's own: 0x170, 0x174, 0x184, 0x108)
    local r = df.global.enabler.renderer
    if not r then return nil, 'no renderer' end
    local raddr = addr_of(r)
    local roff = {}
    for _, name in ipairs({ 'origin_x', 'origin_y', 'viewport_zoom_factor', 'sdl_renderer' }) do
        local ok, ref = pcall(function() return r:_field(name) end)
        if not ok or not ref then return nil, 'DFHack has no renderer field ' .. name end
        roff[name] = addr_of(ref) - raddr
    end

    -- ---- THE VIEWPORTS ----
    -- gps.main_viewport's FIELD, not the viewport: the DLL reads the pointer
    -- fresh every frame, since a zoom remakes the viewports. The levels seen
    -- below are gps.lower_viewport, a fixed array of viewport pointers.
    local gps = df.global.gps
    local vp = gps.main_viewport
    if not vp then return nil, 'no main viewport' end
    local vbase = addr_of(vp)
    local ok, ff = pcall(function() return gps:_field('force_full_display_count') end)
    if not ok or not ff then return nil, 'DFHack has no gps.force_full_display_count' end

    -- ---- THE VIEW'S CORNER, THE CLOCK ----
    local g = {}
    for _, name in ipairs({ 'window_x', 'window_y', 'window_z', 'cur_year', 'cur_year_tick' }) do
        g[name] = dfhack.internal.getAddress(name)
        if not g[name] then return nil, 'DFHack has no address for ' .. name end
    end

    -- ---- THE MAP ----
    local map = df.global.world.map
    if #map.map_blocks == 0 then return nil, 'no map blocks' end
    local blk = map.map_blocks[0]
    local bbase = addr_of(blk)

    poke('uint64_t', base + OFF.renderer, raddr)
    poke('uint32_t', base + OFF.off_origin_x, roff.origin_x)
    poke('uint32_t', base + OFF.off_origin_y, roff.origin_y)
    poke('uint32_t', base + OFF.off_zoom, roff.viewport_zoom_factor)
    poke('uint32_t', base + OFF.off_sdl_renderer, roff.sdl_renderer)
    poke('uint64_t', base + OFF.main_viewport, addr_of(gps:_field('main_viewport')))
    poke('uint64_t', base + OFF.lower_viewports, addr_of(gps:_field('lower_viewport')))
    poke('uint32_t', base + OFF.lower_count, #gps.lower_viewport)
    poke('uint64_t', base + OFF.force_full, addr_of(ff))
    poke('uint32_t', base + OFF.off_flag, addr_of(vp:_field('flag')) - vbase)
    poke('uint32_t', base + OFF.off_dim_x, addr_of(vp:_field('dim_x')) - vbase)
    poke('uint32_t', base + OFF.off_dim_y, addr_of(vp:_field('dim_y')) - vbase)
    poke('uint64_t', base + OFF.window_x, g.window_x)
    poke('uint64_t', base + OFF.window_y, g.window_y)
    poke('uint64_t', base + OFF.window_z, g.window_z)
    poke('uint64_t', base + OFF.cur_year, g.cur_year)
    poke('uint64_t', base + OFF.cur_year_tick, g.cur_year_tick)
    poke('uint64_t', base + OFF.block_index, addr_of(map:_field('block_index')))
    poke('uint64_t', base + OFF.x_count_block, addr_of(map:_field('x_count_block')))
    poke('uint64_t', base + OFF.y_count_block, addr_of(map:_field('y_count_block')))
    poke('uint64_t', base + OFF.z_count_block, addr_of(map:_field('z_count_block')))
    poke('uint32_t', base + OFF.off_tiletype, addr_of(blk:_field('tiletype')) - bbase)
    poke('uint32_t', base + OFF.off_designation, addr_of(blk:_field('designation')) - bbase)
    local oko, oref = pcall(function() return blk:_field('occupancy') end)
    poke('uint32_t', base + OFF.off_occupancy, (oko and oref) and (addr_of(oref) - bbase) or 0)
    local okb, bmask, bshift = pcall(function()
        local raw = df.new('uint32_t')
        raw.value = 0
        df.reinterpret_cast(df.tile_occupancy, addr_of(raw)).building = 7
        local full = raw.value
        df.delete(raw)
        local tmp, sh = full, 0
        while tmp ~= 0 and (tmp & 1) == 0 do tmp = tmp >> 1; sh = sh + 1 end
        return full, sh
    end)
    poke('uint32_t', base + OFF.occ_bldg_mask, (okb and bmask and bmask ~= 0) and bmask or 7)
    poke('uint32_t', base + OFF.occ_bldg_shift, (okb and bshift) or 0)
    -- (fallbacks: df-structures' tile_designation, hidden bit 9, outside bit 16)
    poke('uint32_t', base + OFF.outside_mask, designation_mask('outside', 0x10000))
    poke('uint32_t', base + OFF.hidden_mask, designation_mask('hidden', 0x200))
    -- (subterranean bit 15; flow_size is bits 0 to 2, set whole as a scratch value of 7)
    poke('uint32_t', base + OFF.subterranean_mask, designation_mask('subterranean', 0x8000))
    -- (liquid_type bit 21: set for magma, clear for water; MAGMA)
    poke('uint32_t', base + OFF.magma_mask, designation_mask('liquid_type', 0x200000))
    local okf, flow = pcall(function()
        local raw = df.new('uint32_t')
        raw.value = 0
        df.reinterpret_cast(df.tile_designation, addr_of(raw)).flow_size = 7
        local m = raw.value
        df.delete(raw)
        return m
    end)
    poke('uint32_t', base + OFF.flow_mask, (okf and flow and flow ~= 0) and flow or 7)
    fill_tiletypes(base)
    send_settings(settings_dll)
    force('time', -1); force('moon', -1); force('clouds', -1)   -- (nothing pinned in a new world)

    poke('uint32_t', base + OFF.map_ready, 1)
    poke('uint32_t', base + OFF.install, 1)
    return true
end

-- At map unload: lighting off, and the map marked gone before it is.
function stop()
    local base = block()
    if not base then return end
    set_enabled(false)
    poke('uint32_t', base + OFF.map_ready, 0)
end

-- ==========================================
-- THE LIGHTING AND ITS SETTINGS
-- ==========================================
-- on: true or false. The DLL takes it up on its next frame, with one full
-- redraw so every tile shows it.
function set_enabled(on)
    local base, why = block()
    if not base then return nil, why end
    local want = on and 1 or 0
    if peek('uint32_t', base + OFF.enabled) == want then return true end
    poke('uint32_t', base + OFF.enabled, want)
    poke('uint32_t', base + OFF.change, peek('uint32_t', base + OFF.change) + 1)
    return true
end

-- s: { night_rgb, under_rgb, cycle_ticks, dusk_ticks, sunset_milli, full_rgb, clouds_milli,
--      torch_radius, torch_rgb, season_swing, fire_radius, fire_rgb, magma_radius,
--      magma_rgb, glow_radius, glow_gain } (settings.lua:
-- to_dll). Read by the DLL every frame; a change shows in the tiles it
-- touches on the next frame.
function send_settings(s)
    local base, why = block()
    if not base then return nil, why end
    if not s then return true end
    poke('uint32_t', base + OFF.night_rgb, s[1])
    poke('uint32_t', base + OFF.under_rgb, s[2])
    poke('uint32_t', base + OFF.cycle_ticks, s[3])
    poke('uint32_t', base + OFF.dusk_ticks, s[4])
    poke('uint32_t', base + OFF.sunset_milli, s[5] or 0)
    poke('uint32_t', base + OFF.full_rgb, s[6] or s[1])
    poke('uint32_t', base + OFF.clouds_milli, s[7] or 0)
    if s[8] then poke('uint32_t', base + OFF.torch_radius, s[8]) end
    if s[9] then poke('uint32_t', base + OFF.torch_rgb, s[9]) end
    if s[10] then poke('uint32_t', base + OFF.season_swing, s[10]) end
    if s[11] then poke('uint32_t', base + OFF.fire_radius, s[11]) end
    if s[12] then poke('uint32_t', base + OFF.fire_rgb, s[12]) end
    if s[13] then poke('uint32_t', base + OFF.magma_radius, s[13]) end
    if s[14] then poke('uint32_t', base + OFF.magma_rgb, s[14]) end
    if s[15] then poke('uint32_t', base + OFF.held_torch_radius, s[15]) end
    if s[16] then poke('uint32_t', base + OFF.held_torch_rgb, s[16]) end
    if s[17] then poke('uint32_t', base + OFF.lantern_radius, s[17]) end
    if s[18] then poke('uint32_t', base + OFF.lantern_rgb, s[18]) end
    if s[19] then poke('uint32_t', base + OFF.campfire_radius, s[19]) end
    if s[20] then poke('uint32_t', base + OFF.campfire_rgb, s[20]) end
    if type(s[21]) == 'table' then
        for i = 1, MAT_KINDS do
            if s[21][i] then poke('uint32_t', base + OFF.mat_radius + (i - 1) * 4, s[21][i]) end
        end
    end
    if type(s[22]) == 'table' then
        for i = 1, MAT_KINDS do
            if s[22][i] then poke('uint32_t', base + OFF.mat_gain + (i - 1) * 4, s[22][i]) end
        end
    end
    if s[23] ~= nil then poke('uint32_t', base + OFF.bloom_strength, s[23]) end
    if s[24] ~= nil then poke('uint32_t', base + OFF.haze_strength, s[24]) end
    if s[25] ~= nil then poke('uint32_t', base + OFF.lamppost_radius, s[25]) end
    if s[26] ~= nil then poke('uint32_t', base + OFF.lamppost_rgb, s[26]) end
    return true
end

-- ==========================================
-- THE LIGHTS AND FORCING (torchlight_dll.cpp: TORCHES, FORCING)
-- ==========================================
-- list: { {x, y, z, kind}, ... } (lights.lua: scan). Written, then the
-- serial bumped, so the DLL remakes its fields for the new list.
-- (stage 6C) The list is filled into a buffer of DFHack's own and copied
-- into the block in one memmove: one poke makes a new DFHack object, so
-- 4 pokes a light came to some 4000 a send in a wildfire, several times a
-- second. A slot whose entry is false is sent as kind 0 (empty, skipped).
local light_buf = nil
local function ensure_light_buf()
    if not light_buf then
        light_buf = df.new('uint32_t', MAX_LIGHTS * 4)
    end
    return light_buf
end

function clear_lights()
    local base, why = block()
    if not base then return nil, why end
    pcall(function()
        local buf = ensure_light_buf()
        for j = 0, MAX_LIGHTS * 4 - 1 do buf[j] = 0 end
        dfhack.internal.memmove(base + OFF.lights, buf, MAX_LIGHTS * 16)
    end)
    poke('uint32_t', base + OFF.light_count, 0)
    poke('uint32_t', base + OFF.light_serial, peek('uint32_t', base + OFF.light_serial) + 1)
    return true
end

-- Updates only the changed slot ranges inside light_buf, then copies 1..total_top
-- in one C memmove so 10-tick updates never iterate unchanged static slots in Lua.
function patch_lights(ranges, total_top)
    local base, why = block()
    if not base then return nil, why end
    local n = math.max(0, math.min(total_top or 0, MAX_LIGHTS))
    local ok = pcall(function()
        local buf = ensure_light_buf()
        for _, rg in ipairs(ranges) do
            local first = math.max(1, rg[1])
            local last = math.min(MAX_LIGHTS, rg[2])
            local slots = rg[3]
            for s = first, last do
                local l, j = slots[s], (s - 1) * 4
                if l then
                    buf[j], buf[j + 1], buf[j + 2], buf[j + 3] = l[1], l[2], l[3], l[4] or 1
                else
                    buf[j], buf[j + 1], buf[j + 2], buf[j + 3] = 0, 0, 0, 0
                end
            end
        end
        if n > 0 then dfhack.internal.memmove(base + OFF.lights, buf, n * 16) end
    end)
    if not ok then
        for _, rg in ipairs(ranges) do
            local first = math.max(1, rg[1])
            local last = math.min(MAX_LIGHTS, rg[2])
            local slots = rg[3]
            for s = first, last do
                local l, at = slots[s] or { 0, 0, 0, 0 }, base + OFF.lights + (s - 1) * 16
                poke('int32_t', at, l[1])
                poke('int32_t', at + 4, l[2])
                poke('int32_t', at + 8, l[3])
                poke('uint32_t', at + 12, l[4] or 0)
            end
        end
    end
    poke('uint32_t', base + OFF.light_count, n)
    poke('uint32_t', base + OFF.light_serial, peek('uint32_t', base + OFF.light_serial) + 1)
    return true
end

function set_lights(list)
    local slots = {}
    local n = math.min(#list, MAX_LIGHTS)
    for i = 1, n do if list[i] then slots[i] = list[i] end end
    return patch_lights({ { 1, n, slots } }, n)
end

-- what: 'time' (value 0 to 999, of the day from midnight), 'moon' (0 new
-- to 1000 full) or 'clouds' (0 to 1000); value -1 lets it go again.
local FORCE_FIELD = { time = 'force_phase', moon = 'force_moon', clouds = 'force_cover' }
function force(what, value)
    local base, why = block()
    if not base then return nil, why end
    local field = FORCE_FIELD[what]
    if not field then return nil, 'nothing to force named ' .. tostring(what) end
    poke('int32_t', base + OFF[field], math.floor(value))
    return true
end

-- The cloud cover over the fort, 0 clear to 1000 overcast (sky.lua). The
-- DLL eases towards it by game time.
function set_cover(milli)
    local base, why = block()
    if not base then return nil, why end
    poke('uint32_t', base + OFF.cover_target, math.max(0, math.min(1000, milli)))
    return true
end

-- ==========================================
-- THE CELL PROBE
-- ==========================================
-- Asks the DLL about map column (x, y) at the view's level; its next plan
-- walks it as it walks every screen cell and writes what it found.
-- ask_cell returns the serial to wait for; cell_answer returns the answer
-- once the DLL has written it, else nil.
function ask_cell(x, y)
    local base, why = block()
    if not base then return nil, why end
    poke('int32_t', base + OFF.query_x, x)
    poke('int32_t', base + OFF.query_y, y)
    local serial = peek('uint32_t', base + OFF.query_serial) + 1
    poke('uint32_t', base + OFF.query_serial, serial)
    return serial
end

function cell_answer(serial)
    local base = block()
    if not base or peek('uint32_t', base + OFF.query_done) ~= serial then return nil end
    return {
        z = peek('int32_t', base + OFF.q_z), depth = peek('uint32_t', base + OFF.q_depth),
        tt = peek('uint32_t', base + OFF.q_tt), des = peek('uint32_t', base + OFF.q_des),
        class = peek('uint32_t', base + OFF.q_class), why = peek('uint32_t', base + OFF.q_why),
        outside = peek('uint32_t', base + OFF.outside_mask), subterranean = peek('uint32_t', base + OFF.subterranean_mask),
        hidden = peek('uint32_t', base + OFF.hidden_mask), flow = peek('uint32_t', base + OFF.flow_mask),
    }
end

-- ==========================================
-- STATUS, for the command
-- ==========================================
-- A table of everything the DLL reports, or nil and why.
function daylight()
    local base = block()
    if not base then return 1000 end
    return peek('uint32_t', base + OFF.daylight_milli)
end

function status()
    local base, why = block()
    if not base then return nil, why end
    local s = {}
    for _, k in ipairs({ 'enabled', 'install', 'hooked', 'install_failed', 'change', 'change_done', 'map_ready',
                         'night_rgb', 'under_rgb', 'cycle_ticks', 'dusk_ticks', 'daylight_milli', 'sky_rgb',
                         'screen_cells', 'df_cells_last', 'own_cells_last', 'sky_cells_last', 'sdl_ok',
                         'covered_cells_last', 'sunset_milli', 'full_rgb', 'clouds_milli', 'cover_target',
                         'cover_now', 'moon_milli', 'torch_radius', 'torch_rgb', 'light_count', 'lights_in_view',
                         'lit_cells_last', 'fields_made', 'season_swing', 'sunrise_at', 'sunset_at',
                         'magma_radius', 'magma_rgb', 'fire_radius', 'fire_rgb', 'magma_cells_last',
                         'glow_cells_last', 'held_torch_radius', 'held_torch_rgb',
                         'lantern_radius', 'lantern_rgb', 'lamppost_radius', 'lamppost_rgb',
                         'campfire_radius', 'campfire_rgb',
                         'bloom_strength', 'haze_strength', 'bloom_custom_ok' }) do
        s[k] = peek('uint32_t', base + OFF[k])
    end
    s.mat_radius, s.mat_gain = {}, {}
    for i = 1, MAT_KINDS do
        s.mat_radius[i] = peek('uint32_t', base + OFF.mat_radius + (i - 1) * 4)
        s.mat_gain[i] = peek('uint32_t', base + OFF.mat_gain + (i - 1) * 4)
    end
    for _, k in ipairs({ 'force_phase', 'force_moon', 'force_cover' }) do
        s[k] = peek('int32_t', base + OFF[k])
    end
    s.tile_px_last = peek('int32_t', base + OFF.tile_px_last)
    for _, k in ipairs({ 'clock', 'prerender_calls', 'plans', 'frames', 'frames_lit', 'df_cells', 'own_cells',
                         'full_frames', 'unplanned', 'full_redraws' }) do
        s[k] = peek('int64_t', base + OFF[k])
    end
    for _, k in ipairs({ 'plan_us_total', 'plan_us_max', 'draw_us_total', 'draw_us_max', 'light_us_total', 'light_us_max' }) do
        s[k] = peek('double', base + OFF[k])
    end
    s.renderer_class = read_string(base + OFF.renderer_class, CLASS_BYTES)
    return s
end