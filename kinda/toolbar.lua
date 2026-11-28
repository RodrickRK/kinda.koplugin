-- Kinda reading toolbar, opened by a tap in the middle of the page.
--   Top:    ‹ Home                      Aa  Go To  Search  Bookmark  ⋮
--   Bottom: chapter title · Page X of Y · page slider
--   Aa replaces the bottom part with font, size, line spacing and margins.
-- Tap anywhere on the page (outside the bars) or press Back to close it.
local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local Device = require("device")
local Event = require("ui/event")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local Font = require("ui/font")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")
local T = require("ffi/util").template
local logger = require("logger")

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}
local current

-- ---------------------------------------------------------------- slider
local Slider = InputContainer:extend{ width = nil, height = nil, page = 1, total = 1, on_change = nil }

function Slider:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    local range = function() return self.dimen end
    self.ges_events = {
        TapSlide = { GestureRange:new{ ges = "tap", range = range } },
        PanSlide = { GestureRange:new{ ges = "pan_release", range = range } },
        SwipeSlide = { GestureRange:new{ ges = "swipe", range = range } },
    }
end

function Slider:getSize() return Geom:new{ w = self.width, h = self.height } end

function Slider:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    local knob = S(18)
    local track_x, track_w = x + knob / 2, self.width - knob
    local cy = y + math.floor(self.height / 2)
    local frac = self.total > 1 and (self.page - 1) / (self.total - 1) or 0
    local kx = track_x + math.floor(track_w * frac)
    bb:paintRect(track_x, cy - S(1), track_w, S(2), Blitbuffer.COLOR_DARK_GRAY)
    -- chapter starts as small ticks above the track
    if self.ticks and self.total > 1 then
        for _, tp in ipairs(self.ticks) do
            local tx = track_x + math.floor(track_w * (tp - 1) / (self.total - 1))
            bb:paintRect(tx, cy - S(9), S(2), S(7), Blitbuffer.COLOR_DARK_GRAY)
        end
    end
    bb:paintRect(track_x, cy - S(2), kx - track_x, S(4), Blitbuffer.COLOR_BLACK)
    bb:paintRoundedRect(kx - knob / 2, cy - knob / 2, knob, knob, Blitbuffer.COLOR_BLACK, knob / 2)
end

function Slider:page_at(px)
    local knob = S(18)
    local frac = (px - self.dimen.x - knob / 2) / (self.width - knob)
    frac = math.max(0, math.min(1, frac))
    return math.floor(1 + frac * (self.total - 1) + 0.5)
end

function Slider:onTapSlide(_, ges)
    if self.on_change then self.on_change(self:page_at(ges.pos.x)) end
    return true
end
function Slider:onPanSlide(_, ges)
    if self.on_change then self.on_change(self:page_at(ges.pos.x)) end
    return true
end
function Slider:onSwipeSlide(_, ges)
    -- a quick drag: use where the finger ended
    local x = ges.pos.x
    if ges.direction == "east" then x = x + (ges.distance or 0)
    elseif ges.direction == "west" then x = x - (ges.distance or 0) end
    if self.on_change then self.on_change(self:page_at(x)) end
    return true
end

-- ---------------------------------------------------------------- toolbar
local Toolbar = InputContainer:extend{
    name = "kinda_toolbar",
    ui = nil,
    sheet = false, -- showing the Aa sheet instead of the page slider
}

function Toolbar:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.pad = math.floor(sw * 0.042)
    self.ges_events = {
        TapOutside = { GestureRange:new{ ges = "tap", range = self.dimen } },
    }
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    self:build()
end

function Toolbar:doc() return self.ui.document end

function Toolbar:page_info()
    local ui = self.ui
    local page = ui.getCurrentPage and ui:getCurrentPage() or 1
    local total = self:doc():getPageCount() or 1
    return page, total
end

local function icon_button(icon, cb, parent)
    return Button:new{
        icon = icon, icon_width = S(30), icon_height = S(30),
        bordersize = 0, padding = S(8), callback = cb, show_parent = parent,
    }
end

local function text_button(text, cb, parent, opts)
    opts = opts or {}
    return Button:new{
        text = text, callback = cb, show_parent = parent,
        bordersize = opts.border and S(1) or 0, radius = opts.border and S(6) or nil,
        padding = S(6), padding_h = S(10),
        text_font_size = F(opts.size or 17), text_font_bold = opts.bold == true,
        width = opts.width,
    }
end

function Toolbar:build_top()
    local sw = self.dimen.w
    local ui = self.ui
    local function run(f) return function() self:close(); f() end end
    local bookmarked = ui.bookmark and ui.bookmark.isPageBookmarked and ui.bookmark:isPageBookmarked()
    local right = HorizontalGroup:new{
        text_button("Aa", function() self.sheet = not self.sheet; self:refresh() end, self,
            { size = 20, bold = self.sheet }),
        icon_button("appbar.navigation", run(function()
            if not require("kinda/goto").show(ui) then ui.toc:onShowToc() end
        end), self),
        icon_button("appbar.pageview", run(function() require("kinda/page_browser").show(ui) end), self),
        icon_button("appbar.search", run(function() ui.search:onShowFulltextSearchInput() end), self),
        icon_button(bookmarked and "star.full" or "star.empty", function()
            ui.bookmark:onToggleBookmark(); self:refresh()
        end, self),
        icon_button("appbar.menu", run(function()
            local SP = require("kinda/settings_page")
            if not (require("kinda/settings").get("settings_page") and SP.show()) then ui.menu:onShowMenu() end
        end), self),
    }
    local left = text_button("‹ " .. _("Home"), run(function() ui:onHome() end), self, { size = 18 })
    local gap = sw - 2 * self.pad - left:getSize().w - right:getSize().w
    local row = HorizontalGroup:new{
        align = "center",
        left, HorizontalSpan:new{ width = math.max(0, gap) }, right,
    }
    local title = ui.doc_props and (ui.doc_props.display_title or ui.doc_props.title) or ""
    local title_w = TextWidget:new{ text = title, face = Font:getFace("cfont", F(14)),
        max_width = sw - 2 * self.pad }
    return FrameContainer:new{
        bordersize = 0, background = Blitbuffer.COLOR_WHITE,
        padding = 0, padding_left = self.pad, padding_right = self.pad,
        padding_top = S(8), padding_bottom = S(6), width = sw,
        VerticalGroup:new{
            align = "center",
            row,
            title ~= "" and title_w or VerticalSpan:new{ width = 0 },
        },
    }
end

function Toolbar:build_progress()
    local sw = self.dimen.w
    local W = sw - 2 * self.pad
    local page, total = self:page_info()
    local chapter = self.ui.toc and self.ui.toc:getTocTitleOfCurrentPage() or ""
    local f = Font:getFace("cfont", F(15))
    local pct = total > 0 and math.floor(page / total * 100 + 0.5) or 0
    local info = TextWidget:new{ text = T(_("Page %1 of %2 · %3%"), page, total, pct), face = f }
    local chap = TextWidget:new{ text = chapter ~= "" and chapter or " ", face = f, bold = true,
        max_width = W - info:getSize().w - S(16) }
    local row = HorizontalGroup:new{
        chap, HorizontalSpan:new{ width = math.max(0, W - chap:getSize().w - info:getSize().w) }, info,
    }
    -- time (or pages) left in this chapter
    local left_text
    local toc = self.ui.toc
    local left = toc and toc.getChapterPagesLeft and toc:getChapterPagesLeft(page, true)
    if not left and self.ui.document.getTotalPagesLeft then left = self.ui.document:getTotalPagesLeft(page) end
    if left then
        local st = self.ui.statistics
        local avg = st and st.settings and st.settings.is_enabled and st.avg_time
        if avg and avg == avg and avg > 0 then
            local mins = math.max(1, math.floor(left * avg / 60 + 0.5))
            left_text = mins < 60 and T(_("%1 min left in chapter"), mins)
                or T(_("%1 h %2 min left in chapter"), math.floor(mins / 60), mins % 60)
        else
            left_text = left == 1 and _("1 page left in chapter") or T(_("%1 pages left in chapter"), left)
        end
    end
    local ticks
    if toc and toc.getTocTicksFlattened then
        local ok, t = pcall(toc.getTocTicksFlattened, toc)
        if ok and type(t) == "table" then ticks = t end
    end
    local slider = Slider:new{ width = W, height = S(44), page = page, total = total, ticks = ticks,
        on_change = function(p)
            self.ui:handleEvent(Event:new("GotoPage", p))
            self:refresh()
        end }
    local g = VerticalGroup:new{ align = "left", row }
    if left_text then
        g[#g + 1] = VerticalSpan:new{ width = S(2) }
        g[#g + 1] = TextWidget:new{ text = left_text, face = Font:getFace("cfont", F(13)),
            fgcolor = Blitbuffer.COLOR_DARK_GRAY }
    end
    g[#g + 1] = VerticalSpan:new{ width = S(4) }
    g[#g + 1] = slider
    return g
end

-- Aa sheet: Themes / Font / Layout / More tabs (kinda/aa_sheet.lua)
function Toolbar:build_sheet()
    return require("kinda/aa_sheet").build(self, self.dimen.w - 2 * self.pad)
end

function Toolbar:build()
    local sw = self.dimen.w
    local top = self:build_top()
    local content = self.sheet and self:build_sheet() or self:build_progress()
    local bottom = FrameContainer:new{
        bordersize = 0, background = Blitbuffer.COLOR_WHITE,
        padding = 0, padding_left = self.pad, padding_right = self.pad,
        padding_top = S(12), padding_bottom = S(14), width = sw,
        content,
    }
    self[1] = top
    self[2] = bottom
    self.top_h = top:getSize().h
    self.bottom_h = bottom:getSize().h
end

function Toolbar:paintTo(bb, x, y)
    local sw, sh = self.dimen.w, self.dimen.h
    self[1]:paintTo(bb, x, y)
    bb:paintRect(x, y + self.top_h, sw, S(2), Blitbuffer.COLOR_BLACK)
    local by = y + sh - self.bottom_h
    bb:paintRect(x, by - S(2), sw, S(2), Blitbuffer.COLOR_BLACK)
    self[2]:paintTo(bb, x, by)
end

function Toolbar:in_bars(pos)
    return pos.y <= self.top_h + S(2) or pos.y >= self.dimen.h - self.bottom_h - S(2)
end

function Toolbar:onTapOutside(_, ges)
    if ges and ges.pos and self:in_bars(ges.pos) then return true end
    self:close()
    return true
end

function Toolbar:onClose() self:close(); return true end

function Toolbar:refresh()
    if current ~= self then return end
    local old_bottom = self.bottom_h
    self:build()
    local h = math.max(old_bottom or 0, self.bottom_h)
    UIManager:setDirty(self, "ui", Geom:new{ x = 0, y = 0, w = self.dimen.w, h = self.top_h + S(2) })
    UIManager:setDirty(self.ui, "ui", Geom:new{ x = 0, y = self.dimen.h - h - S(2), w = self.dimen.w, h = h + S(2) })
    UIManager:setDirty(self, "ui", Geom:new{ x = 0, y = self.dimen.h - h - S(2), w = self.dimen.w, h = h + S(2) })
end

function Toolbar:close()
    if current == self then current = nil end
    UIManager:close(self, "ui", Geom:new{ x = 0, y = 0, w = self.dimen.w, h = self.dimen.h })
end

function Toolbar:onCloseWidget()
    if current == self then current = nil end
    -- repaint the page under the bars
    UIManager:setDirty(self.ui, "ui")
end

function M.is_shown() return current ~= nil end

--- Show the toolbar for a reader. Returns true when shown.
function M.show(ui)
    if not (ui and ui.document) then return false end
    if current then current:close() end
    local ok, tb = pcall(Toolbar.new, Toolbar, { ui = ui })
    if not ok then
        logger.warn("Kinda: toolbar failed:", tb)
        return false
    end
    current = tb
    UIManager:show(tb, "ui")
    return true
end

return M
