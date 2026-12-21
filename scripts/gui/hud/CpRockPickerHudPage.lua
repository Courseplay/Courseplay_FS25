--- Rock picker Hud page: rocks left on the field, m2 (rock picker spec E10).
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
end

function CpRockPickerHudPageElement:update(dt)
    CpRockPickerHudPageElement:superClass().update(self, dt)
end

---@param status CpStatus
function CpRockPickerHudPageElement:updateContent(vehicle, status)
    -- the bale counter slot of CpStatus holds the rock area left while the rock picker runs
    self.rocksLeftText:setTextDetails(status:getBalesText())
end
