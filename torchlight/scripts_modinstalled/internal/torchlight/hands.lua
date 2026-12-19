--@ module = true
-- internal/torchlight/hands.lua
-- ==========================================
-- TORCHLIGHT: ITEMS DRAWN IN THE WRONG HAND
-- ==========================================
-- Some graphics draw an item held in one hand with the other hand's art.
-- Found 2026-12-18 (torchlight-hand-probe, unit 6495): AACO 2.1.7 draws
-- every two-handed weapon (axe double, great axe, glaive, halberd, maul,
-- pick, pike, poleaxe, polehammer, 2H sword, long sword) from one image on
-- the figure's left, in the left hand's layer group, whichever hand holds
-- it: its CLOTHING_LH_<weapon> layers come twice, once checking
-- BY_TOKEN:LH and once BY_TOKEN:RH, and it has no right-hand art for them
-- (99 such layers each for goblin, dwarf, human, elf and kobold). A torch
-- DF draws into the other hand (equip.lua: DF'S DRAW AND SHEATHE) then sat
-- in the same hand as the weapon.
--
-- THE FIX, for any creature and any graphics mod, found from the layers
-- themselves (nothing here names AACO; with nothing misplaced it does
-- nothing):
--   * Which hand owns a layer group: every WEAPON or SHIELD layer with a
--     body part check votes its part for its group; the part with the most
--     layers in a group owns it.
--   * A layer is MISPLACED when it checks one hand's part but sits in a
--     group another hand owns, and its own hand owns a group of its own.
--   * Each misplaced layer that draws a large image (all six tiles) is
--     MOVED, not copied (a layer owns pointers: conditions, material): its
--     tiles are swapped for a mirrored copy (each tile flipped, the three
--     columns reversed), it joins its own hand's group, and it goes to the
--     start of that group's layers, after any moved there before it, so the
--     order among the moved layers (material layers before their DIVINE and
--     ARTIFACT fallbacks) is kept. Everything else about it stays as written.
--   * BLANKERS (2026-12-18): AACO's left hand group starts with a SHUTOFF
--     layer (LAYER:SHUTOFF:BLANK:0:0) that requires a two-handed weapon in
--     the RIGHT hand: it draws nothing, but first in the group it stops the
--     left hand drawing, because AACO drew those weapons over the left hand
--     (torchlight-hide-probe, unit 6495: layer 3218 in group 156). Once those
--     weapons are moved to the hand that holds them, the blanker only hides
--     a hand that should show. So a layer that requires a WEAPON in a hand
--     whose layers were just moved, only of the weapon types moved there,
--     sits in a layer group, and draws nothing (every tile transparent, read
--     from its pixels) is taken out of its group (group -1): it can no longer
--     win a group, and still draws nothing.
--   * Once moved it is no longer misplaced, so running again does nothing.
--     A moved layer is known by its first tile being one of our mirrored
--     images; no layer pointer is kept between calls (a new world frees the
--     raws, and a kept pointer would then point at freed memory).
--     Graphics are not in the save; raws load fresh with each world, and
--     this runs at every map load (worn.lua's rebuild calls it first).
--
-- PIXELS (as Detailed Weather reads them, grass.lua surface_of): a
-- texture's SDL surface is df.global.enabler.textures.raws[texpos]; width,
-- height and pitch are its int32s 4, 5, 6 and the pixels' address its
-- uint64 4. Each pixel is one uint32, (a << 24) | (b << 16) | (g << 8) | r,
-- the same packing dfhack.textures.createTileset takes. Partly transparent
-- pixels are un-premultiplied first, as Detailed Weather's colour.lua does.
-- Mirrored images are made in the reserved range (as worn.lua's sprites)
-- and kept by their source tiles, so a rebuild or a reload of the same
-- world makes none twice.
--
-- PLACEMENT: a mirrored image sits where the original's mirror lands, about
-- the image's centre. If a body needs nudging, MIRROR_OFFSETS (by creature
-- id, then DEFAULT) adds to the layer's own offset; try one live with
--   :lua reqscript('internal/torchlight/hands').set_offset('GOBLIN', x, y)
-- (this session only), then keep it in MIRROR_OFFSETS.
-- ==========================================

local TILE = 32

-- Extra pixel offset for moved layers, by creature id, then DEFAULT.
local MIRROR_OFFSETS = {
    DEFAULT = { x = 0, y = 0 },
}

_G.torchlight_hands = _G.torchlight_hands or {}
local S = _G.torchlight_hands
S.mirrors = S.mirrors or {}     -- source tiles key -> { handles, sig }

local LOG_FILE = 'torchlight.log'
local function log(typ, msg)
    local f = io.open(LOG_FILE, 'a')
    if not f then return end
    f:write(string.format('[%s] TORCHLIGHT HANDS %s | %s\n', os.date('%Y-%m-%d %H:%M:%S'), typ, msg))
    f:close()
end

-- ==========================================
-- PIXELS
-- ==========================================
-- A texture's pixels as uint32s, its row length in pixels and its pixels'
-- address, or nil (no surface, or not one 32 x 32 tile).
local function surface_of(texpos)
    if not texpos or texpos <= 0 then return nil end
    local surface = df.global.enabler.textures.raws[texpos]
    if not surface then return nil end
    local ints = df.reinterpret_cast('int32_t', surface)
    local w, h, pitch = ints:_displace(4)[0], ints:_displace(5)[0], ints:_displace(6)[0]
    if w ~= TILE or h ~= TILE or pitch % 4 ~= 0 then return nil end
    local address = df.reinterpret_cast('uint64_t', surface):_displace(4)[0]
    return df.reinterpret_cast('uint32_t', address), pitch // 4, address
end

-- One pixel, un-premultiplied when partly transparent (colour.lua's way).
local function straight(v)
    local a = v >> 24
    if a == 0 or a == 255 then return v end
    local r, g, b = v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF
    r = math.min(255, (r * 255 + a // 2) // a)
    g = math.min(255, (g * 255 + a // 2) // a)
    b = math.min(255, (b * 255 + a // 2) // a)
    return (a << 24) | (b << 16) | (g << 8) | r
end

-- Whether a layer draws nothing: every tile it has is fully transparent (or
-- it has none). A tile that can't be read counts as drawing something.
local function is_blank(L)
    for col = 0, 2 do
        for row = 0, 1 do
            local tp = L.texpos[col][row]
            if tp and tp > 0 then
                local words, rowlen = surface_of(tp)
                if not words then return false end
                for y = 0, TILE - 1 do
                    for x = 0, TILE - 1 do
                        if (words[y * rowlen + x] >> 24) ~= 0 then return false end
                    end
                end
            end
        end
    end
    return true
end

-- The layer's six tiles as texpos, column by column (texpos[col][row]:
-- three columns, two rows, as a LARGE_IMAGE's x1..x2 by y1..y2), or nil if
-- it is not a full large image.
local function tiles_of(L)
    local t = {}
    for col = 0, 2 do
        for row = 0, 1 do
            local tp = L.texpos[col][row]
            if not tp or tp <= 0 then return nil end
            t[#t + 1] = tp
        end
    end
    return t
end

-- A mirrored copy of the layer's image: six handles in the same column,row
-- order as tiles_of, or nil if a tile can't be read. Kept by source tiles.
local function mirror(L)
    local t = tiles_of(L)
    if not t then return nil end
    local key = table.concat(t, ',')
    -- what the source tiles hold now: a freed texpos can be given to another picture
    local sig = {}
    for i, tp in ipairs(t) do
        local words, _, address = surface_of(tp)
        if not words then return nil end
        sig[i] = tostring(address) .. ':' .. words[0] .. ':' .. words[(TILE * TILE) // 2]
    end
    sig = table.concat(sig, ';')
    local kept = S.mirrors[key]
    if kept and kept.sig == sig then return kept.handles end
    -- the whole 96 x 64 image, flipped left to right
    local W, H = TILE * 3, TILE * 2
    local px = {}
    for col = 0, 2 do
        for row = 0, 1 do
            local words, rowlen = surface_of(L.texpos[2 - col][row])   -- the column across from it
            for y = 0, TILE - 1 do
                for x = 0, TILE - 1 do
                    px[(row * TILE + y) * W + col * TILE + x + 1] = straight(words[y * rowlen + (TILE - 1 - x)])
                end
            end
        end
    end
    -- createTileset slices row by row: tile (col,row) is handle row * 3 + col + 1
    local sliced = dfhack.textures.createTileset(px, W, H, TILE, TILE, true)
    local handles = {}
    for col = 0, 2 do
        for row = 0, 1 do handles[#handles + 1] = sliced[row * 3 + col + 1] end
    end
    S.mirrors[key] = { handles = handles, sig = sig }
    return handles
end

-- ==========================================
-- WHICH HAND OWNS WHICH GROUP
-- ==========================================
local HELD = { [df.item_type.WEAPON] = true, [df.item_type.SHIELD] = true }

local function hand_part(L)
    local ri = #L.required_item > 0 and L.required_item[0]
    if ri and HELD[ri.item_type] and #ri.check_bp > 0 then return ri.check_bp[0] end
    return nil
end

-- group -> owning body part; part -> the groups it owns.
local function owners(set)
    local votes = {}
    for _, L in ipairs(set.graphics_layer) do
        local bp = hand_part(L)
        if bp and L.layer_group >= 0 then
            votes[L.layer_group] = votes[L.layer_group] or {}
            votes[L.layer_group][bp] = (votes[L.layer_group][bp] or 0) + 1
        end
    end
    local owner, owned = {}, {}
    for g, v in pairs(votes) do
        local best, n = nil, -1
        for bp, c in pairs(v) do
            if c > n or (c == n and bp < best) then best, n = bp, c end
        end
        owner[g] = best
        owned[best] = owned[best] or {}
        owned[best][#owned[best] + 1] = g
    end
    for _, gs in pairs(owned) do table.sort(gs) end
    return owner, owned
end

local function offset_for(creature_id)
    local live = S.live and S.live[creature_id]
    return live or MIRROR_OFFSETS[creature_id] or MIRROR_OFFSETS.DEFAULT
end

-- ==========================================
-- THE FIX
-- ==========================================
-- Moves one set's misplaced layers. Returns how many moved and how many
-- were left (not a full large image, or tiles unreadable).
local function fix_set(cr, set)
    local owner, owned = owners(set)
    local layers = set.graphics_layer
    local moved, left = 0, 0
    local placed = {}       -- target group -> layers moved into it so far
    local moved_subs = {}   -- hand body part -> { weapon subtype = true } moved to it (BLANKERS)
    local i = 0
    while i < #layers do
        local L = layers[i]
        local bp = hand_part(L)
        local g = L.layer_group
        local own = bp and owned[bp] and owned[bp][1]
        if bp and g >= 0 and owner[g] and owner[g] ~= bp and own then
            local handles = mirror(L)
            if not handles then
                left = left + 1
                i = i + 1
            else
                local orig_x, orig_y = L.offset_x, L.offset_y
                local _, addr = df.sizeof(L)
                S.orig[addr] = { x = orig_x, y = orig_y }
                local k = 0
                for col = 0, 2 do
                    for row = 0, 1 do
                        k = k + 1
                        L.texpos[col][row] = dfhack.textures.getTexposByHandle(handles[k])
                    end
                end
                local off = offset_for(cr.creature_id)
                L.offset_x, L.offset_y = orig_x + off.x, orig_y + off.y
                L.layer_group = own
                layers:erase(i)
                -- the start of the target group, after layers moved there before
                local at = #layers
                for j = 0, #layers - 1 do
                    if layers[j].layer_group == own then at = j; break end
                end
                at = at + (placed[own] or 0)
                layers:insert(at, L)
                placed[own] = (placed[own] or 0) + 1
                local ri = L.required_item[0]
                if ri.item_type == df.item_type.WEAPON then
                    moved_subs[bp] = moved_subs[bp] or {}
                    for _, st in ipairs(ri.item_subtype) do moved_subs[bp][st] = true end
                end
                moved = moved + 1
                if at <= i then i = i + 1 end   -- it went in at or before this place: the next layer moved up one
            end
        else
            i = i + 1
        end
    end
    -- (BLANKERS) layers that hid a hand only because of where the moved art was
    local freed = 0
    if next(moved_subs) then
        for _, L in ipairs(layers) do
            local ri = #L.required_item > 0 and L.required_item[0]
            local subs = ri and ri.item_type == df.item_type.WEAPON and #ri.check_bp > 0 and moved_subs[ri.check_bp[0]]
            if subs and L.layer_group >= 0 and #ri.item_subtype > 0 then
                local all = true
                for _, st in ipairs(ri.item_subtype) do if not subs[st] then all = false end end
                if all and is_blank(L) then
                    L.layer_group = -1
                    freed = freed + 1
                end
            end
        end
    end
    return moved, left, freed
end

-- Every creature, every non-portrait set. Called by worn.lua's rebuild
-- before any torch layer goes in (they are placed by each hand's layers).
function fix()
    local t0 = os.clock()
    S.orig = S.orig or {}
    local by, total, left, freed = {}, 0, 0, 0
    for _, cr in ipairs(df.global.world.raws.creatures.all) do
        local gr = cr.graphics
        if gr and #gr.graphics_layer_set > 0 then
            for _, set in ipairs(gr.graphics_layer_set) do
                if not set.flags.portrait then
                    local m, l, f = fix_set(cr, set)
                    if m > 0 then by[cr.creature_id] = (by[cr.creature_id] or 0) + m end
                    total, left, freed = total + m, left + l, freed + f
                end
            end
        end
    end
    if total > 0 or left > 0 then
        local parts = {}
        for id, n in pairs(by) do parts[#parts + 1] = id .. ' ' .. n end
        table.sort(parts)
        log('INFO', string.format('%d layers moved to the hand they check, mirrored%s; %.1f ms. %s',
            total, left > 0 and string.format(' (%d left: not a full large image, or unreadable)', left) or '',
            (os.clock() - t0) * 1000, table.concat(parts, ', ')))
        if freed > 0 then
            log('INFO', string.format('%d blank layers that hid the other hand taken out of their groups', freed))
        end
    end
    S.moved_total = (S.moved_total or 0) + total
    note_texpos()
    return total
end

-- ==========================================
-- OUR MOVED LAYERS, FOUND BY THEIR TILES
-- ==========================================
-- texpos -> true for every tile of every mirrored image, as the game has it now.
local function mirror_texpos()
    local set = {}
    for _, m in pairs(S.mirrors) do
        for _, h in ipairs(m.handles) do set[dfhack.textures.getTexposByHandle(h)] = true end
    end
    return set
end

-- Calls fn(creature_id, layer) for every moved layer (first tile one of ours).
local function each_moved(fn)
    local ours = mirror_texpos()
    if not next(ours) then return end
    for _, cr in ipairs(df.global.world.raws.creatures.all) do
        local gr = cr.graphics
        if gr then
            for _, set in ipairs(gr.graphics_layer_set) do
                for _, L in ipairs(set.graphics_layer) do
                    if ours[L.texpos[0][0]] then fn(cr.creature_id, L) end
                end
            end
        end
    end
end

-- Remembers where each mirrored tile is, to notice the game moving one.
function note_texpos()
    S.seen = {}
    for _, m in pairs(S.mirrors) do
        for _, h in ipairs(m.handles) do S.seen[h] = dfhack.textures.getTexposByHandle(h) end
    end
end

-- The game can reassign a reserved texpos (worn.lua's poll asks): every
-- layer still pointing at a mirrored tile's old texpos gets the new one.
-- Returns true if any moved.
function repoint()
    local map = {}
    for h, old in pairs(S.seen or {}) do
        local now = dfhack.textures.getTexposByHandle(h)
        if now ~= old then map[old] = now end
    end
    if not next(map) then return false end
    local n = 0
    for _, cr in ipairs(df.global.world.raws.creatures.all) do
        local gr = cr.graphics
        if gr then
            for _, set in ipairs(gr.graphics_layer_set) do
                for _, L in ipairs(set.graphics_layer) do
                    for col = 0, 2 do
                        for row = 0, 1 do
                            local tp = map[L.texpos[col][row]]
                            if tp then L.texpos[col][row] = tp; n = n + 1 end
                        end
                    end
                end
            end
        end
    end
    note_texpos()
    log('INFO', string.format('repointed %d tiles: the game moved mirrored textures', n))
    return true
end

-- Live placement for one creature's moved layers (this session only):
-- the layer's own offset as written, plus x, y.
function set_offset(creature_id, x, y)
    creature_id = creature_id:upper()
    S.live = S.live or {}
    S.live[creature_id] = { x = x, y = y }
    local n = 0
    each_moved(function(id, L)
        if id == creature_id then
            local _, addr = df.sizeof(L)
            local o = (S.orig and S.orig[addr]) or { x = 0, y = 0 }
            L.offset_x, L.offset_y = o.x + x, o.y + y
            n = n + 1
        end
    end)
    for _, u in ipairs(df.global.world.units.active) do u.flags4.any_texture_must_be_refreshed = true end
    print(string.format('%s: %d moved layers at %d,%d', creature_id, n, x, y))
end

-- For the status command: moved layers now in the raws.
function stats()
    local n = 0
    each_moved(function() n = n + 1 end)
    return n
end
