--- Segment editing backend. Detached from the live network and editor until
--- the next UI milestone. Topology is shared point IDs, never coordinate proximity.
CpStreetSegmentModel=CpObject()
CpStreetSegmentModel.FORWARD=1
CpStreetSegmentModel.REVERSE=2
CpStreetSegmentModel.BOTH=3
function CpStreetSegmentModel:init()
    self.nodes={};self.segments={};self.nextSegmentId=1;self.nextPointId=1
end
local function edgeKey(a,b) return math.min(a,b)..':'..math.max(a,b) end
local function copyArray(points)
    local out={};for i,id in ipairs(points) do out[i]=id end;return out
end
function CpStreetSegmentModel:getSegmentIds()
    local ids={};for id in pairs(self.segments) do ids[#ids+1]=id end;table.sort(ids);return ids
end
function CpStreetSegmentModel:addSegment(points,direction)
    local id=self.nextSegmentId;self.nextSegmentId=id+1
    self.segments[id]={id=id,points=copyArray(points),direction=direction}
    return id
end
function CpStreetSegmentModel.fromNetwork(network,explicitBoundaries)
    if not network:validate() then return nil end
    local model=CpStreetSegmentModel()
    model.nextPointId=network.nextId;model.sourceRevision=network.revision;model.splineImportDone=network.splineImportDone
    for id,n in pairs(network.nodes) do model.nodes[id]={id=id,x=n.x,y=n.y,z=n.z,name=n.name} end
    local neighbors={}
    for id in pairs(network.nodes) do neighbors[id]={} end
    for a,edges in pairs(network.edges) do
        for b in pairs(edges) do neighbors[a][b]=true;neighbors[b][a]=true end
    end
    local lists,boundary={},{}
    local function permissions(a,b)
        return network.edges[a][b]==true,network.edges[b][a]==true
    end
    for id,n in pairs(network.nodes) do
        local list={};for to in pairs(neighbors[id]) do list[#list+1]=to end;table.sort(list);lists[id]=list
        boundary[id]=#list~=2 or n.name~=nil or (explicitBoundaries and explicitBoundaries[id])==true
        if #list==2 and not boundary[id] then
            local forward,reverse=permissions(list[1],id)
            local nextForward,nextReverse=permissions(id,list[2])
            boundary[id]=forward~=nextForward or reverse~=nextReverse
        end
    end
    local visited={}
    local function emit(first,second)
        local forward,reverse=permissions(first,second)
        local direction=forward and (reverse and model.BOTH or model.FORWARD) or model.REVERSE
        local points={first,second};visited[edgeKey(first,second)]=true
        local previous,current=first,second
        while current~=first and not boundary[current] do
            local list=lists[current];local nextPoint=list[1]~=previous and list[1] or list[2]
            if not nextPoint or visited[edgeKey(current,nextPoint)] then break end
            visited[edgeKey(current,nextPoint)]=true
            points[#points+1]=nextPoint;previous,current=current,nextPoint
        end
        if points[1]==points[#points] then
            -- A closed ring needs two distinct entry/exit segments for the
            -- graph pathfinder, not a single edge with identical endpoints.
            local middle=math.floor(#points/2)
            local a,b={},{}
            for i=1,middle do a[#a+1]=points[i] end
            for i=middle,#points do b[#b+1]=points[i] end
            model:addSegment(a,direction);model:addSegment(b,direction)
        else model:addSegment(points,direction) end
    end
    local ids=network:getIds()
    for _,id in ipairs(ids) do
        if boundary[id] then
            for _,to in ipairs(lists[id]) do if not visited[edgeKey(id,to)] then emit(id,to) end end
        end
    end
    for _,id in ipairs(ids) do
        for _,to in ipairs(lists[id]) do if not visited[edgeKey(id,to)] then emit(id,to) end end
    end
    return model
end
function CpStreetSegmentModel:validate()
    if type(self.nextPointId)~='number' or self.nextPointId<1 or self.nextPointId%1~=0 then return false end
    if type(self.nextSegmentId)~='number' or self.nextSegmentId<1 or self.nextSegmentId%1~=0 then return false end
    for id,p in pairs(self.nodes) do
        if p.y~=nil and (type(p.y)~='number' or p.y~=p.y or math.abs(p.y)>=1000000) then return false end
        if type(id)~='number' or id<1 or id%1~=0 or id>=self.nextPointId or
            type(p.x)~='number' or type(p.z)~='number' or p.x~=p.x or p.z~=p.z or
            math.abs(p.x)>=1000000 or math.abs(p.z)>=1000000 then return false end
    end
    local seen={}
    for id,segment in pairs(self.segments) do
        if type(id)~='number' or id<1 or id%1~=0 or id>=self.nextSegmentId or #segment.points<2 or
            (segment.direction~=self.FORWARD and segment.direction~=self.REVERSE and segment.direction~=self.BOTH) then return false end
        local pointsSeen={}
        for i,pointId in ipairs(segment.points) do
            local p=self.nodes[pointId]
            if not p or type(p.x)~='number' or type(p.z)~='number' or p.x~=p.x or p.z~=p.z or
                math.abs(p.x)>=1000000 or math.abs(p.z)>=1000000 or pointsSeen[pointId] then return false end
            pointsSeen[pointId]=true
            if i>1 then
                local previous=segment.points[i-1];local q=self.nodes[previous]
                local key=edgeKey(previous,pointId)
                if seen[key] or (p.x-q.x)^2+(p.z-q.z)^2<0.25 then return false end
                seen[key]=true
            end
        end
    end
    return true
end
function CpStreetSegmentModel:copy()
    local copy=CpStreetSegmentModel()
    copy.nextPointId=self.nextPointId;copy.nextSegmentId=self.nextSegmentId
    copy.sourceRevision=self.sourceRevision;copy.splineImportDone=self.splineImportDone
    for id,p in pairs(self.nodes) do copy.nodes[id]={id=id,x=p.x,y=p.y,z=p.z,name=p.name} end
    for id,s in pairs(self.segments) do copy.segments[id]={id=id,direction=s.direction,points=copyArray(s.points)} end
    return copy
end
function CpStreetSegmentModel:split(id,index)
    local s=self.segments[id]
    if not s or type(index)~='number' or index%1~=0 or index<=1 or index>=#s.points then return nil end
    local first,second={},{}
    for i=1,index do first[#first+1]=s.points[i] end
    for i=index,#s.points do second[#second+1]=s.points[i] end
    local newId=self:addSegment(second,s.direction);s.points=first
    return newId
end
function CpStreetSegmentModel:setDirection(id,direction)
    local s=self.segments[id]
    if not s or (direction~=self.FORWARD and direction~=self.REVERSE and direction~=self.BOTH) then return false end
    s.direction=direction;return true
end
function CpStreetSegmentModel:merge(firstId,secondId)
    local a,b=self.segments[firstId],self.segments[secondId]
    if not a or not b or firstId==secondId or a.direction~=b.direction or a.points[#a.points]~=b.points[1] then return false end
    local join=b.points[1]
    -- Do not hide a junction or named destination inside a merged segment.
    if self.nodes[join].name then return false end
    for id,s in pairs(self.segments) do
        if id~=firstId and id~=secondId then
            for _,pointId in ipairs(s.points) do if pointId==join then return false end end
        end
    end
    local merged=copyArray(a.points)
    for i=2,#b.points do merged[#merged+1]=b.points[i] end
    local old=a.points;a.points=merged;self.segments[secondId]=nil
    if not self:validate() then a.points=old;self.segments[secondId]=b;return false end
    return true
end
function CpStreetSegmentModel:movePoint(id,x,z)
    local p=self.nodes[id];if not p then return false end
    local oldX,oldY,oldZ=p.x,p.y,p.z;p.x,p.y,p.z=x,nil,z
    if not self:validate() then p.x,p.y,p.z=oldX,oldY,oldZ;return false end
    return true
end
function CpStreetSegmentModel:remove(id)
    if not self.segments[id] then return false end
    self.segments[id]=nil;return true
end
function CpStreetSegmentModel:toNetwork()
    if not self:validate() then return nil end
    local network=CpStreetNetwork()
    network.nextId=self.nextPointId;network.splineImportDone=self.splineImportDone or false
    for id,p in pairs(self.nodes) do
        network.nodes[id]={id=id,x=p.x,y=p.y,z=p.z,name=p.name};network.edges[id]={};network.nodeCount=network.nodeCount+1
    end
    for _,s in pairs(self.segments) do
        for i=1,#s.points-1 do
            local a,b=s.points[i],s.points[i+1]
            if s.direction==self.FORWARD or s.direction==self.BOTH then network:connect(a,b,false) end
            if s.direction==self.REVERSE or s.direction==self.BOTH then network:connect(b,a,false) end
        end
    end
    return network
end

function CpStreetSegmentModel:addPoint(x,z)
    if type(x)~='number' or type(z)~='number' or x~=x or z~=z or math.abs(x)>=1000000 or math.abs(z)>=1000000 then return nil end
    local id=self.nextPointId;self.nextPointId=id+1
    self.nodes[id]={id=id,x=x,z=z}
    return id
end
function CpStreetSegmentModel:insertPoint(segmentId,index,x,z)
    local segment=self.segments[segmentId]
    if not segment or type(index)~='number' or index%1~=0 or index<2 or index>#segment.points then return nil end
    local id=self:addPoint(x,z);if not id then return nil end
    table.insert(segment.points,index,id)
    if not self:validate() then table.remove(segment.points,index);self.nodes[id]=nil;return nil end
    return id
end
