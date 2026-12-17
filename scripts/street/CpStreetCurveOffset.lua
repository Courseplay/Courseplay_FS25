--- Move the tractor's curve outside the nominal lane so the approximate inner
--- trailer track can follow that lane. This is not a swept-area simulation.
CpStreetCurveOffset={}
-- Temporary street-prototype tuning: scale lateral displacement only.
-- Keep the existing lead-in/out length and all final validation unchanged.
CpStreetCurveOffset.OUTWARD_FACTOR=0.5
CpStreetCurveOffset.MIN_TURN=math.rad(30)
CpStreetCurveOffset.FULL_TURN=math.rad(60)
local function smooth(t)
    t=math.max(0,math.min(1,t))
    return t*t*t*(10+t*(-15+6*t))
end
function CpStreetCurveOffset.apply(reference,profile,options)
    local path=reference:clone();path:splitEdges(1)
    local clean={}
    for _,p in ipairs(path) do
        if #clean==0 or (p-clean[#clean]):length()>0.01 then clean[#clean+1]=p end
    end
    path=Polyline(clean);path:calculateProperties()
    local stations={0};local targets={};local maximum=0;local groups={}
    local joinGap=math.max(6,profile.vehicleRadius or 6)
    local turnWindow=math.max(24,math.min(60,4*(profile.planningRadius or profile.vehicleRadius)))
    local loss=profile.lossSquared or 0
    for i=2,#path do stations[i]=stations[i-1]+(path[i]-path[i-1]):length() end
    for i=2,#path-1 do
        local a,p,b=path[i-1],path[i],path[i+1]
        local ax,ay=p.x-a.x,p.y-a.y;local bx,by=b.x-p.x,b.y-p.y
        local cross=ax*by-ay*bx
        local la,lb=math.sqrt(ax*ax+ay*ay),math.sqrt(bx*bx+by*by)
        local chord=(b-a):length()
        if math.abs(cross)>0.00001 and la>0.01 and lb>0.01 then
            local radius=la*lb*chord/(2*math.abs(cross))
            -- Inverse of the steady-circle cut-in approximation: use the same
            -- curve center and move OUTSIDE, rather than enlarge an arc between
            -- fixed lane endpoints (which can cut further inside the corner).
            local reserve=(profile.lateralReserve or 0)*math.min(1,(profile.vehicleRadius or radius)/radius)
            local targetRadius=radius+reserve
            local offset=math.sqrt(targetRadius*targetRadius+loss)-radius
            local turn=math.abs(math.atan2(cross,ax*bx+ay*by))
            if turn>0.0005 then
                local sign=cross>0 and 1 or -1
                local group=groups[#groups]
                if not group or group.sign~=sign or stations[i]-group.last>joinGap then
                    group={sign=sign,points={},angles={0}};groups[#groups+1]=group
                end
                group.last=stations[i]
                local n=#group.points+1
                group.points[n]={s=stations[i],x=p.x,y=p.y,offset=-sign*offset}
                group.angles[n+1]=group.angles[n]+turn
            end
        end
    end
    local selectedGroup,bestGroup=nil,60*60
    if options and options.focus then
        local focus=options.focus
        for _,group in ipairs(groups) do
            for _,p in ipairs(group.points) do
                local score=(p.x-focus.x)^2+(p.y-focus.y)^2
                if score<bestGroup then selectedGroup=group;bestGroup=score end
            end
        end
    end
    -- Add waypoint heading changes over a coherent left/right bend, not one
    -- vertex at a time. Cap the distance window so a very long, shallow road
    -- arc does not trigger a full maneuver merely by eventually turning 90 deg.
    for _,group in ipairs(groups) do
        local first,last=1,0
        for i,p in ipairs(group.points) do
            while first<=#group.points and group.points[first].s<p.s-turnWindow/2 do first=first+1 end
            last=math.max(last,first-1)
            while last<#group.points and group.points[last+1].s<=p.s+turnWindow/2 do last=last+1 end
            local turn=group.angles[last+1]-group.angles[first]
            local gain=smooth((turn-CpStreetCurveOffset.MIN_TURN)/(CpStreetCurveOffset.FULL_TURN-CpStreetCurveOffset.MIN_TURN))
            local offset=p.offset*gain
            if math.abs(offset)>0.03 then
                targets[#targets+1]={s=p.s,offset=offset,adjusted=group==selectedGroup}
                maximum=math.max(maximum,math.abs(offset))
            end
        end
    end
    table.sort(targets,function(a,b) return a.s<b.s end)
    local total=stations[#path] or 0
    local lead=math.max(12,2*(profile.planningRadius or profile.vehicleRadius),5*maximum)
    local reach=lead
    for _,target in ipairs(targets) do
        target.center=target.s
        target.before=lead;target.after=lead
        if target.adjusted then
            target.center=target.s+(options.bias or 0)
            target.before=lead*(options.leadIn or 1);target.after=lead*(options.leadOut or 1)
        end
        reach=math.max(reach,target.before,target.after)
    end
    table.sort(targets,function(a,b) return a.center<b.center end)
    local result=Polyline();local shifted=0;local actualMaximum=0;local first,last=1,0
    for i,p in ipairs(path) do
        local offset,positive,negative=0,0,0
        -- Nearby bends contribute one envelope, never a sum of offsets. Smooth
        -- ramps preserve the original course endpoints and avoid abrupt steps.
        while first<=#targets and targets[first].center<stations[i]-reach do first=first+1 end
        last=math.max(last,first-1)
        while last<#targets and targets[last+1].center<=stations[i]+reach do last=last+1 end
        for j=first,last do
            local target=targets[j]
            local d=math.abs(stations[i]-target.center)
            local extent=stations[i]<target.center and target.before or target.after
            if d<extent then
                local value=target.offset*smooth(1-d/extent)
                positive=math.max(positive,value);negative=math.min(negative,value)
            end
        end
        offset=CpStreetCurveOffset.OUTWARD_FACTOR*(positive+negative)*math.min(smooth(stations[i]/lead),smooth((total-stations[i])/lead))
        local a,b=path[math.max(1,i-1)],path[math.min(#path,i+1)]
        local dx,dy=b.x-a.x,b.y-a.y;local length=math.sqrt(dx*dx+dy*dy)
        if length>0.01 then dx,dy=dx/length,dy/length else dx,dy=1,0 end
        result:append(Vertex(p.x-dy*offset,p.y+dx*offset))
        if math.abs(offset)>0.03 then shifted=shifted+1 end
        actualMaximum=math.max(actualMaximum,math.abs(offset))
    end
    result:calculateProperties()
    return result,{maximum=actualMaximum,lead=lead,shifted=shifted}
end
