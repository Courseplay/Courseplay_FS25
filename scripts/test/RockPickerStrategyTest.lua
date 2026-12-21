--- Runs the rock picker strategy (scripts/ai/strategies/AIDriveStrategyRockPicker.lua) with all its pure modules
--- in a small simulated world: a field with stone patches, a vehicle that follows the strategy's courses, a
--- picker that picks the stones under its work area and a hopper that discharges to the ground.
--- The engine and the Courseplay base classes are stand-ins; the rock picker code is the real one.
--- Run from scripts/test: lua RockPickerStrategyTest.lua
lu = require("luaunit")
package.path = package.path .. ";../?.lua;../ai/rockPicker/?.lua"
require('CpObject')
require('RockPickerConstants')
require('RockPickerGeometry')
require('RockPickerPlanner')
require('RockPickerHopper')
require('RockPickerLedger')
require('RockPickerRecovery')
require('RockPickerLockTable')
require('RockPickerDischargeMonitor')
require('RockPickerDumpSites')
require('RockPickerScanner')

local G = RockPickerGeometry
local C = RockPickerConstants

------------------------------------------------------------------------------------------------------------------------
--- Engine stand-ins
------------------------------------------------------------------------------------------------------------------------
local sim

g_updateLoopIndex = 0
g_time = 0
FillType = { STONE = 7, UNKNOWN = 0, STRAW = 20, MANURE = 30, DRYGRASS_WINDROW = 21, DRYALFALFA_WINDROW = 22 }
WorkAreaType = { STONEPICKER = 11 }
FSBaseMission = { INGAME_NOTIFICATION_INFO = 3 }
CpDebug = { DBG_FIELDWORK = 1, isChannelActive = function() return false end }
StonePicker, Motorized, Wearable, MotorController, WearableController = {}, {}, {}, {}, {}
RockPickerController = {}
MathUtil = {
    getYRotationFromDirection = function(dx, dz)
        return math.atan2 and math.atan2(dx, dz) or math.atan(dx, dz)
    end,
}
Utils = { overwrittenFunction = function(original) return original end }
AIMessageManager = {}
AIMessage = CpObject()
AIMessage.new = function()
    return {}
end
function AIMessage:getI18NText()
    return ''
end
local function message(name)
    local m = CpObject(AIMessage)
    m.name = name
    m.new = function()
        return m()
    end
    return m
end
AIMessageSuccessFinishedJob = message('SUCCESS')
AIMessageErrorTooFarFromField = message('TOO_FAR')
AIMessageErrorCouldNotPrepare = message('COULD_NOT_PREPARE')
AIMessageErrorBlockedByObject = message('BLOCKED')
AIMessageErrorUnknown = message('UNKNOWN')
AIMessageCpErrorNoPathFound = message('NO_PATH')
AIMessageErrorIsFull = message('IS_FULL')
dofile('../ai/AIMessages.lua')

g_i18n = {
    getText = function(_, key)
        if key == 'CP_rockPicker_finishReport' then
            return 'left %.0f, unpickable %.0f, unreachable %.0f, under heaps %.0f'
        end
        return key
    end
}

local nodes = {}
local function newNode(name)
    local n = { name = name, x = 0, y = 0, z = 0, ry = 0 }
    table.insert(nodes, n)
    return n
end

--- Pure frame pose of the direction node.
local function tractorPose()
    return { x = sim.x, y = -sim.z }, { x = sim.dx, y = -sim.dz }
end

local function workCentre()
    local p, u = tractorPose()
    return G.offset(p, u, sim.rig.work.forward, sim.rig.work.left)
end

local function dischargePoint()
    local p, u = tractorPose()
    return G.offset(p, u, sim.rig.discharge.forward, sim.rig.discharge.left)
end

function getWorldTranslation(node)
    if node == 'direction' or node == 'root' then
        return sim.x, 0, sim.z
    elseif node == 'workAreaWidth' or node == 'workAreaHeight' then
        local w = workCentre()
        return w.x, 0, -w.y
    end
    return node.x, node.y, node.z
end

function localDirectionToWorld(node, dx, dy, dz)
    if node == 'direction' then
        return sim.dx, 0, sim.dz
    end
    return math.sin(node.ry), 0, math.cos(node.ry)
end

function localToWorld(node, x, y, z)
    return node.x, node.y, node.z
end

function setTranslation(node, x, y, z)
    node.x, node.y, node.z = x, y, z
end

function setRotation(node, rx, ry, rz)
    node.ry = ry
end

function getTerrainHeightAtWorldPos()
    return 0
end

--- Heaps are points with litres (sim.heaps: STONE from the dumps; sim.groundFill: other fill types, windrows).
--- The area is the bounding box of the parallelogram (all four corners), a superset of it.
local function heapsInArea(heaps, fillType, x0, z0, x1, z1, x2, z2)
    local x3, z3 = x1 + x2 - x0, z1 + z2 - z0
    local n = 0
    for _, h in ipairs(heaps) do
        if (h.fillType or FillType.STONE) == fillType and
                h.x >= math.min(x0, x1, x2, x3) and h.x <= math.max(x0, x1, x2, x3) and
                h.z >= math.min(z0, z1, z2, z3) and h.z <= math.max(z0, z1, z2, z3) then
            n = n + h.litres
        end
    end
    return n
end

DensityMapHeightUtil = {
    getFillLevelAtArea = function(fillType, x0, z0, x1, z1, x2, z2)
        return heapsInArea(sim.heaps, fillType, x0, z0, x1, z1, x2, z2) +
                heapsInArea(sim.groundFill or {}, fillType, x0, z0, x1, z1, x2, z2)
    end,
    -- some fill type on the ground in the area, else UNKNOWN (DensityMapHeightUtil.lua:49-84)
    getFillTypeAtArea = function(x0, z0, x1, z1, x2, z2)
        for _, ft in ipairs({ FillType.STONE, FillType.STRAW, FillType.MANURE, FillType.DRYALFALFA_WINDROW }) do
            if heapsInArea(sim.heaps, ft, x0, z0, x1, z1, x2, z2) + heapsInArea(sim.groundFill or {}, ft, x0, z0, x1, z1, x2, z2) > 0 then
                return ft
            end
        end
        return FillType.UNKNOWN
    end,
}

-- the wheat windrow is straw (FruitTypeDesc.windrowFillType)
g_fillTypeManager = {
    getFillTypeNameByIndex = function(_, index)
        for name, i in pairs(FillType) do
            if i == index then
                return name
            end
        end
    end
}

g_fruitTypeManager = {
    getFruitTypes = function()
        return { { name = 'WHEAT', windrowFillType = { index = FillType.STRAW } }, { name = 'POTATO' } }
    end
}

g_densityMapHeightManager = {
    getDensityMapHeightTypeByFillTypeIndex = function()
        -- test input, not a measured game value
        return { maxSurfaceAngle = math.rad(26) }
    end,
    getDensityMapHeightTypes = function()
        return { { index = 1, fillTypeIndex = FillType.STRAW }, { index = 2, fillTypeIndex = FillType.STONE },
                 { index = 3, fillTypeIndex = FillType.MANURE }, { index = 4, fillTypeIndex = FillType.DRYGRASS_WINDROW },
                 { index = 5, fillTypeIndex = FillType.DRYALFALFA_WINDROW } }
    end,
}

CpUtil = {
    createNode = function(name, x, z, ry)
        local n = newNode(name)
        n.x, n.z, n.ry = x, z, ry or 0
        return n
    end,
    destroyNode = function(node)
        node.destroyed = true
    end,
    getName = function(o)
        return tostring(o and o.name)
    end,
}

CpMathUtil = {
    isPointInPolygon = function(polygon, x, z)
        local points = {}
        for _, v in ipairs(polygon) do
            table.insert(points, { x = v.x, y = -v.z })
        end
        return G.isPointInPolygon(G.preparePolygon(points), { x = x, y = -z })
    end,
    isWithinDistanceToPolygon = function(polygon, x, z, d)
        local points = {}
        for _, v in ipairs(polygon) do
            table.insert(points, { x = v.x, y = -v.z })
        end
        return G.distanceToBoundary(G.preparePolygon(points), { x = x, y = -z }) <= d
    end,
}

CpFieldUtil = {
    getFieldIdAtWorldPosition = function()
        return 7
    end
}

AIUtil = {
    getTurningRadius = function()
        return 8
    end,
    getLength = function()
        return 10
    end,
}

State3D = CpObject()
function State3D:init(x, y, t)
    self.x, self.y, self.t = x, y, t
end

PathfinderUtil = {
    dubinsSolver = {
        solve = function(_, start, goal, r)
            local d = math.sqrt((goal.x - start.x) ^ 2 + (goal.y - start.y) ^ 2)
            return { getLength = function() return d end }
        end
    },
    getVehiclePositionAsState3D = function(vehicle)
        local p, u = tractorPose()
        return State3D(p.x, p.y, G.toAngle(u))
    end,
}

PathfinderContext = CpObject()
function PathfinderContext:init(vehicle)
    self.vehicle = vehicle
end
function PathfinderContext:allowReverse(v)
    self._allowReverse = v
    return self
end
function PathfinderContext:maxFruitPercent(v)
    self._maxFruitPercent = v
    return self
end
function PathfinderContext:ignoreTrailerAtStartRange(v)
    self._ignoreTrailerAtStartRange = v
    return self
end
function PathfinderContext:nodeValidator(v)
    self._nodeValidator = v
    return self
end

--- Obstacles are circles in the pure frame; the detector box is the overlap box of the real detector.
--- Engine values (CollisionFlag.lua:185-201: flag = 2 ^ bit) and CpUtil.getDefaultCollisionFlags (CpUtil.lua:494).
CollisionFlag = { DEFAULT = 2 ^ 0, STATIC_OBJECT = 2 ^ 1, TERRAIN = 2 ^ 8, TERRAIN_DELTA = 2 ^ 9, TREE = 2 ^ 11,
                  BUILDING = 2 ^ 12, VEHICLE = 2 ^ 16, DYNAMIC_OBJECT = 2 ^ 18 }
CpUtil.getDefaultCollisionFlags = function()
    return CollisionFlag.DEFAULT + CollisionFlag.TREE + CollisionFlag.DYNAMIC_OBJECT + CollisionFlag.VEHICLE +
            CollisionFlag.BUILDING + CollisionFlag.STATIC_OBJECT
end
PathfinderCollisionDetector = CpObject()
function PathfinderCollisionDetector:init(vehicle, vehiclesToIgnore, objectsToIgnore, ignoreFruitHeaps, collisionMask)
    sim.detectorIgnoresHeaps = sim.detectorIgnoresHeaps or ignoreFruitHeaps
    -- PathfinderCollisionDetector.lua:35: nil means the default flags, without TERRAIN_DELTA. With that bit the
    -- overlap box hits the terrain at any heap, and any fill type there counts (PathfinderCollisionDetector.lua:86-88)
    self.seesHeaps = bit32.band(collisionMask or CpUtil.getDefaultCollisionFlags(), CollisionFlag.TERRAIN_DELTA) ~= 0
    sim.detectorSeesAllFillTypes = sim.detectorSeesAllFillTypes or self.seesHeaps
end
function PathfinderCollisionDetector:findCollidingShapes(node, vehicle, params)
    sim.sweepBoxes = sim.sweepBoxes + 1
    local c = { x = node.x, y = -node.z }
    local u = { x = math.sin(node.ry), y = -math.cos(node.ry) }
    local function inBox(p, r)
        local d = G.sub(p, c)
        return math.abs(G.dot(d, u)) <= params.length + r and math.abs(G.dot(d, G.left(u))) <= params.width + r
    end
    for _, o in ipairs(sim.obstacles) do
        if inBox(o, o.r) then
            return 1
        end
    end
    if self.seesHeaps then
        for _, list in ipairs({ sim.heaps, sim.groundFill or {} }) do
            for _, h in ipairs(list) do
                if inBox({ x = h.x, y = -h.z }, 1) then
                    return 1
                end
            end
        end
    end
    return 0
end

--- A straight course through world points, every step m.
Course = CpObject()
function Course:init(points)
    self.points = points
end
function Course.createFromTwoWorldPositions(vehicle, sx, sz, ex, ez, xOffset, zStartOffset, zEndOffset, step)
    local d = math.sqrt((ex - sx) ^ 2 + (ez - sz) ^ 2)
    local n = math.max(2, math.ceil(d / (step or 2)) + 1)
    local points = {}
    for i = 0, n - 1 do
        local t = i / (n - 1)
        table.insert(points, { x = sx + t * (ex - sx), z = sz + t * (ez - sz) })
    end
    return Course(points)
end
function Course.createStraightForwardCourse(vehicle, length)
    return Course.createFromTwoWorldPositions(vehicle, sim.x, sim.z, sim.x + sim.dx * length, sim.z + sim.dz * length,
            0, 0, 0, 1)
end
function Course:append(other)
    for _, p in ipairs(other.points) do
        table.insert(self.points, p)
    end
end
function Course:getNumberOfWaypoints()
    return #self.points
end
function Course:getWaypointPosition(ix)
    return self.points[ix].x, 0, self.points[ix].z
end
function Course:isLastWaypointIx(ix)
    return ix == #self.points
end
function Course:draw()
end

------------------------------------------------------------------------------------------------------------------------
--- Courseplay base strategy stand-in (only what the rock picker strategy uses)
------------------------------------------------------------------------------------------------------------------------
AIDriveStrategyCourse = CpObject()
function AIDriveStrategyCourse:init(task, job)
    self.states = {}
    self:initStates({ INITIAL = {}, WAITING_FOR_PATHFINDER = {}, WAITING_FOR_FIELD_BOUNDARY_DETECTION = {} })
    self.controllers = {}
end
function AIDriveStrategyCourse:initStates(states)
    for k, v in pairs(states) do
        self.states[k] = v
        v.name = k
    end
end
function AIDriveStrategyCourse:setAIVehicle(vehicle, jobParameters)
    self.vehicle = vehicle
    self.jobParameters = jobParameters
    self.settings = vehicle.settings
    self:initializeImplementControllers(vehicle)
    self.ppc = {
        getCurrentWaypointIx = function() return sim.ix end,
        getGoalPointPosition = function() return sim.x, 0, sim.z end,
        isReversing = function() return false end,
    }
    self.proximityController = {
        registerBlockingVehicleListener = function() end,
        registerBlockingObjectListener = function() end,
    }
    self.pathfinderController = sim.pathfinderController
    self:setAllStaticParameters()
    self:startWithoutCourse(jobParameters)
end
function AIDriveStrategyCourse:setAllStaticParameters()
end
function AIDriveStrategyCourse:addImplementController(vehicle, class, spec, states)
    if class == RockPickerController then
        return sim.picker, sim.controller
    end
end
function AIDriveStrategyCourse:updateAIWorkStart()
    return true
end
function AIDriveStrategyCourse:updateLowFrequencyImplementControllers()
end
function AIDriveStrategyCourse:updateLowFrequencyPathfinder()
end
function AIDriveStrategyCourse:updateImplementControllers()
end
function AIDriveStrategyCourse:update(dt)
end
function AIDriveStrategyCourse:waitForFieldBoundary()
    return self.vehicle:cpGetFieldPolygon() ~= nil
end
function AIDriveStrategyCourse:getCanContinueWork()
    return true
end
function AIDriveStrategyCourse:setMaxSpeed(speed)
    if self.speedLoop ~= g_updateLoopIndex then
        self.maxSpeed = math.huge
        self.speedLoop = g_updateLoopIndex
    end
    self.maxSpeed = math.min(self.maxSpeed, speed)
end
function AIDriveStrategyCourse:checkProximitySensors(moveForwards)
    sim.proximityChecks = sim.proximityChecks + 1
end
function AIDriveStrategyCourse:startCourse(course, ix)
    self.course = course
    sim.course, sim.ix = course, ix
end
function AIDriveStrategyCourse:lowerImplements()
    local obs = sim.controller:getDischargeObservation()
    if not obs.isTipClosed then
        sim.loweredWithTipOpen = sim.loweredWithTipOpen + 1
    end
    sim.lowered = true
    sim.numLowered = sim.numLowered + 1
end
function AIDriveStrategyCourse:raiseImplements()
    sim.lowered = false
end
function AIDriveStrategyCourse:onFinished()
end
function AIDriveStrategyCourse:delete()
end
function AIDriveStrategyCourse:debug(...)
    if sim.verbose then
        print(string.format(...))
    end
end
function AIDriveStrategyCourse:info(...)
    table.insert(sim.log, string.format(...))
    if sim.verbose then
        print(string.format(...))
    end
end

dofile('../ai/strategies/AIDriveStrategyRockPicker.lua')

------------------------------------------------------------------------------------------------------------------------
--- The simulated picker
------------------------------------------------------------------------------------------------------------------------
local LITRES_PER_SQM = 5 -- test input (the engine reads StoneSystem:getLitersPerSqm)
local DISCHARGE_PER_TICK = 50
local START_TIP_TIME = 0.2

local FakeController = CpObject()
function FakeController:getFillLevel()
    return sim.fill
end
function FakeController:getCapacity()
    return sim.capacity
end
function FakeController:getFreeCapacity()
    return sim.capacity - sim.fill
end
function FakeController:getWorkAreas()
    return { { width = 'workAreaWidth', height = 'workAreaHeight' } }
end
function FakeController:measureRig()
    return sim.rig
end
function FakeController:canDischargeToGround()
    return true
end
function FakeController:getDischargeObservation()
    return {
        fillLevel = sim.fill,
        isGround = sim.dischargeState == 2,
        isOff = sim.dischargeState == 0,
        isTipPastStart = sim.dischargeState == 2 and sim.tipTime >= START_TIP_TIME,
        isTipClosed = sim.tipTime <= 0,
    }
end
function FakeController:startDischargeToGround()
    sim.dischargeState = 2
end
function FakeController:stopDischarge()
    sim.dischargeState = 0
end

--- Stones on a 1 m grid of the pure frame, key "ix:iy" for the square ix..ix+1, iy..iy+1.
local function stoneKey(ix, iy)
    return ix .. ':' .. iy
end

local function addStones(x0, y0, x1, y1)
    for ix = x0, x1 - 1 do
        for iy = y0, y1 - 1 do
            if not sim.stones[stoneKey(ix, iy)] then
                sim.stones[stoneKey(ix, iy)] = { x = ix + 0.5, y = iy + 0.5 }
                sim.numStones = sim.numStones + 1
            end
        end
    end
end

local function countStones()
    local n = 0
    for _ in pairs(sim.stones) do
        n = n + 1
    end
    return n
end

local function sampler(x0, y0, size)
    local area = 0
    for ix = math.floor(x0), math.ceil(x0 + size) - 1 do
        for iy = math.floor(y0), math.ceil(y0 + size) - 1 do
            local s = sim.stones[stoneKey(ix, iy)]
            if s and s.x >= x0 and s.x < x0 + size and s.y >= y0 and s.y < y0 + size then
                area = area + 1
            end
        end
    end
    if area == 0 then
        return nil
    end
    -- sim.predictFactor < 1: the scan predicts fewer litres than the work area picks (thin stones next to a lane)
    return { stoneArea = area, pickableArea = sim.sowable and area or 0,
             litres = area * LITRES_PER_SQM * (sim.predictFactor or 1),
             accessible = sim.accessible }
end

RockPickerScanner.createEngineSampler = function(picker, farmId)
    sim.samplerFarmId = farmId
    if not sim.mapHasStones then
        return nil
    end
    return sampler
end

local function pick()
    local w = workCentre()
    local _, u = tractorPose()
    local l = G.left(u)
    local half = sim.rig.work.width / 2
    for ix = math.floor(w.x - 3), math.ceil(w.x + 3) do
        for iy = math.floor(w.y - 3), math.ceil(w.y + 3) do
            local key = stoneKey(ix, iy)
            local s = sim.stones[key]
            if s then
                local d = G.sub(s, w)
                if math.abs(G.dot(d, u)) <= 0.6 and math.abs(G.dot(d, l)) <= half then
                    sim.stones[key] = nil
                    if sim.fill + LITRES_PER_SQM > sim.capacity then
                        -- the engine skips the full check while the AI is active: these stones are lost
                        sim.destroyedLitres = sim.destroyedLitres + LITRES_PER_SQM
                    else
                        sim.fill = sim.fill + LITRES_PER_SQM
                    end
                end
            end
        end
    end
end

local function updateDischarge()
    if sim.dischargeState == 2 then
        sim.tipTime = math.min(1, sim.tipTime + 0.1)
    else
        sim.tipTime = math.max(0, sim.tipTime - 0.1)
    end
    if sim.dischargeState == 2 and sim.tipTime >= START_TIP_TIME and sim.fill > 0 then
        local D = dischargePoint()
        local x, z = D.x, -D.y
        local heap
        for _, h in ipairs(sim.heaps) do
            if math.abs(h.x - x) < 0.5 and math.abs(h.z - z) < 0.5 then
                heap = h
            end
        end
        if not heap then
            heap = { x = x, z = z, litres = 0 }
            table.insert(sim.heaps, heap)
        end
        if not sim.accessLand(x, z) then
            -- the engine discharges nothing on land the farm may not use
            return
        end
        local amount = math.min(DISCHARGE_PER_TICK, sim.fill, sim.heapLimit - heap.litres)
        if amount > 0 then
            heap.litres = heap.litres + amount
            sim.fill = sim.fill - amount
        end
        if sim.fill <= 0 then
            -- stopDischargeOnEmpty
            sim.dischargeState = 0
        end
    end
end

--- Moves the vehicle along the current course, calls the waypoint callbacks.
local function move(speed)
    if not sim.course or speed <= 0 then
        return
    end
    local budget = 1
    while budget > 0 do
        local course = sim.course
        local wp = course.points[sim.ix]
        if not wp then
            return
        end
        local dx, dz = wp.x - sim.x, wp.z - sim.z
        local d = math.sqrt(dx * dx + dz * dz)
        if d > 1e-6 then
            sim.dx, sim.dz = dx / d, dz / d
        end
        if d <= budget then
            sim.x, sim.z = wp.x, wp.z
            budget = budget - d
            local ix = sim.ix
            local next = course.points[ix + 1]
            if next then
                local nx, nz = next.x - sim.x, next.z - sim.z
                local nd = math.sqrt(nx * nx + nz * nz)
                if nd > 1e-6 then
                    sim.dx, sim.dz = nx / nd, nz / nd
                end
            end
            sim.s:onWaypointPassed(ix, course)
            if sim.course ~= course or sim.stopped then
                return
            end
            if ix >= #course.points then
                return
            end
            sim.ix = ix + 1
        else
            sim.x, sim.z = sim.x + sim.dx * budget, sim.z + sim.dz * budget
            budget = 0
        end
        if sim.lowered then
            pick()
        end
    end
end

------------------------------------------------------------------------------------------------------------------------
--- Scenario set up and run
------------------------------------------------------------------------------------------------------------------------
--- Degelman like rig, the same fixture as RockPickerTest (test input, not measured from the game).
local function rig()
    return {
        boxes = {
            { front = 3, back = -1.5, left = 1.3, right = -1.3 },
            { front = -1.5, back = -7.5, left = -0.95, right = -4.25 },
        },
        work = { left = -2.6, forward = -4.5, width = 2 },
        discharge = { left = -2.6, forward = -7.2, height = 1.17 },
        hitchToAxle = 3.9,
        turningRadius = 8,
    }
end

local function setting(v)
    return { getValue = function() return v end }
end

--- A rectangular field 0..w x 0..h in the pure frame (world z = -y).
local function newSim(w, h, options)
    options = options or {}
    sim = {
        stones = {}, numStones = 0, heaps = {}, obstacles = {}, log = {}, nodes = nodes,
        x = 10, z = -10, dx = 1, dz = 0,
        fill = 0, capacity = options.capacity or 400, destroyedLitres = 0,
        dischargeState = 0, tipTime = 0, heapLimit = options.heapLimit or math.huge,
        lowered = false, numLowered = 0, loweredWithTipOpen = 0, movedWhileDischarging = 0,
        sweepBoxes = 0, stopped = false, rig = rig(), proximityChecks = 0, driveDataCalls = 0,
        mapHasStones = options.mapHasStones ~= false, sowable = options.sowable ~= false,
        accessible = options.accessible ~= false,
        accessLand = options.accessLand or function() return true end,
        notifications = {}, contexts = {},
    }
    sim.boundary = { { x = 0, y = 0, z = 0 }, { x = w, y = 0, z = 0 }, { x = w, y = 0, z = -h }, { x = 0, y = 0, z = -h } }
    g_currentMission = {
        stoneSystem = { getMapHasStones = function() return sim.mapHasStones end },
        missionInfo = { stonesEnabled = options.stonesEnabled ~= false },
        accessHandler = { canFarmAccessLand = function(_, farmId, x, z) return sim.accessLand(x, z) end },
        addIngameNotification = function(_, t, text) table.insert(sim.notifications, text) end,
        terrainRootNode = 'terrain',
    }
    sim.picker = { name = 'picker', getIsAccessibleAtWorldPosition = function() return sim.accessible end }
    sim.controller = FakeController()
    sim.pathfinderController = {
        registerListeners = function(ctrl, object, success, failed, obstacleAtStart)
            ctrl.object, ctrl.success, ctrl.obstacleAtStart = object, success, obstacleAtStart
        end,
        findPathToGoal = function(ctrl, context, goal)
            sim.numPaths = (sim.numPaths or 0) + 1
            sim.lastContext = context
            -- every path with the pose it starts from and the heaps on the ground then
            local p, u = tractorPose()
            table.insert(sim.contexts, { context = context, pose = p, u = u, numHeaps = #sim.heaps,
                                         kind = ctrl.object.pathTarget and ctrl.object.pathTarget.kind })
            if sim.obstacleAtStartFor and sim.obstacleAtStartFor(ctrl.object) then
                -- PathfinderController: obstacle at start, not only the trailer (maxDistance, trailerCollisionsOnly)
                sim.numObstaclesAtStart = (sim.numObstaclesAtStart or 0) + 1
                ctrl.obstacleAtStart(ctrl.object, ctrl, context, 0, false)
                return
            end
            -- synchronous like the FS25 pathfinder (no coroutines): the callback runs inside this call
            local course = Course.createFromTwoWorldPositions(nil, sim.x, sim.z, goal.x, -goal.y, 0, 0, 0, 3)
            ctrl.success(ctrl.object, ctrl, true, course)
        end,
    }
    local vehicle = {
        name = 'tractor', rootNode = 'root',
        settings = { fieldSpeed = setting(20), fieldWorkSpeed = setting(8), turnSpeed = setting(6),
                     avoidFruit = setting(true) },
        getAIDirectionNode = function() return 'direction' end,
        -- the AI job's farm differs from the owner's (a contract or a borrowed vehicle)
        getActiveFarm = function() return 3 end,
        getOwnerFarmId = function() return 9 end,
        -- options.boundaryAfterMs: the field boundary detection delivers the polygon only then (nil: at once;
        -- math.huge: never); options.detectionRunning: what cpIsFieldBoundaryDetectionRunning says meanwhile
        -- options.onlyAfterDetection: no polygon until the strategy starts a detection (a job started without
        -- the AI menu's check); the detection then delivers it at once
        cpGetFieldPolygon = function()
            if options.boundaryAfterMs and g_time - sim.startTime < options.boundaryAfterMs then
                return nil
            end
            if options.onlyAfterDetection and not sim.detection then
                return nil
            end
            return sim.boundary
        end,
        cpIsFieldBoundaryDetectionRunning = function()
            return options.detectionRunning == true
        end,
        cpDetectFieldBoundary = function(_, x, z)
            sim.detection = { x = x, z = z }
            sim.numDetections = (sim.numDetections or 0) + 1
        end,
        cpGetIslandPolygons = function() return {} end,
        cpGetFieldPosition = function() return 20, -20 end,
        getAttachedImplements = function() return {} end,
        getName = function() return 'tractor' end,
        prepareForAIDriving = function() sim.folded = true end,
        getIsAIReadyToDrive = function() return true end,
        stopCurrentAIJob = function(_, msg)
            sim.stopped = true
            sim.message = msg
        end,
    }
    sim.vehicle = vehicle
    return sim
end

local function startStrategy()
    -- sim.startPosition = {x, z, angle}: the start marker of the AI menu, the job ends there (turned around)
    local p = sim.startPosition or {}
    local jobParameters = { startPosition = { getPosition = function() return p[1], p[2] end,
                                              getAngle = function() return p[3] end } }
    sim.s = AIDriveStrategyRockPicker({}, {})
    sim.s:setAIVehicle(sim.vehicle, jobParameters)
end

local function run(maxTicks, stopAt)
    sim.startTime = g_time
    startStrategy()
    sim.ticks = 0
    for _ = 1, maxTicks do
        sim.ticks = sim.ticks + 1
        g_updateLoopIndex = g_updateLoopIndex + 1
        g_time = g_time + 50
        sim.s:update(50)
        local _, _, _, speed = sim.s:getDriveData(50)
        sim.driveDataCalls = sim.driveDataCalls + 1
        if stopAt and stopAt(sim) then
            -- the player stops the helper: CpAIJob.stop with a stop message
            sim.stopped = true
            sim.message = { name = 'STOPPED_BY_USER' }
        end
        if sim.stopped then
            break
        end
        updateDischarge()
        if sim.dischargeState ~= 0 or sim.tipTime > 0 then
            if (speed or 0) > 0 then
                sim.movedWhileDischarging = sim.movedWhileDischarging + 1
            end
        else
            move(speed or 0)
        end
        if sim.stopped then
            break
        end
    end
    if os.getenv('RP_VERBOSE') then
        print(string.format('ticks %d, stopped %s %s, stones %d/%d, heaps %d, paths %s, lowered %d', sim.ticks,
                tostring(sim.stopped), sim.message and sim.message.name or '-', countStones(), sim.numStones,
                #sim.heaps, tostring(sim.numPaths), sim.numLowered))
        for _, l in ipairs(sim.log) do
            print('  ' .. l)
        end
    end
    if sim.stopped then
        -- CpAIJob.stop: onFinished, then the task deletes the strategy
        sim.s:onFinished(true)
        sim.s:delete()
    end
end

local function minDistanceToBoundary(p)
    local points = {}
    for _, v in ipairs(sim.boundary) do
        table.insert(points, { x = v.x, y = -v.z })
    end
    return G.distanceToBoundary(G.preparePolygon(points), p)
end

------------------------------------------------------------------------------------------------------------------------
--- Tests
------------------------------------------------------------------------------------------------------------------------
TestRockPickerStrategy = {}

--- Three patches, a hopper that holds less than the field: lanes, dumps on the inset ring, field clean.
function TestRockPickerStrategy:testPicksEveryStoneAndDumpsOnTheRing()
    newSim(120, 80, { capacity = 400 })
    addStones(30, 30, 40, 36)
    addStones(60, 20, 68, 28)
    addStones(85, 50, 95, 56)
    local total = countStones()
    run(40000)
    lu.assertTrue(sim.stopped, 'the job ended')
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0, 'stones left on the field')
    lu.assertEquals(sim.destroyedLitres, 0, 'picked while full')
    lu.assertEquals(sim.loweredWithTipOpen, 0, 'lowered with the tip open')
    lu.assertEquals(sim.movedWhileDischarging, 0, 'moved while the tip was open')
    lu.assertTrue(#sim.heaps >= math.ceil(total * LITRES_PER_SQM / sim.capacity) - 1, 'dumps')
    local dumped = 0
    for _, h in ipairs(sim.heaps) do
        dumped = dumped + h.litres
        local d = minDistanceToBoundary({ x = h.x, y = -h.z })
        lu.assertTrue(d >= C.DUMP_RING_INSET - 0.5, string.format('heap %.1f m from the edge', d))
    end
    lu.assertEquals(dumped + sim.fill, total * LITRES_PER_SQM)
    -- a dump that empties the hopper is not followed by a dump on top of the same heap
    for i = 1, #sim.heaps do
        for j = i + 1, #sim.heaps do
            local a, b = sim.heaps[i], sim.heaps[j]
            local d = math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2)
            lu.assertTrue(d >= 2 * sim.s.heapRadius, string.format('heaps %d and %d %.1f m apart', i, j, d))
        end
    end
    lu.assertFalse(sim.s.lockTable:holdsAnything(sim.s), 'locks released')
    lu.assertEquals(sim.samplerFarmId, 3, 'scans for the job farm')
    lu.assertEquals(sim.lastContext._allowReverse, false)
    lu.assertFalse(sim.detectorIgnoresHeaps, 'the sweep sees heaps')
    lu.assertFalse(sim.detectorSeesAllFillTypes, 'the sweep collision mask has no TERRAIN_DELTA (windrows)')
    lu.assertTrue(sim.sweepBoxes > 0, 'lanes are swept')
    lu.assertEquals(#sim.notifications, 1, 'one end notification')
    lu.assertEquals(sim.proximityChecks, sim.driveDataCalls, 'proximity sensors every update (E5)')
end

--- Many loads from one patch: every dump that empties the hopper goes to a new point, never on top of
--- the heap before it (the heap position is not cached from before the first dump).
function TestRockPickerStrategy:testEveryDumpGoesToANewPoint()
    newSim(120, 80, { capacity = 100 })
    addStones(30, 30, 50, 36)
    local dumps = {}
    local failedCandidates = 0
    local markFailed = RockPickerDumpSites.markFailed
    RockPickerDumpSites.markFailed = function(self, candidate)
        failedCandidates = failedCandidates + 1
        return markFailed(self, candidate)
    end
    local startDischarge = AIDriveStrategyRockPicker.startDischarge
    AIDriveStrategyRockPicker.startDischarge = function(self)
        table.insert(dumps, self.dumpCandidate)
        return startDischarge(self)
    end
    run(60000)
    AIDriveStrategyRockPicker.startDischarge = startDischarge
    RockPickerDumpSites.markFailed = markFailed
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertTrue(#sim.heaps >= 5, string.format('%d heaps', #sim.heaps))
    -- the next point comes from the session's last dump, not from walking back over the last heap
    -- (the E3 exit zone is longer than the E2 spacing, so the sweep rejects a few points after each heap)
    lu.assertTrue(failedCandidates <= 4 * #dumps, string.format('%d dump candidates rejected for %d dumps',
            failedCandidates, #dumps))
    -- on one row of one line, each dump point is a full spacing (E2) before the one before it
    local spacing = sim.s.dumpSites.params.spacing
    for i = 2, #dumps do
        local a, b = dumps[i - 1], dumps[i]
        if a.line == b.line and a.row == b.row then
            lu.assertTrue(a.s - b.s >= spacing - 1e-6, string.format('dump %d at s %.1f after s %.1f, spacing %.1f',
                    i, b.s, a.s, spacing))
        end
    end
    for i = 1, #sim.heaps do
        for j = i + 1, #sim.heaps do
            local a, b = sim.heaps[i], sim.heaps[j]
            local d = math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2)
            lu.assertTrue(d >= 2 * sim.s.heapRadius, string.format('heaps %d and %d %.1f m apart', i, j, d))
        end
    end
end

--- Another picker holds every dump line for longer than four waits: the lines are not given up for the job,
--- the picker dumps once they are free and finishes (E5: bounded wait, then the next candidate).
local function holdDumpLines(seconds)
    local other = { name = 'other picker' }
    local heldTicks = 0
    return function(sim)
        local s = sim.s
        if s.dumpSites and s.state == s.states.SELECTING_DUMP and heldTicks == 0 then
            for _, line in ipairs(s.dumpSites:getLines()) do
                s.lockTable:tryOccupyDumpSite(other, s.fieldKey .. ':' .. line.key)
            end
            heldTicks = 1
        elseif heldTicks > 0 then
            heldTicks = heldTicks + 1
            if heldTicks * 50 > seconds * 1000 then
                s.lockTable:releaseDumpSite(other)
            end
        end
        return false
    end
end

function TestRockPickerStrategy:testDumpLinesHeldByAnotherPicker()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    run(80000, holdDumpLines(250))
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
end

--- The other picker dumps on the very point this one waited for, then leaves the line: this one chooses again
--- from the session (the point after that dump), it does not drive to the old point (E5, F16).
function TestRockPickerStrategy:testAfterTheWaitTheDumpPointIsChosenAgain()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    local other = { name = 'other picker' }
    local held, waitedFor, released = false, nil, false
    local dumps = {}
    local startDischarge = AIDriveStrategyRockPicker.startDischarge
    AIDriveStrategyRockPicker.startDischarge = function(self)
        table.insert(dumps, self.dumpCandidate.key)
        return startDischarge(self)
    end
    run(80000, function(sim)
        local s = sim.s
        if s.dumpSites and s.state == s.states.SELECTING_DUMP and not held then
            for _, line in ipairs(s.dumpSites:getLines()) do
                s.lockTable:tryOccupyDumpSite(other, s.fieldKey .. ':' .. line.key)
            end
            held = true
        elseif held and not released and s.state == s.states.WAITING_FOR_DUMP_SITE then
            -- the other picker dumps on the point this one waits for and leaves the line
            waitedFor = s.dumpCandidate.key
            s.session.dumpSites[s.fieldKey] = RockPickerDumpSites.toSharedState(s.dumpCandidate)
            s.lockTable:releaseDumpSite(other)
            released = true
        end
        return false
    end)
    AIDriveStrategyRockPicker.startDischarge = startDischarge
    lu.assertTrue(released)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertNotEquals(dumps[1], waitedFor, 'dumped on the point the other picker used')
end

--- After the wait the session points to another line: the line waited for is left at once, so the other picker
--- may use it again.
function TestRockPickerStrategy:testTheWaitedLineIsLeftWhenAnotherIsChosen()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    local other = { name = 'other picker' }
    local held, released, waitedKey, stillHeld, prevState = false, false, nil, nil, nil
    run(80000, function(sim)
        local s = sim.s
        if s.dumpSites and s.state == s.states.SELECTING_DUMP and not held then
            for _, line in ipairs(s.dumpSites:getLines()) do
                s.lockTable:tryOccupyDumpSite(other, s.fieldKey .. ':' .. line.key)
            end
            held = true
        elseif held and not released and s.state == s.states.WAITING_FOR_DUMP_SITE then
            waitedKey = s:getDumpSiteKey(s.dumpCandidate)
            -- the session's last dump is on another line now
            for _, line in ipairs(s.dumpSites:getLines()) do
                if s.fieldKey .. ':' .. line.key ~= waitedKey then
                    s.session.dumpSites[s.fieldKey] = { lineKey = line.key, row = 0, s = line.length }
                    break
                end
            end
            s.lockTable:releaseDumpSite(other)
            released = true
        elseif released and stillHeld == nil and prevState == s.states.WAITING_FOR_DUMP_SITE and
                s.state ~= s.states.WAITING_FOR_DUMP_SITE then
            stillHeld = s.lockTable:getDumpSiteOwner(waitedKey) == s
        end
        prevState = s.state
        return false
    end)
    lu.assertTrue(released)
    lu.assertFalse(stillHeld, 'the line waited for is still held')
    lu.assertEquals(sim.message.name, 'SUCCESS')
end

--- After the wait no point passes its checks in that update: the line waited for stays this picker's while it
--- goes on choosing on it, so the other picker can not take it back and make it wait again (bounded by the points
--- of the line; other lines let it go, see testTheWaitedLineIsLeftWhenAnotherIsChosen).
function TestRockPickerStrategy:testNoChoiceYetKeepsTheWaitedLine()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    local other = { name = 'other picker' }
    local held, released, waitedKey, stillHeld, prevState = false, false, nil, nil, nil
    local failSweeps = 0
    local isSweepClear = AIDriveStrategyRockPicker.isSweepClear
    AIDriveStrategyRockPicker.isSweepClear = function(self, ...)
        if failSweeps > 0 then
            failSweeps = failSweeps - 1
            return false
        end
        return isSweepClear(self, ...)
    end
    run(80000, function(sim)
        local s = sim.s
        if s.dumpSites and s.state == s.states.SELECTING_DUMP and not held then
            for _, line in ipairs(s.dumpSites:getLines()) do
                s.lockTable:tryOccupyDumpSite(other, s.fieldKey .. ':' .. line.key)
            end
            held = true
        elseif held and not released and s.state == s.states.WAITING_FOR_DUMP_SITE then
            waitedKey = s:getDumpSiteKey(s.dumpCandidate)
            s.lockTable:releaseDumpSite(other)
            -- the next candidates all fail their sweep, more than one update can check
            failSweeps = 2 * C.DUMP_CANDIDATES_PER_UPDATE
            released = true
        elseif released and stillHeld == nil and prevState == s.states.WAITING_FOR_DUMP_SITE then
            lu.assertEquals(s.state, s.states.SELECTING_DUMP)
            stillHeld = s.lockTable:getDumpSiteOwner(waitedKey) == s
        end
        prevState = s.state
        return false
    end)
    AIDriveStrategyRockPicker.isSweepClear = isSweepClear
    lu.assertTrue(released)
    lu.assertTrue(stillHeld, 'the line waited for was let go while choosing on it')
    lu.assertEquals(sim.message.name, 'SUCCESS')
end

--- After the wait the line waited for has no point left: the candidates move to another line and the waited line
--- is let go at once, even before a point on the other line passes its checks.
function TestRockPickerStrategy:testUsedUpWaitedLineIsLetGo()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    local other = { name = 'other picker' }
    local held, released, waitedKey, stillHeld, prevState = false, false, nil, nil, nil
    local failSweeps = 0
    local isSweepClear = AIDriveStrategyRockPicker.isSweepClear
    AIDriveStrategyRockPicker.isSweepClear = function(self, ...)
        if failSweeps > 0 then
            failSweeps = failSweeps - 1
            return false
        end
        return isSweepClear(self, ...)
    end
    run(80000, function(sim)
        local s = sim.s
        if s.dumpSites and s.state == s.states.SELECTING_DUMP and not held then
            for _, line in ipairs(s.dumpSites:getLines()) do
                s.lockTable:tryOccupyDumpSite(other, s.fieldKey .. ':' .. line.key)
            end
            held = true
        elseif held and not released and s.state == s.states.WAITING_FOR_DUMP_SITE then
            waitedKey = s:getDumpSiteKey(s.dumpCandidate)
            s.dumpSites:markLineFailed(s.dumpCandidate)
            s.lockTable:releaseDumpSite(other)
            failSweeps = 2 * C.DUMP_CANDIDATES_PER_UPDATE
            released = true
        elseif released and stillHeld == nil and prevState == s.states.WAITING_FOR_DUMP_SITE then
            stillHeld = s.lockTable:getDumpSiteOwner(waitedKey) == s
        end
        prevState = s.state
        return false
    end)
    AIDriveStrategyRockPicker.isSweepClear = isSweepClear
    lu.assertTrue(released)
    lu.assertFalse(stillHeld, 'the used up line waited for is still held')
    lu.assertEquals(sim.message.name, 'SUCCESS')
end

--- After the wait the session points to another line whose point fails its sweep: the line waited for still has
--- points, so it stays held (it is let go only when used up or when a point elsewhere is chosen).
function TestRockPickerStrategy:testFailedPointElsewhereKeepsTheWaitedLine()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    local other = { name = 'other picker' }
    local held, released, waitedKey, stillHeld, prevState = false, false, nil, nil, nil
    local failSweeps = 0
    local isSweepClear = AIDriveStrategyRockPicker.isSweepClear
    AIDriveStrategyRockPicker.isSweepClear = function(self, ...)
        if failSweeps > 0 then
            failSweeps = failSweeps - 1
            return false
        end
        return isSweepClear(self, ...)
    end
    run(80000, function(sim)
        local s = sim.s
        if s.dumpSites and s.state == s.states.SELECTING_DUMP and not held then
            for _, line in ipairs(s.dumpSites:getLines()) do
                s.lockTable:tryOccupyDumpSite(other, s.fieldKey .. ':' .. line.key)
            end
            held = true
        elseif held and not released and s.state == s.states.WAITING_FOR_DUMP_SITE then
            waitedKey = s:getDumpSiteKey(s.dumpCandidate)
            for _, line in ipairs(s.dumpSites:getLines()) do
                if s.fieldKey .. ':' .. line.key ~= waitedKey then
                    s.session.dumpSites[s.fieldKey] = { lineKey = line.key, row = 0, s = line.length }
                    break
                end
            end
            s.lockTable:releaseDumpSite(other)
            -- the point on the other line and the next ones fail, more than one update can check
            failSweeps = 2 * C.DUMP_CANDIDATES_PER_UPDATE
            released = true
        elseif released and stillHeld == nil and prevState == s.states.WAITING_FOR_DUMP_SITE then
            stillHeld = s.lockTable:getDumpSiteOwner(waitedKey) == s
        end
        prevState = s.state
        return false
    end)
    AIDriveStrategyRockPicker.isSweepClear = isSweepClear
    lu.assertTrue(released)
    lu.assertTrue(stillHeld, 'the line waited for was let go for a failed point elsewhere')
    lu.assertEquals(sim.message.name, 'SUCCESS')
end

--- Once the wait ends, the line is this picker's: the other picker can not take it back before it chose its point.
function TestRockPickerStrategy:testTheLineIsKeptAfterTheWait()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    local other = { name = 'other picker' }
    local held, released, grabbed, prevState = false, false, nil, nil
    run(80000, function(sim)
        local s = sim.s
        if s.dumpSites and s.state == s.states.SELECTING_DUMP and not held then
            for _, line in ipairs(s.dumpSites:getLines()) do
                s.lockTable:tryOccupyDumpSite(other, s.fieldKey .. ':' .. line.key)
            end
            held = true
        elseif held and not released and s.state == s.states.WAITING_FOR_DUMP_SITE then
            s.lockTable:releaseDumpSite(other)
            released = true
        elseif released and grabbed == nil and prevState == s.states.WAITING_FOR_DUMP_SITE and
                s.state ~= s.states.WAITING_FOR_DUMP_SITE then
            -- the other picker tries to take the line back right away
            grabbed = s.lockTable:tryOccupyDumpSite(other, s:getDumpSiteKey(s.dumpCandidate))
            if grabbed then
                s.lockTable:releaseDumpSite(other)
            end
        end
        prevState = s.state
        return false
    end)
    lu.assertTrue(released)
    lu.assertFalse(grabbed, 'the other picker took the line back')
    lu.assertEquals(sim.message.name, 'SUCCESS')
end

--- Straw windrows every 4 m across the field: only STONE heaps are obstacles of the sweep (E2), so the lanes
--- and the dumps still find their way.
function TestRockPickerStrategy:testWindrowsAreNoObstacle()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    sim.groundFill = {}
    for y = 2, 78, 4 do
        -- straw (a fruit windrow) and tedded alfalfa (named *_WINDROW, no fruit's windrow)
        local ft = (y % 8 == 2) and FillType.STRAW or FillType.DRYALFALFA_WINDROW
        for x = 0, 120, 1 do
            table.insert(sim.groundFill, { x = x, z = -y, litres = 50, fillType = ft })
        end
    end
    run(80000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertTrue(#sim.heaps >= 1)
end

--- The tip is opened and stays open (a mod holds it): the rig waits at most TIP_STATE_TIMEOUT_MS, then stops.
function TestRockPickerStrategy:testTipThatNeverClosesStopsTheJob()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 50, 36)
    local updateDischargeOriginal = updateDischarge
    local since
    updateDischarge = function()
        if since or sim.s.state == sim.s.states.DRIVING_TO_LANE then
            since = since or sim.ticks
            sim.dischargeState, sim.tipTime = 2, 1
        end
        updateDischargeOriginal()
    end
    run(20000)
    updateDischarge = updateDischargeOriginal
    lu.assertTrue(sim.stopped)
    lu.assertEquals(sim.message.name, 'UNKNOWN')
    lu.assertTrue((sim.ticks - since) * 50 <= C.TIP_STATE_TIMEOUT_MS + 1000)
end

--- The other picker never leaves: the wait ends after DUMP_SITE_MAX_WAITS waits with the rock picker full message.
function TestRockPickerStrategy:testDumpLinesHeldForever()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    run(80000, holdDumpLines(math.huge))
    lu.assertEquals(sim.message.name, AIMessageErrorRockPickerFull.name)
    lu.assertTrue(sim.ticks * 50 <= (C.DUMP_SITE_MAX_WAITS + 1) * C.DUMP_SITE_WAIT_MS + 120000, 'bounded')
end

--- An obstacle in front of the rig when all work is done: after the one forward move the job finishes with
--- success, as it does when no path to the finish position is found.
function TestRockPickerStrategy:testObstacleAtStartOnTheWayToTheFinish()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 50, 36)
    sim.startPosition = { 20, -60, 0 }
    sim.obstacleAtStartFor = function(s)
        return s.pathTarget and s.pathTarget.kind == 'finish'
    end
    run(40000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertTrue((sim.numObstaclesAtStart or 0) >= 1)
end

--- The tip never opens (the engine refuses the discharge): the job stops full after a few empty dumps, it does
--- not try every point of every dump line with a pathfinder run each.
function TestRockPickerStrategy:testDischargeNeverStarts()
    newSim(200, 120, { capacity = 200 })
    addStones(60, 50, 80, 56)
    local startDischargeToGround = FakeController.startDischargeToGround
    FakeController.startDischargeToGround = function() end
    local dumps = 0
    local startDischarge = AIDriveStrategyRockPicker.startDischarge
    AIDriveStrategyRockPicker.startDischarge = function(self)
        dumps = dumps + 1
        return startDischarge(self)
    end
    run(200000)
    FakeController.startDischargeToGround = startDischargeToGround
    AIDriveStrategyRockPicker.startDischarge = startDischarge
    lu.assertEquals(sim.message.name, AIMessageErrorRockPickerFull.name)
    lu.assertEquals(dumps, C.MAX_EMPTY_DUMPS_IN_ROW)
end

--- A vehicle parked next to the lane for 10 s: the proximity controller reports it on every update after its
--- first 7 s. That counts as one block per 7 s, not one per update, so the job goes on once it has left.
function TestRockPickerStrategy:testParkedVehicleReportedEveryUpdate()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 50, 36)
    local firstTick
    run(40000, function(sim)
        local s = sim.s
        if s.state == s.states.PICKING and not firstTick then
            firstTick = sim.ticks
        end
        if firstTick and (sim.ticks - firstTick) * 50 < 10000 then
            s:onBlockingVehicle({ name = 'parked' }, false)
        end
        return false
    end)
    lu.assertNotNil(firstTick)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
end

--- A STONE heap from an earlier session lies in the stone patch: the rig never drives over it (E2: STONE heaps
--- are obstacles of the sweep, the lanes that reach it are clipped or blocked).
function TestRockPickerStrategy:testOldHeapInThePatchIsNotDrivenOver()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 60, 36)
    local heap = { x = 45, z = -33, litres = 1000 }
    table.insert(sim.heaps, heap)
    local overruns = 0
    run(40000, function(sim)
        local p = tractorPose()
        local w = workCentre()
        for _, q in ipairs({ p, w }) do
            if math.sqrt((q.x - heap.x) ^ 2 + (q.y + heap.z) ^ 2) < 1.5 then
                overruns = overruns + 1
            end
        end
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(overruns, 0, 'drove over the old heap')
end

--- A manure heap in the patch is an obstacle like a STONE heap (only windrows are driven over).
function TestRockPickerStrategy:testManureHeapInThePatchIsNotDrivenOver()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 60, 36)
    sim.groundFill = { { x = 45, z = -33, litres = 5000, fillType = FillType.MANURE } }
    local overruns = 0
    run(40000, function(sim)
        local p = tractorPose()
        local w = workCentre()
        for _, q in ipairs({ p, w }) do
            if math.sqrt((q.x - 45) ^ 2 + (q.y - 33) ^ 2) < 1.5 then
                overruns = overruns + 1
            end
        end
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(overruns, 0, 'drove over the manure heap')
end

--- Right after a dump the pathfinder finds an obstacle at the start (the picker next to its heap): the forward
--- move is allowed, the heap under the back of the rig is not in its way.
function TestRockPickerStrategy:testForwardMoveAfterADump()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    local fired = 0
    sim.obstacleAtStartFor = function(s)
        if s.numDumps == 1 and fired == 0 and s.pathTarget and s.pathTarget.kind == 'lane' then
            fired = 1
            return true
        end
        return false
    end
    run(80000)
    lu.assertEquals(fired, 1)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
end

--- Someone opens the tip while the rig drives to a lane: the picker is not lowered before the tip is closed (E8).
function TestRockPickerStrategy:testNotLoweredWhileTipOpen()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 50, 36)
    local opened = false
    local updateDischargeOriginal = updateDischarge
    updateDischarge = function()
        -- just before the lowering point: on the next update the strategy would lower the picker
        local s = sim.s
        if not opened and s.state == s.states.DRIVING_TO_LANE and s.currentLane and
                s.ppc:getCurrentWaypointIx() >= (s.laneStartIx or 1) and
                s:getWorkCentreAlongLane(s.currentLane) >= -C.LOWER_BEFORE_FIRST_CELL - 1 then
            opened = true
            sim.dischargeState, sim.tipTime = 2, 1
        end
        updateDischargeOriginal()
    end
    -- the simulated rig may move with the tip open here: the strategy alone must keep the picker raised
    run(40000)
    updateDischarge = updateDischargeOriginal
    lu.assertTrue(opened)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(sim.loweredWithTipOpen, 0)
end

--- Someone opens the tip while the rig drives to the dump point: the rig stops and closes it first (E8).
function TestRockPickerStrategy:testTipOpenedOnTheWayToTheDump()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    local opened = false
    local updateDischargeOriginal = updateDischarge
    updateDischarge = function()
        if not opened and sim.s.state == sim.s.states.DRIVING_TO_DUMP then
            opened = true
            sim.dischargeState, sim.tipTime = 2, 1
        end
        updateDischargeOriginal()
    end
    run(40000)
    updateDischarge = updateDischargeOriginal
    lu.assertTrue(opened)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(sim.movedWhileDischarging, 0)
end

--- The player stops the helper in the middle of a lane: every lock of the session is released (E11).
function TestRockPickerStrategy:testStopMidLaneReleasesLocks()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 50, 36)
    run(40000, function(sim)
        return sim.s.state == sim.s.states.PICKING
    end)
    lu.assertEquals(sim.message.name, 'STOPPED_BY_USER')
    lu.assertEquals(sim.s.lockTable:getNumberOfLockedCells(sim.s), 0)
    lu.assertFalse(sim.s.lockTable:holdsAnything(sim.s))
end

--- The player stops the helper while it waits for a dump site that another picker uses.
function TestRockPickerStrategy:testStopWhileDumpingReleasesTheDumpSite()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    run(40000, function(sim)
        return sim.s.state == sim.s.states.DUMPING
    end)
    lu.assertEquals(sim.message.name, 'STOPPED_BY_USER')
    lu.assertFalse(sim.s.lockTable:holdsAnything(sim.s))
    lu.assertEquals(sim.dischargeState, 0, 'discharge switched off')
end

--- The heap grows up to the discharge: no progress, the next point is one spacing further up the line.
function TestRockPickerStrategy:testNoProgressMovesToTheNextPoint()
    newSim(120, 80, { capacity = 400, heapLimit = 150 })
    addStones(40, 30, 50, 38)
    run(60000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertTrue(#sim.heaps >= 3, 'several dump points')
    -- different dump points are at least a heap diameter apart
    for i = 1, #sim.heaps do
        for j = i + 1, #sim.heaps do
            local a, b = sim.heaps[i], sim.heaps[j]
            local d = math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2)
            lu.assertTrue(d >= 2 * sim.s.heapRadius, string.format('heaps %.1f m apart', d))
        end
    end
end

--- No land the farm may use for dumping: the rock picker full message, not the AutoDrive full message.
function TestRockPickerStrategy:testNoDumpSiteStopsWithRockPickerFull()
    newSim(120, 80, { capacity = 200, accessLand = function() return false end })
    addStones(30, 30, 45, 40)
    local dumps = 0
    local startDischarge = AIDriveStrategyRockPicker.startDischarge
    AIDriveStrategyRockPicker.startDischarge = function(self)
        dumps = dumps + 1
        return startDischarge(self)
    end
    run(40000)
    AIDriveStrategyRockPicker.startDischarge = startDischarge
    lu.assertEquals(dumps, 0, 'no dump on land the farm may not use (E14 checks before driving there)')
    lu.assertTrue(sim.stopped)
    lu.assertEquals(sim.message.name, AIMessageErrorRockPickerFull.name)
    lu.assertNotEquals(sim.message.name, AIMessageErrorIsFull.name)
    lu.assertEquals(sim.destroyedLitres, 0)
    lu.assertFalse(sim.s.lockTable:holdsAnything(sim.s))
end

function TestRockPickerStrategy:testNoStonesOnMap()
    newSim(60, 60, { mapHasStones = false })
    run(100)
    lu.assertEquals(sim.message.name, AIMessageErrorRockPickerNoStones.name)
end

function TestRockPickerStrategy:testStonesDisabled()
    newSim(60, 60, { stonesEnabled = false })
    addStones(20, 20, 30, 30)
    run(100)
    lu.assertEquals(sim.message.name, AIMessageErrorRockPickerNoStones.name)
end

function TestRockPickerStrategy:testNoStonesOnField()
    newSim(60, 60)
    run(1000)
    lu.assertEquals(sim.message.name, AIMessageErrorRockPickerNoStones.name)
end

--- Stones only on sown ground (the engine picks only on sowable ground): nothing pickable.
function TestRockPickerStrategy:testNothingPickable()
    newSim(60, 60, { sowable = false })
    addStones(20, 20, 30, 30)
    run(1000)
    lu.assertEquals(sim.message.name, AIMessageErrorRockPickerNoPickableStones.name)
end

--- Only thin stones (no cell above the 20 % cover of E6): no stones to pick, not the sown ground or land message.
function TestRockPickerStrategy:testOnlyThinStones()
    newSim(60, 60)
    -- a 3 m work width gives 3 m cells: one 1 m2 stone square is 11 % of a cell
    sim.rig.work.width = 3
    for ix = 20, 38, 4 do
        sim.stones[stoneKey(ix, 20)] = { x = ix + 0.5, y = 20.5 }
        sim.numStones = sim.numStones + 1
    end
    run(1000)
    lu.assertEquals(sim.message.name, AIMessageErrorRockPickerNoStones.name)
    lu.assertEquals(#sim.notifications, 1, 'the finish report gives the thin area')
end

--- The scan predicts half the real litres: the hopper fills during a pass, the pass ends at 1 % free (D10) and
--- no stone is picked while full (the engine destroys them then).
function TestRockPickerStrategy:testFullDuringAPass()
    newSim(160, 100, { capacity = 300 })
    sim.predictFactor = 0.5
    addStones(40, 40, 70, 46)
    run(200000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(sim.destroyedLitres, 0, 'picked while full')
    lu.assertEquals(countStones(), 0)
end

--- No access to the land (contract ended, land not owned): nothing pickable.
function TestRockPickerStrategy:testNoAccess()
    newSim(60, 60, { accessible = false })
    addStones(20, 20, 30, 30)
    run(1000)
    lu.assertEquals(sim.message.name, AIMessageErrorRockPickerNoPickableStones.name)
end

--- A tree at the end of a long patch: the lanes are clipped before their lead-in, lane and exit zone (E3) reach
--- the tree, the rest is left over as blocked, the job ends.
function TestRockPickerStrategy:testObstacleInPatch()
    newSim(140, 80, { capacity = 4000 })
    addStones(30, 30, 80, 36)
    table.insert(sim.obstacles, { x = 76, y = 33, r = 1 })
    run(40000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue(countStones() > 0, 'stones near the tree are left')
    lu.assertTrue(countStones() < sim.numStones / 2, 'most stones picked')
    local _, byReason = sim.s.ledger:getAreas()
    lu.assertTrue((byReason[RockPickerLedger.BLOCKED] or 0) > 0, 'left over as blocked')
    lu.assertEquals(sim.destroyedLitres, 0)
end

--- A tree in the middle of a short patch: no lane has room for its exit zone in either direction (E3), the
--- patch is left over as blocked and the job still ends with success.
function TestRockPickerStrategy:testObstacleBlocksShortPatch()
    newSim(120, 80, { capacity = 2000 })
    addStones(30, 30, 50, 36)
    table.insert(sim.obstacles, { x = 40, y = 33, r = 1 })
    run(40000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    local total, byReason = sim.s.ledger:getAreas()
    lu.assertEquals(total, byReason[RockPickerLedger.BLOCKED], 'all left over is blocked')
    lu.assertEquals(sim.destroyedLitres, 0)
end

--- A cell that keeps its stones (the picker misses it) is blacklisted after two passes, the job ends.
function TestRockPickerStrategy:testCellThatKeepsStonesIsBlacklisted()
    newSim(120, 80, { capacity = 2000 })
    addStones(30, 30, 40, 36)
    -- stones that the simulated picker never picks: refilled every tick
    local stubborn = { x = 34.5, y = 32.5 }
    local refill = function()
        sim.stones[stoneKey(34, 32)] = stubborn
    end
    refill()
    -- run with a refill hook in the discharge step
    local updateDischargeOriginal = updateDischarge
    updateDischarge = function()
        refill()
        updateDischargeOriginal()
    end
    run(40000)
    updateDischarge = updateDischargeOriginal
    lu.assertEquals(sim.message.name, 'SUCCESS')
    local total, byReason = sim.s.ledger:getAreas()
    lu.assertTrue((byReason[RockPickerLedger.BLACKLISTED] or 0) > 0, 'blacklisted')
end

------------------------------------------------------------------------------------------------------------------------
--- Fix rows of the first in-game run (ab-1220-e, 2026-12-20)
------------------------------------------------------------------------------------------------------------------------

--- A pathfinder node in the pure frame (State3D: x, y = -z, t, tTrailer, d).
local function pathNode(x, y, t, d)
    return { x = x, y = y, t = t, tTrailer = t, d = d or 0 }
end

--- In game the rig left the field on the way to a lane and to the dump (43 samples, worst 9.28 m): the CP
--- pathfinder only charges a penalty off any field and checks the tractor's position. Every path of the job
--- now carries a node check that keeps the whole rig, picker 2.6 m to the right, in this field.
function TestRockPickerStrategy:testEveryPathKeepsTheRigInTheField()
    newSim(120, 80, { capacity = 400 })
    addStones(30, 30, 40, 36)
    addStones(85, 50, 95, 56)
    run(40000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue(#sim.contexts >= 3, 'paths')
    local kinds = {}
    for _, c in ipairs(sim.contexts) do
        kinds[c.kind] = true
        local isValid = c.context._nodeValidator
        lu.assertNotNil(isValid, 'path to ' .. tostring(c.kind) .. ' without the node check')
        -- 3 m from the west edge heading south: the picker (right) is over the edge; heading north it is not
        lu.assertFalse(isValid(pathNode(3, 40, -math.pi / 2)), 'picker off the field')
        lu.assertTrue(isValid(pathNode(3, 40, math.pi / 2)), 'picker toward the field')
        lu.assertFalse(isValid(pathNode(-1, 40, math.pi / 2)), 'tractor off the field')
        lu.assertTrue(isValid(pathNode(60, 40, 0)), 'field centre')
    end
    lu.assertTrue(kinds.lane and kinds.dump, 'lane and dump paths checked')
end

--- In game the picker drove over the first heap on the way to the next lane (samples 2 to 6 of ab-1220-f).
--- After a dump every path treats the job's heaps as discs to keep off, except the fresh heap under the back
--- of the picker at the start of the path, which the rig drives away from.
function TestRockPickerStrategy:testPathsAfterADumpKeepOffTheHeaps()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    run(40000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue(#sim.heaps >= 2, 'dumps')
    local checked = 0
    for _, c in ipairs(sim.contexts) do
        if c.numHeaps > 0 then
            local isValid = c.context._nodeValidator
            local h = sim.heaps[1]
            -- the tractor on the first heap, far along the path
            lu.assertFalse(isValid(pathNode(h.x, -h.z, 0, 100)), 'over a heap')
            -- the start pose of the path is valid, also right after a dump with the heap under the picker
            lu.assertTrue(isValid(pathNode(c.pose.x, c.pose.y, G.toAngle(c.u), 0)), 'start pose')
            checked = checked + 1
        end
    end
    lu.assertTrue(checked > 0, 'paths after a dump')
    lu.assertTrue(#sim.s:getKnownHeaps() >= 1, 'heaps known to the session')
end

--- The boundary detection ended without a polygon (start position off the field): before, the helper waited
--- for ever in WAITING_FOR_FIELD_BOUNDARY_DETECTION. Now it stops with a message after a short grace.
function TestRockPickerStrategy:testNoFieldBoundaryStops()
    newSim(120, 80, { boundaryAfterMs = math.huge, detectionRunning = false })
    addStones(30, 30, 40, 36)
    run(2000)
    lu.assertTrue(sim.stopped, 'the job ended')
    lu.assertEquals(sim.message.name, 'CP_ERROR_ROCK_PICKER_NO_FIELD_BOUNDARY')
    lu.assertTrue(sim.ticks * 50 > C.FIELD_BOUNDARY_GRACE_MS, 'not before the grace')
    lu.assertTrue(sim.ticks * 50 <= C.FIELD_BOUNDARY_GRACE_MS + 100, 'right after the grace')
    -- it tried a detection once before giving up
    lu.assertEquals(sim.numDetections, 1)
end

--- In game (ab-1220-f) the second picker of the two picker run was started without the AI menu's check: no
--- boundary, no detection, and it waited in WAITING_FOR_FIELD_BOUNDARY_DETECTION until the game was killed.
--- It now starts the detection itself, at the job's field position, and works.
function TestRockPickerStrategy:testStartsTheDetectionWhenNoneRuns()
    newSim(120, 80, { onlyAfterDetection = true, detectionRunning = false })
    addStones(30, 30, 40, 36)
    run(40000)
    lu.assertEquals(sim.numDetections, 1)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
end

--- A detection that never ends is bounded too.
function TestRockPickerStrategy:testFieldBoundaryDetectionThatNeverEnds()
    newSim(120, 80, { boundaryAfterMs = math.huge, detectionRunning = true })
    addStones(30, 30, 40, 36)
    run(3000)
    lu.assertTrue(sim.stopped, 'the job ended')
    lu.assertEquals(sim.message.name, 'CP_ERROR_ROCK_PICKER_NO_FIELD_BOUNDARY')
    lu.assertTrue(sim.ticks * 50 > C.FIELD_BOUNDARY_TIMEOUT_MS, 'not before the timeout')
end

--- A detection that takes a few seconds is waited for: the job then runs as usual.
function TestRockPickerStrategy:testSlowFieldBoundaryIsWaitedFor()
    newSim(120, 80, { boundaryAfterMs = 5000, detectionRunning = true })
    addStones(30, 30, 40, 36)
    run(40000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
end

os.exit(lu.LuaUnit.run())
