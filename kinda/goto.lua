-- Kinda Go To: a Kindle-style contents list.
--   Contents                         Page…  ✕
--   ▌Chapter 1 - Paradise Pickles      21     <- current chapter: bold, bar in the margin
--    Chapter 2 - Pappachi's Moth      121
-- Opens on the page with the current chapter. Tap a chapter to go there;
-- "Page…" jumps to a page number.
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
local T = require("ffi/util").template
local logger = require("logger")

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}

local GoTo = InputContainer:extend{
    name = "kinda_goto",
    covers_fullscreen = true,
    ui = nil,
}

function GoTo:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.pad = math.floor(sw * 0.042)
    self.header_h = math.floor(sh * R(0.07))
    self.footer_h = math.floor(sh * R(0.06))
    self.row_h = math.floor(sh * R(0.07))
    self.per_page = math.max(1, math.floor((sh - self.header_h - self.footer_h) / self.row_h))
    local toc = self.ui.toc
    toc:fillToc()
    self.entries = toc.toc or {}
    local cur_page = self.ui:getCurrentPage()
    self.current = toc:getTocIndexByPage(cur_page) -- index of the current chapter, may be nil
    self.pages = math.max(1, math.ceil(#self.entries / self.per_page))
    self.page = self.current and math.ceil(self.current / self.per_page) or 1
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then self.key_events = { Close = { { Device.input.group.Back } }, NextPage = { { Device.input.group.PgFwd } }, PrevPage = { { Device.input.group.PgBack } } } end
end

function GoTo:paintTo(bb, x, y)
    local sw, sh = self.dimen.w, self.dimen.h
    bb:paintRect(x, y, sw, sh, Blitbuffer.COLOR_WHITE)
    -- header
    local t = TextWidget:new{ text = _("Contents"), face = Font:getFace("cfont", F(20)), bold = true }
    t:paintTo(bb, x + self.pad, y + math.floor((self.header_h - t:getSize().h) / 2)); t:free()
    local isz = S(26)
    self.close_x = sw - self.pad - isz
    local ic = IconWidget:new{ icon = "close", width = isz, height = isz }
    ic:paintTo(bb, x + self.close_x, y + math.floor((self.header_h - isz) / 2)); ic:free()
    local pg = TextWidget:new{ text = _("Page…"), face = Font:getFace("cfont", F(17)) }
    self.page_btn_x = self.close_x - S(24) - pg:getSize().w
    pg:paintTo(bb, x + self.page_btn_x, y + math.floor((self.header_h - pg:getSize().h) / 2)); pg:free()
    bb:paintRect(x, y + self.header_h - S(2), sw, S(2), Blitbuffer.COLOR_BLACK)
    -- entries
    if #self.entries == 0 then
        local e = TextWidget:new{ text = _("This book has no table of contents."), face = Font:getFace("cfont", F(16)) }
        e:paintTo(bb, x + self.pad, y + self.header_h + S(20)); e:free()
        return
    end
    local tf, bf = Font:getFace("cfont", F(17)), Font:getFace("cfont", F(15))
    local first = (self.page - 1) * self.per_page
    for i = 1, self.per_page do
        local idx = first + i
        local e = self.entries[idx]
        if not e then break end
        local ry = y + self.header_h + (i - 1) * self.row_h
        local cy = ry + math.floor(self.row_h / 2)
        local is_cur = idx == self.current
        if is_cur then
            bb:paintRect(x + math.floor(self.pad / 2) - S(2), ry + S(10), S(4), self.row_h - S(20), Blitbuffer.COLOR_BLACK)
        end
        local num = TextWidget:new{ text = tostring(e.page or ""), face = bf, bold = is_cur }
        local nx = x + sw - self.pad - num:getSize().w
        num:paintTo(bb, nx, cy - math.floor(num:getSize().h / 2)); num:free()
        local indent = math.max(0, (e.depth or 1) - 1) * S(20)
        local tx = x + self.pad + S(6) + indent
        local title = TextWidget:new{ text = e.title or "", face = tf, bold = is_cur, max_width = nx - S(16) - tx }
        title:paintTo(bb, tx, cy - math.floor(title:getSize().h / 2)); title:free()
        bb:paintRect(x + self.pad, ry + self.row_h - 1, sw - 2 * self.pad, 1, Blitbuffer.COLOR_LIGHT_GRAY)
    end
    -- footer: ‹ ›  Page n of m
    if self.pages > 1 then
        local fy = y + sh - self.footer_h
        local pt = TextWidget:new{ text = T(_("Page %1 of %2"), self.page, self.pages), face = Font:getFace("cfont", F(15)) }
        pt:paintTo(bb, x + sw - self.pad - pt:getSize().w, fy + math.floor((self.footer_h - pt:getSize().h) / 2)); pt:free()
        local function arrow(text, ax, on)
            local a = TextWidget:new{ text = text, face = Font:getFace("cfont", F(26)),
                fgcolor = on and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_LIGHT_GRAY }
            a:paintTo(bb, x + ax, fy + math.floor((self.footer_h - a:getSize().h) / 2)); a:free()
        end
        self.next_x = self.pad + S(60)
        arrow("‹", self.pad, self.page > 1)
        arrow("›", self.next_x, self.page < self.pages)
    end
end

function GoTo:goto_page(p)
    p = math.max(1, math.min(self.pages, p))
    if p ~= self.page then self.page = p; UIManager:setDirty(self, "ui") end
end

function GoTo:jump(page)
    self:close()
    if self.ui.link and self.ui.link.addCurrentLocationToStack then self.ui.link:addCurrentLocationToStack() end
    self.ui:handleEvent(Event:new("GotoPage", page))
end

function GoTo:ask_page()
    local InputDialog = require("ui/widget/inputdialog")
    local total = self.ui.document:getPageCount()
    local dialog
    dialog = InputDialog:new{
        title = _("Go to page"),
        input_hint = T("1 – %1", total),
        input_type = "number",
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Go"), is_enter_default = true, callback = function()
                local n = tonumber(dialog:getInputText())
                UIManager:close(dialog)
                if n then self:jump(math.max(1, math.min(total, math.floor(n)))) end
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function GoTo:onTap(_, ges)
    local pos = ges.pos
    if pos.y < self.header_h then
        if pos.x >= self.close_x - S(12) then self:close()
        elseif pos.x >= self.page_btn_x - S(12) then self:ask_page() end
        return true
    end
    if self.pages > 1 and pos.y >= self.dimen.h - self.footer_h then
        if pos.x < self.next_x - S(10) then self:goto_page(self.page - 1)
        elseif pos.x < self.next_x + S(50) then self:goto_page(self.page + 1) end
        return true
    end
    local i = math.floor((pos.y - self.header_h) / self.row_h) + 1
    local e = i <= self.per_page and self.entries[(self.page - 1) * self.per_page + i]
    if e and e.page then self:jump(e.page) end
    return true
end

function GoTo:onSwipe(_, ges)
    if ges.direction == "west" then self:goto_page(self.page + 1)
    elseif ges.direction == "east" then self:goto_page(self.page - 1) end
    return true
end

-- side buttons (page up / page down keys)
function GoTo:onNextPage() self:goto_page(self.page + 1); return true end
function GoTo:onPrevPage() self:goto_page(self.page - 1); return true end

function GoTo:onClose() self:close(); return true end

function GoTo:close()
    UIManager:close(self, "ui")
end

function M.show(ui)
    if not (ui and ui.toc) then return false end
    local ok, w = pcall(GoTo.new, GoTo, { ui = ui })
    if not ok then
        logger.warn("Kinda: Go To failed:", w)
        return false
    end
    UIManager:show(w, "ui")
    return true
end

return M
