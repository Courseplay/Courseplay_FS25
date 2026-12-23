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

--- Automatic swath-scanning course generator and post-pass rescan coordinator for Courseplay.
--- Uses CpSwathScanner and CpSwathSequencer and converts ordered swaths into standard
--- Courseplay Course objects with native AITurn / pathfinder transitions.

---@class CpSwathCourseGenerator
CpSwathCourseGenerator = {}

CpSwathCourseGenerator.DEFAULT_WORK_WIDTH = 3.0
CpSwathCourseGenerator.DEFAULT_TURNING_RADIUS = 7.0
CpSwathCourseGenerator.MIN_WORK_WIDTH = 0.5
CpSwathCourseGenerator.POINT_SPACING = 2.0

CpSwathCourseGenerator.MENU_SCAN_BUDGET = 800
CpSwathCourseGenerator.RESCAN_SCAN_BUDGET = 400
CpSwathCourseGenerator.MENU_MAX_SWATHS = 150
CpSwathCourseGenerator.RESCAN_MAX_SWATHS = 80
CpSwathCourseGenerator.MAX_SCAN_CYCLES = 20
CpSwathCourseGenerator.OVERLAP_DISTANCE = 3.0
CpSwathCourseGenerator.OVERLAP_FRACTION = 0.8
CpSwathCourseGenerator.OVERLAP_SAMPLE_SPACING = 2.0
CpSwathCourseGenerator.OVERLAP_SAMPLE_CAP = 400
CpSwathCourseGenerator.NO_REMOVAL_CYCLES = 2
CpSwathCourseGenerator.MIN_WAYPOINT_DISTANCE = 0.25
CpSwathCourseGenerator.MIN_CONNECTING_GAP = 2.0
CpSwathCourseGenerator.MAX_NATIVE_TURN_GAP = 35.0

CpSwathCourseGenerator.activeJobs = {}

function CpSwathCourseGenerator.getWorkAreaOfType(object, typeName)
    local workAreaSpec = object and object.spec_workArea
    if workAreaSpec == nil or workAreaSpec.workAreas == nil or g_workAreaTypeManager == nil then
        return nil
    end
    for _, area in ipairs(workAreaSpec.workAreas) do
        local desc = g_workAreaTypeManager.workAreaTypes[area.type]
        if desc ~= nil and desc.name == typeName then
            return area
        end
    end
    return nil
end

function CpSwathCourseGenerator.getHasOwnGroundQuery(object)
    if object.getAIFruitRequirements ~= nil and #object:getAIFruitRequirements() > 0 then
        return true
    end
    if object.getAITerrainDetailRequiredRange ~= nil and #object:getAITerrainDetailRequiredRange() > 0 then
        return true
    end
    return false
end

--- Returns true when an implement is a windrow/swath pickup header (grain or forage),
--- excluding standard standing-crop cutters.
---@param object table
---@return boolean
function CpSwathCourseGenerator.isSwathPickupCutter(object)
    local cutterSpec = object and object.spec_cutter
    if cutterSpec == nil then
        return false
    end
    local workAreaSpec = object.spec_workArea
    if workAreaSpec == nil or workAreaSpec.workAreas == nil or #workAreaSpec.workAreas == 0 then
        return false
    end
    if cutterSpec.useWindrow == true or object.spec_pickup ~= nil or cutterSpec.fillTypeConverter ~= nil then
        return true
    end
    for _, area in ipairs(workAreaSpec.workAreas) do
        if area.functionName == "processPickupCutterArea"
            or (object.processPickupCutterArea ~= nil
                and (area.functionPointer == object.processPickupCutterArea or area.func == object.processPickupCutterArea)) then
            return true
        end
    end
    return false
end

--- Returns all attached balers, forage wagons, or windrow pickup headers that pick up swaths from the ground.
--- Excludes combines without pickup headers, standard standing-crop cutters, cotton harvesters,
--- stationary wrappers, and any non-pickup implement with its own standing-crop fruit or terrain query.
---@param vehicle table
---@return table[]
function CpSwathCourseGenerator.getSupportedImplements(vehicle)
    local result = {}
    if vehicle == nil then
        return result
    end
    local children = vehicle.getChildVehicles ~= nil and vehicle:getChildVehicles() or { vehicle }
    for _, object in ipairs(children) do
        if object ~= nil then
            if CpSwathCourseGenerator.isSwathPickupCutter(object) then
                local area = CpSwathCourseGenerator.getWorkAreaOfType(object, "CUTTER") or object.spec_workArea.workAreas[1]
                table.insert(result, {
                    kind = "pickup_header",
                    object = object,
                    spec = object.spec_cutter,
                    area = area,
                })
            elseif object.spec_combine == nil and object.spec_cutter == nil
                and not CpSwathCourseGenerator.getHasOwnGroundQuery(object) then
                local balerSpec = object.spec_baler
                local forageSpec = object.spec_forageWagon
                if balerSpec ~= nil and balerSpec.fillUnitIndex ~= nil then
                    local area = CpSwathCourseGenerator.getWorkAreaOfType(object, "BALER")
                    if area ~= nil then
                        table.insert(result, {
                            kind = "towed_pickup",
                            object = object,
                            spec = balerSpec,
                            area = area,
                            fillUnitIndex = balerSpec.fillUnitIndex,
                        })
                    end
                elseif forageSpec ~= nil and forageSpec.fillUnitIndex ~= nil then
                    local area = CpSwathCourseGenerator.getWorkAreaOfType(object, "FORAGEWAGON")
                    if area ~= nil then
                        table.insert(result, {
                            kind = "towed_pickup",
                            object = object,
                            spec = forageSpec,
                            area = area,
                            fillUnitIndex = forageSpec.fillUnitIndex,
                        })
                    end
                end
            end
        end
    end
    return result
end

---@param vehicle table
---@return boolean
function CpSwathCourseGenerator.isSupportedVehicle(vehicle)
    return #CpSwathCourseGenerator.getSupportedImplements(vehicle) > 0
end

local STANDARD_SWATH_FILL_TYPES = {
    "STRAW",
    "GRASS_WINDROW",
    "DRYGRASS_WINDROW",
    "WHEAT_WINDROW",
    "BARLEY_WINDROW",
    "OAT_WINDROW",
    "CANOLA_WINDROW",
}

local function hasDensityHeightType(fillTypeIndex)
    if fillTypeIndex == nil or fillTypeIndex == FillType.UNKNOWN then
        return false
    end
    if g_densityMapHeightManager == nil or g_densityMapHeightManager.getDensityMapHeightTypeByFillTypeIndex == nil then
        return true
    end
    return g_densityMapHeightManager:getDensityMapHeightTypeByFillTypeIndex(fillTypeIndex) ~= nil
end

---@param implements table[]
---@return number[]
function CpSwathCourseGenerator.getFillTypes(implements)
    local seen = {}
    local fillTypes = {}
    local function addFillType(fillTypeIndex)
        if fillTypeIndex ~= nil and fillTypeIndex ~= FillType.UNKNOWN and not seen[fillTypeIndex] then
            seen[fillTypeIndex] = true
            table.insert(fillTypes, fillTypeIndex)
        end
    end

    for _, entry in ipairs(implements) do
        local object = entry.object
        if entry.kind == "pickup_header" then
            local headerCountBefore = #fillTypes
            if object.getAIDensityHeightTypeRequirements ~= nil then
                for _, req in pairs(object:getAIDensityHeightTypeRequirements() or {}) do
                    addFillType(req.fillType)
                end
            end
            local converter = entry.spec and entry.spec.fillTypeConverter
            if type(converter) == "string" and g_fillTypeManager ~= nil and g_fillTypeManager.getConverterDataByName ~= nil then
                converter = g_fillTypeManager:getConverterDataByName(converter)
            end
            if type(converter) == "table" then
                for inputFillTypeIndex, _ in pairs(converter) do
                    if type(inputFillTypeIndex) == "number" and hasDensityHeightType(inputFillTypeIndex) then
                        addFillType(inputFillTypeIndex)
                    end
                end
            end
            local cutterFruitTypes = entry.spec and entry.spec.fruitTypes
            if type(cutterFruitTypes) == "table" and g_fruitTypeManager ~= nil then
                for k, v in pairs(cutterFruitTypes) do
                    local ftIdx
                    if v == true and type(k) == "number" then
                        ftIdx = k
                    elseif type(v) == "number" then
                        ftIdx = v
                    end
                    if ftIdx ~= nil then
                        if g_fruitTypeManager.getWindrowFillTypeIndexByFruitTypeIndex ~= nil then
                            local windrowFt = g_fruitTypeManager:getWindrowFillTypeIndexByFruitTypeIndex(ftIdx)
                            if hasDensityHeightType(windrowFt) then
                                addFillType(windrowFt)
                            end
                        end
                        if g_densityMapHeightManager ~= nil and g_fruitTypeManager.getFillTypeIndexByFruitTypeIndex ~= nil then
                            local fruitFt = g_fruitTypeManager:getFillTypeIndexByFruitTypeIndex(ftIdx)
                            if hasDensityHeightType(fruitFt) then
                                addFillType(fruitFt)
                            end
                        end
                    end
                end
            end
            if #fillTypes == headerCountBefore and FillType ~= nil then
                for _, name in ipairs(STANDARD_SWATH_FILL_TYPES) do
                    local ftIdx = FillType[name]
                    if ftIdx ~= nil and hasDensityHeightType(ftIdx) then
                        addFillType(ftIdx)
                    end
                end
            end
        elseif object.getFillUnitSupportedFillTypes ~= nil then
            local supported = object:getFillUnitSupportedFillTypes(entry.fillUnitIndex)
            if supported ~= nil then
                for fillTypeIndex, enabled in pairs(supported) do
                    if enabled then
                        addFillType(fillTypeIndex)
                    end
                end
            end
        end
    end
    table.sort(fillTypes)
    return fillTypes
end

---@param vehicle table
---@param settings table|nil
---@return number
function CpSwathCourseGenerator.getWorkingWidth(vehicle, settings)
    if settings ~= nil and settings.workWidth ~= nil then
        local w = settings.workWidth:getValue()
        if type(w) == "number" and w >= CpSwathCourseGenerator.MIN_WORK_WIDTH then
            return w
        end
    end
    if WorkWidthUtil ~= nil and WorkWidthUtil.getAutomaticWorkWidthAndOffset ~= nil then
        local autoWidth = WorkWidthUtil.getAutomaticWorkWidthAndOffset(vehicle)
        if type(autoWidth) == "number" and autoWidth >= CpSwathCourseGenerator.MIN_WORK_WIDTH then
            return autoWidth
        end
    end
    return CpSwathCourseGenerator.DEFAULT_WORK_WIDTH
end

---@param fieldPolygon table|nil [{x, y, z}, ...]
---@return number[]|nil flat {x1, z1, x2, z2, ...}
function CpSwathCourseGenerator.toFlatPolygon(fieldPolygon)
    if fieldPolygon == nil or #fieldPolygon < 3 then
        return nil
    end
    local count = #fieldPolygon
    local first, last = fieldPolygon[1], fieldPolygon[count]
    if count >= 4 and math.abs(first.x - last.x) < 1e-3 and math.abs(first.z - last.z) < 1e-3 then
        count = count - 1
    end
    if count < 3 then
        return nil
    end
    local flat = {}
    for i = 1, count do
        flat[#flat + 1] = fieldPolygon[i].x
        flat[#flat + 1] = fieldPolygon[i].z
    end
    return flat
end

local function distanceSq(ax, az, bx, bz)
    local dx, dz = bx - ax, bz - az
    return dx * dx + dz * dz
end

local function projectOnSegment(ax, az, bx, bz, x, z)
    local dx, dz = bx - ax, bz - az
    local lenSq = dx * dx + dz * dz
    if lenSq <= 1e-12 then
        return 0, math.sqrt(distanceSq(ax, az, x, z))
    end
    local t = math.max(0, math.min(1, ((x - ax) * dx + (z - az) * dz) / lenSq))
    local px, pz = ax + dx * t, az + dz * t
    return t, math.sqrt(distanceSq(px, pz, x, z))
end

function CpSwathCourseGenerator.fenceSwaths(swaths, flatVertices)
    if flatVertices == nil or #flatVertices < 6 then
        return swaths, 0
    end
    local kept, dropped = {}, 0
    for _, swath in ipairs(swaths or {}) do
        local points = swath ~= nil and swath.points or nil
        local inside = points ~= nil and #points >= 2
        if inside then
            for i = 1, #points - 1, 2 do
                if not CpSwathScanner.isInsidePolygon(flatVertices, points[i], points[i + 1]) then
                    inside = false
                    break
                end
            end
        end
        if inside then
            kept[#kept + 1] = swath
        else
            dropped = dropped + 1
        end
    end
    return kept, dropped
end

function CpSwathCourseGenerator.keepSwathLines(swaths)
    local lines = {}
    for _, swath in ipairs(swaths or {}) do
        local points = swath ~= nil and swath.points or nil
        if points ~= nil and #points >= 4 then
            local minX, minZ = points[1], points[2]
            local maxX, maxZ = minX, minZ
            for i = 3, #points - 1, 2 do
                minX, maxX = math.min(minX, points[i]), math.max(maxX, points[i])
                minZ, maxZ = math.min(minZ, points[i + 1]), math.max(maxZ, points[i + 1])
            end
            lines[#lines + 1] = {
                points = points,
                minX = minX,
                minZ = minZ,
                maxX = maxX,
                maxZ = maxZ,
            }
        end
    end
    return lines
end

local function isNearSwathLines(lines, x, z, radius)
    for _, line in ipairs(lines) do
        if x >= line.minX - radius and x <= line.maxX + radius
            and z >= line.minZ - radius and z <= line.maxZ + radius then
            local points = line.points
            for i = 1, #points - 3, 2 do
                local _, away = projectOnSegment(points[i], points[i + 1], points[i + 2], points[i + 3], x, z)
                if away <= radius then
                    return true
                end
            end
        end
    end
    return false
end

function CpSwathCourseGenerator.computeOverlapFraction(swaths, prevLines)
    if prevLines == nil or #prevLines == 0 then
        return nil
    end
    local total = 0
    local lengths = {}
    for idx, swath in ipairs(swaths or {}) do
        local points = swath ~= nil and swath.points or nil
        local len = 0
        local cum = { 0 }
        if points ~= nil and #points >= 4 then
            for i = 3, #points - 1, 2 do
                len = len + math.sqrt(distanceSq(points[i - 2], points[i - 1], points[i], points[i + 1]))
                cum[#cum + 1] = len
            end
        end
        lengths[idx] = { length = len, cum = cum, points = points }
        total = total + len
    end
    if total <= 1e-6 then
        return nil
    end
    local spacing = math.max(CpSwathCourseGenerator.OVERLAP_SAMPLE_SPACING, total / CpSwathCourseGenerator.OVERLAP_SAMPLE_CAP)
    local covered = 0
    for _, item in ipairs(lengths) do
        if item.length > 1e-6 then
            local steps = math.max(1, math.ceil(item.length / spacing))
            local step = item.length / steps
            local points, cum = item.points, item.cum
            local ptCount = #cum
            local hint = 1
            for s = 1, steps do
                local target = (s - 0.5) * step
                while hint < ptCount - 1 and cum[hint + 1] < target do
                    hint = hint + 1
                end
                local segLen = cum[hint + 1] - cum[hint]
                local t = segLen > 1e-6 and (target - cum[hint]) / segLen or 0
                local ax, az = points[2 * hint - 1], points[2 * hint]
                local bx, bz = points[2 * hint + 1], points[2 * hint + 2]
                local x, z = ax + (bx - ax) * t, az + (bz - az) * t
                if isNearSwathLines(prevLines, x, z, CpSwathCourseGenerator.OVERLAP_DISTANCE) then
                    covered = covered + step
                end
            end
        end
    end
    return covered / total
end

function CpSwathCourseGenerator.capSwathsNearestFirst(swaths, x, z, maxSwaths)
    if #swaths <= maxSwaths then
        return swaths
    end
    local ordered = {}
    for i, swath in ipairs(swaths) do
        local best = math.huge
        local points = swath and swath.points
        if points ~= nil then
            for j = 1, #points - 1, 2 do
                local dSq = distanceSq(points[j], points[j + 1], x, z)
                if dSq < best then
                    best = dSq
                end
            end
        end
        ordered[i] = { swath = swath, distance = best }
    end
    table.sort(ordered, function(a, b) return a.distance < b.distance end)
    local kept = {}
    for i = 1, maxSwaths do
        kept[i] = ordered[i].swath
    end
    return kept
end

local function appendDeduplicatedPoints(dest, flatPoints, minGap)
    local minGapSq = minGap * minGap
    for i = 1, #flatPoints - 1, 2 do
        local x, z = flatPoints[i], flatPoints[i + 1]
        if #dest == 0 or distanceSq(dest[#dest].x, dest[#dest].z, x, z) >= minGapSq then
            dest[#dest + 1] = { x = x, z = z }
        end
    end
end

local function extractLegPoints(leg, minGap)
    local pts = {}
    if leg ~= nil and leg.points ~= nil then
        appendDeduplicatedPoints(pts, leg.points, minGap)
    end
    return pts
end

local function unitDir(ax, az, bx, bz)
    local dx, dz = bx - ax, bz - az
    local len = math.sqrt(dx * dx + dz * dz)
    if len < 1e-4 then
        return nil, nil
    end
    return dx / len, dz / len
end

--- Converts a CpSwathSequencer route into a Courseplay Course using native Courseplay
--- turn triggers (rowEnd -> rowStart) for adjacent row reversals and native pathfinder
--- transitions (usePathfinderToNextWaypoint / usePathfinderToThisWaypoint) for longer or
--- non-reversal transfers.
---@param vehicle table
---@param route table[]
---@param workingWidth number
---@return Course|nil, Course|nil
function CpSwathCourseGenerator.routeToCourse(vehicle, route, workingWidth)
    if route == nil or #route == 0 then
        return nil, nil
    end
    local minGap = CpSwathCourseGenerator.MIN_WAYPOINT_DISTANCE
    local minGapSq = minGap * minGap

    local firstWorkIdx, lastWorkIdx
    for i, leg in ipairs(route) do
        if leg.kind == "work" and leg.points ~= nil and #leg.points >= 4 then
            firstWorkIdx = firstWorkIdx or i
            lastWorkIdx = i
        end
    end
    if firstWorkIdx == nil then
        return nil, nil
    end

    local mainWaypoints = {}
    local workLegNumber = 0

    local function createWp(x, z, rowNumber, rowStart, rowEnd)
        local wp = Waypoint({ x = x, z = z })
        wp.attributes.rowNumber = rowNumber
        wp.attributes.rowStart = rowStart or nil
        wp.attributes.rowEnd = rowEnd or nil
        return wp
    end

    for i = firstWorkIdx, lastWorkIdx do
        local leg = route[i]
        if leg.kind == "work" then
            local workPts = extractLegPoints(leg, minGap)
            if #workPts >= 2 then
                local continuousJoin = false
                local usePathfinder = false
                local prevWorkEnd = nil

                if #mainWaypoints >= 2 then
                    prevWorkEnd = mainWaypoints[#mainWaypoints]
                    local prevWorkPrev = mainWaypoints[#mainWaypoints - 1]
                    local nextWorkStart = workPts[1]
                    local nextWorkSecond = workPts[2]
                    local gap = math.sqrt(distanceSq(prevWorkEnd.x, prevWorkEnd.z, nextWorkStart.x, nextWorkStart.z))
                    local ax, az = unitDir(prevWorkPrev.x, prevWorkPrev.z, prevWorkEnd.x, prevWorkEnd.z)
                    local bx, bz = unitDir(nextWorkStart.x, nextWorkStart.z, nextWorkSecond.x, nextWorkSecond.z)
                    local dot = (ax and bx) and (ax * bx + az * bz) or -1

                    if gap < CpSwathCourseGenerator.MIN_CONNECTING_GAP and dot > 0.5 then
                        -- Tiny continuous seam: keep implements down on the same row
                        prevWorkEnd.attributes.rowEnd = nil
                        continuousJoin = true
                    elseif gap <= CpSwathCourseGenerator.MAX_NATIVE_TURN_GAP and dot < -0.35 then
                        -- Standard adjacent row-end reversal: let native Courseplay AITurn handle the turn
                        workLegNumber = workLegNumber + 1
                    else
                        -- Long jump or non-reversal transition: let native Courseplay pathfinder drive it
                        prevWorkEnd.attributes:setUsePathfinderToNextWaypoint()
                        usePathfinder = true
                        workLegNumber = workLegNumber + 1
                    end
                else
                    workLegNumber = workLegNumber + 1
                end

                local firstAppended = false
                for j, pt in ipairs(workPts) do
                    local skipSeamDup = continuousJoin and j == 1
                        and prevWorkEnd ~= nil
                        and distanceSq(prevWorkEnd.x, prevWorkEnd.z, pt.x, pt.z) < minGapSq
                    if not skipSeamDup then
                        local isStart = (not firstAppended) and not continuousJoin
                        local isEnd = (j == #workPts)
                        if #mainWaypoints == 0 or distanceSq(mainWaypoints[#mainWaypoints].x, mainWaypoints[#mainWaypoints].z, pt.x, pt.z) >= minGapSq then
                            local wp = createWp(pt.x, pt.z, workLegNumber, isStart, isEnd)
                            if isStart and usePathfinder then
                                wp.attributes:setUsePathfinderToThisWaypoint()
                            end
                            mainWaypoints[#mainWaypoints + 1] = wp
                            firstAppended = true
                        elseif isEnd then
                            mainWaypoints[#mainWaypoints].attributes.rowEnd = true
                        end
                    end
                end
            end
        end
    end

    if #mainWaypoints < 2 then
        return nil, nil
    end

    local course = Course(vehicle, mainWaypoints, false)
    course:setWorkWidth(workingWidth)
    course.numberOfHeadlands = 0
    course.nVehicles = 1
    course.compacted = false
    course:setSwathCourse(true)
    return course, nil
end

function CpSwathCourseGenerator.cancelForVehicle(vehicle)
    if vehicle ~= nil then
        CpSwathCourseGenerator.activeJobs[vehicle] = nil
    end
end

function CpSwathCourseGenerator.resetAll()
    CpSwathCourseGenerator.activeJobs = {}
end

local function invokeCallback(job, course, info)
    if job.object ~= nil and job.onFinishedFunc ~= nil then
        job.onFinishedFunc(job.object, course, info)
    elseif job.onFinishedFunc ~= nil then
        job.onFinishedFunc(course, info)
    end
end

--- Starts an asynchronous swath scan + route plan + course conversion for a vehicle.
---@param startPosition table {x, z}
---@param vehicle table
---@param settings table|nil
---@param fieldPolygon table|nil
---@param object table|nil
---@param onFinishedFunc function
---@param options table|nil {startDirX, startDirZ, referencePeak, prevLines, maxSwaths, scanBudget, setCourseOnVehicle}
function CpSwathCourseGenerator.startAsyncGeneration(startPosition, vehicle, settings, fieldPolygon, object, onFinishedFunc, options)
    options = options or {}
    local implements = CpSwathCourseGenerator.getSupportedImplements(vehicle)
    if #implements == 0 then
        CpUtil.infoVehicle(vehicle, 'CpSwathCourseGenerator: vehicle has no supported baler or forage wagon')
        local info = { reason = 'unsupported_vehicle', swathsFound = 0, fieldPeak = options.referencePeak or 0 }
        if object ~= nil and onFinishedFunc ~= nil then
            onFinishedFunc(object, nil, info)
        elseif onFinishedFunc ~= nil then
            onFinishedFunc(nil, info)
        end
        return
    end

    local startX = startPosition and startPosition.x
    local startZ = startPosition and startPosition.z
    if startX == nil or startZ == nil then
        local vx, _, vz = getWorldTranslation(vehicle.rootNode)
        startX, startZ = vx, vz
    end

    local fillTypes = CpSwathCourseGenerator.getFillTypes(implements)
    local flatVertices = CpSwathCourseGenerator.toFlatPolygon(fieldPolygon)
    if flatVertices == nil and options.allowFallbackFieldLookup then
        flatVertices = CpSwathScanner.getFieldVertices(options.fieldProbeX or startX, options.fieldProbeZ or startZ)
    end
    if #fillTypes == 0 or flatVertices == nil then
        CpUtil.infoVehicle(vehicle, 'CpSwathCourseGenerator: missing fillTypes (%d) or field polygon', #fillTypes)
        local info = { reason = 'invalid_inputs', swathsFound = 0, fieldPeak = options.referencePeak or 0 }
        if object ~= nil and onFinishedFunc ~= nil then
            onFinishedFunc(object, nil, info)
        elseif onFinishedFunc ~= nil then
            onFinishedFunc(nil, info)
        end
        return
    end

    local dirX, dirZ = options.startDirX, options.startDirZ
    if dirX == nil or dirZ == nil then
        local refNode = vehicle.getAIDirectionNode ~= nil and vehicle:getAIDirectionNode() or vehicle.rootNode
        if refNode ~= nil then
            dirX, _, dirZ = localDirectionToWorld(refNode, 0, 0, 1)
        else
            dirX, dirZ = 0, 1
        end
    end
    local dirLen = MathUtil.vector2Length(dirX, dirZ)
    if dirLen > 1e-4 then
        dirX, dirZ = dirX / dirLen, dirZ / dirLen
    else
        dirX, dirZ = 0, 1
    end

    local scanJob = CpSwathScanner.start(fillTypes, flatVertices, options.referencePeak)
    if scanJob == nil then
        local info = { reason = 'scan_init_failed', swathsFound = 0, fieldPeak = options.referencePeak or 0 }
        if object ~= nil and onFinishedFunc ~= nil then
            onFinishedFunc(object, nil, info)
        elseif onFinishedFunc ~= nil then
            onFinishedFunc(nil, info)
        end
        return
    end

    CpSwathCourseGenerator.activeJobs[vehicle] = {
        vehicle = vehicle,
        settings = settings,
        implements = implements,
        flatVertices = flatVertices,
        scanJob = scanJob,
        startX = startX,
        startZ = startZ,
        startDirX = dirX,
        startDirZ = dirZ,
        referencePeak = options.referencePeak or 0,
        prevLines = options.prevLines,
        maxSwaths = options.maxSwaths or CpSwathCourseGenerator.MENU_MAX_SWATHS,
        scanBudget = options.scanBudget or CpSwathCourseGenerator.MENU_SCAN_BUDGET,
        setCourseOnVehicle = options.setCourseOnVehicle ~= false,
        object = object,
        onFinishedFunc = onFinishedFunc,
    }
    CpUtil.debugVehicle(CpDebug.DBG_COURSES, vehicle,
        'Started async swath scan at (%.1f, %.1f) with %d fill type(s)', startX, startZ, #fillTypes)
end

function CpSwathCourseGenerator.finishJob(vehicle, job)
    CpSwathCourseGenerator.activeJobs[vehicle] = nil

    local scanJob = job.scanJob
    local fieldPeak = math.max(job.referencePeak or 0, scanJob.fieldPeak or 0)
    local found = scanJob.swaths or {}
    local swaths, dropped = CpSwathCourseGenerator.fenceSwaths(found, job.flatVertices)
    local overlap = CpSwathCourseGenerator.computeOverlapFraction(swaths, job.prevLines)

    local info = {
        fieldPeak = fieldPeak,
        swathsFound = #swaths,
        droppedSwaths = dropped,
        overlap = overlap,
        reads = scanJob.reads or 0,
        failed = scanJob.failed,
    }

    if #swaths == 0 then
        CpUtil.infoVehicle(vehicle, 'CpSwathCourseGenerator: no swaths found (reads=%d, dropped=%d, reason=%s)',
            info.reads, dropped, tostring(scanJob.failed))
        info.reason = 'no_swaths'
        invokeCallback(job, nil, info)
        return
    end

    swaths = CpSwathCourseGenerator.capSwathsNearestFirst(swaths, job.startX, job.startZ, job.maxSwaths)
    info.plannedLines = CpSwathCourseGenerator.keepSwathLines(swaths)

    local workingWidth = CpSwathCourseGenerator.getWorkingWidth(vehicle, job.settings)

    local ok, route = xpcall(function()
        return CpSwathSequencer.order(swaths, {
            startX = job.startX,
            startZ = job.startZ,
            startDirX = job.startDirX,
            startDirZ = job.startDirZ,
            workingWidth = workingWidth,
            fieldVertices = job.flatVertices,
        })
    end, function(err)
        printCallstack()
        return err
    end)

    if not ok or route == nil or #route == 0 then
        CpUtil.infoVehicle(vehicle, 'CpSwathCourseGenerator: planning failed for %d swath(s): %s',
            #swaths, tostring(route))
        info.reason = 'plan_failed'
        invokeCallback(job, nil, info)
        return
    end

    local course, initialTransferCourse = CpSwathCourseGenerator.routeToCourse(vehicle, route, workingWidth)
    if course == nil then
        CpUtil.infoVehicle(vehicle, 'CpSwathCourseGenerator: route produced no drivable work legs')
        info.reason = 'empty_course'
        invokeCallback(job, nil, info)
        return
    end

    course.swathFieldPeak = fieldPeak
    info.initialTransferCourse = initialTransferCourse
    if job.setCourseOnVehicle and vehicle.setFieldWorkCourse ~= nil then
        vehicle:setFieldWorkCourse(course)
    end
    CpUtil.infoVehicle(vehicle, 'CpSwathCourseGenerator: built swath course (%d waypoints, %d swaths, %.1fm width)',
        course:getNumberOfWaypoints(), #swaths, workingWidth)
    invokeCallback(job, course, info)
end

function CpSwathCourseGenerator.update(dt)
    local toFinish = nil
    for vehicle, job in pairs(CpSwathCourseGenerator.activeJobs) do
        if vehicle.isDeleted or vehicle.isDeleting then
            CpSwathCourseGenerator.activeJobs[vehicle] = nil
        else
            CpSwathScanner.step(job.scanJob, job.scanBudget)
            if job.scanJob.done then
                toFinish = toFinish or {}
                table.insert(toFinish, { vehicle = vehicle, job = job })
            end
        end
    end
    if toFinish ~= nil then
        for _, item in ipairs(toFinish) do
            -- Re-check in case another callback cancelled this vehicle
            if CpSwathCourseGenerator.activeJobs[item.vehicle] == item.job then
                CpSwathCourseGenerator.finishJob(item.vehicle, item.job)
            end
        end
    end
end
