--- Target IDs must cross the job stream as IDs, never as indices into the
--- settings template: targets can be created after the template was loaded.
CpStreetTargetParameter=CpObject(AIParameterSettingList)
function CpStreetTargetParameter:clone(...) return CpStreetTargetParameter(self.data,...) end
function CpStreetTargetParameter:writeStreamInternal(streamId,connection)
    streamWriteInt32(streamId,self:getValue())
end
function CpStreetTargetParameter:readStreamInternal(streamId,connection)
    local id=streamReadInt32(streamId)
    self:refresh()
    if not g_cpStreetNetwork.nodes[id] or not g_cpStreetNetwork.nodes[id].name then id=0 end
    self.loadedValue=id;self:setValue(id,true)
end
function CpStreetTargetParameter:loadFromXMLFile(xmlFile,key)
    local id=tonumber(xmlFile:getString(key..'#currentValue')) or 0
    if not g_cpStreetNetwork.nodes[id] or not g_cpStreetNetwork.nodes[id].name then id=0 end
    self.loadedValue=id;self:setValue(id,true)
end
