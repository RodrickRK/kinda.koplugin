-- Anna's Archive Store source: uses the vendored fischer-hub/annas.koplugin
-- scraper inside Kinda's Store without duplicating top-level KOReader menus.
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")

local M = {}

local PAGE_TTL = 10 * 60
local page_cache = {} -- key -> { t = os.time(), page = ... }

local function scraper_funcs()
    local ok, mod = pcall(require, "kinda/vendor/annas/src/scraper")
    if ok and type(mod) == "table" and type(mod.scraper) == "function" and type(mod.download_book) == "function" then
        return mod.scraper, mod.download_book
    end
end

function M.available()
    return scraper_funcs() ~= nil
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

local function clean_field(str, sentinel)
    if type(str) ~= "string" then return nil end
    if sentinel and str == sentinel then return nil end
    str = str:gsub('\\"', '"'):gsub("\\u2022", "•")
    local util = require("util")
    if util.htmlToPlainTextIfHtml then str = util.htmlToPlainTextIfHtml(str) end
    str = decode_entities(str)
    str = str:gsub("^%s+", ""):gsub("%s+$", "")
    return str ~= "" and str or nil
end

local function book_to_item(b)
    local title = clean_field(b.title, "Could not retrieve title.") or _("Unknown Title")
    local author = clean_field(b.author, "Could not retrieve author.")
    local raw_fmt = clean_field(b.format, "Could not retrieve format.")
    local ext = usable_format(raw_fmt)
    local desc = clean_field(b.description, "Could not retrieve description.")

    local meta = {}
    if ext then meta[#meta + 1] = ext:upper() end
    if type(b.size) == "string" and b.size ~= "" and b.size ~= "NA" then
        meta[#meta + 1] = b.size
    end
    if b.year and tostring(b.year) ~= "" and tostring(b.year) ~= "0" then
        meta[#meta + 1] = tostring(b.year)
    end
    local lang = clean_field(b.lang)
    if lang then meta[#meta + 1] = lang end
    local pages = tonumber(b.pages)
    if pages and pages > 0 then
        meta[#meta + 1] = pages .. " p."
    end
    local publisher = clean_field(b.publisher)
    if publisher then meta[#meta + 1] = publisher end
    if type(b.download) == "string" and b.download ~= "" then
        meta[#meta + 1] = b.download
    end
    local head = #meta > 0 and table.concat(meta, " · ") or nil
    local summary
    if head and desc then summary = head .. "\n\n" .. desc
    else summary = desc or head end

    return {
        title = title,
        author = author,
        summary = summary,
        no_download = not b.download,
        book = {
            raw = b,
            title = title,
            author = author,
            format = ext,
            formats = ext and { { type = ext } } or {},
        },
    }
end

local function copy_page(page)
    local p = {}
    for k, v in pairs(page) do p[k] = v end
    local items = {}
    for i, it in ipairs(page.items or {}) do items[i] = it end
    p.items = items
    return p
end

local function run_in_bg(fn)
    local Trapper = require("ui/trapper")
    if not Trapper:isWrapped() then
        return pcall(fn)
    end
    local yielded = false
    require("ui/uimanager"):nextTick(function() yielded = true end)
    local completed, env = Trapper:dismissableRunInSubprocess(function()
        local ok, res = pcall(fn)
        return { ok = ok, res = res }
    end, false)
    if not completed then
        if yielded then
            return false, false
        end
        return pcall(fn)
    end
    if type(env) == "table" then
        return env.ok, env.res
    end
    return false
end

local function run_search(scrape, query, title)
    local q = (type(query) == "string" and query:match("^%s*(.-)%s*$")) or ""
    if q == "" then q = "literature" end
    local ok, res = run_in_bg(function() return scrape(q) end)
    if res == false then
        return nil, false
    end
    if not ok then
        return nil, _("Couldn't reach Anna's Archive.")
    end
    if type(res) == "string" then
        return nil, res
    end
    if type(res) ~= "table" then
        return nil, _("Couldn't read Anna's Archive results.")
    end
    local items = {}
    for _, b in ipairs(res) do
        if type(b) == "table" and b.md5 then
            items[#items + 1] = book_to_item(b)
        end
    end
    return {
        title = title or query,
        items = items,
    }
end

function M.source()
    local scrape, dl_fn = scraper_funcs()
    if not scrape then return nil end

    local src = {
        id = "annas",
        title = _("Anna's Archive"),
    }

    function src.browse(ref, title)
        if not ref then
            return {
                title = _("Anna's Archive"),
                items = {
                    { title = _("Browse LibGen"), ref = "q:literature" },
                    { title = _("Fiction"), ref = "q:fiction" },
                    { title = _("Science"), ref = "q:science" },
                    { title = _("History"), ref = "q:history" },
                    { title = _("Philosophy"), ref = "q:philosophy" },
                },
                can_search = true,
                no_feature = true,
            }
        end

        if ref:match("^q:") then
            local hit = page_cache[ref]
            if hit and os.time() - hit.t < PAGE_TTL then
                local p = copy_page(hit.page)
                if title then p.title = title end
                return p
            end
            local q = ref:sub(3)
            local page, err = run_search(scrape, q, title or (q ~= "" and q or _("Browse LibGen")))
            if not page then return nil, err end
            if #page.items > 0 then
                page_cache[ref] = { t = os.time(), page = copy_page(page) }
            end
            return page
        end

        return nil, _("Unknown Anna's Archive section.")
    end

    function src.search(query)
        return run_search(scrape, query, query)
    end

    function src.download_dir()
        local ok, Config = pcall(require, "kinda/vendor/annas/config")
        if ok and type(Config) == "table" and Config.getSetting and Config.SETTINGS_DOWNLOAD_DIR_KEY then
            local d = Config.getSetting(Config.SETTINGS_DOWNLOAD_DIR_KEY)
            if type(d) == "string" and d ~= "" then
                require("util").makePath(d)
                return d
            end
        end
    end

    function src.download(book, dir)
        if not (type(book) == "table" and type(book.raw) == "table") then
            return nil, _("Book metadata missing.")
        end
        local b = {}
        for k, v in pairs(book.raw) do b[k] = v end
        b.format = usable_format(b.format) or book.format or "epub"
        if not b.title or b.title == "Could not retrieve title." then
            b.title = book.title or _("Book")
        end
        if not b.author or b.author == "Could not retrieve author." then
            b.author = book.author or "Unknown"
        end
        local ok, res = run_in_bg(function() return dl_fn(b, dir) end)
        if res == false then
            return nil, false
        end
        if not ok then
            return nil, _("Download failed.")
        end
        if type(res) == "string" and not res:find("^Failed,") and lfs.attributes(res, "mode") == "file" then
            return res
        end
        return nil, (type(res) == "string" and res) or _("Download failed.")
    end

    return src
end

return M
