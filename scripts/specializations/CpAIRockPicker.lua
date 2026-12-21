--- Rock picker job of a vehicle: holds the job used by the HUD, the key binds and AutoDrive, saves and syncs it.
local modName = CpAIRockPicker and CpAIRockPicker.MOD_NAME -- for reload

---@class CpAIRockPicker
CpAIRockPicker = {}

CpAIRockPicker.MOD_NAME = g_currentModName or modName
CpAIRockPicker.NAME = ".cpAIRockPicker"
CpAIRockPicker.SPEC_NAME = CpAIRockPicker.MOD_NAME .. CpAIRockPicker.NAME
CpAIRockPicker.KEY = "." .. CpAIRockPicker.MOD_NAME .. CpAIRockPicker.NAME

function CpAIRockPicker.initSpecialization()
    local schema = Vehicle.xmlSchemaSavegame
    local key = "vehicles.vehicle(?)" .. CpAIRockPicker.KEY
    CpJobParameters.registerXmlSchema(schema, key .. ".cpJob")
    CpJobParameters.registerXmlSchema(schema, key .. ".cpJobStartAtLastWp")
end

function CpAIRockPicker.prerequisitesPresent(specializations)
    return SpecializationUtil.hasSpecialization(CpAIWorker, specializations)
end

function CpAIRockPicker.register(typeManager, typeName, specializations)
    if CpAIRockPicker.prerequisitesPresent(specializations) then
        typeManager:addSpecialization(typeName, CpAIRockPicker.SPEC_NAME)
    end
end

function CpAIRockPicker.registerEventListeners(vehicleType)
    SpecializationUtil.registerEventListener(vehicleType, 'onLoad', CpAIRockPicker)
    SpecializationUtil.registerEventListener(vehicleType, 'onLoadFinished', CpAIRockPicker)
    SpecializationUtil.registerEventListener(vehicleType, 'onReadStream', CpAIRockPicker)
    SpecializationUtil.registerEventListener(vehicleType, 'onWriteStream', CpAIRockPicker)
end

function CpAIRockPicker.registerFunctions(vehicleType)
    SpecializationUtil.registerFunction(vehicleType, "getCanStartCpRockPicker", CpAIRockPicker.getCanStartCpRockPicker)
    SpecializationUtil.registerFunction(vehicleType, "getCpRockPickerJobParameters", CpAIRockPicker.getCpRockPickerJobParameters)
    SpecializationUtil.registerFunction(vehicleType, "getCpRockPickerJob", CpAIRockPicker.getCpRockPickerJob)
    SpecializationUtil.registerFunction(vehicleType, "applyCpRockPickerJobParameters", CpAIRockPicker.applyCpRockPickerJobParameters)
end

function CpAIRockPicker.registerOverwrittenFunctions(vehicleType)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, 'getCanStartCp', CpAIRockPicker.getCanStartCp)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, 'getCpStartableJob', CpAIRockPicker.getCpStartableJob)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, 'startCpAtFirstWp', CpAIRockPicker.startCpAtFirstWp)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, 'startCpAtLastWp', CpAIRockPicker.startCpAtLastWp)
end

------------------------------------------------------------------------------------------------------------------------
--- Event listeners
------------------------------------------------------------------------------------------------------------------------
function CpAIRockPicker:onLoad(savegame)
    --- Register the spec: spec_cpAIRockPicker
    self.spec_cpAIRockPicker = self["spec_" .. CpAIRockPicker.SPEC_NAME]
    local spec = self.spec_cpAIRockPicker
    --- This job is for starting the driving with a key bind or the mini gui.
    spec.cpJob = g_currentMission.aiJobTypeManager:createJob(AIJobType.ROCK_PICKER_CP)
    spec.cpJob:setVehicle(self, true)
    spec.cpJobStartAtLastWp = g_currentMission.aiJobTypeManager:createJob(AIJobType.ROCK_PICKER_CP)
    spec.cpJobStartAtLastWp:setVehicle(self, true)
end

--- Both jobs are loaded from this spec's own key (the bale finder loads the second one from the field
--- worker's key, CpAIBaleFinder.lua:80; not copied here).
function CpAIRockPicker:onLoadFinished(savegame)
    local spec = self.spec_cpAIRockPicker
    if savegame ~= nil then
        spec.cpJob:getCpJobParameters():loadFromXMLFile(savegame.xmlFile, savegame.key .. CpAIRockPicker.KEY .. ".cpJob")
        spec.cpJobStartAtLastWp:getCpJobParameters():loadFromXMLFile(savegame.xmlFile,
                savegame.key .. CpAIRockPicker.KEY .. ".cpJobStartAtLastWp")
    end
end

function CpAIRockPicker:saveToXMLFile(xmlFile, baseKey, usedModNames)
    local spec = self.spec_cpAIRockPicker
    spec.cpJob:getCpJobParameters():saveToXMLFile(xmlFile, baseKey .. ".cpJob")
    spec.cpJobStartAtLastWp:getCpJobParameters():saveToXMLFile(xmlFile, baseKey .. ".cpJobStartAtLastWp")
end

function CpAIRockPicker:onReadStream(streamId, connection)
    local spec = self.spec_cpAIRockPicker
    spec.cpJob:readStream(streamId, connection)
end

function CpAIRockPicker:onWriteStream(streamId, connection)
    local spec = self.spec_cpAIRockPicker
    spec.cpJob:writeStream(streamId, connection)
end

function CpAIRockPicker:getCpRockPickerJobParameters()
    local spec = self.spec_cpAIRockPicker
    return spec.cpJob:getCpJobParameters()
end

function CpAIRockPicker:getCpRockPickerJob()
    local spec = self.spec_cpAIRockPicker
    return spec.cpJob
end

function CpAIRockPicker:applyCpRockPickerJobParameters(job)
    local spec = self.spec_cpAIRockPicker
    spec.cpJob:getCpJobParameters():validateSettings()
    spec.cpJob:copyFrom(job)
end

--- A stone picker is attached.
function CpAIRockPicker:getCanStartCpRockPicker()
    return AIUtil.hasImplementWithSpecialization(self, StonePicker)
end

function CpAIRockPicker:getCanStartCp(superFunc)
    return superFunc(self) or self:getCanStartCpRockPicker() and not self:getIsCpCourseRecorderActive()
end

--- The rock picker job is only started when it is selected in the HUD: a stone picker never gets it by default.
function CpAIRockPicker:getCpStartableJob(superFunc, isStartedByHud)
    local spec = self.spec_cpAIRockPicker
    if isStartedByHud and self:cpIsHudRockPickerJobSelected() then
        return self:getCanStartCpRockPicker() and spec.cpJob
    end
    return superFunc(self, isStartedByHud)
end

--- The farm that starts the job from this client: the local player's, else the vehicle owner's.
function CpAIRockPicker.getStartFarmId(vehicle)
    local player = g_currentMission.playerSystem and g_currentMission.playerSystem:getLocalPlayer()
    if player ~= nil and player.farmId ~= nil and player.farmId ~= FarmManager.SPECTATOR_FARM_ID then
        return player.farmId
    end
    return vehicle:getOwnerFarmId()
end

local function startJob(vehicle, job)
    local farmId = CpAIRockPicker.getStartFarmId(vehicle)
    job:applyCurrentState(vehicle, g_currentMission, farmId, true)
    job:setValues()
    local success = job:validate(false)
    if success then
        g_client:getServerConnection():sendEvent(AIJobStartRequestEvent.new(job, farmId))
        return true
    end
end

--- Starts the rock picker (key bind, AutoDrive) when it is the job selected in the HUD.
function CpAIRockPicker:startCpAtFirstWp(superFunc)
    if self:cpIsHudRockPickerJobSelected() and self:getCanStartCpRockPicker() then
        return startJob(self, self.spec_cpAIRockPicker.cpJob)
    end
    return superFunc(self)
end

function CpAIRockPicker:startCpAtLastWp(superFunc)
    if self:cpIsHudRockPickerJobSelected() and self:getCanStartCpRockPicker() then
        return startJob(self, self.spec_cpAIRockPicker.cpJobStartAtLastWp)
    end
    return superFunc(self)
end
