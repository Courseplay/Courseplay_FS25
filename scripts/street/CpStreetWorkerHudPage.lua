CpStreetWorkerHudPageElement={}
local mt=Class(CpStreetWorkerHudPageElement,CpHudPageElement)
function CpStreetWorkerHudPageElement.new(overlay,parent,customMt)
    return CpHudPageElement.new(overlay,parent,customMt or mt)
end
function CpStreetWorkerHudPageElement:setupElements(baseHud,vehicle,lines,wMargin,hMargin)
    local parameters=vehicle:getCpStreetWorkerJobParameters()
    local function button(line,setting,targets)
        return baseHud:addLineTextButton(self,line,CpBaseHud.defaultFontSize,
            {setNextItem=function() CpStreetDestinationMenu.show(vehicle,setting) end})
    end
    self.editorButton=baseHud:addLineTextButton(self,5,CpBaseHud.defaultFontSize,
        {setNextItem=function() CpStreetNetworkEditor.openForVehicle(vehicle) end})
    self.modeButton=button(4,parameters.mode)
    self.loadButton=button(3,parameters.loadTarget,true)
    self.targetButton=button(2,parameters.target,true)
    self.cargoButton=button(1,parameters.cargo)
    self.loadButton:setCallback({callbackStr='onClickPrimary',class=vehicle,
        func=function() CpStreetTransportDialog.show(vehicle,false) end},nil)
end
function CpStreetWorkerHudPageElement:updateContent(vehicle,status)
    local parameters=vehicle:getCpStreetWorkerJobParameters()
    if self.revision~=g_cpStreetNetwork.revision and not vehicle:getIsAIActive() then
        parameters:validateSettings();self.revision=g_cpStreetNetwork.revision
    end
    local active=vehicle:getIsAIActive();local transport=parameters.mode:getValue()>1
    self.editorButton:setTextDetails(g_i18n:getText('CP_street_editor'),'3D')
    self.editorButton:setDisabled(active or g_cpStreetNetwork:hasActiveDriver())
    for _,pair in ipairs({{self.modeButton,parameters.mode},{self.loadButton,parameters.loadTarget},
        {self.targetButton,parameters.target},{self.cargoButton,parameters.cargo}}) do
        pair[1]:setTextDetails(pair[2]:getTitle(),pair[2]:getString());pair[1]:setDisabled(active)
    end
    self.loadButton:setVisible(transport and parameters.mode:getValue()~=4);self.cargoButton:setVisible(transport and parameters.mode:getValue()~=4)
    if transport then
        self.loadButton:setTextDetails(parameters.loadMethod:getString(),parameters.loadTarget:getString())
        self.targetButton:setTextDetails(g_i18n:getText('CP_street_unloadTarget'),parameters.target:getString())
        local entries=parameters:getCargoEntries()
        if #entries>0 then
            local slot=entries[1].slot
            local text=parameters[slot==1 and 'cargo' or 'cargo'..slot]:getString()
            if #entries>1 then text=text..' + '..(#entries-1) end
            self.cargoButton:setTextDetails(parameters.cargo:getTitle(),text)
        end
    end
end
