--- Transport-only path planning; no fieldwork startup/lowering/turn-on events.
--- Vehicle and mounted-tool footprint is checked now. Towed implement swept
--- paths/offtracking need the later articulated junction-planning milestone.
CpStreetPathfinderConstraints=CpObject(PathfinderConstraints)
function CpStreetPathfinderConstraints:isValidNode(node,ignoreTrailer,offFieldValid)
    if node.streetGoal or self.streetTopologyOnly then return true end -- actual arrival pose is checked on the final path
    if not self.streetSurface then return PathfinderConstraints.isValidNode(self,node,true,offFieldValid) end
    local surface=self.streetSurface:resolve(node.x,-node.y)
    node.streetHeight=surface.height
    if not PathfinderUtil.helperNode then PathfinderUtil.helperNode=CpUtil.createNode('pathfinderHelper',0,0,0) end
    local helper=PathfinderUtil.helperNode
    -- Same footprint and clearance as the common checker, on the road surface
    -- rather than the terrain underneath it. Trailer sweeps remain a later step.
    setTranslation(helper,node.x,surface.height+0.5,-node.y)
    local xRot=MathUtil.getYRotationFromDirection(surface.nz,surface.ny)
    local zRot=-MathUtil.getYRotationFromDirection(surface.nx,surface.ny)
    setRotation(helper,xRot,0,zRot)
    local rx,ry,rz=localRotationToWorld(helper,0,CpMathUtil.angleToGame(node.t),0)
    setRotation(helper,rx,ry,rz)
    node.collidingShapes=self.collisionDetector:findCollidingShapes(helper,self.vehicleData:getVehicle(),self.vehicleData:getVehicleOverlapBoxParams())
    if node.collidingShapes>0 then self.collisionNodeCount=self.collisionNodeCount+1 end
    return node.collidingShapes==0
end
AIDriveStrategyStreet=CpObject(AIDriveStrategyCourse)
-- Conservative initial road tuning; the geometric trailer offset stays independent.
AIDriveStrategyStreet.SPEED_PROFILE={previewTime=0.8,maxLookahead=12,curvatureSampleDistance=3,lateralAcceleration=1.5,deceleration=1.5}
function AIDriveStrategyStreet:init(task,job)
    AIDriveStrategyCourse.init(self,task,job)
    self.state=self.states.INITIAL
end
function AIDriveStrategyStreet:isGeneratedCourseNeeded() return false end
function AIDriveStrategyStreet:snapshotPlanningCollisionSetting()
    -- Snapshot once per transport leg. Editing vehicle settings while a search
    -- is running must not mix strict and warning-only validation in one result.
    local setting=self.settings and self.settings.streetAvoidPlanningCollisions
    self.ignorePlanningCollisions=not (setting and setting:getValue()==true)
end
function AIDriveStrategyStreet:startWithoutCourse()
    self:snapshotPlanningCollisionSetting()
    self.streetSwerveSurface=nil
    self.state=self.states.INITIAL
    self.ppc:setSpeedProfile(self.SPEED_PROFILE)
    -- Keep the PPC initialized while stopped and searching; this placeholder
    -- is never driven or displayed as the found route.
    self:startCourse(Course.createStraightForwardCourse(self.vehicle,10),1)
    self.vehicle:prepareForAIDriving()
    self.preparing=true;self.preparingAt=g_time;self.planning=true;self.searchAt=g_time
    local request=self.routeRequest
    if request.transport then
        self.transportConfig=request.transport;self.transportPhase=request.transport.phase
        self.transportService=CpStreetTransport(self.vehicle,request.transport.cargo,request.transport.method,request.transport.plan)
        self.transportZone=CpStreetTransport.getApproachDistance(self.vehicle)
        CpStreetDiagnostics.log(self.vehicle,'transport trigger monitoring starts %.1fm before the destination',self.transportZone)
        CpStreetDiagnostics.log(self.vehicle,'transport leg: %s to #%d, cargo %d, loading method %d',self.transportPhase,request.goalId,request.transport.cargo,request.transport.method)
        for i,unit in ipairs(request.transport.plan or {}) do
            CpStreetDiagnostics.log(self.vehicle,'transport compartment %d: slot %d, cargo %d, minimum %.0f%%, maximum %.0f%%',
                i,unit.slot or 0,unit.fillType,unit.min*100,unit.max*100)
            self.transportService:logUnit('assigned',unit)
        end
    end
    CpStreetDiagnostics.begin(self.vehicle,request)
    if self.ignorePlanningCollisions then
        self.vehicle.cpStreetRoutePreview.planningCollisionTest=true
        CpStreetDiagnostics.log(self.vehicle,'planning collision avoidance OFF: overlaps are warnings; no collision route retries; live proximity and swerve remain active')
    else
        CpStreetDiagnostics.log(self.vehicle,'planning collision avoidance ON: checking overlaps and alternative local curves before driving; live proximity and swerve remain active')
    end
    self.streetEnvelope=CpStreetConsistEnvelope.create(self.vehicle,request.radius)
    self.vehicle.cpStreetRoutePreview.consist=self.streetEnvelope
    CpStreetDiagnostics.log(self.vehicle,'consist estimate: %s, %d links, %d ignored; steering radius %.1fm, curve radius %.1fm, estimated cut-in %.1fm',
        self.streetEnvelope.source,self.streetEnvelope.links,self.streetEnvelope.ignored,request.radius,
        self.streetEnvelope.planningRadius,self.streetEnvelope.cutIn)
    if request.atTarget then
        self.planning=false;self.arrived=true;self.destination={x=request.x,z=request.z};return
    end
    local network=g_cpStreetNetwork
    if network.segmentModelRevision~=network.revision then
        network.segmentModel=CpStreetSegmentModel.fromNetwork(network);network.segmentModelRevision=network.revision
    end
    local model=network.segmentModel
    if not model then self:failStreetRoute('invalid segment model');return end
    local context=PathfinderContext(self.vehicle):offFieldPenalty(0):ignoreFruit(not self.settings.avoidFruit:getValue())
    local constraints=CpStreetPathfinderConstraints(context)
    local _,startHeight=getWorldTranslation(self.vehicle:getAIDirectionNode())
    constraints.streetSurface=CpStreetSurface(network,startHeight)
    -- Endpoint poses may be skipped by an earlier exit/later entry. Validate
    -- the actual local curves and final course, not hypothetical topology nodes.
    constraints.streetTopologyOnly=true
    constraints.collisionDetector.ignoreStreetTraffic=true
    self.streetSearch={constraints=constraints}
    local cached=network.streetVirtualCache
    if cached and cached.revision==network.revision and cached.range==request.junctionRange then
        self.streetSearch.prepared=cached
        CpStreetDiagnostics.log(self.vehicle,'virtual junction cache HIT: revision %d, %d connections',network.revision,cached.stats.connections)
    else
        self.streetPreparation=CpStreetVirtualJunctions(model,constraints.streetSurface,request.junctionRange)
        CpStreetDiagnostics.log(self.vehicle,'virtual junction cache MISS: checking %d segments',#model:getSegmentIds())
    end
end
--- Retry only the local geometry on the previously selected street sequence.
--- The cached topology, obstacles, offset strength and vehicle radius stay intact.
function AIDriveStrategyStreet:retryStreetRoute(reason,path,index)
    if self.ignorePlanningCollisions then return false end
    local search=self.streetSearch
    if not search then return false end
    if not search.fallback then
        if not path or not index then return false end
        search.fallback=CpStreetLocalFallback(path,index,search.junctions,
            self.streetEnvelope and self.streetEnvelope.lossSquared>0)
    end
    local preview=self.vehicle.cpStreetRoutePreview
    if path and preview then
        search.retryPreview={points=preview.points,blocked=preview.blocked,reference=preview.reference}
    end
    local variant,attempt,total=search.fallback:next()
    if not variant then
        local best=search.fallback.best
        if best then
            CpStreetDiagnostics.log(self.vehicle,'local fallback selected: %s (%d/%d), deviation score %.3f',best.name,best.attempt,total,best.score)
            self.streetReference=best.reference
            if preview then preview.blocked=nil;preview.failed=false;preview.reference=nil end
            if best.reference then CpStreetDiagnostics.setReference(self.vehicle,best.reference) end
            self:acceptStreetPath(best.path)
            return true
        end
        if preview and search.retryPreview then
            preview.points=search.retryPreview.points;preview.blocked=search.retryPreview.blocked;preview.reference=search.retryPreview.reference
        end
        CpStreetDiagnostics.log(self.vehicle,'local fallback exhausted: %d variants, last rejection: %s',total,reason)
        return false
    end
    self.streetFallbackAttempts=attempt
    CpStreetDiagnostics.log(self.vehicle,'local fallback %d/%d: %s; rejection: %s',attempt,total,variant.name,reason)
    search.junctionPlanner=CpStreetJunctionPlanner(search.pathfinder.streetEdges,self.routeRequest.radius,
        search.constraints,self.vehicle,self.streetEnvelope,variant)
    search.junctionsDone=false;search.referenceShown=nil
    self.heightIndex=nil;self.validationIndex=nil;self.streetReference=nil
    if preview then preview.points=nil;preview.reference=nil;preview.blocked=nil;preview.failed=false;preview.current=1 end
    return true
end
function AIDriveStrategyStreet:failStreetRoute(reason)
    self.planning=false;self.failedReason=reason
    local preview=self.vehicle.cpStreetRoutePreview
    local saved=self.streetSearch and self.streetSearch.retryPreview
    if preview and not preview.blocked and saved then
        preview.points=saved.points;preview.blocked=saved.blocked;preview.reference=saved.reference
    end
    if preview then preview.failed=true;if not preview.blocked then preview.points=nil end end
    CpStreetDiagnostics.log(self.vehicle,'NO ROUTE: %s',reason)
    local surface=self.streetSearch and self.streetSearch.constraints.streetSurface
    if surface then CpStreetDiagnostics.log(self.vehicle,'road heights: %d queries, %d map-spline hints, %d missing surface hits, %d uncertain hints',
        surface.queries,surface.legacyHints,surface.misses,surface.ambiguous) end
end
function AIDriveStrategyStreet:acceptStreetPath(path)
    local points={}
    for _,p in ipairs(path) do points[#points+1]={x=p.x,y=p.streetHeight,z=-p.y} end
    local a,b=points[1],points[math.min(3,#points)]
    local dx,dz=b.x-a.x,b.z-a.z;local length=math.sqrt(dx*dx+dz*dz)
    if length>0.01 and (dx*self.routeRequest.dx+dz*self.routeRequest.dz)/length<0.7 then
        self:failStreetRoute('vehicle is not aligned with the route entry');return
    end
    self.routePoints=points;self.destination=points[#points];self.planning=false;self.arrived=false
    local course=Course(self.vehicle,points,true)
    -- Waypoint constructors intentionally default to terrain for fieldwork.
    -- Override only this temporary street course, using the validated elevations.
    for i,p in ipairs(points) do course.waypoints[i].y=p.y end
    self:startCourse(course,1)
    self.preparingAt=g_time
    self:setStreetSensorHeights(true)
    CpStreetDiagnostics.setCourse(self.vehicle,self.course)
    local surface=self.streetSearch.constraints.streetSurface
    self.streetSwerveSurface=surface
    CpStreetDiagnostics.log(self.vehicle,'road heights: %d surface queries, %d map-spline hints, %d missing surface hits, %d uncertain height hints',
        surface.queries,surface.legacyHints,surface.misses,surface.ambiguous)
    local pf=self.streetSearch.pathfinder;local stats=pf.stats;self.routeStats=stats
    CpStreetDiagnostics.log(self.vehicle,'route FOUND: %d points, %.1fm, %d segments, %d automatic junctions; %d search iterations',
        #points,self.course:getLength(),stats.usedSegments,stats.usedJunctions,pf.iterations or 0)
    self.streetSearch=nil -- release map-wide search copies once the course is accepted
end
function AIDriveStrategyStreet:updateStreetPlanning()
    local budget=self.streetSearch and self.streetSearch.fallback and 90000 or 30000
    if g_time-self.searchAt>budget then
        local fallback=self.streetSearch and self.streetSearch.fallback
        if fallback and fallback.best then
            fallback.index=#fallback.variants
            self:retryStreetRoute('time budget reached; selecting a fully checked variant')
        else self:failStreetRoute('search/local validation timed out') end
        return
    end
    local search=self.streetSearch
    if not search then return end
    if not search.pathfinder then
        local cached=search.prepared
        if not cached then
            local done,model,pairs,sources,stats=self.streetPreparation:update()
            if not done then return end
            cached={revision=g_cpStreetNetwork.revision,range=self.routeRequest.junctionRange,
                model=model,pairs=pairs,sources=sources,stats=stats}
            g_cpStreetNetwork.streetVirtualCache=cached
            self.streetPreparation=nil
        end
        local model,pairs,sources,stats=cached.model,cached.pairs,cached.sources,cached.stats
        search.prepared=nil
        local request=self.routeRequest
        local heading=CpMathUtil.angleFromGame(MathUtil.getYRotationFromDirection(request.dx,request.dz))
        local pathfinder,start,goal,radius=CpStreetGraphAdapter.create(model,request.startId,request.goalId,request.radius,
            {junctionRange=request.junctionRange,startHeading=heading,startX=request.x,startY=request.y,startZ=request.z,deferGeometryValidation=true,flexibleTransitions=true,
            virtualPairs=pairs,segmentSources=sources})
        if not pathfinder then self:failStreetRoute('no usable segment entry/exit');return end
        if pathfinder.options.directEntry then
            local entry=pathfinder.options.directEntry
            CpStreetDiagnostics.log(self.vehicle,'direct segment entry: section %d, lateral distance %.2fm, projection %.1f/%.1f; using road suffix without heading seed',
                entry.segment,entry.distance,entry.x,-entry.y)
        elseif pathfinder.options.approachEntry then
            local entry=pathfinder.options.approachEntry
            CpStreetDiagnostics.log(self.vehicle,'approach to street section %d: %.2fm from vehicle, up to 90 degrees; calculating entry curve from actual vehicle position',entry.segment,entry.distance)
        end
        search.pathfinder=pathfinder
        CpStreetDiagnostics.log(self.vehicle,'virtual junctions: %d connections, %d cuts, %d height rejections; graph ready: %d sections, radius %.1fm',
            stats.connections,stats.cuts,stats.heightRejected,#model:getSegmentIds(),radius)
        search.result=pathfinder:start(start,goal,radius,false,search.constraints,0)
    end
    if not search.result.done then search.result=search.pathfinder:resume() end
    if not search.result.done then return end
    if not search.result.path then
        local pf=search.pathfinder;local s=pf.stats
        self:failStreetRoute(string.format('%s; candidates=%d, allowed junction candidates=%d, wrong-direction candidates=%d, iterations=%d',
            pf.validationFailure or (search.result.goalNodeInvalid and 'no valid entry/goal pose' or 'disconnected roads or unsuitable junction directions'),
            s.candidates,s.allowedJunctionCandidates,s.rejectedDirection,pf.iterations or 0))
        return
    end
    search.constraints.streetTopologyOnly=false
    if search.pathfinder.options.flexibleTransitions and not search.junctionsDone then
        search.junctionPlanner=search.junctionPlanner or CpStreetJunctionPlanner(search.pathfinder.streetEdges,
            self.routeRequest.radius,search.constraints,self.vehicle,self.streetEnvelope,
            {ignoreCollisionRejections=self.ignorePlanningCollisions})
        local done,path,reason=search.junctionPlanner:update()
        if not done then return end
        if not path then
            local planner=search.junctionPlanner
            if planner.blockedPath then CpStreetDiagnostics.setBlockedPath(self.vehicle,planner.blockedPath,planner.blockedIndex,search.constraints,true) end
            if self:retryStreetRoute(reason) then return end
            self:failStreetRoute(reason);return
        end
        search.junctions=search.junctionPlanner.junctions
        self.streetReference=search.junctionPlanner.referencePath
        search.result.path=path;search.junctionsDone=true;search.junctionPlanner=nil
    end
    local path=search.result.path
    -- Resolve the whole preview incrementally before collision validation, so
    -- a rejected route is not drawn back on the terrain beyond its first hit.
    self.heightIndex=self.heightIndex or 1
    local total=#path+(self.streetReference and #self.streetReference or 0)
    if self.heightIndex<=total then
        local last=math.min(total,self.heightIndex+39)
        for i=self.heightIndex,last do
            local p=i<=#path and path[i] or self.streetReference[i-#path]
            p.streetHeight=search.constraints.streetSurface:resolve(p.x,-p.y).height
        end
        self.heightIndex=last+1
        if g_time>=(self.nextHeightLogAt or 0) then
            CpStreetDiagnostics.log(self.vehicle,'resolving road heights: %d/%d points',last,total)
            self.nextHeightLogAt=g_time+1000
        end
        return
    end
    if self.streetReference and not search.referenceShown then
        CpStreetDiagnostics.setReference(self.vehicle,self.streetReference);search.referenceShown=true
    end
    self.validationIndex=self.validationIndex or 1
    local last=math.min(#path,self.validationIndex+39)
    for i=self.validationIndex,last do
        if not CpStreetGraphPathfinder.validatePoint(path[i],search.constraints) then
            if self.ignorePlanningCollisions and (path[i].streetCollidingShapes or 0)>0 then
                CpStreetDiagnostics.recordPlanningCollision(self.vehicle,path,i,search.constraints)
            else
                CpStreetDiagnostics.setBlockedPath(self.vehicle,path,i,search.constraints)
                local reason=string.format('rounded route blocked at %.1f / %.1f (point %d/%d)',path[i].x,-path[i].y,i,#path)
                if self:retryStreetRoute(reason,path,i) then return end
                self:failStreetRoute(reason);return
            end
        end
    end
    self.validationIndex=last+1
    if self.validationIndex>#path then
        local preview=self.vehicle.cpStreetRoutePreview
        if self.ignorePlanningCollisions and preview and preview.planningCollisionCount then
            CpStreetDiagnostics.log(self.vehicle,'SWERVE TEST: accepted route with %d overlapping checked poses, %d stored collision markers; no collision route retries',
                preview.planningCollisionCount,#preview.planningCollisions)
        end
        if search.fallback then
            local score=search.fallback:consider(path,self.streetReference,search.junctions)
            CpStreetDiagnostics.log(self.vehicle,'local fallback %d valid, deviation score %.3f',search.fallback.index,score)
            self:retryStreetRoute('valid local curve; comparing remaining variants')
        else self:acceptStreetPath(path) end
    elseif g_time>=(self.nextValidationLogAt or 0) then
        CpStreetDiagnostics.log(self.vehicle,'checking route geometry: %d/%d points',last,#path)
        self.nextValidationLogAt=g_time+1000
    end
end
function AIDriveStrategyStreet:update(dt)
    AIDriveStrategyCourse.update(self,dt)
    if self.planning and not self.failedReason then self:updateStreetPlanning() end
end
function AIDriveStrategyStreet:setTransportStatus(status)
    if self.transportStatus==status then return end
    if self.transportInfo then self:clearInfoText(self.transportInfo);self.transportInfo=nil end
    self.transportStatus=status
    local names={waitingLoad='STREET_WAIT_LOAD',waitingUnload='STREET_WAIT_UNLOAD',
        loading='STREET_LOADING',unloading='STREET_UNLOADING',closing='STREET_CLOSING'}
    if names[status] then self.transportInfo=InfoTextManager[names[status]];self:setInfoText(self.transportInfo) end
    if status then CpStreetDiagnostics.log(self.vehicle,'transport status: %s',status) end
end
function AIDriveStrategyStreet:nextTransportLeg()
    local config=self.transportConfig
    if self.transportPhase=='unload' then
        self.job.streetCompleted=(self.job.streetCompleted or 0)+1
        CpStreetDiagnostics.log(self.vehicle,'transport completed trips: %d / %s',self.job.streetCompleted,
            config.trips==0 and 'unlimited' or tostring(config.trips))
        if config.mode==4 or (config.trips>0 and self.job.streetCompleted>=config.trips) then
            self:setTransportStatus(nil);self:setCurrentTaskFinished();return
        end
    end
    local goal=self.transportPhase=='load' and config.unload or config.load
    self.transportService:delete();self.transportService=nil;self:setTransportStatus(nil)
    local request,error,details=self.job:getStreetRouteRequest(goal)
    if not request then CpStreetDiagnostics.failure(self.vehicle,error,details);self:failStreetRoute('transport next leg: '..tostring(error));return end
    self.routeRequest=request
    self.streetSearch=nil;self.streetPreparation=nil;self.streetReference=nil
    self.heightIndex=nil;self.validationIndex=nil;self.streetFallbackAttempts=nil
    self.nextHeightLogAt=nil;self.nextValidationLogAt=nil;self.arrived=false;self.arrivalLogged=nil
    self:setStreetSensorHeights(false)
    self:startWithoutCourse()
end
function AIDriveStrategyStreet:getDriveData(dt)
    local gx,_,gz=self.ppc:getGoalPointPosition()
    local roadSpeed=self.settings.streetSpeed:getValue()
    self:setMaxSpeed(roadSpeed)
    if self.failedReason then
        self:setMaxSpeed(0)
        if not self.stopRequested then
            self.stopRequested=true;self.vehicle:stopCurrentAIJob(AIMessageCpErrorNoPathFound.new())
        end
        return gx,gz,true,0,100
    end
    if self.planning then self:setMaxSpeed(0);return gx,gz,true,0,100 end
    if self.preparing then
        self:setMaxSpeed(0)
        if self.vehicle:getIsAIReadyToDrive() then
            self.preparing=false;CpStreetDiagnostics.log(self.vehicle,'transport preparation complete; following accepted route')
        elseif g_time-self.preparingAt>30000 then self:failStreetRoute('vehicle transport preparation timed out') end
        return gx,gz,true,0,100
    end
    local x,_,z=getWorldTranslation(self.vehicle:getAIDirectionNode())
    local distance=math.sqrt((x-self.destination.x)^2+(z-self.destination.z)^2)
    self:setMaxSpeed(math.max(2,math.min(roadSpeed,distance*2)))
    local requestedSpeed=self:getMaxSpeed()
    local curveSpeed,curveRadius,curveDistance,curveIx=self.ppc:getSpeedLimit(requestedSpeed)
    self:setMaxSpeed(curveSpeed)
    if self.course:isCloseToLastWaypoint(15) then
        self:setMaxSpeed(5);if distance<1.5 then self.arrived=true end
    end
    local transportDone=false
    if self.transportService and (self.arrived or self.course:isCloseToLastWaypoint(self.transportZone)) then
        local hold,status
        transportDone,hold,status=self.transportService:update(self.transportPhase,self.arrived)
        if self.transportService.error then
            CpStreetDiagnostics.log(self.vehicle,'transport stopped: %s',self.transportService.error)
            self:setMaxSpeed(0);self.vehicle:stopCurrentAIJob(AIMessageErrorUnknown.new())
            return gx,gz,true,0,100
        end
        self:setTransportStatus(hold and status or nil)
        self:setMaxSpeed(5)
        if hold then self:setMaxSpeed(0) end
    end
    if self.arrived then
        self:setMaxSpeed(0)
        if (self.vehicle.lastSpeedReal or 0)*3600<0.5 then
            if not self.arrivalLogged then CpStreetDiagnostics.log(self.vehicle,'destination reached; vehicle stopped');self.arrivalLogged=true end
            if self.transportService then
                if transportDone then self:nextTransportLeg() end
            else self:setCurrentTaskFinished() end
        end
    end
    gx,gz=self:getSwerveDriveData(gx,gz,true)
    local beforeSensors=self:getMaxSpeed()
    self:checkProximitySensors(true)
    if CpStreetDiagnostics.enabled(self.vehicle) and g_time>=(self.nextSpeedLogAt or 0) then
        self.nextSpeedLogAt=g_time+2000
        CpStreetDiagnostics.log(self.vehicle,
            'speed: actual %.1f, road %.1f, approach %.1f, curve %.1f, service/goal %.1f, final %.1f km/h; radius %.1fm, raw radius %.1fm, ahead %.1fm, WP %d, lookahead %.1fm',
            math.abs(self.vehicle.lastSpeedReal or 0)*3600,roadSpeed,requestedSpeed,curveSpeed,beforeSensors,self:getMaxSpeed(),
            curveRadius or -1,curveIx and self.course:getCalculatedRadiusAtIx(curveIx) or -1,
            curveDistance or -1,curveIx or -1,self.ppc:getLookaheadDistance())
    end
    return gx,gz,true,self:getMaxSpeed(),100
end
function AIDriveStrategyStreet:isStreetSwerveAllowed()
    return self.course~=nil and self.destination~=nil and not self.planning and not self.preparing and
        not self.failedReason and not self.arrived and
        not self.course:isCloseToLastWaypoint(self.transportService and self.transportZone or 25)
end
function AIDriveStrategyStreet:onWaypointPassed(ix,course)
    if not self.planning and ix>=course:getNumberOfWaypoints() then self.arrived=true end
end
--- Interpolate only the local, validated course window, not a road above/below
--- us or the terrain. No per-frame surface rays or unbounded position cache.
function AIDriveStrategyStreet:getStreetSensorHeight(x,z)
    if not self.course or not self.course.waypoints then return nil end
    local points=self.course.waypoints
    local current=self.ppc:getRelevantWaypointIx() or 1
    local best,height,bestStation=math.huge,nil,math.huge
    for i=math.max(1,current-25),math.min(#points-1,current+40) do
        local a,b=points[i],points[i+1]
        local dx,dz=b.x-a.x,b.z-a.z;local length=dx*dx+dz*dz
        local t=length>0 and math.max(0,math.min(1,((x-a.x)*dx+(z-a.z)*dz)/length)) or 0
        local distance=(x-a.x-t*dx)^2+(z-a.z-t*dz)^2
        local station=math.abs(i-current)
        if a.y~=nil and b.y~=nil and (distance<best-0.001 or (math.abs(distance-best)<=0.001 and station<bestStation)) then
            best=distance;bestStation=station;height=a.y+(b.y-a.y)*t
        end
    end
    return height
end
function AIDriveStrategyStreet:setStreetSensorHeights(enabled)
    local controller=self.proximityController
    if not controller then return end
    local provider=enabled and function(x,z) return self:getStreetSensorHeight(x,z) end or nil
    for _,key in ipairs({'forwardLookingProximitySensorPack','backwardLookingProximitySensorPack'}) do
        local pack=controller[key]
        if pack and key=='forwardLookingProximitySensorPack' then
            pack.swerveOriginalRange=pack.swerveOriginalRange or pack.range
            pack.speedControlRange=enabled and pack.swerveOriginalRange or nil
            pack.range=enabled and 30 or pack.swerveOriginalRange
        end
        for _,sensor in ipairs(pack and pack.sensors or {}) do
            sensor.streetHeightProvider=provider
            if key=='forwardLookingProximitySensorPack' then
                sensor.swerveOriginalRange=sensor.swerveOriginalRange or sensor.range
                sensor.range=enabled and 30 or sensor.swerveOriginalRange
            end
        end
    end
end
function AIDriveStrategyStreet:delete()
    if self.transportService then self.transportService:delete();self.transportService=nil end
    if self.transportInfo then self:clearInfoText(self.transportInfo);self.transportInfo=nil end
    self:setStreetSensorHeights(false)
    if self.streetSearch and self.streetSearch.pathfinder and self.streetSearch.pathfinder.initialized then self.streetSearch.pathfinder:finishRun(true,nil) end
    if self.streetSearch and self.streetSearch.pathfinder then self.streetSearch.pathfinder.coroutine=nil end
    self.streetSearch=nil;self.streetPreparation=nil
    AIDriveStrategyCourse.delete(self)
end
