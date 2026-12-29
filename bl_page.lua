-- The one full-screen page everything is shown on. A page is described by a
-- list of blocks (bands, cells, rows, bars, a level chart...); this lays them
-- out for whatever size the screen has now, splits them into pages and handles
-- taps. Blocks run from edge to edge and touch: lines and bands divide them,
-- not blank space.

local Device = require("device")
local Draw = require("bl_draw")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local Text = require("bl_text")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local _ = require("bl_gettext")
local T = require("ffi/util").template
local Screen = Device.screen
local px, mm = Draw.px, Draw.mm

--- Calls fn, and shows what went wrong if it fails, such as a database that
-- can't be read. KOReader catches nothing that fails after a tap: it would stop.
local function guard(fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    logger.warn("batterylog:", result)
    UIManager:nextTick(function()
        UIManager:show(InfoMessage:new{ text = T(_("Battery log could not do that:\n%1"), Text.error(result)) })
    end)
    return true
end

------------------------------------------------------------ blocks

-- A block has height(width) and paint(bb, x, y, w, h, page), and may have
-- tap(page, x, y, w, h) (within the block), stretch (takes the room left over),
-- keep (stay on the same page as the next one) and free().
local Block = {}

local PAD = 17 -- at the sides, before scaling

-- text, or short (if there is one) where text is wider than room
local function fitting(text, short, room, caption)
    if not short then return text end
    local w = caption and Draw.caption(nil, 0, 0, text) or Draw.measure(text, { face = "small" }).w
    return w > room and short or text
end

--- What there is to say, largest first: each { text, face }, and each wraps. A
-- line is a space if there is nothing to say but it should keep its room. last:
-- nothing below that needs a line
function Block.statement(lines, last)
    local boxes = {}
    local block = {}
    function block.free()
        for __, box in ipairs(boxes) do box:free() end
        boxes = {}
    end
    function block.height(w)
        block.free()
        local h = px(20)
        for i, line in ipairs(lines) do
            boxes[i] = TextBoxWidget:new{ text = line[1], face = Draw.face[line[2] or "small"], width = w - 2 * px(PAD) }
            h = h + boxes[i]:getSize().h
        end
        return h
    end
    function block.paint(bb, x, y, w, h)
        local at = y + px(9)
        for __, box in ipairs(boxes) do
            box:paintTo(bb, x + px(PAD), at)
            at = at + box:getSize().h
        end
        if not last then Draw.across(bb, x, y + h - px(1), w) end
    end
    return block
end

--- Text that wraps. opts: face, rule (a line below)
function Block.text(text, opts)
    opts = opts or {}
    return Block.statement({ { text, opts.face or "normal" } }, not opts.rule)
end

--- A shaded band that names what follows, with a figure at the right. opts: tap,
-- short (for where the figure doesn't fit), list (a tap opens a list of choices,
-- so it has an arrow down, and is tall enough for a finger)
function Block.band(text, right, opts)
    opts = opts or {}
    local tap, short, list = opts.tap, opts.short, opts.list
    return {
        keep = true, tap = tap,
        height = function() return list and math.max(px(38), mm(7.5)) or px(30) end,
        paint = function(bb, x, y, w, h)
            bb:paintRect(x, y, w, h, Draw.band)
            Draw.across(bb, x, y, w)
            Draw.across(bb, x, y + h - px(1), w)
            local base = y + math.floor(h / 2) + px(4)
            local left, edge = x + px(PAD), x + w - px(PAD)
            if tap then
                Draw.icon(bb, edge - px(5), y + math.floor(h / 2), list and "caret-down" or "caret-right", 15)
                edge = edge - px(20)
            end
            local room = edge - left - px(12) - Draw.caption(nil, 0, 0, text)
            local right_w = right and Draw.caption(bb, edge, base, fitting(right, short, room, true),
                { align = "right", max = math.floor((edge - left) * 0.68) }) or 0
            Draw.caption(bb, left, base, text, { max = edge - left - right_w - px(12) })
        end,
    }
end

-- Calls fn(cell, left, width, i) for equal cells side by side; they meet exactly.
local function each(cells, w, fn)
    for i, c in ipairs(cells) do
        local left = math.floor((i - 1) * w / #cells)
        fn(c, left, math.floor(i * w / #cells) - left, i)
    end
end

local function tapCell(cells, inset)
    return function(page, tx, _y, w)
        each(cells, w - 2 * inset, function(c, left, cell_w)
            if c.tap and tx - inset >= left and tx - inset < left + cell_w then c.tap(page) end
        end)
    end
end

--- Figures side by side. A cell: caption, note (at the right of the caption),
-- before (small, before the figure), figure, unit, detail (wraps), short ({
-- caption, unit, detail } for where the full ones don't fit), mark (a warning), level (0 to 100: a battery bar), tap. opts: size ("huge", "figure",
-- "compact"), last (nothing below that brings its own line)
function Block.cells(cells, opts)
    opts = opts or {}
    local size = opts.size or "figure"
    local figure_h = size == "huge" and 62 or size == "figure" and 42 or 33
    local details
    local block = { tap = tapCell(cells, 0) }
    local function free()
        for __, d in pairs(details or {}) do d:free() end
        details = nil
    end
    block.free = free
    function block.height(w)
        free()
        details = {}
        local most = 0
        each(cells, w, function(c, _left, cell_w, i)
            if c.detail then
                local room = cell_w - 2 * px(PAD)
                details[i] = TextBoxWidget:new{ text = fitting(c.detail, c.short and c.short.detail, room), face = Draw.face.small, width = room }
                most = math.max(most, details[i]:getSize().h)
            end
            if c.level then most = math.max(most, px(17)) end
        end)
        return px(34 + figure_h) + most + px(12)
    end
    function block.paint(bb, x, y, w, h)
        each(cells, w, function(c, left, cell_w, i)
            left = x + left
            local inner, edge = left + px(PAD), left + cell_w - px(PAD)
            local base = y + px(23)
            if i > 1 then Draw.down(bb, left, y, h) end
            local note_w = c.note and Draw.caption(bb, edge, base, c.note, { align = "right" }) + px(8) or 0
            if c.tap and not c.note then
                Draw.icon(bb, edge - px(4), base - px(4), "caret-right", 14)
                note_w = px(18)
            end
            local at = inner
            if c.mark then
                Draw.warning(bb, at, base - px(12), px(15))
                at = at + px(21)
            end
            local short = c.short or {}
            local room = edge - at - note_w
            Draw.caption(bb, at, base, fitting(c.caption, short.caption, room, true), { max = room })
            base, at = y + px(27 + figure_h), inner
            if c.before then at = at + Draw.text(bb, at, base, c.before, { base = true }).w + px(5) end
            at = at + Draw.text(bb, at, base, c.figure, { base = true, face = size, max = edge - at }).w
            if c.unit then
                room = edge - at - px(7)
                Draw.text(bb, at + px(7), base, fitting(c.unit, short.unit, room), { base = true, face = "small", max = room })
            end
            local below = y + px(34 + figure_h)
            if c.level then
                local bar_w = edge - inner
                bb:paintBorder(inner, below + px(3), bar_w, px(10), px(1), Draw.ink)
                bb:paintRect(inner, below + px(3), math.floor(bar_w * c.level / 100), px(10), Draw.ink)
            elseif details and details[i] then details[i]:paintTo(bb, inner, below) end
        end)
        if not opts.last then Draw.across(bb, x, y + h - px(1), w) end
    end
    return block
end

--- One line of a list: text, sub (smaller, below), right (a caption), value
-- (plain text) or figure and unit, mark (a warning), tap, button (what a tap
-- does at once, in a box; without it a tap opens something, and a chevron says so)
-- fill(r), if given, adds the texts when the row is first painted: for long lists.
function Block.row(r)
    return {
        tap = r.tap,
        height = function() return math.max(r.tap and mm(8.5) or 0, px(r.sub and 60 or r.tap and 46 or 38)) end,
        paint = function(bb, x, y, w, h)
            if r.fill then
                r.fill(r)
                r.fill = nil
            end
            local left, right = x + px(PAD), x + w - px(PAD)
            local middle = y + math.floor(h / 2)
            local base = middle + px(r.sub and -3 or 6)
            if r.button then
                local box_w = Draw.measure(r.button, { face = "small" }).w + px(28)
                local box_h = math.min(h - px(12), px(40))
                bb:paintBorder(right - box_w, middle - math.floor(box_h / 2), box_w, box_h, px(1), Draw.ink)
                Draw.text(bb, right - math.floor(box_w / 2), middle + px(5), r.button, { base = true, face = "small", align = "center" })
                right = right - box_w - px(12)
            elseif r.tap then
                Draw.icon(bb, right - px(5), middle, "caret-right", 18)
                right = right - px(24)
            end
            local sub_right = right
            if r.right then
                -- beside both lines, or beside the first if there's no chevron to line up with
                local caption_w = Draw.caption(bb, right, r.sub and r.tap and middle + px(4) or base, r.right,
                    { align = "right", max = math.floor((right - left) * 0.62) })
                right = right - caption_w - px(12)
                if r.tap then sub_right = right end
            elseif r.figure then
                local unit_w = Draw.text(bb, right, middle + px(9), r.unit, { base = true, face = "small", align = "right" }).w
                right = right - unit_w - px(5)
                right = right - Draw.text(bb, right, middle + px(9), r.figure,
                    { base = true, face = "row", align = "right" }).w - px(12)
                sub_right = right
            elseif r.value then
                right = right - Draw.text(bb, right, base, r.value,
                    { base = true, face = "small", align = "right", max = math.floor((right - left) * 0.7) }).w - px(12)
            end
            if r.mark then
                Draw.warning(bb, left, base - px(14), px(17))
                left = left + px(25)
            end
            Draw.text(bb, left, base, r.text, { base = true, max = right - left })
            if r.sub then
                Draw.text(bb, x + px(PAD), base + px(21), r.sub,
                    { base = true, face = "small", max = sub_right - x - px(PAD) })
            end
            Draw.across(bb, x, y + h - px(1), w)
        end,
    }
end

--- Choices in joined boxes, the one in force solid black: { { text, selected, tap } }.
-- One without a tap is not available. With a label (at the left) and join (more
-- of them below), they are an option. One with list opens a list, and has an
-- arrow down; short is its text where the full one doesn't fit.
function Block.segments(cells, label, join)
    local function area(w)
        local left = px(PAD) + (label and math.floor(w * 0.2) or 0)
        return left, w - left - px(PAD)
    end
    return {
        height = function() return math.max(px(54), mm(7.5) + px(16)) - (join and px(8) or 0) end,
        paint = function(bb, x, y, w, h)
            local left_edge, inner = area(w)
            y, h = y + px(8), h - px(join and 8 or 16)
            if label then
                Draw.text(bb, x + px(PAD), y + math.floor(h / 2) + px(6), label, { base = true, max = left_edge - px(PAD) - px(8) })
            end
            x, w = x + left_edge, inner
            bb:paintBorder(x, y, w, h, px(1), Draw.ink)
            each(cells, w, function(c, left, cell_w, i)
                if i > 1 then Draw.down(bb, x + left, y, h, Draw.ink) end
                if c.selected then bb:paintRect(x + left, y, cell_w, h, Draw.ink) end
                if c.list then
                    local room = cell_w - px(38)
                    Draw.text(bb, x + left + px(10), y + math.floor(h / 2) + px(5), fitting(c.text, c.short, room), { base = true, face = "small", max = room })
                    Draw.icon(bb, x + left + cell_w - px(14), y + math.floor(h / 2), "caret-down", 14)
                    return
                end
                Draw.text(bb, x + left + math.floor(cell_w / 2), y + math.floor(h / 2) + px(5), c.text,
                    { base = true, face = "small", align = "center", max = cell_w - px(10),
                      color = c.selected and Draw.paper or not c.tap and Draw.off or nil })
            end)
        end,
        tap = function(page, tx, _y, w)
            local left_edge, inner = area(w)
            tapCell(cells, 0)(page, tx - left_edge, _y, inner)
        end,
    }
end

--- Steps back and forward, with where you are between them: text, prev, next
function Block.pager(p)
    return {
        height = function() return math.max(px(46), mm(8)) end,
        paint = function(bb, x, y, w, h)
            local cell, middle = px(56), y + math.floor(h / 2)
            Draw.icon(bb, x + math.floor(cell / 2), middle, p.prev and "caret-left" or "caret-left-off")
            Draw.icon(bb, x + w - math.floor(cell / 2), middle, p.next and "caret-right" or "caret-right-off")
            Draw.down(bb, x + cell, y, h)
            Draw.down(bb, x + w - cell, y, h)
            Draw.text(bb, x + math.floor(w / 2), middle + px(6), p.text,
                { base = true, align = "center", max = w - 2 * cell - px(16) })
            Draw.across(bb, x, y, w)
            Draw.across(bb, x, y + h - px(1), w)
        end,
        tap = function(page, tx, _y, w)
            if tx < w / 3 then
                if p.prev then p.prev(page) end
            elseif tx > w * 2 / 3 and p.next then p.next(page) end
        end,
    }
end

--- A bar across: label, note, parts ({ { share (0 to 1), style } }, end to end), tap
function Block.bar(b)
    return {
        tap = b.tap,
        height = function() return math.max(b.tap and mm(9) or 0, px(62)) end,
        paint = function(bb, x, y, w, h, page)
            local left, right = x + px(PAD), x + w - px(PAD)
            local top = y + math.floor((h - px(62)) / 2)
            if b.tap then
                Draw.icon(bb, right - px(5), y + math.floor(h / 2), "caret-right", 18)
                right = right - px(24)
            end
            local inner = right - left
            local note = Draw.text(bb, right, top + px(26), b.note,
                { base = true, face = "small", align = "right", max = math.floor(inner * 0.66) })
            Draw.text(bb, left, top + px(26), b.label, { base = true, max = inner - note.w - px(8) })
            local bar_y, bar_h = top + px(36), px(12)
            local from = left
            for __, part in ipairs(b.parts or {}) do
                local bar_w = math.min(math.floor(inner * part[1]), right - from)
                if part[1] > 0 then
                    bar_w = math.max(bar_w, px(3))
                    page:fill(bb, from, bar_y, bar_w, bar_h, part[2])
                    from = from + bar_w
                end
            end
            bb:paintRect(from, bar_y + bar_h - px(1), right - from, px(1), Draw.rule)
            Draw.across(bb, x, y + h - px(1), w)
        end,
    }
end

--- Standing bars. items: { { label, short (used by all if a label doesn't fit;
-- without it every other label is left out), value (above), sub (below the label), parts
-- (as for a bar, from the bottom up), current (label underlined), empty (nothing
-- to show: a dashed line), tap, opens (the tap opens a page: a chevron by the
-- label), sub_style (a sample of that fill before sub, to say what it's about)
-- } }; min: height
function Block.columns(items, min)
    local block = { stretch = true, tap = tapCell(items, px(PAD)) }
    function block.height() return px(min or 190) end
    function block.paint(bb, x, y, w, h, page)
        local subs = false
        for __, c in ipairs(items) do subs = subs or c.sub end
        local bottom = y + h - px(subs and 53 or 34)
        local room = bottom - y - px(34)
        x, w = x + px(PAD), w - 2 * px(PAD)
        local tight = false
        each(items, w, function(c, _left, cell_w)
            tight = tight or Draw.caption(nil, 0, 0, c.label) + (c.opens and px(15) or 0) > cell_w - px(3)
        end)
        -- the same for all: the chevron goes by the label or else by the sub, and samples only where there's room
        local by_sub, samples, size = false, true, px(11)
        each(items, w, function(c, _left, cell_w)
            local room = cell_w - px(6)
            by_sub = by_sub or c.opens and c.sub and Draw.caption(nil, 0, 0, tight and c.short or c.label) + px(18) > room or false
            samples = samples and (not c.sub or Draw.measure(c.sub, { face = "small" }).w + size + px(5) <= room)
        end)
        each(items, w, function(c, left, cell_w, i)
            local label = tight and (c.short or (#items - i) % 2 == 1 and "") or c.label
            local bar_w = math.min(px(60), math.floor(cell_w * 0.72))
            local middle = x + left + math.floor(cell_w / 2)
            local bar_x = middle - math.floor(bar_w / 2)
            local top = bottom
            if c.empty then
                for at = bar_x, bar_x + bar_w - px(4), px(9) do bb:paintRect(at, bottom - px(1), px(5), px(1), Draw.off) end
            else
                for __, part in ipairs(c.parts or {}) do
                    local part_h = math.floor(room * part[1])
                    if part_h > 0 then
                        page:fill(bb, bar_x, top - part_h, bar_w, part_h, part[2])
                        top = top - part_h
                    end
                end
                bb:paintRect(bar_x, bottom - px(1), bar_w, px(1), Draw.ink)
            end
            if c.value then
                Draw.text(bb, middle, top - px(8), c.value, { base = true, face = "small", align = "center", max = cell_w })
            end
            local shift = c.opens and not by_sub and px(7) or 0
            local label_w = Draw.caption(bb, middle - shift, bottom + px(19), label,
                { align = "center", max = tight and not c.short and 2 * cell_w or cell_w - 2 * shift })
            if c.opens and not by_sub then
                Draw.icon(bb, middle - shift + math.floor(label_w / 2) + px(9), bottom + px(15), "caret-right", 14)
            end
            if c.current and label_w > 0 then bb:paintRect(middle - math.floor(label_w / 2), bottom + px(22), label_w, px(1.5), Draw.ink) end
            if c.sub then
                local sample = c.sub_style and samples and not by_sub
                local chevron = c.opens and by_sub
                local at = middle + (sample and math.floor((size + px(5)) / 2) or chevron and -px(6) or 0)
                local sub_w = Draw.text(bb, at, bottom + px(41), c.sub, { base = true, face = "small", align = "center", max = cell_w - px(2) }).w
                if chevron then Draw.icon(bb, at + math.floor(sub_w / 2) + px(9), bottom + px(37), "caret-right", 14) end
                if sample then page:fill(bb, at - math.floor(sub_w / 2) - px(5) - size, bottom + px(41) - size, size, size, c.sub_style) end
            end
        end)
    end
    return block
end

--- Samples of the fills, each with its name. items: { { style, label } }; last:
-- nothing below that needs a line
function Block.legend(items, last)
    local function flow(w, fn)
        local x, y, line_h = 0, 0, px(24)
        for __, item in ipairs(items) do
            local item_w = (item.style and px(26) or 0) + Draw.measure(item.label, { face = "small" }).w
            if x > 0 and x + item_w > w - 2 * px(PAD) then x, y = 0, y + line_h end
            if fn then fn(item, x, y) end
            x = x + item_w + px(12)
        end
        return y + line_h
    end
    return {
        height = function(w) return #items > 0 and flow(w) + px(14) or 0 end,
        paint = function(bb, x, y, w, h, page)
            if h == 0 then return end
            flow(w, function(item, ix, iy)
                ix, iy = x + px(PAD) + ix, y + px(5) + iy
                if item.style then page:fill(bb, ix, iy + px(5), px(18), px(14), item.style) end
                Draw.text(bb, ix + (item.style and px(26) or 0), iy + px(17), item.label, { base = true, face = "small" })
            end)
            if not last then Draw.across(bb, x, y + h - px(1), w) end
        end,
    }
end

------------------------------------------------------------ the level chart

-- Whole-day marks for periods of days, clock times for shorter ones.
local function timeMarks(from, to)
    local marks, span = {}, to - from
    if span <= 2 * 86400 then
        local every = 1 -- on the hour, at most five of them
        for __, hours in ipairs({ 1, 2, 3, 6, 12 }) do
            every = hours
            if span / 3600 <= hours * 4.5 then break end
        end
        local d = os.date("*t", from)
        for hour = 0, 72, every do
            local ts = os.time{ year = d.year, month = d.month, day = d.day, hour = hour }
            if ts >= from and ts <= to then
                local text = Text.time(ts)
                if #marks == 0 or os.date("%H", ts) == "00" then text = os.date("%a ", ts) .. text end
                marks[#marks + 1] = { ts = ts, text = text }
            end
        end
    else
        local every = math.ceil(span / 86400 / 6)
        for i = 0, 6 do
            local ts = Text.dayStart(from, i * every)
            if ts >= from and ts <= to - span / 12 then
                marks[#marks + 1] = { ts = ts, text = os.date(span <= 8 * 86400 and "%a %d" or "%d %b", ts), align = "left" }
            end
        end
    end
    return marks
end

--- Battery level over time with a band below for how the time was spent.
-- c: timeline (Analysis.timeline), from, to, min (height), strip (show the band; without
-- it only charges are marked there), selected (a time to
-- mark, with a line and a ring), now (a dot at the end of the line), marks (moments on the line, oldest first: { ts, level, text, above:
-- over the chart, or else by the line, beside: start to the right of it }; a
-- text that has no room is left out), tap(page), or on_tap(time, page)
function Block.level(c)
    local block = { stretch = true, tap = c.tap }
    local function edges(x, w)
        local left = x + px(PAD) + px(40)
        return left, x + w - px(PAD) - left
    end
    function block.height() return px(c.min or 230) end
    function block.paint(bb, x, y, w, h, page)
        local left, plot_w = edges(x, w)
        local marks = c.marks or {}
        local top, bottom = y + px(#marks > 0 and 30 or 18), y + h - px(66)
        local span = math.max(1, c.to - c.from)
        local function tx(ts) return left + math.floor((math.max(c.from, math.min(c.to, ts)) - c.from) * plot_w / span) end
        local function ly(level) return bottom - math.floor(level * (bottom - top) / 100) end
        for level = 0, 100, bottom - top > px(120) and 25 or 50 do
            if level > 0 then Draw.dots(bb, left, ly(level), plot_w)
            else bb:paintRect(left, bottom, plot_w, px(1), Draw.ink) end
            Draw.caption(bb, left - px(7), ly(level) + px(4), level .. "%", { align = "right" })
        end
        local free = x -- where the next label can begin
        for __, m in ipairs(timeMarks(c.from, c.to)) do
            bb:paintRect(math.min(tx(m.ts), left + plot_w - 1), bottom, px(1), px(5), Draw.ink)
            local label_w, at = Draw.caption(nil, 0, 0, m.text), tx(m.ts)
            if m.align ~= "left" then
                at = math.max(left, math.min(at - math.floor(label_w / 2), left + plot_w - label_w))
            end
            if at >= free then
                Draw.caption(bb, at, bottom + px(19), m.text)
                free = at + label_w + px(10)
            end
        end
        -- the band: what the device was doing, or over many days just the charges
        local band_y, band_h = bottom + px(30), px(c.strip and 26 or 14)
        do
            local i, free = 1, left
            while c.timeline[i] do
                local first = c.timeline[i]
                local finish = first.end_ts
                while c.timeline[i + 1] and c.timeline[i + 1].state == first.state do
                    i = i + 1
                    finish = c.timeline[i].end_ts
                end
                local x0 = tx(first.start_ts)
                if c.strip then
                    page:fill(bb, x0, band_y, math.max(1, tx(finish) - x0), band_h, first.state)
                elseif first.state == "charging" then
                    local mark_w = math.max(px(10), tx(finish) - x0)
                    x0 = math.min(x0, left + plot_w - mark_w)
                    if x0 >= free then
                        page:fill(bb, x0, band_y, mark_w, band_h, "charging")
                        free = x0 + mark_w + px(2)
                    end
                end
                i = i + 1
            end
        end
        -- the line itself; nothing is drawn across time that isn't known
        local thick, line, end_x, end_y = px(2.5), {}, nil, nil
        local selected_y
        for __, r in ipairs(c.timeline) do
            if r.state ~= "off" and r.state ~= "unknown" and r.end_ts > r.start_ts then
                local s, e = math.max(r.start_ts, c.from), math.min(r.end_ts, c.to)
                local slope = (r.batt_end - r.batt_start) / (r.end_ts - r.start_ts)
                local x0, x1 = tx(s), tx(e)
                local y0 = ly(r.batt_start + slope * (s - r.start_ts))
                local y1 = ly(r.batt_start + slope * (e - r.start_ts))
                end_x, end_y = x1, y1
                if c.selected and c.selected >= s and c.selected <= e then
                    selected_y = ly(r.batt_start + slope * (c.selected - r.start_ts))
                end
                line[#line + 1] = { x0, y0, x1, y1 }
                local steps = math.max(1, x1 - x0, math.abs(y1 - y0))
                for i = 0, steps, math.max(1, thick - 1) do
                    bb:paintRect(math.min(x0 + math.floor((x1 - x0) * i / steps), left + plot_w - thick),
                        y0 + math.floor((y1 - y0) * i / steps) - math.floor(thick / 2), thick, thick,
                        Draw.ink)
                end
            end
        end
        -- does the line run through this box?
        local function crossed(x0, y0, x1, y1)
            for __, s in ipairs(line) do
                local a, ya, b, yb = s[1], s[2], s[3], s[4]
                if a <= x1 and b >= x0 then
                    local slope = b > a and (yb - ya) / (b - a) or 0
                    local from, to = ya + slope * (math.max(a, x0) - a), yb - slope * (b - math.min(b, x1))
                    if math.min(from, to) <= y1 and math.max(from, to) >= y0 then return true end
                end
            end
        end
        local taken = {}
        for i = #marks, 1, -1 do -- the newest first: older ones make room
            local m = marks[i]
            local mx, my = tx(m.ts), ly(m.level)
            local label_w, up, down = Draw.caption(nil, 0, 0, m.text), px(12), px(3)
            local middle = mx - math.floor(label_w / 2)
            local places = m.above and { { m.beside and mx or middle, top - px(9) } }
                or m.beside and { { mx + px(10), my + px(5) }, { mx, my + px(20) } }
                or { { middle, my + px(20) } }
            for __, p in ipairs(places) do
                local x0, base = math.max(left, math.min(p[1], left + plot_w - label_w)), p[2]
                local x1, fits = x0 + label_w, x0 + label_w <= left + plot_w and base + down < bottom
                for __, t in ipairs(taken) do
                    if x0 < t[3] + px(8) and x1 > t[1] - px(8) and base - up < t[4] and base + down > t[2] then fits = false end
                end
                if fits and (m.above or not crossed(x0, base - up, x1, base + down)) then
                    Draw.caption(bb, x0, base, m.text)
                    taken[#taken + 1] = { x0, base - up, x1, base + down }
                    break
                end
            end
            bb:paintCircle(math.min(math.max(mx, left + px(1)), left + plot_w - px(3)), my, px(3.5), Draw.ink)
        end
        if c.now and end_x then
            local r = px(5)
            bb:paintCircle(math.min(end_x, x + w - r - 1), end_y, r, Draw.ink)
        end
        if c.selected then
            local last = c.timeline[#c.timeline]
            if not selected_y and last and c.selected >= last.end_ts then selected_y = end_y end
            local sx, ring = tx(c.selected), px(6)
            bb:paintRect(sx, top, px(1.5), bottom - top, Draw.ink)
            if selected_y then
                bb:paintCircle(sx, selected_y, ring, Draw.ink)
                bb:paintCircle(sx, selected_y, ring - px(2.5), Draw.paper)
            end
        end
    end
    if c.on_tap then
        function block.tap(page, tap_x, _y, w)
            local left, plot_w = edges(0, w)
            local share = math.max(0, math.min(1, (tap_x - left) / plot_w))
            c.on_tap(c.from + share * (c.to - c.from), page)
        end
    end
    return block
end

------------------------------------------------------------ the page

-- build(page, compact) -> { title, subtitle (a caption at the right), blocks,
-- side (blocks that go beside the others on a wide screen), tabs ({ { icon,
-- text, selected, tap } }, at the bottom), menu, back and forward (page turns
-- past the last page, such as the next day), undo (what going back does
-- first), fit }. With fit, it should all be on one page: it's tried with
-- compact = 0, then 1 and 2.
local Page = InputContainer:extend{
    -- For SimpleUI. It brings its home screen back only after a full-screen page
    -- with a name (or a title bar): without one, sleeping here loses it. But it
    -- also closes the home screen when such a page opens, unless told to keep it.
    name = "batterylog",
    _sui_keep_homescreen = true,
    covers_fullscreen = true,
}

local shown = {} -- the open pages, the one on top last
local passed = false -- whether a gesture has gone to the screen below since the first page opened

-- The book, or else the file browser, that the pages are open over.
local function below()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    return ReaderUI and ReaderUI.instance or FileManager and FileManager.instance or nil
end

-- KOReader sends actions, such as a gesture's, to the window on top, and what
-- that doesn't use to its active_widgets: hand it on from there. Touches and
-- keys are the page's alone.
local INPUT = { onGesture = true, onKeyPress = true, onKeyRepeat = true, onKeyRelease = true, onTextInput = true }
local actions = {
    handleEvent = function(_self, event)
        local ui = below()
        if INPUT[event.handler] or not ui then return false end
        ui:handleEvent(event)
        return true -- or the page this one was opened from would hand it on as well
    end,
}

function Page:init()
    local ui = below()
    if ui then self.disable_double_tap = ui.disable_double_tap end
    self.active_widgets = { actions }
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.page_no = 1
    self:layout()
    local range = function() return self.dimen end
    if Device:isTouchDevice() then
        self.ges_events.TapPage = { GestureRange:new{ ges = "tap", range = range } }
        self.ges_events.Swipe = { GestureRange:new{ ges = "swipe", range = range } }
    end
    if Device:hasKeys() then
        self.key_events.GoBack = { { Device.input.group.Back } }
        self.key_events.NextPage = { { Device.input.group.PgFwd } }
        self.key_events.PrevPage = { { Device.input.group.PgBack } }
    end
end

function Page:fill(...)
    if Draw.fill(...) then self.colored = true end
end

local function freeBlocks(def)
    for __, list in ipairs({ def.blocks, def.side or {} }) do
        for __, b in ipairs(list) do
            if b.free then b.free() end
        end
    end
end

-- Places blocks in a column; returns pages of { block, x, y, w, h }.
local function place(blocks, x, y0, w, avail)
    local pages, y, current = {}, 0, {}
    local function finish()
        local extra, stretchy = avail - y, 0
        for __, p in ipairs(current) do stretchy = stretchy + (p.block.stretch and 1 or 0) end
        local shift = 0
        for __, p in ipairs(current) do
            p.y = p.y + shift
            if p.block.stretch and extra > 0 then
                local add = math.floor(extra / stretchy)
                p.h, shift = p.h + add, shift + add
            end
        end
        pages[#pages + 1] = current
        current, y = {}, 0
    end
    local heights = {} -- the block after a band is asked for twice, and wraps its text each time
    local function height(b)
        heights[b] = heights[b] or b.height(w)
        return heights[b]
    end
    for i, b in ipairs(blocks) do
        local h = math.min(height(b), avail)
        local need = h
        if b.keep and blocks[i + 1] then need = need + height(blocks[i + 1]) end
        if y > 0 and y + need > avail then finish() end
        current[#current + 1] = { block = b, x = x, y = y0 + y, w = w, h = h }
        y = y + h
    end
    if #current > 0 or #pages == 0 then finish() end
    return pages
end

local HEADER, CELL, TABS = 50, 52, 62 -- before scaling

--- What the page shows has changed while it was under another: it is laid out
-- again when it's next painted.
function Page:changed() self.stale = true end

function Page:layout()
    self.stale = nil
    self.dimen.w, self.dimen.h = Screen:getWidth(), Screen:getHeight()
    local w, h = self.dimen.w, self.dimen.h
    local top = math.max(px(HEADER), mm(8))
    local tabs_h, bottom, pager_h
    for compact = 0, 2 do
        local def = self.build(self, compact)
        -- only now: if building fails, what was there stays
        if compact == 0 and self.def then freeBlocks(self.def) end
        self.def = def
        tabs_h = def.tabs and math.max(px(TABS), mm(9)) or 0
        bottom = h - tabs_h
        pager_h = Block.pager({}).height()
        local avail = bottom - top
        self.pages, self.split = nil, nil
        if def.side and w > h then
            local half = math.floor(w * 0.5)
            self.pages = place(def.blocks, 0, top, half, avail)
            local beside = place(def.side, half, top, w - half, avail)
            if #self.pages == 1 and #beside == 1 then
                for __, p in ipairs(beside[1]) do table.insert(self.pages[1], p) end
                self.split = half
            else
                self.pages = nil
            end
        end
        if not self.pages then
            local blocks = {}
            for __, b in ipairs(def.blocks) do blocks[#blocks + 1] = b end
            for __, b in ipairs(def.side or {}) do blocks[#blocks + 1] = b end
            self.pages = place(blocks, 0, top, w, avail)
            if #self.pages > 1 and not (def.fit and compact < 2) then
                self.pages = place(blocks, 0, top, w, avail - pager_h)
            end
        end
        if #self.pages == 1 or not def.fit or compact == 2 then break end
        freeBlocks(def)
    end
    self.header = Geom:new{ x = 0, y = 0, w = w, h = top }
    self.tabs = self.def.tabs and Geom:new{ x = 0, y = bottom, w = w, h = tabs_h } or nil
    self.footer = #self.pages > 1 and Geom:new{ x = 0, y = bottom - pager_h, w = w, h = pager_h } or nil
    self.page_no = math.max(1, math.min(self.page_no, #self.pages))
end

-- Title, and a cell for each thing the page can do: back at the left, the
-- menu and closing everything at the right.
function Page:paintHeader(bb, x, y)
    local def, w, h = self.def, self.header.w, self.header.h
    local cell, middle = px(CELL), y + math.floor(h / 2)
    local left, right = x + px(PAD), x + w - cell
    if not def.tabs then
        Draw.icon(bb, x + math.floor(cell / 2), middle, "arrow-left", 22)
        Draw.down(bb, x + cell, y, h)
        left = x + cell + px(PAD)
    end
    Draw.icon(bb, right + math.floor(cell / 2), middle, "x", 22)
    Draw.down(bb, right, y, h)
    if def.menu then
        right = right - cell
        Draw.icon(bb, right + math.floor(cell / 2), middle, "dots-three", 24)
        Draw.down(bb, right, y, h)
    end
    right = right - px(12)
    local base = middle + px(8)
    local title_w = Draw.text(bb, left, base, def.title, { base = true, face = "title", max = right - left }).w
    if def.subtitle then
        local room = right - left - title_w - px(16)
        if room >= Draw.caption(nil, 0, 0, def.subtitle) then
            Draw.caption(bb, right, base - px(2), def.subtitle, { align = "right" })
        end
    end
    Draw.across(bb, x, y + h - px(1.5), w, Draw.ink, px(1.5))
end

function Page:paintTabs(bb, x, y)
    local t = self.tabs
    y = y + t.y
    each(self.def.tabs, t.w, function(tab, left, w, i)
        local middle = x + left + math.floor(w / 2)
        if i > 1 then Draw.down(bb, x + left, y, t.h) end
        Draw.icon(bb, middle, y + math.floor(t.h * 0.36), tab.icon, 23)
        Draw.caption(bb, middle, y + math.floor(t.h * 0.82), tab.text, { align = "center", max = w - px(4) })
        if tab.selected then Draw.invert(bb, x + left, y, w, t.h) end
    end)
    Draw.across(bb, x, y, t.w, Draw.ink)
end

function Page:paintTo(bb, x, y)
    -- turned since: also for pages under others, which get no event
    if self.stale or self.dimen.w ~= Screen:getWidth() or self.dimen.h ~= Screen:getHeight() then guard(self.layout, self) end
    self.colored = false
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Draw.paper)
    for __, p in ipairs(self.pages[self.page_no]) do
        p.block.paint(bb, x + p.x, y + p.y, p.w, p.h, self)
    end
    if self.split then
        Draw.down(bb, x + self.split, y + self.header.h, self.dimen.h - self.header.h - (self.tabs and self.tabs.h or 0))
    end
    if self.footer then
        local f, block = self.footer, Block.pager{
            text = T(_("%1 of %2"), self.page_no, #self.pages),
            prev = self.page_no > 1, next = self.page_no < #self.pages,
        }
        block.paint(bb, x, y + f.y, f.w, f.h)
    end
    self:paintHeader(bb, x, y)
    if self.tabs then self:paintTabs(bb, x, y) end
    self.shown_at = self.shown_at or time.now()
end

-- A page with colour on it is refreshed like a page of a book with a picture:
-- that brings the colours out, and flashes only as often as KOReader's setting
-- for full refreshes says. It must not name a region, or KOReader takes it for
-- a part of the screen, and shows it without its colours if flashing is to be
-- avoided. Everything else, and taps that only move a mark, needs less.
function Page:refresh(quick)
    UIManager:setDirty(self, function()
        if self.colored and not quick then return "partial", nil, true end
        return "ui", self.dimen
    end)
end

--- Builds the page again after something it shows was changed.
function Page:rebuild(quick)
    if not quick then self.page_no = 1 end
    self:layout()
    self:refresh(quick)
end

--- Shows something else in the same window.
function Page:replace(build)
    local before = self.build
    self.build = build
    local ok, err = pcall(self.rebuild, self)
    if not ok then
        self.build = before
        error(err, 0)
    end
    self.shown_at = nil
end

function Page:turn(by)
    local to = self.page_no + by
    if to >= 1 and to <= #self.pages then
        self.page_no = to
        self:refresh()
    elseif by > 0 and self.def.forward then self.def.forward(self)
    elseif by < 0 and self.def.back then self.def.back(self) end
    return true
end

function Page:onNextPage() return self:turn(1) end
function Page:onPrevPage() return self:turn(-1) end

-- the Back key and the arrow: undoes a step within the page first, if it has one
function Page:onGoBack()
    if self.def.undo then self.def.undo(self) else self:onClose() end
    return true
end
-- Returns false where there is nothing to tap.
function Page:onTapPage(_arg, ges)
    -- the rest of a burst of taps was meant for the page before this one
    if self.closing or not self.shown_at or time.now() - self.shown_at < time.ms(400) then return true end
    local x, y = ges.pos.x, ges.pos.y
    if y < self.header.h then
        local cell = px(CELL)
        if x >= self.header.w - cell then
            -- Not before the other taps that came with this one are done: the main
            -- menu's button is right below X, and SimpleUI doesn't bring its home
            -- screen back while a menu is open.
            self.closing = true
            UIManager:nextTick(function() self:closeAll() end)
        elseif self.def.menu and x >= self.header.w - 2 * cell then self.def.menu(self)
        elseif not self.def.tabs and x < cell * 2 then self:onGoBack()
        else return false end
        return true
    end
    if self.tabs and y >= self.tabs.y then
        each(self.def.tabs, self.tabs.w, function(tab, left, w)
            if x >= left and x < left + w and not tab.selected then tab.tap(self) end
        end)
        return true
    end
    if self.footer and y >= self.footer.y then
        if x < self.footer.w / 3 then self:onPrevPage()
        elseif x > self.footer.w * 2 / 3 then self:onNextPage() end
        return true
    end
    for __, p in ipairs(self.pages[self.page_no]) do
        if p.block.tap and x >= p.x and x < p.x + p.w and y >= p.y and y < p.y + p.h then
            p.block.tap(self, x - p.x, y - p.y, p.w, p.h)
            return true
        end
    end
    return false
end

function Page:onSwipe(_arg, ges)
    if ges.direction == "west" or ges.direction == "north" then return self:turn(1) end
    if ges.direction == "east" then return self:turn(-1) end
    if ges.direction == "south" then self:onGoBack() end
    return true
end

for __, name in ipairs({ "onTapPage", "onSwipe", "onNextPage", "onPrevPage", "onGoBack" }) do
    local handler = Page[name]
    Page[name] = function(...) return guard(handler, ...) end
end
Page.onBack = Page.onGoBack -- the "Back" action of a gesture

-- Whether a touch zone of the book or file browser belongs to a gesture the
-- user set up, and not to KOReader's own menus and page turns: those of the
-- Gestures plugin, and Live Light's slides along the edges.
local function isGesture(ui, id)
    local plugin = ui.gestures
    return id == "multiswipe" or plugin and plugin.gestures and plugin.gestures[id] ~= nil
        or id:find("livelight_", 1, true) ~= nil
end

-- KOReader gives gestures only to the window on top. This does with one what the
-- book or file browser below would have done. Returns whether it did anything.
function Page:pass(ges)
    local ui = below()
    if not ui then return false end
    -- while touch is turned off, only gestures set to work regardless do
    local off = InputContainer.onGesture == InputContainer._onGestureFiltered
    local ok, done = pcall(function()
        for __, zone in ipairs(ui._ordered_touch_zones or {}) do
            local id = zone.def.id
            if isGesture(ui, id) and zone.gs_range:match(ges)
                and not (off and not ui:isGestureAlwaysActive(id, ges.multiswipe_directions)) then
                passed = true
                if zone.handler(ges) then return true end
            end
        end
        return false
    end)
    if not ok then logger.warn("batterylog: gesture:", done) end
    return not ok or done
end

-- As in a book, a swipe that starts at an edge goes to the gestures first. A tap
-- goes to what it hits on the page first.
function Page:onGesture(ges)
    if self.closing then return true end
    if ges.ges == "swipe" and self:pass(ges) then return true end
    if InputContainer.onGesture(self, ges) then return true end
    return ges.ges ~= "swipe" and self:pass(ges)
end

-- The page on top gets this first: let what's below turn the screen.
function Page:onSetRotationMode(mode)
    if mode == nil or mode == Screen:getRotationMode() then return end
    local ui = below()
    if not ui then Screen:setRotationMode(mode)
    else (ui.view or ui):onSetRotationMode(mode) end
    guard(self.layout, self)
    UIManager:setDirty(self, "full")
    return true
end

function Page:onShow()
    shown[#shown + 1] = self
    self:refresh()
    return true
end

function Page:onCloseWidget()
    freeBlocks(self.def)
    if self.on_close then self.on_close() end
    for i = #shown, 1, -1 do
        if shown[i] == self then table.remove(shown, i) end
    end
    if #shown == 0 then
        Draw.free()
        passed = false
    end
end

--- Closes this page and those it was opened from.
function Page:closeAll()
    for i = #shown, 1, -1 do shown[i]:onClose() end
end

--- The book or file browser below is closing, such as to go home: show what comes instead.
local function belowClosed()
    if #shown > 0 then shown[#shown]:closeAll() end
end

--- The book below went to another page. If a gesture did that, show the book.
-- (Turning the screen changes the page numbers too.)
local function bookMoved()
    local top = shown[#shown]
    if passed and top and top.dimen.w == Screen:getWidth() then top:closeAll() end
end

function Page:onClose()
    UIManager:close(self, "ui")
    return true
end

return { Page = Page, Block = Block, guard = guard, bookMoved = bookMoved, belowClosed = belowClosed }
