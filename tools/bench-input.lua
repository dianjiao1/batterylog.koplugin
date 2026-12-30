-- Run via tools/bench-input.sh. Only the isolated process may flush JIT traces or stop GC.
-- Compare the installed and proposed handlers without initializing either store.
local function benchmark(candidate, live)
    if not live then require("setupkoenv") end
    local time = require("ui/time")
    local settings = live and G_reader_settings or require("luasettings"):wrap({ batterylog = { interval = 120 } })
    local ffi = require("ffi")
    local ts = ffi.new("struct timespec")
    local function clock()
        assert(ffi.C.clock_gettime(3, ts) == 0) -- Linux CLOCK_THREAD_CPUTIME_ID
        return tonumber(ts.tv_sec) * 1e9 + tonumber(ts.tv_nsec)
    end
    local dir = "plugins/batterylog.koplugin/"
    local Recorder = dofile(dir .. "batterylog/recorder.lua")
    -- Use KOReader's real queue methods without initializing the display.
    local ui = { _task_queue = {}, _window_stack = { {widget={name="ReaderUI"}} },
        event_hook = { registerWidget = function() end } }
    local names = {"schedule","scheduleIn","nextTick","_checkTasks"}
    if live then
        for _, name in ipairs(names) do ui[name] = live[name] end
    else
        local file = assert(io.open("frontend/ui/uimanager.lua"))
        local source = file:read("*a")
        file:close()
        for _, name in ipairs(names) do
            local chunk = assert(loadstring(assert(source:match("function UIManager:" .. name .. "%(.-\nend\n"))))
            setfenv(chunk, setmetatable({UIManager=ui, time=time, bit=require("bit")}, {__index=_G}))()
        end
    end
    local packages = live and package or { loaded = { ["apps/reader/readerui"] = { instance={} } } }
    local function setup(chunk)
        local recorder
        local modules = {
            ["ui/uimanager"] = ui, ["ui/time"] = time,
            ["ui/widget/container/widgetcontainer"] = {extend=function(_,t) return t end},
            ["batterylog/recorder"] = setmetatable({new=function(args)
                recorder = Recorder.new(args)
                function recorder:sample(reason)
                    assert(reason=="start", "unexpected sample: "..reason)
                    self.last_up, self.last_context = self.clock.up(), "reader"
                end
                return recorder
            end, sample=function(r,reason) r:sample(reason) end}, {__index=Recorder}),
            ["batterylog/store"] = {new=function() return {} end},
            device = {canUseWAL=function() return false end, isKobo=function() return true end,
                getPowerDevice=function() return {} end},
            datastorage = {getSettingsDir=function() return "" end},
            logger = {warn=error},
        }
        local env = { G_reader_settings=settings, package=packages,
            require=function(name) return modules[name] or {} end }
        local widget = setfenv(chunk, setmetatable(env,{__index=_G}))()
        widget:start()
        return function(n, batch)
            local before = recorder.inputs
            for i=1,n do
                for j=1,batch do widget:onInputEvent() end
                ui:_checkTasks()
            end
            assert(recorder.inputs-before == n*batch and not widget.poll_pending)
        end
    end
    local runners = {setup(assert(loadfile(dir.."main.lua"))), setup(candidate)}
    if live then
        return function(first, n)
            ui._window_stack = live._window_stack
            local times = {}
            for j=0,1 do
                local k = (first+j-1)%2+1
                local start = clock()
                runners[k](n,1)
                times[k] = (clock()-start)/n
            end
            return times
        end
    end
    local function median(t)
        table.sort(t)
        return t[(#t+1)/2]
    end
    for _,batch in ipairs({1,4}) do
        local cpu, heap, savings = {{},{}}, {{},{}}, {}
        for round=1,11 do
            for j=0,1 do
                local k = (round+j)%2+1
                local run = runners[k]
                jit.flush()
                run(500,batch)
                collectgarbage()
                local start = clock()
                run(5000,batch)
                cpu[k][round] = (clock()-start)/5000
                collectgarbage()
                collectgarbage("stop")
                local kb = collectgarbage("count")
                run(500,batch)
                heap[k][round] = (collectgarbage("count")-kb)*1024/500
                collectgarbage("restart")
            end
            savings[round] = 100*(1-cpu[2][round]/cpu[1][round])
        end
        print("batches per tick",batch)
        for k,label in ipairs({"installed","candidate"}) do
            print(label,"ns/tick",median(cpu[k]),"allocated bytes/tick",median(heap[k]))
        end
        print("paired CPU saving (%)",median(savings),"range",savings[1],savings[#savings])
    end
end
return benchmark
