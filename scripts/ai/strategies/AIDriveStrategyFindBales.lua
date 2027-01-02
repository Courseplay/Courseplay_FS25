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

--- Drive strategy to find bales on a field and collect or wrap them
--- TODO: Separate bale wrapper and bale loaders.
---       Might be a good idea to have the bale loader strategy derive from the find bales(only wrapper) strategy.

---@class AIDriveStrategyFindBales : AIDriveStrategyCourse
AIDriveStrategyFindBales = CpObject(AIDriveStrategyCourse)

AIDriveStrategyFindBales.myStates = {
    SEARCHING_FOR_NEXT_BALE = {},
    WAITING_FOR_PATHFINDER = {},
    DRIVING_TO_NEXT_BALE = {},
    APPROACHING_BALE = {},
    WORKING_ON_BALE = {},
    CLEARING_THREE_POINT_WRAPPER = {},
    REVERSING_AFTER_PATHFINDER_FAILURE = {},
    REVERSING_DUE_TO_OBSTACLE_AHEAD = {},
    DRIVING_TO_START_MARKER = {},
    WAITING_FOR_IMPLEMENTS_TO_FOLD = {},
    PREPARING_BALE_UNLOAD = {},
    WAITING_FOR_BALE_UNLOAD_PATH = {},
    DRIVING_TO_BALE_UNLOAD = {},
    REVERSING_TO_BALE_UNLOAD = {},
    UNLOADING_BALES = {},
    PREPARING_BALE_COLLECTION = {},
    CLEARING_UNIVERSAL_AUTOLOAD = {}
}
--- Offset to apply at the goal marker, so we don't crash with an empty unloader waiting there with the same position.
AIDriveStrategyFindBales.invertedGoalPositionOffset = -4.5
AIDriveStrategyFindBales.minStartDistanceToField = 20

function AIDriveStrategyFindBales:init(task, job)
    AIDriveStrategyCourse.init(self, task, job)
    AIDriveStrategyCourse.initStates(self, AIDriveStrategyFindBales.myStates)
    -- we always need a field boundary to work
    self.state = self.states.WAITING_FOR_FIELD_BOUNDARY_DETECTION
    self.debugChannel = CpDebug.DBG_FIND_BALES
    self.bales = {}
    self.depositedBales = setmetatable({}, {__mode="k"})
end

function AIDriveStrategyFindBales:delete()
    if self.baleFinderDeleted then return end
    self.baleFinderDeleted=true
    self.baleFieldUnloadActive=false
    AIDriveStrategyCourse.delete(self)
    g_baleToCollectManager:unlockBalesByDriver(self)
    if self.baleUnloadNode then CpUtil.destroyNode(self.baleUnloadNode);self.baleUnloadNode=nil end
    if self.baleUnloadRearNode then CpUtil.destroyNode(self.baleUnloadRearNode);self.baleUnloadRearNode=nil end
    if self.invertedStartPositionMarkerNode then
        CpUtil.destroyNode(self.invertedStartPositionMarkerNode)
        self.invertedStartPositionMarkerNode=nil
    end
end

function AIDriveStrategyFindBales:getGeneratedCourse(jobParameters)
    return nil
end

function AIDriveStrategyFindBales:startWithoutCourse()
    -- to always have a valid course (for the traffic conflict detector mainly)
    self.course = Course.createStraightForwardCourse(self.vehicle, 25)
    self:startCourse(self.course, 1)

    self:info('Starting bale collect/wrap')

    for _, implement in pairs(self.vehicle:getAttachedImplements()) do
        self:info(' - %s', CpUtil.getName(implement.object))
    end
    self.vehicle:raiseAIEvent("onAIFieldWorkerStart", "onAIImplementStart")
    self:lowerImplements()
end

function AIDriveStrategyFindBales:collectNextBale()
    self.state = self.states.SEARCHING_FOR_NEXT_BALE
    if #self.bales > 0 then
        self:findPathToNextBale()
    else
        self:debug('No bales found, scan the field once more before leaving for the unload course.')
        self.bales, self.wrongWrapTypeFound = self:findBales()
        if #self.bales > 0 then
            self:debug('Found more bales, collecting them')
            self:findPathToNextBale()
            return
        end
        if self.baleUnloadNode and self:hasBalesLoaded() then
            self:startBaleFieldUnload(true)
        else
            self.state = self.states.WAITING_FOR_IMPLEMENTS_TO_FOLD
        end
    end
end

-----------------------------------------------------------------------------------------------------------------------
--- Implement handling
-----------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyFindBales:initializeImplementControllers(vehicle)
    --- The bale loader/wrapper variable is used to check if a bale loader or wrapper was found.
    self.baleWrapper, self.baleWrapperController = self:addImplementController(vehicle, BaleWrapperController, BaleWrapper, {}, nil)
    self.baleLoader, self.baleLoaderController = self:addImplementController(vehicle, BaleLoaderController, BaleLoader, {}, nil)
    self.baleLoader = self.baleLoader or self:addImplementController(vehicle, APalletAutoLoaderController, nil, {}, "spec_aPalletAutoLoader")
    if not self.baleLoader then
        self.baleLoader,self.universalAutoloadController = self:addImplementController(vehicle,
            UniversalAutoloadController,nil,{},"spec_universalAutoload")
    end
    self:addImplementController(vehicle, MotorController, Motorized, {}, nil)
    self:addImplementController(vehicle, WearableController, Wearable, {}, nil)
    self:addImplementController(vehicle, FoldableController, Foldable, {})
end

--- Checks if at least one baleloader is ready to load the next bale.
function AIDriveStrategyFindBales:isReadyToLoadNextBale()
    local isReadyToLoadNextBale = false
    for i, controller in pairs(self.controllers) do
        if controller.isReadyToLoadNextBale then
            isReadyToLoadNextBale = isReadyToLoadNextBale or controller:isReadyToLoadNextBale()
        end
    end
    return isReadyToLoadNextBale
end

--- Have any bales been loaded?
function AIDriveStrategyFindBales:hasBalesLoaded()
    local hasBales = false
    for i, controller in pairs(self.controllers) do
        if controller.hasBales then
            hasBales = hasBales or controller:hasBales()
        end
    end
    return hasBales
end

--- Can all bale loaders be folded?
function AIDriveStrategyFindBales:isReadyToFoldImplements()
    local canBeFolded = true
    for i, controller in pairs(self.controllers) do
        if controller.canBeFolded then
            canBeFolded = canBeFolded and controller:canBeFolded()
        end
    end
    return canBeFolded
end

function AIDriveStrategyFindBales:areBaleLoadersFull()
    local allBaleLoadersFilled = self.baleLoader ~= nil
    for i, controller in pairs(self.controllers) do
        if controller.isFull then
            allBaleLoadersFilled = allBaleLoadersFilled and controller:isFull()
        end
    end
    return allBaleLoadersFilled
end

function AIDriveStrategyFindBales:getBalesToIgnore()
    local objectsToIgnore = {}
    if self.lastBale then
        objectsToIgnore = { self.lastBale }
    elseif self.baleLoaderController then
        objectsToIgnore = self.baleLoaderController:getBalesToIgnore()
    else
        for i, controller in pairs(self.controllers) do
            if controller.getBalesToIgnore then
                for i, bale in pairs(controller:getBalesToIgnore()) do
                    table.insert(objectsToIgnore, bale)
                end

            end
        end
    end
    if self.baleUnloadNode and not self.universalAutoloadUnload then
        -- Collision exclusions contain only the native loader's current load.
        -- Deposited bales stay excluded from target selection separately, but
        -- must be obstacles again for every route and manoeuvre.
        local included={}
        for _,bale in ipairs(objectsToIgnore) do included[bale]=true end
        local function add(bale)
            if not included[bale] and bale.nodeId and entityExists(bale.nodeId) then
                table.insert(objectsToIgnore,bale);included[bale]=true
            end
        end
        for _,bale in ipairs(self.baleLoader:getLoadedBales()) do add(bale) end
    end
    return objectsToIgnore
end

--- Gets called when we start driving to a bale.
function AIDriveStrategyFindBales:onStartDrivingToBale()
    for i, controller in pairs(self.controllers) do
        if controller.onStartDrivingToBale then
            controller:onStartDrivingToBale()
        end
    end
end

-----------------------------------------------------------------------------------------------------------------------
--- Static parameters (won't change while driving)
-----------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyFindBales:setAllStaticParameters()
    self.baleRecoveryReverseUsed = false
    -- make sure we have a good turning radius set
    self.turningRadius = AIUtil.getTurningRadius(self.vehicle, true)
    -- Set the offset to 0, we'll take care of getting the grabber to the right place
    self.settings.toolOffsetX:setFloatValue(0)
    self.reverser = AIReverseDriver(self.vehicle, self.ppc)
    -- list of bales we tried (or in the process of trying) to find path for
    self.balesTried = {}
    self.baleOffsetFailures = 0
    self.baleOtherPathFailures = 0
    -- when everything fails, reverse and try again. This is reset only when a pathfinding succeeds to avoid
    -- backing up forever
    self.numBalesLeftOver = 0
end

--- Bale wrap type for the bale loader.
function AIDriveStrategyFindBales:setAIVehicle(vehicle, jobParameters)
    AIDriveStrategyCourse.setAIVehicle(self, vehicle, jobParameters)
    self.baleWrapType = jobParameters.baleWrapType:getValue()
    self:debug("Bale type selected: %s", tostring(self.baleWrapType))
    if jobParameters.useFieldUnload:getValue() then
        local errorKey = jobParameters:getFieldUnloadError()
        if errorKey then
            self:info('Bale field unload: invalid setup (%s)',errorKey)
            self.vehicle:stopCurrentAIJob(AIMessageCpErrorNoPathFound.new())
            return
        end
        local x,z=jobParameters.fieldUnloadPosition:getPosition()
        self.baleUnloadNode=CpUtil.createNode('Bale unload position',x,z,jobParameters.fieldUnloadPosition:getAngle())
        if self.universalAutoloadController then
            self.universalAutoloadUnload=true
            self.universalAutoloadController:setFieldUnloadBales(self.depositedBales)
            self.baleUnloadWidth=math.max(self.vehicle.size.width,self.baleLoader.size.width)+2
            self.baleUnloadProximity=ProximityController(self.vehicle,self.baleUnloadWidth)
            self.baleUnloadProximity:registerIgnoreObjectCallback(self,self.ignoreBalesDuringFieldUnload)
            self:scanUniversalAutoloadRow()
            return
        end
        self.baleUnloadRearNode=createTransformGroup('Bale unload rear')
        link(self.baleLoader.rootNode,self.baleUnloadRearNode)
        self.baleUnloadHalfLength=self.baleLoader.size.length/2-(self.baleLoader.size.lengthOffset or 0)
        setTranslation(self.baleUnloadRearNode,0,0,-self.baleUnloadHalfLength)
        self.baleUnloadWidth=math.max(self.vehicle.size.width,self.baleLoader.size.width)+2
        self.baleUnloadRowEnd=0
        self:scanBaleUnloadRow()
        self.baleUnloadProximity=ProximityController(self.vehicle,self.baleUnloadWidth)
        -- Native AI markers on loaders may come from the front grabber. For
        -- reversing to a depot, sense from the measured physical rear instead.
        self.baleUnloadProximity.backwardLookingProximitySensorPack=WideBackwardLookingProximitySensorPack(
            self.vehicle,self.baleUnloadRearNode,10,1,self.baleUnloadWidth)
        self.baleUnloadProximity:registerIgnoreObjectCallback(self,self.ignoreBalesDuringFieldUnload)
    end
end
-----------------------------------------------------------------------------------------------------------------------
--- Bale finding
-----------------------------------------------------------------------------------------------------------------------
---@param bale BaleToCollect
function AIDriveStrategyFindBales:isBaleOnField(bale)
    local x, _, z = bale:getPosition()
    return CpMathUtil.isPointInPolygon(self.vehicle:cpGetFieldPolygon(), x, z)
end

--- Find bales on field
---@return BaleToCollect[] list of bales found
function AIDriveStrategyFindBales:findBales()
    local balesFound, baleWithWrongWrapType = {}, false
    for _, object in pairs(g_baleToCollectManager:getBales()) do
        local isValid, wrongWrapType = BaleToCollect.isValidBale(object,
                self.baleWrapper, self.baleLoader, self.baleWrapType)
        if isValid and self.universalAutoloadController then
            isValid=self.universalAutoloadController:isBaleLoadable(object)
            if self.baleWrapType==CpBaleFinderJobParameters.ONLY_WRAPPED_BALES then
                isValid=isValid and object.wrappingState>0
            elseif self.baleWrapType==CpBaleFinderJobParameters.ONLY_NOT_WRAPPED_BALES then
                isValid=isValid and object.wrappingState<=0
            end
        end
        if isValid and g_baleToCollectManager:isValidBale(object) then
            local bale = BaleToCollect(object)
            -- if the bale has a mountObject it is already on the loader so ignore it
            if not self:isDepositedBale(object) and not object.mountObject and
                    g_currentMission.accessHandler:canFarmAccess(self.vehicle:getOwnerFarmId(), object) and
                    self:isBaleOnField(bale) then
                -- bales may .have multiple nodes, using the object.id deduplicates the list
                balesFound[object.id] = bale
            end
        end
        baleWithWrongWrapType = baleWithWrongWrapType or (not self:isDepositedBale(object) and wrongWrapType)
    end
    local bales = {}
    for _, bale in pairs(balesFound) do
        table.insert(bales, bale)
    end
    self:debug('Found %d bales.', #bales)
    --- Saves the number of bales found for the cp status.
    self.numBalesLeftOver = #bales
    return bales, baleWithWrongWrapType
end

---@param bales table[]
---@param balesToIgnore BaleToCollect[]|nil exclude bales on this list from the results
---@return BaleToCollect|nil closest bale
---@return number|nil distance to the closest bale
---@return number|nil index of the bale
function AIDriveStrategyFindBales:findClosestBale(bales, balesToIgnore)
    if not bales then
        return
    end
    local candidates = {}
    for i, bale in ipairs(bales) do
        if not bale:isStillValid() then
            self:debug('Invalid bale, rescanning field before choosing an approach')
            self.bales = self:findBales()
            return
        end
        if not table.hasElement(balesToIgnore or {},bale) then
            local _,_,_,distance=bale:getPositionInfoFromNode(self.vehicle:getAIDirectionNode())
            local candidate={bale=bale,distance=distance,ix=i}
            -- Bounded insertion avoids sorting the whole field's bale list.
            local at=#candidates+1
            for j,other in ipairs(candidates) do
                if distance<other.distance then at=j;break end
            end
            table.insert(candidates,at,candidate)
            if #candidates>BaleApproachPlanner.MAX_CANDIDATES then table.remove(candidates) end
        end
    end
    local planner = self:createBaleApproachPlanner()
    local best, score, plan
    for _,candidate in ipairs(candidates) do
        local candidatePlan=planner and planner:plan(candidate.bale)
        local distance=candidate.distance
        if planner then
            distance=candidatePlan and candidatePlan.score or math.huge
        elseif distance<4*self.turningRadius then
            distance=self:getDubinsPathLengthToBale(candidate.bale)
        end
        if distance<(score or math.huge) then best,score,plan=candidate,distance,candidatePlan end
    end
    if best then
        self:debug('Bale approach: selected %d of %d candidates, estimated distance %.1f m, plan=%s',
            best.bale:getId(),#candidates,score,tostring(plan~=nil))
        return best.bale,score,best.ix
    end
    self:debug('Bale approach: no safe receiving line within +/-0.5 m for %d candidates',#candidates)
    -- Let the existing bounded retry flow try other bales. Do not terminate the
    -- whole job inside candidate ranking just because the nearest shortlist failed.
    if candidates[1] then
        return candidates[1].bale,candidates[1].distance,candidates[1].ix
    end
end

function AIDriveStrategyFindBales:getDubinsPathLengthToBale(bale)
    local start = PathfinderUtil.getVehiclePositionAsState3D(self.vehicle)
    local goal = self:getBaleTarget(bale)
    local solution = PathfinderUtil.dubinsSolver:solve(start, goal, self.turningRadius)
    return solution:getLength(self.turningRadius)
end

function AIDriveStrategyFindBales:findPathToNextBale()
    if self.bumpedIntoAnotherBale then
        self.bumpedIntoAnotherBale = false
        self:debug("Bumped into a bale other than the target on the way, rescanning.")
        self:findBales()
    end
    local bale, d, ix = self:findClosestBale(self.bales)
    if bale then
        if bale:isLoaded() then
            self:debug('Bale %d is already loaded, skipping', bale:getId())
            table.remove(self.bales, ix)
        else
            self:startPathfindingToBale(bale)
            -- remove bale from list
            table.remove(self.bales, ix)
        end
    end
end

--- The trick here is to get a target direction at the bale
function AIDriveStrategyFindBales:getBaleTarget(bale)
    -- first figure out the direction at the goal, as the pathfinder needs that.
    -- for now, just use the direction from our location towards the bale
    local xb, zb, yRot, d = bale:getPositionInfoFromNode(self.vehicle:getAIDirectionNode())
    return State3D(xb, -zb, CpMathUtil.angleFromGame(yRot))
end

--- Sets the driver as finished, so either a path
--- to the start marker as a park position can be used
--- or the driver stops directly.
function AIDriveStrategyFindBales:setFinished()
    if not self:isReadyToFoldImplements() then
        -- Waiting until the folding has finished..
        self:debugSparse("Waiting until an animation has finish, so the driver can be released ..")
        return
    end
    self.vehicle:prepareForAIDriving()
    if not self.vehicle:getIsAIReadyToDrive() then
        -- Waiting until the folding has finished..
        self:debugSparse("Waiting until an animation has finish, so the driver can be released ..")
        return
    end
    if self.invertedStartPositionMarkerNode then
        self:debug("A valid start position is found, so the driver tries to finish at the inverted goal node")
        self:startPathfindingToStartMarker()
    else
        self:finishJob()
    end
end

--- Finishes the job with the correct stop reason, as
--- the correct reason is needed for a possible AD takeover.
function AIDriveStrategyFindBales:finishJob()
    if self:areBaleLoadersFull() then
        self:debug('All the bale loaders are full, so stopping the job.')
        self.vehicle:stopCurrentAIJob(AIMessageErrorIsFull.new())
    elseif self:hasBalesLoaded() then
        if self.baleLoaderController and self.baleLoaderController:isChangingBaleSize() then
            self:debug('There really are no more bales on the field, so stopping the job')
            self.vehicle:stopCurrentAIJob(AIMessageSuccessFinishedJob.new())
        else
            self:debug('No more bales found on the field, so stopping the job and sending the loader to unload the bales.')
            self.vehicle:stopCurrentAIJob(AIMessageErrorIsFull.new())
        end
    elseif self.baleLoader and self.wrongWrapTypeFound then
        self:debug('Only bales with a wrong wrap type are left on the field.')
        self.vehicle:stopCurrentAIJob(AIMessageErrorWrongBaleWrapType.new())
    else
        self:debug('No more bales left on the field and no bales are loader and so on ..')
        self.vehicle:stopCurrentAIJob(AIMessageSuccessFinishedJob.new())
    end
end

-----------------------------------------------------------------------------------------------------------------------
--- Pathfinding
-----------------------------------------------------------------------------------------------------------------------

--- Pathfinding has finished
---@param controller PathfinderController
---@param success boolean
---@param course Course|nil
---@param goalNodeInvalid boolean|nil
function AIDriveStrategyFindBales:onPathfindingFinished(controller,
                                                        success, course, goalNodeInvalid)
    if self.state == self.states.DRIVING_TO_NEXT_BALE then
        if success then
            self.balesTried = {}
            self.baleOffsetFailures = 0
            self.baleOtherPathFailures = 0
            if self.baleApproach then
                local plan=self.baleApproach
                -- Preserve the searched pose; do not generate a new line from
                -- the tractor's instantaneous heading at the end of the search.
                self.baleApproachStartIx=course:getNumberOfWaypoints()
                course:append(Course.createFromTwoWorldPositions(self.vehicle,plan.sx,plan.sz,
                    plan.ex,plan.ez,0,0,0,0.75,plan.reverse == true))
            end
            self:startCourse(course, 1)
            self:onStartDrivingToBale()
        else
            if self.balePathFailureReason == 'offset' then
                self.baleOffsetFailures = (self.baleOffsetFailures or 0) + 1
            else
                self.baleOtherPathFailures = (self.baleOtherPathFailures or 0) + 1
            end
            g_baleToCollectManager:unlockBalesByDriver(self)
            if #self.balesTried < 5 and #self.bales > #self.balesTried then
                if goalNodeInvalid then
                    -- there may be another bale too close to the previous one
                    self:debug('Finding path to next bale failed, goal node invalid.')
                    self:retryPathfindingWithAnotherBale()
                elseif not self.baleRecoveryReverseUsed and self:isNearFieldEdge() then
                    self.balesTried = {}
                    self:debug('Finding path to next bale failed, we are close to the field edge, back up a bit and then try again')
                    self:startReversing(self.states.REVERSING_AFTER_PATHFINDER_FAILURE)
                else
                    self:debug('Finding path to next bale failed, but we are not too close to the field edge')
                    self:retryPathfindingWithAnotherBale()
                end
            else
                self:info('No path to remaining bales after %d target attempts, giving up', #self.balesTried)
                self.balesTried = {}
                self:stopAfterBalePathFailure()
            end
        end
    elseif self.state == self.states.DRIVING_TO_START_MARKER then
        if success then
            --- Append a straight alignment segment
            local x, _, z = course:getWaypointPosition(course:getNumberOfWaypoints())
            local dx, _, dz = localToWorld(self.invertedStartPositionMarkerNode, self.invertedGoalPositionOffset, 0, 0)

            course:append(Course.createFromTwoWorldPositions(self.vehicle, x, z, dx, dz,
                    0, 0, 0, 3, false))
            self:startCourse(course, 1)
        else
            self:finishJob()
        end
    end
end

--- After pathfinding failed, retry with another bale
function AIDriveStrategyFindBales:retryPathfindingWithAnotherBale()
    self:debug("Retrying with another bale.")
    local bale, d, ix = self:findClosestBale(self.bales, self.balesTried)
    if bale then
        self:startPathfindingToBale(bale)
    else
        self.balesTried = {}
        self:debug("No valid bale found on retry!")
        self:stopAfterBalePathFailure()
    end
end

--- No shared fieldwork/pathfinder offsets are changed by the bale planner.
function AIDriveStrategyFindBales:createBaleApproachPlanner()
    if not BaleApproachPlanner.getPickup(self.vehicle) then return nil end
    return BaleApproachPlanner(self.vehicle,self.turningRadius,self.vehicle:cpGetFieldPolygon(),self:getConfiguredOffset())
end

function AIDriveStrategyFindBales:getPathfinderBaleTargetAsGoalNode(bale)
    local safeDistanceFromBale = bale:getSafeDistance()
    local halfVehicleWidth = AIUtil.getWidth(self.vehicle) / 2
    local goal = self:getBaleTarget(bale)
    local configuredOffset = self:getConfiguredOffset()
    local offset = Vector(0, safeDistanceFromBale + configuredOffset)
    goal:add(offset:rotate(goal.t))
    self:debug('Start pathfinding to next bale (%d), safe distance from bale %.1f, half vehicle width %.1f, configured offset %s',
            bale:getId(), safeDistanceFromBale, halfVehicleWidth,
            configuredOffset and string.format('%.1f', configuredOffset) or 'n/a')
    return goal
end

---@param bale BaleToCollect
function AIDriveStrategyFindBales:startPathfindingToBale(bale)
    self.state = self.states.DRIVING_TO_NEXT_BALE
    self.balePathFailureReason = nil
    self.baleApproachStartIx=nil
    self.ppc:setNormalLookaheadDistance()
    g_baleToCollectManager:lockBale(bale:getBaleObject(), self)
    local objectsToIgnore = self:getBalesToIgnore()
    -- ignore the target bale, we actually want to hit it, there really is no reason to trigger collisions with it
    table.insert(objectsToIgnore, bale:getBaleObject())
    local context = PathfinderContext(self.vehicle):checkFieldTerrain(true):objectsToIgnore(objectsToIgnore)
    context:allowReverse(false):maxFruitPercent(self.settings.avoidFruit:getValue() and 10 or math.huge)
    table.insert(self.balesTried, bale)
    self.pathfinderController:registerListeners(self, self.onPathfindingFinished, nil,
            self.onPathfindingObstacleAtStart)
    local planner=self:createBaleApproachPlanner()
    self.baleApproach=nil
    if planner then
        -- Ranking used geometry only. Select the actual receiving direction
        -- once below, against the measured constraints for this target.
        -- Native constraints are measured once, then reused for both the short
        -- receiving line and the one full pathfinder request for this target.
        context:mustBeAccurate(true)
        local constraints=PathfinderConstraints(context)
        self.pathfinderController:start(context,0,function()
            local plan,reason=planner:plan(bale,constraints)
            self.balePathFailureReason=reason
            self.baleApproach=plan
            if not plan then
                self:debug('Bale approach: no valid receiving line (reason=%s), trying another bale',tostring(reason))
                -- This rejects the receiving line at the target, not the vehicle's
                -- starting position. Do not trigger the obstacle-at-start reverse
                -- handler: try the next bale through the bounded retry flow.
                return nil,PathfinderResult(true,nil,true)
            end
            self:debug('Bale approach: bale=%d offset=%.1f correction=%.1f straight=%.1f edge=%s heading=%.1f',
                bale:getId(),plan.offset,plan.correction,plan.lead,tostring(plan.edge),math.deg(plan.goal.t))
            local start=PathfinderUtil.getVehiclePositionAsState3D(self.vehicle)
            PathfinderUtil.initializeTrailerHeading(start,constraints.vehicleData)
            local distance=math.sqrt((start.x-plan.goal.x)^2+(start.y-plan.goal.y)^2)
            local directHybrid=distance<=40
            self:debug('Bale approach: directions tested %d/%d, target distance %.1f m, direct hybrid %s',
                plan.testedDirections,plan.directionCount,distance,tostring(directHybrid))
            return PathfinderUtil.startPathfinding(self.vehicle,start,plan.goal,constraints,false,true,
                context._maxIterations,context._hybridRange,directHybrid)
        end)
    else
        self.baleApproach=nil
        self.pathfinderController:findPathToGoal(context,self:getPathfinderBaleTargetAsGoalNode(bale))
    end
end

--- Searches for a path to the start marker in the inverted direction.
function AIDriveStrategyFindBales:startPathfindingToStartMarker()
    if self.universalAutoloadUnload then
        self.universalAutoloadController:pauseForFieldUnload()
    end
    self.baleApproach=nil
    self.baleApproachStartIx=nil
    self.ppc:setNormalLookaheadDistance()
    self.state = self.states.DRIVING_TO_START_MARKER
    local context = PathfinderContext(self.vehicle):checkFieldTerrain(true):objectsToIgnore(self:getBalesToIgnore())
    context:allowReverse(false):maxFruitPercent(self.settings.avoidFruit:getValue() and 10 or math.huge)
    self.pathfinderController:findPathToNode(context, self.invertedStartPositionMarkerNode,
            self.invertedGoalPositionOffset, -1.5 * AIUtil.getLength(self.vehicle), 2)
end

function AIDriveStrategyFindBales:onPathfindingObstacleAtStart(controller, lastContext, maxDistance, trailerCollisionsOnly)
    g_baleToCollectManager:unlockBalesByDriver(self)
    if self.baleRecoveryReverseUsed then
        -- Keep the tried list: another failed search must not start a new
        -- ten-metre reverse or restart the same recovery episode indefinitely.
        self:debug('Bale recovery: reverse already used, trying another bale')
        if self.state == self.states.DRIVING_TO_NEXT_BALE then
            self:onPathfindingFinished(controller, false, nil, false)
        else
            self:finishJob()
        end
        return
    end
    self.balesTried = {}
    self:debug('Pathfinding detected obstacle at start, back up and retry')
    if self.universalAutoloadUnload and self.state==self.states.DRIVING_TO_START_MARKER then
        self.ualReturnToStartAfterRecovery=true
    end
    self:startReversing(self.states.REVERSING_DUE_TO_OBSTACLE_AHEAD)
end

function AIDriveStrategyFindBales:startReversing(state)
    -- Both recovery reasons share one allowance, reset only by a real pickup.
    if self.baleRecoveryReverseUsed then return end
    self.baleRecoveryReverseUsed = true
    self.state = state
    self:startCourse(Course.createStraightReverseCourse(self.vehicle, 10), 1)
end

function AIDriveStrategyFindBales:isNearFieldEdge()
    local x, _, z = localToWorld(self.vehicle:getAIDirectionNode(), 0, 0, 0)
    local vehicleIsOnField = CpFieldUtil.isOnField(x, z)
    x, _, z = localToWorld(self.vehicle:getAIDirectionNode(), 0, 0, 1.2 * self.turningRadius)
    local isFieldInFrontOfVehicle = CpFieldUtil.isOnFieldArea(x, z)
    self:debug('vehicle is on field: %s, field in front of vehicle: %s',
            tostring(vehicleIsOnField), tostring(isFieldInFrontOfVehicle))
    return vehicleIsOnField and not isFieldInFrontOfVehicle
end

-----------------------------------------------------------------------------------------------------------------------
--- Event listeners
-----------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyFindBales:onWaypointPassed(ix, course)
    if self.baleFinderDeleted then return end
    if self.baleFieldUnloadActive and course:isLastWaypointIx(ix) then
        self:onBaleUnloadWaypointPassed()
        return
    end
    if course:isLastWaypointIx(ix) then
        if self.state == self.states.CLEARING_THREE_POINT_WRAPPER then
            self:collectNextBale()
        elseif self.state == self.states.DRIVING_TO_NEXT_BALE then
            self:debug('last waypoint while driving to next bale reached')
            self:startApproachingBale()
        elseif self.state == self.states.WORKING_ON_BALE then
            if self.baleWrapperController and self.baleWrapperController:isWorking() then
                return -- A short receiving line may end while the wrapper is still busy.
            end
            if self.baleWrapperController and self.baleWrapperController.threePoint then
                self:workOnBale()
                return
            end
            self:debug('last waypoint on bale pickup reached, start collecting bales again')
            self:collectNextBale()
        elseif self.state == self.states.APPROACHING_BALE then
            self:debug('looks like somehow we missed a bale, rescanning field')
            self.bales = self:findBales()
            self:collectNextBale()
        elseif self.state == self.states.REVERSING_AFTER_PATHFINDER_FAILURE then
            self:debug('backed up after pathfinder failed, trying again')
            self.state = self.states.SEARCHING_FOR_NEXT_BALE
        elseif self.state == self.states.REVERSING_DUE_TO_OBSTACLE_AHEAD then
            if self.ualReturnToStartAfterRecovery then
                self.ualReturnToStartAfterRecovery=nil
                self:debug('UAL return-to-start recovery finished, retrying start marker without resuming collection')
                self:startPathfindingToStartMarker()
            else
                self:debug('backed due to obstacle, trying again')
                self.state = self.states.SEARCHING_FOR_NEXT_BALE
            end
        elseif self.state == self.states.DRIVING_TO_START_MARKER then
            self:debug("Inverted start marker position is reached.")
            self:finishJob()
        end
    end
end

function AIDriveStrategyFindBales:startApproachingBale()
    if self.baleApproach then
        self:debug('Bale approach: receiving line finished without pickup, rescanning')
        self.bales=self:findBales()
        self:collectNextBale()
        return
    end
    self:debug('Approaching bale...')
    self:startCourse(Course.createStraightForwardCourse(self.vehicle, 20), 1)
    self.state = self.states.APPROACHING_BALE
end

--- this the part doing the actual work on the field after/before all
--- implements are started/lowered etc.
function AIDriveStrategyFindBales:getDriveData(dt, vX, vY, vZ)
    if self.baleFinderDeleted then return 0,0,true,0,100 end
    self:updateLowFrequencyImplementControllers()
    if self.baleFinderDeleted then return 0,0,true,0,100 end
    self:updateLowFrequencyPathfinder()
    if self.baleFinderDeleted then return 0,0,true,0,100 end
    if self.baleFieldUnloadActive then
        self:driveBaleFieldUnload()
    elseif self.state == self.states.WAITING_FOR_FIELD_BOUNDARY_DETECTION then
        self:setMaxSpeed(0)
        if self:waitForFieldBoundary() then
            self:debug('Have field boundary now, checking positions.')
            if self:isPositionOk() then
                self.state = self.states.INITIAL
            end
        end
    elseif self.state == self.states.INITIAL then
        if self:getCanContinueWork() then
            CpVehicleSettings.setAutomaticBaleCollectorOffset(self.vehicle, nil, true)
            if self.universalAutoloadUnload then
                -- Reconstruct the depot with the final startup offset, before
                -- selecting a target from a scan made while unfolding.
                self:scanUniversalAutoloadRow()
                self.bales=self:findBales()
            end
            self.state = self.states.SEARCHING_FOR_NEXT_BALE
        else
            --- Waiting until the unfolding has finished.
            if self.bales == nil then
                --- Makes sure the hud bale counter already gets updated
                self.bales = self:findBales()
            end
            self:setMaxSpeed(0)
        end
    elseif self.state == self.states.SEARCHING_FOR_NEXT_BALE then
        self:setMaxSpeed(0)
        self:debug('work: searching for next bale')
        self:collectNextBale()
    elseif self.state == self.states.WAITING_FOR_PATHFINDER then
        self:setMaxSpeed(0)
    elseif self.state == self.states.DRIVING_TO_NEXT_BALE then
        self:setMaxSpeed(self.settings.fieldSpeed:getValue())
        if self.baleApproachStartIx and self.ppc:getCurrentWaypointIx()>=self.baleApproachStartIx then
            self.state=self.states.APPROACHING_BALE
            self.ppc:setShortLookaheadDistance()
            self:setMaxSpeed(self.settings.fieldWorkSpeed:getValue()/2)
        end
        if self.baleApproach and self.baleWrapperController and self.baleWrapperController:isWorking() then
            self:approachBale()
        end
        if not self.bumpedIntoAnotherBale and self.baleLoaderController and self.baleLoaderController:isGrabbingBale() then
            -- we are not at the bale yet but grabbing something, likely bumped into another bale
            self.bumpedIntoAnotherBale = true
        end
    elseif self.state == self.states.APPROACHING_BALE then
        self:setMaxSpeed(self.settings.fieldWorkSpeed:getValue() / 2)
        self:approachBale()
    elseif self.state == self.states.CLEARING_THREE_POINT_WRAPPER then
        self:setMaxSpeed(3)
    elseif self.state == self.states.WORKING_ON_BALE then
        self:workOnBale()
        self:setMaxSpeed(0)
    elseif self.state == self.states.REVERSING_AFTER_PATHFINDER_FAILURE then
        self:setMaxSpeed(self.settings.reverseSpeed:getValue())
    elseif self.state == self.states.REVERSING_DUE_TO_OBSTACLE_AHEAD then
        self:setMaxSpeed(self.settings.reverseSpeed:getValue())
    elseif self.state == self.states.DRIVING_TO_START_MARKER then
        self:setMaxSpeed(self.settings.fieldSpeed:getValue())
    elseif self.state == self.states.WAITING_FOR_IMPLEMENTS_TO_FOLD then
        self:setFinished()
        self:setMaxSpeed(0) --- folding
    end

    if self.baleFinderDeleted then return 0,0,true,0,100 end
    local moveForwards = not self.ppc:isReversing()
    local gx, gz
    if not moveForwards then
        local maxSpeed
        gx, gz, maxSpeed = self:getReverseDriveData()
        self:setMaxSpeed(maxSpeed)
    else
        gx, _, gz = self.ppc:getGoalPointPosition()
    end

    if self.baleFieldUnloadActive and self.baleUnloadProximity then
        local _,_,_,limit=self.baleUnloadProximity:getDriveData(self.maxSpeed,moveForwards)
        self:setMaxSpeed(limit)
    end
    return gx, gz, moveForwards, self.maxSpeed, 100
end

function AIDriveStrategyFindBales:approachBale()
    if self.baleLoaderController then
        if self.baleLoaderController:isGrabbingBale() then
            self:debug('Start picking up bale')
            self.baleRecoveryReverseUsed = false
            self.state = self.states.WORKING_ON_BALE
            self.numBalesLeftOver = math.max(self.numBalesLeftOver - 1, 0)
        end
    elseif self.baleWrapper then
        self.baleWrapperController:handleBaleWrapper()
        if self.baleWrapperController:isWorking() then
            self:debug('Start wrapping bale')
            self.baleRecoveryReverseUsed = false
            self.state = self.states.WORKING_ON_BALE
            self.numBalesLeftOver = math.max(self.numBalesLeftOver - 1, 0)
        end
    else
        if self:isReadyToLoadNextBale() then 
            self.baleRecoveryReverseUsed = false
            self:debug('Successfully loaded a baled')
            self:collectNextBale()
            self.numBalesLeftOver = math.max(self.numBalesLeftOver - 1, 0)
        end
    end
end

--- Check if we have the field polygon (as we need it to find the bales) and if we are on or close to the field.
--- The field polygon generation is started by the job and if we direct start, may not have finished yet.
--- Once we have it, check the vehicle and start positions.
function AIDriveStrategyFindBales:isPositionOk()
    --- check, if the vehicle is near the field.
    local x, _, z = getWorldTranslation(self.vehicle.rootNode)
    if CpMathUtil.isPointInPolygon(self.vehicle:cpGetFieldPolygon(), x, z) or
            CpMathUtil.isWithinDistanceToPolygon(self.vehicle:cpGetFieldPolygon(), x, z, AIDriveStrategyFindBales.minStartDistanceToField) then
        -- now check the start position
        x, z = self.jobParameters.startPosition:getPosition()
        local angle = self.jobParameters.startPosition:getAngle()
        if x ~= nil and z ~= nil and angle ~= nil then
            --- Additional safety check, if the position is on the field or near it.
            if CpMathUtil.isPointInPolygon(self.vehicle:cpGetFieldPolygon(), x, z)
                    or CpMathUtil.isWithinDistanceToPolygon(self.vehicle:cpGetFieldPolygon(), x, z,
                    2 * AIDriveStrategyFindBales.minStartDistanceToField) then
                --- Goal position marker set in the ai menu rotated by 180 degree.
                self.invertedStartPositionMarkerNode = CpUtil.createNode("Inverted Start position marker",
                        x, z, angle + math.pi)
                self:debug("Valid goal position marker was set.")
            else
                self:debug("Start position is too far away from the field for a valid goal position!")
            end
        else
            self:debug("Invalid start position found!")
        end
    else
        self:debug('Vehicle not on field or too far away from field')
        self.vehicle:stopCurrentAIJob(AIMessageErrorTooFarFromField.new())
        return false
    end
    return true
end

function AIDriveStrategyFindBales:workOnBale()
    if self.baleLoaderController then
        if not self.baleLoaderController:isGrabbingBale() then
            self:debug('Bale picked up, moving on to the next')
            self:collectNextBale()
        end
    end
    if self.baleWrapper then
        self.baleWrapperController:handleBaleWrapper()
        if not self.baleWrapperController:isWorking() then
            self.lastBale = self.baleWrapperController:getLastDroppedBale()
            self:debug('Bale wrapped, moving on to the next, last dropped bale %s', self.lastBale)
            if self.baleWrapperController.threePoint then
                self:startClearingThreePointWrapper()
            else
                self:collectNextBale()
            end
        end
    end
end

--- Clear a mounted wrapper in the opposite direction to pickup. This is a
--- checked straight manoeuvre, not another pathfinder search/recovery attempt.
function AIDriveStrategyFindBales:startClearingThreePointWrapper()
    local pickup=BaleApproachPlanner.getPickup(self.vehicle)
    if not pickup then
        self.vehicle:stopCurrentAIJob(AIMessageCpErrorNoPathFound.new())
        return
    end
    local reverse=pickup.z>0
    local sign=reverse and -1 or 1
    local reference=self.vehicle:getAIDirectionNode()
    local x,_,z=getWorldTranslation(reference)
    local fx,_,fz=localDirectionToWorld(reference,0,0,1)
    local distance=4
    local context=PathfinderContext(self.vehicle):objectsToIgnore(self:getBalesToIgnore())
    local constraints=PathfinderConstraints(context)
    local heading=math.atan2(-fz,fx)
    for d=0,distance do
        local node=State3D(x+fx*d*sign,-(z+fz*d*sign),heading)
        node:setTrailerHeading(node.t)
        if not constraints:isValidNode(node,false,true) then
            self:debug('Three-point wrapper: clearing corridor blocked at %.1f m',d)
            self.vehicle:stopCurrentAIJob(AIMessageCpErrorNoPathFound.new())
            return
        end
    end
    self.baleApproach=nil
    self.baleApproachStartIx=nil
    self.state=self.states.CLEARING_THREE_POINT_WRAPPER
    self.ppc:setShortLookaheadDistance()
    self:debug('Three-point wrapper: clearing %.1f m, reverse=%s',distance,tostring(reverse))
    self:startCourse(Course.createFromTwoWorldPositions(self.vehicle,x,z,
        x+fx*distance*sign,z+fz*distance*sign,0,0,0,0.5,reverse),1)
end

function AIDriveStrategyFindBales:calculateTightTurnOffset()
    self.tightTurnOffset = 0
end

function AIDriveStrategyFindBales:getConfiguredOffset()
    return self.settings.baleCollectorOffset:getValue()
end

function AIDriveStrategyFindBales:isAutoContinueAtWaitPointEnabled()
    return true
end

function AIDriveStrategyFindBales:isStoppingAtWaitPointAllowed()
    return true
end

function AIDriveStrategyFindBales:update(dt)
    if self.baleFinderDeleted then return end
    AIDriveStrategyCourse.update(self, dt)
    -- PPC/pathfinder callbacks can stop and delete this strategy synchronously.
    -- Do not keep drawing or touching sensors after that callback returns.
    if self.baleFinderDeleted then return end
    self:updateImplementControllers(dt)
    if self.baleFinderDeleted then return end

    if CpDebug:isChannelActive(self.debugChannel, self.vehicle) then
        self:drawBaleFieldUnload()
        if self.baleApproach then
            local p=self.baleApproach
            local sy=getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,p.sx,0,p.sz)+0.2
            local ey=getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,p.ex,0,p.ez)+0.2
            DebugUtil.drawDebugLine(p.sx,sy,p.sz,p.ex,ey,p.ez,1,0,1)
            -- Read-only alignment diagnosis: magenta = tractor receiving line,
            -- cyan = intended pickup line; green/yellow = actual headings.
            local lx,lz=p.fz,-p.fx
            DebugUtil.drawDebugLine(p.sx-lx*p.offset,sy,p.sz-lz*p.offset,
                p.ex-lx*p.offset,ey,p.ez-lz*p.offset,0,1,1)
            local reference=self.vehicle:getAIDirectionNode()
            local x,y,z=getWorldTranslation(reference)
            local fx,_,fz=localDirectionToWorld(reference,0,0,1)
            DebugUtil.drawDebugLine(x,y+0.5,z,x+fx*5,y+0.5,z+fz*5,0,1,0)
            local pickup=BaleApproachPlanner.getPickup(self.vehicle)
            if pickup then
                local tool=pickup.object
                local spec=tool.spec_baleWrapper or tool.spec_baleLoader
                local grabber=spec and spec.baleGrabber
                local node=grabber and (grabber.grabNode or grabber.triggerNode)
                if node and node~=0 and entityExists(node) then
                    local px,py,pz=getWorldTranslation(node)
                    local tx,_,tz=localDirectionToWorld(tool.rootNode,0,0,1)
                    DebugUtil.drawDebugLine(px,py+0.5,pz,px+tx*5,py+0.5,pz+tz*5,1,1,0)
                    local lateral=(px-p.sx)*lx+(pz-p.sz)*lz+p.offset
                    local angle=math.deg(math.acos(math.max(-1,math.min(1,tx*p.fx+tz*p.fz))))
                    Utils.renderTextAtWorldPosition(px,py+2,pz,
                        string.format('Pickup: lateral %.2f m, heading %.1f deg',lateral,angle),
                        getCorrectTextSize(0.012),0)
                end
            end
        end
        if self.course then
            self.course:draw()
        elseif self.ppc:getCourse() then
            self.ppc:getCourse():draw()
        end
    end
    if not self.baleFieldUnloadActive and self.state ~= self.states.DRIVING_TO_START_MARKER and
            self.state ~= self.states.WAITING_FOR_IMPLEMENTS_TO_FOLD then
        if self:areBaleLoadersFull() then
            if self.baleUnloadNode then
                if self.state ~= self.states.INITIAL and self.state ~= self.states.WAITING_FOR_FIELD_BOUNDARY_DETECTION then
                    self:startBaleFieldUnload(false)
                end
            else self.state = self.states.WAITING_FOR_IMPLEMENTS_TO_FOLD end
        end
    end
    --- Ignores the loaded auto loader bales.
    --- TODO: Maybe add a delay here?
    local loadedBales = self:getBalesToIgnore()
    for _, bale in pairs(loadedBales) do
        --- Makes sure these loaded bales from an autoload trailer,
        --- can't be selected as a target by another bale loader.
        g_baleToCollectManager:temporarilyLeaseBale(bale)
    end
end

---@param status CpStatus
function AIDriveStrategyFindBales:updateCpStatus(status)
    status:setBaleData(self.numBalesLeftOver)
end
-----------------------------------------------------------------------------------------------------------------------
--- Optional native bale-loader field unloading. Collection/receiving-line planning is unchanged.
-----------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyFindBales:isDepositedBale(object)
    return self.depositedBales[object] == true
end

local function baleUnloadRadius(bale)
    return math.max(0.5,math.sqrt((bale.width or 1.2)^2+
        (bale.diameter or bale.length or 1.5)^2)/2)
end

--- Only extend the connected row starting at the marker, not every bale
--- anywhere in a long strip. This also recognises previous loads after restart.
--- Objects remain physical/pathfinder obstacles; only target selection excludes them.
function AIDriveStrategyFindBales:scanBaleUnloadRow()
    local candidates={}
    local carried={}
    for _,bale in ipairs(self.baleLoader:getLoadedBales()) do carried[bale]=true end
    for _,bale in pairs(g_baleToCollectManager:getBales()) do
        if bale.nodeId and entityExists(bale.nodeId) and not carried[bale] and not bale.mountObject and
                not (bale.getIsMounted and bale:getIsMounted()) then
            local x,y,z=getWorldTranslation(bale.nodeId)
            local lx,_,lz=worldToLocal(self.baleUnloadNode,x,y,z)
            local radius=baleUnloadRadius(bale)
            if math.abs(lx)<self.baleUnloadWidth/2+radius and lz>=-6 and lz<=80 then
                table.insert(candidates,{bale=bale,z=lz,radius=radius})
            end
        end
    end
    table.sort(candidates,function(a,b) return a.z<b.z end)
    local front=0
    for _,entry in ipairs(candidates) do
        if entry.z-entry.radius<=front+6 then
            front=math.max(front,entry.z+entry.radius)
            self.depositedBales[entry.bale]=true
        end
    end
    self.baleUnloadRowEnd=front
    return front
end

function AIDriveStrategyFindBales:ignoreBalesDuringFieldUnload(object,vehicle,moveForwards)
    if self.universalAutoloadUnload then
        for _,loaded in ipairs(self.universalAutoloadController:getBalesToIgnore()) do
            if object==loaded then return true end
        end
        return false
    end
    -- Only currently carried bales are ignored. As soon as GIANTS releases a
    -- bale from the load, it must be detected again in both directions. Target
    -- exclusion and the last unloading batch never grant a collision exception.
    for _,bale in ipairs(self.baleLoader:getLoadedBales()) do
        if object==bale then return true end
    end
    return false
end

function AIDriveStrategyFindBales:setBaleUnloadState(state)
    self.state=state
    self.baleUnloadDeadline=g_time+180000
    self:debug('Bale field unload: %s',tostring(state.name or state))
end

function AIDriveStrategyFindBales:failBaleFieldUnload(reason)
    self:setMaxSpeed(0)
    self.baleFieldUnloadActive=false
    self:info('Bale field unload stopped: %s',reason)
    self.vehicle:stopCurrentAIJob(AIMessageCpErrorNoPathFound.new())
end

function AIDriveStrategyFindBales:startBaleFieldUnload(finalLoad)
    if self.baleFieldUnloadActive then return end
    self.baleFieldUnloadActive=true
    self.baleUnloadFinalLoad=finalLoad
    self.baleApproach=nil
    self.baleApproachStartIx=nil
    self.ppc:setNormalLookaheadDistance()
    self.pathfinderController.pathfinder=nil -- cancel a pickup search if incidental pickup filled the loader
    g_baleToCollectManager:unlockBalesByDriver(self)
    self.balesTried={}
    self:setBaleUnloadState(self.states.PREPARING_BALE_UNLOAD)
    if self.universalAutoloadUnload then
        self.universalAutoloadController:pauseForFieldUnload()
    end
    self:debug('Bale field unload: requested, final load=%s',tostring(finalLoad))
end

function AIDriveStrategyFindBales:startPathfindingToBaleUnload()
    local front=self:scanBaleUnloadRow()
    if front>70 then self:failBaleFieldUnload('marked row has reached the 70 m test limit');return end
    -- The marker describes the rear, not the tractor. A three metre gap is
    -- measured from the nearest outer edge of the existing row.
    self.baleUnloadDropZ=front>0 and front+3 or 0
    -- Native AI agent length may describe only the tractor for a bale loader.
    -- Measure to its actual rear as well, even if the hitch is currently bent.
    local vx,_,vz=getWorldTranslation(self.vehicle:getAIDirectionNode())
    local rx,_,rz=getWorldTranslation(self.baleUnloadRearNode)
    local measuredRearDistance=math.sqrt((rx-vx)^2+(rz-vz)^2)
    local totalLength=math.max(AIUtil.getLength(self.vehicle),
        measuredRearDistance+self.vehicle.size.length/2)
    self.baleUnloadSettle=math.max(10,totalLength)
    local rearDistance=math.max(self.baleUnloadHalfLength,measuredRearDistance)
    self.baleUnloadTractorZ=self.baleUnloadDropZ+rearDistance
    self.baleUnloadApproachZ=self.baleUnloadTractorZ+10
    local loaded=self:getBalesToIgnore()
    local context=PathfinderContext(self.vehicle):allowReverse(false):mustBeAccurate(true):objectsToIgnore(loaded)
    context:maxFruitPercent(self.settings.avoidFruit:getValue() and 10 or math.huge)
    self:setBaleUnloadState(self.states.WAITING_FOR_BALE_UNLOAD_PATH)
    self.pathfinderController:registerListeners(self,self.onBaleUnloadPathfindingFinished)
    self:debug('Bale field unload: row front %.1f m, rear target %.1f m, settling %.1f m',
        front,self.baleUnloadDropZ,self.baleUnloadSettle)
    self.pathfinderController:findPathToNode(context,self.baleUnloadNode,0,self.baleUnloadApproachZ,0)
end

function AIDriveStrategyFindBales:onBaleUnloadPathfindingFinished(controller,success,course)
    if not self.baleFieldUnloadActive or self.state~=self.states.WAITING_FOR_BALE_UNLOAD_PATH then return end
    if not success then self:failBaleFieldUnload('no path to the forward alignment pose');return end
    local finish=self.baleUnloadApproachZ+self.baleUnloadSettle
    if not self:isBaleUnloadLineClear(self.baleUnloadApproachZ,finish) then
        self:failBaleFieldUnload('forward alignment corridor blocked');return
    end
    local sx,_,sz=localToWorld(self.baleUnloadNode,0,0,self.baleUnloadApproachZ)
    local ex,_,ez=localToWorld(self.baleUnloadNode,0,0,finish)
    self.baleUnloadAlignmentStartIx=course:getNumberOfWaypoints()
    course:append(Course.createFromTwoWorldPositions(self.vehicle,sx,sz,ex,ez,0,0,0,1,false))
    self:setBaleUnloadState(self.states.DRIVING_TO_BALE_UNLOAD)
    self:startCourse(course,1)
end

--- Check short, straight manoeuvres once with the normal trailer footprint.
--- Actual trailer/rear alignment is measured before checking the reverse leg.
function AIDriveStrategyFindBales:isBaleUnloadLineClear(fromZ,toZ,startPose)
    local context=PathfinderContext(self.vehicle):objectsToIgnore(self:getBalesToIgnore())
    local constraints=PathfinderConstraints(context)
    local fx,_,fz=localDirectionToWorld(self.baleUnloadNode,0,0,1)
    local heading=math.atan2(-fz,fx)
    local fromX=startPose and startPose.x or 0
    local distance=math.sqrt((toZ-fromZ)^2+fromX^2)
    local function interpolateAngle(a,b,t)
        return a+((b-a+math.pi)%(2*math.pi)-math.pi)*t
    end
    for i=0,math.ceil(distance) do
        local t=distance>0 and math.min(i/distance,1) or 0
        local z=fromZ+(toZ-fromZ)*t
        local x,_,wz=localToWorld(self.baleUnloadNode,fromX*(1-t),0,z)
        local tractorHeading=startPose and interpolateAngle(startPose.heading,heading,t) or heading
        local trailerHeading=startPose and interpolateAngle(startPose.trailerHeading,heading,t) or heading
        local node=State3D(x,-wz,tractorHeading)
        node:setTrailerHeading(trailerHeading)
        if not constraints:isValidNode(node,false,true) then
            return false
        end
    end
    return true
end

function AIDriveStrategyFindBales:startBackingToBaleUnload()
    local front=self:scanBaleUnloadRow()
    self.baleUnloadDropZ=math.max(self.baleUnloadDropZ,front>0 and front+3 or 0)
    local x,y,z=getWorldTranslation(self.baleUnloadRearNode)
    local lx,_,lz=worldToLocal(self.baleUnloadNode,x,y,z)
    local fx,_,fz=localDirectionToWorld(self.baleUnloadNode,0,0,1)
    local tx,_,tz=localDirectionToWorld(self.baleLoader.rootNode,0,0,1)
    local headingError=math.deg(math.acos(math.max(-1,math.min(1,tx*fx+tz*fz))))
    local reverseDistance=lz-self.baleUnloadDropZ
    -- This is a staging pose, not the unloading pose. The existing reverse
    -- driver can correct a small displacement over a long remaining approach.
    -- Bound that correction to five degrees and two metres; keep the final
    -- unloading-position tolerance unchanged.
    local maxLateral=math.min(2,math.max(0.25,reverseDistance*math.tan(math.rad(5))))
    self:debug('Bale field unload alignment: rear lateral %.2f m (max %.2f), heading %.1f deg (max 10), reverse distance %.1f m, target %.1f m',
        lx,maxLateral,headingError,reverseDistance,self.baleUnloadDropZ)
    if math.abs(lx)>maxLateral or headingError>10 or reverseDistance<2 then
        self:failBaleFieldUnload('loader not aligned for a straight reverse');return
    end
    local vx,vy,vz=getWorldTranslation(self.vehicle:getAIDirectionNode())
    local tractorX,_,tractorZ=worldToLocal(self.baleUnloadNode,vx,vy,vz)
    local vfx,_,vfz=localDirectionToWorld(self.vehicle:getAIDirectionNode(),0,0,1)
    -- Include the actual displaced tractor and trailer headings in this
    -- short corridor check, rather than assuming an already aligned rig.
    local startPose={x=tractorX,heading=math.atan2(-vfz,vfx),trailerHeading=math.atan2(-tz,tx)}
    if not self:isBaleUnloadLineClear(tractorZ,self.baleUnloadDropZ+tractorZ-lz,startPose) then
        self:failBaleFieldUnload('reverse corridor blocked');return
    end
    local sx,_,sz=getWorldTranslation(self.baleLoader.rootNode)
    local ex,_,ez=localToWorld(self.baleUnloadNode,0,0,self.baleUnloadDropZ+self.baleUnloadHalfLength)
    self.ppc:setShortLookaheadDistance()
    self:setBaleUnloadState(self.states.REVERSING_TO_BALE_UNLOAD)
    self:startCourse(Course.createFromTwoWorldPositions(self.vehicle,sx,sz,ex,ez,0,0,0,1,true),1)
end

function AIDriveStrategyFindBales:onBaleUnloadWaypointPassed()
    if self.universalAutoloadUnload then
        if self.state==self.states.DRIVING_TO_BALE_UNLOAD then
            self:beginUniversalAutoloadUnloading()
        elseif self.state==self.states.CLEARING_UNIVERSAL_AUTOLOAD then
            self:finishUniversalAutoloadUnloading()
        end
        return
    end
    if self.state==self.states.DRIVING_TO_BALE_UNLOAD then
        self:startBackingToBaleUnload()
    elseif self.state==self.states.REVERSING_TO_BALE_UNLOAD then
        self:beginBaleUnloading()
    elseif self.state==self.states.UNLOADING_BALES then
        self:failBaleFieldUnload('unloading did not finish within the forward clearance course')
    end
end

function AIDriveStrategyFindBales:beginBaleUnloading()
    local x,y,z=getWorldTranslation(self.baleUnloadRearNode)
    local lx,_,lz=worldToLocal(self.baleUnloadNode,x,y,z)
    local fx,_,fz=localDirectionToWorld(self.baleUnloadNode,0,0,1)
    local tx,_,tz=localDirectionToWorld(self.baleLoader.rootNode,0,0,1)
    if math.abs(lx)>1 or tx*fx+tz*fz<math.cos(math.rad(15)) or math.abs(lz-self.baleUnloadDropZ)>2 then
        self:failBaleFieldUnload('rear of loader missed the unloading pose');return
    end
    self.baleUnloadStarted=false
    self:setBaleUnloadState(self.states.UNLOADING_BALES)
    self.ppc:setNormalLookaheadDistance()
    -- This is only the straight course used WHILE unloading. The native
    -- completion signal ends it; there is no separate drive-out leg afterward.
    local length=math.max(AIUtil.getLength(self.vehicle),self.baleUnloadSettle or 0)
    self:startCourse(Course.createStraightForwardCourse(self.vehicle,2*length+10),1)
end

function AIDriveStrategyFindBales:driveBaleFieldUnload()
    if self.universalAutoloadUnload then
        self:driveUniversalAutoloadFieldUnload()
        return
    end
    local speed=0
    if self.vehicle:getLastSpeed()>0.5 and (self.state==self.states.DRIVING_TO_BALE_UNLOAD or
            self.state==self.states.REVERSING_TO_BALE_UNLOAD) then
        self.baleUnloadDeadline=g_time+180000
    end
    if g_time>self.baleUnloadDeadline then self:failBaleFieldUnload('manoeuvre timed out');return end
    if self.state==self.states.PREPARING_BALE_UNLOAD then
        -- Do not toggle work/transport during a manually interrupted native
        -- unload. Leave the existing physical state intact for the player.
        if self.baleLoader.spec_baleLoader.emptyState~=BaleLoader.EMPTY_NONE then
            self:debugSparse('Bale field unload: finish the interrupted native unloading before restarting')
        elseif not self:hasBalesLoaded() then
            self:setBaleUnloadState(self.states.PREPARING_BALE_COLLECTION)
        elseif self.baleLoaderController:prepareForFieldUnload() then
            self:startPathfindingToBaleUnload()
        end
    elseif self.state==self.states.DRIVING_TO_BALE_UNLOAD then
        speed=self.settings.fieldSpeed:getValue()
        if self.baleUnloadAlignmentStartIx and self.ppc:getCurrentWaypointIx()>=self.baleUnloadAlignmentStartIx then
            speed=math.min(speed,8)
        end
    elseif self.state==self.states.REVERSING_TO_BALE_UNLOAD then
        local x,y,z=getWorldTranslation(self.baleUnloadRearNode)
        local _,_,lz=worldToLocal(self.baleUnloadNode,x,y,z)
        if lz<=self.baleUnloadDropZ+0.4 then self:beginBaleUnloading()
        else speed=math.min(4,self.settings.reverseSpeed:getValue()) end
    elseif self.state==self.states.UNLOADING_BALES then
        if not self.baleUnloadStarted then
            if self.vehicle:getLastSpeed()<0.5 and self.baleLoaderController:startFieldUnloading() then
                self.baleUnloadStarted=true
                for _,bale in ipairs(self.baleLoader:getLoadedBales()) do
                    self.depositedBales[bale]=true
                end
                self:debug('Bale field unload: native unloading started')
            end
        else
            speed=self.baleLoaderController:updateFieldUnloading()
            if self.baleLoaderController:isFieldUnloadingFinished() then
                self:scanBaleUnloadRow()
                self:setBaleUnloadState(self.states.PREPARING_BALE_COLLECTION)
            end
        end
    elseif self.state==self.states.PREPARING_BALE_COLLECTION then
        if self.baleUnloadFinalLoad then
            self.baleFieldUnloadActive=false
            self.pathfinderController:registerListeners(self,self.onPathfindingFinished,nil,self.onPathfindingObstacleAtStart)
            self.state=self.states.WAITING_FOR_IMPLEMENTS_TO_FOLD
        else
            self.baleLoaderController:onStart()
            local spec=self.baleLoader.spec_baleLoader
            if spec.isInWorkPosition and not spec.grabberIsMoving then
                self.baleFieldUnloadActive=false
                self.bales=self:findBales()
                self.balesTried={}
                self.baleRecoveryReverseUsed=false
                -- Restore pickup/start-marker listeners after the unload trip.
                self.pathfinderController:registerListeners(self,self.onPathfindingFinished,nil,self.onPathfindingObstacleAtStart)
                self.state=self.states.SEARCHING_FOR_NEXT_BALE
            end
        end
    end
    self:setMaxSpeed(speed)
end

function AIDriveStrategyFindBales:drawBaleFieldUnload()
    if self.baleFinderDeleted or not self.baleUnloadNode or not entityExists(self.baleUnloadNode) then return end
    local z=self.baleUnloadDropZ or 0
    local x,y,wz=localToWorld(self.baleUnloadNode,0,0,z)
    local ex,ey,ez=localToWorld(self.baleUnloadNode,0,0,z+12)
    DebugUtil.drawDebugLine(x,y+0.5,wz,ex,ey+0.5,ez,0,1,1)
    Utils.renderTextAtWorldPosition(x,y+2,wz,
        string.format('Bale unload: %s / forward direction; row %.1f m',
            self.universalAutoloadUnload and ('UAL '..(self.ualUnload and self.ualUnload.side or '?')) or 'REAR',
            self.baleUnloadRowEnd or 0),
        getCorrectTextSize(0.012),0)
end

--- Only a confirmed offset-only failure gets the central warning's second
--- line. Other/mixed path failures keep the ordinary no-path reason.
function AIDriveStrategyFindBales:stopAfterBalePathFailure()
    local offsetOnly = (self.baleOffsetFailures or 0)>0 and (self.baleOtherPathFailures or 0)==0
    local vehicle = self.vehicle
    self:debug('Bale approach failed: offset=%d, other=%d, adjust-offset hint=%s',
        self.baleOffsetFailures or 0,self.baleOtherPathFailures or 0,tostring(offsetOnly))
    local message = offsetOnly and AIMessageCpErrorBaleOffset.new() or AIMessageCpErrorNoPathFound.new()
    vehicle:stopCurrentAIJob(message)
end

--- UAL side unloading is intentionally independent from the proven native
--- loader reverse/drop/fold sequence above. It reuses only generic job states.
--- UAL unloading has a fixed lane distance, independent of the tuned pickup
--- distance. Keep its side; a zero pickup offset uses the selected UAL side.
function AIDriveStrategyFindBales:getUniversalAutoloadUnloadOffset()
    local pickupOffset=self:getConfiguredOffset()
    if math.abs(pickupOffset)<0.05 then
        return self.baleLoader.spec_universalAutoload.currentTipside=='left' and -2.5 or 2.5
    end
    return pickupOffset<0 and -2.5 or 2.5
end

function AIDriveStrategyFindBales:scanUniversalAutoloadRow()
    local carried={}
    for _,object in ipairs(self.universalAutoloadController:getBalesToIgnore()) do carried[object]=true end
    local candidates={}
    local volume=self.baleLoader.spec_universalAutoload.loadVolume
    local width=volume.width
    local offset=self:getUniversalAutoloadUnloadOffset()
    local centreX=self.universalAutoloadController:getStraightLoadVolumePosition()
    -- UAL places objects 1.5 load-volume widths to the selected side. Keep
    -- detecting the actual row even when HUD offset and native drop reach differ.
    local rowX=offset+centreX+(offset>0 and -1 or 1)*1.5*width
    for _,bale in pairs(g_baleToCollectManager:getBales()) do
        if not carried[bale] and bale.nodeId and entityExists(bale.nodeId) and not bale.mountObject and
                not (bale.getIsMounted and bale:getIsMounted()) then
            local x,y,z=getWorldTranslation(bale.nodeId)
            local lx,_,lz=worldToLocal(self.baleUnloadNode,x,y,z)
            local radius=math.max(0.5,math.sqrt((bale.width or 1.2)^2+
                (bale.diameter or bale.length or 1.5)^2)/2)
            if math.abs(lx-rowX)<width+radius and lz>=-6 and lz<=80 then
                candidates[#candidates+1]={bale=bale,z=lz,radius=radius}
            end
        end
    end
    table.sort(candidates,function(a,b)return a.z<b.z end)
    local front=0
    for _,entry in ipairs(candidates) do
        -- A partial first load may occupy only the far end of the load volume.
        local gap=front==0 and math.max(6,volume.length+3) or 6
        if entry.z-entry.radius<=front+gap then
            front=math.max(front,entry.z+entry.radius)
            self.depositedBales[entry.bale]=true
        end
    end
    self.baleUnloadRowEnd=front
    return front
end

function AIDriveStrategyFindBales:startUniversalAutoloadPath()
    local controller=self.universalAutoloadController
    if not controller:hasOnlyBalesLoaded() then self:failBaleFieldUnload('UAL load contains non-bale objects');return end
    local offset=self:getUniversalAutoloadUnloadOffset()
    local spec=self.baleLoader.spec_universalAutoload
    local volume=spec.loadVolume
    local front=self:scanUniversalAutoloadRow()
    if front>70 then self:failBaleFieldUnload('marked UAL row has reached the 70 m test limit');return end
    local reference=self.vehicle:getAIDirectionNode()
    -- Measure the trailer's longitudinal reach even when the hitch is bent.
    -- A long straight final section then aligns it before the actual pose check.
    local vx,_,vz=getWorldTranslation(reference)
    local rx,_,rz=getWorldTranslation(self.baleLoader.rootNode)
    local reach=math.sqrt((rx-vx)^2+(rz-vz)^2)
    local _,longitudinal=controller:getStraightLoadVolumePosition()
    local centreTarget=(front>0 and front+3 or 0)+volume.length/2
    local targetZ=centreTarget-longitudinal
    -- A drawbar/bogie and the main trailer body need more distance to align
    -- than the tractor alone. Reserve two measured rig reaches before dropping;
    -- this moves the PF staging pose back, not the final unloading position.
    local settle=math.max(20,2*(reach+self.vehicle.size.length/2+volume.length/2))
    self.ualUnload={side=offset>0 and 'right' or 'left',offset=offset,
        fromZ=targetZ-settle,toZ=targetZ,centreZ=centreTarget,settle=settle}
    if not self:isUniversalAutoloadLineClear(self.ualUnload.fromZ,targetZ) then
        self:failBaleFieldUnload('UAL alignment corridor blocked');return
    end
    local context=PathfinderContext(self.vehicle):allowReverse(false):mustBeAccurate(true):objectsToIgnore(self:getBalesToIgnore())
    context:maxFruitPercent(self.settings.avoidFruit:getValue() and 10 or math.huge)
    self:setBaleUnloadState(self.states.WAITING_FOR_BALE_UNLOAD_PATH)
    self.pathfinderController:registerListeners(self,self.onUniversalAutoloadPathFinished)
    self:debug('UAL field unload: side=%s offset=%.1f row=%.1f target=%.1f settle=%.1f',
        self.ualUnload.side,offset,front,targetZ,settle)
    self.pathfinderController:findPathToNode(context,self.baleUnloadNode,offset,self.ualUnload.fromZ,0)
end

function AIDriveStrategyFindBales:isUniversalAutoloadLineClear(fromZ,toZ)
    local constraints=PathfinderConstraints(PathfinderContext(self.vehicle):objectsToIgnore(self:getBalesToIgnore()))
    local fx,_,fz=localDirectionToWorld(self.baleUnloadNode,0,0,1)
    local heading=math.atan2(-fz,fx)
    local distance=math.abs(toZ-fromZ)
    for i=0,math.ceil(distance) do
        local t=distance>0 and math.min(i/distance,1) or 0
        local x,_,z=localToWorld(self.baleUnloadNode,self.ualUnload.offset,0,fromZ+(toZ-fromZ)*t)
        local node=State3D(x,-z,heading)
        node:setTrailerHeading(node.t)
        if not constraints:isValidNode(node,false,true) then return false end
    end
    return true
end

function AIDriveStrategyFindBales:onUniversalAutoloadPathFinished(controller,success,course)
    if self.baleFinderDeleted or not self.baleFieldUnloadActive or
            self.state~=self.states.WAITING_FOR_BALE_UNLOAD_PATH then return end
    if not success then self:failBaleFieldUnload('no path to UAL side unloading pose');return end
    local p=self.ualUnload
    if not self:isUniversalAutoloadLineClear(p.fromZ,p.toZ) then
        self:failBaleFieldUnload('UAL alignment corridor became blocked');return
    end
    local sx,_,sz=localToWorld(self.baleUnloadNode,p.offset,0,p.fromZ)
    local ex,_,ez=localToWorld(self.baleUnloadNode,p.offset,0,p.toZ)
    self.baleUnloadAlignmentStartIx=course:getNumberOfWaypoints()
    course:append(Course.createFromTwoWorldPositions(self.vehicle,sx,sz,ex,ez,0,0,0,1,false))
    self:setBaleUnloadState(self.states.DRIVING_TO_BALE_UNLOAD)
    self:startCourse(course,1)
end

function AIDriveStrategyFindBales:beginUniversalAutoloadUnloading()
    local p=self.ualUnload
    local reference=self.vehicle:getAIDirectionNode()
    local x,y,z=getWorldTranslation(reference)
    local lx,_,lz=worldToLocal(self.baleUnloadNode,x,y,z)
    local fx,_,fz=localDirectionToWorld(self.baleUnloadNode,0,0,1)
    local tx,_,tz=localDirectionToWorld(self.baleLoader.rootNode,0,0,1)
    local cx,cy,cz=getWorldTranslation(self.baleLoader.spec_universalAutoload.loadVolume.rootNode)
    local _,_,centreZ=worldToLocal(self.baleUnloadNode,cx,cy,cz)
    -- One arrival log records which gate rejected the pose. Do not mask an
    -- inaccurate longitudinal prediction by widening unrelated tolerances.
    -- Compare yaw on the ground plane. The unnormalised horizontal dot
    -- product also counted pitch on a slope as a steering/alignment error.
    local horizontalLength=math.sqrt((tx*tx+tz*tz)*(fx*fx+fz*fz))
    local headingDot=horizontalLength>0.0001 and (tx*fx+tz*fz)/horizontalLength or -1
    local headingError=math.deg(math.acos(math.max(-1,math.min(1,headingDot))))
    local spatialError=math.deg(math.acos(math.max(-1,math.min(1,tx*fx+tz*fz))))
    self:info('UAL unloading pose: tractor lateral error %.2f m (max 1), longitudinal error %.2f m (max 2), load-centre error %.2f m (max 2), trailer angle %.1f deg horizontal (max 15; including slope %.1f deg)',
        lx-p.offset,lz-p.toZ,centreZ-p.centreZ,headingError,spatialError)
    if math.abs(lx-p.offset)>1 or math.abs(lz-p.toZ)>2 or
            math.abs(centreZ-p.centreZ)>2 or headingError>15 then
        self:failBaleFieldUnload('UAL trailer missed the side unloading pose');return
    end
    p.nextAttempt=0
    self:setBaleUnloadState(self.states.UNLOADING_BALES)
end

function AIDriveStrategyFindBales:finishUniversalAutoloadUnloading()
    self.universalAutoloadController:restoreFieldUnloadSide()
    self.baleFieldUnloadActive=false
    self.pathfinderController:registerListeners(self,self.onPathfindingFinished,nil,self.onPathfindingObstacleAtStart)
    if self.baleUnloadFinalLoad then
        self.state=self.states.WAITING_FOR_IMPLEMENTS_TO_FOLD
    else
        self.universalAutoloadController:resumeAfterFieldUnload()
        self.bales=self:findBales()
        self.balesTried={}
        self.baleRecoveryReverseUsed=false
        self.state=self.states.SEARCHING_FOR_NEXT_BALE
    end
end

function AIDriveStrategyFindBales:driveUniversalAutoloadFieldUnload()
    local speed=0
    if self.vehicle:getLastSpeed()>0.5 and (self.state==self.states.DRIVING_TO_BALE_UNLOAD or
            self.state==self.states.CLEARING_UNIVERSAL_AUTOLOAD) then self.baleUnloadDeadline=g_time+180000 end
    if g_time>self.baleUnloadDeadline then self:failBaleFieldUnload('UAL unloading manoeuvre timed out');return end
    if self.state==self.states.PREPARING_BALE_UNLOAD then
        if self.vehicle:getLastSpeed()<0.5 then
            if not self:hasBalesLoaded() then
                if self.universalAutoloadController:isFull() then
                    self:failBaleFieldUnload('UAL reports full with an empty load; check bale size and UAL configuration')
                else self:finishUniversalAutoloadUnloading() end
            elseif not UniversalAutoloadController.supportsFieldUnload(self.baleLoader) then self:failBaleFieldUnload('UAL side unloading unavailable')
            elseif self.universalAutoloadController:isReadyForFieldUnloadTravel() then self:startUniversalAutoloadPath()
            end
        end
    elseif self.state==self.states.DRIVING_TO_BALE_UNLOAD then
        speed=self.settings.fieldSpeed:getValue()
        if self.baleUnloadAlignmentStartIx and self.ppc:getCurrentWaypointIx()>=self.baleUnloadAlignmentStartIx then speed=math.min(speed,8) end
    elseif self.state==self.states.UNLOADING_BALES then
        local p=self.ualUnload
        if self.vehicle:getLastSpeed()<0.5 and g_time>=p.nextAttempt then
            p.nextAttempt=g_time+1000
            local started,reason,batch=self.universalAutoloadController:tryFieldUnloading(p.side)
            if started then
                local carried={}
                for _,bale in ipairs(self.universalAutoloadController:getBalesToIgnore()) do carried[bale]=true end
                for _,bale in ipairs(batch) do
                    if not carried[bale] then self.depositedBales[bale]=true end
                end
                if next(carried) then self:failBaleFieldUnload('UAL unloaded only part of the load');return end
                self:scanUniversalAutoloadRow()
                -- Clear a complete rig length before selecting another path.
                -- Four metres left the long trailer beside its own new stack.
                -- The depot filter remains active after the normal UAL AI
                -- loading mode resumes; these bales can never be reloaded.
                local node=self.vehicle:getAIDirectionNode()
                local x,_,z=getWorldTranslation(node)
                local fx,_,fz=localDirectionToWorld(node,0,0,1)
                local heading=math.atan2(-fz,fx)
                local trailer=self.baleLoader
                local rear=trailer.size.length/2-(trailer.size.lengthOffset or 0)
                local rx,_,rz=localToWorld(trailer.rootNode,0,0,-rear)
                local distance=math.max(AIUtil.getLength(self.vehicle),
                    math.sqrt((rx-x)^2+(rz-z)^2)+self.vehicle.size.length/2)
                p.clearDistance=distance
                local constraints=PathfinderConstraints(PathfinderContext(self.vehicle):objectsToIgnore(self:getBalesToIgnore()))
                for i=0,math.ceil(distance) do
                    local d=math.min(i,distance)
                    local state=State3D(x+fx*d,-(z+fz*d),heading);state:setTrailerHeading(state.t)
                    if not constraints:isValidNode(state,false,true) then self:failBaleFieldUnload('UAL forward clearance blocked');return end
                end
                self:setBaleUnloadState(self.states.CLEARING_UNIVERSAL_AUTOLOAD)
                self:startCourse(Course.createStraightForwardCourse(self.vehicle,distance),1)
                self:debug('UAL field unload: %d bales deposited, clearing forward %.1f m (complete rig)',#batch,distance)
            else
                self:debugSparse('UAL field unload waiting: %s',reason)
            end
        end
    elseif self.state==self.states.CLEARING_UNIVERSAL_AUTOLOAD then
        speed=2
    end
    self:setMaxSpeed(speed)
end
