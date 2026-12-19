--@ module = true
-- internal/torchlight/worn.lua
-- ==========================================
-- TORCHLIGHT: WORN LANTERNS AND HELD TORCHES ON CREATURE SPRITES
-- ==========================================
-- A unit wearing a lantern shows it on its right hip, with glass in the
-- lantern's colour, on every creature with layered graphics that can wear
-- pants (dwarves, humans, elves, kobolds, goblins, modded races). A unit
-- carrying a torch shows it lit in the hand that holds it (HELD TORCHES,
-- below), on every creature whose graphics draw shields.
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
-- HELD TORCHES (2026-12-18): the torch is a SHIELD item
-- (ITEM_SHIELD_TORCHLIGHT_TORCH), and no graphics have a layer for its
-- subtype, so a carried torch drew nothing. Read from the goblin's adult set
-- (torchlight-layer-probe): shields are drawn per hand, each hand's layers
-- requiring SHIELD of one vanilla subtype with that hand's check_bp ({8,8}
-- the RH tokens, early in the set, group 1, drawn behind the body; {9,9} the
-- LH tokens, last group, drawn in front). So for each hand that has shield
-- layers, a torch layer requiring the torch subtype goes in that hand's
-- layer group's place in the set, right after its last shield layer, its item
-- condition copied from that shield layer. The hand is named by the body part check_bp points
-- at (caste 0's body part token, e.g. RH, LH), so modded bodies name their
-- own. Body size bands as for lanterns (BODY SIZES), largest first within
-- their group. A group of the torch's own, not the hand's (2026-12-18): DF
-- draws only the first matching layer of a group, and a graphics set may put
-- other items' art in a hand's group (in the user's goblin set the left hand's
-- group 159 holds CLOTHING_LH_POLEAXE_* layers for a poleaxe held in the RIGHT
-- hand, bp 8), which then hid a torch held in the left (torchlight-hand-probe,
-- unit 6495). Each hand's torch layers take a fresh group number (one past the
-- set's highest, as the lantern bands do) at the same place in the set, so the
-- drawing order is kept and nothing else can win over them. Sprites in fixed colours: a lit torch
-- in a hand, an unlit one slung on the back.
-- On the back (2026-12-18): DF straps a fetched torch to the upper body,
-- where no shield layer is drawn, and equip.lua keeps it there in the light
-- (THE SWAP: hand in the dark, back in the light; only a torch in a hand
-- gives light). So the torch also gets layers for the creature's UPPERBODY
-- part (caste 0's part with that flag), conditions copied from the back
-- hand's shield layers (the hand drawn first, behind the body) and placed
-- right after them, so the slung torch sits behind the body and never
-- covers anything held. They sit in no group (a group of their own with
-- size bands): the back hand's group starts with its shields, and DF draws
-- only a group's first match. Hand name UB (the part's token) for offsets.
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
-- Torches the same way, by hand: TORCH_OFFSETS keys 'ID:HAND', 'ID:HAND@<size>'
-- and 'DEFAULT:HAND' (also read from _G.torchlight_torch_offsets), tried
-- live with `torchlight worn torch <CREATURE> <HAND> <x> <y> [<size>]`.
-- ==========================================

local TOKEN = 'TORCHLIGHT_WORN_LANTERN'     -- layer token prefix (+ _<colour index> or _PLAIN)
local LANTERN_PREFIX = 'ITEM_PANTS_TORCHLIGHT_LANTERN'
local TORCH_TOKEN = 'TORCHLIGHT_HELD_TORCH'  -- layer token prefix (+ _<hand>)
local TORCH_ID = 'ITEM_SHIELD_TORCHLIGHT_TORCH'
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

-- Pixel offset of the torch art below, by 'ID:HAND' or 'ID:HAND@<size>',
-- then 'DEFAULT:HAND', then 0,0. The art is drawn for the left hand of
-- vanilla's adult goblin (fist about x 21..24, y 18..23). The other hand
-- gets the same art mirrored about the cell's centre (make_torch_sprites),
-- so it starts at 0,0 too: in a set with two hands, the hand drawn first
-- (behind the body) takes the mirror, the right hand in vanilla and AACO
-- (df-structures has no left or right body part flag to ask instead).
local TORCH_OFFSETS = {
    ['DEFAULT:LH'] = { x = 0, y = 0 },
    ['DEFAULT:RH'] = { x = 0, y = 0 },          -- mirrored art (above)
    ['GOBLIN:LH'] = { x = 1, y = 1 },           -- measured in play 2026-12-18 (AACO goblin, hand drawn)
    ['GOBLIN:RH'] = { x = -2, y = 0 },          -- re-measured with the hand drawn
    ['DEFAULT:UB'] = { x = 0, y = 0 },          -- slung on the back (BACK_ART's own place)
    ['HUMAN:LH'] = { x = 0, y = -1 },           -- measured in play 2026-12-18 (AACO human)
    ['HUMAN:RH'] = { x = -3, y = -3 },          -- measured in play 2026-12-18 (AACO human)
    ['ELF:LH'] = { x = -1, y = -1 },            -- measured in play 2026-12-18 (FOREST slave)
    ['ELF:RH'] = { x = -2, y = -3 },            -- measured in play 2026-12-18 (FOREST slave)
    ['DWARF:LH'] = { x = 0, y = 1 },            -- measured in play 2026-12-18
    ['DWARF:RH'] = { x = -2, y = 0 },           -- measured in play 2026-12-18
}

_G.torchlight_worn = _G.torchlight_worn or {}
local S = _G.torchlight_worn

-- Items some graphics draw in the wrong hand (AACO's two-handed weapons) are
-- moved to the hand they check, mirrored, before any torch layer goes in
-- (hands.lua).
local hands = reqscript('internal/torchlight/hands')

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

-- The held torch: flame (W core, y body, o edge), p pitch wrap, s/d the
-- shaft's light and dark side. Its foot sits in the left fist and it leans
-- out from the body, so the flame sits beside the shoulder, clear of the
-- face (2026-12-18: held upright, the flame was at the jaw). Picked from
-- previews on vanilla's adult goblin ('C', two steps longer).
local TORCH_ART = {
    '......y.',
    '.....yWy',
    '.....yWy',
    '....oyWo',
    '.....oo.',
    '....pp..',
    '...sp...',
    '..sd....',
    '.sd.....',
    'sd......',
    'd.......',
}
local TORCH_X, TORCH_Y = 21, 11
-- The slung torch, unlit: pitch head (p) over the right shoulder, the
-- shaft (s/d) running down behind the back.
local BACK_ART = {
    'pp.........',
    'ppp........',
    '.pps.......',
    '...sd......',
    '....sd.....',
    '.....sd....',
    '......sd...',
    '.......sd..',
    '........sd.',
    '.........sd',
}
local BACK_X, BACK_Y = 8, 9
local TORCH_PAL = {
    W = { 255, 250, 220 }, y = { 255, 206, 84 }, o = { 236, 118, 34 },
    p = { 58, 40, 30 }, s = { 140, 96, 56 }, d = { 98, 66, 38 },
}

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

-- The torch's three sprites in one texture: lit in the left hand, unlit
-- on the back, and the first mirrored for the other hand (TORCH_OFFSETS).
-- Made once a session and kept (they never change).
local function make_torch_sprites()
    if S.torch_handle and S.torch_back_handle and S.torch_mirror_handle then return end
    local w = 96
    local px = {}
    for i = 1, w * 32 do px[i] = 0 end
    -- mirror: flipped left to right about the cell's centre (x becomes 31 - x)
    local function paint(art, ox, oy, cell, mirror)
        for row, line in ipairs(art) do
            for col = 1, #line do
                local c = TORCH_PAL[line:sub(col, col)]
                if c then
                    local x = ox + col - 1
                    if mirror then x = 31 - x end
                    px[(oy + row - 1) * w + cell * 32 + x + 1] = abgr(c)
                end
            end
        end
    end
    paint(TORCH_ART, TORCH_X, TORCH_Y, 0)
    paint(BACK_ART, BACK_X, BACK_Y, 1)
    paint(TORCH_ART, TORCH_X, TORCH_Y, 2, true)
    local handles = dfhack.textures.createTileset(px, w, 32, 32, 32, true)
    S.torch_handle, S.torch_back_handle, S.torch_mirror_handle = handles[1], handles[2], handles[3]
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

-- Takes out every layer this file added to a set, lanterns and torches
-- (from a previous load in this session, or a rebuild).
local function strip(set)
    local layers = set.graphics_layer
    for i = #layers - 1, 0, -1 do
        local L = layers[i]
        if L.token:sub(1, #TOKEN) == TOKEN or L.token:sub(1, #TORCH_TOKEN) == TORCH_TOKEN then
            layers:erase(i)
            L:delete()
        end
    end
end

-- One layer drawing handle's sprite at off, in layer_group, for units
-- carrying item_type of one of subtypes; the item condition's caste and
-- body part checks and the layer's other conditions copied from tmpl.
-- check_bp, if given, replaces the template's body part check (the torch
-- slung on the upper body, HELD TORCHES).
local function new_layer(tmpl, token, handle, item_type, subtypes, off, layer_group, check_bp)
    local L = df.creature_graphics_layerst:new()
    L.token = token
    for a = 0, 2 do for b = 0, 1 do L.texpos[a][b] = 0 end end
    L.texpos[0][0] = dfhack.textures.getTexposByHandle(handle)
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
    if check_bp then
        for _, v in ipairs(check_bp) do ri.check_bp:insert('#', v) end
    else
        for _, v in ipairs(t.check_bp) do ri.check_bp:insert('#', v) end
    end
    ri.item_type = item_type
    for _, st in ipairs(subtypes) do ri.item_subtype:insert('#', st) end
    ri.flags.whole = 0
    ri.min_qual, ri.max_qual = t.min_qual, t.max_qual
    ri.min_dam_level, ri.max_dam_level = t.min_dam_level, t.max_dam_level
    ri.procedural_item_graphics = t.procedural_item_graphics
    L.required_item:insert('#', ri)
    return L
end

-- ---- held torches (HELD TORCHES) ----
-- The hand a body part index names on this creature (caste 0's token).
local function hand_name(cr, bp)
    local parts = cr.caste[0].body_info.body_parts
    return (bp >= 0 and bp < #parts) and parts[bp].token or ('BP' .. bp)
end

-- The creature's UPPERBODY part (caste 0): index and token, or nil.
local function upper_body(cr)
    for i, bp in ipairs(cr.caste[0].body_info.body_parts) do
        if bp.flags.UPPERBODY then return i, bp.token end
    end
end

local function torch_offset(creature_id, hand, size_min)
    local mod = _G.torchlight_torch_offsets
    local keys = { creature_id .. ':' .. hand, 'DEFAULT:' .. hand }
    if size_min > 0 then table.insert(keys, 1, creature_id .. ':' .. hand .. '@' .. size_min) end
    for _, k in ipairs(keys) do
        local o = (S.live_torch and S.live_torch[k]) or (mod and mod[k]) or TORCH_OFFSETS[k]
        if o then return o end
    end
    return { x = 0, y = 0 }
end

-- The set's hands that draw shields: { bp, group, last (index of the
-- hand's last SHIELD layer), bands = { { min, tmpl }, ... } largest first }.
local function shield_hands(set)
    local by = {}
    for i, L in ipairs(set.graphics_layer) do
        local ri = #L.required_item > 0 and L.required_item[0]
        if ri and ri.item_type == df.item_type.SHIELD and #ri.check_bp > 0 then
            local bp = ri.check_bp[0]
            local h = by[bp]
            if not h then
                h = { bp = bp, group = L.layer_group, sizes = {} }
                by[bp] = h
            end
            h.last = i
            h.sizes[L.body_size_min] = L
        end
    end
    local hands = {}
    for _, h in pairs(by) do
        h.bands = {}
        for min, L in pairs(h.sizes) do h.bands[#h.bands + 1] = { min = min, tmpl = L } end
        table.sort(h.bands, function(a, b) return a.min > b.min end)
        hands[#hands + 1] = h
    end
    -- latest first, so inserting after one hand's layers leaves the other's index right
    table.sort(hands, function(a, b) return a.last > b.last end)
    return hands
end

-- HANDS UNDER A TORCH (2026-12-18): AACO hides a hand, and its glove or
-- gauntlet, while any shield is held in it (its hand layers carry
-- SHUT_OFF_IF_ITEM_PRESENT:BY_TOKEN:LH:SHIELD:ANY, its shield art covering
-- the hand). The torch is a SHIELD item, so a unit holding one lost the
-- hand. Each such condition (a forbidden item of type SHIELD whose subtype
-- list is ANY: empty, or holding -1) is narrowed to every shield subtype but
-- the torch's, so a real shield still hides the hand and a torch never
-- does. Read from the layers, for any creature and graphics; once narrowed
-- a condition is no longer ANY, so running again changes nothing. Returns
-- how many conditions it narrowed.
local function unhide_hands(set, torch_sub)
    local others
    local n = 0
    for _, L in ipairs(set.graphics_layer) do
        for _, fi in ipairs(L.forbidden_item) do
            if fi.item_type == df.item_type.SHIELD then
                local any = #fi.item_subtype == 0
                for _, st in ipairs(fi.item_subtype) do if st == -1 then any = true end end
                if any then
                    if not others then
                        others = {}
                        for _, d in ipairs(df.global.world.raws.itemdefs.shields) do
                            if d.subtype ~= torch_sub then others[#others + 1] = d.subtype end
                        end
                    end
                    fi.item_subtype:resize(0)
                    for _, st in ipairs(others) do fi.item_subtype:insert('#', st) end
                    n = n + 1
                end
            end
        end
    end
    return n
end

local function refresh_units()
    for _, u in ipairs(df.global.world.units.active) do
        u.flags4.any_texture_must_be_refreshed = true
    end
end

-- Builds every worn lantern layer from scratch.
function rebuild()
    local t0 = os.clock()
    -- First: torch layers are placed by each hand's layers, so those must be
    -- in their right hands already (hands.lua; does nothing once done).
    hands.fix()
    local groups = colour_groups()
    make_sprites(groups)
    local torch_sub
    for _, d in ipairs(df.global.world.raws.itemdefs.shields) do
        if d.id == TORCH_ID then torch_sub = d.subtype end
    end
    if torch_sub then make_torch_sprites() end
    S.torch_creatures, S.torch_layers, S.torch_placed = 0, 0, {}
    S.unhidden = 0      -- hand conditions narrowed this rebuild (HANDS UNDER A TORCH)
    S.torch_by = {}     -- creature id -> { 'HAND@size' -> offset } (who() reads it)
    S.creatures, S.sets, S.layers = 0, 0, 0
    S.placed = {}
    S.bands_by = {}     -- creature id -> { band size -> offset } (who() reads it)
    S.sets_by = {}      -- creature id -> sets given lanterns (set_offset reports it)
    for _, cr in ipairs(df.global.world.raws.creatures.all) do
        local gr = cr.graphics
        if gr and #gr.graphics_layer_set > 0 then
            local placed = {}      -- band size -> offset used, for the status line
            local touched = false
            local torch_placed = {}   -- hand -> { size -> offset }, for the status line
            for _, set in ipairs(gr.graphics_layer_set) do
                strip(set)
                -- (HANDS UNDER A TORCH) every set, children and corpses too; portraits hold nothing
                if torch_sub and not set.flags.portrait then S.unhidden = S.unhidden + unhide_hands(set, torch_sub) end
                if set.role == df.creature_graphics_role.DEFAULT and set.prof == df.profession.NONE
                    and not set.flags.portrait then
                    -- held torches first (they go mid-set, beside each hand's shields)
                    if torch_sub then
                        local hands = shield_hands(set)
                        -- the slung torch: after the back hand's layers (the hand drawn first)
                        local back
                        for _, h in ipairs(hands) do
                            if not back or h.last < back.last then back = h end
                        end
                        for _, h in ipairs(hands) do
                            local hand = hand_name(cr, h.bp)
                            torch_placed[hand] = torch_placed[hand] or {}
                            -- this hand's torch layers: a group of their own (header: HELD TORCHES)
                            local tg = own_group(set)
                            -- with two hands, the one drawn first (behind the body) gets the mirrored art (TORCH_OFFSETS)
                            local art = (#hands > 1 and h == back) and S.torch_mirror_handle or S.torch_handle
                            for k, b in ipairs(h.bands) do
                                local off = torch_offset(cr.creature_id, hand, b.min)
                                torch_placed[hand][b.min] = off
                                -- band k goes k places after the hand's last shield: largest first
                                set.graphics_layer:insert(h.last + k, new_layer(b.tmpl, TORCH_TOKEN .. '_' .. hand,
                                    art, df.item_type.SHIELD, { torch_sub }, off, tg))
                                S.torch_layers = S.torch_layers + 1
                            end
                        end
                        -- The slung torch, after the back hand's shield and torch layers.
                        -- Hands went in latest first, so back.last (the earliest) has not
                        -- moved; inserting here shifts only layers already placed.
                        local ub, ub_name = upper_body(cr)
                        if back and ub then
                            local at = back.last + #back.bands
                            local ub_group = #back.bands > 1 and own_group(set) or -1
                            torch_placed[ub_name] = torch_placed[ub_name] or {}
                            for k, b in ipairs(back.bands) do
                                local off = torch_offset(cr.creature_id, ub_name, b.min)
                                torch_placed[ub_name][b.min] = off
                                set.graphics_layer:insert(at + k, new_layer(b.tmpl, TORCH_TOKEN .. '_' .. ub_name,
                                    S.torch_back_handle, df.item_type.SHIELD, { torch_sub }, off, ub_group, { ub, ub }))
                                S.torch_layers = S.torch_layers + 1
                            end
                        end
                    end
                    -- then the lanterns, appended last (WHAT WAS MEASURED)
                    local bands = pants_bands(set)
                    if #bands > 0 then
                        -- one band: no group (as measured); more: a group of their own
                        local lg = #bands > 1 and own_group(set) or -1
                        for _, b in ipairs(bands) do
                            local off = offset_for(cr.creature_id, b.min)
                            placed[b.min] = off
                            for _, g in ipairs(groups) do
                                if #g.subtypes > 0 then
                                    set.graphics_layer:insert('#', new_layer(b.tmpl, TOKEN .. '_' .. g.key,
                                        g.handle, df.item_type.PANTS, g.subtypes, off, lg))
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
            if next(torch_placed) then
                -- 'GOBLIN LH 0,0, RH -16,0' (+ ' (450000+ x,y)' per larger band)
                S.torch_creatures = S.torch_creatures + 1
                S.torch_by[cr.creature_id] = torch_placed
                local hands = {}
                for hand in pairs(torch_placed) do hands[#hands + 1] = hand end
                table.sort(hands)
                local parts = {}
                for _, hand in ipairs(hands) do
                    local sizes = {}
                    for min in pairs(torch_placed[hand]) do sizes[#sizes + 1] = min end
                    table.sort(sizes)
                    local bits = {}
                    for _, min in ipairs(sizes) do
                        local o = torch_placed[hand][min]
                        bits[#bits + 1] = min > 0 and string.format('%d+ %d,%d', min, o.x, o.y)
                            or string.format('%d,%d', o.x, o.y)
                    end
                    local t = hand .. ' ' .. bits[1]
                    if #bits > 1 then t = t .. ' (' .. table.concat(bits, ', ', 2) .. ')' end
                    parts[#parts + 1] = t
                end
                table.insert(S.torch_placed, cr.creature_id .. ' ' .. table.concat(parts, ', '))
            end
        end
    end
    S.gen = _G.torchlight_tint and _G.torchlight_tint.gen
    S.ms = (os.clock() - t0) * 1000
    refresh_units()
    log('INFO', string.format('%d layers on %d creatures (%d sets), %d colours; %.1f ms. %s',
        S.layers, S.creatures, S.sets, #groups, S.ms, table.concat(S.placed, ', ')))
    log('INFO', string.format('torches: %d layers on %d creatures%s. %s', S.torch_layers, S.torch_creatures,
        torch_sub and '' or ' (no ' .. TORCH_ID .. ' in the raws)', table.concat(S.torch_placed, ', ')))
    if S.unhidden > 0 then
        log('INFO', string.format('hands under a torch: %d "hide if any shield" conditions now skip the torch', S.unhidden))
    end
end

-- ==========================================
-- POLL: new colours (tint rescan) or a texpos the game moved
-- ==========================================
-- Every handle this file draws with: the lantern colours and the torch.
local function all_handles()
    local hs = {}
    for _, h in ipairs(S.handles or {}) do hs[#hs + 1] = h end
    if S.torch_handle then hs[#hs + 1] = S.torch_handle end
    if S.torch_back_handle then hs[#hs + 1] = S.torch_back_handle end
    if S.torch_mirror_handle then hs[#hs + 1] = S.torch_mirror_handle end
    return hs
end

local function texpos_moved()
    for _, h in ipairs(all_handles()) do
        if dfhack.textures.getTexposByHandle(h) ~= (S.texpos_seen and S.texpos_seen[h]) then return true end
    end
    return false
end

local function note_texpos()
    S.texpos_seen = {}
    for _, h in ipairs(all_handles()) do S.texpos_seen[h] = dfhack.textures.getTexposByHandle(h) end
end

local function poll()
    -- mirrored weapon tiles (hands.lua) the game gave a new texpos
    if hands.repoint() then refresh_units() end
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

-- Live placement of one creature's torch in one hand (this session only,
-- as set_offset). hand: the body part token the status line shows (RH, LH).
-- Returns the id and hand used and how many torch layers that hand now has
-- on the creature (0: none, nothing moved).
function set_torch_offset(creature_id, hand, x, y, size)
    creature_id, hand = creature_id:upper(), hand:upper()
    local key = creature_id .. ':' .. hand
    if size and size > 0 then key = key .. '@' .. size end
    S.live_torch = S.live_torch or {}
    S.live_torch[key] = { x = x, y = y }
    rebuild()
    note_texpos()
    local placed = S.torch_by[creature_id] and S.torch_by[creature_id][hand]
    local n = 0
    if placed then for _ in pairs(placed) do n = n + 1 end end
    return creature_id, hand, n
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
    -- torches: who carries one, in which body part (the hand DF put it in), and its band
    local shields = df.global.world.raws.itemdefs.shields
    for _, u in ipairs(df.global.world.units.active) do
        for _, inv in ipairs(u.inventory) do
            local it = inv.item
            if it:getType() == df.item_type.SHIELD and shields[it:getSubtype()].id == TORCH_ID then
                local cr = df.global.world.raws.creatures.all[u.race]
                local hand = hand_name(cr, inv.body_part_id)
                local placed = S.torch_by and S.torch_by[cr.creature_id] and S.torch_by[cr.creature_id][hand]
                local size = u.body.size_info.size_cur
                local band, off
                if placed then
                    local mins = {}
                    for min in pairs(placed) do mins[#mins + 1] = min end
                    table.sort(mins, function(a, b) return a > b end)
                    for _, min in ipairs(mins) do
                        if size >= min then band, off = min, placed[min]; break end
                    end
                end
                lines[#lines + 1] = string.format('unit %d %s: torch in %s (%s), size_cur %d; %s',
                    u.id, cr.creature_id, hand, df.inv_item_role_type[inv.mode] or tostring(inv.mode), size,
                    not placed and 'no torch layers for that hand'
                    or not band and 'below every band (no torch drawn)'
                    or string.format('band %s at %d,%d', band > 0 and (band .. '+') or 'regular', off.x, off.y))
            end
        end
    end
    return lines
end

-- For the status command: layers, creatures, sets, ms, placements.
function stats()
    return S.layers or 0, S.creatures or 0, S.sets or 0, S.ms or 0, S.placed or {}
end

-- For the status command: torch layers, creatures, placements.
function torch_stats()
    return S.torch_layers or 0, S.torch_creatures or 0, S.torch_placed or {}
end