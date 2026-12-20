-- Kinda Library pager: replaces KOReader's  «  ‹  Page 1 of 3  ›  »  row under the
-- file browser with a Kindle-like scrollbar (left half) and the page number (right).
-- Swipes still turn pages; tapping the scrollbar jumps to that part of the list.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")

local Screen = Device.screen
local function S(v) return Screen:scaleBySize(v) end

local M = {}

local Pager = InputContainer:extend{ menu = nil, width = nil }

function Pager:init()
    self.page_text = self.menu.page_info_text
    self[1] = self.page_text -- so it still gets taps (long-press: go to page)
    self.pad = math.floor(Screen:getWidth() * 0.042)
    self.h = math.max(self.page_text:getSize().h, S(30))
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.h }
    self.bar = Geom:new{ x = 0, y = 0, w = 0, h = 0 }
    self.ges_events = {
        TapBar = { GestureRange:new{ ges = "tap", range = function()
            local b = self.bar
            -- a taller target than the drawn bar
            return Geom:new{ x = b.x, y = self.dimen.y, w = b.w, h = self.dimen.h }
        end } },
    }
end

function Pager:getSize() return Geom:new{ w = self.width, h = self.h } end

function Pager:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.h }
    local m = self.menu
    local n, page = m.page_num or 1, m.page or 1
    -- page number, right aligned
    local ts = self.page_text:getSize()
    self.page_text:paintTo(bb, x + self.width - self.pad - ts.w + S(8), y + math.floor((self.h - ts.h) / 2))
    -- scrollbar from the left margin to the middle
    local bx = x + self.pad
    local bw = math.floor(self.width / 2) - self.pad
    local cy = y + math.floor(self.h / 2)
    self.bar = Geom:new{ x = bx, y = cy, w = bw, h = 1 }
    if n <= 1 then return end
    bb:paintRect(bx, cy - S(1), bw, S(2), Blitbuffer.COLOR_GRAY)
    local tw = math.max(S(24), math.floor(bw / n))
    local tx = bx + math.floor((bw - tw) * (page - 1) / (n - 1))
    bb:paintRect(tx, cy - S(3), tw, S(6), Blitbuffer.COLOR_BLACK)
end

function Pager:onTapBar(_, ges)
    local m = self.menu
    local n = m.page_num or 1
    if n <= 1 then return true end
    local frac = (ges.pos.x - self.bar.x) / self.bar.w
    local page = math.max(1, math.min(n, math.floor(frac * n) + 1))
    if page ~= m.page and m.onGotoPage then m:onGotoPage(page) end
    return true
end

local function replace(menu)
    local row = menu.page_info
    if not (row and menu.page_info_text) then return end
    local w = (menu.inner_dimen and menu.inner_dimen.w) or Screen:getWidth()
    for i = #row, 1, -1 do row[i] = nil end
    row[1] = Pager:new{ menu = menu, width = w }
    if row.resetLayout then row:resetLayout() end
end

function M.install()
    local FileChooser = require("ui/widget/filechooser")
    local orig_init = FileChooser.init
    FileChooser.init = function(self, ...)
        local r = orig_init(self, ...)
        if require("kinda/not_books").is_library(self) and require("kinda/settings").get("library_header") then
            local ok, err = pcall(replace, self)
            if not ok then require("logger").warn("Kinda: pager not replaced:", err) end
        end
        return r
    end
end

return M
