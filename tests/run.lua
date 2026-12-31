-- Tests for Battery log, on this computer: luajit tests/run.lua [name]
-- With a name, only the tests with that in theirs. No KOReader or device needed;
-- how it looks, and what a device's files hold, can only be seen on a device.

local HERE = arg[0]:match("^(.*/)") or "./"
package.path = HERE .. "?.lua;" .. HERE .. "../?.lua;" .. package.path
local Env = require("env")
local Analysis, Collector = require("batterylog/analysis"), require("batterylog/collector")
local Dashboard, Advanced, Data = require("batterylog/dashboard"), require("batterylog/advanced"), require("batterylog/data")
local Recorder, Store, Text = require("batterylog/recorder"), require("batterylog/store"), require("batterylog/text")

local logger = require("logger")
local warn = logger.warn -- fails the test, unless it expects one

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

-- Calls fn(path) with a new folder, which is deleted afterwards.
local function readCsv(dir, name)
    local f = assert(io.open(dir .. "/" .. name .. ".csv"))
    local text = f:read("*a")
    f:close()
    return text
end

local function inFolder(fn)
    local dir = os.tmpname()
    os.remove(dir)
    os.execute("mkdir '" .. dir .. "'")
    local ok, err = pcall(fn, dir)
    os.execute("rm -r '" .. dir .. "'")
    if not ok then error(err, 0) end
end

local function newStore()
    local path = os.tmpname()
    files[#files + 1] = path
    return Store.new(path, false), path
end

-- Turns a store's file into one that an older version left behind.
local function makeOld(store, version)
    store:write(function(conn)
        conn:exec("DROP TABLE plugin_days")
        if version < 4 then conn:exec("DROP TABLE archive") end
        if version < 3 then conn:exec("DROP TABLE stretches") end
        conn:exec("PRAGMA user_version = " .. version)
    end)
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
    at(0, "start", { charge_full = 1500000 })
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
    prefs = prefs or {}
    local state = { enabled = true }
    local defaults = { large_text = false, interval = 120, processes = true, record_titles = false }
    Dashboard:show{ store = store, prefs = prefs, export_dir = "/nowhere", device_name = "test",
        now = function() return { batt = batt or 57, charging = 0 } end,
        status = function() return { enabled = state.enabled, stopped = false } end,
        setRecording = function(on) state.enabled = on end,
        setting = function(key) if prefs[key] ~= nil then return prefs[key] end return defaults[key] end }
    return state
end

-- every page there is, as { name, function that opens it }
-- Touches the page on top where it shows this text; and what it says after that.
local function touch(text)
    local _text, page = Env.paint()
    for _, d in ipairs(Env.drawn) do
        if d.text == text then
            page:onTapPage(nil, { pos = { x = d.x + 1, y = d.y - 1 } })
            return Env.paint()
        end
    end
    error("not on the page: " .. text .. "\n" .. _text, 2)
end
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
    page("health", function() require("batterylog/health").show(store) end)
    page("trend", function() require("batterylog/diagnostics").trend(store) end)
    page("measurements", function() require("batterylog/diagnostics").measurements(store, Dashboard:answers(), 30) end)
    page("compare", function() Advanced:compare() end)
    page("cycles", function() Advanced:cycles() end)
    page("processes", function() Advanced:processes() end)
    page("settings", function() Data.settings(Dashboard) end)
    page("records", function() Data.records(Dashboard) end)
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
    local bat = "/sys/class/power_supply/mc13892_bat/"
    put(bat .. "type", "Battery\n")
    put(bat .. "capacity", "61\n")
    put(bat .. "charge_now", "910000\n")
    put(bat .. "temp", "253\n")
    put(bat .. "charge_full", "1530000")
    put(bat .. "charge_full_design", "1700000")
    put(bat .. "battery_cycle", "238")
    put(bat .. "current_now", "-42000")
    put(bat .. "voltage_now", "3870000")
    put(bat .. "serial_number", "PRIVATE")
    put("/proc/net/dev", "Inter-|   Receive  |  Transmit\n face |bytes packets errs\n"
        .. "    lo: 9 9 0 0 0 0 0 0 9 9 0 0 0 0 0 0\n wlan0: 5000 40 0 0 0 0 0 0 700 30 0 0 0 0 0 0\n")
    put("/proc/stat", "cpu  100 0 200 5000 50 0 0 0 0 0\n")
    put("/proc/7/stat", "7 (a (b) c) S 1 1 1 0 0 0 0 0 0 0 150 50 0 0 20 0 1 0 900 0\n")
    Collector.root = root
    Collector.reset()
    local ok, err = pcall(function()
        local row = Collector.read{ device = {}, network = {}, powerd = {
            getCapacityHW = function() return 61 end, isCharging = function() return false end } }
        local info = Collector.batteryInfo()
        same(info.cycles, 238)
        same(info.retained, 90)
        same(info.temp, 25.3)
        local health = require("batterylog/health")
        inFolder(function(dir)
            local store, at = history(NOW - 60)
            at(0, "start", { charge_full = 1530000 })
            at(60, "tick")
            health.show(store, dir)
            local text = Env.paint()
            for _, part in ipairs({ "0%", "25%", "100%", "1,530 mAh", "238" }) do has(text, part) end
            has(touch("Live measurements"), "3.87 V")
            has(Env.paint(), "-42 mA")
            has(touch("Device report"), "charge_full_design")
            touch("Save report")
            local f = assert(io.open(dir .. "/batterylog-device.txt"))
            local report = f:read("*a")
            f:close()
            has(report, "battery_cycle")
            has(report, "238")
            assert(not report:find("PRIVATE"))
            Env.closeAll()
        end)
        -- the Kindle Oasis: the same in mAh, mA and mV, but its design capacity in uAh
        for key, value in pairs({ charge_now = "910", charge_full = "1530", charge_full_design = "1700000",
                                  voltage_now = "3870", current_now = "-42" }) do put(bat .. key, value) end
        local milli = Collector.batteryInfo()
        for _, key in ipairs({ "charge_now", "charge_full", "charge_full_design", "voltage_now", "current_now", "retained" }) do
            same(milli[key], info[key], key)
        end
        same(milli.raw.charge_full, "1530", "the report shows what the device said")
        put(bat .. "charge_full_design", "1700")
        same(Collector.batteryInfo().retained, info.retained, "all in mAh")
        same(Collector.read{ device = {}, network = {}, powerd = {} }.charge_full, 1530, "and so do the records")
        -- a chip that may have lost its history says it is like new
        for _, case in ipairs({ { "1690", "5", true }, { "1690", "238", false }, { "1530", "5", false } }) do
            put(bat .. "charge_full", case[1])
            put(bat .. "cycle_count", case[2])
            require("batterylog/health").show(newStore())
            same(Env.paint():find("may have lost its history", 1, true) ~= nil, case[3], case[1] .. " mAh, " .. case[2] .. " cycles")
            Env.closeAll()
        end
        -- without a full capacity, the design capacity's unit says nothing of the rest
        put(bat .. "charge_full", "0")
        put(bat .. "charge_full_design", "1700000")
        same(Collector.batteryInfo().charge_now, 910000, "charge_now by the voltage")
        put(bat .. "charge_full", "1530")
        put(bat .. "charge_full_design", "0")
        put(bat .. "cycle_count", "0")
        info = Collector.batteryInfo()
        same(info.cycles, 0)
        same(info.retained, nil)
        same(row.batt, 61, "level")
        same(row.charging, 0, "charging")
        same(row.charge_now, 910000, "charge_now")
        near(row.temp, 25.3, "temperature")
        near(row.cpu_total, 3, "processor seconds")
        same(row.wifi, nil, "Wi-Fi, which can't be read here")
        same(row.rx_total, 5000, "bytes received")
        same(row.tx_total, 700, "bytes sent")
        -- a light, Wi-Fi in each of its states, and a level that couldn't be read
        local lit, on, connected = true, true, true
        local env = { device = { hasFrontlight = function() return true end },
            network = { isWifiOn = function() return on end, isConnected = function() return connected end },
            powerd = { fl_intensity = 6, fl_max = 24, isFrontlightOn = function() return lit end,
                       getCapacityHW = function() return 0 end } }
        row = Collector.read(env)
        same(row.batt, 61, "a level of 0 is a failed read: the kernel's own is used")
        same(row.charging, nil, "charging, which can't be read here")
        same(row.fl_pct, 25, "light")
        same(row.wifi, 2, "Wi-Fi connected")
        env.powerd.isCharging = function() return true end -- what it says when it can't tell
        put(bat .. "status", "Discharging\n")
        same(Collector.read(env).charging, 0, "charging, by the kernel")
        put(bat .. "capacity", "0\n")
        same(Collector.read(env).batt, nil, "no level anywhere")
        local device = require("device")
        local before = device.getPowerDevice
        device.getPowerDevice = function() return env.powerd end
        info = Collector.batteryInfo()
        device.getPowerDevice = before
        same(info.batt, nil, "nor in Battery health")
        put(bat .. "capacity", "61\n")
        lit, connected = false, false
        row = Collector.read(env)
        same(row.fl_pct, 0, "light off")
        same(row.wifi, 1, "Wi-Fi on, not connected")
        on = false
        same(Collector.read(env).wifi, 0, "Wi-Fi off")
        local radio = "/sys/class/rfkill/rfkill1/"
        put(radio .. "type", "bluetooth")
        put(radio .. "state", "0")
        same(Collector.read(env).bt, nil, "absent radio is not probed on every sample")
        Collector.reset()
        same(Collector.read(env).bt, 0)
        put(radio .. "state", "1")
        same(Collector.read(env).bt, 1, "switch state is read even with a cached path")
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
        collector = { read = function() return { batt = r.batt, cpu_total = r.cpu, fl_on = 1, fl_pct = 40, wifi = 2,
                                               charge_now = r.charge_now, charge_full = r.charge_full } end,
                      processes = function() return {} end, processDelta = function() return {} end },
        store = store, env = { device = { isKobo = function() return true end,
                                          canStandby = function() return true end } },
        clock = { up = function() return r.up end, wall = function() return r.wall end },
        to_s = function(t) return t end, screen = function() return { context = r.context or "reader" } end,
        track_processes = function() return true end,
    }
    function r.go(secs, reason) r.up, r.wall = r.up + secs, r.wall + secs r.recorder:sample(reason) end
    return r
end

test("recorder: toggling processes starts a fresh baseline immediately", function()
    local store = newStore()
    local r = newRecorder(store)
    local enabled = false
    r.recorder.track_processes = function() return enabled end
    r.recorder.collector.processes = function() return r.up end
    r.recorder.collector.processDelta = function(a, b)
        return { { name = "reader", cpu_s = b - a } }
    end
    r.go(0, "start")
    enabled = true
    r.recorder:resetProcesses()
    r.go(900, "tick")
    same(store.procs[1].cpu_s, 900)
    enabled = false
    r.recorder:resetProcesses()
    r.go(600, "tick")
    enabled = true
    r.recorder:resetProcesses()
    r.go(900, "tick")
    same(store.procs[2].cpu_s, 900)
end)

test("recorder: failed writes keep at most 500 process rows even in batches", function()
    local store = newStore()
    store.flush = function() error("busy") end
    local r = newRecorder(store)
    r.recorder.collector.processDelta = function()
        local rows = {}
        for i = 1, 12 do rows[i] = { name = tostring(i), cpu_s = 1 } end
        return rows
    end
    r.go(0, "start")
    for i = 1, 60 do r.go(900, "tick") end
    same(#store.procs, 500)
    same(store.procs[500].end_ts, r.wall)
end)

test("privacy: remove persisted and pending titles without losing samples", function()
    local store, at = history(NOW)
    at(0, "start", { book = "Private" })
    store:flush()
    at(60, "tick")
    store:removeTitles()
    same(#store:query("SELECT id FROM samples WHERE book IS NULL"), 2)
    same(#store:query("SELECT id FROM intervals WHERE book IS NULL"), 1)
end)

test("privacy: title-free CSV preserves process and device names and original data", function()
    local store, at = history(NOW)
    at(0, "start", { book = "Private" })
    at(60, "tick")
    store.procs[1] = { name = "reader" }
    inFolder(function(dir)
        Analysis.export(store, dir, "Device")
        for _, name in ipairs({ "samples", "intervals", "processes" }) do
            local text = readCsv(dir, name)
            assert(not text:find("Private"))
            has(text, "Device")
            if name == "processes" then has(text, "reader") end
        end
        same(#store:query("SELECT id FROM samples WHERE book = 'Private'"), 2)
    end)
end)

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

test("recorder: after waking it is in use again, and each count starts anew", function()
    local store = newStore()
    local r = newRecorder(store)
    local device = r.recorder.env.device
    device.total_standby_time = 0
    r.go(0, "start")
    r.recorder.page_turns = 7
    device.total_standby_time = 40
    r.go(600, "suspend")
    device.total_suspend_time = 3500
    r.go(3600, "resume")
    r.go(600, "tick")
    r.go(600, "suspend")
    local rows = store:query("SELECT mode, page_turns, standby_s, suspend_s FROM intervals ORDER BY id")
    same(#rows, 4)
    same(rows[1].mode .. rows[2].mode .. rows[3].mode .. rows[4].mode, "awakesleepawakeawake")
    same(rows[1].page_turns, 7)
    same(rows[2].page_turns, 0, "page turns afterwards")
    same(rows[1].standby_s, 40)
    same(rows[3].standby_s, 0, "standby afterwards")
    same(rows[2].suspend_s, 3500)
end)

test("recorder: processes are noted every 15 minutes of use", function()
    local r = newRecorder(newStore())
    local n = 0
    r.recorder.collector.processes = function() n = n + 1 return {} end
    r.go(0, "start")
    for _ = 1, 4 do r.go(300, "tick") end
    same(n, 2)
end)

test("recorder: a write that failed isn't tried again at every sample", function()
    local store = newStore()
    local r = newRecorder(store)
    r.go(0, "start")
    local tries, flush = 0, store.flush
    store.flush = function() tries = tries + 1 error("busy", 0) end
    r.go(60, "charging")
    r.go(60, "unplugged")
    r.go(60, "close")
    same(tries, 1, "tries within 5 minutes")
    r.go(300, "charging")
    same(tries, 2, "tries after 5 minutes")
    r.go(10, "exit")
    same(tries, 3, "tries on the way out")
    store.flush = flush
end)

test("recorder: put back, such a clock doesn't fold what follows into the sample before", function()
    local store = newStore()
    local r = newRecorder(store)
    r.go(0, "start")
    r.go(300, "tick")
    r.go(-3600, "tick")
    for _ = 1, 3 do r.go(300, "tick") end
    store:flush()
    local rows = store:query("SELECT secs FROM intervals ORDER BY id")
    same(#rows, 5)
    for i = 3, 5 do same(rows[i].secs, 300, "interval " .. i) end
end)

test("recorder: a restart never folds samples together", function()
    local store = newStore()
    local r = newRecorder(store)
    r.go(0, "start")
    r.go(300, "tick")
    store:flush()
    -- the device restarted: a new recorder, and uptime runs from 0 again
    local again = newRecorder(store)
    again.up, again.wall = 20, r.wall + 60
    again.go(0, "start")
    again.go(300, "tick")
    store:flush()
    same(#store:query("SELECT id FROM samples"), 4)
end)

test("recorder: put back, a clock doesn't stop the samples where it stands in for uptime", function()
    local store = newStore()
    local r = newRecorder(store)
    r.go(0, "start")
    r.up = r.up - 5 * HOUR
    r.recorder:poll(120, "reader")
    same(#store.samples, 1)
    r.up = r.up + 60
    r.recorder:poll(120, "reader")
    same(#store.samples, 1, "a minute later")
end)

------------------------------------------------------------ the database

local function spoil(path)
    local f = assert(io.open(path, "w"))
    f:write(("not a database "):rep(500))
    f:close()
end

test("store: a file whose table definitions are damaged is set aside too", function()
    local store, at, _, path = history()
    at(0, "start")
    store:flush()
    local f = assert(io.open(path, "r+b"))
    f:seek("set", 1536)
    f:write(("\0"):rep(512))
    f:close()
    local again = Store.new(path, false)
    again.samples[1] = { ts = NOW, up = 1, reason = "start", mode = "awake", batt = 50 }
    again:flush()
    same(#again:query("SELECT id FROM samples"), 1)
    same(again:hasDamaged(), true)
end)

test("history: long titles make smaller blocks, and none is lost", function()
    local store, at = history(NOW - 300 * DAY)
    for i = 1, 300 do at(60, "tick", { book = i .. ("書"):rep(500) }) end
    store:flush()
    local before = store:query("SELECT id, book FROM samples ORDER BY id")
    local History = require("batterylog/history")
    History.maintain(store, "compress", 0, NOW)
    same(#store:query("SELECT id FROM samples"), 0)
    local full = History.withArchive(store)
    local after = full:query("SELECT id, book FROM samples ORDER BY id")
    full:close()
    same(#after, 300)
    for i, r in ipairs(before) do same(after[i].book, r.book) end
end)

test("store: a damaged file is set aside, and recording goes on in a new one", function()
    local path, told = select(2, newStore()), 0
    spoil(path)
    local store = Store.new(path, false, function() told = told + 1 end)
    same(store:hasDamaged(), false)
    local r = newRecorder(store)
    r.go(0, "start")
    r.go(60, "suspend")
    same(r.recorder.write_error, nil)
    same(#store:query("SELECT id FROM samples"), 2)
    same(told, 1, "times told")
    same(store:hasDamaged(), true)
    -- the same if it happens on the way
    spoil(path)
    r.go(3600, "resume")
    r.go(60, "suspend")
    same(r.recorder.write_error, nil)
    same(#store:query("SELECT id FROM samples"), 2, "rows in the newest file")
    -- or if a page is what finds out
    spoil(path)
    same(#store:query("SELECT id FROM samples"), 0, "rows after reading")
    store:clear()
    same(store:hasDamaged(), false, "after deleting everything")
end)

test("store: a file that is only locked stays where it is", function()
    local store, at, _, path = history()
    at(0, "start")
    store:flush()
    Env.locked = true
    same(pcall(store.query, store, "SELECT 1"), false)
    Env.locked = nil
    same(store:hasDamaged(), false)
    same(#Store.new(path, false):query("SELECT id FROM samples"), 1)
end)

test("store: deleted while KOReader runs, the file is made again", function()
    local store, at, _, path = history()
    at(0, "start")
    store:flush()
    os.remove(path)
    at(60, "tick")
    pcall(store.flush, store) -- finds out
    store:flush()
    same(#store:query("SELECT id FROM samples"), 1)
end)

local History = require("batterylog/history")

test("Kobo wake: old and compressed records move the gauge correction without changing samples", function()
    local old, at, row, path = history()
    at(0, "suspend", { mode = "sleep", batt = 80, charge_full = 2000000, charge_now = 1600000 })
    at(7200, "resume", { mode = "awake", charge_now = 1599000, suspend_s = 7180 })
    local cut = row.ts
    at(2, "wifi", { batt = 79, charge_now = 1580000, cpu_s = 1 })
    at(120, "tick", { charge_now = 1579000 })
    near(old:query("SELECT drop_pct FROM intervals WHERE id=1")[1].drop_pct, .05)
    local store = Store.new(path, false, nil, true)
    local function verify(db)
        local rows = db:query("SELECT * FROM intervals ORDER BY id")
        near(rows[1].drop_pct, 1)
        same(rows[1].secs, 7200)
        same(rows[1].batt_end, 79)
        same(rows[2].batt_start, 79)
        same(rows[2].drop_pct, 0)
        same(rows[2].cpu_s, 1)
        near(Analysis.sleeps(db, NOW - 11 * DAY)[1].drop, 1)
        near(rows[3].drop_pct, .05)
        same(db:query("SELECT charge_now FROM samples WHERE id=2")[1].charge_now, 1599000)
    end
    verify(store)
    History.maintain(store, "compress", 0, cut)
    local full = History.withArchive(store)
    verify(full)
    full:close()
end)

test("Kobo wake: signed corrections require an uninterrupted discharge and a prompt reading", function()
    local function drop(reason, delay, fields, resume)
        local store, at = history()
        store.delayed_gauge = true
        at(0, "suspend", { mode = "sleep", batt = 60, charge_full = 1000000, charge_now = 600000 })
        at(3600, "resume", { mode = "awake", suspend_s = 3580 })
        for key, value in pairs(resume or {}) do store.samples[2][key] = value end
        store:flush()
        at(delay, reason, fields)
        return store:query("SELECT drop_pct FROM intervals WHERE id=1")[1].drop_pct
    end
    near(drop("screen", 3, { charge_now = 602000 }), -.2)
    same(drop("screen", 1, { charge_now = 599000, batt = 59 }), 0, "one gauge step")
    same(drop("screen", 1, { charge_now = 601000 }), 0, "one step upward")
    same(drop("screen", 1, { charge_now = 595000 }, { suspend_s = 0 }), 0, "no suspend")
    same(drop("screen", 1, { charge_now = 595000 }, { suspend_s = 12 }), 0, "brief suspend")
    near(drop("screen", 1, { charge_now = 590000 }, { charge_now = 595000 }), .5, "already updated")
    same(drop("screen", 1, { charge_now = 595000, batt = 55 }), 0, "untrusted gauge")
    same(drop("wifi", 8, { charge_now = 590000 }), 0)
    same(drop("screen", 2, { charge_now = 590000, charging = 1 }), 0)
    same(drop("charging", 1, { charging = 1, batt = 59 }), 0)
    same(drop("suspend", 2, { charge_now = 590000, mode = "sleep" }), 0)
    same(drop("start", 1, { charge_now = 590000 }), 0)
    same(drop("screen", 2, { charge_now = 590000, charge_full = 990000, batt = 59 }), 0)
end)

test("Kobo wake: a missing second reading cannot replace a valid one", function()
    local store = newStore()
    store.delayed_gauge = true
    local r = newRecorder(store)
    r.go(0, "suspend")
    r.go(7200, "resume")
    r.go(.1, "wifi")
    r.batt = nil
    r.go(2.9, "screen")
    same(store:query("SELECT batt FROM samples ORDER BY id DESC LIMIT 1")[1].batt, 80)
end)

test("Kobo wake: an early light event cannot hide the settled reading", function()
    local store = newStore()
    store.delayed_gauge = true
    local r = newRecorder(store)
    local read = r.recorder.collector.read
    r.recorder.collector.read = function()
        r.charge_now, r.charge_full = r.batt * 10000, 1000000
        local row = read()
        row.charging = 0
        return row
    end
    r.go(0, "suspend")
    r.recorder.env.device.total_suspend_time = 7180
    r.go(7200, "resume")
    r.go(.1, "frontlight")
    r.batt = 78
    r.go(2.9, "screen")
    same(store:query("SELECT drop_pct FROM intervals WHERE mode='sleep'")[1].drop_pct, 2)
end)

test("standby: unsupported and missing counters do not masquerade as measured zero", function()
    local store = newStore()
    local r = newRecorder(store)
    local device = r.recorder.env.device
    device.canStandby = function() return false end
    device.total_standby_time = 0
    r.go(0, "start")
    r.go(10, "tick")
    device.canStandby = function() return true end
    device.total_standby_time = nil
    r.go(10, "tick")
    device.total_standby_time = 0
    r.go(10, "tick")
    r.go(10, "tick")
    local rows = store:query("SELECT standby_s FROM intervals ORDER BY id")
    same(rows[1].standby_s, nil)
    same(rows[2].standby_s, nil)
    same(rows[3].standby_s, nil)
    same(rows[4].standby_s, 0)
end)

test("standby: live measurements distinguish disabled, unsupported and enabled", function()
    local device = require("device")
    local original, timeout = device.canStandby, Env.saved.auto_standby_timeout_seconds
    local disabled = Env.saved.plugins_disabled
    for _, case in ipairs({ { false, 10, "Unsupported" }, { true, -1, "Disabled" },
                            { true, 10, "Enabled" }, { true, 10, "Disabled", true } }) do
        Env.saved.plugins_disabled = { autosuspend = case[4] }
        device.canStandby = function() return case[1] end
        Env.saved.auto_standby_timeout_seconds = case[2]
        require("batterylog/health").show(newStore(), "")
        has(touch("Live measurements"), case[3])
        Env.closeAll()
    end
    device.canStandby, Env.saved.auto_standby_timeout_seconds = original, timeout
    Env.saved.plugins_disabled = disabled
end)


test("history: compression preserves full CSV, cycle and page data through a restart", function()
    local store = manyDays(20)
    local function csv(dir)
        Analysis.export(store, dir, "Device", true)
        local contents = {}
        for _, name in ipairs({ "samples", "intervals", "processes" }) do
            contents[name] = readCsv(dir, name)
        end
        return contents
    end
    inFolder(function(dir)
        local first = Analysis.firstTime(store)
        local before = csv(dir)
        local totals = Analysis.totals(store, NOW - 16*DAY, NOW - DAY)
        local cycles = Analysis.cycles(store)
        local processes = Analysis.processes(store, NOW - 19*DAY, NOW - 17*DAY)
        local cut = NOW - 5*DAY
        assert(History.maintain(store, "compress", 0, cut) > 0)
        same(History.maintain(store, "compress", 0, cut), 0)
        store = Store.new(store.path, false)
        assert(Analysis.firstTime(store) >= cut)
        assert(csv(dir).samples ~= before.samples)
        local live = store
        store = History.withArchive(live)
        same(Analysis.firstTime(store), first)
        local after = csv(dir)
        for name, text in pairs(before) do assert(after[name] == text, name .. " changed") end
        near(Analysis.totals(store, NOW - 16*DAY, NOW - DAY).awake.drop, totals.awake.drop)
        near(Analysis.processes(store, NOW - 19*DAY, NOW - 17*DAY).awake[1].cpu_s, processes.awake[1].cpu_s)
        store:write(function(c) c:exec("DELETE FROM cycles") end)
        same(#Analysis.cycles(store), #cycles)
        store:close()
        store = live
        assert(History.maintain(store, "delete", 0, NOW - 12*DAY) > 0)
        assert(Analysis.firstTime(store) >= NOW - 12*DAY)
        same(#Analysis.timeline(store, NOW - 12*DAY, NOW - 10*DAY), 0)
        local full = History.withArchive(store)
        assert(#Analysis.timeline(full, NOW - 12*DAY, NOW - 10*DAY) > 0)
        assert(Analysis.firstTime(full) >= NOW - 12*DAY)
        full:close()
        assert(History.maintain(store, "delete", 0, NOW - DAY) > 0)
        same(#store:query("SELECT * FROM archive"), 0)
        assert(Analysis.firstTime(store) >= NOW - DAY)
    end)
end)

test("history: titles, exact cutoff, privacy, appending and clear", function()
    local store, at = history(NOW - 10*DAY)
    for i = 1, 240 do
        at(HOUR, "tick", { book = '雪, "test"\n:;-', batt = 100 - math.floor(i/4), cpu_s = i/7 })
    end
    local cutoff = NOW - 5*DAY
    same(History.maintain(store, "compress", 0, cutoff), 119)
    local function rows()
        local full = History.withArchive(store)
        local r = full:query("SELECT * FROM samples ORDER BY id")
        full:close()
        return r
    end
    same(rows()[1].book, '雪, "test"\n:;-')
    same(rows()[1].cpu_s, 1/7)
    store:removeTitles()
    for _, r in ipairs(rows()) do same(r.book, nil) end
    at(60, "tick", { batt = 39 })
    same(#Analysis.timeline(store, NOW - 10*DAY, NOW + 120), 121)
    same(History.maintain(store, "delete", 0, cutoff), 119)
    same(Analysis.firstTime(store), cutoff)
    History.maintain(store, "compress", 0, NOW - DAY)
    store:clear()
    same(Analysis.firstTime(store), nil)
    same(#store:query("SELECT * FROM archive"), 0)
end)

test("history: middle ranges split cycles and delete from both stores", function()
    local start = NOW - DAY
    local store, at = history(start)
    for i = 0, 11 do
        at(i == 0 and 0 or HOUR, "tick", { batt = 100 - i*5 })
        store.procs[#store.procs + 1] = { start_ts = start + i*HOUR - 30, end_ts = start + i*HOUR,
            name = "proc", mode = "awake", cpu_s = 1 }
    end
    same(#Analysis.cycles(store), 1)
    same(History.maintain(store, "compress", start + 3*HOUR, start + 7*HOUR), 8)
    same(#Analysis.cycles(store), 2)
    near(Analysis.totals(store, start, NOW).awake.drop, 30)
    inFolder(function(dir)
        local live = Analysis.export(store, dir, "device")
        same(live.samples, 8)
        same(live.processes, 8)
        same(live.intervals, 6)
        local full = History.withArchive(store)
        same(#Analysis.cycles(full), 1)
        same(Analysis.export(full, dir, "device").samples, 12)
        full:close()
        same(#Analysis.cycles(store), 2)
        same(History.maintain(store, "delete", start + 5*HOUR, start + 8*HOUR), 6)
        full = History.withArchive(store)
        local kept = Analysis.export(full, dir, "device")
        same(kept.samples, 9)
        same(kept.processes, 9)
        same(kept.intervals, 7)
        same(#Analysis.cycles(full), 2)
        near(Analysis.totals(full, start, NOW).awake.drop, 35)
        full:close()
    end)
end)

test("history: ordinary reads never decompress even when the whole log is archived", function()
    local store = manyDays(3)
    History.maintain(store, "compress", 0, NOW + DAY)
    store:write(function(c) c:exec("UPDATE archive SET payload=X'00'") end)
    same(Analysis.firstTime(store), nil)
    same(#Analysis.cycles(store), 0)
    same(#Analysis.timeline(store, NOW - 4*DAY, NOW), 0)
    inFolder(function(dir)
        local counts = Analysis.export(store, dir, "device")
        same(counts.samples + counts.intervals + counts.processes, 0)
    end)
    same(pcall(History.withArchive, store), false)
    store:clear()
    same(History.hasArchive(store), false)
end)

test("history: upgrading any older version keeps the records and rebuilds the rest", function()
    for version = 0, 3 do
        local store = manyDays(20)
        local function rows(name) return store:query("SELECT * FROM " .. name) end
        local before = { samples = rows("samples"), procs = rows("procs"), stretches = rows("stretches") }
        local cycles = Analysis.cycles(store)
        makeOld(store, version)
        store = Store.new(store.path, false)
        for name, old in pairs(before) do
            local now = rows(name)
            assert(#old > 0)
            same(#now, #old, name)
            for i, r in ipairs(old) do
                for key, value in pairs(r) do same(now[i][key], value, name .. "." .. key) end
            end
        end
        same(#Analysis.cycles(store), #cycles)
        same(History.hasArchive(store), false)
    end
end)

test("history: a failed block rolls back, and subsequent compression can resume", function()
    local store = manyDays(80)
    local before = store:query("SELECT count(*) AS n FROM samples")[1].n
    store:write(function(c)
        c:exec([[CREATE TRIGGER failpack AFTER INSERT ON archive WHEN NEW.id > 1
                 BEGIN SELECT RAISE(ABORT, 'no space'); END]])
    end)
    same(pcall(History.maintain, store, "compress", 0, NOW - DAY), false)
    same(#store:query("SELECT * FROM archive"), 0)
    same(store:query("SELECT count(*) AS n FROM samples")[1].n, before)
    store:write(function(c) c:exec("DROP TRIGGER failpack") end)
    assert(History.maintain(store, "compress", 0, NOW - DAY) > 2048)
    local full = History.withArchive(store)
    same(full:query("SELECT count(*) AS n FROM samples")[1].n, before)
    full:close()
    same(History.maintain(store, "compress", 0, NOW - DAY), 0)
end)

test("history: select by date even after a clock change", function()
    local store, at, row = history(NOW - 100*DAY)
    at(0, "start")
    at(99*DAY, "tick")
    row.ts = 0
    at(10, "start")
    at(20, "tick")
    same(History.maintain(store, "delete", 0, NOW - 30*DAY), 3)
    same(#store:query("SELECT * FROM samples"), 1)
end)

test("history: the first live gauge wobble and the interval across the cutoff survive", function()
    local store, at = history(NOW - 2*DAY)
    for i = 1, 18 do at(60, "tick", { batt = i == 11 and 89 or 90 }) end
    local cut = NOW - 2*DAY + 11*60
    local before = Analysis.timeline(store, cut - 30, cut + 120)
    same(History.maintain(store, "compress", 0, cut), 10)
    local full = History.withArchive(store)
    local after = Analysis.timeline(full, cut - 30, cut + 120)
    full:close()
    same(#before, #after)
    for i, r in ipairs(before) do
        same(after[i].state, r.state)
        same(after[i].drop_pct, r.drop_pct)
    end
end)

test("store: the file says which version its tables have", function()
    local store = newStore()
    same(store:query("PRAGMA user_version")[1].user_version, 6)
    makeOld(store, 0)
    store:write(function(conn) -- as 0.5 left it
        conn:exec("DROP TABLE cycles")
        conn:exec("CREATE TABLE cycles (first, last)")
        conn:exec("INSERT INTO cycles VALUES (1, 2)")
    end)
    local again = Store.new(store.path, false)
    same(#again:query("SELECT secs FROM cycles"), 0)
    same(again:query("PRAGMA user_version")[1].user_version, 6)
end)

test("store: upgrading version 1 keeps raw records and resets cached cycles", function()
    local store, at = history()
    at(0, "start")
    at(HOUR, "tick", { batt = 94 })
    store.procs[1] = { start_ts = NOW - HOUR, end_ts = NOW, mode = "awake", name = "reader", cpu_s = 1 }
    store:flush()
    makeOld(store, 1)
    store:write(function(conn)
        conn:exec("INSERT INTO cycles (first, last) VALUES (1, 1)")
    end)
    local again = Store.new(store.path, false)
    same(#again:query("SELECT complete FROM cycles"), 0)
    same(#again:query("SELECT id FROM samples"), 2)
    same(again:query("SELECT name FROM procs")[1].name, "reader")
    same(Analysis.cycles(again)[1].drop_sum, 6)
end)

test("export: three files, with every kind of value in its own column", function()
    local store, at = history(NOW)
    at(0, "start", { book = 'Say "hi", twice', charge_now = 0.5, wifi = 2 })
    at(60, "tick", { batt = 98 })
    table.insert(store.procs, { start_ts = NOW, end_ts = NOW + 60, mode = "awake", name = "a,b", cpu_s = 1.25 })
    inFolder(function(dir)
        local counts = Analysis.export(store, dir, "Reader, 2", true)
        same(counts.samples .. " " .. counts.intervals .. " " .. counts.processes, "2 1 1")
        local function read(name) return readCsv(dir, name) end
        same(read("processes"), 'device,start_ts,end_ts,mode,name,cpu_s\n"Reader, 2",'
            .. NOW .. "," .. NOW + 60 .. ',awake,"a,b",1.25\n')
        for _, name in ipairs({ "samples", "intervals" }) do
            local header, line = read(name):match("^(.-)\n(.-)\n")
            -- the commas in quotes aside, each value is below its name
            line = line:gsub('"Reader, 2"', "R"):gsub('"Say ""hi"", twice"', "TITLE")
            local names, values, row = {}, {}, {}
            for v in (header .. ","):gmatch("(.-),") do names[#names + 1] = v end
            for v in (line .. ","):gmatch("(.-),") do values[#values + 1] = v end
            same(#values, #names, name .. ": columns")
            for i, n in ipairs(names) do row[n] = values[i] end
            same(row.device, "R")
            same(row.book, "TITLE")
            same(row.wifi, "2")
            same(row.fl_max, "", "a reading there wasn't")
            if name == "samples" then same(row.charge_now, "0.5") else same(row.drop_pct, "2") end
        end
    end)
end)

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

test("store: failed clear retains buffered and persisted rows", function()
    local store, at = history()
    at(0, "start")
    store:flush()
    store:write(function(conn)
        conn:exec([[CREATE TRIGGER fail BEFORE DELETE ON samples BEGIN SELECT RAISE(ABORT, 'blocked'); END]])
    end)
    at(60, "tick")
    store.procs[1] = { name = "reader", cpu_s = 2 }
    same(pcall(store.clear, store), false)
    same(#store:query("SELECT id FROM samples"), 2)
    same(#store:query("SELECT name FROM procs"), 1)
end)

test("cycles: late gauge movement cannot change a recently completed cycle", function()
    local store, at = history()
    at(0, "start", { charge_now = 900, charge_full = 1000, batt = 90 })
    at(60, "tick", { batt = 89 })
    at(60, "charging", { batt = 80, charging = 1 })
    at(60, "unplugged", { batt = 90, charging = 0 })
    at(60, "tick")
    near(Analysis.cycles(store)[1].drop_sum, 10)
    at(60, "tick", { charge_now = 895 })
    near(Analysis.cycles(store)[1].drop_sum, 10)
    for _ = 1, 20 do at(60, "tick") end
    Analysis.cycles(store)
    near(store:query("SELECT drop_sum FROM cycles")[1].drop_sum, 10)
end)

test("cycles: complete needs both charging events and uninterrupted observations", function()
    for _, start in ipairs({ "unplugged", "start", "gap" }) do
        local store, at = history()
        at(0, start == "gap" and "unplugged" or start)
        at(60, start == "gap" and "start" or "tick", { batt = 80 })
        same(Analysis.cycles(store)[1].complete, false)
        at(60, "charging", { charging = 1 })
        at(60, "unplugged", { charging = 0, batt = 100 })
        for _ = 1, 20 do at(60, "tick") end
        for _ = 1, 2 do -- fresh, then cached
            same(Analysis.cycles(store)[1].complete, start == "unplugged", start)
        end
    end
end)

test("cycles: invalid durations count toward neither awake nor total time", function()
    local store, at = history()
    at(0, "start")
    at(60, "tick")
    at(367 * DAY, "tick", { batt = 80 })
    local c = Analysis.cycles(store)[1]
    same(c.secs, 60)
    same(c.awake, 60)
end)

test("processes: historical range extends beyond last snapshot", function()
    local store = newStore()
    store.procs[1] = { start_ts = 100, end_ts = 200, mode = "awake", name = "reader", cpu_s = 10 }
    local lists, secs = Analysis.processes(store, 150, 300)
    same(secs.awake, 50)
    near(lists.awake[1].cpu_s, 5)
end)

test("store: clear leaves nothing", function()
    local store, at = history()
    for _ = 1, 3 do
        at(HOUR, "charging", { charging = 1, batt = 100 })
        at(HOUR, "unplugged", { charging = 0 })
        at(DAY, "tick", { batt = 50 })
    end
    for _ = 1, 20 do at(60, "tick") end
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
    near(store:query("SELECT drop_pct FROM intervals")[1].drop_pct, 0.3)
    at(600, "tick", { batt = 50, charge_now = 596000 })
    local rows = store:query("SELECT drop_pct FROM intervals ORDER BY id")
    near(rows[1].drop_pct, 0)
    near(rows[2].drop_pct, 10)
end)

test("intervals: gauge and percentage moving a sample apart isn't counted twice", function()
    for _, gauge_first in ipairs({ true, false }) do
        local store, at = history()
        at(0, "start", { batt = 80, charge_now = 800000, charge_full = 1000000 })
        for i = 1, 10 do
            local gauge, level = { charge_now = 800000 - i * 10000 }, { batt = 80 - i }
            at(300, "tick", gauge_first and gauge or level)
            at(300, "tick", gauge_first and level or gauge)
        end
        near(store:query("SELECT SUM(drop_pct) AS d FROM intervals")[1].d, 10, "used")
    end
end)

test("intervals: a gauge that never moves, or only in leaps, is left alone", function()
    for _, leap in ipairs({ 0, 50000 }) do
        local store, at = history()
        at(0, "start", { batt = 80, charge_now = 800000, charge_full = 1000000 })
        for i = 1, 20 do at(300, "tick", { batt = 80 - i, charge_now = 800000 - math.floor(i / 5) * leap }) end
        near(store:query("SELECT SUM(drop_pct) AS d FROM intervals")[1].d, 20, "used")
    end
end)

test("intervals: with a gauge that is stuck, the first percent counts too", function()
    local store, at = history()
    at(0, "start", { batt = 80, charge_now = 500, charge_full = 1000 })
    for fall = 1, 4 do
        at(600, "tick", { batt = 80 - fall })
        near(store:query("SELECT SUM(drop_pct) d FROM intervals")[1].d, fall, "after " .. fall)
    end
end)

test("intervals: gauge leads or lags beyond the old window", function()
    for _, first in ipairs({ true, false }) do
        local store, at = history()
        at(0, "start", { batt = 80, charge_now = 800, charge_full = 1000 })
        for i = 1, 10 do
            local gauge, level = { charge_now = 800 - i * 10 }, { batt = 80 - i }
            at(60, "tick", first and gauge or level)
            for _ = 1, 25 do at(60, "tick") end
            at(60, "tick", first and level or gauge)
            for _ = 1, 25 do at(60, "tick") end
        end
        local r = store:query("SELECT SUM(drop_pct) d, MIN(used_gauge) g FROM intervals")[1]
        near(r.d, 10)
        same(r.g, 1)
    end
end)

test("intervals: bad readings before the period rule out the whole gauge stretch", function()
    for _, kind in ipairs({ "missing", "full", "stuck", "absent" }) do
        local store, at, row = history()
        if kind ~= "absent" then row.charge_now, row.charge_full = 1000, 1000 end
        at(0, "start")
        if kind == "missing" then row.charge_now = nil end
        if kind == "full" then row.charge_full = 999 end
        at(60, "tick", { batt = 99 })
        store:flush()
        if kind == "missing" or kind == "full" then row.charge_now, row.charge_full = 970, 1000 end
        at(60, "tick", { batt = 97 })
        local since = row.ts
        if row.charge_now == 970 then row.charge_now = 967 end
        at(60, "tick", { batt = 96 })
        for _, start in ipairs({ 0, since }) do
            local r = store:query("SELECT MAX(used_gauge) g, SUM(drop_pct) d FROM intervals WHERE start_ts >= " .. start)[1]
            same(r.g, 0, kind)
            near(r.d, start == 0 and 4 or 1, kind)
        end
    end
end)

-- 9 hours of use with a gauge, then the cable goes in and upsets it.
local function upsetByPlug()
    local store, at, _, path = history()
    at(0, "start", { batt = 90, charge_now = 900000, charge_full = 1000000 })
    for i = 1, 9 do at(HOUR, "tick", { batt = 90 - i, charge_now = 900000 - i * 10000 }) end
    at(60, "charging", { charging = 1, charge_now = 860000, charge_full = 1090000 })
    store:flush()
    return store, path
end

test("intervals: a gauge upset by the cable keeps the discharge before it", function()
    local store = upsetByPlug()
    local r = store:query("SELECT SUM(used_gauge) g, SUM(drop_pct) d FROM intervals WHERE charging = 0")[1]
    same(r.g, 9)
    near(r.d, 9)
end)

test("store: version 5 gets its stretches again", function()
    local store, path = upsetByPlug()
    store:write(function(conn)
        conn:exec("UPDATE stretches SET valid = 0, used_gauge = 0")
        conn:exec("PRAGMA user_version = 5")
    end)
    local again = Store.new(path, false)
    same(again:query("SELECT SUM(used_gauge) g FROM intervals")[1].g, 9)
    same(again:query("PRAGMA user_version")[1].user_version, 6)
end)

test("cycles: complete when the kernel says it is unplugged a moment after the event", function()
    for _, late in ipairs({ 4, 60 }) do
        local store, at = history()
        at(0, "charging", { charging = 1, batt = 90 })
        at(HOUR, "unplugged")
        at(late, "settled", { charging = 0 })
        at(10 * HOUR, "charging", { charging = 1, batt = 60 })
        same(Analysis.cycles(store)[1].complete, late == 4)
    end
end)

test("store: version 2 rebuilds stretches and cycles, then resumes after a failed write", function()
    local store, at, _, path = history()
    at(0, "start", { charge_now = 1000, charge_full = 1000 })
    at(60, "tick", { batt = 90 })
    at(60, "charging", { charging = 1 })
    at(60, "unplugged", { charging = 0, batt = 100 })
    at(60, "tick", { charge_now = 997 })
    store:flush()
    makeOld(store, 2)
    store:write(function(conn)
        conn:exec("INSERT INTO cycles (first, last, drop_sum) VALUES (1, 2, 20)")
    end)
    local again = Store.new(path, false)
    near(Analysis.cycles(again)[1].drop_sum, 10)
    near(again:query("SELECT drop_sum FROM cycles")[1].drop_sum, 10)
    near(again:query("SELECT drop_pct FROM intervals WHERE id = 4")[1].drop_pct, 0.3)
    again:write(function(conn)
        conn:exec("CREATE TRIGGER fail BEFORE INSERT ON stretches BEGIN SELECT RAISE(ABORT, 'fail'); END")
    end)
    at(60, "tick", { batt = 96 })
    same(pcall(store.flush, store), false)
    same(#again:query("SELECT id FROM samples"), 5)
    again:write(function(conn) conn:exec("DROP TRIGGER fail") end)
    store:flush()
    same(again:query("SELECT MAX(used_gauge) g FROM intervals")[1].g, 0)
    at(60, "tick", { charge_now = 960 })
    store:flush()
    near(again:query("SELECT drop_pct FROM intervals WHERE id = 4")[1].drop_pct, 0.3)
    again:clear()
    same(#again:query("SELECT * FROM stretches"), 0)
end)

------------------------------------------------------------ the numbers

test("how sure: an hour in one stretch is known to 0.82% an hour", function()
    near(Analysis.judge{ secs = HOUR, drop = 5, runs = 1 }.err, 0.82)
    near(Analysis.judge{ secs = 2 * HOUR, drop = 5, runs = 4 }.err, 0.82)
end)

-- Stretches of 20 minutes, one per rate (%/h), with 46 minutes in the library between.
local function stretchesOf(rates, gauge, fields, pause)
    local store, at = history()
    local charge = 1e6
    local function go(secs, reason, more)
        more.batt, more.charge_now, more.charge_full = math.ceil(charge / 1e4), gauge and charge or nil, gauge and 1e6 or nil
        at(secs, reason, more)
    end
    go(0, "start", { context = "library" })
    for _, rate in ipairs(rates) do
        go(60, "screen", { context = "reader", wifi = fields and fields(rate) or 0 })
        for _ = 1, 10 do
            charge = charge - rate * 1e4 / 30
            go(120, "tick", {})
        end
        go(0, "screen", { context = "library" })
        go(pause or 45 * 60, "screen", {})
    end
    return store
end

test("how sure: a gauge is finer than whole percents, and both are measured the same", function()
    local function reading(gauge)
        return Analysis.total(stretchesOf({ 3, 3, 3, 3, 3, 3 }, gauge), { filters = Analysis.reading() })
    end
    local gauge, whole = reading(true), reading(false)
    near(gauge.rate, 3)
    near(gauge.err, whole.err / 5)
    same(gauge.solid, true)
    same(whole.solid, false)
    near(whole.diff_err, whole.err, "without a gauge, nothing changes")
end)

test("how sure: comparing goes by how much the sessions differ", function()
    local function reading(rates, pause)
        return Analysis.total(stretchesOf(rates, true, nil, pause), { filters = Analysis.reading() })
    end
    local alike, varied, wild = reading{ 3, 3, 3, 3, 3, 3 }, reading{ 2.6, 3.4, 2.6, 3.4, 2.6, 3.4 }, reading{ 0, 9, 0, 9, 0, 9 }
    near(alike.diff_err, alike.err)
    assert(varied.diff_err > 2 * varied.err, varied.diff_err)
    same(wild.solid, true, "the average itself is well known")
    same(wild.comparable, false)
    near(reading({ 3, 3, 3 }).diff_err, 0.82 * math.sqrt(3), "too few sessions")
    near(reading({ 3, 3, 3, 3, 3, 3 }, 60).diff_err, 0.82 * math.sqrt(6) / 2, "one session in six pieces is one")
end)

test("how sure: one long session with a few looks isn't five sessions", function()
    local store, at, row = history()
    at(0, "start", { context = "library", charge_now = 900000, charge_full = 1000000 })
    for _, minutes in ipairs({ 240, 1, 1, 1, 1 }) do
        at(HOUR, "screen", { context = "reader" })
        at(minutes * 60, "screen", { context = "library", charge_now = row.charge_now - minutes * 500 })
    end
    local g = Analysis.total(store, { filters = Analysis.reading() })
    near(g.margin, Analysis.error(g.runs))
end)

test("causes: a gauge shows what Wi-Fi costs in the hours that whole percents need more of", function()
    local rates = { 2, 5, 2, 5, 2, 5, 2, 5, 2, 5, 2, 5, 2, 5 }
    local function wifi(gauge)
        return Analysis.extra(stretchesOf(rates, gauge, function(rate) return rate == 5 and 2 or 0 end), 0).wifi
    end
    local gauge, whole = wifi(true), wifi(false)
    near(gauge.extra, 3)
    same(gauge.matters, true)
    same(whole.enough, false)
end)

test("sleeps: weeks in a drawer count, asleep or switched off", function()
    for _, mode in ipairs({ "sleep", "closed" }) do
        local store, at = history(NOW - 27 * DAY)
        at(0, "start", { batt = 90 })
        at(HOUR, mode == "sleep" and "suspend" or "exit", { mode = mode, batt = 88 })
        at(25 * DAY, mode == "sleep" and "resume" or "start", { mode = "awake", batt = 50 })
        at(HOUR, "tick", { batt = 48 })
        near(Analysis.used(Analysis.totals(store, NOW - 30 * DAY)), 42, "used")
        if mode == "sleep" then same(#Analysis.sleeps(store, NOW - 60 * DAY), 1) end
    end
end)

test("cycles: a clock put right on the way doesn't make one of 50 years", function()
    local store, at, row = history(3600)
    at(0, "start", { charging = 1, batt = 60 })
    at(600, "unplugged", { charging = 0, batt = 70 })
    at(1200, "tick")
    row.ts = NOW - 3 * DAY
    for i = 1, 3 do
        at(4 * HOUR, "suspend", { mode = "sleep", batt = 70 - i * 9 })
        at(19 * HOUR, "resume", { mode = "awake" })
    end
    local days = 69 / 24 + 1200 / DAY
    for _, plugged in ipairs({ false, true }) do
        if plugged then -- it is over, and kept
            at(60, "charging", { charging = 1 })
            at(HOUR, "unplugged", { charging = 0, batt = 100 })
            at(HOUR, "tick", { batt = 90 })
        end
        for _ = 1, 2 do -- worked out, and then read back
            local list = Analysis.cycles(store)
            local c = list[#list]
            near((c.end_ts - c.start_ts) / DAY, days, "days", 0.01)
            near(c.full_days, days * 100 / 27, "days from a full charge", 0.05)
        end
    end
end)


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

test("sleeps: a glance costs what the gauge says, not a whole percent", function()
    local store, at = history()
    at(0, "suspend", { mode = "sleep", batt = 90, charge_now = 900000, charge_full = 1000000 })
    at(3 * HOUR, "resume", { mode = "awake", charge_now = 896000 })
    at(60, "suspend", { mode = "sleep", batt = 89, charge_now = 895000 })
    at(3 * HOUR, "resume", { mode = "awake", charge_now = 891000 })
    at(60, "suspend", { mode = "sleep", charge_now = 889000 }) -- the level stays, though the gauge moved
    at(3 * HOUR, "resume", { mode = "awake", charge_now = 885000 })
    local sleeps = Analysis.sleeps(store, 0)
    same(#sleeps, 1)
    near(sleeps[1].drop, 1.5)
end)

test("sleeps: a glance at a Kobo with a late gauge counts once", function()
    local store, at = history()
    store.delayed_gauge = true
    at(0, "suspend", { mode = "sleep", batt = 90, charge_now = 900000, charge_full = 1000000, suspend_s = 0 })
    at(3 * HOUR, "resume", { mode = "awake", suspend_s = 3 * HOUR })
    at(3, "screen", { charge_now = 895000, suspend_s = 0 })
    at(60, "suspend", { mode = "sleep", charge_now = 894000 })
    at(3 * HOUR, "resume", { mode = "awake", charge_now = 893000 })
    local sleeps = Analysis.sleeps(store, 0)
    same(#sleeps, 1)
    near(sleeps[1].drop, 0.7)
end)

-- Nights of 8 hours; suspended[i] is how many hours of night i it was, or nil.
local function nights(suspended, lost)
    local store, at, row = history(NOW - (#lost + 1) * DAY)
    at(0, "start")
    for i, drop in ipairs(lost) do
        at(HOUR, "suspend", { mode = "sleep", suspend_s = 0 })
        row.suspend_s = suspended[i] and suspended[i] * HOUR
        at(8 * HOUR, "resume", { mode = "awake", batt = row.batt - drop })
        at(15 * HOUR, "tick", { suspend_s = 0 })
    end
    return store
end

test("sleeps: one that didn't suspend is named, with that as the likely cause", function()
    local store = nights({ 7.9, 7.9, 7.9, 7.9, 7.9, 2 }, { 1, 1, 1, 1, 1, 12 })
    local sleeps = Analysis.sleeps(store, 0)
    same(sleeps[1].kept_awake, nil)
    near(sleeps[6].kept_awake, 6 * HOUR)
    same(select(2, Analysis.sleepProcesses(store, sleeps[6])), "awake")
    open(store)
    has(Env.paint(), "It didn't suspend properly")
    Dashboard:sleepPage(sleeps[6])
    has(Env.paint(), "Something kept it from suspending")
    has(Env.paint(), "25% of the time")
    Env.closeAll()
    Dashboard:sleepPage(sleeps[1])
    has(Env.paint(), "99% of the time")
    Env.closeAll()
end)

test("sleeps: being awake is no cause if it is like that every night, or wasn't measured yet", function()
    local every = Analysis.sleeps(nights({ 6, 6, 6, 6, 6, 6 }, { 1, 1, 1, 1, 1, 12 }), 0)
    near(every[6].kept_awake, 2 * HOUR)
    same(every[6].kept_longer, nil)
    local later = Analysis.sleeps(nights({ 0, 0, 7.9, 7.9, 7.9, 7.9 }, { 1, 1, 1, 1, 1, 1 }), 0)
    same(later[1].suspended, nil)
    near(later[3].suspended, 7.9 * HOUR)
    -- the first sleep of the period keeps its mark
    near(Analysis.sleeps(nights({ 0.1, 7.9 }, { 5, 1 }), 0)[1].kept_awake, 7.9 * HOUR)
end)

test("sleeps: nothing is said of suspending where KOReader can't measure it", function()
    for _, hours in ipairs({ { 0, 0, 0, 0, 0, 0 }, {} }) do
        local sleeps = Analysis.sleeps(nights(hours, { 1, 1, 1, 1, 1, 12 }), 0)
        same(sleeps[6].unusual, true)
        same(sleeps[6].kept_awake, nil)
        same(sleeps[6].suspended, nil)
    end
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

test("pages: large text reflows open pages and persists across visits", function()
    local prefs, store = {}, manyDays(30)
    open(store, prefs)
    local _, main = Env.paint()
    local row = main.def.blocks[2].height()
    Data.settings(Dashboard)
    touch("Large text")
    same(prefs.large_text, true)
    Env.stack[#Env.stack]:onClose()
    Env.paint()
    assert(main.def.blocks[2].height() > row)
    Env.closeAll()
    open(store, prefs)
    local _, reopened = Env.paint()
    assert(reopened.def.blocks[2].height() > row)
    for _, p in ipairs(allPages(store, prefs)) do
        p[2]()
        assert(#Env.paint() > 0, p[1])
    end
    open(store, prefs)
    Data.settings(Dashboard)
    touch("Large text")
    same(prefs.large_text, false)
    Env.closeAll()
end)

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
    local Pages = require("batterylog/page")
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

test("pages: unusual sleep summary filters the list and opens CPU evidence", function()
    open(badNight())
    Dashboard:goTo("sleeps")
    local text, page = Env.paint()
    has(text, "Unusual")
    page.def.blocks[1].tap(page, page.dimen.w - 50, 10, page.dimen.w)
    has(Env.paint(), "Unusual sleeps")
    same(#page.def.blocks, 4)
    page.def.blocks[4].tap(page)
    local detail, sleep = Env.paint()
    has(detail, "Wi-Fi service")
    has(detail, "wpa_supplicant")
    sleep:onGoBack()
    page.def.blocks[2].tap(page, 50, 10, page.dimen.w)
    same(#page.def.blocks, 11)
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

test("diagnostics: clipped gauge and percentage time leave unknown gaps", function()
    local store, at = history(NOW - 4 * HOUR)
    at(0, "start", { charge_now = 1000, charge_full = 1000 })
    at(HOUR, "tick", { charge_now = 990, batt = 99 })
    at(HOUR, "tick", { charge_now = 0, batt = 98 })
    at(HOUR, "start")
    local c = Analysis.coverage(store, NOW - 3.5 * HOUR, NOW)
    same(c.gauge, 0)
    same(c.percent, 1.5 * HOUR)
    same(c.known, 1.5 * HOUR)
    same(c.before + c.gaps, 2 * HOUR)
end)

test("health: monthly medians ignore missing values and leave gaps", function()
    local start = Text.monthStart(NOW, -5)
    local store, at = history(start - 60)
    at(0, "tick", { charge_full = 2000000 })
    at(60, "tick", { charge_full = 1500000 })
    at(60, "tick", { charge_full = 1600000 })
    at(60, "tick", { charge_full = 0 })
    at(Text.monthStart(NOW, -3) - start - 120, "tick", { charge_full = 1490000 })
    at(60, "tick")
    local health = require("batterylog/health")
    local points = health.months(store, NOW)
    same(points[1].mah, 1550)
    same(points[2].mah, nil)
    same(points[3].mah, 1490)
    same(points[6].mah, nil)
    health.show(store)
    has(Env.paint(), "Cycles counted by the chip")
    assert(not Env.paint():find("like new"), "nothing is known of this battery")
    has(Env.paint(), "\n0\n400\n800\n1200\n1600\n")
    has(touch(os.date("%b", start)), Text.month(start))
    has(touch("How is capacity estimated?"), "Design capacity")
    Env.closeAll()
end)

test("health: monthly capacity from a gauge that counts in mAh", function()
    local store, at = history(NOW - 120)
    at(0, "start", { charge_full = 1016 })
    at(60, "tick", { charge_full = 1004 })
    at(60, "tick", { charge_full = 1016 })
    same(require("batterylog/health").months(store, NOW)[6].mah, 1010)
end)

test("health: wide axis labels stay inside the margin, and a tap still finds its month", function()
    local Draw = require("batterylog/draw")
    local picked
    local points = {}
    for i = 1, 6 do points[i] = { rate = 100, label = "M" .. i } end
    local graph = require("batterylog/page").Block.trend(points, { step = 25, format = "%.0f percent",
        on_tap = function(i) picked = i end })
    local bb = setmetatable({}, { __index = function() return function() end end })
    Env.drawn = {}
    graph.paint(bb, 0, 0, 1264, 600)
    local labels = 0
    for _, d in ipairs(Env.drawn) do
        if d.text:find("percent") then
            labels = labels + 1
            assert(d.x - Draw.caption(nil, 0, 0, d.text) >= Draw.px(require("batterylog/cells").PAD), d.text)
        end
        local month = tonumber(d.text:match("^M(%d)$"))
        if month then
            graph.tap(nil, d.x, 0, 1264)
            same(picked, month)
        end
    end
    assert(labels > 5)
end)

test("diagnostics: first use keeps the trend axes and explains missing measurements", function()
    local store = newStore()
    local diagnostics = require("batterylog/diagnostics")
    diagnostics.trend(store)
    local text = Env.paint()
    has(text, "No data yet")
    same(Env.stack[#Env.stack].def.back, nil)
    has(text, "0%")
    has(text, "5%")
    has(text, Text.shortDate(NOW))
    has(text, Text.shortDate(NOW - 150 * DAY))
    diagnostics.measurements(store, { now = NOW }, 30)
    text = Env.paint()
    has(text, "Waiting for the first readings")
    has(text, "Before recording began")
    has(text, "30 days")
    same(text:find("Gaps after recording began", 1, true), nil)
    Env.closeAll()
end)

test("diagnostics: trend shows measured rates and the latest observed hours", function()
    local store = manyDays(180)
    require("batterylog/diagnostics").trend(store)
    local text = Env.paint()
    has(text, "Reading time")
    same(text:find("No data yet", 1, true), nil)
    for i = 0, 5 do
        local finish = NOW - i * 30 * DAY
        local g = Analysis.total(store, { since = finish - 30 * DAY, till = finish, filters = Analysis.reading() })
        has(text, string.format("%.2f", g.rate))
    end
    Env.closeAll()
end)

test("diagnostics: trend can page to the older six periods and back", function()
    local page = require("batterylog/diagnostics").trend(manyDays(300))
    same(page.def.forward, nil)
    page.def.back(page)
    has(Env.paint(), Text.shortDate(NOW - 330 * DAY))
    same(page.def.back, nil)
    page.def.forward(page)
    has(Env.paint(), "Latest 30 days")
    Env.closeAll()
end)

test("diagnostics: distinguish gaps from time before recording and show drain sources", function()
    local store, at = history(NOW - 10 * DAY)
    at(0, "start", { charge_now = 1000, charge_full = 1000 })
    for i = 1, 10 do
        at(DAY, i == 5 and "start" or "tick", { batt = 100 - i, charge_now = i < 8 and 1000 - i * 10 or 0 })
    end
    local c = Analysis.coverage(store, NOW - 30 * DAY, NOW)
    same(c.before, 20 * DAY)
    same(c.gaps, DAY)
    same(c.known, 9 * DAY)
    require("batterylog/diagnostics").measurements(store, { now = NOW, reading_days = 14 }, 30)
    local text = Env.paint()
    has(text, "Gaps after recording began")
    has(text, "Before recording began")
    has(text, "0% fuel gauge")
    has(text, "100% percentage")
    Env.closeAll()
end)

test("diagnostics: shortcuts preserve selected range and filters", function()
    local prefs = { level_days = 30, cause = "brightness", all_use = true }
    open(manyDays(30), prefs)
    local _, page = Env.paint()
    page.def.blocks[5].tap(page)
    same(prefs.level_days, 30)
    Dashboard:goTo("overview")
    page.def.menu()
    local buttons = Env.dialog.buttons
    buttons[4][1].callback()
    has(Env.paint(), "What Wi-Fi adds")
    same(prefs.cause, "brightness")
    same(prefs.all_use, true)
    Dashboard:goTo("overview")
    page.def.menu()
    Env.dialog.buttons[2][1].callback()
    has(Env.paint(), "Measurements")
    Env.closeAll()
end)

test("pages: Reading on the first page opens Causes about reading", function()
    local prefs = { all_use = true }
    open(manyDays(30), prefs)
    local _text, page = Env.paint()
    page.def.blocks[4].tap(page, 10, 10, page.dimen.w)
    has(Env.paint(), "while reading, last 30 days")
    same(prefs.all_use, true)
    Dashboard:goTo("causes")
    has(Env.paint(), "all use, last 30 days")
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

test("advanced: Explore's menu groups by the screen in use, and starts over", function()
    local prefs = {}
    open(manyDays(30), prefs)
    Dashboard:goTo("advanced")
    touch("Explore")
    local _text, page = Env.paint()
    for _, case in ipairs({ { 2, "Screen in use", "awake" }, { 3, "Power state" } }) do
        page.def.menu()
        Env.dialog.buttons[case[1]][1].callback()
        same(page.def.title, case[2])
        same(prefs.explore.filters.mode, case[3])
    end
    Env.closeAll()
end)

test("pages: Causes leads to light and Wi-Fi together, for the same time and use", function()
    local prefs = { cost_days = 7 }
    open(manyDays(30), prefs)
    Dashboard:goTo("causes")
    has(touch("Light and Wi-Fi together"), "Light × Wi-Fi")
    has(Env.paint(), Dashboard.periodLabel(7, true))
    same(prefs.explore, nil)
    Env.closeAll()
end)

test("advanced: export starts private each time", function()
    open(manyDays(7))
    Dashboard:goTo("advanced")
    local _text, page = Env.paint()
    page:onNextPage() -- on a small screen
    has(touch("Save CSV files"), "Save without titles")
    _text, page = Env.paint()
    page.def.blocks[2].tap(page)
    has(Env.paint(), "Save with titles")
    page.def.blocks[#page.def.blocks].tap(page, 75, 10, Env.w)
    Advanced:export()
    has(Env.paint(), "Save without titles")
    Env.closeAll()
end)

test("advanced: enable process tracking and identify known processes", function()
    local prefs = { processes = false }
    open(manyDays(7), prefs)
    Dashboard.setProcesses = function(on) prefs.processes = on end
    Dashboard:goTo("advanced")
    Advanced:processes()
    local text, page = Env.paint()
    has(text, "Enable process recording")
    page.def.blocks[5].tap(page)
    same(prefs.processes, true)
    assert(not Env.paint():find("Enable process recording", 1, true))
    same(Text.processName("reader.lua"), "KOReader")
    same(Text.processName("unknown"), nil)
    Dashboard.setProcesses = nil
    Env.closeAll()
end)

test("pages: with recording off, Level doesn't call the last reading the present one", function()
    local store, at = history(NOW - 30 * HOUR)
    at(0, "start", { batt = 95, charging = 1 })
    at(HOUR, "unplugged", { batt = 90, charging = 0 })
    at(9 * HOUR, "off", { batt = 80, mode = "off" })
    local state = open(store, { level_days = 1 })
    state.enabled = false
    Dashboard:goTo("level")
    assert(not Env.paint():find("Now:"), Env.paint())
    has(Env.paint(), "80%")
    local text = touch("Charge")
    has(text, "Recorded for")
    assert(not text:find("since you unplugged"), text)
    Env.closeAll()
end)

test("pages: dates of another year show it, and one day isn't a range", function()
    local old = os.time{ year = 2020, month = 3, day = 5, hour = 12 }
    same(Text.dayInline(old), "Thu 5 Mar")
    same(Text.dayInline(NOW - DAY), "yesterday")
    same(Text.dates(old, old + DAY), "Thu 5 Mar – 6 Mar 2020")
    assert(not Text.dates(NOW - DAY, NOW):find("%d%d%d%d"))
    local store, at = history(NOW - 2 * HOUR)
    at(0, "start")
    at(HOUR, "tick", { batt = 95 })
    open(store)
    Dashboard:goTo("days")
    assert(not Env.paint():find(Text.shortDate(NOW) .. " – ", 1, true), Env.paint())
    Env.closeAll()
end)

test("pages: a failed export says why, without a source file", function()
    open(manyDays(1))
    Advanced:export()
    touch("Save without titles")
    local text = Env.dialog.text
    has(text, "Could not save")
    assert(not text:find("analysis.lua", 1, true), text)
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

test("pages: Charge cycles opens the selected stretch and keeps the Level preference", function()
    local store, prefs = manyDays(60), { level_days = 7 }
    open(store, prefs)
    Dashboard:goTo("advanced")
    Advanced:cycles()
    local text, list = Env.paint()
    has(text, "Full estimate")
    local second = Analysis.cycles(store)[2]
    list.def.blocks[2].tap(list)
    local chart, page = Env.paint()
    has(chart, Text.date(second.start_ts) .. " – " .. Text.date(second.end_ts))
    page:onGoBack()
    same(select(2, Env.paint()), list)
    same(prefs.level_days, 7)
    Env.closeAll()
end)

test("pages: yearly Level includes charge counts but monthly Level does not", function()
    open(manyDays(60))
    Dashboard:levelPage(365)
    has(Env.paint(), "Charges per 30 days")
    Dashboard:levelPage(30)
    assert(not Env.paint():find("Charges per 30 days"))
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
        if i > 1 then has(text, Text.dates(c.start_ts, c.end_ts)) end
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
    local Block = require("batterylog/page").Block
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
        conn:exec("INSERT INTO cycles VALUES (1, 5, 0, 1, 1, 100, 10, 1, 90, 1, 0)")
        conn:exec("DROP VIEW intervals")
        conn:exec("CREATE VIEW intervals AS SELECT 1 AS id")
    end)
    same(#Store.new(path, false):query("SELECT * FROM cycles"), 0)
end)

test("Days: swipe between weeks and omit days before recording began", function()
    open(manyDays(9))
    Dashboard:goTo("days")
    local text, page = Env.paint()
    assert(text:find("* Today so far", 1, true))
    assert(text:find("Swipe for weeks", 1, true))
    page:onSwipe(nil, { direction = "east" })
    local older = Env.paint()
    assert(not older:find("Today so far", 1, true))
    assert(not page.def.back and page.def.forward)
    local before = os.date("%a", Text.dayStart(NOW, -10))
    assert(not older:find("\n" .. before .. "\n", 1, true))
    page:onSwipe(nil, { direction = "west" })
    same(Env.paint(), text, "returned to newest week")
    Env.closeAll()
end)

test("Days: chart selects the matching row and opens its detail page", function()
    open(manyDays(4))
    Dashboard:dayPage(Text.dayStart(NOW, -1))
    local _, page = Env.paint()
    local chart = page.def.blocks[3]
    chart.tap(page, Env.w * 0.95, 1, Env.w)
    Env.paint()
    local found = false
    for _, placement in ipairs(page.pages[page.page_no]) do
        if placement.block.selected then found = true end
    end
    assert(found and page.page_no == #page.pages, "late interval was not shown")
    page.def.back(page)
    for _, block in ipairs(page.def.blocks) do assert(not block.selected) end
    Env.closeAll()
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
    makeOld(store, 0)
    store:write(function(conn)
        conn:exec("DROP TABLE cycles")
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

test("weak spot: a tap that needs the database while it can't be read says so, and changes nothing", function()
    local store = manyDays(20)
    open(store)
    local text, page = Env.paint()
    local warned = 0
    logger.warn = function() warned = warned + 1 end
    Env.locked = true
    local tab = 2.5 * Env.w / 6 -- Days
    page:onTapPage(nil, { pos = { x = tab, y = Env.h - 20 } })
    same(warned, 1, "lines in the log")
    has(Env.dialog.text, "database is locked")
    Env.dialog = nil
    same(Env.paint(), text, "the page")
    page:onSwipe(nil, { direction = "east" })
    Env.w, Env.h = Env.h, Env.w -- turned: laid out from what it had
    Env.paint()
    Env.w, Env.h = Env.h, Env.w
    Env.paint()
    Env.locked = nil
    page:onTapPage(nil, { pos = { x = tab, y = Env.h - 20 } })
    has(Env.paint(), "Day by day")
    Env.closeAll()
end)

test("pages: time outside KOReader is named, and has a caption that fits", function()
    local store, at = history(NOW - 12 * HOUR)
    at(0, "start")
    at(4 * HOUR, "exit", { mode = "closed", batt = 90 })
    at(4 * HOUR, "start", { mode = "awake", batt = 88 })
    at(4 * HOUR, "tick", { batt = 80 })
    Env.w = 750
    open(store)
    has(Env.paint(), "Outside")
    Dashboard:goTo("level")
    local text, page = Env.paint()
    has(text, "Outside KOReader") -- the legend
    has(text, "\nOutside\n") -- the figures
    local found
    for try = 200, 700, 20 do
        page:onTapPage(nil, { pos = { x = try, y = 500 } })
        if Env.paint():find("outside", 1, true) then found = true break end
    end
    same(found, true, "found by a tap")
    has(Env.paint(), "outside KOReader")
    Env.closeAll()
end)

test("pages: a day that isn't over doesn't lower what is used a day", function()
    Env.now = Text.dayStart(NOW) + HOUR
    local store, at = history(Env.now - 20 * DAY)
    at(0, "start", { batt = 10000 })
    for i = 1, 20 * 24 do at(HOUR, "tick", { batt = 10000 - i }) end -- 24% a day
    open(store)
    Dashboard:goTo("days")
    local text = Env.paint()
    has(text, "Used a day\n24\n%\nfull days only")
    -- and by week, also the one that recording began in
    assert(not text:match("Used a day, by week.*\n2[0-3]%%"), text)
    -- the first day alone says nothing yet
    store, at = history(Env.now - 1800)
    at(0, "start")
    at(1800, "tick", { batt = 95 })
    open(store)
    Dashboard:goTo("days")
    has(Env.paint(), "no full day yet")
    Env.closeAll()
end)

test("pages: Overview explains visible gaps and omits absent states", function()
    local store, at = history(NOW - DAY)
    at(0, "start")
    at(HOUR, "tick", { batt = 97 })
    at(HOUR, "start")
    at(HOUR, "tick", { batt = 94 })
    open(store)
    local text = Env.paint()
    has(text, "In use")
    has(text, "Blank: not known")
    assert(not text:find("Charging") and not text:find("Outside"))
    Env.closeAll()
end)

test("pages: the forecast shows its own window only with an estimate", function()
    local store, at = history(NOW - 20 * DAY)
    open(store)
    assert(not Env.paint():find("day avg"))
    at(0, "start")
    at(5 * HOUR, "tick", { batt = 85 })
    open(store, { rate_days = 7 })
    has(Env.paint(), "60-day avg")
    open(manyDays(30), { rate_days = 7 })
    has(Env.paint(), "14-day avg")
    Env.closeAll()
end)

test("pages: Reading left is the level divided by what reading uses", function()
    local store, at = history(NOW - 40 * HOUR)
    at(0, "start", { batt = 100 })
    for i = 1, 40 do at(HOUR, "tick", { batt = 100 - 2 * i }) end
    open(store, {}, 20)
    has(Env.paint(), "Reading left\n≈\n10\nhours")
    Env.closeAll()
end)

test("pages: Compare says which way it went", function()
    for _, case in ipairs({ { 2, 6, "Uses more than before" }, { 6, 2, "Uses less than before" }, { 3, 3, "No clear change" } }) do
        local store, at = history(NOW - 14 * DAY)
        local level = 100000
        at(0, "start", { batt = level })
        for i = 1, 14 * 24 do
            level = level - (i <= 7 * 24 and case[1] or case[2])
            at(HOUR, "tick", { batt = level })
        end
        open(store)
        Advanced:show(Dashboard)
        Advanced:compare()
        local text = Env.paint()
        -- The band paints the right-hand verdict before the left-hand label.
        has(text, case[3] .. "\nReading")
        has(text, "Change")
        has(text, "±")
        has(text, Text.shortDate(NOW - 14 * DAY))
        Env.closeAll()
    end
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

------------------------------------------------------------ main.lua: events and menu

-- The plugin as KOReader starts it, on a folder of its own.
local function plugin(fn)
    Env.saved.batterylog = nil
    inFolder(function(dir)
        Env.dir = dir
        local Plugin = dofile(HERE .. "../main.lua")
        local menu = {}
        local p = Plugin:new{ ui = { menu = { registerToMainMenu = function() end } } }
        p:addToMainMenu(menu)
        local items = {}
        for _, item in ipairs(menu.batterylog.sub_item_table) do items[item.text or "Keep recording"] = item end
        fn(p, items, Env.dir .. "/batterylog.sqlite3", Plugin)
        Env.closeAll()
    end)
end

-- The cells of the calendar on top that are black or shaded, as "8* 9 10*".
local function marked(page)
    local list = {}
    local function visit(c)
        if c.chosen or c.shaded then list[#list + 1] = c.text .. (c.chosen and "*" or "") end
    end
    local at = 1
    while true do
        local name, value = debug.getupvalue(page.def.blocks[3].paint, at)
        if not name then error("no calendar") end
        if name == "rows" then
            for _, row in ipairs(value) do for _, c in ipairs(row) do visit(c) end end
            return table.concat(list, " ")
        end
        at = at + 1
    end
end

-- A log with a reading at noon on each day from a date to today, 20 May 2026.
local function daily(year, month, day)
    local ts = os.time{ year = year, month = month, day = day, hour = 12 }
    local store, at = history(ts)
    at(0, "start")
    while ts + DAY <= Env.now do
        at(DAY, "tick")
        ts = ts + DAY
    end
    store:flush()
    return store
end
local function onDay(fn)
    local now = Env.now
    Env.now = os.time{ year = 2026, month = 5, day = 20, hour = 15 }
    local ok, err = pcall(fn)
    Env.closeAll()
    Env.now = now
    if not ok then error(err, 0) end
end
local function chooser(store, action)
    open(store)
    Data.records(Dashboard)
    touch(action)
    return select(2, Env.paint())
end

test("calendar: a range within a month, in either order, and a single day", function()
    onDay(function()
        local page = chooser(daily(2025, 11, 10), "Compress records")
        has(Env.paint(), "No dates selected")
        has(Env.paint(), "Mon\nTue\nWed\nThu\nFri\nSat\nSun\n1\n2\n3\n4\n5") -- it began on a Friday
        same(marked(page), "")
        has(touch("8"), "8 May 2026")
        has(Env.paint(), "1 record. Select another day for a longer range.")
        same(marked(page), "8*")
        has(touch("11"), "8 May – 11 May 2026")
        has(Env.paint(), "4 records")
        same(marked(page), "8* 9 10 11*")
        touch("14") -- a third choice starts again
        has(touch("12"), "12 May – 14 May 2026")
        same(marked(page), "12* 13 14*")
        touch("5")
        has(touch("5"), "5 May 2026")
        has(Env.paint(), "1 record")
        same(marked(page), "5*")
        -- tomorrow can't be chosen
        has(touch("21"), "5 May 2026")
        same(marked(page), "5*")
    end)
end)

test("calendar: a range across months and years, forward and back", function()
    onDay(function()
        local store = daily(2025, 11, 10)
        local page = chooser(store, "Compress records")
        touch("4")
        page:onPrevPage()
        has(Env.paint(), "April 2026")
        same(marked(page), "")
        has(Env.paint(), "Select another day")
        has(touch("28"), "28 Apr – 4 May 2026")
        has(Env.paint(), "7 records")
        same(marked(page), "28* 29 30")
        page:onNextPage()
        same(marked(page), "1 2 3 4*")
        -- from one year to another, by the list of months
        touch("May 2026")
        page:onPrevPage()
        touch("December")
        has(Env.paint(), "December 2025")
        touch("30")
        touch("December 2025")
        page:onNextPage()
        touch("February")
        has(touch("2"), "30 Dec 2025 – 2 Feb 2026")
        has(Env.paint(), "35 records")
        same(marked(page), "1 2*")
        page:onPrevPage()
        has(marked(page), "1 2 3") -- all of January is between them
        has(marked(page), "30 31")
        same(marked(page):find("*", 1, true), nil)
        touch("Compress")
        has(Env.dialog.text, "30 Dec 2025 – 2 Feb 2026")
        same(#store:query("SELECT * FROM archive"), 0)
        Env.dialog.ok_callback()
        has(Env.dialog.text, "Compressed 35 records")
        same(store:query("SELECT count(*) AS n FROM samples WHERE ts BETWEEN "
            .. os.time{ year = 2025, month = 12, day = 30, hour = 0 } .. " AND " .. os.time{ year = 2026, month = 2, day = 3, hour = 0 })[1].n, 0)
        has(Env.paint(), "Compressed: kept, not in charts")
        has(Env.paint(), "35")
    end)
end)

test("calendar: the month opens a list of months, with the years to page through", function()
    onDay(function()
        local page = chooser(daily(2024, 11, 10), "Delete records")
        local text = touch("May 2026")
        has(text, "2026")
        has(text, "January")
        same(marked(page), "May*")
        touch("June") -- still to come
        same(marked(page), "May*")
        touch("2026") -- closes it again
        has(Env.paint(), "May 2026")
        touch("May 2026")
        same(page.def.forward, nil, "no year after this one")
        page:onPrevPage()
        has(Env.paint(), "2025")
        same(marked(page), "")
        page:onPrevPage()
        has(Env.paint(), "2024")
        same(page.def.back, nil, "no year before the first")
        touch("October") -- before recording began
        has(Env.paint(), "October")
        has(touch("November"), "November 2024")
        same(page.def.back, nil, "no month before the first")
        touch("9")
        has(Env.paint(), "No dates selected")
        has(touch("10"), "10 Nov 2024")
    end)
end)

test("calendar: an age shows where it ends, and a day chosen after it starts a new range", function()
    onDay(function()
        local store = daily(2025, 11, 10)
        local page = chooser(store, "Delete records")
        local text = touch("90 days")
        has(text, "Before 19 Feb 2026")
        has(text, "February 2026")
        has(text, "101 records")
        same(marked(page):match("%d+%*$"), "18*")
        same(marked(page):match("^%d+ 2"), "1 2")
        has(touch("20"), "20 Feb 2026")
        same(marked(page), "20*")
        has(touch("1 year"), "0 records")
        has(Env.paint(), "November 2025")
        touch("Delete")
        same(Env.dialog, nil, "nothing to delete")
        touch("Cancel")
        has(Env.paint(), "Manage")
    end)
end)

test("calendar: days are right where midnight is skipped or the clock changes", function()
    for _, zone in ipairs({ "America/New_York", "America/Sao_Paulo", "Asia/Kolkata", "Pacific/Auckland" }) do
        Env.inZone(zone, function()
            onDay(function()
                local page = chooser(daily(2025, 9, 1), "Compress records")
                page:onPrevPage() page:onPrevPage()
                has(Env.paint(), "March 2026")
                touch("7")
                has(touch("30"), "7 Mar – 30 Mar 2026")
                has(Env.paint(), "24 records")
                page:onPrevPage() page:onPrevPage() page:onPrevPage() page:onPrevPage()
                touch("1")
                has(touch("30"), "1 Nov – 30 Nov 2025")
                has(Env.paint(), "30 records")
            end)
        end)
    end
end)

test("records: summary, count and spans agree with what is moved", function()
    local store = manyDays(40)
    local sum = History.summary(store)
    same(sum.count, store:query("SELECT (SELECT count(*) FROM samples) + (SELECT count(*) FROM procs) AS n")[1].n)
    same(sum.archived, 0)
    local from, to = NOW - 30*DAY, NOW - 20*DAY
    local n = History.count(store, "compress", from, to)
    same(History.maintain(store, "compress", from, to), n)
    same(History.count(store, "compress", from, to), 0)
    local after = History.summary(store)
    same(after.archived, n)
    same(after.count, sum.count - n)
    same(after.from, sum.from)
    assert(after.archived_from >= from and after.archived_to < to)
    local parts, share = History.spans(store, sum.from, sum.to), 0
    same(#parts, 3)
    same(tostring(parts[1][2]) .. tostring(parts[2][2]) .. tostring(parts[3][2]), "falsetruefalse")
    for _, p in ipairs(parts) do share = share + p[1] end
    near(share, 1)
    near(parts[2][1], 0.25, "a quarter of the time", 0.04)
    -- a range that cuts blocks in two, and takes live records too
    from, to = NOW - 25*DAY + 1234, NOW - 15*DAY + 777
    n = History.count(store, "delete", from, to)
    local archived = History.summary(store).archived
    same(History.maintain(store, "delete", from, to), n)
    after = History.summary(store)
    same(sum.count - after.count - after.archived, n)
    assert(after.archived < archived)
    same(History.count(store, "delete", from, to), 0)
    same(store:query("SELECT coalesce(sum(n), 0) AS n FROM archive")[1].n, after.archived)
end)

test("calendar: it works with the screen turned", function()
    onDay(function()
        Env.w, Env.h = Env.h, Env.w
        local ok, err = pcall(function()
            local page = chooser(daily(2025, 11, 10), "Compress records")
            same(page.split ~= nil, true, "beside the rest")
            touch("8")
            touch("May 2026")
            touch("March")
            has(touch("30"), "30 Mar – 8 May 2026")
        end)
        Env.w, Env.h = Env.h, Env.w
        if not ok then error(err, 0) end
    end)
end)

test("records: with nothing recorded there is nothing to manage", function()
    open((newStore()))
    Data.records(Dashboard)
    local text = Env.paint()
    has(text, "On disk")
    same(text:find("Compress records", 1, true), nil)
    same(text:find("Delete records", 1, true), nil)
    Env.closeAll()
end)

test("main: the Records page compresses, opens and deletes, and Settings changes each setting", function()
    plugin(function(p, items, path)
        same(items["Manage history"], nil)
        local store = Store.new(path, false)
        local start = Env.now
        for i = 1, 100 do
            Env.now = start + i * DAY
            p:onCharging()
        end
        p:onShowBatteryLog()
        Dashboard:goTo("advanced")
        touch("Records")
        touch("Compress records")
        touch("30 days")
        touch("Compress")
        Env.dialog.ok_callback()
        has(Env.dialog.text, "Compressed")
        assert(History.hasArchive(store))
        touch("Open with compressed records")
        assert(Dashboard.store.archived)
        has(Env.paint(), "Archive")
        same(Analysis.firstTime(Dashboard.store), start)
        local full = Dashboard.store
        Data.records(Dashboard)
        touch("Return to the ordinary view")
        same(Dashboard.store.archived, nil)
        same(pcall(full.query, full, "SELECT 1"), false, "the copy is gone")
        Data.records(Dashboard)
        touch("Delete records")
        touch("30 days")
        touch("Delete")
        has(Env.dialog.text, "Permanently")
        Env.dialog.ok_callback()
        same(History.hasArchive(store), false)
        assert(Analysis.firstTime(store) > start)

        local saved = Env.saved.batterylog
        Data.settings(Dashboard)
        touch("5 min")
        same(saved.interval, 300)
        touch("Background processes")
        same(saved.processes, false)
        touch("Book titles")
        same(saved.record_titles, true)
        touch("Keep recording")
        has(Env.dialog.text, "Stop recording?")
        same(p:status().enabled, true)
        Env.dialog.ok_callback()
        same(p:status().enabled, false)
        touch("Keep recording")
        same(p:status().enabled, true)
        touch("Remove recorded book titles")
        Env.dialog.ok_callback()
        has(Env.dialog.text, "titles removed")
        Env.closeAll()
        for _, key in ipairs({ "openLog", "stopRecording", "setProcesses", "setPlugins", "status", "setting" }) do same(Dashboard[key], nil, key) end
        Env.now = start
    end)
end)

test("main: process recording can be enabled from the dashboard", function()
    plugin(function(p)
        p:setProcesses(false)
        p:onShowBatteryLog()
        Dashboard:goTo("advanced")
        Advanced:processes()
        local text, page = Env.paint()
        has(text, "Enable process recording")
        page.def.blocks[5].tap(page)
        same(Env.saved.batterylog.processes, true)
    end)
end)

test("main: input reuses one deferred check and counts every batch", function()
    plugin(function(p, _, path)
        Env.ticks = {}
        p:onInputEvent()
        p:onInputEvent()
        same(#Env.ticks, 1)
        local check = table.remove(Env.ticks)
        check()
        Env.now = Env.now + 119
        p:onInputEvent()
        local next_check = table.remove(Env.ticks)
        same(next_check, check, "new function allocated for another input")
        next_check()
        Env.now = Env.now + 1
        p:onInputEvent()
        table.remove(Env.ticks)()
        p:onFlushSettings()
        local rows = Store.new(path, false):query("SELECT reason, inputs FROM samples ORDER BY id")
        same(#rows, 2)
        same(rows[2].reason, "tick")
        same(rows[2].inputs, 4)
    end)
end)

test("main: input checks the resulting screen and the current interval", function()
    plugin(function(p, _, path)
        local ui = require("ui/uimanager")
        local home = { widget = { name = "homescreen" } }
        Env.ticks = {}
        Env.now = Env.now + 10
        p:onInputEvent()
        table.insert(ui._window_stack, home)
        table.remove(Env.ticks)()
        Env.now = Env.now + 10
        p:onInputEvent()
        home.widget._parked = true
        table.remove(Env.ticks)()
        table.remove(ui._window_stack)
        Env.now = Env.now + 60
        p:onInputEvent()
        Env.saved.batterylog.interval = 60
        table.remove(Env.ticks)()
        p:onFlushSettings()
        local rows = Store.new(path, false):query("SELECT reason, context, inputs FROM samples ORDER BY id")
        same(#rows, 4)
        same(rows[2].reason, "screen")
        same(rows[2].context, "home")
        same(rows[3].context, rows[1].context)
        same(rows[4].reason, "tick")
        for i = 2, 4 do same(rows[i].inputs, 1) end
    end)
end)

test("main: input during suspend or disabled recording does not trigger a sample", function()
    plugin(function(p, _, path)
        Env.ticks = {}
        p:onInputEvent()
        p:onSuspend()
        Env.now = Env.now + 200
        table.remove(Env.ticks)()
        p:onResume()
        p:onInputEvent()
        p:setRecording(false)
        table.remove(Env.ticks)()
        p:onInputEvent()
        same(#Env.ticks, 0)
        local rows = Store.new(path, false):query("SELECT reason FROM samples ORDER BY id")
        same(#rows, 4)
        same(rows[4].reason, "off")
    end)
end)

test("main: every event makes the sample it should, and leaves the event to others", function()
    plugin(function(p, _items, path)
        for _, event in ipairs({ "onFrontlightStateChanged", "onNetworkConnected", "onNetworkDisconnected", "onReaderReady",
                                 "onCloseDocument", "onCharging", "onNotCharging", "onSuspend", "onResume", "onExit" }) do
            Env.now = Env.now + 60
            same(p[event](p), nil, event)
            if event == "onResume" then
                Env.now = Env.now + 3
                Env.later() -- the look 3 seconds after waking
                Env.later = nil
            end
            assert(not Env.later, "a timer after " .. event)
        end
        local got = {}
        for i, r in ipairs(Store.new(path, false):query("SELECT * FROM samples ORDER BY id")) do
            got[i] = r.reason .. " " .. r.mode
            if r.mode == "awake" then
                same(r.batt, 70)
                same(r.fl_pct, 50)
                same(r.wifi, 2)
            end
        end
        same(table.concat(got, ", "), "start awake, frontlight awake, wifi awake, wifi awake, screen awake, close awake, "
            .. "charging awake, unplugged awake, suspend sleep, resume awake, screen awake, exit closed")
    end)
end)

test("main: still charging when the cable is out, it looks once more, also asleep", function()
    local device, charging = require("device"), true
    local before = device.getPowerDevice
    device.getPowerDevice = function(self)
        local powerd = before(self)
        powerd.isCharging = function() return charging end
        return powerd
    end
    plugin(function(p, _, path)
        p:onCharging()
        p:onSuspend()
        Env.later = nil
        p:onNotCharging()
        local check = Env.later
        assert(check, "no second look")
        charging, Env.now = false, Env.now + 4
        check()
        local rows = Store.new(path, false):query("SELECT reason, mode, charging FROM samples ORDER BY id DESC LIMIT 2")
        same(rows[2].reason .. rows[2].charging, "unplugged1")
        same(rows[1].reason .. rows[1].charging .. rows[1].mode, "settled0sleep")
        Env.later = nil
        p:onNotCharging()
        same(Env.later, nil)
    end)
    device.getPowerDevice = before
end)

test("main: leaving KOReader without an Exit event is an exit all the same", function()
    local stack = require("ui/uimanager")._window_stack
    plugin(function(p, _, path)
        local function last() return Store.new(path, false):query("SELECT mode FROM samples ORDER BY id DESC LIMIT 1")[1] end
        stack[1] = { widget = {} } -- a book opens over the library
        p:onCloseWidget()
        p:onFlushSettings()
        same(last().mode, "awake")
        stack[1] = nil
        p:onCloseWidget()
        same(last().mode, "closed")
    end)
    stack[1] = nil
end)

test("main: a second object, for the next book, goes on with the same recording", function()
    plugin(function(p, _items, path, Plugin)
        Env.now = Env.now + 60
        local q = Plugin:new{ ui = {} }
        q:onPageUpdate(1)
        q:onPageUpdate(2)
        q:onPageUpdate(2)
        Env.now = Env.now + 200
        q:onInputEvent() -- a touch: time for a sample
        p:onExit()
        local rows = Store.new(path, false):query("SELECT reason, page_turns FROM samples ORDER BY id")
        same(#rows, 4)
        same(rows[3].reason, "tick")
        same(rows[3].page_turns, 1)
    end)
end)

test("main: large text is available before opening the log", function()
    plugin(function(_, items)
        local item = items["Large text"]
        same(item.checked_func(), false)
        item.callback()
        same(item.checked_func(), true)
        items["Open Battery log"].callback()
        same(require("batterylog/draw").large, true)
        Env.closeAll()
        item.callback()
        items["Open Battery log"].callback()
        same(require("batterylog/draw").large, false)
    end)
end)

test("main: switches in the menu and on an open Settings page agree", function()
    plugin(function(p, items)
        local Draw = require("batterylog/draw")
        items["Open Battery log"].callback()
        Data.settings(Dashboard)
        Env.paint()
        -- a gesture can open KOReader's menu over the page
        local item = items["Large text"]
        item.callback()
        same(Draw.large, true)
        touch("Large text")
        same(item.checked_func(), false)
        same(Draw.large, false)
        touch("Large text")
        same(item.checked_func(), true)
        item.callback()
        same(Draw.large, false)

        item = items["Keep recording"]
        item.callback()
        Env.dialog.ok_callback()
        same(item.checked_func(), false)
        touch("Keep recording")
        same(item.checked_func(), true)
        same(p:status().enabled, true)
    end)
end)

test("main: recording can be switched off and on, and a fault in it stays inside", function()
    plugin(function(p, items, path)
        items["Keep recording"].callback()
        Env.now = Env.now + 60
        Env.dialog.ok_callback()
        p:onCharging()
        local store = Store.new(path, false)
        same(#store:query("SELECT id FROM samples"), 2)
        same(store:query("SELECT reason FROM samples ORDER BY id DESC")[1].reason, "off")
        Env.now = Env.now + 60
        items["Keep recording"].callback()
        same(#store:query("SELECT id FROM samples"), 3)
        logger.warn = function() end
        local read = Collector.read
        Collector.read = function() error("broken") end
        for _ = 1, 3 do p:onSuspend() end
        Collector.read = read
        same(p:status().stopped, true, "stopped after three")
        p:onResume()
    end)
end)

test("main: with a damaged file it starts, says so once, and everything can be deleted", function()
    plugin(function(p, items, path)
        p:onSuspend()
        spoil(path)
        p:onResume()
        p:onCharging()
        p:onShowBatteryLog()
        has(Env.dialog.text, "was damaged")
        Env.dialog = nil
        Env.closeAll()
        p:onShowBatteryLog()
        same(Env.dialog, nil, "told again")
        Env.closeAll()
        items["Delete all recorded data"].callback()
        Env.dialog.ok_callback()
        has(Env.dialog.text, "All records deleted")
        same(#Store.new(path, false):query("SELECT id FROM samples"), 0)
        same(Store.new(path, false):hasDamaged(), false)
        -- while it is locked, there is a message instead
        logger.warn = function() end
        Env.locked = true
        items["Delete all recorded data"].callback()
        Env.dialog.ok_callback()
        Env.locked = nil
        has(Env.dialog.text, "database is locked")
        Env.dialog = nil
    end)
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

test("activity: nested CPU, pending callbacks, cancellation and teardown", function()
    local Activity = require("batterylog/activity")
    local now = 0
    local function call(box, ...) return box.f(...) end
    local mt = { __call = call }
    local box = setmetatable({ context = { name = "reader" }, fname = "onPageUpdate" }, mt)
    local ui = { _task_queue = {} }
    function ui:schedule(at, action, ...)
        table.insert(self._task_queue, { action = action, args = {...} })
    end
    function ui:unschedule(action)
        local removed = false
        for i = #self._task_queue, 1, -1 do
            if self._task_queue[i].action == action then table.remove(self._task_queue, i) removed = true end
        end
        return removed
    end
    local schedule, unschedule = ui.schedule, ui.unschedule
    local function taken(session)
        local got = {}
        session.take(function(name, events, callbacks, cpu) got[name] = { events = events, callbacks = callbacks, cpu = cpu } end)
        return got
    end
    local cb = loadstring("return function(f, ...) return f(...) end", "@plugins/light.koplugin/test.lua")()
    local patch = loadstring("return function(f) f() end", "@/home/test/patches/2-light.lua")()
    ui:schedule(1, patch)
    ui:schedule(1, cb)
    assert(not Activity.start(ui, {}))
    same(ui.schedule, schedule)
    local s = assert(Activity.start(ui, box, function() return now end))
    ui._task_queue[1].action(function() now = now + 3 end)
    local measured = taken(s)["patches/2-light.lua"]
    same(measured.callbacks, 1) same(measured.cpu, 3) same(measured.events, 0)
    assert(ui:unschedule(patch))
    local relative = loadstring("return function() end", "@patches/2-light.lua")()
    local unrelated = loadstring("return function() end", "@otherpatches/2-light.lua")()
    ui:schedule(2, relative)
    ui:schedule(2, unrelated)
    ui._task_queue[2].action()
    same(taken(s)["patches/2-light.lua"].callbacks, 1)
    same(ui._task_queue[3].action, unrelated)
    assert(ui:unschedule(relative))
    assert(ui:unschedule(unrelated))
    assert(ui._task_queue[1].action ~= cb, "queued before it began")
    ui:schedule(2, cb)
    assert(ui:unschedule(cb))
    same(#ui._task_queue, 0)
    ui:schedule(3, cb, 42)
    local task = ui._task_queue[1]
    same(task.args[1], 42)
    box.f = function(...)
        now = now + 5
        return task.action(function(...) now = now + 2 return ... end, ...)
    end
    same(box(1, nil, 3), 1)
    local got = taken(s)
    same(got.reader.cpu, 5) same(got.reader.events, 1)
    same(got.light.cpu, 2) same(got.light.callbacks, 1)
    same(next(taken(s)), nil)
    local ok, err = pcall(task.action, function() error("original", 0) end)
    same(ok, false) same(err, "original")
    s.stop()
    same(mt.__call, call) same(ui.schedule, schedule) same(ui.unschedule, unschedule)
    same(task.action, cb)
    box()
    got = taken(s) -- the same wrapped callback goes on counting
    same(got.reader, nil)
    same(got.light.callbacks, 1)
    -- the clock wraps during the callback, or there is none
    local times = { 2147, 2147.25, -2147.5, -2147 }
    local second = assert(Activity.start(ui, box, function() return table.remove(times, 1) end))
    ui:schedule(4, cb)
    task = ui._task_queue[#ui._task_queue]
    box.f = function() return task.action(function() return 42 end) end
    same(box(), 42)
    got = taken(second)
    same(got.reader.cpu, 0) same(got.light.cpu, 0)
    second.stop()
end)

test("activity: a month of calls leaves nothing behind", function()
    local ui = { _task_queue = {} }
    function ui:schedule(_, f) self._task_queue[1] = { action = f } end
    function ui:unschedule() return false end
    local box = setmetatable({ context = { name = "light" }, fname = "onPageUpdate" }, { __call = function() end })
    local s = require("batterylog/activity").start(ui, box, function() return 0 end)
    local make = loadstring("return function(i) return function() return i end end", "@plugins/light.koplugin/main.lua")()
    local function run(n)
        for i = 1, n do
            box()
            ui:schedule(0, make(i))
            ui._task_queue[1].action()
            if i % 1000 == 0 then s.take(function() end) end
        end
        collectgarbage() collectgarbage()
        return collectgarbage("count")
    end
    run(50000) -- the tables grow to their working size once
    local before = run(50000)
    -- In KB. A weak table that is resized makes 48 of difference either way; 4 bytes kept a call would be 200.
    assert(run(50000) - before < 200, "memory grew")
    s.stop()
end)

-- Totals of a stretch of time, as the recorder adds them. work: plugin -> { events, callbacks, cpu }
local function addWork(store, ts, context, secs, work)
    store:addPlugin(ts, context, "", secs, 0, 0, 0)
    for name, r in pairs(work) do store:addPlugin(ts, context, name, 0, r[1], r[2], r[3]) end
end
-- A session that counted what is put in work.
local function fakeSession(work)
    return { stop = function() work.stopped = true end, take = function(fn)
        for name, r in pairs(work) do
            if type(r) == "table" then fn(name, r[1], r[2], r[3]) work[name] = nil end
        end
    end }
end
local function pluginDays(store)
    local got = {}
    for i, r in ipairs(store:query("SELECT * FROM plugin_days ORDER BY day, context, plugin")) do
        got[i] = string.format("%d %s %s %d %d %d %d", r.day, r.context, r.plugin, r.secs, r.events, r.callbacks, r.cpu_us)
    end
    return table.concat(got, "\n")
end

test("plugins: totals per day, for reading and the rest, survive a failed write", function()
    local store, path = newStore()
    local r = newRecorder(store)
    r.wall = os.time{ year = 2026, month = 5, day = 20, hour = 23, min = 50 }
    r.go(0, "start")
    r.up, r.wall = r.up + 60, r.wall + 60
    local work = {}
    r.recorder:startPlugins(fakeSession(work)) -- the minute before isn't measured
    work.light = { 3, 1, 0.0015 }
    r.go(120, "tick")
    work.light, r.context = { 1, 0, 0.0005 }, "library"
    r.go(120, "screen")
    work.sync = { 1, 0, 0.25 }
    Env.locked = true
    r.go(60, "suspend")
    work.sync = { 1, 0, 0.5 }
    Env.locked = nil
    r.go(3600, "resume") -- after an hour asleep
    r.up, r.wall = r.up + 30, r.wall + 30
    r.recorder:stopPlugins()
    same(work.stopped, true)
    r.go(60, "exit")
    same(pluginDays(Store.new(path, false)), table.concat({
        "20260520 other  60 0 0 0", "20260520 other sync 0 1 0 250000",
        "20260520 reading  240 0 0 0", "20260520 reading light 0 4 1 2000",
        "20260521 other  30 0 0 0", "20260521 other sync 0 1 0 500000" }, "\n"))
end)

test("plugins: version 4 gains the table and keeps its cycles, stretches and compressed records", function()
    local store, at = history(NOW - 20 * DAY)
    at(0, "start")
    for _ = 1, 15 do at(DAY, "tick", { batt = 50 }) end
    store:flush()
    History.maintain(store, "compress", 0, NOW - 15 * DAY)
    local function counts()
        return store:query("SELECT (SELECT count(*) FROM archive) AS a, (SELECT count(*) FROM stretches) AS s, (SELECT count(*) FROM samples) AS n")[1]
    end
    local before = counts()
    assert(before.a > 0 and before.s > 0)
    makeOld(store, 4)
    store = Store.new(store.path, false)
    local after = counts()
    same(after.a, before.a) same(after.s, before.s) same(after.n, before.n)
    same(pluginDays(store), "")
end)

-- A week in which light works while reading, and sync outside it
local function pluginWeek()
    local store, at = history(NOW - 8 * DAY)
    at(0, "start")
    for day = 7, 0, -1 do
        local ts = NOW - day * DAY
        addWork(store, ts, "reading", day == 3 and 0 or 1800, day == 3 and {} or { light = { 100, 10, 0.015 }, stats = { 50, 0, 0.005 } })
        addWork(store, ts, "other", 600, { sync = { 2, 1, 0.3 } })
    end
    at(HOUR, "tick")
    store:flush()
    return store
end

test("plugins: deleting days, the combined history and exports include the totals", function()
    local store = pluginWeek()
    local all = pluginDays(store)
    local full = History.withArchive(store)
    same(pluginDays(full), all)
    full:close()
    inFolder(function(dir)
        same(Analysis.export(store, dir, "device").plugins, select(2, all:gsub("\n", "")) + 1)
        has(readCsv(dir, "plugins"), "device,day,context,plugin,secs,events,callbacks,cpu_us")
    end)
    local cut = Text.dayStart(NOW, -2)
    History.maintain(store, "compress", 0, cut)
    same(pluginDays(store), all)
    History.maintain(store, "delete", 0, cut)
    same(store:query("SELECT min(day) AS day FROM plugin_days")[1].day, Store.day(cut))
    store:clear()
    same(pluginDays(store), "")
end)

test("plugins: the pages rank them, say what was measured and turn measuring on and off", function()
    local loader = package.loaded.pluginloader
    package.loaded.pluginloader = { loaded_plugins = { light = { fullname = "Live light" } } }
    local prefs = {}
    open(newStore(), prefs)
    Dashboard.setPlugins = function(on) prefs.plugins = on end
    Dashboard:goTo("advanced")
    has(touch("Plugins and patches"), "See how much CPU time plugins and patches use")
    has(touch("Measure plugins and patches"), "Nothing measured yet.")
    same(prefs.plugins, true)
    Env.closeAll()

    open(pluginWeek(), prefs)
    Dashboard.setPlugins = function(on) prefs.plugins = on end
    Dashboard:goTo("advanced")
    local text = touch("Plugins and patches")
    has(text, "Live light") has(text, "30 ms") has(text, "10 ms")
    has(text, "Combined") has(text, "ms an hour") has(text, "of reading")
    assert(not text:find("rough estimate"), "no factor for this device")
    assert(not text:find("sync"))
    has(touch("Everything else"), "2.1")
    touch("While reading")
    Dashboard.device_name = "Kobo_monza"
    text = touch("Live light")
    has(text, "75% of measured CPU") has(text, "600") has(text, "<0.01") has(text, "rough estimate")
    has(text, "Dashed: not measured.") assert(not text:find("Outlined"))
    for _, period in ipairs({ "30 days", "Year", "7 days" }) do has(touch(period), "CPU per hour of reading") end
    Env.closeAll()
    Dashboard.setPlugins = nil
    package.loaded.pluginloader = loader
end)

test("plugins: rank patch callbacks with plugins and omit patch events", function()
    local loader = package.loaded.pluginloader
    package.loaded.pluginloader = {}
    local store = newStore()
    addWork(store, NOW, "reading", 3600, {
        reader = { 4, 0, 0.1 }, ["patches/2-test-light.lua"] = { 0, 37, 0.3 },
    })
    store:flush()
    open(store, { plugins = true })
    Dashboard:goTo("advanced")
    local text = touch("Plugins and patches")
    has(text, "Patch") has(text, "300 ms")
    assert(text:find("Test light", 1, true) < text:find("reader", 1, true))
    text = touch("Test light")
    has(text, "2-test-light.lua") has(text, "75% of measured CPU")
    has(text, "Scheduled callbacks") has(text, "37")
    assert(not text:find("Events"))
    inFolder(function(dir)
        Analysis.export(store, dir, "device")
        has(readCsv(dir, "plugins"), "patches/2-test-light.lua")
    end)
    Env.closeAll()
    package.loaded.pluginloader = loader
end)

test("plugins: the smallest share a row, unless there's only one of them", function()
    local loader = package.loaded.pluginloader
    package.loaded.pluginloader = {}
    for count, folded in pairs({ [6] = false, [8] = true }) do
        local store, work = newStore(), {}
        for i = 1, count do work["plugin" .. i] = { 1, 0, 0.01 * (count + 1 - i) } end
        if folded then
            work.plugin8 = nil
            work["patches/2-last.lua"] = { 0, 1, 0.01 }
        end
        addWork(store, NOW, "reading", 1800, work)
        store:flush()
        open(store, { plugins = true })
        Dashboard:goTo("advanced")
        local text = touch("Plugins and patches")
        same(text:find("plugin6", 1, true) == nil, folded)
        if folded then
            text = touch("3 more")
            has(text, "plugin6") has(text, "Patch") has(text, "Last")
            assert(not text:find("plugin5", 1, true))
        end
        Env.closeAll()
    end
    package.loaded.pluginloader = loader
end)

test("main: measuring plugins survives a restart, and stops with recording", function()
    local ui, loader = require("ui/uimanager"), package.loaded.pluginloader
    local queue, schedule, unschedule, next_tick = ui._task_queue, ui.schedule, ui.unschedule, ui.nextTick
    local call = function(box, ...) return box.f(...) end
    local mt = { __call = call }
    local handler = setmetatable({ fname = "onPageUpdate", context = { name = "light" }, f = function() end }, mt)
    ui._task_queue, ui.schedule = {}, function() end
    local fresh = ui.schedule
    package.loaded.pluginloader = { loaded_plugins = { batterylog = { onPageUpdate = handler } } }
    plugin(function(p, items, path)
        same(mt.__call, call)
        p:setPlugins(true)
        assert(mt.__call ~= call)
        handler()
        Env.now = Env.now + 60
        p:onCharging()
        same(#Store.new(path, false):query("SELECT * FROM plugin_days WHERE plugin = 'light' AND events = 1"), 1)
        items["Keep recording"].callback()
        Env.dialog.ok_callback()
        same(mt.__call, call) same(ui.schedule, fresh)
        -- on again with recording, as when KOReader starts
        local waiting
        ui.nextTick = function(_, fn, ...) local args = { ... } waiting = function() fn(unpack(args)) end end
        items["Keep recording"].callback()
        same(mt.__call, call)
        waiting()
        assert(mt.__call ~= call)
        p:setPlugins(false)
        same(mt.__call, call)
        package.loaded.pluginloader = { loaded_plugins = {} }
        p:setPlugins(true)
        same(p:status().plugins_unsupported, true)
        same(p:status().error, nil)
        -- a fault in recording takes the hooks away too
        package.loaded.pluginloader = { loaded_plugins = { batterylog = { onPageUpdate = handler } } }
        p:setPlugins(true)
        assert(mt.__call ~= call)
        logger.warn = function() end
        local read = Collector.read
        Collector.read = function() error("broken") end
        for _ = 1, 3 do p:onSuspend() end
        Collector.read = read
        same(mt.__call, call)
    end)
    ui._task_queue, ui.schedule, ui.unschedule, ui.nextTick = queue, schedule, unschedule, next_tick
    package.loaded.pluginloader = loader
end)

------------------------------------------------------------ run

local failed, ran, began = 0, 0, os.clock()
for _, t in ipairs(tests) do
    if not arg[1] or t.name:find(arg[1], 1, true) then
        ran = ran + 1
        local ok, err = xpcall(t.fn, function(e) return type(e) == "string" and e or debug.traceback(tostring(e)) end)
        logger.warn = warn
        Env.ticks, Env.later = nil, nil
        Env.locked, Env.now, Env.w, Env.h = nil, NOW, 1072, 1448
        Env.stack, Env.dialog, Dashboard.main = {}, nil, nil
        if not ok then failed = failed + 1 end
        print((ok and "ok    " or "FAIL  ") .. t.name .. (ok and "" or "\n      " .. tostring(err):gsub("\n", "\n      ")))
    end
end
for _, path in ipairs(files) do
    for _, tail in ipairs({ "", "-journal", ".damaged" }) do os.remove(path .. tail) end
end
print(string.format("%d of %d passed in %.1f s", ran - failed, ran, os.clock() - began))
os.exit(failed == 0 and ran > 0 and 0 or 1)
