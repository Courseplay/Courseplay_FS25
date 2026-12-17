--- Approximate road-curve allowance from GIANTS' serialized navigation-agent
--- trailer offsets. No native navigation agent is created or reconfigured.
CpStreetConsistEnvelope={}
local function finite(n) return type(n)=='number' and n==n and math.abs(n)<1000000 end
function CpStreetConsistEnvelope.create(vehicle,turnRadius)
    local profile={vehicleRadius=turnRadius,planningRadius=turnRadius,links=0,lossSquared=0,cutIn=0,ignored=0}
    if not vehicle.spec_aiDrivable or not vehicle.updateAIAgentAttachments then
        profile.source='no GIANTS attachment data';return profile
    end
    -- Same refresh used before GIANTS creates its street agent. It collects
    -- attachment geometry only, without starting the GIANTS road helper.
    vehicle:updateAIAgentAttachments()
    local spec=vehicle.spec_aiDrivable
    local data=spec.attachmentsTrailerOffsetData or {}
    profile.source='GIANTS trailer offsets'
    -- Native format: parent-center -> coupling, trailer-center -> coupling,
    -- collision-box center offset, collision enabled. Zero-collision dollies
    -- still affect geometry and must not be discarded.
    for i=1,math.min(#data,128),4 do
        local parent,trailer=data[i],data[i+1]
        if i+3<=#data and finite(parent) and finite(trailer) and math.abs(parent)<=60 and math.abs(trailer)<=60 then
            profile.lossSquared=profile.lossSquared+math.max(0,trailer*trailer-parent*parent)
            profile.links=profile.links+1
        else profile.ignored=profile.ignored+1 end
    end
    if #data>128 then profile.ignored=profile.ignored+math.ceil((#data-128)/4) end
    if profile.links>0 and profile.lossSquared>0 then
        local rootWidth=vehicle.size and vehicle.size.width
        local width=spec.attachmentsMaxWidth
        local widthAllowance=finite(width) and finite(rootWidth) and math.max(0,(width-rootWidth)*0.5) or 0
        -- Steady-circle approximation: R_trailer^2 ~= R_parent^2 + h^2 - L^2.
        -- Positive losses are accumulated conservatively; this also overestimates
        -- separate attachment branches. It is not a transient swept-path model.
        profile.lateralReserve=widthAllowance+0.25
        profile.planningRadius=math.sqrt(turnRadius*turnRadius+profile.lossSquared)+widthAllowance+0.25
        profile.cutIn=profile.planningRadius-math.sqrt(math.max(0.01,
            profile.planningRadius*profile.planningRadius-profile.lossSquared))
    end
    return profile
end
