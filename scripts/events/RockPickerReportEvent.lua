--- The rock picker job's finish report for the clients: the strategy runs on the server only, so a client would
--- never learn what was left. The figures are sent, each client writes the text in its own language.
---@class RockPickerReportEvent
RockPickerReportEvent = {}
local RockPickerReportEvent_mt = Class(RockPickerReportEvent, Event)

InitEventClass(RockPickerReportEvent, 'RockPickerReportEvent')

-- total, unpickable, unreachable, under a heap, next to an object, sparse, blocked or missed (m2)
local NUM_AREAS = 7

function RockPickerReportEvent.emptyNew()
    return Event.new(RockPickerReportEvent_mt)
end

function RockPickerReportEvent.new(vehicle, largeOnly, areas)
    local self = RockPickerReportEvent.emptyNew()
    self.vehicle, self.largeOnly, self.areas = vehicle, largeOnly, areas
    return self
end

function RockPickerReportEvent:writeStream(streamId)
    streamWriteInt32(streamId, NetworkUtil.getObjectId(self.vehicle))
    streamWriteBool(streamId, self.largeOnly == true)
    for i = 1, NUM_AREAS do
        streamWriteFloat32(streamId, self.areas[i])
    end
end

function RockPickerReportEvent:readStream(streamId, connection)
    self.vehicle = NetworkUtil.getObject(streamReadInt32(streamId))
    self.largeOnly = streamReadBool(streamId)
    self.areas = {}
    for i = 1, NUM_AREAS do
        self.areas[i] = streamReadFloat32(streamId)
    end
    self:run(connection)
end

--- On a client of the farm that owns the tractor; the server showed the report itself.
function RockPickerReportEvent:run(connection)
    if not connection:getIsServer() or not self.vehicle or
            self.vehicle:getOwnerFarmId() ~= g_currentMission:getFarmId() then
        return
    end
    local key = self.largeOnly and 'CP_rockPicker_finishReportLarge' or 'CP_rockPicker_finishReport'
    local text = string.format(g_i18n:getText(key), unpack(self.areas, 1, NUM_AREAS))
    g_currentMission:addIngameNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
            string.format('%s: %s', self.vehicle:getName(), text))
end
