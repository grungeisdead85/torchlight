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

-- name, default, lowest, highest, what it is, group, ui label, step
local SPEC = {
    -- Sky & Time
    { 'night', 80, 0, 100, 'How dark the darkest night gets (0 = no night darkening, 100 = pitch black).', 'sky', 'Night darkness', 1 },
    { 'underground', 90, 0, 100, 'How dark indoors and underground are (0 = full bright, 100 = pitch black).', 'sky', 'Underground dark', 1 },
    { 'day_length', 1, 0.05, 30, 'Game days in one full day/night cycle (below 1 to watch dawn and dusk quickly).', 'sky', 'Day length (days)', 0.25 },
    { 'dusk_hours', 3, 0.1, 10, 'Hours each of dawn and dusk takes out of a 24-hour cycle.', 'sky', 'Dawn/dusk hours', 0.25 },
    { 'seasons', 50, 0, 100, 'How much longer summer days and winter nights are (0 = equal year-round, 100 = 6h swing).', 'sky', 'Season swing', 1 },
    { 'sunset', 100, 0, 100, 'Strength of violet, rose, orange and gold colours through dawn and dusk (0 = neutral grey).', 'sky', 'Twilight colour', 1 },
    { 'moonlight', 100, 0, 100, 'How much brighter and bluer a full moon is compared to a new moon (0 = none).', 'sky', 'Moonlight', 1 },
    { 'clouds', 50, 0, 100, 'How much full overcast dims daylight and blocks moonlight at night (0 = none).', 'sky', 'Cloud dimming', 1 },
    -- Flames & Magma
    { 'torch_radius', 6, 1, 20, 'Tiles a built torch stand lights around it.', 'flames', 'Torch stand rad', 1 },
    { 'torch_strength', 60, 0, 100, 'Brightness of a built torch stand (0 = off).', 'flames', 'Torch stand str', 1 },
    { 'held_torch_radius', 6, 0, 20, 'Tiles a carried off-hand torch lights around its bearer (0 = off).', 'flames', 'Held torch rad', 1 },
    { 'held_torch_strength', 60, 0, 100, 'Brightness of a carried off-hand torch (0 = off).', 'flames', 'Held torch str', 1 },
    { 'lantern_radius', 8, 0, 20, 'Tiles a worn lantern lights around its bearer (0 = off).', 'flames', 'Lantern rad', 1 },
    { 'lantern_strength', 75, 0, 100, 'Brightness of a worn lantern (0 = off).', 'flames', 'Lantern str', 1 },
    { 'lamppost_radius', 10, 0, 20, 'Tiles a lantern post with a lantern lights around it (0 = off).', 'flames', 'Lantern post rad', 1 },
    { 'lamppost_strength', 85, 0, 100, 'Brightness of a lantern post with a lantern (0 = off).', 'flames', 'Lantern post str', 1 },
    { 'campfire_radius', 10, 0, 20, 'Tiles a campfire lights around it (0 = off).', 'flames', 'Campfire rad', 1 },
    { 'campfire_strength', 70, 0, 100, 'Brightness of a campfire (0 = off).', 'flames', 'Campfire str', 1 },
    { 'fire_radius', 6, 1, 20, 'Tiles an uncontrolled burning wildfire lights around it.', 'flames', 'Wildfire rad', 1 },
    { 'fire_strength', 60, 0, 100, 'Brightness of burning wildfires (0 = off).', 'flames', 'Wildfire str', 1 },
    { 'magma_radius', 2, 0, 12, 'Tiles magma glows across nearby floors and walls (0 = off).', 'flames', 'Magma rad', 1 },
    { 'magma_strength', 100, 0, 100, 'Brightness of magma glow (0 = off).', 'flames', 'Magma str', 1 },
    { 'bloom_strength', 70, 0, 100, 'Overbright vibrancy on lit surfaces while keeping black unrevealed rock dark (0 = off).', 'flames', 'Bloom vibrancy', 1 },
    { 'haze_strength', 50, 0, 100, 'Soft additive atmospheric haze around lights (0 = crisp edges, 100 = heavy haze).', 'flames', 'Atmospheric haze', 1 },
    { 'auto_equip_lights', 2, 0, 2, 'Citizens entering darkness fetch personal lights via PickupEquipment: 0 = Off, 1 = Lanterns only, 2 = Lanterns, or off-hand torches as fallback.', 'flames', 'Auto-equip mode', 1 },
    -- Glowing Plants
    { 'plant_tree_radius', 6, 0, 12, 'Tiles living cavern glowing trees light around them (0 = off).', 'plants', 'Tree rad', 1 },
    { 'plant_tree_strength', 60, 0, 300, 'Brightness of living glowing trees (0 = off).', 'plants', 'Tree str', 5 },
    { 'plant_shrub_radius', 1, 0, 12, 'Tiles living cavern glowing shrubs light around them (0 = off).', 'plants', 'Shrub rad', 1 },
    { 'plant_shrub_strength', 60, 0, 300, 'Brightness of living glowing shrubs (0 = off).', 'plants', 'Shrub str', 5 },
    { 'plant_sapling_radius', 1, 0, 12, 'Tiles living glowing tree saplings light around them (0 = off).', 'plants', 'Sapling rad', 1 },
    { 'plant_sapling_strength', 60, 0, 300, 'Brightness of living glowing saplings (0 = off).', 'plants', 'Sapling str', 5 },
    { 'plant_workshop_radius', 1, 0, 12, 'Tiles glowing-wood workshops and furnaces light beyond each occupied tile (0 = off).', 'plants', 'Plant workshop rad', 1 },
    { 'plant_workshop_strength', 40, 0, 300, 'Brightness of glowing-wood workshops and furnaces (0 = off).', 'plants', 'Plant workshop str', 5 },
    { 'plant_furniture_radius', 1, 0, 12, 'Tiles glowing-wood furniture (beds, doors, tables, statues, etc.) lights around it (0 = off).', 'plants', 'Plant furn rad', 1 },
    { 'plant_furniture_strength', 100, 0, 300, 'Brightness of glowing-wood furniture (0 = off).', 'plants', 'Plant furn str', 5 },
    { 'plant_wall_radius', 1, 0, 12, 'Tiles glowing-wood constructed walls, fortifications and raised drawbridges light around them (0 = off).', 'plants', 'Plant wall rad', 1 },
    { 'plant_wall_strength', 40, 0, 300, 'Brightness of glowing-wood constructed walls and raised drawbridges (0 = off).', 'plants', 'Plant wall str', 5 },
    { 'plant_floor_radius', 1, 0, 12, 'Tiles glowing-wood floors, stairs, ramps, lowered bridges, roads and grates light around them (0 = off).', 'plants', 'Plant floor rad', 1 },
    { 'plant_floor_strength', 40, 0, 300, 'Brightness of glowing-wood floors, stairs, ramps, bridges and roads (0 = off).', 'plants', 'Plant floor str', 5 },
    { 'plant_item_radius', 1, 0, 12, 'Tiles loose glowing plant items on the ground, stockpiles or workshops light around them (0 = off).', 'plants', 'Plant item rad', 1 },
    { 'plant_item_strength', 100, 0, 300, 'Brightness of loose glowing plant items (0 = off).', 'plants', 'Plant item str', 5 },
    { 'plant_container_radius', 1, 0, 12, 'Tiles glowing plant items stored inside bins, barrels, bags, boxes or cabinets light around them (0 = off).', 'plants', 'Plant container rad', 1 },
    { 'plant_container_strength', 40, 0, 300, 'Brightness of glowing plant items inside containers (0 = off).', 'plants', 'Plant container str', 5 },
    { 'plant_carried_radius', 1, 0, 12, 'Tiles glowing plant items worn or carried by units light around them (0 = off).', 'plants', 'Plant carried rad', 1 },
    { 'plant_carried_strength', 60, 0, 300, 'Brightness of glowing plant items worn or carried by units (0 = off).', 'plants', 'Plant carried str', 5 },
    -- Glowing Metals
    { 'metal_vein_radius', 1, 0, 12, 'Tiles revealed unmined glowing metal veins and spires light around them (0 = off).', 'metals', 'Metal vein rad', 1 },
    { 'metal_vein_strength', 40, 0, 300, 'Brightness of revealed unmined glowing metal veins and spires (0 = off).', 'metals', 'Metal vein str', 5 },
    { 'metal_workshop_radius', 1, 0, 12, 'Tiles glowing-metal workshops and furnaces light beyond each occupied tile (0 = off).', 'metals', 'Metal workshop rad', 1 },
    { 'metal_workshop_strength', 40, 0, 300, 'Brightness of glowing-metal workshops and furnaces (0 = off).', 'metals', 'Metal workshop str', 5 },
    { 'metal_furniture_radius', 1, 0, 12, 'Tiles glowing-metal furniture (beds, doors, tables, statues, etc.) lights around it (0 = off).', 'metals', 'Metal furn rad', 1 },
    { 'metal_furniture_strength', 100, 0, 300, 'Brightness of glowing-metal furniture (0 = off).', 'metals', 'Metal furn str', 5 },
    { 'metal_wall_radius', 1, 0, 12, 'Tiles glowing-metal constructed walls, fortifications and raised drawbridges light around them (0 = off).', 'metals', 'Metal wall rad', 1 },
    { 'metal_wall_strength', 65, 0, 300, 'Brightness of glowing-metal constructed walls and raised drawbridges (0 = off).', 'metals', 'Metal wall str', 5 },
    { 'metal_floor_radius', 1, 0, 12, 'Tiles glowing-metal floors, stairs, ramps, lowered bridges, roads and grates light around them (0 = off).', 'metals', 'Metal floor rad', 1 },
    { 'metal_floor_strength', 30, 0, 300, 'Brightness of glowing-metal floors, stairs, ramps, bridges and roads (0 = off).', 'metals', 'Metal floor str', 5 },
    { 'metal_item_radius', 1, 0, 12, 'Tiles loose glowing metal items (wafers, bars, gear, stockpiles) light around them (0 = off).', 'metals', 'Metal item rad', 1 },
    { 'metal_item_strength', 100, 0, 300, 'Brightness of loose glowing metal items (0 = off).', 'metals', 'Metal item str', 5 },
    { 'metal_container_radius', 1, 0, 12, 'Tiles glowing metal items stored inside bins, barrels, bags, boxes or cabinets light around them (0 = off).', 'metals', 'Metal container rad', 1 },
    { 'metal_container_strength', 25, 0, 300, 'Brightness of glowing metal items inside containers (0 = off).', 'metals', 'Metal container str', 5 },
    { 'metal_carried_radius', 1, 0, 12, 'Tiles glowing metal armor, clothing or gear worn or carried by units lights around them (0 = off).', 'metals', 'Metal carried rad', 1 },
    { 'metal_carried_strength', 60, 0, 300, 'Brightness of glowing metal gear and clothing worn or carried by units (0 = off).', 'metals', 'Metal carried str', 5 },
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

function flush()
    return save(get())
end

-- Updates one setting in memory without writing to disk (for smooth slider drags).
-- Returns clamped_value, crossed_zero (or nil, err).
function set_live(name, value)
    local sp = spec_of(name)
    if not sp then return nil, 'no setting named ' .. tostring(name) end
    local v = tonumber(value)
    if not v then return nil, 'not a number: ' .. tostring(value) end
    local s = get()
    local old = s[name]
    local nv = clamp(v, sp[3], sp[4])
    s[name] = nv
    local crossed = (old == 0) ~= (nv == 0)
    return nv, crossed
end

-- Sets one setting and saves. Returns the value kept (clamped to its
-- range), or nil and why.
function set(name, value)
    local nv, why = set_live(name, value)
    if not nv then return nil, why end
    if not save(get()) then return nil, 'could not write ' .. FILE end
    return nv
end

function reset_group(group_key)
    local s = get()
    local any = false
    for _, sp in ipairs(SPEC) do
        if not group_key or sp[6] == group_key then
            if s[sp[1]] ~= sp[2] then
                s[sp[1]] = sp[2]
                any = true
            end
        end
    end
    if any then save(s) end
    return any
end

function groups()
    return GROUPS
end

local function make_entry(sp, s)
    return {
        name = sp[1], value = s[sp[1]], default = sp[2], lo = sp[3], hi = sp[4],
        about = sp[5], group = sp[6], label = sp[7] or sp[1], step = sp[8] or 1,
    }
end

function entry_of(name)
    local sp = spec_of(name)
    return sp and make_entry(sp, get()) or nil
end

function list(group_key)
    local out = {}
    local s = get()
    for _, sp in ipairs(SPEC) do
        if not group_key or sp[6] == group_key then
            out[#out + 1] = make_entry(sp, s)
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
        mr, mg,
        math.floor((s.bloom_strength or 70) + 0.5),
        math.floor((s.haze_strength or 0) + 0.5),
        math.floor((s.lamppost_radius or 10) + 0.5),
        rgb(LANTERN[1] * (s.lamppost_strength or 85) / 100, LANTERN[2] * (s.lamppost_strength or 85) / 100,
            LANTERN[3] * (s.lamppost_strength or 85) / 100)
end
