-- The dashboard: an overview page that leads to the breakdowns, the charts,
-- the process list and the export.

local Analysis = require("bl_analysis")
local ButtonDialog = require("ui/widget/buttondialog")
local Charts = require("bl_charts")
local InfoMessage = require("ui/widget/infomessage")
local KeyValuePage = require("ui/widget/keyvaluepage")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local T = require("ffi/util").template

local Dashboard = {}

local PERIODS = {
    { days = 1, label = _("Last 24 hours") },
    { days = 7, label = _("Last 7 days") },
    { days = 30, label = _("Last 30 days") },
    { days = 0, label = _("All time") },
}

local MODE_NAMES = { awake = _("Awake"), sleep = _("Asleep"), closed = _("KOReader closed") }

local function since(days)
    return days > 0 and os.time() - days * 86400 or 0
end

local function periodLabel(days)
    for __, p in ipairs(PERIODS) do
        if p.days == days then return p.label end
    end
end

local function duration(secs)
    if secs >= 48 * 3600 then return T(_("%1 d"), string.format("%.1f", secs / 86400)) end
    if secs >= 3600 then return T(_("%1 h"), string.format("%.1f", secs / 3600)) end
    return T(_("%1 min"), math.floor(secs / 60 + 0.5))
end

local function rate(g)
    return string.format("%.2f%%/h", g.rate)
end

local function summary(g)
    if not g then return "-" end
    return rate(g) .. "  (" .. duration(g.secs) .. (g.solid and "" or ", ?") .. ")"
end

local function choose(title, options, current, on_choose)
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
    dialog = ButtonDialog:new{ title = title, title_align = "center", buttons = buttons,
                               rows_per_page = 8 }
    UIManager:show(dialog)
end

------------------------------------------------------------ explorer

-- state = { by1, by2, days, filters = { key = group name } }

local function dimensionOptions(none)
    local options = {}
    if none then options[1] = { value = false, label = none } end
    for __, d in ipairs(Analysis.DIMENSIONS) do
        options[#options + 1] = { value = d.key, label = d.label }
    end
    return options
end

function Dashboard:explore(state)
    local by = { state.by1 }
    if state.by2 then by[2] = state.by2 end
    local groups = Analysis.group(self.store,
        { by = by, filters = state.filters, since = since(state.days) })
    local bars, total = {}, 0
    for __, g in ipairs(groups) do
        total = total + g.secs
        bars[#bars + 1] = {
            label = table.concat(g.names, " · "),
            value = g.rate,
            note = summary(g),
            faint = not g.solid,
        }
    end

    local title = Analysis.dimension(state.by1).label
    if state.by2 then title = title .. " × " .. Analysis.dimension(state.by2).label end
    local fixed = {}
    for key, value in pairs(state.filters) do
        fixed[#fixed + 1] = Analysis.dimension(key).label .. " = " .. value
    end
    table.sort(fixed)
    local subtitle = periodLabel(state.days) .. " · " .. duration(total)
    if #fixed > 0 then subtitle = subtitle .. " · " .. table.concat(fixed, ", ") end

    local chart = Charts.BarChart:new{
        title = title,
        subtitle = subtitle,
        bars = bars,
        footer = _("Gray with ?: under 1 h or 3% of drain, too little to trust."),
        on_menu = function(screen) self:exploreMenu(screen, state) end,
    }
    UIManager:show(chart)
    return chart
end

function Dashboard:exploreMenu(screen, state)
    local dialog
    local function reopen()
        UIManager:close(screen)
        self:explore(state)
    end
    local function button(text, fn)
        return { { text = text, callback = function() UIManager:close(dialog) fn() end } }
    end
    local function label(key)
        return key and Analysis.dimension(key).label or _("nothing")
    end
    local buttons = {
        button(T(_("Group by: %1"), label(state.by1)), function()
            choose(_("Group by"), dimensionOptions(), state.by1, function(v)
                state.by1 = v
                reopen()
            end)
        end),
        button(T(_("Then by: %1"), label(state.by2)), function()
            choose(_("Then by"), dimensionOptions(_("nothing")), state.by2 or false, function(v)
                state.by2 = v or nil
                reopen()
            end)
        end),
        button(T(_("Period: %1"), periodLabel(state.days)), function()
            local options = {}
            for __, p in ipairs(PERIODS) do options[#options + 1] = { value = p.days, label = p.label } end
            choose(_("Period"), options, state.days, function(v)
                state.days = v
                reopen()
            end)
        end),
        button(_("Hold a variable constant…"), function()
            choose(_("Hold constant"), dimensionOptions(), nil, function(key)
                self:chooseValue(state, key, reopen)
            end)
        end),
        button(_("Clear held variables"), function()
            state.filters = {}
            reopen()
        end),
    }
    dialog = ButtonDialog:new{ buttons = buttons }
    UIManager:show(dialog)
end

function Dashboard:chooseValue(state, key, done)
    -- offer the values that occur with everything else as it is
    local others = {}
    for k, v in pairs(state.filters) do
        if k ~= key then others[k] = v end
    end
    local options = { { value = false, label = _("any") } }
    for __, g in ipairs(Analysis.group(self.store,
            { by = { key }, filters = others, since = since(state.days) })) do
        options[#options + 1] = { value = g.names[1],
                                  label = g.names[1] .. "  (" .. duration(g.secs) .. ")" }
    end
    choose(Analysis.dimension(key).label, options, state.filters[key] or false, function(v)
        state.filters[key] = v or nil
        done()
    end)
end

------------------------------------------------------------ other pages

function Dashboard:levelChart(days)
    local from = since(days)
    local points = Analysis.levels(self.store, from)
    if days == 0 then from = points[1] and points[1].ts or os.time() end
    local chart = Charts.LineChart:new{
        title = _("Battery level"),
        subtitle = periodLabel(days),
        points = points,
        from = from,
        to = os.time(),
        footer = _("Line: black awake, darker gray asleep, light gray closed or charging."),
        on_menu = function(screen)
            local options = {}
            for __, p in ipairs(PERIODS) do options[#options + 1] = { value = p.days, label = p.label } end
            choose(_("Period"), options, days, function(v)
                UIManager:close(screen)
                self:levelChart(v)
            end)
        end,
    }
    UIManager:show(chart)
    return chart
end

function Dashboard:processes()
    local lists, secs = Analysis.processes(self.store, since(7))
    local kv = {}
    for __, mode in ipairs({ "awake", "sleep" }) do
        kv[#kv + 1] = { secs[mode] and T(_("%1 (%2 observed)"), MODE_NAMES[mode], duration(secs[mode]))
                            or MODE_NAMES[mode], _("CPU time per hour") }
        for i, p in ipairs(lists[mode]) do
            if i > 15 then break end
            kv[#kv + 1] = { "   " .. p.name, string.format("%.1f s", p.per_hour) }
        end
        kv[#kv + 1] = "----"
    end
    local page = KeyValuePage:new{ title = _("Processes, last 7 days"), kv_pairs = kv }
    UIManager:show(page)
    return page
end

function Dashboard:export()
    local dir = self.export_dir
    lfs.mkdir(dir)
    local ok, result = pcall(Analysis.export, self.store, dir, self.device_name)
    UIManager:show(InfoMessage:new{
        text = ok and T(_("Saved intervals.csv (%1 rows), samples.csv (%2) and processes.csv (%3) in:\n%4"),
                        result.intervals, result.samples, result.processes, dir)
            or T(_("Export failed:\n%1"), tostring(result)),
    })
    return ok
end

------------------------------------------------------------ overview

-- opts: store, export_dir, device_name, now() -> the current reading
function Dashboard:show(opts)
    self.store, self.export_dir, self.device_name = opts.store, opts.export_dir, opts.device_name
    local now = opts.now()
    local week = Analysis.totals(self.store, since(7))
    local all = Analysis.totals(self.store, 0)

    local function explorer(by1, filters, days)
        return function()
            self:explore{ by1 = by1, days = days or 30, filters = filters or {} }
        end
    end

    local kv = {
        { _("Battery now"), (now.batt and now.batt .. "%" or "?")
            .. (now.charging == 1 and _(", charging") or "") },
    }
    for __, mode in ipairs({ "awake", "sleep", "closed" }) do
        kv[#kv + 1] = { T(_("%1, last 7 days"), MODE_NAMES[mode]), summary(week[mode]) }
    end
    local awake = week.awake or all.awake
    if awake and awake.rate > 0 and now.batt then
        kv[#kv + 1] = { _("Awake time left at that rate"), duration(now.batt / awake.rate * 3600) }
    end
    kv[#kv + 1] = "----"

    local function add(text, value, callback)
        kv[#kv + 1] = { text, value, callback = callback }
    end
    local awake_only = function() return { mode = "awake" } end
    add(_("Battery level chart"), "›", function() self:levelChart(1) end)
    add(_("Drain by brightness"), "›", function() explorer("brightness", awake_only())() end)
    add(_("Drain by Wi-Fi"), "›", function() explorer("wifi", awake_only())() end)
    add(_("Brightness × Wi-Fi"), "›", function()
        self:explore{ by1 = "brightness", by2 = "wifi", days = 30, filters = awake_only() }
    end)
    add(_("Drain by screen in use"), "›", function() explorer("context", awake_only())() end)
    add(_("Drain by day"), "›", function() explorer("day", nil, 30)() end)
    add(_("Explore any variable"), "›", function() explorer("mode")() end)
    add(_("Background processes"), "›", function() self:processes() end)
    add(_("Export to CSV"), "›", function() self:export() end)

    local page = KeyValuePage:new{ title = _("Battery log"), kv_pairs = kv,
                                    single_page = true }
    UIManager:show(page)
    return page
end

return Dashboard
