-- Kinda Home: a full-screen, Kindle-like start page shown above KOReader's file browser.
--   clock/battery · search box · YOUR LIBRARY (current + 2 recent) · UP NEXT list ·
--   NEW IN YOUR LIBRARY cover row
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Event = require("ui/event")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local Data = require("kinda/data")

local Screen = Device.screen
local function S(v) return Screen:scaleBySize(v) end

local M = {}
local current -- the Home widget on screen, if any

local function fm() return require("apps/filemanager/filemanager").instance end

local function face(name, size)
    local ok, f = pcall(Font.getFace, Font, name, size)
    return ok and f or Font:getFace("cfont", size)
end

-- ---------------------------------------------------------------- actions
local function free_infos(infos)
    if type(infos) ~= "table" then return end
    for _, inf in pairs(infos) do
        if type(inf) == "table" and inf.cover and inf.cover.free then
            pcall(inf.cover.free, inf.cover)
            inf.cover = nil
        end
    end
end

local function close_home()
    if current then
        local w = current
        current = nil
        UIManager:close(w)
        collectgarbage("step", 200)
    end
end
M.close = close_home

local function open_book(file)
    close_home()
    require("kinda/compat").open_file(fm(), file)
end

local function book_menu(file)
    require("kinda/book_menu").show(file, { on_open = open_book })
end

local function open_library(collate)
    -- "Your library" always lands on the books (ALL), not on Collections
    pcall(function() require("kinda/collection_tiles").leave() end)
    if collate then
        G_reader_settings:saveSetting("collate", collate)
        local f = fm()
        if f and f.file_chooser then f.file_chooser:refreshPath() end
    end
    close_home()
end

-- "Up next" and "+N MORE": Kinda's own list of every book up next
local function open_up_next(files)
    require("kinda/book_list").show{
        title = _("Up next"),
        files = files or {},
        on_open = open_book,
        on_hold = function(file, list)
            require("kinda/book_menu").show(file, { on_open = function(f)
                if list then list:close() end
                open_book(f)
            end })
        end,
    }
end

local function search()
    if require("kinda/search").show() then return end
    local f = fm()
    if f and f.filesearcher and f.filesearcher.onShowFileSearch then
        f.filesearcher:onShowFileSearch()
    end
end

-- ---------------------------------------------------------------- data
-- YOUR LIBRARY shows books from the library folders only (home + extra).
-- Reading history also holds things like KOReader's Quickstart Guide
-- (koreader/help/), which isn't one of your books.
local function in_home(f)
    local roots = require("kinda/library_folders").roots()
    if #roots == 0 then return true end
    for _, root in ipairs(roots) do
        if f:sub(1, #root + 1) == root .. "/" then return true end
    end
    return false
end

local function gather()
    local recent = {}
    local cur = Data.current_book()
    if cur and in_home(cur) then recent[1] = cur end
    for _, f in ipairs(Data.recent_files(8)) do
        if #recent >= 3 then break end
        if f ~= recent[1] and in_home(f) then recent[#recent + 1] = f end
    end
    local all = Data.library_files()
    local shown = {}
    for _, f in ipairs(recent) do shown[f] = true end
    for _, b in ipairs(all) do -- fill the block when history is short
        if #recent >= 3 then break end
        if not shown[b.file] then recent[#recent + 1] = b.file; shown[b.file] = true end
    end

    local up_next, seen = {}, {}
    for _, f in ipairs(Data.reading_list()) do
        if not shown[f] and not seen[f] then up_next[#up_next + 1] = f; seen[f] = true end
    end
    for _, b in ipairs(all) do
        if not shown[b.file] and not seen[b.file] and not Data.book_state(b.file) then
            up_next[#up_next + 1] = b.file; seen[b.file] = true
        end
    end

    local new_row = {}
    for _, b in ipairs(all) do
        new_row[#new_row + 1] = b.file
        if #new_row >= 10 then break end -- landscape fits more than portrait's 5
    end
    return recent, up_next, new_row
end

-- ---------------------------------------------------------------- widget
local Home = InputContainer:extend{
    name = "kinda_home",
    covers_fullscreen = true,
    modal = false,
}

function Home:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Hold = { GestureRange:new{ ges = "hold", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then
        self.key_events = { Back = { { Device.input.group.Back } } }
    end
    self.scaled = {}
    self.infos = {}
    self:layout()
end

function Home:info(file, want_cover)
    local existing = self.infos[file]
    if existing then
        if want_cover and not existing.cover and not existing._no_cover then
            existing = nil
        else
            return existing
        end
    end
    local inf = Data.info(file, want_cover == true)
    if want_cover then
        inf._no_cover = (inf.cover == nil)
    end
    self.infos[file] = inf
    return inf
end

function Home:layout()
    local sw, sh = self.dimen.w, self.dimen.h
    local margin = math.floor(sw * 0.042) -- Kindle-like side margins
    self.margin = margin
    self.status_h = S(30)
    local Navbar = require("kinda/navbar")
    self.nav = Navbar.enabled() and Navbar.layout(sw) or nil
    local bottom = sh - (self.nav and (self.nav.h + self.nav.overflow) or 0)
    local W = sw - 2 * margin
    local top = self.status_h
    local H = bottom - top - margin
    self.W, self.H, self.top = W, H, top

    self.f_head = Font:getFace("cfont", 16)
    self.f_search = Font:getFace("cfont", 17)
    self.f_status = Font:getFace("cfont", 15)
    self.f_title = face("NotoSerif-Regular.ttf", 16)
    self.f_author = face("NotoSerif-Italic.ttf", 13)
    self.f_badge = Font:getFace("cfont", 10)

    local recent, up_next, new_row = require("kinda/book_index").timed("home", gather)
    local regions = {}
    local function region(rect, tap, hold) regions[#regions + 1] = { rect = rect, tap = tap, hold = hold } end
    local function opener(f) return function() open_book(f) end end
    local function menuer(f) return function() book_menu(f) end end

    local search_h, head_h, gap = S(44), S(30), S(12)
    local Cart = require("kinda/store/cart")
    local cart_w = Cart.enabled() and S(48) or 0
    self.search_rect = Geom:new{ x = 0, y = S(2), w = W - (cart_w > 0 and cart_w + S(10) or 0), h = search_h }
    region(self.search_rect, search)
    self.cart_rect = nil
    if cart_w > 0 then
        self.cart_rect = Geom:new{ x = W - cart_w, y = S(2), w = cart_w, h = search_h }
        region(self.cart_rect, Cart.open)
    end

    local block_top = self.search_rect.y + search_h + gap
    local block_h = math.floor(H * 0.53)
    local big_h = block_h - head_h
    local big_w = math.floor(big_h * 2 / 3)
    local small_gap = S(10)
    local small_h = math.floor((big_h - small_gap) / 2)
    local small_w = math.floor(small_h * 2 / 3)
    local max_left = math.floor(W * 0.6)
    if big_w + small_gap + small_w > max_left then
        local k = max_left / (big_w + small_gap + small_w)
        big_h = math.floor(big_h * k); big_w = math.floor(big_h * 2 / 3)
        small_h = math.floor((big_h - small_gap) / 2); small_w = math.floor(small_h * 2 / 3)
    end
    local right_x = big_w + small_gap + small_w + S(22)
    local right_w = W - right_x
    self.block_top, self.head_h, self.right_x, self.right_w = block_top, head_h, right_x, right_w
    local left_head_w = big_w + small_gap + small_w

    region(Geom:new{ x = 0, y = block_top, w = left_head_w, h = head_h }, function() open_library() end)
    local function show_up_next() open_up_next(up_next) end
    region(Geom:new{ x = right_x, y = block_top, w = right_w, h = head_h }, show_up_next)

    local covers = {}
    local cy = block_top + head_h
    if recent[1] then covers[#covers + 1] = { file = recent[1], rect = Geom:new{ x = 0, y = cy, w = big_w, h = big_h } } end
    if recent[2] then covers[#covers + 1] = { file = recent[2], rect = Geom:new{ x = big_w + small_gap, y = cy, w = small_w, h = small_h } } end
    if recent[3] then covers[#covers + 1] = { file = recent[3], rect = Geom:new{ x = big_w + small_gap, y = cy + big_h - small_h, w = small_w, h = small_h } } end

    -- up next list spans exactly the big cover height
    local more_h = S(34)
    local item_h = math.floor((big_h - more_h) / 3)
    local list = {}
    for i = 1, math.min(3, #up_next) do
        local rect = Geom:new{ x = right_x, y = cy + (i - 1) * item_h, w = right_w, h = item_h }
        list[#list + 1] = { file = up_next[i], rect = rect }
        region(rect, opener(up_next[i]), menuer(up_next[i]))
    end
    self.more = #up_next - #list
    self.more_rect = Geom:new{ x = right_x, y = cy + big_h - more_h, w = right_w, h = more_h }
    if self.more > 0 then region(self.more_rect, show_up_next) end
    self.list = list

    self.divider_y = block_top + block_h + gap
    local row_top = self.divider_y + gap
    self.row_top = row_top
    region(Geom:new{ x = 0, y = row_top, w = W, h = head_h }, function() open_library("date") end)
    local n, row_gap = 5, S(10)
    local cw = math.floor((W - row_gap * (n - 1)) / n)
    local ch = math.min(H - row_top - head_h, math.floor(cw * 1.5))
    if ch < math.floor(cw * 1.5) then
        -- landscape: the row is short, so keep covers book-shaped and fit more
        cw = math.floor(ch * 2 / 3)
        n = math.max(1, math.min(10, math.floor((W + row_gap) / (cw + row_gap))))
        row_gap = n > 1 and math.floor((W - n * cw) / (n - 1)) or 0
    end
    for i, f in ipairs(new_row) do
        if i > n then break end
        covers[#covers + 1] = { file = f, rect = Geom:new{ x = (i - 1) * (cw + row_gap), y = row_top + head_h, w = cw, h = ch } }
    end
    for _, c in ipairs(covers) do region(c.rect, opener(c.file), menuer(c.file)) end
    self.covers = covers
    self.regions = regions
end

function Home:hit(ges)
    if not (ges and ges.pos) then return end
    local px, py = ges.pos.x - self.margin, ges.pos.y - self.top
    for i = #self.regions, 1, -1 do
        local r = self.regions[i]
        if px >= r.rect.x and px < r.rect.x + r.rect.w and py >= r.rect.y and py < r.rect.y + r.rect.h then
            return r
        end
    end
end

function Home:onTap(_, ges)
    if self.nav and ges and ges.pos then
        local ny = self.dimen.h - self.nav.h
        if require("kinda/navbar").tap(self.nav, ges.pos.x, ges.pos.y - ny) then return true end
    end
    local r = self:hit(ges)
    if r and r.tap then r.tap() end
    return true
end

function Home:onHold(_, ges)
    local r = self:hit(ges)
    if r and r.hold then r.hold() end
    return true
end

-- Swipe down from the top edge: the control centre
function Home:onSwipe(_, ges)
    if ges and ges.direction == "south" and ges.pos and ges.pos.y < self.dimen.h * 0.2 then
        local CC = require("kinda/control_centre")
        if CC.enabled() then CC.show() end
    end
    return true
end

function Home:onBack()
    -- Default: Back on Home does nothing (like a Kindle). With "Home: Back button exits KOReader"
    -- on, it leaves KOReader instead, so devices whose Back button is also their way home
    -- (e.g. Android e-readers with a launcher) aren't stuck on Home.
    if require("kinda/settings").get("home_back_exits") then
        -- KOReader's own Exit event (what its Exit menu item sends), so the file browser closes
        -- and SaveSettings reaches every plugin. A bare UIManager:quit() would skip that.
        local FileManager = require("apps/filemanager/filemanager")
        if FileManager.instance then
            FileManager.instance:handleEvent(require("ui/event"):new("Exit"))
        else
            require("ui/uimanager"):quit()
        end
    end
    return true
end

function Home:onCloseWidget()
    for _, bb in pairs(self.scaled) do if bb then bb:free() end end
    self.scaled = {}
    free_infos(self.infos)
    self.infos = {}
    if self.clock_task then UIManager:unschedule(self.clock_task) end
    -- Opening a book (or anything else that closes Home) stops the fill.
    require("kinda/home_fill").stop()
    if current == self then current = nil end
end

local function text(bb, str, f, x, y, max_w, bold, color)
    local t = TextWidget:new{ text = str, face = f, bold = bold, max_width = max_w,
        fgcolor = color or Blitbuffer.COLOR_BLACK }
    t:paintTo(bb, x, y)
    local w = t:getSize().w
    t:free()
    return w
end

function Home:paint_cover(bb, x, y, c, badge)
    local r = c.rect
    local key = c.file .. "@" .. r.w .. "x" .. r.h
    local sbb = self.scaled[key]
    local inf = self:info(c.file, not sbb)
    x, y = x + r.x, y + r.y
    if sbb or inf.cover then
        if not sbb then
            local cw, ch = inf.cover:getWidth(), inf.cover:getHeight()
            local s = math.max(r.w / cw, r.h / ch) -- fill the tile, crop the overflow
            sbb = inf.cover:scale(math.max(r.w, math.ceil(cw * s)), math.max(r.h, math.ceil(ch * s)))
            self.scaled[key] = sbb
            -- Free the full-resolution BookInfoManager cover immediately after scaling.
            if inf.cover.free then pcall(inf.cover.free, inf.cover) end
            inf.cover = nil
        end
        bb:blitFrom(sbb, x, y, math.floor((sbb:getWidth() - r.w) / 2),
            math.floor((sbb:getHeight() - r.h) / 2), r.w, r.h)
    else
        bb:paintRect(x, y, r.w, r.h, Blitbuffer.COLOR_LIGHT_GRAY)
        local tb = TextBoxWidget:new{ text = inf.title, face = Font:getFace("cfont", 12),
            width = r.w - S(8), height = r.h - S(8), height_overflow_show_ellipsis = true,
            alignment = "center" }
        tb:paintTo(bb, x + S(4), y + S(4)); tb:free()
    end
    bb:paintBorder(x, y, r.w, r.h, 1, Blitbuffer.COLOR_DARK_GRAY)
    if badge then
        local pct, status = Data.book_state(c.file)
        local label = status == "complete" and _("READ")
            or (pct and pct > 0 and (math.floor(pct * 100 + 0.5) .. "%")) or nil
        if label then
            local t = TextWidget:new{ text = label, face = self.f_badge, bold = true, fgcolor = Blitbuffer.COLOR_WHITE }
            local tw, th = t:getSize().w + S(8), t:getSize().h + S(4)
            bb:paintRect(x + r.w - tw - S(4), y, tw, th, Blitbuffer.COLOR_BLACK)
            t:paintTo(bb, x + r.w - tw, y + S(2)); t:free()
        end
    end
end

function Home:paint_status(bb)
    local y = math.floor((self.status_h - S(18)) / 2)
    text(bb, os.date(G_reader_settings:isTrue("twelve_hour_clock") and "%I:%M %p" or "%H:%M"),
        self.f_status, self.margin, y)
    local power = Device:getPowerDevice()
    local cap = power and power.getCapacity and power:getCapacity()
    if cap then
        local t = TextWidget:new{ text = cap .. "%", face = self.f_status }
        t:paintTo(bb, self.dimen.w - self.margin - t:getSize().w, y); t:free()
    end
end

function Home:paintTo(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    self:paint_status(bb)
    local ox, oy = x + self.margin, y + self.top
    local W = self.W
    -- search pill
    local r = self.search_rect
    bb:paintBorder(ox + r.x, oy + r.y, r.w, r.h, S(2), Blitbuffer.COLOR_BLACK, math.floor(r.h / 2))
    local isz = S(24)
    local icon = IconWidget:new{ icon = "appbar.search", width = isz, height = isz }
    icon:paintTo(bb, ox + r.x + S(16), oy + r.y + math.floor((r.h - isz) / 2)); icon:free()
    local st = TextWidget:new{ text = _("Search your library"), face = self.f_search }
    st:paintTo(bb, ox + r.x + S(16) + isz + S(12), oy + r.y + math.floor((r.h - st:getSize().h) / 2)); st:free()
    if self.cart_rect then
        local c = self.cart_rect
        local csz = S(30)
        require("kinda/store/cart").paint(bb, ox + c.x + math.floor((c.w - csz) / 2), oy + c.y + math.floor((c.h - csz) / 2), csz)
    end
    -- headings
    local function heading(str, hx, hy, max_w)
        local t = TextWidget:new{ text = str .. "  ›", face = self.f_head, max_width = max_w }
        t:paintTo(bb, ox + hx, oy + hy + math.floor((self.head_h - t:getSize().h) / 2)); t:free()
    end
    heading(_("YOUR LIBRARY"), 0, self.block_top, self.right_x)
    heading(_("UP NEXT"), self.right_x, self.block_top, self.right_w)
    heading(_("NEW IN YOUR LIBRARY"), 0, self.row_top, W)
    -- covers
    for _, c in ipairs(self.covers) do self:paint_cover(bb, ox, oy, c, true) end
    -- up next list
    for i, it in ipairs(self.list) do
        local inf = self:info(it.file, false)
        local ix, iy = ox + it.rect.x, oy + it.rect.y
        local tb = TextBoxWidget:new{ text = inf.title, face = self.f_title, width = it.rect.w }
        local line_h = (tb.getLineHeight and tb:getLineHeight()) or self.f_title.size * 1.3
        local author_h = inf.authors and S(22) or 0
        local max_lines = math.max(1, math.min(2, math.floor((it.rect.h - S(12) - author_h) / line_h)))
        if tb:getSize().h > max_lines * line_h + 1 then
            tb:free()
            tb = TextBoxWidget:new{ text = inf.title, face = self.f_title, width = it.rect.w,
                height = math.floor(max_lines * line_h), height_overflow_show_ellipsis = true }
        end
        tb:paintTo(bb, ix, iy + S(6))
        local tbh = tb:getSize().h
        tb:free()
        if inf.authors then text(bb, inf.authors, self.f_author, ix, iy + S(6) + tbh + S(2), it.rect.w) end
        if i < #self.list or self.more > 0 then
            bb:paintRect(ix, iy + it.rect.h - 1, it.rect.w, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
    if #self.list == 0 then
        local tb = TextBoxWidget:new{ text = _("Add books to your To Be Read collection to see them here."),
            face = self.f_author, width = self.right_w }
        tb:paintTo(bb, ox + self.right_x, oy + self.block_top + self.head_h + S(6)); tb:free()
    end
    if self.more > 0 then
        text(bb, "+" .. self.more .. " " .. _("MORE"), self.f_head, ox + self.more_rect.x, oy + self.more_rect.y + S(8))
    end
    bb:paintRect(ox, oy + self.divider_y, W, 1, Blitbuffer.COLOR_DARK_GRAY)
    if self.nav then require("kinda/navbar").paint(bb, x, y + self.dimen.h - self.nav.h, self.nav, "home") end
end

-- ---------------------------------------------------------------- public

function M.show()
    if current then return current end
    current = Home:new{}
    UIManager:show(current, "full")
    -- keep the clock fresh while Home is up
    local function tick()
        if not current then return end
        UIManager:setDirty(current, "ui", Geom:new{ x = 0, y = 0, w = current.dimen.w, h = current.status_h })
        current.clock_task = tick
        UIManager:scheduleIn(60 - (os.time() % 60), tick)
    end
    UIManager:scheduleIn(60 - (os.time() % 60), tick)
    current.clock_task = tick
    -- Books Home has never seen in the Library have no cover or title on file:
    -- read just those in the background and redraw once (M.refresh doesn't
    -- come back here, so the redraw can't start another fill).
    local files, w, h = {}, 0, 0
    for _, c in ipairs(current.covers or {}) do
        files[#files + 1] = c.file
        w, h = math.max(w, c.rect.w), math.max(h, c.rect.h)
    end
    for _, it in ipairs(current.list or {}) do files[#files + 1] = it.file end
    if w > 0 then
        local ok, err = pcall(require("kinda/home_fill").start, files,
            { max_cover_w = w, max_cover_h = h }, M.refresh)
        if not ok then require("logger").warn("Kinda Home: fill failed:", err) end
    end
    return current
end

function M.is_shown() return current ~= nil end

--- The bottom bar's Home button.
function M.go() return M.show() end

--- Rebuild Home after a book changed (status, Up next, deleted…).
function M.refresh()
    if not current then return end
    for _, bb in pairs(current.scaled) do if bb then bb:free() end end
    free_infos(current.infos)
    current.scaled, current.infos = {}, {}
    current:layout()
    UIManager:setDirty(current, "ui")
end

--- Class-level hooks: KOReader's Home action shows Kinda Home, and Home closes
--- whenever the file browser closes (e.g. a book opened from a dialog).
function M.install()
    local FileManager = require("apps/filemanager/filemanager")
    local orig_onHome = FileManager.onHome
    FileManager.onHome = function(self, ...)
        local r = orig_onHome and orig_onHome(self, ...)
        if require("kinda/settings").get("home") then UIManager:nextTick(M.show) end
        return r
    end
    -- Rotation rebuilds the file browser: rebuild Home for the new size too.
    -- KOReader sets FileManager.rotate = FileManager.reinit when it loads, so
    -- rotate still points at the original and has to be wrapped on its own.
    local function wrap_rebuild(orig)
        return function(self, ...)
            local want = current ~= nil
            close_home()
            local r = orig(self, ...)
            -- KOReader only refreshes the e-ink panel over the new file list, so
            -- the strip under it (Kinda's bottom bar) would keep showing stale
            -- pixels from the other orientation. Refresh the whole screen.
            UIManager:setDirty(nil, "full")
            if want then
                UIManager:nextTick(M.show)
            end
            return r
        end
    end
    FileManager.reinit = wrap_rebuild(FileManager.reinit)
    if FileManager.rotate then FileManager.rotate = wrap_rebuild(FileManager.rotate) end
    local orig_onClose = FileManager.onClose
    FileManager.onClose = function(self, ...)
        close_home()
        return orig_onClose(self, ...)
    end
    local orig_onCloseWidget = FileManager.onCloseWidget
    FileManager.onCloseWidget = function(self, ...)
        close_home()
        if orig_onCloseWidget then return orig_onCloseWidget(self, ...) end
    end
end

return M
