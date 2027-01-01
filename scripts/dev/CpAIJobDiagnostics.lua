-- Optional read-only diagnostics: never repairs, removes or changes AI jobs.
-- Hooks must be installed before specialization methods are copied to vehicle
-- types. Keep their disabled path as a direct call; do not hot-swap live methods.
CpAIJobDiagnostics = {}
local D = CpAIJobDiagnostics
D.enabled = false
D.session = 0

function D.setEnabled(mode)
    if mode ~= nil then mode = string.lower(tostring(mode)) end
    if mode == 'status' then
        return 'CP AI job diagnostics: '..(D.enabled and 'ON' or 'OFF')..
            (D.installed and '' or ' (hooks not installed)')
    end
    local enabled
    if mode == nil then enabled = not D.enabled
    elseif mode == 'on' or mode == '1' or mode == 'true' then enabled = true
    elseif mode == 'off' or mode == '0' or mode == 'false' then enabled = false
    else return 'Usage: cpAIJobDiagnostics [on|off|status]' end
    if enabled and not D.installed then
        return 'CP AI job diagnostics unavailable: hooks not installed'
    end
    if enabled ~= D.enabled then
        D.enabled = enabled
        -- Re-enabling must produce a fresh snapshot even if a vehicle has not
        -- changed since the previous session. No vehicle scan while disabled.
        if enabled then D.session = D.session + 1 end
    end
    return 'CP AI job diagnostics: '..(D.enabled and 'ON' or 'OFF')..
        ' (local instance; cpDebugAIJobs prints a one-time audit)'
end
local unpackValues = unpack or table.unpack
local function pack(...) return {n = select('#', ...), ...} end
local function read(object, method)
    if object == nil then return nil end
    local ok, value = pcall(function()
        if type(object[method]) == 'function' then return object[method](object) end
    end)
    if ok then return value end
    return nil
end
function D.log(text)
    if not D.enabled then return end
    -- Logging must not introduce a second exception into an already failing stop.
    pcall(function()
        print(string.format('[CP AI lifecycle] side=%s time=%s %s',
            g_server ~= nil and (g_client ~= nil and 'host' or 'server') or 'client',
            tostring(g_time), text))
    end)
end
local function vehicleText(vehicle)
    local job = read(vehicle, 'getJob')
    local status = vehicle and vehicle.spec_cpHud and vehicle.spec_cpHud.status
    return string.format('vehicle=%s id=%s ai=%s cp=%s vehicleJob=%s hud=%s strategy=%s',
        tostring(read(vehicle, 'getName')), tostring(vehicle and vehicle.id),
        tostring(read(vehicle, 'getIsAIActive')), tostring(read(vehicle, 'getIsCpActive')),
        tostring(job and job.jobId), tostring(status and status.isActive),
        tostring(read(vehicle, 'getCpDriveStrategy')))
end
local function describe(object)
    if object == nil then return 'object=nil' end
    if object.spec_cpAIWorker ~= nil then return vehicleText(object) end
    local job = object.job or object
    local vehicle = read(job.vehicleParameter, 'getVehicle') or object.vehicle
    return string.format('job=%s type=%s running=%s helper=%s task=%s taskRunning=%s %s',
        tostring(job.jobId), tostring(job.jobTypeIndex), tostring(job.isRunning),
        tostring(job.helperIndex), tostring(job.currentTaskIndex or object.taskIndex),
        tostring(object.job and object.isRunning), vehicleText(vehicle))
end
local function messageText(message)
    if type(message) == 'table' and (message.jobId ~= nil or message.job ~= nil) then
        local ok, value = pcall(describe, message)
        if ok then return value end
    end
    return tostring(read(message, 'getI18NText') or message)
end
local function safeDescribe(object)
    local ok, result = pcall(describe, object)
    return ok and result or 'state unavailable'
end
local function wrap(class, method, label)
    if class == nil or type(class[method]) ~= 'function' then
        D.log('hook unavailable: '..label)
        return
    end
    local original = class[method]
    class[method] = function(self, ...)
        if not D.enabled then return original(self, ...) end
        local args = pack(...)
        D.log(label..' ENTER '..safeDescribe(self)..' arg1='..messageText(args[1])..
            ' arg2='..messageText(args[2]))
        local result
        local ok, err = xpcall(function()
            result = pack(original(self, unpackValues(args, 1, args.n)))
        end, function(errorValue)
            D.log(label..' ERROR '..tostring(errorValue)..' '..safeDescribe(self))
            if debug and debug.traceback then D.log(debug.traceback('', 2)) end
            return errorValue
        end)
        if not ok then error(err, 0) end -- preserve original failure; never pretend a stop succeeded
        D.log(label..' EXIT '..safeDescribe(self)..' result1='..tostring(result[1]))
        return unpackValues(result, 1, result.n)
    end
end

-- extraSourceFiles may run before GIANTS loads our specialization classes.
-- Install before vehicle types copy specialization functions/listeners, not at loadMap.
function D.install()
    if D.installed then return true end
    if CpAIWorker == nil or type(CpAIWorker.onUpdate) ~= 'function' or
            CpStatus == nil or type(CpStatus.onReadUpdateStream) ~= 'function' or
            type(CpStatus.setActive) ~= 'function' then
        D.log('Diagnostic hooks NOT installed: specialization/status classes are not ready')
        return false
    end
    for _, method in ipairs({'cpStartStopDriver', 'stopCurrentAIJob', 'startCpWithStrategy', 'stopCpDriver'}) do
        wrap(CpAIWorker, method, 'CpAIWorker.'..method)
    end
    for _, method in ipairs({'start', 'stop'}) do
        wrap(CpAIJob, method, 'CpAIJob.'..method)
    end
    for _, method in ipairs({'start', 'stop', 'reset', 'skip', 'setVehicle'}) do
        wrap(CpAITask, method, 'CpAITask.'..method)
    end
    -- Derived task entry is logged before engine/strategy work, including failures before base calls.
    for name, class in pairs({CpAITaskCombineUnloader=CpAITaskCombineUnloader,
        CpAITaskFieldWork=CpAITaskFieldWork}) do
        for _, method in ipairs({'start', 'stop'}) do wrap(class, method, name..'.'..method) end
    end
    for _, method in ipairs({'startJob', 'stopJob', 'stopJobInternal', 'addJob', 'removeJob'}) do
        wrap(AISystem, method, 'AISystem.'..method)
    end
    for _, method in ipairs({'aiJobStarted', 'aiJobFinished'}) do
        wrap(AIJobVehicle, method, 'AIJobVehicle.'..method)
    end
    for name, class in pairs({AIJobStartRequestEvent=AIJobStartRequestEvent,
        AIJobStartEvent=AIJobStartEvent, AIJobStopEvent=AIJobStopEvent,
        AITaskStartEvent=AITaskStartEvent, AITaskStopEvent=AITaskStopEvent}) do
        wrap(class, 'run', name..'.run')
    end

    -- Observe local state changes independently of HUD colour and incoming network events.
    -- Only one cheap check per vehicle/second; only changed snapshots produce a log entry.
    local originalUpdate = CpAIWorker.onUpdate
    CpAIWorker.onUpdate = function(self, dt, ...)
        if not D.enabled then return originalUpdate(self, dt, ...) end
        local result = pack(originalUpdate(self, dt, ...))
        local spec = self.spec_cpAIWorker
        if spec ~= nil then
            if spec.cpLifecycleDiagnosticSession ~= D.session then
                spec.cpLifecycleDiagnosticSession = D.session
                spec.cpLifecycleDiagnosticElapsed = 0
                spec.cpLifecycleDiagnosticSnapshot = nil
            end
            spec.cpLifecycleDiagnosticElapsed = (spec.cpLifecycleDiagnosticElapsed or 0) + dt
            if spec.cpLifecycleDiagnosticElapsed >= 1000 then
                spec.cpLifecycleDiagnosticElapsed = 0
                local snapshot = safeDescribe(self)
                if snapshot ~= spec.cpLifecycleDiagnosticSnapshot then
                    spec.cpLifecycleDiagnosticSnapshot = snapshot
                    D.log('VEHICLE STATE '..snapshot)
                end
            end
        end
        return unpackValues(result, 1, result.n)
    end

    local originalRead = CpStatus.onReadUpdateStream
    CpStatus.onReadUpdateStream = function(self, ...)
        if not D.enabled then return originalRead(self, ...) end
        local before = self.isActive
        local result = pack(originalRead(self, ...))
        if before ~= self.isActive then
            D.log('HUD RECEIVE active='..tostring(self.isActive)..' '..safeDescribe(self.vehicle))
        end
        return unpackValues(result, 1, result.n)
    end
    local originalSetActive = CpStatus.setActive
    CpStatus.setActive = function(self, active)
        if not D.enabled then return originalSetActive(self, active) end
        if self.isActive ~= active then
            D.log('HUD LOCAL active='..tostring(active)..' '..safeDescribe(self.vehicle))
        end
        return originalSetActive(self, active)
    end
    D.installed = true
    D.log('Diagnostic hooks installed; cpAIJobDiagnostics controls lifecycle tracing')
    return true
end

D.log('Diagnostic module loaded; waiting for vehicle type registration')
