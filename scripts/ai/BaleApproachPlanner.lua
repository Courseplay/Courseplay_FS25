--- Geometry-only planning for bale collection. No overlap scans or pathfinder runs here.
--- The native size box protects the tractor; the pickup determines the receiving line.
BaleApproachPlanner = CpObject()

BaleApproachPlanner.MAX_CANDIDATES = 8
BaleApproachPlanner.EDGE_ANGLE_TOLERANCE = math.rad(25)
-- Clearance beyond the native tractor size box and bale footprint. Ten cm
-- proved too tight for small tracking/steering deviations during pickup.
-- The existing grabber tolerance still caps any temporary lateral correction.
BaleApproachPlanner.TRACTOR_CLEARANCE = 0.3

--- Restrict the special receiving manoeuvre to a directly mounted three-point
--- wrapper. Trailer, front-loader and telescopic joints retain their own flow.
function BaleApproachPlanner.isThreePointWrapper(vehicle, object)
    local joint = object and object.getActiveInputAttacherJoint and object:getActiveInputAttacherJoint()
    return object ~= vehicle and object ~= nil and object.spec_baleWrapper ~= nil and
        object.getAttacherVehicle ~= nil and object:getAttacherVehicle() == vehicle and
        joint ~= nil and joint.jointType == AttacherJoints.JOINTTYPE_IMPLEMENT
end

function BaleApproachPlanner.getPickup(vehicle)
    for _, object in ipairs(vehicle:getChildVehicles()) do
        local spec = object.spec_baleWrapper or object.spec_baleLoader
        local grabber = spec and spec.baleGrabber
        -- Native wrapping also checks distance from grabNode, not just trigger
        -- overlap. Only measure while ready: this node moves during pickup.
        local node = grabber and (grabber.grabNode or grabber.triggerNode)
        if node and node ~= 0 and entityExists(node) then
            local reference = vehicle:getAIDirectionNode()
            local x, _, z = localToLocal(node, object.rootNode, 0, 0, 0)
            local joint = object.getActiveInputAttacherJoint and object:getActiveInputAttacherJoint()
            if BaleApproachPlanner.isThreePointWrapper(vehicle,object) then
                -- A rigid front-mounted tool may be turned 180 degrees relative
                -- to its XML root. Keep the actual tractor-relative intake pose.
                x, _, z = localToLocal(node, reference, 0, 0, 0)
            elseif object ~= vehicle and joint and joint.node then
                -- Remove the current articulation: measure the tool from its hitch,
                -- then place that vector behind the tractor's hitch on a straight line.
                local jx, _, jz = localToLocal(joint.node, object.rootNode, 0, 0, 0)
                local hx, _, hz = localToLocal(joint.node, reference, 0, 0, 0)
                x, z = hx + x - jx, hz + z - jz
            else
                x, _, z = localToLocal(node, reference, 0, 0, 0)
            end
            return {object=object, x=x, z=z, tolerance=math.min(0.5,math.max(0,(grabber.nearestDistance or 1)-0.2)),
                threePoint=BaleApproachPlanner.isThreePointWrapper(vehicle,object),
                source=grabber.grabNode and 'GIANTS grabber' or 'GIANTS trigger'}
        end
    end
end

function BaleApproachPlanner.getDefaultOffset(vehicle)
    local configured = g_vehicleConfigurations:getRecursively(vehicle, 'baleCollectorOffset')
    if configured ~= nil then return configured, 'vehicle config' end
    local pickup = BaleApproachPlanner.getPickup(vehicle)
    if pickup then return -pickup.x, pickup.source end
    return AIUtil.getWidth(vehicle) / 2 + 0.2, 'width fallback'
end

function BaleApproachPlanner:init(vehicle, radius, polygon, offset)
    self.vehicle, self.radius, self.polygon, self.offset = vehicle, radius, polygon, offset
    self.pickup = BaleApproachPlanner.getPickup(vehicle)
    self.reference = vehicle:getAIDirectionNode()
    self.reversePickup = self.pickup and self.pickup.threePoint and self.pickup.z < 0
    local size = vehicle.size
    self.minX, self.maxX, self.front, self.back = math.huge, -math.huge, -math.huge, math.huge
    -- Same native size data used for vehicle spawn clearance. Transform all corners
    -- so a direction node offset from the root does not silently change clearance.
    for _, x in ipairs({-size.width/2 + (size.widthOffset or 0), size.width/2 + (size.widthOffset or 0)}) do
        for _, z in ipairs({-size.length/2 + (size.lengthOffset or 0), size.length/2 + (size.lengthOffset or 0)}) do
            local rx, _, rz = localToLocal(vehicle.rootNode, self.reference, x, 0, z)
            self.minX, self.maxX, self.front = math.min(self.minX,rx), math.max(self.maxX,rx), math.max(self.front,rz)
            self.back = math.min(self.back,rz)
        end
    end
    -- An attached rear pickup needs time to straighten after the tractor has
    -- joined its offset receiving line. The old ~4 m line often brought the
    -- tractor into position while the wrapper was still crossing the bale line.
    -- Use the measured straight pickup reach as a bounded settling heuristic;
    -- front/self-propelled pickups retain their existing shorter approach.
    if self.pickup and self.pickup.object ~= vehicle and self.pickup.z < 0 then
        self.lead = math.min(10, math.max(6, 2 + math.abs(self.pickup.z)*1.5))
    else
        self.lead = math.min(7, math.max(3, 2 + math.abs(self.pickup and self.pickup.z or -3)*0.4))
    end
end

function BaleApproachPlanner:nearestEdge(x,z)
    local best
    local polygon = self.polygon
    if not polygon or #polygon<3 then return end
    for i=1,#polygon do
        local a,b=polygon[i],polygon[i%#polygon+1]
        local dx,dz=b.x-a.x,b.z-a.z
        local length2=dx*dx+dz*dz
        if length2>0.01 then
            local t=math.max(0,math.min(1,((x-a.x)*dx+(z-a.z)*dz)/length2))
            local ex,ez=a.x+t*dx,a.z+t*dz
            local d2=(x-ex)^2+(z-ez)^2
            if not best or d2<best.d2 then
                local length=math.sqrt(length2)
                best={d2=d2,fx=dx/length,fz=dz/length}
            end
        end
    end
    if best and best.d2<math.max(8,1.5*self.radius)^2 then return best end
end

function BaleApproachPlanner:inside(x,z)
    return self.polygon and #self.polygon>2 and CpMathUtil.isPointInPolygon(self.polygon,x,z)
end

function BaleApproachPlanner:isTractorClear(bale, offset)
    -- Front pickups take the bale before the tractor reaches it. For side/rear
    -- pickups protect the tractor's swept strip using the bale's bounding radius.
    -- A rear three-point receiver approaches backwards and stops at pickup:
    -- unlike a towed side wrapper, the tractor never passes over the bale.
    if self.reversePickup and self.pickup.z+0.15+math.max(0.1,bale:getSafeDistance()-0.2)+
            BaleApproachPlanner.TRACTOR_CLEARANCE<=self.back then return true end
    if self.pickup and self.pickup.z>self.front+0.2 then return true end
    local baleRadius=math.max(0.1,bale:getSafeDistance()-0.2)
    local baleX=-offset
    local clearance = BaleApproachPlanner.TRACTOR_CLEARANCE
    return baleX+baleRadius+clearance<=self.minX+0.001 or baleX-baleRadius-clearance>=self.maxX-0.001
end

function BaleApproachPlanner:getCorrection(bale, configured)
    for step=0,5 do
        local d=step*0.1
        if self.pickup and d>self.pickup.tolerance+0.001 then break end
        if self:isTractorClear(bale,configured+d) then return d end
        if step>0 and self:isTractorClear(bale,configured-d) then return -d end
    end
    -- No safe receiving line within the agreed tolerance. Do not silently add
    -- an unbounded safety offset or persist a temporary correction in settings.
end

function BaleApproachPlanner:createPlan(bale, fx, fz, edge)
    local correction=self:getCorrection(bale,self.offset)
    if correction==nil then return end
    local bx,_,bz=bale:getPosition()
    local offset=self.offset+correction
    local lx,lz=fz,-fx
    local pickupZ=self.pickup and self.pickup.z or -3
    local tx,tz=bx+lx*offset-fx*pickupZ,bz+lz*offset-fz*pickupZ
    local travelSign=self.reversePickup and -1 or 1
    local sx,sz=tx-fx*self.lead*travelSign,tz-fz*self.lead*travelSign
    -- Mounted receivers must stop at the bale, without carrying the tractor
    -- through it. The native grabber's nearest-distance check completes pickup.
    local exit=self.pickup and self.pickup.threePoint and 0.15 or
        math.min(3,math.max(1.5,bale:getSafeDistance()+0.5))
    local plan={sx=sx,sz=sz,ex=tx+fx*exit*travelSign,ez=tz+fz*exit*travelSign,fx=fx,fz=fz,reverse=self.reversePickup,
        offset=offset,correction=correction,bale=bale,lead=self.lead,edge=edge~=nil}
    plan.goal=State3D(sx,-sz,math.atan2(-fz,fx))
    local start=PathfinderUtil.getVehiclePositionAsState3D(self.vehicle)
    local solution=PathfinderUtil.dubinsSolver:solve(start,plan.goal,self.radius)
    local length=solution:getLength(self.radius)
    if length~=length or length==math.huge then return end
    plan.score=length+self.lead+exit+math.abs(correction)*2
    if edge then
        -- Prefer a tractor line inside the selected field, with the pickup on
        -- the edge side. This is a preference, not another hard field boundary.
        if not self:inside(tx,tz) then plan.score=plan.score+2*self.radius+10 end
        if not self:inside(sx,sz) then plan.score=plan.score+self.radius end
        plan.score=plan.score+(1-math.abs(fx*edge.fx+fz*edge.fz))*self.radius
    end
    return plan
end

--- Check only the chosen receiving line with the same constraints used by its
--- pathfinder. Reuse its vehicle measurement; never rescan per candidate/step.
function BaleApproachPlanner:validatePlan(plan, constraints)
    local lx,lz=plan.fz,-plan.fx
    local original=plan.correction
    local corrections={original}
    for step=0,5 do
        if self.pickup and step*0.1>self.pickup.tolerance+0.001 then break end
        table.insert(corrections,step*0.1)
        if step>0 then table.insert(corrections,-step*0.1) end
    end
    for _,correction in ipairs(corrections) do
        if self:isTractorClear(plan.bale,self.offset+correction) then
            local shift=correction-original
            local sx,sz=plan.sx+lx*shift,plan.sz+lz*shift
            local ex,ez=plan.ex+lx*shift,plan.ez+lz*shift
            local length=math.sqrt((ex-sx)^2+(ez-sz)^2)
            local valid=true
            for i=0,math.ceil(length) do
                local d=math.min(i,length)
                local travelSign=plan.reverse and -1 or 1
                local node=State3D(sx+plan.fx*d*travelSign,-(sz+plan.fz*d*travelSign),plan.goal.t)
                node:setTrailerHeading(node.t)
                if not constraints:isValidNode(node,false,true) then valid=false;break end
            end
            if valid then
                plan.sx,plan.sz,plan.ex,plan.ez=sx,sz,ex,ez
                plan.offset,plan.correction=self.offset+correction,correction
                plan.goal=State3D(sx,-sz,plan.goal.t)
                return true
            end
        end
    end
    return false
end

--- Prefer a roughly parallel receiving line at the selected field boundary.
--- This ranks candidates, never forbids another direction or permits a collision.
function BaleApproachPlanner:getEdgePreference(plan, edge)
    if not edge then return 0 end
    local parallel=math.abs(plan.fx*edge.fx+plan.fz*edge.fz)>=
        math.cos(BaleApproachPlanner.EDGE_ANGLE_TOLERANCE)-0.000001
    local inside=true
    -- Sample the tractor centre line, including its settling section. This is
    -- a cheap field-side preference, not another collision/footprint scan.
    for i=0,4 do
        local t=i/4
        if not self:inside(plan.sx+(plan.ex-plan.sx)*t,plan.sz+(plan.ez-plan.sz)*t) then
            inside=false;break
        end
    end
    if parallel then return inside and 0 or 1 end
    return inside and 2 or 3
end

function BaleApproachPlanner:plan(bale, constraints)
    -- This is a geometric rejection, before any full path search: even the
    -- permitted pickup corrections cannot keep this bale clear of the tractor.
    -- Do not use this reason for obstacles, field-edge preferences or timeouts.
    if self:getCorrection(bale,self.offset)==nil then return nil,'offset' end
    local bx,_,bz=bale:getPosition()
    local vx,_,vz=getWorldTranslation(self.reference)
    local dx,dz=bx-vx,bz-vz
    local distance=math.sqrt(dx*dx+dz*dz)
    if distance<0.01 then return end
    local edge=self:nearestEdge(bx,bz)
    local directions={{dx/distance,dz/distance}}
    local fx,_,fz=localDirectionToWorld(self.reference,0,0,1)
    -- Keep ordinary directions as fallbacks even near an edge. A preference
    -- for parallel entry must not turn into a three-direction restriction.
    table.insert(directions,{fx,fz})
    local bearing=math.atan2(dz,dx)
    for i=1,7 do
        local angle=bearing+i*math.pi/4
        table.insert(directions,{math.cos(angle),math.sin(angle)})
    end
    if edge then
        local tangent=math.atan2(edge.fz,edge.fx)
        for _,deviation in ipairs({0,math.rad(15),-math.rad(15),
                BaleApproachPlanner.EDGE_ANGLE_TOLERANCE,-BaleApproachPlanner.EDGE_ANGLE_TOLERANCE}) do
            local angle=tangent+deviation
            table.insert(directions,{math.cos(angle),math.sin(angle)})
            table.insert(directions,{-math.cos(angle),-math.sin(angle)})
        end
    end
    local plans,seen={},{}
    for _,direction in ipairs(directions) do
        local duplicate=false
        for _,previous in ipairs(seen) do
            if direction[1]*previous[1]+direction[2]*previous[2]>0.9999 then duplicate=true;break end
        end
        if not duplicate then
            seen[#seen+1]=direction
            local plan=self:createPlan(bale,direction[1],direction[2],edge)
            if plan then plans[#plans+1]=plan end
        end
    end
    -- Stable ordering also makes identical geometry deterministic on repeats.
    for i,plan in ipairs(plans) do
        plan.directionIndex=i
        plan.edgePreference=self:getEdgePreference(plan,edge)
    end
    table.sort(plans,function(a,b)
        if a.edgePreference~=b.edgePreference then return a.edgePreference<b.edgePreference end
        if a.score~=b.score then return a.score<b.score end
        return a.directionIndex<b.directionIndex
    end)
    local best,tested=nil,0
    for _,plan in ipairs(plans) do
        -- A correction may shift a centre line over the boundary. Re-evaluate
        -- its field-side preference after validation rather than returning an
        -- outside line while another inside/parallel candidate is still valid.
        if best and plan.edgePreference>best.validatedEdgePreference then break end
        tested=tested+1
        if not constraints or self:validatePlan(plan,constraints) then
            plan.validatedEdgePreference=self:getEdgePreference(plan,edge)
            if not best or plan.validatedEdgePreference<best.validatedEdgePreference or
                (plan.validatedEdgePreference==best.validatedEdgePreference and plan.score<best.score) then
                best=plan
            end
            if plan.validatedEdgePreference==plan.edgePreference then break end
        end
    end
    if best then best.testedDirections=tested;best.directionCount=#plans end
    return best
end
