--- CombineUnloader Hud page
---@class CpCombineUnloaderHudPageElement : CpHudPageElement
CpCombineUnloaderHudPageElement = {
    copyCache = nil
}
local CpCombineUnloaderHudPageElement_mt = Class(CpCombineUnloaderHudPageElement, CpHudPageElement)

function CpCombineUnloaderHudPageElement.new(overlay, parentHudElement, customMt)
    ---@class CpCombineUnloaderHudPageElement : CpHudPageElement
    ---@field copyButton CpHudButtonElement
    ---@field pasteButton CpHudButtonElement
    ---@field clearCacheBtn CpHudButtonElement
    ---@field copyCacheText CpTextHudElement
    local self = CpHudPageElement.new(overlay, parentHudElement, customMt or CpCombineUnloaderHudPageElement_mt)
    return self
end

function CpCombineUnloaderHudPageElement:setupElements(baseHud, vehicle, lines, wMargin, hMargin)

    --- Tool offset x
    self.combineOffsetXBtn = baseHud:addLineTextButtonWithIncrementalButtons(self, 3, CpBaseHud.defaultFontSize, 
        vehicle:getCpSettings().combineOffsetX)

    --- Tool offset z
    self.combineOffsetZBtn = baseHud:addLineTextButtonWithIncrementalButtons(self, 2, CpBaseHud.defaultFontSize, 
        vehicle:getCpSettings().combineOffsetZ)

    --- Full threshold 
    self.fullThresholdBtn = baseHud:addLineTextButtonWithIncrementalButtons(self, 4, CpBaseHud.defaultFontSize, 
        vehicle:getCpSettings().fullThreshold)              

    --- Unloading combine or silo loader ?
    self.unloadModeBtn = baseHud:addLineTextButton(self, 5, CpBaseHud.defaultFontSize, 
        vehicle:getCpCombineUnloaderJobParameters().unloadTarget)

    -- Reserve icon space on the existing unload-mode row. Do not use another
    -- HUD line: the header and copy/paste area already occupy those positions.
    local iconWidth,iconHeight=getNormalizedScreenValues(22,22)
    local iconX,iconY=unpack(lines[5].right)
    self.streetValueX=iconX-iconWidth-wMargin/3
    self.streetFullValueX=iconX
    self.streetValueY=iconY
    self.streetUnloadButton=CpHudButtonElement.new(CpGuiUtil.createOverlayFromSlice(
        'cpUi.navigation',{iconWidth,iconHeight},CpBaseHud.WHITE_COLOR,CpBaseHud.alignments.bottomRight),self)
    self.streetUnloadButton:setPosition(iconX,iconY-hMargin/8)
    self.streetUnloadButton:setCallback('onClickPrimary',self,function(page) page:showStreetUnloadTargets(vehicle) end)

    --- Drive now button
    local width, height = getNormalizedScreenValues(22, 22)
    local driveNowBtnWidth, height = getNormalizedScreenValues(26, 30)
    local driveNowOverlay = CpGuiUtil.createOverlayFromSlice(
        "cpUi.skip", 
        {driveNowBtnWidth, height},
        CpBaseHud.OFF_COLOR,
        CpBaseHud.alignments.bottomRight)

    self.driveNowBtn = CpHudButtonElement.new(driveNowOverlay, self)
    local x, y = unpack(lines[8].right)
    y = y - hMargin/4
    local driveNowBtnX = x - 2*width - wMargin/2 - wMargin/8
    self.driveNowBtn:setPosition(driveNowBtnX, y)
    self.driveNowBtn:setCallback("onClickPrimary", vehicle, function (vehicle)
        vehicle:startCpCombineUnloaderUnloading()
    end)

    CpGuiUtil.addCopyAndPasteButtons(self, baseHud, 
        vehicle, lines, wMargin, hMargin, 1)

    self.copyButton:setCallback("onClickPrimary", vehicle, function (vehicle)
        if not CpBaseHud.getCopyPasteVehicle() and vehicle.getCpCombineUnloaderJob then 
            CpBaseHud.copyPasteCache.combineUnloaderVehicle = vehicle
            CpBaseHud.copyPasteCache.hasVehicle = true
        end
    end)


    self.pasteButton:setCallback("onClickPrimary", vehicle, function (vehicle)
        local copyCacheVehicle = CpBaseHud.getCopyPasteVehicle()
        if copyCacheVehicle and not vehicle:getIsCpActive() then 
            if CpBaseHud.copyPasteCache.combineUnloaderVehicle then 
                vehicle:applyCpCombineUnloaderJobParameters(copyCacheVehicle:getCpCombineUnloaderJob())
            else 
                local parameters = copyCacheVehicle:getCpSiloLoaderWorkerJobParameters()
                vehicle:getCpCombineUnloaderJobParameters().fieldUnloadPosition:copy(parameters.loadPosition)
            end
        end
    end)

    self.clearCacheBtn:setCallback("onClickPrimary", vehicle, function (vehicle)
        CpBaseHud.clearCopyPasteCache()
    end)
end

function CpCombineUnloaderHudPageElement:update(dt)
	CpCombineUnloaderHudPageElement:superClass().update(self, dt)
end

function CpCombineUnloaderHudPageElement:updateContent(vehicle, status)

    local combineOffsetX = vehicle:getCpSettings().combineOffsetX
    self.combineOffsetXBtn:setTextDetails(combineOffsetX:getTitle(), combineOffsetX:getString())
    self.combineOffsetXBtn:setDisabled(combineOffsetX:getIsDisabled())

    local combineOffsetZ = vehicle:getCpSettings().combineOffsetZ
    self.combineOffsetZBtn:setTextDetails(combineOffsetZ:getTitle(), combineOffsetZ:getString())
    self.combineOffsetZBtn:setDisabled(combineOffsetZ:getIsDisabled())

    local fullThreshold = vehicle:getCpSettings().fullThreshold
    self.fullThresholdBtn:setTextDetails(fullThreshold:getTitle(), fullThreshold:getString())
    self.fullThresholdBtn:setDisabled(fullThreshold:getIsDisabled())

    self.unloadModeBtn:setDisabled(vehicle:getIsCpActive())
    local unloadModeSetting = vehicle:getCpCombineUnloaderJobParameters().unloadTarget
    self.unloadModeBtn:setTextDetails(unloadModeSetting:getTitle(), unloadModeSetting:getString())

    local fillLevelPercentage = FillLevelUtil.getTotalTrailerFillLevelPercentage(vehicle)
    local streetTarget=vehicle:getCpCombineUnloaderJobParameters().streetUnloadTarget
    local streetVisible=CpStreetNetwork.isAvailable()
    self.streetUnloadButton:setVisible(streetVisible)
    self.streetUnloadButton:setDisabled(vehicle:getIsAIActive() or streetTarget:getIsDisabled())
    local color=self.streetUnloadButton:getIsHovered() and CpTextHudElement.highlightedColor or
        (streetTarget:getValue()>0 and CpBaseHud.ON_COLOR or CpBaseHud.WHITE_COLOR)
    self.streetUnloadButton:setColor(unpack(color))
    self.streetTooltip=streetTarget:getTitle()..': '..streetTarget:getString()
    local textX=streetVisible and self.streetValueX or self.streetFullValueX
    self.unloadModeBtn.textElement:setPosition(textX,self.streetValueY)
    if fillLevelPercentage > 0.01 then 
        self.driveNowBtn:setColor(unpack(CpBaseHud.SEMI_ON_COLOR))    
    else
        self.driveNowBtn:setColor(unpack(CpBaseHud.OFF_COLOR))
    end
    local strategy=vehicle:getCpDriveStrategy()
    local canDriveNow=vehicle:getIsCpActive() and strategy and strategy.requestDriveUnloadNow~=nil
    self.driveNowBtn:setDisabled(not canDriveNow)
    self.driveNowBtn:setVisible(canDriveNow==true)

    --- Update copy and paste buttons
    self:updateCopyButtons(vehicle)

end

function CpCombineUnloaderHudPageElement:showStreetUnloadTargets(vehicle)
    if not CpStreetNetwork.isAvailable() or vehicle:getIsAIActive() or g_gui:getIsDialogVisible() then return end
    local setting=vehicle:getCpCombineUnloaderJobParameters().streetUnloadTarget
    setting:refresh()
    if setting:getIsDisabled() then return end
    local values,texts={},{}
    -- The native dialog starts at its first option. Pin the saved destination
    -- there and keep an explicit ID mapping, so opening/confirming never
    -- suggests clearing an existing destination or applies a list index as ID.
    local selected=setting:getValue()
    for i,value in ipairs(setting.values) do
        if value==selected then values[1]=value;texts[1]=setting.texts[i];break end
    end
    for i,value in ipairs(setting.values) do
        if value~=selected then values[#values+1]=value;texts[#texts+1]=setting.texts[i] end
    end
    OptionDialog.show(function(index)
        if not index or index<=0 or not values[index] or vehicle.isDeleted or vehicle:getIsAIActive() or not CpStreetNetwork.isAvailable() then return end
        local current=vehicle:getCpCombineUnloaderJobParameters().streetUnloadTarget
        if current:getIsDisabled() then return end
        local id=values[index];local node=g_cpStreetNetwork and g_cpStreetNetwork.nodes[id]
        if id==0 or (node and node.name) then current:refresh();current:setValue(id) end
    end,setting:getTitle(),setting:getString(),texts)
end

function CpCombineUnloaderHudPageElement:draw(...)
    CpCombineUnloaderHudPageElement:superClass().draw(self,...)
    if not self.visible or not self.streetUnloadButton or not self.streetUnloadButton.visible or
        not self.streetUnloadButton:getIsHovered() or not self.streetTooltip then return end
    local size=self:scalePixelToScreenHeight(CpBaseHud.defaultFontSize)
    self.streetTooltipOverlay=self.streetTooltipOverlay or CpGuiUtil.createOverlay({1,1},
        {g_baseUIFilename,g_colorBgUVs},CpBaseHud.DARK_BACKGROUND_COLOR,CpBaseHud.alignments.bottomLeft)
    setTextBold(false);setTextAlignment(RenderText.ALIGN_LEFT)
    local width=math.min(0.36,getTextWidth(size,self.streetTooltip)+0.016)
    local height=size*2.7
    local x,y=self.streetUnloadButton:getPosition()
    x=math.max(0.005,math.min(0.995-width,x-width))
    y=math.max(0.005,math.min(0.995-height,y+size*1.5))
    self.streetTooltipOverlay:setPosition(x,y);self.streetTooltipOverlay:setDimension(width,height)
    self.streetTooltipOverlay:render()
    setTextWrapWidth(width-0.016);setTextLineBounds(0,2);setTextColor(1,1,1,1)
    renderText(x+0.008,y+height-size*1.2,size,self.streetTooltip)
    setTextWrapWidth(0);setTextAlignment(RenderText.ALIGN_LEFT);setTextColor(1,1,1,1)
end

function CpCombineUnloaderHudPageElement:delete()
    if self.streetTooltipOverlay then self.streetTooltipOverlay:delete();self.streetTooltipOverlay=nil end
    CpCombineUnloaderHudPageElement:superClass().delete(self)
end

--- Updates the copy, paste and clear buttons.
function CpCombineUnloaderHudPageElement:updateCopyButtons(vehicle)
    local copyCacheVehicle = CpBaseHud.getCopyPasteVehicle()
    if copyCacheVehicle then 
        self.clearCacheBtn:setVisible(true)
        self.pasteButton:setVisible(true)
        self.copyButton:setVisible(false)
        local fieldNum = CpFieldUtil.getFieldNumUnderVehicle(copyCacheVehicle)
        local text = CpUtil.getName(copyCacheVehicle)
        if fieldNum then 
            text = string.format("%s(%s)", text, fieldNum)
        end
        self.copyCacheText:setTextDetails(text)
        self.copyCacheText:setTextColorChannels(unpack(CpBaseHud.OFF_COLOR))
        self.pasteButton:setColor(unpack(CpBaseHud.OFF_COLOR))
        self.pasteButton:setDisabled(true)
        if copyCacheVehicle == vehicle or vehicle:getIsCpActive() then 
            --- Paste disabled
            return
        end

        local arePositionEqual
        if CpBaseHud.copyPasteCache.combineUnloaderVehicle then 
            arePositionEqual = self:arePositionEqual(vehicle:getCpCombineUnloaderJobParameters(), 
                copyCacheVehicle:getCpCombineUnloaderJobParameters())
        else
            local loadPosition = copyCacheVehicle:getCpSiloLoaderWorkerJobParameters().loadPosition
            local unloadPosition = vehicle:getCpCombineUnloaderJobParameters().fieldUnloadPosition
            arePositionEqual = unloadPosition:isAlmostEqualTo(loadPosition)
        end
        if arePositionEqual then 
            --- Paste disabled
            return
        end
        self.copyCacheText:setTextColorChannels(unpack(CpBaseHud.WHITE_COLOR))
        self.pasteButton:setColor(unpack(CpBaseHud.ON_COLOR))
        self.pasteButton:setDisabled(false)

    else
        self.copyCacheText:setTextDetails("")
        self.clearCacheBtn:setVisible(false)
        self.pasteButton:setVisible(false)
        self.copyButton:setVisible(true)
    end
end

function CpCombineUnloaderHudPageElement:arePositionEqual(parameters, otherParameters)
    local target=parameters.streetUnloadTarget and parameters.streetUnloadTarget:getValue() or 0
    local otherTarget=otherParameters.streetUnloadTarget and otherParameters.streetUnloadTarget:getValue() or 0
    if target~=otherTarget then return false end
    if not parameters.fieldUnloadPosition:isAlmostEqualTo(otherParameters.fieldUnloadPosition) then 
        return false
    end 
    if not parameters.startPosition:isAlmostEqualTo(otherParameters.startPosition) then 
        return false
    end
    if not parameters.fieldPosition:isAlmostEqualTo(otherParameters.fieldPosition) then 
        return false
    end
    return true 
end

