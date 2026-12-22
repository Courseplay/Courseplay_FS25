--[[
This file is part of Courseplay (https://github.com/Courseplay/Courseplay_FS25)
Copyright (C) 2026 Courseplay Dev Team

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

--- Rock picker job: scan the field for stones, drive lanes over the stone patches with the picker and dump the
--- stones on a dump line well inside the field edge when the hopper is full.
---
--- The geometry, the plan, the hopper rules, the book keeping, the dump sites, the discharge monitor and the
--- retry budget are pure modules in scripts/ai/rockPicker (unit tested). This strategy connects them to the
--- engine: it reads the rig and the stone map, sweeps the plan with the pathfinder's collision detector, drives
--- the courses and switches the picker.
---
--- Frames: the pure modules use (x, y) with y = -world z (the State3D frame).
---@class AIDriveStrategyRockPicker : AIDriveStrategyCourse
AIDriveStrategyRockPicker = CpObject(AIDriveStrategyCourse)

local G = RockPickerGeometry
local C = RockPickerConstants

AIDriveStrategyRockPicker.myStates = {
    WAITING_FOR_READY = {},
    MEASURING = {},
    SCANNING = {},
    PLANNING = {},
    SELECTING_LANE = {},
    WAITING_FOR_LOCKED_LANES = {},
    WAITING_FOR_PATHFINDER = {},
    DRIVING_TO_LANE = {},
    LOWERING_AT_LANE = {},
    PICKING = {},
    RESCANNING = {},
    SELECTING_DUMP = {},
    WAITING_FOR_DUMP_SITE = {},
    DRIVING_TO_DUMP = {},
    DUMPING = {},
    MOVING_FORWARD = {},
    REVERSING_OUT = {},
    FOLDING = {},
    DRIVING_TO_FINISH = {},
    FINISHED = {},
}

AIDriveStrategyRockPicker.minStartDistanceToField = 20

function AIDriveStrategyRockPicker:init(task, job)
    AIDriveStrategyCourse.init(self, task, job)
    AIDriveStrategyCourse.initStates(self, AIDriveStrategyRockPicker.myStates)
    self.state = self.states.WAITING_FOR_FIELD_BOUNDARY_DETECTION
    self.debugChannel = CpDebug.DBG_FIELDWORK
    self.lanes = {}
    self.skipLanes = {}
    --- lanes whose prepared search failed: skipped for the choice at the end of the current pass (F10)
    self.retryLanes = {}
    --- cell set of a lane -> failed tries (countFailedTry)
    self.laneTries = {}
    --- cell set key -> {[direction key] = true}: the ends from which a search to the lane failed
    self.failedEnds = {}
    --- cell set key -> g_time of the first block by another working rig (waitForOtherRig)
    self.rigBlockedSince = {}
    --- lane id -> true: skipped this round because another rig was in the way
    self.rigBlockedLanes = {}
    self.failedSearchesInRow = 0
    self.recovery = RockPickerRecovery()
    self.dumpRecovery = RockPickerRecovery()
    self.monitor = RockPickerDischargeMonitor()
    self.ledger = RockPickerLedger()
    self.waitMs = 0
    self.numDumps = 0
    self.numPasses = 0
    -- dump trips started (a prepared approach is discarded when one came in between)
    self.numDumpTrips = 0
    --- per job numbers for the log (F9, F10): how the lanes were reached and what the searches cost
    self.stats = { lanesPlanned = 0, pathfinderCalls = 0, pathfinderFailures = 0, directDrives = 0,
                   preparedHits = 0, preparedDiscards = 0, searchMsMax = 0, searchMsTotal = 0, distance = 0,
                   exactCosts = 0 }
end

function AIDriveStrategyRockPicker:delete()
    self:releaseAll()
    if self.sweepNode then
        CpUtil.destroyNode(self.sweepNode)
        self.sweepNode = nil
    end
    if self.invertedStartPositionMarkerNode then
        CpUtil.destroyNode(self.invertedStartPositionMarkerNode)
        self.invertedStartPositionMarkerNode = nil
    end
    AIDriveStrategyCourse.delete(self)
end

--- Releases the cell locks and the dump site (finish, failure, cancel, delete: E5, E11).
function AIDriveStrategyRockPicker:releaseAll()
    if self.lockTable then
        self.lockTable:release(self)
    end
end

function AIDriveStrategyRockPicker:onFinished(hasFinished)
    -- a stop in the middle of a dump must not leave the tip open (the controller does it again on delete)
    if self.pickerController then
        self.pickerController:stopDischarge()
    end
    self:releaseAll()
    self:reportAreas()
    AIDriveStrategyCourse.onFinished(self, hasFinished)
end

function AIDriveStrategyRockPicker:getGeneratedCourse(jobParameters)
    return nil
end

function AIDriveStrategyRockPicker:startWithoutCourse(jobParameters)
    -- a valid course for the PPC until the first lane
    self.course = Course.createStraightForwardCourse(self.vehicle, 25)
    self:startCourse(self.course, 1)
    self:info('Starting rock picker')
    for _, implement in pairs(self.vehicle:getAttachedImplements()) do
        self:info(' - %s', CpUtil.getName(implement.object))
    end
end

------------------------------------------------------------------------------------------------------------------------
--- Implements and static parameters
------------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyRockPicker:initializeImplementControllers(vehicle)
    -- the job's own picker controller, never the StonePickerController (F13)
    self.picker, self.pickerController = self:addImplementController(vehicle, RockPickerController, StonePicker, {})
    self:addImplementController(vehicle, MotorController, Motorized, {}, nil)
    self:addImplementController(vehicle, WearableController, Wearable, {}, nil)
end

function AIDriveStrategyRockPicker:setAllStaticParameters()
    AIDriveStrategyCourse.setAllStaticParameters(self)
    -- the tool offset setting is not touched: the lanes are computed from the measured work area (A4)
    self.turningRadius = AIUtil.getTurningRadius(self.vehicle)
    self.farmId = self.vehicle:getActiveFarm()
    self.session = RockPickerSession.get(g_currentMission)
    self.lockTable = self.session.lockTable
    self.proximityController:registerBlockingVehicleListener(self, AIDriveStrategyRockPicker.onBlockingVehicle)
    self.proximityController:registerBlockingObjectListener(self, AIDriveStrategyRockPicker.onBlockingObject)
end

------------------------------------------------------------------------------------------------------------------------
--- Frames
------------------------------------------------------------------------------------------------------------------------
local function toPure(x, z)
    return { x = x, y = -z }
end

local function toWorld(p)
    return p.x, -p.y
end

local function polygonToPure(polygon)
    local points = {}
    for _, v in ipairs(polygon or {}) do
        table.insert(points, toPure(v.x, v.z))
    end
    return points
end

function AIDriveStrategyRockPicker:getPose()
    local node = self.vehicle:getAIDirectionNode()
    local x, _, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    return toPure(x, z), G.normalize({ x = dx, y = -dz })
end

local function toState3D(p, u)
    -- the rig arrives straight: picker heading = tractor heading (the pathfinder checks the goal with it)
    local t = G.toAngle(u)
    return State3D(p.x, p.y, t, 0, nil, nil, nil, t)
end

------------------------------------------------------------------------------------------------------------------------
--- Start checks
------------------------------------------------------------------------------------------------------------------------
--- Stones on the map and enabled in this savegame (A2).
function AIDriveStrategyRockPicker.getStonesError()
    local stoneSystem = g_currentMission.stoneSystem
    if stoneSystem == nil or not stoneSystem:getMapHasStones() or
            not g_currentMission.missionInfo.stonesEnabled then
        return 'CP_error_rockPicker_noStonesOnMap'
    end
end

function AIDriveStrategyRockPicker:isPositionOk()
    local polygon = self.vehicle:cpGetFieldPolygon()
    local x, _, z = getWorldTranslation(self.vehicle.rootNode)
    if not CpMathUtil.isPointInPolygon(polygon, x, z) and
            not CpMathUtil.isWithinDistanceToPolygon(polygon, x, z, AIDriveStrategyRockPicker.minStartDistanceToField) then
        self:info('Vehicle not on field or too far away from field')
        self.vehicle:stopCurrentAIJob(AIMessageErrorTooFarFromField.new())
        return false
    end
    -- the optional finish position: the start position marker set in the AI menu, turned around
    x, z = self.jobParameters.startPosition:getPosition()
    local angle = self.jobParameters.startPosition:getAngle()
    if x ~= nil and z ~= nil and angle ~= nil and (CpMathUtil.isPointInPolygon(polygon, x, z) or
            CpMathUtil.isWithinDistanceToPolygon(polygon, x, z, 2 * AIDriveStrategyRockPicker.minStartDistanceToField)) then
        self.invertedStartPositionMarkerNode = CpUtil.createNode("Rock picker finish position", x, z, angle + math.pi)
    end
    return true
end

--- Starts the field boundary detection at the job's field position (else the vehicle position).
---@return boolean true when a detection runs now
function AIDriveStrategyRockPicker:startFieldBoundaryDetection()
    if not self.vehicle.cpDetectFieldBoundary then
        return false
    end
    local x, z
    local fieldPosition = self.jobParameters and self.jobParameters.fieldPosition
    if fieldPosition then
        x, z = fieldPosition:getPosition()
    end
    if x == nil or z == nil then
        x, _, z = getWorldTranslation(self.vehicle.rootNode)
    end
    self:info('No field boundary, starting the field boundary detection at %.1f/%.1f', x, z)
    self.vehicle:cpDetectFieldBoundary(x, z, self, AIDriveStrategyRockPicker.onFieldBoundaryDetectionFinished)
    return self.vehicle.cpIsFieldBoundaryDetectionRunning and self.vehicle:cpIsFieldBoundaryDetectionRunning() or false
end

function AIDriveStrategyRockPicker:onFieldBoundaryDetectionFinished(vehicle, fieldPolygon)
    self:debug('Field boundary detection finished, %s', fieldPolygon and 'boundary found' or 'no boundary')
end

function AIDriveStrategyRockPicker:setUpField()
    local boundary = polygonToPure(self.vehicle:cpGetFieldPolygon())
    local islands = {}
    for _, island in ipairs(self.vehicle:cpGetIslandPolygons() or {}) do
        local points = polygonToPure(island)
        if #points >= 3 then
            table.insert(islands, G.preparePolygon(points))
        end
    end
    self.field = { boundary = G.preparePolygon(boundary), islands = islands }
    if C.ALLOW_OUTSIDE_FIELD then
        -- the rig may turn and approach on clear ground next to the field, never pick there
        self.field.outside = { margin = C.OUTSIDE_FIELD_MARGIN, isGroundOk = function(p)
            return self:isOutsideGroundOk(p)
        end, isObjectFree = function(p)
            return self:isOutsideObjectFree(p)
        end }
    end
    -- the field id when the engine knows the field, else the first boundary vertex (shared by every picker
    -- on this field, as they detect the same boundary)
    local fx, fz = self.vehicle:cpGetFieldPosition()
    if fx == nil or fz == nil then
        fx, _, fz = getWorldTranslation(self.vehicle.rootNode)
    end
    local fieldId = CpFieldUtil.getFieldIdAtWorldPosition(fx, fz)
    self.fieldId = fieldId
    local x, z = toWorld(boundary[1])
    self.fieldKey = (fieldId and fieldId > 0) and ('field' .. fieldId) or
            string.format('%d:%d', math.floor(x + 0.5), math.floor(z + 0.5))
end

------------------------------------------------------------------------------------------------------------------------
--- Main loop
------------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyRockPicker:getDriveData(dt, vX, vY, vZ)
    if not self:updateAIWorkStart() then
        return self:getAIWorkStartDriveData()
    end
    self:updateLowFrequencyImplementControllers()
    self:updateLowFrequencyPathfinder()
    dt = dt or 0
    self:updateDistanceDriven()
    if (self.blockCooldownMs or 0) > 0 then
        self.blockCooldownMs = self.blockCooldownMs - dt
    end
    self:updateLoweredHop()
    self:updateRaiseCrawl()
    local state = self.state
    if state == self.states.WAITING_FOR_FIELD_BOUNDARY_DETECTION then
        self:setMaxSpeed(0)
        self.boundaryWaitMs = (self.boundaryWaitMs or 0) + dt
        if not self:waitForFieldBoundary() then
            -- bounded (every wait has a bound): a detection that ended without a polygon (start position off the
            -- field, the same failed field position again) never delivers one, and a detection that never ends
            -- would hold the helper for ever
            local isRunning = self.vehicle.cpIsFieldBoundaryDetectionRunning and
                    self.vehicle:cpIsFieldBoundaryDetectionRunning()
            if not isRunning and not self.boundaryDetectionStarted then
                -- no boundary and no detection: the job was started without the AI menu's check, which starts
                -- the detection (a second picker started by a script, a helper started from the HUD after the
                -- game loaded: the polygon is not saved). In game 2026-12-20 the second picker of the two
                -- picker run waited here for ever. Start it once, like the combine strategy does.
                self.boundaryDetectionStarted = true
                self.boundaryWaitMs = 0
                isRunning = self:startFieldBoundaryDetection()
            end
            if (not isRunning and self.boundaryWaitMs > C.FIELD_BOUNDARY_GRACE_MS) or
                    self.boundaryWaitMs > C.FIELD_BOUNDARY_TIMEOUT_MS then
                self:info('No field boundary after %.1f s (detection %s), stopping',
                        self.boundaryWaitMs / 1000, isRunning and 'still running' or 'ended without a boundary')
                self.vehicle:stopCurrentAIJob(AIMessageErrorRockPickerNoFieldBoundary.new())
            end
        else
            local error = AIDriveStrategyRockPicker.getStonesError()
            if error then
                self:info('No stones on this map or stones are disabled')
                self.vehicle:stopCurrentAIJob(AIMessageErrorRockPickerNoStones.new())
            elseif not self.pickerController then
                self.vehicle:stopCurrentAIJob(AIMessageErrorCouldNotPrepare.new())
            elseif self:isPositionOk() then
                -- the AI job's farm while the job runs (AIJobVehicle.lua:469-476), never the local player's
                self.farmId = self.vehicle:getActiveFarm()
                self:setUpField()
                self.waitMs = 0
                self.state = self.states.WAITING_FOR_READY
            end
        end
    elseif state == self.states.WAITING_FOR_READY then
        self:setMaxSpeed(0)
        self.waitMs = self.waitMs + dt
        if self:getCanContinueWork() then
            self.state = self.states.MEASURING
        elseif self.waitMs > C.PREPARE_TIMEOUT_MS then
            -- bounded: go on, a picker that can not work shows it at the first lane (no fill progress)
            self:info('The rig did not report ready in %d s, going on', C.PREPARE_TIMEOUT_MS / 1000)
            self.state = self.states.MEASURING
        end
    elseif state == self.states.MEASURING then
        self:setMaxSpeed(0)
        self:measure()
    elseif state == self.states.SCANNING then
        self:setMaxSpeed(0)
        if self.scanner:step(C.SCAN_CELLS_PER_UPDATE) then
            self:onScanFinished()
        end
    elseif state == self.states.RESCANNING then
        self:setMaxSpeed(0)
        self:rescanStep()
    elseif state == self.states.PLANNING then
        self:setMaxSpeed(0)
        if self.planner:planStep(C.PLAN_LANES_PER_UPDATE) then
            self:onPlanFinished()
        end
    elseif state == self.states.SELECTING_LANE then
        self:setMaxSpeed(0)
        self:selectLane()
    elseif state == self.states.WAITING_FOR_LOCKED_LANES then
        self:setMaxSpeed(0)
        self.waitMs = self.waitMs + dt
        if self.waitMs > C.DUMP_SITE_WAIT_MS then
            self:debug('Gave up waiting for lanes locked by another picker')
            self:startFinishing()
        elseif g_updateLoopIndex % 60 == 0 then
            self:selectLane(true)
        end
    elseif state == self.states.WAITING_FOR_PATHFINDER then
        self:setMaxSpeed(0)
    elseif state == self.states.DRIVING_TO_LANE or state == self.states.PICKING then
        self:updatePass()
    elseif state == self.states.LOWERING_AT_LANE then
        self:setMaxSpeed(0)
        self:updateStationaryLowering()
    elseif state == self.states.SELECTING_DUMP then
        self:setMaxSpeed(0)
        self:selectDumpSite()
    elseif state == self.states.WAITING_FOR_DUMP_SITE then
        self:setMaxSpeed(0)
        self:waitForDumpSite(dt)
    elseif state == self.states.DRIVING_TO_DUMP then
        if self.ppc:getCurrentWaypointIx() >= (self.approachStartIx or 1) then
            self:setMaxSpeed(self:getPickingSpeed())
        else
            self:setMaxSpeed(self:getFieldTransitSpeed())
        end
    elseif state == self.states.DUMPING then
        self:setMaxSpeed(0)
        self:updateDump(dt)
    elseif state == self.states.MOVING_FORWARD then
        self:setMaxSpeed(self:getPickingSpeed())
    elseif state == self.states.REVERSING_OUT then
        self:setMaxSpeed(C.REVERSE_SPEED)
    elseif state == self.states.FOLDING then
        self:setMaxSpeed(0)
        self:updateFolding(dt)
    elseif state == self.states.DRIVING_TO_FINISH then
        self:setMaxSpeed(self:getFieldTransitSpeed())
    elseif state == self.states.FINISHED then
        self:setMaxSpeed(0)
    end
    if (state == self.states.DRIVING_TO_LANE or state == self.states.PICKING or
            state == self.states.DRIVING_TO_DUMP or state == self.states.MOVING_FORWARD or
            state == self.states.REVERSING_OUT or state == self.states.DRIVING_TO_FINISH) and self.pickerController and
            not RockPickerDischargeMonitor.isSafeToMove(self.pickerController:getDischargeObservation()) then
        -- E8: the rig never drives with the tip open (someone opened it): close it first (lanes: updatePass),
        -- waiting at most TIP_STATE_TIMEOUT_MS, as for the close after a dump
        self.pickerController:stopDischarge()
        self:setMaxSpeed(0)
        self.tipOpenMs = (self.tipOpenMs or 0) + dt
        if self.tipOpenMs > C.TIP_STATE_TIMEOUT_MS then
            self:info('The tip did not close in %d s', C.TIP_STATE_TIMEOUT_MS / 1000)
            self.vehicle:stopCurrentAIJob(AIMessageErrorUnknown.new())
        end
    else
        self.tipOpenMs = 0
    end

    local moveForwards = not self.ppc:isReversing()
    local gx, gz
    if moveForwards then
        gx, _, gz = self.ppc:getGoalPointPosition()
        self.reverseRaiseWaitSince, self.reverseRaiseGaveUp = nil, nil
    else
        -- the reverse fallback (startReverseSearch): never with the picker lowered or the tip open
        local lowered = self.isLowered or (self.picker and self.picker.getIsLowered and self.picker:getIsLowered())
        if lowered or (self.pickerController and
                not RockPickerDischargeMonitor.isSafeToMove(self.pickerController:getDischargeObservation())) then
            self.isLowered = false
            self:raiseImplements()
            if self.pickerController then
                self.pickerController:stopDischarge()
            end
            self:setMaxSpeed(0)
        end
        -- getIsLowered is the commanded state (Attachable.lua:1596-1603, jointDesc.moveDown), false as soon as the
        -- raise is commanded: stand until the picker is really up (isRaised), at most RAISE_WAIT_MAX_MS
        if self.pickerController and not self.pickerController:isRaised() then
            self.reverseRaiseWaitSince = self.reverseRaiseWaitSince or g_time
            if g_time - self.reverseRaiseWaitSince <= C.RAISE_WAIT_MAX_MS then
                self:setMaxSpeed(0)
            elseif not self.reverseRaiseGaveUp then
                -- once per hold: the picker did not report raised in time, the rig reverses anyway
                self.reverseRaiseGaveUp = true
                self:info('Picker not raised after %.0f s, reversing anyway', C.RAISE_WAIT_MAX_MS / 1000)
            end
        else
            self.reverseRaiseWaitSince, self.reverseRaiseGaveUp = nil, nil
        end
        local maxSpeed
        gx, gz, maxSpeed = self:getReverseDriveData()
        self:setMaxSpeed(math.min(maxSpeed or C.REVERSE_SPEED, C.REVERSE_SPEED, self:getPickerSpeedLimit()))
    end
    -- every call (E5): the base proximity controller does nothing unless asked
    self:checkProximitySensors(moveForwards)
    return gx, gz, moveForwards, self.maxSpeed, 100
end

--- Distance the tractor moved since the last call, summed for the job log.
function AIDriveStrategyRockPicker:updateDistanceDriven()
    local p = self:getPose()
    if self.lastDrivenPose then
        local d = G.distance(p, self.lastDrivenPose)
        -- a jump (the vehicle reset or moved by the player) is not driving
        if d < 10 then
            self.stats.distance = self.stats.distance + d
        end
    end
    self.lastDrivenPose = p
end

function AIDriveStrategyRockPicker:update(dt)
    AIDriveStrategyCourse.update(self, dt)
    self:updateImplementControllers(dt)
    if CpDebug:isChannelActive(self.debugChannel, self.vehicle) and self.course then
        self.course:draw()
    end
end

---@param status CpStatus
function AIDriveStrategyRockPicker:updateCpStatus(status)
    -- rocks left on the field, m2 (E10), the stone clusters they form and the share cleared since the first scan
    local area = self.ledger:getLeftOverArea()
    if not self.areaAtScan then
        status:setBaleData(area)
        return
    end
    if not self.statusClustersAt or g_time - self.statusClustersAt >= C.STATUS_CLUSTER_COUNT_MS then
        self.statusClustersAt = g_time
        local cells = {}
        for _, c in pairs(self.ledger.occupied) do
            table.insert(cells, c)
        end
        self.statusClusters = #RockPickerPlanner.groupClusters(cells)
    end
    status:setRockPickerData(area, self.statusClusters, RockPickerLedger.getClearedPercent(self.areaAtScan, area),
            self.largeOnly)
end

------------------------------------------------------------------------------------------------------------------------
--- Measure, scan, plan
------------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyRockPicker:measure()
    local rig = self.pickerController:measureRig()
    if not rig or not rig.work.width or rig.work.width < 0.5 then
        self:info('Could not measure the picker')
        self.vehicle:stopCurrentAIJob(AIMessageErrorCouldNotPrepare.new())
        return
    end
    self.rig = rig
    -- a sweep with no U-turn room at its end may reverse out straight (RockPickerPlanner.fitsWithReverseOut)
    rig.canReverseOut = C.ALLOW_REVERSE_FALLBACK and self:hasReverserNode()
    self.cellSize = rig.work.width
    self.laneSpacing = math.max(0.5, rig.work.width - C.LANE_SPACING_REDUCTION)
    -- the picker lowers on the lead-in: it is at least as long as the distance driven at picking speed meanwhile
    self.loweringTime = self:getPickerLoweringTime()
    rig.loweringDistance = self:getLoweringDistance(self:getPickingSpeed())
    self.leadIn = G.getLeadInLength(rig.hitchToAxle, rig.loweringDistance)
    self:debug('Lowering time %.2f s, lowering distance %.1f m, lead-in %.1f m', self.loweringTime,
            rig.loweringDistance, self.leadIn)
    self.largeOnly = self:isLargeRocksOnly()
    local sampler = RockPickerScanner.createEngineSampler(self.picker, self.farmId, self.largeOnly)
    if not sampler then
        self.vehicle:stopCurrentAIJob(AIMessageErrorRockPickerNoStones.new())
        return
    end
    self.scanner = RockPickerScanner(self.field, self.cellSize, sampler)
    self:setUpDumpSites()
    self:debug('Scanning %d cells of %.1f m', self.scanner.numCells, self.cellSize)
    self.state = self.states.SCANNING
end

function AIDriveStrategyRockPicker:onScanFinished()
    local areas = self.scanner:getAreas()
    self.areas = areas
    local cells = self.scanner:getOccupiedCells()
    self:info('Scan: stone area %.0f m2, pickable %.0f m2 in %d cells, unpickable stone area %.0f m2 ' ..
            '(not on sowable ground or no access %.0f m2), sparse %.0f m2',
            areas.stone, areas.pickable, #cells, areas.unpickable, areas.inaccessible, areas.sparse)
    self.ledger:updateOccupancy(self.scanner:getScannedCells(), self.scanner.occupied)
    if areas.stone <= 0 then
        self.vehicle:stopCurrentAIJob(AIMessageErrorRockPickerNoStones.new())
        return
    elseif #cells == 0 and (areas.unpickable or 0) <= 0 then
        -- no target cell and nothing unpickable: no stones on this field (any pickable stone is a target, F8)
        self.vehicle:stopCurrentAIJob(AIMessageErrorRockPickerNoStones.new())
        return
    elseif #cells == 0 then
        -- the start gate of E1: nothing the job's farm may pick here
        self.vehicle:stopCurrentAIJob(AIMessageErrorRockPickerNoPickableStones.new())
        return
    end
    self:startPlanning(cells)
end

function AIDriveStrategyRockPicker:startPlanning(cells)
    self.planner = RockPickerPlanner(cells, self:getPlanningField(), self.rig, self.laneSpacing, self.cellSize)
    self.state = self.states.PLANNING
end

function AIDriveStrategyRockPicker:onPlanFinished()
    -- the stone area at the first scan, for the share cleared in the HUD
    self.areaAtScan = self.areaAtScan or self.ledger:getAreas()
    self.lanes = self.planner:getLanes()
    local unreachable, underHeaps = {}, {}
    for _, c in ipairs(self.planner:getUnreachableCells()) do
        table.insert(self:isUnderKnownHeap(c) and underHeaps or unreachable, c)
    end
    if #unreachable > 0 then
        local n = self:excludeUnreachable(unreachable)
        self:info('%d cells can not be reached by any lane (field edge or islands), %d of them next to an object ' ..
                'outside the field', #unreachable, n)
    end
    if #underHeaps > 0 then
        self.ledger:exclude(underHeaps, RockPickerLedger.UNDER_PILE)
        self:info('%d cells are under or next to a heap', #underHeaps)
    end
    local litres = RockPickerPlanner.getPlannedLitres(self.lanes)
    self.stats.lanesPlanned = self.stats.lanesPlanned + #self.lanes
    self:info('Plan: %d lanes, %.0f l predicted', #self.lanes, litres)
    self:estimateDumpCapacity(litres)
    self.skipLanes = {}
    if #self.lanes == 0 then
        self:startFinishing()
    else
        self.state = self.states.SELECTING_LANE
    end
end

--- Rescans the cells that may still hold stones, then plans again.
function AIDriveStrategyRockPicker:startRescan()
    local rework = self.stats.rework or { secondTries = 0, rescans = 0, reopened = 0 }
    self.stats.rework = rework
    rework.rescans = rework.rescans + 1
    self.rescanCells = self.ledger:getPlannableCells()
    self.rescanIx = 1
    self.rescanned, self.rescanOccupied = {}, {}
    self.state = self.states.RESCANNING
end

function AIDriveStrategyRockPicker:rescanStep()
    local last = math.min(#self.rescanCells, self.rescanIx + C.SCAN_CELLS_PER_UPDATE - 1)
    local batch = {}
    for i = self.rescanIx, last do
        table.insert(batch, self.rescanCells[i])
    end
    local scanned, occupied = self.scanner:rescanCells(batch)
    for _, c in ipairs(scanned) do
        table.insert(self.rescanned, c)
    end
    for k, c in pairs(occupied) do
        self.rescanOccupied[k] = c
    end
    self.rescanIx = last + 1
    if self.rescanIx > #self.rescanCells then
        self.ledger:updateOccupancy(self.rescanned, self.rescanOccupied)
        local cells = self.ledger:getPlannableCells()
        self:debug('Rescan: %d cells still to pick', #cells)
        if #cells == 0 then
            self:startFinishing()
        else
            self:startPlanning(cells)
        end
    end
end

------------------------------------------------------------------------------------------------------------------------
--- Collision sweep (C11 with E3, F15 c)
------------------------------------------------------------------------------------------------------------------------
--- The fill types whose heaps are obstacles of the sweep: every height type but the windrows. Windrows are the
--- windrow fill type of each fruit type (FruitTypeDesc.lua:436-441, an object with .index as BaleWrapMission.lua:93
--- reads it, straw for instance) and every fill type named *_WINDROW (grass, and what a tedder makes of it).
--- STONE is an obstacle (E2); manure, lime or beet heaps on the field too.
function AIDriveStrategyRockPicker:getHeapFillTypes()
    if not self.heapFillTypes then
        local windrows = {}
        for _, fruitType in ipairs(g_fruitTypeManager and g_fruitTypeManager:getFruitTypes() or {}) do
            local windrow = fruitType.windrowFillType
            if type(windrow) == 'table' and windrow.index then
                windrows[windrow.index] = true
            end
        end
        self.heapFillTypes = { FillType.STONE }
        for _, heightType in ipairs(g_densityMapHeightManager:getDensityMapHeightTypes() or {}) do
            local ft = heightType.fillTypeIndex
            local name = g_fillTypeManager:getFillTypeNameByIndex(ft) or ''
            if ft ~= FillType.STONE and not windrows[ft] and not name:find('_WINDROW$') then
                table.insert(self.heapFillTypes, ft)
            end
        end
    end
    return self.heapFillTypes
end

--- No heap in any outline (E2: STONE heaps are obstacles; see getHeapFillTypes), from the height map itself
--- (DensityMapHeightUtil, a parallelogram given by three corners). Any heap material counts, as in the in-game
--- check of E2 (the rig box never overlaps a STONE heap).
function AIDriveStrategyRockPicker:isFreeOfHeaps(outlines)
    local maxLength = 2 * C.SWEEP_STEP
    for _, o in ipairs(outlines) do
        -- makeBox order: back right, front right, front left, back left
        local along, across = G.sub(o[2], o[1]), G.sub(o[4], o[1])
        local length = G.length(along)
        local n = math.max(1, math.ceil(length / maxLength))
        for i = 0, n - 1 do
            local a = G.add(o[1], G.scale(along, i / n))
            local b = G.add(o[1], G.scale(along, (i + 1) / n))
            local c = G.add(a, across)
            local x0, z0 = toWorld(a)
            local x1, z1 = toWorld(b)
            local x2, z2 = toWorld(c)
            -- one query for "anything on the ground here", the fill types only then
            if DensityMapHeightUtil.getFillTypeAtArea(x0, z0, x1, z1, x2, z2) ~= FillType.UNKNOWN then
                for _, ft in ipairs(self:getHeapFillTypes()) do
                    local fillLevel = DensityMapHeightUtil.getFillLevelAtArea(ft, x0, z0, x1, z1, x2, z2)
                    if fillLevel and fillLevel > 0 then
                        self:debug('Sweep blocked by a heap (fill type %d, %.0f l) at %.1f/%.1f', ft, fillLevel, x0, z0)
                        self.lastSweepHit = { text = 'a heap', x = x0, z = z0 }
                        return false
                    end
                end
            end
        end
    end
    return true
end

--- Is the area of every outline (rectangles from RockPickerGeometry.makeBox) clear of obstacles and heaps?
---@param heapOutlines table|nil outlines checked for heaps, default the same outlines
function AIDriveStrategyRockPicker:isSweepClear(outlines, heapOutlines)
    self.lastSweepHit = nil
    if not self:isFreeOfHeaps(heapOutlines or outlines) then
        return false
    end
    if not self.sweepNode then
        self.sweepNode = CpUtil.createNode('rockPickerSweep', 0, 0, 0)
    end
    -- Objects, trees and vehicles. The default flags have no TERRAIN_DELTA bit ("Tip anything",
    -- CollisionFlag.lua:193): with it, every fill type on the ground (straw or grass windrows too) would block
    -- (PathfinderCollisionDetector.lua:86-88). Heaps are checked above instead (E2).
    local detector = RockPickerCollision.createDetector(self.vehicle)
    local byRig = false
    local maxLength = 2 * C.SWEEP_STEP
    for _, o in ipairs(outlines) do
        local u = G.sub(o[2], o[1])
        local length = G.length(u)
        u = G.normalize(u)
        local width = G.distance(o[2], o[3])
        local n = math.max(1, math.ceil(length / maxLength))
        local l = length / n
        for i = 0, n - 1 do
            local centre = G.add(G.add(o[1], G.scale(u, (i + 0.5) * l)), G.scale(G.normalize(G.sub(o[3], o[2])), width / 2))
            local x, z = toWorld(centre)
            local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
            setTranslation(self.sweepNode, x, y, z)
            setRotation(self.sweepNode, 0, MathUtil.getYRotationFromDirection(u.x, -u.y), 0)
            local box = { width = width / 2, length = l / 2, xOffset = 0, zOffset = 0 }
            local hits = self:findCollidingShapes(detector, box)
            if hits > 0 and not byRig then
                -- another working rig is in the way for now, not for good: the same box without them
                local others = self:getOtherWorkingRigs()
                if #others > 0 then
                    local without = RockPickerCollision.createDetector(self.vehicle, others)
                    if self:findCollidingShapes(without, box) == 0 then
                        byRig, detector, hits = true, without, 0
                        self.lastSweepHit = { text = tostring(detector.collidingShapesText), x = x, z = z, byRig = true }
                    end
                end
            end
            if hits > 0 then
                self:debug('Sweep blocked by %s at %.1f/%.1f', tostring(detector.collidingShapesText), x, z)
                self.lastSweepHit = { text = tostring(detector.collidingShapesText), x = x, z = z }
                return false
            end
        end
    end
    return not byRig
end

--- One collision check of the job's own (a sweep, the ground next to the field) at self.sweepNode. The detector adds
--- a debug box per hit to PathfinderUtil.overlapBoxes (PathfinderCollisionDetector.lua:124-125), which upstream
--- clears only when a search starts (PathfinderUtil.lua:445, 489): the boxes of this check are taken out again, so
--- the list does not grow for the whole job.
function AIDriveStrategyRockPicker:findCollidingShapes(detector, box)
    local boxes = PathfinderUtil and PathfinderUtil.overlapBoxes
    local n = boxes and #boxes
    local hits = detector:findCollidingShapes(self.sweepNode, self.vehicle, box)
    if boxes and PathfinderUtil.overlapBoxes == boxes then
        for i = #boxes, n + 1, -1 do
            boxes[i] = nil
        end
    end
    return hits
end

--- The root vehicles of the other rigs driven by an AI helper now (another picker on the same field).
function AIDriveStrategyRockPicker:getOtherWorkingRigs()
    local rigs = {}
    local system = g_currentMission and g_currentMission.vehicleSystem
    if not system or not system.vehicles then
        return rigs
    end
    local mine = self.vehicle.getRootVehicle and self.vehicle:getRootVehicle() or self.vehicle
    for _, v in pairs(system.vehicles) do
        local root = v.getRootVehicle and v:getRootVehicle() or v
        if root == v and v ~= mine and v.getIsAIActive and v:getIsAIActive() then
            table.insert(rigs, v)
        end
    end
    return rigs
end

--- Is another working rig nearer than OTHER_RIG_NEAR to the tractor (or to the point given)?
---@param point table|nil pure position, for example a lane's lead-in start
---@return boolean near
---@return boolean moving one of the near rigs is moving (OTHER_RIG_MOVING_SPEED)
function AIDriveStrategyRockPicker:isOtherRigNear(point)
    local p = self:getPose()
    local near, moving = false, false
    for _, v in ipairs(self:getOtherWorkingRigs()) do
        local x, _, z = getWorldTranslation(v.rootNode)
        local q = { x = x, y = -z }
        if G.distance(p, q) < C.OTHER_RIG_NEAR or (point and G.distance(point, q) < C.OTHER_RIG_NEAR) then
            near = true
            moving = moving or (v.getLastSpeed and v:getLastSpeed() or 0) >= C.OTHER_RIG_MOVING_SPEED
        end
    end
    return near, moving
end

--- OTHER_RIG_ZONE_PENALTY when the lane starts nearer to another working rig than to this one, else 0.
---@param others table pure positions of the other working rigs
function AIDriveStrategyRockPicker:getZonePenalty(l, p, others)
    if #others == 0 then
        return 0
    end
    local mine = G.distance(p, l.start)
    for _, q in ipairs(others) do
        if G.distance(q, l.start) < mine then
            return C.OTHER_RIG_ZONE_PENALTY
        end
    end
    return 0
end

--- The wait for another rig near point, counted per key: true while it is not used up (RIG_WAIT_MS).
function AIDriveStrategyRockPicker:isRigWaitLeft(key, point)
    local since = self.rigBlockedSince[key]
    local _, moving = self:isOtherRigNear(point)
    if not since or moving then
        -- the wait runs out only while the other rig stands (it may be waiting itself)
        since = g_time
        self.rigBlockedSince[key] = since
    end
    return g_time - since <= C.RIG_WAIT_MS
end

--- Another rig is in the way of this dump point (its sweep, or a failed search with one near): its line is skipped
--- for now, not failed, until RIG_WAIT_MS of the rig standing there.
---@return boolean true if the line waits
function AIDriveStrategyRockPicker:waitForRigAtDump(candidate)
    -- per line: counted per point, a rig standing over a long line would be waited for once per point
    local key = 'dump:' .. candidate.line.key
    if not self:isRigWaitLeft(key, candidate.approachStart) then
        return false
    end
    self:debug('Dump candidate %s: another rig in the way, waiting', candidate.key)
    self.skipDumpLines = self.skipDumpLines or {}
    self.skipDumpLines[candidate.line.key] = true
    self.nextDumpCandidate = nil
    return true
end

--- Another working rig is in the way of this lane (its sweep, or an obstacle at the start next to one): the lane
--- is skipped for now, not tried and not left over, until RIG_WAIT_MS after the first such block of its cells.
---@return boolean true if the lane waits
function AIDriveStrategyRockPicker:waitForOtherRig(lane, why)
    local _, _, TL = RockPickerPlanner.getLanePoses(lane, self.rig, self.leadIn)
    if not self:isRigWaitLeft(self:getCellSetKey(lane), TL) then
        return false
    end
    self.skipLanes[lane.id] = true
    self.rigBlockedLanes[lane.id] = true
    self:debug('Lane %d: %s, waiting for the other rig', lane.id, why)
    return true
end

------------------------------------------------------------------------------------------------------------------------
--- Lane selection (C6, D10, E1, E3, E5, E7, E9, E11)
------------------------------------------------------------------------------------------------------------------------
local function isStillOccupied(ledger, cell)
    return ledger.occupied[cell.key] ~= nil and ledger:isPlannable(cell)
end

function AIDriveStrategyRockPicker:removeLane(lane)
    for i, l in ipairs(self.lanes) do
        if l == lane then
            table.remove(self.lanes, i)
            return
        end
    end
end

function AIDriveStrategyRockPicker:replaceLane(lane, newLanes)
    self:removeLane(lane)
    for _, l in ipairs(newLanes) do
        table.insert(self.lanes, l)
    end
end

--- Lanes near the first dump line are picked before the first dump on the field (E9).
function AIDriveStrategyRockPicker:isPriorityLane(lane)
    if not self.priorityLine or self.numDumps > 0 or self:getSharedDumpState() then
        return false
    end
    local b = G.getRigBounds(self.rig)
    local halfWidth = (b.left - b.right) / 2
    return RockPickerPlanner.isLaneNearSegment(lane, self.rig, self.leadIn, self.priorityLine.a, self.priorityLine.b,
            self.heapRadius + halfWidth + 1)
end

--- Exact approach length to the lane's lead-in start (Dubins, the pathfinder's own analytic solver).
---@param start State3D
---@param reversed boolean|nil to the lane driven the other way
function AIDriveStrategyRockPicker:getDubinsDistance(lane, start, reversed)
    local TL, h
    if reversed then
        TL, h = RockPickerPlanner.getReversedLeadInStart(lane, self.rig, self.leadIn)
    else
        _, _, TL = RockPickerPlanner.getLanePoses(lane, self.rig, self.leadIn)
        h = lane.h
    end
    local solution = PathfinderUtil.dubinsSolver:solve(start, toState3D(TL, h), self.turningRadius)
    return solution:getLength(self.turningRadius)
end

--- An approach to a lane without a search (the user, 2026-12-21: turn the tractor so that the implement lines up with
--- the next rock): for each lead-in of LEAD_IN_SHARES, the direct Dubins course or a manoeuvre to the lead-in start;
--- a lead-in shorter than the full one only when the trailer model (G.getWorkCentreAfterStraight) has the work-area
--- centre on the lane line and the picker in the lane heading at the first cell.
---@param start State3D the rig now (tTrailer: the picker heading)
---@param T0 table tractor position with the work-area centre at the lane's first cell, heading h
---@param from table|nil the pose the path starts from when it is not the rig now (lookahead)
---@return Course|nil
---@return table|nil goal, the lead-in start
---@return number|nil length of the approach, m
function AIDriveStrategyRockPicker:findAnalyticApproach(start, lane, T0, h, from, fromU)
    local target = { kind = 'lane', lane = lane }
    for _, share in ipairs(C.LEAD_IN_SHARES) do
        -- never shorter than MIN_LEAD_IN or the lowering distance: the picker is lowered on the lead-in
        local minLeadIn = math.min(math.max(C.MIN_LEAD_IN, self.rig.loweringDistance or 0), self.leadIn)
        local goal = G.offset(T0, h, -math.max(share * self.leadIn, minLeadIn), 0)
        local validator, fieldChecked = self:createNodeValidator(goal, h, target, from, fromU)
        if fieldChecked then
            local accept
            if share < 1 then
                accept = function(points)
                    return self:isPickerLinedUp(points, T0, h)
                end
            end
            local course, length = self:findDirectCourse(start, goal, h, validator, accept)
            if course then
                return course, goal, length
            end
        end
    end
    return nil
end

--- The trailer model along the approach points (with tTrailer) and the straight on to T0: is the work-area centre on
--- the lane line and the picker in the lane heading when the tractor reaches T0?
function AIDriveStrategyRockPicker:isPickerLinedUp(points, T0, h)
    local first = points[1]
    local W, tTrailer = G.getWorkCentreAfterStraight(self.rig, points, T0, h, first.tTrailer)
    local expected = G.getWorkCentre(self.rig, T0, h, h)
    local lateral = math.abs(G.cross(h, G.sub(W, expected)))
    local headingError = G.getHeadingChange(G.fromAngle(tTrailer), h)
    return lateral <= C.PICKER_ALIGN_LATERAL and headingError <= math.rad(C.PICKER_ALIGN_DEG)
end

--- Key of a lane's driving direction (its heading, whole degrees).
local function getDirectionKey(h)
    return string.format('%.0f', math.deg(G.toAngle(h)) % 360)
end

--- The next lane from a pose (F9): every available lane ranked by the cheap heading aware cost, the exact
--- Dubins length for the LANE_CANDIDATES cheapest only. A lane without a fixed heading counts in the direction
--- that is cheaper to reach (scatter-1221-c, field 42: the lanes had the direction of the plan, so the next lane
--- was often one the rig had to turn around for, 100 m loops at the field ends); when the other direction wins and
--- the lane fits that way with all its cells, it is replaced by the reversed lane.
---@param p table pure position of the tractor
---@param u table its heading
---@param exclude table|nil lane that is not a candidate (the one being driven)
---@return table|nil lane
---@return boolean true if lanes were left out because another picker locks them
---@param startState State3D|nil the rig now with the picker heading (tTrailer); nil: p, u with the picker straight
function AIDriveStrategyRockPicker:chooseLane(p, u, exclude, startState)
    local lockedByOther = false
    local start = startState or toState3D(p, u)
    local reversedIsCheaper = {}
    local approaches = {}
    -- cluster sweeps by their cheap cost, per cluster lane, and the sweep the exact cost chose
    local sweepsByCost, chosenSweep = {}, {}
    local choiceChecksLeft = C.MANEUVER_CHECKS_PER_CHOICE
    local others = {}
    for _, v in ipairs(self:getOtherWorkingRigs()) do
        local x, _, z = getWorldTranslation(v.rootNode)
        table.insert(others, toPure(x, z))
    end
    local lane, _, numExact = RockPickerPlanner.selectNextLane(self.lanes,
            function(l)
                local penalty = self:getZonePenalty(l, p, others)
                if l.isCluster then
                    return sweepsByCost[l][1].cost + penalty
                end
                -- an end a search already failed from is not chosen again: after a replan the lane may come
                -- back in the direction that failed, and its last try went to the same end again
                local failed = self.failedEnds[self:getCellSetKey(l)] or {}
                local thisFailed = failed[getDirectionKey(l.h)]
                local otherFailed = failed[getDirectionKey(G.scale(l.h, -1))]
                local _, _, TL = RockPickerPlanner.getLanePoses(l, self.rig, self.leadIn)
                local cost = thisFailed and math.huge or G.getApproachCost(p, u, TL, l.h, self.turningRadius)
                reversedIsCheaper[l] = nil
                if (RockPickerPlanner.canReverse(l) or thisFailed) and not otherFailed and not l.isEdgeLane then
                    local TLr, hr = RockPickerPlanner.getReversedLeadInStart(l, self.rig, self.leadIn)
                    local costReversed = G.getApproachCost(p, u, TLr, hr, self.turningRadius)
                    if costReversed < cost then
                        reversedIsCheaper[l] = true
                        cost = costReversed
                    end
                end
                return cost + penalty
            end,
            function(l)
                if l == exclude or self.skipLanes[l.id] then
                    return false
                end
                if self.lockTable:isLockedByOther(self, l.cells) then
                    lockedByOther = true
                    return false
                end
                if l.isCluster then
                    -- a cluster without a sweep left that has not failed is not a candidate
                    sweepsByCost[l] = self:getOpenSweeps(l, p, u)
                    return #sweepsByCost[l] > 0
                end
                return true
            end,
            function(l)
                return self:isPriorityLane(l)
            end,
            function(l)
                -- each candidate its own share of the budget
                self.maneuverChecksLeft = math.min(C.MANEUVER_CHECKS_PER_CANDIDATE, choiceChecksLeft)
                local before = self.maneuverChecksLeft
                local cost = self:getExactLaneCost(l, start, p, u, reversedIsCheaper, sweepsByCost, chosenSweep,
                        approaches)
                choiceChecksLeft = choiceChecksLeft - (before - self.maneuverChecksLeft)
                return cost + self:getZonePenalty(l, p, others)
            end,
            C.LANE_CANDIDATES)
    self.maneuverChecksLeft = nil
    return self:onLaneChosen(lane, p, u, lockedByOther, numExact, reversedIsCheaper, sweepsByCost, chosenSweep,
            approaches)
end

--- The exact cost of a candidate lane in chooseLane.
function AIDriveStrategyRockPicker:getExactLaneCost(l, start, p, u, reversedIsCheaper, sweepsByCost, chosenSweep,
                                                    approaches)
    -- the exact cost: the length of a clear approach without a search (the field edge and the
    -- picker swing are in it), else the Dubins length plus NO_MANEUVER_PENALTY (scatter-1221-d:
    -- the Dubins length chose goals 6 to 11 m away that need a loop over the field edge)
    if l.isCluster then
        -- the cheapest few sweeps of the cluster: the shortest clear manoeuvre wins
        local best, bestLength
        for i = 1, math.min(C.CLUSTER_EXACT_SWEEPS, #sweepsByCost[l]) do
            local s = sweepsByCost[l][i].lane
            local T0 = RockPickerPlanner.getLanePoses(s, self.rig, self.leadIn)
            local course, goal, length = self:findAnalyticApproach(start, s, T0, s.h, p, u)
            if course and (not bestLength or length < bestLength) then
                best, bestLength = s, length
                approaches[s] = { course = course, goal = goal, from = p, u = u }
            end
        end
        if best then
            chosenSweep[l] = best
            return bestLength
        end
        local s = sweepsByCost[l][1] and sweepsByCost[l][1].lane
        chosenSweep[l] = s
        return s and self:getDubinsDistance(s, start) + C.NO_MANEUVER_PENALTY or math.huge
    end
    local T0, h
    if reversedIsCheaper[l] then
        local TL
        TL, h = RockPickerPlanner.getReversedLeadInStart(l, self.rig, self.leadIn)
        T0 = G.offset(TL, h, self.leadIn, 0)
    else
        T0, h = RockPickerPlanner.getLanePoses(l, self.rig, self.leadIn), l.h
    end
    local course, goal, length = self:findAnalyticApproach(start, l, T0, h, p, u)
    if course then
        approaches[l] = { course = course, goal = goal, from = p, u = u }
        return length
    end
    return self:getDubinsDistance(l, start, reversedIsCheaper[l]) + C.NO_MANEUVER_PENALTY
end

--- After chooseLane: the chosen cluster sweep or the reversed lane replaces the lane; the approach is kept.
function AIDriveStrategyRockPicker:onLaneChosen(lane, p, u, lockedByOther, numExact, reversedIsCheaper, sweepsByCost,
                                                chosenSweep, approaches)
    self.stats.exactCosts = self.stats.exactCosts + numExact
    self.lastNumExactCosts = numExact
    if lane and lane.isCluster then
        -- the sweep of the cluster the choice reached best (the cheapest by the cheap cost when the exact cost was
        -- not computed for it)
        local s = chosenSweep[lane] or (sweepsByCost[lane] and sweepsByCost[lane][1] and sweepsByCost[lane][1].lane)
        if s and s ~= lane then
            self:replaceLane(lane, { s })
            lane = s
        end
    elseif lane and reversedIsCheaper[lane] then
        local reversed = RockPickerPlanner.reverseLane(lane)
        local fitted = RockPickerPlanner.fitLane(reversed, self:getPlanningField(), self.rig, self.leadIn,
                C.RIG_BOX_BUFFER, reversed.h)
        if fitted and #fitted.cells == #lane.cells then
            self:debug('Lane %d is driven the other way, as lane %d', lane.id, fitted.id)
            self:replaceLane(lane, { fitted })
            approaches[fitted] = approaches[lane]
            lane = fitted
        else
            approaches[lane] = nil
        end
    end
    self.approach = lane and approaches[lane] and
            { lane = lane, course = approaches[lane].course, goal = approaches[lane].goal, from = p, u = u } or nil
    return lane, lockedByOther
end

--- The sweeps of a cluster no search has failed to, by their cheap cost from p, u.
---@return table array of {lane, cost}, cheapest first
function AIDriveStrategyRockPicker:getOpenSweeps(lane, p, u)
    local failed = self.failedEnds[self:getCellSetKey(lane)] or {}
    local sweeps = {}
    for _, s in ipairs(lane.variants or { lane }) do
        if not failed[getDirectionKey(s.h)] and not (lane.blockedSweeps and lane.blockedSweeps[getDirectionKey(s.h)]) then
            local _, _, TL = RockPickerPlanner.getLanePoses(s, self.rig, self.leadIn)
            table.insert(sweeps, { lane = s, cost = G.getApproachCost(p, u, TL, s.h, self.turningRadius) +
                    (s.reverseOut and C.REVERSE_OUT_PENALTY or 0) })
        end
    end
    table.sort(sweeps, function(a, b)
        if a.cost ~= b.cost then
            return a.cost < b.cost
        end
        return a.lane.id < b.lane.id
    end)
    return sweeps
end

--- The cells of a lane from firstIx on, as a lane of their own: a cluster gets sweeps of its own (any heading,
--- with their other headings) where one fits.
function AIDriveStrategyRockPicker:getRestOfLane(lane, firstIx)
    local rest = RockPickerPlanner.subLane(lane, firstIx, #lane.cells)
    rest.exitTurnLeft = lane.exitTurnLeft
    if lane.isCluster then
        local rebuilt = self:rebuildCluster(rest, rest.cells)
        rest = rebuilt or rest
    end
    return rest
end

--- A cluster sweep whose cells changed (picked meanwhile): the sweeps through the cells left, nil if none fits.
function AIDriveStrategyRockPicker:rebuildCluster(lane, cells)
    local sweeps = RockPickerPlanner.getClusterSweeps(cells, self:getPlanningField(), self.rig, self.leadIn,
            C.RIG_BOX_BUFFER, self.cellSize, self.rig.work.width,
            { isCluster = true, clusterId = lane.clusterId, patchId = lane.patchId, maxGap = lane.maxGap,
              failedPasses = lane.failedPasses })
    return sweeps[1]
end

--- The approach found by the last lane choice for this lane from about this pose, nil otherwise.
function AIDriveStrategyRockPicker:takeApproach(lane, p, u)
    local a = self.approach
    self.approach = nil
    if a and a.lane == lane and G.distance(p, a.from) <= C.PREPARED_POSE_TOLERANCE and
            G.getHeadingChange(u, a.u) <= math.rad(C.PREPARED_HEADING_TOLERANCE_DEG) then
        return a
    end
    return nil
end

--- Selects the next lane and starts driving to it, or decides to dump, wait, rescan or finish.
---@param isRetry boolean|nil called from the waiting state
function AIDriveStrategyRockPicker:selectLane(isRetry)
    -- the choice goes on from a wait for locked lanes whose retry dropped a lane: the wait goes on too (its
    -- DUMP_SITE_WAIT_MS is not started again, or each lane that fails would add a whole wait)
    local resumesWait = self.resumesLockedWait
    self.resumesLockedWait = nil
    -- the approach prepared while the last pass was driven, if it still holds (F10)
    local preparedLane = self:takePreparedLane()
    -- one lane choice per update (each costs up to MANEUVER_CHECKS_PER_CHOICE path checks): a lane that is dropped,
    -- split or blocked here is followed by the next choice in the next update, in SELECTING_LANE
    repeat
        if #self.lanes == 0 then
            if #self.ledger:getPlannableCells() > 0 and not self.replannedWithoutProgress then
                self.replannedWithoutProgress = true
                self:startRescan()
            else
                self:startFinishing()
            end
            return
        end
        local lane, lockedByOther
        if preparedLane then
            lane, preparedLane = preparedLane, nil
        else
            self:discardPrepared()
            local p, u = self:getPose()
            lane, lockedByOther = self:chooseLane(p, u, nil, self:getStartState())
        end
        if not lane then
            if lockedByOther then
                if not isRetry then
                    if not resumesWait then
                        self.waitMs = 0
                    end
                    self.state = self.states.WAITING_FOR_LOCKED_LANES
                end
                return
            elseif next(self.rigBlockedLanes) ~= nil then
                -- only lanes another rig is in the way of: wait for it (bounded: RIG_WAIT_MS per lane, then the
                -- wait for locked lanes, DUMP_SITE_WAIT_MS)
                for id in pairs(self.rigBlockedLanes) do
                    self.skipLanes[id] = nil
                end
                self.rigBlockedLanes = {}
                if not isRetry then
                    if not resumesWait then
                        self.waitMs = 0
                    end
                    self.state = self.states.WAITING_FOR_LOCKED_LANES
                end
                return
            elseif next(self.skipLanes) ~= nil then
                -- everything was skipped (blocked or no path): one more round over all lanes
                self.skipLanes = {}
                self.resumesLockedWait = resumesWait
            else
                self:startFinishing()
                return
            end
        elseif self:prepareLane(lane) then
            return
        end
        if self.state == self.states.WAITING_FOR_LOCKED_LANES then
            -- the lane was dropped or blocked: choose again in the next update, not in 60, in the same wait
            self.state = self.states.SELECTING_LANE
            self.resumesLockedWait = true
        elseif self.state == self.states.SELECTING_LANE then
            self.resumesLockedWait = resumesWait
        end
    until true
    self:discardPrepared()
end

--- Checks a lane and starts driving to it.
---@return boolean true if the lane was started or the job moved on to another state (dump), false to select again
function AIDriveStrategyRockPicker:prepareLane(lane)
    -- cells picked meanwhile (by an overlapping pass or another picker) are dropped
    local parts = RockPickerPlanner.filterLane(lane, function(c)
        return isStillOccupied(self.ledger, c)
    end)
    if #parts ~= 1 or #parts[1].cells ~= #lane.cells then
        if lane.isCluster then
            -- the rest of the cluster gets sweeps of its own (any heading), the parts along this one otherwise
            local cells = {}
            for _, part in ipairs(parts) do
                for _, c in ipairs(part.cells) do
                    table.insert(cells, c)
                end
            end
            local rebuilt = #cells > 0 and self:rebuildCluster(lane, cells)
            if rebuilt then
                parts = { rebuilt }
            end
        end
        self:replaceLane(lane, parts)
        return false
    end
    -- the farm may still pick there (E1): a contract may have ended, land may have been sold
    local inaccessible = {}
    for _, c in ipairs(lane.cells) do
        local x, z = toWorld(c)
        if not self.picker:getIsAccessibleAtWorldPosition(self.farmId, x, z, WorkAreaType.STONEPICKER) then
            table.insert(inaccessible, c)
        end
    end
    if #inaccessible > 0 then
        self:debug('Lane %d: %d cells no longer accessible', lane.id, #inaccessible)
        self.ledger:exclude(inaccessible, RockPickerLedger.UNPICKABLE)
        return false
    end
    -- hopper (E7)
    local free, capacity = self.pickerController:getFreeCapacity(), self.pickerController:getCapacity()
    local decision = RockPickerHopper.getDecisionBeforeLane(free, capacity, lane.litres)
    if decision == RockPickerHopper.DUMP and RockPickerHopper.hasSomethingToDump(self.pickerController:getFillLevel()) then
        self:debug('Lane %d needs %.0f l, %.0f l free: dump first', lane.id, lane.litres, free)
        self:startDump()
        return true
    elseif decision ~= RockPickerHopper.DRIVE then
        local n = RockPickerPlanner.getNumberOfCellsThatFit(lane, RockPickerHopper.getUsableFreeLitres(free, capacity))
        -- a single cell with more stones than the hopper holds is picked anyway: the pass ends at 1 percent free
        n = math.max(n, 1)
        if n < #lane.cells then
            local short = RockPickerPlanner.subLane(lane, 1, n)
            while n > 1 and not RockPickerPlanner.doesLaneFitAsDriven(short, self:getPlanningField(), self.rig, self.leadIn, C.RIG_BOX_BUFFER) do
                n = n - 1
                short = RockPickerPlanner.subLane(lane, 1, n)
            end
            local fits, turnLeft = RockPickerPlanner.doesLaneFitAsDriven(short, self:getPlanningField(), self.rig, self.leadIn, C.RIG_BOX_BUFFER)
            if not fits then
                if RockPickerHopper.hasSomethingToDump(self.pickerController:getFillLevel()) then
                    self:startDump()
                    return true
                end
            else
                short.exitTurnLeft = turnLeft
                local rest = self:getRestOfLane(lane, n + 1)
                self:debug('Lane %d shortened to %d of %d cells', lane.id, n, #lane.cells)
                self:replaceLane(lane, { short, rest })
                lane = short
            end
        end
    end
    -- cell locks (E11)
    if not self.lockTable:tryLock(self, lane.cells) then
        self.skipLanes[lane.id] = true
        return false
    end
    -- static obstacles along the lead-in, the lane and the exit zone (C11, E3)
    local clear, turnLeft = self:isLaneClear(lane)
    if not clear then
        self.lockTable:releaseCells(self)
        if self.laneBlockedByRig and self:waitForOtherRig(lane, 'another rig is in its sweep') then
            return false
        end
        self:onLaneBlockedBySweep(lane)
        return false
    end
    lane.exitTurnLeft = turnLeft
    self:startPathfindingToLane(lane)
    return true
end

--- Does the lane fit the field and is its sweep clear of obstacles, with the exit zone to either side that fits
--- (the U-turn is 18 to 21 m wide: a tree on one side of the lane end leaves the other)? The field check uses the
--- exit zone box, the obstacle check the rig boxes along the turn.
---@return boolean clear
---@return boolean|nil turnLeft the side of the exit zone
function AIDriveStrategyRockPicker:isLaneClear(lane)
    self.laneBlockedByRig = false
    self.laneBlockHit = nil
    local field = self:getPlanningField()
    local _, TE, TL = RockPickerPlanner.getLanePoses(lane, self.rig, self.leadIn)
    local body = G.getSweptRigOutlines(self.rig, TL, lane.h, self.leadIn + lane.length, C.RIG_BOX_BUFFER)
    if not G.areOutlinesInsideField(body, field) then
        return false
    end
    local function isClear(outlines)
        if self:isSweepClear(outlines) then
            return true
        end
        local hit = self.lastSweepHit
        if hit then
            self.laneBlockHit = hit
            self.laneBlockedByRig = self.laneBlockedByRig or hit.byRig == true
        end
        return false
    end
    local sides = { true, false }
    if lane.exitTurnLeft == false then
        sides = { false, true }
    end
    if lane.reverseOut then
        -- the rig reverses along its own track (the body), then turns there
        if not isClear(body) then
            return false
        end
        local TR = G.offset(TE, lane.h, -C.REVERSE_OUT_LENGTH, 0)
        for _, turnLeft in ipairs(sides) do
            if G.isOutlineInsideField(G.getExitZone(self.rig, TR, lane.h, turnLeft, C.RIG_BOX_BUFFER), field) and
                    isClear(G.getUTurnOutlines(self.rig, TR, lane.h, turnLeft, C.RIG_BOX_BUFFER)) then
                return true, turnLeft, 0
            end
        end
        return false
    end
    local bodyChecked = false
    -- the U-turn at the lane end, or after driving straight on (EXIT_STRAIGHTS): a heap or the edge to one side of
    -- the lane end does not block a U-turn a few metres on
    for _, straight in ipairs(C.EXIT_STRAIGHTS) do
        local TX = G.offset(TE, lane.h, straight, 0)
        local run = straight > 0 and G.getSweptRigOutlines(self.rig, TE, lane.h, straight, C.RIG_BOX_BUFFER) or nil
        local runClear = nil
        if not run or G.areOutlinesInsideField(run, field) then
            for _, turnLeft in ipairs(sides) do
                local zone = G.getExitZone(self.rig, TX, lane.h, turnLeft, C.RIG_BOX_BUFFER)
                if G.isOutlineInsideField(zone, field) then
                    if not bodyChecked then
                        bodyChecked = true
                        if not isClear(body) then
                            return false
                        end
                    end
                    if runClear == nil then
                        runClear = not run or isClear(run)
                    end
                    if runClear and isClear(G.getUTurnOutlines(self.rig, TX, lane.h, turnLeft, C.RIG_BOX_BUFFER)) then
                        return true, turnLeft, straight
                    end
                end
            end
        end
    end
    return false
end

--- A lane whose sweep hits an obstacle: other headings for a single-lane patch, clipping otherwise (E3).
function AIDriveStrategyRockPicker:onLaneBlockedBySweep(lane)
    -- a try for its cells (countFailedTry): other headings and the other end only on the first one
    if self:countFailedTry(lane) > 1 then
        if self:leaveOverTriedCells(lane) == 0 then
            self.skipLanes[lane.id] = true
        end
        return
    end
    if lane.isCluster then
        -- another heading through the cluster whose sweep is clear
        lane.blockedSweeps = lane.blockedSweeps or {}
        lane.blockedSweeps[getDirectionKey(lane.h)] = true
        for _, s in ipairs(lane.variants or {}) do
            if not lane.blockedSweeps[getDirectionKey(s.h)] then
                if self:isLaneClear(s) then
                    s.blockedSweeps = lane.blockedSweeps
                    self:debug('Lane %d blocked, using heading %.0f instead', lane.id, math.deg(G.toAngle(s.h)))
                    self:replaceLane(lane, { s })
                    return
                end
                lane.blockedSweeps[getDirectionKey(s.h)] = true
            end
        end
    elseif lane.isSingleLanePatch then
        for _, option in ipairs(RockPickerPlanner.getAlternativeLanes(lane, self:getPlanningField(), self.rig, self.leadIn,
                self.laneSpacing, C.RIG_BOX_BUFFER)) do
            local clear = true
            for _, l in ipairs(option.lanes) do
                if not self:isLaneClear(l) then
                    clear = false
                    break
                end
            end
            if clear then
                self:debug('Lane %d blocked, using heading %.0f instead', lane.id, math.deg(G.toAngle(option.h)))
                for _, l in ipairs(option.lanes) do
                    l.isSingleLanePatch = false
                end
                self:replaceLane(lane, option.lanes)
                return
            end
        end
    else
        -- the longest clear part from the start; nothing clear from this end: the same in the other direction, in
        -- the same try (a lane the choice turned around had its lead-in at the obstacle, testObstacleInPatch)
        if self:clipBlockedLane(lane) then
            return
        end
        if not lane.reversedAfterBlock then
            local fitted = self:fitReversed(lane)
            if fitted then
                fitted.reversedAfterBlock = true
                fitted.directionFixed = true
                fitted.blockedTries = lane.blockedTries
                if self:isLaneClear(fitted) then
                    self:debug('Lane %d blocked, trying it from the other end', lane.id)
                    self:replaceLane(lane, { fitted })
                    return
                end
                self:replaceLane(lane, { fitted })
                if self:clipBlockedLane(fitted) then
                    return
                end
                lane = fitted
            end
        end
    end
    local hit = self.laneBlockHit
    self:info('Lane %d (%d cells) is blocked in every heading, cells left over (%s)', lane.id, #lane.cells,
            hit and string.format('last hit: %s at %.1f/%.1f', hit.text, hit.x, hit.z) or
                    'no room in the field for the lane and a U-turn after it')
    self.ledger:exclude(lane.cells, RockPickerLedger.BLOCKED)
    self:removeLane(lane)
end

--- Clips a blocked lane to its longest clear part from the start; the rest is tried from its other end once.
---@return boolean true if the lane was clipped (replaced), false if nothing from its start is clear
function AIDriveStrategyRockPicker:clipBlockedLane(lane)
    local lo, hi = 0, #lane.cells
    local function isClear(k)
        return self:isLaneClear(RockPickerPlanner.subLane(lane, 1, k))
    end
    while hi - lo > 1 do
        local mid = math.floor((lo + hi) / 2)
        if isClear(mid) then
            lo = mid
        else
            hi = mid
        end
    end
    if lo < 1 or lo >= #lane.cells then
        return false
    end
    local part = RockPickerPlanner.subLane(lane, 1, lo)
    local _, turnLeft = isClear(lo)
    part.exitTurnLeft = turnLeft
    -- clear from this end only: the other way its lead-in would start at the obstacle
    part.directionFixed = true
    local rest = RockPickerPlanner.subLane(lane, lo + 1, #lane.cells)
    rest.blockedTries = (lane.blockedTries or 0) + 1
    self:debug('Lane %d blocked, clipped to %d of %d cells', lane.id, lo, #lane.cells)
    local newLanes = { part }
    if rest.blockedTries < 2 then
        -- the rest may be reachable from the other end
        local fitted = self:fitReversed(rest)
        if fitted then
            fitted.blockedTries = rest.blockedTries
            fitted.directionFixed = true
            table.insert(newLanes, fitted)
        end
    else
        self.ledger:exclude(rest.cells, RockPickerLedger.BLOCKED)
    end
    self:replaceLane(lane, newLanes)
    return true
end

--- The lane driven in the other direction, clipped to fit the field. Cells that do not fit are left over (blocked).
---@return table|nil
---@param keep boolean|nil the cells that do not fit reversed are returned, not left over
---@return table|nil fitted reversed lane
---@return table cells that do not fit reversed
function AIDriveStrategyRockPicker:fitReversed(lane, keep)
    local reversed = RockPickerPlanner.reverseLane(lane)
    local fitted, dropped = RockPickerPlanner.fitLane(reversed, self:getPlanningField(), self.rig, self.leadIn, C.RIG_BOX_BUFFER,
            reversed.h)
    if #dropped > 0 and not keep then
        self.ledger:exclude(dropped, RockPickerLedger.BLOCKED)
    end
    return fitted, dropped
end

------------------------------------------------------------------------------------------------------------------------
--- Pathfinding
------------------------------------------------------------------------------------------------------------------------
---@param maxIterations number|nil search budget, default PATH_MAX_ITERATIONS (a lane approach)
function AIDriveStrategyRockPicker:createContext(nodeValidator, maxIterations)
    -- forward only (the picker forbids reversing); ignoreFruitHeaps is never set, its default (false) makes the
    -- STONE heaps obstacles
    -- the iteration budget caps what a search that finds nothing costs (F10)
    return PathfinderContext(self.vehicle):allowReverse(false)
                                          :maxFruitPercent(self.settings.avoidFruit:getValue() and 10 or math.huge)
                                          :nodeValidator(nodeValidator)
                                          :maxIterations(maxIterations or C.PATH_MAX_ITERATIONS)
                                          :shiftTowedImplementBox(true)
end

--- Heaps this job and the other pickers dumped on this field in this session (centres, pure frame).
function AIDriveStrategyRockPicker:getKnownHeaps()
    self.session.heaps = self.session.heaps or {}
    self.session.heaps[self.fieldKey] = self.session.heaps[self.fieldKey] or {}
    return self.session.heaps[self.fieldKey]
end

function AIDriveStrategyRockPicker:addKnownHeap(p)
    local heaps = self:getKnownHeaps()
    for _, h in ipairs(heaps) do
        if G.distance(h, p) < 1 then
            return
        end
    end
    table.insert(heaps, { x = p.x, y = p.y })
end

--- The field the lanes are planned and clipped in: the field with every known heap of this field as an island
--- (disc of the heap radius + PATH_HEAP_CLEARANCE, the same disc the pathfinder node check keeps off). So no
--- lead-in, lane or exit zone is planned over a heap, and the pathfinder goal of a lane is never on one. In game
--- (ab-1220-g) the second job on a field with a heap 9 m before the patch planned every lane to start next to the
--- heap: goal invalid or no path for all of them, and the job stopped with "no path". The field itself (dump
--- sites, the node check, the start checks) stays without these islands.
function AIDriveStrategyRockPicker:getPlanningField()
    local heaps = self:getKnownHeaps()
    if not self.planningField or self.planningFieldHeaps ~= #heaps or self.planningFieldBase ~= self.field then
        self.planningField = G.addHeapIslands(self.field, heaps, (self.heapRadius or 0) + C.PATH_HEAP_CLEARANCE)
        self.planningFieldHeaps = #heaps
        self.planningFieldBase = self.field
    end
    return self.planningField
end

--- Ground next to the field the rig may drive on (C.ALLOW_OUTSIDE_FIELD): land the farm may use, no field (not
--- this one, not another one), no water, no steeper than OUTSIDE_MAX_SLOPE, no object within
--- OUTSIDE_OBJECT_CLEARANCE. Cached on OUTSIDE_GROUND_CELL squares for OUTSIDE_GROUND_CACHE_MS.
---@param p table pure position outside the field boundary
function AIDriveStrategyRockPicker:isOutsideGroundOk(p)
    local size = C.OUTSIDE_GROUND_CELL
    local key = math.floor(p.x / size) .. ':' .. math.floor(p.y / size)
    self.outsideGround = self.outsideGround or {}
    if g_time - (self.outsideGroundPrunedAt or 0) > C.OUTSIDE_GROUND_PRUNE_MS then
        -- expired results are dropped, so the cache holds only what was checked lately
        self.outsideGroundPrunedAt = g_time
        for _, cache in ipairs({ self.outsideGround, self.outsideObjects or {} }) do
            for k, old in pairs(cache) do
                if g_time - old.t > C.OUTSIDE_GROUND_CACHE_MS then
                    cache[k] = nil
                end
            end
        end
    end
    local e = self.outsideGround[key]
    if e == nil or g_time - e.t > C.OUTSIDE_GROUND_CACHE_MS then
        e = { ok = self:checkOutsideGround(toWorld(p)), t = g_time }
        self.outsideGround[key] = e
    end
    return e.ok
end

--- No object (hasObjectNear) at the point next to the field, cached as the ground check (OUTSIDE_GROUND_CELL squares,
--- OUTSIDE_GROUND_CACHE_MS).
---@param p table pure position outside the field boundary
function AIDriveStrategyRockPicker:isOutsideObjectFree(p)
    local size = C.OUTSIDE_GROUND_CELL
    local key = math.floor(p.x / size) .. ':' .. math.floor(p.y / size)
    self.outsideObjects = self.outsideObjects or {}
    local e = self.outsideObjects[key]
    if e == nil or g_time - e.t > C.OUTSIDE_GROUND_CACHE_MS then
        local x, z = toWorld(p)
        local terrain = g_currentMission and g_currentMission.terrainRootNode
        local y = terrain and getTerrainHeightAtWorldPos and getTerrainHeightAtWorldPos(terrain, x, 0, z) or 0
        e = { ok = not self:hasObjectNear(x, y, z), t = g_time }
        self.outsideObjects[key] = e
    end
    return e.ok
end

function AIDriveStrategyRockPicker:checkOutsideGround(x, z)
    local mission = g_currentMission
    if mission and mission.accessHandler and mission.accessHandler.canFarmAccessLand and
            not mission.accessHandler:canFarmAccessLand(self.farmId, x, z) then
        return false
    end
    if CpFieldUtil and CpFieldUtil.isOnFieldArea and CpFieldUtil.isOnFieldArea(x, z) and
            CpFieldUtil.getFieldIdAtWorldPosition(x, z) ~= self.fieldId then
        -- the ground of another field (its crop); this field's own ground just outside the boundary is fine (the
        -- detected boundary and the ground do not match to the metre, and the check reads a 1 m square)
        return false
    end
    local terrain = mission and mission.terrainRootNode
    if terrain and getTerrainHeightAtWorldPos then
        local y = getTerrainHeightAtWorldPos(terrain, x, 0, z)
        local water = mission.environmentAreaSystem and mission.environmentAreaSystem.getWaterYAtWorldPosition and
                mission.environmentAreaSystem:getWaterYAtWorldPosition(x, y + 10, z)
        if water and water > y then
            return false
        end
        local b = C.OUTSIDE_SLOPE_BASE
        local yx = getTerrainHeightAtWorldPos(terrain, x + b, 0, z)
        local yz = getTerrainHeightAtWorldPos(terrain, x, 0, z + b)
        if math.abs(yx - y) / b > C.OUTSIDE_MAX_SLOPE or math.abs(yz - y) / b > C.OUTSIDE_MAX_SLOPE then
            return false
        end
        if self:hasObjectNear(x, y, z) then
            return false
        end
    end
    return true
end

--- Any object (tree, building, fence, static object, vehicle, placeable) within half a ground cell plus
--- OUTSIDE_OBJECT_CLEARANCE of the point? The pathfinder's detector and flags, as isSweepClear: the rig itself is
--- not a hit, terrain only with a fill type on it (PathfinderCollisionDetector:_overlapBoxCallback).
function AIDriveStrategyRockPicker:hasObjectNear(x, y, z)
    if not PathfinderCollisionDetector or not CpUtil.createNode then
        return false
    end
    if not self.sweepNode then
        self.sweepNode = CpUtil.createNode('rockPickerSweep', 0, 0, 0)
    end
    self.outsideDetector = self.outsideDetector or
            RockPickerCollision.createDetector(self.vehicle)
    setTranslation(self.sweepNode, x, y, z)
    setRotation(self.sweepNode, 0, 0, 0)
    local half = C.OUTSIDE_GROUND_CELL / 2 + C.OUTSIDE_OBJECT_CLEARANCE
    local box = { width = half, length = half, xOffset = 0, zOffset = 0 }
    local hits = self:findCollidingShapes(self.outsideDetector, box)
    if hits > 0 then
        self:debug('Ground at %.1f/%.1f next to the field: an object within %.1f m (%s)', x, z, half,
                tostring(self.outsideDetector.collidingShapesText))
        -- for the report of what was left over (excludeUnreachable), each ground cell once
        local p = toPure(x, z)
        local size = C.OUTSIDE_GROUND_CELL
        local key = math.floor(p.x / size) .. ':' .. math.floor(p.y / size)
        self.objectsNextToField = self.objectsNextToField or {}
        self.numObjectsNextToField = self.numObjectsNextToField or 0
        if not self.objectsNextToField[key] and self.numObjectsNextToField < C.OBJECT_REPORT_MAX then
            self.objectsNextToField[key] = p
            self.numObjectsNextToField = self.numObjectsNextToField + 1
        end
    end
    return hits > 0
end

--- Is the cell under a known heap disc?
--- Excludes cells out of reach: NEXT_TO_OBJECT those with an object found next to the field within
--- OBJECT_REPORT_REACH (hasObjectNear), UNREACHABLE the others.
---@return number the cells next to an object
function AIDriveStrategyRockPicker:excludeUnreachable(cells)
    local nearObject, other = {}, {}
    local r = C.OBJECT_REPORT_REACH
    for _, c in ipairs(cells) do
        local near = false
        for _, o in pairs(self.objectsNextToField or {}) do
            if G.distance(o, c) <= r then
                near = true
                break
            end
        end
        table.insert(near and nearObject or other, c)
    end
    self.ledger:exclude(nearObject, RockPickerLedger.NEXT_TO_OBJECT)
    self.ledger:exclude(other, RockPickerLedger.UNREACHABLE)
    return #nearObject
end

function AIDriveStrategyRockPicker:isUnderKnownHeap(cell)
    local r = (self.heapRadius or 0) + C.PATH_HEAP_CLEARANCE
    for _, h in ipairs(self:getKnownHeaps()) do
        if G.distance(h, cell) < r + (cell.size or 0) / 2 then
            return true
        end
    end
    return false
end

--- Where the discharge node is now (pure frame), nil if the picker has none.
function AIDriveStrategyRockPicker:getDischargePoint()
    local dischargeNode = self.pickerController.getDischargeNode and self.pickerController:getDischargeNode()
    if dischargeNode and dischargeNode.node then
        local x, _, z = getWorldTranslation(dischargeNode.node)
        return toPure(x, z)
    end
end

--- The pathfinder node check of every path of the job (lane, dump, finish): the CP pathfinder only charges a
--- penalty off any field and checks the tractor's position, so a path could take the rig, with the picker 2.6 m
--- out to the side, well outside this field and over the job's own heaps (in game 2026-12-20: 43 samples up to
--- 9 m outside, the picker over the first heap on the way to the next lane). The validator keeps the whole rig
--- (picker at the node's picker heading) inside the field polygon and off the known heap discs.
---@param goalPoint table pure frame goal of the path
---@param h table goal heading
---@param target table the path target {kind, ...}
---@param fromPose table|nil start of the path, default the tractor now
---@param fromU table|nil heading there
---@return function|nil validator, nil without a measured rig or field
---@return boolean true if the validator keeps the rig in the field
---@return table|nil what the search is and what its node check rejected, for the log of a failure
function AIDriveStrategyRockPicker:createNodeValidator(goalPoint, h, target, fromPose, fromU)
    if not self.rig or not self.field then
        return nil, false, nil
    end
    local pose, u = self:getPose()
    if fromPose then
        pose, u = fromPose, fromU
    end
    local field = self.field
    if not G.areOutlinesInsideField(G.getRigOutlines(self.rig, pose, u, 0), field) then
        -- the rig is not in the field now (started next to it): the field rule would reject the whole start
        self:debug('Path from outside the field: the rig is not kept in the field on this path')
        field = nil
    elseif target.kind == 'finish' and not G.areOutlinesInsideField(G.getRigOutlines(self.rig, goalPoint, h, 0), field) then
        -- the finish position the player chose is off the field: drive there
        self:debug('Finish position off the field: the rig is not kept in the field on this path')
        field = nil
    end
    local heaps = self:getKnownHeaps()
    local heapRadius = (self.heapRadius or 0) + C.PATH_HEAP_CLEARANCE
    local rigLength = G.getRigLength(self.rig)
    -- the heap the rig just dumped lies under the back of the picker: it drives away from it
    local exempt = { { point = pose, radius = rigLength, alongPath = true,
                       heaps = G.getHeapsUnderRig(self.rig, pose, u, heaps, heapRadius) } }
    if target.kind == 'dump' then
        -- a dump at (or one spacing up the line from) an existing heap ends with the picker next to it
        table.insert(exempt, { point = goalPoint, radius = rigLength,
                               heaps = G.getHeapsUnderRig(self.rig, goalPoint, h, heaps, heapRadius) })
    end
    local stats = { calls = 0, outsideField = 0, onHeap = 0 }
    local info = { stats = stats, fieldChecked = field ~= nil, from = pose, fromU = u, goal = goalPoint, h = h,
                   target = target }
    return G.createRigNodeValidator(self.rig, {
        field = field,
        heaps = heaps,
        heapRadius = heapRadius,
        exempt = exempt,
        maxArticulation = math.rad(C.MAX_TRUSTED_ARTICULATION_DEG),
        stats = stats,
    }), field ~= nil, info
end

--- One line per failed search (scatter-1221-c: 21 of 26 searches failed on field 44 and the log said only "no
--- path"): where from and to, the budget, the node check's rejects by cause (outside the field, on a heap; the
--- physics collisions with the picker box moved by its hitch offset are checked before it and not counted here),
--- and whether the rig can turn back where the search started (a U-turn fits to one side).
function AIDriveStrategyRockPicker:logFailedSearch(info, maxIterations, how)
    if not info then
        return
    end
    local target = info.target or {}
    local what = target.kind or '?'
    if target.lane then
        what = string.format('lane %d (%d cells)', target.lane.id, #target.lane.cells)
    end
    local fx, fz = toWorld(info.from)
    local gx, gz = toWorld(info.goal)
    local st = info.stats
    self:info('No path to %s (%s): from %.1f/%.1f heading %.0f to %.1f/%.1f heading %.0f, %.0f m, at most %d ' ..
            'iterations; field rule %s, picker box moved by its hitch offset; node check %d nodes, %d outside the ' ..
            'field, %d on heaps; U-turn room at the start %s', what, how or 'search', fx, fz,
            math.deg(G.toAngle(info.fromU)), gx, gz, math.deg(G.toAngle(info.h)), G.distance(info.from, info.goal),
            maxIterations or 0, info.fieldChecked and 'on' or 'off', st.calls, st.outsideField, st.onHeap,
            G.canTurnBack(self.rig, info.from, info.fromU, self:getPlanningField(), 0) and 'yes' or 'no')
end

--- Drives to a pose; target = {kind, lane | candidate}, the straight part after the goal is appended. In this
--- order (F9, F10): the approach prepared during the last pass, a direct Dubins course when the rig boxes along it
--- are clear and in the field, and only then the pathfinder.
function AIDriveStrategyRockPicker:startPathfinding(goalPoint, h, target)
    self.pathTarget = target
    local pose, u = self:getPose()
    if G.distance(pose, goalPoint) < 1 and G.dot(u, h) > math.cos(math.rad(10)) then
        -- already there
        self:onPathfindingFinished(self.pathfinderController, true, nil)
        return
    end
    local prepared = self.preparedForUse
    self.preparedForUse = nil
    if prepared and target.kind == 'lane' and prepared.lane == target.lane then
        self.stats.preparedHits = self.stats.preparedHits + 1
        self:debug('Prepared approach to lane %d used', target.lane.id)
        target.goal = prepared.goal
        self:onPathfindingFinished(self.pathfinderController, true, prepared.course)
        return
    elseif prepared then
        self:onPreparedDiscarded('the lane changed before the approach')
    end
    local validator, fieldChecked, info = self:createNodeValidator(goalPoint, h, target)
    local course = fieldChecked and self:findDirectCourse(self:getStartState(), goalPoint, h, validator)
    if course then
        self.stats.directDrives = self.stats.directDrives + 1
        self:debug('Direct course to the %s goal', target.kind)
        self:onPathfindingFinished(self.pathfinderController, true, course)
        return
    end
    target.searchGoal, target.searchH = goalPoint, h
    if self:isBoxedIn() and self:startReverseSearch(target) then
        -- no U-turn fits where the rig stands: a forward search fails whatever the goal (scatter-1221-c), so the
        -- search that may reverse runs at once
        return
    end
    self.stats.pathfinderCalls = self.stats.pathfinderCalls + 1
    self.state = self.states.WAITING_FOR_PATHFINDER
    self.pathfinderController:registerListeners(self, self.onPathfindingFinished, nil, self.onPathfindingObstacleAtStart)
    local maxIterations = self:getMaxIterations(target.kind, pose, goalPoint)
    self.searchInfo, self.searchMaxIterations = info, maxIterations
    self.pathfinderController:findPathToGoal(self:createContext(validator, maxIterations), toState3D(goalPoint, h), 0)
end

--- The fallback when the forward search to a lane or to the finish failed: one search that may reverse, with the
--- same node check (the rig in the field, off the heaps) and the long budget. In transit only: the picker is raised
--- on the way to a lane and to the finish, and the tip is closed (getDriveData). Not for a dump approach (the heap
--- is the goal). Needs the tool's reverser node (Degelman: toolReverserDirectionNode aiReverserNode) for
--- Courseplay's AIReverseDriver (AIDriveStrategyCourse.lua:608-615).
---@return boolean true if the search was started
function AIDriveStrategyRockPicker:startReverseSearch(target)
    if not C.ALLOW_REVERSE_FALLBACK or target.reverseSearch or not target.searchGoal or
            (target.kind ~= 'lane' and target.kind ~= 'finish') or not self:hasReverserNode() or
            next(self:getHeapsUnderPicker()) then
        -- on a heap: reversing would push the picker into it
        return false
    end
    local validator, _, info = self:createNodeValidator(target.searchGoal, target.searchH, target)
    if not validator then
        return false
    end
    target.reverseSearch = true
    self.pathTarget = target
    self.stats.pathfinderCalls = self.stats.pathfinderCalls + 1
    self.stats.reverseSearches = (self.stats.reverseSearches or 0) + 1
    self.state = self.states.WAITING_FOR_PATHFINDER
    self.searchInfo, self.searchMaxIterations = info, C.PATH_MAX_ITERATIONS_LONG
    self:debug('Forward search to the %s goal failed, searching again with reversing allowed', target.kind)
    self.pathfinderController:registerListeners(self, self.onPathfindingFinished, nil, self.onPathfindingObstacleAtStart)
    local context = self:createContext(validator, C.PATH_MAX_ITERATIONS_LONG):allowReverse(true)
    self.pathfinderController:findPathToGoal(context, toState3D(target.searchGoal, target.searchH), 0)
    return true
end

--- Does the tool give the node Courseplay's reverse driver steers a trailed tool by?
function AIDriveStrategyRockPicker:hasReverserNode()
    return AIVehicleUtil ~= nil and AIVehicleUtil.getAIToolReverserDirectionNode ~= nil and
            AIVehicleUtil.getAIToolReverserDirectionNode(self.vehicle) ~= nil
end

--- A fallback path: no reverse part longer than MAX_REVERSE_SEGMENT, and forward for at least
--- MIN_FORWARD_AFTER_REVERSE_RIG_LENGTHS rig lengths before the goal (the picker lines up again).
---@return boolean ok
---@return string|nil why not
function AIDriveStrategyRockPicker:isReverseCourseOk(course)
    local n = course:getNumberOfWaypoints()
    local reverseRun, forwardRun = 0, 0
    for ix = 2, n do
        local x1, _, z1 = course:getWaypointPosition(ix - 1)
        local x2, _, z2 = course:getWaypointPosition(ix)
        local d = math.sqrt((x2 - x1) ^ 2 + (z2 - z1) ^ 2)
        if course:isReverseAt(ix) then
            reverseRun = reverseRun + d
            forwardRun = 0
            if reverseRun > C.MAX_REVERSE_SEGMENT then
                return false, string.format('a reverse part is longer than %d m', C.MAX_REVERSE_SEGMENT)
            end
        else
            reverseRun = 0
            forwardRun = forwardRun + d
        end
    end
    local minForward = C.MIN_FORWARD_AFTER_REVERSE_RIG_LENGTHS * G.getRigLength(self.rig)
    if forwardRun < minForward then
        return false, string.format('the last forward part is %.1f m, shorter than %.1f m', forwardRun, minForward)
    end
    return true
end

--- Search budget: the long one for a dump or finish path and for a lane approach farther than
--- PATH_LONG_SEARCH_DISTANCE (scatter-1221-d: a 226 m lane search failed at 2000 iterations).
function AIDriveStrategyRockPicker:getMaxIterations(kind, from, goalPoint)
    if kind == 'lane' and G.distance(from, goalPoint) <= C.PATH_LONG_SEARCH_DISTANCE then
        return C.PATH_MAX_ITERATIONS
    end
    return C.PATH_MAX_ITERATIONS_LONG
end

--- The tractor pose now as the start of a path, with the picker heading (tTrailer) when the picker has a node.
function AIDriveStrategyRockPicker:getStartState()
    local p, u = self:getPose()
    local start = toState3D(p, u)
    local node = self.picker and self.picker.rootNode
    if node and localDirectionToWorld then
        local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
        start.tTrailer = G.toAngle(G.normalize({ x = dx, y = -dz }))
    end
    return start
end

--- A direct course from start to the goal pose (F9): the Dubins path of the pathfinder's own analytic solver,
--- forward only, used when the node check (the whole rig in the field, off the known heaps, at the picker heading
--- the path gives) accepts every point, no obstacle or unknown heap is in the rig boxes along it, and, with
--- "avoid fruit", no fruit is under the tractor. nil otherwise: the pathfinder then finds the way around.
---@param start State3D
---@param validator function node validator of the path (createNodeValidator)
---@return Course|nil
---@param accept function|nil more checks of a candidate's points (makeCheckedCourse)
---@return Course|nil
---@return number|nil length, m
function AIDriveStrategyRockPicker:findDirectCourse(start, goalPoint, h, validator, accept)
    if not validator then
        return nil
    end
    local path, length = PathfinderUtil.findAnalyticPathFromStartToGoal(PathfinderUtil.dubinsSolver, start,
            toState3D(goalPoint, h), self.turningRadius)
    if path and #path >= 2 and length and length < 100000 then
        local points = {}
        for _, n in ipairs(path) do
            table.insert(points, { x = n.x, y = n.y, t = n.t })
        end
        local course, courseLength = self:makeCheckedCourse(start, points, validator, accept)
        if course then
            return course, courseLength
        end
    end
    return self:findManeuverCourse(start, goalPoint, h, validator, accept)
end

--- One Dubins solver per word (DubinsSolver.PathType), nil where the solver is not loaded.
function AIDriveStrategyRockPicker:getWordSolvers()
    if not DubinsSolver or not DubinsSolver.PathType then
        return nil
    end
    if not self.wordSolvers then
        self.wordSolvers = {}
        for word = 1, 6 do
            table.insert(self.wordSolvers, DubinsSolver({ word }))
        end
    end
    return self.wordSolvers
end

--- A forward only manoeuvre to the goal when the shortest Dubins path is not clear (scatter-1221-d: 31 of 33
--- searches failed, nearly all to a goal 6 to 11 m away with the heading reversed, next to the field edge; the
--- shortest path swings out over the edge, the 2000 iteration search finds no loop either). Candidates: every
--- Dubins word direct, and through each via pose of G.getManeuverVias (a U-turn on either side, the goal pulled
--- back), sorted by length; the first MANEUVER_MAX_CHECKS that are not too long are checked like a direct course.
---@return Course|nil
function AIDriveStrategyRockPicker:findManeuverCourse(start, goalPoint, h, validator, accept)
    local solvers = self:getWordSolvers()
    if not solvers or (self.maneuverChecksLeft and self.maneuverChecksLeft <= 0) then
        return nil
    end
    local r = self.turningRadius
    local goal = toState3D(goalPoint, h)
    local function getLegs(q0, q1)
        local legs = {}
        for _, solver in ipairs(solvers) do
            local solution = solver:solve(q0, q1, r)
            local length = solution and solution:getLength(r)
            if length and length < 100000 then
                table.insert(legs, { solution = solution, length = length, from = q0 })
            end
        end
        return legs
    end
    local candidates = {}
    for _, leg in ipairs(getLegs(start, goal)) do
        table.insert(candidates, { leg, length = leg.length })
    end
    for _, via in ipairs(G.getManeuverVias(start, goal, r)) do
        local v = State3D(via.x, via.y, via.t)
        local second = getLegs(v, goal)
        for _, a in ipairs(getLegs(start, v)) do
            for _, b in ipairs(second) do
                table.insert(candidates, { a, b, length = a.length + b.length })
            end
        end
    end
    table.sort(candidates, function(a, b)
        return a.length < b.length
    end)
    local maxLength = C.MANEUVER_MAX_STRETCH * G.distance(start, goalPoint) + 6 * r
    local checks = 0
    for _, c in ipairs(candidates) do
        if c.length > maxLength or checks >= C.MANEUVER_MAX_CHECKS or
                (self.maneuverChecksLeft and self.maneuverChecksLeft <= 0) then
            break
        end
        checks = checks + 1
        if self.maneuverChecksLeft then
            self.maneuverChecksLeft = self.maneuverChecksLeft - 1
        end
        local points = {}
        for i, leg in ipairs(c) do
            for k, n in ipairs(leg.solution:getWaypoints(leg.from, r)) do
                if i == 1 or k > 1 then
                    table.insert(points, { x = n.x, y = n.y, t = n.t })
                end
            end
        end
        local course, courseLength
        if #points >= 2 then
            course, courseLength = self:makeCheckedCourse(start, points, validator, accept)
        end
        if course then
            self:debug('Manoeuvre to the goal: %d legs, %.0f m, candidate %d of %d', #c, c.length, checks,
                    #candidates)
            return course, courseLength
        end
    end
    return nil
end

--- The course along points {x, y, t} from start when the node check accepts every point and the rig boxes along
--- it are clear (findDirectCourse), nil otherwise.
---@return Course|nil
---@param accept function|nil more checks of the points (with tTrailer) before the obstacle sweep
---@return Course|nil
---@return number|nil length, m
function AIDriveStrategyRockPicker:makeCheckedCourse(start, points, validator, accept)
    -- the measured off-axle hitch (simulateTrailer), closer to the real picker heading in a U-turn than the
    -- hitch-at-the-direction-node model (bench E: 12 degrees off in the loop)
    G.simulateTrailer(self.rig, points, start.tTrailer or start.t)
    -- d: the distance along the path, as on the pathfinder's nodes (the heap at the start is exempt only near it)
    local d = 0
    for i, n in ipairs(points) do
        if i > 1 then
            d = d + G.distance(points[i - 1], n)
        end
        n.d = d
        if not validator(n) then
            return nil
        end
    end
    -- rig boxes every sweep step; the heap ground check leaves out the first rig length: the heap just dumped
    -- lies under the picker at the start (the node check knows it and exempts it there)
    local outlines, heapOutlines = {}, {}
    local rigLength = G.getRigLength(self.rig)
    local avoidFruit = self.settings.avoidFruit:getValue() and PathfinderUtil.hasFruit
    local s, nextS = 0, 0
    for i, n in ipairs(points) do
        if i > 1 then
            s = s + G.distance(points[i - 1], n)
        end
        if s >= nextS or i == #points then
            nextS = s + 2 * C.SWEEP_STEP
            local boxes = G.getRigOutlinesWithTrailer(self.rig, n, G.fromAngle(n.t), G.fromAngle(n.tTrailer),
                    C.RIG_BOX_BUFFER)
            for _, o in ipairs(boxes) do
                table.insert(outlines, o)
                if s > rigLength then
                    table.insert(heapOutlines, o)
                end
            end
            if avoidFruit then
                local x, z = toWorld(n)
                if PathfinderUtil.hasFruit(x, z, 5, 3) then
                    return nil
                end
            end
        end
    end
    if accept and not accept(points) then
        return nil
    end
    if not self:isSweepClear(outlines, heapOutlines) then
        return nil
    end
    local waypoints = {}
    for _, n in ipairs(points) do
        table.insert(waypoints, { x = n.x, z = -n.y })
    end
    return Course(self.vehicle, waypoints, true), s
end

function AIDriveStrategyRockPicker:startPathfindingToLane(lane)
    local _, _, TL = RockPickerPlanner.getLanePoses(lane, self.rig, self.leadIn)
    self:debug('Path to lane %d (%d cells, %.0f l)', lane.id, #lane.cells, lane.litres)
    local p, u = self:getPose()
    local approach = self:takeApproach(lane, p, u)
    if approach and not self.preparedForUse then
        -- the manoeuvre the lane choice found (findAnalyticApproach), its goal may have a shorter lead-in
        self.pathTarget = { kind = 'lane', lane = lane, goal = approach.goal }
        self.stats.maneuvers = (self.stats.maneuvers or 0) + 1
        self.stats.directDrives = self.stats.directDrives + 1
        self:debug('Approach to lane %d without a search', lane.id)
        self:onPathfindingFinished(self.pathfinderController, true, approach.course)
        return
    end
    self:startPathfinding(TL, lane.h, { kind = 'lane', lane = lane })
end

--- Appends a straight line from a to b (pure) to the course, creates the course when nil.
---@return Course
---@return number index of the first waypoint of the straight part
function AIDriveStrategyRockPicker:appendStraight(course, a, b)
    local sx, sz = toWorld(a)
    local ex, ez = toWorld(b)
    local straight = Course.createFromTwoWorldPositions(self.vehicle, sx, sz, ex, ez, 0, 0, 0, 2, false)
    if course == nil then
        return straight, 1
    end
    local ix = course:getNumberOfWaypoints() + 1
    course:append(straight)
    return course, ix
end

-- Course:getWaypointPosition returns x, y, z
local function waypointToPure(course, ix)
    local x, _, z = course:getWaypointPosition(ix)
    return toPure(x, z)
end

function AIDriveStrategyRockPicker:onPathfindingFinished(controller, success, course, goalNodeInvalid)
    local target = self.pathTarget
    if not target then
        return
    end
    if self.state == self.states.WAITING_FOR_PATHFINDER then
        self:recordSearch(controller and controller.timeTakenMs or 0, success)
    end
    if not success then
        self.ignoredTrailerAtStart = false
        local how = goalNodeInvalid and 'goal invalid' or nil
        if target.reverseSearch then
            how = (how and how .. ', ' or '') .. 'reversing allowed'
        end
        self:logFailedSearch(self.searchInfo, self.searchMaxIterations, how)
        if not goalNodeInvalid and self:startReverseSearch(target) then
            return
        end
        self:onPathfindingFailedFor(target, goalNodeInvalid)
        return
    end
    self.ignoredTrailerAtStart = false
    if target.kind == 'dump' then
        -- past its sweep and its search: a later rig on this line is waited for afresh
        self.rigBlockedSince['dump:' .. target.candidate.line.key] = nil
    end
    if target.reverseSearch and course and course.adjustForTowedImplements and course.isForwardOnly and
            not course:isForwardOnly() then
        -- as AIDriveStrategyDriveToFieldWorkStart.lua:189 does for a path with reversing and a towed implement
        course:adjustForTowedImplements(2)
    end
    local reverseOk, whyNot = true, nil
    if target.reverseSearch and course then
        reverseOk, whyNot = self:isReverseCourseOk(course)
    end
    if not reverseOk then
        -- a failed search for the job report too (scatter-1221-f: "21 pathfinder calls (0 failed)", all rejected)
        self.stats.pathfinderFailures = self.stats.pathfinderFailures + 1
        self.stats.reversePathsRejected = (self.stats.reversePathsRejected or 0) + 1
        self:info('Path with reversing to the %s goal rejected: %s', target.kind, whyNot)
        self:onPathfindingFailedFor(target, false)
        return
    end
    if course and course.isForwardOnly and not course:isForwardOnly() then
        -- E-guard: reversing only in transit, the picker raised and its tip closed (getDriveData checks again)
        self.stats.reverseCourses = (self.stats.reverseCourses or 0) + 1
        self.isLowered = false
        self:raiseImplements()
    end
    if target.kind == 'lane' then
        self.recovery:onPathFound()
        self.failedSearchesInRow = 0
        local lane = target.lane
        local _, TE, TL = RockPickerPlanner.getLanePoses(lane, self.rig, self.leadIn)
        self.course, self.laneStartIx = self:appendStraight(course, target.goal or TL, TE)
        self.currentLane = lane
        -- the pick cycle stops here to lower the picker (startStationaryLowering)
        self.leadInStart = target.goal or TL
        self:startTargetRecord(lane, course)
        local hop = self.loweredHop
        if hop and hop.lane == lane and (course == nil or course == hop.course) then
            -- the approach checked at the last lane end (canKeepLoweredTo): the picker stays lowered on it
            self.isLowered = true
        else
            if hop then
                self:endLoweredHop('the approach changed')
            end
            self.isLowered = false
        end
        self:startCourse(self.course, 1)
        self.state = self.states.DRIVING_TO_LANE
    elseif target.kind == 'dump' then
        self.dumpRecovery:onPathFound()
        local candidate = target.candidate
        self.course, self.approachStartIx = self:appendStraight(course, candidate.approachStart, candidate.T)
        self.dumpCandidate = candidate
        self:startCourse(self.course, 1)
        self.state = self.states.DRIVING_TO_DUMP
    elseif target.kind == 'finish' then
        if target.tail then
            local a = course and waypointToPure(course, course:getNumberOfWaypoints()) or target.goal
            self.course = self:appendStraight(course, a, target.tail)
        elseif course then
            self.course = course
        else
            -- already at the finish position
            self:finish()
            return
        end
        self:startCourse(self.course, 1)
        self.state = self.states.DRIVING_TO_FINISH
    end
end

--- Search duration for the job log (F10): the worst one is the longest stand still (the search runs over
--- several updates, about 100 iterations each, while the rig waits).
function AIDriveStrategyRockPicker:recordSearch(ms, success)
    ms = ms or 0
    self.stats.searchMsTotal = self.stats.searchMsTotal + ms
    self.stats.searchMsMax = math.max(self.stats.searchMsMax, ms)
    if not success then
        self.stats.pathfinderFailures = self.stats.pathfinderFailures + 1
    end
    self:debug('Search %s after %d ms', success and 'found a path' or 'failed', ms)
end

--- Failed tries per lane (scatter-1221-b): a path that is not found, or a lane whose sweep is blocked, is a try
--- of the lane's cell set. Counted on the set of cell keys, not on the lane object: the reversed lane is a new
--- object with the same cells. With flags on the objects a lane near the parked tractor of run scatter-1221-b went
--- back and forth between "no path, try the other end" and "sweep blocked, try the other end" for 27 minutes
--- (4574 failed searches, the job never ended). Clipped or re-headed lanes have other cell sets, each with its own
--- count; every such lane is smaller or one of a fixed few headings, so this ends.
local function getCellSetKey(lane)
    if lane.cellSetKey then
        return lane.cellSetKey
    end
    local keys = {}
    for _, c in ipairs(lane.cells) do
        table.insert(keys, c.key)
    end
    table.sort(keys)
    lane.cellSetKey = table.concat(keys, ',')
    return lane.cellSetKey
end

function AIDriveStrategyRockPicker:getCellSetKey(lane)
    return getCellSetKey(lane)
end

--- Tries of a lane's cells before they are left over.
function AIDriveStrategyRockPicker:getMaxTries(lane)
    return lane.isCluster and C.MAX_TRIES_PER_CLUSTER or C.MAX_TRIES_PER_CELL
end

---@return number tries of the lane's cell set, this one included
function AIDriveStrategyRockPicker:countFailedTry(lane)
    local key = getCellSetKey(lane)
    local n = (self.laneTries[key] or 0) + 1
    self.laneTries[key] = n
    return n
end

--- After the last try of a lane its cells are left over as blocked, except those another planned lane also covers
--- (overlapping lanes of a patch): they stay for that lane.
---@return number cells left over
function AIDriveStrategyRockPicker:leaveOverTriedCells(lane)
    if (self.laneTries[getCellSetKey(lane)] or 0) < self:getMaxTries(lane) then
        return 0
    end
    local inOther = {}
    for _, l in ipairs(self.lanes) do
        if l ~= lane then
            for _, c in ipairs(l.cells) do
                inOther[c.key] = true
            end
        end
    end
    local left = {}
    for _, c in ipairs(lane.cells) do
        if not inOther[c.key] and self.ledger:isPlannable(c) then
            table.insert(left, c)
        end
    end
    self:removeLane(lane)
    if #left > 0 then
        self.ledger:exclude(left, RockPickerLedger.BLOCKED)
        local x, z = toWorld(left[1])
        self:info('Lane %d: %d cells near %.0f/%.0f not reached in %d tries, left over', lane.id, #left, x, z,
                self:getMaxTries(lane))
    end
    return 1
end

--- A lane the pathfinder can not reach from this end (its goal is invalid, or no path: the approach to the lead-in
--- is blocked, for instance by a heap between the patch and the field edge) is driven from the other end, on the
--- first try of its cells only.
---@return boolean true if the reversed lane replaces it
function AIDriveStrategyRockPicker:tryLaneFromTheOtherEnd(lane, goalNodeInvalid)
    local fitted, dropped = self:fitReversed(lane, true)
    if not fitted then
        return false
    end
    self:debug('No path to lane %d (goal %s), trying it from the other end as lane %d (%d of %d cells)', lane.id,
            goalNodeInvalid and 'invalid' or 'valid', fitted.id, #fitted.cells, #lane.cells)
    -- the lane choice must not turn it back to the end that just failed
    fitted.directionFixed = true
    local newLanes = { fitted }
    if #dropped > 0 then
        -- the cells that do not fit the other way stay in a lane the planned way (they fit that way), with tries of
        -- their own; before they were left over as blocked (part of the 32 m2 "blocked" on field 42 of
        -- scatter-1221-d, cells no search had failed for)
        local isDropped = {}
        for _, c in ipairs(dropped) do
            isDropped[c.key] = true
        end
        for _, part in ipairs(RockPickerPlanner.filterLane(lane, function(c)
            return isDropped[c.key]
        end)) do
            part.directionFixed = true
            table.insert(newLanes, part)
        end
    end
    self:replaceLane(lane, newLanes)
    return true
end

--- The rig can not turn back where it stands (no U-turn fits to either side in the field): every search from here
--- fails whatever the goal.
function AIDriveStrategyRockPicker:isBoxedIn()
    local p, u = self:getPose()
    local field = self:getPlanningField()
    local under = self:getHeapsUnderPicker()
    if next(under) then
        -- the heap just dumped lies under the picker: the rig drives forward off it
        local others = {}
        for _, h in ipairs(self:getKnownHeaps()) do
            if not under[h] then
                table.insert(others, h)
            end
        end
        field = G.addHeapIslands(self.field, others, (self.heapRadius or 0) + C.PATH_HEAP_CLEARANCE)
    end
    return not G.canTurnBack(self.rig, p, u, field, 0)
end

--- The known heaps (set) the picker stands on, the rig straight.
function AIDriveStrategyRockPicker:getHeapsUnderPicker()
    local p, u = self:getPose()
    return G.getHeapsUnderRig({ boxes = { self.rig.boxes[#self.rig.boxes] } }, p, u, self:getKnownHeaps(),
            (self.heapRadius or 0) + C.PATH_HEAP_CLEARANCE)
end

--- Is a planned lane left whose cells have not had a failed try yet, or a cluster with tries left and a heading
--- whose search has not failed yet (a reachable heading may be left: its lanes are not given up)?
function AIDriveStrategyRockPicker:hasUntriedLane()
    local p, u
    for _, l in ipairs(self.lanes) do
        local tries = self.laneTries[getCellSetKey(l)] or 0
        if tries == 0 then
            return true
        end
        if l.isCluster and tries < self:getMaxTries(l) then
            if not p then
                p, u = self:getPose()
            end
            if #self:getOpenSweeps(l, p, u) > 0 then
                return true
            end
        end
    end
    return false
end

--- m to back straight out from here to a pose where a U-turn fits, the swept rig in the field and clear; nil when
--- the rig can not reverse (no reverser node) or no such pose is within BACK_OUT_MAX_LENGTH.
function AIDriveStrategyRockPicker:findBackOutLength()
    if not self.rig or not self.rig.canReverseOut then
        return nil
    end
    local p, u = self:getPose()
    local field = self:getPlanningField()
    for d = C.BACK_OUT_STEP, C.BACK_OUT_MAX_LENGTH, C.BACK_OUT_STEP do
        local T = G.offset(p, u, -d, 0)
        local swept = G.getSweptRigOutlines(self.rig, T, u, d, C.RIG_BOX_BUFFER)
        if not G.areOutlinesInsideField(swept, field) or not self:isSweepClear(swept) then
            return nil
        end
        if G.canTurnBack(self.rig, T, u, field, 0) then
            return d
        end
    end
    return nil
end

--- A search failed where the rig can not turn back: the failure is the pose's, not the lane's. Back out (picker
--- raised) and search again, the lane's try not counted. False when the rig can not back out.
function AIDriveStrategyRockPicker:startBackingOut()
    if (self.backOutsInRow or 0) >= C.MAX_BACK_OUTS_IN_ROW or not self:isBoxedIn() then
        return false
    end
    local d = self:findBackOutLength()
    if not d then
        return false
    end
    self.backOutsInRow = (self.backOutsInRow or 0) + 1
    self:info('No room to turn back here: backing out %d m, then searching again', d)
    if self.isLowered then
        self:raiseImplements()
        self.isLowered = false
    end
    self:discardPrepared()
    self.failedSearchesInRow = 0
    self.failedEnds = {}
    self.course = Course.createStraightReverseCourse(self.vehicle, d)
    self:startCourse(self.course, 1)
    self.state = self.states.REVERSING_OUT
    return true
end

--- Nothing was reached in MAX_FAILED_SEARCHES_IN_ROW searches and either the rig can not turn back where it stands
--- or every lane left has had a failed try: the rest is out of reach from here. The job finishes with the leftover
--- report instead of stopping with an error or searching on for ever. While lanes not tried yet are left and the
--- rig can turn, the search goes on (each lane has at most MAX_TRIES_PER_CELL tries): on field 42 like scatter a
--- cluster of unreachable lanes next to the rig ended the job with reachable lanes never tried.
function AIDriveStrategyRockPicker:giveUpTheRest()
    local cells = {}
    for _, l in ipairs(self.lanes) do
        for _, c in ipairs(l.cells) do
            if self.ledger:isPlannable(c) then
                table.insert(cells, c)
            end
        end
    end
    self:excludeUnreachable(cells)
    local p = self:getPose()
    local x, z = toWorld(p)
    self:info('No lane reached in %d searches in a row, %d cells left over as out of reach (rig at %.1f/%.1f, %s)',
            self.failedSearchesInRow, #cells, x, z, self:isBoxedIn() and 'no room to turn back there' or
            'every lane tried')
    self.lanes = {}
    self.replannedWithoutProgress = true
    self:startFinishing()
end

function AIDriveStrategyRockPicker:onPathfindingFailedFor(target, goalNodeInvalid)
    if target.kind == 'lane' then
        local lane = target.lane
        self.lockTable:releaseCells(self)
        if self:startBackingOut() then
            return
        end
        if next(self:getHeapsUnderPicker()) and self:startMovingForward('No path from the heap just dumped') then
            -- no search reverses from a heap: off it first, the lane's try not counted
            return
        end
        local _, _, TL = RockPickerPlanner.getLanePoses(lane, self.rig, self.leadIn)
        if self:isOtherRigNear(TL) and self:waitForOtherRig(lane, 'no path with another rig near') then
            -- the other picker is in the way (ab-1220-j second job: 610 of 620 searches failed): not a try
            self:info('No path to lane %d with another working rig near, the lane waits', lane.id)
            self.state = self.states.SELECTING_LANE
            return
        end
        self.failedSearchesInRow = self.failedSearchesInRow + 1
        local tries = self:countFailedTry(lane)
        local key = getCellSetKey(lane)
        self.failedEnds[key] = self.failedEnds[key] or {}
        self.failedEnds[key][getDirectionKey(lane.h)] = true
        local otherEndFailed = self.failedEnds[key][getDirectionKey(G.scale(lane.h, -1))]
        if self.failedSearchesInRow >= C.MAX_FAILED_SEARCHES_IN_ROW and (self:isBoxedIn() or not self:hasUntriedLane()) then
            self:giveUpTheRest()
            return
        end
        if lane.isCluster then
            -- the cluster stays with its other headings (the next choice may take it again from another side)
            local p, u = self:getPose()
            local open = #self:getOpenSweeps(lane, p, u)
            if tries < self:getMaxTries(lane) and open > 0 then
                self:debug('No path to lane %d (cluster, goal %s), %d other headings left', lane.id,
                        goalNodeInvalid and 'invalid' or 'valid', open)
                self.state = self.states.SELECTING_LANE
                return
            elseif open == 0 then
                -- every heading failed: left over now, never dropped without a report
                self.laneTries[getCellSetKey(lane)] = self:getMaxTries(lane)
            end
        elseif tries < C.MAX_TRIES_PER_CELL and not otherEndFailed and self:tryLaneFromTheOtherEnd(lane, goalNodeInvalid) then
            self.state = self.states.SELECTING_LANE
            return
        end
        -- the next stone is chosen; this one waits for the next round or is left over after its last try
        self.skipLanes[lane.id] = true
        self:leaveOverTriedCells(lane)
        local action = self.recovery:onPathfinderFailed()
        self:debug('No path to lane %d (%d tries, %d failed searches in a row): %s', lane.id, tries,
                self.failedSearchesInRow, action)
        if action == RockPickerRecovery.RESCAN then
            self.skipLanes = {}
            self:startRescan()
        else
            -- never a stop for one stone (scatter-1221-b part B stopped after 17 failed searches with stones
            -- left that were not tried): the bounds are the tries per cell and the searches in a row
            self.state = self.states.SELECTING_LANE
        end
    elseif target.kind == 'dump' then
        self.lockTable:releaseDumpSite(self)
        local candidate = target.candidate
        if (self:isOtherRigNear() or self:isOtherRigNear(candidate.approachStart)) and
                self:waitForRigAtDump(candidate) then
            self.state = self.states.SELECTING_DUMP
            return
        end
        if self:startBackingOut() then
            self.dumpAfterReverse = candidate
            return
        end
        self.dumpSites:markLineFailed(candidate)
        local action = self.dumpRecovery:onPathfinderFailed()
        self:debug('No path to the dump line %s: %s', target.candidate.line.key, action)
        if action == RockPickerRecovery.STOP then
            self.vehicle:stopCurrentAIJob(AIMessageCpErrorNoPathFound.new())
        else
            self.nextDumpCandidate = nil
            self.state = self.states.SELECTING_DUMP
        end
    else
        self:finish()
    end
end

--- A short straight move forward, once until a lane or a dump is done, the swept rig in the field and clear.
---@return boolean true if the move was started
function AIDriveStrategyRockPicker:startMovingForward(why)
    if self.movedForward then
        return false
    end
    local pose, u = self:getPose()
    local outlines = G.getSweptRigOutlines(self.rig, pose, u, C.START_FORWARD_MOVE, C.RIG_BOX_BUFFER)
    -- heaps count only ahead of the rig: the one it just dumped lies under its back and it drives away from it
    local b = G.getRigBounds(self.rig)
    local ahead = { G.makeBox(pose, u, b.front, b.front + C.START_FORWARD_MOVE + C.RIG_BOX_BUFFER,
            b.right - C.RIG_BOX_BUFFER, b.left + C.RIG_BOX_BUFFER) }
    if not G.areOutlinesInsideField(outlines, self.field) or not self:isSweepClear(outlines, ahead) then
        return false
    end
    self.movedForward = true
    self:debug('%s, moving forward %d m', why, C.START_FORWARD_MOVE)
    self.course = Course.createStraightForwardCourse(self.vehicle, C.START_FORWARD_MOVE)
    self:startCourse(self.course, 1)
    self.state = self.states.MOVING_FORWARD
    return true
end

--- Obstacle right at the start (E12): a short straight forward move if clear, otherwise stop.
function AIDriveStrategyRockPicker:onPathfindingObstacleAtStart(controller, lastContext, maxDistance, trailerCollisionsOnly)
    self:recordSearch(controller and controller.timeTakenMs or 0, false)
    if trailerCollisionsOnly and not self.ignoredTrailerAtStart then
        -- the picker right next to the heap it just dumped
        self.ignoredTrailerAtStart = true
        self:debug('Obstacle at start, picker only: retry ignoring it near the start')
        lastContext:ignoreTrailerAtStartRange(1.5 * self.turningRadius)
        controller:retry(lastContext)
        return
    end
    self.ignoredTrailerAtStart = false
    if self.pathTarget and self.pathTarget.kind == 'lane' then
        -- the lane is selected again after the move
        self.lockTable:releaseCells(self)
    end
    if self:startMovingForward('Obstacle at start') then
        return
    elseif self.pathTarget and self.pathTarget.kind == 'finish' then
        -- the drive to the finish position is optional, as on a failed path to it: the work is done
        self:info('Obstacle at start on the way to the finish position, finishing here')
        self:finish()
    elseif self.pathTarget and self.pathTarget.kind == 'lane' and (self:isOtherRigNear()) and
            self:waitForOtherRig(self.pathTarget.lane, 'obstacle at the start next to another rig') then
        -- the other picker next to this one (ab-1220-i second job): not a failed try of the lane
        self:info('Obstacle at start next to another working rig, lane %d waits', self.pathTarget.lane.id)
        self.state = self.states.SELECTING_LANE
    elseif self.pathTarget and self.pathTarget.kind == 'lane' then
        -- a failed approach to this lane, not the end of the job (scatter-1221-a part B stopped here)
        self:info('Obstacle at start and no room to move forward, trying another lane')
        self:onPathfindingFailedFor(self.pathTarget, false)
    else
        self:info('Obstacle at start and no room to move forward')
        self.vehicle:stopCurrentAIJob(AIMessageCpErrorNoPathFound.new())
    end
end

------------------------------------------------------------------------------------------------------------------------
--- Driving a lane (C8, D10, E6)
------------------------------------------------------------------------------------------------------------------------
--- Position of the work-area centre along the current lane, from the work area nodes.
function AIDriveStrategyRockPicker:getWorkCentreAlongLane(lane)
    local areas = self.pickerController:getWorkAreas()
    local sx, sz, n = 0, 0, 0
    for _, workArea in ipairs(areas) do
        local wx, _, wz = getWorldTranslation(workArea.width)
        local hx, _, hz = getWorldTranslation(workArea.height)
        sx, sz, n = sx + (wx + hx) / 2, sz + (wz + hz) / 2, n + 1
    end
    if n == 0 then
        return -math.huge
    end
    return G.dot(G.sub(toPure(sx / n, sz / n), lane.start), lane.h)
end

--- Number of cells the work area has passed completely.
local function getNumberOfCoveredCells(lane, s)
    local e = RockPickerPlanner.getProjectedHalfExtent(lane.size, lane.h)
    local n = 0
    for i = 1, #lane.cells do
        if lane.s[i] + e - lane.sStart <= s + 1e-6 then
            n = i
        end
    end
    return n
end

--- The picker's own speed limit, km/h, math.huge if none: the engine's raw limit (vehicle.base.speedLimit#value,
--- Vehicle.lua:829 and getRawSpeedLimit at :2873; the Degelman rockPicker.xml line 34 has 15). Read whether the
--- picker is lowered or not: getSpeedLimit(true) only counts it while it works.
function AIDriveStrategyRockPicker:getPickerSpeedLimit()
    local picker = self.picker
    local limit = picker and (picker.getRawSpeedLimit and picker:getRawSpeedLimit() or picker.speedLimit)
    if type(limit) == 'number' and limit > 0 then
        return limit
    end
    return math.huge
end

local function getJobParameterValue(jobParameters, name, default)
    local p = jobParameters and jobParameters[name]
    local v = p and p.getValue and p:getValue()
    return type(v) == 'number' and v or default
end

--- The job's "Rocks to pick": large only leaves the small stones, those a roller presses into the ground
--- (RockPickerConstants.ROCK_SIZE_LARGE).
function AIDriveStrategyRockPicker:isLargeRocksOnly()
    return getJobParameterValue(self.jobParameters, 'rockSize', C.ROCK_SIZE_ALL) == C.ROCK_SIZE_LARGE
end

--- km/h on the passes, the lead-ins and the short manoeuvres between stones: the job's picking speed, never above
--- the picker's speed limit.
function AIDriveStrategyRockPicker:getPickingSpeed()
    return math.min(getJobParameterValue(self.jobParameters, 'pickingSpeed', C.DEFAULT_PICKING_SPEED),
            self:getPickerSpeedLimit())
end

--- km/h at most in the field to a far lane, the dump and the finish: the job's field transit speed, never above the
--- vehicle's field speed setting or the picker's speed limit.
function AIDriveStrategyRockPicker:getFieldTransitSpeed()
    return math.min(getJobParameterValue(self.jobParameters, 'fieldTransitSpeed', C.DEFAULT_FIELD_TRANSIT_SPEED),
            self.settings.fieldSpeed:getValue(), self:getPickerSpeedLimit())
end

--- On the way to a lane: the whole approach when it is a short manoeuvre (SHORT_MANEUVER_LENGTH), else its last
--- PICKING_SPEED_APPROACH_DISTANCE before the lead-in, is driven at the picking speed.
function AIDriveStrategyRockPicker:isNearTheLeadIn()
    local course, leadInIx = self.course, self.laneStartIx
    if not course or not leadInIx or leadInIx > course:getNumberOfWaypoints() then
        return false
    end
    local ix = math.min(self.ppc:getCurrentWaypointIx(), leadInIx)
    return course:getDistanceFromFirstWaypoint(leadInIx) <= C.SHORT_MANEUVER_LENGTH or
            course:getDistanceBetweenWaypoints(ix, leadInIx) <= C.PICKING_SPEED_APPROACH_DISTANCE
end

--- s from the lowering command to the picker at work: the fold-middle animation from the middle to the turn-on end
--- (Foldable.lua:314 foldMiddleAnimTime, :360 maxFoldAnimDuration in ms, :552 speedScale; the Degelman: 0.3125 x
--- 3200 ms = 1.0 s), else DEFAULT_LOWERING_TIME.
function AIDriveStrategyRockPicker:getPickerLoweringTime()
    local spec = self.picker and self.picker.spec_foldable
    local middle, duration = spec and spec.foldMiddleAnimTime, spec and spec.maxFoldAnimDuration
    if type(middle) == 'number' and type(duration) == 'number' and duration > 1 then
        local part = spec.foldingParts and spec.foldingParts[1]
        local speedScale = part and part.speedScale or 1
        -- the lowered end is fold time 0 when turnOnFoldDirection < 0, else 1 (Foldable.lua:294-298: the Degelman
        -- startMoveDirection 1 gives -1)
        local span = (spec.turnOnFoldDirection or -1) < 0 and middle or 1 - middle
        local t = span * duration / 1000 / math.max(speedScale, 0.01)
        if t > 0 and t < 30 then
            return t
        end
    end
    return C.DEFAULT_LOWERING_TIME
end

--- m the rig drives at speedKmh from the lowering command until the picker works, plus LOWER_BEFORE_FIRST_CELL:
--- the work-area centre is this far before the first stone cell when the picker is lowered.
function AIDriveStrategyRockPicker:getLoweringDistance(speedKmh)
    local t = (self.loweringTime or C.DEFAULT_LOWERING_TIME) + C.LOWERING_TIME_MARGIN
    return math.max(0, speedKmh or 0) / 3.6 * t + C.LOWER_BEFORE_FIRST_CELL
end

--- km/h, the rig's speed now (0 when the vehicle cannot tell).
function AIDriveStrategyRockPicker:getCurrentSpeed()
    local v = self.vehicle.getLastSpeed and self.vehicle:getLastSpeed()
    return type(v) == 'number' and v or 0
end

function AIDriveStrategyRockPicker:updatePass()
    local lane = self.currentLane
    local onLane = self.ppc:getCurrentWaypointIx() >= (self.laneStartIx or 1)
    if onLane or self.isLowered or self:isNearTheLeadIn() then
        -- the pass, its lead-in and the short manoeuvres between stones
        self:setMaxSpeed(self:getPickingSpeed())
    else
        self:setMaxSpeed(self:getFieldTransitSpeed())
    end
    if not lane then
        return
    end
    if not RockPickerDischargeMonitor.isSafeToMove(self.pickerController:getDischargeObservation()) then
        -- the tip was opened (by the player or another mod): never lower with it open (E8). getDriveData
        -- holds the rig and closes the tip.
        return
    end
    local s = self:getWorkCentreAlongLane(lane)
    if self.loweredHop and onLane then
        -- the lowered approach from the last lane (canKeepLoweredTo) has reached this lane
        self.loweredHop = nil
        self.state = self.states.PICKING
    end
    if not self.isLowered then
        if onLane and self:isAtTheLeadInPoint(lane) then
            if RockPickerHopper.isFullDuringPass(self.pickerController:getFreeCapacity(), self.pickerController:getCapacity()) then
                self:endPassEarly('full')
                return
            end
            self:startStationaryLowering(lane, s)
        end
    else
        self.lastWorkS = s
        self:updateFillWatch(lane, s)
        -- D10: at 1 percent free the pass ends at once, the picker must not pick (and destroy) stones while full
        if RockPickerHopper.isFullDuringPass(self.pickerController:getFreeCapacity(), self.pickerController:getCapacity()) then
            self:endPassEarly('full')
            return
        end
        self:updateLookahead()
    end
end

------------------------------------------------------------------------------------------------------------------------
--- Approach to the next lane prepared during a pass (F10)
------------------------------------------------------------------------------------------------------------------------
--- While the picker is lowered on a lane (driving straight, not in a blocked wait): once per pass the next lane is
--- chosen from the pose at this lane's end and its approach is prepared, a direct course if it is clear, else one
--- pathfinder search that runs over the next updates (time sliced by the pathfinder itself). Nothing when the
--- hopper will need a dump first.
function AIDriveStrategyRockPicker:updateLookahead()
    if C.LOOKAHEAD_LANES < 1 then
        return
    end
    if self.prepareSearch then
        self:updatePrepareSearch()
        return
    end
    local lane = self.currentLane
    if self.prepared or self.lookaheadLane == lane or (self.blockCooldownMs or 0) > 0 or (lane and lane.reverseOut) then
        -- a sweep that reverses out ends elsewhere: nothing to prepare from its end
        return
    end
    self.lookaheadLane = lane
    local _, TE = RockPickerPlanner.getLanePoses(lane, self.rig, self.leadIn)
    local nextLane = self:chooseLane(TE, lane.h, lane)
    if not nextLane then
        return
    end
    local free = self.pickerController:getFreeCapacity() - (lane.litres or 0)
    if RockPickerHopper.getDecisionBeforeLane(free, self.pickerController:getCapacity(), nextLane.litres) ~=
            RockPickerHopper.DRIVE then
        return
    end
    local _, _, TL = RockPickerPlanner.getLanePoses(nextLane, self.rig, self.leadIn)
    local target = { kind = 'lane', lane = nextLane }
    local validator, fieldChecked, info = self:createNodeValidator(TL, nextLane.h, target, TE, lane.h)
    local start = toState3D(TE, lane.h)
    local approach = self:takeApproach(nextLane, TE, lane.h)
    local course = not approach and fieldChecked and self:findDirectCourse(start, TL, nextLane.h, validator)
    if approach then
        self:setPrepared(nextLane, approach.course, TE, lane.h, 'manoeuvre', approach.goal)
    elseif course then
        self:setPrepared(nextLane, course, TE, lane.h, 'direct')
    elseif validator then
        -- one search from the lane end, resumed on every update until it is done
        local maxIterations = self:getMaxIterations('lane', TE, TL)
        local context = self:createContext(validator, maxIterations)
        local constraints = PathfinderConstraints(context)
        local pathfinder, result = PathfinderUtil.startPathfinding(self.vehicle, start, toState3D(TL, nextLane.h),
                constraints, false, nil, maxIterations)
        self.stats.pathfinderCalls = self.stats.pathfinderCalls + 1
        self.prepareSearch = { pathfinder = pathfinder, lane = nextLane, from = TE, u = lane.h, startedAt = g_time,
                               info = info, maxIterations = maxIterations }
        self:debug('Preparing the approach to lane %d with a search from the end of lane %d', nextLane.id, lane.id)
        self:onPrepareSearchResult(result)
    end
end

function AIDriveStrategyRockPicker:updatePrepareSearch()
    self:onPrepareSearchResult(self.prepareSearch.pathfinder:resume())
end

function AIDriveStrategyRockPicker:onPrepareSearchResult(result)
    local search = self.prepareSearch
    if not search or not result or not result.done then
        return
    end
    self.prepareSearch = nil
    local ms = g_time - search.startedAt
    if result.path and #result.path > 2 then
        self:recordSearch(ms, true)
        local waypoints = {}
        for _, n in ipairs(result.path) do
            table.insert(waypoints, { x = n.x, z = -n.y })
        end
        self:setPrepared(search.lane, Course(self.vehicle, waypoints, true), search.from, search.u, 'search')
    else
        -- the target goes on the retry list: the next lane is chosen at the lane end, not this one again (F10)
        self:recordSearch(ms, false)
        self:logFailedSearch(search.info, search.maxIterations, 'prepared from the end of this lane')
        self.retryLanes[search.lane.id] = true
        self:debug('No path to lane %d from the end of this lane, it waits for a later round', search.lane.id)
    end
end

---@param goal table|nil the end of the course when it is not the lane's lead-in start (a shorter lead-in)
function AIDriveStrategyRockPicker:setPrepared(lane, course, from, u, how, goal)
    self.prepared = { lane = lane, course = course, from = from, u = u, numHeaps = #self:getKnownHeaps(),
                      numDumpTrips = self.numDumpTrips, goal = goal }
    self:debug('Approach to lane %d prepared (%s)', lane.id, how)
end

function AIDriveStrategyRockPicker:onPreparedDiscarded(reason)
    self.stats.preparedDiscards = self.stats.preparedDiscards + 1
    self:debug('Prepared approach discarded: %s', reason)
end

--- Drops a prepared approach and stops a search for one.
function AIDriveStrategyRockPicker:discardPrepared(reason)
    if self.prepared or self.preparedForUse then
        self:onPreparedDiscarded(reason or 'not used')
    end
    self.prepared = nil
    self.preparedForUse = nil
    if self.prepareSearch then
        self:debug('Search for the next approach stopped')
        self.prepareSearch = nil
    end
end

--- The prepared lane if its approach still holds (F10): the lane is still planned and every cell still holds
--- stones, no heap was added and no dump trip came in between, the rig stands where the approach starts, and no
--- other picker locks the cells. Anything else discards it, the lane is then chosen and planned now.
---@return table|nil lane
function AIDriveStrategyRockPicker:takePreparedLane()
    local prepared = self.prepared
    self.prepared = nil
    self.preparedForUse = nil
    if self.prepareSearch then
        -- the pass was shorter than the search: the lane is planned now
        self.prepareSearch = nil
        self:onPreparedDiscarded('the search was not done at the lane end')
    end
    if not prepared then
        return nil
    end
    local lane, reason = prepared.lane, nil
    local planned = false
    for _, l in ipairs(self.lanes) do
        if l == lane then
            planned = true
            break
        end
    end
    local p, u = self:getPose()
    if not planned then
        reason = 'the lane is no longer planned'
    elseif #self:getKnownHeaps() ~= prepared.numHeaps then
        reason = 'a heap was added'
    elseif self.numDumpTrips ~= prepared.numDumpTrips then
        reason = 'a dump trip came in between'
    elseif G.distance(p, prepared.from) > C.PREPARED_POSE_TOLERANCE or
            G.getHeadingChange(u, prepared.u) > math.rad(C.PREPARED_HEADING_TOLERANCE_DEG) then
        reason = string.format('the rig is %.1f m from where the approach starts', G.distance(p, prepared.from))
    elseif self.skipLanes[lane.id] or self.lockTable:isLockedByOther(self, lane.cells) then
        reason = 'the lane is skipped or locked'
    else
        for _, c in ipairs(lane.cells) do
            if not isStillOccupied(self.ledger, c) then
                reason = 'cells of the lane were picked meanwhile'
                break
            end
        end
    end
    if reason then
        self:onPreparedDiscarded(reason)
        return nil
    end
    self.preparedForUse = prepared
    return lane
end

--- Ends a pass before the lane end: the covered cells got a pass, the rest is "not covered".
---@param reason string 'full', 'blocked' or 'not lowered'
---@return table|nil the rest of the lane, back in the plan
function AIDriveStrategyRockPicker:endPassEarly(reason)
    local lane = self.currentLane
    -- the pass did not end at the lane end: the prepared approach does not start where the rig is
    self:discardPrepared('the pass ended early (' .. reason .. ')')
    if self.isLowered then
        self:raiseImplements()
        self.isLowered = false
    end
    local numCovered = 0
    if lane and self.lastWorkS then
        numCovered = getNumberOfCoveredCells(lane, self.lastWorkS)
    end
    self:debug('Pass on lane %d ended early (%s) after %d of %d cells', lane and lane.id or -1, reason, numCovered,
            lane and #lane.cells or 0)
    local rest
    if lane then
        self:finishLaneBookKeeping(lane, numCovered)
        if numCovered < #lane.cells then
            rest = self:getRestOfLane(lane, numCovered + 1)
            local failedPasses = (lane.failedPasses or 0) + (numCovered == 0 and 1 or 0)
            -- every heading of a rebuilt sweep: the next choice may take another one
            for _, s in ipairs(rest.variants or { rest }) do
                s.failedPasses = failedPasses
            end
            if rest.failedPasses >= C.BLACKLIST_PASSES then
                self:info('Lane %d failed %d times, cells left over', lane.id, rest.failedPasses)
                self.ledger:exclude(rest.cells, RockPickerLedger.BLOCKED)
                rest = nil
            else
                table.insert(self.lanes, rest)
            end
        end
    end
    self.lockTable:releaseCells(self)
    self.currentLane = nil
    self.lastWorkS = nil
    if reason == 'full' and RockPickerHopper.hasSomethingToDump(self.pickerController:getFillLevel()) then
        self:startDump()
    elseif reason ~= 'blocked' then
        self.state = self.states.SELECTING_LANE
    end
    return rest
end

--- Pass counts, rescan of the lane's cells, lane removed from the plan.
function AIDriveStrategyRockPicker:finishLaneBookKeeping(lane, numCovered)
    self.ledger:recordPass(lane, numCovered)
    -- the lane's cells and every other cell with stones the work width passed over (F9): a pass collects the
    -- stones along the way, those cells are dropped from the other lanes (prepareLane filters them)
    local cells = {}
    for _, c in ipairs(lane.cells) do
        table.insert(cells, c)
    end
    for _, c in ipairs(self:getOtherCellsInSwath(lane, numCovered)) do
        table.insert(cells, c)
    end
    local scanned, occupied = self.scanner:rescanCells(cells)
    self.ledger:updateOccupancy(scanned, occupied)
    self:removeLane(lane)
    self.numPasses = self.numPasses + 1
    self:finishTargetRecord(lane, numCovered, occupied)
end

------------------------------------------------------------------------------------------------------------------------
--- Per target record (the user, 2026-12-21: "how do we detect misses", "a field will be cleared eventually"): for
--- every pass the litres predicted and collected, the cells covered and still holding stones after it, whether it
--- was the first try of those cells, the time taken and the time the plan model gives. Read only: nothing in the
--- plan or the ledger changes here. The in-game tests read self.targetLog and self.stats.rework.
------------------------------------------------------------------------------------------------------------------------
--- The plan model of one target's time (no source): the approach at the field transit speed, the lead-in and the
--- lane at the picking speed, the stationary lowering (the picker's lowering time) and the raise crawl.
function AIDriveStrategyRockPicker:getProjectedTargetSeconds(approachM, laneM)
    local transit = math.max(1, self:getFieldTransitSpeed()) / 3.6
    local picking = math.max(1, self:getPickingSpeed()) / 3.6
    return approachM / transit + ((self.leadIn or 0) + laneM) / picking + (self.loweringTime or C.DEFAULT_LOWERING_TIME) +
            C.RAISE_WAIT_MAX_MS / 1000 / 4
end

function AIDriveStrategyRockPicker:startTargetRecord(lane, course)
    local approach = 0
    if course and course.getDistanceFromFirstWaypoint and course.getNumberOfWaypoints then
        approach = course:getDistanceFromFirstWaypoint(math.max(1, (self.laneStartIx or 1) - 1))
    end
    local key = getCellSetKey(lane)
    -- a first try: no failed try of this lane, and no cell of it fully covered by an earlier pass (a cell that
    -- still holds stones after a pass comes back in a new lane: that pass is a second try)
    local firstTry = (self.laneTries[key] or 0) == 0 and (lane.failedPasses or 0) == 0
    for _, c in ipairs(lane.cells) do
        if not firstTry then
            break
        end
        firstTry = self.ledger:getPasses(c) < C.CELL_COVERED_SHARE
    end
    self.targetRecord = { lane = lane, since = g_time, fill = self.pickerController:getFillLevel(),
                          dumped = self.dumpedLitres or 0, approachM = approach,
                          firstTry = firstTry,
                          projectedS = self:getProjectedTargetSeconds(approach, lane.length or 0) }
end

function AIDriveStrategyRockPicker:finishTargetRecord(lane, numCovered, occupied)
    local r = self.targetRecord
    self.targetRecord = nil
    if not r or r.lane ~= lane then
        return
    end
    local left = 0
    for i = 1, numCovered do
        if occupied and occupied[lane.cells[i].key] then
            left = left + 1
        end
    end
    local collected = self.pickerController:getFillLevel() - r.fill + (self.dumpedLitres or 0) - r.dumped
    local entry = { id = lane.id, cells = #lane.cells, covered = numCovered, left = left, firstTry = r.firstTry,
                    predicted = lane.litres or 0, collected = collected, actualS = (g_time - r.since) / 1000,
                    projectedS = r.projectedS, approachM = r.approachM }
    self.targetLog = self.targetLog or {}
    table.insert(self.targetLog, entry)
    local rework = self.stats.rework or { secondTries = 0, rescans = 0, reopened = 0 }
    self.stats.rework = rework
    if not r.firstTry then
        rework.secondTries = rework.secondTries + 1
    end
    self:info('Target %d (lane %d): %d of %d cells covered, %d still hold stones, %s, litres predicted %.0f collected ' ..
            '%.0f, %.0f s (plan %.0f s)', #self.targetLog, lane.id, numCovered, #lane.cells, left,
            r.firstTry and 'first try' or 'again', entry.predicted, collected, entry.actualS, entry.projectedS)
end

--- First-pass hit rate: the share of first-try targets whose covered cells are all free of stones after the pass.
---@return number|nil rate 0..1, number targets
function AIDriveStrategyRockPicker:getFirstPassHitRate()
    local n, hit = 0, 0
    for _, e in ipairs(self.targetLog or {}) do
        if e.firstTry and e.covered > 0 then
            n = n + 1
            if e.left == 0 then
                hit = hit + 1
            end
        end
    end
    return n > 0 and hit / n or nil, n
end

--- Occupied cells, not of the lane, that the work width touched on the covered part of the lane.
function AIDriveStrategyRockPicker:getOtherCellsInSwath(lane, numCovered)
    local result = {}
    if numCovered < 1 or not self.rig then
        return result
    end
    local inLane = {}
    for _, c in ipairs(lane.cells) do
        inLane[c.key] = true
    end
    local last = lane.cells[math.min(numCovered, #lane.cells)]
    local sEnd = numCovered >= #lane.cells and (lane.length or G.distance(lane.start, lane.finish)) or
            G.dot(G.sub(last, lane.start), lane.h)
    local n = G.left(lane.h)
    local halfWidth = self.rig.work.width / 2
    -- the lowered lead-in (the pick cycle lowers standing at the lead-in point and picks from there): its cells too,
    -- so the ledger does not keep cells the lead-in cleared (bench-5823dd0b-s1: work area active from 3.5 to 10.8 m
    -- before the first cell on 11 of 24 passes)
    local sStart = 0
    local swept = self.sweptFrom
    if swept and swept.lane == lane and swept.s and swept.s > -math.huge then
        sStart = math.min(0, swept.s)
    end
    for key, c in pairs(self.ledger.occupied) do
        if not inLane[key] then
            local d = G.sub(c, lane.start)
            local half = (c.size or self.cellSize or 0) / 2
            local along, across = G.dot(d, lane.h), math.abs(G.dot(d, n))
            if along >= sStart - half and along <= sEnd + half and across < halfWidth + half then
                table.insert(result, c)
            end
        end
    end
    return result
end

function AIDriveStrategyRockPicker:onLaneCompleted()
    local lane = self.currentLane
    local keep, how = self:canKeepLoweredTo(self.prepared)
    if keep then
        self.loweredHop = { lane = self.prepared.lane, course = self.prepared.course, since = g_time }
        self.stats.loweredHops = (self.stats.loweredHops or 0) + 1
        self:debug('The picker stays lowered on the %.1f m approach to lane %d', how, self.prepared.lane.id)
    else
        self:raiseImplements()
        self.isLowered = false
    end
    self.pickerWorked = keep and self.pickerWorked or false
    if lane then
        self:debug('Lane %d done', lane.id)
        self:finishLaneBookKeeping(lane, #lane.cells)
    end
    self.recovery:onLaneCompleted()
    self.failedSearchesInRow = 0
    self.backOutsInRow = 0
    self.movedForward = false
    self.replannedWithoutProgress = false
    -- the lanes skipped so far get another chance, except those whose search failed during this pass: they wait
    -- for the next round, so a failed goal is never searched again at once (F10)
    self.skipLanes = self.retryLanes
    self.retryLanes = {}
    self.rigBlockedLanes = {}
    self.lockTable:releaseCells(self)
    self.currentLane = nil
    self.lastWorkS = nil
    if lane and lane.reverseOut then
        -- no room to turn at the end of this sweep: straight back along its own track, the picker raised
        self:debug('Lane %d: reversing out %d m', lane.id, C.REVERSE_OUT_LENGTH)
        self:discardPrepared()
        self.course = Course.createStraightReverseCourse(self.vehicle, C.REVERSE_OUT_LENGTH)
        self:startCourse(self.course, 1)
        self.state = self.states.REVERSING_OUT
        return
    end
    self.state = self.states.SELECTING_LANE
end

------------------------------------------------------------------------------------------------------------------------
--- The pick cycle (the user, 2026-12-21: "Lower the machine while stationary, then move forward through the work area
--- to pick up rocks and then raise once you're well clear of the work area. Rinse and repeat.")
------------------------------------------------------------------------------------------------------------------------
--- The tractor has reached the lead-in point of the lane (the first waypoint of the lane straight), within
--- LOWER_STOP_TOLERANCE.
function AIDriveStrategyRockPicker:isAtTheLeadInPoint(lane)
    local start = self.leadInStart
    if not start then
        return true
    end
    local p = self:getPose()
    return G.dot(G.sub(p, start), lane.h) >= -C.LOWER_STOP_TOLERANCE
end

--- Stops and lowers the picker; updateStationaryLowering waits for the ready work area.
function AIDriveStrategyRockPicker:startStationaryLowering(lane, s)
    self:debug('Lane %d: stopping at the lead-in point to lower the picker', lane.id)
    self:setMaxSpeed(0)
    self:lowerImplements()
    self.isLowered = true
    self.state = self.states.LOWERING_AT_LANE
    self.stationaryLowering = { lane = lane, since = g_time, first = g_time, attempt = 1 }
    -- where the picker starts to pick after the command (audit item 9)
    self.fillWatch = { lane = lane, fill = self.pickerController:getFillLevel(), at = g_time, s = s }
end

--- Every update while standing at the lead-in point: on to PICKING once the work area is ready; after
--- STATIONARY_LOWER_TIMEOUT_MS raised and lowered once more; after a second timeout the pass ends as not lowered (a
--- failed pass of the lane, BLACKLIST_PASSES).
function AIDriveStrategyRockPicker:updateStationaryLowering()
    local w = self.stationaryLowering
    local lane = self.currentLane
    if not w or not lane or w.lane ~= lane then
        self.stationaryLowering = nil
        self.state = lane and self.states.DRIVING_TO_LANE or self.states.SELECTING_LANE
        return
    end
    if w.raising then
        if self.pickerController:isRaised() or g_time - w.since > C.STATIONARY_LOWER_TIMEOUT_MS then
            w.raising = false
            w.since = g_time
            self:lowerImplements()
            self.isLowered = true
        end
        return
    end
    local ready, missing = self.pickerController:isWorkAreaReady()
    if ready then
        local ms = g_time - w.first
        local list = self.stats.stationaryLowerings or {}
        self.stats.stationaryLowerings = list
        table.insert(list, ms)
        self:info('Lane %d: picker lowered standing, working after %d ms (try %d)', lane.id, ms, w.attempt)
        self.stationaryLowering = nil
        -- the work area picks from here on, the lead-in included: the rescan after the pass starts here
        self.sweptFrom = { lane = lane, s = self:getWorkCentreAlongLane(lane) }
        self.pickerWorked = true
        self.state = self.states.PICKING
        return
    end
    if g_time - w.since <= C.STATIONARY_LOWER_TIMEOUT_MS then
        return
    end
    if w.attempt < 2 then
        self:info('Lane %d: the picker does not report working after %d ms (%s), raising and lowering once more',
                lane.id, g_time - w.since, missing or '?')
        self.stats.loweringRetries = (self.stats.loweringRetries or 0) + 1
        w.attempt = 2
        w.raising = true
        w.since = g_time
        self:raiseImplements()
        self.isLowered = false
        return
    end
    self:info('Lane %d: the picker does not report working after two tries (%s), lane left for now', lane.id,
            missing or '?')
    self.stats.loweringFailures = (self.stats.loweringFailures or 0) + 1
    self.stationaryLowering = nil
    self:endPassEarly('not lowered')
end

--- Every raise: the crawl below starts when the picker is not up yet.
function AIDriveStrategyRockPicker:raiseImplements()
    AIDriveStrategyCourse.raiseImplements(self)
    if self.pickerController and not self.pickerController:isRaised() then
        self.raiseCrawl = { since = g_time }
    end
end

--- After a raise: at most RAISE_CRAWL_SPEED until the picker is up, at most RAISE_WAIT_MAX_MS.
function AIDriveStrategyRockPicker:updateRaiseCrawl()
    local crawl = self.raiseCrawl
    if not crawl then
        return
    end
    if self.isLowered or self.pickerController:isRaised() or g_time - crawl.since > C.RAISE_WAIT_MAX_MS then
        self.raiseCrawl = nil
        return
    end
    self:setMaxSpeed(C.RAISE_CRAWL_SPEED)
end

--- Job report text of the stationary lowerings: passes, median and longest time, retries and failures.
function AIDriveStrategyRockPicker:getStationaryLoweringText()
    local list = self.stats.stationaryLowerings or {}
    local sorted = {}
    for _, ms in ipairs(list) do
        table.insert(sorted, ms)
    end
    table.sort(sorted)
    local mid = sorted[math.floor((#sorted + 1) / 2)]
    return string.format('lowered standing on %d passes (median %s ms, longest %s ms), %d lowered again, %d not working',
            #sorted, mid and string.format('%d', mid) or '-', sorted[#sorted] and string.format('%d', sorted[#sorted]) or '-',
            self.stats.loweringRetries or 0, self.stats.loweringFailures or 0)
end

--- The first fill rise after a lowering command on this lane: the work-area centre along the lane (0 is the near
--- edge of the first cell, where the stones start) and the real time since the command. A rise behind the first
--- cell's edge means the lowering came too late for the stones there. Logged per lane, summed in the job report.
function AIDriveStrategyRockPicker:updateFillWatch(lane, s)
    local watch = self.fillWatch
    if not watch or watch.lane ~= lane then
        return
    end
    if self.pickerController:getFillLevel() > watch.fill + 1e-6 then
        self.fillWatch = nil
        local ms = g_time - watch.at
        local rises = self.stats.firstFillRises or {}
        self.stats.firstFillRises = rises
        table.insert(rises, { s = s, ms = ms })
        self:debug('Lane %d: first fill rise %.0f ms after the lowering command (at %.1f m), work centre %.1f m ' ..
                'from the first cell edge', lane.id, ms, watch.s, s)
    end
end

--- Job report text of the first fill rises: count, median and worst work-centre position, median time.
function AIDriveStrategyRockPicker:getFirstFillRiseText()
    local rises = self.stats.firstFillRises or {}
    if #rises == 0 then
        return 'first fill rise: none measured'
    end
    local ss, ms = {}, {}
    for _, r in ipairs(rises) do
        table.insert(ss, r.s)
        table.insert(ms, r.ms)
    end
    table.sort(ss)
    table.sort(ms)
    local mid = math.floor((#rises + 1) / 2)
    return string.format('first fill rise on %d lanes: work centre median %.1f m, latest %.1f m from the first ' ..
            'cell edge, median %.0f ms after the lowering command', #rises, ss[mid], ss[#ss], ms[mid])
end

--- Whether the picker may stay lowered from this lane's end on the prepared approach to the next lane (audit item 7,
--- 2026-12-21): forward only, at most KEEP_LOWERED_MAX_HOP long, the hopper not full, the tip closed, and the work
--- strip of the picker (the trailer model from the lane end) KEEP_LOWERED_BUFFER inside the field itself (not the
--- ground next to it) and away from every heap. Obstacles: the approach was checked when it was prepared.
---@return boolean
---@return number|string the approach length, or why not
function AIDriveStrategyRockPicker:canKeepLoweredTo(prepared)
    local lane = self.currentLane
    if C.KEEP_LOWERED_MAX_HOP <= 0 or not self.isLowered or not lane or lane.reverseOut then
        return false, 'not on a lane'
    end
    if not prepared or not prepared.course or not prepared.lane then
        return false, 'no prepared approach'
    end
    local course = prepared.course
    if course.isForwardOnly and not course:isForwardOnly() then
        return false, 'the approach reverses'
    end
    local controller = self.pickerController
    if RockPickerHopper.isFullDuringPass(controller:getFreeCapacity(), controller:getCapacity()) or
            not RockPickerDischargeMonitor.isSafeToMove(controller:getDischargeObservation()) then
        return false, 'full or tip open'
    end
    local _, TE = RockPickerPlanner.getLanePoses(lane, self.rig, self.leadIn)
    local points, length = { { x = TE.x, y = TE.y, t = G.toAngle(lane.h) } }, 0
    for ix = 1, course:getNumberOfWaypoints() do
        local p = waypointToPure(course, ix)
        local last = points[#points]
        local d = G.distance(last, p)
        if d > 1e-6 then
            length = length + d
            if length > C.KEEP_LOWERED_MAX_HOP then
                return false, 'too long'
            end
            table.insert(points, { x = p.x, y = p.y, t = G.toAngle(G.scale(G.sub(p, last), 1 / d)) })
        end
    end
    -- the same line only (the pick cycle, 2026-12-21: a target is entered with the picker lowered while standing,
    -- or straight on with the work area already working): every point and the next lane on the lane heading and on
    -- the lane line
    local maxTurn = math.rad(C.KEEP_LOWERED_MAX_HEADING_CHANGE)
    if G.getHeadingChange(prepared.lane.h, lane.h) > maxTurn then
        return false, 'the next lane is not on the same line'
    end
    local left = G.left(lane.h)
    for _, n in ipairs(points) do
        if G.getHeadingChange(G.fromAngle(n.t), lane.h) > maxTurn or
                math.abs(G.dot(G.sub(n, TE), left)) > C.PICKER_ALIGN_LATERAL then
            return false, 'the approach leaves the lane line'
        end
    end
    if not self.pickerWorked then
        return false, 'the picker did not report working on this lane'
    end
    G.simulateTrailer(self.rig, points, G.toAngle(lane.h))
    local field = G.withoutOutside(self.planningField or self.field)
    local b, w = C.KEEP_LOWERED_BUFFER, self.rig.work.width / 2
    for _, n in ipairs(points) do
        local uTrailer = G.fromAngle(n.tTrailer)
        local c = G.getWorkCentre(self.rig, n, G.fromAngle(n.t), uTrailer)
        if not G.isOutlineInsideField(G.makeBox(c, uTrailer, -0.5 - b, 0.5 + b, -w - b, w + b), field) then
            return false, 'the work strip would leave the field or touch a heap'
        end
    end
    return true, length
end

--- Ends a lowered approach (canKeepLoweredTo) that did not reach its lane: the picker is raised.
function AIDriveStrategyRockPicker:endLoweredHop(why)
    self:debug('Lowered approach ended (%s), raising the picker', why)
    self.loweredHop = nil
    if self.isLowered then
        self.isLowered = false
        self:raiseImplements()
    end
end

--- Every update: a lowered approach holds only while the next lane is selected or driven to, for at most
--- KEEP_LOWERED_MAX_MS (real time, g_time).
function AIDriveStrategyRockPicker:updateLoweredHop()
    local hop = self.loweredHop
    if not hop then
        return
    end
    local state = self.state
    if state == self.states.PICKING then
        self.loweredHop = nil
    elseif g_time - hop.since > C.KEEP_LOWERED_MAX_MS then
        self:endLoweredHop('the next pass did not start in time')
    elseif state ~= self.states.SELECTING_LANE and
            not (state == self.states.DRIVING_TO_LANE and self.currentLane == hop.lane) then
        self:endLoweredHop('the next lane is not driven to')
    end
end

------------------------------------------------------------------------------------------------------------------------
--- Blocking vehicles and objects (E5)
------------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyRockPicker:onBlockingVehicle(vehicle, isBack)
    self:onBlocked(CpUtil.getName(vehicle))
end

function AIDriveStrategyRockPicker:onBlockingObject(isBack)
    self:onBlocked('object')
end

function AIDriveStrategyRockPicker:onBlocked(what)
    local state = self.state
    if state ~= self.states.DRIVING_TO_LANE and state ~= self.states.PICKING and
            state ~= self.states.DRIVING_TO_DUMP and state ~= self.states.MOVING_FORWARD and
            state ~= self.states.REVERSING_OUT and state ~= self.states.DRIVING_TO_FINISH then
        return
    end
    if (self.blockCooldownMs or 0) > 0 then
        -- the same encounter, reported again on this update (the proximity controller holds the rig meanwhile)
        return
    end
    self.blockCooldownMs = C.BLOCK_COOLDOWN_MS
    self:info('Blocked by %s', what)
    local action = self.recovery:onBlocked()
    if state == self.states.DRIVING_TO_LANE or state == self.states.PICKING then
        local rest = self:endPassEarly('blocked')
        if rest then
            self.skipLanes[rest.id] = true
        end
    elseif state == self.states.DRIVING_TO_DUMP then
        self.lockTable:releaseDumpSite(self)
    end
    if action == RockPickerRecovery.STOP then
        self.vehicle:stopCurrentAIJob(AIMessageErrorBlockedByObject.new())
    elseif state == self.states.DRIVING_TO_DUMP then
        self.nextDumpCandidate = nil
        self.state = self.states.SELECTING_DUMP
    elseif state == self.states.REVERSING_OUT and self.dumpAfterReverse then
        -- the back-out on the way to a dump: the dump is still due
        self.nextDumpCandidate, self.dumpAfterReverse = self.dumpAfterReverse, nil
        self.state = self.states.SELECTING_DUMP
    elseif state == self.states.DRIVING_TO_FINISH then
        self:finish()
    else
        self.state = self.states.SELECTING_LANE
    end
end

------------------------------------------------------------------------------------------------------------------------
--- Dump (F13 to F18 with E2, E4, E5, E8, E9, E14)
------------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyRockPicker:setUpDumpSites()
    local rig = self.rig
    if not rig.discharge or not self.pickerController:canDischargeToGround() then
        self:info('The picker can not discharge to the ground: no dump sites')
        return
    end
    local heightType = g_densityMapHeightManager:getDensityMapHeightTypeByFillTypeIndex(FillType.STONE)
    -- 26 degrees is the engine default (DensityMapHeightManager.lua:24,223)
    local angle = heightType and heightType.maxSurfaceAngle or math.rad(26)
    self.heapRadius = G.getHeapRadius(rig.discharge.height, angle)
    local b = G.getRigBounds(rig)
    local pickerBox = rig.boxes[#rig.boxes]
    local pickerHalfWidth = (pickerBox.left - pickerBox.right) / 2
    local spacing = G.getDumpSpacing(b.front - rig.discharge.forward, rig.turningRadius, self.heapRadius, pickerHalfWidth)
    self.dumpSites = RockPickerDumpSites(self.field, rig, {
        heapRadius = self.heapRadius,
        spacing = spacing,
        rowDistance = G.getDumpRowDistance(self.heapRadius),
        leadIn = self.leadIn,
        -- the near edge of a heap DUMP_OUTSIDE_CLEARANCE out of the field
        outsideDistance = C.DUMP_OUTSIDE_CLEARANCE + self.heapRadius + C.HEAP_SPREAD_ALLOWANCE,
    })
    self:info('Dump sites: %d lines, heap radius %.1f m, spacing %.1f m', #self.dumpSites:getLines(),
            self.heapRadius, spacing)
    self:forgetRemovedHeaps()
    local first = self.dumpSites:getNextCandidate(self:getPose(), self:getHeapProbe())
    if first then
        local up, down = RockPickerDumpSites.getLineEnds(first.line)
        self.priorityLine = { a = up, b = down }
    end
end

--- A heap of an earlier job that the player has hauled away blocks nothing: the known heaps of this field with no
--- stones left on the ground are forgotten.
function AIDriveStrategyRockPicker:forgetRemovedHeaps()
    local heaps = self:getKnownHeaps()
    local hasStones = self:getHeapProbe()
    for i = #heaps, 1, -1 do
        if not hasStones(heaps[i]) then
            table.remove(heaps, i)
            self.planningField = nil
        end
    end
end

--- E9: dumps needed against the room on the dump lines (logged only, no decision depends on it).
function AIDriveStrategyRockPicker:estimateDumpCapacity(litres)
    if not self.dumpSites then
        return
    end
    local capacity = self.pickerController:getCapacity()
    local needed = capacity > 0 and math.ceil(litres / capacity) or 0
    local available = 0
    for _, line in ipairs(self.dumpSites:getLines()) do
        available = available + self.dumpSites:countDumpPoints(line)
    end
    self.dumpsNeeded, self.dumpsAvailable = needed, available
    if needed > available then
        self:info('About %d dumps needed but only %d dump points on the dump lines of this field', needed, available)
    else
        self:debug('About %d dumps needed, %d dump points available', needed, available)
    end
end

function AIDriveStrategyRockPicker:getHeapProbe()
    return function(p)
        local x, z = toWorld(p)
        local fillLevel = DensityMapHeightUtil.getFillLevelAtArea(FillType.STONE, x - 1, z - 1, x + 1, z - 1, x - 1, z + 1)
        return fillLevel and fillLevel > 0
    end
end

function AIDriveStrategyRockPicker:getSharedDumpState()
    return self.session.dumpSites[self.fieldKey]
end

function AIDriveStrategyRockPicker:startDump()
    self.numDumpTrips = self.numDumpTrips + 1
    self:discardPrepared('a dump trip')
    if self.isLowered then
        self:raiseImplements()
        self.isLowered = false
    end
    self.nextDumpCandidate = nil
    -- every dump starts from the session's next point (F16): the point after the last dump of any picker
    -- on this field, so a dump that emptied the hopper is not followed by one on the same heap
    self.triedSharedState = false
    self.skipDumpLines = {}
    self.numDumpSiteWaits = 0
    self.dumpAfterReverse = nil
    for key in pairs(self.rigBlockedSince) do
        if string.sub(key, 1, 5) == 'dump:' then
            self.rigBlockedSince[key] = nil
        end
    end
    self.state = self.states.SELECTING_DUMP
end

--- The job can not dump on this field: stop with the rock picker full message (E4), never AIMessageErrorIsFull.
function AIDriveStrategyRockPicker:stopFull(reason)
    self:info('Hopper full and no dump site on this field: %s', reason)
    self.vehicle:stopCurrentAIJob(AIMessageErrorRockPickerFull.new())
end

function AIDriveStrategyRockPicker:isLandAccessible(candidate)
    for _, p in ipairs(self.dumpSites:getLandCheckPoints(candidate)) do
        local x, z = toWorld(p)
        if not g_currentMission.accessHandler:canFarmAccessLand(self.farmId, x, z) then
            return false
        end
        -- next to the field the heap needs the same clear ground as the rig: no other field, water or object
        if candidate.line.outside and not G.isPointInPolygon(self.field.boundary, p) and
                not self:isOutsideGroundOk(p) then
            return false
        end
    end
    return true
end

function AIDriveStrategyRockPicker:selectDumpSite()
    if not self.dumpSites then
        self:stopFull('the picker can not dump on the ground')
        return
    end
    local pose = self:getPose()
    for _ = 1, C.DUMP_CANDIDATES_PER_UPDATE do
        local candidate = self.nextDumpCandidate
        self.nextDumpCandidate = nil
        if not candidate and not self.triedSharedState then
            -- the point after the last dump on this field, by this or another picker (F16)
            self.triedSharedState = true
            candidate = self.dumpSites:getCandidateAfterSharedState(self:getSharedDumpState(), self.skipDumpLines)
        end
        candidate = candidate or self.dumpSites:getNextCandidate(pose, self:getHeapProbe(), self.skipDumpLines)
        if not candidate and next(self.skipDumpLines or {}) then
            -- only lines another picker held are left: wait for them again (bounded by DUMP_SITE_MAX_WAITS)
            self.skipDumpLines = {}
            self.triedSharedState = false
            self.lockTable:releaseDumpSite(self)
            self.heldDumpLine = nil
            return
        end
        if not candidate then
            self:stopFull('no dump point passes the checks')
            return
        end
        if self.heldDumpLine and candidate.line ~= self.heldDumpLine and self.heldDumpLine.exhausted then
            -- the line held from the wait has no point left: it is free for the others again (a point on another
            -- line that is chosen lets it go too, in tryToGoToDumpSite)
            self.lockTable:releaseDumpSite(self)
            self.heldDumpLine = nil
        end
        if self.dumpSites:isFailed(candidate) then
            self:debug('Dump candidate %s failed before', candidate.key)
        elseif not self:isLandAccessible(candidate) then
            -- (b) the engine checks the land at every discharge tick, E14
            self:debug('Dump candidate %s: land not accessible for farm %d', candidate.key, self.farmId)
            self.dumpSites:markFailed(candidate)
        elseif not self:isSweepClear(self.dumpSites:getSweepOutlines(candidate)) then
            -- (c) for instance the last heap in the exit zone: go on from this point
            if self.lastSweepHit and self.lastSweepHit.byRig and self:waitForRigAtDump(candidate) then
                -- another rig is in the way for now: the point is not failed, another line is tried meanwhile
                return
            end
            self:debug('Dump candidate %s: blocked', candidate.key)
            self.dumpSites:markFailed(candidate)
            self.nextDumpCandidate = self.dumpSites:getPointAfterFailed(candidate)
        else
            if self.field.outside and not candidate.line.outside and not self.loggedDumpInside then
                self.loggedDumpInside = true
                self:info('No room to dump next to the field here: dumping inside its edge')
            end
            self.dumpCandidate = candidate
            self.waitMs = 0
            self:tryToGoToDumpSite()
            return
        end
    end
end

function AIDriveStrategyRockPicker:getDumpSiteKey(candidate)
    return self.fieldKey .. ':' .. candidate.line.key
end

function AIDriveStrategyRockPicker:tryToGoToDumpSite()
    local candidate = self.dumpCandidate
    local key = self:getDumpSiteKey(candidate)
    if self.lockTable:getDumpSiteOwner(key) ~= self then
        -- a line held from a wait, but another one was chosen: leave it
        self.lockTable:releaseDumpSite(self)
    end
    self.heldDumpLine = nil
    if self.lockTable:tryOccupyDumpSite(self, key) then
        -- (d)
        self:debug('Driving to dump point %s', candidate.key)
        self:startPathfinding(candidate.approachStart, candidate.h, { kind = 'dump', candidate = candidate })
    else
        self.state = self.states.WAITING_FOR_DUMP_SITE
    end
end

--- Another picker is dumping on this line: wait at most DUMP_SITE_WAIT_MS of accumulated update time (E5).
function AIDriveStrategyRockPicker:waitForDumpSite(dt)
    self.waitMs = self.waitMs + dt
    if self.lockTable:tryOccupyDumpSite(self, self:getDumpSiteKey(self.dumpCandidate)) then
        -- the other picker may have dumped on the point chosen before the wait: choose again from the session.
        -- The line stays held while choosing (bounded by the points of the line), so the other picker can not
        -- take it back; it is let go when a point on another line is chosen or the line is used up.
        self.heldDumpLine = self.dumpCandidate.line
        self.nextDumpCandidate = nil
        self.triedSharedState = false
        self.state = self.states.SELECTING_DUMP
        self:selectDumpSite()
    elseif self.waitMs > C.DUMP_SITE_WAIT_MS then
        -- E5: the next candidate. The line is skipped for this dump only: the other picker leaves it again.
        self.numDumpSiteWaits = (self.numDumpSiteWaits or 0) + 1
        if self.numDumpSiteWaits >= C.DUMP_SITE_MAX_WAITS then
            self:stopFull(string.format('waited %d times for a dump line another picker uses', self.numDumpSiteWaits))
            return
        end
        self:debug('Waited %d s for the dump line, trying another one', C.DUMP_SITE_WAIT_MS / 1000)
        self.skipDumpLines = self.skipDumpLines or {}
        self.skipDumpLines[self.dumpCandidate.line.key] = true
        self.triedSharedState = false
        self.state = self.states.SELECTING_DUMP
    end
end

function AIDriveStrategyRockPicker:startDischarge()
    self.monitor:start(self.pickerController:getFillLevel())
    self.state = self.states.DUMPING
end

function AIDriveStrategyRockPicker:updateDump(dt)
    local obs = self.pickerController:getDischargeObservation()
    local requests = self.monitor:update(dt, obs)
    if requests.setOff then
        self.pickerController:stopDischarge()
    elseif requests.setGround then
        self.pickerController:startDischargeToGround()
    end
    if not self.monitor:isDone() then
        return
    end
    local result = self.monitor:getResult()
    local candidate = self.dumpCandidate
    local discharged = self.monitor:getDischargedLitres()
    self:debug('Dump at %s: %s, %.0f l', candidate.key, tostring(result), discharged)
    if result == RockPickerDischargeMonitor.CLOSE_TIMEOUT then
        -- the tip did not close: the picker may not move (E8)
        self:info('The tip did not close in %d s', C.TIP_STATE_TIMEOUT_MS / 1000)
        self.vehicle:stopCurrentAIJob(AIMessageErrorUnknown.new())
        return
    end
    self.lockTable:releaseDumpSite(self)
    if discharged > 0 then
        self.numEmptyDumpsInRow = 0
        self.numDumps = self.numDumps + 1
        self.session.dumpSites[self.fieldKey] = RockPickerDumpSites.toSharedState(candidate)
        -- the heap is an obstacle for every later path on this field (createNodeValidator); where the node
        -- really is when it ends, and the planned point if the rig stopped somewhere else
        self:addKnownHeap(candidate.D)
        local actual = self:getDischargePoint()
        if actual then
            self:addKnownHeap(actual)
        end
        local b = G.getRigBounds(self.rig)
        local n = self.ledger:excludeAround(candidate.D, self.heapRadius + (b.left - b.right) / 2 + 1)
        if n > 0 then
            self:debug('%d cells next to the heap are under pile now', n)
        end
    else
        self.dumpSites:markFailed(candidate)
        self.numEmptyDumpsInRow = (self.numEmptyDumpsInRow or 0) + 1
        if self.numEmptyDumpsInRow >= C.MAX_EMPTY_DUMPS_IN_ROW then
            self:stopFull(string.format('nothing discharged at %d dump points in a row (%s)', self.numEmptyDumpsInRow,
                    tostring(result)))
            return
        end
    end
    local fill, capacity = self.pickerController:getFillLevel(), self.pickerController:getCapacity()
    if result == RockPickerDischargeMonitor.EMPTY or fill <= C.SHORTEN_MIN_FREE_SHARE * capacity then
        self.dumpRecovery:onLaneCompleted()
        self.movedForward = false
        self.state = self.states.SELECTING_LANE
    else
        -- no progress: the heap reached the discharge line, the next point is one spacing before this one
        self.nextDumpCandidate = discharged > 0 and self.dumpSites:getNextPointOnLine(candidate) or nil
        self.state = self.states.SELECTING_DUMP
    end
end

------------------------------------------------------------------------------------------------------------------------
--- Waypoints
------------------------------------------------------------------------------------------------------------------------
function AIDriveStrategyRockPicker:onWaypointPassed(ix, course)
    if not course:isLastWaypointIx(ix) then
        return
    end
    if self.state == self.states.PICKING then
        self:onLaneCompleted()
    elseif self.state == self.states.DRIVING_TO_LANE then
        -- the lane end without lowering: nothing was picked
        self:endPassEarly('not lowered')
    elseif self.state == self.states.DRIVING_TO_DUMP then
        self:startDischarge()
    elseif self.state == self.states.MOVING_FORWARD then
        local kind = self.pathTarget and self.pathTarget.kind
        if kind == 'dump' then
            self.lockTable:releaseDumpSite(self)
            self.nextDumpCandidate = self.pathTarget.candidate
            self.state = self.states.SELECTING_DUMP
        elseif kind == 'finish' then
            self.waitMs = 0
            self.state = self.states.FOLDING
        else
            self.state = self.states.SELECTING_LANE
        end
    elseif self.state == self.states.REVERSING_OUT then
        if self.dumpAfterReverse then
            -- backed out on the way to a dump: the same point again
            self.nextDumpCandidate, self.dumpAfterReverse = self.dumpAfterReverse, nil
            self.state = self.states.SELECTING_DUMP
        else
            self.state = self.states.SELECTING_LANE
        end
    elseif self.state == self.states.DRIVING_TO_FINISH then
        self:finish()
    end
end

------------------------------------------------------------------------------------------------------------------------
--- End (G)
------------------------------------------------------------------------------------------------------------------------
--- Once per job, before it finishes: the cells left over as blocked or out of reach are reopened with every try,
--- failed end, skip and wait cleared, rescanned and planned again (the audit of 2026-12-21: nothing reopened them;
--- a vehicle in the way or a boxed-in pose may have gone by then). The plan reports again what is still out of
--- reach. Not the unpickable cells, those under a heap or blacklisted after their passes.
---@return boolean true if the cells were reopened (the job goes on)
function AIDriveStrategyRockPicker:reopenLeftOverCells()
    if self.finalReopenDone or not self.scanner or not self.ledger then
        return false
    end
    self.finalReopenDone = true
    local rework = self.stats.rework or { secondTries = 0, rescans = 0, reopened = 0 }
    self.stats.rework = rework
    rework.reopened = rework.reopened + 1
    local n = self.ledger:reopen({ [RockPickerLedger.BLOCKED] = true, [RockPickerLedger.UNREACHABLE] = true,
                                   [RockPickerLedger.NEXT_TO_OBJECT] = true })
    if n == 0 then
        return false
    end
    self:info('%d cells left over as blocked or out of reach are tried once more', n)
    if self.isLowered then
        self:raiseImplements()
        self.isLowered = false
    end
    self:discardPrepared()
    self.lockTable:releaseCells(self)
    self.lanes, self.skipLanes, self.retryLanes, self.rigBlockedLanes = {}, {}, {}, {}
    self.laneTries, self.failedEnds, self.rigBlockedSince = {}, {}, {}
    self.failedSearchesInRow, self.backOutsInRow = 0, 0
    self.replannedWithoutProgress = false
    self:startRescan()
    return true
end

function AIDriveStrategyRockPicker:startFinishing()
    if self:reopenLeftOverCells() then
        return
    end
    if self.isLowered then
        self:raiseImplements()
        self.isLowered = false
    end
    self.lockTable:release(self)
    self.waitMs = 0
    self.foldRequested = false
    self.state = self.states.FOLDING
end

function AIDriveStrategyRockPicker:updateFolding(dt)
    if not self.foldRequested then
        self.foldRequested = true
        self.vehicle:prepareForAIDriving()
    end
    self.waitMs = self.waitMs + dt
    if self.vehicle:getIsAIReadyToDrive() or self.waitMs > C.PREPARE_TIMEOUT_MS then
        if self.invertedStartPositionMarkerNode then
            local x, _, z = getWorldTranslation(self.invertedStartPositionMarkerNode)
            local dx, _, dz = localDirectionToWorld(self.invertedStartPositionMarkerNode, 0, 0, 1)
            local u = G.normalize({ x = dx, y = -dz })
            local goal, tail = self:getFinishGoal(toPure(x, z), u)
            if goal then
                self:startPathfinding(goal, u, { kind = 'finish', goal = goal, tail = tail })
            else
                self:info('A heap is at the start position, the job ends here')
                self:finish()
            end
        else
            self:finish()
        end
    end
end

--- The goal of the path to the finish position (the start marker, turned around): as the bale finder does, 1.5
--- vehicle lengths before it with a straight to it, or closer when the rig would not be in the field there. In
--- scatter-1221-c (field 44) the start marker was 9 m from a slanted edge: 7 m before it the picker was 3.5 m off
--- the field, so the whole path to the finish was searched without the field rule and took the rig 2.5 m (box 4.5 m)
--- outside. Only when the rig at the marker itself is off the field (the player started the job off it) the path
--- goes there without the field rule.
--- No goal and no straight after it is on a known heap: the straight is not searched, and in loads45 (a87d1761) a
--- dump 2 m from the marker put the tractor and the picker over its heap. Then the rig stops short of the marker.
---@param marker table pure position of the finish marker
---@param u table its heading
---@return table|nil goal nil: no clear finish position, the job ends where the rig stands
---@return table|nil tail where the straight after the goal ends (nil: the goal is the position)
function AIDriveStrategyRockPicker:getFinishGoal(marker, u)
    local length = AIUtil.getLength(self.vehicle)
    if self.rig and self.field then
        for _, k in ipairs({ 1.5, 1, 0.5 }) do
            local goal = G.offset(marker, u, -k * length, 0)
            local outlines = G.getSweptRigOutlines(self.rig, goal, u, k * length, 0)
            if G.areOutlinesInsideField(outlines, self.field) and self:areOutlinesOffKnownHeaps(outlines) then
                return goal, marker
            end
        end
        -- the marker itself without the straight, then short of it where the rig is clear of the heaps
        for _, k in ipairs({ 0, 1, 2, 3 }) do
            local goal = G.offset(marker, u, -k * length, 0)
            local outlines = G.getRigOutlines(self.rig, goal, u, 0)
            if G.areOutlinesInsideField(outlines, self.field) and self:areOutlinesOffKnownHeaps(outlines) then
                return goal, nil
            end
        end
    end
    local goal = G.offset(marker, u, -1.5 * length, 0)
    if self.rig and not self:areOutlinesOffKnownHeaps(G.getSweptRigOutlines(self.rig, goal, u, 1.5 * length, 0)) then
        return nil, nil
    end
    return goal, marker
end

--- Does every outline keep off the discs of the known heaps (the radius of the pathfinder node check)?
function AIDriveStrategyRockPicker:areOutlinesOffKnownHeaps(outlines)
    local r = (self.heapRadius or 0) + C.PATH_HEAP_CLEARANCE
    for _, h in ipairs(self:getKnownHeaps()) do
        for _, o in ipairs(outlines) do
            if G.outlineIntersectsCircle(o, h, r) then
                return false
            end
        end
    end
    return true
end

function AIDriveStrategyRockPicker:finish()
    self.state = self.states.FINISHED
    self.vehicle:stopCurrentAIJob(AIMessageSuccessFinishedJob.new())
end

--- Areas left over, to the log and one notification (E10).
function AIDriveStrategyRockPicker:reportAreas()
    if self.reported or not self.areas then
        return
    end
    self.reported = true
    local total, byReason = self.ledger:getAreas()
    local text = string.format(g_i18n:getText(self.largeOnly and 'CP_rockPicker_finishReportLarge' or
            'CP_rockPicker_finishReport'), total,
            self.areas.unpickable or 0, byReason[RockPickerLedger.UNREACHABLE] or 0,
            byReason[RockPickerLedger.UNDER_PILE] or 0, byReason[RockPickerLedger.NEXT_TO_OBJECT] or 0,
            self.areas.sparse or 0)
    self:info('%s (blacklisted %.0f m2, blocked %.0f m2, %d passes, %d dumps)', text,
            byReason[RockPickerLedger.BLACKLISTED] or 0, byReason[RockPickerLedger.BLOCKED] or 0,
            self.numPasses, self.numDumps)
    local st = self.stats
    self:info('Job: %d lanes planned, %d passes, %d pathfinder calls (%d failed, %d of them reverse paths rejected), ' ..
            '%d direct drives, prepared approaches %d used and %d discarded, %d approaches lowered, ' ..
            'search max %d ms total %d ms, %.0f m driven, %s, %s',
            st.lanesPlanned, self.numPasses, st.pathfinderCalls, st.pathfinderFailures, st.reversePathsRejected or 0,
            st.directDrives,
            st.preparedHits, st.preparedDiscards, st.loweredHops or 0, st.searchMsMax, st.searchMsTotal, st.distance,
            self:getFirstFillRiseText(), self:getStationaryLoweringText())
    if g_currentMission.addIngameNotification then
        g_currentMission:addIngameNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
                string.format('%s: %s', self.vehicle:getName(), text))
    end
    -- the strategy runs on the server only: the clients of the farm get the same report
    if g_server and RockPickerReportEvent then
        g_server:broadcastEvent(RockPickerReportEvent.new(self.vehicle, self.largeOnly, { total,
                self.areas.unpickable or 0, byReason[RockPickerLedger.UNREACHABLE] or 0,
                byReason[RockPickerLedger.UNDER_PILE] or 0, byReason[RockPickerLedger.NEXT_TO_OBJECT] or 0,
                self.areas.sparse or 0 }))
    end
end

function AIDriveStrategyRockPicker:isAutoContinueAtWaitPointEnabled()
    return true
end

function AIDriveStrategyRockPicker:isStoppingAtWaitPointAllowed()
    return false
end
