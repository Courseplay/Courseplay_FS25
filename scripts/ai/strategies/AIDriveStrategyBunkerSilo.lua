--[[
This file is part of Courseplay (https://github.com/Courseplay/courseplay)
Copyright (C) 2022 Peter Vaiko

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <http://www.gnu.org/licenses/>.
]]

--- Drive strategy for bunker silos.
---@class AIDriveStrategyBunkerSilo : AIDriveStrategyCourse
AIDriveStrategyBunkerSilo = CpObject(AIDriveStrategyCourse)

AIDriveStrategyBunkerSilo.myStates = {
    WAITING_FOR_SILO_PARTNER = {fuelSaveAllowed = true},
    DRIVING_TO_SILO = {},
    DRIVING_TO_PARK_POSITION = {},
    WAITING_AT_PARK_POSITION = {fuelSaveAllowed = true},
    WAITING_FOR_PREPARING = {fuelSaveAllowed = true},
    DRIVING_INTO_SILO = {},
    BRAKING_FOR_MATERIAL_DROP = {},
	DRIVING_OUT_OF_SILO = {},
    DRIVING_TURN = {},
    DRIVING_TEMPORARY_OUT_OF_SILO = {}
}

AIDriveStrategyBunkerSilo.siloEndProximitySensorRange = 4
AIDriveStrategyBunkerSilo.isStuckMs = 1000 * 15
AIDriveStrategyBunkerSilo.isStuckBackOffset = 12
AIDriveStrategyBunkerSilo.maxDriveIntoTheSiloAttempts = 2
AIDriveStrategyBunkerSilo.endReachedOffset = 3
AIDriveStrategyBunkerSilo.sameLaneApproachMargin = 4
AIDriveStrategyBunkerSilo.firstReliefBackDistance = 3

function AIDriveStrategyBunkerSilo:init(task, job)
    AIDriveStrategyCourse.init(self, task, job)
    AIDriveStrategyCourse.initStates(self, AIDriveStrategyBunkerSilo.myStates)
    self.state = self.states.INITIAL

    self.debugChannel = CpDebug.DBG_SILO
	self.silo = nil
    self.siloController = nil
    self.drivingForwardsIntoSilo = true
    self.turnNode = CpUtil.createNode("turnNode", 0, 0, 0)

    self.isStuckTimer = Timer.new(self.isStuckMs)
    self.driveIntoSiloAttempts = 0
end

function AIDriveStrategyBunkerSilo:delete()
    CpSiloWorkCoordinator.unregister(self)
    self.silo:resetTarget(self.vehicle)
    self.isStuckTimer:delete()
    if self.parkNode then 
        CpUtil.destroyNode(self.parkNode)
        self.parkNode = nil
    end
    if self.turnNode then 
        CpUtil.destroyNode(self.turnNode)
        self.turnNode = nil
    end

    AIDriveStrategyCourse.delete(self)
end

function AIDriveStrategyBunkerSilo:startWithoutCourse(jobParameters)
    self.vehicle.cpSiloDropDebug = nil
    self:info('Starting bunker silo mode.')
    -- to always have a valid course (for the traffic conflict detector mainly)
    self.course = Course.createStraightForwardCourse(self.vehicle, 25)
    self:startCourse(self.course, 1)
    if self.silo == nil then 
        self:info("Bunker silo is nil!")
        self.vehicle:stopCurrentAIJob(AIMessageErrorUnknown.new())
        return
    end

    self.stopWithCompactedSilo = jobParameters.stopWithCompactedSilo:getValue()
    self.waitAtParkPosition = jobParameters.waitAtParkPosition:getValue()
    self:debug("Wait at park position: %s", tostring(jobParameters.waitAtParkPosition:getValue()))
    if self.leveler then 
        local directionNode = self.vehicle:getAIDirectionNode()
        local _, _, dz = localToLocal(self.leveler.rootNode, directionNode, 0, 0, 0)
        if dz < 0 then
            self.drivingForwardsIntoSilo = false
        end
    else 
        self:debug("Should drive forwards into the silo: %s", tostring(jobParameters.drivingForwardsIntoSilo:getValue()))
        self.drivingForwardsIntoSilo = jobParameters.drivingForwardsIntoSilo:getValue()
    end

    --- Proximity sensor to detect the silo end wall.
    if self.drivingForwardsIntoSilo then
        self.siloEndProximitySensor = SingleForwardLookingProximitySensorPack(self.vehicle, self.frontMarkerNode, 
                                                                    self.siloEndProximitySensorRange, 1)
        local x, _, z = getWorldTranslation(self.frontMarkerNode)
        local dirX, _, dirZ = localDirectionToWorld(self.frontMarkerNode, 0, 0, 1)
        local yRot = MathUtil.getYRotationFromDirection(dirX, dirZ)
        self.siloEndDetectionMarker = CpUtil.createNode("siloEndDetectionMarker", x, z, yRot)
    else
        self.siloEndProximitySensor = SingleBackwardLookingProximitySensorPack(self.vehicle, self.backMarkerNode, 
                                                                    self.siloEndProximitySensorRange, 1)
        local x, _, z = getWorldTranslation(self.backMarkerNode)
        local dirX, _, dirZ = localDirectionToWorld(self.backMarkerNode, 0, 0, -1)
        local yRot = MathUtil.getYRotationFromDirection(dirX, dirZ)
        self.siloEndDetectionMarker = CpUtil.createNode("siloEndDetectionMarker", x, z, yRot)
    end

    --- Setup the silo controller, that handles the driving conditions and coordinations.
	self.siloController = self.silo:setupLevelerTarget(self.vehicle, self, self.siloEndDetectionMarker)
    if self.vehicle.isServer then
        local accepted,reason=CpSiloWorkCoordinator.register(self)
        if not accepted then
            self:info('Silo team: cannot start: %s',reason)
            self.vehicle:stopCurrentAIJob(AIMessageErrorUnknown.new())
            return
        end
    end
end

function AIDriveStrategyBunkerSilo:getGeneratedCourse()
    return nil    
end

-----------------------------------------------------------------------------------------------------------------------
--- Implement handling
-----------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyBunkerSilo:initializeImplementControllers(vehicle)
    self.leveler = self:addImplementController(vehicle, LevelerController, Leveler, {})
    self:addImplementController(vehicle, BunkerSiloCompacterController, BunkerSiloCompacter, {})
    self:addImplementController(vehicle, MotorController, Motorized, {})
    self:addImplementController(vehicle, WearableController, Wearable, {})
    self:addImplementController(vehicle, FoldableController, Foldable, {})
end

function AIDriveStrategyBunkerSilo:isFuelSaveAllowed()
    return self.state.properties.fuelSaveAllowed or AIDriveStrategyCourse.isFuelSaveAllowed(self)
end

-----------------------------------------------------------------------------------------------------------------------
--- Static parameters (won't change while driving)
-----------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyBunkerSilo:setAllStaticParameters()
    AIDriveStrategyCourse.setAllStaticParameters(self)
    Markers.setMarkerNodes(self.vehicle)

    self.frontMarkerNode, self.backMarkerNode, self.frontMarkerDistance, self.backMarkerDistance = 
        Markers.getMarkerNodes(self.vehicle)

    self.proximityController:registerIgnoreObjectCallback(self, self.ignoreProximityObject)


    self.isStuckTimer:setFinishCallback(function ()
            if self.frozen or self:isWaitingForLevelerHeight() or self:isBrakingForMaterialDrop() or self.materialDropPending or self:isWaitingForSiloTraffic() or CpSiloWorkCoordinator.pauseForPartner(self) then 
                return
            end
            self:debug("is stuck, trying to drive out of the silo.")
            if self:isTemporaryOutOfSiloDrivingAllowed() then 
                if self.driveIntoSiloAttempts >= self.maxDriveIntoTheSiloAttempts then
                    self:debug("Max attempts reached, trying a new approach.")
                    self:startDrivingOutOfSilo(true)
                else
                    self:startDrivingTemporaryOutOfSilo()
                end
            elseif self.state == self.states.DRIVING_INTO_SILO and self.siloController:hasNearbyUnloader() and self:isDrivingToParkPositionAllowed() then
                self:debug("Found an unloader nearby and is stuck, so immediately leave the silo.")
                self:startDrivingOutOfSilo()
            end
        end)

end

function AIDriveStrategyBunkerSilo:setSilo(silo)
    ---@type CpBunkerSilo
	self.silo = silo	
end

function AIDriveStrategyBunkerSilo:setAIVehicle(vehicle, jobParameters)
    AIDriveStrategyCourse.setAIVehicle(self, vehicle, jobParameters)
    local parkPosition = jobParameters.startPosition
    if parkPosition ~= nil and parkPosition.x ~= nil and parkPosition.z ~= nil and parkPosition.angle ~= nil then
        self.parkNode = CpUtil.createNode("parkNode", parkPosition.x, parkPosition.z, parkPosition.angle)
        self:debug("Valid park position set.")
    end
end

-----------------------------------------------------------------------------------------------------------------------
--- Event listeners
-----------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyBunkerSilo:onWaypointPassed(ix, course)
    if course:isLastWaypointIx(ix) then
        if self.state == self.states.DRIVING_INTO_SILO then 
            self:startDrivingOutOfSilo()
        elseif self.state == self.states.DRIVING_OUT_OF_SILO then 
            if self:isDrivingToParkPositionAllowed() and self.siloController:hasNearbyUnloader() then
                --- Only allow driving to park position here for now, as the silo interferes with the pathfinder.
                self.pendingSiloTarget = nil
                self:startPathfindingToParkPosition()
            else
                self:startTransitionToNextLane()
            end
        elseif self.state == self.states.DRIVING_TURN then 
            self.ppc:setNormalLookaheadDistance()
            local course = self:getRememberedCourseAndIx()
            self:startDrivingIntoSilo(course)
        elseif self.state == self.states.DRIVING_TO_SILO then
            local course = self:getRememberedCourseAndIx()
            self:startDrivingIntoSilo(course)
            self.vehicle:raiseAIEvent('onAIFieldWorkerPrepareForWork', 'onAIImplementPrepareForWork')
        elseif self.state == self.states.DRIVING_TO_PARK_POSITION then
            self.state = self.states.WAITING_AT_PARK_POSITION
            if self.siloWorkGroup then
                self.siloWorkGroup.maneuver=nil
                self.workLane=nil;self.workPhase='park'
            end
        elseif self.state == self.states.DRIVING_TEMPORARY_OUT_OF_SILO then
            local course = self:getRememberedCourseAndIx()
            self:startDrivingIntoSilo(course)
        end
    end
end

function AIDriveStrategyBunkerSilo:getDriveData(dt, vX, vY, vZ)
    local moveForwards = not self.ppc:isReversing()
    local gx, gz, maxSpeed

    if not moveForwards then
        gx, gz, maxSpeed = self:getReverseDriveData()
       -- self:setMaxSpeed(maxSpeed)
    else
        gx, _, gz = self.ppc:getGoalPointPosition()
    end

    local moveForwards = not self.ppc:isReversing()
    self:updateLowFrequencyImplementControllers()
    CpSiloWorkCoordinator.update(self)
    if not CpSiloWorkCoordinator.pauseForPartner(self) then
        if not self:isWaitingForSiloTraffic() then self:clearInfoText(InfoTextManager.WAITING_FOR_SILO_PARTNER) end
        self:updateMaterialDropDetection()
        self:drive(dt)
    else
        self:setMaxSpeed(0)
        self:setInfoText(InfoTextManager.WAITING_FOR_SILO_PARTNER)
        self.isStuckTimer:stop()
    end
    AIDriveStrategyFieldWorkCourse.setAITarget(self)

	self:setMaxSpeed(self.settings.bunkerSiloSpeed:getValue())

    self:checkProximitySensors(moveForwards)

    if self:isWaitingForLevelerHeight() or self:isBrakingForMaterialDrop() or self.materialDropPending or self:isWaitingForSiloTraffic() or CpSiloWorkCoordinator.pauseForPartner(self) then
        -- A scheduled lowering/data hold is not a failed pushing attempt.
        -- Discard elapsed stuck time so it cannot fire immediately after release.
        self.isStuckTimer:stop()
    elseif self:isTemporaryOutOfSiloDrivingAllowed() then
        self.isStuckTimer:startIfNotRunning()
    end

    if self.siloController:hasNearbyUnloader() then 
        if not self:isDrivingToParkPositionAllowed() then 
            self:setMaxSpeed(0) -- Waiting for unloader
            self:setInfoText(InfoTextManager.WAITING_FOR_UNLOADER)
        end
    elseif not self:isDrivingToParkPositionAllowed() then
        self:clearInfoText(InfoTextManager.WAITING_FOR_UNLOADER)
    end
    
    if self.vehicle:getIsAIPreparingToDrive() then 
        self:setMaxSpeed(0) --- Unfolding/folding
    end

    if self.stopWithCompactedSilo and self.silo:getCompactionPercentage() >= 99 then 
        self:debug("Stopping, as the silo is compacted.")
        self.vehicle:stopCurrentAIJob(AIMessageSuccessFinishedJob.new())
    end

    if not self.silo:canBeFilled() then 
        self:debug("Stopping, as the silo state is no longer filling.")
        self.vehicle:stopCurrentAIJob(AIMessageSuccessFinishedJob.new())
    end

    return gx, gz, moveForwards, self.maxSpeed, 100
end


function AIDriveStrategyBunkerSilo:isBrakingForMaterialDrop()
    return self.state == self.states.BRAKING_FOR_MATERIAL_DROP
end

-- Use three tracks across the vehicle's path and 1m profile steps. The shield
-- leads the wheels during pushing, giving room to brake before a crest/drop.
-- Native height reads are throttled to 10Hz and remain server-side.
function AIDriveStrategyBunkerSilo:updateMaterialDropDetection()
    if not self.vehicle.isServer or not self.leveler or self.state ~= self.states.DRIVING_INTO_SILO or
            self.frozen or self:isBeingHeld() or self:isWaitingForLevelerHeight() then
        self.materialDropCandidateAt, self.materialDropNextCheck, self.materialDropPending = nil, nil, nil
        if not self:isBrakingForMaterialDrop() then
            local old = self.vehicle.cpSiloDropDebug
            if old and not old.confirmed then self.vehicle.cpSiloDropDebug = nil end
        end
        return
    end
    if self.materialDropNextCheck and g_time < self.materialDropNextCheck then
        if self.materialDropPending then self:setMaxSpeed(5) end
        return
    end
    self.materialDropNextCheck = g_time + 100
    if not DensityMapHeightUtil or type(DensityMapHeightUtil.getHeightAtWorldPos) ~= 'function' then return end
    local leveler = ImplementUtil.getLevelerNode(self.leveler)
    if not leveler or not leveler.node then return end
    local x, y, z = getWorldTranslation(leveler.node)
    local dx, _, dz = localDirectionToWorld(self.vehicle:getAIDirectionNode(), 0, 0,
        self:isDriveDirectionReverse() and -1 or 1)
    local length = math.sqrt(dx*dx+dz*dz)
    if length < 0.001 then return end
    dx, dz = dx/length, dz/length
    local speed = self.vehicle:getLastSpeed()
    local horizon = math.ceil(math.max(2, math.min(8, speed/3.6*0.8)))
    local halfTrack = math.min((self.vehicle.size and self.vehicle.size.width or 2.5)*0.35,
        self:getWorkWidth()*0.35)
    local profiles = {}
    for track=-1,1 do
        local profile = {}
        for distance=-1,horizon do
            local px, pz = x+dx*distance+dz*track*halfTrack, z+dz*distance-dx*track*halfTrack
            local p = {x=px,z=pz,valid=false}
            if self.silo:isPointInSilo(px,pz) then
                local ground = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,px,y,pz)
                local surface = DensityMapHeightUtil.getHeightAtWorldPos(px,y,pz)
                if type(surface)=='number' and surface==surface and math.abs(surface)<math.huge then
                    p.y, p.ground, p.valid = math.max(ground,surface), ground, true
                    p.material = p.y-ground
                end
            end
            profile[#profile+1]=p
        end
        profiles[#profiles+1]=profile
    end
    local supportTracks=0
    for _,profile in ipairs(profiles) do
        local behind, here = profile[1], profile[2]
        if (behind.valid and behind.material>=0.3) or (here.valid and here.material>=0.3) then
            supportTracks=supportTracks+1
        end
    end
    local risk
    for first=1,horizon+1 do
        for span=1,math.min(2,horizon+2-first) do
            local count, minDrop, marker = 0, math.huge, nil
            for _,profile in ipairs(profiles) do
                local high, low = profile[first], profile[first+span]
                if high.valid and low.valid then
                    local drop = high.y-low.y
                    -- Moderate continuous ramps, terrain-only slopes and isolated
                    -- one-track depressions must not terminate a pushing pass.
                    if high.material>=0.4 and drop>=0.7 and drop/span>=0.5 and high.material-low.material>=0.5 then
                        count, minDrop, marker = count+1, math.min(minDrop,drop), marker or high
                    end
                end
            end
            if count>=2 then risk={first=first,last=first+span,span=span,drop=minDrop,tracks=count,marker=marker};break end
        end
        if risk then break end
    end
    local data = {profiles=profiles,risk=risk,confirmed=false,speed=speed,supportTracks=supportTracks}
    self.vehicle.cpSiloDropDebug = data
    self.materialDropPending = risk ~= nil
    if risk then self:setMaxSpeed(5) end
    -- Do not abort before even touching a small distant heap: first get onto the
    -- material, at reduced speed, before deciding to end a push at its drop.
    if risk and supportTracks>=2 then
        self:setMaxSpeed(5) -- begin slowing on the first observation
        if not self.materialDropCandidateAt then
            self.materialDropCandidateAt=g_time
            self:debug('Material drop: candidate %.2f m over %.1f m, %d tracks, speed %.1f km/h',risk.drop,risk.span,risk.tracks,speed)
        elseif g_time-self.materialDropCandidateAt>=100 then
            data.confirmed=true
            self.state=self.states.BRAKING_FOR_MATERIAL_DROP
            self:setMaxSpeed(0)
            self.isStuckTimer:stop()
            self:info('Material drop: %.2f m over %.1f m on %d tracks; braking and ending push before edge',risk.drop,risk.span,risk.tracks)
        end
    else self.materialDropCandidateAt=nil end
end

function AIDriveStrategyBunkerSilo:isWaitingForLevelerHeight()
    for _, controller in ipairs(self.controllers) do
        if controller.isWaitingForHeight and controller:isWaitingForHeight() then return true end
    end
    return false
end

function AIDriveStrategyBunkerSilo:isTemporaryOutOfSiloDrivingAllowed()
    return (self.state == self.states.DRIVING_INTO_SILO or self.state == self.states.DRIVING_TURN) and 
            AIUtil.isStopped(self.vehicle) and not self:isWaitingForLevelerHeight() 
            and not self.siloController:hasNearbyUnloader()
            and not self.proximityController:isStopped()
end

function AIDriveStrategyBunkerSilo:checkProximitySensors(moveForwards)
    AIDriveStrategyCourse.checkProximitySensors(self, moveForwards)
  
end

function AIDriveStrategyBunkerSilo:update(dt)
    AIDriveStrategyCourse.update(self, dt)
    self:updateImplementControllers(dt)
    if CpDebug:isChannelActive(self.debugChannel, self.vehicle) then

        self.pathfinderController:drawNodes()
        if self.ppc:getCourse() then
            self.ppc:getCourse():draw()
        end
        if self.siloEndDetectionMarker ~= nil then
            DebugUtil.drawDebugNode(self.siloEndDetectionMarker, "siloEndDetectionMarker", false, 1)
        end

        DebugUtil.drawDebugNode(self.frontMarkerNode, "FrontMarker", false, 1)
        DebugUtil.drawDebugNode(self.backMarkerNode, "BackMarker", false, 1)
        if self.parkNode then 
            DebugUtil.drawDebugNode(self.parkNode, "ParkNode", true, 3)
        end
        if self.leveler then 
            DebugUtil.drawDebugNode(ImplementUtil.getLevelerNode(self.leveler).node, "LevelerNode", true, 3)
        end
    end
end

-----------------------------------------------------------------------------------------------------------------------
--- Bunker silo interactions
-----------------------------------------------------------------------------------------------------------------------

function AIDriveStrategyBunkerSilo:drive(dt)
    if self.state == self.states.WAITING_FOR_SILO_PARTNER then
        self:setMaxSpeed(0)
        if not self.frozen and not self:isBeingHeld() and AIUtil.isStopped(self.vehicle) and
                (not self.teamRetryAt or g_time>=self.teamRetryAt) then
            self.teamRetryAt=g_time+1000
            local action=self.teamWaitAction
            if action=='exit' then self:startDrivingOutOfSilo(true)
            elseif action=='recovery' then self:startDrivingTemporaryOutOfSilo()
            elseif action=='parkReturn' then self:resumeFromTeamPark()
            elseif action=='park' then self:startPathfindingToParkPosition()
            elseif action=='initial' then self.state=self.states.INITIAL
            else self:startTransitionToNextLane() end
        end
    elseif self.state == self.states.INITIAL then
        self:setMaxSpeed(0)
        if not self:requestSiloManeuver('initial') then return end
        if self.silo:isVehicleInSilo(self.vehicle) then 
            self:startDrivingIntoSilo()
        else 
            local course, _ = self:getDriveIntoSiloCourse()
            if not course then self:waitForSiloTeam('initial');return end
            self:startPathfindingToSiloCourse( course, 1, self:isDriveDirectionReverse())
        end
    elseif self.state == self.states.DRIVING_INTO_SILO then

        local _, _, closestObject = self.siloEndProximitySensor:getClosestObjectDistanceAndRootVehicle()
        if self.silo:isTheSameSilo(closestObject) then
            self:debug("End wall detected.")
            self:startDrivingOutOfSilo()
        end

        local isEndReached, maxSpeed = self.siloController:isEndReached(self:getEndMarker(), self:getEndMarkerOffset())
        if isEndReached then
            self:debug("Bunker silo end is reached.")
            self:startDrivingOutOfSilo()
        end

        self:setMaxSpeed(maxSpeed)

        if self:isDrivingToParkPositionAllowed() then
            if self.siloController:hasNearbyUnloader() then 
           --     self:startDrivingToParkPositionWithPathfinding()
            end
        end

    elseif self.state == self.states.BRAKING_FOR_MATERIAL_DROP then
        self:setMaxSpeed(0)
        if not self.frozen and not self:isBeingHeld() and AIUtil.isStopped(self.vehicle) then
            self:debug('Material drop: stopped before edge, raising shield and returning')
            self:startDrivingOutOfSilo()
        end
    elseif self.state == self.states.DRIVING_OUT_OF_SILO then
        if self:isDrivingToParkPositionAllowed() then
            if self.siloController:hasNearbyUnloader() then 
              --  self:startDrivingToParkPositionWithPathfinding()
            end
        end
    elseif self.state == self.states.WAITING_FOR_PATHFINDER then
        self:setMaxSpeed(0)
    elseif self.state == self.states.WAITING_AT_PARK_POSITION then
        self:setMaxSpeed(0)
        self:setInfoText(InfoTextManager.WAITING_FOR_UNLOADER)
        if not self.siloController:hasNearbyUnloader() then
            self:resumeFromTeamPark()
        end
    elseif self.state == self.states.DRIVING_TURN then 
        self:setMaxSpeed(self.settings.turnSpeed:getValue())
    end
end

function AIDriveStrategyBunkerSilo:isWaitingAtParkPosition()
    return self.state == self.states.WAITING_AT_PARK_POSITION
end

function AIDriveStrategyBunkerSilo:isWaitingForUnloaders()
    return self.state == self.states.WAITING_AT_PARK_POSITION or not self:isDrivingToParkPositionAllowed() and self.siloController:hasNearbyUnloader()
end

function AIDriveStrategyBunkerSilo:isDrivingToParkPositionAllowed()
    return self.waitAtParkPosition and self.parkNode ~= nil
end

--- Is the drive direction to drive into the silo reverse?
function AIDriveStrategyBunkerSilo:isDriveDirectionReverse()
    return not self.drivingForwardsIntoSilo
end

--- Starts the straight silo lane earlier. (Driving into the silo)
function AIDriveStrategyBunkerSilo:getStartOffset()
    return -4 * self:getEndOffset()
end

--- Makes sure the straight silo lane stops later. (Driving out of the silo)
function AIDriveStrategyBunkerSilo:getEndOffset()
    local offset = self:isDriveDirectionReverse() and - self.backMarkerDistance or self.frontMarkerDistance
    return offset
end

function AIDriveStrategyBunkerSilo:getTemporaryBackCourseLength()
    if self.leveler and self.driveIntoSiloAttempts == 0 then return self.firstReliefBackDistance end
    return self.isStuckBackOffset + math.abs(self.frontMarkerDistance) + math.abs(self.backMarkerDistance)
end

function AIDriveStrategyBunkerSilo:getEndMarker()
  
    return self.siloEndDetectionMarker
end

function AIDriveStrategyBunkerSilo:getEndMarkerOffset()
    return self.endReachedOffset
end

--- Gets the work width.
function AIDriveStrategyBunkerSilo:getWorkWidth()
    return self.siloWorkGroup and self.siloWorkGroup.shared and self.siloWorkGroup.width or self.settings.bunkerSiloWorkWidth:getValue()
end

function AIDriveStrategyBunkerSilo:startTransitionToNextLane()
    local paired=self.siloWorkGroup and self.siloWorkGroup.shared
    local prepared=self.teamNextTurn
    if prepared and math.abs(prepared.width-self:getWorkWidth())>.0001 then
        prepared=nil;self.teamNextTurn=nil
    end
    if not prepared then
        if not self:requestSiloManeuver(paired and 'planTransition' or 'transition') then return end
        local plan=self.pendingSiloTarget
        self.pendingSiloTarget=nil
        if plan and math.abs(plan.width-self:getWorkWidth())>.0001 then plan=nil end
        local course,ix=self:getDriveIntoSiloCourse(plan)
        if not course then self:waitForSiloTeam('transition');return end
        if plan and plan.sameLane then
            self.ppc:setNormalLookaheadDistance()
            self:startDrivingIntoSilo(course)
            self:debug('Silo return: same lane %d, continuing directly without a turn',plan.line)
            return
        end
        local x,y,z=course:getWaypointPosition(1)
        local yRot=course:getWaypointYRotation(1)
        setTranslation(self.turnNode,x,y,z)
        setRotation(self.turnNode,0,self:isDriveDirectionReverse() and yRot+math.pi or yRot,0)
        local path=PathfinderUtil.findAnalyticPath(ReedsSheppSolver(),self.vehicle:getAIDirectionNode(),0,0,self.turnNode,0,0,self.turningRadius)
        if not path or #path==0 then
            self:debug('No valid turn was found!')
            self.vehicle:stopCurrentAIJob(AIMessageCpErrorNoPathFound.new())
            return
        end
        prepared={turn=Course.createFromAnalyticPath(self.vehicle,path,true),into=course,ix=ix,width=self:getWorkWidth(),line=self.siloController.lastLine}
        if paired then self.teamNextTurn=prepared end
    end
    if paired then
        local allowed,reason=CpSiloWorkCoordinator.canStartTurn(self,prepared)
        if not allowed then
            if self.teamCrossingReason~=reason then
                self:debug('Silo team: keep planned lane=%s, waiting: %s',tostring(prepared.line),reason)
                self.teamCrossingReason=reason
            end
            self:waitForSiloTeam('transition')
            return
        end
        self.teamCrossingReason=nil
        self.teamActiveTurn=prepared;self.teamCourseApproved=true;self.workPhase='entry'
        self.teamNextTurn=nil
        self:clearInfoText(InfoTextManager.WAITING_FOR_SILO_PARTNER)
        self:debug('Silo team: crossing clear, following saved turn to lane=%s',tostring(prepared.line))
    end
    self:rememberCourse(prepared.into,prepared.ix)
    self.ppc:setShortLookaheadDistance()
    self:startCourse(prepared.turn,1)
    self.state=self.states.DRIVING_TURN
    self:debug('Started driving turn to next lane.')
end
--- Starts driving into the silo.
function AIDriveStrategyBunkerSilo:startDrivingIntoSilo(oldCourse)
    self.materialDropCandidateAt, self.materialDropNextCheck, self.materialDropPending = nil, nil, nil
    self.vehicle.cpSiloDropDebug = nil
    self.pendingSiloTarget = nil
    local firstWpIx, course
    if not oldCourse then 
        course, firstWpIx = self:getDriveIntoSiloCourse()
    else 
        course = oldCourse
        firstWpIx = self:getNearestWaypoints(oldCourse, self:isDriveDirectionReverse())
    end
    if not course then self:waitForSiloTeam('initial');return end
    self:startCourse(course, firstWpIx)
    self.state = self.states.DRIVING_INTO_SILO
    self:lowerImplements()
    self:debug("Started driving into the silo.")
end

--- Start driving out of silo.
function AIDriveStrategyBunkerSilo:startDrivingOutOfSilo(forceFullReturn)
    if self.leveler and self.state == self.states.DRIVING_OUT_OF_SILO then return end
    if not self:requestSiloManeuver('exit') then return end
    self.pendingSiloTarget = nil
    local mustPark = self:isDrivingToParkPositionAllowed() and self.siloController:hasNearbyUnloader()
    if self.leveler and not mustPark and not (self.siloWorkGroup and self.siloWorkGroup.shared) then
        local plan = self.siloController:planNextTarget(self:getWorkWidth())
        if plan then
            plan.sameLane = plan.line == self.siloController.lastLine
            self.pendingSiloTarget = plan
            self:debug('Silo return: planned lane=%d current=%s same=%s fullFallback=%s',
                plan.line, tostring(self.siloController.lastLine), tostring(plan.sameLane), tostring(forceFullReturn or false))
        end
    end
    local plan = self.pendingSiloTarget
    local course, firstWpIx
    if plan and plan.sameLane and not forceFullReturn then
        course, firstWpIx = self:getSameLaneReturnCourse()
    else
        course, firstWpIx = self:getDriveOutOfSiloCourse(self.course)
    end
    self.driveIntoSiloAttempts = 0
    if not course then
        self:raiseImplements()
        if mustPark then self:startPathfindingToParkPosition()
        else self:startTransitionToNextLane() end
        return
    end
    self:startCourse(course, firstWpIx)
    self.state = self.states.DRIVING_OUT_OF_SILO
    self:raiseImplements()
    self:debug("Started driving out of the silo.")
end

function AIDriveStrategyBunkerSilo:startDrivingTemporaryOutOfSilo()
    if not self:requestSiloManeuver('recovery') then return end
    self:rememberCourse(self.course, 1)
    local driveDirection = self:isDriveDirectionReverse()
    local course 
    if driveDirection then
		course = Course.createStraightForwardCourse(self.vehicle, self:getTemporaryBackCourseLength(), 0, self.vehicle:getAIDirectionNode())
	else 
        course = Course.createStraightReverseCourse(self.vehicle, self:getTemporaryBackCourseLength(), 0, self.vehicle:getAIDirectionNode())
	end
    self:startCourse(course, 1)
    self.state = self.states.DRIVING_TEMPORARY_OUT_OF_SILO
    self:raiseImplements()
    self.driveIntoSiloAttempts = self.driveIntoSiloAttempts + 1
    self:debug("Started driving temporary out of the silo. Attempts until now: %d", self.driveIntoSiloAttempts)
end

--- Create a straight course into the silo.
---@return Course generated course 
---@return number first waypoint of the course relative to the vehicle position.
function AIDriveStrategyBunkerSilo:getDriveIntoSiloCourse(plan)
	local driveDirection = self:isDriveDirectionReverse()
	
    local startPos, endPos
    if plan then startPos, endPos = self.siloController:applyPlannedTarget(plan)
    else startPos, endPos = self.siloController:getTarget(self:getWorkWidth()) end
    if not startPos then return nil, nil end
    local x, z = unpack(startPos)
    local dx, dz = unpack(endPos)

    local course = Course.createFromTwoWorldPositions(self.vehicle, x, z, dx, dz, 0, 
                                                plan and plan.sameLane and -self:getSameLaneClearance() or self:getStartOffset(), 0, 3, driveDirection)

	local firstWpIx = self:getNearestWaypoints(course, driveDirection)
	return course, firstWpIx
end

function AIDriveStrategyBunkerSilo:getSameLaneClearance()
    -- Keep the shield clear of the entrance with room for ground preparation.
    return math.abs(self:getEndOffset()) + self.sameLaneApproachMargin
end

function AIDriveStrategyBunkerSilo:createReturnCourseToPoint(ex, ez)
    local x, _, z = getWorldTranslation(self.vehicle:getAIDirectionNode())
    local dirX, dirZ = self.siloController:getDriveIntoDirection()
    if (ex-x)*dirX + (ez-z)*dirZ >= -0.2 then
        self:debug('Silo return: already clear of return point, no extra reverse course')
        return nil
    end
    local course = Course.createFromTwoWorldPositions(self.vehicle, x, z, ex, ez,
        0, 0, 0, 1, not self:isDriveDirectionReverse())
    return course, 1
end

function AIDriveStrategyBunkerSilo:getSameLaneReturnCourse()
    local entry = self.siloController:getLastTarget()
    local dirX, dirZ = self.siloController:getDriveIntoDirection()
    local clearance = self:getSameLaneClearance()
    self:debug('Silo return: same lane, outside clearance %.1f m including shield', clearance)
    return self:createReturnCourseToPoint(entry[1]-dirX*clearance, entry[2]-dirZ*clearance)
end

--- Create a straight course out of the silo.
---@param driveInCourse Course drive into the course, which will be inverted.
---@return Course generated course 
---@return number first waypoint of the course relative to the vehicle position.
function AIDriveStrategyBunkerSilo:getDriveOutOfSiloCourse(driveInCourse)
	local driveDirection = self:isDriveDirectionReverse()
    local x, _, z, dx, dz
    local startPos, endPos = self.siloController:getLastTarget()
    if driveInCourse then
        x, _, z = driveInCourse:getWaypointPosition(driveInCourse:getNumberOfWaypoints())
        dx, _, dz = driveInCourse:getWaypointPosition(1)
        local dirX, dirZ, _ = CpMathUtil.getPointDirection({x = x, z = z}, {x = dx, z = dz}) 
        local sx, sz = unpack(startPos)
        local ex, ez = unpack(endPos)
        local length = MathUtil.vector2Length(sx - ex, sz - ez)
        dx, dz = x + length * dirX, z + length * dirZ
    else 
        x, z = unpack(endPos)
        dx, dz = unpack(startPos)
    end

	local course = Course.createFromTwoWorldPositions(self.vehicle, x, z, dx, dz, 0, 0, 
    self:getEndOffset(), 3, not driveDirection)
    if self.leveler then
        local ex, _, ez = course:getWaypointPosition(course:getNumberOfWaypoints())
        return self:createReturnCourseToPoint(ex, ez)
    end
	local firstWpIx = self:getNearestWaypoints(course, not driveDirection)
	return course, firstWpIx
end

function AIDriveStrategyBunkerSilo:getNearestWaypoints(course, reverse)
    if reverse then 
        local ix = course:getNextRevWaypointIxFromVehiclePosition(1, self.vehicle:getAIDirectionNode(), 10)
        return ix
    end
    local firstWpIx = course:getNearestWaypoints(self.vehicle:getAIDirectionNode())
    return firstWpIx
end

--- Stops the driver, as the silo was deleted.
function AIDriveStrategyBunkerSilo:stopSiloWasDeleted()
    self.vehicle:stopCurrentAIJob(AIMessageErrorUnknown.new())
end

-----------------------------------------------------------------------------------------------------------------------
--- Leveler interactions
-----------------------------------------------------------------------------------------------------------------------

function AIDriveStrategyBunkerSilo:isLevelerLoweringAllowed()
    return self.state == self.states.DRIVING_INTO_SILO
end

--- Ignores the bunker silo for the proximity sensors.
function AIDriveStrategyBunkerSilo:ignoreProximityObject(object, vehicle)
    if self.silo:isTheSameSilo(object) then
        return true 
    end
    --- This ignores the terrain.
    if object == nil then
        return true
    end
end

------------------------------------------------------------------------------------------------------------------------
--- Pathfinding
---------------------------------------------------------------------------------------------------------------------------

--- Pathfinding has finished
---@param controller PathfinderController
---@param success boolean
---@param course Course|nil
---@param goalNodeInvalid boolean|nil
function AIDriveStrategyBunkerSilo:onPathfindingFinished(controller, 
    success, course, goalNodeInvalid)
    if not success then
        self:debug('Pathfinding failed, giving up!')
        self.vehicle:stopCurrentAIJob(AIMessageCpErrorNoPathFound.new())
        return
    end
    if self.state == self.states.DRIVING_TO_SILO then 
        self:startCourse(course, 1)
    elseif self.state == self.states.DRIVING_TO_PARK_POSITION then
        self:startCourse(course, 1)
    end
end

--- Pathfinding failed, but a retry attempt is leftover.
---@param controller PathfinderController
---@param lastContext PathfinderContext
---@param wasLastRetry boolean
---@param currentRetryAttempt number
function AIDriveStrategyBunkerSilo:onPathfindingFailed(controller,
    lastContext, wasLastRetry, currentRetryAttempt)
    --- TODO: Think of possible points of failures, that could be adjusted here.
    ---       Maybe a small reverse course might help to avoid a deadlock
    ---       after one pathfinder failure based on proximity sensor data and so on ..
    if self.state == self.states.DRIVING_TO_SILO then 
        local course = self:getRememberedCourseAndIx()
        controller:findPathToWaypoint(lastContext, course, 
            1, 0, 0, 1)
    elseif self.state == self.states.DRIVING_TO_PARK_POSITION then
        self.pathfinderController:findPathToNode(lastContext, self.parkNode, 
            0, 0, 1)
    end
end

--- Find an alignment path to the silo/heap course.
---@param course Course silo/heap course  
---@param ix number
---@param isReverse boolean
function AIDriveStrategyBunkerSilo:startPathfindingToSiloCourse(course, ix, isReverse)
    self.state = self.states.DRIVING_TO_SILO
    self:rememberCourse(course, ix)
    local context = PathfinderContext(self.vehicle):allowReverse(true):offFieldPenalty(0)
    self.pathfinderController:findPathToWaypoint(context, course, 
        ix, 0, 0, 1)
end

function AIDriveStrategyBunkerSilo:startPathfindingToParkPosition()
    if not self:isDrivingToParkPositionAllowed() then 
        self:debug("Driving to park position is not allowed!")
        return 
    end
    -- Parking may allow new material to be delivered. Do not retain a lane
    -- selected before the wait; WAITING_AT_PARK_POSITION selects a fresh target.
    self.pendingSiloTarget = nil
    self.teamNextTurn=nil;self.teamActiveTurn=nil;self.teamCourseApproved=nil
    if not self:requestSiloManeuver('park') then return end
    self.workPhase='parkTravel'
    self.state = self.states.DRIVING_TO_PARK_POSITION
    self.vehicle:prepareForAIDriving()
    local context = PathfinderContext(self.vehicle):allowReverse(true):offFieldPenalty(0)
    self.pathfinderController:findPathToNode(context, self.parkNode, 
        0, 0, 1)
end

---@param status CpStatus
function AIDriveStrategyBunkerSilo:updateCpStatus(status)
    status:setLevelSiloStatus(self.silo:getCompactionPercentage())
end
function AIDriveStrategyBunkerSilo:isWaitingForSiloTraffic()
    return self.state==self.states.WAITING_FOR_SILO_PARTNER
end

function AIDriveStrategyBunkerSilo:waitForSiloTeam(action)
    self.teamWaitAction=action=='planTransition' and 'transition' or action
    self.state=self.states.WAITING_FOR_SILO_PARTNER
    self:setMaxSpeed(0)
    self.isStuckTimer:stop()
    self:setInfoText(InfoTextManager.WAITING_FOR_SILO_PARTNER)
    self:debug('Silo team: waiting for %s; lane=%s',action,tostring(self.workLane))
    -- No lane was available: do not keep the entrance locked while waiting.
    if action~='exit' and action~='recovery' and self.siloWorkGroup and self.siloWorkGroup.maneuver==self then
        self.siloWorkGroup.maneuver=nil;self.workPhase='outside'
    end
end

function AIDriveStrategyBunkerSilo:requestSiloManeuver(action)
    if CpSiloWorkCoordinator.request(self,action) then
        self:clearInfoText(InfoTextManager.WAITING_FOR_SILO_PARTNER)
        return true
    end
    self:waitForSiloTeam(action)
    return false
end

function AIDriveStrategyBunkerSilo:resumeFromTeamPark()
    if self.siloController:hasNearbyUnloader() then return end
    if not self:requestSiloManeuver('parkReturn') then return end
    self:debug('Silo parking: area clear, reassessing lanes before return')
    local course=self:getDriveIntoSiloCourse()
    if not course then self:waitForSiloTeam('parkReturn');return end
    self:startPathfindingToSiloCourse(course,1,self:isDriveDirectionReverse())
    self:clearInfoText(InfoTextManager.WAITING_FOR_UNLOADER)
end
