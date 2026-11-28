-- Reader gestures: centre tap opens the reading menu; the bottom strip turns pages.
local Event = require("ui/event")
local Device = require("device")

local M = {}

local function link_or_highlight(ui, ges)
    for _, mod in ipairs({ ui.link, ui.highlight }) do
        if mod and mod.onTap then
            local ok, handled = pcall(mod.onTap, mod, nil, ges)
            if ok and handled then return true end
        end
    end
end

--- Opens the reading menu: Kinda's toolbar if available, else KOReader's own panel.
function M.open_menu(ui)
    local ok, Toolbar = pcall(require, "kinda/toolbar")
    if ok and Toolbar and Toolbar.show and require("kinda/settings").get("toolbar") then
        if Toolbar.is_shown and Toolbar.is_shown() then return end -- e.g. a long swipe sends many pans
        if Toolbar.show(ui) then return end
    end
    if ui.config then ui.config:onShowConfigMenu() end
end

--- Swipe down from the top: the control centre (Kindle-style), or the toolbar if it's off.
function M.swipe_down(ui)
    local ok, CC = pcall(require, "kinda/control_centre")
    if ok and CC.enabled() then
        if CC.is_shown() or CC.show() then return end
    end
    M.open_menu(ui)
end

--- Hide KOReader's "Opening file '…'" box: books just open, like on a Kindle.
--- (Class-level hook, installed once.)
function M.install_quiet_open()
    local ReaderUI = require("apps/reader/readerui")
    local InfoMessage = require("ui/widget/infomessage")
    local opening = false
    local orig_new = InfoMessage.new
    InfoMessage.new = function(cls, o, ...)
        if opening and type(o) == "table" then
            o.invisible = true
            opening = false -- only the first message, the "Opening file" one
        end
        return orig_new(cls, o, ...)
    end
    local orig_show = ReaderUI.showReaderCoroutine
    ReaderUI.showReaderCoroutine = function(self, ...)
        opening = true
        local ok, r = pcall(orig_show, self, ...)
        opening = false
        if not ok then error(r) end
        return r
    end
end

function M.install(ui)
    if not ui or not ui.document or not ui.registerTouchZones then return end
    ui:registerTouchZones({
        {
            id = "kinda_centre_tap",
            ges = "tap",
            screen_zone = { ratio_x = 0.25, ratio_y = 0.25, ratio_w = 0.5, ratio_h = 0.5 },
            overrides = { "tap_forward", "tap_backward", "readerconfigmenu_tap",
                          "readerconfigmenu_ext_tap", "readerfooter_tap" },
            handler = function(ges)
                if link_or_highlight(ui, ges) then return true end
                M.open_menu(ui)
                return true
            end,
        },
        -- The top of the page (where KOReader opens its own menu): a tap opens the toolbar,
        -- a swipe down opens the control centre. KOReader's menu is under Settings → All settings.
        {
            id = "kinda_top_tap",
            ges = "tap",
            screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1/8 },
            overrides = { "readermenu_tap", "readermenu_ext_tap" },
            handler = function(ges)
                if link_or_highlight(ui, ges) then return true end
                M.open_menu(ui)
                return true
            end,
        },
        {
            id = "kinda_top_ext_tap",
            ges = "tap",
            screen_zone = { ratio_x = 1/4, ratio_y = 0, ratio_w = 2/4, ratio_h = 1/5 },
            overrides = { "readermenu_tap", "readermenu_ext_tap" },
            handler = function(ges)
                if link_or_highlight(ui, ges) then return true end
                M.open_menu(ui)
                return true
            end,
        },
        {
            id = "kinda_top_swipe",
            ges = "swipe",
            screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1/5 },
            overrides = { "readermenu_swipe", "readermenu_ext_swipe" },
            handler = function(ges)
                if ges.direction ~= "south" then return false end
                M.swipe_down(ui)
                return true
            end,
        },
        {
            id = "kinda_top_pan",
            ges = "pan",
            screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1/5 },
            overrides = { "readermenu_pan", "readermenu_ext_pan" },
            handler = function(ges)
                if ges.direction ~= "south" then return false end
                M.swipe_down(ui)
                return true
            end,
        },
        {
            -- swipe up from the bottom edge: the page browser (Kindle page flip)
            id = "kinda_bottom_swipe",
            ges = "swipe",
            screen_zone = { ratio_x = 0, ratio_y = 0.8, ratio_w = 1, ratio_h = 0.2 },
            overrides = { "readerconfigmenu_swipe", "readerconfigmenu_ext_swipe", "rolling_swipe", "paging_swipe" },
            handler = function(ges)
                if ges.direction ~= "north" then return false end
                local ok, PB = pcall(require, "kinda/page_browser")
                if ok and (PB.is_shown() or PB.show(ui)) then return true end
                return false
            end,
        },
        {
            -- the same as a slow drag (KOReader opens its bottom menu on this too)
            id = "kinda_bottom_pan",
            ges = "pan",
            screen_zone = { ratio_x = 0, ratio_y = 0.8, ratio_w = 1, ratio_h = 0.2 },
            overrides = { "readerconfigmenu_pan", "readerconfigmenu_ext_pan", "rolling_pan", "paging_pan" },
            handler = function(ges)
                if ges.direction ~= "north" then return false end
                local ok, PB = pcall(require, "kinda/page_browser")
                if not ok then return false end
                if PB.is_shown() or PB.show(ui) then return true end
                return false
            end,
        },
        {
            -- KOReader opens its bottom menu here; Kinda turns pages instead
            -- (the status bar itself keeps its own tap).
            id = "kinda_bottom_tap",
            ges = "tap",
            screen_zone = { ratio_x = 0, ratio_y = 0.8, ratio_w = 1, ratio_h = 0.2 },
            overrides = { "readerconfigmenu_tap", "readerconfigmenu_ext_tap" },
            handler = function(ges)
                if link_or_highlight(ui, ges) then return true end
                local back = ges and ges.pos and ges.pos.x < Device.screen:getWidth() / 4
                ui:handleEvent(Event:new("GotoViewRel", back and -1 or 1))
                return true
            end,
        },
    })
end

return M
