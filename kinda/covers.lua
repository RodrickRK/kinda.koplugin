-- Kinda covers: in the Library's cover grid, every cover fills the same
-- book-shaped (2:3) tile, cropping what overflows, like a Kindle. KOReader
-- otherwise fits each cover inside its cell, so wide and narrow covers end up
-- different sizes.
--
-- KOReader's cover tile (MosaicMenuItem) is private to the cover browser
-- plugin, so it's found through MosaicMenu's functions. After KOReader builds
-- a tile, Kinda swaps its cover image for a filled one; everything else on
-- the tile (progress, marks, title-only covers) stays KOReader's.
local logger = require("logger")

local M = {}

local function enabled() return require("kinda/settings").get("library_covers_fill") end

local function find_item_class(MosaicMenu)
    for __, f in pairs(MosaicMenu) do
        if type(f) == "function" then
            for i = 1, 80 do
                local name, value = debug.getupvalue(f, i)
                if not name then break end
                if name == "MosaicMenuItem" and type(value) == "table" then return value end
            end
        end
    end
end

-- the same tile for every book: 2:3, as big as the cell allows
local function tile_size(max_w, max_h)
    local w = math.min(max_w, math.floor(max_h * 2 / 3))
    local h = math.min(max_h, math.floor(w * 3 / 2))
    return w, h
end

local function fill(item)
    if not (item._has_cover_image and item.filepath) then return end
    local BookInfoManager = require("bookinfomanager")
    local bookinfo = BookInfoManager:getBookInfo(item.filepath, true)
    if not (bookinfo and bookinfo.cover_bb and bookinfo.has_cover and not bookinfo.ignore_cover) then return end
    local Blitbuffer = require("ffi/blitbuffer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local Geom = require("ui/geometry")
    local ImageWidget = require("ui/widget/imagewidget")
    local Size = require("ui/size")

    local border = Size.border.thin
    local dimen = Geom:new{ w = item.width, h = item.height }
    local tw, th = tile_size(item.width - 2 * border, item.height - 2 * border)
    local cw, ch = bookinfo.cover_bb:getWidth(), bookinfo.cover_bb:getHeight()
    if cw < 1 or ch < 1 then return end
    local scale = math.max(tw / cw, th / ch) -- fill the tile; the overflow is cropped
    local image = ImageWidget:new{
        image = bookinfo.cover_bb,
        scale_factor = scale,
        width = tw, height = th, -- crop to the tile, centred
    }
    image:_render()
    local widget = CenterContainer:new{
        dimen = dimen,
        FrameContainer:new{
            width = tw + 2 * border, height = th + 2 * border,
            margin = 0, padding = 0, bordersize = border,
            dim = item.file_deleted,
            color = item.file_deleted and Blitbuffer.COLOR_DARK_GRAY or nil,
            image,
        },
    }
    local old = item._underline_container[1]
    item._underline_container[1] = widget
    if old then old:free() end
end

local installed = false
function M.installed() return installed end

--- Hook the cover tile. Called at start-up and again when the Library opens:
--- the cover browser plugin may not be loadable yet the first time.
function M.install()
    if installed then return true end
    local ok, MosaicMenu = pcall(require, "mosaicmenu")
    if not ok or type(MosaicMenu) ~= "table" then return false end -- not loaded yet
    local Item = find_item_class(MosaicMenu)
    if not (Item and Item.update) then
        logger.warn("Kinda: cover tile not found; covers keep KOReader's sizes")
        return false
    end
    installed = true
    local orig_update = Item.update
    Item.update = function(self, ...)
        local r = orig_update(self, ...)
        if enabled() then
            -- no "has a description" box beside the cover (a Kindle has none)
            self.has_description = nil
            local ok2, err = pcall(fill, self)
            if not ok2 then logger.warn("Kinda covers:", err) end
        end
        return r
    end
    return true
end

return M
