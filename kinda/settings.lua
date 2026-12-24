-- Kinda settings, stored in G_reader_settings under "kinda".
local M = {}

M.DEFAULTS = {
    reader_gestures = true, -- centre tap menu + bottom-strip page turn
    library_header  = true, -- ALL | READING | FINISHED ... FILTER  SORT
    home            = true, -- Kindle-like Home screen (v0.2)
    navbar          = true, -- Home | cover | Library bar (v0.3)
    toolbar         = true, -- Kindle-like reading toolbar (v0.4)
    control_centre  = true, -- swipe down from the top: Wi-Fi, dark mode, rotate, refresh
    control_centre_brightness = true, -- brightness slider inside Control Centre
    home_back_exits = false, -- Back on Home leaves KOReader (e.g. to the Android launcher); off = Back does nothing, like a Kindle
    lock_screen     = true, -- clock, date and quote over the sleep screen (Kobo/Kindle)
    lock_screen_clock = true, -- show clock (time at sleep) on the lock screen overlay
    settings_page   = true, -- Kindle-like Settings list instead of KOReader's menu
    book_menu       = true, -- Kindle-style menu when holding a book
    before_you_go   = true, -- rating screen at the end of a book (instead of KOReader's pop-up)
    same_layout     = true, -- every book opens with the shared layout unless changed by hand
    kindle_font     = true, -- reading font: your own Bookerly if added, otherwise the bundled Literata
    library_flat    = true, -- Library shows every book (no folders), like a Kindle
    library_collections_in_all = false, -- collection tiles above the books in ALL (FILTER → Collections shows only them)
    library_covers_fill = true, -- Library covers fill the same 2:3 tile
    hide_helper_files = true, -- leave launcher scriptlets (*.sh) and JAILBROKEN.txt out of Home and the Library
    hide_dictionaries = true, -- leave Kindle dictionaries out of Home and the Library (their covers crash low-memory Kindles)
    store           = true, -- Store (OPDS catalogues + plugin sources), cart beside the search box
    store_zlibrary  = true, -- bundled Z-Library Store source
    store_annas     = true, -- bundled Anna's Archive Store source
    auto_update_check = true, -- quietly check GitHub releases on Wi-Fi and prompt once per new version
    ui_size         = "large", -- standard | large | xlarge (kinda/ui.lua)
}

local function store()
    return G_reader_settings:readSetting("kinda") or {}
end

function M.get(key)
    local v = store()[key]
    if v == nil then return M.DEFAULTS[key] end
    return v
end

function M.set(key, value)
    local t = store()
    t[key] = value
    G_reader_settings:saveSetting("kinda", t)
end

function M.toggle(key)
    M.set(key, not M.get(key))
end

return M
