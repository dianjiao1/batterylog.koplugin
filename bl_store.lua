-- Battery log's SQLite database. Rows wait in memory and are written together,
-- and the file is closed in between (so USB storage mode can take the drive).

local SQ3 = require("lua-ljsqlite3/init")

local Store = {}
Store.__index = Store

local SAMPLE_COLUMNS = {
    "ts", "up", "reason", "mode", "batt", "charging", "charge_now", "charge_full",
    "current_now", "voltage_now", "temp", "context", "top", "doc_type", "book",
    "fl_on", "fl", "fl_max", "fl_pct", "warmth", "night", "rotation", "wifi", "bt",
    "ssh", "page_turns", "inputs", "standby_s", "suspend_s", "cpu_s", "rx_bytes",
    "tx_bytes", "load1", "mem_kb", "governor",
}
local TEXT_COLUMNS = { reason = true, mode = true, context = true, top = true,
                       doc_type = true, book = true, governor = true }
local PROC_COLUMNS = { "start_ts", "end_ts", "mode", "name", "cpu_s" }
-- charge cycles that are over, so that Analysis.cycles needn't go through everything
local CYCLE_COLUMNS = { "first", "last", "start_ts", "end_ts", "secs", "level_from", "level_to", "awake", "drop_sum", "plugged", "complete" }

-- The version of the tables, kept in the file (PRAGMA user_version). Files from
-- before 0.6 say 0. To change a table: raise this, and bring older files up to
-- date in Store:prepare. The view needs no version: it is compared as text.
local VERSION = 2 -- rebuild cycles with completeness, corrected awake time and gauge lookahead
local GAUGE_LOOKAHEAD = 20

-- A sample is the state from its time until the next one. This view pairs them
-- up: the state columns come from the first, the counters and the battery drop
-- from what happened until the second.
-- mode: awake, sleep, closed (KOReader was not running), off (recording was
-- switched off) or unknown (KOReader stopped without saying so: a crash, a
-- flat battery, USB storage mode). 0.1 wrote "exit" and then closed its
-- windows, hence the look back for an exit just before.
-- charging: also when the level rose by itself. A rise of 1% back to a level
-- seen just before is the gauge wavering, and counts as negative drain. The
-- "charging" sample is the moment of plugging in: until then nothing charged.
local USE_GAUGE = [[a.charge_now > 0 AND b.charge_now > 0 AND a.charge_full > 0
              AND abs((a.charge_now - b.charge_now) * 100.0 / a.charge_full - (a.batt - b.batt)) <= 1.5
              AND (a.charge_now <> b.charge_now OR a.batt = b.batt
                   OR EXISTS (SELECT 1 FROM samples c WHERE c.id BETWEEN a.id - 20 AND a.id + ]] .. GAUGE_LOOKAHEAD .. [[
                              AND c.charge_now <> a.charge_now
                              AND abs(c.charge_now - a.charge_now) * 100.0 / a.charge_full <= 1.5))]]

local INTERVALS = [[
CREATE VIEW intervals AS
SELECT
    a.id AS id,
    a.ts AS start_ts,
    b.ts AS end_ts,
    CASE WHEN b.reason <> 'start' AND b.up >= a.up THEN b.up - a.up ELSE b.ts - a.ts END AS secs,
    CASE WHEN b.reason <> 'start' OR a.mode IN ('closed', 'off') THEN a.mode
         WHEN EXISTS (SELECT 1 FROM samples c WHERE c.id BETWEEN a.id - 3 AND a.id - 1
                      AND c.reason = 'exit' AND abs(a.ts - c.ts) <= 10) THEN 'closed'
         ELSE 'unknown' END AS mode,
    CASE WHEN a.charging = 1 OR (b.charging = 1 AND b.reason <> 'charging') THEN 1
         WHEN b.batt <= a.batt OR a.batt IS NULL OR b.batt IS NULL THEN 0
         WHEN b.batt = a.batt + 1 AND b.reason NOT IN ('start', 'charging')
              AND EXISTS (SELECT 1 FROM samples c WHERE c.id BETWEEN a.id - 4 AND a.id - 1
                          AND c.batt = b.batt) THEN 0
         ELSE 1 END AS charging,
    a.batt AS batt_start,
    b.batt AS batt_end,
    -- The fuel gauge's finer number, unless it disagrees with the percentage.
    -- The two move a sample or so apart, so a gauge that stood still while the
    -- percentage moved is still right, and counting both would count twice. Only
    -- if it doesn't move in small steps around then either is it no use.
    CASE WHEN ]] .. USE_GAUGE .. [[
         THEN (a.charge_now - b.charge_now) * 100.0 / a.charge_full
         ELSE a.batt - b.batt END AS drop_pct,
    a.context, a.top, a.doc_type, a.book,
    a.fl_on, a.fl, a.fl_max, a.fl_pct, a.warmth, a.night, a.rotation,
    a.wifi, a.bt, a.ssh, a.temp, a.current_now, a.voltage_now,
    a.load1, a.mem_kb, a.governor,
    b.page_turns, b.inputs, b.standby_s, b.suspend_s, b.cpu_s, b.rx_bytes, b.tx_bytes,
    CASE WHEN ]] .. USE_GAUGE .. [[ THEN 1 ELSE 0 END AS used_gauge
FROM samples a JOIN samples b ON b.id = a.id + 1]]

--- on_damaged(), if given, is called when a damaged file was set aside.
function Store.new(path, use_wal, on_damaged)
    return setmetatable({ path = path, use_wal = use_wal, on_damaged = on_damaged, samples = {}, procs = {} }, Store)
end

-- A damaged file can't be written again, so recording would stop for good. If
-- err says that it is one, this renames it, for a new one to take its place.
function Store:setAside(err)
    err = tostring(err)
    if not (err:find("not a database", 1, true) or err:find("disk image is malformed", 1, true)) then return false end
    if not os.rename(self.path, self:damagedPath()) then return false end
    for _, tail in ipairs({ "-wal", "-shm", "-journal" }) do
        os.remove(self:damagedPath() .. tail) -- of one set aside before
        os.rename(self.path .. tail, self:damagedPath() .. tail)
    end
    self.ready = nil
    if self.on_damaged then self.on_damaged() end
    return true
end

function Store:damagedPath() return self.path .. ".damaged" end

function Store:hasDamaged()
    local f = io.open(self:damagedPath(), "r")
    if f then f:close() end
    return f ~= nil
end

function Store:open(again)
    local conn = SQ3.open(self.path)
    local ok, err = pcall(self.prepare, self, conn)
    if ok then return conn end
    conn:close()
    if not again and self:setAside(err) then return self:open(true) end
    error(err, 0)
end

function Store:prepare(conn)
    conn:set_busy_timeout(1000)
    if not self.ready then
        conn:exec(self.use_wal and "PRAGMA journal_mode=WAL" or "PRAGMA journal_mode=TRUNCATE")
        conn:exec("BEGIN")
        local columns = {}
        for _, name in ipairs(SAMPLE_COLUMNS) do
            columns[#columns + 1] = name .. (TEXT_COLUMNS[name] and " TEXT" or " NUMERIC")
        end
        conn:exec("CREATE TABLE IF NOT EXISTS samples (id INTEGER PRIMARY KEY AUTOINCREMENT, "
            .. table.concat(columns, ", ") .. ")")
        conn:exec("CREATE TABLE IF NOT EXISTS procs (start_ts NUMERIC, end_ts NUMERIC, "
            .. "mode TEXT, name TEXT, cpu_s NUMERIC)")
        if (tonumber(conn:rowexec("PRAGMA user_version")) or 0) < VERSION then
            conn:exec("DROP TABLE IF EXISTS cycles") -- derived data, rebuilt on demand
            conn:exec("PRAGMA user_version = " .. VERSION)
        end
        conn:exec("CREATE TABLE IF NOT EXISTS cycles (" .. table.concat(CYCLE_COLUMNS, " NUMERIC, ") .. " NUMERIC)")
        conn:exec("CREATE INDEX IF NOT EXISTS samples_ts ON samples (ts)")
        conn:exec("CREATE INDEX IF NOT EXISTS procs_end ON procs (end_ts)")
        -- only written when it changed, not at every start
        if conn:rowexec("SELECT sql FROM sqlite_master WHERE type = 'view' AND name = 'intervals'") ~= INTERVALS then
            conn:exec("DROP VIEW IF EXISTS intervals")
            conn:exec(INTERVALS)
            conn:exec("DELETE FROM cycles") -- worked out from the old one
        end
        conn:exec("COMMIT")
        self.ready = true
    end
end

local function insert(conn, table_name, columns, rows)
    if #rows == 0 then return end
    local marks = {}
    for i = 1, #columns do marks[i] = "?" end
    local stmt = conn:prepare(string.format("INSERT INTO %s (%s) VALUES (%s)",
        table_name, table.concat(columns, ", "), table.concat(marks, ", ")))
    for _, row in ipairs(rows) do
        stmt:clearbind():reset()
        for i, name in ipairs(columns) do
            if row[name] ~= nil then stmt:bind1(i, row[name]) end
        end
        stmt:step()
    end
    stmt:close()
end

-- fn(conn) in one transaction. It runs again on a new file if this one is damaged.
function Store:write(fn, again)
    local conn = self:open()
    local ok, err = pcall(function()
        conn:exec("BEGIN")
        fn(conn)
        conn:exec("COMMIT")
    end)
    if not ok then pcall(conn.exec, conn, "ROLLBACK") end
    conn:close()
    if ok then return end
    self.ready = nil -- the file may have been deleted or replaced: look again next time
    if not again and self:setAside(err) then return self:write(fn, true) end
    error(err, 0)
end

function Store:flush()
    if #self.samples + #self.procs == 0 then return end
    self:write(function(conn)
        insert(conn, "samples", SAMPLE_COLUMNS, self.samples)
        insert(conn, "procs", PROC_COLUMNS, self.procs)
    end)
    self.samples, self.procs = {}, {}
end

function Store:keepCycles(rows)
    -- Even a completed cycle can change while the gauge lookahead fills in.
    local limit = self:query("SELECT MAX(id) AS latest FROM samples")[1].latest
    if not limit then return end
    local stable = {}
    for _, row in ipairs(rows) do
        if row.last + GAUGE_LOOKAHEAD > limit then break end
        stable[#stable + 1] = row
    end
    if #stable > 0 then
        self:write(function(conn) insert(conn, "cycles", CYCLE_COLUMNS, stable) end)
    end
end

--- Calls fn(values, header) for every row of a query, one at a time. values is
-- a list with holes for NULL; numbers are Lua numbers.
function Store:each(sql, fn, again)
    pcall(self.flush, self) -- if it can't be written now, still show what's there
    local conn = self:open()
    local ok, err = pcall(function()
        local stmt = conn:prepare(sql)
        local header = {}
        local values = stmt:step({}, header)
        while values do
            for i = 1, #header do
                if type(values[i]) == "cdata" then values[i] = tonumber(values[i]) end
            end
            fn(values, header)
            values = stmt:step({})
        end
        stmt:close()
    end)
    conn:close()
    if not ok then
        self.ready = nil
        -- nothing was read from it yet, so it can start over on a new one
        if not again and tostring(err):find("not a database", 1, true) and self:setAside(err) then
            return self:each(sql, fn, true)
        end
        error(err, 0)
    end
end

--- Rows of a query as a list of { column = value }.
function Store:query(sql)
    local rows = {}
    self:each(sql, function(values, names)
        local row = {}
        for i, name in ipairs(names) do row[name] = values[i] end
        rows[#rows + 1] = row
    end)
    return rows
end

function Store:clear()
    self:write(function(conn)
        for _, name in ipairs({ "samples", "procs", "cycles" }) do conn:exec("DELETE FROM " .. name) end
    end)
    self.samples, self.procs = {}, {}
    for _, tail in ipairs({ "", "-wal", "-shm", "-journal" }) do os.remove(self:damagedPath() .. tail) end
end

function Store:removeTitles()
    self:write(function(conn)
        conn:exec("UPDATE samples SET book = NULL WHERE book IS NOT NULL")
    end)
    for _, row in ipairs(self.samples) do row.book = nil end
end

return Store
