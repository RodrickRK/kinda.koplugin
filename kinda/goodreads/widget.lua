-- Reads your Goodreads Want to Read shelf through Goodreads' public shelf
-- widget (the embed code Goodreads offers for blogs). No login: it only works
-- when your profile (or at least your shelves) is public, and it shows at most
-- the 100 most recently added books. It's undocumented, so it may stop working.
local M = {}

M.MAX = 100

--- GET a URL; returns the body, or nil and an error.
function M.get(url)
    local ok_l, ltn12 = pcall(require, "ltn12")
    local ok_h, http = pcall(require, "socket.http")
    if not (ok_l and ok_h) then return nil, "no network library" end
    local socket = require("socket")
    local socketutil = require("socketutil")
    local sink = {}
    socketutil:set_timeout(10, 30)
    local ok, code = pcall(function()
        return socket.skip(1, http.request{
            url = url, method = "GET", sink = ltn12.sink.table(sink),
            headers = { ["User-Agent"] = "Mozilla/5.0 (KOReader)" },
        })
    end)
    socketutil:reset_timeout()
    if not ok then return nil, tostring(code) end
    if code ~= 200 then return nil, "HTTP " .. tostring(code) end
    return table.concat(sink)
end

local function url_for(user_id, shelf)
    -- Goodreads only honours num_books when the widget's other options are given too
    return "https://www.goodreads.com/review/custom_widget/" .. user_id .. ".shelf"
        .. "?cover_position=left&cover_size=small&num_books=" .. M.MAX
        .. "&order=d&shelf=" .. (shelf or "to-read")
        .. "&show_author=1&show_cover=1&show_rating=1&show_review=0&show_tags=0&show_title=1"
        .. "&sort=date_added&widget_bg_color=FFFFFF&widget_border_width=1&widget_id=" .. os.time()
        .. "&widget_text_color=000000&widget_title_size=medium&widget_width=medium"
end

-- the widget is a JavaScript string: undo its backslash escapes
local function js_unescape(s)
    return (s:gsub('\\"', '"'):gsub("\\/", "/"):gsub("\\n", "\n"):gsub("\\'", "'"))
end

-- HTML entities, for a title or author once it's been cut out
local function unescape(s)
    s = s:gsub("&#[xX](%x+);", function(h) return "&#" .. tonumber(h, 16) .. ";" end)
    s = s:gsub("&amp;", "&"):gsub("&quot;", '"'):gsub("&#39;", "'"):gsub("&lt;", "<"):gsub("&gt;", ">")
    s = s:gsub("&#(%d+);", function(n)
        n = tonumber(n)
        if n and n < 128 then return string.char(n) end
        local ok, util = pcall(require, "util")
        return ok and util.unicodeCodepointToUtf8 and util.unicodeCodepointToUtf8(n) or ""
    end)
    return s
end

--- Parse the widget's JavaScript into books: { title, author, cover, rating }.
function M.parse(js)
    if not js then return nil, "empty" end
    if js:find("widget is not correct", 1, true) then return nil, "wrong_id" end
    local html = js_unescape(js)
    local books = {}
    local starts = {}
    local pos = 1
    while true do
        local s = html:find("gr_custom_each_container", pos, true)
        if not s then break end
        starts[#starts + 1] = s
        pos = s + 1
    end
    for i, s in ipairs(starts) do
        local chunk = html:sub(s, (starts[i + 1] or (#html + 1)) - 1)
        local title = chunk:match('gr_custom_title[^>]*>%s*<a[^>]*>(.-)</a>')
        if title then
            local author = chunk:match("gr_custom_author[^>]*>%s*by%s*<a[^>]*>(.-)</a>") or ""
            local cover = chunk:match('<img[^>]-src="([^"]+)"')
            local stars = 0
            for __ in chunk:gmatch("star_active") do stars = stars + 1 end
            books[#books + 1] = {
                title = (unescape(title):gsub("^%s+", ""):gsub("%s+$", "")),
                author = (unescape(author):gsub("^%s+", ""):gsub("%s+$", "")),
                cover = cover and not cover:find("nophoto", 1, true) and cover:gsub("&amp;", "&") or nil,
                rating = stars,
            }
        end
    end
    return books
end

--- Bigger or smaller versions of a Goodreads cover picture (…._SY75_.jpg).
function M.sized(cover, height)
    if not cover then return nil end
    local s, n = cover:gsub("%._S[XY]%d+_%.", "._SY" .. height .. "_.")
    return n > 0 and s or cover
end

--- Your Want to Read shelf: a list of books, or nil and "wrong_id" / an error.
function M.fetch(user_id, shelf)
    if not tostring(user_id or ""):match("^%d+$") then return nil, "wrong_id" end
    local body, err = M.get(url_for(user_id, shelf))
    if not body then return nil, err end
    return M.parse(body)
end

return M
