--- Street-local surface resolver. Horizontal graph geometry stays two-dimensional;
--- elevation selects the road level before a short downward physics query.
--- No dependency on AutoDrive and no changes to common terrain functions.
CpStreetSurface=CpObject()
local CELL=20
local function finite(n) return type(n)=='number' and n==n and math.abs(n)<1000000 end
local function insert(grid,a,b)
    if not finite(a.y) or not finite(b.y) then return end
    local edge={a=a,b=b}
    local steps=math.max(1,math.ceil(math.max(math.abs(a.x-b.x),math.abs(a.z-b.z))/10))
    if steps>10000 then return end
    local seen={}
    for i=0,steps do
        local x=math.floor((a.x+(b.x-a.x)*i/steps)/CELL)
        local z=math.floor((a.z+(b.z-a.z)*i/steps)/CELL)
        seen[x]=seen[x] or {}
        if not seen[x][z] then
            seen[x][z]=true;grid[x]=grid[x] or {};grid[x][z]=grid[x][z] or {}
            table.insert(grid[x][z],edge)
        end
    end
end
function CpStreetSurface:init(network,startHeight)
    self.grid={};self.splineGrid={};self.cache={};self.lastHeight=startHeight
    self.queries=0;self.misses=0;self.legacyHints=0;self.ambiguous=0
    local missing=false
    for id,a in pairs(network.nodes) do
        if not finite(a.y) then missing=true end
        for to in pairs(network.edges[id] or {}) do insert(self.grid,a,network.nodes[to]) end
    end
    -- Old savegames contain only X/Z. Recover hints from live map splines,
    -- without changing IDs, directions, user edits, or the saved graph.
    local ai=g_currentMission.aiSystem
    local splines=missing and ai and ai.getRoadSplines and ai:getRoadSplines() or {}
    local seen={};local budget=100000
    for key,value in pairs(splines) do
        local spline=type(value)=='number' and value or key
        if type(spline)=='number' and not seen[spline] and budget>0 then
            seen[spline]=true
            local ok,length=pcall(getSplineLength,spline)
            if ok and finite(length) and length>0 then
                local steps=math.ceil(length/6);local previous
                for i=0,math.min(steps,budget-1) do
                    local valid,x,y,z=pcall(getSplinePosition,spline,i/steps)
                    if valid and finite(x) and finite(y) and finite(z) then
                        local p={x=x,y=y,z=z}
                        if previous then insert(self.splineGrid,previous,p) end
                        previous=p
                    else previous=nil end
                    budget=budget-1
                end
            end
        end
    end
end
function CpStreetSurface:hint(grid,x,z,reference)
    local best,bestScore=nil,math.huge
    local cx,cz=math.floor(x/CELL),math.floor(z/CELL)
    for ix=cx-1,cx+1 do
        for iz=cz-1,cz+1 do
            for _,edge in ipairs(grid[ix] and grid[ix][iz] or {}) do
                local a,b=edge.a,edge.b;local dx,dz=b.x-a.x,b.z-a.z
                local length=dx*dx+dz*dz
                local t=length>0 and math.max(0,math.min(1,((x-a.x)*dx+(z-a.z)*dz)/length)) or 0
                local distance=(x-a.x-dx*t)^2+(z-a.z-dz*t)^2
                local height=a.y+(b.y-a.y)*t
                -- Nearby stacked roads need vertical continuity as well as X/Z.
                local score=distance+(reference and math.min(100,(height-reference)^2)*0.25 or 0)
                if distance<=30*30 and score<bestScore then best,bestScore=height,score end
            end
        end
    end
    return best
end
function CpStreetSurface:rayHit(id,x,y,z,distance,nx,ny,nz)
    if not finite(y) or not ny or ny<0.25 then return true end
    if CollisionFlag.getHasGroupFlagSet(id,CollisionFlag.VEHICLE) or
        CollisionFlag.getHasGroupFlagSet(id,CollisionFlag.TRAFFIC_VEHICLE) then return true end
    local delta=math.abs(y-self.expected)
    if delta<=4 and delta<self.bestDelta then
        self.hit={height=y,nx=nx,ny=ny,nz=nz};self.bestDelta=delta
    end
    return true -- inspect all surfaces; the highest deck is not always ours
end
function CpStreetSurface:resolve(x,z)
    local key=string.format('%.3f/%.3f',x,z)
    if self.cache[key] then return self.cache[key] end
    local reference=self.lastHeight
    local expected=self:hint(self.grid,x,z,reference)
    if not expected then
        expected=self:hint(self.splineGrid,x,z,reference)
        if expected then self.legacyHints=self.legacyHints+1 end
    end
    if not expected then
        self.ambiguous=self.ambiguous+1
        expected=getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,x,0,z)
    end
    self.expected=expected;self.hit=nil;self.bestDelta=math.huge;self.queries=self.queries+1
    local mask=CollisionFlag.DEFAULT+CollisionFlag.ROAD+CollisionFlag.TERRAIN
    raycastAll(x,expected+4,z,0,-1,0,8,'rayHit',self,mask)
    local result=self.hit
    if not result then
        -- Keep the known road level on a missed ray; never silently drop a
        -- bridge onto the terrain below. Missing/uncertain hints are logged.
        result={height=expected,nx=0,ny=1,nz=0,fallback=true};self.misses=self.misses+1
    end
    self.lastHeight=result.height;self.cache[key]=result
    return result
end
