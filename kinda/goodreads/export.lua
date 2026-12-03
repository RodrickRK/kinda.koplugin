-- Settings → Goodreads → Export: writes your tablet ratings, reviews and
-- finished books to a CSV in Goodreads' own format, which you upload on
-- goodreads.com → My Books → Import and export → Import books.
-- Only books that changed since the last export (or import) are included,
-- so importing the file again never creates duplicates.
local Store = require("kinda/goodreads/store")
local Match = require("kinda/goodreads/match")

local M = {}

local HEADER = { "Book Id", "Title", "Author", "Author l-f", "Additional Authors", "ISBN", "ISBN13",
    "My Rating", "Average Rating", "Publisher", "Binding", "Number of Pages", "Year Published",
    "Original Publication Year", "Date Read", "Date Added", "Bookshelves", "Bookshelves with positions",
    "Exclusive Shelf", "My Review", "Spoiler", "Private Notes", "Read Count", "Owned Copies" }

--- What Goodreads cares about in a book's summary, as one comparable string.
function M.signature(summary)
    summary = summary or {}
    local status = summary.status
    if status ~= "complete" and status ~= "reading" then status = "" end
    return table.concat({ status, tostring(tonumber(summary.rating) or ""), summary.note or "" }, "|")
end

local function summary_of(file)
    local DocSettings = require("docsettings")
    if not DocSettings:hasSidecarFile(file) then return nil end
    local s
    pcall(function() s = DocSettings:open(file):readSetting("summary") end)
    return s
end

--- Remember these books as already known to Goodreads (after an import or an export).
function M.mark_sent(files)
    local sent = Store.get("sent") or {}
    for __, file in ipairs(files) do sent[file] = M.signature(summary_of(file)) end
    local s = Store.settings()
    s:saveSetting("sent", sent)
    s:flush()
end

--- Books whose rating, review or finished/reading status changed since Goodreads last heard of them.
function M.changes()
    local sent = Store.get("sent") or {}
    local out = {}
    for __, file in ipairs(Match.library_files()) do
        local s = summary_of(file)
        if s then
            local rated = tonumber(s.rating) and tonumber(s.rating) > 0
            local relevant = s.status == "complete" or s.status == "reading" or rated or (s.note and s.note ~= "")
            local sig = M.signature(s)
            if relevant and sent[file] ~= sig then out[#out + 1] = { file = file, summary = s } end
        end
    end
    return out
end

local function field(v)
    v = tostring(v or "")
    if v:find('[",\r\n]') then v = '"' .. v:gsub('"', '""') .. '"' end
    return v
end

local function isbn_of(file, gr)
    if gr and (gr.isbn13 or gr.isbn) then return gr.isbn, gr.isbn13 end
    local meta = require("kinda/goodreads").meta(file)
    local i10, i13
    for d in pairs(Match.isbns(meta.identifiers)) do
        if #d == 13 then i13 = i13 or d else i10 = i10 or d end
    end
    return i10, i13
end

--- Write the CSV. Returns the path and how many books, or nil and an error.
function M.write()
    local changes = M.changes()
    if #changes == 0 then return nil, "nothing new" end
    local lines = { table.concat(HEADER, ",") }
    local files = {}
    for __, c in ipairs(changes) do
        local s, file = c.summary, c.file
        local gr = Store.for_file(file)
        local meta = gr and { title = gr.title, authors = gr.author } or require("kinda/goodreads").meta(file)
        local i10, i13 = isbn_of(file, gr)
        local title = meta.title or ""
        local as_isbn = Match.isbns(title)
        if next(as_isbn) then -- the book's "title" is really its ISBN: send it as the ISBN
            for d in pairs(as_isbn) do
                if #d == 13 then i13 = i13 or d else i10 = i10 or d end
            end
            title = ""
        end
        local rated = tonumber(s.rating) and tonumber(s.rating) > 0
        local shelf = s.status == "reading" and "currently-reading"
            or ((s.status == "complete" or rated) and "read") or "read"
        local date_read = ""
        if shelf == "read" and s.status == "complete" and s.modified then date_read = s.modified:gsub("-", "/") end
        local author = (meta.authors or ""):match("^([^\n]+)") or ""
        local author_lf = ""
        local last, first = author:match("^%s*([^,]+),%s*([^,]+)%s*$") -- "Clear, Stephen"
        if last then author, author_lf = first .. " " .. last, last .. ", " .. first
        elseif author ~= "" then
            local f, l = author:match("^(.-)%s+(%S+)$")
            if f then author_lf = l .. ", " .. f end
        end
        if author == "Unknown" then author, author_lf = "", "" end
        local row = {
            gr and gr.id or "", title, author, author_lf, "",
            i10 and ('="' .. i10 .. '"') or "", i13 and ('="' .. i13 .. '"') or "",
            rated and tostring(math.floor(tonumber(s.rating))) or "0", gr and gr.avg_rating or "",
            "", "", "", "", "",
            date_read, "", shelf, "", shelf,
            (s.note or ""):gsub("\n", "<br/>"), "", "", shelf == "read" and "1" or "0", "0",
        }
        for i, v in ipairs(row) do row[i] = field(v) end
        lines[#lines + 1] = table.concat(row, ",")
        files[#files + 1] = file
    end
    local dir = G_reader_settings:readSetting("home_dir") or require("device").home_dir or "."
    local path = dir .. "/goodreads_import_from_kinda_" .. os.date("%Y-%m-%d") .. ".csv"
    local f, err = io.open(path, "wb")
    if not f then return nil, err end
    f:write(table.concat(lines, "\n"), "\n")
    f:close()
    M.mark_sent(files)
    local st = Store.settings()
    st:saveSetting("exported", os.time())
    st:saveSetting("export_file", path)
    st:flush()
    return path, #files
end

return M
