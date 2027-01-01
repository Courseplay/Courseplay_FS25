--- Conservative terrain-only traversability checks for opted-in field searches.
--- This is not a traction, suspension or rollover simulation. Road searches must
--- leave it disabled: a terrain height query does not describe bridge decks.
FieldTerrainCheck = CpObject()

FieldTerrainCheck.GRID = 0.5
FieldTerrainCheck.STEP = 0.75
FieldTerrainCheck.MAX_GRADE = 0.5          -- 50% uphill/downhill, about 26.6 degrees
FieldTerrainCheck.MAX_CROSS_GRADE = 0.4    -- 40% across the vehicle, about 21.8 degrees
FieldTerrainCheck.MAX_GRADE_CHANGE = 0.55 -- adjacent one-metre gradients at a crest/dip
FieldTerrainCheck.MAX_CACHE_POINTS = 32768

function FieldTerrainCheck:init(vehicleData, fieldPolygon)
    self.vehicleData = vehicleData
    self.heights, self.heightCount = {}, 0
    self.rejected, self.queries = 0, 0
    -- Snapshot the selected work field, not whichever GIANTS field happens to be
    -- under a search node. Another field is still outside this working area.
    -- Without a known polygon retain the previous directional rule; do not guess.
    if fieldPolygon and #fieldPolygon >= 3 then
        self.fieldPolygon = {}
        self.fieldMinX,self.fieldMaxX,self.fieldMinZ,self.fieldMaxZ=math.huge,-math.huge,math.huge,-math.huge
        for _,p in ipairs(fieldPolygon) do
            table.insert(self.fieldPolygon,{x=p.x,z=p.z})
            self.fieldMinX,self.fieldMaxX=math.min(self.fieldMinX,p.x),math.max(self.fieldMaxX,p.x)
            self.fieldMinZ,self.fieldMaxZ=math.min(self.fieldMinZ,p.z),math.max(self.fieldMaxZ,p.z)
        end
    end
end

function FieldTerrainCheck:isInsideWorkField(x,z)
    if not self.fieldPolygon then return nil end
    if x<self.fieldMinX or x>self.fieldMaxX or z<self.fieldMinZ or z>self.fieldMaxZ then return false end
    return CpMathUtil.isPointInPolygon(self.fieldPolygon,x,z)
end

function FieldTerrainCheck:profileAllDirections(x,z,halfWidth)
    for i=0,3 do
        local ok,reason,value,px,pz=self:profile(x,z,i*math.pi/4,halfWidth)
        if not ok then return ok,reason,value,px,pz end
    end
    return true
end

function FieldTerrainCheck:profileForField(x,z,heading,halfWidth)
    -- Field approaches may leave the field on benign ground. Outside the known
    -- work field, any failing axis makes the spot invalid (preview yellow/red).
    -- Inside, keep the heading-specific profile; no hard field boundary or margin.
    if self:isInsideWorkField(x,z)==false then
        return self:profileAllDirections(x,z,halfWidth)
    end
    return self:profile(x,z,heading,halfWidth)
end

function FieldTerrainCheck:gridHeight(ix, iz)
    local row = self.heights[ix]
    if row and row[iz] ~= nil then return row[iz] end
    if self.heightCount >= self.MAX_CACHE_POINTS then
        self.heights, self.heightCount = {}, 0
        row = nil
    end
    if not row then row={};self.heights[ix]=row end
    local height=getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,ix*self.GRID,0,iz*self.GRID)
    self.queries=self.queries+1
    row[iz]=height
    self.heightCount=self.heightCount+1
    return height
end

function FieldTerrainCheck:height(x,z)
    local gx,gz=x/self.GRID,z/self.GRID
    local ix,iz=math.floor(gx),math.floor(gz)
    local tx,tz=gx-ix,gz-iz
    -- Interpolate cached samples, rather than snapping a continuous slope to
    -- steps which would look like artificial crests to the gradient test.
    local a=self:gridHeight(ix,iz)*(1-tx)+self:gridHeight(ix+1,iz)*tx
    local b=self:gridHeight(ix,iz+1)*(1-tx)+self:gridHeight(ix+1,iz+1)*tx
    return a*(1-tz)+b*tz
end

function FieldTerrainCheck:profile(x,z,heading,halfWidth)
    -- Pathfinder coordinates use y=-worldZ and mathematical heading.
    local fx,fz=math.cos(heading),-math.sin(heading)
    local lx,lz=fz,-fx
    local h=self:height(x,z)
    local before=self:height(x-fx,z-fz)
    local after=self:height(x+fx,z+fz)
    local rearGrade,frontGrade=h-before,after-h
    local grade=math.max(math.abs(rearGrade),math.abs(frontGrade))
    if grade>self.MAX_GRADE then return false,'grade',grade,x,z end
    local change=math.abs(frontGrade-rearGrade)
    if change>self.MAX_GRADE_CHANGE then return false,'crest/dip',change,x,z end
    local width=math.max(1,math.min(4,halfWidth or 1))
    local left=self:height(x+lx*width,z+lz*width)
    local right=self:height(x-lx*width,z-lz*width)
    -- Compare both halves too: equal-height sides must not hide a narrow ridge.
    local cross=math.max(math.abs(left-h),math.abs(h-right))/width
    if cross>self.MAX_CROSS_GRADE then return false,'cross grade',cross,x,z end
    return true
end

function FieldTerrainCheck:pose(node,ignoreTrailer)
    local box=self.vehicleData:getVehicleOverlapBoxParams()
    if ignoreTrailer then
        -- Coarse A*/JPS headings are grid directions, not the eventual vehicle
        -- orientation. Leave clearance for that later orientation rather than
        -- selecting a corridor that only works with a fictitious grid heading.
        return self:profileAllDirections(node.x,-node.y,box.width)
    end
    local fx,fz=math.cos(node.t),-math.sin(node.t)
    local lx,lz=fz,-fx
    local ok,reason,value,x,z=self:profileForField(node.x+fx*box.zOffset+lx*box.xOffset,
        -node.y+fz*box.zOffset+lz*box.xOffset,node.t,box.width)
    if not ok then return ok,reason,value,x,z end
    if not ignoreTrailer and self.vehicleData:getTowedImplement() then
        local fx,fz=math.cos(node.t),-math.sin(node.t)
        local heading=node.tTrailer or node.t
        local trailer=self.vehicleData:getTowedImplementOverlapBoxParams()
        local tx,tz=math.cos(heading),-math.sin(heading)
        local lx,lz=tz,-tx
        local hx,hz=node.x+fx*self.vehicleData:getHitchOffset(),-node.y+fz*self.vehicleData:getHitchOffset()
        return self:profileForField(hx+tx*trailer.zOffset+lx*trailer.xOffset,
            hz+tz*trailer.zOffset+lz*trailer.xOffset,heading,trailer.width)
    end
    return true
end

function FieldTerrainCheck:segment(a,b,ignoreTrailer)
    local dx,dz=b.x-a.x,a.y-b.y
    local distance=math.sqrt(dx*dx+dz*dz)
    if distance<0.001 then return self:pose(b,ignoreTrailer) end
    local steps=math.max(1,math.ceil(distance/self.STEP))
    local delta=(b.t-a.t+math.pi)%(2*math.pi)-math.pi
    local trailerDelta=((b.tTrailer or b.t)-(a.tTrailer or a.t)+math.pi)%(2*math.pi)-math.pi
    local previous=self:height(a.x,-a.y)
    for i=1,steps do
        local t=i/steps
        local x,z=a.x+dx*t,-a.y+dz*t
        local h=self:height(x,z)
        local grade=math.abs(h-previous)/(distance/steps)
        if grade>self.MAX_GRADE then return false,'link grade',grade,x,z end
        local node={x=x,y=-z,t=a.t+delta*t,tTrailer=(a.tTrailer or a.t)+trailerDelta*t}
        local ok,reason,value,px,pz=self:pose(node,ignoreTrailer)
        if not ok then return ok,reason,value,px,pz end
        previous=h
    end
    return true
end

function FieldTerrainCheck:node(node,predecessor,ignoreTrailer)
    if predecessor and predecessor~=node then return self:segment(predecessor,node,ignoreTrailer) end
    return self:pose(node,ignoreTrailer)
end

function FieldTerrainCheck:path(path)
    for i,node in ipairs(path or {}) do
        local ok,reason,value,x,z=self:node(node,path[i-1])
        if not ok then return ok,reason,value,x,z end
    end
    return true
end
