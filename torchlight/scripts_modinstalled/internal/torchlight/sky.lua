--@ module = true
-- internal/torchlight/sky.lua
-- ==========================================
-- TORCHLIGHT: THE CLOUDS OVER THE FORT
-- ==========================================
-- Reads how cloudy it is round the fort, once an in-game hour (50 ticks),
-- and hands the DLL a cover of 0 (clear) to 1000 (heavy overcast). The DLL
-- eases its light towards it by game time (torchlight_dll.cpp: CLOUDS), so
-- a change of cover never shows as a jump, and nothing moves while paused.
--
-- WHERE DF KEEPS IT (read as Detailed Weather's precipitation.lua and
-- wind.lua read it):
--   * the clouds over each world tile:
--     world_data.region_map[x][y].clouds (the fort's is [region_x // 16]
--     [region_y // 16]), with
--     stratus 0 to 3 (alto, plain, nimbo), cumulus 0 to 3 (plain,
--     towering, nimbus), cirrus yes or no, front 0 to 3 (warm, cold,
--     occluded) and fog 0 to 3. One value a world tile, so the light can't
--     jitter tile by tile across the map with it. But one world tile's
--     clouds jump hour to hour (stratus 0 to 3 between two readings, stage
--     4C), and an hour is about half a second of play: read alone they
--     strobed the light. So the clouds are averaged over the world tiles
--     within RADIUS of the fort, the fort's own counting FORT_WEIGHT times:
--     a front passing over reads as a rise and fall. The DLL then eases
--     over game days (torchlight_dll.cpp: CLOUDS). (Stage 4D averaged a
--     5 x 5 patch, the fort's counting double: cover sat at 0.36 or more
--     all summer with no cloud over the fort's own tile, its surroundings
--     almost never clear. Easing over game days already stopped the
--     strobing, so the patch was cut to the fort and its 8 neighbours.)
--   * current_weather: a 5 x 5 grid round the fort, each cell None, Rain
--     or Snow; only its middle 3 x 3, over and beside the fort, is counted
--     (stage 4D's 9 of 25 cells falling added 0.13 with the fort dry).
-- THE COVER (Torchlight's own weighting, not DF's): stratus and fronts
-- weigh most (sheets of cloud), cumulus a little less, cirrus and fog a
-- touch, and rain or snow falling round the fort adds up to a third.
-- ==========================================

local HOUR_TICKS = 50
local RADIUS = 1        -- world tiles each way: the fort's tile and its 8 neighbours
local FORT_WEIGHT = 8   -- the fort's own tile counts as much as all 8 neighbours together
local W = { stratus = 0.25, cumulus = 0.20, front = 0.15, cirrus = 0.05, fog = 0.10, falling = 0.35 }

_G.torchlight_sky = _G.torchlight_sky or { timer = nil, cover = 0, words = '' }
local S = _G.torchlight_sky

-- One world tile's clouds as a cover, 0 to 1, without the rain and snow.
local function clouds_cover(c)
    return W.stratus * c.stratus + W.cumulus * c.cumulus + W.front * c.front
        + (c.cirrus and W.cirrus or 0) + W.fog * c.fog
end

-- The clouds round the fort: the weighted mean cover, and the fort's own
-- tile's clouds (for the words).
local function clouds_round_fort()
    local world = df.global.world
    local data = world.world_data
    local fx, fy = world.map.region_x // 16, world.map.region_y // 16
    local sum, weight, own = 0, 0, nil
    for dx = -RADIUS, RADIUS do
        for dy = -RADIUS, RADIUS do
            local x, y = fx + dx, fy + dy
            if x >= 0 and y >= 0 and x < data.world_width and y < data.world_height then
                local c = data.region_map[x]:_displace(y).clouds
                local w = (dx == 0 and dy == 0) and FORT_WEIGHT or 1
                sum = sum + w * math.min(1, clouds_cover(c))
                weight = weight + w
                if dx == 0 and dy == 0 then own = c end
            end
        end
    end
    return weight > 0 and sum / weight or 0, own
end

local function falling_cells()
    local cells = 0
    local grid = df.global.current_weather
    for x = 1, 3 do
        for y = 1, 3 do
            local w = grid[x][y]
            if w == df.weather_type.Rain or w == df.weather_type.Snow then cells = cells + 1 end
        end
    end
    return cells
end

-- The cover now, 0 to 1, and what it was made of (for `torchlight time`).
function read_cover()
    local mean, c = clouds_round_fort()
    local falling = falling_cells()
    local cover = math.max(0, math.min(1, mean + W.falling * falling / 9))
    local words = string.format('over the fort stratus %d, cumulus %d, front %d, cirrus %s, fog %d;'
        .. ' %.2f with its neighbours; %d of 9 weather cells round it falling',
        c.stratus, c.cumulus, c.front, c.cirrus and 'yes' or 'no', c.fog, mean, falling)
    return cover, words
end

-- Reads and sends the cover; on error the last cover stands.
local function update(send)
    local ok, cover, words = pcall(read_cover)
    if not ok then return end
    S.cover, S.words = cover, words
    send(math.floor(cover * 1000 + 0.5))
end

-- At map load: the cover now, then once an in-game hour. send(milli)
-- hands it to the DLL (native.set_cover).
function start(send)
    stop()
    update(send)
    local function tick()
        update(send)
        S.timer = dfhack.timeout(HOUR_TICKS, 'ticks', tick)
    end
    S.timer = dfhack.timeout(HOUR_TICKS, 'ticks', tick)
end

function stop()
    if S.timer then dfhack.timeout_active(S.timer, nil) end
    S.timer = nil
end

function last()
    return S.cover, S.words
end
