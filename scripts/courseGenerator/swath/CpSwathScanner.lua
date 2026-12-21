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

--- Asynchronous two-stage field swath scanner and centerline extractor.
--- Uses a coarse macro-tile pass followed by a fine-grid DensityMapHeightUtil pass,
--- Zhang-Suen binary thinning, spur pruning, weighted centroid refinement,
--- Ramer-Douglas-Peucker simplification, collinear fragment merging, and uniform resampling.

---@class CpSwathScanner
CpSwathScanner = {}

CpSwathScanner.CELL_SIZE_DEFAULT = 1.5
CpSwathScanner.CELL_SIZE_LARGE = 2.0
CpSwathScanner.LARGE_FIELD_AREA = 300000
CpSwathScanner.TILE_CELLS = 8
CpSwathScanner.MIN_CELL_LITERS = 5.0
CpSwathScanner.PEAK_THRESHOLD_RATIO = 0.08
CpSwathScanner.MIN_SWATH_LENGTH = 4.0
CpSwathScanner.RDP_EPSILON = 0.6
CpSwathScanner.RESAMPLE_SPACING = 2.0
CpSwathScanner.MERGE_MAX_ANGLE_RAD = math.rad(18)
CpSwathScanner.MERGE_MAX_OFFSET = 1.8
CpSwathScanner.MERGE_MAX_GAP = 6.0
CpSwathScanner.SPUR_MAX_CELLS = 2
CpSwathScanner.THIN_MAX_ITERS = 20
CpSwathScanner.JUNCTION_MIN_DOT = math.cos(math.rad(40))

local NEIGHBORS_8 = {
    { -1, 0 }, { -1, 1 }, { 0, 1 }, { 1, 1 },
    { 1, 0 }, { 1, -1 }, { 0, -1 }, { -1, -1 },
}

local function distSq(ax, az, bx, bz)
    local dx, dz = bx - ax, bz - az
    return dx * dx + dz * dz
end

local function pointInPolygon(x, z, flatVertices)
    if flatVertices == nil or #flatVertices < 6 then
        return false
    end
    local inside = false
    local count = math.floor(#flatVertices / 2)
    local j = count
    for i = 1, count do
        local xi, zi = flatVertices[i * 2 - 1], flatVertices[i * 2]
        local xj, zj = flatVertices[j * 2 - 1], flatVertices[j * 2]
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

---@param flatVertices number[] flat {x1, z1, x2, z2, ...}
---@param x number
---@param z number
---@return boolean
function CpSwathScanner.isInsidePolygon(flatVertices, x, z)
    return pointInPolygon(x, z, flatVertices)
end

local function tileOverlapsPolygon(x0, z0, x1, z1, flatVertices)
    local cx = (x0 + x1) * 0.5
    local cz = (z0 + z1) * 0.5
    if pointInPolygon(cx, cz, flatVertices)
        or pointInPolygon(x0, z0, flatVertices)
        or pointInPolygon(x1, z0, flatVertices)
        or pointInPolygon(x0, z1, flatVertices)
        or pointInPolygon(x1, z1, flatVertices) then
        return true
    end
    for i = 1, #flatVertices - 1, 2 do
        local vx, vz = flatVertices[i], flatVertices[i + 1]
        if vx >= x0 and vx <= x1 and vz >= z0 and vz <= z1 then
            return true
        end
    end
    return false
end

--- Looks up the field polygon at world coordinates (x, z) using Courseplay's CpFieldUtil
--- and converts it to a flat {x1, z1, x2, z2, ...} array.
---@param x number
---@param z number
---@return number[]|nil
function CpSwathScanner.getFieldVertices(x, z)
    if CpFieldUtil == nil or CpFieldUtil.getFieldPolygonAtWorldPosition == nil then
        return nil
    end
    local polygon = CpFieldUtil.getFieldPolygonAtWorldPosition(x, z)
    if polygon == nil or #polygon < 3 then
        return nil
    end
    local count = #polygon
    local first, last = polygon[1], polygon[count]
    if count >= 4 and math.abs(first.x - last.x) < 1e-3 and math.abs(first.z - last.z) < 1e-3 then
        count = count - 1
    end
    if count < 3 then
        return nil
    end
    local flat = {}
    for i = 1, count do
        flat[#flat + 1] = polygon[i].x
        flat[#flat + 1] = polygon[i].z
    end
    return flat
end

local function queryFillLevelArea(fillType, x0, z0, x1, z1)
    if DensityMapHeightUtil == nil or DensityMapHeightUtil.getFillLevelAtArea == nil then
        return 0
    end
    local level = DensityMapHeightUtil.getFillLevelAtArea(fillType, x0, z0, x1, z0, x0, z1)
    if type(level) == "number" and level > 0 then
        return level
    end
    return 0
end

--- Starts a new asynchronous swath scan job over the given field polygon.
---@param fillTypes number[]
---@param flatVertices number[] flat {x1, z1, x2, z2, ...}
---@param referencePeak number|nil optional peak fill value from a prior scan cycle
---@return table|nil
function CpSwathScanner.start(fillTypes, flatVertices, referencePeak)
    if fillTypes == nil or #fillTypes == 0 or flatVertices == nil or #flatVertices < 6 then
        return nil
    end
    local minX, maxX = math.huge, -math.huge
    local minZ, maxZ = math.huge, -math.huge
    for i = 1, #flatVertices - 1, 2 do
        local x, z = flatVertices[i], flatVertices[i + 1]
        if x < minX then minX = x end
        if x > maxX then maxX = x end
        if z < minZ then minZ = z end
        if z > maxZ then maxZ = z end
    end
    local width = maxX - minX
    local height = maxZ - minZ
    if width <= 0 or height <= 0 then
        return nil
    end

    local area = width * height
    local cellSize = area > CpSwathScanner.LARGE_FIELD_AREA
        and CpSwathScanner.CELL_SIZE_LARGE
        or CpSwathScanner.CELL_SIZE_DEFAULT
    local cols = math.max(1, math.ceil(width / cellSize))
    local rows = math.max(1, math.ceil(height / cellSize))
    local tileCells = CpSwathScanner.TILE_CELLS
    local tileCols = math.max(1, math.ceil(cols / tileCells))
    local tileRows = math.max(1, math.ceil(rows / tileCells))

    return {
        fillTypes = fillTypes,
        flatVertices = flatVertices,
        minX = minX,
        minZ = minZ,
        cellSize = cellSize,
        cols = cols,
        rows = rows,
        tileCells = tileCells,
        tileCols = tileCols,
        tileRows = tileRows,
        totalTiles = tileCols * tileRows,
        phase = "coarse",
        tileIdx = 0,
        activeTiles = {},
        activeTilePos = 1,
        fineCellOffset = 0,
        grid = {},
        fieldPeak = referencePeak or 0,
        reads = 0,
        done = false,
        swaths = nil,
        failed = nil,
    }
end

local function buildBinaryMask(job)
    local cols, rows = job.cols, job.rows
    local threshold = math.max(CpSwathScanner.MIN_CELL_LITERS, (job.fieldPeak or 0) * CpSwathScanner.PEAK_THRESHOLD_RATIO)
    local mask = {}
    local fgList = {}

    for idx, val in pairs(job.grid) do
        if val >= threshold then
            mask[idx] = true
            fgList[#fgList + 1] = idx
        end
    end

    -- Gentle 1-cell dip fill: bridge single low-density gaps along a swath without fusing parallel rows
    local bridged = {}
    for idx, val in pairs(job.grid) do
        if not mask[idx] and val > 0 then
            local r = math.floor(idx / cols)
            local c = idx - r * cols
            local strongNeighbors = 0
            for _, off in ipairs(NEIGHBORS_8) do
                local nr, nc = r + off[1], c + off[2]
                if nr >= 0 and nr < rows and nc >= 0 and nc < cols then
                    if mask[nr * cols + nc] then
                        strongNeighbors = strongNeighbors + 1
                    end
                end
            end
            if strongNeighbors >= 2 then
                bridged[#bridged + 1] = idx
            end
        end
    end
    for _, idx in ipairs(bridged) do
        mask[idx] = true
        fgList[#fgList + 1] = idx
    end

    return mask, fgList
end

local function zhangSuenThin(mask, fgList, cols, rows)
    for _ = 1, CpSwathScanner.THIN_MAX_ITERS do
        local removedAny = false
        for subIter = 1, 2 do
            local toRemove = {}
            for _, idx in ipairs(fgList) do
                if mask[idx] then
                    local r = math.floor(idx / cols)
                    local c = idx - r * cols
                    if r > 0 and r < rows - 1 and c > 0 and c < cols - 1 then
                        local p2 = mask[(r - 1) * cols + c] and 1 or 0
                        local p3 = mask[(r - 1) * cols + c + 1] and 1 or 0
                        local p4 = mask[r * cols + c + 1] and 1 or 0
                        local p5 = mask[(r + 1) * cols + c + 1] and 1 or 0
                        local p6 = mask[(r + 1) * cols + c] and 1 or 0
                        local p7 = mask[(r + 1) * cols + c - 1] and 1 or 0
                        local p8 = mask[r * cols + c - 1] and 1 or 0
                        local p9 = mask[(r - 1) * cols + c - 1] and 1 or 0
                        local b = p2 + p3 + p4 + p5 + p6 + p7 + p8 + p9
                        if b >= 2 and b <= 6 then
                            local a = 0
                            if p2 == 0 and p3 == 1 then a = a + 1 end
                            if p3 == 0 and p4 == 1 then a = a + 1 end
                            if p4 == 0 and p5 == 1 then a = a + 1 end
                            if p5 == 0 and p6 == 1 then a = a + 1 end
                            if p6 == 0 and p7 == 1 then a = a + 1 end
                            if p7 == 0 and p8 == 1 then a = a + 1 end
                            if p8 == 0 and p9 == 1 then a = a + 1 end
                            if p9 == 0 and p2 == 1 then a = a + 1 end
                            if a == 1 then
                                local c1, c2
                                if subIter == 1 then
                                    c1 = (p2 * p4 * p6 == 0)
                                    c2 = (p4 * p6 * p8 == 0)
                                else
                                    c1 = (p2 * p4 * p8 == 0)
                                    c2 = (p2 * p6 * p8 == 0)
                                end
                                if c1 and c2 then
                                    toRemove[#toRemove + 1] = idx
                                end
                            end
                        end
                    end
                end
            end
            if #toRemove > 0 then
                removedAny = true
                for _, idx in ipairs(toRemove) do
                    mask[idx] = nil
                end
            end
        end
        if not removedAny then
            break
        end
        local nextFg = {}
        for _, idx in ipairs(fgList) do
            if mask[idx] then
                nextFg[#nextFg + 1] = idx
            end
        end
        fgList = nextFg
    end
    return fgList
end

local function buildAdjacency(mask, fgList, cols, rows)
    local adj = {}
    for _, idx in ipairs(fgList) do
        if mask[idx] then
            local r = math.floor(idx / cols)
            local c = idx - r * cols
            local list = {}
            for _, off in ipairs(NEIGHBORS_8) do
                local nr, nc = r + off[1], c + off[2]
                if nr >= 0 and nr < rows and nc >= 0 and nc < cols then
                    local nIdx = nr * cols + nc
                    if mask[nIdx] then
                        list[#list + 1] = nIdx
                    end
                end
            end
            adj[idx] = list
        end
    end
    return adj
end

local function pruneSpurs(mask, fgList, cols, rows)
    local maxLen = CpSwathScanner.SPUR_MAX_CELLS
    for _ = 1, maxLen do
        local adj = buildAdjacency(mask, fgList, cols, rows)
        local removed = {}
        for _, idx in ipairs(fgList) do
            local nbrs = adj[idx]
            if mask[idx] and nbrs ~= nil and #nbrs == 1 then
                local chain = { idx }
                local prev = idx
                local cur = nbrs[1]
                local hitJunction = false
                while #chain <= maxLen do
                    local curNbrs = adj[cur]
                    if curNbrs == nil then
                        break
                    end
                    if #curNbrs >= 3 then
                        hitJunction = true
                        break
                    end
                    if #curNbrs == 1 then
                        break
                    end
                    chain[#chain + 1] = cur
                    local nxt = curNbrs[1] == prev and curNbrs[2] or curNbrs[1]
                    prev = cur
                    cur = nxt
                end
                if hitJunction and #chain <= maxLen then
                    for _, rem in ipairs(chain) do
                        removed[rem] = true
                    end
                end
            end
        end
        local changed = false
        for rem, _ in pairs(removed) do
            mask[rem] = nil
            changed = true
        end
        if not changed then
            break
        end
        local nextFg = {}
        for _, idx in ipairs(fgList) do
            if mask[idx] then
                nextFg[#nextFg + 1] = idx
            end
        end
        fgList = nextFg
    end
    return fgList
end

local function edgeKey(a, b)
    if a < b then
        return a * 16777216 + b
    end
    return b * 16777216 + a
end

local function pickStraightestNeighbor(prevIdx, curIdx, nbrs, visitedEdges, cols)
    local pr = math.floor(prevIdx / cols)
    local pc = prevIdx - pr * cols
    local cr = math.floor(curIdx / cols)
    local cc = curIdx - cr * cols
    local vx, vz = cc - pc, cr - pr
    local vlen = math.sqrt(vx * vx + vz * vz)
    if vlen < 1e-6 then
        return nil
    end
    vx, vz = vx / vlen, vz / vlen

    local bestNbr = nil
    local bestDot = CpSwathScanner.JUNCTION_MIN_DOT
    for _, nIdx in ipairs(nbrs) do
        local ek = edgeKey(curIdx, nIdx)
        if not visitedEdges[ek] then
            local nr = math.floor(nIdx / cols)
            local nc = nIdx - nr * cols
            local wx, wz = nc - cc, nr - cr
            local wlen = math.sqrt(wx * wx + wz * wz)
            if wlen > 1e-6 then
                local dot = (vx * wx + vz * wz) / wlen
                if dot > bestDot then
                    bestDot = dot
                    bestNbr = nIdx
                end
            end
        end
    end
    return bestNbr
end

local function traceSkeleton(adj, fgList, cols)
    local visitedEdges = {}
    local chains = {}

    local function traceFrom(startIdx, firstNbr)
        local ek = edgeKey(startIdx, firstNbr)
        if visitedEdges[ek] then
            return
        end
        local chain = { startIdx, firstNbr }
        visitedEdges[ek] = true
        local prev = startIdx
        local cur = firstNbr

        while true do
            local nbrs = adj[cur]
            if nbrs == nil or #nbrs <= 1 then
                break
            elseif #nbrs == 2 then
                local nxt = nbrs[1] == prev and nbrs[2] or nbrs[1]
                local nek = edgeKey(cur, nxt)
                if visitedEdges[nek] then
                    break
                end
                visitedEdges[nek] = true
                chain[#chain + 1] = nxt
                prev = cur
                cur = nxt
            else
                local nxt = pickStraightestNeighbor(prev, cur, nbrs, visitedEdges, cols)
                if nxt == nil then
                    break
                end
                visitedEdges[edgeKey(cur, nxt)] = true
                chain[#chain + 1] = nxt
                prev = cur
                cur = nxt
            end
        end

        if #chain >= 2 then
            chains[#chains + 1] = chain
        end
    end

    -- First trace from endpoints (deg == 1) and junctions (deg >= 3)
    for _, idx in ipairs(fgList) do
        local nbrs = adj[idx]
        if nbrs ~= nil and (#nbrs == 1 or #nbrs >= 3) then
            for _, nIdx in ipairs(nbrs) do
                traceFrom(idx, nIdx)
            end
        end
    end

    -- Then trace any remaining closed loops (all deg == 2)
    for _, idx in ipairs(fgList) do
        local nbrs = adj[idx]
        if nbrs ~= nil then
            for _, nIdx in ipairs(nbrs) do
                if not visitedEdges[edgeKey(idx, nIdx)] then
                    local startIdx = idx
                    local chain = { startIdx }
                    local prev = startIdx
                    local cur = nIdx
                    visitedEdges[edgeKey(startIdx, cur)] = true
                    while true do
                        chain[#chain + 1] = cur
                        if cur == startIdx then
                            break
                        end
                        local curNbrs = adj[cur]
                        if curNbrs == nil or #curNbrs < 2 then
                            break
                        end
                        local nxt = curNbrs[1] == prev and curNbrs[2] or curNbrs[1]
                        local nek = edgeKey(cur, nxt)
                        if visitedEdges[nek] then
                            if nxt == startIdx then
                                chain[#chain + 1] = startIdx
                            end
                            break
                        end
                        visitedEdges[nek] = true
                        prev = cur
                        cur = nxt
                    end
                    if #chain >= 3 then
                        chains[#chains + 1] = chain
                    end
                end
            end
        end
    end

    return chains
end

local function refineChainToWorld(chain, job)
    local cols, rows = job.cols, job.rows
    local cellSize = job.cellSize
    local minX, minZ = job.minX, job.minZ
    local grid = job.grid
    local maxOffset = cellSize * 0.45
    local pts = {}

    for _, idx in ipairs(chain) do
        local r = math.floor(idx / cols)
        local c = idx - r * cols
        local baseX = minX + (c + 0.5) * cellSize
        local baseZ = minZ + (r + 0.5) * cellSize
        local sumW, sumX, sumZ = 0, 0, 0
        for dr = -1, 1 do
            local nr = r + dr
            if nr >= 0 and nr < rows then
                for dc = -1, 1 do
                    local nc = c + dc
                    if nc >= 0 and nc < cols then
                        local w = grid[nr * cols + nc]
                        if w ~= nil and w > 0 then
                            local nx = minX + (nc + 0.5) * cellSize
                            local nz = minZ + (nr + 0.5) * cellSize
                            sumW = sumW + w
                            sumX = sumX + w * nx
                            sumZ = sumZ + w * nz
                        end
                    end
                end
            end
        end
        local wx, wz = baseX, baseZ
        if sumW > 0 then
            local cx = sumX / sumW
            local cz = sumZ / sumW
            local dx = math.max(-maxOffset, math.min(maxOffset, cx - baseX))
            local dz = math.max(-maxOffset, math.min(maxOffset, cz - baseZ))
            wx = baseX + dx
            wz = baseZ + dz
        end
        pts[#pts + 1] = { x = wx, z = wz }
    end

    return pts
end

local function perpDistanceToSegment(px, pz, ax, az, bx, bz)
    local dx, dz = bx - ax, bz - az
    local lenSq = dx * dx + dz * dz
    if lenSq <= 1e-12 then
        return math.sqrt(distSq(px, pz, ax, az))
    end
    local t = ((px - ax) * dx + (pz - az) * dz) / lenSq
    t = math.max(0, math.min(1, t))
    local projX = ax + dx * t
    local projZ = az + dz * t
    return math.sqrt(distSq(px, pz, projX, projZ))
end

local function rdpSimplify(pts, epsilon)
    if #pts <= 2 then
        return pts
    end
    local keep = {}
    keep[1] = true
    keep[#pts] = true
    local stack = { { 1, #pts } }
    while #stack > 0 do
        local range = stack[#stack]
        stack[#stack] = nil
        local s, e = range[1], range[2]
        if e > s + 1 then
            local a, b = pts[s], pts[e]
            local maxDist = -1
            local maxIdx = -1
            for i = s + 1, e - 1 do
                local d = perpDistanceToSegment(pts[i].x, pts[i].z, a.x, a.z, b.x, b.z)
                if d > maxDist then
                    maxDist = d
                    maxIdx = i
                end
            end
            if maxDist > epsilon then
                keep[maxIdx] = true
                stack[#stack + 1] = { s, maxIdx }
                stack[#stack + 1] = { maxIdx, e }
            end
        end
    end
    local out = {}
    for i = 1, #pts do
        if keep[i] then
            out[#out + 1] = pts[i]
        end
    end
    return out
end

local function polylineLenPts(pts)
    local total = 0
    for i = 2, #pts do
        total = total + math.sqrt(distSq(pts[i - 1].x, pts[i - 1].z, pts[i].x, pts[i].z))
    end
    return total
end

local function unitDirPts(a, b)
    local dx, dz = b.x - a.x, b.z - a.z
    local len = math.sqrt(dx * dx + dz * dz)
    if len < 1e-6 then
        return nil, nil
    end
    return dx / len, dz / len
end

local function reversePts(pts)
    local out = {}
    for i = #pts, 1, -1 do
        out[#out + 1] = pts[i]
    end
    return out
end

local function canMergeDirected(a, b)
    local endA = a[#a]
    local prevA = a[#a - 1]
    local startB = b[1]
    local nextB = b[2]
    local gap = math.sqrt(distSq(endA.x, endA.z, startB.x, startB.z))
    if gap > CpSwathScanner.MERGE_MAX_GAP then
        return false, math.huge
    end
    local ax, az = unitDirPts(prevA, endA)
    local bx, bz = unitDirPts(startB, nextB)
    if ax == nil or bx == nil then
        return false, math.huge
    end
    local dot = ax * bx + az * bz
    if dot < math.cos(CpSwathScanner.MERGE_MAX_ANGLE_RAD) then
        return false, math.huge
    end
    local dx, dz = startB.x - endA.x, startB.z - endA.z
    local lateral = math.abs(dx * (-az) + dz * ax)
    if lateral > CpSwathScanner.MERGE_MAX_OFFSET then
        return false, math.huge
    end
    if gap > 1e-4 then
        local along = dx * ax + dz * az
        if along < -1.0 then
            return false, math.huge
        end
    end
    return true, gap
end

local function mergeCollinearPolylines(lines)
    local isClosed = {}
    for i, pts in ipairs(lines) do
        isClosed[i] = #pts >= 4 and distSq(pts[1].x, pts[1].z, pts[#pts].x, pts[#pts].z) <= 25.0
    end

    local merged = true
    while merged do
        merged = false
        local bestI, bestJ, bestRevI, bestRevJ, bestGap = nil, nil, false, false, math.huge
        for i = 1, #lines do
            if not isClosed[i] and #lines[i] >= 2 then
                for j = i + 1, #lines do
                    if not isClosed[j] and #lines[j] >= 2 then
                        local li, lj = lines[i], lines[j]
                        local ri = reversePts(li)
                        local rj = reversePts(lj)
                        local candidates = {
                            { li, lj, false, false },
                            { li, rj, false, true },
                            { ri, lj, true, false },
                            { ri, rj, true, true },
                        }
                        for _, cand in ipairs(candidates) do
                            local ok, gap = canMergeDirected(cand[1], cand[2])
                            if ok and gap < bestGap then
                                bestI, bestJ, bestRevI, bestRevJ, bestGap = i, j, cand[3], cand[4], gap
                            end
                        end
                    end
                end
            end
        end
        if bestI ~= nil then
            local a = bestRevI and reversePts(lines[bestI]) or lines[bestI]
            local b = bestRevJ and reversePts(lines[bestJ]) or lines[bestJ]
            local combined = {}
            for _, p in ipairs(a) do
                combined[#combined + 1] = p
            end
            for k, p in ipairs(b) do
                if k > 1 or distSq(combined[#combined].x, combined[#combined].z, p.x, p.z) >= 0.04 then
                    combined[#combined + 1] = p
                end
            end
            lines[bestI] = combined
            table.remove(lines, bestJ)
            table.remove(isClosed, bestJ)
            isClosed[bestI] = #combined >= 4 and distSq(combined[1].x, combined[1].z, combined[#combined].x, combined[#combined].z) <= 25.0
            merged = true
        end
    end
    return lines
end

local function resampleToFlat(pts, spacing)
    local out = {}
    if #pts == 0 then
        return out
    end
    out[#out + 1] = pts[1].x
    out[#out + 1] = pts[1].z
    local carry = spacing
    for i = 2, #pts do
        local ax, az = pts[i - 1].x, pts[i - 1].z
        local bx, bz = pts[i].x, pts[i].z
        local segLen = math.sqrt(distSq(ax, az, bx, bz))
        if segLen > 1e-6 then
            local travelled = carry
            while travelled <= segLen do
                local t = travelled / segLen
                out[#out + 1] = ax + (bx - ax) * t
                out[#out + 1] = az + (bz - az) * t
                travelled = travelled + spacing
            end
            carry = travelled - segLen
        end
    end
    local last = pts[#pts]
    if #out < 2 or distSq(out[#out - 1], out[#out], last.x, last.z) >= 0.0625 then
        out[#out + 1] = last.x
        out[#out + 1] = last.z
    end
    return out
end

local function extractSwaths(job)
    local mask, fgList = buildBinaryMask(job)
    if #fgList == 0 then
        return {}
    end
    fgList = zhangSuenThin(mask, fgList, job.cols, job.rows)
    fgList = pruneSpurs(mask, fgList, job.cols, job.rows)
    local adj = buildAdjacency(mask, fgList, job.cols, job.rows)
    local chains = traceSkeleton(adj, fgList, job.cols)

    local polylines = {}
    for _, chain in ipairs(chains) do
        local worldPts = refineChainToWorld(chain, job)
        local simplified = rdpSimplify(worldPts, CpSwathScanner.RDP_EPSILON)
        if #simplified >= 2 and polylineLenPts(simplified) >= CpSwathScanner.MIN_SWATH_LENGTH then
            polylines[#polylines + 1] = simplified
        end
    end

    polylines = mergeCollinearPolylines(polylines)

    local swaths = {}
    for _, pts in ipairs(polylines) do
        if polylineLenPts(pts) >= CpSwathScanner.MIN_SWATH_LENGTH then
            local flat = resampleToFlat(pts, CpSwathScanner.RESAMPLE_SPACING)
            if #flat >= 4 then
                swaths[#swaths + 1] = { points = flat }
            end
        end
    end
    return swaths
end

--- Advances an active swath scan job using at most `budget` density-map reads.
---@param job table
---@param budget number
function CpSwathScanner.step(job, budget)
    if job == nil or job.done then
        return
    end
    local spent = 0
    local cols, rows = job.cols, job.rows
    local cellSize = job.cellSize
    local tileCells = job.tileCells
    local tileSize = tileCells * cellSize

    if job.phase == "coarse" then
        while spent < budget and job.tileIdx < job.totalTiles do
            local idx = job.tileIdx
            job.tileIdx = idx + 1
            local tr = math.floor(idx / job.tileCols)
            local tc = idx - tr * job.tileCols
            local x0 = job.minX + tc * tileSize
            local z0 = job.minZ + tr * tileSize
            local x1 = math.min(job.minX + cols * cellSize, x0 + tileSize)
            local z1 = math.min(job.minZ + rows * cellSize, z0 + tileSize)
            if tileOverlapsPolygon(x0, z0, x1, z1, job.flatVertices) then
                local presentTypes = {}
                for _, ft in ipairs(job.fillTypes) do
                    local lvl = queryFillLevelArea(ft, x0, z0, x1, z1)
                    spent = spent + 1
                    job.reads = job.reads + 1
                    if lvl > 0 then
                        presentTypes[#presentTypes + 1] = ft
                    end
                end
                if #presentTypes > 0 then
                    job.activeTiles[#job.activeTiles + 1] = {
                        r0 = tr * tileCells,
                        c0 = tc * tileCells,
                        r1 = math.min(rows - 1, tr * tileCells + tileCells - 1),
                        c1 = math.min(cols - 1, tc * tileCells + tileCells - 1),
                        fillTypes = presentTypes,
                    }
                end
            end
        end
        if job.tileIdx >= job.totalTiles then
            if #job.activeTiles == 0 then
                job.swaths = {}
                job.done = true
            else
                job.phase = "fine"
            end
        end
        return
    end

    if job.phase == "fine" then
        while spent < budget and job.activeTilePos <= #job.activeTiles do
            local tile = job.activeTiles[job.activeTilePos]
            local tw = tile.c1 - tile.c0 + 1
            local th = tile.r1 - tile.r0 + 1
            local totalCells = tw * th
            while spent < budget and job.fineCellOffset < totalCells do
                local off = job.fineCellOffset
                job.fineCellOffset = off + 1
                local dr = math.floor(off / tw)
                local dc = off - dr * tw
                local r = tile.r0 + dr
                local c = tile.c0 + dc
                local x0 = job.minX + c * cellSize
                local z0 = job.minZ + r * cellSize
                local cx = x0 + cellSize * 0.5
                local cz = z0 + cellSize * 0.5
                if pointInPolygon(cx, cz, job.flatVertices) then
                    local sum = 0
                    for _, ft in ipairs(tile.fillTypes) do
                        sum = sum + queryFillLevelArea(ft, x0, z0, x0 + cellSize, z0 + cellSize)
                        spent = spent + 1
                        job.reads = job.reads + 1
                    end
                    if sum > 0 then
                        job.grid[r * cols + c] = sum
                        if sum > job.fieldPeak then
                            job.fieldPeak = sum
                        end
                    end
                end
            end
            if job.fineCellOffset >= totalCells then
                job.activeTilePos = job.activeTilePos + 1
                job.fineCellOffset = 0
            end
        end
        if job.activeTilePos > #job.activeTiles then
            job.phase = "extract"
        end
        return
    end

    if job.phase == "extract" then
        job.swaths = extractSwaths(job)
        job.done = true
    end
end
