--@ module = true
-- internal/torchlight/worn.lua
-- ==========================================
-- TORCHLIGHT: WORN LANTERNS ON CREATURE SPRITES
-- ==========================================
-- A unit wearing a lantern shows it on its right hip, with glass in the
-- lantern's colour, on every creature with layered graphics that can wear
-- pants (dwarves, humans, elves, kobolds, goblins, modded races).
--
-- WHY AT RUNTIME: DF keeps one CREATURE_GRAPHICS per creature (the last
-- mod's wins whole), so a raw file could only add a layer by replacing a
-- creature's whole graphics. The layers are in memory (df-structures:
-- creature_raw.graphics.graphics_layer_set[].graphics_layer[],
-- creature_graphics_layerst), so they are added here at map load, the
-- way Topples' Layered Graphics Merge does it. Nothing is saved: raws and
-- graphics are not in the save, and this runs again at every load.
--
-- WHAT WAS MEASURED (torchlight-worn-test.lua, 2026-12-18, goblins):
--   * A layer added at runtime, drawn with a texture made at runtime
--     (dfhack.textures.createTileset), shows once units are told to
--     rebuild (unit.flags4.any_texture_must_be_refreshed).
--   * It must go LAST in the set: inserted among the pants layers it was
--     drawn under the robes (ARMOR layers come later).
--   * It must be in NO layer group (layer_group -1, as vanilla's corpse
--     sets use) or in a group of its own: within a group DF draws only the
--     first matching layer, and the last group is the left hand, so
--     anything held there hid it.
--   * The item condition copies check_caste and check_bp from the set's
--     own pants layer. check_caste is not a caste list whatever its name:
--     the pants layers carry {0,1}, and an empty one hid every lantern.
--   * Right hip, not left (the main hand covers the left): offset -9,0
--     from the art below, which sits at x 20 as measured on vanilla's
--     dwarf body (torso x 11..21, y 12..23).
--
-- WHICH SETS: role DEFAULT, profession NONE (adults), not portraits.
-- Children and babies don't carry lights (equip.lua; playing_goblins
-- gives them no uniform either) and their bodies are smaller; corpses
-- don't wear lanterns.
--
-- BODY SIZES (2026-12-18): one creature can draw more than one body. The
-- playing_goblins ogres draw a large body from a body size up and the
-- regular one below it, each with its own pants layers, and the hip sits
-- elsewhere on each. DF picks the body by the unit's size_cur (measured
-- 2026-12-18: a blind cave ogre at size_cur 553444, size_base 536938,
-- drew the 550000 body), and size_cur moves with the unit, so an ogre
-- near the line can change body between looks (the likely reason the
-- blind cave ogres seemed to need a new offset each time). `torchlight worn who`
-- shows each wearer's sizes and band. The
-- layers hold 450000 (ogre) and 550000 (blind cave ogre), not the
-- 4500000 and 5500000 written in playing_goblins' raws: key offsets by
-- the number the status line shows. So the lantern gets one band per
-- body_size_min among the set's pants layers, each placed by its own
-- offset. A unit big enough for a large band also meets the regular
-- band's minimum (0), so in such a set the bands share a layer group of
-- their own, largest first: DF draws only the first match in a group, so
-- each unit gets one lantern. Measured in play: DF takes a group number
-- no layer of the set used before (one past the highest); large and
-- regular ogres each showed one lantern, placed apart. A set with one
-- band stays in no group, as measured.
--
-- ONE LAYER PER COLOUR: each layer requires PANTS of the lantern
-- subtypes of one colour (tint.lua's def_colour); the plain lantern and
-- unassigned slots share the warm one, its glass shaded from the plain
-- lantern's light (white glass was hard to see on a sprite, 2026-12-18).
-- Sprites are made at load from the art below, the glass shaded from the
-- descriptor colour, all in one texture in the reserved range. If the
-- game ever reassigns a texpos, the poll notices and repoints the layers.
--
-- PLACEMENT FOR OTHER MODS: OFFSETS below holds per-creature pixel
-- offsets ('ID' for the regular body, 'ID@<size>' for a band, BODY SIZES). Another mod can set its own without touching anyone's
-- graphics, from its own script before or after Torchlight starts:
--   _G.torchlight_worn_offsets = _G.torchlight_worn_offsets or {}
--   _G.torchlight_worn_offsets.MY_CREATURE = { x = -9, y = 2 }
--   _G.torchlight_worn_offsets['MY_CREATURE@4000000'] = { x = -9, y = -4 }
--   reqscript('internal/torchlight/worn').rebuild()   -- if Torchlight is already up
-- `torchlight worn offset <CREATURE> <x> <y> [<size>]` tries one live (this
-- session only); the worn lanterns status line lists each creature's bands.
-- ==========================================

local TOKEN = 'TORCHLIGHT_WORN_LANTERN'     -- layer token prefix (+ _<colour index> or _PLAIN)
local LANTERN_PREFIX = 'ITEM_PANTS_TORCHLIGHT_LANTERN'
local POLL_TICKS = 300                      -- between checks for new colours or a moved texpos

-- Pixel offset of the art below, by creature id: 'ID' places the regular
-- body, 'ID@<size>' the body drawn from that body size up (BODY SIZES);
-- a band with no entry of its own takes the creature's, then DEFAULT.
-- Measured in play, 2026-12-18 (human, elf, kobold, dwarf fine at
-- DEFAULT).
local OFFSETS = {
    DEFAULT = { x = -9, y = 0 },
    GOBLIN = { x = -9, y = 0 },
    TROLL = { x = -10, y = -2 },                           -- clear of a tool held across both hands
    OGRE = { x = -5, y = -2 },                             -- regular body
    ['OGRE@450000'] = { x = -9, y = -5 },                  -- large body (playing_goblins)
    BLIND_CAVE_OGRE = { x = -9, y = -6 },                  -- regular body
    ['BLIND_CAVE_OGRE@550000'] = { x = -9, y = -7 },       -- large body (playing_goblins), the biggest
}

_G.torchlight_worn = _G.torchlight_worn or {}
local S = _G.torchlight_worn

local LOG_FILE = 'torchlight.log'
local function log(typ, msg)
    local f = io.open(LOG_FILE, 'a')
    if not f then return end
    f:write(string.format('[%s] TORCHLIGHT WORN %s | %s\n', os.date('%Y-%m-%d %H:%M:%S'), typ, msg))
    f:close()
end

-- ==========================================
-- THE ART (32 x 32 cell, lantern at the hip)
-- ==========================================
-- r ring, F frame (fixed grey), W/G/g glass from core to rim.
local ART = {
    '.r.',
    'FFF',
    'gGg',
    'GWG',
    'gGg',
    'FFF',
}
local ART_X, ART_Y = 20, 19
local FRAME = { r = { 120, 120, 128 }, F = { 96, 98, 106 } }
-- Glass shades from a descriptor colour, as tools' coloured lantern sheet does:
-- core mixed toward white, rim a little darker.
local function glass_for(rgb)
    local function mix(m, dark)
        return { math.floor((rgb[1] + (255 - rgb[1]) * m) * dark + 0.5),
                 math.floor((rgb[2] + (255 - rgb[2]) * m) * dark + 0.5),
                 math.floor((rgb[3] + (255 - rgb[3]) * m) * dark + 0.5) }
    end
    return { W = mix(0.55, 1.0), G = mix(0.25, 1.0), g = mix(0.0, 0.85) }
end

-- The plain lantern's glass: shaded from the hue of its light, so it reads
-- as a lit lantern on the sprite. LANTERN in settings.lua is { 1.0, 0.80, 0.48 }
-- (the strength setting only dims it); keep the two in step.
local PLAIN_GLASS = glass_for({ 255, 204, 122 })

-- (texture pixels are packed abgr, as measured in RM's tint work)
local function abgr(c) return (255 << 24) | (c[3] << 16) | (c[2] << 8) | c[1] end

-- ==========================================
-- WHICH LANTERNS GO ON WHICH LAYER
-- ==========================================
-- Returns a list of groups { key, glass, subtypes = {...} }, the neutral
-- group first, then one per descriptor colour in index order.
local function colour_groups()
    local def_colour = _G.torchlight_tint and _G.torchlight_tint.def_colour or {}
    local colors = df.global.world.raws.descriptors.colors
    local plain = { key = 'PLAIN', glass = PLAIN_GLASS, subtypes = {} }
    local by = {}
    for _, d in ipairs(df.global.world.raws.itemdefs.pants) do
        if d.id:sub(1, #LANTERN_PREFIX) == LANTERN_PREFIX then
            local ci = def_colour[d.subtype]
            local color = ci and colors[ci]
            if color then
                local g = by[ci]
                if not g then
                    local o = color.orig_rgb
                    g = { key = tostring(ci), ci = ci, glass = glass_for({ o[0], o[1], o[2] }), subtypes = {} }
                    by[ci] = g
                end
                table.insert(g.subtypes, d.subtype)
            else
                table.insert(plain.subtypes, d.subtype)
            end
        end
    end
    local groups = { plain }
    local order = {}
    for ci in pairs(by) do order[#order + 1] = ci end
    table.sort(order)
    for _, ci in ipairs(order) do groups[#groups + 1] = by[ci] end
    return groups
end

-- ==========================================
-- SPRITES
-- ==========================================
-- One texture, 16 cells a row; groups[i].handle set. Kept across loads
-- while the colour list is the same (reserved textures are never wiped,
-- so making them again each load would only pile them up).
local function make_sprites(groups)
    local keys = {}
    for i, g in ipairs(groups) do keys[i] = g.key end
    local sig = table.concat(keys, ',')
    if S.sprite_sig == sig and S.handles then
        for i, g in ipairs(groups) do g.handle = S.handles[i] end
        return
    end
    if S.handles then dfhack.textures.deleteHandle(S.handles) end
    local cols = 16
    local rows = (#groups + cols - 1) // cols
    local w, h = cols * 32, rows * 32
    local px = {}
    for i = 1, w * h do px[i] = 0 end
    for i, g in ipairs(groups) do
        local cx, cy = ((i - 1) % cols) * 32, ((i - 1) // cols) * 32
        for row, line in ipairs(ART) do
            for col = 1, #line do
                local ch = line:sub(col, col)
                local c = FRAME[ch] or g.glass[ch]
                if c then
                    px[(cy + ART_Y + row - 1) * w + (cx + ART_X + col - 1) + 1] = abgr(c)
                end
            end
        end
    end
    local handles = dfhack.textures.createTileset(px, w, h, 32, 32, true)
    S.handles, S.sprite_sig = {}, sig
    for i, g in ipairs(groups) do
        S.handles[i] = handles[i]
        g.handle = handles[i]
    end
end

-- ==========================================
-- LAYERS
-- ==========================================
-- The band's own key first ('ID@<size>'), then the creature's ('ID'); in
-- each, a live offset (the command) beats another mod's, which beats ours.
local function offset_for(creature_id, size_min)
    local mod = _G.torchlight_worn_offsets
    local keys = { creature_id }
    if size_min > 0 then table.insert(keys, 1, creature_id .. '@' .. size_min) end
    for _, k in ipairs(keys) do
        local o = (S.live_offsets and S.live_offsets[k]) or (mod and mod[k]) or OFFSETS[k]
        if o then return o end
    end
    return OFFSETS.DEFAULT
end

-- The set's bands (BODY SIZES), largest first: { min, tmpl } per distinct
-- body_size_min among its PANTS layers, tmpl the last such layer (its item
-- condition is copied).
local function pants_bands(set)
    local by = {}
    for _, L in ipairs(set.graphics_layer) do
        if #L.required_item > 0 and L.required_item[0].item_type == df.item_type.PANTS then
            by[L.body_size_min] = L
        end
    end
    local bands = {}
    for min, L in pairs(by) do bands[#bands + 1] = { min = min, tmpl = L } end
    table.sort(bands, function(a, b) return a.min > b.min end)
    return bands
end

-- A layer group of the lantern's own (BODY SIZES): one past the highest
-- group the set's layers use.
local function own_group(set)
    local g = -1
    for _, L in ipairs(set.graphics_layer) do
        if L.layer_group > g then g = L.layer_group end
    end
    return g + 1
end

-- Takes out every layer this file added to a set (from a previous load
-- in this session, or a rebuild).
local function strip(set)
    local layers = set.graphics_layer
    for i = #layers - 1, 0, -1 do
        local L = layers[i]
        if L.token:sub(1, #TOKEN) == TOKEN then
            layers:erase(i)
            L:delete()
        end
    end
end

local function new_layer(tmpl, group, off, layer_group)
    local L = df.creature_graphics_layerst:new()
    L.token = TOKEN .. '_' .. group.key
    for a = 0, 2 do for b = 0, 1 do L.texpos[a][b] = 0 end end
    L.texpos[0][0] = dfhack.textures.getTexposByHandle(group.handle)
    L.pcg_layering = tmpl.pcg_layering
    L.layer_group = layer_group
    L.haul_min_count = tmpl.haul_min_count
    L.haul_max_count = tmpl.haul_max_count
    L.body_size_min = tmpl.body_size_min
    L.use_standard_nex_body_palette_row = tmpl.use_standard_nex_body_palette_row
    L.use_standard_beast_palette_row = tmpl.use_standard_beast_palette_row
    L.offset_x, L.offset_y = off.x, off.y
    L.flags.whole = 0
    local t = tmpl.required_item[0]
    local ri = df.cgl_itemst:new()
    for _, v in ipairs(t.check_caste) do ri.check_caste:insert('#', v) end
    for _, v in ipairs(t.check_bp) do ri.check_bp:insert('#', v) end
    ri.item_type = df.item_type.PANTS
    for _, st in ipairs(group.subtypes) do ri.item_subtype:insert('#', st) end
    ri.flags.whole = 0
    ri.min_qual, ri.max_qual = t.min_qual, t.max_qual
    ri.min_dam_level, ri.max_dam_level = t.min_dam_level, t.max_dam_level
    ri.procedural_item_graphics = t.procedural_item_graphics
    L.required_item:insert('#', ri)
    return L
end

local function refresh_units()
    for _, u in ipairs(df.global.world.units.active) do
        u.flags4.any_texture_must_be_refreshed = true
    end
end

-- Builds every worn lantern layer from scratch.
function rebuild()
    local t0 = os.clock()
    local groups = colour_groups()
    make_sprites(groups)
    S.creatures, S.sets, S.layers = 0, 0, 0
    S.placed = {}
    S.bands_by = {}     -- creature id -> { band size -> offset } (who() reads it)
    S.sets_by = {}      -- creature id -> sets given lanterns (set_offset reports it)
    for _, cr in ipairs(df.global.world.raws.creatures.all) do
        local gr = cr.graphics
        if gr and #gr.graphics_layer_set > 0 then
            local placed = {}      -- band size -> offset used, for the status line
            local touched = false
            for _, set in ipairs(gr.graphics_layer_set) do
                strip(set)
                if set.role == df.creature_graphics_role.DEFAULT and set.prof == df.profession.NONE
                    and not set.flags.portrait then
                    local bands = pants_bands(set)
                    if #bands > 0 then
                        -- one band: no group (as measured); more: a group of their own
                        local lg = #bands > 1 and own_group(set) or -1
                        for _, b in ipairs(bands) do
                            local off = offset_for(cr.creature_id, b.min)
                            placed[b.min] = off
                            for _, g in ipairs(groups) do
                                if #g.subtypes > 0 then
                                    set.graphics_layer:insert('#', new_layer(b.tmpl, g, off, lg))
                                    S.layers = S.layers + 1
                                end
                            end
                        end
                        S.sets = S.sets + 1
                        S.sets_by[cr.creature_id] = (S.sets_by[cr.creature_id] or 0) + 1
                        touched = true
                    end
                end
            end
            if touched then
                S.creatures = S.creatures + 1
                -- 'OGRE -5,-2 (450000+ -9,-5)': the regular body, then each larger band
                local sizes = {}
                for min in pairs(placed) do sizes[#sizes + 1] = min end
                table.sort(sizes)
                local parts = {}
                for _, min in ipairs(sizes) do
                    local o = placed[min]
                    parts[#parts + 1] = min > 0 and string.format('%d+ %d,%d', min, o.x, o.y)
                        or string.format('%d,%d', o.x, o.y)
                end
                local text = cr.creature_id .. ' ' .. parts[1]
                if #parts > 1 then text = text .. ' (' .. table.concat(parts, ', ', 2) .. ')' end
                table.insert(S.placed, text)
                S.bands_by[cr.creature_id] = placed
            end
        end
    end
    S.gen = _G.torchlight_tint and _G.torchlight_tint.gen
    S.ms = (os.clock() - t0) * 1000
    refresh_units()
    log('INFO', string.format('%d layers on %d creatures (%d sets), %d colours; %.1f ms. %s',
        S.layers, S.creatures, S.sets, #groups, S.ms, table.concat(S.placed, ', ')))
end

-- ==========================================
-- POLL: new colours (tint rescan) or a texpos the game moved
-- ==========================================
local function texpos_moved()
    for _, h in ipairs(S.handles or {}) do
        if dfhack.textures.getTexposByHandle(h) ~= (S.texpos_seen and S.texpos_seen[h]) then return true end
    end
    return false
end

local function note_texpos()
    S.texpos_seen = {}
    for _, h in ipairs(S.handles or {}) do S.texpos_seen[h] = dfhack.textures.getTexposByHandle(h) end
end

local function poll()
    local gen = _G.torchlight_tint and _G.torchlight_tint.gen
    if gen ~= S.gen then
        log('INFO', 'rebuild: lantern colours changed')
        rebuild()
        note_texpos()
    elseif texpos_moved() then
        log('INFO', 'rebuild: the game moved a lantern sprite')
        rebuild()
        note_texpos()
    end
    S.timer = dfhack.timeout(POLL_TICKS, 'ticks', function()
        local ok, err = pcall(poll)
        if not ok then log('ERROR', tostring(err)) end
    end)
end

function start()
    stop()
    rebuild()
    note_texpos()
    S.timer = dfhack.timeout(POLL_TICKS, 'ticks', function()
        local ok, err = pcall(poll)
        if not ok then log('ERROR', tostring(err)) end
    end)
end

function stop()
    if S.timer then dfhack.timeout_active(S.timer, nil) end
    S.timer = nil
end

-- Live placement for one creature (this session only), then rebuild.
-- size: a band's body_size_min (BODY SIZES), or nil for the regular body.
-- Creature ids are upper case in the raws, so the id typed is matched as such.
-- Returns the id used and how many of its sets now carry the lantern (0: no
-- creature by that id has lantern layers, and nothing moved).
function set_offset(creature_id, x, y, size)
    creature_id = creature_id:upper()
    local key = (size and size > 0) and (creature_id .. '@' .. size) or creature_id
    S.live_offsets = S.live_offsets or {}
    S.live_offsets[key] = { x = x, y = y }
    rebuild()
    note_texpos()
    return creature_id, S.sets_by[creature_id] or 0
end

-- For `torchlight worn who`: one line per active unit wearing a lantern,
-- with its body size and the band (BODY SIZES) its size reaches, largest
-- first, as DF picks within the group. DF compares size_cur with
-- body_size_min (BODY SIZES, measured); size_base is shown beside it
-- (df-structures size_info: size_cur current_body_size_3D, size_base
-- pre_layer_body_size_3D).
function who()
    local defs = df.global.world.raws.itemdefs.pants
    local lines = {}
    for _, u in ipairs(df.global.world.units.active) do
        local wearing = false
        for _, inv in ipairs(u.inventory) do
            local it = inv.item
            if it:getType() == df.item_type.PANTS then
                local d = defs[it:getSubtype()]
                if d and d.id:sub(1, #LANTERN_PREFIX) == LANTERN_PREFIX then wearing = true end
            end
        end
        if wearing then
            local id = df.global.world.raws.creatures.all[u.race].creature_id
            local bands = S.bands_by and S.bands_by[id]
            local size = u.body.size_info.size_cur
            local band, off
            if bands then
                local mins = {}
                for min in pairs(bands) do mins[#mins + 1] = min end
                table.sort(mins, function(a, b) return a > b end)
                for _, min in ipairs(mins) do
                    if size >= min then band, off = min, bands[min]; break end
                end
            end
            lines[#lines + 1] = string.format('unit %d %s: size_cur %d, size_base %d; %s',
                u.id, id, size, u.body.size_info.size_base,
                not bands and 'no lantern layers'
                or not band and 'below every band (no lantern drawn)'
                or string.format('band %s at %d,%d', band > 0 and (band .. '+') or 'regular', off.x, off.y))
        end
    end
    return lines
end

-- For the status command: layers, creatures, sets, ms, placements.
function stats()
    return S.layers or 0, S.creatures or 0, S.sets or 0, S.ms or 0, S.placed or {}
end