-- Kinda reading stats: a Kindle-style summary of reading time, pages read,
-- daily streak and recent books, read directly from KOReader's statistics.sqlite3.
local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template
local logger = require("logger")

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}

local function active_statistics_plugin()
    local ReaderUI = require("apps/reader/readerui")
    local FileManager = require("apps/filemanager/filemanager")
    local ui = ReaderUI.instance or FileManager.instance
    return ui and ui.statistics or nil
end

local function format_duration(sec)
    sec = math.max(0, math.floor(tonumber(sec) or 0))
    if sec == 0 then return _("0m") end
    if sec < 60 then return _("< 1m") end
    local mins = math.floor(sec / 60 + 0.5)
    local h = math.floor(mins / 60)
    local m = mins % 60
    if h > 0 then
        return m > 0 and string.format("%dh %dm", h, m) or string.format("%dh", h)
    end
    return string.format("%dm", m)
end

local function local_midnight(offset_days)
    local t = os.date("*t")
    return os.time{
        year = t.year,
        month = t.month,
        day = t.day + (offset_days or 0),
        hour = 0,
        min = 0,
        sec = 0,
    }
end

local function compute_streak(dates)
    if #dates == 0 then return 0 end
    local set = {}
    for _, d in ipairs(dates) do set[d] = true end
    local today = os.date("%Y-%m-%d", local_midnight(0))
    local offset = set[today] and 0 or -1
    if not set[os.date("%Y-%m-%d", local_midnight(offset))] then
        return 0
    end
    local streak = 0
    while set[os.date("%Y-%m-%d", local_midnight(offset - streak))] do
        streak = streak + 1
    end
    return streak
end

function M.load_stats()
    local stats = active_statistics_plugin()
    if stats and type(stats.insertDB) == "function" then
        pcall(stats.insertDB, stats)
    end

    local db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    if lfs.attributes(db_path, "mode") ~= "file" then
        return nil, _("No reading statistics database found yet.")
    end

    local ok_sq, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not ok_sq or not SQ3 then
        return nil, _("SQLite reader is unavailable.")
    end

    local ok_open, conn = pcall(SQ3.open, db_path)
    if not ok_open or not conn then
        return nil, _("Couldn't open reading statistics.")
    end

    local data = {
        days = {},
        today_sec = 0,
        today_pages = 0,
        week_sec = 0,
        week_pages = 0,
        streak = 0,
        total_sec = 0,
        books = {},
        has_data = false,
    }

    local ok_q, err = pcall(function()
        if not conn:exec("PRAGMA table_info('page_stat_data');") then
            return
        end

        local week_start = local_midnight(-6)
        local daily_map = {}
        local daily_res = conn:exec(string.format([[
            SELECT strftime('%%Y-%%m-%%d', start_time, 'unixepoch', 'localtime') AS d,
                   COUNT(DISTINCT id_book || ':' || page) AS pages,
                   COALESCE(SUM(duration), 0) AS sec
            FROM page_stat_data
            WHERE start_time >= %d
            GROUP BY d;
        ]], week_start))
        if daily_res and daily_res[1] then
            for i = 1, #daily_res[1] do
                local d = daily_res[1][i]
                daily_map[d] = {
                    pages = tonumber(daily_res[2][i]) or 0,
                    sec = tonumber(daily_res[3][i]) or 0,
                }
            end
        end

        for offset = -6, 0 do
            local ts = local_midnight(offset)
            local key = os.date("%Y-%m-%d", ts)
            local entry = daily_map[key] or { pages = 0, sec = 0 }
            local label = offset == 0 and _("Today") or os.date("%a %d", ts)
            data.days[#data.days + 1] = {
                key = key,
                label = label,
                is_today = offset == 0,
                sec = entry.sec,
                pages = entry.pages,
            }
            data.week_sec = data.week_sec + entry.sec
            data.week_pages = data.week_pages + entry.pages
            if offset == 0 then
                data.today_sec = entry.sec
                data.today_pages = entry.pages
            end
        end

        local streak_res = conn:exec([[
            SELECT strftime('%Y-%m-%d', start_time, 'unixepoch', 'localtime') AS d
            FROM page_stat_data
            WHERE duration > 0
            GROUP BY d
            ORDER BY d DESC
            LIMIT 365;
        ]])
        local dates = {}
        if streak_res and streak_res[1] then
            for i = 1, #streak_res[1] do
                dates[#dates + 1] = streak_res[1][i]
            end
        end
        data.streak = compute_streak(dates)

        local total_res = conn:exec([[
            SELECT COALESCE(SUM(total_read_time), 0)
            FROM book
            WHERE COALESCE(total_read_time, 0) > 0;
        ]])
        if total_res and total_res[1] and total_res[1][1] then
            data.total_sec = tonumber(total_res[1][1]) or 0
        end

        local books_res = conn:exec(string.format([[
            SELECT b.title,
                   b.authors,
                   COALESCE(b.total_read_time, 0) AS total_time,
                   COALESCE((
                       SELECT SUM(p.duration)
                       FROM page_stat_data p
                       WHERE p.id_book = b.id AND p.start_time >= %d
                   ), 0) AS week_time
            FROM book b
            WHERE COALESCE(b.total_read_time, 0) > 0
            ORDER BY COALESCE(b.last_open, 0) DESC
            LIMIT 8;
        ]], week_start))
        if books_res and books_res[1] then
            for i = 1, #books_res[1] do
                local title = books_res[1][i]
                local authors = books_res[2][i]
                local total_t = tonumber(books_res[3][i]) or 0
                local week_t = tonumber(books_res[4][i]) or 0
                if type(title) == "string" and title ~= "" then
                    data.books[#data.books + 1] = {
                        title = title,
                        authors = type(authors) == "string" and authors ~= "" and authors or nil,
                        total_sec = total_t,
                        week_sec = week_t,
                    }
                end
            end
        end

        data.has_data = data.total_sec > 0 or data.week_sec > 0 or #data.books > 0
    end)

    pcall(conn.close, conn)
    if not ok_q then
        logger.warn("Kinda reading stats query:", err)
        return nil, _("Couldn't read reading statistics.")
    end
    return data
end

-- ---------------------------------------------------------------- widget
local StatsScreen = InputContainer:extend{
    name = "kinda_reading_stats",
    covers_fullscreen = true,
    data = nil,
    error = nil,
}

function StatsScreen:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.pad = math.floor(sw * 0.042)
    self.header_h = math.floor(sh * R(0.07))
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    if Device:hasKeys() then self.key_events = { Close = { { Device.input.group.Back } } } end

    local st = active_statistics_plugin()
    self.can_full_stats = st ~= nil and type(st.onShowReaderProgress) == "function"
end

local function draw_text(bb, str, f, x, y, max_w, bold, color)
    local t = TextWidget:new{
        text = str or "",
        face = f,
        bold = bold,
        max_width = max_w,
        fgcolor = color or Blitbuffer.COLOR_BLACK,
    }
    t:paintTo(bb, x, y)
    local w, h = t:getSize().w, t:getSize().h
    t:free()
    return w, h
end

function StatsScreen:paintTo(bb, x, y)
    local sw, sh = self.dimen.w, self.dimen.h
    bb:paintRect(x, y, sw, sh, Blitbuffer.COLOR_WHITE)

    -- header
    local ht = TextWidget:new{ text = _("Reading stats"), face = Font:getFace("cfont", F(20)), bold = true }
    ht:paintTo(bb, x + self.pad, y + math.floor((self.header_h - ht:getSize().h) / 2))
    ht:free()

    local isz = S(26)
    self.close_x = sw - self.pad - isz
    local ic = IconWidget:new{ icon = "close", width = isz, height = isz }
    ic:paintTo(bb, x + self.close_x, y + math.floor((self.header_h - isz) / 2)); ic:free()

    self.full_rect = nil
    if self.can_full_stats then
        local fl = TextWidget:new{ text = _("All stats ›"), face = Font:getFace("cfont", F(14)) }
        local fw, fh = fl:getSize().w, fl:getSize().h
        local fx = self.close_x - S(16) - fw
        local fy = math.floor((self.header_h - fh) / 2)
        fl:paintTo(bb, x + fx, y + fy); fl:free()
        self.full_rect = Geom:new{ x = fx - S(8), y = 0, w = fw + S(16), h = self.header_h }
    end

    bb:paintRect(x, y + self.header_h - S(2), sw, S(2), Blitbuffer.COLOR_BLACK)

    local cy = y + self.header_h + S(16)
    local content_w = sw - 2 * self.pad

    if not self.data or not self.data.has_data then
        local msg = self.error or _("Start reading a book to see your reading time, daily progress and streak here.")
        local tb = TextBoxWidget:new{
            text = msg,
            face = Font:getFace("cfont", F(16)),
            width = content_w,
        }
        tb:paintTo(bb, x + self.pad, cy + S(12)); tb:free()
        return
    end

    local d = self.data
    -- Summary cards (Today | Last 7 days | Streak)
    local gap = S(10)
    local card_w = math.floor((content_w - 2 * gap) / 3)
    local card_h = S(84)
    local cards = {
        {
            head = _("TODAY"),
            val = format_duration(d.today_sec),
            sub = T(N_("%1 page", "%1 pages", d.today_pages), d.today_pages),
        },
        {
            head = _("LAST 7 DAYS"),
            val = format_duration(d.week_sec),
            sub = T(N_("%1 page", "%1 pages", d.week_pages), d.week_pages),
        },
        {
            head = _("STREAK"),
            val = T(N_("%1 day", "%1 days", d.streak), d.streak),
            sub = T(_("Total %1"), format_duration(d.total_sec)),
        },
    }
    local f_card_head = Font:getFace("cfont", F(11))
    local f_card_val = Font:getFace("cfont", F(20))
    local f_card_sub = Font:getFace("cfont", F(12))
    for i, c in ipairs(cards) do
        local cx = x + self.pad + (i - 1) * (card_w + gap)
        bb:paintBorder(cx, cy, card_w, card_h, 1, Blitbuffer.COLOR_DARK_GRAY, S(6))
        draw_text(bb, c.head, f_card_head, cx + S(10), cy + S(10), card_w - S(20), true, Blitbuffer.COLOR_DARK_GRAY)
        draw_text(bb, c.val, f_card_val, cx + S(10), cy + S(30), card_w - S(20), true)
        draw_text(bb, c.sub, f_card_sub, cx + S(10), cy + S(58), card_w - S(20), false, Blitbuffer.COLOR_DARK_GRAY)
    end
    cy = cy + card_h + S(20)

    -- Daily breakdown (Last 7 days)
    local f_sec = Font:getFace("cfont", F(12))
    local __, sh_h = draw_text(bb, _("DAILY READING (LAST 7 DAYS)"), f_sec, x + self.pad, cy, content_w, true, Blitbuffer.COLOR_DARK_GRAY)
    cy = cy + sh_h + S(10)

    local max_sec = 1
    for __, day in ipairs(d.days) do
        if day.sec > max_sec then max_sec = day.sec end
    end

    local row_h = S(30)
    local label_w = S(84)
    local stat_w = S(132)
    local bar_x = x + self.pad + label_w
    local bar_w = math.max(S(60), content_w - label_w - stat_w - S(12))
    local bar_h = S(10)
    local f_day = Font:getFace("cfont", F(14))
    local f_stat = Font:getFace("cfont", F(13))

    for __, day in ipairs(d.days) do
        draw_text(bb, day.label, f_day, x + self.pad, cy + S(4), label_w - S(6), day.is_today)
        local by = cy + math.floor((row_h - bar_h) / 2)
        bb:paintRoundedRect(bar_x, by, bar_w, bar_h, Blitbuffer.COLOR_LIGHT_GRAY, S(4))
        if day.sec > 0 then
            local fw = math.max(S(8), math.floor(bar_w * (day.sec / max_sec) + 0.5))
            bb:paintRoundedRect(bar_x, by, fw, bar_h, Blitbuffer.COLOR_BLACK, S(4))
        end
        local detail = day.sec > 0
            and string.format("%s · %d p.", format_duration(day.sec), day.pages)
            or "—"
        local tw = TextWidget:new{ text = detail, face = f_stat, max_width = stat_w,
            fgcolor = day.sec > 0 and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY }
        tw:paintTo(bb, x + sw - self.pad - tw:getSize().w, cy + S(4))
        tw:free()
        cy = cy + row_h
    end

    cy = cy + S(14)
    bb:paintRect(x + self.pad, cy, content_w, 1, Blitbuffer.COLOR_LIGHT_GRAY)
    cy = cy + S(14)

    -- Recent books
    if #d.books > 0 and cy + S(60) < y + sh then
        local __, bh_t = draw_text(bb, _("RECENT BOOKS"), f_sec, x + self.pad, cy, content_w, true, Blitbuffer.COLOR_DARK_GRAY)
        cy = cy + bh_t + S(8)

        local f_title = Font:getFace("cfont", F(15))
        local f_sub = Font:getFace("cfont", F(12))
        local b_row_h = S(52)
        for __, b in ipairs(d.books) do
            if cy + b_row_h > y + sh - self.pad then break end
            local right_str = b.week_sec > 0
                and T(_("%1 this week · %2 total"), format_duration(b.week_sec), format_duration(b.total_sec))
                or T(_("%1 total"), format_duration(b.total_sec))
            local rt = TextWidget:new{ text = right_str, face = f_sub, fgcolor = Blitbuffer.COLOR_DARK_GRAY }
            local rw = rt:getSize().w
            rt:paintTo(bb, x + sw - self.pad - rw, cy + S(6))
            rt:free()

            local left_w = math.max(S(80), content_w - rw - S(12))
            draw_text(bb, b.title, f_title, x + self.pad, cy + S(2), left_w, true)
            if b.authors then
                draw_text(bb, b.authors, f_sub, x + self.pad, cy + S(24), left_w, false, Blitbuffer.COLOR_DARK_GRAY)
            end
            bb:paintRect(x + self.pad, cy + b_row_h - 1, content_w, 1, Blitbuffer.COLOR_LIGHT_GRAY)
            cy = cy + b_row_h
        end
    end
end

local function inside(r, pos)
    return r and pos.x >= r.x and pos.x < r.x + r.w and pos.y >= r.y and pos.y < r.y + r.h
end

function StatsScreen:onTap(_, ges)
    local pos = ges and ges.pos
    if not pos then return true end
    if pos.y < self.header_h then
        if pos.x >= (self.close_x or 0) - S(12) then
            self:close()
        elseif inside(self.full_rect, pos) then
            self:close()
            UIManager:nextTick(function()
                local st = active_statistics_plugin()
                -- KOReader's "Reading progress" page: all books, all days
                if st and type(st.onShowReaderProgress) == "function" then
                    pcall(st.onShowReaderProgress, st)
                end
            end)
        end
    end
    return true
end

function StatsScreen:onClose() self:close(); return true end
function StatsScreen:close() UIManager:close(self, "ui") end

function M.show()
    local data, err = M.load_stats()
    local ok, w = pcall(StatsScreen.new, StatsScreen, { data = data, error = err })
    if not ok then
        logger.warn("Kinda reading stats:", w)
        return false
    end
    UIManager:show(w, "ui")
    return w
end

return M
