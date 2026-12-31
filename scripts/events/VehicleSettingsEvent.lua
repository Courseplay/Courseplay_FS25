---@class VehicleSettingsEvent
VehicleSettingsEvent = {}

local VehicleSettingsEvent_mt = Class(VehicleSettingsEvent, Event)

InitEventClass(VehicleSettingsEvent, "VehicleSettingsEvent")

function VehicleSettingsEvent.emptyNew()
	return Event.new(VehicleSettingsEvent_mt)
end

--- Creates a new Event
function VehicleSettingsEvent.new(vehicle, setting)
	local self = VehicleSettingsEvent.emptyNew()
	self.vehicle = vehicle
	self.setting = setting
	return self
end

--- Reads the serialized data on the receiving end of the event.
function VehicleSettingsEvent:readStream(streamId, connection)
	self.vehicle = NetworkUtil.readNodeObject(streamId)
	VehicleSettingsEvent.debug(self.vehicle, "readStream")
	local name = streamReadString(streamId)
	local setting = self.vehicle:getCpSettings()[name]
	setting:readStream(streamId, connection)
    if setting == self.vehicle:getCpSettings().baleCollectorOffset then
        -- Preserve automatic/manual provenance, including an explicit manual 0.
        self.vehicle.spec_cpVehicleSettings.baleCollectorValueEdited = streamReadBool(streamId)
    end
	self:run(connection, setting);
end

--- Writes the serialized data from the sender.
function VehicleSettingsEvent:writeStream(streamId, connection) 
	VehicleSettingsEvent.debug(self.vehicle, "writeStream")
	NetworkUtil.writeNodeObject(streamId, self.vehicle)
	streamWriteString(streamId, self.setting:getName())
	self.setting:writeStream(streamId, connection)
    if self.setting == self.vehicle:getCpSettings().baleCollectorOffset then
        streamWriteBool(streamId, self.vehicle.spec_cpVehicleSettings.baleCollectorValueEdited == true)
    end
end

--- Runs the event on the receiving end of the event.
function VehicleSettingsEvent:run(connection, setting) 
	--- If the receiver was the client make sure every clients gets also updated.
	if not connection:getIsServer() then
		VehicleSettingsEvent.debug(self.vehicle, "broadcastEvent")
		g_server:broadcastEvent(VehicleSettingsEvent.new(self.vehicle, setting), nil, connection, self.vehicle)
	end
end

function VehicleSettingsEvent.sendEvent(vehicle, setting)
	VehicleSettingsEvent.debug(vehicle, "sendEvent, server: %s", tostring(g_server ~= nil))
	if g_server ~= nil then
		g_server:broadcastEvent(VehicleSettingsEvent.new(vehicle, setting), nil, nil, vehicle)
	else
		g_client:getServerConnection():sendEvent(VehicleSettingsEvent.new(vehicle, setting))
	end
end

function VehicleSettingsEvent.debug(vehicle, str, ...)
	CpUtil.debugVehicle(CpDebug.DBG_MULTIPLAYER, vehicle, "VehicleSettingsEvent: " .. str, ...)
end

--- Sends the changed setting value to the server,
--- so it can be saved there.
---@class VehicleUserSettingsEvent
VehicleUserSettingsEvent = {}

local VehicleUserSettingsEvent_mt = Class(VehicleUserSettingsEvent, Event)

InitEventClass(VehicleUserSettingsEvent, "VehicleUserSettingsEvent")

function VehicleUserSettingsEvent.emptyNew()
	return Event.new(VehicleUserSettingsEvent_mt)
end

--- Creates a new Event
function VehicleUserSettingsEvent.new(vehicle, setting)
	local self = VehicleUserSettingsEvent.emptyNew()
	self.vehicle = vehicle
	self.setting = setting
	return self
end

--- Reads the serialized data on the receiving end of the event.
function VehicleUserSettingsEvent:readStream(streamId, connection)
	self.vehicle = NetworkUtil.readNodeObject(streamId)
	VehicleUserSettingsEvent.debug(self.vehicle, "readStream")
	local name = streamReadString(streamId)
	local value = streamReadInt32(streamId)
	self:run(connection, name, value)
end

--- Writes the serialized data from the sender.
function VehicleUserSettingsEvent:writeStream(streamId, connection) 
	VehicleUserSettingsEvent.debug(self.vehicle, "writeStream")
	NetworkUtil.writeNodeObject(streamId, self.vehicle)
	streamWriteString(streamId, self.setting:getName())
	streamWriteInt32(streamId, self.setting:getClosestSetupIx())
end

--- Runs the event on the receiving end of the event.
function VehicleUserSettingsEvent:run(connection, name, value) 
	local uniqueUserId = g_currentMission.userManager:getUniqueUserIdByConnection(connection)
	VehicleUserSettingsEvent.debug(self.vehicle, "name: %s, value: %s, userId: %s", name, tostring(value), tostring(uniqueUserId))
	self.vehicle:cpSaveUserSettingValue(uniqueUserId, name, value)
end

function VehicleUserSettingsEvent.sendEvent(vehicle, setting)
	VehicleUserSettingsEvent.debug(vehicle, "sendEvent")
	g_client:getServerConnection():sendEvent(VehicleUserSettingsEvent.new(vehicle, setting))
end

function VehicleUserSettingsEvent.debug(vehicle, str, ...)
	CpUtil.debugVehicle(CpDebug.DBG_MULTIPLAYER, vehicle, "VehicleUserSettingsEvent: "..str, ...)
end

---@class CourseGeneratorSettingsEvent
CourseGeneratorSettingsEvent = {}

local CourseGeneratorSettingsEvent_mt = Class(CourseGeneratorSettingsEvent, Event)

InitEventClass(CourseGeneratorSettingsEvent, "CourseGeneratorSettingsEvent")

function CourseGeneratorSettingsEvent.emptyNew()
	return Event.new(CourseGeneratorSettingsEvent_mt)
end

--- Creates a new Event
function CourseGeneratorSettingsEvent.new(vehicle, setting)
	local self = CourseGeneratorSettingsEvent.emptyNew()
	self.vehicle = vehicle
	self.setting = setting
	return self
end

--- Reads the serialized data on the receiving end of the event.
function CourseGeneratorSettingsEvent:readStream(streamId, connection)
	self.vehicle = NetworkUtil.readNodeObject(streamId)
	CourseGeneratorSettingsEvent.debug(self.vehicle, "readStream")
	local name = streamReadString(streamId)
	local settings = self.vehicle:getCourseGeneratorSettings()
	-- Vine settings use the same event, but live in their own settings container.
	local setting = settings[name] or settings.vineSettings[name]
	setting:readStream(streamId, connection)
	self:run(connection, setting);
end

--- Writes the serialized data from the sender.
function CourseGeneratorSettingsEvent:writeStream(streamId, connection) 
	CourseGeneratorSettingsEvent.debug(self.vehicle, "writeStream")
	NetworkUtil.writeNodeObject(streamId, self.vehicle)
	streamWriteString(streamId, self.setting:getName())
	self.setting:writeStream(streamId, connection)
end

--- Runs the event on the receiving end of the event.
function CourseGeneratorSettingsEvent:run(connection, setting) 
	--- If the receiver was the client make sure every clients gets also updated.
	if not connection:getIsServer() then
		CourseGeneratorSettingsEvent.debug(self.vehicle, "broadcastEvent")
		g_server:broadcastEvent(CourseGeneratorSettingsEvent.new(self.vehicle, setting), nil, connection, self.vehicle)
	end
end

function CourseGeneratorSettingsEvent.sendEvent(vehicle, setting)
	if g_server ~= nil then
		CourseGeneratorSettingsEvent.debug(vehicle, "sendEvent")
		g_server:broadcastEvent(CourseGeneratorSettingsEvent.new(vehicle, setting), nil, nil, vehicle)
	else
		g_client:getServerConnection():sendEvent(CourseGeneratorSettingsEvent.new(vehicle, setting))
	end
end

function CourseGeneratorSettingsEvent.debug(vehicle, str, ...)
	CpUtil.debugVehicle(CpDebug.DBG_MULTIPLAYER, vehicle, "CourseGeneratorSettingsEvent: "..str, ...)
end
