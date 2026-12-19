--- First street milestone: explicit directed connections and stable node IDs.
--- No changes to fieldwork courses; routes are detached temporary courses.
CpStreetNetwork=CpObject()
CpStreetNetwork.MAX_NODES=20000
CpStreetNetwork.MAX_ENTRY_DISTANCE=25
function CpStreetNetwork:init()
    self.nodes={};self.edges={};self.nextId=1;self.revision=0;self.nodeCount=0;self.splineImportDone=false
end
function CpStreetNetwork.isAvailable()
    return g_server~=nil and g_currentMission~=nil and
        not (g_currentMission.missionDynamicInfo and g_currentMission.missionDynamicInfo.isMultiplayer)
end
local function finite(n) return type(n)=='number' and n==n and math.abs(n)<1000000 end
function CpStreetNetwork:copy()
    local copy=CpStreetNetwork()
    for id,n in pairs(self.nodes) do copy.nodes[id]={id=id,x=n.x,y=n.y,z=n.z,name=n.name} end
    for id,edges in pairs(self.edges) do copy.edges[id]={};for to in pairs(edges) do copy.edges[id][to]=true end end
    copy.nextId=self.nextId;copy.revision=self.revision;copy.nodeCount=self.nodeCount;copy.splineImportDone=self.splineImportDone
    return copy
end
function CpStreetNetwork:getIds()
    if not self.sortedIds then
        self.sortedIds={};for id in pairs(self.nodes) do self.sortedIds[#self.sortedIds+1]=id end;table.sort(self.sortedIds)
    end
    return self.sortedIds
end
function CpStreetNetwork:add(x,z,y)
    if not finite(x) or not finite(z) or (y~=nil and not finite(y)) or self.nodeCount>=self.MAX_NODES then return nil end
    local id=self.nextId;self.nextId=id+1
    self.nodes[id]={id=id,x=x,y=y,z=z};self.edges[id]={};self.nodeCount=self.nodeCount+1;self.sortedIds=nil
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
    if self.nodes[id] then self.nodeCount=self.nodeCount-1 end
    self.nodes[id]=nil;self.edges[id]=nil;self.sortedIds=nil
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
        if id<1 or id%1~=0 or id>=self.nextId or not finite(n.x) or not finite(n.z) or (n.y~=nil and not finite(n.y)) or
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
    -- Heap rather than scanning all map nodes for every visited node.
    local heap={}
    local function less(a,b) return a.d<b.d or (a.d==b.d and a.id<b.id) end
    local function push(id,d)
        local item={id=id,d=d};local i=#heap+1
        while i>1 do
            local parent=math.floor(i/2)
            if not less(item,heap[parent]) then break end
            heap[i]=heap[parent];i=parent
        end
        heap[i]=item
    end
    local function pop()
        local first,last=heap[1],table.remove(heap)
        if #heap>0 then
            local i=1
            while i*2<=#heap do
                local child=i*2
                if child<#heap and less(heap[child+1],heap[child]) then child=child+1 end
                if not less(heap[child],last) then break end
                heap[i]=heap[child];i=child
            end
            heap[i]=last
        end
        return first.id
    end
    push(start,0)
    while #heap>0 do
        local current=pop()
        if not closed[current] then
            if current==goal then
                local backwards={goal}
                while backwards[#backwards]~=start do backwards[#backwards+1]=previous[backwards[#backwards]] end
                local path={};for i=#backwards,1,-1 do path[#path+1]=backwards[i] end
                return path
            end
            closed[current]=true
            for to in pairs(self.edges[current]) do
                local a,b=self.nodes[current],self.nodes[to]
                local d=dist[current]+math.sqrt((a.x-b.x)^2+(a.z-b.z)^2)
                if d<(dist[to] or math.huge) then dist[to],previous[to]=d,current;push(to,d) end
            end
        end
    end
    return nil
end
function CpStreetNetwork:route(x,z,dx,dz,goal)
    if not self.nodes[goal] or not self.nodes[goal].name then return nil,'CP_street_noTarget' end
    local start=self:nearest(x,z,self.MAX_ENTRY_DISTANCE+0.001)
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
    self.nodeCount=copy.nodeCount;self.sortedIds=nil;self.splineImportDone=copy.splineImportDone
    self.revision=self.revision+1;self.loadFailed=false;self.streetVirtualCache=nil
    return true
end
function CpStreetNetwork.schema()
    local schema=XMLSchema.new('CourseplayStreetNetwork')
    schema:register(XMLValueType.INT,'streetNetwork#version','Format version')
    schema:register(XMLValueType.STRING,'streetNetwork#mapId','Map ID')
    schema:register(XMLValueType.BOOL,'streetNetwork#splineImportDone','Map spline import completed')
    schema:register(XMLValueType.INT,'streetNetwork#nextId','Next stable node ID')
    schema:register(XMLValueType.INT,'streetNetwork.node(?)#id','Node ID')
    schema:register(XMLValueType.FLOAT,'streetNetwork.node(?)#x','World X')
    schema:register(XMLValueType.FLOAT,'streetNetwork.node(?)#z','World Z')
    schema:register(XMLValueType.FLOAT,'streetNetwork.node(?)#y','Optional road elevation')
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
    xml:setValue('streetNetwork#splineImportDone',self.splineImportDone)
    for i,id in ipairs(self:getIds()) do
        local key=string.format('streetNetwork.node(%d)',i-1);local n=self.nodes[id]
        xml:setValue(key..'#id',id);xml:setValue(key..'#x',n.x);xml:setValue(key..'#z',n.z)
        if n.y~=nil then xml:setValue(key..'#y',n.y) end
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
    draft.splineImportDone=xml:getValue('streetNetwork#splineImportDone',false)
    xml:iterate('streetNetwork.node',function(_,key)
        local id=xml:getValue(key..'#id')
        if not id or draft.nodes[id] or draft.nodeCount>=self.MAX_NODES then valid=false;return end
        draft.nodes[id]={id=id,x=xml:getValue(key..'#x'),y=xml:getValue(key..'#y'),z=xml:getValue(key..'#z'),name=xml:getValue(key..'#name')}
        draft.edges[id]={};draft.nodeCount=draft.nodeCount+1;draft.sortedIds=nil
        xml:iterate(key..'.edge',function(_,edgeKey)
            local to=xml:getValue(edgeKey..'#to');if to then draft.edges[id][to]=true else valid=false end
        end)
    end)
    xml:delete()
    if valid and draft:validate() then self:apply(draft)
    else self.loadFailed=true;Logging.warning('[Courseplay] Invalid or incompatible street network; file was not loaded and will not be overwritten.') end
end

--- Find an actual drawn connection, not a nearby unrelated point.
function CpStreetNetwork:nearestEdge(x,z,range)
    local from,to,best=nil,nil,(range or 1.5)^2
    for a,edges in pairs(self.edges) do
        local p=self.nodes[a]
        for b in pairs(edges) do
            if a<b or not self.edges[b][a] then
                local q=self.nodes[b];local dx,dz=q.x-p.x,q.z-p.z
                local length=dx*dx+dz*dz
                if length>0 then
                    local t=math.max(0,math.min(1,((x-p.x)*dx+(z-p.z)*dz)/length))
                    local d=(x-p.x-t*dx)^2+(z-p.z-t*dz)^2
                    if d<best then from,to,best=math.min(a,b),math.max(a,b),d end
                end
            end
        end
    end
    return from,to
end
function CpStreetNetwork:cycleDirection(a,b)
    if not self.nodes[a] or not self.nodes[b] or (not self.edges[a][b] and not self.edges[b][a]) then return false end
    if self.edges[a][b] and self.edges[b][a] then self.edges[b][a]=nil
    elseif self.edges[a][b] then self.edges[a][b]=nil;self.edges[b][a]=true
    else self.edges[a][b]=true end
    return true
end
