--- Rock picker job: picks the stones of one field with a stone picker and dumps them next to the field.
---@class CpAIJobRockPicker : CpAIJob
---@field selectedFieldPlot FieldPlot
CpAIJobRockPicker = CpObject(CpAIJob)
CpAIJobRockPicker.name = "ROCK_PICKER_CP"
CpAIJobRockPicker.jobName = "CP_job_rockPicker"

function CpAIJobRockPicker:init(isServer)
	CpAIJob.init(self, isServer)
	self.selectedFieldPlot = FieldPlot(true)
	self.selectedFieldPlot:setVisible(false)
	self.selectedFieldPlot:setBrightColor()
end

function CpAIJobRockPicker:setupTasks(isServer)
	CpAIJob.setupTasks(self, isServer)
	self.rockPickerTask = CpAITaskRockPicker(isServer, self)
	self:addTask(self.rockPickerTask)
end

function CpAIJobRockPicker:setupJobParameters()
	CpAIJob.setupJobParameters(self)
	self:setupCpJobParameters(CpRockPickerJobParameters(self))
end

function CpAIJobRockPicker:getIsAvailableForVehicle(vehicle, cpJobsAllowed)
	return CpAIJob.getIsAvailableForVehicle(self, vehicle, cpJobsAllowed) and
			vehicle.getCanStartCpRockPicker ~= nil and vehicle:getCanStartCpRockPicker()
end

function CpAIJobRockPicker:getCanStartJob()
	return self:getVehicle():cpGetFieldPolygon() ~= nil
end

---@param resetToVehiclePosition boolean|nil a start from the HUD or key (CpAIWorker:cpStartStopDriver), as the
--- fieldwork job: work the field the tractor is on, not the one of an earlier job
function CpAIJobRockPicker:applyCurrentState(vehicle, mission, farmId, isDirectStart, resetToVehiclePosition)
	-- CpAIJob fills an empty start position with the tractor's place; on the vehicle's own job (a HUD start) it
	-- would stay there and be taken for a finish marker by every later start
	local saved = resetToVehiclePosition and vehicle:getCpRockPickerJob()
	local noMarker = saved and saved.cpJobParameters.startPosition:getPosition() == nil
	CpAIJob.applyCurrentState(self, vehicle, mission, farmId, isDirectStart)
	self.cpJobParameters:validateSettings()

	self:copyFrom(vehicle:getCpRockPickerJob())
	if noMarker then
		self.cpJobParameters.startPosition:setPosition(nil, nil)
		self.cpJobParameters.startPosition.angle = nil
	end
	if resetToVehiclePosition then
		local x, _, z = getWorldTranslation(vehicle.rootNode)
		-- beside the field (stopped at a dump line) the field of the last job stays. The start position is the
		-- finish marker of the AI menu and is not moved.
		if self.cpJobParameters.fieldPosition:getPosition() == nil or CpFieldUtil.isOnField(x, z) then
			self.cpJobParameters.fieldPosition:setPosition(x, z)
		end
	end
	local x, z = self.cpJobParameters.fieldPosition:getPosition()
	-- no field position from the previous job, use the vehicle's current position
	if x == nil or z == nil then
		x, _, z = getWorldTranslation(vehicle.rootNode)
		self.cpJobParameters.fieldPosition:setPosition(x, z)
	end
end

function CpAIJobRockPicker:setValues()
	CpAIJob.setValues(self)
	local vehicle = self.vehicleParameter:getVehicle()
	self.rockPickerTask:setVehicle(vehicle)
end

--- Called when parameters change: stones on the map, then the field boundary.
function CpAIJobRockPicker:validate(farmId)
	local isValid, isRunning, errorMessage = CpAIJob.validate(self, farmId)
	if not isValid then
		return isValid, errorMessage
	end
	local stonesError = AIDriveStrategyRockPicker.getStonesError()
	if stonesError then
		return false, g_i18n:getText(stonesError)
	end
	local vehicle = self.vehicleParameter:getVehicle()
	if vehicle then
		vehicle:applyCpRockPickerJobParameters(self)
	end
	isValid, isRunning, errorMessage = self:detectFieldBoundary(isValid, errorMessage)
	-- if the field detection is still running, it's ok
	return isValid or isRunning, errorMessage
end

function CpAIJobRockPicker:onFieldBoundaryDetectionFinished(vehicle, fieldPolygon, islandPolygons)
	if fieldPolygon then
		self.selectedFieldPlot:setWaypoints(fieldPolygon)
		self.selectedFieldPlot:setVisible(true)
		self:callFieldBoundaryDetectionFinishedCallback(true)
	else
		self.selectedFieldPlot:setVisible(false)
		self:callFieldBoundaryDetectionFinishedCallback(false, 'CP_error_field_detection_failed')
	end
end

function CpAIJobRockPicker:draw(map, isOverviewMap)
	CpAIJob.draw(self, map, isOverviewMap)
	if not isOverviewMap then
		self.selectedFieldPlot:draw(map)
	end
end

--- Gets the additional task description shown.
function CpAIJobRockPicker:getDescription()
	local desc = CpAIJob.getDescription(self)
	local currentTask = self:getTaskByIndex(self.currentTaskIndex)
	if currentTask == self.driveToTask then
		desc = desc .. " - " .. g_i18n:getText("ai_taskDescriptionDriveToField")
	elseif currentTask == self.rockPickerTask then
		desc = desc .. " - " .. g_i18n:getText("CP_ai_taskDescriptionPicksRocks")
	end
	return desc
end
