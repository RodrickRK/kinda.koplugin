-- The Store's cart icon, drawn next to the search box on Home and in the Library.
local M = {}

local function icon_file()
    local src = (debug.getinfo(1, "S").source or ""):gsub("^@", "")
    local dir = src:match("^(.*)/store/cart%.lua$")
    return dir and (dir .. "/icons/cart.svg")
end

function M.enabled()
    return require("kinda/settings").get("store")
end

function M.paint(bb, x, y, size)
    local IconWidget = require("ui/widget/iconwidget")
    local file = icon_file()
    local ok, icon = pcall(IconWidget.new, IconWidget, { file = file, width = size, height = size, alpha = true })
    if ok and icon then
        icon:paintTo(bb, x, y)
        icon:free()
    end
end

function M.open()
    require("kinda/store/ui").show()
end

return M
