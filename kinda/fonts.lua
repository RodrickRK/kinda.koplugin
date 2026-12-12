-- Kinda fonts: a Kindle-like reading font.
--
-- Kinda bundles Literata (SIL Open Font License, in kinda.koplugin/fonts), a
-- free typeface Google made for reading books on screens. Kindle's Bookerly
-- is Amazon's and can't be shipped with Kinda, but if you copy your own
-- Bookerly files into KOReader's fonts folder Kinda prefers it.
--
-- KOReader only scans its own fonts folder (plus a device-specific external
-- one), so Kinda adds its bundled folder to that scan. The reading font is
-- only changed while it's still KOReader's stock font or the one Kinda chose
-- earlier: a font you picked yourself is never replaced.
local logger = require("logger")

local M = {}

M.BOOKERLY = "Bookerly"
M.LITERATA = "Literata"
local STOCK_FONT = "Noto Serif" -- KOReader's default reading font

local function plugin_dir()
    local src = (debug.getinfo(1, "S").source or ""):gsub("^@", "")
    return src:match("^(.*)/kinda/fonts%.lua$")
end

function M.dir()
    local d = plugin_dir()
    return d and (d .. "/fonts")
end

-- add our fonts to KOReader's list (once it has already been built)
local function add_late(FontList, orig_read, dir)
    local before = {}
    for _, p in ipairs(FontList.fontlist) do before[p] = true end
    local mark = {}
    orig_read(FontList, dir, mark)
    local added = {}
    for _, p in ipairs(FontList.fontlist) do
        if not before[p] then added[#added + 1] = p end
    end
    for _, p in ipairs(added) do
        for _, v in ipairs(FontList.fontinfo[p] or {}) do
            local nlist = FontList.fontnames[v.name] or {}
            FontList.fontnames[v.name] = nlist
            table.insert(nlist, v)
        end
    end
    table.sort(FontList.fontlist)
    -- the reading engine may already be running: register them there too
    local cre = package.loaded["libs/libkoreader-cre"]
    if cre and cre.registerFont then
        for _, p in ipairs(added) do
            local ok, err = pcall(cre.registerFont, p)
            if not ok then logger.warn("Kinda fonts: couldn't register", p, err) end
        end
    end
end

local installed = false
function M.install()
    if installed then return end
    local dir = M.dir()
    local lfs = require("libs/libkoreader-lfs")
    if not (dir and lfs.attributes(dir, "mode") == "directory") then return end
    local ok, FontList = pcall(require, "fontlist")
    if not (ok and FontList and FontList._readList) then return end
    installed = true
    local orig_read = FontList._readList
    -- scan our folder whenever KOReader scans its own (same "seen" marks, so
    -- KOReader's font cache keeps our entries instead of dropping them)
    FontList._readList = function(self, d, mark)
        orig_read(self, d, mark)
        if d == self.fontdir then orig_read(self, dir, mark) end
    end
    if FontList.fontlist and FontList.fontlist[1] then
        local ok2, err = pcall(add_late, FontList, orig_read, dir)
        if not ok2 then logger.warn("Kinda fonts:", err) end
    end
end

--- Is a font family installed? (KOReader's font list, by family name)
function M.has(name)
    local ok, FontList = pcall(require, "fontlist")
    if not ok then return false end
    pcall(FontList.getFontList, FontList)
    if FontList.fontnames and FontList.fontnames[name] and #FontList.fontnames[name] > 0 then return true end
    local want = name:lower()
    for _, p in ipairs(FontList.fontlist or {}) do
        local base = (p:match("([^/]+)$") or ""):lower()
        if base:sub(1, #want) == want then return true end
    end
    return false
end

--- The Kindle-like font to use: your own Bookerly if you added it, otherwise Literata.
function M.preferred()
    if M.has(M.BOOKERLY) then return M.BOOKERLY end
    if M.has(M.LITERATA) then return M.LITERATA end
end

--- Make the preferred font the reading font, unless you chose another one yourself.
function M.apply_default()
    if not require("kinda/settings").get("kindle_font") then return end
    local pref = M.preferred()
    if not pref then return end
    local cur = G_reader_settings:readSetting("cre_font")
    local ours = G_reader_settings:readSetting("kinda_default_font")
    local untouched = cur == nil or cur == ours or (ours == nil and cur == STOCK_FONT)
    if not untouched then return end
    if cur ~= pref then
        G_reader_settings:saveSetting("cre_font", pref)
        logger.info("Kinda fonts: reading font set to", pref)
    end
    G_reader_settings:saveSetting("kinda_default_font", pref)
    G_reader_settings:flush()
end

--- Font families in the order Aa lists them: Bookerly, Literata, then the rest.
function M.sort(faces)
    local rank = { [M.BOOKERLY] = 1, [M.LITERATA] = 2 }
    table.sort(faces, function(a, b)
        local ra, rb = rank[a] or 3, rank[b] or 3
        if ra ~= rb then return ra < rb end
        return a < b
    end)
    return faces
end

return M
