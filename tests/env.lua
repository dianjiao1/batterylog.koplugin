-- Lets Battery log run in plain LuaJIT, without KOReader: the real plugin files
-- on the system's SQLite, with stand-ins for KOReader's modules. What the pages
-- draw is written to a list instead of a screen.

local ffi = require("ffi")
local Env = { now = 1790000000, w = 1072, h = 1448, drawn = {}, steps = 0, stack = {} }

------------------------------------------------------------ SQLite, as lua-ljsqlite3 has it

ffi.cdef[[
typedef struct sqlite3 sqlite3; typedef struct sqlite3_stmt sqlite3_stmt;
int setenv(const char*, const char*, int); void tzset(void);
int sqlite3_open(const char*, sqlite3**); int sqlite3_close(sqlite3*);
const char* sqlite3_errmsg(sqlite3*);
int sqlite3_exec(sqlite3*, const char*, void*, void*, char**);
int sqlite3_prepare_v2(sqlite3*, const char*, int, sqlite3_stmt**, const char**);
int sqlite3_step(sqlite3_stmt*); int sqlite3_finalize(sqlite3_stmt*);
int sqlite3_reset(sqlite3_stmt*); int sqlite3_clear_bindings(sqlite3_stmt*);
int sqlite3_stmt_status(sqlite3_stmt*, int, int);
int sqlite3_column_count(sqlite3_stmt*); int sqlite3_column_type(sqlite3_stmt*, int);
const char* sqlite3_column_name(sqlite3_stmt*, int);
double sqlite3_column_double(sqlite3_stmt*, int); int64_t sqlite3_column_int64(sqlite3_stmt*, int); const char* sqlite3_column_text(sqlite3_stmt*, int);
int sqlite3_bind_double(sqlite3_stmt*, int, double);
int sqlite3_bind_text(sqlite3_stmt*, int, const char*, int, intptr_t);
]]
local ok, C = pcall(ffi.load, "sqlite3")
if not ok then C = ffi.load("libsqlite3.so.0") end

-- the same days and nights wherever the tests run
ffi.C.setenv("TZ", "UTC", 1)
ffi.C.tzset()

local Conn, Stmt = {}, {}
Conn.__index, Stmt.__index = Conn, Stmt
local function check(conn, code) if code ~= 0 then error(ffi.string(C.sqlite3_errmsg(conn.db)), 0) end end
function Conn:set_busy_timeout() end
function Conn:close() C.sqlite3_close(self.db) end
function Conn:exec(sql)
    if sql:match("^CREATE VIEW") then Env.views_made = (Env.views_made or 0) + 1 end
    check(self, C.sqlite3_exec(self.db, sql, nil, nil, nil))
end
function Conn:prepare(sql)
    local s = ffi.new("sqlite3_stmt*[1]")
    check(self, C.sqlite3_prepare_v2(self.db, sql, -1, s, nil))
    return setmetatable({ s = s[0], conn = self }, Stmt)
end
function Conn:rowexec(sql)
    local stmt = self:prepare(sql)
    local row = stmt:step({})
    stmt:close()
    if row then return unpack(row) end
end
function Stmt:step(row, header)
    local code = C.sqlite3_step(self.s)
    if code == 101 then return nil end
    if code ~= 100 then check(self.conn, code) end
    row = row or {}
    for i = 1, C.sqlite3_column_count(self.s) do
        if header then header[i] = ffi.string(C.sqlite3_column_name(self.s, i - 1)) end
        local kind = C.sqlite3_column_type(self.s, i - 1)
        if kind == 3 then row[i] = ffi.string(C.sqlite3_column_text(self.s, i - 1))
        elseif kind == 1 then row[i] = C.sqlite3_column_int64(self.s, i - 1) -- not a Lua number there either
        elseif kind ~= 5 then row[i] = C.sqlite3_column_double(self.s, i - 1) end
    end
    return row
end
-- counts the work SQLite did: unlike time, the same on every computer and run
function Stmt:close()
    Env.steps = Env.steps + C.sqlite3_stmt_status(self.s, 4, 0)
    C.sqlite3_finalize(self.s)
end
function Stmt:reset() C.sqlite3_reset(self.s) return self end
function Stmt:clearbind() C.sqlite3_clear_bindings(self.s) return self end
function Stmt:bind1(i, v)
    if type(v) == "string" then C.sqlite3_bind_text(self.s, i, v, #v, -1)
    else C.sqlite3_bind_double(self.s, i, v) end
end

------------------------------------------------------------ KOReader's modules

local function provide(name, value) package.preload[name] = function() return value end end

provide("lua-ljsqlite3/init", { open = function(path)
    if Env.locked then error("database is locked", 0) end
    local db = ffi.new("sqlite3*[1]")
    assert(C.sqlite3_open(path, db) == 0)
    return setmetatable({ db = db[0] }, Conn)
end })

local real_time = os.time
os.time = function(t) if t then return real_time(t) end return Env.now end

local saved = {}
G_reader_settings = { isTrue = function() return false end, readSetting = function(_, key, default)
    if saved[key] == nil then saved[key] = default end
    return saved[key]
end }
Env.saved = saved
provide("gettext", setmetatable({}, { __call = function(_, s) return s end }))
provide("ffi/util", { template = function(s, ...)
    local args = { ... }
    return (s:gsub("%%(%d)", function(n) return tostring(args[tonumber(n)]) end))
end })
provide("datetime", { secondsToHour = function(ts) return os.date("%H:%M", ts) end })
provide("device", { screen = {
    getWidth = function() return Env.w end, getHeight = function() return Env.h end,
    getDPI = function() return 300 end, scaleBySize = function(_, n) return math.floor(n * 1.8 + 0.5) end,
    getRotationMode = function() return 0 end,
}, isTouchDevice = function() return true end, hasKeys = function() return false end,
    model = "test", isKobo = function() return false end, canUseWAL = function() return false end,
    canStandby = function() return false end,
    hasFrontlight = function() return true end, hasNaturalLight = function() return false end,
    getPowerDevice = function()
        return { fl_intensity = 12, fl_max = 24, isFrontlightOn = function() return true end,
                 getCapacityHW = function() return 70 end, isCharging = function() return false end,
                 isCharged = function() return false end }
    end })
-- for main.lua
provide("datastorage", { getSettingsDir = function() return Env.dir end, getFullDataDir = function() return Env.dir end })
provide("dispatcher", { registerAction = function() end })
provide("ui/network/manager", { isWifiOn = function() return true end, isConnected = function() return true end })
provide("util", { getFileNameSuffix = function(file) return file:match("%.(%w+)$") end })
local plain = { new = function(_, t) return t end }
provide("ui/geometry", plain)
provide("ui/gesturerange", plain)
provide("logger", { warn = function(...) error(table.concat({ ... }, " "), 0) end })
for _, kind in ipairs({ "buttondialog", "confirmbox", "infomessage", "datetimewidget" }) do
    provide("ui/widget/" .. kind, { new = function(_, t)
        t.kind = kind
        if kind == "buttondialog" then
            t.movable = { {} }
            function t:getButtonById(id)
                for _, row in ipairs(self.buttons) do
                    for _, b in ipairs(row) do if b.id == id then return { onFocus = function() end } end end
                end
            end
        end
        return t
    end })
end
local Container = {}
Container.__index = Container
function Container:extend(t)
    t.__index, t.new, t.extend = t, Container.new, Container.extend
    return setmetatable(t, self)
end
function Container:new(t)
    t = setmetatable(t or {}, self)
    t.ges_events, t.key_events = {}, {}
    if t.init then t:init() end
    return t
end
provide("ui/widget/container/inputcontainer", Container)
provide("ui/widget/container/widgetcontainer", Container)

-- what a page itself listens to, wherever on it the touch was
function Container:onGesture(ges)
    local handler = ({ tap = "onTapPage", swipe = "onSwipe" })[ges.ges]
    return handler and self[handler](self, nil, ges) or nil
end

local clock = 0 -- a second later each time, so that no tap comes too soon
provide("ui/time", { now = function() clock = clock + 1000 return clock end, ms = function(n) return n end,
    boottime_or_realtime_coarse = function() return Env.now end, to_s = function(t) return t end })
provide("ui/uimanager", {
    _window_stack = {}, event_hook = { registerWidget = function() end },
    unschedule = function(_, fn) if Env.later == fn then Env.later = nil end end,
    scheduleIn = function(_, _secs, fn) Env.later = fn end,
    show = function(_, w)
        if w.onShow then
            table.insert(Env.stack, w)
            w:onShow()
        else Env.dialog = w end
    end,
    close = function(_, w)
        if w == Env.dialog then Env.dialog = nil return end
        for i = #Env.stack, 1, -1 do
            if Env.stack[i] == w then table.remove(Env.stack, i) end
        end
        if w.onCloseWidget then w:onCloseWidget() end
    end,
    setDirty = function(_, _w, mode) Env.refresh = mode end,
    -- at once, unless a test collects them in Env.ticks to run them later
    nextTick = function(_, fn)
        if Env.ticks then table.insert(Env.ticks, fn) else fn() end
    end,
})

-- for the collector: a real folder stands in for the device's / (Collector.root)
provide("libs/libkoreader-lfs", { mkdir = function() end, attributes = function() end, dir = function(path)
    local p = io.popen("ls '" .. path .. "' 2>/dev/null")
    local names = p:read("*a")
    p:close()
    return names:gmatch("[^\n]+")
end })

------------------------------------------------------------ drawing

local function note(what, text, x, y) table.insert(Env.drawn, { what = what, text = text, x = x, y = y }) end

provide("ui/widget/textboxwidget", { new = function(_, t)
    local lines = 0
    for line in (t.text .. "\n"):gmatch("(.-)\n") do lines = lines + math.max(1, math.ceil(#line * 14 / t.width)) end
    return { getSize = function() return { w = t.width, h = lines * 34 } end,
             free = function() end, paintTo = function(_, _bb, x, y) note("text", t.text, x, y) end }
end })

local FACES = { huge = 1, figure = 1, compact = 1, row = 1, title = 1, normal = 1, small = 1, caption = 1 }
local Draw = { bold = {}, face = setmetatable({}, { __index = function(_, k)
    assert(FACES[k], "no such face: " .. tostring(k))
    return k
end }) }
function Draw.setLarge(large) Draw.large = large == true end
function Draw.px(n) return math.floor(n * 1.8 + 0.5) end
function Draw.mm(n) return math.ceil(n * 300 / 25.4) end
for _, name in ipairs({ "across", "down", "dots", "invert", "warning", "free" }) do Draw[name] = function() end end
local HERE = arg[0]:match("^(.*/)") or "./"
function Draw.icon(_bb, _x, _y, name)
    local f = assert(io.open(HERE .. "../icons/" .. tostring(name) .. ".svg"))
    f:close()
end
function Draw.fill(_bb, x, y, w, h, style)
    assert(w == w and h == h and x == x, "a bar without a size")
    note("fill", style, x, y)
    return Env.color
end
function Draw.text(bb, x, y, text, opts)
    assert(not (opts and opts.face) or FACES[opts.face], "no such face")
    if bb then note("text", assert(text), x, y) end
    return { w = math.min(#text * 16, opts and opts.max or math.huge), h = 36 }
end
function Draw.measure(text, opts) return Draw.text(nil, 0, 0, text, opts) end
function Draw.caption(bb, x, y, text, opts)
    if bb then note("text", assert(text), x, y) end
    return math.min(#text * 13, opts and opts.max or math.huge)
end
package.preload["batterylog/draw"] = function() return Draw end
local canvas = setmetatable({}, { __index = function() return function() end end })

--- Paints the page on top; returns all its text, a line for each piece.
function Env.paint()
    Env.drawn = {}
    local page = Env.stack[#Env.stack]
    page:paintTo(canvas, 0, 0)
    local text = {}
    for _, d in ipairs(Env.drawn) do if d.what == "text" then text[#text + 1] = d.text end end
    return table.concat(text, "\n"), page
end

--- Calls fn as if the device were in that time zone.
function Env.inZone(zone, fn)
    ffi.C.setenv("TZ", zone, 1)
    ffi.C.tzset()
    local ok, err = pcall(fn)
    ffi.C.setenv("TZ", "UTC", 1)
    ffi.C.tzset()
    if not ok then error(zone .. ": " .. tostring(err), 0) end
end

function Env.closeAll()
    Env.dialog = nil
    while #Env.stack > 0 do Env.stack[#Env.stack]:onClose() end
end

return Env
