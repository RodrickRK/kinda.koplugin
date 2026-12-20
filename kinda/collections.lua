-- Kinda collections: KOReader's collections, shown the Kindle way.
--   * Collections: a list of your collections with how many books each has.
--     Tap one to see its books; hold for Rename / Delete; + makes a new one.
--   * A collection's books: Kinda's book list; holding a book adds
--     "Remove from this collection" to the book menu.
--   * The picker ("Add to collection…"): tick the collections a book (or the
--     selected books) belongs in; + makes a new collection.
-- Everything is stored in KOReader's own collection file, so KOReader's
-- collection screens show the same thing.
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template

local M = {}

local function RC()
    local rc = require("readcollection")
    pcall(rc._read, rc) -- picks up changes made elsewhere (cheap: checks the file's time)
    return rc
end

--- Does this KOReader have several collections (2024.07 and later)? Before
--- that it had only Favorites, and Kinda leaves collections to KOReader.
function M.supported()
    local ok, rc = pcall(require, "readcollection")
    return ok and type(rc) == "table" and type(rc.addCollection) == "function"
        and type(rc.getOrderedCollection) == "function" and type(rc.addItemsMultiple) == "function"
end

function M.display_name(name)
    local rc = require("readcollection")
    return name == rc.default_collection_name and _("Favorites") or name
end

local function names()
    local rc = RC()
    local list = {}
    for name in pairs(rc.coll or {}) do list[#list + 1] = name end
    -- the collections' order: coll_settings[name].order since KOReader 2025.04,
    -- coll_order[name] in 2024.07–2024.11, nothing before that
    local function order(name)
        local s = type(rc.coll_settings) == "table" and rc.coll_settings[name]
        if type(s) == "table" and tonumber(s.order) then return tonumber(s.order) end
        local o = type(rc.coll_order) == "table" and rc.coll_order[name]
        return tonumber(o) or 0
    end
    table.sort(list, function(a, b)
        local oa, ob = order(a), order(b)
        if oa ~= ob then return oa < ob end
        return a < b
    end)
    return list
end

local function count(name)
    local n = 0
    for __ in pairs(RC().coll[name] or {}) do n = n + 1 end
    return n
end

function M.files(name)
    local rc = RC()
    if not rc.coll[name] then return {} end
    local files = {}
    for __, item in ipairs(rc:getOrderedCollection(name)) do files[#files + 1] = item.file end
    return files
end

local function refresh_library()
    local fm = require("apps/filemanager/filemanager").instance
    if fm and fm.file_chooser then pcall(fm.file_chooser.refreshPath, fm.file_chooser) end
    pcall(function() require("kinda/home").refresh() end)
end

local function exists(name)
    return RC().coll[name] ~= nil or name == M.display_name(require("readcollection").default_collection_name)
end

local function new_collection(on_done)
    require("kinda/list_page").ask(_("New collection"), "", _("Create"), function(name)
        if exists(name) then
            UIManager:show(require("ui/widget/infomessage"):new{
                text = T(_("There's already a collection called \"%1\"."), name), timeout = 3 })
            return
        end
        local rc = RC()
        rc:addCollection(name)
        require("kinda/compat").write_collections(rc) -- save first: a refresh re-reads the file
        if on_done then on_done(name, rc) end
    end)
end

local function open_book(file)
    local FileManager = require("apps/filemanager/filemanager")
    pcall(function() require("kinda/home").close() end)
    require("kinda/compat").open_file(FileManager.instance, file)
end

--- One collection's books.
function M.show_collection(name, parent)
    local list
    list = require("kinda/book_list").show{
        title = M.display_name(name),
        files = M.files(name),
        empty = _("No books in this collection yet. Hold a book and choose \"Add to collection…\"."),
        on_open = function(file)
            if parent then parent:close() end
            open_book(file)
        end,
        on_hold = function(file, l)
            require("kinda/book_menu").show(file, {
                on_open = function(f) l:close(); if parent then parent:close() end; open_book(f) end,
                extra = { { text = _("Remove from this collection"), run = function()
                    RC():removeItem(file, name)
                    l:set_files(M.files(name))
                    if parent then parent:refresh() end
                    refresh_library()
                end } },
                on_change = function() l:set_files(M.files(name)); if parent then parent:refresh() end end,
            })
        end,
    }
    return list
end

--- Hold menu for a collection. `page` needs :refresh(); `open` (optional)
--- replaces "Open" (the Library opens a collection in its own grid).
local function collection_menu(name, page, open)
    local Popup = require("kinda/popup")
    local rc = require("readcollection")
    Popup.show({
        { text = _("Open"), run = function()
            if open then open(name) else M.show_collection(name, page) end
        end },
        { text = _("Rename…"), show = name ~= rc.default_collection_name, run = function()
            require("kinda/list_page").ask(_("Rename collection"), name, _("Rename"), function(new)
                if new == name then return end
                if exists(new) then
                    UIManager:show(require("ui/widget/infomessage"):new{
                        text = T(_("There's already a collection called \"%1\"."), new), timeout = 3 })
                    return
                end
                local r = RC()
                r:renameCollection(name, new)
                require("kinda/compat").write_collections(r)
                page:refresh()
            end)
        end },
        { text = _("Delete collection…"), show = name ~= rc.default_collection_name, run = function()
            UIManager:show(require("ui/widget/confirmbox"):new{
                text = T(_("Delete the collection \"%1\"?\n\nThe books stay in your library."), name),
                ok_text = _("Delete"),
                ok_callback = function()
                    local r = RC()
                    r:removeCollection(name)
                    r:write()
                    page:refresh()
                    refresh_library()
                end,
            })
        end },
    }, { title = M.display_name(name) })
end

--- All collections.
function M.show_list()
    if not M.supported() then return nil end -- KOReader's own list instead
    return require("kinda/list_page").show{
        title = _("Collections"),
        empty = _("No collections yet. Tap + to make one."),
        rows = function()
            local rows = {}
            for __, name in ipairs(names()) do
                local n = count(name)
                rows[#rows + 1] = {
                    title = M.display_name(name),
                    subtitle = T(N_("1 book", "%1 books", n), n),
                    right = "›",
                    on_tap = function(__, page) M.show_collection(name, page) end,
                    on_hold = function(__, page) collection_menu(name, page) end,
                }
            end
            return rows
        end,
        on_add = function(page) new_collection(function() page:refresh() end) end,
    }
end

--- Pick collections for a book (a path) or for several books (a set of paths).
--- on_done() runs when the picker closes.
function M.pick(file_or_files, on_done)
    if not M.supported() then return nil end -- KOReader's own picker instead
    local files = type(file_or_files) == "string" and { [file_or_files] = true } or file_or_files
    local function in_all(name)
        local rc = RC()
        local any = false
        for f in pairs(files) do
            any = true
            if not rc:isFileInCollection(f, name) then return false end
        end
        return any
    end
    local n = 0
    for __ in pairs(files) do n = n + 1 end
    local changed = false
    return require("kinda/list_page").show{
        title = n == 1 and _("Add to collection") or T(_("Add %1 books to collection"), n),
        empty = _("No collections yet. Tap + to make one."),
        rows = function()
            local rows = {}
            for __, name in ipairs(names()) do
                local on = in_all(name)
                rows[#rows + 1] = {
                    title = M.display_name(name),
                    check = on,
                    on_tap = function(__, page)
                        local rc = RC()
                        if on then
                            for f in pairs(files) do rc:removeItem(f, name, true) end
                        else
                            rc:addItemsMultiple(files, { [name] = true })
                        end
                        require("kinda/compat").write_collections(rc)
                        changed = true
                        page:refresh()
                    end,
                }
            end
            return rows
        end,
        on_add = function(page)
            new_collection(function(name, rc)
                rc:addItemsMultiple(files, { [name] = true })
                require("kinda/compat").write_collections(rc)
                changed = true
                page:refresh()
            end)
        end,
        on_close = function()
            if changed then refresh_library() end
            if on_done then on_done(changed) end
        end,
    }
end

-- for the Library's collection tiles (kinda/collection_tiles.lua)
M.names = names
M.menu = collection_menu
M.new_collection = new_collection

return M
