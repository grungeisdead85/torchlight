--@ module = true
-- internal/torchlight/lights.lua
-- ==========================================
-- TORCHLIGHT: THE LIGHTS ON THE MAP
-- ==========================================
-- Lists every finished torch stand, fire and campfire and hands the list to the DLL
-- (native.set_lights), which works out and draws their light
-- (torchlight_dll.cpp: TORCHES). Scanned now and every SCAN_TICKS game
-- ticks; the list is only sent when it has changed, so the DLL keeps its
-- light fields otherwise.
--
-- WHICH BUILDINGS: workshops whose custom_type is the TORCHLIGHT_STAND
-- def's id (as torchlight-probe.lua found them), at their centre tile.
-- Only finished ones give light: a 1x1 stand's last build stage is 1
-- (getBuildStage() == getMaxBuildStage(), as the probe measured), the same
-- stages the art draws the flame at.
-- The list read is buildings.other.WORKSHOP_CUSTOM, DF's own list of
-- custom workshops, so a fort's other buildings are never walked; if
-- DFHack has no such list, buildings.all is walked instead (slower).
--
-- FIRES (stage 6): DF keeps every burning tile (grass, trees, items) in
-- world.event.fires and every campfire in world.event.campfires, each
-- with its pos. They follow the stands in the list (KIND_FIRE,
-- KIND_CAMPFIRE), so if more than the DLL's 4096 lights burn at once it
-- is fires that go unlit, never stands. A wildfire changes the list every
-- scan; the DLL keeps the field of any light whose place in the list and
-- tile are the same as before.
--
-- GLOWS (stage 6B): DF has no glow token for plants, so a plant glows if
-- one of its raw's PREFSTRINGs mentions a glow (GLOW_WORDS: DC's Cavern
-- Flora writes "eerie glow", "mysterious glow", "cheery glow" on Armok's
-- torch, the glowshroom and the torch-cap; no vanilla plant does), or if
-- its ID is on GLOW_EXTRA (glowing in spirit but not in its prefstrings).
-- Each glows in its OWN colour: the raw's tree colour for a tree, its
-- shrub colour for a shrub, from DF's 16-colour palette, raised to full
-- brightness so the hue is the raw's; glow_strength (the DLL's glow_gain)
-- sets how bright. Only living plants out of sight of the sky glow (the
-- surface has the sun and moon). A tree glows on every level of its trunk
-- column that is trunk or cap, read from the map (stage 6F), and on the
-- level above its top unless that is a wall. A sapling glows in its
-- raw's sapling colour. Plants are scanned every PLANT_SCAN_TICKS (they
-- seldom change); past GLOW_MAX glowing tiles an even sample glows, so a
-- cavern full of them never lights up like a string of fairy lights.
-- Glows come after the stands and before fires in the list.
-- ==========================================

local SCAN_TICKS = 10
local KIND_TORCH, KIND_FIRE, KIND_CAMPFIRE, KIND_GLOW = 1, 2, 3, 4   -- (torchlight_dll.cpp: KIND_*)

local settings = reqscript('internal/torchlight/settings')

local GLOW_WORDS = { 'glow', 'lumin' }   -- found in a PREFSTRING (lower case), the plant glows
local GLOW_EXTRA = {                     -- plant raw IDs that glow whatever their prefstrings say
    DCCF_FIREHEART = true,               -- emberheart: "comforting warmth", wood at a fixed warm temperature
    DCCF_MUSHROOM_MAGMA = true,          -- magma cap: "inner warmth"; "faintly glowing" in its raw comment
    FUNGIWOOD = true,                    -- too dark in most caverns
    NETHER_CAP = true,                    -- too dark in most caverns
}
local GLOW_MAX = 3072                    -- glowing tiles sent, at most (a tree is one a level; stage 6G:
                                         -- 384 left most caps in a cavern dark, a sample of plants)
local PLANT_SCAN_TICKS = 1200            -- a game day between plant scans
local MAX_LIST = 4096                    -- the DLL's light list (stage 6D: fire reading stops there)

-- DF's default 16 colours (data/init/colors.txt), index fg + 8 * bright.
local PALETTE = {
    [0] = { 0, 0, 0 }, { 0, 0, 128 }, { 0, 128, 0 }, { 0, 128, 128 },
    { 128, 0, 0 }, { 128, 0, 128 }, { 128, 128, 0 }, { 192, 192, 192 },
    { 128, 128, 128 }, { 0, 0, 255 }, { 0, 255, 0 }, { 0, 255, 255 },
    { 255, 0, 0 }, { 255, 0, 255 }, { 255, 255, 0 }, { 255, 255, 255 },
}

_G.torchlight_lights = _G.torchlight_lights or { timer = nil, key = '', count = 0, source = '-' }
local S = _G.torchlight_lights

local function stand_def_id()
    for _, d in ipairs(df.global.world.raws.buildings.workshops) do
        if d.code == 'TORCHLIGHT_STAND' then return d.id end
    end
    return nil
end

-- A raw colour (fg, bg, bright) as 0 to 1 channels, its brightest at 1:
-- the hue only (nil for black, which would give no light).
local function hue_of(c)
    local ok, rgb = pcall(function() return PALETTE[(c[0] + 8 * c[2]) % 16] end)
    if not ok or not rgb then return nil end
    local top = math.max(rgb[1], rgb[2], rgb[3])
    if top == 0 then return nil end
    return { rgb[1] / top, rgb[2] / top, rgb[3] / top }
end

-- Which plant raws glow, by raw index: { tree = hue, shrub = hue }.
-- Worked out once a load.
local function glowing_raws()
    if S.glow_raws then return S.glow_raws end
    local out = {}
    for i, raw in ipairs(df.global.world.raws.plants.all) do
        local glows = GLOW_EXTRA[raw.id] or false
        if not glows then
            for _, p in ipairs(raw.prefstring) do
                local words = p.value:lower()
                for _, w in ipairs(GLOW_WORDS) do
                    if words:find(w, 1, true) then glows = true end
                end
            end
        end
        if glows then
            local tree, shrub = hue_of(raw.colors.tree_color), hue_of(raw.colors.shrub_color)
            local sapling = hue_of(raw.colors.sapling_color)
            -- (a tree raw's sapling takes its sapling colour, a shrub raw's shrub its shrub colour)
            out[i] = { tree = tree or shrub, shrub = shrub or tree, sapling = sapling or tree or shrub, id = raw.id }
        end
    end
    S.glow_raws = out
    return out
end

-- The glowing tiles now: { {x, y, z, hue}, ... }, sampled down to GLOW_MAX
-- by whole plants (stage 6E: a sample taken tile by tile kept falling on
-- the same level of every 3-tile tree, and the bases went dark).
local function scan_plants()
    local raws = glowing_raws()
    local groups, total = {}, 0
    if not next(raws) then return {} end
    for _, p in ipairs(df.global.world.plants.all) do
        local g = raws[p.material]
        if g and not p.damage_flags.dead and not p.damage_flags.season_dead then
            local ok, outside = pcall(function()
                local des = dfhack.maps.getTileFlags(p.pos)
                return des and des.outside
            end)
            if ok and not outside then
                local tree = p.tree_info ~= nil
                local shrub = df.plant_type.attrs[p.type].is_shrub
                local hue = tree and g.tree or (shrub and g.shrub or g.sapling)
                local at = p.pos
                if hue then
                    local found = {}
                    found[#found + 1] = { at.x, at.y, at.z, hue }
                    if tree then
                        -- (stage 6F) the tree's real levels, read up its trunk column:
                        -- body_height is the room DF set aside (the probe read 10 for
                        -- every tree, a torch-cap's cap being 2 levels above its base),
                        -- so 6D/6E's glows sat in the rock above. Every level of trunk
                        -- or cap glows, and the level above the top too if it isn't a
                        -- wall (a cap seen from above).
                        local z, last = at.z + 1, at.z + math.max(1, p.tree_info.body_height) - 1
                        local top = at.z
                        while z <= last do
                            local tt = dfhack.maps.getTileType(at.x, at.y, z)
                            local m = tt and df.tiletype.attrs[tt].material
                            if m ~= df.tiletype_material.TREE and m ~= df.tiletype_material.MUSHROOM then break end
                            found[#found + 1] = { at.x, at.y, z, hue }
                            top, z = z, z + 1
                        end
                        local tt = dfhack.maps.getTileType(at.x, at.y, top + 1)
                        local shape = tt and df.tiletype.attrs[tt].shape
                        if shape and df.tiletype_shape.attrs[shape].basic_shape ~= df.tiletype_shape_basic.Wall then
                            found[#found + 1] = { at.x, at.y, top + 1, hue }
                        end
                    end
                    groups[#groups + 1] = found
                    total = total + #found
                end
            end
        end
    end
    S.glow_found = total
    -- every plant, or an even sample of plants whose tiles fit GLOW_MAX
    local step = total <= GLOW_MAX and 1 or total / GLOW_MAX
    local out, next_pick = {}, 1
    for i, g in ipairs(groups) do
        if i >= next_pick then
            if #out + #g > GLOW_MAX then break end
            for _, t in ipairs(g) do out[#out + 1] = t end
            next_pick = next_pick + step
        end
    end
    return out
end

local function candidates()
    local ok, list = pcall(function() return df.global.world.buildings.other.WORKSHOP_CUSTOM end)
    if ok and list then return list, 'WORKSHOP_CUSTOM' end
    return df.global.world.buildings.all, 'all'
end

-- The finished stands: a list of {x, y, z, kind}.
function scan()
    local id = stand_def_id()
    local out = {}
    if id then
        local list, source = candidates()
        S.source = source
        for _, b in ipairs(list) do
            local ok, lit = pcall(function()
                return b:getType() == df.building_type.Workshop and b.custom_type == id
                    and b:getBuildStage() >= b:getMaxBuildStage()
            end)
            if ok and lit then out[#out + 1] = { b.centerx, b.centery, b.z, KIND_TORCH } end
        end
    end
    -- GLOWS: the plant scan's tiles, each in its own colour at glow_strength
    if not S.plants or (S.plant_ticks or 0) <= 0 then
        local ok, found = pcall(scan_plants)
        S.plants = ok and found or {}
        S.plant_ticks = PLANT_SCAN_TICKS
    end
    S.plant_ticks = S.plant_ticks - SCAN_TICKS
    -- (each at full hue: the DLL's glow_gain, from glow_strength, sets the brightness)
    local on = (settings.get().glow_strength or 0) > 0
    if on then
        for _, g in ipairs(S.plants) do
            local hue = g[4]
            local rgb = (math.floor(hue[1] * 255 + 0.5) << 16) | (math.floor(hue[2] * 255 + 0.5) << 8)
                | math.floor(hue[3] * 255 + 0.5)
            out[#out + 1] = { g[1], g[2], g[3], KIND_GLOW | (rgb << 8) }
        end
    end
    S.glows = on and #S.plants or 0
    local fires, camps = 0, 0
    pcall(function()
        local list = df.global.world.event.fires
        fires = #list
        for _, f in ipairs(list) do
            if #out >= MAX_LIST then break end   -- (the list is full: the rest would be dropped anyway)
            local p = f.pos   -- (each .pos makes a new DFHack object: read it once)
            out[#out + 1] = { p.x, p.y, p.z, KIND_FIRE }
        end
    end)
    pcall(function()
        for _, c in ipairs(df.global.world.event.campfires) do
            local p = c.pos
            out[#out + 1] = { p.x, p.y, p.z, KIND_CAMPFIRE }
            camps = camps + 1
        end
    end)
    S.fires, S.campfires = fires, camps
    return out
end

-- SLOTS (stage 6C): each light keeps the same place in the list for as
-- long as it lasts, and a new one takes the lowest free place, so the
-- DLL keeps the fields of lights that stayed (it keys them by place). A
-- place left empty is sent as false (kind 0). Stands and glows come
-- before fires in the scan, and fires past MAX_LIGHTS are dropped there,
-- so a free place always exists.
local MAX_LIGHTS = 4096   -- (native.lua: MAX_LIGHTS)
local function place(list)
    local old = S.slots or {}
    local slots, taken, fresh = {}, {}, {}
    for _, l in ipairs(list) do
        local key = l[1] .. ',' .. l[2] .. ',' .. l[3] .. ',' .. l[4]
        local s = old[key]
        if s and not taken[s] then slots[key], taken[s] = s, l
        elseif not slots[key] then fresh[#fresh + 1] = { key, l } end
    end
    local free = 1
    for _, f in ipairs(fresh) do
        while taken[free] do free = free + 1 end
        if free > MAX_LIGHTS then break end
        slots[f[1]], taken[free] = free, f[2]
    end
    local top = 0
    for s in pairs(taken) do if s > top then top = s end end
    local out = {}
    for s = 1, top do out[s] = taken[s] or false end
    S.slots = slots
    return out, #fresh
end

local function update(send)
    local t0 = os.clock()
    local ok, list = pcall(scan)
    if not ok then return end
    if #list > MAX_LIGHTS then   -- (fires are last: they are the ones dropped)
        for i = #list, MAX_LIGHTS + 1, -1 do list[i] = nil end
    end
    local out, fresh = place(list)
    local parts = {}
    for i, l in ipairs(out) do parts[i] = l and (l[1] .. ',' .. l[2] .. ',' .. l[3] .. ',' .. l[4]) or '-' end
    local key = table.concat(parts, ';')
    if key ~= S.key then
        S.key, S.count = key, #list
        send(out)
        S.sends = (S.sends or 0) + 1
    end
    -- (timing, for the status: the Lua side's cost each scan)
    local ms = (os.clock() - t0) * 1000
    S.scans = (S.scans or 0) + 1
    S.ms_total = (S.ms_total or 0) + ms
    if ms > (S.ms_max or 0) then S.ms_max = ms end
end

-- At map load: the list now, then every SCAN_TICKS. send(list) hands it
-- to the DLL (native.set_lights).
function start(send)
    stop()
    S.key, S.slots = '', nil
    S.scans, S.sends, S.ms_total, S.ms_max = 0, 0, 0, 0
    S.glow_raws, S.plants = nil, nil   -- (a new world may hold other plants)
    update(send)
    local function tick()
        update(send)
        S.timer = dfhack.timeout(SCAN_TICKS, 'ticks', tick)
    end
    S.timer = dfhack.timeout(SCAN_TICKS, 'ticks', tick)
end

function stop()
    if S.timer then dfhack.timeout_active(S.timer, nil) end
    S.timer = nil
end

function last()
    return S.count, S.source
end

-- Fires and campfires in the last scan.
function fires()
    return S.fires or 0, S.campfires or 0
end

-- The Lua side's cost: scans, sends, ms a scan on average and at most.
function cost()
    local n = S.scans or 0
    return n, S.sends or 0, n > 0 and S.ms_total / n or 0, S.ms_max or 0
end

-- Glowing plant tiles found, sent, and the glowing raws' IDs (GLOWS).
function glows()
    local ids = {}
    for _, g in pairs(S.glow_raws or {}) do ids[#ids + 1] = g.id end
    table.sort(ids)
    return S.glow_found or 0, S.glows or 0, table.concat(ids, ', ')
end
