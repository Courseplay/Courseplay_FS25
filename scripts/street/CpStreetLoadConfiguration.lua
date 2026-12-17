--- Persistent, vehicle-bound litre configuration. Only plain values are saved;
--- live objects are resolved from the current consist at validation time.
CpStreetLoadConfiguration={}
local C=CpStreetLoadConfiguration
function C.copy(config)
    local copy={initialized=config.initialized,trips=config.trips or 0,entries={}}
    for i,e in ipairs(config.entries or {}) do
        local row={};for k,v in pairs(e) do row[k]=v end;copy.entries[i]=row
    end
    return copy
end
function C.identity(unit)
    local o=unit.object
    local id=o.getUniqueId and o:getUniqueId() or o.uniqueId
    return id and tostring(id),o.configFileName or ''
end
function C.key(id,index) return tostring(id)..':'..index end
function C.signature(vehicle)
    local parts={}
    for _,u in ipairs(CpStreetTransport.getUnits(vehicle)) do
        local id,file=C.identity(u)
        parts[#parts+1]=C.key(id or tostring(u.object),u.index)..':'..file..':'..math.floor(u.object:getFillUnitCapacity(u.index))
    end
    return table.concat(parts,'|')
end
function C.capture(vehicle,config)
    local saved={}
    for _,e in ipairs(config.entries or {}) do saved[C.key(e.id,e.index)]=e end
    local records={}
    for i,u in ipairs(CpStreetTransport.getUnits(vehicle)) do
        local id,file=C.identity(u);local capacity=math.floor(u.object:getFillUnitCapacity(u.index))
        local previous=id and saved[C.key(id,u.index)]
        local e=previous and previous.file==file and C.copy({entries={previous}}).entries[1] or
            {id=id,file=file,index=u.index,cargo='',minimum=0,maximum=capacity}
        records[i]={unit=u,entry=e,capacity=capacity}
    end
    return records
end
function C.sameConsist(a,b)
    if #a~=#b then return false end
    for i,r in ipairs(a) do
        if r.unit.object~=b[i].unit.object or r.unit.index~=b[i].unit.index or r.capacity~=b[i].capacity then return false end
    end
    return true
end
function C.supported(unit)
    local ids={}
    for id,supported in pairs(unit.object:getFillUnitSupportedFillTypes(unit.index) or {}) do
        if supported and id>0 and g_fillTypeManager:getFillTypeByIndex(id) then ids[#ids+1]=id end
    end
    table.sort(ids,function(a,b) return g_fillTypeManager:getFillTypeByIndex(a).title<g_fillTypeManager:getFillTypeByIndex(b).title end)
    return ids
end
function C.plan(vehicle,config)
    local records=C.capture(vehicle,config);local plan={}
    if not config.initialized or #records==0 or #records>128 then return nil,'unconfigured consist' end
    for i,r in ipairs(records) do
        local e,u=r.entry,r.unit
        if not e.id or e.cargo=='' then return nil,'unconfigured compartment' end
        if e.cargo=='NONE' then
            if u.object:getFillUnitFillLevel(u.index)>0.01 then return nil,'excluded compartment contains cargo' end
        else
            local fillType=g_fillTypeManager:getFillTypeIndexByName(e.cargo)
            if not fillType or fillType<=0 or not u.object:getFillUnitSupportsFillType(u.index,fillType) then return nil,'unsupported cargo' end
            if e.minimum<0 or e.maximum<=0 or e.minimum>e.maximum or e.maximum>r.capacity then return nil,'invalid litre limits' end
            if u.object:getFillUnitFillLevel(u.index)>0.01 and u.object:getFillUnitFillType(u.index)~=fillType then return nil,'different cargo in compartment' end
            local maximum=e.maximum
            plan[#plan+1]={object=u.object,index=u.index,nodes=u.nodes,slot=i,fillType=fillType,
                min=math.min(e.minimum,maximum)/r.capacity,max=maximum/r.capacity,
                minimumLitres=math.min(e.minimum,maximum),maximumLitres=maximum,capacity=r.capacity}
        end
    end
    if #plan==0 then return nil,'no cargo configured' end
    plan.consistSignature=C.signature(vehicle)
    return plan
end
function C.parseNumber(text,maximum)
    text=tostring(text or ''):gsub('%s','')
    if not text:match('^%d+$') then return nil end
    local value=tonumber(text)
    if not value or value~=value or value==math.huge then return nil end
    return math.min(value,math.floor(maximum))
end
local function hex(s) return (s:gsub('.',function(c) return string.format('%02x',c:byte()) end)) end
local function unhex(s)
    if #s%2~=0 or s:find('[^%da-f]') then return nil end
    return (s:gsub('..',function(c) return string.char(tonumber(c,16)) end))
end
function C.encode(config)
    local rows={'L1',tostring(config.trips or 0),config.initialized and '1' or '0'}
    for _,e in ipairs(config.entries or {}) do
        rows[#rows+1]=table.concat({hex(e.id or ''),hex(e.file or ''),e.index,e.cargo or '',e.minimum,e.maximum},',')
    end
    return table.concat(rows,'|')
end
function C.decode(text)
    local empty={initialized=false,trips=0,entries={}}
    if not text or #text>60000 then return empty end
    local parts={};for part in (text..'|'):gmatch('(.-)|') do parts[#parts+1]=part end
    if parts[1]~='L1' or (parts[3]~='0' and parts[3]~='1') or #parts>131 then return empty end
    local trips=C.parseNumber(parts[2],100000);if not trips then return empty end
    local config={initialized=parts[3]=='1',trips=trips,entries={}};local seen={}
    for i=4,#parts do
        local id,file,index,cargo,minimum,maximum=parts[i]:match('^([^,]*),([^,]*),(%d+),([%w_]*),(%d+),(%d+)$')
        if not id then return empty end
        id,file,index=unhex(id),unhex(file),tonumber(index)
        minimum,maximum=tonumber(minimum),tonumber(maximum)
        if not id or not file or id=='' or index<1 or index>1024 or minimum>maximum or maximum>1000000000 then return empty end
        local key=C.key(id,index);if seen[key] then return empty end;seen[key]=true
        config.entries[#config.entries+1]={id=id,file=file,index=index,cargo=cargo,minimum=minimum,maximum=maximum}
    end
    return config
end

--- Uses the existing settings STRING field, so no additional savegame XML
--- schema is required. Stream and clone use the same validated representation.
CpStreetLoadConfigurationParameter=CpObject(AIParameterSettingList)
function CpStreetLoadConfigurationParameter:init(data,...)
    AIParameterSettingList.init(self,data,...)
    self.config={initialized=false,trips=0,entries={}}
end
function CpStreetLoadConfigurationParameter:clone(...) return CpStreetLoadConfigurationParameter(self.data,...) end
function CpStreetLoadConfigurationParameter:refresh() end
function CpStreetLoadConfigurationParameter:getValue() return C.encode(self.config or {entries={}}) end
function CpStreetLoadConfigurationParameter:getString() return g_i18n:getText('CP_street_configure') end
function CpStreetLoadConfigurationParameter:getCanBeChanged() return false end
function CpStreetLoadConfigurationParameter:copy(other) self.config=C.copy(other.config) end
function CpStreetLoadConfigurationParameter:saveToXMLFile(xml,key) xml:setString(key..'#currentValue',self:getValue()) end
function CpStreetLoadConfigurationParameter:loadFromXMLFile(xml,key) self.config=C.decode(xml:getString(key..'#currentValue')) end
function CpStreetLoadConfigurationParameter:writeStreamInternal(stream) streamWriteString(stream,self:getValue()) end
function CpStreetLoadConfigurationParameter:readStreamInternal(stream) self.config=C.decode(streamReadString(stream)) end
function CpStreetLoadConfigurationParameter:resetToLoadedValue() end
