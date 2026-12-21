--[[
This file is part of Courseplay (https://github.com/Courseplay/Courseplay_FS25)
Copyright (C) 2026 Courseplay Dev Team

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <http://www.gnu.org/licenses/>.
]]

--- Pure hopper rules of the rock picker job (spec D10 with E7 and E12). No engine calls.
---
--- While the AI is active the engine keeps picking with a full hopper and caps the fill
--- (StonePicker.lua:250-252): every stone picked while full is destroyed. These rules make sure the
--- picker is never lowered over stones it can't hold.
---@class RockPickerHopper
RockPickerHopper = {}

RockPickerHopper.DRIVE = 'DRIVE'
RockPickerHopper.SHORTEN = 'SHORTEN'
RockPickerHopper.DUMP = 'DUMP'

--- Litres the engine adds for a picked area: m2 x litersPerSqm x (mean value - min value + 1), the same
--- expression as FSDensityMapUtil.updateStonePickerArea (density - area * (min - 1)) with StonePicker.lua:149-152.
---@param stoneArea number m2 with stones in [min, max] (pixels x getFruitPixelsToSqm())
---@param meanValue number mean stone value over that area
---@param minValue number stone system min value
---@param litersPerSqm number stone system litres per m2
function RockPickerHopper.getLitres(stoneArea, meanValue, minValue, litersPerSqm)
    if stoneArea <= 0 then
        return 0
    end
    return stoneArea * litersPerSqm * math.max(0, meanValue - minValue + 1)
end

--- The volume a pass may use: the free capacity minus the margin that ends a pass (D10), so a predicted
--- lane does not trigger the in-pass stop.
function RockPickerHopper.getUsableFreeLitres(freeLitres, capacity)
    return math.max(0, freeLitres - RockPickerConstants.FULL_FREE_SHARE * capacity)
end

--- Decision before a lane (E7): drive it when it fits, shorten it when at least 10 percent of the capacity is free,
--- dump first only when less than 10 percent is free.
---@return string DRIVE, SHORTEN or DUMP
function RockPickerHopper.getDecisionBeforeLane(freeLitres, capacity, laneLitres)
    if laneLitres <= RockPickerHopper.getUsableFreeLitres(freeLitres, capacity) then
        return RockPickerHopper.DRIVE
    elseif freeLitres >= RockPickerConstants.SHORTEN_MIN_FREE_SHARE * capacity then
        return RockPickerHopper.SHORTEN
    else
        return RockPickerHopper.DUMP
    end
end

--- During a pass: raise at once when the free capacity is at or below 1 percent (D10).
function RockPickerHopper.isFullDuringPass(freeLitres, capacity)
    return freeLitres <= RockPickerConstants.FULL_FREE_SHARE * capacity
end

--- Is there anything to dump? (A dump with a nearly empty hopper costs a trip for nothing.)
function RockPickerHopper.hasSomethingToDump(fillLevel)
    return fillLevel > 0
end
