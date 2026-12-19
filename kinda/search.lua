-- Kinda search: "Search your library", the Kindle way.
--   ┌──────────────────────────────────────┐
--   │ ⌕  Search your library               │  Cancel
--   └──────────────────────────────────────┘
--   RECENT SEARCHES
--   morisaki
--   carnegie
-- The keyboard opens at once. Search matches titles, authors and file names in
-- every library folder (home + extra), ignoring case and accents; every word
-- typed must match. Results show in Kinda's book list (tap to read, hold for
-- the book menu). KOReader's own file search stays in its menus.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template
local logger = require("logger")
local Settings = require("kinda/settings")

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}

local MAX_RECENT = 6

-- ---------------------------------------------------------------- matching
local function norm(s) return require("kinda/goodreads/match").norm(s or "") end

local function recent()
    local t = Settings.get("recent_searches")
    return type(t) == "table" and t or {}
end

local function remember(q)
    local out = { q }
    for __, r in ipairs(recent()) do
        if r:lower() ~= q:lower() and #out < MAX_RECENT then out[#out + 1] = r end
    end
    Settings.set("recent_searches", out)
end

--- Books in the library folders matching every word of q, A–Z by title.
function M.find(q)
    local words = {}
    for w in norm(q):gmatch("%S+") do words[#words + 1] = w end
    if #words == 0 then return {} end
    local hits = {}
    -- the shared index: titles, authors and file names, already normalised
    for __, e in ipairs(require("kinda/book_index").search_entries()) do
        local all = true
        for __, w in ipairs(words) do
            if not e.hay:find(w, 1, true) then all = false; break end
        end
        if all then hits[#hits + 1] = e end
    end
    table.sort(hits, function(a, b) return a.key < b.key end)
    local files = {}
    for __, h in ipairs(hits) do files[#files + 1] = h.file end
    return files
end

local function open_book(file)
    local FileManager = require("apps/filemanager/filemanager")
    pcall(function() require("kinda/home").close() end)
    require("apps/filemanager/filemanagerutil").openFile(FileManager.instance, file)
end

local function show_results(q)
    local Index = require("kinda/book_index")
    if not Index.is_warm() then
        -- the first search scans the library: say so, then search on the next tick
        local InfoMessage = require("ui/widget/infomessage")
        local msg = InfoMessage:new{ text = _("Searching…") }
        UIManager:show(msg)
        UIManager:forceRePaint()
        UIManager:nextTick(function()
            Index.books()
            UIManager:close(msg)
            show_results(q)
        end)
        return
    end
    local files = Index.timed("search", M.find, q)
    local list
    list = require("kinda/book_list").show{
        title = T(N_("“%2”: 1 book", "“%2”: %1 books", #files), #files, q),
        files = files,
        empty = T(_("No books in your library match “%1”."), q),
        on_open = open_book,
        on_hold = function(file, l)
            require("kinda/book_menu").show(file, {
                on_open = function(f) l:close(); open_book(f) end,
                on_change = function() l:set_files(M.find(q)) end,
            })
        end,
    }
    return list
end

-- ---------------------------------------------------------------- the page
local Page = InputContainer:extend{
    name = "kinda_search",
    covers_fullscreen = true,
    -- like KOReader's input dialog: physical-keyboard keys reach the text field
    -- even while the on-screen keyboard is on top
    is_always_active = true,
}

function Page:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.pad = math.floor(sw * 0.042)
    self.f = Font:getFace("cfont", F(17))
    self.f_head = Font:getFace("cfont", F(14))
    local cancel = TextWidget:new{ text = _("Cancel"), face = self.f }
    self.cancel_w = cancel:getSize().w + S(20)
    cancel:free()
    self.box = Geom:new{ x = self.pad, y = S(16), w = sw - 2 * self.pad - self.cancel_w - S(8), h = S(48) }
    self.icon_sz = S(22)
    local in_x = self.box.x + S(14) + self.icon_sz + S(8)
    self.input_pos = { x = in_x, y = self.box.y + S(3) }
    self.input = require("ui/widget/inputtext"):new{
        text = "",
        hint = _("Search your library"),
        face = self.f,
        width = self.box.x + self.box.w - S(14) - in_x,
        height = self.box.h - S(6) - 2 * S(4), -- inside the border (padding is added around it)
        bordersize = 0, padding = S(4), margin = 0,
        scroll = false,
        focused = true,
        parent = self,
        enter_callback = function() self:submit() end,
    }
    self[1] = self.input -- so taps in the box reach the text field
    self.list_y = self.box.y + self.box.h + S(52)
    self.row_h = math.floor(sh * R(0.065))
    self.recent = recent()
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    if Device:hasKeys() then
        self.key_events = {
            Close = { { Device.input.group.Back } },
            Submit = { { "Press" } }, -- Enter on a physical keyboard
        }
    end
end

function Page:paintTo(bb, x, y)
    local sw, sh = self.dimen.w, self.dimen.h
    bb:paintRect(x, y, sw, sh, Blitbuffer.COLOR_WHITE)
    local b = self.box
    self.input:paintTo(bb, x + self.input_pos.x, y + self.input_pos.y)
    -- the rounded box after the text field, so the field's background can't cover it
    bb:paintBorder(x + b.x, y + b.y, b.w, b.h, S(2), Blitbuffer.COLOR_BLACK, math.floor(b.h / 2))
    local icon = IconWidget:new{ icon = "appbar.search", width = self.icon_sz, height = self.icon_sz }
    icon:paintTo(bb, x + b.x + S(14), y + b.y + math.floor((b.h - self.icon_sz) / 2)); icon:free()
    local c = TextWidget:new{ text = _("Cancel"), face = self.f }
    c:paintTo(bb, x + sw - self.pad - c:getSize().w, y + b.y + math.floor((b.h - c:getSize().h) / 2)); c:free()
    if #self.recent > 0 then
        local h = TextWidget:new{ text = _("RECENT SEARCHES"), face = self.f_head, bold = true }
        h:paintTo(bb, x + self.pad, y + self.list_y - h:getSize().h - S(6)); h:free()
        for i, q in ipairs(self.recent) do
            local ry = y + self.list_y + (i - 1) * self.row_h
            local t = TextWidget:new{ text = q, face = self.f, max_width = sw - 2 * self.pad }
            t:paintTo(bb, x + self.pad, ry + math.floor((self.row_h - t:getSize().h) / 2)); t:free()
            bb:paintRect(x + self.pad, ry + self.row_h - 1, sw - 2 * self.pad, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
end

function Page:onTap(_, ges)
    local p = ges and ges.pos
    if not p then return true end
    local b = self.box
    if p.y >= b.y and p.y < b.y + b.h then
        if p.x >= b.x + b.w then self:close() return true end
        self.input:onShowKeyboard()
        return true
    end
    local i = math.floor((p.y - self.list_y) / self.row_h) + 1
    if p.y >= self.list_y and self.recent[i] then
        self:submit(self.recent[i])
    end
    return true
end

function Page:submit(q)
    q = q or self.input:getText() or ""
    q = q:gsub("^%s+", ""):gsub("%s+$", "")
    if q == "" then return end
    remember(q)
    self:close()
    UIManager:nextTick(function()
        local ok, err = pcall(show_results, q)
        if not ok then logger.warn("Kinda search:", err) end
    end)
end

function Page:onClose() self:close(); return true end
function Page:onSubmit() self:submit(); return true end

function Page:close()
    pcall(self.input.onCloseKeyboard, self.input)
    UIManager:close(self, "ui")
end

function M.show()
    local ok, p = pcall(Page.new, Page, {})
    if not ok then
        logger.warn("Kinda: search page failed:", p)
        return false
    end
    UIManager:show(p, "ui")
    p.input:onShowKeyboard()
    return true
end

return M
