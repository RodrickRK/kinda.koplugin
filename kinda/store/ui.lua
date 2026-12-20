-- Kinda Store: Kindle-style screens over the Store sources (kinda/store/sources.lua).
--
--   Standard Ebooks ▾                                  ✕     <- front page: tap the name to switch catalogue
--   ( Search Standard Ebooks                           )
--   NEWEST ›
--   [cover] [cover] [cover] [cover]
--   All ebooks                                         ›
--   Subjects                                           ›
--
-- Lists: covers, titles and authors, paged with ‹ › (more pages load from the
-- catalogue as you go). Book page: cover, title, author, Download (EPUB first),
-- Other formats, description; after downloading, Read now / Add to Up next.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template
local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local Sources = require("kinda/store/sources")

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}
local current

local function face(name, size)
    local ok, f = pcall(Font.getFace, Font, name, size)
    return ok and f or Font:getFace("cfont", size)
end

local function text(bb, str, f, x, y, max_w, bold, color)
    local t = TextWidget:new{ text = str, face = f, bold = bold, max_width = max_w,
        fgcolor = color or Blitbuffer.COLOR_BLACK }
    t:paintTo(bb, x, y)
    local w, h = t:getSize().w, t:getSize().h
    t:free()
    return w, h
end

local function text_size(str, f, bold)
    local t = TextWidget:new{ text = str, face = f, bold = bold }
    local w, h = t:getSize().w, t:getSize().h
    t:free()
    return w, h
end

-- Show "Loading…", let the screen draw it, then run fn (which may block on the network).
local function busy(msg, fn)
    local m = InfoMessage:new{ text = msg or _("Loading…") }
    UIManager:show(m)
    UIManager:forceRePaint()
    UIManager:scheduleIn(0.1, function()
        local Trapper = require("ui/trapper")
        Trapper:wrap(function()
            local ok, err = pcall(fn)
            UIManager:close(m)
            if not ok then
                logger.warn("Kinda store:", err)
                UIManager:show(InfoMessage:new{ text = _("Something went wrong in the Store."), timeout = 3 })
            end
        end)
    end)
end

local function download_root(src)
    local dir = src.download_dir and src.download_dir()
    if dir and lfs.attributes(dir, "mode") == "directory" then return dir end
    local home = G_reader_settings:readSetting("home_dir")
        or require("apps/filemanager/filemanagerutil").getDefaultDir()
    dir = home .. "/Store"
    require("util").makePath(dir)
    return dir
end

-- session memory of what was downloaded (book title+author -> path)
local downloaded = {}
local function book_key(src, item) return (src.id or "") .. "|" .. (item.title or "") .. "|" .. (item.author or "") end

local function add_to_up_next(file)
    local ok, err = pcall(function()
        local RC = require("readcollection")
        if RC._read then pcall(RC._read, RC) end
        local name = "To Be Read"
        if not RC.coll[name] then RC:addCollection(name) end
        file = require("ffi/util").realpath(file) or file
        RC:addItem(file, name)
        require("kinda/compat").write_collections(RC)
    end)
    if not ok then logger.warn("Kinda store: up next:", err) end
    UIManager:show(InfoMessage:new{ text = ok and _("Added to Up next.") or _("Couldn't add it to Up next."), timeout = 2 })
end

local function read_now(file)
    M.close()
    pcall(function() require("kinda/home").close() end)
    local FM = require("apps/filemanager/filemanager")
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI.instance then
        ReaderUI.instance:switchDocument(file)
    else
        require("kinda/compat").open_file(FM.instance, file)
    end
end

-- ---------------------------------------------------------------- cover cache
-- Covers are saved under koreader/cache/.kinda-store (with .nomedia so Android
-- MediaStore doesn't add them to the system Gallery).
local CACHE_MAX = 600
local cache_dir
local function ensure_nomedia(dir)
    local marker = dir .. "/.nomedia"
    if lfs.attributes(marker, "mode") ~= "file" then
        local f = io.open(marker, "wb")
        if f then f:close() end
    end
end

local function cover_cache_dir()
    if not cache_dir then
        local base = require("datastorage"):getDataDir() .. "/cache"
        local legacy = base .. "/kinda-store"
        cache_dir = base .. "/.kinda-store"
        if lfs.attributes(legacy, "mode") == "directory" then
            if lfs.attributes(cache_dir, "mode") == nil then
                if not os.rename(legacy, cache_dir) then
                    pcall(require("ffi/util").purgeDir, legacy)
                end
            else
                pcall(require("ffi/util").purgeDir, legacy)
            end
        end
        require("util").makePath(cache_dir)
        ensure_nomedia(cache_dir)
    end
    return cache_dir
end

local function cover_cache_path(url)
    local ok, sha2 = pcall(require, "ffi/sha2")
    local name = ok and sha2.md5 and sha2.md5(url) or url:gsub("[^%w]", "_"):sub(-120)
    return cover_cache_dir() .. "/" .. name
end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return end
    local data = f:read("*a")
    f:close()
    return data
end

local function write_file(path, data)
    local f = io.open(path, "wb")
    if f then f:write(data); f:close() end
end

-- keep the cache from growing forever: drop the oldest covers past CACHE_MAX
local function prune_cover_cache()
    local dir = cover_cache_dir()
    local files = {}
    for name in lfs.dir(dir) do
        if name ~= "." and name ~= ".." and name ~= ".nomedia" then
            local path = dir .. "/" .. name
            files[#files + 1] = { path = path, t = lfs.attributes(path, "modification") or 0 }
        end
    end
    if #files <= CACHE_MAX then return end
    table.sort(files, function(a, b) return a.t < b.t end)
    for i = 1, #files - CACHE_MAX do os.remove(files[i].path) end
end

-- ---------------------------------------------------------------- drop-down
local Drop = InputContainer:extend{ name = "kinda_store_drop", items = nil, x = 0, y = 0 }

function Drop:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.row_h = math.floor(sh * R(0.058))
    self.w = math.floor(sw * 0.66)
    self.h = #self.items * self.row_h + S(4)
    if self.y + self.h > sh then self.y = math.max(0, sh - self.h) end
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    if Device:hasKeys() then self.key_events = { Close = { { Device.input.group.Back } } } end
end

function Drop:paintTo(bb, x, y)
    local px, py = x + self.x, y + self.y
    bb:paintRect(px, py, self.w, self.h, Blitbuffer.COLOR_WHITE)
    bb:paintBorder(px, py, self.w, self.h, S(2), Blitbuffer.COLOR_BLACK, S(8))
    local f = Font:getFace("cfont", F(17))
    for i, it in ipairs(self.items) do
        local ry = py + S(2) + (i - 1) * self.row_h
        local label = (it.checked and "✓  " or "     ") .. it.text
        local tw = TextWidget:new{ text = label, face = f, bold = it.checked, max_width = self.w - 2 * S(14) }
        tw:paintTo(bb, px + S(14), ry + math.floor((self.row_h - tw:getSize().h) / 2)); tw:free()
        if i < #self.items then
            bb:paintRect(px + S(12), ry + self.row_h - 1, self.w - S(24), it.sep and S(2) or 1,
                it.sep and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
end

function Drop:onTap(_, ges)
    local gx, gy = ges.pos.x - self.x, ges.pos.y - self.y - S(2)
    UIManager:close(self, "ui")
    if gx < 0 or gx > self.w or gy < 0 then return true end
    local it = self.items[math.floor(gy / self.row_h) + 1]
    if it and it.run then UIManager:nextTick(it.run) end
    return true
end

function Drop:onClose() UIManager:close(self, "ui"); return true end

-- ---------------------------------------------------------------- the Store widget
local Store = InputContainer:extend{
    name = "kinda_store",
    covers_fullscreen = true,
}

function Store:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.pad = math.floor(sw * 0.042)
    self.header_h = math.floor(sh * R(0.07))
    self.footer_h = math.floor(sh * R(0.06))
    self.search_h = S(44)
    self.f_head = Font:getFace("cfont", F(20))
    self.f_label = Font:getFace("cfont", F(16))
    self.f_row = Font:getFace("cfont", F(17))
    self.f_title = face("NotoSerif-Regular.ttf", F(17))
    self.f_title_big = face("NotoSerif-Bold.ttf", F(22))
    self.f_author = face("NotoSerif-Italic.ttf", F(14))
    self.f_body = face("NotoSerif-Regular.ttf", F(14))
    self.stack = {}
    self.covers = {}  -- url@wxh -> blitbuffer
    self.queue = {}   -- covers waiting to download
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then self.key_events = { Back = { { Device.input.group.Back } }, NextPage = { { Device.input.group.PgFwd } }, PrevPage = { { Device.input.group.PgBack } } } end
end

function Store:view() return self.stack[#self.stack] end

function Store:refresh() UIManager:setDirty(self, "ui") end

-- ------------------------------------------------ covers (downloaded lazily)
function Store:cover_bb(url, w, h)
    if not url then return end
    local key = url .. "@" .. w .. "x" .. h
    local bb = self.covers[key]
    if bb then return bb ~= false and bb or nil end
    if not self.queued then self.queued = {} end
    if not self.queued[key] then
        self.queued[key] = true
        self.queue[#self.queue + 1] = { url = url, w = w, h = h, key = key, src = self.src, first = #self.queue == 0 }
        self:pump()
    end
end

function Store:pump()
    if self.pumping or self.closed then return end
    local job = table.remove(self.queue, 1)
    if not job then return end
    self.pumping = true
    local path = cover_cache_path(job.url)
    local cached = lfs.attributes(path, "mode") == "file"
    -- covers on the tablet show at once; downloads get a short pause between them
    -- so page turns stay responsive
    UIManager:scheduleIn(cached and 0.01 or (job.first and 0.3 or 0.1), function()
        self.pumping = false
        if self.closed then return end
        local bb = false
        local ok, err = pcall(function()
            local data = cached and read_file(path)
            if not data or #data == 0 then
                data = job.src and job.src.fetch and job.src.fetch(job.url)
                if not data or #data == 0 then return end
                write_file(path, data)
            end
            local RenderImage = require("ui/renderimage")
            local img = RenderImage:renderImageData(data, #data, false)
            if not img then
                logger.dbg("Kinda store: cover not decoded", job.url, #data)
                os.remove(path)
                return
            end
            local cw, ch = img:getWidth(), img:getHeight()
            local s = math.max(job.w / cw, job.h / ch) -- fill, crop the overflow
            bb = img:scale(math.max(job.w, math.ceil(cw * s)), math.max(job.h, math.ceil(ch * s)))
            img:free()
        end)
        if not ok then logger.dbg("Kinda store cover:", err) end
        self.covers[job.key] = bb
        if bb then self:refresh() end
        self:pump()
    end)
end

function Store:paint_cover(bb, url, x, y, w, h, title)
    local img = self:cover_bb(url, w, h)
    if img then
        bb:blitFrom(img, x, y, math.floor((img:getWidth() - w) / 2), math.floor((img:getHeight() - h) / 2), w, h)
    else
        bb:paintRect(x, y, w, h, Blitbuffer.COLOR_LIGHT_GRAY)
        if title and w > S(40) then
            local tb = TextBoxWidget:new{ text = title, face = Font:getFace("cfont", F(11)),
                width = w - S(8), height = h - S(8), height_overflow_show_ellipsis = true, alignment = "center" }
            tb:paintTo(bb, x + S(4), y + S(4)); tb:free()
        end
    end
    bb:paintBorder(x, y, w, h, 1, Blitbuffer.COLOR_DARK_GRAY)
end

-- ------------------------------------------------ navigation
function Store:push(v)
    v.page = v.page or 1
    self.stack[#self.stack + 1] = v
    self.queue = {}
    self:refresh()
end

function Store:pop()
    if #self.stack > 1 then
        table.remove(self.stack)
        self.queue = {}
        self:refresh()
    else
        M.close()
    end
end

function Store:open_source(src)
    self.src = src
    self.stack = {}
    self.queue = {}
    busy(T(_("Opening %1…"), src.title), function()
        local page, err = src.browse(nil)
        if not page then
            self:push{ kind = "front", title = src.title, items = {}, error = err or _("Couldn't open this catalogue.") }
            return
        end
        if #page.items > 0 or page.can_search == true then
            -- remember it only once it has loaded, so a broken catalogue isn't reopened next time
            -- (a catalogue that only searches has no items but works)
            G_reader_settings:saveSetting("kinda_store_source", src.id)
        else
            page.error = _("This catalogue didn't answer. It may be down, or need a login (tap the title, then Edit). Try again later or pick another catalogue.")
        end
        local v = { kind = "front", title = src.title, items = page.items, next = page.next, error = page.error,
            can_search = src.search ~= nil and (page.can_search ~= false) }
        -- the first folder becomes the cover row at the top, like a Kindle store's featured row
        local first = not page.no_feature and page.items[1]
        if first and first.ref then
            local fp = src.browse(first.ref, first.title)
            if fp and fp.items then
                local books = {}
                for __, it in ipairs(fp.items) do
                    if it.book or it.no_download then books[#books + 1] = it end
                    if #books >= 4 then break end
                end
                if #books > 0 then
                    v.feature = { title = first.title, ref = first.ref, items = books }
                    table.remove(v.items, 1)
                end
            end
        end
        self:push(v)
    end)
end

function Store:open_folder(item)
    local src = self.src
    busy(nil, function()
        local page, err = src.browse(item.ref, item.title)
        if not page then
            if err ~= false then
                UIManager:show(InfoMessage:new{ text = err or _("Couldn't open this section."), timeout = 3 })
            end
            return
        end
        self:push{ kind = "list", title = item.title or page.title, items = page.items, next = page.next,
            facets = page.facets }
    end)
end

function Store:ask_search()
    local src = self.src
    if not (src and src.search) then return end
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        title = T(_("Search %1"), src.title),
        input_hint = _("Title or author"),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Search"), is_enter_default = true, callback = function()
                local q = dialog:getInputText()
                UIManager:close(dialog)
                if not q or q:match("^%s*$") then return end
                busy(_("Searching…"), function()
                    local page, err = src.search(q)
                    if not page then
                        if err ~= false then
                            UIManager:show(InfoMessage:new{ text = err or _("The search failed."), timeout = 3 })
                        end
                        return
                    end
                    self:push{ kind = "list", title = T(_("Results for “%1”"), q), items = page.items, next = page.next,
                        empty = _("No books found. (Some catalogues only allow searching with an account.)") }
                end)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Store:open_book(item)
    local src = self.src
    if src and src.details and not item._detailed then
        busy(nil, function()
            local detailed = src.details(item.book, item)
            if type(detailed) == "table" then
                for k, v in pairs(detailed) do item[k] = v end
                item._detailed = true
            end
            self:push{ kind = "book", title = item.title, item = item }
        end)
        return
    end
    self:push{ kind = "book", title = item.title, item = item }
end

function Store:download(item, acq)
    local src = self.src
    busy(_("Downloading…"), function()
        local dir = download_root(src)
        local path, err
        if src.kind == "opds" then
            path, err = src.download(item.book, dir, acq)
        else
            path, err = src.download(item.book, dir)
        end
        if path and lfs.attributes(path, "mode") == "file" then
            downloaded[book_key(src, item)] = path
            self:refresh()
            local fc = require("apps/filemanager/filemanager").instance
            fc = fc and fc.file_chooser
            if fc then pcall(fc.refreshPath, fc) end
        elseif err then
            UIManager:show(InfoMessage:new{ text = err, timeout = 4 })
        end
    end)
end

function Store:other_formats(item)
    local items = {}
    for __, acq in ipairs(item.book and item.book.formats or {}) do
        items[#items + 1] = { text = Sources.format_name(acq), run = function() self:download(item, acq) end }
    end
    if #items == 0 then return end
    UIManager:show(Drop:new{ items = items, x = self.dimen.w - self.pad - math.floor(self.dimen.w * 0.66),
        y = self.other_rect and (self.other_rect.y + self.other_rect.h) or self.header_h }, "ui")
end

-- ------------------------------------------------ filter, sort, go to page
function Store:can_filter(v)
    if v.kind ~= "list" then return false end
    if v.facets then return true end
    local n = #(v.all or v.items)
    return n > (v.per or 5) * 2
end

local function lower(str)
    local ok, Utf8Proc = pcall(require, "ffi/utf8proc")
    if ok and Utf8Proc.lowercase_dumb then
        local ok2, r = pcall(Utf8Proc.lowercase_dumb, str)
        if ok2 and r then return r end
    end
    return str:lower()
end

-- rebuild v.items from v.all with the current filter text and sort order
function Store:apply_view(v)
    v.all = v.all or v.items
    local out = {}
    local q = v.filter and lower(v.filter)
    for __, it in ipairs(v.all) do
        if not q or lower((it.title or "") .. " " .. (it.author or "")):find(q, 1, true) then
            out[#out + 1] = it
        end
    end
    if v.sort then
        local field = v.sort
        local keyed = {}
        for i, it in ipairs(out) do
            local k = it[field] or ""
            if field == "author" then -- "Jane Austen" sorts under A for Austen
                local last = k:match("([^%s,]+)%s*$")
                if k:find(",") then last = k:match("^([^,]+)") end
                k = last or k
            end
            keyed[i] = { k = lower(k), i = i, it = it }
        end
        table.sort(keyed, function(a, b)
            if a.k ~= b.k then return a.k < b.k end
            return a.i < b.i
        end)
        out = {}
        for i, e in ipairs(keyed) do out[i] = e.it end
    end
    v.items = out
    v.page = 1
    self.queue = {}
    self:refresh()
end

function Store:ask_filter(v)
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        title = _("Find in this list"),
        input = v.filter or "",
        input_hint = _("Part of a title or author"),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Find"), is_enter_default = true, callback = function()
                local q = dialog:getInputText()
                UIManager:close(dialog)
                v.filter = (q and not q:match("^%s*$")) and q or nil
                self:apply_view(v)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Store:filter_menu(v)
    local items = {}
    items[#items + 1] = { text = v.filter and T(_("Find: “%1”…"), v.filter) or _("Find in this list…"),
        run = function() self:ask_filter(v) end }
    if v.filter then
        items[#items + 1] = { text = _("Show all"), run = function() v.filter = nil; self:apply_view(v) end }
    end
    items[#items].sep = true
    local sorts = { { nil, _("Catalogue order") }, { "title", _("Title A–Z") }, { "author", _("Author A–Z") } }
    for __, so in ipairs(sorts) do
        items[#items + 1] = { text = so[2], checked = v.sort == so[1],
            run = function() v.sort = so[1]; self:apply_view(v) end }
    end
    if v.facets then
        items[#items].sep = true
        for __, f in ipairs(v.facets) do
            local label = f.title
            if f.group and f.group ~= "" then label = f.group .. ": " .. f.title end
            items[#items + 1] = { text = label, checked = f.active,
                run = function()
                    if f.active then return end
                    table.remove(self.stack) -- replace this list with the filtered one
                    self:open_folder({ title = v.title, ref = f.ref })
                end }
        end
    end
    local w = math.floor(self.dimen.w * 0.66)
    UIManager:show(Drop:new{ items = items, x = self.dimen.w - self.pad - w, y = self.header_h - S(4) }, "ui")
end

function Store:ask_page(v)
    local pages = v.pages or 1
    if pages <= 1 then return end
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        title = _("Go to page"),
        input_hint = T("1 – %1", pages),
        input_type = "number",
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Go"), is_enter_default = true, callback = function()
                local n = tonumber(dialog:getInputText())
                UIManager:close(dialog)
                if n then self:goto_page(v, math.max(1, math.min(pages, math.floor(n)))) end
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- ------------------------------------------------ catalogue switcher
function Store:switcher()
    local items = {}
    local list = Sources.list()
    local has_zlibrary = false
    for __, s in ipairs(list) do
        if s.id == "zlibrary" then has_zlibrary = true end
        items[#items + 1] = { text = s.title, checked = self.src and s.id == self.src.id,
            run = function() self:open_source(s) end }
    end
    if #items > 0 then items[#items].sep = true end
    items[#items + 1] = { text = _("Add a catalogue…"), run = function() self:edit_catalogue(nil) end }
    if has_zlibrary then
        items[#items + 1] = {
            text = _("Z-Library account…"),
            run = function()
                require("kinda/store/zlibrary_account").show(function() M.refresh_source("zlibrary") end)
            end,
        }
    end
    if self.src and self.src.kind == "opds" then
        items[#items + 1] = { text = T(_("Edit %1…"), self.src.title), run = function() self:edit_catalogue(self.src.index) end }
    end
    UIManager:show(Drop:new{ items = items, x = self.pad, y = self.header_h - S(4) }, "ui")
end

function Store:edit_catalogue(index)
    local MultiInputDialog = require("ui/widget/multiinputdialog")
    local server = index and Sources.servers()[index] or {}
    local dialog
    local buttons = { { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end } }
    if index then
        buttons[#buttons + 1] = { text = _("Delete"), callback = function()
            local ConfirmBox = require("ui/widget/confirmbox")
            UIManager:show(ConfirmBox:new{
                text = T(_("Remove %1 from your catalogues?"), server.title or ""),
                ok_text = _("Remove"),
                ok_callback = function()
                    UIManager:close(dialog)
                    Sources.delete_server(index)
                    local s = Sources.find(nil)
                    if s then self:open_source(s) end
                end,
            })
        end }
    end
    buttons[#buttons + 1] = { text = _("Save"), is_enter_default = true, callback = function()
        local f = dialog:getFields()
        if not f[1] or f[1] == "" or not f[2] or f[2] == "" then
            UIManager:show(InfoMessage:new{ text = _("A catalogue needs a name and an address."), timeout = 3 })
            return
        end
        UIManager:close(dialog)
        local entry = Sources.save_server(index, { title = f[1], url = f[2], username = f[3] or "", password = f[4] or "" })
        for __, s in ipairs(Sources.list()) do
            if s.kind == "opds" and s.server == entry then self:open_source(s); return end
        end
        local s = Sources.find("opds:" .. entry.url)
        if s then self:open_source(s) end
    end }
    dialog = MultiInputDialog:new{
        title = index and _("Edit catalogue") or _("Add a catalogue"),
        fields = {
            { description = _("Name"), text = server.title or "", hint = _("My library") },
            { description = _("Address (OPDS)"), text = server.url or "", hint = "https://example.com/opds" },
            { description = _("Username (optional)"), text = server.username or "", hint = "" },
            { description = _("Password (optional)"), text = server.password or "", hint = "", text_type = "password" },
        },
        buttons = { buttons },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- ------------------------------------------------ layout helpers
-- rows of a list or front page: returns row height and how many fit
function Store:list_metrics(v, top)
    local has_books = false
    for __, it in ipairs(v.items) do if not it.ref then has_books = true; break end end
    local sh = self.dimen.h
    local row_h = has_books and math.floor(sh * R(0.12)) or math.floor(sh * R(0.065))
    local per = math.max(1, math.floor((sh - top - self.footer_h) / row_h))
    return row_h, per, has_books
end

-- ------------------------------------------------ painting
function Store:paint_header(bb, x, y, v)
    local sw = self.dimen.w
    local isz = S(26)
    self.close_x = sw - self.pad - isz
    local ic = IconWidget:new{ icon = "close", width = isz, height = isz }
    ic:paintTo(bb, x + self.close_x, y + math.floor((self.header_h - isz) / 2)); ic:free()
    local tx = x + self.pad
    if #self.stack > 1 then
        local af = Font:getFace("cfont", F(28))
        local __, ah = text_size("‹", af)
        local bw = text(bb, "‹", af, tx, y + math.floor((self.header_h - ah) / 2) - S(2))
        self.back_w = bw + S(18)
        tx = tx + self.back_w
    else
        self.back_w = 0
    end
    local label = v.kind == "front" and (v.title .. "  ▾") or v.title or ""
    local right = self.close_x - S(16)
    self.filter_rect = nil
    if self:can_filter(v) then
        local fl = (v.filter or v.sort) and _("Filter ✓") or _("Filter ▾")
        local ff = Font:getFace("cfont", F(16))
        local fw, fh = text_size(fl, ff, true)
        local fx = right - fw
        text(bb, fl, ff, x + fx, y + math.floor((self.header_h - fh) / 2), nil, true)
        self.filter_rect = Geom:new{ x = fx - S(12), y = 0, w = fw + S(24), h = self.header_h }
        right = fx - S(18)
    end
    local max_w = right - tx
    local __, th = text_size(label, self.f_head, true)
    local w = text(bb, label, self.f_head, tx, y + math.floor((self.header_h - th) / 2), max_w, true)
    self.switch_rect = v.kind == "front" and Geom:new{ x = tx - x, y = 0, w = w + S(20), h = self.header_h } or nil
    bb:paintRect(x, y + self.header_h - S(2), sw, S(2), Blitbuffer.COLOR_BLACK)
end

function Store:paint_footer(bb, x, y, v, pages)
    local fy = y + self.dimen.h - self.footer_h
    self.footer_active = false
    local more = v.next ~= nil
    if pages <= 1 and not more then
        if v.filter then
            local f = Font:getFace("cfont", F(15))
            local label = T(_("%1 found"), #v.items)
            local lw, lh = text_size(label, f)
            text(bb, label, f, x + self.dimen.w - self.pad - lw, fy + math.floor((self.footer_h - lh) / 2))
        end
        return
    end
    self.footer_active = true
    local label = more and T(_("Page %1 of %2+"), v.page, pages) or T(_("Page %1 of %2"), v.page, pages)
    if v.filter then label = T(_("%1 found · "), #v.items) .. label end
    local f = Font:getFace("cfont", F(15))
    local lw, lh = text_size(label, f)
    text(bb, label, f, x + self.dimen.w - self.pad - lw, fy + math.floor((self.footer_h - lh) / 2))
    local af = Font:getFace("cfont", F(26))
    local function arrow(t, ax, on)
        local __, ah = text_size(t, af)
        text(bb, t, af, x + ax, fy + math.floor((self.footer_h - ah) / 2), nil, false,
            on and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_LIGHT_GRAY)
    end
    self.next_x = self.pad + S(60)
    arrow("‹", self.pad, v.page > 1)
    arrow("›", self.next_x, v.page < pages or more)
end

function Store:paint_rows(bb, x, y, v, top)
    local sw = self.dimen.w
    local row_h, per, has_books = self:list_metrics(v, top)
    v.row_h, v.per, v.top = row_h, per, top
    local pages = math.max(1, math.ceil(#v.items / per))
    v.pages = pages
    if #v.items == 0 then
        local tb = TextBoxWidget:new{ text = v.error or v.empty or _("Nothing here."), face = self.f_label,
            width = sw - 2 * self.pad }
        tb:paintTo(bb, x + self.pad, y + top + S(16)); tb:free()
    end
    local first = (v.page - 1) * per
    local ch = row_h - S(16)
    local cw = math.floor(ch * 0.68)
    for i = 1, per do
        local it = v.items[first + i]
        if not it then break end
        local ry = y + top + (i - 1) * row_h
        if it.ref then
            local __, th = text_size(it.title or "", self.f_row)
            text(bb, it.title or "", self.f_row, x + self.pad, ry + math.floor((row_h - th) / 2), sw - 2 * self.pad - S(30))
            local aw, ah = text_size("›", self.f_row)
            text(bb, "›", self.f_row, x + sw - self.pad - aw, ry + math.floor((row_h - ah) / 2))
        else
            self:paint_cover(bb, it.thumb_url or it.cover_url, x + self.pad, ry + S(8), cw, ch, it.title)
            local tx = x + self.pad + cw + S(16)
            local tw = sw - self.pad - (tx - x)
            local max_th = math.floor(row_h * 0.5)
            local title = TextBoxWidget:new{ text = it.title or "", face = self.f_title, width = tw }
            if title:getSize().h > max_th then
                title:free()
                title = TextBoxWidget:new{ text = it.title or "", face = self.f_title, width = tw,
                    height = max_th, height_overflow_show_ellipsis = true }
            end
            local th = title:getSize().h
            local au = it.author and TextWidget:new{ text = it.author, face = self.f_author, max_width = tw }
            local block = th + (au and (S(4) + au:getSize().h) or 0)
            local ty = ry + math.floor((row_h - block) / 2)
            title:paintTo(bb, tx, ty); title:free()
            if au then au:paintTo(bb, tx, ty + th + S(4)); au:free() end
        end
        bb:paintRect(x + self.pad, ry + row_h - 1, sw - 2 * self.pad, 1, Blitbuffer.COLOR_LIGHT_GRAY)
    end
    self:paint_footer(bb, x, y, v, pages)
end

function Store:paint_front(bb, x, y, v)
    local sw = self.dimen.w
    local top = self.header_h + S(10)
    -- search pill
    self.search_rect = nil
    if v.can_search then
        local r = Geom:new{ x = self.pad, y = top, w = sw - 2 * self.pad, h = self.search_h }
        self.search_rect = r
        bb:paintBorder(x + r.x, y + r.y, r.w, r.h, S(2), Blitbuffer.COLOR_BLACK, math.floor(r.h / 2))
        local isz = S(22)
        local icon = IconWidget:new{ icon = "appbar.search", width = isz, height = isz }
        icon:paintTo(bb, x + r.x + S(16), y + r.y + math.floor((r.h - isz) / 2)); icon:free()
        local __, lh = text_size("A", self.f_label)
        text(bb, T(_("Search %1"), v.title), self.f_label, x + r.x + S(16) + isz + S(12),
            y + r.y + math.floor((r.h - lh) / 2), r.w - isz - S(48), false, Blitbuffer.COLOR_DARK_GRAY)
        top = top + self.search_h + S(14)
    end
    -- featured cover row
    self.feature_rects = nil
    if v.feature then
        local ft = v.feature
        local head = ft.title or ""
        local okU, Utf8Proc = pcall(require, "ffi/utf8proc")
        head = (okU and Utf8Proc.uppercase_dumb and Utf8Proc.uppercase_dumb(head) or head:upper()) .. "  ›"
        local __, hh = text_size(head, self.f_label)
        local hw = text(bb, head, self.f_label, x + self.pad, y + top, sw - 2 * self.pad)
        self.feature_head = Geom:new{ x = self.pad, y = top - S(4), w = hw + S(20), h = hh + S(8) }
        top = top + hh + S(10)
        local n, gap = 4, S(12)
        local cw = math.floor((sw - 2 * self.pad - gap * (n - 1)) / n)
        local chh = math.floor(cw * 1.5)
        self.feature_rects = {}
        for i, it in ipairs(ft.items) do
            local cx = self.pad + (i - 1) * (cw + gap)
            self:paint_cover(bb, it.thumb_url or it.cover_url, x + cx, y + top, cw, chh, it.title)
            self.feature_rects[i] = Geom:new{ x = cx, y = top, w = cw, h = chh }
        end
        top = top + chh + S(16)
        bb:paintRect(x + self.pad, y + top - S(8), sw - 2 * self.pad, 1, Blitbuffer.COLOR_DARK_GRAY)
    end
    self:paint_rows(bb, x, y, v, top)
end

function Store:button(bb, x, y, w, h, label, filled)
    local r = math.floor(h / 2)
    if filled then
        bb:paintRoundedRect(x, y, w, h, Blitbuffer.COLOR_BLACK, r)
    else
        bb:paintBorder(x, y, w, h, S(2), Blitbuffer.COLOR_BLACK, r)
    end
    local f = Font:getFace("cfont", F(17))
    local lw, lh = text_size(label, f, true)
    text(bb, label, f, x + math.floor((w - lw) / 2), y + math.floor((h - lh) / 2), w - S(12), true,
        filled and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK)
end

function Store:paint_book(bb, x, y, v)
    local sw, sh = self.dimen.w, self.dimen.h
    local it = v.item
    local top = self.header_h + S(16)
    local cw = math.floor((sw - 2 * self.pad) * 0.4)
    local chh = math.floor(cw * 1.5)
    self:paint_cover(bb, it.thumb_url or it.cover_url, x + self.pad, y + top, cw, chh, it.title)
    local rx = self.pad + cw + S(18)
    local rw = sw - self.pad - rx
    local title = TextBoxWidget:new{ text = it.title or "", face = self.f_title_big, width = rw,
        height = math.floor(chh * 0.45), height_overflow_show_ellipsis = true }
    local full = TextBoxWidget:new{ text = it.title or "", face = self.f_title_big, width = rw }
    local th = math.min(full:getSize().h, title:getSize().h)
    full:free()
    title:paintTo(bb, x + rx, y + top); title:free()
    local ty = top + th + S(8)
    if it.author then
        local __, ah = text(bb, it.author, self.f_author, x + rx, y + ty, rw)
        ty = ty + ah + S(14)
    end
    local formats = it.book and it.book.formats or {}
    local path = downloaded[book_key(self.src, it)]
    if path and lfs.attributes(path, "mode") ~= "file" then path = nil end
    local bh = S(46)
    self.btn_rects = {}
    if path then
        self:button(bb, x + rx, y + ty, rw, bh, _("Read now"), true)
        self.btn_rects.read = Geom:new{ x = rx, y = ty, w = rw, h = bh }
        ty = ty + bh + S(10)
        self:button(bb, x + rx, y + ty, rw, bh, _("Add to Up next"), false)
        self.btn_rects.upnext = Geom:new{ x = rx, y = ty, w = rw, h = bh }
        ty = ty + bh + S(10)
        local f = Font:getFace("cfont", F(13))
        text(bb, T(_("Saved in %1"), path:match("([^/]+)/[^/]+$") or ""), f, x + rx, y + ty, rw, false, Blitbuffer.COLOR_DARK_GRAY)
    elseif it.no_download or (self.src.kind == "opds" and #formats == 0) then
        local tb = TextBoxWidget:new{ text = _("This book can't be downloaded here (it may need borrowing on the catalogue's website)."),
            face = Font:getFace("cfont", F(14)), width = rw }
        tb:paintTo(bb, x + rx, y + ty); tb:free()
    else
        local label = _("Download")
        if formats[1] then label = T(_("Download %1"), (Sources.format_name(formats[1]):gsub(" · .*$", ""))) end
        self:button(bb, x + rx, y + ty, rw, bh, label, true)
        self.btn_rects.download = Geom:new{ x = rx, y = ty, w = rw, h = bh }
        ty = ty + bh + S(12)
        self.other_rect = nil
        if #formats > 1 then
            local f = Font:getFace("cfont", F(15))
            local ow, oh = text(bb, _("Other formats ›"), f, x + rx, y + ty, rw)
            bb:paintRect(x + rx, y + ty + oh, ow, 1, Blitbuffer.COLOR_BLACK)
            self.other_rect = Geom:new{ x = rx - S(6), y = ty - S(8), w = ow + S(16), h = oh + S(16) }
        end
    end
    -- description
    local dy = top + chh + S(22)
    bb:paintRect(x + self.pad, y + dy - S(10), sw - 2 * self.pad, 1, Blitbuffer.COLOR_LIGHT_GRAY)
    if it.summary and it.summary ~= "" then
        local __, hh = text(bb, _("DESCRIPTION"), self.f_label, x + self.pad, y + dy, nil, true)
        dy = dy + hh + S(8)
        local tb = TextBoxWidget:new{ text = it.summary, face = self.f_body, width = sw - 2 * self.pad,
            height = sh - dy - self.pad, height_overflow_show_ellipsis = true }
        tb:paintTo(bb, x + self.pad, y + dy); tb:free()
    end
end

function Store:paintTo(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    local v = self:view()
    if not v then return end
    self:paint_header(bb, x, y, v)
    if v.kind == "front" then self:paint_front(bb, x, y, v)
    elseif v.kind == "list" then self:paint_rows(bb, x, y, v, self.header_h)
    elseif v.kind == "book" then self:paint_book(bb, x, y, v) end
end

-- ------------------------------------------------ input
local function inside(r, p) return r and p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h end

function Store:goto_page(v, p)
    if p < 1 then return end
    if p > (v.pages or 1) then
        if not v.next then return end
        local src = self.src
        busy(nil, function()
            local page = src.browse(v.next, v.title)
            if page and page.items and #page.items > 0 then
                if v.all then -- filtered or sorted: add to the full list, then redo the view
                    for __, it in ipairs(page.items) do v.all[#v.all + 1] = it end
                    local keep = v.page
                    self:apply_view(v)
                    v.page = keep
                else
                    for __, it in ipairs(page.items) do v.items[#v.items + 1] = it end
                end
                v.next = page.next
                v.page = math.min(p, math.ceil(#v.items / (v.per or 1)))
            else
                v.next = nil
            end
            self.queue = {}
            self:refresh()
        end)
        return
    end
    v.page = p
    self.queue = {}
    self:refresh()
end

function Store:onTap(_, ges)
    local p = ges.pos
    local v = self:view()
    if not v then return true end
    if p.y < self.header_h then
        if p.x >= (self.close_x or 0) - S(12) then M.close()
        elseif self.back_w > 0 and p.x < self.pad + self.back_w then self:pop()
        elseif inside(self.switch_rect, p) then self:switcher()
        elseif inside(self.filter_rect, p) then self:filter_menu(v) end
        return true
    end
    if v.kind == "book" then
        local b = self.btn_rects or {}
        if inside(b.download, p) then self:download(v.item)
        elseif inside(b.read, p) then read_now(downloaded[book_key(self.src, v.item)])
        elseif inside(b.upnext, p) then add_to_up_next(downloaded[book_key(self.src, v.item)])
        elseif inside(self.other_rect, p) then self:other_formats(v.item) end
        return true
    end
    if self.footer_active and p.y >= self.dimen.h - self.footer_h then
        if p.x < self.next_x - S(10) then self:goto_page(v, v.page - 1)
        elseif p.x < self.next_x + S(50) then self:goto_page(v, v.page + 1)
        else self:ask_page(v) end
        return true
    end
    if v.kind == "front" then
        if inside(self.search_rect, p) then self:ask_search(); return true end
        if v.feature then
            if inside(self.feature_head, p) then self:open_folder(v.feature); return true end
            for i, r in ipairs(self.feature_rects or {}) do
                if inside(r, p) then self:open_book(v.feature.items[i]); return true end
            end
        end
    end
    if v.row_h and p.y >= v.top then
        local i = math.floor((p.y - v.top) / v.row_h) + 1
        local it = i <= v.per and v.items[(v.page - 1) * v.per + i]
        if it then
            if it.ref then self:open_folder(it) else self:open_book(it) end
        end
    end
    return true
end

function Store:onSwipe(_, ges)
    local v = self:view()
    if not v then return true end
    if ges.direction == "west" and v.kind ~= "book" then self:goto_page(v, v.page + 1)
    elseif ges.direction == "east" then
        if v.kind ~= "book" and v.page > 1 then self:goto_page(v, v.page - 1) else self:pop() end
    end
    return true
end

-- side buttons (page up / page down keys)
function Store:onNextPage()
    local v = self:view()
    if v and v.kind ~= "book" then self:goto_page(v, v.page + 1) end
    return true
end
function Store:onPrevPage()
    local v = self:view()
    if v and v.kind ~= "book" then self:goto_page(v, v.page - 1) end
    return true
end

function Store:onBack() self:pop(); return true end

function Store:onCloseWidget()
    self.closed = true
    for __, bb in pairs(self.covers) do if bb then bb:free() end end
    self.covers, self.queue = {}, {}
    if current == self then current = nil end
end

-- ---------------------------------------------------------------- public
function M.enabled() return require("kinda/settings").get("store") end

function M.close()
    if current then
        local w = current
        current = nil
        UIManager:close(w, "full")
    end
end

function M.refresh_source(id)
    if not current or not current.src then return end
    if id and current.src.id ~= id then return end
    if #current.stack <= 1 then
        current:open_source(current.src)
    else
        current:refresh()
    end
end

function M.show()
    if current then return end
    local NetworkMgr = require("ui/network/manager")
    NetworkMgr:runWhenOnline(function()
        if current then return end
        local ok, w = pcall(Store.new, Store, {})
        if not ok then
            logger.warn("Kinda: store failed:", w)
            return
        end
        current = w
        UIManager:show(w, "full")
        pcall(prune_cover_cache)
        local src = Sources.find(G_reader_settings:readSetting("kinda_store_source"))
        if src then
            w:open_source(src)
        else
            w:push{ kind = "front", title = _("Store"), items = {}, error = _("No catalogues. Tap the title to add one.") }
        end
    end)
end

return M
