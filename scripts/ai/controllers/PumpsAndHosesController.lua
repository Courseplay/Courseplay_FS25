--- Hose-fed tools have no local tank. Keep the job alive while their actual
--- work-area supply is missing, rather than treating them as empty tank sprayers.
--- Only the server's fieldwork strategy owns this controller and its timers.
PumpsAndHosesController = CpObject(ImplementController)

function PumpsAndHosesController.isDlcVehicle(vehicle)
    local environment = vehicle.customEnvironment or ''
    local filename = vehicle.configFileName or ''
    return string.find(string.lower(environment .. '/' .. filename), 'pumpsandhosespack', 1, true) ~= nil
end

function PumpsAndHosesController:init(vehicle)
    ImplementController.init(self, vehicle, vehicle)
    self.tools = {}
    self.workRequested = false
    if not vehicle.isServer then
        return
    end
    for _, tool in pairs(vehicle:getChildVehicles()) do
        local spec = tool.spec_sprayer
        if spec and self.isDlcVehicle(tool) and tool:getFillUnitCapacity(tool:getSprayerFillUnitIndex()) <= 0 then
            local supported = spec.supportedSprayTypes or {}
            for _, fillType in pairs(supported) do
                if fillType == FillType.LIQUIDMANURE or fillType == FillType.DIGESTATE then
                    self.tools[tool] = {}
                    tool.cpHoseSupplyController = self
                    self:debug('Hose supply monitoring enabled for %s', CpUtil.getName(tool))
                    break
                end
            end
        end
    end
end

--- Capture before CP suppresses spraying at standstill. Consumption/changed area
--- would stay zero while waiting, making automatic recovery impossible.
function PumpsAndHosesController:sample(tool, params)
    local data = self.tools[tool]
    if data == nil then
        return
    end
    -- Multiple work areas share these parameters. A later area may already see
    -- CP's zero-at-standstill override from the first area in this frame.
    if data.lastSample == g_time then
        return
    end
    local supplied = (params.sprayFillLevel or 0) > 0 and
        (params.sprayFillType == FillType.LIQUIDMANURE or params.sprayFillType == FillType.DIGESTATE)
    if data.supplied ~= supplied then
        self:debug('Hose supply %s: available=%s, level=%s, fillType=%s',
            CpUtil.getName(tool), tostring(supplied), tostring(params.sprayFillLevel), tostring(params.sprayFillType))
    end
    if supplied then
        -- A gap in callbacks must not count as stable supply.
        if data.lastSample == nil or g_time - data.lastSample > 500 then
            data.availableSince = nil
        end
        data.availableSince = data.availableSince or g_time
    else
        data.availableSince = nil
    end
    data.lastSample = g_time
    data.supplied = supplied
end

function PumpsAndHosesController:isSupplyRequired()
    if not self.workRequested then
        return false
    end
    local strategy = self.driveStrategy
    if strategy and strategy.states then
        -- CP can start lowering before a turn/approach is complete. Do not stop
        -- that manoeuvre waiting for a work area which is not yet on the row.
        return strategy.state == strategy.states.WORKING or
            strategy.state == strategy.states.WAITING_FOR_LOWER or
            strategy.state == strategy.states.WAITING_FOR_LOWER_DELAYED
    end
    return true
end

function PumpsAndHosesController:isWaitingForTool(tool)
    if not self:isSupplyRequired() or not ImplementUtil.isFertilizingEnabled(tool, self.settings) then
        return false
    end
    local data = self.tools[tool]
    return data ~= nil and (data.lastSample == nil or g_time - data.lastSample > 500 or
        not data.supplied or data.availableSince == nil or g_time - data.availableSince < 1000)
end

function PumpsAndHosesController:getDriveData()
    local waiting = false
    for tool in pairs(self.tools) do
        waiting = waiting or self:isWaitingForTool(tool)
    end
    if waiting then
        self:setInfoText(InfoTextManager.WAITING_FOR_HOSE_SUPPLY)
        if not self.waiting then
            self:debug('Waiting for slurry/digestate supply (including fresh work-area samples)')
        end
    else
        self:clearInfoText(InfoTextManager.WAITING_FOR_HOSE_SUPPLY)
        if self.waiting then
            self:debug('Hose supply wait ended: supply stable or work lifted/disabled')
        end
    end
    self.waiting = waiting
    return nil, nil, nil, waiting and 0 or nil
end

--- Dispatch only this DLC carrier action. Full AI turn events would also invoke
--- specialization callbacks (e.g. plow rotation), which CP handles separately.
function PumpsAndHosesController:setCarrierLowered(lowered)
    local actionController = self.vehicle.actionController
    if not self.vehicle.isServer or actionController == nil or self.carrierLowered == lowered then
        return
    end
    self.carrierLowered = lowered
    local eventName = lowered and 'onAIImplementEndTurn' or 'onAIImplementStartTurn'
    for _, action in ipairs(actionController.actions or {}) do
        if action.name == 'lowerToolCarrier' and action.getSourceVehicle then
            local source = action:getSourceVehicle()
            if source and self.isDlcVehicle(source) then
                action:onAIEvent(eventName)
            end
        end
    end
end

function PumpsAndHosesController:onLowering()
    self.workRequested = true
    self:setCarrierLowered(true)
end

function PumpsAndHosesController:onRaising()
    self.workRequested = false
    for _, data in pairs(self.tools) do
        data.availableSince = nil
        data.lastSample = nil
    end
    self:setCarrierLowered(false)
    self:clearInfoText(InfoTextManager.WAITING_FOR_HOSE_SUPPLY)
end

function PumpsAndHosesController:onFinished()
    self:onRaising()
end

function PumpsAndHosesController:delete()
    for tool in pairs(self.tools) do
        if tool.cpHoseSupplyController == self then
            tool.cpHoseSupplyController = nil
        end
    end
end

function PumpsAndHosesController:isFuelSaveAllowed()
    -- Keep the pump/PTO running while waiting, otherwise supply cannot recover.
    return next(self.tools) == nil or not self.workRequested
end
