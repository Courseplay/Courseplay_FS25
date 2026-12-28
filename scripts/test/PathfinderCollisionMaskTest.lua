lu = require("luaunit")
package.path = package.path .. ";../?.lua;../pathfinder/?.lua;../ai/strategies/?.lua"
unpack = unpack or table.unpack
require('CpObject')

---- Mocks ----------------------------------------------------------------------------------------------------------
CollisionFlag = { DEFAULT = 1, TREE = 2, DYNAMIC_OBJECT = 4, VEHICLE = 8, BUILDING = 16, STATIC_OBJECT = 32,
                  TERRAIN_DELTA = 64 }
local defaultFlags = 63


CpUtil = {
    getDefaultCollisionFlags = function()
        return defaultFlags
    end,
    getName = function()
        return 'vehicle'
    end
}
Logger = CpObject()
Logger.level = { debug = 1 }
function Logger:debug()
end
CpDebug = {}
HybridAStar = { defaultMaxIterations = 40000 }
PathfinderConstraintInterface = CpObject()
AIUtil = {
    getTurningRadius = function()
        return 10
    end,
    getTowBarLength = function()
        return 3
    end
}
PathfinderUtil = {
    VehicleData = CpObject(),
    elementOf = function()
        return false
    end,
    addOverlapBox = function()
    end
}
AIDriveStrategyCourse = CpObject()
-- the strategy files hook into the game while loading
Utils = setmetatable({}, { __index = function()
    return function()
    end
end })
AIMessageSuccessFinishedJob = {}
VariableWorkWidth = {}
AIDriveStrategyFieldCourse = {}
TurnOnVehicle = {}

-- there is nothing around the vehicle but a heap on the ground
g_currentMission = { nodeToObject = {} }
ClassIds = { TERRAIN_TRANSFORM_GROUP = 1 }
FillType = { UNKNOWN = 1 }
local terrainNode = 100
function getHasClassId(node, classId)
    return node == terrainNode and classId == ClassIds.TERRAIN_TRANSFORM_GROUP
end
DensityMapHeightUtil = {
    getFillTypeAtLine = function()
        return 2
    end
}
g_fillTypeManager = {
    getFillTypeByIndex = function()
        return { title = 'wheat' }
    end
}
function getWorldRotation()
    return 0, 0, 0
end
function localToWorld()
    return 0, 0, 0
end
MathUtil = {
    getDirectionFromYRotation = function()
        return 0, 1
    end
}
local lastMask
-- reports the ground whatever the mask: it is not known that the engine does not, so the detector has to skip it
function overlapBox(x, y, z, rx, ry, rz, ex, ey, ez, callbackName, target, mask)
    lastMask = mask
    target[callbackName](target, terrainNode)
end

require('PathfinderContext')
require('PathfinderCollisionDetector')
require('PathfinderConstraints')
require('AIDriveStrategyFieldWorkCourse')
require('AIDriveStrategyDriveToFieldWorkStart')

local vehicle = {
    getCpSettings = function()
        return { penaltyFactor = { getValue = function()
            return 1
        end } }
    end,
    getRootVehicle = function(self)
        return self
    end
}

---@return number colliding shapes, number collision mask the engine was asked for
local function check(context)
    local constraints = PathfinderConstraints(context)
    lastMask = nil
    local shapes = constraints.collisionDetector:findCollidingShapes(1, vehicle,
            { xOffset = 0, zOffset = 0, width = 2, length = 4 })
    return shapes, lastMask
end

--- Run a strategy's retry callback and return the context it retries with
local function retryContext(callback)
    local context, retried = PathfinderContext(vehicle), nil
    local strategy = { debug = function()
    end }
    local controller = { retry = function(_, c)
        retried = c
    end }
    callback(strategy, controller, context, false, 1)
    return retried
end

---- Tests ----------------------------------------------------------------------------------------------------------
TestPathfinderCollisionMask = {}

function TestPathfinderCollisionMask:testByDefaultHeapsAreIgnoredAndTheDefaultFlagsUsed()
    local shapes, mask = check(PathfinderContext(vehicle))
    lu.assertEquals(shapes, 0)
    lu.assertEquals(mask, defaultFlags)
end

function TestPathfinderCollisionMask:testTheCallersMaskReachesTheEngine()
    local _, mask = check(PathfinderContext(vehicle):collisionMask(CollisionFlag.VEHICLE))
    lu.assertEquals(mask, CollisionFlag.VEHICLE)
end

function TestPathfinderCollisionMask:testTheCallersChoiceAboutHeapsReachesTheDetector()
    local shapes, mask = check(PathfinderContext(vehicle):ignoreFruitHeaps(false))
    lu.assertEquals(shapes, 1)
    lu.assertEquals(mask, defaultFlags)
end

function TestPathfinderCollisionMask:testRetryToNextWaypointKeepsTheCollisions()
    local _, mask = check(retryContext(AIDriveStrategyFieldWorkCourse.onPathfindingFailedToNextWaypoint))
    lu.assertEquals(mask, defaultFlags)
end

function TestPathfinderCollisionMask:testRetryToConnectingPathEndKeepsTheCollisions()
    local _, mask = check(retryContext(AIDriveStrategyFieldWorkCourse.onPathfindingFailedToConnectingPathEnd))
    lu.assertEquals(mask, defaultFlags)
end

function TestPathfinderCollisionMask:testRetryToFieldWorkStartIgnoresHeaps()
    local context = retryContext(AIDriveStrategyDriveToFieldWorkStart.onPathfindingFailed)
    lu.assertIsTrue(context._ignoreFruitHeaps)
    local shapes = check(context)
    lu.assertEquals(shapes, 0)
end

os.exit(lu.LuaUnit.run())
