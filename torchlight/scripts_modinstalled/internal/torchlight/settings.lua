--@ module = true
-- internal/torchlight/settings.lua
-- ==========================================
-- TORCHLIGHT: THE SETTINGS
-- ==========================================
-- One set of settings for every world (lighting/PLAN.md), kept in
-- dfhack-config/torchlight.json in DF's folder. Read once and cached;
-- written whenever one changes. Until the settings window (stage 8) they
-- are set from the console: torchlight set <name> <value>.
--
-- WHAT THE DLL GETS: not the sliders themselves but what they come to
-- (to_dll): the night sky's colour, the colour indoors and underground,
-- and the day's and dusk's lengths in ticks (1200 ticks a game day).
-- ==========================================

local json = require('json')

local FILE = 'dfhack-config/torchlight.json'

local GROUPS = {
    { key = 'sky',    title = 'Sky & Time' },
    { key = 'flames', title = 'Flames & Magma' },
    { key = 'plants', title = 'Glowing Plants' },
    { key = 'metals', title = 'Glowing Metals' },
}

-- Order matches DLL mat_radius[0..17] / mat_gain[0..17] (KIND_MAT_BASE = 16).
local MAT_KEYS = {
    'plant_tree', 'plant_shrub', 'plant_sapling', 'plant_workshop', 'plant_furniture',
    'plant_wall', 'plant_floor', 'plant_item', 'plant_container', 'plant_carried',
    'metal_vein', 'metal_workshop', 'metal_furniture', 'metal_wall',
    'metal_floor', 'metal_item', 'metal_container', 'metal_carried',
}

-- name, default, lowest, highest, what it is, group
local SPEC = {
    -- Sky & Time
    { 'night', 70, 0, 100, 'how dark the darkest night gets, 0 none to 100 black', 'sky' },
    { 'underground', 75, 0, 100, 'how dark indoors and underground are, 0 none to 100 black', 'sky' },
    { 'day_length', 1, 0.05, 30, 'game days in one day and night (below 1 to watch dusk quickly)', 'sky' },
    { 'dusk_hours', 3, 0.1, 10, 'hours each of dawn and dusk takes, of a 24 hour day and night', 'sky' },
    { 'seasons', 50, 0, 100, 'how much longer summer days and winter nights are, 0 none, 100 six hours each way', 'sky' },
    { 'sunset', 60, 0, 100, 'how strongly dawn and dusk pass through their colours, 0 none', 'sky' },
    { 'moonlight', 50, 0, 100, 'how much brighter and bluer a full moon is than a new moon, 0 none', 'sky' },
    { 'clouds', 50, 0, 100, 'how much a full overcast dims the day, 0 none', 'sky' },
    -- Flames & Magma
    { 'torch_radius', 8, 1, 20, 'tiles a torch stand lights round it', 'flames' },
    { 'torch_strength', 80, 0, 100, 'how bright a torch stand is, 0 none', 'flames' },
    { 'held_torch_radius', 6, 0, 20, 'tiles a carried torch lights round its bearer, 0 none', 'flames' },
    { 'held_torch_strength', 75, 0, 100, 'how bright a carried torch is, 0 none', 'flames' },
    { 'lantern_radius', 9, 0, 20, 'tiles a worn belt lantern lights round its bearer, 0 none', 'flames' },
    { 'lantern_strength', 90, 0, 100, 'how bright a worn belt lantern is, 0 none', 'flames' },
    { 'campfire_radius', 10, 0, 20, 'tiles a campfire lights round it, 0 none', 'flames' },
    { 'campfire_strength', 90, 0, 100, 'how bright a campfire is, 0 none', 'flames' },
    { 'fire_radius', 6, 1, 20, 'tiles a burning fire lights round it', 'flames' },
    { 'fire_strength', 90, 0, 100, 'how bright a burning fire is where it burns, 0 none', 'flames' },
    { 'magma_radius', 4, 0, 12, 'tiles magma glows across, 0 none', 'flames' },
    { 'magma_strength', 80, 0, 100, 'how bright magma glows, 0 none', 'flames' },
    { 'auto_equip_lights', 2, 0, 2, 'civilian darkness PickupEquipment: 0 off, 1 belt lanterns only, 2 lanterns with torch fallback', 'flames' },
    -- Glowing Plants
    { 'plant_tree_radius', 5, 0, 12, 'tiles living cavern glowing trees light round them, 0 none', 'plants' },
    { 'plant_tree_strength', 80, 0, 300, 'how bright living glowing trees are, 0 none', 'plants' },
    { 'plant_shrub_radius', 3, 0, 12, 'tiles living cavern glowing shrubs light round them, 0 none', 'plants' },
    { 'plant_shrub_strength', 70, 0, 300, 'how bright living glowing shrubs are, 0 none', 'plants' },
    { 'plant_sapling_radius', 2, 0, 12, 'tiles living glowing tree saplings light round them, 0 none', 'plants' },
    { 'plant_sapling_strength', 60, 0, 300, 'how bright living glowing saplings are, 0 none', 'plants' },
    { 'plant_workshop_radius', 3, 0, 12, 'tiles workshops and furnaces made of glowing wood light round them, 0 none', 'plants' },
    { 'plant_workshop_strength', 50, 0, 300, 'how bright glowing-wood workshops and furnaces are, 0 none', 'plants' },
    { 'plant_furniture_radius', 3, 0, 12, 'tiles furniture (beds, doors, tables, statues, etc.) of glowing wood lights round it, 0 none', 'plants' },
    { 'plant_furniture_strength', 50, 0, 300, 'how bright glowing-wood furniture is, 0 none', 'plants' },
    { 'plant_wall_radius', 2, 0, 12, 'tiles constructed glowing-wood walls, fortifications and raised drawbridges light round them, 0 none', 'plants' },
    { 'plant_wall_strength', 40, 0, 300, 'how bright constructed glowing-wood walls and raised drawbridges are, 0 none', 'plants' },
    { 'plant_floor_radius', 2, 0, 12, 'tiles glowing-wood floors, stairs, ramps, bridges, roads and grates light round them, 0 none', 'plants' },
    { 'plant_floor_strength', 35, 0, 300, 'how bright glowing-wood floors, stairs, ramps, bridges and roads are, 0 none', 'plants' },
    { 'plant_item_radius', 2, 0, 12, 'tiles loose glowing plant items (ground, stockpiles, workshops) light round them, 0 none', 'plants' },
    { 'plant_item_strength', 50, 0, 300, 'how bright loose glowing plant items are, 0 none', 'plants' },
    { 'plant_container_radius', 2, 0, 12, 'tiles glowing plant items inside bins, barrels, bags or chests light round them, 0 none', 'plants' },
    { 'plant_container_strength', 35, 0, 300, 'how bright glowing plant items in containers are, 0 none', 'plants' },
    { 'plant_carried_radius', 3, 0, 12, 'tiles glowing plant items worn or carried by units light round them, 0 none', 'plants' },
    { 'plant_carried_strength', 60, 0, 300, 'how bright carried glowing plant items are, 0 none', 'plants' },
    -- Glowing Metals
    { 'metal_vein_radius', 3, 0, 12, 'tiles revealed unmined glowing metal veins and spires light round them, 0 none', 'metals' },
    { 'metal_vein_strength', 80, 0, 300, 'how bright revealed unmined glowing metal veins and spires are, 0 none', 'metals' },
    { 'metal_workshop_radius', 3, 0, 12, 'tiles workshops and furnaces made of glowing metal light round them, 0 none', 'metals' },
    { 'metal_workshop_strength', 70, 0, 300, 'how bright glowing-metal workshops and furnaces are, 0 none', 'metals' },
    { 'metal_furniture_radius', 3, 0, 12, 'tiles furniture (beds, doors, tables, statues, etc.) of glowing metal lights round it, 0 none', 'metals' },
    { 'metal_furniture_strength', 70, 0, 300, 'how bright glowing-metal furniture is, 0 none', 'metals' },
    { 'metal_wall_radius', 2, 0, 12, 'tiles constructed glowing-metal walls, fortifications and raised drawbridges light round them, 0 none', 'metals' },
    { 'metal_wall_strength', 60, 0, 300, 'how bright constructed glowing-metal walls and raised drawbridges are, 0 none', 'metals' },
    { 'metal_floor_radius', 2, 0, 12, 'tiles glowing-metal floors, stairs, ramps, bridges, roads and grates light round them, 0 none', 'metals' },
    { 'metal_floor_strength', 50, 0, 300, 'how bright glowing-metal floors, stairs, ramps, bridges and roads are, 0 none', 'metals' },
    { 'metal_item_radius', 2, 0, 12, 'tiles loose glowing metal items (wafers, gear, stockpiles, workshops) light round them, 0 none', 'metals' },
    { 'metal_item_strength', 60, 0, 300, 'how bright loose glowing metal items are, 0 none', 'metals' },
    { 'metal_container_radius', 2, 0, 12, 'tiles glowing metal items inside bins, barrels, bags or chests light round them, 0 none', 'metals' },
    { 'metal_container_strength', 40, 0, 300, 'how bright glowing metal items in containers are, 0 none', 'metals' },
    { 'metal_carried_radius', 3, 0, 12, 'tiles glowing metal gear or clothing worn or carried by units lights round them, 0 none', 'metals' },
    { 'metal_carried_strength', 70, 0, 300, 'how bright carried glowing metal gear and clothing is, 0 none', 'metals' },
}

-- Fallback names when reading a pre-layout-17 torchlight.json.
local MIGRATE = {
    plant_tree_radius = 'plant_wild_radius', plant_tree_strength = 'plant_wild_strength',
    plant_shrub_radius = 'plant_wild_radius', plant_shrub_strength = 'plant_wild_strength',
    plant_sapling_radius = 'plant_wild_radius', plant_sapling_strength = 'plant_wild_strength',
    plant_workshop_radius = 'furn_radius', plant_workshop_strength = 'furn_strength',
    plant_furniture_radius = 'furn_radius', plant_furniture_strength = 'furn_strength',
    plant_wall_radius = 'const_radius', plant_wall_strength = 'const_strength',
    plant_floor_radius = 'const_radius', plant_floor_strength = 'const_strength',
    plant_item_radius = 'item_radius', plant_item_strength = 'item_strength',
    plant_container_radius = 'container_radius', plant_container_strength = 'container_strength',
    plant_carried_radius = 'carried_radius', plant_carried_strength = 'carried_strength',
    metal_vein_radius = 'vein_radius', metal_vein_strength = 'vein_strength',
    metal_workshop_radius = 'metal_radius', metal_workshop_strength = 'metal_strength',
    metal_furniture_radius = 'metal_radius', metal_furniture_strength = 'metal_strength',
    metal_wall_radius = 'metal_radius', metal_wall_strength = 'metal_strength',
    metal_floor_radius = 'metal_radius', metal_floor_strength = 'metal_strength',
    metal_item_radius = 'metal_radius', metal_item_strength = 'metal_strength',
    metal_container_radius = 'metal_radius', metal_container_strength = 'metal_strength',
    metal_carried_radius = 'metal_radius', metal_carried_strength = 'metal_strength',
}

-- The night sky leans blue as it darkens (red and green kept at these
-- fractions of blue at full darkness; none at no darkness). NEW_MOON is
-- the night setting's own colour (stage 4's, "dark without much blue");
-- FULL_MOON leans bluer, at a level the moonlight setting raises.
local NEW_MOON = { 0.78, 0.86, 1.0 }
local FULL_MOON = { 0.62, 0.76, 1.0 }
local FULL_MOON_LIFT = 0.6   -- moonlight 100 lifts the full moon this share of the way to day

-- A torch's light at full strength: a warm flame colour. A fire burns
-- redder and wilder than a tended torch; magma a deep orange-red.
local TORCH = { 1.0, 0.67, 0.36 }
local LANTERN = { 1.0, 0.80, 0.48 }
local FIRE = { 1.0, 0.55, 0.22 }
local MAGMA = { 1.0, 0.42, 0.12 }

local function spec_of(name)
    for _, s in ipairs(SPEC) do if s[1] == name then return s end end
    return nil
end

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

-- The settings, from the file the first time, then cached in
-- _G.torchlight_settings (one cache for every copy of this file). Missing
-- or bad values take their defaults; the file is never trusted beyond
-- each value's range.
function get()
    if _G.torchlight_settings and _G.torchlight_settings.plant_tree_radius ~= nil then
        return _G.torchlight_settings
    end
    local t = {}
    local f = io.open(FILE, 'r')
    if f then
        local ok, parsed = pcall(json.decode, f:read('*a'))
        f:close()
        if ok and type(parsed) == 'table' then t = parsed end
    end
    local s = {}
    for _, sp in ipairs(SPEC) do
        local raw = t[sp[1]]
        if raw == nil and MIGRATE[sp[1]] then raw = t[MIGRATE[sp[1]]] end
        local v = tonumber(raw)
        s[sp[1]] = v and clamp(v, sp[3], sp[4]) or sp[2]
    end
    _G.torchlight_settings = s
    return s
end

local function save(s)
    local ok, text = pcall(json.encode, s)
    if not ok then return false end
    local f = io.open(FILE, 'w')
    if not f then return false end
    f:write(text)
    f:close()
    return true
end

-- Sets one setting and saves. Returns the value kept (clamped to its
-- range), or nil and why.
function set(name, value)
    local sp = spec_of(name)
    if not sp then return nil, 'no setting named ' .. tostring(name) end
    local v = tonumber(value)
    if not v then return nil, 'not a number: ' .. tostring(value) end
    local s = get()
    s[name] = clamp(v, sp[3], sp[4])
    if not save(s) then return nil, 'could not write ' .. FILE end
    return s[name]
end

function groups()
    return GROUPS
end

function list(group_key)
    local out = {}
    local s = get()
    for _, sp in ipairs(SPEC) do
        if not group_key or sp[6] == group_key then
            out[#out + 1] = { name = sp[1], value = s[sp[1]], lo = sp[3], hi = sp[4], about = sp[5], group = sp[6] }
        end
    end
    return out
end

-- ==========================================
-- WHAT THE DLL GETS
-- ==========================================
local function rgb(r, g, b)
    local function c(v) return math.floor(clamp(v, 0, 1) * 255 + 0.5) end
    return (c(r) << 16) | (c(g) << 8) | c(b)
end

-- night_rgb, under_rgb, cycle_ticks, dusk_ticks, sunset_milli, full_rgb, clouds_milli,
-- torch_radius, torch_rgb, season_swing (thousandths of the cycle the
-- day's share swings each way: seasons 100 is 250, 6 hours of 24),
-- fire_radius, fire_rgb, magma_radius, magma_rgb, glow_radius, glow_gain (each
-- plant's colour is sent at full hue by lights.lua; glow_strength is the
-- DLL's glow_gain, in hundredths)
function to_dll()
    local s = get()
    local night = 1 - s.night / 100          -- the light left at darkest night (a new moon)
    local under = 1 - s.underground / 100
    local full = night + (1 - night) * FULL_MOON_LIFT * s.moonlight / 100
    local function moon(k) return night * (1 - (1 - NEW_MOON[k]) * (1 - night)) end
    local function fullmoon(k) return full * (1 - (1 - FULL_MOON[k]) * (1 - night)) end
    local cycle = math.max(1, math.floor(s.day_length * 1200 + 0.5))
    local dusk = math.max(1, math.floor(cycle * s.dusk_hours / 24 + 0.5))
    local mr, mg = {}, {}
    for i, key in ipairs(MAT_KEYS) do
        mr[i] = math.floor(s[key .. '_radius'] + 0.5)
        mg[i] = math.floor(s[key .. '_strength'] + 0.5)
    end
    return rgb(moon(1), moon(2), moon(3)), rgb(under, under, under), cycle, dusk, math.floor(s.sunset * 10 + 0.5),
        rgb(fullmoon(1), fullmoon(2), fullmoon(3)), math.floor(s.clouds * 10 + 0.5),
        math.floor(s.torch_radius + 0.5),
        rgb(TORCH[1] * s.torch_strength / 100, TORCH[2] * s.torch_strength / 100, TORCH[3] * s.torch_strength / 100),
        math.floor(s.seasons * 2.5 + 0.5),
        math.floor(s.fire_radius + 0.5),
        rgb(FIRE[1] * s.fire_strength / 100, FIRE[2] * s.fire_strength / 100, FIRE[3] * s.fire_strength / 100),
        math.floor(s.magma_radius + 0.5),
        rgb(MAGMA[1] * s.magma_strength / 100, MAGMA[2] * s.magma_strength / 100, MAGMA[3] * s.magma_strength / 100),
        math.floor(s.held_torch_radius + 0.5),
        rgb(TORCH[1] * s.held_torch_strength / 100, TORCH[2] * s.held_torch_strength / 100,
            TORCH[3] * s.held_torch_strength / 100),
        math.floor(s.lantern_radius + 0.5),
        rgb(LANTERN[1] * s.lantern_strength / 100, LANTERN[2] * s.lantern_strength / 100,
            LANTERN[3] * s.lantern_strength / 100),
        math.floor(s.campfire_radius + 0.5),
        rgb(TORCH[1] * s.campfire_strength / 100, TORCH[2] * s.campfire_strength / 100,
            TORCH[3] * s.campfire_strength / 100),
        mr, mg
end
