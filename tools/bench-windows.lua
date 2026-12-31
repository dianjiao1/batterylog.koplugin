-- Run with tools/bench-windows.sh. Use KOReader's own version of LuaJIT.
require("setupkoenv")
local ffi = require("ffi")
local time = require("ui/time")
local Activity = require("activity")
local ts = ffi.new("struct timespec")
local function clock()
    assert(ffi.C.clock_gettime(3, ts) == 0) -- Linux CLOCK_THREAD_CPUTIME_ID
    return tonumber(ts.tv_sec) * 1e9 + tonumber(ts.tv_nsec)
end
local function read(path)
    local file = assert(io.open(path))
    local data = file:read("*a")
    file:close()
    return data
end
-- Load only the standalone scheduler methods, not the device singleton.
local source = read("frontend/ui/uimanager.lua")
local ui = {}
for _, name in ipairs({"schedule","unschedule","scheduleIn","nextTick","_checkTasks","allowStandby","preventStandby"}) do
    local code = assert(source:match("function UIManager:" .. name .. "%(.-\nend\n"), name)
    local chunk = assert(loadstring(code, "@frontend/ui/uimanager.lua"))
    setfenv(chunk, setmetatable({UIManager=ui, time=time, bit=require("bit"),
        logger={dbg=function() end}}, {__index=_G}))()
end
local call = assert(read("frontend/pluginloader.lua"):match("function HandlerSandbox:call%(.-\nend\n"))
local sandbox = {}
setfenv(assert(loadstring(call)), { HandlerSandbox = sandbox, pcall = pcall, logger = {err=error} })()
local rounds = assert(tonumber(arg[1]))
local windows, turns = 100, 8
local names = {"steady", "timer", "medium", "light", "deferred", "tiny", "idle", "busy"}
local modes = {"off", "full"}
-- Calibrate actual arithmetic to ~10 us per unit in a tight loop. The work
-- itself has no clock reads, sleeps or allocations. Keep its result observable.
local sum = 0
local function burn(n)
    local v = sum
    for i=1,n do v = v + i end
    sum = v
end
local function cost(n)
    local t = clock()
    for i=1,200 do burn(n) end
    return (clock()-t)/200
end
cost(10000)
local unit = math.max(1,math.floor(10000*10000/cost(10000)))
print("unit",unit,cost(unit),jit.arch,read("git-rev"):match("%S+"))
local function plugin(name)
    return assert(loadstring("return function(work, n) work(n) end",
        "@plugins/"..name..".koplugin/main.lua"))()
end
local timer, deferred = plugin("timer"), plugin("deferred")
local factory = assert(loadstring("return function(f,n) return function() f(n) end end",
    "@plugins/light.koplugin/main.lua"))()
local function replay(mode,load)
    ui._task_queue = {}
    local mt = { __call=sandbox.call }
    local boxes = {}
    for i,name in ipairs(names) do
        boxes[i]=setmetatable({context={name=name},fname="onPageUpdate",f=burn},mt)
    end
    local s
    if mode ~= "off" then
        s = assert(Activity.start(ui,boxes[1]))
    end
    sum=0
    collectgarbage()
    local start = clock()
    for w=1,windows do
        -- A long-lived timer queued in the previous window, now due.
        ui:_checkTasks()
        for j=1,turns do
            boxes[1](unit*4)
            boxes[3](unit*2)
            boxes[6](math.floor(unit/2))
            boxes[7](0)
            local factor = load
            if load < 0 then factor = w%20==0 and 100 or 0 end
            boxes[8](unit*factor)
            for i=1,2 do for k=1,5 do boxes[k](0) end end
            ui:schedule(0,timer,burn,unit*3)
            ui:schedule(0,factory(burn,unit))
            ui:schedule(0,function() burn(0) end)
            ui:_checkTasks()
        end
        if w<windows then ui:schedule(0,deferred,burn,unit*20) end
    end
    local elapsed=clock()-start
    assert(#ui._task_queue==0)
    local data = {}
    if s then
        local stats = {}
        s.take(function(name,_,_calls,cpu) stats[name]=cpu*1e9 end)
        for i,name in ipairs(names) do
            data[i]=stats[name] or 0
        end
        s.stop()
    end
    return elapsed/1000/(windows*turns),sum,table.concat(data,",")
end
local function run(round,load)
    local expected
    for j=1,#modes do
        local mode=modes[(round+j-1)%#modes+1]
        local us,result,data=replay(mode,load)
        assert(not expected or result==expected)
        expected=result
        if round>0 then print("bench",round,load,mode,us,data) end
    end
    io.stdout:flush()
end
run(0,1)
for r=1,rounds do
    for _,load in ipairs({0,1,5,20,-1}) do run(r,load) end
end
