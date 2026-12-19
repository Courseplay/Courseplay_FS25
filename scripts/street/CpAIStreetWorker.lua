--- This spec is only for overwriting giants function of the AIFieldWorker.
local modName = CpAIStreetWorker and CpAIStreetWorker.MOD_NAME -- for reload

---@class CpAIStreetWorker
CpAIStreetWorker = {}

CpAIStreetWorker.startText = g_i18n:getText("CP_street_job")

CpAIStreetWorker.MOD_NAME = g_currentModName or modName
CpAIStreetWorker.NAME = ".cpAIStreetWorker"
CpAIStreetWorker.SPEC_NAME = CpAIStreetWorker.MOD_NAME .. CpAIStreetWorker.NAME
CpAIStreetWorker.KEY = "."..CpAIStreetWorker.MOD_NAME..CpAIStreetWorker.NAME

function CpAIStreetWorker.initSpecialization()
    local schema = Vehicle.xmlSchemaSavegame
    local key = "vehicles.vehicle(?)" .. CpAIStreetWorker.KEY
    CpJobParameters.registerXmlSchema(schema, key..".cpJob")
end

function CpAIStreetWorker.prerequisitesPresent(specializations)
    return SpecializationUtil.hasSpecialization(CpAIWorker, specializations) 
end

function CpAIStreetWorker.register(typeManager,typeName,specializations)
	if CpAIStreetWorker.prerequisitesPresent(specializations) then
		typeManager:addSpecialization(typeName, CpAIStreetWorker.SPEC_NAME)
	end
end

function CpAIStreetWorker.registerEventListeners(vehicleType)
    SpecializationUtil.registerEventListener(vehicleType, 'onLoad', CpAIStreetWorker)
    SpecializationUtil.registerEventListener(vehicleType, 'onLoadFinished', CpAIStreetWorker)
    SpecializationUtil.registerEventListener(vehicleType, 'onReadStream', CpAIStreetWorker)
    SpecializationUtil.registerEventListener(vehicleType, 'onWriteStream', CpAIStreetWorker)
    SpecializationUtil.registerEventListener(vehicleType, 'onDraw', CpAIStreetWorker)
end

function CpAIStreetWorker.registerFunctions(vehicleType)
    SpecializationUtil.registerFunction(vehicleType, "getCanStartCpStreetWorker", CpAIStreetWorker.getCanStartCpStreetWorker)
    SpecializationUtil.registerFunction(vehicleType, "getCpStreetWorkerJobParameters", CpAIStreetWorker.getCpStreetWorkerJobParameters)
    
    SpecializationUtil.registerFunction(vehicleType, "applyCpStreetWorkerJobParameters", CpAIStreetWorker.applyCpStreetWorkerJobParameters)
    SpecializationUtil.registerFunction(vehicleType, "getCpStreetWorkerJob", CpAIStreetWorker.getCpStreetWorkerJob)
end

function CpAIStreetWorker.registerOverwrittenFunctions(vehicleType)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, 'getCanStartCp', CpAIStreetWorker.getCanStartCp)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, 'getCpStartableJob', CpAIStreetWorker.getCpStartableJob)
end

-- shortcut to access the spec
function CpAIStreetWorker.getSpec(self)
    return self["spec_" .. CpAIStreetWorker.SPEC_NAME]
end

------------------------------------------------------------------------------------------------------------------------
--- Event listeners
---------------------------------------------------------------------------------------------------------------------------
function CpAIStreetWorker:onLoad(savegame)
    local spec = CpAIStreetWorker.getSpec(self)
    --- This job is for starting the driving with a key bind or the mini gui.
    spec.cpJob = g_currentMission.aiJobTypeManager:createJob(AIJobType.STREET_WORKER_CP)
    spec.cpJob:setVehicle(self, true)
end


function CpAIStreetWorker:onLoadFinished(savegame)
    local spec = CpAIStreetWorker.getSpec(self)
    if savegame ~= nil then 
        spec.cpJob:loadFromXMLFile(savegame.xmlFile, savegame.key.. CpAIStreetWorker.KEY..".cpJob")
    end
end

function CpAIStreetWorker:saveToXMLFile(xmlFile, baseKey, usedModNames)
    local spec = CpAIStreetWorker.getSpec(self)
    spec.cpJob:saveToXMLFile(xmlFile, baseKey.. ".cpJob")
end

function CpAIStreetWorker:onReadStream(streamId, connection)
    local spec = CpAIStreetWorker.getSpec(self)
    spec.cpJob:readStream(streamId, connection)
end

function CpAIStreetWorker:onWriteStream(streamId, connection)
    local spec = CpAIStreetWorker.getSpec(self)
    spec.cpJob:writeStream(streamId, connection)
end

--- Is the bunker silo allowed?
function CpAIStreetWorker:getCanStartCpStreetWorker()
    return CpStreetNetwork.isAvailable()
end

function CpAIStreetWorker:getCanStartCp(superFunc)
    return superFunc(self) or self:getCanStartCpStreetWorker()
end

function CpAIStreetWorker:getCpStartableJob(superFunc,isStartedByHud)
    if isStartedByHud and self:cpIsHudStreetJobSelected() then
        return self:getCanStartCpStreetWorker() and CpAIStreetWorker.getSpec(self).cpJob or nil
    end
    return superFunc(self,isStartedByHud)
end

function CpAIStreetWorker:getCpStreetWorkerJobParameters()
    local spec = CpAIStreetWorker.getSpec(self)
    return spec.cpJob:getCpJobParameters()
end

function CpAIStreetWorker:applyCpStreetWorkerJobParameters(job)
    local spec = CpAIStreetWorker.getSpec(self)
    spec.cpJob:getCpJobParameters():validateSettings()
    spec.cpJob:copyFrom(job)
end

function CpAIStreetWorker:getCpStreetWorkerJob()
    local spec = CpAIStreetWorker.getSpec(self)
    return spec.cpJob
end



function CpAIStreetWorker:onDraw()
    if not CpStreetNetwork.isAvailable() or not self:getIsEntered() or g_gui:getIsGuiVisible() then return end
    local strategy=self:getCpDriveStrategy()
    local failed=self.cpStreetRoutePreview and self.cpStreetRoutePreview.failed
    local unloaderTrip=strategy and strategy.routeRequest and strategy.routeRequest.unloaderTransfer
    if not failed and ((not self:cpIsHudStreetJobSelected() and not unloaderTrip) or (strategy and not strategy:is_a(AIDriveStrategyStreet))) then return end
    CpStreetDiagnostics.draw(self,strategy)
end
