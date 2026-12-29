--[[
This file is part of Courseplay (https://github.com/Courseplay/courseplay)
Copyright (C) 2019-2021 Peter Vaiko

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

--- Controls the leveler height and tilt.
---@class LevelerController : ImplementController
LevelerController = CpObject(ImplementController)
-- Fixed automatic working clearance, before the player's additive height offset.
LevelerController.workingClearance = 0.02
LevelerController.maxReliefHeight = 0.60

function LevelerController:init(vehicle, leveler)
    ImplementController.init(self, vehicle, leveler)
    self.levelerSpec = leveler.spec_leveler
	self.levelerNode = ImplementUtil.getLevelerNode(leveler).node
	self.attacherJointControlSpec = leveler.spec_attacherJointControl
	self.shieldHeightOffset = 0
	if self.attacherJointControlSpec == nil or self.attacherJointControlSpec.jointDesc == nil then 
		self:setupCylinderedHeight()
	end
end

function LevelerController:update(dt)
    if self:updateAutomaticHeight(dt) then return end
	if self.attacherJointControlSpec and self.attacherJointControlSpec.jointDesc ~= nil then 
		self:updateHeight(dt)	
	elseif self.levelerTool then 
		self:updateCylinderedHeight(dt)
	end
end

function LevelerController:getDriveData()
    local heightState = self.heightControl
    local maxSpeed
    if heightState and self.driveStrategy:isLevelerLoweringAllowed() then
        -- Wait for work height; otherwise retain the configured silo speed.
        if heightState.phase == 'PREPARE' or heightState.phase == 'PAUSED' then maxSpeed = 0
        elseif heightState.phase == 'TRACK' and math.abs(heightState.error or 0) > 0.4 then
            maxSpeed = 5
        end
        -- Otherwise use the configured silo speed, including the entrance approach.
    end
    return nil, nil, nil, maxSpeed
end

-- Intentional preparation must not trigger the silo's stuck/recovery timer.
function LevelerController:isWaitingForHeight()
    local state = self.heightControl
    return state ~= nil and self.driveStrategy:isLevelerLoweringAllowed() and
        (state.phase == 'PREPARE' or state.phase == 'PAUSED')
end

function LevelerController:getTargetTerrainHeight()
	local x, y, z = getWorldTranslation(self.levelerNode)
	local terrainHeight = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, y, z)
	--- Applies the setting offset, so the leveler is not directly on the ground.
	return terrainHeight + self.settings.levelerHeightOffset:getValue()
end

--- Used when a wheel loader or a snowcat is used.
--- Finds the correct cylindered axis.
function LevelerController:setupCylinderedHeight()
	self.levelerToolIx = nil
	self.armToolIx = nil
	self.levelerTool = nil
	self.armTool = nil
	self.levelerToolVehicle = nil
	self.armToolVehicle = nil
	for _, vehicle in ipairs(self.vehicle:getChildVehicles()) do
		if vehicle.spec_cylindered then
			local armMovingToolIx = g_vehicleConfigurations:get(vehicle, 'armMovingToolIx')
			local movingToolIx = g_vehicleConfigurations:get(vehicle, 'movingToolIx')
			if armMovingToolIx ~= nil and movingToolIx ~= nil then 
				self:debug("Selected moving tools form the vehicle configurations.")
				self.armToolIx = armMovingToolIx
				self.armTool = vehicle.spec_cylindered.movingTools[armMovingToolIx]
				self.armToolVehicle = vehicle
				self.levelerToolIx = movingToolIx
				self.levelerTool = vehicle.spec_cylindered.movingTools[movingToolIx]
				self.levelerToolVehicle = vehicle
				return
			end
			for i, tool in pairs(vehicle.spec_cylindered.movingTools) do
				if tool.controlGroupIndex ~= nil then 
					if tool.axis == "AXIS_FRONTLOADER_ARM" then 
						self.armToolIx = i
						self.armTool = tool
						self.armToolVehicle = vehicle
					elseif tool.axis == "AXIS_FRONTLOADER_TOOL" then 
						self.levelerToolIx = i
						self.levelerTool = tool
						self.levelerToolVehicle = vehicle
					end
				end
			end
		end
	end
end

--- Used when a wheel loader or a snowcat is used.
function LevelerController:updateCylinderedHeight(dt)
	local x, y, z = getWorldTranslation(self.levelerNode)
	local terrainHeight = self:getTargetTerrainHeight()
	local nx, ny, nz = localToWorld(self.levelerNode, 0, 0, 1)
	local nTerrainHeight = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, nx, ny, nz)
	local targetHeight = self:getTargetShieldHeight()

	if self.driveStrategy:isLevelerLoweringAllowed() then 
		self:updateShieldHeightOffset()
		self:setCylinderedLevelerRotation(dt, 30 * self.shieldHeightOffset)
		self:setCylinderedArmHeight(y, terrainHeight, targetHeight, targetHeight + 0.1)
	else 
		self:setCylinderedLevelerRotation(dt, 45)
		self:setCylinderedArmHeight(y, terrainHeight, 3, 4)
	end
end


--- Tilts the shield relative to a given angle.
function LevelerController:setCylinderedLevelerRotation(dt, offsetDeg)
	local curRot = {}
	curRot[1], curRot[2], curRot[3] = getRotation(self.levelerTool.node)
	local angle = curRot[self.levelerTool.rotationAxis]
	local dist = calcDistanceFrom(self.levelerTool.node, self.levelerNode)
	local _, dy, _ = localToWorld(self.levelerTool.node, 0, 0, 0)
	local dx, _, dz = localToWorld(self.levelerNode, 0, 0, 0)
	local _, ny, _ = worldToLocal(self.levelerTool.node, dx, dy, dz)
--	self:debug("dist: %.2f, ny: %.2f", dist, ny)
	local targetRot = math.asin(ny/dist) + math.rad(offsetDeg)
	if ny > 0 then 
		targetRot = -math.asin(-ny/dist) + math.rad(offsetDeg)
	end
--	self:debug("curRot: %.2f, targetRot: %.2f, offset: %.2f, rotMin: %.2f, rotMax: %.2f", 
--				angle, targetRot, math.rad(offsetDeg), self.levelerTool.rotMin, self.levelerTool.rotMax)

	return ImplementUtil.moveMovingToolToRotation(self.levelerToolVehicle, self.levelerTool, dt,
										 CpMathUtil.clamp(angle - targetRot, self.levelerTool.rotMin, self.levelerTool.rotMax))

end

--- Moves the arm position to achieve a given height from the ground.
function LevelerController:setCylinderedArmHeight(currentHeight, terrainHeight, min, max)
	local dir = -math.sign(currentHeight-terrainHeight - min)
	local diff = math.abs(currentHeight-terrainHeight - min)
	local isDirty = false
	if max and currentHeight-terrainHeight > max then 
		isDirty = true
	elseif min and currentHeight-terrainHeight < min then
		isDirty = true
	else 
		Cylindered.actionEventInput(self.armToolVehicle, "", 0, self.armToolIx, true)
	end
	if isDirty then 
		Cylindered.actionEventInput(self.armToolVehicle, "", dir * diff, self.armToolIx, true)
	end
	return isDirty
end

--- Updates leveler height and rotation.
function LevelerController:updateHeight(dt)
	local spec = self.attacherJointControlSpec
	local jointDesc = spec.jointDesc
	if self.driveStrategy:isLevelerLoweringAllowed() then 
		local x, y, z = getWorldTranslation(self.levelerNode)
		local terrainHeight = self:getTargetTerrainHeight()
		---target height of leveling, fill up is 0 by default
		local targetHeight = self:getTargetShieldHeight()

		self:updateShieldHeightOffset()
		--get the height difference that needs to be adjusted form the shield leveler node to the ground
		local heightDiff = terrainHeight+self.shieldHeightOffset+targetHeight-y

		--[[ In the long term it should be safer to calculate the new alpha directly,
				instead of adjusting the alpha by a constant.
				This is currently not working as the shield then tends to toggle between going up and down repeatedly.

		---Reference: AttacherJoints:calculateAttacherJointMoveUpperLowerAlpha(jointDesc, object)
		local dx, dy, dz = localToLocal(jointDesc.jointTransform, jointDesc.rootNode, 0, 0, 0)
		local delta = jointDesc.lowerDistanceToGround - dy
		local ax, ay, az = localToLocal(jointDesc.jointTransform, levelerNode, 0, heightDiff, 0)
		local hx, hy, hz = localToLocal(jointDesc.jointTransform, jointDesc.rootNode, ax, ay, az)
		local lowerDistanceToGround = hy + delta

		--calculate the target alpha
		local alpha = CpMathUtil.clamp((lowerDistanceToGround - jointDesc.upperDistanceToGround) / (jointDesc.lowerDistanceToGround - jointDesc.upperDistanceToGround), 0, 1)
		self:debug("lastCurAlpha: %.2f, nextAlpha: %.2f, heightDiff: %.2f", spec.lastHeightAlpha, alpha, heightDiff)
		self:debug("terrainHeight: %.2f, shieldHeight: %.2f, shieldHeightOffset: %.2f, targetHeight: %.2f", terrainHeight, y, self.shieldHeightOffset, targetHeight)

		]]--
	--	self:debug("heightDiff: %.2f, shieldHeightOffset: %.2f, targetHeight: %.2f", heightDiff, self.shieldHeightOffset, targetHeight)		
		local curAlpha = spec.heightController.moveAlpha 
		--For now we are only adjusting the shield height by a constant
		--heightDiff > -0.04 means we are under the target height, for example in fillUp modi below the ground offset by 0.04			
		if heightDiff > -0.04 then 
			spec.heightTargetAlpha = curAlpha - 0.05 
		--heightDiff < -0.12 means we are above the target height by 0.12, which also is used to minimize going up and down constantly  
		elseif heightDiff < -0.12 then
			spec.heightTargetAlpha = curAlpha + 0.05 
		else
		--shield is in valid height scope, so we stop all movement
			spec.heightTargetAlpha =-1
		end
		--TODO: maybe change the shield tilt angle relative to the shield height alpha

		--rotate shield to standing on ground position, should roughly be 90 degree to ground by default
		--tilt the shield relative to the additional shield height offset
		--added a factor of 2 to make sure the shield is getting tilted enough
		local targetAngle = math.min(spec.maxTiltAngle*self.shieldHeightOffset*2, spec.maxTiltAngle)
		self:controlShieldTilt(dt, jointDesc, spec.maxTiltAngle, targetAngle)		
	else 
		self.shieldHeightOffset = 0
		spec.heightTargetAlpha = jointDesc.upperAlpha
		--move shield to upperPosition and rotate it up
		self:controlShieldTilt(dt, jointDesc, spec.maxTiltAngle, spec.maxTiltAngle)			
	end
end

--- Controls the tilt of the shield, as giants doesn't have implement a function for tilting the shield smoothly
---@param dt number
---@param jointDesc table of the vehicle
---@param maxTiltAngle number max tilt angle
---@param targetAngle number target tilt angle
function LevelerController:controlShieldTilt(dt, jointDesc, maxTiltAngle, targetAngle)
	local curAngle = jointDesc.upperRotationOffset-jointDesc.upperRotationOffsetBackup
	local diff = curAngle - targetAngle + 0.0001
	local moveTime = diff / maxTiltAngle * jointDesc.moveTime
	local moveStep = dt / moveTime * diff
	if diff > 0 then
		moveStep = -moveStep
	end
	local newAngle = targetAngle + moveStep/10
	jointDesc.upperRotationOffset = jointDesc.upperRotationOffsetBackup - newAngle
	jointDesc.lowerRotationOffset = jointDesc.lowerRotationOffsetBackup - newAngle
end

--- TODO: Disabled for now!
--- If the driver is slower than 2 km/h, then move the shield slowly up (increase self.shieldHeightOffset)
function LevelerController:updateShieldHeightOffset()
	--- A small reduction to the offset, as the shield should be lifted after a only a bit silage.
	local smallOffsetReduction = 0.3
	--self.shieldHeightOffset = CpMathUtil.clamp(-self.levelerSpec.lastForce/self.levelerSpec.maxForce - smallOffsetReduction, 0, 1)
end

--- Is the shield full ?
---@return boolean shield is full
function LevelerController:isShieldFull()
	return self.implement:getFillUnitFreeCapacity(1) <= 0.01
end

--- Gets the shield fill level percentage.
---@return number fillLevelPercentage
function LevelerController:getShieldFillLevelPercentage()
	return self.implement:getFillUnitFillLevelPercentage(1)
end

--- Gets the target shield height, could be used for a possible LevelingAIDriver.
function LevelerController:getTargetShieldHeight()
	return 0
end

--- Overrides the player shield controls, while a cp driver is driving.
function LevelerController.actionEventAttacherJointControl(object, superFunc, ...)
	local rootVehicle = object:getRootVehicle()
	if rootVehicle and rootVehicle.getJob then
		local job = rootVehicle:getJob()
		if job and job.is_a and job:is_a(CpAIJobBunkerSilo) then 
			return
		end
	end
	superFunc(object, ...)
end
AttacherJointControl.actionEventAttacherJointControl = Utils.overwrittenFunction(AttacherJointControl.actionEventAttacherJointControl, LevelerController.actionEventAttacherJointControl)


-- Only the server-side silo pushing controller owns automatic shield movement.
-- Unsupported actuators retain the existing terrain-based fallback.
function LevelerController:setDriveStrategy(strategy)
    ImplementController.setDriveStrategy(self, strategy)
    if not self.vehicle.isServer or not strategy:is_a(AIDriveStrategyBunkerSilo) then return end
    local spec = self.attacherJointControlSpec
    if (spec and spec.jointDesc and spec.heightController and
            type(self.implement.controlAttacherJoint) == 'function') or
            (self.armTool and self.levelerTool) then
        self.heightControl = {phase = 'APPROACH'}
        self.vehicle.cpLevelerHeightDebug = nil
        self:debugHeight('Leveler height: automatic control, clearance %.2f m, maximum relief %.2f m',
            LevelerController.workingClearance, LevelerController.maxReliefHeight)
    else
        self:info('Leveler height: no supported height actuator; retaining terrain-based control')
    end
end

function LevelerController:debugHeight(format, ...)
    if CpDebug:isChannelActive(CpDebug.DBG_SILO, self.vehicle) then self:info(format, ...) end
end

function LevelerController:stopAutomaticHeight()
    if not self.heightControl then return end
    self.heightControl = nil
    self.vehicle.cpLevelerHeightDebug = nil
    if self.attacherJointControlSpec then self.attacherJointControlSpec.heightTargetAlpha = -1 end
    if self.armTool then Cylindered.actionEventInput(self.armToolVehicle, "", 0, self.armToolIx, true) end
end

function LevelerController:onFinished()
    self:stopAutomaticHeight()
end

function LevelerController:delete()
    self:stopAutomaticHeight()
    ImplementController.delete(self)
end

function LevelerController:updateAutomaticHeight(dt)
    local heightState = self.heightControl
    if not heightState or not self.vehicle.isServer then return false end
    local strategy = self.driveStrategy
    if strategy.isWaitingForSiloTraffic and (strategy:isWaitingForSiloTraffic() or CpSiloWorkCoordinator.pauseForPartner(strategy)) then
        local spec=self.attacherJointControlSpec
        if spec and spec.heightController then
            spec.heightTargetAlpha=-1;spec.nextHeightDampingUpdateTime=g_time+100
        elseif self.armTool then Cylindered.actionEventInput(self.armToolVehicle,"",0,self.armToolIx,true) end
        return true
    end
    if strategy.isBrakingForMaterialDrop and strategy:isBrakingForMaterialDrop() then
        -- Keep the current pose until the vehicle stops. Raising is done by the
        -- regular return transition, after braking, not while approaching the edge.
        local spec = self.attacherJointControlSpec
        if spec and spec.heightController then
            spec.heightTargetAlpha = -1
            spec.nextHeightDampingUpdateTime = g_time + 100
        elseif self.armTool then Cylindered.actionEventInput(self.armToolVehicle, "", 0, self.armToolIx, true) end
        return true
    end
    if not strategy:isLevelerLoweringAllowed() then
        -- Each push gets a fresh reference. Normal lifting/parking remains unchanged.
        heightState.target, heightState.startSurface, heightState.lastX, heightState.lastZ, heightState.distance = nil, nil, nil, nil, 0
        heightState.phase, heightState.prepareTime, heightState.settledTime = 'APPROACH', 0, 0
        heightState.error, heightState.phaseBeforePause, heightState.limitTime = nil, nil, 0
        heightState.relief, heightState.reliefActive, heightState.reliefCandidateTime = 0, false, 0
        self.vehicle.cpLevelerHeightDebug = nil
        return false
    end
    local spec = self.attacherJointControlSpec
    local jointControl = spec and spec.jointDesc and spec.heightController
    local function stop(reason)
        self.vehicle.cpLevelerHeightDebug = nil
        if reason and reason ~= 'blade outside entrance approach' then
            if heightState.phase ~= 'PAUSED' then heightState.phaseBeforePause = heightState.phase end
            heightState.phase = 'PAUSED'
        end
        if reason and (not heightState.nextWarning or g_time >= heightState.nextWarning) then
            self:debugHeight("Leveler height paused: %s", reason)
            heightState.nextWarning = g_time + 5000
        end
        if jointControl then
            spec.heightTargetAlpha = -1
            -- Do not let native auto-damping create a competing target while held.
            spec.nextHeightDampingUpdateTime = g_time + 100
        elseif self.armTool then Cylindered.actionEventInput(self.armToolVehicle, "", 0, self.armToolIx, true) end
    end
    if strategy.frozen or strategy:isBeingHeld() then stop();return true end
    if not DensityMapHeightUtil or not DensityMapHeightUtil.getHeightAtWorldPos then
        stop('material height API unavailable');return true
    end
    local x, y, z = getWorldTranslation(self.levelerNode)
    local node = self.vehicle:getAIDirectionNode()
    local dx, _, dz = localDirectionToWorld(node, 0, 0, strategy.ppc:isReversing() and -1 or 1)
    local length = math.sqrt(dx * dx + dz * dz)
    if length < 0.001 then stop('invalid drive direction');return true end
    dx, dz = dx / length, dz / length
    local floor = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, y, z)
    local inSilo = strategy.silo:isPointInSilo(x, z)
    local atEntrance = inSilo or strategy.silo:isPointInSilo(x + dx * 2, z + dz * 2) or
        strategy.silo:isPointInSilo(x + dx * 4, z + dz * 4)
    if not atEntrance then
        heightState.phase, heightState.target, heightState.startSurface = 'APPROACH', nil, nil
        heightState.phaseBeforePause = nil
        heightState.lastX, heightState.lastZ, heightState.distance = nil, nil, 0
        heightState.relief, heightState.reliefActive, heightState.reliefCandidateTime = 0, false, 0
        heightState.limitTime = 0
        stop('blade outside entrance approach');return true
    end
    local surfaceHere = DensityMapHeightUtil.getHeightAtWorldPos(x, y, z)
    if type(surfaceHere) ~= 'number' or surfaceHere ~= surfaceHere or math.abs(surfaceHere) == math.huge then
        stop('invalid height below blade');return true
    end
    local onMaterial = surfaceHere - floor > 0.10
    local step = heightState.lastX and math.sqrt((x-heightState.lastX)^2 + (z-heightState.lastZ)^2) or 0
    heightState.lastX, heightState.lastZ = x, z
    heightState.distance = (heightState.distance or 0) + math.min(step, 1)
    local seconds = math.min(math.max(dt or 0, 0), 100) / 1000
    -- Three support samples behind the blade reject a narrow ridge on either side.
    -- They remain the base reference. Front measurements may only add a bounded,
    -- rate-limited relief height; the blade must not simply follow a pile's top.
    local samples, heights = {}, {}
    for i = -1, 1 do
        local sx, sz = x - dx * 1.5 + dz * i * 0.6, z - dz * 1.5 - dx * i * 0.6
        if strategy.silo:isPointInSilo(sx, sz) then
            local ground = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, sx, y, sz)
            local surface = DensityMapHeightUtil.getHeightAtWorldPos(sx, y, sz)
            if type(surface) ~= 'number' or surface ~= surface or math.abs(surface) == math.huge then
                stop("invalid material height sample");return true
            end
            surface = math.max(ground, surface)
            table.insert(samples, {x=sx,y=surface,z=sz})
            table.insert(heights, surface)
        end
    end
    if #heights == 0 then
        -- At the entrance the rear probes may all be outside. The blade may
        -- itself still be on clear ground just before the bunker boundary.
        local surface = DensityMapHeightUtil.getHeightAtWorldPos(x, y, z)
        if type(surface) ~= 'number' or surface ~= surface or math.abs(surface) == math.huge then
            stop('invalid entrance height sample');return true
        end
        surface = math.max(floor, surface)
        table.insert(samples, {x=x,y=surface,z=z})
        table.insert(heights, surface)
    end
    table.sort(heights)
    local support = heights[math.ceil(#heights / 2)]
    local ax, az = x + dx * 2, z + dz * 2
    local aheadValid = strategy.silo:isPointInSilo(ax, az)
    local ahead = aheadValid and DensityMapHeightUtil.getHeightAtWorldPos(ax, y, az) or floor
    if type(ahead) ~= 'number' or ahead ~= ahead or math.abs(ahead) == math.huge then
        ahead, aheadValid = floor, false
    end
    local nearX, nearZ = x + dx * 0.75, z + dz * 0.75
    local nearValid = strategy.silo:isPointInSilo(nearX, nearZ)
    local near = nearValid and DensityMapHeightUtil.getHeightAtWorldPos(nearX, y, nearZ) or floor
    if type(near) ~= 'number' or near ~= near or math.abs(near) == math.huge then
        near, nearValid = floor, false
    end
    local offset = self.settings.levelerHeightOffset:getValue()
    heightState.startSurface = heightState.startSurface or support
    -- At most 15 percent rise along this push, plus 25 cm initial allowance.
    local raw = math.max(floor + LevelerController.workingClearance, math.min(support + LevelerController.workingClearance,
        heightState.startSurface + 0.25 + 0.15 * heightState.distance))
    if heightState.phase == 'PAUSED' then
        heightState.phase, heightState.phaseBeforePause = heightState.phaseBeforePause or 'APPROACH', nil
    end
    local baseHeight = raw
    local frontHeight = math.max(aheadValid and ahead or baseHeight, nearValid and near or baseHeight)
    local frontGap = math.max(0, frontHeight - baseHeight)
    local relief, reliefMode = self:updateReliefHeight(heightState, seconds, math.min(step, 1),
        frontGap, aheadValid or nearValid)
    -- Apply the player's correction after all automatic reference/relief limits.
    -- It must not change relief triggering or be counted a second time.
    raw = baseHeight + relief + offset
    if heightState.target and heightState.lastOffset ~= nil then
        heightState.target = heightState.target + offset - heightState.lastOffset
    end
    heightState.lastOffset = offset
    if not heightState.target then
        heightState.prepareTime, heightState.settledTime, heightState.limitTime = 0, 0, 0
        if onMaterial then
            -- Already standing on material: don't try to reach buried terrain.
            heightState.target, heightState.phase = y, 'TRACK'
            self:debugHeight('Leveler height: TRACK actual=%.2f; already on material, skipping ground preparation', y)
        else
            heightState.target, heightState.phase = floor + LevelerController.workingClearance + offset, 'PREPARE'
            self:debugHeight('Leveler height: PREPARE ground actual=%.2f target=%.2f inside=%s',
                y, heightState.target, tostring(inSilo))
        end
    elseif heightState.phase == 'TRACK' then
        local limit = (raw > heightState.target and 0.35 or 0.5) * seconds
        heightState.target = heightState.target + CpMathUtil.clamp(raw-heightState.target, -limit, limit)
        -- Do not keep commanding against an obsolete filtered target after a
        -- sudden height change. The actuator itself is separately rate-limited.
        heightState.target = CpMathUtil.clamp(heightState.target, raw - 0.15, raw + 0.15)
    end
    local error = heightState.target - y
    heightState.error = error
    if heightState.phase == 'PREPARE' and onMaterial then
        -- Braking can move the blade onto material after preparation has begun.
        -- End the terrain wait and let the normal surface/relief control take over.
        self:debugHeight('Leveler height: TRACK actual=%.2f; material reached during ground preparation', y)
        heightState.phase, heightState.target = 'TRACK', y
        error, heightState.error = 0, 0
    end
    if heightState.phase == 'PREPARE' then
        local atLowerStop = jointControl and error < -0.06 and
            spec.heightController.moveAlpha >= spec.jointDesc.lowerAlpha - 0.005
        if atLowerStop and self.vehicle:getLastSpeed() < 0.5 then
            heightState.limitTime = (heightState.limitTime or 0) + seconds
        else heightState.limitTime = 0 end
        if heightState.limitTime >= 0.5 then
            self:debugHeight('Leveler height: TRACK actual=%.2f target=%.2f; lower stop reached, using reachable height',
                y, heightState.target)
            heightState.phase, heightState.target = 'TRACK', y
            error, heightState.error = 0, 0
        end
    end
    if heightState.phase == 'PREPARE' then
        heightState.prepareTime = heightState.prepareTime + seconds
        if math.abs(error) <= 0.06 and self.vehicle:getLastSpeed() < 0.5 then
            heightState.settledTime = heightState.settledTime + seconds
            if heightState.settledTime >= 0.3 then
                heightState.phase = 'TRACK'
                self:debugHeight('Leveler height: TRACK actual=%.2f target=%.2f; work height reached', y, heightState.target)
            end
        else heightState.settledTime = 0 end
        if heightState.phase == 'PREPARE' and heightState.prepareTime >= 12 then
            self:info('Leveler height aborted: work height not reached after 12 s (actual=%.2f target=%.2f). Using terrain-based fallback.', y, heightState.target)
            self:stopAutomaticHeight()
            return false
        end
    end
    local maxCommand = heightState.phase == 'PREPARE' and 0.35 or 0.2
    local gain = 0.8
    if heightState.phase == 'PREPARE' and error < 0 then
        -- Lower promptly at the entrance; do not speed up raising or TRACK control.
        maxCommand, gain = 0.6, 2
    end
    local command = 0
    if math.abs(error) > 0.04 then command = CpMathUtil.clamp(error * gain, -maxCommand, maxCommand) end
    local alphaBefore, alphaRequested = -1, -1
    if jointControl then
        -- heightTargetAlpha uses a fixed native travel speed even for tiny
        -- target differences. Apply bounded increments via the native control API
        -- instead; it updates joint physics and the existing network dirty flags.
        if type(self.implement.controlAttacherJoint) ~= 'function' then
            stop('native height control unavailable');return true
        end
        alphaBefore = spec.heightController.moveAlpha
        alphaRequested = CpMathUtil.clamp(alphaBefore - command * seconds,
            spec.jointDesc.upperAlpha, spec.jointDesc.lowerAlpha)
        spec.heightTargetAlpha = -1
        spec.nextHeightDampingUpdateTime = g_time + 100
        if math.abs(alphaRequested - alphaBefore) > 0.000001 then
            self.implement:controlAttacherJoint(spec.heightController, alphaRequested, false)
        end
        if spec.maxTiltAngle and spec.maxTiltAngle > 0 then
            self:controlShieldTilt(dt, spec.jointDesc, spec.maxTiltAngle, 0)
        end
    elseif self.armTool and self.levelerTool then
        Cylindered.actionEventInput(self.armToolVehicle, "", command, self.armToolIx, true)
        self:setCylinderedLevelerRotation(dt, 0)
    else
        stop('no supported height actuator');return true
    end
    self.vehicle.cpLevelerHeightDebug = {x=x,y=y,z=z,target=heightState.target,raw=raw,floor=floor,
        samples=samples,ahead={x=ax,y=ahead,z=az},near={x=nearX,y=near,z=nearZ},
        layer=LevelerController.workingClearance,error=error,command=command,phase=heightState.phase,
        relief=relief,reliefMode=reliefMode,baseHeight=baseHeight + offset,frontGap=frontGap,offset=offset}
    if not heightState.nextLog or g_time >= heightState.nextLog then
        self:debugHeight('Leveler height: phase=%s layer=%.2f ground=%.2f support=%.2f ahead=%.2f actual=%.2f target=%.2f raw=%.2f error=%+.2f command=%+.3f travel=%.1f actuator=%s alpha=%.3f->%.3f relief=%.2f reliefMode=%s frontGap=%.2f base=%.2f near=%.2f frontValid=%s offset=%+.2f',
            heightState.phase,LevelerController.workingClearance,floor,support,ahead,y,heightState.target,raw,error,command,heightState.distance,jointControl and 'attacher' or 'cylindered',
            alphaBefore, alphaRequested, relief, reliefMode, frontGap, baseHeight + offset, near, tostring(aheadValid or nearValid), offset)
        heightState.nextLog = g_time + 1000
    end
    return true
end


-- Local relief for an abrupt material edge during automatic silo pushing.
-- Hysteresis and confirmation reject flicker. A fixed extra-height cap prevents
-- chasing the pile's crest; the original ground/support reference stays intact.
function LevelerController:updateReliefHeight(heightState, seconds, distance, frontGap, frontValid)
    if heightState.phase ~= 'TRACK' then
        heightState.relief, heightState.reliefActive, heightState.reliefCandidateTime = 0, false, 0
        return 0, 'OFF'
    end
    if not frontValid or frontGap < 0.20 then
        heightState.reliefActive, heightState.reliefCandidateTime = false, 0
    elseif not heightState.reliefActive then
        if frontGap > 0.45 then
            heightState.reliefCandidateTime = (heightState.reliefCandidateTime or 0) + seconds
            if heightState.reliefCandidateTime >= 0.25 then heightState.reliefActive = true end
        else heightState.reliefCandidateTime = 0 end
    end
    local current = heightState.relief or 0
    local wanted = heightState.reliefActive and CpMathUtil.clamp(frontGap - 0.25, 0, LevelerController.maxReliefHeight) or 0
    local mode
    if wanted > current then
        -- At driving speed limit the rise to 25 percent of distance travelled.
        -- When blocked, allow a slow stationary lift so the tractor can get moving.
        local rise = 0.12 * seconds
        if self.vehicle:getLastSpeed() >= 0.5 then rise = math.min(rise, 0.25 * distance) end
        current, mode = math.min(wanted, current + rise), 'RAISE'
    elseif wanted < current then
        current, mode = math.max(wanted, current - 0.05 * seconds), 'RETURN'
    else mode = current > 0 and 'HOLD' or 'OFF' end
    heightState.relief = CpMathUtil.clamp(current, 0, LevelerController.maxReliefHeight)
    return heightState.relief, mode
end
