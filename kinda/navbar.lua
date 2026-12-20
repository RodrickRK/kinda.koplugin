-- Kinda navbar: a Kindle-like bottom bar  Home | current book cover | Library.
-- Drawn at the bottom of Kinda Home, and added under KOReader's file browser.
-- The cover is taller than the bar and sticks out above it.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local Data = require("kinda/data")
local logger = require("logger")

local Screen = Device.screen
local function S(v) return Screen:scaleBySize(v) end

local M = {}

-- Shown in both orientations; its sizes follow the screen height.
function M.enabled()
    return require("kinda/settings").get("navbar")
end

function M.height() return math.floor(Screen:getHeight() * 0.07) end -- Kindle: ~7% of the screen

local function fm() return require("apps/filemanager/filemanager").instance end

-- ---------------------------------------------------------------- actions
local function go_home()
    local home = require("kinda/home")
    if require("kinda/settings").get("home") then home.go() end
end

local function go_library()
    local home = require("kinda/home")
    if home.is_shown() then
        home.close()
        return
    end
    -- already in the Library: go back to the top folder
    local f = fm()
    local root = G_reader_settings:readSetting("home_dir")
    if f and f.file_chooser and root and f.file_chooser.path ~= root then
        collectgarbage("step", 200)
        f.file_chooser:changeToPath(root)
    end
end

local function open_current()
    local file = Data.current_book()
    if not file then return end
    local home = require("kinda/home")
    if home.is_shown() then home.close() end
    require("kinda/compat").open_file(fm(), file)
end

-- ---------------------------------------------------------------- layout
-- scaled cover cache (one current book at a time)
local cache = { key = nil, bb = nil }
local function scaled_cover(file, src, w, h)
    local key = tostring(file) .. "@" .. w .. "x" .. h
    if cache.key ~= key then
        if cache.bb then cache.bb:free(); cache.bb = nil end
        if src then
            local sw, sh = src:getWidth(), src:getHeight()
            if sw > 0 and sh > 0 then
                local s = math.max(w / sw, h / sh)
                cache.bb = src:scale(math.max(w, math.ceil(sw * s)), math.max(h, math.ceil(sh * s)))
                cache.key = key
            end
        end
    end
    return cache.bb
end

-- Returns a layout table for a bar of width w whose bottom-left corner is at
-- (0, y + height). Rects are relative to the bar's top-left.
local function layout(w)
    local h = M.height()
    local L = { w = w, h = h }
    local third = math.floor(w / 3)
    L.home = Geom:new{ x = 0, y = 0, w = third, h = h }
    L.library = Geom:new{ x = w - third, y = 0, w = third, h = h }
    -- cover: taller than the bar, bottom aligned a little above the bar bottom
    local file = Data.current_book()
    local ch = math.floor(Screen:getHeight() * 0.09)
    local cw = math.floor(ch * 2 / 3)
    local meta_only = cache.bb and cache.file == file and cache.ch == ch
    local info = file and Data.info(file, not meta_only)
    if meta_only and cache.cw then
        cw = cache.cw
    elseif info and info.cover then
        local sw, sh = info.cover:getWidth(), info.cover:getHeight()
        if sw > 0 and sh > 0 then
            cw = math.min(math.floor(ch * 0.8), math.max(math.floor(ch * 0.5), math.floor(ch * sw / sh)))
        end
    end
    local bottom = h - math.floor(Screen:getHeight() * 0.01)
    L.file = file
    L.cover = Geom:new{ x = math.floor((w - cw) / 2), y = bottom - ch, w = cw, h = ch }
    L.title = info and info.title
    L.overflow = math.max(0, -L.cover.y)
    if file then
        if info and info.cover then
            L.cover_bb = scaled_cover(file, info.cover, cw, ch)
            cache.file, cache.ch, cache.cw = file, ch, cw
            if info.cover.free then pcall(info.cover.free, info.cover) end
            info.cover = nil
        elseif meta_only then
            L.cover_bb = cache.bb
        end
    end
    return L
end

-- Text-only tab like the Kindle: label centred at cx, bold + thick underline when active.
local function paint_tab(bb, x, y, rect, label, active, cx)
    local f = Font:getFace("cfont", 20)
    local t = TextWidget:new{ text = label, face = f, bold = active }
    local tw, th = t:getSize().w, t:getSize().h
    local ty = y + rect.y + math.floor((rect.h - th) / 2)
    local tx = x + cx - math.floor(tw / 2)
    t:paintTo(bb, tx, ty); t:free()
    if active then
        local uw = math.floor(tw * 0.9)
        bb:paintRect(x + cx - math.floor(uw / 2), ty + th + S(1), uw, S(3), Blitbuffer.COLOR_BLACK)
    end
end

--- Paint the bar with its top-left at (x, y). active = "home" | "library".
function M.paint(bb, x, y, L, active)
    bb:paintRect(x, y, L.w, L.h, Blitbuffer.COLOR_WHITE)
    -- thick top line, broken around the cover
    local lh = S(3)
    local r = L.cover
    if L.file then
        local gap = S(6)
        bb:paintRect(x, y, r.x - gap, lh, Blitbuffer.COLOR_BLACK)
        bb:paintRect(x + r.x + r.w + gap, y, L.w - r.x - r.w - gap, lh, Blitbuffer.COLOR_BLACK)
    else
        bb:paintRect(x, y, L.w, lh, Blitbuffer.COLOR_BLACK)
    end
    paint_tab(bb, x, y + lh, L.home, _("Home"), active == "home", math.floor(L.w * 0.23))
    paint_tab(bb, x, y + lh, L.library, _("Library"), active == "library", math.floor(L.w * 0.77))
    if not L.file then return end
    local cx, cy = x + r.x, y + r.y
    local sbb = L.cover_bb or cache.bb
    if sbb then
        bb:blitFrom(sbb, cx, cy, math.floor((sbb:getWidth() - r.w) / 2),
            math.floor((sbb:getHeight() - r.h) / 2), r.w, r.h)
    else
        bb:paintRect(cx, cy, r.w, r.h, Blitbuffer.COLOR_LIGHT_GRAY)
        local TextBoxWidget = require("ui/widget/textboxwidget")
        local tb = TextBoxWidget:new{ text = L.title or "", face = Font:getFace("cfont", 9),
            width = r.w - S(6), height = r.h - S(6), height_overflow_show_ellipsis = true, alignment = "center" }
        tb:paintTo(bb, cx + S(3), cy + S(3)); tb:free()
    end
    bb:paintBorder(cx, cy, r.w, r.h, 1, Blitbuffer.COLOR_DARK_GRAY)
end

--- Handle a tap at (px, py) relative to the bar's top-left. Returns true if used.
function M.tap(L, px, py)
    local function inside(r) return px >= r.x and px < r.x + r.w and py >= r.y and py < r.y + r.h end
    if L.file and inside(L.cover) then
        open_current()
    elseif inside(L.home) then
        go_home()
    elseif inside(L.library) then
        go_library()
    else
        return false
    end
    return true
end

M.layout = layout

-- ---------------------------------------------------------------- file browser bar
local Bar = InputContainer:extend{ active = "library" }

function Bar:init()
    local sw = Screen:getWidth()
    self.L = layout(sw)
    -- room above the bar for the cover, so it never covers the list's page buttons
    self.top = self.L.file and self.L.overflow or 0
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = self.top + self.L.h }
end

function Bar:getSize() return Geom:new{ w = self.L.w, h = self.top + self.L.h } end

function Bar:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.L.w, h = self.top + self.L.h }
    bb:paintRect(x, y, self.L.w, self.top, Blitbuffer.COLOR_WHITE)
    local by = y + self.top
    self.bar_y = by
    -- gesture ranges follow where we were painted; the cover range includes the overflow
    local c = self.L.cover
    self.ges_events = {
        TapBar = { GestureRange:new{ ges = "tap", range = Geom:new{ x = x, y = by, w = self.L.w, h = self.L.h } } },
        TapCover = { GestureRange:new{ ges = "tap",
            range = Geom:new{ x = x + c.x, y = by + c.y, w = c.w, h = c.h } } },
    }
    M.paint(bb, x, by, self.L, self.active)
end

function Bar:onTapBar(_, ges)
    return M.tap(self.L, ges.pos.x - self.dimen.x, ges.pos.y - self.bar_y)
end
Bar.onTapCover = Bar.onTapBar

local function inject(fmi)
    local frame = fmi and fmi[1]
    local fc = fmi and fmi.file_chooser
    -- 2024.11 and later: frame[1] is the list; 2024.07: a VerticalGroup{ title bar, list }
    local parent, idx
    if frame and fc and frame[1] == fc then
        parent, idx = frame, 1
    elseif frame and fc and type(frame[1]) == "table" and #frame[1] > 0 and frame[1][#frame[1]] == fc then
        parent, idx = frame[1], #frame[1]
    end
    if not parent then
        logger.warn("Kinda: navbar not added: unexpected Library layout",
            tostring(frame and frame[1] and (frame[1].name or frame[1].widget_name)))
        return
    end
    local VerticalGroup = require("ui/widget/verticalgroup")
    local bar = Bar:new{}
    local group = VerticalGroup:new{ fc, bar }
    -- the bar gets events first, so taps on the cover's overflow don't reach the list
    function group:propagateEvent(ev)
        if bar:handleEvent(ev) then return true end
        return fc:handleEvent(ev) and true or false
    end
    parent[idx] = group
    if parent ~= frame and parent.resetLayout then parent:resetLayout() end
    fmi._kinda_navbar = bar
end

function M.install()
    local FileManager = require("apps/filemanager/filemanager")
    -- The file list is created shorter, leaving room for the bar
    -- (so KOReader lays out its rows and page buttons to fit).
    local FileChooser = require("ui/widget/filechooser")
    local pending_reserve
    local orig_init = FileChooser.init
    FileChooser.init = function(self, ...)
        if pending_reserve and require("kinda/not_books").is_library(self) then
            -- less than KOReader gave it (2024.07 already leaves out its title bar)
            self.height = (self.height or Screen:getHeight()) - pending_reserve
            pending_reserve = nil
        end
        return orig_init(self, ...)
    end

    local orig = FileManager.setupLayout
    FileManager.setupLayout = function(self, ...)
        if M.enabled() then
            local L = layout(Screen:getWidth())
            pending_reserve = M.height() + (L.file and L.overflow or 0)
        end
        local r = orig(self, ...)
        pending_reserve = nil
        if M.enabled() then
            local ok, err = pcall(inject, self)
            if not ok then logger.warn("Kinda: navbar not added:", err) end
        end
        return r
    end
end

return M
