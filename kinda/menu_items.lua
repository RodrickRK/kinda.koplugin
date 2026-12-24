-- Kinda's menu entries, defined once. KOReader's Tools → Kinda menu lists them
-- all; Kinda's Settings page places each one in the category it's about.
-- Entries are KOReader menu items (text/text_func, checked_func, callback,
-- sub_item_table), so both menus run them the same way.
--
-- Switches that need a restart ask right away in KOReader's menu; on Kinda's
-- Settings page they're noted, and Settings asks once when it closes.
local _ = require("gettext")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local Settings = require("kinda/settings")

local M = {}

local restart_pending = false

--- A switch changed that needs a restart (asks now, or when Settings closes).
function M.needs_restart()
    local ok, SP = pcall(require, "kinda/settings_page")
    if ok and SP.is_shown and SP.is_shown() then
        restart_pending = true
    else
        UIManager:askForRestart()
    end
end

--- Settings is closing: ask once if anything needs a restart.
function M.flush_restart()
    if restart_pending then
        restart_pending = false
        UIManager:askForRestart()
    end
end

local function toggle(key, text, no_restart)
    return {
        text = text,
        checked_func = function() return Settings.get(key) end,
        callback = function()
            Settings.toggle(key)
            if not no_restart then M.needs_restart() end
        end,
    }
end

local function ui_size()
    local names = { standard = _("Standard"), large = _("Large"), xlarge = _("Extra large") }
    local t = {}
    for __, s in ipairs({ "standard", "large", "xlarge" }) do
        t[#t + 1] = {
            text = names[s],
            radio = true,
            checked_func = function() return Settings.get("ui_size") == s end,
            callback = function() Settings.set("ui_size", s) end,
        }
    end
    return {
        text_func = function() return T(_("Interface size: %1"), names[Settings.get("ui_size")] or _("Large")) end,
        sub_item_table = t,
    }
end

--- One entry by name (a fresh table each time).
function M.get(name)
    local f = M.defs[name]
    return f and f() or nil
end

M.defs = {
    home_folder = function() return {
        text_func = function()
            local h = require("kinda/home_folder").get()
            return T(_("Home folder: %1"), h or _("not set"))
        end,
        keep_menu_open = true, kinda_opens = true,
        callback = function() require("kinda/home_folder").choose(require("kinda/home_folder").get()) end,
    } end,
    library_folders = function() return {
        text_func = function()
            local n = #require("kinda/library_folders").extra_saved()
            return n > 0 and T(_("Library folders: home + %1"), n) or _("Library folders")
        end,
        keep_menu_open = true, kinda_opens = true,
        callback = function() require("kinda/library_folders").show() end,
    } end,
    reader_gestures = function() return toggle("reader_gestures", _("Centre-tap menu and page-turn strip")) end,
    library_header = function() return toggle("library_header", _("Filter and sort header")) end,
    home = function() return toggle("home", _("Home screen")) end,
    home_back_exits = function() return toggle("home_back_exits", _("Home: Back button exits KOReader"), true) end,
    navbar = function() return toggle("navbar", _("Bottom bar (Home, book cover, Library)")) end,
    toolbar = function() return toggle("toolbar", _("Reading toolbar (centre tap)")) end,
    store = function() return toggle("store", _("Store (cart beside the search box)")) end,
    store_zlibrary = function() return toggle("store_zlibrary", _("Store: Z-Library"), true) end,
    store_annas = function() return toggle("store_annas", _("Store: Anna's Archive"), true) end,
    book_menu = function() return toggle("book_menu", _("Kindle-style menu when holding a book")) end,
    library_flat = function() return toggle("library_flat", _("Show every book (no folders)")) end,
    library_collections_in_all = function()
        if not require("kinda/collections").supported() then return nil end -- KOReader before 2024.07
        return toggle("library_collections_in_all", _("Show collections in ALL"), true)
    end,
    library_covers_fill = function() return toggle("library_covers_fill", _("Covers all the same size")) end,
    hide_helper_files = function()
        return toggle("hide_helper_files", _("Hide launcher scripts, JAILBROKEN.txt and crash reports"), true)
    end,
    hide_dictionaries = function() return toggle("hide_dictionaries", _("Hide Kindle dictionaries"), true) end,
    same_layout = function() return toggle("same_layout", _("Same layout for every book")) end,
    kindle_font = function() return toggle("kindle_font", _("Kindle-like font (Bookerly if added, else Literata)")) end,
    before_you_go = function() return toggle("before_you_go", _("'Before you go' at the end of a book")) end,
    settings_page = function() return toggle("settings_page", _("Use Kinda's Settings page")) end,
    control_centre = function() return toggle("control_centre", _("Swipe down for the control centre")) end,
    control_centre_brightness = function()
        return toggle("control_centre_brightness", _("Brightness slider in the control centre"), true)
    end,
    lock_screen = function() return toggle("lock_screen", _("Time, date and quote on the lock screen")) end,
    lock_screen_clock = function() return toggle("lock_screen_clock", _("Show the clock"), true) end,
    ui_size = ui_size,
    zlibrary_account = function() return {
        text = _("Z-Library account…"), kinda_opens = true,
        enabled_func = function() return Settings.get("store") and Settings.get("store_zlibrary") end,
        callback = function() require("kinda/store/zlibrary_account").show() end,
    } end,
    goodreads = function() return {
        text = _("Goodreads…"), kinda_opens = true,
        callback = function() require("kinda/goodreads").show() end,
    } end,
    preview_lock_screen = function() return {
        text = _("Preview lock screen"),
        callback = function() require("kinda/lock_screen").preview() end,
    } end,
    reading_stats = function() return {
        text = _("Reading stats"), kinda_opens = true,
        callback = function() require("kinda/reading_stats").show() end,
    } end,
    plugin_store = function()
        if not require("kinda/appstore").available() then return nil end
        return {
            text = _("Plugin store (find and update plugins)"),
            callback = function() require("kinda/appstore").open() end,
        }
    end,
    auto_update_check = function()
        return toggle("auto_update_check", _("Check for updates automatically on Wi-Fi"), true)
    end,
    check_updates = function() return {
        text_func = function()
            return T(_("Check for updates (version %1)"), require("kinda/updater").current_version())
        end,
        callback = function() require("kinda/updater").check() end,
    } end,
}

--- KOReader's Tools → Kinda menu: everything, in one list (the fallback when
--- Kinda's Settings page is off, or another UI plugin is in charge).
function M.tools_menu()
    local list = {}
    local function add(name, sep)
        local it = M.get(name)
        if it then
            if sep then it.separator = true end
            list[#list + 1] = it
        end
    end
    add("home_folder"); add("library_folders", true)
    for __, n in ipairs({ "reader_gestures", "library_header", "home", "home_back_exits", "navbar", "toolbar", "store",
            "store_zlibrary", "store_annas", "book_menu", "library_flat", "library_collections_in_all",
            "library_covers_fill", "hide_helper_files", "hide_dictionaries", "same_layout", "kindle_font",
            "before_you_go", "settings_page", "control_centre", "control_centre_brightness",
            "lock_screen", "lock_screen_clock", "ui_size", "zlibrary_account", "goodreads",
            "preview_lock_screen", "auto_update_check", "check_updates" }) do
        add(n)
    end
    return list
end

return M
