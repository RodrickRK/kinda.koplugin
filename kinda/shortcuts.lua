-- Kinda folder shortcuts: KOReader's folder shortcuts in a Kindle-style list.
-- Tap a shortcut to show that folder in the Library; hold for Rename, Remove,
-- Paste here, and Move/Copy the selected books here; + adds a shortcut.
-- The shortcuts are KOReader's own (folder_shortcuts in its settings).
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local lfs = require("libs/libkoreader-lfs")

local M = {}

local function fm() return require("apps/filemanager/filemanager").instance end

local function module()
    local f = fm()
    return f and f.folder_shortcuts
end

local function saved(fs)
    G_reader_settings:flush()
    pcall(fs.refreshFileManager, fs)
end

local function rows()
    local fs = module()
    if not fs then return {} end
    local Shortcuts = fs -- provider_props is a class field, reachable from the instance
    local list = {}
    for folder, sc in pairs(fs.folder_shortcuts or {}) do
        if sc.text then
            list[#list + 1] = { title = sc.text, subtitle = folder, folder = folder }
        end
        for provider in pairs(sc.providers or {}) do
            local props = Shortcuts.provider_props and Shortcuts.provider_props[provider]
            if props then
                list[#list + 1] = { title = props.name, subtitle = folder, folder = folder,
                    provider = provider, system = true }
            end
        end
    end
    table.sort(list, function(a, b)
        if (a.system and true or false) ~= (b.system and true or false) then return a.system and true or false end
        return a.title:lower() < b.title:lower()
    end)
    for __, r in ipairs(list) do
        if lfs.attributes(r.folder, "mode") ~= "directory" then r.right = _("missing") end
        r.on_tap = function(row, p)
            if lfs.attributes(row.folder, "mode") ~= "directory" then return end
            local f = fm()
            if f and f.file_chooser then
                p:close()
                f.file_chooser:changeToPath(row.folder)
            end
        end
        r.on_hold = function(row, p) M.menu(row, p) end
    end
    return list
end

-- KOReader before 2025 has no _addShortcut/_delShortcut: edit the table directly
local function add_shortcut(fs, folder, name)
    if fs._addShortcut then return fs:_addShortcut(folder, nil, name) end
    fs.folder_shortcuts[folder] = { text = name, time = os.time() }
end

local function del_shortcut(fs, folder, provider)
    if fs._delShortcut then return fs:_delShortcut(folder, provider) end
    if fs.removeShortcut then return fs:removeShortcut(folder) end
    fs.folder_shortcuts[folder] = nil
end

-- Copy/move the selected books into `folder`. The folder argument only exists
-- since KOReader 2025; before, the dialog pastes into the Library's current folder.
local function copy_move_here(f, folder)
    local info = debug.getinfo(f.showCopyMoveSelectedFilesDialog, "u")
    if not (info and info.nparams and info.nparams >= 3) and f.file_chooser then
        f.file_chooser:changeToPath(folder)
    end
    f:showCopyMoveSelectedFilesDialog(function() end, folder)
end

local function add(folder, page)
    local fs = module()
    if not fs then return end
    folder = folder:gsub("/$", "")
    local existing = fs.folder_shortcuts[folder]
    if existing and existing.text then
        UIManager:show(require("ui/widget/infomessage"):new{ text = _("That folder already has a shortcut."), timeout = 2 })
        return
    end
    require("kinda/list_page").ask(_("Shortcut name"), folder:match("([^/]+)$") or folder, _("Add"), function(name)
        add_shortcut(fs, folder, name)
        saved(fs)
        if page then page:refresh() end
    end, folder)
end

function M.menu(row, page)
    local f = fm()
    local fs = module()
    if not (f and fs) then return end
    local n = 0
    for __ in pairs(f.selected_files or {}) do n = n + 1 end
    require("kinda/popup").show({
        { text = _("Open"), run = function() row.on_tap(row, page) end },
        { text = _("Rename…"), show = not row.system, run = function()
            require("kinda/list_page").ask(_("Rename shortcut"), row.title, _("Rename"), function(name)
                local sc = fs.folder_shortcuts[row.folder]
                if sc then sc.text = name end
                saved(fs)
                page:refresh()
            end, row.folder)
        end },
        { text = _("Remove shortcut"), run = function()
            del_shortcut(fs, row.folder, row.provider)
            saved(fs)
            page:refresh()
        end },
        { text = _("Paste here"), show = f.clipboard ~= nil, more = true, run = function()
            page:close()
            f:pasteFileFromClipboard(row.folder)
        end },
        { text = _("Move selected books here"), show = n > 0, more = f.clipboard == nil, run = function()
            page:close()
            f.cutfile = true
            copy_move_here(f, row.folder)
        end },
        { text = _("Copy selected books here"), show = n > 0, run = function()
            page:close()
            f.cutfile = false
            copy_move_here(f, row.folder)
        end },
    }, { title = row.title })
end

function M.show()
    if not module() then return nil end
    return require("kinda/list_page").show{
        title = _("Folder shortcuts"),
        empty = _("No shortcuts yet. Tap + to add the folder you're in, or pick another one."),
        rows = rows,
        on_add = function(page)
            local f = fm()
            local here = f and f.file_chooser and f.file_chooser.path
            require("kinda/popup").show({
                { text = _("Add the folder you're in"), show = here ~= nil, run = function() add(here, page) end },
                { text = _("Choose a folder…"), run = function()
                    local PathChooser = require("ui/widget/pathchooser")
                    UIManager:show(PathChooser:new{
                        select_directory = true,
                        select_file = false,
                        show_files = false,
                        path = here or G_reader_settings:readSetting("home_dir") or "/",
                        onConfirm = function(path) add(path, page) end,
                    })
                end },
            }, { title = _("Add a shortcut") })
        end,
    }
end

return M
