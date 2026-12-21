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

--- Deterministic sequential swath ordering for Courseplay.
--- Orders detected field swaths as:
---   1. Circular / curved headland rounds (outermost to innermost)
---   2. Perpendicular border headland strips near the field edge (outermost to innermost)
---   3. Main parallel swaths strictly edge-to-edge from the nearest edge to the opposite edge

---@class CpSwathSequencer
CpSwathSequencer = {}

CpSwathSequencer.ROUND_MIN_LENGTH = 40.0
CpSwathSequencer.ROUND_CLOSED_MIN_LENGTH = 30.0
CpSwathSequencer.ROUND_MIN_TURN_RAD = math.rad(150)
CpSwathSequencer.CLOSED_LOOP_GAP = 10.0
CpSwathSequencer.BORDER_ANGLE_THRESHOLD_RAD = math.rad(30)
CpSwathSequencer.BORDER_MAX_DISTANCE = 35.0
CpSwathSequencer.EPSILON = 1e-6
CpSwathSequencer.TIE_EPSILON = 1e-3

local TWO_PI = math.pi * 2

local function ptCount(flat)
    return flat ~= nil and math.floor(#flat / 2) or 0
end

local function getPt(flat, i)
    return flat[i * 2 - 1], flat[i * 2]
end

local function dist(ax, az, bx, bz)
    local dx, dz = bx - ax, bz - az
    return math.sqrt(dx * dx + dz * dz)
end

local function wrapPi(a)
    return (a + math.pi) % TWO_PI - math.pi
end

local function polylineLength(flat)
    local n = ptCount(flat)
    local total = 0
    for i = 2, n do
        local ax, az = getPt(flat, i - 1)
        local bx, bz = getPt(flat, i)
        total = total + dist(ax, az, bx, bz)
    end
    return total
end

local function signedTotalTurn(flat)
    local n = ptCount(flat)
    local total, prevTheta = 0, nil
    for i = 2, n do
        local ax, az = getPt(flat, i - 1)
        local bx, bz = getPt(flat, i)
        if dist(ax, az, bx, bz) >= 0.25 then
            local theta = math.atan2(bz - az, bx - ax)
            if prevTheta ~= nil then
                total = total + wrapPi(theta - prevTheta)
            end
            prevTheta = theta
        end
    end
    return total
end

local function reverseFlatPoints(flat)
    local n = ptCount(flat)
    local out = {}
    for i = n, 1, -1 do
        local x, z = getPt(flat, i)
        out[#out + 1] = x
        out[#out + 1] = z
    end
    return out
end

local function closestPointOnPolyline(flat, x, z)
    local n = ptCount(flat)
    local bestDist, bestSeg, bestT = math.huge, 1, 0
    for i = 1, n - 1 do
        local ax, az = getPt(flat, i)
        local bx, bz = getPt(flat, i + 1)
        local dx, dz = bx - ax, bz - az
        local lenSq = dx * dx + dz * dz
        local t = 0
        if lenSq > 1e-12 then
            t = math.max(0, math.min(1, ((x - ax) * dx + (z - az) * dz) / lenSq))
        end
        local d = dist(x, z, ax + dx * t, az + dz * t)
        if d < bestDist then
            bestDist, bestSeg, bestT = d, i, t
        end
    end
    return bestDist, bestSeg, bestT
end

local function rotateClosedLoop(flat, segIdx, t)
    local n = ptCount(flat)
    if n < 3 then
        return flat
    end
    local fx, fz = getPt(flat, 1)
    local lx, lz = getPt(flat, n)
    local last = (dist(fx, fz, lx, lz) < 0.25) and (n - 1) or n
    local ax, az = getPt(flat, segIdx)
    local bx, bz = getPt(flat, segIdx + 1)
    local seamX = ax + (bx - ax) * t
    local seamZ = az + (bz - az) * t

    local out = { seamX, seamZ }
    local function push(x, z)
        local px, pz = out[#out - 1], out[#out]
        if dist(px, pz, x, z) >= 0.25 then
            out[#out + 1] = x
            out[#out + 1] = z
        end
    end
    for i = segIdx + 1, last do
        push(getPt(flat, i))
    end
    for i = 1, math.min(segIdx, last) do
        push(getPt(flat, i))
    end
    if dist(out[#out - 1], out[#out], seamX, seamZ) < 0.25 and #out >= 4 then
        out[#out] = nil
        out[#out] = nil
    end
    out[#out + 1] = seamX
    out[#out + 1] = seamZ
    return out
end

local function pointInFlatPolygon(x, z, flat)
    local n = ptCount(flat)
    if n < 3 then
        return false
    end
    local inside = false
    local j = n
    for i = 1, n do
        local xi, zi = getPt(flat, i)
        local xj, zj = getPt(flat, j)
        if ((zi > z) ~= (zj > z)) then
            local intersectX = xi + (xj - xi) * (z - zi) / (zj - zi)
            if x < intersectX then
                inside = not inside
            end
        end
        j = i
    end
    return inside
end

local function distanceToBoundaryEdges(x, z, boundary)
    local n = ptCount(boundary)
    if n < 3 then
        return math.huge
    end
    local best = math.huge
    local j = n
    for i = 1, n do
        local ax, az = getPt(boundary, j)
        local bx, bz = getPt(boundary, i)
        local dx, dz = bx - ax, bz - az
        local lenSq = dx * dx + dz * dz
        local t = 0
        if lenSq > 1e-12 then
            t = math.max(0, math.min(1, ((x - ax) * dx + (z - az) * dz) / lenSq))
        end
        local d = dist(x, z, ax + dx * t, az + dz * t)
        if d < best then
            best = d
        end
        j = i
    end
    return best
end

local function meanPoint(flat)
    local n = ptCount(flat)
    if n == 0 then
        return 0, 0
    end
    local sx, sz = 0, 0
    for i = 1, n do
        local x, z = getPt(flat, i)
        sx = sx + x
        sz = sz + z
    end
    return sx / n, sz / n
end

local function avgBoundaryDistance(flat, boundary)
    local n = ptCount(flat)
    if boundary == nil or ptCount(boundary) < 3 or n == 0 then
        return math.huge
    end
    local sum = 0
    for i = 1, n do
        local x, z = getPt(flat, i)
        sum = sum + distanceToBoundaryEdges(x, z, boundary)
    end
    return sum / n
end

local function chordAngle(flat)
    local n = ptCount(flat)
    if n < 2 then
        return 0
    end
    local fx, fz = getPt(flat, 1)
    local lx, lz = getPt(flat, n)
    if dist(fx, fz, lx, lz) > CpSwathSequencer.EPSILON then
        return math.atan2(lz - fz, lx - fx)
    end
    local sx, sz = getPt(flat, 2)
    if dist(fx, fz, sx, sz) > CpSwathSequencer.EPSILON then
        return math.atan2(sz - fz, sx - fx)
    end
    return 0
end

local function orientToClosestEnd(flat, curX, curZ)
    local n = ptCount(flat)
    local sx, sz = getPt(flat, 1)
    local ex, ez = getPt(flat, n)
    local dStart = dist(curX, curZ, sx, sz)
    local dEnd = dist(curX, curZ, ex, ez)
    if dEnd < dStart - CpSwathSequencer.TIE_EPSILON then
        return reverseFlatPoints(flat), dEnd
    end
    return flat, dStart
end

local function appendLeg(route, pts)
    route[#route + 1] = { kind = "work", points = pts }
    local n = ptCount(pts)
    return getPt(pts, n)
end

local function chainNearestFirst(items, route, curX, curZ)
    local taken = {}
    for _ = 1, #items do
        local bestIdx, bestPts, bestDist = nil, nil, math.huge
        for i, item in ipairs(items) do
            if not taken[i] then
                local oriented, d = orientToClosestEnd(item.points, curX, curZ)
                if bestIdx == nil or d < bestDist - CpSwathSequencer.TIE_EPSILON then
                    bestIdx, bestPts, bestDist = i, oriented, d
                end
            end
        end
        if bestIdx == nil then
            break
        end
        taken[bestIdx] = true
        curX, curZ = appendLeg(route, bestPts)
    end
    return curX, curZ
end

--- Orders scanned swaths into a deterministic array of { kind = "work", points = flatPts } legs.
---@param swaths table[] array of { points = flatPts }
---@param config table|nil { startX, startZ, startDirX, startDirZ, workingWidth, fieldVertices }
---@return table[]
function CpSwathSequencer.order(swaths, config)
    local route = {}
    if swaths == nil or #swaths == 0 then
        return route
    end
    config = config or {}
    local curX = config.startX or 0
    local curZ = config.startZ or 0
    local dirX = config.startDirX or 0
    local dirZ = config.startDirZ or 1
    local dirLen = math.sqrt(dirX * dirX + dirZ * dirZ)
    if dirLen > CpSwathSequencer.EPSILON then
        dirX, dirZ = dirX / dirLen, dirZ / dirLen
    else
        dirX, dirZ = 0, 1
    end
    local workingWidth = config.workingWidth or 3.0
    local boundary = config.fieldVertices

    local rounds, others = {}, {}
    for i, swath in ipairs(swaths) do
        local pts = swath ~= nil and swath.points or nil
        local n = ptCount(pts)
        if n >= 2 then
            local len = polylineLength(pts)
            local turn = signedTotalTurn(pts)
            local fx, fz = getPt(pts, 1)
            local lx, lz = getPt(pts, n)
            local isClosed = n >= 4 and dist(fx, fz, lx, lz) <= CpSwathSequencer.CLOSED_LOOP_GAP
            local isRound = (len >= CpSwathSequencer.ROUND_MIN_LENGTH and math.abs(turn) >= CpSwathSequencer.ROUND_MIN_TURN_RAD)
                or (isClosed and len >= CpSwathSequencer.ROUND_CLOSED_MIN_LENGTH)
            local mx, mz = meanPoint(pts)
            local item = {
                index = i,
                points = pts,
                length = len,
                turn = turn,
                closed = isClosed,
                mx = mx,
                mz = mz,
            }
            if isRound then
                rounds[#rounds + 1] = item
            else
                others[#others + 1] = item
            end
        end
    end

    -- Phase 1: Circular / curved headland rounds (outermost to innermost)
    if #rounds > 0 then
        for _, r in ipairs(rounds) do
            r.depth = 0
            local midX, midZ = getPt(r.points, math.max(1, math.floor(ptCount(r.points) / 2)))
            for _, other in ipairs(rounds) do
                if other ~= r and pointInFlatPolygon(midX, midZ, other.points) then
                    r.depth = r.depth + 1
                end
            end
        end
        table.sort(rounds, function(a, b)
            if a.depth ~= b.depth then return a.depth < b.depth end
            if math.abs(a.length - b.length) > CpSwathSequencer.TIE_EPSILON then return a.length > b.length end
            return a.index < b.index
        end)

        local closedCCW = nil
        for _, r in ipairs(rounds) do
            local pts = r.points
            if r.closed then
                if closedCCW == nil then
                    local _, segIdx = closestPointOnPolyline(pts, curX, curZ)
                    local ax, az = getPt(pts, segIdx)
                    local bx, bz = getPt(pts, segIdx + 1)
                    closedCCW = r.turn > 0
                    if (bx - ax) * dirX + (bz - az) * dirZ < 0 then
                        closedCCW = not closedCCW
                    end
                end
                if (r.turn > 0) ~= closedCCW then
                    pts = reverseFlatPoints(pts)
                end
                local _, segIdx, t = closestPointOnPolyline(pts, curX, curZ)
                pts = rotateClosedLoop(pts, segIdx, t)
            else
                pts = orientToClosestEnd(pts, curX, curZ)
            end
            curX, curZ = appendLeg(route, pts)
        end
    end

    if #others == 0 then
        return route
    end

    -- Compute dominant row direction using length-weighted double-angle vector
    local cos2Sum, sin2Sum = 0, 0
    for _, item in ipairs(others) do
        local theta = chordAngle(item.points)
        item.theta = theta
        item.avgDist = avgBoundaryDistance(item.points, boundary)
        if item.length > CpSwathSequencer.EPSILON then
            cos2Sum = cos2Sum + item.length * math.cos(2 * theta)
            sin2Sum = sin2Sum + item.length * math.sin(2 * theta)
        end
    end

    local mainTheta = 0.5 * math.atan2(sin2Sum, cos2Sum)
    local ux, uz = math.cos(mainTheta), math.sin(mainTheta)
    local nx, nz = -uz, ux

    -- Phase 2: Perpendicular border headland strips near the field boundary (outermost to innermost)
    local borderHeadlands, mainSwaths = {}, {}
    for _, item in ipairs(others) do
        local angDiff = math.abs(wrapPi(2 * (item.theta - mainTheta))) * 0.5
        if angDiff > CpSwathSequencer.BORDER_ANGLE_THRESHOLD_RAD
            and boundary ~= nil
            and item.avgDist <= CpSwathSequencer.BORDER_MAX_DISTANCE then
            borderHeadlands[#borderHeadlands + 1] = item
        else
            mainSwaths[#mainSwaths + 1] = item
        end
    end
    if #mainSwaths == 0 then
        mainSwaths = borderHeadlands
        borderHeadlands = {}
    end

    if #borderHeadlands > 0 then
        local bandWidth = math.max(workingWidth, 4.0)
        local byBand, bands = {}, {}
        for _, item in ipairs(borderHeadlands) do
            local band = math.floor(item.avgDist / bandWidth)
            if byBand[band] == nil then
                byBand[band] = {}
                bands[#bands + 1] = band
            end
            byBand[band][#byBand[band] + 1] = item
        end
        table.sort(bands)
        for _, band in ipairs(bands) do
            curX, curZ = chainNearestFirst(byBand[band], route, curX, curZ)
        end
    end

    -- Phase 3: Main parallel swaths strictly from nearest edge to opposite edge
    for _, item in ipairs(mainSwaths) do
        item.perp = item.mx * nx + item.mz * nz
        item.along = item.mx * ux + item.mz * uz
    end
    table.sort(mainSwaths, function(a, b)
        if math.abs(a.perp - b.perp) > CpSwathSequencer.TIE_EPSILON then
            return a.perp < b.perp
        end
        if math.abs(a.along - b.along) > CpSwathSequencer.TIE_EPSILON then
            return a.along < b.along
        end
        return a.index < b.index
    end)

    local laneGap = math.min(2.5, math.max(1.0, workingWidth * 0.5))
    local lanes = {}
    for _, item in ipairs(mainSwaths) do
        local curLane = lanes[#lanes]
        if curLane == nil or (item.perp - curLane.meanPerp) > laneGap then
            lanes[#lanes + 1] = {
                items = { item },
                sumPerp = item.perp,
                meanPerp = item.perp,
            }
        else
            curLane.items[#curLane.items + 1] = item
            curLane.sumPerp = curLane.sumPerp + item.perp
            curLane.meanPerp = curLane.sumPerp / #curLane.items
        end
    end

    local refPerp = curX * nx + curZ * nz
    if #lanes >= 2
        and math.abs(refPerp - lanes[#lanes].meanPerp) < math.abs(refPerp - lanes[1].meanPerp) - CpSwathSequencer.TIE_EPSILON then
        local rev = {}
        for i = #lanes, 1, -1 do
            rev[#rev + 1] = lanes[i]
        end
        lanes = rev
    end

    for _, lane in ipairs(lanes) do
        local items = lane.items
        if #items == 1 then
            local oriented = orientToClosestEnd(items[1].points, curX, curZ)
            curX, curZ = appendLeg(route, oriented)
        else
            table.sort(items, function(a, b)
                if math.abs(a.along - b.along) > CpSwathSequencer.TIE_EPSILON then
                    return a.along < b.along
                end
                return a.index < b.index
            end)
            local _, firstDist = orientToClosestEnd(items[1].points, curX, curZ)
            local _, lastDist = orientToClosestEnd(items[#items].points, curX, curZ)
            if lastDist < firstDist - CpSwathSequencer.TIE_EPSILON then
                local rev = {}
                for i = #items, 1, -1 do
                    rev[#rev + 1] = items[i]
                end
                items = rev
            end
            for _, frag in ipairs(items) do
                local oriented = orientToClosestEnd(frag.points, curX, curZ)
                curX, curZ = appendLeg(route, oriented)
            end
        end
    end

    return route
end
