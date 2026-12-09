--- Stable receiving position for a short-range, auto-aim sugarcane conveyor.
--- The measured open-pipe position and GIANTS yaw limits define candidate positions;
--- GIANTS still owns aiming and discharge. No pipe rotations are changed here.
---@class SugarcaneUnloadTarget
SugarcaneUnloadTarget = CpObject()
SugarcaneUnloadTarget.EDGE_MARGIN = 0.5
SugarcaneUnloadTarget.ANGLE_MARGIN = math.rad(5)
SugarcaneUnloadTarget.CHECK_INTERVAL_MS = 200
SugarcaneUnloadTarget.FORWARD_RESERVE = 0.5

function SugarcaneUnloadTarget:init(unloader, combineStrategy)
    self.unloader = unloader
    self.combineStrategy = combineStrategy
end

--- Snapshot a GIANTS receiving point in the trailer frame. Do not chase a node
--- which GIANTS may subsequently move while distributing the load.
function SugarcaneUnloadTarget:getAimPoint(target)
    local trailer, index = target.trailer, target.fillUnitIx
    local size = trailer.size
    if not size or not size.width or not size.length or not trailer.rootNode then return end
    local function interior(x,y,z)
        if math.abs(x) <= size.width/2-self.EDGE_MARGIN and
                math.abs(z-(size.lengthOffset or 0)) <= size.length/2-self.EDGE_MARGIN then
            return {node=trailer.rootNode, x=x, y=y, z=z}
        end
    end
    -- GIANTS may start a movable auto-aim point near the front wall. Plan around
    -- the middle of its configured fill range rather than freezing that endpoint.
    -- Do not move the GIANTS node: pipe aiming and fill distribution remain native.
    local unit = trailer.getFillUnitByIndex and trailer:getFillUnitByIndex(index)
    local autoAim = unit and unit.autoAimTarget
    if autoAim and autoAim.node and autoAim.baseTrans and
            type(autoAim.startZ) == 'number' and type(autoAim.endZ) == 'number' then
        -- Bias the receiving point rearwards so the tractor travels further
        -- forward. Keep at least a quarter of the configured range at each end.
        local centre = (autoAim.startZ+autoAim.endZ)/2
        local reserve = math.min(self.FORWARD_RESERVE,math.abs(autoAim.endZ-autoAim.startZ)/4)
        local x,y,z = localToLocal(getParent(autoAim.node),trailer.rootNode,
            autoAim.baseTrans[1],autoAim.baseTrans[2],centre-reserve)
        local point = interior(x,y,z)
        if point then return point end
    end
    local nodes = {}
    if trailer.getFillUnitAutoAimTargetNode then
        local node = trailer:getFillUnitAutoAimTargetNode(index)
        if node then table.insert(nodes, node) end
    end
    table.insert(nodes, target.node)
    for _, node in ipairs(nodes) do
        local x,y,z = localToLocal(node, trailer.rootNode, 0,0,0)
        local point = interior(x,y,z)
        if point then return point end
    end
end

function SugarcaneUnloadTarget:getGeometry()
    local pipe = self.combineStrategy.pipeController
    local x,z = pipe:getPipeOffset()
    local reference = self.combineStrategy:getPipeOffsetReferenceNode()
    for _, node in ipairs(pipe.pipeSpec.nodes or {}) do
        if node.autoAimYRotation and node.node and node.states and node.states[2] then
            local px,_,pz = localToLocal(node.node, reference, 0,0,0)
            local radius = MathUtil.vector2Length(x-px,z-pz)
            if radius > 0.5 then
                return {x=x,z=z,px=px,pz=pz,radius=radius,yaw=node,reference=reference}
            end
        end
    end
    -- Without documented yaw geometry only the measured neutral position is used.
    return {x=x,z=z,reference=reference}
end

function SugarcaneUnloadTarget:isReachable(geometry,x,z)
    if not geometry.yaw then return MathUtil.vector2Length(x-geometry.x,z-geometry.z) <= 0.25 end
    -- Keep the measured horizontal radius; do not assume throwing distance or
    -- telescoping capability. Vertical reach remains subject to GIANTS discharge.
    if math.abs(MathUtil.vector2Length(x-geometry.px,z-geometry.pz)-geometry.radius) > 0.25 then return false end
    local node = geometry.yaw
    local minimum = node.minRotationLimits and node.minRotationLimits[2]
    local maximum = node.maxRotationLimits and node.maxRotationLimits[2]
    if minimum == nil or maximum == nil then return false end
    local wx,_,wz = localToWorld(geometry.reference,x,0,z)
    local px,_,pz = getWorldTranslation(node.node)
    local dx,_,dz = worldDirectionToLocal(getParent(node.node),wx-px,0,wz-pz)
    local angle = math.atan2(dx,dz) + (node.autoAimInvertZ and math.pi or 0)
    angle = MathUtil.normalizeRotationForShortestPath(angle,node.states[2].rotation[2])
    return angle >= minimum+self.ANGLE_MARGIN and angle <= maximum-self.ANGLE_MARGIN
end

local function bounds(object, reference, offsetX, offsetZ)
    local size = object.size
    if not size or not size.width or not size.length or not object.rootNode then return end
    local b = {minX=math.huge,maxX=-math.huge,minZ=math.huge,maxZ=-math.huge}
    for _, x in ipairs({-size.width/2,size.width/2}) do
        for _, z in ipairs({-size.length/2,size.length/2}) do
            local px,_,pz = localToLocal(object.rootNode,reference,x,0,z+(size.lengthOffset or 0))
            b.minX,b.maxX = math.min(b.minX,px+offsetX),math.max(b.maxX,px+offsetX)
            b.minZ,b.maxZ = math.min(b.minZ,pz+offsetZ),math.max(b.maxZ,pz+offsetZ)
        end
    end
    return b
end

--- Plan a straight vehicle train through its actual hitch positions. Projecting
--- the current articulation into the destination would make that destination
--- change (or overlap the harvester) while the trailer is still swinging in.
function SugarcaneUnloadTarget:getAlignedLayout()
    local vehicle = self.unloader.vehicle
    local positions, visiting = {[vehicle]={x=0,z=0}}, {}
    local function position(object)
        if positions[object] then return positions[object] end
        if visiting[object] then return end
        visiting[object] = true
        local parent = object.getAttacherVehicle and object:getAttacherVehicle()
        local joint = object.getActiveInputAttacherJoint and object:getActiveInputAttacherJoint()
        if not parent or not parent.rootNode or not object.rootNode or not joint or not joint.node then return end
        local p = position(parent)
        if not p then return end
        local px,_,pz = localToLocal(joint.node,parent.rootNode,0,0,0)
        local cx,_,cz = localToLocal(joint.node,object.rootNode,0,0,0)
        local result = {x=p.x+px-cx,z=p.z+pz-cz}
        positions[object] = result
        visiting[object] = nil
        return result
    end
    local layout = {}
    for _, object in pairs(vehicle:getChildVehicles()) do
        local p = position(object)
        if not p then return nil,'unknown-attachment' end
        local size = object.size
        if not size or not size.width or not size.length then return nil,'unknown-size' end
        local b = {minX=math.huge,maxX=-math.huge,minZ=math.huge,maxZ=-math.huge}
        for _, x in ipairs({-size.width/2,size.width/2}) do
            for _, z in ipairs({-size.length/2,size.length/2}) do
                local bx,_,bz = localToLocal(vehicle.rootNode,vehicle:getAIDirectionNode(),
                    p.x+x,0,p.z+z+(size.lengthOffset or 0))
                b.minX,b.maxX = math.min(b.minX,bx),math.max(b.maxX,bx)
                b.minZ,b.maxZ = math.min(b.minZ,bz),math.max(b.maxZ,bz)
            end
        end
        table.insert(layout,b)
    end
    local receiver = self.receiver and positions[self.receiver.trailer]
    if not receiver then return nil,'unknown-attachment' end
    local x,_,z = localToLocal(vehicle.rootNode,vehicle:getAIDirectionNode(),
        receiver.x+self.aim.x,0,receiver.z+self.aim.z)
    return layout,nil,x,z
end

--- Check the predicted aligned vehicle/implement footprints at this receiving point.
function SugarcaneUnloadTarget:isPositionClear(geometry,aim,x,z)
    local unloader = self.unloader
    local layout,reason,localX,localZ = self:getAlignedLayout()
    if not layout then return false,reason end
    local rootX,rootZ = x-localX,z-localZ
    local harvesterBounds = {}
    for _, object in pairs(unloader.combineToUnload:getChildVehicles()) do
        local b = bounds(object,geometry.reference,0,0)
        if not b then return false,'unknown-size' end
        table.insert(harvesterBounds,b)
    end
    local avoidFruit = not unloader.settings.avoidFruit or unloader.settings.avoidFruit:getValue()
    for _, footprint in ipairs(layout) do
        local b = {minX=footprint.minX+rootX,maxX=footprint.maxX+rootX,
            minZ=footprint.minZ+rootZ,maxZ=footprint.maxZ+rootZ}
        for _, other in ipairs(harvesterBounds) do
            if b.maxX+self.EDGE_MARGIN > other.minX and b.minX-self.EDGE_MARGIN < other.maxX and
                    b.maxZ+self.EDGE_MARGIN > other.minZ and b.minZ-self.EDGE_MARGIN < other.maxZ then
                return false,'vehicle-clearance'
            end
        end
        local steps = math.max(1,math.ceil((b.maxZ-b.minZ)/2))
        for step=0,steps do
            for _, lateral in ipairs({b.minX,(b.minX+b.maxX)/2,b.maxX}) do
                local wx,_,wz = localToWorld(geometry.reference,lateral,0,b.minZ+(b.maxZ-b.minZ)*step/steps)
                -- A reachable receiving position may be on the verge beside the
                -- field. Fruit and vehicle clearance still apply there.
                if avoidFruit and PathfinderUtil.hasFruit(wx,wz,0.5,0.5) ~= false then return false,'fruit' end
            end
        end
    end
    return true
end

--- Select once per receiving compartment; revalidate without changing sides live.
function SugarcaneUnloadTarget:getTarget()
    local u = self.unloader
    local target = u:getBestTargetNode()
    if not target then return nil,'no-receiver' end
    local offsetX = u.settings.combineOffsetX:getValue()
    local offsetZ = u.settings.combineOffsetZ:getValue()
    if self.receiver ~= target then
        self.receiver,self.aim,self.position = target,self:getAimPoint(target),nil
        self.nextCheck = nil
    end
    if not self.aim then return nil,'no-interior-target' end
    if self.nextCheck and g_time < self.nextCheck and self.offsetX == offsetX and self.offsetZ == offsetZ then
        return self.valid and self.position or nil,self.reason
    end
    self.nextCheck,self.offsetX,self.offsetZ = g_time+self.CHECK_INTERVAL_MS,offsetX,offsetZ
    local layout,reason,fillX,fillZ = self:getAlignedLayout()
    if not layout then
        self.valid,self.reason = false,reason
        return nil,reason
    end
    self.alignedFillX = fillX
    local geometry = self:getGeometry()
    local function usable(point)
        local x,z = point.x-offsetX,point.z+offsetZ
        if not self:isReachable(geometry,x,z) then return false,'pipe-range' end
        return self:isPositionClear(geometry,self.aim,x,z)
    end
    if not self.position then
        local candidates = {{x=geometry.x,z=geometry.z}}
        if geometry.yaw then
            local width = AIUtil.getWidth(u.combineToUnload)
            for _, child in pairs(u.combineToUnload:getChildVehicles()) do width=math.max(width,AIUtil.getWidth(child)) end
            local ownWidth = AIUtil.getWidth(u.vehicle)
            for _, child in pairs(u.vehicle:getChildVehicles()) do ownWidth=math.max(ownWidth,AIUtil.getWidth(child)) end
            for _, side in ipairs({1,-1}) do
                local x = side*((width+ownWidth)/2+0.75)+fillX
                local squared = geometry.radius^2-(x-geometry.px)^2
                if squared > 0 then table.insert(candidates,{x=x,z=geometry.pz-math.sqrt(squared)}) end
            end
        end
        local currentX,_,currentZ = localToLocal(u.vehicle:getAIDirectionNode(),geometry.reference,0,0,0)
        table.sort(candidates,function(a,b)
            return (a.x-offsetX-fillX-currentX)^2+(a.z+offsetZ-fillZ-currentZ)^2 <
                (b.x-offsetX-fillX-currentX)^2+(b.z+offsetZ-fillZ-currentZ)^2
        end)
        for _, point in ipairs(candidates) do
            local clear,reason = usable(point)
            if clear then
                self.position=point
                u:debug('Sugarcane receiving target: fill=%.2f/%.2f neutral=%.2f/%.2f pivot=%.2f/%.2f reach=%.2f margin=%.2f',
                    point.x-offsetX,point.z+offsetZ,geometry.x,geometry.z,geometry.px or 0,geometry.pz or 0,
                    geometry.radius or 0,self.EDGE_MARGIN)
                break
            end
            self.reason=reason
        end
    end
    self.valid,self.reason = false,self.reason or 'no-position'
    if self.position then self.valid,self.reason=usable(self.position) end
    if not self.valid then return nil,self.reason end
    return self.position
end

function SugarcaneUnloadTarget:getAimWorldPosition()
    return localToWorld(self.aim.node,self.aim.x,self.aim.y,self.aim.z)
end

function SugarcaneUnloadTarget:getOffset()
    local point,reason = self:getTarget()
    if not point then return nil,nil,reason end
    return point.x-self.offsetX-self.alignedFillX,point.z+self.offsetZ
end
