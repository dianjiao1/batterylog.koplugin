local Activity = require("batterylog/activity")
local Dashboard = require("batterylog/dashboard")
local Block = require("batterylog/page").Block
local _ = require("batterylog/gettext")
local T = require("ffi/util").template

local Plugins = {}
local session

local function start()
    local loaded = require("pluginloader").loaded_plugins
    local plugin = loaded and loaded.batterylog
    return Activity.start(require("ui/uimanager"), plugin and plugin.onPageUpdate)
end

local function results(blocks, s)
    local rows, total = {}, 0
    for name, r in pairs(s.stats) do
        total = total + r.cpu
        rows[#rows + 1] = { name = name, cpu = r.cpu, events = r.events, callbacks = r.callbacks }
    end
    local timed = s.timed and total > 0
    table.sort(rows, function(a, b)
        local x = timed and a.cpu or a.events + a.callbacks
        local y = timed and b.cpu or b.events + b.callbacks
        if x == y then return a.name < b.name end
        return x > y
    end)
    if not s.timed then
        blocks[#blocks + 1] = Block.text(_("CPU timing unavailable. Showing call counts only."))
    end
    if #rows == 0 then
        blocks[#blocks + 1] = Block.text(_("No plugin calls captured yet."))
        return
    end
    blocks[#blocks + 1] = Block.band(_("Plugin"), timed and _("Share of measured plugin CPU") or _("Calls"))
    for __, r in ipairs(rows) do
        local sub = T(_("Events %1   ·   Callbacks %2"), r.events, r.callbacks)
        if timed then sub = sub .. T(_("   ·   %1 ms"), string.format("%.2f", r.cpu / 1e6)) end
        blocks[#blocks + 1] = Block.row{ text = r.name, sub = sub,
            figure = timed and string.format("%.1f", 100 * r.cpu / total) or tostring(r.events + r.callbacks),
            unit = timed and "%" or "" }
    end
end

function Plugins.show()
    local failed
    return Dashboard.open(function()
        local s, blocks = session, {}
        local running = s and not s.ended
        if running then
            blocks[#blocks + 1] = Block.row{ text = _("Stop measuring"), tap = function(page)
                s.stop()
                page:rebuild()
            end }
            blocks[#blocks + 1] = Block.row{ text = _("Refresh"), tap = function(page) page:rebuild() end }
        else
            blocks[#blocks + 1] = Block.row{ text = s and _("Start new session") or _("Start measuring"),
                sub = s and _("Replaces these results.") or _("Read normally, then return here to stop."),
                tap = function(page)
                    local ok, next_session = pcall(start)
                    failed = not (ok and next_session)
                    if not failed then session = next_session end
                    page:rebuild()
                end }
            if s then
                blocks[#blocks + 1] = Block.row{ text = _("Clear results"), tap = function(page)
                    session = nil
                    page:rebuild()
                end }
            end
        end
        if failed then blocks[#blocks + 1] = Block.text(_("Cannot measure plugins on this KOReader version.")) end
        blocks[#blocks + 1] = Block.text(_("CPU shares cover measured plugin events and scheduled callbacks only. Battery use per plugin is unknown."), { face = "small" })
        if s then results(blocks, s) end
        blocks[#blocks + 1] = Block.text(_("Measuring adds work until you stop. Results stay in memory until KOReader restarts."), { face = "small" })
        local subtitle
        if s then
            local secs = math.max(0, (s.ended or os.time()) - s.started)
            subtitle = T(running and _("Measuring · %1") or _("Stopped · %1"),
                string.format("%d:%02d:%02d", math.floor(secs / 3600), math.floor(secs / 60) % 60, secs % 60))
        end
        return { title = _("Plugin activity"), subtitle = subtitle, blocks = blocks }
    end)
end

return Plugins
