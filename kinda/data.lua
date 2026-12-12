-- Book lists, status and metadata shared by Kinda's Home, navbar and header.
local lfs = require("libs/libkoreader-lfs")

local M = {}

local function exists(path)
    return type(path) == "string" and lfs.attributes(path, "mode") == "file"
end
M.exists = exists

-- launcher scripts, JAILBROKEN.txt, Kindle dictionaries (see kinda/not_books.lua)
local function not_a_book(path)
    local ok, NotBooks = pcall(require, "kinda/not_books")
    return ok and NotBooks.hidden(path) or false
end

--- The book you're reading now (last opened), or nil.
function M.current_book()
    local file = G_reader_settings:readSetting("lastfile")
    if exists(file) and not not_a_book(file) then return file end
    local ok, ReadHistory = pcall(require, "readhistory")
    if ok and ReadHistory and ReadHistory.hist then
        for _, e in ipairs(ReadHistory.hist) do
            if exists(e.file) and not not_a_book(e.file) then return e.file end
        end
    end
end

--- Most recently opened books, newest first.
function M.recent_files(limit)
    local out, seen = {}, {}
    local ok, ReadHistory = pcall(require, "readhistory")
    if ok and ReadHistory and ReadHistory.hist then
        for _, e in ipairs(ReadHistory.hist) do
            if exists(e.file) and not seen[e.file] and not not_a_book(e.file) then
                seen[e.file] = true
                out[#out + 1] = e.file
                if limit and #out >= limit then break end
            end
        end
    end
    return out
end

--- All books under the home folder (2 levels deep), newest file first.
function M.library_files()
    local home = G_reader_settings:readSetting("home_dir")
    if not home or lfs.attributes(home, "mode") ~= "directory" then return {} end
    local ok_dr, DocumentRegistry = pcall(require, "document/documentregistry")
    local ok_nb, NotBooks = pcall(require, "kinda/not_books")
    local files = {}
    local function scan(dir, depth)
        local ok, iter, state = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, state do
            if name:sub(1, 1) ~= "." then
                local path = dir .. "/" .. name
                local attr = lfs.attributes(path)
                if attr and attr.mode == "file" then
                    if (not ok_dr or DocumentRegistry:hasProvider(path))
                            and not (ok_nb and NotBooks.hidden(path, name)) then
                        files[#files + 1] = { file = path, mtime = attr.modification or 0 }
                    end
                elseif attr and attr.mode == "directory" and depth < 2 and not name:match("%.sdr$") then
                    scan(path, depth + 1)
                end
            end
        end
    end
    scan(home, 0)
    table.sort(files, function(a, b) return a.mtime > b.mtime end)
    return files
end

--- percent_finished (0..1 or nil) and status ("reading", "complete", ...) for a book.
function M.book_state(file)
    local ok, DocSettings = pcall(require, "docsettings")
    if not ok or not DocSettings:hasSidecarFile(file) then return nil, nil end
    local pct, status
    pcall(function()
        local ds = DocSettings:open(file)
        pct = ds:readSetting("percent_finished")
        local summary = ds:readSetting("summary")
        status = summary and summary.status
    end)
    return pct, status
end

--- Books in KOReader's "To Be Read" collection (or Favorites), in their saved order.
function M.reading_list()
    local out = {}
    local ok, RC = pcall(require, "readcollection")
    if not ok or not RC or type(RC.coll) ~= "table" then return out end
    local coll = RC.coll["To Be Read"] or RC.coll[RC.default_collection_name or "favorites"]
    if type(coll) ~= "table" then return out end
    local items = {}
    for file, item in pairs(coll) do
        if exists(file) then
            items[#items + 1] = { file = file, order = type(item) == "table" and item.order or 0 }
        end
    end
    table.sort(items, function(a, b) return (a.order or 0) < (b.order or 0) end)
    for _, it in ipairs(items) do out[#out + 1] = it.file end
    return out
end

--- Title, authors and optional cover blitbuffer for a book.
--- When want_cover is true (default), caller owns the returned cover Blitbuffer and should free it.
function M.info(file, want_cover)
    if want_cover == nil then want_cover = true end
    local title, authors, cover
    local ok, BIM = pcall(require, "bookinfomanager")
    local bi = ok and BIM and BIM.getBookInfo and BIM:getBookInfo(file, want_cover) or nil
    if bi and not bi.ignore_meta then
        title, authors = bi.title, bi.authors
    end
    if not title or title == "" then
        title = (file:match("([^/]+)$") or file):gsub("%.[^%.]+$", "")
        title = title:gsub("%s+%-%-.*$", "")
        local t, a = title:match("^(.-)%s+%-%s+(.+)$")
        if t then title, authors = t, authors or a end
    end
    if authors then authors = authors:match("^([^\n]+)") end
    if want_cover and bi and bi.has_cover and bi.cover_bb and not bi.ignore_cover then
        cover = bi.cover_bb
    elseif bi and bi.cover_bb and bi.cover_bb.free then
        pcall(bi.cover_bb.free, bi.cover_bb)
    end
    return { file = file, title = title, authors = authors, cover = cover }
end

return M
