-- Shortcuts from Overview. Only load the longer histories on request.
local Analysis = require("bl_analysis")
local Block = require("bl_page").Block
local Dashboard = require("bl_dashboard")
local Text = require("bl_text")
local _ = require("bl_gettext")
local T = require("ffi/util").template

local Diagnostics = {}
local DAY = 86400

function Diagnostics.measurements(store, a, days)
    local since = a.now - days * DAY
    local coverage = Analysis.coverage(store, since, a.now)
    local blocks = {}
    local function add(block) blocks[#blocks + 1] = block end
    local function rate(g)
        return g and Text.exact(g) or _("No reading recorded")
    end
    local waiting = coverage.known == 0 and not a.reading
    if waiting then
        add(Block.band(_("Reading left")))
        add(Block.statement{
            { _("Waiting for the first readings"), "row" },
            { _("The estimate uses up to 60 days of reading history.") },
        })
    else
        local count = 0
        for _, s in ipairs(Analysis.sleeps(store, since)) do
            if s.start_ts >= since and s.end_ts <= a.now then count = count + 1 end
        end
        local reading = Analysis.total(store, { filters = Analysis.reading(), since = since, till = a.now })
        add(Block.band(_("Reading left"), T(_("Last %1 days"), a.reading_days)))
        add(Block.row{ text = a.reading and a.reading.solid and a.reading.rate > 0 and _("Based on reading drain")
                            or _("Too early to estimate"), sub = rate(a.reading) })
        add(Block.band(_("Observations"), Dashboard.periodLabel(days)))
        add(Block.row{ text = _("Reading drain"), sub = rate(reading) })
        add(Block.row{ text = _("Sleeps of at least an hour"), right = tostring(count) })
    end
    add(Block.band(_("Recording coverage"), Dashboard.periodLabel(days)))
    add(Block.row{ text = _("Recorded"), right = Text.duration(coverage.known) })
    if coverage.gaps > 0 then
        add(Block.row{ text = _("Gaps after recording began"), right = Text.duration(coverage.gaps) })
    end
    if coverage.before > 0 then
        add(Block.row{ text = _("Before recording began"), right = Text.duration(coverage.before) })
    end
    local total = coverage.gauge + coverage.percent
    if total > 0 then
        local share = coverage.gauge / total
        local pct = math.floor(100 * share + 0.5)
        add(Block.band(_("Drain source"), _("Time off charge")))
        add(Block.bar{ label = _("Fuel gauge"), note = _("Battery percentage"),
            parts = { { share, "awake" }, { 1 - share, "sleep" } } })
        add(Block.legend{
            { style = "awake", label = T(_("%1 fuel gauge"), Text.percent(pct)) },
            { style = "sleep", label = T(_("%1 percentage"), Text.percent(100 - pct)) },
        })
    else
        add(Block.band(_("Drain source")))
        add(Block.text(_("The first measured drop will show whether the device reports a fuel gauge or battery percentage.")))
    end
    if not waiting then add(Block.text(_("± shows the estimated error in the hourly rate."), { face = "small" })) end
    return Dashboard.open(function() return { title = _("Measurements"), blocks = blocks } end)
end

local Draw = require("bl_draw")
local px = Draw.px
local PERIOD = 30 * DAY

local function trendChart(points)
    local low, high, any = 0, 0, false
    for _, p in ipairs(points) do
        if p.rate then
            low, high, any = math.min(low, p.rate), math.max(high, p.rate), true
        end
    end
    local step = any and math.max(0.1, math.ceil((high - low) * 2) / 10) or 1
    if step >= 0.5 then step = math.ceil(step) end
    local bottom = math.floor(low / step)
    local ticks = math.max(5, math.ceil(high / step) - bottom)
    local graph = { stretch = true, height = function() return px(190) end }
    function graph.paint(bb, x, y, w, h)
        local x0, y0 = x + px(60), y + h - px(44)
        local dx, dy = (w - px(102)) / (#points - 1), (h - px(84)) / ticks
        for i = 0, ticks do
            local yy = y0 - math.floor(i * dy)
            Draw.dots(bb, x0, yy, w - px(82))
            local label = string.format(step < 1 and "%.1f%%" or "%.0f%%", (bottom + i) * step)
            Draw.caption(bb, x0 - px(9), yy + px(4), label, { align = "right" })
        end
        local lx, ly
        for i, p in ipairs(points) do
            local xx = x0 + math.floor((i - 1) * dx)
            Draw.caption(bb, xx, y0 + px(24), Text.shortDate(p.finish), { align = "center", max = math.floor(dx) })
            if p.rate then
                local yy = y0 - math.floor(dy * (p.rate / step - bottom))
                if lx then
                    local steps = math.max(xx - lx, math.abs(yy - ly))
                    for j = 1, steps - 1 do
                        bb:paintRect(lx + math.floor((xx - lx) * j / steps), ly + math.floor((yy - ly) * j / steps),
                            px(2), px(2), Draw.ink)
                    end
                end
                bb:paintCircle(xx, yy, px(5), Draw.ink)
                if i == #points then bb:paintCircle(xx, yy, px(3), Draw.paper) end
                Draw.text(bb, xx, yy - px(14), string.format("%.2f", p.rate),
                    { align = "center", base = true, face = "small", max = math.floor(dx) })
                lx, ly = xx, yy
            else
                lx = nil -- leave a break for periods with insufficient observations
            end
        end
        if not any then
            local label = _("No data yet")
            local size = Draw.measure(label, { max = w - px(102) })
            local center = x0 + math.floor((w - px(102)) / 2)
            local top = y0 - math.floor((ticks * dy + size.h) / 2)
            bb:paintRect(center - math.floor(size.w / 2) - px(5), top, size.w + px(10), size.h, Draw.paper)
            Draw.text(bb, center, top, label, { align = "center", max = w - px(102) })
        end
    end
    return graph
end

local function trendBlocks(store, now, older, newer)
    local points, latest = {}, nil
    for i = 1, 6 do
        local finish = now - (6 - i) * PERIOD
        latest = Analysis.total(store, { since = finish - PERIOD, till = finish, filters = Analysis.reading() })
        points[i] = { finish = finish, rate = latest and latest.solid and latest.rate }
    end
    local blocks = {
        Block.band(_("Battery used per reading hour"), _("Period ending")),
        trendChart(points),
        Block.band(newer and _("Final 30 days shown") or _("Latest 30 days"), Text.shortDate(now - PERIOD) .. " – " .. Text.shortDate(now)),
    }
    if older or newer then
        table.insert(blocks, 1, Block.pager{ prev = older, next = newer,
            text = Text.month(now - 6 * PERIOD) .. " – " .. Text.month(now) })
    end
    if latest and latest.solid then
        blocks[#blocks + 1] = Block.cells{
            { caption = _("Reading drain"), figure = string.format("%.2f", latest.rate), unit = _("%/h"),
              detail = string.format("± %.2f %%/h", latest.err) },
            { caption = _("Observed"), figure = Text.hours(latest.secs), detail = _("Reading time") },
        }
    elseif newer then
        blocks[#blocks + 1] = Block.text(_("Too little reading to compare"))
    else
        blocks[#blocks + 1] = Block.text(_("Read as usual. Your rate will appear here once there is enough reading to measure it reliably."))
    end
    blocks[#blocks + 1] = Block.text(_("Each point covers up to 30 days. Light, Wi-Fi and reading habits can change the rate."), { face = "small" })
    return blocks
end

function Diagnostics.trend(store)
    local now, first = os.time(), Analysis.firstTime(store)
    local past = now - 6 * PERIOD
    local finish = now
    local function move(page)
        finish = finish == now and past or now
        page:rebuild()
    end
    return Dashboard.open(function()
        local older = finish == now and first and first < past and move or nil
        local newer = finish == past and move or nil
        return { title = _("Reading drain"), subtitle = _("30-day periods"), back = older, forward = newer,
                 blocks = trendBlocks(store, finish, older, newer) }
    end)
end

function Diagnostics.menu(dashboard, a, days)
    dashboard.list(_("Battery diagnostics"), {
        { text = _("Last sleep"), tap = function()
            if a.latest_sleep then dashboard:sleepPage(a.latest_sleep) else dashboard:sleepsPage() end
        end },
        { text = _("Reading left and measurements"), tap = function() Diagnostics.measurements(dashboard.store, a, days) end },
        { text = _("Frontlight while reading"), tap = function() dashboard:costPage("brightness", nil, { all_use = false }) end },
        { text = _("Wi-Fi while reading"), tap = function() dashboard:costPage("wifi", nil, { all_use = false }) end },
        { text = _("Reading drain over time"), tap = function() Diagnostics.trend(dashboard.store) end },
        { text = _("Last 7 days vs previous 7"), tap = function()
            require("bl_advanced"):compare(dashboard.store)
        end },
    })
end

return Diagnostics
