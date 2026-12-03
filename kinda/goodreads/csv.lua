-- Reads Goodreads' library export (goodreads_library_export.csv).
-- Standard CSV: commas, double quotes around fields that need them, "" for a
-- quote inside a field, and line breaks allowed inside quoted fields (reviews).
-- Goodreads writes ISBNs as ="0451526538" so spreadsheets keep the zeros.
local M = {}

--- Split CSV text into rows of fields.
function M.parse(text)
    local rows, row, field = {}, {}, {}
    local i, n = 1, #text
    local quoted = false
    if text:sub(1, 3) == "\239\187\191" then i = 4 end -- UTF-8 byte order mark
    while i <= n do
        local c = text:sub(i, i)
        if quoted then
            if c == '"' then
                if text:sub(i + 1, i + 1) == '"' then
                    field[#field + 1] = '"'; i = i + 1
                else
                    quoted = false
                end
            else
                -- copy a run of ordinary characters at once
                local j = text:find('"', i, true) or (n + 1)
                field[#field + 1] = text:sub(i, j - 1)
                i = j - 1
            end
        elseif c == '"' then
            quoted = true
        elseif c == "," then
            row[#row + 1] = table.concat(field); field = {}
        elseif c == "\n" or c == "\r" then
            row[#row + 1] = table.concat(field); field = {}
            if not (#row == 1 and row[1] == "") then rows[#rows + 1] = row end
            row = {}
            if c == "\r" and text:sub(i + 1, i + 1) == "\n" then i = i + 1 end
        else
            local j = text:find('[",\r\n]', i) or (n + 1)
            field[#field + 1] = text:sub(i, j - 1)
            i = j - 1
        end
        i = i + 1
    end
    if #field > 0 or #row > 0 then
        row[#row + 1] = table.concat(field)
        rows[#rows + 1] = row
    end
    return rows
end

local function isbn(v)
    v = (v or ""):gsub('^="?', ""):gsub('"$', ""):gsub("[^%dXx]", "")
    return v ~= "" and v:upper() or nil
end

local function split_shelves(v)
    local out = {}
    for s in (v or ""):gmatch("[^,]+") do
        s = s:gsub("^%s+", ""):gsub("%s+$", "")
        if s ~= "" then out[#out + 1] = s end
    end
    return out
end

-- Goodreads reviews are HTML-ish: <br/> for line breaks
local function plain(v)
    v = (v or ""):gsub("<br%s*/?>", "\n"):gsub("<[^>]+>", "")
    v = v:gsub("&amp;", "&"):gsub("&quot;", '"'):gsub("&#39;", "'"):gsub("&lt;", "<"):gsub("&gt;", ">")
    return (v:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Read the export: a list of books, or nil and an error.
function M.read(path)
    local f = io.open(path, "rb")
    if not f then return nil, "can't open the file" end
    local text = f:read("*a")
    f:close()
    local rows = M.parse(text or "")
    local head = rows[1]
    if not head then return nil, "the file is empty" end
    local col = {}
    for i, name in ipairs(head) do col[name] = i end
    if not (col["Title"] and col["Exclusive Shelf"]) then
        return nil, "this isn't a Goodreads library export"
    end
    local function get(r, name) local i = col[name]; return i and r[i] or nil end
    local books = {}
    for k = 2, #rows do
        local r = rows[k]
        local title = get(r, "Title")
        if title and title ~= "" then
            books[#books + 1] = {
                id = get(r, "Book Id"),
                title = title,
                author = get(r, "Author") or "",
                additional = get(r, "Additional Authors") or "",
                isbn = isbn(get(r, "ISBN")),
                isbn13 = isbn(get(r, "ISBN13")),
                my_rating = tonumber(get(r, "My Rating")) or 0,
                avg_rating = tonumber(get(r, "Average Rating")),
                shelf = get(r, "Exclusive Shelf") or "",
                shelves = split_shelves(get(r, "Bookshelves")),
                review = plain(get(r, "My Review")),
                date_read = get(r, "Date Read") or "",
                date_added = get(r, "Date Added") or "",
                year = tonumber(get(r, "Original Publication Year")) or tonumber(get(r, "Year Published")),
            }
        end
    end
    return books
end

return M
