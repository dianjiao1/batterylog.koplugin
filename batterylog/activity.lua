-- One opt-in session. No task, sample history or database writes.
local Activity = {}

local function threadClock()
    local ffi = require("ffi")
    if ffi.os ~= "Linux" then return end
    require("ffi/posix_h")
    local ts = ffi.new("struct timespec")
    return function()
        if ffi.C.clock_gettime(3, ts) == 0 then -- Linux CLOCK_THREAD_CPUTIME_ID
            return tonumber(ts.tv_sec) * 1e9 + tonumber(ts.tv_nsec)
        end
    end
end

local function weak(mode) return setmetatable({}, { __mode = mode }) end

function Activity.start(ui, handler, clock)
    local getinfo = debug and debug.getinfo
    local mt = type(handler) == "table" and getmetatable(handler)
    if type(mt) ~= "table" or type(mt.__call) ~= "function" or handler.fname ~= "onPageUpdate"
        or type(ui.schedule) ~= "function" or type(ui.unschedule) ~= "function"
        or type(ui._task_queue) ~= "table" or type(getinfo) ~= "function" then return end
    if clock == nil then
        local ok, read = pcall(threadClock)
        clock = ok and read
    end
    local s = { stats = {}, started = os.time(), timed = type(clock) == "function" }
    local function read()
        local ok, t = pcall(clock)
        if ok and type(t) == "number" then return t end
        s.timed = false -- discard incomplete CPU shares, keep counting
    end
    if s.timed then read() end

    local function row(name)
        if type(name) ~= "string" then return end
        local r = s.stats[name]
        if not r then
            r = { events = 0, callbacks = 0, cpu = 0 }
            s.stats[name] = r
        end
        return r
    end

    -- Charge nested calls only once. Preserve errors and all return values.
    local children = 0
    local function finish(r, start, previous, ok, ...)
        local last = s.timed and read()
        if last and not s.ended then
            local elapsed = last - start
            r.cpu = r.cpu + math.max(0, elapsed - children)
            children = previous + elapsed
        end
        if not ok then error((...), 0) end
        return ...
    end
    local function invoke(r, key, f, ...)
        if not r then return f(...) end
        r[key] = r[key] + 1
        local start = s.timed and read()
        if not start then return f(...) end
        local previous = children
        children = 0
        return finish(r, start, previous, pcall(f, ...))
    end

    -- All loader sandboxes share this metatable, including direct input calls.
    local call = mt.__call
    local function dispatch(box, ...)
        if s.ended then return call(box, ...) end
        return invoke(row(box.context and box.context.name), "events", call, box, ...)
    end

    local schedule, unschedule = ui.schedule, ui.unschedule
    local prior, cancel = rawget(ui, "schedule"), rawget(ui, "unschedule")
    -- Only the queue keeps a wrapper alive. Anonymous callbacks can be collected.
    local wrappers, originals, names = weak("kv"), weak("k"), weak("k")
    local function enqueue(self, at, f, ...)
        if s.ended or type(f) ~= "function" then return schedule(self, at, f, ...) end
        local name = names[f]
        if name == nil then
            local ok, info = pcall(getinfo, f, "S")
            local src = ok and info and info.source or ""
            name = src:match("^@.*/([^/]+)%.koplugin/") or src:match("^@([^/]+)%.koplugin/") or false
            names[f] = name
        end
        if not name then return schedule(self, at, f, ...) end
        local wrapped = wrappers[f]
        if not wrapped then
            local r
            wrapped = function(...)
                if s.ended then return f(...) end
                r = r or row(name)
                return invoke(r, "callbacks", f, ...)
            end
            wrappers[f], originals[wrapped] = wrapped, f
        end
        return schedule(self, at, wrapped, ...)
    end
    local function remove(self, f)
        if s.ended then return unschedule(self, f) end
        local wrapped = wrappers[f]
        local removed = wrapped and unschedule(self, wrapped)
        -- The original may also have been queued before measurement began.
        return unschedule(self, f) or removed or false
    end

    function s.stop()
        if s.ended then return end
        s.ended = os.time()
        for _, task in ipairs(ui._task_queue) do
            local f = originals[task.action]
            if f then task.action = f end
        end
        if mt.__call == dispatch then mt.__call = call end
        if ui.schedule == enqueue then ui.schedule = prior end
        if ui.unschedule == remove then ui.unschedule = cancel end
        s.stop = nil
    end
    mt.__call, ui.schedule, ui.unschedule = dispatch, enqueue, remove
    return s
end

return Activity
