--@ module = true
-- torchlight.lua
-- ==========================================
-- TORCHLIGHT: THE SWITCHBOARD AND THE BUILDING GRANT
-- ==========================================
-- The one file DFHack can always see (scripts_modinstalled is on the
-- script path in every world). Stage 1 of lighting/PLAN.md: it makes the
-- torch stand available to whatever civ the fort belongs to. The
-- lighting itself comes in later stages.
--
-- WHY HERE, AND WHY GATED (the same layout as Calendar and Ancestry)
-- DFHack registers a script's world-load hook by loading it as a module,
-- and does that for the scripts on its path. scripts_modactive only joins
-- the path once a world with the mod is loaded, too late for that, so
-- this file lives in scripts_modinstalled. DFHack's Lua state outlives
-- worlds, so the hook stays registered in every world loaded afterwards
-- and must decide for itself whether to act: script-manager's
-- get_active_mods() is scoped to the loaded world, so it is the gate.
-- (getModSourcePath is NOT a gate: it answers for every installed mod.)
-- So the mod only ever acts in worlds generated with it in the load
-- order: its torch item and buildings are raws, and exist nowhere else.
--
-- THE GRANT
-- A custom workshop never shows in the build menu unless the fort's civ
-- lists it in its entity raw, workshops.permitted_building_id (building
-- def ids). Raw files can only name one entity at a time
-- ([SELECT_ENTITY]), so a goblin or modded fort would get nothing.
-- Instead the ids are added here, to the fort's civ, at every map load.
-- RM's refinish-module-evaluate-permissions.lua grants module buildings
-- the same way.
--   * Fort civ only: the build menu reads only that civ. The grant lands
--     on its entity RAW, so every civ sharing that raw (every dwarf civ,
--     say) gets it too, which changes nothing in play.
--   * Nothing goes into the save: entity_raw is rebuilt from the raw
--     files on load, and the grant is made again each time.
--   * Building def ids are stable: fixed by the save's raw parse (RM
--     measured: a placed building's custom_type resolves against def.id).
-- The torch REACTION needs no grant: it carries [FORTRESS_MODE_ENABLED]
-- in its raw, which lets the fort run it without a civ permission.
--
-- ONE STATE FOR EVERY COPY OF THIS SCRIPT
-- In play (2026-12-15) the command reported the buildings "already
-- granted" with nothing added on a fresh start, so the grant had run
-- more than once and the command read a later run's record. Inference,
-- not measured: DFHack built this script more than once (a module load
-- at world load, and again when typed as a command), each copy with its
-- own locals, each running the "already up" start below. So the state
-- lives in one global table, _G.torchlight_state, shared by every copy:
-- the grant runs once per map load, and the command reports that run.
-- Each grant is also written to torchlight.log, with how many it added.
--
-- WHAT THE MOD TOUCHES
-- One entry in the fort civ's building permissions, and the renderer
-- hooks of dfhooks_torchlight.dll, started at map load through
-- internal/torchlight/native.lua. One Lua timer, once an in-game hour,
-- reads the clouds (internal/torchlight/sky.lua); no per-frame Lua work.
-- Settings (internal/torchlight/settings.lua) are one set for every
-- world, in dfhack-config/torchlight.json.
-- In a world without this mod nothing here acts, and the DLL draws nothing.
--
-- COMMANDS
--   torchlight        prints whether the mod runs in this world, what was
--                     granted, and what the hook DLL reports. (The settings
--                     window, a later stage, will open from here and from
--                     the torch buildings.)
--   torchlight on     turns the lighting on (it starts on at map load)
--   torchlight off    turns it off, until 'on' or the next map load
--   torchlight set    lists the settings; 'torchlight set <name> <value>'
--                     changes one, shown at once and saved for every world
--   torchlight time   the clock, how far through the day, the sky's colour
--   torchlight cell   how the tile under the mouse is lit, and why (the
--                     DLL's own walk down through open tiles, answered on
--                     its next frame)
--   torchlight force time <hour>|moon <0-100>|clouds <0-100>
--                     pins the time of day, the moon or the cloud cover the
--                     light is worked out from, to compare looks side by
--                     side ('off' after the name lets it go; 'torchlight
--                     force off' lets all go). The game's clock is untouched.
-- ==========================================

local scriptmanager = require('script-manager')
local native = reqscript('internal/torchlight/native')
local settings = reqscript('internal/torchlight/settings')
local sky = reqscript('internal/torchlight/sky')
local lights = reqscript('internal/torchlight/lights')
local equip = reqscript('internal/torchlight/equip')
local outsiders = reqscript('internal/torchlight/outsiders')
local tint = reqscript('internal/torchlight/tint')
local worn = reqscript('internal/torchlight/worn')
local ui = reqscript('internal/torchlight/ui')

local MOD_ID = 'torchlight'   -- must match [ID:...] in info.txt
local HOOK = 'torchlight_switchboard'

local BUILDING_CODES = { 'TORCHLIGHT_STAND', 'TORCHLIGHT_CAMPFIRE' }

-- ==========================================
-- LOG
-- ==========================================
-- One line per event in torchlight.log, in DF's folder. Prints only ever
-- answer the console command below (logging doctrine: everything else
-- goes to the log).
local LOG_FILE = 'torchlight.log'

local function log(typ, subject, msg)
    pcall(function()
        local f = io.open(LOG_FILE, 'a')
        if not f then return end
        f:write(string.format('[%s] TORCHLIGHT %s %s | %s\n',
            os.date('%Y-%m-%d %H:%M:%S'), subject or '-', typ or 'UNTYPED', tostring(msg)))
        f:close()
    end)
end

-- The log is capped (2026-12-18: it had grown over days of play). At each
-- map load, a log over LOG_MAX bytes is moved to torchlight.old.log (the
-- previous one is replaced) and a fresh one begins, so at most about twice
-- LOG_MAX is kept and the last session's lines stay readable. Every module
-- appends to the same file; this is the only place it is trimmed.
local LOG_MAX = 512 * 1024
local LOG_OLD = 'torchlight.old.log'

local function trim_log()
    local f = io.open(LOG_FILE, 'r')
    if not f then return end
    local size = f:seek('end')
    f:close()
    if size and size > LOG_MAX then
        os.remove(LOG_OLD)
        os.rename(LOG_FILE, LOG_OLD)
        log('INFO', 'LOG', string.format('Previous log (%d KB) moved to %s.', size // 1024, LOG_OLD))
    end
end

-- ==========================================
-- RUNNING STATE (shared: ONE STATE FOR EVERY COPY, above)
-- ==========================================
--   active      the mod runs in the loaded world
--   grant       what this map load's grant found and did, for the command
--   grant_runs  how many times the grant has run this map load (1 is right)
_G.torchlight_state = _G.torchlight_state or { active = false, grant = nil, grant_runs = 0 }
local S = _G.torchlight_state

local function mod_active_here()
    local ok, list = pcall(scriptmanager.get_active_mods)
    if not ok or type(list) ~= 'table' then return false end
    for _, m in ipairs(list) do
        if m.id == MOD_ID then return true end
    end
    return false
end

function is_active()
    return S.active
end

-- ==========================================
-- THE GRANT
-- ==========================================
-- Adds the torch stand's def id to the fort civ's entity raw,
-- skipping any already there. Returns a record of what it did; every
-- failure is in the record and the log, never thrown.
local function grant()
    local rec = { civ = nil, raw = nil, buildings = {}, added = 0, errors = {} }

    local civ = df.historical_entity.find(df.global.plotinfo.civ_id)
    if not civ or not civ.entity_raw then
        table.insert(rec.errors, 'no fort civ or entity raw')
        return rec
    end
    rec.civ = civ.id
    rec.raw = civ.entity_raw.code
    local ws = civ.entity_raw.workshops

    local want = {}
    for _, code in ipairs(BUILDING_CODES) do want[code] = true end
    local have = {}
    for _, id in ipairs(ws.permitted_building_id) do have[id] = true end
    for _, def in ipairs(df.global.world.raws.buildings.workshops) do
        if want[def.code] then
            local entry = { code = def.code, id = def.id, added = false }
            if not have[def.id] then
                ws.permitted_building_id:insert('#', def.id)
                have[def.id] = true
                entry.added = true
                rec.added = rec.added + 1
            end
            table.insert(rec.buildings, entry)
            want[def.code] = nil
        end
    end
    for code in pairs(want) do
        table.insert(rec.errors, 'building not in the raws: ' .. code)
    end
    -- Grant the lantern to the fort civ so any civ can forge it from one metal bar.
    -- Two lists take it: the civ's resources.pants_type and its entity raw's
    -- equipment.pants_id. The raw keeps pants_rarity parallel to pants_id
    -- (df-structures), and fortress mode crafts only COMMON entries, so the
    -- lantern gets a rarity too: 0, COMMON (measured 2026-12-18 on
    -- GOBLIN_PLAYABLE, where every pants entry is COMMON and reads 0). Before
    -- this the lantern had no rarity entry, so DF read past the end of
    -- pants_rarity for it (10 ids, 9 rarities). pants_str, the raw's token
    -- text from parsing, is left one short: what format it holds is unknown,
    -- and nothing found reads it after parsing.
    local COMMON = 0
    local lantern_sub
    for _, def in ipairs(df.global.world.raws.itemdefs.pants) do
        if def.id == 'ITEM_PANTS_TORCHLIGHT_LANTERN' then lantern_sub = def.subtype; break end
    end
    if not lantern_sub then
        table.insert(rec.errors, 'item not in the raws: ITEM_PANTS_TORCHLIGHT_LANTERN')
    else
        local function has(vec, v)
            for _, x in ipairs(vec) do if x == v then return true end end
            return false
        end
        local added = false
        local pt = civ.resources.pants_type
        if not has(pt, lantern_sub) then pt:insert('#', lantern_sub); added = true end
        local eq = civ.entity_raw.equipment
        if not has(eq.pants_id, lantern_sub) then
            if #eq.pants_rarity ~= #eq.pants_id then
                table.insert(rec.errors, string.format('pants lists already uneven before the grant: %d ids, %d rarities',
                    #eq.pants_id, #eq.pants_rarity))
            end
            eq.pants_id:insert('#', lantern_sub)
            eq.pants_rarity:insert('#', COMMON)
            added = true
        end
        if added then rec.added = rec.added + 1 end
        table.insert(rec.buildings, { code = 'ITEM_PANTS_TORCHLIGHT_LANTERN', id = lantern_sub, added = added, item = true })
    end
    -- Grant the lantern post (a METAL_MAT tool) the same way, so the forge
    -- offers it in any metal as DF's own tool job.
    pcall(function()
        local sub = nil
        for _, def in ipairs(df.global.world.raws.itemdefs.tools) do
            if def.id == 'ITEM_TOOL_TORCHLIGHT_LANTERN_POST' then sub = def.subtype; break end
        end
        if not sub then
            table.insert(rec.errors, 'item not in the raws: ITEM_TOOL_TORCHLIGHT_LANTERN_POST')
            return
        end
        local function add_unique(vec, v)
            for _, x in ipairs(vec) do if x == v then return false end end
            vec:insert('#', v)
            return true
        end
        local added = false
        if civ.resources and civ.resources.tool_type then
            if add_unique(civ.resources.tool_type, sub) then added = true end
        end
        if civ.entity_raw.equipment and civ.entity_raw.equipment.tool_id then
            if add_unique(civ.entity_raw.equipment.tool_id, sub) then added = true end
        end
        if added then rec.added = rec.added + 1 end
        table.insert(rec.buildings, { code = 'ITEM_TOOL_TORCHLIGHT_LANTERN_POST', id = sub, added = added, item = true })
    end)
    return rec
end

local function describe(rec)
    local parts = {}
    for _, b in ipairs(rec.buildings) do
        table.insert(parts, string.format('%s id %d%s', b.code, b.id, b.added and '' or ' (already there)'))
    end
    return table.concat(parts, ', ')
end

-- ==========================================
-- START AND STOP
-- ==========================================
local function start()
    if S.active then return end
    S.active = true
    S.grant_runs = S.grant_runs + 1
    local ok, rec = pcall(grant)
    if not ok then
        S.grant = { errors = { tostring(rec) }, buildings = {}, added = 0 }
        log('ERROR', 'GRANT', 'The grant failed: ' .. tostring(rec))
        return
    end
    S.grant = rec
    log('INFO', 'GRANT', string.format('Run %d this load. Fort civ %s (%s): %d added. %s', S.grant_runs,
        tostring(rec.civ), tostring(rec.raw), rec.added, describe(rec)))
    for _, e in ipairs(rec.errors) do log('ERROR', 'GRANT', e) end

    -- ---- COLOURED LANTERNS ----
    -- The tint reactions pointed at this world's dye colours (tint.lua).
    -- Gameplay, not lighting, so it runs whether or not the DLL starts.
    local tok, terr = pcall(tint.start)
    if not tok then log('ERROR', 'TINT', 'Tint reactions not set up: ' .. tostring(terr)) end

    -- ---- WORN LANTERNS ----
    -- Lantern layers added to every layered creature's sprites (worn.lua).
    -- After tint, which says which colour each lantern item is.
    local wok, werr = pcall(worn.start)
    if not wok then log('ERROR', 'WORN', 'Worn lanterns not set up: ' .. tostring(werr)) end

    -- ---- THE HOOK DLL ----
    -- Hooked once per session; filled again and turned on at every map load.
    local hok, hres, hwhy = pcall(native.start, { settings.to_dll() })
    S.hook = (hok and hres) and 'asked' or tostring(hok and hwhy or hres)
    log(S.hook == 'asked' and 'INFO' or 'ERROR', 'HOOK', S.hook == 'asked'
        and 'Map handed to the DLL; lighting on (hooks patched on its next frame, once a session).'
        or ('Lighting not started: ' .. S.hook))
    if S.hook == 'asked' then
        pcall(native.set_enabled, true)
        -- the clouds over the fort, read now and once an in-game hour (sky.lua)
        pcall(sky.start, native.set_cover)
        -- the torch stands, listed now and every 10 ticks (lights.lua)
        pcall(lights.start, native.patch_lights)
        -- darkness-driven PickupEquipment for lanterns and torches (equip.lua)
        pcall(equip.start)
        -- lights for some visitors, merchants and invaders, once each (outsiders.lua)
        pcall(outsiders.start)
        -- ensure HUD torch button and live-adjust dock are registered with overlay (ui.lua)
        pcall(ui.ensure_overlay)
    end
end

local function stop()
    if not S.active then return end
    S.active = false
    S.grant = nil
    S.grant_runs = 0
    pcall(ui.close_all)
    pcall(equip.stop)
    pcall(outsiders.stop)
    pcall(tint.stop)
    pcall(worn.stop)
    pcall(sky.stop)
    pcall(lights.stop)
    pcall(native.stop)   -- (the DLL outlives the world: lighting off, the map marked gone)
    log('INFO', 'STOP', 'Map unloaded; stopped.')
end

dfhack.onStateChange[HOOK] = function(sc)
    if sc == SC_MAP_LOADED then
        trim_log()   -- (LOG: the cap)
        if not dfhack.isMapLoaded() then return end
        if df.global.gamemode ~= df.game_mode.DWARF then return end
        if not mod_active_here() then return end
        start()
    elseif sc == SC_MAP_UNLOADED then
        stop()
    end
end

-- Loaded while a fortress is already up (DFHack reloading its scripts):
-- act now instead of waiting for a map load that already happened.
-- start() does nothing if any copy of this script already started.
if dfhack.isMapLoaded() and df.global.gamemode == df.game_mode.DWARF and mod_active_here() then
    start()
end

OVERLAY_WIDGETS = ui.OVERLAY_WIDGETS

-- ==========================================
-- THE COMMAND
-- ==========================================
if dfhack_flags and dfhack_flags.module then
    return
end

if not S.active then
    print('torchlight: not running in this world (no fortress loaded, or the mod is not in its load order).')
    return
end

local args = { ... }
if args[1] == 'ui' or args[1] == 'gui' or args[1] == 'menu' then
    ui.toggle_menu()
    return
elseif args[1] == 'on' or args[1] == 'off' then
    local ok, why = native.set_enabled(args[1] == 'on')
    if not ok then print('torchlight: not changed: ' .. tostring(why)) return end
    log('INFO', 'LIGHT', 'Lighting ' .. args[1] .. ' (typed).')
    print('torchlight: lighting ' .. args[1] .. '.')
    return
elseif args[1] == 'set' then
    local group_filter = nil
    if args[2] and not args[3] then
        for _, g in ipairs(settings.groups()) do
            if g.key == args[2] then group_filter = g.key; break end
        end
    end
    if args[2] and not group_filter then
        local v, why = settings.set(args[2], args[3])
        if not v then print('torchlight: not set: ' .. tostring(why)) return end
        native.send_settings({ settings.to_dll() })
        pcall(lights.refresh)
        if args[2] == 'auto_equip_lights' then pcall(equip.refresh) end
        log('INFO', 'SETTINGS', string.format('%s set to %s.', args[2], tostring(v)))
        print(string.format('torchlight: %s = %s (saved for every world).', args[2], tostring(v)))
        return
    end
    print('torchlight settings (torchlight set <name> <value>, or torchlight set sky|flames|plants|metals):')
    for _, g in ipairs(settings.groups()) do
        if not group_filter or g.key == group_filter then
            print(string.format('  -- %s (%s) --', g.title, g.key))
            for _, e in ipairs(settings.list(g.key)) do
                print(string.format('    %-24s %-6s %s to %s: %s', e.name, tostring(e.value), tostring(e.lo), tostring(e.hi), e.about))
            end
        end
    end
    return
elseif args[1] == 'time' then
    local st, why = native.status()
    if not st then print('torchlight: ' .. tostring(why)) return end
    local cycle = math.max(1, st.cycle_ticks)
    local hour = (st.clock % cycle) / cycle * 24
    local function hm(milli) local h = milli * 24 / 1000; return string.format('%02d:%02d', math.floor(h), math.floor((h % 1) * 60)) end
    print(string.format('torchlight: clock %d; %02d:%02d of a %d tick day and night (sunrise %s, sunset %s today);'
        .. ' daylight %.3f; sky 0x%06X; night 0x%06X, underground 0x%06X.',
        st.clock, math.floor(hour), math.floor((hour % 1) * 60), cycle, hm(st.sunrise_at), hm(st.sunset_at),
        st.daylight_milli / 1000, st.sky_rgb, st.night_rgb, st.under_rgb))
    local cover, words = sky.last()
    print(string.format('  moon %.0f%% full (night 0x%06X new, 0x%06X full); cloud cover %.2f, easing to %.2f (%s).',
        st.moon_milli / 10, st.night_rgb, st.full_rgb, st.cover_now / 1000, st.cover_target / 1000, words or '-'))
    return
elseif args[1] == 'force' then
    local what, value = args[2], args[3]
    if what == 'off' then
        for _, w in ipairs({ 'time', 'moon', 'clouds' }) do native.force(w, -1) end
        print('torchlight: nothing forced.')
        return
    end
    local scale = ({ time = 1000 / 24, moon = 10, clouds = 10 })[what]
    if not scale then print('torchlight: force time <hour>, moon <0-100>, clouds <0-100>, or off.') return end
    local v = -1
    if value ~= 'off' then
        v = tonumber(value)
        if not v then print('torchlight: force ' .. what .. ' needs a number or off.') return end
        v = what == 'time' and math.floor((v % 24) * scale) or math.floor(math.max(0, math.min(100, v)) * scale)
    end
    local ok, why = native.force(what, v)
    if not ok then print('torchlight: ' .. tostring(why)) return end
    log('INFO', 'FORCE', string.format('%s forced to %s.', what, v < 0 and 'off' or tostring(value)))
    print(string.format('torchlight: %s %s.', what, v < 0 and 'no longer forced' or ('forced to ' .. value)))
    return
elseif args[1] == 'worn' then
    -- torchlight worn offset <CREATURE> <x> <y> [<size>]: place the worn
    -- lantern on one creature live (this session only; worn.lua says how a
    -- mod keeps it). <size> places one body band instead of the regular body:
    -- the number the worn lanterns status line shows, e.g. 450000 for the
    -- large ogre (worn.lua, BODY SIZES).
    local size = args[6] and tonumber(args[6]) or nil
    if args[2] == 'offset' and args[3] and tonumber(args[4]) and tonumber(args[5])
        and (args[6] == nil or size) then
        local x, y = tonumber(args[4]), tonumber(args[5])
        local id, sets = worn.set_offset(args[3], x, y, size)
        local which = (size and size > 0) and string.format(' (bodies of size %d and up)', size) or ''
        if sets > 0 then
            print(string.format('torchlight: worn lantern on %s%s at %d,%d (%d sets).', id, which, x, y, sets))
        else
            print(string.format('torchlight: no creature %s has worn lantern layers; nothing moved. The worn lanterns line in `torchlight` lists those that do.', id))
        end
    elseif args[2] == 'torch' then
        -- torchlight worn torch <CREATURE> <HAND> <x> <y> [<size>]: place the
        -- held torch in one hand of one creature live (this session only). HAND
        -- is the body part token the held torches status line shows (RH, LH).
        local tsize = args[7] and tonumber(args[7]) or nil
        if args[3] and args[4] and tonumber(args[5]) and tonumber(args[6]) and (args[7] == nil or tsize) then
            local x, y = tonumber(args[5]), tonumber(args[6])
            local id, hand, n = worn.set_torch_offset(args[3], args[4], x, y, tsize)
            local which = (tsize and tsize > 0) and string.format(' (bodies of size %d and up)', tsize) or ''
            if n > 0 then
                print(string.format('torchlight: torch in %s %s%s at %d,%d.', id, hand, which, x, y))
            else
                print(string.format('torchlight: %s has no torch layers for %s; nothing moved. The held torches line in `torchlight` lists them.', id, hand))
            end
        else
            print('torchlight: usage: torchlight worn torch <CREATURE> <HAND> <x> <y> [<size>]')
        end
    elseif args[2] == 'who' then
        -- torchlight worn who: every lantern wearer and torch carrier, its body
        -- size and band (and for a torch, the hand DF put it in).
        local lines = worn.who()
        if #lines == 0 then print('torchlight: nobody here is wearing a lantern or carrying a torch.') end
        for _, l in ipairs(lines) do print('  ' .. l) end
    else
        print('torchlight: usage: torchlight worn offset <CREATURE> <x> <y> [<size>], torchlight worn torch <CREATURE> <HAND> <x> <y> [<size>], or torchlight worn who')
    end
    return
elseif args[1] == 'cell' then
    local pos = dfhack.gui.getMousePos()
    if not pos then print('torchlight: put the mouse over the map first.') return end
    local serial, why = native.ask_cell(pos.x, pos.y)
    if not serial then print('torchlight: ' .. tostring(why)) return end
    local CLASS = { [0] = 'SKY (lit by the sky)', [1] = 'UNDER (underground level)', [2] = 'COVERED (lit by the sky)' }
    local WHY = { 'a solid tile', 'a tile holding liquid', 'a hidden tile', 'no map block there', 'the walk limit' }
    local tries = 0
    local function answer()
        local a = native.cell_answer(serial)
        if not a then
            tries = tries + 1
            if tries < 30 then dfhack.timeout(1, 'frames', answer)
            else print('torchlight: no answer from the DLL (is the lighting on?).') end
            return
        end
        local ttname = df.tiletype[a.tt] or tostring(a.tt)
        print(string.format('torchlight: column %d,%d from level %d: stopped %d below at level %d, on %s (%s).',
            pos.x, pos.y, pos.z, a.depth, a.z, WHY[a.why] or '?', ttname))
        print(string.format('  outside %s, subterranean %s, hidden %s, liquid %d: %s.',
            (a.des & a.outside) ~= 0 and 'yes' or 'no', (a.des & a.subterranean) ~= 0 and 'yes' or 'no',
            (a.des & a.hidden) ~= 0 and 'yes' or 'no', a.des & a.flow, CLASS[a.class] or '?'))
    end
    answer()
    return
end

print('torchlight: running in this world.')
local g = S.grant
if g then
    print(string.format('  fort civ %s, entity raw %s: grant ran %d time(s) this load, %d added.',
        tostring(g.civ), tostring(g.raw), S.grant_runs, g.added or 0))
    for _, b in ipairs(g.buildings) do
        print(string.format('  %s %s: def id %d%s', b.item and 'item' or 'building', b.code, b.id,
            b.added and ', granted' or ', was already granted'))
    end
    for _, e in ipairs(g.errors) do print('  ERROR: ' .. e) end
end

-- ---- THE HOOK DLL ----
local st, why = native.status()
if not st then
    print('  hook DLL: ' .. tostring(why))
    return
end
print(string.format('  hook DLL: %s; %s; SDL %s; map %s; lighting %s.',
    st.hooked == 1 and ('hooked (' .. st.renderer_class .. ')') or (st.install_failed == 1
        and "REFUSED to hook (see torchlight_hook.log in DF's folder)" or 'not hooked yet'),
    st.change == st.change_done and 'changes taken up' or 'a change waiting',
    st.sdl_ok == 1 and 'found' or 'NOT found', st.map_ready == 1 and 'handed over' or 'NOT handed over',
    st.enabled == 1 and 'on' or 'off'))
print(string.format('  view %d cells, %d open to the sky, %d covered; last frame DF drew %d, %d redrawn here for a change of light.',
    st.screen_cells, st.sky_cells_last, st.covered_cells_last, st.df_cells_last, st.own_cells_last))
print(string.format('  frames %d, lit %d, DF drew the whole view in %d; cells DF drew %d, redrawn here %d; unplanned %d; full redraws %d.',
    st.frames, st.frames_lit, st.full_frames, st.df_cells, st.own_cells, st.unplanned, st.full_redraws))
print(string.format('  %d px tiles; plan %.1f us a frame (%.1f at most); draw %.1f us a lit frame (%.1f at most).',
    st.tile_px_last, st.plans > 0 and st.plan_us_total / st.plans or 0, st.plan_us_max,
    st.frames_lit > 0 and st.draw_us_total / st.frames_lit or 0, st.draw_us_max))
local lcount, lsource = lights.last()
print(string.format('  lights: %d active (%d slots, stands from %s), %d in view, %d cells lit; torch radius %d, colour 0x%06X; fields made %d;'
    .. ' light %.1f us a frame (%.1f at most).',
    lcount or 0, st.light_count, tostring(lsource), st.lights_in_view, st.lit_cells_last, st.torch_radius, st.torch_rgb,
    st.fields_made, st.plans > 0 and st.light_us_total / st.plans or 0, st.light_us_max))
local cnames = { [0] = 'unchecked', [1] = 'supported', [2] = 'UNSUPPORTED (using additive)' }
print(string.format('  bloom: vibrancy %d%%, haze %d%%; custom blend %s.',
    st.bloom_strength or 0, st.haze_strength or 0, cnames[st.bloom_custom_ok] or '?'))
local fcount, ccount = lights.fires()
local lpcount = lights.lampposts()
print(string.format('  fires: %d burning (r%d 0x%06X), %d campfires (r%d 0x%06X), %d lantern posts (r%d 0x%06X).'
    .. ' magma: %d cells in view, its glow reaching %d; radius %d, colour 0x%06X.',
    fcount, st.fire_radius, st.fire_rgb, ccount, st.campfire_radius, st.campfire_rgb,
    lpcount, st.lamppost_radius, st.lamppost_rgb,
    st.magma_cells_last, st.glow_cells_last, st.magma_radius, st.magma_rgb))
local scans, sends, ms_avg, ms_max = lights.cost()
print(string.format('  light list (Lua): %d scans, %d sent; %.2f ms a scan (%.2f at most).',
    scans, sends, ms_avg, ms_max))
local slow_ms, slow_parts, full_ms, full_parts = lights.slowest()
print(string.format('    slowest scan %.1f ms: %s.', slow_ms, slow_parts))
print(string.format('    slowest full rescan %.1f ms: %s.', full_ms, full_parts))
local gfound, gsent, gids = lights.glows()
local pc = lights.plant_counts()
local plabels = { 'tree', 'shrub', 'sapling', 'workshop', 'furniture', 'wall', 'floor', 'item', 'container', 'carried' }
local pparts = {}
for i = 1, 10 do
    pparts[i] = string.format('%s %d(r%d s%d)', plabels[i], pc[i], st.mat_radius[i], st.mat_gain[i])
end
print(string.format('  glowing plants (%d wild found, raws: %s): %s.',
    gfound, gids ~= '' and gids or 'none', table.concat(pparts, ', ')))
local mc, vfound, mids = lights.metal_counts()
local mlabels = { 'vein', 'workshop', 'furniture', 'wall', 'floor', 'item', 'container', 'carried' }
local mparts = {}
for i = 1, 8 do
    mparts[i] = string.format('%s %d(r%d s%d)', mlabels[i], mc[i], st.mat_radius[10 + i], st.mat_gain[10 + i])
end
print(string.format('  glowing metals (%d veins found, raws: %s): %s.',
    vfound, mids ~= '' and mids or 'none', table.concat(mparts, ', ')))
local tcol, tdyed, town, tslot, tslots, tover, thidden = tint.stats()
print(string.format('  coloured lanterns: %d colours (%d with a dye in this world), %d on their own reaction, %d on slots (%d slots), %d slots unused%s.',
    tcol, tdyed, town, tslot, tslots, thidden, #tover > 0 and ('; NO SLOT LEFT for ' .. table.concat(tover, ', ')) or ''))
local wl, wc, ws, wms, wplaced = worn.stats()
print(string.format('  worn lanterns: %d layers on %d creatures (%d sets), built in %.1f ms; %s.',
    wl, wc, ws, wms, #wplaced > 0 and table.concat(wplaced, ', ') or 'none'))
local tl, tc, tplaced = worn.torch_stats()
print(string.format('  held torches: %d layers on %d creatures; %s.',
    tl, tc, #tplaced > 0 and table.concat(tplaced, '; ') or 'none'))
local plnt, ptor = lights.personal()
local ewants, equeued, eup = equip.stats()
print(string.format('  personal lights: %d lanterns (r%d 0x%06X), %d held torches (r%d 0x%06X);'
    .. ' auto-equip mode %d (%d in the dark without one, %d queued, %d squad lights kept for off duty).',
    plnt, st.lantern_radius, st.lantern_rgb, ptor, st.held_torch_radius, st.held_torch_rgb,
    settings.get().auto_equip_lights or 0, ewants, equeued, eup))
local oseen, ogiven = outsiders.stats()
print(string.format('  outsiders: %d looked at in this fort, %d lights handed out since load.', oseen, ogiven))
if st.force_phase >= 0 or st.force_moon >= 0 or st.force_cover >= 0 then
    print(string.format('  FORCED: time %s, moon %s, clouds %s.',
        st.force_phase >= 0 and string.format('%.1f h', st.force_phase * 24 / 1000) or 'free',
        st.force_moon >= 0 and (st.force_moon // 10 .. '%') or 'free',
        st.force_cover >= 0 and (st.force_cover // 10 .. '%') or 'free'))
end