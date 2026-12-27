-- Battery log: records what the device was doing next to its battery level, so
-- drain can be compared across brightness, Wi-Fi, screen in use and so on.
--
-- It sets no timers, so it never wakes the device or keeps it from standing by.
-- It samples when something changes (sleep, wake, charger, light, Wi-Fi, book,
-- screen) and, on a touch or button press, if the last sample is old enough.

local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local time = require("ui/time")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local Collector = require("bl_collector")
local Recorder = require("bl_recorder")
local Store = require("bl_store")

local SETTINGS_KEY = "batterylog"

local function settings()
    return G_reader_settings:readSetting(SETTINGS_KEY, {})
end

local function setting(key, default)
    local value = settings()[key]
    if value == nil then return default end
    return value
end

-- One recorder for the whole session: KOReader makes a new plugin object for
-- every book opened or closed.
local recorder
local resume_check

-- what's on the screen, the closest a KOReader plugin gets to "which app"
local function currentScreen()
    local row = { night = G_reader_settings:isTrue("night_mode") and 1 or 0,
                  rotation = Device.screen:getRotationMode() }
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    local reader = ReaderUI and ReaderUI.instance
    row.context = (reader and "reader") or (FileManager and FileManager.instance and "library") or "other"
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local name = stack[i].widget.name
        if name == "homescreen" then
            row.context = "home"
            break
        end
        if not row.top and type(name) == "string" then row.top = name end
    end
    local file = reader and reader.document and reader.document.file
    if file then
        row.doc_type = (util.getFileNameSuffix(file) or ""):lower()
        if setting("record_titles", false) then
            row.book = reader.doc_props and reader.doc_props.display_title
        end
    end
    return row
end

local broken = false

-- A fault in here must never get in the way of reading: log it once and stop.
local function record(fn, ...)
    if broken or not recorder then return end
    local ok, err = pcall(fn, recorder, ...)
    if not ok then
        broken = true
        logger.warn("batterylog: stopped recording:", err)
    end
end

local function sample(reason)
    record(Recorder.sample, reason)
end

local function env()
    return { device = Device, powerd = Device:getPowerDevice(), network = NetworkMgr }
end

local function newRecorder()
    local store = Store.new(DataStorage:getSettingsDir() .. "/batterylog.sqlite3", Device:canUseWAL())
    return Recorder.new{
        collector = Collector,
        store = store,
        env = env(),
        clock = {
            wall = os.time,
            -- runs on through sleep, and isn't moved by clock corrections
            up = function() return time.to_s(time.boottime_or_realtime_coarse()) end,
        },
        to_s = time.to_s,
        screen = currentScreen,
        track_processes = function() return setting("processes", true) end,
    }
end

local BatteryLog = WidgetContainer:extend{
    name = "batterylog",
    is_doc_only = false,
}

function BatteryLog:init()
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
    if setting("enabled", true) then self:start() end
end

function BatteryLog:start()
    if not self.hooked then -- once per object, however often recording is toggled
        UIManager.event_hook:registerWidget("InputEvent", self)
        self.hooked = true
    end
    if recorder then
        -- a book was opened or closed; let the new screen come up first
        UIManager:nextTick(sample, "screen")
    else
        recorder = newRecorder()
        sample("start")
    end
end

function BatteryLog:onInputEvent()
    if not recorder then return end
    recorder.inputs = recorder.inputs + 1 -- batches of input, a rough measure of use
    if self.poll_pending then return end
    -- look after the input has been handled, when the new screen is there
    self.poll_pending = true
    UIManager:nextTick(function()
        self.poll_pending = false
        if not recorder then return end
        record(Recorder.poll, setting("interval", 120), currentScreen().context)
    end)
end

local function countPage(self, page)
    if recorder and page and page ~= self.last_page then
        if self.last_page then recorder.page_turns = recorder.page_turns + 1 end
        self.last_page = page
    end
end

function BatteryLog:onPageUpdate(page) countPage(self, page) end
function BatteryLog:onPosUpdate(pos, page) countPage(self, page or pos) end

-- Event handlers must not return true: other plugins need the events too.
function BatteryLog:onReaderReady() sample("screen") end
function BatteryLog:onCloseDocument() sample("close") end
function BatteryLog:onFrontlightStateChanged() sample("frontlight") end
function BatteryLog:onNetworkConnected() sample("wifi") end
function BatteryLog:onNetworkDisconnected() sample("wifi") end
function BatteryLog:onCharging() sample("charging") end
function BatteryLog:onNotCharging() sample("unplugged") end

function BatteryLog:onSuspend()
    if resume_check then UIManager:unschedule(resume_check) end
    sample("suspend")
end

function BatteryLog:onResume()
    sample("resume")
    -- the light and Wi-Fi come back a moment later; the device is awake anyway
    resume_check = resume_check or function() sample("screen") end
    UIManager:unschedule(resume_check)
    UIManager:scheduleIn(3, resume_check)
end

function BatteryLog:onExit() sample("exit") end
function BatteryLog:onRestart() sample("exit") end
function BatteryLog:onPowerOff() sample("exit") end
function BatteryLog:onReboot() sample("exit") end

-- KOReader is saving its own settings (every few minutes, and before sleep)
function BatteryLog:onFlushSettings()
    record(function(r) r.store:flush() end)
end

------------------------------------------------------------ menu and actions

function BatteryLog:onDispatcherRegisterActions()
    Dispatcher:registerAction("batterylog_dashboard", {
        category = "none", event = "ShowBatteryLog", title = _("Battery log"), device = true,
    })
end

function BatteryLog:onShowBatteryLog()
    local Dashboard = require("bl_dashboard")
    -- with recording off, read what's there without starting to record
    local store = (recorder or newRecorder()).store
    local ok, err = pcall(function()
        if setting("enabled", true) then sample("tick") end
        Dashboard:show{
            store = store,
            export_dir = DataStorage:getFullDataDir() .. "/batterylog",
            device_name = Device.model,
            now = function() return Collector.read(env()) end,
        }
    end)
    if not ok then
        logger.warn("batterylog: dashboard:", err)
        UIManager:show(require("ui/widget/infomessage"):new{
            text = T(_("Battery log could not open:\n%1"), tostring(err)) })
    end
    return true
end

local function toggle(key, default)
    settings()[key] = not setting(key, default)
end

function BatteryLog:addToMainMenu(menu_items)
    local intervals = {}
    for __, seconds in ipairs({ 60, 120, 300, 600 }) do
        intervals[#intervals + 1] = {
            text = T(_("%1 min"), seconds / 60),
            checked_func = function() return setting("interval", 120) == seconds end,
            radio = true,
            callback = function() settings().interval = seconds end,
        }
    end
    menu_items.batterylog = {
        text = _("Battery log"),
        sorting_hint = "more_tools",
        sub_item_table = {
            { text = _("Dashboard"), callback = function() self:onShowBatteryLog() end },
            {
                text = _("Record"),
                checked_func = function() return setting("enabled", true) end,
                callback = function()
                    toggle("enabled", true)
                    if setting("enabled", true) then
                        recorder, broken = nil, false
                        self:start()
                    else
                        sample("exit")
                        recorder = nil
                    end
                end,
            },
            {
                text = _("Record processes"),
                checked_func = function() return setting("processes", true) end,
                callback = function() toggle("processes", true) end,
            },
            {
                text = _("Record book titles"),
                checked_func = function() return setting("record_titles", false) end,
                callback = function() toggle("record_titles", false) end,
            },
            { text = _("Longest gap between samples while in use"), sub_item_table = intervals },
            {
                text = _("Delete all recorded data"),
                keep_menu_open = true,
                callback = function()
                    UIManager:show(require("ui/widget/confirmbox"):new{
                        text = _("Delete everything Battery log has recorded?"),
                        ok_text = _("Delete"),
                        ok_callback = function()
                            local r = recorder or newRecorder()
                            r.store:clear()
                        end,
                    })
                end,
            },
        },
    }
end

return BatteryLog
