-- Kinda interface size: one setting (Settings → Appearance → Interface size)
-- scales the toolbar, Aa, Settings, control centre, Go To, page browser and
-- Library menu. Home and the Library keep their own Kindle proportions.
local Screen = require("device").screen

local M = {}

M.SIZES = {
    { id = "standard", factor = 1.0 },
    { id = "large",    factor = 1.2 },
    { id = "xlarge",   factor = 1.4 },
}

function M.scale()
    local id = require("kinda/settings").get("ui_size")
    for _, s in ipairs(M.SIZES) do
        if s.id == id then return s.factor end
    end
    return 1.2
end

--- a length in KOReader's scaled units (icons, padding, spacing)
function M.S(v) return Screen:scaleBySize(v * M.scale()) end
--- a font size
function M.F(n) return math.floor(n * M.scale() + 0.5) end
--- a fraction of the screen height (row and bar heights)
function M.R(r) return r * M.scale() end

return M
