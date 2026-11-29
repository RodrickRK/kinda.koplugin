-- Kinda page browser: a 3×3 grid of page thumbnails, like a Kindle's page flip.
--   Pages                                   ✕
--   [34] [35] [36]      <- page number in a black badge; the page you're on is outlined
--   [37] [38] [39]
--   [40] [41] [42]
--   ‹ ›  Chapter title           Pages 34–42 of 1026
-- Tap a page to go there, swipe left/right for the next/previous nine.
-- Thumbnails come from KOReader's own thumbnail module (ui.thumbnail).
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
local COLS, ROWS = 3, 3
local PER = COLS * ROWS
local batch = 0
local current

local Browser = InputContainer:extend{
    name = "kinda_page_browser",
    covers_fullscreen = true,
    ui = nil,
}

function Browser:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.pad = math.floor(sw * 0.042)
    self.header_h = math.floor(sh * R(0.07))
    self.footer_h = math.floor(sh * R(0.08))
    self.gap = S(14)
    local gw = sw - 2 * self.pad
    local gh = sh - self.header_h - self.footer_h - 2 * self.gap
    self.tile_w = math.floor((gw - (COLS - 1) * self.gap) / COLS)
    self.tile_h = math.floor((gh - (ROWS - 1) * self.gap) / ROWS)
    self.total = self.ui.document:getPageCount()
    self.current = self.ui:getCurrentPage()
    self.first = math.max(1, math.min(self.current - 4, self.total - PER + 1))
    self.tiles = {}
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then self.key_events = { Close = { { Device.input.group.Back } }, NextPage = { { Device.input.group.PgFwd } }, PrevPage = { { Device.input.group.PgBack } } } end
    self:request()
end

function Browser:tile_rect(i)
    local c, r = (i - 1) % COLS, math.floor((i - 1) / COLS)
    return Geom:new{
        x = self.pad + c * (self.tile_w + self.gap),
        y = self.header_h + self.gap + r * (self.tile_h + self.gap),
        w = self.tile_w, h = self.tile_h,
    }
end

-- ask KOReader for the nine thumbnails; they arrive one by one
function Browser:request()
    local thumb = self.ui.thumbnail
    if thumb and self.batch then thumb:cancelPageThumbnailRequests(self.batch) end
    batch = batch + 1
    self.batch = "kinda_pb_" .. batch
    self.tiles = {}
    if not thumb then return end
    local my_batch = self.batch
    for i = 1, PER do
        local p = self.first + i - 1
        if p > self.total then break end
        thumb:getPageThumbnail(p, self.tile_w, self.tile_h, my_batch, function(tile, batch_id, async)
            if batch_id ~= self.batch or not tile then return end
            self.tiles[p] = tile
            if async then
                local r = self:tile_rect(i)
                UIManager:setDirty(self, "ui", Geom:new{ x = r.x - S(4), y = r.y - S(4), w = r.w + S(8), h = r.h + S(8) })
            end
        end)
    end
end

function Browser:paintTo(bb, x, y)
    local sw, sh = self.dimen.w, self.dimen.h
    bb:paintRect(x, y, sw, sh, Blitbuffer.COLOR_WHITE)
    -- header
    local t = TextWidget:new{ text = _("Pages"), face = Font:getFace("cfont", F(20)), bold = true }
    t:paintTo(bb, x + self.pad, y + math.floor((self.header_h - t:getSize().h) / 2)); t:free()
    local isz = S(26)
    self.close_x = sw - self.pad - isz
    local ic = IconWidget:new{ icon = "close", width = isz, height = isz }
    ic:paintTo(bb, x + self.close_x, y + math.floor((self.header_h - isz) / 2)); ic:free()
    bb:paintRect(x, y + self.header_h - S(2), sw, S(2), Blitbuffer.COLOR_BLACK)
    -- tiles
    local bf = Font:getFace("cfont", F(12))
    for i = 1, PER do
        local p = self.first + i - 1
        if p > self.total then break end
        local r = self:tile_rect(i)
        local tile = self.tiles[p]
        local tx, ty, tw, th = x + r.x, y + r.y, r.w, r.h
        if tile and tile.bb then
            local iw, ih = tile.bb:getWidth(), tile.bb:getHeight()
            tx = x + r.x + math.floor((r.w - iw) / 2)
            ty = y + r.y + math.floor((r.h - ih) / 2)
            tw, th = iw, ih
            bb:blitFrom(tile.bb, tx, ty, 0, 0, iw, ih)
        else
            bb:paintRect(tx, ty, tw, th, Blitbuffer.COLOR_LIGHT_GRAY)
        end
        if p == self.current then
            bb:paintBorder(tx - S(3), ty - S(3), tw + S(6), th + S(6), S(3), Blitbuffer.COLOR_BLACK)
        else
            bb:paintBorder(tx, ty, tw, th, 1, Blitbuffer.COLOR_DARK_GRAY)
        end
        local badge = TextWidget:new{ text = tostring(p), face = bf, bold = true, fgcolor = Blitbuffer.COLOR_WHITE }
        local bw, bh = badge:getSize().w + S(10), badge:getSize().h + S(4)
        bb:paintRect(tx, ty, bw, bh, Blitbuffer.COLOR_BLACK)
        badge:paintTo(bb, tx + S(5), ty + S(2)); badge:free()
    end
    -- footer: ‹ ›  chapter            Pages a–b of n
    local fy = y + sh - self.footer_h
    bb:paintRect(x, fy, sw, 1, Blitbuffer.COLOR_LIGHT_GRAY)
    local last = math.min(self.total, self.first + PER - 1)
    local pt = TextWidget:new{ text = T(_("Pages %1–%2 of %3"), self.first, last, self.total), face = Font:getFace("cfont", F(15)) }
    local px = x + sw - self.pad - pt:getSize().w
    pt:paintTo(bb, px, fy + math.floor((self.footer_h - pt:getSize().h) / 2)); pt:free()
    local function arrow(text, ax, on)
        local a = TextWidget:new{ text = text, face = Font:getFace("cfont", F(26)),
            fgcolor = on and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_LIGHT_GRAY }
        a:paintTo(bb, x + ax, fy + math.floor((self.footer_h - a:getSize().h) / 2)); a:free()
    end
    self.next_x = self.pad + S(60)
    arrow("‹", self.pad, self.first > 1)
    arrow("›", self.next_x, last < self.total)
    local chapter = self.ui.toc and self.ui.toc:getTocTitleByPage(self.first) or ""
    if chapter ~= "" then
        local cx = x + self.next_x + S(50)
        local ct = TextWidget:new{ text = chapter, face = Font:getFace("cfont", F(14)), bold = true,
            max_width = px - S(16) - cx }
        ct:paintTo(bb, cx, fy + math.floor((self.footer_h - ct:getSize().h) / 2)); ct:free()
    end
end

function Browser:move(delta)
    local nf = math.max(1, math.min(self.total - PER + 1, self.first + delta))
    if nf < 1 then nf = 1 end
    if nf ~= self.first then
        self.first = nf
        self:request()
        UIManager:setDirty(self, "ui")
    end
end

function Browser:onTap(_, ges)
    local pos = ges.pos
    if pos.y < self.header_h then
        if pos.x >= self.close_x - S(12) then self:close() end
        return true
    end
    if pos.y >= self.dimen.h - self.footer_h then
        if pos.x < self.next_x - S(10) then self:move(-PER)
        elseif pos.x < self.next_x + S(50) then self:move(PER) end
        return true
    end
    for i = 1, PER do
        local r = self:tile_rect(i)
        if pos.x >= r.x and pos.x < r.x + r.w and pos.y >= r.y and pos.y < r.y + r.h then
            local p = self.first + i - 1
            if p <= self.total then
                self:close()
                if self.ui.link and self.ui.link.addCurrentLocationToStack then self.ui.link:addCurrentLocationToStack() end
                self.ui:handleEvent(Event:new("GotoPage", p))
            end
            break
        end
    end
    return true
end

function Browser:onSwipe(_, ges)
    if ges.direction == "west" then self:move(PER)
    elseif ges.direction == "east" then self:move(-PER)
    elseif ges.direction == "south" then self:close() end
    return true
end

-- side buttons (page up / page down keys)
function Browser:onNextPage() self:move(PER); return true end
function Browser:onPrevPage() self:move(-PER); return true end

function Browser:onClose() self:close(); return true end

function Browser:close()
    if current == self then current = nil end
    UIManager:close(self, "ui")
end

function Browser:onCloseWidget()
    if current == self then current = nil end
    if self.ui.thumbnail and self.batch then self.ui.thumbnail:cancelPageThumbnailRequests(self.batch) end
    self.tiles = {}
end

function M.show(ui)
    if not (ui and ui.document and ui.thumbnail) then return false end
    local ok, w = pcall(Browser.new, Browser, { ui = ui })
    if not ok then
        logger.warn("Kinda: page browser failed:", w)
        return false
    end
    current = w
    UIManager:show(w, "ui")
    return true
end

function M.is_shown() return current ~= nil end

return M
