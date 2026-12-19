--- Street-specific graph policy. With no options, only explicit point-ID links
--- are traversable. Live routing additionally permits plausible junction gaps.
CpStreetGraphNode=CpObject(GraphPathfinder.Node)
function CpStreetGraphNode:equals(other,...)
    if other.streetNodeId and self.streetNodeId~=other.streetNodeId then return false end
    return State3D.equals(self,other,...)
end
CpStreetGraphNodeList=CpObject(HybridAStar.NodeList)
function CpStreetGraphNodeList:getNodeIndexes(node)
    return node.streetNodeId or 0,node.edge and node.edge.streetSegmentId or 0,node.entry and node.entry.streetNodeId or 0
end
local function travelVector(edge,entry,atExit)
    local a,b
    if entry==edge[1] then
        if atExit then a,b=edge[#edge-1],edge[#edge] else a,b=edge[1],edge[2] end
    else
        if atExit then a,b=edge[2],edge[1] else a,b=edge[#edge],edge[#edge-1] end
    end
    local dx,dy=b.x-a.x,b.y-a.y;local length=math.sqrt(dx*dx+dy*dy)
    if length<0.001 then return nil end
    return dx/length,dy/length
end
CpStreetGraphMotionPrimitives=CpObject(GraphPathfinder.GraphMotionPrimitives)
function CpStreetGraphMotionPrimitives:init(range,graph,options,stats)
    GraphPathfinder.GraphMotionPrimitives.init(self,range,graph)
    self.options=options or {};self.stats=stats;self.cells={};self.cellSize=math.max(1,range)
    for _,edge in ipairs(graph) do
        for _,entry in ipairs(edge:getEntries()) do
            local gx,gy=math.floor(entry.x/self.cellSize),math.floor(entry.y/self.cellSize)
            self.cells[gx]=self.cells[gx] or {};self.cells[gx][gy]=self.cells[gx][gy] or {}
            local cell=self.cells[gx][gy];cell[#cell+1]={edge=edge,entry=entry}
        end
    end
end
function CpStreetGraphMotionPrimitives:isJunctionAllowed(node,edge,entry,distance)
    if not self.options.junctionRange or not node.edge.streetSegmentId or not edge.streetSegmentId or node.edge==edge then return false end
    local exit=node.edge:getExit(node.entry)
    local pairs=self.options.virtualPairs
    local virtual=pairs and pairs[exit.streetNodeId] and pairs[exit.streetNodeId][entry.streetNodeId]
    if not virtual and (not node.edge.streetEndpointIds or not node.edge.streetEndpointIds[exit.streetNodeId] or
        not edge.streetEndpointIds or not edge.streetEndpointIds[entry.streetNodeId]) then return false end
    local ix,iy=travelVector(node.edge,node.entry,true)
    local ox,oy=travelVector(edge,entry,false)
    if not ix or not ox then return false end
    local dot=ix*ox+iy*oy
    if node.edge.streetEntrySeed and dot< -0.000001 then
        self.stats.rejectedDirection=self.stats.rejectedDirection+1;return false
    end
    if dot< -0.866 then self.stats.rejectedDirection=self.stats.rejectedDirection+1;return false end
    if distance>0.5 then
        local dx,dy=(entry.x-exit.x)/distance,(entry.y-exit.y)/distance
        local physicalExit=node.edge.streetEndpointIds and node.edge.streetEndpointIds[exit.streetNodeId]
        local physicalEntry=edge.streetEndpointIds and edge.streetEndpointIds[entry.streetNodeId]
        if ((not virtual or physicalExit) and ix*dx+iy*dy< -0.35) or
            ((not virtual or physicalEntry) and ox*dx+oy*dy< -0.35) then
            self.stats.rejectedDirection=self.stats.rejectedDirection+1;return false
        end
        -- Do not jump sideways to a nearby parallel lane just because two
        -- endpoints happen to be close. Straight continuations stay valid.
        if dot>0.94 and (entry.x-exit.x)*ix+(entry.y-exit.y)*iy<
            2*math.abs((entry.x-exit.x)*iy-(entry.y-exit.y)*ix) then return false end
    end
    return true
end
function CpStreetGraphMotionPrimitives:getPrimitives(node)
    local allowed={};local cx,cy=math.floor(node.x/self.cellSize),math.floor(node.y/self.cellSize)
    local previousExit=node.edge and node.edge:getExit(node.entry)
    for gx=cx-1,cx+1 do for gy=cy-1,cy+1 do
        for _,candidate in ipairs(self.cells[gx] and self.cells[gx][gy] or {}) do
            local edge,entry=candidate.edge,candidate.entry
            local distance=(node-entry):length()
            if distance<=self.range then
                self.stats.candidates=self.stats.candidates+1
                local helper=edge:is_a(GraphPathfinder.HelperGraphEdge)
                local valid,gap=false,false
                if not node.edge then
                    valid=helper and distance<0.01 and entry.streetNodeId==node.streetNodeId
                elseif not helper then
                    valid=previousExit.streetNodeId and entry.streetNodeId==previousExit.streetNodeId
                    if valid and node.edge:is_a(GraphPathfinder.HelperGraphEdge) and self.options.startHeading then
                        local ox,oy=travelVector(edge,entry,false)
                        local minimum=self.options.directEntry and 0.5 or -0.000001
                        valid=ox and ox*math.cos(self.options.startHeading)+oy*math.sin(self.options.startHeading)>=minimum
                        if not valid then self.stats.rejectedDirection=self.stats.rejectedDirection+1 end
                    end
                    local sources=self.options.segmentSources
                    if valid and sources and not node.edge:is_a(GraphPathfinder.HelperGraphEdge) and
                        sources[node.edge.streetSegmentId] and sources[node.edge.streetSegmentId]==sources[edge.streetSegmentId] then
                        local ix,iy=travelVector(node.edge,node.entry,true)
                        local ox,oy=travelVector(edge,entry,false)
                        if ix and ox and ix*ox+iy*oy< -0.866 then
                            valid=false;self.stats.rejectedDirection=self.stats.rejectedDirection+1
                        end
                    end
                    if not valid then valid=self:isJunctionAllowed(node,edge,entry,distance);gap=valid end
                end
                if valid then
                    local exit=edge:getExit(entry)
                    allowed[#allowed+1]={x=exit.x,y=exit.y,d=edge:getLength()+distance,edge=edge,entry=entry,automaticJunction=gap}
                    if gap then self.stats.allowedJunctionCandidates=self.stats.allowedJunctionCandidates+1 end
                end
            end
        end
    end end
    return allowed
end
function CpStreetGraphMotionPrimitives:createSuccessor(node,primitive,hitchLength)
    local successor=CpStreetGraphNode(primitive.x,primitive.y,node.g,node,node.d+primitive.d,primitive.edge,primitive.entry)
    successor.streetNodeId=primitive.edge:getExit(primitive.entry).streetNodeId
    successor.automaticJunction=primitive.automaticJunction
    local dx,dy=travelVector(primitive.edge,primitive.entry,true)
    if dx then successor.t=State3D.normalizeHeadingRad(successor,math.atan2(dy,dx)) else successor.t=node.t end
    return successor
end
CpStreetGraphPathfinder=CpObject(GraphPathfinder)
function CpStreetGraphPathfinder:init(graph,startId,goalId,options)
    GraphPathfinder.init(self,100,100000,0.01,graph)
    self.options=options or {};self.transitionRange=math.max(30,self.options.junctionRange or 0)
    self.maxEntryExitCandidates=math.huge
    self.stats={candidates=0,rejectedDirection=0,allowedJunctionCandidates=0,usedJunctions=0,usedSegments=0}
    self.entryExitFilter=function(vertex,isEntry) return vertex.streetNodeId==(isEntry and startId or goalId) end
    self.logger:setLevel(Logger.level.warning);self.geometryLogLevel=Logger.level.warning
end
function CpStreetGraphPathfinder:getMotionPrimitives()
    return CpStreetGraphMotionPrimitives(self.options.junctionRange or self.range,self.graph,self.options,self.stats)
end
function CpStreetGraphPathfinder:initRun(...)
    local result=HybridAStar.initRun(self,...)
    if not result.done then self.nodes=CpStreetGraphNodeList(self.deltaPos,self.deltaThetaDeg) end
    return result
end
function CpStreetGraphPathfinder.validatePoint(vertex,constraints)
    local heading=vertex.streetHeading or vertex:getExitHeading() or vertex:getEntryHeading() or 0
    local pose=State3D(vertex.x,vertex.y,heading,0)
    local valid=constraints:isValidAnalyticSolutionNode(pose,false)
    vertex.streetHeight=pose.streetHeight
    -- Distinguish an actual overlap from fruit/other validity failures. The
    -- temporary street test switch may ignore overlaps only.
    vertex.streetCollidingShapes=pose.collidingShapes or 0
    return valid
end
function CpStreetGraphPathfinder:rollUpPath(node,goal)
    local seen,current={},node
    while current do
        if current.edge and current.edge.streetSegmentId and current.edge.streetSegmentId>0 then seen[current.edge.streetSegmentId]=true end
        if current.automaticJunction then self.stats.usedJunctions=self.stats.usedJunctions+1 end
        current=current.pred
    end
    for _ in pairs(seen) do self.stats.usedSegments=self.stats.usedSegments+1 end
    local path
    if self.options.flexibleTransitions then
        -- Keep the chosen street sequence, before generic corner smoothing.
        -- The incremental local planner chooses actual exit/entry waypoints.
        self.streetEdges={};local current=node
        while current and current.pred and current~=current.pred do
            if not current.edge:is_a(GraphPathfinder.HelperGraphEdge) then
                local points={}
                for _,p in current.edge:rollUpIterator(current.entry) do
                    local v=Vertex(p.x,p.y);v.streetNodeId=p.streetNodeId;table.insert(points,1,v)
                end
                if #points>1 then table.insert(self.streetEdges,1,{points=points,
                    throughStart=self.options.throughNodes and self.options.throughNodes[points[1].streetNodeId],
                    id=self.options.segmentSources and self.options.segmentSources[current.edge.streetSegmentId] or current.edge.streetSegmentId}) end
            end
            current=current.pred
        end
        path=Polyline()
        for _,edge in ipairs(self.streetEdges) do
            for _,p in ipairs(edge.points) do
                if #path==0 or (path[#path]-p):length()>0.01 then path:append(p) end
            end
        end
        path:calculateProperties()
    else path=GraphPathfinder.rollUpPath(self,node,goal) end
    if not path or #path<2 then return nil end
    path:splitEdges(1)
    if #path>20000 then self.validationFailure='path exceeds 20000 points';return nil end
    if not self.options.deferGeometryValidation then
        for _,vertex in ipairs(path) do
            if not self.validatePoint(vertex,self.constraints) then
                self.validationFailure=string.format('rounded path blocked at %.1f / %.1f',vertex.x,-vertex.y)
                return nil
            end
        end
    end
    return path
end
CpStreetGraphAdapter={}
function CpStreetGraphAdapter.toGraph(model)
    if not model or not model:validate() then return nil end
    local graph={};local neighbors={}
    for _,segment in pairs(model.segments) do
        for i=1,#segment.points-1 do
            local a,b=segment.points[i],segment.points[i+1]
            neighbors[a]=neighbors[a] or {};neighbors[b]=neighbors[b] or {}
            neighbors[a][b]=true;neighbors[b][a]=true
        end
    end
    local endpoints,throughNodes={},{}
    for id,adjacent in pairs(neighbors) do
        local count=0;for _ in pairs(adjacent) do count=count+1 end
        endpoints[id]=count==1;throughNodes[id]=count==2
    end
    for _,id in ipairs(model:getSegmentIds()) do
        local segment=model.segments[id];local vertices={}
        local first,last,step=1,#segment.points,1
        if segment.direction==model.REVERSE then first,last,step=last,first,-1 end
        for i=first,last,step do
            local pointId=segment.points[i];local p=model.nodes[pointId]
            local vertex=Vertex(p.x,-p.z);vertex.streetNodeId=pointId;vertices[#vertices+1]=vertex
        end
        local direction=segment.direction==model.BOTH and GraphPathfinder.GraphEdge.BIDIRECTIONAL or GraphPathfinder.GraphEdge.UNIDIRECTIONAL
        local edge=GraphPathfinder.GraphEdge(direction,vertices);edge.streetSegmentId=id
        edge.streetEndpointIds=endpoints
        graph[#graph+1]=edge
    end
    return graph,throughNodes
end
-- Detached entry suffix: project onto an allowed direction of the actual road,
-- rather than constructing a one-meter fake road in the vehicle's heading.
-- A small lateral error belongs to PPC tracking, not a Dubins junction loop.
function CpStreetGraphAdapter.directEntry(graph,model,options,maximumDistance,minimumDot)
    if not options or not options.startX or not options.startZ or not options.startHeading then return nil end
    local best
    for _,edge in ipairs(graph) do
        for i=1,#edge-1 do
            local a,b=edge[i],edge[i+1]
            local dx,dy=b.x-a.x,b.y-a.y;local lengthSquared=dx*dx+dy*dy
            if lengthSquared>0.0001 then
                local t=math.max(0,math.min(1,((options.startX-a.x)*dx+(-options.startZ-a.y)*dy)/lengthSquared))
                local x,y=a.x+t*dx,a.y+t*dy
                local d2=(options.startX-x)^2+(-options.startZ-y)^2
                local pa,pb=model.nodes[a.streetNodeId],model.nodes[b.streetNodeId]
                local height=pa and pb and pa.y and pb.y and pa.y+t*(pb.y-pa.y)
                if d2<=(maximumDistance or 3)^2+0.000001 and (not height or not options.startY or math.abs(height-options.startY)<=3) then
                    for _,direction in ipairs(edge:isBidirectional() and {1,-1} or {1}) do
                        local dot=direction*(dx*math.cos(options.startHeading)+dy*math.sin(options.startHeading))/math.sqrt(lengthSquared)
                        local hasContinuation=(direction==1 and (t<0.999 or i+1<#edge)) or
                            (direction==-1 and (t>0.001 or i>1))
                        if dot>=(minimumDot or 0.5) and hasContinuation then
                            local score=d2+0.25*(1-dot)
                            if not best or score<best.score then
                                best={edge=edge,index=i,t=t,x=x,y=y,direction=direction,score=score,distance=math.sqrt(d2)}
                            end
                        end
                    end
                end
            end
        end
    end
    if not best then return nil end
    local points={};local first=Vertex(best.x,best.y)
    first.streetNodeId=-1000000000;points[1]=first
    local from=best.direction==1 and best.index+1 or best.index
    local to=best.direction==1 and #best.edge or 1
    for i=from,to,best.direction do
        local p=best.edge[i]
        if (p.x-points[#points].x)^2+(p.y-points[#points].y)^2>0.0001 then
            local v=Vertex(p.x,p.y);v.streetNodeId=p.streetNodeId;points[#points+1]=v
        else
            -- Keep the real ID if the projection is exactly a saved waypoint.
            points[#points].streetNodeId=p.streetNodeId
        end
    end
    if #points<2 then return nil end
    local suffix=GraphPathfinder.GraphEdge(GraphPathfinder.GraphEdge.UNIDIRECTIONAL,points)
    suffix.streetSegmentId=best.edge.streetSegmentId;suffix.streetEndpointIds=best.edge.streetEndpointIds
    if maximumDistance then
        -- The projected entry of a separate approach is a real local transition
        -- endpoint, even in the middle of a long saved road section.
        suffix.streetEndpointIds={[points[1].streetNodeId]=true,[points[#points].streetNodeId]=true}
    end
    graph[#graph+1]=suffix
    return {id=points[1].streetNodeId,x=best.x,y=best.y,distance=best.distance,segment=best.edge.streetSegmentId}
end
function CpStreetGraphAdapter.create(model,startId,goalId,turnRadius,options)
    if type(turnRadius)~='number' or turnRadius~=turnRadius or turnRadius<=0 or turnRadius>=1000 then return nil end
    local graph,throughNodes=CpStreetGraphAdapter.toGraph(model)
    if not graph or #graph==0 or not model.nodes[startId] or not model.nodes[goalId] or startId==goalId then return nil end
    options=options or {};options.throughNodes=throughNodes
    local a,b=model.nodes[startId],model.nodes[goalId]
    local direct=CpStreetGraphAdapter.directEntry(graph,model,options)
    if direct then
        -- Options are per search; never change the saved model or topology cache.
        options.directEntry=direct;startId=direct.id;a={x=direct.x,z=-direct.y}
    elseif options and options.junctionRange then
        local approach=CpStreetGraphAdapter.directEntry(graph,model,options,CpStreetNetwork.MAX_ENTRY_DISTANCE,-0.000001)
        options.approachEntry=approach
        -- Start the approach at the actual vehicle, not at a road point 25m
        -- away. Distinct IDs prevent the graph from skipping the approach curve.
        local heading=options.startHeading or 0
        local seedId=-2000000000+startId
        a={x=options.startX or a.x,z=options.startZ or a.z};startId=-startId
        local first=Vertex(a.x,-a.z);first.streetNodeId=startId
        local last=Vertex(a.x+math.cos(heading),-a.z+math.sin(heading));last.streetNodeId=seedId
        local seed=GraphPathfinder.GraphEdge(GraphPathfinder.GraphEdge.UNIDIRECTIONAL,{first,last})
        seed.streetSegmentId=-1;seed.streetEntrySeed=true;seed.streetEndpointIds={[startId]=true,[seedId]=true}
        graph[#graph+1]=seed
    end
    local start=CpStreetGraphNode(a.x,-a.z,0,nil,0);start.streetNodeId=startId;start.t=options and options.startHeading or 0
    local goal=CpStreetGraphNode(b.x,-b.z,0,nil,0);goal.streetNodeId=goalId;goal.streetGoal=true
    return CpStreetGraphPathfinder(graph,startId,goalId,options),start,goal,turnRadius
end
