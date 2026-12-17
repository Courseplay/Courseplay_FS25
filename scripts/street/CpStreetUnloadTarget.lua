--- Street-only adapter for native tip-side selection. Inactive discharge nodes
--- may have trigger overlap but no current dischargeObject: let GIANTS refresh
--- the selected side before trusting its unloading permission.
CpStreetUnloadTarget=CpObject()
function CpStreetUnloadTarget:init(vehicle) self.vehicle=vehicle;self.sides={};self.probes={};self.preferredSides={} end
function CpStreetUnloadTarget.getTrigger(object)
    if not object or object.getRootVehicle then return nil end
    for _,wrapper in pairs(g_triggerManager and g_triggerManager.unloadTriggers or {}) do
        if wrapper:getTrigger()==object or wrapper:getTarget()==object then return wrapper end
    end
end
function CpStreetUnloadTarget.getReceiverNode(object,index)
    local wrapper=CpStreetUnloadTarget.getTrigger(object)
    if not wrapper then return nil end
    if object.getFillUnitExactFillRootNode then
        local node=object:getFillUnitExactFillRootNode(index or 1)
        if node then return node end
    end
    if wrapper.getFillUnitExactFillRootNode then
        local node=wrapper:getFillUnitExactFillRootNode(index or 1)
        if node then return node end
    end
    return wrapper.getNode and wrapper:getNode()
end
function CpStreetUnloadTarget:receiver(node,unit)
    local function accepts(object,index)
        local wrapper=self.getTrigger(object)
        if not wrapper then return false end
        if wrapper.getIsFillTypeAllowed and not wrapper:getIsFillTypeAllowed(unit.fillType) then return false end
        if object.getFillUnitSupportsFillType and not object:getFillUnitSupportsFillType(index or 1,unit.fillType) then return false end
        return true
    end
    if accepts(node.dischargeObject,node.dischargeFillUnitIndex) then return node.dischargeObject,node.dischargeFillUnitIndex end
    if accepts(node.dischargeHitObject,node.dischargeHitObjectUnitIndex) then return node.dischargeHitObject,node.dischargeHitObjectUnitIndex end
    for object,data in pairs(node.trigger and node.trigger.objects or {}) do
        if accepts(object,data.fillUnitIndex) then return object,data.fillUnitIndex end
    end
    for object,data in pairs(node.activationTrigger and node.activationTrigger.objects or {}) do
        if accepts(object,data.fillUnitIndex) then return object,data.fillUnitIndex end
    end
end
function CpStreetUnloadTarget:nodes(unit)
    local object=unit.object;local spec=object.spec_trailer
    local current=object.getCurrentDischargeNode and object:getCurrentDischargeNode()
    local nodes={}
    for _,node in pairs(spec and object.spec_dischargeable and object.spec_dischargeable.dischargeNodes or unit.nodes) do
        local side=spec and spec.dischargeNodeIndexToTipSide and spec.dischargeNodeIndexToTipSide[node.index]
        if node.fillUnitIndex==unit.index and (not spec or side or node==current) and
            (not side or not object.getIsTipSideAvailable or object:getIsTipSideAvailable(side.index)) then nodes[#nodes+1]=node end
    end
    table.sort(nodes,function(a,b)
        local hint=object.configFileName and self.preferredSides[object.configFileName]
        local sa=spec and spec.dischargeNodeIndexToTipSide and spec.dischargeNodeIndexToTipSide[a.index]
        local sb=spec and spec.dischargeNodeIndexToTipSide and spec.dischargeNodeIndexToTipSide[b.index]
        if hint and (sa and sa.index==hint)~=(sb and sb.index==hint) then return sa and sa.index==hint or false end
        if a==current or b==current then return a==current and b~=current end
        return (a.index or 0)<(b.index or 0)
    end)
    return nodes
end
-- Some trailers only raycast the selected outlet. No contact on an inactive
-- outlet is therefore not proof that its side is unsuitable. Probe only near
-- a registered receiver (or at the destination), never along the whole route.
function CpStreetUnloadTarget:canProbe(unit,atDestination)
    local object=unit.object
    local state=self.probes[unit]
    local x,z
    if object.rootNode and getWorldTranslation then
        local y;x,y,z=getWorldTranslation(object.rootNode)
    end
    if state then
        local moved=x and state.x and (x-state.x)^2+(z-state.z)^2>=4
        if not moved and (not atDestination or g_time-state.time<3000) then return false end
    end
    if atDestination then return true end
    if not x then return false end
    local range=math.max(8,(object.size and object.size.length or 8)/2+4)
    for _,wrapper in pairs(g_triggerManager and g_triggerManager.unloadTriggers or {}) do
        if not wrapper.getIsFillTypeAllowed or wrapper:getIsFillTypeAllowed(unit.fillType) then
            local node=wrapper.getNode and wrapper:getNode()
            if node and node~=0 then
                local tx,ty,tz=getWorldTranslation(node)
                local _,y=getWorldTranslation(object.rootNode)
                if math.abs(ty-y)<5 and (tx-x)^2+(tz-z)^2<=range^2 then return true end
            end
        end
    end
    return false
end
function CpStreetUnloadTarget:select(unit,atDestination)
    local object=unit.object;local nodes=self:nodes(unit)
    local record=self.sides[object]
    if record and record.pending then
        if g_time-record.pendingAt<250 then
            if record.probe then
                -- Blind side discovery is harmless while the closed trailer
                -- approaches at service speed. Only actual receiver contact
                -- warrants a hold; proximity to a trigger alone does not.
                local receiver,index=self:receiver(record.pending,unit)
                if not receiver then return nil end
                return record.pending,receiver,index,true
            end
            return record.pending,record.receiver,record.receiverIndex,true
        end
        record.pending=nil
    end
    local contacts={};local selected
    for _,node in ipairs(nodes) do
        local receiver,index=self:receiver(node,unit)
        if receiver then
            local contact={node=node,receiver=receiver,index=index};contacts[#contacts+1]=contact
            if object:getCanDischargeToObject(node) and object:getAICanStartDischarge(node) then selected=contact;break end
        end
    end
    selected=selected or contacts[1]
    if not selected then
        local probe=record and record.probe
        if not probe and self:canProbe(unit,atDestination) and object.setPreferedTipSide and
            object.getCanTogglePreferdTipSide and object:getCanTogglePreferdTipSide() and
            object:getTipState()==Trailer.TIPSTATE_CLOSED then
            if not record or record.committed then record={original=object.spec_trailer.preferedTipSideIndex} end
            record.probe={tried={}};probe=record.probe;self.sides[object]=record
        end
        if probe then
            if not object:getCanTogglePreferdTipSide() or object:getTipState()~=Trailer.TIPSTATE_CLOSED then
                return nil
            end
            for _,node in ipairs(nodes) do
                local side=object.spec_trailer.dischargeNodeIndexToTipSide[node.index]
                if side and not probe.tried[side.index] then
                    probe.tried[side.index]=true
                    record.ours=side.index;record.pending=node;record.pendingAt=g_time
                    record.receiver=nil;record.receiverIndex=nil
                    object:setPreferedTipSide(side.index)
                    if object.raiseActive then object:raiseActive() end
                    if CpStreetDiagnostics then CpStreetDiagnostics.log(self.vehicle,
                        'transport tip probe: trailer %s, side %d, node %d; checking during approach',
                        tostring(object.id or object.rootNode or '?'),side.index,node.index) end
                    return nil
                end
            end
            local x,z
            if object.rootNode and getWorldTranslation then local y;x,y,z=getWorldTranslation(object.rootNode) end
            self.probes[unit]={time=g_time,x=x,z=z}
            if CpStreetDiagnostics then CpStreetDiagnostics.log(self.vehicle,
                'transport tip probe exhausted: trailer %s; restoring side, resume approach',tostring(object.id or object.rootNode or '?')) end
        end
        self:restore(object);return nil
    end
    if record then record.probe=nil end
    local spec=object.spec_trailer
    local side=spec and spec.dischargeNodeIndexToTipSide and spec.dischargeNodeIndexToTipSide[selected.node.index]
    if side and object.setPreferedTipSide and spec.preferedTipSideIndex~=side.index then
        if object.getCanTogglePreferdTipSide and not object:getCanTogglePreferdTipSide() then
            return selected.node,selected.receiver,selected.index,true
        end
        if not record or record.committed then record={original=spec.preferedTipSideIndex} end
        self.sides[object]=record
        record.ours=side.index;record.pending=selected.node;record.pendingAt=g_time
        record.receiver=selected.receiver;record.receiverIndex=selected.index
        object:setPreferedTipSide(side.index)
        if object.raiseActive then object:raiseActive() end
        if CpStreetDiagnostics then CpStreetDiagnostics.log(self.vehicle,'transport tip side: trailer %s, side %d, discharge node %d; waiting for native receiver update',
            tostring(object.id or object.rootNode or '?'),side.index,selected.node.index) end
        return selected.node,selected.receiver,selected.index,true
    end
    return selected.node,selected.receiver,selected.index,false
end
function CpStreetUnloadTarget:started(unit)
    local record=self.sides[unit.object]
    if record then record.committed=true end -- Native AI also retains the selected side after unloading.
    local object=unit.object
    if object.configFileName and object.spec_trailer then
        self.preferredSides[object.configFileName]=object.spec_trailer.preferedTipSideIndex
    end
end
function CpStreetUnloadTarget:restore(object)
    local r=self.sides[object]
    if r and not r.committed and not object.isDeleted and object.spec_trailer.preferedTipSideIndex==r.ours and
        (not object.getTipState or object:getTipState()==Trailer.TIPSTATE_CLOSED) then
        object:setPreferedTipSide(r.original)
    end
    self.sides[object]=nil
end
function CpStreetUnloadTarget:delete()
    for object in pairs(self.sides) do self:restore(object) end
end
