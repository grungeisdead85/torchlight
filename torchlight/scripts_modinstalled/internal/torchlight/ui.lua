--@ module = true
-- internal/torchlight/ui.lua
-- ==========================================
-- TORCHLIGHT: SETTINGS WINDOW & HUD BUTTON (STAGE 8)
-- ==========================================
--   1. ButtonOverlay (torchlight.button): compact frameless [TL] button on the
--      left edge below "View all alerts" and above "ALERT". Left-click toggles
--      the settings window; right-click toggles lighting ON/OFF directly.
--   2. TorchlightMenuScreen: tabbed live slider window sized to show every
--      setting in each tab at once (with working wheel/scrollbar when resized
--      smaller), season-accurate Time/Moon/Clouds preview controls, and a
--      2-line wrapped tooltip bar.
-- ==========================================

local gui = require('gui')
local widgets = require('gui.widgets')
local overlay = require('plugins.overlay')

local settings = reqscript('internal/torchlight/settings')
local native = reqscript('internal/torchlight/native')
local lights = reqscript('internal/torchlight/lights')
local equip = reqscript('internal/torchlight/equip')

_G.torchlight_ui = _G.torchlight_ui or {
    menu = nil,
    tab = 'sky',
    overlay_ready = false,
}
local U = _G.torchlight_ui

local function is_mod_active()
    return _G.torchlight_state ~= nil and _G.torchlight_state.active == true
end

local function lmb_down()
    local ok, d = pcall(function() return df.global.enabler.mouse_lbut_down end)
    if not ok or not d then return false end
    return d == true or (type(d) == 'number' and d ~= 0)
end

local function global_mouse_x()
    local ok, gx = pcall(function() return df.global.gps.mouse_x end)
    if ok and type(gx) == 'number' and gx >= 0 then return gx end
    return nil
end

local function format_val(e, v)
    if e.name == 'auto_equip_lights' then
        local tag = ({ [0] = 'Off', [1] = 'Lnt', [2] = 'All' })[math.floor(v + 0.5)] or tostring(v)
        return string.format('%d %s', math.floor(v + 0.5), tag)
    end
    if e.step < 1 then
        if v < 1 then return string.format('%.2f', v) end
        return string.format('%.1f', v)
    end
    return tostring(math.floor(v + 0.5))
end

local function snap_val(e, raw)
    local step = e.step
    if e.name == 'day_length' and raw < 1 then step = 0.05 end
    local v = math.floor(raw / step + 0.5) * step
    if step < 1 then v = math.floor(v * 100 + 0.5) / 100 end
    return math.max(e.lo, math.min(e.hi, v))
end

local function step_val(e, cur, dir, big)
    local step = e.step
    if e.name == 'day_length' then
        if cur < 1 or (cur == 1 and dir < 0) then step = 0.05
        elseif cur >= 5 then step = 1
        else step = 0.25 end
    elseif e.name == 'dusk_hours' then
        step = 0.25
    end
    if big then step = step * 5 end
    local v = cur + dir * step
    if step < 1 then v = math.floor(v * 100 + 0.5) / 100 end
    return math.max(e.lo, math.min(e.hi, v))
end

local function apply_live(name, val, commit)
    local nv, crossed = settings.set_live(name, val)
    if not nv then return false end
    native.send_settings({ settings.to_dll() })
    if crossed or name == 'auto_equip_lights' then
        pcall(lights.refresh)
        if name == 'auto_equip_lights' then pcall(equip.refresh) end
    end
    if commit then settings.flush() end
    return true
end

local function lighting_is_on()
    local st = native.status()
    return st ~= nil and st.enabled == 1
end

local function toggle_lighting()
    native.set_enabled(not lighting_is_on())
end

local function fit_text(s, w)
    if #s > w then return s:sub(1, w) end
    return s .. string.rep(' ', w - #s)
end

local function wrap_lines(text, width, max_lines)
    local lines, cur = {}, ''
    for word in text:gmatch('%S+') do
        if cur == '' then
            cur = word
        elseif #cur + 1 + #word <= width then
            cur = cur .. ' ' .. word
        else
            lines[#lines + 1] = cur
            if #lines >= max_lines then return lines end
            cur = word
        end
    end
    if cur ~= '' and #lines < max_lines then lines[#lines + 1] = cur end
    return lines
end

-- ==========================================
-- SLIDER LIST WIDGET
-- ==========================================
local SliderList = defclass(SliderList, widgets.Widget)
SliderList.ATTRS{
    on_hover = DEFAULT_NIL,
}

function SliderList:init()
    self.rows = {}
    self.scroll = 0
    self.hover_idx = nil
    self.drag_idx = nil
end

function SliderList:body_size()
    local fb = self.frame_body or self.frame_rect
    if fb then return fb.width, fb.height end
    return 70, 20
end

function SliderList:set_rows(rows)
    self.rows = rows or {}
    local _, h = self:body_size()
    local max_s = math.max(0, #self.rows - h)
    if self.scroll > max_s then self.scroll = max_s end
    self.drag_idx = nil
end

function SliderList:layout_cols(w, h)
    local has_sb = #self.rows > h
    local usable = has_sb and (w - 2) or w
    -- label(22) ' ' '-' track '+' ' ' val(6)
    local label_x, label_w = 0, 22
    local val_w = 6
    local val_x = usable - val_w
    local plus_x = val_x - 2
    local minus_x = label_x + label_w + 1
    local bar_x1 = minus_x + 1
    local bar_x2 = plus_x - 1
    return {
        has_sb = has_sb, sb_x = w - 1,
        label_x = label_x, label_w = label_w,
        minus_x = minus_x, bar_x1 = bar_x1, bar_x2 = bar_x2, plus_x = plus_x,
        val_x = val_x, val_w = val_w,
    }
end

function SliderList:drag_update(e, cols, known_lx)
    local lx = known_lx
    if lx == nil then
        local mx = self:getMousePos()
        if mx ~= nil then
            lx = mx
        else
            local gx = global_mouse_x()
            local fb = self.frame_body or self.frame_rect
            if gx and fb then lx = gx - fb.x1 end
        end
    end
    if lx == nil then return end
    local span = math.max(1, cols.bar_x2 - cols.bar_x1)
    local frac = math.max(0, math.min(1, (lx - cols.bar_x1) / span))
    local nv = snap_val(e, e.lo + frac * (e.hi - e.lo))
    if nv ~= settings.get()[e.name] then
        apply_live(e.name, nv, false)
    end
end

function SliderList:onRenderBody(dc)
    local w, h = dc.width, dc.height
    if w < 30 or h < 1 then return end
    local cols = self:layout_cols(w, h)
    local cur_vals = settings.get()

    if self.drag_idx then
        local de = self.rows[self.drag_idx]
        if de and lmb_down() then
            self:drag_update(de, cols)
        else
            self.drag_idx = nil
            settings.flush()
        end
    end

    local mx, my = self:getMousePos()
    local new_hover = (my and my >= 0 and my < h) and (self.scroll + my + 1) or nil
    if new_hover and not self.rows[new_hover] then new_hover = nil end
    if new_hover ~= self.hover_idx then
        self.hover_idx = new_hover
        if self.on_hover then self.on_hover(new_hover and self.rows[new_hover] or nil) end
    end

    local max_s = math.max(0, #self.rows - h)
    if self.scroll > max_s then self.scroll = max_s end
    local bar_len = math.max(2, cols.bar_x2 - cols.bar_x1 + 1)

    for row_y = 0, h - 1 do
        local idx = self.scroll + row_y + 1
        local e = self.rows[idx]
        if not e then break end
        local val = cur_vals[e.name] or e.default
        local hov = (idx == self.hover_idx) or (idx == self.drag_idx)
        local bg = hov and COLOR_BLUE or COLOR_BLACK
        if hov then
            dc:seek(0, row_y):string(string.rep(' ', cols.has_sb and (w - 2) or w), COLOR_WHITE, bg)
        end

        dc:seek(cols.label_x, row_y):string(fit_text(e.label, cols.label_w), hov and COLOR_WHITE or COLOR_GREY, bg)
        dc:seek(cols.minus_x, row_y):string('-', (hov and mx == cols.minus_x) and COLOR_YELLOW or COLOR_LIGHTCYAN, bg)

        local frac = (e.hi > e.lo) and ((val - e.lo) / (e.hi - e.lo)) or 0
        frac = math.max(0, math.min(1, frac))
        local thumb = math.floor(frac * (bar_len - 1) + 0.5)
        local fill_fg = (e.group == 'metals') and COLOR_LIGHTCYAN
            or (e.group == 'plants') and COLOR_LIGHTGREEN
            or (e.group == 'sky') and COLOR_LIGHTBLUE or COLOR_YELLOW
        for i = 0, bar_len - 1 do
            local ch, fg
            if i == thumb then ch, fg = '|', COLOR_WHITE
            elseif i < thumb then ch, fg = '=', fill_fg
            else ch, fg = '-', COLOR_DARKGREY end
            dc:seek(cols.bar_x1 + i, row_y):string(ch, fg, bg)
        end

        dc:seek(cols.plus_x, row_y):string('+', (hov and mx == cols.plus_x) and COLOR_YELLOW or COLOR_LIGHTCYAN, bg)

        local vs = format_val(e, val)
        if #vs < cols.val_w then vs = string.rep(' ', cols.val_w - #vs) .. vs end
        dc:seek(cols.val_x, row_y):string(vs:sub(1, cols.val_w), hov and COLOR_YELLOW or COLOR_WHITE, bg)
    end

    if cols.has_sb then
        local thumb_y = max_s > 0 and math.floor(self.scroll / max_s * (h - 1) + 0.5) or 0
        for row_y = 0, h - 1 do
            dc:seek(cols.sb_x, row_y):string(row_y == thumb_y and '#' or '|',
                row_y == thumb_y and COLOR_LIGHTCYAN or COLOR_DARKGREY)
        end
    end
end

function SliderList:onInput(keys)
    local w, h = self:body_size()
    local cols = self:layout_cols(w, h)
    local max_s = math.max(0, #self.rows - h)

    if self.drag_idx then
        if lmb_down() then
            local de = self.rows[self.drag_idx]
            if de then self:drag_update(de, cols) end
            return true
        else
            self.drag_idx = nil
            settings.flush()
        end
    end

    local mx, my = self:getMousePos()
    if mx then
        if keys.CONTEXT_SCROLL_UP or keys.STANDARDSCROLL_UP or keys.SECONDSCROLL_UP then
            self.scroll = math.max(0, self.scroll - 2)
            return true
        elseif keys.CONTEXT_SCROLL_DOWN or keys.STANDARDSCROLL_DOWN or keys.SECONDSCROLL_DOWN then
            self.scroll = math.min(max_s, self.scroll + 2)
            return true
        elseif keys.CONTEXT_SCROLL_PAGEUP then
            self.scroll = math.max(0, self.scroll - h)
            return true
        elseif keys.CONTEXT_SCROLL_PAGEDOWN then
            self.scroll = math.min(max_s, self.scroll + h)
            return true
        end
    end

    if not mx or not keys._MOUSE_L then return false end

    if cols.has_sb and mx >= cols.sb_x - 1 then
        if h > 1 then
            self.scroll = math.floor(my / (h - 1) * max_s + 0.5)
        end
        return true
    end

    local idx = self.scroll + my + 1
    local e = self.rows[idx]
    if not e then return true end

    local shift = dfhack.internal.getModifiers().shift
    local cur = settings.get()[e.name] or e.default

    if mx == cols.minus_x then
        apply_live(e.name, step_val(e, cur, -1, shift), true)
        return true
    elseif mx == cols.plus_x then
        apply_live(e.name, step_val(e, cur, 1, shift), true)
        return true
    elseif mx >= cols.bar_x1 and mx <= cols.bar_x2 then
        self.drag_idx = idx
        self:drag_update(e, cols, mx)
        return true
    end
    return true
end

-- ==========================================
-- FULL SETTINGS WINDOW (gui.ZScreen)
-- ==========================================
local FORCE_MOON = { { -1, 'Free' }, { 0, 'New' }, { 500, 'Half' }, { 1000, 'Full' } }
local FORCE_CLOUDS = { { -1, 'Free' }, { 0, 'Clear' }, { 500, 'Partly' }, { 1000, 'Over' } }

local function time_stops(st)
    local rise = (st and st.sunrise_at and st.sunrise_at > 0) and st.sunrise_at or 250
    local set = (st and st.sunset_at and st.sunset_at > 0) and st.sunset_at or 750
    return {
        { -1, 'Free' },
        { rise, 'Dawn' },
        { 500, 'Noon' },
        { set, 'Dusk' },
        { 0, 'Night' },
    }
end

local function match_stop(tbl, val)
    for i, p in ipairs(tbl) do
        if p[1] == val or (val and val >= 0 and p[1] > 0 and math.abs(p[1] - val) <= 15) then
            return i, p[2]
        end
    end
    return nil, val and val >= 0 and tostring(val) or 'Free'
end

local function cycle_force(what, tbl, cur)
    local idx = match_stop(tbl, cur) or 0
    local next_i = (idx % #tbl) + 1
    native.force(what, tbl[next_i][1])
end

local open_menu, close_menu, toggle_menu

local TorchlightMenuWindow = defclass(TorchlightMenuWindow, widgets.Window)
TorchlightMenuWindow.ATTRS{
    frame_title = 'Torchlight Settings',
    frame = { w = 74, h = 31 },
    resizable = true,
    resize_min = { w = 62, h = 18 },
    draggable = true,
}

function TorchlightMenuWindow:init()
    self.hover_entry = nil
    self.slider_list = SliderList{
        frame = { l = 0, r = 0, t = 5, b = 4 },
        on_hover = function(e) self.hover_entry = e end,
    }
    self:addviews{ self.slider_list }
    self:refresh_rows()
end

function TorchlightMenuWindow:refresh_rows()
    self.slider_list:set_rows(settings.list(U.tab))
end

function TorchlightMenuWindow:tab_buttons()
    local defs = {
        { key = 'sky',    text = ' Sky ' },
        { key = 'flames', text = ' Flames ' },
        { key = 'plants', text = ' Plants ' },
        { key = 'metals', text = ' Metals ' },
    }
    local x = 0
    for _, tb in ipairs(defs) do
        tb.x1, tb.x2 = x, x + #tb.text - 1
        x = x + #tb.text + 1
    end
    return defs
end

function TorchlightMenuWindow:force_buttons(st)
    local fp = st and st.force_phase or -1
    local fm = st and st.force_moon or -1
    local fc = st and st.force_cover or -1
    local _, tl = match_stop(time_stops(st), fp)
    local _, ml = match_stop(FORCE_MOON, fm)
    local _, cl = match_stop(FORCE_CLOUDS, fc)
    local defs = {
        { tag = 'time',   txt = '[Time: ' .. tl .. ']',     forced = fp >= 0 },
        { tag = 'moon',   txt = '[Moon: ' .. ml .. ']',     forced = fm >= 0 },
        { tag = 'clouds', txt = '[Clouds: ' .. cl .. ']',   forced = fc >= 0 },
        { tag = 'off',    txt = '[Free All]',               forced = false },
    }
    local fx = 9
    for _, fb in ipairs(defs) do
        fb.x1, fb.x2 = fx, fx + #fb.txt - 1
        fx = fx + #fb.txt + 1
    end
    return defs
end

function TorchlightMenuWindow:footer_buttons()
    local defs = {
        { id = 'reset_tab', txt = '[Reset Tab]', fg = COLOR_LIGHTRED },
        { id = 'reset_all', txt = '[Reset All]', fg = COLOR_RED },
        { id = 'close',     txt = '[Close]',     fg = COLOR_WHITE },
    }
    local bx = 0
    for _, b in ipairs(defs) do
        b.x1, b.x2 = bx, bx + #b.txt - 1
        bx = bx + #b.txt + 2
    end
    return defs
end

function TorchlightMenuWindow:onRenderBody(dc)
    local w, h = dc.width, dc.height
    local mx, my = self:getMousePos()

    -- Row 0: Category tabs + Lighting ON/OFF toggle
    for _, tb in ipairs(self:tab_buttons()) do
        local active = (U.tab == tb.key)
        local hov = my == 0 and mx and mx >= tb.x1 and mx <= tb.x2
        local fg = active and COLOR_BLACK or (hov and COLOR_YELLOW or COLOR_GREY)
        local bg = active and COLOR_LIGHTCYAN or COLOR_BLACK
        dc:seek(tb.x1, 0):string(tb.text, fg, bg)
    end
    local on = lighting_is_on()
    local ltxt = on and '[Light: ON ]' or '[Light: OFF]'
    local lx = w - #ltxt
    dc:seek(lx, 0):string(ltxt, on and COLOR_LIGHTGREEN or COLOR_LIGHTRED,
        (my == 0 and mx and mx >= lx) and COLOR_BLUE or COLOR_BLACK)

    -- Row 2: Force preview strip (Time / Moon / Clouds)
    local st = native.status()
    dc:seek(0, 2):string('Preview:', COLOR_DARKGREY)
    for _, fb in ipairs(self:force_buttons(st)) do
        local hov = my == 2 and mx and mx >= fb.x1 and mx <= fb.x2
        local fg = fb.forced and COLOR_YELLOW or (hov and COLOR_WHITE or COLOR_LIGHTCYAN)
        dc:seek(fb.x1, 2):string(fb.txt, fg, hov and COLOR_BLUE or COLOR_BLACK)
    end

    -- Row 4: Column headers
    dc:seek(0, 4):string('Setting                Slider', COLOR_DARKGREY)
    dc:seek(w - 7, 4):string('Value', COLOR_DARKGREY)

    -- Footer: 2-line wrapped description + action buttons
    local desc_y = h - 3
    if self.hover_entry then
        local d = string.format('%s (%s..%s): %s', self.hover_entry.name,
            tostring(self.hover_entry.lo), tostring(self.hover_entry.hi), self.hover_entry.about)
        local lines = wrap_lines(d, w, 2)
        for i, line in ipairs(lines) do
            dc:seek(0, desc_y + i - 1):string(line, COLOR_CYAN)
        end
    else
        dc:seek(0, desc_y):string('Drag any slider or click -/+ (Shift = 5x step). Changes apply live.', COLOR_DARKGREY)
        dc:seek(0, desc_y + 1):string('Use Preview above to test Dawn, Noon, Dusk, Night, Moon, and Overcast.', COLOR_DARKGREY)
    end

    local btn_y = h - 1
    for _, b in ipairs(self:footer_buttons()) do
        local hov = my == btn_y and mx and mx >= b.x1 and mx <= b.x2
        dc:seek(b.x1, btn_y):string(b.txt, hov and COLOR_YELLOW or b.fg, hov and COLOR_BLUE or COLOR_BLACK)
    end
end

function TorchlightMenuWindow:onInput(keys)
    if keys._MOUSE_L then
        local mx, my = self:getMousePos()
        if mx and my and self.frame_body then
            local w, h = self.frame_body.width, self.frame_body.height
            if my == 0 then
                for _, tb in ipairs(self:tab_buttons()) do
                    if mx >= tb.x1 and mx <= tb.x2 then
                        U.tab = tb.key
                        self:refresh_rows()
                        return true
                    end
                end
                if mx >= w - 12 then
                    toggle_lighting()
                    return true
                end
            elseif my == 2 then
                local st = native.status()
                for _, fb in ipairs(self:force_buttons(st)) do
                    if mx >= fb.x1 and mx <= fb.x2 then
                        if fb.tag == 'time' then cycle_force('time', time_stops(st), st and st.force_phase or -1)
                        elseif fb.tag == 'moon' then cycle_force('moon', FORCE_MOON, st and st.force_moon or -1)
                        elseif fb.tag == 'clouds' then cycle_force('clouds', FORCE_CLOUDS, st and st.force_cover or -1)
                        elseif fb.tag == 'off' then
                            native.force('time', -1); native.force('moon', -1); native.force('clouds', -1)
                        end
                        return true
                    end
                end
            elseif my == h - 1 then
                for _, b in ipairs(self:footer_buttons()) do
                    if mx >= b.x1 and mx <= b.x2 then
                        if b.id == 'reset_tab' then
                            settings.reset_group(U.tab)
                            native.send_settings({ settings.to_dll() })
                            pcall(lights.refresh)
                            self:refresh_rows()
                        elseif b.id == 'reset_all' then
                            settings.reset_group(nil)
                            native.send_settings({ settings.to_dll() })
                            pcall(lights.refresh)
                            self:refresh_rows()
                        elseif b.id == 'close' then
                            close_menu()
                        end
                        return true
                    end
                end
            end
        end
    end
    return TorchlightMenuWindow.super.onInput(self, keys)
end

local TorchlightMenuScreen = defclass(TorchlightMenuScreen, gui.ZScreen)
TorchlightMenuScreen.ATTRS{
    focus_path = 'torchlight/menu',
    pass_movement_keys = true,
}

function TorchlightMenuScreen:init()
    self.win = TorchlightMenuWindow{}
    self:addviews{ self.win }
end

function TorchlightMenuScreen:onDismiss()
    settings.flush()
    if U.menu == self then U.menu = nil end
end

-- ==========================================
-- OVERLAY: COMPACT FRAMELESS [TL] HUD BUTTON
-- ==========================================
local ButtonOverlay = defclass(ButtonOverlay, overlay.OverlayWidget)
ButtonOverlay.ATTRS{
    desc = 'Torchlight HUD button (left-click: settings window, right-click: toggle lighting on/off).',
    default_pos = { x = 1, y = 4 },
    default_enabled = true,
    viewscreens = 'dwarfmode/Default',
    frame = { w = 4, h = 1 },
}

function ButtonOverlay:init()
    U.overlay_ready = true
end

function ButtonOverlay:render(dc)
    if not is_mod_active() then return end
    ButtonOverlay.super.render(self, dc)
end

function ButtonOverlay:onRenderBody(dc)
    local hov = self:getMousePos() ~= nil
    local on = lighting_is_on()
    local bg = hov and COLOR_BLUE or COLOR_BLACK
    local br_fg = hov and COLOR_YELLOW or (on and COLOR_BROWN or COLOR_DARKGREY)
    local txt_fg = hov and COLOR_WHITE or (on and COLOR_YELLOW or COLOR_DARKGREY)
    dc:seek(0, 0):string('[', br_fg, bg)
    dc:seek(1, 0):string('TL', txt_fg, bg)
    dc:seek(3, 0):string(']', br_fg, bg)
end

function ButtonOverlay:onInput(keys)
    if not is_mod_active() then return false end
    local mx, my = self:getMousePos()
    if not mx then return false end
    if keys._MOUSE_L then
        toggle_menu()
        return true
    elseif keys._MOUSE_R then
        toggle_lighting()
        return true
    end
    return false
end

-- ==========================================
-- PUBLIC CONTROLS
-- ==========================================
open_menu = function()
    if not is_mod_active() then return end
    if U.menu then return end
    U.menu = TorchlightMenuScreen{}:show()
end

close_menu = function()
    if U.menu then
        U.menu:dismiss()
        U.menu = nil
    end
end

toggle_menu = function()
    if U.menu then close_menu() else open_menu() end
end

function close_all()
    close_menu()
end

function ensure_overlay()
    if U.overlay_ready then return end
    dfhack.timeout(1, 'frames', function()
        if not U.overlay_ready then
            pcall(dfhack.run_command_silent, 'overlay', 'rescan')
        end
    end)
end

OVERLAY_WIDGETS = {
    button = ButtonOverlay,
}

return {
    open_menu = open_menu,
    close_menu = close_menu,
    toggle_menu = toggle_menu,
    close_all = close_all,
    ensure_overlay = ensure_overlay,
    OVERLAY_WIDGETS = OVERLAY_WIDGETS,
}