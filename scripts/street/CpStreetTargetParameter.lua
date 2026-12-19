--- Target IDs must cross the job stream as IDs, never as indices into the
--- settings template: targets can be created after the template was loaded.
CpStreetModeParameter=CpObject(AIParameterSettingList)
function CpStreetModeParameter:clone(...) return CpStreetModeParameter(self.data,...) end
function CpStreetModeParameter:loadFromXMLFile(xmlFile,key)
    self.legacyOnce=tonumber(xmlFile:getString(key..'#currentValue'))==2 or nil
    if self.legacyOnce then
        self.loadedValue=3;self:setValue(3,true)
    else AIParameterSettingList.loadFromXMLFile(self,xmlFile,key) end
end

CpStreetTargetParameter=CpObject(AIParameterSettingList)
function CpStreetTargetParameter:clone(...) return CpStreetTargetParameter(self.data,...) end
function CpStreetTargetParameter:writeStreamInternal(streamId,connection)
    streamWriteInt32(streamId,self:getValue())
end
function CpStreetTargetParameter:readStreamInternal(streamId,connection)
    local id=streamReadInt32(streamId)
    self:refresh()
    if not g_cpStreetNetwork or not g_cpStreetNetwork.nodes[id] or not g_cpStreetNetwork.nodes[id].name then id=0 end
    self.loadedValue=id;self:setValue(id,true)
end
function CpStreetTargetParameter:loadFromXMLFile(xmlFile,key)
    local id=tonumber(xmlFile:getString(key..'#currentValue')) or 0
    if not g_cpStreetNetwork or not g_cpStreetNetwork.nodes[id] or not g_cpStreetNetwork.nodes[id].name then id=0 end
    self.loadedValue=id;self:setValue(id,true)
end

--- Dynamic cargo lists, like targets, stream actual IDs rather than template indices.
CpStreetFillTypeParameter=CpObject(AIParameterSettingList)
function CpStreetFillTypeParameter:clone(...) return CpStreetFillTypeParameter(self.data,...) end
function CpStreetFillTypeParameter:copy(setting)
    self.pendingCargo=setting.pendingCargo
    AIParameterSettingList.copy(self,setting)
    self:refresh()
end
function CpStreetFillTypeParameter:writeStreamInternal(streamId,connection) streamWriteInt32(streamId,self.pendingCargo or self:getValue()) end
function CpStreetFillTypeParameter:readStreamInternal(streamId,connection)
    local id=streamReadInt32(streamId);self.pendingCargo=id;self:refresh();self.loadedValue=id
end
function CpStreetFillTypeParameter:saveToXMLFile(xmlFile,key)
    xmlFile:setString(key..'#currentValue',g_fillTypeManager:getFillTypeNameByIndex(self.pendingCargo or self:getValue()) or 'UNKNOWN')
end
function CpStreetFillTypeParameter:loadFromXMLFile(xmlFile,key)
    local value=xmlFile:getString(key..'#currentValue')
    local id=tonumber(value) or (value and g_fillTypeManager:getFillTypeIndexByName(value)) or 0
    self.pendingCargo=id;self.loadedValue=id;self:refresh()
end
function CpStreetFillTypeParameter:refresh(...)
    AIParameterSettingList.refresh(self,...)
    if self.pendingCargo~=nil then
        for _,id in ipairs(self.values) do
            if id==self.pendingCargo then self:setValue(id,true);self.pendingCargo=nil;break end
        end
    end
end
function CpStreetFillTypeParameter:setValue(value,noEventSend)
    if not noEventSend then self.pendingCargo=nil end
    AIParameterSettingList.setValue(self,value,noEventSend)
end
