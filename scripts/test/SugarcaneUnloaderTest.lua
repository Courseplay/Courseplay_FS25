-- Standalone geometry and lifecycle tests for CP sugarcane unloading.
dofile('scripts/CpObject.lua')
AIDriveStrategyCourse=CpObject()
CpUtil={isVehicleDebugActive=function() return false end,getName=function() return "Test" end}
CpDebug={}
MathUtil={vector2Length=function(x,z) return math.sqrt(x*x+z*z) end,
    normalizeRotationForShortestPath=function(angle,reference)
        while angle-reference>math.pi do angle=angle-2*math.pi end
        while angle-reference< -math.pi do angle=angle+2*math.pi end
        return angle
    end}
CpMathUtil={clamp=function(v,a,b) return math.max(a,math.min(b,v)) end,isSameDirection=function() return true end}
getWorldTranslation=function(n) return n.x or 0,n.y or 0,n.z or 0 end
getParent=function(n) return n.parent or {x=0,z=0} end
localDirectionToWorld=function(n,x,y,z)
    local a=math.rad(n.angle or 0)
    return math.cos(a)*x+math.sin(a)*z,y,-math.sin(a)*x+math.cos(a)*z
end
worldDirectionToLocal=function(n,x,y,z) return localDirectionToWorld({angle=-(n.angle or 0)},x,y,z) end
localToWorld=function(n,x,y,z)
    local dx,dy,dz=localDirectionToWorld(n,x,y,z)
    return (n.x or 0)+dx,(n.y or 0)+dy,(n.z or 0)+dz
end
worldToLocal=function(n,x,y,z) return worldDirectionToLocal(n,x-(n.x or 0),y-(n.y or 0),z-(n.z or 0)) end
localToLocal=function(a,b,x,y,z) return worldToLocal(b,localToWorld(a,x,y,z)) end
AIUtil={getWidth=function(o) return o.size.width end}
local field,crop
CpFieldUtil={isOnField=function(...) return field(...) end}
PathfinderUtil={hasFruit=function(...) return crop(...) end}
dofile('scripts/ai/SugarcaneUnloadTarget.lua')
dofile('scripts/ai/strategies/AIDriveStrategyUnloadCombine.lua')
local function setting(value) return {getValue=function() return value end} end
local function fixture()
    local harvester={node={x=0,z=0},size={width=3,length=8},lastSpeedReal=5/3600}
    harvester.rootNode=harvester.node
    harvester.getAIDirectionNode=function(self) return self.node end
    harvester.getChildVehicles=function(self) return {self} end
    harvester.getLastSpeed=function(self) return self.lastSpeedReal*3600 end
    local yaw={node={x=0,z=-2,parent=harvester.node},autoAimYRotation=true,autoAimInvertZ=true,
        minRotationLimits={nil,-math.pi/2},maxRotationLimits={nil,math.pi/2},states={[2]={rotation={0,0,0}}}}
    local cs={autoAim=true,buffered=true,manual=false,discharging=false,movingPipe=false,percent=50,turning=false,waiting=false,
        combineController={},pipeController={baseX=0,baseZ=-7.7,pipeSpec={nodes={yaw}}}}
    cs.combineController.isSugarcaneHarvesterWithBunker=function() return cs.buffered end
    cs.hasAutoAimPipe=function(self) return self.autoAim end
    cs.isManualProxy=function(self) return self.manual end
    cs.getPipeOffsetReferenceNode=function() return harvester.node end
    cs.pipeController.getPipeOffset=function(self) return self.baseX,self.baseZ end
    cs.getPipeOffset=function(self,x,z) return self.pipeController.baseX+(x or 0),self.pipeController.baseZ+(z or 0) end
    cs.isDischarging=function(self) return self.discharging end
    cs.isPipeMoving=function(self) return self.movingPipe end
    cs.getFieldworkCourse=function() end
    cs.getFillLevelPercentage=function(self) return self.percent end
    cs.alwaysNeedsUnloader=function() return false end
    cs.willWaitForUnloadToFinish=function(self) return self.waiting end
    cs.isTurning=function(self) return self.turning end
    cs.isFinishingRow=function() return false end
    cs.isManeuvering=function() return false end
    local tractor={node={x=3,z=-15},size={width=3,length=5}}
    tractor.rootNode=tractor.node
    tractor.getAIDirectionNode=function(self) return self.node end
    local trailer={rootNode={x=3,z=-24},size={width=3,length=10}}
    trailer.aim={x=3,y=2,z=-24}
    trailer.getFillUnitAutoAimTargetNode=function(self) return self.aim end
    trailer.getAttacherVehicle=function() return tractor end
    trailer.getActiveInputAttacherJoint=function()
        local x,y,z=localToWorld(tractor.node,0,0,-3)
        return {node={x=x,y=y,z=z}}
    end
    tractor.getChildVehicles=function(self) return {self,trailer} end
    local target={node=trailer.aim,trailer=trailer,fillUnitIx=1}
    local u=setmetatable({vehicle=tractor,combineToUnload=harvester,best=target,maxSpeed=math.huge,
        settings={combineOffsetX=setting(0),combineOffsetZ=setting(0),fieldSpeed=setting(15),avoidFruit=setting(true)},
        ppc={getNormalLookaheadDistance=function() return 5 end,getLookaheadDistance=function() return 5 end},
        followCourse={setOffset=function() end,getCurrentWaypointIx=function() return 1 end,isTurnStartAtIx=function() return false end},
        states={UNLOADING_MOVING_COMBINE={},UNLOADING_STOPPED_COMBINE={}}},{__index=AIDriveStrategyUnloadCombine})
    u.state=u.states.UNLOADING_MOVING_COMBINE
    u.getCombineStrategy=function() return cs end
    u.getBestTargetNode=function(self) return self.best end
    u.getPipeOffsetReferenceNode=function() return harvester.node end
    u.setMaxSpeed=function(self,v) self.maxSpeed=math.min(self.maxSpeed,v) end
    u.debug=function() end;u.debugSparse=function() end;u.renderText=function() end;u.debugIf=function() end
    u.changeToUnloadWhenTrailerFull=function() return false end
    u.isBehindAndAlignedToCombine=function() return true end
    u.isInFrontAndAlignedToMovingCombine=function() return false end
    -- Analytic stand-in for a PPC following a straight, laterally offset course.
    -- Curve tests below replace this with an independent forward course goal.
    u.ppc.getGoalPointPosition=function()
        local x=u:getSugarcaneUnloadTarget():getOffset()
        local _,_,z=localToLocal(tractor.node,harvester.node,0,0,0)
        return localToWorld(harvester.node,x or 0,0,z+5)
    end
    return u,cs,trailer,yaw
end
local count=0
local function test(name,fn)
    g_time=0;field=function() return true end;crop=function() return false end
    fn();count=count+1;print('PASS '..name)
end

test('precise mode only applies to CP buffered sugarcane with auto aim',function()
    local u,cs=fixture()
    assert(u:usesPreciseSugarcaneAlignment())
    cs.manual=true;assert(not u:usesPreciseSugarcaneAlignment())
    cs.manual=false;cs.buffered=false;assert(not u:usesPreciseSugarcaneAlignment())
    cs.buffered=true;cs.autoAim=false;assert(not u:usesPreciseSugarcaneAlignment())
end)
test('a reachable side position keeps an interior point and vehicle clearance',function()
    local u=fixture();local h=u:getSugarcaneUnloadTarget();local point=h:getTarget()
    assert(point and point.x>3)
    local geometry=h:getGeometry()
    assert(math.abs(MathUtil.vector2Length(point.x-geometry.px,point.z-geometry.pz)-geometry.radius)<0.001)
    assert(h:isPositionClear(geometry,h.aim,point.x,point.z))
    assert(math.abs(h.aim.x)<=1 and math.abs(h.aim.z)<=4.5)
end)
test('position does not chase current pipe rotation',function()
    local u,cs,trailer,yaw=fixture();local h=u:getSugarcaneUnloadTarget();local a=h:getTarget()
    yaw.node.angle=70;g_time=600
    local b=h:getTarget()
    assert(a==b and a.x==b.x and a.z==b.z)
end)

local function articulate(u,trailer,degrees)
    local hx,_,hz=localToWorld(u.vehicle.node,0,0,-3)
    trailer.rootNode.angle=(u.vehicle.node.angle or 0)+degrees
    local dx,_,dz=localDirectionToWorld(trailer.rootNode,0,0,6)
    trailer.rootNode.x,trailer.rootNode.z=hx-dx,hz-dz
    trailer.aim.x,trailer.aim.z=trailer.rootNode.x,trailer.rootNode.z
end

test('a trailer swinging in does not invalidate or move the planned target',function()
    local u,cs,trailer=fixture();local h=u:getSugarcaneUnloadTarget()
    local point=h:getTarget();assert(point)
    local x,z=h:getOffset()
    for step,angle in ipairs({35,-35,60,-60,0}) do
        articulate(u,trailer,angle);g_time=step*600
        local nextPoint,reason=h:getTarget()
        assert(nextPoint==point,reason)
        local nextX,nextZ=h:getOffset()
        assert(math.abs(nextX-x)<0.001 and math.abs(nextZ-z)<0.001)
    end
end)

test('an initially angled trailer has the same straight receiving destination',function()
    local straight=fixture();local expectedX,expectedZ=straight:getSugarcaneUnloadTarget():getOffset()
    local u,cs,trailer=fixture();articulate(u,trailer,50)
    local x,z=u:getSugarcaneUnloadTarget():getOffset()
    assert(x and math.abs(x-expectedX)<0.001 and math.abs(z-expectedZ)<0.001)
end)

test('planned overlap with the harvester is still rejected',function()
    local u=fixture();local h=u:getSugarcaneUnloadTarget();assert(h:getTarget())
    local clear,reason=h:isPositionClear(h:getGeometry(),h.aim,0,-7.7)
    assert(not clear and reason=='vehicle-clearance')
end)

test('unknown attachment geometry cannot bypass target clearance',function()
    local u,cs,trailer=fixture();trailer.getActiveInputAttacherJoint=nil
    local point,reason=u:getSugarcaneUnloadTarget():getTarget()
    assert(not point and reason=='unknown-attachment')
end)

test('dolly and trailer use their hitch chain regardless of child order',function()
    local u,cs,trailer=fixture()
    local dolly={rootNode={x=3,z=-20},size={width=2,length=3},
        getAttacherVehicle=function() return u.vehicle end,
        getActiveInputAttacherJoint=function()
            local x,y,z=localToWorld(u.vehicle.node,0,0,-3)
            return {node={x=x,y=y,z=z}}
        end}
    trailer.rootNode.z=-28;trailer.aim.z=-28
    trailer.getAttacherVehicle=function() return dolly end
    trailer.getActiveInputAttacherJoint=function()
        local x,y,z=localToWorld(dolly.rootNode,0,0,-2)
        return {node={x=x,y=y,z=z}}
    end
    u.vehicle.getChildVehicles=function() return {u.vehicle,trailer,dolly} end
    local h=u:getSugarcaneUnloadTarget();local p=h:getTarget();assert(p)
    local x,z=h:getOffset()
    local hx,_,hz=localToWorld(u.vehicle.node,0,0,-3)
    dolly.rootNode.angle=30
    local dx,_,dz=localDirectionToWorld(dolly.rootNode,0,0,2)
    dolly.rootNode.x,dolly.rootNode.z=hx-dx,hz-dz
    hx,_,hz=localToWorld(dolly.rootNode,0,0,-2)
    trailer.rootNode.angle=-25
    dx,_,dz=localDirectionToWorld(trailer.rootNode,0,0,6)
    trailer.rootNode.x,trailer.rootNode.z=hx-dx,hz-dz
    g_time=600
    assert(h:getTarget()==p)
    local nx,nz=h:getOffset()
    assert(math.abs(nx-x)<0.001 and math.abs(nz-z)<0.001)
end)
test('GIANTS moving fill target does not move the snapshotted receiving point',function()
    local u,cs,trailer=fixture();local h=u:getSugarcaneUnloadTarget();assert(h:getTarget())
    local x,y,z=h:getAimWorldPosition();trailer.aim.z=trailer.aim.z+3
    local x2,y2,z2=h:getAimWorldPosition();assert(x==x2 and y==y2 and z==z2)
end)

test('configured fill range adds forward reserve without moving the native node',function()
    local u,cs,trailer=fixture()
    trailer.aim.parent=trailer.rootNode
    trailer.aim.z=trailer.rootNode.z+1.6
    local native={node=trailer.aim,baseTrans={0,2,1.6},startZ=1.6,endZ=-1.4}
    trailer.getFillUnitByIndex=function() return {autoAimTarget=native} end
    local h=u:getSugarcaneUnloadTarget();assert(h:getTarget())
    assert(math.abs(h.aim.z+0.4)<0.001)
    assert(trailer.aim.z==trailer.rootNode.z+1.6 and native.baseTrans[3]==1.6)
    local x,z=h:getOffset()
    trailer.aim.z=trailer.rootNode.z-1.4;g_time=600
    local nx,nz=h:getOffset()
    assert(math.abs(nx-x)<0.001 and math.abs(nz-z)<0.001)
end)

test('reversed fill range and transformed parent retain the forward reserve',function()
    local u,cs,trailer=fixture()
    local parent={x=trailer.rootNode.x,y=0,z=trailer.rootNode.z-1,angle=0}
    local native={node={parent=parent},baseTrans={0,2,1},startZ=-1,endZ=3}
    trailer.getFillUnitByIndex=function(self,index) assert(index==1);return {autoAimTarget=native} end
    local h=u:getSugarcaneUnloadTarget();assert(h:getTarget())
    assert(math.abs(h.aim.z+0.5)<0.001)
end)

test('short fill range limits forward reserve to retain interior space',function()
    local u,cs,trailer=fixture()
    trailer.getFillUnitByIndex=function() return {autoAimTarget={node={parent=trailer.rootNode},
        baseTrans={0,2,0},startZ=-0.2,endZ=0.2}} end
    local h=u:getSugarcaneUnloadTarget();assert(h:getTarget())
    assert(math.abs(h.aim.z+0.1)<0.001)
end)

test('invalid configured fill range falls back to the existing native receiving point',function()
    local u,cs,trailer=fixture()
    trailer.getFillUnitByIndex=function() return {autoAimTarget={node={parent=trailer.rootNode},
        baseTrans={0,2,0},startZ=30,endZ=40}} end
    local h=u:getSugarcaneUnloadTarget();assert(h:getTarget());assert(h.aim.z==0)
end)
test('receiving point follows trailer movement and articulation',function()
    local u,cs,trailer=fixture();local h=u:getSugarcaneUnloadTarget();assert(h:getTarget())
    trailer.rootNode.x=4;trailer.rootNode.z=-22
    local x,_,z=h:getAimWorldPosition();assert(x==4 and z==-22)
end)
test('unknown or edge-only receiving geometry is rejected',function()
    local u,cs,trailer=fixture();trailer.size=nil
    local point,reason=u:getSugarcaneUnloadTarget():getTarget();assert(not point and reason=='no-interior-target')
end)
test('a fill point too close to the rim is not selected',function()
    local u,cs,trailer=fixture();trailer.aim.x=4.4
    assert(not u:getSugarcaneUnloadTarget():getTarget())
end)
test('yaw limits and an angular reserve are respected',function()
    local u,cs,trailer,yaw=fixture();yaw.minRotationLimits[2]=-0.2;yaw.maxRotationLimits[2]=0.2
    assert(not u:getSugarcaneUnloadTarget():getTarget())
end)
test('reachable outer side may be selected beside the field',function()
    local u=fixture();field=function(x) return x<2 end
    local point=u:getSugarcaneUnloadTarget():getTarget();assert(point and point.x>0)
end)
test('clear verge remains usable when the field side has fruit',function()
    local u=fixture();field=function(x) return x<2 end;crop=function(x) return x< -2 end
    local point=u:getSugarcaneUnloadTarget():getTarget();assert(point and point.x>0)
end)
test('fruit blocks off-field targets until fruit avoidance is disabled',function()
    local u=fixture();crop=function() return true end
    field=function() return false end
    assert(not u:getSugarcaneUnloadTarget():getTarget())
    u.settings.avoidFruit=setting(false);g_time=600
    assert(u:getSugarcaneUnloadTarget():getTarget())
    field=function() return false end;g_time=1200
    assert(u:getSugarcaneUnloadTarget():getTarget())
end)
test('selected side stays fixed when it becomes blocked',function()
    local u=fixture();local h=u:getSugarcaneUnloadTarget();local p=h:getTarget();assert(p and p.x>0)
    crop=function(x) return x>2 end;g_time=600
    assert(not h:getTarget() and h.position==p)
end)
test('small manual offsets work and out-of-reach offsets stop',function()
    local u=fixture();local h=u:getSugarcaneUnloadTarget();local x,z=h:getOffset();assert(x)
    u.settings.combineOffsetX=setting(0.1)
    local x2,z2=h:getOffset();assert(x2 and math.abs(x2-(x-0.1))<0.001 and z==z2)
    u.settings.combineOffsetZ=setting(-10)
    assert(h:getOffset()==nil)
end)
test('switching compartments selects a fresh interior point',function()
    local u,cs,trailer=fixture();local h=u:getSugarcaneUnloadTarget();assert(h:getTarget())
    local first=h.receiver
    u.best={node=trailer.aim,trailer=trailer,fillUnitIx=2}
    assert(h:getTarget() and h.receiver~=first)
end)
test('missing receiver stops instead of inheriting a previous drive speed',function()
    local u=fixture();u.best=nil
    u:driveBesideSugarcane();assert(u.maxSpeed==0)
end)
test('pipe offsets come from the stable target instead of generic chopper spacing',function()
    local u=fixture();local x,z=u:getPipeOffset(u.combineToUnload)
    assert(x>3 and z<0)
    assert(u:getAutoAimPipeOffsetX()==x)
end)
test('short-range conveyor retains proximity speed control and assigned-vehicle hits',function()
    local u=fixture()
    assert(u:isProximitySpeedControlEnabled())
    assert(not u:ignoreProximityObject(nil,u.combineToUnload,true,false))
end)
test('ordinary auto-aim harvesters keep their existing proximity mode',function()
    local u,cs=fixture();cs.buffered=false
    assert(not u:isProximitySpeedControlEnabled())
    assert(u:ignoreProximityObject(nil,u.combineToUnload,true,false))
end)
test('precise driving aligns the actual trailer receiving point',function()
    local u=fixture();local gx,gz=u:driveBesideCombine()
    assert(gx and gz and u.maxSpeed>0)
    local x,z=u:getPipeOffset(u.combineToUnload)
    assert(math.abs(gx-x)<0.001)
end)
test('moving ordinary combine uses existing alignment without constructing a sugarcane target',function()
    local u,cs=fixture();cs.buffered=false;cs.autoAim=false
    local gx,gz=u:driveBesideCombine()
    assert(gx and gz and not u.sugarcaneUnloadTarget)
end)
test('ordinary combine still finishes when its bunker is empty',function()
    local u,cs=fixture();cs.percent=0;cs.buffered=false
    u.driveBesideCombine=function() return 0,0 end
    local finished=false
    u.onUnloadingMovingCombineFinished=function() finished=true end
    u:unloadMovingCombine();assert(finished)
end)

test('sugarcane keeps following when its small buffer briefly empties during work',function()
    local u,cs=fixture();cs.percent=0
    local finished=false
    u.onUnloadingMovingCombineFinished=function() finished=true end
    u:unloadMovingCombine();assert(not finished)
    cs.percent=10;g_time=600
    u:unloadMovingCombine();assert(not finished)
end)

test('empty sugarcane buffer can still finish for a turn or final unload wait',function()
    for _,state in ipairs({'turning','waiting'}) do
        local u,cs=fixture();cs.percent=0;cs[state]=true
        local finished=false
        u.onUnloadingMovingCombineFinished=function() finished=true end
        u:unloadMovingCombine();assert(finished)
    end
end)

test('sugarcane follows the course around a bend instead of a rearward tangent',function()
    local u,cs,trailer=fixture()
    assert(u:getSugarcaneUnloadTarget():getTarget())
    u.sugarcaneFollowEstablished=true
    u.vehicle.node.angle=-80;articulate(u,trailer,0)
    local gx,gy,gz=localToWorld(u.vehicle.node,0,0,7)
    u.ppc.getGoalPointPosition=function() return gx,gy,gz end
    local x,z=u:driveBesideSugarcane()
    assert(x==gx and z==gz and u.maxSpeed>0)
    -- The old tangent to the harvester really is behind in this situation.
    local rootX=u:getSugarcaneUnloadTarget():getOffset()
    local tx,_,tz=localToWorld(u.combineToUnload.node,rootX,0,u.vehicle.node.z+5)
    local _,_,forward=worldToLocal(u.vehicle.node,tx,0,tz)
    assert(forward<=1)
end)

test('a genuinely rearward course goal still cannot command forward driving',function()
    local u=fixture()
    assert(u:getSugarcaneUnloadTarget():getTarget())
    u.sugarcaneFollowEstablished=true
    u.ppc.getGoalPointPosition=function() return localToWorld(u.vehicle.node,0,0,-5) end
    u:driveBesideSugarcane();assert(u.maxSpeed==0)
end)

test('initial sugarcane approach does not blindly use the copied course goal',function()
    local u=fixture()
    local h=u:getSugarcaneUnloadTarget();local laneX=h:getOffset()
    u.ppc.getGoalPointPosition=function() return 0,0,-10 end
    local gx,gz=u:driveBesideSugarcane()
    assert(math.abs(gx-laneX)<0.001 and gx~=0 and u.maxSpeed>0)
    assert(not u.sugarcaneFollowEstablished)
end)

test('reaching the receiver switches once and retains following through a later gap',function()
    local u,cs,trailer=fixture()
    local h=u:getSugarcaneUnloadTarget();local laneX,pipeZ=h:getOffset()
    u.vehicle.node.x,u.vehicle.node.z=laneX,pipeZ+9
    articulate(u,trailer,0)
    u:driveBesideSugarcane();assert(u.sugarcaneFollowEstablished)
    u.vehicle.node.angle=-80;u.vehicle.node.z=-15;articulate(u,trailer,0);g_time=600
    local gx,gy,gz=localToWorld(u.vehicle.node,0,0,7)
    u.ppc.getGoalPointPosition=function() return gx,gy,gz end
    u.maxSpeed=math.huge
    local x,z=u:driveBesideSugarcane()
    assert(x==gx and z==gz and u.maxSpeed>0 and u.sugarcaneFollowEstablished)
end)

test('approach can use a forward course point when the direct tangent is behind',function()
    local u,cs,trailer=fixture()
    u.vehicle.node.angle=-80;articulate(u,trailer,0)
    local gx,gy,gz=localToWorld(u.vehicle.node,0,0,7)
    u.ppc.getGoalPointPosition=function() return gx,gy,gz end
    local x,z=u:driveBesideSugarcane()
    assert(x==gx and z==gz and u.maxSpeed>0 and not u.sugarcaneFollowEstablished)
end)
test('moving lifecycle still stops for turns',function()
    local u,cs=fixture();cs.turning=true
    u:unloadMovingCombine();assert(u.maxSpeed==0)
end)

test('active sugarcane following keeps its assignment through heading changes',function()
    local u,cs,trailer=fixture()
    local recovered=false
    u.isBehindAndAlignedToCombine=function() return false end
    u.isInFrontAndAlignedToMovingCombine=function() return false end
    u.startWaitingForSomethingToDo=function() recovered=true end
    for step,angle in ipairs({40,-40,50,-50}) do
        u.vehicle.node.angle=angle;articulate(u,trailer,0);g_time=step*600
        u:unloadMovingCombine()
        assert(not recovered)
    end
end)

test('sugarcane following still recovers when the harvester is out of range',function()
    local u,cs,trailer=fixture();u.vehicle.node.z=-80;articulate(u,trailer,0)
    local recovered=false
    u.startWaitingForSomethingToDo=function() recovered=true end
    u:unloadMovingCombine();assert(recovered)
end)

test('ordinary combine retains its alignment-based recovery',function()
    local u,cs=fixture();cs.buffered=false;cs.autoAim=false
    u.driveBesideCombine=function() return 0,0 end
    u.isBehindAndAlignedToCombine=function() return false end
    u.isInFrontAndAlignedToMovingCombine=function() return false end
    u.info=function() end
    local recovered=false
    u.startWaitingForSomethingToDo=function() recovered=true end
    u:unloadMovingCombine();assert(recovered)
end)
test('moving lifecycle transfers to stopped unloading when the harvester waits',function()
    local u,cs=fixture();cs.waiting=true
    u.setNewState=function(self,state) self.state=state end
    u:unloadMovingCombine();assert(u.state==u.states.UNLOADING_STOPPED_COMBINE)
end)
test('unsafe initial target does not launch a pathfinder approach',function()
    local u=fixture();crop=function() return true end
    local released=false
    u.releaseCombine=function(self) released=true;self.combineToUnload=nil end
    assert(not u:call(u.combineToUnload,nil) and released)
end)
test('continuous normal following converges on the reachable trailer point',function()
    local u,cs,trailer,yaw=fixture()
    cs.discharging=true
    for step=0,599 do
        g_time=step*100
        local harvester=u.combineToUnload
        harvester.node.z=(5/3.6)*step*0.1
        yaw.node.z=harvester.node.z-2
        trailer.rootNode.x,_,trailer.rootNode.z=localToWorld(u.vehicle.node,0,0,-9)
        trailer.rootNode.angle=u.vehicle.node.angle
        u.maxSpeed=math.huge
        local gx,gz=u:driveBesideSugarcane()
        assert(gx and gz and u.maxSpeed>0)
        local lx,_,lz=worldToLocal(u.vehicle.node,gx,0,gz)
        local curvature=2*lx/math.max(1,lx*lx+lz*lz)
        local speed=u.maxSpeed/3.6
        local angle=math.rad(u.vehicle.node.angle or 0)+speed*curvature*0.1
        u.vehicle.node.angle=math.deg(angle)
        u.vehicle.node.x=u.vehicle.node.x+math.sin(angle)*speed*0.1
        u.vehicle.node.z=u.vehicle.node.z+math.cos(angle)*speed*0.1
    end
    local h=u:getSugarcaneUnloadTarget();local point=h:getTarget()
    assert(point)
    local ax,ay,az=h:getAimWorldPosition()
    local x,_,z=worldToLocal(u.combineToUnload.node,ax,ay,az)
    assert(math.abs(x-point.x)<0.2 and math.abs(z-point.z)<0.3)
end)

test('range checks fail safely when rotation bounds are absent',function()
    local u,cs,trailer,yaw=fixture()
    yaw.minRotationLimits=nil
    assert(not u:getSugarcaneUnloadTarget():getTarget())
end)

test('initial alignment rejects the wrong side instead of using chopper tolerance',function()
    local u,cs,trailer=fixture()
    assert(u:getSugarcaneUnloadTarget():getTarget())
    u.vehicle.node.x,u.vehicle.node.z=-3,-5
    trailer.rootNode.x,trailer.rootNode.z=-3,-14
    g_time=300
    assert(not AIDriveStrategyUnloadCombine.isBehindAndAlignedToCombine(u))
    u.vehicle.node.x,u.vehicle.node.z=3.75,-8
    trailer.rootNode.x,trailer.rootNode.z=3.75,-17
    g_time=600
    assert(AIDriveStrategyUnloadCombine.isBehindAndAlignedToCombine(u))
end)

print('Sugarcane unloader regression tests: '..count..' passed')
