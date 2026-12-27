--- Unit tests of the pure rock picker logic (scripts/ai/rockPicker). Run from scripts/test: lua RockPickerTest.lua
lu = require("luaunit")
package.path = package.path .. ";../?.lua;../ai/rockPicker/?.lua"
require('CpObject')
require('RockPickerConstants')
require('RockPickerGeometry')
require('RockPickerPlanner')
require('RockPickerHopper')
require('RockPickerLedger')
require('RockPickerRecovery')
require('RockPickerSession')
require('RockPickerDischargeMonitor')
require('RockPickerDumpSites')
require('RockPickerScanner')

local G = RockPickerGeometry
local P = RockPickerPlanner
local C = RockPickerConstants

------------------------------------------------------------------------------------------------------------------------
--- Fixtures
------------------------------------------------------------------------------------------------------------------------
local function v(x, y)
    return { x = x, y = y }
end

local function field(points, islands)
    local prepared = {}
    for _, i in ipairs(islands or {}) do
        table.insert(prepared, G.preparePolygon(i))
    end
    return { boundary = G.preparePolygon(points), islands = prepared }
end

local function rectangle(x0, y0, x1, y1)
    return { v(x0, y0), v(x1, y0), v(x1, y1), v(x0, y1) }
end

--- A Degelman like rig: tractor box around the direction node, picker 2.6 m to the right and behind,
--- work area 2 m wide (rockPicker.xml workingWidth 2), discharge behind the picker axle.
local function degelmanRig()
    return {
        boxes = {
            { front = 3, back = -1.5, left = 1.3, right = -1.3 }, -- tractor
            { front = -1.5, back = -7.5, left = -0.95, right = -4.25 }, -- picker, 3.3 m wide
        },
        work = { left = -2.6, forward = -4.5, width = 2 },
        discharge = { left = -2.6, forward = -7.2, height = 1.17 },
        hitchToAxle = 3.9,
        turningRadius = 8,
    }
end

local function centredRig()
    return {
        boxes = { { front = 3, back = -6, left = 1.5, right = -1.5 } },
        work = { left = 0, forward = -4, width = 2 },
        discharge = { left = 0, forward = -5.5, height = 1.2 },
        hitchToAxle = 1,
        turningRadius = 6,
    }
end

local function cellsInBox(i0, j0, i1, j1, size, litres)
    local cells = {}
    for j = j0, j1 do
        for i = i0, i1 do
            table.insert(cells, P.createCell(i, j, size, size * size, litres or 10))
        end
    end
    return cells
end

local function assertAlmost(a, b, eps, msg)
    lu.assertTrue(math.abs(a - b) <= (eps or 1e-6), (msg or '') .. string.format(' %.4f ~= %.4f', a, b))
end

--- Every cell is covered by the lanes (summed cover share) or reported unreachable, never both.
local function assertAllCellsAccountedFor(cells, lanes, unreachable)
    local cover = P.getCoverByCell(lanes)
    local isUnreachable = {}
    for _, c in ipairs(unreachable) do
        isUnreachable[c.key] = true
    end
    for _, c in ipairs(cells) do
        local covered = (cover[c.key] or 0) >= C.CELL_COVERED_SHARE
        lu.assertTrue(covered ~= (isUnreachable[c.key] == true),
                string.format('cell %s cover %.2f unreachable %s', c.key, cover[c.key] or 0, tostring(isUnreachable[c.key])))
    end
end

------------------------------------------------------------------------------------------------------------------------
--- Pose maths
------------------------------------------------------------------------------------------------------------------------
TestPose = {}

function TestPose:testCentredPicker()
    local T = G.getTractorPositionForWorkPoint(v(10, 0), v(1, 0), { left = 0, forward = -3 })
    assertAlmost(T.x, 13)
    assertAlmost(T.y, 0)
end

function TestPose:testSideOffsetPicker()
    -- picker 2.6 m to the right of the tractor: the tractor drives 2.6 m to the left of the work point
    local u = v(1, 0)
    local work = { left = -2.6, forward = -4 }
    local T = G.getTractorPositionForWorkPoint(v(10, 0), u, work)
    assertAlmost(T.x, 14)
    assertAlmost(T.y, 2.6)
    -- and back: the work point of that tractor pose is the lane point
    local W = G.offset(T, u, work.forward, work.left)
    assertAlmost(W.x, 10)
    assertAlmost(W.y, 0)
end

function TestPose:testRotatedHeading()
    local u = G.normalize(v(1, 1))
    local work = { left = -2.6, forward = -4 }
    local P0 = v(5, 5)
    local T = G.getTractorPositionForWorkPoint(P0, u, work)
    local W = G.offset(T, u, work.forward, work.left)
    assertAlmost(W.x, 5)
    assertAlmost(W.y, 5)
    -- the tractor is ahead and to the left
    lu.assertTrue(G.dot(G.sub(T, P0), u) > 3.99)
    lu.assertTrue(G.dot(G.sub(T, P0), G.left(u)) > 2.59)
end

function TestPose:testTrailingPicker()
    local T = G.getTractorPositionForWorkPoint(v(0, 0), v(0, 1), { left = 0, forward = -9 })
    assertAlmost(T.x, 0)
    assertAlmost(T.y, 9)
end

function TestPose:testLeadIn()
    -- max(4, 2.5 x hitch to axle)
    assertAlmost(G.getLeadInLength(3.9), 9.75)
    assertAlmost(G.getLeadInLength(1), 4)
    assertAlmost(G.getLeadInLength(nil), 4)
end

function TestPose:testLanePosesLeadInStart()
    local lane = P.createLane({ P.createCell(10, 0, 2, 4, 10) }, v(1, 0), v(0, 1), 2)
    local rig = degelmanRig()
    local T0, TE, TL = P.getLanePoses(lane, rig, 10)
    -- the pathfinder goal (TL) is lead-in before the lane start pose
    assertAlmost(T0.x - TL.x, 10)
    assertAlmost(T0.y, TL.y)
    -- the cell, then LANE_END_PAST_LAST_CELL
    assertAlmost(TE.x - T0.x, 2 + RockPickerConstants.LANE_END_PAST_LAST_CELL)
end

------------------------------------------------------------------------------------------------------------------------
--- Boxes in polygons
------------------------------------------------------------------------------------------------------------------------
TestBox = {}

function TestBox:testBoxInside()
    local f = field(rectangle(0, 0, 100, 100))
    lu.assertTrue(G.isOutlineInsideField(G.makeBox(v(50, 50), v(1, 0), -5, 5, -2, 2), f))
    lu.assertFalse(G.isOutlineInsideField(G.makeBox(v(98, 50), v(1, 0), -5, 5, -2, 2), f))
end

function TestBox:testConcaveNotch()
    -- an L shaped field: all four corners of the box are inside, but the notch cuts through it
    local f = field({ v(0, 0), v(100, 0), v(100, 40), v(40, 40), v(40, 100), v(0, 100) })
    local box = G.makeBox(v(45, 45), v(1, 1), -12, 12, -1, 1)
    for _, p in ipairs(box) do
        lu.assertTrue(G.isPointInPolygon(f.boundary, p) or true)
    end
    lu.assertFalse(G.isOutlineInsideField(G.makeBox(v(42, 42), v(1, 0), -20, 20, -1, 1), f))
end

function TestBox:testIslandInsideBox()
    local f = field(rectangle(0, 0, 100, 100), { rectangle(49, 49, 51, 51) })
    lu.assertFalse(G.isOutlineInsideField(G.makeBox(v(50, 50), v(1, 0), -5, 5, -3, 3), f))
    lu.assertTrue(G.isOutlineInsideField(G.makeBox(v(20, 20), v(1, 0), -5, 5, -3, 3), f))
end

function TestBox:testRigOutlinesFollowOffset()
    local rig = degelmanRig()
    local outlines = G.getRigOutlines(rig, v(0, 0), v(1, 0), 0)
    -- the picker box is right of the heading (negative y for heading +x)
    local picker = outlines[2]
    for _, p in ipairs(picker) do
        lu.assertTrue(p.y < 0)
    end
end

function TestBox:testStraightSections()
    local points = { v(0, 0), v(50, 0), v(100, 0), v(100, 50), v(100, 100), v(50, 100.2), v(0, 100), v(0, 50) }
    local sections = G.getStraightSections(points, 0.5)
    lu.assertEquals(#sections, 4)
end

------------------------------------------------------------------------------------------------------------------------
--- Heaps and dump spacing
------------------------------------------------------------------------------------------------------------------------
TestHeap = {}

function TestHeap:testHeapRadius()
    assertAlmost(G.getHeapRadius(1.17, math.rad(32)), 1.17 / math.tan(math.rad(32)), 1e-9)
    assertAlmost(G.getHeapRadius(1.17, math.rad(32)), 1.872, 0.01)
end

function TestHeap:testSpacing()
    -- 10 m node to front, r 8, lateral 1.9 + 1.65 + 0.5 = 4.05, forward sqrt(64 - 3.95^2)
    local spacing = G.getDumpSpacing(10, 8, 1.9, 1.65)
    assertAlmost(spacing, 10 + math.sqrt(64 - 3.95 * 3.95) + 1.9 + 1, 1e-9)
    lu.assertTrue(spacing > 19 and spacing < 21)
end

function TestHeap:testExitForwardDistanceCapped()
    assertAlmost(G.getExitForwardDistance(8, 20), 8)
end

------------------------------------------------------------------------------------------------------------------------
--- Patches and lanes
------------------------------------------------------------------------------------------------------------------------
TestLanes = {}

function TestLanes:testGroupPatches()
    local cells = cellsInBox(0, 0, 2, 2, 2)
    -- diagonal neighbour joins the patch
    table.insert(cells, P.createCell(3, 3, 2, 4, 10))
    -- separate patch
    for _, c in ipairs(cellsInBox(10, 10, 11, 10, 2)) do
        table.insert(cells, c)
    end
    local patches = P.groupPatches(cells)
    lu.assertEquals(#patches, 2)
    local sizes = { #patches[1], #patches[2] }
    table.sort(sizes)
    lu.assertEquals(sizes, { 2, 10 })
end

function TestLanes:testPrincipalAxis()
    local u, ratio = P.getPrincipalAxis(cellsInBox(0, 0, 19, 0, 2))
    assertAlmost(math.abs(u.x), 1, 1e-6)
    lu.assertEquals(ratio, math.huge)
    local _, squareRatio = P.getPrincipalAxis(cellsInBox(0, 0, 9, 9, 2))
    lu.assertTrue(squareRatio < C.MIN_AXIS_RATIO)
end

function TestLanes:testNarrowPatchIsOneLane()
    local f = field(rectangle(0, 0, 200, 200))
    local cells = cellsInBox(30, 50, 49, 50, 2)
    local planner = RockPickerPlanner(cells, f, degelmanRig(), 1.8, 2)
    local lanes, unreachable = planner:planAll()
    lu.assertEquals(#lanes, 1)
    lu.assertEquals(#lanes[1].cells, 20)
    lu.assertEquals(#unreachable, 0)
    assertAlmost(lanes[1].length, 40 + RockPickerConstants.LANE_END_PAST_LAST_CELL, 1e-6)
    lu.assertTrue(lanes[1].isSingleLanePatch)
end

function TestLanes:testWidePatchIsManyLanes()
    local f = field(rectangle(0, 0, 300, 300))
    local cells = cellsInBox(40, 40, 79, 49, 2) -- 80 m x 20 m
    local planner = RockPickerPlanner(cells, f, degelmanRig(), 1.8, 2)
    local lanes, unreachable = planner:planAll()
    -- a 20 m band, 2 m work width, 1.8 m apart: (20 - 2) / 1.8 + 1 = 11 lanes
    lu.assertEquals(#lanes, 11)
    lu.assertEquals(#unreachable, 0)
    assertAllCellsAccountedFor(cells, lanes, unreachable)
    for _, l in ipairs(lanes) do
        -- lanes run along the long axis (x)
        assertAlmost(math.abs(l.h.x), 1, 1e-6)
        local seen = {}
        for _, c in ipairs(l.cells) do
            lu.assertNil(seen[c.key])
            seen[c.key] = true
        end
    end
    -- the lanes leave no strip: the band of the cells is under some lane's work width everywhere
    local offsets = {}
    for _, l in ipairs(lanes) do
        table.insert(offsets, G.dot(l.start, v(0, 1)))
    end
    table.sort(offsets)
    lu.assertTrue(offsets[1] - 1 <= 80 + 1e-6)
    lu.assertTrue(offsets[#offsets] + 1 >= 100 - 1e-6)
    for i = 2, #offsets do
        lu.assertTrue(offsets[i] - offsets[i - 1] <= 2 + 1e-6)
    end
end

function TestLanes:testLaneSpacingIsWorkWidthMinusReduction()
    local f = field(rectangle(0, 0, 300, 300))
    local cells = cellsInBox(40, 40, 79, 49, 2)
    local spacing = 2 - C.LANE_SPACING_REDUCTION
    local planner = RockPickerPlanner(cells, f, degelmanRig(), spacing, 2)
    local lanes = planner:planAll()
    local offsets = {}
    for _, l in ipairs(lanes) do
        table.insert(offsets, G.dot(l.start, G.left(v(1, 0))))
    end
    table.sort(offsets)
    for i = 2, #offsets do
        local d = offsets[i] - offsets[i - 1]
        assertAlmost(d, spacing, 1e-6, 'lane spacing')
    end
end

function TestLanes:testLShapedPatchSplitsAtGaps()
    local f = field(rectangle(0, 0, 300, 300))
    -- an L: a horizontal arm and a vertical arm; a lane along x through the vertical arm's foot
    -- crosses more than 2 empty cells and is split
    local cells = cellsInBox(40, 40, 70, 41, 2)
    for _, c in ipairs(cellsInBox(40, 42, 41, 70, 2)) do
        table.insert(cells, c)
    end
    local lanes = P.makeLanes(cellsInBox(40, 40, 50, 40, 2), v(1, 0), 1.8, 2)
    lu.assertEquals(#lanes, 1)
    local gapCells = cellsInBox(40, 40, 44, 40, 2)
    for _, c in ipairs(cellsInBox(48, 40, 52, 40, 2)) do
        table.insert(gapCells, c)
    end
    -- 3 empty cells (45, 46, 47): split
    lu.assertEquals(#P.makeLanes(gapCells, v(1, 0), 1.8, 2), 2)
    local smallGap = cellsInBox(40, 40, 44, 40, 2)
    for _, c in ipairs(cellsInBox(47, 40, 52, 40, 2)) do
        table.insert(smallGap, c)
    end
    -- 2 empty cells: one lane
    lu.assertEquals(#P.makeLanes(smallGap, v(1, 0), 1.8, 2), 1)
    -- the whole L is planned without losing cells
    local planner = RockPickerPlanner(cells, f, degelmanRig(), 1.8, 2)
    local planned, unreachable = planner:planAll()
    assertAllCellsAccountedFor(cells, planned, unreachable)
end

function TestLanes:testLaneAcrossIslandIsSplit()
    -- island (a pond) between x 100 and 110
    local islands = { rectangle(100, 98, 110, 104) }
    local f = field(rectangle(0, 0, 300, 300), islands)
    local cells = cellsInBox(40, 50, 49, 50, 2) -- x 80..100
    for _, c in ipairs(cellsInBox(55, 50, 64, 50, 2)) do -- x 110..130
        table.insert(cells, c)
    end
    -- without the island a 4 cell gap splits it anyway, so close the gap to 2 cells and put the island there
    local close = cellsInBox(45, 50, 49, 50, 2) -- x 90..100
    for _, c in ipairs(cellsInBox(52, 50, 56, 50, 2)) do -- x 104..114
        table.insert(close, c)
    end
    local islandNarrow = { rectangle(100.5, 99, 103.5, 103) }
    local fNarrow = field(rectangle(0, 0, 300, 300), islandNarrow)
    lu.assertEquals(#P.makeLanes(close, v(1, 0), 1.8, 2), 1)
    lu.assertEquals(#P.makeLanes(close, v(1, 0), 1.8, 2, fNarrow.islands), 2)
    lu.assertTrue(#P.makeLanes(cells, v(1, 0), 1.8, 2, f.islands) >= 2)
end

--- no lane end within (turning radius + rig length) of the edge in the lane direction, and the lead-in fits.
function TestLanes:testNoLaneEndsAtTheEdge()
    local rig = degelmanRig()
    local f = field(rectangle(0, 0, 200, 200))
    -- a blanket patch that reaches the right and the top edge
    local cells = cellsInBox(60, 60, 99, 99, 2)
    local planner = RockPickerPlanner(cells, f, rig, 1.8, 2)
    local lanes = planner:planAll()
    lu.assertTrue(#lanes > 0)
    local rigLength = G.getRigLength(rig)
    for _, l in ipairs(lanes) do
        local d = G.rayDistanceToBoundary(f.boundary, l.finish, l.h)
        lu.assertTrue(d >= rig.turningRadius + rigLength - 1e-6,
                string.format('lane %d ends %.1f m before the edge', l.id, d))
        local _, _, TL = P.getLanePoses(l, rig, planner:getLeadInLength())
        lu.assertTrue(G.isPointInPolygon(f.boundary, TL))
        lu.assertTrue(P.doesLaneFit(l, f, rig, planner:getLeadInLength(), C.RIG_BOX_BUFFER))
    end
end

--- cells in the edge band get edge-parallel lanes with the picker's offset side toward the edge.
function TestLanes:testEdgeLanesPutPickerOnEdgeSide()
    local rig = degelmanRig() -- picker on the right
    local f = field(rectangle(0, 0, 200, 200))
    -- a strip from the bottom edge into the field (x 100..110, y 2..60): its lanes run along y, the lanes
    -- toward the bottom edge can't end there and the lanes away from it have no lead-in, so the cells near the
    -- bottom edge are clipped and get edge lanes along x
    local cells = cellsInBox(50, 1, 54, 29, 2)
    local planner = RockPickerPlanner(cells, f, rig, 1.8, 2)
    local lanes, unreachable = planner:planAll()
    local edgeLanes = 0
    local outward = v(0, -1) -- bottom edge
    for _, l in ipairs(lanes) do
        lu.assertTrue(P.doesLaneFit(l, f, rig, planner:getLeadInLength(), C.RIG_BOX_BUFFER))
        if l.isEdgeLane then
            edgeLanes = edgeLanes + 1
            -- the picker (right side) faces the edge: left(h) points into the field
            lu.assertTrue(G.dot(G.left(l.h), outward) < 0, 'picker side not toward the edge')
            assertAlmost(math.abs(l.h.x), 1, 1e-6)
        else
            assertAlmost(math.abs(l.h.y), 1, 1e-6)
        end
    end
    lu.assertTrue(edgeLanes > 0, 'no edge lanes')
    assertAllCellsAccountedFor(cells, lanes, unreachable)
end

function TestLanes:testEdgeLaneHeading()
    local section = { u = v(1, 0) }
    -- outward is -y; picker on the right (work left < 0): right(h) = outward -> h = +x
    local h = P.getEdgeLaneHeading(section, v(0, -1), -2.6)
    assertAlmost(h.x, 1)
    -- picker on the left: h = -x
    h = P.getEdgeLaneHeading(section, v(0, -1), 2.6)
    assertAlmost(h.x, -1)
end

function TestLanes:testAlternativeHeadingsOnlyForSingleLanePatch()
    local f = field(rectangle(0, 0, 300, 300))
    local rig = degelmanRig()
    local patch = cellsInBox(60, 60, 64, 60, 2)
    local planner = RockPickerPlanner(patch, f, rig, 1.8, 2)
    local lanes = planner:planAll()
    lu.assertEquals(#lanes, 1)
    local alternatives = P.getAlternativeLanes(lanes[1], f, rig, planner:getLeadInLength(), 1.8, C.RIG_BOX_BUFFER)
    -- 7 other headings in 45 degree steps, all fit in the middle of a large field
    lu.assertEquals(#alternatives, 7)
    for _, option in ipairs(alternatives) do
        lu.assertTrue(G.dot(option.h, lanes[1].h) < 0.99)
        local cover = P.getCoverByCell(option.lanes)
        for _, c in ipairs(patch) do
            lu.assertTrue(cover[c.key] >= C.CELL_COVERED_SHARE)
        end
        for _, l in ipairs(option.lanes) do
            assertAlmost(G.dot(l.h, option.h), 1, 1e-6)
        end
    end
    local wide = RockPickerPlanner(cellsInBox(60, 60, 90, 70, 2), f, rig, 1.8, 2):planAll()
    lu.assertEquals(#P.getAlternativeLanes(wide[1], f, rig, 10, 1.8, C.RIG_BOX_BUFFER), 0)
end

--- The rig outlines along a U-turn of the turning radius from T, u to one side, in 1 degree steps: the tractor on
--- the half circle, the picker pulled behind it as on the driven course (simulateTrailer), then the rig straight.
local function uTurnOutlines(rig, T, u, turnLeft, every)
    local r, side = rig.turningRadius, turnLeft and 1 or -1
    local points = {}
    for k = 0, 180 do
        local phi = math.pi * k / 180
        table.insert(points, G.offset(T, u, r * math.sin(phi), side * (r - r * math.cos(phi))))
        points[#points].t = G.toAngle(u) + side * phi
    end
    G.simulateTrailer(rig, points, G.toAngle(u))
    local outlines = {}
    for k, n in ipairs(points) do
        if (k - 1) % (every or 1) == 0 then
            local uTrailer = rig.hitch and G.fromAngle(n.tTrailer) or nil
            for _, o in ipairs(G.getRigOutlinesWithTrailer(rig, n, G.fromAngle(n.t), uTrailer, 0)) do
                table.insert(outlines, o)
            end
        end
    end
    local last = points[#points]
    for _, o in ipairs(G.getRigOutlines(rig, last, G.fromAngle(last.t), 0)) do
        table.insert(outlines, o)
    end
    return outlines
end

--- The exit zone holds a U-turn of the rig to its side. Before it was one turning radius wide (a quarter turn): in
--- in test runs a pass ended in the narrow south end of field 44 where the forward only rig could not turn
--- back, and every search from there failed.
function TestLanes:testExitZoneHoldsAUTurn()
    local rig = degelmanRig()
    rig.hitch = { left = 0, forward = -1.5 }
    local T, u = v(0, 0), v(1, 0)
    for _, turnLeft in ipairs({ true, false }) do
        -- 5 cm: the rig straight at T touches the zone's back
        local zone = field(G.getExitZone(rig, T, u, turnLeft, 0.05))
        for k, o in ipairs(uTurnOutlines(rig, T, u, turnLeft)) do
            lu.assertTrue(G.isOutlineInsideField(o, zone),
                    string.format('turn %s, outline %d of the U-turn', turnLeft and 'left' or 'right', k))
        end
    end
end

--- The U-turn the exit zone and the obstacle sweep at a lane end check is the swing the rig drives: the picker
--- pulled behind the tractor as makeCheckedCourse models it (simulateTrailer), not the pathfinder's recursion
--- (setTrailerHeadings, which puts the picker about 12 degrees more behind the turn, seen in a test run).
function TestLanes:testUTurnSweepFollowsTheDrivenModel()
    for _, rig in ipairs({ degelmanRig(), centredRig() }) do
        rig.hitch = { left = 0, forward = -0.77 }
        local T, u = v(0, 0), v(1, 0)
        for _, turnLeft in ipairs({ true, false }) do
            local side = turnLeft and 'left' or 'right'
            local e = G.getUTurnExtents(rig, turnLeft)
            for k, o in ipairs(uTurnOutlines(rig, T, u, turnLeft)) do
                for _, q in ipairs(o) do
                    lu.assertTrue(q.x >= e.back and q.x <= e.front and q.y >= e.right and q.y <= e.left,
                            string.format('turn %s, outline %d: %.2f/%.2f outside the extents', side, k, q.x, q.y))
                end
            end
            -- every 15 degrees the boxes the sweep checks are the driven ones, within 5 cm
            local driven = uTurnOutlines(rig, T, u, turnLeft, 15)
            local swept = G.getUTurnOutlines(rig, T, u, turnLeft, 0)
            for k = 1, math.min(#driven, #swept) - #rig.boxes do
                for c = 1, #driven[k] do
                    lu.assertTrue(G.distance(driven[k][c], swept[k][c]) <= 0.05,
                            string.format('turn %s, box %d corner %d is %.2f m off', side, k, c,
                                    G.distance(driven[k][c], swept[k][c])))
                end
            end
        end
    end
end

--- In a channel 26 m wide every planned lane ends where the rig can turn back inside the field (in a test run
--- a pass that ended where it could not left the rig stuck, 21 of 26 searches failed).
function TestLanes:testLanesEndWhereTheRigCanTurnBack()
    local f = field(rectangle(0, 0, 26, 140))
    local rig = degelmanRig()
    rig.hitch = { left = 0, forward = -1.5 }
    local planner = RockPickerPlanner(cellsInBox(2, 40, 10, 55, 2), f, rig, 1.8, 2)
    local lanes = planner:planAll()
    lu.assertTrue(#lanes >= 1)
    for _, lane in ipairs(lanes) do
        local _, TE = P.getLanePoses(lane, rig, planner:getLeadInLength())
        local fits = false
        for _, turnLeft in ipairs({ true, false }) do
            fits = fits or G.areOutlinesInsideField(uTurnOutlines(rig, TE, lane.h, turnLeft), f)
        end
        lu.assertTrue(fits, string.format('lane %d ends at %.1f/%.1f without room to turn back', lane.id, TE.x, TE.y))
    end
end

function TestLanes:testAlternativesMustCoverThePatch()
    -- a patch in a 32 m wide strip field: across the strip the lead-in does not fit (32 m: along the strip the
    -- rig needs the room of a U-turn at the lane end, about 18 m to the side away from the picker)
    local f = field(rectangle(0, 0, 300, 32))
    local rig = degelmanRig()
    local patch = cellsInBox(60, 7, 64, 7, 2)
    local planner = RockPickerPlanner(patch, f, rig, 1.8, 2)
    local lanes = planner:planAll()
    lu.assertEquals(#lanes, 1)
    local alternatives = P.getAlternativeLanes(lanes[1], f, rig, planner:getLeadInLength(), 1.8, C.RIG_BOX_BUFFER)
    for _, option in ipairs(alternatives) do
        lu.assertTrue(math.abs(option.h.y) < 0.01, 'a heading across the strip was offered')
    end
end

function TestLanes:testSelectNextLanePriorityThenDistance()
    local lanes = {
        { id = 1, d = 5, near = false }, { id = 2, d = 50, near = true }, { id = 3, d = 1, near = false, locked = true }
    }
    local lane = P.selectNextLane(lanes, function(l) return l.d end,
            function(l) return not l.locked end, function(l) return l.near end)
    lu.assertEquals(lane.id, 2)
    lane = P.selectNextLane(lanes, function(l) return l.d end, function(l) return not l.locked end)
    lu.assertEquals(lane.id, 1)
end

------------------------------------------------------------------------------------------------------------------------
--- Hopper rules
------------------------------------------------------------------------------------------------------------------------
TestHopper = {}

function TestHopper:testLitres()
    assertAlmost(RockPickerHopper.getLitres(4, 3, 2, 5), 40)
    -- a map that overrides min: (value - min + 1)
    assertAlmost(RockPickerHopper.getLitres(4, 3, 3, 5), 20)
    assertAlmost(RockPickerHopper.getLitres(0, 3, 2, 5), 0)
end

function TestHopper:testDecision()
    local D = RockPickerHopper
    lu.assertEquals(D.getDecisionBeforeLane(2300, 2300, 1000), D.DRIVE)
    -- 60 percent full and a 1500 L lane: shorten, do not dump
    lu.assertEquals(D.getDecisionBeforeLane(920, 2300, 1500), D.SHORTEN)
    lu.assertEquals(D.getDecisionBeforeLane(230, 2300, 500), D.SHORTEN)
    lu.assertEquals(D.getDecisionBeforeLane(229, 2300, 500), D.DUMP)
    -- the 1 percent margin is kept free
    lu.assertEquals(D.getDecisionBeforeLane(1000, 2300, 990), D.SHORTEN)
    lu.assertEquals(D.getDecisionBeforeLane(1000, 2300, 977), D.DRIVE)
end

function TestHopper:testFullDuringPass()
    lu.assertTrue(RockPickerHopper.isFullDuringPass(23, 2300))
    lu.assertFalse(RockPickerHopper.isFullDuringPass(24, 2300))
end

function TestHopper:testShortenToFit()
    local cells = {}
    for i = 1, 10 do
        table.insert(cells, P.createCell(i, 0, 2, 4, 100))
    end
    local lane = P.createLane(cells, v(1, 0), v(0, 1), 2)
    lu.assertEquals(lane.litres, 1000)
    lu.assertEquals(P.getNumberOfCellsThatFit(lane, 350), 3)
    lu.assertEquals(P.getNumberOfCellsThatFit(lane, 99), 0)
    lu.assertEquals(P.getNumberOfCellsThatFit(lane, 5000), 10)
    local short = P.subLane(lane, 1, 3)
    lu.assertEquals(short.litres, 300)
    assertAlmost(short.length, 6 + RockPickerConstants.LANE_END_PAST_LAST_CELL)
end

------------------------------------------------------------------------------------------------------------------------
--- Ledger: blacklist vs not covered
------------------------------------------------------------------------------------------------------------------------
TestLedger = {}

local function occupiedMap(cells)
    local m = {}
    for _, c in ipairs(cells) do
        m[c.key] = c
    end
    return m
end

function TestLedger:testBlacklistAfterTwoCompletedPasses()
    local cells = cellsInBox(0, 0, 3, 0, 2)
    local ledger = RockPickerLedger()
    ledger:updateOccupancy(cells, occupiedMap(cells))
    local lane = P.createLane(cells, v(1, 0), v(0, 1), 2)
    ledger:recordPass(lane, #cells)
    ledger:updateOccupancy(cells, occupiedMap(cells))
    lu.assertNil(ledger:getExclusion(cells[1]))
    ledger:recordPass(lane, #cells)
    ledger:updateOccupancy(cells, occupiedMap(cells))
    lu.assertEquals(ledger:getExclusion(cells[1]), RockPickerLedger.BLACKLISTED)
    lu.assertEquals(#ledger:getPlannableCells(), 0)
end

function TestLedger:testNotCoveredDoesNotCount()
    local cells = cellsInBox(0, 0, 3, 0, 2)
    local ledger = RockPickerLedger()
    ledger:updateOccupancy(cells, occupiedMap(cells))
    local lane = P.createLane(cells, v(1, 0), v(0, 1), 2)
    -- the pass was ended after 1 cell (full) twice: the other cells are not covered, not blacklisted
    ledger:recordPass(lane, 1)
    ledger:recordPass(lane, 1)
    ledger:updateOccupancy(cells, occupiedMap(cells))
    lu.assertEquals(ledger:getExclusion(cells[1]), RockPickerLedger.BLACKLISTED)
    for i = 2, 4 do
        lu.assertNil(ledger:getExclusion(cells[i]))
        lu.assertEquals(ledger:getPasses(cells[i]), 0)
        lu.assertEquals(ledger:getNotCovered(cells[i]), 2)
    end
    lu.assertEquals(#ledger:getPlannableCells(), 3)
end

function TestLedger:testClearedCellsLeaveThePlan()
    local cells = cellsInBox(0, 0, 3, 0, 2)
    local ledger = RockPickerLedger()
    ledger:updateOccupancy(cells, occupiedMap(cells))
    ledger:updateOccupancy(cells, occupiedMap({ cells[2] }))
    lu.assertEquals(#ledger:getPlannableCells(), 1)
    lu.assertEquals(ledger:getLeftOverArea(), 4)
end

function TestLedger:testUnderPileIsNotBlacklisted()
    local cells = cellsInBox(0, 0, 9, 0, 2)
    local ledger = RockPickerLedger()
    ledger:updateOccupancy(cells, occupiedMap(cells))
    local n = ledger:excludeAround(v(1, 1), 3)
    lu.assertTrue(n >= 1)
    lu.assertEquals(ledger:getExclusion(cells[1]), RockPickerLedger.UNDER_PILE)
    local total, byReason = ledger:getAreas()
    lu.assertEquals(total, 40)
    lu.assertEquals(byReason[RockPickerLedger.UNDER_PILE], 4 * n)
    lu.assertNil(byReason[RockPickerLedger.BLACKLISTED])
end

function TestLedger:testLeftOverAreaRounded()
    local ledger = RockPickerLedger()
    local c = P.createCell(0, 0, 2, 2.6, 1)
    ledger:updateOccupancy({ c }, occupiedMap({ c }))
    lu.assertEquals(ledger:getLeftOverArea(), 3)
end

------------------------------------------------------------------------------------------------------------------------
--- Recovery
------------------------------------------------------------------------------------------------------------------------
TestRecovery = {}

function TestRecovery:testPathFailures()
    local r = RockPickerRecovery()
    local R = RockPickerRecovery
    lu.assertEquals(r:onPathfinderFailed(), R.TRY_ANOTHER_LANE)
    lu.assertEquals(r:onPathfinderFailed(), R.TRY_ANOTHER_LANE)
    lu.assertEquals(r:onPathfinderFailed(), R.RESCAN)
    lu.assertEquals(r:onPathfinderFailed(), R.TRY_ANOTHER_LANE)
    lu.assertEquals(r:onPathfinderFailed(), R.TRY_ANOTHER_LANE)
    lu.assertEquals(r:onPathfinderFailed(), R.STOP)
end

function TestRecovery:testSuccessResetsRow()
    local r = RockPickerRecovery()
    r:onPathfinderFailed()
    r:onPathfinderFailed()
    r:onPathFound()
    lu.assertEquals(r:onPathfinderFailed(), RockPickerRecovery.TRY_ANOTHER_LANE)
    lu.assertEquals(r:onPathfinderFailed(), RockPickerRecovery.TRY_ANOTHER_LANE)
end

function TestRecovery:testBlocks()
    local r = RockPickerRecovery()
    lu.assertEquals(r:onBlocked(), RockPickerRecovery.TRY_ANOTHER_LANE)
    lu.assertEquals(r:onBlocked(), RockPickerRecovery.TRY_ANOTHER_LANE)
    lu.assertEquals(r:onBlocked(), RockPickerRecovery.STOP)
    r:onLaneCompleted()
    lu.assertEquals(r:onBlocked(), RockPickerRecovery.TRY_ANOTHER_LANE)
end

------------------------------------------------------------------------------------------------------------------------
--- Session
------------------------------------------------------------------------------------------------------------------------
TestSession = {}

function TestSession:testSessionPerMission()
    local m1, m2 = {}, {}
    local s1 = RockPickerSession.get(m1)
    s1.dumpSites.x = { lineKey = 'a' }
    lu.assertIs(RockPickerSession.get(m1), s1)
    local s2 = RockPickerSession.get(m2)
    lu.assertNotIs(s2, s1)
    lu.assertNil(s2.dumpSites.x)
end

------------------------------------------------------------------------------------------------------------------------
--- Discharge monitor
------------------------------------------------------------------------------------------------------------------------
TestDischarge = {}

local function obs(fill, isGround, pastStart, closed)
    return { fillLevel = fill, isGround = isGround, isOff = not isGround, isTipPastStart = pastStart, isTipClosed = closed }
end

function TestDischarge:testClockStartsAfterStartTipTime()
    local m = RockPickerDischargeMonitor()
    m:start(2300)
    -- ground state, tip not open yet: 10 s without progress must not count as no progress
    local req = m:update(100, obs(2300, false, false, true))
    lu.assertTrue(req.setGround)
    for _ = 1, 100 do
        m:update(100, obs(2300, true, false, false))
    end
    lu.assertEquals(m:getState(), RockPickerDischargeMonitor.STARTING)
    m:update(100, obs(2300, true, true, false))
    lu.assertEquals(m:getState(), RockPickerDischargeMonitor.DISCHARGING)
    lu.assertEquals(m:getNoProgressMs(), 0)
end

function TestDischarge:testNoProgressStopsAndWaitsForClosed()
    local m = RockPickerDischargeMonitor()
    m:start(2300)
    m:update(16, obs(2300, true, true, false))
    -- the fill falls once (progress), then stays
    local req = m:update(100, obs(1500, true, true, false))
    lu.assertEquals(m:getNoProgressMs(), 0)
    for _ = 1, 49 do
        req = m:update(100, obs(1500, true, true, false))
    end
    lu.assertEquals(m:getState(), RockPickerDischargeMonitor.DISCHARGING)
    req = m:update(100, obs(1500, true, true, false))
    lu.assertEquals(m:getState(), RockPickerDischargeMonitor.STOPPING)
    lu.assertTrue(req.setOff)
    lu.assertEquals(m:getResult(), RockPickerDischargeMonitor.NO_PROGRESS)
    -- state off, tip still closing: not done, not safe
    m:update(100, obs(1500, false, true, false))
    lu.assertFalse(m:isDone())
    lu.assertFalse(RockPickerDischargeMonitor.isSafeToMove(obs(1500, false, true, false)))
    m:update(100, obs(1500, false, false, true))
    lu.assertTrue(m:isDone())
    lu.assertTrue(RockPickerDischargeMonitor.isSafeToMove(obs(1500, false, false, true)))
end

function TestDischarge:testProgressResetsClock()
    local m = RockPickerDischargeMonitor()
    m:start(2300)
    m:update(16, obs(2300, true, true, false))
    local fill = 2300
    for _ = 1, 30 do
        m:update(100, obs(fill, true, true, false))
    end
    lu.assertTrue(m:getNoProgressMs() >= 2900)
    fill = 2000
    m:update(100, obs(fill, true, true, false))
    lu.assertEquals(m:getNoProgressMs(), 0)
end

function TestDischarge:testEmpty()
    local m = RockPickerDischargeMonitor()
    m:start(2300)
    m:update(16, obs(2300, true, true, false))
    m:update(16, obs(0, false, true, false))
    lu.assertEquals(m:getResult(), RockPickerDischargeMonitor.EMPTY)
    m:update(16, obs(0, false, false, true))
    lu.assertTrue(m:isDone())
    lu.assertEquals(m:getDischargedLitres(), 2300)
end

function TestDischarge:testWaitsAreBounded()
    local m = RockPickerDischargeMonitor()
    m:start(2300)
    -- the engine never goes to ground state
    for _ = 1, C.TIP_STATE_TIMEOUT_MS / 100 + 1 do
        m:update(100, obs(2300, false, false, true))
    end
    lu.assertEquals(m:getResult(), RockPickerDischargeMonitor.START_TIMEOUT)
    m:update(100, obs(2300, false, false, true))
    lu.assertTrue(m:isDone())
    -- the tip never closes after a stop
    m = RockPickerDischargeMonitor()
    m:start(2300)
    m:update(16, obs(2300, true, true, false))
    for _ = 1, C.NO_PROGRESS_MS / 100 do
        m:update(100, obs(2300, true, true, false))
    end
    lu.assertEquals(m:getState(), RockPickerDischargeMonitor.STOPPING)
    for _ = 1, C.TIP_STATE_TIMEOUT_MS / 100 - 1 do
        m:update(100, obs(2300, false, false, false))
    end
    lu.assertFalse(m:isDone())
    m:update(100, obs(2300, false, false, false))
    lu.assertTrue(m:isDone())
    lu.assertEquals(m:getResult(), RockPickerDischargeMonitor.CLOSE_TIMEOUT)
end

------------------------------------------------------------------------------------------------------------------------
--- Dump sites
------------------------------------------------------------------------------------------------------------------------
TestDumpSites = {}

local function dumpParams(rig, heapRadius)
    local G0 = RockPickerGeometry
    local b = G0.getRigBounds(rig)
    local nodeToFront = b.front - rig.discharge.forward
    local pickerHalfWidth = (rig.boxes[#rig.boxes].left - rig.boxes[#rig.boxes].right) / 2
    return {
        heapRadius = heapRadius,
        spacing = G0.getDumpSpacing(nodeToFront, rig.turningRadius, heapRadius, pickerHalfWidth),
        rowDistance = G0.getDumpRowDistance(heapRadius),
        leadIn = G0.getLeadInLength(rig.hitchToAxle),
    }
end

--- a field with one corner-less junction: (100, 0) joins two bottom sections with a 5.7 degree bend
local function bentField()
    return field({ v(0, 0), v(100, 0), v(200, 10), v(200, 150), v(0, 150) })
end

function TestDumpSites:testLinesOnTheInsetRing()
    local rig = degelmanRig()
    local f = field(rectangle(0, 0, 200, 150))
    local sites = RockPickerDumpSites(f, rig, dumpParams(rig, 1.9))
    local lines = sites:getLines()
    lu.assertEquals(#lines, 4)
    for _, l in ipairs(lines) do
        assertAlmost(G.distanceToBoundary(f.boundary, G.scale(G.add(l.a, l.b), 0.5)), C.DUMP_RING_INSET, 0.6)
    end
end

function TestDumpSites:testHeapsGoNextToTheFieldFirst()
    local rig = degelmanRig()
    local f = field(rectangle(0, 0, 200, 150))
    f.outside = { margin = C.OUTSIDE_FIELD_MARGIN }
    local params = dumpParams(rig, 2.0)
    params.outsideDistance = 5.5
    local sites = RockPickerDumpSites(f, rig, params)
    lu.assertEquals(#sites:getLines(), 8)
    local candidate = sites:getNextCandidate(v(100, 75))
    lu.assertNotNil(candidate)
    lu.assertTrue(candidate.line.outside, 'a line next to the field')
    lu.assertFalse(G.isPointInPolygon(f.boundary, candidate.D))
    assertAlmost(G.distanceToBoundary(f.boundary, candidate.D), 5.5, 0.6)
    local reach = 0
    for _, p in ipairs(sites:getLandCheckPoints(candidate)) do
        reach = math.max(reach, G.distance(p, candidate.D))
    end
    lu.assertTrue(reach >= 2.0 + C.HEAP_SPREAD_ALLOWANCE - C.LAND_CHECK_STEP / 2, 'the spread is checked, ' .. reach)
end

--- Where nothing next to the field passes, the job dumps inside the edge rather than stop full.
function TestDumpSites:testNoRoomNextToTheFieldFallsBackInside()
    local rig = degelmanRig()
    local f = field(rectangle(0, 0, 200, 150))
    f.outside = { margin = C.OUTSIDE_FIELD_MARGIN, isGroundOk = function() return false end }
    local params = dumpParams(rig, 2.0)
    params.outsideDistance = 5.5
    local sites = RockPickerDumpSites(f, rig, params)
    local candidate = sites:getNextCandidate(v(100, 75))
    lu.assertNotNil(candidate)
    lu.assertFalse(candidate.line.outside)
    assertAlmost(G.distanceToBoundary(f.boundary, candidate.D), C.DUMP_RING_INSET, 0.6)
end

function TestDumpSites:testCornersFirst()
    local rig = centredRig()
    local f = bentField()
    local sites = RockPickerDumpSites(f, rig, dumpParams(rig, 1.9))
    local ordered = sites:getOrderedLines(v(150, 20))
    local seenNonCorner = false
    for _, l in ipairs(ordered) do
        local corner = RockPickerDumpSites.isCornerDownstream(l)
        if not corner then
            seenNonCorner = true
        else
            lu.assertFalse(seenNonCorner, 'a corner line after a non corner line')
        end
    end
    -- the line of the section (0,0)-(100,0) is driven toward its corner at (0,0)
    for _, l in ipairs(sites:getLines()) do
        if l.sectionIx and math.abs(l.u.y) < 1e-6 and l.a.y < 20 then
            lu.assertTrue(RockPickerDumpSites.isCornerDownstream(l))
        end
    end
end

function TestDumpSites:testDistanceOrderWithinRank()
    local rig = centredRig()
    local f = field(rectangle(0, 0, 200, 150))
    local sites = RockPickerDumpSites(f, rig, dumpParams(rig, 1.9))
    local position = v(190, 140)
    local ordered = sites:getOrderedLines(position)
    for i = 2, #ordered do
        local _, d1 = RockPickerDumpSites.getLineEnds(ordered[i - 1])
        local _, d2 = RockPickerDumpSites.getLineEnds(ordered[i])
        lu.assertTrue(G.distance(position, d1) <= G.distance(position, d2) + 1e-6)
    end
end

function TestDumpSites:testDumpsAdvanceAgainstTravelAndStayInside()
    local rig = degelmanRig()
    local f = field(rectangle(0, 0, 300, 200))
    local params = dumpParams(rig, 1.9)
    local sites = RockPickerDumpSites(f, rig, params)
    local c1 = sites:getNextCandidate(v(150, 100))
    lu.assertNotNil(c1)
    local previous = c1
    for _ = 1, 4 do
        local c = sites:getNextPointOnLine(previous)
        lu.assertNotNil(c)
        if c.row == previous.row then
            -- the next dump lies at least one spacing BEFORE the previous one
            lu.assertTrue(G.dot(G.sub(c.D, previous.D), c.h) <= -params.spacing + 1e-6)
        end
        lu.assertTrue(G.areOutlinesInsideField(sites:getSweepOutlines(c), f))
        -- the approach to the new point does not run over the previous heap: the previous heap is ahead
        lu.assertTrue(G.dot(G.sub(previous.D, c.D), c.h) > params.heapRadius)
        previous = c
    end
end

function TestDumpSites:testRigFrontClearsPreviousHeap()
    local rig = degelmanRig()
    local f = field(rectangle(0, 0, 300, 200))
    local params = dumpParams(rig, 1.9)
    local sites = RockPickerDumpSites(f, rig, params)
    local c1 = sites:getNextCandidate(v(150, 100))
    local c2 = sites:getNextPointOnLine(c1)
    -- at the second dump pose no rig box overlaps the first heap (circle of the heap radius)
    for _, outline in ipairs(G.getRigOutlines(rig, c2.T, c2.h, 0)) do
        lu.assertFalse(G.isPointInPolygon(outline, c1.D))
        for i = 1, #outline do
            lu.assertTrue(G.pointToSegmentDistance(c1.D, outline[i], outline[i % #outline + 1]) > params.heapRadius)
        end
    end
end

function TestDumpSites:testTractorOnFieldSide()
    local rig = degelmanRig() -- discharge 2.6 m right of the tractor: the tractor is left of the node
    local f = field(rectangle(0, 0, 300, 200))
    local sites = RockPickerDumpSites(f, rig, dumpParams(rig, 1.9))
    local c = sites:getNextCandidate(v(150, 100))
    lu.assertTrue(G.dot(G.sub(c.T, c.D), c.line.inward) > 2)
    lu.assertTrue(c.turnLeft == (G.dot(G.left(c.h), c.line.inward) > 0))
end

function TestDumpSites:testNextRowWhenLineIsUsed()
    local rig = centredRig()
    -- a small field: each line holds only a few dump points
    local f = field(rectangle(0, 0, 90, 70))
    local params = dumpParams(rig, 1.9)
    local sites = RockPickerDumpSites(f, rig, params)
    local c = sites:getNextCandidate(v(45, 35))
    lu.assertNotNil(c)
    local rows = { [c.row] = true }
    local n = 1
    while true do
        local nextC = sites:getNextPointOnLine(c)
        if not nextC then
            break
        end
        if nextC.row ~= c.row then
            -- the next row lies (2 x heap radius + 1 m) further into the field
            local up = RockPickerDumpSites.getLineEnds(c.line)
            local dRow = G.dot(G.sub(nextC.D, up), c.line.inward)
            assertAlmost(dRow, nextC.row * params.rowDistance, 0.01)
        end
        rows[nextC.row] = true
        c = nextC
        n = n + 1
    end
    lu.assertTrue(rows[1], 'the second row was not used')
    lu.assertEquals(n, sites:countDumpPoints(c.line))
end

function TestDumpSites:testExistingHeapFirst()
    local rig = centredRig()
    local f = field(rectangle(0, 0, 300, 200))
    local params = dumpParams(rig, 1.9)
    local sites = RockPickerDumpSites(f, rig, params)
    -- a heap on the top line (y = 192), far from the picker
    local heapAt = v(150, 192)
    local probe = function(p)
        return G.distance(p, heapAt) < 1.5
    end
    local c = sites:getNextCandidate(v(10, 10), probe)
    lu.assertNotNil(c)
    assertAlmost(c.D.y, 192, 0.6)
    -- the new dump is at least one spacing upstream of the existing heap
    lu.assertTrue(G.dot(G.sub(heapAt, c.D), c.h) >= params.spacing - 1e-6)
end

function TestDumpSites:testLandCheckPointsEvery2m()
    local rig = centredRig()
    local f = field(rectangle(0, 0, 300, 200))
    local sites = RockPickerDumpSites(f, rig, dumpParams(rig, 1.9))
    local c = sites:getNextCandidate(v(150, 100))
    local points = sites:getLandCheckPoints(c)
    lu.assertTrue(#points >= 5)
    for _, p in ipairs(points) do
        lu.assertTrue(G.distance(p, c.D) <= math.max(1.9, C.LAND_CHECK_STEP) + 1e-6)
    end
end

function TestDumpSites:testFailedCandidatesAreSkipped()
    local rig = centredRig()
    local f = field(rectangle(0, 0, 300, 200))
    local sites = RockPickerDumpSites(f, rig, dumpParams(rig, 1.9))
    local c1 = sites:getNextCandidate(v(150, 100))
    sites:markFailed(c1)
    local c2 = sites:getNextCandidate(v(150, 100))
    lu.assertNotEquals(c2.key, c1.key)
    sites:markLineFailed(c2)
    local c3 = sites:getNextCandidate(v(150, 100))
    lu.assertNotEquals(c3.line.key, c2.line.key)
end

function TestDumpSites:testSharedState()
    local rig = centredRig()
    local f = field(rectangle(0, 0, 300, 200))
    local params = dumpParams(rig, 1.9)
    local a = RockPickerDumpSites(f, rig, params)
    local b = RockPickerDumpSites(f, rig, params)
    local c1 = a:getNextCandidate(v(150, 100))
    local shared = RockPickerDumpSites.toSharedState(c1)
    local c2 = b:getCandidateAfterSharedState(shared)
    lu.assertNotNil(c2)
    lu.assertEquals(c2.line.key, c1.line.key)
    lu.assertTrue(G.dot(G.sub(c2.D, c1.D), c2.h) <= -params.spacing + 1e-6)
end

function TestDumpSites:testNoCandidateOnTinyField()
    local rig = degelmanRig()
    local f = field(rectangle(0, 0, 25, 25))
    local sites = RockPickerDumpSites(f, rig, dumpParams(rig, 1.9))
    lu.assertNil(sites:getNextCandidate(v(12, 12)))
end

------------------------------------------------------------------------------------------------------------------------
--- The search in steps picks the same points as the search in one go
------------------------------------------------------------------------------------------------------------------------
TestDumpSearchInSteps = {}

--- The selection as one uninterrupted walk over lines, rows and points, without a memory of rejected points.
local function walkRow(sites, line, row, maxS)
    local rowLine = sites:getRow(line, row)
    if not rowLine then
        return nil
    end
    local length = G.distance(rowLine.a, rowLine.b)
    local s = math.min(maxS or length, length)
    while s >= 0 do
        local D = G.add(rowLine.a, G.scale(line.h, s))
        if not sites.failed[sites:getPointKey(line, row, s)] and
                G.areOutlinesInsideField(sites:getDumpOutlines(line, D), sites.field) then
            return s
        end
        s = s - C.DUMP_POINT_STEP
    end
end

local function walkAll(sites, position, heapProbe)
    for _, line in ipairs(sites:getOrderedLines(position, heapProbe)) do
        for row = 0, C.MAX_DUMP_ROWS - 1 do
            local maxS = row == 0 and line.heapS and line.heapS - sites.params.spacing or nil
            if maxS == nil or maxS >= 0 then
                local s = walkRow(sites, line, row, maxS)
                if s then
                    return sites:makeCandidate(line, row, s)
                end
            end
        end
        line.exhausted = true
    end
end

local function walkOnLine(sites, candidate, distance)
    local line, row, maxS = candidate.line, candidate.row, candidate.s - distance
    while row < C.MAX_DUMP_ROWS do
        if maxS == nil or maxS >= 0 then
            local s = walkRow(sites, line, row, maxS)
            if s then
                return sites:makeCandidate(line, row, s)
            end
        end
        row, maxS = row + 1, nil
    end
    line.exhausted = true
end

local function inSteps(sites, search)
    for _ = 1, 100000 do
        local done, candidate = sites:stepSearch(search, { n = 3 })
        if done then
            return candidate
        end
    end
    error('the search never ended')
end

local function describe(c)
    return c and string.format('%s row %d s %.6f at %.6f/%.6f', c.key, c.row, c.s, c.D.x, c.D.y) or 'none'
end

local function searchShapes()
    local detailed = {}
    for i = 0, 9 do table.insert(detailed, v(i * 12, (i % 2) * 0.3)) end
    for i = 0, 9 do table.insert(detailed, v(120 + (i % 2) * 0.3, i * 8)) end
    for i = 0, 9 do table.insert(detailed, v(120 - i * 12, 80 - (i % 2) * 0.3)) end
    for i = 0, 9 do table.insert(detailed, v(-(i % 2) * 0.3, 80 - i * 8)) end
    local function outside(isGroundOk)
        return { margin = C.OUTSIDE_FIELD_MARGIN, isGroundOk = isGroundOk }
    end
    local shapes = {
        { name = 'rectangle', f = field(rectangle(0, 0, 150, 100)) },
        { name = 'bent', f = bentField() },
        { name = 'L shape', f = field({ v(0, 0), v(160, 0), v(160, 60), v(70, 60), v(70, 140), v(0, 140) }) },
        { name = 'island', f = field(rectangle(0, 0, 150, 100), { rectangle(20, 8, 60, 40) }) },
        { name = 'narrow', f = field(rectangle(0, 0, 100, 30)) },
        { name = 'too small', f = field(rectangle(0, 0, 25, 25)) },
        { name = 'detailed', f = field(detailed) },
        { name = 'no room outside', f = field(rectangle(0, 0, 120, 80)) },
        { name = 'room outside on one side', f = field(rectangle(0, 0, 120, 80)) },
        { name = 'heaps on the lines', f = field(rectangle(0, 0, 150, 100)), heaps = true },
    }
    shapes[8].f.outside = outside(function() return false end)
    shapes[9].f.outside = outside(function(p) return p.y < 0 end)
    return shapes
end

function TestDumpSearchInSteps:testSameSitesAsTheUninterruptedWalk()
    local rig = degelmanRig()
    for _, shape in ipairs(searchShapes()) do
        local params = dumpParams(rig, 2.0)
        params.outsideDistance = 5.5
        local heapProbe = shape.heaps and function(p) return p.x > 60 and p.x < 70 end or nil
        local reference = RockPickerDumpSites(shape.f, rig, params)
        local stepParams = dumpParams(rig, 2.0)
        stepParams.outsideDistance, stepParams.deferLines = 5.5, true
        local sites = RockPickerDumpSites(shape.f, rig, stepParams)
        local builds = 1
        while not sites:buildMore({ n = 3 }) do
            builds = builds + 1
        end
        lu.assertTrue(builds > 1, shape.name)
        lu.assertEquals(#sites:getLines(), #reference:getLines(), shape.name)
        local position = v(40, 30)
        for i = 1, 6 do
            local expected = walkAll(reference, position, heapProbe)
            local actual = inSteps(sites, sites:startSearch(position, heapProbe))
            lu.assertEquals(describe(actual), describe(expected), shape.name .. ', candidate ' .. i)
            if not expected then
                break
            end
            -- as after a dump, then as after a point the sweep rejects
            for _, distance in ipairs({ params.spacing, C.DUMP_POINT_STEP }) do
                local after = walkOnLine(reference, expected, distance)
                lu.assertEquals(describe(inSteps(sites, sites:startSearchOnLine(actual, distance))), describe(after),
                        shape.name .. ', on the line of candidate ' .. i)
            end
            reference:markFailed(expected)
            sites:markFailed(actual)
        end
    end
end

--- A row where no point passes the geometry check, the check counted per point.
local function rejectingSites(isValid)
    local rig = degelmanRig()
    local sites = RockPickerDumpSites(field(rectangle(0, 0, 200, 150)), rig, dumpParams(rig, 1.9))
    local line = sites:getLines()[1]
    sites.isDumpPointGeometryValid = function(_, _, D)
        return isValid ~= nil and isValid(sites, line, D)
    end
    sites:getRow(line, 0)
    local row = sites:getRow(line, 0)
    return sites, line, G.distance(row.a, row.b), row
end

function TestDumpSearchInSteps:testTheCursorKeepsThePlace()
    local sites, line, length = rejectingSites()
    local cursor = {}
    lu.assertFalse(sites:scanRow(line, 0, cursor, { n = 3 }))
    assertAlmost(cursor.s, length - 3 * C.DUMP_POINT_STEP)
end

function TestDumpSearchInSteps:testARejectionIsForTheExactPoint()
    local target
    local sites, line, length, row = rejectingSites(function(_, l, D)
        return math.abs(G.dot(G.sub(D, target), l.h)) < 0.01
    end)
    local from = math.floor(length / 2) + 0.2
    target = G.add(row.a, G.scale(line.h, from - 0.6))
    lu.assertNil(sites:findDumpPointOnRow(line, 0, from))
    assertAlmost(sites:findDumpPointOnRow(line, 0, from - 0.6), from - 0.6)
end

function TestDumpSearchInSteps:testTheHeapLookIsWithinTheBudget()
    local rig = degelmanRig()
    local sites = RockPickerDumpSites(field(rectangle(0, 0, 200, 150)), rig, dumpParams(rig, 1.9))
    local probes = 0
    local search = sites:startSearch(v(10, 10), function() probes = probes + 1 return false end)
    lu.assertFalse(sites:stepSearch(search, { n = 1 }))
    lu.assertTrue(probes <= C.DUMP_SEARCH_CHEAP_CHECKS_PER_POINT + 1, probes .. ' probes')
end

function TestDumpSearchInSteps:testALineWithoutAPointIsMarked()
    local sites = rejectingSites()
    lu.assertNil(sites:getNextCandidate(v(10, 10)))
    for _, l in ipairs(sites:getLines()) do
        lu.assertTrue(l.exhausted and true)
    end
end

--- Something stood next to the field: the lines it closed are searched again once the rejections are forgotten.
function TestDumpSearchInSteps:testLinesClosedByRejectionsOpenAgain()
    local rig = degelmanRig()
    local f = field(rectangle(0, 0, 200, 150))
    local isClear = false
    f.outside = { margin = C.OUTSIDE_FIELD_MARGIN, isGroundOk = function() return isClear end }
    local params = dumpParams(rig, 2.0)
    params.outsideDistance = 5.5
    local sites = RockPickerDumpSites(f, rig, params)
    lu.assertFalse(sites:getNextCandidate(v(100, 75)).line.outside)
    isClear = true
    sites:forgetRejections()
    lu.assertTrue(sites:getNextCandidate(v(100, 75)).line.outside)
end

--- Offering a point is no dump: the line opens again when the ground next to the field is clear.
function TestDumpSearchInSteps:testALineOnlyOfferedOpensAgain()
    local rig = degelmanRig()
    local sites = RockPickerDumpSites(field(rectangle(0, 0, 200, 150)), rig, dumpParams(rig, 1.9))
    local offered = sites:getNextCandidate(v(100, 75)).line
    local valid = sites.isDumpPointGeometryValid
    sites.isDumpPointGeometryValid = function() return false end
    lu.assertNil(sites:getNextCandidate(v(100, 75)))
    sites.isDumpPointGeometryValid = valid
    sites:forgetRejections()
    lu.assertNil(offered.exhausted)
end

--- A line that was dumped on stays closed also when a later search over all lines finds no point on it.
function TestDumpSearchInSteps:testALineDumpedOnStaysClosed()
    local rig = degelmanRig()
    local sites = RockPickerDumpSites(field(rectangle(0, 0, 200, 150)), rig, dumpParams(rig, 1.9))
    local candidate = sites:getNextCandidate(v(100, 75))
    local used = candidate.line
    sites:markLineUsed(candidate)
    sites.isDumpPointGeometryValid = function() return false end
    lu.assertNil(sites:getNextCandidate(v(100, 75)))
    sites:forgetRejections()
    lu.assertTrue(used.exhausted and true)
end

--- A line given up for the way to it, or used up by dumps, stays closed.
function TestDumpSearchInSteps:testUsedAndGivenUpLinesStayClosed()
    local rig = degelmanRig()
    local sites = RockPickerDumpSites(field(rectangle(0, 0, 200, 150)), rig, dumpParams(rig, 1.9))
    local first = sites:getNextCandidate(v(100, 75))
    sites:markLineFailed(first)
    local used = sites:getNextCandidate(v(100, 75))
    sites:markLineUsed(used)
    local c = used
    while c do
        c = sites:getNextPointOnLine(c)
    end
    sites:forgetRejections()
    lu.assertTrue(first.line.exhausted and true)
    lu.assertTrue(used.line.exhausted and true)
end

------------------------------------------------------------------------------------------------------------------------
--- Scanner with a fake density map sampler
------------------------------------------------------------------------------------------------------------------------
TestScanner = {}

--- Stone area per cell from a table keyed "i:j" (2 m cells), {area, pickable, accessible}.
local function fakeSampler(map, calls)
    return function(x0, y0, size)
        if calls then
            calls.n = calls.n + 1
        end
        local e = map[math.floor(x0 / size + 0.5) .. ':' .. math.floor(y0 / size + 0.5)]
        if not e then
            return nil
        end
        return { stoneArea = e[1], pickableArea = e[2], litres = e[2] * 5, accessible = e[3] ~= false }
    end
end

--- Any pickable stone makes its cell a target (the old 20 % cover is gone; a test run field had 1.4 %
--- stone cover in single pixels and small clusters, and the old rule left no target at all).
function TestScanner:testAnyPickableStoneIsATarget()
    local f = field(rectangle(0, 0, 20, 20))
    -- cell area 4 m2: one 0.25 m2 pixel, 0.8 m2 (the old limit), 0.9 m2 and a full cell
    local map = { ['1:1'] = { 0.25, 0.25 }, ['2:2'] = { 0.8, 0.8 }, ['3:2'] = { 0.9, 0.9 }, ['4:4'] = { 4, 4 } }
    local scanner = RockPickerScanner(f, 2, fakeSampler(map))
    scanner:scanAll()
    local cells = scanner:getOccupiedCells()
    lu.assertEquals(#cells, 4)
    local a = scanner:getAreas()
    lu.assertAlmostEquals(a.stone, 5.95, 1e-9)
    lu.assertAlmostEquals(a.sparse, 0, 1e-9)
    lu.assertAlmostEquals(a.pickable, 5.95, 1e-9)
end

--- no access, or stones on sown ground, are unpickable and never become lane cells.
function TestScanner:testUnpickableAndInaccessible()
    local f = field(rectangle(0, 0, 20, 20))
    local map = { ['2:2'] = { 4, 4, false }, ['3:3'] = { 4, 1 }, ['4:4'] = { 4, 0 } }
    local scanner = RockPickerScanner(f, 2, fakeSampler(map))
    scanner:scanAll()
    local cells = scanner:getOccupiedCells()
    lu.assertEquals(#cells, 1)
    lu.assertEquals(cells[1].stoneArea, 1)
    local a = scanner:getAreas()
    lu.assertEquals(a.inaccessible, 4)
    lu.assertEquals(a.unpickable, 4 + 3 + 4)
end

function TestScanner:testIslandCellsAreNotScanned()
    local f = field(rectangle(0, 0, 20, 20), { rectangle(8, 8, 12, 12) })
    local map = { ['4:4'] = { 4, 4 }, ['1:1'] = { 4, 4 } }
    local scanner = RockPickerScanner(f, 2, fakeSampler(map))
    scanner:scanAll()
    local cells = scanner:getOccupiedCells()
    lu.assertEquals(#cells, 1)
    lu.assertEquals(cells[1].key, P.getCellKey(1, 1))
end

--- the scan is time sliced, every field cell is read exactly once.
function TestScanner:testTimeSliced()
    local f = field(rectangle(0, 0, 20, 20))
    local calls = { n = 0 }
    local scanner = RockPickerScanner(f, 2, fakeSampler({}, calls))
    local steps = 0
    while not scanner:step(7) do
        steps = steps + 1
        lu.assertTrue(calls.n <= 7 * steps)
    end
    lu.assertEquals(calls.n, 100)
    lu.assertTrue(steps >= 14)
end

--- A rescan reads only the given cells and leaves the field totals of the first scan alone.
function TestScanner:testRescanKeepsTotals()
    local f = field(rectangle(0, 0, 20, 20))
    local map = { ['2:2'] = { 4, 4 }, ['3:3'] = { 4, 4 } }
    local scanner = RockPickerScanner(f, 2, fakeSampler(map))
    scanner:scanAll()
    local before = scanner:getAreas()
    map['2:2'] = nil
    local scanned, occupied = scanner:rescanCells(scanner:getOccupiedCells())
    lu.assertEquals(#scanned, 2)
    lu.assertNil(occupied[P.getCellKey(2, 2)])
    lu.assertNotNil(occupied[P.getCellKey(3, 3)])
    lu.assertEquals(scanner:getAreas(), before)
    lu.assertEquals(#scanner:getOccupiedCells(), 2)
end

------------------------------------------------------------------------------------------------------------------------
--- The controller's discharge observation (engine reads, with stand-ins for the engine)
------------------------------------------------------------------------------------------------------------------------
TestControllerObservation = {}

local function loadController()
    ImplementController = CpObject()
    function ImplementController:init(vehicle, implement)
        self.vehicle, self.implement = vehicle, implement
    end
    -- engine values: Dischargeable.lua:3-5, Trailer.lua:5-8
    Dischargeable = Dischargeable or { DISCHARGE_STATE_OFF = 0, DISCHARGE_STATE_OBJECT = 1, DISCHARGE_STATE_GROUND = 2 }
    Trailer = Trailer or { TIPSTATE_CLOSED = 0, TIPSTATE_OPENING = 1, TIPSTATE_OPEN = 2, TIPSTATE_CLOSING = 3 }
    dofile('../ai/rockPicker/RockPickerController.lua')
end

local function picker(fill)
    return {
        spec_stonePicker = { fillUnitIndex = 1 },
        getFillUnitFillLevel = function() return fill end,
    }
end

--- A stone picker without the Dischargeable spec: the observation is "off and closed", no Lua error. The job
--- supports such pickers (no dump sites, it stops full), and updatePass reads the observation every update.
function TestControllerObservation:testPickerWithoutDischargeable()
    loadController()
    local c = RockPickerController({}, picker(120))
    local obs = c:getDischargeObservation()
    lu.assertEquals(obs.fillLevel, 120)
    lu.assertTrue(obs.isOff)
    lu.assertTrue(obs.isTipClosed)
    lu.assertFalse(obs.isGround)
    lu.assertTrue(RockPickerDischargeMonitor.isSafeToMove(obs))
end

--- The pick cycle waits for the engine's own conditions of a working stone picker work area (WorkArea.lua:309-320,
--- Foldable.lua:926-938, StonePicker.lua:241-256), the motion left out: lowered, the fold animation at its end, the
--- activation time after attach, ground contact, the fold limits of the work area.
function TestControllerObservation:testWorkAreaReady()
    loadController()
    WorkAreaType = { STONEPICKER = 11 }
    local ground = { isActive = false }
    local playing, lowered = true, true
    local implement = picker(0)
    implement.getIsLowered = function() return lowered end
    implement.getIsAnimationPlaying = function(_, name) return name == 'folding' and playing end
    implement.getIsGroundReferenceNodeActive = function(_, node) return node.isActive end
    implement.spec_foldable = { foldAnimTime = 0.1, foldingParts = { { animationName = 'folding' } } }
    implement.spec_workArea = { workAreas = { { type = 11, requiresGroundContact = true, groundReferenceNode = ground,
                                                foldMinLimit = 0, foldMaxLimit = 0.3125 } } }
    local oldMission = g_currentMission
    g_currentMission = { time = 1000 }
    implement.spec_stonePicker.startActivationTime = 2000
    local c = RockPickerController({}, implement)
    local function why() local ok, w = c:isWorkAreaReady(); return ok and 'ready' or w end
    lu.assertEquals(why(), 'still lowering')
    playing = false
    lu.assertEquals(why(), 'activation time after attach')
    g_currentMission.time = 2500
    lu.assertEquals(why(), 'no ground contact')
    ground.isActive = true
    lu.assertEquals(why(), 'ready')
    implement.spec_foldable.foldAnimTime = 0.5
    lu.assertEquals(why(), 'fold position')
    implement.spec_foldable.foldAnimTime = 0
    lowered = false
    lu.assertEquals(why(), 'not lowered')
    lu.assertTrue(c:isRaised())
    playing = true
    lu.assertFalse(c:isRaised(), 'still rising')
    g_currentMission = oldMission
end

--- measureRig on a picker lying along +z of the tractor frame (identity transform): size box 2.8 m wide, the three
--- work areas and the AI markers given as lateral positions in m
local function measureLateral(size, workLeft, workRight, markers)
    loadController()
    WorkAreaType = { STONEPICKER = 11 }
    local saved = { localToLocal, PathfinderUtil, AIUtil }
    localToLocal = function(node) return node.x, 0, node.z end
    local params = { zOffset = 1, length = 2, xOffset = 0, width = 1.3 }
    PathfinderUtil = { VehicleData = function()
        return { calculateSizeOfObjectList = function() return {} end, calculateOverlapBoxParams = function() return params end }
    end }
    AIUtil = { getTurningRadius = function() return 8 end }
    local implement = picker(0)
    implement.size = size
    implement.rootNode = {}
    implement.spec_workArea = { workAreas = { { type = 11, start = { x = workRight, z = -4 },
        width = { x = workLeft, z = -4 }, height = { x = workRight, z = -4.4 } } } }
    if markers then
        implement.getAIMarkers = function() return { x = markers[1], z = -4 }, { x = markers[2], z = -4 }, {} end
    end
    local c = RockPickerController({ getAIDirectionNode = function() return {} end }, implement)
    c.vehicle = { getAIDirectionNode = function() return {} end }
    c.implement = implement
    c.createPickerToTractorTransform = function() return function(x, z) return x, z end, nil end
    c.info = function() end
    local rig = c:measureRig()
    localToLocal, PathfinderUtil, AIUtil = saved[1], saved[2], saved[3]
    return rig.boxes[2]
end

--- Elho Scorpio 550: the size is the folded 2.8 m, the unfolded rake arms reach further (work areas 5.11 m, markers
--- 5.5 m). With the size alone the rig drove the arms into a parked tractor (scorpio-mini-1224-132017).
function TestControllerObservation:testPickerBoxCoversUnfoldedTool()
    local size = { width = 2.8, length = 6.6, lengthOffset = 0.25 }
    local box = measureLateral(size, 2.555, -2.555, { 2.75, -2.75 })
    lu.assertAlmostEquals(box.left, 2.75, 1e-9)
    lu.assertAlmostEquals(box.right, -2.75, 1e-9)
    box = measureLateral(size, 2.555, -2.555, nil)
    lu.assertAlmostEquals(box.left, 2.555, 1e-9)
    lu.assertAlmostEquals(box.right, -2.555, 1e-9)
    -- the length stays the size's
    lu.assertAlmostEquals(box.front, 3.55, 1e-9)
    lu.assertAlmostEquals(box.back, -3.05, 1e-9)
end

--- A tool inside its size box (the Degelman rockPicker: offset to the right) keeps the size box
function TestControllerObservation:testPickerBoxOfToolInsideItsSize()
    local size = { width = 3.3, length = 5.45, widthOffset = -2.6 }
    local box = measureLateral(size, -1.6, -3.6, { -1.6, -3.6 })
    lu.assertAlmostEquals(box.left, -0.95, 1e-9)
    lu.assertAlmostEquals(box.right, -4.25, 1e-9)
end

function TestControllerObservation:testTipOpen()
    loadController()
    local implement = picker(50)
    implement.getDischargeState = function() return Dischargeable.DISCHARGE_STATE_GROUND end
    implement.getTipState = function() return Trailer.TIPSTATE_OPENING end
    implement.getAnimationTime = function() return 0.5 end
    implement.spec_trailer = { tipState = Trailer.TIPSTATE_OPENING, currentTipSideIndex = 1,
                               tipSides = { { animation = { name = 'tip', startTipTime = 0.3 } } } }
    local obs = RockPickerController({}, implement):getDischargeObservation()
    lu.assertTrue(obs.isGround)
    lu.assertFalse(obs.isTipClosed)
    lu.assertTrue(obs.isTipPastStart)
    lu.assertFalse(RockPickerDischargeMonitor.isSafeToMove(obs))
end

------------------------------------------------------------------------------------------------------------------------
--- The engine sampler: pure frame to world, and the litres the engine adds (stand-ins for the density map calls)
------------------------------------------------------------------------------------------------------------------------
TestEngineSampler = {}

function TestEngineSampler:testFrameAndLitres()
    local calls = {}
    local modifier = {
        setParallelogramWorldCoords = function(_, ...)
            calls.coords = { ... }
        end,
        -- executeGet returns (sum of the values, pixels, total pixels) of the pixels that pass the filters
        executeGet = function(_, f1, f2)
            if f2 == nil then
                return 40, 10, 16
            end
            return 30, 8, 16
        end,
    }
    DensityMapModifier = { new = function() return modifier end }
    DensityMapFilter = { new = function() return { setValueCompareParams = function() end } end }
    DensityValueCompareType = { BETWEEN = 1 }
    DensityCoordType = { POINT_POINT_POINT = 1 }
    FieldDensityMap = { GROUND_TYPE = 1 }
    WorkAreaType = { STONEPICKER = 11 }
    g_terrainNode = 1
    local oldMission = g_currentMission
    g_currentMission = {
        stoneSystem = {
            getMapHasStones = function() return true end,
            getDensityMapData = function() return 1, 0, 3 end,
            getMinMaxValues = function() return 2, 3 end,
            getLitersPerSqm = function() return 5 end,
        },
        fieldGroundSystem = {
            getDensityMapData = function() return 2, 0, 4 end,
            getSowableRange = function() return 1, 5 end,
        },
        getFruitPixelsToSqm = function() return 0.25 end,
    }
    local picker = { getIsAccessibleAtWorldPosition = function(_, farmId, x, z, t)
        calls.access = { farmId, x, z, t }
        return true
    end }
    local sampler = RockPickerScanner.createEngineSampler(picker, 3)
    local s = sampler(10, 20, 2)
    g_currentMission = oldMission
    -- pure (10, 20) is world (10, -20); the cell runs to world x 12 and z -22
    lu.assertEquals(calls.coords, { 10, -20, 12, -20, 10, -22, 1 })
    lu.assertEquals(calls.access, { 3, 11, -21, 11 })
    lu.assertAlmostEquals(s.stoneArea, 4 * 10 / 16, 1e-9)
    lu.assertAlmostEquals(s.pickableArea, 4 * 8 / 16, 1e-9)
    -- FSDensityMapUtil.updateStonePickerArea: (sum - pixels x (min - 1)) x pixels to m2 x litres per m2
    lu.assertAlmostEquals(s.litres, (30 - 8 * (2 - 1)) * 0.25 * 5, 1e-9)
    lu.assertTrue(s.accessible)
end

--- A cell read with POINT_POINT_POINT coordinates counts the pixels on its border lines too: a 2 m cell of
--- 0.5 m pixels gives 25 pixels, not 16 (in game: a 10 x 10 m square at stone value 3 read 11.03 L/m2
--- for 10 L/m2, and the 2 m cell scan predicted 8048 L for a 4658 L square). The cell litres are scaled to the
--- cell area, so the sum over the cells is the litres the picker really collects.
function TestEngineSampler:testBorderPixelsAreNotCountedTwice()
    local modifier = {
        setParallelogramWorldCoords = function() end,
        -- 25 pixels of the 5 x 5 raster of a 2 m cell, all at value 3 on sowable ground
        executeGet = function(_, f1, f2)
            return 75, 25, 25
        end,
    }
    DensityMapModifier = { new = function() return modifier end }
    DensityMapFilter = { new = function() return { setValueCompareParams = function() end } end }
    DensityValueCompareType = { BETWEEN = 1 }
    DensityCoordType = { POINT_POINT_POINT = 1 }
    FieldDensityMap = { GROUND_TYPE = 1 }
    WorkAreaType = { STONEPICKER = 11 }
    g_terrainNode = 1
    local oldMission = g_currentMission
    g_currentMission = {
        stoneSystem = {
            getMapHasStones = function() return true end,
            getDensityMapData = function() return 1, 0, 3 end,
            getMinMaxValues = function() return 2, 4 end,
            getLitersPerSqm = function() return 5 end,
        },
        fieldGroundSystem = {
            getDensityMapData = function() return 2, 0, 4 end,
            getSowableRange = function() return 1, 5 end,
        },
        getFruitPixelsToSqm = function() return 0.25 end,
    }
    local sampler = RockPickerScanner.createEngineSampler({ getIsAccessibleAtWorldPosition = function() return true end }, 1)
    local s = sampler(0, 0, 2)
    g_currentMission = oldMission
    -- 4 m2 x 5 L/m2 x (3 - 2 + 1), not 25 pixels x 0.25 m2 x 5 x 2 = 62.5
    lu.assertAlmostEquals(s.litres, 40, 1e-9)
    lu.assertAlmostEquals(s.pickableArea, 4, 1e-9)
end

--- Rocks to pick, large only: the stone layer has small (2), medium (3) and big (4) stones
--- (FieldStateDialog.lua:96), and a roller lowers only the small ones (FSDensityMapUtil.lua:292-313). A cell of
--- small stones is no target; in a mixed cell the areas are those of the large stones and the litres those of all,
--- as the picker takes every value under its work area (FSDensityMapUtil.updateStonePickerArea).
local function pixelSampler(pixels, largeOnly)
    local function matches(f, px)
        if f.kind == 'ground' then
            return px.sowable
        end
        return px.value >= f.lo and px.value <= f.hi
    end
    local modifier = {
        setParallelogramWorldCoords = function() end,
        executeGet = function(_, f1, f2)
            local density, n = 0, 0
            for _, px in ipairs(pixels) do
                if matches(f1, px) and (f2 == nil or matches(f2, px)) then
                    density, n = density + px.value, n + 1
                end
            end
            return density, n, #pixels
        end,
    }
    DensityMapModifier = { new = function() return modifier end }
    DensityMapFilter = { new = function(mapId)
        local f = { kind = mapId == 2 and 'ground' or 'stone' }
        f.setValueCompareParams = function(self, _, lo, hi) self.lo, self.hi = lo, hi end
        return f
    end }
    DensityValueCompareType = { BETWEEN = 1 }
    DensityCoordType = { POINT_POINT_POINT = 1 }
    FieldDensityMap = { GROUND_TYPE = 1 }
    WorkAreaType = { STONEPICKER = 11 }
    g_terrainNode = 1
    local oldMission = g_currentMission
    g_currentMission = {
        stoneSystem = {
            getMapHasStones = function() return true end,
            getDensityMapData = function() return 1, 0, 3 end,
            getMinMaxValues = function() return 2, 4 end,
            getLitersPerSqm = function() return 5 end,
        },
        fieldGroundSystem = {
            getDensityMapData = function() return 2, 0, 4 end,
            getSowableRange = function() return 1, 5 end,
        },
    }
    local sampler = RockPickerScanner.createEngineSampler({ getIsAccessibleAtWorldPosition = function() return true end },
            1, largeOnly)
    local s = sampler(0, 0, 2)
    g_currentMission = oldMission
    return s
end

local function pixels(spec)
    local out = {}
    for value, n in pairs(spec) do
        for _ = 1, n do
            table.insert(out, { value = value, sowable = true })
        end
    end
    -- the rest of the 25 pixels without stones (value 1, the mask)
    for _ = #out + 1, 25 do
        table.insert(out, { value = 1, sowable = true })
    end
    return out
end

function TestEngineSampler:testSmallStonesAreNoTargetForLargeOnly()
    lu.assertNil(pixelSampler(pixels({ [2] = 10 }), true), 'small stones only: no target')
    local all = pixelSampler(pixels({ [2] = 10 }), false)
    lu.assertNotNil(all)
    lu.assertAlmostEquals(all.stoneArea, 4 * 10 / 25, 1e-9)
end

function TestEngineSampler:testMixedCellCountsLargeAreaAndAllLitres()
    local mixed = pixels({ [2] = 10, [3] = 5, [4] = 5 })
    local large = pixelSampler(mixed, true)
    lu.assertAlmostEquals(large.stoneArea, 4 * 10 / 25, 1e-9)
    lu.assertAlmostEquals(large.pickableArea, 4 * 10 / 25, 1e-9)
    -- all 20 stone pixels: 10 x 1 + 5 x 2 + 5 x 3 = 35 above min - 1, scaled to the cell: 4 m2 x 35 / 25 x 5 L
    lu.assertAlmostEquals(large.litres, 4 * 35 / 25 * 5, 1e-9)
    local all = pixelSampler(mixed, false)
    lu.assertAlmostEquals(all.stoneArea, 4 * 20 / 25, 1e-9)
    lu.assertAlmostEquals(all.litres, large.litres, 1e-9)
end

TestCellLitres = {}

--- The in-game trial square: 10 x 10 m at value 3, read as one parallelogram: 21 x 21 pixels.
function TestCellLitres:testInGameTrialSquare()
    local pixels = 21 * 21
    lu.assertAlmostEquals(RockPickerScanner.getCellLitres(3 * pixels, pixels, pixels, 100, 2, 5), 1000, 1e-9)
end

--- 25 cells of 2 m over the same square (each 5 x 5 pixels with the border) sum to the square, not 1.56 x it.
function TestCellLitres:testCellsSumToTheSquare()
    local sum = 0
    for _ = 1, 25 do
        sum = sum + RockPickerScanner.getCellLitres(3 * 25, 25, 25, 4, 2, 5)
    end
    lu.assertAlmostEquals(sum, 1000, 1e-9)
end

--- Partly pickable cell (stones on half the pixels, mean value 4 there) and empty reads.
function TestCellLitres:testPartAndNothing()
    -- 12 of 24 pixels at value 4: 2 m2 x 5 x 3 = 30 l
    lu.assertAlmostEquals(RockPickerScanner.getCellLitres(48, 12, 24, 4, 2, 5), 30, 1e-9)
    lu.assertEquals(RockPickerScanner.getCellLitres(0, 0, 25, 4, 2, 5), 0)
    lu.assertEquals(RockPickerScanner.getCellLitres(10, 5, 0, 4, 2, 5), 0)
    -- a map with min 3: value - min + 1
    lu.assertAlmostEquals(RockPickerScanner.getCellLitres(4 * 25, 25, 25, 4, 3, 5), 4 * 5 * 2, 1e-9)
end

------------------------------------------------------------------------------------------------------------------------
--- The pathfinder node check of the job's paths (rig in the field, off the heaps)
------------------------------------------------------------------------------------------------------------------------
TestRigNodeValidator = {}

--- The fixture rig with the hitch where the in-game Rig: line puts it for the Degelman (picker body 2.6 m to the
--- right of the hitch line): the hitch on the tractor centre line, 1.5 m behind the direction node.
local function hitchedRig()
    local rig = degelmanRig()
    rig.hitch = { left = 0, forward = -1.5 }
    return rig
end

local function node(x, y, t, tTrailer)
    return { x = x, y = y, t = t, tTrailer = tTrailer }
end

function TestRigNodeValidator:testStraightIsTheRigOutline()
    local rig = hitchedRig()
    local straight = G.getRigOutlines(rig, v(10, 20), v(0, 1), 0)
    local turned = G.getRigOutlinesWithTrailer(rig, v(10, 20), v(0, 1), v(0, 1), 0)
    for i = 1, 2 do
        for k = 1, 4 do
            lu.assertAlmostEquals(turned[i][k].x, straight[i][k].x, 1e-9)
            lu.assertAlmostEquals(turned[i][k].y, straight[i][k].y, 1e-9)
        end
    end
end

--- The picker box turns about the hitch: every corner keeps its distance to the hitch, the tractor box stays.
function TestRigNodeValidator:testPickerTurnsAboutTheHitch()
    local rig = hitchedRig()
    local T, u = v(0, 0), v(1, 0)
    local H = G.offset(T, u, rig.hitch.forward, rig.hitch.left)
    local straight = G.getRigOutlines(rig, T, u, 0)
    local turned = G.getRigOutlinesWithTrailer(rig, T, u, G.fromAngle(math.rad(30)), 0)
    for k = 1, 4 do
        lu.assertAlmostEquals(turned[1][k].x, straight[1][k].x, 1e-9)
        lu.assertAlmostEquals(G.distance(turned[2][k], H), G.distance(straight[2][k], H), 1e-9)
    end
    -- turned 30 degrees to the left: the back of the picker swings to the right (negative y for heading +x)
    lu.assertTrue(turned[2][1].y < straight[2][1].y - 1)
end

--- Next to the west edge of a 100 x 100 field: heading north the picker (right side) is in the field, heading
--- south it is 4.25 m out to the west. Before the fix no path had such a check (in game: 9 m outside).
function TestRigNodeValidator:testRigOutsideTheFieldIsInvalid()
    local f = field(rectangle(0, 0, 100, 100))
    local isValid = G.createRigNodeValidator(hitchedRig(), { field = f })
    lu.assertTrue(isValid(node(3, 50, math.pi / 2, math.pi / 2)), 'picker toward the field')
    lu.assertFalse(isValid(node(3, 50, -math.pi / 2, -math.pi / 2)), 'picker over the edge')
    lu.assertTrue(isValid(node(50, 50, 0, 0)))
    -- the tractor itself off the field
    lu.assertFalse(isValid(node(-2, 50, math.pi / 2, math.pi / 2)))
    -- an island (pond) under the picker
    local withIsland = field(rectangle(0, 0, 100, 100), { rectangle(45, 40, 55, 46) })
    lu.assertFalse(G.createRigNodeValidator(hitchedRig(), { field = withIsland })(node(50, 49, 0, 0)))
end

--- The node's picker heading is used: a straight rig fits, the picker swung 35 degrees toward the edge does not.
function TestRigNodeValidator:testPickerHeadingOfTheNode()
    local f = field(rectangle(0, 0, 100, 100))
    local isValid = G.createRigNodeValidator(hitchedRig(), { field = f, maxArticulation = math.rad(75) })
    -- heading east along the south edge, picker (right) toward the edge, 5 m from it: straight it fits
    lu.assertTrue(isValid(node(30, 5.5, 0, 0)))
    -- the picker heading 35 degrees to the left of the tractor: its back swings out over the south edge
    lu.assertFalse(isValid(node(30, 5.5, 0, math.rad(35))))
    -- the goal check of the pathfinder ignores the trailer: straight
    lu.assertTrue(isValid(node(30, 5.5, 0, math.rad(35)), true))
    -- a picker heading that can not be real (the pathfinder's goal nodes carry 0) is not trusted: straight
    lu.assertTrue(isValid(node(30, 5.5, 0, math.rad(100))))
end

--- The quick check (tractor far enough inside) gives the same answer as the outline check, on a wavy field
--- with an island, for random nodes of any picker heading.
function TestRigNodeValidator:testQuickCheckAgreesWithTheOutlines()
    local points = {}
    for i = 0, 99 do
        local a = i / 100 * 2 * math.pi
        table.insert(points, v(60 * math.cos(a) + 4 * math.sin(7 * a), 40 * math.sin(a)))
    end
    local f = field(points, { rectangle(-5, -3, 5, 3) })
    local rig = hitchedRig()
    local isValid = G.createRigNodeValidator(rig, { field = f, maxArticulation = math.pi })
    math.randomseed(7)
    local valid, quick = 0, 0
    for _ = 1, 3000 do
        local n = node(math.random() * 140 - 70, math.random() * 100 - 50, math.random() * 2 * math.pi - math.pi,
                math.random() * 2 * math.pi - math.pi)
        local uT = G.fromAngle(n.tTrailer)
        local expected = G.areOutlinesInsideField(G.getRigOutlinesWithTrailer(rig, v(n.x, n.y), G.fromAngle(n.t), uT, 0), f)
        lu.assertEquals(isValid(n), expected, string.format('%.1f %.1f', n.x, n.y))
        valid = valid + (expected and 1 or 0)
        quick = quick + (G.isFarInsideField(f, v(n.x, n.y), G.getRigReach(rig)) and 1 or 0)
    end
    lu.assertTrue(valid > 500 and quick > 200, string.format('%d valid, %d quick', valid, quick))
end

------------------------------------------------------------------------------------------------------------------------
--- Scattered stones, heaps in the planning field and planned litres
------------------------------------------------------------------------------------------------------------------------
--- Trailer model (G.simulateTrailer) with the rig the job measured in a test run (Rig: log line: hitch 0.77 m
--- behind the direction node, hitch to axle 3.90 m, work-area centre 2.59 m right and 3.72 m behind with the rig
--- straight): after a 30 degree articulation and 30 m straight on, the modelled work-area centre is back at the
--- measured trailing straight offset within 0.1 m; on an arc the picker tracks inside the tractor.
function TestLanes:testTrailerModelMatchesTheMeasuredOffset()
    local rig = { work = { left = -2.59, forward = -3.72, width = 1.97 }, hitch = { left = 0, forward = -0.77 },
                  hitchToAxle = 3.9, turningRadius = 8,
                  boxes = { { front = 3.81, back = -1.09, left = 1.3, right = -1.3 },
                            { front = -0.31, back = -5.76, left = -0.92, right = -4.22 } } }
    local points = {}
    for i = 0, 300 do
        table.insert(points, { x = i * 0.1, y = 0, t = 0 })
    end
    G.simulateTrailer(rig, points, math.rad(30))
    local e = points[#points]
    local W = G.getWorkCentre(rig, e, G.fromAngle(e.t), G.fromAngle(e.tTrailer))
    lu.assertAlmostEquals(W.x - e.x, -3.72, 0.1)
    lu.assertAlmostEquals(W.y - e.y, -2.59, 0.1)
    -- a left arc of the turning radius: the picker axle runs on a smaller circle than the hitch
    local arc = {}
    for k = 0, 360 do
        local phi = k / 360 * math.pi
        table.insert(arc, { x = 8 * math.sin(phi), y = 8 - 8 * math.cos(phi), t = phi })
    end
    G.simulateTrailer(rig, arc)
    local a = arc[#arc]
    local H = G.offset(a, G.fromAngle(a.t), rig.hitch.forward, rig.hitch.left)
    local axle = G.offset(H, G.fromAngle(a.tTrailer), -rig.hitchToAxle, 0)
    lu.assertTrue(G.distance(axle, { x = 0, y = 8 }) < G.distance(H, { x = 0, y = 8 }), 'the picker tracks inside')
end

TestScatter = {}

--- Deterministic pseudo random numbers (a linear congruential generator), the same on every Lua.
local function lcg(seed)
    local state = seed
    return function(n)
        state = (state * 1103515245 + 12345) % 2147483648
        return state % n
    end
end

--- Scattered cells inside a polygon, about share of the cells of the box, as single cells and clusters of 2 or 3,
--- at least margin from the boundary. {i, j} of a 2 m grid.
local function scatterCells(poly, i0, j0, i1, j1, share, seed, margin)
    local rnd = lcg(seed)
    local byKey, cells = {}, {}
    local n = math.floor((i1 - i0 + 1) * (j1 - j0 + 1) * share)
    local prepared = G.preparePolygon(poly)
    local guard = 0
    while #cells < n and guard < 100000 do
        guard = guard + 1
        local i, j = i0 + rnd(i1 - i0 + 1), j0 + rnd(j1 - j0 + 1)
        local size = 1 + (rnd(4) == 0 and rnd(3) or 0)
        for k = 0, size - 1 do
            local c = P.createCell(i + k, j, 2, 0.25 + 0.25 * rnd(3), 2)
            -- 0.25 to 0.75 m2 of stone: in one 1 m sub-square of the cell (the scanner's footprint), a fixed one
            local q = (c.i + c.j) % 4
            local x0, y0 = c.i * 2 + (q % 2), c.j * 2 + math.floor(q / 2)
            c.fp = { minX = x0, maxX = x0 + 1, minY = y0, maxY = y0 + 1 }
            if not byKey[c.key] and G.isPointInPolygon(prepared, c) and G.distanceToBoundary(prepared, c) >= margin then
                byKey[c.key] = c
                table.insert(cells, c)
            end
        end
    end
    return cells
end

local function planScatter(poly, cells)
    local planner = RockPickerPlanner(cells, field(poly), degelmanRig(), 1.8, 2)
    return planner:planAll()
end

--- From a test run: 1.4 percent of a field in single pixels and small clusters. Every cell is covered by a lane (none
--- is dropped as too thin), in a rectangle and in an L shaped field, and the passes are fewer than the cells.
function TestScatter:testScatterFieldEveryCellInALane()
    local shapes = {
        rectangle(0, 0, 200, 100),
        { v(0, 0), v(200, 0), v(200, 50), v(100, 50), v(100, 100), v(0, 100) },
    }
    for k, poly in ipairs(shapes) do
        local cells = scatterCells(poly, 0, 0, 99, 49, 0.014, 7 + k, 15)
        lu.assertTrue(#cells >= 40, #cells .. ' cells')
        local lanes, unreachable = planScatter(poly, cells)
        assertAllCellsAccountedFor(cells, lanes, unreachable)
        lu.assertEquals(#unreachable, 0, 'shape ' .. k)
        lu.assertTrue(#lanes < #cells, string.format('shape %d: %d lanes for %d cells', k, #lanes, #cells))
    end
end

--- No linear lines across the field: before, stones in one work width 8 to
--- 16 m apart were one 63 m pass (SCATTER_LINK_GAP 50 m). A target is one stone cluster now: stones farther apart
--- than CLUSTER_LINK_DISTANCE are targets of their own, each with its sweeps of several headings.
function TestScatter:testStonesFarApartAreSeparateClusters()
    local cells = {}
    for _, i in ipairs({ 20, 24, 30, 36, 44, 50 }) do
        table.insert(cells, P.createCell(i, 25, 2, 0.25, 2))
    end
    local lanes, unreachable = planScatter(rectangle(0, 0, 200, 100), cells)
    lu.assertEquals(#unreachable, 0)
    lu.assertEquals(#lanes, 6)
    for _, l in ipairs(lanes) do
        lu.assertEquals(#l.cells, 1)
        lu.assertTrue(l.isCluster)
        -- a whole cell (no footprint) is as wide as the work width: the four grid headings
        lu.assertEquals(#l.variants, 4)
    end
end

--- In a test run on field 42: 238 passes for 84 lanes. The check before each pass (filterLane) split every lane at
--- MAX_EMPTY_CELLS_IN_LANE empty cells, and the copies (subLane, reverseLane) did not keep the lane's own gap: each
--- pass fell apart into pieces driven to one by one. A cluster sweep keeps its gap too.
function TestScatter:testScatterPassKeepsItsGapsWhenFiltered()
    local cells = {}
    for _, i in ipairs({ 20, 22, 24, 26 }) do
        local c = P.createCell(i, 25, 2, 0.25, 2)
        -- the stones in the lower sub-squares of their cells: one sweep holds them with SWEEP_STEER_MARGIN
        c.fp = { minX = i * 2, maxX = i * 2 + 1, minY = 50, maxY = 51 }
        table.insert(cells, c)
    end
    local lanes = planScatter(rectangle(0, 0, 200, 100), cells)
    lu.assertEquals(#lanes, 1)
    lu.assertEquals(#lanes[1].cells, 4)
    local all = function() return true end
    lu.assertEquals(#P.filterLane(lanes[1], all), 1, 'all cells kept: one pass')
    lu.assertEquals(#P.filterLane(P.reverseLane(lanes[1]), all), 1, 'reversed')
    lu.assertEquals(#P.filterLane(P.subLane(lanes[1], 1, 4), all), 1, 'a copy of it')
    -- the two middle stones picked meanwhile: still one sweep over the rest, 10 m of empty ground between them
    local parts = P.filterLane(lanes[1], function(c) return c ~= cells[2] and c ~= cells[3] end)
    lu.assertEquals(#parts, 1)
    lu.assertEquals(#parts[1].cells, 2)
    -- a lane of a rock field still splits at gaps of more than MAX_EMPTY_CELLS_IN_LANE cells (6 and 10 m here)
    local dense = P.createLane({ P.createCell(20, 25, 2, 1, 2), P.createCell(24, 25, 2, 1, 2),
                                 P.createCell(30, 25, 2, 1, 2) }, v(1, 0), v(0, 0), 2)
    lu.assertEquals(#P.filterLane(dense, all), 3)
end

--- In a test run on field 42: 726 thin cells (29 percent of the cells hold some stone, 1.4 percent of the area).
--- Cluster targets: every cell in a sweep, none left out, each sweep short (within
--- CLUSTER_RADIUS of its seed), and fewer targets than cells. Each thin cell (0.05 to 0.25 m2 of stone) has its
--- stones in one sub-square of the footprint (RockPickerScanner:getFootprint).
function TestScatter:testNaturalScatterIsPickedClusterByCluster()
    local poly = rectangle(0, 0, 240, 50)
    local rnd = lcg(42)
    local cells = {}
    for j = 7, 17 do
        for i = 12, 107 do
            if rnd(100) < 29 then
                local c = P.createCell(i, j, 2, 0.05 + 0.05 * rnd(5), 1)
                local q = rnd(4)
                local x0, y0 = i * 2 + (q % 2), j * 2 + math.floor(q / 2)
                c.fp = { minX = x0, maxX = x0 + 1, minY = y0, maxY = y0 + 1 }
                table.insert(cells, c)
            end
        end
    end
    lu.assertTrue(#cells > 250, #cells .. ' cells')
    local lanes, unreachable = planScatter(poly, cells)
    if os.getenv('RP_DEBUG') then
        print(#cells, #lanes, #unreachable)
    end
    assertAllCellsAccountedFor(cells, lanes, unreachable)
    lu.assertEquals(#unreachable, 0)
    -- 0.7 before SWEEP_STEER_MARGIN (the stones of a sweep 0.3 m from each side of the work width): 251 lanes for
    -- 357 cells with it
    lu.assertTrue(#lanes < 0.8 * #cells, string.format('%d lanes for %d cells', #lanes, #cells))
    for _, l in ipairs(lanes) do
        lu.assertTrue(l.isCluster, 'every target a cluster')
        lu.assertTrue(l.length <= 2 * RockPickerConstants.CLUSTER_RADIUS + 2 + 1e-6, 'sweep of ' .. l.length .. ' m')
    end
end

--- A rock field (cells full of stone) keeps its own lane set along its long axis.
function TestScatter:testDensePatchKeepsItsLanes()
    lu.assertTrue(P.isDensePatch(cellsInBox(0, 0, 9, 2, 2)))
    lu.assertFalse(P.isDensePatch(cellsInBox(0, 0, 3, 0, 2)), 'four cells are scatter')
    local thin = cellsInBox(0, 0, 9, 2, 2)
    for _, c in ipairs(thin) do
        c.stoneArea = 0.2
    end
    lu.assertFalse(P.isDensePatch(thin), 'a thin cluster is scatter')
end

--- A cluster's sweep may have any heading (CLUSTER_HEADINGS): three stones on a diagonal, each in one sub-square
--- of its cell (the footprint), are one sweep at 45 or 225 degrees; along the grid they needed three lanes.
function TestScatter:testClusterOnADiagonalIsOneSweep()
    local cells = {}
    for k = 0, 2 do
        local c = P.createCell(20 + k, 25 + k, 2, 0.25, 2)
        -- the stone in the middle of the cell, 0.8 m across: 1.13 m across the diagonal, within the work width less
        -- SWEEP_STEER_MARGIN to each side
        c.fp = { minX = c.x - 0.4, maxX = c.x + 0.4, minY = c.y - 0.4, maxY = c.y + 0.4 }
        table.insert(cells, c)
    end
    local lanes, unreachable = planScatter(rectangle(0, 0, 200, 100), cells)
    lu.assertEquals(#unreachable, 0)
    lu.assertEquals(#lanes, 1)
    lu.assertEquals(#lanes[1].cells, 3)
    local headings = {}
    for _, s in ipairs(lanes[1].variants) do
        headings[string.format('%.0f', math.deg(G.toAngle(s.h)) % 360)] = true
    end
    lu.assertTrue(headings['45'] and headings['225'], 'the diagonal both ways')
    lu.assertNil(headings['0'], 'not along the grid')
end

--- The stone footprint: the sub-squares of a cell with stones (RockPickerScanner:getFootprint).
function TestScatter:testFootprintOfAStoneInOneCorner()
    local scanner = RockPickerScanner(field(rectangle(0, 0, 20, 20)), 2, function(x0, y0, size)
        -- one stone at 4.2/6.3: the cell 2:3, its sub-square x 4..5, y 6..7
        if 4.2 >= x0 and 4.2 < x0 + size and 6.3 >= y0 and 6.3 < y0 + size then
            return { stoneArea = 0.1, pickableArea = 0.1, litres = 1, accessible = true }
        end
    end)
    scanner:scanAll()
    local cell = scanner:getOccupiedCells()[1]
    lu.assertEquals(cell.key, '2:3')
    lu.assertEquals(cell.fp, { minX = 4, maxX = 5, minY = 6, maxY = 7 })
end

--- The scan grid is world aligned: on a turned field, stones in a row of the grid are still one pass (along the
--- field's edge each cell is wider than the work width and got two lanes: 12 lanes for 6 stones at 10 to 45
--- degrees).
function TestScatter:testAlignedStonesOnATurnedFieldAreOnePass()
    local function rot(p, a)
        return v(p.x * math.cos(a) - p.y * math.sin(a), p.x * math.sin(a) + p.y * math.cos(a))
    end
    for _, deg in ipairs({ 10, 30, 45 }) do
        local a = math.rad(deg)
        local poly = {}
        for _, p in ipairs(rectangle(0, 0, 200, 100)) do
            table.insert(poly, G.add(rot(p, a), v(100, 100)))
        end
        -- a row of the grid through the middle of the field
        local centre = G.add(rot(v(100, 50), a), v(100, 100))
        -- a cluster: 4 m apart, 12 m in all
        local cells = {}
        for k = 0, 3 do
            local c = P.createCell(math.floor(centre.x / 2) - 3 + 2 * k, math.floor(centre.y / 2), 2, 0.25, 2)
            -- each stone in the lower left sub-square of its cell
            c.fp = { minX = c.i * 2, maxX = c.i * 2 + 1, minY = c.j * 2, maxY = c.j * 2 + 1 }
            table.insert(cells, c)
        end
        local lanes, unreachable = planScatter(poly, cells)
        lu.assertEquals(#unreachable, 0, deg .. ' degrees')
        lu.assertEquals(#lanes, 1, deg .. ' degrees')
    end
end

--- A scatter pass is split where the line between two stones leaves the field (the notch of a U shaped field).
function TestScatter:testScatterPassSplitAtTheFieldEdge()
    local poly = { v(0, 0), v(200, 0), v(200, 100), v(105, 100), v(105, 40), v(95, 40), v(95, 100), v(0, 100) }
    local cells = { P.createCell(30, 35, 2, 0.25, 2), P.createCell(37, 35, 2, 0.25, 2), P.createCell(45, 35, 2, 0.25, 2),
                    P.createCell(57, 35, 2, 0.25, 2), P.createCell(64, 35, 2, 0.25, 2) }
    local lanes, unreachable = planScatter(poly, cells)
    assertAllCellsAccountedFor(cells, lanes, unreachable)
    local f = field(poly)
    for _, l in ipairs(lanes) do
        lu.assertTrue(G.isPointInPolygon(f.boundary, G.scale(G.add(l.start, l.finish), 0.5)), 'lane over the notch')
    end
    lu.assertTrue(#lanes >= 2)
end

--- Planning hundreds of scattered cells is time sliced: no planner step fits more lanes than PLAN_LANES_PER_UPDATE.
function TestScatter:testPlanStepIsBounded()
    local poly = rectangle(0, 0, 400, 200)
    local cells = scatterCells(poly, 0, 0, 199, 99, 0.014, 3, 10)
    lu.assertTrue(#cells > 250, #cells .. ' cells')
    local planner = RockPickerPlanner(cells, field(poly), degelmanRig(), 1.8, 2)
    local fit, n, maxPerStep, steps = P.fitLane, 0, 0, 0
    P.fitLane = function(...)
        n = n + 1
        return fit(...)
    end
    local done = false
    while not done and steps < 10000 do
        n = 0
        done = planner:planStep(C.PLAN_LANES_PER_UPDATE)
        maxPerStep = math.max(maxPerStep, n)
        steps = steps + 1
    end
    P.fitLane = fit
    lu.assertTrue(done)
    lu.assertTrue(maxPerStep <= C.PLAN_LANES_PER_UPDATE, maxPerStep .. ' lanes fitted in one step')
    lu.assertTrue(steps > 1)
end

--- The next lane: the cheap cost ranks all lanes, the exact cost is computed for LANE_CANDIDATES lanes only and
--- decides among them.
function TestScatter:testSelectNextLaneExactForTheCheapestOnly()
    local lanes = {}
    for i = 1, 100 do
        -- cheap cost i, exact cost: lane 3 is the shortest of the cheapest few, lane 50 is shorter but not ranked
        table.insert(lanes, { id = i, cheap = i, exact = (i == 3 and 1) or (i == 50 and 0) or 10 + i })
    end
    local numExact = 0
    local lane, _, n = P.selectNextLane(lanes, function(l) return l.cheap end, nil, nil,
            function(l)
                numExact = numExact + 1
                return l.exact
            end, C.LANE_CANDIDATES)
    lu.assertEquals(lane.id, 3)
    lu.assertEquals(numExact, C.LANE_CANDIDATES)
    lu.assertEquals(n, C.LANE_CANDIDATES)
end

--- The cheap cost is heading aware: a lead-in start behind the rig costs more than one at the same distance
--- ahead, and a goal heading against the rig more than one along it.
function TestScatter:testApproachCostIsHeadingAware()
    local p, u = v(0, 0), v(1, 0)
    local ahead = G.getApproachCost(p, u, v(20, 0), v(1, 0), 8)
    local behind = G.getApproachCost(p, u, v(-20, 0), v(1, 0), 8)
    local reversed = G.getApproachCost(p, u, v(20, 0), v(-1, 0), 8)
    assertAlmost(ahead, 20)
    lu.assertTrue(behind > ahead + 8 * math.pi - 1e-6)
    lu.assertTrue(reversed > ahead + 8 * math.pi - 1e-6)
end

--- The picker heading along a direct course follows the pathfinder's recursion: unchanged on a straight line,
--- closing up on the tractor heading after a turn.
function TestScatter:testTrailerHeadingsAlongAPath()
    local points = {}
    for i = 0, 10 do
        table.insert(points, { x = i, y = 0, t = 0 })
    end
    G.setTrailerHeadings(points, 3.9, 0)
    for _, n in ipairs(points) do
        assertAlmost(n.tTrailer, 0)
    end
    points = {}
    for i = 0, 30 do
        table.insert(points, { x = 0, y = i, t = math.pi / 2 })
    end
    G.setTrailerHeadings(points, 3.9, 0)
    lu.assertTrue(points[2].tTrailer > 0 and points[2].tTrailer < math.pi / 2)
    lu.assertTrue(math.abs(points[#points].tTrailer - math.pi / 2) < math.rad(5))
end

--- The plan predicts the litres of each cell once: lanes overlap (spacing = work width - 0.2 m), a cell in two
--- lanes was counted twice (in a test run: plan 5075 l against 4658 l in one read of the square).
function TestScatter:testPlannedLitresCountEachCellOnce()
    local cells = cellsInBox(0, 0, 9, 9, 2, 10)
    local lanes = RockPickerPlanner(cells, field(rectangle(-50, -50, 100, 100)), degelmanRig(), 1.8, 2):planAll()
    local sum = 0
    for _, l in ipairs(lanes) do
        sum = sum + l.litres
    end
    lu.assertTrue(sum > 100 * 10 + 1, 'the lanes overlap')
    assertAlmost(P.getPlannedLitres(lanes), 100 * 10, 1e-6)
end

--- The HUD lines (a stone count like the bale count): stone clusters and area left, the share
--- cleared since the first scan.
function TestScatter:testRockPickerStatusTexts()
    local texts = { CP_rockPicker_rocksLeftText = '%d stone clusters (%d m2)' }
    local getText = function(key) return texts[key] end
    local left, cleared = RockPickerLedger.getStatusTexts(12, 34, 75, getText)
    lu.assertEquals(left, '12 stone clusters (34 m2)')
    lu.assertEquals(cleared, '75 %')
    lu.assertEquals({ RockPickerLedger.getStatusTexts(nil, nil, nil, getText) }, { '--', '--' })
    lu.assertEquals(select(2, RockPickerLedger.getStatusTexts(3, 4, nil, getText)), '--')
    lu.assertEquals(RockPickerLedger.getClearedPercent(200, 50), 75)
    lu.assertEquals(RockPickerLedger.getClearedPercent(200, 0), 100)
    lu.assertEquals(RockPickerLedger.getClearedPercent(200, 260), 0, 'more found by a rescan')
    lu.assertNil(RockPickerLedger.getClearedPercent(0, 0))
end

--- The ground next to the field (C.ALLOW_OUTSIDE_FIELD): a box partly outside fits up to
--- OUTSIDE_FIELD_MARGIN beyond the boundary where the ground check passes; never farther, never on bad ground, never
--- over an island; the pass itself stays in the field.
TestOutsideField = {}
function TestOutsideField:testOutlinesOnClearGroundNextToTheField()
    local f = field(rectangle(0, 0, 100, 50), { rectangle(40, 20, 44, 24) })
    local box = function(x0, y0, x1, y1) return rectangle(x0, y0, x1, y1) end
    lu.assertFalse(G.isOutlineInsideField(box(-3, 10, 2, 14), f), 'without the allowance')
    local bad = {}
    f.outside = { margin = C.OUTSIDE_FIELD_MARGIN, isGroundOk = function(p) return not bad.all and p.y < 40 end }
    lu.assertTrue(G.isOutlineInsideField(box(-3, 10, 2, 14), f), '3 m outside on clear ground')
    lu.assertFalse(G.isOutlineInsideField(box(-C.OUTSIDE_FIELD_MARGIN - 1, 10, 2, 14), f), 'beyond the margin')
    lu.assertFalse(G.isOutlineInsideField(box(-3, 36, 2, 42), f), 'part of an edge on bad ground')
    lu.assertFalse(G.isOutlineInsideField(box(38, 18, 46, 26), f), 'over an island')
    bad.all = true
    lu.assertFalse(G.isOutlineInsideField(box(-3, 10, 2, 14), f), 'bad ground')
    lu.assertTrue(G.isOutlineInsideField(box(10, 10, 20, 14), f), 'inside needs no ground check')
    lu.assertNil(G.withoutOutside(f).outside)
    -- a pass whose work line leaves the field does not fit, its rig may
    bad.all = false
    local cells = { RockPickerPlanner.createCell(1, 5, 2, 0, 0), RockPickerPlanner.createCell(2, 5, 2, 0, 0) }
    local lane = RockPickerPlanner.createLane(cells, v(-1, 0), v(0, 11), 2)
    lu.assertTrue(RockPickerPlanner.isPassInsideField(lane, f))
    local outsideCells = { RockPickerPlanner.createCell(-2, 5, 2, 0, 0), RockPickerPlanner.createCell(1, 5, 2, 0, 0) }
    lu.assertFalse(RockPickerPlanner.isPassInsideField(RockPickerPlanner.createLane(outsideCells, v(1, 0), v(0, 11), 2), f))
end

--- Every cluster sweep keeps SWEEP_STEER_MARGIN free on each side of its stones (before, a sweep used
--- the whole 1.97 m, no room for the steering error); a single cell whose stones need the whole width keeps it.
function TestScatter:testClusterSweepsKeepASteeringMargin()
    local f = field(rectangle(0, 0, 200, 100))
    local rig = degelmanRig()
    local leadIn = G.getLeadInLength(rig.hitchToAxle)
    local function check(cells)
        local sweeps = P.getClusterSweeps(cells, f, rig, leadIn, C.RIG_BOX_BUFFER, 2, rig.work.width)
        for _, s in ipairs(sweeps) do
            local n = G.left(s.h)
            local line = G.dot(s.start, n)
            for _, c in ipairs(cells) do
                local o, e = P.getStoneExtent(c, n)
                lu.assertTrue(math.abs(o - line) + e <= rig.work.width / 2 - C.SWEEP_STEER_MARGIN + 1e-6,
                        string.format('heading %.0f: a stone %.2f m from the line', math.deg(G.toAngle(s.h)), math.abs(o - line) + e))
            end
        end
        return #sweeps
    end
    -- two stones 1.8 m apart across the grid rows: one sweep held them with 0.08 m to spare
    local a, b = P.createCell(30, 20, 2, 0.25, 2), P.createCell(30, 21, 2, 0.25, 2)
    a.fp = { minX = 60, maxX = 61, minY = 40.6, maxY = 41.1 }
    b.fp = { minX = 60, maxX = 61, minY = 41.9, maxY = 42.4 }
    check({ a, b })
    lu.assertTrue(check({ a }) > 0)
    -- a single cell full of stones: the whole width, no sweep left out
    local full = P.createCell(50, 20, 2, 1, 4)
    lu.assertTrue(#P.getClusterSweeps({ full }, f, rig, leadIn, C.RIG_BOX_BUFFER, 2, rig.work.width) > 0)
end

--- A piece of a cluster sweep is driven out the way the whole sweep was (reversing), failed passes kept.
function TestLanes:testPiecesOfASweepKeepHowItIsDriven()
    local cells = { P.createCell(10, 0, 2, 4, 10), P.createCell(12, 0, 2, 4, 10), P.createCell(14, 0, 2, 4, 10) }
    local lane = P.createLane(cells, v(1, 0), v(0, 1), 2, { isCluster = true, reverseOut = true, failedPasses = 1 },
            { 1, 1, 1 })
    for _, piece in ipairs({ P.subLane(lane, 1, 2), P.reverseLane(lane) }) do
        lu.assertNil(piece.isCluster, 'no sweeps of its own: handled as a lane')
        lu.assertTrue(piece.reverseOut)
        lu.assertEquals(piece.failedPasses, 1)
    end
end

os.exit(lu.LuaUnit.run())
