-- Kinda book list: a full-screen Kindle-style list of books, used for "Up next",
-- collections and reading history.
--   Up next                                         ✕
--   [cover]  Title
--            Author                             27%
--   ...
--   ‹ ›                                  Page 1 of 3
-- Tap a book to open it, hold for Kinda's book menu, swipe left/right to page.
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
local T = require("ffi/util").template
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

local List = InputContainer:extend{
    name = "kinda_book_list",
    covers_fullscreen = true,
    title = "",
    files = nil,
    on_open = nil, -- function(file)
    on_hold = nil, -- function(file, list)
    empty = nil,   -- text when there are no books
}

function List:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.pad = math.floor(sw * 0.042)
    self.header_h = math.floor(sh * R(0.07))
    self.footer_h = math.floor(sh * R(0.06))
    self.row_h = math.floor(sh * R(0.12))
    self.per_page = math.max(1, math.floor((sh - self.header_h - self.footer_h) / self.row_h))
    self.files = self.files or {}
    self.pages = math.max(1, math.ceil(#self.files / self.per_page))
    self.page = 1
    self.infos, self.scaled = {}, {}
    self.f_title = face("NotoSerif-Regular.ttf", F(17))
    self.f_author = face("NotoSerif-Italic.ttf", F(14))
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Hold = { GestureRange:new{ ges = "hold", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then self.key_events = { Close = { { Device.input.group.Back } }, NextPage = { { Device.input.group.PgFwd } }, PrevPage = { { Device.input.group.PgBack } } } end
end

function List:info(file, want_cover)
    local inf = self.infos[file]
    if not inf then
        inf = Data.info(file, want_cover == true)
        self.infos[file] = inf
    end
    return inf
end

function List:cover(bb, file, x, y, w, h)
    local sbb = self.scaled[file]
    local inf = self:info(file, not sbb)
    if sbb or inf.cover then
        if not sbb then
            local cw, ch = inf.cover:getWidth(), inf.cover:getHeight()
            local s = math.max(w / cw, h / ch)
            sbb = inf.cover:scale(math.max(w, math.ceil(cw * s)), math.max(h, math.ceil(ch * s)))
            self.scaled[file] = sbb
            if inf.cover.free then pcall(inf.cover.free, inf.cover) end
            inf.cover = nil
        end
        bb:blitFrom(sbb, x, y, math.floor((sbb:getWidth() - w) / 2), math.floor((sbb:getHeight() - h) / 2), w, h)
    else
        bb:paintRect(x, y, w, h, Blitbuffer.COLOR_LIGHT_GRAY)
    end
    bb:paintBorder(x, y, w, h, 1, Blitbuffer.COLOR_DARK_GRAY)
end

function List:paintTo(bb, x, y)
    local sw, sh = self.dimen.w, self.dimen.h
    bb:paintRect(x, y, sw, sh, Blitbuffer.COLOR_WHITE)
    -- header
    local t = TextWidget:new{ text = self.title, face = Font:getFace("cfont", F(20)), bold = true }
    t:paintTo(bb, x + self.pad, y + math.floor((self.header_h - t:getSize().h) / 2)); t:free()
    local isz = S(26)
    self.close_x = sw - self.pad - isz
    local ic = IconWidget:new{ icon = "close", width = isz, height = isz }
    ic:paintTo(bb, x + self.close_x, y + math.floor((self.header_h - isz) / 2)); ic:free()
    bb:paintRect(x, y + self.header_h - S(2), sw, S(2), Blitbuffer.COLOR_BLACK)

    if #self.files == 0 then
        local e = TextBoxWidget:new{ text = self.empty or _("Nothing up next. Add books to a collection called \"To Be Read\", or add some unread books to your library."),
            face = Font:getFace("cfont", F(16)), width = sw - 2 * self.pad }
        e:paintTo(bb, x + self.pad, y + self.header_h + S(20)); e:free()
        return
    end

    local first = (self.page - 1) * self.per_page
    local ch = self.row_h - S(16)
    local cw = math.floor(ch * 0.68)
    for i = 1, self.per_page do
        local file = self.files[first + i]
        if not file then break end
        local ry = y + self.header_h + (i - 1) * self.row_h
        self:cover(bb, file, x + self.pad, ry + S(8), cw, ch)
        local inf = self:info(file, false)
        local pct, status = Data.book_state(file)
        local label = status == "complete" and _("Read")
            or (pct and pct > 0 and (math.floor(pct * 100 + 0.5) .. "%")) or nil
        local right = x + sw - self.pad
        if label then
            local lt = TextWidget:new{ text = label, face = Font:getFace("cfont", F(14)) }
            right = right - lt:getSize().w
            lt:paintTo(bb, right, ry + math.floor((self.row_h - lt:getSize().h) / 2)); lt:free()
            right = right - S(12)
        end
        local tx = x + self.pad + cw + S(16)
        local tw = right - tx
        local max_th = math.floor(self.row_h * 0.5)
        local title = TextBoxWidget:new{ text = inf.title or "", face = self.f_title, width = tw }
        if title:getSize().h > max_th then -- long titles: two lines and an ellipsis
            title:free()
            title = TextBoxWidget:new{ text = inf.title or "", face = self.f_title, width = tw,
                height = max_th, height_overflow_show_ellipsis = true }
        end
        local th = title:getSize().h
        local au = inf.authors and TextWidget:new{ text = inf.authors, face = self.f_author, max_width = tw }
        local block = th + (au and (S(4) + au:getSize().h) or 0)
        local ty = ry + math.floor((self.row_h - block) / 2)
        title:paintTo(bb, tx, ty); title:free()
        if au then au:paintTo(bb, tx, ty + th + S(4)); au:free() end
        bb:paintRect(x + self.pad, ry + self.row_h - 1, sw - 2 * self.pad, 1, Blitbuffer.COLOR_LIGHT_GRAY)
    end

    -- footer: ‹ ›  Page n of m
    if self.pages > 1 then
        local fy = y + sh - self.footer_h
        local pt = TextWidget:new{ text = T(_("Page %1 of %2"), self.page, self.pages), face = Font:getFace("cfont", F(15)) }
        pt:paintTo(bb, x + sw - self.pad - pt:getSize().w, fy + math.floor((self.footer_h - pt:getSize().h) / 2)); pt:free()
        local function arrow(txt, ax, on)
            local a = TextWidget:new{ text = txt, face = Font:getFace("cfont", F(26)),
                fgcolor = on and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_LIGHT_GRAY }
            a:paintTo(bb, x + ax, fy + math.floor((self.footer_h - a:getSize().h) / 2)); a:free()
        end
        self.next_x = self.pad + S(60)
        arrow("‹", self.pad, self.page > 1)
        arrow("›", self.next_x, self.page < self.pages)
    end
end

--- Replace the books shown (after one is removed, say) and repaint.
function List:set_files(files)
    self.files = files or {}
    self.pages = math.max(1, math.ceil(#self.files / self.per_page))
    self.page = math.min(self.page, self.pages)
    for __, sbb in pairs(self.scaled) do sbb:free() end
    self.scaled = {}
    UIManager:setDirty(self, "ui")
end

function List:goto_page(p)
    p = math.max(1, math.min(self.pages, p))
    if p ~= self.page then
        self.page = p
        for __, sbb in pairs(self.scaled) do sbb:free() end
        self.scaled = {}
        UIManager:setDirty(self, "ui")
    end
end

function List:file_at(pos)
    if pos.y < self.header_h or pos.y >= self.dimen.h - self.footer_h then return end
    local i = math.floor((pos.y - self.header_h) / self.row_h) + 1
    if i > self.per_page then return end
    return self.files[(self.page - 1) * self.per_page + i]
end

function List:onTap(_, ges)
    local pos = ges.pos
    if pos.y < self.header_h then
        if pos.x >= (self.close_x or 0) - S(12) then self:close() end
        return true
    end
    if self.pages > 1 and pos.y >= self.dimen.h - self.footer_h then
        if pos.x < self.next_x - S(10) then self:goto_page(self.page - 1)
        elseif pos.x < self.next_x + S(50) then self:goto_page(self.page + 1) end
        return true
    end
    local file = self:file_at(pos)
    if file and self.on_open then
        self:close()
        UIManager:nextTick(function() self.on_open(file) end)
    end
    return true
end

function List:onHold(_, ges)
    local file = self:file_at(ges.pos)
    if file and self.on_hold then self.on_hold(file, self) end
    return true
end

function List:onSwipe(_, ges)
    if ges.direction == "west" then self:goto_page(self.page + 1)
    elseif ges.direction == "east" then self:goto_page(self.page - 1) end
    return true
end

-- side buttons (page up / page down keys)
function List:onNextPage() self:goto_page(self.page + 1); return true end
function List:onPrevPage() self:goto_page(self.page - 1); return true end

function List:onClose() self:close(); return true end
function List:close() UIManager:close(self, "ui") end

function List:onCloseWidget()
    for __, sbb in pairs(self.scaled) do sbb:free() end
    for __, inf in pairs(self.infos) do
        if type(inf) == "table" and inf.cover and inf.cover.free then
            pcall(inf.cover.free, inf.cover)
            inf.cover = nil
        end
    end
    self.scaled, self.infos = {}, {}
end

--- Show a list of books. opts: title, files, empty, on_open(file), on_hold(file, list).
--- Returns the list (truthy) or false.
function M.show(opts)
    local ok, w = pcall(List.new, List, opts)
    if not ok then
        logger.warn("Kinda: book list failed:", w)
        return false
    end
    UIManager:show(w, "ui")
    return w
end

return M
