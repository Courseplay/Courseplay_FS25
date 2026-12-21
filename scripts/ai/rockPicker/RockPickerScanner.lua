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

--- Stone scan of a field for the rock picker job (spec B5 with E1, E6, E12).
---
--- The scan walks a world aligned grid of square cells (cell size = picker work width) over the field polygon,
--- spread over update loops (SCAN_CELLS_PER_UPDATE cells each). Each cell is read through a sampler; the engine
--- sampler (createEngineSampler) reads the stone density map with its own modifier and filters. Everything else
--- here is pure, so the scan logic runs under luaunit with a fake sampler.
---
--- A cell is a target only when
---  * its centre is in the field and not in an island,
---  * the picker may work there (WorkArea:getIsAccessibleAtWorldPosition, E1),
---  * more than OCCUPIED_SHARE of its area holds stones in [min, max] on sowable ground (E6; 0 since findings F8:
---    any pickable stone pixel makes its cell a target).
--- Stones on other ground or on land the farm may not work are summed as "unpickable".
---@class RockPickerScanner
RockPickerScanner = CpObject()

local G = RockPickerGeometry

---@param field table {boundary = prepared polygon, islands = {prepared polygons}}
---@param cellSize number
---@param sampler function (x0, y0, size) -> {stoneArea, pickableArea, litres, accessible}, the cell is
--- x0..x0+size, y0..y0+size in the pure frame (y = -world z)
function RockPickerScanner:init(field, cellSize, sampler)
    self.field = field
    self.size = cellSize
    self.sampler = sampler
    local b = field.boundary
    self.i0 = math.floor(b.minX / cellSize)
    self.i1 = math.floor(b.maxX / cellSize)
    self.j0 = math.floor(b.minY / cellSize)
    self.j1 = math.floor(b.maxY / cellSize)
    self.ni = self.i1 - self.i0 + 1
    self.numCells = self.ni * (self.j1 - self.j0 + 1)
    self.k = 0
    self:resetResults()
end

function RockPickerScanner:resetResults()
    self.occupied = {}
    self.scanned = {}
    self.stoneArea = 0
    self.pickableArea = 0
    self.unpickableArea = 0
    self.sparseArea = 0
    self.inaccessibleArea = 0
end

--- Is the cell centre a field cell (in the field, not in an island)?
function RockPickerScanner:isFieldCell(i, j)
    local p = { x = (i + 0.5) * self.size, y = (j + 0.5) * self.size }
    if not G.isPointInPolygon(self.field.boundary, p) then
        return false
    end
    for _, island in ipairs(self.field.islands or {}) do
        if G.isPointInPolygon(island, p) then
            return false
        end
    end
    return true
end

--- Reads one cell and adds it to the results.
---@return table|nil the cell if it is a target
function RockPickerScanner:scanCell(i, j)
    local size = self.size
    local s = self.sampler(i * size, j * size, size)
    local cell = RockPickerPlanner.createCell(i, j, size, 0, 0)
    table.insert(self.scanned, cell)
    if not s or (s.stoneArea or 0) <= 0 then
        return nil
    end
    self.stoneArea = self.stoneArea + s.stoneArea
    if not s.accessible then
        self.unpickableArea = self.unpickableArea + s.stoneArea
        self.inaccessibleArea = self.inaccessibleArea + s.stoneArea
        return nil
    end
    local pickable = math.min(s.pickableArea or 0, s.stoneArea)
    self.unpickableArea = self.unpickableArea + (s.stoneArea - pickable)
    if pickable > RockPickerConstants.OCCUPIED_SHARE * size * size then
        cell.stoneArea = pickable
        cell.litres = s.litres or 0
        cell.fp = self:getFootprint(i, j)
        self.pickableArea = self.pickableArea + pickable
        self.occupied[cell.key] = cell
        return cell
    else
        self.sparseArea = self.sparseArea + pickable
    end
    return nil
end

--- The part of an occupied cell that holds stones: the bounding box of its FOOTPRINT_SUBCELLS x FOOTPRINT_SUBCELLS
--- sub-squares with stones, pure frame {minX, maxX, minY, maxY}; nil if no sub-square reads stones (the whole cell).
--- A sweep at any heading covers a stone cluster when it covers these boxes; the whole cell (as wide as the work
--- area) fits under it only along the grid.
function RockPickerScanner:getFootprint(i, j)
    local size = self.size
    local n = RockPickerConstants.FOOTPRINT_SUBCELLS
    local sub = size / n
    local fp
    for a = 0, n - 1 do
        for b = 0, n - 1 do
            local x0, y0 = i * size + a * sub, j * size + b * sub
            local s = self.sampler(x0, y0, sub)
            if s and (s.stoneArea or 0) > 0 then
                fp = fp or { minX = math.huge, maxX = -math.huge, minY = math.huge, maxY = -math.huge }
                fp.minX, fp.maxX = math.min(fp.minX, x0), math.max(fp.maxX, x0 + sub)
                fp.minY, fp.maxY = math.min(fp.minY, y0), math.max(fp.maxY, y0 + sub)
            end
        end
    end
    return fp
end

--- Scans up to maxCells grid cells (cells outside the field are skipped and do not count).
---@return boolean true when the whole field has been scanned
function RockPickerScanner:step(maxCells)
    local n = 0
    maxCells = maxCells or RockPickerConstants.SCAN_CELLS_PER_UPDATE
    while self.k < self.numCells and n < maxCells do
        local i = self.i0 + self.k % self.ni
        local j = self.j0 + math.floor(self.k / self.ni)
        self.k = self.k + 1
        if self:isFieldCell(i, j) then
            self:scanCell(i, j)
            n = n + 1
        end
    end
    return self.k >= self.numCells
end

function RockPickerScanner:isDone()
    return self.k >= self.numCells
end

--- Scans the field in one call (tests, small fields).
function RockPickerScanner:scanAll()
    while not self:step(math.huge) do
    end
end

--- Occupied cells in a deterministic order.
function RockPickerScanner:getOccupiedCells()
    local cells = {}
    for _, c in pairs(self.occupied) do
        table.insert(cells, c)
    end
    table.sort(cells, function(a, b)
        if a.j == b.j then
            return a.i < b.i
        end
        return a.j < b.j
    end)
    return cells
end

function RockPickerScanner:getScannedCells()
    return self.scanned
end

--- Areas found, m2.
---@return table {stone, pickable, unpickable, sparse, inaccessible}
function RockPickerScanner:getAreas()
    return { stone = self.stoneArea, pickable = self.pickableArea, unpickable = self.unpickableArea,
             sparse = self.sparseArea, inaccessible = self.inaccessibleArea }
end

--- Scans the given cells again (after a pass, or for a lane before it is driven).
---@return table scanned cells
---@return table key -> occupied cell
---@return number unpickable stone area of these cells, m2
function RockPickerScanner:rescanCells(cells)
    local keys = { 'occupied', 'scanned', 'stoneArea', 'pickableArea', 'unpickableArea', 'sparseArea',
                   'inaccessibleArea' }
    local saved = {}
    for _, k in ipairs(keys) do
        saved[k] = self[k]
    end
    self:resetResults()
    for _, c in ipairs(cells) do
        self:scanCell(c.i, c.j)
    end
    local scanned, occupied, unpickable = self.scanned, self.occupied, self.unpickableArea
    for _, k in ipairs(keys) do
        self[k] = saved[k]
    end
    return scanned, occupied, unpickable
end

------------------------------------------------------------------------------------------------------------------------
--- Litres of a cell
------------------------------------------------------------------------------------------------------------------------

--- The litres the picker collects from one cell, from the stats of a DensityMapModifier:executeGet over the cell.
---
--- The engine adds litres = pixels x getFruitPixelsToSqm() x litersPerSqm x (mean value - min + 1) for the pixels
--- the work area changes (FSDensityMapUtil.updateStonePickerArea, StonePicker:processStonePickerArea). A cell
--- read with POINT_POINT_POINT coordinates also counts the pixels on its border lines, and the next cell counts
--- them again: a 2 m cell of 0.5 m pixels gives 5 x 5 = 25 pixels, not 16 (in game: a 10 x 10 m square read as
--- one parallelogram gives 11.03 L/m2 for 10 L/m2 of stones, 441 of 400 pixels; 2 m cells summed over a field
--- gave 8048 L for 4658 L of stones). So the stats are scaled to the cell: the mean stone factor of the
--- counted pixels times the cell area, never the raw pixel count.
---@param density number sum of the stone values of the pickable pixels (stone and sowable filters)
---@param pickablePixels number number of those pixels
---@param totalPixels number all pixels of the read parallelogram
---@param cellArea number m2
---@param minValue number StoneSystem min value
---@param litersPerSqm number StoneSystem litres per m2
---@return number litres
function RockPickerScanner.getCellLitres(density, pickablePixels, totalPixels, cellArea, minValue, litersPerSqm)
    if not totalPixels or totalPixels <= 0 or not pickablePixels or pickablePixels <= 0 then
        return 0
    end
    local stoneFactorSum = math.max(0, (density or 0) - pickablePixels * (minValue - 1))
    return cellArea * stoneFactorSum / totalPixels * litersPerSqm
end

------------------------------------------------------------------------------------------------------------------------
--- Engine sampler (not used in the unit tests)
------------------------------------------------------------------------------------------------------------------------

--- The sampler reading the game's stone map. Own DensityMapModifier and filters: the shared
--- stoneSystem.stoneModifier is never touched (spec B5).
---@param picker table the stone picker implement (for getIsAccessibleAtWorldPosition)
---@param farmId number the job's farm (vehicle:getActiveFarm(), never the local player's farm, E1)
---@param largeOnly boolean|nil only cells with stones above minValue are targets (the job's "large rocks only"):
--- the small stones (value minValue) are what a roller presses into the ground (RockPickerConstants.ROCK_SIZE_LARGE).
--- The areas are of the large stones; the litres stay those of all stones of the cell, as the engine picks every
--- value under the work area (FSDensityMapUtil.updateStonePickerArea, the filter is minValue to maxValue).
---@return function|nil sampler, nil if the map has no stones
function RockPickerScanner.createEngineSampler(picker, farmId, largeOnly)
    local stoneSystem = g_currentMission.stoneSystem
    if stoneSystem == nil or not stoneSystem:getMapHasStones() then
        return nil
    end
    local mapId, firstChannel, numChannels = stoneSystem:getDensityMapData()
    local minValue, maxValue = stoneSystem:getMinMaxValues()
    local litersPerSqm = stoneSystem:getLitersPerSqm()
    local fieldGroundSystem = g_currentMission.fieldGroundSystem
    local groundMapId, groundFirstChannel, groundNumChannels = fieldGroundSystem:getDensityMapData(FieldDensityMap.GROUND_TYPE)
    local firstSowable, lastSowable = fieldGroundSystem:getSowableRange()
    local modifier = DensityMapModifier.new(mapId, firstChannel, numChannels, g_terrainNode)
    local stoneFilter = DensityMapFilter.new(mapId, firstChannel, numChannels)
    stoneFilter:setValueCompareParams(DensityValueCompareType.BETWEEN, minValue, maxValue)
    local targetFilter = stoneFilter
    if largeOnly then
        targetFilter = DensityMapFilter.new(mapId, firstChannel, numChannels)
        targetFilter:setValueCompareParams(DensityValueCompareType.BETWEEN, minValue + 1, maxValue)
    end
    local sowableFilter = DensityMapFilter.new(groundMapId, groundFirstChannel, groundNumChannels)
    sowableFilter:setValueCompareParams(DensityValueCompareType.BETWEEN, firstSowable, lastSowable)
    return function(x0, y0, size)
        -- pure frame y is -world z
        local sx, sz = x0, -y0
        modifier:setParallelogramWorldCoords(sx, sz, sx + size, sz, sx, sz - size, DensityCoordType.POINT_POINT_POINT)
        local _, area, totalArea = modifier:executeGet(targetFilter)
        if area == nil or area <= 0 or totalArea == nil or totalArea <= 0 then
            return nil
        end
        local cellArea = size * size
        local density, pickablePixels = modifier:executeGet(stoneFilter, sowableFilter)
        local targetPixels = pickablePixels
        if targetFilter ~= stoneFilter then
            local _, n = modifier:executeGet(targetFilter, sowableFilter)
            targetPixels = n
        end
        local cx, cz = sx + size / 2, sz - size / 2
        local accessible = picker:getIsAccessibleAtWorldPosition(farmId, cx, cz, WorkAreaType.STONEPICKER)
        return {
            stoneArea = cellArea * area / totalArea,
            pickableArea = cellArea * (targetPixels or 0) / totalArea,
            -- the litres the engine adds for this cell (density - area * (min - 1), FSDensityMapUtil.lua:587),
            -- scaled to the cell area: the read counts the border pixels of the cell too (getCellLitres)
            litres = RockPickerScanner.getCellLitres(density, pickablePixels, totalArea, cellArea, minValue, litersPerSqm),
            accessible = accessible == true,
        }
    end
end
