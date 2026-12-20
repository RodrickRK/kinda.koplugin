-- Kinda compat: one place for the KOReader calls that changed between
-- KOReader 2024.07 (the oldest Kinda supports) and today.
local M = {}

local function fmu() return require("apps/filemanager/filemanagerutil") end

--- Open a book, from the Library/Home (ui = FileManager) or from a book (ui = ReaderUI).
--- filemanagerutil.openFile only exists since KOReader 2026.03.
function M.open_file(ui, file)
    local u = fmu()
    if not ui then
        ui = require("apps/reader/readerui").instance or require("apps/filemanager/filemanager").instance
    end
    if u.openFile and ui then return u.openFile(ui, file) end
    if ui and ui.document then -- in a book
        if ui.document.file ~= file then ui:switchDocument(file) end
    elseif ui and ui.openFile then -- the Library
        ui:openFile(file)
    else
        require("apps/reader/readerui"):showReader(file)
    end
end

--- Save a book's summary (status, rating, note).
--- filemanagerutil.saveSummary only exists since KOReader 2024.11.
function M.save_summary(doc_settings, summary)
    local u = fmu()
    if u.saveSummary then return u.saveSummary(doc_settings, summary) end
    summary.modified = os.date("%Y-%m-%d", os.time())
    doc_settings:saveSetting("summary", summary)
    doc_settings:flush()
end

--- Save the collections file. Since KOReader 2025.04 write() takes a set of
--- changed collections; before, it took one name, and a set saved nothing.
--- With no argument every version saves them all.
function M.write_collections(rc)
    rc = rc or require("readcollection")
    rc:write()
end

return M
