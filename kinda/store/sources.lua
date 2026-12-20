-- Kinda Store sources.
--
-- A source is anything the Store can browse: every OPDS catalogue in KOReader's
-- catalogue list (settings/opds.lua, shared with KOReader's OPDS browser), plus
-- any source another plugin registers through the hook below.
--
-- ------------------------------------------------------------------ the hook
-- Any KOReader plugin can add itself to the Store's catalogue switcher, with no
-- dependency on Kinda being installed or loaded first:
--
--   KindaStoreSources = KindaStoreSources or {}
--   table.insert(KindaStoreSources, {
--       id     = "myplugin",              -- unique
--       title  = "My Source",             -- shown in the switcher
--       browse = function(ref) ... end,   -- ref is nil for the front page
--       search = function(query) ... end, -- optional
--       download = function(book, dir) ... end,
--       fetch  = function(url) ... end,   -- optional: image bytes, for covers
--   })
--
-- browse(ref) and search(query) return a page, or nil and an error message:
--   { title = "Newest",
--     items = {
--       { title = "Fiction", ref = <anything> },          -- a folder: browse(ref) opens it
--       { title = "Emma", author = "Jane Austen",         -- a book
--         summary = "…", cover_url = "https://…",        -- optional
--         book = <anything your download() needs> },
--     },
--     next = <ref of the next page, optional> }
-- download(book, dir) saves the book into dir (a folder in the Library) and
-- returns the file's path, or nil and an error message.
-- All calls run on KOReader's UI thread; the Store shows "Loading…" around them.
local DataStorage = require("datastorage")
local logger = require("logger")
local _ = require("gettext")

local M = {}

M.DEFAULT_CATALOGUE = "Standard Ebooks"

-- KOReader's own default list (used until the user changes it, exactly like KOReader)
local DEFAULT_SERVERS = {
    { title = "Project Gutenberg", url = "https://m.gutenberg.org/ebooks.opds/?format=opds" },
    { title = "Standard Ebooks", url = "https://standardebooks.org/feeds/opds" },
    { title = "ManyBooks", url = "http://manybooks.net/opds/index.php" },
    { title = "Internet Archive", url = "https://bookserver.archive.org/" },
    { title = "Fireside Folio", url = "https://firesidefolio.com/opds/catalog/v2" },
    { title = "textos.info (Spanish)", url = "https://www.textos.info/catalogo.atom" },
    { title = "Gallica (French)", url = "https://gallica.bnf.fr/opds" },
}

-- ------------------------------------------------------------ catalogue list
-- When KOReader's OPDS plugin is running, edit its live list (it saves it).
-- KOReader before 2025.03 keeps the list in its main settings ("opds_servers");
-- otherwise read and write settings/opds.lua ourselves.
local function opds_plugin()
    local FM = require("apps/filemanager/filemanager")
    local p = FM.instance and FM.instance.opds
    if not p then return end
    if p.loadSettings then -- 2026.07+ loads its list on demand
        if not pcall(p.loadSettings, p) then return end
    end
    if type(p.servers) == "table" then return p end
end

-- the old list: the OPDS browser holds the very table stored in G_reader_settings
local function old_servers()
    local ok, OPDSBrowser = pcall(require, "opdsbrowser")
    if ok and type(OPDSBrowser) == "table" and type(rawget(OPDSBrowser, "opds_servers")) == "table" then
        return OPDSBrowser.opds_servers
    end
    return G_reader_settings:readSetting("opds_servers")
end

local own_settings
local function store()
    local p = opds_plugin()
    if p then
        return p.servers, function() p.updated = true; pcall(p.onFlushSettings, p) end
    end
    local old = old_servers()
    if type(old) == "table" then
        return old, function()
            G_reader_settings:saveSetting("opds_servers", old)
            G_reader_settings:flush()
        end
    end
    if not own_settings then
        own_settings = require("luasettings"):open(DataStorage:getSettingsDir() .. "/opds.lua")
    end
    local servers = own_settings:readSetting("servers", DEFAULT_SERVERS)
    return servers, function()
        own_settings:saveSetting("servers", servers)
        own_settings:flush()
    end
end

function M.servers()
    return (store())
end

--- Add (index nil) or replace a catalogue. fields: title, url, username, password
function M.save_server(index, fields)
    local servers, save = store()
    local url = fields.url
    if not url:match("^%a+://") then url = "https://" .. url end
    local entry = index and servers[index] or {}
    entry.title = fields.title
    entry.url = url
    entry.username = fields.username ~= "" and fields.username or nil
    entry.password = fields.password ~= "" and fields.password or nil
    if not index then servers[#servers + 1] = entry end
    save()
    return entry
end

function M.delete_server(index)
    local servers, save = store()
    table.remove(servers, index)
    save()
end

-- ------------------------------------------------------------ OPDS source
local page_cache = {} -- "source|ref" -> { t, page, search_url }, for this session
local PAGE_TTL = 30 * 60
local DISK_TTL = 6 * 3600

local function copy_page(page)
    local p = {}
    for k, v in pairs(page) do p[k] = v end
    local items = {}
    for i, it in ipairs(page.items or {}) do items[i] = it end
    p.items = items
    return p
end

local function disk_path(key)
    local dir = DataStorage:getDataDir() .. "/cache/kinda-store-pages"
    require("util").makePath(dir)
    local ok, sha2 = pcall(require, "ffi/sha2")
    return dir .. "/" .. (ok and sha2.md5 and sha2.md5(key) or key:gsub("[^%w]", "_"):sub(-100)) .. ".lua"
end

local function disk_read(key)
    local path = disk_path(key)
    local lfs = require("libs/libkoreader-lfs")
    local mtime = lfs.attributes(path, "modification")
    if not mtime or os.time() - mtime > DISK_TTL then return end
    local ok, entry = pcall(dofile, path)
    if ok and type(entry) == "table" and type(entry.page) == "table" and entry.page.items then
        entry.t = os.time()
        return entry
    end
end

local function disk_write(key, entry)
    local ok, dump = pcall(require, "dump")
    if not ok then return end
    local f = io.open(disk_path(key), "wb")
    if not f then return end
    f:write("return ", dump({ page = entry.page, search_url = entry.search_url }), "\n")
    f:close()
end

-- KOReader's OPDS browser does the fetching and parsing; we borrow its methods
-- on a plain object (no Menu is created).
local function browser_for(server)
    local ok, OPDSBrowser = pcall(require, "opdsbrowser")
    if not ok then return nil, _("KOReader's OPDS catalog plugin is turned off. Turn it on under Plugin management.") end
    local b = setmetatable({
        root_catalog_title = server.title,
        root_catalog_username = server.username,
        root_catalog_password = server.password,
        root_catalog_download_dir = server.download_dir,
        servers = {}, downloads = {}, pending_syncs = {}, settings = {},
    }, { __index = OPDSBrowser })
    return b
end

local DocumentRegistry = require("document/documentregistry")

-- best acquisition: EPUB first, then anything KOReader can open
local function sorted_formats(acquisitions)
    local out = {}
    for __, a in ipairs(acquisitions or {}) do
        if a.href and a.type and a.type ~= "borrow" and not a.count then
            local t = a.type:lower()
            local rank
            if t:find("epub") then rank = t:find("kepub") and 2 or 1
            elseif DocumentRegistry:hasProvider(nil, a.type) then rank = 3 end
            if rank then out[#out + 1] = { rank = rank, acq = a } end
        end
    end
    table.sort(out, function(x, y) return x.rank < y.rank end)
    local list = {}
    for __, o in ipairs(out) do list[#list + 1] = o.acq end
    return list
end
M.sorted_formats = sorted_formats

local function format_name(acq)
    local t = (acq.type or ""):lower()
    local name = (t:find("kepub") and "Kobo EPUB") or (t:find("epub") and "EPUB") or (t:find("pdf") and "PDF")
        or (t:find("fb2") and "FB2") or (t:find("mobi") and "MOBI") or (t:find("azw") and "AZW3")
        or (t:find("cbz") and "CBZ") or (t:find("plain") and "TXT") or (t:find("html") and "HTML")
        or (t:match("/([%w%-%.]+)") or t):upper()
    if acq.title and acq.title ~= "" and acq.title:lower() ~= name:lower() then
        return name .. " · " .. acq.title
    end
    return name
end
M.format_name = format_name

local function ext_for(acq)
    local t = (acq.type or ""):lower()
    if t:find("kepub") then return "kepub.epub" end
    if t:find("epub") then return "epub" end
    for __, e in ipairs({ "pdf", "fb2", "mobi", "azw3", "cbz", "djvu", "txt", "html", "rtf", "docx" }) do
        if t:find(e) then return e end
    end
    if t:find("plain") then return "txt" end
    return (acq.href:match("%.(%w+)$") or "epub")
end

local function plain(text)
    if type(text) == "table" then text = text.div or text[1] end
    if type(text) ~= "string" then return nil end
    local util = require("util")
    if util.htmlToPlainTextIfHtml then text = util.htmlToPlainTextIfHtml(text) end
    return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- older KOReader leaves "Unknown Author" untranslated
local function known(author)
    if type(author) ~= "string" or author == "" or author == "Unknown Author" or author == _("Unknown Author") then
        return nil
    end
    return author
end

-- search template in the catalogue's own address (a catalogue that only searches)
local function url_template(server)
    return server.url and server.url:find("%s", 1, true) and server.url or nil
end

-- Download synchronously with the catalogue's login. KOReader's own downloadFile
-- changed signature three times (2024: name in its download folder, run a second
-- later; 2025.04: no login), so Kinda does it itself.
local function download_to(path, href, username, password)
    local T = require("ffi/util").template
    local util = require("util")
    local scheme = require("socket.url").parse(href).scheme
    if scheme ~= "http" and scheme ~= "https" then
        return nil, T(_("Invalid protocol:\n%1"), tostring(scheme))
    end
    local f, ferr = io.open(path, "wb")
    if not f then return nil, T(_("Could not save file to:\n%1\n%2"), path, tostring(ferr)) end
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socket = require("socket")
    local socketutil = require("socketutil")
    socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
    local ok, code, headers, status = pcall(function()
        return socket.skip(1, http.request{
            url = href,
            headers = { ["Accept-Encoding"] = "identity" },
            sink = ltn12.sink.file(f),
            user = username,
            password = password,
        })
    end)
    socketutil:reset_timeout()
    if ok and code == 200 then return path end
    pcall(f.close, f) -- the sink closes it when the body ends; not after an error
    util.removeFile(path)
    if not ok then
        logger.warn("Kinda store download:", code)
        return nil, T(_("Could not save file to:\n%1\n%2"), path, tostring(code))
    end
    logger.dbg("Kinda store download failed:", href, status or code, headers)
    local location = type(headers) == "table" and headers.location
    if code == 302 and href:match("^https") and type(location) == "string" and location:match("^http[^s]") then
        return nil, T(_("Insecure HTTPS → HTTP downgrade attempted by redirect from:\n\n'%1'\n\nto\n\n'%2'.\n\nPlease inform the server administrator that many clients disallow this because it could be a downgrade attack."), href, location)
    end
    return nil, T(_("Could not save file to:\n%1\n%2"), path, tostring(status or code or "network unreachable"))
end

local function opds_source(server, index)
    local src = { id = "opds:" .. (server.url or ""), title = server.title or server.url, kind = "opds",
        index = index, server = server }
    local b

    local function page_from(item_table, title)
        if type(item_table) ~= "table" then return nil, _("Couldn't read the catalogue.") end
        local items = {}
        for __, it in ipairs(item_table) do
            local formats = sorted_formats(it.acquisitions)
            if it.searchable then
                -- older KOReader lists search as a folder; use it as the search instead
                if not b.search_url and type(it.url) == "string" then b.search_url = it.url end
            elseif it.acquisitions and #it.acquisitions > 0 and not it.url then
                items[#items + 1] = {
                    title = it.title or it.text, author = known(it.author),
                    summary = plain(it.content), cover_url = it.image or it.thumbnail,
                    thumb_url = it.thumbnail or it.image,
                    book = { formats = formats, title = it.title, author = it.author },
                    no_download = #formats == 0,
                }
            elseif it.url then
                items[#items + 1] = { title = it.text or it.title, ref = it.url }
            end
        end
        local hrefs = item_table.hrefs or {}
        return { title = title, items = items, next = hrefs.next, can_search = b.search_url ~= nil }
    end

    function src.browse(ref, title)
        -- pages are remembered (30 min in memory, 6 hours on the tablet), so going
        -- back, reopening the Store or a huge catalogue list is instant after the first time
        local key = src.id .. "|" .. (ref or "")
        local hit = page_cache[key]
        if not (hit and os.time() - hit.t < PAGE_TTL) then
            hit = disk_read(key)
            if hit then page_cache[key] = hit end
        end
        if not ref and url_template(server) then
            -- nothing to browse, only search
            src.search_url = server.url
            return { title = title or src.title, items = {}, can_search = true }
        end
        if hit then
            if not ref then src.search_url = hit.search_url end
            local p = copy_page(hit.page)
            p.title = title or p.title
            return p
        end
        local err
        if not b then b, err = browser_for(server) end
        if not b then return nil, err end
        b.search_url = nil -- older KOReader never resets it
        local ok, item_table = pcall(b.genItemTableFromURL, b, ref or server.url)
        if not ok then
            logger.warn("Kinda store:", item_table)
            return nil, _("Couldn't open the catalogue.")
        end
        local page = page_from(item_table, title or src.title)
        if not ref then src.search_url = b.search_url end
        -- the catalogue's own filters and sort orders (OPDS facets)
        if page and type(b.facet_groups) == "table" then
            local surl = require("socket.url")
            local facets = {}
            for group, links in pairs(b.facet_groups) do
                for __, l in ipairs(links) do
                    if l.href and l.title then
                        facets[#facets + 1] = { group = group, title = l.title,
                            ref = surl.absolute(ref or server.url, l.href),
                            active = l["opds:activeFacet"] == "true" }
                    end
                end
            end
            table.sort(facets, function(x, y)
                if x.group ~= y.group then return x.group < y.group end
                return false
            end)
            if #facets > 0 then page.facets = facets end
        end
        if page and #page.items > 0 then
            local entry = { t = os.time(), page = page, search_url = src.search_url }
            page_cache[key] = entry
            disk_write(key, entry)
            return copy_page(page)
        end
        return page
    end

    function src.search(query)
        if not src.search_url then src.search_url = url_template(server) end
        if not src.search_url then
            local p, err = src.browse(nil)
            if not p then return nil, err end
        end
        if not src.search_url then return nil, _("This catalogue can't be searched.") end
        local util = require("util")
        local q = util.urlEncode(query)
        local u = src.search_url:gsub("%%s", function() return q end)
        return src.browse(u, query)
    end

    function src.download(book, dir, acq)
        acq = acq or (book.formats and book.formats[1])
        if not acq then return nil, _("No format KOReader can open.") end
        local util = require("util")
        local name = book.title or _("Book")
        if known(book.author) then
            name = name .. " - " .. book.author:gsub(",.*$", "")
        end
        name = util.getSafeFilename(name, dir, 120) .. "." .. ext_for(acq)
        local path = dir .. "/" .. name
        return download_to(path, acq.href, server.username, server.password)
    end

    -- the folder downloads go into
    function src.download_dir()
        return server.download_dir
    end

    function src.fetch(u) -- raw GET with the catalogue's login (for covers)
        local err
        if not b then b, err = browser_for(server) end
        if not b then return nil, err end
        local ltn12 = require("ltn12")
        local socketutil = require("socketutil")
        local sink = {}
        socketutil:set_timeout(10, 30)
        local ok, code = pcall(function()
            local req = { url = u, method = "GET", sink = ltn12.sink.table(sink),
                headers = { ["Accept-Encoding"] = "identity" } }
            if b.getHttpClient then -- newer KOReader: its client keeps cookies and follows redirects
                req.username, req.password = server.username, server.password
                return b:getHttpClient():request(req)
            end
            req.user, req.password = server.username, server.password
            local socket = require("socket")
            return socket.skip(1, require("socket.http").request(req))
        end)
        socketutil:reset_timeout()
        if ok and code == 200 then return table.concat(sink) end
        logger.dbg("Kinda store: cover fetch", u, ok, code)
    end

    return src
end

-- ------------------------------------------------------------ all sources
function M.list()
    local out, seen = {}, {}
    local function add_plugin(s)
        if type(s) == "table" and s.id and s.title and type(s.browse) == "function" and not seen[s.id] then
            seen[s.id] = true
            out[#out + 1] = setmetatable({ kind = "plugin" }, { __index = s })
        end
    end
    for i, s in ipairs(M.servers()) do
        if s.url then out[#out + 1] = opds_source(s, i) end
    end
    for __, s in ipairs(rawget(_G, "KindaStoreSources") or {}) do
        add_plugin(s)
    end
    local Settings = require("kinda/settings")
    if Settings.get("store_zlibrary") then
        local ok, zl = pcall(require, "kinda/store/zlibrary")
        if ok and zl and zl.source then
            local ok_src, src = pcall(zl.source)
            if ok_src then add_plugin(src) end
        end
    end
    if Settings.get("store_annas") then
        local ok_aa, aa = pcall(require, "kinda/store/annas")
        if ok_aa and aa and aa.source then
            local ok_src, src = pcall(aa.source)
            if ok_src then add_plugin(src) end
        end
    end
    return out
end

function M.find(id)
    local list = M.list()
    for __, s in ipairs(list) do
        if s.id == id then return s, list end
    end
    for __, s in ipairs(list) do
        if s.title == M.DEFAULT_CATALOGUE then return s, list end
    end
    return list[1], list
end

return M
