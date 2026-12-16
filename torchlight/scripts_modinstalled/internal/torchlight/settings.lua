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

-- name, default, lowest, highest, what it is (for the command's listing)
local SPEC = {
    { 'night', 70, 0, 100, 'how dark the darkest night gets, 0 none to 100 black' },
    { 'underground', 75, 0, 100, 'how dark indoors and underground are, 0 none to 100 black' },
    { 'day_length', 1, 0.05, 30, 'game days in one day and night (below 1 to watch dusk quickly)' },
    { 'dusk_hours', 3, 0.1, 10, 'hours each of dawn and dusk takes, of a 24 hour day and night' },
    { 'sunset', 60, 0, 100, 'how strongly dawn and dusk pass through their colours, 0 none' },
    { 'moonlight', 50, 0, 100, 'how much brighter and bluer a full moon is than a new moon, 0 none' },
    { 'clouds', 50, 0, 100, 'how much a full overcast dims the day, 0 none' },
    { 'torch_radius', 8, 1, 20, 'tiles a torch lights round it' },
    { 'torch_strength', 80, 0, 100, 'how bright a torch is at its stand, 0 none' },
    { 'seasons', 50, 0, 100, 'how much longer summer days and winter nights are, 0 none, 100 six hours each way' },
    { 'fire_radius', 6, 1, 20, 'tiles a fire or campfire lights round it' },
    { 'fire_strength', 90, 0, 100, 'how bright a fire is where it burns, 0 none' },
    { 'magma_radius', 4, 0, 12, 'tiles magma glows across, 0 none' },
    { 'magma_strength', 80, 0, 100, 'how bright magma glows, 0 none' },
    { 'glow_radius', 4, 1, 12, 'tiles a glowing plant lights round it' },
    { 'glow_strength', 100, 0, 300, 'how bright glowing plants are, each in its own colour, 0 none, past 100 a wider full-colour pool' },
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
    if _G.torchlight_settings then return _G.torchlight_settings end
    local t = {}
    local f = io.open(FILE, 'r')
    if f then
        local ok, parsed = pcall(json.decode, f:read('*a'))
        f:close()
        if ok and type(parsed) == 'table' then t = parsed end
    end
    local s = {}
    for _, sp in ipairs(SPEC) do
        local v = tonumber(t[sp[1]])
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

function list()
    local out = {}
    local s = get()
    for _, sp in ipairs(SPEC) do
        out[#out + 1] = { name = sp[1], value = s[sp[1]], lo = sp[3], hi = sp[4], about = sp[5] }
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
    return rgb(moon(1), moon(2), moon(3)), rgb(under, under, under), cycle, dusk, math.floor(s.sunset * 10 + 0.5),
        rgb(fullmoon(1), fullmoon(2), fullmoon(3)), math.floor(s.clouds * 10 + 0.5),
        math.floor(s.torch_radius + 0.5),
        rgb(TORCH[1] * s.torch_strength / 100, TORCH[2] * s.torch_strength / 100, TORCH[3] * s.torch_strength / 100),
        math.floor(s.seasons * 2.5 + 0.5),
        math.floor(s.fire_radius + 0.5),
        rgb(FIRE[1] * s.fire_strength / 100, FIRE[2] * s.fire_strength / 100, FIRE[3] * s.fire_strength / 100),
        math.floor(s.magma_radius + 0.5),
        rgb(MAGMA[1] * s.magma_strength / 100, MAGMA[2] * s.magma_strength / 100, MAGMA[3] * s.magma_strength / 100),
        math.floor(s.glow_radius + 0.5),
        math.floor(s.glow_strength + 0.5)
end
