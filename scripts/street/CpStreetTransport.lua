--- Street-only commodity handling. Native triggers keep ownership, storage and
--- purchase logic; this class never edits fill levels or unloads to the ground.
CpStreetTransport=CpObject()
CpStreetTransport.loadTriggers=setmetatable({},{__mode='k'})
function CpStreetTransport.getApproachDistance(vehicle)
    local length,seen=0,{}
    local function add(object)
        if object and not seen[object] then
            seen[object]=true;length=length+(object.size and object.size.length or 6)
        end
    end
    add(vehicle)
    for _,object in pairs(vehicle.getChildVehicles and vehicle:getChildVehicles() or {}) do add(object) end
    -- AI agent dimensions can omit trailers. Their physical lengths provide
    -- a conservative lower bound so the leading compartment is not missed.
    return math.max(15,length*2,AIUtil.getLength(vehicle)*2)
end
function CpStreetTransport.getUnits(vehicle,fillType)
    local units,seenObjects={},{}
    local objects,visited={},{}
    local function visit(object)
        if not object or visited[object] then return end
        visited[object]=true;objects[#objects+1]=object
        -- GIANTS childVehicles is post-order (last trailer first). Walk the
        -- actual attachment tree in pre-order for cargo slots front to rear.
        for _,implement in ipairs(object.getAttachedImplements and object:getAttachedImplements() or {}) do
            visit(implement.object)
        end
    end
    visit(vehicle)
    -- Retain compatibility with vehicles exposing only the flat child list.
    for _,object in ipairs(vehicle.getChildVehicles and vehicle:getChildVehicles() or {}) do visit(object) end
    for _,object in ipairs(objects) do
        if not seenObjects[object] and object.getFillUnitFillLevel and object.getFillUnitCapacity and
            object.getFillUnitFillType and object.getAICanStartDischarge and object.startAIDischarge and
            object.getAIHasFinishedDischarge and object.setManualDischargeState then
            seenObjects[object]=true
            local seenUnits,objectUnits={},{}
            local nodes=object.getAIDischargeNodes and object:getAIDischargeNodes() or
                (object.spec_dischargeable and object.spec_dischargeable.dischargeNodes) or {}
            for _,node in pairs(nodes) do
                local index=node.fillUnitIndex
                if index and not seenUnits[index] and (not fillType or
                    (object.getFillUnitSupportsFillType and object:getFillUnitSupportsFillType(index,fillType))) then
                    seenUnits[index]=true
                    if object:getFillUnitCapacity(index)>0 then objectUnits[#objectUnits+1]={object=object,index=index,nodes=nodes} end
                end
            end
            table.sort(objectUnits,function(a,b) return a.index<b.index end)
            for _,unit in ipairs(objectUnits) do units[#units+1]=unit end
        end
    end
    return units
end
function CpStreetTransport:logUnit(action,unit)
    if not CpStreetDiagnostics or unit.object.isDeleted then return end
    local object,index=unit.object,unit.index
    CpStreetDiagnostics.log(self.vehicle,'transport %s: %s/%s, compartment %d, slot %d, cargo %s, %.0f/%.0fl (%.1f%%), target %.0fl',
        action,object.getName and object:getName() or 'vehicle',tostring(object.id or object.rootNode or '?'),
        index,unit.slot or 0,g_fillTypeManager and g_fillTypeManager:getFillTypeNameByIndex(unit.fillType) or tostring(unit.fillType),
        object:getFillUnitFillLevel(index),object:getFillUnitCapacity(index),
        object:getFillUnitFillLevel(index)/object:getFillUnitCapacity(index)*100,unit.maximumLitres or unit.max*object:getFillUnitCapacity(index))
end
function CpStreetTransport:init(vehicle,fillType,method,plan)
    self.vehicle=vehicle;self.method=method
    self.units=plan or self.getUnits(vehicle,fillType);self.opened={};self.nextAttempt=0;self.seenAtSource={}
    self.consistSignature=plan and plan.consistSignature
    for _,unit in ipairs(self.units) do
        unit.fillType=unit.fillType or fillType;unit.min=unit.min or 0.99;unit.max=unit.max or 0.99
    end
end
function CpStreetTransport:prepare()
    for _,unit in ipairs(self.units) do
        if not self.opened[unit] and unit.object.aiPrepareLoading then
            unit.object:aiPrepareLoading(unit.index);self.opened[unit]=true
        end
    end
end
function CpStreetTransport:stopLoading()
    local owned=self.loading
    if owned and self.loadTriggers[owned.trigger] and owned.trigger.isLoading and
        owned.trigger.currentFillableObject==owned.object and
        (owned.trigger.fillUnitIndex==nil or owned.trigger.fillUnitIndex==owned.index) then owned.trigger:setIsLoading(false) end
    self.loading=nil
end
function CpStreetTransport:close()
    if self.closingAt then return end
    self:stopLoading();self.closingAt=g_time
    for _,unit in ipairs(self.units) do self:logUnit(self.cancelled and 'cancelled' or 'closing',unit) end
    for unit in pairs(self.opened) do
        if not unit.object.isDeleted and unit.object.aiFinishLoading then unit.object:aiFinishLoading(unit.index) end
    end
end
function CpStreetTransport:isClosed()
    if not self.closingAt or g_time-self.closingAt<500 then return false end
    for _,unit in ipairs(self.units) do
        if unit.object.spec_cover and unit.object.spec_cover.isDirty then return false end
    end
    return self.discharge==nil
end
function CpStreetTransport:isUnloadTrigger(object)
    if not object or object.getRootVehicle then return false end
    for _,wrapper in pairs(g_triggerManager and g_triggerManager.unloadTriggers or {}) do
        if wrapper:getTrigger()==object or wrapper:getTarget()==object then return true end
    end
    return false
end
function CpStreetTransport:finishedDischarge()
    self.discharge=nil
end
function CpStreetTransport:hasAvailableSource()
    for trigger in pairs(self.loadTriggers) do
        if trigger.source and trigger.source.getAllFillLevels then
            local levels=trigger.source:getAllFillLevels(self.vehicle:getActiveFarm()) or {}
            for _,candidate in pairs(trigger.fillableObjects or {}) do
                for _,unit in ipairs(self.units) do
                    if candidate.object==unit.object and candidate.fillUnitIndex==unit.index and
                        (levels[unit.fillType] or 0)>0 and (not trigger.fillTypes or trigger.fillTypes[unit.fillType]) and
                        unit.object:getFillUnitFillLevel(unit.index)/unit.object:getFillUnitCapacity(unit.index)<unit.max then
                        return true
                    end
                end
            end
        end
    end
    return false
end
function CpStreetTransport:isLoadingPositionReached(trigger,unit,atDestination)
    if atDestination then return true end -- Never extend the accepted route.
    local object=unit.object
    local fillNode=object.getFillUnitExactFillRootNode and object:getFillUnitExactFillRootNode(unit.index)
    local directionNode=self.vehicle.getAIDirectionNode and self.vehicle:getAIDirectionNode()
    if not trigger.triggerNode or not fillNode or not directionNode or not entityExists or
        not entityExists(trigger.triggerNode) or not entityExists(fillNode) then return true end
    local x,y,z=getWorldTranslation(directionNode)
    local sx,sy,sz=getWorldTranslation(trigger.triggerNode)
    local fx,fy,fz=getWorldTranslation(fillNode)
    local _,_,sourceZ=worldToLocal(directionNode,sx,sy,sz)
    local _,_,fillZ=worldToLocal(directionNode,fx,fy,fz)
    self.loadingApproaches=self.loadingApproaches or {}
    local approach=self.loadingApproaches[unit]
    if not approach or approach.trigger~=trigger then
        approach={trigger=trigger,x=x,z=z,time=g_time};self.loadingApproaches[unit]=approach
    end
    if approach.ready then return true end
    -- Move towards the trigger centre only, up to 0.5m, not past the fill root.
    -- Native source membership is rechecked each update by the caller. Missing
    -- geometry uses the previous stop; blocked movement times out to that stop.
    approach.ready=sourceZ-fillZ<=0.1 or (x-approach.x)^2+(z-approach.z)^2>=0.25 or g_time-approach.time>=1500
    return approach.ready
end
function CpStreetTransport:observeLoadingTriggers()
    local present={}
    for trigger in pairs(self.loadTriggers) do
        for _,candidate in pairs(trigger.fillableObjects or {}) do
            for _,unit in ipairs(self.units) do
                if candidate.object==unit.object and candidate.fillUnitIndex==unit.index then present[unit]=true end
                if candidate.object==unit.object and candidate.fillUnitIndex==unit.index and not self.seenAtSource[unit] then
                    self.seenAtSource[unit]=true
                    self:logUnit('entered loading trigger',unit)
                    if CpStreetDiagnostics then
                        local levels=trigger.source and trigger.source.getAllFillLevels and trigger.source:getAllFillLevels(self.vehicle:getActiveFarm()) or {}
                        local o,i=unit.object,unit.index
                        CpStreetDiagnostics.log(self.vehicle,'transport source: trailer %s, slot %d, cargo %d, available %s litres, trigger supports %s, compartment allows %s, loading %s',
                            tostring(o.id or o.rootNode or '?'),unit.slot or 0,unit.fillType,tostring(levels[unit.fillType] or 0),
                            tostring(not trigger.fillTypes or trigger.fillTypes[unit.fillType] or false),
                            tostring(o.getFillUnitAllowsFillType and o:getFillUnitAllowsFillType(i,unit.fillType) or false),tostring(trigger.isLoading or false))
                    end
                end
            end
        end
    end
    for unit,approach in pairs(self.loadingApproaches or {}) do
        if not approach.ready and not present[unit] then
            self.seenAtSource[unit]=nil;self.loadingApproaches[unit]=nil
            self:logUnit('loading alignment left trigger; source contact required again',unit)
        end
    end
    for _,unit in ipairs(self.units) do
        local ratio=unit.object:getFillUnitFillLevel(unit.index)/unit.object:getFillUnitCapacity(unit.index)
        local unfinished=unit.maximumLitres and unit.object:getFillUnitFillLevel(unit.index)+0.01<unit.maximumLitres or
            (not unit.maximumLitres and ratio+0.00001<unit.max)
        if not self.seenAtSource[unit] and unfinished then return false end
    end
    return true
end
function CpStreetTransport:update(phase,atDestination)
    if self.cancelled then return false,true,'stopped' end
    if self.consistSignature and self.consistSignature~=CpStreetLoadConfiguration.signature(self.vehicle) then
        self.error='consist or compartment capacity changed';return false,true,'error'
    end
    if #self.units==0 then self.error='no compatible cargo trailer';return false,true,'error' end
    local full,empty,error=CpStreetCargoPlan.levels(self.units)
    if error then self.error=error;return false,true,'error' end
    local allSeen=true
    if phase=='load' and self.method==1 then allSeen=self:observeLoadingTriggers() end
    -- Partial loading requires an actual trigger encounter for every unfinished
    -- compartment. Absence from the trigger is not evidence of an empty source.
    if phase=='load' and atDestination and not self.loading then
        local minimum=CpStreetCargoPlan.levels(self.units,true)
        if self.method==2 then full=minimum
        elseif minimum and allSeen and not self:hasAvailableSource() then full=true end
    end
    if phase=='load' and self.method==1 and atDestination and not allSeen and not self.reportedMissingSource then
        self.reportedMissingSource=true
        for _,unit in ipairs(self.units) do
            if not self.seenAtSource[unit] then self:logUnit('not seen at loading trigger; check destination/approach',unit) end
        end
    end
    if self.discharge then
        local d=self.discharge
        if d.object:getAIHasFinishedDischarge(d.node) then self.discharge=nil
        else return false,true,'unloading' end
    end
    if (phase=='load' and full) or (phase=='unload' and empty) then
        self:close()
        if self:isClosed() then return true,false,'ready' end
        return false,true,'closing'
    end
    self:prepare()
    if phase=='load' and self.method==2 then return false,atDestination,'waitingLoad' end
    if phase=='load' then
        if self.loading then
            local t=self.loading.trigger
            if self.loadTriggers[t] and t.isLoading and t.currentFillableObject==self.loading.object then
                local u=self.loading
                if u.object:getFillUnitFillLevel(u.index)/u.object:getFillUnitCapacity(u.index)<u.max then return false,true,'loading' end
                self:stopLoading()
            else self.loading=nil end
        end
        for trigger in pairs(self.loadTriggers) do
            if trigger.setIsLoading and trigger.source and trigger.source.getAllFillLevels and
                trigger.fillableObjects then
                for _,candidate in pairs(trigger.fillableObjects or {}) do
                    for _,unit in ipairs(self.units) do
                        local object,index=unit.object,unit.index
                        if candidate.object==object and candidate.fillUnitIndex==index and
                            (not trigger.fillTypes or trigger.fillTypes[unit.fillType]) and
                            object:getFillUnitFillLevel(index)/object:getFillUnitCapacity(index)<unit.max then
                            -- Wait at THIS compartment even if the source is
                            -- empty/busy or its cover is still opening. Driving
                            -- past would strand an unfilled first trailer.
                            if not trigger.isLoading and g_time>=self.nextAttempt then
                                self.nextAttempt=g_time+750
                                local levels=trigger.source:getAllFillLevels(self.vehicle:getActiveFarm())
                                if levels and (levels[unit.fillType] or 0)>0 and
                                    object:getFillUnitAllowsFillType(index,unit.fillType) and
                                    object:getFillUnitSupportsToolType(index,ToolType.TRIGGER) then
                                    if not self:isLoadingPositionReached(trigger,unit,atDestination) then
                                        self.nextAttempt=g_time -- Recheck position next update, not after 750ms.
                                        return false,false,'positioning'
                                    end
                                    trigger:setIsLoading(true,object,index,unit.fillType)
                                    self:logUnit('loading started',unit)
                                    self.loading={trigger=trigger,object=object,index=index,max=unit.max}
                                    return false,true,'loading'
                                end
                            end
                            local levels=trigger.source:getAllFillLevels(self.vehicle:getActiveFarm()) or {}
                            local ratio=object:getFillUnitFillLevel(index)/object:getFillUnitCapacity(index)
                            local belowMinimum=unit.minimumLitres and object:getFillUnitFillLevel(index)+0.01<unit.minimumLitres or
                                (not unit.minimumLitres and ratio+0.00001<math.min(unit.min,0.99))
                            if belowMinimum or (levels[unit.fillType] or 0)>0 then
                                return false,true,'waitingLoad'
                            end
                        end
                    end
                end
            end
        end
        return false,atDestination,'waitingLoad'
    end
    if phase=='unload' then
        for _,unit in ipairs(self.units) do
            if unit.object:getFillUnitFillLevel(unit.index)>0.01 then
                for _,node in pairs(unit.nodes) do
                    if node.fillUnitIndex==unit.index and self:isUnloadTrigger(node.dischargeObject) then
                        if unit.object:getCanDischargeToObject(node) and unit.object:getAICanStartDischarge(node) then
                            self.discharge={object=unit.object,node=node}
                            unit.object:startAIDischarge(node,self)
                            return false,true,'unloading'
                        end
                        -- Storage full / animations not ready: keep the current
                        -- trailer at the receiver until GIANTS allows discharge.
                        return false,true,'waitingUnload'
                    end
                end
            end
        end
        return false,atDestination,'waitingUnload'
    end
    self.error='unknown transport phase';return false,true,'error'
end
function CpStreetTransport:delete()
    self.cancelled=true;self:close()
    if self.discharge and not self.discharge.object.isDeleted then
        self.discharge.object:setManualDischargeState(Dischargeable.DISCHARGE_STATE_OFF)
    end
    self.discharge=nil
end

-- Registration only: never override activation rules or another worker's load.
LoadTrigger.load=Utils.overwrittenFunction(LoadTrigger.load,function(trigger,super,...)
    local result=super(trigger,...)
    if result~=false then CpStreetTransport.loadTriggers[trigger]=true end
    return result
end)
LoadTrigger.delete=Utils.prependedFunction(LoadTrigger.delete,function(trigger)
    CpStreetTransport.loadTriggers[trigger]=nil
end)
