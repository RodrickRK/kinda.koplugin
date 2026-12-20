-- Kinda "every book" Library on KOReader without a flat view of its own
-- (FileChooser.getPathList and show_flat_view came in 2026.07).
-- Inside the home folder the Library lists the books from Kinda's book index
-- instead of folders; at the home folder itself, the extra library folders'
-- books too (as KOReader's flat view plus library_folders.lua do on 2026.07).
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local M = {}

local function strip_slash(p) return (p and p ~= "/") and (p:gsub("/+$", "")) or p end
local function inside(path, root) return path == root or path:sub(1, #root + 1) == root .. "/" end

--- dirs (none) and files for the "every book" listing of path.
function M.list(chooser, path, collate)
    local HF = require("kinda/home_folder")
    local home = HF.get()
    path = strip_slash(path)
    local roots = { path }
    if path == home then
        for __, r in ipairs(require("kinda/library_folders").extra()) do roots[#roots + 1] = r end
    end
    local data_dir = strip_slash(require("datastorage"):getDataDir())
    local files = {}
    for __, b in ipairs(require("kinda/book_index").books()) do
        if #files >= HF.MAX_FILES then break end
        local f = b.file
        local dir, name = f:match("^(.*)/([^/]+)$")
        if name and not (data_dir and inside(dir, data_dir)) then
            for __, root in ipairs(roots) do
                if inside(dir, root) then
                    if chooser:show_file(name, f) then
                        local item = true
                        -- collate nil: only counting
                        if collate then item = chooser:getListItem(dir, name, f, lfs.attributes(f) or {}, collate) end
                        files[#files + 1] = item
                    end
                    break
                end
            end
        end
    end
    return {}, files
end

local installed = false
function M.install()
    if installed then return end
    local ok, FileChooser = pcall(require, "ui/widget/filechooser")
    if not (ok and FileChooser and FileChooser.getList) or FileChooser.getPathList then return end
    installed = true
    local Settings = require("kinda/settings")
    local HF = require("kinda/home_folder")
    local NotBooks = require("kinda/not_books")

    local orig_list = FileChooser.getList
    FileChooser.getList = function(self, path, collate)
        if Settings.get("library_flat") then
            FileChooser.show_flat_view = HF.flat_ok(path)
            if FileChooser.show_flat_view and NotBooks.is_library(self) then
                local ok2, dirs, files = pcall(M.list, self, path, collate)
                if ok2 then return dirs, files end
                logger.warn("Kinda flat view:", dirs)
                FileChooser.show_flat_view = false -- folders instead
            end
        end
        return orig_list(self, path, collate)
    end
end

return M
