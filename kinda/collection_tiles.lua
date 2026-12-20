-- Kinda collection tiles: KOReader's collections shown in the Library, the
-- Kindle way.
--   * FILTER → Collections: only collection tiles, under a
--     "Showing: Collections ✕" bar.
--   * Tapping a tile lists that collection's books in the same grid
--     ("Showing: Mystery ✕"); ✕ goes back to the collections, then to ALL.
--   * "Show collections in ALL" (Settings): the tiles also sit above the books.
--   * Holding a tile (or its ⋮) opens Kinda's collection menu.
-- The view isn't remembered: the Library always reopens on ALL.
-- "To Be Read" isn't shown (Home shows it as Up next).
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local UIManager = require("ui/uimanager")
local Settings = require("kinda/settings")

local M = {}

local UP_NEXT = "To Be Read"
local PREFIX = "kinda-collection:" -- item paths of collection tiles (never a real file)

-- nil (books), { kind = "list" } (all collections) or { kind = "one", name = … }
local view = nil

local shown_titles = {} -- every tile's name, so all tiles share one font size
local font_cache = {}

local function strip_slash(p) return (p and p ~= "/") and (p:gsub("/+$", "")) or p end
local function home() return require("kinda/home_folder").get() end
local function Colls() return require("kinda/collections") end

local function fm()
    local FileManager = require("apps/filemanager/filemanager")
    return FileManager.instance
end

function M.active() return view ~= nil end
function M.view() return view end

--- "Collections", or the open collection's name (for the "Showing:" bar).
function M.label()
    if not view then return nil end
    if view.kind == "list" then return _("Collections") end
    return Colls().display_name(view.name)
end

local function existing_files(name)
    local out = {}
    for __, f in ipairs(Colls().files(name)) do
        if lfs.attributes(f, "mode") == "file" then out[#out + 1] = f end
    end
    return out
end

-- ---------------------------------------------------------------- changing view
local function refresh(reinit)
    local f = fm()
    if not (f and f.file_chooser) then return end
    local h = home()
    if reinit and f.reinit then
        -- the title bar grows or shrinks for the "Showing:" bar
        local ok, err = pcall(f.reinit, f, h or f.file_chooser.path)
        if ok then return end
        logger.warn("Kinda collections: reinit:", err)
    end
    local fc = f.file_chooser
    if fc.clearSortingCache then pcall(fc.clearSortingCache, fc) end
    if h and fc.path ~= h then fc:changeToPath(h) else fc:refreshPath() end
    pcall(function() require("kinda/library_header").rebuild() end)
end

local function set_view(v)
    local had = view ~= nil
    view = v
    local f = fm()
    if f and f.file_chooser then f.file_chooser.path_items = f.file_chooser.path_items or {} end
    if f and f.file_chooser and f.file_chooser.path then
        -- start each view on its first page
        f.file_chooser.path_items[f.file_chooser.path] = nil
    end
    refresh(had ~= (view ~= nil))
end

function M.show_list()
    if Colls().supported() then set_view({ kind = "list" }) end
end
function M.open(name) set_view({ kind = "one", name = name }) end

--- ✕: one collection → all collections → books.
function M.back()
    if view and view.kind == "one" then M.show_list() else M.leave() end
end

--- Back to the books (ALL), with no refresh if already there.
function M.leave()
    if view then set_view(nil) end
end

--- Forget the view without refreshing (the Library is closing or reopening).
function M.reset() view = nil end

-- ---------------------------------------------------------------- tiles as list items
local function tile_items()
    local rc = require("readcollection")
    local fav = rc.default_collection_name
    local names = {}
    for __, name in ipairs(Colls().names()) do
        if name ~= UP_NEXT then names[#names + 1] = name end
    end
    -- Favorites first, then A–Z
    table.sort(names, function(a, b)
        if a == fav then return b ~= fav end
        if b == fav then return false end
        local da, db = Colls().display_name(a):lower(), Colls().display_name(b):lower()
        if da ~= db then return da < db end
        return a < b
    end)
    local items = {}
    shown_titles = {}
    for __, name in ipairs(names) do shown_titles[#shown_titles + 1] = Colls().display_name(name) end
    for __, name in ipairs(names) do
        local n = #existing_files(name)
        local star = name == fav
        local shown = Colls().display_name(name)
        items[#items + 1] = {
            text = (star and "★ " or "") .. shown,
            path = PREFIX .. name,
            attr = { mode = "directory" },
            mandatory = T(N_("1 book", "%1 books", n), n),
            kinda_collection = name,
            kinda_count = n,
            kinda_star = star,
            kinda_title = shown,
        }
    end
    return items
end

-- The tiles, or nil if they can't be built (an unexpected KOReader version):
-- never let them break the Library, which opens at startup.
local warned = false
local pending_tiles = nil -- built by getList, used by genItemTable
local function safe_tile_items()
    if not Colls().supported() then return nil end
    local ok, res = pcall(tile_items)
    if ok then return res end
    logger.warn("Kinda collection tiles:", res)
    if not warned then
        warned = true
        UIManager:nextTick(function()
            UIManager:show(require("ui/widget/infomessage"):new{
                text = _("Kinda couldn't show your collections here. Showing all books instead."),
                timeout = 4,
            })
        end)
    end
    return nil
end

local function in_library_home(chooser, path)
    if not require("kinda/not_books").is_library(chooser) then return false end
    local h = home()
    return h ~= nil and path ~= nil and strip_slash(path) == h
end

local function status_filter_on()
    local FileChooser = require("ui/widget/filechooser")
    local st = FileChooser.show_filter and FileChooser.show_filter.status
    return type(st) == "table" and next(st) ~= nil
end

-- ---------------------------------------------------------------- cover grid tile
local Tile -- a widget class, built once
local function tile_class()
    if Tile then return Tile end
    local Blitbuffer = require("ffi/blitbuffer")
    local Font = require("ui/font")
    local Geom = require("ui/geometry")
    local IconWidget = require("ui/widget/iconwidget")
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local TextWidget = require("ui/widget/textwidget")
    local Widget = require("ui/widget/widget")
    local Screen = require("device").screen
    local S = function(v) return Screen:scaleBySize(v) end

    Tile = Widget:extend{ cell_w = 0, cell_h = 0, title = "", count = 0, star = false }

    function Tile:init()
        self.dimen = Geom:new{ w = self.cell_w, h = self.cell_h }
        -- a book-shaped (2:3) card, as big as the cell allows (like the covers)
        local w = math.min(self.cell_w - S(4), math.floor((self.cell_h - S(4)) * 2 / 3))
        local h = math.min(self.cell_h - S(4), math.floor(w * 3 / 2))
        self.w, self.h = w, h
        self.strip_h = math.floor(h * 0.27)
        -- one size for every tile: as big as fits, but no word breaks in the middle
        local text_w = w - S(16)
        local key = text_w .. "|" .. table.concat(shown_titles, "\0")
        local fsize = font_cache[key]
        if not fsize then
            fsize = math.max(11, math.min(22, math.floor(w / 6.5)))
            local words = {}
            for __, t in ipairs(shown_titles) do for word in t:gmatch("%S+") do words[#words + 1] = word end end
            for word in self.title:gmatch("%S+") do words[#words + 1] = word end
            while fsize > 11 do
                local widest = 0
                for __, word in ipairs(words) do
                    local tw = TextWidget:new{ text = word, face = Font:getFace("cfont", fsize), bold = true }
                    widest = math.max(widest, tw:getSize().w)
                    tw:free()
                end
                if widest <= text_w then break end
                fsize = fsize - 1
            end
            font_cache = { [key] = fsize }
        end
        self.name = TextBoxWidget:new{
            text = self.title,
            face = Font:getFace("cfont", fsize),
            bold = true,
            alignment = "center",
            width = text_w,
            height = math.floor((h - self.strip_h) * 0.55),
            height_adjust = true,
            height_overflow_show_ellipsis = true,
            bgcolor = Blitbuffer.COLOR_LIGHT_GRAY,
        }
        self.badge_d = math.max(S(18), math.floor(w * 0.16))
        self.badge_text = TextWidget:new{
            text = tostring(self.count),
            face = Font:getFace("cfont", math.max(10, math.floor(self.badge_d * 0.42))),
            bold = true,
            fgcolor = Blitbuffer.COLOR_WHITE,
            bgcolor = Blitbuffer.COLOR_BLACK,
        }
        if self.star then
            local sz = math.floor(self.strip_h * 0.42)
            self.star_icon = IconWidget:new{ icon = "star.full", width = sz, height = sz }
        end
    end

    function Tile:getSize() return self.dimen end

    function Tile:paintTo(bb, x, y)
        self.dimen.x, self.dimen.y = x, y
        local w, h = self.w, self.h
        local x0 = x + math.floor((self.cell_w - w) / 2)
        local y0 = y + math.floor((self.cell_h - h) / 2)
        local b = math.max(1, S(1.5))
        -- card: white strip on top, grey body, black border
        bb:paintRect(x0, y0, w, h, Blitbuffer.COLOR_WHITE)
        bb:paintRect(x0, y0 + self.strip_h, w, h - self.strip_h, Blitbuffer.COLOR_LIGHT_GRAY)
        bb:paintBorder(x0, y0, w, h, b, Blitbuffer.COLOR_BLACK)
        -- folder icon (filled, Kindle style), top left
        local fw = math.floor(self.strip_h * 0.55)
        local fh = math.floor(fw * 0.72)
        local fx = x0 + math.floor(w * 0.09)
        local fy = y0 + math.floor((self.strip_h - fh) / 2)
        local tab_w, tab_h = math.floor(fw * 0.42), math.max(2, math.floor(fh * 0.18))
        bb:paintRect(fx, fy, tab_w, tab_h + 1, Blitbuffer.COLOR_BLACK)
        bb:paintRect(fx, fy + tab_h, fw, fh - tab_h, Blitbuffer.COLOR_BLACK)
        bb:paintRect(fx + math.max(1, S(1)), fy + tab_h + math.max(1, math.floor(fh * 0.22)),
            fw - math.max(1, S(1)), math.max(1, S(1)), Blitbuffer.COLOR_WHITE)
        -- ★ (Favorites), top right
        if self.star_icon then
            local sz = self.star_icon:getSize()
            self.star_icon:paintTo(bb, x0 + w - math.floor(w * 0.09) - sz.w,
                y0 + math.floor((self.strip_h - sz.h) / 2))
        end
        -- name, centred near the top of the grey body
        local ns = self.name:getSize()
        self.name:paintTo(bb, x0 + math.floor((w - ns.w) / 2), y0 + self.strip_h + math.floor(h * 0.08))
        -- count badge, bottom left
        local d = self.badge_d
        local bx = x0 + math.floor(w * 0.06)
        local by = y0 + h - d - math.floor(w * 0.06)
        bb:paintRoundedRect(bx, by, d, d, Blitbuffer.COLOR_BLACK, math.floor(d / 2))
        local ts = self.badge_text:getSize()
        self.badge_text:paintTo(bb, bx + math.floor((d - ts.w) / 2), by + math.floor((d - ts.h) / 2))
        -- ⋮, bottom right
        local dot = math.max(2, math.floor(d * 0.18))
        local cx = x0 + w - math.floor(w * 0.09) - math.floor(dot / 2)
        local cy = by + math.floor(d / 2)
        for i = -1, 1 do
            bb:paintBorder(cx - math.floor(dot / 2), cy + i * math.floor(dot * 1.7) - math.floor(dot / 2),
                dot, dot, math.max(1, math.floor(dot / 3)), Blitbuffer.COLOR_BLACK)
        end
    end

    function Tile:free()
        if self.name then self.name:free() end
        if self.badge_text then self.badge_text:free() end
        if self.star_icon then self.star_icon:free() end
    end

    return Tile
end

local function hook_tiles()
    local ok, MosaicMenu = pcall(require, "mosaicmenu")
    if not ok or type(MosaicMenu) ~= "table" then return false end
    local Item = require("kinda/covers").find_item_class(MosaicMenu)
    if not (Item and Item.update) then return false end
    if Item._kinda_collection_tiles then return true end
    Item._kinda_collection_tiles = true
    local orig_update = Item.update
    Item.update = function(self, ...)
        local e = self.entry
        if not (e and e.kinda_collection) then return orig_update(self, ...) end
        -- a user patch (folder covers…) may fail on our made-up path: our tile still shows
        local ok_u, r = pcall(orig_update, self, ...)
        if not ok_u then
            logger.warn("Kinda collection tile: cover grid update failed:", r)
            r = nil
            self.is_directory = true -- so the cover grid doesn't look for a book cover
            if not self._underline_container then
                local Geom = require("ui/geometry")
                local UnderlineContainer = require("ui/widget/container/underlinecontainer")
                self.underline_h = self.underline_h or 1
                self._underline_container = UnderlineContainer:new{
                    vertical_align = "top", padding = 0, linesize = self.underline_h,
                    dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height },
                }
                self[1] = self._underline_container
            end
        end
        if self._underline_container then
            local ok2, err = pcall(function()
                local old = self._underline_container[1]
                self._underline_container[1] = tile_class():new{
                    cell_w = self.width, cell_h = self.height,
                    title = e.kinda_title or e.kinda_collection, count = e.kinda_count or 0, star = e.kinda_star,
                }
                if old and old.free then old:free() end
            end)
            if not ok2 then logger.warn("Kinda collection tile:", err) end
        end
        return r
    end
    return true
end

-- ---------------------------------------------------------------- hooks
local installed = false
function M.install()
    if installed then return end
    local ok, FileChooser = pcall(require, "ui/widget/filechooser")
    if not (ok and FileChooser and FileChooser.getList and FileChooser.genItemTable) then return end
    installed = true

    -- a collection's books (or nothing, for the tiles-only view) instead of the folder
    local orig_list = FileChooser.getList
    FileChooser.getList = function(self, path, collate)
        if not (view and in_library_home(self, path)) then return orig_list(self, path, collate) end
        if view.kind == "list" then
            pending_tiles = safe_tile_items()
            if pending_tiles then return {}, {}, true end
            view = nil -- can't show them: back to the books
            return orig_list(self, path, collate)
        end
        local ok_f, in_coll = pcall(existing_files, view.name)
        if not ok_f then
            logger.warn("Kinda collection books:", in_coll)
            view = nil
            return orig_list(self, path, collate)
        end
        local files = {}
        for __, f in ipairs(in_coll) do
            local dir, name = f:match("^(.*)/([^/]+)$")
            if name and self:show_file(name, f) then
                local item = true
                if collate then item = self:getListItem(dir, name, f, lfs.attributes(f) or {}, collate) end
                files[#files + 1] = item
            end
        end
        return {}, files, true -- (newer KOReader: "the folder was readable")
    end

    local orig_gen = FileChooser.genItemTable
    FileChooser.genItemTable = function(self, dirs, files, path)
        local items = orig_gen(self, dirs, files, path)
        if not in_library_home(self, path) then return items end
        if view and view.kind == "list" then
            local tiles = pending_tiles or safe_tile_items() or {}
            pending_tiles = nil
            return tiles
        end
        if view and view.kind == "one" then
            local out = {}
            for __, it in ipairs(items) do if not it.is_go_up then out[#out + 1] = it end end
            if Settings.get("collection_order") then
                local rank = {}
                for i, f in ipairs(Colls().files(view.name)) do rank[f] = i end
                table.sort(out, function(a, b)
                    return (rank[a.path] or math.huge) < (rank[b.path] or math.huge)
                end)
            end
            return out
        end
        -- ALL with "Show collections in ALL": tiles above the books
        if Settings.get("library_collections_in_all") and not status_filter_on() and Colls().supported() then
            local tiles = safe_tile_items() or {}
            local at = 1
            while items[at] and (items[at].is_go_up or items[at].path == (path or "") .. "/.") do at = at + 1 end
            for i = #tiles, 1, -1 do table.insert(items, at, tiles[i]) end
        end
        return items
    end

    local orig_select = FileChooser.onMenuSelect
    FileChooser.onMenuSelect = function(self, item)
        if item and item.kinda_collection then
            M.open(item.kinda_collection)
            return true
        end
        return orig_select(self, item)
    end

    local orig_hold = FileChooser.onMenuHold
    FileChooser.onMenuHold = function(self, item)
        if item and item.kinda_collection then
            local name = item.kinda_collection
            Colls().menu(name, { refresh = function()
                -- renamed or deleted: the open collection may be gone
                if view and view.kind == "one" and not require("readcollection").coll[view.name] then
                    view = { kind = "list" }
                end
                refresh(false)
            end }, M.open)
            return true
        end
        return orig_hold(self, item)
    end

    -- the Library always reopens on ALL
    local ok_fm, FileManager = pcall(require, "apps/filemanager/filemanager")
    if ok_fm and FileManager and FileManager.onCloseWidget then
        local orig_close = FileManager.onCloseWidget
        FileManager.onCloseWidget = function(self, ...)
            view = nil
            return orig_close(self, ...)
        end
    end

    -- cover tiles: the cover browser may load after us; try again when the Library opens
    if not hook_tiles() then UIManager:nextTick(hook_tiles) end
end

function M.ensure_hooks() return hook_tiles() end

return M
