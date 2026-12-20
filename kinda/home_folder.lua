-- Kinda home folder: where your books are.
--
-- Home and the Library (which lists every book, folders included) both work
-- from KOReader's home folder. Without one, the Library could start from a
-- huge folder (or the whole device) and dig through every subfolder, which is
-- slow and on low-memory e-readers can crash KOReader. So:
--   * on first run, if no home folder is set, Kinda asks for one;
--   * the "every book" Library only looks inside the home folder, a few levels
--     deep, skips KOReader's own data folder and stops at a sane number of books.
local _ = require("gettext")
local T = require("ffi/util").template
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local UIManager = require("ui/uimanager")

local M = {}

M.MAX_DEPTH = 6     -- folders inside the home folder
M.MAX_FILES = 5000  -- books listed at most

local function is_dir(p) return p and lfs.attributes(p, "mode") == "directory" end

local function strip_slash(p) return (p and p ~= "/") and (p:gsub("/+$", "")) or p end

function M.get()
    local h = G_reader_settings:readSetting("home_dir")
    if is_dir(h) then return strip_slash(h) end
end

--- May the Library list every book below this folder?
function M.flat_ok(path)
    local home = M.get()
    if not (home and path) or home == "/" then return false end
    path = strip_slash(path)
    return path == home or path:sub(1, #home + 1) == home .. "/"
end

-- ---------------------------------------------------------------- safe flat view
local installed = false
function M.install()
    if installed then return end
    local ok, FileChooser = pcall(require, "ui/widget/filechooser")
    if not (ok and FileChooser and FileChooser.getList) then return end
    installed = true
    if not FileChooser.getPathList then
        -- KOReader before 2026.07: no flat view of its own, Kinda's stands in
        return require("kinda/flat_view").install()
    end
    local Settings = require("kinda/settings")
    local data_dir = strip_slash(require("datastorage"):getDataDir())

    -- every listing: "every book" only inside the home folder, folders elsewhere
    local orig_list = FileChooser.getList
    FileChooser.getList = function(self, path, collate)
        if Settings.get("library_flat") then
            FileChooser.show_flat_view = M.flat_ok(path)
        end
        return orig_list(self, path, collate)
    end

    -- the "every book" walk: not too deep, not KOReader's own folder, not endless
    local orig_walk = FileChooser.getPathList
    local depth = 0
    FileChooser.getPathList = function(self, path, collate, dirs, files)
        if not (FileChooser.show_flat_view and require("kinda/not_books").is_library(self)) then
            return orig_walk(self, path, collate, dirs, files)
        end
        if depth > M.MAX_DEPTH or #files >= M.MAX_FILES or strip_slash(path) == data_dir then
            return true
        end
        depth = depth + 1
        local ok2, res = pcall(orig_walk, self, path, collate, dirs, files)
        depth = depth - 1
        if not ok2 then
            logger.warn("Kinda library:", res)
            return true
        end
        return res
    end
end

-- ---------------------------------------------------------------- Library look
--- Once: the Library as a cover grid (KOReader's own default on a fresh install
--- is a detailed list, which looks like a folder browser) and the home folder
--- locked, so there's no "../" row above your books. Both stay changeable in
--- KOReader's menus, and this never runs again after the first time.
function M.apply_library_defaults(ui)
    if G_reader_settings:readSetting("kinda_library_defaults_done") then return end
    local cb = ui and ui.coverbrowser
    if not (cb and cb.setDisplayMode) then return end -- cover browser not loaded: try next start
    G_reader_settings:saveSetting("kinda_library_defaults_done", true)
    if G_reader_settings:readSetting("lock_home_folder") == nil then
        G_reader_settings:makeTrue("lock_home_folder")
    end
    G_reader_settings:flush()
    local ok, err = pcall(cb.setDisplayMode, cb, "mosaic_image")
    if not ok then logger.warn("Kinda: couldn't switch the Library to covers:", err) end
end

-- ---------------------------------------------------------------- asking for it
-- a likely books folder on this device
function M.suggestion()
    local Device = require("device")
    local base = strip_slash(Device.home_dir)
    local tries = {}
    if base then
        for _, sub in ipairs({ "Books", "books", "documents", "Documents", "Download" }) do
            tries[#tries + 1] = base .. "/" .. sub
        end
        tries[#tries + 1] = base
    end
    for _, p in ipairs(tries) do
        if is_dir(p) and p ~= "/" then return p end
    end
end

function M.set(path)
    path = strip_slash(path)
    G_reader_settings:saveSetting("home_dir", path)
    G_reader_settings:flush()
    local FileManager = require("apps/filemanager/filemanager")
    local fm = FileManager.instance
    if fm and fm.file_chooser then pcall(fm.file_chooser.changeToPath, fm.file_chooser, path) end
    pcall(function() require("kinda/home").refresh() end)
    UIManager:show(require("ui/widget/infomessage"):new{
        text = T(_("Home folder set to\n%1\n\nChange it any time: Settings → Home and Library → Library folders."), path),
        timeout = 4,
    })
end

--- on_done (optional) runs after a folder is chosen.
function M.choose(start, on_done)
    local Device = require("device")
    local root = strip_slash(Device.home_dir)
    local picked = require("kinda/folder_picker").pick{
        start = (is_dir(root) and root ~= "/") and root or "/",
        title = _("Choose your home folder"),
        use_text = _("Use “%1” as home"),
        on_pick = function(path)
            if path == "/" then return false, _("Please pick the folder your books are in, not the top of the device.") end
            M.set(path)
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
        path = start or M.suggestion() or "/",
        onConfirm = function(path)
            if path == "/" then
                UIManager:show(require("ui/widget/infomessage"):new{
                    text = _("Please pick the folder your books are in, not the top of the device."), timeout = 4 })
                UIManager:nextTick(function() M.choose(start) end)
                return
            end
            M.set(path)
        end,
    })
end

--- First run: no home folder yet → ask where the books are (once; "Not now" is remembered).
function M.maybe_ask()
    if M.get() or G_reader_settings:readSetting("kinda_home_asked") then return end
    G_reader_settings:saveSetting("kinda_home_asked", true)
    local sug = M.suggestion()
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    local buttons = {}
    if sug then
        buttons[#buttons + 1] = { { text = T(_("Use %1"), sug), callback = function()
            UIManager:close(dialog); M.set(sug)
        end } }
    end
    buttons[#buttons + 1] = { { text = _("Choose a folder…"), callback = function()
        UIManager:close(dialog); M.choose(sug)
    end } }
    buttons[#buttons + 1] = { { text = _("Not now"), callback = function() UIManager:close(dialog) end } }
    dialog = ButtonDialog:new{
        title = _("Where are your books?\n\nHome and the Library show every book in this folder and the folders inside it."),
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(dialog)
end

return M
