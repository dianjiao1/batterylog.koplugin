-- Temporary test plugin: turns a page every minute for an hour, does a known
-- amount of processor work after it, and logs the battery. It switches Wi-Fi off
-- meanwhile. It asks when a book opens; the event SpaceHeaterStart starts it too.
-- A book in a folder named space-heater is kept out of Readest and Statistics.
-- Copy it to koreader/plugins/ by hand; remove it afterwards.
local ButtonDialog = require("ui/widget/buttondialog")
local DataStorage = require("datastorage")
local Device = require("device")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local PluginShare = require("pluginshare")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")

local MINUTE = 60
-- 400 CPU seconds an hour: about 0.45% of the battery, at 0.0012% a second (0.0006 to 0.0017)
local SHARE = 400 / 3600
local LENGTH = 60 * MINUTE
local BLOCK = 10 * MINUTE  -- when alternating: load, rest, load...
local AT_ONCE = 0.3        -- seconds of work in the page turn itself
local CHUNK = 0.1          -- and in each callback after it, so that taps get through
local LOWEST = 20          -- %
local AWAKE_AFTER = 20 * MINUTE -- to fetch the results

local BATTERY = "/sys/class/power_supply/bd71827_bat/"
local CPUFREQ = "/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq"
local LOG = DataStorage:getDataDir() .. "/cpuload.csv"
local COLUMNS = { "time", "secs", "event", "phase", "capacity", "charge_uah", "current_ua", "voltage_uv", "temp",
                  "load_cpu_s", "chunks", "khz", "process_cpu_s", "system_cpu_s", "light", "warmth", "wifi", "charging" }

local CpuLoad = WidgetContainer:extend{ name = "cpuload", is_doc_only = true }

local test -- the one that is running

-- Turns the page, so that Autoturn needn't be set up. By its source it's no plugin's:
-- measuring plugins would count the page turn itself as this one's work.
local turner = assert(loadstring([[local UIManager, Event, secs = ...
local function turn(ui)
    UIManager:scheduleIn(secs, turn, ui)
    ui:handleEvent(Event:new("GotoViewRel", 1))
end
return turn]], "@space-heater-turner"))(UIManager, Event, MINUTE)

local function read(path)
    local f = io.open(path)
    if not f then return nil end
    local line = f:read("*l")
    f:close()
    return line
end

-- user and system time, in seconds
local function processCpu()
    local fields = {}
    for v in ((read("/proc/self/stat") or ""):match("%) (.*)$") or ""):gmatch("%S+") do fields[#fields + 1] = v end
    return fields[13] and (fields[12] + fields[13]) / 100
end
local function systemCpu()
    local user, nice, system = (read("/proc/stat") or ""):match("^cpu%s+(%d+)%s+(%d+)%s+(%d+)")
    return user and (user + nice + system) / 100
end

local function now() return UIManager:getElapsedTimeSinceBoot() / 1e6 end

local function record(event)
    local power = Device:getPowerDevice()
    local t = {
        time = os.date("%Y-%m-%d %H:%M:%S"), secs = string.format("%.1f", now() - test.start), event = event, phase = test.phase,
        capacity = power:getCapacity(), charge_uah = read(BATTERY .. "charge_now"), current_ua = read(BATTERY .. "current_now"),
        voltage_uv = read(BATTERY .. "voltage_now"), temp = read(BATTERY .. "temp"),
        load_cpu_s = string.format("%.3f", test.cpu), chunks = test.chunks,
        khz = test.freqs > 0 and string.format("%.0f", test.khz / test.freqs) or "",
        process_cpu_s = processCpu(), system_cpu_s = systemCpu(),
        light = power:isFrontlightOn() and power:frontlightIntensity() or 0, warmth = power:frontlightWarmth(),
        wifi = NetworkMgr:isWifiOn() and 1 or 0, charging = power:isCharging() and 1 or 0,
    }
    test.khz, test.freqs = 0, 0
    local line = {}
    for i, c in ipairs(COLUMNS) do line[i] = tostring(t[c] == nil and "" or t[c]) end
    local f = assert(io.open(LOG, "a"))
    f:write(table.concat(line, ","), "\n")
    f:close()
end

local kept = 0
local function burn(secs)
    local start, used = os.clock(), 0
    while used < secs do
        local v = kept
        for i = 1, 20000 do v = (v * 31 + i) % 1000003 end
        kept = v
        local spent = os.clock() - start
        if spent < used then break end -- the clock wrapped, once in 36 minutes of work
        used = spent
    end
    test.cpu, test.chunks = test.cpu + used, test.chunks + 1
    local khz = tonumber(read(CPUFREQ) or "")
    if khz then test.khz, test.freqs = test.khz + khz, test.freqs + 1 end
    return used
end

local function release() if not test then PluginShare.pause_auto_suspend = false end end

local work
local function finish(why, asleep)
    if not test then return end
    UIManager:unschedule(work)
    UIManager:unschedule(turner)
    pcall(record, "end: " .. why)
    local wifi, inspector = test.wifi, test.inspector
    test = nil
    if asleep then return release() end
    UIManager:scheduleIn(AWAKE_AFTER, release)
    if wifi then pcall(NetworkMgr.enableWifi, NetworkMgr) end
    if inspector then pcall(function() inspector:start() end) end
    UIManager:show(InfoMessage:new{ text = "Space Heater is off: " .. why .. "." })
end

-- Whatever goes wrong must not take KOReader with it.
local function guarded(fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then
            logger.warn("cpuload:", err)
            finish("something went wrong")
        end
    end
end

work = guarded(function(most)
    test.left = test.left - burn(math.min(most or CHUNK, test.left))
    if test.left > 0.005 then UIManager:scheduleIn(0.01, work) end
end)

CpuLoad.onPageUpdate = guarded(function(self)
    if not test then return end
    local power, at = Device:getPowerDevice(), now()
    -- the time before the first turn was for Wi-Fi to settle; that turn counts as a full minute
    if not test.turned then test.start, test.turned = at, at - MINUTE end
    local secs = at - test.start
    if power:isCharging() then return finish("it is charging") end
    if power:getCapacity() < LOWEST then return finish("the battery is low") end
    if secs >= LENGTH then return finish("an hour has passed") end
    record("turn") -- of what came before
    -- Battery log takes samples on touch input only, and these turns are none
    if self.ui.batterylog then self.ui.batterylog:onInputEvent() end
    test.phase = test.alternate and math.floor(secs / BLOCK) % 2 == 1 and "rest" or "load"
    -- by time, so that turning pages quickly doesn't add work
    local since = math.min(MINUTE, at - test.turned)
    test.turned = at
    UIManager:unschedule(work)
    if test.phase == "rest" then return end
    test.left = since * SHARE
    work(AT_ONCE)
end)

local function start(ui, alternate)
    if test then return end
    test = { start = now(), alternate = alternate, phase = "before", cpu = 0, chunks = 0, khz = 0, freqs = 0,
             left = 0, wifi = NetworkMgr:isWifiOn() }
    if not read(LOG) then
        local f = assert(io.open(LOG, "w"))
        f:write(table.concat(COLUMNS, ","), "\n")
        f:close()
    end
    PluginShare.pause_auto_suspend = true
    record(alternate and "start: alternating" or "start: steady")
    UIManager:show(InfoMessage:new{ text = "Space Heater is on. It goes off by itself after an hour.", timeout = 3 })
    UIManager:scheduleIn(MINUTE, turner, ui)
    local inspector = ui.httpinspector -- it wakes the processor all the time
    if inspector and inspector:isRunning() then
        test.inspector = inspector
        inspector:stop()
    end
    if test.wifi then NetworkMgr:disableWifi() end
end

function CpuLoad:onSpaceHeaterStart() guarded(start)(self.ui, true) end

function CpuLoad:ask()
    local log = G_reader_settings:readSetting("batterylog") or {}
    local todo = {}
    if not log.plugins then todo[#todo + 1] = "• Measure plugins and patches is off (Battery log → Advanced → Plugins and patches)" end
    if Device:getPowerDevice():isCharging() then todo[#todo + 1] = "• It is charging" end
    local dialog
    local function button(text, fn)
        return { { text = text, callback = function()
            UIManager:close(dialog)
            if fn then guarded(fn)() end
        end } }
    end
    dialog = ButtonDialog:new{
        title = "Space Heater: one-hour load test\n\n" .. (#todo > 0 and "Better first:\n" .. table.concat(todo, "\n") or "Everything is set up."),
        buttons = {
            button("Start: 10 minutes load, 10 minutes rest", function() start(self.ui, true) end),
            button("Start: load all the time", function() start(self.ui, false) end),
            button("Not now"),
        },
    }
    UIManager:show(dialog)
end

function CpuLoad:onReaderReady()
    if self.ui.document.file:find("/space-heater/", 1, true) then
        local function nothing() end
        for name, handlers in pairs({
            statistics = { "onReaderReady" }, -- without it, it doesn't know the book
            readest = { "onReaderReady", "onPageUpdate", "onPosUpdate", "onSaveSettings", "onCloseDocument", "onNetworkConnected",
                        "onResume", "onAnnotationsModified", "savePositionsAhead", "touchOpenBook" },
        }) do
            for _, handler in ipairs(self.ui[name] and handlers or {}) do self.ui[name][handler] = nothing end
        end
        return
    end
    if test then return end
    self.asking = guarded(function() self:ask() end)
    UIManager:scheduleIn(2, self.asking)
end

function CpuLoad:onSuspend() finish("it went to sleep", true) end

function CpuLoad:onCloseDocument()
    if self.asking then UIManager:unschedule(self.asking) end
    finish("the book was closed")
end

return CpuLoad
