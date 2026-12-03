-- Kinda select mode: when you're selecting books in the Library, ⋮ (or holding
-- a book) opens this menu instead of KOReader's button grid.
--   3 selected
--   Select all · Deselect all
--   Add to Up next · Mark as finished · Mark as reading · Add to collection…
--   Move to… · Copy to… · Delete…
--   Done · More options… (KOReader's own select menu)
-- Every row runs KOReader's own file browser action on the selected books.
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template

local M = {}

local function count(fm)
    local n = 0
    for __ in pairs(fm.selected_files or {}) do n = n + 1 end
    return n
end

-- finish: leave select mode and show the changes
local function done(fm)
    if fm.selected_files then fm:onToggleSelectMode(true) end
    pcall(function() require("kinda/home").refresh() end)
end

function M.show(fm, anchor_y)
    if not (fm and fm.selected_files) then return false end
    local n = count(fm)
    local some = n > 0
    local BookMenu = require("kinda/book_menu")
    local items = {
        { text = _("Select all"), run = function() fm.file_chooser:selectAllFilesInFolder(true) end },
        { text = _("Deselect all"), dim = not some, run = function()
            for f in pairs(fm.selected_files) do fm.selected_files[f] = nil end
            fm.file_chooser:selectAllFilesInFolder(false)
        end },
        { text = _("Add to Up next"), dim = not some, more = true, run = function()
            BookMenu.add_up_next(fm.selected_files)
            done(fm)
        end },
        { text = _("Mark as finished"), dim = not some, run = function()
            for f in pairs(fm.selected_files) do BookMenu.set_status(f, "complete") end
            done(fm)
        end },
        { text = _("Mark as reading"), dim = not some, run = function()
            for f in pairs(fm.selected_files) do BookMenu.set_status(f, "reading") end
            done(fm)
        end },
        { text = _("Add to collection…"), dim = not some, run = function()
            local files = {}
            for f in pairs(fm.selected_files) do files[f] = true end
            local page = require("kinda/collections").pick(files, function(changed)
                if changed then done(fm) end
            end)
            if not page and fm.collections then -- fall back to KOReader's picker
                fm.collections:genAddToCollectionButton(fm.selected_files, nil, function() done(fm) end).callback()
            end
        end },
        { text = _("Move to…"), dim = not some, more = true, run = function()
            fm.cutfile = true
            fm:showCopyMoveSelectedFilesDialog(function() end)
        end },
        { text = _("Copy to…"), dim = not some, run = function()
            fm.cutfile = false
            fm:showCopyMoveSelectedFilesDialog(function() end)
        end },
        { text = _("Delete…"), dim = not some, run = function()
            UIManager:show(require("ui/widget/confirmbox"):new{
                text = T(N_("Delete this book?", "Delete these %1 books?", n), n)
                    .. "\n\n" .. _("Deleted books can't be recovered."),
                ok_text = _("Delete"),
                ok_callback = function()
                    fm:deleteSelectedFiles()
                    pcall(function() require("kinda/home").refresh() end)
                end,
            })
        end },
        { text = _("Done"), more = true, run = function() fm:onToggleSelectMode() end },
        { text = _("More options…"), run = function() fm:onShowPlusMenu() end },
    }
    local title = some and T(N_("1 book selected", "%1 books selected", n), n) or _("No books selected")
    return require("kinda/popup").show(items, { title = title })
end

return M
