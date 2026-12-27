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

Store.SAMPLE_COLUMNS = SAMPLE_COLUMNS

-- A sample is the state from its time until the next one. This view pairs them
-- up: the state columns come from the first, the counters and the battery drop
-- from what happened until the second.
local INTERVALS = [[
CREATE VIEW intervals AS
SELECT
    a.id AS id,
    a.ts AS start_ts,
    b.ts AS end_ts,
    CASE WHEN b.reason <> 'start' AND b.up >= a.up THEN b.up - a.up ELSE b.ts - a.ts END AS secs,
    CASE WHEN b.reason = 'start' THEN 'closed' ELSE a.mode END AS mode,
    CASE WHEN a.charging = 1 OR b.charging = 1 OR b.batt > a.batt THEN 1 ELSE 0 END AS charging,
    a.batt AS batt_start,
    b.batt AS batt_end,
    -- the fuel gauge's finer number, unless it disagrees with the percentage
    -- or stood still while the percentage moved
    CASE WHEN a.charge_now > 0 AND b.charge_now > 0 AND a.charge_full > 0
              AND (a.charge_now <> b.charge_now OR a.batt = b.batt)
              AND abs((a.charge_now - b.charge_now) * 100.0 / a.charge_full - (a.batt - b.batt)) <= 1.5
         THEN (a.charge_now - b.charge_now) * 100.0 / a.charge_full
         ELSE a.batt - b.batt END AS drop_pct,
    a.context, a.top, a.doc_type, a.book,
    a.fl_on, a.fl, a.fl_max, a.fl_pct, a.warmth, a.night, a.rotation,
    a.wifi, a.bt, a.ssh, a.temp, a.current_now, a.voltage_now,
    a.load1, a.mem_kb, a.governor,
    b.page_turns, b.inputs, b.standby_s, b.suspend_s, b.cpu_s, b.rx_bytes, b.tx_bytes
FROM samples a JOIN samples b ON b.id = a.id + 1
]]

function Store.new(path, use_wal)
    return setmetatable({ path = path, use_wal = use_wal, samples = {}, procs = {} }, Store)
end

function Store:open()
    local conn = SQ3.open(self.path)
    conn:set_busy_timeout(1000)
    if not self.ready then
        conn:exec(self.use_wal and "PRAGMA journal_mode=WAL" or "PRAGMA journal_mode=TRUNCATE")
        local columns = {}
        for _, name in ipairs(SAMPLE_COLUMNS) do
            columns[#columns + 1] = name .. (TEXT_COLUMNS[name] and " TEXT" or " NUMERIC")
        end
        conn:exec("CREATE TABLE IF NOT EXISTS samples (id INTEGER PRIMARY KEY AUTOINCREMENT, "
            .. table.concat(columns, ", ") .. ")")
        conn:exec("CREATE TABLE IF NOT EXISTS procs (start_ts NUMERIC, end_ts NUMERIC, "
            .. "mode TEXT, name TEXT, cpu_s NUMERIC)")
        conn:exec("CREATE INDEX IF NOT EXISTS samples_ts ON samples (ts)")
        conn:exec("DROP VIEW IF EXISTS intervals")
        conn:exec(INTERVALS)
        self.ready = true
    end
    return conn
end

function Store:pending()
    return #self.samples + #self.procs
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

function Store:flush()
    if self:pending() == 0 then return end
    local conn = self:open()
    local ok, err = pcall(function()
        conn:exec("BEGIN")
        insert(conn, "samples", SAMPLE_COLUMNS, self.samples)
        insert(conn, "procs", PROC_COLUMNS, self.procs)
        conn:exec("COMMIT")
    end)
    if not ok then pcall(conn.exec, conn, "ROLLBACK") end
    conn:close()
    if not ok then error(err) end
    self.samples, self.procs = {}, {}
end

--- Rows of a query as a list of { column = value }, numbers as Lua numbers.
function Store:query(sql)
    self:flush()
    local conn = self:open()
    local ok, result = pcall(function()
        local stmt = conn:prepare(sql)
        local rows, header = {}, {}
        local values = stmt:step({}, header)
        while values do
            local row = {}
            for i, name in ipairs(header) do
                local v = values[i]
                if type(v) == "cdata" then v = tonumber(v) end
                row[name] = v
            end
            rows[#rows + 1] = row
            values = stmt:step({})
        end
        stmt:close()
        return { rows = rows, header = header }
    end)
    conn:close()
    if not ok then error(result) end
    return result.rows, result.header
end

function Store:clear()
    self.samples, self.procs = {}, {}
    local conn = self:open()
    conn:exec("DELETE FROM samples")
    conn:exec("DELETE FROM procs")
    conn:close()
end

return Store
