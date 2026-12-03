-- Kinda book menu: what you get when you hold a book, on Home, in the Library
-- and in the Up next list, instead of KOReader's button dialog.
--   ┌──────────────────────────────┐
--   │ The God of Small Things      │
--   │ Arundhati Roy · 27%          │
--   ├──────────────────────────────┤
--   │ Read                         │
--   │ Add to Up next               │
--   │ Mark as finished             │
--   │ Add to collection…           │
--   │ About this book              │
--   │ Delete…                      │
--   │ More options…                │   <- KOReader's own file menu
--   └──────────────────────────────┘
-- Every row runs KOReader's own action.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local logger = require("logger")
local Data = require("kinda/data")

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}

local UP_NEXT = "To Be Read"

local function fm() return require("apps/filemanager/filemanager").instance end

-- refresh whatever shows books after a change
local function refresh_all()
    local f = fm()
    if f and f.file_chooser then pcall(f.file_chooser.refreshPath, f.file_chooser) end
    pcall(function() require("kinda/home").refresh() end)
end

local function in_up_next(file)
    local ok, RC = pcall(require, "readcollection")
    if not ok then return false end
    local coll = RC.coll and RC.coll[UP_NEXT]
    if not coll then return false end
    local real = require("ffi/util").realpath(file) or file
    return coll[real] ~= nil or coll[file] ~= nil
end

local function toggle_up_next(file)
    local RC = require("readcollection")
    local real = require("ffi/util").realpath(file) or file
    if not RC.coll[UP_NEXT] then RC:addCollection(UP_NEXT) end
    if in_up_next(file) then
        RC:removeItem(real, UP_NEXT, true)
    else
        RC:addItem(real, UP_NEXT)
    end
    RC:write({ [UP_NEXT] = true })
end

local function set_status(file, status)
    local DocSettings = require("docsettings")
    local filemanagerutil = require("apps/filemanager/filemanagerutil")
    local ds = DocSettings:open(file)
    local summary = ds:readSetting("summary") or {}
    summary.status = status
    filemanagerutil.saveSummary(ds, summary)
    local ok, BookList = pcall(require, "ui/widget/booklist")
    if ok and BookList.setBookInfoCacheProperty then BookList.setBookInfoCacheProperty(file, "status", status) end
end

local function items_for(file, opts)
    local f = fm()
    local pct, status = Data.book_state(file)
    local function changed()
        refresh_all()
        if opts.on_change then pcall(opts.on_change) end
    end
    local list = {
        { text = _("Read"), run = function()
            if opts.on_open then opts.on_open(file) else
                pcall(function() require("kinda/home").close() end)
                require("apps/filemanager/filemanagerutil").openFile(f, file)
            end
        end },
        { text = in_up_next(file) and _("Remove from Up next") or _("Add to Up next"),
          run = function() toggle_up_next(file); changed() end },
        { text = status == "complete" and _("Mark as not finished") or _("Mark as finished"),
          run = function() set_status(file, status == "complete" and "reading" or "complete"); changed() end },
    }
    list[#list + 1] = { text = _("Add to collection…"), run = function()
        local page = require("kinda/collections").pick(file, function(did) if did then changed() end end)
        if not page and f and f.collections and f.collections.genAddToCollectionButton then
            f.collections:genAddToCollectionButton(file, nil, changed).callback() -- KOReader's picker
        end
    end }
    for __, it in ipairs(opts.extra or {}) do
        list[#list + 1] = { text = it.text, run = it.run }
    end
    if f and f.bookinfo and f.bookinfo.show then
        list[#list + 1] = { text = _("About this book"), run = function() f.bookinfo:show(file) end }
    end
    if f and f.showDeleteFileDialog then
        list[#list + 1] = { text = _("Delete…"), run = function()
            f:showDeleteFileDialog(file, changed)
        end }
    end
    local fc = f and f.file_chooser
    if fc and fc.showFileDialog then
        list[#list + 1] = { text = _("More options…"), more = true, run = function()
            fc:showFileDialog({ path = file, is_file = true, text = Data.info(file).title })
        end }
    end
    return list, pct, status
end

local Menu = InputContainer:extend{ name = "kinda_book_menu", file = nil, opts = nil }

function Menu:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.opts = self.opts or {}
    local pct, status
    self.items, pct, status = items_for(self.file, self.opts)
    local inf = Data.info(self.file)
    self.w = math.floor(sw * 0.8)
    self.x = math.floor((sw - self.w) / 2)
    self.pad = S(18)
    self.row_h = math.floor(sh * R(0.058))
    -- header: title (up to two lines) and author · progress
    self.title_w = TextBoxWidget:new{ text = inf.title or "", face = Font:getFace("cfont", F(18)), bold = true,
        width = self.w - 2 * self.pad, height = math.floor(sh * R(0.06)), height_overflow_show_ellipsis = true }
    local full = TextBoxWidget:new{ text = inf.title or "", face = Font:getFace("cfont", F(18)), bold = true,
        width = self.w - 2 * self.pad }
    self.title_h = math.min(full:getSize().h, self.title_w:getSize().h)
    full:free()
    local sub = inf.authors or ""
    local prog = status == "complete" and _("Finished") or (pct and pct > 0 and (math.floor(pct * 100 + 0.5) .. "%")) or nil
    if prog then sub = sub ~= "" and (sub .. " · " .. prog) or prog end
    self.sub = sub
    local line_h = TextWidget:new{ text = "Ag", face = Font:getFace("cfont", F(14)) }:getSize().h + S(4)
    self.sub_h = sub ~= "" and line_h or 0
    local okG, gr = pcall(function() return require("kinda/goodreads").rating_line(self.file) end)
    self.gr = okG and gr or nil
    self.gr_h = self.gr and line_h or 0
    self.head_h = self.pad + self.title_h + self.sub_h + self.gr_h + self.pad
    self.h = self.head_h + #self.items * self.row_h + S(6)
    self.y = math.floor((sh - self.h) / 2)
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    if Device:hasKeys() then self.key_events = { Close = { { Device.input.group.Back } } } end
end

function Menu:paintTo(bb, x, y)
    local px, py = x + self.x, y + self.y
    bb:paintRect(px, py, self.w, self.h, Blitbuffer.COLOR_WHITE)
    bb:paintBorder(px, py, self.w, self.h, S(2), Blitbuffer.COLOR_BLACK, S(10))
    self.title_w:paintTo(bb, px + self.pad, py + self.pad)
    if self.sub ~= "" then
        local t = TextWidget:new{ text = self.sub, face = Font:getFace("cfont", F(14)),
            max_width = self.w - 2 * self.pad, fgcolor = Blitbuffer.COLOR_DARK_GRAY }
        t:paintTo(bb, px + self.pad, py + self.pad + self.title_h + S(4)); t:free()
    end
    if self.gr then
        local t = TextWidget:new{ text = self.gr, face = Font:getFace("cfont", F(14)),
            max_width = self.w - 2 * self.pad, fgcolor = Blitbuffer.COLOR_DARK_GRAY }
        t:paintTo(bb, px + self.pad, py + self.pad + self.title_h + self.sub_h + S(4)); t:free()
    end
    bb:paintRect(px, py + self.head_h - S(1), self.w, S(2), Blitbuffer.COLOR_BLACK)
    local f = Font:getFace("cfont", F(17))
    for i, it in ipairs(self.items) do
        local ry = py + self.head_h + (i - 1) * self.row_h
        local t = TextWidget:new{ text = it.text, face = f, max_width = self.w - 2 * self.pad }
        t:paintTo(bb, px + self.pad, ry + math.floor((self.row_h - t:getSize().h) / 2)); t:free()
        if i < #self.items then
            local nxt = self.items[i + 1]
            bb:paintRect(px + S(12), ry + self.row_h - 1, self.w - S(24), (nxt and nxt.more) and S(2) or 1,
                (nxt and nxt.more) and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
end

function Menu:onTap(_, ges)
    local gx, gy = ges.pos.x - self.x, ges.pos.y - self.y - self.head_h
    self:close()
    if gx < 0 or gx > self.w or gy < 0 then return true end
    local it = self.items[math.floor(gy / self.row_h) + 1]
    if it then
        UIManager:nextTick(function()
            local ok, err = pcall(it.run)
            if not ok then logger.warn("Kinda: book menu:", err) end
        end)
    end
    return true
end

function Menu:onClose() self:close(); return true end

function Menu:close()
    UIManager:close(self, "ui", Geom:new{ x = self.x - S(4), y = self.y - S(4), w = self.w + S(8), h = self.h + S(8) })
end

function Menu:onCloseWidget()
    if self.title_w then self.title_w:free(); self.title_w = nil end
end

M.set_status = set_status

--- Add books (a set of paths) to Up next.
function M.add_up_next(files)
    local RC = require("readcollection")
    if not RC.coll[UP_NEXT] then RC:addCollection(UP_NEXT) end
    RC:addItemsMultiple(files, { [UP_NEXT] = true })
    RC:write({ [UP_NEXT] = true })
end

--- Show the menu for a book.
--- opts.on_open(file) replaces "Read" (e.g. to close a list first);
--- opts.extra = { {text, run} } adds rows after "Add to collection…";
--- opts.on_change() runs after the book changes (status, Up next, collections, deleted).
function M.show(file, opts)
    if not file then return false end
    local ok, m = pcall(Menu.new, Menu, { file = file, opts = opts })
    if not ok then
        logger.warn("Kinda: book menu failed:", m)
        return false
    end
    UIManager:show(m, "ui", Geom:new{ x = m.x, y = m.y, w = m.w, h = m.h })
    return true
end

--- Library: holding a book opens Kinda's menu; in select mode, Kinda's select menu.
function M.install()
    local FileManager = require("apps/filemanager/filemanager")
    local orig = FileManager.setupLayout
    FileManager.setupLayout = function(self, ...)
        local r = orig(self, ...)
        local fc = self.file_chooser
        if fc and not fc._kinda_hold then
            fc._kinda_hold = true
            local orig_hold = fc.onFileHold
            local fm_self = self
            fc.onFileHold = function(chooser, item)
                if require("kinda/settings").get("book_menu") then
                    if fm_self.selected_files then -- select mode: Kinda's select menu
                        if require("kinda/select_mode").show(fm_self) then return true end
                    elseif item and item.is_file and item.path then
                        if M.show(item.path) then return true end
                    end
                end
                return orig_hold(chooser, item)
            end
        end
        return r
    end
end

return M
