--- Reactive, additive course-offset steering. No extra Course, PPC, pathfinder
--- or full-route validation. All decisions are server-side and explicit opt-in.
CpSwerveController=CpObject()
CpSwerveController.MAX_STREET_OFFSET=3
local function blend(t) t=math.max(0,math.min(1,t));return t*t*(3-2*t) end
function CpSwerveController:init(strategy)
    self.strategy=strategy;self.vehicle=strategy.vehicle;self.offset=0;self.nextCheck=0
end
function CpSwerveController:log(format,...)
    CpUtil.debugVehicle(CpDebug.DBG_TRAFFIC,self.vehicle,'Swerve offset: '..format,...)
end
function CpSwerveController:reset()
    if self.course then self.course:setSwerveOffset(0) end
    self.course=nil;self.offset=0;self.active=nil;self.probe=nil;self.nextCheck=0;self.nextProbe=0
    self.travel=0;self.unsafe=false;self.checkCurrent=false;self.failedWasCurrent=nil;self.body=nil
    self.lastReason=nil;self.lastLoggedReason=nil;self.nextDiagnostic=0;self.failedActualPose=nil
    self.previewStep=0;self.previewHit=nil
end
function CpSwerveController:delete()
    self:reset()
    if self.helper then CpUtil.destroyNode(self.helper);self.helper=nil end
end
function CpSwerveController.fieldAllowed(strategy)
    return strategy and strategy.isSwerveAllowed and strategy:isSwerveAllowed() and
        strategy.course and strategy.course.cpPathfinderTravel==true and
        not strategy.ppc:isReversing() and not strategy.pathfinderController:isActive()
end
function CpSwerveController.allowed(strategy)
    return strategy and (CpSwerveController.fieldAllowed(strategy) or
        (strategy.isStreetSwerveAllowed and strategy:isStreetSwerveAllowed()))
end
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

function CpSwerveController:geometry()
    local node=self.vehicle:getAIDirectionNode();local parts={}
    -- Actual current child transforms, not getChildVehicles ordering. Each
    -- rigid body gets its own conservative box, preserving trailer articulation.
    for _,object in ipairs(self.vehicle:getChildVehicles()) do
        if #parts>=6 or not object.rootNode or not object.size then return nil end
        local width=math.max(object.size.width or 0,AIUtil.getWidth(object) or 0)
        local length=object.size.length or 0
        if width<=0 or length<=0 then return nil end
        local x,_,z=localToLocal(object.rootNode,node,0,0,object.size.lengthOffset or 0)
        local dx,_,dz=localDirectionToWorld(object.rootNode,0,0,1)
        local vx,_,vz=localDirectionToWorld(node,0,0,1)
        parts[#parts+1]={x=x,z=z,width=width/2+0.35,length=length/2+0.35,
            isTractor=object==self.vehicle,
            id=tostring(object.id or object.rootNode or '?'),
            angle=math.atan2(dx* vz-dz*vx,dx*vx+dz*vz)}
    end
    return parts
end
function CpSwerveController:sample(distance,offset)
    local c=self.course;local ix=self.strategy.ppc:getRelevantWaypointIx()
    local ax,_,az=c:getWaypointPositionWithSwerveOffset(ix,0)
    local bx,_,bz=c:getWaypointPositionWithSwerveOffset(math.min(ix+1,c:getNumberOfWaypoints()),0)
    local vx,_,vz=getWorldTranslation(self.vehicle:getAIDirectionNode())
    local length=math.sqrt((bx-ax)^2+(bz-az)^2)
    local remaining=distance+(length>0.01 and math.max(0,math.min(length,((vx-ax)*(bx-ax)+(vz-az)*(bz-az))/length)) or 0)
    for i=ix,math.min(c:getNumberOfWaypoints()-1,ix+80) do
        local x,_,z=c:getWaypointPositionWithSwerveOffset(i,0)
        local nx,_,nz=c:getWaypointPositionWithSwerveOffset(i+1,0)
        local d=math.sqrt((nx-x)^2+(nz-z)^2)
        if d>0.01 and remaining<=d then
            local px,py,pz=c:getWaypointPositionWithSwerveOffset(i,offset)
            local qx,qy,qz=c:getWaypointPositionWithSwerveOffset(i+1,offset)
            local t=remaining/d;local heading=MathUtil.getYRotationFromDirection(qx-px,qz-pz)
            return {x=px+t*(qx-px),y=py+t*(qy-py),z=pz+t*(qz-pz),heading=heading,index=i}
        end
        remaining=remaining-d
    end
end
function CpSwerveController:findEncounter()
    local node=self.vehicle:getAIDirectionNode();local dx,_,dz=localDirectionToWorld(node,0,0,1)
    local best,distance
    for _,vehicle in pairs(g_currentMission.vehicleSystem.vehicles) do
        if vehicle~=self.vehicle and vehicle.getRootVehicle and vehicle:getRootVehicle()==vehicle and
            vehicle.getIsCpActive and vehicle:getIsCpActive() and vehicle.getCpDriveStrategy and
            CpSwerveController.fieldAllowed(vehicle:getCpDriveStrategy()) then
            local ox,_,oz=localDirectionToWorld(vehicle:getAIDirectionNode(),0,0,1)
            local x,_,z=localToLocal(vehicle:getAIDirectionNode(),node,0,0,0)
            if dx*ox+dz*oz< -0.8 and z>18 and z<60 and math.abs(x)<6 and (not distance or z<distance) then best=vehicle;distance=z end
        end
    end
    return best,distance
end
function CpSwerveController:curveSide()
    local a,b,c=self:sample(0,0),self:sample(12,0),self:sample(24,0)
    local reference=self.strategy.streetReference
    if reference and #reference>3 then
        -- Outward compensation has its own lead-in bends. Determine inward
        -- from the nominal road where available, not from that lateral ramp.
        local current=self.strategy.ppc:getRelevantWaypointIx()
        local guess=math.floor(current/self.course:getNumberOfWaypoints()*#reference)
        local x,_,z=getWorldTranslation(self.vehicle:getAIDirectionNode())
        local nearest,best=nil,225
        for i=math.max(1,guess-80),math.min(#reference,guess+80) do
            local p=reference[i];local d=(p.x-x)^2+(-p.y-z)^2
            if d<best then best=d;nearest=i end
        end
        if nearest then
            local function at(distance)
                local used=0
                for i=nearest,math.min(#reference-1,nearest+80) do
                    local p,q=reference[i],reference[i+1]
                    local d=math.sqrt((q.x-p.x)^2+(q.y-p.y)^2)
                    if d>0.001 and used+d>=distance then
                        local t=(distance-used)/d;return {x=p.x+t*(q.x-p.x),z=-(p.y+t*(q.y-p.y))}
                    end
                    used=used+d
                end
            end
            a,b,c=at(0),at(12),at(24)
        end
    end
    if not a or not b or not c then return nil end
    local ax,az,bx,bz=b.x-a.x,b.z-a.z,c.x-b.x,c.z-b.z
    local angle=math.atan2(ax*bz-az*bx,ax*bx+az*bz)
    if math.abs(angle)<math.rad(4) then return nil end
    return angle>0 and 1 or -1
end
-- A ray fanning out beside the vehicle is not evidence that the planned line
-- is blocked. Classify the hit against that line at the hit's own station,
-- not against the tractor's present heading (especially important in bends).
function CpSwerveController:hitOnNominalPath(hit,side)
    local c=self.course;local ix=self.strategy.ppc:getRelevantWaypointIx()
    local limit=math.max(self.vehicle.size.width or 0,AIUtil.getWidth(self.vehicle) or 0)/2+0.2
    local best,right=math.huge,nil;local travelled=0
    for i=ix,math.min(c:getNumberOfWaypoints()-1,ix+80) do
        local x,_,z=c:getWaypointPositionWithSwerveOffset(i,0)
        local nx,_,nz=c:getWaypointPositionWithSwerveOffset(i+1,0)
        local dx,dz=nx-x,nz-z;local squared=dx*dx+dz*dz
        if squared>0.0001 then
            local length=math.sqrt(squared)
            local t=math.max(0,math.min(1,((hit.x-x)*dx+(hit.z-z)*dz)/squared))
            local ex,ez=hit.x-x-t*dx,hit.z-z-t*dz
            local d=ex*ex+ez*ez
            if d<best then best=d;right=(-ex*dz+ez*dx)/length end
            travelled=travelled+length
            if travelled>35 then break end
        end
    end
    return best<=limit*limit and right~=nil and right*side< -0.15,math.sqrt(best)
end
function CpSwerveController:outerHit(side)
    local controller=self.strategy.proximityController
    local pack=controller and controller.forwardLookingProximitySensorPack
    if not pack then return nil end
    pack:update()
    local selected
    for _,sensor in ipairs(pack.sensors) do
        local distance=sensor:getClosestObjectDistance()
        local shape=sensor.objectId
        local vehicle=sensor:getClosestRootVehicle()
        local object=sensor:getClosestObject()
        if shape and not vehicle and not sensor:hasHitTerrain() and distance<pack:getRange() and
            not CollisionFlag.getHasGroupFlagSet(shape,CollisionFlag.VEHICLE) and
            not CollisionFlag.getHasGroupFlagSet(shape,CollisionFlag.TRAFFIC_VEHICLE) and
            not controller:ignoreObject(object,vehicle,true,false) and sensor.closestObjectX then
            local _,_,z=worldToLocal(self.vehicle:getAIDirectionNode(),sensor.closestObjectX,sensor.closestObjectY,sensor.closestObjectZ)
            local hit={x=sensor.closestObjectX,z=sensor.closestObjectZ,distance=distance,side=side,shape=shape}
            local relevant,lateral=self:hitOnNominalPath(hit,side)
            if relevant and z>0 and (not selected or distance<selected.distance) then
                selected=hit
            elseif z>0 and not relevant and g_time>=(self.nextIgnoredHitLog or 0) then
                self.nextIgnoredHitLog=g_time+2000
                self:log('ignoring side hit %s outside/inside nominal corridor, distance %.2fm',tostring(shape),lateral)
            end
        end
    end
    return selected
end
-- Straight front rays can miss the outside of an approaching bend. Sweep the
-- existing course in short chords, one ray per update (three lateral lanes).
-- This is detection only: no route planning and no change to native braking.
function CpSwerveController:previewStreetObstacle(side)
    if not side or not self.strategy.streetSwerveSurface then return nil end
    local step=self.previewStep or 0;self.previewStep=(step+1)%12
    local station=math.floor(step/3)*6
    local half=math.max(self.vehicle.size.width or 0,AIUtil.getWidth(self.vehicle) or 0)/2
    local lateral=({-half,0,half})[step%3+1]
    local a,b=self:sample(station,lateral),self:sample(station+6,lateral)
    if not a or not b then return nil end
    local surface=self.strategy.streetSwerveSurface
    local ra,rb=surface:resolve(a.x,a.z),surface:resolve(b.x,b.z)
    if ra.fallback or rb.fallback or math.abs(ra.height-a.y)>2 or math.abs(rb.height-b.y)>2 then return nil end
    local dx,dy,dz=b.x-a.x,rb.height-ra.height,b.z-a.z
    local length=math.sqrt(dx*dx+dy*dy+dz*dz)
    if length<0.01 then return nil end
    self.previewHit=nil
    raycastClosest(a.x,ra.height+1,a.z,dx/length,dy/length,dz/length,length,
        'streetPreviewCallback',self,CpUtil.getDefaultCollisionFlags())
    local hit=self.previewHit
    if hit then
        hit.distance=station+hit.distance;hit.side=side
        if self:hitOnNominalPath(hit,side) then
            self:log('course preview obstacle %s at %.1fm, inward sign %d',tostring(hit.shape),hit.distance,side)
            return hit
        end
    end
end
function CpSwerveController:streetPreviewCallback(shape,x,y,z,distance)
    if shape==g_currentMission.terrainRootNode or
        CollisionFlag.getHasGroupFlagSet(shape,CollisionFlag.VEHICLE) or
        CollisionFlag.getHasGroupFlagSet(shape,CollisionFlag.TRAFFIC_VEHICLE) then return end
    local object=g_currentMission:getNodeObject(shape)
    if object and object.getRootVehicle then return end
    local controller=self.strategy.proximityController
    if controller and controller:ignoreObject(object,nil,true,false) then return end
    self.previewHit={shape=shape,x=x,z=z,distance=distance}
end
function CpSwerveController:startProbe(target,mode,outbound)
    local parts=self:geometry()
    if not parts then return false end
    local poses={}
    local returning=mode=='street' and self.active and self.active.target==0 and math.abs(self.offset)>0.02
    local distances={0,6,12}
    if outbound then
        local hit=self.active.hit
        local x,_,z=getWorldTranslation(self.vehicle:getAIDirectionNode())
        local horizon=math.min(30,math.max(12,math.sqrt((hit.x-x)^2+(hit.z-z)^2)+6))
        distances={0}
        for d=3,horizon,3 do distances[#distances+1]=d end
        if horizon-distances[#distances]>0.1 then distances[#distances+1]=horizon end
    end
    for _,d in ipairs(distances) do
        -- Validate the return motion, not the same parallel offset at every
        -- future pose. At the start use actual body transforms so turning
        -- trailers are not falsely rotated into roadside objects.
        local offset=target
        if returning then
            local rate=self.active.returnRate or 0.22
            offset=target>0 and math.max(0,target-d*rate) or math.min(0,target+d*rate)
        end
        if outbound then
            offset=self.offset+(target-self.offset)*blend(d/math.max(12,2*(self.strategy.turningRadius or 8)))
        end
        local p=self:sample(d,offset)
        if not p or self.course:isReverseAt(p.index) then return false end
        if outbound then
            local start=self:sample(0,self.offset)
            if not start then return false end
            local x,_,z=getWorldTranslation(self.vehicle:getAIDirectionNode())
            local weight=1-blend(d/math.max(12,2*(self.strategy.turningRadius or 8)))
            p.x=p.x+(x-start.x)*weight;p.z=p.z+(z-start.z)*weight
        end
        if (returning or outbound) and d==0 then
            p.x,p.y,p.z=getWorldTranslation(self.vehicle:getAIDirectionNode())
            local dx,_,dz=localDirectionToWorld(self.vehicle:getAIDirectionNode(),0,0,1)
            p.heading=MathUtil.getYRotationFromDirection(dx,dz);p.actual=true
        end
        p.distance=d;poses[#poses+1]=p
    end
    if outbound then
        for i=2,#poses do
            local previous,nextPose=poses[i-1],poses[math.min(#poses,i+1)]
            poses[i].heading=MathUtil.getYRotationFromDirection(nextPose.x-previous.x,nextPose.z-previous.z)
        end
    end
    for i=1,#poses-2 do
        local a,b,c=poses[i],poses[i+1],poses[i+2]
        local ux,uz,vx,vz=b.x-a.x,b.z-a.z,c.x-b.x,c.z-b.z
        local ab,bc,ac=math.sqrt(ux*ux+uz*uz),math.sqrt(vx*vx+vz*vz),math.sqrt((c.x-a.x)^2+(c.z-a.z)^2)
        if ab*bc*ac<0.01 or 2*math.abs(ux*vz-uz*vx)/(ab*bc*ac)>1/math.max(2,self.strategy.turningRadius or 8) then return false end
    end
    self.helper=self.helper or CpUtil.createNode('cpSwerveOffsetCheck',0,0,0)
    self.detector=self.detector or PathfinderCollisionDetector(self.vehicle)
    self.probe={target=target,current=math.abs(target-self.offset)<0.00001,returning=returning,outbound=outbound,
        travelRate=returning and self.active.returnRate or 0.22,mode=mode,parts=parts,poses=poses,pose=1,part=1,started=g_time,
        avoidFruit=mode=='field' and self.strategy.settings.avoidFruit:getValue()}
    return true
end
function CpSwerveController:checkPart(p,part,mode,avoidFruit)
    -- Street swerve steers the tractor past the obstacle. Do not invent future
    -- trailer poses by rigidly rotating the entire articulated train with it.
    -- Actual occupied boxes of ALL bodies remain checked at the initial pose.
    if mode=='street' and not p.actual and not part.isTractor then return true end
    local dx,dz=math.sin(p.heading),math.cos(p.heading)
    local x,z=p.x+dz*part.x+dx*part.z,p.z-dx*part.x+dz*part.z
    local yaw=p.heading+part.angle
    if mode=='field' then
        for _,sx in ipairs({-part.width,part.width}) do for _,sz in ipairs({-part.length,part.length}) do
            local px=x+math.cos(yaw)*sx+math.sin(yaw)*sz
            local pz=z-math.sin(yaw)*sx+math.cos(yaw)*sz
            if not CpFieldUtil.isOnField(px,pz) then return false,'field boundary' end
            if avoidFruit then local hasFruit,value=PathfinderUtil.hasFruit(px,pz,2,2);if hasFruit and value>0 then return false,'crop' end end
        end end
        PathfinderUtil.setWorldPositionAndRotationOnTerrain(self.helper,x,z,yaw,0.5)
    else
        local surface=self.strategy.streetSwerveSurface
        if not surface then return false,'no road surface context' end
        local road=surface:resolve(x,z)
        local expected=self.strategy:getStreetSensorHeight(x,z) or p.y
        if road.fallback or math.abs(road.height-expected)>2 then return false,'road level unavailable' end
        setTranslation(self.helper,x,road.height+0.5,z)
        setRotation(self.helper,MathUtil.getYRotationFromDirection(road.nz,road.ny),0,-MathUtil.getYRotationFromDirection(road.nx,road.ny))
        local rx,ry,rz=localRotationToWorld(self.helper,0,yaw,0);setRotation(self.helper,rx,ry,rz)
    end
    local clear=self.detector:findCollidingShapes(self.helper,self.vehicle,{width=part.width,length=part.length,xOffset=0,zOffset=0})==0
    if not clear then return false,string.format('body %s collision (%s, %.1fm ahead)',part.id,p.actual and 'actual pose' or 'predicted pose',p.distance or 0) end
    return true
end
function CpSwerveController:advanceProbe()
    local p=self.probe;if not p then return nil end
    if not p.current and not p.outbound and math.abs(self.vehicle.lastSpeedReal or 0)*1000<0.05 then self.probe=nil;return nil end
    if g_time-p.started>500 then self.failedWasCurrent=p.current;self.probe=nil;return false end
    -- At most six body checks per update, no planning-induced stop. The current
    -- validated offset remains in use until the next small increment is checked.
    for _=1,6 do
        local valid,reason=self:checkPart(p.poses[p.pose],p.parts[p.part],p.mode,p.avoidFruit)
        if not valid then self.lastReason=reason;self.failedWasCurrent=p.current;self.failedActualPose=p.poses[p.pose].actual;self.probe=nil;return false end
        p.part=p.part+1
        if p.part>#p.parts then p.part=1;p.pose=p.pose+1 end
        if p.pose>#p.poses then
            if p.outbound then
                self.active.clearTarget=p.target;self.active.target=p.target;self.active.candidate=nil
                if self.active.loggedTarget~=p.target then
                    self:log('inward corridor %.2fm is clear; steering offset enabled',p.target)
                    self.active.loggedTarget=p.target
                end
                self.probe=nil;return true
            end
            self.travel=math.max(0,(self.travel or 0)-math.abs(p.target-self.offset)/p.travelRate)
            self.offset=p.target;self.course:setSwerveOffset(self.offset);self.probe=nil;return true
        end
    end
end
-- Closed-loop street steering. Probe complete prospective offsets, not tiny
-- increments which can all still hit the original obstacle. The candidate
-- search uses the same bounded body checks and never starts a route search.
function CpSwerveController:updateStreetGoal(dt)
    local a=self.active
    if self.probe and not self.probe.outbound then self.probe=nil end
    local result=self:advanceProbe()
    if result==false or a.geometricReject then
        a.geometricReject=nil
        local rejected=a.lastCandidate or 0.25
        self:log('inward candidate %.2fm rejected: %s',a.hit.side*rejected,self.lastReason or 'radius/geometry')
        if self.failedActualPose then
            -- A currently occupied body box is different from a future path
            -- obstruction. No lateral target may override that safety stop.
            a.candidate=rejected;self.unsafe=true;self.nextProbe=g_time+250
        else
            a.candidate=rejected+0.25;self.nextProbe=g_time+30
            if a.candidate>self.MAX_STREET_OFFSET+0.001 then
                -- Never retract toward an obstacle merely because a larger
                -- offset failed. Revalidate the last usable corridor instead.
                a.candidate=a.clearTarget and math.abs(a.clearTarget) or 0.25
                self.unsafe=true;self.nextProbe=g_time+500
                self:log('no free inward corridor within %.2fm; waiting and rechecking',self.MAX_STREET_OFFSET)
            end
        end
    elseif result==true then
        self.unsafe=false;self.nextProbe=g_time+600
    end
    if a.clearTarget and not self.unsafe then
        -- This is a steering reference, not vehicle translation. It must also
        -- change at standstill so the normal PPC can steer away from a blockage.
        local seconds=math.min(dt or 16,100)/1000
        local error=a.clearTarget-self.offset
        local desired=math.max(-0.5,math.min(0.5,error))
        local velocity=a.offsetVelocity or 0
        velocity=velocity+math.max(-0.4*seconds,math.min(0.4*seconds,desired-velocity))
        -- Ease in and out rather than jumping to a constant lateral speed.
        -- Never overshoot a validated target, including when a new one arrives.
        local change=velocity*seconds
        if change*error<0 then change=0;velocity=0 end
        if math.abs(change)>math.abs(error) then change=error;velocity=0 end
        a.offsetVelocity=velocity;self.offset=self.offset+change
        self.course:setSwerveOffset(self.offset)
    end
    if not self.probe and g_time>=(self.nextProbe or 0) then
        local candidate=a.candidate
        if not candidate then
            candidate=a.clearTarget and math.abs(a.clearTarget) or 0.25
            local hit=self:outerHit(a.hit.side)
            local advanceDistance=math.max(18,math.abs(self.vehicle.lastSpeedReal or 0)*1000*3+6)
            if a.clearTarget and hit and hit.distance<advanceDistance and math.abs(self.offset-a.clearTarget)<0.1 then
                candidate=math.min(self.MAX_STREET_OFFSET,candidate+0.25)
            end
        end
        a.lastCandidate=candidate;self.failedActualPose=false;self.lastReason=nil
        if not self:startProbe(a.hit.side*candidate,'street',true) then
            a.geometricReject=true;self.lastReason='radius/geometry';self.nextProbe=g_time+30
        end
    end
    if g_time>=(self.nextDiagnostic or 0) then
        self.nextDiagnostic=g_time+2000
        self:log('street reactive: offset %.2fm, validated %s, candidate %s, unsafe %s',self.offset,
            tostring(a.clearTarget),tostring(a.lastCandidate),tostring(self.unsafe))
    end
end
function CpSwerveController:update(dt)
    if not g_server or not CpSwerveController.allowed(self.strategy) then self:reset();return end
    if self.course~=self.strategy.course then self:reset();self.course=self.strategy.course end
    local street=self.strategy.isStreetSwerveAllowed and self.strategy:isStreetSwerveAllowed()
    local mode=street and 'street' or 'field'
    self.body=self.body or CpSwerveController.bounds(self.vehicle)
    if not self.body then return end
    local remaining=self.course:getDistanceToLastWaypoint(self.strategy.ppc:getRelevantWaypointIx())
    local serviceMargin=street and self.strategy.transportService and self.strategy.transportZone or 0
    if street and not self.active and remaining>math.max(35,serviceMargin+25) then
        local side=self:curveSide();local hit=self:previewStreetObstacle(side)
        if hit then self.active={mode=mode,hit=hit,target=side*0.75} end
    end
    if not self.active and remaining>math.max(35,serviceMargin+25) and g_time>=self.nextCheck then
        self.nextCheck=g_time+(street and 150 or 500)
        if street then
            local side=self:curveSide();local hit=side and self:outerHit(side)
            if hit then self.active={mode=mode,hit=hit,target=side*0.75,lastIncrement=g_time};self:log('outer obstacle %s, inward sign %d',tostring(hit.shape),side) end
        elseif remaining>90 then
            local other,distance=self:findEncounter();local bounds=other and CpSwerveController.bounds(other)
            if bounds and remaining>distance+self.body.length+bounds.length+40 then
                self.active={mode=mode,other=other,target=math.min(6,math.max(self.body.width,bounds.width)/2+1),clearance=self.body.length+bounds.length+5}
                self:log('field encounter with %s, temporary right offset %.2fm',CpUtil.getName(other),self.active.target)
            end
        end
    end
    local a=self.active;if not a then return end
    if a.mode~=mode then self:reset();return end
    local returnDistance=street and math.max(40,4*(self.strategy.turningRadius or 8)) or math.max(12,2*(self.strategy.turningRadius or 8))
    local returnSlope=street and 0.06 or 0.22
    if remaining<math.max(30,serviceMargin+(street and returnDistance+5 or 12),math.abs(self.offset)/returnSlope+25) then a.target=0 end
    if mode=='field' then
        if a.other.isDeleted then a.target=0 else
            local _,_,z=localToLocal(a.other:getAIDirectionNode(),self.vehicle:getAIDirectionNode(),0,0,0)
            if z< -a.clearance then a.target=0 end
        end
    else
        local _,_,z=worldToLocal(self.vehicle:getAIDirectionNode(),a.hit.x,0,a.hit.z)
        local side=self:curveSide()
        if a.target~=0 then
            local clear=z<self.body.rear-4 or (side and side~=a.hit.side and not self:outerHit(a.hit.side))
            if clear then
                a.clearSince=a.clearSince or g_time
                if g_time-a.clearSince>=1500 then
                    a.target=0;self:log('obstacle clearance stable; beginning gentle return')
                end
            else a.clearSince=nil end
        end
        if a.target~=0 then self:updateStreetGoal(dt);return end
        -- A pending outward search must never reactivate a finished maneuver.
        if self.probe and self.probe.outbound then self.probe=nil end
    end
    local returning=mode=='street' and a.target==0 and math.abs(self.offset)>0.02
    if returning and not a.returnRate then a.returnRate=math.min(0.06,math.abs(self.offset)/returnDistance) end
    if returning and self.probe and not self.probe.returning then self.probe=nil end
    local speed=math.abs(self.vehicle.lastSpeedReal or 0)*1000
    if speed<0.05 then self.travel=0 else self.travel=math.min(1,(self.travel or 0)+speed*math.min(dt or 16,100)/1000) end
    local result=self:advanceProbe()
    if result==false then
        if mode=='field' and self.failedWasCurrent and math.abs(self.offset)<0.02 then
            self:log('no free field corridor; declining offset maneuver')
            self:reset();self.nextCheck=g_time+3000;return
        end
        self.unsafe=self.failedWasCurrent;self.checkCurrent=true;self.nextProbe=g_time+250
        if self.lastLoggedReason~=self.lastReason then
            self:log('%s rejected: %s',self.unsafe and 'current corridor' or 'offset increment',self.lastReason or 'timeout')
            self.lastLoggedReason=self.lastReason
        end
    elseif result==true then self.unsafe=false end
    if not self.probe and g_time>=(self.nextProbe or 0) then
        self.nextProbe=g_time+100
        -- Distance-dependent slew: do not move the steering line while parked.
        -- Only a small constant-time arithmetic update, not a new curve/course.
        local slew=returning and a.returnRate or 0.22
        local step=math.min(returning and 0.025 or 0.12,(self.travel or 0)*slew)
        if returning then
            -- Ease out over the final 30cm without an endless asymptotic tail.
            step=step*math.max(0.25,math.min(1,math.abs(self.offset)/0.3))
        end
        local target=self.offset+math.max(-step,math.min(step,a.target-self.offset))
        if returning and (self.checkCurrent or self.unsafe or speed<0.05) then
            self.checkCurrent=false
            -- This validates a return corridor without changing the present
            -- offset. Once clear, ordinary driving supplies the slew distance.
            if not self:startProbe(self.offset,mode) then self.unsafe=true end
        elseif self.checkCurrent or self.unsafe then
            self.checkCurrent=false
            if not self:startProbe(self.offset,mode) then self.unsafe=true end
        elseif math.abs(target-self.offset)>0.00001 and not self:startProbe(target,mode) then
            if math.abs(self.offset)<0.02 then self:reset();self.nextCheck=g_time+3000;return end
            self.checkCurrent=true
        end
    end
    if a.target==0 and math.abs(self.offset)<0.02 and not self.probe then
        self:log('offset returned to zero');self:reset();self.nextCheck=g_time+(street and 3000 or 1000)
    end
    if self.active and g_time>=(self.nextDiagnostic or 0) then
        self.nextDiagnostic=g_time+2000
        self:log('%s: offset %.2fm, target %.2fm, unsafe %s',mode,self.offset,a.target,tostring(self.unsafe))
    end
end
-- Existing drive-data hook only limits speed. The ordinary PPC reads the shifted
-- course in its normal update; no second goal controller or waypoint stream.
function CpSwerveController:apply(gx,gz,moveForwards)
    if not moveForwards then self:reset();return gx,gz end
    if self.active then
        self.strategy:setMaxSpeed(self.active.mode=='street' and 15 or 10)
        if self.unsafe then self.strategy:setMaxSpeed(0) end
    end
    return gx,gz
end
