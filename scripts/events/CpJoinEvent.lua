--- Event called on joining a multiplayer from the server to the joining player.
--- Used for synchronizing global value.
---@class CpJoinEvent
local CpJoinEvent = {}
local CpJoinEvent_mt = Class(CpJoinEvent, Event)

InitEventClass(CpJoinEvent, "CpJoinEvent")

function CpJoinEvent.emptyNew()
	return Event.new(CpJoinEvent_mt)
end

--- Creates a new Event
function CpJoinEvent.new()
	local self = CpJoinEvent.emptyNew()
	
	return self
end

--- Reads the serialized data on the receiving end of the event.
function CpJoinEvent:readStream(streamId, connection) 
	CpJoinEvent.debug("readStream")
	local settings = g_Courseplay.globalSettings:getSettingsTable()
	for i = 1, #settings do 
		settings[i]:readStream(streamId, connection)
	end

	for i = 1, #CpDebug.channels do 
		CpDebug:setChannelActive(i, streamReadBool(streamId))
	end
	
    local id=streamReadString(streamId)
    local name=streamReadString(streamId)
    local slot=streamReadInt32(streamId)
    if connection:getIsServer() then
        g_Courseplay.librarySavegameId=id~='' and id or nil
        g_Courseplay.librarySavegameName=name
        g_Courseplay.librarySavegameSlot=slot
        g_Courseplay.globalSettings:onLibraryFilterChanged()
    end
	self:run(connection);
end

--- Writes the serialized data from the sender.
function CpJoinEvent:writeStream(streamId, connection) 
	CpJoinEvent.debug("writeStream")
	local settings = g_Courseplay.globalSettings:getSettingsTable()
	for i = 1, #settings do 
		settings[i]:writeStream(streamId, connection)
	end

	for i = 1, #CpDebug.channels do 
		streamWriteBool(streamId, CpDebug:isChannelActive(i))
	end
    streamWriteString(streamId,g_Courseplay.librarySavegameId or '')
    streamWriteString(streamId,g_Courseplay.librarySavegameName or '')
    streamWriteInt32(streamId,g_Courseplay.librarySavegameSlot or 0)

end

--- Runs the event on the receiving end of the event.
function CpJoinEvent:run(connection) 

end

function CpJoinEvent.debug(str, ...)
	CpUtil.debugFormat(CpDebug.DBG_MULTIPLAYER, "CpJoinEvent: "..str,...)
end

local function sendEvent(baseMission,connection, x, y, z, viewDistanceCoeff)
	-- body
	if connection ~= nil then 
		CpJoinEvent.debug("send Event")
		connection:sendEvent(CpJoinEvent.new())
	end
end

FSBaseMission.onConnectionFinishedLoading = Utils.appendedFunction(FSBaseMission.onConnectionFinishedLoading,sendEvent)
-- A brand-new world may only obtain its directory on the first game save.
-- Reuse the established server-only join sync if its context becomes available
-- after players already connected; personal filters remain skipped as usual.
function CpSavegameLibrary.broadcastContext()
    if g_server then g_server:broadcastEvent(CpJoinEvent.new())end
end
