-- Fills, text, icons and lines for the pages. The look follows Kobalt, an e-ink
-- reader: serif figures, small spaced capitals for captions, thin rules from edge
-- to edge, and solid black for what is selected. Every meaning has its own
-- pattern, so it reads on a black-and-white screen; on a colour one the large
-- fills are tinted too.

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local FontList = require("fontlist")
local RenderImage = require("ui/renderimage")
local RenderText = require("ui/rendertext")
local TextWidget = require("ui/widget/textwidget")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local Screen = Device.screen

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)") or "./" -- this plugin's folder

-- KOReader up to v2026.07 looks for every font inside its own fonts folder, even
-- one given as a path, so the way here starts from there. Newer versions also
-- take "./" and "/" paths, which is the second try. If neither loads: KOReader's font.
local FROM_FONTS = (DIR:match("^/") and ("../"):rep(20) or "../") .. DIR:gsub("^%.?/", "") .. "fonts/"

local function face(file, size, fallback)
    local found
    if lfs.attributes(FontList.fontdir .. "/" .. FROM_FONTS .. file, "mode") == "file" then
        found = Font:getFace(FROM_FONTS .. file, size)
    elseif lfs.attributes(DIR .. "fonts/" .. file, "mode") == "file" then
        found = Font:getFace((DIR:match("^%.?/") and "" or "./") .. DIR .. "fonts/" .. file, size)
    end
    return found or Font:getFace(fallback or "cfont", size)
end

local SERIF, SANS, MONO = "InstrumentSerif-Regular.ttf", "IBMPlexSans-Regular.ttf", "IBMPlexMono-Regular.ttf"

local Draw = {
    face = {
        huge = face(SERIF, 62), figure = face(SERIF, 40), compact = face(SERIF, 32), row = face(SERIF, 28), title = face(SERIF, 24),
        normal = face(SANS, 17), small = face(SANS, 14.5), caption = face(MONO, 12, "infont"),
    },
    -- the grays e-ink has levels for; text is always black, since gray text is dithered
    band = Blitbuffer.Color8(0xDD), divider = Blitbuffer.Color8(0xBB), rule = Blitbuffer.Color8(0x99),
    off = Blitbuffer.Color8(0x88), ink = Blitbuffer.COLOR_BLACK, paper = Blitbuffer.COLOR_WHITE,
}

function Draw.px(n) return Screen:scaleBySize(n) end
-- the size of a finger, whatever the screen
function Draw.mm(n) return math.ceil(n * Screen:getDPI() / 25.4) end
local px = Draw.px

-- gray: on black-and-white. color: instead of it, far apart in brightness as
-- well as hue, since Kaleido screens wash colours out. hatch: black stripes on
-- top. dots: black dots on it, between two thin lines. outline: a border only. "rough" marks a figure there's too little data for.
local STYLES = {
    awake = { gray = Blitbuffer.COLOR_BLACK, color = "#0A4A9C" },
    sleep = { gray = Blitbuffer.COLOR_GRAY, color = "#9ED8A8" },
    charging = { gray = Blitbuffer.COLOR_WHITE, color = "#FFB648", hatch = true },
    closed = { gray = Blitbuffer.COLOR_WHITE, dots = true },
    other = { gray = Blitbuffer.COLOR_WHITE, outline = true }, -- not the one it's about
    charted = { gray = Blitbuffer.COLOR_BLACK }, -- records in charts, and those kept out of them
    compressed = { gray = Blitbuffer.COLOR_WHITE, dots = true },
    rough = { gray = Blitbuffer.COLOR_WHITE, outline = true },
}

-- Draws one of the fills; true if it used colour (the page then needs a colour
-- refresh). Time that isn't known has no style and stays blank.
function Draw.fill(bb, x, y, w, h, style)
    local s = STYLES[style]
    if not s or w < 1 or h < 1 then return false end
    -- at night the screen is inverted, colours included: stay with gray there
    local colored = s.color and Screen:isColorEnabled() and not Screen.night_mode
    if colored then
        local color = Blitbuffer.colorFromString(s.color)
        if Device:hasBGRFrameBuffer() then color.r, color.b = color.b, color.r end
        bb:paintRectRGB32(x, y, w, h, color) -- paintRect would turn it gray
    else
        bb:paintRect(x, y, w, h, s.gray)
    end
    if s.hatch then bb:hatchRect(x, y, w, h, px(2), Blitbuffer.COLOR_BLACK) end
    if s.dots then
        local size, step = px(1.5), px(5)
        local row = 0
        for at = y + px(3), y + h - size - px(1), step do
            for left = x + (row % 2 == 0 and px(1) or px(1) + math.floor(step / 2)), x + w - size, step do
                bb:paintRect(left, at, size, size, Blitbuffer.COLOR_BLACK)
            end
            row = row + 1
        end
        Draw.across(bb, x, y, w, Draw.off)
        Draw.across(bb, x, y + h - px(1), w, Draw.off)
    end
    if s.outline or s.hatch then bb:paintBorder(x, y, w, h, math.min(px(1), w, h), Blitbuffer.COLOR_BLACK) end
    return colored
end

--- Edge-to-edge line across; color defaults to the light divider.
function Draw.across(bb, x, y, w, color, thick) bb:paintRect(x, y, w, thick or px(1), color or Draw.divider) end
--- Line down, between cells.
function Draw.down(bb, x, y, h, color) bb:paintRect(x, y, px(1), h, color or Draw.rule) end

--- Dots along a line across.
function Draw.dots(bb, x, y, w)
    local size = px(1)
    for at = x, x + w - size, size * 4 do bb:paintRect(at, y, size, size, Draw.off) end
end

--- One line of text. opts: face, max (width), align ("right", "center": x
--  is then that edge or the middle), color, base (y is the baseline, not the
--  top). Returns its size.
function Draw.text(bb, x, y, text, opts)
    opts = opts or {}
    if opts.max and opts.max < 1 then return { w = 0, h = 0 } end
    local w = TextWidget:new{ text = text, face = Draw.face[opts.face or "normal"],
                              max_width = opts.max, fgcolor = opts.color }
    local size = w:getSize()
    if opts.align == "right" then x = x - size.w
    elseif opts.align == "center" then x = x - math.floor(size.w / 2) end
    if bb then w:paintTo(bb, x, opts.base and y - w:getBaseline() or y) end
    w:free()
    return size
end

function Draw.measure(text, opts) return Draw.text(nil, 0, 0, text, opts) end

local function upper(text)
    local ok, Utf8Proc = pcall(require, "ffi/utf8proc")
    return ok and Utf8Proc.uppercase_dumb and Utf8Proc.uppercase_dumb(text) or text:upper()
end

--- A caption: spaced monospace capitals, cut off at max with "…". y is the baseline.
-- opts: max, align, color. Returns its width.
function Draw.caption(bb, x, y, text, opts)
    opts = opts or {}
    local font, gap = Draw.face.caption, px(1)
    local glyphs, w = {}, 0
    local function glyph(char) return RenderText:getGlyph(font, ffiUtil.utf8charcode(char) or 63) end
    local function add(g)
        glyphs[#glyphs + 1] = g
        w = w + g.ax + gap
    end
    for __, char in ipairs(util.splitToChars(upper(text))) do
        local g = glyph(char)
        if g then add(g) end
    end
    if opts.max and w - gap > opts.max then
        local dots = glyph("…")
        local room = opts.max - (dots and dots.ax or 0)
        while #glyphs > 0 and w > room do w = w - table.remove(glyphs).ax - gap end
        if dots and w <= room then add(dots) end
    end
    w = math.max(0, w - gap)
    if not bb then return w end
    if opts.align == "right" then x = x - w
    elseif opts.align == "center" then x = x - math.floor(w / 2) end
    for __, g in ipairs(glyphs) do
        bb:colorblitFrom(g.bb, x + g.l, y - g.t, 0, 0, g.bb:getWidth(), g.bb:getHeight(), opts.color or Draw.ink)
        x = x + g.ax + gap
    end
    return w
end

local icons = {}

--- An icon from this plugin's icons folder, centred on x, y.
function Draw.icon(bb, x, y, name, size)
    size = px(size or 20)
    local key = name .. size
    icons[key] = icons[key] or RenderImage:renderSVGImageFile(DIR .. "icons/" .. name .. ".svg", size, size)
    local i = icons[key]
    if i then
        bb:alphablitFrom(i, x - math.floor(i:getWidth() / 2), y - math.floor(i:getHeight() / 2), 0, 0,
            i:getWidth(), i:getHeight())
    end
end

--- Lets go of the icons, when the last page closes.
function Draw.free()
    for key, i in pairs(icons) do
        i:free()
        icons[key] = nil
    end
end

--- White on black, for what is selected.
function Draw.invert(bb, x, y, w, h) bb:invertRect(x, y, w, h) end

--- A white exclamation mark on black.
function Draw.warning(bb, x, y, size)
    bb:paintRect(x, y, size, size, Blitbuffer.COLOR_BLACK)
    local bar = math.max(2, math.floor(size / 7))
    local cx = x + math.floor((size - bar) / 2)
    bb:paintRect(cx, y + math.floor(size * 0.2), bar, math.floor(size * 0.38), Blitbuffer.COLOR_WHITE)
    bb:paintRect(cx, y + math.floor(size * 0.7), bar, bar, Blitbuffer.COLOR_WHITE)
end

return Draw
