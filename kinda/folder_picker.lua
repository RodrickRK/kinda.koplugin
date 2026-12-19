-- Kinda folder picker: choosing a folder the Kinda way, one list page per level.
--   Books                                           ✕
--   ─────────────────────────────────────────────────
--   Use "Books"                                     ✓
--   /mnt/us/Books
--   Calibre                                         ›
--   12 books · 3 folders
--   ...
-- ✕ goes back up a level (closing the top level cancels). The top level also
-- has "Other location…", KOReader's own picker, for storage outside the
-- device's folder (an Android SD card, say).
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local UIManager = require("ui/uimanager")

local M = {}

local function strip_slash(p) return (p and p ~= "/") and (p:gsub("/+$", "")) or p end
local function basename(p) return p == "/" and "/" or (p:match("([^/]+)/*$") or p) end
local function join(dir, name) return dir == "/" and ("/" .. name) or (dir .. "/" .. name) end

local data_dir
local function is_data_dir(p)
    if data_dir == nil then
        local ok, DS = pcall(require, "datastorage")
        data_dir = ok and strip_slash(DS:getDataDir()) or false
    end
    return data_dir and p == data_dir
end

-- subfolders (A–Z) and how many books sit directly in a folder
local function scan(dir)
    local ok_dr, DocumentRegistry = pcall(require, "document/documentregistry")
    local dirs, books = {}, 0
    local ok, iter, state = pcall(lfs.dir, dir)
    if not ok then return dirs, books end
    for name in iter, state do
        if name:sub(1, 1) ~= "." then
            local p = join(dir, name)
            local mode = lfs.attributes(p, "mode")
            if mode == "directory" and not name:match("%.sdr$") and not is_data_dir(p) then
                dirs[#dirs + 1] = name
            elseif mode == "file" and ok_dr and DocumentRegistry:hasProvider(p) then
                books = books + 1
            end
        end
    end
    table.sort(dirs, function(a, b) return a:lower() < b:lower() end)
    return dirs, books
end

local function summary(dir)
    local dirs, books = scan(dir)
    local parts = {}
    if books > 0 then parts[#parts + 1] = T(N_("1 book", "%1 books", books), books) end
    if #dirs > 0 then parts[#parts + 1] = T(N_("1 folder", "%1 folders", #dirs), #dirs) end
    return #parts > 0 and table.concat(parts, " · ") or _("Empty")
end

--- opts: start (folder), title (top level's title), use_text (e.g. "Add “%1”"),
--- on_pick(path) → true to finish, or false, message to stay open and say why.
function M.pick(opts)
    opts = opts or {}
    local pages = {}
    local function close_all()
        for i = #pages, 1, -1 do
            local p = pages[i]
            p.on_close = nil
            p:close()
        end
        pages = {}
    end
    local function open_level(dir, is_top)
        local page = require("kinda/list_page").show{
            title = is_top and (opts.title or _("Choose a folder")) or basename(dir),
            empty = _("Nothing here."),
            rows = function()
                local rows = {}
                rows[#rows + 1] = {
                    title = T(opts.use_text or _("Use “%1”"), basename(dir)),
                    subtitle = dir,
                    right = "✓",
                    on_tap = function()
                        local ok, done, why = pcall(opts.on_pick, dir)
                        if not ok then logger.warn("Kinda folder picker:", done); return end
                        if done then
                            close_all()
                        elseif why then
                            UIManager:show(require("ui/widget/infomessage"):new{ text = why, timeout = 4 })
                        end
                    end,
                }
                for __, name in ipairs((scan(dir))) do
                    local p = join(dir, name)
                    rows[#rows + 1] = {
                        title = name,
                        -- counted when the row is first drawn, so only visible pages cost anything
                        subtitle = function() return summary(p) end,
                        right = "›",
                        on_tap = function() open_level(p, false) end,
                    }
                end
                if is_top then
                    rows[#rows + 1] = {
                        title = _("Other location…"),
                        subtitle = _("Browse the whole device"),
                        right = "›",
                        on_tap = function()
                            local PathChooser = require("ui/widget/pathchooser")
                            UIManager:show(PathChooser:new{
                                select_directory = true, select_file = false, path = dir,
                                onConfirm = function(path)
                                    UIManager:nextTick(function()
                                        local ok, done, why = pcall(opts.on_pick, strip_slash(path))
                                        if ok and done then close_all()
                                        elseif ok and why then
                                            UIManager:show(require("ui/widget/infomessage"):new{ text = why, timeout = 4 })
                                        end
                                    end)
                                end,
                            })
                        end,
                    }
                end
                return rows
            end,
            on_close = function()
                for i = #pages, 1, -1 do
                    if pages[i].kinda_dir == dir then table.remove(pages, i) end
                end
            end,
        }
        if page then
            page.kinda_dir = dir
            pages[#pages + 1] = page
        end
        return page
    end
    local start = strip_slash(opts.start or "/")
    if lfs.attributes(start, "mode") ~= "directory" then start = "/" end
    return open_level(start, true) ~= nil
end

return M
