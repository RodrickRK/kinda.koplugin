-- Kinda layout: like a Kindle, every book opens with the same layout (font,
-- size, line spacing, margins, boldness) — unless you've changed that book's
-- layout yourself, in which case it keeps yours.
--
-- The shared layout is KOReader's own default layout (copt_* and cre_font in
-- its settings), so new books use it with nothing extra. Books KOReader has
-- already opened store their own copy; Kinda ignores that copy when the book
-- opens, unless the book is marked as changed by you (kinda_custom_layout).
--   * Changing size, spacing, margins, boldness or font while reading marks
--     the book as yours.
--   * Aa → Layout → "Use for all books" makes the current layout the shared one.
--   * Aa → Layout → "Reset" puts a book you changed back on the shared layout.
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local logger = require("logger")

local M = {}

local CUSTOM = "kinda_custom_layout"

-- per-book key -> where its shared value lives in KOReader's settings
local KEYS = {
    { doc = "copt_font_size", name = "font_size" },
    { doc = "copt_line_spacing", name = "line_spacing" },
    { doc = "copt_h_page_margins", name = "h_page_margins" },
    { doc = "copt_t_page_margin", name = "t_page_margin" },
    { doc = "copt_b_page_margin", name = "b_page_margin" },
    { doc = "copt_sync_t_b_page_margins", name = "sync_t_b_page_margins" },
    { doc = "copt_font_base_weight", name = "font_base_weight" },
    { doc = "copt_render_dpi", name = "render_dpi" },             -- zoom: changes how big everything is
    { doc = "copt_embedded_css", name = "embedded_css" },         -- publisher styles (0 = off)
    { doc = "copt_embedded_fonts", name = "embedded_fonts" },     -- publisher fonts (0 = off)
}

M.suppress = false -- true while Kinda itself changes the layout

function M.enabled() return require("kinda/settings").get("same_layout") end

local changed -- defined below

function M.is_custom(ui)
    if not (ui and ui.doc_settings) then return false end
    if ui.doc_settings:readSetting(CUSTOM) then return true end
    return changed(ui)
end

-- drop a book's own layout so KOReader's defaults (the shared layout) apply
local function strip(ds)
    if not ds or ds:readSetting(CUSTOM) then return end
    for __, k in ipairs(KEYS) do ds:delSetting(k.doc) end
    ds:delSetting("font_face")
end

local function flat(v)
    if type(v) == "table" then return table.concat(v, ",") end
    return v
end

-- the book's live layout settings; when KOReader saves a book it's closing, the
-- document is already gone, but its modules still hold the same settings table
local function conf(ui)
    return (ui.document and ui.document.configurable)
        or (ui.config and ui.config.configurable)
        or (ui.font and ui.font.configurable)
end

local function current(ui)
    local c = conf(ui) or {}
    local t = {}
    for __, k in ipairs(KEYS) do t[k.doc] = flat(c[k.name]) end
    t.cre_font = ui.font and ui.font.font_face
    return t
end

-- the shared layout, as stored in KOReader's default settings
local function shared()
    local t = {}
    for __, k in ipairs(KEYS) do t[k.doc] = flat(G_reader_settings:readSetting(k.doc)) end
    t.cre_font = G_reader_settings:readSetting("cre_font")
    return t
end

-- does this book's layout differ from the shared layout?
changed = function(ui)
    if not conf(ui) then return false end
    local now, want = current(ui), shared()
    for key, v in pairs(want) do
        if v ~= nil and now[key] ~= nil and tostring(now[key]) ~= tostring(v) then return true end
    end
    return false
end

-- kept for main.lua: nothing to remember any more, the shared layout is the reference
function M.snapshot(ui) ui.kinda_layout_ready = true end

--- When KOReader saves the book: if the layout changed since it opened, the
--- book keeps its own layout from now on.
function M.check(ui)
    if M.suppress or not M.enabled() or not ui.doc_settings then return end
    if ui.doc_settings:readSetting(CUSTOM) then return end
    if changed(ui) then ui.doc_settings:saveSetting(CUSTOM, true) end
end

--- A layout change while reading: this book now keeps its own layout.
function M.mark_custom(ui)
    if M.suppress or not M.enabled() then return end
    if not (ui and ui.doc_settings) then return end
    if not ui.doc_settings:readSetting(CUSTOM) and changed(ui) then
        ui.doc_settings:saveSetting(CUSTOM, true)
    end
end

--- Make the current book's layout the shared one.
function M.use_for_all(ui)
    local c = ui.document and ui.document.configurable
    if not c then return end
    for __, k in ipairs(KEYS) do
        if c[k.name] ~= nil then G_reader_settings:saveSetting(k.doc, c[k.name]) end
    end
    if ui.font and ui.font.font_face then G_reader_settings:saveSetting("cre_font", ui.font.font_face) end
    ui.doc_settings:delSetting(CUSTOM)
    G_reader_settings:flush()
    local InfoMessage = require("ui/widget/infomessage")
    UIManager:show(InfoMessage:new{
        text = _("Every book now opens with this layout, except books whose layout you change yourself."),
        timeout = 3,
    })
end

--- Put a book you changed back on the shared layout.
function M.reset(ui)
    local c = ui.document and ui.document.configurable
    if not c then return end
    M.suppress = true
    local ok, err = pcall(function()
        local face = G_reader_settings:readSetting("cre_font")
        if face and ui.font then ui.font:onSetFont(face) end
        local size = G_reader_settings:readSetting("copt_font_size")
        if size then ui:handleEvent(Event:new("SetFontSize", size)) end
        local ls = G_reader_settings:readSetting("copt_line_spacing")
        if ls then ui:handleEvent(Event:new("SetLineSpace", ls)) end
        local hm = G_reader_settings:readSetting("copt_h_page_margins")
        if type(hm) == "table" then
            c.h_page_margins = { hm[1], hm[2] }
            ui:handleEvent(Event:new("SetPageHorizMargins", { hm[1], hm[2] }))
        end
        local tm, bm = G_reader_settings:readSetting("copt_t_page_margin"), G_reader_settings:readSetting("copt_b_page_margin")
        if tm then c.t_page_margin = tm; ui:handleEvent(Event:new("SetPageTopMargin", tm)) end
        if bm then c.b_page_margin = bm; ui:handleEvent(Event:new("SetPageBottomMargin", bm)) end
        local w = G_reader_settings:readSetting("copt_font_base_weight")
        if w then c.font_base_weight = w; ui:handleEvent(Event:new("SetFontBaseWeight", w)) end
        local css = G_reader_settings:readSetting("copt_embedded_css")
        if css ~= nil then ui:handleEvent(Event:new("ToggleEmbeddedStyleSheet", css == 1)) end
        local fonts = G_reader_settings:readSetting("copt_embedded_fonts")
        if fonts ~= nil then ui:handleEvent(Event:new("ToggleEmbeddedFonts", fonts == 1)) end
    end)
    M.suppress = false
    if not ok then logger.warn("Kinda layout reset:", err) end
    ui.doc_settings:delSetting(CUSTOM)
end

--- Kinda's reading defaults, like a Kindle: normal margins and line spacing,
--- justified text, no hyphenation, and the book's own (publisher) fonts and
--- styles off. They become KOReader's defaults once (the first start of this
--- version). Margins and spacing are always set then; the others only where you
--- hadn't chosen something yourself. Anything you change afterwards is kept.
function M.apply_defaults()
    if G_reader_settings:readSetting("kinda_reading_defaults_done") then return end
    local function unset(key) return G_reader_settings:readSetting(key) == nil end
    -- the layout itself starts at Kinda's "Normal" margins (about 5% of the page
    -- width per side, see kinda/aa_sheet.lua) and KOReader's medium line spacing,
    -- even if something was saved before; you can change it again in Aa
    local m = G_defaults and G_defaults:readSetting("DCREREADER_CONFIG_H_MARGIN_SIZES_XX_LARGE")
    if type(m) == "table" then m = m[1] end
    m = tonumber(m) or 30
    G_reader_settings:saveSetting("copt_h_page_margins", { m, m })
    local ls = G_defaults and tonumber(G_defaults:readSetting("DCREREADER_CONFIG_LINE_SPACE_PERCENT_MEDIUM")) or 100
    G_reader_settings:saveSetting("copt_line_spacing", ls)
    if unset("copt_embedded_css") then G_reader_settings:saveSetting("copt_embedded_css", 0) end
    if unset("copt_embedded_fonts") then G_reader_settings:saveSetting("copt_embedded_fonts", 0) end
    if unset("hyphenation") then G_reader_settings:makeFalse("hyphenation") end
    -- justified text, unless you already picked an alignment
    local tweaks = G_reader_settings:readSetting("style_tweaks")
    if tweaks == nil then
        local ok, CssTweaks = pcall(require, "ui/data/css_tweaks")
        tweaks = {}
        if ok and CssTweaks and CssTweaks.DEFAULT_GLOBAL_STYLE_TWEAKS then
            for k, v in pairs(CssTweaks.DEFAULT_GLOBAL_STYLE_TWEAKS) do tweaks[k] = v end
        end
    end
    local aligned = false
    for __, id in ipairs({ "text_align_most_left", "text_align_all_left",
                           "text_align_most_justify", "text_align_all_justify" }) do
        if tweaks[id] ~= nil then aligned = true end
    end
    if not aligned then tweaks.text_align_most_justify = true end
    G_reader_settings:saveSetting("style_tweaks", tweaks)
    G_reader_settings:saveSetting("kinda_reading_defaults_done", true)
    G_reader_settings:flush()
end

--- While a book is being opened, hand it the shared layout.
function M.install()
    local ok_d, err_d = pcall(M.apply_defaults)
    if not ok_d then logger.warn("Kinda reading defaults:", err_d) end
    -- once: ignore publisher page margins (KOReader's own style tweak), so every
    -- book's text sits inside the same margins. It stays changeable in KOReader.
    if M.enabled() and not G_reader_settings:readSetting("kinda_margin_tweak_done") then
        local tweaks = G_reader_settings:readSetting("style_tweaks") or {}
        if tweaks.margin_body_0 == nil then tweaks.margin_body_0 = true end
        G_reader_settings:saveSetting("style_tweaks", tweaks)
        G_reader_settings:saveSetting("kinda_margin_tweak_done", true)
    end
    local ReaderUI = require("apps/reader/readerui")
    local DocSettings = require("docsettings")
    -- every time KOReader saves a book (closing it, or its periodic save), check
    -- whether you changed its layout
    local orig_save = ReaderUI.saveSettings
    ReaderUI.saveSettings = function(self, ...)
        local ok, err = pcall(M.check, self)
        if not ok then logger.warn("Kinda layout check:", err) end
        return orig_save(self, ...)
    end
    local orig_init = ReaderUI.init
    ReaderUI.init = function(self, ...)
        if not M.enabled() then return orig_init(self, ...) end
        local orig_open = DocSettings.open
        DocSettings.open = function(...)
            local ds = orig_open(...)
            local ok, err = pcall(strip, ds)
            if not ok then logger.warn("Kinda layout:", err) end
            return ds
        end
        local ok, r = pcall(orig_init, self, ...)
        DocSettings.open = orig_open
        if not ok then error(r, 0) end
        return r
    end
end

return M
