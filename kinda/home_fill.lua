-- Home fill: Home only reads KOReader's book info cache (the cover browser's
-- database), which normally fills when the Library shows a book. A book that
-- has never been shown there has no cover and only its file name as a title.
-- When Home opens, ask KOReader to read just the books on Home in the
-- background, then redraw Home once when they're done.
local UIManager = require("ui/uimanager")
local logger = require("logger")

local M = {}

local POLL = 2       -- seconds between checks
local MAX_WAIT = 180 -- give up waiting after this long

local job -- { files = {...}, task = fn, on_done = fn, waited = n }

local function bim()
    local ok, BIM = pcall(require, "bookinfomanager")
    if ok and type(BIM) == "table" and BIM.getBookInfo and BIM.extractInBackground
            and BIM.isExtractingInBackground then
        return BIM
    end
end

-- A book needs reading when it has no finished row yet, its cover was never
-- looked for, or it failed before (retried every time Home opens).
local function missing(BIM, file)
    local ok, bi = pcall(BIM.getBookInfo, BIM, file, false)
    if not ok then return false end
    if not bi then return true end
    if bi._no_provider or bi._is_directory then return false end
    if bi.unsupported then return true end
    if (tonumber(bi.in_progress) or 0) > 0 then return true end
    if not bi.cover_fetched then return true end
    return false
end

function M.stop()
    if not job then return end
    UIManager:unschedule(job.task)
    local BIM = bim()
    if BIM and BIM:isExtractingInBackground() then
        pcall(BIM.terminateBackgroundJobs, BIM)
    end
    job = nil
end

--- files: list of paths shown on Home. specs: { max_cover_w, max_cover_h }.
--- on_done(): called once, when at least one book got its info.
function M.start(files, specs, on_done)
    M.stop()
    local BIM = bim()
    if not BIM then return end
    local todo, seen = {}, {}
    for _, f in ipairs(files) do
        if f and not seen[f] then
            seen[f] = true
            if missing(BIM, f) then
                todo[#todo + 1] = { filepath = f, cover_specs = specs }
            end
        end
    end
    if #todo == 0 then return end
    local ok, started = pcall(BIM.extractInBackground, BIM, todo)
    if not ok or started == false then
        logger.warn("Kinda Home: couldn't start reading book info:", started)
        return
    end
    logger.info("Kinda Home: reading info for", #todo, "books in the background")
    local this = { files = todo, on_done = on_done, waited = 0 }
    this.task = function()
        if job ~= this then return end
        this.waited = this.waited + POLL
        local left = 0
        for _, t in ipairs(this.files) do
            if missing(BIM, t.filepath) then left = left + 1 end
        end
        local busy = BIM:isExtractingInBackground()
        if left > 0 and busy and this.waited < MAX_WAIT then
            UIManager:scheduleIn(POLL, this.task)
            return
        end
        job = nil
        if left < #this.files and this.on_done then
            local ok2, err = pcall(this.on_done)
            if not ok2 then logger.warn("Kinda Home: redraw failed:", err) end
        end
    end
    job = this
    UIManager:scheduleIn(POLL, this.task)
end

return M
