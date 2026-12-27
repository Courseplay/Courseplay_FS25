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

--- The rock picker job's own controller of the stone picker implement. It never holds the speed and
--- never stops the job: the StonePickerController does both and hands a full picker to AutoDrive, so it is not
--- used by this job. This controller only reads the picker and switches the ground discharge.
---@class RockPickerController : ImplementController
RockPickerController = CpObject(ImplementController)

function RockPickerController:init(vehicle, implement)
    ImplementController.init(self, vehicle, implement)
    self.stonePickerSpec = implement.spec_stonePicker
    self.fillUnitIndex = self.stonePickerSpec and self.stonePickerSpec.fillUnitIndex or 1
end

function RockPickerController:getFillLevel()
    return self.implement:getFillUnitFillLevel(self.fillUnitIndex)
end

function RockPickerController:getCapacity()
    return self.implement:getFillUnitCapacity(self.fillUnitIndex)
end

function RockPickerController:getFreeCapacity()
    return self.implement:getFillUnitFreeCapacity(self.fillUnitIndex)
end

function RockPickerController:getDischargeNode()
    if self.implement.getCurrentDischargeNode then
        return self.implement:getCurrentDischargeNode()
    end
end

--- Can this implement dump on the ground at all?
function RockPickerController:canDischargeToGround()
    local node = self:getDischargeNode()
    return node ~= nil and node.canDischargeToGround
end

--- The stone picker work areas.
function RockPickerController:getWorkAreas()
    local areas = {}
    local spec = self.implement.spec_workArea
    for _, workArea in ipairs(spec and spec.workAreas or {}) do
        if workArea.type == WorkAreaType.STONEPICKER then
            table.insert(areas, workArea)
        end
    end
    return areas
end

--- The work area can pick now, apart from the motion: the engine's own conditions of WorkArea:getIsWorkAreaActive
--- (WorkArea.lua:309-320: ground contact of the work area's ground reference node, lowered), Foldable's fold limits
--- (Foldable.lua:926-938), StonePicker:getIsWorkAreaActive (StonePicker.lua:241-256: activation time after attach,
--- lowered) and the fold animation at its end (getIsLowered is true as soon as the lowering starts,
--- Foldable.lua:1097-1122). Left out: disableBackwards, which needs forward motion (WorkArea.lua:313); the pick
--- cycle stands still until this holds.
---@return boolean ready
---@return string|nil what is missing
function RockPickerController:isWorkAreaReady()
    local p = self.implement
    if p.getIsLowered and not p:getIsLowered(false) then
        return false, 'not lowered'
    end
    local fold = p.spec_foldable
    if fold and p.getIsAnimationPlaying then
        for _, part in ipairs(fold.foldingParts or {}) do
            if part.animationName and p:getIsAnimationPlaying(part.animationName) then
                return false, 'still lowering'
            end
        end
    end
    local sp = self.stonePickerSpec
    if sp and sp.startActivationTime and g_currentMission and g_currentMission.time < sp.startActivationTime then
        return false, 'activation time after attach'
    end
    for _, wa in ipairs(self:getWorkAreas()) do
        if wa.requiresGroundContact and wa.groundReferenceNode and p.getIsGroundReferenceNodeActive and
                not p:getIsGroundReferenceNodeActive(wa.groundReferenceNode) then
            return false, 'no ground contact'
        end
        if fold and fold.foldAnimTime and wa.foldMaxLimit and not wa.foldLimitedOuterRange and
                (fold.foldAnimTime > wa.foldMaxLimit or fold.foldAnimTime < (wa.foldMinLimit or 0)) then
            return false, 'fold position'
        end
    end
    return true
end

--- Raised: not lowered and the fold animation at its end.
function RockPickerController:isRaised()
    local p = self.implement
    if p.getIsLowered and p:getIsLowered(false) then
        return false
    end
    local fold = p.spec_foldable
    if fold and p.getIsAnimationPlaying then
        for _, part in ipairs(fold.foldingParts or {}) do
            if part.animationName and p:getIsAnimationPlaying(part.animationName) then
                return false
            end
        end
    end
    return true
end

------------------------------------------------------------------------------------------------------------------------
--- Measurement: everything in the tractor direction node frame, x left, z forward,
--- for the rig driving straight. Measured once on the field, after the picker was unfolded.
------------------------------------------------------------------------------------------------------------------------

--- Converts a point given in the picker root frame to the tractor frame of a straight rig.
---@return function (x, z) picker root frame -> tractor direction node frame (x left, z forward)
---@return table|nil the hitch in the tractor frame {left, forward}, nil when the picker is not on the tractor
function RockPickerController:createPickerToTractorTransform(directionNode)
    local implement = self.implement
    local inputJoint = implement.getActiveInputAttacherJoint and implement:getActiveInputAttacherJoint()
    local attacherVehicle = implement.getAttacherVehicle and implement:getAttacherVehicle()
    local jointDesc = attacherVehicle and attacherVehicle.getAttacherJointDescFromObject and
            attacherVehicle:getAttacherJointDescFromObject(implement)
    if inputJoint and jointDesc and jointDesc.jointTransform and attacherVehicle == self.vehicle then
        local htx, _, htz = localToLocal(jointDesc.jointTransform, directionNode, 0, 0, 0)
        local hpx, _, hpz = localToLocal(inputJoint.node, implement.rootNode, 0, 0, 0)
        self:debug('Hitch in tractor frame %.2f/%.2f, in picker frame %.2f/%.2f', htx, htz, hpx, hpz)
        return function(x, z)
            return htx + x - hpx, htz + z - hpz
        end, { left = htx, forward = htz }
    end
    -- not attached directly to the tractor: use the current pose (the rig is assumed straight)
    self:debug('Picker not attached to the tractor directly, measuring in the current pose')
    return function(x, z)
        local wx, wy, wz = localToWorld(implement.rootNode, x, 0, z)
        local lx, _, lz = worldToLocal(directionNode, wx, wy, wz)
        return lx, lz
    end, nil
end

local function nodeToTractor(transform, node, rootNode)
    local x, _, z = localToLocal(node, rootNode, 0, 0, 0)
    return transform(x, z)
end

--- Measures the rig.
---@return table|nil rig, see RockPickerGeometry, nil if the picker has no stone picker work area
function RockPickerController:measureRig()
    local vehicle, implement = self.vehicle, self.implement
    local directionNode = vehicle:getAIDirectionNode()
    local transform, hitch = self:createPickerToTractorTransform(directionNode)
    local workAreas = self:getWorkAreas()
    if #workAreas == 0 then
        self:info('No stone picker work area found')
        return nil
    end
    -- work area: centre and width of all stone picker areas together
    local minX, maxX, sumZ, n = math.huge, -math.huge, 0, 0
    for _, workArea in ipairs(workAreas) do
        for _, node in ipairs({ workArea.start, workArea.width, workArea.height }) do
            local x, z = nodeToTractor(transform, node, implement.rootNode)
            minX, maxX = math.min(minX, x), math.max(maxX, x)
            sumZ, n = sumZ + z, n + 1
        end
    end
    local sx, sz = nodeToTractor(transform, workAreas[1].start, implement.rootNode)
    local wx, wz = nodeToTractor(transform, workAreas[1].width, implement.rootNode)
    local hx, hz = nodeToTractor(transform, workAreas[1].height, implement.rootNode)
    local work = {
        -- centre of the parallelogram start, width, height
        left = (wx + hx) / 2,
        forward = (wz + hz) / 2,
        width = math.max(maxX - minX, math.sqrt((wx - sx) ^ 2 + (wz - sz) ^ 2)),
    }
    if #workAreas > 1 then
        work.left = (minX + maxX) / 2
        work.forward = sumZ / n
    end
    -- tractor box with everything attached but the picker, also what hangs on an implement (a front weight, a
    -- loader and its tool reach past the nose)
    local tractorData = PathfinderUtil.VehicleData(vehicle, false, 0)
    local parts = { { object = vehicle } }
    local function addAttached(object)
        for _, attached in ipairs(object.getAttachedImplements and object:getAttachedImplements() or {}) do
            if attached.object ~= implement then
                table.insert(parts, attached)
                addAttached(attached.object)
            end
        end
    end
    addAttached(vehicle)
    local p = tractorData:calculateOverlapBoxParams(tractorData:calculateSizeOfObjectList(vehicle, parts, 0))
    local tractorBox = { front = p.zOffset + p.length, back = p.zOffset - p.length,
                         left = p.xOffset + p.width, right = p.xOffset - p.width }
    -- picker box from its size, in its root frame (Vehicle size: width, length, lengthOffset, widthOffset)
    local size = implement.size
    local halfW, halfL = size.width / 2, size.length / 2
    local box = { front = -math.huge, back = math.huge, left = -math.huge, right = math.huge }
    for _, c in ipairs({ { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } }) do
        local x, z = transform((size.widthOffset or 0) + c[1] * halfW, (size.lengthOffset or 0) + c[2] * halfL)
        box.front, box.back = math.max(box.front, z), math.min(box.back, z)
        box.left, box.right = math.max(box.left, x), math.min(box.right, x)
    end
    -- the size is the folded one for a picker with unfolding rakes (Elho Scorpio 550: 2.8 m, its work areas 5.11 m):
    -- at the sides the box also covers the work areas and the engine's AI markers
    box.left, box.right = math.max(box.left, maxX), math.min(box.right, minX)
    if implement.getAIMarkers then
        local leftMarker, rightMarker = implement:getAIMarkers()
        for _, marker in pairs({ leftMarker, rightMarker }) do
            local x = nodeToTractor(transform, marker, implement.rootNode)
            box.left, box.right = math.max(box.left, x), math.min(box.right, x)
        end
    end
    -- discharge node
    local discharge
    local dischargeNode = self:getDischargeNode()
    if dischargeNode and dischargeNode.node then
        local x, z = nodeToTractor(transform, dischargeNode.node, implement.rootNode)
        local nx, ny, nz = getWorldTranslation(dischargeNode.node)
        local terrainY = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, nx, 0, nz)
        discharge = { left = x, forward = z, height = math.max(0, ny - terrainY) }
    end
    -- hitch to the picker's wheel axle, along the picker
    local hitchToAxle = 0
    local inputJoint = implement.getActiveInputAttacherJoint and implement:getActiveInputAttacherJoint()
    if inputJoint then
        local _, _, hitchZ = localToLocal(inputJoint.node, implement.rootNode, 0, 0, 0)
        -- the axle: mean position of the wheels (the Degelman has no steeringAxle node, so the engine's
        -- steeringAxleNode is just the root component, Vehicle.lua:719-721)
        local sumZ, numWheels = 0, 0
        for _, wheel in ipairs(implement.getWheels and implement:getWheels() or {}) do
            local node = wheel.driveNode or wheel.repr
            if node then
                local _, _, z = localToLocal(node, implement.rootNode, 0, 0, 0)
                sumZ, numWheels = sumZ + z, numWheels + 1
            end
        end
        if numWheels > 0 then
            hitchToAxle = math.abs(hitchZ - sumZ / numWheels)
        elseif implement.steeringAxleNode then
            local x, y, z = getWorldTranslation(inputJoint.node)
            local _, _, dz = worldToLocal(implement.steeringAxleNode, x, y, z)
            hitchToAxle = math.abs(dz)
        end
    end
    local rig = {
        boxes = { tractorBox, box },
        -- the picker box turns about this point in the pathfinder's node check (picker heading)
        hitch = hitch,
        work = work,
        discharge = discharge,
        hitchToAxle = hitchToAxle,
        turningRadius = AIUtil.getTurningRadius(vehicle),
    }
    self:info('Rig: work area centre %.2f left, %.2f forward, %.2f wide; picker box front %.2f back %.2f left %.2f right %.2f; ' ..
            'tractor box front %.2f back %.2f; discharge %s; hitch %s; hitch to axle %.2f; turning radius %.1f',
            work.left, work.forward, work.width, box.front, box.back, box.left, box.right,
            tractorBox.front, tractorBox.back,
            discharge and string.format('%.2f left, %.2f forward, %.2f high', discharge.left, discharge.forward, discharge.height) or 'none',
            hitch and string.format('%.2f left, %.2f forward', hitch.left, hitch.forward) or 'not on the tractor',
            hitchToAxle, rig.turningRadius)
    return rig
end

------------------------------------------------------------------------------------------------------------------------
--- Discharge
------------------------------------------------------------------------------------------------------------------------

--- What the discharge monitor needs, read from the engine.
function RockPickerController:getDischargeObservation()
    local implement = self.implement
    if implement.getDischargeState == nil then
        -- a stone picker without Dischargeable: it never tips (the job has no dump sites then)
        return { fillLevel = self:getFillLevel(), isGround = false, isOff = true, isTipPastStart = false,
                 isTipClosed = true }
    end
    local state = implement:getDischargeState()
    local obs = {
        fillLevel = self:getFillLevel(),
        isGround = state == Dischargeable.DISCHARGE_STATE_GROUND,
        isOff = state == Dischargeable.DISCHARGE_STATE_OFF,
        isTipPastStart = true,
        isTipClosed = true,
    }
    local trailerSpec = implement.spec_trailer
    if trailerSpec then
        obs.isTipClosed = implement:getTipState() == Trailer.TIPSTATE_CLOSED
        local tipSide = trailerSpec.tipSides[trailerSpec.currentTipSideIndex or trailerSpec.preferedTipSideIndex]
        if tipSide and tipSide.animation and tipSide.animation.name then
            local startTipTime = tipSide.animation.startTipTime or 0
            obs.isTipPastStart = obs.isGround and trailerSpec.tipState ~= Trailer.TIPSTATE_CLOSED and
                    implement:getAnimationTime(tipSide.animation.name) >= startTipTime
        end
    end
    return obs
end

--- Switches the ground discharge on, if the engine allows it here.
---@return boolean true if the discharge state is GROUND now
function RockPickerController:startDischargeToGround()
    local implement = self.implement
    local dischargeNode = self:getDischargeNode()
    if not dischargeNode then
        return false
    end
    if implement:getDischargeState() == Dischargeable.DISCHARGE_STATE_GROUND then
        return true
    end
    if not implement:getCanDischargeToGround(dischargeNode) then
        self:debugSparse('Can not discharge to the ground here (yet)')
        return false
    end
    local trailerSpec = implement.spec_trailer
    if trailerSpec and trailerSpec.dischargeNodeIndexToTipSide then
        local tipSide = trailerSpec.dischargeNodeIndexToTipSide[dischargeNode.index]
        if tipSide ~= nil and implement.setPreferedTipSide then
            implement:setPreferedTipSide(tipSide.index)
        end
    end
    self:debug('Start discharging to the ground')
    implement:setDischargeState(Dischargeable.DISCHARGE_STATE_GROUND)
    return implement:getDischargeState() == Dischargeable.DISCHARGE_STATE_GROUND
end

function RockPickerController:stopDischarge()
    local implement = self.implement
    if implement.getDischargeState and implement:getDischargeState() ~= Dischargeable.DISCHARGE_STATE_OFF then
        self:debug('Stop discharging')
        implement:setDischargeState(Dischargeable.DISCHARGE_STATE_OFF)
    end
end

--- Can the land at the discharge node take the heap now (the engine's own checks)?
function RockPickerController:canDischargeHere()
    local implement = self.implement
    local dischargeNode = self:getDischargeNode()
    return dischargeNode ~= nil and implement:getCanDischargeToLand(dischargeNode) and
            implement:getCanDischargeAtPosition(dischargeNode)
end

function RockPickerController:onFinished()
    self:stopDischarge()
end

function RockPickerController:delete()
    self:stopDischarge()
end
