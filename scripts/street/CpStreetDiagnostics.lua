CpStreetDiagnostics={}
function CpStreetDiagnostics.enabled(vehicle)
    return vehicle~=nil and CpDebug and CpDebug:isChannelActive(CpDebug.DBG_PATHFINDER,vehicle)
end
function CpStreetDiagnostics.log(vehicle,format,...)
    if CpStreetDiagnostics.enabled(vehicle) then CpUtil.debugVehicle(CpDebug.DBG_PATHFINDER,vehicle,'Street: '..format,...) end
end
function CpStreetDiagnostics.failure(vehicle,key,request)
    if not CpStreetDiagnostics.enabled(vehicle) then return end
    local signature=tostring(key)..':'..tostring(request and request.goalId)..':'..tostring(request and request.startId)
    if vehicle.cpStreetLastFailure==signature and g_time<(vehicle.cpStreetLastFailureAt or 0)+2000 then return end
    vehicle.cpStreetLastFailure=signature;vehicle.cpStreetLastFailureAt=g_time
    CpStreetDiagnostics.log(vehicle,'route rejected: %s; target=%s, entry=%s, entry distance=%.1fm, radius=%.1fm',
        g_i18n:getText(key),tostring(request and request.goalId or '-'),tostring(request and request.startId or '-'),
        request and type(request.distance)=='number' and request.distance or -1,request and type(request.radius)=='number' and request.radius or -1)
end
function CpStreetDiagnostics.begin(vehicle,request)
    local network=g_cpStreetNetwork
    local a,b=network.nodes[request.startId],network.nodes[request.goalId]
    a={x=a.x,y=a.y,z=a.z};b={x=b.x,y=b.y,z=b.z,name=b.name}
    vehicle.cpStreetRoutePreview={revision=network.revision,start=a,goal=b,current=1,failed=false}
    CpStreetDiagnostics.log(vehicle,'search started: target "%s" (#%d), entry #%d at %.1fm, radius %.1fm, junction gap up to %.1fm; network %d points',
        b.name or '',request.goalId,request.startId,request.distance,request.radius,request.junctionRange,network.nodeCount)
    CpStreetDiagnostics.log(vehicle,'positions: vehicle %.1f/%.1f, entry %.1f/%.1f, target %.1f/%.1f; heading %.2f/%.2f',
        request.x or a.x,request.z or a.z,a.x,a.z,b.x,b.z,request.dx,request.dz)
end
function CpStreetDiagnostics.setCourse(vehicle,course)
    local preview=vehicle.cpStreetRoutePreview
    if not preview then return end
    preview.points={};preview.current=1;preview.failed=false
    for i=1,course:getNumberOfWaypoints() do
        local x,y,z=course:getWaypointPosition(i);preview.points[i]={x=x,y=y+0.25,z=z}
    end
    if preview.points[1] then
        preview.start.y=preview.points[1].y-0.25;preview.goal.y=preview.points[#preview.points].y-0.25
    end
end
--- Keep only detached coordinates: search constraints and their engine nodes are
--- released when the job stops, but this preview must remain inspectable.
function CpStreetDiagnostics.setBlockedPath(vehicle,path,index,constraints,isPartial)
    local preview=vehicle.cpStreetRoutePreview
    if not preview then return end
    preview.points={};preview.current=1;preview.failed=true
    for _,p in ipairs(path) do
        local z=-p.y
        preview.points[#preview.points+1]={x=p.x,z=z,
            y=(p.streetHeight or getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,p.x,0,z))+0.25}
    end
    if not isPartial then preview.start.y=path[1].streetHeight;preview.goal.y=path[#path].streetHeight end
    local p=path[index]
    local params=constraints.vehicleData:getVehicleOverlapBoxParams()
    local detector=constraints.collisionDetector
    local box=detector and detector.currentOverlapBoxPosition
    preview.blocked={boxX=box and box.pos[1],boxY=box and box.pos[2],boxZ=box and box.pos[3],x=p.x,z=-p.y,t=p.streetHeading or p:getExitHeading() or p:getEntryHeading() or 0,index=index,height=p.streetHeight,
        width=params.width,length=params.length,xOffset=params.xOffset,zOffset=params.zOffset}
end
function CpStreetDiagnostics.setReference(vehicle,path)
    local preview=vehicle.cpStreetRoutePreview
    if not preview then return end
    preview.reference={}
    for _,p in ipairs(path) do
        preview.reference[#preview.reference+1]={x=p.x,y=p.streetHeight+0.3,z=-p.y}
    end
end
-- Bounded, detached warning markers. Unlike setBlockedPath this never marks
-- a usable route failed or copies the complete route for every overlap.
function CpStreetDiagnostics.recordPlanningCollision(vehicle,path,index,constraints)
    local preview=vehicle.cpStreetRoutePreview
    if not preview then return end
    preview.planningCollisionTest=true
    preview.planningCollisionCount=(preview.planningCollisionCount or 0)+1
    preview.planningCollisions=preview.planningCollisions or {}
    local p=path[index];local markers=preview.planningCollisions
    if #markers>=32 then return end
    for _,previous in ipairs(markers) do if (p.x-previous.x)^2+(-p.y-previous.z)^2<25 then return end end
    local params=constraints.vehicleData:getVehicleOverlapBoxParams()
    local box=constraints.collisionDetector and constraints.collisionDetector.currentOverlapBoxPosition
    local marker={x=p.x,z=-p.y,height=p.streetHeight,index=index,
        t=p.streetHeading or p:getExitHeading() or p:getEntryHeading() or 0,
        width=params.width,length=params.length,xOffset=params.xOffset,zOffset=params.zOffset,
        boxX=box and box.pos[1],boxY=box and box.pos[2],boxZ=box and box.pos[3]}
    markers[#markers+1]=marker;preview.blocked=preview.blocked or marker
    CpStreetDiagnostics.log(vehicle,'SWERVE TEST: planning collision warning at %.1f / %.1f, point %d; continuing first route',p.x,-p.y,index)
end
function CpStreetDiagnostics.draw(vehicle,strategy)
    local preview=vehicle.cpStreetRoutePreview
    if not preview or not g_cpStreetNetwork or preview.revision~=g_cpStreetNetwork.revision then return end
    -- Failed candidates are diagnostic only. Normal accepted-course display is unchanged.
    if preview.failed and not (CpStreetDiagnostics.enabled(vehicle) and g_devHelper and g_devHelper.isEnabled) then return end
    local x,vehicleY,z=getWorldTranslation(vehicle.rootNode)
    local points=preview.points
    local current=preview.current or 1
    if not preview.failed and strategy and strategy.ppc and not strategy.planning then current=strategy.ppc:getRelevantWaypointIx() or current end
    preview.current=current
    if points then
        for i=1,#points-1 do
            local p,q=points[i],points[i+1]
            if (p.x-x)^2+(p.z-z)^2<400*400 or (q.x-x)^2+(q.z-z)^2<400*400 then
                local r,g,b=0,0.85,1
                if i<current then r,g,b=0.4,0.4,0.4 end
                if i==current then r,g,b=1,0.65,0 end
                if preview.failed then r,g,b=1,0.65,0 end
                DebugUtil.drawDebugLine(p.x,p.y,p.z,q.x,q.y,q.z,r,g,b)
                if i%10==1 then
                    local dx,dz=q.x-p.x,q.z-p.z;local length=math.sqrt(dx*dx+dz*dz)
                    if length>0.01 then
                        dx,dz=dx/length,dz/length
                        DebugUtil.drawDebugLine(q.x,q.y,q.z,q.x-dx+dz*0.5,q.y,q.z-dz-dx*0.5,r,g,b)
                        DebugUtil.drawDebugLine(q.x,q.y,q.z,q.x-dx-dz*0.5,q.y,q.z-dz+dx*0.5,r,g,b)
                    end
                end
            end
        end
    end
    -- Magenta is only a steady-circle inner-track estimate, not the actual
    -- simulated trailer position or a collision-free trailer corridor.
    local consist=preview.consist
    if points and consist and consist.cutIn>0.05 and CpStreetDiagnostics.enabled(vehicle) and g_devHelper and g_devHelper.isEnabled then
        for i=2,#points-1 do
            local a,p,q=points[i-1],points[i],points[i+1]
            local dx,dz=q.x-p.x,q.z-p.z;local length=math.sqrt(dx*dx+dz*dz)
            local cross=(p.x-a.x)*dz-(p.z-a.z)*dx
            if length>0.01 and math.abs(cross)>0.0001 and (p.x-x)^2+(p.z-z)^2<400*400 then
                local side=cross>0 and 1 or -1
                local previous=math.sqrt((p.x-a.x)^2+(p.z-a.z)^2)
                local chord=math.sqrt((q.x-a.x)^2+(q.z-a.z)^2)
                local radius=previous*length*chord/(2*math.abs(cross))
                local cutIn=radius-math.sqrt(math.max(0.01,radius*radius-(consist.lossSquared or 0)))
                local ox,oz=-dz/length*side*cutIn,dx/length*side*cutIn
                DebugUtil.drawDebugLine(p.x+ox,p.y+0.15,p.z+oz,q.x+ox,q.y+0.15,q.z+oz,1,0,1)
            end
        end
    end
    if preview.reference and CpStreetDiagnostics.enabled(vehicle) and g_devHelper and g_devHelper.isEnabled then
        for i=1,#preview.reference-1 do
            local p,q=preview.reference[i],preview.reference[i+1]
            if (p.x-x)^2+(p.z-z)^2<400*400 then
                DebugUtil.drawDebugLine(p.x,p.y,p.z,q.x,q.y,q.z,0.2,0.4,1)
            end
        end
    end
    local function marker(p,r,g,b)
        if not p or (p.x-x)^2+(p.z-z)^2>400*400 then return end
        local y=(p.y or p.height or getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,p.x,0,p.z))+0.3
        DebugUtil.drawDebugLine(p.x-1,y,p.z,p.x+1,y,p.z,r,g,b)
        DebugUtil.drawDebugLine(p.x,y,p.z-1,p.x,y,p.z+1,r,g,b)
        DebugUtil.drawDebugLine(p.x,y,p.z,p.x,y+2,p.z,r,g,b)
    end
    marker(preview.start,0,1,0);marker(preview.goal,1,0.2,0.2)
    local showWarnings=CpStreetDiagnostics.enabled(vehicle) and g_devHelper and g_devHelper.isEnabled
    if showWarnings then
        for _,warning in ipairs(preview.planningCollisions or {}) do marker(warning,1,0,0) end
    end
    local blocked=preview.blocked
    if blocked and (not preview.planningCollisionTest or showWarnings) and (blocked.x-x)^2+(blocked.z-z)^2<400*400 then
        marker(blocked,1,0,0)
        local by=math.max((blocked.boxY or vehicleY)+0.2,vehicleY+0.5)
        DebugUtil.drawDebugLine(blocked.x,by,blocked.z,blocked.x,by+8,blocked.z,1,0,0)
        -- Overlap-box dimensions are half extents, including the pathfinder margin.
        local fx,fz=math.cos(blocked.t),-math.sin(blocked.t)
        local rx,rz=fz,-fx
        local cx=blocked.x+rx*blocked.xOffset+fx*blocked.zOffset
        local cz=blocked.z+rz*blocked.xOffset+fz*blocked.zOffset
        cx,cz=blocked.boxX or cx,blocked.boxZ or cz
        local corners={}
        for _,sign in ipairs({{-1,-1},{1,-1},{1,1},{-1,1}}) do
            local px=cx+rx*sign[1]*blocked.width+fx*sign[2]*blocked.length
            local pz=cz+rz*sign[1]*blocked.width+fz*sign[2]*blocked.length
            corners[#corners+1]={x=px,z=pz,y=by}
        end
        for i=1,4 do
            local a,b=corners[i],corners[i%4+1]
            DebugUtil.drawDebugLine(a.x,a.y,a.z,b.x,b.y,b.z,1,0,0)
        end
    end
end
