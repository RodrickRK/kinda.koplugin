-- Want to Read sync (Goodreads' public shelf widget) and the Store wishlist.
--   * Sync: books on your Want to Read shelf that are on the tablet go to Up
--     next (once: if you take one out of Up next, a later sync won't put it
--     back); the rest become the wishlist.
--   * Wishlist: "Goodreads: Want to Read" in the Store's catalogue switcher.
--     Download on a wishlist book searches your OPDS catalogues for it.
--   * Runs when you tap Sync now, and quietly once a day when Wi-Fi is
--     already on (it never turns Wi-Fi on).
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template
local logger = require("logger")

local Store = require("kinda/goodreads/store")
local Match = require("kinda/goodreads/match")
local Widget = require("kinda/goodreads/widget")

local M = {}

local UP_NEXT = "To Be Read"
local DAY = 20 * 3600 -- "once a day", with some slack

local function save(key, value)
    local s = Store.settings()
    s:saveSetting(key, value)
    s:flush()
end

function M.profile() return Store.get("profile") end

-- title and authors only (no ISBN: the widget has none), from the cover database
local function light_meta(file)
    local ok, BIM = pcall(require, "bookinfomanager")
    local bi = ok and BIM and BIM.getBookInfo and BIM:getBookInfo(file, false) or nil
    if bi and not bi.ignore_meta and bi.title and bi.title ~= "" then
        return { title = bi.title, authors = bi.authors }
    end
    local i = require("kinda/data").info(file)
    return { title = i.title, authors = i.authors }
end

--- Download the shelf and apply it. Returns a result table, or nil and an error code.
function M.sync()
    local id = M.profile()
    if not id then return nil, "no_profile" end
    local list, err = Widget.fetch(id)
    if not list then return nil, err end
    -- pair with the tablet's books
    local books = {}
    for i, w in ipairs(list) do
        books[i] = { id = "w" .. i, title = w.title, author = w.author, additional = "", shelves = {},
                     cover = w.cover, rating = w.rating }
    end
    Match.run(books, Match.library_files(), light_meta)
    -- Up next, once per book
    local RC = require("readcollection")
    pcall(RC._read, RC)
    local added_before = Store.get("want_added") or {}
    local add = {}
    for __, b in ipairs(books) do
        if b.file and not added_before[b.file] then
            local __p, status = require("kinda/data").book_state(b.file)
            local in_up_next = RC.coll[UP_NEXT] and RC:isFileInCollection(b.file, UP_NEXT)
            if status ~= "complete" and status ~= "reading" and not in_up_next then add[b.file] = true end
            added_before[b.file] = true -- even if it was already there: never re-add after you remove it
        end
    end
    local n_added = 0
    for __ in pairs(add) do n_added = n_added + 1 end
    if n_added > 0 then
        if not RC.coll[UP_NEXT] then RC:addCollection(UP_NEXT) end
        RC:addItemsMultiple(add, { [UP_NEXT] = true })
        RC:write({ [UP_NEXT] = true })
    end
    -- keep the shelf for the wishlist
    local want = {}
    local missing = 0
    for __, b in ipairs(books) do
        want[#want + 1] = { title = b.title, author = b.author, cover = b.cover, file = b.file }
        if not b.file then missing = missing + 1 end
    end
    save("want_added", added_before)
    save("want", want)
    save("want_synced", os.time())
    if n_added > 0 then
        local fm = require("apps/filemanager/filemanager").instance
        if fm and fm.file_chooser then pcall(fm.file_chooser.refreshPath, fm.file_chooser) end
        pcall(function() require("kinda/home").refresh() end)
    end
    return { total = #books, added = n_added, missing = missing }
end

local function message(r, err)
    if r then
        local lines = { T(N_("1 book on your Want to Read shelf.", "%1 books on your Want to Read shelf.", r.total), r.total) }
        if r.added > 0 then lines[#lines + 1] = T(N_("Added 1 to Up next.", "Added %1 to Up next.", r.added), r.added) end
        if r.missing > 0 then
            lines[#lines + 1] = T(N_("1 isn't on this tablet: see Store → Goodreads: Want to Read.",
                "%1 aren't on this tablet: see Store → Goodreads: Want to Read.", r.missing), r.missing)
        end
        if r.total >= Widget.MAX then lines[#lines + 1] = T(_("(Goodreads only shares your %1 most recent.)"), Widget.MAX) end
        return table.concat(lines, "\n")
    end
    if err == "no_profile" then return _("Set your Goodreads profile number first.") end
    if err == "wrong_id" then return _("Goodreads doesn't know that profile number.") end
    return T(_("Couldn't reach Goodreads (%1). Check Wi-Fi and try again."), tostring(err))
end

--- Sync now, with a message (Settings → Goodreads).
function M.sync_now(on_done)
    local NetworkMgr = require("ui/network/manager")
    local function run()
        local working = require("ui/widget/infomessage"):new{ text = _("Syncing Want to Read…") }
        UIManager:show(working)
        UIManager:forceRePaint()
        local ok, r, err = pcall(M.sync)
        UIManager:close(working)
        if not ok then logger.warn("Kinda Goodreads sync:", r); r, err = nil, "error" end
        if r and r.total == 0 then
            UIManager:show(require("ui/widget/infomessage"):new{
                text = _("Goodreads shared no Want to Read books. Is your profile public, and is the shelf empty?") })
        else
            UIManager:show(require("ui/widget/infomessage"):new{ text = message(r, err) })
        end
        if on_done then on_done() end
    end
    if NetworkMgr.runWhenOnline then NetworkMgr:runWhenOnline(run) else run() end
end

--- Ask for the profile number and check it.
function M.set_profile(on_done)
    require("kinda/list_page").ask(_("Goodreads profile number"), M.profile() or "", _("Save"), function(text)
        local id = text:match("user/show/(%d+)") or text:match("^(%d+)")
        if not id then
            UIManager:show(require("ui/widget/infomessage"):new{
                text = _("Type just the number from your profile link, e.g. 12345678 from goodreads.com/user/show/12345678-name.") })
            return
        end
        save("profile", id)
        M.sync_now(on_done)
    end, _("The number in your Goodreads profile link: goodreads.com/user/show/12345678-name"))
end

local function online()
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if not ok then return false end
    if NetworkMgr.isOnline then return NetworkMgr:isOnline() end
    return NetworkMgr.isConnected and NetworkMgr:isConnected()
end

--- The quiet daily sync: only with a profile number, only when Wi-Fi is already on.
local scheduled = false
local function due()
    -- a day since the last success, and an hour since the last try (so failures don't retry constantly)
    return os.time() - (Store.get("want_synced") or 0) >= DAY
        and os.time() - (Store.get("want_tried") or 0) >= 3600
end

function M.maybe_sync()
    if scheduled or not M.profile() or not due() then return end
    scheduled = true
    UIManager:scheduleIn(5, function()
        scheduled = false
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance or not online() or not due() then return end -- not while reading
        save("want_tried", os.time())
        local ok, r = pcall(M.sync)
        if not ok then logger.warn("Kinda Goodreads daily sync:", r); return end
        if r and r.added > 0 then
            UIManager:show(require("ui/widget/notification"):new{
                text = T(N_("Goodreads: 1 book added to Up next", "Goodreads: %1 books added to Up next", r.added), r.added) })
        end
    end)
end

-- ------------------------------------------------------------ the Store wishlist
local keys_cache, keys_time
function M.forget_library() keys_cache = nil end

local function on_tablet_keys()
    if keys_cache and os.time() - keys_time < 120 then return keys_cache end
    local keys = {}
    for __, f in ipairs(Match.library_files()) do
        local m = light_meta(f)
        keys[Match.title_key(m.title)] = true
    end
    keys_cache, keys_time = keys, os.time()
    return keys
end

--- Want to Read books that aren't on the tablet: from the last sync and the last import.
function M.wishlist()
    local have = on_tablet_keys()
    local out, seen = {}, {}
    local avg = {}
    for __, b in pairs(Store.get("books") or {}) do -- the export knows average ratings
        avg[Match.title_key(b.title)] = b.avg_rating
    end
    local function add(title, author, cover)
        local key = Match.title_key(title)
        if key == "" or seen[key] or have[key] then return end
        seen[key] = true
        out[#out + 1] = { title = title, author = author, cover = cover, avg = avg[key] }
    end
    for __, w in ipairs(Store.get("want") or {}) do add(w.title, w.author, w.cover) end
    for __, b in pairs(Store.get("books") or {}) do
        if b.shelf == "to-read" and not b.file then add(b.title, b.author, nil) end
    end
    return out
end

local function clean_title(t) return ((t or ""):gsub("%s*%b()%s*$", "")) end

local function page_of(list, title)
    local items = {}
    for __, w in ipairs(list) do
        local summary = _("On your Goodreads Want to Read shelf.")
        if w.avg then summary = summary .. " " .. T(_("Goodreads average ★ %1."), string.format("%.2f", w.avg)) end
        summary = summary .. "\n\n" .. _("Download lets you pick one of your catalogues to search for this book.")
        items[#items + 1] = {
            title = clean_title(w.title), author = w.author, summary = summary,
            cover_url = Widget.sized(w.cover, 475), thumb_url = Widget.sized(w.cover, 160),
            book = w,
        }
    end
    return { title = title, items = items }
end

local function info(text, timeout)
    UIManager:show(require("ui/widget/infomessage"):new{ text = text, timeout = timeout })
end

-- show what a catalogue has for a wishlist book; tap one to download it
local function show_results(w, dir, src, items)
    local want_key = Match.title_key(w.title)
    table.sort(items, function(x, y) -- exact title matches first
        local xe, ye = Match.title_key(x.title) == want_key, Match.title_key(y.title) == want_key
        if xe ~= ye then return xe end
        return false
    end)
    require("kinda/list_page").show{
        title = T(_("%1 in %2"), clean_title(w.title), src.title),
        rows = function()
            local rows = {}
            for __, it in ipairs(items) do
                rows[#rows + 1] = { title = it.title, subtitle = it.author, right = _("Get"),
                    on_tap = function(__, page)
                        local working = require("ui/widget/infomessage"):new{ text = _("Downloading…") }
                        UIManager:show(working)
                        UIManager:forceRePaint()
                        local ok, path, err = pcall(src.download, it.book, dir)
                        UIManager:close(working)
                        if not (ok and path) then
                            info(T(_("Couldn't download it: %1"), tostring(ok and err or path)), 4)
                            return
                        end
                        page:close()
                        local fm = require("apps/filemanager/filemanager").instance
                        if fm and fm.file_chooser then pcall(fm.file_chooser.refreshPath, fm.file_chooser) end
                        M.forget_library()
                        UIManager:show(require("ui/widget/confirmbox"):new{
                            text = T(_("Downloaded %1."), it.title),
                            ok_text = _("Read now"), cancel_text = _("Done"),
                            ok_callback = function()
                                pcall(function() require("kinda/store/ui").close() end)
                                pcall(function() require("kinda/home").close() end)
                                require("apps/filemanager/filemanagerutil").openFile(fm, path)
                            end,
                        })
                    end }
            end
            return rows
        end,
    }
end

local function search_in(w, dir, src)
    local working = require("ui/widget/infomessage"):new{ text = T(_("Searching %1…"), src.title) }
    UIManager:show(working)
    UIManager:forceRePaint()
    local ok, page, err = pcall(src.search, clean_title(w.title))
    UIManager:close(working)
    if ok and not page and err == _("This catalogue can't be searched.") then
        -- only known once the catalogue has been opened: leave it out of the list from now on
        local no = Store.get("no_search") or {}
        no[src.id] = true
        local st = Store.settings()
        st:saveSetting("no_search", no)
        st:flush()
    end
    local items = {}
    for __, it in ipairs(ok and page and page.items or {}) do
        if it.book then items[#items + 1] = it end
    end
    if #items == 0 then
        info(ok and page and T(_("%1 has nothing called \"%2\"."), src.title, clean_title(w.title))
            or T(_("Couldn't search %1: %2"), src.title, tostring(ok and err or page)), 4)
        return
    end
    show_results(w, dir, src, items)
end

-- Download on a wishlist book: pick a catalogue to search (your OPDS catalogues only)
local function download(w, dir)
    local list = {}
    local no = Store.get("no_search") or {}
    for __, src in ipairs(require("kinda/store/sources").list()) do
        if src.kind == "opds" and src.search and not no[src.id] then
            list[#list + 1] = { text = src.title, run = function() search_in(w, dir, src) end }
        end
    end
    if #list == 0 then return nil, _("You have no catalogues that can search. Add one in the Store.") end
    UIManager:nextTick(function()
        require("kinda/popup").show(list, { title = T(_("Find \"%1\" in…"), clean_title(w.title)) })
    end)
    return nil -- the Store shows nothing more; the popup takes over
end

local source -- registered once
function M.register()
    if source then return end
    source = {
        id = "kinda_goodreads_want",
        title = _("Goodreads: Want to Read"),
        browse = function()
            local list = M.wishlist()
            if #list == 0 then
                return nil, _("Nothing here yet. Set your Goodreads profile number in Settings → Goodreads and tap Sync, or import your Goodreads export.")
            end
            return page_of(list, _("Want to Read"))
        end,
        search = function(q)
            local qk = Match.title_key(q)
            if qk == "" then qk = (q or ""):lower() end
            local list = {}
            for __, w in ipairs(M.wishlist()) do
                if Match.title_key(w.title):find(qk, 1, true) or (w.author or ""):lower():find(q:lower(), 1, true) then
                    list[#list + 1] = w
                end
            end
            return page_of(list, T(_("Results for \"%1\""), q))
        end,
        download = download,
        fetch = function(url) return Widget.get(url) end,
    }
    _G.KindaStoreSources = rawget(_G, "KindaStoreSources") or {}
    table.insert(_G.KindaStoreSources, source)
end

return M
