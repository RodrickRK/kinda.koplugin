-- Kinda "Before you go": what you see when you turn past the last page,
-- instead of KOReader's end-of-book pop-up (only when KOReader's end-of-book
-- action is the default pop-up; Tools → Kinda turns it off).
--   Before you go                                        ✕
--   [cover]  The God of Small Things
--            Arundhati Roy
--   How would you rate it?
--            ★  ★  ★  ★  ☆
--   [ Write a review…                                   ]
--   [ Mark as finished ]                 (or ✓ Finished)
--   ───────────────────────────────────────────────────
--   UP NEXT
--   [cover]  Five Feet Apart
--            Rachael Lippincott              [ Read now ]
-- Your stars and review are KOReader's own book rating and review, so they
-- show in Book information, and Settings → Goodreads → Export sends them on.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local logger = require("logger")
local Data = require("kinda/data")

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}

local function face(name, size)
    local ok, f = pcall(Font.getFace, Font, name, size)
    return ok and f or Font:getFace("cfont", size)
end

local Page = InputContainer:extend{
    name = "kinda_before_you_go",
    covers_fullscreen = true,
    ui = nil,
}

function Page:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.file = self.ui.document.file
    self.pad = math.floor(sw * 0.06)
    self.header_h = math.floor(sh * R(0.07))
    self.scaled = {}
    self.next_file = self:find_next()
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    if Device:hasKeys() then self.key_events = { Close = { { Device.input.group.Back } } } end
end

function Page:summary()
    -- KOReader 2024.07 keeps its own copy (status.summary) and saves it over
    -- the book's: use that same table so both stay in step
    local st = self.ui.status
    local s = type(st and st.summary) == "table" and st.summary or self.ui.doc_settings:readSetting("summary")
    if not s then s = {} end
    self.ui.doc_settings:saveSetting("summary", s)
    return s
end

-- ReaderStatus:markBook (KOReader 2024.11 and later), onMarkBook before that
local function mark_fn(status)
    return status and (status.markBook or status.onMarkBook)
end

-- the first Up next book that isn't this one and isn't finished
function Page:find_next()
    for __, f in ipairs(Data.reading_list()) do
        if f ~= self.file then
            local __p, status = Data.book_state(f)
            if status ~= "complete" then return f end
        end
    end
end

function Page:cover(bb, file, x, y, w, h)
    local inf = Data.info(file)
    if inf.cover then
        local sbb = self.scaled[file]
        if not sbb then
            local cw, ch = inf.cover:getWidth(), inf.cover:getHeight()
            local s = math.max(w / cw, h / ch)
            sbb = inf.cover:scale(math.max(w, math.ceil(cw * s)), math.max(h, math.ceil(ch * s)))
            self.scaled[file] = sbb
        end
        bb:blitFrom(sbb, x, y, math.floor((sbb:getWidth() - w) / 2), math.floor((sbb:getHeight() - h) / 2), w, h)
    else
        bb:paintRect(x, y, w, h, Blitbuffer.COLOR_LIGHT_GRAY)
    end
    bb:paintBorder(x, y, w, h, 1, Blitbuffer.COLOR_DARK_GRAY)
    return inf
end

local function pill(bb, x, y, w, h, text, filled)
    local r = math.floor(h / 2)
    if filled then
        bb:paintRoundedRect(x, y, w, h, Blitbuffer.COLOR_BLACK, r)
    else
        bb:paintRoundedRect(x, y, w, h, Blitbuffer.COLOR_WHITE, r)
        bb:paintBorder(x, y, w, h, Screen:scaleBySize(2), Blitbuffer.COLOR_BLACK, r)
    end
    local t = TextWidget:new{ text = text, face = Font:getFace("cfont", F(16)), bold = true, max_width = w - S(16),
        fgcolor = filled and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK }
    t:paintTo(bb, x + math.floor((w - t:getSize().w) / 2), y + math.floor((h - t:getSize().h) / 2)); t:free()
end

-- title (up to two lines) and author beside a cover; returns nothing
local function title_block(bb, inf, x, y, w, h, title_size)
    local title = TextBoxWidget:new{ text = inf.title or "", face = face("NotoSerif-Regular.ttf", F(title_size)),
        width = w, height = math.floor(h * 0.62), height_overflow_show_ellipsis = true }
    local full = TextBoxWidget:new{ text = inf.title or "", face = face("NotoSerif-Regular.ttf", F(title_size)), width = w }
    local th = math.min(full:getSize().h, title:getSize().h)
    full:free()
    local au = inf.authors and TextWidget:new{ text = inf.authors, face = face("NotoSerif-Italic.ttf", F(15)), max_width = w }
    local block = th + (au and (S(6) + au:getSize().h) or 0)
    local ty = y + math.floor((h - block) / 2)
    title:paintTo(bb, x, ty); title:free()
    if au then au:paintTo(bb, x, ty + th + S(6)); au:free() end
end

function Page:paintTo(bb, x, y)
    local sw, sh = self.dimen.w, self.dimen.h
    local hit = {}
    self.hit = hit
    bb:paintRect(x, y, sw, sh, Blitbuffer.COLOR_WHITE)
    -- header
    local t = TextWidget:new{ text = _("Before you go"), face = Font:getFace("cfont", F(20)), bold = true }
    t:paintTo(bb, x + self.pad, y + math.floor((self.header_h - t:getSize().h) / 2)); t:free()
    local isz = S(26)
    local ic = IconWidget:new{ icon = "close", width = isz, height = isz }
    ic:paintTo(bb, x + sw - self.pad - isz, y + math.floor((self.header_h - isz) / 2)); ic:free()
    hit.close = { x = sw - self.pad - isz - S(16), y = 0, w = isz + self.pad + S(16), h = self.header_h }
    bb:paintRect(x, y + self.header_h - S(2), sw, S(2), Blitbuffer.COLOR_BLACK)

    -- this book
    local cy = y + self.header_h + S(24)
    local ch = math.floor(sh * 0.17)
    local cw = math.floor(ch * 2 / 3)
    local inf = self:cover(bb, self.file, x + self.pad, cy, cw, ch)
    title_block(bb, inf, x + self.pad + cw + S(20), cy, sw - 2 * self.pad - cw - S(20), ch, 20)

    -- stars
    local s = self:summary()
    local rating = tonumber(s.rating) or 0
    local ly = cy + ch + S(28)
    t = TextWidget:new{ text = _("How would you rate it?"), face = Font:getFace("cfont", F(17)), bold = true }
    t:paintTo(bb, x + math.floor((sw - t:getSize().w) / 2), ly); t:free()
    local star_face = Font:getFace("cfont", F(44))
    local probe = TextWidget:new{ text = "★", face = star_face }
    local star_w, star_h = probe:getSize().w, probe:getSize().h
    probe:free()
    local gap = S(14)
    local slot = star_w + gap
    local sx = math.floor((sw - (5 * slot - gap)) / 2)
    local sy = ly + S(30)
    hit.stars = {}
    for i = 1, 5 do
        local st = TextWidget:new{ text = i <= rating and "★" or "☆", face = star_face }
        st:paintTo(bb, x + sx + (i - 1) * slot, sy); st:free()
        hit.stars[i] = { x = sx + (i - 1) * slot - math.floor(gap / 2), y = sy - y, w = slot, h = star_h }
    end

    -- review
    local ry = sy + star_h + S(18)
    local rw, rh = sw - 2 * self.pad, math.floor(sh * 0.08)
    bb:paintBorder(x + self.pad, ry, rw, rh, S(2), Blitbuffer.COLOR_DARK_GRAY, S(8))
    local note = s.note and s.note ~= "" and s.note or nil
    local rt = TextBoxWidget:new{ text = note or _("Write a review…"), face = Font:getFace("cfont", F(15)),
        width = rw - 2 * S(14), height = rh - 2 * S(10), height_overflow_show_ellipsis = true,
        fgcolor = note and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY }
    rt:paintTo(bb, x + self.pad + S(14), ry + S(10)); rt:free()
    hit.review = { x = self.pad, y = ry - y, w = rw, h = rh }

    -- finished
    local by = ry + rh + S(18)
    local bh = math.floor(sh * R(0.05))
    local done = s.status == "complete"
    local bw = math.floor(sw * 0.5)
    pill(bb, x + math.floor((sw - bw) / 2), by, bw, bh, done and _("✓ Finished") or _("Mark as finished"), not done)
    hit.finished = { x = math.floor((sw - bw) / 2), y = by - y, w = bw, h = bh }

    -- up next
    if self.next_file then
        local dy = by + bh + S(26)
        bb:paintRect(x + self.pad, dy, sw - 2 * self.pad, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        t = TextWidget:new{ text = _("UP NEXT"), face = Font:getFace("cfont", F(14)), bold = true }
        t:paintTo(bb, x + self.pad, dy + S(14)); t:free()
        local ny = dy + S(14) + S(28)
        local nh = math.min(math.floor(sh * 0.13), y + sh - ny - S(16))
        if nh > S(40) then
            local nw = math.floor(nh * 2 / 3)
            local ninf = self:cover(bb, self.next_file, x + self.pad, ny, nw, nh)
            local btn_w = math.floor(sw * 0.27)
            local btn_x = sw - self.pad - btn_w
            title_block(bb, ninf, x + self.pad + nw + S(16), ny, btn_x - self.pad - nw - S(32), nh, 17)
            pill(bb, x + btn_x, ny + math.floor((nh - bh) / 2), btn_w, bh, _("Read now"), true)
            hit.read_now = { x = btn_x, y = ny + math.floor((nh - bh) / 2) - y, w = btn_w, h = bh }
            hit.next_book = { x = self.pad, y = ny - y, w = btn_x - self.pad, h = nh }
        end
    end
end

local function inside(r, p)
    return r and p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h
end

function Page:changed()
    local s = self:summary()
    s.modified = os.date("%Y-%m-%d", os.time())
    self.ui.doc_settings:saveSetting("summary", s)
    UIManager:setDirty(self, "ui")
end

function Page:set_rating(n)
    local s = self:summary()
    if n == 1 and tonumber(s.rating) == 1 then n = 0 end -- tap one star again: no rating
    s.rating = n > 0 and n or nil
    local ok, BookList = pcall(require, "ui/widget/booklist")
    if ok and BookList.setBookInfoCacheProperty then pcall(BookList.setBookInfoCacheProperty, self.file, "rating", n) end
    self:changed()
end

function Page:edit_review()
    local InputDialog = require("ui/widget/inputdialog")
    local s = self:summary()
    local dialog
    dialog = InputDialog:new{
        title = _("Your review"),
        input = s.note or "",
        allow_newline = true,
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Save"), callback = function()
                local text = (dialog:getInputText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
                UIManager:close(dialog)
                self:summary().note = text ~= "" and text or nil
                self:changed()
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Page:toggle_finished()
    self:summary() -- KOReader's markBook expects a summary to exist
    local mark = mark_fn(self.ui.status)
    if mark then
        mark(self.ui.status)
    else
        local s = self:summary()
        s.status = s.status == "complete" and "reading" or "complete"
    end
    local ok, BookList = pcall(require, "ui/widget/booklist")
    if ok and BookList.setBookInfoCacheProperty then
        pcall(BookList.setBookInfoCacheProperty, self.file, "status", self:summary().status)
    end
    self:changed()
end

function Page:read_next()
    local file, ui = self.next_file, self.ui
    self:close()
    UIManager:nextTick(function()
        require("kinda/compat").open_file(ui, file)
    end)
end

function Page:onTap(_, ges)
    local p, hit = ges.pos, self.hit or {}
    local function run(fn, ...)
        local ok, err = pcall(fn, ...)
        if not ok then logger.warn("Kinda before you go:", err) end
    end
    if inside(hit.close, p) then self:close(); return true end
    for i, r in ipairs(hit.stars or {}) do
        if inside(r, p) then run(self.set_rating, self, i); return true end
    end
    if inside(hit.review, p) then run(self.edit_review, self)
    elseif inside(hit.finished, p) then run(self.toggle_finished, self)
    elseif inside(hit.read_now, p) or inside(hit.next_book, p) then run(self.read_next, self) end
    return true
end

function Page:onClose() self:close(); return true end

function Page:close()
    pcall(function() self.ui.doc_settings:flush() end)
    UIManager:close(self, "full")
end

function Page:onCloseWidget()
    for __, sbb in pairs(self.scaled) do sbb:free() end
    self.scaled = {}
end

function M.enabled() return require("kinda/settings").get("before_you_go") end

function M.show(ui)
    if not (ui and ui.document and ui.doc_settings) then return false end
    local ok, w = pcall(Page.new, Page, { ui = ui })
    if not ok then
        logger.warn("Kinda: before you go failed:", w)
        return false
    end
    UIManager:show(w, "full")
    return true
end

local KNOWN_ACTIONS = { nothing = true, ["pop-up"] = true, book_status = true, next_file = true, goto_beginning = true,
    file_browser = true, mark_read = true, book_status_file_browser = true, delete_file = true }

--- Replace KOReader's end-of-book pop-up (only when that's KOReader's chosen action).
function M.install()
    local ok, ReaderStatus = pcall(require, "apps/reader/modules/readerstatus")
    if not ok or M._installed then return end
    M._installed = true
    local orig = ReaderStatus.onEndOfBook
    ReaderStatus.onEndOfBook = function(self, ...)
        local action = G_reader_settings:readSetting("end_document_action") or "pop-up"
        -- an action KOReader doesn't know (e.g. left by a removed plugin) means the default pop-up
        if not KNOWN_ACTIONS[action] then action = "pop-up" end
        if M.enabled() and action == "pop-up" and self.ui and self.ui.document then
            local okQ, QuickStart = pcall(require, "ui/quickstart")
            local quick = okQ and G_reader_settings:readSetting("lastfile") == QuickStart.quickstart_filename
            local top = UIManager:getTopmostVisibleWidget() or {}
            if top.name == "kinda_before_you_go" then return true end
            if not quick then
                if G_reader_settings:isTrue("end_document_auto_mark") then pcall(mark_fn(self), self, true) end
                if M.show(self.ui) then return true end
            end
        end
        return orig(self, ...)
    end
end

return M
