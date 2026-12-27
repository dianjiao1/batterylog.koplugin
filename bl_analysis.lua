-- Grouping the recorded intervals. Drain is always (total drop) / (total time)
-- of a group, so long intervals weigh more than short ones. Intervals that
-- involve charging are left out.

local _ = require("gettext")

local Analysis = {}

local function band(column, limits)
    local parts = { "CASE WHEN " .. column .. " IS NULL THEN '?'" }
    for __, l in ipairs(limits) do
        if l[1] then
            parts[#parts + 1] = string.format("WHEN %s <= %s THEN '%s'", column, l[1], l[2])
        else
            parts[#parts + 1] = string.format("ELSE '%s' END", l[2])
        end
    end
    return table.concat(parts, " ")
end

local function onOff(column)
    return string.format("CASE %s WHEN 1 THEN 'on' WHEN 0 THEN 'off' ELSE '?' END", column)
end

-- expr gives the group's name; names that start with a digit sort by the number
Analysis.DIMENSIONS = {
    { key = "mode", label = _("Power state"), expr = "mode" },
    { key = "brightness", label = _("Brightness"), expr = band("fl_pct", {
        { 0, "off" }, { 10, "1-10%" }, { 25, "11-25%" }, { 50, "26-50%" },
        { 75, "51-75%" }, { false, "76-100%" } }) },
    { key = "warmth", label = _("Warmth"), expr = band("warmth", {
        { 0, "0%" }, { 33, "1-33%" }, { 66, "34-66%" }, { false, "67-100%" } }) },
    { key = "wifi", label = _("Wi-Fi"),
      expr = "CASE wifi WHEN 0 THEN 'off' WHEN 1 THEN 'on' WHEN 2 THEN 'connected' ELSE '?' END" },
    { key = "bluetooth", label = _("Bluetooth"), expr = onOff("bt") },
    { key = "context", label = _("Screen in use"), expr = "COALESCE(context, '?')" },
    { key = "doc_type", label = _("Book format"), expr = "COALESCE(doc_type, 'no book')" },
    { key = "book", label = _("Book"), expr = "COALESCE(book, '?')" },
    { key = "pace", label = _("Page turns per hour"),
      expr = band("(page_turns * 3600.0 / secs)", {
        { 0, "0" }, { 30, "1-30" }, { 60, "31-60" }, { 120, "61-120" }, { false, "121+" } }) },
    { key = "night", label = _("Night mode"), expr = onOff("night") },
    { key = "ssh", label = _("SSH server"), expr = onOff("ssh") },
    { key = "temp", label = _("Battery temperature"), expr = band("temp", {
        { 15, "15 C or less" }, { 25, "16-25 C" }, { 32, "26-32 C" }, { false, "over 32 C" } }) },
    { key = "day", label = _("Day"),
      expr = "date(start_ts, 'unixepoch', 'localtime')" },
    { key = "hour", label = _("Hour of day"),
      expr = "strftime('%H', start_ts, 'unixepoch', 'localtime')" },
}

local by_key = {}
for __, d in ipairs(Analysis.DIMENSIONS) do by_key[d.key] = d end

function Analysis.dimension(key) return by_key[key] end

local function quote(s) return "'" .. tostring(s):gsub("'", "''") .. "'" end

local function where(opts)
    local conds = { "charging = 0", "secs > 0", "secs < 1209600", "drop_pct IS NOT NULL" }
    if opts.since then
        conds[#conds + 1] = "start_ts >= " .. math.floor(opts.since)
    end
    for key, value in pairs(opts.filters or {}) do
        conds[#conds + 1] = string.format("(%s) = %s", by_key[key].expr, quote(value))
    end
    return table.concat(conds, " AND ")
end

local function sortKey(name)
    if name == "off" or name == "no book" then return -1, name end
    return tonumber(name:match("^over (%d+)") or name:match("^%d+")) or math.huge, name
end

--- opts: by (list of one or two dimension keys), filters { key = group name },
--  since (unix time). Returns { { names, secs, drop, rate, turns, n, solid } }.
function Analysis.group(store, opts)
    local select, group = {}, {}
    for i, key in ipairs(opts.by) do
        select[#select + 1] = string.format("%s AS g%d", by_key[key].expr, i)
        group[#group + 1] = "g" .. i
    end
    local rows = store:query(string.format([[
        SELECT %s, SUM(secs) AS secs, SUM(drop_pct) AS drop_sum,
               SUM(page_turns) AS turns, COUNT(*) AS n
        FROM intervals WHERE %s GROUP BY %s]],
        table.concat(select, ", "), where(opts), table.concat(group, ", ")))
    local result = {}
    for __, r in ipairs(rows) do
        if r.secs >= 60 then -- a few seconds of something say nothing
        local names = {}
        for i = 1, #opts.by do names[i] = tostring(r["g" .. i]) end
        result[#result + 1] = {
            names = names, secs = r.secs, drop = r.drop_sum, n = r.n, turns = r.turns or 0,
            rate = r.drop_sum * 3600 / r.secs,
            -- enough to mean something: the level is read in whole percent
            solid = r.secs >= 3600 and r.drop_sum >= 3,
        }
        end
    end
    table.sort(result, function(a, b)
        for i = 1, #opts.by do
            local x, xs = sortKey(a.names[i])
            local y, ys = sortKey(b.names[i])
            if x ~= y then return x < y end
            if xs ~= ys then return xs < ys end
        end
        return false
    end)
    return result
end

--- Totals per mode: { awake = { secs, drop, rate }, sleep = ..., closed = ... }
function Analysis.totals(store, since)
    local totals = {}
    for __, g in ipairs(Analysis.group(store, { by = { "mode" }, since = since })) do
        totals[g.names[1]] = g
    end
    return totals
end

--- Battery level over time, for the chart.
function Analysis.levels(store, since)
    return store:query(string.format(
        "SELECT ts, batt, mode, charging, reason FROM samples "
        .. "WHERE ts >= %d AND batt IS NOT NULL ORDER BY id", math.floor(since)))
end

--- CPU seconds per hour of each process, awake and asleep.
function Analysis.processes(store, since)
    local rows = store:query(string.format([[
        SELECT mode, name, SUM(cpu_s) AS cpu_s FROM procs
        WHERE end_ts >= %d GROUP BY mode, name ORDER BY cpu_s DESC]], math.floor(since)))
    local spans = store:query(string.format([[
        SELECT mode, SUM(secs) AS secs FROM
            (SELECT mode, end_ts - start_ts AS secs FROM procs
             WHERE end_ts >= %d GROUP BY mode, start_ts, end_ts)
        GROUP BY mode]], math.floor(since)))
    local secs = {}
    for __, s in ipairs(spans) do secs[s.mode] = s.secs end
    local result = { awake = {}, sleep = {} }
    for __, r in ipairs(rows) do
        if result[r.mode] and secs[r.mode] and secs[r.mode] > 0 then
            table.insert(result[r.mode], {
                name = r.name, cpu_s = r.cpu_s, per_hour = r.cpu_s * 3600 / secs[r.mode],
            })
        end
    end
    return result, secs
end

------------------------------------------------------------ CSV export

local function csvValue(v)
    if v == nil then return "" end
    if type(v) == "number" then
        if v == math.floor(v) then return string.format("%.0f", v) end
        return (string.format("%.4f", v):gsub("0+$", ""))
    end
    v = tostring(v)
    if v:find('[",\r\n]') then v = '"' .. v:gsub('"', '""') .. '"' end
    return v
end

local function writeCsv(path, rows, header, extra_name, extra_value)
    local f = assert(io.open(path, "w"))
    local names = { extra_name }
    for i, h in ipairs(header) do names[i + 1] = h end
    f:write(table.concat(names, ","), "\n")
    for __, row in ipairs(rows) do
        local out = { csvValue(extra_value) }
        for i, h in ipairs(header) do out[i + 1] = csvValue(row[h]) end
        f:write(table.concat(out, ","), "\n")
    end
    f:close()
end

--- Writes intervals.csv, samples.csv and processes.csv into dir.
function Analysis.export(store, dir, device_name)
    local counts = {}
    for __, t in ipairs({
        { "intervals", "SELECT * FROM intervals ORDER BY id" },
        { "samples", "SELECT * FROM samples ORDER BY id" },
        { "processes", "SELECT * FROM procs ORDER BY end_ts, cpu_s DESC" },
    }) do
        local rows, header = store:query(t[2])
        if #header == 0 then -- no rows: still write the column names
            local table_name = t[1] == "processes" and "procs" or t[1]
            for __, c in ipairs(store:query("PRAGMA table_info(" .. table_name .. ")")) do
                header[#header + 1] = c.name
            end
        end
        writeCsv(dir .. "/" .. t[1] .. ".csv", rows, header, "device", device_name)
        counts[t[1]] = #rows
    end
    return counts
end

return Analysis
