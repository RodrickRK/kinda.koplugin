-- Z-Library Store source: uses the vendored ZlibraryKO/zlibrary.koplugin
-- backend inside Kinda's Store without duplicating top-level KOReader menus.
local _ = require("gettext")
local logger = require("logger")

local M = {}

local PAGE_TTL = 10 * 60
local page_cache = {} -- key -> { t = os.time(), page = ... }

local function modules()
    local ok_api, Api = pcall(require, "kinda/vendor/zlibrary/api")
    local ok_cfg, Config = pcall(require, "kinda/vendor/zlibrary/config")
    if not (ok_api and ok_cfg and type(Api) == "table" and type(Config) == "table") then
        return nil
    end
    if Config.setPluginVersion then
        Config.setPluginVersion("1.0.65")
    end
    return Api, Config
end

function M.clear_cache()
    page_cache = {}
end

function M.available()
    return modules() ~= nil
end

local function usable_format(fmt)
    if type(fmt) ~= "string" then return nil end
    local trimmed = fmt:match("^%s*(.-)%s*$")
    if trimmed == "" or trimmed == "N/A" then return nil end
    if not trimmed:match("^%w+$") or #trimmed > 8 then return nil end
    return trimmed:lower()
end

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " " }
local function utf8_char(n)
    if n < 0x80 then return string.char(n) end
    if n < 0x800 then
        return string.char(0xC0 + math.floor(n / 64), 0x80 + (n % 64))
    end
    if n < 0x10000 then
        return string.char(
            0xE0 + math.floor(n / 4096),
            0x80 + (math.floor(n / 64) % 64),
            0x80 + (n % 64)
        )
    end
    if n <= 0x10FFFF then
        return string.char(
            0xF0 + math.floor(n / 262144),
            0x80 + (math.floor(n / 4096) % 64),
            0x80 + (math.floor(n / 64) % 64),
            0x80 + (n % 64)
        )
    end
end

local function decode_entities(s)
    return (s:gsub("&(#?x?[%w]+);", function(e)
        if ENTITIES[e] then return ENTITIES[e] end
        local n = e:match("^#(%d+)$")
        if n then
            n = tonumber(n)
        else
            local hx = e:match("^#x(%x+)$")
            n = hx and tonumber(hx, 16)
        end
        if n and n >= 32 then
            return utf8_char(n) or ("&" .. e .. ";")
        end
        return "&" .. e .. ";"
    end))
end

local function clean_text(str)
    if type(str) ~= "string" then return nil end
    local util = require("util")
    if util.htmlToPlainTextIfHtml then str = util.htmlToPlainTextIfHtml(str) end
    str = decode_entities(str)
    str = str:gsub("^%s+", ""):gsub("%s+$", "")
    return str ~= "" and str or nil
end

local function format_size(size)
    if type(size) == "number" and size > 0 then
        if size >= 1048576 then return string.format("%.1f MB", size / 1048576) end
        return string.format("%d KB", math.max(1, math.floor(size / 1024 + 0.5)))
    end
    if type(size) == "string" and size ~= "" and size ~= "N/A" then
        return size
    end
end

local function build_summary(b)
    local meta = {}
    local ext = usable_format(b.format)
    if ext then meta[#meta + 1] = ext:upper() end
    local sz = format_size(b.size or b.filesize)
    if sz then meta[#meta + 1] = sz end
    if b.year and b.year ~= "N/A" and tostring(b.year) ~= "" and tostring(b.year) ~= "0" then
        meta[#meta + 1] = tostring(b.year)
    end
    if type(b.lang) == "string" and b.lang ~= "" and b.lang ~= "N/A" then
        meta[#meta + 1] = b.lang
    end
    local pages = tonumber(b.pages)
    if pages and pages > 0 then
        meta[#meta + 1] = pages .. " p."
    end
    local series = clean_text(b.series)
    if series then meta[#meta + 1] = series end
    local head = #meta > 0 and table.concat(meta, " · ") or nil
    local desc = clean_text(b.description)
    if head and desc then return head .. "\n\n" .. desc end
    return desc or head
end

local function book_to_item(b)
    local ext = usable_format(b.format)
    local raw_author = clean_text(b.author)
    local author = (raw_author and raw_author ~= "Unknown Author") and raw_author or nil
    local title = clean_text(b.title) or _("Unknown Title")
    return {
        title = title,
        author = author,
        summary = build_summary(b),
        cover_url = b.cover,
        thumb_url = b.cover,
        book = {
            id = b.id,
            hash = b.hash,
            title = title,
            author = author,
            format = ext,
            href = b.href,
            formats = ext and { { type = ext } } or {},
        },
    }
end

local function books_to_items(books)
    local items = {}
    for _, b in ipairs(books or {}) do
        if type(b) == "table" and b.id and b.hash then
            items[#items + 1] = book_to_item(b)
        end
    end
    return items
end

local function copy_page(page)
    local p = {}
    for k, v in pairs(page) do p[k] = v end
    local items = {}
    for i, it in ipairs(page.items or {}) do items[i] = it end
    p.items = items
    return p
end

local function is_auth_error(Api, res)
    if type(res) ~= "table" then return false end
    if res.api_error == "Access denied" then return true end
    local err = res.error
    if not err then return false end
    if Api.isAuthenticationError and Api.isAuthenticationError(err) then return true end
    return tostring(err):find("Access denied", 1, true) ~= nil
end

local function prompt_signin()
    require("ui/uimanager"):nextTick(function()
        require("kinda/store/zlibrary_account").prompt_signin(function()
            local ok, ui = pcall(require, "kinda/store/ui")
            if ok and type(ui) == "table" and ui.refresh_source then
                ui.refresh_source("zlibrary")
            end
        end)
    end)
    return false
end

local function login_now(Api, Config)
    local creds = Config.getCredentials and Config.getCredentials() or {}
    local email, password = creds.username, creds.password
    if not (email and email ~= "" and password and password ~= "") then
        return false, prompt_signin()
    end
    local res = Api.login(email, password)
    if type(res) ~= "table" or res.error or not (res.user_id and res.user_key) then
        return false, (type(res) == "table" and res.error) or _("Couldn't sign in to Z-Library.")
    end
    Config.saveUserSession(res.user_id, res.user_key)
    return true
end

local function session_for(Api, Config, required)
    if required and Config.hasCredentials and not Config.hasCredentials() then
        return nil, prompt_signin()
    end
    local s = Config.getUserSession() or {}
    if s.user_id and s.user_id ~= "" and s.user_key and s.user_key ~= "" then
        return s.user_id, s.user_key
    end
    if required then
        local ok, err = login_now(Api, Config)
        if not ok then return nil, err end
        s = Config.getUserSession() or {}
        if s.user_id and s.user_id ~= "" and s.user_key and s.user_key ~= "" then
            return s.user_id, s.user_key
        end
        return nil, prompt_signin()
    end
    return nil, nil
end

local function call_api(Api, Config, required, fn)
    local uid, ukey = session_for(Api, Config, required)
    if required and not uid then return nil, ukey end
    local res = fn(uid, ukey)
    if is_auth_error(Api, res) then
        local ok, err = login_now(Api, Config)
        if ok then
            local s = Config.getUserSession() or {}
            res = fn(s.user_id, s.user_key)
        elseif required then
            return nil, err
        end
    end
    return res
end

local function cache_get(key, title)
    local hit = page_cache[key]
    if hit and os.time() - hit.t < PAGE_TTL then
        local p = copy_page(hit.page)
        if title then p.title = title end
        return p
    end
end

local function cache_put(key, page)
    if page and page.items and #page.items > 0 then
        page_cache[key] = { t = os.time(), page = copy_page(page) }
    end
end

local function run_search(Api, Config, query, page_num)
    local langs = Config.getSearchLanguages and Config.getSearchLanguages() or nil
    local exts = Config.getSearchExtensions and Config.getSearchExtensions() or nil
    local order = Config.getSearchOrder and Config.getSearchOrder() or nil
    local content_type = Config.getSearchContentType and Config.getSearchContentType() or nil
    local res, err = call_api(Api, Config, true, function(uid, ukey)
        return Api.search(query, uid, ukey, langs, exts, order, page_num, content_type)
    end)
    if not res then return nil, err end
    if res.error then return nil, res.error end
    local books = res.results or {}
    local limit = Config.SEARCH_RESULTS_LIMIT or 30
    local has_more
    if res.total_count then
        has_more = page_num * limit < res.total_count
    else
        has_more = #books >= limit
    end
    return {
        title = query,
        items = books_to_items(books),
        next = has_more and ("search:" .. (page_num + 1) .. ":" .. query) or nil,
    }
end

function M.source()
    local Api, Config = modules()
    if not Api then return nil end

    local src = {
        id = "zlibrary",
        title = _("Z-Library"),
    }

    function src.browse(ref, title)
        if not ref then
            return {
                title = _("Z-Library"),
                items = {
                    { title = _("Most popular"), ref = "popular:1" },
                    { title = _("Recommended"), ref = "recommended" },
                    { title = _("Favorites"), ref = "favorites:1" },
                    { title = _("Downloaded"), ref = "downloaded:1" },
                    { title = _("Booklists"), ref = "booklists" },
                },
                can_search = true,
            }
        end

        local s = Config.getUserSession() or {}
        local uid_key = tostring(s.user_id or "")
        local cache_key
        if ref:match("^popular:") then
            local filter_key = Config.getMostPopularCacheKey and Config.getMostPopularCacheKey() or "popular"
            cache_key = ref .. "|" .. filter_key
        elseif not ref:match("^search:") then
            cache_key = uid_key .. "|" .. ref
        end
        if cache_key then
            local cached = cache_get(cache_key, title)
            if cached then return cached end
        end

        local page
        if ref:match("^popular:") then
            local p = tonumber(ref:match("^popular:(%d+)$")) or 1
            local langs = Config.getSearchLanguages and Config.getSearchLanguages() or nil
            local exts = Config.getSearchExtensions and Config.getSearchExtensions() or nil
            local res, err = call_api(Api, Config, false, function(uid, ukey)
                return Api.getMostPopularBooks(uid, ukey, langs, exts, p)
            end)
            if not res then return nil, err end
            if res.error and not res.books then return nil, res.error end
            page = {
                title = title or _("Most popular"),
                items = books_to_items(res.books),
                next = res.has_more_results and ("popular:" .. (p + 1)) or nil,
            }
        elseif ref == "recommended" then
            local res, err = call_api(Api, Config, true, function(uid, ukey)
                return Api.getRecommendedBooks(uid, ukey)
            end)
            if not res then return nil, err end
            if res.error then return nil, res.error end
            page = {
                title = title or _("Recommended"),
                items = books_to_items(res.books),
            }
        elseif ref:match("^favorites:") then
            local p = tonumber(ref:match("^favorites:(%d+)$")) or 1
            local res, err = call_api(Api, Config, true, function(uid, ukey)
                return Api.getFavoriteBooks(uid, ukey, p)
            end)
            if not res then return nil, err end
            if res.error then return nil, res.error end
            page = {
                title = title or _("Favorites"),
                items = books_to_items(res.books),
                next = res.has_more_results and ("favorites:" .. (p + 1)) or nil,
            }
        elseif ref:match("^downloaded:") then
            local p = tonumber(ref:match("^downloaded:(%d+)$")) or 1
            local res, err = call_api(Api, Config, true, function(uid, ukey)
                return Api.getDownloadedBooks(uid, ukey, p)
            end)
            if not res then return nil, err end
            if res.error then return nil, res.error end
            page = {
                title = title or _("Downloaded"),
                items = books_to_items(res.books),
                next = res.has_more_results and ("downloaded:" .. (p + 1)) or nil,
            }
        elseif ref == "booklists" then
            local res, err = call_api(Api, Config, true, function(uid, ukey)
                return Api.getBooklists(uid, ukey)
            end)
            if not res then return nil, err end
            if res.error then return nil, res.error end
            local items = {}
            for _, bl in ipairs(res.booklists or {}) do
                local label = clean_text(bl.name) or _("Untitled")
                if bl.count then label = string.format("%s (%d)", label, bl.count) end
                items[#items + 1] = { title = label, ref = "booklist:" .. tostring(bl.id) .. ":1" }
            end
            page = { title = title or _("Booklists"), items = items }
        elseif ref:match("^booklist:") then
            local id, p = ref:match("^booklist:(%d+):(%d+)$")
            local page_num = tonumber(p) or 1
            local res, err = call_api(Api, Config, true, function(uid, ukey)
                return Api.getBooklistBooks(uid, ukey, tonumber(id), page_num)
            end)
            if not res then return nil, err end
            if res.error then return nil, res.error end
            page = {
                title = title or _("Booklist"),
                items = books_to_items(res.books),
                next = res.has_more_results and ("booklist:" .. id .. ":" .. (page_num + 1)) or nil,
            }
        elseif ref:match("^search:") then
            local p, query = ref:match("^search:(%d+):(.*)$")
            local err
            page, err = run_search(Api, Config, query or "", tonumber(p) or 1)
            if not page then return nil, err end
        else
            return nil, _("Unknown Z-Library section.")
        end

        if cache_key then cache_put(cache_key, page) end
        return page
    end

    function src.search(query)
        return run_search(Api, Config, query, 1)
    end

    function src.details(book, item)
        if not (type(book) == "table" and book.id and book.hash) then return nil end
        if item and item.summary and book.format and item.cover_url then return nil end
        local res = call_api(Api, Config, false, function(uid, ukey)
            return Api.getBookDetails(uid, ukey, book.id, book.hash)
        end)
        if type(res) == "table" and type(res.book) == "table" then
            local detailed = book_to_item(res.book)
            if item and not detailed.cover_url then detailed.cover_url = item.cover_url end
            if item and not detailed.thumb_url then detailed.thumb_url = item.thumb_url end
            return detailed
        end
    end

    function src.download_dir()
        local d = Config.getSetting and Config.SETTINGS_DOWNLOAD_DIR_KEY
            and Config.getSetting(Config.SETTINGS_DOWNLOAD_DIR_KEY)
        if type(d) == "string" and d ~= "" then
            require("util").makePath(d)
            return d
        end
    end

    function src.download(book, dir)
        if not (type(book) == "table" and book.id and book.hash) then
            return nil, _("Book identifiers missing.")
        end
        local uid, ukey = session_for(Api, Config, true)
        if not uid then return nil, ukey end

        local title = book.title
        local author = book.author
        local href = book.href
        local ext = usable_format(book.format)

        if not ext then
            local det, derr = call_api(Api, Config, true, function(u, k)
                return Api.getBookDetails(u, k, book.id, book.hash)
            end)
            if not det then return nil, derr end
            if det.error or not det.book then
                return nil, det.error or _("Could not retrieve book details.")
            end
            ext = usable_format(det.book.format)
            title = clean_text(det.book.title) or title
            author = clean_text(det.book.author) or author
            href = det.book.href or href
            if not ext then
                return nil, _("This book's file type is unknown, so it cannot be downloaded.")
            end
        end

        local function download_once(u, k)
            local link_res = Api.getDownloadLink(u, k, book.id, book.hash)
            if type(link_res) ~= "table" then
                return { error = _("Failed to fetch download link.") }
            end
            if link_res.error or not link_res.download_link then
                return { error = link_res.error or _("No download link provided.") }
            end
            local final_ext = usable_format(link_res.extension) or ext
            local util = require("util")
            local name = (type(title) == "string" and title ~= "" and title ~= "Unknown Title")
                and title or _("Book")
            if type(author) == "string" and author ~= "" and author ~= "Unknown Author" then
                name = name .. " - " .. author:gsub(",.*$", "")
            end
            name = util.getSafeFilename(name, dir, 120) .. "." .. final_ext
            local path = dir .. "/" .. name
            local referer = href and Config.getBookUrl and Config.getBookUrl(href) or nil
            local dl = Api.downloadBook(link_res.download_link, path, u, k, referer, nil)
            if type(dl) ~= "table" then return { error = _("Download failed.") } end
            dl.path = path
            return dl
        end

        local res = download_once(uid, ukey)
        if is_auth_error(Api, res) then
            local ok, err = login_now(Api, Config)
            if ok then
                local s = Config.getUserSession() or {}
                res = download_once(s.user_id, s.user_key)
            else
                return nil, err
            end
        end

        if res.success and res.path then
            pcall(function() Config.getConfigRuntimeCache():remove("download_quota_status") end)
            return res.path
        end
        local err = res.error or _("Download failed.")
        if Api.DOWNLOAD_LIMIT_HTML_TEXT and tostring(err):find(Api.DOWNLOAD_LIMIT_HTML_TEXT, 1, true) then
            err = _("Download limit reached. Please try again later or check your account.")
        end
        return nil, err
    end

    function src.fetch(url)
        if type(url) ~= "string" or url == "" then return nil end
        local ok, res = pcall(Api.makeHttpRequest, {
            url = url,
            method = "GET",
            headers = { ["User-Agent"] = Config.getUserAgent() },
            timeout = Config.getCoverTimeout and Config.getCoverTimeout() or { 5, 15 },
            redirect = true,
        })
        if ok and type(res) == "table" and not res.error and res.status_code == 200
                and type(res.body) == "string" and #res.body > 0 then
            return res.body
        end
        logger.dbg("Kinda store (Z-Library): cover fetch failed", url)
    end

    return src
end

return M
