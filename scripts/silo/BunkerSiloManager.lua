--- Links all placed bunker silos to the silo wrappers.
---@class BunkerSiloManager
BunkerSiloManager = CpObject()

function BunkerSiloManager:init()
	self.silos = {}	
end

function BunkerSiloManager:addBunkerSilo(silo)
    self.kitNextCheck=nil
	local triggerNode = silo.interactionTriggerNode
	if triggerNode then
		self.silos[triggerNode] = CpBunkerSilo(silo)
        -- The combined work list can already exist before MP streaming finishes
        -- (also when there are no kit modules). Keep late native silos visible
        -- without rebuilding unrelated kit groups or stopping their workers.
        if self.kitWorkSilos then
            self.kitWorkSilos[triggerNode] =
                (self.kitMemberWrappers and self.kitMemberWrappers[triggerNode]) or self.silos[triggerNode]
        end
	end
end

function BunkerSiloManager:removeBunkerSilo(silo)
    -- Invalidate before the native silo is deleted, not on the next scan.
    if self.kitMemberWrappers and self.kitMemberWrappers[silo.interactionTriggerNode] then self:invalidateKitOperational()end
    self.kitNextCheck=nil
	local triggerNode = silo.interactionTriggerNode
	if triggerNode and self.silos[triggerNode] then
		self.silos[triggerNode]:delete()
		self.silos[triggerNode] = nil
        -- A removed native wrapper must not survive in the cached map/work list.
        -- Kit-member removal already invalidates its whole group above.
        if self.kitWorkSilos then self.kitWorkSilos[triggerNode] = nil end
	end
end

--- Draws all bunker silos onto the ai map.
---@param map table map to draw to.
---@param selectedBunkerSilo CpBunkerSilo silo that gets highlighted.
function BunkerSiloManager:drawSilos(map, selectedBunkerSilo)
	for _, silo in pairs(self:getSilos()) do 
		silo:drawPlot(map, selectedBunkerSilo)
	end
end

--- Gets a bunker silo at a given position.
---@param tx number
---@param tz number
---@return boolean bunker silo was found ?
---@return BunkerSilo|nil
function BunkerSiloManager:getBunkerSiloAtPosition(tx, tz)
	if tx == nil or tz == nil then 
		return false, nil
	end
	for _, silo in pairs(self:getSilos()) do 
		if silo:isPointInSilo(tx, tz) then 
			return true, silo
		end
	end
	return false, nil
end

---@return CpBunkerSilo|nil
function BunkerSiloManager:getSiloWrapperByNode(node)
	return node and ((self.kitMemberWrappers and self.kitMemberWrappers[node]) or self.silos[node])
end

function BunkerSiloManager:update(dt)
    self:updateKitDiagnostics()
    self:refreshKitOperational()
	for _, silo in pairs(self:getSilos()) do 
		silo:update(dt)
	end
end

function BunkerSiloManager:draw(dt)
	if CpDebug:isChannelActive(CpDebug.DBG_SILO) then
        self:drawKitDiagnostics()
		for _, silo in pairs(self:getSilos()) do 
			silo:draw(dt)
		end
	end
end

---@return CpBunkerSilo[]
function BunkerSiloManager:getSilos()
	return self.kitWorkSilos or self.silos
end


g_bunkerSiloManager = BunkerSiloManager()

local function addBunkerSilo(silo, superFunc, ...)
	local ret = superFunc(silo, ...)
	g_bunkerSiloManager:addBunkerSilo(silo)
	return ret
end

BunkerSilo.load = Utils.overwrittenFunction(BunkerSilo.load, addBunkerSilo)


local function removeBunkerSilo(silo, ...)
	g_bunkerSiloManager:removeBunkerSilo(silo)
end

BunkerSilo.delete = Utils.prependedFunction(BunkerSilo.delete, removeBunkerSilo)

---@class BunkerSiloManagerUtil
BunkerSiloManagerUtil = {}
BunkerSiloManagerUtil.debugChannel = CpDebug.DBG_SILO

function BunkerSiloManagerUtil.debug(vehicle, ...)
	CpUtil.debugVehicle(BunkerSiloManagerUtil.debugChannel, vehicle, ...)	
end

--- Checks fo a silo between the to points.
---@param vehicle table
---@param node number StartPoint
---@param xOffset number 
---@param length number SearchLength
---@param zOffset number StartOffset
---@return boolean silo found?
---@return CpBunkerSilo|nil 
function BunkerSiloManagerUtil.getBunkerSiloBetween(vehicle, node, xOffset, length, zOffset)
	local x, _, z = localToWorld(node, xOffset, 0, zOffset)
	local tx, _, tz = localToWorld(node, xOffset, 0, length)
	for _, bunker in pairs(g_bunkerSiloManager:getSilos()) do
		local x1, z1 = bunker:getStartPosition()
		local x2, z2 = bunker:getWidthPosition()
		local x3, z3 = bunker:getHeightPosition()
		if MathUtil.hasRectangleLineIntersection2D(x1,z1, x2-x1, z2-z1,
			x3-x1, z3-z1, x, z, tx-x, tz-z) then
			BunkerSiloManagerUtil.debug(vehicle, "Bunker silo was found: %s", CpUtil.getName(bunker:getSilo()))
			return true, bunker
		end
	end
	BunkerSiloManagerUtil.debug(vehicle, "Bunker silo could not be found!")
	return false, nil
end

---Checks for heaps between two points
---@param vehicle table
---@param node number StartPoint
---@param xOffset number 
---@param length number SearchLength
---@param zOffset number StartOffset
---@return boolean found heap?
---@return CpHeapBunkerSilo|nil
function BunkerSiloManagerUtil.createHeapBunkerSilo(vehicle, node, xOffset, length, zOffset)
	local p1x, p1y, p1z = localToWorld(node, xOffset, 0, zOffset)
	local p2x, p2y, p2z = localToWorld(node, xOffset, 0, length)
	local heapFillType = DensityMapHeightUtil.getFillTypeAtLine(p1x, p1y, p1z, p2x, p2y, p2z, 5)
	if heapFillType == nil or heapFillType == FillType.UNKNOWN then 
		BunkerSiloManagerUtil.debug(vehicle, "Heap could not be found!")
		return false, nil
	end
	length = length - zOffset
	local _, yRot, _ = getRotation(node)

	--create temp node 
	local point = CpUtil.createNode("cpTempHeapFindingPoint", p1x, p1z, yRot, nil)
	
	-- move the line to find out the size of the heap
	
	--find maxX 
	local maxSteps = 250
	local stepSize = 0.1
	local searchWidth = 0.1
	local maxX = 0
	local tempStartX, tempStartY, tempStartZ, tempHeightX, tempHeightY, tempHeightZ = 0, 0, 0, 0, 0, 0
	for i=stepSize, maxSteps, stepSize do
		tempStartX, tempStartY, tempStartZ = localToWorld(point, i, 0, 0)
		tempHeightX, tempHeightY, tempHeightZ= localToWorld(point, i, 0, length*2)
		local fillType = DensityMapHeightUtil.getFillTypeAtLine(tempStartX, tempStartY, tempStartZ, tempHeightX, tempHeightY, tempHeightZ, searchWidth)
		--print(string.format("fillType:%s distance: %.1f", tostring(fillType), i))	
		if fillType ~= heapFillType then
			maxX = i-stepSize
			BunkerSiloManagerUtil.debug(vehicle, "maxX = %.2f", maxX)
			break
		end
	end
	
	--find minX 
	local minX = 0
	local tempStartX, tempStartZ, tempHeightX, tempHeightZ = 0, 0, 0, 0;
	for i=stepSize, maxSteps, stepSize do
		tempStartX, tempStartY, tempStartZ = localToWorld(point, -i, 0, 0)
		tempHeightX, tempHeightY, tempHeightZ= localToWorld(point, -i, 0, length*2)
		local fillType = DensityMapHeightUtil.getFillTypeAtLine(tempStartX, tempStartY, tempStartZ, tempHeightX, tempHeightY, tempHeightZ, searchWidth)
		--print(string.format("fillType:%s distance: %.1f", tostring(fillType), i))	
		if fillType ~= heapFillType then
			minX = i-stepSize
			BunkerSiloManagerUtil.debug(vehicle, "minX = %.2f", minX)
			break
		end
	end
	
	--find minZ and maxZ
	local foundHeap = false
	local minZ, maxZ = 0, 0
	for i=0, 5*maxSteps, stepSize do
		tempStartX, tempStartY, tempStartZ = localToWorld(point, maxX, 0, i)
		tempHeightX, tempHeightY, tempHeightZ= localToWorld(point, -minX, 0, i)
		local fillType = DensityMapHeightUtil.getFillTypeAtLine(tempStartX, tempStartY, tempStartZ, tempHeightX, tempHeightY, tempHeightZ, searchWidth)
		if not foundHeap then
			if fillType == heapFillType then
				foundHeap = true
				minZ = i-stepSize
				BunkerSiloManagerUtil.debug(vehicle, "minZ = %.2f", minZ)
			end
		else
			if fillType ~= heapFillType then
				maxZ = i-stepSize+1
				BunkerSiloManagerUtil.debug(vehicle, "maxZ = %.2f", maxZ)
				break
			end
		end	
	end
	


	--set found values into bunker table and return it
	local sx, _, sz = localToWorld(point, maxX, 0, minZ)
	local wx, _, wz = localToWorld(point, -minX, 0, minZ)
	local hx, _, hz = localToWorld(point, maxX, 0, maxZ)

	local fillLevel = DensityMapHeightUtil.getFillLevelAtArea(heapFillType, sx, sz, wx, wz, hx, hz)

	if fillLevel < 200 then 
		BunkerSiloManagerUtil.debug(vehicle, "Heap is to small with %s(%d) and fillLevel: %.2f.",
			g_fillTypeManager:getFillTypeByIndex(heapFillType).title, heapFillType, fillLevel)
		return false, nil
	end

	local bunker = CpHeapBunkerSilo(sx, sz, wx, wz, hx, hz)
	BunkerSiloManagerUtil.debug(vehicle, "Heap found with %s(%d) and fillLevel: %.2f", 
		g_fillTypeManager:getFillTypeByIndex(heapFillType).title, heapFillType, fillLevel)

	CpUtil.destroyNode(point)

	return true, bunker
end

-- Diagnostic-only adapter for FS25_bunkerSiloKit v1.0.0.0. The independent
-- GIANTS bunker silos and all operational CP wrappers remain unchanged.
BunkerSiloKitDiagnostics = {}
BunkerSiloKitDiagnostics.profiles = {
    ['bunkersilo10x10']={-5.000000,-5.000000,5.000000,5.000000},
    ['bunkersilo5x10']={-2.500000,-5.000000,2.500000,5.000000},
    ['wallbigcorner']={-0.600000,0.609330,0.600000,-0.612680},
    ['wallbigdoublesided']={-0.600000,5.000000,0.600000,-5.000000},
    ['wallbigsinglesided']={-0.600000,5.000000,0.600000,-5.000000},
    ['wallbigstairs01']={-0.600000,5.000000,0.600000,-5.000000},
    ['wallbigstairs02']={-0.600000,5.000000,0.600000,-5.000000},
    ['wallbigstairs03']={-0.600000,5.000000,0.600000,-5.000000},
    ['wallbigt']={-0.600000,0.609330,0.600000,-0.612680},
    ['wallsmall']={-0.409735,5.000000,0.405834,-5.000000},
    ['wallsmallcorner']={-0.409584,0.409584,0.399583,-0.401586},
    ['wallsmallramp']={-0.409735,5.000000,0.405834,-5.000000},
    ['wallsmallt']={-0.394024,0.397497,0.409584,-0.411586},
}

function BunkerSiloKitDiagnostics.model(filename)
    local name=string.lower(filename or ''):gsub('\\','/')
    return name:match('/fs25_bunkersilokit/xml/([^/]+)%.xml$')
end

function BunkerSiloKitDiagnostics.snapshot(placeables)
    local tiles,walls,signature={},{},{}
    for _,p in pairs(placeables or {}) do
        local model=BunkerSiloKitDiagnostics.model(p.configFileName)
        local profile=model and BunkerSiloKitDiagnostics.profiles[model]
        if profile and p.rootNode and p.rootNode~=0 then
            local owner=p.getOwnerFarmId and p:getOwnerFarmId() or p.ownerFarmId
            local points={}
            for _,v in ipairs({{profile[1],profile[2]},{profile[3],profile[2]},
                    {profile[3],profile[4]},{profile[1],profile[4]}}) do
                local x,y,z=localToWorld(p.rootNode,v[1],0,v[2])
                points[#points+1]={x=x,y=y,z=z}
            end
            local item={model=model,owner=owner,points=points,id=p.rootNode,placeable=p}
            local dx,dz=points[2].x-points[1].x,points[2].z-points[1].z
            local length=math.sqrt(dx*dx+dz*dz)
            item.ux,item.uz=dx/length,dz/length
            item.vx,item.vz=-item.uz,item.ux
            item.y=points[1].y
            local isFloor=model=='bunkersilo5x10' or model=='bunkersilo10x10'
            table.insert(isFloor and tiles or walls,item)
            local stamp={tostring(p.rootNode),model,tostring(owner)}
            for _,q in ipairs(points) do stamp[#stamp+1]=string.format('%.4f,%.4f,%.4f',q.x,q.y,q.z)end
            signature[#signature+1]=table.concat(stamp,':')
        end
    end
    table.sort(signature)
    table.sort(tiles,function(a,b)return tostring(a.id)<tostring(b.id)end)
    return tiles,walls,table.concat(signature,'|')
end

function BunkerSiloKitDiagnostics.bounds(item,frame)
    local r={x0=math.huge,z0=math.huge,x1=-math.huge,z1=-math.huge}
    for _,p in ipairs(item.points) do
        local x,z=p.x*frame.ux+p.z*frame.uz,p.x*frame.vx+p.z*frame.vz
        r.x0,r.x1=math.min(r.x0,x),math.max(r.x1,x)
        r.z0,r.z1=math.min(r.z0,z),math.max(r.z1,z)
    end
    return r
end

function BunkerSiloKitDiagnostics.connection(a,b,walls)
    if a.owner==nil or a.owner~=b.owner or math.abs(a.y-b.y)>.25 then return nil end
    local dot=math.abs(a.ux*b.ux+a.uz*b.uz)
    if dot<.999 and dot>.001 then return nil end
    local ar,br=BunkerSiloKitDiagnostics.bounds(a,a),BunkerSiloKitDiagnostics.bounds(b,a)
    local axis,edge,lo,hi
    if math.abs(ar.x1-br.x0)<=.3 or math.abs(br.x1-ar.x0)<=.3 then
        axis='x';edge=math.abs(ar.x1-br.x0)<=.3 and (ar.x1+br.x0)/2 or (br.x1+ar.x0)/2
        lo,hi=math.max(ar.z0,br.z0),math.min(ar.z1,br.z1)
    elseif math.abs(ar.z1-br.z0)<=.3 or math.abs(br.z1-ar.z0)<=.3 then
        axis='z';edge=math.abs(ar.z1-br.z0)<=.3 and (ar.z1+br.z0)/2 or (br.z1+ar.z0)/2
        lo,hi=math.max(ar.x0,br.x0),math.min(ar.x1,br.x1)
    end
    if not axis or hi-lo<.5 then return nil end -- corner-only contacts do not join
    local intervals={}
    for _,wall in ipairs(walls)do
        if math.abs(wall.y-a.y)<=.5 then
            local r=BunkerSiloKitDiagnostics.bounds(wall,a)
            local n0,n1,t0,t1
            if axis=='x' then n0,n1,t0,t1=r.x0,r.x1,r.z0,r.z1 else n0,n1,t0,t1=r.z0,r.z1,r.x0,r.x1 end
            if n0<=edge+.1 and n1>=edge-.1 and t1>lo and t0<hi then
                intervals[#intervals+1]={math.max(lo,t0),math.min(hi,t1)}
            end
        end
    end
    table.sort(intervals,function(u,v)return u[1]<v[1]end)
    local cursor,opening=lo,0
    for _,v in ipairs(intervals)do opening=math.max(opening,v[1]-cursor);cursor=math.max(cursor,v[2])end
    opening=math.max(opening,hi-cursor)
    -- This is only a first grouping diagnostic, not a driving-clearance proof.
    local needed=math.min(3,hi-lo-.1)
    local connected=opening>=needed
    local function point(normal,tangent)
        local x,z=axis=='x' and normal or tangent,axis=='x' and tangent or normal
        return {x=x*a.ux+z*a.vx,z=x*a.uz+z*a.vz,y=a.y}
    end
    return {a=point(edge,lo),b=point(edge,hi),connected=connected,opening=opening}
end

function BunkerSiloKitDiagnostics.group(tiles,walls)
    local links,edges={},{}
    for i=1,#tiles do links[i]={}end
    for i=1,#tiles do for j=i+1,#tiles do
        local edge=BunkerSiloKitDiagnostics.connection(tiles[i],tiles[j],walls)
        if edge then
            edges[#edges+1]=edge
            if edge.connected then links[i][#links[i]+1]=j;links[j][#links[j]+1]=i end
        end
    end end
    local groups,visited={},{}
    for i,tile in ipairs(tiles) do if not visited[i] then
        local group={tiles={},frame=tile,owner=tile.owner,y=tile.y}
        local queue={i};visited[i]=true;local head=1
        while head<=#queue do
            local n=queue[head];head=head+1;group.tiles[#group.tiles+1]=tiles[n]
            for _,j in ipairs(links[n]) do if not visited[j]then visited[j]=true;queue[#queue+1]=j end end
        end
        local r={x0=math.huge,z0=math.huge,x1=-math.huge,z1=-math.huge}
        for _,item in ipairs(group.tiles) do
            local q=BunkerSiloKitDiagnostics.bounds(item,tile)
            r.x0,r.x1=math.min(r.x0,q.x0),math.max(r.x1,q.x1)
            r.z0,r.z1=math.min(r.z0,q.z0),math.max(r.z1,q.z1)
        end
        group.bounds=r;group.sizeX,group.sizeZ=r.x1-r.x0,r.z1-r.z0
        -- Sum-of-module areas overcounts harmless overlaps at snapped end
        -- plates. Check coverage of the bounding rectangle instead, retaining
        -- real holes/L-shapes as unsupported diagnostic forms.
        group.uncoveredArea=BunkerSiloKitDiagnostics.uncoveredArea(group,r)
        group.rectangular=group.uncoveredArea<=.5
        group.internalWalls=0
        for _,wall in ipairs(walls)do
            local q=BunkerSiloKitDiagnostics.bounds(wall,tile)
            local x,z=(q.x0+q.x1)/2,(q.z0+q.z1)/2
            if math.abs(wall.y-tile.y)<=.5 and x>r.x0+.5 and x<r.x1-.5 and z>r.z0+.5 and z<r.z1-.5 then group.internalWalls=group.internalWalls+1 end
        end
        groups[#groups+1]=group
    end end
    return groups,edges
end

function BunkerSiloManager:updateKitDiagnostics()
    if not g_currentMission or not g_currentMission.placeableSystem then return end
    if self.kitNextCheck and g_time<self.kitNextCheck then return end
    self.kitNextCheck=g_time+1000
    local tiles,walls,signature=BunkerSiloKitDiagnostics.snapshot(g_currentMission.placeableSystem.placeables)
    if signature~=self.kitSignature then
        self.kitSignature=signature
        self.kitGroups,self.kitEdges=BunkerSiloKitDiagnostics.group(tiles,walls)
    end
    if CpDebug:isChannelActive(CpDebug.DBG_SILO) and signature~=self.kitLoggedSignature then
        self.kitLoggedSignature=signature
        CpUtil.info('Silo kit diagnostic: %d floor modules, %d walls, %d groups; operational silos unchanged',#tiles,#walls,#self.kitGroups)
        for i,group in ipairs(self.kitGroups) do
            CpUtil.info('Silo kit diagnostic: group=%d owner=%s modules=%d size=%.2fx%.2f rectangular=%s uncovered=%.3fm2 internalWalls=%d',
                i,tostring(group.owner),#group.tiles,group.sizeX,group.sizeZ,tostring(group.rectangular),group.uncoveredArea,group.internalWalls)
        end
    end
end

function BunkerSiloManager:drawKitDiagnostics()
    if not self.kitGroups then return end -- caller already gates on Silo debug
    local palette={{0,1,1},{1,.5,0},{.4,1,.2},{1,.2,.7},{.6,.4,1}}
    local function line(a,b,color)
        -- Kit floor visuals can sit above their placeable root. Keep the
        -- diagnostic just above the floor/terrain rather than buried inside it.
        local ay,by=a.y,b.y
        if g_currentMission and g_currentMission.terrainRootNode then
            ay=math.max(ay,getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,a.x,a.y,a.z))
            by=math.max(by,getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,b.x,b.y,b.z))
        end
        DebugUtil.drawDebugLine(a.x,ay+.4,a.z,b.x,by+.4,b.z,color[1],color[2],color[3])
    end
    for i,group in ipairs(self.kitGroups)do
        local color=palette[(i-1)%#palette+1]
        for _,tile in ipairs(group.tiles)do for j=1,4 do line(tile.points[j],tile.points[j%4+1],color)end end
        local r,f=group.bounds,group.frame
        local points={}
        for _,q in ipairs({{r.x0,r.z0},{r.x1,r.z0},{r.x1,r.z1},{r.x0,r.z1}})do
            points[#points+1]={x=q[1]*f.ux+q[2]*f.vx,z=q[1]*f.uz+q[2]*f.vz,y=group.y+.05}
        end
        for j=1,4 do line(points[j],points[j%4+1],color)end
        local x,z=(points[1].x+points[3].x)/2,(points[1].z+points[3].z)/2
        Utils.renderTextAtWorldPosition(x,group.y+1.5,z,string.format('KIT %d: %d MODULE | %.1f x %.1f m%s',
            i,#group.tiles,group.sizeX,group.sizeZ,group.operationalWrapper and ' | CP-GESAMTSILO AKTIV' or (' | '..(group.orientationReason or 'FORM/HINDERNIS PRUEFEN'))),getCorrectTextSize(.014),0)
    end
    for _,edge in ipairs(self.kitEdges or {})do line(edge.a,edge.b,edge.connected and {0,1,0} or {1,0,0})end
    self:drawKitOrientation()

end

-- Exact union coverage for axis-aligned module rectangles in the group's frame.
-- Sweep x slabs and merge z intervals; cost only on construction changes.
function BunkerSiloKitDiagnostics.uncoveredArea(group,bounds)
    local rects,xs={},{}
    for _,tile in ipairs(group.tiles) do
        local r=BunkerSiloKitDiagnostics.bounds(tile,group.frame)
        rects[#rects+1]=r;xs[#xs+1]=r.x0;xs[#xs+1]=r.x1
    end
    table.sort(xs)
    local covered=0
    for i=2,#xs do
        local x0,x1=xs[i-1],xs[i]
        if x1-x0>0.00001 then
            local mid=(x0+x1)/2;local intervals={}
            for _,r in ipairs(rects)do if r.x0<=mid and r.x1>=mid then intervals[#intervals+1]={r.z0,r.z1}end end
            table.sort(intervals,function(a,b)return a[1]<b[1]end)
            local length,lo,hi=0,nil,nil
            for _,v in ipairs(intervals)do
                if not lo then lo,hi=v[1],v[2]
                elseif v[1]<=hi then hi=math.max(hi,v[2])
                else length=length+hi-lo;lo,hi=v[1],v[2]end
            end
            if lo then length=length+hi-lo end
            covered=covered+(x1-x0)*length
        end
    end
    return math.max(0,(bounds.x1-bounds.x0)*(bounds.z1-bounds.z0)-covered)
end


function BunkerSiloKitDiagnostics.orient(group,walls)
    if not group.rectangular or group.internalWalls>0 then return nil,'FORM / INNERE WAND PRUEFEN' end
    local r,f=group.bounds,group.frame
    local localCorners={{r.x0,r.z0},{r.x1,r.z0},{r.x1,r.z1},{r.x0,r.z1}}
    local coverage,corners={},{}
    for _,q in ipairs(localCorners)do corners[#corners+1]={x=q[1]*f.ux+q[2]*f.vx,z=q[1]*f.uz+q[2]*f.vz,y=group.y}end
    for i=1,4 do
        local a,bb=localCorners[i],localCorners[i%4+1]
        local horizontal=math.abs(a[2]-bb[2])<.001
        local edge=horizontal and a[2] or a[1]
        local lo,hi=horizontal and math.min(a[1],bb[1]) or math.min(a[2],bb[2]),horizontal and math.max(a[1],bb[1]) or math.max(a[2],bb[2])
        local intervals={}
        for _,wall in ipairs(walls)do
            if math.abs(wall.y-group.y)<=.5 then
                local q=BunkerSiloKitDiagnostics.bounds(wall,f)
                local n0,n1,t0,t1
                if horizontal then n0,n1,t0,t1=q.z0,q.z1,q.x0,q.x1 else n0,n1,t0,t1=q.x0,q.x1,q.z0,q.z1 end
                if n0<=edge+.75 and n1>=edge-.75 and t1>lo and t0<hi then intervals[#intervals+1]={math.max(lo,t0),math.min(hi,t1)}end
            end
        end
        table.sort(intervals,function(a,b)return a[1]<b[1]end)
        local cursor,covered=lo,0
        for _,v in ipairs(intervals)do if v[2]>cursor then covered=covered+v[2]-math.max(cursor,v[1]);cursor=v[2]end end
        coverage[i]=covered/(hi-lo)
    end
    local candidates={}
    for i=1,4 do
        local opposite=(i+1)%4+1;local left=(i+2)%4+1;local right=i%4+1
        if coverage[i]<.25 and coverage[left]>.65 and coverage[right]>.65 and
                (coverage[opposite]>.65 or coverage[opposite]<.25) then candidates[#candidates+1]=i end
    end
    if #candidates==0 then return nil,'EINFAHRT / AUSRICHTUNG UNKLAR' end
    -- In an open-through silo both entrances are valid. Pick a stable world
    -- position, independent of local node IDs and module placement order.
    table.sort(candidates,function(a,b)
        local ax,az=(corners[a].x+corners[a%4+1].x)/2,(corners[a].z+corners[a%4+1].z)/2
        local bx,bz=(corners[b].x+corners[b%4+1].x)/2,(corners[b].z+corners[b%4+1].z)/2
        return math.abs(ax-bx)>.001 and ax<bx or math.abs(ax-bx)<=.001 and az<bz
    end)
    local i=candidates[1]
    return {start=corners[i],width=corners[i%4+1],height=corners[(i+2)%4+1],
        corners=corners,front=i,coverage=coverage,oneSided=coverage[(i+1)%4+1]>.65},'AUSRICHTUNG ERKANNT'
end

function BunkerSiloManager:invalidateKitOperational()
    for _,wrapper in ipairs(self.kitOperational or {})do wrapper:delete()end
    self.kitOperational,self.kitMemberWrappers,self.kitWorkSilos=nil,nil,nil
    self.kitOperationalSignature=nil
end

function BunkerSiloManager:refreshKitOperational()
    if not self.kitGroups or self.kitOperationalSignature==self.kitSignature then return end
    if self.kitRefreshSignature==self.kitSignature and self.kitRefreshRetryAt and g_time<self.kitRefreshRetryAt then return end
    -- Placeable and native bunker objects may stream in on different frames.
    -- Wait for complete groups before creating any virtual wrappers, avoiding
    -- repeated deletion/recreation of ready groups while another is loading.
    local missing=false
    for _,group in ipairs(self.kitGroups)do for _,tile in ipairs(group.tiles)do
        local spec=tile.placeable and tile.placeable.spec_bunkerSilo
        local native=spec and spec.bunkerSilo
        if not native or not self.silos[native.interactionTriggerNode] then missing=true end
    end end
    if missing then
        if self.kitOperational then self:invalidateKitOperational()end
        self.kitRefreshSignature=self.kitSignature;self.kitRefreshRetryAt=g_time+1000
        return
    end
    self.kitRefreshSignature=nil;self.kitRefreshRetryAt=nil
    self:invalidateKitOperational()
    self.kitOperational={};self.kitMemberWrappers={};self.kitWorkSilos={}
    for node,wrapper in pairs(self.silos)do self.kitWorkSilos[node]=wrapper end
    local ready=true
    -- snapshot keeps native placeable handles locally; nothing new is streamed.
    local _,walls=BunkerSiloKitDiagnostics.snapshot(g_currentMission.placeableSystem.placeables)
    for _,group in ipairs(self.kitGroups)do
        group.operationalWrapper=nil
        local orientation,reason=BunkerSiloKitDiagnostics.orient(group,walls)
        group.orientation,group.orientationReason=orientation,reason
        if orientation then
            local members={};local complete=true
            for _,tile in ipairs(group.tiles)do
                local spec=tile.placeable and tile.placeable.spec_bunkerSilo
                local native=spec and spec.bunkerSilo
                local wrapper=native and self.silos[native.interactionTriggerNode]
                if not wrapper then complete=false;ready=false;break end
                members[#members+1]=wrapper
            end
            if complete and #members>0 then
                -- A native single-module job may have started before the first
                -- full placeable scan. Stop it rather than running two owners.
                local previousWorkers={}
                for _,member in ipairs(members)do
                    for _,controller in pairs(member.controllers)do previousWorkers[#previousWorkers+1]=controller end
                end
                for _,controller in ipairs(previousWorkers)do
                    local strategy=controller.driveStrategy
                    if strategy and strategy.vehicle and strategy.vehicle.isServer then
                        strategy:info('Silo kit: replacing single-module work area; restart on shared silo')
                        strategy.vehicle:stopCurrentAIJob(AIMessageErrorUnknown.new())
                    end
                end
                -- Geometric anchor remains stable on host/client and reload.
                table.sort(members,function(a,b)
                    local ax,az=a:getCenter();local bx,bz=b:getCenter()
                    return math.abs(ax-bx)>.001 and ax<bx or math.abs(ax-bx)<=.001 and az<bz
                end)
                local wrapper=CpKitBunkerSilo(group,members,orientation)
                self.kitOperational[#self.kitOperational+1]=wrapper
                group.operationalWrapper=wrapper
                for _,member in ipairs(members)do
                    local node=member.silo.interactionTriggerNode
                    self.kitMemberWrappers[node]=wrapper;self.kitWorkSilos[node]=nil
                end
                self.kitWorkSilos[wrapper:getNode()]=wrapper
                CpUtil.info('Silo kit operational: modules=%d width=%.2f length=%.2f oneSided=%s',#members,wrapper:getWidth(),wrapper:getLength(),tostring(orientation.oneSided))
            end
        end
    end
    if ready then self.kitOperationalSignature=self.kitSignature end
end

function BunkerSiloManager:drawKitOrientation()
    for _,group in ipairs(self.kitGroups or {})do
        local o=group.orientation
        if o then
            local names={'EINFAHRT','SEITENWAND RECHTS',o.oneSided and 'RUECKWAND' or 'ZWEITE EINFAHRT','SEITENWAND LINKS'}
            for offset=0,3 do
                local i=(o.front-1+offset)%4+1
                local a,bb=o.corners[i],o.corners[i%4+1]
                Utils.renderTextAtWorldPosition((a.x+bb.x)/2,group.y+2,(a.z+bb.z)/2,names[offset+1],getCorrectTextSize(.016),0)
            end
            local sx,sz=(o.start.x+o.width.x)/2,(o.start.z+o.width.z)/2
            local dx,dz=o.height.x-o.start.x,o.height.z-o.start.z
            local length=math.sqrt(dx*dx+dz*dz);dx,dz=dx/length,dz/length
            local ex,ez=sx+dx*math.min(8,length*.5),sz+dz*math.min(8,length*.5)
            DebugUtil.drawDebugLine(sx,group.y+.6,sz,ex,group.y+.6,ez,0,1,0)
            DebugUtil.drawDebugLine(ex,group.y+.6,ez,ex-dx*2+dz,group.y+.6,ez-dz*2-dx,0,1,0)
            DebugUtil.drawDebugLine(ex,group.y+.6,ez,ex-dx*2-dz,group.y+.6,ez-dz*2+dx,0,1,0)
        end
    end
end
