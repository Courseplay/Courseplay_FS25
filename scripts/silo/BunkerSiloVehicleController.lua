--- Controls a driver in the bunker silo. 
---@class CpBunkerSiloVehicleController
CpBunkerSiloVehicleController = CpObject()
CpBunkerSiloVehicleController.WALL_OFFSET = 0.5
function CpBunkerSiloVehicleController:init(silo, vehicle, driveStrategy, directionNode)
	self.debugChannel = CpDebug.DBG_SILO
	
	---@type CpBunkerSilo
	self.silo = silo
	self.vehicle = vehicle
	self.driveStrategy = driveStrategy
	self.directionNode = directionNode
	self.isInverted = false

	local sx, sz = self.silo:getStartPosition()
	local hx, hz = self.silo:getHeightPosition()

	local _, _, dsz = worldToLocal(directionNode, sx, 0, sz)
	local _, _, dhz = worldToLocal(directionNode, hx, 0, hz)

	if self.silo.siloMode == CpBunkerSilo.SIDE_MODES.ONE_SIDED_INVERTED then
		self.isInverted = true
	elseif self.silo.siloMode ~= CpBunkerSilo.SIDE_MODES.ONE_SIDED then
		if dsz > 0 and dhz > 0 then 
			self:debug("Start distance: dsz: %.2f, dhz: %.2f", dsz, dhz)
			--- In front of the silo
			--[[
					hx
				|	|
				wx	sx
				  
				  ^
				  |
			]]
			if dsz > dhz then 
				self:debug("Silo needs to be inverted.")
				self.isInverted = true
			end
		elseif dsz > 0 and dhz < 0 then 
			self:debug("Start distance: dsz: %.2f, dhz: %.2f", dsz, dhz)
			--- Is in the silo but in the wrong direction.
			--[[
					hx
				| |	|
				| v	|
				wx	sx  
			]]
			self.isInverted = true
		elseif dsz < 0 and dhz > 0 then 
			self:debug("Start distance: dsz: %.2f, dhz: %.2f", dsz, dhz)
			--- Is in the silo and in the correct direction.
			--[[
					hx
				| ^	|
				| |	|
				wx	sx  
			]]
		elseif dsz < 0 and dhz < 0 then 
			self:debug("Start distance: dsz: %.2f, dhz: %.2f", dsz, dhz)
			--- Exited the silo
			--[[
			  ^
			  |
				hx
			| 	|
			| 	|
			wx	sx  
			]]
			if dsz < dhz then 
				self:debug("Silo needs to be inverted.")
				self.isInverted = true
			end
		end
	end
end

function CpBunkerSiloVehicleController:delete()
	
end

--- Gets the direction into the silo
--- Automatically adjust for the vehicle start position,
--- as a silo might be inverted depending on the vehicle starting point.
function CpBunkerSiloVehicleController:getDriveIntoDirection()
	local dirX, dirZ = self.silo:getLengthDirection()
	if self.isInverted then 
		dirX, dirZ = -dirX, -dirZ
	end
	return dirX, dirZ
end

--- Gets the drive data for the drive strategy.
---@param width number
---@return {x : number, z : number} start position 
---@return {dx : number, dz : number} end position 
function CpBunkerSiloVehicleController:getTarget(width)
	
	local widthCount, siloWidth = 0, self.silo:getWidth()
	widthCount = math.ceil(siloWidth/width)
	local unitWidth = siloWidth/widthCount
	self:debug('Bunker width: %.1f, working width: %.1f (passed in), unit width: %.1f', siloWidth, width, unitWidth)
	self:generateMaps(width, unitWidth, widthCount)

	local targetLine = self:getNextLine(widthCount, width)
    self.activeMaterialLine = targetLine
    if not targetLine then return nil, nil end
	self:debug("target line: %d", targetLine)

	local x, z, dx, dz = self:getPositionsForLine(targetLine, width, widthCount, unitWidth)
	self.lastLine = targetLine
	self.drivingTarget = {{x, z}, {dx, dz}}
	return {x, z}, {dx, dz}	
end

-- Select once at the end of a push without replacing its still-active target.
-- Selection counters advance now; applying the plan must not measure/select again.
function CpBunkerSiloVehicleController:planNextTarget(width)
    local previousTarget, previousLine, previousActive = self.drivingTarget, self.lastLine, self.activeMaterialLine
    local startPos, endPos = self:getTarget(width)
    local plan = startPos and {startPos=startPos, endPos=endPos, line=self.lastLine, width=width} or nil
    self.drivingTarget, self.lastLine, self.activeMaterialLine = previousTarget, previousLine, previousActive
    return plan
end

function CpBunkerSiloVehicleController:applyPlannedTarget(plan)
    self.drivingTarget = {plan.startPos, plan.endPos}
    self.lastLine, self.activeMaterialLine = plan.line, plan.line
    return plan.startPos, plan.endPos
end

--- Gets the last generated target.
function CpBunkerSiloVehicleController:getLastTarget()
	return unpack(self.drivingTarget)
end

--- Gets a lane to drive into the silo from.
---@param line number target line in the bunker silo
---@param width number correct width of a single line
---@param widthCount number total number of lines
---@param unitWidth number 
---@return number x start point
---@return number z start point
---@return number dx end point
---@return number dz end point
function CpBunkerSiloVehicleController:getPositionsForLine(line, width, widthCount, unitWidth)
	local x, z
	local sx, sz = self.silo:getStartPosition()
	local dirXWidth, dirZWidth = self.silo:getWidthDirection()
	local dirXLength, dirZLength = self.silo:getLengthDirection()
	local siloWidth = self.silo:getWidth()
	local siloLength = self.silo:getLength()
	if line == 1 then
		x = sx + dirXWidth * (width/2 + self.WALL_OFFSET)
		z = sz + dirZWidth * (width/2 + self.WALL_OFFSET)
	elseif line == widthCount then 
		x = sx + dirXWidth * (siloWidth - width/2 - self.WALL_OFFSET)
		z = sz + dirZWidth * (siloWidth - width/2 - self.WALL_OFFSET)
	else
		x = sx + dirXWidth * (line * unitWidth - unitWidth/2)
		z = sz + dirZWidth * (line * unitWidth - unitWidth/2)
	end

	local dx = x + dirXLength * siloLength
	local dz = z + dirZLength * siloLength

	if self.isInverted then 
		x, z, dx, dz = dx, dz, x, z
	end
	return x, z, dx, dz
end

--- Gets the next line to drive.
function CpBunkerSiloVehicleController:getNextLine(numLines, width)
	return 1
end

--- Gets the first line relative to the vehicle position
---@param numLines any
---@param width any
---@return unknown
function CpBunkerSiloVehicleController:getFirstLineApproach(numLines, width)
	local sx, sz = self.silo:getStartPosition()
	local hx, hz = self.silo:getHeightPosition()
	if self.isInverted then 
		sx, sz, hx, hz = hx, hz, sx, sz
	end

	local dsx, _, _ = worldToLocal(self.directionNode, sx, 0, sz)
	local dhx, _, _ = worldToLocal(self.directionNode, hx, 0, hz)
	local line = 1
	if dsx > 0 then 
		line = MathUtil.round(dsx / width)
	elseif dhx > 0 then
		line = MathUtil.round(dhx / width)
	end
	return CpMathUtil.clamp(line, 1, numLines)
end


function CpBunkerSiloVehicleController:debug(...)
	CpUtil.debugVehicle(self.debugChannel, self.vehicle,  ...)	
end

--- Tells the driver, that the bunker silo was deleted.
function CpBunkerSiloVehicleController:setBunkerSiloInvalid()
	self.driveStrategy:stopSiloWasDeleted()
end

function CpBunkerSiloVehicleController:draw()
	if self:isDebugEnabled() then
		if self.map then
			for i, lineData in ipairs(self.map) do 
				local line = self.lineMap[i]
				local x, z, dx, dz = unpack(line)
				local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
				local dy = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, dx, 0, dz)
                if self.materialStats and i == self.activeMaterialLine then
                    drawDebugLine(x, y + 2, z, 0, 1, 0, dx, dy + 2, dz, 0, 1, 0)
                else
				drawDebugLine(x, y + 2, z, 1, 0, 1, dx, dy + 2, dz, 0, 1, 1)
                end
				local numRows = #lineData
				for j, data in ipairs(lineData) do
					local x1, z1, x2, z2, x3, z3 = unpack(data)
                    local r, g, b = 0.5, 0.5, j/numRows
                    if data.fillLevel ~= nil then
                        r, g, b = 0.1, 0.3, data.fillLevel > 0 and 1 or 0.15
                    end
					DebugUtil.drawDebugAreaRectangle(x1, y + 3, z1,
						x2, y + 3, z2,
						x3, y + 3, z3,
                        false, r, g, b, 0.2)
				end
			end
		end
	end
end

function CpBunkerSiloVehicleController:isDebugEnabled()
	return CpDebug:isChannelActive(self.debugChannel, self.vehicle)
end

--- Is the end of the silo reached.
---@param node number
---@param margin number
---@return boolean end reached?
---@return number distance to the end 
function CpBunkerSiloVehicleController:isEndReached(node, margin)
	if self.drivingTarget then
		local x, _, z = localToWorld(node, 0, 0, margin)
		local dx, dz = unpack(self.drivingTarget[2])
		local dist = MathUtil.vector2Length(x - dx, z - dz)
		return not self.silo:isPointInSilo(x, z) and dist < 5, CpMathUtil.clamp(2 * dist, 5, math.huge)
	end
	return false, math.huge
end

--- Check if the drive target direction is within 45Ã‚Â° relative to the given node.
--- @param node number
--- @return boolean
function CpBunkerSiloVehicleController:isSameDirection(node)
	if not self.drivingTarget then
		return false
	end
	local dx, dz = unpack(self.drivingTarget[2])
	local x, _, z = localToWorld(node, 0, 0, 0)
	return math.abs(MathUtil.getYRotationFromDirection(x - dx, z - dz)) < math.pi/2
end

--- Generates a silo map with lines and a map with rectangle tiles.
---@param width number
---@param unitWidth number
---@param widthCount number
function CpBunkerSiloVehicleController:generateMaps(width, unitWidth, widthCount)
	self.lineMap = {}
	self.map = {}
	local x, z, dx, dz
	local x1, z1, x2, z2, x3, z3
    local cellLength = self:getRasterCellLength(unitWidth)
	local lengthCount = math.max(1, math.ceil(self.silo:getLength() / cellLength))
	local unitLength = self.silo:getLength() / lengthCount
    local layout = string.format('%d:%d:%.4f:%.4f:%s', widthCount, lengthCount, unitWidth, unitLength, tostring(self.isInverted))
    if self.materialLayout ~= layout then
        self.materialLayout = layout
        self.loadingFailures, self.loadingAttempt = {}, nil
        self.materialPass, self.sweepLine, self.sweepDirection = 0, nil, nil
        self.repeatLine, self.repeatCount = nil, 0
    end
	local lenDirX, lenDirZ = self.silo:getLengthDirection()
	local widthDirX, widthDirZ = self.silo:getWidthDirection()
	local sx, sz = self.silo:getStartPosition()
	for i = 1, widthCount do 
		x, z, dx, dz = self:getPositionsForLine(i, width, 
			widthCount, unitWidth)
		table.insert(self.lineMap, {x, z, dx, dz})
		self.map[i] = {}
		for j=0, lengthCount - 1 do 
			x1 = sx + j * lenDirX * unitLength + (i - 1) * widthDirX * unitWidth
			z1 = sz + j * lenDirZ * unitLength + (i - 1) * widthDirZ * unitWidth
			x2, z2 = x1 + widthDirX * unitWidth,  z1 + widthDirZ * unitWidth
			x3, z3 = x1 + lenDirX   * unitLength, z1 + lenDirZ * unitLength
			table.insert(self.map[i], {x1, z1, x2, z2, x3, z3})
		end
	end
end


-- Sampling resolution is independent of working width, but bounded on long silos.
function CpBunkerSiloVehicleController:getRasterCellLength(unitWidth)
    return unitWidth
end

function CpBunkerSiloVehicleController:getFineRasterCellLength(unitWidth)
    return math.max(math.min(2, unitWidth), self.silo:getLength() / 128)
end

-- Read each cell once per lane selection, never in the per-frame drive loop.
-- Native map coordinates stay unchanged; depth weighting follows the entry side.
function CpBunkerSiloVehicleController:scanMaterialMap()
    local stats = {}
    if not self.vehicle.isServer then return stats end
    for line, cells in ipairs(self.map or {}) do
        local item = {total=0, frontWeighted=0}
        local count = #cells
        for row, cell in ipairs(cells) do
            local ft = DensityMapHeightUtil.getFillTypeAtArea(unpack(cell))
            local liters = ft and ft ~= 0 and DensityMapHeightUtil.getFillLevelAtArea(ft, unpack(cell)) or 0
            if type(liters) ~= 'number' or liters ~= liters or liters < 0 or liters == math.huge then liters = 0 end
            cell.fillLevel, cell.fillType = liters, ft
            local depth = (row - 0.5) / count
            if self.isInverted then depth = 1 - depth end
            item.total = item.total + liters
            item.frontWeighted = item.frontWeighted + liters * (4 - 3 * depth)
            if liters > 0 and (not item.firstDepth or depth < item.firstDepth) then
                item.firstDepth, item.firstRow = depth, row
            end
        end
        stats[line] = item
        self:debug('Silo material: lane=%d liters=%.1f frontScore=%.1f firstDepth=%.2f',
            line, item.total, item.frontWeighted, item.firstDepth or -1)
    end
    self.materialStats = stats
    return stats
end

--- Silo controller for a Bunker silo leveler driver.
--- Handles the bunker silo lines and the automatic 
--- selection of the next line for a new approach.
---@class CpBunkerSiloLevelerController : CpBunkerSiloVehicleController
CpBunkerSiloLevelerController = CpObject(CpBunkerSiloVehicleController)
CpBunkerSiloLevelerController.LAST_DIRECTIONS = {
	LEFT = 0,
	RIGHT = 1
}
function CpBunkerSiloLevelerController:init(silo, vehicle, driveStrategy, directionNode)
	CpBunkerSiloVehicleController.init(self, silo, vehicle, 
		driveStrategy, directionNode)
	self.lastLine = nil
	self.currentTarget = nil
	self.lastDirection = self.LAST_DIRECTIONS.LEFT
end


function CpBunkerSiloLevelerController:hasNearbyUnloader()
	return self.silo:hasNearbyUnloader(self.vehicle)
end

function CpBunkerSiloLevelerController:isWaitingForUnloaders()
	return self.driveStrategy:isWaitingForUnloaders()
end

function CpBunkerSiloLevelerController:isWaitingAtParkPosition()
	return self.driveStrategy:isWaitingAtParkPosition()
end

--- Gets the next line to drive.
---@param numLines number
---@param width number
---@return number new line to drive on
function CpBunkerSiloLevelerController:getNextSequentialLine(numLines, width)
	if self.lastLine == nil then 
		return self:getFirstLineApproach(numLines, width)
	end
	local nextLine, nextDirection
	if self.lastDirection == self.LAST_DIRECTIONS.LEFT then 
		--- 4-3-2-1
		if self.lastLine <= 1 then
			nextLine = math.min(self.lastLine + 1, numLines)
			nextDirection = self.LAST_DIRECTIONS.RIGHT
		else 
			nextLine = self.lastLine - 1
			nextDirection = self.LAST_DIRECTIONS.LEFT
		end
	else
		--- 2-3-4-5
		if self.lastLine >= numLines then
			nextLine = math.max(self.lastLine - 1, 1)
			nextDirection = self.LAST_DIRECTIONS.LEFT
		else 
			nextLine = self.lastLine + 1
			nextDirection = self.LAST_DIRECTIONS.RIGHT
		end
	end
	self.lastDirection = nextDirection
	return nextLine
end


function CpBunkerSiloLevelerController:getRasterCellLength(unitWidth)
    return self.driveStrategy.leveler and self:getFineRasterCellLength(unitWidth) or unitWidth
end

function CpBunkerSiloLevelerController:getCoverageLine(numLines, width)
    if not self.sweepLine then
        -- Begin at the nearer edge, then sweep the entire width before turning
        -- back. Starting in the middle delays the opposite edge unnecessarily.
        local unitWidth = self.silo:getWidth()/numLines
        local lx, lz = self:getPositionsForLine(1, width, numLines, unitWidth)
        local rx, rz = self:getPositionsForLine(numLines, width, numLines, unitWidth)
        local x, _, z = getWorldTranslation(self.directionNode)
        local startLeft = (x-lx)^2+(z-lz)^2 <= (x-rx)^2+(z-rz)^2
        self.sweepLine = startLeft and 1 or numLines
        self.sweepDirection = startLeft and self.LAST_DIRECTIONS.RIGHT or self.LAST_DIRECTIONS.LEFT
        self:debug('Silo coverage: starting at edge lane=%d of %d', self.sweepLine, numLines)
        return self.sweepLine
    end
    local previousLine, previousDirection = self.lastLine, self.lastDirection
    self.lastLine, self.lastDirection = self.sweepLine, self.sweepDirection
    local line = self:getNextSequentialLine(numLines, width)
    self.sweepLine, self.sweepDirection = line, self.lastDirection
    self.lastLine, self.lastDirection = previousLine, previousDirection
    return line
end
function CpBunkerSiloLevelerController:getNextLine(numLines, width)
    local strategy=self.driveStrategy
    local paired=strategy.siloWorkGroup and strategy.siloWorkGroup.shared
    if not strategy.leveler then
        if not paired then return self:getNextSequentialLine(numLines,width) end
        local previousLine,previousDirection=self.lastLine,self.lastDirection
        for _=1,2*numLines do
            local line=self:getNextSequentialLine(numLines,width)
            if CpSiloWorkCoordinator.laneAllowed(strategy,line,numLines) then
                self.lastLine=previousLine
                CpSiloWorkCoordinator.reserve(strategy,line,numLines)
                return line
            end
            self.lastLine=line
        end
        self.lastLine,self.lastDirection=previousLine,previousDirection
        return nil
    end
    local stats = self:scanMaterialMap()
    local available=false
    for line=1,numLines do
        if CpSiloWorkCoordinator.laneAllowed(strategy,line,numLines) then available=true;break end
    end
    if not available then return nil end
    self.materialPass = (self.materialPass or 0) + 1
    -- One shared consecutive-pass budget, irrespective of selection reason.
    -- Short recovery moves reuse their course and never select a new target.
    -- A single-lane bunker has no alternative, so must remain usable.
    local excluded = numLines > 1 and (self.repeatCount or 0) >= 3 and self.repeatLine or nil
    local best, score
    for line, item in ipairs(stats) do
        if line ~= excluded and CpSiloWorkCoordinator.laneAllowed(strategy,line,numLines) and item.total > 0 and (not score or item.frontWeighted > score or
                (item.frontWeighted == score and math.abs(line-(self.lastLine or line)) < math.abs(best-(self.lastLine or best)))) then
            best, score = line, item.frontWeighted
        end
    end
    local reason = 'front-priority'
    if self.materialPass % 3 == 0 or not best then
        local previousSweep,previousDirection=self.sweepLine,self.sweepDirection
        best=nil
        for _=1,2*numLines do
            local line=self:getCoverageLine(numLines,width)
            if line~=excluded and CpSiloWorkCoordinator.laneAllowed(strategy,line,numLines) then best=line;break end
        end
        if not best then
            self.sweepLine,self.sweepDirection=previousSweep,previousDirection
            self.materialPass=self.materialPass-1
            return nil
        end
        -- Advance the coverage cursor past the capped lane rather than using
        -- priority here: low-volume lanes must still get their regular pass.
        reason = 'coverage'
    end
    self.repeatCount = best == self.repeatLine and (self.repeatCount or 0)+1 or 1
    self.repeatLine = best
    self:debug('Silo material: pushing lane=%d reason=%s pass=%d consecutive=%d/3 excluded=%s',
        best, reason, self.materialPass, self.repeatCount, tostring(excluded))
    CpSiloWorkCoordinator.reserve(strategy,best,numLines)
    return best
end

function CpBunkerSiloLevelerController:draw()
	CpBunkerSiloVehicleController.draw(self)
	if self:isDebugEnabled() then
		self.silo:drawDebug()
		self.silo:drawUnloaderArea()
		if CpUtil.getCurrentVehicle() == self.vehicle then
			local debugData = self.silo:getDebugData()
			table.insert(debugData, 1, {
				name = "is waiting", value = self:isWaitingAtParkPosition()
			})
			DebugUtil.renderTable(0.4, 0.4, 0.018, debugData, 0)
		end
	end
end

--- Controls the driving lines into the silo,
--- based on the fill level in the lines.
---@class CpBunkerSiloLoaderController : CpBunkerSiloVehicleController
CpBunkerSiloLoaderController = CpObject(CpBunkerSiloVehicleController)

function CpBunkerSiloLoaderController:init(silo, vehicle, driveStrategy)
	CpBunkerSiloVehicleController.init(self, silo, vehicle, 
		driveStrategy, vehicle:getAIDirectionNode())

	local sx, sz = self.silo:getStartPosition()
	local hx, hz = self.silo:getHeightPosition()
	local dx, _, dz = getWorldTranslation(vehicle:getAIDirectionNode())
	self.isInverted = false
	
	if MathUtil.vector2Length(sx-dx, sz-dz) < MathUtil.vector2Length(hx-dx, hz-dz) then
		if self.silo.siloMode == CpBunkerSilo.SIDE_MODES.ONE_SIDED_INVERTED then 
			self.isInverted = true
		end
	else
		self.isInverted = true
		if self.silo.siloMode == CpBunkerSilo.SIDE_MODES.ONE_SIDED then 
			self.isInverted = false
		end
	end

end


function CpBunkerSiloLoaderController:usesMaterialPriority()
    return self.driveStrategy.is_a and self.driveStrategy:is_a(AIDriveStrategyShovelSiloLoader)
end

function CpBunkerSiloLoaderController:getRasterCellLength(unitWidth)
    return self:usesMaterialPriority() and self:getFineRasterCellLength(unitWidth) or unitWidth
end

function CpBunkerSiloLoaderController:getLineWithTheMostFillLevel(width)
    if not self:usesMaterialPriority() then return self:getLegacyLineWithTheMostFillLevel(width) end
    local stats = self:scanMaterialMap()
    local best, most
    self.loadingFailures = self.loadingFailures or {}
    self.bestLoadTarget = nil
    for line, item in ipairs(stats) do
        local failure = self.loadingFailures[line]
        if failure and failure.fillLevel and math.abs(item.total-failure.fillLevel) > math.max(10, failure.fillLevel*0.05) then
            self.loadingFailures[line], failure = nil, nil
        end
        local deferred = failure and failure.untilTime and failure.untilTime > g_time
        if item.total > 0 and not deferred and (not most or item.total > most) then best, most = line, item.total end
    end
    if best then
        self.bestLoadTarget = self.map[best][stats[best].firstRow]
        self:debug('Silo material: loading lane=%d reason=total-volume liters=%.1f', best, most)
    else
        self:debug('Silo material: no eligible loading lane; waiting before rescan')
    end
    return best
end

function CpBunkerSiloLoaderController:beginLoadingAttempt(fillPercent)
    self.loadingAttempt = {line=self.lastLine, start=fillPercent, peak=fillPercent, entered=false}
end

function CpBunkerSiloLoaderController:recordLoadingProgress(fillPercent, inSilo)
    local attempt = self.loadingAttempt
    if attempt then
        attempt.peak = math.max(attempt.peak, fillPercent)
        attempt.entered = attempt.entered or inSilo
    end
end

function CpBunkerSiloLoaderController:finishLoadingAttempt(fillPercent, inSilo)
    self:recordLoadingProgress(fillPercent, inSilo)
    local attempt = self.loadingAttempt
    self.loadingAttempt = nil
    if not attempt or not attempt.line then return end
    self.loadingFailures = self.loadingFailures or {}
    if attempt.peak - attempt.start > 0.01 then
        self.loadingFailures[attempt.line] = nil
    elseif attempt.entered then
        local failure = self.loadingFailures[attempt.line] or {count=0}
        failure.count = failure.count + 1
        if failure.count >= 2 then
            failure.untilTime = g_time + 30000
            failure.fillLevel = self.materialStats and self.materialStats[attempt.line].total or 0
        end
        self.loadingFailures[attempt.line] = failure
        self:debug('Silo material: loading lane=%d no pickup, failures=%d deferred=%s',
            attempt.line, failure.count, tostring(failure.untilTime and failure.untilTime > g_time or false))
    end
end

function CpBunkerSiloLoaderController:isLastLoadingLaneDeferred()
    local failure = self.loadingFailures and self.loadingFailures[self.lastLine]
    return failure and failure.untilTime and failure.untilTime > g_time or false
end

--- Gets the next line with the most fill level.
---@param width number
---@return number next lane to take.
function CpBunkerSiloLoaderController:getLegacyLineWithTheMostFillLevel(width)
	local bestLine, mostFillLevel, fillType, fillLevel = 1, 0, nil, 0
	local numLengthTiles = #self.map[1]
	self.bestLoadTarget = nil
	local bestRow = math.huge
	local firstRow, lastRow, deltaRow = 1, numLengthTiles, 1
	if self.isInverted then 
		bestRow = 1
		firstRow, lastRow, deltaRow = numLengthTiles, 1, -1
	end
	for row = firstRow, lastRow, deltaRow do 
		for line, lineData in ipairs(self.map) do 
			local sx, sz, wx, wz, hx, hz = unpack(lineData[row])
			fillType = DensityMapHeightUtil.getFillTypeAtArea(sx, sz, wx, wz, hx, hz)
			if fillType and fillType ~= 0 then 
				fillLevel = DensityMapHeightUtil.getFillLevelAtArea(
					fillType, sx, sz, wx, wz, hx, hz)
				self:debug("Line(%d) and row(%d) has %.2f of %s", line, row, fillLevel, 
					g_fillTypeManager:getFillTypeByIndex(fillType).title)
				if fillLevel > mostFillLevel then
					--- Searches for the closest row with the most fill level 
					if self.isInverted then 
						if row >= bestRow then 
							self:debug("New best line %d with row %d", line, row)
							mostFillLevel = fillLevel
							bestLine = line
							bestRow = row
							fillType = fillType
							self.bestLoadTarget = {
								sx, sz, wx, wz, hx, hz
							}
						end
					elseif row <= bestRow then
						self:debug("New best line %d with row %d", line, row)
						mostFillLevel = fillLevel
						bestLine = line
						bestRow = row
						fillType = fillType
						self.bestLoadTarget = {
							sx, sz, wx, wz, hx, hz
						}
					end
				end
				
			end
		end
	end
	return bestLine
end

--- Gets the next line with the most fill level.
---@param numLines number
---@param width number
---@return number next lane to take.
function CpBunkerSiloLoaderController:getNextLine(numLines, width)
	return self:getLineWithTheMostFillLevel(width)
end


--- Is the end of the silo reached.
---@param node number
---@param margin number
---@return boolean end reached?
---@return number distance to the end 
function CpBunkerSiloLoaderController:isEndReached(node, margin)
	if self.drivingTarget then
		local dx, dz = unpack(self.drivingTarget[2])
		local _, _, zOffset = localToLocal(node, AIUtil.getDirectionNode(self.vehicle), 0, 0, 0)
		local _, _, z = worldToLocal(AIUtil.getDirectionNode(self.vehicle), dx, 0, dz)
		self:debug("Silo/heap end offset %.1f", z-zOffset)
		return z - zOffset < margin, CpMathUtil.clamp(z * 2, 5, math.huge)
	end
	return false, math.huge
end

function CpBunkerSiloLoaderController:draw()
	if self:isDebugEnabled() then
		if self.bestLoadTarget then
			local x1, z1, x2, z2, x3, z3 = unpack(self.bestLoadTarget)
			local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x1, 0, z1)
			DebugUtil.drawDebugAreaRectangle(x1, y + 3.5, z1, 
				x2, y + 3.5, z2, 
				x3, y + 3.5, z3,
				false, 0 , 1, 0)
			DebugUtil.drawDebugLine(x2, y + 3.5, z2, 
				x3, y + 3.5, z3, 
				0, 1, 0)
		end
	end
	CpBunkerSiloVehicleController.draw(self)
end

-- Server-local coordination shared by the two silo workers. No vehicle/network
-- references are serialized: native AI movement and info texts remain authoritative.
CpSiloWorkCoordinator = {}

function CpSiloWorkCoordinator.register(strategy)
    local silo = strategy.silo
    local group = silo.cpWorkGroup
    if not group then group={members={},width=strategy.settings.bunkerSiloWorkWidth:getValue()};silo.cpWorkGroup=group end
    if #group.members>=2 then return false, 'two workers already registered' end
    if #group.members>0 then
        local widest=strategy.settings.bunkerSiloWorkWidth:getValue()
        for _,member in ipairs(group.members) do widest=math.max(widest,member.settings.bunkerSiloWorkWidth:getValue())end
        local minimum=math.max(30,6*widest)
        if silo:getWidth()+.01<minimum then
            return false,string.format('silo too narrow for two workers: %.2fm, need %.2fm (30m / six work widths)',silo:getWidth(),minimum)
        end
    end
    -- A joining vehicle must wait outside while the old raster is still in use.
    if #group.members>0 and not CpSiloWorkCoordinator.isClear(strategy) then return false, 'second worker must start outside silo' end
    group.members[#group.members+1]=strategy
    strategy.siloWorkGroup=group
    if #group.members==2 then
        group.shared=true
        for _,s in ipairs(group.members) do
            s.workPhase=CpSiloWorkCoordinator.isClear(s) and 'outside' or 'working'
            s.pendingSiloTarget=nil
            local line=s.siloController.lastLine
            if line then s.workLane=line end
            if s.state==s.states.DRIVING_TURN or s.state==s.states.DRIVING_TO_SILO or
                    s.state==s.states.WAITING_FOR_PATHFINDER then
                group.maneuver=s;s.workPhase='entry'
            elseif s.state==s.states.DRIVING_OUT_OF_SILO or s.state==s.states.DRIVING_TO_PARK_POSITION then
                group.maneuver=s;s.workPhase='exit'
            end
        end
    end
    strategy:info('Silo team: registered worker %d/2, width %.2f',#group.members,group.width)
    return true
end

function CpSiloWorkCoordinator.unregister(strategy)
    local g=strategy.siloWorkGroup
    if not g then return end
    if g.maneuver==strategy then g.maneuver=nil end
    for i=#g.members,1,-1 do if g.members[i]==strategy then table.remove(g.members,i) end end
    strategy.siloWorkGroup=nil
    if #g.members==0 then strategy.silo.cpWorkGroup=nil end
end

function CpSiloWorkCoordinator.isClear(strategy)
    -- Include front/rear implement markers and both outer edges; release a lane
    -- only after the whole marked envelope has cleared the silo.
    local half=strategy.settings.bunkerSiloWorkWidth:getValue()/2
    local node=strategy.vehicle:getAIDirectionNode()
    for _,z in ipairs({strategy.frontMarkerDistance or 0,0,strategy.backMarkerDistance or 0}) do
        for _,x in ipairs({-half,0,half}) do
            local wx,_,wz=localToWorld(node,x,0,z)
            if strategy.silo:isPointInSilo(wx,wz) then return false end
        end
    end
    return true
end

function CpSiloWorkCoordinator.update(strategy)
    local g=strategy.siloWorkGroup
    if not g or not g.shared then return end
    local wanted=0
    for _,s in ipairs(g.members) do wanted=math.max(wanted,s.settings.bunkerSiloWorkWidth:getValue()) end
    g.pendingWidth=math.abs(wanted-g.width)>.001 and wanted or nil
    local allClear=not g.maneuver
    for _,s in ipairs(g.members) do
        if not CpSiloWorkCoordinator.isClear(s) or (s.workPhase~='outside' and s.workPhase~='park') then allClear=false end
    end
    if g.pendingWidth and allClear then
        g.width=g.pendingWidth;g.pendingWidth=nil
        for _,s in ipairs(g.members) do
            s.workLane=nil;s.pendingSiloTarget=nil;s.teamNextTurn=nil;s.teamActiveTurn=nil;s.teamCourseApproved=nil
            s:debug('Silo team: common raster width changed to %.2f',g.width)
        end
    end
    if strategy.workPhase=='entry' and
            strategy.state==strategy.states.DRIVING_INTO_SILO then
        -- The lane is reserved throughout the straight entry. Release the shared
        -- maneuver zone once both longitudinal markers are inside the silo.
        local inside=true
        for _,offset in ipairs({strategy.frontMarkerDistance or 0,strategy.backMarkerDistance or 0}) do
            local x,_,wz=localToWorld(strategy.vehicle:getAIDirectionNode(),0,0,offset)
            if not strategy.silo:isPointInSilo(x,wz) then inside=false end
        end
        if inside then
            if g.maneuver==strategy then g.maneuver=nil end
            strategy.workPhase='working';strategy.teamActiveTurn=nil;strategy.teamCourseApproved=nil
        end
    end
end

function CpSiloWorkCoordinator.request(strategy, action)
    local g=strategy.siloWorkGroup
    if not g or not g.shared then return true end
    if action=='exit' or action=='recovery' then
        -- Straight movement remains inside the reserved corridor, so it must
        -- neither stop a working partner nor wait for a distant entrance turn.
        -- The lane is retained until full exit; proximity sensors still brake
        -- for actual obstacles when the return reaches the maneuver area.
        if g.maneuver==strategy then g.maneuver=nil end
        strategy.teamActiveTurn=nil;strategy.teamCourseApproved=nil
        strategy.workPhase=action=='recovery' and 'working' or 'exit'
        return true
    end
    -- The original worker may have been started inside just before its partner
    -- joined. Let it finish one pass on the old raster, then meet outside.
    if action=='initial' and g.members[1]==strategy and not CpSiloWorkCoordinator.isClear(strategy) then
        if g.maneuver and g.maneuver~=strategy then return false end
        g.maneuver=strategy;strategy.workPhase='entry';return true
    end
    if not CpSiloWorkCoordinator.isClear(strategy) then return false end
    if action~='planTransition' and g.maneuver and g.maneuver~=strategy then return false end
    -- On reaching the outside boundary the preceding return reservation ends.
    if g.maneuver==strategy then g.maneuver=nil end
    strategy.workLane=nil;strategy.workPhase='outside'
    CpSiloWorkCoordinator.update(strategy)
    if g.pendingWidth then return false end
    for _,s in ipairs(g.members) do
        if s~=strategy then
            -- Opposite entrances require a later, more capable traffic solver.
            -- This prototype lets the existing worker finish before admitting it.
            if s.siloController.isInverted~=strategy.siloController.isInverted and s.workLane then return false end
            if not strategy.leveler and s.leveler and s.workPhase=='outside' and
                    s.state~=s.states.WAITING_AT_PARK_POSITION then return false end
            if strategy.leveler and s.leveler and s.workPhase=='outside' and
                    g.members[1]==s and s.state~=s.states.WAITING_AT_PARK_POSITION then return false end
        end
    end
    if action=='planTransition' then return true end
    g.maneuver=strategy;strategy.workPhase='entry'
    return true
end

function CpSiloWorkCoordinator.laneAllowed(strategy, line, count)
    local g=strategy.siloWorkGroup
    if not g or not g.shared then return true end
    -- Inversion swaps the longitudinal endpoints, not the lateral lane index.
    local canonical=line
    for _,s in ipairs(g.members) do
        if s~=strategy and s.workLane then
            if s.siloController.isInverted~=strategy.siloController.isInverted or math.abs(canonical-s.workLane)<=1 then return false end
        end
    end
    return true
end

function CpSiloWorkCoordinator.reserve(strategy, line, count)
    local g=strategy.siloWorkGroup
    if not g or not g.shared then return end
    strategy.workLane=line
    strategy:debug('Silo team: reserve lane=%d canonical=%d width=%.2f',line,strategy.workLane,g.width)
end

function CpSiloWorkCoordinator.pauseForPartner(strategy)
    local g=strategy.siloWorkGroup
    if not g or not g.shared or not g.maneuver or g.maneuver==strategy then return false end
    -- A partner's approach/turn only serializes other approaches/turns.
    -- Existing straight pushes, braking at a drop, returns and relief moves
    -- continue on their already reserved lane without global interruptions.
    local states=strategy.states
    if strategy.state==states.WAITING_FOR_SILO_PARTNER or
            (strategy.state==states.DRIVING_TURN and strategy.teamCourseApproved) then return false end
    return strategy.state~=states.DRIVING_INTO_SILO and
        strategy.state~=states.BRAKING_FOR_MATERIAL_DROP and
        strategy.state~=states.DRIVING_OUT_OF_SILO and
        strategy.state~=states.DRIVING_TEMPORARY_OUT_OF_SILO
end


-- Distance between two finite line segments in the horizontal plane. Corridor
-- radii include the actual work/vehicle width and 0.3m clearance per vehicle.
function CpSiloWorkCoordinator.segmentDistanceSquared(a,b,c,d)
    local function pointDistance(p,u,v)
        local dx,dz=v.x-u.x,v.z-u.z
        local den=dx*dx+dz*dz
        local t=den>0 and math.max(0,math.min(1,((p.x-u.x)*dx+(p.z-u.z)*dz)/den)) or 0
        return (p.x-u.x-t*dx)^2+(p.z-u.z-t*dz)^2
    end
    local function cross(u,v,w)return (v.x-u.x)*(w.z-u.z)-(v.z-u.z)*(w.x-u.x)end
    local abC,abD,cdA,cdB=cross(a,b,c),cross(a,b,d),cross(c,d,a),cross(c,d,b)
    if abC*abD<0 and cdA*cdB<0 then return 0 end
    return math.min(pointDistance(a,c,d),pointDistance(b,c,d),pointDistance(c,a,b),pointDistance(d,a,b))
end

function CpSiloWorkCoordinator.corridor(strategy,course,first,stationary)
    local node=strategy.vehicle:getAIDirectionNode()
    local x,_,z=getWorldTranslation(node)
    local points={{x=x,z=z}}
    if not stationary and course then
        for i=math.max(1,first or 1),course:getNumberOfWaypoints() do
            local px,_,pz=course:getWaypointPosition(i)
            points[#points+1]={x=px,z=pz}
        end
    end
    local segments={}
    for i=2,#points do segments[#segments+1]={points[i-1],points[i]} end
    -- Include the current front/rear envelope, not just the root's path; a
    -- crossing is not clear until the rear of the other vehicle has passed it.
    local ax,_,az=localToWorld(node,0,0,strategy.frontMarkerDistance or 0)
    local bx,_,bz=localToWorld(node,0,0,strategy.backMarkerDistance or 0)
    segments[#segments+1]={{x=ax,z=az},{x=bx,z=bz}}
    return segments
end

function CpSiloWorkCoordinator.canStartTurn(strategy,plan)
    local g=strategy.siloWorkGroup
    if not g or not g.shared then return true end
    local own=CpSiloWorkCoordinator.corridor(strategy,plan.turn,1)
    -- Also protect the straight entry following the turn. Joining its root to
    -- the current position would invent a diagonal, so use waypoint pairs only.
    for i=2,plan.into:getNumberOfWaypoints() do
        local ax,_,az=plan.into:getWaypointPosition(i-1)
        local bx,_,bz=plan.into:getWaypointPosition(i)
        own[#own+1]={{x=ax,z=az},{x=bx,z=bz}}
    end
    for _,other in ipairs(g.members) do
        if other~=strategy then
            local st=other.states
            local stationary=other.state==st.WAITING_FOR_SILO_PARTNER or other.state==st.WAITING_AT_PARK_POSITION or other.state==st.INITIAL
            if g.maneuver==other and other.state==st.INITIAL then return false,'partner preparing approach' end
            local ix=other.ppc and other.ppc:getRelevantWaypointIx() or 1
            local path=CpSiloWorkCoordinator.corridor(other,other.course,ix,stationary)
            if other.teamActiveTurn and other.state==st.DRIVING_TURN then
                local into=other.teamActiveTurn.into
                for i=2,into:getNumberOfWaypoints() do
                    local ax,_,az=into:getWaypointPosition(i-1);local bx,_,bz=into:getWaypointPosition(i)
                    path[#path+1]={{x=ax,z=az},{x=bx,z=bz}}
                end
            end
            local ownWidth=math.max(strategy.settings.bunkerSiloWorkWidth:getValue(),strategy.vehicle.size and strategy.vehicle.size.width or 0)
            local otherWidth=math.max(other.settings.bunkerSiloWorkWidth:getValue(),other.vehicle.size and other.vehicle.size.width or 0)
            local clearance=(ownWidth+otherWidth)/2+0.6
            for _,a in ipairs(own) do for _,c in ipairs(path) do
                if CpSiloWorkCoordinator.segmentDistanceSquared(a[1],a[2],c[1],c[2])<=clearance*clearance then
                    return false,'crossing partner path / envelope'
                end
            end end
        end
    end
    return true
end
