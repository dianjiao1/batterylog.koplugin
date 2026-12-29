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
    local count = 0
    for _, s in ipairs(Analysis.sleeps(store, since)) do
        if s.start_ts >= since and s.end_ts <= a.now then count = count + 1 end
    end
    local reading = Analysis.total(store, { filters = Analysis.reading(), since = since, till = a.now })
    local function rate(g)
        return g and Text.exact(g) or _("No reading recorded")
    end
    return Dashboard.open(function()
        return { title = _("Measurements"), blocks = {
            Block.band(_("Reading left"), T(_("Last %1 days"), a.reading_days)),
            Block.row{ text = a.reading and a.reading.solid and a.reading.rate > 0 and _("Based on reading drain")
                           or _("Too early to estimate"), sub = rate(a.reading) },
            Block.band(_("Observations"), Dashboard.periodLabel(days)),
            Block.row{ text = _("Reading drain"), sub = rate(reading) },
            Block.row{ text = _("Sleeps of at least an hour"), right = tostring(count) },
            Block.row{ text = _("Recorded time"), right = Text.duration(coverage.known) },
            Block.row{ text = _("Missing time"), right = Text.duration(coverage.missing) },
            Block.band(_("Drain measured from")),
            Block.row{ text = _("Fuel gauge"), right = Text.duration(coverage.gauge) },
            Block.row{ text = _("Battery percentage"), right = Text.duration(coverage.percent) },
            Block.text(_("Recorded time includes charging. Drain excludes charging. ± shows the estimated error in the hourly rate.")),
        } }
    end)
end

function Diagnostics.trend(store)
    local blocks, finish = {}, os.time()
    for i = 1, 12 do
        local start = finish - 30 * DAY
        local g = Analysis.total(store, { since = start, till = finish, filters = Analysis.reading() })
        blocks[i] = Block.row{ text = Text.shortDate(start) .. " – " .. Text.shortDate(finish - 1),
            sub = g and g.solid and Text.exact(g) or _("Too little reading to compare") }
        finish = start
    end
    return Dashboard.open(function()
        return { title = _("Reading drain"), subtitle = _("30 days at a time"), blocks = blocks }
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
