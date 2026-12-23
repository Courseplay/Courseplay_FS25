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

--- Pure dump site planner of the rock picker job. No engine calls.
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
--- * the search can be run in steps: a budget {n = geometry checks left} caps the work of one call, the cheap
---   checks (ring points, heap probes) count as 1 / DUMP_SEARCH_CHEAP_CHECKS_PER_POINT of one. Without a budget a
---   call runs to its end.
---@class RockPickerDumpSites
RockPickerDumpSites = CpObject()
--- line.exhausted of a line on which the search found no point
RockPickerDumpSites.NO_POINT = 'no point'

local G = RockPickerGeometry

---@param field table {boundary = prepared polygon, islands = {prepared polygons}}
---@param rig table measured rig, see RockPickerGeometry
---@param params table {heapRadius, spacing, rowDistance, leadIn, buffer, outsideDistance, deferLines}
--- deferLines: the lines are built by buildMore, not here
function RockPickerDumpSites:init(field, rig, params)
    self.field = field
    self.rig = rig
    self.params = params
    self.inset = params.inset or RockPickerConstants.DUMP_RING_INSET
    self.buffer = params.buffer or RockPickerConstants.RIG_BOX_BUFFER
    self.approachLength = params.leadIn + G.getRigLength(rig)
    self.failed = {}
    --- points the geometry check rejected, not checked again
    self.rejected = {}
    self.lines = {}
    self.lineTasks, self.nextLineTask = self:getLineTasks(), 1
    if not params.deferLines then
        self:buildMore()
    end
end

local function isOutOfBudget(budget)
    return budget ~= nil and budget.n <= 0
end

local function spend(budget, cost)
    if budget then
        budget.n = budget.n - cost
    end
end

local function spendCheap(budget)
    spend(budget, 1 / RockPickerConstants.DUMP_SEARCH_CHEAP_CHECKS_PER_POINT)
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
---@param scan table the state of the split, empty for a new one
---@return table|nil runs, nil when the budget ran out: call again with the same scan
local function getValidRuns(self, a, b, minDistance, isValid, scan, budget)
    isValid = isValid or isRingPoint
    local u = G.normalize(G.sub(b, a))
    local length = G.distance(a, b)
    scan.runs, scan.s = scan.runs or {}, scan.s or 0
    local step = RockPickerConstants.DUMP_POINT_STEP
    while scan.s <= length + 1e-6 do
        if isOutOfBudget(budget) then
            return nil
        end
        spendCheap(budget)
        local s = scan.s
        local p = G.add(a, G.scale(u, s))
        if isValid(self, p, minDistance) then
            scan.runStart = scan.runStart or s
            scan.last = s
        elseif scan.runStart then
            table.insert(scan.runs, { s0 = scan.runStart, s1 = scan.last })
            scan.runStart = nil
        end
        scan.s = s + step
    end
    if scan.runStart then
        table.insert(scan.runs, { s0 = scan.runStart, s1 = scan.last })
        scan.runStart = nil
    end
    local result = {}
    for _, r in ipairs(scan.runs) do
        if r.s1 - r.s0 >= RockPickerConstants.MIN_DUMP_LINE_LENGTH then
            table.insert(result, { a = G.add(a, G.scale(u, r.s0)), b = G.add(a, G.scale(u, r.s1)) })
        end
    end
    return result
end

--- The sections the dump lines (row 0) are built from: next to the field, then on the inset ring.
function RockPickerDumpSites:getLineTasks()
    local tasks = {}
    if self.field.outside and self.params.outsideDistance then
        self:addRingTasks(tasks, self.params.outsideDistance, true)
    end
    self:addRingTasks(tasks, self.inset, false)
    return tasks
end

--- Adds the sections of one ring, distance from the boundary, out of the field or into it.
function RockPickerDumpSites:addRingTasks(tasks, distance, outside)
    local points = self.field.boundary.points
    local sections = G.getStraightSections(points, RockPickerConstants.STRAIGHT_SECTION_TOLERANCE)
    local ccw = G.signedArea(points) > 0
    local cornerAngle = math.rad(RockPickerConstants.CORNER_ANGLE_DEG)
    local offset = outside and -distance or distance
    for ix, section in ipairs(sections) do
        local inward = ccw and G.left(section.u) or G.scale(G.left(section.u), -1)
        local nextSection = sections[ix % #sections + 1]
        local prevSection = sections[(ix - 2) % #sections + 1]
        table.insert(tasks, {
            ix = ix, u = section.u, inward = inward, distance = distance, outside = outside,
            cornerAtB = G.getTurnAngle(section.u, nextSection.u) > cornerAngle,
            cornerAtA = G.getTurnAngle(prevSection.u, section.u) > cornerAngle,
            a = G.add(section.a, G.scale(inward, offset)),
            b = G.add(section.b, G.scale(inward, offset)),
            scan = {},
        })
    end
end

--- Builds the dump lines still missing, within the budget.
---@return boolean true when all lines are built
function RockPickerDumpSites:buildMore(budget)
    while self.nextLineTask <= #self.lineTasks do
        local task = self.lineTasks[self.nextLineTask]
        local runs = getValidRuns(self, task.a, task.b, task.distance,
                task.outside and isOutsideRingPoint or isRingPoint, task.scan, budget)
        if not runs then
            return false
        end
        for runIx, run in ipairs(runs) do
            local line = {
                key = (task.outside and 'out' or '') .. task.ix .. ':' .. runIx,
                outside = task.outside, distance = task.distance,
                sectionIx = task.ix,
                a = run.a, b = run.b,
                u = task.u, inward = task.inward,
                length = G.distance(run.a, run.b),
            }
            -- the ring is cut short near a corner, so only the first and the last run end in the corner
            line.cornerAtA = task.cornerAtA and runIx == 1
            line.cornerAtB = task.cornerAtB and runIx == #runs
            line.h = self:getLineHeading(line)
            table.insert(self.lines, line)
        end
        self.nextLineTask = self.nextLineTask + 1
    end
    return true
end

--- Travel heading on a line: the tractor drives on the field side. For a picker with the discharge node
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

--- Clips the row of a line, within the budget.
---@return boolean true when the row is built
function RockPickerDumpSites:buildRow(line, row, budget)
    line.rows = line.rows or {}
    if line.rows[row] ~= nil then
        return true
    end
    local up, down = RockPickerDumpSites.getLineEnds(line)
    local offset = G.scale(line.inward, row * self.params.rowDistance)
    local a, b = G.add(up, offset), G.add(down, offset)
    line.rowScans = line.rowScans or {}
    line.rowScans[row] = line.rowScans[row] or {}
    local runs = getValidRuns(self, a, b, line.distance, line.outside and isOutsideRingPoint or isRingPoint,
            line.rowScans[row], budget)
    if not runs then
        return false
    end
    -- the run closest to the downstream end
    line.rows[row] = runs[#runs] or false
    line.rowScans[row] = nil
    return true
end

--- The row line of a line: moved rowDistance x row further into the field and clipped again.
---@return table|nil {a, b} upstream to downstream, nil if no valid stretch
function RockPickerDumpSites:getRow(line, row)
    self:buildRow(line, row)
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

--- A necessary condition of the geometry check, without any engine call: every corner in the field (or within
--- the margin next to it, where that ground is allowed) and in no island.
local function areCornersPlausible(self, outlines)
    local field = self.field
    for _, outline in ipairs(outlines) do
        for _, p in ipairs(outline) do
            if not G.isPointInPolygon(field.boundary, p) and
                    not (field.outside and G.distanceToBoundary(field.boundary, p) <= field.outside.margin) then
                return false
            end
            for _, island in ipairs(field.islands or {}) do
                if G.isPointInPolygon(island, p) then
                    return false
                end
            end
        end
    end
    return true
end

--- (a) geometry: approach, pose and exit inside the field.
function RockPickerDumpSites:isDumpPointGeometryValid(line, D)
    local outlines = self:getDumpOutlines(line, D)
    return areCornersPlausible(self, outlines) and G.areOutlinesInsideField(outlines, self.field)
end

--- The ground next to the field changes (a vehicle leaves): check the rejected points again, also on the lines
--- on which no point ever passed. A line used up by dumps or given up (markLineFailed) stays closed.
function RockPickerDumpSites:forgetRejections()
    self.rejected = {}
    for _, line in ipairs(self.lines) do
        if line.exhausted == RockPickerDumpSites.NO_POINT and not line.used then
            line.exhausted = nil
        end
    end
end

--- Stones were dumped at this candidate: its line stays closed once it is used up.
function RockPickerDumpSites:markLineUsed(candidate)
    candidate.line.used = true
end

--- Point on a row at distance s from its upstream end.
local function getRowPoint(rowLine, h, s)
    return G.add(rowLine.a, G.scale(h, s))
end

--- Looks for the first (most downstream) valid dump point of a row, from cursor.s (nil: the downstream end) on.
---@param cursor table {s = number|nil}, keeps the place when the budget runs out
---@return boolean false when the budget ran out: call again with the same cursor
---@return number|nil s from the upstream end of the row
function RockPickerDumpSites:scanRow(line, row, cursor, budget)
    if not self:buildRow(line, row, budget) then
        return false
    end
    local rowLine = self:getRow(line, row)
    if not rowLine then
        return true
    end
    local length = G.distance(rowLine.a, rowLine.b)
    local s = math.min(cursor.s or length, length)
    while s >= 0 do
        if not self.failed[self:getPointKey(line, row, s)] then
            -- the exact point, the key of a failed candidate is rounded
            local exact = string.format('%s:%d:%.6f', line.key, row, s)
            if not self.rejected[exact] then
                if isOutOfBudget(budget) then
                    cursor.s = s
                    return false
                end
                spend(budget, 1)
                if self:isDumpPointGeometryValid(line, getRowPoint(rowLine, line.h, s)) then
                    return true, s
                end
                self.rejected[exact] = true
            end
        end
        s = s - RockPickerConstants.DUMP_POINT_STEP
    end
    return true
end

--- First (most downstream) valid dump point of a row, at or before maxS from the upstream end.
---@return number|nil s from the upstream end of the row
function RockPickerDumpSites:findDumpPointOnRow(line, row, maxS)
    local _, s = self:scanRow(line, row, { s = maxS })
    return s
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

--- Looks along a line for an existing STONE heap, once per line.
---@return boolean false when the budget ran out: call again
function RockPickerDumpSites:probeHeap(line, heapProbe, budget)
    if not heapProbe or line.heapS ~= nil then
        return true
    end
    local up = RockPickerDumpSites.getLineEnds(line)
    local s = line.heapProbeS or 0
    while s <= line.length do
        if isOutOfBudget(budget) then
            line.heapProbeS = s
            return false
        end
        spendCheap(budget)
        if heapProbe(G.add(up, G.scale(line.h, s))) then
            -- the most upstream heap counts: the next dump goes one spacing before it
            line.heapS = s
            return true
        end
        s = s + RockPickerConstants.HEAP_PROBE_STEP
    end
    line.heapS = false
    return true
end

--- Candidate lines ordered: the lines next to the field before the ones in it; then an existing heap first, then a corner at the downstream end, then the distance from
--- the given position to the downstream end.
---@param position table {x, y} of the picker
---@param heapProbe function|nil (point) -> true if a STONE heap is at the point
function RockPickerDumpSites:getOrderedLines(position, heapProbe)
    local ordered = {}
    for _, line in ipairs(self.lines) do
        if not line.exhausted then
            local _, down = RockPickerDumpSites.getLineEnds(line)
            self:probeHeap(line, heapProbe)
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

--- A search over all lines for the next candidate that passes the geometry check (a).
---@param position table picker position {x, y}
---@param heapProbe function|nil
---@return table search for stepSearch
function RockPickerDumpSites:startSearch(position, heapProbe)
    return { position = position, heapProbe = heapProbe }
end

--- A search on the line of a candidate, at or before distance before it on its row, else on the next rows.
---@return table search for stepSearch
function RockPickerDumpSites:startSearchOnLine(candidate, distance)
    return { line = candidate.line, row = candidate.row, cursor = { s = candidate.s - distance }, maxS = candidate.s - distance }
end

--- Continues a search within the budget.
---@return boolean done false when the budget ran out: call again with the same search
---@return table|nil candidate nil when done: no point passes
function RockPickerDumpSites:stepSearch(search, budget)
    if search.line then
        return self:stepLineSearch(search, budget)
    end
    if not search.lines then
        for _, line in ipairs(self.lines) do
            if not line.exhausted and not self:probeHeap(line, search.heapProbe, budget) then
                return false
            end
        end
        search.lines = self:getOrderedLines(search.position, search.heapProbe)
        search.lineIx, search.row = 1, 0
    end
    while search.lineIx <= #search.lines do
        local line = search.lines[search.lineIx]
        while search.row < RockPickerConstants.MAX_DUMP_ROWS do
            local maxS
            if search.row == 0 and line.heapS then
                maxS = line.heapS - self.params.spacing
            end
            if maxS == nil or maxS >= 0 then
                search.cursor = search.cursor or { s = maxS }
                local done, s = self:scanRow(line, search.row, search.cursor, budget)
                if not done then
                    return false
                end
                if s then
                    return true, self:makeCandidate(line, search.row, s)
                end
            end
            search.row, search.cursor = search.row + 1, nil
        end
        line.exhausted = RockPickerDumpSites.NO_POINT
        search.lineIx, search.row = search.lineIx + 1, 0
    end
    return true
end

function RockPickerDumpSites:stepLineSearch(search, budget)
    local line = search.line
    while search.row < RockPickerConstants.MAX_DUMP_ROWS do
        if search.maxS == nil or search.maxS >= 0 then
            local done, s = self:scanRow(line, search.row, search.cursor, budget)
            if not done then
                return false
            end
            if s then
                return true, self:makeCandidate(line, search.row, s)
            end
        end
        -- the row is used up, the next row starts again at its downstream end
        search.row = search.row + 1
        search.maxS, search.cursor = nil, {}
    end
    line.exhausted = true
    return true
end

--- The next candidate that passes the geometry check (a), skipping cached failures.
---@param position table picker position {x, y}
---@param heapProbe function|nil
---@return table|nil candidate
function RockPickerDumpSites:getNextCandidate(position, heapProbe)
    local _, candidate = self:stepSearch(self:startSearch(position, heapProbe))
    return candidate
end

--- The point after a dump at the candidate: one spacing before it on the same row, else the next row.
---@return table|nil candidate on the same line, nil if the line is used up
function RockPickerDumpSites:getNextPointOnLine(candidate)
    local _, next = self:stepSearch(self:startSearchOnLine(candidate, self.params.spacing))
    return next
end

--- The point after a failed candidate: one step before it on the same row, else the next row. So a point the
--- sweep rejects (the last heap is in its exit zone) moves on from there, not from the downstream end again.
---@return table|nil candidate on the same line, nil if the line is used up
function RockPickerDumpSites:getPointAfterFailed(candidate)
    local _, next = self:stepSearch(self:startSearchOnLine(candidate, RockPickerConstants.DUMP_POINT_STEP))
    return next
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

--- (b) land: points every LAND_CHECK_STEP over the heap footprint and the discharge line at the dump point.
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

--- Number of dump points of a line over all rows.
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

--- The session state of the field: the last used dump point, a later job goes on from it.
function RockPickerDumpSites.toSharedState(candidate)
    return { lineKey = candidate.line.key, row = candidate.row, s = candidate.s }
end

--- The search for the point after the session's one, for a later dump or job on a field that already has a dump.
---@return table|nil search for stepSearch, nil if the session's line is not there or used up
function RockPickerDumpSites:startSearchAfterSharedState(shared)
    if not shared then
        return nil
    end
    for _, line in ipairs(self.lines) do
        if line.key == shared.lineKey and not line.exhausted then
            return self:startSearchOnLine({ line = line, row = shared.row, s = shared.s }, self.params.spacing)
        end
    end
    return nil
end

--- The point after the session's one.
---@return table|nil candidate
function RockPickerDumpSites:getCandidateAfterSharedState(shared)
    local search = self:startSearchAfterSharedState(shared)
    if search then
        local _, candidate = self:stepSearch(search)
        return candidate
    end
end

function RockPickerDumpSites:getLines()
    return self.lines
end
