--- Hose-fed tools have no local tank. Keep the job alive while their actual
--- work-area supply is missing, rather than treating them as empty tank sprayers.
--- Only the server's fieldwork strategy owns this controller and its timers.
PumpsAndHosesController = CpObject(ImplementController)


function PumpsAndHosesController.isDlcSpecialization(spec)
    if string.find(string.lower(spec.className or ''), 'pumpsandhosespack', 1, true) then
        return true
    end
    -- Class names need not include their environment. Resolve the registered
    -- object instead of assuming every DLC callback has a namespaced className.
    if g_specializationManager and g_specializationManager.getSpecializationObjectByName then
        for name, registered in pairs(g_specializationManager.specializations or {}) do
            local path = string.lower((registered.filename or '') .. '/' .. name)
            if string.find(path, 'pumpsandhosespack', 1, true) and
                g_specializationManager:getSpecializationObjectByName(name) == spec then
                return true
            end
        end
    end
    return false
end

function PumpsAndHosesController.getMaterialName(index)
    if index ~= nil and g_fillTypeManager ~= nil then
        return g_fillTypeManager:getFillTypeNameByIndex(index) or 'UNREGISTERED'
    end
    return 'NONE'
end

local function liftDebugEnabled(root)
    return root and root.isServer and CpDebug.isChannelActive and
        CpDebug:isChannelActive(CpDebug.DBG_IMPLEMENTS, root)
end

local function liftMode(root)
    return root.getIsCpActive and root:getIsCpActive() and 'CP' or 'MANUAL/OTHER'
end

local function isLiftAction(action)
    local name = string.lower(action.name or '')
    return name == 'lowertoolcarrier' or name == 'lowerfoldable' or name == 'lowerfoldableaistart' or
        name == 'lower' or name == 'fold' or name == 'turnon'
end

function PumpsAndHosesController.describeStopReason(reason)
    if type(reason) ~= 'table' then return tostring(reason) end
    local name = 'AIMessage'
    if ClassUtil and ClassUtil.getClassNameByObject then
        local ok, value = pcall(ClassUtil.getClassNameByObject, reason)
        if ok and value then name = tostring(value) end
    end
    if type(reason.getI18NText) == 'function' then
        -- Diagnostics must never turn a missing message field into a Lua error.
        local ok, value = pcall(reason.getI18NText, reason)
        if ok then return name .. ': ' .. tostring(value) end
        return name .. ': text unavailable (' .. tostring(value) .. ')'
    end
    return name .. ': no text exposed'
end

--- Wrap the existing action invocation, preserving its arguments and result.
--- In particular, do not add a retry: GIANTS may already retry actions through
--- forceDirectionUntilFinished. The trace must establish what actually happens.
if VehicleActionControllerAction and VehicleActionControllerAction.doAction then
    local originalDoAction = VehicleActionControllerAction.doAction
    VehicleActionControllerAction.doAction = function(action, direction, isAIEvent)
        local source = action.getSourceVehicle and action:getSourceVehicle()
        local root = source and source.rootVehicle
        local trace = source and PumpsAndHosesController.isDlcVehicle(source) and isLiftAction(action) and liftDebugEnabled(root)
        if trace then
            CpUtil.debugImplement(CpDebug.DBG_IMPLEMENTS, source,
                'PnH lift command BEFORE: mode=%s, action=%s, requested=%s, aiEvent=%s, last=%s, valid=%s, forced=%s',
                liftMode(root), tostring(action.name), tostring(direction), tostring(isAIEvent),
                tostring(action.lastDirection), tostring(action.lastValidDirection), tostring(action.forceDirectionUntilFinished))
        end
        local success = originalDoAction(action, direction, isAIEvent)
        if trace then
            CpUtil.debugImplement(CpDebug.DBG_IMPLEMENTS, source,
                'PnH lift command AFTER: action=%s, accepted=%s, last=%s, valid=%s, forced=%s',
                tostring(action.name), tostring(success), tostring(action.lastDirection),
                tostring(action.lastValidDirection), tostring(action.forceDirectionUntilFinished))
        end
        return success
    end
end

--- Record the result of the real readiness check, not an extra invocation of
--- it. No assumption that false means geometrically raised: it can mean power,
--- turn-on state or another DLC condition as well.
function PumpsAndHosesController.traceReadiness(strategy, canContinue, stopAI, reason, controller)
    if not liftDebugEnabled(strategy.vehicle) then return end
    local scoped = false
    for _, child in pairs(strategy.vehicle:getChildVehicles()) do
        if child.cpHoseSupplyController then scoped = true break end
    end
    if not scoped then return end
    local reasonText = PumpsAndHosesController.describeStopReason(reason)
    local previous = strategy.cpPnhReadinessTrace
    if previous and previous.canContinue == canContinue and previous.controller == controller and
        previous.stopAI == stopAI and previous.reasonText == reasonText and g_time - previous.time < 1000 then return end
    strategy.cpPnhReadinessTrace = {time=g_time,canContinue=canContinue,stopAI=stopAI,controller=controller,reasonText=reasonText}
    CpUtil.debugImplement(CpDebug.DBG_IMPLEMENTS, strategy.vehicle,
        'PnH lift readiness: canContinue=%s, stopAI=%s, reason=%s, controllerImplement=%s',
        tostring(canContinue), tostring(stopAI), reasonText,
        controller and controller.implement and CpUtil.getName(controller.implement) or 'GIANTS vehicle check')
end

function PumpsAndHosesController.traceLiftState(implement)
    local root = implement.rootVehicle
    if not implement['spec_pdlc_pumpsAndHosesPack.umbilicalSprayer'] or not liftDebugEnabled(root) then return end
    if implement.cpPnhLiftTraceAt and g_time - implement.cpPnhLiftTraceAt < 1000 then return end
    implement.cpPnhLiftTraceAt = g_time
    local selected = root.getSelectedVehicle and root:getSelectedVehicle()
    local actions = root.actionController
    CpUtil.debugImplement(CpDebug.DBG_IMPLEMENTS, implement,
        'PnH lift rig: mode=%s, selected=%s, sequence=%s, sequenceDirection=%s', liftMode(root),
        selected and CpUtil.getName(selected) or 'not exposed',
        tostring(actions and actions.currentSequenceIndex), tostring(actions and actions.lastDirection))
    for _, child in pairs(root:getChildVehicles()) do
        if PumpsAndHosesController.isDlcVehicle(child) then
            local carrier = child['spec_pdlc_pumpsAndHosesPack.toolCarrier']
            local animation = carrier and carrier.animationName
            local time = animation and child.getAnimationTime and child:getAnimationTime(animation)
            local fold = child.spec_foldable
            CpUtil.debugImplement(CpDebug.DBG_IMPLEMENTS, child,
                'PnH lift state: mode=%s, lowered=%s, turnedOn=%s, canTurnOn=%s, preparing=%s, animation=%s, animationTime=%s, headlandMode=%s, lastHeadlandMode=%s, unlocked=%s, performReset=%s, resetState=%s',
                liftMode(root), child.getIsLowered and tostring(child:getIsLowered()) or 'not exposed',
                child.getIsTurnedOn and tostring(child:getIsTurnedOn()) or 'not exposed',
                child.getCanBeTurnedOn and tostring(child:getCanBeTurnedOn()) or 'not exposed',
                child.getIsAIPreparingToDrive and tostring(child:getIsAIPreparingToDrive()) or 'not exposed',
                tostring(animation), tostring(time), tostring(carrier and carrier.headlandMode),
                tostring(carrier and carrier.lastHeadlandMode), tostring(carrier and carrier.isUnlocked),
                tostring(carrier and carrier.performReset), tostring(carrier and carrier.resetState))
            if fold then
                CpUtil.debugImplement(CpDebug.DBG_IMPLEMENTS, child,
                    'PnH preparation state: mode=%s, foldTime=%s, foldDirection=%s, startMoveDirection=%s',
                    liftMode(root), tostring(fold.foldAnimTime), tostring(fold.foldMoveDirection), tostring(fold.startMoveDirection))
            end
        end
    end
    for _, action in ipairs(actions and actions.actions or {}) do
        local source = action.getSourceVehicle and action:getSourceVehicle()
        if source and PumpsAndHosesController.isDlcVehicle(source) and isLiftAction(action) then
            CpUtil.debugImplement(CpDebug.DBG_IMPLEMENTS, source,
                'PnH lift action state: action=%s, last=%s, valid=%s, forced=%s, lowerFinished=%s, raiseFinished=%s',
                tostring(action.name), tostring(action.lastDirection), tostring(action.lastValidDirection),
                tostring(action.forceDirectionUntilFinished),
                action.getIsFinished and tostring(action:getIsFinished(1)) or 'not exposed',
                action.getIsFinished and tostring(action:getIsFinished(-1)) or 'not exposed')
            if not action.cpPnhListenersDiagnosed then
                action.cpPnhListenersDiagnosed = true
                for _, listener in ipairs(action.aiEventListener or {}) do
                    CpUtil.debugImplement(CpDebug.DBG_IMPLEMENTS, source,
                        'PnH action listener: action=%s, event=%s, direction=%s, forceUntilFinished=%s',
                        tostring(action.name), tostring(listener.eventName), tostring(listener.direction), tostring(listener.forceUntilFinished))
                end
            end
        end
    end
end

function PumpsAndHosesController.getDeliveryState(tool)
    local delivery = tool['spec_pdlc_pumpsAndHosesPack.umbilicalSprayer']
    if delivery == nil then
        return nil
    end
    if delivery.hasInitializedDeliveryCredit ~= true or type(delivery.isUnderPerforming) ~= 'boolean' then
        return 'initializing'
    end
    return delivery.isUnderPerforming and 'underPerforming' or 'ready'
end

--- Only the declared source end of a hose connected to our rig is eligible.
--- No proximity lookup or traversal through mission/global object references.
function PumpsAndHosesController:findSuppliers()
    local suppliers = {}
    for _, child in pairs(self.vehicle:getChildVehicles()) do
        local spec = child['spec_pdlc_pumpsAndHosesPack.umbilicalHoseConnector']
        for _, connector in pairs(spec and spec.connectors or {}) do
            local hose = connector.umbilicalHose
            local info = hose and hose.connectorsInfo
            local source = info and info[hose.liquidSourceConnectorType]
            if source and source.object and source.object ~= child and self.isDlcVehicle(source.object) then
                for _, endpoint in pairs(info) do
                    if endpoint.object == child and source.object.rootVehicle ~= self.vehicle then
                        suppliers[source.object] = true
                    end
                end
            end
        end
    end
    return suppliers
end

function PumpsAndHosesController:logSupplierState(source, state, message)
    if state.message ~= message then
        self:debug('PnH supplier start %s: %s', CpUtil.getName(source), message)
        state.message = message
    end
end

function PumpsAndHosesController:canControlSupplier(source)
    local root = source.rootVehicle or source
    local access = g_currentMission and g_currentMission.accessHandler
    return not source.isDeleted and not root.isDeleted and access and self.vehicle.getOwnerFarmId and
        access:canFarmAccess(self.vehicle:getOwnerFarmId(),source) and
        access:canFarmAccess(self.vehicle:getOwnerFarmId(),root) and
        not (root.getIsEntered and root:getIsEntered()) and
        not (root.getIsAIActive and root:getIsAIActive())
end

function PumpsAndHosesController:update(dt)
    self:updateSuppliers()
end

--- The DLC pump has its own switch, independent of TurnOnVehicle's state.
--- Guard and setter are isolated: an unsupported signature is logged rather
--- than replaced with a forced generic turn-on.
function PumpsAndHosesController:startDlcPump(source, state)
    local ok, active = pcall(source.isPumpActive,source)
    if not ok or type(active)~='boolean' then
        self:logSupplierState(source,state,'DLC isPumpActive unavailable: '..tostring(active))
        return
    end
    if active then
        self:logSupplierState(source,state,'motor running; DLC pump reports active')
        return
    end
    if state.pumpStartError then return end
    local allowed, permitted, warning = pcall(source.isPumpAllowed,source)
    if not allowed or permitted~=true then
        self:logSupplierState(source,state,'motor running; DLC pump permission denied: '..tostring(warning or permitted))
        return
    end
    local accepted, failure = pcall(source.setIsPumpActive,source,true)
    if not accepted then
        state.pumpStartError=true
        self:logSupplierState(source,state,'DLC setIsPumpActive failed: '..tostring(failure))
        return
    end
    state.pumpStartedByCp=true
    local readOk, nowActive=pcall(source.isPumpActive,source)
    self:logSupplierState(source,state,'DLC setIsPumpActive(true) requested; active='..tostring(readOk and nowActive))
end

function PumpsAndHosesController:updateSuppliers()
    if not self.vehicle.isServer or not self.suppliersEnabled or next(self.tools) == nil then return end
    local suppliers=self:findSuppliers()
    -- Keep connected suppliers awake every update, including motor STARTING;
    -- waiting for a distant sleeping tractor must not require player entry.
    for source in pairs(suppliers) do
        if self:canControlSupplier(source) then
            local root=source.rootVehicle or source
            local motor=source.startMotor and source.getIsMotorStarted and source or root
            if motor.raiseActive then motor:raiseActive() end
            if source~=motor and source.raiseActive then source:raiseActive() end
            if root~=motor and root~=source and root.raiseActive then root:raiseActive() end
        end
    end
    if self.supplierUpdateAt and g_time < self.supplierUpdateAt then return end
    self.supplierUpdateAt = g_time + 500
    self.supplierStates = self.supplierStates or {}
    for source in pairs(suppliers) do
        local state = self.supplierStates[source] or {phase=1,actionCompletions={}}
        self.supplierStates[source] = state
        local root = source.rootVehicle or source
        local access = g_currentMission and g_currentMission.accessHandler
        if source.isDeleted or root.isDeleted then
            self:logSupplierState(source,state,'deleted source/root; no commands')
        elseif not access or not self.vehicle.getOwnerFarmId or
            not access:canFarmAccess(self.vehicle:getOwnerFarmId(),source) or
            not access:canFarmAccess(self.vehicle:getOwnerFarmId(),root) then
            self:logSupplierState(source,state,'farm access denied; no commands')
        elseif (root.getIsEntered and root:getIsEntered()) or (root.getIsAIActive and root:getIsAIActive()) then
            self:logSupplierState(source,state,'supplier under player/AI control; no commands')
        else
            local motor = source.startMotor and source.getIsMotorStarted and source or root
            if not motor.startMotor or not motor.getIsMotorStarted then
                self:logSupplierState(source,state,'no supported motor found; no pump command')
            elseif not motor:getIsMotorStarted() then
                local starting = MotorState and motor.getMotorState and motor:getMotorState() == MotorState.STARTING
                if not starting and (not motor.getCanMotorRun or motor:getCanMotorRun()) then
                    motor:startMotor()
                    state.motorStartedByCp = true
                    state.motor = motor
                    self:logSupplierState(source,state,'motor start requested: '..CpUtil.getName(motor))
                else
                    self:logSupplierState(source,state,starting and 'waiting for motor readiness' or 'motor cannot run')
                end
            elseif type(source.isPumpActive)=='function' and type(source.isPumpAllowed)=='function' and
                type(source.setIsPumpActive)=='function' then
                self:startDlcPump(source,state)
            else
                -- Reuse the supplier's own registered work actions. Do not send
                -- full AI start/end events to an independently operated vehicle.
                local phases = {'onAIImplementPrepareForWork','onAIImplementStartLine'}
                local allFinished = true
                if source.getIsTurnedOn and source:getIsTurnedOn() then
                    state.phase = #phases + 1
                end
                while phases[state.phase] do
                    local complete = true
                    for _, action in ipairs(root.actionController and root.actionController.actions or {}) do
                        if action.getSourceVehicle and action:getSourceVehicle() == source then
                            for _, listener in ipairs(action.aiEventListener or {}) do
                                if listener.eventName == phases[state.phase] and type(listener.direction)=='number' and listener.direction~=0 then
                                    local feedback = action.finishedFunc ~= nil and action.getIsFinished ~= nil
                                    local done
                                    if feedback then
                                        done = action:getIsFinished(listener.direction)
                                    else
                                        done = state.actionCompletions[action] == state.phase
                                    end
                                    if not done then
                                        local accepted = action:doAction(listener.direction,true)
                                        state.workActionRequested = true
                                        self:debug('PnH supplier action %s: action=%s, event=%s, accepted=%s',
                                            CpUtil.getName(source),tostring(action.name),listener.eventName,tostring(accepted))
                                        if accepted then state.actionCompletions[action] = state.phase end
                                        done = accepted and (not feedback or action:getIsFinished(listener.direction))
                                    end
                                    complete = complete and done == true
                                    local name = string.lower(action.name or '')
                                    if done and (name=='turnon' or string.find(name,'pump',1,true)) then
                                        state.pumpWorkActionReady = true
                                    end
                                end
                            end
                        end
                    end
                    if not complete then allFinished=false break end
                    state.phase=state.phase+1
                end
                if allFinished then
                    if source.getIsTurnedOn and source:getIsTurnedOn() then
                        self:logSupplierState(source,state,'motor running; device reports switched on')
                    elseif state.pumpWorkActionReady then
                        self:logSupplierState(source,state,'motor running; registered pump work action complete (flow checked separately)')
                    elseif source.getCanBeTurnedOn and source:getCanBeTurnedOn() and source.setIsTurnedOn then
                        source:setIsTurnedOn(true)
                        state.pumpStartedByCp = true
                        self:logSupplierState(source,state,'motor running; device turn-on requested')
                    else
                        self:logSupplierState(source,state,'motor running; DLC has not granted generic turn-on; awaiting supported pump action')
                        if not state.apiLogged then
                            state.apiLogged=true
                            local methods={}
                            for name, value in pairs(source) do
                                if type(name)=='string' and type(value)=='function' then
                                    local lower=string.lower(name)
                                    if string.find(lower,'pump',1,true) or string.find(lower,'turnon',1,true) then
                                        table.insert(methods,name)
                                    end
                                end
                            end
                            table.sort(methods)
                            self:debug('PnH supplier pump API %s: %s',CpUtil.getName(source),table.concat(methods,', '))
                        end
                    end
                else
                    self:logSupplierState(source,state,'motor running; waiting for registered work action')
                end
            end
        end
    end
end

function PumpsAndHosesController:releaseSuppliers()
    self.suppliersEnabled=false
    -- Startup-only first iteration: keep supply running across turns and job
    -- handover. Teardown/shared-pump ownership must be validated separately;
    -- never stop a player's motor or cut supply to another hose consumer.
    for source,state in pairs(self.supplierStates or {}) do
        self:debug('PnH supplier handover %s: motorStartedByCp=%s, pumpStartedByCp=%s; left running',
            CpUtil.getName(source),tostring(state.motorStartedByCp),tostring(state.pumpStartedByCp))
    end
    self.supplierStates={}
end

local function isOutOfFill(reason)
    return type(reason) == 'table' and type(reason.isa) == 'function' and
        AIMessageErrorOutOfFill ~= nil and reason:isa(AIMessageErrorOutOfFill)
end

--- The root GIANTS check can reject the zero-capacity hose rig as out of fill
--- even when PnH supplies/consumes WATER. Replace only this material decision.
--- Recheck physical readiness because an early material rejection can hide later
--- Foldable/Attachable/TurnOnVehicle checks in the specialization chain.
function PumpsAndHosesController.canUseHoseSupplyReadiness(vehicle, reason)
    if not vehicle.isServer or not isOutOfFill(reason) then return false end
    local children = vehicle:getChildVehicles()
    local hasHoseTool = false
    for _, child in pairs(children) do
        local supply = child.cpHoseSupplyController
        local monitored = supply and supply.vehicle == vehicle and supply.workRequested and supply.tools[child] ~= nil and
            PumpsAndHosesController.getDeliveryState(child) ~= nil
        if monitored then
            hasHoseTool = true
        elseif child.spec_sprayer then
            -- Cannot attribute a root-level empty-tank result to PnH when another
            -- sprayer/spreader is present, even if it appears to have material.
            return false
        end
        if child.spec_sowingMachine or child.spec_treePlanter or child.spec_palletFiller or
            child.spec_forageWagon or child.spec_baler or child.spec_combine then
            return false
        end
    end
    if not hasHoseTool then return false end
    local function ready() return true, false, nil end
    for _, child in pairs(children) do
        if child.getIsAIPreparingToDrive and child:getIsAIPreparingToDrive() then return false end
        local supply = child.cpHoseSupplyController
        local monitored = supply and supply.vehicle == vehicle and supply.workRequested and supply.tools[child] ~= nil and
            PumpsAndHosesController.getDeliveryState(child) ~= nil
        if child.getCanAIImplementContinueWork then
            local canContinue, _, childReason = child:getCanAIImplementContinueWork()
            if not canContinue and not (monitored and isOutOfFill(childReason)) then return false end
        end
        if monitored then
            -- These base-game functions are read-only checks. Do not send extra
            -- AI lifecycle events or force the DLC's lowering/turn-on state.
            for _, check in ipairs({
                {spec=child.spec_attachable, class=Attachable},
                {spec=child.spec_foldable, class=Foldable},
                {spec=child.spec_turnOnVehicle, class=TurnOnVehicle}
            }) do
                if check.spec then
                    if not check.class or not check.class.getCanAIImplementContinueWork or
                        not check.class.getCanAIImplementContinueWork(child, ready) then
                        return false
                    end
                end
            end
        end
    end
    -- Supply itself is intentionally NOT forced to ready. The existing hose
    -- controller keeps speed zero and the wait message until the DLC is ready.
    return true
end

--- Discover the actual connector graph before controlling a remote pump.
--- Never select a supplier by distance or call undocumented methods by guess.
function PumpsAndHosesController:logConnectorGraph(object)
    local connector = object['spec_pdlc_pumpsAndHosesPack.umbilicalHoseConnector']
    if not connector then
        return
    end
    -- Breadth-first traversal: the old depth-first dump exhausted its budget
    -- on physical hose geometry before reaching the other connection end.
    local queue = {{value=connector,path='connector',depth=0}}
    local seen, loggedVehicles = {}, {}
    local index, remaining = 1, 200
    local skip = {hose=true, nodes=true, components=true, i3dMappings=true,
        rootVehicle=true, rootNode=true, xmlFile=true, specCache=true, mission=true,
        networkTimeInterpolator=true}
    local function logVehicle(vehicle, path)
        self:debug('Hose endpoint reference %s: %s -> %s (%s)', CpUtil.getName(object),
            path, CpUtil.getName(vehicle), tostring(vehicle.configFileName))
        if loggedVehicles[vehicle] then return end
        loggedVehicles[vehicle] = true
        local root = vehicle.rootVehicle or vehicle
        local attacher = vehicle.getAttacherVehicle and vehicle:getAttacherVehicle()
        self:debug('Hose endpoint power %s: turnedOn=%s, canTurnOn=%s, motorStarted=%s, motorState=%s, hasStartMotor=%s, hasSetTurnedOn=%s',
            CpUtil.getName(vehicle), vehicle.getIsTurnedOn and tostring(vehicle:getIsTurnedOn()) or 'not exposed',
            vehicle.getCanBeTurnedOn and tostring(vehicle:getCanBeTurnedOn()) or 'not exposed',
            vehicle.getIsMotorStarted and tostring(vehicle:getIsMotorStarted()) or 'not exposed',
            vehicle.getMotorState and tostring(vehicle:getMotorState()) or 'not exposed',
            tostring(type(vehicle.startMotor)=='function'), tostring(type(vehicle.setIsTurnedOn)=='function'))
        self:debug('Hose endpoint root %s: root=%s, config=%s, motorStarted=%s, motorState=%s, hasStartMotor=%s, attacher=%s',
            CpUtil.getName(vehicle), CpUtil.getName(root), tostring(root.configFileName),
            root.getIsMotorStarted and tostring(root:getIsMotorStarted()) or 'not exposed',
            root.getMotorState and tostring(root:getMotorState()) or 'not exposed',
            tostring(type(root.startMotor)=='function'), attacher and CpUtil.getName(attacher) or 'none')
    end
    local function logMethods(value, path)
        local methods = {}
        local function collect(source)
            if type(source) ~= 'table' then return end
            for key, child in pairs(source) do
                if type(key)=='string' and type(child)=='function' then
                    local lower=string.lower(key)
                    if string.find(lower,'connect',1,true) or string.find(lower,'pump',1,true) or
                        string.find(lower,'umbilical',1,true) then methods[key]=true end
                end
            end
        end
        collect(value)
        local mt=getmetatable(value)
        if type(mt)=='table' then collect(mt.__index) end
        local names={}
        for name in pairs(methods) do table.insert(names,name) end
        table.sort(names)
        if #names>0 then
            self:debug('Hose endpoint API %s: %s: %s',CpUtil.getName(object),path,table.concat(names,', '))
        end
    end
    logVehicle(object,'local device')
    local endpointQueue = {}
    for connectorIndex, entry in pairs(connector.connectors or {}) do
        local hose = type(entry)=='table' and entry.umbilicalHose
        if type(hose)=='table' then
            local path = 'connector.connectors.' .. tostring(connectorIndex) .. '.umbilicalHose'
            logMethods(hose,path)
            if type(hose.connectorsInfo)=='table' then
                table.insert(endpointQueue,{value=hose.connectorsInfo,path=path..'.connectorsInfo',depth=0})
                self:debug('Hose endpoint metadata %s: connector=%s, sourceEnd=%s, fillAmount=%s, draining=%s',
                    CpUtil.getName(object), tostring(connectorIndex), tostring(hose.liquidSourceConnectorType),
                    tostring(hose.liquidFillAmount), tostring(hose.liquidIsDraining))
            end
        end
    end
    if #endpointQueue>0 then queue=endpointQueue end
    while queue[index] and remaining>0 do
        local item=queue[index]
        index=index+1
        local value=item.value
        if not seen[value] and item.depth<=7 then
            seen[value]=true
            logMethods(value,item.path)
            local keys={}
            for key in pairs(value) do
                if type(key)=='string' or type(key)=='number' then table.insert(keys,key) end
            end
            table.sort(keys,function(a,b) return tostring(a)<tostring(b) end)
            for _,key in ipairs(keys) do
                if remaining<=0 then break end
                local child=value[key]
                local path=item.path..'.'..tostring(key)
                if not skip[key] and type(child)~='function' and type(child)~='userdata' then
                    remaining=remaining-1
                    if type(child)=='table' then
                        if child==object or rawget(child,'configFileName') then
                            logVehicle(child,path)
                        elseif not seen[child] then
                            self:debug('Hose connector graph %s: %s=<table>',CpUtil.getName(object),path)
                            table.insert(queue,{value=child,path=path,depth=item.depth+1})
                        end
                    else
                        self:debug('Hose connector graph %s: %s=%s',CpUtil.getName(object),path,tostring(child))
                    end
                end
            end
        end
    end
    if queue[index] then self:debug('Hose endpoint discovery bounded: remaining tables not visited') end

end

--- Runs with and without CP, so a working manual pass provides a reference
--- without disabling the supply guard. Credit is DLC state, not litres or proof
--- of flow. Observe both sides of the work tick to catch transient consumption.
function PumpsAndHosesController.traceDelivery(implement, phase)
    local delivery = implement['spec_pdlc_pumpsAndHosesPack.umbilicalSprayer']
    local root = implement.rootVehicle
    if not implement.isServer or not delivery or not root or not CpDebug.isChannelActive or
        not CpDebug:isChannelActive(CpDebug.DBG_IMPLEMENTS, root) then
        implement.cpPnhDeliveryTrace = nil
        return
    end
    local trace = implement.cpPnhDeliveryTrace
    local cpActive = root.getIsCpActive and root:getIsCpActive() or false
    if trace == nil or trace.cpActive ~= cpActive then
        trace = {cpActive=cpActive, started=g_time, initialCredit=delivery.deliveryCredit}
        implement.cpPnhDeliveryTrace = trace
    end
    local credit = delivery.deliveryCredit
    if type(credit) == 'number' then
        trace.minimum = math.min(trace.minimum or credit, credit)
        trace.maximum = math.max(trace.maximum or credit, credit)
    end
    trace.consumed = trace.consumed or delivery.hasConsumedDeliveryCredit == true
    trace.underPerforming = trace.underPerforming or delivery.isUnderPerforming == true
    if phase ~= 'after' or (trace.lastLog and g_time - trace.lastLog < 1000) then
        return
    end
    local params = implement.spec_sprayer and implement.spec_sprayer.workAreaParameters or {}
    local raw = implement.cpHoseSupplyController and implement.cpHoseSupplyController.tools[implement]
    local fillType, fillLevel = params.sprayFillType, params.sprayFillLevel
    if raw and raw.lastSample == g_time then
        fillType, fillLevel = raw.fillType, raw.fillLevel
    end
    local source = params.sprayVehicle
    local sourceIndex = params.sprayVehicleFillUnitIndex
    local sourceLevel = source and sourceIndex and source.getFillUnitFillLevel and source:getFillUnitFillLevel(sourceIndex)
    local delta = type(credit) == 'number' and type(trace.initialCredit) == 'number' and credit - trace.initialCredit
    CpUtil.debugImplement(CpDebug.DBG_IMPLEMENTS, implement,
        'Hose delivery trace: mode=%s, windowMs=%s, credit=%s, delta=%s, min=%s, max=%s, initialized=%s, consumedNow=%s, consumedSeen=%s, underPerformingNow=%s, underPerformingSeen=%s',
        cpActive and 'CP' or 'MANUAL/OTHER', tostring(g_time - trace.started), tostring(credit), tostring(delta),
        tostring(trace.minimum), tostring(trace.maximum), tostring(delivery.hasInitializedDeliveryCredit),
        tostring(delivery.hasConsumedDeliveryCredit), tostring(trace.consumed),
        tostring(delivery.isUnderPerforming), tostring(trace.underPerforming))
    CpUtil.debugImplement(CpDebug.DBG_IMPLEMENTS, implement,
        'Hose delivery work: mode=%s, speed=%s, turnedOn=%s, material=%s (%s), level=%s, source=%s, sourceUnit=%s, sourceLevel=%s, areaActive=%s, changedArea=%s, totalArea=%s, requestedUsage=%s',
        cpActive and 'CP' or 'MANUAL/OTHER', root.getLastSpeed and tostring(root:getLastSpeed()) or 'not exposed',
        implement.getIsTurnedOn and tostring(implement:getIsTurnedOn()) or 'not exposed',
        PumpsAndHosesController.getMaterialName(fillType), tostring(fillType), tostring(fillLevel),
        source and CpUtil.getName(source) or 'not exposed', tostring(sourceIndex), tostring(sourceLevel),
        tostring(params.isActive), tostring(params.lastChangedArea), tostring(params.lastTotalArea), tostring(params.usage))
    trace.lastLog = g_time
    trace.started = g_time
    trace.initialCredit = credit
    trace.minimum, trace.maximum = nil, nil
    trace.consumed, trace.underPerforming = false, false
end

--- Read-only diagnostics: a tank somewhere in the rig is not proof of flow
--- through the hose. Keep native work-area source and possible tanks separate.
function PumpsAndHosesController:logSupplyDiagnostics()
    if not self.vehicle.isServer or next(self.tools) == nil or
        not CpDebug.isChannelActive or not CpDebug:isChannelActive(CpDebug.DBG_IMPLEMENTS, self.vehicle) then
        return
    end
    if self.lastDiagnosticTime and g_time - self.lastDiagnosticTime < 10000 then
        return
    end
    self.lastDiagnosticTime = g_time
    local logged = {}
    local function logVehicle(object, role)
        if object == nil or logged[object] then
            return
        end
        logged[object] = true
        local turnedOn = object.getIsTurnedOn and tostring(object:getIsTurnedOn()) or 'not exposed'
        local canTurnOn = object.getCanBeTurnedOn and tostring(object:getCanBeTurnedOn()) or 'not exposed'
        self:debug('Hose diagnostic %s: %s, config=%s, turnedOn=%s, canTurnOn=%s',
            role, CpUtil.getName(object), tostring(object.configFileName), turnedOn, canTurnOn)
        if self.isDlcVehicle(object) and not self.diagnosedDevices then
            self.diagnosedDevices = {}
        end
        if self.isDlcVehicle(object) and not self.diagnosedDevices[object] then
            self.diagnosedDevices[object] = true
            for _, event in ipairs({'onDraw', 'onDrawUIInfo'}) do
                for _, listener in ipairs(object.eventListeners and object.eventListeners[event] or {}) do
                    self:debug('Hose UI registration %s: event=%s, class=%s, recognizedDlc=%s',
                        CpUtil.getName(object), event, tostring(listener.className), tostring(self.isDlcSpecialization(listener)))
                end
            end
        end
        self:logConnectorGraph(object)
        -- Inspect exposed state only; do not guess DLC methods or operate pumps
        -- based on proximity. These values identify the real hose/flow API.
        for key, state in pairs(object) do
            if type(key) == 'string' and string.find(string.lower(key), 'spec_pdlc_pumpsandhosespack', 1, true) and
                type(state) == 'table' then
                local shown = 0
                for field, value in pairs(state) do
                    if (type(value) == 'number' or type(value) == 'boolean' or type(value) == 'string') and shown < 30 then
                        self:debug('Hose DLC state %s: %s.%s=%s', CpUtil.getName(object), key, tostring(field), tostring(value))
                        shown = shown + 1
                    end
                end
            end
        end
        if object.getFillUnits and object.getFillUnitFillType and object.getFillUnitFillLevel then
            for index in pairs(object:getFillUnits() or {}) do
                local fillType = object:getFillUnitFillType(index)
                self:debug('Hose diagnostic tank %s[%s]: material=%s (%s), level=%s, capacity=%s',
                    CpUtil.getName(object), tostring(index), self.getMaterialName(fillType), tostring(fillType),
                    tostring(object:getFillUnitFillLevel(index)),
                    object.getFillUnitCapacity and tostring(object:getFillUnitCapacity(index)) or 'not exposed')
            end
        end
    end
    for tool, data in pairs(self.tools) do
        self:debug('Hose diagnostic work area %s: sampleAgeMs=%s, material=%s (%s), level=%s, accepted=%s, source=%s, sourceUnit=%s',
            CpUtil.getName(tool), data.lastSample and tostring(g_time - data.lastSample) or 'NO SAMPLE',
            self.getMaterialName(data.fillType), tostring(data.fillType), tostring(data.fillLevel),
            tostring(data.supplied), data.source and CpUtil.getName(data.source) or 'not exposed', tostring(data.sourceUnit))
        logVehicle(data.source, 'native work-area source')
        for fillType, sources in pairs(tool.spec_sprayer.fillTypeSources or {}) do
            for _, source in pairs(sources) do
                self:debug('Hose diagnostic registered source for %s (%s): %s, unit=%s',
                    self.getMaterialName(fillType), tostring(fillType), CpUtil.getName(source.vehicle), tostring(source.fillUnitIndex))
                logVehicle(source.vehicle, 'registered source (not proof of hose flow)')
            end
        end
    end
    for _, child in pairs(self.vehicle:getChildVehicles()) do
        if self.isDlcVehicle(child) then
            logVehicle(child, 'attached DLC device')
        end
    end
end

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
    local deliveryState = self.getDeliveryState(tool)
    -- The manual reference run processed area with WATER and briefly zero
    -- deliveryCredit. Neither identifies a supply failure in this DLC.
    -- A reported initialized/non-underperforming state is provisional readiness,
    -- not proof of flow. Keep tracing interruption/recovery to validate it.
    local supplied
    if deliveryState ~= nil then
        supplied = deliveryState == 'ready'
    else
        supplied = (params.sprayFillLevel or 0) > 0 and
            (params.sprayFillType == FillType.LIQUIDMANURE or params.sprayFillType == FillType.DIGESTATE)
    end
    -- Ignore isolated DLC shortfalls only after a stable working supply. A
    -- startup/missing/stale sample never gets this grace period. Recovery after
    -- a confirmed outage still requires the existing 1-second stable interval.
    if deliveryState == 'underPerforming' then
        data.shortfallSince = data.shortfallSince or g_time
        if data.supplied and data.availableSince and g_time - data.availableSince >= 1000 and
            data.lastSample and g_time - data.lastSample <= 500 and g_time - data.shortfallSince < 250 then
            supplied = true
        end
    else
        data.shortfallSince = nil
    end
    if data.deliveryState ~= deliveryState then
        self:debug('Hose delivery readiness %s: %s -> %s', CpUtil.getName(tool),
            tostring(data.deliveryState), tostring(deliveryState))
        data.deliveryState = deliveryState
    end
    if data.supplied ~= supplied or data.fillType ~= params.sprayFillType or data.source ~= params.sprayVehicle then
        self:debug('Hose supply %s: available=%s, level=%s, material=%s (%s), source=%s, sourceUnit=%s',
            CpUtil.getName(tool), tostring(supplied), tostring(params.sprayFillLevel),
            self.getMaterialName(params.sprayFillType), tostring(params.sprayFillType),
            params.sprayVehicle and CpUtil.getName(params.sprayVehicle) or 'not exposed', tostring(params.sprayVehicleFillUnitIndex))
    end
    data.fillType = params.sprayFillType
    data.fillLevel = params.sprayFillLevel
    data.source = params.sprayVehicle
    data.sourceUnit = params.sprayVehicleFillUnitIndex
    local tickDt = tool.cpPnhWorkTickDt
    if not data.reserveWaiting and (self.vehicle:getLastSpeed() > 0.1 or data.usagePerSecond == nil) then
        if type(params.usage) == 'number' and type(tickDt) == 'number' and tickDt > 0 then
            data.usagePerSecond = math.max(0, params.usage * 1000 / tickDt)
        elseif type(params.usagePerMin) == 'number' then
            data.usagePerSecond = math.max(0, params.usagePerMin / 60)
        end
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

function PumpsAndHosesController:hasStableSupply(tool)
    local data = self.tools[tool]
    return data ~= nil and data.lastSample ~= nil and g_time - data.lastSample <= 500 and
        data.supplied == true and data.availableSince ~= nil and g_time - data.availableSince >= 1000
end

--- Permission to apply is distinct from permission to stop a turn manoeuvre.
--- TURNING starts before the work-end marker: keep applying until onRaising,
--- and let GIANTS work-area activation decide whether the tool touches ground.
function PumpsAndHosesController:canProcessWorkArea(tool, params)
    if not self.workRequested then return false end
    if not ImplementUtil.isFertilizingEnabled(tool, self.settings) then return true end
    local data = self.tools[tool]
    local brakingWithReserve = data and data.reserveWaiting and self.vehicle:getLastSpeed() > 0.1 and
        data.lastSample and g_time - data.lastSample <= 500
    return (self:hasStableSupply(tool) or brakingWithReserve) and (params.sprayFillLevel or 0) > 0 and
        params.sprayFillType ~= nil and params.sprayFillType ~= FillType.UNKNOWN
end

--- This is the real local fill source, not dimensionless deliveryCredit. Begin
--- braking before depletion, keeping the tool working while the vehicle slows.
--- One percent is a floor; two seconds of reported demand is the initial brake
--- allowance, bounded below a full tank so a replenished buffer can release it.
function PumpsAndHosesController:updateBrakeReserve(tool)
    local data = self.tools[tool]
    if not self.workRequested or not ImplementUtil.isFertilizingEnabled(tool, self.settings) then return false end
    local source, index = data.source, data.sourceUnit
    if not source or not index or not source.getFillUnitCapacity or not data.lastSample or
        g_time - data.lastSample > 500 then return false end
    local capacity = source:getFillUnitCapacity(index)
    if type(capacity) ~= 'number' or capacity <= 0 or type(data.fillLevel) ~= 'number' then return false end
    if not self:isSupplyRequired() and not data.processedLastTick and not data.reserveWaiting then return false end
    local reserve = math.min(capacity * 0.95, math.max(capacity * 0.01, (data.usagePerSecond or 0) * 2))
    local restart = math.min(capacity * 0.99, reserve + math.max(capacity * 0.01, (data.usagePerSecond or 0) * 0.5))
    local before = data.reserveWaiting == true
    if before then
        if data.fillLevel >= restart and self:hasStableSupply(tool) then data.reserveWaiting = false end
    elseif data.fillLevel <= reserve then
        data.reserveWaiting = true
    end
    if before ~= (data.reserveWaiting == true) then
        self:debug('PnH brake reserve %s: hold=%s, level=%.2f, capacity=%.2f, brakeAt=%.2f, resumeAt=%.2f, demandPerSecond=%.2f, speed=%.2f',
            CpUtil.getName(tool), tostring(data.reserveWaiting == true), data.fillLevel, capacity, reserve, restart,
            data.usagePerSecond or 0, self.vehicle:getLastSpeed())
    end
    return data.reserveWaiting == true
end

function PumpsAndHosesController:canContinueWork()
    if not self.workRequested or next(self.tools) == nil then return true end
    -- Check action completion plus a stable interval, rather than adding a
    -- guessed animation duration. Repeated lowering notifications do not restart it.
    for _, action in ipairs(self.vehicle.actionController and self.vehicle.actionController.actions or {}) do
        local source = action.getSourceVehicle and action:getSourceVehicle()
        if source and self.isDlcVehicle(source) and
            (action.name == 'lowerToolCarrier' or action.name == 'lowerFoldable') and action.getIsFinished and
            not action:getIsFinished(1) then
            self.lowerReadySince = nil
            return false
        end
    end
    for _, child in pairs(self.vehicle:getChildVehicles()) do
        if self.isDlcVehicle(child) and child.getIsAIPreparingToDrive and child:getIsAIPreparingToDrive() then
            self.lowerReadySince = nil
            return false
        end
    end
    for tool in pairs(self.tools) do
        if tool.getAIRequiresTurnOn and tool:getAIRequiresTurnOn() and tool.getIsTurnedOn and
            not tool:getIsTurnedOn() then
            self.lowerReadySince = nil
            return false
        end
    end
    self.lowerReadySince = self.lowerReadySince or g_time
    return g_time - self.lowerReadySince >= 250
end

function PumpsAndHosesController:isWaitingForTool(tool)
    if not self:isSupplyRequired() or not ImplementUtil.isFertilizingEnabled(tool, self.settings) then
        return false
    end
    return not self:hasStableSupply(tool)
end

function PumpsAndHosesController:getDriveData()
    self:updateSuppliers()
    if self.workRequested then
        self:logSupplyDiagnostics()
    end
    local waiting = false
    for tool in pairs(self.tools) do
        local reserve = self:updateBrakeReserve(tool)
        waiting = waiting or self:isWaitingForTool(tool) or reserve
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
    local strategy = self.driveStrategy
    local waitingForTool = not waiting and next(self.tools) ~= nil and strategy and strategy.states and
        strategy.states.WAITING_FOR_LOWER ~= nil and strategy.state == strategy.states.WAITING_FOR_LOWER
    if waitingForTool then
        self:setInfoText(InfoTextManager.WAITING_FOR_HOSE_TOOL)
    else
        self:clearInfoText(InfoTextManager.WAITING_FOR_HOSE_TOOL)
    end
    self.waiting = waiting
    return nil, nil, nil, waiting and 0 or nil
end

function PumpsAndHosesController:onStart()
    self.suppliersEnabled=true
    self:updateSuppliers()
    if next(self.tools) ~= nil then
        self:setInfoText(InfoTextManager.WAITING_FOR_HOSE_TOOL)
    end
end

--- Dispatch only this DLC carrier action. Full AI turn events would also invoke
--- specialization callbacks (e.g. plow rotation), which CP handles separately.
function PumpsAndHosesController:setCarrierLowered(lowered)
    local actionController = self.vehicle.actionController
    if not self.vehicle.isServer or actionController == nil or self.carrierLowered == lowered then
        return
    end
    self.carrierLowered = lowered
    self:debug('PnH lift lifecycle: requestedLowered=%s, mode=%s', tostring(lowered), liftMode(self.vehicle))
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
    if not self.workRequested then self.lowerReadySince = nil end
    self.workRequested = true
    self:setCarrierLowered(true)
end

function PumpsAndHosesController:onRaising()
    self.workRequested = false
    self.lowerReadySince = nil
    for _, data in pairs(self.tools) do
        data.availableSince = nil
        data.lastSample = nil
        data.shortfallSince = nil
        data.reserveWaiting = nil
        data.processedLastTick = nil
    end
    self:setCarrierLowered(false)
    self:clearInfoText(InfoTextManager.WAITING_FOR_HOSE_SUPPLY)
    self:clearInfoText(InfoTextManager.WAITING_FOR_HOSE_TOOL)
end

function PumpsAndHosesController:onFinished()
    self:debug('PnH lift lifecycle: onFinished, mode=%s', liftMode(self.vehicle))
    self:onRaising()
    self:releaseSuppliers()
end

function PumpsAndHosesController:delete()
    self:debug('PnH lift lifecycle: delete, mode=%s', liftMode(self.vehicle))
    self:releaseSuppliers()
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

-- Work-area processing callbacks may stop while stationary, but GIANTS still
-- refreshes workAreaParameters in onStartWorkAreaProcessing every update tick.
-- Read after the complete tick (including DLC listeners); if an area processed
-- this tick, its pre-CP-suppression sample already takes precedence.
local function onWorkAreaUpdateTick(implement, superFunc, dt, ...)
    if implement.cpHoseSupplyController then implement.cpPnhWorkTickDt = dt end
    PumpsAndHosesController.traceDelivery(implement, 'before')
    superFunc(implement, dt, ...)
    local controller = implement.cpHoseSupplyController
    if controller and implement.isServer and implement.spec_sprayer then
        local params = implement.spec_sprayer.workAreaParameters
        if params then
            controller:sample(implement, params)
            local data = controller.tools[implement]
            if data then data.processedLastTick = params.isActive == true end
        end
    end
    PumpsAndHosesController.traceDelivery(implement, 'after')
    PumpsAndHosesController.traceLiftState(implement)
end
WorkArea.onUpdateTick = Utils.overwrittenFunction(WorkArea.onUpdateTick, onWorkAreaUpdateTick)
