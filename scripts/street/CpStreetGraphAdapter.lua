--- Opt-in adapter for the next street milestone. Nothing calls this from the
--- current editor/driver yet. Reuse GraphPathfinder's radius-aware transitions,
--- but keep topology and search states separated by point ID rather than XY.
CpStreetGraphNode=CpObject(GraphPathfinder.Node)
function CpStreetGraphNode:equals(other,...)
    if other.streetNodeId and self.streetNodeId~=other.streetNodeId then return false end
    return State3D.equals(self,other,...)
end
CpStreetGraphNodeList=CpObject(HybridAStar.NodeList)
function CpStreetGraphNodeList:getNodeIndexes(node)
    return node.streetNodeId or 0,node.edge and node.edge.streetSegmentId or 0,node.entry and node.entry.streetNodeId or 0
end
CpStreetGraphMotionPrimitives=CpObject(GraphPathfinder.GraphMotionPrimitives)
function CpStreetGraphMotionPrimitives:getPrimitives(node)
    local candidates=GraphPathfinder.GraphMotionPrimitives.getPrimitives(self,node)
    local allowed={}
    local previousExit=node.edge and node.edge:getExit(node.entry)
    for _,primitive in ipairs(candidates) do
        local helper=primitive.edge:is_a(GraphPathfinder.HelperGraphEdge)
        local valid
        if not node.edge then
            valid=helper and (node-primitive.entry):length()<0.01
        else
            -- Adapter start/goal are exact network points. After entering the
            -- graph, helper edges are unnecessary and zero-length entry helpers
            -- must not be revisited as a competing search state.
            valid=not helper and previousExit.streetNodeId and primitive.entry.streetNodeId==previousExit.streetNodeId
        end
        if valid then allowed[#allowed+1]=primitive end
    end
    return allowed
end
function CpStreetGraphMotionPrimitives:createSuccessor(node,primitive,hitchLength)
    local successor=CpStreetGraphNode(primitive.x,primitive.y,node.g,node,node.d+primitive.d,primitive.edge,primitive.entry)
    successor.streetNodeId=primitive.edge:getExit(primitive.entry).streetNodeId
    return successor
end

CpStreetGraphPathfinder=CpObject(GraphPathfinder)
function CpStreetGraphPathfinder:init(graph,startId,goalId)
    -- Explicit connections have equal point IDs/positions, so proximity range
    -- is only an epsilon. Transition geometry has its own wider working range.
    GraphPathfinder.init(self,100,100000,0.01,graph)
    self.transitionRange=30
    self.entryExitFilter=function(vertex,isEntry)
        return vertex.streetNodeId==(isEntry and startId or goalId)
    end
end
function CpStreetGraphPathfinder:getMotionPrimitives()
    return CpStreetGraphMotionPrimitives(self.range,self.graph)
end
function CpStreetGraphPathfinder:initRun(...)
    local result=HybridAStar.initRun(self,...)
    if not result.done then self.nodes=CpStreetGraphNodeList(self.deltaPos,self.deltaThetaDeg) end
    return result
end
function CpStreetGraphPathfinder:rollUpPath(node,goal)
    local path=GraphPathfinder.rollUpPath(self,node,goal)
    if not path or #path<2 then return nil end
    -- Existing GraphPathfinder checks search nodes, not every smoothed point.
    -- Do not silently accept a rounded corner through a forbidden area.
    path:splitEdges(1)
    for _,vertex in ipairs(path) do
        local heading=vertex:getExitHeading() or vertex:getEntryHeading() or 0
        local state=State3D(vertex.x,vertex.y,heading,0)
        if not self.constraints:isValidAnalyticSolutionNode(state,true) then return nil end
    end
    return path
end

CpStreetGraphAdapter={}
function CpStreetGraphAdapter.toGraph(model)
    if not model or not model:validate() then return nil end
    local graph={}
    for _,id in ipairs(model:getSegmentIds()) do
        local segment=model.segments[id];local vertices={}
        local first,last,step=1,#segment.points,1
        if segment.direction==model.REVERSE then first,last,step=last,first,-1 end
        for i=first,last,step do
            local pointId=segment.points[i];local p=model.nodes[pointId]
            local vertex=Vertex(p.x,-p.z);vertex.streetNodeId=pointId
            vertices[#vertices+1]=vertex
        end
        local direction=segment.direction==model.BOTH and GraphPathfinder.GraphEdge.BIDIRECTIONAL or GraphPathfinder.GraphEdge.UNIDIRECTIONAL
        local edge=GraphPathfinder.GraphEdge(direction,vertices);edge.streetSegmentId=id
        graph[#graph+1]=edge
    end
    return graph
end
function CpStreetGraphAdapter.create(model,startId,goalId,turnRadius)
    if type(turnRadius)~='number' or turnRadius~=turnRadius or turnRadius<=0 or turnRadius>=1000 then return nil end
    local graph=CpStreetGraphAdapter.toGraph(model)
    if not graph or #graph==0 or not model.nodes[startId] or not model.nodes[goalId] or startId==goalId then return nil end
    local a,b=model.nodes[startId],model.nodes[goalId]
    local start=CpStreetGraphNode(a.x,-a.z,0,nil,0);start.streetNodeId=startId
    local goal=CpStreetGraphNode(b.x,-b.z,0,nil,0);goal.streetNodeId=goalId
    return CpStreetGraphPathfinder(graph,startId,goalId),start,goal,turnRadius
end
