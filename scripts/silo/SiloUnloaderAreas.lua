--- Authoritative, silo-owned unloader detection areas. The editor works on a
--- copy; savegames and joining clients receive the last confirmed server state.
CpSiloUnloaderAreas = {}

function CpSiloUnloaderAreas.valid(data)
    if type(data)~='table' or type(data.enabled)~='table' then return false end
    for _,side in ipairs({'front','back'}) do
        local points=data[side]
        if type(points)~='table' or #points>32 or type(data.enabled[side])~='boolean' then return false end
        for _,p in ipairs(points) do
            if type(p)~='table' or type(p.x)~='number' or type(p.z)~='number' or
                p.x~=p.x or p.z~=p.z or math.abs(p.x)>1000000 or math.abs(p.z)>1000000 then return false end
        end
        if data.enabled[side] and (#points<3 or not SiloAreaEditorModel.valid(points)) then return false end
    end
    return true
end

function CpSiloUnloaderAreas.copy(data)
    if not data then return nil end
    return {front=SiloAreaEditorModel.copy(data.front),back=SiloAreaEditorModel.copy(data.back),
        enabled={front=data.enabled.front,back=data.enabled.back}}
end

function CpSiloUnloaderAreas.apply(silo,data)
    if data~=nil and not CpSiloUnloaderAreas.valid(data) then return false end
    silo.cpUnloaderAreas=CpSiloUnloaderAreas.copy(data)
    local wrapper=g_bunkerSiloManager:getSiloWrapperByNode(silo.interactionTriggerNode)
    if wrapper then
        -- Discard the prototype draft once a confirmed state is available.
        wrapper.cpUnloaderAreaEditorDraft=nil
        wrapper.unloaderAreasDirty=true
    end
    return true
end

function CpSiloUnloaderAreas.request(wrapper,data)
    if not wrapper.silo or not CpSiloUnloaderAreas.valid(data) then return false end
    if g_server then
        CpSiloUnloaderAreas.apply(wrapper.silo,data)
        g_server:broadcastEvent(CpSiloUnloaderAreasEvent.new(wrapper.silo,data))
    elseif g_client then
        -- Do not apply a client's proposal before the server has accepted it.
        g_client:getServerConnection():sendEvent(CpSiloUnloaderAreasEvent.new(wrapper.silo,data))
    else
        return false
    end
    return true
end

function CpSiloUnloaderAreas.writeStream(streamId,data)
    streamWriteBool(streamId,data~=nil)
    if not data then return end
    for _,side in ipairs({'front','back'}) do
        streamWriteBool(streamId,data.enabled[side])
        streamWriteUIntN(streamId,#data[side],6)
        for _,p in ipairs(data[side]) do
            streamWriteFloat32(streamId,p.x);streamWriteFloat32(streamId,p.z)
        end
    end
end

function CpSiloUnloaderAreas.readStream(streamId)
    if not streamReadBool(streamId) then return nil end
    local data={enabled={}}
    for _,side in ipairs({'front','back'}) do
        data.enabled[side]=streamReadBool(streamId)
        data[side]={}
        local count=streamReadUIntN(streamId,6)
        for i=1,count do
            data[side][i]={x=streamReadFloat32(streamId),z=streamReadFloat32(streamId)}
        end
    end
    return data
end

CpSiloUnloaderAreasEvent = {}
local eventMt=Class(CpSiloUnloaderAreasEvent,Event)
InitEventClass(CpSiloUnloaderAreasEvent,'CpSiloUnloaderAreasEvent')
function CpSiloUnloaderAreasEvent.emptyNew() return Event.new(eventMt) end
function CpSiloUnloaderAreasEvent.new(silo,data)
    local self=CpSiloUnloaderAreasEvent.emptyNew()
    self.silo=silo;self.data=CpSiloUnloaderAreas.copy(data)
    return self
end
function CpSiloUnloaderAreasEvent:writeStream(streamId,connection)
    NetworkUtil.writeNodeObject(streamId,self.silo)
    CpSiloUnloaderAreas.writeStream(streamId,self.data)
end
function CpSiloUnloaderAreasEvent:readStream(streamId,connection)
    self.silo=NetworkUtil.readNodeObject(streamId)
    self.data=CpSiloUnloaderAreas.readStream(streamId)
    self:run(connection)
end
function CpSiloUnloaderAreasEvent:run(connection)
    local silo=self.silo
    if not silo or silo.isDeleted then return end
    local wrapper=g_bunkerSiloManager:getSiloWrapperByNode(silo.interactionTriggerNode)
    if not wrapper or wrapper.silo~=silo then return end
    if not connection:getIsServer() then
        if not self.data or not CpSiloUnloaderAreas.valid(self.data) or
            not g_currentMission:getHasPlayerPermission('hireAssistant',connection,silo:getOwnerFarmId()) then
            connection:sendEvent(CpSiloUnloaderAreasEvent.new(silo,silo.cpUnloaderAreas))
            return
        end
    end
    if not CpSiloUnloaderAreas.apply(silo,self.data) then return end
    if not connection:getIsServer() then
        g_server:broadcastEvent(CpSiloUnloaderAreasEvent.new(silo,silo.cpUnloaderAreas))
    end
end

-- Use the native silo object stream: it also covers late joins and streamed-in
-- placeables, without relying on vehicle ownership or local node IDs.
BunkerSilo.writeStream=Utils.appendedFunction(BunkerSilo.writeStream,function(silo,streamId,connection)
    if not connection:getIsServer() then CpSiloUnloaderAreas.writeStream(streamId,silo.cpUnloaderAreas) end
end)
BunkerSilo.readStream=Utils.appendedFunction(BunkerSilo.readStream,function(silo,streamId,connection)
    if connection:getIsServer() then CpSiloUnloaderAreas.apply(silo,CpSiloUnloaderAreas.readStream(streamId)) end
end)

BunkerSilo.registerSavegameXMLPaths=Utils.appendedFunction(BunkerSilo.registerSavegameXMLPaths,function(schema,basePath)
    for _,side in ipairs({'front','back'}) do
        local key=basePath..'.courseplayUnloaderAreas.'..side
        schema:register(XMLValueType.BOOL,key..'#enabled','Courseplay outside detection area enabled')
        schema:register(XMLValueType.INT,key..'#count','Courseplay detection point count')
        schema:register(XMLValueType.FLOAT,key..'.point(?)#x','Detection point X')
        schema:register(XMLValueType.FLOAT,key..'.point(?)#z','Detection point Z')
    end
end)
BunkerSilo.saveToXMLFile=Utils.appendedFunction(BunkerSilo.saveToXMLFile,function(silo,xmlFile,key)
    local data=silo.cpUnloaderAreas
    if not data then return end
    for _,side in ipairs({'front','back'}) do
        local areaKey=key..'.courseplayUnloaderAreas.'..side
        xmlFile:setValue(areaKey..'#enabled',data.enabled[side])
        xmlFile:setValue(areaKey..'#count',#data[side])
        for i,p in ipairs(data[side]) do
            local pointKey=string.format('%s.point(%d)',areaKey,i-1)
            xmlFile:setValue(pointKey..'#x',p.x);xmlFile:setValue(pointKey..'#z',p.z)
        end
    end
end)
BunkerSilo.loadFromXMLFile=Utils.appendedFunction(BunkerSilo.loadFromXMLFile,function(silo,xmlFile,key)
    if xmlFile:getValue(key..'.courseplayUnloaderAreas.front#count')==nil then return end
    local data={enabled={}}
    for _,side in ipairs({'front','back'}) do
        local areaKey=key..'.courseplayUnloaderAreas.'..side
        local count=xmlFile:getValue(areaKey..'#count',0)
        if count<0 or count>32 then return end
        data.enabled[side]=xmlFile:getValue(areaKey..'#enabled',false)
        data[side]={}
        for i=1,count do
            local pointKey=string.format('%s.point(%d)',areaKey,i-1)
            data[side][i]={x=xmlFile:getValue(pointKey..'#x'),z=xmlFile:getValue(pointKey..'#z')}
        end
    end
    CpSiloUnloaderAreas.apply(silo,data)
end)
