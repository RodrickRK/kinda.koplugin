-- Kinda Settings: a flat, Kindle-like list that replaces KOReader's tabbed menu.
-- Each row regroups KOReader's own (live) menu entries, so every toggle and
-- submenu is KOReader's: nothing is redefined here. "All settings" opens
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

-- ---------------------------------------------------------------- rows
-- "id" = that menu entry; "id/*" = the entries inside it.
local function wifi_state()
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if not ok then return nil end
    local on = NetworkMgr.isWifiOn and NetworkMgr:isWifiOn()
    return on and _("On") or _("Off")
end

local ROWS = {
    { title = _("Wi-Fi and Sync"), icon = "wifi", value = wifi_state,
      refs = { "network/*", "progress_sync", "cloud_storage", "cloudstorage", "calibre" } },
    { title = _("Appearance"), icon = "appbar.contrast", summary = _("Kinda, dark mode, display"),
      refs = { "kinda/*", "night_mode", "filemanager_display_mode", "screen_notification" } },
    { title = _("Screen"), icon = "appbar.pageview", summary = _("Rotation, refresh, sleep screen"),
      refs = { "screen/*" } },
    { title = _("Reading"), icon = "appbar.textsize", summary = _("Fonts, layout, page turns"),
      refs = { "typeset/*", "document/*", "page_turns", "navigation/*" } },
    { title = _("Library"), icon = "appbar.filebrowser", summary = _("Display, sorting, collections"),
      refs = { "filemanager_settings/*", "history", "open_last_document", "favorites", "collections",
               "bookmark_browser" } },
    { title = _("Search and Lookup"), icon = "appbar.search", summary = _("Dictionary, Wikipedia, catalogues"),
      refs = { "search/*" } },
    { title = _("Tools"), icon = "appbar.tools", summary = _("Statistics, plugins, export"),
      refs = { "tools/*" } },
    { title = _("Device"), icon = "appbar.settings", summary = _("Language, gestures, power"),
      refs = { "language", "device/*", "taps_and_gestures/*", "help", "exit_menu" } },
    { title = _("Reading stats"), icon = "appbar.pageview", summary = _("Time read, daily breakdown and streak"),
      run = function() require("kinda/reading_stats").show() end,
      available = function() return true end },
    { title = _("Goodreads"), icon = "star.full", summary = _("Import your shelves and ratings"),
      run = function() require("kinda/goodreads").show() end,
      available = function() return true end },
    { title = _("Plugin store"), icon = "appbar.tools", summary = _("Find and update plugins (App Store)"),
      run = function() require("kinda/appstore").open() end,
      available = function() return require("kinda/appstore").available() end },
    { title = _("All settings"), icon = "appbar.menu", summary = _("KOReader's full menu"), all = true },
}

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

local function index_items(tabs)
    local index = {}
    local function walk(list)
        for _, item in ipairs(list) do
            if type(item) == "table" then
                if item.id and not index[item.id] then index[item.id] = item end
                if type(item.sub_item_table) == "table" then walk(item.sub_item_table) end
            end
        end
    end
    for _, tab in ipairs(tabs or {}) do
        -- top-level tabs keep their order id ("typeset", "search", "tools", ...)
        if tab.id and not index[tab.id] then index[tab.id] = tab end
        walk(tab)
    end
    return index
end

local function collect(row)
    local menu = koreader_menu()
    if not (menu and menu.tab_item_table) then return {} end
    local index = index_items(menu.tab_item_table)
    local out, seen = {}, {}
    local function add(item)
        if item and not seen[item] and (item.text or item.text_func) then
            seen[item] = true
            out[#out + 1] = item
        end
    end
    for _, ref in ipairs(row.refs or {}) do
        local id, all = ref:match("^(.-)(/%*)$")
        id = id or ref
        local src = index[id]
        if src then
            if all then
                local list = src.sub_item_table or src
                for _, item in ipairs(list) do add(item) end
            else
                add(src)
            end
        end
    end
    return out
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
    for _, item in ipairs(self.item_table or {}) do
        if type(item) == "table" and (item.text or item.text_func) then list[#list + 1] = item end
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
        local enabled = item_enabled(item)
        local color = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY
        local right = x + sw - self.pad
        local sub = item.sub_item_table or item.sub_item_table_func
        local checked = item_checked(item)
        if sub then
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
    if not item or not item_enabled(item) then return true end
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
        callback(self)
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
    if not item then return true end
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
    local page = ListPage:new{ title = title, item_table = items, parent_item = parent_item }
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
    for _, r in ipairs(ROWS) do
        if r.all or (r.run and r.available()) or (not r.run and #collect(r) > 0) then self.rows[#self.rows + 1] = r end
    end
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
    if r.run then
        self:close()
        r.run()
    elseif r.all then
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
