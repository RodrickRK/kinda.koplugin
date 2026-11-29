-- Plugin store: opens the App Store plugin (github.com/omer-faruq/appstore.koplugin)
-- when it's installed, so plugins (Kinda included) can be found and updated from
-- Kinda's Settings and the Library ⋮ menu. Kinda contains none of its code.
local M = {}

local function instance()
    local ReaderUI = require("apps/reader/readerui")
    local FM = require("apps/filemanager/filemanager")
    local ui = ReaderUI.instance or FM.instance
    local p = ui and ui.appstore
    if p and p.showBrowser then return p end
end

function M.available()
    return instance() ~= nil
end

function M.open()
    local p = instance()
    if p then
        local UIManager = require("ui/uimanager")
        UIManager:nextTick(function() p:showBrowser() end)
        return true
    end
    return false
end

return M
