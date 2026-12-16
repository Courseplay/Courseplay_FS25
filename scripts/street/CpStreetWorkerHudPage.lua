CpStreetWorkerHudPageElement={}
local mt=Class(CpStreetWorkerHudPageElement,CpHudPageElement)
function CpStreetWorkerHudPageElement.new(overlay,parent,customMt)
    return CpHudPageElement.new(overlay,parent,customMt or mt)
end
function CpStreetWorkerHudPageElement:setupElements(baseHud,vehicle,lines,wMargin,hMargin)
    self.editorAction={setNextItem=function() CpStreetNetworkEditor.openForVehicle(vehicle) end}
    self.editorButton=baseHud:addLineTextButton(self,5,CpBaseHud.defaultFontSize,self.editorAction)
    self.targetButton=baseHud:addLineTextButton(self,4,CpBaseHud.defaultFontSize,vehicle:getCpStreetWorkerJobParameters().target)
    self.hint=baseHud:addLineTextButton(self,2,CpBaseHud.defaultFontSize,{setNextItem=function() end})
end
function CpStreetWorkerHudPageElement:updateContent(vehicle,status)
    local parameters=vehicle:getCpStreetWorkerJobParameters()
    if self.revision~=g_cpStreetNetwork.revision and not vehicle:getIsAIActive() then
        parameters:validateSettings();self.revision=g_cpStreetNetwork.revision
    end
    self.editorButton:setTextDetails(g_i18n:getText('CP_street_editor'),'3D')
    self.editorButton:setDisabled(vehicle:getIsAIActive() or g_cpStreetNetwork:hasActiveDriver())
    self.targetButton:setTextDetails(parameters.target:getTitle(),parameters.target:getString())
    self.targetButton:setDisabled(vehicle:getIsAIActive())
    self.hint:setTextDetails(g_i18n:getText('CP_street_testHint'),'');self.hint:setDisabled(true)
end
