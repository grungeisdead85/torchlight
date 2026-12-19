-- internal/torchlight/outsiders.lua
-- Lights for units that are not ours: visitors, caravans, diplomats,
-- invaders. DF never gives them our torches or lanterns, so this file does,
-- and tries to make it look as if DF had.
--
-- WHO (decided 2026-12-18): living, sapient (CAN_LEARN), EQUIPS, not a child,
-- not undead, not caged or chained, not fort-controlled (citizens and our
-- tame units are equip.lua's). Each unit is looked at once, the first pass it
-- is seen; the ids are kept in site data, so a reload never rolls again.
--
-- HOW MANY: about one in three, by group, not by unit. A group is the units
-- of one civ first seen in the same pass (a caravan, a wave of invaders, a
-- visitor alone). In a group of 3 or more, round(n / 3) members get a light,
-- never 0. Smaller groups roll each member at 1 in 3. Armed members (holding a
-- WEAPON) are 3x as likely to be picked: guards and soldiers carry the light.
--
-- WHAT: from the civ's own lists (historical_entity.resources, df-structures
-- df.entity.xml), so a civ only carries what it could make:
--   torch    wood from resources.organic.wood (what its wooden gear comes from)
--   lantern  metal from resources.metal.armor ("also instruments, toys, and
--            tools"); a civ with no entry there, like vanilla elves and
--            kobolds, carries torches only
-- A lantern when both hands are full (it hangs from the belt, no hand needed);
-- a torch when a hand is free. If both would do: lantern for the armed, torch
-- for everyone else. Neither possible: nothing.
-- The material is drawn from the list biased toward its first entries. That
-- DF favours the first entries is a GUESS, not read from the exe.
--
-- THE ITEM: ordinary quality, no maker, maker_race the carrier's race (sized
-- for him, and what playing_goblins reads as a lantern's origin). Torch
-- strapped to the upper body as DF straps one (equip.lua THE SWAP then moves
-- it to a hand in the dark); lantern worn on the lower body like pants. It is
-- an ordinary item in his inventory: it drops with his gear. Never deleted,
-- except when it cannot be put in his inventory at all (never handed out).
-- UNTESTED: createItem with no_floor, then moveToInventory, on a non-citizen.
-- ==========================================

local POLL_TICKS = 100        -- one pass every 100 ticks, like equip.lua
local SHARE = 1 / 3           -- the one in three
local ARMED_WEIGHT = 3        -- an armed member's weight when a group picks
local DATA_KEY = 'torchlight_outsiders'

local TORCH_ID = 'ITEM_SHIELD_TORCHLIGHT_TORCH'
local LANTERN_ID = 'ITEM_PANTS_TORCHLIGHT_LANTERN'   -- the plain lantern only, no coloured one
local LANTERN_PREFIX = 'ITEM_PANTS_TORCHLIGHT_LANTERN'

_G.torchlight_outsiders = _G.torchlight_outsiders or { timer = nil }
local S = _G.torchlight_outsiders

local LOG_FILE = 'torchlight.log'
local function log(typ, msg)
    local f = io.open(LOG_FILE, 'a')
    if not f then return end
    f:write(string.format('[%s] TORCHLIGHT OUTSIDERS %s | %s\n', os.date('%Y-%m-%d %H:%M:%S'), typ, msg))
    f:close()
end

-- ==========================================
-- OUR ITEM DEFINITIONS
-- ==========================================
-- Torch and plain lantern subtypes, plus the whole lantern family (to see
-- whether a unit already carries one of ours).
local function find_subtypes()
    S.torch_sub, S.lantern_sub, S.lantern_subs = nil, nil, {}
    for _, d in ipairs(df.global.world.raws.itemdefs.shields) do
        if d.id == TORCH_ID then S.torch_sub = d.subtype end
    end
    for _, d in ipairs(df.global.world.raws.itemdefs.pants) do
        if d.id == LANTERN_ID then S.lantern_sub = d.subtype end
        if d.id:sub(1, #LANTERN_PREFIX) == LANTERN_PREFIX then S.lantern_subs[d.subtype] = true end
    end
end

local function is_our_light(it)
    local t, st = it:getType(), it:getSubtype()
    return (t == df.item_type.SHIELD and st == S.torch_sub)
        or (t == df.item_type.PANTS and S.lantern_subs[st] == true)
end

-- ==========================================
-- WHO IS ELIGIBLE
-- ==========================================
local function eligible(u)
    if not dfhack.units.isActive(u) or dfhack.units.isDead(u) then return false end
    if dfhack.units.isFortControlled(u) or dfhack.units.isCitizen(u, true) then return false end
    if dfhack.units.isBaby(u) or dfhack.units.isChild(u) then return false end
    if dfhack.units.isUndead(u) then return false end
    if u.flags1.caged or u.flags1.chained then return false end
    if u.civ_id < 0 then return false end
    local caste = df.global.world.raws.creatures.all[u.race].caste[u.caste]
    return caste.flags.EQUIPS and caste.flags.CAN_LEARN
end

-- ==========================================
-- WHAT HE HOLDS
-- ==========================================
-- armed: a WEAPON held as Weapon. full: no hand left for a torch, which is
-- every grasping part holding a Weapon-mode item (DF_EQUIPMENT_RULES.md R3),
-- or a weapon that is two-handed for him (R1: size_base <= two_handed).
-- has_light: already carries one of ours (bought, looted, or a reload).
local function inspect(u)
    local armed, held, two_handed, has_light = false, 0, false, false
    for _, inv in ipairs(u.inventory) do
        local it = inv.item
        if is_our_light(it) then has_light = true end
        if inv.mode == df.inv_item_role_type.Weapon then
            held = held + 1
            if it:getType() == df.item_type.WEAPON then
                armed = true
                local def = dfhack.items.getSubtypeDef(it:getType(), it:getSubtype())
                if def and u.body.size_info.size_base <= def.two_handed then two_handed = true end
            end
        end
    end
    local grasps = 0
    for _, p in ipairs(u.body.body_plan.body_parts) do
        if p.flags.GRASP then grasps = grasps + 1 end
    end
    return armed, (two_handed or held >= grasps), has_light
end

-- ==========================================
-- WHAT HIS CIV CAN MAKE
-- ==========================================
-- One material from a material_vec_ref, biased toward its first entries
-- (index = floor(n * r^2)); nil for an empty list.
local function pick_mat(ref)
    local n = #ref.mat_type
    if n == 0 then return nil end
    local i = math.floor(n * math.random() ^ 2)
    if i >= n then i = n - 1 end
    return ref.mat_type[i], ref.mat_index[i]
end

local function civ_lists(civ_id)
    local ent = df.historical_entity.find(civ_id)
    if not ent then return nil, nil end
    local res = ent.resources
    local wood = (#res.organic.wood.mat_type > 0) and res.organic.wood or nil
    local metal = (#res.metal.armor.mat_type > 0) and res.metal.armor or nil
    return wood, metal
end

-- 'torch', 'lantern' or nil, by the rule in the header.
local function choose(u, wood, metal)
    local armed, full, has_light = inspect(u)
    if has_light then return nil, armed end
    local can_torch = wood ~= nil and S.torch_sub ~= nil and not full
    local can_lantern = metal ~= nil and S.lantern_sub ~= nil
    if full then return can_lantern and 'lantern' or nil, armed end
    if can_torch and can_lantern then return armed and 'lantern' or 'torch', armed end
    if can_torch then return 'torch', armed end
    if can_lantern then return 'lantern', armed end
    return nil, armed
end

-- ==========================================
-- HANDING IT OVER
-- ==========================================
local function first_part(u, flag)
    for i, p in ipairs(u.body.body_plan.body_parts) do
        if p.flags[flag] then return i end
    end
    return nil
end

local function give(u, kind, wood, metal)
    local mt, mi, itype, isub, mode, bp
    if kind == 'torch' then
        mt, mi = pick_mat(wood)
        itype, isub = df.item_type.SHIELD, S.torch_sub
        mode, bp = df.inv_item_role_type.Strapped, first_part(u, 'UPPERBODY')
    else
        mt, mi = pick_mat(metal)
        itype, isub = df.item_type.PANTS, S.lantern_sub
        mode, bp = df.inv_item_role_type.Worn, first_part(u, 'LOWERBODY')
    end
    if not mt or not bp then return false end
    local ok, items = pcall(dfhack.items.createItem, u, itype, isub, mt, mi, true)
    local it = ok and items and items[1]
    if not it then
        log('ERROR', string.format('unit %d: %s not created (%s)', u.id, kind, tostring(ok and 'no item' or items)))
        return false
    end
    -- no maker, ordinary quality, sized for the carrier (header: THE ITEM)
    it.maker = -1
    it.masterpiece_event = -1
    it.quality = df.item_quality.Ordinary
    it.maker_race = u.race
    if not dfhack.items.moveToInventory(it, u, mode, bp) then
        dfhack.items.remove(it)
        log('ERROR', string.format('unit %d: %s #%d could not go in the inventory; removed', u.id, kind, it.id))
        return false
    end
    u.flags4.any_texture_must_be_refreshed = true
    local mat = dfhack.matinfo.decode(mt, mi)
    log('INFO', string.format('unit %d (civ %d): given a %s %s #%d', u.id, u.civ_id,
        mat and mat:toString() or '?', kind, it.id))
    S.given = S.given + 1
    return true
end

-- ==========================================
-- PICKING WITHIN A GROUP
-- ==========================================
-- members: { {u=, kind=, armed=}, ... }, all seen this pass, one civ. Only
-- members with a kind can be picked; the count comes from the whole group.
local function pick_group(members, wood, metal)
    local n = #members
    local cands = {}
    for _, m in ipairs(members) do if m.kind then cands[#cands + 1] = m end end
    if #cands == 0 then return end
    if n < 3 then
        for _, m in ipairs(cands) do
            if math.random() < SHARE then give(m.u, m.kind, wood, metal) end
        end
        return
    end
    local k = math.max(1, math.floor(n * SHARE + 0.5))
    for _ = 1, math.min(k, #cands) do
        local total = 0
        for _, m in ipairs(cands) do total = total + (m.armed and ARMED_WEIGHT or 1) end
        local r = math.random() * total
        for i, m in ipairs(cands) do
            r = r - (m.armed and ARMED_WEIGHT or 1)
            if r <= 0 then
                give(m.u, m.kind, wood, metal)
                table.remove(cands, i)
                break
            end
        end
    end
end

-- ==========================================
-- THE PASS
-- ==========================================
local function save()
    dfhack.persistent.saveSiteData(DATA_KEY, { seen = S.seen })
end

local function poll()
    local groups = {}          -- civ id -> list of new members
    local any = false
    for _, u in ipairs(df.global.world.units.active) do
        local key = tostring(u.id)
        if not S.seen[key] and eligible(u) then
            S.seen[key] = true
            any = true
            local g = groups[u.civ_id]
            if not g then g = {}; groups[u.civ_id] = g end
            g[#g + 1] = u
        end
    end
    if not any then return end
    for civ_id, units in pairs(groups) do
        local wood, metal = civ_lists(civ_id)
        local members = {}
        for _, u in ipairs(units) do
            local kind, armed = choose(u, wood, metal)
            members[#members + 1] = { u = u, kind = kind, armed = armed }
        end
        pick_group(members, wood, metal)
    end
    save()
end

local function safe_poll()
    local ok, err = pcall(poll)
    if not ok and err ~= S.last_err then
        S.last_err = err
        log('ERROR', tostring(err))
    end
end

-- ==========================================
-- START, STOP, STATUS
-- ==========================================
function start()
    stop()
    find_subtypes()
    S.given, S.last_err = 0, nil
    local data = dfhack.persistent.getSiteData(DATA_KEY, { seen = {} })
    S.seen = data.seen or {}
    -- forget units the world no longer has (keeps the saved list short)
    local pruned = 0
    for key in pairs(S.seen) do
        if not df.unit.find(tonumber(key)) then S.seen[key] = nil; pruned = pruned + 1 end
    end
    if pruned > 0 then save() end
    safe_poll()
    local function tick()
        safe_poll()
        S.timer = dfhack.timeout(POLL_TICKS, 'ticks', tick)
    end
    S.timer = dfhack.timeout(POLL_TICKS, 'ticks', tick)
end

function stop()
    if S.timer then dfhack.timeout_active(S.timer, nil) end
    S.timer = nil
end

-- For the status: units looked at (saved), lights handed out since load.
function stats()
    local n = 0
    for _ in pairs(S.seen or {}) do n = n + 1 end
    return n, S.given or 0
end
