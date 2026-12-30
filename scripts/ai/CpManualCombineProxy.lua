--- Proxy that mimics the AIDriveStrategyCombineCourse interface for manually-driven
--- combines, so the existing unloader strategy can interact with them without nil checks.
---@class CpManualCombineProxy
CpManualCombineProxy = CpObject()

CpManualCombineProxy.activeCalls = {}
CpManualCombineProxy.DYNAMIC_COURSE_LENGTH = 100
CpManualCombineProxy.COURSE_REFRESH_INTERVAL = 2000

function CpManualCombineProxy:init(vehicle)
    self.vehicle = vehicle
    self.unloader = CpTemporaryObject(nil)
    self.timeToCallUnloader = CpTemporaryObject(true)
    self.dynamicCourse = nil
    self.lastCourseRefreshTime = 0
    self.measuredBackDistance = 5

    self:findPipeImplement()
    self:measureBackDistance()
    self:refreshDynamicCourse()

    CpManualCombineProxy.activeCalls[vehicle] = self
end

function CpManualCombineProxy:delete()
    self:setNoUnloaderAvailable(false)
    CpManualCombineProxy.activeCalls[self.vehicle] = nil
    self.dynamicCourse = nil
    local unloader = self:getAssignedUnloader()
    self.assignedUnloader = nil
    self.unloader:reset()
    if unloader and unloader.combineToUnload == self.vehicle then
        unloader:startWaitingForSomethingToDo()
    end
end

function CpManualCombineProxy:findPipeImplement()
    self.pipeImplement = nil
    self.pipeSpec = nil
    for _, childVehicle in ipairs(self.vehicle:getChildVehicles()) do
        -- Use the same combine/pipe pair that makes the manual call available.
        -- A tractor or another attachment may have an unrelated transfer pipe.
        if childVehicle.spec_combine and childVehicle.spec_pipe then
            self.pipeImplement = childVehicle
            self.pipeSpec = childVehicle.spec_pipe
            break
        end
    end
    if not self.pipeSpec and self.vehicle.spec_combine and self.vehicle.spec_pipe then
        self.pipeImplement = self.vehicle
        self.pipeSpec = self.vehicle.spec_pipe
    end
end

function CpManualCombineProxy:measureBackDistance()
    local backMarkerNode, _, _, backMarkerOffset = Markers.getBackMarkerNode(self.vehicle)
    if backMarkerOffset then
        self.measuredBackDistance = math.abs(backMarkerOffset)
    end
end

--- Generates a straight course from the combine's current position and heading.
function CpManualCombineProxy:refreshDynamicCourse()
    self.dynamicCourse = Course.createStraightForwardCourse(self.vehicle,
        self.DYNAMIC_COURSE_LENGTH, 0, self.vehicle:getAIDirectionNode())
    self.lastCourseRefreshTime = g_time
end

function CpManualCombineProxy:update(dt)
    if g_time - self.lastCourseRefreshTime > self.COURSE_REFRESH_INTERVAL then
        self:refreshDynamicCourse()
    end
    if self:isManualChopper() then ManualChopperFollower.recordPosition(self) end
    self:callUnloaderWhenNeeded()
end

------------------------------------------------------------------------------------------------------------------------
-- Unloader calling: simplified version that always calls with the combine's current position
------------------------------------------------------------------------------------------------------------------------
function CpManualCombineProxy:callUnloaderWhenNeeded()
    if (self:isManualChopper() and self:isReversing()) or not self:isReadyToUnload() then
        self:setNoUnloaderAvailable(false)
        return
    end
    if not self.timeToCallUnloader:get() then
        return
    end
    self.timeToCallUnloader:set(false, 1500)

    if self:getAssignedUnloader() then
        self:setNoUnloaderAvailable(false)
        return
    end

    local bestUnloader = self:findUnloader()
    local accepted = false
    if bestUnloader then
        local strategy = bestUnloader:getCpDriveStrategy()
        if strategy and strategy.call then
            accepted = strategy:call(self.vehicle, nil) == true and self:getAssignedUnloader() == strategy
        end
    end
    -- Keep the call active: another unloader may become free on a later update.
    -- The existing info-text stream carries this server-owned state to MP clients.
    self:setNoUnloaderAvailable(not accepted)
end

function CpManualCombineProxy:setNoUnloaderAvailable(active)
    local infoText = InfoTextManager and InfoTextManager.NO_MANUAL_UNLOADER_AVAILABLE
    if self.vehicle == nil or infoText == nil then return end
    if active then
        if self.vehicle.setCpInfoTextActive then self.vehicle:setCpInfoTextActive(infoText) end
    else
        if self.vehicle.resetCpActiveInfoText then self.vehicle:resetCpActiveInfoText(infoText) end
    end
end

function CpManualCombineProxy:findUnloader()
    local bestScore = -math.huge
    local bestUnloader
    for _, vehicle in pairs(g_currentMission.vehicleSystem.vehicles) do
        -- Keep helpers from unrelated MP farms out of this assignment. GIANTS
        -- access rules retain access granted through farm cooperation/contracts.
        if AIDriveStrategyUnloadCombine.isActiveCpCombineUnloader(vehicle) and
                g_currentMission.accessHandler:canFarmAccess(self.vehicle:getOwnerFarmId(), vehicle) then
            local x, _, z = getWorldTranslation(self.vehicle.rootNode)
            local driveStrategy = vehicle:getCpDriveStrategy()
            if driveStrategy:isServingPosition(x, z, 10) then
                local fillPct = driveStrategy:getFillLevelPercentage()
                if driveStrategy:isAllowedToBeCalled() and fillPct < 99 then
                    local dist, _ = driveStrategy:getDistanceAndEteToVehicle(self.vehicle)
                    local score = fillPct - 0.1 * dist
                    if score > bestScore then
                        bestUnloader = vehicle
                        bestScore = score
                    end
                end
            end
        end
    end
    return bestUnloader
end

------------------------------------------------------------------------------------------------------------------------
-- Interface methods that mimic AIDriveStrategyCombineCourse for the unloader
------------------------------------------------------------------------------------------------------------------------

--- A manual call owns its helper even while startup/pathfinding delays drive updates.
--- The temporary registration heartbeat alone must not release that assignment.
function CpManualCombineProxy:getAssignedUnloader()
    local driver = self.assignedUnloader or self.unloader:get()
    if driver and driver.vehicle and not driver.vehicle.isDeleted and not driver.vehicle.isDeleting and
            driver.vehicle:getCpDriveStrategy() == driver and driver.combineToUnload == self.vehicle then
        return driver
    end
    self.assignedUnloader = nil
    self.unloader:reset()
end

function CpManualCombineProxy:registerUnloader(driver)
    if CpManualCombineProxy.activeCalls[self.vehicle] ~= self then return false end
    local assigned = self:getAssignedUnloader()
    if assigned and assigned ~= driver then return false end
    if driver.combineToUnload ~= self.vehicle then return false end
    self.assignedUnloader = driver
    self.unloader:set(driver, 1000)
    self:setNoUnloaderAvailable(false)
    return true
end

function CpManualCombineProxy:deregisterUnloader(driver, noEventSend)
    if self.assignedUnloader == driver or self.unloader:get() == driver then
        self.assignedUnloader = nil
        self.unloader:reset()
        self._manualUnloadPipeOpened = nil
        self._wasDischarging = nil
        self._dischargeOffTime = nil
    end
end

function CpManualCombineProxy:hasAutoAimPipe()
    if self.pipeSpec then
        return (self.pipeSpec.numAutoAimingStates or 0) > 0
    end
    return false
end

function CpManualCombineProxy:getFillType()
    if self.pipeImplement and self.pipeImplement.getDischargeNodeByIndex then
        local dischargeNode = self.pipeImplement:getDischargeNodeByIndex(
            self.pipeImplement:getPipeDischargeNodeIndex())
        if dischargeNode then
            return self.pipeImplement:getFillUnitFillType(dischargeNode.fillUnitIndex)
        end
    end
    return FillType.UNKNOWN
end

function CpManualCombineProxy:isDischarging()
    if self.pipeImplement and self.pipeImplement.getDischargeState then
        return self.pipeImplement:getDischargeState() ~= Dischargeable.DISCHARGE_STATE_OFF
    end
    return false
end

function CpManualCombineProxy:getPipeOffset(additionalOffsetX, additionalOffsetZ)
    local pipeOffsetX, pipeOffsetZ = 0, 0
    if self.pipeSpec and not self:isManualChopper() and not self:hasAutoAimPipe() then
        -- Measured during vehicle setup, independently of a CP fieldwork job.
        -- A folded pipe node is not the receiving position for an approaching trailer.
        local settings = self.vehicle:getCpSettings()
        -- Match the unloader's existing sign convention: positive moves right.
        -- This is an additional receiver offset, never a change to the pipe measurement.
        pipeOffsetX = settings.pipeOffsetX:getValue() - settings.manualCombineUnloaderOffsetX:getValue()
        pipeOffsetZ = settings.pipeOffsetZ:getValue()
    elseif self.pipeSpec then
        local pipeNode = self.pipeSpec.nodes and self.pipeSpec.nodes[1]
        if pipeNode and pipeNode.node and entityExists(pipeNode.node) then
            pipeOffsetX, _, pipeOffsetZ = localToLocal(pipeNode.node,
                self.vehicle:getAIDirectionNode(), 0, 0, 0)
        else
            pipeOffsetX = self.vehicle:getCpSettings().pipeOffsetX:getValue()
            pipeOffsetZ = self.vehicle:getCpSettings().pipeOffsetZ:getValue()
        end
    end
    return pipeOffsetX + (additionalOffsetX or 0), pipeOffsetZ + (additionalOffsetZ or 0), self:hasAutoAimPipe()
end

function CpManualCombineProxy:isPipeMoving()
    if self.pipeSpec then
        return self.pipeSpec.currentState == 0
    end
    return false
end

function CpManualCombineProxy:getPipeOffsetReferenceNode()
    return self.vehicle:getAIDirectionNode()
end

function CpManualCombineProxy:getAreaToAvoid()
    return nil
end

function CpManualCombineProxy:getMeasuredBackDistance()
    return self.measuredBackDistance
end

function CpManualCombineProxy:getFieldworkCourse()
    return self.dynamicCourse
end

function CpManualCombineProxy:getClosestFieldworkWaypointIx()
    return 1
end

function CpManualCombineProxy:getWorkWidth()
    if self.vehicle.getCourseGeneratorSettings then
        local settings = self.vehicle:getCourseGeneratorSettings()
        if settings and settings.workWidth then
            return settings.workWidth:getValue()
        end
    end
    return 6
end

function CpManualCombineProxy:isManualChopper()
    return self.pipeImplement ~= nil and ImplementUtil.isChopper(self.pipeImplement) == true
end

function CpManualCombineProxy:getFruitAtSides()
    -- Compatibility interface: manual-chopper following uses its own actual lane
    -- checks. Only calculate the old remote samples if another caller requests them.
    if self:isManualChopper() and (not self.nextFruitCheck or g_time >= self.nextFruitCheck) then
        self.nextFruitCheck = g_time + ManualChopperFollower.PARAMETERS.SIDE_CHECK_MS
        self:checkChopperFruit()
    end
    return self.fruitLeft, self.fruitRight
end

function CpManualCombineProxy:checkChopperFruit()
    local width = self:getWorkWidth()
    local reference = self.vehicle:getAIDirectionNode()
    local function sample(side)
        local amount = 0
        for _, forward in ipairs({0, 5, 10}) do
            local x, _, z = localToWorld(reference, side * width, 0, forward)
            local found, density = PathfinderUtil.hasFruit(x, z, 1, 1)
            if found == false then density = 0 end
            if type(density) ~= 'number' then return nil end
            amount = amount + density
        end
        return amount
    end
    self.fruitLeft, self.fruitRight = sample(1), sample(-1)
end

------------------------------------------------------------------------------------------------------------------------
-- State queries: safe defaults for a manually-driven combine
------------------------------------------------------------------------------------------------------------------------

function CpManualCombineProxy:isWaitingForUnload()
    -- Return true only when the combine is actually stopped so the unloader strategy
    -- transitions correctly between moving-combine and stopped-combine unload states,
    -- and so the deadlock detector does not misfire when the grain cart is simply pausing.
    return AIUtil.isStopped(self.vehicle)
end

function CpManualCombineProxy:isWaitingForUnloadAfterPulledBack()
    return false
end

function CpManualCombineProxy:isWaitingForUnloadAfterCourseEnded()
    return false
end

function CpManualCombineProxy:willWaitForUnloadToFinish()
    if self:isManualChopper() then return false end
    local stopped = AIUtil.isStopped(self.vehicle)
    if stopped then
        -- Debounce: only report "waiting" after the combine has been stopped for 3+ continuous seconds.
        -- A momentary GPS micro-correction or terrain hitch would otherwise cause isInFrontAndAligned-
        -- ToMovingCombine() to return false, which combined with the grain cart being in the normal
        -- forward-of-direction-node unloading position (dz>0) kills isBehindAndAlignedToCombine() too,
        -- triggering the dreaded startWaitingForSomethingToDo() â†’ tarp cycle.
        if not self._stoppedSinceTime then
            self._stoppedSinceTime = g_time
            CpUtil.debugVehicle(CpDebug.DBG_UNLOAD_COMBINE, self.vehicle,
                'CpManualCombineProxy:willWaitForUnloadToFinish: combine stopped, starting 3s debounce')
        end
        local waitingLongEnough = g_time - self._stoppedSinceTime > 3000
        if waitingLongEnough then
            CpUtil.debugVehicle(CpDebug.DBG_UNLOAD_COMBINE, self.vehicle,
                'CpManualCombineProxy:willWaitForUnloadToFinish: combine stopped >3s, returning true')
        end
        return waitingLongEnough
    else
        if self._stoppedSinceTime then
            CpUtil.debugVehicle(CpDebug.DBG_UNLOAD_COMBINE, self.vehicle,
                'CpManualCombineProxy:willWaitForUnloadToFinish: combine moving again (was stopped %.1fs)',
                (g_time - self._stoppedSinceTime) / 1000)
        end
        self._stoppedSinceTime = nil
        return false
    end
end

function CpManualCombineProxy:alwaysNeedsUnloader()
    return self:isManualChopper()
end

function CpManualCombineProxy:isReadyToUnload(noUnloadWithPipeInFruit)
    if not self.pipeSpec then return false end
    if not self:isManualChopper() and not self:hasAutoAimPipe() then
        -- This query also gates assignment and the handover after pathfinding.
        -- A fixed pipe may stay folded until the unloader has arrived.
        if self.pipeSpec.currentState == PipeController.PIPE_STATE_OPEN then
            self._manualUnloadPipeOpened = true
        end
        local node = self.pipeImplement:getDischargeNodeByIndex(self.pipeImplement:getPipeDischargeNodeIndex())
        return node ~= nil and self.pipeImplement:getFillUnitFillLevel(node.fillUnitIndex) > 0
    end
    if self:isPipeMoving() then return false end
    if self.pipeSpec.numStates > 1 and self.pipeSpec.currentState ~= PipeController.PIPE_STATE_OPEN then
        return false
    end
    if self:isManualChopper() then return true end
    local dischargeNode = self.pipeImplement:getDischargeNodeByIndex(self.pipeImplement:getPipeDischargeNodeIndex())
    return dischargeNode ~= nil and self.pipeImplement:getFillUnitFillLevel(dischargeNode.fillUnitIndex) > 0
end

function CpManualCombineProxy:isTurning()
    return false
end

function CpManualCombineProxy:isTurningButNotEndingTurn()
    return false
end

function CpManualCombineProxy:isTurnForwardOnly()
    return false
end

function CpManualCombineProxy:getTurnCourse()
    return nil
end

function CpManualCombineProxy:isFinishingRow()
    return false
end

function CpManualCombineProxy:isAboutToTurn()
    return false
end

function CpManualCombineProxy:isAboutToReturnFromPocket()
    return false
end

function CpManualCombineProxy:isManeuvering()
    return false
end

function CpManualCombineProxy:isOnHeadland(n)
    return false
end

function CpManualCombineProxy:isReversing()
    return AIUtil.isReversing(self.vehicle)
end

function CpManualCombineProxy:isIdle()
    return false
end

function CpManualCombineProxy:hold(ms)
end

function CpManualCombineProxy:requestToIgnoreProximity(vehicle)
end

function CpManualCombineProxy:requestToMoveForward(requestingVehicle)
end

function CpManualCombineProxy:reconfirmRendezvous()
end

function CpManualCombineProxy:hasRendezvousWith(unloader)
    return false
end

function CpManualCombineProxy:getTurnArea()
    return nil, nil
end

function CpManualCombineProxy:isUnloadFinished()
    if self:isManualChopper() then return false end
    local fixedPipe = not self:hasAutoAimPipe()
    if fixedPipe and self.pipeSpec and self.pipeSpec.currentState == PipeController.PIPE_STATE_OPEN then
        self._manualUnloadPipeOpened = true
    end
    -- Arriving with an unopened fixed pipe is not a completed unload. Once it
    -- has opened, retain the existing close-to-finish behaviour and debounce.
    local pipeClosed = self.pipeSpec and self.pipeSpec.numStates > 1 and
        self.pipeSpec.currentState == PipeController.PIPE_STATE_CLOSED and
        (not fixedPipe or self._manualUnloadPipeOpened == true)
    local node = self.pipeImplement and self.pipeImplement:getDischargeNodeByIndex(
        self.pipeImplement:getPipeDischargeNodeIndex())
    local empty = node and self.pipeImplement:getFillUnitFillLevel(node.fillUnitIndex) <= 0
    if self:isDischarging() and not empty and not pipeClosed then
        self._wasDischarging = true
        self._dischargeOffTime = nil
        return false
    end
    -- A temporary loss of the trailer is not a completed unload with material left.
    if not pipeClosed and not (empty and self._wasDischarging) then
        self._dischargeOffTime = nil
        return false
    end
    self._dischargeOffTime = self._dischargeOffTime or g_time
    return g_time - self._dischargeOffTime >= 2000
end

function CpManualCombineProxy:getFillLevelPercentage()
    -- The farmer is in full control. Fill level must never cause the grain cart to leave â€”
    -- the only valid exit is the pipe closing (isUnloadFinished). Always report full.
    return 1
end

function CpManualCombineProxy:isTurningOnHeadland()
    return false
end

function CpManualCombineProxy:getTurnStartWpIx()
    return 1
end

function CpManualCombineProxy:isProcessingFruit()
    return false
end

--- Marker so the unloader strategy can identify this as a manual-combine proxy
--- purely from the strategy object, without re-querying the vehicle.
function CpManualCombineProxy:isManualProxy()
    return true
end

function CpManualCombineProxy:isWaitingInPocket()
    return false
end

function CpManualCombineProxy:isActiveCpCombine()
    return true
end

function CpManualCombineProxy:getUnloadTargetType()
    return nil
end
