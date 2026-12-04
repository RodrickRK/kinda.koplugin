-- Kinda Library menu: the ⋮ at the top right of the Library opens a Kindle-style
-- drop-down instead of KOReader's button dialog.
--   Settings · Collections · Reading history · Select books · New folder ·
--   Paste (when something is cut/copied) · Go to top folder · Folder shortcuts ·
--   Open a random book · More options… (KOReader's original menu)
-- Every row runs KOReader's own file browser action.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local logger = require("logger")

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}

local function items(fm)
    local fc = fm.file_chooser
    local list = {
        { text = _("Store"), run = function() require("kinda/store/ui").show() end,
          show = require("kinda/settings").get("store") and true or false },
        { text = _("Settings"), run = function() require("kinda/settings_page").show() end },
        { text = _("Collections"), run = function()
            if not require("kinda/collections").show_list() then fm.collections:onShowCollList() end
        end, show = fm.collections ~= nil },
        { text = _("Reading history"), run = function()
            if not require("kinda/history").show() then fm.history:onShowHist() end
        end, show = fm.history ~= nil },
        { text = _("Reading stats"), run = function()
            require("kinda/reading_stats").show()
        end },
        { text = _("Select books"), run = function() fm:onToggleSelectMode() end },
        { text = _("New folder"), run = function() fm:createFolder() end },
        { text = _("Paste"), run = function() fm:pasteFileFromClipboard() end, show = fm.clipboard ~= nil },
        { text = _("Go to top folder"), run = function()
            local home = G_reader_settings:readSetting("home_dir")
            if home and fc then fc:changeToPath(home) end
        end },
        { text = _("Folder shortcuts"), run = function()
            if not require("kinda/shortcuts").show() then fm.folder_shortcuts:onShowFolderShortcutsDialog() end
        end,
          show = fm.folder_shortcuts ~= nil },
        { text = _("Plugin store"), run = function() require("kinda/appstore").open() end,
          show = require("kinda/appstore").available() },
        { text = _("Open a random book"), run = function() fm:openRandomFile(fc and fc.path, false) end },
        { text = _("More options…"), run = function() fm:onShowPlusMenu() end, more = true },
    }
    local out = {}
    for _, it in ipairs(list) do
        if it.show ~= false then out[#out + 1] = it end
    end
    return out
end

local Menu = InputContainer:extend{ name = "kinda_library_menu", fm = nil, anchor_y = 0 }

function Menu:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.items = items(self.fm)
    self.row_h = math.floor(sh * R(0.058))
    self.w = math.floor(sw * 0.58)
    self.pad = math.floor(sw * 0.042)
    self.x = sw - self.pad - self.w
    self.y = self.anchor_y
    self.h = #self.items * self.row_h + S(4)
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    if Device:hasKeys() then self.key_events = { Close = { { Device.input.group.Back } } } end
end

function Menu:paintTo(bb, x, y)
    local px, py = x + self.x, y + self.y
    -- shadow-free e-ink panel: white box, black border
    bb:paintRect(px, py, self.w, self.h, Blitbuffer.COLOR_WHITE)
    bb:paintBorder(px, py, self.w, self.h, S(2), Blitbuffer.COLOR_BLACK, S(8))
    local f = Font:getFace("cfont", F(17))
    for i, it in ipairs(self.items) do
        local ry = py + S(2) + (i - 1) * self.row_h
        local t = TextWidget:new{ text = it.text, face = f, max_width = self.w - 2 * S(18) }
        t:paintTo(bb, px + S(18), ry + math.floor((self.row_h - t:getSize().h) / 2)); t:free()
        if i < #self.items then
            local line = it.more and S(2) or 1
            local nxt = self.items[i + 1]
            if nxt and nxt.more then line = 1 end
            bb:paintRect(px + S(12), ry + self.row_h - 1, self.w - S(24), line, Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
end

function Menu:onTap(_, ges)
    local gx, gy = ges.pos.x - self.x, ges.pos.y - self.y - S(2)
    self:close()
    if gx < 0 or gx > self.w or gy < 0 then return true end
    local it = self.items[math.floor(gy / self.row_h) + 1]
    if it then
        UIManager:nextTick(function()
            local ok, err = pcall(it.run)
            if not ok then logger.warn("Kinda: library menu:", err) end
        end)
    end
    return true
end

function Menu:onClose() self:close(); return true end

function Menu:close()
    UIManager:close(self, "ui", Geom:new{ x = self.x - S(4), y = self.y - S(4), w = self.w + S(8), h = self.h + S(8) })
end

--- Show the menu below y (the bottom of the ⋮ button).
function M.show(fm, anchor_y)
    if not fm then return false end
    local ok, m = pcall(Menu.new, Menu, { fm = fm, anchor_y = anchor_y or 0 })
    if not ok then
        logger.warn("Kinda: library menu failed:", m)
        return false
    end
    UIManager:show(m, "ui", Geom:new{ x = m.x, y = m.y, w = m.w, h = m.h })
    return true
end

return M
