-- What Battery log shows: a first page with the answers, and a page behind each
-- of them. The precise tools are in bl_advanced.lua.

local Analysis = require("bl_analysis")
local ButtonDialog = require("ui/widget/buttondialog")
local Screen = require("device").screen
local Pages = require("bl_page")
local Text = require("bl_text")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template
local Block, Page = Pages.Block, Pages.Page

local HOUR, DAY = 3600, 86400

local Dashboard = {}

-- A year is the longest: no page may get slower as the years of records add up.
local YEAR = 365

Dashboard.PERIODS = {
    { days = 1, label = _("Last 24 hours"), short = _("Day") },
    { days = 7, label = _("Last 7 days"), short = _("7 days") },
    { days = 30, label = _("Last 30 days"), short = _("30 days") },
    { days = YEAR, label = _("Last 365 days"), short = _("Year") },
}

function Dashboard.since(days) return os.time() - days * DAY end

function Dashboard.periodLabel(days)
    for __, p in ipairs(Dashboard.PERIODS) do
        if p.days == days then return p.label end
    end
end

--- Choice of period; skip leaves one out, label names the choice.
function Dashboard.periodButtons(current, on_choose, skip, label)
    local cells = {}
    for __, p in ipairs(Dashboard.PERIODS) do
        if p.days ~= skip then
            cells[#cells + 1] = { text = p.short, selected = p.days == current,
                                  tap = p.days ~= current and function(page) on_choose(p.days, page) end }
        end
    end
    return Block.segments(cells, label)
end

function Dashboard.choose(title, options, current, on_choose)
    local dialog
    local buttons = {}
    for __, option in ipairs(options) do
        buttons[#buttons + 1] = { {
            text = (option.value == current and "✓ " or "") .. option.label,
            callback = function()
                UIManager:close(dialog)
                on_choose(option.value)
            end,
        } }
    end
    dialog = ButtonDialog:new{ title = title, title_align = "center", buttons = buttons, rows_per_page = 8 }
    UIManager:show(dialog)
end

function Dashboard.open(build)
    local page = Page:new{ build = build }
    UIManager:show(page)
    return page
end
local open = Dashboard.open

-- The pages along the bottom. They share one window, so changing between them
-- is one step; anything opened from them goes on top, with a way back.
local TABS = {
    { key = "overview", icon = "gauge", text = _("Overview") },
    { key = "level", icon = "battery", text = _("Level") },
    { key = "days", icon = "calendar", text = _("Days") },
    { key = "sleeps", icon = "moon", text = _("Asleep") },
    { key = "causes", icon = "lightbulb", text = _("Causes") },
    { key = "advanced", icon = "wrench", text = _("Advanced") },
}

function Dashboard:goTo(key)
    if key == "overview" then self:overviewPage()
    elseif key == "level" then self:levelPage()
    elseif key == "days" then self:daysPage()
    elseif key == "sleeps" then self:sleepsPage()
    elseif key == "causes" then self:costPage(self.prefs.cause or "brightness")
    else require("bl_advanced"):show(self) end
end

function Dashboard:tab(key, build)
    local function with_tabs(page, compact)
        local def = build(page, compact)
        def.tabs = {}
        for i, tab in ipairs(TABS) do
            def.tabs[i] = { icon = tab.icon, text = tab.text, selected = tab.key == key,
                            tap = function() self:goTo(tab.key) end }
        end
        if key ~= "overview" then def.undo = def.undo or function() self:goTo("overview") end end
        return def
    end
    if self.main then
        self.main:replace(with_tabs)
    else
        self.main = open(with_tabs)
        -- these hold on to the page, and to the book it was opened from
        self.main.on_close = function()
            self.main, self.extra, self.status, self.setRecording = nil, nil, nil, nil
        end
    end
    return self.main
end

-- "USED", "IN USE", "ASLEEP", "OUTSIDE KOREADER": what a stretch of time went on
local function spentCells(totals)
    local cells = {}
    for __, mode in ipairs(Analysis.MODES) do
        local g = totals[mode]
        if g then
            local figure, unit = Text.split(Text.duration(g.secs))
            cells[#cells + 1] = { caption = Text.state(mode), figure = figure, unit = unit,
                                  detail = Text.used(g) }
        end
    end
    if #cells == 0 then return end
    table.insert(cells, 1, { caption = _("Used"), figure = string.format("%.0f", Analysis.used(totals)), unit = "%" })
    return cells
end

-- on a wide screen the chart goes beside the rest
local function isWide() return Screen:getWidth() > Screen:getHeight() end

local function add(blocks, ...)
    for __, b in ipairs({ ... }) do blocks[#blocks + 1] = b end
end

------------------------------------------------------------ battery level

-- legend entries for the states that occur; without the strip only charging is marked
local function stateLegend(timeline, strip)
    local seen, items = {}, {}
    for __, r in ipairs(timeline) do seen[r.state] = true end
    for __, state in ipairs({ "awake", "sleep", "charging", "closed" }) do
        if seen[state] and (strip or state == "charging") then items[#items + 1] = { style = state, label = Text.state(state) } end
    end
    if seen.off or seen.unknown then items[#items + 1] = { label = _("Blank: not known") } end
    return Block.legend(items)
end

local function describe(timeline, ts)
    local level
    for __, r in ipairs(timeline) do
        if ts >= r.start_ts and ts <= r.end_ts then
            local share = r.end_ts > r.start_ts and (ts - r.start_ts) / (r.end_ts - r.start_ts) or 0
            level = r.batt_start + (r.batt_end - r.batt_start) * share
        end
    end
    if not level then return T(_("%1: nothing recorded"), Text.day(ts) .. " " .. Text.time(ts)) end
    for __, s in ipairs(Analysis.stretches(timeline)) do
        if ts >= s.start_ts and ts <= s.end_ts then
            local text = T(_("%1: %2"), Text.day(ts) .. " " .. Text.time(ts), Text.percent(level)) .. "\n"
                .. Text.state(s.state) .. " " .. Text.time(s.start_ts) .. " – " .. Text.time(s.end_ts) .. ", "
                .. Text.used(s)
            if s.solid and s.state ~= "charging" then text = text .. " (" .. Text.perHour(s.rate) .. ")" end
            return text
        end
    end
end

function Dashboard:levelPage()
    local prefs = self.prefs
    local days, back = prefs.level_days or 1, 0
    local timeline, totals, from, to, selected
    local first = Analysis.firstTime(self.store)
    local function load()
        selected = nil
        to = os.time() - back * days * DAY
        from = to - days * DAY
        -- no empty months before the first record
        if days == YEAR and back == 0 and first then from = math.max(from, math.min(first, to - DAY)) end
        timeline = Analysis.timeline(self.store, from, to, days > 7 and (to - from) / 1000 or nil)
        totals = Analysis.totals(self.store, from, to)
    end
    load()
    return self:tab("level", function()
        local function move(by)
            return function(page)
                back = back + by
                load()
                page:rebuild()
            end
        end
        local older = first and from > first and move(1) or nil
        local newer = back > 0 and move(-1) or nil
        local strip = to - from <= 2 * DAY
        local hint = _("Tap the chart for details.")
        if first and first > from + (to - from) / 50 then
            hint = hint .. " " .. T(_("Recording began %1."), Text.date(first))
        end
        local blocks = { self.periodButtons(days, function(value, page)
            days, back, prefs.level_days = value, 0, value
            load()
            page:rebuild()
        end),
            Block.pager{ prev = older, next = newer,
                text = back == 0 and self.periodLabel(days)
                    or days == YEAR and Text.month(from) .. " – " .. Text.month(to)
                    or Text.date(from) .. " – " .. Text.date(to) } }
        local chart = Block.level{ timeline = timeline, from = from, to = to, selected = selected, strip = strip,
            now = back == 0,
            on_tap = function(ts, page)
                selected = ts
                page:rebuild(true)
            end }
        local wide = isWide()
        if not wide then add(blocks, chart) end
        add(blocks, stateLegend(timeline, strip),
            Block.text(selected and describe(timeline, selected)
                or #timeline == 0 and _("Nothing was recorded in this time.")
                or hint, { lines = 2, face = "small", rule = true }))
        local cells = spentCells(totals)
        if cells then add(blocks, Block.cells(cells, { size = "compact", last = true })) end
        return { title = _("Battery level"), blocks = blocks, side = wide and { chart } or nil, back = older, forward = newer }
    end)
end

------------------------------------------------------------ days

function Dashboard:dayPage(day)
    return open(function()
        local next_day = Text.dayStart(day, 1)
        local timeline = Analysis.timeline(self.store, day, next_day)
        local totals = Analysis.totals(self.store, day, next_day)
        local function go(to)
            return function(page)
                day = to
                page:rebuild()
            end
        end
        local first = Analysis.firstTime(self.store)
        local older = first and first < day and go(Text.dayStart(day, -1)) or nil
        local newer = next_day <= os.time() and go(next_day) or nil
        local off = Analysis.offTime(self.store, day, next_day)
        local cells = spentCells(totals)
        local blocks = { Block.pager{ prev = older, next = newer, text = Text.date(day) } }
        if cells then add(blocks, Block.cells(cells, { size = "compact" })) end
        if off >= 60 then
            add(blocks, Block.text(T(_("Recording was off for %1."), Text.duration(off)), { face = "small", rule = true }))
        elseif not cells then
            add(blocks, Block.text(_("Nothing was recorded on this day.")))
        end
        if #timeline > 0 then
            add(blocks, Block.level{ timeline = timeline, from = day, to = next_day, min = 200, strip = true,
                                     now = next_day > os.time() },
                stateLegend(timeline, true),
                Block.band(_("In detail")))
        end
        for __, s in ipairs(Analysis.stretches(timeline, function(r)
            if r.state ~= "awake" then return r.state end
            return "awake" .. (r.fl_pct or "?") .. ((r.wifi or 0) > 0 and "w" or "")
        end)) do
            if math.min(s.end_ts, next_day) - math.max(s.start_ts, day) >= 60 then
                -- a stretch that crosses midnight is given whole
                local sub, before, after = {}, s.start_ts < day, s.end_ts > next_day
                if before then sub[1] = T(_("from %1"), os.date("%a", s.start_ts)) end
                if after then sub[#sub + 1] = T(_("until %1"), os.date("%a", s.end_ts)) end
                local whole = before or after
                sub[#sub + 1] = whole and T(_("%1 in all"), Text.duration(s.secs)) or Text.duration(s.secs)
                if s.state == "awake" then sub[#sub + 1] = Text.setting(s) end
                if s.solid and s.state ~= "charging" then sub[#sub + 1] = Text.perHour(s.rate) end
                add(blocks, Block.row{ text = Text.time(s.start_ts) .. " – " .. Text.time(s.end_ts) .. "  "
                                              .. Text.state(s.state),
                                       right = whole and s.state ~= "charging" and T(_("%1 in all"), Text.used(s))
                                           or Text.used(s),
                                       sub = table.concat(sub, " · ") })
            end
        end
        local procs = Analysis.processes(self.store, day, next_day)
        for __, mode in ipairs({ "awake", "sleep" }) do
            local names = {}
            for i = 1, math.min(3, #procs[mode]) do
                names[i] = procs[mode][i].name .. " " .. Text.number(procs[mode][i].cpu_s) .. " s"
            end
            if #names > 0 then
                add(blocks, Block.text(T(_("Most processor time, %1: %2"), Text.state(mode):lower(),
                    table.concat(names, ", ")), { face = "small", rule = true }))
            end
        end
        return { title = Text.day(day), blocks = blocks, back = older, forward = newer }
    end)
end

-- Seven days as standing bars, and the weeks before them to go back to.
local WEEKS = 8

function Dashboard:daysPage()
    local days, first = {}, Analysis.firstTime(self.store)
    local loaded, loaded_from = 0, nil -- weeks
    -- a block of weeks at a time: cutting everything at each hour is slow
    local function load(weeks)
        local from = Text.dayStart(os.time(), 1 - 7 * weeks)
        for __, g in ipairs(Analysis.group(self.store, { by = { "day", "mode" }, since = from, till = loaded_from })) do
            local d = days[g.names[1]] or {}
            days[g.names[1]] = d
            d[g.names[2]] = g
        end
        for __, d in pairs(days) do d.drop = Analysis.used(d) or 0 end
        loaded, loaded_from = weeks, from
    end
    load(WEEKS)
    local function week(back)
        local w = { drop = 0, awake = 0, n = 0, most = 0, modes = {} }
        for i = 1, 7 do
            local ts = Text.dayStart(os.time(), i - 7 - 7 * back)
            local d = days[os.date("%Y-%m-%d", ts)]
            w[i] = { ts = ts, day = d }
            if d then
                w.n, w.drop, w.most = w.n + 1, w.drop + d.drop, math.max(w.most, d.drop)
                w.awake = w.awake + (d.awake and d.awake.secs or 0)
                for __, mode in ipairs(Analysis.MODES) do w.modes[mode] = w.modes[mode] or d[mode] and true end
            end
        end
        w.from, w.to = w[1].ts, w[7].ts
        return w
    end
    local back = 0
    return self:tab("days", function(page)
        local function go(to)
            return function()
                back = to
                if back >= loaded then load(back + WEEKS) end
                page:rebuild()
            end
        end
        local now = week(back)
        local older = first and first < now.from and go(back + 1) or nil
        local newer = back > 0 and go(back - 1) or nil
        local items, legend = {}, {}
        for i, d in ipairs(now) do
            local parts = {}
            for __, mode in ipairs(Analysis.MODES) do
                local g = d.day and d.day[mode]
                if g and now.most > 0 then parts[#parts + 1] = { math.max(0, g.drop) / now.most, mode } end
            end
            items[i] = { label = d.ts == Text.dayStart(os.time()) and _("Today") or os.date("%a", d.ts), parts = parts, empty = not d.day,
                         current = d.ts == Text.dayStart(os.time()),
                         value = d.day and Text.percent(d.day.drop),
                         sub = d.day and Text.duration(d.day.awake and d.day.awake.secs or 0) or nil,
                         tap = d.day and function() self:dayPage(d.ts) end or nil }
        end
        for __, mode in ipairs(Analysis.MODES) do
            if now.modes[mode] then legend[#legend + 1] = { style = mode, label = Text.state(mode) } end
        end
        local blocks = { Block.pager{ prev = older, next = newer,
            text = back == 0 and _("Last 7 days") or Text.date(now.from) .. " – " .. Text.date(now.to) } }
        local wide, chart = isWide(), nil
        if now.n == 0 then
            add(blocks, Block.text(first and first < self.since(2) and _("Nothing was recorded in this week.") or _("Nothing yet. Come back tomorrow.")))
        else
            local figure, unit = Text.split(Text.duration(now.awake / now.n))
            local heaviest = now[1]
            for __, d in ipairs(now) do
                if d.day and d.day.drop >= (heaviest.day and heaviest.day.drop or -1) then heaviest = d end
            end
            chart = { Block.columns(items, 200), Block.legend(legend) }
            if not wide then add(blocks, chart[1], chart[2]) end
            add(blocks, Block.cells({
                { caption = _("Used a day"), figure = Text.number(now.drop / now.n), unit = "%" },
                { caption = _("In use a day"), short = { caption = _("In use") }, figure = figure, unit = unit },
                { caption = _("Most used"), figure = Text.percent(heaviest.day.drop):gsub("%%", ""), unit = "%",
                  detail = Text.day(heaviest.ts) },
            }, { size = "compact" }))
        end
        local weeks, most = {}, 0
        for i = 1, WEEKS do
            weeks[i] = week(WEEKS - i)
            most = math.max(most, weeks[i].n > 0 and weeks[i].drop / weeks[i].n or 0)
        end
        if first and first < weeks[WEEKS].from then
            items = {}
            for i, w in ipairs(weeks) do
                local to = WEEKS - i
                items[i] = { label = os.date("%d %b", w.from):gsub("^0", ""), empty = w.n == 0, current = to == back,
                             value = w.n > 0 and Text.percent(w.drop / w.n) or nil,
                             parts = most > 0 and w.n > 0 and { { w.drop / w.n / most, to == back and "awake" or "other" } } or nil,
                             tap = w.n > 0 and to ~= back and go(to) or nil }
            end
            add(blocks, Block.band(_("Used a day, by week")), Block.columns(items, 130))
        end
        return { title = _("Day by day"), blocks = blocks, side = wide and chart or nil, back = older, forward = newer }
    end)
end

------------------------------------------------------------ sleeps

-- n: percent, or nil if it isn't known
local function usualCell(caption, n, detail)
    if not n then return { caption = caption, figure = "–", detail = _("too early to say") } end
    return { caption = caption, before = n < 1 and "<" or "≈", figure = string.format("%.0f", math.max(1, n)),
             unit = "%", detail = detail }
end

local function sleepVerdict(s)
    if s.unusual then return _("more than usual") end
    if s.usual then return _("normal") end
end

function Dashboard:sleepPage(s)
    -- a little of what came before and after, to see where the sleep is
    local from, to = s.start_ts - HOUR, math.min(os.time(), s.end_ts + HOUR)
    local timeline = Analysis.timeline(self.store, from, to)
    local procs, cause = Analysis.sleepProcesses(self.store, s)
    local details = s.unusual
    return open(function()
        local figure, unit = Text.split(Text.duration(s.secs))
        local blocks = { Block.cells({
            { caption = _("Lost"), figure = Text.lost(s.drop), unit = "%", mark = s.unusual,
              detail = sleepVerdict(s) },
            usualCell(_("Usual"), s.usual, _("in that time")),
            { caption = _("Asleep for"), figure = figure, unit = unit },
        }) }
        if s.unusual then
            add(blocks, Block.band(cause == "wifi" and _("Likely cause") or _("Cause unknown")),
                Block.text(cause == "wifi"
                    and _("Wi-Fi was busy while it slept. Turn it off before you put it down.")
                    or _("Once is no worry. If it repeats, restart the device."), { rule = true }))
        end
        add(blocks, Block.level{ timeline = timeline, from = from, to = to, strip = true }, stateLegend(timeline, true))
        if procs and not details then
            add(blocks, Block.row{ text = _("Technical details"), tap = function(page)
                details = true
                page:rebuild()
            end })
        elseif procs then
            add(blocks, Block.band(_("Processor time an hour while asleep")))
            for i = 1, math.min(6, #procs) do
                local p = procs[i]
                add(blocks, Block.row{ text = p.name, value = T(_("%1 s, usually %2 s"), Text.number(p.per_hour),
                    Text.number(p.usual)) })
            end
        end
        return { title = Text.span(s.start_ts, s.end_ts), blocks = blocks }
    end)
end

function Dashboard:sleepsPage()
    local sleeps = Analysis.sleeps(self.store, self.since(YEAR))
    local last, unusual = sleeps[#sleeps], 0
    for __, s in ipairs(sleeps) do unusual = unusual + (s.unusual and 1 or 0) end
    local usual = Analysis.total(self.store, { filters = { mode = "sleep" }, since = self.since(60) })
    return self:tab("sleeps", function()
        local worst = self.prefs.sleeps_worst
        Analysis.sortSleeps(sleeps, worst)
        local function sort(value)
            return function(page)
                self.prefs.sleeps_worst = value
                page:rebuild()
            end
        end
        local blocks = {}
        if last then
            local night = usual and usual.solid and usual.rate * 8
            local verdict = sleepVerdict(last)
            add(blocks, Block.cells{
                { caption = _("Last time"), figure = Text.lost(last.drop), unit = "%", mark = last.unusual,
                  detail = T(_("lost in %1"), Text.duration(last.secs)) .. (verdict and ", " .. verdict or ""),
                  tap = function() self:sleepPage(last) end },
                usualCell(_("In 8 hours"), night, _("lost on average")),
                { caption = _("More than usual"), figure = tostring(unusual),
                  unit = T(_("of %1 times"), #sleeps) },
            })
        end
        add(blocks, Block.segments{
            { text = _("Newest first"), selected = not worst, tap = worst and sort(false) },
            { text = _("Most lost first"), selected = worst, tap = not worst and sort(true) } })
        if #sleeps == 0 then add(blocks, Block.text(_("Nothing yet: it has not slept for an hour or more."))) end
        if #sleeps > 0 then add(blocks, Block.band(_("Each time"), _("lost"))) end
        for __, s in ipairs(sleeps) do
            add(blocks, Block.row{ mark = s.unusual, figure = Text.lost(s.drop), unit = "%", sub = "",
                tap = function() self:sleepPage(s) end,
                fill = function(r)
                    local verdict = sleepVerdict(s)
                    r.text = Text.span(s.start_ts, s.end_ts)
                    r.sub = Text.duration(s.secs) .. (verdict and " · " .. verdict or "")
                end })
        end
        return { title = _("While asleep"), subtitle = self.periodLabel(YEAR), blocks = blocks }
    end)
end

------------------------------------------------------------ light and Wi-Fi

-- What the first page's bar says, in words. The bars on the light and Wi-Fi pages
-- are plain averages, so they can differ from it.
local function matchedText(by, extra)
    local e = extra and extra[by == "wifi" and "wifi" or "light"]
    if not (e and e.enough) then return end
    if by == "wifi" then
        return e.matters and T(_("At the same light, Wi-Fi adds %1 an hour (last 60 days)."), Text.about(e.extra))
            or _("At the same light, Wi-Fi makes no clear difference (last 60 days).")
    end
    local light = e.above == 0 and _("having it on") or T(_("light above %1"), e.above .. "%")
    return e.matters and T(_("With Wi-Fi the same, %1 adds %2 an hour (last 60 days)."), light, Text.about(e.extra))
        or T(_("With Wi-Fi the same, %1 makes no clear difference (last 60 days)."), light)
end

-- by: "brightness" or "wifi"; held: { key = value } when one of the other's bars was tapped
function Dashboard:costPage(by, held)
    local other = by == "wifi" and "brightness" or "wifi"
    if not held then self.prefs.cause = by end
    local function build()
        local filters = self.prefs.all_use and { mode = "awake" } or Analysis.reading()
        for key, value in pairs(held or {}) do filters[key] = value end
        local days = self.prefs.cost_days or 30
        local groups, most = Analysis.group(self.store, { by = { by }, filters = filters, since = self.since(days) }), 0
        for __, g in ipairs(groups) do
            if g.solid then most = math.max(most, g.rate) end
        end
        local function use(all)
            return function(page)
                self.prefs.all_use = all
                page:rebuild()
            end
        end
        local all_use = self.prefs.all_use
        local blocks = {}
        if not held then
            add(blocks, Block.segments({
                { text = _("Light"), selected = by ~= "wifi", tap = by == "wifi" and function() self:costPage("brightness") end },
                { text = _("Wi-Fi"), selected = by == "wifi", tap = by ~= "wifi" and function() self:costPage("wifi") end },
            }, _("Compare"), true))
        end
        add(blocks,
            Block.segments({ { text = _("While reading"), selected = not all_use, tap = all_use and use(false) },
                             { text = _("Everything"), selected = all_use, tap = not all_use and use(true) } },
                           _("During"), true),
            self.periodButtons(days, function(value, page)
                self.prefs.cost_days = value
                page:rebuild()
            end, 1, _("Period")))
        local chart = { Block.band(_("Used per hour"), held and Text.with(other, held[other]) or nil) }
        local items, unsure = {}, false
        for i, g in ipairs(groups) do
            local name = g.names[1]
            unsure = unsure or not g.solid
            items[i] = {
                label = by == "wifi" and Text.cost(by, name) or Analysis.dash(name),
                short = by ~= "wifi" and (Analysis.dash(name):gsub("%%", "")) or nil,
                value = g.solid and Text.number(math.max(0, g.rate)) .. "%" or nil, empty = not g.solid,
                sub = Text.duration(g.secs),
                parts = g.solid and most > 0 and { { math.max(0, g.rate) / most, "awake" } } or nil,
                tap = not held and function() self:costPage(other, { [by] = name }) end or nil,
            }
        end
        local wide = isWide() and #groups > 0
        if not wide then add(blocks, chart[1]) end
        if #groups == 0 then
            local first = Analysis.firstTime(self.store)
            add(blocks, Block.text((held or first and first < self.since(2)) and _("Nothing in this time.")
                or _("Nothing yet. Come back tomorrow.")))
        else
            local hint = _("Below each: how long it was measured.")
            if unsure then hint = hint .. " " .. _("A dashed line: too early to tell.") end
            if not held then
                hint = hint .. " " .. (by == "wifi" and _("Tap one to see it by light.")
                    or _("Tap one to see it with and without Wi-Fi."))
            end
            local text = not held and not all_use and matchedText(by, self.extra)
            chart[2] = Block.columns(items, 230)
            if not wide then add(blocks, chart[2]) end
            add(blocks, Block.text(hint, { face = "small" }))
            if text then add(blocks, Block.band(_("Like for like")), Block.text(text)) end
        end
        return { title = held and (by == "wifi" and _("With and without Wi-Fi") or _("By light"))
                     or _("What uses battery"), blocks = blocks, side = wide and chart or nil }
    end
    return held and open(build) or not held and self:tab("causes", build)
end

------------------------------------------------------------ first page

-- One piece of advice; the bars above it have the numbers.
local function advice(extra, young)
    local light, wifi = extra.light, extra.wifi
    if young and not light.enough and not wifi.enough then
        return _("Too early to tell. Keep reading as usual; tips come after about a week.")
    end
    local text = {}
    local off_helps = light.above == 0
    if light.matters and wifi.matters then
        text[1] = off_helps and _("Turn the light off where you can, and Wi-Fi when you don't need it.")
            or _("Dim the light where you can, and turn Wi-Fi off when you don't need it.")
    elseif light.matters then
        text[1] = off_helps and _("Turn the light off where you can.") or _("Dim the light where you can.")
    elseif wifi.matters then
        text[1] = _("Turn Wi-Fi off when you don't need it.")
    elseif light.enough and wifi.enough then
        text[1] = _("Neither the light nor Wi-Fi makes a clear difference for you.")
    end
    if not light.enough then
        text[#text + 1] = _("Light: not enough reading both dimmer and brighter to compare.")
    end
    if not wifi.enough then
        text[#text + 1] = _("Wi-Fi: not enough reading both with and without it to compare.")
    end
    return table.concat(text, " ")
end

local function extraCell(caption, short, e, tap)
    if e.matters then
        return { caption = caption, tap = tap, before = e.extra < 0.95 and "+ <" or "+",
                 figure = string.format("%.0f", math.max(1, e.extra)), unit = _("% an hour"),
                 short = { caption = short, unit = "%/h" } }
    end
    return { caption = caption, tap = tap, figure = "–", short = { caption = short },
             detail = e.enough and _("no clear difference") or _("not enough data yet") }
end

-- Everything the first page says, worked out once per visit.
function Dashboard:answers()
    local store, now = self.store, self.now()
    local a = { level = now.batt, charging = now.charging == 1, first = Analysis.firstTime(store) }
    a.reading = Analysis.total(store, { filters = Analysis.reading(), since = self.since(14) })
    if not (a.reading and a.reading.solid) then
        a.reading = Analysis.total(store, { filters = Analysis.reading(), since = self.since(60) })
    end
    a.reading = a.reading and a.reading.solid and a.reading.rate > 0 and a.reading or nil
    local usual = Analysis.total(store, { since = self.since(30) })
    a.usual = usual and usual.secs >= 2 * DAY and usual.drop >= 5 and usual.solid and usual or nil
    for __, s in ipairs(Analysis.sleeps(store, self.since(60))) do
        if s.long then a.sleep = s end
        if s.unusual and s.end_ts >= self.since(7) then a.bad_sleep = s end
    end
    if a.first then a.extra = Analysis.extra(store, self.since(60)) end
    a.now = os.time()
    a.day = Analysis.timeline(store, a.now - DAY, a.now)
    a.day_used = Analysis.used(Analysis.totals(store, a.now - DAY, a.now))
    self.extra = a.extra
    return a
end

-- With side, the chart is returned apart, to go beside the rest.
function Dashboard:homeBlocks(a, status, compact, side)
    local blocks = {}
    local function restart()
        self.setRecording(true)
        self:goTo("overview")
    end
    if not status.enabled then
        add(blocks, Block.banner(_("Recording is off. Tap to turn it on."), restart))
    elseif status.error then
        add(blocks, Block.banner(status.stopped
            and T(_("Recording has stopped after an error. Tap to start again.\n%1"), Text.error(status.error))
            or T(_("The last records could not be saved yet. They are kept and tried again.\n%1"), Text.error(status.error)),
            status.stopped and restart or nil))
    end
    local size = compact == 2 and "compact" or compact == 1 and "figure" or "huge"
    local left = { caption = _("Reading left"), figure = "–", detail = _("The first answer comes tomorrow.") }
    if a.reading and a.level then
        local hours = a.level / a.reading.rate
        left.before, left.figure = hours < 1 and "<" or "≈", Text.roughly(hours)
        left.unit, left.detail = hours < 1.5 and _("hour") or _("hours"), nil
    end
    if a.usual and a.level then
        local days = a.level / a.usual.rate / 24
        left.detail = days < 1.5 and _("About a day at your usual use")
            or T(_("About %1 days at your usual use"), Text.roughly(days))
    end
    add(blocks, Block.cells({
        { caption = _("Battery"), note = a.charging and _("Charging") or nil, figure = tostring(a.level or "?"), unit = "%",
          level = a.level },
        left,
    }, { size = size }))
    local young = not a.first or os.time() - a.first < 7 * DAY
    if young and (status.enabled or a.first) then
        local since = a.first and T(a.reading and a.first > self.since(2) and _("A first estimate: recording began %1 %2.")
            or _("Recording since %1 %2."), Text.day(a.first):lower(), Text.time(a.first))
            or _("Recording starts now.")
        if not a.reading then
            since = since .. " " .. _("Read as usual: the first answers come tomorrow, tips after about a week.")
        end
        add(blocks, Block.text(since, { face = "small", rule = true }))
    end
    local chart = {}
    if a.first and a.now - a.first > HOUR and #a.day > 0 and compact < 2 then
        chart = { Block.band(_("Last 24 hours"), a.day_used and T(_("used %1"), Text.percent(a.day_used)),
                             function() self:levelPage() end),
                  Block.level{ timeline = a.day, from = a.now - DAY, to = a.now, min = 150, now = true, strip = true,
                               tap = function()
                                   self.prefs.level_days = 1
                                   self:levelPage()
                               end } }
        if not side then add(blocks, chart[1], chart[2]) end
    end
    if a.reading and a.extra then
        local light, wifi = a.extra.light, a.extra.wifi
        add(blocks, Block.band(_("While reading")), Block.cells({
            { caption = _("Uses"), before = a.reading.rate < 0.95 and "<" or "≈",
              figure = string.format("%.0f", math.max(1, a.reading.rate)), unit = _("% an hour"),
              short = { unit = "%/h" } },
            extraCell(light.above == 0 and _("Light on") or T(_("Light over %1"), light.above .. "%"), _("Light"), light,
                function() self:costPage("brightness") end),
            extraCell(_("Wi-Fi on"), _("Wi-Fi"), wifi, function() self:costPage("wifi") end),
        }, { size = compact == 0 and "figure" or "compact" }),
            Block.text(advice(a.extra, young), { rule = true }))
    end
    local bad, last = a.bad_sleep, a.sleep
    if last then
        local verdict = sleepVerdict(last)
        add(blocks, Block.row{ text = _("Last time asleep"), mark = last.unusual,
            figure = Text.lost(last.drop), unit = _("% lost"),
            sub = Text.span(last.start_ts, last.end_ts) .. (verdict and " · " .. verdict or ""),
            tap = function() self:sleepPage(last) end })
    end
    if bad and bad ~= last then
        add(blocks, Block.row{ text = _("Lost a lot while asleep"), mark = true,
            figure = Text.lost(bad.drop), unit = _("% lost"),
            sub = Text.span(bad.start_ts, bad.end_ts), tap = function() self:sleepPage(bad) end })
    end
    return blocks, side and #chart > 0 and chart or nil
end

function Dashboard:overviewPage()
    local a = self:answers()
    return self:tab("overview", function(_page, compact)
        local blocks, side = self:homeBlocks(a, self.status(), compact, isWide())
        return { title = _("Battery log"), blocks = blocks, side = side, fit = true }
    end)
end

-- opts: store, prefs (a table that is kept), export_dir, device_name, now() ->
--  the current reading, status() -> { enabled, error, stopped }, setRecording(on)
function Dashboard:show(opts)
    for key, value in pairs(opts) do self[key] = value end
    -- 0 was "All time" before 0.4
    local prefs = self.prefs
    if prefs.level_days == 0 then prefs.level_days = YEAR end
    if prefs.cost_days == 0 then prefs.cost_days = YEAR end
    if prefs.explore and prefs.explore.days == 0 then prefs.explore.days = YEAR end
    return self:overviewPage()
end

return Dashboard
