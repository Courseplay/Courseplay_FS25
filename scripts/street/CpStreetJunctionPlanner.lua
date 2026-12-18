--- Step 1: change local exit/entry waypoints on an already chosen road sequence.
--- This never discovers new connections inside roads or changes the saved graph.
CpStreetJunctionPlanner=CpObject()
local function distance(a,b) return math.sqrt((a.x-b.x)^2+(a.y-b.y)^2) end
local function angle(a,b) return math.atan2(b.y-a.y,b.x-a.x) end
local function delta(a,b) return math.abs((a-b+math.pi)%(2*math.pi)-math.pi) end
local function append(points,p)
    if #points==0 or distance(points[#points],p)>0.01 then points[#points+1]=Vertex(p.x,p.y) end
end
function CpStreetJunctionPlanner:init(edges,radius,constraints,vehicle,consist,options)
    self.edges={};self.vehicleRadius=radius;self.radius=consist and consist.planningRadius or radius
    self.consist=consist and consist.lossSquared and consist.lossSquared>0 and consist or nil
    self.geometryRadius=self.consist and radius or self.radius
    self.constraints=constraints;self.vehicle=vehicle
    self.options=options or {};self.junctions={}
    self.output={};self.edgeIndex=1;self.entryIndex=1;self.attempts=0
    self.solver=DubinsSolver()
    for _,edge in ipairs(edges or {}) do
        local previous=self.edges[#self.edges]
        local through=false
        if previous and edge.throughStart then
            local a,b=previous.points[#previous.points],edge.points[1]
            -- Named targets split roads, but are not intersections. Only join
            -- identical topology nodes with exactly two physical neighbours.
            -- Never collapse a reversal or a real branching junction.
            if a.streetNodeId and a.streetNodeId==b.streetNodeId then
                local incoming=angle(previous.points[#previous.points-1],a)
                local outgoing=angle(b,edge.points[2])
                through=delta(incoming,outgoing)<math.rad(150)
            end
        end
        if previous and (previous.id==edge.id or through) and distance(previous.points[#previous.points],edge.points[1])<0.01 then
            for i=2,#edge.points do previous.points[#previous.points+1]=edge.points[i] end
        else
            local points={}
            for _,p in ipairs(edge.points) do local v=Vertex(p.x,p.y);v.streetNodeId=p.streetNodeId;points[#points+1]=v end
            self.edges[#self.edges+1]={id=edge.id,points=points}
        end
    end
end
function CpStreetJunctionPlanner:getCandidates(a,b)
    local exits,entries={},{}
    local maximum=math.min(30,math.max(6,3*self.radius))
    local function length(points)
        local sum=0;for i=2,#points do sum=sum+distance(points[i-1],points[i]) end;return sum
    end
    -- Reserve a middle section for successive junctions, so two independently
    -- selected transitions cannot consume the same short segment from both ends.
    local exitLimit=math.min(maximum,length(a)*0.45)
    local entryLimit=math.min(maximum,length(b)*0.45)
    local used=0
    for i=#a,self.entryIndex+1,-1 do
        if used>exitLimit or #exits>=33 then break end
        exits[#exits+1]={index=i,trim=used}
        used=used+distance(a[i],a[i-1])
    end
    used=0
    for i=1,#b-1 do
        if used>entryLimit or #entries>=33 then break end
        entries[#entries+1]={index=i,trim=used}
        used=used+distance(b[i],b[i+1])
    end
    local candidates={}
    for _,exit in ipairs(exits) do for _,entry in ipairs(entries) do
        candidates[#candidates+1]={exit=exit.index,entry=entry.index,out=exit.trim,into=entry.trim}
    end end
    table.sort(candidates,function(x,y)
        local sx,sy=x.out+x.into,y.out+y.into
        if math.abs(sx-sy)>0.001 then return sx<sy end
        if math.abs(math.max(x.out,x.into)-math.max(y.out,y.into))>0.001 then
            return math.max(x.out,x.into)<math.max(y.out,y.into)
        end
        return x.exit>y.exit or (x.exit==y.exit and x.entry<y.entry)
    end)
    local base=self.options.selection
    if self.edgeIndex==self.options.junction and base then
        local filtered={}
        for _,c in ipairs(candidates) do
            local mode=self.options.candidateMode
            local allowed=(mode=='earlierExit' and c.exit<base.exit and c.entry>=base.entry) or
                (mode=='laterEntry' and c.entry>base.entry and c.exit<=base.exit) or
                (mode=='both' and c.exit<base.exit and c.entry>base.entry)
            if allowed then filtered[#filtered+1]=c end
        end
        candidates=filtered
    end
    return candidates
end
function CpStreetJunctionPlanner:makeTransition(a,b,candidate)
    local i,j=candidate.exit,candidate.entry
    local from,to=a[i],b[j]
    local firstHeading,lastHeading=angle(a[i-1],from),angle(to,b[j+1])
    if distance(from,to)<0.01 and delta(firstHeading,lastHeading)<0.02 then
        local path=Polyline({Vertex(from.x,from.y)})
        path[1].streetHeading=firstHeading;path:calculateProperties();return path
    end
    local start,goal=State3D(from.x,from.y,firstHeading,0),State3D(to.x,to.y,lastHeading,0)
    local solution=self.solver:solve(start,goal,self.geometryRadius)
    if not solution then return nil end
    local turn=delta(firstHeading,lastHeading)
    -- A mathematically valid Dubins loop is unsuitable at a road junction.
    if solution:getLength(self.geometryRadius)>distance(from,to)+self.geometryRadius*(turn+1)*1.25 then return nil end
    local poses=solution:getWaypoints(start,self.geometryRadius)
    local rotation=0;local heading=firstHeading
    local path=Polyline()
    for _,p in ipairs(poses) do
        rotation=rotation+delta(p.t,heading);heading=p.t
        if #path==0 or distance(path[#path],p)>0.01 then path:append(Vertex(p.x,p.y)) end
    end
    rotation=rotation+delta(lastHeading,heading)
    if rotation>math.max(turn+0.7,1.2) then return nil end
    if #path==0 or distance(path[#path],to)>0.01 then path:append(Vertex(to.x,to.y)) end
    path:calculateProperties()
    return path
end
function CpStreetJunctionPlanner:update()
    if #self.edges==0 then return true,nil,'junction planner has no street sections' end
    local checks,solves=0,0
    while self.edgeIndex<#self.edges do
        local a,b=self.edges[self.edgeIndex].points,self.edges[self.edgeIndex+1].points
        if not self.candidates then
            self.candidates=self:getCandidates(a,b);self.candidateIndex=1
            CpStreetDiagnostics.log(self.vehicle,'junction %d: checking %d exit/entry pairs, radius %.1fm',
                self.edgeIndex,#self.candidates,self.radius)
        end
        local candidate=self.candidates[self.candidateIndex]
        if not candidate then
            return true,nil,string.format('junction %d has no valid local transition (%d waypoint pairs checked)',self.edgeIndex,#self.candidates)
        end
        if not self.transition then
            if solves>=12 then return false end
            solves=solves+1;self.attempts=self.attempts+1
            self.transition=self:makeTransition(a,b,candidate);self.checkIndex=1
            if not self.transition then self.candidateIndex=self.candidateIndex+1 end
        end
        if self.transition then
            -- Bound native surface/collision calls per update, including failed
            -- candidates. The driver remains stopped throughout local planning.
            while self.checkIndex<=#self.transition and checks<40 do
                local i=self.checkIndex;local p=self.transition[i];checks=checks+1
                -- The nominal line is only a reference when the consist requires
                -- an outward offset. The actual shifted course is checked in
                -- full before driving; nominal collisions are not driven poses.
                if not self.consist and not CpStreetGraphPathfinder.validatePoint(p,self.constraints) then
                    if self.options.ignoreCollisionRejections and (p.streetCollidingShapes or 0)>0 then
                        self.ignoredCollisionCount=(self.ignoredCollisionCount or 0)+1
                    else
                        self.blockedPath={}
                        for j=1,i do self.blockedPath[j]=self.transition[j] end
                        self.blockedIndex=i
                        self.transition=nil;self.candidateIndex=self.candidateIndex+1;break
                    end
                end
                self.checkIndex=i+1
            end
            if self.transition and self.checkIndex>#self.transition then
                self.junctions[self.edgeIndex]={index=self.edgeIndex,exit=candidate.exit,entry=candidate.entry,
                    from={x=a[candidate.exit].x,y=a[candidate.exit].y},to={x=b[candidate.entry].x,y=b[candidate.entry].y}}
                for i=self.entryIndex,candidate.exit do append(self.output,a[i]) end
                for _,p in ipairs(self.transition) do append(self.output,p) end
                CpStreetDiagnostics.log(self.vehicle,'junction %d accepted: exit WP %s (%.1fm earlier), entry WP %s (%.1fm later), pair %d/%d',
                    self.edgeIndex,tostring(a[candidate.exit].streetNodeId or candidate.exit),candidate.out,
                    tostring(b[candidate.entry].streetNodeId or candidate.entry),candidate.into,self.candidateIndex,#self.candidates)
                self.entryIndex=candidate.entry;self.edgeIndex=self.edgeIndex+1
                self.transition=nil;self.candidates=nil;self.blockedPath=nil
            end
        end
        if checks>=40 then return false end
    end
    local last=self.edges[#self.edges].points
    for i=self.entryIndex,#last do append(self.output,last[i]) end
    if #self.output<2 then return true,nil,'junction route contains fewer than two points' end
    local path=Polyline(self.output);path:calculateProperties()
    -- Retain the previous radius smoothing for bends inside road segments.
    -- Local junction arcs already fit; all resulting geometry is checked again
    -- by the normal incremental final validation before the vehicle can move.
    path.logger:setLevel(Logger.level.warning)
    path:ensureMinimumRadius(self.geometryRadius,false,0.5)
    if self.consist then
        self.referencePath=path:clone()
        local shifted,stats=CpStreetCurveOffset.apply(path,self.consist,self.options.offsetOptions)
        path=shifted
        CpStreetDiagnostics.log(self.vehicle,'outward curve offset: max %.2fm, lead-in/out %.1fm, %d shifted points',stats.maximum,stats.lead,stats.shifted)
        -- Legal steering remains mandatory after adding the lateral maneuver.
        path:ensureMinimumRadius(self.vehicleRadius,false,0.5)
    end
    path:splitEdges(1)
    -- Radius smoothing/subdivision can leave near-identical join vertices;
    -- remove these before measuring curvature or handing the course to PPC.
    local clean={}
    for _,p in ipairs(path) do append(clean,p) end
    path=Polyline(clean);path:calculateProperties()
    if #path>20000 then return true,nil,'junction route exceeds 20000 points' end
    return true,path
end
