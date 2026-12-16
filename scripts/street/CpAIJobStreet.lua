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
function CpAIJobStreet:buildRoute()
    local vehicle=self:getVehicle()
    if not CpStreetNetwork.isAvailable() or not vehicle or vehicle.isDeleted then return nil,'CP_street_singleplayer' end
    local x,_,z=getWorldTranslation(vehicle:getAIDirectionNode())
    local dx,_,dz=localDirectionToWorld(vehicle:getAIDirectionNode(),0,0,1)
    return g_cpStreetNetwork:route(x,z,dx,dz,self.cpJobParameters.target:getValue())
end
function CpAIJobStreet:validate(farmId)
    local valid,message=CpAIJob.validate(self,farmId)
    if not valid then return false,message end
    local route,errorKey=self:buildRoute()
    if not route then return false,g_i18n:getText(errorKey) end
    return true,''
end

function CpAIJobStreet:getIsStartable(connection)
    local allowed,code=CpAIJob.getIsStartable(self,connection)
    if not allowed then return allowed,code end
    if not self:buildRoute() then return false,100 end
    return true,AIJob.START_SUCCESS
end
function CpAIJobStreet.getIsStartErrorText(code)
    if code==100 then return g_i18n:getText('CP_street_startFailed') end
    return CpAIJob.getIsStartErrorText(code)
end
