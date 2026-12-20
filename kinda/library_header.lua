-- Library header: ALL | READING | FINISHED on the left, FILTER  SORT on the right,
-- drawn in extra space added at the bottom of KOReader's file browser title bar.
-- Above it, a clock/battery row and search box replace KOReader's title and icons.
local _ = require("gettext")
local T = require("ffi/util").template
local logger = require("logger")
local Settings = require("kinda/settings")

local M = {}

local STATUS = {
    { key = "new",       label = _("Unread") },
    { key = "reading",   label = _("Reading") },
    { key = "abandoned", label = _("On hold") },
    { key = "complete",  label = _("Finished") },
}
local QUICK = { { key = nil, label = _("ALL") }, { key = "reading", label = _("READING") },
                { key = "complete", label = _("FINISHED") } }
local SORT = {
    { key = "title",   label = _("Title") },
    { key = "authors", label = _("Author") },
    { key = "series",  label = _("Series") },
    { key = "access",  label = _("Recently read") },
    { key = "date",    label = _("Date added") },
    { key = "strcoll", label = _("File name") },
}

-- KOReader's sort orders: BookList.collates (2025.04 and later, with title,
-- author and series), else FileChooser.collates
local function available_collates()
    local ok, BookList = pcall(require, "ui/widget/booklist")
    if ok and type(BookList) == "table" and type(BookList.collates) == "table" then return BookList.collates end
    local FileChooser = require("ui/widget/filechooser")
    return type(FileChooser.collates) == "table" and FileChooser.collates or nil
end

local function height()
    return require("device").screen:scaleBySize(40)
end

local function CT() return require("kinda/collection_tiles") end

-- the "Showing: Collections ✕" bar under the tabs (only while it shows)
local function bar_height()
    return CT().active() and require("device").screen:scaleBySize(52) or 0
end

local function current_status()
    local FileChooser = require("ui/widget/filechooser")
    local st = FileChooser.show_filter and FileChooser.show_filter.status
    if type(st) ~= "table" then return nil end
    local found
    for k, v in pairs(st) do
        if v then
            if found then return "multi" end
            found = k
        end
    end
    return found
end

local function chooser()
    local FileManager = require("apps/filemanager/filemanager")
    local fm = FileManager.instance
    return fm, fm and fm.file_chooser
end

local function refresh()
    local _fm, fc = chooser()
    if not fc then return end
    if fc.clearSortingCache then pcall(fc.clearSortingCache, fc) end
    fc:refreshPath()
end

local header_tb
local rebuild

local function set_status(key)
    local FileChooser = require("ui/widget/filechooser")
    FileChooser.show_filter = FileChooser.show_filter or {}
    FileChooser.show_filter.status = key and { [key] = true } or nil
    G_reader_settings:saveSetting("show_filter", FileChooser.show_filter)
    if CT().active() then -- a tab or status filter leaves Collections
        CT().leave()
        return
    end
    refresh()
    rebuild()
end

-- FILTER / SORT: Kinda's drop-down card under the header row (✓ marks the current one)
local function choose(title, items)
    local list = {}
    for __, it in ipairs(items) do
        list[#list + 1] = { text = it.text .. (it.checked and "  ✓" or ""), run = it.callback }
    end
    local tb = header_tb
    local below = tb and ((tb._kinda_y or 0) + tb.titlebar_height - (tb._kinda_bar_h or 0)) or nil
    local ok, shown = pcall(function()
        return require("kinda/popup").show(list, { anchor_y = below, title = (not below) and title or nil })
    end)
    if ok and shown then return end
    -- fallback: KOReader's button dialog
    local UIManager = require("ui/uimanager")
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    local buttons = {}
    for __, it in ipairs(items) do
        table.insert(buttons, {{
            text = it.text .. (it.checked and "  ✓" or ""),
            align = "left",
            callback = function() UIManager:close(dialog); it.callback() end,
        }})
    end
    dialog = ButtonDialog:new{ title = title, title_align = "center", buttons = buttons }
    UIManager:show(dialog)
end

local function show_filter()
    local in_colls = CT().active()
    local cur = current_status()
    local items = {{ text = _("All"), checked = cur == nil and not in_colls, callback = function() set_status(nil) end }}
    for __, s in ipairs(STATUS) do
        items[#items + 1] = { text = s.label, checked = cur == s.key and not in_colls,
                              callback = function() set_status(s.key) end }
    end
    if require("kinda/collections").supported() then
        items[#items + 1] = { text = _("Collections"), checked = in_colls, callback = function()
            local FileChooser = require("ui/widget/filechooser")
            if FileChooser.show_filter and FileChooser.show_filter.status then -- collections show every book
                FileChooser.show_filter.status = nil
                G_reader_settings:saveSetting("show_filter", FileChooser.show_filter)
            end
            CT().show_list()
        end }
    end
    choose(_("Filter"), items)
end

local function show_sort()
    local cur = G_reader_settings:readSetting("collate", "strcoll")
    local v = CT().view()
    local in_one = v and v.kind == "one"
    local coll_order = in_one and Settings.get("collection_order")
    local items = {}
    if in_one then
        items[#items + 1] = { text = _("Collection order"), checked = coll_order, callback = function()
            Settings.set("collection_order", true); refresh()
        end }
    end
    local have = available_collates()
    for __, s in ipairs(SORT) do
        if not have or have[s.key] then
            items[#items + 1] = { text = s.label, checked = cur == s.key and not coll_order, callback = function()
                if in_one then Settings.set("collection_order", false) end
                G_reader_settings:saveSetting("collate", s.key); refresh()
            end }
        end
    end
    items[#items + 1] = { text = _("Reverse order"), checked = G_reader_settings:isTrue("reverse_collate"),
        callback = function() G_reader_settings:flipNilOrFalse("reverse_collate"); refresh() end }
    choose(_("Sort by"), items)
end

local function build(width)
    local Blitbuffer = require("ffi/blitbuffer")
    local Font = require("ui/font")
    local Geom = require("ui/geometry")
    local Size = require("ui/size")
    local Button = require("ui/widget/button")
    local TextWidget = require("ui/widget/textwidget")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local OverlapGroup = require("ui/widget/overlapgroup")
    local LeftContainer = require("ui/widget/container/leftcontainer")
    local RightContainer = require("ui/widget/container/rightcontainer")
    local Screen = require("device").screen

    local h = height()
    local pad = math.floor(Screen:getWidth() * 0.042) - Size.padding.small
    local in_colls = CT().active()
    local cur = current_status()
    local CenterContainer = require("ui/widget/container/centercontainer")
    local function btn(text, bold, cb)
        local b = Button:new{ text = text, text_font_face = "cfont", text_font_size = 17,
            text_font_bold = bold == true, bordersize = 0, radius = 0, padding = Size.padding.small,
            margin = 0, height = h, callback = cb }
        -- older Button ignores height: keep the row h tall (no change where it doesn't)
        local bs = b:getSize()
        return CenterContainer:new{ dimen = Geom:new{ w = bs.w, h = math.max(h, bs.h) }, b }
    end
    local function sep()
        return TextWidget:new{ text = " | ", face = Font:getFace("cfont", 17), fgcolor = Blitbuffer.COLOR_DARK_GRAY }
    end

    local left = HorizontalGroup:new{ align = "center", HorizontalSpan:new{ width = pad } }
    for i, q in ipairs(QUICK) do
        if i > 1 then table.insert(left, sep()) end
        table.insert(left, btn(q.label, cur == q.key and not in_colls, function() set_status(q.key) end))
    end
    local custom = in_colls or (cur and cur ~= "reading" and cur ~= "complete")
    local right = HorizontalGroup:new{
        align = "center",
        btn((custom and "● " or "") .. _("FILTER"), custom, show_filter),
        HorizontalSpan:new{ width = Screen:scaleBySize(6) },
        btn(_("SORT"), false, show_sort),
        HorizontalSpan:new{ width = pad },
    }
    local dimen = Geom:new{ w = width, h = h }
    local row = OverlapGroup:new{ dimen = dimen,
        LeftContainer:new{ dimen = dimen, left }, RightContainer:new{ dimen = dimen, right } }
    if not in_colls then return row end

    -- "Showing: Collections ✕" (Kindle), under the tabs; a tap on its right end is ✕
    local InputContainer = require("ui/widget/container/inputcontainer")
    local GestureRange = require("ui/gesturerange")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local bh = bar_height()
    local S = function(v) return Screen:scaleBySize(v) end
    local side = math.floor(Screen:getWidth() * 0.042)
    local box_w, box_h = width - 2 * side, bh - S(10)
    local Bar = InputContainer:extend{}
    function Bar:init()
        self.dimen = Geom:new{ x = 0, y = 0, w = width, h = bh }
        self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } } }
        local f = Font:getFace("cfont", 17)
        self.t1 = TextWidget:new{ text = _("Showing:") .. " ", face = f, bold = true }
        self.close_w = S(44)
        self.t2 = TextWidget:new{ text = CT().label() or "", face = f,
            max_width = box_w - S(14) - self.t1:getSize().w - self.close_w - S(8) }
        self.x = TextWidget:new{ text = "✕", face = Font:getFace("cfont", 20) }
    end
    function Bar:getSize() return Geom:new{ w = width, h = bh } end
    function Bar:paintTo(bb, x, y)
        self.dimen.x, self.dimen.y = x, y
        local bx, by = x + side, y
        bb:paintRect(bx, by, box_w, box_h, Blitbuffer.COLOR_WHITE)
        bb:paintBorder(bx, by, box_w, box_h, math.max(1, S(1)), Blitbuffer.COLOR_BLACK)
        local th = self.t1:getSize().h
        local ty = by + math.floor((box_h - th) / 2)
        self.t1:paintTo(bb, bx + S(14), ty)
        self.t2:paintTo(bb, bx + S(14) + self.t1:getSize().w, ty)
        local xs = self.x:getSize()
        self.x:paintTo(bb, bx + box_w - math.floor((self.close_w + xs.w) / 2),
            by + math.floor((box_h - xs.h) / 2))
    end
    function Bar:onTap(_, ges)
        if ges and ges.pos and ges.pos.x >= self.dimen.x + side + box_w - self.close_w - S(20)
                and ges.pos.y < self.dimen.y + box_h then
            CT().back()
            return true
        end
    end
    function Bar:free()
        self.t1:free(); self.t2:free(); self.x:free()
    end
    return VerticalGroup:new{ align = "left", row, Bar:new{} }
end

local function place(tb)
    local width = tb.width or require("device").screen:getWidth()
    if tb._kinda_header then
        for i = #tb, 1, -1 do if tb[i] == tb._kinda_header then table.remove(tb, i) end end
        tb._kinda_header:free()
    end
    local header = build(width)
    header.overlap_offset = { 0, tb.titlebar_height - height() - (tb._kinda_bar_h or 0) }
    tb._kinda_header = header
    table.insert(tb, header)
    header_tb = tb
end

-- ---------------------------------------------------------------- top area
-- Replaces KOReader's title, folder line and home/+ icons with a Kindle-like
-- clock/battery row and a search box (⋮ opens KOReader's + menu).
local function top_layout(tb)
    local Screen = require("device").screen
    local S = function(v) return Screen:scaleBySize(v) end
    local sw = tb.width or Screen:getWidth()
    local pad = math.floor(sw * 0.042)
    local zone = tb.titlebar_height - height() - (tb._kinda_bar_h or 0)
    local status_h = S(30)
    local search_h = math.min(S(44), zone - status_h - S(6))
    local more_w = S(40)
    local cart_w = require("kinda/store/cart").enabled() and S(44) or 0
    return {
        pad = pad, zone = zone, status_h = status_h,
        search = { x = pad, y = status_h + S(2), w = sw - 2 * pad - more_w - S(8) - cart_w, h = search_h },
        cart = cart_w > 0 and { x = sw - pad - more_w - cart_w, y = status_h, w = cart_w, h = search_h + S(4) } or nil,
        more = { x = sw - pad - more_w, y = status_h, w = more_w + pad, h = search_h + S(4) },
    }
end

local function paint_top(tb, bb, x, y)
    local Blitbuffer = require("ffi/blitbuffer")
    local Device = require("device")
    local Font = require("ui/font")
    local IconWidget = require("ui/widget/iconwidget")
    local TextWidget = require("ui/widget/textwidget")
    local S = function(v) return Device.screen:scaleBySize(v) end
    local L = top_layout(tb)
    local sw = tb.width or Device.screen:getWidth()
    bb:paintRect(x, y, sw, L.zone, Blitbuffer.COLOR_WHITE)
    local f = Font:getFace("cfont", 15)
    local ty = y + math.floor((L.status_h - S(18)) / 2)
    local t = TextWidget:new{ text = os.date(G_reader_settings:isTrue("twelve_hour_clock") and "%I:%M %p" or "%H:%M"), face = f }
    t:paintTo(bb, x + L.pad, ty); t:free()
    local power = Device:getPowerDevice()
    local cap = power and power.getCapacity and power:getCapacity()
    if cap then
        t = TextWidget:new{ text = cap .. "%", face = f }
        t:paintTo(bb, x + sw - L.pad - t:getSize().w, ty); t:free()
    end
    local r = L.search
    bb:paintBorder(x + r.x, y + r.y, r.w, r.h, S(2), Blitbuffer.COLOR_BLACK, math.floor(r.h / 2))
    local isz = S(22)
    local icon = IconWidget:new{ icon = "appbar.search", width = isz, height = isz }
    icon:paintTo(bb, x + r.x + S(14), y + r.y + math.floor((r.h - isz) / 2)); icon:free()
    -- in select mode, say so here (KOReader shows it in the title bar Kinda covers)
    local label = _("Search your library")
    local bold = false
    local fm = chooser()
    if fm and fm.selected_files then
        local n = 0
        for _ in pairs(fm.selected_files) do n = n + 1 end
        label = n == 0 and _("Tap books to select them · ⋮ for actions")
            or T(_("%1 selected · ⋮ for actions"), n)
        bold = true
    end
    t = TextWidget:new{ text = label, face = Font:getFace("cfont", 17), bold = bold,
        max_width = r.w - S(14) - isz - S(10) - S(14) }
    t:paintTo(bb, x + r.x + S(14) + isz + S(10), y + r.y + math.floor((r.h - t:getSize().h) / 2)); t:free()
    if L.cart then
        local csz = S(28)
        require("kinda/store/cart").paint(bb, x + L.cart.x + math.floor((L.cart.w - csz) / 2),
            y + r.y + math.floor((r.h - csz) / 2), csz)
    end
    -- ⋮ (three dots)
    local m = L.more
    local cx = x + m.x + math.floor((m.w - L.pad) / 2)
    local dot = S(5)
    for i = -1, 1 do
        bb:paintRoundedRect(cx - math.floor(dot / 2), y + r.y + math.floor(r.h / 2) + i * S(9) - math.floor(dot / 2),
            dot, dot, Blitbuffer.COLOR_BLACK, math.floor(dot / 2))
    end
end

local function top_tap(tb, ges)
    local L = top_layout(tb)
    local px, py = ges.pos.x - (tb._kinda_x or 0), ges.pos.y - (tb._kinda_y or 0)
    local function inside(r) return px >= r.x and px < r.x + r.w and py >= r.y and py < r.y + r.h end
    local fm = chooser()
    if not fm then return end
    if inside(L.search) then
        if not require("kinda/search").show() and fm.filesearcher then fm.filesearcher:onShowFileSearch() end
        return true
    elseif L.cart and inside(L.cart) then
        require("kinda/store/cart").open()
        return true
    elseif inside(L.more) then
        -- Kinda's drop-down; in select mode, Kinda's select menu
        local below = (tb._kinda_y or 0) + L.more.y + L.more.h
        local shown
        if fm.selected_files then shown = require("kinda/select_mode").show(fm, below)
        else shown = require("kinda/library_menu").show(fm, below) end
        if not shown and fm.onShowPlusMenu then fm:onShowPlusMenu() end
        return true
    end
end

local function take_over_top(tb)
    local orig_paint = tb.paintTo
    tb.paintTo = function(self, bb, x, y)
        self._kinda_x, self._kinda_y = x, y
        orig_paint(self, bb, x, y)
        paint_top(self, bb, x, y)
    end
    local orig_handle = tb.handleEvent
    tb.handleEvent = function(self, ev)
        local ges = ev.handler == "onGesture" and ev.args and ev.args[1]
        if ges and ges.pos and self._kinda_y then
            local py = ges.pos.y - self._kinda_y
            if py >= 0 and py < top_layout(self).zone then
                -- search box and ⋮ are ours; anything else skips KOReader's hidden
                -- title icons and goes on to the file browser (e.g. its top menu)
                if ges.ges == "tap" and top_tap(self, ges) then return true end
                return false
            end
        end
        return orig_handle(self, ev)
    end
end

rebuild = function()
    if not header_tb then return end
    pcall(place, header_tb)
    local fm = chooser()
    if fm then require("ui/uimanager"):setDirty(fm.show_parent or fm, "ui") end
end

function M.install()
    -- Like a Kindle, the Library lists every book (books in folders too, such as the
    -- Store folder) instead of folders. KOReader's own "flat view", switched on for
    -- this session only, so turning Kinda off brings folders back.
    if Settings.get("library_flat") then
        require("ui/widget/filechooser").show_flat_view = true
    end
    local TitleBar = require("ui/widget/titlebar")
    local orig_new = TitleBar.new
    TitleBar.new = function(cls, t, ...)
        local is_fm = false
        if type(t) == "table" and Settings.get("library_header") then
            local info = debug.getinfo(2, "S")
            is_fm = (info and info.source or ""):find("apps/filemanager/filemanager%.lua$") ~= nil
        end
        local bar_h = 0
        if is_fm then -- room for the header row, and a full-size search box above it
            bar_h = bar_height()
            t.bottom_v_padding = (t.bottom_v_padding or 0) + height() + bar_h + require("device").screen:scaleBySize(14)
        end
        local tb = orig_new(cls, t, ...)
        if is_fm then
            tb._kinda_bar_h = bar_h
            local ok, err = pcall(place, tb)
            if not ok then logger.warn("Kinda: library header failed:", err) end
            ok, err = pcall(take_over_top, tb)
            if not ok then logger.warn("Kinda: library top failed:", err) end
        end
        return tb
    end
end

function M.rebuild() rebuild() end

return M
