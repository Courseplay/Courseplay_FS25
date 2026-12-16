--[[
	This frame is a page for all global settings in the in game menu.
	All the layout, gui elements are cloned from the general settings page of the in game menu.
]]--

CpGlobalSettingsFrame = {
	CATEGRORIES = {
		BASIC_SETTINGS = 1,
		USER_SETTINGS = 2
	},
	CATEGRORY_TEXTS = {
		"CP_global_setting_subTitle_general",
		"CP_global_setting_subTitle_userSettings"
	}
}
CpGlobalSettingsFrame.NUM_CATEGORIES = #CpGlobalSettingsFrame.CATEGRORY_TEXTS

local CpGlobalSettingsFrame_mt = Class(CpGlobalSettingsFrame, TabbedMenuFrameElement)

function CpGlobalSettingsFrame.new(target, custom_mt)
	local self = TabbedMenuFrameElement.new(target, custom_mt or CpGlobalSettingsFrame_mt)
	self.subCategoryPages = {}
	self.subCategoryTabs = {}
	self.wasOpened = false
	return self
end

function CpGlobalSettingsFrame.setupGui()
	local globalSettingsFrame = CpGlobalSettingsFrame.new()
	g_gui:loadGui(Utils.getFilename("config/gui/pages/GlobalSettingsFrame.xml", Courseplay.BASE_DIRECTORY),
	 			 "CpGlobalSettingsFrame", globalSettingsFrame, true)
end

function CpGlobalSettingsFrame.createFromExistingGui(gui, guiName)
	local newGui = CpGlobalSettingsFrame.new(nil, nil)

	g_gui.frames[gui.name].target:delete()
	g_gui.frames[gui.name]:delete()
	g_gui:loadGui(gui.xmlFilename, guiName, newGui, true)

	return newGui
end

function CpGlobalSettingsFrame.registerXmlSchema(xmlSchema, xmlKey)
	
end

function CpGlobalSettingsFrame:loadFromXMLFile(xmlFile, baseKey)
   
end

function CpGlobalSettingsFrame:saveToXMLFile(xmlFile, baseKey)
   
end

function CpGlobalSettingsFrame:initialize(menu)
    self.cpMenu=menu
	self.booleanPrefab:unlinkElement()
	FocusManager:removeElement(self.booleanPrefab)
	self.multiTextPrefab:unlinkElement()
	FocusManager:removeElement(self.multiTextPrefab)
	self.sectionHeaderPrefab:unlinkElement()
	FocusManager:removeElement(self.sectionHeaderPrefab)
	self.selectorPrefab:unlinkElement()
	FocusManager:removeElement(self.selectorPrefab)
	self.containerPrefab:unlinkElement()
	FocusManager:removeElement(self.containerPrefab)
	for key = 1, CpGlobalSettingsFrame.NUM_CATEGORIES do 
		self.subCategoryPaging:addText(tostring(key))
		self.subCategoryTabs[key] = self.selectorPrefab:clone(self.subCategoryBox)
		FocusManager:loadElementFromCustomValues(self.subCategoryTabs[key])
		self.subCategoryTabs[key]:setText(g_i18n:getText(self.CATEGRORY_TEXTS[key]))
		self.subCategoryTabs[key]:getDescendantByName("background"):setSize(
			self.subCategoryTabs[key].size[1], self.subCategoryTabs[key].size[2])
		self.subCategoryTabs[key].onClickCallback = function ()
			self:updateSubCategoryPages(key)
		end
		self.subCategoryPages[key] = self.containerPrefab:clone(self)
		local layout = self.subCategoryPages[key]:getDescendantByName("layout")
		layout.scrollDirection = "vertical"
		FocusManager:loadElementFromCustomValues(self.subCategoryPages[key])
	end
	self.subCategoryBox:invalidateLayout()
	self.subCategoryPaging:setSize(self.subCategoryBox.maxFlowSize + 140 * g_pixelSizeScaledX)
	local _, pageTitle = g_Courseplay.globalSettings:getSettingSetup()
	self.categoryHeaderText:setText(g_i18n:getText(pageTitle))
end

function CpGlobalSettingsFrame:delete()
	self.booleanPrefab:delete()
	self.multiTextPrefab:delete()
	self.sectionHeaderPrefab:delete()
	self.selectorPrefab:delete()
	self.containerPrefab:delete()
	CpGlobalSettingsFrame:superClass().delete(self)
end

function CpGlobalSettingsFrame:onFrameOpen()
    self.streetImportFrameOpen=true
	CpGlobalSettingsFrame:superClass().onFrameOpen(self)
	if not self.wasOpened then 
		self.wasOpened = true
		local settings = g_Courseplay.globalSettings:getSettings()
		local settingsBySubTitle = g_Courseplay.globalSettings:getSettingSetup()
		local ix = 1
		for _, data in pairs(settingsBySubTitle) do 
			local layout = self.subCategoryPages[ix]:getDescendantByName("layout")
			CpSettingsUtil.generateAndBindGuiElements(data, layout, 
				self.multiTextPrefab, self.booleanPrefab, settings)
			CpSettingsUtil.updateGuiElementsBoundToSettings(layout)
			if ix >= 2 then 
				break 
			end
			ix = ix + 1
		end
	end
	self:updateSubCategoryPages(self.CATEGRORIES.BASIC_SETTINGS)
end

function CpGlobalSettingsFrame:onClickCpMultiTextOption(_, guiElement)
	CpSettingsUtil.updateGuiElementsBoundToSettings(guiElement.parent.parent)
end

function CpGlobalSettingsFrame:updateSubCategoryPages(state)
    self.activeSubCategory=state
	for i, _ in ipairs(self.subCategoryPages) do
		self.subCategoryPages[i]:setVisible(false)
		self.subCategoryTabs[i]:setSelected(false)
	end
	self.subCategoryPages[state]:setVisible(true)
	self.subCategoryTabs[state]:setSelected(true)
	local layout = self.subCategoryPages[state]:getDescendantByName("layout")
	CpSettingsUtil.updateGuiElementsBoundToSettings(layout)
	self.settingsSlider:setDataElement(layout)
	FocusManager:setFocus(layout)
    self:updateStreetImportButton()
end

--- A map-wide action belongs in global settings, not among drawing tools.
--- Use the native menu-button API so mouse, keyboard and controller share the
--- same callback/disabled state (and the default Back/page actions stay intact).
function CpGlobalSettingsFrame:getStreetImportButtonState()
    local network=g_cpStreetNetwork
    local editorOpen=CpStreetNetworkEditor.screen and CpStreetNetworkEditor.screen.isOpen
    local imported=network and network.splineImportDone==true
    local enabled=CpStreetNetwork.isAvailable() and network~=nil and not imported and
        not editorOpen and not network:hasActiveDriver()
    return enabled,imported
end
function CpGlobalSettingsFrame:updateStreetImportButton()
    if not self.cpMenu then return end
    local enabled,imported=self:getStreetImportButtonState()
    local basic=self.activeSubCategory==self.CATEGRORIES.BASIC_SETTINGS
    local state=tostring(enabled)..':'..tostring(imported)..':'..tostring(basic)
    if state==self.streetImportButtonState then return end
    self.streetImportButtonState=state
    local buttons=table.clone(self.cpMenu.defaultMenuButtonInfo)
    if basic then
        buttons[#buttons+1]={inputAction=InputAction.MENU_EXTRA_1,
            text=g_i18n:getText(imported and 'CP_street_importButtonDone' or 'CP_street_importButton'),
            disabled=not enabled,showWhenPaused=true,
            callback=function() self:onClickImportStreetNetwork() end}
    end
    self:setMenuButtonInfo(buttons)
    self:setMenuButtonInfoDirty()
end
function CpGlobalSettingsFrame:onClickImportStreetNetwork()
    local enabled=self:getStreetImportButtonState()
    if not enabled then return end
    local draft=g_cpStreetNetwork:copy()
    local aiSystem=g_currentMission.aiSystem
    local splines=aiSystem and aiSystem.getRoadSplines and aiSystem:getRoadSplines()
    local success,errorKey,stats=CpStreetSplineImporter.import(draft,splines)
    if success then
        if g_cpStreetNetwork:apply(draft) then
            InfoDialog.show(string.format(g_i18n:getText('CP_street_importGlobalResult'),stats.splines,stats.points,stats.skipped))
        else InfoDialog.show(g_i18n:getText('CP_street_invalid')) end
    else InfoDialog.show(g_i18n:getText(errorKey)) end
    self:updateStreetImportButton()
end
function CpGlobalSettingsFrame:update(dt)
    CpGlobalSettingsFrame:superClass().update(self,dt)
    if self.streetImportFrameOpen then self:updateStreetImportButton() end
end
function CpGlobalSettingsFrame:onFrameClose()
    self.streetImportFrameOpen=false
    CpGlobalSettingsFrame:superClass().onFrameClose(self)
end
