-- Kinda list page: a full-screen Kindle-style list of rows, used for
-- folder shortcuts, collections and the collection picker.
--   Collections                                 +   ✕
--   ─────────────────────────────────────────────────
--   Favorites                                      ›
--   12 books
--   ...
--   ‹ ›                                  Page 1 of 2
-- rows: { title, subtitle (text, or a function worked out when first drawn), right, check (true/false: a checkbox), on_tap(row, page), on_hold(row, page) }
-- opts: title, rows() (a function, called again on refresh), empty, on_add(page), on_close()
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

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}

local Page = InputContainer:extend{
    name = "kinda_list_page",
    covers_fullscreen = true,
    title = "",
    rows = nil,     -- function() -> list of rows
    empty = nil,
    on_add = nil,
    on_close = nil,
}

function Page:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.pad = math.floor(sw * 0.042)
    self.header_h = math.floor(sh * R(0.07))
    self.footer_h = math.floor(sh * R(0.06))
    self.row_h = math.floor(sh * R(0.085))
    self.per_page = math.max(1, math.floor((sh - self.header_h - self.footer_h) / self.row_h))
    self.page = 1
    self:load()
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Hold = { GestureRange:new{ ges = "hold", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } },
            NextPage = { { Device.input.group.PgFwd } }, PrevPage = { { Device.input.group.PgBack } } }
    end
end

function Page:load()
    local ok, list = pcall(self.rows)
    if not ok then logger.warn("Kinda list page:", list) end
    self.items = ok and list or {}
    self.pages = math.max(1, math.ceil(#self.items / self.per_page))
    self.page = math.min(self.page, self.pages)
end

--- Rebuild the rows (after a change) and repaint.
function Page:refresh()
    self:load()
    UIManager:setDirty(self, "ui")
end

function Page:paintTo(bb, x, y)
    local sw, sh = self.dimen.w, self.dimen.h
    bb:paintRect(x, y, sw, sh, Blitbuffer.COLOR_WHITE)
    local isz = S(26)
    self.close_x = sw - self.pad - isz
    self.add_x = self.on_add and (self.close_x - S(24) - isz) or nil
    local t = TextWidget:new{ text = self.title, face = Font:getFace("cfont", F(20)), bold = true,
        max_width = (self.add_x or self.close_x) - self.pad - S(12) }
    t:paintTo(bb, x + self.pad, y + math.floor((self.header_h - t:getSize().h) / 2)); t:free()
    local iy = y + math.floor((self.header_h - isz) / 2)
    local ic = IconWidget:new{ icon = "close", width = isz, height = isz }
    ic:paintTo(bb, x + self.close_x, iy); ic:free()
    if self.add_x then
        ic = IconWidget:new{ icon = "plus", width = isz, height = isz }
        ic:paintTo(bb, x + self.add_x, iy); ic:free()
    end
    bb:paintRect(x, y + self.header_h - S(2), sw, S(2), Blitbuffer.COLOR_BLACK)

    if #self.items == 0 then
        local e = TextBoxWidget:new{ text = self.empty or _("Nothing here yet."),
            face = Font:getFace("cfont", F(16)), width = sw - 2 * self.pad }
        e:paintTo(bb, x + self.pad, y + self.header_h + S(20)); e:free()
        return
    end

    local f_title = Font:getFace("cfont", F(18))
    local f_sub = Font:getFace("cfont", F(14))
    local first = (self.page - 1) * self.per_page
    for i = 1, self.per_page do
        local it = self.items[first + i]
        if not it then break end
        local ry = y + self.header_h + (i - 1) * self.row_h
        local tx = x + self.pad
        if it.check ~= nil then -- checkbox
            local bsz = S(24)
            local by = ry + math.floor((self.row_h - bsz) / 2)
            bb:paintBorder(tx, by, bsz, bsz, S(2), Blitbuffer.COLOR_BLACK, S(3))
            if it.check then bb:paintRect(tx + S(6), by + S(6), bsz - S(12), bsz - S(12), Blitbuffer.COLOR_BLACK) end
            tx = tx + bsz + S(16)
        end
        local right = x + sw - self.pad
        if it.right then
            local rt = TextWidget:new{ text = it.right, face = f_sub, fgcolor = Blitbuffer.COLOR_DARK_GRAY }
            right = right - rt:getSize().w
            rt:paintTo(bb, right, ry + math.floor((self.row_h - rt:getSize().h) / 2)); rt:free()
            right = right - S(12)
        end
        local tw = right - tx
        local title = TextWidget:new{ text = it.title or "", face = f_title, max_width = tw }
        if type(it.subtitle) == "function" then
            -- worked out when first shown, then kept
            local f = it.subtitle
            local ok, text = pcall(require("kinda/book_index").timed, "row details", f)
            it.subtitle = ok and text or ""
        end
        local sub = it.subtitle and it.subtitle ~= "" and TextWidget:new{ text = it.subtitle, face = f_sub,
            max_width = tw, fgcolor = Blitbuffer.COLOR_DARK_GRAY } or nil
        local block = title:getSize().h + (sub and (S(4) + sub:getSize().h) or 0)
        local ty = ry + math.floor((self.row_h - block) / 2)
        title:paintTo(bb, tx, ty)
        if sub then sub:paintTo(bb, tx, ty + title:getSize().h + S(4)); sub:free() end
        title:free()
        bb:paintRect(x + self.pad, ry + self.row_h - 1, sw - 2 * self.pad, 1, Blitbuffer.COLOR_LIGHT_GRAY)
    end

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

function Page:goto_page(p)
    p = math.max(1, math.min(self.pages, p))
    if p ~= self.page then
        self.page = p
        UIManager:setDirty(self, "ui")
    end
end

function Page:row_at(pos)
    if pos.y < self.header_h or pos.y >= self.dimen.h - self.footer_h then return end
    local i = math.floor((pos.y - self.header_h) / self.row_h) + 1
    if i > self.per_page then return end
    return self.items[(self.page - 1) * self.per_page + i]
end

local function run(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then logger.warn("Kinda list page:", err) end
end

function Page:onTap(_, ges)
    local pos = ges.pos
    if pos.y < self.header_h then
        if pos.x >= (self.close_x or 0) - S(12) then self:close()
        elseif self.add_x and pos.x >= self.add_x - S(12) then run(self.on_add, self) end
        return true
    end
    if self.pages > 1 and pos.y >= self.dimen.h - self.footer_h then
        if pos.x < self.next_x - S(10) then self:goto_page(self.page - 1)
        elseif pos.x < self.next_x + S(50) then self:goto_page(self.page + 1) end
        return true
    end
    local it = self:row_at(pos)
    if it and it.on_tap then run(it.on_tap, it, self) end
    return true
end

function Page:onHold(_, ges)
    local it = self:row_at(ges.pos)
    if it and it.on_hold then run(it.on_hold, it, self) end
    return true
end

function Page:onSwipe(_, ges)
    if ges.direction == "west" then self:goto_page(self.page + 1)
    elseif ges.direction == "east" then self:goto_page(self.page - 1) end
    return true
end

function Page:onNextPage() self:goto_page(self.page + 1); return true end
function Page:onPrevPage() self:goto_page(self.page - 1); return true end

function Page:onClose() self:close(); return true end
function Page:close()
    UIManager:close(self, "ui")
    if self.on_close then
        local cb = self.on_close
        self.on_close = nil
        UIManager:nextTick(function() run(cb) end)
    end
end

--- Show a list page; returns it (or nil when it couldn't be built).
function M.show(opts)
    local ok, p = pcall(Page.new, Page, opts)
    if not ok then
        logger.warn("Kinda: list page failed:", p)
        return nil
    end
    UIManager:show(p, "ui")
    return p
end

--- Ask for a name (new collection, shortcut name…). on_done(text) runs with a non-empty text.
function M.ask(title, value, ok_text, on_done, description)
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = value or "",
        description = description,
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = ok_text or _("Save"), is_enter_default = true, callback = function()
                local text = dialog:getInputText()
                if not text or text:match("^%s*$") then return end
                UIManager:close(dialog)
                on_done((text:gsub("^%s+", ""):gsub("%s+$", "")))
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

return M
