-- Battery log: records what the device was doing next to its battery level, so
-- drain can be compared across brightness, Wi-Fi, screen in use and so on.
--
-- It sets no repeating timers, so it never wakes the device or keeps it from standing by.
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
local _ = require("bl_gettext")
local T = require("ffi/util").template

local Collector = require("bl_collector")
local Recorder = require("bl_recorder")
local Store = require("bl_store")

local SETTINGS_KEY = "batterylog"

local function settings()
    return G_reader_settings:readSetting(SETTINGS_KEY, {})
end

local DEFAULTS = { enabled = true, processes = true, interval = 120, record_titles = false }

local function setting(key)
    local value = settings()[key]
    if value == nil then return DEFAULTS[key] end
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
        -- SimpleUI can keep its home screen hidden below the book
        if name == "homescreen" and not stack[i].widget._parked then
            row.context = "home"
            break
        end
        if not row.top and type(name) == "string" then row.top = name end
        if name == "ReaderUI" then break end
    end
    local file = reader and reader.document and reader.document.file
    if file then
        row.doc_type = (util.getFileNameSuffix(file) or ""):lower()
        if setting("record_titles") then
            row.book = reader.doc_props and reader.doc_props.display_title
        end
    end
    return row
end

local MAX_FAULTS = 3
local faults, fault = 0, nil -- in a row, and the last one

-- A fault in here must never get in the way of reading: give up after a few in
-- a row. (A database that can't be written is no fault: see Recorder:flush.)
local function record(fn, ...)
    if faults >= MAX_FAULTS or not recorder then return end
    local ok, err = pcall(fn, recorder, ...)
    if ok then
        faults, fault = 0, nil
    else
        faults, fault = faults + 1, tostring(err)
        logger.warn("batterylog:", faults >= MAX_FAULTS and "stopped recording:" or "could not record:", err)
    end
end

local function sample(reason)
    record(Recorder.sample, reason)
end

local function env()
    return { device = Device, powerd = Device:getPowerDevice(), network = NetworkMgr }
end

local store -- keeps rows that couldn't be written yet, also while recording is off

local function getStore()
    store = store or Store.new(DataStorage:getSettingsDir() .. "/batterylog.sqlite3", Device:canUseWAL(),
        function() settings().damaged = true end) -- to say so when Battery log is next opened
    return store
end

local function newRecorder()
    return Recorder.new{
        collector = Collector,
        store = getStore(),
        env = env(),
        clock = {
            wall = os.time,
            -- runs on through sleep, and isn't moved by clock corrections
            up = function() return time.to_s(time.boottime_or_realtime_coarse()) end,
        },
        to_s = time.to_s,
        screen = currentScreen,
        track_processes = function() return setting("processes") end,
    }
end

local BatteryLog = WidgetContainer:extend{
    name = "batterylog",
    is_doc_only = false,
}

function BatteryLog:init()
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
    if setting("enabled") then self:start() end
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
        record(function(r) r:poll(setting("interval"), currentScreen().context) end)
    end)
end

local function countPage(self, page)
    if not page or page == self.last_page then return end
    if self.last_page then
        if recorder then recorder.page_turns = recorder.page_turns + 1 end
        local Pages = package.loaded["bl_page"]
        if Pages then Pages.bookMoved() end
    end
    self.last_page = page
end

function BatteryLog:onPageUpdate(page) countPage(self, page) end
function BatteryLog:onPosUpdate(pos, page) countPage(self, page or pos) end

-- the book or file browser this object belongs to is closing
function BatteryLog:onCloseWidget()
    local Pages = package.loaded["bl_page"]
    if Pages then Pages.belowClosed() end
end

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
    record(Recorder.flush)
end

------------------------------------------------------------ menu and actions

function BatteryLog:onDispatcherRegisterActions()
    Dispatcher:registerAction("batterylog_dashboard", {
        category = "none", event = "ShowBatteryLog", title = _("Battery log"), device = true,
    })
end

function BatteryLog:onShowBatteryLog()
    local Dashboard = require("bl_dashboard")
    local ok, err = pcall(function()
        if setting("enabled") then sample("tick") end
        Dashboard:show{
            store = getStore(), -- also with recording off
            prefs = settings(),
            export_dir = DataStorage:getFullDataDir() .. "/batterylog",
            device_name = Device.model,
            now = function() return Collector.read(env()) end,
            setProcesses = function(on) self:setProcesses(on) end,
            status = function() return self:status() end,
            setRecording = function(on) self:setRecording(on) end,
        }
        if settings().damaged then
            settings().damaged = nil
            UIManager:show(require("ui/widget/infomessage"):new{
                text = _("The file with your records was damaged, so Battery log has started a new one.\n\n"
                    .. "The old one is kept in koreader/settings, as batterylog.sqlite3.damaged.") })
        end
    end)
    if not ok then
        logger.warn("batterylog: dashboard:", err)
        UIManager:show(require("ui/widget/infomessage"):new{
            text = T(_("Battery log could not open:\n%1"), tostring(err)) })
    end
    return true
end

--- { enabled, processes, error (nil if all is well), stopped (it won't try again by itself) }
function BatteryLog:status()
    return { enabled = setting("enabled"), processes = setting("processes"), stopped = faults >= MAX_FAULTS,
             error = fault or (recorder and #store.samples > 0 and recorder.write_error) or nil }
end

function BatteryLog:setRecording(on)
    if on and recorder and faults < MAX_FAULTS then return end
    if recorder then sample("off") end
    settings().enabled = on
    recorder, faults, fault = nil, 0, nil
    if on then self:start() end
end

function BatteryLog:setProcesses(on)
    if setting("processes") == on then return end
    settings().processes = on
    record(Recorder.resetProcesses)
end

local function toggle(key)
    settings()[key] = not setting(key)
end

function BatteryLog:addToMainMenu(menu_items)
    local intervals = {}
    for __, seconds in ipairs({ 60, 120, 300, 600 }) do
        intervals[#intervals + 1] = {
            text = T(_("%1 min"), seconds / 60),
            checked_func = function() return setting("interval") == seconds end,
            radio = true,
            callback = function() settings().interval = seconds end,
        }
    end
    menu_items.batterylog = {
        text = _("Battery log"),
        sorting_hint = "tools",
        sub_item_table = {
            { text = _("Open Battery log"), callback = function() self:onShowBatteryLog() end },
            {
                text_func = function()
                    local status = self:status()
                    return status.enabled and status.error and _("Keep recording (having trouble: open Battery log)")
                        or _("Keep recording")
                end,
                checked_func = function() return setting("enabled") end,
                callback = function(touchmenu)
                    if not setting("enabled") then return self:setRecording(true) end
                    UIManager:show(require("ui/widget/confirmbox"):new{
                        text = _("Stop recording? What the battery does from now on will be missing from Battery log. "
                            .. "What is already recorded stays."),
                        ok_text = _("Stop recording"),
                        ok_callback = function()
                            self:setRecording(false)
                            if touchmenu then touchmenu:updateItems() end
                        end,
                    })
                end,
            },
            {
                text = _("Record background processes"),
                checked_func = function() return setting("processes") end,
                callback = function() self:setProcesses(not setting("processes")) end,
            },
            {
                text = _("Record book titles"),
                checked_func = function() return setting("record_titles") end,
                callback = function()
                    toggle("record_titles")
                    if not setting("record_titles") then
                        UIManager:show(require("ui/widget/infomessage"):new{
                            text = _("Previously recorded titles remain in the log. Choose Remove recorded book titles to delete them."),
                        })
                    end
                end,
            },
            {
                text = _("Remove recorded book titles"),
                callback = function()
                    UIManager:show(require("ui/widget/confirmbox"):new{
                        text = _("Remove all book titles from the current log? This cannot be undone. Other data, recording settings, damaged copies and exported files stay unchanged."),
                        ok_text = _("Remove titles"),
                        ok_callback = function()
                            require("bl_page").guard(function()
                                getStore():removeTitles()
                                UIManager:show(require("ui/widget/infomessage"):new{
                                    text = _("Book titles removed from the current log."),
                                })
                            end)
                        end,
                    })
                end,
            },
            { text = _("Check the battery every (while in use)"), sub_item_table = intervals },
            {
                text = _("Delete all recorded data"),
                keep_menu_open = true,
                callback = function()
                    -- deleting is also the way out when the records can't be read
                    local ok, first = pcall(require("bl_analysis").firstTime, getStore())
                    local InfoMessage = require("ui/widget/infomessage")
                    if ok and not first and not getStore():hasDamaged() then
                        UIManager:show(InfoMessage:new{ text = _("Nothing has been recorded yet.") })
                        return
                    end
                    UIManager:show(require("ui/widget/confirmbox"):new{
                        text = (ok and first and T(_("Delete everything recorded since %1? This can't be undone.\n\n"
                            .. "To keep a copy, first choose Save CSV files on Battery log's Advanced page."),
                            require("bl_text").shortDate(first) .. os.date(" %Y", first))
                            or _("Delete everything recorded? This can't be undone."))
                            .. "\n\n" .. _("Exported files will not be deleted."),
                        ok_text = _("Delete all records"),
                        ok_callback = function()
                            require("bl_page").guard(function()
                                getStore():clear()
                                settings().damaged = nil
                                UIManager:show(InfoMessage:new{ text = _("All records deleted.") })
                            end)
                        end,
                    })
                end,
            },
        },
    }
end

return BatteryLog
