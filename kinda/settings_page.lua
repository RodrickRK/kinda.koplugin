-- Kinda Settings: a Kindle-like list of categories that replaces KOReader's tabbed menu.
-- Each category mixes Kinda's own switches (kinda/menu_items.lua) with KOReader's
-- live menu entries, under small headings, with rarely used ones in "More…".
-- KOReader's entries run exactly as in its own menu. "All settings" opens
-- KOReader's original menu.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local logger = require("logger")
local T = require("ffi/util").template

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}
local current

-- ---------------------------------------------------------------- KOReader menu access
local function koreader_menu()
    local ReaderUI = require("apps/reader/readerui")
    local FileManager = require("apps/filemanager/filemanager")
    local ui = ReaderUI.instance or FileManager.instance
    local menu = ui and ui.menu
    if menu and menu.tab_item_table == nil and menu.setUpdateItemTable then
        -- KOReader builds this once per menu instance (its sorter consumes the input)
        menu:setUpdateItemTable()
    end
    return menu, ui
end

local function in_book()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance ~= nil and ReaderUI.instance.document ~= nil
end

local function index_items(tabs)
    local index = {}
    local function walk(list)
        for __, item in ipairs(list) do
            if type(item) == "table" then
                if item.id and not index[item.id] then index[item.id] = item end
                if type(item.sub_item_table) == "table" then walk(item.sub_item_table) end
            end
        end
    end
    for __, tab in ipairs(tabs or {}) do
        -- top-level tabs keep their order id ("typeset", "search", "tools", ...)
        if tab.id and not index[tab.id] then index[tab.id] = tab end
        walk(tab)
    end
    return index
end

-- ---------------------------------------------------------------- categories
-- A category is a list of parts:
--   { h = "HOME" }                 a small grey heading
--   "kinda:<name>"                 one of Kinda's entries (kinda/menu_items.lua)
--   "<id>"  /  "<id>/*"            a KOReader menu entry / the entries inside it
--   { group = title, parts }       a row that opens its own page with those parts
--   { more = parts }               the "More…" row at the bottom
--   { note = text }                a grey line that does nothing
--   { book = parts, else_note }    parts shown only while a book is open
-- KOReader entries come from its live menu, so they run exactly as there. An
-- entry appears once: whatever an earlier part placed is skipped later on.
local function wifi_state()
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if not ok then return nil end
    local on = NetworkMgr.isWifiOn and NetworkMgr:isWifiOn()
    return on and _("On") or _("Off")
end

local CATEGORIES = {
    { key = "wifi", title = _("Wi-Fi and Sync"), icon = "wifi", value = wifi_state,
      parts = { "network/*", "progress_sync", "cloud_storage", "cloudstorage", "calibre" } },
    { key = "library", title = _("Home and Library"), icon = "appbar.filebrowser",
      summary = _("Folders, collections, covers"),
      parts = {
          { h = _("HOME") }, "kinda:home", "kinda:home_back_exits", "kinda:navbar",
          { h = _("LIBRARY") }, "kinda:library_folders", "kinda:library_flat",
          "kinda:library_collections_in_all", "kinda:library_header", "kinda:book_menu",
          "filemanager_display_mode",
          { h = _("COVERS") }, "kinda:library_covers_fill",
          { more = { "kinda:hide_helper_files", "kinda:hide_dictionaries", "filemanager_settings/*",
                     "history", "open_last_document", "favorites", "collections", "bookmark_browser" } },
      } },
    { key = "reading", title = _("Reading"), icon = "appbar.textsize",
      summary = _("Toolbar, fonts, stats"),
      parts = {
          { h = _("KINDA") }, "kinda:toolbar", "kinda:reader_gestures", "kinda:same_layout",
          "kinda:kindle_font", "kinda:before_you_go",
          { h = _("THIS BOOK") },
          { book = { { group = _("Fonts and layout"), parts = { "typeset/*" } }, "page_turns", "status_bar" },
            else_note = _("Open a book to change its fonts and layout") },
          { h = _("STATS") }, "kinda:reading_stats",
          { more = { "document/*", "navigation/*" } },
      } },
    { key = "screen", title = _("Screen and Light"), icon = "appbar.contrast",
      summary = _("Dark mode, lock screen"),
      parts = {
          { h = _("DISPLAY") }, "frontlight", "night_mode", "kinda:ui_size", "screen_rotation", "screen_eink_opt",
          { h = _("CONTROL CENTRE") }, "kinda:control_centre", "kinda:control_centre_brightness",
          { h = _("LOCK SCREEN") }, "kinda:lock_screen", "kinda:lock_screen_clock", "kinda:preview_lock_screen",
          "screensaver", "coverimage",
          { more = { "screen/*" } },
      } },
    { key = "store", title = _("Store and Goodreads"), icon = "star.full",
      summary = _("Book sources, your shelves"),
      parts = { "kinda:store", "kinda:store_zlibrary", "kinda:store_annas", "kinda:zlibrary_account",
                "kinda:goodreads" } },
    { key = "device", title = _("Device"), icon = "appbar.settings",
      summary = _("Language, gestures, power"),
      parts = {
          { h = _("LANGUAGE AND KEYBOARD") }, "language", "keyboard_layout", "external_keyboard",
          { h = _("GESTURES") }, { group = _("Taps and gestures"), parts = { "taps_and_gestures/*" } },
          { h = _("POWER AND SLEEP") }, "autosuspend", "autoshutdown", "autostandby", "device_status_alarm",
          { more = { "device/*", "help", "exit_menu" } },
      } },
    { key = "tools", title = _("Tools"), icon = "appbar.tools",
      summary = _("Plugins, dictionary, statistics"),
      parts = { "kinda:plugin_store",
                { group = _("Dictionary and Wikipedia"), parts = { "search/*" } },
                "tools/*" } },
    { key = "about", title = _("About Kinda"), icon = "appbar.menu", value = function()
          local ok, U = pcall(require, "kinda/updater")
          return ok and U.current_version and U.current_version() or nil
      end,
      parts = { "kinda:check_updates", "kinda:auto_update_check", "kinda:settings_page" } },
    { key = "all", title = _("All settings"), icon = "appbar.menu", summary = _("KOReader's full menu"), all = true },
}

local function heading(text) return { text = text, kinda_heading = true } end

-- KOReader's names that don't read well out of their own menu
local RENAME = {
    filebrowser_settings = _("File browser settings"),
    night_mode = _("Dark mode"),
    screen_eink_opt = _("Refresh and e-ink"),
}

local function renamed(item)
    local name = item.id and RENAME[item.id]
    if not name then return item end
    -- a stand-in with the new name; everything else is the original entry
    return setmetatable({ text = name, text_func = false }, { __index = item })
end

--- Turns a category's parts into menu entries (Kinda's and KOReader's).
local function build(parts, index, seen)
    local MI = require("kinda/menu_items")
    local out = {}
    local function add(item)
        if item and not seen[item] and (item.text or item.text_func) then
            seen[item] = true
            out[#out + 1] = renamed(item)
        end
    end
    local function add_parts(list)
        for __, part in ipairs(list) do
            if type(part) == "string" then
                local name = part:match("^kinda:(.+)$")
                if name then
                    add(MI.get(name))
                else
                    local id, all = part:match("^(.-)(/%*)$")
                    id = id or part
                    local src = index[id]
                    if src then
                        if all then
                            for __, item in ipairs(src.sub_item_table or src) do
                                if type(item) == "table" then add(item) end
                            end
                        else
                            add(src)
                        end
                    end
                end
            elseif part.h then
                out[#out + 1] = heading(part.h)
            elseif part.note then
                out[#out + 1] = { text = part.note, enabled = false }
            elseif part.book then
                if in_book() then add_parts(part.book)
                elseif part.else_note then out[#out + 1] = { text = part.else_note, enabled = false } end
            elseif part.group then
                local sub = build(part.parts, index, seen)
                if #sub > 0 then out[#out + 1] = { text = part.group, sub_item_table = sub } end
            elseif part.more then
                local sub = build(part.more, index, seen)
                if #sub > 0 then out[#out + 1] = { text = _("More…"), sub_item_table = sub, kinda_more = true } end
            end
        end
    end
    add_parts(parts)
    -- drop headings with nothing under them
    local clean = {}
    for i, item in ipairs(out) do
        local nxt = out[i + 1]
        if not (item.kinda_heading and (not nxt or nxt.kinda_heading or nxt.kinda_more)) then
            clean[#clean + 1] = item
        end
    end
    return clean
end

local function collect(cat)
    local menu = koreader_menu()
    local index = index_items(menu and menu.tab_item_table)
    -- Kinda's own entries are placed first everywhere, so KOReader's "X/*" lists
    -- never repeat what a heading already shows
    local seen = {}
    for __, other in ipairs(CATEGORIES) do
        if other ~= cat and other.parts then
            -- entries named outright in another category stay there, not in a "/*" list here
            for __, part in ipairs(other.parts) do
                if type(part) == "string" and not part:find("/%*$") and not part:find("^kinda:") and index[part] then
                    seen[index[part]] = true
                end
            end
        end
    end
    return build(cat.parts, index, seen)
end

-- ---------------------------------------------------------------- inner pages
-- A Kindle-style list of KOReader menu entries:  ‹ Title  then one row per entry
-- (switch for on/off entries, ✓ for choices, › for submenus). Entries run exactly
-- as KOReader's own menu runs them; this page stands in for KOReader's TouchMenu
-- (updateItems / closeMenu / backToUpperMenu) so their callbacks work unchanged.
local ListPage = InputContainer:extend{
    name = "kinda_settings_list",
    covers_fullscreen = true,
    title = "",
    item_table = nil,
}

local open_pages = {}

local function item_text(item)
    local ok, t = pcall(function() return item.text_func and item.text_func() or item.text end)
    t = ok and t or item.text
    return type(t) == "string" and t or ""
end

local function item_enabled(item)
    if item.enabled_func then
        local ok, v = pcall(item.enabled_func)
        return not ok or v ~= false
    end
    return item.enabled ~= false
end

local function item_checked(item)
    if item.checked_func then
        local ok, v = pcall(item.checked_func)
        return ok and v and true or false
    end
    if item.checked ~= nil then return item.checked and true or false end
    return nil -- not a checkable entry
end

local function item_sub(item)
    if item.sub_item_table_func then
        local ok, t = pcall(item.sub_item_table_func)
        return ok and t or nil
    end
    return item.sub_item_table
end

function ListPage:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.pad = math.floor(sw * 0.042)
    self.header_h = math.floor(sh * R(0.07))
    self.footer_h = math.floor(sh * R(0.06))
    self.row_h = math.floor(sh * R(0.075))
    self.per_page = math.max(1, math.floor((sh - self.header_h - self.footer_h) / self.row_h))
    self.page = 1
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Hold = { GestureRange:new{ ges = "hold", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then self.key_events = { Back = { { Device.input.group.Back } }, NextPage = { { Device.input.group.PgFwd } }, PrevPage = { { Device.input.group.PgBack } } } end
    self:filter()
end

function ListPage:filter()
    local list = {}
    for __, item in ipairs(self.item_table or {}) do
        if type(item) == "table" and (item.text or item.text_func) then
            -- a heading never sits alone at the bottom of a page
            if item.kinda_heading and #list % self.per_page == self.per_page - 1 then
                list[#list + 1] = { kinda_spacer = true }
            end
            list[#list + 1] = item
        end
    end
    self.items = list
    self.pages = math.max(1, math.ceil(#list / self.per_page))
    if self.page > self.pages then self.page = self.pages end
end

-- TouchMenu stand-ins used by KOReader's menu callbacks
function ListPage:updateItems()
    self:filter()
    UIManager:setDirty(self, "ui")
end
function ListPage:closeMenu() M.close_all() end
function ListPage:onClose() M.close_all(); return true end
function ListPage:backToUpperMenu() self:close() end
function ListPage:onInput(input)
    InputContainer.onInput(self, input)
end

local function paint_switch(bb, x, cy, on)
    local w, h = S(42), S(24)
    local y = cy - math.floor(h / 2)
    if on then
        bb:paintRoundedRect(x, y, w, h, Blitbuffer.COLOR_BLACK, math.floor(h / 2))
        local k = h - S(6)
        bb:paintRoundedRect(x + w - k - S(3), y + S(3), k, k, Blitbuffer.COLOR_WHITE, math.floor(k / 2))
    else
        bb:paintBorder(x, y, w, h, S(2), Blitbuffer.COLOR_BLACK, math.floor(h / 2))
        local k = h - S(10)
        bb:paintRoundedRect(x + S(5), y + S(5), k, k, Blitbuffer.COLOR_BLACK, math.floor(k / 2))
    end
    return w
end

function ListPage:paintTo(bb, x, y)
    local sw, sh = self.dimen.w, self.dimen.h
    bb:paintRect(x, y, sw, sh, Blitbuffer.COLOR_WHITE)
    -- header:  ‹ Title                       ✕
    local hf = Font:getFace("cfont", F(20))
    -- titles like "Interface size: Large" follow changes made on this page
    if self.parent_item and self.parent_item.text_func then self.title = item_text(self.parent_item) end
    local t = TextWidget:new{ text = "‹  " .. self.title, face = hf, bold = true,
        max_width = sw - 2 * self.pad - S(60) }
    t:paintTo(bb, x + self.pad, y + math.floor((self.header_h - t:getSize().h) / 2)); t:free()
    local isz = S(26)
    self.close_x = sw - self.pad - isz
    local ic = IconWidget:new{ icon = "close", width = isz, height = isz }
    ic:paintTo(bb, x + self.close_x, y + math.floor((self.header_h - isz) / 2)); ic:free()
    bb:paintRect(x, y + self.header_h - S(2), sw, S(2), Blitbuffer.COLOR_BLACK)
    -- rows
    local f = Font:getFace("cfont", F(17))
    local first = (self.page - 1) * self.per_page
    for i = 1, self.per_page do
        local item = self.items[first + i]
        if not item then break end
        local ry = y + self.header_h + (i - 1) * self.row_h
        local cy = ry + math.floor(self.row_h / 2)
        if item.kinda_spacer then goto continue end
        if item.kinda_heading then
            local hw = TextWidget:new{ text = item.text, face = Font:getFace("cfont", F(13)), bold = true,
                fgcolor = Blitbuffer.COLOR_DARK_GRAY, max_width = sw - 2 * self.pad }
            hw:paintTo(bb, x + self.pad, ry + self.row_h - hw:getSize().h - S(8)); hw:free()
            goto continue
        end
        local enabled = item_enabled(item)
        local color = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY
        local right = x + sw - self.pad
        local sub = item.sub_item_table or item.sub_item_table_func
        local checked = item_checked(item)
        if sub or item.kinda_opens then
            local chev = TextWidget:new{ text = "›", face = Font:getFace("cfont", F(24)), fgcolor = color }
            right = right - chev:getSize().w
            chev:paintTo(bb, right, cy - math.floor(chev:getSize().h / 2)); chev:free()
        end
        if checked ~= nil and not sub then
            if item.radio then
                if checked then
                    local ck = TextWidget:new{ text = "✓", face = Font:getFace("cfont", F(20)), bold = true }
                    right = right - ck:getSize().w
                    ck:paintTo(bb, right, cy - math.floor(ck:getSize().h / 2)); ck:free()
                end
            else
                right = right - S(42)
                paint_switch(bb, right, cy, checked)
            end
        elseif checked and sub then
            -- submenu that is also "on" (e.g. Notifications): small dot before ›
            bb:paintRoundedRect(right - S(16), cy - S(4), S(8), S(8), Blitbuffer.COLOR_BLACK, S(4))
            right = right - S(16)
        end
        local tw = TextWidget:new{ text = item_text(item), face = f, fgcolor = color,
            max_width = right - S(16) - (x + self.pad) }
        tw:paintTo(bb, x + self.pad, cy - math.floor(tw:getSize().h / 2)); tw:free()
        bb:paintRect(x + self.pad, ry + self.row_h - 1, sw - 2 * self.pad, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        ::continue::
    end
    -- footer: page n of m
    if self.pages > 1 then
        local fy = y + sh - self.footer_h
        local pf = Font:getFace("cfont", F(15))
        local pt = TextWidget:new{ text = T(_("Page %1 of %2"), self.page, self.pages), face = pf }
        pt:paintTo(bb, x + sw - self.pad - pt:getSize().w, fy + math.floor((self.footer_h - pt:getSize().h) / 2))
        local prev = TextWidget:new{ text = "‹", face = Font:getFace("cfont", F(26)), fgcolor =
            self.page > 1 and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_LIGHT_GRAY }
        local nxt = TextWidget:new{ text = "›", face = Font:getFace("cfont", F(26)), fgcolor =
            self.page < self.pages and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_LIGHT_GRAY }
        local py = fy + math.floor((self.footer_h - prev:getSize().h) / 2)
        prev:paintTo(bb, x + self.pad, py)
        nxt:paintTo(bb, x + self.pad + S(60), py)
        self.prev_x, self.next_x = self.pad, self.pad + S(60)
        pt:free(); prev:free(); nxt:free()
    end
end

function ListPage:item_at(pos)
    local py = pos.y - self.header_h
    if py < 0 then return end
    local i = math.floor(py / self.row_h) + 1
    if i > self.per_page then return end
    return self.items[(self.page - 1) * self.per_page + i]
end

-- side buttons (page up / page down keys)
function ListPage:onNextPage() self:goto_page(self.page + 1); return true end
function ListPage:onPrevPage() self:goto_page(self.page - 1); return true end

function ListPage:goto_page(p)
    p = math.max(1, math.min(self.pages, p))
    if p ~= self.page then self.page = p; UIManager:setDirty(self, "ui") end
end

function ListPage:onTap(_, ges)
    local pos = ges.pos
    if pos.y < self.header_h then
        if pos.x >= self.close_x - S(12) then M.close_all() else self:close() end
        return true
    end
    if self.pages > 1 and pos.y >= self.dimen.h - self.footer_h then
        if pos.x < self.next_x - S(10) then self:goto_page(self.page - 1)
        elseif pos.x < self.next_x + S(50) then self:goto_page(self.page + 1) end
        return true
    end
    local item = self:item_at(pos)
    if not item or item.kinda_heading or item.kinda_spacer or not item_enabled(item) then return true end
    if item.tap_input or item.tap_input_func then
        if not item.keep_menu_open then M.close_all() end
        self:onInput(item.tap_input or item.tap_input_func())
        return true
    end
    local sub = item_sub(item)
    if sub then
        if #sub > 0 then M.open_list(item_text(item), sub, item) end
        return true
    end
    local callback = item.callback_func and item.callback_func() or item.callback
    if callback then
        -- a KOReader entry that expects more of its menu than this page has
        -- must not take KOReader down
        local ok, err = pcall(callback, self)
        if not ok then
            logger.warn("Kinda settings: entry failed:", err)
            return true
        end
        if item.checked or item.checked_func then
            if not (item.check_callback_updates_menu or item.check_callback_closes_menu) then self:updateItems() end
        elseif not item.keep_menu_open then
            M.close_all()
        end
    end
    return true
end

function ListPage:onHold(_, ges)
    local item = self:item_at(ges.pos)
    if not item or item.kinda_heading or item.kinda_spacer then return true end
    if item.hold_input or item.hold_input_func then
        if item.hold_keep_menu_open == false then M.close_all() end
        self:onInput(item.hold_input or item.hold_input_func())
        return true
    end
    local hold = item.hold_callback_func and item.hold_callback_func() or item.hold_callback
    if hold then
        if item.hold_keep_menu_open == false then M.close_all() end
        hold(self, item)
        return true
    end
    local help = item.help_text_func and item.help_text_func(self) or item.help_text
    if help then
        UIManager:show(require("ui/widget/infomessage"):new{ text = help })
    end
    return true
end

function ListPage:onSwipe(_, ges)
    if ges.direction == "west" then self:goto_page(self.page + 1)
    elseif ges.direction == "east" then self:goto_page(self.page - 1) end
    return true
end

function ListPage:onBack() self:close(); return true end

function ListPage:close()
    for i = #open_pages, 1, -1 do
        if open_pages[i] == self then table.remove(open_pages, i) end
    end
    UIManager:close(self, "ui")
    if current then UIManager:setDirty(current, "ui") end
end

function M.open_list(title, items, parent_item)
    -- the menus above this one, as KOReader's TouchMenu keeps them (Profiles reads it)
    local up = open_pages[#open_pages]
    local stack = {}
    if up then
        for __, t in ipairs(up.item_table_stack or {}) do stack[#stack + 1] = t end
        stack[#stack + 1] = up.item_table
    end
    local page = ListPage:new{ title = title, item_table = items, parent_item = parent_item,
        item_table_stack = stack }
    open_pages[#open_pages + 1] = page
    UIManager:show(page, "ui")
end

local function open_items(title, _icon, items)
    if #items == 0 then return end
    M.open_list(title, items)
end

function M.close_all()
    for i = #open_pages, 1, -1 do UIManager:close(open_pages[i]) end
    open_pages = {}
    if current then current:close() end
end

local function open_all()
    local menu = koreader_menu()
    if current then current:close() end
    if menu and menu.onShowMenu then menu:onShowMenu() end
end

-- ---------------------------------------------------------------- search
local function all_items()
    local menu = koreader_menu()
    local out, seen = {}, {}
    local function walk(list, path)
        for _, item in ipairs(list) do
            if type(item) == "table" and not seen[item] then
                seen[item] = true
                local ok, text = pcall(function() return item.text_func and item.text_func() or item.text end)
                text = ok and text or item.text
                if type(text) == "string" and text ~= "" then
                    out[#out + 1] = { item = item, text = text }
                end
                if type(item.sub_item_table) == "table" then walk(item.sub_item_table) end
            end
        end
    end
    walk(require("kinda/menu_items").tools_menu())
    for _, tab in ipairs(menu and menu.tab_item_table or {}) do walk(tab) end
    return out
end

local function search()
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        title = _("Search settings"),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Search"), is_enter_default = true, callback = function()
                local q = (dialog:getInputText() or ""):lower()
                UIManager:close(dialog)
                if q == "" then return end
                local found = {}
                for _, e in ipairs(all_items()) do
                    if e.text:lower():find(q, 1, true) then
                        found[#found + 1] = e.item
                        if #found >= 40 then break end
                    end
                end
                if #found == 0 then
                    local InfoMessage = require("ui/widget/infomessage")
                    UIManager:show(InfoMessage:new{ text = _("No settings found."), timeout = 2 })
                else
                    open_items(_("Search"), "appbar.search", found)
                end
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- ---------------------------------------------------------------- page widget
local Page = InputContainer:extend{
    name = "kinda_settings",
    covers_fullscreen = true,
}

function Page:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.pad = math.floor(sw * 0.042)
    self.header_h = math.floor(sh * R(0.07))
    self.row_h = math.floor(sh * R(0.085))
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    if Device:hasKeys() then self.key_events = { Close = { { Device.input.group.Back } }, NextPage = { { Device.input.group.PgFwd } }, PrevPage = { { Device.input.group.PgBack } } } end
    self.rows = {}
    local reading
    for __, r in ipairs(CATEGORIES) do
        if r.all or #collect(r) > 0 then
            if r.key == "reading" and in_book() then reading = r else self.rows[#self.rows + 1] = r end
        end
    end
    -- inside a book, Reading comes first
    if reading then table.insert(self.rows, 1, reading) end
    -- bigger interface sizes: rows shrink just enough to keep every row on screen
    local fit = math.floor((sh - self.header_h - S(8)) / math.max(1, #self.rows))
    self.row_h = math.min(self.row_h, fit)
end

function Page:paintTo(bb, x, y)
    local sw = self.dimen.w
    bb:paintRect(x, y, sw, self.dimen.h, Blitbuffer.COLOR_WHITE)
    -- header: Settings ... search  ✕
    local hf = Font:getFace("cfont", F(20))
    local t = TextWidget:new{ text = _("Settings"), face = hf, bold = true }
    t:paintTo(bb, x + self.pad, y + math.floor((self.header_h - t:getSize().h) / 2)); t:free()
    local isz = S(26)
    local iy = y + math.floor((self.header_h - isz) / 2)
    self.close_x = sw - self.pad - isz
    self.search_x = self.close_x - isz - S(28)
    local ic = IconWidget:new{ icon = "close", width = isz, height = isz }
    ic:paintTo(bb, x + self.close_x, iy); ic:free()
    ic = IconWidget:new{ icon = "appbar.search", width = isz, height = isz }
    ic:paintTo(bb, x + self.search_x, iy); ic:free()
    bb:paintRect(x, y + self.header_h - S(2), sw, S(2), Blitbuffer.COLOR_BLACK)
    -- rows
    local tf = Font:getFace("cfont", F(18))
    local sf = Font:getFace("cfont", F(13))
    local risz = S(24)
    for i, r in ipairs(self.rows) do
        local ry = y + self.header_h + (i - 1) * self.row_h
        local cy = ry + math.floor(self.row_h / 2)
        ic = IconWidget:new{ icon = r.icon, width = risz, height = risz }
        ic:paintTo(bb, x + self.pad, cy - math.floor(risz / 2)); ic:free()
        local tx = x + self.pad + risz + S(16)
        local title = TextWidget:new{ text = r.title, face = tf, bold = true }
        local th = title:getSize().h
        title:paintTo(bb, tx, cy - math.floor(th / 2))
        local after = tx + title:getSize().w + S(12)
        title:free()
        -- chevron
        local chev = TextWidget:new{ text = "›", face = Font:getFace("cfont", F(24)) }
        local chev_x = x + sw - self.pad - chev:getSize().w
        chev:paintTo(bb, chev_x, cy - math.floor(chev:getSize().h / 2)); chev:free()
        local value = r.value and r.value()
        if value then
            local v = TextWidget:new{ text = value, face = sf, fgcolor = Blitbuffer.COLOR_DARK_GRAY }
            v:paintTo(bb, chev_x - S(12) - v:getSize().w, cy - math.floor(v:getSize().h / 2)); v:free()
        elseif r.summary then
            local s = TextWidget:new{ text = r.summary, face = sf, max_width = chev_x - S(12) - after }
            s:paintTo(bb, after, cy - math.floor(s:getSize().h / 2) + S(1)); s:free()
        end
        if i < #self.rows then
            bb:paintRect(x + self.pad, ry + self.row_h - 1, sw - 2 * self.pad, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
end

function Page:onTap(_, ges)
    local px, py = ges.pos.x, ges.pos.y
    if py < self.header_h then
        if px >= self.close_x - S(12) then self:close()
        elseif px >= self.search_x - S(12) then search() end
        return true
    end
    local i = math.floor((py - self.header_h) / self.row_h) + 1
    local r = self.rows[i]
    if not r then return true end
    if r.all then
        open_all()
    else
        open_items(r.title, r.icon, collect(r))
    end
    return true
end

function Page:onClose() self:close(); return true end
-- one page only: keep the side buttons from turning the Library hidden underneath
function Page:onNextPage() return true end
function Page:onPrevPage() return true end

function Page:close()
    if current == self then current = nil end
    UIManager:close(self, "full")
end

function Page:onCloseWidget()
    if current == self then current = nil end
    -- switches that need a restart: ask once, now Settings is closed
    UIManager:nextTick(function() require("kinda/menu_items").flush_restart() end)
end

-- ---------------------------------------------------------------- public
function M.show()
    if current then return true end
    local ok, page = pcall(Page.new, Page, {})
    if not ok then
        logger.warn("Kinda: settings page failed:", page)
        return false
    end
    current = page
    UIManager:show(page, "full")
    return true
end

function M.is_shown() return current ~= nil end

--- KOReader's menu gestures (tap/swipe at the top of the Library) open Kinda Settings.
function M.install()
    local FileManagerMenu = require("apps/filemanager/filemanagermenu")
    local orig_tap = FileManagerMenu.onTapShowMenu
    FileManagerMenu.onTapShowMenu = function(self, ges, ...)
        if require("kinda/settings").get("settings_page") and self.activation_menu ~= "swipe" then
            if M.show() then return true end
        end
        return orig_tap(self, ges, ...)
    end
    local orig_swipe = FileManagerMenu.onSwipeShowMenu
    FileManagerMenu.onSwipeShowMenu = function(self, ges, ...)
        if require("kinda/settings").get("settings_page") and self.activation_menu ~= "tap"
                and ges and ges.direction == "south" then
            if M.show() then return true end
        end
        return orig_swipe(self, ges, ...)
    end
end

return M
