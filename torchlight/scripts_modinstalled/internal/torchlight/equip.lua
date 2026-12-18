--@ module = true
-- internal/torchlight/equip.lua
-- ==========================================
-- TORCHLIGHT: CARRIED LIGHTS THROUGH DF'S OWN EQUIPMENT SYSTEM
-- ==========================================
-- Lanterns (ITEM_PANTS_TORCHLIGHT_LANTERN, and every coloured one,
-- ITEM_PANTS_TORCHLIGHT_LANTERN_<colour>) and torches
-- (ITEM_SHIELD_TORCHLIGHT_TORCH) reach units only through DF's own
-- machinery. Nothing is teleported, no squad data is written, and DF's
-- uniform choices are never overridden.
--
-- WHO GETS WHAT (decided 2026-12-17):
--   * Squads: the player puts a torch or lantern in a squad uniform on
--     DF's Squads > Equip screen (shield slot: torch; pants slot: lantern),
--     exactly as vanilla. DF matches, assigns and fetches it. Torchlight
--     only keeps that same light when the soldier goes off duty (KEEPING A
--     SOLDIER'S LIGHT, below).
--   * Everyone else in clothing mode (civilians, and soldiers off duty
--     whose uniform has no light): darkness queues a free, reachable light
--     through DF's PickupEquipment, the playing_goblins way (THE PICKUP).
--   * A light, once carried, is kept: Torchlight never takes one away.
--   * Not all at once (2026-12-17: every unit in the dark took a lantern
--     on the same pass, so a new lantern was gone before a dyer could
--     claim it): a unit must be in the dark DARK_PASSES passes in a row
--     (a short trip below does not cost a light), and at most
--     QUEUE_PER_PASS pickups are queued across the fort each pass.
--
-- WHAT DF DOES WITH ITS LISTS (measured 2026-12-17, torchlight-squad-probe,
-- unit 6529, squad 128):
--   * u.uniform.cur_uniform 0 is clothing mode (civilians, soldiers off
--     duty), 1 to 3 a squad uniform (on duty, training). DF serves
--     uniforms[cur_uniform]: it fetches what is listed and not carried, and
--     on the switch to clothing mode it dropped a uniform weapon and a
--     uniform torch that uniforms[0] (CLOTHING) did not list.
--   * The Squads > Equip screen, torch chosen as shield type (SHIELD,
--     subtype of the torch): DF picked a free torch, listed it in the
--     position's assigned_items and plotinfo.equipment.items_assigned, and
--     the soldier fetched it at once on duty. Picking a specific item
--     instead is not checked for reach by DF (#2871 sat unreachable).
--   * Going on duty DF rebuilds uniforms[1] from the worn clothing plus the
--     squad's assigned items; the copy from CLOTHING skips SHIELD
--     (FUN_1413e9a20), so a torch in CLOTHING does not follow a soldier on
--     duty unless his uniform has one.
--   * The three fort pools in plotinfo.equipment are items_unmanifested,
--     items_unassigned, items_assigned (0x1423b9d10, 0x1423ba7a8,
--     0x1423bb240; FUN_1404693a0 reads unassigned SHIELD at 0x1423baa30).
--
-- OWNERSHIP (why lights a civilian carries are owned by him):
--   * DF's Squads > Equip screen (FUN_1404693a0) never offers an owned item.
--   * Before ownership was set, a civilian's carried torch (#3152, unowned)
--     ended up in items_assigned for a soldier; after ownership, recreated
--     squads took free torches instead. So a carried light is owned by its
--     carrier, the way DF treats clothing, and freed when no longer carried
--     and no longer wanted. A light in a squad's assigned_items is never
--     owned: it belongs to the squad.
--
-- PLAYING_GOBLINS: training.lua locks cur_uniform to 1 to 3 on non-squad
-- combat slaves; this file only acts on cur_uniform 0, so it never meets
-- them in training.
-- ==========================================

local settings = reqscript('internal/torchlight/settings')
local native = reqscript('internal/torchlight/native')

local POLL_TICKS = 100       -- one pass every 100 ticks
local RETRY_TICKS = 4800     -- an item a unit failed to fetch is passed over this long, for that unit
local EMPTY_CD_TICKS = 600   -- a unit that found nothing to fetch waits this long before looking again
local DARK_PASSES = 3        -- passes in a row in the dark before a unit asks for a light
local QUEUE_PER_PASS = 2     -- pickups queued across the fort in one pass, at most

-- Inventory modes that count as carrying (Hauled is moving it, not using it)
local CARRIED = {}
for _, name in ipairs({ 'Weapon', 'Worn', 'Strapped' }) do CARRIED[df.inv_item_role_type[name]] = true end

_G.torchlight_equip = _G.torchlight_equip or { timer = nil }
local S = _G.torchlight_equip

local LOG_FILE = 'torchlight.log'
local function log(typ, msg)
    local f = io.open(LOG_FILE, 'a')
    if not f then return end
    f:write(string.format('[%s] TORCHLIGHT EQUIP %s | %s\n', os.date('%Y-%m-%d %H:%M:%S'), typ, msg))
    f:close()
end

local function now_ticks()
    return df.global.cur_year * 403200 + df.global.cur_year_tick
end

-- ==========================================
-- OUR ITEMS
-- ==========================================
-- The torch subtype and the lantern family's subtypes (a set: the plain
-- lantern and every coloured one), found once a load from the raws.
local LANTERN_PREFIX = 'ITEM_PANTS_TORCHLIGHT_LANTERN'
local function light_subtypes()
    if S.subs_found then return S.torch_sub, S.lantern_subs end
    S.subs_found = true
    for _, d in ipairs(df.global.world.raws.itemdefs.shields) do
        if d.id == 'ITEM_SHIELD_TORCHLIGHT_TORCH' then S.torch_sub = d.subtype end
    end
    for _, d in ipairs(df.global.world.raws.itemdefs.pants) do
        if d.id:sub(1, #LANTERN_PREFIX) == LANTERN_PREFIX then
            S.lantern_subs = S.lantern_subs or {}
            S.lantern_subs[d.subtype] = true
        end
    end
    return S.torch_sub, S.lantern_subs
end

-- 'torch', 'lantern' or nil.
local function light_kind(it)
    if not it then return nil end
    local t, st = it:getType(), it:getSubtype()
    if t == df.item_type.SHIELD and st == S.torch_sub then return 'torch' end
    if t == df.item_type.PANTS and S.lantern_subs and S.lantern_subs[st] then return 'lantern' end
    return nil
end

-- ==========================================
-- HELPERS ON DF'S LISTS
-- ==========================================
-- uniforms[] is binary-searched by DF (FUN_1400bc210 from FUN_1413e9a20):
-- ids go in sorted ascending.
local function sorted_insert(vec, id)
    for i = 0, #vec - 1 do
        if vec[i] == id then return false end
        if vec[i] > id then vec:insert(i, id); return true end
    end
    vec:insert('#', id)
    return true
end

local function erase_id(vec, id)
    for i = #vec - 1, 0, -1 do if vec[i] == id then vec:erase(i) end end
end

local function has_id(vec, id)
    for _, v in ipairs(vec) do if v == id then return true end end
    return false
end

-- The unit's squad position, or nil.
local function squad_position(u)
    if u.military.squad_id < 0 then return nil end
    local sq = df.squad.find(u.military.squad_id)
    local p = u.military.squad_position
    if not sq or p < 0 or p >= #sq.positions then return nil end
    return sq.positions[p]
end

-- ==========================================
-- WHAT THE FORT HAS CLAIMED
-- ==========================================
-- Every item id some unit is told to wear or fetch, or some squad has
-- assigned: none of these is free to hand out.
local function collect_claimed()
    local claimed = {}
    for _, u in ipairs(df.global.world.units.active) do
        if u.uniform then
            for i = 0, 3 do
                for _, id in ipairs(u.uniform.uniforms[i]) do claimed[id] = true end
            end
            for _, id in ipairs(u.uniform.uniform_pickup) do claimed[id] = true end
        end
    end
    for _, sq in ipairs(df.global.world.squads.all) do
        if sq.entity_id == df.global.plotinfo.group_id then
            for _, sp in ipairs(sq.positions) do
                for _, id in ipairs(sp.equipment.assigned_items) do claimed[id] = true end
            end
        end
    end
    return claimed
end

-- Free lights lying about: { {item, x, y, z}, ... } for one kind.
local function collect_free(kind, claimed)
    local out = {}
    local list = kind == 'torch' and df.global.world.items.other.SHIELD or df.global.world.items.other.PANTS
    for _, it in ipairs(list) do
        if light_kind(it) == kind and not claimed[it.id] then
            local f = it.flags
            if not (f.in_inventory or f.forbid or f.in_job or f.trader or f.hostile or f.in_building
                or f.hidden or f.on_fire or f.removed or f.garbage_collect or f.construction
                or f.dump or f.artifact or f.owned) then
                local x, y, z = dfhack.items.getPosition(it)
                if x then out[#out + 1] = { item = it, x = x, y = y, z = z } end
            end
        end
    end
    return out
end

-- No size check: a lantern hangs from the belt, so any lantern suits any
-- wearer. queue() resizes it to the wearer (maker_race) before DF's pickup
-- job sees it (2026-12-18: a troll-sized lantern was never offered to a
-- goblin, nor a goblin-made one to a troll, while this checked 6:7 sizes).

-- The nearest free light the unit can walk to and has not failed to fetch.
local function nearest(pool, u, upos, claimed, tried, now, kind)
    local best, best_d
    for _, e in ipairs(pool) do
        local it = e.item
        if not claimed[it.id] and (tried[it.id] or 0) <= now then
            local d = (e.x - upos.x) ^ 2 + (e.y - upos.y) ^ 2 + ((e.z - upos.z) * 3) ^ 2
            if (not best_d or d < best_d) and dfhack.maps.canWalkBetween(upos, xyz2pos(e.x, e.y, e.z)) then
                best, best_d = it, d
            end
        end
    end
    return best
end

-- ==========================================
-- DARKNESS
-- ==========================================
-- A unit is in the dark underground, or outdoors at night, or working at
-- a job site underground.
local function in_darkness(u, is_night)
    local des = dfhack.maps.getTileFlags(u.pos)
    if des and (des.subterranean or (is_night and des.outside)) then return true end
    local j = u.job.current_job
    if j and j.pos.x >= 0 then
        local jdes = dfhack.maps.getTileFlags(j.pos)
        if jdes and jdes.subterranean then return true end
    end
    return false
end

-- A unit that can wear clothing and fetch things at all.
local function can_equip(u)
    if not dfhack.units.isCitizen(u) or dfhack.units.isDead(u) then return false end
    if dfhack.units.isBaby(u) or dfhack.units.isChild(u) then return false end
    if u.flags1.caged or u.flags1.chained or not u.uniform then return false end
    return df.global.world.raws.creatures.all[u.race].caste[u.caste].flags.EQUIPS
end

-- ==========================================
-- KEEPING A SOLDIER'S LIGHT (squads)
-- ==========================================
-- A soldier carrying a light his squad assigned him gets that light's id
-- in CLOTHING too, so DF keeps it when he goes off duty instead of
-- dropping it. Going back on duty changes nothing: the uniform still has
-- the light assigned. Returns true if his uniform holds a light at all.
local function keep_squad_light(u, sp)
    local assigned = {}
    for _, id in ipairs(sp.equipment.assigned_items) do assigned[id] = true end
    local has = false
    for id in pairs(assigned) do
        if light_kind(df.item.find(id)) then has = true end
    end
    if not has then return false end
    for _, inv in ipairs(u.inventory) do
        local it = inv.item
        if CARRIED[inv.mode] and assigned[it.id] and light_kind(it) then
            if sorted_insert(u.uniform.uniforms[0], it.id) then
                S.kept = S.kept + 1
                log('INFO', string.format('unit %d: squad light #%d kept in CLOTHING for off duty', u.id, it.id))
            end
        end
    end
    return true
end

-- ==========================================
-- TIDYING CLOTHING
-- ==========================================
-- Our lights listed in a unit's CLOTHING that it neither carries nor is
-- fetching are stale (dropped, taken, or left by an older version of this
-- file): they come out, so DF never sends the unit after them.
local function tidy_clothing(u, carried, picking)
    local cloth = u.uniform.uniforms[0]
    for i = #cloth - 1, 0, -1 do
        local id = cloth[i]
        if not carried[id] and not picking[id] and light_kind(df.item.find(id)) then
            cloth:erase(i)
            log('INFO', string.format('unit %d: stale light #%d taken off CLOTHING', u.id, id))
        end
    end
end

-- A queued light that can no longer be fetched (taken, forbidden, out of
-- reach) comes off the pickup list and CLOTHING; the unit is told to pass
-- it over for RETRY_TICKS.
local function prune_pickups(u, upos, carried, tried, now)
    local pick = u.uniform.uniform_pickup
    for i = #pick - 1, 0, -1 do
        local id = pick[i]
        local it = df.item.find(id)
        if light_kind(it) and u.uniform.cur_uniform == 0 then
            local bad = false
            if carried[id] then
                bad = true                       -- already has it: DF will clear it, but don't wait
            else
                local f = it.flags
                local holder = dfhack.items.getHolderUnit(it)
                if f.forbid or f.dump or f.removed or f.garbage_collect or f.hidden or f.on_fire
                    or f.trader or f.hostile or (holder and holder.id ~= u.id) then
                    bad = true
                elseif upos then
                    local x, y, z = dfhack.items.getPosition(it)
                    bad = not x or not dfhack.maps.canWalkBetween(upos, xyz2pos(x, y, z))
                end
            end
            if bad then
                pick:erase(i)
                if not carried[id] then
                    erase_id(u.uniform.uniforms[0], id)
                    tried[id] = now + RETRY_TICKS
                    log('INFO', string.format('unit %d: light #%d can no longer be fetched; dropped from the pickup', u.id, id))
                end
            end
        end
    end
end

-- ==========================================
-- THE PICKUP (darkness, clothing mode)
-- ==========================================
-- A light goes into CLOTHING (sorted) and uniform_pickup: DF then gives the
-- unit a PickupEquipment job when it is free (measured on non-squad units,
-- playing_goblins 2026-12-02). Lantern first: it leaves both hands free. A
-- torch only if the unit's off hand is free: no shield carried or listed,
-- no two-handed or ranged weapon carried.
local function hands_free(u)
    local size = u.body.size_info.size_cur
    if size <= 0 then size = 6000 end
    local function blocks(it)
        local t = it:getType()
        if t == df.item_type.SHIELD then return true end
        if t == df.item_type.WEAPON then
            local st = it.subtype
            return st.skill_ranged ~= df.job_skill.NONE or st.two_handed > size
        end
        return false
    end
    for _, inv in ipairs(u.inventory) do
        if CARRIED[inv.mode] and blocks(inv.item) then return false end
    end
    for _, id in ipairs(u.uniform.uniforms[0]) do
        local it = df.item.find(id)
        if it and blocks(it) then return false end
    end
    return true
end

local function queue(u, it, claimed, tried, now)
    -- A lantern is sized for its wearer before DF's pickup job sees it, as
    -- playing_goblins does for its slaves and beasts (a troll may have worn
    -- this one last). maker_race is the field DFHack's resize-armor changes.
    if light_kind(it) == 'lantern' and it.maker_race ~= u.race then
        it.maker_race = u.race
    end
    sorted_insert(u.uniform.uniforms[0], it.id)
    if not has_id(u.uniform.uniform_pickup, it.id) then u.uniform.uniform_pickup:insert('#', it.id) end
    claimed[it.id] = true
    tried[it.id] = now + RETRY_TICKS
    S.queued = S.queued + 1
    log('INFO', string.format('unit %d: queued %s #%d', u.id, light_kind(it), it.id))
end

-- ==========================================
-- OWNERSHIP
-- ==========================================
-- Each of our lights: owned by the unit carrying it in clothing mode
-- (CLOTHING lists it), unowned otherwise; never owned while a squad has
-- it assigned.
local function sync_owners(carrier, squad_owned)
    for _, key in ipairs({ 'SHIELD', 'PANTS' }) do
        for _, it in ipairs(df.global.world.items.other[key]) do
            if light_kind(it) then
                local want = not squad_owned[it.id] and carrier[it.id] or nil
                local cur = dfhack.items.getOwner(it)
                if want and (not cur or cur.id ~= want.id) then
                    dfhack.items.setOwner(it, want)
                elseif not want and cur then
                    dfhack.items.setOwner(it, nil)
                end
            end
        end
    end
end

-- ==========================================
-- THE PASS
-- ==========================================
local function poll()
    local torch_sub, lantern_subs = light_subtypes()
    if not torch_sub and not lantern_subs then return end
    local mode = settings.get().auto_equip_lights or 0
    local now = now_ticks()
    local is_night = native.daylight() < 500
    local claimed = collect_claimed()
    local free_lanterns = (mode >= 1 and lantern_subs) and collect_free('lantern', claimed) or {}
    local free_torches = (mode >= 2 and torch_sub) and collect_free('torch', claimed) or {}

    local carrier, squad_owned = {}, {}   -- item id -> unit carrying it in CLOTHING; ids a squad holds
    local budget = QUEUE_PER_PASS
    local dark_now = {}                   -- unit id -> passes in a row in the dark, this pass
    S.dark = 0
    for _, u in ipairs(df.global.world.units.active) do
        if can_equip(u) then
            local carried, picking = {}, {}
            local has_light = false
            for _, inv in ipairs(u.inventory) do
                if CARRIED[inv.mode] then
                    carried[inv.item.id] = true
                    if light_kind(inv.item) then has_light = true end
                end
            end
            for _, id in ipairs(u.uniform.uniform_pickup) do
                picking[id] = true
                if light_kind(df.item.find(id)) then has_light = true end
            end

            -- Squads: the uniform rules; keep its light for off duty.
            local sp = squad_position(u)
            local uniform_light = false
            if sp then
                for _, id in ipairs(sp.equipment.assigned_items) do squad_owned[id] = true end
                uniform_light = keep_squad_light(u, sp)
            end

            tidy_clothing(u, carried, picking)
            for _, id in ipairs(u.uniform.uniforms[0]) do
                if carried[id] then carrier[id] = u end
            end

            -- Darkness: clothing mode only, and not when the uniform holds a light.
            if mode > 0 and u.uniform.cur_uniform == 0 and not uniform_light then
                local x, y, z = dfhack.units.getPosition(u)
                local upos = x and xyz2pos(x, y, z) or nil
                local tried = S.tried[u.id] or {}
                S.tried[u.id] = tried
                prune_pickups(u, upos, carried, tried, now)
                if not has_light and upos and in_darkness(u, is_night) then
                    S.dark = S.dark + 1
                    local passes = (S.dark_passes[u.id] or 0) + 1
                    dark_now[u.id] = passes
                    if passes >= DARK_PASSES and budget > 0 and now >= (S.cd[u.id] or 0) then
                        local it = nearest(free_lanterns, u, upos, claimed, tried, now, 'lantern')
                        if not it and hands_free(u) then
                            it = nearest(free_torches, u, upos, claimed, tried, now, 'torch')
                        end
                        if it then
                            queue(u, it, claimed, tried, now)
                            budget = budget - 1
                        else
                            S.cd[u.id] = now + EMPTY_CD_TICKS
                        end
                    end
                end
            end
        end
    end
    S.dark_passes = dark_now   -- (a unit out of the dark, or lit, starts again from 0)
    sync_owners(carrier, squad_owned)
end

-- ==========================================
-- START, STOP, STATUS
-- ==========================================
-- A failed pass is logged once per message and the timer goes on.
local function safe_poll()
    local ok, err = pcall(poll)
    if not ok and err ~= S.last_err then
        S.last_err = err
        log('ERROR', tostring(err))
    end
end

function start()
    stop()
    S.subs_found, S.torch_sub, S.lantern_subs = nil, nil, nil
    S.cd, S.tried, S.dark_passes = {}, {}, {}
    S.queued, S.kept, S.dark, S.last_err = 0, 0, 0, nil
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

-- A setting changed: look again now.
function refresh()
    S.cd = {}
    safe_poll()
end

-- For the status: units in the dark without a light last pass, lights
-- queued, squad lights kept for off duty (since load).
function stats()
    return S.dark or 0, S.queued or 0, S.kept or 0
end
