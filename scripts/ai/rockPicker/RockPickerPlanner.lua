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

--- Pure lane planner of the rock picker job (spec C6, C7, E3, E6). No engine calls.
---
--- Input: the occupied stone cells of a scan (world aligned grid, cell size = picker work width), the field
--- (boundary and islands, prepared by RockPickerGeometry.preparePolygon), the measured rig.
--- Output: lanes. A lane is the path of the picker's work-area centre over a row of cells, driven in one
--- direction, with a straight lead-in before it and an exit zone after it, both inside the field.
---
--- Rules:
---  * cells are grouped in 8-neighbour patches, each patch is covered by parallel lanes along its principal
---    axis (the field's longest edge when the axes differ by less than RockPickerConstants.MIN_AXIS_RATIO)
---  * lanes are spaced work width - 0.2 m and split where they cross more than 2 empty cells or an island
---  * lanes are clipped until the lead-in and the exit zone fit; clipped cells near the edge get
---    edge-parallel lanes, driven with the picker's offset side toward the edge; what is left is unreachable
---
--- The planner works in steps (planStep) so it can be spread over update loops: FS25 has no coroutines.
---@class RockPickerPlanner
RockPickerPlanner = CpObject()

local G = RockPickerGeometry

--- A stone cell. Keys are grid indices, so the same piece of ground always has the same key.
---@param i number grid index x
---@param j number grid index y
---@param size number cell size, m
---@param stoneArea number m2 of the cell holding stones in the pickable range
---@param litres number predicted litres when the cell is picked
function RockPickerPlanner.createCell(i, j, size, stoneArea, litres)
    return {
        key = RockPickerPlanner.getCellKey(i, j),
        i = i, j = j,
        x = (i + 0.5) * size, y = (j + 0.5) * size,
        size = size,
        stoneArea = stoneArea or 0,
        litres = litres or 0,
    }
end

function RockPickerPlanner.getCellKey(i, j)
    return i .. ':' .. j
end

--- Grid index of a coordinate.
function RockPickerPlanner.getGridIndex(v, size)
    return math.floor(v / size)
end

------------------------------------------------------------------------------------------------------------------------
--- Patches
------------------------------------------------------------------------------------------------------------------------

--- Groups cells in 8-neighbour patches.
---@param cells table array of cells
---@return table array of patches, each an array of cells
function RockPickerPlanner.groupPatches(cells)
    local byKey = {}
    for _, c in ipairs(cells) do
        byKey[c.key] = c
    end
    local seen, patches = {}, {}
    for _, c in ipairs(cells) do
        if not seen[c.key] then
            local patch, queue, head = {}, { c }, 1
            seen[c.key] = true
            while head <= #queue do
                local cell = queue[head]
                head = head + 1
                table.insert(patch, cell)
                for di = -1, 1 do
                    for dj = -1, 1 do
                        if di ~= 0 or dj ~= 0 then
                            local k = RockPickerPlanner.getCellKey(cell.i + di, cell.j + dj)
                            local nb = byKey[k]
                            if nb and not seen[k] then
                                seen[k] = true
                                table.insert(queue, nb)
                            end
                        end
                    end
                end
            end
            table.insert(patches, patch)
        end
    end
    return patches
end

--- Principal axis of a set of cells.
---@return table unit vector of the long axis
---@return number ratio of the axis lengths (long / short), math.huge for a straight row
function RockPickerPlanner.getPrincipalAxis(cells)
    local n = #cells
    local mx, my = 0, 0
    for _, c in ipairs(cells) do
        mx, my = mx + c.x, my + c.y
    end
    mx, my = mx / n, my / n
    local sxx, syy, sxy = 0, 0, 0
    for _, c in ipairs(cells) do
        local dx, dy = c.x - mx, c.y - my
        sxx, syy, sxy = sxx + dx * dx, syy + dy * dy, sxy + dx * dy
    end
    sxx, syy, sxy = sxx / n, syy / n, sxy / n
    local mean = (sxx + syy) / 2
    local d = math.sqrt(((sxx - syy) / 2) ^ 2 + sxy ^ 2)
    local l1, l2 = mean + d, mean - d
    local angle = 0.5 * G.toAngle({ x = sxx - syy, y = 2 * sxy })
    local ratio
    if l1 < 1e-9 then
        -- a single cell
        ratio = 1
    elseif l2 < 1e-9 then
        ratio = math.huge
    else
        ratio = math.sqrt(l1 / l2)
    end
    return G.fromAngle(angle), ratio
end

------------------------------------------------------------------------------------------------------------------------
--- Lanes
------------------------------------------------------------------------------------------------------------------------

local laneId = 0

--- Half extent of a world aligned square cell projected on a direction.
function RockPickerPlanner.getProjectedHalfExtent(size, d)
    return size / 2 * (math.abs(d.x) + math.abs(d.y))
end

--- Builds a lane from cells on one line.
---@param cells table cells ordered along h
---@param h table driving heading
---@param origin table point of the lane line at s = 0 (perpendicular to h through the world origin)
---@param size number cell size
---@param attributes table|nil copied into the lane
---@param cover table|nil per cell share of the cell's width under the work area (1 if nil)
function RockPickerPlanner.createLane(cells, h, origin, size, attributes, cover)
    laneId = laneId + 1
    local lane = { id = laneId, cells = cells, h = h, origin = origin, size = size, s = {}, prefixLitres = {},
                   cover = {} }
    local litres = 0
    for i, c in ipairs(cells) do
        lane.s[i] = G.dot(c, h)
        lane.cover[i] = cover and cover[i] or 1
        litres = litres + c.litres * lane.cover[i]
        lane.prefixLitres[i] = litres
    end
    local e = RockPickerPlanner.getProjectedHalfExtent(size, h)
    lane.litres = litres
    lane.sStart = lane.s[1] - e
    lane.sEnd = lane.s[#cells] + e
    lane.start = G.add(origin, G.scale(h, lane.sStart))
    lane.finish = G.add(origin, G.scale(h, lane.sEnd))
    lane.length = lane.sEnd - lane.sStart
    for k, v in pairs(attributes or {}) do
        lane[k] = v
    end
    return lane
end

local function copyAttributes(lane)
    return { patchId = lane.patchId, isEdgeLane = lane.isEdgeLane, isSingleLanePatch = lane.isSingleLanePatch,
             patchCells = lane.patchCells, parentId = lane.parentId or lane.id, sectionIx = lane.sectionIx,
             forcedHeading = lane.forcedHeading, isScatter = lane.isScatter, maxGap = lane.maxGap,
             directionFixed = lane.directionFixed }
end

--- A copy of the lane with the cells firstIx..lastIx, same heading and attributes.
function RockPickerPlanner.subLane(lane, firstIx, lastIx)
    local cells, cover = {}, {}
    for i = firstIx, lastIx do
        table.insert(cells, lane.cells[i])
        table.insert(cover, lane.cover[i])
    end
    return RockPickerPlanner.createLane(cells, lane.h, lane.origin, lane.size, copyAttributes(lane), cover)
end

--- The same lane driven the other way.
function RockPickerPlanner.reverseLane(lane)
    local cells, cover = {}, {}
    for i = #lane.cells, 1, -1 do
        table.insert(cells, lane.cells[i])
        table.insert(cover, lane.cover[i])
    end
    return RockPickerPlanner.createLane(cells, G.scale(lane.h, -1), lane.origin, lane.size, copyAttributes(lane), cover)
end

--- The same lane without the cells for which keep(cell) is false, split where that leaves too large a gap: the
--- lane's own longest gap (a scatter pass links stones up to SCATTER_LINK_GAP apart), default
--- MAX_EMPTY_CELLS_IN_LANE cells. scatter-1221-c: with the default for every lane each scatter pass fell apart into
--- pieces at its first check, 238 passes for 84 lanes on field 42, each piece driven to on its own.
---@return table array of lanes (empty if no cell is kept)
function RockPickerPlanner.filterLane(lane, keep)
    local lanes, firstIx = {}, nil
    local maxGap = lane.maxGap or RockPickerConstants.MAX_EMPTY_CELLS_IN_LANE * lane.size
    local e = RockPickerPlanner.getProjectedHalfExtent(lane.size, lane.h)
    local lastKept
    for i, c in ipairs(lane.cells) do
        if keep(c) then
            if firstIx and lastKept and lane.s[i] - lane.s[lastKept] - 2 * e > maxGap + 1e-6 then
                table.insert(lanes, RockPickerPlanner.filterRange(lane, firstIx, lastKept, keep))
                firstIx = nil
            end
            firstIx = firstIx or i
            lastKept = i
        end
    end
    if firstIx then
        table.insert(lanes, RockPickerPlanner.filterRange(lane, firstIx, lastKept, keep))
    end
    return lanes
end

function RockPickerPlanner.filterRange(lane, firstIx, lastIx, keep)
    local cells, cover = {}, {}
    for i = firstIx, lastIx do
        if keep(lane.cells[i]) then
            table.insert(cells, lane.cells[i])
            table.insert(cover, lane.cover[i])
        end
    end
    local l = RockPickerPlanner.createLane(cells, lane.h, lane.origin, lane.size, copyAttributes(lane), cover)
    l.exitTurnLeft = lane.exitTurnLeft
    return l
end

--- Lays parallel lanes along u over the cells. The lanes (work width wide, spacing apart) cover the whole band
--- of the cells across u, so no strip is left between two lanes. A cell belongs to every lane whose work width
--- covers at least MIN_CELL_COVER_SHARE of it, with that share as its cover. Lanes are split where they cross
--- more than MAX_EMPTY_CELLS_IN_LANE empty cells or an island.
---@param cells table
---@param u table lane direction
---@param spacing number distance between lanes
---@param size number cell size
---@param islands table|nil prepared island polygons
---@param attributes table|nil copied into the lanes
---@param workWidth number|nil work width, default spacing + LANE_SPACING_REDUCTION
---@param maxGap number|nil longest empty stretch inside a lane, m, default MAX_EMPTY_CELLS_IN_LANE cells
---@return table array of lanes, driven along u
function RockPickerPlanner.makeLanes(cells, u, spacing, size, islands, attributes, workWidth, maxGap)
    workWidth = workWidth or (spacing + RockPickerConstants.LANE_SPACING_REDUCTION)
    local n = G.left(u)
    local e = RockPickerPlanner.getProjectedHalfExtent(size, n)
    local eu = RockPickerPlanner.getProjectedHalfExtent(size, u)
    local oMin, oMax = math.huge, -math.huge
    for _, c in ipairs(cells) do
        local o = G.dot(c, n)
        oMin, oMax = math.min(oMin, o - e), math.max(oMax, o + e)
    end
    local band = oMax - oMin
    local numLanes = 1
    if band > workWidth + 1e-6 then
        numLanes = math.ceil((band - workWidth) / spacing - 1e-6) + 1
    end
    -- centre the set of lanes over the band
    local firstOffset = (oMin + oMax) / 2 - (numLanes - 1) * spacing / 2
    local byLane = {}
    local minCover = RockPickerConstants.MIN_CELL_COVER_SHARE
    for _, c in ipairs(cells) do
        local o = G.dot(c, n)
        local kMin = math.max(0, math.floor((o - e - workWidth / 2 - firstOffset) / spacing))
        local kMax = math.min(numLanes - 1, math.ceil((o + e + workWidth / 2 - firstOffset) / spacing))
        for k = kMin, kMax do
            local lo = firstOffset + k * spacing - workWidth / 2
            local overlap = math.min(lo + workWidth, o + e) - math.max(lo, o - e)
            local share = overlap / (2 * e)
            if share >= minCover - 1e-9 then
                byLane[k] = byLane[k] or {}
                table.insert(byLane[k], { cell = c, cover = math.min(1, share) })
            end
        end
    end
    local lanes = {}
    -- a longer gap than the default stays with the lanes, so later splits (filterLane) keep it
    local laneMaxGap = maxGap
    maxGap = maxGap or RockPickerConstants.MAX_EMPTY_CELLS_IN_LANE * size
    if laneMaxGap then
        attributes = attributes or {}
        attributes.maxGap = laneMaxGap
    end
    for k = 0, numLanes - 1 do
        local entries = byLane[k]
        if entries then
            table.sort(entries, function(a, b)
                return G.dot(a.cell, u) < G.dot(b.cell, u)
            end)
            local origin = G.scale(n, firstOffset + k * spacing)
            local current, cover = {}, {}
            for _, entry in ipairs(entries) do
                local c = entry.cell
                local split = false
                if #current > 0 then
                    local prev = current[#current]
                    local gap = G.dot(c, u) - G.dot(prev, u) - 2 * eu
                    if gap > maxGap + 1e-6 then
                        split = true
                    elseif islands and #islands > 0 then
                        local a = G.add(origin, G.scale(u, G.dot(prev, u)))
                        local b = G.add(origin, G.scale(u, G.dot(c, u)))
                        local minX, maxX = math.min(a.x, b.x), math.max(a.x, b.x)
                        local minY, maxY = math.min(a.y, b.y), math.max(a.y, b.y)
                        for _, island in ipairs(islands) do
                            for _, edge in ipairs(island.edges) do
                                if edge.maxX >= minX and edge.minX <= maxX and edge.maxY >= minY and edge.minY <= maxY and
                                        G.segmentsIntersect(a, b, edge.a, edge.b) then
                                    split = true
                                    break
                                end
                            end
                            if split then
                                break
                            end
                        end
                    end
                end
                if split then
                    table.insert(lanes, RockPickerPlanner.createLane(current, u, origin, size, attributes, cover))
                    current, cover = {}, {}
                end
                table.insert(current, c)
                table.insert(cover, entry.cover)
            end
            if #current > 0 then
                table.insert(lanes, RockPickerPlanner.createLane(current, u, origin, size, attributes, cover))
            end
        end
    end
    return lanes
end

--- Total cover of each cell by the lanes.
---@return table key -> sum of the cover shares
function RockPickerPlanner.getCoverByCell(lanes)
    local cover = {}
    for _, l in ipairs(lanes) do
        for i, c in ipairs(l.cells) do
            cover[c.key] = (cover[c.key] or 0) + l.cover[i]
        end
    end
    return cover
end

--- A patch gets its own lane set when it is larger than SCATTER_PATCH_MAX_CELLS and its cells hold stones on at
--- least DENSE_PATCH_MIN_SHARE of their area on average (a rock field). Natural scatter (scatter-1221-b, field 42:
--- 726 cells with stone, 29 percent of the field's cells, 1.4 percent of its area) forms clusters of thin cells;
--- each cluster with its own lanes gave 330 lanes for 726 cells. Those are scatter now, merged into passes.
function RockPickerPlanner.isDensePatch(patch)
    if #patch <= RockPickerConstants.SCATTER_PATCH_MAX_CELLS then
        return false
    end
    local area, stone = 0, 0
    for _, c in ipairs(patch) do
        area = area + (c.size or 0) ^ 2
        stone = stone + (c.stoneArea or 0)
    end
    return area > 0 and stone / area >= RockPickerConstants.DENSE_PATCH_MIN_SHARE
end

--- Corridors of scattered cells along u: each corridor is a strip of one work width across u (a greedy interval
--- cover of the cells' extents across u, so no two corridors could be one), its cells sorted along u.
---@return table array of arrays of cells
function RockPickerPlanner.getScatterCorridors(cells, u, size, workWidth)
    local n = G.left(u)
    local e = RockPickerPlanner.getProjectedHalfExtent(size, n)
    local sorted = {}
    for _, c in ipairs(cells) do
        table.insert(sorted, { c = c, o = G.dot(c, n) })
    end
    table.sort(sorted, function(a, b)
        if a.o == b.o then
            return a.c.key < b.c.key
        end
        return a.o < b.o
    end)
    local corridors, current, startO = {}, nil, nil
    for _, entry in ipairs(sorted) do
        if not current or entry.o + e > startO + workWidth + 1e-6 then
            current, startO = {}, entry.o - e
            table.insert(corridors, current)
        end
        table.insert(current, entry.c)
    end
    for _, corridor in ipairs(corridors) do
        table.sort(corridor, function(a, b)
            return G.dot(a, u) < G.dot(b, u)
        end)
    end
    return corridors
end

--- Passes the corridors need when gaps longer than maxGap split them (a cheap estimate, no field check).
function RockPickerPlanner.countScatterPasses(corridors, u, size, maxGap)
    local eu = RockPickerPlanner.getProjectedHalfExtent(size, u)
    local n = 0
    for _, corridor in ipairs(corridors) do
        n = n + 1
        for i = 2, #corridor do
            if G.dot(corridor[i], u) - G.dot(corridor[i - 1], u) - 2 * eu > maxGap then
                n = n + 1
            end
        end
    end
    return n
end

--- The litres the lanes will collect: each cell once, as far as the lanes cover it. Neighbouring lanes overlap by
--- LANE_SPACING_REDUCTION, so the sum of the lane litres counts the overlap strip twice (about 10 percent with a
--- 2 m work width; in game ab-1220-g "Plan: 8 lanes, 5075 l" for 4658 l). The lane litres themselves stay as they
--- are: the first of two lanes picks the whole overlap, so the hopper budget of a lane must count it.
function RockPickerPlanner.getPlannedLitres(lanes)
    local cover = RockPickerPlanner.getCoverByCell(lanes)
    local cells = {}
    for _, l in ipairs(lanes) do
        for _, c in ipairs(l.cells) do
            cells[c.key] = c
        end
    end
    local litres = 0
    for key, c in pairs(cells) do
        litres = litres + (c.litres or 0) * math.min(1, cover[key] or 0)
    end
    return litres
end

------------------------------------------------------------------------------------------------------------------------
--- Lane fitting (lead-in and exit zone, E3)
------------------------------------------------------------------------------------------------------------------------

--- Poses of a lane for the rig.
---@return table T0 tractor position at the lane start
---@return table TE tractor position at the lane end
---@return table TL tractor position at the lead-in start (the pathfinder goal, E6)
function RockPickerPlanner.getLanePoses(lane, rig, leadIn)
    local T0 = G.getTractorPositionForWorkPoint(lane.start, lane.h, rig.work)
    local TE = G.getTractorPositionForWorkPoint(lane.finish, lane.h, rig.work)
    local TL = G.offset(T0, lane.h, -leadIn, 0)
    return T0, TE, TL
end

--- The lead-in start of the lane driven the other way (its start is the lane's finish), without making the lane.
---@return table TL tractor position at the lead-in start
---@return table h heading
function RockPickerPlanner.getReversedLeadInStart(lane, rig, leadIn)
    local h = G.scale(lane.h, -1)
    local T0 = G.getTractorPositionForWorkPoint(lane.finish, h, rig.work)
    return G.offset(T0, h, -leadIn, 0), h
end

--- A lane may be driven either way unless its heading is fixed: edge lanes keep the picker toward the edge, the
--- other headings of a blocked patch are fixed, and so is a lane that is tried from its other end after a failed
--- search or a blocked sweep (directionFixed).
function RockPickerPlanner.canReverse(lane)
    return not lane.forcedHeading and not lane.isEdgeLane and not lane.directionFixed
end

--- Outlines that must lie in the field and be clear of obstacles: the rig driving from the lead-in start to the
--- lane end, and the exit zone at the end.
---@param turnLeft boolean side of the exit zone
function RockPickerPlanner.getLaneOutlines(lane, rig, leadIn, turnLeft, buffer)
    local _, TE, TL = RockPickerPlanner.getLanePoses(lane, rig, leadIn)
    local outlines = G.getSweptRigOutlines(rig, TL, lane.h, leadIn + lane.length, buffer)
    table.insert(outlines, G.getExitZone(rig, TE, lane.h, turnLeft, buffer))
    return outlines
end

--- Does the lane fit with its lead-in and exit zone? Tries the exit to both sides.
---@return boolean fits
---@return boolean|nil turnLeft the side of the exit zone that fits
function RockPickerPlanner.doesLaneFit(lane, field, rig, leadIn, buffer)
    local _, TE, TL = RockPickerPlanner.getLanePoses(lane, rig, leadIn)
    local body = G.getSweptRigOutlines(rig, TL, lane.h, leadIn + lane.length, buffer)
    if not G.areOutlinesInsideField(body, field) then
        return false
    end
    for _, turnLeft in ipairs({ true, false }) do
        if G.isOutlineInsideField(G.getExitZone(rig, TE, lane.h, turnLeft, buffer), field) then
            return true, turnLeft
        end
    end
    return false
end

local function doesLeadInFit(lane, field, rig, leadIn, buffer)
    local _, _, TL = RockPickerPlanner.getLanePoses(lane, rig, leadIn)
    -- the rig from the lead-in start to the first cell
    return G.areOutlinesInsideField(G.getSweptRigOutlines(rig, TL, lane.h, leadIn + lane.size, buffer), field)
end

--- Clips a lane (fixed direction) until its lead-in and its exit fit. Binary searches the first cell where the
--- lead-in fits, then the last cell where the rest fits.
---@return table|nil the clipped lane, nil if nothing fits
function RockPickerPlanner.clipLane(lane, field, rig, leadIn, buffer)
    local n = #lane.cells
    if RockPickerPlanner.doesLaneFit(lane, field, rig, leadIn, buffer) then
        return lane
    end
    -- first cell index with a lead-in that fits
    local first
    if doesLeadInFit(RockPickerPlanner.subLane(lane, 1, 1), field, rig, leadIn, buffer) then
        first = 1
    else
        local lo, hi = 1, n
        if not doesLeadInFit(RockPickerPlanner.subLane(lane, n, n), field, rig, leadIn, buffer) then
            -- search the middle as the lead-in may fit only there
            hi = nil
            for i = 2, n - 1 do
                if doesLeadInFit(RockPickerPlanner.subLane(lane, i, i), field, rig, leadIn, buffer) then
                    hi = i
                    break
                end
            end
            if not hi then
                return nil
            end
        end
        while hi - lo > 1 do
            local mid = math.floor((lo + hi) / 2)
            if doesLeadInFit(RockPickerPlanner.subLane(lane, mid, mid), field, rig, leadIn, buffer) then
                hi = mid
            else
                lo = mid
            end
        end
        first = hi
    end
    -- last cell index from first on where the whole lane fits
    if RockPickerPlanner.doesLaneFit(RockPickerPlanner.subLane(lane, first, n), field, rig, leadIn, buffer) then
        return RockPickerPlanner.subLane(lane, first, n)
    end
    if not RockPickerPlanner.doesLaneFit(RockPickerPlanner.subLane(lane, first, first), field, rig, leadIn, buffer) then
        return nil
    end
    local lo, hi = first, n
    while hi - lo > 1 do
        local mid = math.floor((lo + hi) / 2)
        if RockPickerPlanner.doesLaneFit(RockPickerPlanner.subLane(lane, first, mid), field, rig, leadIn, buffer) then
            lo = mid
        else
            hi = mid
        end
    end
    return RockPickerPlanner.subLane(lane, first, lo)
end

--- Fits a lane in its best direction (or the given one): the direction that keeps more cells wins.
---@param forcedHeading table|nil only this heading
---@return table|nil fitted lane
---@return table cells that were clipped off
function RockPickerPlanner.fitLane(lane, field, rig, leadIn, buffer, forcedHeading)
    local candidates = {}
    if forcedHeading then
        if G.dot(forcedHeading, lane.h) >= 0 then
            table.insert(candidates, lane)
        else
            table.insert(candidates, RockPickerPlanner.reverseLane(lane))
        end
    else
        table.insert(candidates, lane)
        table.insert(candidates, RockPickerPlanner.reverseLane(lane))
    end
    local best
    for _, candidate in ipairs(candidates) do
        local fitted = RockPickerPlanner.clipLane(candidate, field, rig, leadIn, buffer)
        if fitted and (not best or #fitted.cells > #best.cells) then
            best = fitted
        end
    end
    local dropped = {}
    local kept = {}
    if best then
        for _, c in ipairs(best.cells) do
            kept[c.key] = true
        end
        local _, turnLeft = RockPickerPlanner.doesLaneFit(best, field, rig, leadIn, buffer)
        best.exitTurnLeft = turnLeft
    end
    for _, c in ipairs(lane.cells) do
        if not kept[c.key] then
            table.insert(dropped, c)
        end
    end
    return best, dropped
end

--- Heading of an edge lane: along the section, with the picker's offset side toward the edge (E3).
---@param section table straight section {u}
---@param outward table outward normal of the section
---@param workLeft number lateral offset of the work area (left positive)
function RockPickerPlanner.getEdgeLaneHeading(section, outward, workLeft)
    local h = section.u
    local leftIsOutward = G.dot(G.left(h), outward) > 0
    if (workLeft > 0 and not leftIsOutward) or (workLeft < 0 and leftIsOutward) then
        h = G.scale(h, -1)
    end
    return h
end

--- Other headings for a patch that one lane covers, in 45 degree steps (C7, E3): used when the lane is blocked.
--- In a multi-lane patch a blocked lane is clipped, not turned, so there are no alternatives for it.
--- At another heading the patch may need more than one lane; an option is returned only when its fitted lanes
--- still cover every cell of the patch.
---@return table array of options {h, lanes}
function RockPickerPlanner.getAlternativeLanes(lane, field, rig, leadIn, spacing, buffer)
    local alternatives = {}
    if not lane.isSingleLanePatch or not lane.patchCells then
        return alternatives
    end
    local step = math.rad(RockPickerConstants.HEADING_RETRY_STEP_DEG)
    for k = 1, math.floor(2 * math.pi / step + 0.5) - 1 do
        local u = G.rotate(lane.h, k * step)
        local lanes = RockPickerPlanner.makeLanes(lane.patchCells, u, spacing, lane.size, field.islands,
                { patchId = lane.patchId, patchCells = lane.patchCells, forcedHeading = u }, rig.work.width)
        local fittedLanes = {}
        for _, l in ipairs(lanes) do
            local fitted = RockPickerPlanner.fitLane(l, field, rig, leadIn, buffer, u)
            if fitted then
                table.insert(fittedLanes, fitted)
            end
        end
        local cover = RockPickerPlanner.getCoverByCell(fittedLanes)
        local coversAll = #fittedLanes > 0
        for _, c in ipairs(lane.patchCells) do
            if (cover[c.key] or 0) < RockPickerConstants.CELL_COVERED_SHARE then
                coversAll = false
                break
            end
        end
        if coversAll then
            table.insert(alternatives, { h = u, lanes = fittedLanes })
        end
    end
    return alternatives
end

------------------------------------------------------------------------------------------------------------------------
--- Planner object (step-wise)
------------------------------------------------------------------------------------------------------------------------

---@param cells table occupied cells to plan
---@param field table {boundary = prepared, islands = {prepared}}
---@param rig table measured rig, see RockPickerGeometry
---@param laneSpacing number
---@param cellSize number
function RockPickerPlanner:init(cells, field, rig, laneSpacing, cellSize)
    self.field = field
    self.rig = rig
    self.spacing = laneSpacing
    self.size = cellSize
    self.workWidth = rig.work.width or (laneSpacing + RockPickerConstants.LANE_SPACING_REDUCTION)
    self.leadIn = G.getLeadInLength(rig.hitchToAxle)
    self.buffer = RockPickerConstants.RIG_BOX_BUFFER
    self.cells = cells
    self.lanes = {}
    self.unreachable = {}
    --- cells clipped off a patch lane, key -> cell
    self.clipped = {}
    self.edgePool = {}
    self.isDone = false
    -- dense patches get their own lane sets; small ones (scattered stones) are merged into passes (F8, F9)
    self.patches, self.scatterCells = {}, {}
    for _, patch in ipairs(RockPickerPlanner.groupPatches(cells)) do
        if RockPickerPlanner.isDensePatch(patch) then
            table.insert(self.patches, patch)
        else
            for _, c in ipairs(patch) do
                table.insert(self.scatterCells, c)
            end
        end
    end
    self.scatterCorridors = nil
    self.scatterIx = 1
    self.patchIx = 1
    self.pendingLanes = {}
    self.edgeLanesBuilt = false
    self.sections = G.getStraightSections(field.boundary.points, RockPickerConstants.STRAIGHT_SECTION_TOLERANCE)
    self.isCounterClockwise = G.signedArea(field.boundary.points) > 0
    local longest
    for _, s in ipairs(self.sections) do
        if not longest or s.length > longest.length then
            longest = s
        end
    end
    self.longestEdgeDirection = longest and longest.u or { x = 1, y = 0 }
    -- a scatter pass may cross long empty ground: it is split where it would leave the field or cross an island
    self.splitPolygons = { field.boundary }
    for _, island in ipairs(field.islands or {}) do
        table.insert(self.splitPolygons, island)
    end
end

--- Outward normal of a boundary section.
function RockPickerPlanner:getOutwardNormal(section)
    local l = G.left(section.u)
    -- counterclockwise boundary: the inside is on the left
    return self.isCounterClockwise and G.scale(l, -1) or l
end

--- Plans up to maxWork lanes. Call until it returns true.
---@return boolean true when the plan is complete
function RockPickerPlanner:planStep(maxWork)
    local work = 0
    maxWork = maxWork or math.huge
    while work < maxWork do
        if #self.pendingLanes > 0 then
            local lane = table.remove(self.pendingLanes, 1)
            local fitted, dropped = RockPickerPlanner.fitLane(lane, self.field, self.rig, self.leadIn, self.buffer,
                    lane.forcedHeading)
            if fitted then
                table.insert(self.lanes, fitted)
            end
            if not lane.isEdgeLane then
                for _, c in ipairs(dropped) do
                    self.clipped[c.key] = c
                end
            end
            work = work + 1
        elseif self.patchIx <= #self.patches then
            local patch = self.patches[self.patchIx]
            local u, ratio = RockPickerPlanner.getPrincipalAxis(patch)
            if ratio < RockPickerConstants.MIN_AXIS_RATIO then
                u = self.longestEdgeDirection
            end
            local attributes = { patchId = self.patchIx }
            local lanes = RockPickerPlanner.makeLanes(patch, u, self.spacing, self.size, self.field.islands,
                    attributes, self.workWidth)
            if #lanes == 1 then
                lanes[1].isSingleLanePatch = true
                lanes[1].patchCells = patch
            end
            for _, l in ipairs(lanes) do
                table.insert(self.pendingLanes, l)
            end
            self.patchIx = self.patchIx + 1
        elseif #self.scatterCells > 0 and not self.scatterCorridors then
            -- one work unit: the corridors along the rows and along the columns of the scan grid, the heading with
            -- fewer passes. The cells are world aligned squares of the work width: along a row a pass covers a
            -- whole cell, along any other heading a cell is wider than the work width and needs two lanes (on a
            -- field turned 10 to 45 degrees six stones in a row along its edge gave 12 lanes).
            local u1 = { x = 1, y = 0 }
            local u2 = { x = 0, y = 1 }
            local gap = RockPickerConstants.SCATTER_LINK_GAP
            local c1 = RockPickerPlanner.getScatterCorridors(self.scatterCells, u1, self.size, self.workWidth)
            local c2 = RockPickerPlanner.getScatterCorridors(self.scatterCells, u2, self.size, self.workWidth)
            if RockPickerPlanner.countScatterPasses(c2, u2, self.size, gap) <
                    RockPickerPlanner.countScatterPasses(c1, u1, self.size, gap) then
                self.scatterCorridors, self.scatterHeading = c2, u2
            else
                self.scatterCorridors, self.scatterHeading = c1, u1
            end
            work = work + 1
        elseif self.scatterCorridors and self.scatterIx <= #self.scatterCorridors then
            -- one corridor per work unit; neighbouring corridors are driven in opposite directions, so the exit
            -- of one pass faces the start of the next (fitLane keeps the direction unless the other keeps more)
            local u = self.scatterHeading
            if self.scatterIx % 2 == 0 then
                u = G.scale(u, -1)
            end
            local lanes = RockPickerPlanner.makeLanes(self.scatterCorridors[self.scatterIx], u, self.spacing, self.size,
                    self.splitPolygons, { patchId = 'scatter' .. self.scatterIx, isScatter = true }, self.workWidth,
                    RockPickerConstants.SCATTER_LINK_GAP)
            for _, l in ipairs(lanes) do
                table.insert(self.pendingLanes, l)
            end
            self.scatterIx = self.scatterIx + 1
            work = work + 1
        elseif not self.edgeLanesBuilt then
            -- a clipped cell that the other lanes of its patch cover anyway does not need an edge lane
            local cover = RockPickerPlanner.getCoverByCell(self.lanes)
            for key, c in pairs(self.clipped) do
                if (cover[key] or 0) < RockPickerConstants.CELL_COVERED_SHARE then
                    table.insert(self.edgePool, c)
                end
            end
            table.sort(self.edgePool, function(a, b)
                return a.key < b.key
            end)
            self:buildEdgeLanes()
            self.edgeLanesBuilt = true
        else
            local cover = RockPickerPlanner.getCoverByCell(self.lanes)
            for _, c in ipairs(self.cells) do
                if (cover[c.key] or 0) < RockPickerConstants.CELL_COVERED_SHARE then
                    table.insert(self.unreachable, c)
                end
            end
            self.isDone = true
            return true
        end
    end
    return false
end

--- Cells clipped off the patch lanes go to edge-parallel lanes of their closest straight section.
function RockPickerPlanner:buildEdgeLanes()
    local bySection = {}
    for _, c in ipairs(self.edgePool) do
        local best, bestD
        for ix, s in ipairs(self.sections) do
            local d = G.pointToSegmentDistance(c, s.a, s.b)
            if not bestD or d < bestD then
                best, bestD = ix, d
            end
        end
        -- the unreachable list is built from the cover at the end of the plan
        if best then
            bySection[best] = bySection[best] or {}
            table.insert(bySection[best], c)
        end
    end
    for ix = 1, #self.sections do
        local cells = bySection[ix]
        if cells then
            local section = self.sections[ix]
            local h = RockPickerPlanner.getEdgeLaneHeading(section, self:getOutwardNormal(section), self.rig.work.left)
            local lanes = RockPickerPlanner.makeLanes(cells, h, self.spacing, self.size, self.field.islands,
                    { isEdgeLane = true, sectionIx = ix, forcedHeading = h }, self.workWidth)
            for _, l in ipairs(lanes) do
                table.insert(self.pendingLanes, l)
            end
        end
    end
end

--- Plans everything in one call (tests and small fields).
function RockPickerPlanner:planAll()
    while not self:planStep(math.huge) do
    end
    return self.lanes, self.unreachable
end

function RockPickerPlanner:getLanes()
    return self.lanes
end

function RockPickerPlanner:getUnreachableCells()
    return self.unreachable
end

function RockPickerPlanner:getLeadInLength()
    return self.leadIn
end

------------------------------------------------------------------------------------------------------------------------
--- Lane selection and the litre budget
------------------------------------------------------------------------------------------------------------------------

--- The next lane (F9): the available lanes are ranked by the cheap cost (priority lanes first), and the exact
--- cost is computed for the numExact cheapest only. So one choice costs one cheap cost per lane and at most
--- numExact exact ones, however many lanes the plan has.
---@param cheapFunc function(lane) cheap cost (G.getApproachCost)
---@param isAvailableFunc function(lane) boolean|nil
---@param isPriorityFunc function(lane) boolean|nil
---@param exactFunc function(lane)|nil exact cost (Dubins length), nil: the cheap cost decides
---@param numExact number|nil lanes whose exact cost is computed, default LANE_CANDIDATES
---@return table|nil lane
---@return number|nil index in lanes
---@return number number of exact costs computed
function RockPickerPlanner.selectNextLane(lanes, cheapFunc, isAvailableFunc, isPriorityFunc, exactFunc, numExact)
    local ranked = {}
    for ix, lane in ipairs(lanes) do
        if not isAvailableFunc or isAvailableFunc(lane) then
            table.insert(ranked, { lane = lane, ix = ix, priority = isPriorityFunc and isPriorityFunc(lane) and 1 or 0,
                                   cost = cheapFunc(lane) })
        end
    end
    if #ranked == 0 then
        return nil, nil, 0
    end
    table.sort(ranked, function(a, b)
        if a.priority ~= b.priority then
            return a.priority > b.priority
        end
        if a.cost ~= b.cost then
            return a.cost < b.cost
        end
        return a.ix < b.ix
    end)
    if not exactFunc then
        return ranked[1].lane, ranked[1].ix, 0
    end
    numExact = numExact or RockPickerConstants.LANE_CANDIDATES
    local best, bestCost, n = nil, nil, 0
    for i = 1, math.min(numExact, #ranked) do
        local r = ranked[i]
        if r.priority ~= ranked[1].priority then
            break
        end
        local cost = exactFunc(r.lane)
        n = n + 1
        if not best or cost < bestCost then
            best, bestCost = r, cost
        end
    end
    return best.lane, best.ix, n
end

--- Number of cells (from the start) whose litres fit in the given volume.
function RockPickerPlanner.getNumberOfCellsThatFit(lane, litres)
    local n = 0
    for i = 1, #lane.cells do
        if lane.prefixLitres[i] <= litres + 1e-6 then
            n = i
        else
            break
        end
    end
    return n
end

--- Does the lane path (the tractor from the lead-in start to the lane end, and the work-area centre over the
--- lane) come within the distance of the segment a-b?
function RockPickerPlanner.isLaneNearSegment(lane, rig, leadIn, a, b, distance)
    local _, TE, TL = RockPickerPlanner.getLanePoses(lane, rig, leadIn)
    return G.segmentToSegmentDistance(TL, TE, a, b) <= distance or
            G.segmentToSegmentDistance(lane.start, lane.finish, a, b) <= distance
end
