--- First street milestone: explicit directed connections and stable node IDs.
--- No changes to fieldwork courses; routes are detached temporary courses.
CpStreetNetwork=CpObject()
CpStreetNetwork.MAX_NODES=1024
function CpStreetNetwork:init()
    self.nodes={};self.edges={};self.nextId=1;self.revision=0
end
function CpStreetNetwork.isAvailable()
    return g_server~=nil and g_currentMission~=nil and
        not (g_currentMission.missionDynamicInfo and g_currentMission.missionDynamicInfo.isMultiplayer)
end
local function finite(n) return type(n)=='number' and n==n and math.abs(n)<1000000 end
function CpStreetNetwork:copy()
    local copy=CpStreetNetwork()
    for id,n in pairs(self.nodes) do copy.nodes[id]={id=id,x=n.x,z=n.z,name=n.name} end
    for id,edges in pairs(self.edges) do copy.edges[id]={};for to in pairs(edges) do copy.edges[id][to]=true end end
    copy.nextId=self.nextId;copy.revision=self.revision
    return copy
end
function CpStreetNetwork:getIds()
    local ids={};for id in pairs(self.nodes) do ids[#ids+1]=id end;table.sort(ids);return ids
end
function CpStreetNetwork:add(x,z)
    if not finite(x) or not finite(z) or #self:getIds()>=self.MAX_NODES then return nil end
    local id=self.nextId;self.nextId=id+1
    self.nodes[id]={id=id,x=x,z=z};self.edges[id]={}
    return id
end
function CpStreetNetwork:nearest(x,z,range)
    local best,distance=nil,(range or math.huge)^2
    for _,id in ipairs(self:getIds()) do
        local n=self.nodes[id];local d=(n.x-x)^2+(n.z-z)^2
        if d<distance then best,distance=id,d end
    end
    return best,math.sqrt(distance)
end
function CpStreetNetwork:connect(from,to,both)
    local a,b=self.nodes[from],self.nodes[to]
    if not a or not b or from==to or (a.x-b.x)^2+(a.z-b.z)^2<0.25 then return false end
    self.edges[from][to]=true
    if both then self.edges[to][from]=true end
    return true
end
function CpStreetNetwork:remove(id)
    self.nodes[id]=nil;self.edges[id]=nil
    for _,edges in pairs(self.edges) do edges[id]=nil end
end
function CpStreetNetwork:setTarget(id,name)
    if not self.nodes[id] or type(name)~='string' then return false end
    name=name:gsub('[%c]',''):match('^%s*(.-)%s*$')
    if #name>80 then return false end
    self.nodes[id].name=name~='' and name or nil
    return true
end
function CpStreetNetwork:validate()
    local ids=self:getIds()
    if #ids>self.MAX_NODES or not finite(self.nextId) or self.nextId<1 or self.nextId%1~=0 then return false end
    for _,id in ipairs(ids) do
        local n=self.nodes[id]
        if id<1 or id%1~=0 or id>=self.nextId or not finite(n.x) or not finite(n.z) or
            (n.name~=nil and (type(n.name)~='string' or #n.name>80)) then return false end
        for to in pairs(self.edges[id] or {}) do
            local b=self.nodes[to]
            if not b or to==id or (n.x-b.x)^2+(n.z-b.z)^2<0.25 then return false end
        end
    end
    return true
end
--- Dijkstra on explicit edges only. Disconnected roads are never joined by
--- proximity; that would silently send vehicles across fields or buildings.
function CpStreetNetwork:path(start,goal)
    if not self.nodes[start] or not self.nodes[goal] then return nil end
    local dist,previous,closed={[start]=0},{},{}
    local ids=self:getIds()
    while true do
        local current,best=nil,math.huge
        for _,id in ipairs(ids) do if not closed[id] and (dist[id] or math.huge)<best then current,best=id,dist[id] end end
        if not current then return nil end
        if current==goal then break end
        closed[current]=true
        for to in pairs(self.edges[current]) do
            local a,b=self.nodes[current],self.nodes[to]
            local d=best+math.sqrt((a.x-b.x)^2+(a.z-b.z)^2)
            if d<(dist[to] or math.huge) then dist[to],previous[to]=d,current end
        end
    end
    local path={goal}
    while path[1]~=start do table.insert(path,1,previous[path[1]]) end
    return path
end
function CpStreetNetwork:route(x,z,dx,dz,goal)
    if not self.nodes[goal] or not self.nodes[goal].name then return nil,'CP_street_noTarget' end
    local start=self:nearest(x,z,6)
    if not start then return nil,'CP_street_nearStart' end
    local path=self:path(start,goal)
    if not path or #path<2 then return nil,'CP_street_noRoute' end
    local a,b=self.nodes[path[1]],self.nodes[path[2]]
    local vx,vz=b.x-a.x,b.z-a.z;local length=math.sqrt(vx*vx+vz*vz)
    if dx and (dx*vx+dz*vz)/length<0.7 then return nil,'CP_street_alignment' end
    local points={}
    for i=1,#path-1 do
        a,b=self.nodes[path[i]],self.nodes[path[i+1]]
        length=math.sqrt((b.x-a.x)^2+(b.z-a.z)^2)
        local steps=math.max(1,math.ceil(length/2))
        if #points+steps>20000 then return nil,'CP_street_noRoute' end
        for j=0,steps-1 do points[#points+1]={x=a.x+(b.x-a.x)*j/steps,z=a.z+(b.z-a.z)*j/steps} end
    end
    b=self.nodes[goal];points[#points+1]={x=b.x,z=b.z}
    return points
end
function CpStreetNetwork:hasActiveDriver()
    for _,v in pairs(g_currentMission.vehicleSystem and g_currentMission.vehicleSystem.vehicles or {}) do
        if v.getIsCpActive and v:getIsCpActive() and v:getJob().is_a and v:getJob():is_a(CpAIJobStreet) then return true end
    end
    return false
end
function CpStreetNetwork:apply(draft)
    if not self.isAvailable() or self:hasActiveDriver() or not draft:validate() then return false end
    local copy=draft:copy()
    self.nodes,self.edges,self.nextId=copy.nodes,copy.edges,copy.nextId
    self.revision=self.revision+1;self.loadFailed=false
    return true
end
function CpStreetNetwork.schema()
    local schema=XMLSchema.new('CourseplayStreetNetwork')
    schema:register(XMLValueType.INT,'streetNetwork#version','Format version')
    schema:register(XMLValueType.STRING,'streetNetwork#mapId','Map ID')
    schema:register(XMLValueType.INT,'streetNetwork#nextId','Next stable node ID')
    schema:register(XMLValueType.INT,'streetNetwork.node(?)#id','Node ID')
    schema:register(XMLValueType.FLOAT,'streetNetwork.node(?)#x','World X')
    schema:register(XMLValueType.FLOAT,'streetNetwork.node(?)#z','World Z')
    schema:register(XMLValueType.STRING,'streetNetwork.node(?)#name','Target name')
    schema:register(XMLValueType.INT,'streetNetwork.node(?).edge(?)#to','Destination node ID')
    return schema
end
function CpStreetNetwork:save(directory,mapId)
    if not self.isAvailable() or not directory or self.loadFailed then return end
    local xml=XMLFile.create('cpStreetNetwork',directory..'/CourseplayStreetNetwork.xml','streetNetwork',self.schema())
    if not xml then return end
    xml:setValue('streetNetwork#version',1);xml:setValue('streetNetwork#mapId',mapId)
    xml:setValue('streetNetwork#nextId',self.nextId)
    for i,id in ipairs(self:getIds()) do
        local key=string.format('streetNetwork.node(%d)',i-1);local n=self.nodes[id]
        xml:setValue(key..'#id',id);xml:setValue(key..'#x',n.x);xml:setValue(key..'#z',n.z)
        if n.name then xml:setValue(key..'#name',n.name) end
        local toIds={};for to in pairs(self.edges[id]) do toIds[#toIds+1]=to end;table.sort(toIds)
        for j,to in ipairs(toIds) do xml:setValue(string.format('%s.edge(%d)#to',key,j-1),to) end
    end
    xml:save();xml:delete()
end
function CpStreetNetwork:load(directory,mapId)
    if not self.isAvailable() or not directory then return end
    local xml=XMLFile.loadIfExists('cpStreetNetwork',directory..'/CourseplayStreetNetwork.xml',self.schema())
    if not xml then return end
    local draft=CpStreetNetwork()
    local valid=xml:getValue('streetNetwork#version')==1 and xml:getValue('streetNetwork#mapId')==mapId
    draft.nextId=xml:getValue('streetNetwork#nextId',1)
    xml:iterate('streetNetwork.node',function(_,key)
        local id=xml:getValue(key..'#id')
        if not id or draft.nodes[id] or #draft:getIds()>=self.MAX_NODES then valid=false;return end
        draft.nodes[id]={id=id,x=xml:getValue(key..'#x'),z=xml:getValue(key..'#z'),name=xml:getValue(key..'#name')}
        draft.edges[id]={}
        xml:iterate(key..'.edge',function(_,edgeKey)
            local to=xml:getValue(edgeKey..'#to');if to then draft.edges[id][to]=true else valid=false end
        end)
    end)
    xml:delete()
    if valid and draft:validate() then self:apply(draft)
    else self.loadFailed=true;Logging.warning('[Courseplay] Invalid or incompatible street network; file was not loaded and will not be overwritten.') end
end
