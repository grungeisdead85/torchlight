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
--
-- THE SWAP (decided 2026-12-18): a torch is carried on the back in the
-- light and in a hand in the dark; only a torch in a hand gives light
-- (lights.lua). Measured on a goblin first: DF straps a fetched torch to
-- the upper body (Strapped, UB); a torch moved to a free hand by script
-- (body_part_id) stayed there; and when the unit mined, DF itself moved it
-- to the other hand and held it as Weapon (Weapon, RH), the pick taking the
-- first. So: in the dark a torch on a non-grasping part goes to a free
-- grasping part (nothing there but worn clothing); in the light a torch in
-- a hand goes to the UPPERBODY part. No free hand: it stays on the back,
-- unlit. Clothing mode only (cur_uniform 0): on duty a soldier's torch is
-- DF's (squad shield slot).
-- DF'S DRAW AND SHEATHE (read from the 53.18 exe, lighting/DF_EQUIPMENT_RULES.md
-- R9): on passes of its own DF sorts a unit's weapons and shields (the torch
-- is a shield) by whether the unit is READY:
--   * READY (a military profession, or the Mining, Wood Cutting or Hunting
--     labor enabled): every Strapped weapon or shield goes to a free hand as
--     Weapon. A hand is free when it holds no Weapon-mode item.
--   * Not ready: every weapon or shield held as Weapon goes to body part 0
--     (the upper body) as Strapped. Strapped items are left where they are.
-- So the swap holds a torch as Strapped, which DF leaves alone, and a torch
-- DF holds as Weapon belongs to a READY unit: DF draws it again on its next
-- pass whatever we do, so it stays in hand and lit (decided 2026-12-18).
-- Accepted cost: a READY unit whose weapon is two-handed for him (unit
-- size_base <= the weapon's two_handed) fights at half rating with it while
-- the torch is out (R10). Combat only, never work.
-- DF's own moves don't refresh the unit's sprite, so a torch DF moved
-- still drew where it was: a unit whose torch changed body part since the
-- last pass is refreshed here.
-- One pass decides (SWAP_PASSES 1): a pass is 100 ticks, already two game
-- hours at a 1:1 day length; three passes were a quarter of a day.
-- ==========================================

local settings = reqscript('internal/torchlight/settings')
local native = reqscript('internal/torchlight/native')

local POLL_TICKS = 100       -- one pass every 100 ticks
local RETRY_TICKS = 4800     -- an item a unit failed to fetch is passed over this long, for that unit
local EMPTY_CD_TICKS = 600   -- a unit that found nothing to fetch waits this long before looking again
local DARK_PASSES = 3        -- passes in a row in the dark before a unit asks for a light
local SWAP_PASSES = 1        -- passes in a row in the dark (or light) before a torch moves (THE SWAP)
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

-- A sapient unit that is not a citizen but carries gear: playing_goblins'
-- slaves (ours, tame, not citizens, so can_equip skips them) and every
-- outsider (visitors, merchants, invaders; outsiders.lua gives some of them
-- lights). Their gear is their own, so only THE SWAP is done for them: no
-- fetching, no clothing tidying, no ownership. Read from DF's own flags, so
-- playing_goblins need not be loaded.
local function can_swap_only(u)
    if dfhack.units.isCitizen(u) or dfhack.units.isDead(u) then return false end
    if dfhack.units.isBaby(u) or dfhack.units.isChild(u) then return false end
    if u.flags1.caged or u.flags1.chained or not u.uniform then return false end
    local caste = df.global.world.raws.creatures.all[u.race].caste[u.caste]
    return caste.flags.EQUIPS and caste.flags.CAN_LEARN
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
-- torch only if no shield is carried or listed: a shield takes the hand a
-- torch would use (DF_EQUIPMENT_RULES.md R8, R9). No test on weapons: DF never
-- refuses a second item beside one, two-handed or ranged (R4), and whether a
-- hand is really free is decided when the torch is drawn (THE SWAP, part_free;
-- DF's own draw for READY units).
local function hands_free(u)
    local function blocks(it)
        -- (the torch is a SHIELD too: a torch the unit has is not a blocker)
        return it:getType() == df.item_type.SHIELD and light_kind(it) ~= 'torch'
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
-- THE SWAP (header: hand in the dark, back in the light)
-- ==========================================
-- A grasping part is free when nothing but worn clothing sits on it.
local function part_free(u, bp)
    for _, inv in ipairs(u.inventory) do
        if inv.body_part_id == bp and inv.mode ~= df.inv_item_role_type.Worn then return false end
    end
    return true
end

local function swap_torch(u, dark)
    local inv
    for _, e in ipairs(u.inventory) do
        if CARRIED[e.mode] and light_kind(e.item) == 'torch' then inv = e; break end
    end
    if not inv then S.swap[u.id] = nil; S.torch_bp[u.id] = nil; return end
    local parts = u.body.body_plan.body_parts
    local bp = inv.body_part_id
    -- the torch moved since the last pass (DF moved it): redraw the unit
    if S.torch_bp[u.id] and S.torch_bp[u.id] ~= bp then u.flags4.any_texture_must_be_refreshed = true end
    S.torch_bp[u.id] = bp
    local in_hand = bp >= 0 and bp < #parts and parts[bp].flags.GRASP
    if dark == in_hand then S.swap[u.id] = nil; return end     -- already where it belongs
    -- Held as Weapon means DF drew it, which only happens to a READY unit's
    -- torch (header: DF's draw and sheathe). It stays out; DF straps it again
    -- itself if the unit stops being READY.
    if inv.mode == df.inv_item_role_type.Weapon then S.swap[u.id] = nil; return end
    local n = (S.swap[u.id] or 0) + 1
    S.swap[u.id] = n
    if n < SWAP_PASSES then return end
    S.swap[u.id] = nil
    local want_flag = dark and 'GRASP' or 'UPPERBODY'
    for i, part in ipairs(parts) do
        if part.flags[want_flag] and (not dark or part_free(u, i)) then
            inv.body_part_id = i
            inv.mode = df.inv_item_role_type.Strapped      -- (header: held as Strapped)
            S.torch_bp[u.id] = i
            u.flags4.any_texture_must_be_refreshed = true
            S.swapped = S.swapped + 1
            log('INFO', string.format('unit %d: torch #%d to %s (%s)', u.id, inv.item.id, part.token,
                dark and 'in the dark' or 'in the light'))
            return
        end
    end
    -- (no free hand in the dark: the torch stays on the back, unlit)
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
    -- Dark outdoors whenever the sky is below full day: dusk and dawn too, when
    -- glows already show (user, 2026-12-18). The DLL's daylight is exactly
    -- 1000 only in full day (daylight_at: smoothsteps reach 1).
    local is_night = native.daylight() < 1000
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

            -- The torch: in a hand in the dark, on the back in the light (THE SWAP).
            if u.uniform.cur_uniform == 0 then swap_torch(u, in_darkness(u, is_night)) end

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
        elseif can_swap_only(u) and u.uniform.cur_uniform == 0 then
            -- Tame non-citizens (slaves): the torch from their own uniform goes
            -- to a hand in the dark and to the back in the light (THE SWAP).
            swap_torch(u, in_darkness(u, is_night))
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
    S.cd, S.tried, S.dark_passes, S.swap, S.torch_bp = {}, {}, {}, {}, {}
    S.queued, S.kept, S.dark, S.swapped, S.last_err = 0, 0, 0, 0, nil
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
