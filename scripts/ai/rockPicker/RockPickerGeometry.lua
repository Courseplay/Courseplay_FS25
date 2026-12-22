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

--- The outline grown by m at every corner (along both edges that meet there): a convex outline in order.
local function inflateOutline(outline, m)
    local n, out = #outline, {}
    for i = 1, n do
        local p, a, b = outline[i], outline[(i - 2) % n + 1], outline[i % n + 1]
        local da, db = G.sub(p, a), G.sub(p, b)
        local la, lb = G.length(da), G.length(db)
        local q = { x = p.x, y = p.y }
        if la > 1e-9 then q = G.add(q, G.scale(da, m / la)) end
        if lb > 1e-9 then q = G.add(q, G.scale(db, m / lb)) end
        table.insert(out, q)
    end
    return out
end

--- Every edge point of the outline, OUTSIDE_SAMPLE_SPACING apart, the corners first (most outlines that do not fit
--- fail there); check(p) false ends it with false.
local function eachPoint(points, check)
    local step = RockPickerConstants.OUTSIDE_SAMPLE_SPACING
    local n = #points
    for k = 1, n do
        if not check(points[k]) then
            return false
        end
    end
    for k = 1, n do
        local a, b = points[k], points[k % n + 1]
        local l = G.distance(a, b)
        local m = math.max(1, math.ceil(l / step))
        for j = 0, m - 1 do
            if not check(G.add(a, G.scale(G.sub(b, a), j / m))) then
                return false
            end
        end
    end
    return true
end

--- The ground and objects next to the field under the outline grown by OUTSIDE_PLAN_MARGIN, as the real rig swings
--- wider than planned (bench E: the picker 12 degrees less behind the turn than the trailer model, about 1.2 m at its
--- corners). Points in the field are not asked.
local function isGrownOutlineOnClearGround(outline, field)
    local o = field.outside
    return eachPoint(inflateOutline(outline, RockPickerConstants.OUTSIDE_PLAN_MARGIN or 0), function(p)
        return G.isPointInPolygon(field.boundary, p) or o.isGroundOk(p)
    end)
end

--- Is any corner of the outline within OUTSIDE_PLAN_MARGIN (times the corner diagonal) of the boundary? Cheap: the
--- grown outline can leave the field only then.
local function isNearTheBoundary(outline, field)
    local m = (RockPickerConstants.OUTSIDE_PLAN_MARGIN or 0) * math.sqrt(2)
    if m <= 0 then
        return false
    end
    local b = field.boundary
    local minX, maxX, minY, maxY = math.huge, -math.huge, math.huge, -math.huge
    for _, p in ipairs(outline) do
        minX, maxX = math.min(minX, p.x), math.max(maxX, p.x)
        minY, maxY = math.min(minY, p.y), math.max(maxY, p.y)
    end
    if minX - m > b.minX and maxX + m < b.maxX and minY - m > b.minY and maxY + m < b.maxY then
        -- the bounding box test alone is not enough for a concave field: check the edges near the outline
        for _, e in ipairs(b.edges) do
            if e.maxX >= minX - m and e.minX <= maxX + m and e.maxY >= minY - m and e.minY <= maxY + m then
                return true
            end
        end
        return false
    end
    return true
end

local function isOutlineOnDrivableGround(outline, field)
    local o = field.outside
    -- the planned outline within the margin of the field
    if not eachPoint(outline, function(p)
        return G.isPointInPolygon(field.boundary, p) or G.distanceToBoundary(field.boundary, p) <= o.margin
    end) then
        return false
    end
    if not o.isGroundOk then
        return true
    end
    return isGrownOutlineOnClearGround(outline, field)
end

--- Is the convex outline (array of points, for instance a box) completely inside the field, that is
--- inside the boundary and outside every island?
---@param outline table array of {x, y}
---@param field table {boundary = prepared polygon, islands = {prepared polygons}}
---@return boolean
function G.isOutlineInsideField(outline, field)
    local inside = true
    for _, p in ipairs(outline) do
        if not G.isPointInPolygon(field.boundary, p) then
            inside = false
            break
        end
    end
    if inside and polygonCrossesOutline(field.boundary, outline) then
        inside = false
    end
    if not inside and not (field.outside and isOutlineOnDrivableGround(outline, field)) then
        return false
    end
    if inside and field.outside and field.outside.isObjectFree and isNearTheBoundary(outline, field) and
            not eachPoint(inflateOutline(outline, RockPickerConstants.OUTSIDE_PLAN_MARGIN or 0), function(p)
                return G.isPointInPolygon(field.boundary, p) or field.outside.isObjectFree(p)
            end) then
        -- planned in the field, but the real rig swings up to OUTSIDE_PLAN_MARGIN wider: no object may stand where
        -- it can reach next to the field (a creek 0.8 m outside a U-turn planned 0.2 m inside). Objects only: land
        -- the farm may not use or another field there is no collision, and the stones at the edge stay reachable.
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

--- Outlines of the rig with the towed bodies turned about the hitch: the tractor box at heading u, every other
--- box (the picker) at the picker heading uTrailer around rig.hitch (its position in the tractor frame of the
--- straight rig). The rig is straight when uTrailer or rig.hitch is nil.
function G.getRigOutlinesWithTrailer(rig, T, u, uTrailer, buffer)
    buffer = buffer or 0
    local hitch = rig.hitch
    if not hitch or not uTrailer then
        return G.getRigOutlines(rig, T, u, buffer)
    end
    local H = G.offset(T, u, hitch.forward, hitch.left)
    local outlines = {}
    for i, box in ipairs(rig.boxes) do
        if i == 1 then
            table.insert(outlines, G.makeBox(T, u, box.back - buffer, box.front + buffer,
                    box.right - buffer, box.left + buffer))
        else
            -- in the hitch frame of the straight rig, then turned to the picker heading
            table.insert(outlines, G.makeBox(H, uTrailer, box.back - hitch.forward - buffer,
                    box.front - hitch.forward + buffer, box.right - hitch.left - buffer, box.left - hitch.left + buffer))
        end
    end
    return outlines
end

--- Sets tTrailer on the points of a path (x, y, t, pure frame) for a towed body hitchLength behind: the same
--- recursion as State3D:getNextTrailerHeading (State3D.lua:180-186) that the pathfinder uses for its paths.
---@param tTrailer number picker heading at the first point
function G.setTrailerHeadings(points, hitchLength, tTrailer)
    if #points == 0 then
        return points
    end
    points[1].tTrailer = tTrailer or points[1].t
    for i = 1, #points - 1 do
        local a, b = points[i], points[i + 1]
        local d = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
        b.tTrailer = hitchLength and hitchLength > 0 and (a.tTrailer + d / hitchLength * math.sin(a.t - a.tTrailer)) or b.t
    end
    return points
end

--- Trailer model with the measured hitch (rig.hitch, in the tractor frame) and drawbar (rig.hitchToAxle): the picker
--- axle follows the hitch point at the drawbar length (a pursuit curve, exact for any step), so an off-axle hitch
--- (Degelman: 0.77 m behind the direction node, Rig: log line of scatter-1221-d) is modelled, not only one at the
--- direction node as in setTrailerHeadings. Sets tTrailer (the picker heading) on each point {x, y, t}.
---@param tTrailer number picker heading at the first point, default the tractor heading
function G.simulateTrailer(rig, points, tTrailer)
    if #points == 0 then
        return points
    end
    local hitch = rig.hitch or { forward = 0, left = 0 }
    local L = rig.hitchToAxle or 0
    local first = points[1]
    first.tTrailer = tTrailer or first.t
    if L <= 0 then
        for _, n in ipairs(points) do
            n.tTrailer = n.t
        end
        return points
    end
    local H = G.offset(first, G.fromAngle(first.t), hitch.forward, hitch.left)
    local A = G.offset(H, G.fromAngle(first.tTrailer), -L, 0)
    for i = 2, #points do
        local n = points[i]
        H = G.offset(n, G.fromAngle(n.t), hitch.forward, hitch.left)
        local d = G.sub(H, A)
        local l = G.length(d)
        if l > 1e-9 then
            local dir = G.scale(d, 1 / l)
            A = G.sub(H, G.scale(dir, L))
            n.tTrailer = G.toAngle(dir)
        else
            n.tTrailer = points[i - 1].tTrailer
        end
    end
    return points
end

--- Work-area centre with the tractor at T, u and the picker at heading uTrailer: rig.work is measured with the rig
--- straight, so in the picker frame it is rig.work minus the hitch.
function G.getWorkCentre(rig, T, u, uTrailer)
    local w, hitch = rig.work, rig.hitch
    if not hitch or not uTrailer then
        return G.offset(T, u, w.forward, w.left)
    end
    local H = G.offset(T, u, hitch.forward, hitch.left)
    return G.offset(H, uTrailer, w.forward - hitch.forward, w.left - hitch.left)
end

--- The trailer model along a tractor path, then straight on to T0 at heading h: the work-area centre and the
--- picker heading when the tractor reaches T0 (where the work area should be over the lane's first cell).
---@return table work-area centre
---@return number picker heading
function G.getWorkCentreAfterStraight(rig, points, T0, h, tTrailer)
    local path = {}
    for _, n in ipairs(points) do
        table.insert(path, { x = n.x, y = n.y, t = n.t })
    end
    local last = path[#path]
    local d = G.distance(last, T0)
    local n = math.max(1, math.ceil(d))
    local t = G.toAngle(h)
    for i = 1, n do
        local q = G.add(last, G.scale(G.sub(T0, last), i / n))
        table.insert(path, { x = q.x, y = q.y, t = t })
    end
    G.simulateTrailer(rig, path, tTrailer)
    local e = path[#path]
    return G.getWorkCentre(rig, e, G.fromAngle(e.t), G.fromAngle(e.tTrailer)), e.tTrailer
end

--- Smallest turn from heading a to heading b (unit vectors), radians, 0..pi.
function G.getHeadingChange(a, b)
    return abs(atan2(G.cross(a, b), G.dot(a, b)))
end

--- Cheap approach cost from a pose to a goal pose (findings F9): the straight distance plus the arcs of turning
--- first towards the goal and then into the goal heading, each at the turning radius. O(1), no Dubins solution;
--- used to rank every lane, the exact (Dubins) length only for the few cheapest.
function G.getApproachCost(p, u, goal, h, turningRadius)
    local d = G.sub(goal, p)
    local dist = G.length(d)
    if dist < 1e-6 then
        return turningRadius * G.getHeadingChange(u, h)
    end
    local toGoal = G.scale(d, 1 / dist)
    return dist + turningRadius * (G.getHeadingChange(u, toGoal) + G.getHeadingChange(toGoal, h))
end

--- A prepared polygon (12 corners) that contains the disc of radius r around c: a known heap as an island of
--- the field the lanes are planned in, so that no lead-in, lane or exit zone touches it.
function G.makeHeapPolygon(c, r)
    local n = 12
    local R = r / math.cos(math.pi / n)
    local points = {}
    for i = 0, n - 1 do
        local a = 2 * math.pi * i / n
        table.insert(points, { x = c.x + R * math.cos(a), y = c.y + R * math.sin(a) })
    end
    return G.preparePolygon(points)
end

--- The field with every heap disc as one more island (the field itself is not changed).
---@param field table {boundary, islands}
---@param heaps table array of heap centres
---@param r number disc radius
function G.addHeapIslands(field, heaps, r)
    local islands = {}
    for _, island in ipairs(field.islands or {}) do
        table.insert(islands, island)
    end
    for _, h in ipairs(heaps or {}) do
        table.insert(islands, G.makeHeapPolygon(h, r))
    end
    return { boundary = field.boundary, islands = islands, outside = field.outside }
end

--- The field without the ground next to it: the work strip of a pass stays in the field itself.
function G.withoutOutside(field)
    if not field.outside then
        return field
    end
    return { boundary = field.boundary, islands = field.islands }
end

--- Does the convex outline (array of points) touch the disc of radius r around c?
function G.outlineIntersectsCircle(outline, c, r)
    if G.isPointInPolygon(outline, c) then
        return true
    end
    local n = #outline
    for i = 1, n do
        if G.pointToSegmentDistance(c, outline[i], outline[i % n + 1]) <= r then
            return true
        end
    end
    return false
end

--- A node validator for the pathfinder (PathfinderContext nodeValidator): a node is valid when the whole rig
--- (tractor box, picker box turned to the node's picker heading) is inside the field and off every heap disc.
---@param rig table measured rig
---@param options table
---   field          {boundary, islands} or nil: no field check
---   heaps          array of {x, y} heap centres (pure frame)
---   heapRadius     m, the disc of a heap (radius plus clearance)
---   exempt         array of {point, radius, heaps, alongPath}: the heaps in the set `heaps` (heap -> true) do not
---                  count for a node closer than radius to point (and, with alongPath, less than radius along the
---                  path, node.d). The start of a path after a dump (the fresh heap under the back of the picker,
---                  the rig drives away from it) and the end of a path to a dump at an existing heap.
---   maxArticulation radians, a picker heading further than this from the tractor heading is not trusted
---@return function (node, ignoreTrailer) -> boolean, node in the State3D frame (x, y = -z, t, tTrailer, d)
--- Is p inside the field and farther than r from its boundary and from every island (bounding boxes first)?
function G.isFarInsideField(field, p, r)
    local b = field.boundary
    if p.x - r < b.minX or p.x + r > b.maxX or p.y - r < b.minY or p.y + r > b.maxY then
        return false
    end
    for _, e in ipairs(b.edges) do
        if e.maxX >= p.x - r and e.minX <= p.x + r and e.maxY >= p.y - r and e.minY <= p.y + r and
                G.pointToSegmentDistance(p, e.a, e.b) <= r then
            return false
        end
    end
    for _, island in ipairs(field.islands or {}) do
        if island.maxX >= p.x - r and island.minX <= p.x + r and island.maxY >= p.y - r and island.minY <= p.y + r then
            return false
        end
    end
    return G.isPointInPolygon(b, p)
end

--- The farthest any point of the rig can be from the direction node, the picker turned about the hitch.
function G.getRigReach(rig)
    local reach = 0
    local hitch = rig.hitch
    for i, box in ipairs(rig.boxes) do
        for _, f in ipairs({ box.front, box.back }) do
            for _, l in ipairs({ box.left, box.right }) do
                if i == 1 or not hitch then
                    reach = max(reach, sqrt(f * f + l * l))
                else
                    local hf, hl = f - hitch.forward, l - hitch.left
                    reach = max(reach, sqrt(hitch.forward ^ 2 + hitch.left ^ 2) + sqrt(hf * hf + hl * hl))
                end
            end
        end
    end
    return reach
end

function G.createRigNodeValidator(rig, options)
    local field, heaps, heapRadius = options.field, options.heaps or {}, options.heapRadius or 0
    local exempt = options.exempt or {}
    local maxArticulation = options.maxArticulation or math.pi / 2
    -- most nodes are well inside the field: one point check instead of the rig outlines
    local reach = G.getRigReach(rig)
    local function isExempt(h, T, d)
        for _, e in ipairs(exempt) do
            -- the analytic nodes of the pathfinder carry d = 0: only the distance counts for them
            if e.heaps[h] and G.distance(T, e.point) < e.radius and
                    (not e.alongPath or not d or d <= 0 or d < e.radius) then
                return true
            end
        end
        return false
    end
    -- options.stats: counts of the checks and the rejects by cause, for the log of a failed search
    local stats = options.stats
    return function(node, ignoreTrailer)
        if stats then
            stats.calls = stats.calls + 1
        end
        local T = { x = node.x, y = node.y }
        local u = G.fromAngle(node.t)
        local uTrailer
        if not ignoreTrailer and node.tTrailer then
            local d = node.t - node.tTrailer
            -- angle difference in -pi..pi
            d = (d + math.pi) % (2 * math.pi) - math.pi
            if abs(d) <= maxArticulation then
                uTrailer = G.fromAngle(node.tTrailer)
            end
        end
        local outlines = G.getRigOutlinesWithTrailer(rig, T, u, uTrailer, 0)
        if field and not G.isFarInsideField(field, T, reach) and not G.areOutlinesInsideField(outlines, field) then
            if stats then
                stats.outsideField = stats.outsideField + 1
            end
            return false
        end
        for _, h in ipairs(heaps) do
            for _, o in ipairs(outlines) do
                if G.outlineIntersectsCircle(o, h, heapRadius) then
                    if isExempt(h, T, node.d) then
                        break
                    end
                    if stats then
                        stats.onHeap = stats.onHeap + 1
                    end
                    return false
                end
            end
        end
        return true
    end
end

--- The heaps (set) whose disc of radius r touches the straight rig at T, u.
function G.getHeapsUnderRig(rig, T, u, heaps, r)
    local set = {}
    for _, h in ipairs(heaps) do
        for _, o in ipairs(G.getRigOutlines(rig, T, u, 0)) do
            if G.outlineIntersectsCircle(o, h, r) then
                set[h] = true
                break
            end
        end
    end
    return set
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

-- points on the U-turn half circle for the trailer simulation: 1 degree (0.14 m at an 8 m radius), as the pulled
-- trailer model depends on the step and the driven course has waypoints about 1 m apart or closer
local UTURN_STEPS = 180

--- Extents (in the frame of the tractor at the start, x forward, y left) of the rig in a U-turn of the turning
--- radius to one side: the tractor on the half circle, the picker pulled behind it as makeCheckedCourse models the
--- driven course (simulateTrailer), and the rig straight after the turn. 1 degree steps plus 0.1 m. Computed once per
--- rig and side.
function G.getUTurnExtents(rig, turnLeft)
    rig.uTurnExtents = rig.uTurnExtents or {}
    local key = turnLeft and 'left' or 'right'
    if rig.uTurnExtents[key] then
        return rig.uTurnExtents[key]
    end
    local r, side = rig.turningRadius, turnLeft and 1 or -1
    local points = {}
    for k = 0, UTURN_STEPS do
        local phi = math.pi * k / UTURN_STEPS
        table.insert(points, { x = r * math.sin(phi), y = side * (r - r * math.cos(phi)), t = side * phi })
    end
    G.simulateTrailer(rig, points, 0)
    local e = { back = huge, front = -huge, right = huge, left = -huge }
    local function add(outlines)
        for _, o in ipairs(outlines) do
            for _, q in ipairs(o) do
                e.back, e.front = min(e.back, q.x), max(e.front, q.x)
                e.right, e.left = min(e.right, q.y), max(e.left, q.y)
            end
        end
    end
    for _, n in ipairs(points) do
        add(G.getRigOutlinesWithTrailer(rig, n, G.fromAngle(n.t), G.fromAngle(n.tTrailer), 0))
    end
    local last = points[#points]
    add(G.getRigOutlines(rig, last, G.fromAngle(last.t), 0))
    local margin = 0.1
    e.back, e.front, e.right, e.left = e.back - margin, e.front + margin, e.right - margin, e.left + margin
    rig.uTurnExtents[key] = e
    return e
end

--- The rig boxes along the U-turn (getUTurnExtents) every 15 degrees and straight after it, placed at T, u: what
--- the obstacle sweep checks at a lane end (the exit zone box around all of it would count a tree on the lane line
--- 15 m ahead, which the turn does not reach).
function G.getUTurnOutlines(rig, T, u, turnLeft, buffer)
    buffer = buffer or 0
    rig.uTurnOutlines = rig.uTurnOutlines or {}
    local key = (turnLeft and 'left' or 'right') .. buffer
    local local_ = rig.uTurnOutlines[key]
    if not local_ then
        local r, side = rig.turningRadius, turnLeft and 1 or -1
        local points = {}
        for k = 0, UTURN_STEPS do
            local phi = math.pi * k / UTURN_STEPS
            table.insert(points, { x = r * math.sin(phi), y = side * (r - r * math.cos(phi)), t = side * phi })
        end
        G.simulateTrailer(rig, points, 0)
        local_ = {}
        for k, n in ipairs(points) do
            if (k - 1) % (UTURN_STEPS / 12) == 0 then
                for _, o in ipairs(G.getRigOutlinesWithTrailer(rig, n, G.fromAngle(n.t), G.fromAngle(n.tTrailer), buffer)) do
                    table.insert(local_, o)
                end
            end
        end
        local last = points[#points]
        for _, o in ipairs(G.getRigOutlines(rig, last, G.fromAngle(last.t), buffer)) do
            table.insert(local_, o)
        end
        rig.uTurnOutlines[key] = local_
    end
    local outlines = {}
    for _, o in ipairs(local_) do
        local placed = {}
        for _, q in ipairs(o) do
            table.insert(placed, G.offset(T, u, q.x, q.y))
        end
        table.insert(outlines, placed)
    end
    return outlines
end

--- Via poses for forward only manoeuvres from start {x, y, t} to goal {x, y, t} (radius r): the pose after a
--- U-turn to either side, at once or after a straight of 8 or 16 m (a heading reversal close to the start, the
--- turn on the open side), and the goal pulled back along its heading by 10 and 20 m (room to line up). A path
--- goes start -> via -> goal, each leg any Dubins word.
---@return table[] {x, y, t}
function G.getManeuverVias(start, goal, r)
    local vias = {}
    local u = G.fromAngle(start.t)
    for _, a in ipairs({ 0, 8, 16 }) do
        for _, side in ipairs({ 1, -1 }) do
            local p = G.offset(start, u, a, side * 2 * r)
            table.insert(vias, { x = p.x, y = p.y, t = start.t + math.pi })
        end
    end
    local h = G.fromAngle(goal.t)
    for _, b in ipairs({ 10, 20 }) do
        local p = G.offset(goal, h, -b, 0)
        table.insert(vias, { x = p.x, y = p.y, t = goal.t })
    end
    return vias
end

--- The area the rig needs to turn back after the work-area centre reached the lane end (tractor at T): the U-turn
--- to the side of the turn (getUTurnExtents), and forward at least (turning radius + rig length) from the lane end
--- (E3). It also covers the rig at T.
--- Before (scatter-1221-b/c, field 44): the zone was one turning radius wide, a quarter turn. A pass ended in the
--- narrowing south end of the field, where the forward only rig could not turn back inside the field: every search
--- from there failed (maxDistance 30 to 33 m whatever the goal) and the job left the rest of the field.
---@param turnLeft boolean the side of the turn
function G.getExitZone(rig, T, u, turnLeft, buffer)
    buffer = buffer or 0
    local b = G.getRigBounds(rig)
    local e = G.getUTurnExtents(rig, turnLeft)
    local r = rig.turningRadius
    local laneEnd = rig.work and rig.work.forward or 0
    local front = max(b.front + r, laneEnd + r + (b.front - b.back), e.front)
    return G.makeBox(T, u, min(b.back, e.back) - buffer, front + buffer, min(b.right, e.right) - buffer,
            max(b.left, e.left) + buffer)
end

--- Can the rig at T, u turn back inside the field (the U-turn of the exit zone fits to one side)?
function G.canTurnBack(rig, T, u, field, buffer)
    for _, turnLeft in ipairs({ true, false }) do
        if G.isOutlineInsideField(G.getExitZone(rig, T, u, turnLeft, buffer), field) then
            return true
        end
    end
    return false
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
--- The lead-in is never shorter than the lowering distance: the picker is lowered on the lead-in and must be down
--- at the first stone cell.
---@param loweringDistance number|nil m, see AIDriveStrategyRockPicker:getLoweringDistance
function G.getLeadInLength(hitchToAxle, loweringDistance)
    return max(RockPickerConstants.MIN_LEAD_IN, RockPickerConstants.LEAD_IN_HITCH_FACTOR * (hitchToAxle or 0),
            loweringDistance or 0)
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
