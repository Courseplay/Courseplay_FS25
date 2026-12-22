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

--- Pure dump site planner of the rock picker job (spec F14 to F16 with E2, E9, E14). No engine calls.
---
--- * dump lines are straight sections of a ring: first the boundary moved params.outsideDistance OUT of the field
---   (when the ground next to the field is allowed, field.outside), then, only for when no point out there passes,
---   the boundary moved DUMP_RING_INSET into the field
--- * the rig drives forward along a line, stops with the discharge node on the dump point, tips and leaves
---   forward, turning into the field; the tractor drives on the field side of the line
--- * the first dump of a line is at its downstream end, every next dump lies one spacing BEFORE the previous
---   one, so the approach always runs over free ground; a used up line continues on the next row, further
---   into the field
--- * candidates: lines with an existing STONE heap first (a reload does not start a second pile), then lines
---   ending in a field corner, then by distance to the picker
--- * validation is lazy and failures are cached: (a) geometry here, (b) land, (c) collision sweep and
---   (d) pathfinder by the caller
---@class RockPickerDumpSites
RockPickerDumpSites = CpObject()

local G = RockPickerGeometry

---@param field table {boundary = prepared polygon, islands = {prepared polygons}}
---@param rig table measured rig, see RockPickerGeometry
---@param params table {heapRadius, spacing, rowDistance, leadIn, buffer, outsideDistance}
function RockPickerDumpSites:init(field, rig, params)
    self.field = field
    self.rig = rig
    self.params = params
    self.inset = params.inset or RockPickerConstants.DUMP_RING_INSET
    self.buffer = params.buffer or RockPickerConstants.RIG_BOX_BUFFER
    self.approachLength = params.leadIn + G.getRigLength(rig)
    self.failed = {}
    self.lines = self:buildLines()
end

--- Valid stretch of a line: inside the field, out of the islands, at least the inset from the boundary.
local function isRingPoint(self, p, minDistance)
    if not G.isPointInPolygon(self.field.boundary, p) then
        return false
    end
    for _, island in ipairs(self.field.islands or {}) do
        if G.isPointInPolygon(island, p) or G.distanceToBoundary(island, p) < self.buffer then
            return false
        end
    end
    return G.distanceToBoundary(self.field.boundary, p) >= minDistance - RockPickerConstants.STRAIGHT_SECTION_TOLERANCE
end

--- A point of the ring next to the field: out of the field, at least the distance from its boundary.
local function isOutsideRingPoint(self, p, minDistance)
    return not G.isPointInPolygon(self.field.boundary, p) and
            G.distanceToBoundary(self.field.boundary, p) >= minDistance - RockPickerConstants.STRAIGHT_SECTION_TOLERANCE
end

--- Splits the segment a-b in runs of valid ring points.
local function getValidRuns(self, a, b, minDistance, isValid)
    isValid = isValid or isRingPoint
    local u = G.normalize(G.sub(b, a))
    local length = G.distance(a, b)
    local runs, runStart, last = {}, nil, nil
    local step = RockPickerConstants.DUMP_POINT_STEP
    local s = 0
    while s <= length + 1e-6 do
        local p = G.add(a, G.scale(u, s))
        if isValid(self, p, minDistance) then
            runStart = runStart or s
            last = s
        elseif runStart then
            table.insert(runs, { s0 = runStart, s1 = last })
            runStart = nil
        end
        s = s + step
    end
    if runStart then
        table.insert(runs, { s0 = runStart, s1 = last })
    end
    local result = {}
    for _, r in ipairs(runs) do
        if r.s1 - r.s0 >= RockPickerConstants.MIN_DUMP_LINE_LENGTH then
            table.insert(result, { a = G.add(a, G.scale(u, r.s0)), b = G.add(a, G.scale(u, r.s1)) })
        end
    end
    return result
end

--- Builds the dump lines (row 0): next to the field, then on the inset ring.
function RockPickerDumpSites:buildLines()
    local lines = {}
    if self.field.outside and self.params.outsideDistance then
        self:addRingLines(lines, self.params.outsideDistance, true)
    end
    self:addRingLines(lines, self.inset, false)
    return lines
end

--- Adds the lines of one ring, distance from the boundary, out of the field or into it.
function RockPickerDumpSites:addRingLines(lines, distance, outside)
    local isValid = outside and isOutsideRingPoint or isRingPoint
    local points = self.field.boundary.points
    local sections = G.getStraightSections(points, RockPickerConstants.STRAIGHT_SECTION_TOLERANCE)
    local ccw = G.signedArea(points) > 0
    local cornerAngle = math.rad(RockPickerConstants.CORNER_ANGLE_DEG)
    local offset = outside and -distance or distance
    for ix, section in ipairs(sections) do
        local inward = ccw and G.left(section.u) or G.scale(G.left(section.u), -1)
        local nextSection = sections[ix % #sections + 1]
        local prevSection = sections[(ix - 2) % #sections + 1]
        local cornerAtB = G.getTurnAngle(section.u, nextSection.u) > cornerAngle
        local cornerAtA = G.getTurnAngle(prevSection.u, section.u) > cornerAngle
        local a = G.add(section.a, G.scale(inward, offset))
        local b = G.add(section.b, G.scale(inward, offset))
        local runs = getValidRuns(self, a, b, distance, isValid)
        for runIx, run in ipairs(runs) do
            local line = {
                key = (outside and 'out' or '') .. ix .. ':' .. runIx,
                outside = outside, distance = distance,
                sectionIx = ix,
                a = run.a, b = run.b,
                u = section.u, inward = inward,
                length = G.distance(run.a, run.b),
            }
            -- the ring is cut short near a corner, so only the first and the last run end in the corner
            line.cornerAtA = cornerAtA and runIx == 1
            line.cornerAtB = cornerAtB and runIx == #runs
            line.h = self:getLineHeading(line)
            table.insert(lines, line)
        end
    end
end

--- Travel heading on a line: the tractor drives on the field side (E2). For a picker with the discharge node
--- in the middle of the tractor, the line is driven toward its corner end.
function RockPickerDumpSites:getLineHeading(line)
    local dischargeLeft = self.rig.discharge.left
    local h = line.u
    if math.abs(dischargeLeft) > 0.1 then
        -- the tractor is on the side opposite to the discharge node offset
        local tractorOnLeft = dischargeLeft < 0
        local leftIsInward = G.dot(G.left(h), line.inward) > 0
        if tractorOnLeft ~= leftIsInward then
            h = G.scale(h, -1)
        end
    elseif line.cornerAtA and not line.cornerAtB then
        h = G.scale(h, -1)
    end
    return h
end

--- Downstream and upstream ends of a line in its travel direction.
function RockPickerDumpSites.getLineEnds(line)
    if G.dot(line.h, line.u) > 0 then
        return line.a, line.b
    else
        return line.b, line.a
    end
end

function RockPickerDumpSites.isCornerDownstream(line)
    if G.dot(line.h, line.u) > 0 then
        return line.cornerAtB
    else
        return line.cornerAtA
    end
end

--- The row line of a line: moved rowDistance x row further into the field and clipped again.
---@return table|nil {a, b} upstream to downstream, nil if no valid stretch
function RockPickerDumpSites:getRow(line, row)
    line.rows = line.rows or {}
    if line.rows[row] == nil then
        local up, down = RockPickerDumpSites.getLineEnds(line)
        local offset = G.scale(line.inward, row * self.params.rowDistance)
        local a, b = G.add(up, offset), G.add(down, offset)
        local runs = getValidRuns(self, a, b, line.distance, line.outside and isOutsideRingPoint or isRingPoint)
        -- the run closest to the downstream end
        line.rows[row] = runs[#runs] or false
    end
    return line.rows[row] or nil
end

--- Tractor pose and turn side for a dump point.
function RockPickerDumpSites:getDumpPose(line, D)
    local T = G.getTractorPositionForDischargePoint(D, line.h, self.rig.discharge)
    local turnLeft = G.dot(G.left(line.h), line.inward) > 0
    return T, turnLeft
end

--- Outlines of the approach (lead-in + rig length before the dump pose), the dump pose and the exit turn.
function RockPickerDumpSites:getDumpOutlines(line, D)
    local T, turnLeft = self:getDumpPose(line, D)
    local approachStart = G.offset(T, line.h, -self.approachLength, 0)
    local outlines = G.getSweptRigOutlines(self.rig, approachStart, line.h, self.approachLength, self.buffer)
    table.insert(outlines, G.getExitZone(self.rig, T, line.h, turnLeft, self.buffer))
    return outlines
end

--- (a) geometry: approach, pose and exit inside the field.
function RockPickerDumpSites:isDumpPointGeometryValid(line, D)
    return G.areOutlinesInsideField(self:getDumpOutlines(line, D), self.field)
end

--- Point on a row at distance s from its upstream end.
local function getRowPoint(rowLine, h, s)
    return G.add(rowLine.a, G.scale(h, s))
end

--- First (most downstream) valid dump point of a row, at or before maxS from the upstream end.
---@return number|nil s from the upstream end of the row
function RockPickerDumpSites:findDumpPointOnRow(line, row, maxS)
    local rowLine = self:getRow(line, row)
    if not rowLine then
        return nil
    end
    local length = G.distance(rowLine.a, rowLine.b)
    local s = math.min(maxS or length, length)
    while s >= 0 do
        local D = getRowPoint(rowLine, line.h, s)
        if not self.failed[self:getPointKey(line, row, s)] and self:isDumpPointGeometryValid(line, D) then
            return s
        end
        s = s - RockPickerConstants.DUMP_POINT_STEP
    end
    return nil
end

function RockPickerDumpSites:getPointKey(line, row, s)
    return string.format('%s:%d:%d', line.key, row, math.floor(s + 0.5))
end

--- Builds the candidate object for a point.
function RockPickerDumpSites:makeCandidate(line, row, s)
    local rowLine = self:getRow(line, row)
    local D = getRowPoint(rowLine, line.h, s)
    local T, turnLeft = self:getDumpPose(line, D)
    return {
        line = line, row = row, s = s, D = D, T = T, h = line.h, turnLeft = turnLeft,
        key = self:getPointKey(line, row, s),
        approachStart = G.offset(T, line.h, -self.approachLength, 0),
    }
end

--- Candidate lines ordered: the lines next to the field before the ones in it; then an existing heap first, then a corner at the downstream end, then the distance from
--- the given position to the downstream end (F15).
---@param position table {x, y} of the picker
---@param heapProbe function|nil (point) -> true if a STONE heap is at the point
---@param skipLines table|nil line key -> true for lines to leave out this time
function RockPickerDumpSites:getOrderedLines(position, heapProbe, skipLines)
    local ordered = {}
    for _, line in ipairs(self.lines) do
        if not line.exhausted and not (skipLines and skipLines[line.key]) then
            local _, down = RockPickerDumpSites.getLineEnds(line)
            if heapProbe and line.heapS == nil then
                line.heapS = false
                local up = RockPickerDumpSites.getLineEnds(line)
                local s = 0
                while s <= line.length do
                    if heapProbe(G.add(up, G.scale(line.h, s))) then
                        -- the most upstream heap counts: the next dump goes one spacing before it
                        line.heapS = s
                        break
                    end
                    s = s + RockPickerConstants.HEAP_PROBE_STEP
                end
            end
            table.insert(ordered, {
                line = line,
                side = line.outside and 0 or 1,
                rank = (line.heapS and 0) or (RockPickerDumpSites.isCornerDownstream(line) and 1) or 2,
                d = G.distance(position, down)
            })
        end
    end
    table.sort(ordered, function(a, b)
        if a.side ~= b.side then
            return a.side < b.side
        end
        if a.rank ~= b.rank then
            return a.rank < b.rank
        end
        return a.d < b.d
    end)
    local lines = {}
    for _, o in ipairs(ordered) do
        table.insert(lines, o.line)
    end
    return lines
end

--- The next candidate that passes the geometry check (a), skipping cached failures.
---@param position table picker position {x, y}
---@param heapProbe function|nil
---@param skipLines table|nil line key -> true for lines to leave out this time (not exhausted)
---@return table|nil candidate
function RockPickerDumpSites:getNextCandidate(position, heapProbe, skipLines)
    for _, line in ipairs(self:getOrderedLines(position, heapProbe, skipLines)) do
        for row = 0, RockPickerConstants.MAX_DUMP_ROWS - 1 do
            local maxS
            if row == 0 and line.heapS then
                maxS = line.heapS - self.params.spacing
            end
            if maxS == nil or maxS >= 0 then
                local s = self:findDumpPointOnRow(line, row, maxS)
                if s then
                    return self:makeCandidate(line, row, s)
                end
            end
        end
        line.exhausted = true
    end
    return nil
end

--- The point after a dump at the candidate: one spacing before it on the same row, else the next row.
---@return table|nil candidate on the same line, nil if the line is used up
function RockPickerDumpSites:getNextPointOnLine(candidate)
    return self:getPointOnLineBefore(candidate, self.params.spacing)
end

--- The point after a failed candidate: one step before it on the same row, else the next row. So a point the
--- sweep rejects (the last heap is in its exit zone) moves on from there, not from the downstream end again.
---@return table|nil candidate on the same line, nil if the line is used up
function RockPickerDumpSites:getPointAfterFailed(candidate)
    return self:getPointOnLineBefore(candidate, RockPickerConstants.DUMP_POINT_STEP)
end

function RockPickerDumpSites:getPointOnLineBefore(candidate, distance)
    local line = candidate.line
    local row, maxS = candidate.row, candidate.s - distance
    while row < RockPickerConstants.MAX_DUMP_ROWS do
        if maxS == nil or maxS >= 0 then
            local s = self:findDumpPointOnRow(line, row, maxS)
            if s then
                return self:makeCandidate(line, row, s)
            end
        end
        -- the row is used up, the next row starts again at its downstream end
        row = row + 1
        maxS = nil
    end
    line.exhausted = true
    return nil
end

--- Caches a failed candidate (b, c or d failed, or no progress at the point).
function RockPickerDumpSites:markFailed(candidate)
    self.failed[candidate.key] = true
end

--- Gives up a whole line, for instance when the pathfinder can't reach it (d): trying a point one step
--- further would run the same expensive search again.
function RockPickerDumpSites:markLineFailed(candidate)
    candidate.line.exhausted = true
end

function RockPickerDumpSites:isFailed(candidate)
    return self.failed[candidate.key] == true
end

--- (b) land: points every LAND_CHECK_STEP over the heap footprint and the discharge line at the dump point (E14).
--- The caller checks each with accessHandler:canFarmAccessLand for the job's farm.
function RockPickerDumpSites:getLandCheckPoints(candidate)
    local points = {}
    local r = math.max(self.params.heapRadius, RockPickerConstants.LAND_CHECK_STEP)
    if candidate.line.outside then
        r = r + RockPickerConstants.HEAP_SPREAD_ALLOWANCE
    end
    local step = RockPickerConstants.LAND_CHECK_STEP
    local l = G.left(candidate.h)
    local k = math.ceil(r / step)
    for i = -k, k do
        for j = -k, k do
            local dx, dy = i * step, j * step
            if dx * dx + dy * dy <= (r + 1e-6) * (r + 1e-6) then
                table.insert(points, G.add(candidate.D, G.add(G.scale(candidate.h, dx), G.scale(l, dy))))
            end
        end
    end
    return points
end

--- (c) outlines for the static collision sweep: the approach, the dump pose and the exit turn.
function RockPickerDumpSites:getSweepOutlines(candidate)
    return self:getDumpOutlines(candidate.line, candidate.D)
end

--- Number of dump points of a line over all rows (E9).
function RockPickerDumpSites:countDumpPoints(line)
    local n, row, maxS = 0, 0, nil
    if line.heapS then
        maxS = line.heapS - self.params.spacing
    end
    while row < RockPickerConstants.MAX_DUMP_ROWS do
        local s = (maxS == nil or maxS >= 0) and self:findDumpPointOnRow(line, row, maxS) or nil
        if s then
            n = n + 1
            maxS = s - self.params.spacing
        else
            row = row + 1
            maxS = nil
        end
    end
    return n
end

--- The session state shared by every picker on the field (F16): the last used dump point.
function RockPickerDumpSites.toSharedState(candidate)
    return { lineKey = candidate.line.key, row = candidate.row, s = candidate.s }
end

--- The point after the shared one, for a picker that joins a field where another picker already dumped.
---@param skipLines table|nil line key -> true for lines to leave out this time
---@return table|nil candidate
function RockPickerDumpSites:getCandidateAfterSharedState(shared, skipLines)
    if not shared then
        return nil
    end
    for _, line in ipairs(self.lines) do
        if line.key == shared.lineKey and not line.exhausted and not (skipLines and skipLines[line.key]) then
            return self:getNextPointOnLine({ line = line, row = shared.row, s = shared.s })
        end
    end
    return nil
end

function RockPickerDumpSites:getLines()
    return self.lines
end
