-- One shared list of the books in every library folder (home + extra folders),
-- kept in memory. Home, search and Goodreads matching all read it, so the device
-- scans its folders once instead of once per feature.
--
-- The list stays valid while no scanned folder's modification date changes: a
-- book added, removed or renamed changes its folder's date, so a quick stat of
-- each folder (no listing) tells whether to scan again.
--
-- Search also keeps an index of each book's title, authors and file name, read
-- from KOReader's cover database in one query. It is rebuilt when the book list
-- changes or when KOReader has written new metadata to that database.
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local M = {}

local MAX_DEPTH = 8

local cache -- { roots_key, dirs = { path → mtime }, books = { {file, mtime} } }
local search_cache -- { books (the list it was built from), db_mark, entries }

-- ---------------------------------------------------------------- timing
local function now_ms()
    local ok, time = pcall(require, "ui/time")
    if ok and time and time.now and time.to_ms then return time.to_ms(time.now()) end
    return os.clock() * 1000
end

--- Runs fn and writes how long it took to KOReader's log ("Kinda timing: …").
function M.timed(label, fn, ...)
    local t = now_ms()
    local function done(...)
        logger.info(string.format("Kinda timing: %s %d ms", label, math.floor(now_ms() - t + 0.5)))
        return ...
    end
    return done(fn(...))
end

-- ---------------------------------------------------------------- book list
local function roots_key(roots) return table.concat(roots, "\n") end

local function scan(roots)
    local ok_dr, DocumentRegistry = pcall(require, "document/documentregistry")
    local dirs, books = {}, {}
    local function walk(dir, depth)
        local mtime = lfs.attributes(dir, "modification")
        if not mtime then return end
        dirs[dir] = mtime
        local ok, iter, state = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, state do
            if name:sub(1, 1) ~= "." then
                local path = dir .. "/" .. name
                local attr = lfs.attributes(path)
                if attr and attr.mode == "file" then
                    if not ok_dr or DocumentRegistry:hasProvider(path) then
                        books[#books + 1] = { file = path, mtime = attr.modification or 0 }
                    end
                elseif attr and attr.mode == "directory" and depth < MAX_DEPTH and not name:match("%.sdr$") then
                    walk(path, depth + 1)
                end
            end
        end
    end
    for __, root in ipairs(roots) do walk(root, 0) end
    return dirs, books
end

local function still_valid(roots)
    if not cache or cache.roots_key ~= roots_key(roots) then return false end
    for dir, mtime in pairs(cache.dirs) do
        if lfs.attributes(dir, "modification") ~= mtime then return false end
    end
    return true
end

--- Every book file in the library folders: { {file=, mtime=}, … } (not sorted).
--- Hidden helper files are still in it; callers filter as they need.
function M.books()
    local roots = require("kinda/library_folders").roots()
    if #roots == 0 then return {} end
    if not still_valid(roots) then
        local dirs, books = M.timed("library scan", scan, roots)
        cache = { roots_key = roots_key(roots), dirs = dirs, books = books }
        logger.info("Kinda: library scan found", #books, "books in", #roots, "folders")
    end
    return cache.books
end

--- Whether the next books() call needs no scan (for showing "Searching…" first).
function M.is_warm()
    local roots = require("kinda/library_folders").roots()
    return #roots == 0 or still_valid(roots)
end

--- Forget everything (library folders added or removed, books deleted, …).
function M.invalidate()
    cache, search_cache = nil, nil
end

-- ---------------------------------------------------------------- search index
local function bim()
    local ok, BIM = pcall(require, "bookinfomanager")
    if ok and BIM and BIM.openDbConnection then
        local ok2 = pcall(BIM.openDbConnection, BIM)
        if ok2 and BIM.db_conn then return BIM end
    end
end

-- a number that changes whenever KOReader writes new book info
local function db_mark()
    local B = bim()
    if not B then return 0 end
    local ok, v = pcall(function() return B.db_conn:rowexec("SELECT max(bcid) FROM bookinfo") end)
    return ok and tonumber(v) or 0
end

-- title and authors of every book KOReader has read, in one query
local function db_meta()
    local meta = {}
    local B = bim()
    if not B then return meta end
    local ok, res = pcall(function()
        return B.db_conn:exec("SELECT directory, filename, title, authors, ignore_meta FROM bookinfo WHERE in_progress=0")
    end)
    if not ok or not res or not res[1] then return meta end
    local dirs, names, titles, authors, ignore = res[1], res[2], res[3], res[4], res[5]
    for i = 1, #dirs do
        if ignore[i] ~= "Y" then
            meta[tostring(dirs[i]) .. tostring(names[i])] = {
                title = titles[i] ~= nil and tostring(titles[i]) or nil,
                authors = authors[i] ~= nil and tostring(authors[i]) or nil,
            }
        end
    end
    return meta
end

local function file_title(file)
    local title = (file:match("([^/]+)$") or file):gsub("%.[^%.]+$", "")
    title = title:gsub("%s+%-%-.*$", "")
    local t, a = title:match("^(.-)%s+%-%s+(.+)$")
    if t then return t, a end
    return title, nil
end

local function build_entries(books)
    local norm = require("kinda/goodreads/match").norm
    local ok_nb, NotBooks = pcall(require, "kinda/not_books")
    local meta = db_meta()
    local entries = {}
    for __, b in ipairs(books) do
        local name = b.file:match("([^/]+)$") or b.file
        if not (ok_nb and NotBooks.hidden(b.file, name)) then
            local m = meta[b.file]
            local title, authors = m and m.title, m and m.authors
            if not title or title == "" then
                local ft, fa = file_title(b.file)
                title, authors = ft, authors or fa
            end
            if authors then authors = authors:match("^([^\n]+)") end
            entries[#entries + 1] = {
                file = b.file,
                hay = norm(title .. " " .. (authors or "") .. " " .. name),
                key = norm(title),
            }
        end
    end
    return entries
end

--- The search index: { {file=, hay= (normalised words), key= (sort key)}, … }.
function M.search_entries()
    local books = M.books()
    local mark = db_mark()
    if not (search_cache and search_cache.books == books and search_cache.db_mark == mark) then
        search_cache = { books = books, db_mark = mark, entries = M.timed("search index", build_entries, books) }
    end
    return search_cache.entries
end

return M
