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
require('RockPickerSession')
require('RockPickerDischargeMonitor')
require('RockPickerDumpSites')
require('RockPickerScanner')
-- the engine's event base class, for scripts/events/RockPickerReportEvent.lua
Event = { new = function(mt) return setmetatable({}, mt) end }
function Class(class) return { __index = class } end
function InitEventClass() end
package.path = package.path .. ";../events/?.lua"
pcall(require, 'RockPickerReportEvent')
-- the real Dubins solver (pathfinder/Dubins.lua) for the manoeuvre tests (newSim option realDubins), hidden otherwise
package.path = package.path .. ";../pathfinder/?.lua"
-- Dubins.lua takes math.atan2 as an upvalue (the game's Lua 5.1); Lua 5.3+ has only math.atan
math.atan2 = math.atan2 or math.atan
require('AnalyticSolution')
require('Dubins')
local RealDubinsSolver = DubinsSolver
DubinsSolver = nil

local G = RockPickerGeometry
local C = RockPickerConstants

------------------------------------------------------------------------------------------------------------------------
--- Engine stand-ins
------------------------------------------------------------------------------------------------------------------------
local sim

g_updateLoopIndex = 0
g_time = 0
FillType = { STONE = 7, UNKNOWN = 0, STRAW = 20, MANURE = 30, SNOW = 31, DRYGRASS_WINDROW = 21, DRYALFALFA_WINDROW = 22 }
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
            return 'left %.0f, unpickable %.0f, unreachable %.0f, under heaps %.0f, next to objects %.0f, sparse %.0f, ' ..
                    'blocked %.0f'
        elseif key == 'CP_rockPicker_finishReportLarge' then
            return 'Large rocks left: %.0f m2, unpickable %.0f, unreachable %.0f, under heaps %.0f, next to objects %.0f, ' ..
                    'sparse %.0f, blocked %.0f'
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
        for _, ft in ipairs({ FillType.STONE, FillType.STRAW, FillType.MANURE, FillType.SNOW, FillType.DRYALFALFA_WINDROW }) do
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
                 { index = 3, fillTypeIndex = FillType.MANURE }, { index = 5, fillTypeIndex = FillType.SNOW }, { index = 4, fillTypeIndex = FillType.DRYGRASS_WINDROW },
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
    --- CpMathUtil.lua: 0, step, 2 step, ... and the end (for the real Dubins waypoints)
    getSeries = function(s, e, step)
        local r, x = {}, s
        while x < e do
            table.insert(r, x)
            x = x + step
        end
        table.insert(r, e)
        return r
    end,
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
    -- the debug boxes of colliding checks (PathfinderUtil.lua:29, 759-763); upstream clears them only when a
    -- search starts (PathfinderUtil.lua:445, 489)
    overlapBoxes = {},
    addOverlapBox = function(x, y, z, xRot, yRot, zRot, width, height, length)
        table.insert(PathfinderUtil.overlapBoxes, { x = x, y = y, z = z, width = width, length = length })
    end,
    dubinsSolver = {
        solve = function(_, start, goal, r)
            sim.numDubins = (sim.numDubins or 0) + 1
            local d = math.sqrt((goal.x - start.x) ^ 2 + (goal.y - start.y) ^ 2)
            return { getLength = function() return d end }
        end
    },
    --- the analytic (direct) path: a straight line, 1 m steps; none where the sim blocks direct courses
    --- (sim.directBlocked) or the approach (options.noPathTo)
    findAnalyticPathFromStartToGoal = function(solver, start, goal, r)
        sim.numAnalytic = (sim.numAnalytic or 0) + 1
        if sim.directBlocked or (sim.noPathTo and sim.noPathTo(goal)) then
            return nil, math.huge
        end
        local dx, dy = goal.x - start.x, goal.y - start.y
        local d = math.sqrt(dx * dx + dy * dy)
        local t = d > 1e-6 and (math.atan2 or math.atan)(dy, dx) or goal.t
        local path, n = {}, math.max(1, math.ceil(d))
        for i = 0, n do
            table.insert(path, { x = start.x + dx * i / n, y = start.y + dy * i / n, t = i == n and goal.t or t })
        end
        return path, d
    end,
    --- a search from any start pose (the prepared approach), done after two resumes; the same goal and
    --- approach rules as findPathToGoal
    startPathfinding = function(vehicle, start, goal, constraints, allowReverse, mustBeAccurate, maxIterations)
        sim.numBackgroundSearches = (sim.numBackgroundSearches or 0) + 1
        sim.lastMaxIterations = maxIterations
        local validator = constraints.context._nodeValidator
        local resumes = 0
        local pathfinder = {}
        function pathfinder:resume()
            resumes = resumes + 1
            sim.numResumes = (sim.numResumes or 0) + 1
            if resumes < 2 then
                return { done = false }
            end
            if (validator and not validator({ x = goal.x, y = goal.y, t = goal.t, tTrailer = goal.t, d = 0 }, true)) or
                    (sim.noPathTo and sim.noPathTo(goal)) then
                return { done = true }
            end
            local path = {}
            for i = 0, 4 do
                table.insert(path, { x = start.x + (goal.x - start.x) * i / 4, y = start.y + (goal.y - start.y) * i / 4 })
            end
            return { done = true, path = path }
        end
        return pathfinder, { done = false }
    end,
    getVehiclePositionAsState3D = function(vehicle)
        local p, u = tractorPose()
        return State3D(p.x, p.y, G.toAngle(u))
    end,
}

PathfinderConstraints = CpObject()
function PathfinderConstraints:init(context)
    self.context = context
end

PathfinderContext = CpObject()
function PathfinderContext:shiftTowedImplementBox(v)
    self._shiftTowedImplementBox = v
    return self
end
function PathfinderContext:maxIterations(v)
    self._maxIterations = v
    return self
end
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
    -- obstacles with o.vehicle (another rig, sim.addOtherRig) are not hits when that vehicle is ignored
    self.ignored = {}
    for _, v in ipairs(vehiclesToIgnore or {}) do
        self.ignored[v] = true
    end
    sim.detectorIgnoresHeaps = sim.detectorIgnoresHeaps or ignoreFruitHeaps
    -- PathfinderCollisionDetector.lua:35: nil means the default flags, without TERRAIN_DELTA. With that bit the
    -- overlap box hits the terrain at any heap, and any fill type there counts (PathfinderCollisionDetector.lua:86-88)
    -- TERRAIN_DELTA is one bit: test it without bit32 (gone in Lua 5.3+)
    local mask = collisionMask or CpUtil.getDefaultCollisionFlags()
    self.seesHeaps = math.floor(mask / CollisionFlag.TERRAIN_DELTA) % 2 == 1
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
    -- a hit records a debug box, as PathfinderCollisionDetector.lua:124-125 does
    local function hit()
        PathfinderUtil.addOverlapBox(node.x, 0, node.z, 0, node.ry, 0, params.width, 1, params.length)
        return 1
    end
    for _, o in ipairs(sim.obstacles) do
        if not (o.vehicle and self.ignored[o.vehicle]) and inBox(o, o.r) then
            return hit()
        end
    end
    if self.seesHeaps then
        for _, list in ipairs({ sim.heaps, sim.groundFill or {} }) do
            for _, h in ipairs(list) do
                if inBox({ x = h.x, y = -h.z }, 1) then
                    return hit()
                end
            end
        end
    end
    return 0
end

--- A straight course through world points, every step m.
Course = CpObject()
function Course:init(vehicleOrPoints, waypoints)
    -- Course(points) here, Course(vehicle, waypoints, temporary) in the strategy
    self.points = waypoints or vehicleOrPoints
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
--- CP's straight reverse course: from the rig straight back (reverse waypoints)
function Course.createStraightReverseCourse(vehicle, length)
    local points = {}
    for i = 0, math.ceil(length) do
        table.insert(points, { x = sim.x - sim.dx * i, z = sim.z - sim.dz * i, rev = true })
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
function Course:isReverseAt(ix)
    return self.points[ix] ~= nil and self.points[ix].rev == true
end
function Course:isForwardOnly()
    for _, p in ipairs(self.points) do
        if p.rev then
            return false
        end
    end
    return true
end
function Course:draw()
end
--- the real Course's dToHere: the distance along the waypoints from the first one
function Course:getDistanceFromFirstWaypoint(ix)
    local d = 0
    for i = 2, math.min(ix, #self.points) do
        local a, b = self.points[i - 1], self.points[i]
        d = d + math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
    end
    return d
end
function Course:getDistanceBetweenWaypoints(a, b)
    return math.abs(self:getDistanceFromFirstWaypoint(a) - self:getDistanceFromFirstWaypoint(b))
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
        -- sim.lookahead: the index is that of the first waypoint at least this far from the tractor, as the pure
        -- pursuit's current waypoint runs ahead of the vehicle (nil: the waypoint the sim drives to)
        getCurrentWaypointIx = function()
            local ix, points = sim.ix, sim.course and sim.course.points
            if sim.lookahead and points then
                while points[ix + 1] and (points[ix].x - sim.x) ^ 2 + (points[ix].z - sim.z) ^ 2 < sim.lookahead ^ 2 do
                    ix = ix + 1
                end
            end
            return ix
        end,
        getGoalPointPosition = function() return sim.x, 0, sim.z end,
        -- the waypoint the sim drives to is a reverse one (a path of the reverse fallback)
        isReversing = function() return sim.course ~= nil and sim.course.points[sim.ix] ~= nil and
                sim.course.points[sim.ix].rev == true end,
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
InfoTextManager = { WAITING_FOR_FIELD_BOUNDARY_DETECTION = 'waiting' }
function AIDriveStrategyCourse:setInfoText()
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
--- AIDriveStrategyCourse.lua:608-615: the reverse driver's goal point and speed
function AIDriveStrategyCourse:getReverseDriveData()
    sim.reverseDriveDataCalls = (sim.reverseDriveDataCalls or 0) + 1
    local wp = sim.course and sim.course.points[sim.ix]
    return wp and wp.x or sim.x, wp and wp.z or sim.z, 5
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
    if not sim.lowered then
        sim.loweredAtMs = g_time
    end
    sim.lowered = true
    sim.numLowered = sim.numLowered + 1
    -- sim.loweringLag: metres driven after the command before the picker picks (the lowering animation)
    sim.sinceLowered = 0
    local lane = sim.s and sim.s.currentLane
    if lane then
        table.insert(sim.lowerings, { s = sim.s:getWorkCentreAlongLane(lane), lane = lane })
    end
end
function AIDriveStrategyCourse:raiseImplements()
    local lane = sim.s and sim.s.currentLane
    if sim.lowered and lane and sim.s.state == sim.s.states.PICKING then
        table.insert(sim.raises, { s = sim.s:getWorkCentreAlongLane(lane), lane = lane })
    end
    if sim.lowered then
        sim.raisedAtMs = g_time
    end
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
--- sim.readyAfterMs: the work area is ready this long after the lowering command (0 if nil); sim.neverReady: never
-- sim.foldedUntilMs: the picker is folded until this long after the start (the AI start events unfold it)
local function isSimFolded()
    return sim.foldedUntilMs and g_time - sim.startTime < sim.foldedUntilMs
end
local function isSimReady()
    return sim.lowered and not sim.neverReady and not isSimFolded() and
            g_time - (sim.loweredAtMs or 0) >= (sim.readyAfterMs or 0)
end
function FakeController:isWorkAreaReady()
    if isSimReady() then
        return true
    end
    return false, isSimFolded() and 'fold position' or (sim.lowered and 'still lowering' or 'not lowered')
end
--- sim.raiseMs: the picker is up this long after the raise command (0 if nil; never raised: it is up)
function FakeController:isRaised()
    return not sim.lowered and g_time - (sim.raisedAtMs or -math.huge) >= (sim.raiseMs or 0)
end
function FakeController:measureRig()
    return sim.rig
end
function FakeController:canDischargeToGround()
    return not sim.noGroundDischarge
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

--- value: the stone density value, 2 small, 3 medium (the default), 4 big (StoneSystem min 2, max 4)
local function addStones(x0, y0, x1, y1, value)
    for ix = x0, x1 - 1 do
        for iy = y0, y1 - 1 do
            if not sim.stones[stoneKey(ix, iy)] then
                sim.stones[stoneKey(ix, iy)] = { x = ix + 0.5, y = iy + 0.5, value = value }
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

--- Stones left in cells the ledger does not report as out of reach (or with another reason): silent misses. A cell
--- reports the area of its scan, so a cell that was picked in part still counts its stones by cell, not by area.
local function countUnreportedStones()
    local size, n = sim.s.cellSize, 0
    for _, st in pairs(sim.stones) do
        local key = RockPickerPlanner.createCell(math.floor(st.x / size), math.floor(st.y / size), size, 0, 0).key
        local e = sim.s.ledger.entries[key]
        if not (e and e.excluded) then
            n = n + 1
        end
    end
    return n
end

--- As RockPickerScanner.createEngineSampler: with sim.samplerLargeOnly the areas are those of the stones above the
--- small value 2, the litres those of all stones of the cell.
local function sampler(x0, y0, size)
    local area, all = 0, 0
    for ix = math.floor(x0), math.ceil(x0 + size) - 1 do
        for iy = math.floor(y0), math.ceil(y0 + size) - 1 do
            local s = sim.stones[stoneKey(ix, iy)]
            if s and s.x >= x0 and s.x < x0 + size and s.y >= y0 and s.y < y0 + size then
                all = all + 1
                if not sim.samplerLargeOnly or (s.value or 3) > 2 then
                    area = area + 1
                end
            end
        end
    end
    if area == 0 then
        return nil
    end
    -- sim.predictFactor < 1: the scan predicts fewer litres than the work area picks (thin stones next to a lane)
    return { stoneArea = area, pickableArea = sim.sowable and area or 0,
             litres = all * LITRES_PER_SQM * (sim.predictFactor or 1),
             accessible = sim.accessible }
end

RockPickerScanner.createEngineSampler = function(picker, farmId, largeOnly)
    sim.samplerFarmId = farmId
    sim.samplerLargeOnly = largeOnly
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
            -- s.stuck: a stone the work area passes without picking it (a pick failure)
            if s and not s.stuck then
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
    local current = sim.course and sim.course.points[sim.ix]
    if current and current.rev then
        if sim.lowerOnReverse and not sim.loweredOnReverse then
            -- someone lowers the picker as the reverse part starts: the guard must raise it before moving
            sim.loweredOnReverse = true
            sim.lowered = true
            return
        end
        if speed > 0 then
            sim.reverseMoves = (sim.reverseMoves or 0) + 1
            if sim.lowered then
                sim.movedLoweredInReverse = (sim.movedLoweredInReverse or 0) + 1
            elseif g_time - (sim.raisedAtMs or -math.huge) < (sim.raiseMs or 0) then
                -- raise commanded, the picker not up yet (the engine's getIsLowered is already false)
                sim.movedRisingInReverse = (sim.movedRisingInReverse or 0) + 1
            end
        end
    end
    if not sim.course or speed <= 0 then
        return
    end
    if sim.lowered and not isSimReady() then
        -- forward motion with the picker lowered but not working yet (the pick cycle forbids it, except on a
        -- lowered approach on the same line)
        sim.movedBeforeReady = (sim.movedBeforeReady or 0) + 1
    end
    if not sim.lowered and not (g_time - (sim.raisedAtMs or -math.huge) >= (sim.raiseMs or 0)) then
        sim.movedWhileRising = (sim.movedWhileRising or 0) + 1
        sim.topSpeedWhileRising = math.max(sim.topSpeedWhileRising or 0, speed)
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
            sim.sinceLowered = (sim.sinceLowered or 0) + d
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
            sim.sinceLowered = (sim.sinceLowered or 0) + budget
            budget = 0
        end
        if sim.lowered and isSimReady() and (sim.sinceLowered or 0) >= (sim.loweringLag or 0) then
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

--- Is the world point in the sim's field boundary (sim.boundary, x/z points)?
local function isInSimField(x, z)
    local inside, b = false, sim.boundary
    local j = #b
    for i = 1, #b do
        if ((b[i].z > z) ~= (b[j].z > z)) and x < (b[j].x - b[i].x) * (z - b[i].z) / (b[j].z - b[i].z) + b[i].x then
            inside = not inside
        end
        j = i
    end
    return inside
end

--- A rectangular field 0..w x 0..h in the pure frame (world z = -y). Around it is land the farm may not use
--- (the rig keeps to the field as before C.ALLOW_OUTSIDE_FIELD) unless options.outsideClear: the farm's own clear
--- ground next to the field.
local KEEP_LOWERED_MAX_HOP = RockPickerConstants.KEEP_LOWERED_MAX_HOP
local function newSim(w, h, options)
    options = options or {}
    -- options.noLoweredHops: the picker is raised at every lane end (the rows that test one lowering per lane)
    RockPickerConstants.KEEP_LOWERED_MAX_HOP = options.noLoweredHops and 0 or KEEP_LOWERED_MAX_HOP
    DubinsSolver = options.realDubins and RealDubinsSolver or nil
    -- AIVehicleUtil.getAIToolReverserDirectionNode: the tool's reverser node (options.reverserNode)
    AIVehicleUtil = { getAIToolReverserDirectionNode = function() return options.reverserNode end }
    sim = {
        stones = {}, numStones = 0, heaps = {}, obstacles = {}, log = {}, nodes = nodes,
        x = 10, z = -10, dx = 1, dz = 0,
        fill = 0, capacity = options.capacity or 400, destroyedLitres = 0,
        dischargeState = 0, tipTime = 0, heapLimit = options.heapLimit or math.huge,
        lowered = false, numLowered = 0, lowerings = {}, raises = {}, loweredWithTipOpen = 0, movedWhileDischarging = 0,
        sweepBoxes = 0, stopped = false, rig = rig(), proximityChecks = 0, driveDataCalls = 0,
        mapHasStones = options.mapHasStones ~= false, sowable = options.sowable ~= false,
        accessible = options.accessible ~= false,
        accessLand = options.accessLand or function(x, z) return options.outsideClear or isInSimField(x, z) end,
        notifications = {}, contexts = {}, noPathTo = options.noPathTo,
    }
    sim.boundary = { { x = 0, y = 0, z = 0 }, { x = w, y = 0, z = 0 }, { x = w, y = 0, z = -h }, { x = 0, y = 0, z = -h } }
    g_currentMission = {
        stoneSystem = { getMapHasStones = function() return sim.mapHasStones end },
        missionInfo = { stonesEnabled = options.stonesEnabled ~= false },
        accessHandler = { canFarmAccessLand = function(_, farmId, x, z) return sim.accessLand(x, z) end },
        addIngameNotification = function(_, t, text) table.insert(sim.notifications, text) end,
        terrainRootNode = 'terrain',
        vehicleSystem = { vehicles = {} },
    }
    -- options.pickerSpeedLimit: the picker's vehicle.base.speedLimit (Vehicle:getRawSpeedLimit)
    sim.picker = { name = 'picker', getIsAccessibleAtWorldPosition = function() return sim.accessible end,
                   getIsLowered = function() return sim.lowered end,
                   getRawSpeedLimit = function() return options.pickerSpeedLimit or math.huge end,
                   -- options.foldable: the picker's spec_foldable (fold-middle lowering)
                   spec_foldable = options.foldable }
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
            -- HybridAStar:initRun checks the goal first, the trailer ignored: an invalid goal fails at once
            local validator = context._nodeValidator
            if validator and not validator({ x = goal.x, y = goal.y, t = goal.t, tTrailer = goal.tTrailer or goal.t, d = 0 }, true) then
                sim.numGoalInvalid = (sim.numGoalInvalid or 0) + 1
                ctrl.success(ctrl.object, ctrl, false, nil, true)
                return
            end
            -- sim.reversePathTo(goal): a search that may reverse finds a path there: 6 m back, then forward
            if context._allowReverse then
                sim.numReverseSearches = (sim.numReverseSearches or 0) + 1
                if sim.reversePathTo and sim.reversePathTo(goal) then
                    local points = {}
                    for i = 0, 6 do
                        table.insert(points, { x = sim.x - sim.dx * i, z = sim.z - sim.dz * i, rev = i > 0 })
                    end
                    local bx, bz = points[#points].x, points[#points].z
                    local forward = Course.createFromTwoWorldPositions(nil, bx, bz, goal.x, -goal.y, 0, 0, 0, 1)
                    for i = 2, #forward.points do
                        table.insert(points, forward.points[i])
                    end
                    ctrl.success(ctrl.object, ctrl, true, Course(points))
                    return
                end
            end
            -- options.noPathTo(goal): the search finds no path there (a blocked approach), goal valid
            if sim.noPathTo and sim.noPathTo(goal) then
                sim.numNoPath = (sim.numNoPath or 0) + 1
                ctrl.success(ctrl.object, ctrl, false, nil, false)
                return
            end
            -- synchronous like the FS25 pathfinder (no coroutines): the callback runs inside this call
            local course = Course.createFromTwoWorldPositions(nil, sim.x, sim.z, goal.x, -goal.y, 0, 0, 0, 3)
            ctrl.success(ctrl.object, ctrl, true, course)
        end,
    }
    local vehicle = {
        name = 'tractor', rootNode = 'root',
        settings = { fieldSpeed = setting(options.fieldSpeed or 20), fieldWorkSpeed = setting(options.fieldWorkSpeed or 8),
                     turnSpeed = setting(6), avoidFruit = setting(true) },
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
            -- over once it has delivered
            if options.boundaryAfterMs and g_time - sim.startTime >= options.boundaryAfterMs then
                return false
            end
            return options.detectionRunning == true
        end,
        cpDetectFieldBoundary = function(_, x, z)
            sim.detection = { x = x, z = z }
            sim.numDetections = (sim.numDetections or 0) + 1
        end,
        -- options.islands: island polygons in the format of sim.boundary
        cpGetIslandPolygons = function() return options.islands or {} end,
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
    -- sim.jobSpeeds = {pickingSpeed = , fieldTransitSpeed = , rockSize = }: the job's parameters (nil: none set)
    for name, v in pairs(sim.jobSpeeds or {}) do
        jobParameters[name] = setting(v)
    end
    -- sim.fieldPosition = {x, z}: the job's field position (nil: none)
    local f = sim.fieldPosition
    if f then
        jobParameters.fieldPosition = { getPosition = function() return f[1], f[2] end }
    end
    sim.s = AIDriveStrategyRockPicker({}, {})
    sim.s:setAIVehicle(sim.vehicle, jobParameters)
end

local function run(maxTicks, stopAt)
    sim.startTime = g_time
    sim.topSpeed = {}
    startStrategy()
    sim.ticks = 0
    for _ = 1, maxTicks do
        sim.ticks = sim.ticks + 1
        g_updateLoopIndex = g_updateLoopIndex + 1
        g_time = g_time + 50
        sim.s:update(50)
        local _, _, moveForwards, speed = sim.s:getDriveData(50)
        sim.driveDataCalls = sim.driveDataCalls + 1
        -- the top speed asked for in each state while moving (reverse moves apart), and on the lane approaches:
        -- 'pass' from the lead-in start on, 'short' a whole approach up to SHORT_MANEUVER_LENGTH, 'far' the rest
        if (speed or 0) > 0 then
            local key = sim.s.state and sim.s.state.name or '?'
            if moveForwards == false then
                key = 'REVERSE'
            elseif key == 'DRIVING_TO_LANE' or key == 'PICKING' then
                local c, lix = sim.s.course, sim.s.laneStartIx
                if sim.ix >= (lix or 1) then
                    key = 'pass'
                elseif c:getDistanceFromFirstWaypoint(lix) <= RockPickerConstants.SHORT_MANEUVER_LENGTH then
                    key = 'short'
                elseif c:getDistanceBetweenWaypoints(sim.ix, lix) > RockPickerConstants.PICKING_SPEED_APPROACH_DISTANCE then
                    key = 'far'
                else
                    key = 'near'
                end
            end
            sim.topSpeed[key] = math.max(sim.topSpeed[key] or 0, speed)
        end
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

--- Three patches, a hopper that holds less than the field: lanes, dumps next to the field, field clean.
function TestRockPickerStrategy:testPicksEveryStoneAndDumpsOnTheRing()
    newSim(120, 80, { capacity = 400, outsideClear = true })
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
        -- the heap's near edge DUMP_OUTSIDE_CLEARANCE out of the field
        local p = { x = h.x, y = -h.z }
        local d = minDistanceToBoundary(p)
        lu.assertFalse(G.isPointInPolygon(sim.s.field.boundary, p), 'a heap in the field')
        lu.assertTrue(d - sim.s.heapRadius >= C.DUMP_OUTSIDE_CLEARANCE - 0.5,
                string.format('heap %.1f m out, radius %.1f m', d, sim.s.heapRadius))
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
    lu.assertEquals(sim.samplerFarmId, 3, 'scans for the job farm')
    -- forward only: the searches forbid reversing, the direct courses are forward Dubins paths
    if sim.lastContext then
        lu.assertEquals(sim.lastContext._allowReverse, false)
    end
    lu.assertTrue(sim.s.stats.directDrives > 0, 'direct courses where the way is clear')
    lu.assertFalse(sim.detectorIgnoresHeaps, 'the sweep sees heaps')
    lu.assertFalse(sim.detectorSeesAllFillTypes, 'the sweep collision mask has no TERRAIN_DELTA (windrows)')
    lu.assertTrue(sim.sweepBoxes > 0, 'lanes are swept')
    lu.assertEquals(#sim.notifications, 1, 'one end notification')
    lu.assertEquals(sim.proximityChecks, sim.driveDataCalls, 'proximity sensors every update')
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
    -- (the exit zone is longer than the dump spacing, so the sweep rejects a few points after each heap)
    lu.assertTrue(failedCandidates <= 4 * #dumps, string.format('%d dump candidates rejected for %d dumps',
            failedCandidates, #dumps))
    -- on one row of one line, each dump point is a full spacing before the one before it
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

--- Straw windrows every 4 m across the field: only STONE heaps are obstacles of the sweep, so the lanes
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

--- An obstacle in front of the rig when all work is done: after the one forward move the job finishes with
--- success, as it does when no path to the finish position is found.
function TestRockPickerStrategy:testObstacleAtStartOnTheWayToTheFinish()
    newSim(120, 80, { capacity = 4000 })
    -- the pathfinder rows: no direct course (the obstacle at start comes from a search)
    sim.directBlocked = true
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

--- Right after a dump the pathfinder finds an obstacle at the start (the picker next to its heap): the forward
--- move is allowed, the heap under the back of the rig is not in its way.
function TestRockPickerStrategy:testForwardMoveAfterADump()
    newSim(120, 80, { capacity = 200 })
    -- the pathfinder rows: no direct course (the obstacle at start comes from a search)
    sim.directBlocked = true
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

--- Someone opens the tip while the rig drives to a lane: the picker is not lowered before the tip is closed.
function TestRockPickerStrategy:testNotLoweredWhileTipOpen()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 50, 36)
    local opened = false
    local updateDischargeOriginal = updateDischarge
    updateDischarge = function()
        -- just before the lowering point (the lead-in point, where the pick cycle stops to lower): on one of the
        -- next updates the strategy would lower the picker
        local s = sim.s
        local start = s.leadInStart
        if not opened and s.state == s.states.DRIVING_TO_LANE and s.currentLane and start and
                G.distance({ x = sim.x, y = -sim.z }, start) < 3 then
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

--- Someone opens the tip while the rig drives to the dump point: the rig stops and closes it first.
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

--- The player stops the helper during a dump.
function TestRockPickerStrategy:testStopWhileDumpingReleasesTheDumpSite()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    run(40000, function(sim)
        return sim.s.state == sim.s.states.DUMPING
    end)
    lu.assertEquals(sim.message.name, 'STOPPED_BY_USER')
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
    lu.assertEquals(dumps, 0, 'no dump on land the farm may not use (checked before driving there)')
    lu.assertTrue(sim.stopped)
    lu.assertEquals(sim.message.name, AIMessageErrorRockPickerFull.name)
    lu.assertNotEquals(sim.message.name, AIMessageErrorIsFull.name)
    lu.assertEquals(sim.destroyedLitres, 0)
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

--- Thin stones (each 11 % of a cell, under the old 20 % cover): they are targets now and picked. The
--- five stones lie in one row within one work width, 3 m apart: one pass, not five. Before: no cell was a
--- target and the job stopped with "no stones" (a test run: 1.4 % stone cover, 0 lanes). Cluster targets
--- (CLUSTER_LINK_DISTANCE 6 m, CLUSTER_RADIUS 12 m from the seed): at most three sweeps (the fifth stone is 18 m
--- from the seed; a sweep needs the approach room behind its lead-in, 20 m from the field edge here).
function TestRockPickerStrategy:testThinScatteredStonesArePicked()
    newSim(60, 60)
    -- a 3 m work width gives 3 m cells: one 1 m2 stone square is 11 % of a cell
    sim.rig.work.width = 3
    for ix = 20, 38, 4 do
        sim.stones[stoneKey(ix, 20)] = { x = ix + 0.5, y = 20.5 }
        sim.numStones = sim.numStones + 1
    end
    run(20000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertTrue(sim.s.numPasses <= 3, sim.s.numPasses .. ' sweeps for the row')
end

--- The scan predicts half the real litres: the hopper fills during a pass, the pass ends at 1 % free and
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

--- A tree at the end of a long patch: the lanes are clipped before their lead-in, lane and exit zone reach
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

--- A tree in the middle of a short patch: no lane has room for its exit zone in either direction, the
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
--- Fixes from the first in-game run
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
    -- the pathfinder rows: no direct course (every path here is a search)
    sim.directBlocked = true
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

--- A searched path goes around manure and other goods heaps: the pathfinder's own heap check is off (upstream
--- passes its collision mask as ignoreFruitHeaps), so the job's node check has it. STONE heaps are left for later.
function TestRockPickerStrategy:testSearchedPathsKeepOffGoodsHeaps()
    newSim(120, 80, { capacity = 4000 })
    sim.directBlocked = true
    addStones(30, 30, 40, 36)
    sim.groundFill = { { x = 80, z = -60, litres = 5000, fillType = FillType.MANURE } }
    sim.heaps = { { x = 100, z = -60, litres = 5000, fillType = FillType.STONE } }
    run(40000)
    lu.assertTrue(#sim.contexts >= 1, 'paths')
    local isValid = sim.contexts[1].context._nodeValidator
    lu.assertFalse(isValid(pathNode(80, 60, 0)), 'on the manure')
    lu.assertTrue(isValid(pathNode(60, 60, 0)), 'clear ground')
    lu.assertTrue(isValid(pathNode(100, 60, 0)), 'stone heaps are not kept off yet')
end

--- A rig that starts a search on a goods heap may drive off it, and still keeps off every other heap.
function TestRockPickerStrategy:testAStartOnAHeapStillKeepsOffOtherHeaps()
    newSim(120, 80, { capacity = 4000 })
    sim.directBlocked = true
    addStones(30, 30, 40, 36)
    run(40000)
    local s = sim.s
    s.rig = sim.rig
    sim.groundFill = { { x = 20, z = -20, litres = 5000, fillType = FillType.MANURE },
                       { x = 80, z = -60, litres = 5000, fillType = FillType.MANURE } }
    local isValid = s:createNodeValidator({ x = 60, y = 60 }, 0, { kind = 'lane' }, { x = 20, y = 20 }, { x = 1, y = 0 })
    lu.assertTrue(isValid(pathNode(21, 20, 0)), 'leaving the heap it stands on')
    lu.assertFalse(isValid(pathNode(80, 60, 0)), 'another heap')
end

--- The node check of a search reads each ground square once, also where straw or snow covers the field.
function TestRockPickerStrategy:testTheNodeCheckReadsEachGroundSquareOnce()
    newSim(120, 80, { capacity = 4000 })
    sim.directBlocked = true
    addStones(30, 30, 40, 36)
    run(40000)
    local isValid = sim.contexts[1].context._nodeValidator
    local saved, reads = DensityMapHeightUtil.getFillTypeAtArea, 0
    DensityMapHeightUtil.getFillTypeAtArea = function(...)
        reads = reads + 1
        return saved(...)
    end
    isValid(pathNode(60, 60, 0))
    local first = reads
    isValid(pathNode(60, 60, 0))
    DensityMapHeightUtil.getFillTypeAtArea = saved
    lu.assertTrue(first > 0, 'read once')
    lu.assertEquals(reads, first, 'not again')
end

--- A heap next to the field needs clear ground under its whole footprint: farm access alone is not enough.
function TestRockPickerStrategy:testAHeapNextToTheFieldNeedsClearGround()
    newSim(120, 80, {})
    local saved = g_currentMission.accessHandler
    g_currentMission.accessHandler = { canFarmAccessLand = function() return true end }
    local field = { { x = 0, y = 0 }, { x = 120, y = 0 }, { x = 120, y = 80 }, { x = 0, y = 80 } }
    local function accessible(outside, groundOk)
        local strategy = { farmId = 1, field = { boundary = field },
                           dumpSites = { getLandCheckPoints = function() return { { x = -4, y = 20 } } end },
                           isOutsideGroundOk = function() return groundOk end }
        return AIDriveStrategyRockPicker.isLandAccessible(strategy, { line = { outside = outside } })
    end
    local results = { accessible(true, false), accessible(true, true), accessible(false, false) }
    g_currentMission.accessHandler = saved
    lu.assertEquals(results, { false, true, true })
end

--- A hopper that fills before the first cell of a pass is covered is no failed pass of that lane.
function TestRockPickerStrategy:testAFullHopperIsNoFailedPass()
    newSim(120, 80, { capacity = 4000 })
    addStones(40, 40, 60, 41)
    local rest, done
    run(40000, function(sim)
        local s = sim.s
        if not done and s.state == s.states.DRIVING_TO_LANE and s.currentLane then
            done = true
            s.state, s.isLowered = s.states.PICKING, true
            rest = s:endPassEarly('full')
            return true
        end
        return false
    end)
    lu.assertNotNil(rest)
    lu.assertEquals(rest.failedPasses, 0)
end

--- A small heap between the corners of a box still blocks it: the check covers the whole box.
function TestRockPickerStrategy:testASmallHeapInTheMiddleOfABoxBlocksTheNode()
    newSim(120, 80, {})
    local getRigOutlines = RockPickerGeometry.getRigOutlines
    RockPickerGeometry.getRigOutlines = function() return {} end
    local strategy = { rig = {}, isFreeOfHeaps = function(_, outlines)
        local corner = outlines[1][1]
        return not (corner.x == 4 and corner.y == 2)
    end }
    local ok, isGroundFree = pcall(AIDriveStrategyRockPicker.createHeapCheck, strategy, { x = 0, y = 0 },
            { x = 1, y = 0 })
    RockPickerGeometry.getRigOutlines = getRigOutlines
    lu.assertTrue(ok, tostring(isGroundFree))
    lu.assertFalse(isGroundFree({ { { x = 0.5, y = 0.5 }, { x = 10.5, y = 0.5 }, { x = 10.5, y = 6.5 },
                                    { x = 0.5, y = 6.5 } } }))
end

--- A pass blocked with the picker down that covered nothing is a failed pass; a block on the way there is not.
function TestRockPickerStrategy:testABlockedPassIsAFailedPass()
    newSim(120, 80, { capacity = 4000 })
    addStones(40, 40, 60, 41)
    local rest, done
    run(40000, function(sim)
        local s = sim.s
        if not done and s.state == s.states.DRIVING_TO_LANE and s.currentLane then
            done = true
            s.state, s.isLowered = s.states.PICKING, true
            rest = s:endPassEarly('blocked')
            return true
        end
        return false
    end)
    lu.assertNotNil(rest)
    lu.assertEquals(rest.failedPasses, 1)
    lu.assertEquals(rest.blockedApproaches, 0)
end

--- What is left because it was blocked or missed twice is in the report the player sees.
function TestRockPickerStrategy:testTheReportNamesWhatWasBlocked()
    newSim(120, 80, {})
    local strategy = { ledger = { getAreas = function()
        return 40, { [RockPickerLedger.BLOCKED] = 30, [RockPickerLedger.BLACKLISTED] = 10 }
    end } }
    local sent
    local broadcast, new = g_server, RockPickerReportEvent.new
    g_server = { broadcastEvent = function() end }
    RockPickerReportEvent.new = function(_, _, areas) sent = areas return {} end
    for k, v in pairs({ areas = {}, numPasses = 0, numDumps = 0, info = function() end,
                        stats = { lanesPlanned = 0, pathfinderCalls = 0, pathfinderFailures = 0, directDrives = 0,
                                  preparedHits = 0, preparedDiscards = 0, searchMsMax = 0, searchMsTotal = 0,
                                  distance = 0 },
                        getFirstFillRiseText = function() return '' end,
                        getStationaryLoweringText = function() return '' end,
                        vehicle = { getName = function() return 'tractor' end } }) do
        strategy[k] = v
    end
    local ok, err = pcall(AIDriveStrategyRockPicker.reportAreas, strategy)
    g_server, RockPickerReportEvent.new = broadcast, new
    lu.assertTrue(ok, tostring(err))
    lu.assertEquals(sent[7], 40, 'the clients get both kinds')
    lu.assertStrContains(sim.notifications[#sim.notifications], 'left 40')
    lu.assertStrContains(sim.notifications[#sim.notifications], 'blocked 40')
end

--- An obstacle at the start of a dump drive with no room to move forward takes the failed search's way out
--- (back out, another dump point), it does not end the job with no path found.
function TestRockPickerStrategy:testAnObstacleAtTheStartOfADumpDriveDoesNotStopTheJob()
    newSim(120, 80, {})
    local failedFor
    local strategy = { recordSearch = function() end, startMovingForward = function() return false end,
                       pathTarget = { kind = 'dump' }, info = function() end,
                       onPathfindingFailedFor = function(_, target) failedFor = target.kind end,
                       vehicle = sim.vehicle }
    AIDriveStrategyRockPicker.onPathfindingObstacleAtStart(strategy, nil, {}, 10, false)
    lu.assertEquals(failedFor, 'dump')
    lu.assertNil(sim.message)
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

--- In a test run the second picker of the two picker run was started without the AI menu's check: no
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

--- A HUD start on another field: the vehicle still has the last field's polygon while the new one is detected.
function TestRockPickerStrategy:testARunningDetectionIsWaitedForThoughAPolygonExists()
    newSim(120, 80, { detectionRunning = true })
    addStones(30, 30, 40, 36)
    run(100)
    lu.assertEquals(sim.s.state, sim.s.states.WAITING_FOR_FIELD_BOUNDARY_DETECTION)
end

--- A way that stays shut to one lane gives that lane up and the job goes on to the others. With a limit of blocked
--- approaches at or above MAX_BLOCKS_IN_ROW the job stopped before the lane was ever left over.
function TestRockPickerStrategy:testAShutWayToOneLaneDoesNotStopTheJob()
    newSim(120, 80, { capacity = 4000 })
    addStones(40, 40, 60, 41)
    addStones(40, 10, 60, 11)
    local shut, blocks = nil, 0
    run(40000, function(sim)
        local s = sim.s
        if s.state == s.states.DRIVING_TO_LANE and s.currentLane and not s.isLowered then
            local cell = s.currentLane.cells[1]
            shut = shut or cell.j
            if cell.j == shut and blocks < C.BLACKLIST_BLOCKED_APPROACHES then
                blocks = blocks + 1
                s.blockCooldownMs = 0
                s:onBlockingVehicle({ name = 'parked' }, false)
            end
        end
        return false
    end)
    lu.assertEquals(blocks, C.BLACKLIST_BLOCKED_APPROACHES)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue(countStones() <= 20, 'the other lane was picked')
end

--- The way stays shut for good: the lane is given up, and the reopening before the finish does not end the job as
--- blocked when the lane comes back.
function TestRockPickerStrategy:testAWayShutForGoodDoesNotStopTheJobAfterTheReopening()
    newSim(120, 80, { capacity = 4000 })
    addStones(40, 40, 60, 41)
    addStones(40, 10, 60, 11)
    local shut, blocks = nil, 0
    run(60000, function(sim)
        local s = sim.s
        if s.state == s.states.DRIVING_TO_LANE and s.currentLane and not s.isLowered then
            local cell = s.currentLane.cells[1]
            shut = shut or cell.j
            if cell.j == shut then
                blocks = blocks + 1
                s.blockCooldownMs = 0
                s:onBlockingVehicle({ name = 'parked' }, false)
            end
        end
        return false
    end)
    lu.assertTrue(blocks > C.BLACKLIST_BLOCKED_APPROACHES, 'the lane was tried again after the reopening')
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue(countStones() <= 20, 'the other lane was picked')
end

--- A search to one heading of a cluster failed, the next heading's sweep hits a tree: a third, clear heading is
--- still taken, and the blocked one stays blocked for the sweeps of these cells.
function TestRockPickerStrategy:testABlockedClusterHeadingAfterAFailedSearchTriesTheOthers()
    local cells = { { key = 'a', i = 1, j = 1 } }
    local function sweep(h) return { id = 1, isCluster = true, cells = cells, h = h } end
    local first, second, third = sweep({ x = 1, y = 0 }), sweep({ x = 0, y = 1 }), sweep({ x = 0, y = -1 })
    local variants = { first, second, third }
    for _, v in ipairs(variants) do v.variants = variants end
    local strategy = setmetatable({ lanes = { second }, skipLanes = {}, laneTries = {}, failedEnds = {},
                                    blockedHeadings = {} }, { __index = AIDriveStrategyRockPicker })
    strategy.isLaneClear = function(_, l) return l == third end
    strategy.debug = function() end
    -- the search to the first heading failed: one try, its end noted
    strategy:countFailedTry(first)
    local ok, err = pcall(function()
        strategy.failedEnds[strategy:getCellSetKey(first)] = { [string.format('%.0f', math.deg(RockPickerGeometry.toAngle(first.h)) % 360)] = true }
    end)
    lu.assertTrue(ok, tostring(err))
    strategy:onLaneBlockedBySweep(second)
    lu.assertEquals(strategy.lanes, { third })
    -- the sweep now planned keeps the mark
    local key = string.format('%.0f', math.deg(RockPickerGeometry.toAngle(second.h)) % 360)
    lu.assertTrue(strategy:getBlockedHeadings(third)[key], 'the blocked heading is open again')
end

--- A later blocked try with no clear heading left leaves the cells over as blocked: a lane with every heading
--- marked is never chosen again, so it would stay in the plan unreported.
function TestRockPickerStrategy:testALaterBlockedTryWithNoHeadingLeftLeavesTheCellsOver()
    local cells = { { key = 'a', i = 1, j = 1 } }
    local first = { id = 1, isCluster = true, cells = cells, h = { x = 1, y = 0 } }
    local second = { id = 2, isCluster = true, cells = cells, h = { x = 0, y = 1 } }
    first.variants = { first, second }
    second.variants = first.variants
    local excluded
    local strategy = setmetatable({ lanes = { second }, skipLanes = {}, laneTries = {}, failedEnds = {},
                                    blockedHeadings = {},
                                    ledger = { exclude = function(_, c, why) excluded = { c, why } end } },
            { __index = AIDriveStrategyRockPicker })
    strategy.isLaneClear = function() return false end
    strategy.debug, strategy.info = function() end, function() end
    strategy:countFailedTry(first)
    strategy.failedEnds[strategy:getCellSetKey(first)] = { ['0'] = true }
    strategy:onLaneBlockedBySweep(second)
    lu.assertEquals(strategy.lanes, {})
    lu.assertEquals(excluded, { cells, RockPickerLedger.BLOCKED })
end

--- A heading switch to a sweep over other cells adds the marks, it does not drop the ones those cells have.
function TestRockPickerStrategy:testAHeadingSwitchKeepsTheMarksOfTheOtherCells()
    local first = { id = 1, isCluster = true, cells = { { key = 'a', i = 1, j = 1 } }, h = { x = 1, y = 0 } }
    local second = { id = 2, isCluster = true, cells = { { key = 'b', i = 2, j = 1 } }, h = { x = 0, y = 1 } }
    first.variants = { first, second }
    local strategy = setmetatable({ lanes = { first }, skipLanes = {}, laneTries = {}, failedEnds = {},
                                    blockedHeadings = {} }, { __index = AIDriveStrategyRockPicker })
    strategy.isLaneClear = function() return true end
    strategy.debug = function() end
    strategy:getBlockedHeadings(second)['270'] = true
    strategy:onLaneBlockedBySweep(first)
    lu.assertEquals(strategy:getBlockedHeadings(second), { ['0'] = true, ['270'] = true })
end

--- Something parked just ahead of the rig: no forward move, but the search that may reverse is tried before the lane
--- is taken as out of reach.
function TestRockPickerStrategy:testObstacleAtStartTriesReversing()
    newSim(120, 80, { capacity = 4000, reverserNode = 'aiReverserNode' })
    addStones(30, 30, 40, 31)
    sim.directBlocked = true
    table.insert(sim.obstacles, { x = 18, y = 10, r = 1 })
    local reversing = 0
    sim.obstacleAtStartFor = function(s)
        if s.pathTarget and s.pathTarget.reverseSearch then
            reversing = reversing + 1
            return false
        end
        return sim.x < 12
    end
    run(40000)
    lu.assertTrue((sim.numObstaclesAtStart or 0) >= 1)
    lu.assertTrue(reversing >= 1, 'no search with reversing after the obstacle at start')
    lu.assertEquals(sim.message.name, 'SUCCESS')
end

--- A cluster sweep that is rebuilt keeps the blocked approaches counted so far.
function TestRockPickerStrategy:testARebuiltClusterKeepsItsBlockedApproaches()
    newSim(120, 80, {})
    local saved, attributes = RockPickerPlanner.getClusterSweeps, nil
    RockPickerPlanner.getClusterSweeps = function(_, _, _, _, _, _, _, a)
        attributes = a
        return {}
    end
    local strategy = { rig = { work = { width = 3 } } }
    local ok, err = pcall(AIDriveStrategyRockPicker.rebuildCluster, strategy, { clusterId = 1, failedPasses = 1, blockedApproaches = 1 }, {})
    RockPickerPlanner.getClusterSweeps = saved
    lu.assertTrue(ok, tostring(err))
    lu.assertEquals({ attributes.failedPasses, attributes.blockedApproaches }, { 1, 1 })
end

--- A HUD start in multiplayer: the client detects the new field, the server still has the last one's polygon.
function TestRockPickerStrategy:testAPolygonOfAnotherFieldPositionIsDetectedAgain()
    newSim(120, 80, {})
    addStones(30, 30, 40, 36)
    sim.fieldPosition = { 30, -30 }
    run(100)
    lu.assertEquals(sim.numDetections, 1)
    lu.assertEquals({ sim.detection.x, sim.detection.z }, { 30, -30 })
end

--- The player is told why the rig stands while a detection runs.
function TestRockPickerStrategy:testARunningDetectionShowsTheWaitingText()
    newSim(120, 80, { detectionRunning = true })
    local text
    run(3, function(sim)
        sim.s.setInfoText = function(_, t) text = t end
        return false
    end)
    lu.assertEquals(text, InfoTextManager.WAITING_FOR_FIELD_BOUNDARY_DETECTION)
end

--- Snow over the field and a few spilled litres are not heaps to keep off.
function TestRockPickerStrategy:testSnowAndSpillageDoNotBlockThePasses()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 60, 36)
    sim.groundFill = { { x = 45, z = -33, litres = 5000, fillType = FillType.SNOW },
                       { x = 40, z = -33, litres = 20, fillType = FillType.MANURE } }
    run(40000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
end

--- Someone crossing on the way to a lane is not a failed pass; a way that stays shut is given up.
function TestRockPickerStrategy:testBlockedApproachesAreNotFailedPasses()
    newSim(120, 80, { capacity = 4000 })
    addStones(40, 40, 60, 41)
    local blocks, keptAfterOne, lane = 0, nil, nil
    run(40000, function(sim)
        local s = sim.s
        if not lane and s.state == s.states.DRIVING_TO_LANE and s.currentLane then
            lane = s.currentLane
            local rest = lane
            for i = 1, C.BLACKLIST_BLOCKED_APPROACHES do
                s.currentLane, s.state, s.isLowered = rest, s.states.DRIVING_TO_LANE, false
                rest = s:endPassEarly('blocked')
                if i == 1 then
                    keptAfterOne = rest ~= nil
                end
                blocks = i
                if not rest then
                    break
                end
            end
            return true
        end
        return false
    end)
    lu.assertTrue(keptAfterOne, 'left over after one crossing')
    lu.assertEquals(blocks, C.BLACKLIST_BLOCKED_APPROACHES)
    local _, byReason = sim.s.ledger:getAreas()
    lu.assertTrue((byReason[RockPickerLedger.BLOCKED] or 0) > 0, 'given up in the end')
end

------------------------------------------------------------------------------------------------------------------------
--- Fixes from the second in-game run: a field used again after dumps
------------------------------------------------------------------------------------------------------------------------

--- A lane whose approach is blocked from one end (the pathfinder finds no path, goal valid) is driven from the
--- other end, and that first failure does not use up the retry budget. Before, every such lane counted, the job
--- stopped with "no path" after 3 + rescan + 3 failures.
function TestRockPickerStrategy:testLaneWithNoPathIsDrivenFromTheOtherEnd()
    -- every goal heading east (picker lanes driven west to east) has no path
    newSim(120, 80, { capacity = 4000, noPathTo = function(goal) return math.cos(goal.t) > 0.9 end })
    addStones(40, 30, 70, 42)
    run(60000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue((sim.numNoPath or 0) > 0, 'some lanes were planned west to east')
    lu.assertEquals(countStones(), 0)
end

--- Both ends blocked: the lane is left over after two searches, the job goes on and ends (no endless retries).
function TestRockPickerStrategy:testLaneWithNoPathFromEitherEndIsLeftOver()
    newSim(120, 80, { capacity = 4000, noPathTo = function(goal) return math.abs(math.sin(goal.t)) < 0.5 end })
    addStones(40, 30, 70, 32)
    run(60000)
    lu.assertTrue(sim.stopped)
    lu.assertTrue((sim.numNoPath or 0) <= 12, string.format('%d searches', sim.numNoPath or 0))
end

------------------------------------------------------------------------------------------------------------------------
--- Scattered stones, next lane, direct courses and prepared approaches
------------------------------------------------------------------------------------------------------------------------
local function lcg(seed)
    local state = seed
    return function(n)
        state = (state * 1103515245 + 12345) % 2147483648
        return state % n
    end
end

--- Single 1 m stones and short rows of 2 or 3, about share of the box area, at least margin inside it.
local function scatterStones(x0, y0, x1, y1, share, seed, isInside)
    local rnd = lcg(seed)
    local n = math.floor((x1 - x0) * (y1 - y0) * share)
    local guard = 0
    while sim.numStones < n and guard < 100000 do
        guard = guard + 1
        local x, y = x0 + rnd(x1 - x0), y0 + rnd(y1 - y0)
        local size = 1 + (rnd(4) == 0 and rnd(3) or 0)
        for k = 0, size - 1 do
            if not isInside or isInside(x + k, y) then
                addStones(x + k, y, x + k + 1, y + 1)
            end
        end
    end
end

--- Numbers from a test run: 1.4 percent stone cover in single stones and small clusters (138 m2 on 9960 m2), 3 m cells
--- (a 1 m2 stone is 11 percent of one, below the old 20 percent, which left 0 lanes). Rectangle and L shaped
--- field: every stone is picked, with fewer passes than stone cells.
function TestRockPickerStrategy:testScatteredStonesAllPicked()
    for k = 1, 2 do
        newSim(160, 100, { capacity = 4000 })
        sim.rig.work.width = 3
        local isInside
        if k == 2 then
            -- L shape: the north east quarter is not field
            sim.boundary = { { x = 0, y = 0, z = 0 }, { x = 160, y = 0, z = 0 }, { x = 160, y = 0, z = -50 },
                             { x = 80, y = 0, z = -50 }, { x = 80, y = 0, z = -100 }, { x = 0, y = 0, z = -100 } }
            isInside = function(x, y)
                return x < 65 or y < 35
            end
        end
        scatterStones(15, 15, 145, 85, 0.014, 11 + k, isInside)
        local numStones = sim.numStones
        lu.assertTrue(numStones > 60, numStones .. ' stones')
        run(400000)
        lu.assertEquals(sim.message.name, 'SUCCESS', 'shape ' .. k)
        lu.assertEquals(countStones(), 0, 'shape ' .. k .. ': stones left')
        lu.assertEquals(sim.s.areas.sparse, 0, 'nothing is too thin for a pass')
        lu.assertTrue(sim.s.numPasses < numStones, string.format('%d passes for %d stones', sim.s.numPasses, numStones))
    end
end

--- Hundreds of lanes: one choice of the next lane computes at most LANE_CANDIDATES Dubins lengths (before: one
--- for every lane, on every choice), so an update does a bounded amount of work however many stones there are.
function TestRockPickerStrategy:testNextLaneChoiceIsBounded()
    newSim(240, 160, { capacity = 4000 })
    scatterStones(15, 15, 225, 145, 0.004, 5)
    local maxPerUpdate, last, maxExact = 0, 0, 0
    run(400000, function(sim)
        local n = sim.numDubins or 0
        maxPerUpdate = math.max(maxPerUpdate, n - last)
        last = n
        maxExact = math.max(maxExact, sim.s.lastNumExactCosts or 0)
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue(sim.s.stats.lanesPlanned > 4 * C.LANE_CANDIDATES, sim.s.stats.lanesPlanned .. ' lanes')
    if os.getenv('RP_DEBUG') then
        print('max Dubins per update', maxPerUpdate, 'lanes', sim.s.stats.lanesPlanned)
    end
    lu.assertTrue(maxExact <= C.LANE_CANDIDATES, maxExact .. ' exact costs in one choice')
    -- one choice per update as a rule; a lane dropped in selectLane (its cells picked meanwhile) means another
    -- choice in the same update. Before: a Dubins solution for every lane, 54 here, on every choice.
    lu.assertTrue(maxPerUpdate <= 2 * C.LANE_CANDIDATES, maxPerUpdate .. ' Dubins solutions in one update')
    lu.assertEquals(countStones(), 0)
end

--- The way to the first lane is clear: a direct course, no pathfinder search.
function TestRockPickerStrategy:testDirectCourseWhenTheWayIsClear()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 40, 31)
    run(20000, function(sim)
        return sim.s.state == sim.s.states.PICKING
    end)
    lu.assertEquals(sim.s.stats.directDrives, 1)
    lu.assertEquals(sim.s.stats.pathfinderCalls, 0)
    lu.assertEquals(sim.numPaths or 0, 0)
end

--- A tree between the rig and the first lane: the direct course is not taken, the pathfinder finds the way.
function TestRockPickerStrategy:testPathfinderWhenTheDirectCourseIsBlocked()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 40, 31)
    table.insert(sim.obstacles, { x = 18, y = 19, r = 1.5 })
    run(20000, function(sim)
        return sim.s.state == sim.s.states.PICKING
    end)
    lu.assertEquals(sim.s.stats.directDrives, 0)
    lu.assertEquals(sim.s.stats.pathfinderCalls, 1)
    lu.assertEquals(sim.numPaths, 1)
    lu.assertEquals(sim.lastContext._maxIterations, C.PATH_MAX_ITERATIONS, 'the search budget of the job')
    lu.assertTrue(sim.lastContext._shiftTowedImplementBox, 'the picker box is moved, not narrowed')
end

--- An L shaped field, the rig in one arm, the stones in the other: the straight way crosses the missing corner,
--- the node check rejects the direct course (the rig would leave the field) and the pathfinder is used.
function TestRockPickerStrategy:testNoDirectCourseOutOfTheField()
    newSim(160, 100, { capacity = 4000 })
    sim.boundary = { { x = 0, y = 0, z = 0 }, { x = 160, y = 0, z = 0 }, { x = 160, y = 0, z = -50 },
                     { x = 80, y = 0, z = -50 }, { x = 80, y = 0, z = -100 }, { x = 0, y = 0, z = -100 } }
    sim.x, sim.z = 60, -88
    addStones(140, 25, 150, 26)
    run(40000, function(sim)
        return sim.s.state == sim.s.states.PICKING
    end)
    lu.assertEquals(sim.s.state, sim.s.states.PICKING)
    lu.assertEquals(sim.s.stats.directDrives, 0)
    lu.assertEquals(sim.s.stats.pathfinderCalls, 1)
end

--- Two rows of stones, the second straight ahead of the first: the approach to the second is prepared while the
--- first is picked and used at its end, with no search at the lane end.
function TestRockPickerStrategy:testPreparedApproachIsUsed()
    newSim(160, 80, { capacity = 4000 })
    -- rows of whole 2 m cells (one lane each: a row that ends 1 m into a cell gave a second lane that the first pass
    -- picked on its run past the last cell)
    addStones(30, 30, 44, 31)
    -- 56 m from the first row: a lane of its own
    addStones(100, 30, 114, 31)
    -- a discard is right only when the lane's stones were picked on the way (by the pass before, which runs on
    -- LANE_END_PAST_LAST_CELL past its last cell)
    local reasons = {}
    local discarded = AIDriveStrategyRockPicker.onPreparedDiscarded
    AIDriveStrategyRockPicker.onPreparedDiscarded = function(self, reason)
        table.insert(reasons, reason)
        return discarded(self, reason)
    end
    sim.verbose = os.getenv('RP_V') ~= nil
    local ok, err = pcall(run, 40000)
    AIDriveStrategyRockPicker.onPreparedDiscarded = discarded
    lu.assertTrue(ok, err)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertTrue(sim.s.stats.preparedHits >= 1, 'prepared approaches used')
    for _, r in ipairs(reasons) do
        lu.assertEquals(r, 'cells of the lane were picked meanwhile')
    end
    lu.assertEquals(sim.numPaths or 0, 0)
end

--- In a test run the plan predicted 5075 l for a square that held 4658 l in one read: neighbouring lanes overlap
--- (spacing = work width - 0.2 m) and the overlap was counted in both. The plan counts each cell once now.
function TestRockPickerStrategy:testPlanPredictsEachCellOnce()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 50, 40)
    run(20000, function(sim)
        return sim.s.state == sim.s.states.PICKING
    end)
    local predicted
    for _, l in ipairs(sim.log) do
        predicted = predicted or tonumber(l:match('^Plan: %d+ lanes, (%d+) l predicted'))
    end
    local real = sim.numStones * LITRES_PER_SQM
    lu.assertTrue(predicted <= real * 1.01, string.format('%d l predicted for %d l', predicted, real))
    lu.assertTrue(predicted >= real * 0.9, string.format('%d l predicted for %d l', predicted, real))
end

--- A pass collects the stones of other cells its work width passes over: after the pass those cells are scanned
--- again and dropped when empty, not driven again by their own lane.
function TestRockPickerStrategy:testPassRescansTheCellsItsWorkWidthCovered()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 45, 32)
    local key, checked = nil, false
    run(20000, function(sim)
        local lane = sim.s.currentLane
        if lane and not key and sim.s.state == sim.s.states.PICKING then
            -- a cell of another lane, half in this lane's work width: its stones are picked by this pass
            local c = lane.cells[3]
            local n = G.left(lane.h)
            local other = RockPickerPlanner.createCell(9999, 9999, c.size, 1, 10)
            local p = G.add(c, G.scale(n, sim.rig.work.width / 2 + c.size / 2 - 0.3))
            other.x, other.y, other.i, other.j = p.x, p.y, math.floor(p.x / c.size), math.floor(p.y / c.size)
            other.key = RockPickerPlanner.getCellKey(other.i, other.j)
            key = other.key
            sim.s.ledger.occupied[key] = other
        elseif key and not lane and not checked then
            checked = true
            lu.assertNil(sim.s.ledger.occupied[key], 'the covered cell is still planned')
        end
        return checked
    end)
    lu.assertTrue(checked)
end

--- The approach is prepared, then a cell of the next lane turns out empty (the rescan after the pass): the
--- prepared course is discarded and the lane planned again at the lane end.
function TestRockPickerStrategy:testPreparedApproachDiscardedWhenCellsArePicked()
    newSim(160, 80, { capacity = 4000 })
    addStones(30, 30, 45, 32)
    -- 55 m from the first row: a lane of its own
    addStones(100, 30, 115, 32)
    local done = false
    run(40000, function(sim)
        local prepared = sim.s.prepared
        if prepared and not done then
            done = true
            -- the first cell of the prepared lane is empty now (another picker, or the swath of this pass)
            local c = prepared.lane.cells[1]
            for key, st in pairs(sim.stones) do
                if math.abs(st.x - c.x) < c.size / 2 and math.abs(st.y - c.y) < c.size / 2 then
                    sim.stones[key] = nil
                end
            end
            local scanned, occupied = sim.s.scanner:rescanCells({ c })
            sim.s.ledger:updateOccupancy(scanned, occupied)
        end
        return false
    end)
    lu.assertTrue(done, 'an approach was prepared')
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertEquals(sim.s.stats.preparedHits, 0)
    lu.assertTrue(sim.s.stats.preparedDiscards >= 1)
end

--- The search for the approach to the next lane (B, straight ahead) finds nothing: B goes on the retry list, the
--- next lane chosen at the end of this one is another (C), B is tried again after C, never at once again.
function TestRockPickerStrategy:testFailedPreparedSearchPutsTheLaneOnTheRetryList()
    newSim(160, 100, { capacity = 4000 })
    sim.directBlocked = true
    addStones(30, 30, 45, 32) -- A
    addStones(100, 30, 115, 32) -- B, straight ahead of A
    addStones(30, 90, 45, 92) -- C, farther than B
    sim.blockB = true
    sim.verbose = os.getenv('RP_DEBUG') ~= nil
    sim.noPathTo = function(goal)
        return sim.blockB and goal.x > 42 and goal.y < 50
    end
    local order = {}
    run(60000, function(sim)
        local lane = sim.s.currentLane
        if lane and order[#order] ~= lane then
            table.insert(order, lane)
            if lane.start.y > 50 then
                -- C is driven: B can be reached again
                sim.blockB = false
            end
        end
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertTrue(sim.s.stats.pathfinderFailures >= 1)
    lu.assertTrue(#order >= 3)
    lu.assertTrue(order[1].start.x < 50 and order[1].start.y < 50, 'A first')
    lu.assertTrue(order[2].start.y > 50, 'C after A, not B again')
end

--- In a test run next to the parked tractor one stone's lane had no path from one end and a blocked
--- sweep from the other. "No path: try the other end" and "blocked: try the other end" made new lane objects
--- without the other's flag, so neither counted: 4574 failed searches in 27 minutes, the job never ended. The
--- tries are counted on the lane's cells now: after one try from each end the stone is left over.
function TestRockPickerStrategy:testNoPathAndBlockedSweepDoNotLoop()
    newSim(120, 80, { capacity = 4000 })
    addStones(60, 30, 61, 31)
    sim.directBlocked = true
    -- trees 8 m to either side of the west lane's exit and on beyond it: its U-turn is blocked to both sides, at
    -- once and after driving on (EXIT_STRAIGHTS); the east lane's is not
    for _, x in ipairs({ 44, 36, 28 }) do
        table.insert(sim.obstacles, { x = x, y = 22, r = 1.5 })
        table.insert(sim.obstacles, { x = x, y = 38, r = 1.5 })
    end
    sim.noPathTo = function(goal) return math.cos(goal.t) > 0.9 end
    run(20000)
    lu.assertEquals(sim.message and sim.message.name, 'SUCCESS')
    lu.assertTrue((sim.numPaths or 0) <= 4, tostring(sim.numPaths) .. ' searches')
    -- a cluster sweep of another heading reaches the stone
    lu.assertEquals(countStones(), 0)

    -- no path to it in any heading: left over after MAX_TRIES_PER_CELL tries, no loop
    newSim(120, 80, { capacity = 4000 })
    addStones(60, 30, 61, 31)
    sim.directBlocked = true
    sim.noPathTo = function() return true end
    run(20000)
    lu.assertEquals(sim.message and sim.message.name, 'SUCCESS')
    -- and the same once more in the final round of the left-over cells (reopenLeftOverCells)
    lu.assertTrue((sim.numPaths or 0) <= 8, tostring(sim.numPaths) .. ' searches')
    local _, byReason = sim.s.ledger:getAreas()
    lu.assertTrue((byReason[RockPickerLedger.BLOCKED] or 0) > 0, 'the stone is reported left over')
end

--- In a test run the job stopped with "no path" after 17 failed searches while other stones were not
--- tried. Stones behind an unreachable area are left over, the reachable ones are picked, the job finishes with
--- the leftover report.
function TestRockPickerStrategy:testUnreachableStonesDoNotStopTheJob()
    newSim(160, 100, { capacity = 4000 })
    scatterStones(15, 15, 145, 85, 0.014, 12)
    sim.directBlocked = true
    sim.noPathTo = function(goal) return goal.x > 60 end
    local reachable = 0
    for _, st in pairs(sim.stones) do
        if st.x < 40 then
            reachable = reachable + 1
        end
    end
    run(200000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    for _, st in pairs(sim.stones) do
        lu.assertTrue(st.x > 40, string.format('a reachable stone at %.1f/%.1f is left', st.x, st.y))
    end
    lu.assertTrue(reachable > 10)
    lu.assertTrue(sim.s.ledger:getLeftOverArea() > 0, 'the rest is reported')
    -- bounded, with the final round of the left-over cells (reopenLeftOverCells)
    lu.assertTrue((sim.numPaths or 0) < 400, tostring(sim.numPaths) .. ' searches')
end

--- Nothing can be reached: once every lane has had its tries (and at least MAX_FAILED_SEARCHES_IN_ROW searches
--- failed in a row) the job finishes with every stone in the leftover report, not with an error and not searching
--- on.
function TestRockPickerStrategy:testNothingReachableFinishesWithTheLeftoverReport()
    newSim(160, 100, { capacity = 4000 })
    scatterStones(15, 15, 145, 85, 0.014, 12)
    sim.directBlocked = true
    sim.noPathTo = function(goal) return true end
    run(200000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), sim.numStones)
    -- at most the tries of every lane (a cluster has MAX_TRIES_PER_CLUSTER while a heading is open): the rig can
    -- turn where it stands, so a failure says nothing about the lanes not tried yet. lanesPlanned counts the
    -- final round of the left-over cells too.
    lu.assertTrue((sim.numNoPath or 0) <= C.MAX_TRIES_PER_CLUSTER * sim.s.stats.lanesPlanned,
            string.format('%d searches for %d lanes', sim.numNoPath or 0, sim.s.stats.lanesPlanned))
    lu.assertTrue(sim.s.ledger:getLeftOverArea() > 0)
    lu.assertEquals(#sim.notifications, 1, 'the finish report')
end

--- An obstacle right at the start with no room to move forward is a failed approach to this lane, not the end of
--- the job (a test run stopped there).
function TestRockPickerStrategy:testObstacleAtStartWithNoRoomTriesAnotherLane()
    newSim(120, 80, { capacity = 4000 })
    addStones(30, 30, 40, 31)
    addStones(30, 60, 40, 61)
    sim.directBlocked = true
    -- the searches from the start position find an obstacle right away; a tree just ahead, no forward move
    table.insert(sim.obstacles, { x = 18, y = 10, r = 1 })
    sim.obstacleAtStartFor = function(s)
        return sim.x < 12
    end
    run(40000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue((sim.numObstaclesAtStart or 0) >= 1)
end


--- No linear lines across the field: before, scattered stones were merged
--- into passes with gaps up to 50 m (SCATTER_LINK_GAP): stones on one row 8 to 16 m apart were one 63 m pass. A
--- target is one stone cluster now (CLUSTER_LINK_DISTANCE): six stones, six short sweeps.
function TestRockPickerStrategy:testScatteredStonesAreSeparateTargets()
    newSim(160, 80, { capacity = 4000 })
    for _, x in ipairs({ 30, 38, 50, 66, 80, 92 }) do
        addStones(x, 40, x + 1, 41)
    end
    local longest = 0
    run(40000, function(sim)
        if sim.s.currentLane then
            longest = math.max(longest, sim.s.currentLane.length)
        end
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertEquals(sim.s.numPasses, 6)
    lu.assertTrue(longest < 6, 'longest sweep ' .. longest)
end

--- A lane is driven from the end that is cheaper to reach: the rig stands east of a row of stones, facing west.
--- Before, the lane kept the direction of the plan (east) and the rig had to drive around to its west end.
function TestRockPickerStrategy:testLaneIsDrivenFromTheCheaperEnd()
    newSim(200, 80, { capacity = 4000 })
    sim.x, sim.z, sim.dx, sim.dz = 150, -40, -1, 0
    for _, x in ipairs({ 40, 52, 64, 76 }) do
        addStones(x, 40, x + 1, 41)
    end
    local first
    run(40000, function(sim)
        if not first and sim.s.currentLane then
            first = sim.s.currentLane
        end
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertTrue(first ~= nil)
    -- a cluster sweep may have any heading: westward, within 25 degrees
    lu.assertTrue(first.h.x < -0.9, string.format('first pass heading %.2f/%.2f', first.h.x, first.h.y))
end

--- Unreachable lanes next to the rig (more than MAX_FAILED_SEARCHES_IN_ROW of them) do not end the job while the
--- rig can turn where it stands and lanes farther away are not tried yet. Before, 20 failed searches in a row left
--- everything as out of reach (in a test run on field 44: 793 cells after 20 failures).
function TestRockPickerStrategy:testUnreachableLanesNextToTheRigDoNotEndTheJob()
    newSim(160, 100, { capacity = 4000 })
    sim.x, sim.z = 150, -50
    sim.dx, sim.dz = 0, 1
    scatterStones(110, 15, 150, 85, 0.05, 3)
    scatterStones(15, 15, 40, 85, 0.02, 4)
    sim.directBlocked = true
    sim.noPathTo = function(goal) return goal.x > 60 end
    run(200000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue((sim.numNoPath or 0) > C.MAX_FAILED_SEARCHES_IN_ROW, tostring(sim.numNoPath) .. ' failed searches')
    for _, st in pairs(sim.stones) do
        lu.assertTrue(st.x > 60, string.format('a reachable stone at %.1f/%.1f is left', st.x, st.y))
    end
end

--- Where the rig can not turn back (no U-turn fits to either side), MAX_FAILED_SEARCHES_IN_ROW failed searches end
--- the job with the leftover report (guard).
function TestRockPickerStrategy:testBoxedInFinishesAfterTheSearchesInARow()
    -- a 14 m wide arm to the west of the field where the rig stands, too narrow to turn in
    newSim(200, 100, { capacity = 4000 })
    sim.boundary = { { x = 0, y = 0, z = -40 }, { x = 60, y = 0, z = -40 }, { x = 60, y = 0, z = 0 },
                     { x = 200, y = 0, z = 0 }, { x = 200, y = 0, z = -100 }, { x = 60, y = 0, z = -100 },
                     { x = 60, y = 0, z = -54 }, { x = 0, y = 0, z = -54 } }
    sim.x, sim.z, sim.dx, sim.dz = 30, -47, -1, 0
    scatterStones(80, 15, 190, 85, 0.03, 5)
    sim.directBlocked = true
    sim.noPathTo = function() return true end
    run(200000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    -- once, and once more in the final round of the left-over cells (reopenLeftOverCells)
    lu.assertEquals((sim.numNoPath or 0), 2 * C.MAX_FAILED_SEARCHES_IN_ROW)
    lu.assertTrue(sim.s.ledger:getLeftOverArea() > 0)
end

--- A search fails where the rig can not turn back (in a test run on field 42 the rig 13 m from the west end, "No
--- lane reached in 20 searches in a row, 492 cells left over as out of reach ... no room to turn back there"). The
--- failure is the pose's: with a reverser node the rig backs out, the picker raised, until a U-turn fits and searches
--- again; no lane try is counted for it and no stone is left.
function TestRockPickerStrategy:testBoxedInRigBacksOutAndSearchesAgain()
    newSim(120, 60, { capacity = 4000, reverserNode = 'aiReverserNode' })
    sim.x, sim.z, sim.dx, sim.dz = 9, -30, -1, 0
    scatterStones(50, 15, 90, 45, 0.03, 6)
    local before = countStones()
    sim.directBlocked = true
    -- a forward path is found from where the rig can turn back, none where it can not
    sim.noPathTo = function() return sim.s:isBoxedIn() end
    local boxedAtStart
    run(200000, function()
        if boxedAtStart == nil and sim.s.rig then
            boxedAtStart = sim.s:isBoxedIn()
        end
        return false
    end)
    lu.assertTrue(boxedAtStart, 'the case needs a rig that can not turn back at the start')
    lu.assertTrue(before > 10)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0, 'stones left after the rig backed out')
    lu.assertTrue((sim.reverseMoves or 0) > 0, 'the rig reversed')
    lu.assertEquals(sim.movedLoweredInReverse or 0, 0, 'reversed with the picker lowered')
    lu.assertTrue((sim.numNoPath or 0) <= C.MAX_BACK_OUTS_IN_ROW, tostring(sim.numNoPath) .. ' failed searches')
end

--- Every lane had a failed try, but a cluster still has tries and a heading not searched: hasUntriedLane, so its
--- lanes are not given up after MAX_FAILED_SEARCHES_IN_ROW (before: every lane tried once ended the job).
function TestRockPickerStrategy:testAClusterWithAnOpenHeadingIsNotGivenUp()
    newSim(120, 60, { capacity = 4000 })
    addStones(40, 30, 41, 31)
    addStones(80, 20, 81, 21)
    run(4000, function() return sim.s.lanes ~= nil and #sim.s.lanes > 0 and sim.s.state == sim.s.states.SELECTING_LANE end)
    local st = sim.s
    lu.assertTrue(#st.lanes >= 2)
    for _, l in ipairs(st.lanes) do
        lu.assertTrue(l.isCluster)
        st:countFailedTry(l)
    end
    lu.assertTrue(st:hasUntriedLane(), 'clusters with tries and headings left')
    for _, l in ipairs(st.lanes) do
        for _ = 2, st:getMaxTries(l) do
            st:countFailedTry(l)
        end
    end
    lu.assertFalse(st:hasUntriedLane(), 'every cluster at its last try')
end

--- The finish goal 1.5 vehicle lengths before the start marker would put the picker off the field (in a test run
--- on field 44: the path to the finish was then searched without the field rule and took the rig 2.5 m outside). A
--- closer goal keeps the rig in the field and the path keeps the field rule.
function TestRockPickerStrategy:testFinishPathKeepsTheRigInTheField()
    newSim(120, 80, { capacity = 4000 })
    -- the rig ends 16 m from the field edge facing into the field; 1.5 vehicle lengths (15 m in the sim) back
    -- would put the rig over the edge, half a length (5 m) does not
    sim.startPosition = { 20, -16, 0 }
    addStones(60, 40, 70, 41)
    sim.directBlocked = true
    run(40000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    local finish
    for _, c in ipairs(sim.contexts) do
        if c.kind == 'finish' then
            finish = c
        end
    end
    lu.assertNotNil(finish, 'a search to the finish')
    local validator = finish.context._nodeValidator
    lu.assertFalse(validator({ x = 60, y = -20, t = 0, d = 50 }), 'a node off the field is rejected')
    local goal = sim.s.pathTarget.goal
    lu.assertTrue(G.areOutlinesInsideField(G.getRigOutlines(sim.s.rig, goal, { x = 0, y = 1 }, 0), sim.s.field))
    lu.assertNotNil(sim.s.pathTarget.tail, 'a closer goal with the straight to the marker, not the marker itself')
end

--- A tree on one side of a lane end: the U-turn to the other side is free, the lane is driven whole in one pass
--- (the exit zone of a U-turn is about 20 m wide to one side; with one side only the lane was clipped). A dense
--- row (one cell row full of stones), so the lane runs along it: scattered stones are cluster sweeps of any heading.
function TestRockPickerStrategy:testTreeOnOneSideOfTheLaneEnd()
    newSim(140, 80, { capacity = 4000 })
    addStones(40, 40, 61, 42)
    -- north of the east end and south of the west end: a left turn is blocked at either end
    table.insert(sim.obstacles, { x = 73, y = 52, r = 1 })
    table.insert(sim.obstacles, { x = 28, y = 28, r = 1 })
    run(40000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertEquals(sim.s.numPasses, 1)
end

--- Every failed search is in the log with where from and to and what the node check rejected (in a test run 21
--- of 26 searches on field 44 failed and the log said only "no path").
function TestRockPickerStrategy:testFailedSearchIsLogged()
    newSim(120, 80, { capacity = 4000 })
    addStones(40, 30, 60, 31)
    sim.directBlocked = true
    sim.noPathTo = function() return true end
    run(40000)
    local found
    for _, l in ipairs(sim.log) do
        if l:find('No path to lane') and l:find('node check') and l:find('U%-turn room at the start') then
            found = l
        end
    end
    lu.assertNotNil(found, 'a failed search in the log')
end


--- The Degelman rig as the job measured it in a test run (its Rig: log line): picker box, tractor box
--- front and back, work area, discharge, hitch, drawbar, turning radius. The tractor width is not in the line
--- (no source): 2.6 m.
local function measuredRig()
    return {
        boxes = { { front = 3.81, back = -1.09, left = 1.3, right = -1.3 },
                  { front = -0.31, back = -5.76, left = -0.92, right = -4.22 } },
        work = { left = -2.59, forward = -3.72, width = 1.97 },
        discharge = { left = -2.57, forward = -5.90, height = 1.21 },
        hitch = { left = 0, forward = -0.77 }, hitchToAxle = 3.9, turningRadius = 8,
    }
end

--- Field 42 of a test run in the sim frame: x -255..0, z -200..-161 of the map (sim x = map x + 255, sim z =
--- map z + 161). An estimate from the logged tractor positions and the field area (137.9 m2 is 1.40 percent of
--- it); the polygon itself was not logged.
local function field42(options)
    options = options or {}
    options.capacity, options.realDubins = 4000, true
    newSim(255, 39, options)
    sim.rig = measuredRig()
    sim.directBlocked = true
end

--- In a test run on field 42: after a pass to the east the rig stood at -17.9/-186.6 heading east, and the
--- lane choice took lane 431 and the like (the Dubins length to them was short: 6 to 11 m) with the heading
--- reversed next to the east and south edges; no forward path exists there and the search failed, 5 times in a
--- row. The lane choice now counts the length of a clear manoeuvre (or the Dubins length plus
--- NO_MANEUVER_PENALTY when there is none): the rig drives the row in the open field first, with no failed search
--- before it. The near row is an edge lane (its heading is fixed) that starts in the corner: forward only it can
--- not be reached from anywhere, the reverse fallback reaches it.
function TestRockPickerStrategy:testLaneChoiceAvoidsApproachesThatNeedAReversal()
    field42({ reverserNode = 'aiReverserNode' })
    -- the rig at the logged pose
    sim.x, sim.z, sim.dx, sim.dz = 255 - 17.9, -(186.6 - 161), 1, 0
    -- near row: the logged lane's cells, the work line of a lane to the west with its lead-in start at
    -- -11.7/-193.2 (sim y 32.2): work-area centre 2.59 m to the right of the tractor, y 34.8
    addStones(200, 34, 238, 35)
    -- a row in the open middle of the field, 60 m to the west
    addStones(120, 15, 160, 16)
    local nearGoal = function(goal) return goal.x > 225 and goal.y > 28 and math.cos(goal.t) < -0.9 end
    sim.noPathTo = nearGoal
    sim.reversePathTo = nearGoal
    local failedBeforeFirstPass
    run(200000, function(sim)
        if failedBeforeFirstPass == nil and sim.lowered then
            failedBeforeFirstPass = sim.numNoPath or 0
        end
        return false
    end)
    lu.assertEquals(failedBeforeFirstPass, 0, 'no failed search before the first pass')
    lu.assertEquals(sim.message.name, 'SUCCESS')
    -- the near row is scatter (one stone per cell row, under DENSE_PATCH_MIN_SHARE): cluster sweeps. Its east end
    -- lies in the corner, 4.5 m from the north edge and 17 m from the east edge: no sweep has the room to arrive
    -- at its lead-in start there, and the reverse paths that were to reach it were rejected in game every time
    -- (seen in a test run). Those cells are reported out of reach at the plan, never dropped.
    lu.assertEquals(countUnreportedStones(), 0, 'every stone left is reported')
    lu.assertTrue(countStones() <= 4, countStones() .. ' stones left')
end

--- The same goal as the logged failures, for the manoeuvre itself: from -17.9/-186.6 heading east to
--- the lead-in start of a lane to the west 50 m on, a U-turn to the north and a straight (findAnalyticApproach
--- with the real Dubins solver and the measured rig). Before, only the shortest Dubins path was tried and it
--- left the field.
function TestRockPickerStrategy:testManeuverReachesALaneBehindTheRig()
    field42()
    sim.x, sim.z, sim.dx, sim.dz = 255 - 17.9, -(186.6 - 161), 1, 0
    addStones(100, 20, 101, 21)
    run(5000, function(sim) return sim.s.rig ~= nil and sim.s.lanes ~= nil and #sim.s.lanes > 0 end)
    local s = sim.s
    sim.stopped = false
    sim.x, sim.z, sim.dx, sim.dz = 255 - 17.9, -(186.6 - 161), 1, 0
    local h = { x = -1, y = 0 }
    -- 9 m north of the rig, the lane's first cell 40 m west: only a loop to the north and back reaches it
    local T0 = { x = 200, y = 25.6 - 9 }
    s.maneuverChecksLeft = nil
    local course, goal = s:findAnalyticApproach(s:getStartState(), { id = 0, cells = {} }, T0, h)
    lu.assertNotNil(course, 'a forward manoeuvre')
    lu.assertTrue(goal.x >= T0.x, 'the goal is on the lane line before the first cell')
end

--- A long approach (more than PATH_LONG_SEARCH_DISTANCE) gets the long budget (in a test run a 226 m search to a
--- 41 cell lane failed at 2000 iterations).
function TestRockPickerStrategy:testLongApproachSearchGetsTheLongBudget()
    newSim(200, 80, { capacity = 4000 })
    addStones(160, 40, 175, 41)
    sim.directBlocked = true
    run(40000)
    local first
    for _, c in ipairs(sim.contexts) do
        if c.kind == 'lane' then
            first = first or c
        end
    end
    lu.assertNotNil(first)
    lu.assertEquals(first.context._maxIterations, C.PATH_MAX_ITERATIONS_LONG)
end

--- A rig that turns wide needs a long loop even to a near goal (the Degelman rockKing: 15 m radius, 4 of 8 forward
--- searches failed at 2000 iterations, all to lanes 8 to 11 m away, rockking-mini-1224-142729): the long budget
function TestRockPickerStrategy:testWideTurningRigGetsTheLongSearchBudget()
    newSim(120, 80, { capacity = 4000 })
    addStones(60, 40, 70, 41)
    run(50)
    local s = sim.s
    local from, near = { x = 10, y = 10 }, { x = 20, y = 10 }
    for radius, budget in pairs({ [8] = C.PATH_MAX_ITERATIONS, [15] = C.PATH_MAX_ITERATIONS_LONG }) do
        s.turningRadius = radius
        lu.assertEquals(s:getMaxIterations('lane', from, near), budget, 'radius ' .. radius)
    end
end

--- No forward path to the only lane: the fallback search may reverse (the Degelman tool has a reverser node,
--- rockPicker.xml toolReverserDirectionNode), and the stones are picked. Before, the lane was left over.
function TestRockPickerStrategy:testReverseFallbackWhenNoForwardPath()
    newSim(120, 80, { capacity = 4000, reverserNode = 'aiReverserNode' })
    addStones(60, 40, 70, 41)
    sim.directBlocked = true
    sim.noPathTo = function() return true end
    sim.reversePathTo = function() return true end
    run(60000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertTrue((sim.numReverseSearches or 0) >= 1)
    lu.assertTrue((sim.reverseMoves or 0) > 0, 'the rig reversed')
    lu.assertEquals(sim.movedLoweredInReverse or 0, 0)
end

--- Guard: the picker lowered as a reverse part starts is raised and the rig stands until it is, never reversing
--- lowered; without the tool's reverser node no search may reverse at all.
function TestRockPickerStrategy:testNoReversingWithThePickerLowered()
    newSim(120, 80, { capacity = 4000, reverserNode = 'aiReverserNode' })
    addStones(60, 40, 70, 41)
    sim.directBlocked = true
    sim.noPathTo = function() return true end
    sim.reversePathTo = function() return true end
    sim.lowerOnReverse = true
    run(60000)
    lu.assertTrue(sim.loweredOnReverse == true, 'the sim lowered the picker in reverse')
    lu.assertTrue((sim.reverseMoves or 0) > 0)
    lu.assertEquals(sim.movedLoweredInReverse or 0, 0, 'moved in reverse with the picker lowered')
    lu.assertEquals(countStones(), 0)

    newSim(120, 80, { capacity = 4000 })
    addStones(60, 40, 70, 41)
    sim.directBlocked = true
    sim.noPathTo = function() return true end
    sim.reversePathTo = function() return true end
    run(60000)
    lu.assertEquals(sim.numReverseSearches or 0, 0, 'no reverser node: forward only')
end

--- The picker takes 1.5 s to rise (sim.raiseMs): the engine's getIsLowered is the commanded state
--- (Attachable.lua:1596-1603, jointDesc.moveDown), false at once, so the reverse part waits for the real raised state
--- (RockPickerController:isRaised), not one update. Bounded by RAISE_WAIT_MAX_MS.
function TestRockPickerStrategy:testNoReversingUntilThePickerIsUp()
    newSim(120, 80, { capacity = 4000, reverserNode = 'aiReverserNode' })
    addStones(60, 40, 70, 41)
    sim.raiseMs = 1500
    sim.directBlocked = true
    sim.noPathTo = function() return true end
    sim.reversePathTo = function() return true end
    sim.lowerOnReverse = true
    run(60000)
    lu.assertTrue(sim.loweredOnReverse == true, 'the sim lowered the picker in reverse')
    lu.assertTrue((sim.reverseMoves or 0) > 0)
    lu.assertEquals(sim.movedRisingInReverse or 0, 0, 'reversed while the picker was still rising')
    lu.assertEquals(countStones(), 0)
end

--- A forward search fails and only a path with reversing reaches the goal, the picker slow or unable to report raised.
local function newReverseSim(raiseMs)
    newSim(120, 80, { capacity = 4000, reverserNode = 'aiReverserNode' })
    addStones(60, 40, 70, 41)
    sim.raiseMs = raiseMs
    sim.directBlocked = true
    sim.noPathTo = function() return true end
    sim.reversePathTo = function() return true end
    sim.lowerOnReverse = true
end

local function countLines(text)
    local n = 0
    for _, line in ipairs(sim.log) do
        if line:find(text, 1, true) then
            n = n + 1
        end
    end
    return n
end

--- The picker up only after the first wait: the raise is commanded once more and the rig reverses when it is up.
function TestRockPickerStrategy:testTheSecondRaiseWaitLetsTheRigReverse()
    newReverseSim(C.RAISE_WAIT_MAX_MS * 1.5)
    local repeats = 0
    local raiseImplements = AIDriveStrategyRockPicker.raiseImplements
    AIDriveStrategyRockPicker.raiseImplements = function(self)
        if self.reverseRaiseRepeated then
            repeats = repeats + 1
        end
        return raiseImplements(self)
    end
    run(60000)
    AIDriveStrategyRockPicker.raiseImplements = raiseImplements
    lu.assertTrue((sim.reverseMoves or 0) > 0, 'the rig reversed')
    lu.assertEquals(sim.movedRisingInReverse or 0, 0, 'reversed with the picker not up')
    lu.assertTrue(repeats >= 1, 'the raise was repeated')
    lu.assertEquals(countLines('giving up the reverse move'), 0)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
end

--- A picker up later than both waits: the reverse move is dropped, the job waits for the picker before a failed
--- forward search counts against the lane, and picks the stones.
function TestRockPickerStrategy:testNeverReversingWithASlowPicker()
    newReverseSim(2 * C.RAISE_WAIT_MAX_MS + 1000)
    run(60000)
    lu.assertEquals(sim.movedRisingInReverse or 0, 0, 'reversed with the picker not up')
    lu.assertTrue(countLines('giving up the reverse move') >= 1)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
end

--- A picker that never reports raised: the rig never reverses and the job says why stones are left.
function TestRockPickerStrategy:testAStuckPickerEndsTheJob()
    newReverseSim(1e12)
    run(60000)
    lu.assertEquals(sim.movedRisingInReverse or 0, 0, 'reversed with the picker not up')
    lu.assertEquals(sim.message.name, 'CP_ERROR_ROCK_PICKER_NOT_RAISED')
    lu.assertTrue(countStones() > 0)
end

--- A picker that never reports raised while forward searches still succeed: after
--- MAX_RAISE_FAILURES_IN_ROW dropped reverse moves the job stops with its own message.
function TestRockPickerStrategy:testRepeatedRaiseFailuresStopTheJob()
    newReverseSim(1e12)
    -- more patches far apart: more lanes, each with a failed forward search first
    addStones(30, 20, 34, 21)
    addStones(80, 60, 84, 61)
    addStones(30, 60, 34, 61)
    addStones(90, 20, 94, 21)
    sim.noPathTo = function() return not sim.s.forwardOnly end
    run(60000)
    lu.assertEquals(sim.movedRisingInReverse or 0, 0, 'reversed with the picker not up')
    lu.assertTrue(sim.stopped, 'the job ended')
    lu.assertEquals(sim.message.name, 'CP_ERROR_ROCK_PICKER_NOT_RAISED')
    lu.assertEquals(countLines('giving up the reverse move'), C.MAX_RAISE_FAILURES_IN_ROW)
end

--- A path with a reverse part longer than MAX_REVERSE_SEGMENT is not driven (no source for the cap: a design
--- value). Unit check of the path test.
function TestRockPickerStrategy:testLongReversePartIsRejected()
    newSim(120, 80, { capacity = 4000 })
    addStones(60, 40, 61, 41)
    run(5000, function(sim) return sim.s.lanes ~= nil and #sim.s.lanes > 0 end)
    local s = sim.s
    local function course(reverse, forward)
        local points = {}
        for i = 0, reverse do
            table.insert(points, { x = 50 - i, z = -40, rev = i > 0 })
        end
        for i = 1, forward do
            table.insert(points, { x = 50 - reverse + i, z = -40 })
        end
        return Course(points)
    end
    lu.assertTrue(s:isReverseCourseOk(course(C.MAX_REVERSE_SEGMENT - 1, 20)))
    lu.assertFalse(s:isReverseCourseOk(course(C.MAX_REVERSE_SEGMENT + 2, 20)), 'reverse part too long')
    lu.assertFalse(s:isReverseCourseOk(course(6, 3)), 'too little forward before the goal')
    -- in two test runs every reverse path was rejected at 12 m
    lu.assertTrue(s:isReverseCourseOk(course(20, 20)), 'a 20 m reverse part')
    lu.assertTrue(C.MAX_REVERSE_SEGMENT >= 20)
    -- a rejected path is a failed search in the job report (in a test run: "21 pathfinder calls (0 failed)")
    local failures = s.stats.pathfinderFailures
    s.pathTarget = { kind = 'lane', lane = s.lanes[1], reverseSearch = true }
    s.state = s.states.WAITING_FOR_PATHFINDER
    s:onPathfindingFinished(nil, true, course(C.MAX_REVERSE_SEGMENT + 2, 20), false)
    lu.assertEquals(s.stats.pathfinderFailures, failures + 1, 'the rejected path counts as failed')
end

--- Left-over cells are tried once more before the job ends (before, nothing reopened them). A
--- vehicle parked on a row blocks it in every heading, so the cells are left over as blocked; it drives off later
--- and the final round picks them. The reopen is once per job: a block that stays is reported, no loop.
function TestRockPickerStrategy:testLeftOverCellsAreTriedOnceMoreAtTheEnd()
    for _, staysParked in ipairs({ false, true }) do
        newSim(120, 80, { capacity = 4000 })
        addStones(40, 40, 50, 41)
        addStones(80, 20, 90, 21)
        local obstacle = { x = 45, y = 40.5, r = 2 }
        table.insert(sim.obstacles, obstacle)
        local removedAt
        run(200000, function(sim)
            local _, byReason = sim.s.ledger:getAreas()
            if not staysParked and not removedAt and (byReason[RockPickerLedger.BLOCKED] or 0) > 0 then
                removedAt = g_time
                table.remove(sim.obstacles, 1)
            end
            return false
        end)
        lu.assertEquals(sim.message.name, 'SUCCESS')
        if staysParked then
            lu.assertTrue(countStones() > 0)
            lu.assertEquals(countUnreportedStones(), 0, 'what stays blocked is reported')
        else
            lu.assertNotNil(removedAt, 'the row was left over as blocked first')
            lu.assertEquals(countStones(), 0, 'the left-over row was not tried again')
        end
    end
end

--- Design choice: driving off the side of the field is fine when there are no obstructions.
--- Stones 9 to 13 m from the short ends of a 26 m wide field: kept in the field the rig can not turn to them and
--- leaves them over; on the farm's clear ground next to the field it turns there and picks them all. The rig never
--- goes beyond OUTSIDE_FIELD_MARGIN, and the work-area centre is outside the field only on the lowering lead-in.
function TestRockPickerStrategy:testRigTurnsOnClearGroundNextToTheField()
    local function case(outsideClear)
        newSim(120, 26, { capacity = 4000, outsideClear = outsideClear })
        sim.x, sim.z, sim.dx, sim.dz = 60, -13, 1, 0
        addStones(9, 6, 13, 7)
        addStones(107, 18, 111, 19)
        local worstRig, worstWork = 0, 0
        local function outside(p)
            return math.max(0, -p.x, p.x - 120, -p.y, p.y - 26)
        end
        run(200000, function(sim)
            if sim.s.rig then
                local p, u = tractorPose()
                for _, o in ipairs(G.getRigOutlines(sim.s.rig, p, u, 0)) do
                    for _, c in ipairs(o) do
                        worstRig = math.max(worstRig, outside(c))
                    end
                end
                if sim.lowered then
                    worstWork = math.max(worstWork, outside(workCentre()))
                end
            end
            return false
        end)
        lu.assertEquals(sim.message.name, 'SUCCESS')
        return countStones(), worstRig, worstWork
    end
    local leftInside = case(false)
    lu.assertTrue(leftInside > 0, 'the case needs stones the rig can not reach in the field')
    local left, worstRig, worstWork = case(true)
    lu.assertEquals(left, 0, 'stones left with clear ground next to the field')
    lu.assertTrue(worstRig > 0, 'the rig used the ground next to the field')
    -- the sim draws the picker straight behind the tractor (no trailer swing): 1 m for that
    lu.assertTrue(worstRig <= C.OUTSIDE_FIELD_MARGIN + 1, string.format('rig %.1f m outside', worstRig))
    lu.assertTrue(worstWork <= sim.s:getLoweringDistance(sim.s:getPickingSpeed()) + 0.5,
            string.format('work area lowered %.1f m outside', worstWork))
end

--- Stones at the west end of a 26 m wide field the rig can reach only over the ground next to it, with a row of
--- trees there: the report says they are blocked by an object next to the field, not just out of reach.
function TestRockPickerStrategy:testReportNamesTheObjectNextToTheField()
    -- a narrow strip of ground next to the field, so that the trees really shut the west end (with 11 m the rig
    -- gets round them)
    local margin = C.OUTSIDE_FIELD_MARGIN
    C.OUTSIDE_FIELD_MARGIN = 8
    newSim(120, 26, { capacity = 4000, outsideClear = true })
    sim.x, sim.z, sim.dx, sim.dz = 60, -13, 1, 0
    addStones(9, 6, 13, 7)
    -- past the field's sides by more than OUTSIDE_FIELD_MARGIN: no way round
    for y = -14, 40, 2 do
        table.insert(sim.obstacles, { x = -3, y = y, r = 1 })
    end
    run(200000)
    C.OUTSIDE_FIELD_MARGIN = margin
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue(countStones() > 0, 'the case needs stones the trees keep the rig from')
    local _, byReason = sim.s.ledger:getAreas()
    lu.assertTrue((byReason[RockPickerLedger.NEXT_TO_OBJECT] or 0) > 0, 'left over as next to an object')
    local text = sim.notifications[#sim.notifications] or ''
    local area = tonumber(text:match('next to objects (%d+)'))
    lu.assertTrue(area and area > 0, 'the report names the area next to objects: ' .. text)
end

--- The ground check next to the field: the farm's land, no field ground, no water, not steep (C.OUTSIDE_MAX_SLOPE).
function TestRockPickerStrategy:testGroundNextToTheFieldIsChecked()
    newSim(60, 40, { outsideClear = true })
    startStrategy()
    local s = sim.s
    s.farmId = 1
    local saved = { getTerrainHeightAtWorldPos, CpFieldUtil.isOnFieldArea, g_currentMission.environmentAreaSystem }
    local height = function() return 10 end
    getTerrainHeightAtWorldPos = function(_, x, _, z) return height(x, z) end
    lu.assertTrue(s:checkOutsideGround(-3, -20), 'flat own land')
    height = function(x) return 10 + x * (C.OUTSIDE_MAX_SLOPE + 0.05) end
    lu.assertFalse(s:checkOutsideGround(-3, -20), 'steep')
    height = function() return 10 end
    g_currentMission.environmentAreaSystem = { getWaterYAtWorldPosition = function() return 10.5 end }
    lu.assertFalse(s:checkOutsideGround(-3, -20), 'water')
    g_currentMission.environmentAreaSystem = nil
    CpFieldUtil.isOnFieldArea = function() return true end
    local savedId = CpFieldUtil.getFieldIdAtWorldPosition
    CpFieldUtil.getFieldIdAtWorldPosition = function() return s.fieldId end
    lu.assertTrue(s:checkOutsideGround(-0.4, -20), 'this field\'s own ground just outside its boundary')
    CpFieldUtil.getFieldIdAtWorldPosition = function() return (s.fieldId or 0) + 7 end
    lu.assertFalse(s:checkOutsideGround(-3, -20), 'another field\'s ground')
    CpFieldUtil.getFieldIdAtWorldPosition = savedId
    CpFieldUtil.isOnFieldArea = nil
    sim.accessLand = function() return false end
    lu.assertFalse(s:checkOutsideGround(-3, -20), 'land the farm may not use')
    sim.accessLand = nil
    getTerrainHeightAtWorldPos, CpFieldUtil.isOnFieldArea, g_currentMission.environmentAreaSystem = saved[1], saved[2], saved[3]
end

--- Objects on the ground next to the field (in a test run the rig went 1.2 to 1.8 m outside the field over an
--- object while the ground check said clear): an object within half a cell plus OUTSIDE_OBJECT_CLEARANCE of the
--- point makes the ground not clear; the result is read again after OUTSIDE_GROUND_CACHE_MS.
function TestRockPickerStrategy:testObjectsNextToTheFieldAreNotClearGround()
    newSim(60, 40, { outsideClear = true })
    startStrategy()
    local s = sim.s
    s.farmId = 1
    -- world (-3, -20) is pure (-3, 20); the obstacles are circles in the pure frame
    lu.assertTrue(s:checkOutsideGround(-3, -20), 'nothing there')
    local tree = { x = -3, y = 20, r = 0.3 }
    table.insert(sim.obstacles, tree)
    lu.assertFalse(s:checkOutsideGround(-3, -20), 'a tree on the point')
    tree.x = -3 - (C.OUTSIDE_GROUND_CELL / 2 + C.OUTSIDE_OBJECT_CLEARANCE)
    lu.assertFalse(s:checkOutsideGround(-3, -20), 'a tree within the clearance')
    tree.x = -3 - (C.OUTSIDE_GROUND_CELL / 2 + C.OUTSIDE_OBJECT_CLEARANCE) - 0.5
    lu.assertTrue(s:checkOutsideGround(-3, -20), 'a tree farther away')
    -- the cache: a vehicle parked there, then gone
    tree.x = -3
    lu.assertFalse(s:isOutsideGroundOk({ x = -6, y = 20 }) and s:isOutsideGroundOk({ x = -3, y = 20 }), 'blocked')
    table.remove(sim.obstacles)
    lu.assertFalse(s:isOutsideGroundOk({ x = -3, y = 20 }), 'kept within the cache time')
    g_time = g_time + C.OUTSIDE_GROUND_CACHE_MS + 1
    lu.assertTrue(s:isOutsideGroundOk({ x = -3, y = 20 }), 'read again after the cache time')
end

--- The job's own collision checks (sweeps, the ground next to the field) leave no debug boxes behind: upstream adds
--- one per colliding check (PathfinderCollisionDetector.lua:124-125) and clears the list only when a search starts,
--- so a job that checks many sweeps without a search would grow it for ever.
function TestRockPickerStrategy:testOwnChecksLeaveNoDebugBoxes()
    newSim(120, 80, { capacity = 4000 })
    addStones(60, 30, 61, 31)
    addStones(40, 50, 46, 51)
    -- trees next to the stones and on the ground west of the field
    table.insert(sim.obstacles, { x = 58, y = 30.5, r = 1 })
    table.insert(sim.obstacles, { x = 63, y = 30.5, r = 1 })
    table.insert(sim.obstacles, { x = -3, y = 40, r = 1 })
    PathfinderUtil.overlapBoxes = { 'a box of an earlier search' }
    local most, sweepsBlocked = 0, 0
    run(60000, function(sim)
        most = math.max(most, #PathfinderUtil.overlapBoxes)
        sweepsBlocked = sim.s.lastSweepHit and sweepsBlocked + 1 or sweepsBlocked
        return false
    end)
    lu.assertTrue(sweepsBlocked > 0, 'a sweep was blocked')
    sim.s.outsideGround = nil
    lu.assertFalse(sim.s:checkOutsideGround(-3, -40), 'the tree west of the field')
    lu.assertEquals(#PathfinderUtil.overlapBoxes, 1, 'only the box of the earlier search is left')
    lu.assertTrue(most <= 1, most .. ' boxes at most')
end

--- Lane selection is spread over updates: 12 rows whose sweeps a tree line blocks (each lane fails in prepareLane)
--- cost at most one lane choice per update and at most PATH_CHECKS_PER_UPDATE path checks (makeCheckedCourse) per
--- update. Before, one update looped over up to 10 failing lanes with a fresh choice (MANEUVER_CHECKS_PER_CHOICE
--- checks) each.
function TestRockPickerStrategy:testLaneSelectionIsSpreadOverUpdates()
    newSim(120, 80, { capacity = 4000 })
    for i = 0, 11 do
        local y = 12 + 5 * i
        addStones(40, y, 46, y + 1)
        -- trees just past both ends of each row: every sweep through a row hits one
        table.insert(sim.obstacles, { x = 38, y = y + 0.5, r = 0.6 })
        table.insert(sim.obstacles, { x = 48.5, y = y + 0.5, r = 0.6 })
    end
    local perUpdate = {}
    local function count(name)
        local f = AIDriveStrategyRockPicker[name]
        AIDriveStrategyRockPicker[name] = function(...)
            local c = perUpdate[g_updateLoopIndex] or {}
            perUpdate[g_updateLoopIndex] = c
            c[name] = (c[name] or 0) + 1
            return f(...)
        end
        return f
    end
    local chooseLane, makeCheckedCourse = count('chooseLane'), count('makeCheckedCourse')
    run(40000)
    AIDriveStrategyRockPicker.chooseLane, AIDriveStrategyRockPicker.makeCheckedCourse = chooseLane, makeCheckedCourse
    local most = { chooseLane = 0, makeCheckedCourse = 0 }
    for _, c in pairs(perUpdate) do
        for k, v in pairs(c) do
            most[k] = math.max(most[k], v)
        end
    end
    lu.assertNotNil(sim.message, 'the job ends')
    lu.assertTrue(most.chooseLane <= 1, most.chooseLane .. ' lane choices in one update')
    lu.assertTrue(most.makeCheckedCourse <= C.PATH_CHECKS_PER_UPDATE,
            most.makeCheckedCourse .. ' path checks in one update')
end

--- The ground check cache next to the field is pruned: results older than OUTSIDE_GROUND_CACHE_MS are dropped (at
--- most every OUTSIDE_GROUND_PRUNE_MS), so a long job does not keep every cell it ever checked.
function TestRockPickerStrategy:testOutsideGroundCacheIsPruned()
    newSim(60, 40, { outsideClear = true })
    startStrategy()
    local s = sim.s
    s.farmId = 1
    for i = 1, 50 do
        s:isOutsideGroundOk({ x = -2 - i, y = 20 })
    end
    local function size()
        local n = 0
        for _ in pairs(s.outsideGround) do n = n + 1 end
        return n
    end
    lu.assertEquals(size(), 50)
    g_time = g_time + math.max(C.OUTSIDE_GROUND_CACHE_MS, C.OUTSIDE_GROUND_PRUNE_MS or 0) + 1
    s:isOutsideGroundOk({ x = -3, y = 30 })
    lu.assertEquals(size(), 1, 'only the cell checked now is kept')
end

--- The planned rig outline 0.5 m past the field edge, a creek 2.0 m out: the real rig swings about 1.2 m wider than
--- planned in a U-turn (seen in a test run), so the ground check next to the field reads the outline grown by OUTSIDE_PLAN_MARGIN
--- and the pose is not drivable. The 8 m reach (OUTSIDE_FIELD_MARGIN) is measured on the planned outline as before.
function TestRockPickerStrategy:testGroundCheckCoversTheWiderRealSwing()
    local asked = 0
    local field = { boundary = G.preparePolygon({ { x = 0, y = 0 }, { x = 50, y = 0 }, { x = 50, y = 50 }, { x = 0, y = 50 } }),
                    islands = {},
                    outside = { margin = C.OUTSIDE_FIELD_MARGIN, isGroundOk = function(p)
                        asked = asked + 1
                        return p.x < 52
                    end } }
    local box = { { x = 45, y = 10 }, { x = 50.5, y = 10 }, { x = 50.5, y = 20 }, { x = 45, y = 20 } }
    lu.assertFalse(G.isOutlineInsideField(box, field), 'the creek 2 m out is inside the real swing')
    lu.assertTrue(asked > 0)
    -- planned 0.2 m inside the edge, a creek 0.8 m outside: the real swing reaches it
    asked = 0
    field.outside.isObjectFree = function(p) asked = asked + 1; return p.x < 50.8 end
    local inner = { { x = 40, y = 10 }, { x = 49.8, y = 10 }, { x = 49.8, y = 20 }, { x = 40, y = 20 } }
    lu.assertFalse(G.isOutlineInsideField(inner, field), 'planned inside, the creek 0.8 m out in the real swing')
    -- far from the edge: no ground is asked
    asked = 0
    lu.assertTrue(G.isOutlineInsideField({ { x = 20, y = 10 }, { x = 30, y = 10 }, { x = 30, y = 20 }, { x = 20, y = 20 } }, field))
    lu.assertEquals(asked, 0)
    -- a box 7 m out on clear ground is still within reach (the margin is not grown)
    field.outside.isGroundOk = function() return true end
    field.outside.isObjectFree = function() return true end
    local far = { { x = 45, y = 10 }, { x = 57, y = 10 }, { x = 57, y = 20 }, { x = 45, y = 20 } }
    lu.assertTrue(G.isOutlineInsideField(far, field))
end

--- The grown outline changes nothing in the field: the planned lanes (cells and headings) on fixtures with stones
--- inside and near every edge are the same with OUTSIDE_PLAN_MARGIN 0 and with its value, and so is the result.
function TestRockPickerStrategy:testPlanIsUnchangedByThePlanMargin()
    local function plan(margin)
        local saved = C.OUTSIDE_PLAN_MARGIN
        C.OUTSIDE_PLAN_MARGIN = margin
        newSim(120, 80, { capacity = 4000, outsideClear = true })
        addStones(40, 30, 46, 31)
        addStones(2, 40, 4, 42)
        addStones(116, 10, 118, 12)
        addStones(60, 1, 62, 2)
        addStones(80, 77, 82, 78)
        local lanes
        run(150000, function(sim)
            if not lanes and sim.s.lanes and #sim.s.lanes > 0 then
                lanes = {}
                for _, l in ipairs(sim.s.lanes) do
                    table.insert(lanes, string.format('%d:%.2f:%.2f', #l.cells, l.h.x, l.h.y))
                end
                table.sort(lanes)
            end
            return false
        end)
        C.OUTSIDE_PLAN_MARGIN = saved
        return table.concat(lanes or {}, ' '), countStones(), sim.message and sim.message.name
    end
    local a, leftA, msgA = plan(0)
    local b, leftB, msgB = plan(C.OUTSIDE_PLAN_MARGIN)
    lu.assertEquals(b, a)
    lu.assertEquals(msgB, msgA)
    if os.getenv('RP_COUNT') then print('stones left without, with the margin', leftA, leftB) end
    lu.assertEquals(leftB, leftA, 'stones left near the field edges')
end

--- A vehicle parked on the ground next to the field (the other picker): a lane whose exit turn there would hit it
--- is not clear (the physics check covers the ground outside too).
function TestRockPickerStrategy:testVehicleNextToTheFieldBlocksTheTurnThere()
    newSim(120, 26, { capacity = 4000, outsideClear = true })
    addStones(9, 6, 13, 7)
    run(5000, function(sim) return sim.s.lanes ~= nil and #sim.s.lanes > 0 end)
    local s = sim.s
    local turnsOutside = 0
    for _, lane in ipairs(s.lanes) do
        for _, l in ipairs(lane.variants or { lane }) do
            if s:isLaneClear(l) then
                local outlines = RockPickerPlanner.getLaneOutlines(l, s.rig, s.leadIn, true, 0)
                for _, o in ipairs(outlines) do
                    for _, c in ipairs(o) do
                        if c.x < 0 then
                            turnsOutside = turnsOutside + 1
                        end
                    end
                end
            end
        end
    end
    lu.assertTrue(turnsOutside > 0, 'the case needs sweeps that use the ground west of the field')
    -- the other rig parked over the whole strip west of the field
    for y = 0, 26, 2 do
        table.insert(sim.obstacles, { x = -4, y = y, r = 2.5 })
    end
    for _, lane in ipairs(s.lanes) do
        for _, l in ipairs(lane.variants or { lane }) do
            if s:isLaneClear(l) then
                local _, TE, TL = RockPickerPlanner.getLanePoses(l, s.rig, s.leadIn)
                local body = G.getSweptRigOutlines(s.rig, TL, l.h, s.leadIn + l.length, 0)
                for _, o in ipairs(body) do
                    for _, c in ipairs(o) do
                        lu.assertTrue(c.x > -1.5, string.format('a clear lane drives to %.1f, over the vehicle', c.x))
                    end
                end
            end
        end
    end
end

--- A dense square in a test run, one picker: 89 m2 left as blocked. A tree 8 m to either side of a lane end blocks
--- the U-turn there but not one after driving on (EXIT_STRAIGHTS): the lane is driven whole.
function TestRockPickerStrategy:testLaneEndWithATreeToEachSideIsDriven()
    newSim(140, 80, { capacity = 4000 })
    -- one cell row full of stones (a dense patch: its lane runs along the row)
    addStones(40, 30, 61, 32)
    sim.directBlocked = true
    -- beside both ends of the row, 8 m to each side
    for _, x in ipairs({ 74, 26 }) do
        table.insert(sim.obstacles, { x = x, y = 22, r = 1 })
        table.insert(sim.obstacles, { x = x, y = 38, r = 1 })
    end
    run(60000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertEquals(sim.s.numPasses, 1)
end


--- Turn the tractor so that the implement lines up with the next rock. In a 14 m strip (no
--- room for a loop) the rig stands on the lane line 5 m before the first cell: the full lead-in start is behind
--- it, half of it is ahead, and the picker is straight: the approach is the short lead-in. 1 m to the side and 9 m
--- before the cell an S-bend reaches the quarter lead-in, but the trailer model has the picker still off the line
--- at the cell: no approach (a search or another lane instead).
function TestRockPickerStrategy:testShortLeadInOnlyWhenThePickerLinesUp()
    newSim(200, 14, { capacity = 4000, realDubins = true })
    sim.rig = measuredRig()
    sim.directBlocked = true
    addStones(150, 9, 151, 10)
    run(5000, function(sim) return sim.s.rig ~= nil and sim.s.lanes ~= nil and #sim.s.lanes > 0 end)
    local s = sim.s
    sim.stopped = false
    local h = { x = 1, y = 0 }
    local function approach(ahead, lateral)
        sim.x, sim.z, sim.dx, sim.dz = 50, -6, 1, 0
        s.maneuverChecksLeft = nil
        return s:findAnalyticApproach(s:getStartState(), { id = 0, cells = {} }, { x = 50 + ahead, y = 6 + lateral }, h)
    end
    local course, goal = approach(5, 0)
    lu.assertNotNil(course, 'the short lead-in on the lane line')
    lu.assertAlmostEquals(55 - goal.x, 0.5 * s.leadIn, 0.01)
    lu.assertNil(approach(9, 1), 'the picker would not be on the line at the first cell')
end


--- Where no U-turn fits (the 14 m arm of testBoxedInFinishesAfterTheSearchesInARow) and the tool has a reverser
--- node, the first search may reverse at once: no forward search fails first, the stones are picked.
function TestRockPickerStrategy:testBoxedInSearchesWithReversingAtOnce()
    newSim(200, 100, { capacity = 4000, reverserNode = 'aiReverserNode' })
    sim.boundary = { { x = 0, y = 0, z = -40 }, { x = 60, y = 0, z = -40 }, { x = 60, y = 0, z = 0 },
                     { x = 200, y = 0, z = 0 }, { x = 200, y = 0, z = -100 }, { x = 60, y = 0, z = -100 },
                     { x = 60, y = 0, z = -54 }, { x = 0, y = 0, z = -54 } }
    sim.x, sim.z, sim.dx, sim.dz = 30, -47, -1, 0
    addStones(120, 50, 130, 51)
    sim.directBlocked = true
    sim.noPathTo = function() return true end
    sim.reversePathTo = function() return true end
    local firstNoPath
    run(200000, function(sim)
        if firstNoPath == nil and (sim.numReverseSearches or 0) > 0 then
            firstNoPath = sim.numNoPath or 0
        end
        return false
    end)
    lu.assertEquals(firstNoPath, 0, 'the reverse search came first')
    lu.assertEquals(countStones(), 0)
end

--- 20 km/h is fast for picking up rocks (seen in a test run). With Courseplay's default
--- settings (field speed 20, field work speed 25, VehicleSettingsSetup.xml:169-171) and no job speeds set, the
--- passes, lead-ins and short manoeuvres run at the picking speed default 8, the far approaches, the dump and the
--- finish at the transit default 12, reversing at REVERSE_SPEED.
local function speedSim(options)
    options.capacity = options.capacity or 300
    options.fieldWorkSpeed = options.fieldWorkSpeed or 25
    newSim(200, 80, options)
    addStones(20, 20, 30, 26)
    addStones(170, 50, 180, 56)
    sim.startPosition = { 20, -60, 0 }
end

function TestRockPickerStrategy:testSpeedsPerStateWithTheDefaults()
    speedSim({})
    run(80000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    local v = sim.topSpeed
    for _, key in ipairs({ 'pass', 'far', 'DRIVING_TO_DUMP', 'DRIVING_TO_FINISH' }) do
        lu.assertNotNil(v[key], key .. ' was driven')
    end
    lu.assertEquals(v.pass, C.DEFAULT_PICKING_SPEED, 'on the pass and its lead-in')
    lu.assertTrue((v.short or 0) <= C.DEFAULT_PICKING_SPEED, 'short manoeuvres between stones')
    lu.assertTrue((v.near or 0) <= C.DEFAULT_PICKING_SPEED, 'the end of a long approach')
    lu.assertEquals(v.far, C.DEFAULT_FIELD_TRANSIT_SPEED, 'to a far lane')
    lu.assertEquals(v.DRIVING_TO_DUMP, C.DEFAULT_FIELD_TRANSIT_SPEED)
    lu.assertEquals(v.DRIVING_TO_FINISH, C.DEFAULT_FIELD_TRANSIT_SPEED)
    lu.assertTrue((v.MOVING_FORWARD or 0) <= C.DEFAULT_PICKING_SPEED)
    lu.assertEquals(C.DEFAULT_PICKING_SPEED, 8)
    lu.assertEquals(C.DEFAULT_FIELD_TRANSIT_SPEED, 12)
end

--- The job's own speeds are used; the transit speed never above the vehicle's field speed, and no speed above the
--- picker's own speed limit (read from the picker: the Degelman's is 15, here other values so a hard-coded 15
--- cannot pass).
function TestRockPickerStrategy:testJobSpeedsAndTheirCaps()
    speedSim({})
    sim.jobSpeeds = { pickingSpeed = 6, fieldTransitSpeed = 18 }
    run(80000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(sim.topSpeed.pass, 6)
    lu.assertEquals(sim.topSpeed.far, 18)
    lu.assertEquals(sim.topSpeed.DRIVING_TO_FINISH, 18)

    speedSim({ fieldSpeed = 10 })
    sim.jobSpeeds = { pickingSpeed = 6, fieldTransitSpeed = 18 }
    run(80000)
    lu.assertEquals(sim.topSpeed.far, 10, 'capped by the field speed setting')
    lu.assertEquals(sim.topSpeed.DRIVING_TO_DUMP, 10)

    speedSim({ pickerSpeedLimit = 7 })
    sim.jobSpeeds = { pickingSpeed = 9, fieldTransitSpeed = 18 }
    run(80000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    for key, v in pairs(sim.topSpeed) do
        lu.assertTrue(v <= 7, key .. ' above the picker limit: ' .. v)
    end
    lu.assertEquals(sim.topSpeed.pass, 7)
    lu.assertEquals(sim.topSpeed.far, 7)
end

--- Reversing stays at REVERSE_SPEED whatever the job speeds are.
function TestRockPickerStrategy:testReverseSpeedStays()
    newSim(120, 80, { capacity = 4000, reverserNode = 'aiReverserNode' })
    addStones(60, 40, 70, 41)
    sim.directBlocked = true
    sim.noPathTo = function() return true end
    sim.reversePathTo = function() return true end
    sim.jobSpeeds = { pickingSpeed = 15, fieldTransitSpeed = 25 }
    run(60000)
    lu.assertEquals(sim.topSpeed.REVERSE, C.REVERSE_SPEED)
end

--- A test run on field 42 missed stones: at the east end, the
--- tractor at -17.9/-186.6 heading east, nearly every lane was a westbound pass along the grid whose lead-in started
--- 8 to 12 m from the east edge ("No path to lane 1223/485/1240/1205/1432/1397/1482/1420/1499/1436 ... 3 to 14 m");
--- at the west end the goals faced east 3 m from the edge (1357, 1294) or south (1465): 41 + 19 cells left over.
--- Such a goal can only be reached by turning in the last few metres of the field: the sim fails every search to
--- one (a stand-in for the logged failures). Scattered stones at both ends (map positions near the logged goals):
--- every stone is a cluster target with sweeps of several headings, and the choice takes one it can reach.
local function loggedEndStones()
    -- map x, map z of single stones (1 m squares)
    local stones = { { -9, -183 }, { -12, -190 }, { -15, -193 }, { -20, -186 }, { -26, -192 }, { -7, -176 },
                     { -246, -190 }, { -250, -176 }, { -240, -169 }, { -248, -183 } }
    for _, s in ipairs(stones) do
        local x, y = s[1] + 255, -(s[2] + 161)
        addStones(x, y, x + 1, y + 1)
    end
end

local function isFieldEndGoal(goal)
    -- the logged goals: x -7.7 to -13.7 heading -180 at the east end, x -252 heading 0 at the west end
    return (goal.x > 240 and math.cos(goal.t) < -0.5) or (goal.x < 12 and math.cos(goal.t) > 0.5)
end

function TestRockPickerStrategy:testScatterAtTheFieldEndsIsPickedFromTheInside()
    -- the Degelman has a reverser node (rockPicker.xml, toolReverserDirectionNode)
    field42({ reverserNode = 'aiReverserNode' })
    sim.x, sim.z, sim.dx, sim.dz = 255 - 17.9, -(186.6 - 161), 1, 0
    loggedEndStones()
    sim.noPathTo = isFieldEndGoal
    local goals = {}
    run(300000, function(sim)
        local t = sim.s.pathTarget
        if t and t.kind == 'lane' and t.goal and not goals[t] then
            goals[t] = true
        end
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    -- the sim's failures stand in for the pathfinder: the goals it fails are a guess beyond the logged ones, so a
    -- stone or two may stay; every one that stays is reported, none is dropped
    local _, byReason = sim.s.ledger:getAreas()
    local reported = 0
    for _, a in pairs(byReason) do
        reported = reported + a
    end
    lu.assertEquals(countStones(), reported, 'stones missed without a report')
    lu.assertTrue(countStones() <= 2, countStones() .. ' stones left')
    -- a failed search and its fallback with reversing allowed count two each, twice with the final round of the
    -- left-over cells (reopenLeftOverCells)
    lu.assertTrue((sim.numNoPath or 0) <= 8, (sim.numNoPath or 0) .. ' searches to a field end goal')
    -- the corner stones: swept toward the field end, then straight back with the picker raised (REVERSE_OUT_LENGTH)
    lu.assertTrue((sim.reverseMoves or 0) > 0, 'reversed out')
    lu.assertEquals(sim.movedLoweredInReverse or 0, 0, 'reversed with the picker lowered')

    -- without a reverser node no sweep reverses out: the corner stones are reported out of reach at the plan, the
    -- rest is picked, no search to a field end goal, no reversing
    field42()
    sim.x, sim.z, sim.dx, sim.dz = 255 - 17.9, -(186.6 - 161), 1, 0
    loggedEndStones()
    sim.noPathTo = isFieldEndGoal
    run(300000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue((sim.numNoPath or 0) <= 4)
    lu.assertEquals(sim.reverseMoves or 0, 0)
    _, byReason = sim.s.ledger:getAreas()
    reported = 0
    for _, a in pairs(byReason) do
        reported = reported + a
    end
    -- forward only, the stones within about 15 m of the short ends of this 39 m wide field have no sweep with room
    -- to arrive and to turn after it (8 of the 10 here): reported at the plan, no search to them
    lu.assertEquals(countStones(), reported, 'every stone left is reported')
end

--- Lane headings on scattered stones: not the grid's east-west lines (in a test run 27 of 33 logged goal headings were
--- 0 or -180). Every target is a short cluster sweep and the headings driven are not all along the grid.
function TestRockPickerStrategy:testScatterSweepsAreShortAndOfAnyHeading()
    field42({ reverserNode = 'aiReverserNode' })
    sim.x, sim.z, sim.dx, sim.dz = 255 - 17.9, -(186.6 - 161), 1, 0
    loggedEndStones()
    sim.noPathTo = isFieldEndGoal
    local headings, longest, offGrid = {}, 0, 0
    run(300000, function(sim)
        local l = sim.s.currentLane
        if l and not headings[l] then
            headings[l] = true
            longest = math.max(longest, l.length)
            if math.abs(l.h.x) < 0.99 then
                offGrid = offGrid + 1
            end
        end
        return false
    end)
    lu.assertTrue(countStones() <= 2)
    lu.assertTrue(longest <= 2 * C.CLUSTER_RADIUS + 2, 'longest sweep ' .. longest)
    lu.assertTrue(offGrid >= 1, 'every sweep east-west')
end

--- The logged failing goals of a test run have no room behind them to arrive from inside field 42
--- (SWEEP_APPROACH_ROOM_RADII, straight or on a quarter circle): -7.7/-183.4 and -11.7/-193.2 heading -180 by
--- the east edge, -252.0/-176.7 heading 0 by the west edge, -246.7/-190.7 heading -96. A goal in the open field
--- has the room. (Two other logged goals, -13.7/-191.2 and -11.7/-185.3 heading -180, pass the check: arriving
--- on a quarter circle fits there, so the check alone does not explain those failures.)
function TestRockPickerStrategy:testLoggedFieldEndGoalsHaveNoApproachRoom()
    field42()
    sim.x, sim.z, sim.dx, sim.dz = 255 - 17.9, -(186.6 - 161), 1, 0
    addStones(120, 15, 121, 16)
    run(3000, function(sim) return sim.s.lanes ~= nil and #sim.s.lanes > 0 end)
    local s = sim.s
    local function hasRoom(mapX, mapZ, deg)
        local TL = { x = mapX + 255, y = -(mapZ + 161) }
        local h = G.fromAngle(math.rad(deg))
        local W = G.getWorkCentre(s.rig, G.offset(TL, h, s.leadIn, 0), h, h)
        local lane = RockPickerPlanner.createLane({ RockPickerPlanner.createCell(0, 0, 1.97, 1, 1) }, h, W, 1.97)
        lane.start, lane.finish, lane.length = W, G.offset(W, h, 1, 0), 1
        return RockPickerPlanner.hasApproachRoom(lane, s.field, s.rig, s.leadIn, C.RIG_BOX_BUFFER)
    end
    lu.assertFalse(hasRoom(-7.7, -183.4, 180))
    lu.assertFalse(hasRoom(-11.7, -193.2, 180))
    lu.assertFalse(hasRoom(-252.0, -176.7, 0))
    lu.assertFalse(hasRoom(-246.7, -190.7, -96))
    lu.assertTrue(hasRoom(-120, -180, 180), 'the open field')
end

--- Each lane candidate gets its own manoeuvre budget (MANEUVER_CHECKS_PER_CANDIDATE): candidates whose manoeuvres
--- all fail must not use up the checks of the ones after them. With one budget for all, the third candidate of six
--- got none.
function TestRockPickerStrategy:testEveryLaneCandidateGetsManoeuvreChecks()
    newSim(200, 80, { capacity = 4000 })
    for _, x in ipairs({ 40, 60, 80, 100, 120, 140 }) do
        addStones(x, 40, x + 1, 41)
    end
    run(3000, function(sim) return sim.s.lanes ~= nil and #sim.s.lanes >= 6 and sim.s.state == sim.s.states.SELECTING_LANE end)
    local seen = {}
    local orig = AIDriveStrategyRockPicker.findAnalyticApproach
    local seenCluster = {}
    AIDriveStrategyRockPicker.findAnalyticApproach = function(self, start, lane, ...)
        -- the checks left at the first sweep of each candidate
        if not seenCluster[lane.clusterId] then
            seenCluster[lane.clusterId] = true
            table.insert(seen, self.maneuverChecksLeft or -1)
        end
        -- every manoeuvre checked, none clear
        self.maneuverChecksLeft = math.max(0, (self.maneuverChecksLeft or 0) - C.MANEUVER_MAX_CHECKS)
        return nil
    end
    local p, u = sim.s:getPose()
    sim.s:chooseLane(p, u)
    AIDriveStrategyRockPicker.findAnalyticApproach = orig
    lu.assertTrue(#seen >= 4, #seen .. ' approaches tried')
    for i = 1, 4 do
        lu.assertTrue(seen[i] > 0, 'candidate ' .. i .. ' had no checks left')
    end
end

--- A cluster whose first three headings have no path is picked from the fourth (MAX_TRIES_PER_CLUSTER): every
--- reachable stone first. A lane had MAX_TRIES_PER_CELL (2) tries, then was left over.
function TestRockPickerStrategy:testClusterTriesMoreHeadings()
    newSim(120, 80, { capacity = 4000 })
    addStones(60, 30, 61, 31)
    sim.directBlocked = true
    local failedHeadings = {}
    sim.noPathTo = function(goal)
        local key = string.format('%.0f', math.deg(goal.t) % 360)
        if failedHeadings[key] then
            return true
        end
        local n = 0
        for _ in pairs(failedHeadings) do
            n = n + 1
        end
        if n < 3 then
            failedHeadings[key] = true
            return true
        end
        return false
    end
    run(30000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertEquals(sim.numNoPath, 3)
end

--- A cluster whose cells were partly picked meanwhile keeps its sweeps of any heading for the rest
--- (rebuildCluster), not a plain lane in the old heading.
function TestRockPickerStrategy:testPartlyPickedClusterKeepsItsHeadings()
    newSim(120, 80, { capacity = 4000 })
    addStones(60, 30, 61, 31)
    addStones(64, 30, 65, 31)
    addStones(68, 30, 69, 31)
    run(3000, function(sim) return sim.s.lanes ~= nil and #sim.s.lanes > 0 and sim.s.state == sim.s.states.SELECTING_LANE end)
    local lane = sim.s.lanes[1]
    lu.assertEquals(#lane.cells, 3)
    -- the middle stone picked by someone else
    sim.s.ledger.occupied[lane.cells[2].key] = nil
    sim.s:prepareLane(lane)
    local rest = sim.s.lanes[1]
    lu.assertEquals(#sim.s.lanes, 1)
    lu.assertEquals(#rest.cells, 2)
    lu.assertTrue(rest.isCluster, 'a cluster sweep')
    lu.assertTrue(#rest.variants >= 2, 'the sweeps of the rest')
    for _, v in ipairs(rest.variants) do
        lu.assertEquals(#v.cells, 2)
    end
end

--- A cluster sweep blocked by a tree: another heading through the cluster whose sweep is clear is driven (before,
--- the lane was clipped or turned to the other end only).
function TestRockPickerStrategy:testBlockedClusterSweepTakesAnotherHeading()
    newSim(120, 80, { capacity = 4000 })
    addStones(60, 30, 61, 31)
    local first
    run(30000, function(sim)
        first = first or sim.s.currentLane
        return false
    end)
    lu.assertNotNil(first)
    -- again, with a tree on the lead-in of that first sweep
    newSim(120, 80, { capacity = 4000 })
    addStones(60, 30, 61, 31)
    local _, _, TL = RockPickerPlanner.getLanePoses(first, sim.rig, G.getLeadInLength(sim.rig.hitchToAxle))
    table.insert(sim.obstacles, { x = TL.x, y = TL.y, r = 1 })
    local driven
    run(30000, function(sim)
        driven = driven or sim.s.currentLane
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertTrue(G.dot(driven.h, first.h) < 0.99, 'another heading')
end

--- The HUD status of the rock picker: the stone clusters and the area left and the share cleared, from the ledger
--- (sent to the clients with the CpStatus update stream, as the bale count).
function TestRockPickerStrategy:testStatusCountsClustersAndTheShareCleared()
    newSim(160, 80, { capacity = 4000 })
    for _, x in ipairs({ 30, 60, 90, 120 }) do
        addStones(x, 40, x + 1, 41)
    end
    local status = { setBaleData = function(self, a) self.area = a end,
                     setRockPickerData = function(self, a, n, p) self.area, self.n, self.p = a, n, p end }
    local atStart
    run(40000, function(sim)
        if sim.s.lanes and #sim.s.lanes > 0 and not atStart then
            sim.s:updateCpStatus(status)
            atStart = { n = status.n, p = status.p, area = status.area }
        end
        -- two passes done and booked (the ledger knows the cells are empty)
        return atStart ~= nil and sim.s.ledger:getLeftOverArea() == 2
    end)
    lu.assertEquals(atStart.n, 4)
    lu.assertEquals(atStart.p, 0)
    lu.assertEquals(atStart.area, 4)
    g_time = g_time + C.STATUS_CLUSTER_COUNT_MS
    sim.s:updateCpStatus(status)
    lu.assertEquals(status.n, 2)
    lu.assertEquals(status.area, 2)
    lu.assertEquals(status.p, 50)
end

------------------------------------------------------------------------------------------------------------------------
--- Lowering in time (stones are missed when the implement is not dropped early
--- enough). The Degelman lowers by its fold-middle animation: foldMiddleAnimTime 0.3125 of a 3.2 s animation, 1.0 s
--- (rockPicker.xml in FS25_degelmanPack). At 8 km/h that is 2.2 m; the picker was lowered 1 m before the first cell,
--- so it worked from about 1.2 m into the first cell on.
------------------------------------------------------------------------------------------------------------------------
--- The Degelman's spec_foldable as the engine loads it (Foldable.lua:314, :360, :552; durations in ms)
local function degelmanFoldable(speedScale)
    return { foldMiddleAnimTime = 0.3125, maxFoldAnimDuration = 3200, turnOnFoldDirection = -1,
             foldingParts = { { animationName = 'folding', speedScale = speedScale or 1 } } }
end

--- Stones in the first and the last 1 m of short lanes, the picker works 1.0 s after the command at 8 km/h.
function TestRockPickerStrategy:testStonesAtTheLaneStartArePickedWithTheLoweringTime()
    newSim(120, 80, { capacity = 4000, foldable = degelmanFoldable(), noLoweredHops = true })
    sim.loweringLag = 8 / 3.6 * 1.0
    -- four separate short rows, each one lane: the stones lie at both ends
    for _, y in ipairs({ 20, 30, 40, 50 }) do
        addStones(40, y, 46, y + 1)
    end
    run(80000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0, 'stones at the lane ends were left')
    lu.assertTrue(#sim.lowerings >= 4)
    local d = sim.s:getLoweringDistance(sim.s:getPickingSpeed())
    for _, l in ipairs(sim.lowerings) do
        -- one simulated update moves 1 m
        lu.assertTrue(l.s <= -d + 1 + 1e-6, string.format('lowered at %.2f m, the lowering distance is %.2f m', l.s, d))
    end
end

--- The lowering time is read from the picker's fold-middle animation and scaled by its speed; the default without.
function TestRockPickerStrategy:testLoweringTimeIsReadFromThePicker()
    newSim(60, 40, { foldable = degelmanFoldable() })
    startStrategy()
    lu.assertAlmostEquals(sim.s:getPickerLoweringTime(), 1.0, 1e-9)
    sim.picker.spec_foldable = degelmanFoldable(0.5)
    lu.assertAlmostEquals(sim.s:getPickerLoweringTime(), 2.0, 1e-9)
    -- turnOnFoldDirection 1: lowered at fold time 1, from the middle 0.6875 of the animation
    sim.picker.spec_foldable = degelmanFoldable()
    sim.picker.spec_foldable.turnOnFoldDirection = 1
    lu.assertAlmostEquals(sim.s:getPickerLoweringTime(), 2.2, 1e-9)
    sim.picker.spec_foldable = nil
    lu.assertEquals(sim.s:getPickerLoweringTime(), C.DEFAULT_LOWERING_TIME)
    lu.assertEquals(C.DEFAULT_LOWERING_TIME, 1.0)
    -- 8 km/h x (1.0 s + the margin) + LOWER_BEFORE_FIRST_CELL
    sim.s.loweringTime = 1.0
    lu.assertAlmostEquals(sim.s:getLoweringDistance(8), 8 / 3.6 * (1.0 + C.LOWERING_TIME_MARGIN) +
            C.LOWER_BEFORE_FIRST_CELL, 1e-9)
end

--- The lead-in leaves room to lower: never shorter than the lowering distance at the job's picking speed, also for a
--- short hitch (MIN_LEAD_IN 4 m was less than the 4.3 m needed at 8 km/h) and the shortest lead-in share.
function TestRockPickerStrategy:testLeadInLeavesRoomToLower()
    for _, v in ipairs({ 8, 15 }) do
        newSim(120, 80, { foldable = degelmanFoldable() })
        sim.rig.hitchToAxle = 1
        sim.jobSpeeds = { pickingSpeed = v }
        addStones(40, 30, 46, 31)
        run(2000, function() return sim.s.leadIn ~= nil end)
        local d = sim.s:getLoweringDistance(v)
        lu.assertTrue(d > C.MIN_LEAD_IN, 'the case needs a lowering distance above MIN_LEAD_IN')
        lu.assertTrue(sim.s.leadIn >= d - 1e-9, string.format('%d km/h: lead-in %.2f m, lowering %.2f m', v,
                sim.s.leadIn, d))
        lu.assertTrue(G.getLeadInLength(1, d) >= d - 1e-9)
    end
end

--- The shorter lead-ins of LEAD_IN_SHARES (a manoeuvre that lines up the picker) still leave the lowering distance.
function TestRockPickerStrategy:testShortLeadInsLeaveRoomToLower()
    newSim(120, 80, { foldable = degelmanFoldable() })
    addStones(40, 30, 46, 31)
    run(2000, function() return sim.s.leadIn ~= nil end)
    local st = sim.s
    local T0, h, goals = { x = 60, y = 40 }, { x = 1, y = 0 }, {}
    st.createNodeValidator = function() return function() return true end, true end
    st.findDirectCourse = function(_, _, goal) table.insert(goals, goal) end
    st:findAnalyticApproach({}, { id = 1 }, T0, h)
    lu.assertEquals(#goals, #C.LEAD_IN_SHARES)
    local d = st:getLoweringDistance(st:getPickingSpeed())
    lu.assertTrue(d > C.MIN_LEAD_IN and d < st.leadIn, 'the case needs MIN_LEAD_IN < lowering distance < lead-in')
    for _, goal in ipairs(goals) do
        local length = G.dot(G.sub(T0, goal), h)
        lu.assertTrue(length >= d - 1e-9, string.format('lead-in %.2f m, lowering %.2f m', length, d))
    end
end

--- Guard (passes on the base): the picker is raised only after the work-area centre has passed the last cell.
function TestRockPickerStrategy:testPickerIsRaisedAfterTheLastCell()
    newSim(120, 80, { capacity = 4000, foldable = degelmanFoldable(), noLoweredHops = true })
    for _, y in ipairs({ 20, 30, 40 }) do
        addStones(40, y, 46, y + 1)
    end
    run(80000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue(#sim.raises >= 3)
    for _, r in ipairs(sim.raises) do
        lu.assertTrue(r.s >= r.lane.sEnd - r.lane.sStart - 1e-6, string.format('raised at %.2f of %.2f m', r.s,
                r.lane.sEnd - r.lane.sStart))
    end
end

--- The picker is raised LANE_END_PAST_LAST_CELL past the far edge of the last cell: the
--- engine stops picking at once when the raise starts (Foldable:getIsLowered, Foldable.lua 1105-1108), so the raise
--- at the cell edge itself left no room for any error in the work-area position.
function TestRockPickerStrategy:testPickerIsRaisedPastTheLastCell()
    newSim(120, 80, { capacity = 4000, foldable = degelmanFoldable(), noLoweredHops = true })
    for _, y in ipairs({ 20, 30, 40 }) do
        addStones(40, y, 46, y + 1)
    end
    run(80000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertTrue(#sim.raises >= 3)
    -- raise once well clear of the work area: more than the earlier 0.5 m
    local past = C.LANE_END_PAST_LAST_CELL or 0.5
    lu.assertTrue(past > 0.5)
    for _, r in ipairs(sim.raises) do
        local lane = r.lane
        local edge = lane.s[#lane.cells] + RockPickerPlanner.getProjectedHalfExtent(lane.size, lane.h) - lane.sStart
        lu.assertTrue(r.s >= edge + past - 1e-6, string.format('raised %.2f m past the last cell', r.s - edge))
    end
end

--- The job report says where the picker first picked after each lowering command, so a game run
--- measures the lowering time taken from the Degelman xml. With a 2.2 m lag (1.0 s at 8 km/h) the
--- first stone at the first cell edge is picked at the edge or soon after; with no lag the lowering distance
--- before it is still there.
function TestRockPickerStrategy:testFirstFillRiseIsReported()
    newSim(120, 80, { capacity = 4000, foldable = degelmanFoldable(), noLoweredHops = true })
    sim.loweringLag = 8 / 3.6 * 1.0
    for _, y in ipairs({ 20, 30, 40 }) do
        addStones(40, y, 46, y + 1)
    end
    run(80000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    local rises = sim.s.stats.firstFillRises
    lu.assertNotNil(rises, 'no first fill rise recorded')
    lu.assertEquals(#rises, sim.numLowered)
    for _, r in ipairs(rises) do
        -- the sim picks a stone within 0.6 m of the work centre, one update moves 1 m
        lu.assertTrue(r.s >= -1.6 and r.s <= 1.6, string.format('first rise at %.2f m', r.s))
        lu.assertTrue(r.ms > 0)
    end
    local line
    for _, l in ipairs(sim.log) do
        line = line or l:match('first fill rise on %d+ lanes: [^,]+, [^,]+, median %d+ ms after the lowering command')
    end
    lu.assertNotNil(line, 'the job report names the first fill rise')
end

------------------------------------------------------------------------------------------------------------------------
--- The pick cycle (design choice: lower the machine while stationary, then move forward through the work area
--- to pick up rocks and then raise once well clear of the work area. Rinse and repeat.; in a test run 14
--- passes with the work area active 0.4 to 1.8 m after the first stone cell).
------------------------------------------------------------------------------------------------------------------------
--- The work area works 1.5 s after the lowering command: the rig stands at the lead-in point until then, never
--- moves lowered and not working, picks every stone, and logs the time per pass.
function TestRockPickerStrategy:testPickCycleLowersStandingAndWaitsForTheWorkArea()
    newSim(120, 80, { capacity = 4000, foldable = degelmanFoldable(), noLoweredHops = true })
    sim.readyAfterMs = 1500
    for _, y in ipairs({ 20, 30, 40 }) do
        addStones(40, y, 46, y + 1)
    end
    local lowering, movedInLowering = 0, 0
    run(80000, function()
        local s = sim.s
        if s.states.LOWERING_AT_LANE and s.state == s.states.LOWERING_AT_LANE then
            lowering = lowering + 1
        end
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertEquals(sim.movedBeforeReady or 0, 0, 'moved with the picker lowered but not working')
    -- 1.5 s at 50 ms per update: at least 30 updates standing per pass
    lu.assertTrue(lowering >= 30 * sim.s.numPasses, string.format('%d updates standing for %d passes', lowering,
            sim.s.numPasses))
    local list = sim.s.stats.stationaryLowerings
    lu.assertNotNil(list)
    lu.assertEquals(#list, sim.s.numPasses)
    for _, ms in ipairs(list) do
        lu.assertTrue(ms >= 1500 and ms <= 1600, ms .. ' ms')
    end
    local perPass, report = 0, nil
    for _, l in ipairs(sim.log) do
        if l:match('^Lane %d+: picker lowered standing, working after %d+ ms') then
            perPass = perPass + 1
        end
        report = report or l:match('lowered standing on %d+ passes %(median %d+ ms, longest %d+ ms%)')
    end
    lu.assertEquals(perPass, sim.s.numPasses, 'a line per pass')
    lu.assertNotNil(report, 'the job report')
end

--- The rig stops to lower at the lead-in point, not before it: the pure pursuit's current waypoint is the one at the
--- end of the goal point's segment, a look-ahead distance in front of the tractor (PurePursuitController.lua:494-523;
--- sim.lookahead 4 m here), so being on the lane part of the course alone is not enough. Every lowering
--- starts with the tractor no more than LOWER_STOP_TOLERANCE short of the lead-in start along the lane.
function TestRockPickerStrategy:testLoweringStartsAtTheLeadInPoint()
    newSim(120, 80, { capacity = 4000, foldable = degelmanFoldable(), noLoweredHops = true })
    sim.lookahead = 4
    for _, y in ipairs({ 20, 30, 40, 50 }) do
        addStones(40, y, 46, y + 1)
    end
    local worst, n = math.huge, 0
    local start = AIDriveStrategyRockPicker.startStationaryLowering
    AIDriveStrategyRockPicker.startStationaryLowering = function(self, lane, s)
        if self.leadInStart then
            n = n + 1
            worst = math.min(worst, G.dot(G.sub(self:getPose(), self.leadInStart), lane.h))
        end
        return start(self, lane, s)
    end
    run(120000)
    AIDriveStrategyRockPicker.startStationaryLowering = start
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue(n >= 4, n .. ' lowerings')
    lu.assertTrue(worst >= -C.LOWER_STOP_TOLERANCE - 1e-6,
            string.format('lowered %.2f m before the lead-in start', -worst))
end

--- A work area that never reports working: raised and lowered once more after STATIONARY_LOWER_TIMEOUT_MS, then the
--- lane is left as a failed pass; never moved lowered; the job still ends (bounded).
function TestRockPickerStrategy:testPickerThatNeverWorksIsRetriedOnceThenLeft()
    newSim(120, 80, { capacity = 4000, foldable = degelmanFoldable(), noLoweredHops = true })
    sim.neverReady = true
    addStones(40, 30, 46, 31)
    run(80000)
    lu.assertNotNil(sim.message, 'the job ended')
    lu.assertEquals(sim.movedBeforeReady or 0, 0)
    lu.assertTrue((sim.s.stats.loweringRetries or 0) >= 1, 'lowered once more')
    lu.assertTrue((sim.s.stats.loweringFailures or 0) >= 1, 'then left')
    lu.assertEquals(countStones(), 6, 'nothing picked')
    local timeouts = 0
    for _, l in ipairs(sim.log) do
        if l:match('does not report working after two tries') then
            timeouts = timeouts + 1
        end
    end
    lu.assertTrue(timeouts >= 1)
end

--- A pass runs on until the work centre is LANE_END_PAST_LAST_CELL past the last cell; the raise after it is
--- crawled through (RAISE_CRAWL_SPEED) until the picker is up, so a lowered picker is never swung into a turn.
function TestRockPickerStrategy:testRaiseIsCrawledUntilThePickerIsUp()
    newSim(120, 80, { capacity = 4000, foldable = degelmanFoldable(), noLoweredHops = true })
    sim.raiseMs = 1000
    for _, y in ipairs({ 20, 40 }) do
        addStones(40, y, 46, y + 1)
    end
    run(80000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue((sim.movedWhileRising or 0) > 0, 'the case: the rig moves while the picker rises')
    lu.assertTrue(sim.topSpeedWhileRising <= (C.RAISE_CRAWL_SPEED or 0) + 1e-9,
            string.format('%.1f km/h while rising', sim.topSpeedWhileRising))
end

--- Per target record for test runs (to detect misses): one entry and one log line per
--- pass, a first-pass hit rate, rework counts.
function TestRockPickerStrategy:testEveryPassIsRecordedWithItsHits()
    newSim(120, 80, { capacity = 4000, noLoweredHops = true })
    for _, y in ipairs({ 20, 30, 40 }) do
        addStones(40, y, 46, y + 1)
    end
    run(80000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    local log = sim.s.targetLog
    lu.assertNotNil(log)
    lu.assertEquals(#log, sim.s.numPasses)
    for _, e in ipairs(log) do
        lu.assertTrue(e.firstTry)
        lu.assertEquals(e.left, 0)
        lu.assertEquals(e.covered, e.cells)
        lu.assertAlmostEquals(e.collected, e.predicted, 1e-6)
        lu.assertTrue(e.actualS > 0 and e.projectedS > 0)
    end
    local rate, n = sim.s:getFirstPassHitRate()
    lu.assertEquals(rate, 1)
    lu.assertEquals(n, #log)
    local lines = 0
    for _, l in ipairs(sim.log) do
        if l:match('^Target %d+ %(lane %d+%): %d+ of %d+ cells covered, %d+ still hold stones, first try, litres predicted') then
            lines = lines + 1
        end
    end
    lu.assertEquals(lines, #log)
    lu.assertNotNil(sim.s.stats.rework)
end

------------------------------------------------------------------------------------------------------------------------
--- Edge cases
------------------------------------------------------------------------------------------------------------------------
--- One stone on the field: one pass, picked, the job ends.
function TestRockPickerStrategy:testOneStone()
    newSim(60, 60, { capacity = 4000 })
    addStones(30, 30, 31, 31)
    run(60000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
end

--- Stones only along the field edge, 0.5 to 1.5 m inside it: the job ends, every stone is picked or reported left
--- over with a reason; the rig is never more than OUTSIDE_FIELD_MARGIN outside the field.
function TestRockPickerStrategy:testStonesOnlyAtTheFieldEdge()
    newSim(100, 70, { capacity = 4000 })
    addStones(1, 30, 2, 33)
    addStones(45, 1, 48, 2)
    addStones(98, 40, 99, 43)
    addStones(60, 68, 63, 69)
    local worst = 0
    run(150000, function()
        local d = math.max(-sim.x, sim.x - 100, sim.z, -70 - sim.z, 0)
        worst = math.max(worst, d)
        return false
    end)
    lu.assertNotNil(sim.message, 'the job ends')
    lu.assertEquals(sim.message.name, 'SUCCESS')
    local _, byReason = sim.s.ledger:getAreas()
    local excused = 0
    for _, a in pairs(byReason) do
        excused = excused + a
    end
    lu.assertTrue(countStones() == 0 or excused > 0, string.format('%d stones left, %.1f m2 reported', countStones(), excused))
    lu.assertTrue(worst <= C.OUTSIDE_FIELD_MARGIN + 0.5, string.format('the tractor %.1f m outside the field', worst))
end

--- A field too small for the rig to turn in: the job ends with a message, no stall (bounded).
function TestRockPickerStrategy:testTinyField()
    newSim(18, 14, { capacity = 4000 })
    addStones(8, 7, 9, 8)
    run(60000)
    lu.assertNotNil(sim.message, 'the job ends by itself')
end

--- A field with an island (a tree group): the stones around it are picked, those on it stay, no lane is worked
--- over it (the scanner skips island cells, the lanes are clipped at it) and the path node check rejects a rig on it.
--- The sim's search returns a straight line and checks only its goal (the real HybridA* checks every node), so the
--- drive to a lane may cross the island here; the row checks the node check itself instead.
function TestRockPickerStrategy:testFieldWithAnIsland()
    local island = { { x = 50, y = 0, z = -28 }, { x = 62, y = 0, z = -28 }, { x = 62, y = 0, z = -42 }, { x = 50, y = 0, z = -42 } }
    newSim(120, 80, { capacity = 4000, islands = { island } })
    addStones(30, 33, 33, 36)
    addStones(54, 33, 57, 36)
    addStones(75, 33, 78, 36)
    local workedOnIsland, checked = 0, false
    run(150000, function()
        local st = sim.s.state and sim.s.state.name
        if st == 'PICKING' and sim.x > 50 and sim.x < 62 and sim.z < -28 and sim.z > -42 then
            workedOnIsland = workedOnIsland + 1
        end
        if not checked and sim.s.rig and sim.s.field then
            checked = true
            local validator = sim.s:createNodeValidator({ x = 90, y = 60 }, { x = 1, y = 0 }, { kind = 'lane' })
            lu.assertFalse(validator({ x = 56, y = 35, t = 0, tTrailer = 0, d = 50 }), 'a rig on the island is valid')
            lu.assertTrue(validator({ x = 90, y = 60, t = 0, tTrailer = 0, d = 50 }), 'a rig in the open field is not')
        end
        return false
    end)
    lu.assertTrue(checked, 'the node check was asked')
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(workedOnIsland, 0, 'ticks picking with the tractor on the island')
    local left = 0
    for _, st in pairs(sim.stones) do
        lu.assertTrue(st.x > 50 and st.x < 62, string.format('stone left at %.1f/%.1f off the island', st.x, st.y))
        left = left + 1
    end
    lu.assertEquals(left, 9, 'the island stones stay')
end

--- The hopper is full when the job starts: it dumps first, then picks everything.
function TestRockPickerStrategy:testFullHopperAtStart()
    newSim(120, 80, { capacity = 400 })
    addStones(40, 30, 46, 31)
    sim.fill = 400
    local firstDumpTick, firstPickTick, tick = nil, nil, 0
    run(150000, function()
        tick = tick + 1
        if not firstDumpTick and #sim.heaps > 0 then firstDumpTick = tick end
        if not firstPickTick and countStones() < 6 then firstPickTick = tick end
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertNotNil(firstDumpTick, 'a dump')
    lu.assertTrue(firstPickTick == nil or firstDumpTick < firstPickTick, 'the dump came before the first pick')
end

--- A second picker joins in the middle of the job and works next to the lanes for a while: the job waits or works
--- around it and still picks everything.
function TestRockPickerStrategy:testSecondPickerJoinsMidJob()
    newSim(120, 80, { capacity = 4000 })
    for _, y in ipairs({ 20, 30, 40, 50 }) do
        addStones(40, y, 60, y + 1)
    end
    local other = { name = 'picker 2', rootNode = { x = 110, y = 0, z = -75 } }
    other.getIsAIActive = function() return sim.otherActive end
    other.getRootVehicle = function(v) return v end
    sim.otherActive = false
    table.insert(g_currentMission.vehicleSystem.vehicles, other)
    local obstacle = { x = 50, y = 40.5, r = 2, vehicle = other }
    run(200000, function()
        local t = g_time - sim.startTime
        if t > 15000 and t < 45000 and not sim.otherActive then
            sim.otherActive = true
            other.rootNode = { x = 50, y = 0, z = -40.5 }
            table.insert(sim.obstacles, obstacle)
        elseif t >= 45000 and sim.otherActive then
            sim.otherActive = false
            for i, o in ipairs(sim.obstacles) do
                if o == obstacle then table.remove(sim.obstacles, i) break end
            end
            other.rootNode = { x = 110, y = 0, z = -75 }
        end
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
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

--- A contract field with the land around it not the farm's either: the engine refuses the ground dump
--- (Dischargeable.lua:910-935, canFarmAccessLand false off own land). When full the job stops with the rock picker
--- full message, does not dump and destroys nothing; the stones up to then are picked.
function TestRockPickerStrategy:testContractFieldStopsWhenFull()
    newSim(120, 80, { capacity = 200, accessLand = function() return false end })
    addStones(30, 30, 45, 40)
    local before = countStones()
    local dumps = 0
    local startDischarge = AIDriveStrategyRockPicker.startDischarge
    AIDriveStrategyRockPicker.startDischarge = function(self)
        dumps = dumps + 1
        return startDischarge(self)
    end
    run(60000)
    AIDriveStrategyRockPicker.startDischarge = startDischarge
    lu.assertTrue(sim.stopped)
    lu.assertEquals(sim.message.name, AIMessageErrorRockPickerFull.name)
    lu.assertEquals(dumps, 0)
    lu.assertEquals(sim.destroyedLitres, 0)
    lu.assertTrue(countStones() < before, 'stones were picked before it was full')
    lu.assertTrue(sim.fill >= 200 * 0.9, 'it stopped full')
end

--- The picker is still folded when the job starts and the AI start events unfold it 8 s later: no pass counts while
--- it is folded (the work area check says "fold position"), every stone is picked, the job ends.
function TestRockPickerStrategy:testFoldedAtStart()
    newSim(120, 80, { capacity = 4000 })
    sim.foldedUntilMs = 8000
    addStones(30, 20, 36, 21)
    addStones(30, 30, 36, 31)
    local before = countStones()
    local pickedWhileFolded = false
    run(120000, function()
        if g_time - sim.startTime < 8000 and countStones() < before then
            pickedWhileFolded = true
        end
        return false
    end)
    lu.assertFalse(pickedWhileFolded, 'a stone picked while folded')
    lu.assertEquals(sim.s.stats.loweringFailures or 0, 0, 'a lane left for good while folded')
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
end

--- A picker that can not discharge to the ground at all: no dump sites; it picks until full, then stops with the
--- rock picker full message, nothing destroyed.
function TestRockPickerStrategy:testPickerWithNoGroundDischarge()
    newSim(120, 80, { capacity = 200 })
    sim.noGroundDischarge = true
    addStones(30, 30, 45, 40)
    run(60000)
    lu.assertTrue(sim.stopped)
    lu.assertEquals(sim.message.name, AIMessageErrorRockPickerFull.name)
    lu.assertEquals(sim.destroyedLitres, 0)
    lu.assertNil(sim.s.dumpSites)
end

--- The ledger is true after every pass: the pick cycle lowers at the lead-in point, so the lead-in picks too
--- (in a test run the work area was active 3.5 to 10.8 m before the first cell); a cell it cleared must not stay as a
--- target. After each pass every cell the ledger keeps as occupied still holds stones.
function TestRockPickerStrategy:testLedgerHoldsNoClearedCellAfterAPass()
    newSim(140, 100, { capacity = 4000, noLoweredHops = true })
    sim.verbose = os.getenv('RP_V') ~= nil
    -- short rows 5 m apart on one line (closer than the 9.8 m lead-in): the lead-in to one runs over the other
    for _, x in ipairs({ 30, 37, 44, 51, 58, 65 }) do
        addStones(x, 40, x + 2, 41)
    end
    for _, y in ipairs({ 15, 22, 29 }) do
        addStones(90, y, 91, y + 2)
    end
    local wrong, passes = {}, 0
    local function hook(s)
    local finish = s.finishLaneBookKeeping
    s.finishLaneBookKeeping = function(self, lane, numCovered)
        finish(self, lane, numCovered)
        passes = passes + 1
        local cells = {}
        for _, c in pairs(self.ledger.occupied) do
            table.insert(cells, c)
        end
        local _, occupied = self.scanner:rescanCells(cells)
        for _, c in ipairs(cells) do
            if not occupied[c.key] then
                table.insert(wrong, string.format('pass %d: cell %s', passes, c.key))
            end
        end
    end
    end
    local hooked = false
    run(120000, function()
        if not hooked and sim.s then
            hooked = true
            hook(sim.s)
        end
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue(passes > 3)
    lu.assertEquals(#wrong, 0, table.concat(wrong, ', '))
end

--- A pass that leaves stones in a covered cell (the sim keeps one stone the work area passes) is no hit.
function TestRockPickerStrategy:testAPassThatLeavesStonesIsNoHit()
    newSim(120, 80, { capacity = 4000, noLoweredHops = true })
    addStones(40, 30, 46, 31)
    sim.stones['42:30'].stuck = true
    run(80000)
    local rate, n = sim.s:getFirstPassHitRate()
    lu.assertNotNil(rate)
    lu.assertTrue(rate < 1, string.format('hit rate %.2f of %d', rate, n))
end

--- The stone that stays after a pass comes back in a new lane: that pass is a second try ("again", rework
--- secondTries), not a first try, so the first-pass hit rate counts the miss once.
function TestRockPickerStrategy:testTheRepassOfAMissedCellIsNoFirstTry()
    newSim(120, 80, { capacity = 4000, noLoweredHops = true })
    addStones(40, 30, 46, 31)
    sim.stones['42:30'].stuck = true
    run(80000)
    local first, again = 0, 0
    for _, e in ipairs(sim.s.targetLog) do
        if e.firstTry then first = first + 1 else again = again + 1 end
    end
    lu.assertTrue(#sim.s.targetLog >= 2, #sim.s.targetLog .. ' targets')
    lu.assertEquals(first, 1, 'one first try')
    lu.assertEquals(again, #sim.s.targetLog - 1)
    lu.assertEquals(sim.s.stats.rework.secondTries, again)
    local rate, n = sim.s:getFirstPassHitRate()
    lu.assertEquals(n, 1)
    lu.assertEquals(rate, 0)
end

------------------------------------------------------------------------------------------------------------------------
--- Rocks to pick: all, or large only (the smaller rocks get pushed down with rollers, the large ones
--- do not). Small is the stone value 2 (minValue), the only one a roller lowers
--- (FSDensityMapUtil.lua:292-313); large are 3 and 4.
------------------------------------------------------------------------------------------------------------------------
--- Two rows of small stones and two of medium and big ones, 10 m apart: large only picks every large stone and
--- leaves the small rows; all picks everything.
local function rockSizeField(rockSize)
    newSim(120, 80, { capacity = 4000 })
    sim.jobSpeeds = { rockSize = rockSize }
    addStones(40, 20, 46, 21, 2)
    addStones(40, 30, 46, 31, 3)
    addStones(40, 40, 46, 41, 2)
    addStones(40, 50, 46, 51, 4)
    run(80000)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    local small, large = 0, 0
    for _, st in pairs(sim.stones) do
        if st.value == 2 then
            small = small + 1
        else
            large = large + 1
        end
    end
    return small, large
end

function TestRockPickerStrategy:testLargeRocksOnlyLeavesTheSmallOnes()
    local small, large = rockSizeField(C.ROCK_SIZE_LARGE or 2)
    lu.assertEquals(large, 0, 'every large stone picked')
    lu.assertEquals(small, 12, 'the small stones are left to the roller')
    lu.assertTrue(sim.s.largeOnly)
    -- the HUD and the report say large rocks
    local status = { setBaleData = function() end,
                     setRockPickerData = function(self, area, n, p, largeOnly) self.largeOnly = largeOnly end }
    sim.s:updateCpStatus(status)
    lu.assertTrue(status.largeOnly)
    local report
    for _, l in ipairs(sim.log) do
        report = report or l:match('^Large rocks left: %d+ m2')
    end
    lu.assertNotNil(report, 'the finish report says large rocks')
end

function TestRockPickerStrategy:testAllRocksPicksBothSizes()
    local small, large = rockSizeField(C.ROCK_SIZE_ALL or 1)
    lu.assertEquals(small + large, 0)
    lu.assertFalse(sim.s.largeOnly)
    -- no parameter: all rocks
    local s2 = rockSizeField(nil)
    lu.assertEquals(s2, 0)
end

------------------------------------------------------------------------------------------------------------------------
--- The picker stays lowered on short forward approaches between nearby stones (in a test run the job
--- made 73 passes of about 4 s each, every one with a raise and a lowering; the engine picks while
--- lowered and moving forward, WorkArea:getIsWorkAreaActive).
------------------------------------------------------------------------------------------------------------------------
--- Two stone rows on one line with a 14 m gap (more than the 9.8 m lead-in, so the next lead-in point lies ahead): two passes, one lowering, every stone picked, never lowered in
--- reverse, the lowered work centre always inside the field. Since the pick cycle only on the same line:
--- a target is entered lowered only straight on with the work area already working.
function TestRockPickerStrategy:testPickerStaysLoweredBetweenNearbyStones()
    newSim(120, 80, { capacity = 4000, foldable = degelmanFoldable() })
    sim.verbose = os.getenv('RP_V') ~= nil
    addStones(40, 30, 43, 31)
    addStones(57, 30, 60, 31)
    local outside = 0
    run(80000, function()
        local s = sim.s
        if sim.lowered and s.currentLane then
            local c = G.getWorkCentre(s.rig, { x = sim.x, y = -sim.z }, { x = sim.dx, y = -sim.dz })
            if not G.isPointInPolygon(s.field.boundary, c) then
                outside = outside + 1
            end
        end
        return false
    end)
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertEquals(sim.s.numPasses, 2)
    lu.assertEquals(sim.numLowered, 1, 'lowered once for both passes')
    lu.assertEquals(sim.movedLoweredInReverse or 0, 0)
    lu.assertEquals(outside, 0)
end

--- The lowered approach holds only while the next lane is selected or driven to, and for at most
--- KEEP_LOWERED_MAX_MS: else the picker is raised.
function TestRockPickerStrategy:testLoweredApproachIsRaisedWhenTheNextPassDoesNotStart()
    newSim(120, 80, { capacity = 4000, foldable = degelmanFoldable() })
    addStones(40, 30, 43, 31)
    addStones(57, 30, 60, 31)
    run(80000, function() return sim.s.loweredHop ~= nil end)
    local s = sim.s
    lu.assertNotNil(s.loweredHop, 'a lowered approach was started')
    lu.assertTrue(sim.lowered)
    -- the next pass does not start in time (whatever holds the rig)
    g_time = g_time + C.KEEP_LOWERED_MAX_MS + 1
    s:updateLoweredHop()
    lu.assertFalse(sim.lowered, 'raised after KEEP_LOWERED_MAX_MS')
    lu.assertNil(s.loweredHop)
    -- a dump trip instead of the next lane
    newSim(120, 80, { capacity = 4000, foldable = degelmanFoldable() })
    addStones(40, 30, 43, 31)
    addStones(57, 30, 60, 31)
    run(80000, function() return sim.s.loweredHop ~= nil end)
    sim.s.state = sim.s.states.DRIVING_TO_DUMP
    sim.s:updateLoweredHop()
    lu.assertFalse(sim.lowered, 'raised when the rig drives to dump')
end

--- No lowered approach that reverses, is longer than KEEP_LOWERED_MAX_HOP, or takes the work strip out of the field.
function TestRockPickerStrategy:testNoLoweredApproachThatReversesOrLeavesTheField()
    newSim(120, 80, { capacity = 4000, foldable = degelmanFoldable() })
    addStones(40, 30, 43, 31)
    addStones(57, 30, 60, 31)
    run(80000, function() return sim.s.isLowered and sim.s.currentLane ~= nil and sim.s.prepared ~= nil end)
    local s = sim.s
    local prepared = s.prepared
    lu.assertNotNil(prepared)
    lu.assertTrue(s:canKeepLoweredTo(prepared), 'the case: this approach may be driven lowered')
    local _, TE = RockPickerPlanner.getLanePoses(s.currentLane, s.rig, s.leadIn)
    local function course(points)
        local c = Course({})
        for _, p in ipairs(points) do
            table.insert(c.points, { x = p[1], z = -p[2], rev = p[3] })
        end
        return c
    end
    local h = s.currentLane.h
    local function ahead(d, side)
        local q = G.offset(TE, h, d, side or 0)
        return { q.x, q.y }
    end
    local rev = ahead(-3)
    rev[3] = true
    lu.assertFalse(s:canKeepLoweredTo({ lane = prepared.lane, course = course({ ahead(0), rev }) }), 'reverses')
    lu.assertFalse(s:canKeepLoweredTo({ lane = prepared.lane, course = course({ ahead(0), ahead(C.KEEP_LOWERED_MAX_HOP + 1) }) }),
            'too long')
    -- straight on 8 m: the work strip (2.6 m to the right of the tractor, rig()) in a field that holds it, then in
    -- one that holds the tractor path only
    local straight = { lane = prepared.lane, course = course({ ahead(0), ahead(4), ahead(8) }) }
    local function strip(right)
        return { boundary = G.preparePolygon(G.makeBox(TE, h, -12, 20, -right, 3)) }
    end
    s.field = strip(6)
    lu.assertTrue(s:canKeepLoweredTo(straight), 'the work strip stays in the field')
    s.field = strip(1.5)
    lu.assertFalse(s:canKeepLoweredTo(straight), 'the work strip leaves the field')
end

------------------------------------------------------------------------------------------------------------------------
--- Regression tests
------------------------------------------------------------------------------------------------------------------------
--- Stops the run at the first dump choice, after calling check(s).
local function atFirstDump(check)
    local done = false
    run(80000, function(sim)
        local s = sim.s
        if not done and s.dumpSites and s.state == s.states.SELECTING_DUMP then
            done = true
            check(s, sim)
        end
        return false
    end)
    lu.assertTrue(done, 'no dump')
end

--- A rig that stands in every sweep for ever: the wait is bounded, the job ends.
function TestRockPickerStrategy:testAStandingRigInEverySweepEndsTheJob()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    local isSweepClear = AIDriveStrategyRockPicker.isSweepClear
    local blocked = false
    AIDriveStrategyRockPicker.isSweepClear = function(self, ...)
        if blocked and self.state == self.states.SELECTING_DUMP then
            self.lastSweepHit = { text = 'other picker', x = 0, z = 0, byRig = true }
            return false
        end
        return isSweepClear(self, ...)
    end
    atFirstDump(function() blocked = true end)
    AIDriveStrategyRockPicker.isSweepClear = isSweepClear
    lu.assertTrue(sim.stopped)
end

--- No path to the dump point from a pose with no room to turn: back out and go for the same point again.
function TestRockPickerStrategy:testNoPathToADumpWhenBoxedInBacksOut()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    local failed, state, after, same = 0, nil, nil, nil
    atFirstDump(function(s)
        local markLineFailed = s.dumpSites.markLineFailed
        s.dumpSites.markLineFailed = function(...)
            failed = failed + 1
            return markLineFailed(...)
        end
        local isBoxedIn, findBackOutLength = s.isBoxedIn, s.findBackOutLength
        s.isBoxedIn = function() return true end
        s.findBackOutLength = function() return 5 end
        local candidate = s.dumpSites:getNextCandidate(s:getPose(), s:getHeapProbe())
        s:onPathfindingFailedFor({ kind = 'dump', candidate = candidate }, false)
        state = s.state.name
        s.isBoxedIn, s.findBackOutLength = isBoxedIn, findBackOutLength
        s:onWaypointPassed(s.course:getNumberOfWaypoints(), { isLastWaypointIx = function() return true end })
        after, same = s.state.name, s.nextDumpCandidate == candidate
    end)
    lu.assertEquals(failed, 0)
    lu.assertEquals(state, 'REVERSING_OUT')
    lu.assertEquals(after, 'SELECTING_DUMP')
    lu.assertTrue(same)
end

--- A client of a multiplayer game is told what was left: the server sends the figures, the client of the farm
--- shows them.
function TestRockPickerStrategy:testTheFinishReportReachesTheClients()
    newSim(120, 80, { capacity = 4000 })
    addStones(40, 30, 70, 32)
    local sent = {}
    g_server = { broadcastEvent = function(_, event) table.insert(sent, event) end }
    run(60000)
    g_server = nil
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(#sent, 1)
    local stream, readIx = {}, 0
    local function write(_, v) table.insert(stream, v) end
    local function read() readIx = readIx + 1 return stream[readIx] end
    streamWriteInt32, streamWriteUInt8, streamWriteFloat32, streamWriteBool = write, write, write, write
    streamReadInt32, streamReadUInt8, streamReadFloat32, streamReadBool = read, read, read, read
    local vehicle = sent[1].vehicle
    NetworkUtil = { getObjectId = function() return 1 end, getObject = function() return vehicle end }
    sent[1]:writeStream(1)
    vehicle.getOwnerFarmId = function() return 1 end
    local shown = sim.notifications
    local n = #shown
    g_currentMission.getFarmId = function() return 2 end
    local connection = { getIsServer = function() return true end }
    RockPickerReportEvent.emptyNew():readStream(1, connection)
    lu.assertEquals(#shown, n, 'another farm is not told')
    readIx = 0
    g_currentMission.getFarmId = function() return 1 end
    RockPickerReportEvent.emptyNew():readStream(1, connection)
    lu.assertEquals(#shown, n + 1)
    lu.assertEquals(shown[n + 1], shown[n])
    -- a hosting player of another farm is not told either
    g_currentMission.getFarmId = function() return 2 end
    sim.s.reported = false
    sim.s:reportAreas()
    lu.assertEquals(#shown, n + 1, "the host saw another farm's report")
    NetworkUtil = nil
end

--- A rebuilt rest keeps the failed passes on every heading; a blocked back-out still dumps; a passed dump search
--- ends the line's wait.
function TestRockPickerStrategy:testMoreFixes()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    local counts, state, same = {}, nil, nil
    atFirstDump(function(s)
        local cells = { RockPickerPlanner.createCell(30, 20, 2, 4, 10) }
        local sweep = s:rebuildCluster({ clusterId = 1, patchId = 'c', failedPasses = 1 }, cells)
        for _, v in ipairs(sweep.variants) do
            table.insert(counts, v.failedPasses or 0)
        end
        local candidate = s.dumpSites:getNextCandidate(s:getPose(), s:getHeapProbe())
        s.state, s.dumpAfterReverse, s.blockCooldownMs = s.states.REVERSING_OUT, candidate, 0
        s:onBlocked('a vehicle')
        state, same = s.state.name, s.nextDumpCandidate == candidate and s.dumpAfterReverse == nil
    end)
    lu.assertTrue(#counts > 1)
    for _, n in ipairs(counts) do
        lu.assertEquals(n, 1)
    end
    lu.assertEquals(state, 'SELECTING_DUMP')
    lu.assertTrue(same)
end

--- A heap lies where the first dump point is, one the look along the dump line did not see (it was not there then):
--- the sweep of the dump point finds it and the job dumps elsewhere.
function TestRockPickerStrategy:testNoDumpOnAnExistingHeap()
    newSim(120, 80, { capacity = 200 })
    addStones(30, 30, 50, 36)
    local heap
    atFirstDump(function(s)
        local D = s.dumpSites:getNextCandidate(s:getPose(), s:getHeapProbe()).D
        heap = { x = D.x, z = -D.y, litres = 1000 }
        table.insert(sim.heaps, heap)
    end)
    lu.assertTrue(#sim.heaps >= 2, 'dumps')
    lu.assertEquals(heap.litres, 1000, 'dumped onto the heap')
    for _, h in ipairs(sim.heaps) do
        if h ~= heap then
            local d = math.sqrt((h.x - heap.x) ^ 2 + (h.z - heap.z) ^ 2)
            lu.assertTrue(d >= sim.s.heapRadius, string.format('a dump %.1f m from the heap', d))
        end
    end
end

--- The geometry checks of dump points in the busiest update of a job, and what the job did.
local function runCountingDumpChecks(w, h, options, setUp)
    newSim(w, h, options)
    addStones(30, 30, 50, 36)
    if setUp then
        setUp()
    end
    local inUpdate, most, total = 0, 0, 0
    local isValid = RockPickerDumpSites.isDumpPointGeometryValid
    RockPickerDumpSites.isDumpPointGeometryValid = function(...)
        inUpdate, total = inUpdate + 1, total + 1
        return isValid(...)
    end
    run(80000, function()
        most, inUpdate = math.max(most, inUpdate), 0
        return false
    end)
    RockPickerDumpSites.isDumpPointGeometryValid = isValid
    return math.max(most, inUpdate), total
end

--- No room next to the field: every point of the outer lines is rejected. That work is spread over updates, at job
--- start too, and the job waits for it: it dumps inside the field and does not stop.
function TestRockPickerStrategy:testTheDumpSearchWorkPerUpdateIsCapped()
    local most, total = runCountingDumpChecks(200, 150, { capacity = 200 })
    lu.assertTrue(total > 100, 'the case needs a long search, ' .. total)
    lu.assertTrue(most <= (C.DUMP_SEARCH_POINTS_PER_UPDATE or 5), most .. ' points checked in one update')
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertEquals(countStones(), 0)
    lu.assertTrue(#sim.heaps >= 2, 'dumps')
end

--- The same after candidates the land check refuses: each restart of the search is capped too.
function TestRockPickerStrategy:testTheDumpSearchAfterARefusedCandidateIsCapped()
    local refused = 0
    local isLandAccessible = AIDriveStrategyRockPicker.isLandAccessible
    local most = runCountingDumpChecks(200, 150, { capacity = 200 }, function()
        AIDriveStrategyRockPicker.isLandAccessible = function(self, candidate)
            if refused < 6 then
                refused = refused + 1
                return false
            end
            return isLandAccessible(self, candidate)
        end
    end)
    AIDriveStrategyRockPicker.isLandAccessible = isLandAccessible
    lu.assertEquals(refused, 6)
    lu.assertTrue(most <= (C.DUMP_SEARCH_POINTS_PER_UPDATE or 5), most .. ' points checked in one update')
    lu.assertEquals(sim.message.name, 'SUCCESS')
    lu.assertTrue(#sim.heaps >= 2, 'dumps')
end

--- Runs a job until cond(strategy) holds and returns the strategy there.
local function runTo(cond)
    local found = false
    run(80000, function()
        found = cond(sim.s) and true or false
        return found
    end)
    lu.assertTrue(found, 'the state was not reached')
    return sim.s
end

local function driving(name)
    newSim(120, 80, { capacity = 4000, reverserNode = 'aiReverserNode' })
    addStones(60, 40, 70, 41)
    return runTo(function(s) return s.state == s.states[name or 'DRIVING_TO_LANE'] end)
end

--- The strategy's next updates drive backwards, the picker up only when isUp() says so.
local function reversing(s, isUp)
    s.ppc.isReversing = function() return true end
    s.getReverseDriveData = function() return 0, 0, 10 end
    s.pickerController.isRaised = isUp
    s.isLowered, sim.lowered = false, false
end

local function notUp()
    return false
end

local function update(s, ms)
    g_time = g_time + (ms or 50)
    local _, _, _, speed = s:getDriveData(50)
    return speed
end

--- Two dropped reverse moves before: on the optional drive to the finish a third one does not count, the work is done.
function TestRockPickerStrategy:testAThirdDroppedMoveOnTheFinishDriveIsNoError()
    local s = driving()
    s.ledger.occupied = {}
    s.numRaiseFailuresInRow = C.MAX_RAISE_FAILURES_IN_ROW - 1
    s.state = s.states.DRIVING_TO_FINISH
    s:giveUpReverseMove()
    lu.assertEquals(sim.message.name, 'SUCCESS')
end

-- the drive to the finish position is optional: dropping it says nothing about the stones still there
function TestRockPickerStrategy:testADroppedFinishDriveWithStonesLeftIsNoError()
    local s = driving()
    lu.assertTrue(s.ledger:getAreas() > 0)
    s.state = s.states.DRIVING_TO_FINISH
    s:giveUpReverseMove()
    lu.assertEquals(sim.message.name, 'SUCCESS')
end

function TestRockPickerStrategy:testStonesLeftAfterADroppedMoveAreNoSuccess()
    local s = driving()
    s:giveUpReverseMove()
    s:finish()
    lu.assertEquals(sim.message.name, 'CP_ERROR_ROCK_PICKER_NOT_RAISED')
    -- the picker seen up again: whatever is left, it is not the raise
    s = driving()
    s:giveUpReverseMove()
    s.pickerController.isRaised = function() return true end
    update(s)
    s:finish()
    lu.assertEquals(sim.message.name, 'SUCCESS')
end

function TestRockPickerStrategy:testTheRaiseFailureCountIsInARow()
    local s = driving()
    s.numRaiseFailuresInRow, s.forwardOnly = 2, true
    s.pickerController.isRaised = function() return true end
    update(s)
    lu.assertEquals(s.numRaiseFailuresInRow, 0)
    lu.assertFalse(s.forwardOnly)
end

function TestRockPickerStrategy:testADroppedMoveSkipsTheLaneAndForbidsReversing()
    local s = driving()
    local lane = s.currentLane
    s:giveUpReverseMove()
    lu.assertTrue(s.forwardOnly)
    lu.assertTrue(s.skipLanes[lane.id])
    lu.assertNil(s.currentLane)
    lu.assertEquals(s.state, s.states.SELECTING_LANE)
end

function TestRockPickerStrategy:testADroppedMoveKeepsThePendingDump()
    local s = driving()
    local candidate = {}
    s.state, s.dumpAfterReverse = s.states.REVERSING_OUT, candidate
    s:giveUpReverseMove()
    lu.assertEquals(s.state, s.states.SELECTING_DUMP)
    lu.assertEquals(s.nextDumpCandidate, candidate)
end

--- A block and the second raise timeout in the same update while backing out for a dump: the dump stays due.
function TestRockPickerStrategy:testABlockOnTheGiveUpUpdateKeepsThePendingDump()
    local s = driving()
    local candidate = {}
    reversing(s, notUp)
    s.state, s.dumpAfterReverse, s.blockCooldownMs = s.states.REVERSING_OUT, candidate, 0
    update(s)
    update(s, C.RAISE_WAIT_MAX_MS + 1)
    s.checkProximitySensors = function(self) self:onBlocked('a vehicle') end
    update(s, C.RAISE_WAIT_MAX_MS + 1)
    lu.assertEquals(s.state, s.states.SELECTING_DUMP)
    lu.assertEquals(s.nextDumpCandidate, candidate)
    lu.assertNil(s.numRaiseFailuresInRow ~= 0 and s.numRaiseFailuresInRow or nil)
end

function TestRockPickerStrategy:testTheRaiseWaitStartsAfreshAfterADroppedMove()
    local s = driving()
    reversing(s, notUp)
    update(s)
    update(s, C.RAISE_WAIT_MAX_MS + 1)
    update(s, C.RAISE_WAIT_MAX_MS + 1)
    lu.assertEquals(s.state, s.states.SELECTING_LANE)
    lu.assertNil(s.reverseRaiseWaitSince)
    lu.assertNil(s.reverseRaiseRepeated)
end

--- The reverse course ended or was dropped: the rig stands until the next course is there.
function TestRockPickerStrategy:testNoRollingBackWithoutACourse()
    local s = driving()
    reversing(s, function() return true end)
    s.state = s.states.FINISHED
    lu.assertEquals(update(s), 0)
end

function TestRockPickerStrategy:testNoBackingOutAfterADroppedMove()
    local s = driving()
    s.getPose = function() return { x = 60, y = 40 }, { x = 1, y = 0 } end
    s.isSweepClear = function() return true end
    lu.assertNotNil(s:findBackOutLength())
    s.forwardOnly = true
    lu.assertNil(s:findBackOutLength())
end

function TestRockPickerStrategy:testNoReverseOutAtALaneEndAfterADroppedMove()
    for _, forwardOnly in ipairs({ false, true }) do
        local s = driving('PICKING')
        s.currentLane.reverseOut, s.forwardOnly, s.prepared = true, forwardOnly, nil
        s:onLaneCompleted()
        lu.assertEquals(s.state, forwardOnly and s.states.SELECTING_LANE or s.states.REVERSING_OUT)
    end
end

function TestRockPickerStrategy:testTheFirstDumpLineGetsThePriority()
    local s = driving()
    lu.assertNotNil(s.priorityLine)
end

function TestRockPickerStrategy:testTheLaneChoiceAndTheDumpWaitForTheDumpSetUp()
    local s = driving()
    local chosen, searched = 0, 0
    s.dumpSetUp, s.updateDumpSetUp = {}, function() return false end
    s.selectLane = function() chosen = chosen + 1 end
    s.stepDumpSearch = function() searched = searched + 1 return false end
    s.state = s.states.SELECTING_LANE
    update(s)
    lu.assertEquals(chosen, 0)
    s.state = s.states.SELECTING_DUMP
    update(s)
    lu.assertEquals(searched, 0)
end

function TestRockPickerStrategy:testADumpTripStartsItsSearchAfresh()
    local s = driving()
    local forgotten = 0
    s.field.outside = s.field.outside or { margin = 1 }
    s.dumpSites.forgetRejections = function() forgotten = forgotten + 1 end
    s.dumpSearch = {}
    s:startDump()
    lu.assertNil(s.dumpSearch)
    lu.assertEquals(forgotten, 1)
end

function TestRockPickerStrategy:testAGivenDumpPointDropsTheSearch()
    local s = driving()
    local candidate = s.dumpSites:getNextCandidate(s:getPose(), s:getHeapProbe())
    s.dumpSearch, s.nextDumpCandidate = {}, candidate
    s.startPathfinding = function() end
    s.isSweepClear = function() return true end
    s.state = s.states.SELECTING_DUMP
    s:selectDumpSite()
    lu.assertEquals(s.dumpCandidate, candidate)
    lu.assertNil(s.dumpSearch)
end

--- The heap reached the discharge line with stones left in the picker: the search goes on along the line.
function TestRockPickerStrategy:testAPartialDumpGoesOnAlongTheLine()
    local s = driving()
    local candidate = s.dumpSites:getNextCandidate(s:getPose(), s:getHeapProbe())
    s.dumpCandidate = candidate
    s.monitor = { update = function() return {} end, isDone = function() return true end,
                  getResult = function() return 'STUCK' end, getDischargedLitres = function() return 10 end }
    sim.fill = sim.capacity
    s.state = s.states.DUMPING
    s:updateDump(50)
    lu.assertEquals(s.state, s.states.SELECTING_DUMP)
    lu.assertEquals(s.dumpSearch.line, candidate.line)
end

-- only a dump that put stones down uses the line up
function TestRockPickerStrategy:testOnlyARealDumpMarksItsLine()
    for _, litres in ipairs({ 10, 0 }) do
        local s = driving()
        local candidate = s.dumpSites:getNextCandidate(s:getPose(), s:getHeapProbe())
        s.dumpCandidate = candidate
        s.monitor = { update = function() return {} end, isDone = function() return true end,
                      getResult = function() return 'STUCK' end, getDischargedLitres = function() return litres end }
        s.state = s.states.DUMPING
        s:updateDump(50)
        lu.assertEquals(candidate.line.used == true, litres > 0)
    end
end

os.exit(lu.LuaUnit.run())
