--- Rock picker Hud page: stone clusters and area left on the field, m2 (rock picker spec E10), and the share
--- cleared since the first scan.
---@class CpRockPickerHudPageElement : CpHudElement
CpRockPickerHudPageElement = {}
local CpRockPickerHudPageElement_mt = Class(CpRockPickerHudPageElement, CpHudPageElement)

function CpRockPickerHudPageElement.new(overlay, parentHudElement, customMt)
    local self = CpHudPageElement.new(overlay, parentHudElement, customMt or CpRockPickerHudPageElement_mt)
    return self
end

function CpRockPickerHudPageElement:setupElements(baseHud, vehicle, lines, wMargin, hMargin)
    local x, y = unpack(lines[4].left)
    self.rocksLeftLabel = CpTextHudElement.new(self, x, y, CpBaseHud.defaultFontSize)
    self.rocksLeftLabel:setTextDetails(g_i18n:getText("CP_rockPicker_rocksLeft"))

    x, y = unpack(lines[4].right)
    self.rocksLeftText = CpTextHudElement.new(self, x, y, CpBaseHud.defaultFontSize, RenderText.ALIGN_RIGHT)

    x, y = unpack(lines[5].left)
    self.clearedLabel = CpTextHudElement.new(self, x, y, CpBaseHud.defaultFontSize)
    self.clearedLabel:setTextDetails(g_i18n:getText("CP_rockPicker_cleared"))

    x, y = unpack(lines[5].right)
    self.clearedText = CpTextHudElement.new(self, x, y, CpBaseHud.defaultFontSize, RenderText.ALIGN_RIGHT)
end

function CpRockPickerHudPageElement:update(dt)
    CpRockPickerHudPageElement:superClass().update(self, dt)
end

---@param status CpStatus
function CpRockPickerHudPageElement:updateContent(vehicle, status)
    -- stone clusters and area left (the area in the bale counter slot of CpStatus), and the share cleared
    local rocksLeft, cleared = status:getRockPickerTexts()
    -- "Large rocks left:" when the job picks the large rocks only
    self.rocksLeftLabel:setTextDetails(g_i18n:getText(status:getRockPickerLabelKey()))
    self.rocksLeftText:setTextDetails(rocksLeft)
    self.clearedText:setTextDetails(cleared)
end
