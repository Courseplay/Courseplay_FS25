--- Opt-in field/pathfinder encounter handling. Does not change the nominal
--- course, its offsets, waypoint listeners, or the common PPC speed profile.
--- The first implementation deliberately rejects bends and narrow corridors.
CpSwerveController=CpObject()
local function smooth(t) t=math.max(0,math.min(1,t));return t*t*t*(10+t*(-15+6*t)) end
local function heading(node) local x,_,z=localDirectionToWorld(node,0,0,1);return x,z end
function CpSwerveController:init(strategy)
    self.strategy=strategy;self.vehicle=strategy.vehicle;self.nextCheck=0
end
function CpSwerveController:log(format,...)
    CpUtil.debugVehicle(CpDebug.DBG_TRAFFIC,self.vehicle,'Swerve: '..format,...)
end
function CpSwerveController:reset()
    if self.ppc then self.ppc:delete();self.ppc=nil end
    self.active=nil;self.blocked=false;self.validation=nil
end
function CpSwerveController:delete()
    self:reset()
    if self.helper then CpUtil.destroyNode(self.helper);self.helper=nil end
end
function CpSwerveController.allowed(strategy)
    return strategy and strategy.isSwerveAllowed and strategy:isSwerveAllowed() and
        strategy.course and strategy.course.cpPathfinderTravel==true and
        not strategy.ppc:isReversing() and not strategy.pathfinderController:isActive()
end
-- A deliberately conservative whole-consist rectangle, including every child,
-- so a second trailer or wide attached tool cannot be silently omitted.
function CpSwerveController.bounds(vehicle)
    local node=vehicle:getAIDirectionNode();local front,rear,left,right=0,0,0,0
    for _,object in ipairs(vehicle:getChildVehicles()) do
        if not object.rootNode or not object.size then return nil end
        local halfWidth=math.max(object.size.width or 0,AIUtil.getWidth(object) or 0)/2
        local halfLength=(object.size.length or 0)/2
        if halfWidth<=0 or halfLength<=0 then return nil end
        for _,x in ipairs({-halfWidth,halfWidth}) do for _,z in ipairs({-halfLength,halfLength}) do
            local lx,_,lz=localToLocal(object.rootNode,node,x,0,z+(object.size.lengthOffset or 0))
            left=math.max(left,lx);right=math.min(right,lx)
            front=math.max(front,lz);rear=math.min(rear,lz)
        end end
    end
    return {front=front+0.75,rear=rear-0.75,left=left+0.75,right=right-0.75,
        width=left-right+1.5,length=front-rear+1.5}
end
function CpSwerveController:findEncounter()
    local node=self.vehicle:getAIDirectionNode();local dx,dz=heading(node)
    local best,distance
    for _,vehicle in pairs(g_currentMission.vehicleSystem.vehicles) do
        if vehicle~=self.vehicle and vehicle.getRootVehicle and vehicle:getRootVehicle()==vehicle and
            vehicle.getIsCpActive and vehicle:getIsCpActive() and vehicle.getCpDriveStrategy then
            local other=vehicle:getCpDriveStrategy()
            if CpSwerveController.allowed(other) then
                local ox,oz=heading(vehicle:getAIDirectionNode())
                local x,_,z=localToLocal(vehicle:getAIDirectionNode(),node,0,0,0)
                if dx*ox+dz*oz< -0.8 and z>18 and z<60 and math.abs(x)<6 and (not distance or z<distance) then
                    best=vehicle;distance=z
                end
            end
        end
    end
    return best,distance
end
-- Quintic lateral shift, a passing plateau, then a smooth return. Right is
-- negative vehicle-local X. Both opposing vehicles use their own right side.
function CpSwerveController.makePath(x,z,dx,dz,initialError,shift,ramp,plateauEnd)
    local points={};local total=plateauEnd+ramp
    for s=0,math.ceil(total) do
        s=math.min(s,total)
        local amount=s<ramp and smooth(s/ramp) or (s>plateauEnd and 1-smooth((s-plateauEnd)/ramp) or 1)
        local lateral=initialError*(1-smooth(s/ramp))-shift*amount
        points[#points+1]={x=x+dx*s+dz*lateral,z=z+dz*s-dx*lateral,s=s}
    end
    return points,total
end
function CpSwerveController:plan(other,distance)
    local strategy=self.strategy;local course=strategy.course
    local own=CpSwerveController.bounds(self.vehicle);local theirs=CpSwerveController.bounds(other)
    if not own or not theirs then return false end
    local ix=strategy.ppc:getRelevantWaypointIx()
    if ix>=course:getNumberOfWaypoints() then return false end
    local ax,_,az=course:getWaypointPosition(ix);local bx,_,bz=course:getWaypointPosition(ix+1)
    local dx,dz=bx-ax,bz-az;local length=math.sqrt(dx*dx+dz*dz)
    if length<0.1 then return false end
    dx,dz=dx/length,dz/length
    local node=self.vehicle:getAIDirectionNode();local vx,_,vz=getWorldTranslation(node)
    local hx,hz=heading(node)
    if dx*hx+dz*hz<0.98 then return false end
    local along=(vx-ax)*dx+(vz-az)*dz
    local x,z=ax+dx*along,az+dz*along
    local error=(vx-x)*dz-(vz-z)*dx
    if math.abs(error)>1 then return false end
    -- Margin for the simple whole-train envelope; narrow routes intentionally fail.
    local radius=math.max(strategy.turningRadius or 0,own.length*0.6,8)
    local cutIn=math.min(4,own.length*own.length/(8*radius))
    local shift=math.max(own.width,theirs.width)/2+cutIn+0.75
    local ramp=math.max(18,math.sqrt(8*(shift+math.abs(error))*radius))
    local plateauEnd=math.max(ramp+10,distance+own.length+theirs.length+10)
    local points,total=CpSwerveController.makePath(x,z,dx,dz,error,shift,ramp,plateauEnd)
    if total>180 or course:getDistanceToLastWaypoint(ix)<total+25 then return false end
    -- Do not shortcut a curved nominal route with the straight encounter path.
    local covered=false
    for i=ix,course:getNumberOfWaypoints() do
        local px,_,pz=course:getWaypointPosition(i)
        local forward=(px-x)*dx+(pz-z)*dz
        if forward>=0 then
            if math.abs((px-x)*dz-(pz-z)*dx)>0.75 or course:isReverseAt(i) then return false end
            if forward>=total then covered=true;break end
        end
    end
    if not covered then return false end
    local curvatureLimit=1/(strategy.turningRadius or 8)
    for i=2,#points-1 do
        local a,b,c=points[i-1],points[i],points[i+1]
        local ux,uz,vx,vz=b.x-a.x,b.z-a.z,c.x-b.x,c.z-b.z
        local ab,bc,ac=math.sqrt(ux*ux+uz*uz),math.sqrt(vx*vx+vz*vz),math.sqrt((c.x-a.x)^2+(c.z-a.z)^2)
        if 2*math.abs(ux*vz-uz*vx)/(ab*bc*ac)>curvatureLimit then return false end
    end
    self.helper=self.helper or CpUtil.createNode('cpSwerveCheck',0,0,0)
    -- The opposing CP vehicle is moving too: its present position must not
    -- invalidate the complete future path. Only the initial static scan ignores
    -- that one partner. Live checks below and native proximity never ignore it.
    self.detector=PathfinderCollisionDetector(self.vehicle,{other})
    -- Inflate sideways for trailer cut-in. This is a conservative envelope,
    -- not an exact multi-articulation simulation.
    local box={width=own.width/2+cutIn,length=own.length/2,
        xOffset=(own.left+own.right)/2,zOffset=(own.front+own.rear)/2}
    self.validation={points=points,index=1,box=box,other=other,nominal=course,
        x=x,z=z,dx=dx,dz=dz,total=total,plateauEnd=plateauEnd,clearance=own.length+theirs.length+5,
        avoidFruit=strategy.settings.avoidFruit:getValue(),started=g_time}
    return true
end
function CpSwerveController:validPose(p,q,box,avoidFruit)
    local dx,dz=q.x-p.x,q.z-p.z;local length=math.sqrt(dx*dx+dz*dz)
    if length<0.001 then return false end
    dx,dz=dx/length,dz/length
    -- Field-only initial milestone: require the conservative corridor on field.
    for _,side in ipairs({-box.width,0,box.width}) do
        local x,z=p.x+dz*(box.xOffset+side),p.z-dx*(box.xOffset+side)
        if not CpFieldUtil.isOnField(x,z) then return false end
        if avoidFruit then
            local hasFruit,value=PathfinderUtil.hasFruit(x,z,3,3)
            if hasFruit and value>0 then return false end
        end
    end
    for _,forward in ipairs({box.zOffset-box.length,box.zOffset+box.length}) do
        for _,side in ipairs({-box.width,box.width}) do
            local x=p.x+dx*forward+dz*(box.xOffset+side)
            local z=p.z+dz*forward-dx*(box.xOffset+side)
            if not CpFieldUtil.isOnField(x,z) then return false end
        end
    end
    PathfinderUtil.setWorldPositionAndRotationOnTerrain(self.helper,p.x,p.z,MathUtil.getYRotationFromDirection(dx,dz),0.5)
    return self.detector:findCollidingShapes(self.helper,self.vehicle,box)==0
end
function CpSwerveController:apply(gx,gz,moveForwards)
    if not g_server or not moveForwards or not CpSwerveController.allowed(self.strategy) then self:reset();return gx,gz end
    if self.active and self.active.nominal~=self.strategy.course then self:reset() end
    if self.validation then
        local v=self.validation
        if v.nominal~=self.strategy.course or g_time-v.started>5000 or v.other.isDeleted or
            not CpSwerveController.allowed(v.other:getCpDriveStrategy()) then self:reset();return gx,gz end
        -- Bound native overlap/fruit queries per frame. Never drive an unchecked path.
        local last=math.min(#v.points-1,v.index+7)
        for i=v.index,last do
            if not self:validPose(v.points[i],v.points[i+1],v.box,v.avoidFruit) then
                self:log('right-side corridor blocked; keep nominal path and proximity stop')
                self:reset();self.nextCheck=g_time+3000;return gx,gz
            end
        end
        v.index=last+1
        if v.index>=#v.points then
            local course=Course(self.vehicle,v.points,true)
            self.ppc=PurePursuitController(self.vehicle);self.ppc:setCourse(course);self.ppc:initialize(1)
            self.detector=PathfinderCollisionDetector(self.vehicle)
            self.active=v;self.validation=nil;self:log('passing %s on own right, %.1fm path',CpUtil.getName(v.other),v.total)
        end
        self.strategy:setMaxSpeed(0)
        return gx,gz
    end
    if self.active then
        local a=self.active;local x,_,z=getWorldTranslation(self.vehicle:getAIDirectionNode())
        if g_devHelper and g_devHelper.isEnabled and CpDebug:isChannelActive(CpDebug.DBG_TRAFFIC,self.vehicle) then
            for i=1,#a.points-3,3 do
                local p,q=a.points[i],a.points[i+3]
                local py=getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,p.x,0,p.z)+0.25
                local qy=getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,q.x,0,q.z)+0.25
                DebugUtil.drawDebugLine(p.x,py,p.z,q.x,qy,q.z,0.2,1,0.2)
            end
        end
        local progress=(x-a.x)*a.dx+(z-a.z)*a.dz
        if progress>=a.total-1 then self:log('returned to nominal path');self:reset();self.nextCheck=g_time+2000;return gx,gz end
        local behind=-math.huge
        if not a.other.isDeleted then
            local ox,_,oz=getWorldTranslation(a.other:getAIDirectionNode())
            behind=(ox-x)*a.dx+(oz-z)*a.dz
        end
        -- Do not start returning while either complete consist may still overlap.
        if progress>=a.plateauEnd-10 and behind> -a.clearance then self.strategy:setMaxSpeed(0) end
        self.ppc:update()
        local px,_,pz=self.ppc:getGoalPointPosition()
        local ci=self.ppc:getRelevantWaypointIx()
        local points=a.points
        for i=ci,math.min(#points-1,ci+3) do
            if not self:validPose(points[i],points[i+1],a.box,a.avoidFruit) then self.strategy:setMaxSpeed(0);break end
        end
        self.strategy:setMaxSpeed(10)
        return px,pz
    end
    if g_time>=self.nextCheck then
        self.nextCheck=g_time+1000
        local other,distance=self:findEncounter()
        if other and not self:plan(other,distance) then
            self:log('encounter with %s: no suitable straight path with sufficient return distance',CpUtil.getName(other))
            self.nextCheck=g_time+3000
        end
    end
    return gx,gz
end
