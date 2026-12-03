-- Kinda reading history: the books you've opened, newest first, in Kinda's
-- book list. Holding a book adds "Remove from history" to the book menu.
-- It's KOReader's own history, so KOReader's History screen shows the same.
local _ = require("gettext")
local lfs = require("libs/libkoreader-lfs")

local M = {}

local function files()
    local RH = require("readhistory")
    local list = {}
    for __, item in ipairs(RH.hist or {}) do
        if item.file and not item.dim and lfs.attributes(item.file, "mode") == "file" then
            list[#list + 1] = item.file
        end
    end
    return list
end

local function open_book(file)
    local FileManager = require("apps/filemanager/filemanager")
    pcall(function() require("kinda/home").close() end)
    require("apps/filemanager/filemanagerutil").openFile(FileManager.instance, file)
end

function M.show()
    return require("kinda/book_list").show{
        title = _("Reading history"),
        files = files(),
        empty = _("Books you open will show up here."),
        on_open = open_book,
        on_hold = function(file, l)
            require("kinda/book_menu").show(file, {
                on_open = function(f) l:close(); open_book(f) end,
                extra = { { text = _("Remove from history"), run = function()
                    local RH = require("readhistory")
                    local i = RH:getIndexByFile(file)
                    if i then RH:removeItem(RH.hist[i], i) end
                    l:set_files(files())
                end } },
                on_change = function() l:set_files(files()) end,
            })
        end,
    }
end

return M
