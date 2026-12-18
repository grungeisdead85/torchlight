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
--
-- LAYOUT 17-20 ENGINE NOTES (verified in DF 53.17):
--   * 5 fixed slot regions in 32,768 slots (1..2048 fast dynamic, 2049..10240
--     buildings/bridges/items/constructions, 10241..18432 veins, 18433..30720
--     wild trees/shrubs/saplings, 30721..32768 wildfires), updated via
--     native.patch_lights() with integer pos_key() (zero string churn).
--   * Drawbridges: gate_flags flag is `raised` (not opened/closed). Raised
--     bridges keep occupancy.building == 2 on empty river tiles and set 6
--     (tile_building_occ.Impassable) only on the raised wall edge; retracted
--     bridges have zero Impassable tiles. S.glow_bridges watches `raised`
--     every 10 ticks for instant updates.
--   * Containers: gated on it.flags.container (bit 6, verified in 0x1413E9A20)
--     instead of #general_refs > 0.
--   * Veins & wild plants: vein_blocks() pre-extracts glowing tile coords once
--     skipping zero bitmask rows; sweeps time-slice via limit (0 = sync;
--     never nil because Lua `sync and nil or SLICE` falls through to SLICE).
-- ==========================================

local SCAN_TICKS = 10
local KIND_TORCH, KIND_FIRE, KIND_CAMPFIRE, KIND_HELD_TORCH, KIND_LANTERN, KIND_LAMPPOST = 1, 2, 3, 4, 5, 6
local KIND_PLANT_TREE, KIND_PLANT_SHRUB, KIND_PLANT_SAPLING, KIND_PLANT_WORKSHOP, KIND_PLANT_FURNITURE,
      KIND_PLANT_WALL, KIND_PLANT_FLOOR, KIND_PLANT_ITEM, KIND_PLANT_CONTAINER, KIND_PLANT_CARRIED =
      16, 17, 18, 19, 20, 21, 22, 23, 24, 25
local KIND_METAL_VEIN, KIND_METAL_WORKSHOP, KIND_METAL_FURNITURE, KIND_METAL_WALL,
      KIND_METAL_FLOOR, KIND_METAL_ITEM, KIND_METAL_CONTAINER, KIND_METAL_CARRIED =
      26, 27, 28, 29, 30, 31, 32, 33
local INORGANIC_MAT = df.builtin_mats.INORGANIC or 0
local PLANT_1 = df.builtin_mats.PLANT_1
local PLANT_LAST = df.builtin_mats.PLANT_200 or (PLANT_1 + 199)
local VEIN_MAX = 8192

local native = reqscript('internal/torchlight/native')

local settings = reqscript('internal/torchlight/settings')

local GLOW_WORDS = { 'glow', 'lumin' }   -- found in a PREFSTRING (lower case), the plant glows
local GLOW_EXTRA = {                     -- plant raw IDs that glow whatever their prefstrings say
    DCCF_FIREHEART = true,               -- emberheart: "comforting warmth", wood at a fixed warm temperature
    DCCF_MUSHROOM_MAGMA = true,          -- magma cap: "inner warmth"; "faintly glowing" in its raw comment
    FUNGIWOOD = true,                    -- vanilla glow
    NETHER_CAP = true,                   -- vanilla glow
    SPORE_TREE = true,                   -- vanilla glow
}
local GLOW_MAX = 12288                   -- glowing wild plant tiles sent, at most
local PLANT_SCAN_TICKS = 3600            -- ticks between wild plant sweeps (time-sliced)
local PLANT_SLICE = 400                  -- plants checked per 10-tick step during a sweep
local VEIN_SCAN_TICKS = 600              -- ticks between vein sweeps (time-sliced)
local VEIN_SLICE = 80                    -- vein blocks checked per 10-tick step during a sweep
local BLOCK_SLICE = 250                  -- map blocks read per 10-tick step while finding veins (vein_blocks):
                                         -- the whole map read at once took 897 ms (measured 2026-12-17)
local MAT_SCAN_TICKS = 300               -- ticks between building, bridge, item and construction scans
local CARRIED_INV_TICKS = 100            -- ticks between full unit-inventory scans (positions still update every 10 ticks)
local MAX_LIST = 32768                   -- the DLL's light list (5 fixed slot regions)

-- DF's default 16 colours (data/init/colors.txt), index fg + 8 * bright.
local PALETTE = {
    [0] = { 0, 0, 0 }, { 0, 0, 128 }, { 0, 128, 0 }, { 0, 128, 128 },
    { 128, 0, 0 }, { 128, 0, 128 }, { 128, 128, 0 }, { 192, 192, 192 },
    { 128, 128, 128 }, { 0, 0, 255 }, { 0, 255, 0 }, { 0, 255, 255 },
    { 255, 0, 0 }, { 255, 0, 255 }, { 255, 255, 0 }, { 255, 255, 255 },
}

_G.torchlight_lights = _G.torchlight_lights or { timer = nil, key = '', count = 0, source = '-' }
local S = _G.torchlight_lights

-- A failed scan is written to torchlight.log, each distinct message once a
-- session (the fast scan runs every 10 ticks and would flood the log).
local function log_error(where, err)
    local msg = where .. ': ' .. tostring(err)
    S.logged = S.logged or {}
    if S.logged[msg] then return end
    S.logged[msg] = true
    local f = io.open('torchlight.log', 'a')
    if not f then return end
    f:write(string.format('[%s] TORCHLIGHT LIGHTS ERROR | %s\n', os.date('%Y-%m-%d %H:%M:%S'), msg))
    f:close()
end

-- The torch stand's and campfire's workshop ids, and the lantern post's
-- tool subtype (ITEM_TOOL_TORCHLIGHT_LANTERN_POST: display furniture that
-- a lantern is hung on, 2026-12-18; it replaced the lamp post workshop).
local function building_def_ids()
    local stand, camp, post = nil, nil, nil
    for _, d in ipairs(df.global.world.raws.buildings.workshops) do
        if d.code == 'TORCHLIGHT_STAND' then stand = d.id
        elseif d.code == 'TORCHLIGHT_CAMPFIRE' then camp = d.id end
    end
    for _, d in ipairs(df.global.world.raws.itemdefs.tools) do
        if d.id == 'ITEM_TOOL_TORCHLIGHT_LANTERN_POST' then post = d.subtype; break end
    end
    return stand, camp, post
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
local function pack_kind(kind, hue)
    local rgb = (math.floor(hue[1] * 255 + 0.5) << 16) | (math.floor(hue[2] * 255 + 0.5) << 8)
        | math.floor(hue[3] * 255 + 0.5)
    return kind | (rgb << 8)
end

local function pos_key(x, y, z)
    return ((z & 0xFFF) << 24) | ((x & 0xFFF) << 12) | (y & 0xFFF)
end

-- Incremental wild-plant sweep (limit == nil finishes synchronously in one call).
local function step_plants(limit)
    local raws = glowing_raws()
    if not next(raws) then
        S.glow_found = 0
        S.plant_sweep = nil
        return true, {}
    end
    local all = df.global.world.plants.all
    local n = #all
    local sw = S.plant_sweep
    if not sw then
        sw = { i = 0, groups = {}, total = 0 }
        S.plant_sweep = sw
    end
    local stop_at = (limit and limit > 0) and math.min(n - 1, sw.i + limit - 1) or (n - 1)
    local mat_tree, mat_mush = df.tiletype_material.TREE, df.tiletype_material.MUSHROOM
    local wall_basic = df.tiletype_shape_basic.Wall
    for idx = sw.i, stop_at do
        local p = all[idx]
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
                local kind = tree and KIND_PLANT_TREE or (shrub and KIND_PLANT_SHRUB or KIND_PLANT_SAPLING)
                local at = p.pos
                if hue then
                    local packed = pack_kind(kind, hue)
                    local found = {}
                    found[#found + 1] = { at.x, at.y, at.z, packed, kind }
                    if tree then
                        local z, last = at.z + 1, at.z + math.max(1, p.tree_info.body_height) - 1
                        local top = at.z
                        while z <= last do
                            local tt = dfhack.maps.getTileType(at.x, at.y, z)
                            local m = tt and df.tiletype.attrs[tt].material
                            if m ~= mat_tree and m ~= mat_mush then break end
                            found[#found + 1] = { at.x, at.y, z, packed, kind }
                            top, z = z, z + 1
                        end
                        local tt = dfhack.maps.getTileType(at.x, at.y, top + 1)
                        local shape = tt and df.tiletype.attrs[tt].shape
                        if shape and df.tiletype_shape.attrs[shape].basic_shape ~= wall_basic then
                            found[#found + 1] = { at.x, at.y, top + 1, packed, kind }
                        end
                    end
                    sw.groups[#sw.groups + 1] = found
                    sw.total = sw.total + #found
                end
            end
        end
    end
    sw.i = stop_at + 1
    if sw.i < n then return false end
    local groups, total = sw.groups, sw.total
    S.plant_sweep = nil
    S.glow_found = total
    local step = total <= GLOW_MAX and 1 or total / GLOW_MAX
    local out, next_pick = {}, 1
    for i, g in ipairs(groups) do
        if i >= next_pick then
            if #out + #g > GLOW_MAX then break end
            for _, t in ipairs(g) do out[#out + 1] = t end
            next_pick = next_pick + step
        end
    end
    return true, out
end

-- Glowing inorganics (metals): ADAMANTINE and RAW_ADAMANTINE in raw cyan, any MITHRIL* raw in white.
local function glowing_metals()
    if S.glow_metals then return S.glow_metals end
    local out = {}
    pcall(function()
        local list = df.global.world.raws.inorganics.all
        for i, raw in ipairs(list) do
            local id = raw.id
            if id == 'ADAMANTINE' or id == 'RAW_ADAMANTINE' then
                local hue = hue_of(raw.material.tile_color) or { 0, 1, 1 }
                out[i] = { hue = hue, id = id }
            elseif id and id:upper():find('MITHRIL', 1, true) then
                out[i] = { hue = { 1, 1, 1 }, id = id }
            end
        end
    end)
    S.glow_metals = out
    return out
end

-- The carried torch's subtype (ITEM_SHIELD), and the lantern family's
-- subtypes (ITEM_PANTS) as a set: the plain lantern and every coloured one
-- (ITEM_PANTS_TORCHLIGHT_LANTERN_<colour>, _SLOT_nn; tint.lua), or nil if
-- the raws have none.
local LANTERN_PREFIX = 'ITEM_PANTS_TORCHLIGHT_LANTERN'
local function light_item_defs()
    if S.item_defs_checked then return S.torch_sub, S.lantern_subs end
    S.item_defs_checked = true
    for _, d in ipairs(df.global.world.raws.itemdefs.shields) do
        if d.id == 'ITEM_SHIELD_TORCHLIGHT_TORCH' then S.torch_sub = d.subtype; break end
    end
    for _, d in ipairs(df.global.world.raws.itemdefs.pants) do
        if d.id:sub(1, #LANTERN_PREFIX) == LANTERN_PREFIX then
            S.lantern_subs = S.lantern_subs or {}
            S.lantern_subs[d.subtype] = true
        end
    end
    return S.torch_sub, S.lantern_subs
end

-- ==========================================
-- COLOURED LANTERNS (tint.lua makes them)
-- ==========================================
-- A coloured lantern is its own item (ITEM_PANTS_TORCHLIGHT_LANTERN_<id>):
-- tint.lua publishes which descriptor colour each one's subtype stands
-- for (def_colour). A lantern glazed with a dye (the first build, before
-- the coloured items) still shines in the dye's colour: the glaze is an
-- improvement made of the dye's own material, whose powder dye colour is
-- a descriptor colour. Either way the colour (orig_rgb, 0 to 255) is sent
-- as the light's hue, brightest channel 255, in the kind's upper 24 bits;
-- the DLL keeps the lantern's own brightness. A black one has no hue and
-- gives the lantern's normal light. Hues are cached by colour and material.

-- tint.lua's generation moves when runtime dyes were injected again
-- (an RM data cycle): material indices may have moved, so the cached
-- colours are dropped.
local function check_dye_gen()
    local gen = _G.torchlight_tint and _G.torchlight_tint.gen
    if S.dye_gen ~= gen then
        S.dye_gen = gen
        S.dye_hues = nil
    end
end

-- A descriptor colour's hue, or nil (black, or no such colour).
local function colour_hue(ci)
    local color = ci and ci >= 0 and df.global.world.raws.descriptors.colors[ci] or nil
    if not color then return nil end
    local r, g, b = color.orig_rgb[0], color.orig_rgb[1], color.orig_rgb[2]
    local top = math.max(r, g, b)
    if top <= 0 then return nil end
    return { r / top, g / top, b / top }
end

local function dye_hue(mt, mi)
    check_dye_gen()
    local key = mt * 1000000 + mi
    local cache = S.dye_hues
    if not cache then cache = {}; S.dye_hues = cache end
    local hit = cache[key]
    if hit ~= nil then return hit or nil end
    local info = dfhack.matinfo.decode(mt, mi)
    local hue = colour_hue(info and info.material.powder_dye or -1) or false
    cache[key] = hue
    return hue or nil
end

-- The light kind for one lantern item: KIND (plain) or KIND with its
-- colour's hue (the item's own colour first, else a dye glaze).
local function lantern_kind(it, kind)
    local def_colour = _G.torchlight_tint and _G.torchlight_tint.def_colour
    local ci = def_colour and def_colour[it:getSubtype()]
    if ci then
        local hue = colour_hue(ci)
        return hue and pack_kind(kind, hue) or kind
    end
    for _, imp in ipairs(it.improvements) do
        local hue = dye_hue(imp.mat_type, imp.mat_index)
        if hue then return pack_kind(kind, hue) end
    end
    return kind
end

-- LANTERN POSTS: display furniture built from a lantern post tool. The
-- player hangs a lantern on it with DF's own "add item to display", and
-- swaps or removes it the same way; DF draws the hung lantern over the
-- post's hook. Returns the light kind (KIND_LAMPPOST, with the lantern's
-- colour) when a built lantern post holds a lantern, else nil. Read every
-- scan (there are few display buildings, and nothing here walks the map).
-- WHAT COUNTS AS HUNG (in play 2026-12-18): displayed_items is the list
-- the player picked, and changes the moment a box is ticked, before
-- anyone hauls anything: going by it, the post lit before the lantern
-- arrived, and changed colour while the old lantern still hung there.
-- So the light follows the lanterns physically in the building
-- (contained_items), as the sprite does. If two are there mid-swap, the
-- one still on the display list wins.
local function lantern_post_kind(b, post_sub)
    if b:getBuildStage() < b:getMaxBuildStage() then return nil end
    local _, lantern_subs = light_item_defs()
    local is_post, hung, listed = false, nil, nil
    for _, ref in ipairs(b.contained_items) do
        local it = ref.item
        local t, st = it:getType(), it:getSubtype()
        if t == df.item_type.TOOL and st == post_sub then
            is_post = true
        elseif lantern_subs and t == df.item_type.PANTS and lantern_subs[st] then
            hung = hung or it
            if not listed then
                for _, id in ipairs(b.displayed_items) do
                    if id == it.id then listed = it; break end
                end
            end
        end
    end
    local it = listed or hung
    if not is_post or not it then return nil end
    return lantern_kind(it, KIND_LAMPPOST)
end

local function plant_hue(mt, mi)
    if not mt or not mi or mt < PLANT_1 or mt > PLANT_LAST then return nil end
    local g = glowing_raws()[mi]
    return g and (g.tree or g.shrub) or nil
end

local function metal_hue(mt, mi)
    if mt ~= INORGANIC_MAT or not mi or mi < 0 then return nil end
    local m = glowing_metals()[mi]
    return m and m.hue or nil
end

local function enabled_pair(s, key)
    return (s[key .. '_radius'] or 0) > 0 and (s[key .. '_strength'] or 0) > 0
end

-- Rebuilds the compact list of units carrying lights or glowing gear (every CARRIED_INV_TICKS).
local function rebuild_lit_units(do_lantern, do_htorch, do_metal, do_plant)
    local torch_sub, lantern_subs = light_item_defs()
    local r_haul = df.inv_item_role_type.Hauled
    local t_shield, t_pants = df.item_type.SHIELD, df.item_type.PANTS
    local list = {}
    for _, u in ipairs(df.global.world.units.active) do
        local inv_list = u.inventory
        if #inv_list > 0 and not u.flags1.inactive and not u.flags2.killed then
            local has_lantern, has_torch, lkind = false, false, nil
            local phue, mhue = nil, nil
            for _, inv in ipairs(inv_list) do
                local it = inv.item
                if inv.mode ~= r_haul then
                    local it_t = it:getType()
                    if do_lantern and lantern_subs and it_t == t_pants and lantern_subs[it:getSubtype()] then
                        if not has_lantern then lkind = lantern_kind(it, KIND_LANTERN) end
                        has_lantern = true
                    elseif do_htorch and torch_sub and it_t == t_shield and it:getSubtype() == torch_sub then
                        -- lit only in a grasping part; strapped to the back it is out
                        -- (equip.lua, THE SWAP)
                        local parts = u.body.body_plan.body_parts
                        local bp = inv.body_part_id
                        if bp >= 0 and bp < #parts and parts[bp].flags.GRASP then has_torch = true end
                    end
                end
                local mt, mi = it:getMaterial(), it:getMaterialIndex()
                if do_metal and not mhue then mhue = metal_hue(mt, mi) end
                if do_plant and not phue then phue = plant_hue(mt, mi) end
                if (do_metal and not mhue or do_plant and not phue) and it.flags.container then
                    for _, sub in ipairs(dfhack.items.getContainedItems(it)) do
                        local smt, smi = sub:getMaterial(), sub:getMaterialIndex()
                        if do_metal and not mhue then mhue = metal_hue(smt, smi) end
                        if do_plant and not phue then phue = plant_hue(smt, smi) end
                        if (not do_metal or mhue) and (not do_plant or phue) then break end
                    end
                end
            end
            if has_lantern or has_torch or mhue or phue then
                list[#list + 1] = {
                    uid = u.id,
                    lantern = has_lantern,
                    lkind = lkind,
                    torch = has_torch,
                    mkind = mhue and pack_kind(KIND_METAL_CARRIED, mhue) or nil,
                    pkind = phue and pack_kind(KIND_PLANT_CARRIED, phue) or nil,
                }
            end
        end
    end
    S.lit_units = list
    S.carried_inv_ticks = CARRIED_INV_TICKS
end

-- Unit-carried lights: positions updated every 10 ticks from the cached lit-unit list.
local function scan_carried()
    local s = settings.get()
    local do_lantern = enabled_pair(s, 'lantern')
    local do_htorch = enabled_pair(s, 'held_torch')
    local do_metal = enabled_pair(s, 'metal_carried')
    local do_plant = enabled_pair(s, 'plant_carried')
    if not (do_lantern or do_htorch or do_metal or do_plant) then
        return {}, { plant = 0, metal = 0, torch = 0, lantern = 0 }
    end
    if not S.lit_units or (S.carried_inv_ticks or 0) <= 0 then
        rebuild_lit_units(do_lantern, do_htorch, do_metal, do_plant)
    end
    S.carried_inv_ticks = (S.carried_inv_ticks or CARRIED_INV_TICKS) - SCAN_TICKS
    local out, seen_flame, seen_plant, seen_metal = {}, {}, {}, {}
    local counts = { plant = 0, metal = 0, torch = 0, lantern = 0 }
    for _, e in ipairs(S.lit_units or {}) do
        local u = df.unit.find(e.uid)
        if u and not u.flags1.inactive and not u.flags2.killed then
            local p = u.pos
            if p.x >= 0 then
                local pk = pos_key(p.x, p.y, p.z)
                local awake = not u.flags1.caged and (u.counters.unconscious or 0) <= 0
                if awake and e.lantern and do_lantern and not seen_flame[pk] then
                    seen_flame[pk] = true
                    out[#out + 1] = { p.x, p.y, p.z, e.lkind or KIND_LANTERN }
                    counts.lantern = counts.lantern + 1
                elseif awake and e.torch and do_htorch and not seen_flame[pk] then
                    seen_flame[pk] = true
                    out[#out + 1] = { p.x, p.y, p.z, KIND_HELD_TORCH }
                    counts.torch = counts.torch + 1
                end
                if e.mkind and do_metal and not seen_metal[pk] then
                    seen_metal[pk] = true
                    out[#out + 1] = { p.x, p.y, p.z, e.mkind }
                    counts.metal = counts.metal + 1
                end
                if e.pkind and do_plant and not seen_plant[pk] then
                    seen_plant[pk] = true
                    out[#out + 1] = { p.x, p.y, p.z, e.pkind }
                    counts.plant = counts.plant + 1
                end
            end
        end
    end
    return out, counts
end

local function feature_hue(fi, mraws)
    if not fi then return nil end
    local ok, mt, mi = pcall(function() return fi.mat_type, fi.mat_index end)
    if not ok or mt == nil or mi == nil then
        ok, mt, mi = pcall(function()
            local f = fi:getFeature()
            return f.main_material, f.sub_material
        end)
    end
    if not ok or mt == nil or mi == nil then
        ok, mt, mi = pcall(function()
            local pmt, pmi = df.new('int16_t'), df.new('int32_t')
            fi:getMaterial(pmt, pmi)
            local rmt, rmi = pmt.value, pmi.value
            df.delete(pmt); df.delete(pmi)
            return rmt, rmi
        end)
    end
    if ok and mt == INORGANIC_MAT and mi then
        local m = mraws[mi]
        return m and m.hue or nil
    end
    return nil
end

-- Pre-extracts the exact glowing vein/spire tile coordinates inside each candidate
-- map block once per map load (skipping empty bitmask rows), so rescans never walk
-- all 256 tiles of every block.
-- (2026-12-17) Read BLOCK_SLICE map blocks a call, picking up where the last
-- call stopped (S.vein_extract), so the map-wide read is spread over ticks
-- instead of freezing the game at load: returns the list once every block
-- has been read, nil until then. The result depends only on the raws and
-- the map, so it is kept for the whole load (refresh() no longer drops it).
local function vein_blocks(mraws)
    if S.vein_blocks then return S.vein_blocks end
    local ex = S.vein_extract
    if not ex then
        ex = { i = 0, list = {}, lf_cache = {}, gf_cache = {} }
        S.vein_extract = ex
    end
    local list, lf_cache, gf_cache = ex.list, ex.lf_cache, ex.gf_cache
    local rx0, ry0 = df.global.world.map.region_x, df.global.world.map.region_y
    local mat_feat = df.tiletype_material.FEATURE
    local mat_min = df.tiletype_material.MINERAL
    local shape_empty = df.tiletype_shape.EMPTY
    local blocks = df.global.world.map.map_blocks
    local last = math.min(#blocks - 1, ex.i + BLOCK_SLICE - 1)
    pcall(function()
        for bi = ex.i, last do
            local blk = blocks[bi]
            local mp = blk.map_pos
            local local_hue, global_hue, min_evs = nil, nil, nil
            local lf = blk.local_feature
            if lf >= 0 then
                local wx, wy = (rx0 + (mp.x // 48)) // 16, (ry0 + (mp.y // 48)) // 16
                local k = wx .. ',' .. wy .. ',' .. lf
                local h = lf_cache[k]
                if h == nil then
                    local okf, fi = pcall(dfhack.maps.getLocalInitFeature, { x = wx, y = wy }, lf)
                    h = (okf and fi and feature_hue(fi, mraws)) or false
                    lf_cache[k] = h
                end
                if h then local_hue = h end
            end
            local gf = blk.global_feature
            if gf >= 0 then
                local h = gf_cache[gf]
                if h == nil then
                    local okf, fi = pcall(dfhack.maps.getGlobalInitFeature, gf)
                    h = (okf and fi and feature_hue(fi, mraws)) or false
                    gf_cache[gf] = h
                end
                if h then global_hue = h end
            end
            for _, ev in ipairs(blk.block_events) do
                if df.block_square_event_mineralst:is_instance(ev) then
                    local m = mraws[ev.inorganic_mat]
                    if m then
                        min_evs = min_evs or {}
                        min_evs[#min_evs + 1] = { bm = ev.tile_bitmask, bits = ev.tile_bitmask.bits, packed = pack_kind(KIND_METAL_VEIN, m.hue) }
                    end
                end
            end
            if local_hue or global_hue or min_evs then
                local lp = local_hue and pack_kind(KIND_METAL_VEIN, local_hue) or nil
                local gp = global_hue and pack_kind(KIND_METAL_VEIN, global_hue) or nil
                local des_grid, tt_grid = blk.designation, blk.tiletype
                local tiles = {}
                if lp or gp then
                    for lx = 0, 15 do
                        local dcol, tcol = des_grid[lx], tt_grid[lx]
                        for ly = 0, 15 do
                            local tt = tcol[ly]
                            local attr = df.tiletype.attrs[tt]
                            if attr and attr.shape ~= shape_empty then
                                local packed = nil
                                if attr.material == mat_feat then
                                    local des = dcol[ly]
                                    if lp and des.feature_local then packed = lp
                                    elseif gp and des.feature_global then packed = gp end
                                elseif attr.material == mat_min and min_evs then
                                    for _, me in ipairs(min_evs) do
                                        if me.bits[ly] ~= 0 and dfhack.maps.getTileAssignment(me.bm, lx, ly) then
                                            packed = me.packed; break
                                        end
                                    end
                                end
                                if packed then tiles[#tiles + 1] = { lx, ly, packed } end
                            end
                        end
                    end
                else
                    for ly = 0, 15 do
                        local row_any = false
                        for _, me in ipairs(min_evs) do
                            if me.bits[ly] ~= 0 then row_any = true; break end
                        end
                        if row_any then
                            for lx = 0, 15 do
                                local packed = nil
                                for _, me in ipairs(min_evs) do
                                    if me.bits[ly] ~= 0 and dfhack.maps.getTileAssignment(me.bm, lx, ly) then
                                        packed = me.packed; break
                                    end
                                end
                                if packed then
                                    local tt = tt_grid[lx][ly]
                                    local attr = df.tiletype.attrs[tt]
                                    if attr and attr.shape ~= shape_empty and attr.material == mat_min then
                                        tiles[#tiles + 1] = { lx, ly, packed }
                                    end
                                end
                            end
                        end
                    end
                end
                if #tiles > 0 then
                    list[#list + 1] = { blk = blk, mx = mp.x, my = mp.y, mz = mp.z, tiles = tiles }
                end
            end
        end
    end)
    ex.i = last + 1
    if ex.i < #blocks then return nil end
    S.vein_blocks, S.vein_extract = list, nil
    return list
end

-- Incremental sweep over pre-extracted vein tiles (limit == nil finishes synchronously).
local function step_veins(limit)
    local mraws = glowing_metals()
    if not next(mraws) then
        S.vein_sweep = nil
        S.vein_found, S.vein_sent = 0, 0
        return true, {}
    end
    local vb = vein_blocks(mraws)
    if not vb then return false end   -- still reading the map: the sweep starts once it is done
    local n = #vb
    if n == 0 then
        S.vein_sweep = nil
        S.vein_found, S.vein_sent = 0, 0
        return true, {}
    end
    local sw = S.vein_sweep
    if not sw then
        sw = { i = 1, found = {} }
        S.vein_sweep = sw
    end
    local mat_feat = df.tiletype_material.FEATURE
    local mat_min = df.tiletype_material.MINERAL
    local shape_empty = df.tiletype_shape.EMPTY
    local wall_basic = df.tiletype_shape_basic.Wall
    local function is_wall(tt)
        local a = tt and df.tiletype.attrs[tt]
        return a ~= nil and df.tiletype_shape.attrs[a.shape].basic_shape == wall_basic
    end
    local function wall_exposed(tt_grid, mx, my, mz, lx, ly)
        for dx = -1, 1 do
            for dy = -1, 1 do
                if dx ~= 0 or dy ~= 0 then
                    local nx, ny = lx + dx, ly + dy
                    local ntt = (nx >= 0 and nx <= 15 and ny >= 0 and ny <= 15)
                        and tt_grid[nx][ny] or dfhack.maps.getTileType(mx + nx, my + ny, mz)
                    if ntt and not is_wall(ntt) then return true end
                end
            end
        end
        return false
    end
    local stop_at = (limit and limit > 0) and math.min(n, sw.i + limit - 1) or n
    local found = sw.found
    pcall(function()
        for idx = sw.i, stop_at do
            local e = vb[idx]
            local blk = e.blk
            local des_grid, tt_grid = blk.designation, blk.tiletype
            local mx, my, mz = e.mx, e.my, e.mz
            for _, t in ipairs(e.tiles) do
                local lx, ly = t[1], t[2]
                if not des_grid[lx][ly].hidden then
                    local tt = tt_grid[lx][ly]
                    local attr = df.tiletype.attrs[tt]
                    if attr and attr.shape ~= shape_empty
                        and (attr.material == mat_feat or attr.material == mat_min)
                        and (not is_wall(tt) or wall_exposed(tt_grid, mx, my, mz, lx, ly)) then
                        found[#found + 1] = { mx + lx, my + ly, mz, t[3] }
                    end
                end
            end
        end
    end)
    sw.i = stop_at + 1
    if sw.i <= n then return false end
    S.vein_sweep = nil
    local total = #found
    S.vein_found = total
    if total <= VEIN_MAX then
        S.vein_sent = total
        return true, found
    end
    local step, out, pick = total / VEIN_MAX, {}, 1
    for i = 1, total do
        if i >= pick then
            out[#out + 1] = found[i]
            if #out >= VEIN_MAX then break end
            pick = pick + step
        end
    end
    S.vein_sent = #out
    return true, out
end

-- Workshops, furniture, walls, floors, loose items, container contents and
-- revealed veins made from glowing plant or metal materials, scanned every MAT_SCAN_TICKS.
local function scan_materials(stand_id, camp_id)
    local s = settings.get()
    local p_ws, p_furn = enabled_pair(s, 'plant_workshop'), enabled_pair(s, 'plant_furniture')
    local p_wall, p_floor = enabled_pair(s, 'plant_wall'), enabled_pair(s, 'plant_floor')
    local p_item, p_cont = enabled_pair(s, 'plant_item'), enabled_pair(s, 'plant_container')
    local m_ws, m_furn = enabled_pair(s, 'metal_workshop'), enabled_pair(s, 'metal_furniture')
    local m_wall, m_floor = enabled_pair(s, 'metal_wall'), enabled_pair(s, 'metal_floor')
    local m_item, m_cont = enabled_pair(s, 'metal_item'), enabled_pair(s, 'metal_container')
    local out, seen, glow_bridges = {}, {}, {}
    local counts = {
        p_ws = 0, p_furn = 0, p_wall = 0, p_floor = 0, p_item = 0, p_cont = 0,
        m_ws = 0, m_furn = 0, m_wall = 0, m_floor = 0, m_item = 0, m_cont = 0,
    }
    local function add(x, y, z, kind, hue, tag)
        if x < 0 or #out >= 8192 then return end
        local sk = seen[kind]
        if not sk then sk = {}; seen[kind] = sk end
        local pk = pos_key(x, y, z)
        if sk[pk] then return end
        sk[pk] = true
        out[#out + 1] = { x, y, z, pack_kind(kind, hue) }
        counts[tag] = counts[tag] + 1
    end
    if p_ws or p_furn or p_wall or p_floor or p_item or p_cont
        or m_ws or m_furn or m_wall or m_floor or m_item or m_cont then
        pcall(function()
            local bt_ws, bt_fur = df.building_type.Workshop, df.building_type.Furnace
            local bt_box, bt_cab = df.building_type.Box, df.building_type.Cabinet
            local bt_bridge, bt_road = df.building_type.Bridge, df.building_type.RoadPaved
            local bt_gfloor, bt_bfloor, bt_hatch = df.building_type.GrateFloor, df.building_type.BarsFloor, df.building_type.Hatch
            local wall_basic = df.tiletype_shape_basic.Wall
            local bdir = df.building_bridgest.T_direction
            for _, b in ipairs(df.global.world.buildings.all) do
                if df.building_actual:is_instance(b) and b:getBuildStage() >= b:getMaxBuildStage() then
                    local bt = b:getType()
                    local is_light_b = bt == bt_ws
                        and ((stand_id and b.custom_type == stand_id)
                            or (camp_id and b.custom_type == camp_id))
                    if not is_light_b then
                        local is_ws = bt == bt_ws or bt == bt_fur
                        local is_bridge = bt == bt_bridge
                        local is_road = bt == bt_road
                        local is_floor_b = bt == bt_gfloor or bt == bt_bfloor or bt == bt_hatch
                        local want_p = (is_ws and p_ws) or (is_bridge and (p_floor or p_wall))
                            or ((is_road or is_floor_b) and p_floor)
                            or (not is_ws and not is_bridge and not is_road and not is_floor_b and p_furn)
                        local want_m = (is_ws and m_ws) or (is_bridge and (m_floor or m_wall))
                            or ((is_road or is_floor_b) and m_floor)
                            or (not is_ws and not is_bridge and not is_road and not is_floor_b and m_furn)
                        if want_p or want_m then
                            local phue = want_p and plant_hue(b.mat_type, b.mat_index) or nil
                            local mhue = want_m and metal_hue(b.mat_type, b.mat_index) or nil
                            if (want_p and not phue) or (want_m and not mhue) then
                                for _, ci in ipairs(b.contained_items) do
                                    if ci.use_mode == 2 then
                                        local mt, mi = ci.item:getMaterial(), ci.item:getMaterialIndex()
                                        if want_p and not phue then phue = plant_hue(mt, mi) end
                                        if want_m and not mhue then mhue = metal_hue(mt, mi) end
                                        if (not want_p or phue) and (not want_m or mhue) then break end
                                    end
                                end
                            end
                            if phue or mhue then
                                if is_bridge then
                                    local raised = false
                                    local ok_r, rv = pcall(function() return b.gate_flags.raised end)
                                    if ok_r then raised = (rv == true) end
                                    glow_bridges[#glow_bridges + 1] = { id = b.id, raised = raised }
                                    if not raised then
                                        for x = b.x1, b.x2 do
                                            for y = b.y1, b.y2 do
                                                if phue and p_floor then add(x, y, b.z, KIND_PLANT_FLOOR, phue, 'p_floor') end
                                                if mhue and m_floor then add(x, y, b.z, KIND_METAL_FLOOR, mhue, 'm_floor') end
                                            end
                                        end
                                    else
                                        local occ_imp = df.tile_building_occ.Impassable
                                        for x = b.x1, b.x2 do
                                            for y = b.y1, b.y2 do
                                                local blk = dfhack.maps.getTileBlock(x, y, b.z)
                                                local occ = blk and (blk.occupancy[x & 15][y & 15].building or 0) or 0
                                                if occ == occ_imp then
                                                    if phue and p_wall then add(x, y, b.z, KIND_PLANT_WALL, phue, 'p_wall') end
                                                    if mhue and m_wall then add(x, y, b.z, KIND_METAL_WALL, mhue, 'm_wall') end
                                                    local tt_up = dfhack.maps.getTileType(x, y, b.z + 1)
                                                    local s_up = tt_up and df.tiletype.attrs[tt_up].shape
                                                    if s_up and df.tiletype_shape.attrs[s_up].basic_shape ~= wall_basic then
                                                        if phue and p_wall then add(x, y, b.z + 1, KIND_PLANT_WALL, phue, 'p_wall') end
                                                        if mhue and m_wall then add(x, y, b.z + 1, KIND_METAL_WALL, mhue, 'm_wall') end
                                                    end
                                                end
                                            end
                                        end
                                    end
                                elseif is_road then
                                    local r = b.room
                                    local ext = r and r.extents
                                    for x = b.x1, b.x2 do
                                        for y = b.y1, b.y2 do
                                            local inside = true
                                            if ext then
                                                local rx, ry = x - r.x, y - r.y
                                                inside = rx >= 0 and ry >= 0 and rx < r.width and ry < r.height
                                                    and ext[ry * r.width + rx] > 0
                                            end
                                            if inside then
                                                if phue and p_floor then add(x, y, b.z, KIND_PLANT_FLOOR, phue, 'p_floor') end
                                                if mhue and m_floor then add(x, y, b.z, KIND_METAL_FLOOR, mhue, 'm_floor') end
                                            end
                                        end
                                    end
                                elseif is_floor_b then
                                    if phue and p_floor then add(b.centerx, b.centery, b.z, KIND_PLANT_FLOOR, phue, 'p_floor') end
                                    if mhue and m_floor then add(b.centerx, b.centery, b.z, KIND_METAL_FLOOR, mhue, 'm_floor') end
                                else
                                    local pk = is_ws and KIND_PLANT_WORKSHOP or KIND_PLANT_FURNITURE
                                    local pt = is_ws and 'p_ws' or 'p_furn'
                                    local mk = is_ws and KIND_METAL_WORKSHOP or KIND_METAL_FURNITURE
                                    local mt = is_ws and 'm_ws' or 'm_furn'
                                    local area = (b.x2 - b.x1 + 1) * (b.y2 - b.y1 + 1)
                                    if area > 1 and area <= 25 then
                                        for x = b.x1, b.x2 do
                                            for y = b.y1, b.y2 do
                                                if phue then add(x, y, b.z, pk, phue, pt) end
                                                if mhue then add(x, y, b.z, mk, mhue, mt) end
                                            end
                                        end
                                    else
                                        if phue then add(b.centerx, b.centery, b.z, pk, phue, pt) end
                                        if mhue then add(b.centerx, b.centery, b.z, mk, mhue, mt) end
                                    end
                                end
                            end
                        end
                        if p_item or p_cont or m_item or m_cont then
                            local is_box = bt == bt_box or bt == bt_cab
                            for _, ci in ipairs(b.contained_items) do
                                if ci.use_mode == 0 then
                                    local it = ci.item
                                    local p = it.pos
                                    local ix = p.x >= 0 and p.x or b.centerx
                                    local iy = p.x >= 0 and p.y or b.centery
                                    local iz = p.x >= 0 and p.z or b.z
                                    local mt, mi = it:getMaterial(), it:getMaterialIndex()
                                    local phue = (p_item or p_cont) and plant_hue(mt, mi) or nil
                                    local mhue = (m_item or m_cont) and metal_hue(mt, mi) or nil
                                    if phue then
                                        if is_box then
                                            if p_cont then add(ix, iy, iz, KIND_PLANT_CONTAINER, phue, 'p_cont') end
                                        elseif p_item then
                                            add(ix, iy, iz, KIND_PLANT_ITEM, phue, 'p_item')
                                        end
                                    end
                                    if mhue then
                                        if is_box then
                                            if m_cont then add(ix, iy, iz, KIND_METAL_CONTAINER, mhue, 'm_cont') end
                                        elseif m_item then
                                            add(ix, iy, iz, KIND_METAL_ITEM, mhue, 'm_item')
                                        end
                                    end
                                    if (p_cont or m_cont) and it.flags.container then
                                        for _, sub in ipairs(dfhack.items.getContainedItems(it)) do
                                            local smt, smi = sub:getMaterial(), sub:getMaterialIndex()
                                            if p_cont then
                                                local sph = plant_hue(smt, smi)
                                                if sph then add(ix, iy, iz, KIND_PLANT_CONTAINER, sph, 'p_cont') end
                                            end
                                            if m_cont then
                                                local smh = metal_hue(smt, smi)
                                                if smh then add(ix, iy, iz, KIND_METAL_CONTAINER, smh, 'm_cont') end
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end)
    end
    if p_item or p_cont or m_item or m_cont then
        pcall(function()
            for _, it in ipairs(df.global.world.items.other.IN_PLAY) do
                local mt, mi = it:getMaterial(), it:getMaterialIndex()
                local phue = (p_item or p_cont) and plant_hue(mt, mi) or nil
                local mhue = (m_item or m_cont) and metal_hue(mt, mi) or nil
                if phue or mhue then
                    local fl = it.flags
                    if not fl.in_building and not fl.construction and not fl.garbage_collect then
                        if fl.on_ground then
                            local p = it.pos
                            if phue and p_item then add(p.x, p.y, p.z, KIND_PLANT_ITEM, phue, 'p_item') end
                            if mhue and m_item then add(p.x, p.y, p.z, KIND_METAL_ITEM, mhue, 'm_item') end
                        elseif fl.in_inventory and (p_cont or m_cont) then
                            local top, in_cont = it, false
                            for _ = 1, 8 do
                                local c = dfhack.items.getContainer(top)
                                if not c then break end
                                top, in_cont = c, true
                            end
                            if in_cont and not dfhack.items.getHolderUnit(top) then
                                local x, y, z = dfhack.items.getPosition(top)
                                if x then
                                    if phue and p_cont then add(x, y, z, KIND_PLANT_CONTAINER, phue, 'p_cont') end
                                    if mhue and m_cont then add(x, y, z, KIND_METAL_CONTAINER, mhue, 'm_cont') end
                                end
                            end
                        end
                    end
                end
            end
        end)
    end
    if p_wall or p_floor or m_wall or m_floor then
        pcall(function()
            local wall_basic = df.tiletype_shape_basic.Wall
            local shape_fort = df.tiletype_shape.FORTIFICATION
            for _, c in ipairs(df.global.world.event.constructions) do
                local phue = (p_wall or p_floor) and plant_hue(c.mat_type, c.mat_index) or nil
                local mhue = (m_wall or m_floor) and metal_hue(c.mat_type, c.mat_index) or nil
                if phue or mhue then
                    local p = c.pos
                    local tt = dfhack.maps.getTileType(p.x, p.y, p.z)
                    local shape = tt and df.tiletype.attrs[tt].shape
                    local basic = shape and df.tiletype_shape.attrs[shape].basic_shape
                    local is_wall = basic == wall_basic or (shape_fort and shape == shape_fort)
                    if is_wall then
                        if phue and p_wall then add(p.x, p.y, p.z, KIND_PLANT_WALL, phue, 'p_wall') end
                        if mhue and m_wall then add(p.x, p.y, p.z, KIND_METAL_WALL, mhue, 'm_wall') end
                        local tt_up = dfhack.maps.getTileType(p.x, p.y, p.z + 1)
                        local s_up = tt_up and df.tiletype.attrs[tt_up].shape
                        if s_up and df.tiletype_shape.attrs[s_up].basic_shape ~= wall_basic then
                            if phue and p_wall then add(p.x, p.y, p.z + 1, KIND_PLANT_WALL, phue, 'p_wall') end
                            if mhue and m_wall then add(p.x, p.y, p.z + 1, KIND_METAL_WALL, mhue, 'm_wall') end
                        end
                    else
                        if phue and p_floor then add(p.x, p.y, p.z, KIND_PLANT_FLOOR, phue, 'p_floor') end
                        if mhue and m_floor then add(p.x, p.y, p.z, KIND_METAL_FLOOR, mhue, 'm_floor') end
                    end
                end
            end
        end)
    end
    return out, counts, glow_bridges
end

local function candidates()
    local ok, list = pcall(function() return df.global.world.buildings.other.WORKSHOP_CUSTOM end)
    if ok and list then return list, 'WORKSHOP_CUSTOM' end
    return df.global.world.buildings.all, 'all'
end

-- Region 1 (1..2048): torch stands, lantern posts, campfires, carried lights (every 10 ticks).
local function scan_fast(stand_id, camp_id, post_sub)
    local out, camps, lamps = {}, 0, 0
    if stand_id or camp_id then
        local list, source = candidates()
        S.source = source
        for _, b in ipairs(list) do
            local ok, kind = pcall(function()
                if b:getType() ~= df.building_type.Workshop or b:getBuildStage() < b:getMaxBuildStage() then
                    return nil
                end
                if stand_id and b.custom_type == stand_id then return KIND_TORCH end
                if camp_id and b.custom_type == camp_id then return KIND_CAMPFIRE end
                return nil
            end)
            if ok and kind then
                if kind == KIND_CAMPFIRE then camps = camps + 1 end
                out[#out + 1] = { b.centerx, b.centery, b.z, kind }
            end
        end
    end
    if post_sub then
        for _, b in ipairs(df.global.world.buildings.other.DISPLAY_CASE) do
            local kind = lantern_post_kind(b, post_sub)
            if kind then
                lamps = lamps + 1
                out[#out + 1] = { b.centerx, b.centery, b.z, kind }
            end
        end
    end
    pcall(function()
        for _, c in ipairs(df.global.world.event.campfires) do
            local p = c.pos
            out[#out + 1] = { p.x, p.y, p.z, KIND_CAMPFIRE }
            camps = camps + 1
        end
    end)
    S.campfires = camps
    S.lampposts = lamps
    local ok_c, carried, ccounts = pcall(scan_carried)
    if ok_c and carried then
        S.carried_counts = ccounts
        for _, c in ipairs(carried) do out[#out + 1] = c end
    else
        if not ok_c then log_error('carried lights', carried) end
        S.carried_counts = { plant = 0, metal = 0, torch = 0, lantern = 0 }
    end
    return out
end

-- Filters cached wild plants by the active tree / shrub / sapling settings.
local function active_plants()
    local s = settings.get()
    local do_t = enabled_pair(s, 'plant_tree')
    local do_sh = enabled_pair(s, 'plant_shrub')
    local do_sp = enabled_pair(s, 'plant_sapling')
    local out = {}
    local c = { tree = 0, shrub = 0, sapling = 0 }
    if do_t or do_sh or do_sp then
        for _, g in ipairs(S.plants or {}) do
            local k = g[5]
            if k == KIND_PLANT_TREE and do_t then
                out[#out + 1] = g; c.tree = c.tree + 1
            elseif k == KIND_PLANT_SHRUB and do_sh then
                out[#out + 1] = g; c.shrub = c.shrub + 1
            elseif k == KIND_PLANT_SAPLING and do_sp then
                out[#out + 1] = g; c.sapling = c.sapling + 1
            end
        end
    end
    S.wild_counts = c
    S.glows = #out
    return out
end

-- Stable integer-keyed slot assignment inside one fixed region [min_slot .. max_slot].
-- Returns changed, dirty_first, dirty_last (zero string allocations).
local function place_region(reg, list)
    local min_s, max_s = reg.min_slot, reg.max_slot
    local old_slots, old_top = reg.slots, reg.top
    local old_by_pos = {}
    for s = min_s, old_top do
        local e = old_slots[s]
        if e then
            local pk = pos_key(e[1], e[2], e[3])
            local b = old_by_pos[pk]
            if not b then b = {}; old_by_pos[pk] = b end
            b[e[4]] = s
        end
    end
    local taken, fresh, seen_in, count = {}, {}, {}, 0
    for _, l in ipairs(list) do
        local pk = pos_key(l[1], l[2], l[3])
        local sb = seen_in[pk]
        if not (sb and sb[l[4]]) then
            if not sb then sb = {}; seen_in[pk] = sb end
            sb[l[4]] = true
            local ob = old_by_pos[pk]
            local s = ob and ob[l[4]]
            if s and not taken[s] then
                taken[s] = l
                ob[l[4]] = nil
                count = count + 1
            else
                fresh[#fresh + 1] = l
            end
        end
    end
    local free = min_s
    for _, l in ipairs(fresh) do
        while taken[free] do free = free + 1 end
        if free > max_s then break end
        taken[free] = l
        count = count + 1
    end
    local new_top = min_s - 1
    for s in pairs(taken) do if s > new_top then new_top = s end end
    local dirty_end = math.max(old_top, new_top)
    local changed = new_top ~= old_top
    if not changed then
        for s = min_s, dirty_end do
            local a, b = old_slots[s], taken[s]
            if a ~= b then
                if not a or not b or a[1] ~= b[1] or a[2] ~= b[2] or a[3] ~= b[3] or a[4] ~= b[4] then
                    changed = true
                    break
                end
            end
        end
    end
    if not changed then return false end
    reg.slots, reg.top, reg.count = taken, new_top, count
    return true, min_s, dirty_end
end

local function make_region(min_s, max_s)
    return { min_slot = min_s, max_slot = max_s, slots = {}, top = min_s - 1, count = 0 }
end

local function update(patch_fn, sync)
    local t0 = os.clock()
    if not S.regions then return end
    local r_fast, r_mat, r_vein, r_plant, r_fire =
        S.regions[1], S.regions[2], S.regions[3], S.regions[4], S.regions[5]
    local stand_id, camp_id, post_sub = building_def_ids()
    local dirty = {}
    -- (timing) ms spent in each part of this scan, for the status: which
    -- part a slow scan spends its time in.
    local parts, mark = {}, t0
    local function lap(name)
        local t = os.clock()
        parts[name] = (t - mark) * 1000
        mark = t
    end

    -- Region 1: fast dynamic lights (every 10 ticks; carried inventory rebuilt every 100 ticks)
    local ok_f, flist = pcall(scan_fast, stand_id, camp_id, post_sub)
    if ok_f and flist then
        local ch, a, b = place_region(r_fast, flist)
        if ch then dirty[#dirty + 1] = { a, b, r_fast.slots } end
    elseif not ok_f then
        log_error('stands, campfires, lantern posts', flist)
    end
    lap('fast')

    -- Fast watch: if any glowing bridge raised/lowered/retracted/disappeared, trigger immediate rescan.
    if not sync and S.glow_bridges and #S.glow_bridges > 0 then
        for _, gb in ipairs(S.glow_bridges) do
            local b = df.building.find(gb.id)
            local changed = not b
            if b then
                local ok_r, rv = pcall(function() return b.gate_flags.raised end)
                if ok_r and (rv == true) ~= gb.raised then changed = true end
            end
            if changed then
                S.mat_ticks = 0
                break
            end
        end
    end

    -- Region 2: buildings, bridges, roads, items, containers & constructions (every MAT_SCAN_TICKS)
    if sync or not S.mats_ready or (S.mat_ticks or 0) <= 0 then
        local ok_m, found, counts, bridges = pcall(scan_materials, stand_id, camp_id)
        S.mats_ready = true
        S.mat_counts = ok_m and counts or {}
        S.glow_bridges = ok_m and bridges or {}
        S.mat_ticks = MAT_SCAN_TICKS
        local ch, a, b = place_region(r_mat, ok_m and found or {})
        if ch then dirty[#dirty + 1] = { a, b, r_mat.slots } end
    end
    S.mat_ticks = S.mat_ticks - SCAN_TICKS
    lap('materials')

    -- Region 3: revealed glowing metal veins & spires (time-sliced VEIN_SLICE blocks/step)
    local do_vein = enabled_pair(settings.get(), 'metal_vein')
    if not do_vein then
        S.vein_sweep = nil
        S.vein_sent = 0
        if r_vein.top >= r_vein.min_slot then
            local ch, a, b = place_region(r_vein, {})
            if ch then dirty[#dirty + 1] = { a, b, r_vein.slots } end
        end
    elseif sync or S.vein_sweep or (S.vein_ticks or 0) <= 0 then
        if sync then S.vein_sweep = nil end
        local ok_v, done, vlist = pcall(step_veins, sync and 0 or VEIN_SLICE)
        if ok_v and done then
            S.vein_ticks = VEIN_SCAN_TICKS
            local ch, a, b = place_region(r_vein, vlist or {})
            if ch then dirty[#dirty + 1] = { a, b, r_vein.slots } end
        elseif not ok_v then
            S.vein_sweep = nil
            S.vein_ticks = VEIN_SCAN_TICKS
        end
    else
        S.vein_ticks = S.vein_ticks - SCAN_TICKS
    end
    lap('veins')

    -- Region 4: wild cavern trees, shrubs & saplings (time-sliced PLANT_SLICE plants/step)
    local plant_dirty = S.plant_filter_dirty
    if not S.plants or S.plant_sweep or (S.plant_ticks or 0) <= 0 then
        local full = sync or not S.plants
        if full then S.plant_sweep = nil end
        local ok_p, done, found = pcall(step_plants, full and 0 or PLANT_SLICE)
        if ok_p and done then
            S.plants = found or {}
            S.plant_ticks = PLANT_SCAN_TICKS
            plant_dirty = true
        elseif not ok_p then
            S.plant_sweep = nil
            S.plant_ticks = PLANT_SCAN_TICKS
        end
    else
        S.plant_ticks = S.plant_ticks - SCAN_TICKS
    end
    if plant_dirty then
        S.plant_filter_dirty = false
        local ch, a, b = place_region(r_plant, active_plants())
        if ch then dirty[#dirty + 1] = { a, b, r_plant.slots } end
    end
    lap('plants')

    -- Region 5: wildfires (skipped completely when no fires exist and none were lit)
    local fcount = 0
    pcall(function() fcount = #df.global.world.event.fires end)
    S.fires = fcount
    if fcount > 0 or r_fire.top >= r_fire.min_slot then
        local fire_list = {}
        if fcount > 0 then
            pcall(function()
                local cap = r_fire.max_slot - r_fire.min_slot + 1
                for _, f in ipairs(df.global.world.event.fires) do
                    if #fire_list >= cap then break end
                    local p = f.pos
                    fire_list[#fire_list + 1] = { p.x, p.y, p.z, KIND_FIRE }
                end
            end)
        end
        local ch, a, b = place_region(r_fire, fire_list)
        if ch then dirty[#dirty + 1] = { a, b, r_fire.slots } end
    end
    lap('fires')

    if #dirty > 0 then
        local total_top, total_active = 0, 0
        for _, reg in ipairs(S.regions) do
            total_active = total_active + reg.count
            if reg.top >= reg.min_slot and reg.top > total_top then total_top = reg.top end
        end
        S.count = total_active
        patch_fn(dirty, total_top)
        S.sends = (S.sends or 0) + 1
    end
    lap('send')

    -- (timing) Regular scans and full rescans (sync: map load, `torchlight
    -- set`, a setting turning a light kind on or off) are kept apart: a
    -- full rescan reads everything at once by design, and its time hid
    -- the regular scans' worst case in one number before.
    local ms = (os.clock() - t0) * 1000
    if sync then
        if ms > (S.sync_max or 0) then S.sync_max, S.sync_parts = ms, parts end
    else
        S.scans = (S.scans or 0) + 1
        S.ms_total = (S.ms_total or 0) + ms
        if ms > (S.ms_max or 0) then S.ms_max, S.max_parts = ms, parts end
    end
end

-- At map load: zeroes the DLL light list, runs the initial scan synchronously, then ticks every SCAN_TICKS.
function start(patch_fn)
    stop()
    S.patch = patch_fn or native.patch_lights
    S.regions = {
        make_region(1, 2048),         -- fast: stands, campfires, carried lights
        make_region(2049, 10240),     -- medium: workshops, furniture, bridges, roads, items, containers, constructions
        make_region(10241, 18432),    -- veins: revealed glowing metal veins and spires
        make_region(18433, 30720),    -- wild: cavern trees, shrubs, saplings
        make_region(30721, MAX_LIST), -- fires
    }
    S.count = 0
    S.scans, S.sends, S.ms_total, S.ms_max = 0, 0, 0, 0
    S.sync_max, S.sync_parts, S.max_parts = 0, nil, nil
    S.glow_raws, S.glow_metals, S.vein_blocks, S.item_defs_checked = nil, nil, nil, nil
    S.vein_extract = nil
    S.torch_sub, S.lantern_subs = nil, nil
    S.dye_hues = nil
    S.plants, S.plant_sweep, S.vein_sweep, S.lit_units = nil, nil, nil, nil
    S.mats_ready, S.mat_counts, S.carried_counts, S.wild_counts, S.glow_bridges = nil, nil, nil, nil, nil
    S.vein_found, S.vein_sent = 0, 0
    S.mat_ticks, S.vein_ticks, S.plant_ticks, S.carried_inv_ticks = 0, 0, 0, 0
    S.plant_filter_dirty = true
    pcall(native.clear_lights)
    update(S.patch, true)
    local function tick()
        update(S.patch, false)
        S.timer = dfhack.timeout(SCAN_TICKS, 'ticks', tick)
    end
    S.timer = dfhack.timeout(SCAN_TICKS, 'ticks', tick)
end

-- Forces an immediate synchronous rescan (e.g. after `torchlight set`).
function refresh()
    -- (the glowing metals and the vein tiles depend only on the raws and the
    -- map, not on settings: both are kept, so a refresh no longer re-reads
    -- the whole map, 897 ms measured 2026-12-17)
    S.vein_sweep = nil
    S.lit_units = nil
    S.mat_ticks = 0
    S.vein_ticks = 0
    S.plant_filter_dirty = true
    if S.patch then update(S.patch, true) end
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

function lampposts()
    return S.lampposts or 0
end

-- Where the slowest regular scan and the slowest full rescan spent their
-- time: { total, 'fast 1.2, materials 0.4, ...' } each (nil before any).
local PART_ORDER = { 'fast', 'materials', 'veins', 'plants', 'fires', 'send' }
local function part_words(p)
    if not p then return 'none yet' end
    local t = {}
    for _, k in ipairs(PART_ORDER) do t[#t + 1] = string.format('%s %.1f', k, p[k] or 0) end
    return table.concat(t, ', ')
end
function slowest()
    return S.ms_max or 0, part_words(S.max_parts), S.sync_max or 0, part_words(S.sync_parts)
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

-- Counts for all 10 glowing plant forms: tree, shrub, sapling, workshop, furniture, wall, floor, item, container, carried.
function plant_counts()
    local c, cc, wc = S.mat_counts or {}, S.carried_counts or {}, S.wild_counts or {}
    return { wc.tree or 0, wc.shrub or 0, wc.sapling or 0, c.p_ws or 0, c.p_furn or 0,
        c.p_wall or 0, c.p_floor or 0, c.p_item or 0, c.p_cont or 0, cc.plant or 0 }
end

-- Counts for all 8 glowing metal forms + raw IDs + revealed vein total.
function metal_counts()
    local c, cc = S.mat_counts or {}, S.carried_counts or {}
    local ids = {}
    for _, m in pairs(S.glow_metals or {}) do ids[#ids + 1] = m.id end
    table.sort(ids)
    return { S.vein_sent or 0, c.m_ws or 0, c.m_furn or 0, c.m_wall or 0, c.m_floor or 0,
        c.m_item or 0, c.m_cont or 0, cc.metal or 0 }, S.vein_found or 0, table.concat(ids, ', ')
end

-- Active personal lights carried by awake units: lanterns, equipped off-hand torches.
function personal()
    local cc = S.carried_counts or {}
    return cc.lantern or 0, cc.torch or 0
end
