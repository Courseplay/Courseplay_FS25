-- This file is part of Courseplay (https://github.com/Courseplay/Courseplay_FS25).
-- Copyright (C) 2026 Courseplay Dev Team. Distributed under GPL-3.0-or-later.
--- Return a harvested header to the external trailer used at the start of this job.
--- The combine keeps its existing fieldwork task; only server-side driving is delegated.
AIDriveStrategyReturnHeader = CpObject(AIDriveStrategyCourse)
AIDriveStrategyReturnHeader.myStates = {
    PREPARING = {}, LOWERING_INTEGRATED = {}, DEPLOYING_INTEGRATED = {}, CONVERTING_HEADER = {}, DRIVING_TO_TRAILER = {}, PLACING_HEADER = {},
    DETACHING_HEADER = {}, WAITING_FOR_MOUNT = {}, CLEARING_HEADER = {},
    DRIVING_TO_DRAWBAR = {}, COUPLING_TRAILER = {}, WAITING_FOR_COUPLING = {}, FINISHED = {}
}
AIDriveStrategyReturnHeader.maxDistanceFromField = 20
-- The original trailer's native lock position snaps the released header into place.
AIDriveStrategyReturnHeader.placementDistanceTolerance = 0.75
AIDriveStrategyReturnHeader.placementAngleTolerance = math.rad(15)

local function alive(object)
    return object ~= nil and not object.isDeleted and object.rootNode ~= nil and entityExists(object.rootNode)
end

local function heading(node, reference)
    local x, _, z
    if reference then
        x, _, z = localDirectionToLocal(node, reference, 0, 0, 1)
    else
        x, _, z = localDirectionToWorld(node, 0, 0, 1)
    end
    return MathUtil.getYRotationFromDirection(x, z)
end

--- Save before the trailer is detached or the header is removed. No world pose is
--- restored by teleporting: this is only a target for real driving and native mounting.
function AIDriveStrategyReturnHeader.remember(vehicle, trailer, header)
    if not vehicle.isServer or not alive(trailer) or not alive(header) then return end
    local implement = vehicle:getImplementByObject(trailer)
    if not implement then return end
    local cutterInputNode
    for _, joint in ipairs(header:getInputAttacherJoints()) do
        if joint.jointType == AttacherJoints.JOINTTYPE_CUTTER or
                joint.jointType == AttacherJoints.JOINTTYPE_CUTTERHARVESTER then
            cutterInputNode = joint.node
            break
        end
    end
    local trailerInput = trailer:getInputAttacherJoint()
    if not cutterInputNode or not trailerInput then return end
    local x, y, z = localToLocal(cutterInputNode, trailer.rootNode, 0, 0, 0)
    vehicle.spec_cpAIFieldWorker.headerTransport = {
        trailer = trailer, header = header, cutterInputNode = cutterInputNode,
        mountPosition = {x, y, z}, mountHeading = heading(header.rootNode, trailer.rootNode),
        rearJointIndex = implement.jointDescIndex, trailerInputNode = trailerInput.node,
        ownerFarmId = trailer:getOwnerFarmId()
    }
    CpUtil.debugVehicle(CpDebug.DBG_FIELDWORK, vehicle,
        'Header return: remembered %s on original trailer %s', CpUtil.getName(header), CpUtil.getName(trailer))
end

--- Only the original, unoccupied and unclaimed trailer in/near this field qualifies.
function AIDriveStrategyReturnHeader.canStart(vehicle, data, polygon)
    if not vehicle.isServer or not data or not alive(data.trailer) or not alive(data.header) then
        return false, 'trailer/header missing'
    end
    if data.integrated then
        local cutter, transport = AIUtil.getHeaderTransportJoints(data.header)
        local active = cutter and data.header:getInputAttacherJoint()
        local allowed = cutter ~= nil and transport ~= nil and active ~= nil and
            (active.jointType == AttacherJoints.JOINTTYPE_CUTTER or active.jointType == AttacherJoints.JOINTTYPE_CUTTERHARVESTER) and
            data.header:getAttacherVehicle() == vehicle and
            data.header.cpHeaderReturnOwner == nil and entityExists(data.trailerInputNode) and
            vehicle:getAttacherJoints()[data.rearJointIndex] ~= nil and
            vehicle:getImplementIndexByJointDescIndex(data.rearJointIndex) == nil
        if allowed then return true end
        return false, 'integrated header or rear hitch unavailable'
    end
    if not polygon then return false, 'field boundary missing' end
    local trailer, header = data.trailer, data.header
    if not entityExists(data.cutterInputNode) or not entityExists(data.trailerInputNode) or
            trailer:getOwnerFarmId() ~= data.ownerFarmId then return false, 'original trailer has changed' end
    if trailer:getAttacherVehicle() ~= nil or trailer:getRootVehicle() ~= trailer or
            trailer.cpHeaderReturnOwner ~= nil then return false, 'original trailer is attached or reserved' end
    if header:getAttacherVehicle() ~= vehicle then return false, 'original header is no longer attached' end
    local spec = trailer.spec_dynamicMountAttacher
    if trailer.getAllowDynamicMountObjects and not trailer:getAllowDynamicMountObjects() then
        return false, 'trailer is not ready to receive the header'
    end
    if not spec or next(spec.dynamicMountedObjects) ~= nil then return false, 'original trailer is occupied' end
    if next(spec.pendingDynamicMountObjects or {}) ~= nil then return false, 'objects pending on original trailer' end
    local joint = vehicle:getAttacherJoints()[data.rearJointIndex]
    if not joint or vehicle:getImplementIndexByJointDescIndex(data.rearJointIndex) ~= nil then
        return false, 'original rear hitch is not free'
    end
    local x, _, z = getWorldTranslation(trailer.rootNode)
    if not CpMathUtil.isPointInPolygon(polygon, x, z) and
            not CpMathUtil.isWithinDistanceToPolygon(polygon, x, z,
                AIDriveStrategyReturnHeader.maxDistanceFromField) then return false, 'original trailer outside field search area' end
    return true
end

function AIDriveStrategyReturnHeader:init(task, job, data)
    AIDriveStrategyCourse.init(self, task, job)
    self:initStates(self.myStates)
    self.state = self.states.PREPARING
    self.debugChannel = CpDebug.DBG_FIELDWORK
    self.data = data
end

function AIDriveStrategyReturnHeader:isGeneratedCourseNeeded() return false end

function AIDriveStrategyReturnHeader:initializeImplementControllers(vehicle)
    self:addImplementController(vehicle, MotorController, Motorized, {})
end

function AIDriveStrategyReturnHeader:setAllStaticParameters()
    AIDriveStrategyCourse.setAllStaticParameters(self)
    self.proximityController:registerIgnoreObjectCallback(self, self.ignoreTarget)
end

function AIDriveStrategyReturnHeader:startWithoutCourse()
    self.vehicle.spec_cpAIFieldWorker.headerReturnDebug = nil
    self.data.trailer.cpHeaderReturnOwner = self
    self.goalNode = CpUtil.createNode('cpHeaderReturnGoal', 0, 0, 0)
    self.trailerX, _, self.trailerZ = getWorldTranslation(self.data.trailer.rootNode)
    self.trailerHeading = heading(self.data.trailer.rootNode)
    self.stateStartedAt = g_time
    self:startCourse(Course.createStraightForwardCourse(self.vehicle, 3), 1)
    self.vehicle:prepareForAIDriving()
end

function AIDriveStrategyReturnHeader:delete()
    self.cancelled = true
    if self.data and self.data.trailer and self.data.trailer.cpHeaderReturnOwner == self then
        self.data.trailer.cpHeaderReturnOwner = nil
    end
    if self.goalNode then CpUtil.destroyNode(self.goalNode) end
    AIDriveStrategyCourse.delete(self)
end

function AIDriveStrategyReturnHeader:changeState(state)
    self.state = state
    self.stateStartedAt = g_time
    self:captureDebug()
    self:debug('Header return: %s', self:getStateAsString())
end

function AIDriveStrategyReturnHeader:fail(reason, message)
    if self.failed then return end
    self.failed = true
    self:captureDebug(reason)
    self:info('Header return stopped: %s. No replacement trailer will be selected.', reason)
    self.vehicle:stopCurrentAIJob(message or AIMessageErrorCutterNotSupported.new())
end

function AIDriveStrategyReturnHeader:ignoreTarget(object, vehicle)
    local s = self.state
    if s == self.states.PLACING_HEADER or
            s == self.states.DETACHING_HEADER or s == self.states.WAITING_FOR_MOUNT or
            s == self.states.CLEARING_HEADER or s == self.states.COUPLING_TRAILER then
        return vehicle == self.data.trailer or vehicle == self.data.header
    end
    return false
end

--- Keep the original trailer stationary throughout the manoeuvre. Moving it before
--- the return starts is allowed: all saved placement coordinates are trailer-local.
function AIDriveStrategyReturnHeader:targetsValid()
    if self.data.integrated then return self:canUseIntegratedHeader() end
    local d = self.data
    if not alive(d.trailer) or not alive(d.header) or not entityExists(d.cutterInputNode) or
            not entityExists(d.trailerInputNode) then return false end
    if d.trailer:getOwnerFarmId() ~= d.ownerFarmId then return false end
    local attached = d.trailer:getAttacherVehicle()
    if attached ~= nil and attached ~= self.vehicle then return false end
    if attached == self.vehicle then
        return self.state == self.states.WAITING_FOR_COUPLING and
            d.trailer.spec_dynamicMountAttacher.dynamicMountedObjects[d.header] ~= nil
    end
    local x, _, z = getWorldTranslation(d.trailer.rootNode)
    if MathUtil.vector2Length(x - self.trailerX, z - self.trailerZ) > 0.5 or
            math.abs(CpMathUtil.getDeltaAngle(heading(d.trailer.rootNode), self.trailerHeading)) > math.rad(5) then
        return false
    end
    local objects = d.trailer.spec_dynamicMountAttacher.dynamicMountedObjects
    for object in pairs(objects) do if object ~= d.header then return false end end
    for object in pairs(d.trailer.spec_dynamicMountAttacher.pendingDynamicMountObjects or {}) do
        if object ~= d.header then return false end
    end
    local headerParent = d.header:getAttacherVehicle()
    if headerParent ~= nil and headerParent ~= self.vehicle then return false end
    if self.state == self.states.PREPARING or self.state == self.states.DRIVING_TO_TRAILER or
            self.state == self.states.PLACING_HEADER then
        if headerParent ~= self.vehicle then return false end
    end
    if self.state == self.states.CLEARING_HEADER or self.state == self.states.DRIVING_TO_DRAWBAR or
            self.state == self.states.COUPLING_TRAILER or self.state == self.states.WAITING_FOR_COUPLING then
        if objects[d.header] == nil then return false end
    end
    return d.trailer.cpHeaderReturnOwner == self and d.trailer:getOwnerFarmId() == d.ownerFarmId
end

--- Position the AI direction node so the header's input joint reaches its saved slot.
function AIDriveStrategyReturnHeader:setPlacementGoal()
    local d, direction = self.data, self.vehicle:getAIDirectionNode()
    local x, y, z = localToWorld(d.trailer.rootNode, unpack(d.mountPosition))
    local rx, _, rz = localToLocal(d.cutterInputNode, direction, 0, 0, 0)
    local angle = heading(d.trailer.rootNode) + d.mountHeading - heading(d.header.rootNode, direction)
    setRotation(self.goalNode, 0, angle, 0)
    setTranslation(self.goalNode, x - math.cos(angle) * rx - math.sin(angle) * rz,
        y, z + math.sin(angle) * rx - math.cos(angle) * rz)
end

function AIDriveStrategyReturnHeader:startPathToGoal(nextState, offset)
    self.pathNextState, self.pathGoalOffset = nextState, offset
    self.debugSnapshot = nil
    self:changeState(self.states.WAITING_FOR_PATHFINDER)
    local context = PathfinderContext(self.vehicle):checkFieldTerrain(true):allowReverse(false):mustBeAccurate(true)
    context:offFieldPenalty(0):ignoreFruit(not self.settings.avoidFruit:getValue())
    if nextState == self.states.DRIVING_TO_TRAILER then
        -- Leave room to go around the wagon before committing to the final straight approach.
        -- Drawbar coupling and all other modes keep the normal precise-search range.
        local hybridRange = math.max(40, self.turningRadius * 4, (self.workWidth or 0) * 3)
        context:hybridRange(hybridRange)
        self:debug("Header return: precise planning range %.1f m (default %.1f m)",
            hybridRange, self.turningRadius * 4)
    end
    self.pathfinderController:findPathToNode(context, self.goalNode, 0, offset, 0)
end

function AIDriveStrategyReturnHeader:onPathfindingFinished(controller, success, course)
    if self.cancelled then return end
    if self.failed or not self:targetsValid() then self:fail('target changed during pathfinding');return end
    if not success or not course then
        self:fail('no collision-free approach found', AIMessageCpErrorNoPathFound.new())
        return
    end
    self:captureDebug(nil, course)
    self:changeState(self.pathNextState)
    self:startCourse(course, 1)
end

function AIDriveStrategyReturnHeader:startFinalApproach(reverse)
    local course = Course.createFromNodeToNode(self.vehicle, self.vehicle:getAIDirectionNode(),
        self.goalNode, 0, 0, 2, 0.5, reverse)
    self.ppc:setShortLookaheadDistance()
    self:startCourse(course, 1)
    self:changeState(reverse and self.states.COUPLING_TRAILER or self.states.PLACING_HEADER)
end

function AIDriveStrategyReturnHeader:isStopped()
    return self.vehicle:getLastSpeed() < 0.2
end

function AIDriveStrategyReturnHeader:getPlacementError()
    local x, y, z = localToWorld(self.data.trailer.rootNode, unpack(self.data.mountPosition))
    local hx, hy, hz = getWorldTranslation(self.data.cutterInputNode)
    local desiredAngle = heading(self.data.trailer.rootNode) + self.data.mountHeading
    return MathUtil.vector2Length(x - hx, z - hz), hy - y,
        math.abs(CpMathUtil.getDeltaAngle(heading(self.data.header.rootNode), desiredAngle))
end

function AIDriveStrategyReturnHeader:startPathToDrawbar()
    -- Header is confirmed mounted. Re-measure without it before the new path search.
    self.reverser = AIReverseDriver(self.vehicle, self.ppc)
    local d = self.data
    local joint = self.vehicle:getAttacherJoints()[d.rearJointIndex]
    if not joint then self:fail('rear hitch missing');return end
    local rx, _, rz = localToLocal(joint.jointTransform or joint.rootNode,
        self.vehicle:getAIDirectionNode(), 0, 0, 0)
    local x, y, z = getWorldTranslation(d.trailerInputNode)
    local angle = heading(d.trailer.rootNode)
    if d.integrated then
        -- The transport drawbar is usually at the end of the cutting bar, not
        -- along its working direction. Approach from the drawbar side.
        local hx, _, hz = getWorldTranslation(d.header.rootNode)
        angle = MathUtil.getYRotationFromDirection(x - hx, z - hz)
    end
    setRotation(self.goalNode, 0, angle, 0)
    setTranslation(self.goalNode, x - math.cos(angle) * rx - math.sin(angle) * rz,
        y, z + math.sin(angle) * rx - math.cos(angle) * rz)
    self:startPathToGoal(self.states.DRIVING_TO_DRAWBAR, math.max(6, self.turningRadius))
end

function AIDriveStrategyReturnHeader:update(dt)
    if self.failed or self.cancelled then return end
    AIDriveStrategyCourse.update(self, dt)
    self:updateImplementControllers(dt)
    if self.state ~= self.states.PREPARING and self.state ~= self.states.WAITING_FOR_PATHFINDER and
            CpDebug:isChannelActive(CpDebug.DBG_FIELDWORK, self.vehicle) then self.course:draw() end
end

function AIDriveStrategyReturnHeader:getDriveData(dt)
    self:setMaxSpeed(self.vehicle:getSpeedLimit(true))
    local requestedSpeed = 0
    if self.failed or self.cancelled then return 0, 0, true, 0, 100 end
    if not self:targetsValid() then
        self:fail('original trailer/header moved, disappeared, became occupied or was attached elsewhere')
        return 0, 0, true, 0, 100
    end
    if self.frozen or self:isBeingHeld() then
        self.stateStartedAt = self.stateStartedAt + (dt or 0)
        local x, _, z = self.ppc:getGoalPointPosition()
        self:setMaxSpeed(0)
        return x, z, not self.ppc:isReversing(), 0, 100
    end
    self:updateLowFrequencyImplementControllers()
    local s, d, elapsed = self.state, self.data, g_time - self.stateStartedAt
    if s == self.states.PREPARING then
        if self:isStopped() and not self.vehicle:getIsAIPreparingToDrive() then
            if d.integrated then
                local implement=self.vehicle:getImplementByObject(d.header)
                if not implement or not self.vehicle.setJointMoveDown then
                    self:fail('integrated header lowering joint unavailable')
                else
                    d.frontJointIndex=implement.jointDescIndex
                    self.vehicle:setJointMoveDown(d.frontJointIndex,true)
                    self:changeState(self.states.LOWERING_INTEGRATED)
                end
            else
                self:setPlacementGoal()
                self:startPathToGoal(self.states.DRIVING_TO_TRAILER, -math.max(6, self.turningRadius))
            end
        elseif elapsed > 30000 then self:fail('timeout preparing for transport') end
    elseif s == self.states.LOWERING_INTEGRATED then
        local joint=self.vehicle:getAttacherJoints()[d.frontJointIndex]
        if self:isStopped() and joint and joint.moveDown and not joint.isMoving then
            self.nextFoldRetry=nil
            self:changeState(self.states.DEPLOYING_INTEGRATED)
        elseif elapsed>30000 then self:fail('integrated header lowering timed out')end
    elseif s == self.states.DEPLOYING_INTEGRATED then
        if self:isStopped() then
            if self:isIntegratedTransportDeployed() then
                if d.header:isDetachAllowed() then
                    d.header:startDetachProcess()
                    self:changeState(self.states.DETACHING_HEADER)
                end
            else self:requestIntegratedTransport()end
        end
        if elapsed>30000 then self:fail('integrated header transport deployment before detaching timed out')end
    elseif s == self.states.DRIVING_TO_TRAILER then
        requestedSpeed = self:getTrailerTravelSpeed()
    elseif s == self.states.DRIVING_TO_DRAWBAR then
        requestedSpeed = math.min(10, self.settings.fieldSpeed:getValue())
    elseif s == self.states.PLACING_HEADER then
        local _, _, distance = localToLocal(self.vehicle:getAIDirectionNode(), self.goalNode, 0, 0, 0)
        local error, height, angle = self:getPlacementError()
        self:debugSparse('Header placement: distance %.2f m, height difference %.2f m, angle %.1f deg',
            error, height, math.deg(angle))
        if error <= self.placementDistanceTolerance and angle <= self.placementAngleTolerance then
            -- Release the raised header above its original slot. Gravity and the
            -- native mount trigger handle the drop and final alignment.
            if self:isStopped() and d.header:isDetachAllowed() then
                d.header:startDetachProcess()
                self:changeState(self.states.DETACHING_HEADER)
            end
        elseif distance > 0.5 then self:fail('placement target passed without alignment')
        else requestedSpeed = math.min(3, math.max(0.5, -distance * 1.5)) end
        if elapsed > 45000 then self:fail('timeout aligning header above trailer') end
    elseif s == self.states.DETACHING_HEADER then
        if not d.header.spec_attachable.detachingInProgress and d.header:getAttacherVehicle() == nil then
            self:changeState(d.integrated and self.states.CONVERTING_HEADER or self.states.WAITING_FOR_MOUNT)
        elseif elapsed > 15000 then self:fail('timeout detaching header') end
    elseif s == self.states.CONVERTING_HEADER then
        if elapsed > 30000 then self:fail('integrated header transport conversion timed out')
        else self:convertIntegratedHeader() end
    elseif s == self.states.WAITING_FOR_MOUNT then
        -- Do not fake a mount or drive away merely because detach finished.
        if d.trailer.spec_dynamicMountAttacher.dynamicMountedObjects[d.header] ~= nil then
            self.reverser = AIReverseDriver(self.vehicle, self.ppc)
            self:changeState(self.states.CLEARING_HEADER)
            self:startCourse(Course.createStraightReverseCourse(self.vehicle, math.max(6, AIUtil.getLength(self.vehicle)), 0), 1)
        elseif elapsed > 30000 then self:fail('GIANTS did not confirm the header mounted on its original trailer') end
    elseif s == self.states.CLEARING_HEADER then
        requestedSpeed = math.min(4, self.settings.reverseSpeed:getValue())
    elseif s == self.states.COUPLING_TRAILER then
        AttacherJoints.updateVehiclesInAttachRange(self.vehicle, AttacherJoints.MAX_ATTACH_DISTANCE_SQ,
            AttacherJoints.MAX_ATTACH_ANGLE, true)
        local info = self.vehicle.spec_attacherJoints.attachableInfo
        if info and info.attachable == d.trailer and info.attacherVehicle == self.vehicle and
                info.attacherVehicleJointDescIndex == d.rearJointIndex then
            if self:isStopped() and d.trailer:isAttachAllowed(self.vehicle:getActiveFarm(), self.vehicle) then
                self.vehicle:attachImplementFromInfo(info)
                self:changeState(self.states.WAITING_FOR_COUPLING)
            end
        else requestedSpeed = math.min(2, self.settings.reverseSpeed:getValue()) end
        if elapsed > 30000 then self:fail('original trailer could not be coupled') end
    elseif s == self.states.WAITING_FOR_COUPLING then
        local implement = self.vehicle:getImplementByObject(d.trailer)
        if implement and implement.jointDescIndex == d.rearJointIndex and not implement.attachingIsInProgress then
            self:changeState(self.states.FINISHED)
            self:info('Header return finished: original header secured and original trailer coupled.')
            self.vehicle:stopCurrentAIJob(AIMessageSuccessFinishedJob.new())
            return 0,0,true,0,100
        elseif elapsed > 15000 then self:fail('timeout coupling trailer') end
    end
    if self.failed then return 0,0,true,0,100 end
    self:setMaxSpeed(requestedSpeed)
    self:debugSparse('Header return: %s, phase running for %.1f s', self:getStateAsString(), elapsed / 1000)
    local forward = not self.ppc:isReversing()
    local gx, gz
    if forward then gx, _, gz = self.ppc:getGoalPointPosition()
    else
        local speed
        gx, gz, speed = self:getReverseDriveData()
        if speed then self:setMaxSpeed(speed) end
    end
    self:checkProximitySensors(forward)
    return gx, gz, forward, self.maxSpeed, 100
end

function AIDriveStrategyReturnHeader:onWaypointPassed(ix, course)
    if self.failed or self.cancelled or not course:isLastWaypointIx(ix) then return end
    if self.state == self.states.DRIVING_TO_TRAILER then self:startFinalApproach(false)
    elseif self.state == self.states.DRIVING_TO_DRAWBAR then self:startFinalApproach(true)
    elseif self.state == self.states.CLEARING_HEADER then self:startPathToDrawbar()
    elseif self.state == self.states.PLACING_HEADER or self.state == self.states.COUPLING_TRAILER then
        self:fail('final approach ended before placement/coupling was confirmed')
    end
end


local function matchesFilename(filename, suffix)
    if type(filename) ~= 'string' or type(suffix) ~= 'string' or suffix == '' then return false end
    filename = filename:gsub('\\', '/'):lower()
    suffix = suffix:gsub('\\', '/'):gsub('%$data', 'data'):lower()
    return filename:sub(-#suffix) == suffix
end

local function getAttachedHeader(vehicle)
    for _, implement in ipairs(vehicle:getAttachedImplements()) do
        local h = implement.object
        if h.spec_cutter and h.getInputAttacherJoints then
            for _, joint in ipairs(h:getInputAttacherJoints()) do
                if joint.jointType == AttacherJoints.JOINTTYPE_CUTTER or joint.jointType == AttacherJoints.JOINTTYPE_CUTTERHARVESTER then
                    return h, joint.node
                end
            end
        end
    end
end

local function freeRearJoint(vehicle, input)
    for i, joint in ipairs(vehicle:getAttacherJoints()) do
        local node = joint.jointTransform or joint.rootNode
        if node and entityExists(node) and joint.jointType == input.jointType and
                vehicle:getImplementIndexByJointDescIndex(i) == nil then
            local _, _, z = localToLocal(node, vehicle:getAIDirectionNode(), 0, 0, 0)
            if z < 0 then return i end
        end
    end
end

--- Resolve a declared native slot, not a guessed trailer centre. Unknown mod
--- combinations can still use their measured, original pickup association.
local function nativeSlot(trailer, header)
    for _, slot in ipairs(trailer.spec_dynamicMountAttacher.lockPositions or {}) do
        local active = not slot.state
        if trailer.getIsDynamicLockPositionActive then active = trailer:getIsDynamicLockPositionActive(slot) end
        if active and matchesFilename(header.configFileName, slot.xmlFilename) and entityExists(slot.jointNode) then
            local compatible = true
            for name, value in pairs(slot.configurations or {}) do
                if header.configurations and header.configurations[name] ~= value then compatible = false end
            end
            if compatible then return slot.jointNode, {0, 0, 0}, {0, 0, 0} end
        end
    end
    if header.getMountableLockPositions then
        for _, slot in ipairs(header:getMountableLockPositions() or {}) do
            if matchesFilename(trailer.configFileName, slot.xmlFilename) then
                local node = I3DUtil.indexToObject(trailer.components, slot.jointNode, trailer.i3dMappings)
                if node and entityExists(node) then
                    return node, slot.transOffset or {0, 0, 0}, slot.rotOffset or {0, 0, 0}
                end
            end
        end
    end
end

function AIDriveStrategyReturnHeader.findData(vehicle, polygon)
    if not vehicle.isServer then return nil, 'server only' end
    local header, cutterNode = getAttachedHeader(vehicle)
    if not header then return nil, 'no attached cutter found' end
    -- Measured original association is preferred and never replaced merely
    -- because its trailer is occupied or out of range.
    local original = vehicle.spec_cpAIFieldWorker.headerTransport
    local cutter, tow = AIUtil.getHeaderTransportJoints(header)
    if cutter then
        local rear = freeRearJoint(vehicle, tow)
        if not rear then return nil, 'no free compatible rear hitch for integrated header trailer' end
        return {integrated = true, header = header, trailer = header, cutterInputNode = cutter.node,
            trailerInputNode = tow.node, rearJointIndex = rear, ownerFarmId = header:getOwnerFarmId()}
    end
    if original and original.header == header then return original end
    if not polygon then return nil, 'field boundary missing' end
    local best, bestDistance = nil, math.huge
    local vx, _, vz = getWorldTranslation(vehicle.rootNode)
    local hx, hy, hz = localToLocal(cutterNode, header.rootNode, 0, 0, 0)
    for _, trailer in pairs(g_currentMission.vehicleSystem.vehicles) do
        if alive(trailer) and trailer ~= vehicle and trailer.spec_dynamicMountAttacher and
                trailer.getInputAttacherJoints and
                g_currentMission.accessHandler:canFarmAccess(vehicle:getActiveFarm(), trailer) then
            local slot, trans, rot = nativeSlot(trailer, header)
            if slot then
                for _, input in ipairs(trailer:getInputAttacherJoints()) do
                    local rear = freeRearJoint(vehicle, input)
                    if rear then
                        local root = createTransformGroup('cpHeaderSlot')
                        link(slot, root)
                        setTranslation(root, unpack(trans));setRotation(root, unpack(rot))
                        local x, y, z = localToLocal(root, trailer.rootNode, hx, hy, hz)
                        local data = {trailer = trailer, header = header, cutterInputNode = cutterNode,
                            trailerInputNode = input.node, rearJointIndex = rear, ownerFarmId = trailer:getOwnerFarmId(),
                            mountPosition = {x, y, z}, mountHeading = heading(root, trailer.rootNode), selectedBySearch = true}
                        delete(root)
                        local allowed = AIDriveStrategyReturnHeader.canStart(vehicle, data, polygon)
                        if allowed then
                            local tx, _, tz = getWorldTranslation(trailer.rootNode)
                            local distance = (tx - vx)^2 + (tz - vz)^2
                            if distance < bestDistance then best, bestDistance = data, distance end
                        end
                        break
                    end
                end
            end
        end
    end
    if best then
        vehicle.spec_cpAIFieldWorker.headerTransport = best
        CpUtil.debugVehicle(CpDebug.DBG_FIELDWORK, vehicle, 'Header return: selected compatible trailer %s from native mount slot', CpUtil.getName(best.trailer))
        return best
    end
    return nil, 'no free compatible header trailer within field search area'
end

function AIDriveStrategyReturnHeader:canUseIntegratedHeader()
    local d = self.data
    if not alive(d.header) or not d.header.spec_foldable or not entityExists(d.trailerInputNode) or
            d.header:getOwnerFarmId() ~= d.ownerFarmId then return false end
    if d.header.cpHeaderReturnOwner ~= self then return false end
    local parent = d.header:getAttacherVehicle()
    if parent ~= nil then
        if parent ~= self.vehicle then return false end
        return self.state == self.states.PREPARING or self.state == self.states.LOWERING_INTEGRATED or
            self.state == self.states.DEPLOYING_INTEGRATED or self.state == self.states.DETACHING_HEADER or
            self.state == self.states.WAITING_FOR_COUPLING
    end
    if d.parked then
        local x, _, z = getWorldTranslation(d.header.rootNode)
        if MathUtil.vector2Length(x - self.trailerX, z - self.trailerZ) > 0.5 or
                math.abs(CpMathUtil.getDeltaAngle(heading(d.header.rootNode), self.trailerHeading)) > math.rad(5) then return false end
    end
    return self.state ~= self.states.PREPARING
end

--- Complete/confirm the native transport state after detaching. The attached
--- deployment phase already lowered and unfolded it while stationary.
function AIDriveStrategyReturnHeader:convertIntegratedHeader()
    local header = self.data.header
    if self:isIntegratedTransportDeployed() then
        self.trailerX, _, self.trailerZ = getWorldTranslation(header.rootNode)
        self.trailerHeading = heading(header.rootNode)
        self.data.parked = true
        self.reverser = AIReverseDriver(self.vehicle, self.ppc)
        self:changeState(self.states.CLEARING_HEADER)
        self:startCourse(Course.createStraightReverseCourse(self.vehicle, math.max(6, AIUtil.getLength(self.vehicle)), 0), 1)
    else self:requestIntegratedTransport()end
end


--- Numeric snapshots survive the driver's deletion after a failed search. Do not
--- retain nodes, courses or the strategy itself in the vehicle's debug cache.
function AIDriveStrategyReturnHeader:captureDebug(reason, course)
    if not self.goalNode or self.pathGoalOffset == nil then return end
    local function point(node, offset)
        local x, y, z = localToWorld(node, 0, 0, offset or 0)
        return {x = x, y = y, z = z}
    end
    local debug = self.debugSnapshot
    if not debug then
        debug = {start = point(self.vehicle:getAIDirectionNode()),
            approach = point(self.goalNode, self.pathGoalOffset), goal = point(self.goalNode),
            trailer = CpUtil.getName(self.data.trailer), reverse = self.pathGoalOffset > 0}
        if self.data.mountPosition then
            local x, y, z = localToWorld(self.data.trailer.rootNode, unpack(self.data.mountPosition))
            debug.slot = {x = x, y = y, z = z}
            local angle = heading(self.data.trailer.rootNode) + self.data.mountHeading
            local hx, _, hz = localToLocal(self.data.cutterInputNode, self.data.header.rootNode, 0, 0, 0)
            local cx = x - math.cos(angle) * hx - math.sin(angle) * hz
            local cz = z + math.sin(angle) * hx - math.cos(angle) * hz
            local half = (self.workWidth or 0) / 2
            debug.headerLeft = {x = cx - math.cos(angle)*half, y = y, z = cz + math.sin(angle)*half}
            debug.headerRight = {x = cx + math.cos(angle)*half, y = y, z = cz - math.sin(angle)*half}
        end
        self.debugSnapshot = debug
    end
    debug.phase = self:getStateAsString()
    if reason then debug.reason = reason end
    if course and CpDebug:isChannelActive(CpDebug.DBG_PATHFINDER, self.vehicle) then
        debug.path = {}
        local n = course:getNumberOfWaypoints()
        local step = math.max(1, math.ceil(n / 160))
        for i = 1, n, step do
            local x, y, z = course:getWaypointPosition(i)
            table.insert(debug.path, {x = x, y = y, z = z})
        end
        local x, y, z = course:getWaypointPosition(n)
        table.insert(debug.path, {x = x, y = y, z = z})
    end
    self.vehicle.spec_cpAIFieldWorker.headerReturnDebug = debug
end

function AIDriveStrategyReturnHeader:getTrailerTravelSpeed()
    local field=self.settings.fieldSpeed:getValue()
    if self.ppc:isReversing() then return math.min(10,field)end
    local ix=self.ppc:getRelevantWaypointIx()
    local distance=self.course:getDistanceToLastWaypoint(ix)
    -- Last 20m of the path remain at most 10km/h. Begin reducing speed before
    -- that point; the final straight placement/coupling phases keep their caps.
    return math.min(field,10+math.max(0,distance-20)*.4)
end

function AIDriveStrategyReturnHeader:isIntegratedTransportDeployed()
    local spec=self.data.header.spec_foldable
    local direction=-(spec.turnOnFoldDirection or 1)
    local target=direction>0 and 1 or 0
    return spec.foldAnimTime~=nil and math.abs(spec.foldAnimTime-target)<.01 and
        g_time-self.stateStartedAt>1000
end

function AIDriveStrategyReturnHeader:requestIntegratedTransport()
    if not self.vehicle.isServer or (self.nextFoldRetry and g_time<self.nextFoldRetry)then return end
    self.nextFoldRetry=g_time+500
    local header=self.data.header
    local direction=-(header.spec_foldable.turnOnFoldDirection or 1)
    -- Respect native attachment/lowering restrictions, including modded ones.
    -- Never force animation state or suppress the normal multiplayer event.
    local allowed,reason=header:getIsFoldAllowed(direction,false)
    if allowed then header:setFoldDirection(direction)
    else self:debugSparse('Integrated header transport deployment blocked: %s',tostring(reason))end
end
