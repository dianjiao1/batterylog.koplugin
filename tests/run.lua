-- Tests for Battery log, on this computer: luajit tests/run.lua [name]
-- With a name, only the tests with that in theirs. No KOReader or device needed;
-- how it looks, and what a device's files hold, can only be seen on a device.

local HERE = arg[0]:match("^(.*/)") or "./"
package.path = HERE .. "?.lua;" .. HERE .. "../?.lua;" .. package.path
local Env = require("env")
local Analysis, Collector = require("bl_analysis"), require("bl_collector")
local Dashboard, Advanced = require("bl_dashboard"), require("bl_advanced")
local Recorder, Store, Text = require("bl_recorder"), require("bl_store"), require("bl_text")

local HOUR, DAY = 3600, 86400
local NOW = Env.now
local tests, files = {}, {}
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end

local function same(got, want, what)
    if got ~= want then
        error(string.format("%s: expected %s, got %s", what or "value", tostring(want), tostring(got)), 2)
    end
end
local function near(got, want, what, by)
    if not got or math.abs(got - want) > (by or 1e-6) then
        error(string.format("%s: expected about %s, got %s", what or "value", want, tostring(got)), 2)
    end
end
local function has(text, part)
    if not text:find(part, 1, true) then error("not on the page: " .. part .. "\n" .. text, 2) end
end

local function newStore()
    local path = os.tmpname()
    files[#files + 1] = path
    return Store.new(path, false), path
end

-- Writes samples the way the device would. at(secs, reason, fields) goes on in
-- time and writes one; fields stay as they are until changed.
local function history(start)
    local store, path = newStore()
    local row = { ts = start or NOW - 10 * DAY, up = 1000, mode = "awake", batt = 100, charging = 0, context = "reader",
                  doc_type = "epub", fl_pct = 0, wifi = 0, page_turns = 0 }
    local function at(secs, reason, fields)
        row.ts, row.up = row.ts + secs, row.up + secs
        for k, v in pairs(fields or {}) do row[k] = v end
        local copy = { reason = reason }
        for k, v in pairs(row) do copy[k] = v end
        table.insert(store.samples, copy)
        if #store.samples >= 5000 then store:flush() end
    end
    return store, at, row, path
end

-- Days of ordinary use: four times reading, with sleep in between, charged when low.
local function manyDays(days)
    local store, at, row = history(NOW - days * DAY - 60)
    local level = 100
    at(0, "start")
    for day = 1, days do
        for part = 1, 4 do
            local light, wifi = ({ 0, 8, 40, 60 })[(day + part) % 4 + 1], (day % 3 == 0) and 2 or 0
            local began = row.ts
            for _ = 1, 6 do
                level = level - 0.3 - light / 200 - wifi / 10
                at(600, "tick", { mode = "awake", batt = math.floor(level), fl_pct = light, wifi = wifi, page_turns = 10 })
            end
            for i = 1, 5 do
                table.insert(store.procs, { start_ts = began, end_ts = row.ts, mode = "awake", name = "proc" .. i, cpu_s = 2 })
            end
            at(0, "suspend", { mode = "sleep", fl_pct = 0, wifi = 0 })
            level = level - 0.4
            began = row.ts
            at(5 * HOUR - 60, "resume", { mode = "awake", batt = math.floor(level) })
            table.insert(store.procs, { start_ts = began, end_ts = row.ts, mode = "sleep", name = "proc1", cpu_s = 1 })
            if level < 20 then
                at(1, "charging", { charging = 1 })
                level = 100
                at(58, "unplugged", { charging = 0, batt = 100 })
                at(1, "tick")
            else at(60, "tick") end
        end
    end
    store:flush()
    return store
end

local kept = {}
local function years(n)
    kept[n] = kept[n] or manyDays(n * 365)
    return kept[n]
end

local function open(store, prefs, batt)
    Env.closeAll()
    local state = { enabled = true }
    Dashboard:show{ store = store, prefs = prefs or {}, export_dir = "/nowhere", device_name = "test",
        now = function() return { batt = batt or 57, charging = 0 } end,
        status = function() return { enabled = state.enabled, stopped = false } end,
        setRecording = function(on) state.enabled = on end }
    return state
end

-- every page there is, as { name, function that opens it }
local function allPages(store, prefs)
    local pages = {}
    local function page(name, fn) pages[#pages + 1] = { name, fn } end
    for _, tab in ipairs({ "overview", "days", "sleeps", "advanced" }) do page(tab, function() Dashboard:goTo(tab) end) end
    for _, p in ipairs(Dashboard.PERIODS) do
        page("level, " .. p.label, function() prefs.level_days = p.days Dashboard:goTo("level") end)
        page("causes, " .. p.label, function() prefs.cost_days = p.days Dashboard:goTo("causes") end)
        page("explore, " .. p.label, function()
            Advanced:explore{ by1 = "brightness", by2 = "wifi", days = p.days, filters = {} }
        end)
    end
    page("level, one charge", function() prefs.level_days = "charge" Dashboard:goTo("level") end)
    page("one day", function() Dashboard:dayPage(Text.dayStart(Env.now, -30)) end)
    page("wi-fi", function() Dashboard:costPage("wifi") end)
    page("explore by hour", function() Advanced:explore{ by1 = "hour", days = 30, filters = {} } end)
    page("compare", function() Advanced:compare() end)
    page("cycles", function() Advanced:cycles() end)
    page("processes", function() Advanced:processes() end)
    local sleeps = Analysis.sleeps(store, Env.now - 60 * DAY)
    if #sleeps > 0 then page("one sleep", function() Dashboard:sleepPage(sleeps[#sleeps]) end) end
    return pages
end

------------------------------------------------------------ reading the device

test("collector: battery, processor time and processes from the system's files", function()
    local root = os.tmpname()
    os.remove(root)
    local function put(path, text)
        os.execute("mkdir -p '" .. root .. path:match("^(.*)/") .. "'")
        local f = assert(io.open(root .. path, "w"))
        f:write(text)
        f:close()
    end
    put("/sys/class/power_supply/cilix/type", "Battery\n") -- the power cover, not the reader's
    put("/sys/class/power_supply/cilix/capacity", "99\n")
    put("/sys/class/power_supply/mc13892_bat/type", "Battery\n")
    put("/sys/class/power_supply/mc13892_bat/capacity", "61\n")
    put("/sys/class/power_supply/mc13892_bat/charge_now", "910000\n")
    put("/sys/class/power_supply/mc13892_bat/temp", "253\n")
    put("/proc/stat", "cpu  100 0 200 5000 50 0 0 0 0 0\n")
    put("/proc/7/stat", "7 (a (b) c) S 1 1 1 0 0 0 0 0 0 0 150 50 0 0 20 0 1 0 900 0\n")
    Collector.root = root
    Collector.reset()
    local ok, err = pcall(function()
        local row = Collector.read{ device = {}, network = {}, powerd = {
            getCapacityHW = function() return 61 end, isCharging = function() return false end } }
        same(row.batt, 61, "level")
        same(row.charging, 0, "charging")
        same(row.charge_now, 910000, "charge_now")
        near(row.temp, 25.3, "temperature")
        near(row.cpu_total, 3, "processor seconds")
        same(row.wifi, nil, "Wi-Fi, which can't be read here")
        local procs = Collector.processes()
        same(procs["7:900"].name, "a (b) c", "process name")
        same(procs["7:900"].ticks, 200, "process ticks")
    end)
    Collector.root = ""
    Collector.reset()
    os.execute("rm -rf '" .. root .. "'")
    if not ok then error(err, 0) end
end)

test("collector: processes of one name are added up, the small ones together", function()
    local list = Collector.processDelta({ ["1:1"] = { name = "x", ticks = 100 } },
        { ["1:1"] = { name = "x", ticks = 300 }, ["2:1"] = { name = "kworker/0:1", ticks = 500 },
          ["3:1"] = { name = "kworker/1:2", ticks = 100 }, ["4:1"] = { name = "tiny", ticks = 1 } }, 12)
    same(#list, 3)
    same(list[1].name, "kworker")
    near(list[1].cpu_s, 6)
    near(list[2].cpu_s, 2)
    same(list[3].name, "(other)")
end)

------------------------------------------------------------ deciding what to record

local function newRecorder(store)
    local r = { up = 100, wall = NOW, batt = 80, cpu = 50 }
    r.recorder = Recorder.new{
        collector = { read = function() return { batt = r.batt, cpu_total = r.cpu, fl_on = 1, fl_pct = 40, wifi = 2 } end,
                      processes = function() return {} end, processDelta = function() return {} end },
        store = store, env = { device = { isKobo = function() return true end } },
        clock = { up = function() return r.up end, wall = function() return r.wall end },
        to_s = function(t) return t end, screen = function() return { context = r.context or "reader" } end,
        track_processes = function() return true end,
    }
    function r.go(secs, reason) r.up, r.wall = r.up + secs, r.wall + secs r.recorder:sample(reason) end
    return r
end

test("recorder: quick changes make one row, which keeps the first time and level", function()
    local store = newStore()
    local r = newRecorder(store)
    r.go(0, "start")
    r.go(60, "frontlight")
    r.batt, r.cpu = 79, 53
    r.go(2, "frontlight")
    same(#store.samples, 1, "waiting rows")
    same(store.samples[1].batt, 80, "level")
    same(store.samples[1].ts, NOW + 60, "time")
    near(store.samples[1].cpu_s, 3, "processor seconds of both")
end)

test("recorder: asleep, the light and a Kobo's Wi-Fi count as off", function()
    local store = newStore()
    local r = newRecorder(store)
    r.go(0, "start")
    r.go(60, "suspend")
    r.go(3600, "resume")
    local rows = store:query("SELECT mode, fl_pct, wifi, secs FROM intervals ORDER BY id")
    same(rows[2].mode, "sleep")
    same(rows[2].fl_pct, 0)
    same(rows[2].wifi, 0)
    same(rows[2].secs, 3600)
end)

test("recorder: nothing is written for windows closing on the way out", function()
    local store = newStore()
    local r = newRecorder(store)
    r.go(0, "start")
    r.go(60, "exit")
    r.go(1, "close")
    same(#store:query("SELECT id FROM samples"), 2)
end)

test("recorder: rows that can't be written are kept and tried again", function()
    local store = newStore()
    local r = newRecorder(store)
    Env.locked = true
    r.go(0, "start")
    r.go(60, "suspend")
    Env.locked = nil
    same(r.recorder.write_error, "database is locked", "error")
    same(#store.samples, 2, "kept rows")
    r.go(3600, "resume")
    r.go(60, "suspend")
    same(r.recorder.write_error, nil, "error afterwards")
    same(#store:query("SELECT id FROM samples"), 4)
end)

test("recorder: locked out for so long that rows are dropped, the gap isn't counted as use", function()
    local store = newStore()
    local r = newRecorder(store)
    Env.locked = true
    r.go(0, "start")
    for i = 1, 600 do
        r.batt = 80 - math.floor(i / 20)
        r.go(130, "tick")
    end
    Env.locked = nil
    r.go(400, "suspend")
    local rows = store:query("SELECT id, reason FROM samples ORDER BY id")
    assert(#rows <= 501, #rows .. " rows kept")
    same(rows[1].reason, "start", "the first row left")
end)

test("recorder: counters that start again after a reboot don't go negative", function()
    local store = newStore()
    local r = newRecorder(store)
    r.cpu = 5000
    r.go(0, "start")
    r.cpu = 12
    r.go(200, "tick")
    same(store.samples[1].cpu_s, 12)
end)

test("recorder: a touch takes a sample only when the screen changed or time has passed", function()
    local store = newStore()
    local r = newRecorder(store)
    r.go(0, "start")
    r.up = r.up + 30
    r.recorder:poll(120, "reader")
    same(#store.samples, 0, "after 30 s")
    r.up, r.context = r.up + 10, "home"
    r.recorder:poll(120, "home")
    same(#store.samples, 1, "on another screen")
    r.up = r.up + 130
    r.recorder:poll(120, "home")
    same(#store.samples, 2, "after 2 minutes")
end)

------------------------------------------------------------ the database

test("store: the view is only written again when it changed", function()
    local store, path = newStore()
    store:query("SELECT 1")
    Env.views_made = 0
    Store.new(path, false):query("SELECT 1")
    same(Env.views_made, 0, "views made at the second start")
    store:write(function(conn) conn:exec("DROP VIEW intervals") conn:exec("CREATE VIEW intervals AS SELECT 1 AS id") end)
    Env.views_made = 0
    Store.new(path, false):query("SELECT drop_pct FROM intervals")
    same(Env.views_made, 1, "views made after a change")
end)

test("store: clear leaves nothing", function()
    local store, at = history()
    for _ = 1, 3 do
        at(HOUR, "charging", { charging = 1, batt = 100 })
        at(HOUR, "unplugged", { charging = 0 })
        at(DAY, "tick", { batt = 50 })
    end
    Analysis.cycles(store)
    assert(#store:query("SELECT * FROM cycles") > 0, "no cycles were kept")
    store:clear()
    for _, name in ipairs({ "samples", "procs", "cycles" }) do same(#store:query("SELECT * FROM " .. name), 0, name) end
end)

------------------------------------------------------------ intervals

test("intervals: sleep is timed by uptime, so moving the clock changes nothing", function()
    local store, at, row = history()
    at(0, "start")
    row.ts = row.ts - 7200
    at(HOUR, "tick", { batt = 97 })
    local i = store:query("SELECT secs, drop_pct FROM intervals")[1]
    same(i.secs, HOUR)
    same(i.drop_pct, 3)
end)

test("intervals: outside KOReader, switched off, and stopped without a word", function()
    local store, at = history()
    at(0, "start")
    at(HOUR, "exit", { mode = "closed" })
    at(HOUR, "start", { mode = "awake" })
    at(HOUR, "off", { mode = "off" })
    at(HOUR, "start", { mode = "awake" })
    at(HOUR, "start")
    local modes = {}
    for i, r in ipairs(store:query("SELECT mode FROM intervals ORDER BY id")) do modes[i] = r.mode end
    same(table.concat(modes, " "), "awake closed awake off unknown")
end)

test("intervals: a rise is charging, but a level that wavers isn't", function()
    local store, at = history()
    at(0, "tick", { batt = 60 })
    at(600, "tick", { batt = 59 })
    at(600, "tick", { batt = 60 })
    at(600, "tick", { batt = 80 })
    local rows = store:query("SELECT charging FROM intervals ORDER BY id")
    same(rows[1].charging, 0)
    same(rows[2].charging, 0, "up 1% to where it just was")
    same(rows[3].charging, 1, "up 20%")
end)

test("intervals: the fuel gauge's finer number is used, unless it disagrees", function()
    local store, at = history()
    at(0, "tick", { batt = 60, charge_now = 600000, charge_full = 1000000 })
    at(600, "tick", { charge_now = 597000 })
    at(600, "tick", { batt = 50, charge_now = 596000 })
    local rows = store:query("SELECT drop_pct FROM intervals ORDER BY id")
    near(rows[1].drop_pct, 0.3)
    near(rows[2].drop_pct, 10)
end)

------------------------------------------------------------ the numbers

test("group: drain is total drop over total time, without charging", function()
    local store, at = history()
    at(0, "start", { fl_pct = 40 })
    at(HOUR, "tick", { batt = 94 })
    at(3 * HOUR, "frontlight", { batt = 88, fl_pct = 0 })
    at(2 * HOUR, "charging", { batt = 86, charging = 1 })
    at(HOUR, "unplugged", { batt = 100, charging = 0 })
    at(0, "tick")
    local groups = Analysis.group(store, { by = { "brightness" } })
    same(#groups, 2)
    same(groups[1].names[1], "off")
    near(groups[1].rate, 1)
    same(groups[2].names[1], "26-50%")
    near(groups[2].rate, 3)
    near(groups[2].secs, 4 * HOUR)
    near(groups[2].runs, 1, "unbroken stretches")
end)

test("group: every light level falls in the band that names it", function()
    for level, name in pairs({ [0] = "off", [1] = "1-10%", [10] = "1-10%", [11] = "11-25%", [50] = "26-50%", [75] = "51-75%", [100] = "76-100%" }) do
        local store, at = history()
        at(0, "start", { fl_pct = level })
        at(HOUR, "tick")
        same(Analysis.group(store, { by = { "brightness" } })[1].names[1], name, "level " .. level)
    end
end)

test("group: cut at every hour, the parts add up to the whole", function()
    local store = years(1)
    local opts = { since = NOW - 20 * DAY, till = NOW - 5 * DAY }
    local whole = Analysis.total(store, opts)
    for _, by in ipairs({ "hour", "day", "weekday", "mode", "wifi" }) do
        local secs, drop = 0, 0
        for _, g in ipairs(Analysis.group(store, { by = { by }, since = opts.since, till = opts.till })) do
            secs, drop = secs + g.secs, drop + g.drop
        end
        near(secs, whole.secs, by .. ": seconds", 1)
        near(drop, whole.drop, by .. ": drop", 0.01)
    end
    near(whole.secs, 15 * DAY, "seconds in all", HOUR)
end)

test("group: only the part of an interval inside the period counts", function()
    local store, at = history(NOW - 10 * HOUR)
    at(0, "suspend", { mode = "sleep" })
    at(8 * HOUR, "resume", { mode = "awake", batt = 92 })
    local g = Analysis.total(store, { since = NOW - 6 * HOUR, till = NOW - 4 * HOUR })
    near(g.secs, 2 * HOUR)
    near(g.drop, 2)
end)

test("group: a period is found also where the clock was put back, or nothing recorded for weeks", function()
    local store, at, row = history(NOW - 100 * DAY)
    at(0, "start")
    at(HOUR, "tick", { batt = 99 })
    at(40 * DAY, "start")
    row.ts = row.ts - 2 * DAY
    at(HOUR, "tick", { batt = 97 })
    at(HOUR, "tick", { batt = 95 })
    near(Analysis.total(store, { since = NOW - 99 * DAY, all = true }).drop, 5 - 1, "after the gap", 0.05)
    near(Analysis.total(store, { till = NOW - 80 * DAY }).drop, 1, "before the gap")
end)

test("extra: what light and Wi-Fi add, like for like", function()
    local store, at, row = history(NOW - 20 * DAY)
    local level = 100
    at(0, "start")
    -- 2 %/h, 2 more with the light above half, 1 more with Wi-Fi, which is mostly on with the light on
    for i = 1, 40 do
        local light, wifi = i % 2 == 0 and 60 or 0, (i % 8 < 2 or i % 2 == 0 and i % 8 ~= 6) and 2 or 0
        at(0, "tick", { fl_pct = light, wifi = wifi, batt = 100 })
        level = 100 - (2 + (light > 0 and 2 or 0) + (wifi > 0 and 1 or 0)) * 5
        at(5 * HOUR, "charging", { batt = level, charging = 1 })
        at(60, "unplugged", { batt = 100, charging = 0 })
    end
    assert(row.ts < NOW)
    local extra = Analysis.extra(store, NOW - 60 * DAY)
    near(extra.light.extra, 2, "light", 0.05)
    near(extra.wifi.extra, 1, "Wi-Fi", 0.05)
    same(extra.light.matters, true)
    same(extra.wifi.matters, true)
end)

-- seven nights of 8 hours that lose 1%, and one that loses 16% with Wi-Fi busy
local function badNight()
    local store, at, row = history(NOW - 8 * DAY)
    at(0, "start")
    for night = 1, 8 do
        local bad = night == 8
        at(HOUR, "suspend", { mode = "sleep" })
        local began = row.ts
        at(8 * HOUR, "resume", { mode = "awake", batt = row.batt - (bad and 16 or 1) })
        table.insert(store.procs, { start_ts = began, end_ts = row.ts, mode = "sleep", name = "wpa_supplicant", cpu_s = bad and 900 or 2 })
        table.insert(store.procs, { start_ts = began, end_ts = row.ts, mode = "sleep", name = "reader.lua", cpu_s = 5 })
        at(14 * HOUR, "tick", { batt = row.batt })
    end
    store:flush()
    return store
end

test("sleeps: a bad night stands out, and Wi-Fi is named as the cause", function()
    local store = badNight()
    local sleeps = Analysis.sleeps(store, NOW - 30 * DAY)
    same(#sleeps, 8)
    same(sleeps[7].unusual, false)
    same(sleeps[8].unusual, true)
    near(sleeps[8].usual, 1, "usual loss")
    local procs, cause = Analysis.sleepProcesses(store, sleeps[8])
    same(cause, "wifi")
    same(procs[1].name, "wpa_supplicant")
end)

test("sleeps: a short wake doesn't make two nights of one", function()
    local store, at = history()
    at(0, "suspend", { mode = "sleep" })
    at(3 * HOUR, "resume", { mode = "awake", batt = 99 })
    at(60, "suspend", { mode = "sleep" })
    at(3 * HOUR, "resume", { mode = "awake", batt = 98 })
    same(#Analysis.sleeps(store, 0), 1)
end)

local function cycleList(store)
    local lines = {}
    for i, c in ipairs(Analysis.cycles(store)) do
        lines[i] = string.format("%d-%d %s>%s %.0f %.3f %s", c.start_ts, c.end_ts, c.level_from, c.level_to, c.awake,
            c.full_days or 0, tostring(c.current))
    end
    return table.concat(lines, "\n"), #lines
end

test("cycles: looking often along the way gives the same as looking once", function()
    local function fill(look)
        local store, at, row = history(NOW - 60 * DAY)
        at(0, "start")
        for i = 1, 200 do
            if i % 23 == 0 then
                at(60, "charging", { charging = 1 })
                at(HOUR, "unplugged", { charging = 0, batt = 100 })
            elseif i % 31 == 0 then at(HOUR, "tick", { batt = row.batt + 1 }) -- wavers
            elseif i % 57 == 0 then at(HOUR, "start", { batt = math.min(100, row.batt + 30) }) -- charged while off
            else at(5 * HOUR, "tick", { batt = row.batt - 3 }) end
            if look then Analysis.cycles(store) end
        end
        return store
    end
    local once, n = cycleList(fill(false))
    assert(n > 5, "too few cycles to say anything: " .. n)
    same(cycleList(fill(true)), once, "cycles")
end)

test("charges: when the cable went in and out is known only if it was seen", function()
    local store, at, row = history(NOW - 10 * DAY)
    local t0 = row.ts
    at(0, "start", { batt = 50 })
    at(HOUR, "charging", { charging = 1 })                      -- 1: seen, both
    at(HOUR, "tick", { batt = 80 })
    at(HOUR, "unplugged", { charging = 0, batt = 90 })
    at(HOUR, "suspend", { mode = "sleep", batt = 60 })
    at(8 * HOUR, "resume", { mode = "awake", charging = 1, batt = 70 }) -- 2: plugged in asleep
    at(HOUR, "unplugged", { charging = 0, batt = 80 })
    at(HOUR, "exit", { mode = "closed", batt = 40 })
    at(5 * HOUR, "start", { mode = "awake", batt = 100 })       -- 3: charged while KOReader was closed
    at(HOUR, "charging", { batt = 95 })                         -- 4: the kernel is late, both times
    at(60, "tick", { charging = 1, batt = 95 })
    at(HOUR, "unplugged", { batt = 100 })
    at(120, "tick", { charging = 0 })
    at(HOUR, "tick", { batt = 98 })
    local list = Analysis.charges(store, 0, NOW)
    same(#list, 4)
    local function hours(ts) return ts and (ts - t0) / HOUR end
    same(hours(list[1].plugged), 1)
    same(hours(list[1].unplugged), 3)
    same(list[1].level_from, 50)
    same(list[1].level_to, 90)
    same(list[2].plugged, nil)
    same(hours(list[2].unplugged), 13)
    same(list[3].plugged, nil)
    same(list[3].unplugged, nil)
    same(hours(list[4].plugged), 20)
    near(hours(list[4].unplugged), 21 + 1 / 60, "late kernel", 0.001)
    -- a period has only its own
    same(#Analysis.charges(store, t0 + 4 * HOUR, t0 + 14 * HOUR), 1)
end)

test("timeline: joined up for a long chart, it still adds up", function()
    local store = years(1)
    local from = NOW - 200 * DAY
    local function sums(list)
        local by = {}
        for _, r in ipairs(list) do
            local s = by[r.state] or { 0, 0 }
            by[r.state] = s
            s[1], s[2] = s[1] + r.secs, s[2] + r.drop_pct
        end
        return by
    end
    local all, joined = Analysis.timeline(store, from, NOW), Analysis.timeline(store, from, NOW, 6 * HOUR)
    assert(#joined < #all / 2, #joined .. " of " .. #all .. " left")
    local a, b = sums(all), sums(joined)
    for state in pairs(a) do
        near(b[state][1], a[state][1], state .. ": seconds")
        near(b[state][2], a[state][2], state .. ": drop")
    end
    same(#Analysis.stretches(joined), #Analysis.stretches(all), "stretches")
end)

test("processes: a period in the past has only its own", function()
    local store = newStore()
    for i = 0, 9 do
        table.insert(store.procs, { start_ts = NOW - (10 - i) * HOUR, end_ts = NOW - (9 - i) * HOUR, mode = "awake", name = "p" .. i, cpu_s = 10 })
    end
    local lists, secs = Analysis.processes(store, NOW - 7.5 * HOUR, NOW - 6 * HOUR)
    same(#lists.awake, 2)
    near(secs.awake, 1.5 * HOUR)
    near(lists.awake[1].cpu_s, 10)
    near(lists.awake[2].cpu_s, 5)
end)

------------------------------------------------------------ the pages

test("pages: all of them open, upright and turned, with nothing, a day and a year recorded", function()
    local empty = newStore()
    for name, store in pairs({ nothing = empty, ["a day"] = manyDays(1), ["a year"] = years(1) }) do
        local prefs = {}
        open(store, prefs)
        for _, p in ipairs(allPages(store, prefs)) do
            for _ = 1, 2 do
                Env.w, Env.h = Env.h, Env.w
                local ok, err = pcall(function()
                    p[2]()
                    assert(#Env.paint() > 0, "nothing was drawn")
                end)
                if not ok then error(p[1] .. ", with " .. name .. ": " .. tostring(err), 0) end
            end
        end
    end
    Env.closeAll()
end)

test("pages: a few hundred taps anywhere never go wrong", function()
    math.randomseed(7)
    local store = years(1)
    local prefs = {}
    open(store, prefs)
    local trail = {}
    for i = 1, 400 do
        local what
        local ok, err = pcall(function()
            local page = Env.stack[#Env.stack]
            if Env.dialog then
                local d = Env.dialog
                local button = d.buttons and d.buttons[math.random(#d.buttons)][1]
                what = "choose " .. (button and button.text or "nothing")
                if button then button.callback() end
                if Env.dialog == d then Env.dialog = nil end
            elseif not page then
                what = "open"
                open(store, prefs)
            else
                local r = math.random()
                if r < 0.1 then what = "next page" page:onNextPage()
                elseif r < 0.2 then what = "page before" page:onPrevPage()
                elseif r < 0.25 then what = "back" page:onGoBack()
                elseif r < 0.3 then what = "turn" Env.w, Env.h = Env.h, Env.w
                else
                    local x, y = math.random(0, Env.w - 1), math.random(0, Env.h - 1)
                    what = "tap " .. x .. "," .. y .. " on " .. page.def.title
                    page:onTapPage(nil, { pos = { x = x, y = y } })
                end
            end
            if #Env.stack > 0 then Env.paint() end
        end)
        trail[#trail + 1] = what
        if not ok then error("after " .. table.concat(trail, "; ", math.max(1, i - 5)) .. ":\n" .. tostring(err), 0) end
    end
    Env.w, Env.h = 1072, 1448
    Env.closeAll()
end)

test("pages: a sleep that lost next to nothing says <1 wherever it is shown", function()
    local store, at, row = history(NOW - 9 * DAY)
    at(0, "start", { charge_full = 1000000, charge_now = 1000000 })
    for _ = 1, 8 do
        at(12 * HOUR, "suspend", { mode = "sleep", charge_now = row.charge_now - 10000, batt = row.batt - 1 })
        at(8 * HOUR, "resume", { mode = "awake", charge_now = row.charge_now - 3000 })
    end
    open(store)
    has(Env.paint(), "<1% lost in 8 h")
    Dashboard:goTo("sleeps")
    local _all, page = Env.paint()
    local first = {}
    for _, d in ipairs(Env.drawn) do if d.text == "<1" and d.y < page.header.h + 250 then first[1] = d end end
    assert(first[1], "not in the first cell")
    local sleeps = Analysis.sleeps(store, 0)
    Dashboard:sleepPage(sleeps[#sleeps])
    local text = Env.paint()
    has(text, "Lost")
    has(text, "\n<1\n")
    Env.closeAll()
end)

test("pages: every page has a name, which SimpleUI needs to bring its home screen back", function()
    open(badNight())
    for _, tab in ipairs({ false, "sleeps" }) do
        if tab then Dashboard:goTo(tab) end
        local _text, page = Env.paint()
        same(page.name, "batterylog")
        same(page.covers_fullscreen, true)
        same(page._sui_keep_homescreen, true)
    end
    Env.closeAll()
end)

test("pages: a second tap on X doesn't reach what is below", function()
    open(badNight())
    local sleeps = Analysis.sleeps(Dashboard.store, 0)
    Dashboard:sleepPage(sleeps[#sleeps])
    local _text, page = Env.paint()
    local x = { pos = { x = page.header.w - 5, y = 5 } }
    Env.ticks = {}
    same(page:onTapPage(nil, x), true)
    same(#Env.stack, 2) -- still there, to take the next tap
    same(page:onTapPage(nil, x), true)
    same(#Env.ticks, 1)
    local close = Env.ticks[1]
    Env.ticks = nil
    close()
    same(#Env.stack, 0)
end)

-- a stand-in for the open book, with these touch zones: id -> { kind of gesture, handler }
local function openBook(zones)
    local ui = { disable_double_tap = false, _ordered_touch_zones = {}, gestures = { gestures = {} }, events = {} }
    for id, z in pairs(zones) do
        table.insert(ui._ordered_touch_zones, { def = { id = id }, handler = z[2],
            gs_range = { match = function(_, ges) return ges.ges == z[1] end } })
        if id:find("corner") or id:find("edge") then ui.gestures.gestures[id] = {} end
    end
    function ui:handleEvent(event) table.insert(self.events, event.handler) end
    package.loaded["apps/reader/readerui"] = { instance = ui }
    return ui
end
local function closeBook()
    Env.closeAll()
    package.loaded["apps/reader/readerui"] = nil
end

test("gestures: what the page has no use for does what it does outside", function()
    local did, takes = {}, true
    local function zone(ges, name) return { ges, function() did[#did + 1] = name return takes end } end
    openBook{ hold_top_left_corner = zone("hold", "hold"), tap_top_left_corner = zone("tap", "tap"),
        one_finger_swipe_left_edge_up = zone("swipe", "edge"), multiswipe = zone("multiswipe", "multi"),
        livelight_pan = zone("pan", "slide"), readermenu_tap = zone("tap", "MENU"), rolling_swipe = zone("swipe", "TURN") }
    open(badNight())
    local _text, page = Env.paint()
    same(page.disable_double_tap, false)
    for _, ges in ipairs({ "hold", "multiswipe", "pan" }) do same(page:onGesture{ ges = ges, pos = { x = 5, y = 5 } }, true) end
    same(table.concat(did, " "), "hold multi slide")
    -- a tap: first what it hits on the page
    did = {}
    page:onGesture{ ges = "tap", pos = { x = page.header.w / 2, y = 5 } }
    same(table.concat(did, " "), "tap")
    page:onGesture{ ges = "tap", pos = { x = page.header.w - 5, y = page.tabs.y + 5 } }
    same(table.concat(did, " "), "tap")
    -- a swipe: first the gestures
    did = {}
    open(badNight())
    _text, page = Env.paint()
    page:onGesture{ ges = "swipe", direction = "south", pos = { x = 5, y = 500 } }
    same(table.concat(did, " "), "edge")
    local pages = #Env.stack
    takes = false -- nothing set up for it
    page:onGesture{ ges = "swipe", direction = "south", pos = { x = 5, y = 500 } }
    same(#Env.stack, pages - 1)
    closeBook()
end)

test("gestures: actions reach the book, touches and keys don't", function()
    local ui = openBook{}
    open(badNight())
    local _text, page = Env.paint()
    local actions = page.active_widgets[1]
    same(actions:handleEvent{ handler = "onIncreaseFlIntensity" }, true)
    same(actions:handleEvent{ handler = "onGesture" }, false)
    same(actions:handleEvent{ handler = "onKeyPress" }, false)
    same(table.concat(ui.events, " "), "onIncreaseFlIntensity")
    closeBook()
end)

test("gestures: one that closes the book or moves in it shows the result", function()
    local Pages = require("bl_page")
    openBook{ hold_top_left_corner = { "hold", function() return true end } }
    open(badNight())
    local _text, page = Env.paint()
    Pages.bookMoved() -- by itself, such as a sync
    same(#Env.stack, 1)
    page:onGesture{ ges = "hold", pos = { x = 5, y = 5 } }
    same(#Env.stack, 1)
    Env.w, Env.h = Env.h, Env.w -- turning the screen moves the book too
    Pages.bookMoved()
    Env.w, Env.h = Env.h, Env.w
    same(#Env.stack, 1)
    Pages.bookMoved()
    same(#Env.stack, 0)
    open(badNight())
    Pages.belowClosed()
    same(#Env.stack, 0)
    Pages.belowClosed()
    closeBook()
end)

test("pages: colours are refreshed like a page of a book, as often as KOReader is set to flash", function()
    open(badNight())
    local _text, page = Env.paint()
    page:refresh()
    same((Env.refresh()), "ui")
    Env.color = true
    Env.paint()
    local mode, region, dither = Env.refresh()
    same(mode, "partial") same(region, nil) same(dither, true)
    page:refresh(true)
    same((Env.refresh()), "ui")
    Env.color = nil
    Env.closeAll()
end)

test("pages: a bad night is on the first page, with its cause behind it", function()
    local store = badNight()
    open(store)
    has(Env.paint(), "Lost 16% yesterday, usually 1%")
    has(Env.paint(), "Wi-Fi was busy")
    local sleeps = Analysis.sleeps(store, 0)
    Dashboard:sleepPage(sleeps[#sleeps])
    has(Env.paint(), "Likely cause")
    Env.closeAll()
end)

test("pages: the first page has every part in the same place, whatever there is to say", function()
    local function layout()
        local text, page = Env.paint()
        local at = {}
        for _, p in ipairs(page.pages[1]) do at[#at + 1] = table.concat({ p.x, p.y, p.w, p.h }, ",") end
        for _, caption in ipairs({ "Battery", "Reading left", "Used per hour", "Reading", "Asleep", "Last 24 hours" }) do
            for _, d in ipairs(Env.drawn) do
                if d.text == caption then at[#at + 1] = caption .. " " .. d.x .. "," .. d.y break end
            end
            has(text, caption)
        end
        same(#page.pages, 1)
        return table.concat(at, "\n"), text
    end
    local nothing = history(NOW)
    local hour, at = history(NOW - 900)
    at(0, "start")
    at(900, "tick", { batt = 89 })
    for _, size in ipairs({ { 1072, 1448 }, { 1448, 1072 }, { 758, 1024 } }) do
        Env.w, Env.h = size[1], size[2]
        open(nothing)
        local expected, text = layout()
        has(text, "Getting started")
        open(hour)
        same(layout(), expected)
        open(manyDays(30))
        local now, normal = layout()
        same(now, expected)
        has(normal, "Nothing unusual")
        local state = open(badNight())
        same(layout(), expected)
        state.enabled = false
        Dashboard:goTo("overview")
        same(layout(), expected)
        local status = Dashboard.status
        for _, stopped in ipairs({ true, false }) do
            Dashboard.status = function() return { enabled = true, error = ("a long story "):rep(20), stopped = stopped } end
            Dashboard:goTo("overview")
            same(layout(), expected)
        end
        Dashboard.status = status
    end
    Env.w, Env.h = 1072, 1448
    Env.closeAll()
end)

test("pages: what to do about light and Wi-Fi is on Causes", function()
    open(manyDays(30))
    Dashboard:goTo("causes")
    has(Env.paint(), "What light adds")
    has(Env.paint(), "Light above")
    has(Env.paint(), "Dim the light where you can")
    assert(not Env.paint():find("Turn it off", 1, true), "Wi-Fi's advice on the page about light")
    Dashboard:costPage("wifi")
    has(Env.paint(), "What Wi-Fi adds")
    assert(not Env.paint():find("Dim", 1, true), "the light's advice on the page about Wi-Fi")
    Env.closeAll()
end)

test("pages: a bad night leaves the first page once it was opened, and a new one comes back", function()
    local store, prefs = badNight(), {}
    open(store, prefs)
    local _text, page = Env.paint()
    page.def.blocks[2].tap(page)
    has(Env.paint(), "Likely cause")
    Env.stack[#Env.stack]:onClose()
    local text = Env.paint() -- the page below, not opened again
    assert(not text:find("usually", 1, true), "still there")
    open(store, prefs)
    assert(not Env.paint():find("usually", 1, true), "back again")
    prefs.seen_sleep = prefs.seen_sleep - DAY -- as if the one seen was an earlier one
    Dashboard:goTo("overview")
    has(Env.paint(), "usually")
    Env.closeAll()
end)

test("pages: Causes follows a choice made on the page that one of its bars opened", function()
    open(manyDays(30), {})
    Dashboard:costPage("brightness")
    has(Env.paint(), "last 30 days")
    Dashboard:costPage("wifi", { brightness = "off" })
    local _text, page = Env.paint()
    for _, p in ipairs(page.pages[1]) do
        if p.y > 700 and p.block.tap then p.block.tap(page, p.w - 40, 10, p.w) end -- the last of each: Everything, Year
    end
    page:onClose()
    has(Env.paint(), "all use, last 365 days")
    Env.closeAll()
end)

test("pages: the first page's figures cover the period chosen, and Reading left doesn't change", function()
    local prefs = {}
    open(manyDays(60), prefs)
    local function figure(caption) -- what follows it on the page
        local text = Env.paint()
        return text:match("\n" .. caption .. "\n([^\n]+\n[^\n]+\n[^\n]+)")
    end
    local text, page = Env.paint()
    has(text, "Last 30 days")
    local left, reading, asleep = figure("Reading left"), figure("Reading"), figure("Asleep")
    page.def.blocks[3].tap(page)
    local list = Env.dialog
    same(#list.buttons, #Dashboard.PERIODS)
    for i, p in ipairs(Dashboard.PERIODS) do
        local b = list.buttons[i][1]
        same(b.text, p.label)
        same(b.id, p.days == 30 and "current" or nil)
    end
    list.buttons[2][1].callback() -- 7 days
    same(Env.dialog, nil, "the list is still open")
    same(prefs.rate_days, 7)
    has(Env.paint(), "Last 7 days")
    same(figure("Reading left"), left)
    assert(figure("Reading") ~= reading and figure("Asleep") ~= asleep, "the figures are still those of 30 days")
    Dashboard:goTo("days")
    Dashboard:goTo("overview")
    has(Env.paint(), "Last 7 days")
    Env.closeAll()
end)

test("pages: a list still opens if KOReader's dialog has changed inside", function()
    local ButtonDialog = require("ui/widget/buttondialog")
    local new = ButtonDialog.new
    local function texts()
        local chosen
        Dashboard.choose("Period", { { value = 1, label = "One" }, { value = 2, label = "Two" } }, 2, function(v) chosen = v end)
        local rows = Env.dialog.buttons
        local said = rows[1][1].text .. ", " .. rows[2][1].text
        rows[1][1].callback()
        same(chosen, 1)
        same(Env.dialog, nil, "the list is still open")
        return said
    end
    same(texts(), "One, Two")
    ButtonDialog.new = function(...)
        local dialog = new(...)
        dialog.movable, dialog.getButtonById = nil, nil
        return dialog
    end
    local ok, said = pcall(texts)
    ButtonDialog.new = new
    same(ok and said or tostring(said), "One, ✓ Two")
end)

test("pages: Reading on the first page opens Causes about reading", function()
    local prefs = { all_use = true }
    open(manyDays(30), prefs)
    local _text, page = Env.paint()
    page.def.blocks[4].tap(page, 10, 10, page.dimen.w)
    has(Env.paint(), "while reading, last 30 days")
    Env.closeAll()
end)

test("pages: the arrow in Explore goes back a step first, then closes", function()
    open(manyDays(30))
    Dashboard:goTo("advanced") -- which hands it the records
    Advanced:explore{ by1 = "brightness", by2 = "wifi", days = 30, filters = {} }
    local _text, page = Env.paint()
    local tapped
    for _, p in ipairs(page.pages[1]) do
        if not tapped and p.h > 100 and p.block.tap and p.y > 700 then tapped = p end
    end
    tapped.block.tap(page, 10, 10, tapped.w)
    same(page.def.title, "Wi-Fi")
    has(Env.paint(), "Hold: 1 set")
    local arrow = { pos = { x = 5, y = 5 } }
    page:onTapPage(nil, arrow)
    same(page.def.title, "Light × Wi-Fi")
    same(#Env.stack, 2)
    page:onTapPage(nil, arrow)
    same(#Env.stack, 1)
    Env.closeAll()
end)

test("pages: Compare says it in words, and names the bad night behind it", function()
    open(badNight())
    Dashboard:goTo("advanced")
    Advanced:compare()
    local text = Env.paint()
    has(text, "Includes one unusual sleep")
    has(text, "lost 16%")
    Env.closeAll()
end)

test("pages: no page tells you to tap", function()
    for _, store in ipairs({ (newStore()), manyDays(1), manyDays(30), (badNight()) }) do
        local prefs = {}
        open(store, prefs)
        for _, p in ipairs(allPages(store, prefs)) do
            p[2]()
            local said = Env.paint():match("[^\n]*%f[%a][Tt]ap%f[%A][^\n]*")
            if said then error(p[1] .. ": " .. said, 0) end
        end
        local state = open(store, prefs)
        state.enabled = false
        Dashboard:goTo("overview")
        has(Env.paint(), "Turn on")
    end
    Env.closeAll()
end)

test("text: when a sleep was", function()
    local function at(day, hour) return os.time{ year = 2026, month = 9, day = day, hour = hour } end
    local now = Env.now
    Env.now = at(23, 9) -- a Wednesday
    for _, c in ipairs({ { 22, 23, "last night" }, { 23, 1, "last night" }, { 22, 13, "yesterday" }, { 23, 7, "today" },
                         { 21, 22, "on Monday night" }, { 22, 2, "on Monday night" }, { 20, 14, "on Sunday" } }) do
        same(Text.when(at(c[1], c[2])), c[3])
    end
    Env.now = now
    same(Text.hours(48 * HOUR), "48 h")
    same(Text.hours(40 * 60), "40 min")
end)

test("pages: recording can be switched on again from the first page", function()
    local state = open(manyDays(3))
    state.enabled = false
    Dashboard:goTo("overview")
    local text, page = Env.paint()
    has(text, "Recording is off")
    page.def.blocks[2].tap(page)
    same(state.enabled, true)
    assert(not Env.paint():find("Recording is off", 1, true), "the notice is still there")
    Env.closeAll()
end)

test("pages: earlier weeks and years can still be reached", function()
    local store = years(4)
    open(store, { level_days = 365 })
    for _, tab in ipairs({ "days", "level" }) do
        Dashboard:goTo(tab)
        local back = 0
        while true do
            local text, page = Env.paint()
            assert(not text:find("Nothing was recorded", 1, true) or not page.def.back, tab .. ": nothing " .. back .. " back")
            if not page.def.back or back >= 60 then break end
            back = back + 1
            page.def.back(page)
        end
        same(back, tab == "days" and 60 or 4, tab .. ": steps back") -- a minute over four years, so four and a bit
    end
    Env.closeAll()
end)

-- for each of the list: 3 hours of charging to 100%, then `used` percent at 2 hours each; ends now
local function chargesOf(list)
    local total = 0
    for _, c in ipairs(list) do total = total + 3 * HOUR + c.used * 2 * HOUR end
    local store, at, row = history(NOW - total - 10 * HOUR)
    at(0, "start", { batt = 30 })
    at(10 * HOUR, "tick", { batt = 20 })
    for _, c in ipairs(list) do
        at(0, "charging", { charging = 1 })
        at(3 * HOUR, "unplugged", { charging = 0, batt = 100 })
        for _ = 1, c.used do at(2 * HOUR, "tick", { batt = row.batt - 1 }) end
    end
    return store, at
end

test("pages: Level's marker is there from the start, and a tap moves it", function()
    local store = manyDays(30)
    for _, days in ipairs({ 1, 7, 30, 365, "charge" }) do
        open(days == "charge" and chargesOf{ { used = 40 } } or store, { level_days = days })
        Dashboard:goTo("level")
        local text, page = Env.paint()
        has(text, "Now: ")
        local chart
        for _, p in ipairs(page.pages[1]) do
            if not chart and p.h > 300 and p.block.tap then chart = p end
        end
        chart.block.tap(page, chart.w / 2, 10, chart.w)
        assert(not Env.paint():find("Now: ", 1, true), "still at the latest reading")
        Env.closeAll()
    end
end)

test("pages: Charge shows the last charge, however little was used since", function()
    for _, used in ipairs({ 2, 40 }) do
        open(chargesOf{ { used = 60 }, { used = used } }, { level_days = "charge" }, 100 - used)
        Dashboard:goTo("level")
        local text = Env.paint()
        local unplugged = NOW - used * 2 * HOUR
        has(text, "Since " .. Text.date(unplugged))
        has(text, "Unplugged " .. Text.time(unplugged))
        has(text, "Plugged in " .. Text.time(unplugged - 3 * HOUR) .. ", 40%")
        has(text, Text.duration(used * 2 * HOUR) .. " since you unplugged it.")
        same(text:find("a full charge lasts", 1, true) ~= nil, used >= 20, "says how long a full one lasts")
        local figure
        for i, d in ipairs(Env.drawn) do if d.text == "Used" then figure = Env.drawn[i + 1].text break end end
        same(figure, tostring(used), "used since unplugging")
        Env.closeAll()
    end
end)

test("pages: Charge says when it was plugged in, also if it went to sleep that second", function()
    local store, at, row = history(NOW - 40 * HOUR)
    at(0, "start", { batt = 40 })
    at(10 * HOUR, "charging", { batt = 30, charging = 1 })
    local plugged = row.ts
    at(0, "suspend", { mode = "sleep" })
    at(3 * HOUR, "resume", { mode = "awake", batt = 100 })
    at(0, "unplugged", { charging = 0 })
    at(27 * HOUR, "tick", { batt = 80 })
    open(store, { level_days = "charge" })
    Dashboard:goTo("level")
    has(Env.paint(), "Plugged in " .. Text.time(plugged) .. ", 30%")
    Env.closeAll()
end)

test("pages: Charge pages back through the same charges as Charge cycles", function()
    local store = years(1)
    open(store, { level_days = "charge" })
    Dashboard:goTo("level")
    local cycles = Analysis.cycles(store, true)
    assert(#cycles > 5, "too few to say anything")
    for i, c in ipairs(cycles) do
        local text, page = Env.paint()
        if i > 1 then has(text, Text.date(c.start_ts) .. " – " .. Text.date(c.end_ts)) end
        same(page.def.back ~= nil, i < #cycles, "a charge before number " .. i)
        same(page.def.forward ~= nil, i > 1, "a charge after number " .. i)
        if page.def.back then page.def.back(page) end
    end
    Env.closeAll()
end)

test("pages: Charge while it is plugged in, before any charge, and with nothing recorded", function()
    local store, at = chargesOf{ { used = 60 } }
    at(0, "charging", { charging = 1 })
    Env.now = NOW + HOUR
    at(HOUR, "tick", { batt = 60 })
    open(store, { level_days = "charge" })
    Dashboard:goTo("level")
    has(Env.paint(), "Lasted 5 days.")
    Env.now = NOW

    local fresh, go = history(NOW - 5 * HOUR)
    go(0, "start")
    go(5 * HOUR, "tick", { batt = 90 })
    open(fresh, { level_days = "charge" })
    Dashboard:goTo("level")
    local text = Env.paint()
    has(text, "5 h since recording began.")
    assert(not text:find("lugged", 1, true), "a charge nobody saw")

    open(history(NOW), { level_days = "charge" })
    Dashboard:goTo("level")
    has(Env.paint(), "Nothing was recorded")
    Env.closeAll()
end)

test("pages: a charge after months in a dock, or of over a year, still gives a chart that can be read", function()
    local store, at = history(NOW - 90 * DAY)
    at(0, "start", { batt = 50 })
    at(60, "charging", { charging = 1 })
    for _ = 1, 88 do at(DAY, "tick", { batt = 100 }) end
    at(60, "unplugged", { charging = 0 })
    at(DAY, "tick", { batt = 90 })
    open(store, { level_days = "charge" })
    local from, to
    local Block = require("bl_page").Block
    local level = Block.level
    Block.level = function(c) from, to = c.from, c.to return level(c) end
    local ok, err = pcall(function()
        Dashboard:goTo("level")
        assert(to - from < 4 * DAY, "the dock takes up " .. (to - from) / DAY .. " days")
        Env.now = NOW + 3 * 365 * DAY
        Dashboard:goTo("level")
        assert(to - from <= 366 * DAY, "over a year")
    end)
    Block.level = level
    Env.closeAll()
    if not ok then error(err, 0) end
end)

test("pages: times of charges never overlap, and the newest one stays", function()
    local many = {}
    for i = 1, 40 do many[i] = { used = 3 + i % 5 } end -- charged twice a day
    local store = chargesOf(many)
    local last = NOW - many[#many].used * 2 * HOUR
    for _, size in ipairs({ { 1072, 1448 }, { 1448, 1072 }, { 758, 1024 } }) do
        Env.w, Env.h = size[1], size[2]
        for _, days in ipairs({ 1, 7, 30, "charge", 365 }) do
            open(store, { level_days = days })
            Dashboard:goTo("level")
            Env.paint()
            local times, newest = {}, false
            for _, d in ipairs(Env.drawn) do
                -- "12 Dec 21:30" over the chart, "18:30" by the line; the axis of a day begins its times with a weekday
                if d.text and (d.text:match("^%d+ %a+ %d+:%d+$") or d.text:match("lugged .*%d+:%d+")) then times[#times + 1] = d end
                if d.text and d.text:find(Text.time(last), 1, true) and d.text ~= Text.time(last) then newest = true end
            end
            local where = days .. " days at " .. size[1]
            if days == 365 then same(#times, 0, where)
            else assert(newest, where .. ": the newest is missing") end
            for i, a in ipairs(times) do
                for j = i + 1, #times do
                    local b = times[j]
                    assert(a.y ~= b.y or a.x + #a.text * 13 <= b.x or b.x + #b.text * 13 <= a.x, where .. ": " .. a.text .. " on " .. b.text)
                end
            end
            Env.closeAll()
        end
    end
end)

test("pages: a period of 'all time' chosen in an older version becomes a year", function()
    local prefs = { level_days = 0, cost_days = 0, explore = { by1 = "mode", days = 0, filters = {} } }
    open(years(1), prefs)
    same(prefs.level_days, 365)
    same(prefs.cost_days, 365)
    same(prefs.explore.days, 365)
    Env.closeAll()
end)

test("pages: once closed, nothing holds on to the book it was opened from", function()
    open(manyDays(3))
    Env.closeAll()
    for _, key in ipairs({ "main", "extra", "status", "setRecording" }) do same(Dashboard[key], nil, key) end
end)

------------------------------------------------------------ where it is most likely to go wrong

-- Months of anything that can happen, in random order.
local function chaos(seed, jump)
    math.randomseed(seed)
    local R = math.random
    local store, at, row = history(NOW - 120 * DAY)
    at(0, "start")
    while row.ts < NOW - DAY do
        local kind, asleep = R(100), row.mode == "sleep"
        if asleep then at(R(60, 12 * HOUR), "resume", { mode = "awake", batt = math.max(1, row.batt - R(0, 2)) })
        elseif kind <= 60 then at(R(1, 900), "tick", { batt = math.max(1, row.batt - (R(6) == 1 and 1 or 0)), fl_pct = R(0, 100), wifi = R(0, 2) })
        elseif kind <= 80 then at(R(1, 300), "suspend", { mode = "sleep" })
        elseif kind <= 83 then at(R(60, 9 * DAY), "start") -- stopped without a word
        elseif kind <= 86 then
            at(5, "exit", { mode = "closed" })
            row.up = R(1, 500) -- a reboot
            at(R(60, 9 * DAY), "start", { mode = "awake", batt = R(5, 100) })
        elseif kind <= 90 then
            at(5, "charging", { charging = 1 })
            at(R(60, 3 * HOUR), "unplugged", { charging = 0, batt = 100 })
        elseif kind <= 92 then at(R(1, 600), "tick", { batt = math.min(100, row.batt + 1) })
        elseif kind <= 94 then -- the level couldn't be read
            local batt = row.batt
            row.batt = nil
            at(60, "tick")
            row.batt = batt
        elseif kind <= 96 then row.ts = row.ts + R(-jump, jump)
        elseif kind <= 98 then
            at(5, "off", { mode = "off" })
            at(R(60, DAY), "start", { mode = "awake" })
        elseif row.batt then -- asleep in a drawer
            at(5, "suspend", { mode = "sleep" })
            at(R(8, 13) * DAY, "resume", { mode = "awake", batt = math.max(1, row.batt - 4) })
        end
    end
    store:flush()
    return store
end

-- what Analysis.total should say, the slow and simple way
local function bySimpleSum(store, since, till)
    local secs, drop = 0, 0
    for _, r in ipairs(store:query("SELECT * FROM intervals")) do
        local finish = math.max(r.start_ts, r.end_ts)
        if r.charging == 0 and r.mode ~= "off" and r.mode ~= "unknown" and r.drop_pct and r.secs > 0 and r.secs < 14 * DAY
           and r.end_ts > since and r.start_ts < till then
            local share = r.end_ts > r.start_ts and (math.min(finish, till) - math.max(r.start_ts, since)) / (r.end_ts - r.start_ts) or 1
            secs, drop = secs + r.secs * share, drop + r.drop_pct * share
        end
    end
    return secs, drop
end

test("weak spot: the shortcut to a period finds all of it, whatever happened to the clock", function()
    for seed = 1, 8 do
        local store = chaos(seed, 3 * DAY)
        for _ = 1, 12 do
            local since = NOW - math.random(1, 130) * DAY + math.random(0, DAY)
            local till = math.random(3) == 1 and NOW or since + math.random(1, 30 * DAY)
            local secs, drop = bySimpleSum(store, since, till)
            local g = Analysis.total(store, { since = since, till = till }) or { secs = 0, drop = 0 }
            if secs >= 60 then
                local where = string.format("seed %d, %d to %d", seed, since, till)
                near(g.secs, secs, where .. ": seconds", 0.01)
                near(g.drop, drop, where .. ": drop", 0.001)
            end
        end
    end
end)

test("weak spot: kept cycles match fresh ones after crashes, lost readings and clock changes", function()
    for seed = 21, 28 do
        local store = chaos(seed, 3 * DAY)
        local rows = store:query("SELECT * FROM samples ORDER BY id")
        local often = newStore()
        for i, r in ipairs(rows) do
            r.id = nil
            table.insert(often.samples, r)
            if i % 97 == 0 then Analysis.cycles(often) end
        end
        local want, n = cycleList(store)
        assert(n > 0, "no cycles")
        same(cycleList(often), want, "seed " .. seed)
    end
end)

test("weak spot: every page opens on months of trouble", function()
    for seed = 41, 44 do
        local store, prefs = chaos(seed, 40 * DAY), {}
        open(store, prefs)
        for _, p in ipairs(allPages(store, prefs)) do
            local ok, err = pcall(function() p[2]() Env.paint() end)
            if not ok then error("seed " .. seed .. ", " .. p[1] .. ": " .. tostring(err), 0) end
        end
        Env.closeAll()
    end
end)

test("weak spot: the clock is before every record, or years after the last", function()
    local store = manyDays(20)
    for _, off in ipairs({ -3 * 365 * DAY, -10 * DAY, 3 * 365 * DAY }) do
        Env.now = NOW + off
        local prefs = {}
        open(store, prefs)
        for _, p in ipairs(allPages(store, prefs)) do
            local ok, err = pcall(function() p[2]() Env.paint() end)
            if not ok then error(off / DAY .. " days off, " .. p[1] .. ": " .. tostring(err), 0) end
        end
        Env.closeAll()
    end
end)

local ZONES = { "UTC", "Europe/London", "America/New_York", "Asia/Kolkata", "Australia/Adelaide", "America/Santiago", "Asia/Beirut" }

test("weak spot: each day starts on that day, also where midnight is skipped", function()
    for _, zone in ipairs(ZONES) do
        Env.inZone(zone, function()
            local noon = os.time{ year = 2026, month = 1, day = 1, hour = 12 }
            local d = os.date("*t", noon)
            for i = 0, 400 do
                local want = os.date("%Y-%m-%d", os.time{ year = d.year, month = d.month, day = d.day + i, hour = 12 })
                same(os.date("%Y-%m-%d", Text.dayStart(noon, i)), want, "day " .. i)
            end
        end)
    end
end)

test("weak spot: over a clock change, the days still add up to the week", function()
    -- a year of the same use, seen from the weeks around each zone's changes
    local store = years(1)
    for _, zone in ipairs(ZONES) do
        Env.inZone(zone, function()
            for week = 1, 50, 3 do
                local from = Text.dayStart(NOW, -7 * week)
                local to = Text.dayStart(from, 7)
                local whole, secs, drop, n = Analysis.total(store, { since = from, till = to }), 0, 0, 0
                local seen = {}
                for _, g in ipairs(Analysis.group(store, { by = { "day" }, since = from, till = to })) do
                    secs, drop, n = secs + g.secs, drop + g.drop, n + 1
                    seen[g.names[1]] = true
                end
                near(secs, whole.secs, "week " .. week .. ": seconds", 1)
                near(drop, whole.drop, "week " .. week .. ": drop", 0.01)
                same(n, 7, "week " .. week .. ": days")
                for i = 0, 6 do
                    assert(seen[os.date("%Y-%m-%d", Text.dayStart(from, i))], "week " .. week .. ": day " .. i .. " is missing")
                end
            end
        end)
    end
end)

test("weak spot: hours are cut on the hour, also in zones half an hour off", function()
    for _, zone in ipairs({ "UTC", "Asia/Kolkata", "Asia/Kathmandu", "America/St_Johns" }) do
        Env.inZone(zone, function()
            local store, at = history(os.time{ year = 2026, month = 8, day = 3, hour = 10 })
            at(0, "suspend", { mode = "sleep" })
            at(2 * HOUR, "resume", { mode = "awake", batt = 96 })
            local groups = Analysis.group(store, { by = { "hour" } })
            same(#groups, 2, "hours")
            for g, name in ipairs({ "10", "11" }) do
                same(groups[g].names[1], name)
                near(groups[g].secs, HOUR, "hour " .. name, 1)
                near(groups[g].drop, 2, "hour " .. name .. ": drop", 0.01)
            end
        end)
    end
end)

test("weak spot: use that was interrupted is as unsure as the number of times it was", function()
    local store, at = history()
    at(0, "start", { fl_pct = 40 })
    for _ = 1, 4 do
        at(HOUR, "frontlight", { fl_pct = 0 })
        at(HOUR, "frontlight", { fl_pct = 40 })
    end
    for _, g in ipairs(Analysis.group(store, { by = { "brightness" } })) do near(g.runs, 4, g.names[1]) end
end)

test("weak spot: the chart isn't drawn, or added up, across a reading that failed", function()
    local store, at, row = history()
    at(0, "start", { batt = 90 })
    at(600, "tick")
    row.batt = nil
    at(600, "tick")
    at(600, "tick", { batt = 80 })
    at(600, "tick")
    for _, step in ipairs({ false, DAY }) do
        local list = Analysis.timeline(store, NOW - 20 * DAY, NOW, step or nil)
        same(#list, 2, "pieces")
        same(#Analysis.stretches(list), 2, "stretches")
    end
end)

test("weak spot: joined pieces are still one stretch, for what a tap on the chart says", function()
    local store = years(1)
    local from = NOW - 30 * DAY
    local all = Analysis.stretches(Analysis.timeline(store, from, NOW))
    local joined = Analysis.stretches(Analysis.timeline(store, from, NOW, 1500)) -- two or three to a piece
    same(#joined, #all, "stretches")
    for i, s in ipairs(all) do
        same(joined[i].end_ts, s.end_ts, "end of stretch " .. i)
        near(joined[i].drop, s.drop, "drop of stretch " .. i)
    end
end)

test("weak spot: cycles worked out by an older version's rules are thrown away", function()
    local store, path = newStore()
    store:write(function(conn)
        conn:exec("INSERT INTO cycles VALUES (1, 5, 0, 1, 100, 10, 1, 90, 1)")
        conn:exec("DROP VIEW intervals")
        conn:exec("CREATE VIEW intervals AS SELECT 1 AS id")
    end)
    same(#Store.new(path, false):query("SELECT * FROM cycles"), 0)
end)

test("weak spot: Days pages back without losing or repeating a day", function()
    for _, zone in ipairs({ "Europe/London", "America/Santiago" }) do
        Env.inZone(zone, function()
            local store = years(1)
            open(store)
            Dashboard:goTo("days")
            local want = {}
            for _, g in ipairs(Analysis.group(store, { by = { "day" } })) do want[g.names[1]] = Text.percent(g.drop) end
            for back = 0, 30 do
                local _text, page = Env.paint()
                local values = {}
                for i = 1, 7 do values[i] = want[os.date("%Y-%m-%d", Text.dayStart(Env.now, i - 7 - 7 * back))] or "?" end
                local shown = {}
                for _, d in ipairs(Env.drawn) do
                    if d.what == "text" and d.text:match("^%d+%%$") then shown[#shown + 1] = d.text end
                end
                local line = " " .. table.concat(shown, " ") .. " "
                assert(line:find(" " .. table.concat(values, " ") .. " ", 1, true),
                    back .. " weeks back: expected " .. table.concat(values, " ") .. ", page has" .. line)
                page.def.back(page)
            end
            Env.closeAll()
        end)
    end
end)

test("weak spot: a database from the version before opens, and says the same", function()
    local store, path = newStore()
    local source = badNight()
    store:write(function(conn)
        for _, name in ipairs({ "cycles" }) do conn:exec("DROP TABLE " .. name) end
        conn:exec("DROP INDEX procs_end")
        conn:exec("DROP VIEW intervals")
        conn:exec("CREATE VIEW intervals AS SELECT 1 AS id, 'old' AS mode")
    end)
    local again = Store.new(path, false)
    for _, r in ipairs(source:query("SELECT * FROM samples ORDER BY id")) do r.id = nil table.insert(again.samples, r) end
    same(#Analysis.sleeps(again, 0), 8)
    same(cycleList(again), (cycleList(source)))
    local prefs = {}
    open(again, prefs)
    for _, p in ipairs(allPages(again, prefs)) do p[2]() Env.paint() end
    Env.closeAll()
end)

test("weak spot: a book's title can hold anything", function()
    local titles = { [[O'Brien's "50% off" %1 %d]], "two\nlines", "Ω, 漢字 - 1-2", "?" }
    local store, at = history()
    at(0, "start", { batt = 90 })
    for _, title in ipairs(titles) do
        at(1, "screen", { book = title })
        at(2 * HOUR, "tick", { batt = 85 })
    end
    open(store)
    for _, title in ipairs(titles) do
        same(#Analysis.group(store, { by = { "context" }, filters = { book = title } }), 1, title)
        Advanced:explore{ by1 = "wifi", by2 = "book", days = 30, filters = { book = title } }
        Env.paint()
    end
    same(#Analysis.group(store, { by = { "book", "wifi" } }), 4, "titles")
    Env.closeAll()
end)

test("weak spot: the database can't be read while a page is open", function()
    local store = manyDays(20)
    open(store)
    Env.locked = true
    local ok, err = pcall(function() Dashboard:goTo("days") end)
    Env.locked = nil
    same(ok, false, "opening the page")
    assert(tostring(err):find("locked", 1, true), err)
    Dashboard:goTo("days") -- and works again afterwards
    Env.paint()
    Env.closeAll()
end)

test("weak spot: the first minutes, when there is next to nothing to divide by", function()
    for _, secs in ipairs({ 0, 1, 59, 61, 3599 }) do
        local store, at = history(NOW - secs)
        at(0, "start")
        if secs > 0 then at(secs, "tick") end
        local prefs = {}
        open(store, prefs)
        for _, p in ipairs(allPages(store, prefs)) do
            local ok, err = pcall(function()
                p[2]()
                local text = Env.paint()
                assert(not text:find("nan", 1, true) and not text:find("inf", 1, true), "a figure that isn't one")
            end)
            if not ok then error(secs .. " s, " .. p[1] .. ": " .. tostring(err), 0) end
        end
        Env.closeAll()
    end
end)

------------------------------------------------------------ years of records

test("scale: no page does more work after four years than after one", function()
    local work, rows = {}, {}
    for _, n in ipairs({ 1, 4 }) do
        local store, prefs = years(n), {}
        open(store, prefs)
        Analysis.cycles(store) -- the first look goes through everything, once
        for _, p in ipairs(allPages(store, prefs)) do
            Env.closeAll()
            open(store, prefs)
            Env.steps = 0
            p[2]()
            Env.paint()
            work[p[1]] = work[p[1]] or {}
            work[p[1]][n] = Env.steps
        end
    end
    for name, w in pairs(work) do
        -- cycles lists them all, a few a month: that may grow, but not with the samples
        local most = name == "cycles" and w[1] + 20000 or w[1] * 1.1 + 2000
        if w[4] > most then rows[#rows + 1] = string.format("%s: %d steps after a year, %d after four", name, w[1], w[4]) end
    end
    Env.closeAll()
    if #rows > 0 then error(table.concat(rows, "\n"), 0) end
end)

test("scale: going far back in Days loads only the older weeks", function()
    open(years(4))
    Dashboard:goTo("days")
    local loads = {}
    for back = 1, 100 do
        local _text, page = Env.paint()
        Env.steps = 0
        page.def.back(page)
        if Env.steps > 1000 then loads[#loads + 1] = Env.steps end
        assert(#loads == 0 or back >= 8, "loaded again after " .. back)
    end
    assert(#loads >= 5, "loaded " .. #loads .. " times")
    assert(loads[#loads] < loads[1] * 1.5, loads[1] .. " steps at first, " .. loads[#loads] .. " in the end")
    Env.closeAll()
end)

test("scale: a year's chart is drawn from far fewer pieces than were recorded", function()
    local store, timeline, drawn = years(1), Analysis.timeline, nil
    open(store)
    Analysis.timeline = function(...)
        drawn = timeline(...)
        return drawn
    end
    local ok, err = pcall(function()
        for _, days in ipairs({ 30, 365 }) do
            Dashboard.prefs.level_days = days
            Dashboard:goTo("level")
            local all = #timeline(store, NOW - days * DAY, NOW)
            if days == 365 then assert(#drawn < all / 3, #drawn .. " of " .. all) end
            assert(#drawn <= 4000, #drawn .. " pieces for " .. days .. " days")
        end
    end)
    Analysis.timeline = timeline
    Env.closeAll()
    if not ok then error(err, 0) end
end)

------------------------------------------------------------ run

local failed, ran, began = 0, 0, os.clock()
for _, t in ipairs(tests) do
    if not arg[1] or t.name:find(arg[1], 1, true) then
        ran = ran + 1
        local ok, err = xpcall(t.fn, function(e) return type(e) == "string" and e or debug.traceback(tostring(e)) end)
        Env.locked, Env.now, Env.w, Env.h = nil, NOW, 1072, 1448
        Env.stack, Env.dialog, Dashboard.main = {}, nil, nil
        if not ok then failed = failed + 1 end
        print((ok and "ok    " or "FAIL  ") .. t.name .. (ok and "" or "\n      " .. tostring(err):gsub("\n", "\n      ")))
    end
end
for _, path in ipairs(files) do os.remove(path) end
print(string.format("%d of %d passed in %.1f s", ran - failed, ran, os.clock() - began))
os.exit(failed == 0 and ran > 0 and 0 or 1)
