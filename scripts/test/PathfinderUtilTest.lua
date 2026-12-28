lu = require("luaunit")
package.path = package.path .. ";../?.lua;../util/?.lua;../geometry/?.lua;../courseGenerator/?.lua;../courseGenerator/geometry/?.lua"
require('mock-GiantsEngine')
require('mock-Courseplay')
require('CpObject')
require('CpUtil')

------------------------------------------------------------------------------------------------------------------------
-- PathfinderUtil.VehicleData, the collision box of a towed implement
------------------------------------------------------------------------------------------------------------------------

--- The box of an implement which reaches 1.5 m to the left and 1 m to the right of its root node, hitched at
--- sideOffset meters to the left of that root node.
---@return number left edge of the box, relative to the hitch, left is positive
---@return number right edge of the box
local function towedBoxEdges(sideOffset, buffer)
    Logger = CpObject()
    Logger.level = {}
    function Logger:debug() end
    DubinsSolver, ReedsSheppSolver = CpObject(), CpObject()
    VehicleSizeScanner = CpObject()
    function VehicleSizeScanner:scan()
        return 0, -6, 1.5, -1
    end
    function VehicleSizeScanner:getLength()
        return 6
    end
    local implement = {
        rootNode = 'implementRoot',
        getActiveInputAttacherJoint = function()
            return { node = 'hitch' }
        end,
        getName = function()
            return 'implement'
        end,
    }
    local vehicle = {
        size = { length = 5, lengthOffset = 0 },
        getRootVehicle = function(self)
            return self
        end,
        getAttachedImplements = function()
            return { { object = implement } }
        end,
    }
    AIUtil = {
        getFirstReversingImplementWithWheels = function()
            return implement
        end,
        getDirectionNode = function()
            return 'direction'
        end,
        getWidth = function()
            return 2.5
        end,
    }
    ImplementUtil = { getDistanceToImplementNode = function()
        return 0
    end }
    WorkWidthUtil = { getAIMarkers = function() end }
    localToLocal = function(node, ref)
        if node == 'hitch' and ref == 'implementRoot' then
            return sideOffset, 0, 3
        end
        return 0, 0, -2
    end
    dofile('../pathfinder/PathfinderUtil.lua')
    local box = PathfinderUtil.VehicleData(vehicle, true, buffer):getTowedImplementOverlapBoxParams()
    return box.xOffset + box.width, box.xOffset - box.width
end

local function assertBox(sideOffset, buffer)
    local left, right = towedBoxEdges(sideOffset, buffer)
    lu.assertAlmostEquals(left, 1.5 + buffer - sideOffset, 0.001, 'left edge')
    lu.assertAlmostEquals(right, -1 - buffer - sideOffset, 0.001, 'right edge')
end

function testTowedBoxCentredOnTheHitch()
    assertBox(0, 0.25)
end

function testTowedBoxWithASmallSideOffset()
    assertBox(0.5, 0.25)
    assertBox(-0.5, 0.25)
end

function testTowedBoxCompletelyToOneSideOfTheHitch()
    assertBox(2.6, 0.25)
    assertBox(-2.6, 0)
end

os.exit(lu.LuaUnit.run())
