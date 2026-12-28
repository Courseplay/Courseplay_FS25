-- This file is part of Courseplay (https://github.com/Courseplay/Courseplay_FS25).
-- Copyright (C) 2026 Courseplay Dev Team. Distributed under GPL-3.0-or-later.
--- Return a harvested header to the external trailer used at the start of this job.
--- The combine keeps its existing fieldwork task; only server-side driving is delegated.
AIDriveStrategyReturnHeader = CpObject(AIDriveStrategyCourse)
AIDriveStrategyReturnHeader.myStates = {
    PREPARING = {}, DRIVING_TO_TRAILER = {}, PLACING_HEADER = {}, LOWERING_HEADER = {},
    DETACHING_HEADER = {}, WAITING_FOR_MOUNT = {}, CLEARING_HEADER = {},
    DRIVING_TO_DRAWBAR = {}, COUPLING_TRAILER = {}, WAITING_FOR_COUPLING = {}, FINISHED = {}
}
AIDriveStrategyReturnHeader.maxDistanceFromField = 20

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
    if not vehicle.isServer or not data or not polygon or not alive(data.trailer) or not alive(data.header) then
        return false, 'original trailer/header or field boundary missing'
    end
    local trailer, header = data.trailer, data.header
    if not entityExists(data.cutterInputNode) or not entityExists(data.trailerInputNode) or
            trailer:getOwnerFarmId() ~= data.ownerFarmId then return false, 'original trailer has changed' end
    if trailer:getAttacherVehicle() ~= nil or trailer:getRootVehicle() ~= trailer or
            trailer.cpHeaderReturnOwner ~= nil then return false, 'original trailer is attached or reserved' end
    if header:getAttacherVehicle() ~= vehicle then return false, 'original header is no longer attached' end
    local spec = trailer.spec_dynamicMountAttacher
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
    self:debug('Header return: %s', self:getStateAsString())
end

function AIDriveStrategyReturnHeader:fail(reason)
    if self.failed then return end
    self.failed = true
    self:info('Header return stopped: %s. No replacement trailer will be selected.', reason)
    self.vehicle:stopCurrentAIJob(AIMessageErrorCutterNotSupported.new())
end

function AIDriveStrategyReturnHeader:ignoreTarget(object, vehicle)
    local s = self.state
    if s == self.states.PLACING_HEADER or s == self.states.LOWERING_HEADER or
            s == self.states.DETACHING_HEADER or s == self.states.WAITING_FOR_MOUNT or
            s == self.states.CLEARING_HEADER or s == self.states.COUPLING_TRAILER then
        return vehicle == self.data.trailer or vehicle == self.data.header
    end
    return false
end

--- Keep the original trailer stationary throughout the manoeuvre. Moving it before
--- the return starts is allowed: all saved placement coordinates are trailer-local.
function AIDriveStrategyReturnHeader:targetsValid()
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
            self.state == self.states.PLACING_HEADER or self.state == self.states.LOWERING_HEADER then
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
    self:changeState(self.states.WAITING_FOR_PATHFINDER)
    local context = PathfinderContext(self.vehicle):allowReverse(false):mustBeAccurate(true)
    context:offFieldPenalty(0):ignoreFruit(not self.settings.avoidFruit:getValue())
    self.pathfinderController:findPathToNode(context, self.goalNode, 0, offset, 0)
end

function AIDriveStrategyReturnHeader:onPathfindingFinished(controller, success, course)
    if self.cancelled then return end
    if self.failed or not self:targetsValid() then self:fail('target changed during pathfinding');return end
    if not success or not course then self:fail('no collision-free approach found');return end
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
    setRotation(self.goalNode, 0, angle, 0)
    setTranslation(self.goalNode, x - math.cos(angle) * rx - math.sin(angle) * rz,
        y, z + math.sin(angle) * rx - math.cos(angle) * rz)
    self:startPathToGoal(self.states.DRIVING_TO_DRAWBAR, math.max(6, self.turningRadius))
end

function AIDriveStrategyReturnHeader:update(dt)
    if self.failed or self.cancelled then return end
    AIDriveStrategyCourse.update(self, dt)
    self:updateImplementControllers(dt)
    if CpDebug:isChannelActive(CpDebug.DBG_FIELDWORK, self.vehicle) then self.course:draw() end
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
            self:setPlacementGoal()
            self:startPathToGoal(self.states.DRIVING_TO_TRAILER, -math.max(6, self.turningRadius))
        elseif elapsed > 30000 then self:fail('timeout preparing for transport') end
    elseif s == self.states.DRIVING_TO_TRAILER or s == self.states.DRIVING_TO_DRAWBAR then
        requestedSpeed = math.min(10, self.settings.fieldSpeed:getValue())
    elseif s == self.states.PLACING_HEADER then
        local _, _, distance = localToLocal(self.vehicle:getAIDirectionNode(), self.goalNode, 0, 0, 0)
        local error, height, angle = self:getPlacementError()
        self:debugSparse('Header placement: distance %.2f m, height difference %.2f m, angle %.1f deg',
            error, height, math.deg(angle))
        if error < 0.35 and angle < math.rad(5) then
            if self:isStopped() then self:changeState(self.states.LOWERING_HEADER) end
        elseif distance > 0.5 then self:fail('placement target passed without alignment')
        else requestedSpeed = math.min(3, math.max(0.5, -distance * 1.5)) end
        if elapsed > 45000 then self:fail('timeout aligning header above trailer') end
    elseif s == self.states.LOWERING_HEADER then
        local implement = self.vehicle:getImplementByObject(d.header)
        if not implement then self:fail('header detached before placement');return 0,0,true,0,100 end
        self.vehicle:setJointMoveDown(implement.jointDescIndex, true)
        local error, height, angle = self:getPlacementError()
        self:debugSparse('Header lowering: distance %.2f m, height difference %.2f m, angle %.1f deg',
            error, height, math.deg(angle))
        if elapsed > 2000 and self:isStopped() and error < 0.65 and math.abs(height) < 0.6 and angle < math.rad(6) then
            local allowed = d.header:isDetachAllowed()
            if allowed then
                d.header:startDetachProcess()
                self:changeState(self.states.DETACHING_HEADER)
            end
        end
        if elapsed > 15000 then self:fail('header could not be lowered safely into its original slot') end
    elseif s == self.states.DETACHING_HEADER then
        if not d.header.spec_attachable.detachingInProgress and d.header:getAttacherVehicle() == nil then
            self:changeState(self.states.WAITING_FOR_MOUNT)
        elseif elapsed > 15000 then self:fail('timeout detaching header') end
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
