-- Kinda library folders: the home folder plus any extra folders whose books
-- also belong in the Library (an SD card, a Calibre folder, Downloads…).
--
--   * The home folder stays the main one: the Library starts there, the Store
--     downloads there, and "Go to top folder" goes there.
--   * Books in extra folders show in ALL, on Home, in search and in Goodreads
--     matching, as if they were in the home folder.
--   * With folders shown (not "every book"), each extra folder is a folder
--     tile at the top of the home folder; going up from it returns home.
--   * A folder that is missing (an SD card that's out) is skipped and kept.
--   * Removing a folder only stops listing it; nothing is ever deleted.
local _ = require("gettext")
local T = require("ffi/util").template
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local UIManager = require("ui/uimanager")
local Settings = require("kinda/settings")

local M = {}

local function is_dir(p) return p and lfs.attributes(p, "mode") == "directory" end
local function strip_slash(p) return (p and p ~= "/") and (p:gsub("/+$", "")) or p end
local function inside(path, root) return path == root or path:sub(1, #root + 1) == root .. "/" end

local function basename(p) return (p:match("([^/]+)/*$")) or p end

--- Extra folders as saved (existing or not), in the order they were added.
function M.extra_saved()
    local t = Settings.get("library_folders")
    if type(t) ~= "table" then return {} end
    local out = {}
    for __, p in ipairs(t) do if type(p) == "string" then out[#out + 1] = p end end
    return out
end

--- Extra folders that exist right now.
function M.extra()
    local out = {}
    for __, p in ipairs(M.extra_saved()) do
        if is_dir(p) then out[#out + 1] = p end
    end
    return out
end

--- Every library folder that exists: home first, then the extra ones.
function M.roots()
    local out = {}
    local home = require("kinda/home_folder").get()
    if home then out[1] = home end
    for __, p in ipairs(M.extra()) do out[#out + 1] = p end
    return out
end

--- The extra folder `path` is, or is inside (nil for anything else).
function M.extra_root_of(path)
    if not path then return nil end
    path = strip_slash(path)
    for __, root in ipairs(M.extra()) do
        if inside(path, root) then return root end
    end
end

function M.is_extra_root(path)
    if not path then return false end
    path = strip_slash(path)
    for __, root in ipairs(M.extra()) do
        if path == root then return true end
    end
    return false
end

-- ---------------------------------------------------------------- adding / removing
--- Why a folder can't be added (a message), or nil if it can.
function M.refusal(path)
    path = strip_slash(path)
    if not is_dir(path) then return _("That folder doesn't exist.") end
    if path == "/" then return _("Please pick a folder with books in it, not the top of the device.") end
    local data_dir = strip_slash(require("datastorage"):getDataDir())
    if data_dir and (inside(path, data_dir) or inside(data_dir, path)) then
        return _("That's KOReader's own folder (or contains it). Please pick a folder with books in it.")
    end
    local home = require("kinda/home_folder").get()
    if not home then return _("Set a home folder first.") end
    if inside(path, home) then return _("That folder is already in your library (it's inside the home folder).") end
    if inside(home, path) then return _("That folder contains your home folder. Pick a folder outside it, or change the home folder.") end
    for __, p in ipairs(M.extra_saved()) do
        if p == path then return _("That folder is already in your library.") end
        if inside(path, p) then return T(_("That folder is already in your library (it's inside %1)."), p) end
        if inside(p, path) then return T(_("That folder contains %1, which is already in your library. Remove that one first."), p) end
    end
end

local function changed()
    G_reader_settings:flush()
    require("kinda/book_index").invalidate()
    pcall(function()
        local FileManager = require("apps/filemanager/filemanager")
        local fm = FileManager.instance
        if fm and fm.file_chooser then
            if fm.file_chooser.clearSortingCache then fm.file_chooser:clearSortingCache() end
            fm.file_chooser:refreshPath()
        end
    end)
    pcall(function() require("kinda/home").refresh() end)
end

function M.add(path)
    path = strip_slash(path)
    local why = M.refusal(path)
    if why then return false, why end
    local t = M.extra_saved()
    t[#t + 1] = path
    Settings.set("library_folders", t)
    changed()
    return true
end

function M.remove(path)
    local t = {}
    for __, p in ipairs(M.extra_saved()) do
        if p ~= path then t[#t + 1] = p end
    end
    Settings.set("library_folders", t)
    changed()
end

-- ---------------------------------------------------------------- the dialog
local function info(text, timeout)
    UIManager:show(require("ui/widget/infomessage"):new{ text = text, timeout = timeout or 4 })
end

local function device_root()
    local Device = require("device")
    local base = strip_slash(Device.home_dir)
    if is_dir(base) and base ~= "/" then return base end
    return "/"
end

function M.choose_new(on_done)
    local picked = require("kinda/folder_picker").pick{
        start = device_root(),
        title = _("Add a library folder"),
        use_text = _("Add “%1”"),
        on_pick = function(path)
            local ok, why = M.add(path)
            if not ok then return false, why end
            info(T(_("Books in %1 now show in your library."), basename(strip_slash(path))), 3)
            if on_done then UIManager:nextTick(on_done) end
            return true
        end,
    }
    if picked then return end
    -- fallback: KOReader's picker
    local PathChooser = require("ui/widget/pathchooser")
    UIManager:show(PathChooser:new{
        select_directory = true,
        select_file = false,
        path = device_root(),
        onConfirm = function(path)
            local ok, why = M.add(path)
            if ok then
                info(T(_("Books in %1 now show in your library."), basename(strip_slash(path))), 3)
            else
                info(why)
            end
            if on_done then UIManager:nextTick(on_done) end
        end,
    })
end

--- Kinda's list page: the home folder, then the extra ones; + adds a folder.
function M.show()
    local function confirm_remove(p, page)
        UIManager:show(require("ui/widget/confirmbox"):new{
            text = T(_("Stop showing books from %1?\n\nNothing is deleted. Add it again any time."), basename(p)),
            ok_text = _("Remove"),
            ok_callback = function() M.remove(p); page:refresh() end,
        })
    end
    return require("kinda/list_page").show{
        title = _("Library folders"),
        rows = function()
            local rows = {}
            local home = require("kinda/home_folder").get()
            rows[#rows + 1] = {
                title = home and basename(home) or _("Home folder not set"),
                subtitle = home and T(_("Home folder · %1"), home) or _("Tap to choose where your books are"),
                right = "›",
                on_tap = function(__, page)
                    require("kinda/home_folder").choose(home, function() page:refresh() end)
                end,
            }
            for __, p in ipairs(M.extra_saved()) do
                local missing = not is_dir(p)
                rows[#rows + 1] = {
                    title = basename(p),
                    subtitle = missing and T(_("%1 · not found"), p) or p,
                    right = "✕",
                    on_tap = function(__, page) confirm_remove(p, page) end,
                    on_hold = function(__, page) confirm_remove(p, page) end,
                }
            end
            return rows
        end,
        on_add = function(page)
            if not require("kinda/home_folder").get() then
                info(_("Set a home folder first."))
                return
            end
            M.choose_new(function() page:refresh() end)
        end,
    }
end

-- ---------------------------------------------------------------- hooks
local installed = false

--- Library listing (extra folders in "every book" and folder views), going up
--- from an extra folder, and file search.
function M.install()
    if installed then return end
    local ok, FileChooser = pcall(require, "ui/widget/filechooser")
    if not (ok and FileChooser and FileChooser.getList) then return end
    installed = true
    local NotBooks = require("kinda/not_books")

    local orig_list = FileChooser.getList
    FileChooser.getList = function(self, path, collate)
        -- newer KOReader also returns whether the folder could be read
        local dirs, files, readable = orig_list(self, path, collate)
        if not NotBooks.is_library(self) then return dirs, files, readable end
        local home = require("kinda/home_folder").get()
        if not home or strip_slash(path) ~= home then return dirs, files, readable end
        local extras = M.extra()
        if #extras == 0 then return dirs, files, readable end
        for __, root in ipairs(extras) do
            if FileChooser.show_flat_view then
                -- (older KOReader: kinda/flat_view.lua already listed these books)
                if self.getPathList then
                    local ok2, err = pcall(self.getPathList, self, root, collate, dirs, files)
                    if not ok2 then logger.warn("Kinda library folder:", root, err) end
                end
            else
                local item = true
                if collate then
                    item = self:getListItem(path, basename(root), root, lfs.attributes(root) or {}, collate)
                end
                table.insert(dirs, item)
            end
        end
        return dirs, files, readable
    end
    -- how long the Library's listing takes (home + extra folders), for the log
    local our_list = FileChooser.getList
    FileChooser.getList = function(self, path, collate)
        if not NotBooks.is_library(self) then return our_list(self, path, collate) end
        return require("kinda/book_index").timed("library list", our_list, self, path, collate)
    end

    -- going up from the top of an extra folder returns to the home folder
    local orig_change = FileChooser.changeToPath
    FileChooser.changeToPath = function(self, path, focused_path)
        if NotBooks.is_library(self) and self.path and M.is_extra_root(self.path) and path
                and strip_slash(path) == strip_slash(self.path) .. "/.." then
            local home = require("kinda/home_folder").get()
            if home then return orig_change(self, home, self.path) end
        end
        return orig_change(self, path, focused_path)
    end

    -- file search from the home folder also searches the extra folders
    local ok_fs, FileSearcher = pcall(require, "apps/filemanager/filemanagerfilesearcher")
    if ok_fs and FileSearcher and FileSearcher.getList then
        local orig_search = FileSearcher.getList
        FileSearcher.getList = function(self, ...)
            local dirs, files, n = orig_search(self, ...)
            local home = require("kinda/home_folder").get()
            -- newer KOReader keeps the folder in FileSearcher.search_path, older in self.path
            local on_class = FileSearcher.search_path ~= nil
            local base = FileSearcher.search_path or self.path
            if not (home and base and strip_slash(base) == home) then return dirs, files, n end
            local function set_base(p)
                if on_class then FileSearcher.search_path = p else self.path = p end
            end
            for __, root in ipairs(M.extra()) do
                set_base(root)
                local ok2, d2, f2, n2 = pcall(orig_search, self, ...)
                if ok2 then
                    for __, v in ipairs(d2 or {}) do dirs[#dirs + 1] = v end
                    for __, v in ipairs(f2 or {}) do files[#files + 1] = v end
                    n = (n or 0) + (n2 or 0)
                end
            end
            set_base(base)
            return dirs, files, n
        end
    end
end

return M
