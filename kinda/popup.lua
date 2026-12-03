-- Kinda popup: a Kindle-style menu card. Used by the Library ⋮ menu, select
-- mode and the hold menus of folder shortcuts and collections.
--   anchor_y given: drops down from the top right, below that y
--   no anchor_y:    centred on the screen, with an optional title
-- items: { text, run, more (draws a heavier line above it), dim (greyed, not tappable) }
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}

local Popup = InputContainer:extend{ name = "kinda_popup", items = nil, anchor_y = nil, title = nil }

function Popup:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.row_h = math.floor(sh * R(0.058))
    self.pad = math.floor(sw * 0.042)
    if self.anchor_y then
        self.w = math.floor(sw * 0.58)
        self.x = sw - self.pad - self.w
    else
        self.w = math.floor(sw * 0.8)
        self.x = math.floor((sw - self.w) / 2)
    end
    self.head_h = 0
    if self.title and self.title ~= "" then
        local face, tw = Font:getFace("cfont", F(18)), self.w - 2 * S(18)
        self.title_w = TextBoxWidget:new{ text = self.title, face = face, bold = true, width = tw }
        local max_h = math.floor(sh * R(0.06))
        if self.title_w:getSize().h > max_h then -- long titles: two lines and an ellipsis
            self.title_w:free()
            self.title_w = TextBoxWidget:new{ text = self.title, face = face, bold = true, width = tw,
                height = max_h, height_overflow_show_ellipsis = true }
        end
        self.head_h = self.title_w:getSize().h + 2 * S(14)
    end
    -- too many rows for the screen: make the rows shorter so they all fit
    local room = sh - S(20) - self.head_h - S(4)
    if #self.items * self.row_h > room then self.row_h = math.floor(room / #self.items) end
    self.h = self.head_h + #self.items * self.row_h + S(4)
    self.y = self.anchor_y or math.floor((sh - self.h) / 2)
    if self.y + self.h > sh then self.y = math.max(0, sh - self.h) end
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    if Device:hasKeys() then self.key_events = { Close = { { Device.input.group.Back } } } end
end

function Popup:paintTo(bb, x, y)
    local px, py = x + self.x, y + self.y
    bb:paintRect(px, py, self.w, self.h, Blitbuffer.COLOR_WHITE)
    bb:paintBorder(px, py, self.w, self.h, S(2), Blitbuffer.COLOR_BLACK, S(8))
    if self.title_w then
        self.title_w:paintTo(bb, px + S(18), py + S(14))
        bb:paintRect(px, py + self.head_h - S(1), self.w, S(2), Blitbuffer.COLOR_BLACK)
    end
    local f = Font:getFace("cfont", F(17))
    for i, it in ipairs(self.items) do
        local ry = py + self.head_h + S(2) + (i - 1) * self.row_h
        local t = TextWidget:new{ text = it.text, face = f, max_width = self.w - 2 * S(18),
            fgcolor = it.dim and Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_BLACK }
        t:paintTo(bb, px + S(18), ry + math.floor((self.row_h - t:getSize().h) / 2)); t:free()
        local nxt = self.items[i + 1]
        if nxt then
            bb:paintRect(px + S(12), ry + self.row_h - 1, self.w - S(24), nxt.more and S(2) or 1,
                nxt.more and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
end

function Popup:onTap(_, ges)
    local gx, gy = ges.pos.x - self.x, ges.pos.y - self.y - self.head_h - S(2)
    if gx >= 0 and gx <= self.w and gy >= -self.head_h and gy < 0 then return true end -- title
    local it = (gx >= 0 and gx <= self.w and gy >= 0) and self.items[math.floor(gy / self.row_h) + 1] or nil
    if it and it.dim then return true end
    self:close()
    if it and it.run then
        UIManager:nextTick(function()
            local ok, err = pcall(it.run)
            if not ok then logger.warn("Kinda popup:", err) end
        end)
    end
    return true
end

function Popup:onClose() self:close(); return true end

function Popup:close()
    UIManager:close(self, "ui", Geom:new{ x = self.x - S(4), y = self.y - S(4), w = self.w + S(8), h = self.h + S(8) })
end

function Popup:onCloseWidget()
    if self.title_w then self.title_w:free(); self.title_w = nil end
end

--- Show a popup. opts: anchor_y (drop-down) or title (centred card).
function M.show(items, opts)
    opts = opts or {}
    local list = {}
    for __, it in ipairs(items or {}) do
        if it.show ~= false then list[#list + 1] = it end
    end
    if #list == 0 then return false end
    local ok, p = pcall(Popup.new, Popup, { items = list, anchor_y = opts.anchor_y, title = opts.title })
    if not ok then
        logger.warn("Kinda: popup failed:", p)
        return false
    end
    UIManager:show(p, "ui", Geom:new{ x = p.x, y = p.y, w = p.w, h = p.h })
    return true
end

return M
