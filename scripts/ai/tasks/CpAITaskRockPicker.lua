
--- Rock picker task: runs the rock picker strategy on the server.
---@class CpAITaskRockPicker : CpAITask
CpAITaskRockPicker = CpObject(CpAITask)

function CpAITaskRockPicker:start()
	if self.isServer then
		self:debug("CP rock picker task started.")
		local strategy = AIDriveStrategyRockPicker(self, self.job)
		-- unfold and turn on through the AI events before the first state runs
		strategy:beginAIWorkStart()
		strategy:setAIVehicle(self.vehicle, self.job:getCpJobParameters())
		self.vehicle:startCpWithStrategy(strategy)
	end
	CpAITask.start(self)
end

function CpAITaskRockPicker:stop(wasJobStopped)
	if self.isServer then
		self:debug("CP rock picker task stopped.")
		self.vehicle:stopCpDriver(wasJobStopped)
	end
	CpAITask.stop(self)
end
