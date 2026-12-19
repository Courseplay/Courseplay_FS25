CpStreetJobParameters=CpObject(CpJobParameters)
function CpStreetJobParameters:init(job)
    CpJobParameters.init(self,job,CpStreetJobParameters,'StreetJobParameterSetup.xml')
    local legacy=CpStreetLegacyParameters(job)
    self.legacyImportSettings=legacy.settings
    for _,setting in ipairs(legacy.settings) do self[setting.name]=setting end
end
function CpStreetJobParameters:saveToXMLFile(xmlFile,baseKey,usedModNames)
    local vehicle=self.job and self.job:getVehicle()
    local config=self:getLoadConfiguration(vehicle)
    if not config.initialized and #self:getCargoEntries()>0 then
        -- No compartments available yet: do not discard an old configuration
        -- merely because the game was saved before it could be converted.
        local settings={}
        for _,setting in ipairs(self.settings) do settings[#settings+1]=setting end
        for _,setting in ipairs(self.legacyImportSettings) do settings[#settings+1]=setting end
        CpSettingsUtil.saveToXmlFile(settings,xmlFile,baseKey..self.xmlKey,vehicle)
    else CpJobParameters.saveToXMLFile(self,xmlFile,baseKey,usedModNames) end
end
function CpStreetJobParameters:copyFrom(other)
    other:getLoadConfiguration((other.job and other.job:getVehicle()) or (self.job and self.job:getVehicle()))
    CpJobParameters.copyFrom(self,other)
end
function CpStreetJobParameters:loadFromXMLFile(xmlFile,baseKey)
    CpJobParameters.loadFromXMLFile(self,xmlFile,baseKey)
    self.legacyOnce=self.mode.legacyOnce;self.mode.legacyOnce=nil
    if self.legacyOnce then
        for i=1,3 do
            local cargo=self[i==1 and 'cargo' or 'cargo'..i]
            if (cargo.pendingCargo or cargo:getValue())>0 then
                self['runs'..i]:setValue(1,true);self['runs'..i].loadedValue=1
            end
        end
    end
end
function CpStreetJobParameters:getLoadConfiguration(vehicle)
    local config=self.loadConfiguration.config
    if config.initialized or not vehicle then return config end
    local records=CpStreetLoadConfiguration.capture(vehicle,config)
    if #records==0 then return config end -- Attachments may arrive later during loading.
    local entries=self:getCargoEntries();local unambiguous=true;local trips
    for _,e in ipairs(entries) do
        if trips~=nil and trips~=e.runs then unambiguous=false end
        trips=e.runs
    end
    if not self.multipleCargo:getValue() and #entries>1 then unambiguous=false end
    local plan=unambiguous and #entries>0 and CpStreetCargoPlan.assignLegacy(vehicle,entries,self.multipleCargo:getValue()) or nil
    local assigned={}
    for _,unit in ipairs(plan or {}) do assigned[CpStreetLoadConfiguration.key(CpStreetLoadConfiguration.identity(unit),unit.index)]=unit end
    config={initialized=true,trips=self.legacyOnce and 1 or (unambiguous and trips or 0) or 0,entries={}}
    for _,record in ipairs(records) do
        local e=record.entry
        e.cargo=''
        local unit=assigned[CpStreetLoadConfiguration.key(e.id,e.index)]
        if unit then
            e.cargo=g_fillTypeManager:getFillTypeNameByIndex(unit.fillType)
            e.minimum=math.floor(unit.min*record.capacity+0.5);e.maximum=math.floor(unit.max*record.capacity+0.5)
        end
        config.entries[#config.entries+1]=e
    end
    self.loadConfiguration.config=config;self.legacyOnce=nil
    return config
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
        if cargo and (cargo.pendingCargo or cargo:getValue())>0 then
            entries[#entries+1]={slot=i,fillType=(cargo.pendingCargo or cargo:getValue()),min=self['min'..i]:getValue()/100,
                max=self['max'..i]:getValue()/100,runs=self['runs'..i]:getValue()}
        end
    end
    return entries
end

-- Import-only settings: old names are readable but never saved/streamed again.
CpStreetLegacyParameters=CpObject(CpJobParameters)
CpStreetLegacyParameters.generateCargo=CpStreetJobParameters.generateCargo
function CpStreetLegacyParameters:init(job)
    CpJobParameters.init(self,job,CpStreetLegacyParameters,'StreetLegacyImportSetup.xml')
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
    self.streetCompleted=0 -- One completed trip includes every configured compartment.
    self:resetTasks();self.streetTask:setVehicle(self:getVehicle())
end
--- Basic start validation is cheap; graph search runs once in the strategy,
--- not repeatedly in the GUI validator and job-start request.
function CpAIJobStreet:getStreetRouteRequest(overrideGoal,allowUnnamedGoal)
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
        local configuration=parameters:getLoadConfiguration(vehicle)
        local plan
        if mode==4 then
            plan=CpStreetCargoPlan.forUnloading(vehicle)
            if #plan==0 then return nil,'CP_street_transportCargo' end
        else
            plan=CpStreetLoadConfiguration.plan(vehicle,configuration)
            if not plan then return nil,'CP_street_transportCargo' end
        end
        local full=CpStreetCargoPlan.levels(plan)
        goalId=overrideGoal or ((mode==4 or full) and unload or load)
        transport={mode=mode,load=load,unload=unload,cargo=plan[1].fillType,
            method=parameters.loadMethod:getValue(),phase=goalId==unload and 'unload' or 'load',plan=plan,trips=configuration.trips}
    end
    local request={goalId=goalId,junctionRange=30,revision=g_cpStreetNetwork.revision,transport=transport}
    if not g_cpStreetNetwork.nodes[goalId] or (not allowUnnamedGoal and not g_cpStreetNetwork.nodes[goalId].name) then return nil,'CP_street_noTarget',request end
    request.x,request.y,request.z=getWorldTranslation(vehicle:getAIDirectionNode())
    request.dx,_,request.dz=localDirectionToWorld(vehicle:getAIDirectionNode(),0,0,1)
    request.startId,request.distance=g_cpStreetNetwork:nearest(request.x,request.z)
    request.radius=AIUtil.getTurningRadius(vehicle)
    -- Sparse roads may have no nearby saved waypoint even though the vehicle
    -- is directly beside the line. Let the graph adapter project that entry.
    local nearRoad=false
    if request.startId and request.distance>g_cpStreetNetwork.MAX_ENTRY_DISTANCE+0.001 then
        for from,targets in pairs(g_cpStreetNetwork.edges) do
            local a=g_cpStreetNetwork.nodes[from]
            for to in pairs(targets) do
                local b=g_cpStreetNetwork.nodes[to]
                local dx,dz=b.x-a.x,b.z-a.z;local lengthSquared=dx*dx+dz*dz
                if lengthSquared>0.0001 and (dx*request.dx+dz*request.dz)/math.sqrt(lengthSquared)>=-0.000001 then
                    local t=math.max(0,math.min(1,((request.x-a.x)*dx+(request.z-a.z)*dz)/lengthSquared))
                    local height=a.y and b.y and a.y+t*(b.y-a.y)
                    if (request.x-a.x-t*dx)^2+(request.z-a.z-t*dz)^2<=g_cpStreetNetwork.MAX_ENTRY_DISTANCE^2+0.000001 and
                        (not height or math.abs(height-request.y)<=3) then nearRoad=true;break end
                end
            end
            if nearRoad then break end
        end
    end
    if not request.startId or (request.distance>g_cpStreetNetwork.MAX_ENTRY_DISTANCE+0.001 and not nearRoad) then return nil,'CP_street_nearStart',request end
    if request.startId==goalId then
        if (transport or allowUnnamedGoal) and request.distance<=3 then request.atTarget=true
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
