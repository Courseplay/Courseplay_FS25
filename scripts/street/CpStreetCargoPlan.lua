--- A transport plan binds each discharge compartment to exactly one commodity.
--- It is snapshotted for the complete load/unload trip: unloading must never
--- reassign an empty first trailer while a second trailer is still loaded.
CpStreetCargoPlan={}
function CpStreetCargoPlan.hasRemaining(entries,completed)
    for _,e in ipairs(entries) do
        if e.runs==0 or (completed and completed[e.slot] or 0)<e.runs then return true end
    end
    return false
end
function CpStreetCargoPlan.assign(vehicle,entries,multiple,completed)
    local active,seen={},{}
    for _,e in ipairs(entries) do
        if e.min<0 or e.max>1 or e.max<=0 or e.min>e.max then return nil,'invalid fill limits' end
        if e.runs==0 or (completed and completed[e.slot] or 0)<e.runs then
            if seen[e.fillType] then return nil,'duplicate cargo' end
            seen[e.fillType]=true;active[#active+1]=e
            if not multiple then break end
        end
    end
    if #active==0 then return nil,'no remaining cargo' end
    local units=CpStreetTransport.getUnits(vehicle)
    local chosen={}
    -- Reserve a compatible compartment for each entry, with backtracking so a
    -- specialised compartment is not stranded by an earlier general-purpose one.
    local function accepts(unit,e)
        local o,i=unit.object,unit.index
        return o:getFillUnitSupportsFillType(i,e.fillType) and
            (o:getFillUnitFillLevel(i)<=0.01 or o:getFillUnitFillType(i)==e.fillType)
    end
    local function reserve(entry)
        if entry>#active then return true end
        for i,u in ipairs(units) do
            if not chosen[i] and accepts(u,active[entry]) then
                chosen[i]=active[entry]
                if reserve(entry+1) then return true end
                chosen[i]=nil
            end
        end
        return false
    end
    if not reserve(1) then return nil,'not enough compatible compartments' end
    local plan={}
    for i,u in ipairs(units) do
        local e=chosen[i]
        if not e then
            for _,candidate in ipairs(active) do if accepts(u,candidate) then e=candidate;break end end
        end
        if e then
            plan[#plan+1]={object=u.object,index=u.index,nodes=u.nodes,fillType=e.fillType,
                slot=e.slot,min=e.min,max=math.min(e.max,0.99)}
        elseif u.object:getFillUnitFillLevel(u.index)>0.01 then
            return nil,'unselected cargo in attached trailer'
        end
    end
    return plan
end
function CpStreetCargoPlan.forUnloading(vehicle)
    local plan={}
    for _,u in ipairs(CpStreetTransport.getUnits(vehicle)) do
        if u.object:getFillUnitFillLevel(u.index)>0.01 then
            u.fillType=u.object:getFillUnitFillType(u.index);u.min=0;u.max=1;plan[#plan+1]=u
        end
    end
    return plan
end
function CpStreetCargoPlan.levels(plan,minimum)
    local full,empty=true,true
    for _,u in ipairs(plan) do
        local o,i=u.object,u.index
        if o.isDeleted then return false,false,'trailer removed' end
        local level,capacity=o:getFillUnitFillLevel(i),o:getFillUnitCapacity(i)
        if capacity<=0 then return false,false,'cargo capacity lost' end
        if level>0.01 and o:getFillUnitFillType(i)~=u.fillType then return false,false,'different cargo in trailer' end
        full=full and level/capacity+0.00001>=math.min(minimum and u.min or u.max,0.99)
        empty=empty and level<=0.01
    end
    return full,empty
end
