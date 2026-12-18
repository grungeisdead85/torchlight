--@ module = true
-- internal/torchlight/tint.lua
-- ==========================================
-- TORCHLIGHT: COLOURED LANTERNS (the tint reactions)
-- ==========================================
-- A plain lantern and a dye at the dyer's shop make a lantern of the
-- dye's colour, its own item, in the plain lantern's metal; lights.lua
-- lights it in that colour. Items, reactions and sprites live in the raws,
-- written by objects/make_coloured_lanterns.py:
--   * ITEM_PANTS_TORCHLIGHT_LANTERN_<colour id> and TORCHLIGHT_TINT_<colour
--     id>: one each per vanilla descriptor colour.
--   * ..._SLOT_nn: placeholders for colours other mods add; slot reaction
--     nn makes slot item nn.
--
-- WHY NOTHING IS ADDED AT RUNTIME: a reaction added to the reaction array
-- and still there when DF writes a save corrupts the save (RM's save cycle
-- exists for that). Torchlight has no such cycle, so it only edits fields
-- of reactions and items the raws already made: names, a reagent's
-- reaction class, and building lists. DF re-reads the raws at every world load and this
-- runs again at every map load.
--
-- WHAT RUNS AT MAP LOAD (start):
--   1. Every material with a powder dye (inorganic, plant, creature,
--      builtin) is grouped by its dye colour.
--   2. Every descriptor colour gets one reaction, dye or no dye: a vanilla
--      colour keeps its own reaction as the raws made it (always listed),
--      a colour a mod added takes the next free slot, whose reaction is
--      renamed "tint lantern <colour>" and given the dyer's shop, and whose
--      item is renamed "<colour> lantern". Each reaction's
--      dye reagent is pointed at the readable class "<colour> dye", which
--      is also what DF prints as the reagent in the requirement text.
--   3. Each dye material of a colour gets the class "<colour> dye"
--      (vanilla dyes carry no reaction class at all).
--   4. Slots left over get an empty building list: a reaction with no
--      building appears in no menu (measured in Making Fuel).
--   5. def_colour (lantern subtype -> descriptor colour index) is
--      published for lights.lua, for every assigned colour.
-- Colours beyond the slots are logged and counted in the status command,
-- never dropped silently.
--
-- RUNTIME MATERIALS (watch): RM and its modules inject materials at map
-- load and again after every data cycle (RM's mineral dyes among them, on
-- plant hosts), possibly after this has run, and a data cycle replaces the
-- material objects, which drops the classes added to them. So every
-- WATCH_TICKS the watch compares a cheap signature of the raws (inorganic
-- count, plant count, plant material count) and re-checks one dye material
-- per assigned colour, looked up fresh by index, for its colour and class.
-- Any difference runs the whole assignment again. No material pointer is
-- kept between polls: after a data cycle it could point at freed memory.
-- ==========================================

local CODE_PREFIX = 'TORCHLIGHT_TINT_'
local SLOT_PREFIX = 'TORCHLIGHT_TINT_SLOT_'
local ITEM_PREFIX = 'ITEM_PANTS_TORCHLIGHT_LANTERN_'   -- + colour id, or + SLOT_nn
local DYE_REAGENT = 'dye'                 -- the reagent code the generator writes
local WATCH_TICKS = 300                   -- between two checks for changed dyes

_G.torchlight_tint = _G.torchlight_tint or {}
local S = _G.torchlight_tint

local LOG_FILE = 'torchlight.log'
local function log(typ, msg)
    local f = io.open(LOG_FILE, 'a')
    if not f then return end
    f:write(string.format('[%s] TORCHLIGHT TINT %s | %s\n', os.date('%Y-%m-%d %H:%M:%S'), typ, msg))
    f:close()
end

-- The readable class a dye of this colour carries, e.g. "red dye".
local function class_for(color)
    return color.name .. ' dye'
end

local function has_class(mat, cls)
    for _, s in ipairs(mat.reaction_class) do
        if s.value == cls then return true end
    end
    return false
end

-- (a reaction class is a string pointer: a bare Lua string can't go in)
local function add_class(mat, cls)
    if has_class(mat, cls) then return false end
    local s = df.new('string')
    s.value = cls
    mat.reaction_class:insert('#', s)
    return true
end

-- ==========================================
-- 1. DYE MATERIALS BY COLOUR
-- ==========================================
-- Returns { [colour index] = { material, ... } } and, per colour, where
-- its first dye sits ({ group, index, material index }), so the watch can
-- look it up again by index.
local function dyes_by_colour()
    local raws = df.global.world.raws
    local by, where = {}, {}
    local function take(mat, group, i, j)
        if mat and mat.powder_dye >= 0 then
            local list = by[mat.powder_dye]
            if not list then
                list = {}
                by[mat.powder_dye] = list
                where[mat.powder_dye] = { group, i, j }
            end
            list[#list + 1] = mat
        end
    end
    for i, inorg in ipairs(raws.inorganics.all) do take(inorg.material, 'inorganic', i) end
    for i, plant in ipairs(raws.plants.all) do
        for j, mat in ipairs(plant.material) do take(mat, 'plant', i, j) end
    end
    for i, cre in ipairs(raws.creatures.all) do
        for j, mat in ipairs(cre.material) do take(mat, 'creature', i, j) end
    end
    local builtin = raws.mat_table.builtin
    for i = 0, #builtin - 1 do take(builtin[i], 'builtin', i) end
    return by, where
end

-- The material at a place dyes_by_colour recorded, read fresh (nil if the
-- place no longer exists).
local function material_at(w)
    local raws = df.global.world.raws
    local group, i, j = w[1], w[2], w[3]
    if group == 'inorganic' then
        local inorg = raws.inorganics.all[i]
        return inorg and inorg.material or nil
    elseif group == 'builtin' then
        local b = raws.mat_table.builtin
        return i < #b and b[i] or nil
    end
    local owner = group == 'plant' and raws.plants.all[i] or raws.creatures.all[i]
    if not owner or j >= #owner.material then return nil end
    return owner.material[j]
end

-- A cheap fingerprint of what runtime injection changes.
local function signature()
    local raws = df.global.world.raws
    local plant_mats = 0
    for _, plant in ipairs(raws.plants.all) do plant_mats = plant_mats + #plant.material end
    return string.format('%d/%d/%d', #raws.inorganics.all, #raws.plants.all, plant_mats)
end

-- ==========================================
-- 2. THE TINT REACTIONS IN THE RAWS
-- ==========================================
local function dye_reagent(r)
    for _, rg in ipairs(r.reagents) do
        if rg.code == DYE_REAGENT then return rg end
    end
    return nil
end

-- Gives a reaction the dyer's shop (shown) or no building at all (hidden).
-- The four lists run in parallel, one entry per building.
local function set_shown(r, shown)
    local b = r.building
    b.type:resize(0); b.subtype:resize(0); b.custom:resize(0); b.hotkey:resize(0)
    if shown then
        b.type:insert('#', df.building_type.Workshop)
        b.subtype:insert('#', df.workshop_type.Dyers)
        b.custom:insert('#', -1)
        b.hotkey:insert('#', df.interface_key.NONE)
    end
end

-- ==========================================
-- ASSIGN (map load, and whenever the watch finds the dyes changed)
-- ==========================================
function assign()
    local t0 = os.clock()
    local colors = df.global.world.raws.descriptors.colors
    local by, where = dyes_by_colour()
    S.checks = {}

    -- the tint reactions: vanilla ones by colour id, slots in file order
    local own, slots, all = {}, {}, {}
    for _, r in ipairs(df.global.world.raws.reactions.reactions) do
        local code = r.code
        if code:sub(1, #CODE_PREFIX) == CODE_PREFIX then
            all[#all + 1] = r
            if code:sub(1, #SLOT_PREFIX) == SLOT_PREFIX then
                slots[#slots + 1] = r
            else
                own[code:sub(#CODE_PREFIX + 1)] = r
            end
        end
    end
    table.sort(slots, function(a, b) return a.code < b.code end)

    -- the coloured lantern items, by id
    local defs = {}
    for _, d in ipairs(df.global.world.raws.itemdefs.pants) do
        if d.id:sub(1, #ITEM_PREFIX) == ITEM_PREFIX then defs[d.id] = d end
    end
    S.def_colour = {}

    for ci in pairs(by) do
        if not colors[ci] then
            log('ERROR', string.format('powder dye colour index %d is not a descriptor colour (%d materials)', ci, #by[ci]))
        end
    end

    -- every descriptor colour, in descriptor order (so a world's slot
    -- assignment is stable)
    local used, next_slot = {}, 1
    S.colours, S.dyed, S.own, S.slotted, S.overflow, S.classes = #colors, 0, 0, 0, {}, 0
    S.slots = #slots
    S.assigned = {}
    for ci = 0, #colors - 1 do
        local color = colors[ci]
        local r = own[color.id]
        local slotted = false
        if r then
            S.own = S.own + 1
        elseif next_slot <= #slots then
            r = slots[next_slot]
            next_slot = next_slot + 1
            S.slotted = S.slotted + 1
            slotted = true
        else
            table.insert(S.overflow, color.id)
        end
        if r then
            local cls = class_for(color)
            local rg = dye_reagent(r)
            if rg then
                rg.reaction_class = cls
            else
                log('ERROR', r.code .. ' has no reagent "' .. DYE_REAGENT .. '"')
            end
            -- the item this reaction makes: the colour's own, or the slot's
            local def_id = ITEM_PREFIX .. (slotted and r.code:sub(#CODE_PREFIX + 1) or color.id)
            local def = defs[def_id]
            if def then
                S.def_colour[def.subtype] = ci
            else
                log('ERROR', r.code .. ': no item ' .. def_id)
            end
            if slotted then
                r.name = 'tint lantern ' .. color.name
                if def then
                    def.name = color.name .. ' lantern'
                    def.name_plural = color.name .. ' lanterns'
                end
                set_shown(r, rg ~= nil)
                S.assigned[#S.assigned + 1] = string.format('%s %s', r.code, color.id)
            end
            used[r.code] = true
            if by[ci] then
                S.dyed = S.dyed + 1
                local added = 0
                for _, mat in ipairs(by[ci]) do
                    if add_class(mat, cls) then added = added + 1 end
                end
                S.classes = S.classes + added
                S.checks[#S.checks + 1] = { where = where[ci], colour = ci, class = cls }
            end
        end
    end

    -- slots left over (and a vanilla colour's reaction if a mod removed
    -- the colour): out of every menu
    local hidden = 0
    for _, r in ipairs(all) do
        if not used[r.code] then
            set_shown(r, false)
            hidden = hidden + 1
        end
    end
    S.hidden = hidden
    S.sig = signature()
    S.gen = (S.gen or 0) + 1   -- (lights.lua drops its cached lantern colours when this moves)
    S.ms = (os.clock() - t0) * 1000

    log('INFO', string.format('%d colours (%d with a dye in this world): %d on their own reaction, %d on slots (%d slots), %d over;'
        .. ' %d classes added; %d reactions hidden; %.1f ms.',
        S.colours, S.dyed, S.own, S.slotted, #slots, #S.overflow, S.classes, hidden, S.ms))
    log('INFO', 'slots: ' .. (#S.assigned > 0 and table.concat(S.assigned, ', ') or 'none used'))
    if #S.overflow > 0 then
        log('ERROR', 'no slot left for these colours (raise SLOTS in objects/make_coloured_lanterns.py): '
            .. table.concat(S.overflow, ', '))
    end
end

-- ==========================================
-- WATCH (dyes injected or replaced after start)
-- ==========================================
-- Returns why the assignment is stale, or nil.
local function stale()
    if signature() ~= S.sig then return 'raws changed (' .. S.sig .. ' -> ' .. signature() .. ')' end
    for _, c in ipairs(S.checks or {}) do
        local mat = material_at(c.where)
        if not mat or mat.powder_dye ~= c.colour or not has_class(mat, c.class) then
            return 'a "' .. c.class .. '" material lost its colour or class'
        end
    end
    return nil
end

local function watch()
    local why = stale()
    if why then
        log('INFO', 'rescan: ' .. why)
        assign()
    end
    S.timer = dfhack.timeout(WATCH_TICKS, 'ticks', watch)
end

function start()
    stop()
    assign()
    S.timer = dfhack.timeout(WATCH_TICKS, 'ticks', watch)
end

function stop()
    if S.timer then dfhack.timeout_active(S.timer, nil) end
    S.timer = nil
end

-- For the status command: descriptor colours, colours with a dye, on own
-- reactions, on slots, slots in the raws, overflow ids (a list), reactions
-- hidden.
function stats()
    return S.colours or 0, S.dyed or 0, S.own or 0, S.slotted or 0, S.slots or 0, S.overflow or {}, S.hidden or 0
end
