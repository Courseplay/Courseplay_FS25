CpAITaskStreetDrive=CpObject(CpAITask)
function CpAITaskStreetDrive:start()
    CpAITask.start(self)
    if not self.isServer then return end
    -- Rebuild on the server at task start; never trust a client-supplied route.
    local request,errorKey,details=self.job:getStreetRouteRequest()
    if not request then CpStreetDiagnostics.failure(self.vehicle,errorKey,details);self.vehicle:stopCurrentAIJob(AIMessageErrorUnknown.new());return end
    local strategy=AIDriveStrategyStreet(self,self.job)
    strategy.routeRequest=request
    strategy:setAIVehicle(self.vehicle,self.job:getCpJobParameters())
    self.vehicle:startCpWithStrategy(strategy)
end
function CpAITaskStreetDrive:stop(wasJobStopped)
    if self.isServer then self.vehicle:stopCpDriver(wasJobStopped) end
    CpAITask.stop(self,wasJobStopped)
end
