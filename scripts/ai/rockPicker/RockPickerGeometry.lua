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

--- Pure 2D geometry for the rock picker job. No engine calls, runs under luaunit.
---
--- Frame: x, y with y = -z of the game world (the same frame as State3D, counterclockwise).
--- A point or vector is a table {x = , y = }. A heading is a unit vector u.
--- Lateral offsets are "left" positive, as the game's local x axis of a vehicle points left.
--- Longitudinal offsets are "forward" positive.
---
--- A rig (tractor plus picker, hitch assumed straight) is described relative to the tractor's
--- AI direction node:
---   rig.boxes      list of {front, back, left, right} (one per body, front > back, left > right)
---   rig.work       {left, forward, width}  centre of the picker work area
---   rig.discharge  {left, forward, height} discharge node, height above the ground
---   rig.hitchToAxle  distance along the picker from the hitch to its wheel axle
---   rig.turningRadius
---@class RockPickerGeometry
RockPickerGeometry = {}
local G = RockPickerGeometry

local sqrt, abs, max, min, huge = math.sqrt, math.abs, math.max, math.min, math.huge
--- math.atan2 is gone in Lua 5.3+, math.atan(y, x) does not take two arguments in 5.2
local atan2 = math.atan2 or math.atan

------------------------------------------------------------------------------------------------------------------------
--- Vectors
------------------------------------------------------------------------------------------------------------------------
function G.vec(x, y)
    return { x = x, y = y }
end

function G.add(a, b)
    return { x = a.x + b.x, y = a.y + b.y }
end

function G.sub(a, b)
    return { x = a.x - b.x, y = a.y - b.y }
end

function G.scale(a, s)
    return { x = a.x * s, y = a.y * s }
end

function G.dot(a, b)
    return a.x * b.x + a.y * b.y
end

--- z component of the cross product a x b
function G.cross(a, b)
    return a.x * b.y - a.y * b.x
end

function G.length(a)
    return sqrt(a.x * a.x + a.y * a.y)
end

function G.distance(a, b)
    local dx, dy = a.x - b.x, a.y - b.y
    return sqrt(dx * dx + dy * dy)
end

function G.normalize(a)
    local l = G.length(a)
    if l < 1e-9 then
        return { x = 1, y = 0 }
    end
    return { x = a.x / l, y = a.y / l }
end

--- Unit vector to the left of heading u
function G.left(u)
    return { x = -u.y, y = u.x }
end

function G.fromAngle(a)
    return { x = math.cos(a), y = math.sin(a) }
end

function G.toAngle(u)
    return atan2(u.y, u.x)
end

function G.rotate(u, a)
    local c, s = math.cos(a), math.sin(a)
    return { x = u.x * c - u.y * s, y = u.x * s + u.y * c }
end

--- origin + forward * u + left * left(u)
function G.offset(origin, u, forward, left)
    return { x = origin.x + forward * u.x - left * u.y, y = origin.y + forward * u.y + left * u.x }
end

------------------------------------------------------------------------------------------------------------------------
--- Polygons
------------------------------------------------------------------------------------------------------------------------

--- Prepares a polygon (array of {x, y}) for repeated tests: bounding box and edges with their boxes.
---@return table {points, minX, maxX, minY, maxY, edges}
function G.preparePolygon(points)
    local p = { points = points, edges = {}, minX = huge, maxX = -huge, minY = huge, maxY = -huge }
    local n = #points
    for i = 1, n do
        local a, b = points[i], points[i % n + 1]
        p.minX, p.maxX = min(p.minX, a.x), max(p.maxX, a.x)
        p.minY, p.maxY = min(p.minY, a.y), max(p.maxY, a.y)
        table.insert(p.edges, { a = a, b = b,
                                minX = min(a.x, b.x), maxX = max(a.x, b.x),
                                minY = min(a.y, b.y), maxY = max(a.y, b.y) })
    end
    return p
end

--- Signed area, positive when counterclockwise.
function G.signedArea(points)
    local a, n = 0, #points
    for i = 1, n do
        local p, q = points[i], points[i % n + 1]
        a = a + p.x * q.y - q.x * p.y
    end
    return a / 2
end

--- Even-odd ray test.
---@param poly table prepared polygon or array of points
function G.isPointInPolygon(poly, p)
    local points = poly.points or poly
    if poly.minX and (p.x < poly.minX or p.x > poly.maxX or p.y < poly.minY or p.y > poly.maxY) then
        return false
    end
    local inside, n = false, #points
    local j = n
    for i = 1, n do
        local a, b = points[i], points[j]
        if (a.y > p.y) ~= (b.y > p.y) then
            local x = a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y)
            if p.x < x then
                inside = not inside
            end
        end
        j = i
    end
    return inside
end

local function orientation(a, b, c)
    return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
end

local function onSegment(a, b, p)
    return min(a.x, b.x) - 1e-9 <= p.x and p.x <= max(a.x, b.x) + 1e-9 and
            min(a.y, b.y) - 1e-9 <= p.y and p.y <= max(a.y, b.y) + 1e-9
end

--- Do segments ab and cd intersect (touching counts)?
function G.segmentsIntersect(a, b, c, d)
    local o1, o2 = orientation(a, b, c), orientation(a, b, d)
    local o3, o4 = orientation(c, d, a), orientation(c, d, b)
    if ((o1 > 0 and o2 < 0) or (o1 < 0 and o2 > 0)) and ((o3 > 0 and o4 < 0) or (o3 < 0 and o4 > 0)) then
        return true
    end
    if abs(o1) < 1e-9 and onSegment(a, b, c) then return true end
    if abs(o2) < 1e-9 and onSegment(a, b, d) then return true end
    if abs(o3) < 1e-9 and onSegment(c, d, a) then return true end
    if abs(o4) < 1e-9 and onSegment(c, d, b) then return true end
    return false
end

--- Does any edge of the prepared polygon cross the closed outline (array of points)?
local function polygonCrossesOutline(poly, outline)
    local n = #outline
    local oMinX, oMaxX, oMinY, oMaxY = huge, -huge, huge, -huge
    for i = 1, n do
        local p = outline[i]
        oMinX, oMaxX = min(oMinX, p.x), max(oMaxX, p.x)
        oMinY, oMaxY = min(oMinY, p.y), max(oMaxY, p.y)
    end
    for _, e in ipairs(poly.edges) do
        if not (e.maxX < oMinX or e.minX > oMaxX or e.maxY < oMinY or e.minY > oMaxY) then
            for i = 1, n do
                if G.segmentsIntersect(e.a, e.b, outline[i], outline[i % n + 1]) then
                    return true
                end
            end
        end
    end
    return false
end

--- Is the convex outline (array of points, for instance a box) completely inside the field, that is
--- inside the boundary and outside every island?
---@param outline table array of {x, y}
---@param field table {boundary = prepared polygon, islands = {prepared polygons}}
---@return boolean
function G.isOutlineInsideField(outline, field)
    for _, p in ipairs(outline) do
        if not G.isPointInPolygon(field.boundary, p) then
            return false
        end
    end
    if polygonCrossesOutline(field.boundary, outline) then
        return false
    end
    for _, island in ipairs(field.islands or {}) do
        for _, p in ipairs(outline) do
            if G.isPointInPolygon(island, p) then
                return false
            end
        end
        if polygonCrossesOutline(island, outline) then
            return false
        end
        -- an island completely inside the outline
        if G.isPointInPolygon(outline, island.points[1]) then
            return false
        end
    end
    return true
end

--- Is the whole list of outlines inside the field?
function G.areOutlinesInsideField(outlines, field)
    for _, o in ipairs(outlines) do
        if not G.isOutlineInsideField(o, field) then
            return false
        end
    end
    return true
end

function G.pointToSegmentDistance(p, a, b)
    local ab = G.sub(b, a)
    local l2 = G.dot(ab, ab)
    local t = 0
    if l2 > 1e-12 then
        t = math.max(0, math.min(1, G.dot(G.sub(p, a), ab) / l2))
    end
    return G.distance(p, G.add(a, G.scale(ab, t)))
end

--- Distance from p to the closest edge of the polygon (prepared or plain).
function G.distanceToBoundary(poly, p)
    local d = huge
    if poly.edges then
        for _, e in ipairs(poly.edges) do
            d = min(d, G.pointToSegmentDistance(p, e.a, e.b))
        end
    else
        local n = #poly
        for i = 1, n do
            d = min(d, G.pointToSegmentDistance(p, poly[i], poly[i % n + 1]))
        end
    end
    return d
end

--- Distance along the ray from p in direction u to the first crossing with the polygon outline.
---@return number distance, math.huge when the ray does not hit the polygon
function G.rayDistanceToBoundary(poly, p, u)
    local best = huge
    local edges = poly.edges or G.preparePolygon(poly).edges
    for _, e in ipairs(edges) do
        local r = u
        local s = G.sub(e.b, e.a)
        local denom = G.cross(r, s)
        if abs(denom) > 1e-12 then
            local qp = G.sub(e.a, p)
            local t = G.cross(qp, s) / denom
            local v = G.cross(qp, r) / denom
            if t >= 0 and v >= -1e-9 and v <= 1 + 1e-9 then
                best = min(best, t)
            end
        end
    end
    return best
end

------------------------------------------------------------------------------------------------------------------------
--- Boxes
------------------------------------------------------------------------------------------------------------------------

--- Corners of a box in a pose frame (origin, heading u).
---@param back number longitudinal coordinate of the back side
---@param front number longitudinal coordinate of the front side
---@param right number lateral coordinate of the right side (left positive)
---@param left number lateral coordinate of the left side
function G.makeBox(origin, u, back, front, right, left)
    return {
        G.offset(origin, u, back, right),
        G.offset(origin, u, front, right),
        G.offset(origin, u, front, left),
        G.offset(origin, u, back, left),
    }
end

--- Total bounds of the rig boxes.
function G.getRigBounds(rig)
    local b = { front = -huge, back = huge, left = -huge, right = huge }
    for _, box in ipairs(rig.boxes) do
        b.front, b.back = max(b.front, box.front), min(b.back, box.back)
        b.left, b.right = max(b.left, box.left), min(b.right, box.right)
    end
    return b
end

function G.getRigLength(rig)
    local b = G.getRigBounds(rig)
    return b.front - b.back
end

function G.getRigWidth(rig)
    local b = G.getRigBounds(rig)
    return b.left - b.right
end

--- Outlines of the rig boxes when the tractor direction node is at T with heading u.
function G.getRigOutlines(rig, T, u, buffer)
    buffer = buffer or 0
    local outlines = {}
    for _, box in ipairs(rig.boxes) do
        table.insert(outlines, G.makeBox(T, u, box.back - buffer, box.front + buffer,
                box.right - buffer, box.left + buffer))
    end
    return outlines
end

--- Outlines covering the rig while it drives straight from T0 forward by distance d (d >= 0).
function G.getSweptRigOutlines(rig, T0, u, d, buffer)
    buffer = buffer or 0
    local outlines = {}
    for _, box in ipairs(rig.boxes) do
        table.insert(outlines, G.makeBox(T0, u, box.back - buffer, d + box.front + buffer,
                box.right - buffer, box.left + buffer))
    end
    return outlines
end

--- The area the rig needs to leave forward when the work-area centre reached the lane end (tractor at T):
--- (turning radius + rig length) long from the lane end and (rig width + turning radius) wide, widened toward
--- the side of the turn (E3). It also covers the rig itself at T.
---@param turnLeft boolean widen to the left (true) or to the right
function G.getExitZone(rig, T, u, turnLeft, buffer)
    buffer = buffer or 0
    local b = G.getRigBounds(rig)
    local r = rig.turningRadius
    local right, left = b.right - buffer, b.left + buffer
    if turnLeft then
        left = left + r
    else
        right = right - r
    end
    local laneEnd = rig.work and rig.work.forward or 0
    local front = math.max(b.front + r, laneEnd + r + (b.front - b.back))
    return G.makeBox(T, u, b.back - buffer, front + buffer, right, left)
end

------------------------------------------------------------------------------------------------------------------------
--- Rig poses
------------------------------------------------------------------------------------------------------------------------

--- Pose of the tractor direction node when the work-area centre is at P and the heading is u (C8).
--- The offset is the measured work-area centre in the tractor frame, so centred, side-offset and towed
--- pickers all work the same way.
function G.getTractorPositionForWorkPoint(P, u, workOffset)
    return G.offset(P, u, -workOffset.forward, -workOffset.left)
end

--- Pose of the tractor direction node when the discharge node is at D and the heading is u.
function G.getTractorPositionForDischargePoint(D, u, discharge)
    return G.offset(D, u, -discharge.forward, -discharge.left)
end

--- Lead-in length: max(4 m, 2.5 x hitch to axle distance) (E6).
function G.getLeadInLength(hitchToAxle)
    return max(RockPickerConstants.MIN_LEAD_IN, RockPickerConstants.LEAD_IN_HITCH_FACTOR * (hitchToAxle or 0))
end

------------------------------------------------------------------------------------------------------------------------
--- Heaps (E2)
------------------------------------------------------------------------------------------------------------------------

--- Radius of a cone heap with the top at height h and the given surface angle.
function G.getHeapRadius(height, maxSurfaceAngle)
    return height / math.tan(maxSurfaceAngle)
end

--- Forward distance a rig needs to turn at radius r until it is the lateral distance to the side.
function G.getExitForwardDistance(r, lateral)
    if lateral >= r then
        -- more than a quarter circle: the forward distance stops growing at r
        return r
    end
    return sqrt(r * r - (r - lateral) * (r - lateral))
end

--- Distance between two dump points on a line (E2): discharge node to tractor front + forward distance
--- to turn the rig box clear of the heap + heap radius + buffer.
---@param nodeToFront number distance from the discharge node to the front of the rig, rig straight
---@param pickerHalfWidth number half width of the picker body
function G.getDumpSpacing(nodeToFront, r, heapRadius, pickerHalfWidth)
    local lateral = heapRadius + pickerHalfWidth + RockPickerConstants.EXIT_LATERAL_BUFFER
    return nodeToFront + G.getExitForwardDistance(r, lateral) + heapRadius + RockPickerConstants.HEAP_BUFFER
end

--- Distance between two dump rows (E2).
function G.getDumpRowDistance(heapRadius)
    return 2 * heapRadius + RockPickerConstants.HEAP_BUFFER
end


------------------------------------------------------------------------------------------------------------------------
--- Straight sections of a closed boundary
------------------------------------------------------------------------------------------------------------------------

--- Splits a closed boundary into straight sections: a section grows while every vertex in between stays
--- within the tolerance of the chord. The field boundaries of CP have many short edges, so this merges
--- nearly collinear edges.
---@param points table array of {x, y}, closed implicitly
---@param tolerance number m
---@return table array of {a, b, u (unit direction), length, startIx, endIx}
function G.getStraightSections(points, tolerance)
    local n = #points
    local sections = {}
    if n < 3 then
        return sections
    end
    -- start at the vertex with the sharpest turn so a section does not start in the middle of a straight edge
    local startIx, sharpest = 1, -1
    for i = 1, n do
        local p, c, q = points[(i - 2) % n + 1], points[i], points[i % n + 1]
        local u1, u2 = G.normalize(G.sub(c, p)), G.normalize(G.sub(q, c))
        local turn = 1 - G.dot(u1, u2)
        if turn > sharpest then
            sharpest, startIx = turn, i
        end
    end
    local i = 0
    while i < n do
        local aIx = (startIx + i - 1) % n + 1
        local a = points[aIx]
        local j = i + 1
        -- extend the chord while all vertices between stay within the tolerance
        while j + 1 <= n do
            local candidate = points[(startIx + j) % n + 1]
            local ok = true
            for k = i + 1, j do
                local p = points[(startIx + k - 1) % n + 1]
                if G.pointToSegmentDistance(p, a, candidate) > tolerance then
                    ok = false
                    break
                end
            end
            if not ok then
                break
            end
            j = j + 1
        end
        local bIx = (startIx + j - 1) % n + 1
        local b = points[bIx]
        local d = G.sub(b, a)
        local l = G.length(d)
        if l > 1e-6 then
            table.insert(sections, { a = a, b = b, u = G.normalize(d), length = l, startIx = aIx, endIx = bIx })
        end
        i = j
    end
    return sections
end

--- Turn angle (radians, 0..pi) between two consecutive headings.
function G.getTurnAngle(u1, u2)
    local c = math.max(-1, math.min(1, G.dot(u1, u2)))
    return math.acos(c)
end

--- Shortest distance between the segments ab and cd.
function G.segmentToSegmentDistance(a, b, c, d)
    if G.segmentsIntersect(a, b, c, d) then
        return 0
    end
    return math.min(G.pointToSegmentDistance(a, c, d), G.pointToSegmentDistance(b, c, d),
            G.pointToSegmentDistance(c, a, b), G.pointToSegmentDistance(d, a, b))
end
