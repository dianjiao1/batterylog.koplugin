-- Loaded as a KOReader startup patch by check-screenshots.py.
local ok, err = xpcall(function()
    package.path = os.getenv("BL_SOURCE") .. "/?.lua;" .. package.path
    local UI = require(os.getenv("BL_PAGE_MODULE") or "batterylog/page")
    local B = UI.Block
    local screen = require("device").screen
    local function render(name, blocks)
        local page = UI.Page:new{ build = function()
            return { title = "Battery log", blocks = blocks }
        end }
        assert(#page.pages == 1, "fixture overflowed")
        page:paintTo(screen.bb, 0, 0)
        screen.bb:writePNG(os.getenv("BL_OUTPUT") .. "-" .. name .. ".png")
    end
    render("days", {
        B.band("Used per day"),
        B.row{ text = "Daily average", value = "9%" },
        B.columns({
            { label = "Mon", empty = true },
            { label = "Tue", value = "12%", parts = { { .5, "awake" }, { .3, "sleep" } } },
            { label = "Wed", value = "6%", parts = { { .4, "awake" } }, current = true },
        }),
    })
    render("level", {
        B.cells({ { caption = "Battery", figure = "65", unit = "%", level = 65 },
                  { caption = "Reading left", figure = "17", unit = "hours" } }),
        B.band("Last 24 hours", "Used 15%"),
        B.level{ from = 0, to = 86400, selected = 18000, strip = true, timeline = {
            { start_ts = 0, end_ts = 36000, batt_start = 80, batt_end = 66, state = "awake" },
            { start_ts = 36000, end_ts = 86400, batt_start = 66, batt_end = 65, state = "sleep" },
        } },
        B.legend({ { style = "awake", label = "In use" }, { style = "sleep", label = "Asleep" } }, true),
    })
end, debug.traceback)
if not ok then io.stderr:write(err, "\n") end
os.exit(ok and 0 or 1)
