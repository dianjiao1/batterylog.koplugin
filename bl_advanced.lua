-- The Advanced pages: free grouping of everything recorded, comparisons,
-- charge cycles, processes and the export. Numbers are given with their error.

local Analysis = require("bl_analysis")
local ConfirmBox = require("ui/widget/confirmbox")
local Dashboard = require("bl_dashboard")
local InfoMessage = require("ui/widget/infomessage")
local Pages = require("bl_page")
local Text = require("bl_text")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local _ = require("bl_gettext")
local T = require("ffi/util").template
local Block, open, choose = Pages.Block, Dashboard.open, Dashboard.choose

local Advanced = {}

local STYLED = {}
for __, mode in ipairs(Analysis.MODES) do STYLED[mode] = true end

-- A group's rate with its error.
local function rateCell(caption, g)
    if not g then return { caption = caption, figure = "–", detail = _("nothing recorded") } end
    return { caption = caption, figure = string.format("%.2f", g.rate), unit = "%/h",
             detail = T(_("± %1, over %2"), string.format("%.2f", g.err), Text.duration(g.secs)) }
end

------------------------------------------------------------ explore

local function dimensionOptions(none)
    local options = {}
    if none then options[1] = { value = false, label = none } end
    for __, d in ipairs(Analysis.DIMENSIONS) do options[#options + 1] = { value = d.key, label = d.label } end
    return options
end

-- setup = { by1, by2, days, filters = { key = group name }, sort = "name", "rate"
-- or "total", show = "rate" or "total", all (also unrecorded time) }. Without
-- one it opens the one used last; a given one isn't remembered.
function Advanced:explore(setup)
    local s = setup or self.prefs.explore
    local drills = {} -- what was grouped and held before each tapped bar
    if not s or not Analysis.dimension(s.by1) then
        s = { by1 = "mode", days = 30, filters = {} }
        self.prefs.explore = s
    end
    return open(function(page)
        local groups = Analysis.group(self.store,
            { by = { s.by1, s.by2 }, filters = s.filters, since = Dashboard.since(s.days), all = s.all })
        local total_secs, total_drop, most, rough = 0, 0, 0, false
        local by_total = s.show == "total"
        for __, g in ipairs(groups) do
            total_secs, total_drop = total_secs + g.secs, total_drop + math.max(0, g.drop)
            most = math.max(most, by_total and g.drop or g.rate)
            rough = rough or not g.solid
        end
        if s.sort == "rate" or s.sort == "total" then
            local value = s.sort == "rate" and "rate" or "drop"
            -- with two variables, sort inside each heading
            local place = {}
            for i, g in ipairs(groups) do
                if s.by2 and not place[g.names[1]] then place[g.names[1]] = i end
            end
            table.sort(groups, function(a, b)
                local x, y = place[a.names[1]], place[b.names[1]]
                if x ~= y then return x < y end
                return a[value] > b[value]
            end)
        end
        local function rebuild() page:rebuild() end
        local function undo()
            local before = table.remove(drills)
            s.by1, s.by2, s.filters = before.by1, before.by2, before.filters
            rebuild()
        end
        undo = #drills > 0 and undo or nil
        local function set(key, value)
            return function()
                s[key] = value
                rebuild()
            end
        end
        local function option(text, key, value, current)
            return { text = text, selected = value == current, tap = value ~= current and set(key, value) }
        end
        local sort, held, group = s.sort or "name", 0, Analysis.dimension(s.by1).label
        if s.by2 then group = group .. ", " .. Analysis.dimension(s.by2).label end
        for __ in pairs(s.filters) do held = held + 1 end
        local period, show = Dashboard.periodLabel(s.days, true), by_total and "total" or "rate"
        local blocks = {
            Block.segments({ { list = true, text = T(_("Group: %1"), group), short = group,
                               tap = function() self:chooseGroups(s, rebuild) end },
                           { list = true, text = held > 0 and T(_("Hold: %1 set"), held) or _("Hold: nothing"), short = _("Hold"),
                               tap = function() self:chooseHeld(s, rebuild) end },
                           { list = true, text = T(_("Period: %1"), period), short = period, tap = function()
                               Dashboard.choosePeriod(_("Period"), s.days, function(v) set("days", v)() end)
                           end } }, nil, true),
            Block.segments({ option(_("Name"), "sort", "name", sort), option(_("Rate"), "sort", "rate", sort),
                             option(_("Total"), "sort", "total", sort) }, _("Sort"), true),
            Block.segments({ option(_("Rate"), "show", "rate", show), option(_("Total used"), "show", "total", show) }, _("Show")),
            Block.text((next(s.filters) and T(_("Only: %1."), Text.held(s.filters)) .. " " or "")
                .. (#groups > 0 and T(_("%1 used over %2."), Text.percent(total_drop), Text.duration(total_secs))
                    or _("Nothing recorded for this choice.")), { face = "small", rule = true }),
        }
        local heading
        for __, g in ipairs(groups) do
            if s.by2 and g.names[1] ~= heading then
                heading = g.names[1]
                blocks[#blocks + 1] = Block.band(Analysis.valueName(s.by1, heading))
            end
            local mode = s.filters.mode or (s.by1 == "mode" and g.names[1]) or (s.by2 == "mode" and g.names[2]) or "awake"
            local key, name = s.by2 or s.by1, g.names[s.by2 and 2 or 1]
            local value = by_total and g.drop or g.rate
            blocks[#blocks + 1] = Block.bar{
                label = Analysis.valueName(key, name),
                note = by_total and T(_("%1, %2 of all, over %3"), Text.number(g.drop) .. "%",
                        Text.percent(total_drop > 0 and g.drop * 100 / total_drop or 0), Text.duration(g.secs))
                    or Text.exact(g),
                parts = most > 0 and { { math.max(0, value) / most,
                    not g.solid and "rough" or STYLED[mode] and mode or "awake" } } or nil,
                tap = function() self:holdBar(s, g, drills, rebuild) end,
            }
        end
        if rough then
            blocks[#blocks + 1] = Block.legend{ { style = "rough", label = _("Outline: too little data to trust") } }
        end
        local title = Analysis.dimension(s.by1).label
        if s.by2 then title = title .. " × " .. Analysis.dimension(s.by2).label end
        return { title = title, blocks = blocks, back = undo, undo = undo,
                 menu = function() self:exploreMenu(s, rebuild) end }
    end)
end

-- A tapped bar's value is held, and what's left is grouped by something else.
function Advanced:holdBar(s, g, drills, done)
    local function remember()
        local filters = {}
        for k, v in pairs(s.filters) do filters[k] = v end
        drills[#drills + 1] = { by1 = s.by1, by2 = s.by2, filters = filters }
    end
    if s.by2 then
        remember()
        s.filters[s.by1], s.by1, s.by2 = g.names[1], s.by2, nil
        done()
        return
    end
    local options = {}
    for __, o in ipairs(dimensionOptions()) do
        if o.value ~= s.by1 and not s.filters[o.value] then options[#options + 1] = o end
    end
    choose(T(_("Only %1, grouped by"), Analysis.valueName(s.by1, g.names[1])), options, nil, function(v)
        remember()
        s.filters[s.by1], s.by1 = g.names[1], v
        done()
    end)
end

function Advanced:chooseGroups(s, done)
    choose(_("Group by"), dimensionOptions(), s.by1, function(first)
        choose(_("Then by"), dimensionOptions(_("Nothing else")), s.by2 or false, function(second)
            s.by1, s.by2 = first, second and second ~= first and second or nil
            done()
        end)
    end)
end

function Advanced:chooseHeld(s, done)
    local options = {}
    for __, d in ipairs(Analysis.DIMENSIONS) do
        local value = s.filters[d.key]
        options[#options + 1] = { value = d.key,
            label = (value and "✓ " or "") .. d.label .. (value and ": " .. Analysis.valueName(d.key, value) or "") }
    end
    if next(s.filters) then table.insert(options, 1, { value = false, label = _("Hold nothing") }) end
    choose(_("Hold constant"), options, nil, function(key)
        if key then return self:chooseValue(s, key, done) end
        s.filters = {}
        done()
    end)
end

function Advanced:chooseValue(s, key, done)
    -- offer the values that occur with everything else as it is
    local others = {}
    for k, v in pairs(s.filters) do
        if k ~= key then others[k] = v end
    end
    local options = { { value = false, label = _("Any") } }
    for __, g in ipairs(Analysis.group(self.store,
            { by = { key }, filters = others, since = Dashboard.since(s.days), all = s.all })) do
        options[#options + 1] = { value = g.names[1],
            label = T(_("%1, over %2"), Analysis.valueName(key, g.names[1]), Text.duration(g.secs)) }
    end
    choose(Analysis.dimension(key).label, options, s.filters[key] or false, function(v)
        s.filters[key] = v or nil
        done()
    end)
end

function Advanced:exploreMenu(s, done)
    Dashboard.list(nil, {
        { text = (s.all and "✓ " or "") .. _("Include time that wasn't recorded"), tap = function()
            s.all = not s.all or nil
            done()
        end },
        { text = _("Start over"), tap = function()
            s.by1, s.by2, s.days, s.filters, s.sort, s.show, s.all = "mode", nil, 30, {}, nil, nil, nil
            done()
        end },
    })
end

------------------------------------------------------------ comparing periods

function Advanced:compare(store)
    store = store or self.store
    local days = 7
    local sleeps -- the same for either choice
    return open(function()
        local now = os.time()
        local middle = now - days * 86400
        local function side(since, till)
            local t = Analysis.totals(store, since, till)
            t.reading = Analysis.total(store, { since = since, till = till,
                filters = Analysis.reading() })
            return t
        end
        local new, old = side(middle, now), side(middle - days * 86400, middle)
        local cells = {}
        for i, d in ipairs({ 7, 30 }) do
            cells[i] = { text = T(_("%1 days"), d), selected = d == days, tap = d ~= days and function(page)
                days = d
                page:rebuild()
            end }
        end
        local blocks = { Block.segments(cells) }
        -- one bad night can be the whole difference, in either period
        local function unusualSleeps(since, till, one, several)
            local n, worst = 0, nil
            for __, s in ipairs(sleeps) do
                if s.unusual and s.end_ts > since and s.end_ts <= till then
                    n = n + 1
                    if not worst or s.drop > worst.drop then worst = s end
                end
            end
            if not worst then return end
            local sub = T(_("%1 · lost %2, usually %3"), Text.day(worst.start_ts), Text.lost(worst.drop) .. "%", Text.usual(worst.usual))
            blocks[#blocks + 1] = Block.row{ mark = true, text = n == 1 and one or T(several, n),
                sub = n == 1 and sub or T(_("The worst: %1"), sub),
                tap = function() Dashboard:sleepPage(worst) end }
        end
        for __, m in ipairs({ { "reading", _("Reading") }, { "sleep", _("Asleep") }, { "awake", _("Awake, all use") },
                              { "closed", _("Outside KOReader") } }) do
            local a, b = old[m[1]], new[m[1]]
            if a or b then
                local verdict, rates, basis
                if a and b then
                    local diff, err = b.rate - a.rate, math.sqrt(a.err * a.err + b.err * b.err)
                    verdict = not (a.solid and b.solid) and _("Too little data to say")
                        or math.abs(diff) <= err and _("No clear change")
                        or diff > 0 and _("Uses more than before") or _("Uses less than before")
                    rates = T(_("%1 before, %2 now, in % an hour"), string.format("%.2f", a.rate), string.format("%.2f", b.rate))
                    basis = T(_("Change %1 · from %2 before, %3 now"),
                        (string.format("%+.2f ± %.2f", diff, err):gsub("^%-", "−")), Text.hours(a.secs), Text.hours(b.secs))
                else
                    local g = a or b
                    verdict = _("Nothing to compare it with")
                    rates = T(a and _("%1 before, in % an hour") or _("%1 now, in % an hour"), string.format("%.2f", g.rate))
                    basis = T(_("± %1 · from %2"), string.format("%.2f", g.err), Text.hours(g.secs))
                end
                blocks[#blocks + 1] = Block.band(m[2])
                blocks[#blocks + 1] = Block.statement{ { verdict, "row" }, { rates }, { basis } }
                if m[1] == "sleep" then
                    sleeps = sleeps or Analysis.sleeps(store, Dashboard.since(60))
                    unusualSleeps(middle, now, _("Includes one unusual sleep"), _("Includes %1 unusual sleeps"))
                    unusualSleeps(middle - days * 86400, middle, _("One unusual sleep in the period before"),
                        _("%1 unusual sleeps in the period before"))
                end
            end
        end
        if #blocks == 1 then blocks[2] = Block.text(_("Nothing recorded yet.")) end
        return { title = _("Compare periods"), blocks = blocks,
                 subtitle = T(_("Last %1 days and the %1 before"), days) }
    end)
end

------------------------------------------------------------ charge cycles

function Advanced:cycles()
    local list = Analysis.cycles(self.store)
    return open(function()
        local blocks = {}
        if #list == 0 then blocks[1] = Block.text(_("No stretch between two charges that used 5% or more yet.")) end
        for i, c in ipairs(list) do
            local duration = T(_("%1 · Awake %2"), Text.duration(c.secs), Text.duration(c.awake))
            if c.full_days then
                duration = duration .. " · " .. T(_("Full estimate %1"), Text.duration(c.full_days * 86400))
            end
            blocks[#blocks + 1] = Block.row{
                text = Text.shortDate(c.start_ts) .. " – " .. Text.shortDate(c.end_ts)
                    .. "   " .. (c.level_from or "?") .. "% → " .. (c.level_to or "?") .. "%",
                right = c.current and _("Current") or c.complete and _("Complete") or _("Incomplete"),
                sub = duration,
                tap = function() Dashboard:levelPage("charge", list, i) end,
            }
        end
        return { title = _("Charge cycles"), subtitle = _("Select a cycle for its chart"), blocks = blocks }
    end)
end

------------------------------------------------------------ processes

function Advanced:processes()
    local mode, days = "awake", 7
    local lists, secs = Analysis.processes(self.store, Dashboard.since(days))
    return open(function()
        local function pick(value)
            return function(page)
                mode = value
                page:rebuild()
            end
        end
        local blocks = {
            Block.segments{ { text = _("Awake"), selected = mode == "awake", tap = mode ~= "awake" and pick("awake") },
                           { text = _("Asleep"), selected = mode == "sleep", tap = mode ~= "sleep" and pick("sleep") } },
            Dashboard.periodButtons(days, function(v, page)
                days = v
                lists, secs = Analysis.processes(self.store, Dashboard.since(days))
                page:rebuild()
            end),
            Block.text(secs[mode] and T(_("Processor time per hour, over %1. Not battery: KOReader can't tell what "
                .. "each one uses."), Text.duration(secs[mode])) or _("Nothing recorded for this yet."), { face = "small" }),
        }
        for __, p in ipairs(lists[mode]) do
            blocks[#blocks + 1] = Block.row{ text = p.name, value = T(_("%1 s"), string.format("%.1f", p.per_hour)) }
        end
        return { title = _("Background processes"), subtitle = Dashboard.periodLabel(days), blocks = blocks }
    end)
end

------------------------------------------------------------ export

function Advanced:export(omit_titles)
    local dir = self.export_dir
    UIManager:show(ConfirmBox:new{
        text = (omit_titles and _("Save three CSV files without book titles? Process names and activity times are included.")
            or _("Save three CSV files including any recorded book titles, process names and activity times?"))
            .. T(_("\n\n%1\n\n"
            .. "Files saved there before are replaced."), dir),
        ok_text = _("Save"),
        ok_callback = function()
            lfs.mkdir(dir)
            local ok, result = pcall(Analysis.export, self.store, dir, self.device_name, omit_titles)
            UIManager:show(InfoMessage:new{
                text = ok and T(_("Saved intervals.csv (%1 rows), samples.csv (%2) and processes.csv (%3) in:\n%4"),
                                result.intervals, result.samples, result.processes, dir)
                    or T(_("Could not save:\n%1"), tostring(result)),
            })
        end,
    })
end

------------------------------------------------------------ list

function Advanced:show(dashboard)
    self.store, self.prefs = dashboard.store, dashboard.prefs
    self.export_dir, self.device_name = dashboard.export_dir, dashboard.device_name
    local week = Analysis.totals(self.store, Dashboard.since(7))
    return Dashboard:tab("advanced", function()
        local function explore(by1, by2, context)
            return function()
                self:explore{ by1 = by1, by2 = by2, days = 30, filters = { mode = "awake", context = context } }
            end
        end
        local blocks = {
            Block.row{ text = _("Explore"), sub = _("Group by any two things, hold others"),
                       tap = function() self:explore() end },
            Block.row{ text = _("Light and Wi-Fi together"), sub = _("While reading"),
                       tap = explore("brightness", "wifi", "reader") },
            Block.row{ text = _("Screen in use"), tap = explore("context") },
            Block.row{ text = _("Compare periods"), tap = function() self:compare() end },
            Block.row{ text = _("Charge cycles"), tap = function() self:cycles() end },
            Block.row{ text = _("Background processes"), tap = function() self:processes() end },
            Block.row{ text = _("Save data for a computer"), tap = function() self:export() end },
            Block.row{ text = _("Save CSV files without book titles"), tap = function() self:export(true) end },
            Block.band(_("Last 7 days")),
        }
        local cells = {}
        for i, mode in ipairs(Analysis.MODES) do
            cells[i] = rateCell(Analysis.valueName("mode", mode), week[mode])
        end
        blocks[#blocks + 1] = Block.cells(cells, { size = "compact", last = true })
        return { title = _("Advanced"), blocks = blocks }
    end)
end

return Advanced
