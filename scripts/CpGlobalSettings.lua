--- TODO: implement saving/loading

CpGlobalSettings = CpObject()
CpGlobalSettings.KEY = "GlobalSettings.GlobalSetting"

function CpGlobalSettings:init()
	self:loadSettingsSetup()
    g_messageCenter:subscribe(MessageType.SETTING_CHANGED[GameSettings.SETTING.USE_MILES], self.onUnitChanged, self)
    g_messageCenter:subscribe(MessageType.SETTING_CHANGED[GameSettings.SETTING.USE_ACRE], self.onUnitChanged, self)
    g_messageCenter:subscribe(MessageType.CP_DISTANCE_UNIT_CHANGED, self.onUnitChanged, self)

    self:registerConsoleCommands()
end

function CpGlobalSettings:registerXmlSchema(schema,baseKey)
    CpSettingsUtil.registerXmlSchema(schema, baseKey..CpGlobalSettings.KEY.."(?)")
end

--- Loads settings setup form an xmlFile.
function CpGlobalSettings:loadSettingsSetup()
    MessageType.CP_DISTANCE_UNIT_CHANGED = nextMessageTypeId()

    local filePath = Utils.getFilename("config/GlobalSettingsSetup.xml", g_Courseplay.BASE_DIRECTORY)
    CpSettingsUtil.loadSettingsFromSetup(self,filePath)
end

function CpGlobalSettings:loadFromXMLFile(xmlFile, baseKey)
    CpSettingsUtil.loadFromXmlFile(self, xmlFile, 
    baseKey .. CpGlobalSettings.KEY, nil)
    self:onDistanceUnitChanged()
end

function CpGlobalSettings:saveToXMLFile(xmlFile,baseKey)
    CpSettingsUtil.saveToXmlFile(self.settings, xmlFile, baseKey .. CpGlobalSettings.KEY, 
        nil, function (setting)
            return not setting:getIsUserSetting()
        end)
end

function CpGlobalSettings:saveUserSettingsToXmlFile(xmlFile,baseKey)
    CpSettingsUtil.saveToXmlFile(self.settings, xmlFile, baseKey .. CpGlobalSettings.KEY, 
        nil, function (setting)
            return setting:getIsUserSetting()
        end)
end

function CpGlobalSettings:getSettings()
    return self
end

function CpGlobalSettings:getSettingsTable()
    return self.settings
end

function CpGlobalSettings:getSettingSetup()
	return self.settingsBySubTitle,self.pageTitle
end

--- Callback raised by a setting.
---@param callbackStr string function to be executed.
---@param setting AIParameterSettingList setting that raised the callback.
function CpGlobalSettings:raiseCallback(callbackStr, setting, ...)
    if self[callbackStr] then 
        self[callbackStr](self, setting, ...)
    end
end

function CpGlobalSettings:raiseDirtyFlag(setting)
    GlobalSettingsEvent.sendEvent(setting)
end

function CpGlobalSettings:onCpUserSettingChanged()
    g_Courseplay:saveUserSettings()
end

function CpGlobalSettings:onHudSelectionChanged()
    local vehicle = CpUtil.getCurrentVehicle()
    if vehicle then 
        self:debug("reset action events for %s",vehicle:getName())
    --    g_inputBinding:setShowMouseCursor(false)
        CpGuiUtil.setCameraRotation(vehicle, true, vehicle.spec_cpHud.savedCameraRotatableInfo)
        vehicle:requestActionEventUpdate()
    end
end

function CpGlobalSettings:onActionEventTextVisibilityChanged()
    local vehicle = g_localPlayer and CpUtil.getCurrentVehicle()
    if vehicle then 
        vehicle:requestActionEventUpdate()
    end
    CpDebug:updateActionEventTextVisibility()
end

function CpGlobalSettings:onDistanceUnitChanged()
    g_messageCenter:publish(MessageType.CP_DISTANCE_UNIT_CHANGED)
end

function CpGlobalSettings:onUnitChanged()
    for i,setting in ipairs(self.settings) do 
        setting:validateTexts()
    end
end

function CpGlobalSettings:debug(str,...)
    CpUtil.debugFormat(CpDebug.DBG_HUD,"Global settings: "..str,...)    
end

---------------------------------------------
--- Console Commands
---------------------------------------------

function CpGlobalSettings:registerConsoleCommands()
    g_consoleCommands:registerConsoleCommand("cpSettingsPrintGlobal",
        "Prints the global settings or a given setting", 
        "consoleCommandPrintSetting", self)
end

--- Either prints all settings or a desired setting by the name or index in the setting table.
---@param name any
function CpGlobalSettings:consoleCommandPrintSetting(name)
    if name == nil then 
        CpUtil.info("%d Global settings printed", tostring(self.settings))
        return
    end
    local num = tonumber(name)
    if num then 
        CpUtil.info(tostring(self.settings[num]))
        return
    end
    CpUtil.info(tostring(self[name]))
end

function CpGlobalSettings:onLibraryFilterChanged()
    CpSavegameLibrary.metadata={}
    if g_Courseplay.courseStorage then g_Courseplay.courseStorage:refresh()end
    if g_customFieldManager and g_customFieldManager.fields then g_customFieldManager:updateLibraryVisibility()end
end

CpSavegameLibrary={metadata={}}

function CpSavegameLibrary.registerSchema(schema,root)
    schema:register(XMLValueType.STRING,root..'#savegameId','CP savegame/server identity')
    schema:register(XMLValueType.STRING,root..'#savegameName','Originating savegame name')
    schema:register(XMLValueType.INT,root..'#savegameSlot','Originating server/SP savegame slot')
end

--- Filtering reads metadata without loading courses or custom field objects.
--- XMLFile:getValue needs an explicit schema even for an optional attribute.
--- Keep this separate from the full content schemas and reuse it across files.
function CpSavegameLibrary.getMetadataSchema()
    if not CpSavegameLibrary.metadataSchema then
        local schema = XMLSchema.new('cpLibraryMetadata')
        CpSavegameLibrary.registerSchema(schema, 'Courses')
        CpSavegameLibrary.registerSchema(schema, 'customField')
        CpSavegameLibrary.metadataSchema = schema
    end
    return CpSavegameLibrary.metadataSchema
end

function CpSavegameLibrary.isVisible(id,kind)
    local cp=g_Courseplay
    local setting=cp and cp.globalSettings and cp.globalSettings[kind=='fields' and 'savedFieldScope' or 'savedCourseScope']
    if not setting or setting:getValue()==0 then return true end
    return type(id)=='string' and id~='' and cp.librarySavegameId~=nil and id==cp.librarySavegameId
end

function CpSavegameLibrary.kindForPath(path)
    local cp=g_Courseplay
    if not cp then return nil end
    local function normal(p)return (p or ''):gsub('\\','/'):lower()end
    path=normal(path)
    if cp.courseDir and path:sub(1,#normal(cp.courseDir)+1)==normal(cp.courseDir)..'/'then return 'courses','Courses'end
    if cp.customFieldDir and path:sub(1,#normal(cp.customFieldDir)+1)==normal(cp.customFieldDir)..'/'then return 'fields','customField'end
end

function CpSavegameLibrary.fileVisible(file)
    local path=file:getFullPath()
    local kind,root=CpSavegameLibrary.kindForPath(path)
    if not kind or CpSavegameLibrary.isVisible(nil,kind)then return true end
    local cached=CpSavegameLibrary.metadata[path]
    if not cached then
        local xml=XMLFile.load('cpLibraryMetadata',path,CpSavegameLibrary.getMetadataSchema())
        cached={id=xml and xml:getValue(root..'#savegameId') or false}
        if xml then xml:delete()end
        CpSavegameLibrary.metadata[path]=cached
    end
    return CpSavegameLibrary.isVisible(cached.id,kind)
end

function CpSavegameLibrary.stamp(xml,root)
    if root~='Courses' and root~='customField' then return true end
    local cp=g_Courseplay
    if not cp.librarySavegameId and g_server and cp.initializeLibrarySavegameId then
        cp:initializeLibrarySavegameId()
        if cp.librarySavegameId and CpSavegameLibrary.broadcastContext then CpSavegameLibrary.broadcastContext()end
    end
    if not cp.librarySavegameId or cp.librarySavegameId=='' then
        CpUtil.info('CP library: save postponed, server savegame identity not synchronized yet')
        return false
    end
    xml:setValue(root..'#savegameId',cp.librarySavegameId)
    xml:setValue(root..'#savegameName',cp.librarySavegameName or '')
    xml:setValue(root..'#savegameSlot',cp.librarySavegameSlot or 0)
    return true
end
