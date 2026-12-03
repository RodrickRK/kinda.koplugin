-- Kinda × Goodreads, step 1: import your Goodreads library export.
--   Goodreads → My Books → Import and export → Export library gives
--   goodreads_library_export.csv. Copy it anywhere in your Books or Download
--   folder; Settings → Goodreads → Import finds the newest one.
-- What the import does (the tablet always wins; Goodreads only fills gaps):
--   Want to Read      → added to Up next (unless you've started or finished it)
--   Read              → marked finished, if you've never opened it here
--   Currently Reading → marked reading, if you've never opened it here
--   your stars/review → saved as the book's rating/review, if it has none yet
--   custom shelves    → collections with the same names
-- Goodreads' average rating is kept and shown in the book menu and About.
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local Store = require("kinda/goodreads/store")

local M = {}

local UP_NEXT = "To Be Read"
local MAIN = { ["to-read"] = true, ["read"] = true, ["currently-reading"] = true }

local function info(text, timeout)
    UIManager:show(require("ui/widget/infomessage"):new{ text = text, timeout = timeout })
end

-- ------------------------------------------------------------ finding the export
local function folders()
    local list, seen = {}, {}
    local function add(p)
        if p and not seen[p] and lfs.attributes(p, "mode") == "directory" then seen[p] = true; list[#list + 1] = p end
    end
    add(G_reader_settings:readSetting("home_dir"))
    add(G_reader_settings:readSetting("download_dir"))
    local ok, Device = pcall(require, "device")
    local root = ok and Device.home_dir
    add(root)
    if root then add(root .. "/Download"); add(root .. "/Downloads") end
    add("/sdcard/Download")
    return list
end

--- The newest goodreads_library_export*.csv in your Books/Download folders (two levels deep).
function M.find_export()
    local best, best_t
    local function scan(dir, depth)
        local ok, iter, state = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, state do
            if name:sub(1, 1) ~= "." then
                local p = dir .. "/" .. name
                local attr = lfs.attributes(p)
                if attr and attr.mode == "file" and name:lower():match("^goodreads_library_export.*%.csv$") then
                    if not best_t or attr.modification > best_t then best, best_t = p, attr.modification end
                elseif attr and attr.mode == "directory" and depth < 2 and not name:match("%.sdr$") then
                    scan(p, depth + 1)
                end
            end
        end
    end
    for __, d in ipairs(folders()) do scan(d, 0) end
    return best, best_t
end

-- ------------------------------------------------------------ tablet book details
local function meta(file)
    local m = {}
    local ok, BIM = pcall(require, "bookinfomanager")
    local bi = ok and BIM and BIM.getBookInfo and BIM:getBookInfo(file, false) or nil
    if bi and not bi.ignore_meta then
        m.title, m.authors = bi.title, bi.authors -- (KOReader's cover database keeps no ISBN)
    end
    local DocSettings = require("docsettings")
    if DocSettings:hasSidecarFile(file) and not (m.identifiers and m.title) then
        pcall(function()
            local props = DocSettings:open(file):readSetting("doc_props") or {}
            m.title = m.title or props.title
            m.authors = m.authors or props.authors
            m.identifiers = m.identifiers or props.identifiers
        end)
    end
    if not m.identifiers then -- never opened here: read the ISBN from the EPUB itself
        local okI, ids = pcall(require("kinda/goodreads/match").epub_identifiers, file)
        if okI then m.identifiers = ids end
    end
    if not m.title or m.title == "" then
        local i = require("kinda/data").info(file)
        m.title, m.authors = i.title, m.authors or i.authors
    end
    return m
end

M.meta = meta

local function summary_of(file)
    local DocSettings = require("docsettings")
    if not DocSettings:hasSidecarFile(file) then return nil end
    local s
    pcall(function() s = DocSettings:open(file):readSetting("summary") end)
    return s or {}
end

-- ------------------------------------------------------------ planning and applying
local function in_coll(RC, name, file)
    return RC.coll[name] and RC:isFileInCollection(file, name)
end

--- Work out what an import would change, without changing anything.
local function plan(books)
    local RC = require("readcollection")
    pcall(RC._read, RC)
    local p = { up_next = {}, finished = {}, reading = {}, rated = {}, reviewed = {}, shelved = {},
                new_colls = {}, matched = 0, total = #books }
    for __, b in ipairs(books) do
        local file = b.file
        if file then
            p.matched = p.matched + 1
            local summary = summary_of(file) -- nil: never opened here
            local status = summary and summary.status
            if b.shelf == "to-read" then
                if status ~= "complete" and status ~= "reading" and not in_coll(RC, UP_NEXT, file) then
                    p.up_next[#p.up_next + 1] = b
                end
            elseif b.shelf == "read" then
                if not status then p.finished[#p.finished + 1] = b end
            elseif b.shelf == "currently-reading" then
                if not status then p.reading[#p.reading + 1] = b end
            end
            if b.my_rating > 0 and not (summary and summary.rating) then p.rated[#p.rated + 1] = b end
            if b.review ~= "" and not (summary and summary.note and summary.note ~= "") then
                p.reviewed[#p.reviewed + 1] = b
            end
            for __, s in ipairs(b.shelves) do
                if not MAIN[s] then
                    if not RC.coll[s] then p.new_colls[s] = true end
                    if not in_coll(RC, s, file) then p.shelved[#p.shelved + 1] = { book = b, shelf = s } end
                end
            end
        end
    end
    return p
end

local function apply(p)
    local DocSettings = require("docsettings")
    local filemanagerutil = require("apps/filemanager/filemanagerutil")
    local okBL, BookList = pcall(require, "ui/widget/booklist")
    -- one summary update per book
    local changes = {}
    local function change(b) changes[b.file] = changes[b.file] or {}; return changes[b.file] end
    for __, b in ipairs(p.finished) do change(b).status = "complete" end
    for __, b in ipairs(p.reading) do change(b).status = "reading" end
    for __, b in ipairs(p.rated) do change(b).rating = b.my_rating end
    for __, b in ipairs(p.reviewed) do change(b).note = b.review end
    for file, c in pairs(changes) do
        local ok, err = pcall(function()
            local ds = DocSettings:open(file)
            local summary = ds:readSetting("summary") or {}
            for k, v in pairs(c) do summary[k] = v end
            filemanagerutil.saveSummary(ds, summary)
            if c.status and okBL and BookList.setBookInfoCacheProperty then
                BookList.setBookInfoCacheProperty(file, "status", c.status)
            end
        end)
        if not ok then logger.warn("Kinda Goodreads: couldn't update", file, err) end
    end
    -- collections
    local RC = require("readcollection")
    local touched = {}
    if #p.up_next > 0 then
        if not RC.coll[UP_NEXT] then RC:addCollection(UP_NEXT) end
        local set = {}
        for __, b in ipairs(p.up_next) do set[b.file] = true end
        RC:addItemsMultiple(set, { [UP_NEXT] = true })
        touched[UP_NEXT] = true
    end
    for __, s in ipairs(p.shelved) do
        if not RC.coll[s.shelf] then RC:addCollection(s.shelf) end
        RC:addItemsMultiple({ [s.book.file] = true }, { [s.shelf] = true })
        touched[s.shelf] = true
    end
    if next(touched) then RC:write(touched) end
    local fm = require("apps/filemanager/filemanager").instance
    if fm and fm.file_chooser then pcall(fm.file_chooser.refreshPath, fm.file_chooser) end
    pcall(function() require("kinda/home").refresh() end)
end

local function describe(p)
    local lines = { T(_("%1 of %2 Goodreads books are on this tablet."), p.matched, p.total), "" }
    local function line(list, one, many)
        if #list > 0 then lines[#lines + 1] = "• " .. T(N_(one, many, #list), #list) end
    end
    line(p.up_next, "Add 1 book to Up next", "Add %1 books to Up next")
    line(p.finished, "Mark 1 book finished", "Mark %1 books finished")
    line(p.reading, "Mark 1 book as reading", "Mark %1 books as reading")
    line(p.rated, "Add your rating to 1 book", "Add your ratings to %1 books")
    line(p.reviewed, "Add your review to 1 book", "Add your reviews to %1 books")
    local n_colls = 0
    for __ in pairs(p.new_colls) do n_colls = n_colls + 1 end
    if #p.shelved > 0 then
        lines[#lines + 1] = "• " .. T(N_("Put 1 book on your shelves (collections)",
            "Put %1 books on your shelves (collections)", #p.shelved), #p.shelved)
            .. (n_colls > 0 and (" " .. T(N_("(1 new collection)", "(%1 new collections)", n_colls), n_colls)) or "")
    end
    if #lines == 2 then lines[#lines + 1] = _("Nothing to change: the tablet already has all of it.") end
    lines[#lines + 1] = ""
    lines[#lines + 1] = _("Books you've already started or finished here keep what the tablet says.")
    return table.concat(lines, "\n")
end

--- Import a Goodreads export file (asks before changing anything).
function M.import(path, on_done)
    path = path or M.find_export()
    if not path then
        info(_("No Goodreads export found.\n\nOn Goodreads: My Books → Import and export → Export library. Copy goodreads_library_export.csv into your Books or Download folder, then try again."))
        return
    end
    local books, err = require("kinda/goodreads/csv").read(path)
    if not books then
        info(T(_("Couldn't read %1: %2"), path:match("([^/]+)$"), err))
        return
    end
    local working = require("ui/widget/infomessage"):new{ text = _("Matching your Goodreads books…") }
    UIManager:show(working)
    UIManager:forceRePaint()
    local ok, p = pcall(function()
        local Match = require("kinda/goodreads/match")
        local by_file = Match.run(books, Match.library_files(), meta)
        return { plan = plan(books), by_file = by_file }
    end)
    UIManager:close(working)
    if not ok then
        logger.warn("Kinda Goodreads import:", p)
        info(_("Something went wrong while matching your books."))
        return
    end
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = describe(p.plan),
        ok_text = _("Import"),
        ok_callback = function()
            local byid = {}
            for __, b in ipairs(books) do if b.id then byid[b.id] = b end end
            local ok2, err2 = pcall(apply, p.plan)
            if not ok2 then logger.warn("Kinda Goodreads apply:", err2) end
            Store.save_import(byid, p.by_file, path)
            -- Goodreads already knows these books as they are now: don't export them back
            local files = {}
            for file in pairs(p.by_file) do files[#files + 1] = file end
            pcall(require("kinda/goodreads/export").mark_sent, files)
            local missing = p.plan.total - p.plan.matched
            info(ok2 and T(_("Imported. %1 Goodreads books aren't on this tablet; see them in Settings → Goodreads."), missing)
                or _("Imported, but some books couldn't be updated."), 4)
            if on_done then on_done() end
        end,
    })
end

--- Write the changes CSV and say how to upload it.
function M.export(on_done)
    local ok, path, n = pcall(require("kinda/goodreads/export").write)
    if not ok then
        logger.warn("Kinda Goodreads export:", path)
        info(_("Something went wrong while writing the export."))
    elseif not path then
        info(n == "nothing new" and _("Nothing new to send: Goodreads already has every rating, review and finished book from this tablet.")
            or T(_("Couldn't write the file: %1"), tostring(n)))
    else
        info(T(N_("Saved 1 book to %2\n\nOn goodreads.com: My Books → Import and export → Import books, and choose this file.",
                  "Saved %1 books to %2\n\nOn goodreads.com: My Books → Import and export → Import books, and choose this file.", n),
            n, path:match("([^/]+)$")))
    end
    if on_done then on_done() end
end

-- ------------------------------------------------------------ screens
local function show_unmatched()
    local list = Store.unmatched()
    local shelf_names = { ["to-read"] = _("Want to Read"), ["read"] = _("Read"), ["currently-reading"] = _("Currently Reading") }
    require("kinda/list_page").show{
        title = T(_("Not on this tablet (%1)"), #list),
        empty = _("Every Goodreads book matched a book here."),
        rows = function()
            local rows = {}
            for __, b in ipairs(list) do
                rows[#rows + 1] = { title = b.title, subtitle = b.author,
                    right = shelf_names[b.shelf] or b.shelf }
            end
            return rows
        end,
    }
end

local function ago(t)
    if not t then return _("never") end
    return os.date("%d %b %Y, %H:%M", t)
end

--- Settings → Goodreads
function M.show()
    return require("kinda/list_page").show{
        title = _("Goodreads"),
        rows = function()
            local found = M.find_export()
            local imported = Store.get("imported")
            local n_unmatched = #Store.unmatched()
            return {
                { title = _("Import Goodreads library"),
                  subtitle = found and T(_("Found %1"), found:match("([^/]+)$")) or _("No export file found yet"),
                  right = "›",
                  on_tap = function(__, page) M.import(found, function() page:refresh() end) end },
                { title = _("Last import"), subtitle = ago(imported) },
                { title = _("Not on this tablet"),
                  subtitle = imported and T(N_("1 Goodreads book", "%1 Goodreads books", n_unmatched), n_unmatched) or nil,
                  right = imported and "›" or nil,
                  on_tap = imported and function() show_unmatched() end or nil },
                { title = _("Export to Goodreads"),
                  subtitle = (function()
                      local okC, ch = pcall(require("kinda/goodreads/export").changes)
                      local n = okC and #ch or 0
                      return n > 0 and T(N_("1 book changed since the last export", "%1 books changed since the last export", n), n)
                          or _("Nothing new to send")
                  end)(),
                  right = "›",
                  on_tap = function(__, page) M.export(function() page:refresh() end) end },
                { title = _("Last export"), subtitle = ago(Store.get("exported")) },
                { title = _("Profile number"),
                  subtitle = require("kinda/goodreads/want").profile() or _("Not set: needed for Want to Read sync"),
                  right = "›",
                  on_tap = function(__, page) require("kinda/goodreads/want").set_profile(function() page:refresh() end) end },
                { title = _("Sync Want to Read"),
                  subtitle = (function()
                      local t = Store.get("want_synced")
                      if not t then return _("Daily when Wi-Fi is on, or tap to sync now") end
                      local n = #(Store.get("want") or {})
                      return T(N_("%2 · 1 book", "%2 · %1 books", n), n, ago(t))
                  end)(),
                  right = "›",
                  on_tap = function(__, page) require("kinda/goodreads/want").sync_now(function() page:refresh() end) end },
                { title = _("How to get the export file"), right = "?",
                  on_tap = function()
                      info(_("1. On your phone or computer, open goodreads.com → My Books → Import and export.\n2. Tap Export library and download goodreads_library_export.csv.\n3. Copy it into your Books or Download folder on this tablet.\n4. Come back here and tap Import.\n\nRe-export and import again any time; nothing you did on the tablet is undone."))
                  end },
            }
        end,
    }
end

-- ------------------------------------------------------------ ratings for other screens
--- Goodreads average rating and your rating for a book: avg (number or nil), mine (1..5 or nil).
function M.ratings(file)
    local b = Store.for_file(file)
    local mine
    local s = summary_of(file)
    if s and tonumber(s.rating) and tonumber(s.rating) > 0 then mine = tonumber(s.rating) end
    if not mine and b and b.my_rating and b.my_rating > 0 then mine = b.my_rating end
    return b and b.avg_rating or nil, mine, b
end

function M.stars(n)
    n = math.max(0, math.min(5, math.floor((n or 0) + 0.5)))
    return string.rep("★", n) .. string.rep("☆", 5 - n)
end

--- One line for the book menu: "Goodreads ★ 4.21 · You ★★★★☆", or nil.
function M.rating_line(file)
    local ok, avg, mine = pcall(M.ratings, file)
    if not ok then return nil end
    local parts = {}
    if avg then parts[#parts + 1] = T(_("Goodreads ★ %1"), string.format("%.2f", avg)) end
    if mine then parts[#parts + 1] = T(_("You %1"), M.stars(mine)) end
    return #parts > 0 and table.concat(parts, " · ") or nil
end

--- About this book: add Goodreads rows (average rating, shelves) to KOReader's page.
function M.install()
    pcall(function() require("kinda/goodreads/want").register() end) -- Store wishlist
    local okB, BookInfo = pcall(require, "apps/filemanager/filemanagerbookinfo")
    local okK, KeyValuePage = pcall(require, "ui/widget/keyvaluepage")
    if not (okB and okK) or M._installed then return end
    M._installed = true
    local current -- the book being shown
    local orig_show = BookInfo.show
    BookInfo.show = function(self, dsf, ...)
        if type(dsf) == "string" then current = dsf
        elseif type(dsf) == "table" and dsf.readSetting then current = dsf:readSetting("doc_path") end
        if not current and self.ui and self.ui.document then current = self.ui.document.file end
        local ok, r = pcall(orig_show, self, dsf, ...)
        current = nil
        if not ok then error(r, 0) end
        return r
    end
    local orig_init = KeyValuePage.init
    KeyValuePage.init = function(self, ...)
        if current and self.title == BookInfo.title and type(self.kv_pairs) == "table" then
            pcall(function()
                local b = Store.for_file(current)
                if not b then return end
                local rows = {}
                if b.avg_rating then
                    rows[#rows + 1] = { _("Goodreads rating:"), M.stars(b.avg_rating) .. "  " .. string.format("%.2f", b.avg_rating) }
                end
                local names = { ["to-read"] = _("Want to Read"), ["read"] = _("Read"), ["currently-reading"] = _("Currently Reading") }
                local shelves = { names[b.shelf] or b.shelf }
                for __, sh in ipairs(b.shelves or {}) do
                    if not MAIN[sh] then shelves[#shelves + 1] = sh end
                end
                rows[#rows + 1] = { _("Goodreads shelves:"), table.concat(shelves, ", ") }
                if b.date_read and b.date_read ~= "" then rows[#rows + 1] = { _("Read on Goodreads:"), b.date_read } end
                -- after KOReader's "Review:" row (or at the end)
                local at = #self.kv_pairs + 1
                for i, kv in ipairs(self.kv_pairs) do
                    if type(kv) == "table" and kv[1] == _("Review:") then at = i + 1 end
                end
                for k, row in ipairs(rows) do table.insert(self.kv_pairs, at + k - 1, row) end
            end)
        end
        return orig_init(self, ...)
    end
end

return M
