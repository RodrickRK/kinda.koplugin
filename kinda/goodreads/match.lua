-- Pair Goodreads books with book files on the tablet:
--   1. same ISBN (from the book's own metadata)
--   2. same title and author, ignoring case, punctuation, accents, subtitles
--      and Goodreads' "(Series, #1)" suffix
local lfs = require("libs/libkoreader-lfs")

local M = {}

-- every book file under the home folder (any depth)
function M.library_files()
    local home = G_reader_settings:readSetting("home_dir")
    if not home or lfs.attributes(home, "mode") ~= "directory" then return {} end
    local ok_dr, DocumentRegistry = pcall(require, "document/documentregistry")
    local files = {}
    local function scan(dir, depth)
        local ok, iter, state = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, state do
            if name:sub(1, 1) ~= "." then
                local p = dir .. "/" .. name
                local mode = lfs.attributes(p, "mode")
                if mode == "file" then
                    if not ok_dr or DocumentRegistry:hasProvider(p) then files[#files + 1] = p end
                elseif mode == "directory" and depth < 8 and not name:match("%.sdr$") then
                    scan(p, depth + 1)
                end
            end
        end
    end
    scan(home, 0)
    return files
end

-- fold common accented letters to plain ones, so "Brontë" matches "Bronte"
local FOLD = {
    ["à"]="a",["á"]="a",["â"]="a",["ã"]="a",["ä"]="a",["å"]="a",["ç"]="c",["è"]="e",["é"]="e",["ê"]="e",["ë"]="e",
    ["ì"]="i",["í"]="i",["î"]="i",["ï"]="i",["ñ"]="n",["ò"]="o",["ó"]="o",["ô"]="o",["õ"]="o",["ö"]="o",["ø"]="o",
    ["ù"]="u",["ú"]="u",["û"]="u",["ü"]="u",["ý"]="y",["ÿ"]="y",["æ"]="ae",["œ"]="oe",["ß"]="ss",
    ["À"]="a",["Á"]="a",["Â"]="a",["Ã"]="a",["Ä"]="a",["Å"]="a",["Ç"]="c",["È"]="e",["É"]="e",["Ê"]="e",["Ë"]="e",
    ["Ì"]="i",["Í"]="i",["Î"]="i",["Ï"]="i",["Ñ"]="n",["Ò"]="o",["Ó"]="o",["Ô"]="o",["Õ"]="o",["Ö"]="o",["Ø"]="o",
    ["Ù"]="u",["Ú"]="u",["Û"]="u",["Ü"]="u",["Ý"]="y",["Æ"]="ae",["Œ"]="oe",
    ["ā"]="a",["ă"]="a",["ą"]="a",["ć"]="c",["č"]="c",["ď"]="d",["ē"]="e",["ę"]="e",["ě"]="e",["ğ"]="g",["ī"]="i",
    ["ı"]="i",["ł"]="l",["ń"]="n",["ň"]="n",["ō"]="o",["ő"]="o",["ř"]="r",["ś"]="s",["ş"]="s",["š"]="s",["ť"]="t",
    ["ū"]="u",["ů"]="u",["ű"]="u",["ź"]="z",["ż"]="z",["ž"]="z",
    ["Č"]="c",["Ł"]="l",["Ř"]="r",["Š"]="s",["Ž"]="z",["Ś"]="s",["Ż"]="z",
}

local function norm(s)
    s = (s or ""):lower()
    s = s:gsub("[\195-\197][\128-\191]", function(ch) return FOLD[ch] or ch end)
    s = s:gsub("\226\128[\152\153\156\157]", ""):gsub("&", " and ") -- curly quotes
    s = s:gsub("[^%w%s]", " "):gsub("%s+", " ")
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- A title's matching key: no "(Series, #1)", no subtitle, no leading "the/a/an".
function M.title_key(title)
    local t = (title or ""):gsub("%b()", ""):gsub("%b[]", "")
    t = t:match("^([^:]+)") or t
    t = norm(t):gsub("^the ", ""):gsub("^an? ", "")
    return t
end

-- surnames in an author string ("Jane Austen", "Austen, Jane", several on separate lines)
local function surnames(authors)
    local out = {}
    for a in (authors or ""):gmatch("[^\n;&]+") do
        local last = a:match("^%s*([^,]+),") -- "Austen, Jane"
        if not last then last = a:match("(%S+)%s*$") end -- "Jane Austen"
        last = last and norm(last)
        if last and last ~= "" then out[last] = true end
    end
    return out
end

local function authors_agree(gr_author, tablet_authors)
    if not tablet_authors or tablet_authors == "" then return true end -- nothing to contradict
    local mine = surnames(tablet_authors)
    for s in pairs(surnames(gr_author)) do
        if mine[s] then return true end
    end
    return false
end

-- ISBNs of a book file, as a set of plain digit strings (10 and 13 digits)
local function isbn_set(identifiers)
    local set = {}
    for v in (identifiers or ""):gmatch("[^\n]+") do
        -- "urn:isbn:978-0-14-143951-8", "isbn:0141439513", "9780141439518"; never a uuid or other id
        local d = v:lower():gsub("^%s*urn:isbn:", ""):gsub("^%s*isbn:?", ""):gsub("[%s%-]", ""):upper()
        if d:match("^97[89]%d%d%d%d%d%d%d%d%d%d$") or d:match("^%d%d%d%d%d%d%d%d%d[%dX]$") then set[d] = true end
    end
    return set
end

M.isbns = isbn_set

-- ISBN-10 -> ISBN-13 (978 prefix), so either form matches
local function isbn13(d)
    if not d or #d ~= 10 then return d end
    local core = "978" .. d:sub(1, 9)
    local sum = 0
    for i = 1, 12 do sum = sum + tonumber(core:sub(i, i)) * ((i % 2 == 0) and 3 or 1) end
    return core .. tostring((10 - sum % 10) % 10)
end

--- ISBNs written inside an EPUB (its OPF package file), one per line, or nil.
function M.epub_identifiers(file)
    if not file:lower():match("%.epub$") then return nil end
    local ok, Archiver = pcall(require, "ffi/archiver")
    if not ok or not Archiver.Reader then return nil end
    local r = Archiver.Reader:new()
    if not r:open(file) then return nil end
    local opf
    pcall(function()
        for e in r:iterate() do
            if e.mode == "file" and e.path:lower():match("%.opf$") then
                opf = r:extractToMemory(e.path)
                break
            end
        end
    end)
    r:close()
    if not opf then return nil end
    local ids = {}
    for v in opf:gmatch("<dc:identifier[^>]*>%s*(.-)%s*</dc:identifier>") do ids[#ids + 1] = v end
    return #ids > 0 and table.concat(ids, "\n") or nil
end

--- Match Goodreads books to files. meta(file) -> { title, authors, identifiers }.
--- Returns by_file { [file] = id } and sets book.file on matched books.
function M.run(books, files, meta)
    local by_isbn, by_title = {}, {}
    for __, file in ipairs(files) do
        local m = meta(file) or {}
        for d in pairs(isbn_set(m.identifiers)) do
            by_isbn[isbn13(d)] = by_isbn[isbn13(d)] or file
        end
        local key = M.title_key(m.title)
        if key ~= "" then
            by_title[key] = by_title[key] or {}
            table.insert(by_title[key], { file = file, authors = m.authors })
        end
    end
    local by_file = {}
    for __, b in ipairs(books) do
        local file
        for __, d in ipairs({ b.isbn13, b.isbn }) do
            if not file and d then file = by_isbn[isbn13(d)] end
        end
        if not file then
            local cands = by_title[M.title_key(b.title)]
            for __, c in ipairs(cands or {}) do
                if authors_agree(b.author .. "\n" .. (b.additional or ""):gsub(",", "\n"), c.authors) then
                    file = c.file
                    break
                end
            end
        end
        if file and not by_file[file] then
            b.file = file
            by_file[file] = b.id
        end
    end
    return by_file
end

return M
