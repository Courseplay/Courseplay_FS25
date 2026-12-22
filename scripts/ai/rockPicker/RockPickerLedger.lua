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

--- Pure per-cell book keeping of the rock picker job (spec D10, E3, E9, E10). No engine calls.
---
--- * a completed pass counts for the cells the work area covered; the rest of an interrupted pass is
---   "not covered" and does not count (full hopper, blocked)
--- * a cell that still holds stones after BLACKLIST_PASSES completed passes is blacklisted for the session
--- * unpickable (ground or land), unreachable (no lane fits), under pile (next to a heap) and blocked
---   (obstacle) cells are excluded from planning and reported, they are not blacklisted
---@class RockPickerLedger
RockPickerLedger = CpObject()

RockPickerLedger.BLACKLISTED = 'blacklisted'
RockPickerLedger.UNPICKABLE = 'unpickable'
RockPickerLedger.UNREACHABLE = 'unreachable'
RockPickerLedger.UNDER_PILE = 'underPile'
RockPickerLedger.BLOCKED = 'blocked'
--- out of reach, with an object next to the field near it (a tree, fence, creek bank or vehicle the rig would swing into)
RockPickerLedger.NEXT_TO_OBJECT = 'nextToObject'

function RockPickerLedger:init()
    --- key -> {passes, notCovered, excluded = reason or nil, stoneArea, cell}
    self.entries = {}
    --- key -> cell, cells holding stones in the last scan or rescan
    self.occupied = {}
end

function RockPickerLedger:getEntry(cell)
    local e = self.entries[cell.key]
    if not e then
        e = { passes = 0, notCovered = 0, cell = cell, stoneArea = cell.stoneArea or 0 }
        self.entries[cell.key] = e
    end
    return e
end

--- Records the result of a scan or of a rescan of some cells.
---@param scannedCells table cells that were scanned (occupied or not)
---@param occupiedByKey table key -> cell for the scanned cells that hold stones
function RockPickerLedger:updateOccupancy(scannedCells, occupiedByKey)
    for _, c in ipairs(scannedCells) do
        local occupiedCell = occupiedByKey[c.key]
        local e = self:getEntry(c)
        if occupiedCell then
            self.occupied[c.key] = occupiedCell
            e.stoneArea = occupiedCell.stoneArea
            e.cell = occupiedCell
            if not e.excluded and e.passes >= RockPickerConstants.BLACKLIST_PASSES - 1e-6 then
                e.excluded = RockPickerLedger.BLACKLISTED
            end
        else
            self.occupied[c.key] = nil
            e.stoneArea = 0
            if e.excluded == RockPickerLedger.BLACKLISTED then
                -- a cell that was cleared after all (for instance by another picker) is no longer left over
                e.excluded = nil
            end
        end
    end
end

--- A pass ended. The first numCovered cells of the lane were under the work area, the rest not. A cell that
--- the lane covers only in part gets that part of a pass (lane.cover), so a cell between two lanes needs both
--- before it has one completed pass.
---@param lane table
---@param numCovered number
function RockPickerLedger:recordPass(lane, numCovered)
    for i, c in ipairs(lane.cells) do
        local e = self:getEntry(c)
        if i <= numCovered then
            e.passes = e.passes + (lane.cover and lane.cover[i] or 1)
        else
            e.notCovered = e.notCovered + 1
        end
    end
end

--- Excludes cells from planning for the given reason (not BLACKLISTED, that comes from the passes).
function RockPickerLedger:exclude(cells, reason)
    for _, c in ipairs(cells) do
        local e = self:getEntry(c)
        if not e.excluded then
            e.excluded = reason
        end
    end
end

--- Makes the cells excluded for one of the reasons plannable again.
---@param reasons table reason -> true
---@return number cells reopened
function RockPickerLedger:reopen(reasons)
    local n = 0
    for key, c in pairs(self.occupied) do
        local e = self.entries[key]
        if e and e.excluded and reasons[e.excluded] then
            e.excluded = nil
            n = n + 1
        end
    end
    return n
end

--- Cells whose centre is within the radius of a heap are "under pile" (E9).
function RockPickerLedger:excludeAround(center, radius)
    local excluded = {}
    for key, c in pairs(self.occupied) do
        local dx, dy = c.x - center.x, c.y - center.y
        if dx * dx + dy * dy <= radius * radius then
            table.insert(excluded, c)
        end
    end
    self:exclude(excluded, RockPickerLedger.UNDER_PILE)
    return #excluded
end

function RockPickerLedger:isPlannable(cell)
    local e = self.entries[cell.key]
    return not (e and e.excluded)
end

--- Occupied cells that may still be planned.
function RockPickerLedger:getPlannableCells()
    local cells = {}
    for key, c in pairs(self.occupied) do
        if self:isPlannable(c) then
            table.insert(cells, c)
        end
    end
    -- deterministic order (pairs() is not)
    table.sort(cells, function(a, b)
        if a.j == b.j then
            return a.i < b.i
        end
        return a.j < b.j
    end)
    return cells
end

function RockPickerLedger:getPasses(cell)
    local e = self.entries[cell.key]
    return e and e.passes or 0
end

function RockPickerLedger:getNotCovered(cell)
    local e = self.entries[cell.key]
    return e and e.notCovered or 0
end

function RockPickerLedger:getExclusion(cell)
    local e = self.entries[cell.key]
    return e and e.excluded
end

--- Stone area (m2) of the occupied cells, total and by exclusion reason.
---@return number total stone area still on the field (the HUD's "rocks left, m2")
---@return table reason -> m2
function RockPickerLedger:getAreas()
    local total, byReason = 0, {}
    for key, c in pairs(self.occupied) do
        local e = self.entries[key]
        local area = e and e.stoneArea or c.stoneArea or 0
        total = total + area
        local reason = e and e.excluded
        if reason then
            byReason[reason] = (byReason[reason] or 0) + area
        end
    end
    return total, byReason
end

--- The two rock picker lines of the HUD: "N stone clusters (X m2)" and "P %". Stones are an area layer, so the
--- count is of clusters (RockPickerPlanner.groupClusters), not of stones.
---@param getText function(key) the translated text (g_i18n:getText)
---@return string rocks left, string cleared
function RockPickerLedger.getStatusTexts(numClusters, area, clearedPercent, getText)
    if numClusters == nil or area == nil then
        return '--', '--'
    end
    return string.format(getText('CP_rockPicker_rocksLeftText'), numClusters, area),
            clearedPercent and string.format('%d %%', clearedPercent) or '--'
end

--- Share of the stone area at the first scan that is gone from the field, percent, rounded, 0 to 100.
function RockPickerLedger.getClearedPercent(areaAtScan, areaLeft)
    if not areaAtScan or areaAtScan <= 0 then
        return nil
    end
    return math.max(0, math.min(100, math.floor(100 * (1 - areaLeft / areaAtScan) + 0.5)))
end

--- Rocks left on the field in m2, rounded, for the CpStatus slot (E10).
function RockPickerLedger:getLeftOverArea()
    local total = self:getAreas()
    return math.floor(total + 0.5)
end
