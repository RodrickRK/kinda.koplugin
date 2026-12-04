-- Kinda lock screen: draws the time, the date and a short quote over KOReader's
-- sleep screen (cover, image or message), like a Kindle's lock screen.
--
-- Only devices where KOReader controls sleep use it (Kobo, Kindle, PocketBook…).
-- On Android the system draws the sleep screen, so it never appears there; use
-- "Preview lock screen" to see what it looks like.
--
-- Text colour follows the wallpaper: black with a white outline on light images,
-- white with a black outline on dark ones.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local logger = require("logger")

local Screen = Device.screen
local function S(v) return Screen:scaleBySize(v) end

local M = {}

-- Public-domain lines about reading (authors who died before 1930).
local QUOTES = {
    { "A room without books is like a body without a soul.", "Cicero" },
    { "Reading is to the mind what exercise is to the body.", "Richard Steele" },
    { "Books are the quietest and most constant of friends.", "Charles W. Eliot" },
    { "There is no frigate like a book to take us lands away.", "Emily Dickinson" },
    { "The man who does not read has no advantage over the man who cannot read.", "attributed to Mark Twain" },
    { "I cannot live without books.", "Thomas Jefferson" },
    { "A good book is the precious lifeblood of a master spirit.", "John Milton" },
    { "Books are the treasured wealth of the world.", "Henry David Thoreau" },
    { "Let us read, and let us dance; these two amusements will never do any harm to the world.", "Voltaire" },
    { "Reading furnishes the mind only with materials of knowledge.", "John Locke" },
    { "The love of learning, the sequestered nooks, and all the sweet serenity of books.", "Henry Wadsworth Longfellow" },
    { "In books lies the soul of the whole past time.", "Thomas Carlyle" },
    { "Some books are to be tasted, others to be swallowed, and some few to be chewed and digested.", "Francis Bacon" },
}

local function enabled() return require("kinda/settings").get("lock_screen") end

local function quote_of_the_day()
    local day = tonumber(os.date("%j")) or 1
    return QUOTES[(day % #QUOTES) + 1]
end

-- mean brightness (0 = black … 255 = white) of a region of a blitbuffer
local function brightness(bb, x, y, w, h)
    local sum, n = 0, 0
    local step = math.max(4, math.floor(math.min(w, h) / 12))
    for py = y, y + h - 1, step do
        for px = x, x + w - 1, step do
            local ok, c = pcall(bb.getPixel, bb, px, py)
            if ok and c then
                local c8 = c:getColor8()
                sum = sum + (c8.a or 255)
                n = n + 1
            end
        end
    end
    return n > 0 and sum / n or 255
end

-- draw text with an outline (offset passes, then the text itself)
local function outlined(bb, make, x, y, fg, outline)
    local o = S(2)
    local back = make(outline)
    for dy = -o, o, o do
        for dx = -o, o, o do
            if dx ~= 0 or dy ~= 0 then back:paintTo(bb, x + dx, y + dy) end
        end
    end
    back:free()
    local front = make(fg)
    front:paintTo(bb, x, y)
    front:free()
end

--- Paint the clock, date and quote over whatever is already in bb.
function M.paint_overlay(bb, x, y, w, h)
    local light = brightness(bb, x, y + math.floor(h * 0.18), w, math.floor(h * 0.25)) >= 128
    local fg = light and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
    local outline = light and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK

    local show_clock = require("kinda/settings").get("lock_screen_clock")
    local date_y
    if show_clock then
        local clock = os.date(G_reader_settings:isTrue("twelve_hour_clock") and "%I:%M" or "%H:%M"):gsub("^0", "")
        local cf = Font:getFace("cfont", 64)
        local probe = TextWidget:new{ text = clock, face = cf, bold = true }
        local cw, ch = probe:getSize().w, probe:getSize().h
        probe:free()
        local cy = y + math.floor(h * 0.2)
        outlined(bb, function(c) return TextWidget:new{ text = clock, face = cf, bold = true, fgcolor = c } end,
            x + math.floor((w - cw) / 2), cy, fg, outline)
        date_y = cy + ch + S(6)
    else
        date_y = y + math.floor(h * 0.24)
    end

    local date = os.date("%A, %d %B"):gsub(" 0", " ")
    local df = Font:getFace("cfont", show_clock and 20 or 24)
    local probe = TextWidget:new{ text = date, face = df, bold = not show_clock }
    local dw = probe:getSize().w
    probe:free()
    outlined(bb, function(c) return TextWidget:new{ text = date, face = df, bold = not show_clock, fgcolor = c } end,
        x + math.floor((w - dw) / 2), date_y, fg, outline)

    local q = quote_of_the_day()
    local qw = math.floor(w * 0.8)
    local qf = Font:getFace("NotoSerif-Italic.ttf", 17)
    -- wrap by hand: plain TextWidgets draw no background, so the wallpaper shows through
    local function width_of(str)
        local t = TextWidget:new{ text = str, face = qf }
        local tw = t:getSize().w
        t:free()
        return tw
    end
    local lines, line = {}, ""
    for word in ("“" .. q[1] .. "”"):gmatch("%S+") do
        local try = line == "" and word or (line .. " " .. word)
        if line ~= "" and width_of(try) > qw then
            lines[#lines + 1] = line
            line = word
        else
            line = try
        end
    end
    if line ~= "" then lines[#lines + 1] = line end
    lines[#lines + 1] = "— " .. q[2]
    local lh = math.floor(qf.size * 1.45)
    local qy = y + math.floor(h * 0.82) - #lines * lh
    for i, l in ipairs(lines) do
        local lw = width_of(l)
        outlined(bb, function(c) return TextWidget:new{ text = l, face = qf, fgcolor = c } end,
            x + math.floor((w - lw) / 2), qy + (i - 1) * lh, fg, outline)
    end
end

-- ---------------------------------------------------------------- preview
local Preview = InputContainer:extend{ name = "kinda_lock_preview", covers_fullscreen = true, modal = true }

function Preview:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    if Device:hasKeys() then self.key_events = { Close = { { Device.input.group.Back } } } end
end

function Preview:paintTo(bb, x, y)
    -- the current book's cover as the wallpaper, like a Kindle cover screensaver
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    local Data = require("kinda/data")
    local file = Data.current_book()
    local cover = file and Data.info(file).cover
    if cover then
        if not self.scaled then
            local cw, ch = cover:getWidth(), cover:getHeight()
            local s = math.max(self.dimen.w / cw, self.dimen.h / ch)
            self.scaled = cover:scale(math.ceil(cw * s), math.ceil(ch * s))
        end
        if cover.free then pcall(cover.free, cover) end
        local sb = self.scaled
        bb:blitFrom(sb, x, y, math.floor((sb:getWidth() - self.dimen.w) / 2),
            math.floor((sb:getHeight() - self.dimen.h) / 2), self.dimen.w, self.dimen.h)
    end
    M.paint_overlay(bb, x, y, self.dimen.w, self.dimen.h)
end

function Preview:onTap() UIManager:close(self, "full"); return true end
function Preview:onClose() UIManager:close(self, "full"); return true end
function Preview:onCloseWidget()
    if self.scaled then self.scaled:free(); self.scaled = nil end
end

function M.preview()
    UIManager:show(Preview:new{}, "full")
end

-- ---------------------------------------------------------------- hook
--- Draw the overlay on KOReader's sleep screen widget.
function M.install()
    local Screensaver = require("ui/screensaver")
    local orig_show = Screensaver.show
    Screensaver.show = function(self, ...)
        local r = orig_show(self, ...)
        -- only for real sleep (not power off / reboot screens)
        if enabled() and (self.prefix or "") == "" and self.screensaver_widget then
            local w = self.screensaver_widget
            if not w._kinda_lock then
                w._kinda_lock = true
                local orig_paint = w.paintTo
                w.paintTo = function(widget, bb, x, y)
                    orig_paint(widget, bb, x, y)
                    local ok, err = pcall(M.paint_overlay, bb, x, y, Screen:getWidth(), Screen:getHeight())
                    if not ok then logger.warn("Kinda: lock screen:", err) end
                end
                UIManager:setDirty(w, "full")
            end
        end
        return r
    end
end

return M
