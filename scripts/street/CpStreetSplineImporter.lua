--- Read only the GIANTS AI road splines. Their increasing parameter defines
--- travel direction. Parallel/opposing lanes remain separate directed chains.
CpStreetSplineImporter={STEP=6}
local function finite(n) return type(n)=='number' and n==n and math.abs(n)<1000000 end
local function position(spline,t)
    local ok,x,y,z=pcall(getSplinePosition,spline,t)
    if ok and finite(x) and finite(y) and finite(z) then return {x=x,y=y,z=z} end
end
local function near(a,b)
    return (a.x-b.x)^2+(a.z-b.z)^2<2.25 and math.abs(a.y-b.y)<1.5
end
--- Map splines have no universal junction flag. Filter short, branching/turning
--- connectors between longer roads, rather than dropping every short spline.
--- This is a conservative geometric heuristic, not authoritative map metadata.
local function junction(candidate,all)
    if candidate.length>45 then return false end
    local atStart,atEnd={},{}
    for _,other in ipairs(all) do
        if other~=candidate and other.length>math.max(30,candidate.length*1.5) then
            if near(candidate.first,other.first) or near(candidate.first,other.last) then atStart[other]=true end
            if near(candidate.last,other.first) or near(candidate.last,other.last) then atEnd[other]=true end
        end
    end
    local startCount,endCount=0,0
    for _ in pairs(atStart) do startCount=startCount+1 end
    for _ in pairs(atEnd) do endCount=endCount+1 end
    if startCount==0 or endCount==0 then return false end
    local p,q=position(candidate.spline,0.1),position(candidate.spline,0.9)
    if not p or not q then return false end
    local ax,az=p.x-candidate.first.x,p.z-candidate.first.z
    local bx,bz=candidate.last.x-q.x,candidate.last.z-q.z
    local length=math.sqrt((ax*ax+az*az)*(bx*bx+bz*bz))
    local turning=length>0 and (ax*bx+az*bz)/length<0.866
    return turning or startCount>1 or endCount>1
end
function CpStreetSplineImporter.import(graph,splines)
    if graph.splineImportDone then return false,'CP_street_importRepeated' end
    local candidates,seen={},{}
    for key,value in pairs(splines or {}) do
        -- getRoadSplines() returns a node set; tolerate arrays as well.
        local spline=type(value)=='number' and value or key
        if type(spline)=='number' and not seen[spline] and (not entityExists or entityExists(spline)) then
            seen[spline]=true
            local ok,length=pcall(getSplineLength,spline)
            if ok and finite(length) and length>=0.5 then
                local first,last=position(spline,0),position(spline,1)
                if first and last then candidates[#candidates+1]={spline=spline,length=length,first=first,last=last} end
            end
        end
    end
    table.sort(candidates,function(a,b) return a.spline<b.spline end)
    local draft=graph:copy();local imported,skipped,added=0,0,0
    for _,candidate in ipairs(candidates) do
        if junction(candidate,candidates) then skipped=skipped+1
        else
            local points={};local steps=math.max(1,math.ceil(candidate.length/CpStreetSplineImporter.STEP))
            if steps>graph.MAX_NODES then return false,'CP_street_importTooLarge' end
            local valid=true
            for i=0,steps do
                local p=position(candidate.spline,i/steps)
                if not p then valid=false;break end
                local previous=points[#points]
                if not previous or (previous.x-p.x)^2+(previous.z-p.z)^2>=0.25 then points[#points+1]=p end
            end
            if valid and #points>1 then
                if draft.nodeCount+#points>graph.MAX_NODES then return false,'CP_street_importTooLarge' end
                local previous
                for _,p in ipairs(points) do
                    local id=draft:add(p.x,p.z,p.y)
                    if previous then draft:connect(previous,id,false) end
                    previous=id
                end
                imported=imported+1;added=added+#points
            else skipped=skipped+1 end
        end
    end
    if imported==0 then return false,'CP_street_importNone' end
    if not draft:validate() then return false,'CP_street_invalid' end
    -- Transactional: rejected/oversized imports leave the editor draft untouched.
    graph.nodes,graph.edges,graph.nextId=draft.nodes,draft.edges,draft.nextId
    graph.nodeCount=draft.nodeCount;graph.sortedIds=nil;graph.splineImportDone=true
    return true,nil,{splines=imported,skipped=skipped,points=added}
end
