CpStreetJobParameters=CpObject(CpJobParameters)
function CpStreetJobParameters:init(job)
    CpJobParameters.init(self,job,CpStreetJobParameters,'StreetJobParameterSetup.xml')
end
function CpStreetJobParameters:loadFromXMLFile(xmlFile,baseKey)
    CpJobParameters.loadFromXMLFile(self,xmlFile,baseKey)
    if self.mode.legacyOnce then
        -- Run only after all settings were loaded, regardless of XML order or
        -- whether attached trailers are available yet during savegame loading.
        for i=1,3 do
            local cargo=self[i==1 and 'cargo' or 'cargo'..i]
            if (cargo.pendingCargo or cargo:getValue())>0 then
                self['runs'..i]:setValue(1,true)
                self['runs'..i].loadedValue=1
            end
        end
        self.mode.legacyOnce=nil
    end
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

function CpStreetJobParameters:generateCargo(setting,lastValue)
    local vehicle=self.job and self.job:getVehicle()
    local available={}
    for _,unit in ipairs(vehicle and CpStreetTransport.getUnits(vehicle) or {}) do
        for id in pairs(unit.object:getFillUnitSupportedFillTypes(unit.index) or {}) do
            if id>FillType.UNKNOWN then available[id]=true end
        end
    end
    local ids={};for id in pairs(available) do ids[#ids+1]=id end
    table.sort(ids,function(a,b) return g_fillTypeManager:getFillTypeByIndex(a).title<g_fillTypeManager:getFillTypeByIndex(b).title end)
    local values,texts={0},{g_i18n:getText('CP_street_selectCargo')}
    for _,id in ipairs(ids) do values[#values+1]=id;texts[#texts+1]=g_fillTypeManager:getFillTypeByIndex(id).title end
    return values,texts,available[lastValue] and lastValue or 0
end

function CpStreetJobParameters:getCargoEntries()
    local entries={}
    for i=1,3 do
        local cargo=self[i==1 and 'cargo' or 'cargo'..i]
        if cargo and cargo:getValue()>0 then
            entries[#entries+1]={slot=i,fillType=cargo:getValue(),min=self['min'..i]:getValue()/100,
                max=self['max'..i]:getValue()/100,runs=self['runs'..i]:getValue()}
        end
    end
    return entries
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
    self.streetCompleted={} -- Counts belong to this helper session, not the saved configuration.
    self:resetTasks();self.streetTask:setVehicle(self:getVehicle())
end
--- Basic start validation is cheap; graph search runs once in the strategy,
--- not repeatedly in the GUI validator and job-start request.
function CpAIJobStreet:getStreetRouteRequest(overrideGoal)
    local vehicle=self:getVehicle()
    if not CpStreetNetwork.isAvailable() or not vehicle or vehicle.isDeleted then return nil,'CP_street_singleplayer' end
    local parameters=self.cpJobParameters
    local transport
    local mode=parameters.mode and parameters.mode:getValue() or 1
    local goalId=overrideGoal or parameters.target:getValue()
    if mode>1 then
        local load=parameters.loadTarget:getValue();local unload=parameters.target:getValue()
        if not g_cpStreetNetwork.nodes[unload] or not g_cpStreetNetwork.nodes[unload].name or
            (mode~=4 and (not g_cpStreetNetwork.nodes[load] or not g_cpStreetNetwork.nodes[load].name or load==unload)) then
            return nil,'CP_street_transportTargets'
        end
        local entries=parameters:getCargoEntries()
        local plan
        if mode==4 then
            plan=CpStreetCargoPlan.forUnloading(vehicle)
            if #plan==0 then return nil,'CP_street_transportCargo' end
        else
            -- Only an in-session next leg consumes counters. Validation of a
            -- fresh start must still work after a previous session exhausted them.
            plan=CpStreetCargoPlan.assign(vehicle,entries,parameters.multipleCargo:getValue(),overrideGoal and self.streetCompleted or nil)
            if not plan then return nil,'CP_street_transportCargo' end
        end
        local full=CpStreetCargoPlan.levels(plan)
        goalId=overrideGoal or ((mode==4 or full) and unload or load)
        transport={mode=mode,load=load,unload=unload,cargo=plan[1].fillType,
            method=parameters.loadMethod:getValue(),phase=goalId==unload and 'unload' or 'load',plan=plan}
    end
    local request={goalId=goalId,junctionRange=30,revision=g_cpStreetNetwork.revision,transport=transport}
    if not g_cpStreetNetwork.nodes[goalId] or not g_cpStreetNetwork.nodes[goalId].name then return nil,'CP_street_noTarget',request end
    request.x,_,request.z=getWorldTranslation(vehicle:getAIDirectionNode())
    request.dx,_,request.dz=localDirectionToWorld(vehicle:getAIDirectionNode(),0,0,1)
    request.startId,request.distance=g_cpStreetNetwork:nearest(request.x,request.z)
    request.radius=AIUtil.getTurningRadius(vehicle)
    if not request.startId or request.distance>g_cpStreetNetwork.MAX_ENTRY_DISTANCE+0.001 then return nil,'CP_street_nearStart',request end
    if request.startId==goalId then
        if transport and request.distance<=3 then request.atTarget=true
        else return nil,'CP_street_noRoute',request end
    end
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
