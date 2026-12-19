--[[
Kinda — a Kindle-like home, library and reading toolbar for KOReader.
Licensed under the PolyForm Noncommercial License 1.0.0 (see LICENSE).

Features (each can be turned off under Tools → Kinda):
  * Reader gestures: centre tap opens the reading menu; bottom strip turns pages.
  * Library header:  ALL | READING | FINISHED  …  FILTER  SORT  on the file browser.
  * Home screen:     search, Your library, Up next, New in your library.
  * Bottom bar:      Home | current book cover | Library.
  * Reading toolbar: centre tap shows Home, Aa, Go To, Search, Bookmark, menu and a page slider.
]]
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local Settings = require("kinda/settings")

-- Class-level hooks are installed once, when the plugin is first loaded.
local installed = false
local function install_once()
    if installed then return end
    installed = true
    -- fonts first: KOReader may build its font list as soon as a book opens
    local ok, err = pcall(function()
        local fonts = require("kinda/fonts")
        fonts.install()
        fonts.apply_default()
    end)
    if not ok then logger.warn("Kinda: fonts not installed:", err) end
    ok, err = pcall(function() require("kinda/home_folder").install() end)
    if not ok then logger.warn("Kinda: home folder guard not installed:", err) end
    ok, err = pcall(function() require("kinda/not_books").install() end)
    if not ok then logger.warn("Kinda: not-books filter not installed:", err) end
    ok, err = pcall(function() require("kinda/library_folders").install() end)
    if not ok then logger.warn("Kinda: library folders not installed:", err) end
    ok, err = pcall(function() require("kinda/collection_tiles").install() end)
    if not ok then logger.warn("Kinda: collection tiles not installed:", err) end
    ok, err = pcall(function() require("kinda/library_header").install() end)
    if not ok then logger.warn("Kinda: library header not installed:", err) end
    ok, err = pcall(function() require("kinda/home").install() end)
    if not ok then logger.warn("Kinda: home not installed:", err) end
    ok, err = pcall(function() require("kinda/reader").install_quiet_open() end)
    if not ok then logger.warn("Kinda: quiet open not installed:", err) end
    ok, err = pcall(function() require("kinda/library_pager").install() end)
    if not ok then logger.warn("Kinda: library pager not installed:", err) end
    ok, err = pcall(function() require("kinda/settings_page").install() end)
    if not ok then logger.warn("Kinda: settings page not installed:", err) end
    ok, err = pcall(function() require("kinda/control_centre").install() end)
    if not ok then logger.warn("Kinda: control centre not installed:", err) end
    ok, err = pcall(function() require("kinda/lock_screen").install() end)
    if not ok then logger.warn("Kinda: lock screen not installed:", err) end
    ok, err = pcall(function() require("kinda/covers").install() end)
    if not ok then logger.warn("Kinda: covers not installed:", err) end
    ok, err = pcall(function() require("kinda/layout").install() end)
    if not ok then logger.warn("Kinda: layout not installed:", err) end
    ok, err = pcall(function() require("kinda/book_menu").install() end)
    if not ok then logger.warn("Kinda: book menu not installed:", err) end
    ok, err = pcall(function() require("kinda/before_you_go").install() end)
    if not ok then logger.warn("Kinda: before you go not installed:", err) end
    ok, err = pcall(function() require("kinda/goodreads").install() end)
    if not ok then logger.warn("Kinda: goodreads not installed:", err) end
    ok, err = pcall(function() require("kinda/navbar").install() end)
    if not ok then logger.warn("Kinda: navbar not installed:", err) end
end
install_once()

local Kinda = WidgetContainer:extend{
    name = "kinda",
}

function Kinda:init()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
    if self.ui and self.ui.document and Settings.get("reader_gestures") then
        require("kinda/reader").install(self.ui)
    end
    -- The cover browser is loaded by now: make sure Library covers fill their tiles.
    if self.ui and not self.ui.document then
        pcall(function() require("kinda/collection_tiles").ensure_hooks() end)
        local Covers = require("kinda/covers")
        local was = Covers.installed()
        local ok, err = pcall(Covers.install)
        if not ok then logger.warn("Kinda: covers not installed:", err) end
        if ok and not was and Covers.installed() then
            -- the first page was built before the hook: redraw it with filled covers
            local ui = self.ui
            UIManager:nextTick(function()
                if ui.file_chooser then pcall(ui.file_chooser.updateItems, ui.file_chooser) end
            end)
        end
    end
    -- First run: the Library as a Kindle-like cover grid (once)
    if self.ui and not self.ui.document then
        local ui = self.ui
        UIManager:nextTick(function() -- after the cover browser plugin is set up
            local ok2, err2 = pcall(function() require("kinda/home_folder").apply_library_defaults(ui) end)
            if not ok2 then logger.warn("Kinda: library defaults:", err2) end
        end)
    end
    -- The file browser was just created (startup, or back from a book): show Home.
    if self.ui and not self.ui.document and Settings.get("home") then
        UIManager:nextTick(function() require("kinda/home").show() end)
    end
    -- First run without a home folder: ask where the books are (on top of Home)
    if self.ui and not self.ui.document then
        UIManager:scheduleIn(0.5, function()
            local ok2, err2 = pcall(function() require("kinda/home_folder").maybe_ask() end)
            if not ok2 then logger.warn("Kinda: home folder question:", err2) end
        end)
    end
    -- Goodreads Want to Read & automatic update check: quietly once a day on Wi-Fi
    if self.ui and not self.ui.document then
        pcall(function() require("kinda/goodreads/want").maybe_sync() end)
        pcall(function() require("kinda/updater").maybe_check() end)
    end
end

function Kinda:onNetworkConnected()
    pcall(function() require("kinda/goodreads/want").maybe_sync() end)
    pcall(function() require("kinda/updater").maybe_check() end)
end

function Kinda:addToMainMenu(menu_items)
    menu_items.kinda = {
        text = _("Kinda"),
        sorting_hint = "tools",
        -- built when opened, so it always matches kinda/menu_items.lua
        sub_item_table_func = function() return require("kinda/menu_items").tools_menu() end,
    }
end

return Kinda
