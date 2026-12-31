-- Temporary live test in a running KOReader. See tools/live-windows.sh.
-- Turns one page forward and back by itself. Results go to a file in /tmp.
-- 1. Page turns with the hooks removed and with timing on. Each turn starts with
--    a short warm-up, as the CPU speed otherwise varies from turn to turn.
-- 2. A fake plugin with known work, in randomly selected windows.
-- 3. Ten idle seconds in each mode with the HTTP inspector stopped, to look for wakeups.
-- Nothing is installed. The hooks and the fake plugin are removed at the end,
-- on an error, and if the book closes or a menu opens.
local Activity, OUT, QUICK = ...
local ffi = require("ffi")
require("ffi/posix_h")
local Event = require("ui/event")
local ui = require("ui/uimanager")
local input = require("device").input
local GAP = QUICK and 0.1 or 0.5
local IDLE = QUICK and 1 or 10
local CYCLES = QUICK and 4 or 75     -- of eight turns, two on, four off, two on or the reverse
local WINDOWS = QUICK and 20 or 30   -- of two turns, half of them selected

if _G.BLWindowTrial then return "already running" end
local plugin = require("pluginloader").loaded_plugins.batterylog
local handler = plugin and plugin.onPageUpdate
local sandbox = assert(type(handler) == "table" and getmetatable(handler), "no handler sandbox")
local reader = assert((package.loaded["apps/reader/readerui"] or {}).instance, "no book open")
local first = reader:getCurrentPage()
if first < 2 or first + 2 > reader.document:getPageCount() then return "too close to the start or end" end

local ts, id = ffi.new("struct timespec"), ffi.os == "Linux" and 3 or 16 -- CLOCK_THREAD_CPUTIME_ID
local function clock()
    if ffi.C.clock_gettime(id, ts) == 0 then return tonumber(ts.tv_sec) * 1e9 + tonumber(ts.tv_nsec) end
end
assert(clock())

local sum = 0
local function burn(n) local v = sum for i = 1, n do v = v + i end sum = v end
burn(1e5)
local t0 = clock()
for _ = 1, 20 do burn(1e5) end
local unit = math.floor(1e5 * 1e6 / ((clock() - t0) / 20)) -- about 1 ms

local out = assert(io.open(OUT, "w"))
local function put(...) out:write(table.concat({ ... }, "\t"), "\n") out:flush() end

local s, fake, start, waits, inspector
local own_wait, wait = rawget(input, "waitEvent"), input.waitEvent
local tasks = {}
local function later(secs, f) tasks[f] = true ui:scheduleIn(secs, f) end

local finished
local function finish(state)
    if finished then return end
    finished = true
    for f in pairs(tasks) do ui:unschedule(f) end
    if fake then fake.close() end
    if s then s.stop() end
    if inspector then pcall(inspector.start, inspector) end
    input.waitEvent = own_wait
    if reader.document and reader:getCurrentPage() == first + 1 then
        reader:handleEvent(Event:new("GotoViewRel", -1))
    end
    put("end", state, "page restored", tostring(reader.document and reader:getCurrentPage() == first))
    out:close()
    _G.BLWindowTrial = nil
end
local function guard(f)
    return function()
        if finished then return end
        local class = package.loaded["apps/reader/readerui"]
        if class.instance ~= reader or not reader.document then return finish("book closed") end
        local top = ui._window_stack[#ui._window_stack].widget
        if top ~= reader and top.name ~= "BookendsFlippingHalo" then return finish("a window opened") end
        local ok, err = pcall(f)
        if not ok then finish("error " .. tostring(err)) end
    end
end

local turned -- called when KOReader next waits for input, after the repaint
function input:waitEvent(...)
    if waits then waits = waits + 1 end
    if start and turned then
        local ns = clock() - start
        start = nil
        local ok, err = pcall(turned, ns)
        if not ok then finish("error " .. tostring(err)) end
    end
    return wait(self, ...)
end
local function turn(by)
    burn(unit * 60)
    start = clock()
    ui.event_hook:execute("InputEvent")
    reader:handleEvent(Event:new("GotoViewRel", by))
end

local stats = {}
local function count(name, events, callbacks, cpu)
    local r = stats[name] or { events = 0, callbacks = 0, cpu = 0 }
    stats[name] = r
    r.events, r.callbacks, r.cpu = r.events + events, r.callbacks + callbacks, r.cpu + cpu
end
local function calls()
    local e, c, cpu = 0, 0, 0
    if s then s.take(count) end
    for _, r in pairs(stats) do e, c, cpu = e + r.events, c + r.callbacks, cpu + r.cpu * 1e9 end
    return e, c, cpu
end
local function measure(on)
    if on then
        s = s or assert(Activity.start(ui, handler))
    elseif s then
        s.take(count)
        s.stop()
        s = nil
    end
end

-- The fake plugin. Its functions come from a .koplugin path, so attribution
-- works as for a real one. It keeps its own account of the work it did.
local SOURCE = [[local work, whole = ...
return { event = function() work("event") end,
         new = function(kind) return function() whole(function() work(kind) end) end end,
         timer = function(ui, gap)
             local function f() whole(function() work("timer") ui:scheduleIn(gap, f) end) end
             return f
         end }]]
local function makeFake()
    local own = { n = {}, cpu = 0, whole = 0, all = 0, late = 0, failed = 0 }
    local cost = { event = 1, callback = 0.5, timer = 3, burst = 20, cancelled = 0 }
    local function work(kind)
        local on, a = s, clock()
        burn(math.floor(unit * cost[kind]))
        if kind == "event" and own.burst then burn(unit * cost.burst) end
        local b = clock()
        own.all = own.all + b - a
        if on then own.n[kind], own.cpu = (own.n[kind] or 0) + 1, own.cpu + b - a end
        if kind == "cancelled" then own.late = own.late + 1 end
    end
    -- all of a call, with its scheduling: what the profiler should find
    local function whole(f)
        local on, a = s, clock()
        f()
        if on then own.whole = own.whole + clock() - a end
    end
    local code = assert(loadstring(SOURCE, "@plugins/cpuload.koplugin/main.lua"))(work, whole)
    local widget = { onPageUpdate = setmetatable({ context = { name = "cpuload" }, fname = "onPageUpdate",
        f = function() whole(function()
            code.event()
            ui:nextTick(code.new("callback"))
            if own.pending and not ui:unschedule(own.pending) then own.failed = own.failed + 1 end
            own.pending = code.new("cancelled")
            ui:scheduleIn(60, own.pending)
        end) end }, sandbox) }
    function widget:handleEvent(ev)
        if ev.handler == "onPageUpdate" then self.onPageUpdate(self) end
    end
    local tick = code.timer(ui, GAP * 6)
    table.insert(reader, widget)
    ui:scheduleIn(GAP * 6, tick)
    function own.close()
        ui:unschedule(tick)
        if own.pending then ui:unschedule(own.pending) own.pending = nil end
        for i = #reader, 1, -1 do if reader[i] == widget then table.remove(reader, i) end end
        fake = nil
    end
    return own
end

local idle, load, turns

function turns()
    local n, step = -8, nil -- the first eight warm up
    step = guard(function()
        local middle = n % 8 >= 2 and n % 8 < 6
        local name = middle == (math.floor(n / 8) % 2 == 0) and "off" or "full"
        if n % 2 == 0 then measure(name == "full") end
        local queue = #ui._task_queue
        local e, c, cpu = calls()
        turned = function(ns)
            local e2, c2, cpu2 = calls()
            if n >= 0 then put("turn", n, name, ns / 1000, queue, e2 - e, c2 - c, (cpu2 - cpu) / 1000) end
            n = n + 1
            if n == CYCLES * 8 then measure(false) later(GAP, load) else later(GAP, step) end
        end
        turn(n % 2 == 0 and 1 or -1)
    end)
    step()
end

load = guard(function()
    stats = {}
    fake = makeFake()
    local n, seed, chosen, step = 0, 51271, 0, nil
    step = guard(function()
        if n % 2 == 0 then
            seed = (seed * 48271) % 2147483647
            local on = seed < 2147483647 / 2
            if on then chosen = chosen + 1 end
            fake.burst = (n / 2) % 5 == 2
            measure(on)
        end
        turned = function()
            n = n + 1
            if n < WINDOWS * 2 then return later(GAP, step) end
            measure(false)
            local own, r = fake, stats.cpuload
            put("fake", "windows", chosen, WINDOWS, "events", own.n.event or 0, r.events,
                "callbacks", (own.n.callback or 0) + (own.n.timer or 0), r.callbacks, "timer", own.n.timer or 0,
                "cpu us", own.cpu / 1000, own.whole / 1000, r.cpu * 1e6, "all us", own.all / 1000,
                "cancelled ran", own.late, "cancel failed", own.failed)
            for name, x in pairs(stats) do put("plugin", name, x.events, x.callbacks, x.cpu * 1e6) end
            own.close()
            later(GAP, idle)
        end
        turn(n % 2 == 0 and 1 or -1)
    end)
    step()
end)

idle = guard(function()
    turned = nil
    if reader.httpinspector and reader.httpinspector:isRunning() then
        inspector = reader.httpinspector
        inspector:stop()
    end
    put("zmqs while idle", #ui._zeromqs)
    local names, i, step, a, before = { "off", "full", "full", "off" }, 0, nil, nil, nil
    step = guard(function()
        if i > 0 then
            local _, _, cpu = calls()
            put("idle", names[i], waits, (clock() - a) / 1000, #ui._task_queue, (cpu - before) / 1000)
        end
        i = i + 1
        waits = nil
        if not names[i] then return finish("done") end
        measure(names[i] == "full")
        before = select(3, calls())
        waits, a = 0, clock()
        later(IDLE, step)
    end)
    step()
end)

_G.BLWindowTrial = { stop = function() finish("stopped") return "stopped" end }
put("start", "unit", unit, "queue", #ui._task_queue, "windows", #ui._window_stack)
later(2, guard(turns))
return "started"
