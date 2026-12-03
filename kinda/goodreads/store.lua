-- What Kinda knows from your last Goodreads import, saved in
-- koreader/settings/kinda_goodreads.lua:
--   books     = { [goodreads id] = { title, author, isbn, isbn13, my_rating, avg_rating,
--                                    shelf, shelves, review, date_read, file } }
--   by_file   = { [book path] = goodreads id }
--   imported  = time of the last import, source = the file it came from
local M = {}

local cache

local function path()
    return require("datastorage"):getSettingsDir() .. "/kinda_goodreads.lua"
end

function M.settings()
    if not cache then cache = require("luasettings"):open(path()) end
    return cache
end

function M.get(key) return M.settings():readSetting(key) end

--- Replace everything with a new import.
function M.save_import(books, by_file, source)
    local s = M.settings()
    s:saveSetting("books", books)
    s:saveSetting("by_file", by_file)
    s:saveSetting("source", source)
    s:saveSetting("imported", os.time())
    s:flush()
end

--- The Goodreads entry for a book file, or nil.
function M.for_file(file)
    if not file then return nil end
    local by_file = M.get("by_file")
    if not by_file then return nil end
    local id = by_file[file]
    if not id then
        local real = require("ffi/util").realpath(file)
        id = real and by_file[real]
    end
    local books = id and M.get("books")
    return books and books[id] or nil
end

--- Goodreads books that matched no file on this tablet.
function M.unmatched()
    local out = {}
    for __, b in pairs(M.get("books") or {}) do
        if not b.file then out[#out + 1] = b end
    end
    table.sort(out, function(a, b) return (a.title or ""):lower() < (b.title or ""):lower() end)
    return out
end

return M
