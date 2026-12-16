CpStreetJobParameters=CpObject(CpJobParameters)
function CpStreetJobParameters:init(job)
    CpJobParameters.init(self,job,CpStreetJobParameters,'StreetJobParameterSetup.xml')
end
function CpStreetJobParameters:generateTargets(setting,lastValue)
    local values,texts={0},{g_i18n:getText('CP_street_noTarget')}
    if g_cpStreetNetwork then
        for _,id in ipairs(g_cpStreetNetwork:getIds()) do
            local n=g_cpStreetNetwork.nodes[id]
            if n.name then values[#values+1]=id;texts[#texts+1]=n.name end
        end
    end
    local selected=0
    for _,id in ipairs(values) do if id==lastValue then selected=id end end
    return values,texts,selected
end

CpAIJobStreet=CpObject(CpAIJob)
CpAIJobStreet.name='STREET_WORKER_CP'
CpAIJobStreet.jobName='CP_street_job'
function CpAIJobStreet:setupJobParameters()
    CpAIJob.setupJobParameters(self)
    self:setupCpJobParameters(CpStreetJobParameters(self))
end
function CpAIJobStreet:setupTasks(isServer)
    self.streetTask=CpAITaskStreetDrive(isServer,self);self:addTask(self.streetTask)
end
function CpAIJobStreet:getStartTaskIndex() return 1 end
function CpAIJobStreet:getIsLooping() return false end
function CpAIJobStreet:getCanStartJob() return CpStreetNetwork.isAvailable() end
function CpAIJobStreet:getIsAvailableForVehicle(vehicle,cpJobsAllowed)
    return cpJobsAllowed and CpStreetNetwork.isAvailable() and vehicle and vehicle.getCpStreetWorkerJob~=nil
end
function CpAIJobStreet:applyCurrentState(vehicle,mission,farmId,isDirectStart)
    CpAIJob.applyCurrentState(self,vehicle,mission,farmId,isDirectStart)
    local source=vehicle:getCpStreetWorkerJob()
    if source~=self then self:copyFrom(source) end
    self.cpJobParameters:validateSettings()
end
function CpAIJobStreet:setValues()
    self:resetTasks();self.streetTask:setVehicle(self:getVehicle())
end
--- Basic start validation is cheap; graph search runs once in the strategy,
--- not repeatedly in the GUI validator and job-start request.
function CpAIJobStreet:getStreetRouteRequest()
    local vehicle=self:getVehicle()
    if not CpStreetNetwork.isAvailable() or not vehicle or vehicle.isDeleted then return nil,'CP_street_singleplayer' end
    local goalId=self.cpJobParameters.target:getValue()
    local request={goalId=goalId,junctionRange=30,revision=g_cpStreetNetwork.revision}
    if not g_cpStreetNetwork.nodes[goalId] or not g_cpStreetNetwork.nodes[goalId].name then return nil,'CP_street_noTarget',request end
    request.x,_,request.z=getWorldTranslation(vehicle:getAIDirectionNode())
    request.dx,_,request.dz=localDirectionToWorld(vehicle:getAIDirectionNode(),0,0,1)
    request.startId,request.distance=g_cpStreetNetwork:nearest(request.x,request.z)
    request.radius=AIUtil.getTurningRadius(vehicle)
    if not request.startId or request.distance>g_cpStreetNetwork.MAX_ENTRY_DISTANCE+0.001 then return nil,'CP_street_nearStart',request end
    if request.startId==goalId then return nil,'CP_street_noRoute',request end
    if type(request.radius)~='number' or request.radius~=request.radius or request.radius<=0 or request.radius>=1000 then return nil,'CP_street_startFailed',request end
    return request
end
function CpAIJobStreet:validate(farmId)
    local valid,message=CpAIJob.validate(self,farmId)
    if not valid then return false,message end
    local request,errorKey,details=self:getStreetRouteRequest()
    if not request then
        CpStreetDiagnostics.failure(self:getVehicle(),errorKey,details)
        return false,g_i18n:getText(errorKey)
    end
    return true,''
end
function CpAIJobStreet:getIsStartable(connection)
    local allowed,code=CpAIJob.getIsStartable(self,connection)
    if not allowed then return allowed,code end
    local request,errorKey,details=self:getStreetRouteRequest()
    if not request then CpStreetDiagnostics.failure(self:getVehicle(),errorKey,details);return false,100 end
    return true,AIJob.START_SUCCESS
end
function CpAIJobStreet.getIsStartErrorText(code)
    if code==100 then return g_i18n:getText('CP_street_startFailed') end
    return CpAIJob.getIsStartErrorText(code)
end
