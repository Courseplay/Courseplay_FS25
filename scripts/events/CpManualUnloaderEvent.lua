---@class CpManualUnloaderEvent
CpManualUnloaderEvent = {}
local CpManualUnloaderEvent_mt = Class(CpManualUnloaderEvent, Event)

InitEventClass(CpManualUnloaderEvent, "CpManualUnloaderEvent")

function CpManualUnloaderEvent.emptyNew()
	local self = Event.new(CpManualUnloaderEvent_mt)
	return self
end

function CpManualUnloaderEvent.new(vehicle, active)
	local self = CpManualUnloaderEvent.emptyNew()
	self.vehicle = vehicle
	self.active = active
	return self
end

function CpManualUnloaderEvent:readStream(streamId, connection)
	self.vehicle = NetworkUtil.readNodeObject(streamId)
	self.active = streamReadBool(streamId)
	self:run(connection)
end

function CpManualUnloaderEvent:writeStream(streamId, connection)
	NetworkUtil.writeNodeObject(streamId, self.vehicle)
	streamWriteBool(streamId, self.active)
end

function CpManualUnloaderEvent:run(connection)
    -- Vehicles may disappear while an event is in flight. Clients only mirror
    -- authoritative state; creating/deleting the driving proxy stays server-side.
    if not self.vehicle or not self.vehicle.cpSetManualUnloaderActive or
            not self.vehicle.cpIsManualCombineCallingUnloader then return end
    if not connection:getIsServer() then
        -- Calling an existing helper still controls AI vehicles. Apply the same
        -- farm-specific helper permission used by CpAIJob:getIsStartable().
        if not g_currentMission:getHasPlayerPermission("hireAssistant", connection, self.vehicle:getOwnerFarmId()) then
            -- Correct only the requesting client's HUD after a rejected request.
            connection:sendEvent(CpManualUnloaderEvent.new(self.vehicle,
                self.vehicle:cpIsManualCombineCallingUnloader()))
            return
        end
    end
    self.vehicle:cpSetManualUnloaderActive(self.active, true)
    if not connection:getIsServer() then
        -- Broadcast the accepted server state, including rejected activation requests.
        local active = self.vehicle:cpIsManualCombineCallingUnloader()
        g_server:broadcastEvent(CpManualUnloaderEvent.new(self.vehicle, active), nil, nil, self.vehicle)
    end
end

function CpManualUnloaderEvent.sendEvent(vehicle, active)
	if g_server ~= nil then
		g_server:broadcastEvent(CpManualUnloaderEvent.new(vehicle, active), nil, nil, vehicle)
	else
		g_client:getServerConnection():sendEvent(CpManualUnloaderEvent.new(vehicle, active))
	end
end
