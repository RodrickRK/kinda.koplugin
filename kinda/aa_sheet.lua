-- Kinda Aa sheet: four tabs, one at a time, at the bottom of the reading toolbar.
--   Themes  saved looks (font, size, spacing, margins, weight) you can switch between
--   Font    font list drawn in each font, size A−/A+, boldness
--   Layout  line spacing, margins, text alignment
--   More    hyphenation, publisher fonts, publisher styles
-- Every control sends KOReader's own reader events, so changes are saved per book
-- exactly as KOReader's own bottom menu saves them.
local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local Device = require("device")
local Event = require("ui/event")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LineWidget = require("ui/widget/linewidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")
local T = require("ffi/util").template

local Screen = Device.screen
local UI = require("kinda/ui")
local S, F, R = UI.S, UI.F, UI.R

local M = {}

local TABS = {
    { id = "themes", label = _("Themes") },
    { id = "font",   label = _("Font") },
    { id = "layout", label = _("Layout") },
    { id = "more",   label = _("More") },
}

-- KOReader scales a margin step by screen width / 600, so a step is the same
-- share of the page on every device: 15 ~ 2.5%, 30 ~ 5%, 50 ~ 8% per side.
-- KOReader's three smallest steps (5/10/15) were too close together to tell apart.
local MARGINS = {
    { _("Narrow"), "DCREREADER_CONFIG_H_MARGIN_SIZES_LARGE", 15 },
    { _("Normal"), "DCREREADER_CONFIG_H_MARGIN_SIZES_XX_LARGE", 30 },
    { _("Wide"),   "DCREREADER_CONFIG_H_MARGIN_SIZES_XXX_LARGE", 50 },
}
local WEIGHTS = { -1, -0.5, 0, 0.5, 1, 1.5, 3 }
local FONTS_PER_PAGE = 4

local function margin_value(entry)
    local v = G_defaults and G_defaults:readSetting(entry[2])
    if type(v) == "table" then v = v[1] end
    return tonumber(v) or entry[3]
end

-- ---------------------------------------------------------------- small widgets
local function btn(tb, text, cb, opts)
    opts = opts or {}
    return Button:new{
        text = text, callback = cb, show_parent = tb,
        bordersize = opts.border == false and 0 or S(1), radius = opts.border == false and 0 or S(6),
        padding = S(6), padding_h = S(10), width = opts.width,
        text_font_face = opts.face, text_font_size = F(opts.size or 16),
        text_font_bold = opts.bold == true, align = opts.align,
    }
end

local function label(text, w)
    local t = TextWidget:new{ text = text, face = Font:getFace("cfont", F(16)), max_width = w - S(8) }
    return HorizontalGroup:new{ align = "center", t, HorizontalSpan:new{ width = w - t:getSize().w } }
end

local function value(text)
    return TextWidget:new{ text = text, face = Font:getFace("cfont", F(16)), bold = true }
end

local function row(w, label_text, ...)
    local lw = math.floor(w * 0.34)
    local g = HorizontalGroup:new{ align = "center", label(label_text, lw) }
    for _, x in ipairs({ ... }) do
        g[#g + 1] = x
        g[#g + 1] = HorizontalSpan:new{ width = S(10) }
    end
    return g
end

local function gap(h) return VerticalSpan:new{ width = h or S(10) } end

-- ---------------------------------------------------------------- state helpers
local function conf(ui) return ui.document.configurable or {} end

local function current_look(ui)
    local c = conf(ui)
    return {
        font_face = ui.font and ui.font.font_face,
        font_size = c.font_size,
        line_spacing = c.line_spacing,
        h_margin = type(c.h_page_margins) == "table" and c.h_page_margins[1] or nil,
        font_base_weight = c.font_base_weight,
    }
end

local function apply_look(ui, look)
    if look.font_face and ui.font then ui.font:onSetFont(look.font_face); require("kinda/layout").mark_custom(ui) end
    if look.font_size then ui:handleEvent(Event:new("SetFontSize", look.font_size)) end
    if look.line_spacing then ui:handleEvent(Event:new("SetLineSpace", look.line_spacing)) end
    if look.h_margin then
        conf(ui).h_page_margins = { look.h_margin, look.h_margin }
        ui:handleEvent(Event:new("SetPageHorizMargins", { look.h_margin, look.h_margin }))
    end
    if look.font_base_weight then
        conf(ui).font_base_weight = look.font_base_weight
        ui:handleEvent(Event:new("SetFontBaseWeight", look.font_base_weight))
    end
end

local function same_look(a, b)
    return a.font_face == b.font_face and a.font_size == b.font_size and a.line_spacing == b.line_spacing
        and a.h_margin == b.h_margin and (a.font_base_weight or 0) == (b.font_base_weight or 0)
end

local function themes() return G_reader_settings:readSetting("kinda_themes") or {} end
local function save_themes(t) G_reader_settings:saveSetting("kinda_themes", t) end

local cre_cache
local function cre()
    if cre_cache == nil then
        local ok, c = pcall(function() return require("document/credocument"):engineInit() end)
        cre_cache = ok and c or false
    end
    return cre_cache or nil
end

local function font_faces()
    local c = cre()
    if not c then return {} end
    local faces = c.getFontFaces()
    return require("kinda/fonts").sort(faces) -- Bookerly and Literata first
end

local function font_file(face)
    local c = cre()
    if not c then return end
    local file, index = c.getFontFaceFilenameAndFaceIndex(face)
    if not file then file, index = c.getFontFaceFilenameAndFaceIndex(face, nil, true) end
    if file and (index or 0) == 0 then return file end -- Button can only use the first face in a file
end

-- ---------------------------------------------------------------- tabs
local function themes_tab(tb, W)
    local ui = tb.ui
    local list = themes()
    local cur = current_look(ui)
    local g = VerticalGroup:new{ align = "left" }
    if #list == 0 then
        g[#g + 1] = TextWidget:new{ text = _("No themes yet. Save the current look to make one."),
            face = Font:getFace("cfont", F(15)), max_width = W }
        g[#g + 1] = gap()
    end
    for i, th in ipairs(list) do
        if i > 5 then break end
        local b = btn(tb, th.name .. (same_look(th.look, cur) and "   ✓" or ""), function()
            apply_look(ui, th.look); tb:refresh()
        end, { width = W, align = "left", bold = same_look(th.look, cur) })
        b.hold_callback = function()
            local ConfirmBox = require("ui/widget/confirmbox")
            UIManager:show(ConfirmBox:new{
                text = T(_("Delete the theme \"%1\"?"), th.name), ok_text = _("Delete"),
                ok_callback = function()
                    local t = themes(); table.remove(t, i); save_themes(t); tb:refresh()
                end,
            })
        end
        g[#g + 1] = b
        g[#g + 1] = gap(S(6))
    end
    g[#g + 1] = btn(tb, "+  " .. _("Save current look as a theme"), function()
        local InputDialog = require("ui/widget/inputdialog")
        local dialog
        dialog = InputDialog:new{
            title = _("Theme name"),
            input = T(_("Theme %1"), #themes() + 1),
            buttons = { {
                { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
                { text = _("Save"), is_enter_default = true, callback = function()
                    local name = dialog:getInputText()
                    UIManager:close(dialog)
                    if not name or name == "" then return end
                    local t = themes()
                    t[#t + 1] = { name = name, look = current_look(ui) }
                    save_themes(t); tb:refresh()
                end },
            } },
        }
        UIManager:show(dialog)
        dialog:onShowKeyboard()
    end, { width = W, border = true })
    if #list > 0 then
        g[#g + 1] = gap(S(6))
        g[#g + 1] = TextWidget:new{ text = _("Long-press a theme to delete it."),
            face = Font:getFace("cfont", F(13)), fgcolor = Blitbuffer.COLOR_DARK_GRAY }
    end
    return g
end

local function font_tab(tb, W)
    local ui = tb.ui
    local c = conf(ui)
    local faces = font_faces()
    local cur = ui.font and ui.font.font_face
    local pages = math.max(1, math.ceil(#faces / FONTS_PER_PAGE))
    if not tb.font_page then -- open on the page with the current font
        tb.font_page = 1
        for i, f in ipairs(faces) do
            if f == cur then tb.font_page = math.ceil(i / FONTS_PER_PAGE) break end
        end
    end
    tb.font_page = math.max(1, math.min(pages, tb.font_page))
    local g = VerticalGroup:new{ align = "left" }
    for i = (tb.font_page - 1) * FONTS_PER_PAGE + 1, math.min(#faces, tb.font_page * FONTS_PER_PAGE) do
        local face = faces[i]
        local is_cur = face == cur
        g[#g + 1] = btn(tb, face .. (is_cur and "   ✓" or ""), function()
            if ui.font then ui.font:onSetFont(face); require("kinda/layout").mark_custom(ui) end
            tb:refresh()
        end, { width = W, align = "left", border = is_cur, face = font_file(face), size = 18 })
    end
    for _ = 1 + math.min(#faces, tb.font_page * FONTS_PER_PAGE) - (tb.font_page - 1) * FONTS_PER_PAGE, FONTS_PER_PAGE do
        g[#g + 1] = VerticalSpan:new{ width = S(40) } -- keep the sheet the same height on the last page
    end
    -- pager
    g[#g + 1] = HorizontalGroup:new{ align = "center",
        btn(tb, "‹", function() tb.font_page = tb.font_page - 1; tb:refresh() end, { border = false, size = 22 }),
        value(T("%1 / %2", tb.font_page, pages)),
        btn(tb, "›", function() tb.font_page = tb.font_page + 1; tb:refresh() end, { border = false, size = 22 }),
    }
    g[#g + 1] = gap(S(6))
    local size = c.font_size or 22
    g[#g + 1] = row(W, _("Size"),
        btn(tb, "A−", function() ui:handleEvent(Event:new("ChangeSize", -1)); tb:refresh() end, { size = 14 }),
        value(tostring(size)),
        btn(tb, "A+", function() ui:handleEvent(Event:new("ChangeSize", 1)); tb:refresh() end, { size = 20 }))
    g[#g + 1] = gap()
    local w = c.font_base_weight or 0
    local wi = 3
    for i, v in ipairs(WEIGHTS) do if v == w then wi = i end end
    local function set_weight(i)
        i = math.max(1, math.min(#WEIGHTS, i))
        c.font_base_weight = WEIGHTS[i]
        ui:handleEvent(Event:new("SetFontBaseWeight", WEIGHTS[i]))
        tb:refresh()
    end
    local wl = w == 0 and _("Normal") or ((w > 0 and "+" or "") .. tostring(w))
    g[#g + 1] = row(W, _("Boldness"),
        btn(tb, "−", function() set_weight(wi - 1) end),
        value(wl),
        btn(tb, "+", function() set_weight(wi + 1) end))
    return g
end

local function left_aligned(ui)
    local st = ui.styletweak
    if not (st and st.isTweakEnabled) then return nil end
    return st:isTweakEnabled("text_align_most_left") or st:isTweakEnabled("text_align_all_left")
end

local function set_alignment(ui, left)
    local st = ui.styletweak
    if not (st and st.onToggleStyleTweak) then return end
    -- plain ids, toggled only when they differ: KOReader before 2026 takes no
    -- {id, on} pairs (and would store the table itself as a tweak)
    local function set(id, want)
        local on = st.isTweakEnabled and st:isTweakEnabled(id) and true or false
        if on ~= want then st:onToggleStyleTweak(id, nil, true) end
    end
    if left then
        set("text_align_most_justify", false)
        set("text_align_all_justify", false)
        set("text_align_most_left", true)
    else
        set("text_align_most_left", false)
        set("text_align_all_left", false)
    end
end

local function layout_tab(tb, W)
    local ui = tb.ui
    local c = conf(ui)
    local g = VerticalGroup:new{ align = "left" }
    local ls = c.line_spacing or 100
    g[#g + 1] = row(W, _("Line spacing"),
        btn(tb, "−", function() ui:handleEvent(Event:new("SetLineSpace", ls - 5)); tb:refresh() end),
        value(ls .. "%"),
        btn(tb, "+", function() ui:handleEvent(Event:new("SetLineSpace", ls + 5)); tb:refresh() end))
    g[#g + 1] = gap(S(14))
    local cur_m = type(c.h_page_margins) == "table" and c.h_page_margins[1]
    local mb = {}
    for _, m in ipairs(MARGINS) do
        local v = margin_value(m)
        mb[#mb + 1] = btn(tb, m[1], function()
            c.h_page_margins = { v, v }
            ui:handleEvent(Event:new("SetPageHorizMargins", { v, v }))
            tb:refresh()
        end, { bold = cur_m == v, size = 15 })
    end
    g[#g + 1] = row(W, _("Margins"), unpack(mb))
    local left = left_aligned(ui)
    if left ~= nil then
        g[#g + 1] = gap(S(14))
        g[#g + 1] = row(W, _("Alignment"),
            btn(tb, _("Left"), function() set_alignment(ui, true); tb:refresh() end, { bold = left, size = 15 }),
            btn(tb, _("Justified"), function() set_alignment(ui, false); tb:refresh() end, { bold = not left, size = 15 }))
    end
    -- shared layout: make this one the layout for every book, or go back to it
    local Layout = require("kinda/layout")
    if Layout.enabled() then
        g[#g + 1] = gap(S(14))
        local buttons = { btn(tb, _("Use for all books"), function() Layout.use_for_all(ui); tb:refresh() end, { size = 15 }) }
        if Layout.is_custom(ui) then
            buttons[#buttons + 1] = btn(tb, _("Reset"), function() Layout.reset(ui); tb:refresh() end, { size = 15 })
        end
        g[#g + 1] = row(W, Layout.is_custom(ui) and _("This book") or _("All books"), unpack(buttons))
    end
    return g
end

local function onoff(tb, W, text, on, cb)
    return row(W, text,
        btn(tb, _("On"), function() if not on then cb(true) end; tb:refresh() end, { bold = on, size = 15 }),
        btn(tb, _("Off"), function() if on then cb(false) end; tb:refresh() end, { bold = not on, size = 15 }))
end

local function more_tab(tb, W)
    local ui = tb.ui
    local c = conf(ui)
    local g = VerticalGroup:new{ align = "left" }
    local typo = ui.typography
    if typo then
        g[#g + 1] = onoff(tb, W, _("Hyphenation"), typo.hyphenation and true or false, function(v)
            typo.hyphenation = v
            ui.document:setTextHyphenation(v)
            ui:handleEvent(Event:new("UpdatePos"))
        end)
        g[#g + 1] = gap(S(14))
    end
    g[#g + 1] = onoff(tb, W, _("Publisher fonts"), c.embedded_fonts == 1, function(v)
        ui:handleEvent(Event:new("ToggleEmbeddedFonts", v))
    end)
    g[#g + 1] = gap(S(14))
    g[#g + 1] = onoff(tb, W, _("Publisher styles"), c.embedded_css == 1, function(v)
        ui:handleEvent(Event:new("ToggleEmbeddedStyleSheet", v))
    end)
    return g
end

local BUILD = { themes = themes_tab, font = font_tab, layout = layout_tab, more = more_tab }

--- Build the sheet for a toolbar (tb has .ui, .aa_tab, :refresh()).
function M.build(tb, W)
    tb.aa_tab = tb.aa_tab or "font"
    -- tab row: the open tab is bold and underlined
    local tabs = HorizontalGroup:new{ align = "top" }
    local tab_w = math.floor(W / #TABS)
    for _, t in ipairs(TABS) do
        local active = tb.aa_tab == t.id
        local b = btn(tb, t.label, function()
            tb.aa_tab = t.id; tb:refresh()
        end, { border = false, bold = active, size = 17, width = tab_w })
        tabs[#tabs + 1] = VerticalGroup:new{ align = "center", b,
            LineWidget:new{ dimen = Geom:new{ w = tab_w - S(24), h = S(3) },
                background = active and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE } }
    end
    local content = BUILD[tb.aa_tab](tb, W)
    -- the same height for every tab, so switching tabs doesn't move the page edge
    local target = math.floor(Screen:getHeight() * R(0.42))
    local pad = math.max(0, target - content:getSize().h)
    return VerticalGroup:new{ align = "left",
        tabs,
        LineWidget:new{ dimen = Geom:new{ w = W, h = S(1) }, background = Blitbuffer.COLOR_LIGHT_GRAY },
        gap(S(12)),
        content,
        VerticalSpan:new{ width = pad },
    }
end

return M
