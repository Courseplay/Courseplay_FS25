--- Detached routing-only cuts for T junctions: a physical road end can meet an
--- interior waypoint on another road. Neither save data nor the editor is changed.
CpStreetVirtualJunctions=CpObject()
local function tangent(a,b)
    local dx,dz=b.x-a.x,b.z-a.z;local length=math.sqrt(dx*dx+dz*dz)
    if length<0.01 then return nil end
    return dx/length,dz/length
end
function CpStreetVirtualJunctions:init(model,surface,range)
    self.model=model;self.surface=surface;self.range=range or 30
    self.cells={};self.ends={};self.pairs={};self.cuts={};self.heights={}
    self.stats={connections=0,cuts=0,heightRejected=0};self.index=1
    local neighbors,owners={},{}
    for _,id in ipairs(model:getSegmentIds()) do
        local segment=model.segments[id]
        for i,pid in ipairs(segment.points) do
            neighbors[pid]=neighbors[pid] or {};owners[pid]=owners[pid] or {};owners[pid][id]=true
            if i>1 then neighbors[pid][segment.points[i-1]]=true end
            if i<#segment.points then neighbors[pid][segment.points[i+1]]=true end
        end
    end
    for pid,adjacent in pairs(neighbors) do
        local count,neighbor=0,nil
        for to in pairs(adjacent) do count=count+1;neighbor=to end
        if count==1 then
            self.ends[#self.ends+1]={id=pid,neighbor=neighbor,owners=owners[pid]}
        end
    end
    table.sort(self.ends,function(a,b) return a.id<b.id end)
    for _,id in ipairs(model:getSegmentIds()) do
        local segment=model.segments[id]
        for i,pid in ipairs(segment.points) do
            local count=0;for _ in pairs(neighbors[pid]) do count=count+1 end
            if count>=2 then
                local p=model.nodes[pid]
                local a=model.nodes[segment.points[math.max(1,i-1)]]
                local b=model.nodes[segment.points[math.min(#segment.points,i+1)]]
                local dx,dz=tangent(a,b)
                if dx then
                    local x,z=math.floor(p.x/self.range),math.floor(p.z/self.range)
                    self.cells[x]=self.cells[x] or {};self.cells[x][z]=self.cells[x][z] or {}
                    table.insert(self.cells[x][z],{id=pid,segment=id,index=i,dx=dx,dz=dz})
                end
            end
        end
    end
end
function CpStreetVirtualJunctions:height(id)
    local height=self.heights[id]
    if height~=nil then return height end
    local p=self.model.nodes[id]
    height=p.y
    if height==nil and self.surface then height=self.surface:resolve(p.x,p.z).height end
    self.heights[id]=height
    return height
end
function CpStreetVirtualJunctions:process(endpoint)
    local p=self.model.nodes[endpoint.id]
    local dx,dz=tangent(p,self.model.nodes[endpoint.neighbor])
    if not dx then return end
    local x,z=math.floor(p.x/self.range),math.floor(p.z/self.range)
    local closest={}
    for ix=x-1,x+1 do for iz=z-1,z+1 do
        for _,candidate in ipairs(self.cells[ix] and self.cells[ix][iz] or {}) do
            if not endpoint.owners[candidate.segment] and math.abs(dx*candidate.dx+dz*candidate.dz)<0.85 then
                local q=self.model.nodes[candidate.id]
                local distance=(q.x-p.x)^2+(q.z-p.z)^2
                local denominator=dx*candidate.dz-dz*candidate.dx
                local tx,tz=q.x-p.x,q.z-p.z
                local along=(tx*candidate.dz-tz*candidate.dx)/denominator
                local crossX,crossZ=p.x+along*dx,p.z+along*dz
                local offset=(q.x-crossX)^2+(q.z-crossZ)^2
                local old=closest[candidate.segment]
                -- The other road must lie beyond this physical end, not back
                -- inside its own road. Cut near the projected crossing, rather
                -- than joining every differently angled road in the search disk.
                if distance<=self.range*self.range and along<=2 and along>=-self.range and offset<=64 and
                    (not old or offset<old.offset or (offset==old.offset and candidate.id<old.point.id)) then
                    closest[candidate.segment]={point=candidate,distance=distance,offset=offset}
                end
            end
        end
    end end
    local ids={};for id in pairs(closest) do ids[#ids+1]=id end;table.sort(ids)
    for _,id in ipairs(ids) do
        local candidate=closest[id];local other=candidate.point.id
        local a,b=self:height(endpoint.id),self:height(other)
        -- Spatially crossing roads can be on different decks. No automatic
        -- connection without a usable height hint for both sides.
        if a~=nil and b~=nil and math.abs(a-b)<=math.min(3,1.5+math.sqrt(candidate.distance)*0.12) then
            self.pairs[endpoint.id]=self.pairs[endpoint.id] or {}
            self.pairs[other]=self.pairs[other] or {}
            if not self.pairs[endpoint.id][other] then self.stats.connections=self.stats.connections+1 end
            self.pairs[endpoint.id][other]=true;self.pairs[other][endpoint.id]=true
            self.cuts[id]=self.cuts[id] or {};self.cuts[id][candidate.point.index]=true
        else self.stats.heightRejected=self.stats.heightRejected+1 end
    end
end
function CpStreetVirtualJunctions:update()
    -- Bound endpoint batches. Spatial indexing prevents scanning the full map
    -- per endpoint; surface heights are cached by original stable waypoint ID.
    local last=math.min(#self.ends,self.index+15)
    for i=self.index,last do self:process(self.ends[i]) end
    self.index=last+1
    if self.index<=#self.ends then return false end
    local result=self.model:copy();result.segments={};result.nextSegmentId=1
    local sources={}
    for _,id in ipairs(self.model:getSegmentIds()) do
        local segment=self.model.segments[id];local points={segment.points[1]}
        for i=2,#segment.points do
            points[#points+1]=segment.points[i]
            if i==#segment.points or (self.cuts[id] and self.cuts[id][i]) then
                local fragment=result:addSegment(points,segment.direction);sources[fragment]=id
                if i<#segment.points then self.stats.cuts=self.stats.cuts+1 end
                points={segment.points[i]}
            end
        end
    end
    return true,result,self.pairs,sources,self.stats
end
