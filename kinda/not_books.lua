-- Kinda: files that live among your books but aren't books.
--
--   * Helper files: the launcher scriptlets (*.sh) and JAILBROKEN.txt that a
--     Kindle jailbreak puts in the documents folder. The Kindle's own home
--     screen needs them; in the Library they're just clutter.
--   * Kindle dictionaries (MOBI/AZW files with a dictionary language in their
--     header). KOReader can't use them for lookups, and building a cover for a
--     big one (the Oxford Dictionary of English is 49 MB) crashes KOReader's
--     cover builder on low-memory Kindles, which stops covers for every book
--     after it. Hiding them keeps the Library loading.
--
-- Both can be turned off under Tools → Kinda. Nothing is moved or deleted.
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local M = {}

local HELPER_NAMES = {
    ["JAILBROKEN.txt"] = true,
}

local MOBI_EXT = { azw = true, azw3 = true, mobi = true, prc = true }

local function settings() return require("kinda/settings") end

local function basename(p) return p and (p:match("([^/]+)$") or p) end

local function u32(s, i)
    local a, b, c, d = s:byte(i, i + 3)
    if not d then return nil end
    return ((a * 256 + b) * 256 + c) * 256 + d
end

local function u16(s, i)
    local a, b = s:byte(i, i + 1)
    if not b then return nil end
    return a * 256 + b
end

--- Is this a jailbreak helper file (launcher scriptlet or JAILBROKEN.txt)?
function M.is_helper(name)
    name = basename(name)
    if not name then return false end
    if HELPER_NAMES[name] then return true end
    local lower = name:lower()
    if lower:match("%.sh$") then return true end
    -- crash reports the Kindle's own reader software drops into documents,
    -- e.g. cvm_21978_..._crash_Dec_12_23.04.34_2026.txt
    return lower:match("^cvm_.*_crash_.*%.txt$") ~= nil
end

-- dictionary check results, keyed by path .. size (files rarely change in place)
local dict_cache = {}

--- Does the MOBI header say this is a dictionary (headword index, or EXTH 531/532)?
local function read_is_dictionary(path)
    local f = io.open(path, "rb")
    if not f then return false end
    local result = false
    local ok, err = pcall(function()
        local head = f:read(78 + 8)
        if not head or #head < 86 or head:sub(61, 68) ~= "BOOKMOBI" then return end
        local r0 = u32(head, 79)
        if not r0 then return end
        f:seek("set", r0)
        local rec = f:read(16384)
        if not rec or #rec < 0x84 or rec:sub(17, 20) ~= "MOBI" then return end
        -- dictionaries have an orthographic (headword) index; books have 0xFFFFFFFF here
        local orth_index = u32(rec, 0x38 + 1)
        if orth_index and orth_index ~= 0xFFFFFFFF then result = true; return end
        local mobi_len = u32(rec, 21)
        local exth_flags = u32(rec, 0x80 + 1)
        if not (mobi_len and exth_flags) or exth_flags % 128 < 64 then return end -- no EXTH
        local e = 16 + mobi_len + 1
        if rec:sub(e, e + 3) ~= "EXTH" then return end
        local count = u32(rec, e + 8) or 0
        local p = e + 12
        for _ = 1, math.min(count, 500) do
            local t, l = u32(rec, p), u32(rec, p + 4)
            if not (t and l) or l < 8 then return end
            -- 531/532: dictionary input/output language (547 is "InMemory", on every Calibre AZW3)
            if t == 531 or t == 532 then result = true; return end
            p = p + l
        end
    end)
    f:close()
    if not ok then logger.dbg("Kinda: couldn't read header of", path, err) end
    return result
end

function M.is_dictionary(path)
    if not path then return false end
    local ext = path:match("%.([^./]+)$")
    if not (ext and MOBI_EXT[ext:lower()]) then return false end
    local size = lfs.attributes(path, "size")
    if not size then return false end
    local key = path .. "\0" .. size
    local v = dict_cache[key]
    if v == nil then
        v = read_is_dictionary(path)
        dict_cache[key] = v
    end
    return v
end

--- Should the Library and Home leave this file out?
function M.hidden(path, name)
    name = name or basename(path)
    local S = settings()
    if S.get("hide_helper_files") and M.is_helper(name) then return true end
    if path and S.get("hide_dictionaries") and M.is_dictionary(path) then return true end
    return false
end

--- Is this FileChooser KOReader's file browser (the Library)?
--- Newer KOReader marks it with is_fm; 2025.04 to 2026.07.1 name it "filemanager";
--- 2024.x gives it filemanager = the FileManager (no other chooser has that).
function M.is_library(chooser)
    return chooser ~= nil and (chooser.is_fm == true or chooser.name == "filemanager"
        or chooser.filemanager ~= nil)
end

-- false when KOReader has no status filter of its own (before 2025.04)
M.native_status_filter = nil

-- ---------------------------------------------------------------- Library hook
local installed = false
function M.install()
    if installed then return end
    local ok, FileChooser = pcall(require, "ui/widget/filechooser")
    if not (ok and FileChooser and FileChooser.show_file) then return end
    installed = true
    -- Older KOReader has no status filter (ALL / READING / FINISHED): Kinda does it.
    -- Checked before anything of Kinda's creates FileChooser.show_filter.
    if M.native_status_filter == nil then
        M.native_status_filter = FileChooser.show_filter ~= nil
    end
    local getStatus
    if not M.native_status_filter then
        local saved = G_reader_settings:readSetting("show_filter")
        FileChooser.show_filter = type(saved) == "table" and saved or {}
        local ok_u, fmu = pcall(require, "apps/filemanager/filemanagerutil")
        getStatus = ok_u and fmu and fmu.getStatus
    end
    local orig_show_file = FileChooser.show_file
    FileChooser.show_file = function(self, filename, fullpath)
        if not orig_show_file(self, filename, fullpath) then return false end
        -- only the file browser (Library), not path pickers or other choosers
        if not M.is_library(self) then return true end
        if M.hidden(fullpath, filename) then return false end
        if getStatus and fullpath then
            local st = FileChooser.show_filter and FileChooser.show_filter.status
            if type(st) == "table" and not st[getStatus(fullpath)] then return false end
        end
        return true
    end
end

return M
