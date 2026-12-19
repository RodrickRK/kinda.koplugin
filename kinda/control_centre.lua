-- Kinda control centre: swipe down from the top edge (in a book, on Home or in the
-- Library) for device controls, like a Kindle.
--   clock · battery
--   ( Wi-Fi ) ( Dark mode ) ( Rotate ) ( Refresh ) ( Sync* ) ( Settings )
--   [ − ]  [ =======o--------- ]  [ + ]  40%   (when frontlight is available & enabled)
-- * Sync only when KOReader's Progress sync is set up and a book is open.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Event = require("ui/event")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local logger = require("logger")

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}
local current

local function active_ui()
    local ReaderUI = require("apps/reader/readerui")
    local FileManager = require("apps/filemanager/filemanager")
    return ReaderUI.instance or FileManager.instance
end

local function wifi_on()
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    return ok and NetworkMgr:isWifiOn() and true or false
end

local function sync_ready()
    local ui = active_ui()
    local ks = ui and ui.document and ui.kosync
    return ks and ks.settings and ks.settings.userkey and true or false
end

local function brightness_enabled()
    if not require("kinda/settings").get("control_centre_brightness") then return false end
    local ok, has = pcall(function() return Device:hasFrontlight() end)
    return ok and has and Device:getPowerDevice() ~= nil
end

local function powerd_state()
    local pd = Device:getPowerDevice()
    local fmin = pd and tonumber(pd.fl_min) or 0
    local fmax = pd and tonumber(pd.fl_max) or 100
    if fmax <= fmin then fmax = fmin + 100 end
    local cur = (pd and pd.frontlightIntensity and pd:frontlightIntensity()) or fmin
    cur = math.max(fmin, math.min(fmax, math.floor(cur + 0.5)))
    return pd, fmin, fmax, cur
end

local function set_brightness(val)
    local pd, fmin, fmax = powerd_state()
    if not (pd and pd.setIntensity) then return false end
    val = math.max(fmin, math.min(fmax, math.floor(val + 0.5)))
    pcall(function() pd:setIntensity(val) end)
    return true
end

-- Each button: label, icon, state() (toggles only), run(), keep_open
local function buttons()
    local list = {
        { label = _("Wi-Fi"), icon = "wifi", state = wifi_on, run = function()
            local NetworkMgr = require("ui/network/manager")
            if wifi_on() then NetworkMgr:toggleWifiOff(nil, true) else NetworkMgr:toggleWifiOn(nil, false, true) end
        end },
        { label = _("Dark mode"), icon = "appbar.contrast", keep_open = true,
          state = function() return G_reader_settings:isTrue("night_mode") end,
          run = function() local ui = active_ui(); if ui then ui:handleEvent(Event:new("ToggleNightMode")) end end },
        { label = _("Rotate"), icon = "appbar.rotation", run = function()
            local ui = active_ui(); if not ui then return end
            ui:handleEvent(Event:new("IterateRotation"))
            -- In the Library, keep the new rotation: KOReader resets the Library to
            -- its saved rotation whenever it rebuilds it (e.g. after closing a book).
            if not require("apps/reader/readerui").instance then
                G_reader_settings:saveSetting("fm_rotation_mode", Screen:getRotationMode())
            end
        end },
        { label = _("Refresh"), icon = "cre.render.reload", run = function()
            UIManager:setDirty(nil, "full")
        end },
    }
    if sync_ready() then
        list[#list + 1] = { label = _("Sync"), icon = "check", run = function()
            local ui = active_ui(); if ui then ui:handleEvent(Event:new("KOSyncPullProgress")) end
        end }
    end
    list[#list + 1] = { label = _("Settings"), icon = "appbar.settings", run = function()
        require("kinda/settings_page").show()
    end }
    return list
end

-- ---------------------------------------------------------------- widget
local Panel = InputContainer:extend{ name = "kinda_control_centre" }

function Panel:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.pad = math.floor(sw * 0.042)
    self.status_h = S(34)
    self.buttons = buttons()
    local n = #self.buttons
    self.slot_w = math.floor((sw - 2 * self.pad) / n)
    self.circle = math.min(S(58), self.slot_w - S(14))
    self.label_h = S(44)
    self.row_y = self.status_h + S(18)
    self.has_brightness = brightness_enabled()
    local content_bottom = self.row_y + self.circle + S(6) + self.label_h
    if self.has_brightness then
        self.bright_y = content_bottom + S(12)
        self.bright_h = S(42)
        local btn_w = S(36)
        local val_w = S(48)
        self.minus_rect = Geom:new{ x = self.pad, y = self.bright_y, w = btn_w, h = self.bright_h }
        self.plus_rect = Geom:new{ x = sw - self.pad - val_w - btn_w, y = self.bright_y, w = btn_w, h = self.bright_h }
        self.track_x = self.pad + btn_w + S(12)
        self.track_w = math.max(S(60), self.plus_rect.x - S(12) - self.track_x)
        self.slider_rect = Geom:new{ x = self.track_x - S(8), y = self.bright_y, w = self.track_w + S(16), h = self.bright_h }
        self.val_x = sw - self.pad - val_w
        self.val_w = val_w
        content_bottom = self.bright_y + self.bright_h
    end
    self.panel_h = content_bottom + S(26)
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if self.has_brightness then
        local br = Geom:new{ x = 0, y = self.bright_y - S(6), w = sw, h = self.bright_h + S(12) }
        -- The slide that opened the panel keeps sending pans after it appears;
        -- those must not drag the slider. Dragging works from the next touch on.
        self.armed = false
        self.ges_events.Touch = { GestureRange:new{ ges = "touch", range = self.dimen } }
        self.ges_events.Pan = { GestureRange:new{ ges = "pan", range = br } }
        self.ges_events.PanRelease = { GestureRange:new{ ges = "pan_release", range = br } }
        -- a drag that starts with a pause arrives as hold_pan / hold_release
        self.ges_events.HoldPan = { GestureRange:new{ ges = "hold_pan", range = br } }
        self.ges_events.HoldRelease = { GestureRange:new{ ges = "hold_release", range = br } }
    end
    if Device:hasKeys() then self.key_events = { Close = { { Device.input.group.Back } } } end
end

function Panel:paintTo(bb, x, y)
    local sw = self.dimen.w
    bb:paintRect(x, y, sw, self.panel_h, Blitbuffer.COLOR_WHITE)
    -- clock and battery
    local f = Font:getFace("cfont", F(16))
    local t = TextWidget:new{ text = os.date(G_reader_settings:isTrue("twelve_hour_clock") and "%I:%M %p" or "%H:%M"),
        face = f, bold = true }
    local ty = y + math.floor((self.status_h - t:getSize().h) / 2) + S(4)
    t:paintTo(bb, x + self.pad, ty); t:free()
    local power = Device:getPowerDevice()
    local cap = power and power.getCapacity and power:getCapacity()
    if cap then
        t = TextWidget:new{ text = cap .. "%", face = f, bold = true }
        t:paintTo(bb, x + sw - self.pad - t:getSize().w, ty); t:free()
    end
    -- buttons
    local lf = Font:getFace("cfont", F(13))
    local sf = Font:getFace("cfont", F(12))
    local c = self.circle
    for i, b in ipairs(self.buttons) do
        local sx = x + self.pad + (i - 1) * self.slot_w
        local cx = sx + math.floor((self.slot_w - c) / 2)
        local cy = y + self.row_y
        local on = b.state and b.state()
        if on then
            bb:paintRoundedRect(cx, cy, c, c, Blitbuffer.COLOR_BLACK, math.floor(c / 2))
        else
            bb:paintBorder(cx, cy, c, c, S(2), Blitbuffer.COLOR_BLACK, math.floor(c / 2))
        end
        local isz = math.floor(c * 0.5)
        local ic = IconWidget:new{ icon = b.icon, width = isz, height = isz, invert = on and true or nil }
        ic:paintTo(bb, cx + math.floor((c - isz) / 2), cy + math.floor((c - isz) / 2)); ic:free()
        local lt = TextWidget:new{ text = b.label, face = lf, max_width = self.slot_w - S(4) }
        local ly = cy + c + S(6)
        lt:paintTo(bb, sx + math.floor((self.slot_w - lt:getSize().w) / 2), ly)
        local lh = lt:getSize().h
        lt:free()
        if b.state then
            local st = TextWidget:new{ text = on and _("On") or _("Off"), face = sf,
                fgcolor = Blitbuffer.COLOR_DARK_GRAY }
            st:paintTo(bb, sx + math.floor((self.slot_w - st:getSize().w) / 2), ly + lh)
            st:free()
        end
    end
    -- brightness slider
    if self.has_brightness then
        local __, fmin, fmax, cur = powerd_state()
        local ratio = math.max(0, math.min(1, (cur - fmin) / (fmax - fmin)))
        local by = y + self.bright_y
        local bh = self.bright_h
        local mid_y = by + math.floor(bh / 2)
        local r = S(17)
        -- minus / plus buttons
        local mf = Font:getFace("cfont", F(18))
        local function paint_step(rect, sym)
            local bx = x + rect.x + math.floor((rect.w - 2 * r) / 2)
            local btop = mid_y - r
            bb:paintBorder(bx, btop, 2 * r, 2 * r, S(2), Blitbuffer.COLOR_BLACK, r)
            local st = TextWidget:new{ text = sym, face = mf, bold = true }
            st:paintTo(bb, bx + r - math.floor(st:getSize().w / 2), mid_y - math.floor(st:getSize().h / 2))
            st:free()
        end
        paint_step(self.minus_rect, "−")
        paint_step(self.plus_rect, "+")
        -- track and thumb
        local th = S(8)
        local tr = S(4)
        local tx = x + self.track_x
        bb:paintRoundedRect(tx, mid_y - math.floor(th / 2), self.track_w, th, Blitbuffer.COLOR_LIGHT_GRAY, tr)
        bb:paintBorder(tx, mid_y - math.floor(th / 2), self.track_w, th, 1, Blitbuffer.COLOR_DARK_GRAY, tr)
        local fill_w = math.floor(self.track_w * ratio + 0.5)
        if fill_w > 0 then
            bb:paintRoundedRect(tx, mid_y - math.floor(th / 2), fill_w, th, Blitbuffer.COLOR_BLACK, tr)
        end
        local kr = S(10)
        local kx = math.max(tx, math.min(tx + self.track_w - 2 * kr, tx + fill_w - kr))
        bb:paintRoundedRect(kx, mid_y - kr, 2 * kr, 2 * kr, Blitbuffer.COLOR_WHITE, kr)
        bb:paintBorder(kx, mid_y - kr, 2 * kr, 2 * kr, S(2), Blitbuffer.COLOR_BLACK, kr)
        -- percentage label
        local pct = math.floor(ratio * 100 + 0.5)
        local vf = Font:getFace("cfont", F(14))
        local vt = TextWidget:new{ text = pct .. "%", face = vf, bold = true }
        vt:paintTo(bb, x + sw - self.pad - vt:getSize().w, mid_y - math.floor(vt:getSize().h / 2))
        vt:free()
    end
    -- bottom edge and handle
    bb:paintRect(x, y + self.panel_h - S(3), sw, S(3), Blitbuffer.COLOR_BLACK)
    local hw = S(56)
    bb:paintRoundedRect(x + math.floor((sw - hw) / 2), y + self.panel_h - S(14), hw, S(5),
        Blitbuffer.COLOR_DARK_GRAY, S(2))
end

function Panel:button_at(pos)
    if pos.y < self.row_y - S(6) or pos.y > self.row_y + self.circle + S(6) + self.label_h then return end
    local i = math.floor((pos.x - self.pad) / self.slot_w) + 1
    return self.buttons[i]
end

local function inside_rect(r, pos)
    return r and pos.x >= r.x and pos.x < r.x + r.w and pos.y >= r.y and pos.y < r.y + r.h
end

function Panel:apply_slider_x(px, refresh_mode)
    local __, fmin, fmax = powerd_state()
    local ratio = math.max(0, math.min(1, (px - self.track_x) / self.track_w))
    set_brightness(fmin + ratio * (fmax - fmin))
    UIManager:setDirty(self, refresh_mode or "ui")
end

function Panel:onTap(_, ges)
    if ges.pos.y > self.panel_h then self:close(); return true end
    if self.has_brightness then
        local __, fmin, fmax, cur = powerd_state()
        local step = math.max(1, math.floor((fmax - fmin) / 10 + 0.5))
        if inside_rect(self.minus_rect, ges.pos) then
            set_brightness(cur - step)
            UIManager:setDirty(self, "ui")
            return true
        elseif inside_rect(self.plus_rect, ges.pos) then
            set_brightness(cur + step)
            UIManager:setDirty(self, "ui")
            return true
        elseif inside_rect(self.slider_rect, ges.pos) then
            self:apply_slider_x(ges.pos.x, "ui")
            return true
        end
    end
    local b = self:button_at(ges.pos)
    if not b then return true end
    if b.keep_open then
        local ok, err = pcall(b.run)
        if not ok then logger.warn("Kinda: control centre:", err) end
        UIManager:setDirty("all", "ui")
    else
        self:close()
        UIManager:nextTick(function()
            local ok, err = pcall(b.run)
            if not ok then logger.warn("Kinda: control centre:", err) end
        end)
    end
    return true
end

function Panel:onTouch()
    self.armed = true
    return false -- let the tap/pan that follows be handled as usual
end

function Panel:onPan(_, ges)
    if self.has_brightness and self.armed and ges and ges.pos then
        self:apply_slider_x(ges.pos.x, "fast")
    end
    return true
end

function Panel:onPanRelease()
    if not self.armed then self.armed = true; return true end -- end of the opening slide
    if self.has_brightness then UIManager:setDirty(self, "ui") end
    return true
end

function Panel:onHoldPan(_, ges) return self:onPan(_, ges) end

function Panel:onHoldRelease(_, ges)
    if self.has_brightness and self.armed and ges and ges.pos then
        self:apply_slider_x(ges.pos.x, "fast")
        UIManager:setDirty(self, "ui")
    end
    return true
end

function Panel:onSwipe(_, ges)
    if ges.direction == "north" then self:close() end
    return true
end

function Panel:onClose() self:close(); return true end

function Panel:close()
    if current == self then current = nil end
    UIManager:close(self, "ui", Geom:new{ x = 0, y = 0, w = self.dimen.w, h = self.panel_h })
end

function Panel:onCloseWidget()
    if current == self then current = nil end
end

-- ---------------------------------------------------------------- public
function M.enabled() return require("kinda/settings").get("control_centre") end

function M.show()
    if current then return true end
    local ok, p = pcall(Panel.new, Panel, {})
    if not ok then
        logger.warn("Kinda: control centre failed:", p)
        return false
    end
    current = p
    UIManager:show(p, "ui", Geom:new{ x = 0, y = 0, w = p.dimen.w, h = p.panel_h })
    return true
end

function M.is_shown() return current ~= nil end

--- Library: swipe down at the top opens the control centre (tap still opens Settings).
-- A book opened from the Library opens in the Library's rotation, like a Kindle.
-- (KOReader otherwise uses the book's own saved rotation, or portrait.)
local function carry_rotation_into_books()
    local ReaderUI = require("apps/reader/readerui")
    local ReaderView = require("apps/reader/modules/readerview")
    local pending
    local orig_show = ReaderUI.showReader
    ReaderUI.showReader = function(self, ...)
        pending = require("apps/filemanager/filemanager").instance and Screen:getRotationMode() or nil
        return orig_show(self, ...)
    end
    local orig_read = ReaderView.onReadSettings
    ReaderView.onReadSettings = function(self, config, ...)
        if pending ~= nil and config and G_reader_settings:nilOrFalse("lock_rotation") then
            config:saveSetting(self.ui.paging and "kopt_rotation_mode" or "copt_rotation_mode", pending)
        end
        pending = nil
        return orig_read(self, config, ...)
    end
end

function M.install()
    local ok_rot, err_rot = pcall(carry_rotation_into_books)
    if not ok_rot then logger.warn("Kinda: rotation carry-over not installed:", err_rot) end
    local FileManagerMenu = require("apps/filemanager/filemanagermenu")
    local orig_swipe = FileManagerMenu.onSwipeShowMenu
    FileManagerMenu.onSwipeShowMenu = function(self, ges, ...)
        if M.enabled() and ges and ges.direction == "south" then
            if M.show() then return true end
        end
        return orig_swipe(self, ges, ...)
    end
end

return M
