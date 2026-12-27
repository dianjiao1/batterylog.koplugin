-- The two chart screens: horizontal bars (drain per group) and a line (battery
-- level over time).

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local Widget = require("ui/widget/widget")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local function drawText(bb, x, y, text, face, max_width, align_right, color)
    local w = TextWidget:new{ text = text, face = face, max_width = max_width, fgcolor = color }
    local size = w:getSize()
    w:paintTo(bb, align_right and x - size.w or x, y)
    w:free()
    return size
end

local Canvas = Widget:extend{ width = 0, height = 0, painter = nil }

function Canvas:getSize() return Geom:new{ w = self.width, h = self.height } end

function Canvas:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    self.painter(bb, x, y, self.width, self.height)
end

-- A full screen with a title bar; swipes and page buttons turn pages.
local ChartScreen = InputContainer:extend{
    title = "",
    subtitle = nil,
    on_menu = nil,
    covers_fullscreen = true,
}

function ChartScreen:init()
    local width, height = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = width, h = height }
    self.page = 1
    local title_bar = TitleBar:new{
        width = width,
        title = self.title,
        subtitle = self.subtitle,
        with_bottom_line = true,
        left_icon = self.on_menu and "appbar.menu",
        left_icon_tap_callback = self.on_menu and function() self.on_menu(self) end,
        close_callback = function() self:onClose() end,
        show_parent = self,
    }
    local body = Canvas:new{
        width = width,
        height = height - title_bar:getSize().h,
        painter = function(...) self:paintBody(...) end,
    }
    self[1] = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0, padding = 0, margin = 0,
        VerticalGroup:new{ align = "left", title_bar, body },
    }
    if Device:isTouchDevice() then
        self.ges_events.Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } }
    end
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
        self.key_events.NextPage = { { Device.input.group.PgFwd } }
        self.key_events.PrevPage = { { Device.input.group.PgBack } }
    end
end

function ChartScreen:pageCount() return 1 end

function ChartScreen:turnPage(by)
    local page = math.max(1, math.min(self:pageCount(), self.page + by))
    if page ~= self.page then
        self.page = page
        UIManager:setDirty(self, "ui")
    end
    return true
end

function ChartScreen:onNextPage() return self:turnPage(1) end
function ChartScreen:onPrevPage() return self:turnPage(-1) end

function ChartScreen:onSwipe(_, ges)
    if ges.direction == "west" or ges.direction == "north" then return self:turnPage(1) end
    if ges.direction == "east" then return self:turnPage(-1) end
    if ges.direction == "south" then self:onClose() end
    return true
end

function ChartScreen:onShow()
    UIManager:setDirty(self, "ui")
    return true
end

function ChartScreen:onClose()
    UIManager:close(self, "ui")
    return true
end

------------------------------------------------------------ bars

-- bars = { { label, value, note, faint } }
local BarChart = ChartScreen:extend{ bars = nil, footer = nil }

function BarChart:rowsPerPage(height)
    return math.max(1, math.floor(height / Screen:scaleBySize(46)))
end

function BarChart:pageCount()
    return math.max(1, math.ceil(#self.bars / (self.per_page or 1)))
end

function BarChart:paintBody(bb, x, y, w, h)
    local face, small = Font:getFace("cfont", 18), Font:getFace("cfont", 14)
    local pad = Size.padding.large
    local footer_h = Screen:scaleBySize(44)
    if #self.bars == 0 then
        drawText(bb, x + pad, y + pad, _("Nothing recorded for this choice yet."), face, w - 2 * pad)
        return
    end
    self.per_page = self:rowsPerPage(h - footer_h - pad)
    self.page = math.min(self.page, self:pageCount())
    local max = 0
    for __, b in ipairs(self.bars) do max = math.max(max, b.value) end
    local row_h = Screen:scaleBySize(46)
    local inner = w - 2 * pad
    local first = (self.page - 1) * self.per_page
    for i = 1, self.per_page do
        local b = self.bars[first + i]
        if not b then break end
        local top = y + pad + (i - 1) * row_h
        local note = drawText(bb, x + w - pad, top, b.note, small, math.floor(inner * 0.6), true)
        drawText(bb, x + pad, top, b.label, face, inner - note.w - pad)
        local bar_w = max > 0 and math.floor(inner * math.max(b.value, 0) / max) or 0
        local bar_y = top + Screen:scaleBySize(26)
        local bar_h = Screen:scaleBySize(12)
        bb:paintRect(x + pad, bar_y + bar_h - 1, inner, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        bb:paintRect(x + pad, bar_y, math.max(bar_w, b.value > 0 and 2 or 0), bar_h,
            b.faint and Blitbuffer.COLOR_GRAY_9 or Blitbuffer.COLOR_BLACK)
    end
    local footer = self.footer or ""
    if self:pageCount() > 1 then
        footer = T(_("Page %1 of %2, swipe for more. %3"), self.page, self:pageCount(), footer)
    end
    drawText(bb, x + pad, y + h - footer_h + pad, footer, small, inner)
end

------------------------------------------------------------ level over time

-- points = { { ts, batt, mode, charging } }, from and to in unix time
local LineChart = ChartScreen:extend{ points = nil, from = 0, to = 0, footer = nil }

function LineChart:paintBody(bb, x, y, w, h)
    local small = Font:getFace("cfont", 14)
    local pad = Size.padding.large
    local left = x + Screen:scaleBySize(52)
    local right = x + w - pad
    local top = y + pad * 2
    local bottom = y + h - Screen:scaleBySize(90)
    local plot_w, plot_h = right - left, bottom - top
    local span = math.max(1, self.to - self.from)

    local function px(ts) return left + math.floor((ts - self.from) * plot_w / span) end
    local function py(batt) return bottom - math.floor(batt * plot_h / 100) end

    for level = 0, 100, 25 do
        bb:paintRect(left, py(level), plot_w, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        drawText(bb, left - pad, py(level) - Screen:scaleBySize(9), level .. "%", small, nil, true)
    end
    local label = span > 3 * 86400 and "%d %b" or "%a %H:%M"
    for i = 0, 3 do
        local ts = self.from + math.floor(span * i / 3)
        drawText(bb, i == 3 and right or px(ts), bottom + pad, os.date(label, ts), small, nil, i == 3)
    end

    local line = Screen:scaleBySize(3)
    local previous
    for __, p in ipairs(self.points) do
        local cx, cy = px(p.ts), py(p.batt)
        if previous then
            local x0, y0 = px(previous.ts), py(previous.batt)
            -- how the time up to this point was spent
            local mode = p.reason == "start" and "closed" or previous.mode
            local charging = previous.charging == 1 or p.batt > previous.batt
            local color = (charging and Blitbuffer.COLOR_GRAY_9)
                or (mode == "awake" and Blitbuffer.COLOR_BLACK)
                or (mode == "sleep" and Blitbuffer.COLOR_DARK_GRAY)
                or Blitbuffer.COLOR_GRAY
            local steps = math.max(1, cx - x0, math.abs(cy - y0))
            for i = 0, steps, math.max(1, line - 1) do
                local sx = x0 + math.floor((cx - x0) * i / steps)
                local sy = y0 + math.floor((cy - y0) * i / steps)
                bb:paintRect(sx, sy - math.floor(line / 2), line, line, color)
            end
            -- strip under the plot: black awake, gray asleep, blank when closed
            if mode ~= "closed" then
                bb:paintRect(x0, bottom + Screen:scaleBySize(36), math.max(1, cx - x0),
                    Screen:scaleBySize(mode == "awake" and 12 or 4), color)
            end
        end
        previous = p
    end
    drawText(bb, x + pad, y + h - Screen:scaleBySize(34), self.footer or "", small, w - 2 * pad)
end

return { BarChart = BarChart, LineChart = LineChart }
