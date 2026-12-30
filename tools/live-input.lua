-- Temporary HTTP inspector harness. The queues and recorders are private.
-- Alternate order on each reader input. Do not collect titles or key values.
local function arm(benchmark, candidate)
    if _G.BLInputTrial then return "already armed" end
    local live = require("ui/uimanager")
    local measure = benchmark(candidate, live)
    local report = { state="waiting", pairs={} }
    local started = os.time()
    local input
    local function stop(state)
        live.event_hook:unregister("InputEvent", input)
        report.state=state
    end
    local function pair()
        if os.time()-started >= 110 then return stop("timeout") end
        local reader = package.loaded["apps/reader/readerui"]
        if not (reader and reader.instance) then return end
        if report.state=="waiting" then
            measure(1,64)
            measure(2,64)
            report.state="running"
        end
        local pairs = report.pairs
        pairs[#pairs+1]=measure(#pairs%2+1,32)
        if #pairs==20 then stop("done") end
    end
    input = function()
        if not pcall(pair) then stop("error") end
    end
    _G.BLInputTrial = report
    _G.BLInputClear = function()
        stop("closed")
        _G.BLInputTrial, _G.BLInputClear = nil, nil
        return "cleared"
    end
    live.event_hook:register("InputEvent", input)
    return report.state
end
return arm
