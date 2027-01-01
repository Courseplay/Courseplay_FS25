--[[
This file is part of Courseplay (https://github.com/Courseplay/courseplay)
Copyright (C) 2019 Peter Vaiko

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
--- Development helper utilities to easily test and diagnose things.
--- To test the pathfinding:
--- 1. mark the start location/heading with Alt + <
--- 2. mark the goal location/heading with Alt + >
--- 3. watch the path generated ...
--- 4. use Ctrl + > to regenerate the path
---
--- Also showing field/fruit/collision information when walking around
DevHelper = CpObject()

DevHelper.overlapBoxWidth = 3
DevHelper.overlapBoxHeight = 3
DevHelper.overlapBoxLength = 5

function DevHelper:init()
    self.data = {}
    self.courseGeneratorInterface = CourseGeneratorInterface()
    self.isEnabled = false
end

function DevHelper:debug(...)
    CpUtil.info(string.format(...))
end

--- Makes sure deleting of the selected vehicle can be detected
function DevHelper:removedSelectedVehicle()
    self.vehicle = nil
end

function DevHelper:update()
    self:updateTerrainPreview()
    if not self.isEnabled then
        return
    end

    local lx, lz, hasCollision, vehicle

    -- make sure not calling this for something which does not have courseplay installed (only ones with spec_aiVehicle)
    if CpUtil.getCurrentVehicle() and CpUtil.getCurrentVehicle().spec_cpAIWorker then
        if self.vehicle ~= CpUtil.getCurrentVehicle() then
            if self.vehicle then
                self.vehicle:removeDeleteListener(self, "removedSelectedVehicle")
            end
            self.vehicle = CpUtil.getCurrentVehicle()
            local fieldCourseSettings, implementData = FieldCourseSettings.generate(self.vehicle)
            self.data.implementWidth = fieldCourseSettings.implementWidth
            self.data.sideOffset = fieldCourseSettings.sideOffset
            self.data.cpImplementWidth, self.data.cpSideOffset, _, _ = WorkWidthUtil.getAutomaticWorkWidthAndOffset(self.vehicle)
            self.vehicleData = PathfinderUtil.VehicleData(self.vehicle, true, 0.5)
            self.towedImplement = AIUtil.getFirstReversingImplementWithWheels(self.vehicle)
            if self.towedImplement then
                PathfinderUtil.clearOverlapBoxes()
                self.vehicleSizeScanner = VehicleSizeScanner()
                self.vehicleSizeScanner:scan(self.vehicle)
                self.vehicleSizeScanner:scan(self.towedImplement)
            end
        end
        self.vehicle:addDeleteListener(self, "removedSelectedVehicle")
        self.node = self.vehicle:getAIDirectionNode()
        lx, _, lz = localDirectionToWorld(self.node, 0, 0, 1)
        if self.towedImplement then
            if self.towedImplement.getAIAgentSize then
                local valid, width, length, lengthOffset, frontOffset, height = CpUtil.try(self.towedImplement.getAIAgentSize, self.towedImplement)
                self.data.aiAgent = string.format('%s width=%.2f length=%.2f lengthOffset=%.2f frontOffset=%.2f height=%.2f',
                        CpUtil.getName(self.towedImplement), width or 0, length or 0, lengthOffset or 0, frontOffset or 0, height or 0)
            end
        end

    else
        -- camera node looks backwards so need to flip everything by 180 degrees
        self.node = g_currentMission.playerSystem:getLocalPlayer():getCurrentCameraNode()
        lx, _, lz = localDirectionToWorld(self.node, 0, 0, -1)
        self.vehicle, self.vehicleData, self.towedImplement = nil
    end

    self.yRot = math.atan2(lx, lz)
    self.data.xyDeg = math.deg(CpMathUtil.angleFromGame(self.yRot))
    self.data.yRotDeg = math.deg(self.yRot)
    local _, yRot, _ = getWorldRotation(self.node)
    self.data.yRotFromRotation = math.deg(yRot)
    self.data.yRotDeg2 = math.deg(MathUtil.getYRotationFromDirection(lx, lz))
    self.data.x, self.data.y, self.data.z = getWorldTranslation(self.node)
    -- y is always on the ground
    self.data.y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, self.data.x, self.data.y, self.data.z)

    self.data.hasFruit, self.data.fruitValue, self.data.fruit = PathfinderUtil.hasFruit(self.data.x, self.data.z, 1, 1)

    self.data.fieldId = CpFieldUtil.getFieldIdAtWorldPosition(self.data.x, self.data.z)
    --self.data.owned =  PathfinderUtil.isWorldPositionOwned(self.data.x, self.data.z)
    self.data.farmlandId = g_farmlandManager:getFarmlandIdAtWorldPosition(self.data.x, self.data.z)

    self.data.isOnField, self.data.densityBits = FSDensityMapUtil.getFieldDataAtWorldPosition(self.data.x, self.data.y, self.data.z)
    self.data.isOnFieldArea, self.data.onFieldArea, self.data.totalOnFieldArea = CpFieldUtil.isOnFieldArea(self.data.x, self.data.z)
    self.data.nx, self.data.ny, self.data.nz = getTerrainNormalAtWorldPos(g_currentMission.terrainRootNode, self.data.x, self.data.y, self.data.z)

    local collisionMask = CpUtil.getDefaultCollisionFlags() + CollisionFlag.TERRAIN_DELTA
    self.data.collidingShapes = {}
    overlapBox(self.data.x, self.data.y + 0.2 + DevHelper.overlapBoxHeight / 2, self.data.z, 0, self.yRot, 0,
            DevHelper.overlapBoxWidth / 2, DevHelper.overlapBoxHeight / 2, DevHelper.overlapBoxLength / 2,
            "overlapBoxCallback", self, collisionMask, true, true, true, true)

end

function DevHelper:overlapBoxCallback(transformId, subShapeIndex)
    local collidingObject = g_currentMission.nodeToObject[transformId]
    local text = tostring(subShapeIndex)
    for key, classId in pairs(ClassIds) do
        if getHasClassId(transformId, classId) then
            text = text .. ' ' .. key
        end
    end
    for key, rigidBodyType in pairs(RigidBodyType) do
        if getRigidBodyType(transformId) == rigidBodyType then
            text = text .. ' ' .. key
        end
    end
    if collidingObject then
        if collidingObject.getRootVehicle then
            text = text .. ' vehicle ' .. collidingObject:getName()
        else
            if collidingObject:isa(Bale) then
                text = text .. ' Bale ' .. tostring(collidingObject.id) .. ' ' .. tostring(collidingObject.nodeId)
            else
                text = text .. ' ' .. (collidingObject.getName and collidingObject:getName() or 'N/A')
            end
        end
    end
    for i = 0, getNumOfUserAttributes(transformId) - 1 do
        local type, name, x = getUserAttributeByIndex(transformId, i)
        text = text .. ' ' .. tostring(i) .. ':' .. (type or '?') .. '/' .. (name or '?') .. '/' .. (x or '?')
    end
    table.insert(self.data.collidingShapes, text)
end

-- Left-Alt + , (<) = mark current position as start for pathfinding
-- Left-Alt + , (<) = mark current position as start for pathfinding
-- Left-Alt + . (>) = mark current position as goal for pathfinding
-- Left-Ctrl + . (>) = start pathfinding from marked start to marked goal
-- Left-Ctrl + , (<) = mark current field as field for pathfinding
-- Left-Alt + Space = save current vehicle position
-- Left-Ctrl + Space = restore current vehicle position
function DevHelper:keyEvent(unicode, sym, modifier, isDown)
    if not self.isEnabled then
        return
    end
    if bitAND(modifier, Input.MOD_LALT) ~= 0 and isDown and sym == Input.KEY_period then
        -- Left Alt + > mark goal
        self.goal = State3D(self.data.x, -self.data.z, CpMathUtil.angleFromGameDeg(self.data.yRotDeg))

        local x, y, z = getWorldTranslation(self.node)
        local _, yRot, _ = getRotation(self.node)
        if self.goalNode then
            setTranslation(self.goalNode, x, y, z);
            setRotation(self.goalNode, 0, yRot, 0);
        else
            self.goalNode = courseplay.createNode('devhelper', x, z, yRot)
        end

        self:debug('Goal %s', tostring(self.goal))
        --self:startPathfinding()
    elseif bitAND(modifier, Input.MOD_LCTRL) ~= 0 and isDown and sym == Input.KEY_period then
        -- Left Ctrl + > find path
        self:debug('Calculate')
        self:startPathfinding()
    elseif bitAND(modifier, Input.MOD_LCTRL) ~= 0 and isDown and sym == Input.KEY_comma then
        self.fieldNumForPathfinding = CpFieldUtil.getFieldNumUnderNode(self.node)
        self:debug('Set field %d for pathfinding', self.fieldNumForPathfinding)
    elseif bitAND(modifier, Input.MOD_LALT) ~= 0 and isDown and sym == Input.KEY_space then
        -- save vehicle position
        CpUtil.getCurrentVehicle().vehiclePositionData = {}
        DevHelper.saveVehiclePosition(CpUtil.getCurrentVehicle(), CpUtil.getCurrentVehicle().vehiclePositionData)
    elseif bitAND(modifier, Input.MOD_LCTRL) ~= 0 and isDown and sym == Input.KEY_space then
        -- restore vehicle position
        DevHelper.restoreVehiclePosition(CpUtil.getCurrentVehicle())
    elseif bitAND(modifier, Input.MOD_LALT) ~= 0 and isDown and sym == Input.KEY_c then
        CpFieldUtil.detectFieldBoundary(self.data.x, self.data.z, true)
    elseif bitAND(modifier, Input.MOD_LALT) ~= 0 and isDown and sym == Input.KEY_d then
        -- use the Giants field boundary detector
        self.vehicle:cpDetectFieldBoundary(self.data.x, self.data.z, nil, function()
        end)
    elseif bitAND(modifier, Input.MOD_LALT) ~= 0 and isDown and sym == Input.KEY_g then
        self.courseGeneratorInterface:generateDefaultCourse(CpUtil.getCurrentVehicle())
    elseif bitAND(modifier, Input.MOD_LALT) ~= 0 and isDown and sym == Input.KEY_n then
        self:togglePpcControlledNode()
    end
end

function DevHelper:toggle()
    self.isEnabled = not self.isEnabled
end

--- Show the data in a table in the order we want it (quick AI generated boilerplate)
function DevHelper:fillDisplayData()
    local displayData = {}
    table.insert(displayData, { name = 'x', value = self.data.x })
    table.insert(displayData, { name = 'y', value = self.data.y })
    table.insert(displayData, { name = 'z', value = self.data.z })
    table.insert(displayData, { name = 'yRotDeg', value = self.data.yRotDeg })
    table.insert(displayData, { name = 'yRotDeg2', value = self.data.yRotDeg2 })
    table.insert(displayData, { name = 'yRotFromRotation', value = self.data.yRotFromRotation })
    table.insert(displayData, { name = 'xyDeg', value = self.data.xyDeg })
    table.insert(displayData, { name = 'hasFruit', value = self.data.hasFruit })
    table.insert(displayData, { name = 'fruitValue', value = self.data.fruitValue })
    table.insert(displayData, { name = 'fruit', value = self.data.fruit })
    table.insert(displayData, { name = 'fieldId', value = self.data.fieldId })
    table.insert(displayData, { name = 'farmlandId', value = self.data.farmlandId })
    table.insert(displayData, { name = 'isOnField', value = self.data.isOnField })
    table.insert(displayData, { name = 'densityBits', value = self.data.densityBits })
    table.insert(displayData, { name = 'isOnFieldArea', value = self.data.isOnFieldArea })
    table.insert(displayData, { name = 'onFieldArea', value = self.data.onFieldArea })
    table.insert(displayData, { name = 'totalOnFieldArea', value = self.data.totalOnFieldArea })
    table.insert(displayData, { name = 'CP implementWidth', value = self.data.cpImplementWidth })
    table.insert(displayData, { name = 'Giants implementWidth', value = self.data.implementWidth })
    table.insert(displayData, { name = 'CP sideOffset', value = self.data.cpSideOffset })
    table.insert(displayData, { name = 'Giants sideOffset', value = self.data.sideOffset })
    for i = 1, #self.data.collidingShapes do
        table.insert(displayData, { name = 'collidingShapes ' .. i, value = self.data.collidingShapes[i] })
    end
    return displayData
end

function DevHelper:draw()
    self:drawTerrainPreview()
    if not self.isEnabled then
        return
    end
    DebugUtil.renderTable(0.3, 0.95, 0.013, self:fillDisplayData(), 0.05)

    self:showFillNodes()
    self:showAIMarkers()

    self:showDriveData()

    CourseGenerator.drawDebugPolylines()
    CourseGenerator.drawDebugPoints()

    if not self.tNode then
        self.tNode = createTransformGroup("devhelper")
        link(g_currentMission.terrainRootNode, self.tNode)
    end

    DebugUtil.drawDebugNode(self.tNode, 'Terrain normal')
    --local nx, ny, nz = getTerrainNormalAtWorldPos(g_currentMission.terrainRootNode, self.data.x, self.data.y, self.data.z)

    --local x, y, z = localToWorld(self.node, 0, -1, -3)

    --drawDebugLine(x, y, z, 1, 1, 1, x + nx, y + ny, z + nz, 1, 1, 1)
    -- function DebugUtil.drawOverlapBox(x, y, z, rotX, rotY, rotZ, extendX, extendY, extendZ, r, g, b)
    --[[	DebugUtil.drawOverlapBox(self.data.x, self.data.y + 0.2 + DevHelper.overlapBoxHeight / 2, self.data.z, 0, self.yRot, 0,
                DevHelper.overlapBoxWidth / 2, DevHelper.overlapBoxHeight / 2, DevHelper.overlapBoxLength / 2,
                0, 100, 0)]]
    PathfinderUtil.showOverlapBoxes()
    self:drawPathfinderCollisionBoxes()
    self:drawHeaderReturnDebug()
    self:drawLevelerHeightDebug()
    self:drawSiloDropDebug()
    g_fieldScanner:draw()
    if self.vehicle then
        self.vehicle:cpDrawFieldPolygon()
    end
end

function DevHelper:drawPathfinderCollisionBoxes()
    if not self.vehicleData then
        return
    end

    if not self.overlapBoxNode then
        self.overlapBoxNode = CpUtil.createNode('devhelperPathfinderBoxes', 0, 0, 0)
        link(g_currentMission.terrainRootNode, self.overlapBoxNode)
    end

    -- visualize here what the pathfinder does to create the collision boxes for the main and the towed vehicle
    -- draw main vehicle
    PathfinderUtil.setWorldPositionAndRotationOnTerrain(self.overlapBoxNode, self.data.x, self.data.z, self.yRot, 0)
    local ob = self.vehicleData:getVehicleOverlapBoxParams()
    local xRot, yRot, zRot = getWorldRotation(self.overlapBoxNode)
    local x, y, z = localToWorld(self.overlapBoxNode, ob.xOffset, 1, ob.zOffset)
    -- function DebugUtil.drawOverlapBox(x, y, z, rotX, rotY, rotZ, extendX, extendY, extendZ, r, g, b)
    DebugUtil.drawOverlapBox(x, y, z, xRot, yRot, zRot, ob.width, 1, ob.length, 0, 0.5, 0.5)

    if not self.towedImplement then
        return
    end

    ob = self.vehicleData:getTowedImplementOverlapBoxParams()
    -- move the helper node to the hitch
    x, y, z = localToWorld(self.overlapBoxNode, 0, 0, self.vehicleData:getHitchOffset())
    local lx, _, lz = localDirectionToWorld(self.towedImplement.rootNode, 0, 0, 1)
    local trailerYRot = math.atan2(lx, lz)
    PathfinderUtil.setWorldPositionAndRotationOnTerrain(self.overlapBoxNode, x, z, trailerYRot, 0)
    xRot, yRot, zRot = getWorldRotation(self.overlapBoxNode)
    x, y, z = localToWorld(self.overlapBoxNode, ob.xOffset, 1, ob.zOffset)
    DebugUtil.drawOverlapBox(x, y, z, xRot, yRot, zRot, ob.width, 1, ob.length, 0, 0.5, 0.5)
end

function DevHelper:showFillNodes()
    for _, vehicle in pairs(g_currentMission.vehicleSystem.vehicles) do
        if SpecializationUtil.hasSpecialization(Trailer, vehicle.specializations) then
            DebugUtil.drawDebugNode(vehicle.rootNode, 'Root node')
            local fillUnits = vehicle:getFillUnits()
            for i = 1, #fillUnits do
                local fillRootNode = vehicle:getFillUnitExactFillRootNode(i)
                if fillRootNode then
                    DebugUtil.drawDebugNode(fillRootNode, 'Fill node ' .. tostring(i))
                end
                local autoAimNode = vehicle:getFillUnitAutoAimTargetNode(i)
                if autoAimNode then
                    DebugUtil.drawDebugNode(autoAimNode, 'Auto aim node ' .. tostring(i))
                end
            end
        end
    end
end

function DevHelper:showAIMarkers()

    if not self.vehicle then
        return
    end

    local function showAIMarkersOfObject(object)
        if object.getAIMarkers then
            local aiLeftMarker, aiRightMarker, aiBackMarker = object:getAIMarkers()
            if aiLeftMarker then
                DebugUtil.drawDebugNode(aiLeftMarker, object:getName() .. ' AI Left')
            end
            if aiRightMarker then
                DebugUtil.drawDebugNode(aiRightMarker, object:getName() .. ' AI Right')
            end
            if aiBackMarker then
                DebugUtil.drawDebugNode(aiBackMarker, object:getName() .. ' AI Back')
            end
        end
        if object.getAISizeMarkers then
            local aiSizeLeftMarker, aiSizeRightMarker, aiSizeBackMarker = object:getAISizeMarkers()
            if aiSizeLeftMarker then
                DebugUtil.drawDebugNode(aiSizeLeftMarker, object:getName() .. ' AI Size Left')
            end
            if aiSizeRightMarker then
                DebugUtil.drawDebugNode(aiSizeRightMarker, object:getName() .. ' AI Size Right')
            end
            if aiSizeBackMarker then
                DebugUtil.drawDebugNode(aiSizeBackMarker, object:getName() .. ' AI Size Back')
            end
        end
        DebugUtil.drawDebugNode(object.rootNode, object:getName() .. ' root')
    end

    showAIMarkersOfObject(self.vehicle)
    -- draw the Giant's supplied AI markers for all implements
    local implements = AIUtil.getAllAIImplements(self.vehicle)
    if implements then
        for _, implement in ipairs(implements) do
            showAIMarkersOfObject(implement.object)
        end
    end

    local frontMarker, backMarker = Markers.getMarkerNodes(self.vehicle)
    CpUtil.drawDebugNode(frontMarker, false, 3)
    CpUtil.drawDebugNode(backMarker, false, 3)

    local directionNode = self.vehicle:getAIDirectionNode()
    if directionNode then
        CpUtil.drawDebugNode(self.vehicle:getAIDirectionNode(), false, 4, "AiDirectionNode")
    end
    local reverseNode = self.vehicle:getAIReverserNode()
    if reverseNode then
        CpUtil.drawDebugNode(reverseNode, false, 4.2, "AiReverseNode")
    end
    local steeringNode = self.vehicle:getAISteeringNode()
    if steeringNode then
        CpUtil.drawDebugNode(steeringNode, false, 4.4, "AiSteeringNode")
    end

    local reverserNode = AIVehicleUtil.getAIToolReverserDirectionNode(self.vehicle)
    if reverserNode then
        CpUtil.drawDebugNode(reverserNode, false, 4.8, "AIVehicleUtil.AIToolReverserDirectionNode()")
    end
    reverserNode = self.vehicle:getAIToolReverserDirectionNode()
    if reverserNode then
        CpUtil.drawDebugNode(reverserNode, false, 5.0, 'vehicle:AIToolReverserDirectionNode()')
    end

end

function DevHelper:togglePpcControlledNode()
    if not self.vehicle then
        return
    end
    local strategy = self.vehicle:getCpDriveStrategy()
    if not strategy then
        return
    end
    if strategy.ppc:getControlledNode() == AIUtil.getReverserNode(self.vehicle) then
        strategy.pcc:resetControlledNode()
    else
        strategy.ppc:setControlledNode(AIUtil.getReverserNode(self.vehicle))
    end
end

function DevHelper:showDriveData()
    if not self.vehicle then
        return
    end
    local strategy = self.vehicle:getCpDriveStrategy()
    if not strategy then
        return
    end
    strategy.ppc:update()
    strategy.reverser:getDriveData()
end

-- make sure to recreate the global dev helper whenever this script is (re)loaded
g_devHelper = DevHelper()



--- Deliberately show the requested geometry even when no path was found. The
--- short placeholder course while waiting for the search is not an approach.
function DevHelper:drawHeaderReturnDebug()
    local vehicle = self.vehicle
    if not self.isEnabled or not vehicle or CpUtil.getCurrentVehicle() ~= vehicle or
            not CpDebug:isChannelActive(CpDebug.DBG_PATHFINDER, vehicle) then return end
    local spec = vehicle.spec_cpAIFieldWorker
    local data = spec and spec.headerReturnDebug
    if not data then return end
    local function line(a, b, r, g, blue, height)
        DebugUtil.drawDebugLine(a.x, a.y + height, a.z, b.x, b.y + height, b.z, r, g, blue)
    end
    local function label(p, text)
        Utils.renderTextAtWorldPosition(p.x, p.y + 4.5, p.z, text, getCorrectTextSize(0.014), 0)
    end
    local function marker(p, text, r, g, b)
        if not p then return end
        line({x=p.x-.8,y=p.y,z=p.z}, {x=p.x+.8,y=p.y,z=p.z}, r,g,b,3.8)
        line({x=p.x,y=p.y,z=p.z-.8}, {x=p.x,y=p.y,z=p.z+.8}, r,g,b,3.8)
        DebugUtil.drawDebugLine(p.x,p.y+.2,p.z,p.x,p.y+4,p.z,r,g,b)
        label(p,text)
    end
    marker(data.start, 'WEGSUCHE START', 1,1,1)
    marker(data.approach, 'CYAN: PF-ZIEL / AUSRICHTUNG', 0,1,1)
    marker(data.goal, 'GELB: DRESCHER-ZIEL', 1,1,0)
    marker(data.slot, 'MAGENTA: SCHNEIDWERK-ABLAGE', 1,0,1)
    if data.headerLeft and data.headerRight then
        for _, h in ipairs({3.7,3.8,3.9}) do line(data.headerLeft,data.headerRight,1,0,1,h) end
    end
    if data.approach and data.goal then
        -- Three close parallel lines stand out against the thin collision boxes.
        for _, h in ipairs({3.4,3.5,3.6}) do line(data.approach,data.goal,0,1,1,h) end
        local a,b = data.approach,data.goal
        local dx,dz = b.x-a.x,b.z-a.z
        local distance = math.sqrt(dx*dx+dz*dz)
        if distance > .1 then
            dx,dz = dx/distance,dz/distance
            for d=math.min(2,distance),distance,3 do
                local p={x=a.x+dx*d,y=a.y+(b.y-a.y)*d/distance,z=a.z+dz*d}
                line(p,{x=p.x-dx-dz*.5,y=p.y,z=p.z-dz+dx*.5},0,1,1,3.5)
                line(p,{x=p.x-dx+dz*.5,y=p.y,z=p.z-dz-dx*.5},0,1,1,3.5)
            end
        end
        label({x=(a.x+b.x)/2,y=(a.y+b.y)/2+1,z=(a.z+b.z)/2},
            data.reverse and 'GERADE RUECKWAERTS ZUM ANSCHLUSS' or 'GERADE ENDANFAHRT')
    end
    if data.path then
        for i=2,#data.path do line(data.path[i-1],data.path[i],0,1,0,3.5) end
    end
    if data.approach then
        label({x=data.approach.x,y=data.approach.y+2,z=data.approach.z},
            data.reason and ('PF/ABLAUF ABGEBROCHEN: '..data.reason) or
                ('PHASE: '..tostring(data.phase)..' | '..data.trailer))
    end
end


function DevHelper:drawLevelerHeightDebug()
    local vehicle = self.vehicle
    if not self.isEnabled or not vehicle or CpUtil.getCurrentVehicle() ~= vehicle or
            not CpDebug:isChannelActive(CpDebug.DBG_SILO, vehicle) then return end
    local d = vehicle.cpLevelerHeightDebug
    if not d then return end
    for _, p in ipairs(d.samples) do
        DebugUtil.drawDebugLine(p.x-.2,p.y+.1,p.z,p.x+.2,p.y+.1,p.z,0,1,0)
        DebugUtil.drawDebugLine(p.x,p.y+.1,p.z-.2,p.x,p.y+.1,p.z+.2,0,1,0)
    end
    DebugUtil.drawDebugLine(d.x-1,d.y+.1,d.z,d.x+1,d.y+.1,d.z,0,1,1)
    DebugUtil.drawDebugLine(d.x-1,d.target+.15,d.z,d.x+1,d.target+.15,d.z,1,1,0)
    DebugUtil.drawDebugLine(d.x,d.y+.1,d.z,d.x,d.target+.15,d.z,1,1,0)
    if d.baseHeight then
        DebugUtil.drawDebugLine(d.x-1,d.baseHeight+.12,d.z+.3,d.x+1,d.baseHeight+.12,d.z+.3,1,.5,0)
    end
    if d.near then
        local p = d.near
        DebugUtil.drawDebugLine(p.x-.2,p.y+.1,p.z,p.x+.2,p.y+.1,p.z,1,0,1)
    end
    local a = d.ahead
    DebugUtil.drawDebugLine(a.x-.3,a.y+.1,a.z,a.x+.3,a.y+.1,a.z,1,0,1)
    Utils.renderTextAtWorldPosition(d.x,d.y+2,d.z,
        string.format('LEVELER %s: layer %.2f m | error %+.2f m | RELIEF %s +%.2f m',
            d.phase or '',d.layer,d.error,d.reliefMode or 'OFF',d.relief or 0),
        getCorrectTextSize(0.014),0)
end


function DevHelper:drawSiloDropDebug()
    local vehicle=self.vehicle
    if not self.isEnabled or not vehicle or CpUtil.getCurrentVehicle()~=vehicle or
            not CpDebug:isChannelActive(CpDebug.DBG_SILO,vehicle) then return end
    local data=vehicle.cpSiloDropDebug
    if not data then return end
    for _,profile in ipairs(data.profiles) do
        for i=2,#profile do
            local a,b=profile[i-1],profile[i]
            if a.valid and b.valid then
                local danger=data.risk and i>data.risk.first and i<=data.risk.last
                local r,g,blue=danger and 1 or 0,danger and (data.confirmed and 0 or 0.5) or 1,0
                DebugUtil.drawDebugLine(a.x,a.y+.2,a.z,b.x,b.y+.2,b.z,r,g,blue)
            end
        end
    end
    if data.risk then
        local p=data.risk.marker
        DebugUtil.drawDebugLine(p.x,p.y+.1,p.z,p.x,p.y+2,p.z,1,data.confirmed and 0 or .5,0)
        Utils.renderTextAtWorldPosition(p.x,p.y+2.2,p.z,
            string.format('ABSATZ %.2f m / %.1f m: %s',data.risk.drop,data.risk.span,data.confirmed and 'BREMSEN / RUECKFAHRT' or 'PRUEFEN'),
            getCorrectTextSize(.014),0)
    end
end

-- Diagnostic preview, deliberately independent of AI state, field boundaries and
-- collision boxes. It calls the real terrain profile check but never supplies a
-- result to a driver/pathfinder. Yellow means direction-dependent, not impassable.
-- Fixed bounded grid, amortized over frames, no network state or savegame changes.
function DevHelper:toggleTerrainPreview(radius, width)
    local mission = g_currentMission
    if not mission or not mission.missionDynamicInfo or mission.missionDynamicInfo.isMultiplayer then
        return 'cpTerrainDebug: nur im Singleplayer verfuegbar.'
    end
    if radius == nil and self.terrainPreviewEnabled then
        self.terrainPreviewEnabled, self.terrainPreview = false, nil
        return 'cpTerrainDebug: aus.'
    end
    local r, w = tonumber(radius), tonumber(width)
    if (radius ~= nil and (not r or r ~= r or r == math.huge or r == -math.huge)) or
            (width ~= nil and (not w or w ~= w or w == math.huge or w == -math.huge)) then
        return 'cpTerrainDebug [Radius 8-30 m] [Pruefbreite 2-8 m]'
    end
    self.terrainPreviewRadius = math.max(8, math.min(30, r or 20))
    self.terrainPreviewWidth = w and math.max(2, math.min(8, w)) or nil
    self.terrainPreviewEnabled, self.terrainPreview = true, nil
    return 'cpTerrainDebug: an. Rot auch bei Gelb ausserhalb des bekannten Arbeitsfeldes; erneut ohne Zahlen=aus.'
end

function DevHelper:getTerrainPreviewObserver()
    local vehicle = CpUtil.getCurrentVehicle()
    if vehicle and vehicle.rootNode and entityExists(vehicle.rootNode) then
        local x, _, z = getWorldTranslation(vehicle.rootNode)
        -- Native width + 0.5 m total preview margin. This is a declared test width,
        -- not a rescan of the entire articulated rig or an exact PF pose footprint.
        self.terrainPreviewFieldPolygon = vehicle.cpGetFieldPolygon and vehicle:cpGetFieldPolygon() or nil
        return x, z, self.terrainPreviewWidth or ((vehicle.size and vehicle.size.width or 2.5) + 0.5), self.terrainPreviewFieldPolygon
    end
    local system = g_currentMission.playerSystem
    local player = system and system:getLocalPlayer()
    local node = player and player:getCurrentCameraNode()
    if node and entityExists(node) then
        local x, _, z = getWorldTranslation(node)
        -- Keep the last selected vehicle field when inspecting on foot.
        return x, z, self.terrainPreviewWidth or 3, self.terrainPreviewFieldPolygon
    end
end

function DevHelper:sampleTerrainPreview(check, x, z, width)
    local cell = {x=x, z=z, h=check:height(x,z), failed=0, grade=0, cross=0, change=0}
    local half = math.max(1, math.min(4, width / 2))
    for i=0,3 do
        local heading = i * math.pi / 4
        -- Four global axes also cover their opposite directions: profile uses
        -- absolute gradients. Exactly the same acceptance rule as coarse search.
        local ok, reason, value = check:profile(x,z,heading,half)
        if not ok then
            cell.failed = cell.failed + 1
            if not cell.reason then cell.reason, cell.value = reason, value end
        end
        -- Read all metrics for the visual explanation, even if profile returned
        -- early. Heights are served by this preview's own bounded cache.
        local fx, fz = math.cos(heading), -math.sin(heading)
        local lx, lz = fz, -fx
        local a, b = check:height(x-fx,z-fz), check:height(x+fx,z+fz)
        cell.grade = math.max(cell.grade, math.abs(cell.h-a), math.abs(b-cell.h))
        cell.change = math.max(cell.change, math.abs(b-2*cell.h+a))
        cell.cross = math.max(cell.cross, math.abs(check:height(x+lx*half,z+lz*half)-cell.h)/half,
            math.abs(check:height(x-lx*half,z-lz*half)-cell.h)/half)
    end
    cell.inside = check:isInsideWorkField(x,z)
    cell.blockedOutside = cell.inside == false and cell.failed > 0
    -- Store sampled corner heights once, rather than doing terrain queries every
    -- draw frame. Subdivided cell edges show the terrain mesh being tested.
    cell.points = {}
    for _, offset in ipairs({{-1,-1},{0,-1},{1,-1},{1,0},{1,1},{0,1},{-1,1},{-1,0}}) do
        local px,pz=x+offset[1]*0.85,z+offset[2]*0.85
        table.insert(cell.points,{x=px,z=pz,y=check:height(px,pz)+0.15})
    end
    return cell
end

function DevHelper:updateTerrainPreview()
    if not self.terrainPreviewEnabled then return end
    local mission = g_currentMission
    if not mission or not mission.missionDynamicInfo or mission.missionDynamicInfo.isMultiplayer then
        self.terrainPreviewEnabled, self.terrainPreview = false, nil
        return
    end
    local x,z,width,polygon = self:getTerrainPreviewObserver()
    if not x then return end
    width = math.max(2,math.min(8,width))
    local scan = self.terrainPreview
    if not scan or (x-scan.x)^2+(z-scan.z)^2>36 or math.abs(width-scan.width)>0.05 or scan.fieldSource ~= polygon then
        local steps = math.floor(self.terrainPreviewRadius/2)
        scan = {x=math.floor(x/2)*2,z=math.floor(z/2)*2,width=width,steps=steps,
            cells={},next=0,total=(2*steps+1)^2,check=FieldTerrainCheck({},polygon),fieldSource=polygon,counts={0,0,0}}
        self.terrainPreview = scan
    end
    -- At maximum radius this is 961 cells, at most 24 new cells per frame.
    for _=1,24 do
        if scan.next>=scan.total then break end
        local row=2*scan.steps+1
        local sx=scan.x+(scan.next%row-scan.steps)*2
        local sz=scan.z+(math.floor(scan.next/row)-scan.steps)*2
        local cell=self:sampleTerrainPreview(scan.check,sx,sz,scan.width)
        table.insert(scan.cells,cell)
        local category=cell.failed==0 and 1 or ((cell.failed==4 or cell.blockedOutside) and 3 or 2)
        scan.counts[category]=scan.counts[category]+1
        scan.next=scan.next+1
    end
    if scan.next==scan.total and not scan.reported then
        scan.reported=true
        CpUtil.info('Terrain preview: center x=%.1f z=%.1f, test width=%.2f m; green=%d yellow=%d red=%d, height queries=%d',
            scan.x,scan.z,scan.width,scan.counts[1],scan.counts[2],scan.counts[3],scan.check.queries)
    end
    local closest,distance
    for _,cell in ipairs(scan.cells) do
        local d=(x-cell.x)^2+(z-cell.z)^2
        if not distance or d<distance then closest,distance=cell,d end
    end
    scan.closest=closest
end

function DevHelper:drawTerrainPreview()
    if not self.terrainPreviewEnabled then return end
    local mission = g_currentMission
    if not mission or not mission.missionDynamicInfo or mission.missionDynamicInfo.isMultiplayer then return end
    local scan = self.terrainPreview
    if not scan then return end
    for _,cell in ipairs(scan.cells) do
        local r,g,b = 0.1,0.8,0.15
        if cell.failed==4 or cell.blockedOutside then r,g,b=1,0.1,0.1
        elseif cell.failed>0 then r,g,b=1,0.8,0.05 end
        for i,a in ipairs(cell.points) do
            local p=cell.points[i%#cell.points+1]
            DebugUtil.drawDebugLine(a.x,a.y,a.z,p.x,p.y,p.z,r,g,b)
        end
        if cell.failed>0 then
            local a,c=cell.points[1],cell.points[5]
            DebugUtil.drawDebugLine(a.x,a.y,a.z,c.x,c.y,c.z,r,g,b)
        end
    end
    -- Thin white post at the nearest sample lets the player compare the queried
    -- terrain surface with the visible mound/depression, including when on foot.
    local cell=scan.closest
    if cell then
        DebugUtil.drawDebugLine(cell.x,cell.h+0.15,cell.z,cell.x,cell.h+1.5,cell.z,1,1,1)
        Utils.renderTextAtWorldPosition(cell.x,cell.h+1.7,cell.z,
            string.format('Terrain %.2f m | gesperrt %d/4',cell.h,cell.failed),getCorrectTextSize(0.013),0)
    end
    setTextAlignment(RenderText.ALIGN_LEFT)
    setTextBold(false)
    setTextColor(1,1,1,1)
    local function text(y,s)renderText(0.02,y,getCorrectTextSize(0.013),s)end
    text(0.94,'CP Terrain-Vorschau: Gruen=4 frei | Gelb=richtungsabhaengig | Rot=4 gesperrt ODER ausserhalb + Gelb')
    text(0.92,string.format('2-m-Raster, Pruefbreite %.2f m, %d/%d Punkte. Nur Terrain; keine Kollisions-/Fahrspur!',scan.width,scan.next,scan.total))
    text(0.90,string.format('Grenzen: Steigung %.0f%% | Quer %.0f%% | Kuppe/Senke %.0f Prozentpunkte auf 1 m',
        FieldTerrainCheck.MAX_GRADE*100,FieldTerrainCheck.MAX_CROSS_GRADE*100,FieldTerrainCheck.MAX_GRADE_CHANGE*100))
    if cell then
        text(0.88,string.format('Naechster Punkt x=%.1f z=%.1f: max. Steigung %.1f%% | Quer %.1f%% | Wechsel %.1f pp | Hoehe %.2f m',
            cell.x,cell.z,cell.grade*100,cell.cross*100,cell.change*100,cell.h))
        local names={grade='Steigung',['cross grade']='Querneigung',['crest/dip']='Kuppe/Senke'}
        text(0.86,'Erster Ablehnungsgrund: '..(names[cell.reason] or 'keiner')..' | Arbeitsfeld: '..
            (cell.inside == nil and 'unbekannt, alte Regel' or (cell.inside and 'innen' or 'aussen, jede Ablehnung sperrt')))
    end
end
