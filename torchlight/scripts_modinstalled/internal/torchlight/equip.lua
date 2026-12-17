--@ module = true
-- internal/torchlight/equip.lua
-- ==========================================
-- TORCHLIGHT: DARKNESS-DRIVEN NATIVE PICKUPEQUIPMENT
-- ==========================================
-- Motivates citizens who enter darkness (subterranean tiles, underground
-- jobs, or outdoors at night) to fetch a belt lantern or fallback off-hand
-- torch through DF's native PickupEquipment job, with zero inventory
-- teleporting.
--
-- ENGINE INVARIANTS (DF 53.17, 0x1413E9A20):
--   * cur_uniform == 0 (CLOTHING) strips only WEAPON (0x18), QUIVER (0x3e),
--     AMMO (0x27) and noble symbol artifacts; PANTS (0x3c) and SHIELD (0x1b)
--     remain in CLOTHING across future pickup_flags.update refreshes.
--   * LAB_1413eb096 binary-searches u.uniform.uniforms[cur_uniform], so
--     every inserted item ID is kept sorted ascending in CLOTHING.
--   * Over-clothing squads (replace_clothing == false) automatically keep
--     ITEM_PANTS belt lanterns from CLOTHING; replace_clothing squads are
--     skipped so Torchlight never fights military uniforms.
-- ==========================================

local settings = reqscript('internal/torchlight/settings')
local native = reqscript('internal/torchlight/native')

local POLL_TICKS = 100
local EQUIP_CD = 1200
local RETRY_TTL = 4800

local SKIP_JOBS = {}
for _, name in ipairs({
    'PickupEquipment', 'Dig', 'CarveTrack', 'FellTree', 'Hunt',
    'Rest', 'RecoverWounded', 'Sleep', 'Eat', 'Drink', 'DrinkItem',
    'DrinkBlood', 'TrainAnimal', 'TrainWarAnimal', 'TrainHuntingAnimal',
}) do
    if df.job_type[name] ~= nil then SKIP_JOBS[df.job_type[name]] = true end
end

_G.torchlight_equip = _G.torchlight_equip or {
    timer = nil, wants = {}, cd = {}, tried = {}, queued = 0, upgraded = 0,
}
local S = _G.torchlight_equip

local function now_ticks()
    return df.global.cur_year * 403200 + df.global.cur_year_tick
end

local function light_subtypes()
    if S.defs_checked then return S.torch_sub, S.lantern_sub end
    S.defs_checked = true
    pcall(function()
        for _, d in ipairs(df.global.world.raws.itemdefs.shields) do
            if d.id == 'ITEM_SHIELD_TORCHLIGHT_TORCH' then S.torch_sub = d.subtype; break end
        end
    end)
    pcall(function()
        for _, d in ipairs(df.global.world.raws.itemdefs.pants) do
            if d.id == 'ITEM_PANTS_TORCHLIGHT_LANTERN' then S.lantern_sub = d.subtype; break end
        end
    end)
    return S.torch_sub, S.lantern_sub
end

local function is_our_torch(it, torch_sub)
    return torch_sub ~= nil and it ~= nil and it:getType() == df.item_type.SHIELD and it:getSubtype() == torch_sub
end

local function is_our_lantern(it, lantern_sub)
    return lantern_sub ~= nil and it ~= nil and it:getType() == df.item_type.PANTS and it:getSubtype() == lantern_sub
end

local function caste_equips(u)
    local ok, eq = pcall(function()
        return df.global.world.raws.creatures.all[u.race].caste[u.caste].flags.EQUIPS
    end)
    return ok and eq == true
end

-- Strict 6:7 adultsize check matching DF's species clothing fit.
local function pants_fit_unit(it, u)
    local ok_mr, mr = pcall(function() return it:getMakerRace() end)
    if not ok_mr or mr == nil or mr < 0 or mr == u.race then return true end
    local crs = df.global.world.raws.creatures.all
    local cr_i, cr_u = crs[mr], crs[u.race]
    if not cr_i or not cr_u then return false end
    local si, su = cr_i.adultsize or 0, cr_u.adultsize or 0
    if si <= 0 or su <= 0 then return false end
    local lo, hi = math.min(si, su), math.max(si, su)
    return (lo * 7) > (hi * 6)
end

local function squad_replaces_clothing(u)
    local sq_id = u.military and u.military.squad_id or -1
    if sq_id < 0 then return false end
    local sq = df.squad.find(sq_id)
    local pos_idx = u.military.squad_position or -1
    if not sq or pos_idx < 0 or pos_idx >= #sq.positions then return false end
    local sp = sq.positions[pos_idx]
    local ok, rep = pcall(function()
        if sp.flags and sp.flags.replace_clothing ~= nil then return sp.flags.replace_clothing end
        if sp.uniform_flags and sp.uniform_flags.replace_clothing ~= nil then
            return sp.uniform_flags.replace_clothing
        end
        return false
    end)
    return ok and rep == true
end

-- Sorted ascending insert into CLOTHING (required by 0x1413E9A20 binary search).
local function sorted_insert_unique(vec, id)
    local n = #vec
    for i = 0, n - 1 do
        local v = vec[i]
        if v == id then return end
        if v > id then vec:insert(i, id); return end
    end
    vec:insert('#', id)
end

local function queue_pickup(u, item_id)
    local unif = u.uniform
    if not unif then return end
    sorted_insert_unique(unif.uniforms.CLOTHING, item_id)
    local pick = unif.uniform_pickup
    for _, id in ipairs(pick) do if id == item_id then return end end
    pick:insert('#', item_id)
end

local function drop_from_clothing(u, item_id)
    local unif = u.uniform
    if not unif then return end
    local cloth = unif.uniforms.CLOTHING
    for i = #cloth - 1, 0, -1 do if cloth[i] == item_id then cloth:erase(i) end end
    local pick = unif.uniform_pickup
    for i = #pick - 1, 0, -1 do if pick[i] == item_id then pick:erase(i) end end
    local in_inv = false
    for _, inv in ipairs(u.inventory) do
        if inv.item.id == item_id then in_inv = true; break end
    end
    if in_inv then
        for _, id in ipairs(unif.uniform_drop) do if id == item_id then return end end
        unif.uniform_drop:insert('#', item_id)
    end
end

local function root_holder_unit(it)
    local cur = it
    for _ = 1, 8 do
        if not cur then return nil end
        local h = dfhack.items.getHolderUnit(cur)
        if h then return h end
        cur = dfhack.items.getContainer(cur)
    end
    return nil
end

-- Prunes only stale/wedged pickups belonging to our torch or belt lantern items.
local function prune_stale(u, upos, torch_sub, lantern_sub)
    local unif = u.uniform
    if not unif or #unif.uniform_pickup == 0 then return end
    local in_inv = {}
    for _, inv in ipairs(u.inventory) do in_inv[inv.item.id] = true end
    local pick = unif.uniform_pickup
    local drop_cloth = {}
    for i = #pick - 1, 0, -1 do
        local id = pick[i]
        local it = df.item.find(id)
        local ours = is_our_torch(it, torch_sub) or is_our_lantern(it, lantern_sub)
        if ours then
            local stale = false
            if in_inv[id] then
                stale = true
            else
                local f = it.flags
                local ok_d, dmp = pcall(function() return f.dump end)
                if f.forbid or (ok_d and dmp) or f.removed or f.garbage_collect
                    or f.hidden or f.on_fire or f.trader or f.hostile
                    or (is_our_lantern(it, lantern_sub) and not pants_fit_unit(it, u)) then
                    stale = true
                else
                    local h = root_holder_unit(it)
                    if h and h.id ~= u.id then
                        stale = true
                    elseif upos then
                        local ix, iy, iz = dfhack.items.getPosition(it)
                        if not ix or not dfhack.maps.canWalkBetween(upos, xyz2pos(ix, iy, iz)) then
                            stale = true
                        end
                    end
                end
            end
            if stale then
                pick:erase(i)
                if not in_inv[id] then drop_cloth[id] = true end
            end
        end
    end
    if next(drop_cloth) then
        local cloth = unif.uniforms.CLOTHING
        for i = #cloth - 1, 0, -1 do
            if drop_cloth[cloth[i]] then cloth:erase(i) end
        end
    end
end

local function collect_claimed()
    local claimed = {}
    local our_civ = df.global.plotinfo.civ_id
    for _, c in ipairs(df.global.world.units.active) do
        if c.civ_id == our_civ and not dfhack.units.isDead(c) and c.uniform then
            pcall(function()
                for _, id in ipairs(c.uniform.uniform_pickup) do claimed[id] = true end
                for _, vec in pairs(c.uniform.uniforms) do
                    for _, id in ipairs(vec) do claimed[id] = true end
                end
            end)
        end
    end
    return claimed
end

local function collect_free_items(other_key, sub, claimed)
    local out = {}
    if not sub then return out end
    local list = df.global.world.items.other[other_key]
    if not list then return out end
    for _, it in ipairs(list) do
        if it:getSubtype() == sub and not claimed[it.id] then
            local f = it.flags
            if not (f.in_inventory or f.forbid or f.in_job or f.trader or f.hostile
                or f.in_building or f.hidden or f.on_fire or f.removed
                or f.garbage_collect or f.construction) then
                local ok_d, dmp = pcall(function() return f.dump end)
                local ok_a, art = pcall(function() return f.artifact end)
                local ok_o, owner = pcall(dfhack.items.getOwner, it)
                if not (ok_d and dmp) and not (ok_a and art) and not (ok_o and owner ~= nil) then
                    local ix, iy, iz = dfhack.items.getPosition(it)
                    if ix then out[#out + 1] = { item = it, x = ix, y = iy, z = iz } end
                end
            end
        end
    end
    return out
end

local function pick_nearest(pool, u, upos, claimed, tried, now, check_pants_fit)
    local best, best_d
    for _, entry in ipairs(pool) do
        local it = entry.item
        if not claimed[it.id] and (not tried or (tried[it.id] or 0) <= now) then
            if not check_pants_fit or pants_fit_unit(it, u) then
                local d = (entry.x - upos.x)^2 + (entry.y - upos.y)^2 + ((entry.z - upos.z) * 3)^2
                if (not best_d or d < best_d)
                    and dfhack.maps.canWalkBetween(upos, xyz2pos(entry.x, entry.y, entry.z)) then
                    best, best_d = it, d
                end
            end
        end
    end
    return best
end

local function in_darkness(u, is_night)
    local ok, dark = pcall(function()
        local des = dfhack.maps.getTileFlags(u.pos)
        if des then
            if des.subterranean then return true end
            if is_night and des.outside then return true end
        end
        local j = u.job.current_job
        if j and j.pos.x >= 0 then
            local jdes = dfhack.maps.getTileFlags(j.pos)
            if jdes and jdes.subterranean then return true end
        end
        return false
    end)
    return ok and dark == true
end

local function poll()
    local mode = settings.get().auto_equip_lights or 0
    if mode <= 0 then return end
    local torch_sub, lantern_sub = light_subtypes()
    if not lantern_sub and not (mode >= 2 and torch_sub) then return end

    local now = now_ticks()
    local is_night = native.daylight() < 500
    local claimed = collect_claimed()
    local free_lanterns = collect_free_items('PANTS', lantern_sub, claimed)
    local free_torches = mode >= 2 and collect_free_items('SHIELD', torch_sub, claimed) or {}
    local have_stock = #free_lanterns > 0 or #free_torches > 0

    local r_haul = df.inv_item_role_type.Hauled
    local t_wep, t_shd = df.item_type.WEAPON, df.item_type.SHIELD
    local none_sk = df.job_skill.NONE

    for _, u in ipairs(df.global.world.units.active) do
        if dfhack.units.isCitizen(u) and not dfhack.units.isDead(u)
            and u.profession ~= df.profession.BABY and u.profession ~= df.profession.CHILD
            and not u.flags1.caged and not u.flags1.chained
            and (u.counters.unconscious or 0) <= 0 and (u.counters.webbed or 0) < 10
            and (u.counters2.paralysis or 0) < 100
            and u.uniform and u.uniform.cur_uniform == 0
            and caste_equips(u) then

            -- Track darkness exposure even before stock exists, so citizens remember.
            if not S.wants[u.id] and in_darkness(u, is_night) then
                S.wants[u.id] = true
            end

            local ux, uy, uz = dfhack.units.getPosition(u)
            local upos = ux and xyz2pos(ux, uy, uz) or nil
            prune_stale(u, upos, torch_sub, lantern_sub)

            if have_stock and S.wants[u.id] and upos and now >= (S.cd[u.id] or 0)
                and not (u.health and u.health.flags and u.health.flags.should_not_move)
                and not squad_replaces_clothing(u) then
                local j = u.job.current_job
                if not (j and SKIP_JOBS[j.job_type]) then
                    local tried = S.tried[u.id]
                    local has_lantern, torch_id, hands_busy = false, nil, false
                    local u_size = u.body.size_info.size_cur
                    if u_size <= 0 then u_size = 6000 end

                    local function inspect(it)
                        if is_our_lantern(it, lantern_sub) then
                            has_lantern = true
                        elseif is_our_torch(it, torch_sub) then
                            torch_id = it.id
                        else
                            local t = it:getType()
                            if t == t_shd then
                                hands_busy = true
                            elseif t == t_wep then
                                local st = it.subtype
                                local ok_r, sr = pcall(function() return st and st.skill_ranged end)
                                local ok_th, th = pcall(function() return st and st.two_handed end)
                                if (ok_r and type(sr) == 'number' and sr >= 0 and sr ~= none_sk)
                                    or (ok_th and type(th) == 'number' and th > u_size) then
                                    hands_busy = true
                                end
                            end
                        end
                    end

                    for _, inv in ipairs(u.inventory) do
                        if inv.mode ~= r_haul then
                            if tried and tried[inv.item.id] then tried[inv.item.id] = nil end
                            inspect(inv.item)
                        end
                    end
                    for _, id in ipairs(u.uniform.uniform_pickup) do
                        local it = df.item.find(id)
                        if it then inspect(it) end
                    end

                    if not has_lantern then
                        local pick_l = #free_lanterns > 0
                            and pick_nearest(free_lanterns, u, upos, claimed, tried, now, true) or nil
                        if pick_l then
                            if torch_id then
                                drop_from_clothing(u, torch_id)
                                S.upgraded = (S.upgraded or 0) + 1
                            end
                            queue_pickup(u, pick_l.id)
                            claimed[pick_l.id] = true
                            if not tried then tried = {}; S.tried[u.id] = tried end
                            tried[pick_l.id] = now + RETRY_TTL
                            S.queued = (S.queued or 0) + 1
                            S.cd[u.id] = now + EQUIP_CD
                        elseif mode >= 2 and not torch_id and not hands_busy
                            and #free_torches > 0
                            and (u.military and u.military.squad_id or -1) < 0
                            and not (u.status and u.status.labors and u.status.labors[df.unit_labor.HUNT]) then
                            local pick_t = pick_nearest(free_torches, u, upos, claimed, tried, now, false)
                            if pick_t then
                                queue_pickup(u, pick_t.id)
                                claimed[pick_t.id] = true
                                if not tried then tried = {}; S.tried[u.id] = tried end
                                tried[pick_t.id] = now + RETRY_TTL
                                S.queued = (S.queued or 0) + 1
                                S.cd[u.id] = now + EQUIP_CD
                            else
                                S.cd[u.id] = now + EQUIP_CD
                            end
                        else
                            S.cd[u.id] = now + EQUIP_CD
                        end
                    end
                end
            end
        end
    end
end

function start()
    stop()
    S.defs_checked, S.torch_sub, S.lantern_sub = nil, nil, nil
    S.wants, S.cd, S.tried = {}, {}, {}
    S.queued, S.upgraded = 0, 0
    pcall(poll)
    local function tick()
        pcall(poll)
        S.timer = dfhack.timeout(POLL_TICKS, 'ticks', tick)
    end
    S.timer = dfhack.timeout(POLL_TICKS, 'ticks', tick)
end

function stop()
    if S.timer then dfhack.timeout_active(S.timer, nil) end
    S.timer = nil
end

function refresh()
    S.cd = {}
    pcall(poll)
end

function stats()
    local n = 0
    for _ in pairs(S.wants or {}) do n = n + 1 end
    return n, S.queued or 0, S.upgraded or 0
end